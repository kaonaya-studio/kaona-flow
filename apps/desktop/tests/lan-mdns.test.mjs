// kaona-lan/1 discovery. No real multicast in tests:
// the advertiser and the browser talk over an in-memory bus.
import test from 'node:test';
import assert from 'node:assert/strict';
import EventEmitter from 'node:events';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const mdns = require('../electron/lan/mdns.cjs');

function makeBus() {
  const sockets = new Set();
  let nextPort = 50000;
  const sent = [];
  const createSocket = () => {
    const s = new EventEmitter();
    s.bound = null;
    s.bind = (opts, cb) => {
      s.bound = { address: opts.address === '0.0.0.0' ? '192.168.5.10' : opts.address, port: opts.port || nextPort++ };
      sockets.add(s);
      cb();
    };
    s.addMembership = () => {};
    s.setMulticastInterface = () => {};
    s.setMulticastTTL = () => {};
    s.setMulticastLoopback = () => {};
    s.send = (buf, port, address, cb) => {
      sent.push({ buf, port, address, from: s.bound });
      for (const o of sockets) {
        if (o === s) continue;
        if (address === mdns.MDNS_ADDR ? o.bound.port === mdns.MDNS_PORT : o.bound.port === port) {
          setImmediate(() => o.emit('message', buf, { address: s.bound.address, port: s.bound.port }));
        }
      }
      if (cb) setImmediate(cb);
    };
    s.close = () => sockets.delete(s);
    return s;
  };
  return { createSocket, sent, sockets };
}

test('mdns: codec round trip with all record types', () => {
  const pkt = mdns.encodePacket({
    response: true,
    answers: [
      { name: mdns.SERVICE, type: mdns.T.PTR, data: `abc.${mdns.SERVICE}` },
      { name: `abc.${mdns.SERVICE}`, type: mdns.T.SRV, data: { port: 40123, target: 'kaona-abc.local' } },
      { name: `abc.${mdns.SERVICE}`, type: mdns.T.TXT, data: ['v=1'] },
      { name: 'kaona-abc.local', type: mdns.T.A, data: '192.168.5.10' },
    ],
  });
  const parsed = mdns.parsePacket(pkt);
  assert.equal(parsed.response, true);
  assert.deepEqual(mdns.candidatesFrom(parsed.records), [{ host: '192.168.5.10', port: 40123, instance: `abc.${mdns.SERVICE}` }]);
});

test('mdns: only private IPv4, complete chains, v=1', () => {
  const recs = (ip, txt = ['v=1']) =>
    mdns.parsePacket(
      mdns.encodePacket({
        response: true,
        answers: [
          { name: mdns.SERVICE, type: mdns.T.PTR, data: `x.${mdns.SERVICE}` },
          { name: `x.${mdns.SERVICE}`, type: mdns.T.SRV, data: { port: 1234, target: 'h.local' } },
          { name: `x.${mdns.SERVICE}`, type: mdns.T.TXT, data: txt },
          { name: 'h.local', type: mdns.T.A, data: ip },
        ],
      })
    ).records;
  assert.deepEqual(mdns.candidatesFrom(recs('8.8.8.8')), []);
  assert.deepEqual(mdns.candidatesFrom(recs('192.168.5.1', ['v=2'])), []);
  assert.equal(mdns.candidatesFrom(recs('10.1.2.3')).length, 1);
});

test('mdns: hostile packets: loops, forward pointers, huge counts, truncation, 30 000 mutations', () => {
  const loop = Buffer.concat([Buffer.from([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]), Buffer.from([0xc0, 12, 0, 12, 0, 1])]);
  assert.throws(() => mdns.parsePacket(loop), mdns.DnsError);
  const counts = Buffer.from([0, 0, 0x84, 0, 0xff, 0xff, 0, 0, 0, 0, 0, 0]);
  assert.throws(() => mdns.parsePacket(counts), mdns.DnsError);
  assert.throws(() => mdns.parsePacket(Buffer.alloc(9001)), mdns.DnsError);
  assert.throws(() => mdns.parsePacket(Buffer.alloc(5)), mdns.DnsError);
  const good = mdns.encodePacket({ response: true, answers: [{ name: mdns.SERVICE, type: mdns.T.PTR, data: `a.${mdns.SERVICE}` }, { name: 'h.local', type: mdns.T.A, data: '192.168.5.1' }] });
  let seed = 7;
  const rnd = (n) => {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return seed % n;
  };
  for (let i = 0; i < 30000; i += 1) {
    const m = Buffer.from(good.subarray(0, 1 + rnd(good.length)));
    for (let k = 0; k < 1 + rnd(5); k += 1) m[rnd(m.length)] = rnd(256);
    try {
      mdns.candidatesFrom(mdns.parsePacket(m).records);
    } catch (err) {
      assert.ok(err instanceof mdns.DnsError, `only DnsError, got ${err && err.constructor.name}: ${err && err.message}`);
    }
  }
});

test('mdns: advertiser answers a browse, TXT holds only v=1, names random per session', async () => {
  const bus = makeBus();
  const adv = new mdns.Advertiser({ ips: ['192.168.5.10'], port: 40123, createSocket: bus.createSocket });
  await adv.start();
  try {
    const found = await mdns.browse({ ips: ['192.168.5.1'], ms: 400, createSocket: bus.createSocket });
    assert.deepEqual(found, [{ host: '192.168.5.10', port: 40123 }]);
    // everything the advertiser sent: no stable id, no machine name
    for (const s of bus.sent.filter((x) => x.from.port === mdns.MDNS_PORT)) {
      const p = mdns.parsePacket(s.buf);
      for (const r of p.records) {
        if (r.type === mdns.T.TXT) assert.deepEqual(r.data, ['v=1']);
        if (typeof r.name === 'string') assert.match(r.name.toLowerCase(), /^([0-9a-f]{12}\._kaonalan\._tcp\.local|_kaonalan\._tcp\.local|kaona-[0-9a-f]{12}\.local)$/);
      }
    }
    const other = new mdns.Advertiser({ ips: ['192.168.5.10'], port: 40123, createSocket: bus.createSocket });
    assert.notEqual(other.instance, adv.instance);
  } finally {
    adv.stop();
  }
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(bus.sockets.size, 0, 'sockets closed after the goodbye');
  // a goodbye (TTL 0) was sent
  const last = mdns.parsePacket(bus.sent.at(-1).buf);
  assert.ok(last.records.every((r) => r.ttl === 0));
});

test('mdns: a bind error never hangs visibility nor browsing', async () => {
  const failing = () => {
    const s = new EventEmitter();
    s.bind = () => setImmediate(() => s.emit('error', Object.assign(new Error('EADDRINUSE'), { code: 'EADDRINUSE' })));
    s.close = () => {};
    return s;
  };
  const adv = new mdns.Advertiser({ ips: ['192.168.5.10'], port: 1, createSocket: failing });
  assert.equal(await adv.start(), 0);
  adv.stop();
  assert.deepEqual(await mdns.browse({ ips: ['192.168.5.10'], ms: 10, createSocket: failing }), []);
});

test('mdns: advertising stops by itself', async () => {
  const bus = makeBus();
  let reason = null;
  const adv = new mdns.Advertiser({ ips: ['192.168.5.10'], port: 1, createSocket: bus.createSocket, maxMs: 30, onStop: (r) => (reason = r) });
  await adv.start();
  await new Promise((r) => setTimeout(r, 80));
  assert.equal(reason, 'timeout');
  assert.equal(adv.stopped, true);
});

// ---- The responder answers only the local link and never throws ------------
function probeSocket() {
  const s = new EventEmitter();
  s.sent = [];
  s.bind = (opts, cb) => cb();
  s.addMembership = () => {};
  s.setMulticastInterface = () => {};
  s.setMulticastTTL = () => {};
  s.setMulticastLoopback = () => {};
  s.send = (buf, port, address, cb) => {
    // like dgram: port 0 throws ERR_SOCKET_BAD_PORT synchronously
    if (port === 0) throw Object.assign(new RangeError('bad port'), { code: 'ERR_SOCKET_BAD_PORT' });
    s.sent.push({ buf, port, address });
    if (cb) setImmediate(cb);
  };
  s.close = () => {};
  return s;
}
const query = () => mdns.encodePacket({ id: 7, questions: [{ name: mdns.SERVICE, type: mdns.T.PTR }] });

async function startProbe(ips = [{ ip: '192.168.5.10', netmask: '255.255.255.0' }]) {
  const sock = probeSocket();
  let clock = 1_000_000;
  const adv = new mdns.Advertiser({ ips, port: 40123, createSocket: () => sock, now: () => clock });
  await adv.start();
  sock.sent.length = 0; // forget the opening announcement
  return { sock, adv, tick: (ms) => (clock += ms) };
}

test('mdns: a query from outside the local subnet gets no answer (no reflection, no address leak)', async () => {
  const { sock, adv } = await startProbe();
  try {
    for (const address of ['203.0.113.9', '10.0.0.5', '192.168.2.20', '8.8.8.8', '::1', 'garbage']) {
      sock.emit('message', query(), { address, port: 4444 });
      sock.emit('message', query(), { address, port: mdns.MDNS_PORT });
    }
    assert.equal(sock.sent.length, 0);
  } finally {
    adv.stop();
  }
});

test('mdns: source port 0 is ignored and never throws in the main process', async () => {
  const { sock, adv } = await startProbe();
  try {
    assert.doesNotThrow(() => sock.emit('message', query(), { address: '192.168.5.1', port: 0 }));
    assert.equal(sock.sent.length, 0);
  } finally {
    adv.stop();
  }
});

test('mdns: a send error on a valid local query is caught, the handler never throws', async () => {
  const { sock, adv, tick } = await startProbe();
  try {
    sock.send = () => {
      throw Object.assign(new Error('EHOSTUNREACH'), { code: 'EHOSTUNREACH' });
    };
    assert.doesNotThrow(() => sock.emit('message', query(), { address: '192.168.5.1', port: 4444 }));
    tick(1000);
    assert.doesNotThrow(() => sock.emit('message', query(), { address: '192.168.5.1', port: mdns.MDNS_PORT }));
    assert.doesNotThrow(() => sock.emit('message', Buffer.from('garbage'), { address: '192.168.5.1', port: 4444 }));
    assert.doesNotThrow(() => sock.emit('message', 'not a buffer', null));
  } finally {
    adv.stop();
  }
});

test('mdns: at most one answer per second per interface', async () => {
  const { sock, adv, tick } = await startProbe();
  try {
    for (let i = 0; i < 50; i += 1) sock.emit('message', query(), { address: '192.168.5.1', port: 4444 });
    assert.equal(sock.sent.length, 1);
    assert.deepEqual([sock.sent[0].port, sock.sent[0].address], [4444, '192.168.5.1']);
    tick(1000);
    sock.emit('message', query(), { address: '192.168.5.1', port: mdns.MDNS_PORT });
    assert.equal(sock.sent.length, 2);
    assert.equal(sock.sent[1].address, mdns.MDNS_ADDR);
  } finally {
    adv.stop();
  }
});

test('mdns: only the own subnet is answered (a bare interface string means /24, link-local is refused)', async () => {
  const { sock, adv, tick } = await startProbe(['192.168.5.10']);
  try {
    sock.emit('message', query(), { address: '192.168.5.1', port: 4444 });
    assert.equal(sock.sent.length, 1);
    for (const address of ['169.254.10.20', '192.168.0.200', '::ffff:10.1.2.3']) {
      tick(1000);
      sock.emit('message', query(), { address, port: 4444 });
    }
    assert.equal(sock.sent.length, 1);
    tick(1000);
    sock.emit('message', query(), { address: '::ffff:192.168.5.1', port: 4444 });
    assert.equal(sock.sent.length, 2, 'IPv4-mapped form of a local source');
  } finally {
    adv.stop();
  }
});

test('mdns: with two networks, a query reaches only the socket of its own network', async () => {
  const socks = [];
  const adv = new mdns.Advertiser({
    ips: [{ ip: '192.168.5.10', netmask: '255.255.255.0' }, { ip: '10.0.0.20', netmask: '255.255.0.0' }],
    port: 40123,
    createSocket: () => {
      const s = probeSocket();
      socks.push(s);
      return s;
    },
  });
  await adv.start();
  try {
    for (const s of socks) s.sent.length = 0;
    // the OS hands every datagram to both sockets (both bound on 0.0.0.0:5353)
    for (const s of socks) s.emit('message', query(), { address: '192.168.5.1', port: 4444 });
    const answers = socks.flatMap((s) => s.sent).map((x) => mdns.parsePacket(x.buf));
    assert.equal(answers.length, 1, 'one answer, from network A only');
    const a = answers[0].records.find((r) => r.type === mdns.T.A);
    assert.equal(a.data, '192.168.5.10', 'the address of network B never leaves to network A');
  } finally {
    adv.stop();
  }
});
