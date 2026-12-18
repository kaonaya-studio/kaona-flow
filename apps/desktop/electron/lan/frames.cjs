'use strict';

// kaona-lan/1 application frames, carried inside TLS:
//   u8 type ‖ u32 big-endian length ‖ payload
//   type 1 = JSON message (an object with a string `t`), at most 64 KiB
//   type 2 = binary chunk of file data, at most 1 MiB
// The length is checked against the limit of its type as soon as the 5-byte header is in, before
// anything is buffered for it: a hostile peer cannot make us allocate more than one frame.

const FRAME_JSON = 1;
const FRAME_CHUNK = 2;
const MAX_JSON = 64 * 1024;
const MAX_CHUNK = 1024 * 1024;
const HEADER = 5;

class FrameError extends Error {
  constructor(code) {
    super(code);
    this.code = code;
  }
}

function encodeJson(obj) {
  const body = Buffer.from(JSON.stringify(obj), 'utf8');
  if (body.length > MAX_JSON) throw new FrameError('frame-too-large');
  const head = Buffer.alloc(HEADER);
  head[0] = FRAME_JSON;
  head.writeUInt32BE(body.length, 1);
  return Buffer.concat([head, body]);
}

function encodeChunkHeader(length) {
  if (!Number.isInteger(length) || length <= 0 || length > MAX_CHUNK) throw new FrameError('frame-too-large');
  const head = Buffer.alloc(HEADER);
  head[0] = FRAME_CHUNK;
  head.writeUInt32BE(length, 1);
  return head;
}

/** Parses a JSON payload into a message object, or throws FrameError('bad-json'). */
function parseMessage(payload) {
  let obj;
  try {
    obj = JSON.parse(payload.toString('utf8'));
  } catch {
    throw new FrameError('bad-json');
  }
  if (!obj || typeof obj !== 'object' || Array.isArray(obj) || typeof obj.t !== 'string' || obj.t.length > 32) {
    throw new FrameError('bad-message');
  }
  return obj;
}

/**
 * Incremental decoder. push(buf) returns the frames completed by `buf`:
 * [{ type: 'json', msg }] or [{ type: 'chunk', data }]. Throws FrameError on any violation; the
 * caller then closes the connection. Buffers at most one frame plus one header.
 */
class FrameReader {
  constructor({ maxJson = MAX_JSON, maxChunk = MAX_CHUNK } = {}) {
    this.maxJson = maxJson;
    this.maxChunk = maxChunk;
    this.parts = [];
    this.size = 0;
    this.want = null; // { type, length } once the header is read
    this.failed = false;
  }

  take(n) {
    const out = Buffer.allocUnsafe(n);
    let off = 0;
    while (off < n) {
      const head = this.parts[0];
      const k = Math.min(head.length, n - off);
      head.copy(out, off, 0, k);
      off += k;
      if (k === head.length) this.parts.shift();
      else this.parts[0] = head.subarray(k);
    }
    this.size -= n;
    return out;
  }

  push(buf) {
    if (this.failed) throw new FrameError('reader-failed');
    if (buf.length) {
      this.parts.push(buf);
      this.size += buf.length;
    }
    const frames = [];
    try {
      for (;;) {
        if (!this.want) {
          if (this.size < HEADER) break;
          const h = this.take(HEADER);
          const type = h[0];
          const length = h.readUInt32BE(1);
          if (type === FRAME_JSON) {
            if (length === 0 || length > this.maxJson) throw new FrameError('frame-too-large');
          } else if (type === FRAME_CHUNK) {
            if (length === 0 || length > this.maxChunk) throw new FrameError('frame-too-large');
          } else {
            throw new FrameError('bad-frame-type');
          }
          this.want = { type, length };
        }
        if (this.size < this.want.length) break;
        const payload = this.take(this.want.length);
        const type = this.want.type;
        this.want = null;
        frames.push(type === FRAME_JSON ? { type: 'json', msg: parseMessage(payload) } : { type: 'chunk', data: payload });
      }
    } catch (err) {
      this.failed = true;
      this.parts = [];
      this.size = 0;
      throw err;
    }
    return frames;
  }

  /** Bytes held while waiting for the rest of a frame (for tests and bounds). */
  get buffered() {
    return this.size;
  }
}

module.exports = { FrameReader, FrameError, encodeJson, encodeChunkHeader, FRAME_JSON, FRAME_CHUNK, MAX_JSON, MAX_CHUNK };
