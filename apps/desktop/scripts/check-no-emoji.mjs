// No emoji in the desktop UI: icons are SVG (lucide-react), language badges are ISO text.
// Scans src/**/*.ts(x) and electron/**/*.cjs and fails (exit 1) listing file:line for each hit.
// `npm test` runs it first.
// Typographic symbols stay allowed: arrows, key symbols (⌘ ⌥ ⇧ ⌃), check/cross marks (✓ ✕ ×), bullets.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const targets = [
  { dir: "src", exts: [".ts", ".tsx"] },
  { dir: "electron", exts: [".cjs"] },
];

// Symbols of the U+2xxx blocks that are emoji (default emoji presentation, or used as emoji in this code base).
// Kept out on purpose: ✓ U+2713, ✔ U+2714, ✕ U+2715, ✖ U+2716, ✗ U+2717, ✘ U+2718, ★ U+2605, ☆ U+2606, and the
// U+2xxx arrows and key symbols, which are typographic.
const SYMBOL_EMOJI = [
  "⌚⌛⌨⏏⏩-⏳⏸-⏺", // ⌚ ⌛ ⌨ ⏏ ⏩-⏳ ⏸-⏺
  "☀-☄☎☑☔☕☘☝☠☢☣☦☪☮☯☸-☺",
  "♀♂♈-♓♟♠♣♥♦♨♻♾♿⚒-⚗⚙⚛⚜",
  "⚠⚡⚧⚪⚫⚰⚱⚽⚾⛄⛅⛈⛎⛏⛑⛓⛔",
  "⛩⛪⛰-⛵⛷-⛺⛽",
  "✂✅✈-✍✏✒✝✡✨✳✴❄❇❌❎",
  "❓-❕❗❣❤➕-➗➡➰➿",
  "⬅-⬇⬛⬜⭐⭕",
].join("");

const EMOJI = new RegExp(
  [
    "[\\u{1F000}-\\u{1FAFF}]", // pictographs, emoticons, transport, symbols & pictographs ext.
    "[\\u{1F1E6}-\\u{1F1FF}]", // regional indicators (flags)
    "\\uFE0F", // emoji presentation selector
    "\\u200D", // zero width joiner (emoji sequences)
    `[${SYMBOL_EMOJI}]`,
  ].join("|"),
  "u",
);

function* walk(dir, exts) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === "node_modules" || entry.name.startsWith(".")) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) yield* walk(full, exts);
    else if (exts.some((e) => entry.name.endsWith(e))) yield full;
  }
}

const hits = [];
for (const { dir, exts } of targets) {
  const abs = path.join(root, dir);
  if (!fs.existsSync(abs)) continue;
  for (const file of walk(abs, exts)) {
    const lines = fs.readFileSync(file, "utf8").split(/\r?\n/);
    lines.forEach((line, i) => {
      const m = line.match(EMOJI);
      if (m) {
        const cp = m[0].codePointAt(0).toString(16).toUpperCase().padStart(4, "0");
        hits.push(`${path.relative(root, file).replace(/\\/g, "/")}:${i + 1}  U+${cp}  ${line.trim().slice(0, 120)}`);
      }
    });
  }
}

if (hits.length) {
  console.error(`check-no-emoji: ${hits.length} line(s) with an emoji (use a lucide-react icon or plain text):`);
  for (const h of hits) console.error(`  ${h}`);
  process.exit(1);
}
console.log("  ✓ no emoji in src/ and electron/");
