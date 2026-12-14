// Kaona Clipboard — Universal LAN Hub + Cloud Share Links (https://kaona.lucasmoreau.fr/<slug>)
// Supports Images, Videos, Text Notes & Arbitrary Files across PC, Phone (Kaona Lens / Mobile Share) & Web.

const fs = require("fs");
const path = require("path");
const os = require("os");
const http = require("http");
const dgram = require("dgram");
const crypto = require("crypto");
const { generateQrSvg } = require("./qr-svg.cjs");

const LAN_UDP_PORT = 53318;
const PUBLIC_SHARE_DOMAIN = "https://os.lucasmoreau.fr";

let lanServer = null;
let lanHttpPort = 18770;
// Secret part of the QR-code drop URL: whoever scanned the QR shown on this screen may drop.
let lanDropToken = crypto.randomBytes(16).toString("hex");
// Peer pushes (`/api/lan/receive`) carry no credential: each one waits for the user's OK.
let pendingPeerConfirm = false;
// Set once by startLanHub (other callers replace cachedDeps without it).
let confirmIncomingLanItemCb = null;
let udpSocket = null;
let announceInterval = null;
let cloudPollInterval = null;
let isSyncingCloud = false;
const discoveredPeers = new Map(); // id -> { id, deviceName, platform, ip, port, kaonaAccountHash, lastSeen }
let onExternalItemReceivedCb = null;
let cachedDeps = null;

function getLocalLanIpv4() {
  try {
    const nets = os.networkInterfaces();
    const candidates = [];
    for (const [name, list] of Object.entries(nets)) {
      if (!Array.isArray(list)) continue;
      if (/vethernet|wsl|docker|vmware|virtualbox|loopback|tailscale/i.test(name)) continue;
      for (const iface of list) {
        if (iface.family === "IPv4" && !iface.internal && iface.address) {
          candidates.push(iface.address);
        }
      }
    }
    const preferred =
      candidates.find((ip) => ip.startsWith("192.168.") || ip.startsWith("10.")) ||
      candidates[0];
    if (preferred) return preferred;
  } catch {}
  return "127.0.0.1";
}

function resolveKaonaSharedRoot(appDataFallbackDir, platformOverride = process.platform, envOverride = process.env, homeOverride = null) {
  if (appDataFallbackDir) return appDataFallbackDir;
  const home = homeOverride || os.homedir();
  if (platformOverride === "win32") {
    return envOverride.APPDATA || path.join(home, "AppData", "Roaming");
  }
  if (platformOverride === "darwin") {
    return path.join(home, "Library", "Application Support");
  }
  if (platformOverride === "linux") {
    return envOverride.XDG_DATA_HOME || path.join(home, ".local", "share");
  }
  return os.tmpdir();
}

function getSharedClipboardDir(appDataFallbackDir) {
  const root = resolveKaonaSharedRoot(appDataFallbackDir);
  const dir = path.join(root, "Kaona Shared", "clipboard");
  fs.mkdirSync(path.join(dir, "blobs"), { recursive: true });
  return dir;
}

function getIndexPath(appDataFallbackDir) {
  return path.join(getSharedClipboardDir(appDataFallbackDir), "items.json");
}

function loadItems(appDataFallbackDir) {
  try {
    const p = getIndexPath(appDataFallbackDir);
    if (!fs.existsSync(p)) return [];
    const parsed = JSON.parse(fs.readFileSync(p, "utf8"));
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
}

function saveItems(items, appDataFallbackDir) {
  const p = getIndexPath(appDataFallbackDir);
  const trimmed = (Array.isArray(items) ? items : []).slice(0, 300);
  fs.writeFileSync(p, JSON.stringify(trimmed, null, 2), "utf8");
  return trimmed;
}

function guessMimeType(ext = "") {
  const low = ext.toLowerCase();
  const map = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".gif": "image/gif",
    ".svg": "image/svg+xml",
    ".mp4": "video/mp4",
    ".webm": "video/webm",
    ".mov": "video/quicktime",
    ".pdf": "application/pdf",
    ".zip": "application/zip",
    ".txt": "text/plain; charset=utf-8",
    ".md": "text/markdown; charset=utf-8",
    ".json": "application/json; charset=utf-8",
  };
  return map[low] || "application/octet-stream";
}

// LAN links (`/s/<slug>`, `/raw/<slug>`) are guessable unless the slug is long: items from
// before 1.7.4 (8 hex chars) and relay imports (10) are not served on the LAN at all.
const LAN_SERVABLE_SLUG_RE = /^[A-Za-z0-9-]{16,64}$/;
const EXPIRY_MS = { "24h": 24 * 3600e3, "7d": 7 * 24 * 3600e3, "30d": 30 * 24 * 3600e3 };

const SHARE_EXPIRIES = ["24h", "7d", "30d", "forever"];

/** An ISO date the relay sent, or undefined. */
function validExpiresAt(v) {
  return typeof v === "string" && v.length <= 40 && Number.isFinite(Date.parse(v)) ? v : undefined;
}

/**
 * The expiry the relay really gave a share: since relay PR #16 (kaona-capture d248a9e) it stores
 * "forever" as "30d" and answers the real value (`expiresIn`, `expiresAt`). An older relay that
 * answers nothing keeps the expiry that was asked for. Same as kaona-capture 87b2e7c.
 */
function relayExpiry(data, requested) {
  const expiresIn = SHARE_EXPIRIES.includes(data && data.expiresIn) ? data.expiresIn : requested;
  return { expiresIn, expiresAt: validExpiresAt(data && data.expiresAt) };
}

function isItemExpired(item, now = Date.now()) {
  if (!item) return false;
  const at = Date.parse(item.expiresAt || "");
  if (Number.isFinite(at)) return now > at;
  if (item.expiresIn === "forever") return false;
  const created = Date.parse(item.createdAt || "");
  if (!Number.isFinite(created)) return true;
  return now > created + (EXPIRY_MS[item.expiresIn] || EXPIRY_MS["7d"]);
}

function findLanServableItem(items, slug) {
  if (!LAN_SERVABLE_SLUG_RE.test(String(slug || ""))) return null;
  const item = (items || []).find((it) => String(it.id || "").endsWith(`_${slug}`));
  return item && !isItemExpired(item) ? item : null;
}

function makeShortSlug(id) {
  const parts = String(id || "").split("_");
  return parts[parts.length - 1] || crypto.randomBytes(4).toString("hex");
}

// ─── The relay and the Kaona ID session ───
// The relay (relay-server/) never receives the Kaona ID session: it opens the whole account, and
// the relay is another server. A share carries the sync key, which names the vault, and, when the
// app is signed in to Kaona ID, a relay token: kaona-api (POST /v1/clipboard/token) signs it for
// the relay alone, for 15 minutes, with a derived account id. The relay links the vault to that
// account and counts its quotas there. Without an account the relay takes nothing from a new
// vault: links stay on the local network.

// Largest file sent to the relay (its MAX_UPLOAD_MB, 20 MB by default): a bigger one keeps its
// local network link. Files already on the relay are fetched up to RELAY_MAX_DOWNLOAD_BYTES.
const RELAY_MAX_FILE_BYTES = 20 * 1024 * 1024;
const RELAY_MAX_DOWNLOAD_BYTES = 40 * 1024 * 1024;
const RELAY_MIN_KEY_CHARS = 32;
const RELAY_TOKEN_RE = /^kcr1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;
// After a failed request to kaona-api (offline, older kaona-api, relay not configured), wait this
// long before asking again: the relay is polled every 9 seconds.
const RELAY_TOKEN_RETRY_MS = 5 * 60 * 1000;
// How often a vault the relay says is due for a proof is linked again (one read with the token).
const RELAY_PROOF_EVERY_MS = 10 * 60 * 1000;

/**
 * Default source of relay tokens: this app's own Kaona ID session (kaona-id.cjs), sent to
 * kaona-api only, at the address kaona-id.cjs uses (never one stored in the settings). Null when
 * nobody is signed in; `{ retryLater: true }` when kaona-api did not give one.
 */
async function defaultRelayTokenSource() {
  let kid;
  try {
    kid = require("./kaona-id.cjs");
  } catch {
    // Kaona Flow: no kaona-id.cjs here (Kaona ID lives in the engine). Until clipboard-hub.cjs sets
    // a source with setRelayTokenSource, shares carry the sync key alone.
    return null;
  }
  if (!kid.status().connected) return null;
  const session = await kid.token();
  if (!session) return null;
  // A refusal here is never passed on to kaona-id.cjs: it must not close the session.
  const res = await fetch(`${kid.apiBase(process.env.KAONA_API)}/v1/clipboard/token`, {
    method: "POST",
    headers: { Authorization: `Bearer ${session}` },
    signal: AbortSignal.timeout(8000),
  });
  if (!res.ok) return { retryLater: true };
  return await res.json();
}

let relayTokenSource = defaultRelayTokenSource;
let relayTokenCache = null; // { token, expMs }
let relayTokenPending = null;
let relayTokenRetryAt = 0;
let relayProofAt = 0;
// Bumped by setRelayTokenSource: an answer asked for before (another account) is dropped.
let relayTokenGeneration = 0;

/**
 * Replaces where relay tokens come from: `async () => ({ token, expiresAt }) | null`. Null (or no
 * argument) brings back the default. Kaona Flow's hub uses it, its Kaona ID living in the engine.
 */
function setRelayTokenSource(fn) {
  relayTokenSource = typeof fn === "function" ? fn : defaultRelayTokenSource;
  relayTokenGeneration += 1;
  relayTokenCache = null;
  relayTokenPending = null;
  relayTokenRetryAt = 0;
  relayProofAt = 0;
}

/** A relay token, from the cache while it has more than a minute left; one request at a time. */
async function getRelayToken({ force = false } = {}) {
  const now = Date.now();
  if (!force && relayTokenCache && relayTokenCache.expMs - now > 60 * 1000) return relayTokenCache.token;
  if (!force && now < relayTokenRetryAt) return null;
  if (relayTokenPending) return relayTokenPending;
  const generation = relayTokenGeneration;
  const source = relayTokenSource;
  const pending = (async () => {
    let got = null;
    try {
      got = await source();
    } catch {
      got = { retryLater: true };
    }
    // The source changed meanwhile (Kaona ID sign-out, other account): this answer is not used.
    if (generation !== relayTokenGeneration) return null;
    if (got && typeof got.token === "string" && RELAY_TOKEN_RE.test(got.token) && got.token.length <= 1024) {
      const exp = Date.parse(got.expiresAt || "");
      relayTokenCache = { token: got.token, expMs: Number.isFinite(exp) ? exp : Date.now() + 10 * 60 * 1000 };
      return got.token;
    }
    relayTokenCache = null;
    if (got && got.retryLater) {
      // A source may ask for a shorter wait (its own side not ready yet), never a longer one.
      const wait = Number(got.retryInMs);
      const delay = Number.isFinite(wait) && wait >= 1000 ? Math.min(wait, RELAY_TOKEN_RETRY_MS) : RELAY_TOKEN_RETRY_MS;
      relayTokenRetryAt = Date.now() + delay;
    }
    return null;
  })();
  relayTokenPending = pending;
  try {
    return await pending;
  } finally {
    if (relayTokenPending === pending) relayTokenPending = null;
  }
}

/** Headers of a relay request: the sync key, and the relay token when there is one. Nothing else. */
function relayHeaders(syncKey, relayToken, extra = {}) {
  const headers = { ...extra, "X-Kaona-Sync-Key": syncKey };
  if (relayToken) headers["X-Kaona-Relay-Token"] = relayToken;
  return headers;
}

/** The relay's answer as JSON, or null. */
async function relayJson(res) {
  try {
    return await res.json();
  } catch {
    return null;
  }
}

async function tryUploadToKaonaCloud(item, blobBuffer, mimeType, syncKey) {
  const slug = makeShortSlug(item.id);
  const canonicalUrl = `${PUBLIC_SHARE_DOMAIN}/s/${slug}`;
  const effectiveSyncKey = String(syncKey || "").trim();
  if (effectiveSyncKey.length < RELAY_MIN_KEY_CHARS) return null;
  // Too big for the relay, or a file that was not read for that reason: the local link stays.
  if (blobBuffer && blobBuffer.length > RELAY_MAX_FILE_BYTES) return null;
  if (!blobBuffer && item.kind !== "text" && Number(item.sizeBytes) > 0) return null;

  const payload = {
    id: item.id,
    slug,
    kind: item.kind,
    title: item.title,
    fileName: item.fileName,
    text: item.textPreview || "",
    expiresIn: item.expiresIn || "7d",
    deviceName: item.deviceName || os.hostname(),
    mimeType,
    dataBase64: blobBuffer && blobBuffer.length ? blobBuffer.toString("base64") : undefined,
  };
  const body = JSON.stringify(payload);

  let relayToken = await getRelayToken();
  let renewed = false;
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const res = await fetch(`${PUBLIC_SHARE_DOMAIN}/api/kaona-clipboard/share`, {
        method: "POST",
        headers: relayHeaders(effectiveSyncKey, relayToken, { "Content-Type": "application/json" }),
        body,
        signal: AbortSignal.timeout(12000),
      });
      if (res.ok) {
        const data = await relayJson(res);
        const remoteUrl = data?.shareUrl || data?.url || canonicalUrl;
        return { shareUrl: remoteUrl, cloudSynced: true, ...relayExpiry(data, payload.expiresIn) };
      }
      const data = res.status === 401 ? await relayJson(res) : null;
      if (relayToken && data?.code === "relay_token_invalid") {
        relayTokenCache = null;
        // An expired token (clock, sleep): one new token, one more try. Refused again (a relay
        // without its public key, a key being changed): the key alone, which a linked vault passes.
        relayToken = renewed ? null : await getRelayToken({ force: true });
        renewed = true;
        continue;
      }
      return null;
    } catch {
      return null;
    }
  }
  return null;
}

// ─── Input hardening: ids, slugs, extensions and blob paths never trust the caller ───
const SAFE_ID_RE = /^[A-Za-z0-9_-]{1,80}$/;
const SAFE_SLUG_RE = /^[A-Za-z0-9_-]{4,48}$/;
const SAFE_MIME_RE = /^[a-z0-9][a-z0-9.+-]*\/[a-z0-9][a-z0-9.+-]*(;\s*charset=[a-z0-9-]+)?$/i;
const IMAGE_EXTS = new Set([".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp", ".heic"]);
const INLINE_SAFE_MIME_RE =
  /^(image\/(png|jpeg|webp|gif|bmp)|video\/(mp4|webm|quicktime)|text\/plain)(;|$)/i;

function safeExtension(name, fallback, allowedSet = null) {
  const ext = path.extname(String(name || "")).toLowerCase();
  if (!/^\.[a-z0-9]{1,8}$/.test(ext)) return fallback;
  if (allowedSet && !allowedSet.has(ext)) return fallback;
  return ext;
}

/** Resolves a blob file name inside blobsDir, refusing anything that escapes it. */
function resolveBlobPath(blobsDir, fileName) {
  const base = path.resolve(blobsDir);
  const full = path.resolve(base, String(fileName));
  if (!full.startsWith(base + path.sep)) {
    throw new Error("Invalid clipboard blob path");
  }
  return full;
}

function escapeHtml(raw) {
  return String(raw == null ? "" : raw)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

/**
 * Reduces a payload received over the network (LAN hub, local HTTP bridge) to the fields a
 * remote sender may set. Local paths, ids, slugs, share URLs and internal flags are dropped:
 * only the app itself (IPC) may reference files on this computer.
 */
function sanitizeNetworkPayload(body) {
  const src = body && typeof body === "object" && !Array.isArray(body) ? body : {};
  const str = (v, max) => (typeof v === "string" ? v.slice(0, max) : undefined);
  const num = (v) => (Number.isFinite(Number(v)) && Number(v) > 0 ? Math.round(Number(v)) : undefined);
  const out = {
    kind: ["image", "video", "file", "text"].includes(src.kind) ? src.kind : undefined,
    title: str(src.title, 160),
    text: typeof src.text === "string" ? src.text : undefined,
    fileName: str(src.fileName, 160),
    mimeType: str(src.mimeType, 120),
    dataBase64: typeof src.dataBase64 === "string" ? src.dataBase64 : undefined,
    dataUrl: typeof src.dataUrl === "string" ? src.dataUrl : undefined,
    deviceName: str(src.deviceName, 64),
    expiresIn: ["24h", "7d", "30d", "forever"].includes(src.expiresIn) ? src.expiresIn : undefined,
    width: num(src.width),
    height: num(src.height),
  };
  for (const k of Object.keys(out)) if (out[k] === undefined) delete out[k];
  return out;
}

async function addClipboardItem(payload, deps) {
  const effectiveDeps = deps || cachedDeps || {};
  const {
    appDataDir,
    clipboard,
    nativeImage,
    syncKey,
  } = effectiveDeps;
  const sharedDir = getSharedClipboardDir(appDataDir);
  const blobsDir = path.join(sharedDir, "blobs");

  payload = payload && typeof payload === "object" ? payload : {};
  const slug = SAFE_SLUG_RE.test(String(payload.slug || ""))
    ? String(payload.slug)
    : crypto.randomBytes(16).toString("hex");
  const id = SAFE_ID_RE.test(String(payload.id || ""))
    ? String(payload.id)
    : `kc_${Date.now().toString(36)}_${slug}`;
  const expiresIn = payload.expiresIn || "7d";
  const deviceName = payload.deviceName || os.hostname();

  let kind = payload.kind;
  if (!kind) {
    if (payload.text && !payload.dataUrl && !payload.filePath && !payload.dataBase64) {
      kind = "text";
    } else if (payload.filePath) {
      const ext = path.extname(payload.filePath).toLowerCase();
      if ([".png", ".jpg", ".jpeg", ".webp", ".bmp"].includes(ext)) kind = "image";
      else if ([".mp4", ".webm", ".mov", ".mkv", ".gif"].includes(ext)) kind = "video";
      else kind = "file";
    } else if (payload.mimeType && String(payload.mimeType).startsWith("image/")) {
      kind = "image";
    } else if (payload.mimeType && String(payload.mimeType).startsWith("video/")) {
      kind = "video";
    } else if (payload.dataBase64) {
      kind = "file";
    } else {
      kind = "image";
    }
  }

  let savedFilePath = "";
  let fileName = payload.fileName || "";
  let thumbnailDataUrl = "";
  let width = payload.width || undefined;
  let height = payload.height || undefined;
  let sizeBytes = 0;
  let blobBuf = null;
  if (payload.mimeType && !SAFE_MIME_RE.test(String(payload.mimeType))) {
    payload = { ...payload, mimeType: undefined };
  }
  let mimeType = payload.mimeType || "text/plain";
  let textPreview = payload.text ? String(payload.text).slice(0, 12000) : undefined;

  if (kind === "image") {
    mimeType = payload.mimeType || "image/png";
    if (payload.dataUrl && String(payload.dataUrl).startsWith("data:image/")) {
      const comma = String(payload.dataUrl).indexOf(",");
      blobBuf = Buffer.from(String(payload.dataUrl).slice(comma + 1), "base64");
      fileName = fileName || `${slug}.png`;
      savedFilePath = resolveBlobPath(blobsDir, `${id}.png`);
      fs.writeFileSync(savedFilePath, blobBuf);
      sizeBytes = blobBuf.length;
      if (nativeImage) {
        try {
          const img = nativeImage.createFromBuffer(blobBuf);
          const sz = img.getSize();
          width = width || sz.width;
          height = height || sz.height;
          const thumbW = Math.min(360, sz.width || 360);
          thumbnailDataUrl = img.resize({ width: thumbW }).toDataURL();
        } catch {
          thumbnailDataUrl = payload.dataUrl;
        }
      } else {
        thumbnailDataUrl = payload.dataUrl;
      }
    } else if (payload.dataBase64) {
      blobBuf = Buffer.from(String(payload.dataBase64), "base64");
      const ext = safeExtension(fileName, ".png", IMAGE_EXTS);
      fileName = fileName || `${slug}${ext}`;
      savedFilePath = resolveBlobPath(blobsDir, `${id}${ext}`);
      fs.writeFileSync(savedFilePath, blobBuf);
      sizeBytes = blobBuf.length;
      if (nativeImage) {
        try {
          const img = nativeImage.createFromBuffer(blobBuf);
          const sz = img.getSize();
          width = width || sz.width;
          height = height || sz.height;
          thumbnailDataUrl = img.resize({ width: Math.min(360, sz.width || 360) }).toDataURL();
        } catch {}
      }
    } else if (payload.filePath && fs.existsSync(payload.filePath)) {
      const ext = safeExtension(payload.filePath, ".png");
      fileName = fileName || path.basename(payload.filePath);
      savedFilePath = resolveBlobPath(blobsDir, `${id}${ext}`);
      fs.copyFileSync(payload.filePath, savedFilePath);
      blobBuf = fs.readFileSync(savedFilePath);
      sizeBytes = blobBuf.length;
      mimeType = guessMimeType(ext);
      if (nativeImage) {
        try {
          const img = nativeImage.createFromPath(savedFilePath);
          const sz = img.getSize();
          width = width || sz.width;
          height = height || sz.height;
          thumbnailDataUrl = img.resize({ width: Math.min(360, sz.width || 360) }).toDataURL();
        } catch {}
      }
    }
  } else if (kind === "video") {
    if (payload.filePath && fs.existsSync(payload.filePath)) {
      const ext = path.extname(payload.filePath) || ".mp4";
      fileName = fileName || path.basename(payload.filePath);
      mimeType = guessMimeType(ext);
      savedFilePath = payload.filePath;
      try {
        const st = fs.statSync(savedFilePath);
        sizeBytes = st.size;
        if (st.size <= RELAY_MAX_FILE_BYTES) {
          blobBuf = fs.readFileSync(savedFilePath);
        }
      } catch {}
    } else if (payload.dataBase64) {
      const ext = safeExtension(fileName, ".mp4");
      fileName = fileName || `${slug}${ext}`;
      mimeType = guessMimeType(ext);
      blobBuf = Buffer.from(String(payload.dataBase64), "base64");
      savedFilePath = resolveBlobPath(blobsDir, `${id}${ext}`);
      fs.writeFileSync(savedFilePath, blobBuf);
      sizeBytes = blobBuf.length;
    }
  } else if (kind === "file") {
    if (payload.filePath && fs.existsSync(payload.filePath)) {
      const ext = path.extname(payload.filePath) || ".bin";
      fileName = fileName || path.basename(payload.filePath);
      mimeType = guessMimeType(ext);
      savedFilePath = resolveBlobPath(blobsDir, `${id}_${fileName.replace(/[^a-zA-Z0-9._-]/g, "_")}`);
      fs.copyFileSync(payload.filePath, savedFilePath);
      const st = fs.statSync(savedFilePath);
      sizeBytes = st.size;
      if (st.size <= RELAY_MAX_FILE_BYTES) {
        blobBuf = fs.readFileSync(savedFilePath);
      }
    } else if (payload.dataBase64) {
      const safeName = (fileName || `${slug}.bin`).replace(/[^a-zA-Z0-9._-]/g, "_");
      fileName = safeName;
      mimeType = payload.mimeType || guessMimeType(path.extname(safeName));
      blobBuf = Buffer.from(String(payload.dataBase64), "base64");
      savedFilePath = resolveBlobPath(blobsDir, `${id}_${safeName}`);
      fs.writeFileSync(savedFilePath, blobBuf);
      sizeBytes = blobBuf.length;
    }
  } else {
    kind = "text";
    mimeType = "text/plain; charset=utf-8";
    const fullText = String(payload.text || "");
    blobBuf = Buffer.from(fullText, "utf8");
    fileName = fileName || `${slug}.txt`;
    savedFilePath = resolveBlobPath(blobsDir, `${id}.txt`);
    fs.writeFileSync(savedFilePath, blobBuf);
    sizeBytes = blobBuf.length;
    textPreview = fullText.slice(0, 12000);
  }

  const lanIp = getLocalLanIpv4();
  // No `localBridgeUrl`: 127.0.0.1:18769 is Kaona Capture's bridge (token-protected), not a
  // port of Kaona Flow. Items made here are served by Flow's own LAN hub (`lanShareUrl`).
  const lanShareUrl = `http://${lanIp}:${lanHttpPort}/s/${slug}`;

  const defaultTitle =
    payload.title ||
    (kind === "text"
      ? (textPreview || "Note").trim().split(/\r?\n/)[0].slice(0, 64)
      : fileName || `Capture ${width || ""}×${height || ""}`.trim());

  const newItem = {
    id,
    kind,
    title: defaultTitle || "Kaona Clipboard",
    textPreview,
    filePath: savedFilePath || undefined,
    fileName: fileName || undefined,
    mimeType,
    thumbnailDataUrl: thumbnailDataUrl || undefined,
    lanShareUrl,
    shareUrl: payload.shareUrl || lanShareUrl,
    cloudSynced: Boolean(payload.cloudSynced),
    expiresIn,
    // Only the relay dates an item (sync below); a LAN or local payload never sets it.
    expiresAt: payload._fromCloudSync ? validExpiresAt(payload.expiresAt) : undefined,
    deviceName,
    width,
    height,
    sizeBytes,
    pinned: Boolean(payload.pinned),
    createdAt: payload.createdAt || new Date().toISOString(),
  };

  if (!payload._fromCloudSync) {
    const cloudRes = await tryUploadToKaonaCloud(newItem, blobBuf, mimeType, syncKey);
    if (cloudRes?.shareUrl) {
      newItem.shareUrl = cloudRes.shareUrl;
      newItem.cloudSynced = Boolean(cloudRes.cloudSynced);
      // What the relay kept (30 days for "forever"), not what was asked: no "Never" shown for
      // a link that expires.
      if (cloudRes.expiresIn) newItem.expiresIn = cloudRes.expiresIn;
      if (cloudRes.expiresAt) newItem.expiresAt = cloudRes.expiresAt;
    }
  }

  const items = loadItems(appDataDir);
  const filtered = items.filter((x) => x.id !== newItem.id);
  filtered.unshift(newItem);
  saveItems(filtered, appDataDir);

  if (payload.copyLink !== false && clipboard) {
    clipboard.writeText(newItem.shareUrl || lanShareUrl);
  }

  return { ok: true, item: newItem, shareUrl: newItem.shareUrl, lanShareUrl };
}

/**
 * Links this vault to the signed-in account again: one read that carries a relay token, at most
 * every RELAY_PROOF_EVERY_MS. Without a token (no account), nothing is sent.
 */
async function proveRelayVault(syncKey) {
  if (Date.now() - relayProofAt < RELAY_PROOF_EVERY_MS) return false;
  relayProofAt = Date.now();
  const relayToken = await getRelayToken();
  if (!relayToken) return false;
  try {
    const res = await fetch(`${PUBLIC_SHARE_DOMAIN}/api/kaona-clipboard/items`, {
      headers: relayHeaders(syncKey, relayToken),
      signal: AbortSignal.timeout(8000),
    });
    if (res.status === 401) relayTokenCache = null;
    return res.ok;
  } catch {
    return false;
  }
}

async function syncCloudItems(deps) {
  if (isSyncingCloud) {
    return { ok: true, importedCount: 0, items: loadItems((deps || cachedDeps)?.appDataDir) };
  }
  const effectiveDeps = deps || cachedDeps || {};
  const syncKey = String(effectiveDeps.syncKey || "").trim();
  if (!syncKey || syncKey.length < 12) {
    return { ok: false, importedCount: 0, items: loadItems(effectiveDeps.appDataDir) };
  }

  isSyncingCloud = true;
  let importedCount = 0;
  try {
    const res = await fetch(`${PUBLIC_SHARE_DOMAIN}/api/kaona-clipboard/items`, {
      headers: { "X-Kaona-Sync-Key": syncKey },
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) {
      return { ok: false, importedCount: 0, items: loadItems(effectiveDeps.appDataDir) };
    }
    const data = await res.json();
    if (data && data.proofDue === true) await proveRelayVault(syncKey);
    const remoteItems = Array.isArray(data?.items) ? data.items : [];
    const localItems = loadItems(effectiveDeps.appDataDir);

    // Import newest missing items (in chronological order so unshift keeps newest on top)
    const missing = remoteItems
      .filter((rem) => {
        if (!rem || !rem.slug) return false;
        return !localItems.some(
          (loc) =>
            loc.id === rem.id ||
            String(loc.id || "").endsWith(`_${rem.slug}`) ||
            String(loc.shareUrl || "").endsWith(`/${rem.slug}`)
        );
      })
      .reverse();

    for (const rem of missing) {
      try {
        if (rem.kind === "text") {
          await addClipboardItem(
            {
              _fromCloudSync: true,
              copyLink: false,
              id: rem.id,
              slug: rem.slug,
              kind: "text",
              title: rem.title,
              text: rem.textPreview || "",
              deviceName: rem.deviceName || "Mobile",
              expiresIn: rem.expiresIn || "7d",
              expiresAt: rem.expiresAt,
              shareUrl: rem.shareUrl,
              cloudSynced: true,
              createdAt: rem.createdAt,
            },
            effectiveDeps
          );
          importedCount += 1;
        } else if (
          typeof rem.rawUrl === "string" &&
          rem.rawUrl.startsWith(`${PUBLIC_SHARE_DOMAIN}/`) &&
          (rem.sizeBytes || 0) <= RELAY_MAX_DOWNLOAD_BYTES
        ) {
          const rawRes = await fetch(rem.rawUrl, {
            signal: AbortSignal.timeout(15000),
          });
          if (rawRes.ok) {
            const arrBuf = await rawRes.arrayBuffer();
            const b64 = Buffer.from(arrBuf).toString("base64");
            await addClipboardItem(
              {
                _fromCloudSync: true,
                copyLink: false,
                id: rem.id,
                slug: rem.slug,
                kind: rem.kind || "file",
                title: rem.title,
                fileName: rem.fileName,
                mimeType: rem.mimeType,
                dataBase64: b64,
                deviceName: rem.deviceName || "Mobile",
                expiresIn: rem.expiresIn || "7d",
                expiresAt: rem.expiresAt,
                shareUrl: rem.shareUrl,
                cloudSynced: true,
                createdAt: rem.createdAt,
              },
              effectiveDeps
            );
            importedCount += 1;
          }
        }
      } catch {}
    }

    return {
      ok: true,
      importedCount,
      items: loadItems(effectiveDeps.appDataDir),
    };
  } catch (err) {
    return {
      ok: false,
      importedCount: 0,
      error: String(err),
      items: loadItems(effectiveDeps.appDataDir),
    };
  } finally {
    isSyncingCloud = false;
  }
}

async function dumpCurrentOsClipboard(deps) {
  const effectiveDeps = deps || cachedDeps || {};
  const { clipboard } = effectiveDeps;
  if (!clipboard) return { ok: false };

  // `clipboard` is main's clipboard-compat wrapper: reads are asynchronous.
  const img = await clipboard.readImage();
  if (img && !img.isEmpty()) {
    const sz = img.getSize();
    return addClipboardItem(
      {
        kind: "image",
        dataUrl: img.toDataURL(),
        width: sz.width,
        height: sz.height,
        title: `Clipboard Image (${sz.width}×${sz.height})`,
        copyLink: false,
      },
      effectiveDeps
    );
  }

  const txt = String((await clipboard.readText()) || "").trim();
  if (txt) {
    return addClipboardItem(
      {
        kind: "text",
        text: txt,
        copyLink: false,
      },
      effectiveDeps
    );
  }

  return { ok: false, empty: true };
}

function deleteClipboardItem(id, appDataDir) {
  const items = loadItems(appDataDir);
  const target = items.find((x) => x.id === id);
  if (target?.filePath && target.filePath.includes("clipboard") && fs.existsSync(target.filePath)) {
    try {
      fs.unlinkSync(target.filePath);
    } catch {}
  }
  const syncKey = String(cachedDeps?.syncKey || "").trim();
  if (target && syncKey.length >= 12) {
    const slug = makeShortSlug(target.id);
    fetch(`${PUBLIC_SHARE_DOMAIN}/api/kaona-clipboard/items/${encodeURIComponent(slug)}`, {
      method: "DELETE",
      headers: { "X-Kaona-Sync-Key": syncKey },
      signal: AbortSignal.timeout(5000),
    }).catch(() => {});
  }
  const next = items.filter((x) => x.id !== id);
  saveItems(next, appDataDir);
  return { ok: true, items: next };
}

function togglePinClipboardItem(id, appDataDir) {
  const items = loadItems(appDataDir);
  for (const it of items) {
    if (it.id === id) {
      it.pinned = !it.pinned;
      break;
    }
  }
  items.sort((a, b) => Number(Boolean(b.pinned)) - Number(Boolean(a.pinned)));
  saveItems(items, appDataDir);
  return { ok: true, items };
}

function renderMobileHubHtml(lanUrl, pcName) {
  return `<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="utf-8"/>
  <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1"/>
  <title>Kaona Flow — ${pcName}</title>
  <style>
    *{box-sizing:border-box}
    body{margin:0;background:#070b0d;color:#ecfeff;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Inter,sans-serif;padding:20px;min-height:100vh}
    .card{max-width:480px;margin:0 auto;background:rgba(13,25,28,0.92);border:1px solid rgba(20,241,198,0.28);border-radius:22px;padding:22px;box-shadow:0 24px 60px rgba(0,0,0,0.6)}
    .orb{width:54px;height:54px;border-radius:50%;margin:0 auto 12px;background:radial-gradient(circle at 30% 28%,#a7f3d0 0%,#14f1c6 35%,#0891b2 72%,#042f2e 100%);box-shadow:0 0 30px rgba(20,241,198,0.45),inset 0 2px 6px rgba(255,255,255,0.65)}
    h1{margin:0;text-align:center;font-size:20px;font-weight:800}
    .sub{text-align:center;font-size:12px;color:#99f6e4;opacity:0.8;margin:4px 0 18px}
    label.drop{display:block;border:2px dashed rgba(20,241,198,0.45);border-radius:16px;padding:22px 14px;text-align:center;background:rgba(20,241,198,0.06);cursor:pointer;font-weight:700;font-size:14px;margin-bottom:14px}
    input[type=file]{display:none}
    textarea{width:100%;min-height:84px;border-radius:12px;border:1px solid rgba(255,255,255,0.14);background:#040709;color:#f0fdfa;padding:10px;font-size:14px;resize:vertical;margin-bottom:10px}
    button{width:100%;padding:12px;border-radius:12px;border:none;background:linear-gradient(135deg,#14f1c6,#06b6d4);color:#042f2e;font-weight:800;font-size:14px;cursor:pointer}
    .status{margin-top:12px;text-align:center;font-size:13px;color:#5eead4;min-height:20px}
  </style>
</head>
<body>
  <div class="card">
    <div class="orb"></div>
    <h1>Kaona Flow</h1>
    <div class="sub">Connecté en direct à <b>${pcName}</b> (réseau local)</div>
    <label class="drop">
      Choisir une photo, vidéo ou fichier à envoyer au PC
      <input id="fileIn" type="file" multiple />
    </label>
    <textarea id="txtIn" placeholder="Coller un texte, lien ou note à envoyer vers ${pcName}…"></textarea>
    <button id="sendBtn" type="button">Envoyer instantanément</button>
    <div class="status" id="st"></div>
  </div>
  <script>
    const st = document.getElementById('st');
    async function postPayload(body){
      st.textContent = 'Envoi en cours…';
      const r = await fetch('${lanUrl}', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify(body) });
      const j = await r.json();
      st.textContent = j.ok ? 'Reçu sur ${pcName} !' : 'Erreur lors de l\\'envoi';
    }
    document.getElementById('fileIn').addEventListener('change', async (e) => {
      for (const f of e.target.files) {
        const buf = await f.arrayBuffer();
        let bin = '';
        const bytes = new Uint8Array(buf);
        for (let i = 0; i < bytes.length; i += 8192) {
          bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
        }
        await postPayload({ fileName: f.name, mimeType: f.type || 'application/octet-stream', dataBase64: btoa(bin), deviceName: navigator.platform || 'Mobile' });
      }
    });
    document.getElementById('sendBtn').addEventListener('click', async () => {
      const t = document.getElementById('txtIn').value.trim();
      if (!t) return;
      await postPayload({ kind:'text', text: t, deviceName: navigator.platform || 'Mobile' });
      document.getElementById('txtIn').value = '';
    });
  </script>
</body>
</html>`;
}

function renderDownloadPageHtml(item, rawUrl) {
  const safeTitle = escapeHtml(item.title || "Kaona Share");
  const safeDevice = escapeHtml(item.deviceName || "PC");
  const safeDownloadName = escapeHtml(item.fileName || item.title || "kaona-share");
  const isImg = item.kind === "image";
  const isTxt = item.kind === "text";
  return `<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="utf-8"/>
  <meta name="viewport" content="width=device-width,initial-scale=1"/>
  <title>${safeTitle} — Kaona Flow</title>
  <style>
    *{box-sizing:border-box}
    body{margin:0;background:#070b0d;color:#f0fdfa;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Inter,sans-serif;padding:24px;display:flex;align-items:center;justify-content:center;min-height:100vh}
    .box{width:100%;max-width:540px;background:rgba(13,25,28,0.95);border:1px solid rgba(20,241,198,0.3);border-radius:22px;padding:24px;text-align:center}
    .orb{width:44px;height:44px;border-radius:50%;margin:0 auto 10px;background:radial-gradient(circle at 30% 28%,#a7f3d0 0%,#14f1c6 38%,#0891b2 75%,#042f2e 100%)}
    h1{font-size:18px;margin:0 0 6px}
    .meta{font-size:12px;color:#99f6e4;opacity:0.75;margin-bottom:16px}
    img{max-width:100%;max-height:360px;border-radius:12px;border:1px solid rgba(255,255,255,0.12);margin-bottom:16px}
    pre{text-align:left;white-space:pre-wrap;word-break:break-word;background:#040709;padding:14px;border-radius:12px;border:1px solid rgba(255,255,255,0.1);max-height:320px;overflow:auto;margin-bottom:16px}
    a.dl{display:inline-block;padding:12px 22px;border-radius:12px;background:linear-gradient(135deg,#14f1c6,#06b6d4);color:#042f2e;font-weight:800;text-decoration:none;font-size:14px}
  </style>
</head>
<body>
  <div class="box">
    <div class="orb"></div>
    <h1>${safeTitle}</h1>
    <div class="meta">Partagé via Kaona Flow • ${safeDevice}</div>
    ${isImg ? `<img src="${rawUrl}" alt="${safeTitle}"/>` : ""}
    ${isTxt ? `<pre>${escapeHtml(item.textPreview || "")}</pre>` : ""}
    <div><a class="dl" href="${rawUrl}" download="${safeDownloadName}">Télécharger</a></div>
  </div>
</body>
</html>`;
}

/**
 * Starts the LAN HTTP receiver/share server + UDP peer radar.
 */
function startLanHub(deps, onExternalItem) {
  cachedDeps = deps;
  if (typeof onExternalItem === "function") {
    onExternalItemReceivedCb = onExternalItem;
  }
  if (typeof deps?.confirmIncomingLanItem === "function") {
    confirmIncomingLanItemCb = deps.confirmIncomingLanItem;
  }
  if (lanServer) return getLanHubInfo(deps);

  const server = http.createServer((req, res) => {
    res.setHeader("X-Content-Type-Options", "nosniff");
    const deny = (code, msg) => {
      res.writeHead(code, { "Content-Type": "text/plain; charset=utf-8" });
      res.end(msg);
    };

    // Anti DNS-rebinding: this hub is only ever addressed by IP literal (or localhost).
    const hostHeader = String(req.headers.host || "").toLowerCase();
    if (!/^((\d{1,3}\.){3}\d{1,3}|localhost)(:\d{1,5})?$/.test(hostHeader)) {
      return deny(403, "Forbidden host");
    }
    // No cross-origin browser access: the mobile drop page is same-origin, native peers
    // (other Kaona Capture instances) send neither Origin nor Sec-Fetch-Site.
    if (req.method !== "GET" && req.method !== "HEAD") {
      const origin = req.headers.origin;
      const fetchSite = String(req.headers["sec-fetch-site"] || "").toLowerCase();
      if (
        (origin !== undefined && String(origin).toLowerCase() !== `http://${hostHeader}`) ||
        (fetchSite && fetchSite !== "same-origin")
      ) {
        return deny(403, "Forbidden origin");
      }
      if (req.method !== "POST") return deny(405, "Method not allowed");
    }

    const parsed = new URL(req.url || "/", `http://127.0.0.1:${lanHttpPort}`);
    const pathname = parsed.pathname;

    // Mobile / Peer Drop UI & POST endpoint
    if (pathname === `/drop/${lanDropToken}` || pathname === "/api/lan/receive") {
      if (req.method === "GET" && pathname.startsWith("/drop/")) {
        // Relative URL: the page always posts back same-origin, whatever IP it was reached on.
        const postUrl = `/drop/${lanDropToken}`;
        res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
        res.end(renderMobileHubHtml(postUrl, escapeHtml(os.hostname())));
        return;
      }
      if (req.method === "POST") {
        const fromQrDrop = pathname.startsWith("/drop/");
        const chunks = [];
        let total = 0;
        req.on("data", (c) => {
          total += c.length;
          if (total <= 60 * 1024 * 1024) chunks.push(c);
        });
        req.on("end", async () => {
          let holdsConfirm = false;
          try {
            if (total > 60 * 1024 * 1024) throw new Error("Payload too large");
            const body = JSON.parse(Buffer.concat(chunks).toString("utf8") || "{}");
            const clean = sanitizeNetworkPayload(body);
            if (!clean.text && !clean.dataBase64 && !clean.dataUrl) {
              throw new Error("Empty payload");
            }
            if (!fromQrDrop) {
              // Unauthenticated peer push: refused unless the user accepts it, one at a time.
              const confirm = confirmIncomingLanItemCb;
              if (typeof confirm !== "function") {
                return deny(403, "Peer drops are disabled");
              }
              if (pendingPeerConfirm) {
                return deny(429, "Another incoming item is waiting for approval");
              }
              pendingPeerConfirm = holdsConfirm = true;
              const approxBytes = clean.dataBase64
                ? Math.floor((String(clean.dataBase64).length * 3) / 4)
                : String(clean.text || "").length;
              const accepted = await confirm({
                remoteAddress: String(req.socket.remoteAddress || "").replace(/^::ffff:/, ""),
                deviceName: String(clean.deviceName || "").slice(0, 80),
                kind: clean.kind || (clean.text ? "text" : "file"),
                title: String(clean.title || clean.fileName || "").slice(0, 120),
                approxBytes,
              });
              if (!accepted) return deny(403, "Refused by the receiver");
            }
            const added = await addClipboardItem(
              { ...clean, copyLink: false },
              cachedDeps || deps
            );
            if (added.ok && onExternalItemReceivedCb) {
              onExternalItemReceivedCb(added.item);
            }
            res.writeHead(200, { "Content-Type": "application/json; charset=utf-8" });
            res.end(JSON.stringify({ ok: true, id: added.item?.id }));
          } catch (err) {
            if (!res.headersSent) {
              res.writeHead(400, { "Content-Type": "application/json; charset=utf-8" });
              res.end(JSON.stringify({ ok: false, error: String(err?.message || err) }));
            }
          } finally {
            if (holdsConfirm) pendingPeerConfirm = false;
          }
        });
        return;
      }
    }

    // Challenge-response behind "same key" (verifyLanPeer). The proof is bound to the
    // address this request reached, and there is none without a sync key (100% Local included).
    if (pathname === "/api/lan/prove" && req.method === "GET") {
      const proof = computeLanProof(cachedDeps || deps, parsed.searchParams.get("c"), req.socket.localAddress);
      if (!proof) return deny(404, "Not found");
      res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
      res.end(JSON.stringify({ ok: true, proof }));
      return;
    }

    // Share landing page `/s/<slug>` and raw download `/raw/<slug>`
    if (pathname.startsWith("/s/") || pathname.startsWith("/raw/")) {
      let slug = "";
      try {
        slug = decodeURIComponent(pathname.split("/").pop() || "");
      } catch {}
      const items = loadItems((cachedDeps || deps)?.appDataDir);
      const item = findLanServableItem(items, slug);
      if (!item) {
        res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" });
        res.end("Shared item not found or expired.");
        return;
      }
      if (pathname.startsWith("/s/")) {
        res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
        res.end(renderDownloadPageHtml(item, `/raw/${slug}`));
        return;
      }
      if (item.filePath && fs.existsSync(item.filePath)) {
        const ext = path.extname(item.filePath);
        const servedMime = SAFE_MIME_RE.test(String(item.mimeType || ""))
          ? String(item.mimeType)
          : guessMimeType(ext);
        // Only passive media may render in the browser; everything else (HTML, SVG…) downloads.
        const inlineOk = INLINE_SAFE_MIME_RE.test(servedMime);
        res.writeHead(200, {
          "Content-Type": inlineOk ? servedMime : "application/octet-stream",
          "Content-Disposition": `${inlineOk ? "inline" : "attachment"}; filename="${encodeURIComponent(item.fileName || path.basename(item.filePath))}"`,
          "Content-Security-Policy": "sandbox; default-src 'none'",
        });
        fs.createReadStream(item.filePath).pipe(res);
        return;
      }
      if (item.textPreview) {
        res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
        res.end(item.textPreview);
        return;
      }
    }

    // The machine name only when the user lets it be shown,
    // like the UDP presence packet.
    const about = { ok: true, app: "kaona-clipboard-lan", platform: process.platform };
    if ((cachedDeps || deps)?.broadcastDeviceName === true) about.deviceName = os.hostname();
    res.writeHead(200, { "Content-Type": "application/json; charset=utf-8" });
    res.end(JSON.stringify(about));
  });

  const tryBind = (portCandidate) => {
    server.once("error", () => {
      if (portCandidate < 18779) {
        tryBind(portCandidate + 1);
      }
    });
    server.listen(portCandidate, "0.0.0.0", () => {
      lanHttpPort = portCandidate;
      lanServer = server;
      startUdpPeerDiscovery();
      startCloudRelayPolling();
    });
  };
  tryBind(18770);

  return getLanHubInfo(deps);
}

function startCloudRelayPolling() {
  if (cloudPollInterval) return;
  const poll = async () => {
    try {
      const res = await syncCloudItems(cachedDeps);
      if (res?.ok && res.importedCount > 0 && onExternalItemReceivedCb) {
        onExternalItemReceivedCb();
      }
    } catch {}
  };
  setTimeout(poll, 2500);
  cloudPollInterval = setInterval(poll, 9000);
}

// The presence packet no longer carries a constant
// account identifier, and "same key" is shown only after a challenge-response.
// - accountTag = HMAC(K, "presence|" + nodeId), K derived from the sync key. The nodeId is drawn
//   again at every hub start, so the tag changes too: no identifier that follows the computer
//   from one network to another. The tag is only a hint that a peer may share the key.
// - The hint is checked by GET /api/lan/prove?c=<challenge>: the peer answers
//   HMAC(K, "proof|" + challenge + "|" + its own address as reached). A replayed packet, or a
//   proof relayed from another address, does not verify.
const LAN_PROOF_CHALLENGE_RE = /^[0-9a-f]{32}$/;
const LAN_PROOF_RETRY_MS = 30000;
const peerProofAttempts = new Map(); // peer id -> { at, inFlight }

function lanPeerKey(deps) {
  const syncKey = String(deps?.syncKey || "").trim();
  if (syncKey.length < 12) return null;
  return crypto.createHmac("sha256", "kaona-lan-peer-v2").update(syncKey).digest();
}

function computeLanAccountTag(deps, nodeId) {
  const key = lanPeerKey(deps);
  const id = String(nodeId || "");
  if (!key || !id) return "";
  return crypto.createHmac("sha256", key).update(`presence|${id}`).digest("hex").slice(0, 24);
}

function computeLanProof(deps, challenge, responderIp) {
  const key = lanPeerKey(deps);
  if (!key || !LAN_PROOF_CHALLENGE_RE.test(String(challenge || ""))) return "";
  const ip = String(responderIp || "").replace(/^::ffff:/, "");
  return crypto.createHmac("sha256", key).update(`proof|${challenge}|${ip}`).digest("hex");
}

/** Asks a peer to prove it holds the same sync key; true only for a valid, fresh proof. */
async function verifyLanPeer(peer, deps, fetchImpl = fetch) {
  const port = Number(peer?.port);
  const ip = String(peer?.ip || "");
  if (!lanPeerKey(deps) || !/^(\d{1,3}\.){3}\d{1,3}$/.test(ip) || !Number.isInteger(port) || port < 1 || port > 65535) {
    return false;
  }
  const challenge = crypto.randomBytes(16).toString("hex");
  try {
    const res = await fetchImpl(`http://${ip}:${port}/api/lan/prove?c=${challenge}`, {
      signal: AbortSignal.timeout(3000),
    });
    if (!res.ok) return false;
    const data = await res.json();
    const got = Buffer.from(String(data?.proof || ""), "utf8");
    const want = Buffer.from(computeLanProof(deps, challenge, ip), "utf8");
    return got.length === want.length && want.length > 0 && crypto.timingSafeEqual(got, want);
  } catch {
    return false;
  }
}

/** Keeps a proof only while the peer stays at the same address and port. */
function mergeDiscoveredPeer(prev, next) {
  if (prev && prev.proven && prev.ip === next.ip && prev.port === next.port && next.tagMatches) {
    return { ...next, proven: true, sameKaonaId: true };
  }
  return next;
}

function buildUdpPresencePacket({ nodeId, port, deps }) {
  const payload = {
    proto: "kaona-localsend-v2",
    nodeId,
    platform: process.platform,
    port,
    accountTag: computeLanAccountTag(deps, nodeId),
  };
  if (deps?.broadcastDeviceName === true) {
    payload.deviceName = os.hostname();
  }
  return payload;
}

function parseUdpPresencePacket(msg, rinfo, selfNodeId, localDeps) {
  const data = JSON.parse(String(msg || ""));
  if (
    !data ||
    (data.proto !== "kaona-localsend-v2" && data.proto !== "kaona-localsend-v1") ||
    !data.nodeId ||
    data.nodeId === selfNodeId
  ) {
    return null;
  }
  const id = String(data.nodeId).slice(0, 64);
  const localTag = computeLanAccountTag(localDeps, id);
  const remoteTag = String(data.accountTag || "");
  return {
    id,
    deviceName: data.deviceName
      ? String(data.deviceName).slice(0, 64)
      : rinfo?.address || `Kaona (${String(data.platform || "device").slice(0, 16)})`,
    platform: String(data.platform || "device").slice(0, 24),
    ip: rinfo?.address || "",
    port: Number(data.port) || 18770,
    // A hint only: a packet can be replayed. "Same key" waits for verifyLanPeer.
    tagMatches: Boolean(localTag && remoteTag && remoteTag === localTag),
    proven: false,
    sameKaonaId: false,
    lastSeen: Date.now(),
  };
}

/** Starts a challenge-response for a peer whose tag matches, at most every 30 s per peer. */
function maybeVerifyPeer(peer) {
  if (!peer.tagMatches || peer.proven) return;
  const now = Date.now();
  const attempt = peerProofAttempts.get(peer.id);
  if (attempt && (attempt.inFlight || now - attempt.at < LAN_PROOF_RETRY_MS)) return;
  peerProofAttempts.set(peer.id, { at: now, inFlight: true });
  verifyLanPeer(peer, cachedDeps)
    .then((ok) => {
      const cur = discoveredPeers.get(peer.id);
      if (ok && cur && cur.ip === peer.ip && cur.port === peer.port) {
        discoveredPeers.set(peer.id, { ...cur, proven: true, sameKaonaId: true });
      }
    })
    .catch(() => {})
    .finally(() => peerProofAttempts.set(peer.id, { at: Date.now(), inFlight: false }));
}

function startUdpPeerDiscovery() {
  if (udpSocket) return;
  try {
    const sock = dgram.createSocket({ type: "udp4", reuseAddr: true });
    const selfNodeId = `node_${crypto.randomBytes(8).toString("hex")}`;

    sock.on("error", () => {});
    sock.on("message", (msg, rinfo) => {
      try {
        const parsed = parseUdpPresencePacket(msg, rinfo, selfNodeId, cachedDeps);
        if (parsed) {
          const peer = mergeDiscoveredPeer(discoveredPeers.get(parsed.id), parsed);
          discoveredPeers.set(peer.id, peer);
          maybeVerifyPeer(peer);
        }
      } catch {}
    });

    sock.bind(LAN_UDP_PORT, () => {
      try {
        sock.setBroadcast(true);
      } catch {}
      const broadcastPresence = () => {
        try {
          const packet = Buffer.from(
            JSON.stringify(
              buildUdpPresencePacket({
                nodeId: selfNodeId,
                port: lanHttpPort,
                deps: cachedDeps,
              })
            ),
            "utf8"
          );
          sock.send(packet, 0, packet.length, LAN_UDP_PORT, "255.255.255.255");
        } catch {}
      };
      broadcastPresence();
      announceInterval = setInterval(broadcastPresence, 6000);
    });

    udpSocket = sock;
  } catch {}
}

function getLanHubInfo(deps) {
  if (deps) cachedDeps = deps;
  const effectiveDeps = deps || cachedDeps || {};
  const lanIp = getLocalLanIpv4();
  const dropUrl = `http://${lanIp}:${lanHttpPort}/drop/${lanDropToken}`;
  const qrSvg = generateQrSvg(dropUrl, { fg: "#042f2e", bg: "#ecfeff" }) || "";
  const syncKey = String(effectiveDeps.syncKey || "").trim();
  const iphoneHubUrl =
    syncKey.length >= 12
      ? `${PUBLIC_SHARE_DOMAIN}/clip#key=${encodeURIComponent(syncKey)}`
      : `${PUBLIC_SHARE_DOMAIN}/clip`;
  const iphoneQrSvg =
    generateQrSvg(iphoneHubUrl, { fg: "#042f2e", bg: "#ecfeff" }) || "";
  const now = Date.now();
  const peers = [];
  for (const [k, p] of discoveredPeers.entries()) {
    if (now - p.lastSeen > 25000) {
      discoveredPeers.delete(k);
      peerProofAttempts.delete(k);
    } else {
      peers.push(p);
    }
  }
  return {
    ok: true,
    deviceName: os.hostname(),
    lanIp,
    lanPort: lanHttpPort,
    dropUrl,
    publicDomain: PUBLIC_SHARE_DOMAIN,
    iphoneHubUrl,
    iphoneQrSvg,
    cloudRelayLive: true,
    qrSvg,
    peers,
  };
}

function getQrForUrl(url) {
  return {
    ok: true,
    svg: generateQrSvg(String(url || ""), { fg: "#09090b", bg: "#ffffff" }) || "",
  };
}

async function sendItemToLanPeer(itemId, peerIp, peerPort, appDataDir) {
  const items = loadItems(appDataDir);
  const item = items.find((x) => x.id === itemId);
  if (!item) return { ok: false, error: "Item not found" };

  let dataBase64;
  if (item.filePath && fs.existsSync(item.filePath)) {
    const st = fs.statSync(item.filePath);
    if (st.size <= 50 * 1024 * 1024) {
      dataBase64 = fs.readFileSync(item.filePath).toString("base64");
    }
  }

  try {
    const res = await fetch(`http://${peerIp}:${Number(peerPort) || 18770}/api/lan/receive`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        kind: item.kind,
        title: item.title,
        text: item.textPreview,
        fileName: item.fileName || (item.filePath ? path.basename(item.filePath) : undefined),
        mimeType: item.mimeType,
        dataBase64,
        deviceName: os.hostname(),
      }),
      // The receiver asks its user to accept the item first (up to 60 s).
      signal: AbortSignal.timeout(75000),
    });
    if (res.status === 403 || res.status === 429) {
      return { ok: false, refused: true, error: (await res.text().catch(() => "")) || "Refused" };
    }
    return { ok: res.ok };
  } catch (err) {
    return { ok: false, error: String(err) };
  }
}

function stopLanHub() {
  if (cloudPollInterval) {
    clearInterval(cloudPollInterval);
    cloudPollInterval = null;
  }
  if (announceInterval) {
    clearInterval(announceInterval);
    announceInterval = null;
  }
  if (udpSocket) {
    try {
      udpSocket.close();
    } catch {}
    udpSocket = null;
  }
  discoveredPeers.clear();
  peerProofAttempts.clear();
  if (lanServer) {
    try {
      lanServer.close();
    } catch {}
    lanServer = null;
  }
}

module.exports = {
  PUBLIC_SHARE_DOMAIN,
  RELAY_MAX_FILE_BYTES,
  setRelayTokenSource,
  getRelayToken,
  resolveKaonaSharedRoot,
  getSharedClipboardDir,
  loadItems,
  saveItems,
  addClipboardItem,
  sanitizeNetworkPayload,
  isItemExpired,
  relayExpiry,
  findLanServableItem,
  syncCloudItems,
  dumpCurrentOsClipboard,
  deleteClipboardItem,
  togglePinClipboardItem,
  startLanHub,
  getLanHubInfo,
  getQrForUrl,
  sendItemToLanPeer,
  stopLanHub,
  computeLanAccountTag,
  computeLanProof,
  verifyLanPeer,
  mergeDiscoveredPeer,
  buildUdpPresencePacket,
  parseUdpPresencePacket,
};
