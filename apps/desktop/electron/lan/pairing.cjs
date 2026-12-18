'use strict';

// kaona-lan/1 pairing primitives. Pure functions, no I/O.
//
// Mode 1, QR: R shows kaona-lan://pair?v=1&id=<R id>&a=<ip:port,…>&s=<128-bit secret>&exp=<unix s>.
//   S opens TLS to R and requires R's key to match `id` (anti-MITM), then proves it read the QR
//   with HMAC-SHA256(s, "kaona-lan/1 pair" ‖ id_R ‖ id_S): the secret never crosses the network
//   and the proof is bound to both identities, so it cannot be relayed to another device.
// Mode 2, comparison code (PC ↔ PC, no camera): S commits to Ns before seeing Nr, so a
//   man in the middle cannot search for nonces that give both sides the same code
//   (one chance in 10^digits per attempt, attempts limited per address and per window).

const crypto = require('crypto');

const PAIR_URI_PREFIX = 'kaona-lan://pair?';
const LABEL_PAIR = Buffer.from('kaona-lan/1 pair');
const LABEL_SHORT = Buffer.from('kaona-lan/1 short');
const LABEL_COMMIT = Buffer.from('kaona-lan/1 commit');
const LABEL_SAS = Buffer.from('kaona-lan/1 sas');
const MAX_PAIR_TTL_S = 10 * 60;

const sha256 = (...parts) => crypto.createHash('sha256').update(Buffer.concat(parts)).digest();

function digits(hash, n) {
  const v = hash.readUIntBE(0, 6); // 48 bits: the modulo bias is negligible
  return String(v % 10 ** n).padStart(n, '0');
}

/** Proof that S read R's QR code. */
const pairMac = (secret, idR, idS) => crypto.createHmac('sha256', secret).update(Buffer.concat([LABEL_PAIR, idR, idS])).digest();

/** Visual check code shown on both screens in QR mode (secondary to the secret). */
const shortCode = (idR, idS, n = 6) => digits(sha256(LABEL_SHORT, idR, idS), n);

/** S's commitment to its nonce, bound to both identities as each side sees them. */
const commitment = (ns, idS, idR) => sha256(LABEL_COMMIT, ns, idS, idR);

/** Comparison code of mode 2. */
const sasCode = (idS, idR, ns, nr, n = 6) => digits(sha256(LABEL_SAS, idS, idR, ns, nr), n);

const b64u = (buf) => Buffer.from(buf).toString('base64url');
function fromB64u(s, len) {
  if (typeof s !== 'string' || !/^[A-Za-z0-9_-]+$/.test(s)) return null;
  const b = Buffer.from(s, 'base64url');
  return b.length === len ? b : null;
}

const ADDR = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3}):(\d{1,5})$/;
/** "<private IPv4>:40123" → { host, port } for a private or loopback IPv4 only. */
function parseAddress(a) {
  const m = ADDR.exec(String(a || ''));
  if (!m) return null;
  const o = m.slice(1, 5).map(Number);
  const port = Number(m[5]);
  if (o.some((x) => x > 255) || port < 1 || port > 65535) return null;
  const host = o.join('.');
  const ok = o[0] === 10 || o[0] === 127 || (o[0] === 192 && o[1] === 168) || (o[0] === 172 && o[1] >= 16 && o[1] <= 31);
  return ok ? { host, port } : null;
}

function buildPairUri({ id, addresses, secret, expiresAt }) {
  const a = addresses.map((x) => `${x.host}:${x.port}`).join(',');
  return `${PAIR_URI_PREFIX}v=1&id=${b64u(id)}&a=${encodeURIComponent(a)}&s=${b64u(secret)}&exp=${Math.floor(expiresAt / 1000)}`;
}

/** { id, addresses, secret, expiresAt } or null when malformed, expired or too far ahead. */
function parsePairUri(uri, now = Date.now()) {
  if (typeof uri !== 'string' || uri.length > 1024 || !uri.startsWith(PAIR_URI_PREFIX)) return null;
  const q = new URLSearchParams(uri.slice(PAIR_URI_PREFIX.length));
  if (q.get('v') !== '1') return null;
  const id = fromB64u(q.get('id'), 32);
  const secret = fromB64u(q.get('s'), 16);
  const exp = Number(q.get('exp'));
  if (!id || !secret || !Number.isInteger(exp)) return null;
  const expiresAt = exp * 1000;
  if (expiresAt <= now || expiresAt - now > MAX_PAIR_TTL_S * 1000) return null;
  const addresses = String(q.get('a') || '')
    .split(',')
    .slice(0, 8)
    .map(parseAddress)
    .filter(Boolean);
  if (!addresses.length) return null;
  return { id, addresses, secret, expiresAt };
}

/** Constant-time comparison of a hex string sent by a peer with an expected digest. */
function hexEquals(hex, expected) {
  if (typeof hex !== 'string' || hex.length !== expected.length * 2 || !/^[0-9a-f]+$/i.test(hex)) return false;
  return crypto.timingSafeEqual(Buffer.from(hex, 'hex'), expected);
}

module.exports = { pairMac, shortCode, commitment, sasCode, buildPairUri, parsePairUri, parseAddress, hexEquals, PAIR_URI_PREFIX };
