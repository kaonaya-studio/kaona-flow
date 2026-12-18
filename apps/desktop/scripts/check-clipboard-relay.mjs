// Kaona Clipboard in Kaona Flow, lot G2: the relay's token comes from the engine, which holds the
// Kaona ID session (engine/sync/clipboard_relay.py). The relay gets that token and the sync key,
// never the session. (npm test)
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const req = createRequire(import.meta.url);
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
// Addresses of the tests: example.com only, never those of a build.
req("../electron/services.cjs").configure({ api: "https://api.example.com", relay: "https://relay.example.com" });
const kc = req("../electron/kaona-clipboard.cjs");
const hubCjs = req("../electron/clipboard-hub.cjs");

const TOKEN = "kcr1.eyJ2IjoxfQ.c2lnbmF0dXJl"; // gitleaks:allow (fake test token: {"v":1} and the word "signature")
let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

console.log("=== Kaona Clipboard (Kaona Flow) : jeton du relais ===\n");

const answer = (ok, body) => async () => ({ ok, json: async () => body });

await test("engineRelayTokenSource: token, signed out, 100% Local, engine or kaona-api not answering", async () => {
  const src = (requestEngine, strict = false) => hubCjs.engineRelayTokenSource({ requestEngine, isStrictLocal: async () => strict });
  const expiresAt = new Date(Date.now() + 900e3).toISOString();
  assert.deepEqual(await src(answer(true, { token: TOKEN, expiresAt, expiresIn: 900 }))(), { token: TOKEN, expiresAt });
  assert.equal(await src(answer(true, { token: null, reason: "signed_out" }))(), null);
  assert.deepEqual(await src(answer(false, { detail: "Kaona ID injoignable" }))(), { retryLater: true });
  // Engine not listening yet (fetch failed): asked again in a few seconds. Timeout: kaona-api slow, 5 minutes.
  assert.deepEqual(await src(async () => { throw new TypeError("fetch failed"); })(), { retryLater: true, retryInMs: 5000 });
  const timeout = Object.assign(new Error("aborted"), { name: "TimeoutError" });
  assert.deepEqual(await src(async () => { throw timeout; })(), { retryLater: true });
  assert.deepEqual(await src(async () => ({ ok: true, json: async () => { throw new Error("not json"); } }))(), { retryLater: true });
  let asked = 0;
  assert.equal(await src(async () => { asked++; return answer(true, { token: TOKEN })(); }, true)(), null);
  assert.equal(asked, 0, "100% Local: the engine is not even asked");
});

function makeFakeElectron(extra = {}) {
  const handlers = new Map();
  const userData = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-flow-relay-"));
  const deps = {
    app: { getPath: () => userData, isReady: () => true },
    ipcMain: { handle: (ch, fn) => handlers.set(ch, fn) },
    dialog: { showMessageBox: async () => ({ response: 0 }), showOpenDialog: async () => ({ canceled: true, filePaths: [] }) },
    clipboard: { writeText: () => {}, readText: () => "", writeImage: () => {}, readImage: () => ({ isEmpty: () => true }) },
    nativeImage: { createFromBuffer: () => ({ isEmpty: () => true }), createEmpty: () => ({ isEmpty: () => true }) },
    ClipboardItem: undefined,
    safeStorage: undefined,
    getParentWindow: () => undefined,
    getUiLanguage: () => "fr",
    fetchEngineSettings: async () => ({ strict_local_only: false }),
    broadcast: () => {},
    ...extra,
  };
  const invoke = (ch, ...args) => handlers.get(ch)({}, ...args);
  return { deps, invoke, userData };
}

await test("Flow hub: a share carries the engine's relay token, never a Kaona ID session", async () => {
  const realFetch = globalThis.fetch;
  const relayCalls = [];
  globalThis.fetch = async (url, init) => {
    relayCalls.push({ url: String(url), headers: { ...(init?.headers || {}) } });
    return { ok: false, status: 503, json: async () => ({}) };
  };
  const engineCalls = [];
  const fx = makeFakeElectron({
    requestEngineRelayToken: async () => {
      engineCalls.push(Date.now());
      return { ok: true, json: async () => ({ token: TOKEN, expiresAt: new Date(Date.now() + 900e3).toISOString() }) };
    },
  });
  try {
    await hubCjs.createClipboardHub(fx.deps).init();
    await fx.invoke("kaona-flow:clipboard-add-text", "bonjour");
    const share = relayCalls.find((c) => c.url === "https://relay.example.com/api/kaona-clipboard/share");
    assert.ok(share, "the share went to the relay");
    assert.equal(share.headers["X-Kaona-Relay-Token"], TOKEN);
    assert.match(share.headers["X-Kaona-Sync-Key"], /^[0-9a-f]{32}$/);
    assert.equal(share.headers.Authorization, undefined, "no bearer to the relay");
    assert.ok(engineCalls.length >= 1, "the engine was asked");
    assert.ok(relayCalls.every((c) => !c.url.includes("/v1/clipboard/token")), "Electron never calls kaona-api itself");
  } finally {
    globalThis.fetch = realFetch;
    kc.setRelayTokenSource(null);
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

await test("Flow hub: without the engine route (older main.cjs), shares carry the sync key alone", async () => {
  const realFetch = globalThis.fetch;
  const relayCalls = [];
  globalThis.fetch = async (url, init) => {
    relayCalls.push({ url: String(url), headers: { ...(init?.headers || {}) } });
    return { ok: false, status: 503, json: async () => ({}) };
  };
  const fx = makeFakeElectron();
  try {
    await hubCjs.createClipboardHub(fx.deps).init();
    await fx.invoke("kaona-flow:clipboard-add-text", "bonjour");
    const share = relayCalls.find((c) => c.url.endsWith("/api/kaona-clipboard/share"));
    assert.ok(share);
    assert.equal(share.headers["X-Kaona-Relay-Token"], undefined);
  } finally {
    globalThis.fetch = realFetch;
    kc.setRelayTokenSource(null);
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

await test("main.cjs asks the engine (with its local token), never kaona-api, for the relay's token, 10 s at most", () => {
  const src = fs.readFileSync(path.join(root, "electron/main.cjs"), "utf8");
  const block = src.slice(src.indexOf("requestEngineRelayToken:"), src.indexOf("requestEngineRelayToken:") + 400);
  assert.match(block, /127\.0\.0\.1:\$\{ENGINE_PORT\}\/api\/kaona-id\/relay-token/);
  assert.match(block, /method: "POST"/);
  assert.match(block, /headers: engineHeaders\(\)/);
  assert.match(block, /AbortSignal\.timeout\(10000\)/);
  assert.doesNotMatch(src, /\/v1\/clipboard\/token/);
});

await test("getRelayToken: a short wait asked by the source is kept, never a longer one than 5 minutes", async () => {
  const realNow = Date.now;
  let now = realNow();
  Date.now = () => now;
  try {
    let asked = 0;
    kc.setRelayTokenSource(async () => { asked++; return { retryLater: true, retryInMs: 5000 }; });
    assert.equal(await kc.getRelayToken(), null);
    assert.equal(await kc.getRelayToken(), null);
    assert.equal(asked, 1, "not asked again within 5 s");
    now += 6000;
    await kc.getRelayToken();
    assert.equal(asked, 2, "asked again after 5 s");

    asked = 0;
    kc.setRelayTokenSource(async () => { asked++; return { retryLater: true }; });
    await kc.getRelayToken();
    now += 6000;
    await kc.getRelayToken();
    assert.equal(asked, 1, "a plain refusal keeps the 5 minutes");
    now += 5 * 60 * 1000;
    await kc.getRelayToken();
    assert.equal(asked, 2);

    asked = 0;
    kc.setRelayTokenSource(async () => { asked++; return { retryLater: true, retryInMs: 3600e3 }; });
    await kc.getRelayToken();
    now += 5 * 60 * 1000 + 1;
    await kc.getRelayToken();
    assert.equal(asked, 2, "no wait longer than 5 minutes");
  } finally {
    Date.now = realNow;
    kc.setRelayTokenSource(null);
  }
});

await test("setRelayTokenSource empties the kept token, and an answer asked for before it is dropped", async () => {
  let release;
  kc.setRelayTokenSource(async () => new Promise((r) => { release = r; }));
  const before = kc.getRelayToken();
  kc.setRelayTokenSource(async () => null); // signed out meanwhile
  release({ token: TOKEN, expiresAt: new Date(Date.now() + 900e3).toISOString() });
  assert.equal(await before, null, "the old account's token is not given");
  assert.equal(await kc.getRelayToken(), null, "nor kept");

  kc.setRelayTokenSource(async () => ({ token: TOKEN, expiresAt: new Date(Date.now() + 900e3).toISOString() }));
  assert.equal(await kc.getRelayToken(), TOKEN);
  kc.setRelayTokenSource(async () => null);
  assert.equal(await kc.getRelayToken(), null, "the kept token is gone");
  kc.setRelayTokenSource(null);
});

await test("Flow hub: the reset channel drops the kept token; the next share asks the engine again", async () => {
  const realFetch = globalThis.fetch;
  globalThis.fetch = async () => ({ ok: false, status: 503, json: async () => ({}) });
  let engineCalls = 0;
  const fx = makeFakeElectron({
    requestEngineRelayToken: async () => {
      engineCalls++;
      return { ok: true, json: async () => ({ token: TOKEN, expiresAt: new Date(Date.now() + 900e3).toISOString() }) };
    },
  });
  try {
    await hubCjs.createClipboardHub(fx.deps).init();
    assert.equal(await kc.getRelayToken(), TOKEN);
    assert.equal(await kc.getRelayToken(), TOKEN);
    assert.equal(engineCalls, 1, "kept between two shares");
    assert.deepEqual(await fx.invoke("kaona-flow:clipboard-relay-token-reset"), { ok: true });
    assert.equal(await kc.getRelayToken(), TOKEN);
    assert.equal(engineCalls, 2, "asked again after the reset");
  } finally {
    globalThis.fetch = realFetch;
    kc.setRelayTokenSource(null);
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

await test("preload and dashboard: the reset is sent when the Kaona ID account changes, with no argument", () => {
  const preload = fs.readFileSync(path.join(root, "electron/preload.cjs"), "utf8");
  assert.match(preload, /resetRelayToken: \(\) => ipcRenderer\.invoke\("kaona-flow:clipboard-relay-token-reset"\)/);
  const admin = fs.readFileSync(path.join(root, "src/adminMode.ts"), "utf8");
  assert.match(admin, /noteKaonaIdAccount\(status\)/);
  assert.match(admin, /resetRelayToken\?\.\(\)/);
});

console.log(`\n${passed}/8 passed.`);
process.exit(0);
