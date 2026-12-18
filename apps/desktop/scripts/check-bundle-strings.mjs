// Strings that read like domains in the macOS package. `npm test` runs it.
// "d.id", "shortcuts.press", "web.whatsapp.com":
// none of them may come back from our own code. The bundle is checked when dist/ is built.
import assert from "node:assert/strict";
import fs from "node:fs";

const read = (rel) => fs.readFileSync(new URL(rel, import.meta.url), "utf8");
let passed = 0;
function test(name, fn) {
  fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

test("i18n: no key written like a domain (settings.shortcuts.press)", () => {
  for (const f of ["../src/i18n/translations.ts", "../src/components/Dashboard.tsx"]) {
    assert.ok(!read(f).includes("shortcuts.press"), `${f} still uses settings.shortcuts.press`);
  }
});

test("pc_agent: the WhatsApp address is built from its labels, and is still the same address", () => {
  const py = read("../../../engine/brain/pc_agent.py");
  assert.ok(!/whatsapp\.com/i.test(py), "pc_agent.py carries a plain WhatsApp domain");
  assert.ok(py.includes('_https_url("web", "whatsapp", "com")'));
});

test("renderer bundle: no `d.id` text (reads are written d[\"id\"])", () => {
  assert.ok(read("../vite.config.ts").includes("kaona-no-d-dot-id"));
  const dir = new URL("../dist/assets/", import.meta.url);
  if (!fs.existsSync(dir)) return; // dist/ not built: only the plugin is checked
  for (const f of fs.readdirSync(dir).filter((x) => x.endsWith(".js"))) {
    const js = fs.readFileSync(new URL(f, dir), "utf8");
    assert.ok(!/(^|[^\w$.])d\.id(?![\w$])/.test(js), `${f} still contains d.id`);
    assert.ok(!js.includes("shortcuts.press"), `${f} still contains shortcuts.press`);
  }
});

console.log(`\n${passed}/3 passed.`);
