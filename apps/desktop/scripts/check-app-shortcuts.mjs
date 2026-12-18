// Shortcuts added to an action of the app (src/appShortcuts.ts) and their registration with the
// system (electron/app-shortcuts.cjs): combination rules, conflicts, stored list. `npm test` runs it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { transformSync } from "esbuild";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const require = createRequire(import.meta.url);
const { code } = transformSync(fs.readFileSync(path.join(root, "src/appShortcuts.ts"), "utf8"), { loader: "ts", format: "esm" });
const m = await import(`data:text/javascript;base64,${Buffer.from(code).toString("base64")}`);
const { toAccelerator, createAppShortcuts, isWisprFlowRunning } = require(path.join(root, "electron/app-shortcuts.cjs"));

let passed = 0;
function test(name, fn) {
  fn();
  passed++;
  console.log(`  ok  ${name}`);
}

test("a combination is written the same way whatever the order", () => {
  assert.equal(m.canonicalCombo("K+Shift+Ctrl"), "Ctrl+Shift+K");
  assert.equal(m.mainKey("Ctrl+Shift+K"), "K");
  assert.equal(m.mainKey("Ctrl+Shift"), null);
});

test("Ctrl+Alt+letter is refused on Windows and Linux (AltGr)", () => {
  assert.equal(m.comboProblem("Ctrl+Alt+K", "win", { global: false }), "altGraph");
  assert.equal(m.comboProblem("Ctrl+Alt+5", "linux", { global: true }), "altGraph");
  assert.equal(m.comboProblem("Ctrl+Alt+F5", "win", { global: false }), null);
});

test("Option+letter is refused on the Mac, Option with Command is fine", () => {
  assert.equal(m.comboProblem("Alt+K", "mac", { global: false }), "optionLetter");
  assert.equal(m.comboProblem("Alt+Shift+K", "mac", { global: false }), "optionLetter");
  assert.equal(m.comboProblem("Win+Alt+K", "mac", { global: false }), null);
  assert.equal(m.comboProblem("Win+Shift+K", "mac", { global: true }), null);
});

test("a bare key needs a modifier, except a function key inside the app", () => {
  assert.equal(m.comboProblem("K", "win", { global: false }), "needModifier");
  assert.equal(m.comboProblem("F6", "win", { global: false }), null);
  assert.equal(m.comboProblem("F6", "win", { global: true }), "needModifier");
  assert.equal(m.comboProblem("Ctrl+Shift", "win", { global: false }), "noKey");
  assert.equal(m.comboProblem("", "win", { global: false }), "empty");
});

test("editing shortcuts and the Windows key are reserved", () => {
  assert.equal(m.comboProblem("Ctrl+C", "win", { global: false }), "reserved");
  assert.equal(m.comboProblem("Win+K", "win", { global: false }), "superKey");
  assert.equal(m.comboProblem("Ctrl+Shift+K", "win", { global: true }), null);
});

test("a combination the other Kaona apps use by default is reported", () => {
  assert.equal(m.otherAppUsing("Win+Shift+2", "mac"), "Kaona Capture");
  assert.equal(m.otherAppUsing("Alt+Space", "mac"), "Kaona Wheel");
  assert.equal(m.otherAppUsing("Shift+Alt+Win", "win"), null);
  assert.equal(m.otherAppUsing("Ctrl+Shift+K", "win"), null);
});

test("an action already holding the combination is found, not the one being edited", () => {
  const owners = [
    { id: "a", label: "A", combo: "Ctrl+Shift+K" },
    { id: "b", label: "B", combo: "Ctrl+J" },
  ];
  assert.equal(m.ownerOf("Shift+Ctrl+K", owners)?.id, "a");
  assert.equal(m.ownerOf("Shift+Ctrl+K", owners, "a"), null);
  assert.equal(m.ownerOf("Ctrl+L", owners), null);
});

test("the stored list survives bad data", () => {
  assert.deepEqual(m.parseStored(null), []);
  assert.deepEqual(m.parseStored("not json"), []);
  assert.deepEqual(m.parseStored('{"a":1}'), []);
  const list = m.parseStored(JSON.stringify([{ id: "nav:notes", label: "Notes", combo: "K+Ctrl", global: true }, { id: 3 }, { id: "x", combo: "" }]));
  assert.deepEqual(list, [{ id: "nav:notes", label: "Notes", combo: "Ctrl+K", global: true }]);
});

test("toAccelerator converts the recorder spelling and refuses what Electron cannot register", () => {
  assert.equal(toAccelerator("Ctrl+Shift+K"), "Control+Shift+K");
  assert.equal(toAccelerator("Alt+F5"), "Alt+F5");
  assert.equal(toAccelerator("Ctrl+Space"), "Control+Space");
  assert.equal(toAccelerator("Ctrl+:"), null);
  assert.equal(toAccelerator("K"), null);
  assert.equal(toAccelerator("Ctrl+K+L"), null);
  assert.equal(toAccelerator(""), null);
});

test("global shortcuts: registered, reported when the system refuses, cleared", () => {
  const taken = new Set(["Control+Shift+J"]);
  const live = new Map();
  const fired = [];
  const gs = {
    register: (accel, cb) => {
      if (taken.has(accel) || live.has(accel)) return false;
      live.set(accel, cb);
      return true;
    },
    unregister: (accel) => live.delete(accel),
  };
  const mgr = createAppShortcuts({ globalShortcut: gs, onFire: (id) => fired.push(id) });
  const res = mgr.sync([
    { id: "a", combo: "Ctrl+Shift+K" },
    { id: "b", combo: "Ctrl+Shift+J" },
    { id: "c", combo: "Ctrl+Shift+K" },
    { id: "d", combo: "nonsense" },
  ]);
  assert.deepEqual(res, [
    { id: "a", ok: true },
    { id: "b", ok: false, reason: "taken" },
    { id: "c", ok: false, reason: "duplicate" },
    { id: "d", ok: false, reason: "unsupported" },
  ]);
  live.get("Control+Shift+K")();
  assert.deepEqual(fired, ["a"]);
  // A second sync replaces the first one.
  mgr.sync([{ id: "e", combo: "Alt+F6" }]);
  assert.deepEqual([...live.keys()], ["Alt+F6"]);
  mgr.clear();
  assert.equal(live.size, 0);
});

await (async () => {
  const fake = (out, err = null) => (cmd, args, opts, cb) => cb(err, out);
  assert.equal(await isWisprFlowRunning("win32", fake('"Wispr Flow.exe","1234","Console"\n')), true);
  assert.equal(await isWisprFlowRunning("win32", fake("INFO: No tasks are running which match the specified criteria.\n")), false);
  assert.equal(await isWisprFlowRunning("darwin", fake("4321\n")), true);
  assert.equal(await isWisprFlowRunning("darwin", fake("", new Error("1"))), false);
  assert.equal(await isWisprFlowRunning("linux", fake("x")), false);
  passed++;
  console.log("  ok  Wispr Flow detection reads the process list and never throws");
})();

console.log(`app-shortcuts: ${passed} checks passed`);
