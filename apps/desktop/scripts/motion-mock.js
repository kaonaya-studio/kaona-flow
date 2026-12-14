/* Kaona Flow: stand-ins for the local engine (http://127.0.0.1:18765) and the Electron bridge
   (window.kaonaElectron), so verify-motion-flow.mjs can drive the built dashboard (dist/) in a
   headless Chrome. Test data only: nothing leaves the page. Loaded before the app's bundle. */
(() => {
  const now = Date.now();
  const mock = (window.__kfMock = { calls: [], deleted: [], received: [] });
  const history = [
    { id: "h1", polished_text: "Kaona Flow types this dictation at the cursor.", raw_text: "", timestamp_ms: now - 60000 },
    { id: "h2", polished_text: "Meeting notes for the Kaona suite review.", raw_text: "", timestamp_ms: now - 120000 },
    { id: "h3", polished_text: "Reminder to call the studio tomorrow morning.", raw_text: "", timestamp_ms: now - 180000 },
  ].map((h) => Object.assign({ created_at: "", mode: "dictation", pipeline_mode: "", llm_provider: "", llm_model: "", app_name: "Code", app_exe: "", window_title: "", style_id: "" }, h));
  const lists = {
    "/api/dictionary": [
      { id: "d1", word: "Kaona", replacement: "", category: "kaona", frequency_used: 3 },
      { id: "d2", word: "Kaonaya", replacement: "", category: "kaona", frequency_used: 1 },
      { id: "d3", word: "Uppwind", replacement: "", category: "uppwind", frequency_used: 0 },
    ],
    "/api/snippets": [
      { id: "s1", trigger_phrase: "my signature", expansion: "Kaona Flow test" },
      { id: "s2", trigger_phrase: "my address", expansion: "1 test street" },
    ],
    "/api/notes": [
      { id: "n1", title: "First note", content: "Kaona Kit 1.2.0" },
      { id: "n2", title: "Second note", content: "Undo bar" },
    ],
  };
  const settings = { open_at_login: false, start_minimized: true, ui_language: "en" };
  function body(method, path, search) {
    if (path === "/api/history") {
      const q = (search.get("search") || "").toLowerCase();
      return q ? history.filter((h) => h.polished_text.toLowerCase().includes(q)) : history;
    }
    if (lists[path]) return lists[path];
    if (path === "/api/settings") {
      return settings;
    }
    if (path === "/api/status") return { state: "idle", mode: "dictation", engine_pid: 1, audio: {} };
    if (path === "/api/version") return { version: "2.6.1", up_to_date: true };
    if (method !== "GET") return { ok: true };
    const last = path.split("/").pop() || "";
    return /s$/.test(last) && !/status|settings|stats/.test(last) ? [] : {};
  }
  const realFetch = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const url = new URL(typeof input === "string" ? input : input.url, location.href);
    if (url.host !== "127.0.0.1:18765") return realFetch(input, init);
    const method = ((init && init.method) || "GET").toUpperCase();
    mock.calls.push(method + " " + url.pathname);
    if (method === "DELETE") {
      mock.deleted.push(url.pathname);
      const id = url.pathname.split("/").pop();
      const base = url.pathname.slice(0, url.pathname.lastIndexOf("/"));
      if (base === "/api/history") history.splice(0, history.length, ...history.filter((h) => h.id !== id));
      else if (lists[base]) lists[base] = lists[base].filter((x) => x.id !== id);
    }
    if (method === "PUT" && url.pathname === "/api/settings" && init && init.body) {
      try { Object.assign(settings, JSON.parse(init.body)); } catch (e) { /* not JSON */ }
    }
    return new Response(JSON.stringify(body(method, url.pathname, url.searchParams)), { status: 200, headers: { "Content-Type": "application/json" } });
  };
  class FakeSocket extends EventTarget {
    constructor() { super(); this.readyState = 0; setTimeout(() => { this.readyState = 1; this.dispatchEvent(new Event("open")); if (this.onopen) this.onopen(new Event("open")); }, 0); }
    send() {}
    close() { this.readyState = 3; }
  }
  window.WebSocket = FakeSocket;
  Object.defineProperty(Navigator.prototype, "clipboard", { configurable: true, get: () => ({ writeText: async () => {}, readText: async () => "" }) });

  const clip = {
    items: [
      { id: "c1", kind: "text", title: "Kaona link from the phone", cloudSynced: true, deviceName: "iPhone", sizeBytes: 120, pinned: false, expired: false },
      { id: "c2", kind: "text", title: "Shopping list", cloudSynced: true, deviceName: "PC", sizeBytes: 80, pinned: false, expired: false },
      { id: "c3", kind: "file", title: "studio-plan.pdf", fileName: "studio-plan.pdf", cloudSynced: true, deviceName: "PC", sizeBytes: 4096, pinned: true, expired: false },
    ],
    upd: [],
    rec: [],
  };
  const st = () => ({ ok: true, lanHubEnabled: true, hubRunning: true, broadcastDeviceName: false, defaultExpiry: "7d", strictLocal: false, syncKeyLocked: false,
    hub: { lanIp: "192.0.2.10", lanPort: 18770, peers: [{ id: "p1", deviceName: "iPhone", platform: "ios", sameKaonaId: true }], qrSvg: "", iphoneQrSvg: "" },
    items: clip.items.map((x) => Object.assign({}, x)) });
  const later = (v, ms = 300) => new Promise((r) => setTimeout(() => r(v), ms));
  const noop = () => () => {};
  mock.receive = (deviceName = "iPhone") => clip.rec.forEach((cb) => cb({ count: 1, deviceName }));
  const bridge = {
    windowsStore: false,
    getEngineToken: () => "test",
    engineSetup: { getState: async () => "ready", start: async () => "ready" },
    clipboard: {
      getState: async () => st(),
      setHubEnabled: async () => st(),
      setBroadcastName: async () => st(),
      setExpiry: async () => st(),
      addText: async () => ({ ok: true }),
      addFiles: async () => ({ ok: true }),
      pasteFromOs: async () => ({ ok: true }),
      deleteItem: async (id) => { mock.deleted.push("clip:" + id); clip.items = clip.items.filter((x) => x.id !== id); return { ok: true }; },
      togglePin: async (id) => { const it = clip.items.find((x) => x.id === id); if (it) it.pinned = !it.pinned; return { ok: true }; },
      copyLink: () => later({ ok: true }),
      sendToPeer: () => later({ ok: true }, 500),
      syncCloud: async () => ({ ok: true, importedCount: 0 }),
      onUpdated: (cb) => { clip.upd.push(cb); return () => {}; },
      onReceived: (cb) => { clip.rec.push(cb); return () => {}; },
    },
  };
  window.kaonaElectron = new Proxy(bridge, { get: (o, k) => (k in o ? o[k] : noop) });
  try { localStorage.setItem("kaona:locale", "en"); localStorage.setItem("kaona_ui_language", "en"); } catch (e) { /* private */ }
})();
