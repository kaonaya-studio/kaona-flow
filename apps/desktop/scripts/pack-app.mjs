#!/usr/bin/env node
// Packs a staged Kaona Flow app into resources/app.asar and sets the Electron fuses.
// Called by installer/build_win_release.ps1, installer/build_linux_release.sh and
// apps/macos/build_full_app.sh, after the Electron runtime and resources/app are staged and
// BEFORE any code signing (flipping a fuse rewrites the binary).
//
//   node scripts/pack-app.mjs pack   <resources dir> <electron binary | Kaona Speech.app>
//   node scripts/pack-app.mjs verify <resources dir> <electron binary | Kaona Speech.app>
//
// pack:   resources/app -> resources/app.asar (icons unpacked: the Windows shell reads the
//         taskbar icon path itself, outside Electron), removes resources/app, flips the fuses.
// verify: fails unless the archive and the fuses are what a release must ship.
//
// macOS (the second argument is the .app): the SHA-256 of the archive's header is written to
// Info.plist (ElectronAsarIntegrity) and the integrity fuse is on, so Electron refuses to start
// on an app.asar changed after the build (same as kaona-capture scripts/apply-fuses.mjs). Run it
// after the last Info.plist edit: the bundle is then signed ad hoc, the build signs it again.

import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { createPackageWithOptions, listPackage, extractFile, getRawHeader } from "@electron/asar";
import { flipFuses, getCurrentFuseWire, FuseState, FuseVersion, FuseV1Options } from "@electron/fuses";

// Every fuse set explicitly (strictlyRequireAllFuses): an Electron upgrade that adds one
// makes this script fail instead of shipping an unknown default.
export const FUSES = {
  version: FuseVersion.V1,
  strictlyRequireAllFuses: true,
  // ELECTRON_RUN_AS_NODE would turn the signed binary into a plain Node.js interpreter.
  [FuseV1Options.RunAsNode]: false,
  [FuseV1Options.EnableCookieEncryption]: true,
  // NODE_OPTIONS / --inspect would let anything that starts the app inject code into it.
  [FuseV1Options.EnableNodeOptionsEnvironmentVariable]: false,
  [FuseV1Options.EnableNodeCliInspectArguments]: false,
  // Needs the archive's hash embedded in the binary (Info.plist on macOS, an exe resource on
  // Windows). Written on macOS only (fusesFor): turned on without it, the app would not start.
  // Windows: not turned on yet; Linux: not supported by Electron.
  [FuseV1Options.EnableEmbeddedAsarIntegrityValidation]: false,
  // A resources/app folder left next to app.asar (old install, planted folder) is ignored.
  [FuseV1Options.OnlyLoadAppFromAsar]: true,
  [FuseV1Options.LoadBrowserProcessSpecificV8Snapshot]: false,
  // The pages are file:// with ES module scripts: kept as in Electron's default.
  [FuseV1Options.GrantFileProtocolExtraPrivileges]: true,
  [FuseV1Options.WasmTrapHandlers]: true,
};

/** A macOS bundle is given as its .app folder. */
const isMacBundle = (target) => /\.app$/i.test(target.replace(/[\\/]+$/, ""));

/** The fuses for this target: on macOS, asar integrity on and the bundle re-signed ad hoc. */
export function fusesFor(target) {
  if (!isMacBundle(target)) return FUSES;
  return {
    ...FUSES,
    [FuseV1Options.EnableEmbeddedAsarIntegrityValidation]: true,
    // arm64 refuses a modified binary until it is signed again; the build signs the whole
    // bundle right after (Developer ID or ad hoc).
    resetAdHocDarwinSignature: true,
  };
}

/** SHA-256 of the archive's header, the value Electron checks against Info.plist on macOS. */
export function asarHeaderHash(asar) {
  return crypto.createHash("sha256").update(getRawHeader(asar).headerString).digest("hex");
}

function writeMacIntegrity(app, asar) {
  const plist = path.join(app, "Contents", "Info.plist");
  const value = JSON.stringify({ "Resources/app.asar": { algorithm: "SHA256", hash: asarHeaderHash(asar) } });
  try {
    execFileSync("plutil", ["-remove", "ElectronAsarIntegrity", plist], { stdio: "ignore" });
  } catch {}
  execFileSync("plutil", ["-insert", "ElectronAsarIntegrity", "-json", value, plist]);
}

function readMacIntegrity(app) {
  const plist = path.join(app, "Contents", "Info.plist");
  try {
    const out = execFileSync("plutil", ["-extract", "ElectronAsarIntegrity", "json", "-o", "-", plist], { encoding: "utf8" });
    return JSON.parse(out)["Resources/app.asar"] || null;
  } catch {
    return null;
  }
}

const UNPACK = "*.{ico,png,icns}";
const REQUIRED = ["/package.json", "/electron/main.cjs", "/electron/preload.cjs", "/electron/window-security.cjs", "/dist/index.html"];

function fail(msg) {
  console.error(`pack-app: ${msg}`);
  process.exit(1);
}

async function pack(resDir, exe) {
  const appDir = path.join(resDir, "app");
  const asar = path.join(resDir, "app.asar");
  if (!fs.existsSync(path.join(appDir, "package.json"))) fail(`${appDir} has no package.json`);
  fs.rmSync(asar, { force: true });
  fs.rmSync(`${asar}.unpacked`, { recursive: true, force: true });
  await createPackageWithOptions(appDir, asar, { unpack: UNPACK });
  fs.rmSync(appDir, { recursive: true, force: true });
  fs.rmSync(path.join(resDir, "default_app.asar"), { force: true });
  if (isMacBundle(exe)) writeMacIntegrity(exe, asar);
  await flipFuses(exe, fusesFor(exe));
  console.log(`pack-app: ${asar} (${(fs.statSync(asar).size / 1048576).toFixed(1)} MB), fuses set on ${path.basename(exe)}`);
}

async function verify(resDir, exe) {
  const asar = path.join(resDir, "app.asar");
  if (!fs.existsSync(asar)) fail("no app.asar");
  if (fs.existsSync(path.join(resDir, "app"))) fail("resources/app is still there");
  if (fs.existsSync(path.join(resDir, "default_app.asar"))) fail("default_app.asar is still there");
  const files = listPackage(asar, { isPack: false }).map((f) => f.replace(/\\/g, "/"));
  for (const f of REQUIRED) if (!files.includes(f)) fail(`${f} missing from app.asar`);
  const ours = fs.readFileSync(new URL("../electron/window-security.cjs", import.meta.url));
  if (!extractFile(asar, "electron/window-security.cjs").equals(ours)) fail("window-security.cjs in app.asar differs from apps/desktop/electron");
  for (const f of files.filter((x) => x.startsWith("/electron/") && x.endsWith(".cjs"))) {
    const src = extractFile(asar, f.slice(1)).toString("utf8");
    if (/bridgePort|localBridgeUrl\s*[,:=]|https?:\/\/127\.0\.0\.1:18769/.test(src)) fail(`${f} still points at Capture's port 18769`);
  }
  const icon = process.platform === "win32" ? "icon.ico" : "icon.png";
  if (!fs.existsSync(path.join(`${asar}.unpacked`, "electron", icon))) fail(`electron/${icon} not unpacked`);
  if (isMacBundle(exe)) {
    const integrity = readMacIntegrity(exe);
    if (!integrity || integrity.algorithm !== "SHA256" || integrity.hash !== asarHeaderHash(asar)) {
      fail("ElectronAsarIntegrity in Info.plist missing or not the hash of app.asar");
    }
  }
  const wire = await getCurrentFuseWire(exe);
  for (const [key, want] of Object.entries(fusesFor(exe))) {
    if (!/^\d+$/.test(key)) continue;
    const on = wire[key] === FuseState.ENABLE;
    if (on !== want) fail(`fuse ${FuseV1Options[key]} is ${on ? "on" : "off"}, expected ${want ? "on" : "off"}`);
  }
  console.log(`pack-app: verified ${files.length} entries in app.asar and ${Object.keys(FUSES).filter((k) => /^\d+$/.test(k)).length} fuses`);
}

// Imported by scripts/check-pack.mjs (npm test) for fusesFor / asarHeaderHash: no command then.
const [cmd, resDir, exe] = process.argv.slice(2);
// Real paths: Node resolves the main module through symlinks, argv[1] does not.
const realOrSelf = (p) => {
  try {
    return fs.realpathSync(p);
  } catch {
    return path.resolve(p);
  }
};
const isMain = Boolean(process.argv[1]) && realOrSelf(process.argv[1]) === realOrSelf(fileURLToPath(import.meta.url));
if (isMain) {
  if (!resDir || !exe || !fs.existsSync(exe)) fail("usage: pack-app.mjs pack|verify <resources dir> <electron binary | .app>");
  if (cmd === "pack") await pack(path.resolve(resDir), path.resolve(exe));
  else if (cmd === "verify") await verify(path.resolve(resDir), path.resolve(exe));
  else fail(`unknown command ${cmd}`);
}
