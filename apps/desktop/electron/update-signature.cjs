// Ed25519 signature of Kaona Flow updates (macOS, mac-updater.cjs), on top of the SHA-256 of
// the manifest. Adapted from kaona-wheel/electron/update-signature.cjs; the engine checks the
// same format in engine/update_signature.py for Windows and Linux.
//
// Why: the manifest (version, URL, SHA-256) comes from kaona-api, relayed by
// Kaona Studio. Whoever controls either server could point every Flow at a
// file of their choice with its matching SHA-256. A signature made offline with
// a private key that never sits on those servers closes that gap.
//
// Format (same scheme as Kaona Frame's v2 signatures, scripts/sign-update.mjs):
//   <installer>.sig, next to the installer in kaona-api: one line, 128 hex chars,
//   the Ed25519 signature of
//     kaona-flow-update:v2:version:<x.y.z>:sha256:<sha-256 hex of the installer>
//   The app id stops a package signed for another Kaona app (if the suite shares
//   one key) from passing as a Flow update; the version stops an older signed
//   installer from being replayed as a new one.
//
// A missing, malformed or wrong signature refuses the update: there is no
// fallback. A packaged build without a key refuses every update (fail-closed).
//
// v3: <installer>.v3.sig, same key and same content (128 hex chars), signs
//     kaona-flow-update:v3:platform:<platform>:version:<x.y.z>:sha256:<sha-256 hex>
//   with <platform> in UPDATE_PLATFORMS. Transition (verifyUpdateSignatures, as in
//   engine/update_signature.py): a .v3.sig that is served must be valid for this platform;
//   when it is absent (404), the v2 .sig counts while MIN_SIGNATURE_VERSION is 2. Until it is 3,
//   a server that hides the .v3.sig still gets the v2 accepted.
//
// Key: the offline Ed25519 key of the Kaona Electron suite. The private key lives only on the
// maintainer's build machine (scripts/sign-update.mjs reads it from the file named by
// KAONA_UPDATE_SIGNING_KEY): never in Git, on the update server or in CI.

const crypto = require("node:crypto");

// Raw 32-byte Ed25519 public key of the suite, 64 hex chars.
const UPDATE_PUBLIC_KEY_HEX = "c8a7c653db685cc726c96f31fe07babe3f18496cc2bc57d001874bc354f5389a";

// Installers and their .sig are only ever downloaded from here:
// one host, one path, HTTPS, default port. A redirect elsewhere is refused.
// The update server's host comes from the build (services.cjs); without one nothing is trusted.
function updateDownloadHost() {
  return require("./services.cjs").apiHost();
}
const UPDATE_DOWNLOAD_PATH_PREFIX = "/v1/updates/speech/files/";

const SIGNED_MESSAGE_PREFIX = "kaona-flow-update:v2";
const SIGNED_MESSAGE_PREFIX_V3 = "kaona-flow-update:v3";
const UPDATE_PLATFORMS = Object.freeze(["windows-x86_64", "darwin-aarch64", "linux-x86_64", "linux-aarch64"]);
// Oldest signature format still accepted: 2 during the transition, 3 to require the platform binding.
const MIN_SIGNATURE_VERSION = 2;
const RELEASE_VERSION_RE = /^\d{1,6}\.\d{1,6}\.\d{1,6}$/;
const SHA256_RE = /^[a-f0-9]{64}$/;
const SIGNATURE_RE = /^[a-f0-9]{128}$/;
const KEY_RE = /^[a-f0-9]{64}$/;
const SPKI_ED25519_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const MAX_SIGNATURE_BYTES = 4096;

function signedMessage(version, sha256Hex) {
  const v = String(version || "");
  const sha = String(sha256Hex || "").toLowerCase();
  if (!RELEASE_VERSION_RE.test(v)) throw new Error(`invalid release version: ${v}`);
  if (!SHA256_RE.test(sha)) throw new Error("invalid sha256");
  return Buffer.from(`${SIGNED_MESSAGE_PREFIX}:version:${v}:sha256:${sha}`, "utf8");
}

function signedMessageV3(platform, version, sha256Hex) {
  const plat = String(platform || "");
  if (!UPDATE_PLATFORMS.includes(plat)) throw new Error(`invalid platform: ${plat}`);
  const v2 = signedMessage(version, sha256Hex).toString("utf8"); // validates version and sha256
  return Buffer.from(`${SIGNED_MESSAGE_PREFIX_V3}:platform:${plat}${v2.slice(SIGNED_MESSAGE_PREFIX.length)}`, "utf8");
}

function publicKeyFromHex(hex) {
  const clean = String(hex || "").trim().toLowerCase();
  if (!KEY_RE.test(clean)) return null;
  return crypto.createPublicKey({
    key: Buffer.concat([SPKI_ED25519_PREFIX, Buffer.from(clean, "hex")]),
    format: "der",
    type: "spki",
  });
}

/** Content of a .sig file: one line of 128 hex chars (trailing newline allowed). */
function parseSignatureText(text) {
  const clean = String(text || "").trim().toLowerCase();
  return SIGNATURE_RE.test(clean) ? clean : null;
}

/** True only for a valid signature of exactly this version and this SHA-256. */
function verifyUpdateSignature({ publicKeyHex, version, sha256, signatureHex }) {
  try {
    const key = publicKeyFromHex(publicKeyHex);
    const sig = parseSignatureText(signatureHex);
    if (!key || !sig) return false;
    return crypto.verify(null, signedMessage(version, sha256), key, Buffer.from(sig, "hex"));
  } catch {
    return false;
  }
}

/** True only for a valid v3 signature of exactly this platform, version and SHA-256. */
function verifyUpdateSignatureV3({ publicKeyHex, platform, version, sha256, signatureHex }) {
  try {
    const key = publicKeyFromHex(publicKeyHex);
    const sig = parseSignatureText(signatureHex);
    if (!key || !sig) return false;
    return crypto.verify(null, signedMessageV3(platform, version, sha256), key, Buffer.from(sig, "hex"));
  } catch {
    return false;
  }
}

/**
 * Transition rule between v2 and v3 (same as engine/update_signature.py verify_update_signatures).
 * v3Text / v2Text: content of <url>.v3.sig / <url>.sig, null when absent. Returns 3, 2 or 0 (refused).
 */
function verifyUpdateSignatures({ publicKeyHex, platform, version, sha256, v3Text, v2Text, minVersion = MIN_SIGNATURE_VERSION }) {
  if (v3Text != null) return verifyUpdateSignatureV3({ publicKeyHex, platform, version, sha256, signatureHex: v3Text }) ? 3 : 0;
  if (minVersion <= 2 && v2Text != null && verifyUpdateSignature({ publicKeyHex, version, sha256, signatureHex: v2Text })) return 2;
  return 0;
}

function isSignatureCheckEnabled(publicKeyHex = UPDATE_PUBLIC_KEY_HEX) {
  return KEY_RE.test(String(publicKeyHex || "").trim().toLowerCase());
}

/** True only for https://<update server>/v1/updates/speech/files/<name>; false when no server is configured. */
function isTrustedUpdateDownloadUrl(parsedUrl) {
  if (!parsedUrl || parsedUrl.protocol !== "https:") return false;
  const host = updateDownloadHost();
  if (!host || parsedUrl.hostname.toLowerCase() !== host) return false;
  if (parsedUrl.port && parsedUrl.port !== "443") return false;
  if (parsedUrl.username || parsedUrl.password) return false;
  const p = parsedUrl.pathname;
  if (!p.startsWith(UPDATE_DOWNLOAD_PATH_PREFIX)) return false;
  const name = p.slice(UPDATE_DOWNLOAD_PATH_PREFIX.length);
  return /^[A-Za-z0-9._%-]+$/.test(name) && !name.includes("..") && !/%2f|%5c/i.test(name);
}

/** Where the signature of an installer is published: same URL, ".sig" appended to the path. */
function signatureUrlFor(installerUrl) {
  const u = new URL(installerUrl);
  u.pathname = `${u.pathname}.sig`;
  u.search = "";
  u.hash = "";
  return u.toString();
}

/** Where the v3 signature is published: same URL, ".v3.sig" appended to the path. */
function signatureV3UrlFor(installerUrl) {
  const u = new URL(installerUrl);
  u.pathname = `${u.pathname}.v3.sig`;
  u.search = "";
  u.hash = "";
  return u.toString();
}

module.exports = {
  UPDATE_PUBLIC_KEY_HEX,
  updateDownloadHost,
  UPDATE_DOWNLOAD_PATH_PREFIX,
  SIGNED_MESSAGE_PREFIX,
  SIGNED_MESSAGE_PREFIX_V3,
  UPDATE_PLATFORMS,
  MIN_SIGNATURE_VERSION,
  MAX_SIGNATURE_BYTES,
  signedMessage,
  signedMessageV3,
  publicKeyFromHex,
  parseSignatureText,
  verifyUpdateSignature,
  verifyUpdateSignatureV3,
  verifyUpdateSignatures,
  isSignatureCheckEnabled,
  isTrustedUpdateDownloadUrl,
  signatureUrlFor,
  signatureV3UrlFor,
};
