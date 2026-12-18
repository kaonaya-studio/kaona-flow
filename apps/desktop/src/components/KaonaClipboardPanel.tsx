import React, { useCallback, useEffect, useRef, useState } from "react";
import {
  Clipboard,
  Copy,
  FileText,
  Image as ImageIcon,
  KeyRound,
  Laptop,
  Link2,
  Plus,
  RefreshCw,
  Search,
  Send,
  ShieldCheck,
  Trash2,
  Wifi,
  WifiOff,
} from "lucide-react";
import type { ClipboardExpiry, ClipboardItemView, ClipboardState } from "../api";
import { useI18n } from "../i18n/I18nContext";
import { flyToClipboardChip, playKaonaSound } from "../kaonaKit";
import {
  KaonaConfirmLabel,
  KaonaCounter,
  KaonaHighlight,
  KaonaLikeIcon,
  deleteWithUndo,
  playKaonaLike,
  runKaonaConfirm,
  useKaonaCascade,
} from "./KaonaMotionKit";
import { KaonaSelect } from "./KaonaSelect";

export interface KaonaClipboardPanelTheme {
  textPrimary: string;
  textSecondary: string;
  textMuted: string;
  bgCard: string;
  bgSubtle: string;
  btnPrimary: string;
  btnSecondary: string;
  inputStyle: string;
}

const EXPIRIES: ClipboardExpiry[] = ["24h", "7d", "30d", "forever"];

function svgDataUrl(svg: string): string {
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

function formatSize(bytes: number): string {
  if (!bytes) return "";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export const KaonaClipboardPanel: React.FC<{ theme: KaonaClipboardPanelTheme }> = ({ theme }) => {
  const { t } = useI18n();
  const bridge = typeof window !== "undefined" ? window.kaonaElectron?.clipboard : undefined;
  const [state, setState] = useState<ClipboardState | null>(null);
  const [draft, setDraft] = useState("");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<string>("");
  const [targetPeer, setTargetPeer] = useState<Record<string, string>>({});
  const [query, setQuery] = useState("");
  // Kaona Kit 1.2.0: a deleted clip leaves at once (dissolve); the real deletion waits for « Undo ».
  const [pendingDelete, setPendingDelete] = useState<Set<string>>(() => new Set());
  const listRef = useRef<HTMLDivElement | null>(null);
  const [newPeerIds, setNewPeerIds] = useState<Set<string>>(new Set());
  const seenPeersRef = useRef<Set<string> | null>(null);
  // « New key » asks once inline, then shows the new pairing QR code.
  const [confirmRegen, setConfirmRegen] = useState(false);
  const [regenResult, setRegenResult] = useState<{ qrSvg: string } | null>(null);
  // Pairing with another computer: a link (or an address, code mode) typed here.
  const [joinValue, setJoinValue] = useState("");

  const refresh = useCallback(async () => {
    if (!bridge) return;
    try {
      const next = await bridge.getState();
      const nextPeers = next?.devices?.peers || [];
      if (seenPeersRef.current === null) {
        seenPeersRef.current = new Set(nextPeers.map((p) => p.id));
      } else {
        const joined: string[] = [];
        for (const p of nextPeers) {
          if (!seenPeersRef.current.has(p.id)) {
            joined.push(p.id);
          }
        }
        seenPeersRef.current = new Set(nextPeers.map((p) => p.id));
        if (joined.length > 0) {
          playKaonaSound("toggle-on");
          setNewPeerIds(new Set(joined));
          window.setTimeout(() => setNewPeerIds(new Set()), 900);
        }
      }
      setState(next);
    } catch {}
  }, [bridge]);

  useEffect(() => {
    if (!bridge) return;
    refresh();
    const off = bridge.onUpdated((items) => setState((prev) => (prev ? { ...prev, items } : prev)));
    // A pairing done on the other computer, or an item received, shows up without a click.
    const timer = window.setInterval(refresh, 5000);
    return () => {
      off();
      window.clearInterval(timer);
    };
  }, [bridge, refresh]);

  useKaonaCascade(listRef, (state?.items?.length || 0) + "|" + query + "|" + pendingDelete.size);

  const flash = (msg: string) => {
    setNotice(msg);
    window.setTimeout(() => setNotice((cur) => (cur === msg ? "" : cur)), 4000);
  };

  if (!bridge) {
    return (
      <div className={`p-5 ${theme.bgCard}`}>
        <p className={`text-xs ${theme.textSecondary}`}>{t("clip.subtitle")}</p>
      </div>
    );
  }

  const run = async (fn: () => Promise<unknown>) => {
    setBusy(true);
    try {
      await fn();
    } finally {
      setBusy(false);
      refresh();
    }
  };

  const addText = () =>
    run(async () => {
      const clean = draft.trim();
      if (!clean) return;
      const res = await bridge.addText(clean);
      if (res.ok) {
        setDraft("");
        playKaonaSound(res.copied ? "copy" : "drop");
        if (res.copied) flash(t("clip.msg.linkCopied"));
      } else {
        playKaonaSound("error");
      }
    });

  // s4·d2 — Send to a device: the button works (shine), then green with a drawn check, or shakes.
  const sendToPeer = async (item: ClipboardItemView, btnEl?: HTMLElement | null) => {
    const peerId = targetPeer[item.id] || state?.devices?.peers[0]?.id || "";
    const peer = state?.devices?.peers.find((p) => p.id === peerId);
    if (!peer) return;
    let refused = false;
    let canceled = false;
    const ok = await runKaonaConfirm(
      btnEl || null,
      async () => {
        const res = await bridge.sendToPeer(item.id, peer.id);
        if (!res.ok) {
          refused = Boolean(res.refused);
          canceled = Boolean(res.canceled);
          throw new Error("send failed");
        }
      },
      { sound: true }
    );
    if (!canceled) {
      flash(ok ? t("clip.msg.sent", { name: peer.nickname }) : refused ? t("clip.msg.refused", { name: peer.nickname }) : t("clip.msg.failed"));
    }
    refresh();
  };

  const regenerateKey = () =>
    run(async () => {
      setConfirmRegen(false);
      if (!bridge.regenerateKey) return;
      const res = await bridge.regenerateKey();
      setState(res);
      if (res.ok) {
        playKaonaSound("toggle-on");
        setRegenResult({ qrSvg: res.pairingQrSvg || "" });
      } else {
        playKaonaSound("error");
        flash(t("clip.key.failed"));
      }
    });

  // s15·m2 + s6·a8 — Delete a clip with « Undo ».
  const deleteClip = (item: ClipboardItemView, fromEl: Element | null) => {
    const mark = (on: boolean) =>
      setPendingDelete((prev) => {
        const next = new Set(prev);
        if (on) next.add(item.id);
        else next.delete(item.id);
        return next;
      });
    deleteWithUndo(fromEl ? fromEl.closest("[data-kcascade-key]") : null, {
      text: t("undo.clipDeleted"),
      undoLabel: t("undo.undo"),
      hide: () => mark(true),
      restore: () => mark(false),
      commit: () =>
        run(async () => {
          await bridge.deleteItem(item.id);
          mark(false);
        }),
    });
  };

  const hub = state?.hub;
  const devices = state?.devices;
  const peers = devices?.peers || [];
  // Sending needs sharing on here; the paired list stays visible when it is off.
  const canSend = Boolean(state?.hubRunning) && peers.length > 0;

  const join = () =>
    run(async () => {
      const value = joinValue.trim();
      if (!value) return;
      const res = value.startsWith("kaona-lan://") ? await bridge.pairWithLink(value) : await bridge.pairWithCode(value);
      if (res.ok) {
        setJoinValue("");
        playKaonaSound("toggle-on");
        flash(t("clip.devices.paired"));
      } else {
        playKaonaSound("error");
        flash(t("clip.devices.failed"));
      }
    });
  const allItems = (state?.items || []).filter((it) => !pendingDelete.has(it.id));
  const q = query.trim().toLowerCase();
  const items = q
    ? allItems.filter((it) =>
        [it.title, it.fileName, it.textPreview, it.deviceName].some((v) => (v || "").toLowerCase().includes(q))
      )
    : allItems;

  return (
    <div className="max-w-4xl mx-auto space-y-5">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h2 className={`text-xl font-semibold flex items-center gap-2 ${theme.textPrimary}`}>
            <Clipboard className="w-5 h-5" /> {t("clip.title")}
          </h2>
          <p className={`text-xs mt-1 ${theme.textSecondary}`}>{t("clip.subtitle")}</p>
        </div>
        <button
          type="button"
          onClick={() => run(async () => {})}
          disabled={busy}
          className={`px-3 py-2 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${theme.btnSecondary}`}
          aria-label="refresh"
        >
          <RefreshCw className={`w-3.5 h-3.5 ${busy ? "animate-spin" : ""}`} />
        </button>
      </div>

      {state?.strictLocal && (
        <div className={`p-3 text-xs flex items-start gap-2 ${theme.bgSubtle} ${theme.textSecondary}`}>
          <ShieldCheck className="w-4 h-4 shrink-0 mt-0.5" />
          <span>{t("clip.strictLocal")}</span>
        </div>
      )}

      {/* Local network hub */}
      <section className={`p-5 space-y-3 ${theme.bgCard}`}>
        <div className="flex items-start justify-between gap-4">
          <div>
            <h3 className={`text-sm font-semibold flex items-center gap-2 ${theme.textPrimary}`}>
              {state?.hubRunning ? <Wifi className="w-4 h-4" /> : <WifiOff className="w-4 h-4" />}
              {t("clip.hub.title")}
            </h3>
            <p className={`text-xs mt-1 ${theme.textSecondary}`}>{t("clip.hub.desc")}</p>
            <p className={`text-[11px] mt-1.5 font-mono ${theme.textMuted}`}>
              {hub ? t("clip.hub.on", { ip: hub.lanIp, port: hub.lanPort }) : t("clip.hub.off")}
            </p>
          </div>
          <button
            type="button"
            disabled={busy || !state}
            onClick={() =>
              run(async () => {
                const nextEnabled = !state?.lanHubEnabled;
                playKaonaSound(nextEnabled ? "toggle-on" : "toggle-off");
                setState(await bridge.setHubEnabled(nextEnabled));
              })
            }
            className={`px-3.5 py-2 rounded-xl text-xs shrink-0 cursor-pointer ${state?.lanHubEnabled ? theme.btnSecondary : theme.btnPrimary}`}
          >
            <span className="k-lab">{state?.lanHubEnabled ? t("clip.hub.turnOff") : t("clip.hub.turnOn")}</span>
          </button>
        </div>

        {/* The relay key can be replaced (lost phone, QR code seen by someone). */}
        {state && !state.syncKeyLocked && state.syncKeyFingerprint && bridge.regenerateKey && (
          <div className={`p-3 space-y-2 ${theme.bgSubtle}`}>
            <div className="flex items-start justify-between gap-3">
              <div>
                <p className={`text-xs font-semibold flex items-center gap-1.5 ${theme.textPrimary}`}>
                  <KeyRound className="w-3.5 h-3.5" /> {t("clip.key.title")}
                </p>
                <p className={`text-[11px] mt-1 ${theme.textSecondary}`}>{t("clip.key.desc")}</p>
                <p className={`text-[11px] mt-1 font-mono ${theme.textMuted}`}>
                  {t("clip.key.fingerprint", { fp: state.syncKeyFingerprint })}
                </p>
              </div>
              {!confirmRegen && (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => setConfirmRegen(true)}
                  className={`px-3 py-1.5 rounded-xl text-xs shrink-0 cursor-pointer ${theme.btnSecondary}`}
                >
                  <span className="k-lab">{t("clip.key.regenerate")}</span>
                </button>
              )}
            </div>
            {confirmRegen && (
              <div className="flex items-center gap-2 flex-wrap">
                <span className={`text-[11px] flex-1 ${theme.textSecondary}`}>{t("clip.key.confirm")}</span>
                <button
                  type="button"
                  onClick={() => setConfirmRegen(false)}
                  className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}
                >
                  <span className="k-lab">{t("clip.key.cancel")}</span>
                </button>
                <button
                  type="button"
                  disabled={busy}
                  onClick={regenerateKey}
                  className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnPrimary}`}
                >
                  <span className="k-lab">{t("clip.key.confirmYes")}</span>
                </button>
              </div>
            )}
            {regenResult && (
              <div className="flex items-center gap-3">
                {regenResult.qrSvg && (
                  <img src={svgDataUrl(regenResult.qrSvg)} alt="" className="w-24 h-24 rounded-lg bg-white p-1" />
                )}
                <p className={`text-[11px] ${theme.textSecondary}`}>
                  {regenResult.qrSvg ? t("clip.key.done") : t("clip.key.doneStrict")}
                </p>
              </div>
            )}
          </div>
        )}

        {hub && (
          <>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 pt-1">
              <div className={`p-3 flex items-center gap-3 ${theme.bgSubtle}`}>
                {hub.qrSvg && <img src={svgDataUrl(hub.qrSvg)} alt="" className="w-24 h-24 rounded-lg bg-white p-1" />}
                <p className={`text-xs ${theme.textSecondary}`}>{t("clip.phone.lan")}</p>
              </div>
              {hub.iphoneQrSvg && (
                <div className={`p-3 flex items-center gap-3 ${theme.bgSubtle}`}>
                  <img src={svgDataUrl(hub.iphoneQrSvg)} alt="" className="w-24 h-24 rounded-lg bg-white p-1" />
                  <p className={`text-xs ${theme.textSecondary}`}>{t("clip.phone.relay")}</p>
                </div>
              )}
            </div>
          </>
        )}

        {/* Paired computers (kaona-lan): pairing confirmed on both screens, each item asked for. */}
        {devices && (
          <div className="space-y-2">
            <h4 className={`text-xs font-semibold flex items-center gap-1.5 ${theme.textPrimary}`}>
              {t("clip.devices.title")}
              <KaonaCounter value={peers.length} className={`px-1.5 rounded-full text-[10px] ${theme.bgSubtle}`} />
            </h4>
            {!devices.persistent && <p className={`text-[11px] ${theme.textMuted}`}>{t("clip.devices.temporary")}</p>}
            {peers.length === 0 ? (
              <p className={`text-xs ${theme.textMuted}`}>{t("clip.devices.none")}</p>
            ) : (
              <div className="flex flex-wrap gap-1.5">
                {peers.map((p) => (
                  <span
                    key={p.id}
                    className={`inline-flex items-center gap-1.5 px-2.5 py-1 text-xs ${theme.bgSubtle} ${theme.textPrimary} ${
                      newPeerIds.has(p.id) ? "kf-peer-join" : ""
                    }`}
                  >
                    <Laptop className="w-3.5 h-3.5" /> {p.nickname}
                    <button
                      type="button"
                      disabled={busy}
                      title={t("clip.devices.remove")}
                      onClick={() => run(() => bridge.removeDevice(p.id))}
                      className={`ml-0.5 cursor-pointer ${theme.textMuted}`}
                    >
                      <Trash2 className="w-3 h-3" />
                    </button>
                  </span>
                ))}
              </div>
            )}
            {state?.hubRunning && !devices.pairing && (
              <div className="flex items-center gap-2 flex-wrap">
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => run(() => bridge.pairStart("qr"))}
                  className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}
                >
                  <span className="k-lab">{t("clip.devices.pairLink")}</span>
                </button>
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => run(() => bridge.pairStart("code"))}
                  className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}
                >
                  <span className="k-lab">{t("clip.devices.pairCode")}</span>
                </button>
              </div>
            )}
            {state?.hubRunning && devices.pairing && (
              <div className={`p-3 flex items-start gap-3 ${theme.bgSubtle}`}>
                {devices.pairing.qrSvg && (
                  <img src={svgDataUrl(devices.pairing.qrSvg)} alt="" className="w-24 h-24 rounded-lg bg-white p-1" />
                )}
                <div className="space-y-2 flex-1">
                  <p className={`text-xs ${theme.textSecondary}`}>
                    {devices.pairing.mode === "qr"
                      ? t("clip.devices.linkShown")
                      : t("clip.devices.codeShown", { addresses: devices.addresses.join(", ") })}
                  </p>
                  <div className="flex items-center gap-2">
                    {devices.pairing.mode === "qr" && (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => run(() => bridge.pairCopy())}
                        className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer flex items-center gap-1.5 ${theme.btnSecondary}`}
                      >
                        <Copy className="w-3.5 h-3.5" />
                        <span className="k-lab">{t("clip.devices.copyLink")}</span>
                      </button>
                    )}
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => run(() => bridge.pairCancel())}
                      className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}
                    >
                      <span className="k-lab">{t("clip.devices.cancel")}</span>
                    </button>
                  </div>
                </div>
              </div>
            )}
            {state?.hubRunning && (
              <div className="flex gap-2">
                <input
                  type="text"
                  value={joinValue}
                  onChange={(e) => setJoinValue(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") join();
                  }}
                  placeholder={t("clip.devices.joinPlaceholder")}
                  spellCheck={false}
                  className={`flex-1 min-w-0 px-3 py-1.5 rounded-xl text-xs ${theme.inputStyle}`}
                />
                <button
                  type="button"
                  disabled={busy || !joinValue.trim()}
                  onClick={join}
                  className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer flex items-center gap-1.5 ${theme.btnPrimary}`}
                >
                  <Link2 className="w-3.5 h-3.5" />
                  <span className="k-lab">{t("clip.devices.join")}</span>
                </button>
              </div>
            )}
          </div>
        )}
      </section>

      {/* Add */}
      <section className={`p-5 space-y-3 ${theme.bgCard}`}>
        <div className="flex gap-2">
          <input
            type="text"
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") addText();
            }}
            placeholder={t("clip.add.placeholder")}
            className={`flex-1 px-3 py-2 rounded-xl text-xs outline-none ${theme.inputStyle}`}
          />
          <button type="button" onClick={addText} disabled={busy} className={`px-3 py-2 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${theme.btnPrimary}`}>
            <Plus className="w-3.5 h-3.5" /> <span className="k-lab">{t("clip.add.text")}</span>
          </button>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              run(async () => {
                const res = await bridge.addFiles();
                if (res.copied) flash(t("clip.msg.linkCopied"));
              })
            }
            className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}
          >
            <span className="k-lab">{t("clip.add.files")}</span>
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              run(async () => {
                const res = await bridge.pasteFromOs();
                if (res.empty) flash(t("clip.msg.clipboardEmpty"));
              })
            }
            className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}
          >
            <span className="k-lab">{t("clip.add.paste")}</span>
          </button>
          {!state?.strictLocal && (
            <button type="button" disabled={busy} onClick={() => run(() => bridge.syncCloud())} className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${theme.btnSecondary}`}>
              <span className="k-lab">{t("clip.sync")}</span>
            </button>
          )}
          <label className={`ml-auto flex items-center gap-1.5 text-xs ${theme.textSecondary}`}>
            {t("clip.expiry.label")}
            <KaonaSelect
              value={state?.defaultExpiry || "7d"}
              onChange={(e) => run(async () => setState(await bridge.setExpiry(e.target.value as ClipboardExpiry)))}
              className={`px-2 py-1 rounded-lg text-xs ${theme.inputStyle}`}
            >
              {EXPIRIES.map((x) => (
                <option key={x} value={x}>
                  {t(`clip.expiry.${x}` as "clip.expiry.7d")}
                </option>
              ))}
            </KaonaSelect>
          </label>
        </div>
        {notice && <p className={`text-xs ${theme.textSecondary}`}>{notice}</p>}
      </section>

      {/* Items */}
      <section className={`p-5 space-y-2 ${theme.bgCard}`}>
        <div className="flex items-center justify-between gap-3 flex-wrap">
          <h3 className={`text-sm font-semibold ${theme.textPrimary}`}>{t("clip.items.title")}</h3>
          {allItems.length > 0 && (
            <label className={`relative flex items-center ${theme.textMuted}`}>
              <Search className="w-3.5 h-3.5 absolute start-2.5 pointer-events-none" />
              <input
                type="search"
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                placeholder={t("clip.search.placeholder")}
                aria-label={t("clip.search.placeholder")}
                className={`ps-8 pe-3 py-1.5 rounded-xl text-xs outline-none w-56 ${theme.inputStyle}`}
              />
            </label>
          )}
        </div>
        {items.length === 0 ? (
          <p className={`text-xs ${theme.textMuted}`}>{q ? t("clip.search.none") : t("clip.items.empty")}</p>
        ) : (
          <div ref={listRef} className="space-y-1.5">
            {items.map((it) => (
              <div key={it.id} data-kcascade-key={it.id} data-kaona-survol="" className={`flex items-center gap-3 px-3 py-2 text-xs ${theme.bgSubtle}`}>
                {it.thumbnailDataUrl ? (
                  <img src={it.thumbnailDataUrl} alt="" className="w-9 h-9 rounded-md object-cover shrink-0" />
                ) : it.kind === "image" ? (
                  <ImageIcon className={`w-4 h-4 shrink-0 ${theme.textMuted}`} />
                ) : (
                  <FileText className={`w-4 h-4 shrink-0 ${theme.textMuted}`} />
                )}
                <div className="min-w-0 flex-1">
                  <KaonaHighlight className={`block truncate ${theme.textPrimary}`} text={it.title || it.fileName || it.id} query={query} />
                  <div className={`text-[10.5px] ${theme.textMuted}`}>
                    {[it.deviceName, formatSize(it.sizeBytes), it.expired ? t("clip.item.expired") : ""].filter(Boolean).join(" · ")}
                  </div>
                </div>
                {(it.cloudSynced || state?.hubRunning) && !it.expired && (
                  <button
                    type="button"
                    title={t("clip.item.copyLink")}
                    onClick={(e) => {
                      const el = e.currentTarget;
                      void runKaonaConfirm(el, async () => {
                        const res = await bridge.copyLink(it.id);
                        if (!res.ok) throw new Error("copy link failed");
                        playKaonaSound("copy");
                        flyToClipboardChip(el);
                        flash(t("clip.msg.linkCopied"));
                      });
                    }}
                    className={`p-1.5 rounded-lg cursor-pointer flex items-center gap-1 ${theme.btnSecondary}`}
                  >
                    <KaonaConfirmLabel className="k-lab">
                      <Copy className="w-3.5 h-3.5" />
                    </KaonaConfirmLabel>
                  </button>
                )}
                {canSend && (
                  <div className="flex items-center gap-1">
                    {peers.length > 1 && (
                      <KaonaSelect
                        value={targetPeer[it.id] || peers[0].id}
                        onChange={(e) => setTargetPeer((m) => ({ ...m, [it.id]: e.target.value }))}
                        className={`px-1.5 py-1 rounded-lg text-[11px] max-w-[120px] ${theme.inputStyle}`}
                      >
                        {peers.map((p) => (
                          <option key={p.id} value={p.id}>
                            {p.nickname}
                          </option>
                        ))}
                      </KaonaSelect>
                    )}
                    <button
                      type="button"
                      title={t("clip.item.sendTo")}
                      disabled={busy}
                      onClick={(e) => void sendToPeer(it, e.currentTarget)}
                      className={`p-1.5 rounded-lg cursor-pointer flex items-center gap-1 ${theme.btnSecondary}`}
                    >
                      <KaonaConfirmLabel className="k-lab">
                        <Send className="w-3.5 h-3.5" />
                      </KaonaConfirmLabel>
                    </button>
                  </div>
                )}
                <button
                  type="button"
                  title={it.pinned ? t("clip.item.unpin") : t("clip.item.pin")}
                  aria-label={it.pinned ? t("clip.item.unpin") : t("clip.item.pin")}
                  aria-pressed={it.pinned}
                  onClick={(e) => {
                    playKaonaLike(e.currentTarget, !it.pinned);
                    run(() => bridge.togglePin(it.id));
                  }}
                  className={`p-1.5 rounded-lg cursor-pointer klike ${it.pinned ? "is-liked" : ""} ${theme.btnSecondary}`}
                >
                  <KaonaLikeIcon on={it.pinned} />
                </button>
                <button
                  type="button"
                  title={t("clip.item.delete")}
                  onClick={(e) => deleteClip(it, e.currentTarget)}
                  className={`p-1.5 rounded-lg cursor-pointer ${theme.btnSecondary}`}
                >
                  <Trash2 className="w-3.5 h-3.5" />
                </button>
              </div>
            ))}
          </div>
        )}
      </section>
    </div>
  );
};

export default KaonaClipboardPanel;
