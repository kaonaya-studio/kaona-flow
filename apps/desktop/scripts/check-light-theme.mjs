// Light theme (data-theme="light"): readable text. `npm test` runs it.
// - every colour of the light-text-overrides block of index.css reaches 4.5:1 on light surfaces;
// - every pale text class (white, pastel, Tailwind 100-400, or any colour under 3:1 on the light
//   background) used in Dashboard.tsx and BugReportModal.tsx is listed in that block;
// - the spots fixed directly in the components keep a dark light-theme variant.
import assert from "node:assert/strict";
import fs from "node:fs";

const read = (rel) => fs.readFileSync(new URL(rel, import.meta.url), "utf8");
const css = read("../src/index.css");
const dashboard = read("../src/components/Dashboard.tsx");
const bugModal = read("../src/components/BugReportModal.tsx");

let passed = 0;
let total = 0;
function test(name, fn) {
  total++;
  fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

// ---------- WCAG helpers ----------
const TAILWIND = {
  "zinc-100": "#f4f4f5", "zinc-300": "#d4d4d8", "zinc-400": "#9f9fa9", "zinc-500": "#71717b",
  "emerald-100": "#d0fae5", "emerald-200": "#a4f4cf", "emerald-300": "#5ee9b5", "emerald-400": "#00d492",
  "amber-200": "#fee685", "amber-300": "#ffd230", "amber-400": "#ffb900",
  "red-200": "#ffc9c9", "red-300": "#ffa2a2", "red-400": "#ff6467",
  "sky-200": "#b8e6fe", "purple-200": "#e9d4ff",
};
function hexToRgb(hex) {
  let h = hex.replace("#", "");
  if (h.length === 3) h = [...h].map((c) => c + c).join("");
  return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
}
function luminance([r, g, b]) {
  const lin = (v) => {
    const c = v / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
}
function contrast(a, b) {
  const [l1, l2] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (l1 + 0.05) / (l2 + 0.05);
}
function blend(top, alpha, under) {
  return top.map((v, i) => Math.round(v * alpha + under[i] * (1 - alpha)));
}
// The darkest light surface: the content island (white at 26 %) over the bottom of the pearl-grey window.
const LIGHT_BG = hexToRgb("#e6e8ed");
const WHITE = hexToRgb("#ffffff");

// ---------- the override block ----------
const start = css.indexOf("/* light-text-overrides:start");
const end = css.indexOf("/* light-text-overrides:end */");
const block = start >= 0 && end > start ? css.slice(start, end) : "";
const unescape = (s) => s.replace(/\\/g, "");

const overrides = new Map(); // class -> hex
let restoreSelectors = "";
for (const m of block.replace(/\/\*[\s\S]*?\*\//g, "").matchAll(/([^{}]+)\{\s*color:\s*([^;]+);\s*\}/g)) {
  const selector = m[1].trim();
  const value = m[2].trim();
  if (value === "revert-layer") {
    restoreSelectors += selector + "\n";
    continue;
  }
  const group = selector.match(/\.kaona-shell :is\(([^)]*(?:\([^)]*\)[^)]*)*)\)/);
  assert.ok(group, `rule without :is() list: ${selector}`);
  for (const cls of group[1].split(",")) overrides.set(unescape(cls.trim()).replace(/^\./, ""), value);
}

test("the light-text-overrides block exists and is scoped to data-theme=light", () => {
  assert.ok(block, "markers missing in index.css");
  assert.ok(overrides.size >= 30, `only ${overrides.size} classes covered`);
  for (const sel of block.matchAll(/^html[^{]*\{/gm)) {
    assert.ok(sel[0].startsWith('html[data-theme="light"] .kaona-shell'), sel[0]);
  }
});

test("each replacement colour reaches 4.5:1 on the light background and on white", () => {
  for (const [cls, hex] of overrides) {
    assert.match(hex, /^#[0-9a-f]{6}$/i, `${cls}: ${hex} is not a hex colour`);
    const fg = hexToRgb(hex);
    for (const bg of [LIGHT_BG, WHITE]) {
      const c = contrast(fg, bg);
      assert.ok(c >= 4.5, `${cls} -> ${hex}: ${c.toFixed(2)}:1`);
    }
  }
});

test("solid dark backgrounds keep their light text (revert-layer), including the tab pill label", () => {
  const restored = unescape(restoreSelectors);
  for (const island of [".kf-on-dark", ".bg-[#14151a]", ".bg-[#18191e]", ".bg-[#18211f]", ".bg-[#d9381e]", ".bg-red-500", ".bg-zinc-900"]) {
    assert.ok(restored.includes(island), `${island} is not restored`);
  }
  assert.ok(restored.includes(':hover'), "hover colours are not restored on dark backgrounds");
});

// ---------- coverage of the components ----------
const CLASS_RE = /(?<![\w\-\[:])((?:hover:)?text-(?:white(?:\/\d+)?|\[#[0-9a-fA-F]{3,6}\]|[a-z]+-\d{2,3}(?:\/\d+)?))(?![\w\]\-\/])/g;
function paleColour(cls) {
  const base = cls.replace(/^hover:/, "").replace(/^text-/, "");
  if (/^white/.test(base)) return true;
  const hex = base.match(/^\[(#[0-9a-fA-F]{3,6})\]$/);
  if (hex) return contrast(hexToRgb(hex[1]), LIGHT_BG) < 3;
  const named = base.match(/^([a-z]+)-(\d{2,3})(?:\/\d+)?$/);
  if (!named) return false;
  const shade = Number(named[2]);
  if (shade <= 400) return true;
  const known = TAILWIND[`${named[1]}-${named[2]}`];
  return known ? contrast(hexToRgb(known), LIGHT_BG) < 3 : false;
}

test("each pale text class of Dashboard.tsx and BugReportModal.tsx has a light-theme colour", () => {
  const missing = new Set();
  for (const src of [dashboard, bugModal]) {
    for (const m of src.matchAll(CLASS_RE)) {
      const cls = m[1];
      if (paleColour(cls) && !overrides.has(cls)) missing.add(cls);
    }
  }
  assert.deepEqual([...missing].sort(), [], `pale text without a light-theme colour: ${[...missing].join(", ")}`);
});

// ---------- spots fixed in the components ----------
function lightBranch(src, condition) {
  const re = new RegExp(`${condition}\\s*\\?\\s*isDark\\s*\\?\\s*"[^"]*"\\s*:\\s*"([^"]*)"`);
  const m = src.match(re);
  assert.ok(m, `no isDark branch after ${condition}`);
  return m[1];
}
function textHex(classes) {
  const m = classes.match(/text-\[(#[0-9a-fA-F]{6})\]/);
  assert.ok(m, `no text colour in "${classes}"`);
  return hexToRgb(m[1]);
}

test("bug dialog: the selected category is a pressed glass button, exposed to assistive tech", () => {
  assert.ok(bugModal.includes("aria-pressed={active}"), "selected category is not exposed to assistive tech");
});

test("bug dialog: error and confirmation messages have a dark light-theme colour", () => {
  assert.ok(bugModal.includes('isDark ? "text-red-200" : "text-[#991b1b]"'), "error message");
  assert.ok(bugModal.includes('isDark ? "text-emerald-200" : "text-[#065f46]"'), "confirmation message");
});

test("settings: the selected « automatic detection » button is a pressed glass button", () => {
  assert.ok(/aria-pressed=\{uiLanguageSetting === "auto"\}/.test(dashboard), "auto language button is not pressed when selected");
});

test("settings: the sections are a glass-bubble selector bound to the active section", () => {
  assert.ok(/<Segmented<SettingsSectionId>[\s\S]*?value=\{settingsSection\}/.test(dashboard), "settings tabs are not a Segmented bound to settingsSection");
  const seg = read("../src/components/Segmented.tsx");
  assert.ok(seg.includes('role="radio"') && seg.includes("aria-checked={o.id === value}"), "the selected option is not exposed through aria-checked");
});

test("sidebar: the listening button text is readable on its light red gradient", () => {
  const rule = css.match(/html\[data-theme="light"\] \.side__open-btn\.is-listening\s*\{\s*color:\s*(#[0-9a-f]{6})/i);
  assert.ok(rule, "no light-theme colour for .side__open-btn.is-listening");
  const fg = hexToRgb(rule[1]);
  for (const [rgb, alpha] of [[[239, 68, 68], 0.3], [[244, 63, 94], 0.2]]) {
    const c = contrast(fg, blend(rgb, alpha, LIGHT_BG));
    assert.ok(c >= 4.5, `listening button: ${c.toFixed(2)}:1`);
  }
});

console.log(`\n${passed}/${total} passed.`);
