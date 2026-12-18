// Kaona Clipboard inside Kaona Flow (fiche 02): items between devices + share links.
//
// The clipboard store, the phone drop page and the relay come from Kaona Capture's module
// (kaona-clipboard.cjs, qr-svg.cjs, secret-store.cjs, clipboard-compat.cjs). Items between
// computers go through kaona-lan/1 (flow-lan.cjs, electron/lan/ shared with Kaona Files).
// This file adapts them to Kaona Flow:
// - settings in <userData>/kaona-clipboard.json, the sync key sealed by the OS keystore;
// - local network sharing (the phone drop page, item links, kaona-lan) is OFF until the user
//   turns it on;
// - only paired computers may send an item, and each one waits for the user's OK (refused
//   after 60 s);
// - the engine's "100% Local" mode turns off the relay (share links, phone sync), which the
//   engine's network guard cannot see from here;
// - the renderer never passes a file path or an address: files are picked in this process, and
//   an item can only be sent to a paired computer, named by its id.

const fs = require("fs");
const path = require("path");
const crypto = require("crypto");

const kaonaClipboard = require("./kaona-clipboard.cjs");
const { createFlowLan } = require("./flow-lan.cjs");
const { createSecretStore, writeFileAtomic } = require("./secret-store.cjs");
const { createClipboardCompat } = require("./clipboard-compat.cjs");

const EXPIRIES = ["24h", "7d", "30d", "forever"];
const SAFE_ITEM_ID_RE = /^[A-Za-z0-9_-]{1,80}$/;
const MAX_TEXT_CHARS = 200000;
const STRICT_LOCAL_TTL_MS = 5000;
// Picked files are always copied into the clipboard store: only these extensions take the
// module's "image" branch (thumbnail); everything else, videos included, is a plain "file".
// (The module's "video" branch keeps the original path, and deleting the item would then
// delete the user's own file: it is reserved for Kaona Capture's own recordings.)
const PICKED_IMAGE_EXTS = new Set([".png", ".jpg", ".jpeg", ".webp", ".bmp"]);

// Dialog shown when another device pushes an item (15 languages, English fallback).
const CONFIRM_I18N = {
  en: { message: "A device on your local network wants to send you an item.", device: "Device", kind: "Kind", name: "Name", size: "Size", decline: "Decline", accept: "Accept" },
  fr: { message: "Un appareil du réseau local veut vous envoyer un élément.", device: "Appareil", kind: "Type", name: "Nom", size: "Taille", decline: "Refuser", accept: "Accepter" },
  es: { message: "Un dispositivo de tu red local quiere enviarte un elemento.", device: "Dispositivo", kind: "Tipo", name: "Nombre", size: "Tamaño", decline: "Rechazar", accept: "Aceptar" },
  de: { message: "Ein Gerät in deinem lokalen Netzwerk möchte dir ein Element senden.", device: "Gerät", kind: "Art", name: "Name", size: "Größe", decline: "Ablehnen", accept: "Annehmen" },
  it: { message: "Un dispositivo della tua rete locale vuole inviarti un elemento.", device: "Dispositivo", kind: "Tipo", name: "Nome", size: "Dimensione", decline: "Rifiuta", accept: "Accetta" },
  pt: { message: "Um dispositivo da sua rede local quer enviar um item para você.", device: "Dispositivo", kind: "Tipo", name: "Nome", size: "Tamanho", decline: "Recusar", accept: "Aceitar" },
  nl: { message: "Een apparaat in je lokale netwerk wil je een item sturen.", device: "Apparaat", kind: "Soort", name: "Naam", size: "Grootte", decline: "Weigeren", accept: "Accepteren" },
  pl: { message: "Urządzenie w Twojej sieci lokalnej chce wysłać Ci element.", device: "Urządzenie", kind: "Typ", name: "Nazwa", size: "Rozmiar", decline: "Odrzuć", accept: "Akceptuj" },
  tr: { message: "Yerel ağınızdaki bir cihaz size bir öğe göndermek istiyor.", device: "Cihaz", kind: "Tür", name: "Ad", size: "Boyut", decline: "Reddet", accept: "Kabul et" },
  ru: { message: "Устройство в вашей локальной сети хочет отправить вам элемент.", device: "Устройство", kind: "Тип", name: "Имя", size: "Размер", decline: "Отклонить", accept: "Принять" },
  ar: { message: "يريد جهاز على شبكتك المحلية أن يرسل إليك عنصرًا.", device: "الجهاز", kind: "النوع", name: "الاسم", size: "الحجم", decline: "رفض", accept: "قبول" },
  sv: { message: "En enhet i ditt lokala nätverk vill skicka ett objekt till dig.", device: "Enhet", kind: "Typ", name: "Namn", size: "Storlek", decline: "Avböj", accept: "Acceptera" },
  ja: { message: "ローカルネットワーク上のデバイスがアイテムを送信しようとしています。", device: "デバイス", kind: "種類", name: "名前", size: "サイズ", decline: "拒否", accept: "受け入れる" },
  ko: { message: "로컬 네트워크의 기기가 항목을 보내려고 합니다.", device: "기기", kind: "종류", name: "이름", size: "크기", decline: "거절", accept: "수락" },
  zh: { message: "本地网络中的一台设备想向你发送一个项目。", device: "设备", kind: "类型", name: "名称", size: "大小", decline: "拒绝", accept: "接受" },
};

function confirmStrings(lang) {
  const code = String(lang || "").toLowerCase().slice(0, 2);
  return CONFIRM_I18N[code] || CONFIRM_I18N.en;
}

/** Builds the dialog options for an incoming LAN item (exported for the tests). */
function buildConfirmDialogOptions(info = {}, lang = "en", signal = undefined) {
  const s = confirmStrings(lang);
  const sizeKb = Math.max(1, Math.round((Number(info.approxBytes) || 0) / 1024));
  const from = [info.deviceName, info.remoteAddress && `(${info.remoteAddress})`]
    .filter(Boolean)
    .join(" ");
  const detail = [
    `${s.device} : ${from || "?"}`,
    `${s.kind} : ${info.kind || "?"}`,
    info.title ? `${s.name} : ${info.title}` : "",
    `${s.size} : ~${sizeKb} KB`,
  ]
    .filter(Boolean)
    .join("\n");
  return {
    type: "question",
    title: "Kaona Clipboard",
    message: s.message,
    detail,
    buttons: [s.decline, s.accept],
    defaultId: 0,
    cancelId: 0,
    noLink: true,
    signal,
  };
}

/** What the renderer may see of an item: no local paths, no internal URLs. */
function toRendererItem(item) {
  if (!item || typeof item !== "object") return null;
  return {
    id: String(item.id || ""),
    kind: item.kind,
    title: item.title,
    textPreview: typeof item.textPreview === "string" ? item.textPreview.slice(0, 600) : undefined,
    fileName: item.fileName,
    mimeType: item.mimeType,
    thumbnailDataUrl:
      typeof item.thumbnailDataUrl === "string" && item.thumbnailDataUrl.startsWith("data:image/")
        ? item.thumbnailDataUrl
        : undefined,
    shareUrl: item.shareUrl,
    cloudSynced: Boolean(item.cloudSynced),
    expiresIn: item.expiresIn,
    expiresAt: item.expiresAt,
    deviceName: item.deviceName,
    sizeBytes: Number(item.sizeBytes) || 0,
    pinned: Boolean(item.pinned),
    createdAt: item.createdAt,
    expired: kaonaClipboard.isItemExpired(item),
  };
}

/** Short fingerprint of a relay sync key: the first 8 hex digits of its SHA-256, "ABCD-1234".
 * The phones show the same one, so the user can match them. Never the key itself. */
function syncKeyFingerprint(key) {
  const k = String(key || "");
  if (!k) return "";
  const h = crypto.createHash("sha256").update(k, "utf8").digest("hex").slice(0, 8).toUpperCase();
  return `${h.slice(0, 4)}-${h.slice(4)}`;
}

/**
 * Where Kaona Flow's relay tokens come from (lot G2): its Kaona ID session lives in the engine,
 * which asks kaona-api for the token (POST /api/kaona-id/relay-token, engine/sync/clipboard_relay.py)
 * and hands back that token only, never the session. `requestEngine()` resolves to the engine's
 * answer ({ ok, json() }). The source answers as kaona-clipboard.cjs expects: { token, expiresAt },
 * null (signed out, 100% Local), or { retryLater: true } (engine or kaona-api not answering).
 * The engine not listening yet (just launched) is asked again a few seconds later, not 5 minutes:
 * `retryInMs`. A timeout or any answer of the engine (503: kaona-api refused or did not answer)
 * keeps the 5 minutes.
 */
const ENGINE_NOT_READY_RETRY_MS = 5000;

function engineRelayTokenSource({ requestEngine, isStrictLocal }) {
  return async () => {
    if (await isStrictLocal()) return null;
    let res;
    try {
      res = await requestEngine();
    } catch (err) {
      const notListening = !(err && (err.name === "TimeoutError" || err.name === "AbortError"));
      return notListening ? { retryLater: true, retryInMs: ENGINE_NOT_READY_RETRY_MS } : { retryLater: true };
    }
    if (!res || !res.ok) return { retryLater: true };
    let body;
    try {
      body = await res.json();
    } catch {
      return { retryLater: true };
    }
    if (!body || typeof body.token !== "string") return null;
    return { token: body.token, expiresAt: typeof body.expiresAt === "string" ? body.expiresAt : undefined };
  };
}

function createClipboardHub({
  app,
  ipcMain,
  dialog,
  clipboard,
  nativeImage,
  ClipboardItem,
  safeStorage,
  getParentWindow,
  getUiLanguage,
  fetchEngineSettings,
  // POST /api/kaona-id/relay-token on the engine (main.cjs); absent: shares carry the sync key alone.
  requestEngineRelayToken,
  broadcast,
  refreshMs = 10000,
  strictLocalTtlMs = STRICT_LOCAL_TTL_MS,
  // kaona-lan glue (flow-lan.cjs); the tests pass their own addresses
  createLan = createFlowLan,
  lanOptions = {},
}) {
  const userDataDir = app.getPath("userData");
  const settingsPath = path.join(userDataDir, "kaona-clipboard.json");
  const secretStore = createSecretStore({ safeStorage, isReady: () => app.isReady() });
  const clip = createClipboardCompat({ clipboard, nativeImage, ClipboardItem });

  let settings = {
    lanHubEnabled: false,
    defaultExpiry: "7d",
    syncKey: "",
  };
  let syncKeyPlain = "";
  let syncKeyLocked = false;
  let hubRunning = false;
  // Fail closed: until the engine has answered once, act as if "100% Local" were on.
  let strictLocal = { value: true, at: 0 };
  let readyPromise = null;
  let refreshTimer = null;

  function readSettingsFile() {
    try {
      const raw = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
      return raw && typeof raw === "object" ? raw : {};
    } catch {
      return {};
    }
  }

  async function saveSettings() {
    const out = { ...settings, syncKey: syncKeyLocked ? settings.syncKey : await secretStore.seal(syncKeyPlain) };
    settings.syncKey = out.syncKey;
    try {
      fs.mkdirSync(userDataDir, { recursive: true });
      writeFileAtomic(settingsPath, JSON.stringify(out, null, 2));
    } catch {}
  }

  async function loadSettings() {
    const raw = readSettingsFile();
    settings = {
      lanHubEnabled: raw.lanHubEnabled === true,
      defaultExpiry: EXPIRIES.includes(raw.defaultExpiry) ? raw.defaultExpiry : "7d",
      syncKey: typeof raw.syncKey === "string" ? raw.syncKey : "",
    };
    const opened = await secretStore.open(settings.syncKey);
    if (opened.locked) {
      // Sealed but unreadable now (keystore refused): keep it, never regenerate over it.
      syncKeyLocked = true;
      syncKeyPlain = "";
      return;
    }
    syncKeyLocked = false;
    syncKeyPlain = opened.value;
    if (!syncKeyPlain || syncKeyPlain.length < 16) {
      syncKeyPlain = crypto.randomBytes(16).toString("hex");
      await saveSettings();
    } else if (!secretStore.isSealed(settings.syncKey) || opened.shouldReEncrypt) {
      await saveSettings(); // migrate a plaintext key once sealing is possible
    }
  }

  async function isStrictLocal(force = false) {
    if (!force && Date.now() - strictLocal.at < strictLocalTtlMs) return strictLocal.value;
    try {
      const s = await fetchEngineSettings();
      strictLocal = { value: Boolean(s && s.strict_local_only), at: Date.now() };
    } catch {
      // Engine not answering: keep the last known value (true before the first answer).
      strictLocal = { value: strictLocal.value, at: Date.now() };
    }
    return strictLocal.value;
  }

  async function buildDeps() {
    const strict = await isStrictLocal();
    return {
      appDataDir: userDataDir,
      clipboard: clip,
      nativeImage,
      // Kaona ID lives in the engine here: the relay gets the sync key and the engine's relay token
      // (engineRelayTokenSource), never a Kaona ID session.
      kaonaId: undefined,
      // 100% Local: no sync key means no relay upload, no relay polling, no phone pairing link.
      syncKey: strict ? "" : syncKeyPlain,
    };
  }

  /** An item from a paired computer: the person decides (refused after 60 s by flow-lan.cjs). */
  async function confirmIncomingLanItem(info = {}) {
    try {
      const parent = getParentWindow();
      const opts = buildConfirmDialogOptions(info, getUiLanguage(), info.signal);
      const { response } = parent ? await dialog.showMessageBox(parent, opts) : await dialog.showMessageBox(opts);
      return response === 1;
    } catch {
      return false;
    }
  }

  /** Accepted items enter the store like the ones made here (100% Local: no relay copy). */
  async function addReceivedItems({ files, text, peer }) {
    const deps = await buildDeps();
    const deviceName = String((peer && peer.nickname) || "").slice(0, 64) || undefined;
    const added = [];
    if (typeof text === "string") {
      const res = await kaonaClipboard.addClipboardItem({ kind: "text", text, expiresIn: settings.defaultExpiry, copyLink: false, deviceName }, deps);
      if (res?.ok) added.push(res.item);
    }
    for (const filePath of files || []) {
      try {
        const kind = PICKED_IMAGE_EXTS.has(path.extname(filePath).toLowerCase()) ? "image" : "file";
        const res = await kaonaClipboard.addClipboardItem({ filePath, kind, expiresIn: settings.defaultExpiry, copyLink: false, deviceName }, deps);
        if (res?.ok) added.push(res.item);
      } catch {}
    }
    if (!added.length) return;
    notifyUpdated();
    notifyReceived(added[0], added.length);
  }

  const lan = createLan({
    app,
    dialog,
    clipboard,
    safeStorage,
    getParentWindow,
    getUiLanguage,
    confirmIncoming: confirmIncomingLanItem,
    onReceived: addReceivedItems,
    ...lanOptions,
  });

  function listItems() {
    return kaonaClipboard.loadItems(userDataDir).map(toRendererItem).filter(Boolean);
  }

  function notifyUpdated() {
    try {
      broadcast("kaona-flow:clipboard-updated", listItems());
    } catch {}
  }

  /** A clip that came from another device (LAN hub, relay): the dashboard's toast and counter. */
  function notifyReceived(item, count = 1) {
    try {
      broadcast("kaona-flow:clipboard-received", {
        count: Math.max(1, Number(count) || 1),
        deviceName: item && item.deviceName ? String(item.deviceName).slice(0, 64) : "",
      });
    } catch {}
  }

  /** Pushes fresh deps (100% Local, sync key, name broadcast) to the running hub, whose relay
   * polling and LAN receptions use them, whether or not the Clipboard tab is open. */
  async function refreshHubDeps() {
    if (!hubRunning) return;
    try {
      kaonaClipboard.getLanHubInfo(await buildDeps());
    } catch {}
  }

  async function startHub() {
    if (hubRunning) return;
    kaonaClipboard.startLanHub(await buildDeps(), (item) => {
      notifyUpdated();
      notifyReceived(item);
    });
    hubRunning = true;
    if (!refreshTimer) refreshTimer = setInterval(refreshHubDeps, refreshMs);
    await lan.start().catch(() => {});
  }

  async function stopHub() {
    if (refreshTimer) {
      clearInterval(refreshTimer);
      refreshTimer = null;
    }
    await lan.stop().catch(() => {});
    if (!hubRunning) return;
    kaonaClipboard.stopLanHub();
    hubRunning = false;
  }

  /** Copies an item's link only when something serves it: the relay, or the running LAN hub. */
  async function copyLinkIfLive(item) {
    if (!item || !item.shareUrl || kaonaClipboard.isItemExpired(item)) return false;
    if (!item.cloudSynced && !hubRunning) return false;
    try {
      return (await clip.writeText(String(item.shareUrl))) !== false;
    } catch {
      return false;
    }
  }

  async function getState() {
    const strict = await isStrictLocal();
    let hub = null;
    if (hubRunning) {
      // Also refreshes the deps the running hub uses (strict mode, sync key, name broadcast).
      const info = kaonaClipboard.getLanHubInfo(await buildDeps());
      hub = {
        lanIp: info.lanIp,
        lanPort: info.lanPort,
        dropUrl: info.dropUrl,
        qrSvg: info.qrSvg,
        iphoneHubUrl: strict ? "" : info.iphoneHubUrl,
        iphoneQrSvg: strict ? "" : info.iphoneQrSvg,
      };
    }
    const devices = await lan.status();
    return {
      ok: true,
      lanHubEnabled: settings.lanHubEnabled,
      hubRunning,
      devices: {
        listening: devices.listening,
        addresses: devices.addresses,
        shortId: devices.shortId,
        persistent: devices.persistent,
        pairing: devices.pairing
          ? {
              mode: devices.pairing.mode,
              expiresAt: devices.pairing.expiresAt,
              qrSvg: devices.pairing.uri ? kaonaClipboard.getQrForUrl(devices.pairing.uri).svg : "",
            }
          : null,
        peers: devices.peers,
      },
      defaultExpiry: settings.defaultExpiry,
      strictLocal: strict,
      syncKeyLocked,
      syncKeyFingerprint: syncKeyLocked ? "" : syncKeyFingerprint(syncKeyPlain),
      hub,
      items: listItems(),
    };
  }

  const isId = (v) => typeof v === "string" && SAFE_ITEM_ID_RE.test(v);

  function register() {
    // Handlers exist from the start; each one waits until the settings are loaded.
    const handle = (channel, fn) =>
      ipcMain.handle(channel, async (...args) => {
        await readyPromise;
        return fn(...args);
      });
    handle("kaona-flow:clipboard-state", () => getState());

    handle("kaona-flow:clipboard-set-hub", async (_e, enabled) => {
      settings.lanHubEnabled = enabled === true;
      await saveSettings();
      if (settings.lanHubEnabled) await startHub();
      else await stopHub();
      return getState();
    });

    handle("kaona-flow:clipboard-set-expiry", async (_e, expiry) => {
      if (EXPIRIES.includes(expiry)) {
        settings.defaultExpiry = expiry;
        await saveSettings();
      }
      return getState();
    });

    handle("kaona-flow:clipboard-add-text", async (_e, text) => {
      const clean = typeof text === "string" ? text.trim().slice(0, MAX_TEXT_CHARS) : "";
      if (!clean) return { ok: false, error: "empty" };
      const res = await kaonaClipboard.addClipboardItem(
        { kind: "text", text: clean, expiresIn: settings.defaultExpiry, copyLink: false },
        await buildDeps()
      );
      const copied = await copyLinkIfLive(res?.item);
      notifyUpdated();
      return { ok: Boolean(res?.ok), copied, item: toRendererItem(res?.item) };
    });

    // Files are chosen here, in the main process: the renderer never names a path.
    handle("kaona-flow:clipboard-add-files", async () => {
      const parent = getParentWindow();
      const pick = parent
        ? await dialog.showOpenDialog(parent, { properties: ["openFile", "multiSelections"] })
        : await dialog.showOpenDialog({ properties: ["openFile", "multiSelections"] });
      if (pick.canceled || !pick.filePaths?.length) return { ok: false, canceled: true };
      const deps = await buildDeps();
      let added = 0;
      let copied = false;
      const files = pick.filePaths.slice(0, 20);
      for (const filePath of files) {
        try {
          const kind = PICKED_IMAGE_EXTS.has(path.extname(filePath).toLowerCase()) ? "image" : "file";
          const res = await kaonaClipboard.addClipboardItem(
            { filePath, kind, expiresIn: settings.defaultExpiry, copyLink: false },
            deps
          );
          if (res?.ok) {
            added += 1;
            if (files.length === 1) copied = await copyLinkIfLive(res.item);
          }
        } catch {}
      }
      notifyUpdated();
      return { ok: added > 0, added, copied };
    });

    handle("kaona-flow:clipboard-dump-os", async () => {
      const res = await kaonaClipboard.dumpCurrentOsClipboard(await buildDeps());
      notifyUpdated();
      return { ok: Boolean(res?.ok), empty: Boolean(res?.empty) };
    });

    handle("kaona-flow:clipboard-delete", async (_e, id) => {
      if (!isId(id)) return { ok: false };
      // deleteClipboardItem also removes the relay copy when a sync key is known.
      kaonaClipboard.getLanHubInfo(await buildDeps());
      kaonaClipboard.deleteClipboardItem(id, userDataDir);
      notifyUpdated();
      return { ok: true };
    });

    handle("kaona-flow:clipboard-toggle-pin", (_e, id) => {
      if (!isId(id)) return { ok: false };
      kaonaClipboard.togglePinClipboardItem(id, userDataDir);
      notifyUpdated();
      return { ok: true };
    });

    handle("kaona-flow:clipboard-copy-link", async (_e, id) => {
      if (!isId(id)) return { ok: false };
      const item = kaonaClipboard.loadItems(userDataDir).find((x) => x.id === id);
      return { ok: await copyLinkIfLive(item) };
    });

    // Only a paired computer, named by its id; the item is read here, never named by the renderer.
    handle("kaona-flow:clipboard-send-peer", async (_e, payload = {}) => {
      const itemId = payload && payload.itemId;
      if (!hubRunning || !isId(itemId)) return { ok: false, error: "hub-off" };
      const item = kaonaClipboard.loadItems(userDataDir).find((x) => x.id === itemId);
      if (!item || kaonaClipboard.isItemExpired(item)) return { ok: false, error: "missing" };
      // a text item travels as text: its whole text is in its file of the store
      let what = null;
      if (item.kind === "text") {
        let text = typeof item.textPreview === "string" ? item.textPreview : "";
        try {
          if (item.filePath && fs.statSync(item.filePath).size <= MAX_TEXT_CHARS * 4) text = fs.readFileSync(item.filePath, "utf8").slice(0, MAX_TEXT_CHARS);
        } catch {}
        if (text) what = { text };
      } else if (item.filePath && fs.existsSync(item.filePath)) {
        what = { filePath: item.filePath };
      }
      if (!what) return { ok: false, error: "missing" };
      return lan.sendItem(String(payload.peerId || ""), what);
    });

    const lanCall = (fn) => async (...args) => {
      try {
        return await fn(...args);
      } catch (err) {
        return { ok: false, error: String((err && (err.code || err.message)) || err).slice(0, 80) };
      }
    };
    handle("kaona-flow:clipboard-pair-start", lanCall((_e, mode) => lan.pairStart(mode === "code" ? "code" : "qr")));
    handle("kaona-flow:clipboard-pair-cancel", lanCall(() => lan.pairCancel()));
    handle("kaona-flow:clipboard-pair-copy", lanCall(() => lan.pairCopy()));
    handle("kaona-flow:clipboard-pair-link", lanCall((_e, uri) => lan.pairWithUri(String(uri || "").slice(0, 1024))));
    handle("kaona-flow:clipboard-pair-code", lanCall((_e, address) => lan.pairWithCode(String(address || "").slice(0, 64))));
    handle("kaona-flow:clipboard-remove-device", lanCall((_e, peerId) => lan.revoke(String(peerId || "").slice(0, 128))));

    // Kaona ID signed out or another account (seen by the dashboard, src/adminMode.ts): the relay
    // token kept here belongs to the old account and is dropped. No argument: nothing about the account.
    handle("kaona-flow:clipboard-relay-token-reset", async () => {
      resetRelayTokenSource();
      return { ok: true };
    });

    // A new 128-bit relay key, sealed like the first one. The relay has no
    // endpoint to revoke the old key (kaona-clipboard.cjs only knows share, items and DELETE
    // items/<slug>): this computer stops using it at once, and each phone must scan the new QR.
    // The Kaona ID token is never involved (deps.kaonaId stays undefined).
    handle("kaona-flow:clipboard-regenerate-key", async () => {
      if (syncKeyLocked) return { ...(await getState()), ok: false, error: "locked" };
      syncKeyPlain = crypto.randomBytes(16).toString("hex");
      await saveSettings();
      await refreshHubDeps();
      const state = await getState();
      const pairingUrl = kaonaClipboard.PUBLIC_SHARE_DOMAIN
        ? `${kaonaClipboard.PUBLIC_SHARE_DOMAIN}/clip#key=${encodeURIComponent(syncKeyPlain)}`
        : "";
      return {
        ...state,
        ok: true,
        // The new pairing link as a QR code only. None in 100% Local mode (no relay pairing).
        pairingQrSvg: state.strictLocal ? "" : kaonaClipboard.getQrForUrl(pairingUrl).svg,
      };
    });

    handle("kaona-flow:clipboard-sync-cloud", async () => {
      if (await isStrictLocal(true)) return { ok: false, strictLocal: true };
      const res = await kaonaClipboard.syncCloudItems(await buildDeps());
      if (res?.ok && res.importedCount > 0) {
        notifyUpdated();
        notifyReceived(null, res.importedCount);
      }
      return { ok: Boolean(res?.ok), importedCount: res?.importedCount || 0 };
    });
  }

  // Sets the engine as the source of relay tokens again, which empties the token kept in memory.
  function resetRelayTokenSource() {
    if (typeof requestEngineRelayToken !== "function") return;
    kaonaClipboard.setRelayTokenSource(engineRelayTokenSource({ requestEngine: requestEngineRelayToken, isStrictLocal }));
  }

  async function init() {
    resetRelayTokenSource();
    readyPromise = loadSettings().catch(() => {});
    register();
    await readyPromise;
    if (settings.lanHubEnabled) {
      try {
        await startHub();
      } catch {}
    }
  }

  async function shutdown() {
    await stopHub();
    await lan.shutdown().catch(() => {});
  }

  return { init, stop: stopHub, shutdown, getState, confirmIncomingLanItem };
}

module.exports = {
  createClipboardHub,
  engineRelayTokenSource,
  buildConfirmDialogOptions,
  toRendererItem,
  syncKeyFingerprint,
  CONFIRM_I18N,
};
