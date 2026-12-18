// Share links: sends a file to the share service (share-worker/, at KAONA_SHARE_URL) and gives
// back its public link, valid 7 days (24 hours above 100 MB).
//
// - Every request carries this installation's token, asked once from the service and kept by
//   the caller (sealed at rest). It lasts 90 days and is renewed, same installation, in its last
//   two weeks.
// - A file up to 100 MB goes in one request, read from disk as it is sent.
// - A larger file (up to 5 GB) needs the administrator's grant: a short token kaona-api signs for
//   this installation (adminGrant), which the service checks itself. The Kaona ID session never
//   goes to the service. The parts then go straight to the storage, at addresses the service signs.
//   The parts already sent are noted on disk, so an interrupted upload resumes where it
//   stopped the next time the same file is shared.
//
// - Requests never follow a redirection, links are accepted only on the service's own origin, and
//   part addresses only on R2's storage hosts.
// - When the service says its ceiling of the day is reached (or answers with a page that is not
//   its own), sharing pauses until the time it gives, without asking again in a loop.
//
// Network, disk and clock are injected: the module is tested without Electron or a server.
//
// Transports. Sending sits behind a small interface, so that another way to reach the
// recipient (on the local network, for instance) can be added without touching the callers:
//
//   ShareTransport {
//     id: "r2" | …;
//     canReach(target): Promise<boolean>;   // can it send now (service configured, peer seen…)
//     send(file, target, { onProgress, signal }): Promise<ShareResult>;
//   }
//   file    { path, name? }
//   target  who the link is for; null for "anyone with the link" (all R2 needs)
//   ShareResult  { ok: true, transport, url, expiresIn, expiresAt?, size? } | { ok: false, error }
//
// pickTransport(transports, target) gives the first one that can reach the target, in the
// order given. The R2 transport below is the first implementation.
//
// Links of the R2 transport: <origin>/d/<id>, id = "w" (7 days) or "d" (24 hours) followed by
// 43 random characters. A fragment (#…) may be appended by the app for its own use: browsers
// never send it, so the service never sees it.

const path = require("path");

const CLASSIC_MAX_BYTES = 100_000_000;
const ADMIN_MAX_BYTES = 5_000_000_000;
const TOKEN_RE = /^kst2\.([A-Za-z0-9_-]{32})\.(\d{9,11})\.[A-Za-z0-9_-]{43}$/;
// A token is renewed when it has less than this left.
const RENEW_BEFORE_MS = 14 * 24 * 3600 * 1000;
// A pause after an answer that is not the service's own (its host's quota page, for instance).
const FOREIGN_PAUSE_MS = 10 * 60 * 1000;
const PART_HOST_RE = /\.r2\.cloudflarestorage\.com$/;
const LINK_RE = /^[wd][A-Za-z0-9_-]{43}$/;
const PART_TRIES = 4;
const URL_BATCH = 20;
// An unfinished upload is kept this long for a resume (the service's ticket lasts 24 hours).
const RESUME_MS = 23 * 3600 * 1000;

class ShareError extends Error {
  constructor(code, status = 0) {
    super(code);
    this.code = code;
    this.status = status;
  }
}

/** `signal` and a time limit together: the first that fires aborts. */
function within(ms, signal) {
  const timeout = AbortSignal.timeout(ms);
  return signal ? AbortSignal.any([signal, timeout]) : timeout;
}

/** The installation id and expiry (ms) of a token, read without checking; null when it is not one. */
function tokenInfo(token) {
  const m = TOKEN_RE.exec(String(token || ""));
  return m ? { installId: m[1], exp: Number(m[2]) * 1000 } : null;
}

/** A link the service gave, only when it is on the service's own origin. */
function cleanLink(url, id, base) {
  try {
    const u = new URL(String(url || ""));
    if (u.protocol !== "https:" && !["localhost", "127.0.0.1", "[::1]"].includes(u.hostname)) return "";
    if (u.username || u.password || u.search || u.hash) return "";
    if (base !== undefined && u.origin !== new URL(base).origin) return "";
    if (!LINK_RE.test(String(id || "")) || u.pathname !== `/d/${id}`) return "";
    return u.toString();
  } catch {
    return "";
  }
}

function cleanResult(data, base) {
  const url = cleanLink(data && data.url, data && data.id, base);
  if (!url) throw new ShareError("bad_answer");
  const expiresIn = data.expiresIn === "24h" ? "24h" : "7d";
  const at = Date.parse(data.expiresAt || "");
  return {
    ok: true,
    url,
    id: data.id,
    expiresIn,
    expiresAt: Number.isFinite(at) ? new Date(at).toISOString() : undefined,
    size: Number(data.size) || undefined,
  };
}

/** The ticket's own expiry (ms), read without checking: only to know when to start over. */
function ticketExpiry(ticket) {
  try {
    const body = String(ticket).split(".")[0].replace(/-/g, "+").replace(/_/g, "/");
    const exp = JSON.parse(Buffer.from(body, "base64").toString("utf8")).exp;
    return Number.isFinite(exp) ? exp : 0;
  } catch {
    return 0;
  }
}

/**
 * @param {object} deps
 * @param {() => string} deps.origin              the service's origin, "" when not configured
 * @param {typeof fetch} deps.fetch
 * @param {object} deps.fs                        node:fs (promises used: stat, open, readFile, writeFile, rm)
 * @param {string} deps.statePath                 JSON file of the unfinished large uploads
 * @param {() => Promise<string|null>} deps.loadToken
 * @param {(token: string|null) => Promise<void>} deps.saveToken
 * @param {(installId: string) => Promise<string|null>} deps.adminGrant  a grant kaona-api signed
 *   for this installation when the account is the administrator (the service checks it), else null
 * @param {(ms: number) => Promise<void>} [deps.sleep]
 * @param {() => number} [deps.now]
 */
function createShareClient(deps) {
  const { origin, fetch: rawFetch, fs, statePath, loadToken, saveToken, adminGrant } = deps;
  // No redirection is ever followed: a request goes to the address it names, or fails.
  const doFetch = (url, init = {}) => rawFetch(url, { ...init, redirect: "error" });
  // Until when sharing pauses, and the error given meanwhile.
  let pausedUntil = 0;
  let pauseError = "unavailable";
  const sleep = deps.sleep || ((ms) => new Promise((r) => setTimeout(r, ms)));
  const now = deps.now || Date.now;

  async function json(res) {
    try {
      return await res.json();
    } catch {
      return null;
    }
  }

  /** The service's own JSON answer; null for anything else (a page of its host, for instance). */
  async function own(res) {
    const type = (res.headers && res.headers.get && res.headers.get("Content-Type")) || "";
    if (!/application\/json/i.test(type)) return null;
    return json(res);
  }

  /** Pauses sharing after a ceiling of the service, or an answer that is not the service's. */
  function pauseFor(res, data) {
    if (data && data.error === "quota_reached") {
      const after = Number(res.headers.get("Retry-After"));
      const ms = Number.isFinite(after) && after > 0 ? Math.min(after, 24 * 3600) * 1000 : 3600 * 1000;
      pausedUntil = now() + ms;
      pauseError = "quota";
      return new ShareError("quota", res.status);
    }
    if (!data && (res.status === 429 || res.status >= 500)) {
      pausedUntil = now() + FOREIGN_PAUSE_MS;
      pauseError = "unavailable";
      return new ShareError("unavailable", res.status);
    }
    return null;
  }

  async function register(base, signal) {
    const res = await doFetch(`${base}/v1/install`, { method: "POST", signal: within(15000, signal) });
    const data = await own(res);
    if (!res.ok || !data || !tokenInfo(data.token)) {
      throw pauseFor(res, data) || new ShareError(res.status === 429 ? "rate_limited" : "unavailable", res.status);
    }
    await saveToken(data.token);
    return data.token;
  }

  /** The same installation with a new expiry; null when the service refuses this token. */
  async function renew(base, token, signal) {
    const res = await doFetch(`${base}/v1/install/renew`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}` },
      signal: within(15000, signal),
    });
    const data = await own(res);
    if (res.status === 201 && data && tokenInfo(data.token)) {
      await saveToken(data.token);
      return data.token;
    }
    if (res.status === 401) return null;
    // Anything else: the token still works until its expiry.
    return token;
  }

  async function installToken(base, { fresh = false, signal } = {}) {
    if (!fresh) {
      const kept = await loadToken();
      const info = tokenInfo(kept);
      if (info && info.exp > now()) {
        if (info.exp - now() > RENEW_BEFORE_MS) return kept;
        const renewed = await renew(base, kept, signal).catch(() => kept);
        if (renewed) return renewed;
      }
    }
    return register(base, signal);
  }

  /** A request with the installation token; one new token when the service refuses it. */
  async function authed(base, path, init) {
    let token = await installToken(base, { signal: init.outer });
    for (let attempt = 0; attempt < 2; attempt++) {
      const res = await doFetch(`${base}${path}`, {
        ...init,
        headers: { ...(init.headers || {}), Authorization: `Bearer ${token}` },
      });
      if (res.status !== 401 || attempt) return res;
      // Only the service's own refusal of the token asks for a new one.
      const data = await own(res.clone ? res.clone() : res);
      if (!data || data.error !== "bad_token") return res;
      await saveToken(null);
      token = await installToken(base, { fresh: true, signal: init.outer });
      if (typeof init.rebuild === "function") init = init.rebuild();
    }
    throw new ShareError("unavailable");
  }

  async function fail(res) {
    const data = await own(res);
    const paused = pauseFor(res, data);
    if (paused) throw paused;
    const code = (data && typeof data.error === "string" && data.error) || "unavailable";
    throw new ShareError(code, res.status);
  }

  // ─── One request ───

  async function simpleUpload(base, filePath, name, size, onProgress, signal) {
    const body = () => {
      let sent = 0;
      // Opened when the request reads it, never before (nothing left open if it is not sent).
      return (async function* () {
        const stream = fs.createReadStream(filePath, { highWaterMark: 1024 * 1024 });
        for await (const chunk of stream) {
          sent += chunk.length;
          onProgress({ sent, total: size });
          yield chunk;
        }
      })();
    };
    const init = {
      method: "POST",
      headers: {
        "Content-Type": "application/octet-stream",
        "Content-Length": String(size),
        "X-Kaona-File-Name": encodeURIComponent(name),
      },
      body: body(),
      duplex: "half",
      signal: within(30 * 60 * 1000, signal),
      outer: signal,
    };
    init.rebuild = () => ({ ...init, body: body() });
    const res = await authed(base, "/v1/files", init);
    if (!res.ok) await fail(res);
    return cleanResult(await own(res), base);
  }

  // ─── In parts ───

  async function readState() {
    try {
      const all = JSON.parse(await fs.promises.readFile(statePath, "utf8"));
      return all && typeof all === "object" ? all : {};
    } catch {
      return {};
    }
  }

  async function writeState(all) {
    const live = {};
    for (const [k, v] of Object.entries(all)) if (v && now() - v.startedAt < RESUME_MS) live[k] = v;
    if (!Object.keys(live).length) return fs.promises.rm(statePath, { force: true });
    await fs.promises.writeFile(statePath, JSON.stringify(live), "utf8");
  }

  async function readPart(filePath, partNumber, partSize, size) {
    const start = (partNumber - 1) * partSize;
    const length = Math.min(partSize, size - start);
    const handle = await fs.promises.open(filePath, "r");
    try {
      const buf = Buffer.alloc(length);
      let at = 0;
      while (at < length) {
        const { bytesRead } = await handle.read(buf, at, length - at, start + at);
        if (!bytesRead) throw new ShareError("file_changed");
        at += bytesRead;
      }
      return buf;
    } finally {
      await handle.close();
    }
  }

  async function partUrls(base, ticket, numbers, signal) {
    const res = await authed(base, "/v1/uploads/parts", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ticket, parts: numbers }),
      signal: within(20000, signal),
      outer: signal,
    });
    if (!res.ok) await fail(res);
    const data = await own(res);
    const out = new Map();
    for (const p of (data && data.parts) || []) {
      try {
        const u = new URL(p.url);
        if (u.protocol === "https:" && PART_HOST_RE.test(u.hostname) && !u.username && !u.password) out.set(p.partNumber, p.url);
      } catch {
        /* skipped */
      }
    }
    return out;
  }

  async function putPart(url, buf, signal) {
    const res = await doFetch(url, {
      method: "PUT",
      body: buf,
      headers: { "Content-Length": String(buf.length) },
      signal: within(15 * 60 * 1000, signal),
    });
    if (!res.ok) throw new ShareError(res.status === 403 ? "part_url_expired" : "part_failed", res.status);
    const etag = res.headers.get("ETag");
    if (!etag) throw new ShareError("part_failed");
    return etag;
  }

  async function largeUpload(base, filePath, name, size, stamp, onProgress, signal, retried = false) {
    const key = `${filePath}|${size}|${stamp}`;
    const all = await readState();
    let st = all[key];
    if (st && (ticketExpiry(st.ticket) - now() < 60 * 60 * 1000 || st.size !== size)) st = null;

    if (!st) {
      const token = await installToken(base, { signal });
      const info = tokenInfo(token);
      const grant = info ? await adminGrant(info.installId) : null;
      if (!grant) throw new ShareError("too_large");
      const res = await authed(base, "/v1/uploads", {
        method: "POST",
        headers: { "Content-Type": "application/json", "X-Kaona-Share-Grant": grant },
        body: JSON.stringify({ name, size }),
        signal: within(20000, signal),
        outer: signal,
      });
      if (res.status === 403) throw new ShareError("too_large", 403);
      if (!res.ok) {
        const data = await own(res);
        const paused = pauseFor(res, data);
        if (paused) throw paused;
        throw new ShareError(data && data.error === "large_uploads_off" ? "too_large" : (data && data.error) || "unavailable", res.status);
      }
      const data = await own(res);
      if (!data || typeof data.ticket !== "string" || !Number.isInteger(data.partCount) || !Number.isInteger(data.partSize)) {
        throw new ShareError("bad_answer");
      }
      st = { ticket: data.ticket, size, partSize: data.partSize, partCount: data.partCount, etags: {}, startedAt: now() };
      all[key] = st;
      await writeState(all);
    }

    // A ticket the service no longer accepts (a new installation since): start over once.
    const restart = async (e) => {
      if (retried || !(e && e.code === "bad_ticket")) throw e;
      delete all[key];
      await writeState(all);
      return largeUpload(base, filePath, name, size, stamp, onProgress, signal, true);
    };
    // Cancelled by the user: the parts already sent are dropped at the storage, not kept for later.
    const dropIfCancelled = async () => {
      if (!(signal && signal.aborted)) return;
      delete all[key];
      await writeState(all).catch(() => {});
      await authed(base, "/v1/uploads/abort", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ticket: st.ticket }),
        signal: AbortSignal.timeout(10000),
      }).catch(() => {});
    };
    try {
      return await sendParts();
    } catch (e) {
      await dropIfCancelled();
      return restart(e);
    }

    async function sendParts() {
    const doneBytes = () =>
      Object.keys(st.etags).reduce((n, k) => n + Math.min(st.partSize, size - (Number(k) - 1) * st.partSize), 0);
    onProgress({ sent: doneBytes(), total: size, resumed: Object.keys(st.etags).length > 0 });

    const missing = [];
    for (let n = 1; n <= st.partCount; n++) if (!st.etags[n]) missing.push(n);
    for (let i = 0; i < missing.length; i += URL_BATCH) {
      const batch = missing.slice(i, i + URL_BATCH);
      let urls = await partUrls(base, st.ticket, batch, signal);
      for (const n of batch) {
        const buf = await readPart(filePath, n, st.partSize, size);
        let lastError = null;
        for (let attempt = 0; attempt < PART_TRIES; attempt++) {
          try {
            if (attempt && lastError && lastError.code === "part_url_expired") urls = await partUrls(base, st.ticket, [n], signal);
            const url = urls.get(n);
            if (!url) throw new ShareError("bad_answer");
            st.etags[n] = await putPart(url, buf, signal);
            lastError = null;
            break;
          } catch (e) {
            lastError = e;
            if (e && e.code === "bad_answer") break;
            if (signal && signal.aborted) throw new ShareError("cancelled");
            await sleep(1000 * 2 ** attempt);
          }
        }
        // Kept on disk: the next share of this file resumes after the last part sent.
        if (lastError) throw new ShareError("interrupted");
        await writeState(all);
        onProgress({ sent: doneBytes(), total: size });
      }
    }

    const parts = Object.entries(st.etags).map(([n, etag]) => ({ partNumber: Number(n), etag }));
    const res = await authed(base, "/v1/uploads/complete", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ticket: st.ticket, parts }),
      signal: within(5 * 60 * 1000, signal),
      outer: signal,
    });
    if (res.status === 403) await fail(res);
    delete all[key];
    await writeState(all);
    if (!res.ok) await fail(res);
    return cleanResult(await own(res), base);
    }
  }

  /**
   * Shares a file. `{ ok: true, url, expiresIn: "7d" | "24h", expiresAt }`, or `{ ok: false, error }`
   * with error one of: share_off, not_found, too_large, type_refused, rate_limited, interrupted,
   * cancelled, quota (the service's ceiling of the day), unavailable.
   */
  async function shareFile(filePath, { name, onProgress = () => {}, signal } = {}) {
    const base = origin();
    if (!base) return { ok: false, error: "share_off" };
    if (now() < pausedUntil) return { ok: false, error: pauseError };
    try {
      let st;
      try {
        st = await fs.promises.stat(filePath);
      } catch {
        return { ok: false, error: "not_found" };
      }
      if (!st.isFile() || st.size <= 0) return { ok: false, error: "not_found" };
      if (st.size > ADMIN_MAX_BYTES) return { ok: false, error: "too_large" };
      const fileName = String(name || path.basename(filePath));
      if (st.size <= CLASSIC_MAX_BYTES) {
        try {
          return await simpleUpload(base, filePath, fileName, st.size, onProgress, signal);
        } catch (e) {
          // The service holds requests to less than its limit: the administrator goes in parts.
          if (!(e && e.status === 413)) throw e;
        }
      }
      return await largeUpload(base, filePath, fileName, st.size, Math.round(st.mtimeMs), onProgress, signal);
    } catch (e) {
      if (signal && signal.aborted) return { ok: false, error: "cancelled" };
      const code = e instanceof ShareError ? e.code : "unavailable";
      const known = ["too_large", "type_refused", "rate_limited", "interrupted", "not_found", "cancelled", "quota"];
      return { ok: false, error: known.includes(code) ? code : "unavailable" };
    }
  }

  return { shareFile };
}

/**
 * The R2 transport: links from the share service, for anyone who has them. It reaches every
 * target as long as the service is configured.
 * @returns {{ id: "r2", canReach: (target?: unknown) => Promise<boolean>, send: Function }}
 */
function createR2Transport(deps) {
  const client = createShareClient(deps);
  return {
    id: "r2",
    canReach: async () => Boolean(deps.origin()),
    async send(file, _target, { onProgress, signal } = {}) {
      const res = await client.shareFile(file && file.path, { name: file && file.name, onProgress, signal });
      return res.ok ? { ...res, transport: "r2" } : res;
    },
  };
}

/** The first transport, in the order given, that can reach the target; null when none can. */
async function pickTransport(transports, target = null) {
  for (const t of transports || []) {
    try {
      if (t && (await t.canReach(target))) return t;
    } catch {
      /* this one cannot */
    }
  }
  return null;
}

/**
 * Sends a file with the first transport that can reach the target. Without any:
 * `{ ok: false, error: "share_off" }`.
 */
async function sendWithTransports(transports, file, target = null, opts = {}) {
  const t = await pickTransport(transports, target);
  if (!t) return { ok: false, error: "share_off" };
  return t.send(file, target, opts);
}

module.exports = {
  createShareClient,
  createR2Transport,
  pickTransport,
  sendWithTransports,
  CLASSIC_MAX_BYTES,
  ADMIN_MAX_BYTES,
  cleanLink,
};
