// The local transport behind the share interface: a paired device first when it answers, the
// share service otherwise; share links with or without the service copy. Loopback only.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { LanNode } = require('../electron/lan/node.cjs');
const { PeerStore } = require('../electron/lan/store.cjs');
const x509 = require('../electron/lan/x509.cjs');
const link = require('../electron/lan/share-link.cjs');
const { pickTransport, sendWithTransports } = require('../electron/share/share-client.cjs');
const { createLanTransport, makeShareLink, linkAddresses } = require('../electron/share/lan-transport.cjs');

const HOST = '127.0.0.1';
const ORIGIN = 'https://share.example.com';
const tmpDir = (p) => fs.mkdtempSync(path.join(os.tmpdir(), `kaona-st-${p}-`));

function makeNode(consent) {
  const node = new LanNode({
    identity: x509.generateIdentity(),
    peers: new PeerStore(null),
    deviceName: 'Test',
    platform: 'windows',
    hooks: {
      confirmPairing: async () => ({ accept: true, nickname: 'x' }),
      consentOffer: async (s) => (consent ? consent(s) : { accept: false }),
      isProtected: () => false,
      mark: () => {},
    },
  });
  node.on('error', () => {});
  return node;
}

const fakeR2 = (answer) => {
  const calls = [];
  return {
    calls,
    id: 'r2',
    canReach: async () => true,
    send: async (file, target) => {
      calls.push({ file, target });
      return typeof answer === 'function' ? answer(file) : answer;
    },
  };
};

const sample = (name = 'report.pdf', data = crypto.randomBytes(2048)) => {
  const p = path.join(tmpDir('src'), name);
  fs.writeFileSync(p, data);
  return p;
};

test('transport: a paired device that answers gets the file directly, else the service', async () => {
  const dest = tmpDir('dest');
  const A = makeNode(() => ({ accept: true, destDir: dest }));
  const B = makeNode();
  const addrs = await A.listen([HOST]);
  await B.listen([HOST]);
  try {
    const { uri } = A.openPairing('qr');
    await B.pairFromUri(uri);
    await new Promise((r) => setTimeout(r, 30));
    let reachable = addrs;
    const lan = createLanTransport({ getNode: async () => B, addressesOf: async () => reachable });
    const r2 = fakeR2({ ok: true, transport: 'r2', url: `${ORIGIN}/d/w${'A'.repeat(43)}`, expiresIn: '7d' });
    const target = { kind: 'device', peerId: A.id.toString('hex') };
    const file = sample();

    assert.equal((await pickTransport([lan, r2], target)).id, 'lan');
    const res = await sendWithTransports([lan, r2], { path: file }, target);
    assert.equal(res.ok, true);
    assert.equal(res.transport, 'lan');
    assert.equal(res.size, 2048);
    assert.ok(fs.readFileSync(path.join(dest, 'report.pdf')).equals(fs.readFileSync(file)));

    reachable = [{ host: HOST, port: 1 }];
    assert.equal((await pickTransport([lan, r2], target)).id, 'r2', 'not answering: the service');
    assert.equal(await lan.canReach(null), false, 'a link for anyone is never direct-only');
    assert.equal(await lan.canReach({ kind: 'device', peerId: 'nope' }), false);
  } finally {
    await A.close();
    await B.close();
  }
});

test('share link: service copy plus direct fragment, fetchable both ways', async () => {
  const A = makeNode();
  const B = makeNode();
  const addrs = await A.listen([HOST]);
  try {
    const id = `w${crypto.randomBytes(33).toString('base64url').slice(0, 43)}`;
    const r2 = fakeR2({ ok: true, transport: 'r2', url: `${ORIGIN}/d/${id}`, expiresIn: '7d', expiresAt: '2030-01-01T00:00:00.000Z' });
    const file = sample('photo.jpg');
    const made = await makeShareLink({ path: file }, { node: A, r2, origin: ORIGIN });
    assert.equal(made.ok, true);
    assert.equal(made.localOnly, false);
    assert.equal(made.expiresIn, '7d');
    assert.equal(r2.calls.length, 1);
    assert.equal(r2.calls[0].target, null);
    assert.ok(made.url.startsWith(`${ORIGIN}/d/${id}#v=1&`));

    const parsed = link.parseShareLink(made.url, { origin: ORIGIN });
    const where = await linkAddresses(parsed, { locals: [], browse: async () => addrs, allowLoopback: true });
    assert.deepEqual(where, addrs, 'found through the share tag');
    const got = await B.fetchShare(parsed, where, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: tmpDir('dest') }) });
    assert.ok(fs.readFileSync(got.file).equals(fs.readFileSync(file)));
  } finally {
    await A.close();
    await B.close();
  }
});

test('share link: single use and "local network only" send nothing to the service', async () => {
  const A = makeNode();
  try {
    await A.listen([HOST]);
    const r2 = fakeR2({ ok: true });
    const single = await makeShareLink({ path: sample() }, { node: A, r2, origin: ORIGIN, single: true });
    const local = await makeShareLink({ path: sample() }, { node: A, r2, origin: ORIGIN, localOnly: true });
    assert.equal(single.ok && local.ok, true);
    assert.equal(single.localOnly && local.localOnly, true);
    assert.equal(r2.calls.length, 0);
    assert.ok(link.parseShareLink(single.url, { origin: ORIGIN }));
  } finally {
    await A.close();
  }
});

test('share link: a refused type never leaves; too large for the service stays local', async () => {
  const A = makeNode();
  try {
    await A.listen([HOST]);
    const r2 = fakeR2({ ok: false, error: 'too_large' });
    const exe = await makeShareLink({ path: sample('tool.exe') }, { node: A, r2, origin: ORIGIN });
    assert.deepEqual(exe, { ok: false, error: 'type_refused' });
    assert.equal(r2.calls.length, 0, 'checked before the service is called');
    assert.equal(A.listShares().length, 0);

    const big = await makeShareLink({ path: sample('video.mp4') }, { node: A, r2, origin: ORIGIN });
    assert.equal(big.ok, true);
    assert.equal(big.localOnly, true);
    assert.equal(big.r2Error, 'too_large');

    const refusedThere = await makeShareLink({ path: sample('a.pdf') }, { node: A, r2: fakeR2({ ok: false, error: 'type_refused' }), origin: ORIGIN });
    assert.deepEqual(refusedThere, { ok: false, error: 'type_refused' });
    assert.equal(A.listShares().length, 1, 'the refused share was closed again');

    assert.deepEqual(await makeShareLink({ path: sample() }, { node: A, r2, origin: '' }), { ok: false, error: 'share_off' });
  } finally {
    await A.close();
  }
});

test('transport: probing before each file never pushes a paired device to the service', async () => {
  const dest = tmpDir('dest');
  const A = makeNode(() => ({ accept: true, destDir: dest }));
  const B = makeNode();
  const addrs = await A.listen([HOST]);
  await B.listen([HOST]);
  try {
    const { uri } = A.openPairing('qr');
    await B.pairFromUri(uri);
    await new Promise((r) => setTimeout(r, 30));
    const lan = createLanTransport({ getNode: async () => B, addressesOf: async () => addrs });
    const r2 = fakeR2({ ok: true, transport: 'r2', url: 'x' });
    const target = { kind: 'device', peerId: A.id.toString('hex') };
    for (let i = 0; i < 8; i += 1) {
      const res = await sendWithTransports([lan, r2], { path: sample(`f${i}.pdf`) }, target);
      assert.equal(res.transport, 'lan', `file ${i + 1}`);
    }
    assert.equal(r2.calls.length, 0);
  } finally {
    await A.close();
    await B.close();
  }
});

test('share link: the service copy is checked like the direct one', async () => {
  const http = await import('node:http');
  const { fetchFromService, serviceFileName } = require('../electron/share/lan-transport.cjs');
  let body = Buffer.from('a plain report');
  let disposition = `attachment; filename="report.pdf"; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf`;
  const server = http.createServer((req, res) => {
    if (!req.url.startsWith('/d/w')) {
      res.writeHead(404).end();
      return;
    }
    res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': body.length, 'Content-Disposition': disposition });
    res.end(body);
  });
  await new Promise((r) => server.listen(0, HOST, r));
  const origin = `http://${HOST}:${server.address().port}`;
  const id = `w${'B'.repeat(43)}`;
  const linkFor = (data) =>
    link.parseShareLink(
      link.buildShareLink({ base: `${origin}/d/${id}`, token: crypto.randomBytes(16), senderId: crypto.randomBytes(32), sha256: crypto.createHash('sha256').update(data).digest() }),
      { origin }
    );
  try {
    const marked = [];
    const dest = tmpDir('svc');
    const base = { fetch, isProtected: () => false, mark: (f) => marked.push(f), confirm: async () => ({ accept: true, destDir: dest }) };
    const ok = await fetchFromService(linkFor(body), base);
    assert.equal(ok.ok, true);
    assert.equal(path.basename(ok.file), 'résumé.pdf');
    assert.deepEqual(marked, [ok.file]);

    const lying = await fetchFromService(linkFor(Buffer.from('another file')), { ...base, confirm: async () => ({ accept: true, destDir: tmpDir('svc2') }) });
    assert.deepEqual(lying, { ok: false, error: 'link_hash_mismatch' });

    body = Buffer.from('<html><script>x</script>');
    disposition = 'attachment; filename="notes.txt"';
    const d3 = tmpDir('svc3');
    const page = await fetchFromService(linkFor(body), { ...base, confirm: async () => ({ accept: true, destDir: d3 }) });
    assert.deepEqual(page, { ok: false, error: 'type_refused' });
    assert.deepEqual(fs.readdirSync(d3), [], 'nothing left behind');

    const no = await fetchFromService(linkFor(body), { ...base, confirm: async () => ({ accept: false }) });
    assert.deepEqual(no, { ok: false, error: 'declined' });

    assert.equal(serviceFileName('attachment; filename=".zshenv"'), 'fichier');
    assert.equal(serviceFileName(`attachment; filename*=UTF-8''..%2F..%2Fx`), 'fichier');
  } finally {
    server.close();
  }
});
