'use strict';

// kaona-lan/1 discovery: DNS-SD over mDNS, service _kaonalan._tcp.
//
// - Discovery has NO trust value: it only yields candidate addresses. The identity is proven by
//   the SPKI during the TLS handshake (channel.cjs), which closes the CVE-2025-54792 class.
// - Privacy: the TXT record holds only "v=1", plus one "s=<tag>" per open share link (a value
//   derived from that link's token, so it changes with every share); the instance and host names
//   are random per session. No device id, no machine name, no account tag.
// - Advertising only while the person keeps "Be visible" open (10 minutes at most) or while a
//   share link they made is open (until it ends), never at startup. No custom broadcast: standard mDNS (224.0.0.251:5353), which iOS
//   (NWBrowser) and Android (NsdManager) speak without special entitlements.
// - Bounded parser: packet size, record counts, name length, compression pointers.
// Minimal codec written here (no node_modules in the main process).

const dgram = require('dgram');
const crypto = require('crypto');
const { parseAddress } = require('./pairing.cjs');
const { sameSubnet } = require('./interfaces.cjs');

const MDNS_ADDR = '224.0.0.251';
const MDNS_PORT = 5353;
const SERVICE = '_kaonalan._tcp.local';
// share tags in one TXT record (11 characters each: the record stays far below a packet)
const MAX_TAGS = 16;
const T = { A: 1, PTR: 12, TXT: 16, SRV: 33, ANY: 255 };
const LIMITS = Object.freeze({ maxPacket: 9000, maxRecords: 64, maxLabels: 128, maxJumps: 16, maxNameLength: 255, advertiseMs: 10 * 60 * 1000, maxResults: 32, answerEveryMs: 1000 });

/**
 * RFC 6762 §11: a query is answered only when it comes from the subnet of the interface whose
 * socket received it, from a real port (no reflection towards a spoofed or
 * remote source, no address of network B sent to network A). IPv4 link-local sources are not
 * accepted: we never listen on 169.254/16, and every socket would answer them with its own IP.
 */
function fromLocalLink(rinfo, ip, netmask) {
  if (!rinfo || !Number.isInteger(rinfo.port) || rinfo.port < 1 || rinfo.port > 65535) return false;
  return sameSubnet(String(rinfo.address || ''), ip, netmask);
}

class DnsError extends Error {}

// ---- codec -------------------------------------------------------------------------------------
function encodeName(name) {
  const parts = [];
  for (const label of name.split('.').filter(Boolean)) {
    const b = Buffer.from(label, 'utf8');
    if (b.length > 63) throw new DnsError('label');
    parts.push(Buffer.from([b.length]), b);
  }
  parts.push(Buffer.from([0]));
  return Buffer.concat(parts);
}

function decodeName(buf, offset) {
  const labels = [];
  let off = offset;
  let next = -1;
  let jumps = 0;
  let length = 0;
  for (;;) {
    if (off >= buf.length) throw new DnsError('name-bounds');
    const len = buf[off];
    if ((len & 0xc0) === 0xc0) {
      if (off + 1 >= buf.length) throw new DnsError('name-bounds');
      if (++jumps > LIMITS.maxJumps) throw new DnsError('name-loop');
      const ptr = ((len & 0x3f) << 8) | buf[off + 1];
      if (next < 0) next = off + 2;
      if (ptr >= off) throw new DnsError('name-forward-pointer'); // pointers only go backwards: no loop
      off = ptr;
      continue;
    }
    if (len & 0xc0) throw new DnsError('name-label-type');
    if (len === 0) {
      if (next < 0) next = off + 1;
      break;
    }
    if (off + 1 + len > buf.length) throw new DnsError('name-bounds');
    labels.push(buf.toString('utf8', off + 1, off + 1 + len));
    length += len + 1;
    if (labels.length > LIMITS.maxLabels || length > LIMITS.maxNameLength) throw new DnsError('name-length');
    off += 1 + len;
  }
  return { name: labels.join('.'), next };
}

function encodeRecord({ name, type, ttl = 120, flush = false, data }) {
  let rdata;
  if (type === T.A) rdata = Buffer.from(data.split('.').map(Number));
  else if (type === T.PTR) rdata = encodeName(data);
  else if (type === T.TXT) rdata = Buffer.concat(data.map((s) => Buffer.concat([Buffer.from([Buffer.byteLength(s)]), Buffer.from(s)])));
  else if (type === T.SRV) {
    const head = Buffer.alloc(6);
    head.writeUInt16BE(0, 0);
    head.writeUInt16BE(0, 2);
    head.writeUInt16BE(data.port, 4);
    rdata = Buffer.concat([head, encodeName(data.target)]);
  } else throw new DnsError('type');
  const fixed = Buffer.alloc(10);
  fixed.writeUInt16BE(type, 0);
  fixed.writeUInt16BE(flush ? 0x8001 : 0x0001, 2);
  fixed.writeUInt32BE(ttl, 4);
  fixed.writeUInt16BE(rdata.length, 8);
  return Buffer.concat([encodeName(name), fixed, rdata]);
}

function encodePacket({ id = 0, response = false, questions = [], answers = [] }) {
  const h = Buffer.alloc(12);
  h.writeUInt16BE(id, 0);
  h.writeUInt16BE(response ? 0x8400 : 0, 2);
  h.writeUInt16BE(questions.length, 4);
  h.writeUInt16BE(answers.length, 6);
  const qs = questions.map((q) => {
    const tail = Buffer.alloc(4);
    tail.writeUInt16BE(q.type, 0);
    tail.writeUInt16BE(q.unicast ? 0x8001 : 0x0001, 2);
    return Buffer.concat([encodeName(q.name), tail]);
  });
  return Buffer.concat([h, ...qs, ...answers.map(encodeRecord)]);
}

/** Parses a packet within the limits, or throws DnsError. */
function parsePacket(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 12 || buf.length > LIMITS.maxPacket) throw new DnsError('size');
  const flags = buf.readUInt16BE(2);
  const counts = [4, 6, 8, 10].map((o) => buf.readUInt16BE(o));
  if (counts.some((c) => c > LIMITS.maxRecords) || counts.reduce((a, b) => a + b, 0) > LIMITS.maxRecords) throw new DnsError('counts');
  let off = 12;
  const questions = [];
  for (let i = 0; i < counts[0]; i += 1) {
    const n = decodeName(buf, off);
    if (n.next + 4 > buf.length) throw new DnsError('bounds');
    questions.push({ name: n.name, type: buf.readUInt16BE(n.next), unicast: Boolean(buf.readUInt16BE(n.next + 2) & 0x8000) });
    off = n.next + 4;
  }
  const records = [];
  for (let i = 0; i < counts[1] + counts[2] + counts[3]; i += 1) {
    const n = decodeName(buf, off);
    if (n.next + 10 > buf.length) throw new DnsError('bounds');
    const type = buf.readUInt16BE(n.next);
    const ttl = buf.readUInt32BE(n.next + 4);
    const rdlen = buf.readUInt16BE(n.next + 8);
    const start = n.next + 10;
    if (start + rdlen > buf.length) throw new DnsError('bounds');
    const rec = { name: n.name, type, ttl };
    if (type === T.A && rdlen === 4) rec.data = [...buf.subarray(start, start + 4)].join('.');
    else if (type === T.PTR) rec.data = decodeName(buf, start).name;
    else if (type === T.SRV && rdlen >= 7) rec.data = { port: buf.readUInt16BE(start + 4), target: decodeName(buf, start + 6).name };
    else if (type === T.TXT) {
      const strings = [];
      for (let p = start; p < start + rdlen && strings.length < 16; ) {
        const l = buf[p];
        if (p + 1 + l > start + rdlen) throw new DnsError('txt');
        strings.push(buf.toString('utf8', p + 1, p + 1 + l));
        p += 1 + l;
      }
      rec.data = strings;
    }
    records.push(rec);
    off = start + rdlen;
  }
  return { id: buf.readUInt16BE(0), response: Boolean(flags & 0x8000), questions, records };
}

const lower = (s) => String(s).toLowerCase();

/**
 * Candidates from parsed responses: [{ host, port }] for every complete PTR → SRV → A chain of
 * our service with TXT v=1, private IPv4 only. Nothing here is trusted.
 */
function candidatesFrom(records) {
  const ptrs = records.filter((r) => r.type === T.PTR && lower(r.name) === SERVICE && r.ttl > 0).map((r) => lower(r.data));
  const out = [];
  for (const inst of ptrs) {
    const srv = records.find((r) => r.type === T.SRV && lower(r.name) === inst && r.data);
    const txt = records.find((r) => r.type === T.TXT && lower(r.name) === inst);
    if (!srv || !txt || !Array.isArray(txt.data) || !txt.data.includes('v=1')) continue;
    const tags = txt.data
      .filter((x) => typeof x === 'string' && /^s=[A-Za-z0-9_-]{1,22}$/.test(x))
      .slice(0, MAX_TAGS)
      .map((x) => x.slice(2));
    for (const a of records.filter((r) => r.type === T.A && lower(r.name) === lower(srv.data.target))) {
      const addr = parseAddress(`${a.data}:${srv.data.port}`);
      if (addr) out.push({ ...addr, instance: inst, ...(tags.length ? { tags } : {}) });
    }
  }
  return out;
}

// ---- advertiser and browser ---------------------------------------------------------------------
const defaultSocket = () => dgram.createSocket({ type: 'udp4', reuseAddr: true });

/** Binds, resolving false (and closing the socket) on error or after 3 s instead of hanging. */
function bindSocket(sock, opts) {
  return new Promise((resolve) => {
    let done = false;
    const finish = (ok) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      if (!ok) {
        try {
          sock.close();
        } catch {
          // never bound
        }
      }
      resolve(ok);
    };
    const timer = setTimeout(() => finish(false), 3000);
    sock.once('error', () => finish(false));
    try {
      sock.bind(opts, () => finish(true));
    } catch {
      finish(false);
    }
  });
}

/**
 * Answers queries for our service on each interface `ips`, for `port`, until stop() or
 * LIMITS.advertiseMs. Instance and host names are random for this session. Only queries from the
 * interface's own link are answered, at most one answer per LIMITS.answerEveryMs and interface,
 * and nothing in the socket handler can throw into the main process.
 * opts: { ips: [{ ip, netmask } | string (netmask 255.255.255.0)], port, tags?, createSocket?, maxMs?, onStop?(reason), now? }
 * `tags` (open share links): each added to the TXT record as "s=<tag>", MAX_TAGS at most.
 */
class Advertiser {
  constructor({ ips, port, tags = [], createSocket = defaultSocket, maxMs = LIMITS.advertiseMs, onStop = () => {}, now = Date.now }) {
    this.tags = (Array.isArray(tags) ? tags : []).filter((t) => typeof t === 'string' && /^[A-Za-z0-9_-]{1,22}$/.test(t)).slice(0, MAX_TAGS);
    const rand = crypto.randomBytes(6).toString('hex');
    this.instance = `${rand}.${SERVICE}`;
    this.host = `kaona-${rand}.local`;
    this.ifaces = (ips || []).map((x) => (typeof x === 'string' ? { ip: x, netmask: '255.255.255.0' } : { ip: x.ip, netmask: x.netmask || '255.255.255.0' }));
    this.ips = this.ifaces.map((x) => x.ip);
    this.port = port;
    this.createSocket = createSocket;
    this.maxMs = maxMs;
    this.onStop = onStop;
    this.now = now;
    this.sockets = [];
    this.timer = null;
    this.stopped = false;
  }

  records(ip, ttl = 120) {
    return [
      { name: SERVICE, type: T.PTR, ttl: ttl === 0 ? 0 : 4500, data: this.instance },
      { name: this.instance, type: T.SRV, ttl, flush: true, data: { port: this.port, target: this.host } },
      { name: this.instance, type: T.TXT, ttl: ttl === 0 ? 0 : 4500, flush: true, data: ['v=1', ...this.tags.map((t) => `s=${t}`)] },
      { name: this.host, type: T.A, ttl, flush: true, data: ip },
    ];
  }

  wants(questions) {
    return questions.some((q) => {
      const n = lower(q.name);
      return (n === SERVICE && (q.type === T.PTR || q.type === T.ANY)) || n === this.instance || n === this.host;
    });
  }

  /** Handles one datagram on the socket of interface `ip`. Never throws. */
  onQuery(sock, state, msg, rinfo) {
    try {
      if (this.stopped || !fromLocalLink(rinfo, state.ip, state.netmask)) return;
      let pkt;
      try {
        pkt = parsePacket(msg);
      } catch {
        return;
      }
      if (pkt.response || !this.wants(pkt.questions)) return;
      const t = this.now();
      if (t - state.lastAnswer < LIMITS.answerEveryMs) return;
      state.lastAnswer = t;
      const legacy = rinfo.port !== MDNS_PORT;
      const answer = encodePacket({ id: legacy ? pkt.id : 0, response: true, answers: this.records(state.ip) });
      // legacy one-shot queriers (source port not 5353) get a unicast answer (RFC 6762 §6.7)
      if (legacy) sock.send(answer, rinfo.port, rinfo.address, () => {});
      else sock.send(answer, MDNS_PORT, MDNS_ADDR, () => {});
    } catch {
      // a closed socket, an unreachable host or a bad address: never an exception in the main process
    }
  }

  async start() {
    for (const { ip, netmask } of this.ifaces) {
      const sock = this.createSocket();
      sock.on('error', () => {});
      // a bind error (port taken without reuse, interface gone) must not hang "Be visible"
      const bound = await bindSocket(sock, { port: MDNS_PORT, address: '0.0.0.0', exclusive: false });
      if (!bound) continue;
      try {
        sock.addMembership(MDNS_ADDR, ip);
        sock.setMulticastInterface(ip);
        sock.setMulticastTTL(255);
        sock.setMulticastLoopback(true);
      } catch {
        sock.close();
        continue;
      }
      const state = { ip, netmask, lastAnswer: -Infinity };
      sock.on('message', (msg, rinfo) => this.onQuery(sock, state, msg, rinfo));
      this.sockets.push({ sock, ip });
      try {
        sock.send(encodePacket({ response: true, answers: this.records(ip) }), MDNS_PORT, MDNS_ADDR, () => {});
      } catch {
        // the announcement is a courtesy: queries are still answered
      }
    }
    this.timer = setTimeout(() => this.stop('timeout'), this.maxMs);
    if (this.timer.unref) this.timer.unref();
    return this.sockets.length;
  }

  stop(reason = 'stopped') {
    if (this.stopped) return;
    this.stopped = true;
    clearTimeout(this.timer);
    for (const { sock, ip } of this.sockets) {
      try {
        sock.send(encodePacket({ response: true, answers: this.records(ip, 0) }), MDNS_PORT, MDNS_ADDR, () => sock.close());
      } catch {
        try {
          sock.close();
        } catch {
          // already closed
        }
      }
    }
    this.sockets = [];
    this.onStop(reason);
  }
}

/**
 * One-shot browse on each interface `ips` for `ms`. Resolves unique [{ host, port }]; with `tag`,
 * only the candidates that announce that share (among others).
 */
async function browse({ ips, ms = 2500, tag = '', createSocket = defaultSocket }) {
  const found = new Map();
  const sockets = [];
  for (const ip of ips) {
    const sock = createSocket();
    sock.on('error', () => {});
    if (!(await bindSocket(sock, { port: 0, address: ip }))) continue;
    try {
      sock.setMulticastInterface(ip);
    } catch {
      // keep the default interface
    }
    sock.on('message', (msg) => {
      try {
        const pkt = parsePacket(msg);
        if (!pkt.response) return;
        for (const c of candidatesFrom(pkt.records)) {
          if (tag && !(c.tags || []).includes(tag)) continue;
          if (found.size < LIMITS.maxResults) found.set(`${c.host}:${c.port}`, { host: c.host, port: c.port });
        }
      } catch {
        // a hostile or truncated answer is ignored, never thrown into the main process
      }
    });
    sockets.push(sock);
    try {
      sock.send(encodePacket({ id: crypto.randomBytes(2).readUInt16BE(0), questions: [{ name: SERVICE, type: T.PTR }] }), MDNS_PORT, MDNS_ADDR, () => {});
    } catch {
      // this interface cannot send: the others still browse
    }
  }
  await new Promise((r) => setTimeout(r, ms));
  for (const s of sockets) {
    try {
      s.close();
    } catch {
      // already closed
    }
  }
  return [...found.values()];
}

module.exports = { Advertiser, browse, parsePacket, encodePacket, encodeName, decodeName, candidatesFrom, DnsError, SERVICE, T, LIMITS, MDNS_ADDR, MDNS_PORT };
