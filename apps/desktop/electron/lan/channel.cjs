'use strict';

// kaona-lan/1 transport: TLS 1.3 only, mutual, pinned on the SPKI.
//
// PKI validation is off (self-signed certificates) and replaced by a strict comparison of the
// SHA-256 of the peer's public key, done in the 'secureConnection' (server) and 'secureConnect'
// (client) handlers, before any application byte is read. Node does not call
// checkServerIdentity when rejectUnauthorized is false (verified in Electron 45 / BoringSSL and
// Node 22 / OpenSSL), so nothing relies on it. Session tickets are disabled and a resumed session
// is refused outright, so every connection presents and checks a certificate.

const tls = require('tls');
const crypto = require('crypto');
const { FrameReader, encodeJson, encodeChunkHeader, MAX_CHUNK } = require('./frames.cjs');
const { certFingerprint } = require('./x509.cjs');
const { normalizeIp } = require('./interfaces.cjs');

const ALPN = 'kaona-lan/1';
const DEFAULTS = Object.freeze({
  handshakeMs: 10 * 1000,
  idleMs: 30 * 1000,
  // the server gives an unknown socket this long to finish TLS, so a few silent sockets cannot
  // hold the connection slots for long
  serverHandshakeMs: 5 * 1000,
  maxConnections: 4,
  maxConnectionsPerIp: 2,
  connectionsPerMinutePerIp: 10,
  queueHighWater: 8, // frames buffered before the socket is paused
});

class LanError extends Error {
  constructor(code, detail) {
    super(detail ? `${code}: ${detail}` : code);
    this.code = code;
  }
}

/** Constant-time equality of two 32-byte ids (false on any length mismatch). */
function sameId(a, b) {
  return Buffer.isBuffer(a) && Buffer.isBuffer(b) && a.length === 32 && b.length === 32 && crypto.timingSafeEqual(a, b);
}

/**
 * Checks a freshly secured socket. Returns the peer id (Buffer) or throws LanError:
 * TLS 1.3 only, our ALPN, no resumed session, a client/server certificate present.
 */
function checkSecuredSocket(socket) {
  if (socket.getProtocol() !== 'TLSv1.3') throw new LanError('tls-version');
  if (socket.alpnProtocol !== ALPN) throw new LanError('alpn');
  if (socket.isSessionReused()) throw new LanError('session-resumed');
  const x = typeof socket.getPeerX509Certificate === 'function' ? socket.getPeerX509Certificate() : undefined;
  if (!x) throw new LanError('no-certificate');
  return certFingerprint(x);
}

const baseTls = (identity) => ({
  key: identity.keyPem,
  cert: identity.certPem,
  minVersion: 'TLSv1.3',
  maxVersion: 'TLSv1.3',
  ALPNProtocols: [ALPN],
});

/**
 * A verified connection: JSON messages and binary chunks, with backpressure both ways.
 * `peerId` is the verified SPKI hash; `role` is 'server' or 'client'.
 */
class Conn {
  constructor(socket, peerId, { idleMs = DEFAULTS.idleMs, queueHighWater = DEFAULTS.queueHighWater } = {}) {
    this.socket = socket;
    this.peerId = peerId;
    this.remoteIp = normalizeIp(socket.remoteAddress);
    this.reader = new FrameReader();
    this.queue = [];
    this.waiter = null;
    this.closedError = null;
    this.highWater = queueHighWater;
    socket.setNoDelay(true);
    this.idleMs = idleMs;
    socket.setTimeout(idleMs);
    socket.on('timeout', () => this.destroy(new LanError('idle-timeout')));
    socket.on('data', (buf) => {
      let frames;
      try {
        frames = this.reader.push(buf);
      } catch (err) {
        this.destroy(new LanError(err.code || 'bad-frame'));
        return;
      }
      for (const f of frames) this.queue.push(f);
      if (this.queue.length >= this.highWater) socket.pause();
      this.flush();
    });
    socket.on('error', (err) => this.fail(new LanError('socket', err.code || err.message)));
    socket.on('close', () => this.fail(new LanError('closed')));
    socket.on('end', () => this.fail(new LanError('closed')));
  }

  fail(err) {
    if (!this.closedError) this.closedError = err;
    this.flush();
  }

  flush() {
    if (!this.waiter) return;
    if (this.queue.length) {
      const { resolve } = this.waiter;
      this.waiter = null;
      const f = this.queue.shift();
      if (this.queue.length < this.highWater / 2 && this.socket.isPaused()) this.socket.resume();
      resolve(f);
    } else if (this.closedError) {
      const { reject } = this.waiter;
      this.waiter = null;
      reject(this.closedError);
    }
  }

  /** Next frame ({type:'json',msg} | {type:'chunk',data}); rejects when the connection ends. */
  nextFrame() {
    if (this.waiter) return Promise.reject(new LanError('concurrent-read'));
    return new Promise((resolve, reject) => {
      this.waiter = { resolve, reject };
      this.flush();
    });
  }

  /** Next JSON message; a binary chunk here is a protocol violation. `expect` restricts `t`. */
  async next(expect) {
    const f = await this.nextFrame();
    if (f.type !== 'json') {
      this.destroy(new LanError('unexpected-chunk'));
      throw new LanError('unexpected-chunk');
    }
    if (expect && !(Array.isArray(expect) ? expect : [expect]).includes(f.msg.t)) {
      this.destroy(new LanError('unexpected-message', f.msg.t));
      throw new LanError('unexpected-message', f.msg.t);
    }
    return f.msg;
  }

  write(buf) {
    if (this.closedError || this.socket.destroyed) return Promise.reject(this.closedError || new LanError('closed'));
    if (this.socket.write(buf)) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const onDrain = () => {
        cleanup();
        resolve();
      };
      const onClose = () => {
        cleanup();
        reject(this.closedError || new LanError('closed'));
      };
      const cleanup = () => {
        this.socket.off('drain', onDrain);
        this.socket.off('close', onClose);
      };
      this.socket.on('drain', onDrain);
      this.socket.on('close', onClose);
    });
  }

  send(msg) {
    return this.write(encodeJson(msg));
  }

  async sendChunk(data) {
    for (let off = 0; off < data.length; off += MAX_CHUNK) {
      const part = data.subarray(off, Math.min(data.length, off + MAX_CHUNK));
      await this.write(Buffer.concat([encodeChunkHeader(part.length), part]));
    }
  }

  /** Longer inactivity allowance while a person decides (consent, pairing), then back to normal. */
  setIdle(ms) {
    this.socket.setTimeout(ms || this.idleMs);
  }

  /** Graceful end after the pending writes. */
  end() {
    if (!this.socket.destroyed) this.socket.end();
  }

  destroy(err) {
    this.fail(err || new LanError('closed'));
    if (!this.socket.destroyed) this.socket.destroy();
  }

  get closed() {
    return Boolean(this.closedError) || this.socket.destroyed;
  }
}

/**
 * Server. opts: {
 *   identity, host, port = 0,
 *   classify(peerId: Buffer, remoteIp) => 'peer' | 'pairing' | 'share' | null   (null: closed at once)
 *   onConn(conn, kind) => void,
 *   limits?: partial DEFAULTS, now?: () => ms
 * }
 */
function createServer({ identity, classify, onConn, limits = {}, now = Date.now }) {
  const L = { ...DEFAULTS, ...limits };
  const recent = new Map(); // ip -> [timestamps]
  const openPerIp = new Map(); // ip -> open sockets
  let open = 0;
  const server = tls.createServer({
    ...baseTls(identity),
    requestCert: true,
    rejectUnauthorized: false,
    handshakeTimeout: Math.min(L.handshakeMs, L.serverHandshakeMs),
    secureOptions: crypto.constants.SSL_OP_NO_TICKET,
    sessionTimeout: 0,
  });
  server.on('connection', (raw) => {
    const ip = normalizeIp(raw.remoteAddress);
    const t = now();
    const list = (recent.get(ip) || []).filter((x) => t - x < 60 * 1000);
    list.push(t);
    recent.set(ip, list);
    if (recent.size > 256) for (const [k, v] of recent) if (!v.some((x) => t - x < 60 * 1000)) recent.delete(k);
    const mine = openPerIp.get(ip) || 0;
    if (open >= L.maxConnections || mine >= L.maxConnectionsPerIp || list.length > L.connectionsPerMinutePerIp) {
      raw.destroy();
      return;
    }
    open += 1;
    openPerIp.set(ip, mine + 1);
    raw.once('close', () => {
      open -= 1;
      const left = (openPerIp.get(ip) || 1) - 1;
      if (left > 0) openPerIp.set(ip, left);
      else openPerIp.delete(ip);
    });
  });
  server.on('secureConnection', (socket) => {
    let peerId;
    let kind;
    try {
      peerId = checkSecuredSocket(socket);
      kind = classify(peerId, normalizeIp(socket.remoteAddress));
    } catch {
      kind = null;
    }
    if (kind !== 'peer' && kind !== 'pairing' && kind !== 'share') {
      socket.destroy();
      return;
    }
    if (kind === 'peer') {
      // a paired key proved itself: its connections (a reachability probe, then the transfer)
      // do not use up the per-minute budget meant for unknown sockets
      const list = recent.get(normalizeIp(socket.remoteAddress));
      if (list && list.length) list.pop();
    }
    const conn = new Conn(socket, peerId, L);
    try {
      onConn(conn, kind);
    } catch {
      conn.destroy();
    }
  });
  server.on('tlsClientError', () => {});
  server.on('error', () => {});
  return server;
}

/**
 * Client. Resolves a verified Conn. `expectedId` (Buffer) is mandatory except in code-pairing
 * mode (`acceptAnyId: true`), where the caller compares codes before trusting anything.
 */
function connect({ identity, host, port, expectedId, acceptAnyId = false, limits = {} }) {
  const L = { ...DEFAULTS, ...limits };
  if (!acceptAnyId && !(Buffer.isBuffer(expectedId) && expectedId.length === 32)) {
    return Promise.reject(new LanError('no-expected-id'));
  }
  return new Promise((resolve, reject) => {
    let settled = false;
    const socket = tls.connect({
      ...baseTls(identity),
      host,
      port,
      rejectUnauthorized: false,
      // no session reuse: every connection is a full handshake with certificates
    });
    const timer = setTimeout(() => done(new LanError('handshake-timeout')), L.handshakeMs);
    const done = (err, conn) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (err) {
        socket.destroy();
        reject(err);
      } else resolve(conn);
    };
    socket.once('error', (err) => done(new LanError('connect', err.code || err.message)));
    socket.once('close', () => done(new LanError('closed-during-handshake')));
    socket.once('secureConnect', () => {
      let peerId;
      try {
        peerId = checkSecuredSocket(socket);
      } catch (err) {
        done(err);
        return;
      }
      if (!acceptAnyId && !sameId(peerId, expectedId)) {
        done(new LanError('unexpected-identity')); // a discovered address proves nothing
        return;
      }
      done(null, new Conn(socket, peerId, L));
    });
  });
}

module.exports = { createServer, connect, Conn, LanError, sameId, checkSecuredSocket, ALPN, DEFAULTS };
