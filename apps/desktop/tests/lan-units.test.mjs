// kaona-lan/1 building blocks: frames (with fuzzing), hostile paths table, pairing primitives,
// certificate, identity and peer store, offer validation, no-overwrite placement.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const frames = require('../electron/lan/frames.cjs');
const paths = require('../electron/lan/paths.cjs');
const pairing = require('../electron/lan/pairing.cjs');
const x509 = require('../electron/lan/x509.cjs');
const store = require('../electron/lan/store.cjs');
const transfer = require('../electron/lan/transfer.cjs');
const table = require('./fixtures/lan-hostile-paths.json');

const tmpDir = (p) => fs.mkdtempSync(path.join(os.tmpdir(), `kaona-lanu-${p}-`));

// ---- frames ------------------------------------------------------------------------------------
test('frames: round trip, split at every byte', () => {
  const data = crypto.randomBytes(3000);
  const wire = Buffer.concat([frames.encodeJson({ t: 'offer', a: 1 }), frames.encodeChunkHeader(data.length), data, frames.encodeJson({ t: 'end' })]);
  for (const step of [1, 2, 5, 7, 4096]) {
    const r = new frames.FrameReader();
    const out = [];
    for (let i = 0; i < wire.length; i += step) out.push(...r.push(wire.subarray(i, i + step)));
    assert.equal(out.length, 3);
    assert.deepEqual(out[0].msg, { t: 'offer', a: 1 });
    assert.ok(out[1].data.equals(data));
    assert.equal(out[2].msg.t, 'end');
    assert.equal(r.buffered, 0);
  }
});

test('frames: announced lengths over the limits are refused before buffering', () => {
  const head = (type, len) => {
    const b = Buffer.alloc(5);
    b[0] = type;
    b.writeUInt32BE(len, 1);
    return b;
  };
  for (const [type, len, code] of [
    [1, 64 * 1024 + 1, 'frame-too-large'],
    [2, 1024 * 1024 + 1, 'frame-too-large'],
    [2, 0xffffffff, 'frame-too-large'],
    [1, 0, 'frame-too-large'],
    [3, 10, 'bad-frame-type'],
  ]) {
    const r = new frames.FrameReader();
    assert.throws(() => r.push(head(type, len)), (e) => e.code === code);
    assert.throws(() => r.push(Buffer.alloc(1)), (e) => e.code === 'reader-failed', 'stays failed');
  }
  assert.throws(() => frames.encodeJson({ t: 'x', big: 'a'.repeat(70000) }), (e) => e.code === 'frame-too-large');
  for (const body of ['nope', '[1]', '{"t":1}', 'null', `{"t":"${'x'.repeat(40)}"}`]) {
    const b = Buffer.from(body);
    const r = new frames.FrameReader();
    assert.throws(() => r.push(Buffer.concat([head(1, b.length), b])), (e) => e.code === 'bad-json' || e.code === 'bad-message');
  }
});

test('frames: 20 000 random mutations never crash nor buffer more than one frame', () => {
  const base = Buffer.concat([frames.encodeJson({ t: 'file', index: 0, size: 5 }), frames.encodeChunkHeader(5), Buffer.from('hello'), frames.encodeJson({ t: 'end', sha256: 'ab' })]);
  let seed = 42;
  const rnd = (n) => {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return seed % n;
  };
  for (let i = 0; i < 20000; i += 1) {
    const m = Buffer.from(base);
    const flips = 1 + rnd(6);
    for (let k = 0; k < flips; k += 1) m[rnd(m.length)] = rnd(256);
    const cut = rnd(m.length + 1);
    const r = new frames.FrameReader();
    try {
      r.push(m.subarray(0, cut));
      r.push(m.subarray(cut));
    } catch (err) {
      assert.ok(err instanceof frames.FrameError, `only FrameError, got ${err && err.message}`);
    }
    assert.ok(r.buffered <= 1024 * 1024 + 5);
  }
});

// ---- channel checks ----------------------------------------------------------------------------
test('channel: a resumed session, TLS 1.2, another ALPN or no certificate are refused', () => {
  const channel = require('../electron/lan/channel.cjs');
  const idn = x509.generateIdentity();
  const peerCert = new crypto.X509Certificate(idn.certPem);
  const fake = (over) => ({
    getProtocol: () => 'TLSv1.3',
    alpnProtocol: 'kaona-lan/1',
    isSessionReused: () => false,
    getPeerX509Certificate: () => peerCert,
    ...over,
  });
  assert.ok(channel.checkSecuredSocket(fake({})).equals(idn.id));
  // in this configuration resumption never happens (no ticket under BoringSSL, not resumed under
  // OpenSSL), so the refusal is proven here directly
  assert.throws(() => channel.checkSecuredSocket(fake({ isSessionReused: () => true })), (e) => e.code === 'session-resumed');
  assert.throws(() => channel.checkSecuredSocket(fake({ getProtocol: () => 'TLSv1.2' })), (e) => e.code === 'tls-version');
  assert.throws(() => channel.checkSecuredSocket(fake({ alpnProtocol: 'h2' })), (e) => e.code === 'alpn');
  assert.throws(() => channel.checkSecuredSocket(fake({ alpnProtocol: false })), (e) => e.code === 'alpn');
  assert.throws(() => channel.checkSecuredSocket(fake({ getPeerX509Certificate: () => undefined })), (e) => e.code === 'no-certificate');
  assert.equal(channel.sameId(idn.id, Buffer.from(idn.id)), true);
  assert.equal(channel.sameId(idn.id, crypto.randomBytes(32)), false);
  assert.equal(channel.sameId(idn.id, idn.id.subarray(0, 31)), false);
});

test('transfer: offer frames stay under the JSON frame limit', () => {
  const entries = Array.from({ length: 10000 }, (_, i) => ({ rel: `${'dossier/'.repeat(8)}fichier-${i}-${'x'.repeat(60)}.txt`, size: 1, kind: 'file', mtime: 1733270000000 }));
  const fr = transfer.offerFrames('offer-12345678', entries, 10000);
  assert.ok(fr.length > 10);
  assert.equal(fr[0].t, 'offer');
  assert.equal(fr[0].count, 10000);
  assert.ok(fr.slice(1).every((f) => f.t === 'offer-more'));
  assert.equal(fr.reduce((s, f) => s + f.entries.length, 0), 10000);
  for (const f of fr) assert.ok(frames.encodeJson(f).length <= frames.MAX_JSON + 5);
});

// ---- paths -------------------------------------------------------------------------------------
test('paths: shared hostile table', () => {
  for (const r of table.reject) assert.equal(paths.safeRelPath(r), null, JSON.stringify(r));
  for (const a of table.accept) assert.equal(paths.safeRelPath(a.in), a.out, JSON.stringify(a.in));
  for (const c of table.collisions) assert.equal(paths.collisionKey(c.a), paths.collisionKey(c.b));
  for (const c of table.distinct) assert.notEqual(paths.collisionKey(c.a), paths.collisionKey(c.b));
  for (const bad of [null, undefined, 42, {}, ['a']]) assert.equal(paths.safeRelPath(bad), null);
});

test('paths: display text neutralizes controls and bidi overrides', () => {
  assert.equal(paths.displaySafe('facture\u202Efdp.exe'), 'facture�fdp.exe');
  assert.equal(paths.displaySafe('a\nb\u0000c\u2066d'), 'a�b�c�d');
  assert.equal(paths.displaySafe('x'.repeat(500), 10).length, 10);
  assert.equal(paths.displaySafe('<img src=x onerror=alert(1)>'), '<img src=x onerror=alert(1)>', 'kept as text, the UI never renders HTML');
});

test('paths: ensureDirUnder refuses links and junctions planted in the tree', (t) => {
  const root = fs.realpathSync.native(tmpDir('root'));
  const outside = tmpDir('outside');
  assert.equal(paths.ensureDirUnder(root, 'a/b/c'), path.join(root, 'a', 'b', 'c'));
  try {
    fs.symlinkSync(outside, path.join(root, 'link'), process.platform === 'win32' ? 'junction' : 'dir');
  } catch (err) {
    t.skip(`cannot create a link here (${err.code})`);
    return;
  }
  assert.throws(() => paths.ensureDirUnder(root, 'link/x'), (e) => e.code === 'unsafe-dir');
  assert.deepEqual(fs.readdirSync(outside), []);
  fs.writeFileSync(path.join(root, 'file'), 'x');
  assert.throws(() => paths.ensureDirUnder(root, 'file/x'), (e) => e.code === 'unsafe-dir');
});

test('paths: numbered names keep the extension and dotfiles', () => {
  assert.equal(paths.numberedName('a.pdf', 1), 'a.pdf');
  assert.equal(paths.numberedName('a.pdf', 2), 'a (2).pdf');
  assert.equal(paths.numberedName('archive.tar.gz', 3), 'archive.tar (3).gz');
  assert.equal(paths.numberedName('.env', 2), '.env (2)');
  assert.equal(paths.numberedName('Dossier', 2), 'Dossier (2)');
});

// ---- transfer helpers ---------------------------------------------------------------------------
test('transfer: placeNoOverwrite never replaces an existing file', () => {
  const dir = tmpDir('place');
  fs.writeFileSync(path.join(dir, 'a.txt'), 'old');
  fs.writeFileSync(path.join(dir, 'a (2).txt'), 'old2');
  const tmp = path.join(dir, '.x.kaona-part');
  fs.writeFileSync(tmp, 'new');
  const final = transfer.placeNoOverwrite(tmp, dir, 'a.txt');
  assert.equal(path.basename(final), 'a (3).txt');
  assert.equal(fs.readFileSync(path.join(dir, 'a.txt'), 'utf8'), 'old');
  assert.equal(fs.readFileSync(path.join(dir, 'a (2).txt'), 'utf8'), 'old2');
  assert.equal(fs.readFileSync(final, 'utf8'), 'new');
  assert.equal(fs.existsSync(tmp), false);
});

test('transfer: the sender skips links and keeps names any system can hold', (t) => {
  const src = tmpDir('enum');
  fs.mkdirSync(path.join(src, 'top', 'sub'), { recursive: true });
  fs.writeFileSync(path.join(src, 'top', 'a.txt'), 'abc');
  fs.writeFileSync(path.join(src, 'top', 'sub', 'b.txt'), 'de');
  let linked = true;
  try {
    fs.symlinkSync(os.tmpdir(), path.join(src, 'top', 'escape'), process.platform === 'win32' ? 'junction' : 'dir');
  } catch {
    linked = false;
  }
  const r = transfer.enumerateForSend([path.join(src, 'top')]);
  assert.deepEqual(r.entries.map((e) => `${e.kind}:${e.rel}`), ['dir:top', 'file:top/a.txt', 'dir:top/sub', 'file:top/sub/b.txt']);
  assert.equal(r.totalBytes, 5);
  if (linked) assert.deepEqual(r.skipped.map((s) => s.reason), ['link']);
  else t.diagnostic('no link support here');
});

test('transfer: validateOffer', () => {
  const ok = transfer.validateOffer({
    t: 'offer',
    offerId: 'abcdefgh',
    entries: [
      { rel: 'd', kind: 'dir', size: 0 },
      { rel: 'd/café.txt', kind: 'file', size: 3, mtime: 1700000000000 },
    ],
    totalBytes: 3,
  });
  assert.equal(ok.entries[1].rel, 'd/café.txt');
  assert.equal(ok.files, 1);
  const bad = (o) => assert.throws(() => transfer.validateOffer({ t: 'offer', offerId: 'abcdefgh', totalBytes: 0, ...o }), (e) => e.code === 'invalid-offer', JSON.stringify(o).slice(0, 80));
  bad({ offerId: 'x' });
  bad({ entries: [] });
  bad({ entries: [{ rel: 'a', kind: 'link', size: 0 }] });
  bad({ entries: [{ rel: 'a', kind: 'file', size: 1.5 }], totalBytes: 1.5 });
  bad({ entries: [{ rel: 'a', kind: 'file', size: 2 ** 53 }], totalBytes: 2 ** 53 });
  bad({ entries: [{ rel: 'a', kind: 'dir', size: 5 }] });
  bad({ entries: [{ rel: 'a', kind: 'file', size: 0 }, { rel: 'A', kind: 'dir', size: 0 }] });
  bad({ entries: Array.from({ length: 10001 }, (_, i) => ({ rel: `f${i}`, kind: 'file', size: 0 })) });
});

// ---- An offer cannot make the receiver hold memory before consent ----------
/** A connection that serves `first`, then `more(i)` for i = 1, 2… (null: nothing ever comes). */
function fakeOfferConn(first, more = () => null) {
  let i = 0;
  const conn = {
    read: 0,
    destroyed: false,
    async next(expect) {
      const f = i === 0 ? first : more(i);
      if (!f) return new Promise(() => {});
      i += 1;
      conn.read = i;
      if (expect && ![].concat(expect).includes(f.t)) throw new Error(`unexpected ${f.t}`);
      return f;
    },
    destroy() {
      conn.destroyed = true;
    },
  };
  return conn;
}
const guard = (p, ms = 3000) => Promise.race([p, new Promise((_, rej) => setTimeout(() => rej(new Error('readOffer hung')), ms))]);
const invalid = (why) => (e) => e.code === 'invalid-offer' && e.message.endsWith(why);

test('transfer: a giant or mistyped field is refused at the first frame that holds it', async () => {
  const giant = 'x'.repeat(60 * 1024);
  const offer = (entry) => ({ t: 'offer', offerId: 'abcdefgh', count: 10000, totalBytes: 0, entries: [{ rel: 'a', kind: 'file', size: 0 }, entry] });
  const moreGiant = (i) => ({ t: 'offer-more', offerId: 'abcdefgh', entries: [{ rel: `f${i}`, kind: 'file', size: giant }] });
  for (const [entry, why] of [
    [{ rel: 'b', kind: 'file', size: giant }, 'size'],
    [{ rel: 'b', kind: 'file', size: { a: giant } }, 'size'],
    [{ rel: 'b', kind: giant, size: 0 }, 'kind'],
    [{ rel: 'b', kind: 'file', size: 0, mtime: giant }, 'mtime'],
    [{ rel: 'b', kind: 'file', size: 0, mtime: [giant] }, 'mtime'],
  ]) {
    const conn = fakeOfferConn(offer(entry), moreGiant);
    await assert.rejects(guard(transfer.readOffer(conn)), invalid(why), why);
    assert.equal(conn.read, 1, 'nothing read after the bad frame');
  }
  // the same field in an offer-more frame stops the assembly there, not after 10 000 frames
  const conn = fakeOfferConn(offer({ rel: 'b', kind: 'dir' }), moreGiant);
  await assert.rejects(guard(transfer.readOffer(conn)), invalid('size'));
  assert.equal(conn.read, 2);
});

test('transfer: the bytes held for one offer are capped before consent', async () => {
  assert.ok(transfer.LIMITS.maxOfferBytes <= 16 * 1024 * 1024, 'bounded by default');
  const long = 'x'.repeat(1000);
  const conn = fakeOfferConn(
    { t: 'offer', offerId: 'abcdefgh', count: 10000, totalBytes: 0, entries: [{ rel: `${long}0`, kind: 'file', size: 0 }] },
    (i) => ({ t: 'offer-more', offerId: 'abcdefgh', entries: [{ rel: `${long}${i}`, kind: 'file', size: 0 }] })
  );
  await assert.rejects(guard(transfer.readOffer(conn, { maxOfferBytes: 64 * 1024 })), invalid('offer-bytes'));
  assert.ok(conn.read < 70, `stopped early (${conn.read} frames)`);
  // a real offer of 10 000 short names, framed by the sender, fits in the default budget
  const fr = transfer.offerFrames('abcdefgh', Array.from({ length: 10000 }, (_, i) => ({ rel: `dossier/f${i}.txt`, kind: 'file', size: 0, mtime: 1 })), 0);
  const ok = fakeOfferConn(fr[0], (i) => fr[i] || null);
  assert.equal((await guard(transfer.readOffer(ok))).entries.length, 10000);
});

test('transfer: the number of frames of one offer is capped, above what a sender can need', async () => {
  // 10 000 entries in one-entry frames: refused at the cap, not after 10 000 frames
  const conn = fakeOfferConn(
    { t: 'offer', offerId: 'abcdefgh', count: 10000, totalBytes: 0, entries: [{ rel: 'f0', kind: 'file', size: 0 }] },
    (i) => ({ t: 'offer-more', offerId: 'abcdefgh', entries: [{ rel: `f${i}`, kind: 'file', size: 0 }] })
  );
  await assert.rejects(guard(transfer.readOffer(conn)), invalid('offer-frames'));
  assert.equal(conn.read, transfer.LIMITS.maxOfferFrames);
  // the largest offer the sender may build (10 000 entries filling the byte budget) needs far fewer frames
  const relBytes = Math.floor(transfer.LIMITS.maxOfferBytes / 10000) - transfer.LIMITS.offerEntryCost;
  const big = Array.from({ length: 10000 }, (_, i) => ({ rel: `${i}`.padStart(relBytes, 'x'), kind: 'file', size: 2 ** 40, mtime: 1.7e12 }));
  const fr = transfer.offerFrames('abcdefgh', big, 0);
  assert.ok(fr.length < transfer.LIMITS.maxOfferFrames / 2, `${fr.length} frames`);
  const ok = fakeOfferConn(fr[0], (i) => fr[i] || null);
  assert.equal((await guard(transfer.readOffer(ok))).entries.length, 10000);
});

test('transfer: the sender refuses to build an offer over the receiver budget', (t) => {
  const dir = tmpDir('budget');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  for (let i = 0; i < 40; i += 1) fs.writeFileSync(path.join(dir, `${'n'.repeat(200)}${i}.txt`), 'x');
  assert.throws(() => transfer.enumerateForSend([dir], { maxOfferBytes: 4096 }), (e) => e.code === 'offer-too-large');
  assert.equal(transfer.enumerateForSend([dir]).entries.length, 41);
});

test('transfer: an offer that trickles in is cut at an absolute deadline', async () => {
  const conn = fakeOfferConn({ t: 'offer', offerId: 'abcdefgh', count: 2, totalBytes: 0, entries: [{ rel: 'a', kind: 'file', size: 0 }] });
  const t0 = Date.now();
  await assert.rejects(guard(transfer.readOffer(conn, { offerMs: 80 })), invalid('deadline'));
  assert.ok(Date.now() - t0 < 1500);
  assert.equal(conn.destroyed, true, 'the connection is cut, not left waiting');
});

// ---- Bidi and invisible characters never reach the disk ---------------------
test('paths: bidi controls, invisible and C1 characters are refused in names', () => {
  const evil = [
    '\u061C', '\u200B', '\u200C', '\u200D', '\u200E', '\u200F', '\u202A', '\u202B', '\u202C', '\u202D', '\u202E',
    '\u2060', '\u2061', '\u2064', '\u2066', '\u2067', '\u2068', '\u2069', '\uFEFF', '\u2028', '\u2029', '\u0080', '\u0085', '\u009F',
  ];
  for (const c of evil) {
    const hex = c.codePointAt(0).toString(16);
    assert.equal(paths.safeRelPath(`facture${c}fdp.exe`), null, `U+${hex} inside a name`);
    assert.equal(paths.safeRelPath(`dossier${c}/a.txt`), null, `U+${hex} inside a folder`);
    assert.equal(paths.safeRelPath(`${c}a.txt`), null, `U+${hex} leading`);
    assert.ok(!paths.displaySafe(`x${c}y`).includes(c), `U+${hex} neutralized for display`);
  }
  // the receiver refuses the whole offer before any sheet
  assert.throws(
    () => transfer.validateOffer({ t: 'offer', offerId: 'abcdefgh', totalBytes: 1, entries: [{ rel: 'facture\u202Efdp.exe', kind: 'file', size: 1 }] }),
    (e) => e.code === 'invalid-offer'
  );
  // ordinary non-Latin names still pass
  for (const ok of ['تقرير.pdf', 'отчёт.txt', '報告.docx', 'emoji \u{1F600}.png', 'שלום.txt']) assert.equal(paths.safeRelPath(ok), ok);
});

test('paths: display text also neutralizes line separators and zero-width characters', () => {
  assert.equal(paths.displaySafe('a\u2028b\u2029c'), 'a�b�c');
  assert.equal(paths.displaySafe('a\u200Bb\uFEFFc\u2060d'), 'a�b�c�d');
  assert.equal(paths.displaySafe('a\u0085b'), 'a�b');
});

// ---- pairing primitives ------------------------------------------------------------------------
test('pairing: URI round trip, strict parsing, expiry', () => {
  const id = crypto.randomBytes(32);
  const secret = crypto.randomBytes(16);
  const now = Date.now();
  const uri = pairing.buildPairUri({ id, secret, expiresAt: now + 5 * 60000, addresses: [{ host: '192.168.5.10', port: 40000 }, { host: '192.168.5.1', port: 40000 }] });
  const p = pairing.parsePairUri(uri, now);
  assert.ok(p.id.equals(id) && p.secret.equals(secret));
  assert.deepEqual(p.addresses, [{ host: '192.168.5.10', port: 40000 }, { host: '192.168.5.1', port: 40000 }]);
  assert.equal(pairing.parsePairUri(uri, now + 5 * 60000), null, 'expired');
  const far = pairing.buildPairUri({ id, secret, expiresAt: now + 60 * 60000, addresses: [{ host: '192.168.5.1', port: 1 }] });
  assert.equal(pairing.parsePairUri(far, now), null, 'validity too long');
  assert.equal(pairing.parsePairUri(uri.replace('v=1', 'v=2'), now), null);
  assert.equal(pairing.parsePairUri(uri.replace(/s=[^&]+/, 's=AAAA'), now), null, 'short secret');
  // public or malformed addresses are dropped; none left means invalid
  const pub = pairing.buildPairUri({ id, secret, expiresAt: now + 60000, addresses: [{ host: '8.8.8.8', port: 53 }, { host: '192.168.1.300', port: 1 }] });
  assert.equal(pairing.parsePairUri(pub, now), null);
  assert.equal(pairing.parsePairUri('https://evil.example/?v=1', now), null);
});

test('pairing: MAC bound to both identities, codes symmetric, commitment binding', () => {
  const s = crypto.randomBytes(16);
  const idR = crypto.randomBytes(32);
  const idS = crypto.randomBytes(32);
  const idM = crypto.randomBytes(32);
  assert.ok(!pairing.pairMac(s, idR, idS).equals(pairing.pairMac(s, idR, idM)), 'not relayable to another device');
  assert.match(pairing.shortCode(idR, idS), /^\d{6}$/);
  const ns = crypto.randomBytes(32);
  const nr = crypto.randomBytes(32);
  assert.equal(pairing.sasCode(idS, idR, ns, nr), pairing.sasCode(idS, idR, ns, nr));
  assert.match(pairing.sasCode(idS, idR, ns, nr, 8), /^\d{8}$/);
  assert.notEqual(pairing.sasCode(idS, idR, ns, nr), pairing.sasCode(idM, idR, ns, nr));
  assert.ok(!pairing.commitment(ns, idS, idR).equals(pairing.commitment(ns, idM, idR)));
  assert.equal(pairing.hexEquals('zz', Buffer.alloc(1)), false);
  assert.equal(pairing.hexEquals('00', Buffer.alloc(1)), true);
});

// ---- certificate, identity, peers ---------------------------------------------------------------
test('x509: self-signed certificate parses, verifies, and the id is the SPKI hash', () => {
  const idn = x509.generateIdentity();
  const cert = new crypto.X509Certificate(idn.certPem);
  assert.equal(cert.subject, 'CN=kaona-lan');
  assert.ok(cert.verify(cert.publicKey), 'self-signature valid');
  assert.equal(cert.publicKey.asymmetricKeyDetails.namedCurve, 'prime256v1');
  assert.ok(new Date(cert.validTo).getUTCFullYear() >= new Date().getUTCFullYear() + 19);
  const spki = crypto.createPublicKey(idn.keyPem).export({ type: 'spki', format: 'der' });
  assert.ok(idn.id.equals(crypto.createHash('sha256').update(spki).digest()));
  const renewed = x509.renewCertificate(idn.keyPem);
  assert.notEqual(renewed, idn.certPem);
  assert.ok(x509.certFingerprint(renewed).equals(idn.id), 'renewal keeps the identity');
  assert.match(x509.deviceIdText(idn.id), /^KAONA(-[A-Z2-7]{4}){13}$/);
  assert.match(x509.deviceIdShort(idn.id), /^KAONA-[A-Z2-7]{4}-[A-Z2-7]{4}$/);
});

test('store: the private key is only written encrypted; no system store, no file', async () => {
  const dir = tmpDir('id');
  const file = path.join(dir, 'identity.json');
  const k = crypto.randomBytes(32);
  const secret = {
    available: true,
    protect: (text) => {
      const iv = crypto.randomBytes(12);
      const c = crypto.createCipheriv('aes-256-gcm', k, iv);
      return Buffer.concat([iv, c.update(text, 'utf8'), c.final(), c.getAuthTag()]);
    },
    unprotect: (buf) => {
      const d = crypto.createDecipheriv('aes-256-gcm', k, buf.subarray(0, 12));
      d.setAuthTag(buf.subarray(buf.length - 16));
      return Buffer.concat([d.update(buf.subarray(12, buf.length - 16)), d.final()]).toString('utf8');
    },
  };
  const a = await store.loadIdentity(file, secret);
  assert.equal(a.persistent, true);
  const raw = fs.readFileSync(file, 'utf8');
  assert.ok(!raw.includes('PRIVATE KEY'), 'no clear key on disk');
  const b = await store.loadIdentity(file, secret);
  assert.ok(a.id.equals(b.id), 'same identity after a restart');

  // a keystore that cannot decrypt today must not destroy the stored identity
  const before = fs.readFileSync(file, 'utf8');
  const broken = await store.loadIdentity(file, { ...secret, unprotect: () => { throw new Error('locked'); } });
  assert.equal(broken.persistent, false);
  assert.equal(broken.unreadable, true);
  assert.equal(fs.readFileSync(file, 'utf8'), before, 'identity file kept');
  const locked = await store.loadIdentity(file, { available: false });
  assert.equal(locked.unreadable, true);
  assert.equal(fs.readFileSync(file, 'utf8'), before);
  const again = await store.loadIdentity(file, secret);
  assert.ok(again.id.equals(a.id), 'back once the keystore answers');

  const none = await store.loadIdentity(path.join(dir, 'other.json'), { available: false });
  assert.equal(none.persistent, false);
  assert.equal(fs.existsSync(path.join(dir, 'other.json')), false);
});

test('store: peers are cleaned on load, auto-accept off by default', () => {
  const dir = tmpDir('peers');
  const file = path.join(dir, 'peers.json');
  const id = crypto.randomBytes(32);
  fs.writeFileSync(
    file,
    JSON.stringify({
      peers: [
        { id: id.toString('hex'), nickname: 'iPhone\u202E', platform: 'ios', autoAccept: { enabled: true, dir: 'relative' } },
        { id: 'zz', nickname: 'bad' },
        { id: crypto.randomBytes(32).toString('hex'), platform: '<script>' },
      ],
    })
  );
  const ps = new store.PeerStore(file);
  const list = ps.list();
  assert.equal(list.length, 2);
  assert.equal(list[0].nickname, 'iPhone�');
  assert.equal(list[0].autoAccept.enabled, false, 'no auto-accept without an absolute folder');
  assert.equal(list[1].platform, 'unknown');
  assert.equal(ps.find(id).id, id.toString('hex'));
  assert.equal(ps.find(crypto.randomBytes(32)), null);
  assert.equal(ps.find(Buffer.alloc(3)), null);
  const added = ps.add({ id: crypto.randomBytes(32), nickname: 'PC bureau', platform: 'windows' });
  assert.equal(added.autoAccept.enabled, false);
  assert.equal(new store.PeerStore(file).list().length, 3, 'persisted');
  assert.equal(ps.remove(added.id), true);
});
