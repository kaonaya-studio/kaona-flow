'use strict';

// kaona-lan/1 device identity: an ECDSA P-256 key pair and a minimal self-signed X.509 v3
// certificate that carries it. Node can sign but cannot build a certificate,
// and the main process ships no node_modules, so the DER is written here (about 60 lines,
// auditable) instead of pulling @peculiar/x509 and its dependencies.
//
// Trust never comes from this certificate: the peer identity is the SHA-256 of the SPKI (public
// key), compared against the paired list. Subject, issuer and dates are fixed placeholders and
// carry nothing about the machine (no host name: privacy).

const crypto = require('crypto');

// ---- DER helpers -------------------------------------------------------------------------------
function derLength(n) {
  if (n < 0x80) return Buffer.from([n]);
  const bytes = [];
  for (let v = n; v > 0; v = Math.floor(v / 256)) bytes.unshift(v & 0xff);
  return Buffer.from([0x80 | bytes.length, ...bytes]);
}
const tlv = (tag, ...parts) => {
  const body = Buffer.concat(parts);
  return Buffer.concat([Buffer.from([tag]), derLength(body.length), body]);
};
const seq = (...parts) => tlv(0x30, ...parts);
const set = (...parts) => tlv(0x31, ...parts);
function oid(dotted) {
  const arcs = dotted.split('.').map(Number);
  const out = [40 * arcs[0] + arcs[1]];
  for (const arc of arcs.slice(2)) {
    const stack = [arc & 0x7f];
    for (let v = Math.floor(arc / 128); v > 0; v = Math.floor(v / 128)) stack.unshift(0x80 | (v & 0x7f));
    out.push(...stack);
  }
  return tlv(0x06, Buffer.from(out));
}
function integer(buf) {
  let b = Buffer.from(buf);
  while (b.length > 1 && b[0] === 0 && !(b[1] & 0x80)) b = b.subarray(1);
  if (b[0] & 0x80) b = Buffer.concat([Buffer.from([0]), b]);
  return tlv(0x02, b);
}
const utf8 = (s) => tlv(0x0c, Buffer.from(s, 'utf8'));
function time(d) {
  const iso = d.toISOString().replace(/[-:T]/g, '').slice(0, 14); // YYYYMMDDHHMMSS
  return d.getUTCFullYear() < 2050 ? tlv(0x17, Buffer.from(`${iso.slice(2)}Z`)) : tlv(0x18, Buffer.from(`${iso}Z`));
}

const OID_ECDSA_SHA256 = '1.2.840.10045.4.3.2';
const OID_CN = '2.5.4.3';
const NAME = seq(set(seq(oid(OID_CN), utf8('kaona-lan'))));

/** Self-signed certificate (DER) for `privateKey` (KeyObject, EC P-256). */
function selfSignedCertDer(privateKey, { now = new Date(), years = 20 } = {}) {
  const publicKey = crypto.createPublicKey(privateKey);
  const spki = publicKey.export({ type: 'spki', format: 'der' });
  const serial = crypto.randomBytes(16);
  serial[0] &= 0x7f;
  const notBefore = new Date(now.getTime() - 24 * 3600 * 1000);
  const notAfter = new Date(now.getTime());
  notAfter.setUTCFullYear(notAfter.getUTCFullYear() + years);
  const sigAlg = seq(oid(OID_ECDSA_SHA256));
  const tbs = seq(
    tlv(0xa0, integer(Buffer.from([2]))), // v3
    integer(serial),
    sigAlg,
    NAME,
    seq(time(notBefore), time(notAfter)),
    NAME,
    spki
  );
  const sig = crypto.sign('sha256', tbs, { key: privateKey, dsaEncoding: 'der' });
  return seq(tbs, sigAlg, tlv(0x03, Buffer.from([0]), sig));
}

const pem = (label, der) => `-----BEGIN ${label}-----\n${der.toString('base64').match(/.{1,64}/g).join('\n')}\n-----END ${label}-----\n`;

// ---- identity ----------------------------------------------------------------------------------
/** SHA-256 of a DER SPKI: the device identifier (32 bytes). */
const spkiFingerprint = (spkiDer) => crypto.createHash('sha256').update(spkiDer).digest();

/** Fingerprint of an X509Certificate (or PEM / DER), from its public key only. */
function certFingerprint(cert) {
  const x = cert instanceof crypto.X509Certificate ? cert : new crypto.X509Certificate(cert);
  return spkiFingerprint(x.publicKey.export({ type: 'spki', format: 'der' }));
}

/** A new identity: { keyPem, certPem, id: Buffer(32) }. */
function generateIdentity(opts) {
  const { privateKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const der = selfSignedCertDer(privateKey, opts);
  return {
    keyPem: privateKey.export({ type: 'pkcs8', format: 'pem' }),
    certPem: pem('CERTIFICATE', der),
    id: certFingerprint(der),
  };
}

/** Rebuilds a certificate for an existing key (renewal keeps the identity). */
function renewCertificate(keyPem, opts) {
  const key = crypto.createPrivateKey(keyPem);
  return pem('CERTIFICATE', selfSignedCertDer(key, opts));
}

// ---- display -----------------------------------------------------------------------------------
const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
function base32(buf) {
  let bits = 0;
  let value = 0;
  let out = '';
  for (const byte of buf) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31];
  return out;
}

/** "KAONA-7XQ2-ABCD-…" (whole id, 52 base32 chars in groups of 4). */
const deviceIdText = (id) => `KAONA-${base32(id).match(/.{1,4}/g).join('-')}`;
/** "KAONA-7XQ2-ABCD": first 40 bits, for lists and dialogs (not a security check). */
const deviceIdShort = (id) => `KAONA-${base32(id).slice(0, 8).match(/.{4}/g).join('-')}`;

module.exports = {
  generateIdentity,
  renewCertificate,
  selfSignedCertDer,
  spkiFingerprint,
  certFingerprint,
  deviceIdText,
  deviceIdShort,
  base32,
};
