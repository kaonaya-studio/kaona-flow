// Dictionary screen and « Report a bug » dialog: translated in the 15 interface languages,
// and no text written in the components themselves. `npm test` runs it.
import assert from "node:assert/strict";
import fs from "node:fs";

const read = (rel) => fs.readFileSync(new URL(rel, import.meta.url), "utf8");
const translations = read("../src/i18n/translations.ts");
const dashboard = read("../src/components/Dashboard.tsx");
const bugModal = read("../src/components/BugReportModal.tsx");

const LANGS = ["en", "fr", "es", "de", "it", "pt", "nl", "pl", "tr", "ru", "ja", "zh", "ko", "ar", "sv"];

let passed = 0;
let total = 0;
function test(name, fn) {
  total++;
  fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

function stringsOf(lang) {
  const name = `const ${lang.toUpperCase()}_STRINGS`;
  const start = translations.indexOf(name);
  assert.ok(start >= 0, `${name} not found`);
  const end = start + translations.slice(start).search(/\n\}( as const)?;/);
  const out = new Map();
  for (const m of translations.slice(start, end).matchAll(/"([\w.]+)":\s*"((?:[^"\\]|\\.)*)"/g)) {
    assert.ok(!out.has(m[1]), `${lang}: ${m[1]} is defined twice`);
    out.set(m[1], JSON.parse(`"${m[2]}"`));
  }
  return out;
}
const STRINGS = Object.fromEntries(LANGS.map((l) => [l, stringsOf(l)]));

// Keys read by the dictionary screen and by the bug dialog.
const usedKeys = (src, prefixes) =>
  [...new Set([...src.matchAll(/\bt\("([\w.]+)"/g)].map((m) => m[1]))].filter((k) =>
    prefixes.some((p) => k.startsWith(p))
  );
const dictStart = dashboard.indexOf('activeTab === "dictionary" && (');
const dictEnd = dashboard.indexOf("TAB 4: SNIPPETS");
const dictSection = dashboard.slice(dictStart, dictEnd);
const helperStart = dashboard.indexOf("const dictCategoryLabel");
const helper = dashboard.slice(helperStart, dashboard.indexOf("};", helperStart));
const DICT_KEYS = usedKeys(dictSection + helper, ["dict.", "io."]);
const BUG_KEYS = usedKeys(bugModal, ["bug."]);
const KEYS = [...DICT_KEYS, ...BUG_KEYS];

// Same text as English is fine for these (a word shared by both languages).
const SAME_AS_EN_OK = new Set(["bug.cat.bug", "bug.cat.performance", "dict.cat.personal", "dict.cat.all", "dict.wordPlaceholder"]);

test("the screens read their texts from the tables", () => {
  assert.ok(dictStart > 0 && dictEnd > dictStart, "dictionary section not found");
  assert.ok(DICT_KEYS.length >= 20, `only ${DICT_KEYS.length} dictionary keys`);
  assert.ok(BUG_KEYS.length >= 16, `only ${BUG_KEYS.length} bug dialog keys`);
});

test("every dictionary and bug dialog key exists in the 15 languages", () => {
  const missing = [];
  for (const lang of LANGS) {
    for (const key of KEYS) {
      const v = STRINGS[lang].get(key);
      if (!v || !v.trim()) missing.push(`${lang}:${key}`);
    }
  }
  assert.deepEqual(missing, []);
});

test("placeholders ({count}, {query}) are the same as in English", () => {
  const ph = (s) => [...s.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort().join(",");
  for (const lang of LANGS) {
    for (const key of KEYS) {
      assert.equal(ph(STRINGS[lang].get(key)), ph(STRINGS.en.get(key)), `${lang}:${key}`);
    }
  }
});

test("the other languages are really translated (not English copies)", () => {
  for (const lang of LANGS.filter((l) => l !== "en")) {
    const copies = KEYS.filter((k) => !SAME_AS_EN_OK.has(k) && STRINGS[lang].get(k) === STRINGS.en.get(k));
    assert.deepEqual(copies, [], `${lang} copies English for ${copies.join(", ")}`);
  }
});

test("Arabic, Japanese, Chinese, Korean and Russian use their own script", () => {
  const scripts = { ar: /[؀-ۿ]/, ja: /[぀-ヿ一-鿿]/, zh: /[一-鿿]/, ko: /[가-힯]/, ru: /[Ѐ-ӿ]/ };
  for (const [lang, re] of Object.entries(scripts)) {
    for (const key of KEYS) {
      if (key === "dict.wordPlaceholder") continue; // examples are product names
      assert.ok(re.test(STRINGS[lang].get(key)), `${lang}:${key} = ${STRINGS[lang].get(key)}`);
    }
  }
});

// Visible text written in JSX: text nodes and string-literal placeholder / title / aria-label.
function hardcodedTexts(src) {
  const out = [];
  for (const m of src.matchAll(/(?:placeholder|title|aria-label)="([^"]+)"/g)) out.push(m[1]);
  for (const m of src.matchAll(/>([^<>{}]+)</g)) {
    const text = m[1].trim();
    if (!text || /^[\s/→•×]*$/.test(text)) continue;
    if (/^(CSV|JSON|OK)$/.test(text)) continue; // file formats and the OK button
    if (/[=;]|&&|\|\|/.test(text)) continue; // TypeScript between two tags, not JSX text
    if (/\p{L}/u.test(text)) out.push(text);
  }
  return out;
}

test("the dictionary screen has no text written in the component", () => {
  assert.deepEqual(hardcodedTexts(dictSection), []);
  assert.ok(!dictSection.includes("{dictSearch || dictFilter}"), "the empty message shows the filter id");
});

test("the bug dialog has no text written in the component", () => {
  const jsx = bugModal.slice(bugModal.indexOf("return ("));
  assert.deepEqual(hardcodedTexts(jsx), []);
});

console.log(`\n${passed}/${total} passed.`);
