// Shortcuts in Settings and on the pill (src/shortcutKeys.ts): what the recorder saves and how
// a shortcut is labelled, on Windows, macOS and Linux. `npm test` runs it.
// The engine side of the same cases: engine/tests/test_mac_hotkey_edge_cases.py.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { transformSync } from "esbuild";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const { code } = transformSync(read("src/shortcutKeys.ts"), { loader: "ts", format: "esm" });
const { recordShortcutParts, shortcutLabelFor } = await import(
  `data:text/javascript;base64,${Buffer.from(code).toString("base64")}`
);

let passed = 0;
function test(name, fn) {
  fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

const key = (code, extra = {}) => ({
  code,
  key: extra.key ?? "",
  ctrlKey: false,
  shiftKey: false,
  altKey: false,
  metaKey: false,
  ...extra,
});
const rec = (os, ev, azerty = false) => recordShortcutParts(ev, { os, azerty });

console.log("=== Shortcuts (recorder, labels) ===\n");

test("Mac: right Control is RCtrl (RightCtrl is read as Right Option there)", () => {
  assert.deepEqual(rec("mac", key("ControlRight", { ctrlKey: true })), ["RCtrl"]);
  assert.deepEqual(rec("win", key("ControlRight", { ctrlKey: true })), ["RightCtrl"]);
  assert.deepEqual(rec("linux", key("ControlRight", { ctrlKey: true })), ["RightCtrl"]);
});

test("Mac: right Command alone is RWin, left Command and Windows stay Win", () => {
  assert.deepEqual(rec("mac", key("MetaRight", { metaKey: true })), ["RWin"]);
  assert.deepEqual(rec("mac", key("MetaLeft", { metaKey: true })), ["Win"]);
  assert.deepEqual(rec("win", key("MetaRight", { metaKey: true })), ["Win"]);
  assert.deepEqual(rec("linux", key("MetaRight", { metaKey: true })), ["Win"]);
  // With another modifier held, the combination keeps the generic name.
  assert.deepEqual(rec("mac", key("MetaRight", { metaKey: true, ctrlKey: true })), ["Ctrl", "Win"]);
});

test("a key the recorder cannot name never leaves its modifiers alone", () => {
  for (const os of ["win", "mac", "linux"]) {
    for (const code of ["Enter", "ArrowUp", "ArrowLeft", "Backspace", "Delete", "Home"]) {
      assert.equal(rec(os, key(code, { ctrlKey: true, key: code })), null, `${os} Ctrl+${code}`);
      assert.equal(rec(os, key(code, { key: code })), null, `${os} ${code}`);
    }
  }
});

test("modifiers alone and named keys are still recorded", () => {
  assert.deepEqual(rec("mac", key("ControlLeft", { ctrlKey: true })), ["Ctrl"]);
  assert.deepEqual(rec("mac", key("AltRight", { altKey: true })), ["RightAlt"]);
  assert.deepEqual(rec("win", key("KeyB", { altKey: true, key: "b" })), ["Alt", "B"]);
  assert.deepEqual(rec("win", key("F5", { key: "F5" })), ["F5"]);
  assert.deepEqual(rec("mac", key("Space", { ctrlKey: true, metaKey: true, key: " " })), ["Ctrl", "Win", "Space"]);
  // AZERTY: the A key sits where QWERTY has Q.
  assert.deepEqual(rec("win", key("KeyQ", { altKey: true, key: "a" }), true), ["Alt", "A"]);
});

test("Mac labels: right Control and right Command named, RightCtrl stays Right Option", () => {
  assert.equal(shortcutLabelFor("RCtrl", "mac"), "⌃ droite");
  assert.equal(shortcutLabelFor("RWin", "mac"), "⌘ droite");
  assert.equal(shortcutLabelFor("RightCtrl", "mac"), "⌥ droite");
  assert.equal(shortcutLabelFor("Ctrl+Win", "mac"), "⌃ ⌘");
  assert.equal(shortcutLabelFor("Alt+Shift+A", "mac"), "⌥ ⇧ A");
  assert.equal(shortcutLabelFor("Ctrl+Win", "linux"), "Ctrl+Super");
  assert.equal(shortcutLabelFor("RightCtrl", "win"), "RightCtrl");
  assert.equal(shortcutLabelFor("", "mac"), "");
});

test("no control character in the label tables (a \\b once became a backspace byte)", () => {
  for (const f of ["src/shortcutKeys.ts", "src/platform.ts"]) {
    assert.ok(!/[\x00-\x08\x0b\x0c\x0e-\x1f]/.test(read(f)), f);
  }
});

test("the dashboard records through recordShortcutParts and the pill follows settings_updated", () => {
  const dash = read("src/components/Dashboard.tsx");
  assert.match(dash, /recordShortcutParts\(e, \{ os: CURRENT_OS, azerty: isAzerty \}\)/);
  assert.ok(!/parts\.push\("RightCtrl"\)/.test(dash), "recorder logic duplicated in Dashboard.tsx");
  const pill = read("src/components/FloatingPill.tsx");
  const onUpdate = pill.slice(pill.indexOf('data.type === "settings_updated"'));
  assert.match(onUpdate.slice(0, 600), /setShortcutLabel\(keyLabel\(data\.settings\.shortcut_ptt \|\| "RightCtrl"\)\)/);
});

console.log(`\n${passed}/${passed} passed.`);
