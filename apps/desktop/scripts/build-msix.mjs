// Microsoft Store package (MSIX / appx) for Kaona Flow: `npm run dist:msix`.
//
// Same conventions as Kaona Files (kaona-pdf, scripts/build-msix.mjs). Separate from the NSIS
// installer (`npm run dist:win`, installer/build_win_release.ps1), which stays the direct
// download. `dist:msix` first runs that script with -SkipInstaller -SkipZip: it builds
// dist-release/win-unpacked (app.asar + fuses, bundled engine, uv) and nothing else, so no
// Setup.exe, .zip or .sha256 next to a published release is touched. This script packs that
// folder as a prepackaged app. Output: dist-release/msix/Kaona Flow_<version>_x64.msix.
//
// The Store package leaves out the UIPI administrator bridge (KaonaUipiBridge.exe): a scheduled
// task started elevated is not allowed for a Store app.
//
// The package is left unsigned: Partner Center re-signs it with the Microsoft Store certificate
// at certification. Its identity must then match the values Partner Center gives for the
// reserved app name; set them without editing package.json:
//   KAONA_MSIX_IDENTITY_NAME   Package/Identity/Name       (default Kaonaya.KaonaFlow)
//   KAONA_MSIX_PUBLISHER       Package/Identity/Publisher  (default CN=Kaonaya)
// To sideload a local test build, sign it with a test certificate whose subject equals the
// publisher (signtool sign /fd SHA256 /f test.pfx ...) and trust that certificate first
// (on a separate test machine, not on an everyday computer).
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { build, Platform, Arch } from "electron-builder";

const DESKTOP = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const RELEASE = path.resolve(DESKTOP, "..", "..", "dist-release");
const UNPACKED = path.join(RELEASE, "win-unpacked");
const OUT = path.join(RELEASE, "msix");
const STAGE = path.join(OUT, "stage");
const EXE = "Kaona Speech.exe";
// Not in the Store package (see above).
const STORE_EXCLUDED = [path.join("resources", "engine", "win32", "KaonaUipiBridge.exe")];

function fail(msg) {
  console.error(`✗ ${msg}`);
  process.exit(1);
}

if (!fs.existsSync(path.join(UNPACKED, EXE)) || !fs.existsSync(path.join(UNPACKED, "resources", "engine-build.txt"))) {
  fail(`${UNPACKED} is missing or incomplete: run installer/build_win_release.ps1 -SkipInstaller -SkipZip first (npm run dist:msix does).`);
}

// makepri / makeappx: the Windows SDK installed on this PC (newest version with an x64 makeappx),
// unless ELECTRON_BUILDER_WINDOWS_KITS_PATH already points to one. The tools electron-builder
// downloads itself fail to start here (spawn UNKNOWN).
if (!process.env.ELECTRON_BUILDER_WINDOWS_KITS_PATH) {
  const kitsBin = "C:\\Program Files (x86)\\Windows Kits\\10\\bin";
  const kit = (fs.existsSync(kitsBin) ? fs.readdirSync(kitsBin) : [])
    .filter((v) => /^10\.\d+\.\d+\.\d+$/.test(v))
    .sort((a, b) => a.localeCompare(b, "en", { numeric: true }))
    .reverse()
    .map((v) => path.join(kitsBin, v, "x64"))
    .find((dir) => fs.existsSync(path.join(dir, "makeappx.exe")));
  if (kit) process.env.ELECTRON_BUILDER_WINDOWS_KITS_PATH = kit;
}

// Stage a copy: dist-release/win-unpacked stays the NSIS build's.
fs.rmSync(OUT, { recursive: true, force: true });
fs.mkdirSync(OUT, { recursive: true });
fs.cpSync(UNPACKED, STAGE, { recursive: true });
for (const rel of STORE_EXCLUDED) fs.rmSync(path.join(STAGE, rel), { force: true });
for (const rel of STORE_EXCLUDED) if (fs.existsSync(path.join(STAGE, rel))) fail(`${rel} still staged`);

const config = { directories: { output: OUT } };
const appx = {};
if (process.env.KAONA_MSIX_IDENTITY_NAME) appx.identityName = process.env.KAONA_MSIX_IDENTITY_NAME;
if (process.env.KAONA_MSIX_PUBLISHER) appx.publisher = process.env.KAONA_MSIX_PUBLISHER;

const artifacts = await build({
  projectDir: DESKTOP,
  prepackaged: STAGE,
  targets: Platform.WINDOWS.createTarget(["appx"], Arch.x64),
  publish: "never",
  config: Object.keys(appx).length ? { ...config, appx } : config,
});

fs.rmSync(STAGE, { recursive: true, force: true });
for (const file of artifacts) console.log("✓", file);
