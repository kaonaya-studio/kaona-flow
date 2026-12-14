// Microsoft Store (MSIX) build of Kaona Flow: package identity, Store assets and the guards
// that keep the Store build off kaona-api, the UIPI bridge and the Startup folder.
// `npm test` runs it; engine/tests/test_windows_store.py
// covers the engine side.
import assert from "node:assert/strict";
import fs from "node:fs";
import Module, { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");

let passed = 0;
function test(name, fn) {
  fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

const pkg = JSON.parse(read("../package.json"));

test("appx: Kaonaya.KaonaFlow by Kaonaya, runFullTrust only, no auto-launch", () => {
  const a = pkg.build.appx;
  assert.equal(a.identityName, "Kaonaya.KaonaFlow");
  assert.equal(a.applicationId, "KaonaFlow");
  assert.equal(a.displayName, "Kaona Flow");
  assert.equal(a.publisher, "CN=Kaonaya");
  assert.equal(a.publisherDisplayName, "Kaonaya");
  assert.deepEqual(a.capabilities, ["runFullTrust"]);
  assert.equal(a.addAutoLaunchExtension, false);
  assert.match(a.artifactName, /_x64\.msix$/);
  // The prepackaged app's exe keeps its historic name.
  assert.equal(pkg.build.win.executableName, "Kaona Speech");
  assert.match(pkg.scripts["dist:msix"], /build_win_release\.ps1 -SkipInstaller -SkipZip && node scripts\/build-msix\.mjs$/);
});

test("Store assets: 6 logos at 100 % and 200 %, right sizes", () => {
  const sizes = { StoreLogo: [50, 50], Square44x44Logo: [44, 44], SmallTile: [71, 71], Square150x150Logo: [150, 150], Wide310x150Logo: [310, 150], LargeTile: [310, 310] };
  for (const [name, [w, h]] of Object.entries(sizes)) {
    for (const [suffix, k] of [["", 1], [".scale-200", 2]]) {
      const buf = fs.readFileSync(new URL(`../build/appx/${name}${suffix}.png`, import.meta.url));
      assert.equal(buf.readUInt32BE(16), w * k, `${name}${suffix} width`);
      assert.equal(buf.readUInt32BE(20), h * k, `${name}${suffix} height`);
    }
  }
});

test("build-msix: prepackaged win-unpacked, own output folder, no UIPI bridge exe", () => {
  const s = read("./build-msix.mjs");
  assert.match(s, /prepackaged: STAGE/);
  assert.match(s, /KaonaUipiBridge\.exe/);
  assert.match(s, /const OUT = path\.join\(RELEASE, "msix"\)/);
  assert.match(s, /KAONA_MSIX_IDENTITY_NAME/);
  assert.match(s, /KAONA_MSIX_PUBLISHER/);
});

test("installer script: -SkipInstaller builds no NSIS setup", () => {
  const ps = read("../../../installer/build_win_release.ps1");
  assert.match(ps, /\[switch\]\$SkipInstaller = \$false/);
  assert.match(ps, /if \(\$SkipInstaller\) \{[\s\S]*?\} elseif \(\$MakensisCandidates\.Count -gt 0\) \{/);
});

test("main: Store flag from process.windowsStore, passed to the engine, no quit-request watcher", () => {
  const m = read("../electron/main.cjs");
  assert.match(m, /Boolean\(process\.windowsStore\)/);
  assert.match(m, /if \(IS_WINDOWS_STORE\) childEnv\.KAONA_WINDOWS_STORE = "1";\s*else delete childEnv\.KAONA_WINDOWS_STORE;/);
  assert.match(m, /if \(process\.platform !== "win32" \|\| IS_WINDOWS_STORE\) return;/);
  assert.match(m, /ipcMain\.on\("kaona-flow:platform-info-sync"/);
});

function loadPreload(sendSync) {
  let exposed = null;
  const realLoad = Module._load;
  Module._load = function (request, ...rest) {
    if (request === "electron") {
      return {
        contextBridge: { exposeInMainWorld: (_k, v) => { exposed = v; } },
        ipcRenderer: { sendSync, invoke: () => Promise.resolve(), send: () => {}, on: () => {}, removeListener: () => {} },
      };
    }
    return realLoad.call(this, request, ...rest);
  };
  try {
    delete require.cache[require.resolve("../electron/preload.cjs")];
    require("../electron/preload.cjs");
  } finally {
    Module._load = realLoad;
  }
  return exposed;
}

test("preload: windowsStore from the main process, false when unknown", () => {
  assert.equal(loadPreload((ch) => (ch === "kaona-flow:platform-info-sync" ? { windowsStore: true } : null)).windowsStore, true);
  assert.equal(loadPreload(() => ({ windowsStore: false })).windowsStore, false);
  assert.equal(loadPreload(() => undefined).windowsStore, false);
  assert.equal(loadPreload(() => { throw new Error("no handler"); }).windowsStore, false);
});

test("renderer: no update check, no UIPI bridge, no start-up switch in the Store build", () => {
  const d = read("../src/components/Dashboard.tsx");
  const s = read("../src/components/SettingsAdvancedCards.tsx");
  assert.match(d, /const handleCheckUpdate = async \(\) => \{\s*\/\/[^\n]*\n\s*if \(IS_WINDOWS_STORE\) return;/);
  assert.match(d, /\{IS_WINDOWS_STORE \? \(\s*<span[\s\S]{0,200}settings\.storeManaged/);
  assert.match(d, /\{IS_WINDOWS_STORE \? \(\s*\/\/[^\n]*\n\s*<p[\s\S]{0,160}settings\.storeStartup/);
  for (const h of ["handleCheckSignedOta", "handleDownloadSignedOta", "handleApplySignedOta", "handleToggleUipi", "handleUpdateUipi"]) {
    assert.match(s, new RegExp(`const ${h} = async \\(\\) => \\{\\s*if \\(IS_WINDOWS_STORE\\) return;`), h);
  }
  assert.match(s, /\{!IS_WINDOWS_STORE && \(\s*<div[^>]*>\s*<div[^>]*>\s*<div[^>]*>\s*<h3[\s\S]{0,200}adv\.signedAutomaticUpdatesVVersion/);
  assert.match(s, /\{IS_WIN && !IS_WINDOWS_STORE && \(/);
  assert.match(s, /if \(IS_WIN && !IS_WINDOWS_STORE\) \{\s*try \{\s*const u = await apiFetch<UipiBridgeStatus>/);
});

test("15 languages: the Store texts", () => {
  const t = read("../src/i18n/translations.ts");
  for (const key of ["settings.storeManaged", "settings.storeVersion", "settings.storeStartup", "adv.uipiStoreUnavailable"]) {
    assert.equal(t.split(`"${key}":`).length - 1, 15, key);
  }
  assert.match(t, /"settings\.storeManaged": "Updated by the Microsoft Store"/);
  assert.match(t, /"settings\.storeManaged": "Mis à jour par le Microsoft Store"/);
});

console.log(`\n${passed}/${passed} passed.`);
