// Kaona Flow's glue for kaona-lan/1 (electron/lan/, shared with Kaona Files): the clipboard items
// sent from one computer to another.
//
// - Nothing listens until the person turns local network sharing on in the Clipboard tab; then the
//   node listens on the private addresses only (random port) and announces itself by mDNS with a
//   random name and no identifier, until it is turned off.
// - Only paired devices may send: a pairing is confirmed on both devices (same code shown), and
//   every connection proves its key (TLS 1.3, both sides pinned).
// - Every item from a paired device waits for the person's OK (refused after 60 s); it is received
//   into a private folder of this app, handed to the clipboard store, and the folder is removed.
// - Text items travel as one small .txt file and become text items again on arrival.
// - Everything a person decides goes through native dialogs of the main process.

const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { LanNode } = require("./lan/node.cjs");
const { loadIdentity, PeerStore } = require("./lan/store.cjs");
const { deviceIdShort } = require("./lan/x509.cjs");
const { parseAddress } = require("./lan/pairing.cjs");
const { displaySafe } = require("./lan/paths.cjs");
const mdns = require("./lan/mdns.cjs");
const lanInterfaces = require("./lan/interfaces.cjs");

const PLATFORM = { win32: "windows", darwin: "macos", linux: "linux" }[process.platform] || "unknown";
// a received set: at most this many files, no folders
const MAX_FILES = 20;
const MAX_TEXT_CHARS = 200000;
const TEXT_FILE_NAME = "note.txt";
// the mDNS record is renewed while sharing stays on
const ADVERTISE_MS = 6 * 60 * 60 * 1000;
const CONSENT_MS = 60 * 1000;

// Pairing and revocation dialogs (15 languages, English fallback).
const PAIR_I18N = {
  en: { title: "Pair device {id}?", code: "Code", checkCode: "Pair only if the other device shows the same code, and confirm there too.", after: "A paired device can send you items; each one waits for your OK.", refuse: "Decline", pair: "Pair", revoke: "Remove “{name}”?", revokeDetail: "Its connections are cut. It must be paired again to send you items.", cancel: "Cancel", remove: "Remove", device: "Device" },
  fr: { title: "Appairer l'appareil {id} ?", code: "Code", checkCode: "N'appaire que si l'autre appareil affiche le même code, et confirme aussi là-bas.", after: "Un appareil appairé pourra t'envoyer des éléments ; chacun attend ton accord.", refuse: "Refuser", pair: "Appairer", revoke: "Retirer « {name} » ?", revokeDetail: "Ses connexions sont coupées. Il faudra l'appairer de nouveau pour qu'il t'envoie des éléments.", cancel: "Annuler", remove: "Retirer", device: "Appareil" },
  es: { title: "¿Vincular el dispositivo {id}?", code: "Código", checkCode: "Vincula solo si el otro dispositivo muestra el mismo código, y confirma también allí.", after: "Un dispositivo vinculado podrá enviarte elementos; cada uno espera tu aprobación.", refuse: "Rechazar", pair: "Vincular", revoke: "¿Quitar «{name}»?", revokeDetail: "Se cortan sus conexiones. Habrá que vincularlo de nuevo para que te envíe elementos.", cancel: "Cancelar", remove: "Quitar", device: "Dispositivo" },
  de: { title: "Gerät {id} koppeln?", code: "Code", checkCode: "Nur koppeln, wenn das andere Gerät denselben Code zeigt, und dort ebenfalls bestätigen.", after: "Ein gekoppeltes Gerät kann dir Elemente senden; jedes wartet auf deine Zustimmung.", refuse: "Ablehnen", pair: "Koppeln", revoke: "„{name}“ entfernen?", revokeDetail: "Seine Verbindungen werden getrennt. Es muss erneut gekoppelt werden, um dir Elemente zu senden.", cancel: "Abbrechen", remove: "Entfernen", device: "Gerät" },
  it: { title: "Associare il dispositivo {id}?", code: "Codice", checkCode: "Associa solo se l'altro dispositivo mostra lo stesso codice, e conferma anche lì.", after: "Un dispositivo associato potrà inviarti elementi; ognuno attende la tua approvazione.", refuse: "Rifiuta", pair: "Associa", revoke: "Rimuovere «{name}»?", revokeDetail: "Le sue connessioni vengono chiuse. Dovrà essere associato di nuovo per inviarti elementi.", cancel: "Annulla", remove: "Rimuovi", device: "Dispositivo" },
  pt: { title: "Emparelhar o dispositivo {id}?", code: "Código", checkCode: "Emparelhe só se o outro dispositivo mostrar o mesmo código, e confirme também lá.", after: "Um dispositivo emparelhado poderá enviar itens para você; cada um aguarda sua aprovação.", refuse: "Recusar", pair: "Emparelhar", revoke: "Remover “{name}”?", revokeDetail: "As conexões dele são cortadas. Será preciso emparelhá-lo de novo para que envie itens.", cancel: "Cancelar", remove: "Remover", device: "Dispositivo" },
  nl: { title: "Apparaat {id} koppelen?", code: "Code", checkCode: "Koppel alleen als het andere apparaat dezelfde code toont, en bevestig daar ook.", after: "Een gekoppeld apparaat kan je items sturen; elk item wacht op je akkoord.", refuse: "Weigeren", pair: "Koppelen", revoke: "„{name}” verwijderen?", revokeDetail: "De verbindingen worden verbroken. Het moet opnieuw gekoppeld worden om je items te sturen.", cancel: "Annuleren", remove: "Verwijderen", device: "Apparaat" },
  pl: { title: "Sparować urządzenie {id}?", code: "Kod", checkCode: "Paruj tylko, jeśli drugie urządzenie pokazuje ten sam kod, i potwierdź także tam.", after: "Sparowane urządzenie będzie mogło wysyłać Ci elementy; każdy czeka na Twoją zgodę.", refuse: "Odrzuć", pair: "Sparuj", revoke: "Usunąć „{name}”?", revokeDetail: "Jego połączenia zostaną zerwane. Trzeba będzie sparować je ponownie, aby wysyłało Ci elementy.", cancel: "Anuluj", remove: "Usuń", device: "Urządzenie" },
  tr: { title: "{id} cihazı eşleştirilsin mi?", code: "Kod", checkCode: "Yalnızca diğer cihaz aynı kodu gösteriyorsa eşleştir ve orada da onayla.", after: "Eşleştirilmiş bir cihaz sana öğe gönderebilir; her biri onayını bekler.", refuse: "Reddet", pair: "Eşleştir", revoke: "“{name}” kaldırılsın mı?", revokeDetail: "Bağlantıları kesilir. Sana öğe göndermesi için yeniden eşleştirilmesi gerekir.", cancel: "İptal", remove: "Kaldır", device: "Cihaz" },
  ru: { title: "Связать устройство {id}?", code: "Код", checkCode: "Связывайте, только если другое устройство показывает тот же код, и подтвердите там тоже.", after: "Связанное устройство сможет отправлять вам элементы; каждый ждёт вашего согласия.", refuse: "Отклонить", pair: "Связать", revoke: "Удалить «{name}»?", revokeDetail: "Его соединения будут разорваны. Чтобы оно снова могло отправлять вам элементы, его нужно связать заново.", cancel: "Отмена", remove: "Удалить", device: "Устройство" },
  ar: { title: "هل تريد إقران الجهاز {id}؟", code: "الرمز", checkCode: "لا تُقرن إلا إذا عرض الجهاز الآخر الرمز نفسه، وأكِّد هناك أيضًا.", after: "سيتمكن الجهاز المقترن من إرسال عناصر إليك؛ كل عنصر ينتظر موافقتك.", refuse: "رفض", pair: "إقران", revoke: "هل تريد إزالة «{name}»؟", revokeDetail: "ستُقطع اتصالاته. يجب إقرانه من جديد ليرسل إليك عناصر.", cancel: "إلغاء", remove: "إزالة", device: "الجهاز" },
  sv: { title: "Para ihop enheten {id}?", code: "Kod", checkCode: "Para bara ihop om den andra enheten visar samma kod, och bekräfta där också.", after: "En ihopparad enhet kan skicka objekt till dig; vart och ett väntar på ditt godkännande.", refuse: "Avböj", pair: "Para ihop", revoke: "Ta bort ”{name}”?", revokeDetail: "Dess anslutningar bryts. Den måste paras ihop igen för att skicka objekt till dig.", cancel: "Avbryt", remove: "Ta bort", device: "Enhet" },
  ja: { title: "デバイス {id} をペアリングしますか？", code: "コード", checkCode: "もう一方のデバイスに同じコードが表示されている場合のみペアリングし、そちらでも確認してください。", after: "ペアリングしたデバイスはアイテムを送信できます。各アイテムはあなたの承認を待ちます。", refuse: "拒否", pair: "ペアリング", revoke: "「{name}」を削除しますか？", revokeDetail: "接続は切断されます。再びアイテムを受け取るには、もう一度ペアリングが必要です。", cancel: "キャンセル", remove: "削除", device: "デバイス" },
  ko: { title: "{id} 기기를 페어링할까요?", code: "코드", checkCode: "다른 기기에 같은 코드가 표시될 때만 페어링하고, 그 기기에서도 확인하세요.", after: "페어링된 기기는 항목을 보낼 수 있으며, 각 항목은 승인을 기다립니다.", refuse: "거절", pair: "페어링", revoke: "“{name}”을(를) 제거할까요?", revokeDetail: "연결이 끊깁니다. 다시 항목을 보내려면 다시 페어링해야 합니다.", cancel: "취소", remove: "제거", device: "기기" },
  zh: { title: "要配对设备 {id} 吗？", code: "代码", checkCode: "仅当另一台设备显示相同的代码时才配对，并在那台设备上也确认。", after: "已配对的设备可以向你发送项目；每个项目都会等待你的同意。", refuse: "拒绝", pair: "配对", revoke: "要移除“{name}”吗？", revokeDetail: "其连接将被断开。需要重新配对才能再向你发送项目。", cancel: "取消", remove: "移除", device: "设备" },
};

function pairStrings(lang) {
  const code = String(lang || "").toLowerCase().slice(0, 2);
  return PAIR_I18N[code] || PAIR_I18N.en;
}

const fill = (s, vars) => s.replace(/\{(\w+)\}/g, (_, k) => (vars[k] === undefined ? "" : String(vars[k])));
const groupCode = (code) => String(code).replace(/(\d{3})(?=\d)/g, "$1 ");

/** Dialog options to confirm a pairing (exported for the tests). */
function buildPairDialogOptions(req, lang) {
  const s = pairStrings(lang);
  return {
    type: "question",
    title: "Kaona Flow",
    message: fill(s.title, { id: req.peerShortId }),
    detail: `${s.code} : ${groupCode(req.code)}\n\n${s.checkCode}\n\n${s.after}`,
    buttons: [s.refuse, s.pair],
    defaultId: 0,
    cancelId: 0,
    noLink: true,
  };
}

/** Dialog options to remove a paired device (exported for the tests). */
function buildRevokeDialogOptions(peer, lang) {
  const s = pairStrings(lang);
  return {
    type: "warning",
    title: "Kaona Flow",
    message: fill(s.revoke, { name: displaySafe(peer.nickname, 60) }),
    detail: s.revokeDetail,
    buttons: [s.cancel, s.remove],
    defaultId: 0,
    cancelId: 0,
    noLink: true,
  };
}

/** The identity's key is sealed by the OS keystore; without one, the identity lives for this run only. */
function keystoreAdapter(safeStorage, platform = process.platform) {
  return (async () => {
    let available = false;
    try {
      available =
        Boolean(safeStorage) &&
        (await safeStorage.isAsyncEncryptionAvailable()) &&
        !(
          platform === "linux" &&
          typeof safeStorage.getSelectedStorageBackend === "function" &&
          safeStorage.getSelectedStorageBackend() === "basic_text"
        );
    } catch {
      available = false;
    }
    return {
      available,
      protect: (text) => safeStorage.encryptStringAsync(text),
      unprotect: async (buf) => (await safeStorage.decryptStringAsync(buf)).result,
    };
  })();
}

/**
 * deps: {
 *   app, dialog, clipboard?, safeStorage, getParentWindow(), getUiLanguage(),
 *   confirmIncoming({ deviceName, kind, title, approxBytes, signal }) => Promise<boolean>,
 *   onReceived({ files: [path], text?: string, peer: { id, nickname } }) => Promise<void>,
 *   onChange?(),  listAddresses?(), browse?({ ips, ms }), advertise?: boolean, limits?
 * }
 */
function createFlowLan({
  app,
  dialog,
  clipboard,
  safeStorage,
  getParentWindow,
  getUiLanguage,
  confirmIncoming,
  onReceived,
  onChange = () => {},
  listAddresses = () => lanInterfaces.listListenAddresses(),
  browse = (opts) => mdns.browse(opts),
  advertise = true,
  limits = {},
}) {
  const dir = path.join(app.getPath("userData"), "kaona-lan");
  const incomingRoot = path.join(dir, "incoming");
  let node = null;
  let nodePromise = null;
  let advertiser = null;
  let wanted = false;
  let pairUri = null;
  let copiedPairUri = null;
  const staging = new Map(); // destDir -> peer nickname

  const box = (opts) => {
    const w = getParentWindow();
    return w ? dialog.showMessageBox(w, opts) : dialog.showMessageBox(opts);
  };

  function getNode() {
    if (node) return Promise.resolve(node);
    if (!nodePromise) {
      nodePromise = (async () => {
        const identity = await loadIdentity(path.join(dir, "identity.json"), await keystoreAdapter(safeStorage));
        const peers = new PeerStore(path.join(dir, "peers.json"));
        node = new LanNode({
          identity,
          peers,
          // no host name on the wire: the name shown for a peer is chosen locally
          deviceName: "Kaona Flow",
          platform: PLATFORM,
          hooks: { confirmPairing, consentOffer, isProtected: () => false },
          limits,
        });
        node.on("peers-changed", () => onChange());
        node.on("pairing-changed", () => {
          if (!node.pairingOpen()) {
            pairUri = null;
            clearCopiedPairUri();
          }
          onChange();
        });
        node.on("received", (r) => {
          handleReceived(r).catch(() => {});
        });
        node.on("error", () => {});
        return node;
      })();
    }
    return nodePromise;
  }

  // ---- decisions -------------------------------------------------------------------------------
  async function confirmPairing(req) {
    const r = await box(buildPairDialogOptions(req, getUiLanguage()));
    if (r.response !== 1) return { accept: false };
    // the nickname is chosen here, never taken from the peer
    return { accept: true, nickname: `${s(req.platform)} ${req.peerShortId}` };
  }
  const s = (platform) => ({ windows: "PC", macos: "Mac", linux: "Linux" }[platform] || "Kaona");

  async function consentOffer(summary) {
    if (summary.dirs > 0 || summary.files < 1 || summary.files > MAX_FILES) return { accept: false };
    const ac = new AbortController();
    const timer = setTimeout(() => ac.abort(), CONSENT_MS);
    let accepted = false;
    try {
      const single = summary.files === 1 ? summary.names[0] : "";
      accepted = await confirmIncoming({
        deviceName: summary.peer.nickname,
        kind: single === TEXT_FILE_NAME ? "text" : "file",
        title: single === TEXT_FILE_NAME ? "" : summary.names.slice(0, 3).join(", "),
        approxBytes: summary.totalBytes,
        signal: ac.signal,
      });
    } catch {
      accepted = false;
    } finally {
      clearTimeout(timer);
    }
    if (!accepted) return { accept: false };
    fs.mkdirSync(incomingRoot, { recursive: true });
    const destDir = fs.realpathSync.native(fs.mkdtempSync(path.join(incomingRoot, "r-")));
    staging.set(destDir, summary.peer.nickname);
    return { accept: true, destDir };
  }

  async function handleReceived(r) {
    const destDir = r && r.destDir;
    const nickname = destDir ? staging.get(destDir) : null;
    if (destDir) staging.delete(destDir);
    try {
      if (!r || !r.accepted || !Array.isArray(r.files) || !r.files.length) return;
      const peer = { id: r.peer, nickname: nickname || "" };
      const files = r.files.filter((f) => fs.existsSync(f) && fs.statSync(f).isFile());
      if (files.length === 1 && path.basename(files[0]) === TEXT_FILE_NAME && fs.statSync(files[0]).size <= MAX_TEXT_CHARS * 4) {
        const text = fs.readFileSync(files[0], "utf8");
        if (text.length <= MAX_TEXT_CHARS && !text.includes("�")) {
          await onReceived({ files: [], text, peer });
          return;
        }
      }
      await onReceived({ files, peer });
    } finally {
      if (destDir && nickname !== undefined && nickname !== null) fs.rmSync(destDir, { recursive: true, force: true });
    }
  }

  // ---- listening and announcement ----------------------------------------------------------------
  function stopAdvert() {
    if (advertiser) advertiser.stop("stopped");
    advertiser = null;
  }

  async function startAdvert(n) {
    if (!advertise || advertiser || !wanted || !n.addresses.length) return;
    const nets = lanInterfaces.listPrivateLanInterfaces();
    const ips = [...new Set(n.addresses.map((a) => a.host))].map((ip) => ({ ip, netmask: (nets.find((x) => x.ip === ip) || {}).netmask }));
    const adv = new mdns.Advertiser({
      ips,
      port: n.addresses[0].port,
      maxMs: ADVERTISE_MS,
      onStop: (reason) => {
        if (advertiser !== adv) return;
        advertiser = null;
        // renewed while sharing stays on
        if (reason === "timeout" && wanted) startAdvert(n).catch(() => {});
      },
    });
    advertiser = adv;
    await adv.start().catch(() => {});
  }

  /** Folders left by a reception that never finished. */
  function clearIncoming() {
    try {
      fs.rmSync(incomingRoot, { recursive: true, force: true });
    } catch {
      // in use: removed next time
    }
    staging.clear();
  }

  /** Turns listening on: the person asked for local network sharing. */
  async function start() {
    wanted = true;
    const n = await getNode();
    if (!n.addresses.length) clearIncoming();
    if (!n.addresses.length) {
      const targets = listAddresses();
      if (!targets.length) {
        onChange();
        return { ok: false, error: "no-lan" };
      }
      await n.listen(targets.map((t) => t.ip));
    }
    await startAdvert(n);
    onChange();
    return { ok: true };
  }

  /** Turns everything off: no port, no announcement, no pairing window. */
  async function stop() {
    wanted = false;
    stopAdvert();
    clearCopiedPairUri();
    pairUri = null;
    if (node) await node.stopListening().catch(() => {});
    onChange();
  }

  function clearCopiedPairUri() {
    if (!copiedPairUri || !clipboard) return;
    try {
      if (clipboard.readText() === copiedPairUri) clipboard.clear();
    } catch {
      // nothing to clear
    }
    copiedPairUri = null;
  }

  // ---- what the renderer may see -------------------------------------------------------------
  async function status() {
    if (!node) {
      return { listening: false, addresses: [], pairing: null, shortId: "", persistent: true, peers: [] };
    }
    const info = node.info();
    const open = node.pairingOpen();
    return {
      listening: node.addresses.length > 0,
      addresses: node.addresses.map((a) => `${a.host}:${a.port}`),
      pairing: open ? { mode: info.pairing.mode, expiresAt: info.pairing.expiresAt, uri: info.pairing.mode === "qr" ? pairUri : null } : null,
      shortId: info.shortId,
      persistent: info.persistent,
      peers: node.peers.list().map((p) => ({
        id: p.id,
        nickname: displaySafe(p.nickname, 60),
        platform: p.platform,
        shortId: deviceIdShort(Buffer.from(p.id, "hex")),
      })),
    };
  }

  // ---- actions -------------------------------------------------------------------------------
  async function pairStart(mode) {
    if (!wanted) return { ok: false, error: "hub-off" };
    const n = await getNode();
    if (!n.addresses.length) return { ok: false, error: "no-lan" };
    const w = n.openPairing(mode === "code" ? "code" : "qr");
    pairUri = w.uri || null;
    return { ok: true };
  }

  async function pairCancel() {
    if (node) node.closePairing();
    return { ok: true };
  }

  async function pairCopy() {
    const n = await getNode();
    if (!pairUri || !n.pairingOpen() || !clipboard) return { ok: false };
    clipboard.writeText(pairUri);
    copiedPairUri = pairUri;
    return { ok: true };
  }

  async function pairWithUri(uri) {
    if (!wanted) return { ok: false, error: "hub-off" };
    const n = await getNode();
    const peer = await n.pairFromUri(String(uri || "").trim().slice(0, 1024));
    return { ok: true, peerId: peer.id };
  }

  async function pairWithCode(address) {
    if (!wanted) return { ok: false, error: "hub-off" };
    const addr = parseAddress(String(address || "").trim());
    if (!addr) return { ok: false, error: "bad-address" };
    const n = await getNode();
    const peer = await n.pairWithCode(addr);
    return { ok: true, peerId: peer.id };
  }

  async function revoke(peerId) {
    const n = await getNode();
    const peer = n.peers.get(String(peerId || ""));
    if (!peer) return { ok: false, error: "not-found" };
    const r = await box(buildRevokeDialogOptions(peer, getUiLanguage()));
    if (r.response !== 1) return { ok: false, canceled: true };
    n.revoke(peer.id);
    return { ok: true };
  }

  /** Candidate addresses of a paired peer: last known, then mDNS. None is trusted: its key decides. */
  async function candidates(peer) {
    const out = [];
    const last = peer.lastAddress && parseAddress(peer.lastAddress);
    if (last) out.push(last);
    const ips = listAddresses().map((t) => t.ip);
    if (ips.length) out.push(...(await browse({ ips, ms: 2000 })));
    const seen = new Set();
    return out.filter((c) => {
      const k = `${c.host}:${c.port}`;
      if (seen.has(k)) return false;
      seen.add(k);
      return true;
    });
  }

  /**
   * Sends one item to a paired peer: { filePath } or { text }.
   * Resolves { ok, refused?, error? }.
   */
  async function sendItem(peerId, { filePath, text }) {
    if (!wanted) return { ok: false, error: "hub-off" };
    const n = await getNode();
    const peer = n.peers.get(String(peerId || ""));
    if (!peer) return { ok: false, error: "unknown-peer" };
    let tmpDir = null;
    let file = filePath;
    if (typeof text === "string") {
      tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-flow-send-"));
      file = path.join(tmpDir, TEXT_FILE_NAME);
      fs.writeFileSync(file, text.slice(0, MAX_TEXT_CHARS), "utf8");
    }
    try {
      if (!file || !fs.existsSync(file)) return { ok: false, error: "missing" };
      const where = await candidates(peer);
      if (!where.length) return { ok: false, error: "peer-not-found" };
      const r = await n.send(peer.id, where, [file]);
      if (!r.accepted) return { ok: false, refused: true, error: r.rejected || "declined" };
      return { ok: true };
    } catch (err) {
      return { ok: false, error: String((err && (err.code || err.message)) || err).slice(0, 80) };
    } finally {
      if (tmpDir) fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  }

  async function shutdown() {
    wanted = false;
    stopAdvert();
    clearCopiedPairUri();
    if (node) await node.close().catch(() => {});
  }

  return {
    start,
    stop,
    status,
    pairStart,
    pairCancel,
    pairCopy,
    pairWithUri,
    pairWithCode,
    revoke,
    sendItem,
    shutdown,
    get node() {
      return node;
    },
  };
}

module.exports = {
  createFlowLan,
  buildPairDialogOptions,
  buildRevokeDialogOptions,
  keystoreAdapter,
  PAIR_I18N,
  TEXT_FILE_NAME,
};
