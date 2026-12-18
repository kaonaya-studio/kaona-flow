// macOS updates for Kaona's Electron apps (Kaona Speech, Kaona Capture), from kaona-api:
//   GET /v1/updates/<app>/check?version=<current>&platform=darwin-aarch64
//   → { updateAvailable, latestVersion, notes, url, signature: "sha256:<hex>" }
// Before the archive (a zip of the .app made with ditto) replaces the app in place, in this
// order, any failure refusing the update:
//   1. its version is strictly newer than the running one;
//   2. it and its .sig come from https://<update server>/v1/updates/speech/files/ only,
//      redirects refused;
//   3. its SHA-256 matches the manifest;
//   4. <zip>.v3.sig, when published, is the Ed25519 signature, by the Kaona suite key, of
//      kaona-flow-update:v3:platform:darwin-aarch64:version:<x.y.z>:sha256:<computed sha-256>;
//      otherwise (404) <zip>.sig, of kaona-flow-update:v2:version:<x.y.z>:sha256:<…>, while
//      MIN_SIGNATURE_VERSION is 2 (update-signature.cjs);
//   5. the single .app inside passes codesign --verify --deep --strict with a Developer ID
//      Application certificate of team P5XGV7D886, and again once copied next to the app;
//   6. it then replaces the app by two renames (swapBundle), never leaving two apps or none.
// Started from kaona-capture/electron/mac-updater.cjs; steps 1, 2, 4 and the stricter 5 are Flow's.

const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { execFileSync, spawnSync } = require("child_process");
const { app, dialog } = require("electron");
const sig = require("./update-signature.cjs");
const services = require("./services.cjs");
const { afterStartup, UPDATE_CHECK_AFTER_MS } = require("./after-startup.cjs");

// As on the engine side, an installed app does not read the environment. A
// program of the account could otherwise silence updates (KAONA_API pointing at a server that
// always answers "up to date") or have them installed without asking (KAONA_UPDATE_AUTO). These
// variables only count in a development build (process.defaultApp: `electron .`).
function devEnv(name, proc = process) {
  return proc && proc.defaultApp ? (proc.env || {})[name] : undefined;
}
// "" when the build has no update server: check() then does nothing.
function apiBase(proc = process) {
  return services.apiBase(proc);
}
const TEAM_ID = "P5XGV7D886";
// The only macOS build published (check() refuses an answer without it); named by a v3 signature.
const UPDATE_PLATFORM = "darwin-aarch64";
const CHECK_EVERY_MS = 6 * 60 * 60 * 1000;

function bundlePath() {
  // …/Kaona Speech.app/Contents/MacOS/Electron → …/Kaona Speech.app
  return path.resolve(path.dirname(process.execPath), "..", "..");
}

// En mode « 100 % local strict », aucune requête vers le serveur de mises à jour.
// L'app hôte fournit `isStrictLocal` (elle demande le réglage à son moteur). L'ancienne version
// cherchait du texte dans le fichier SQLite, ce qui ne reflétait pas la valeur du réglage.
// Réponse inconnue (moteur pas encore prêt) : on s'abstient, la vérification suivante réessaiera.
async function strictLocalBlocks(isStrictLocal) {
  if (typeof isStrictLocal !== "function") return false;
  try {
    return (await isStrictLocal()) !== false;
  } catch {
    return true;
  }
}

function newerThan(candidate, current) {
  const parse = (v) => String(v || "").split(".").map((n) => parseInt(n, 10) || 0);
  const [a, b] = [parse(candidate), parse(current)];
  for (let i = 0; i < 3; i++) if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0);
  return false;
}

async function check(appKey, version, isStrictLocal) {
  if (await strictLocalBlocks(isStrictLocal)) return null;
  const api = apiBase();
  if (!api) return null;
  const url = `${api}/v1/updates/${appKey}/check?version=${encodeURIComponent(version)}&platform=darwin-aarch64`;
  const res = await fetch(url, { signal: AbortSignal.timeout(15000) });
  if (!res.ok) throw new Error(`vérification : erreur ${res.status}`);
  const info = await res.json();
  if (!info.updateAvailable || !info.url || !/^sha256:[0-9a-f]{64}$/.test(String(info.signature || ""))) return null;
  // Only a darwin build: the check falls back to another platform when this one has none.
  if (!info.platforms || !info.platforms["darwin-aarch64"]) return null;
  // No downgrade, whatever the server says.
  if (!/^\d+\.\d+\.\d+$/.test(String(info.latestVersion || "")) || !newerThan(info.latestVersion, version)) return null;
  return info;
}

function isSafeUpdateUrl(urlString) {
  try {
    return sig.isTrustedUpdateDownloadUrl(new URL(urlString));
  } catch {
    return false;
  }
}

async function download(url, dest) {
  if (!isSafeUpdateUrl(url)) throw new Error("URL de mise à jour non autorisée");
  // redirect "error": a 3xx would leave the pinned host.
  const res = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(15 * 60 * 1000) });
  if (!res.ok) throw new Error(`téléchargement : erreur ${res.status}`);
  const buf = Buffer.from(await res.arrayBuffer());
  fs.writeFileSync(dest, buf);
  return crypto.createHash("sha256").update(buf).digest("hex");
}

/**
 * Fetches the signature and checks it against this platform, the version and the computed SHA-256.
 * Fail-closed. <zip>.v3.sig first (bound to darwin-aarch64): when served, it alone
 * decides; a clean 404 means "not published", then <zip>.sig (v2) while MIN_SIGNATURE_VERSION is 2.
 * Returns the format that passed (3 or 2).
 */
async function checkPublisherSignature(zipUrl, version, sha256Hex) {
  if (!sig.isSignatureCheckEnabled()) throw new Error("clé de signature absente : mise à jour refusée");
  const sig3Url = sig.signatureV3UrlFor(zipUrl);
  const sigUrl = sig.signatureUrlFor(zipUrl);
  if (!isSafeUpdateUrl(sig3Url) || !isSafeUpdateUrl(sigUrl)) throw new Error("adresse de la signature non autorisée");
  const get = async (url) => {
    const res = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(15000) });
    const body = Buffer.from(await res.arrayBuffer());
    if (res.ok && body.length > sig.MAX_SIGNATURE_BYTES) throw new Error("signature de l'éditeur trop longue : mise à jour refusée");
    return { status: res.status, text: res.ok ? body.toString("ascii") : null };
  };
  const v3 = await get(sig3Url);
  let v2 = { text: null };
  if (v3.status !== 200 && v3.status !== 404) {
    throw new Error(`signature de l'éditeur (v3) illisible (HTTP ${v3.status}) : mise à jour refusée`);
  }
  if (v3.status === 404) {
    if (sig.MIN_SIGNATURE_VERSION > 2) throw new Error("signature de l'éditeur liée à la plateforme (v3) absente : mise à jour refusée");
    v2 = await get(sigUrl);
    if (v2.status !== 200) throw new Error(`signature de l'éditeur absente (HTTP ${v2.status}) : mise à jour refusée`);
  }
  const used = sig.verifyUpdateSignatures({
    publicKeyHex: sig.UPDATE_PUBLIC_KEY_HEX,
    platform: UPDATE_PLATFORM,
    version,
    sha256: sha256Hex,
    v3Text: v3.text,
    v2Text: v2.text,
  });
  if (!used) throw new Error("signature de l'éditeur invalide pour cette version : mise à jour refusée");
  return used;
}

/**
 * Verifies that appDir is signed with a Developer ID Application certificate issued by Apple
 * to our Team ID (MAC-2 hardening; same requirement as kaona-wheel/electron/mac-update-verify.cjs).
 */
function teamOf(appDir) {
  const req =
    "anchor apple generic" +
    " and certificate 1[field.1.2.840.113635.100.6.2.6] exists" +
    " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" +
    ` and certificate leaf[subject.OU] = "${TEAM_ID}"`;
  const verify = spawnSync(
    "/usr/bin/codesign",
    ["--verify", "--deep", "--strict", `-R=${req}`, appDir],
    { encoding: "utf8" }
  );
  if (verify.status === 0) {
    return TEAM_ID;
  }
  return null;
}

/**
 * Puts `fresh` (an .app already checked) in place of `target`, the running bundle.
 *
 * Before, the running app was renamed, the new one copied with ditto, then the old one deleted:
 * any error after the rename (copy across volumes, delete) left two apps in /Applications or none,
 * with no relaunch. Now (same as kaona-capture 87b2e7c + 928e5ac):
 *   1. the new app is copied next to the target, in `.<name>.app.new-<t>/<name>.app` (same
 *      volume, still named .app for codesign), and its signature checked again there;
 *   2. two renames swap them (old → `<name>.app.old-<t>`, new → target), the first one undone if
 *      the second fails;
 *   3. the old app and the staging folder are deleted if possible; otherwise sweepLeftovers()
 *      does it at the next start.
 * /Applications not writable (app installed by another account): nothing is touched, the reason
 * goes to the log; no administrator prompt. Dependencies are injected for scripts/check-updates.mjs.
 */
// macOS paths (also in the Windows tests): POSIX joins.
function swapBundle({ fresh, target, now = Date.now(), fsx = fs, exec = execFileSync, verify, log = () => {} }) {
  const stagingDir = path.posix.join(path.posix.dirname(target), `.${path.posix.basename(target)}.new-${now}`);
  const staged = path.posix.join(stagingDir, path.posix.basename(target));
  const old = `${target}.old-${now}`;
  const rm = (p) => {
    try {
      fsx.rmSync(p, { recursive: true, force: true });
      return true;
    } catch (e) {
      log(`suppression impossible pour l'instant : ${p} (${e && e.code ? e.code : e})`);
      return false;
    }
  };
  const denied = (e) => {
    if (!isPermissionError(e)) return e;
    log(`droits insuffisants sur ${path.posix.dirname(target)} : l'appli doit être remplacée par un compte administrateur`);
    return new Error(`${path.posix.dirname(target)} protégé : mise à jour impossible depuis ce compte`);
  };
  try {
    exec("/usr/bin/ditto", [fresh, staged]);
  } catch (e) {
    rm(stagingDir);
    throw denied(e);
  }
  if (verify && !verify(staged)) {
    rm(stagingDir);
    throw new Error("copie de la nouvelle version incomplète : mise à jour refusée");
  }
  try {
    fsx.renameSync(target, old);
  } catch (e) {
    rm(stagingDir);
    throw denied(e);
  }
  try {
    fsx.renameSync(staged, target);
  } catch (e) {
    fsx.renameSync(old, target);
    rm(stagingDir);
    throw e;
  }
  rm(stagingDir);
  return { swapped: true, oldRemoved: rm(old) };
}

function isPermissionError(e) {
  const code = e && e.code;
  const text = `${(e && e.stderr) || ""}${(e && e.message) || ""}`;
  return code === "EACCES" || code === "EPERM" || /Permission denied|Operation not permitted/i.test(text);
}

/** Removes `<name>.app.old-*` and `.<name>.app.new-*` left next to the bundle by an interrupted update. */
function sweepLeftovers(target, { fsx = fs, log = () => {} } = {}) {
  const dir = path.posix.dirname(target);
  const base = path.posix.basename(target);
  let names = [];
  try {
    names = fsx.readdirSync(dir);
  } catch (e) {
    return 0;
  }
  let removed = 0;
  for (const name of names) {
    if (!(name.startsWith(`${base}.old-`) || name.startsWith(`.${base}.new-`))) continue;
    try {
      fsx.rmSync(path.posix.join(dir, name), { recursive: true, force: true });
      removed++;
      log(`reste d'une mise à jour supprimé : ${name}`);
    } catch (e) {}
  }
  return removed;
}

/** ~/Library/Logs/<display name>/updates.log: an update that fails can be read afterwards. */
function logFile(uiName) {
  return path.join(os.homedir(), "Library", "Logs", uiName, "updates.log");
}

/** Downloads, verifies and swaps the app; returns true when the new one is in place. */
async function install(info, appName, log) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-update-"));
  try {
    const zip = path.join(work, "update.zip");
    const sum = await download(info.url, zip);
    if (`sha256:${sum}` !== info.signature) throw new Error("empreinte SHA-256 différente : mise à jour refusée");
    await checkPublisherSignature(info.url, info.latestVersion, sum);
    const out = path.join(work, "x");
    fs.mkdirSync(out);
    execFileSync("/usr/bin/ditto", ["-x", "-k", zip, out]);
    const entries = fs.readdirSync(out).filter((n) => n !== "__MACOSX");
    if (entries.length !== 1 || entries[0] !== `${appName}.app`) throw new Error(`l'archive doit contenir seulement ${appName}.app`);
    const fresh = path.join(out, entries[0]);
    const st = fs.lstatSync(fresh);
    if (st.isSymbolicLink() || !st.isDirectory()) throw new Error(`${appName}.app n'est pas un dossier`);
    const team = teamOf(fresh);
    if (team !== TEAM_ID) throw new Error(`signature inattendue (${team || "aucune"}) : mise à jour refusée`);
    const res = swapBundle({
      fresh,
      target: bundlePath(),
      verify: (dir) => teamOf(dir) === TEAM_ID,
      log,
    });
    log(`installée : ${info.latestVersion}${res.oldRemoved ? "" : " (ancienne version supprimée au prochain lancement)"}`);
    return true;
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

/**
 * Starts the checks: 10 seconds after launch (after-startup.cjs), then every 6 hours. When a version is
 * ready, asks once: « Installer et relancer » or « Plus tard » (asked again next time).
 */
function start({ appKey, appName, displayName, version, beforeRelaunch, isStrictLocal, onAvailable }) {
  const uiName = displayName || appName;
  // Not app.isPackaged (decided by the binary's name, « Electron » in these apps): a bundle in /Applications.
  if (process.platform !== "darwin" || process.defaultApp || !process.execPath.startsWith("/Applications/")) return null;
  // Also written to ~/Library/Logs/Kaona Flow/updates.log: an update that fails can be read.
  const log = (msg) => {
    console.log(`[mises à jour] ${msg}`);
    try {
      fs.mkdirSync(path.dirname(logFile(uiName)), { recursive: true });
      fs.appendFileSync(logFile(uiName), `${new Date().toISOString()} ${msg}\n`);
    } catch (e) {}
  };
  sweepLeftovers(bundlePath(), { log });
  let busy = false;
  // Returns what happened, for a manual check from the app: "up-to-date", "later", "installed", or an error.
  const run = async () => {
    if (busy) return "busy";
    busy = true;
    try {
      const info = await check(appKey, version, isStrictLocal);
      if (!info) return "up-to-date";
      // The window shows its "update available" icon (Kaona Flow) until the update is installed.
      try {
        if (typeof onAvailable === "function") onAvailable({ version: String(info.latestVersion || "") });
      } catch (e) {}
      // KAONA_UPDATE_AUTO=1 (accept without asking) counts in a development build only.
      // start() already returns early in such a build, so an installed app always asks.
      const { response } = devEnv("KAONA_UPDATE_AUTO") === "1" ? { response: 0 } : await dialog.showMessageBox({
        type: "info",
        buttons: ["Installer et relancer", "Plus tard"],
        defaultId: 0,
        cancelId: 1,
        message: `${uiName} ${info.latestVersion} est disponible`,
        detail: (info.notes || "").slice(0, 600) || `Tu as la version ${version}.`,
      });
      if (response !== 0) return "later";
      if (await install(info, appName, log)) {
        if (beforeRelaunch) await beforeRelaunch();
        app.relaunch();
        app.exit(0);
        return "installed";
      }
      return "later";
    } catch (e) {
      log(`échec : ${e && e.message ? e.message : e}`);
      return `erreur : ${e && e.message ? e.message : e}`;
    } finally {
      busy = false;
    }
  };
  // First automatic check once the app has opened (after-startup.cjs), then every 6 hours.
  afterStartup(run, UPDATE_CHECK_AFTER_MS);
  setInterval(run, CHECK_EVERY_MS);
  return run;
}

module.exports = { start, check, apiBase, devEnv, newerThan, isSafeUpdateUrl, checkPublisherSignature, swapBundle, sweepLeftovers, isPermissionError };
