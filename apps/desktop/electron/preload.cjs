const { contextBridge, ipcRenderer, webUtils } = require("electron");

contextBridge.exposeInMainWorld("kaonaElectron", {
  // Local token of the engine, read by the main process from the profile.
  getEngineToken: () => ipcRenderer.sendSync("engine-token"),
  getPathForFile: (file) => {
    try {
      if (webUtils && typeof webUtils.getPathForFile === "function") {
        return webUtils.getPathForFile(file) || "";
      }
      return (file && file.path) || "";
    } catch {
      return "";
    }
  },
  getSystemLocale: () => ipcRenderer.sendSync("get-system-locale"),
  setUiLanguage: (lang) => ipcRenderer.send("set-ui-language", lang),
  setDictationLanguage: (lang) => ipcRenderer.send("set-dictation-language", lang),
  setPillIgnoreMouse: (ignore) => ipcRenderer.send("pill-set-ignore-mouse", ignore),
  setPillActiveOverlay: (active) => ipcRenderer.send("pill-set-active-overlay", active),
  setPillFocusable: (focusable) => ipcRenderer.send("pill-set-focusable", focusable),
  setPillCaptureProtection: (hide) => ipcRenderer.send("pill-set-capture-protection", Boolean(hide)),
  setPillHitRects: (rects) => ipcRenderer.send("pill-set-hit-rects", rects),
  startPillDrag: () => ipcRenderer.send("pill-drag-start"),
  endPillDrag: (save = true) => ipcRenderer.send("pill-drag-end", { save: Boolean(save) }),
  setPillAnchor: (anchor) => ipcRenderer.send("pill-set-anchor", anchor),
  resetPillPosition: () => ipcRenderer.send("pill-move-by", { dx: 0, dy: 0, fromEngine: false, reset: true }),
  openDashboard: () => ipcRenderer.send("open-dashboard"),
  minimizeDashboard: () => ipcRenderer.send("dashboard-minimize"),
  maximizeDashboard: () => ipcRenderer.send("dashboard-maximize"),
  closeDashboard: () => ipcRenderer.send("dashboard-close"),
  // Resize handles drawn by the page (the Windows window is transparent).
  resizeDashboardBegin: (edge, x, y) => ipcRenderer.send("dashboard-resize-begin", edge, x, y),
  resizeDashboardMove: (x, y) => ipcRenderer.send("dashboard-resize-move", x, y),
  resizeDashboardEnd: () => ipcRenderer.send("dashboard-resize-end"),
  onDashboardMaximized: (cb) => {
    const handler = (_e, maximized) => cb(Boolean(maximized));
    ipcRenderer.on("dashboard-maximized", handler);
    return () => ipcRenderer.removeListener("dashboard-maximized", handler);
  },
  quitApp: () => ipcRenderer.send("quit-app"),
  movePillBy: (dx, dy, fromEngine = false, x = undefined, y = undefined, reset = false) =>
    ipcRenderer.send("pill-move-by", { dx, dy, fromEngine, x, y, reset }),
  openExternal: (url) => ipcRenderer.send("open-external", url),
  checkMacUpdate: () => ipcRenderer.invoke("mac-check-update"),
  // macOS: mac-updater.cjs found a newer version ({ version }).
  onUpdateAvailable: (cb) => {
    const handler = (_e, info) => cb(info);
    ipcRenderer.on("kaona-flow:update-available", handler);
    return () => ipcRenderer.removeListener("kaona-flow:update-available", handler);
  },
  // Settings > Startup & System Tray (electron/window-prefs.cjs).
  windowPrefs: {
    get: () => ipcRenderer.invoke("kaona-flow:window-prefs-get"),
    set: (patch) => ipcRenderer.invoke("kaona-flow:window-prefs-set", patch),
  },
  // Global shortcuts added to an action (electron/app-shortcuts.cjs) and the other-dictation-app check.
  appShortcuts: {
    sync: (list) => ipcRenderer.invoke("kaona-flow:app-shortcuts-sync", list),
    onFire: (cb) => {
      const handler = (_e, id) => cb(String(id));
      ipcRenderer.on("kaona-flow:app-shortcut", handler);
      return () => ipcRenderer.removeListener("kaona-flow:app-shortcut", handler);
    },
  },
  isWisprFlowRunning: () => ipcRenderer.invoke("kaona-flow:wispr-flow-running"),
  // Microsoft Store (MSIX) build: updates come from the Store, not from kaona-api.
  windowsStore: (() => {
    try {
      return ipcRenderer.sendSync("kaona-flow:platform-info-sync")?.windowsStore === true;
    } catch (_) {
      return false;
    }
  })(),
  engineSetup: {
    getState: () => ipcRenderer.invoke("engine-setup-state"),
    start: () => ipcRenderer.invoke("engine-setup-start"),
  },
  setVisionActive: (active) => ipcRenderer.send("vision-set-active", active),
  resizeVisionBy: (dw, dh) => ipcRenderer.send("vision-resize-by", { dw, dh }),
  toggleVisionLock: () => ipcRenderer.send("vision-toggle-lock"),
  onVisionState: (cb) => {
    const handler = (_e, data) => cb(data);
    ipcRenderer.on("vision-state", handler);
    return () => ipcRenderer.removeListener("vision-state", handler);
  },
  // Kaona Clipboard (LAN transfer + share links). No file path or peer address crosses here:
  // files are picked by the main process, peers are chosen by their discovery id.
  clipboard: {
    getState: () => ipcRenderer.invoke("kaona-flow:clipboard-state"),
    setHubEnabled: (enabled) => ipcRenderer.invoke("kaona-flow:clipboard-set-hub", Boolean(enabled)),
    setExpiry: (expiry) => ipcRenderer.invoke("kaona-flow:clipboard-set-expiry", String(expiry || "")),
    addText: (text) => ipcRenderer.invoke("kaona-flow:clipboard-add-text", String(text || "")),
    addFiles: () => ipcRenderer.invoke("kaona-flow:clipboard-add-files"),
    pasteFromOs: () => ipcRenderer.invoke("kaona-flow:clipboard-dump-os"),
    deleteItem: (id) => ipcRenderer.invoke("kaona-flow:clipboard-delete", String(id || "")),
    togglePin: (id) => ipcRenderer.invoke("kaona-flow:clipboard-toggle-pin", String(id || "")),
    copyLink: (id) => ipcRenderer.invoke("kaona-flow:clipboard-copy-link", String(id || "")),
    sendToPeer: (itemId, peerId) =>
      ipcRenderer.invoke("kaona-flow:clipboard-send-peer", { itemId: String(itemId || ""), peerId: String(peerId || "") }),
    syncCloud: () => ipcRenderer.invoke("kaona-flow:clipboard-sync-cloud"),
    // Pairing with another computer (kaona-lan): the decisions are native dialogs of the main process.
    pairStart: (mode) => ipcRenderer.invoke("kaona-flow:clipboard-pair-start", mode === "code" ? "code" : "qr"),
    pairCancel: () => ipcRenderer.invoke("kaona-flow:clipboard-pair-cancel"),
    pairCopy: () => ipcRenderer.invoke("kaona-flow:clipboard-pair-copy"),
    pairWithLink: (uri) => ipcRenderer.invoke("kaona-flow:clipboard-pair-link", String(uri || "")),
    pairWithCode: (address) => ipcRenderer.invoke("kaona-flow:clipboard-pair-code", String(address || "")),
    removeDevice: (peerId) => ipcRenderer.invoke("kaona-flow:clipboard-remove-device", String(peerId || "")),
    // New relay key; the answer carries the new pairing QR code.
    regenerateKey: () => ipcRenderer.invoke("kaona-flow:clipboard-regenerate-key"),
    // Kaona ID signed out or another account: the relay token kept by the main process is dropped.
    resetRelayToken: () => ipcRenderer.invoke("kaona-flow:clipboard-relay-token-reset"),
    onUpdated: (cb) => {
      const handler = (_e, items) => cb(items);
      ipcRenderer.on("kaona-flow:clipboard-updated", handler);
      return () => ipcRenderer.removeListener("kaona-flow:clipboard-updated", handler);
    },
    // Clips from another device only (LAN hub, relay): { count, deviceName }.
    onReceived: (cb) => {
      const handler = (_e, info) => cb(info);
      ipcRenderer.on("kaona-flow:clipboard-received", handler);
      return () => ipcRenderer.removeListener("kaona-flow:clipboard-received", handler);
    },
  },
});
