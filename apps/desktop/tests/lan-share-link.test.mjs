// kaona-lan/1 share links: strict reading of a pasted link, address filtering, the type policy,
// and a direct fetch between two nodes on loopback with every refusal (wrong key, wrong token,
// replayed proof, used, expired, wrong hash, refused type). Loopback only, no multicast.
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
const channel = require('../electron/lan/channel.cjs');
const link = require('../electron/lan/share-link.cjs');
const policy = require('../electron/lan/share-policy.cjs');
const mdns = require('../electron/lan/mdns.cjs');

const HOST = '127.0.0.1';
const ORIGIN = 'https://share.example.com';
const tmpDir = (p) => fs.mkdtempSync(path.join(os.tmpdir(), `kaona-share-${p}-`));
const b64u = (b) => Buffer.from(b).toString('base64url');
const ID = `w${'A'.repeat(43)}`;

function makeNode(marked = []) {
  const node = new LanNode({
    identity: x509.generateIdentity(),
    peers: new PeerStore(null),
    deviceName: 'Test',
    platform: 'windows',
    hooks: {
      confirmPairing: async () => ({ accept: true, nickname: 'x' }),
      consentOffer: async () => ({ accept: false }),
      isProtected: () => false,
      mark: (f) => marked.push(f),
    },
  });
  node.on('error', () => {});
  return node;
}

function validFragment(over = {}) {
  const f = { v: '1', t: b64u(crypto.randomBytes(16)), p: b64u(crypto.randomBytes(32)), h: b64u(crypto.randomBytes(32)), ...over };
  return Object.entries(f)
    .filter(([, v]) => v !== undefined)
    .map(([k, v]) => `${k}=${v}`)
    .join('&');
}

// ---- reading a link ---------------------------------------------------------------------------
test('share link: a well-formed link is read, a built one reads back', () => {
  const token = crypto.randomBytes(16);
  const senderId = crypto.randomBytes(32);
  const sha256 = crypto.randomBytes(32);
  const url = link.buildShareLink({ base: `${ORIGIN}/d/${ID}`, token, senderId, sha256, addresses: [{ host: '10.20.30.20', port: 40000 }] });
  const got = link.parseShareLink(url, { origin: ORIGIN });
  assert.ok(got);
  assert.equal(got.id, ID);
  assert.equal(got.url, `${ORIGIN}/d/${ID}`);
  assert.ok(got.token.equals(token) && got.senderId.equals(senderId) && got.sha256.equals(sha256));
  assert.deepEqual(got.addresses, [{ host: '10.20.30.20', port: 40000 }]);

  const local = link.buildShareLink({ base: null, origin: ORIGIN, token, senderId, sha256 });
  const back = link.parseShareLink(local, { origin: ORIGIN });
  assert.ok(back && link.LINK_ID.test(back.id), 'a local-only link has the service shape');
});

test('share link: hostile or foreign links are refused before anything happens', () => {
  const frag = validFragment();
  const hostile = [
    ['other origin', `https://evil.example.net/d/${ID}#${frag}`],
    ['subdomain', `https://a.share.example.com/d/${ID}#${frag}`],
    ['plain http', `http://share.example.com/d/${ID}#${frag}`],
    ['other port', `https://share.example.com:8443/d/${ID}#${frag}`],
    ['user info', `https://u:p@share.example.com/d/${ID}#${frag}`],
    ['query string', `https://share.example.com/d/${ID}?x=1#${frag}`],
    ['short id', `https://share.example.com/d/w123#${frag}`],
    ['bad id prefix', `https://share.example.com/d/x${'A'.repeat(43)}#${frag}`],
    ['extra path', `https://share.example.com/d/${ID}/more#${frag}`],
    ['no fragment', `https://share.example.com/d/${ID}`],
    ['version 2', `https://share.example.com/d/${ID}#${validFragment({ v: '2' })}`],
    ['missing hash', `https://share.example.com/d/${ID}#${validFragment({ h: undefined })}`],
    ['short token', `https://share.example.com/d/${ID}#${validFragment({ t: 'AAAA' })}`],
    ['duplicate key', `https://share.example.com/d/${ID}#${frag}&t=${b64u(crypto.randomBytes(16))}`],
    ['unknown key', `https://share.example.com/d/${ID}#${frag}&x=1`],
    ['five addresses', `https://share.example.com/d/${ID}#${frag}&a=${Array.from({ length: 5 }, (_, i) => `10.20.30.${i + 1}:40000`).join(',')}`],
    ['host name address', `https://share.example.com/d/${ID}#${frag}&a=printer.local:40000`],
    ['too long', `https://share.example.com/d/${ID}#${frag}${'&'.repeat(3000)}`],
    ['not a string', 42],
  ];
  for (const [why, raw] of hostile) assert.equal(link.parseShareLink(raw, { origin: ORIGIN }), null, why);
  assert.equal(link.parseShareLink(`https://share.example.com/d/${ID}#${frag}`, { origin: '' }), null, 'no origin configured');
});

test('share link: only a few private addresses of our own subnets, on high ports', () => {
  const locals = [{ ip: '10.20.30.10', netmask: '255.255.255.0' }];
  const addrs = [
    { host: '10.20.30.20', port: 40000 },
    { host: '10.20.30.20', port: 40000 }, // duplicate
    { host: '10.20.31.20', port: 40000 }, // other subnet
    { host: '8.8.8.8', port: 40000 }, // public
    { host: '10.20.30.21', port: 445 }, // privileged port
    { host: '127.0.0.1', port: 40000 }, // loopback
    { host: '10.20.30.22', port: 40001 },
    { host: '10.20.30.23', port: 40002 },
    { host: '10.20.30.24', port: 40003 },
    { host: '10.20.30.25', port: 40004 },
  ];
  assert.deepEqual(link.filterAddresses(addrs, locals), [
    { host: '10.20.30.20', port: 40000 },
    { host: '10.20.30.22', port: 40001 },
    { host: '10.20.30.23', port: 40002 },
    { host: '10.20.30.24', port: 40003 },
  ]);
  assert.deepEqual(link.filterAddresses([{ host: '127.0.0.1', port: 40000 }], locals, { allowLoopback: true }), [{ host: '127.0.0.1', port: 40000 }]);
  assert.deepEqual(link.filterAddresses(addrs, []), [], 'no private interface: nothing is tried');
});

// ---- type policy ------------------------------------------------------------------------------
test('share policy: programs, scripts, pages and archives of programs are refused', async () => {
  const dir = tmpDir('policy');
  const put = (name, data) => {
    const p = path.join(dir, name);
    fs.writeFileSync(p, data);
    return p;
  };
  assert.equal(await policy.vetFile(put('notes.txt', 'hello'), 'notes.txt'), null);
  assert.equal(await policy.vetFile(put('a.exe', 'hello'), 'setup.exe'), 'extension');
  assert.equal(await policy.vetFile(put('b.txt', Buffer.from([0x4d, 0x5a, 0x90, 0])), 'b.txt'), 'windows-program');
  assert.equal(await policy.vetFile(put('c.txt', '<!doctype html><p>x'), 'c.txt'), 'web-page');
  assert.equal(await policy.vetFile(put('d.txt', '#!/bin/sh\necho'), 'd.txt'), 'script');
  // a zip whose central directory lists "run.exe"
  const name = Buffer.from('run.exe');
  const central = Buffer.alloc(46);
  central.writeUInt32LE(0x02014b50, 0);
  central.writeUInt16LE(name.length, 28);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(1, 10);
  end.writeUInt32LE(central.length + name.length, 12);
  end.writeUInt32LE(4, 16);
  const zip = Buffer.concat([Buffer.from([0x50, 0x4b, 0x03, 0x04]), central, name, end]);
  assert.equal(await policy.vetFile(put('e.zip', zip), 'e.zip'), 'program');
});

// ---- mDNS tag ---------------------------------------------------------------------------------
test('share link: the mDNS record names the open shares, not the device', () => {
  const t1 = link.discoveryTag(crypto.randomBytes(16));
  const t2 = link.discoveryTag(crypto.randomBytes(16));
  const adv = new mdns.Advertiser({ ips: ['10.20.30.10'], port: 40000, tags: [t1, t2, 'not valid!'] });
  const recs = adv.records('10.20.30.10');
  const txt = recs.find((r) => r.type === mdns.T.TXT);
  assert.deepEqual(txt.data, ['v=1', `s=${t1}`, `s=${t2}`]);
  const found = mdns.candidatesFrom(recs);
  assert.deepEqual(found[0].tags, [t1, t2], 'an older share stays findable');
  const plain = new mdns.Advertiser({ ips: ['10.20.30.10'], port: 40000 });
  assert.deepEqual(plain.records('10.20.30.10').find((r) => r.type === mdns.T.TXT).data, ['v=1']);
});

// ---- direct fetch ------------------------------------------------------------------------------
async function sharing({ data = crypto.randomBytes(300 * 1024), name = 'photo.jpg', opts = {} } = {}) {
  const src = tmpDir('src');
  const file = path.join(src, name);
  fs.writeFileSync(file, data);
  const marked = [];
  const A = makeNode();
  const B = makeNode(marked);
  const addrs = await A.listen([HOST]);
  const sh = await A.openShare(file, opts);
  const url = link.buildShareLink({ base: `${ORIGIN}/d/${ID}`, token: sh.token, senderId: A.id, sha256: sh.sha256 });
  const parsed = link.parseShareLink(url, { origin: ORIGIN });
  const dest = tmpDir('dest');
  return { A, B, addrs, sh, parsed, dest, data, marked, close: async () => { await A.close(); await B.close(); } };
}

test('share link: fetched directly, intact, without any pairing', async () => {
  const s = await sharing();
  try {
    const counted = new Promise((r) => s.A.once('share-fetched', r));
    const got = await s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s.dest }) });
    await counted; // the sender counts the fetch once the receiver said goodbye
    assert.ok(fs.readFileSync(got.file).equals(s.data));
    assert.equal(path.basename(got.file), 'photo.jpg');
    assert.deepEqual(s.marked, [got.file], 'marked as coming from elsewhere');
    assert.equal(s.A.peers.list().length, 0, 'no pairing on the sender');
    assert.equal(s.B.peers.list().length, 0, 'no pairing on the receiver');
    const [listed] = s.A.listShares();
    assert.equal(listed.fetches.length, 1);
    assert.equal(listed.remaining, 4);
    assert.equal(listed.token, undefined, 'the token is never listed');
  } finally {
    await s.close();
  }
});

test('share link: another device behind the address is never talked to', async () => {
  const s = await sharing();
  try {
    const forged = { ...s.parsed, senderId: crypto.randomBytes(32) };
    await assert.rejects(s.B.fetchShare(forged, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s.dest }) }), (e) => e.code === 'unexpected-identity');
    assert.deepEqual(fs.readdirSync(s.dest), []);
  } finally {
    await s.close();
  }
});

test('share link: a wrong token is refused and counted', async () => {
  const s = await sharing();
  try {
    const wrong = { ...s.parsed, token: crypto.randomBytes(16) };
    await assert.rejects(s.B.fetchShare(wrong, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s.dest }) }), (e) => e.code === 'fetch-refused');
    // the share name is derived from the token: a wrong token does not even find the share
    assert.deepEqual(fs.readdirSync(s.dest), []);
  } finally {
    await s.close();
  }
});

test('share link: a proof made for another device is worthless here', async () => {
  const s = await sharing();
  try {
    const C = makeNode();
    // C replays the proof B would send (bound to B's key) on its own connection
    const mac = link.fetchMac(s.parsed.token, s.A.id, s.B.id).toString('hex');
    const conn = await channel.connect({ identity: C.identity, host: HOST, port: s.addrs[0].port, expectedId: s.A.id });
    await conn.send({ t: 'hello', proto: 'kaona-lan/1', op: 'fetch', share: link.shareTag(s.parsed.token).toString('hex'), mac, caps: [] });
    const reply = await conn.next(['hello', 'fetch-no']);
    assert.equal(reply.t, 'fetch-no');
    assert.equal(reply.reason, 'bad-link');
    conn.destroy();
    await C.close();
  } finally {
    await s.close();
  }
});

test('share link: single use, then used; closed and expired shares are gone', async () => {
  const s = await sharing({ opts: { single: true } });
  try {
    const counted = new Promise((r) => s.A.once('share-fetched', r));
    await s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s.dest }) });
    await counted;
    assert.equal(s.A.listShares().length, 0, 'a single-use share closes after one fetch');
    await assert.rejects(s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: tmpDir('again') }) }), (e) => e.code === 'channel-closed' || e.code === 'fetch-refused' || /closed|connect/.test(e.code));
  } finally {
    await s.close();
  }

  let t = 0;
  const s2 = await sharing({ opts: { ttlMs: 5000, maxFetches: 3 } });
  try {
    s2.A.now = () => Date.now() + t;
    // keep a second share open so the node still accepts unknown keys
    const other = path.join(tmpDir('other'), 'b.txt');
    fs.writeFileSync(other, 'other');
    await s2.A.openShare(other, { ttlMs: 60 * 60 * 1000 });
    t = 10_000;
    await assert.rejects(s2.B.fetchShare(s2.parsed, s2.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s2.dest }) }), (e) => e.code === 'fetch-refused' && /gone/.test(e.message));
    t = 0;
  } finally {
    await s2.close();
  }

  const s3 = await sharing();
  try {
    const keep = path.join(tmpDir('keep'), 'c.txt');
    fs.writeFileSync(keep, 'keep');
    await s3.A.openShare(keep);
    s3.A.closeShare(s3.sh.key);
    await assert.rejects(s3.B.fetchShare(s3.parsed, s3.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s3.dest }) }), (e) => e.code === 'fetch-refused' && /gone/.test(e.message));
  } finally {
    await s3.close();
  }
});

test('share link: a file that is not the one the link names is not kept', async () => {
  const s = await sharing();
  try {
    const lying = { ...s.parsed, sha256: crypto.randomBytes(32) };
    await assert.rejects(s.B.fetchShare(lying, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s.dest }) }), (e) => e.code === 'link-hash-mismatch');
    assert.deepEqual(fs.readdirSync(s.dest), [], 'nothing left, not even a temporary file');
  } finally {
    await s.close();
  }
});

test('share link: a type the service refuses is refused directly too', async () => {
  const s = await sharing({ data: Buffer.from('<html><script>alert(1)</script>'), name: 'invoice.txt' });
  try {
    await assert.rejects(s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true, confirm: async () => ({ accept: true, destDir: s.dest }) }), (e) => e.code === 'type-refused');
    assert.deepEqual(fs.readdirSync(s.dest), []);
  } finally {
    await s.close();
  }
});

test('share link: nobody may connect when no share, pairing or peer is open', async () => {
  const A = makeNode();
  const B = makeNode();
  const addrs = await A.listen([HOST]);
  try {
    await assert.rejects(
      (async () => {
        const conn = await channel.connect({ identity: B.identity, host: HOST, port: addrs[0].port, expectedId: A.id });
        await conn.send({ t: 'hello', proto: 'kaona-lan/1', op: 'fetch', share: '0'.repeat(32), mac: '0'.repeat(64), caps: [] });
        await conn.next(['hello', 'fetch-no']);
      })()
    );
  } finally {
    await A.close();
    await B.close();
  }
});

test('ping: a paired device answers, an unpaired key does not', async () => {
  const A = makeNode();
  const B = makeNode();
  const addrs = await A.listen([HOST]);
  await B.listen([HOST]);
  try {
    const { uri } = A.openPairing('qr');
    await B.pairFromUri(uri);
    await new Promise((r) => setTimeout(r, 30));
    const aHex = A.id.toString('hex');
    assert.equal(await B.ping(aHex, addrs), true);
    assert.equal(await B.ping(aHex, [{ host: HOST, port: 1 }]), false, 'nothing there');
    const C = makeNode();
    assert.equal(await C.ping(aHex, addrs), false, 'not paired: not even tried');
    await C.close();
  } finally {
    await A.close();
    await B.close();
  }
});

test('share link: the person sees the name and size, and may say no', async () => {
  const s = await sharing();
  try {
    const seen = [];
    await assert.rejects(
      s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true, confirm: async (req) => (seen.push(req), { accept: false }) }),
      (e) => e.code === 'fetch-failed'
    );
    assert.equal(seen.length, 1);
    assert.equal(seen[0].name, 'photo.jpg');
    assert.equal(seen[0].size, s.data.length);
    assert.deepEqual(fs.readdirSync(s.dest), []);
    await assert.rejects(s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true }), (e) => e.code === 'no-confirm');
  } finally {
    await s.close();
  }
});

test('share link: a hidden file name is refused before anything is written', async () => {
  const s = await sharing({ data: Buffer.from('export X=1'), name: '.zshenv' });
  try {
    let asked = false;
    await assert.rejects(
      s.B.fetchShare(s.parsed, s.addrs, { allowLoopback: true, confirm: async () => ((asked = true), { accept: true, destDir: s.dest }) }),
      (e) => e.code === 'fetch-failed'
    );
    assert.equal(asked, false, 'not even shown');
    assert.deepEqual(fs.readdirSync(s.dest), []);
  } finally {
    await s.close();
  }
});

test('share link: addresses outside our subnets are never tried', async () => {
  const s = await sharing();
  try {
    const confirm = async () => ({ accept: true, destDir: s.dest });
    await assert.rejects(s.B.fetchShare(s.parsed, s.addrs, { confirm }), (e) => e.code === 'no-address', 'loopback refused by default');
    await assert.rejects(
      s.B.fetchShare(s.parsed, [{ host: '203.0.113.7', port: 40000 }], { confirm, allowLoopback: true }),
      (e) => e.code === 'no-address'
    );
  } finally {
    await s.close();
  }
});
