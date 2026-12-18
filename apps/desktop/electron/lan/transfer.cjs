'use strict';

// kaona-lan/1 phase 1: sending files and folders.
//
//   S → R  offer   {offerId, count, totalBytes, entries:[{rel, size, kind, mtime}…]}
//          offer-more {offerId, entries:[…]}  … until `count` entries (each frame ≤ 64 KiB:
//               a folder of 10 000 entries does not fit in one JSON frame)
//               (R writes nothing; the person decides)
//   R → S  accept  {offerId, accepted:[index…]}  |  reject {offerId, reason}
//   S → R  file    {index, size}, binary chunks ≤ 1 MiB, end {index, sha256}
//   R → S  done    {index, ok}
//   S → R  close   → R → S bye
//
// Receiver rules: offer validated before anything is shown, explicit consent with
// "refuse" on timeout, destination chosen by the receiver, not a protected
// folder, free space checked, folders created level by level under the real
// root, files written to an exclusive temporary file (O_EXCL, no link followed), hashed
// on the fly, cut at the first byte over the announced size, then put in place without
// ever overwriting, and marked as coming from elsewhere. Never more than a few
// chunks in memory. Folders travel as entries, never as an archive.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile } = require('child_process');
const { safeRelPath, collisionKey, displaySafe, numberedName, ensureDirUnder, isInside, PathError } = require('./paths.cjs');
const { LanError } = require('./channel.cjs');
const { MAX_CHUNK } = require('./frames.cjs');

const LIMITS = Object.freeze({
  maxEntries: 10000,
  // what one offer may make the receiver hold before the person decides:
  // the UTF-8 bytes of the names plus a fixed cost per entry; the sender checks the same budget
  maxOfferBytes: 8 * 1024 * 1024,
  offerEntryCost: 128,
  // offerFrames fills each frame to ~60 KiB, so an offer within the budget needs about 150 frames
  maxOfferFrames: 512,
  offerMs: 30 * 1000, // the whole offer, every frame, must arrive within this (not an idle timer)
  consentMs: 60 * 1000,
  freeSpaceMargin: 1.05,
  maxNameAttempts: 1000,
});

/** Budget an entry takes in an offer (see LIMITS.maxOfferBytes). */
const offerEntryBytes = (rel) => Buffer.byteLength(rel, 'utf8') + LIMITS.offerEntryCost;

const OFFER_ID = /^[A-Za-z0-9_-]{8,64}$/;
const OFFER_FRAME_BUDGET = 60 * 1024; // JSON frames are ≤ 64 KiB (frames.cjs)
const NOFOLLOW = fs.constants.O_NOFOLLOW || 0;
const WRITE_EXCL =
  process.platform === 'win32' ? 'wx' : fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL | NOFOLLOW;
const READ_NOFOLLOW = process.platform === 'win32' ? 'r' : fs.constants.O_RDONLY | NOFOLLOW;

// ---- offer framing -----------------------------------------------------------------------------
/** The frames of an offer, each under the JSON frame limit: 'offer' then 'offer-more'. */
function offerFrames(offerId, entries, totalBytes) {
  const chunks = [];
  let cur = [];
  let size = 0;
  for (const e of entries) {
    const item = { rel: e.rel, size: e.size, kind: e.kind, mtime: e.mtime };
    const len = Buffer.byteLength(JSON.stringify(item), 'utf8') + 1;
    if (cur.length && size + len > OFFER_FRAME_BUDGET) {
      chunks.push(cur);
      cur = [];
      size = 0;
    }
    cur.push(item);
    size += len;
  }
  if (cur.length) chunks.push(cur);
  return chunks.map((part, i) =>
    i === 0 ? { t: 'offer', offerId, count: entries.length, totalBytes, entries: part } : { t: 'offer-more', offerId, entries: part }
  );
}

/**
 * Only the known fields of an entry, each checked for its type at once, so that nothing the peer
 * sends is kept beyond a bounded path and three scalars (bounded memory).
 */
function slimEntry(e, fail) {
  if (!e || typeof e !== 'object' || Array.isArray(e)) fail('entry');
  if (typeof e.rel !== 'string' || e.rel.length > 1024) fail('path');
  if (e.kind !== 'file' && e.kind !== 'dir') fail('kind');
  if (e.size !== undefined && typeof e.size !== 'number') fail('size');
  if (e.mtime !== undefined && e.mtime !== null && typeof e.mtime !== 'number') fail('mtime');
  return { rel: e.rel, size: e.size, kind: e.kind, mtime: e.mtime };
}

/**
 * Reads an offer that may span several frames, keeping at most `maxEntries` slim entries and
 * `maxOfferBytes` of budget, in at most `maxOfferFrames` frames, the whole offer within `offerMs`
 * (else the connection is cut).
 * Returns the assembled { t:'offer', offerId, entries, totalBytes } for validateOffer, or throws
 * LanError('invalid-offer') (with `offerId` when known).
 */
async function readOffer(
  conn,
  { maxEntries = LIMITS.maxEntries, maxOfferBytes = LIMITS.maxOfferBytes, maxOfferFrames = LIMITS.maxOfferFrames, offerMs = LIMITS.offerMs } = {}
) {
  let offerId = '';
  const fail = (why) => {
    throw Object.assign(new LanError('invalid-offer', why), { offerId });
  };
  let timer;
  const deadline = new Promise((resolve) => {
    timer = setTimeout(resolve, offerMs);
  });
  let late = false;
  // every read races the same absolute deadline: a peer trickling frames cannot stretch it
  const next = async (type) => {
    const msg = await Promise.race([conn.next(type), deadline.then(() => (late = true))]);
    if (late) {
      conn.destroy(new LanError('offer-timeout'));
      fail('deadline');
    }
    return msg;
  };
  try {
    const first = await next('offer');
    offerId = typeof first.offerId === 'string' ? first.offerId.slice(0, 64) : '';
    if (!Array.isArray(first.entries)) fail('entries');
    const count = first.count === undefined ? first.entries.length : first.count;
    if (!Number.isInteger(count) || count < 1 || count > maxEntries || first.entries.length > count) fail('count');
    const entries = [];
    let held = 0;
    const keep = (e) => {
      const slim = slimEntry(e, fail);
      held += offerEntryBytes(slim.rel);
      if (held > maxOfferBytes) fail('offer-bytes');
      entries.push(slim);
    };
    for (const e of first.entries) keep(e);
    let frames = 1;
    while (entries.length < count) {
      frames += 1;
      if (frames > maxOfferFrames) fail('offer-frames');
      const more = await next('offer-more');
      if (more.offerId !== first.offerId || !Array.isArray(more.entries) || !more.entries.length) fail('offer-more');
      if (entries.length + more.entries.length > count) fail('count');
      for (const e of more.entries) keep(e);
    }
    return { t: 'offer', offerId: first.offerId, entries, totalBytes: first.totalBytes };
  } finally {
    clearTimeout(timer);
  }
}

// ---- offer validation (receiver side, also used by tests) -------------------------------------
/**
 * Validates an offer received from a peer. Returns { offerId, entries, totalBytes, files, dirs }
 * with normalized relative paths, or throws LanError('invalid-offer', why).
 */
function validateOffer(msg, { maxEntries = LIMITS.maxEntries } = {}) {
  const bad = (why) => {
    throw new LanError('invalid-offer', why);
  };
  if (!msg || msg.t !== 'offer') bad('type');
  if (typeof msg.offerId !== 'string' || !OFFER_ID.test(msg.offerId)) bad('offerId');
  if (!Array.isArray(msg.entries) || msg.entries.length === 0 || msg.entries.length > maxEntries) bad('entries');
  const entries = [];
  const keys = new Set();
  const fileKeys = new Set();
  let total = 0;
  let files = 0;
  for (const e of msg.entries) {
    if (!e || typeof e !== 'object') bad('entry');
    const rel = safeRelPath(e.rel);
    if (!rel) bad('path');
    if (e.kind !== 'file' && e.kind !== 'dir') bad('kind');
    const size = e.kind === 'dir' ? 0 : e.size;
    if (!Number.isSafeInteger(size) || size < 0 || (e.kind === 'dir' && e.size !== 0 && e.size !== undefined)) bad('size');
    const key = collisionKey(rel);
    if (keys.has(key)) bad('collision'); // "a.txt" and "A.TXT", or NFC and NFD forms
    keys.add(key);
    if (e.kind === 'file') {
      fileKeys.add(key);
      files += 1;
      total += size;
      if (!Number.isSafeInteger(total)) bad('total');
    }
    const mtime = Number.isFinite(e.mtime) && e.mtime > 0 && e.mtime < 8.64e15 ? e.mtime : null;
    entries.push({ rel, size, kind: e.kind, mtime });
  }
  // a file cannot also be a parent folder of another entry
  for (const e of entries) {
    const segs = e.rel.split('/');
    for (let i = 1; i < segs.length; i += 1) {
      if (fileKeys.has(collisionKey(segs.slice(0, i).join('/')))) bad('file-as-folder');
    }
  }
  if (msg.totalBytes !== total) bad('total');
  return { offerId: msg.offerId, entries, totalBytes: total, files, dirs: entries.length - files };
}

/** What the consent sheet shows (text only, controls and bidi neutralized). */
function offerSummary(offer, peer) {
  return {
    offerId: offer.offerId,
    peer,
    count: offer.entries.length,
    files: offer.files,
    dirs: offer.dirs,
    totalBytes: offer.totalBytes,
    names: offer.entries.slice(0, 10).map((e) => displaySafe(e.rel, 160)),
  };
}

// ---- sender side ------------------------------------------------------------------------------
/**
 * Lists what will be offered for `paths` (absolute), without following links: links,
 * junctions, devices and names another system could not hold are skipped and reported.
 * Returns { entries:[{rel,size,kind,mtime,abs}], skipped:[{path,reason}], totalBytes }.
 */
function enumerateForSend(paths, { maxEntries = LIMITS.maxEntries, maxOfferBytes = LIMITS.maxOfferBytes } = {}) {
  const entries = [];
  const skipped = [];
  const keys = new Set();
  let totalBytes = 0;
  let offerBytes = 0;
  const add = (abs, rel, st) => {
    const safe = safeRelPath(rel);
    if (!safe) {
      skipped.push({ path: abs, reason: 'unsupported-name' });
      return false;
    }
    const key = collisionKey(safe);
    if (keys.has(key)) {
      skipped.push({ path: abs, reason: 'name-collision' });
      return false;
    }
    if (entries.length >= maxEntries) throw new LanError('too-many-entries');
    offerBytes += offerEntryBytes(safe);
    if (offerBytes > maxOfferBytes) throw new LanError('offer-too-large'); // the receiver would refuse it
    keys.add(key);
    const kind = st.isDirectory() ? 'dir' : 'file';
    const size = kind === 'file' ? st.size : 0;
    entries.push({ rel: safe, size, kind, mtime: Math.round(st.mtimeMs), abs });
    totalBytes += size;
    return true;
  };
  const walk = (abs, rel, depth) => {
    let st;
    try {
      st = fs.lstatSync(abs);
    } catch {
      skipped.push({ path: abs, reason: 'unreadable' });
      return;
    }
    if (st.isSymbolicLink()) {
      skipped.push({ path: abs, reason: 'link' });
      return;
    }
    if (!st.isFile() && !st.isDirectory()) {
      skipped.push({ path: abs, reason: 'special' });
      return;
    }
    if (!add(abs, rel, st) || !st.isDirectory()) return;
    if (depth >= 31) {
      skipped.push({ path: abs, reason: 'too-deep' });
      return;
    }
    let names;
    try {
      names = fs.readdirSync(abs).sort();
    } catch {
      skipped.push({ path: abs, reason: 'unreadable' });
      return;
    }
    for (const name of names) walk(path.join(abs, name), `${rel}/${name}`, depth + 1);
  };
  for (const p of paths) walk(path.resolve(p), path.basename(path.resolve(p)), 0);
  return { entries, skipped, totalBytes };
}

/**
 * Offers `listing` (from enumerateForSend) on a verified connection and streams what the peer
 * accepts. Resolves { accepted, sent:[rel], rejected?: reason }.
 */
async function sendOffer(conn, listing, { onProgress = () => {}, consentMs = LIMITS.consentMs, isCanceled = () => false } = {}) {
  const offerId = crypto.randomBytes(12).toString('base64url');
  const entries = listing.entries;
  for (const frame of offerFrames(offerId, entries, listing.totalBytes)) await conn.send(frame);
  conn.setIdle(consentMs + 15 * 1000); // the receiver is deciding
  const reply = await conn.next(['accept', 'reject']);
  conn.setIdle();
  if (reply.t === 'reject') {
    conn.end();
    return { accepted: false, rejected: typeof reply.reason === 'string' ? reply.reason.slice(0, 32) : 'declined', sent: [] };
  }
  if (reply.offerId !== offerId || !Array.isArray(reply.accepted)) throw new LanError('bad-accept');
  const accepted = new Set(reply.accepted.filter((i) => Number.isInteger(i) && i >= 0 && i < entries.length));
  const sent = [];
  let doneBytes = 0;
  const buf = Buffer.allocUnsafe(MAX_CHUNK);
  for (let index = 0; index < entries.length; index += 1) {
    const e = entries[index];
    if (e.kind !== 'file' || !accepted.has(index)) continue;
    if (isCanceled()) {
      await conn.send({ t: 'cancel', reason: 'sender-canceled' }).catch(() => {});
      conn.destroy();
      throw new LanError('canceled');
    }
    const fh = await fs.promises.open(e.abs, READ_NOFOLLOW);
    try {
      const st = await fh.stat();
      if (!st.isFile() || st.size !== e.size) throw new LanError('file-changed', e.rel);
      await conn.send({ t: 'file', index, size: e.size });
      const hash = crypto.createHash('sha256');
      let off = 0;
      while (off < e.size) {
        const { bytesRead } = await fh.read(buf, 0, Math.min(MAX_CHUNK, e.size - off), off);
        if (bytesRead === 0) throw new LanError('file-changed', e.rel);
        const piece = Buffer.from(buf.subarray(0, bytesRead));
        hash.update(piece);
        await conn.sendChunk(piece);
        off += bytesRead;
        doneBytes += bytesRead;
        onProgress({ rel: e.rel, doneBytes, totalBytes: listing.totalBytes });
      }
      await conn.send({ t: 'end', index, sha256: hash.digest('hex') });
    } finally {
      await fh.close().catch(() => {});
    }
    const done = await conn.next(['done', 'cancel']);
    if (done.t === 'cancel' || done.index !== index || done.ok !== true) {
      throw new LanError('receiver-failed', typeof done.error === 'string' ? done.error.slice(0, 40) : e.rel);
    }
    sent.push(e.rel);
  }
  await conn.send({ t: 'close' });
  await conn.next('bye');
  conn.end();
  return { accepted: true, sent };
}

// ---- receiver side ----------------------------------------------------------------------------
function defaultFreeBytes(dir) {
  const s = fs.statfsSync(dir);
  return Number(s.bavail) * Number(s.bsize);
}

/** Marks a received file as coming from another computer. Best effort. */
function markReceived(file) {
  try {
    if (process.platform === 'win32') {
      fs.writeFileSync(`${file}:Zone.Identifier`, '[ZoneTransfer]\r\nZoneId=3\r\n');
    } else if (process.platform === 'darwin') {
      const stamp = Math.floor(Date.now() / 1000).toString(16);
      execFile('/usr/bin/xattr', ['-w', 'com.apple.quarantine', `0081;${stamp};Kaona;`, file], () => {});
    }
  } catch {
    // the file is still fine without the mark
  }
}

/** Removes a temporary name left after a hard link, retrying a few times when it is held. */
function removeTemp(tmp, tries = 5) {
  try {
    fs.unlinkSync(tmp);
  } catch (err) {
    if (err.code === 'ENOENT' || tries <= 1) return;
    setTimeout(() => removeTemp(tmp, tries - 1), 200).unref();
  }
}

/**
 * Puts `tmp` in place as `dir/name` without ever replacing anything: a hard link fails
 * when the name exists, atomically; "name (2)", "name (3)"… are tried in turn. On a volume
 * without hard links (FAT, exFAT, some network shares), an existence check then a rename.
 * Returns the final path.
 */
function placeNoOverwrite(tmp, dir, name) {
  for (let n = 1; n <= LIMITS.maxNameAttempts; n += 1) {
    const candidate = path.join(dir, numberedName(name, n));
    let linked = false;
    try {
      fs.linkSync(tmp, candidate);
      linked = true;
    } catch (err) {
      if (err.code === 'EEXIST') continue;
      if (!['EPERM', 'ENOTSUP', 'EXDEV', 'EINVAL', 'ENOSYS', 'EOPNOTSUPP'].includes(err.code)) throw err;
      let exists = true;
      try {
        fs.lstatSync(candidate);
      } catch (e) {
        if (e.code === 'ENOENT') exists = false;
        else throw e;
      }
      if (exists) continue;
      fs.renameSync(tmp, candidate);
      return candidate;
    }
    if (linked) {
      // the file is in place: removing the temporary name is best effort, retried if it is busy
      removeTemp(tmp);
      return candidate;
    }
  }
  throw new LanError('no-free-name');
}

/** First segment renamed "x (2)"… when it already exists in the destination (no merging into
 *  someone else's folder, no overwrite). Returns a function rel → mapped rel. */
function mapTopLevel(realRoot, entries) {
  const map = new Map();
  const taken = new Set();
  for (const e of entries) {
    const top = e.rel.split('/')[0];
    if (map.has(top)) continue;
    for (let n = 1; n <= LIMITS.maxNameAttempts; n += 1) {
      const name = numberedName(top, n);
      if (taken.has(collisionKey(name))) continue;
      let exists = true;
      try {
        fs.lstatSync(path.join(realRoot, name));
      } catch (err) {
        if (err.code === 'ENOENT') exists = false;
      }
      if (!exists) {
        map.set(top, name);
        taken.add(collisionKey(name));
        break;
      }
    }
    if (!map.has(top)) throw new LanError('no-free-name');
  }
  return (rel) => {
    const segs = rel.split('/');
    segs[0] = map.get(segs[0]);
    return segs.join('/');
  };
}

/**
 * Handles one offer on a verified connection from a paired peer.
 * opts: {
 *   peer: { id, nickname, shortId },
 *   consent(summary) => Promise<{ accept, destDir }>  (the person decides; refuse by default)
 *   isProtected(dir) => boolean, freeBytes?(dir) => number, mark?(file) => void,
 *   onProgress?(p), onFile?(path), consentMs?,
 *   expectSha256?: Buffer   (a share link: one plain, visible file at the top, with this hash,
 *                           else nothing is kept)
 *   vet?(tmpPath, name) => Promise<reason|null>   (a refused type is deleted before it is placed)
 * }
 * Resolves { accepted, files:[final paths], reason? }.
 */
async function receiveOffer(conn, opts) {
  const consentMs = opts.consentMs || LIMITS.consentMs;
  let offer;
  try {
    offer = validateOffer(await readOffer(conn));
  } catch (err) {
    if (!(err instanceof LanError) || err.code !== 'invalid-offer') throw err;
    await conn.send({ t: 'reject', offerId: typeof err.offerId === 'string' ? err.offerId.slice(0, 64) : '', reason: 'invalid-offer' }).catch(() => {});
    conn.end();
    return { accepted: false, reason: 'invalid-offer', detail: err.message, files: [] };
  }
  const reject = async (reason) => {
    await conn.send({ t: 'reject', offerId: offer.offerId, reason }).catch(() => {});
    conn.end();
    return { accepted: false, reason, files: [] };
  };
  // a share link names one file: anything else is not what the person asked for
  if (opts.expectSha256 && (offer.files !== 1 || offer.dirs !== 0 || offer.entries[0].rel.includes('/') || offer.entries[0].rel.startsWith('.'))) {
    return reject('invalid-offer');
  }

  // Explicit decision, refused when nobody answers in time
  conn.setIdle(consentMs + 15 * 1000);
  let timer;
  let decision;
  try {
    decision = await Promise.race([
      Promise.resolve(opts.consent(offerSummary(offer, opts.peer))),
      new Promise((resolve) => {
        timer = setTimeout(() => resolve({ accept: false, reason: 'timeout' }), consentMs);
      }),
    ]);
  } catch {
    decision = { accept: false };
  } finally {
    clearTimeout(timer);
    conn.setIdle();
  }
  if (conn.closed) return { accepted: false, reason: 'peer-gone', files: [] };
  if (!decision || decision.accept !== true) return reject(decision && decision.reason === 'timeout' ? 'timeout' : decision && decision.reason === 'busy' ? 'busy' : 'declined');

  // The receiver's own folder, not protected, with room
  const destDir = decision.destDir;
  let realRoot;
  try {
    if (typeof destDir !== 'string' || !path.isAbsolute(destDir)) throw new Error('dest');
    realRoot = fs.realpathSync.native(destDir);
    if (!fs.statSync(realRoot).isDirectory()) throw new Error('dest');
    if (opts.isProtected(realRoot) || opts.isProtected(path.resolve(destDir))) throw new Error('dest');
  } catch {
    return reject('destination');
  }
  try {
    const free = (opts.freeBytes || defaultFreeBytes)(realRoot);
    if (free < offer.totalBytes * LIMITS.freeSpaceMargin) return reject('no-space');
  } catch {
    // unknown free space: the write itself stops cleanly on ENOSPC
  }

  const mapRel = mapTopLevel(realRoot, offer.entries);
  const mapped = offer.entries.map((e) => ({ ...e, target: mapRel(e.rel) }));
  try {
    for (const e of mapped.filter((x) => x.kind === 'dir').sort((a, b) => a.target.length - b.target.length)) {
      ensureDirUnder(realRoot, e.target);
    }
  } catch {
    return reject('destination');
  }
  const accepted = mapped.map((_, i) => i);
  await conn.send({ t: 'accept', offerId: offer.offerId, accepted });

  const mark = opts.mark || markReceived;
  const files = [];
  let doneBytes = 0;
  let current = null; // { fh, tmp } while a file is being written
  const cleanupCurrent = async () => {
    if (!current) return;
    const { fh, tmp } = current;
    current = null;
    await fh.close().catch(() => {});
    await fs.promises.unlink(tmp).catch(() => {});
  };

  try {
    for (let index = 0; index < mapped.length; index += 1) {
      const e = mapped[index];
      if (e.kind !== 'file') continue;
      const head = await conn.next(['file', 'cancel']);
      if (head.t === 'cancel') throw new LanError('sender-canceled');
      // files arrive in offer order, each once, with the announced size
      if (head.index !== index || head.size !== e.size) throw new LanError('protocol', 'file-order');

      const segs = e.target.split('/');
      const name = segs.pop();
      const parent = ensureDirUnder(realRoot, segs.join('/'));
      const tmp = path.join(parent, `.${crypto.randomBytes(8).toString('hex')}.kaona-part`);
      const fh = await fs.promises.open(tmp, WRITE_EXCL, 0o644);
      current = { fh, tmp };
      const hash = crypto.createHash('sha256');
      let received = 0;
      let end;
      for (;;) {
        const f = await conn.nextFrame();
        if (f.type === 'chunk') {
          received += f.data.length;
          if (received > e.size) throw new LanError('size-exceeded', e.rel); // cut at once
          hash.update(f.data);
          try {
            await fh.write(f.data);
          } catch (err) {
            throw new LanError(err.code === 'ENOSPC' ? 'disk-full' : 'write', err.code);
          }
          doneBytes += f.data.length;
          if (opts.onProgress) opts.onProgress({ rel: e.rel, doneBytes, totalBytes: offer.totalBytes });
          continue;
        }
        if (f.msg.t === 'cancel') throw new LanError('sender-canceled');
        if (f.msg.t !== 'end' || f.msg.index !== index) throw new LanError('protocol', 'expected-end');
        end = f.msg;
        break;
      }
      if (received !== e.size) throw new LanError('size-mismatch', e.rel);
      const digest = hash.digest();
      if (typeof end.sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(end.sha256) || !crypto.timingSafeEqual(Buffer.from(end.sha256, 'hex'), digest)) {
        throw new LanError('hash-mismatch', e.rel);
      }
      await fh.close();
      current = null;
      // a share link: the file must be the one the link names, and of a type that may travel
      let refused = null;
      if (opts.expectSha256 && !(Buffer.isBuffer(opts.expectSha256) && opts.expectSha256.length === 32 && crypto.timingSafeEqual(digest, opts.expectSha256))) {
        refused = new LanError('link-hash-mismatch', e.rel);
      } else if (opts.vet) {
        const why = await opts.vet(tmp, name).catch(() => 'unreadable');
        if (why) refused = new LanError('type-refused', String(why).slice(0, 32));
      }
      if (refused) {
        await fs.promises.unlink(tmp).catch(() => {});
        throw refused;
      }
      // the folder may have been swapped for a link while we wrote
      if (!isInside(realRoot, fs.realpathSync.native(parent))) {
        await fs.promises.unlink(tmp).catch(() => {});
        throw new LanError('unsafe-dir');
      }
      let finalPath;
      try {
        finalPath = placeNoOverwrite(tmp, parent, name);
      } catch (err) {
        await fs.promises.unlink(tmp).catch(() => {});
        throw err instanceof LanError ? err : new LanError('write', err.code);
      }
      if (e.mtime) fs.promises.utimes(finalPath, new Date(), new Date(e.mtime)).catch(() => {});
      mark(finalPath);
      files.push(finalPath);
      if (opts.onFile) opts.onFile(finalPath);
      await conn.send({ t: 'done', index, ok: true });
    }
    await conn.next('close');
    await conn.send({ t: 'bye', files: files.length });
    conn.end();
    return { accepted: true, files, destDir: realRoot };
  } catch (err) {
    await cleanupCurrent();
    const code = err instanceof LanError || err instanceof PathError ? err.code : 'error';
    if (!conn.closed) {
      await conn.send({ t: 'cancel', reason: code }).catch(() => {});
      conn.destroy();
    }
    return { accepted: true, files, error: code, destDir: realRoot };
  }
}

module.exports = {
  offerFrames,
  readOffer,
  validateOffer,
  offerSummary,
  enumerateForSend,
  sendOffer,
  receiveOffer,
  placeNoOverwrite,
  mapTopLevel,
  markReceived,
  LIMITS,
};
