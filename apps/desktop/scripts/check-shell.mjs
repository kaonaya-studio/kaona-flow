// npm test: the window shell of Kaona Flow.
//   - electron/window-prefs.cjs: defaults (today's behaviour), booleans only, saved and read back;
//   - src/i18n/shellStrings.ts: the 15 languages carry every key, with the same {placeholders};
//   - no emoji in what the browser sign-in, the tray menu and the window settings show;
//   - the macOS menu bar icon is a Template image, the overlays stay out of Mission Control.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..");
// Windows checkouts are CRLF (core.autocrlf): the patterns below are written for LF.
const read = (rel) => fs.readFileSync(path.join(root, rel), "utf8").replace(/\r\n/g, "\n");

// ── window-prefs.cjs ──
{
  const { DEFAULTS, normalize, createWindowPrefs, FILE_NAME } = require(path.join(root, "electron/window-prefs.cjs"));
  assert.deepEqual(DEFAULTS, { closeToBackground: true, hideFromDockWhenMinimized: false });
  assert.deepEqual(normalize(null), DEFAULTS);
  assert.deepEqual(normalize({ closeToBackground: "false", hideFromDockWhenMinimized: 1, extra: true }), DEFAULTS);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-window-prefs-"));
  try {
    const prefs = createWindowPrefs(dir);
    assert.deepEqual(prefs.get(), DEFAULTS, "no file: today's behaviour");
    const saved = prefs.set({ hideFromDockWhenMinimized: true, closeToBackground: false, evil: "x" });
    assert.deepEqual(saved, { closeToBackground: false, hideFromDockWhenMinimized: true });
    assert.deepEqual(createWindowPrefs(dir).get(), saved, "read back after a restart");
    assert.deepEqual(Object.keys(JSON.parse(fs.readFileSync(path.join(dir, FILE_NAME), "utf8"))).sort(), [
      "closeToBackground",
      "hideFromDockWhenMinimized",
    ]);
    fs.writeFileSync(path.join(dir, FILE_NAME), "{not json");
    assert.deepEqual(createWindowPrefs(dir).get(), DEFAULTS, "unreadable file: defaults");
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
  console.log("  ✓ window prefs: defaults keep today's behaviour, booleans only, read back");
}

// ── shellStrings.ts: 15 languages, same keys, same placeholders ──
{
  const src = read("src/i18n/shellStrings.ts");
  const blocks = {};
  const en = src.slice(src.indexOf("export const SHELL_EN = {"), src.indexOf("export type ShellKey"));
  blocks.en = en;
  const re = /\n  ([a-z]{2}): \{\n([\s\S]*?)\n  \},/g;
  let m;
  while ((m = re.exec(src))) blocks[m[1]] = m[2];
  const langs = ["en", "fr", "es", "de", "it", "pt", "nl", "pl", "tr", "ru", "ar", "sv", "ja", "ko", "zh"];
  assert.deepEqual(Object.keys(blocks).sort(), [...langs].sort(), "the 15 languages");
  const entries = (block) => Object.fromEntries([...block.matchAll(/^\s+"([^"]+)": "((?:[^"\\]|\\.)*)",?$/gm)].map((x) => [x[1], x[2]]));
  const base = entries(blocks.en);
  assert.ok(Object.keys(base).length >= 30, "English strings found");
  const holes = (s) => [...s.matchAll(/\{(\w+)\}/g)].map((x) => x[1]).sort().join(",");
  for (const lang of langs) {
    const e = entries(blocks[lang]);
    assert.deepEqual(Object.keys(e).sort(), Object.keys(base).sort(), `${lang}: same keys as English`);
    for (const [k, v] of Object.entries(e)) {
      assert.ok(v.trim(), `${lang} ${k}: empty`);
      assert.equal(holes(v), holes(base[k]), `${lang} ${k}: placeholders`);
    }
  }
  console.log(`  ✓ shell strings: ${Object.keys(base).length} keys in the 15 languages, same placeholders`);
}

// ── No emoji in what this work shows ──
{
  const EMOJI = /[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{1F1E6}-\u{1F1FF}\u{FE0F}]/u;
  const main = read("electron/main.cjs");
  const tray = main.slice(main.indexOf("const TRAY_I18N = {"), main.indexOf("function syncDictationLanguageFromEngine"));
  const files = {
    "src/i18n/shellStrings.ts": read("src/i18n/shellStrings.ts"),
    "src/components/KaonaIdCard.tsx": read("src/components/KaonaIdCard.tsx"),
    "src/adminMode.ts": read("src/adminMode.ts"),
    "electron/main.cjs (tray menu)": tray,
    "electron/window-prefs.cjs": read("electron/window-prefs.cjs"),
  };
  for (const [name, text] of Object.entries(files)) {
    const hit = text.match(EMOJI);
    assert.equal(hit, null, `${name}: emoji ${hit && hit[0]}`);
  }
  console.log("  ✓ no emoji: Kaona ID card, shell strings, tray menu, window prefs");
}

// ── macOS: Template menu bar icon, overlays out of Mission Control ──
{
  for (const f of ["electron/trayTemplate.png", "electron/trayTemplate@2x.png", "public/kaona-flow.png"]) {
    assert.ok(fs.existsSync(path.join(root, f)), `${f} missing`);
  }
  const main = read("electron/main.cjs");
  assert.match(main, /trayTemplate\.png[\s\S]{0,200}setTemplateImage\(true\)/, "menu bar icon is a Template image");
  const created = [...main.matchAll(/(\w+Window) = new BrowserWindow\(\{([\s\S]*?)\n  \}\);/g)];
  const overlays = created.filter(([, name]) => name === "pillWindow" || name === "visionWindow");
  assert.equal(overlays.length, 2, "pill and Vision windows found");
  for (const [, name, opts] of overlays) assert.match(opts, /hiddenInMissionControl: true/, `${name}: hiddenInMissionControl`);
  assert.match(main, /setVisibleOnAllWorkspaces\([^)]*\{[^}]*\}\);\s*\n\s*\/\/[^\n]*\n\s*hideFromMissionControl\(pillWindow\)/, "re-asserted after setVisibleOnAllWorkspaces");
  assert.match(main, /else if \(!IS_MAC \|\| pillIsActiveOverlay\) pillWindow\.showInactive\(\)/, "tray never shows an idle pill on macOS");
  console.log("  ✓ macOS: Template menu bar icon, overlays out of Mission Control, no idle pill from the tray");
}

console.log("check-shell: OK");
