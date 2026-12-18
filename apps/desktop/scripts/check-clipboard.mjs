// Tests for Kaona Clipboard in Kaona Flow (npm test).
// Sections 1-5 are ported from Kaona Capture's scripts/check.mts (same module, same hardening);
// the others cover what Kaona Flow adds around it (electron/clipboard-hub.cjs): the phone drop
// page, and items between computers over kaona-lan/1 (electron/flow-lan.cjs).
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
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
const { createSecretStore } = req("../electron/secret-store.cjs");
const { createClipboardCompat } = req("../electron/clipboard-compat.cjs");
const { generateQrSvg } = req("../electron/qr-svg.cjs");

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

console.log("=== Kaona Clipboard (Kaona Flow) ===\n");

// 1. LAN links need a long, unexpired slug (Capture test 19.7).
await test("LAN links: long slug required, expired items refused", () => {
  const nowIso = new Date().toISOString();
  const longSlug = "a1".repeat(16);
  const items = [
    { id: "kc_old_abcd1234", createdAt: nowIso, expiresIn: "7d" },
    { id: `kc_new_${longSlug}`, createdAt: nowIso, expiresIn: "7d" },
    { id: `kc_exp_${"b".repeat(32)}`, createdAt: new Date(Date.now() - 2 * 86400e3).toISOString(), expiresIn: "24h" },
  ];
  assert.equal(kc.findLanServableItem(items, "abcd1234"), null, "short slug refused");
  assert.equal(kc.findLanServableItem(items, longSlug)?.id, `kc_new_${longSlug}`);
  assert.equal(kc.findLanServableItem(items, "b".repeat(32)), null, "expired item refused");
  assert.equal(kc.isItemExpired({ createdAt: "2000-01-01T00:00:00Z", expiresIn: "forever" }), false);
  assert.equal(kc.isItemExpired({ expiresIn: "7d" }), true, "invalid date = expired");
  assert.equal(kc.PUBLIC_SHARE_DOMAIN, "https://relay.example.com");
});

// 2. Computers reach each other through kaona-lan only: no UDP presence, no unauthenticated push.
await test("No UDP presence and no unauthenticated push between computers", () => {
  for (const f of ["electron/kaona-clipboard.cjs", "electron/clipboard-hub.cjs", "electron/flow-lan.cjs"]) {
    const src = fs.readFileSync(path.join(root, f), "utf8");
    assert.doesNotMatch(src, /require\(["']dgram["']\)/, `${f} opens no UDP socket`);
    assert.doesNotMatch(src, /\/api\/lan\/(receive|prove)/, `${f} serves no push route`);
    assert.doesNotMatch(src, /kaona-localsend/, f);
  }
  for (const gone of ["sendItemToLanPeer", "verifyLanPeer", "buildUdpPresencePacket", "parseUdpPresencePacket", "computeLanProof"]) {
    assert.equal(kc[gone], undefined, `${gone} removed`);
  }
});

// 3. Network payloads cannot name local files or internal fields.
await test("Network payloads: local paths, ids and share URLs dropped", () => {
  const clean = kc.sanitizeNetworkPayload({
    kind: "file",
    filePath: "C:/Windows/win.ini",
    id: "../../x",
    slug: "evil",
    shareUrl: "https://evil.example",
    fileName: "a".repeat(500),
    text: "hello",
    expiresIn: "forever",
  });
  assert.equal(clean.filePath, undefined);
  assert.equal(clean.id, undefined);
  assert.equal(clean.slug, undefined);
  assert.equal(clean.shareUrl, undefined);
  assert.equal(clean.fileName.length, 160);
  assert.equal(clean.text, "hello");
});

// 4. Sync key sealed by the OS keystore (Capture test 21.8).
await test("Secret store: sealed when a keystore exists, never overwritten when locked", async () => {
  const fake = {
    isAsyncEncryptionAvailable: async () => true,
    getSelectedStorageBackend: () => "gnome_libsecret",
    encryptStringAsync: async (s) => Buffer.from(`X${s}`, "utf8"),
    decryptStringAsync: async (b) => {
      const s = b.toString("utf8");
      if (!s.startsWith("X")) throw new Error("bad");
      return { result: s.slice(1), shouldReEncrypt: false };
    },
  };
  let ready = false;
  const store = createSecretStore({ safeStorage: fake, isReady: () => ready, platform: "linux" });
  assert.equal(await store.seal("k-123"), "k-123", "no sealing before app ready");
  ready = true;
  const sealed = await store.seal("k-123");
  assert.ok(store.isSealed(sealed) && !sealed.includes("k-123"));
  assert.equal((await store.open(sealed)).value, "k-123");
  const locked = await store.open("enc:v1:AAAA");
  assert.ok(locked.value === "" && locked.locked);
  // Electron 34 has no async safeStorage API: values stay as they are (file mode 600).
  const old = createSecretStore({ safeStorage: { encryptString: () => Buffer.from("") }, isReady: () => true });
  assert.equal(await old.seal("k-123"), "k-123");
});

// 5. Clipboard wrapper works on Electron 45's asynchronous API (Capture test 24).
await test("Clipboard wrapper: Electron 45 asynchronous API", async () => {
  let stored = [];
  class FakeItem {
    constructor(entries) {
      this.entries = entries;
      this.types = Object.keys(entries);
    }
    async getType(t) {
      return this.entries[t];
    }
  }
  const modern = {
    write: async (items) => {
      stored = items;
    },
    read: async () => stored,
    writeText: async (t) => {
      stored = [new FakeItem({ "text/plain": t })];
    },
    readText: async () => stored[0]?.entries["text/plain"] || "",
  };
  const fakeImage = (buf) => ({ isEmpty: () => !buf, toPNG: () => buf, getSize: () => ({ width: 1, height: 1 }) });
  const cb = createClipboardCompat({
    clipboard: modern,
    nativeImage: { createFromBuffer: (b) => fakeImage(b.length ? b : null), createEmpty: () => fakeImage(null) },
    ClipboardItem: FakeItem,
  });
  assert.equal(cb.legacy, false);
  assert.equal(await cb.writeText("bonjour"), true);
  assert.equal(await cb.readText(), "bonjour");
  assert.ok(generateQrSvg("https://relay.example.com/clip").startsWith("<svg"));
});

// 6. Kaona Flow glue: confirm dialog (15 languages), renderer views.
await test("Flow glue: 60 s confirm dialog in 15 languages, safe renderer views", () => {
  const langs = ["en", "fr", "es", "de", "it", "pt", "nl", "pl", "tr", "ru", "ar", "sv", "ja", "ko", "zh"];
  assert.deepEqual(Object.keys(hubCjs.CONFIRM_I18N).sort(), [...langs].sort());
  for (const l of langs) {
    const o = hubCjs.buildConfirmDialogOptions({ deviceName: "Phone", remoteAddress: "192.0.2.9", kind: "text", approxBytes: 2048 }, l);
    assert.equal(o.buttons.length, 2);
    assert.equal(o.defaultId, 0, "default answer is Decline");
    assert.equal(o.cancelId, 0, "closing the dialog declines");
    assert.ok(o.detail.includes("192.0.2.9"));
  }
  assert.equal(hubCjs.buildConfirmDialogOptions({}, "xx").buttons[1], "Accept", "unknown language falls back to English");
  const view = hubCjs.toRendererItem({
    id: "kc_x_" + "a".repeat(32),
    kind: "file",
    filePath: "C:/Users/user/secret/path.txt",
    localBridgeUrl: "http://127.0.0.1:18769/x",
    thumbnailDataUrl: "javascript:alert(1)",
    createdAt: new Date().toISOString(),
    expiresIn: "7d",
  });
  assert.equal(view.filePath, undefined, "no local path sent to the renderer");
  assert.equal(view.localBridgeUrl, undefined);
  assert.equal(view.thumbnailDataUrl, undefined, "only data:image thumbnails");
});

// Fake Electron for the hub tests.
function makeFakeElectron({ strictLocal = false, engineDown = false, confirmAnswer = 0, pickedFiles = [], fast = false, lanPeerAt = () => [] } = {}) {
  const handlers = new Map();
  const userData = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-flow-clip-"));
  const dialogCalls = [];
  const writes = [];
  const engine = { strictLocal, engineDown };
  const deps = {
    ...(fast ? { refreshMs: 100, strictLocalTtlMs: 0 } : {}),
    app: { getPath: () => userData, isReady: () => true },
    ipcMain: { handle: (ch, fn) => handlers.set(ch, fn) },
    dialog: {
      showMessageBox: async (...args) => {
        dialogCalls.push(args[args.length - 1]);
        return { response: confirmAnswer };
      },
      showOpenDialog: async () => (pickedFiles.length ? { canceled: false, filePaths: pickedFiles } : { canceled: true, filePaths: [] }),
    },
    clipboard: { writeText: (t) => writes.push(t), readText: () => "", writeImage: () => {}, readImage: () => ({ isEmpty: () => true }) },
    nativeImage: { createFromBuffer: () => ({ isEmpty: () => true }), createEmpty: () => ({ isEmpty: () => true }) },
    ClipboardItem: undefined,
    safeStorage: undefined,
    getParentWindow: () => undefined,
    getUiLanguage: () => "fr",
    fetchEngineSettings: async () => {
      if (engine.engineDown) throw new Error("down");
      return { strict_local_only: engine.strictLocal };
    },
    broadcast: () => {},
    // kaona-lan on the loopback, no mDNS: the other computer's address comes from the test
    lanOptions: { listAddresses: () => [{ ip: "127.0.0.1" }], advertise: false, browse: async () => lanPeerAt() },
  };
  const invoke = (ch, ...args) => handlers.get(ch)({}, ...args);
  return { deps, handlers, invoke, userData, dialogCalls, writes, engine };
}

// 7. Defaults, fail-closed strict mode, renderer cannot name a peer address.
await test("Flow hub: off by default, fail-closed 100% Local, peers by id only", async () => {
  const realFetch = globalThis.fetch;
  const relayCalls = [];
  globalThis.fetch = async (url) => {
    relayCalls.push(String(url));
    return { ok: false, json: async () => ({}) };
  };
  try {
    // Engine not answering yet: nothing may go to the relay.
    const down = makeFakeElectron({ engineDown: true });
    const hubDown = hubCjs.createClipboardHub(down.deps);
    await hubDown.init();
    const st = await down.invoke("kaona-flow:clipboard-state");
    assert.equal(st.lanHubEnabled, false, "LAN hub off by default");
    assert.equal(st.hubRunning, false);
    assert.equal(st.devices.listening, false, "kaona-lan not listening by default");
    assert.deepEqual(st.devices.peers, []);
    assert.equal(st.strictLocal, true, "unknown engine state = 100% Local");
    await down.invoke("kaona-flow:clipboard-add-text", "hello");
    assert.equal(relayCalls.length, 0, "no relay upload while the engine state is unknown");

    // Engine says 100% Local: still no relay, sync refused.
    const strict = makeFakeElectron({ strictLocal: true });
    const hubStrict = hubCjs.createClipboardHub(strict.deps);
    await hubStrict.init();
    await strict.invoke("kaona-flow:clipboard-add-text", "hello");
    assert.equal((await strict.invoke("kaona-flow:clipboard-sync-cloud")).strictLocal, true);
    assert.equal(relayCalls.length, 0, "no relay call in 100% Local");

    // Normal mode: the item goes to the relay with the sync key, never with a bearer.
    const normal = makeFakeElectron({ strictLocal: false });
    const hubNormal = hubCjs.createClipboardHub(normal.deps);
    let seenHeaders = null;
    globalThis.fetch = async (url, init) => {
      relayCalls.push(String(url));
      seenHeaders = init?.headers || null;
      return { ok: false, json: async () => ({}) };
    };
    await hubNormal.init();
    await normal.invoke("kaona-flow:clipboard-add-text", "hello");
    assert.ok(relayCalls.some((u) => u === "https://relay.example.com/api/kaona-clipboard/share"));
    assert.ok(seenHeaders && /^[0-9a-f]{32}$/.test(seenHeaders["X-Kaona-Sync-Key"]), "128-bit sync key");
    assert.equal(seenHeaders.Authorization, undefined, "no Kaona ID bearer sent to the relay");
    const settingsFile = JSON.parse(fs.readFileSync(path.join(normal.userData, "kaona-clipboard.json"), "utf8"));
    assert.equal(settingsFile.lanHubEnabled, false);

    // Sharing off: sending to a computer is refused, an address from the renderer is ignored.
    const items = (await normal.invoke("kaona-flow:clipboard-state")).items;
    assert.equal(items.length, 1);
    assert.equal(items[0].filePath, undefined);
    const sent = await normal.invoke("kaona-flow:clipboard-send-peer", { itemId: items[0].id, peerId: "node_x", ip: "192.0.2.1", port: 80 });
    assert.equal(sent.ok, false);
    assert.equal(await normal.invoke("kaona-flow:clipboard-delete", "../../etc").then((r) => r.ok), false, "bad id refused");
    for (const fx of [down, strict, normal]) fs.rmSync(fx.userData, { recursive: true, force: true });
  } finally {
    globalThis.fetch = realFetch;
  }
});

// 8. Real HTTP hub: the phone drop page works, nothing else may push an item.
await test("LAN hub: the QR drop page adds items, the old push routes are gone", async () => {
  const realFetch = globalThis.fetch;
  const fx = makeFakeElectron({ strictLocal: true, confirmAnswer: 0 });
  const hub = hubCjs.createClipboardHub(fx.deps);
  await hub.init();
  try {
    const on = await fx.invoke("kaona-flow:clipboard-set-hub", true);
    assert.equal(on.hubRunning, true);
    // The hub binds asynchronously, on the first free port of 18770-18779 (Kaona Capture may hold
    // 18770). Only our own hub knows our secret drop token: wait until it answers that URL, so
    // the test never posts to another app's hub.
    let st = on;
    let port = 0;
    for (let i = 0; i < 60 && !port; i++) {
      await new Promise((r) => setTimeout(r, 50));
      st = await fx.invoke("kaona-flow:clipboard-state");
      const token = String(st.hub?.dropUrl || "").split("/drop/")[1];
      const candidate = st.hub?.lanPort;
      if (!token || !candidate) continue;
      const probe = await realFetch(`http://127.0.0.1:${candidate}/drop/${token}`).catch(() => null);
      // Another hub answers unknown paths with JSON; only ours serves the HTML drop page here.
      if (probe && probe.status === 200 && /text\/html/.test(probe.headers.get("content-type") || "")) port = candidate;
    }
    assert.ok(port, "our LAN hub is listening");
    assert.equal(st.devices.listening, true, "kaona-lan listens while sharing is on");
    const about = await (await realFetch(`http://127.0.0.1:${port}/`)).json();
    assert.equal(about.app, "kaona-clipboard-lan");
    assert.equal(about.deviceName, undefined, "no machine name");
    assert.equal(JSON.stringify(about).includes(os.hostname()), false);
    assert.equal(st.hub.iphoneHubUrl, "", "no relay pairing link in 100% Local");
    assert.ok(/\/drop\/[0-9a-f]{32}$/.test(st.hub.dropUrl), "128-bit drop token");
    const post = (where, body, extra = {}) =>
      realFetch(`http://127.0.0.1:${port}${where}`, {
        method: "POST",
        headers: { "Content-Type": "application/json", ...extra },
        body: JSON.stringify(body),
      });
    // The old push and proof routes store nothing and ask nothing.
    await post("/api/lan/receive", { kind: "text", text: "from a peer", deviceName: "Peer" });
    assert.equal((await realFetch(`http://127.0.0.1:${port}/api/lan/prove?c=${"0".repeat(32)}`)).headers.get("content-type").includes("json"), true);
    assert.equal(fx.dialogCalls.length, 0, "nobody asked");
    assert.equal((await fx.invoke("kaona-flow:clipboard-state")).items.length, 0, "nothing stored");
    // Cross-origin browser request refused.
    const dropPath = "/drop/" + st.hub.dropUrl.split("/drop/")[1];
    const xo = await post(dropPath, { kind: "text", text: "x" }, { Origin: "http://evil.example" });
    assert.equal(xo.status, 403);
    // DNS-rebinding host refused (fetch cannot override Host: use node:http).
    const rebindStatus = await new Promise((resolve) => {
      const r = http.request({ host: "127.0.0.1", port, path: "/", headers: { Host: "evil.example" } }, (res) => {
        res.resume();
        resolve(res.statusCode);
      });
      r.on("error", () => resolve(0));
      r.end();
    });
    assert.equal(rebindStatus, 403, "foreign Host header refused");
    // The phone that scanned the QR code drops an item; a remote file path is ignored.
    const ok = await post(dropPath, { kind: "text", text: "from the phone", filePath: "C:/Windows/win.ini" });
    assert.equal(ok.status, 200);
    const items = (await fx.invoke("kaona-flow:clipboard-state")).items;
    assert.equal(items.length, 1);
    assert.equal(items[0].textPreview, "from the phone");
    assert.equal(items[0].kind, "text", "a remote filePath is ignored");
  } finally {
    await fx.invoke("kaona-flow:clipboard-set-hub", false);
    assert.equal((await fx.invoke("kaona-flow:clipboard-state")).devices.listening, false, "off: kaona-lan stops listening");
    await hub.shutdown();
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

// 10. A picked video is copied: deleting the item never deletes the user's original file.
await test("Add files: originals are copied, deleting an item keeps the user's file", async () => {
  const realFetch = globalThis.fetch;
  globalThis.fetch = async () => ({ ok: false, json: async () => ({}) });
  const userDir = fs.mkdtempSync(path.join(os.tmpdir(), "my-clipboard-videos-"));
  const video = path.join(userDir, "clipboard-demo.mp4");
  fs.writeFileSync(video, Buffer.alloc(2048, 7));
  const fx = makeFakeElectron({ strictLocal: true, pickedFiles: [video] });
  const hub = hubCjs.createClipboardHub(fx.deps);
  try {
    await hub.init();
    const res = await fx.invoke("kaona-flow:clipboard-add-files");
    assert.equal(res.ok, true);
    assert.equal(res.copied, false, "no live link (hub off, 100% Local): nothing copied");
    assert.equal(fx.writes.length, 0, "the OS clipboard was not overwritten");
    const stored = kc.loadItems(fx.userData);
    assert.equal(stored.length, 1);
    assert.equal(stored[0].kind, "file", "videos picked by the user are stored as files");
    assert.notEqual(path.resolve(stored[0].filePath), path.resolve(video), "a copy, not the original path");
    assert.ok(fs.existsSync(stored[0].filePath));
    await fx.invoke("kaona-flow:clipboard-delete", stored[0].id);
    assert.ok(fs.existsSync(video), "the user's original video is still there");
    assert.equal(fs.existsSync(stored[0].filePath), false, "the stored copy is gone");
  } finally {
    globalThis.fetch = realFetch;
    fs.rmSync(userDir, { recursive: true, force: true });
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

// 11. Turning on 100% Local while the hub runs stops relay traffic, tab open or not.
await test("100% Local reaches a running hub without the Clipboard tab", async () => {
  const realFetch = globalThis.fetch;
  const relay = [];
  globalThis.fetch = async (url) => {
    relay.push(String(url));
    return { ok: false, json: async () => ({}) };
  };
  const fx = makeFakeElectron({ strictLocal: false, confirmAnswer: 1, fast: true });
  const hub = hubCjs.createClipboardHub(fx.deps);
  try {
    await hub.init();
    await fx.invoke("kaona-flow:clipboard-set-hub", true);
    let port = 0;
    let dropPath = "";
    for (let i = 0; i < 60 && !port; i++) {
      await new Promise((r) => setTimeout(r, 50));
      const st = await fx.invoke("kaona-flow:clipboard-state");
      const token = String(st.hub?.dropUrl || "").split("/drop/")[1];
      const probe = token ? await realFetch(`http://127.0.0.1:${st.hub.lanPort}/drop/${token}`).catch(() => null) : null;
      if (probe && probe.status === 200 && /text\/html/.test(probe.headers.get("content-type") || "")) {
        port = st.hub.lanPort;
        dropPath = `/drop/${token}`;
      }
    }
    assert.ok(port);
    // an item dropped from the phone while the tab is closed
    const push = (text) =>
      realFetch(`http://127.0.0.1:${port}${dropPath}`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ kind: "text", text }),
      });
    assert.equal((await push("before")).status, 200);
    assert.ok(relay.some((u) => u.endsWith("/api/kaona-clipboard/share")), "normal mode: uploaded to the relay");
    // 100% Local turned on in the engine; no IPC call from the tab after this point.
    fx.engine.strictLocal = true;
    await new Promise((r) => setTimeout(r, 400));
    const before = relay.length;
    assert.equal((await push("after")).status, 200);
    await new Promise((r) => setTimeout(r, 200));
    assert.equal(relay.length, before, "no relay call once 100% Local is on");
  } finally {
    globalThis.fetch = realFetch;
    await hub.shutdown();
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

// 12. The relay keeps "forever" as 30 days (kaona-capture relay PR #16) and says so: the item
// shows what the relay kept, not "Never". Ported from kaona-capture 87b2e7c.
await test("Relay: the expiry it answers (expiresIn, expiresAt) is the one kept", async () => {
  assert.deepEqual(kc.relayExpiry({ expiresIn: "30d", expiresAt: "2027-01-02T00:00:00.000Z" }, "forever"), {
    expiresIn: "30d",
    expiresAt: "2027-01-02T00:00:00.000Z",
  });
  assert.deepEqual(kc.relayExpiry({}, "forever"), { expiresIn: "forever", expiresAt: undefined }, "older relay: what was asked");
  assert.deepEqual(kc.relayExpiry({ expiresIn: "1y", expiresAt: "tomorrow" }, "7d"), { expiresIn: "7d", expiresAt: undefined }, "unknown values ignored");
  assert.equal(
    kc.isItemExpired({ expiresIn: "forever", createdAt: "2026-01-01T00:00:00Z", expiresAt: "2026-02-01T00:00:00Z" }, Date.parse("2026-03-01")),
    true,
    "the relay's date wins"
  );
  const lan = kc.sanitizeNetworkPayload({ kind: "text", text: "hi", _fromCloudSync: true, expiresAt: "2099-01-01T00:00:00Z" });
  assert.equal(lan._fromCloudSync, undefined, "a LAN peer cannot pass for the relay");
  assert.equal(lan.expiresAt, undefined);

  const realFetch = globalThis.fetch;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-clip-relay-"));
  try {
    globalThis.fetch = async () => ({
      ok: true,
      json: async () => ({ ok: true, shareUrl: "https://clip.example/s/x", expiresIn: "30d", expiresAt: "2027-01-02T00:00:00.000Z" }),
    });
    const out = await kc.addClipboardItem(
      { kind: "text", text: "bonjour", expiresIn: "forever", copyLink: false },
      { appDataDir: dir, syncKey: "k".repeat(32) }
    );
    assert.equal(out.item.expiresIn, "30d", "no \"Never\" for a link that expires after 30 days");
    assert.equal(out.item.expiresAt, "2027-01-02T00:00:00.000Z");
    assert.equal(hubCjs.toRendererItem(out.item).expiresAt, "2027-01-02T00:00:00.000Z", "the date reaches the renderer");
  } finally {
    globalThis.fetch = realFetch;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

// 12. UI strings: every clipboard key exists in the 15 languages.
await test("15 languages: every Kaona Clipboard string is translated", () => {
  const src = fs.readFileSync(path.join(root, "src/i18n/translations.ts"), "utf8");
  const keys = [...src.slice(0, src.indexOf("} as const;")).matchAll(/"((?:nav\.clipboard|clip\.[a-zA-Z0-9.]+))":/g)].map((m) => m[1]);
  assert.ok(keys.length >= 40);
  for (const lang of ["FR", "ES", "DE", "IT", "PT", "NL", "PL", "TR", "RU", "AR", "SV", "JA", "ZH", "KO"]) {
    const start = src.indexOf(`const ${lang}_STRINGS`);
    const end = src.indexOf("\n};", start);
    const block = src.slice(start, end);
    for (const k of keys) assert.ok(block.includes(`"${k}":`), `${lang} misses ${k}`);
  }
});

// 13. No item points at 127.0.0.1:18769 any more: that port is Kaona Capture's bridge.
await test("new items carry no localBridgeUrl to Kaona Capture's port 18769", async () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "kf-clip-"));
  try {
    const res = await kc.addClipboardItem(
      { text: "bonjour", copyLink: false },
      { appDataDir: tmp, clipboard: { writeText() {}, writeImage() {} }, nativeImage: null }
    );
    assert.equal(res.ok, true);
    assert.equal(res.item.localBridgeUrl, undefined);
    assert.match(res.item.lanShareUrl, /^http:\/\/[^/]+:\d+\/s\/[a-f0-9]{32}$/);
    const raw = fs.readFileSync(path.join(tmp, "Kaona Shared", "clipboard", "items.json"), "utf8");
    assert.equal(raw.includes("18769"), false, "nothing stored points at 18769");
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  const src = fs.readFileSync(path.join(root, "electron/kaona-clipboard.cjs"), "utf8");
  assert.equal(/bridgePort|localBridgeUrl\s*[,:=]/.test(src), false, "no bridge port left in the module");
});

// 14. Window and IPC lock-down (window-security.cjs 1.2.0; ported from Kaona Wheel 4i).
await test("window-security.cjs 1.2.0: pages, navigation, IPC senders, webPreferences, wiring", async () => {
  const sec = req("../electron/window-security.cjs");
  assert.equal(sec.WINDOW_SECURITY_VERSION, "1.2.0");
  const { pathToFileURL } = await import("node:url");
  const indexHtml = path.join(root, "dist", "index.html");
  const match = sec.createAppPageMatcher({ isDev: false, devOrigin: "http://127.0.0.1:5179", indexHtmlPath: indexHtml });
  const appUrl = pathToFileURL(indexHtml).href + "?window=pill";
  assert.equal(match(appUrl), true);
  for (const bad of ["https://evil.example/", "file:///C:/Windows/win.ini", pathToFileURL(path.join(root, "dist", "other.html")).href, "http://127.0.0.1:5179/", "", "javascript:alert(1)"]) {
    assert.equal(match(bad), false, "refused: " + bad);
  }
  const dev = sec.createAppPageMatcher({ isDev: true, devOrigin: "http://127.0.0.1:5179", indexHtmlPath: indexHtml });
  assert.equal(dev("http://127.0.0.1:5179/?window=dashboard"), true);
  assert.equal(dev("http://127.0.0.1:5180/"), false);

  const appHandlers = {};
  sec.installNavigationGuards({ on: (ev, fn) => (appHandlers[ev] = fn) }, match);
  const wc = {};
  let openHandler = null;
  appHandlers["web-contents-created"]({}, { on: (ev, fn) => (wc[ev] = fn), setWindowOpenHandler: (fn) => (openHandler = fn) });
  const nav = (ev, url) => { let p = false; wc[ev]({ preventDefault: () => (p = true) }, url); return p; };
  assert.equal(nav("will-navigate", "https://evil.example/"), true);
  assert.equal(nav("will-navigate", appUrl), false);
  assert.equal(nav("will-redirect", "https://evil.example/"), true);
  assert.equal(nav("will-attach-webview"), true);
  assert.deepEqual(openHandler(), { action: "deny" });

  const reg = {};
  const fakeIpc = { handle: (c, fn) => (reg["h:" + c] = fn), on: (c, fn) => (reg["o:" + c] = fn) };
  sec.installIpcSenderGuard(fakeIpc, match);
  let calls = 0;
  fakeIpc.handle("x", () => ++calls);
  fakeIpc.on("y", () => ++calls);
  assert.equal(reg["h:x"]({ senderFrame: { url: appUrl } }), 1);
  assert.throws(() => reg["h:x"]({ senderFrame: { url: "https://evil.example/" } }), /Untrusted IPC sender/);
  reg["o:y"]({ senderFrame: { url: "https://evil.example/" } });
  assert.equal(calls, 1, "foreign message ignored");
  const before = fakeIpc.handle;
  sec.installIpcSenderGuard(fakeIpc, match);
  assert.equal(fakeIpc.handle, before, "guard installed once");
  assert.deepEqual(
    { ...sec.secureWebPreferences("/p.cjs", { sandbox: false, nodeIntegration: true, backgroundThrottling: false }) },
    { backgroundThrottling: false, preload: "/p.cjs", contextIsolation: true, nodeIntegration: false, sandbox: true, webviewTag: false }
  );

  // Wiring in main.cjs: same file as Kaona Wheel's, guards before any IPC handler and window.
  const wheel = path.resolve(root, "../../../kaona-wheel/electron/window-security.cjs");
  if (fs.existsSync(wheel)) {
    // Line endings differ between checkouts (core.autocrlf gives CRLF here), not the content.
    const text = (file) => fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n");
    assert.equal(text(path.join(root, "electron/window-security.cjs")), text(wheel), "copied unchanged");
  }
  const main = fs.readFileSync(path.join(root, "electron/main.cjs"), "utf8");
  const guard = main.indexOf("windowSecurity.installIpcSenderGuard(ipcMain");
  const nav0 = main.indexOf("windowSecurity.installNavigationGuards(app");
  assert.ok(guard > 0 && nav0 > 0);
  assert.ok(guard < main.indexOf("ipcMain.on(") && guard < main.indexOf("ipcMain.handle("), "IPC guard first");
  assert.ok(nav0 < main.indexOf("new BrowserWindow("), "navigation guard before the first window");
  assert.equal(/webPreferences:\s*\{/.test(main), false, "every window uses secureWebPreferences");
});

// 15. « New key » replaces the relay key at once, never with a bearer.
await test("a new relay key is used at once and kept; fingerprint shared with the phones", async () => {
  assert.equal(hubCjs.syncKeyFingerprint("0123456789abcdef0123456789abcdef"), "3EB1-BD43", "same vector as Android and iOS");
  assert.equal(hubCjs.syncKeyFingerprint(""), "");
  const realFetch = globalThis.fetch;
  const keys = [];
  let bearer = false;
  globalThis.fetch = async (_url, init) => {
    const h = init?.headers || {};
    if (h["X-Kaona-Sync-Key"]) keys.push(h["X-Kaona-Sync-Key"]);
    if (h.Authorization) bearer = true;
    return { ok: false, json: async () => ({}) };
  };
  const fx = makeFakeElectron({ strictLocal: false });
  const strict = makeFakeElectron({ strictLocal: true });
  try {
    await hubCjs.createClipboardHub(fx.deps).init();
    const before = await fx.invoke("kaona-flow:clipboard-state");
    await fx.invoke("kaona-flow:clipboard-add-text", "before");
    const oldKey = keys.at(-1);
    assert.match(oldKey, /^[0-9a-f]{32}$/);
    assert.equal(before.syncKeyFingerprint, hubCjs.syncKeyFingerprint(oldKey));

    const res = await fx.invoke("kaona-flow:clipboard-regenerate-key");
    assert.equal(res.ok, true);
    assert.ok(res.pairingQrSvg.startsWith("<svg"), "new pairing QR code");
    assert.equal(JSON.stringify(res).includes(oldKey), false, "old key absent from the answer");
    await fx.invoke("kaona-flow:clipboard-add-text", "after");
    const newKey = keys.at(-1);
    assert.match(newKey, /^[0-9a-f]{32}$/, "128-bit key");
    assert.notEqual(newKey, oldKey);
    assert.equal(res.syncKeyFingerprint, hubCjs.syncKeyFingerprint(newKey));
    assert.equal(bearer, false, "no Kaona ID bearer sent to the relay");

    // Kept after a restart (same settings file).
    await hubCjs.createClipboardHub(fx.deps).init();
    assert.equal((await fx.invoke("kaona-flow:clipboard-state")).syncKeyFingerprint, res.syncKeyFingerprint);

    // 100% Local: the key changes, but no relay pairing QR code and no relay call.
    await hubCjs.createClipboardHub(strict.deps).init();
    const calls = keys.length;
    const fpStrict = (await strict.invoke("kaona-flow:clipboard-state")).syncKeyFingerprint;
    const resStrict = await strict.invoke("kaona-flow:clipboard-regenerate-key");
    assert.equal(resStrict.ok, true);
    assert.equal(resStrict.pairingQrSvg, "");
    assert.notEqual(resStrict.syncKeyFingerprint, fpStrict);
    assert.equal(keys.length, calls, "nothing sent to the relay in 100% Local");
  } finally {
    globalThis.fetch = realFetch;
    for (const f of [fx, strict]) fs.rmSync(f.userData, { recursive: true, force: true });
  }
});

// 16. Two computers: paired by code on both screens, an item sent arrives after one OK, and in
// 100% Local nothing goes to the relay on either side.
await test("kaona-lan: paired computers exchange an item after one OK, nothing to the relay in 100% Local", async () => {
  const realFetch = globalThis.fetch;
  const relayCalls = [];
  globalThis.fetch = async (url, init) => {
    if (String(url).startsWith("https://")) {
      relayCalls.push(String(url));
      return { ok: false, json: async () => ({}) };
    }
    return realFetch(url, init);
  };
  const toAddr = (a) => ({ host: a.split(":")[0], port: Number(a.split(":")[1]) });
  let bAddrs = [];
  let aAddrs = [];
  const A = makeFakeElectron({ strictLocal: true, confirmAnswer: 1, lanPeerAt: () => bAddrs });
  const B = makeFakeElectron({ strictLocal: true, confirmAnswer: 1, lanPeerAt: () => aAddrs });
  const hubA = hubCjs.createClipboardHub(A.deps);
  const hubB = hubCjs.createClipboardHub(B.deps);
  await hubA.init();
  await hubB.init();
  try {
    // Sharing off: no pairing.
    assert.equal((await B.invoke("kaona-flow:clipboard-pair-start", "code")).ok, false);
    await A.invoke("kaona-flow:clipboard-set-hub", true);
    await B.invoke("kaona-flow:clipboard-set-hub", true);
    assert.deepEqual(await B.invoke("kaona-flow:clipboard-pair-start", "code"), { ok: true });
    const stB = await B.invoke("kaona-flow:clipboard-state");
    assert.equal(stB.devices.pairing.mode, "code");
    bAddrs = stB.devices.addresses.map(toAddr);
    aAddrs = (await A.invoke("kaona-flow:clipboard-state")).devices.addresses.map(toAddr);
    const paired = await A.invoke("kaona-flow:clipboard-pair-code", stB.devices.addresses[0]);
    assert.equal(paired.ok, true, JSON.stringify(paired));
    for (let i = 0; i < 100 && (await B.invoke("kaona-flow:clipboard-state")).devices.peers.length === 0; i++) await new Promise((r) => setTimeout(r, 20));
    const peerB = (await A.invoke("kaona-flow:clipboard-state")).devices.peers[0];
    assert.ok(peerB, "A knows B");
    assert.equal(A.dialogCalls.length, 1, "one pairing question on A");
    assert.equal(B.dialogCalls.length, 1, "one pairing question on B");

    const longText = "bonjour B\n" + "x".repeat(20000);
    await A.invoke("kaona-flow:clipboard-add-text", longText);
    const itemId = (await A.invoke("kaona-flow:clipboard-state")).items[0].id;
    // An id that is not a paired computer gets nothing.
    assert.equal((await A.invoke("kaona-flow:clipboard-send-peer", { itemId, peerId: "ab".repeat(32) })).ok, false);
    const sent = await A.invoke("kaona-flow:clipboard-send-peer", { itemId, peerId: peerB.id });
    assert.deepEqual(sent, { ok: true });
    let itemsB = [];
    for (let i = 0; i < 100 && itemsB.length === 0; i++) {
      await new Promise((r) => setTimeout(r, 20));
      itemsB = (await B.invoke("kaona-flow:clipboard-state")).items;
    }
    assert.equal(itemsB.length, 1);
    assert.equal(itemsB[0].kind, "text");
    assert.equal(itemsB[0].textPreview, longText.slice(0, 600), "the renderer sees the preview");
    const storedB = JSON.parse(fs.readFileSync(path.join(B.userData, "Kaona Shared", "clipboard", "items.json"), "utf8"));
    assert.equal(fs.readFileSync(storedB[0].filePath, "utf8"), longText, "the whole text arrives, not its preview");
    assert.equal(B.dialogCalls.length, 2, "B was asked once about the item");
    assert.ok(B.dialogCalls[1].signal, "the question ends by itself after 60 s");
    assert.equal(B.dialogCalls[1].buttons[1], "Accepter", "in the UI language");
    assert.equal(relayCalls.length, 0, "100% Local: nothing to the relay on either side");

    // Removed on B: A can no longer send.
    const peerA = (await B.invoke("kaona-flow:clipboard-state")).devices.peers[0];
    assert.equal((await B.invoke("kaona-flow:clipboard-remove-device", peerA.id)).ok, true);
    assert.equal((await A.invoke("kaona-flow:clipboard-send-peer", { itemId, peerId: peerB.id })).ok, false);
    assert.equal(B.dialogCalls.length, 3, "only the removal was asked, never the item");
  } finally {
    globalThis.fetch = realFetch;
    await hubA.shutdown();
    await hubB.shutdown();
    fs.rmSync(A.userData, { recursive: true, force: true });
    fs.rmSync(B.userData, { recursive: true, force: true });
  }
});

// 13. The relay never gets a Kaona ID session (ported from kaona-capture scripts/check-clipboard-relay.mts):
// the sync key, plus a relay token when the hub gives one (setRelayTokenSource). Kaona Flow has no
// kaona-id.cjs: without a source, shares carry the key alone and nothing goes to kaona-api.
await test("Relay: sync key and relay token only, never a Kaona ID session; 20 MB at most", async () => {
  const SESSION = "kid_session_secret_0123456789abcdef";
  const tokenOf = (n) => `kcr1.cGF5bG9hZA${n}.c2lnbmF0dXJl${n}`;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-flow-relay-token-"));
  const deps = { appDataDir: dir, syncKey: "0123456789abcdef0123456789abcdef", kaonaId: { connected: true, token: SESSION, apiBaseUrl: "https://kaona-api.example" } };
  const okShare = { status: 200, json: { ok: true, shareUrl: "https://relay.example/s/abc", expiresIn: "7d" } };
  const realFetch = globalThis.fetch;
  const calls = [];
  let answer = () => okShare;
  globalThis.fetch = async (url, init = {}) => {
    const call = { url: String(url), method: init.method || "GET", headers: { ...(init.headers || {}) }, body: String(init.body || "") };
    calls.push(call);
    const { status = 200, json = {} } = answer(call);
    return { ok: status >= 200 && status < 300, status, json: async () => json, arrayBuffer: async () => new ArrayBuffer(0) };
  };
  try {
    // No source (Flow today): the key alone, to the relay only, and no call to kaona-api.
    kc.setRelayTokenSource(null);
    const plain = await kc.addClipboardItem({ kind: "text", text: "clé seule", copyLink: false }, deps);
    assert.equal(plain.item.cloudSynced, true);
    assert.equal(calls.length, 1);
    assert.ok(calls[0].url.endsWith("/api/kaona-clipboard/share"));
    assert.deepEqual(Object.keys(calls[0].headers).sort(), ["Content-Type", "X-Kaona-Sync-Key"]);
    assert.ok(!JSON.stringify(calls).includes(SESSION), "no Kaona ID session anywhere");

    // A source: its token goes along, cached for the next share; an expired one is renewed once.
    let asked = 0;
    kc.setRelayTokenSource(async () => {
      asked++;
      return { token: tokenOf(asked), expiresAt: new Date(Date.now() + 15 * 60 * 1000).toISOString() };
    });
    calls.length = 0;
    answer = (c) => (c.headers["X-Kaona-Relay-Token"] === tokenOf(2) ? { status: 401, json: { ok: false, code: "relay_token_invalid" } } : okShare);
    await kc.addClipboardItem({ kind: "text", text: "un", copyLink: false }, deps);
    await kc.addClipboardItem({ kind: "text", text: "deux", copyLink: false }, deps);
    assert.equal(asked, 1);
    assert.deepEqual(calls.map((c) => c.headers["X-Kaona-Relay-Token"]), [tokenOf(1), tokenOf(1)]);
    assert.ok(calls.every((c) => c.headers.Authorization === undefined && !JSON.stringify(c).includes(SESSION)));

    // Every token refused (a relay without its public key): a last try with the key alone.
    calls.length = 0;
    answer = (c) => (c.headers["X-Kaona-Relay-Token"] ? { status: 401, json: { ok: false, code: "relay_token_invalid" } } : okShare);
    const lastTry = await kc.addClipboardItem({ kind: "text", text: "trois", copyLink: false }, deps);
    assert.equal(lastTry.item.cloudSynced, true);
    assert.deepEqual(calls.map((c) => c.headers["X-Kaona-Relay-Token"] || "-"), [tokenOf(1), tokenOf(2), "-"]);

    // Refused without a token (vault not linked): the local link stays.
    kc.setRelayTokenSource(async () => null);
    calls.length = 0;
    answer = () => ({ status: 401, json: { ok: false, code: "relay_token_required" } });
    const refused = await kc.addClipboardItem({ kind: "text", text: "refusé", copyLink: false }, deps);
    assert.equal(refused.item.cloudSynced, false);
    assert.equal(refused.item.shareUrl, refused.lanShareUrl);

    // Over the relay's 20 MB: nothing goes out.
    calls.length = 0;
    answer = () => okShare;
    const big = path.join(dir, "big.bin");
    fs.writeFileSync(big, Buffer.alloc(kc.RELAY_MAX_FILE_BYTES + 1));
    const r = await kc.addClipboardItem({ kind: "file", filePath: big, copyLink: false }, deps);
    assert.equal(r.item.cloudSynced, false);
    assert.equal(calls.length, 0);

    // A vault due for a proof is linked again by one read with the token, not at every poll.
    kc.setRelayTokenSource(async () => ({ token: tokenOf(9), expiresAt: new Date(Date.now() + 900e3).toISOString() }));
    calls.length = 0;
    answer = (c) => ({ status: 200, json: { ok: true, items: [], linked: true, proofDue: !c.headers["X-Kaona-Relay-Token"] } });
    await kc.syncCloudItems(deps);
    await kc.syncCloudItems(deps);
    assert.deepEqual(calls.map((c) => c.headers["X-Kaona-Relay-Token"] || "-"), ["-", tokenOf(9), "-"]);

    const src = fs.readFileSync(path.join(root, "electron/kaona-clipboard.cjs"), "utf8");
    assert.doesNotMatch(src, /\/v1\/clipboard\/share/);
    assert.doesNotMatch(src, /kaonaId\.token|kaonaId\?\.token/);
  } finally {
    globalThis.fetch = realFetch;
    kc.setRelayTokenSource(null);
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

console.log(`\n${passed}/17 passed.`);
process.exit(0);
