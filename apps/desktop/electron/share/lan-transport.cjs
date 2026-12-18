'use strict';

// The local-network transport of the share interface (share-client.cjs), and share links that
// work both ways: through the share service for anyone, directly for a Kaona app on the same
// network.
//
//   createLanTransport  ShareTransport for a paired device: { kind: 'device', peerId }.
//                       canReach() probes the device (a short TLS exchange, pinned key);
//                       a link for "anyone" (target null) is never this transport's.
//   makeShareLink       the service's link (unless "local network only") plus the fragment of
//                       the direct copy (share-link.cjs).
//   linkAddresses       where to look for the author of a pasted link: its own addresses,
//                       filtered, then the mDNS answers that name its share.
//   fetchFromService    the service's copy of a pasted link, checked like the direct one: the
//                       link's hash, the same type rules, a plain visible name, never an overwrite.
//
// No Electron dependency: the node, the service transport and discovery are injected.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { safeRelPath } = require('../lan/paths.cjs');
const { placeNoOverwrite, markReceived } = require('../lan/transfer.cjs');
const shareLink = require('../lan/share-link.cjs');
const sharePolicy = require('../lan/share-policy.cjs');

const PEER_ID = /^[0-9a-f]{64}$/;

const deviceOf = (target) =>
  target && target.kind === 'device' && typeof target.peerId === 'string' && PEER_ID.test(target.peerId) ? target.peerId : null;

/**
 * @param {object} deps
 * @param {() => Promise<object>} deps.getNode                 the LanNode
 * @param {(peerId: string) => Promise<Array<{host, port}>>} deps.addressesOf  last known, mDNS…
 */
function createLanTransport({ getNode, addressesOf }) {
  return {
    id: 'lan',
    async canReach(target) {
      const peerId = deviceOf(target);
      if (!peerId) return false;
      const node = await getNode();
      if (!node.peers.get(peerId)) return false;
      return node.ping(peerId, await addressesOf(peerId));
    },
    async send(file, target, { onProgress, signal } = {}) {
      const peerId = deviceOf(target);
      if (!peerId || !file || typeof file.path !== 'string') return { ok: false, error: 'share_off' };
      try {
        const node = await getNode();
        const res = await node.send(peerId, await addressesOf(peerId), [file.path], {
          onProgress: (p) => onProgress && onProgress({ sent: p.doneBytes, total: p.totalBytes }),
          isCanceled: () => Boolean(signal && signal.aborted),
        });
        // the share vocabulary has no "declined": the person refused, the file was not sent
        if (!res.accepted) return { ok: false, error: res.rejected === 'busy' ? 'rate_limited' : 'cancelled' };
        if (res.sent.length !== 1) return { ok: false, error: 'not_found' };
        const st = await fs.promises.stat(file.path).catch(() => null);
        return { ok: true, transport: 'lan', ...(st ? { size: st.size } : {}) };
      } catch (err) {
        if (signal && signal.aborted) return { ok: false, error: 'cancelled' };
        return { ok: false, error: err && err.code === 'not-paired' ? 'share_off' : 'unavailable' };
      }
    },
  };
}

/**
 * A share link for one file.
 * opts: {
 *   node, r2 (the service transport, or null), origin (the service's origin, configured),
 *   localOnly?   no copy at the service: only a Kaona app on the same network can fetch it
 *   single?      one direct fetch; forces localOnly (the service has no single use)
 *   addresses?   listening addresses to put in the link (off unless discovery is blocked)
 *   ttlMs?, maxFetches?, onProgress?, signal?
 * }
 * Resolves { ok: true, url, localOnly, direct: { key, expiresAt }, expiresIn?, expiresAt?, r2Error? }
 * or { ok: false, error }.
 */
async function makeShareLink(file, opts) {
  const { node, r2, origin } = opts;
  if (!file || typeof file.path !== 'string') return { ok: false, error: 'not_found' };
  if (!origin) return { ok: false, error: 'share_off' };
  const name = file.name || path.basename(file.path);
  // the same rule as the service, checked before anything leaves this computer
  const refused = await sharePolicy.vetFile(file.path, name);
  if (refused === 'unreadable') return { ok: false, error: 'not_found' };
  if (refused) return { ok: false, error: 'type_refused' };

  let share;
  try {
    share = await node.openShare(file.path, { single: Boolean(opts.single), ttlMs: opts.ttlMs, maxFetches: opts.maxFetches });
  } catch (err) {
    return { ok: false, error: err && err.code === 'not-a-file' ? 'not_found' : 'unavailable' };
  }

  let localOnly = Boolean(opts.localOnly || opts.single || !r2);
  let service = null;
  let r2Error;
  if (!localOnly) {
    service = await r2.send({ path: file.path, name }, null, { onProgress: opts.onProgress, signal: opts.signal });
    if (!service.ok) {
      if (service.error === 'type_refused' || service.error === 'cancelled') {
        node.closeShare(share.key);
        return { ok: false, error: service.error };
      }
      // too large for the service, or the service unavailable: the link still works nearby
      r2Error = service.error;
      service = null;
      localOnly = true;
    }
  }
  const url = shareLink.buildShareLink({
    base: service ? service.url : null,
    origin,
    token: share.token,
    senderId: node.id,
    sha256: share.sha256,
    addresses: opts.addresses || [],
  });
  return {
    ok: true,
    url,
    localOnly,
    direct: { key: share.key, expiresAt: share.expiresAt, discoveryTag: shareLink.discoveryTag(share.token) },
    ...(service ? { expiresIn: service.expiresIn, expiresAt: service.expiresAt } : {}),
    ...(r2Error ? { r2Error } : {}),
  };
}

/**
 * Where to look for the author of a parsed link: the link's own addresses that pass
 * share-link.filterAddresses, then the mDNS answers for its share. Called only after the person
 * said yes. `browse({ tag })` resolves [{ host, port }].
 */
async function linkAddresses(parsed, { locals, browse, allowLoopback = false }) {
  const own = shareLink.filterAddresses(parsed.addresses, locals, { allowLoopback });
  if (own.length) return own;
  if (!browse) return [];
  const found = await browse({ tag: shareLink.discoveryTag(parsed.token) });
  return shareLink.filterAddresses(found, locals, { allowLoopback });
}

/** The file name the service gives (Content-Disposition), as one plain visible name. */
function serviceFileName(header) {
  const h = String(header || '');
  let name = '';
  const star = /filename\*=UTF-8''([^;]+)/i.exec(h);
  if (star) {
    try {
      name = decodeURIComponent(star[1].trim());
    } catch {
      name = '';
    }
  }
  if (!name) {
    const plain = /filename="([^"]*)"/i.exec(h);
    if (plain) name = plain[1];
  }
  const safe = safeRelPath(name);
  return safe && !safe.includes('/') && !safe.startsWith('.') ? safe : 'fichier';
}

/**
 * Downloads the service's copy of a parsed link (share-link.parseShareLink).
 * opts: {
 *   fetch, confirm({ name, size }) => Promise<{ accept, destDir }>,
 *   isProtected(dir) => boolean, mark?(file), maxBytes?, signal?
 * }
 * Resolves { ok: true, file } or { ok: false, error } with error one of: declined, not_found,
 * destination, too_large, link_hash_mismatch, type_refused, cancelled, unavailable.
 */
async function fetchFromService(parsed, opts) {
  const { fetch: doFetch, confirm, isProtected } = opts;
  const mark = opts.mark || markReceived;
  const maxBytes = opts.maxBytes || 5_000_000_000;
  let tmp = null;
  let fh = null;
  try {
    const res = await doFetch(parsed.url, { redirect: 'error', signal: opts.signal });
    if (res.status === 404) return { ok: false, error: 'not_found' };
    if (res.status !== 200 || !res.body) return { ok: false, error: 'unavailable' };
    const size = Number(res.headers.get('Content-Length'));
    if (!Number.isSafeInteger(size) || size <= 0) return { ok: false, error: 'unavailable' };
    if (size > maxBytes) return { ok: false, error: 'too_large' };
    const name = serviceFileName(res.headers.get('Content-Disposition'));

    const decision = await confirm({ name, size });
    if (!decision || decision.accept !== true) return { ok: false, error: 'declined' };
    let root;
    try {
      if (typeof decision.destDir !== 'string' || !path.isAbsolute(decision.destDir)) throw new Error('dest');
      root = fs.realpathSync.native(decision.destDir);
      if (!fs.statSync(root).isDirectory() || isProtected(root) || isProtected(path.resolve(decision.destDir))) throw new Error('dest');
    } catch {
      return { ok: false, error: 'destination' };
    }

    tmp = path.join(root, `.${crypto.randomBytes(8).toString('hex')}.kaona-part`);
    fh = await fs.promises.open(tmp, 'wx', 0o644);
    const hash = crypto.createHash('sha256');
    let got = 0;
    for await (const chunk of res.body) {
      const buf = Buffer.from(chunk);
      got += buf.length;
      if (got > size) throw Object.assign(new Error('size'), { code: 'unavailable' });
      hash.update(buf);
      await fh.write(buf);
    }
    await fh.close();
    fh = null;
    if (got !== size) throw Object.assign(new Error('size'), { code: 'unavailable' });
    if (!crypto.timingSafeEqual(hash.digest(), parsed.sha256)) throw Object.assign(new Error('hash'), { code: 'link_hash_mismatch' });
    if (await sharePolicy.vetFile(tmp, name)) throw Object.assign(new Error('type'), { code: 'type_refused' });
    const file = placeNoOverwrite(tmp, root, name);
    tmp = null;
    mark(file);
    return { ok: true, file };
  } catch (err) {
    if (opts.signal && opts.signal.aborted) return { ok: false, error: 'cancelled' };
    const known = ['link_hash_mismatch', 'type_refused', 'unavailable'];
    return { ok: false, error: err && known.includes(err.code) ? err.code : 'unavailable' };
  } finally {
    if (fh) await fh.close().catch(() => {});
    if (tmp) await fs.promises.unlink(tmp).catch(() => {});
  }
}

module.exports = { createLanTransport, makeShareLink, linkAddresses, fetchFromService, serviceFileName };
