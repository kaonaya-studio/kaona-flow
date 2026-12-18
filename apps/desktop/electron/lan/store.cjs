'use strict';

// Device identity and paired peers, on disk.
//
// The private key is only ever written encrypted by the system store (Electron safeStorage:
// DPAPI, Keychain, libsecret), through the injected `protect` / `unprotect`. Without a system
// store, the identity lives in memory for this run only (`persistent: false`): pairings then do
// not survive a restart, which is better than a private key in clear on disk.
// The key is never logged and never leaves this module except as the PEM handed to `tls`.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { generateIdentity, certFingerprint, renewCertificate } = require('./x509.cjs');
const { displaySafe } = require('./paths.cjs');

function writeAtomic(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${crypto.randomBytes(4).toString('hex')}.tmp`;
  fs.writeFileSync(tmp, text, { mode: 0o600 });
  fs.renameSync(tmp, file);
}

/**
 * Loads or creates the identity. secret: { available: boolean, protect(text) => Promise<Buffer>|Buffer,
 * unprotect(Buffer) => Promise<string>|string }. Resolves { keyPem, certPem, id, persistent }.
 */
async function loadIdentity(file, secret) {
  const exists = fs.existsSync(file);
  if (secret && secret.available && exists) {
    try {
      const raw = JSON.parse(fs.readFileSync(file, 'utf8'));
      if (raw && raw.v === 1 && typeof raw.key === 'string' && typeof raw.cert === 'string') {
        const keyPem = await secret.unprotect(Buffer.from(raw.key, 'base64'));
        let certPem = raw.cert;
        const x = new crypto.X509Certificate(certPem);
        const pub = crypto.createPublicKey(keyPem).export({ type: 'spki', format: 'der' });
        if (!x.publicKey.export({ type: 'spki', format: 'der' }).equals(pub)) throw new Error('mismatch');
        // renew a certificate close to expiry with the same key: the id does not change
        if (new Date(x.validTo).getTime() - Date.now() < 365 * 24 * 3600 * 1000) {
          certPem = renewCertificate(keyPem);
          writeAtomic(file, JSON.stringify({ v: 1, key: raw.key, cert: certPem }));
        }
        return { keyPem, certPem, id: certFingerprint(certPem), persistent: true };
      }
    } catch {
      // unreadable right now (keystore locked or changed, file damaged): never overwrite it,
      // the pairings would be lost for good. This run uses a temporary identity instead.
      return { ...generateIdentity(), persistent: false, unreadable: true };
    }
  }
  const fresh = generateIdentity();
  if (exists) return { ...fresh, persistent: false, unreadable: true }; // no keystore today: keep the file
  if (secret && secret.available) {
    const key = Buffer.from(await secret.protect(fresh.keyPem)).toString('base64');
    writeAtomic(file, JSON.stringify({ v: 1, key, cert: fresh.certPem }));
    return { ...fresh, persistent: true };
  }
  return { ...fresh, persistent: false };
}

const ID_HEX = /^[0-9a-f]{64}$/;
const PLATFORMS = new Set(['windows', 'macos', 'linux', 'ios', 'android', 'unknown']);

function cleanPeer(p) {
  if (!p || typeof p !== 'object' || !ID_HEX.test(p.id)) return null;
  const autoDir = p.autoAccept && typeof p.autoAccept.dir === 'string' && path.isAbsolute(p.autoAccept.dir) ? p.autoAccept.dir : null;
  return {
    id: p.id,
    nickname: displaySafe(p.nickname || 'Appareil', 60),
    platform: PLATFORMS.has(p.platform) ? p.platform : 'unknown',
    pairedAt: Number.isFinite(p.pairedAt) ? p.pairedAt : Date.now(),
    lastAddress: typeof p.lastAddress === 'string' && /^\d{1,3}(\.\d{1,3}){3}:\d{1,5}$/.test(p.lastAddress) ? p.lastAddress : null,
    // Auto-accept is off by default, per peer and per folder
    autoAccept: { enabled: Boolean(p.autoAccept && p.autoAccept.enabled && autoDir), dir: autoDir },
  };
}

/** Paired peers. `file` null keeps them in memory (tests). */
class PeerStore {
  constructor(file = null) {
    this.file = file;
    this.peers = new Map();
    if (file && fs.existsSync(file)) {
      try {
        const raw = JSON.parse(fs.readFileSync(file, 'utf8'));
        for (const p of (raw && Array.isArray(raw.peers) ? raw.peers : []).slice(0, 256)) {
          const c = cleanPeer(p);
          if (c) this.peers.set(c.id, c);
        }
      } catch {
        // unreadable: no peers
      }
    }
  }

  save() {
    if (this.file) writeAtomic(this.file, JSON.stringify({ v: 1, peers: [...this.peers.values()] }, null, 1));
  }

  list() {
    return [...this.peers.values()].map((p) => ({ ...p, autoAccept: { ...p.autoAccept } }));
  }

  /** The peer whose id equals `id` (Buffer), compared in constant time against every entry. */
  find(id) {
    if (!Buffer.isBuffer(id) || id.length !== 32) return null;
    let found = null;
    for (const p of this.peers.values()) {
      if (crypto.timingSafeEqual(Buffer.from(p.id, 'hex'), id)) found = p;
    }
    return found;
  }

  get(idHex) {
    return this.peers.get(idHex) || null;
  }

  add({ id, nickname, platform }) {
    const c = cleanPeer({ id: Buffer.isBuffer(id) ? id.toString('hex') : id, nickname, platform, pairedAt: Date.now() });
    if (!c) throw new Error('bad-peer');
    this.peers.set(c.id, c);
    this.save();
    return c;
  }

  remove(idHex) {
    const had = this.peers.delete(idHex);
    if (had) this.save();
    return had;
  }

  update(idHex, patch) {
    const p = this.peers.get(idHex);
    if (!p) return null;
    const c = cleanPeer({ ...p, ...patch, id: p.id, pairedAt: p.pairedAt });
    this.peers.set(c.id, c);
    this.save();
    return c;
  }
}

module.exports = { loadIdentity, PeerStore, writeAtomic };
