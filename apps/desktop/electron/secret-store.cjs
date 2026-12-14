// Secrets at rest (API keys, Kaona ID token, clipboard sync key) are sealed with the OS
// keystore through Electron's safeStorage: DPAPI on Windows, Keychain on macOS,
// libsecret/kwallet on Linux. A sealed value is stored as "enc:v1:<base64>".
//
// - Plaintext is still accepted on read (files from older versions) and migrated on the
//   next write.
// - When no real keystore exists (Linux "basic_text" backend, or before app ready), values
//   stay as they are: nothing is lost, they are just not encrypted.

const fs = require("fs");
const path = require("path");

const SECRET_PREFIX = "enc:v1:";

function createSecretStore({ safeStorage, isReady, platform = process.platform }) {
  const plainCache = new Map();

  async function canSeal() {
    try {
      if (!safeStorage || !isReady()) return false;
      if (!(await safeStorage.isAsyncEncryptionAvailable())) return false;
      if (
        platform === "linux" &&
        typeof safeStorage.getSelectedStorageBackend === "function" &&
        safeStorage.getSelectedStorageBackend() === "basic_text"
      ) {
        return false;
      }
      return true;
    } catch {
      return false;
    }
  }

  function isSealed(value) {
    return typeof value === "string" && value.startsWith(SECRET_PREFIX);
  }

  /** Seals a plaintext secret asynchronously; returns it unchanged when sealing is not possible. */
  async function seal(plain) {
    const v = typeof plain === "string" ? plain : String(plain ?? "");
    if (!v || isSealed(v) || !(await canSeal())) return v;
    try {
      const buf = await safeStorage.encryptStringAsync(v);
      const sealed = SECRET_PREFIX + buf.toString("base64");
      // Never replace a readable value with one we could not read back.
      const dec = await safeStorage.decryptStringAsync(
        Buffer.from(sealed.slice(SECRET_PREFIX.length), "base64")
      );
      const roundTrip = typeof dec === "string" ? dec : dec?.result;
      if (roundTrip !== v) {
        return v;
      }
      plainCache.set(sealed, v);
      return sealed;
    } catch {
      return v;
    }
  }

  const failedAt = new Map();

  /** Synchronous read from the in-memory cache warmed by `open()`. */
  function openCached(stored) {
    const s = typeof stored === "string" ? stored : "";
    if (!isSealed(s)) return { value: s, locked: false };
    if (plainCache.has(s)) return { value: plainCache.get(s), locked: false };
    return { value: "", locked: true };
  }

  /**
   * Opens a stored secret asynchronously. `locked: true` means it is sealed but cannot be read now:
   * before app ready, or the keystore refused (denied Keychain prompt, Linux keyring still
   * locked at login, profile copied to another account). Callers must then keep the stored
   * value as it is: never overwrite or regenerate it. A failure is retried after 60 s.
   */
  async function open(stored) {
    const s = typeof stored === "string" ? stored : "";
    if (!isSealed(s)) return { value: s, locked: false };
    if (plainCache.has(s)) return { value: plainCache.get(s), locked: false };
    try {
      if (!isReady()) return { value: "", locked: true };
    } catch {
      return { value: "", locked: true };
    }
    if (Date.now() - (failedAt.get(s) || 0) < 60000) return { value: "", locked: true };
    try {
      const dec = await safeStorage.decryptStringAsync(
        Buffer.from(s.slice(SECRET_PREFIX.length), "base64")
      );
      const v = typeof dec === "string" ? dec : dec?.result;
      if (typeof v !== "string") {
        failedAt.set(s, Date.now());
        return { value: "", locked: true };
      }
      plainCache.set(s, v);
      failedAt.delete(s);
      return {
        value: v,
        locked: false,
        shouldReEncrypt: Boolean(dec && typeof dec === "object" && dec.shouldReEncrypt),
      };
    } catch {
      failedAt.set(s, Date.now());
      return { value: "", locked: true };
    }
  }

  return { canSeal, isSealed, seal, open, openCached };
}

/** Writes through a temp file + rename, readable by the current user only (POSIX). */
function writeFileAtomic(filePath, data) {
  const tmp = path.join(
    path.dirname(filePath),
    `.${path.basename(filePath)}.${process.pid}.${Date.now()}.tmp`
  );
  fs.writeFileSync(tmp, data, { encoding: "utf8", mode: 0o600 });
  try {
    fs.renameSync(tmp, filePath);
  } catch {
    // Windows: rename can fail while another process (antivirus, sync tool) holds the file.
    try {
      fs.unlinkSync(tmp);
    } catch {}
    fs.writeFileSync(filePath, data, { encoding: "utf8", mode: 0o600 });
  }
}

module.exports = { SECRET_PREFIX, createSecretStore, writeFileAtomic };
