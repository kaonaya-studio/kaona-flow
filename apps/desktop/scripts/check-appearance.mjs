// Appearance settings: accent colours, the animated background setting and its one-time reset.
// `npm test` runs it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
let passed = 0;
function test(name, fn) {
  fn();
  passed++;
  console.log(`  ok  ${name}`);
}

const accent = read("src/accentColor.ts");
const tr = read("src/i18n/translations.ts");
const dash = read("src/components/Dashboard.tsx");

test("accent choices: the first keeps the colour of the app, the others are #rrggbb", () => {
  const rows = [...accent.matchAll(/\{ id: "([a-z]+)", hex: "([^"]*)"/g)];
  assert.ok(rows.length >= 7 && rows.length <= 10);
  assert.equal(rows[0][2], "");
  for (const r of rows.slice(1)) assert.match(r[2], /^#[0-9a-f]{6}$/i);
});

test("the accent drives the tint, whatever the theme", () => {
  assert.ok(/setProperty\("--kg-tint"/.test(accent));
  assert.ok(/initAccentColor\(\)/.test(read("src/main.tsx")));
});

test("the animated background setting exists in the 15 languages, never named after a cover", () => {
  const blocks = tr.match(/"settings\.animBg\.title": "[^"]+"/g) || [];
  assert.equal(blocks.length, 15);
  assert.ok(!/Living Cover|Affiche vivante/i.test(blocks.join("\n")));
  assert.ok(!/settings\.livingCover\.title"\)/.test(dash));
});

test("the animated background is off by default and an old value is reset once", () => {
  assert.ok(/kaona_animated_bg_v2/.test(dash));
  assert.ok(/getItem\("kaona_living_cover"\) === "1"/.test(dash));
  assert.ok(/removeItem\("kaona_living_cover"\)/.test(dash));
});

test("the accent colour labels exist in the 15 languages", () => {
  for (const k of ["acc.default", "acc.blue", "acc.cyan", "acc.green", "acc.violet", "acc.pink", "acc.red", "acc.orange", "acc.amber", "settings.accent.title", "settings.shortcuts.notSet"]) {
    const n = (tr.match(new RegExp(`"${k.replace(/\./g, "\\.")}": "`, "g")) || []).length;
    assert.equal(n, 15, k);
  }
});

console.log(`${passed} checks passed`);
