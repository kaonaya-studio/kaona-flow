'use strict';

// Share links that can also be fetched directly on the local network. Pure functions, no I/O.
//
//   https://<share origin>/d/<id>#v=1&t=<token>&p=<sender key>&h=<file sha256>[&a=<ip:port>,…]
//
// - The part before "#" is the share service's own link (or, for a link meant for the local
//   network only, one of the same shape that the service does not hold).
// - t: 128-bit token of this share. It keeps the direct copy away from devices that see the
//   sender on the network but not the link. Messaging apps keep the whole link, fragment
//   included: the link is never treated as a secret, whoever has it has the file.
// - p: SHA-256 of the sender's public key. The receiver requires it at the TLS handshake, so a
//   device that is not the link's author is never talked to.
// - h: SHA-256 of the file. Checked on arrival whatever the path (direct or service), so one link
//   cannot give one file directly and another through the service.
// - a: optional listening addresses. The link comes from someone else: only a few private
//   addresses of the receiver's own subnets, on unprivileged ports, are ever tried, and only
//   after the person said yes.

const crypto = require('crypto');
const { sameSubnet, normalizeIp } = require('./interfaces.cjs');

const LINK_ID = /^[wd][A-Za-z0-9_-]{43}$/;
const MAX_LINK = 2048;
const MAX_ADDRESSES = 4;
const FIELDS = new Set(['v', 't', 'p', 'h', 'a']);
const LABEL_FETCH = Buffer.from('kaona-lan/1 fetch');
const LABEL_SHARE = Buffer.from('kaona-lan/1 share');
const LABEL_DISC = Buffer.from('kaona-lan/1 disc');

const b64u = (buf) => Buffer.from(buf).toString('base64url');
function fromB64u(s, len) {
  if (typeof s !== 'string' || !/^[A-Za-z0-9_-]+$/.test(s)) return null;
  const b = Buffer.from(s, 'base64url');
  return b.length === len && b64u(b) === s ? b : null;
}

/** True for the origin the app is configured with, compared exactly (scheme, host, port). */
function sameOrigin(u, origin) {
  try {
    const o = new URL(String(origin || ''));
    if (o.protocol !== 'https:' && !['localhost', '127.0.0.1'].includes(o.hostname)) return false;
    return u.origin === o.origin;
  } catch {
    return false;
  }
}

/** A random id of the service's shape, for a link meant for the local network only. */
const localOnlyId = () => `d${crypto.randomBytes(33).toString('base64url').slice(0, 43)}`;

/**
 * The link to give out. `base` is the service's link (`<origin>/d/<id>`), or null for the local
 * network only (then `origin` makes one).
 */
function buildShareLink({ base, origin, token, senderId, sha256, addresses = [] }) {
  const url = base || `${new URL(origin).origin}/d/${localOnlyId()}`;
  let frag = `v=1&t=${b64u(token)}&p=${b64u(senderId)}&h=${b64u(sha256)}`;
  const a = addresses.slice(0, MAX_ADDRESSES).map((x) => `${x.host}:${x.port}`);
  if (a.length) frag += `&a=${a.join(',')}`;
  return `${url}#${frag}`;
}

/**
 * Reads a pasted link. Accepts only the configured origin, a /d/<id> path with an id of the
 * service's shape, and a complete v=1 fragment. Returns
 * { url, id, token, senderId, sha256, addresses } (addresses not yet filtered), or null.
 */
function parseShareLink(raw, { origin }) {
  if (typeof raw !== 'string') return null;
  const text = raw.trim();
  if (!text || text.length > MAX_LINK) return null;
  let u;
  try {
    u = new URL(text);
  } catch {
    return null;
  }
  if (!sameOrigin(u, origin)) return null;
  if (u.username || u.password || u.search) return null;
  const m = /^\/d\/([^/]+)$/.exec(u.pathname);
  if (!m || !LINK_ID.test(m[1])) return null;
  const frag = u.hash.startsWith('#') ? u.hash.slice(1) : '';
  if (!frag) return null;
  const fields = new Map();
  for (const part of frag.split('&')) {
    const eq = part.indexOf('=');
    if (eq <= 0) return null;
    const key = part.slice(0, eq);
    if (!FIELDS.has(key) || fields.has(key)) return null;
    fields.set(key, part.slice(eq + 1));
  }
  if (fields.get('v') !== '1') return null;
  const token = fromB64u(fields.get('t'), 16);
  const senderId = fromB64u(fields.get('p'), 32);
  const sha256 = fromB64u(fields.get('h'), 32);
  if (!token || !senderId || !sha256) return null;
  const addresses = [];
  if (fields.has('a')) {
    const list = fields.get('a').split(',');
    if (list.length > MAX_ADDRESSES) return null;
    for (const item of list) {
      const am = /^(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})$/.exec(item);
      if (!am) return null;
      addresses.push({ host: am[1], port: Number(am[2]) });
    }
  }
  return { url: `${u.origin}${u.pathname}`, id: m[1], token, senderId, sha256, addresses };
}

const PRIVATE = (o) => o[0] === 10 || (o[0] === 192 && o[1] === 168) || (o[0] === 172 && o[1] >= 16 && o[1] <= 31);

/**
 * The addresses of a link that may be tried: private IPv4 in the subnet of one of `locals`
 * ([{ ip, netmask }], this computer's private interfaces), port 1024 to 65535, no duplicate,
 * at most MAX_ADDRESSES. Loopback is kept only when `allowLoopback` (tests on one machine).
 */
function filterAddresses(addresses, locals, { allowLoopback = false } = {}) {
  const out = [];
  const seen = new Set();
  for (const a of addresses || []) {
    if (out.length >= MAX_ADDRESSES) break;
    const host = normalizeIp(a && a.host);
    const port = a && a.port;
    if (!Number.isInteger(port) || port < 1024 || port > 65535) continue;
    const o = host.split('.').map(Number);
    if (o.length !== 4 || o.some((x) => !Number.isInteger(x) || x < 0 || x > 255)) continue;
    const loop = o[0] === 127;
    if (loop ? !allowLoopback : !PRIVATE(o)) continue;
    if (!loop && !(locals || []).some((l) => sameSubnet(host, l.ip, l.netmask))) continue;
    const key = `${host}:${port}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({ host, port });
  }
  return out;
}

/** The name of a share on the wire: lets the sender find it without the token crossing. */
const shareTag = (token) => crypto.createHmac('sha256', token).update(LABEL_SHARE).digest().subarray(0, 16);

/** Proof that the receiver holds the link, bound to both keys (useless on another connection). */
const fetchMac = (token, senderId, receiverId) =>
  crypto.createHmac('sha256', token).update(Buffer.concat([LABEL_FETCH, senderId, receiverId])).digest();

/** What a sender with an active share puts in its mDNS record: specific to the share. */
const discoveryTag = (token) => crypto.createHmac('sha256', token).update(LABEL_DISC).digest().subarray(0, 8).toString('base64url');

module.exports = {
  buildShareLink,
  parseShareLink,
  filterAddresses,
  shareTag,
  fetchMac,
  discoveryTag,
  MAX_ADDRESSES,
  LINK_ID,
};
