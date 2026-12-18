// kaona-lan/1: two nodes on loopback pair (QR and code), then send a file and a folder.
// Also the refusals of the threat model: unknown key, unexpected identity behind an address,
// TLS 1.2, no client certificate, resumed session, declined or unanswered consent, hostile
// offers and data from a paired peer, revocation. Loopback only, no multicast.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import tls from 'node:tls';
import crypto from 'node:crypto';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { LanNode } = require('../electron/lan/node.cjs');
const { PeerStore } = require('../electron/lan/store.cjs');
const x509 = require('../electron/lan/x509.cjs');
const channel = require('../electron/lan/channel.cjs');
const pairing = require('../electron/lan/pairing.cjs');
const { encodeJson, encodeChunkHeader } = require('../electron/lan/frames.cjs');

const HOST = '127.0.0.1';
const sha = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const tmpDir = (p) => fs.mkdtempSync(path.join(os.tmpdir(), `kaona-lan-${p}-`));
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

function makeNode(name, { consent, confirm, limits, channelLimits, isProtected } = {}) {
  const log = { pair: [], offers: [], received: [] };
  const node = new LanNode({
    identity: x509.generateIdentity(),
    peers: new PeerStore(null),
    deviceName: name,
    platform: 'windows',
    limits,
    channelLimits,
    hooks: {
      confirmPairing: async (req) => {
        log.pair.push(req);
        return confirm ? confirm(req) : { accept: true, nickname: `${req.proposedName} (local)` };
      },
      consentOffer: async (summary) => {
        log.offers.push(summary);
        return consent ? consent(summary) : { accept: false };
      },
      isProtected: isProtected || (() => false),
      mark: () => {},
    },
  });
  node.on('received', (r) => log.received.push(r));
  node.on('error', () => {});
  return { node, log };
}

async function pairedPair(opts = {}) {
  const recvDir = tmpDir('recv');
  const A = makeNode('Receiver PC', { consent: () => ({ accept: true, destDir: recvDir }), ...opts.a });
  const B = makeNode('Sender PC', opts.b);
  await A.node.listen([HOST]);
  await B.node.listen([HOST]);
  const { uri } = A.node.openPairing('qr');
  await B.node.pairFromUri(uri);
  await wait(30);
  return { A, B, recvDir, close: async () => { await A.node.close(); await B.node.close(); } };
}

function treeOf(dir, base = dir, out = {}) {
  for (const d of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, d.name);
    assert.equal(d.isSymbolicLink(), false, `no link created (${p})`);
    const rel = path.relative(base, p).split(path.sep).join('/');
    if (d.isDirectory()) {
      out[`${rel}/`] = 'dir';
      treeOf(p, base, out);
    } else out[rel] = sha(fs.readFileSync(p));
  }
  return out;
}

test('lan: QR pairing, then a file and a folder arrive intact, nothing overwritten', async () => {
  const p = await pairedPair();
  try {
    const { A, B, recvDir } = p;
    // both sides stored the other, under a local nickname, and saw the same check code
    assert.equal(A.node.peers.list().length, 1);
    assert.equal(B.node.peers.list().length, 1);
    assert.equal(A.node.peers.list()[0].id, B.node.id.toString('hex'));
    assert.equal(B.node.peers.list()[0].id, A.node.id.toString('hex'));
    assert.equal(A.log.pair[0].code, B.log.pair[0].code);
    assert.match(A.log.pair[0].code, /^\d{6}$/);
    assert.equal(A.node.pairingWindow, null, 'the QR secret is single use');

    const src = tmpDir('src');
    const big = crypto.randomBytes(3 * 1024 * 1024 + 123); // several 1 MiB chunks
    fs.writeFileSync(path.join(src, 'rapport.pdf'), big);
    fs.mkdirSync(path.join(src, 'Dossier é', 'sous', 'vide'), { recursive: true });
    fs.writeFileSync(path.join(src, 'Dossier é', 'a.txt'), 'alpha');
    fs.writeFileSync(path.join(src, 'Dossier é', 'sous', 'b.bin'), crypto.randomBytes(70000));
    fs.writeFileSync(path.join(src, 'Dossier é', 'vide.txt'), '');
    // an existing file of the same name in the destination must survive
    fs.writeFileSync(path.join(recvDir, 'rapport.pdf'), 'ancien');

    const peerId = B.node.peers.list()[0].id;
    const progress = [];
    const r1 = await B.node.send(peerId, A.node.addresses, [path.join(src, 'rapport.pdf')], { onProgress: (x) => progress.push(x) });
    assert.equal(r1.accepted, true);
    assert.deepEqual(r1.sent, ['rapport.pdf']);
    assert.ok(progress.length >= 4);
    const r2 = await B.node.send(peerId, A.node.addresses, [path.join(src, 'Dossier é')]);
    assert.equal(r2.accepted, true);
    await wait(50);

    const got = treeOf(recvDir);
    assert.equal(fs.readFileSync(path.join(recvDir, 'rapport.pdf'), 'utf8'), 'ancien', 'never overwritten');
    assert.equal(got['rapport (2).pdf'], sha(big));
    assert.equal(got['Dossier é/a.txt'], sha(Buffer.from('alpha')));
    assert.equal(got['Dossier é/sous/b.bin'], sha(fs.readFileSync(path.join(src, 'Dossier é', 'sous', 'b.bin'))));
    assert.equal(got['Dossier é/vide.txt'], sha(Buffer.alloc(0)));
    assert.equal(got['Dossier é/sous/vide/'], 'dir', 'empty folders travel too');
    assert.ok(!Object.keys(got).some((k) => k.includes('kaona-part')), 'no temporary file left');

    // the consent sheet saw the right summary
    const sheet = A.log.offers[1];
    assert.equal(sheet.files, 3);
    assert.equal(sheet.dirs, 3);
    assert.equal(sheet.peer.nickname, 'Sender PC (local)');
    assert.ok(sheet.names.includes('Dossier é/a.txt'));

    // sending the same folder again lands in "Dossier é (2)", not merged into the first one
    await B.node.send(peerId, A.node.addresses, [path.join(src, 'Dossier é')]);
    assert.ok(fs.existsSync(path.join(recvDir, 'Dossier é (2)', 'sous', 'b.bin')));
  } finally {
    await p.close();
  }
});

test('lan: pairing by comparison code (PC ↔ PC), both people see the same code', async () => {
  const A = makeNode('A');
  const B = makeNode('B');
  try {
    await A.node.listen([HOST]);
    await B.node.listen([HOST]);
    A.node.openPairing('code');
    const peer = await B.node.pairWithCode(`${HOST}:${A.node.addresses[0].port}`);
    await wait(30);
    assert.equal(peer.id, A.node.id.toString('hex'));
    assert.equal(A.node.peers.list().length, 1);
    assert.equal(A.log.pair[0].mode, 'code');
    assert.equal(A.log.pair[0].code, B.log.pair[0].code);
    assert.match(A.log.pair[0].code, /^\d{6}$/);
  } finally {
    await A.node.close();
    await B.node.close();
  }
});

test('lan: pairing needs a yes on both devices; a no stores nothing', async () => {
  for (const who of ['receiver', 'sender']) {
    const A = makeNode('A', { confirm: () => ({ accept: who !== 'receiver' }) });
    const B = makeNode('B', { confirm: () => ({ accept: who !== 'sender' }) });
    try {
      await A.node.listen([HOST]);
      await B.node.listen([HOST]);
      const { uri } = A.node.openPairing('qr');
      await assert.rejects(B.node.pairFromUri(uri));
      await wait(30);
      assert.equal(A.node.peers.list().length, 0, who);
      assert.equal(B.node.peers.list().length, 0, who);
    } finally {
      await A.node.close();
      await B.node.close();
    }
  }
});

test('lan: a wrong QR secret is refused, three failures close the window', async () => {
  const A = makeNode('A');
  try {
    await A.node.listen([HOST]);
    const { uri } = A.node.openPairing('qr');
    const forged = uri.replace(/s=[^&]+/, `s=${Buffer.alloc(16, 7).toString('base64url')}`);
    for (let i = 0; i < 3; i += 1) {
      const B = makeNode(`B${i}`);
      await assert.rejects(B.node.pairFromUri(forged), /pairing-refused|closed|socket/);
      await B.node.close();
    }
    await wait(20);
    assert.equal(A.node.pairingWindow, null);
    assert.equal(A.node.peers.list().length, 0);
    // even the right secret is useless now
    const C = makeNode('C');
    await assert.rejects(C.node.pairFromUri(uri));
    await C.node.close();
  } finally {
    await A.node.close();
  }
});

test('lan: an unknown key is cut before any offer when no window is open', async () => {
  const A = makeNode('A', { consent: () => ({ accept: true, destDir: tmpDir('x') }) });
  try {
    await A.node.listen([HOST]);
    const stranger = x509.generateIdentity();
    const conn = await channel
      .connect({ identity: stranger, host: HOST, port: A.node.addresses[0].port, expectedId: A.node.id })
      .catch((err) => err);
    if (conn instanceof Error) return; // closed during the handshake: refused, as required
    await conn.send({ t: 'hello', proto: 'kaona-lan/1', op: 'send' }).catch(() => {});
    await assert.rejects(conn.next('hello'), /closed|socket/);
    assert.equal(A.log.offers.length, 0);
  } finally {
    await A.node.close();
  }
});

test('lan: an address that answers with another key is never trusted (fake mDNS)', async () => {
  const p = await pairedPair();
  const attacker = makeNode('Attacker', { consent: () => ({ accept: true, destDir: tmpDir('evil') }) });
  try {
    await attacker.node.listen([HOST]);
    const src = tmpDir('src');
    fs.writeFileSync(path.join(src, 'secret.txt'), 'secret');
    const peerId = p.B.node.peers.list()[0].id;
    await assert.rejects(p.B.node.send(peerId, attacker.node.addresses, [path.join(src, 'secret.txt')]), /unexpected-identity/);
    assert.equal(attacker.log.offers.length, 0);
    // a QR whose addresses point at the attacker fails the same way
    const { uri } = p.A.node.openPairing('qr');
    const redirected = uri.replace(/a=[^&]+/, `a=${encodeURIComponent(`${HOST}:${attacker.node.addresses[0].port}`)}`);
    const C = makeNode('C');
    await assert.rejects(C.node.pairFromUri(redirected), /unexpected-identity/);
    await C.node.close();
  } finally {
    await attacker.node.close();
    await p.close();
  }
});

test('lan: TLS 1.2, no client certificate, other ALPN are refused; renewed certificate of the same key is accepted', async () => {
  const p = await pairedPair();
  try {
    const port = p.A.node.addresses[0].port;
    const raw = (opts) =>
      new Promise((resolve) => {
        const s = tls.connect({ host: HOST, port, rejectUnauthorized: false, ...opts });
        s.on('secureConnect', () => {
          s.write(encodeJson({ t: 'hello', proto: 'kaona-lan/1', op: 'send' }));
        });
        let data = 0;
        s.on('data', (d) => (data += d.length));
        s.on('error', () => {});
        s.on('close', () => resolve({ data }));
        setTimeout(() => s.destroy(), 2000);
      });
    const B = p.B.node.identity;
    const r12 = await raw({ key: B.keyPem, cert: B.certPem, minVersion: 'TLSv1.2', maxVersion: 'TLSv1.2', ALPNProtocols: ['kaona-lan/1'] });
    assert.equal(r12.data, 0, 'TLS 1.2 refused');
    const noCert = await raw({ minVersion: 'TLSv1.3', ALPNProtocols: ['kaona-lan/1'] });
    assert.equal(noCert.data, 0, 'no client certificate refused');
    const otherAlpn = await raw({ key: B.keyPem, cert: B.certPem, minVersion: 'TLSv1.3', ALPNProtocols: ['http/1.1'] });
    assert.equal(otherAlpn.data, 0, 'other protocol refused');
    const noAlpn = await raw({ key: B.keyPem, cert: B.certPem, minVersion: 'TLSv1.3' });
    assert.equal(noAlpn.data, 0, 'no ALPN refused');

    // same key, new certificate: still the same peer (pinning is on the SPKI)
    const renewed = { ...B, certPem: x509.renewCertificate(B.keyPem) };
    const ok = await channel.connect({ identity: renewed, host: HOST, port, expectedId: p.A.node.id });
    await ok.send({ t: 'hello', proto: 'kaona-lan/1', op: 'send', caps: [] });
    assert.equal((await ok.next('hello')).t, 'hello');
    ok.destroy();

    // same subject, another key: a stranger
    const other = x509.generateIdentity();
    const bad = await raw({ key: other.keyPem, cert: other.certPem, minVersion: 'TLSv1.3', ALPNProtocols: ['kaona-lan/1'] });
    assert.equal(bad.data, 0);
  } finally {
    await p.close();
  }
});

test('lan: a resumed TLS session is refused, every connection must show its certificate', async () => {
  const p = await pairedPair();
  try {
    const port = p.A.node.addresses[0].port;
    const B = p.B.node.identity;
    const open = (session) =>
      new Promise((resolve) => {
        const s = tls.connect({ host: HOST, port, key: B.keyPem, cert: B.certPem, rejectUnauthorized: false, minVersion: 'TLSv1.3', ALPNProtocols: ['kaona-lan/1'], session });
        let ticket = null;
        let data = 0;
        let reused = false;
        s.on('session', (t) => (ticket = t));
        s.on('secureConnect', () => {
          reused = s.isSessionReused();
          s.write(encodeJson({ t: 'hello', proto: 'kaona-lan/1', op: 'send', caps: [] }));
        });
        s.on('data', (d) => (data += d.length));
        s.on('error', () => {});
        const finish = () => resolve({ ticket, data, reused });
        s.on('close', finish);
        setTimeout(() => s.destroy(), 500);
      });
    const first = await open(undefined);
    assert.ok(first.data > 0, 'a full handshake is served');
    if (!first.ticket) return; // no ticket at all: nothing to resume
    const second = await open(first.ticket);
    if (second.reused) assert.equal(second.data, 0, 'resumed session: closed before any message');
    else assert.ok(second.data > 0, 'full handshake again');
  } finally {
    await p.close();
  }
});

test('lan: declined, unanswered, protected or full destination: nothing written', async () => {
  const cases = [
    { name: 'declined', consent: () => ({ accept: false }), expect: 'declined' },
    { name: 'protected', consent: (s, dir) => ({ accept: true, destDir: dir }), isProtected: () => true, expect: 'destination' },
    { name: 'relative', consent: () => ({ accept: true, destDir: 'relative/dir' }), expect: 'destination' },
    { name: 'timeout', consent: () => new Promise(() => {}), limits: { decisionMs: 150 }, expect: 'declined' },
  ];
  for (const c of cases) {
    const dest = tmpDir(`dest-${c.name}`);
    const p = await pairedPair({ a: { consent: (s) => c.consent(s, dest), isProtected: c.isProtected, limits: c.limits } });
    try {
      const src = tmpDir('src');
      fs.writeFileSync(path.join(src, 'f.txt'), 'x');
      const r = await p.B.node.send(p.B.node.peers.list()[0].id, p.A.node.addresses, [path.join(src, 'f.txt')]);
      assert.equal(r.accepted, false, c.name);
      assert.equal(r.rejected, c.expect, c.name);
      assert.deepEqual(fs.readdirSync(dest), [], c.name);
    } finally {
      await p.close();
    }
  }
  // no space: checked before accepting, with the free-space probe of the receiver
  const dest = tmpDir('full');
  const p = await pairedPair({ a: { consent: () => ({ accept: true, destDir: dest }) } });
  try {
    p.A.node.hooks.freeBytes = () => 10;
    const src = tmpDir('src');
    fs.writeFileSync(path.join(src, 'f.txt'), 'x'.repeat(100));
    const r = await p.B.node.send(p.B.node.peers.list()[0].id, p.A.node.addresses, [path.join(src, 'f.txt')]);
    assert.equal(r.rejected, 'no-space');
    assert.deepEqual(fs.readdirSync(dest), []);
  } finally {
    await p.close();
  }
});

/** A paired but hostile sender speaking raw frames. */
async function hostile(p) {
  const conn = await channel.connect({ identity: p.B.node.identity, host: HOST, port: p.A.node.addresses[0].port, expectedId: p.A.node.id });
  await conn.send({ t: 'hello', proto: 'kaona-lan/1', op: 'send', caps: [] });
  await conn.next('hello');
  return conn;
}

test('lan: hostile offers from a paired peer are refused before any sheet', async () => {
  const p = await pairedPair({ a: { channelLimits: { connectionsPerMinutePerIp: 100 } } });
  try {
    const offers = [
      [{ rel: '../evil.txt', size: 1, kind: 'file' }],
      [{ rel: 'C:/evil.txt', size: 1, kind: 'file' }],
      [{ rel: 'a\\..\\evil.txt', size: 1, kind: 'file' }],
      [{ rel: 'x.txt', size: 1, kind: 'file' }, { rel: 'X.TXT', size: 1, kind: 'file' }],
      [{ rel: 'caf\u00e9.txt', size: 1, kind: 'file' }, { rel: 'cafe\u0301.txt', size: 1, kind: 'file' }],
      [{ rel: 'f', size: 1, kind: 'file' }, { rel: 'f/inner.txt', size: 1, kind: 'file' }],
      [{ rel: 'neg.txt', size: -1, kind: 'file' }],
      [{ rel: 'ads.txt:stream', size: 1, kind: 'file' }],
    ];
    for (const entries of offers) {
      const conn = await hostile(p);
      const totalBytes = entries.reduce((s, e) => s + (e.size > 0 ? e.size : 0), 0);
      await conn.send({ t: 'offer', offerId: 'offer-hostile-1', entries, totalBytes });
      const r = await conn.next(['reject', 'accept']);
      assert.equal(r.t, 'reject', JSON.stringify(entries));
      assert.equal(r.reason, 'invalid-offer');
      conn.destroy();
    }
    // multi-frame offers: another offerId, more entries than announced, junk fields, count too high
    const multi = [
      [{ t: 'offer', offerId: 'offer-multi-1', count: 2, totalBytes: 2, entries: [{ rel: 'a', size: 1, kind: 'file' }] }, { t: 'offer-more', offerId: 'offer-OTHER-1', entries: [{ rel: 'b', size: 1, kind: 'file' }] }],
      [{ t: 'offer', offerId: 'offer-multi-2', count: 2, totalBytes: 3, entries: [{ rel: 'a', size: 1, kind: 'file' }] }, { t: 'offer-more', offerId: 'offer-multi-2', entries: [{ rel: 'b', size: 1, kind: 'file' }, { rel: 'c', size: 1, kind: 'file' }] }],
      [{ t: 'offer', offerId: 'offer-multi-3', count: 10001, totalBytes: 0, entries: [{ rel: 'a', size: 0, kind: 'file' }] }],
      [{ t: 'offer', offerId: 'offer-multi-4', count: 1, totalBytes: 0, entries: [{ rel: 'x'.repeat(2000), size: 0, kind: 'file' }] }],
    ];
    for (const frames of multi) {
      const c = await hostile(p);
      for (const f of frames) await c.send(f);
      const r = await c.next(['reject', 'accept']).catch((e) => ({ t: 'closed', e }));
      assert.ok(r.t === 'reject' || r.t === 'closed', frames[0].offerId);
      if (r.t === 'reject') assert.equal(r.reason, 'invalid-offer');
      c.destroy();
    }
    // wrong total, too many entries
    const conn = await hostile(p);
    await conn.send({ t: 'offer', offerId: 'offer-hostile-2', entries: [{ rel: 'a.txt', size: 5, kind: 'file' }], totalBytes: 1 });
    assert.equal((await conn.next('reject')).reason, 'invalid-offer');
    conn.destroy();
    const many = Array.from({ length: 10001 }, (_, i) => ({ rel: `f${i}`, size: 0, kind: 'file' }));
    const conn2 = await hostile(p);
    // more than 64 KiB of JSON: the frame itself is refused by the sender's encoder, so send raw
    const body = Buffer.from(JSON.stringify({ t: 'offer', offerId: 'offer-hostile-3', entries: many, totalBytes: 0 }));
    const head = Buffer.alloc(5);
    head[0] = 1;
    head.writeUInt32BE(body.length, 1);
    conn2.socket.write(Buffer.concat([head, body.subarray(0, 100)]));
    await assert.rejects(conn2.next('reject'), /closed|socket/);
    assert.equal(p.A.log.offers.length, 0, 'no consent sheet for any of them');
  } finally {
    await p.close();
  }
});

test('lan: a folder of 2 000 files travels in several offer frames and arrives whole', async () => {
  const p = await pairedPair();
  try {
    const src = tmpDir('many');
    const top = path.join(src, 'Archives clients 2026');
    fs.mkdirSync(top);
    for (let d = 0; d < 20; d += 1) {
      const sub = path.join(top, `client-${String(d).padStart(3, '0')}-dossier-avec-un-nom-assez-long`);
      fs.mkdirSync(sub);
      for (let i = 0; i < 100; i += 1) fs.writeFileSync(path.join(sub, `facture-${String(i).padStart(4, '0')}.txt`), `${d}-${i}`);
    }
    const sentFrames = [];
    const origSend = channel.Conn.prototype.send;
    channel.Conn.prototype.send = function patched(msg) {
      if (msg && (msg.t === 'offer' || msg.t === 'offer-more')) sentFrames.push(msg.t);
      return origSend.call(this, msg);
    };
    let r;
    try {
      r = await p.B.node.send(p.B.node.peers.list()[0].id, p.A.node.addresses, [top]);
    } finally {
      channel.Conn.prototype.send = origSend;
    }
    assert.equal(r.accepted, true);
    assert.equal(r.sent.length, 2000);
    assert.ok(sentFrames.filter((t) => t === 'offer-more').length >= 2, `offer split in ${sentFrames.length} frames`);
    const got = treeOf(p.recvDir);
    assert.equal(Object.keys(got).filter((k) => !k.endsWith('/')).length, 2000);
    assert.equal(got['Archives clients 2026/client-007-dossier-avec-un-nom-assez-long/facture-0042.txt'], sha(Buffer.from('7-42')));
    assert.equal(p.A.log.offers[0].count, 2021);
  } finally {
    await p.close();
  }
});

test('lan: data beyond the announced size or a bad hash leaves no file behind', async () => {
  const p = await pairedPair({ a: { channelLimits: { connectionsPerMinutePerIp: 100 } } });
  try {
    for (const variant of ['oversize', 'badhash', 'undersize', 'chunk-before-file']) {
      const conn = await hostile(p);
      await conn.send({ t: 'offer', offerId: `offer-${variant}-x`, entries: [{ rel: `${variant}.bin`, size: 10, kind: 'file' }], totalBytes: 10 });
      await conn.next('accept');
      if (variant === 'chunk-before-file') {
        await conn.sendChunk(Buffer.alloc(10));
      } else {
        await conn.send({ t: 'file', index: 0, size: 10 });
        const data = Buffer.alloc(variant === 'oversize' ? 11 : variant === 'undersize' ? 9 : 10, 1);
        await conn.write(Buffer.concat([encodeChunkHeader(data.length), data]));
        await conn.send({ t: 'end', index: 0, sha256: variant === 'badhash' ? '0'.repeat(64) : sha(data) });
      }
      await conn.next('cancel').catch(() => {});
      conn.destroy();
    }
    await wait(80);
    const left = fs.readdirSync(p.recvDir);
    assert.deepEqual(left, [], `nothing kept: ${left.join(', ')}`);
  } finally {
    await p.close();
  }
});

test('lan: revoking a peer cuts its open connection and refuses the next one', async () => {
  let release;
  const p = await pairedPair({ a: { consent: () => new Promise((r) => (release = r)) } });
  try {
    const src = tmpDir('src');
    fs.writeFileSync(path.join(src, 'f.txt'), 'x');
    const peerOfA = p.A.node.peers.list()[0].id;
    const sending = p.B.node.send(p.B.node.peers.list()[0].id, p.A.node.addresses, [path.join(src, 'f.txt')]);
    await wait(150);
    assert.equal(p.A.log.offers.length, 1);
    assert.equal(p.A.node.revoke(peerOfA), true);
    release({ accept: true, destDir: p.recvDir });
    await assert.rejects(sending);
    await assert.rejects(p.B.node.send(p.B.node.peers.list()[0].id, p.A.node.addresses, [path.join(src, 'f.txt')]));
    assert.deepEqual(fs.readdirSync(p.recvDir), []);
  } finally {
    await p.close();
  }
});

test('lan: at most 4 connections at once and 10 per minute per address', async () => {
  const A = makeNode('A', { channelLimits: { connectionsPerMinutePerIp: 3 } });
  try {
    await A.node.listen([HOST]);
    A.node.openPairing('code');
    const port = A.node.addresses[0].port;
    const tryOnce = () =>
      new Promise((resolve) => {
        const id = x509.generateIdentity();
        const s = tls.connect({ host: HOST, port, key: id.keyPem, cert: id.certPem, rejectUnauthorized: false, minVersion: 'TLSv1.3', ALPNProtocols: ['kaona-lan/1'] });
        s.on('secureConnect', () => {
          resolve(true);
          s.destroy();
        });
        s.on('error', () => resolve(false));
        s.on('close', () => resolve(false));
      });
    const results = [];
    for (let i = 0; i < 5; i += 1) results.push(await tryOnce());
    assert.deepEqual(results, [true, true, true, false, false]);
  } finally {
    await A.node.close();
  }
});

// ---- A connection without the secret cannot hold the pairing window --------
/** An unknown key that opens a pairing exchange, then trickles an endless frame (resets the idle timer). */
async function stallingPairer(A, op) {
  const identity = x509.generateIdentity();
  const conn = await channel.connect({ identity, host: HOST, port: A.node.addresses[0].port, expectedId: A.node.id, limits: { idleMs: 10_000 } });
  await conn.send({ t: 'hello', proto: 'kaona-lan/1', op, caps: [] });
  await conn.next('hello');
  const never = encodeJson({ t: op === 'pair-qr' ? 'pair' : 'pair-commit', pad: 'a'.repeat(400) });
  let i = 0;
  const timer = setInterval(() => {
    if (conn.closed || i >= never.length - 1) return; // never the last byte
    conn.socket.write(never.subarray(i, i + 1));
    i += 1;
  }, 40);
  return { conn, identity, stop: () => { clearInterval(timer); conn.destroy(); } };
}

test('lan: a stalled pairing exchange is cut at a deadline, counted, and the window stays usable', async () => {
  const A = makeNode('A', { limits: { pairingStepMs: 300 }, channelLimits: { idleMs: 2000 } });
  const B = makeNode('B');
  let attacker;
  try {
    await A.node.listen([HOST]);
    await B.node.listen([HOST]);
    const { uri } = A.node.openPairing('qr');
    attacker = await stallingPairer(A, 'pair-qr');
    await wait(120);
    assert.equal(A.node.pairingWindow.busy, true, 'the stalled exchange holds the window');
    await wait(600); // past the 300 ms step deadline, well under the 2 s idle timeout it keeps resetting
    assert.equal(attacker.conn.closed, true, 'the stalled connection is cut');
    assert.equal(A.node.pairingWindow.busy, false, 'the window is released');
    assert.equal(A.node.pairingWindow.failures, 1, 'the stall counts as a failure');
    // the legitimate scanner pairs right after
    const peer = await B.node.pairFromUri(uri);
    assert.equal(peer.id, A.node.id.toString('hex'));
    await wait(50); // the receiver stores the peer just after its last pair-confirm
    assert.equal(A.node.peers.list().length, 1);
  } finally {
    if (attacker) attacker.stop();
    await A.node.close();
    await B.node.close();
  }
});

test('lan: code mode too; three stalls close the window instead of locking it', async () => {
  const A = makeNode('A', { limits: { pairingStepMs: 200 }, channelLimits: { idleMs: 2000 } });
  const attackers = [];
  try {
    await A.node.listen([HOST]);
    A.node.openPairing('code');
    for (let n = 1; n <= 3; n += 1) {
      const a = await stallingPairer(A, 'pair-code');
      attackers.push(a);
      await wait(450);
      assert.equal(a.conn.closed, true);
      if (n < 3) assert.deepEqual([A.node.pairingWindow.failures, A.node.pairingWindow.busy], [n, false]);
    }
    assert.equal(A.node.pairingWindow, null, 'closed after three failures, never silently locked');
  } finally {
    for (const a of attackers) a.stop();
    await A.node.close();
  }
});

test('lan: a window closed mid-exchange never accepts the wiped (all-zero) secret', async () => {
  const A = makeNode('A');
  let conn;
  try {
    await A.node.listen([HOST]);
    A.node.openPairing('qr');
    const identity = x509.generateIdentity();
    conn = await channel.connect({ identity, host: HOST, port: A.node.addresses[0].port, expectedId: A.node.id });
    await conn.send({ t: 'hello', proto: 'kaona-lan/1', op: 'pair-qr', caps: [] });
    await conn.next('hello');
    A.node.closePairing(); // expiry or three failures elsewhere: the secret is zero-filled
    const zeroMac = pairing.pairMac(Buffer.alloc(16), A.node.id, identity.id).toString('hex');
    await conn.send({ t: 'pair', mac: zeroMac, name: 'x', platform: 'windows' });
    const reply = await Promise.race([conn.next().catch(() => null), wait(1500).then(() => 'silence')]);
    assert.ok(reply === null || (reply.t === 'pair-confirm' && reply.ok === false), `no pair-ok: ${JSON.stringify(reply)}`);
    assert.equal(A.log.pair.length, 0, 'no pairing dialog');
    assert.equal(A.node.peers.list().length, 0);
  } finally {
    if (conn) conn.destroy();
    await A.node.close();
  }
});
