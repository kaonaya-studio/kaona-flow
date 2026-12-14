// Tests for Kaona Clipboard in Kaona Flow (npm test).
// Sections 1-5 are ported from Kaona Capture's scripts/check.mts (same module, same hardening);
// sections 6-9 cover what Kaona Flow adds around it (electron/clipboard-hub.cjs) and a real
// LAN round trip through the hub.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import dgram from "node:dgram";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const req = createRequire(import.meta.url);
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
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
  assert.equal(kc.PUBLIC_SHARE_DOMAIN, "https://os.lucasmoreau.fr");
});

// 2. UDP discovery: kaona-localsend-v2, no constant identifier, no hostname by default
// (Capture test 25, changed in Kaona Flow: per-session tag).
await test("UDP discovery: per-session HMAC tag (a hint only), no hostname by default", () => {
  assert.equal(kc.computeLanAccountTag({ syncKey: "" }, "node-1"), "");
  assert.equal(kc.computeLanAccountTag({ syncKey: "short" }, "node-1"), "");
  const syncKeyA = "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4";
  const syncKeyB = "ffffffffffffffffffffffffffffffff";
  const depsA = { syncKey: syncKeyA, kaonaId: { email: "user@example.com" } };
  const depsB = { syncKey: syncKeyB, kaonaId: { email: "user@example.com" } };
  assert.equal(kc.computeLanAccountTag(depsA, ""), "", "no tag without a node id");
  const tagA = kc.computeLanAccountTag(depsA, "node-1");
  assert.equal(tagA.length, 24);
  // The tag follows the node id, drawn again at every hub start: not a stable identifier.
  assert.notEqual(kc.computeLanAccountTag(depsA, "node-9"), tagA, "a new session gives a new tag");
  const unsalted = crypto.createHash("sha256").update("user@example.com").digest("hex");
  assert.notEqual(tagA, unsalted.slice(0, 24), "not an unsalted e-mail hash");
  const pkt = kc.buildUdpPresencePacket({ nodeId: "node-1", port: 41234, deps: depsA });
  assert.equal(pkt.proto, "kaona-localsend-v2");
  assert.equal(pkt.deviceName, undefined, "machine name not broadcast by default");
  assert.equal(pkt.accountTag, tagA);
  const withHost = kc.buildUdpPresencePacket({ nodeId: "node-1", port: 41234, deps: { ...depsA, broadcastDeviceName: true } });
  assert.ok(typeof withHost.deviceName === "string" && withHost.deviceName.length > 0);
  const same = kc.parseUdpPresencePacket(Buffer.from(JSON.stringify(pkt)), { address: "192.0.2.42" }, "node-2", depsA);
  assert.equal(same.tagMatches, true, "same key: the tag is a hint");
  assert.equal(same.sameKaonaId, false, "never « same key » from a packet alone (it can be replayed)");
  assert.equal(same.proven, false);
  assert.equal(same.deviceName, "192.0.2.42", "falls back to the source IP");
  assert.equal(same.ip, "192.0.2.42", "address taken from the packet source, not its content");
  const other = kc.parseUdpPresencePacket(Buffer.from(JSON.stringify(pkt)), { address: "192.0.2.43" }, "node-2", depsB);
  assert.equal(other.tagMatches, false);
  assert.equal(other.sameKaonaId, false);
  // An old peer (constant tag of kaona-lan-peer-v1) is still listed, unproven.
  const old = kc.parseUdpPresencePacket(Buffer.from(JSON.stringify({ ...pkt, nodeId: "node-old", accountTag: "0".repeat(24) })), { address: "192.0.2.44" }, "node-2", depsA);
  assert.equal(old.tagMatches, false);
  assert.equal(old.sameKaonaId, false);
  assert.equal(kc.parseUdpPresencePacket(Buffer.from(JSON.stringify(pkt)), { address: "x" }, "node-1", depsA), null, "own packet ignored");
  assert.equal(
    kc.parseUdpPresencePacket(Buffer.from(JSON.stringify({ type: "kaona-clipboard-announce", id: "x" })), { address: "x" }, "node-2", depsA),
    null,
    "unknown protocol ignored"
  );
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
  assert.ok(generateQrSvg("https://os.lucasmoreau.fr/clip").startsWith("<svg"));
});

// 6. Kaona Flow glue: confirm dialog (15 languages), renderer views, peer lookup.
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
  const peers = [{ id: "node_a", ip: "192.0.2.5", port: 18770 }];
  assert.equal(hubCjs.findDiscoveredPeer(peers, "node_a").ip, "192.0.2.5");
  assert.equal(hubCjs.findDiscoveredPeer(peers, "node_b"), null);
  assert.equal(hubCjs.findDiscoveredPeer(peers, ""), null);
  // The address is shown, not the port; « same key » needs a proof.
  const view1 = hubCjs.toRendererPeer({ id: "n", ip: "1.2.3.4", port: 18771, sameKaonaId: true });
  assert.equal(view1.ip, "1.2.3.4");
  assert.equal(JSON.stringify(view1).includes("18771"), false, "no port for the renderer");
  assert.equal(view1.sameKaonaId, false, "no proof, no « same key »");
  assert.equal(hubCjs.toRendererPeer({ id: "n", ip: "1.2.3.4", proven: true, sameKaonaId: true }).sameKaonaId, true);
  assert.deepEqual(Object.keys(hubCjs.SEND_CONFIRM_I18N).sort(), [...langs].sort());
  for (const l of langs) {
    const o = hubCjs.buildSendConfirmDialogOptions({ deviceName: "PC", ip: "192.0.2.77" }, { title: "notes.txt" }, l);
    assert.equal(o.buttons.length, 2);
    assert.equal(o.defaultId, 0, "default answer is Cancel");
    assert.equal(o.cancelId, 0);
    assert.ok(o.detail.includes("192.0.2.77"), "the peer's address is shown");
  }
});

// Fake Electron for the hub tests.
function makeFakeElectron({ strictLocal = false, engineDown = false, confirmAnswer = 0, pickedFiles = [], fast = false } = {}) {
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
    assert.equal(st.broadcastDeviceName, false, "machine name hidden by default");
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
    assert.ok(relayCalls.some((u) => u === "https://os.lucasmoreau.fr/api/kaona-clipboard/share"));
    assert.ok(seenHeaders && /^[0-9a-f]{32}$/.test(seenHeaders["X-Kaona-Sync-Key"]), "128-bit sync key");
    assert.equal(seenHeaders.Authorization, undefined, "no Kaona ID bearer sent to the relay");
    const settingsFile = JSON.parse(fs.readFileSync(path.join(normal.userData, "kaona-clipboard.json"), "utf8"));
    assert.equal(settingsFile.lanHubEnabled, false);

    // Hub off: sending to a peer is refused; a made-up peer id is refused.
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

// 8. Real LAN round trip: a pushed item waits for the user's answer.
await test("LAN hub: /api/lan/receive refused without the user's OK, kept after it", async () => {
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
    // The hub's default answer shows the machine name only if the user allows it.
    const about = await (await realFetch(`http://127.0.0.1:${port}/`)).json();
    assert.equal(about.app, "kaona-clipboard-lan");
    assert.equal(about.deviceName, undefined, "no machine name by default");
    assert.equal(JSON.stringify(about).includes(os.hostname()), false);
    await fx.invoke("kaona-flow:clipboard-set-broadcast-name", true);
    assert.equal((await (await realFetch(`http://127.0.0.1:${port}/`)).json()).deviceName, os.hostname(), "shown once allowed");
    await fx.invoke("kaona-flow:clipboard-set-broadcast-name", false);
    assert.equal((await (await realFetch(`http://127.0.0.1:${port}/`)).json()).deviceName, undefined);
    assert.equal(st.hub.iphoneHubUrl, "", "no relay pairing link in 100% Local");
    assert.ok(st.hub.dropUrl.includes("/drop/") && /\/drop\/[0-9a-f]{32}$/.test(st.hub.dropUrl), "128-bit drop token");
    const post = (body, extra = {}) =>
      realFetch(`http://127.0.0.1:${port}/api/lan/receive`, {
        method: "POST",
        headers: { "Content-Type": "application/json", ...extra },
        body: JSON.stringify(body),
      });
    // Declined by the user.
    const refused = await post({ kind: "text", text: "from a peer", deviceName: "Peer" });
    assert.equal(refused.status, 403);
    assert.equal(fx.dialogCalls.length, 1, "the user was asked");
    assert.ok(fx.dialogCalls[0].signal, "dialog has a 60 s abort signal");
    assert.equal(fx.dialogCalls[0].buttons[1], "Accepter", "dialog in the UI language");
    assert.equal((await fx.invoke("kaona-flow:clipboard-state")).items.length, 0, "nothing stored");
    // Cross-origin browser request refused before any dialog.
    const xo = await post({ kind: "text", text: "x" }, { Origin: "http://evil.example" });
    assert.equal(xo.status, 403);
    assert.equal(fx.dialogCalls.length, 1);
    // DNS-rebinding host refused.
    // (fetch cannot override Host: use node:http.)
    const rebindStatus = await new Promise((resolve) => {
      const r = http.request({ host: "127.0.0.1", port, path: "/", headers: { Host: "evil.example" } }, (res) => {
        res.resume();
        resolve(res.statusCode);
      });
      r.on("error", () => resolve(0));
      r.end();
    });
    assert.equal(rebindStatus, 403, "foreign Host header refused");
    // Accepted.
    fx.deps.dialog.showMessageBox = async (...args) => {
      fx.dialogCalls.push(args[args.length - 1]);
      return { response: 1 };
    };
    const ok = await post({ kind: "text", text: "from a peer", deviceName: "Peer", filePath: "C:/Windows/win.ini" });
    assert.equal(ok.status, 200);
    const items = (await fx.invoke("kaona-flow:clipboard-state")).items;
    assert.equal(items.length, 1);
    assert.equal(items[0].textPreview, "from a peer");
    assert.equal(items[0].kind, "text", "a remote filePath is ignored");
  } finally {
    await fx.invoke("kaona-flow:clipboard-set-hub", false);
    fs.rmSync(fx.userData, { recursive: true, force: true });
  }
});

// 9. The UDP presence actually sent on the network carries no machine name.
await test("LAN hub: UDP presence on the wire has no hostname by default", async () => {
  const fx = makeFakeElectron({ strictLocal: true });
  const hub = hubCjs.createClipboardHub(fx.deps);
  await hub.init();
  const sock = dgram.createSocket({ type: "udp4", reuseAddr: true });
  const got = [];
  // Windows can reserve a UDP range that covers 53318 (Hyper-V / WinNAT, `netsh int ipv4 show
  // excludedportrange protocol=udp`): then the bind fails, and the packet is checked alone below.
  const bound = await new Promise((r) => {
    sock.once("error", () => r(false));
    sock.bind(53318, () => r(true));
  });
  sock.on("message", (m) => {
    try {
      const d = JSON.parse(String(m));
      if (d.proto === "kaona-localsend-v2") got.push(d);
    } catch {}
  });
  try {
    await fx.invoke("kaona-flow:clipboard-set-hub", true);
    for (let i = 0; bound && i < 40 && got.length === 0; i++) await new Promise((r) => setTimeout(r, 100));
    if (got.length === 0) {
      console.log(
        bound
          ? "    (no broadcast received on this machine's loopback: checked through buildUdpPresencePacket only)"
          : "    (UDP 53318 reserved by Windows on this machine: checked through buildUdpPresencePacket only)"
      );
    } else {
      const hostname = os.hostname();
      for (const p of got) {
        assert.equal(p.deviceName, undefined);
        assert.ok(!JSON.stringify(p).includes(hostname), "hostname absent from the packet");
      }
    }
  } finally {
    try {
      sock.close();
    } catch {}
    await fx.invoke("kaona-flow:clipboard-set-hub", false);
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
    for (let i = 0; i < 60 && !port; i++) {
      await new Promise((r) => setTimeout(r, 50));
      const st = await fx.invoke("kaona-flow:clipboard-state");
      const token = String(st.hub?.dropUrl || "").split("/drop/")[1];
      const probe = token ? await realFetch(`http://127.0.0.1:${st.hub.lanPort}/drop/${token}`).catch(() => null) : null;
      if (probe && probe.status === 200 && /text\/html/.test(probe.headers.get("content-type") || "")) port = st.hub.lanPort;
    }
    assert.ok(port);
    const push = (text) =>
      realFetch(`http://127.0.0.1:${port}/api/lan/receive`, {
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
    hub.stop();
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

// 16. « same key » needs a live proof bound to the peer's address,
// and sending to a peer without one waits for the user's OK.
await test("challenge-response proof; unproven peers need a confirmation", async () => {
  const depsA = { syncKey: "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4" };
  const c = "0123456789abcdef0123456789abcdef";
  assert.equal(kc.computeLanProof(depsA, c, "192.0.2.5").length, 64);
  assert.notEqual(kc.computeLanProof(depsA, c, "192.0.2.5"), kc.computeLanProof(depsA, c, "192.0.2.6"), "bound to the responder's address");
  assert.equal(kc.computeLanProof(depsA, c, "::ffff:192.0.2.5"), kc.computeLanProof(depsA, c, "192.0.2.5"));
  assert.equal(kc.computeLanProof(depsA, "not-a-challenge", "192.0.2.5"), "");
  assert.equal(kc.computeLanProof({ syncKey: "" }, c, "192.0.2.5"), "", "no proof without a key");

  // A proof is kept only while the peer stays at the same address and port, with a matching tag.
  const base = { id: "node_a", ip: "192.0.2.5", port: 18770, tagMatches: true, proven: false, sameKaonaId: false };
  const prev = { ...base, proven: true, sameKaonaId: true };
  assert.equal(kc.mergeDiscoveredPeer(prev, base).sameKaonaId, true);
  assert.equal(kc.mergeDiscoveredPeer(prev, { ...base, ip: "192.0.2.9" }).sameKaonaId, false, "moved: proof dropped");
  assert.equal(kc.mergeDiscoveredPeer(prev, { ...base, port: 18771 }).sameKaonaId, false);
  assert.equal(kc.mergeDiscoveredPeer(prev, { ...base, tagMatches: false }).sameKaonaId, false, "key changed: proof dropped");
  assert.equal(kc.mergeDiscoveredPeer(undefined, base).sameKaonaId, false);

  const realFetch = globalThis.fetch;
  const relayKeys = [];
  globalThis.fetch = async (url, init) => {
    if (!String(url).startsWith("https://")) return realFetch(url, init);
    if (init?.headers?.["X-Kaona-Sync-Key"]) relayKeys.push(init.headers["X-Kaona-Sync-Key"]);
    return { ok: false, json: async () => ({}) };
  };
  const realInfo = kc.getLanHubInfo;
  const realSend = kc.sendItemToLanPeer;
  const fx = makeFakeElectron({ strictLocal: false, confirmAnswer: 0 });
  try {
    await hubCjs.createClipboardHub(fx.deps).init();
    await fx.invoke("kaona-flow:clipboard-add-text", "for a peer");
    const hubKey = relayKeys.at(-1);
    assert.match(hubKey, /^[0-9a-f]{32}$/);
    await fx.invoke("kaona-flow:clipboard-set-hub", true);
    let port = 0;
    for (let i = 0; i < 60 && !port; i++) {
      await new Promise((r) => setTimeout(r, 50));
      const st = await fx.invoke("kaona-flow:clipboard-state");
      const token = String(st.hub?.dropUrl || "").split("/drop/")[1];
      const candidate = st.hub?.lanPort;
      if (!token || !candidate) continue;
      const probe = await realFetch(`http://127.0.0.1:${candidate}/drop/${token}`).catch(() => null);
      if (probe && probe.status === 200 && /text\/html/.test(probe.headers.get("content-type") || "")) port = candidate;
    }
    assert.ok(port, "our LAN hub is listening");
    // The hub proves its key, bound to the address it was reached on; a wrong key fails.
    assert.equal(await kc.verifyLanPeer({ ip: "127.0.0.1", port }, { syncKey: hubKey }, realFetch), true);
    assert.equal(await kc.verifyLanPeer({ ip: "127.0.0.1", port }, { syncKey: "f".repeat(32) }, realFetch), false);
    assert.equal(await kc.verifyLanPeer({ ip: "127.0.0.1", port }, { syncKey: "" }, realFetch), false);
    const bad = await realFetch(`http://127.0.0.1:${port}/api/lan/prove?c=zz`);
    assert.equal(bad.status, 404, "malformed challenge refused");

    // Sending: an unproven peer asks first (with its address), a proven one does not.
    const itemId = (await fx.invoke("kaona-flow:clipboard-state")).items[0].id;
    const sent = [];
    kc.sendItemToLanPeer = async (...args) => {
      sent.push(args);
      return { ok: true };
    };
    kc.getLanHubInfo = (d) => ({
      ...realInfo(d),
      peers: [
        { id: "node_u", deviceName: "Fake", ip: "192.0.2.66", port: 18770, tagMatches: true, proven: false, sameKaonaId: false },
        { id: "node_p", deviceName: "Mine", ip: "192.0.2.67", port: 18770, tagMatches: true, proven: true, sameKaonaId: true },
      ],
    });
    const asked = fx.dialogCalls.length;
    const declined = await fx.invoke("kaona-flow:clipboard-send-peer", { itemId, peerId: "node_u" });
    assert.equal(declined.ok, false);
    assert.equal(declined.canceled, true);
    assert.equal(sent.length, 0, "nothing sent without the user's OK");
    assert.equal(fx.dialogCalls.length, asked + 1);
    assert.ok(fx.dialogCalls.at(-1).detail.includes("192.0.2.66"));
    assert.equal(fx.dialogCalls.at(-1).buttons[1], "Envoyer", "dialog in the UI language");
    const proven = await fx.invoke("kaona-flow:clipboard-send-peer", { itemId, peerId: "node_p" });
    assert.equal(proven.ok, true);
    assert.equal(fx.dialogCalls.length, asked + 1, "no dialog for a proven peer");
    fx.deps.dialog.showMessageBox = async (...args) => {
      fx.dialogCalls.push(args[args.length - 1]);
      return { response: 1 };
    };
    const accepted = await fx.invoke("kaona-flow:clipboard-send-peer", { itemId, peerId: "node_u" });
    assert.equal(accepted.ok, true);
    assert.equal(sent.length, 2);
    assert.equal(sent[1][1], "192.0.2.66");
    const view = (await fx.invoke("kaona-flow:clipboard-state")).hub.peers;
    assert.deepEqual(view.map((p) => [p.id, p.ip, p.sameKaonaId]), [["node_u", "192.0.2.66", false], ["node_p", "192.0.2.67", true]]);
  } finally {
    kc.getLanHubInfo = realInfo;
    kc.sendItemToLanPeer = realSend;
    globalThis.fetch = realFetch;
    await fx.invoke("kaona-flow:clipboard-set-hub", false);
    fs.rmSync(fx.userData, { recursive: true, force: true });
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

console.log(`\n${passed}/18 passed.`);
process.exit(0);
