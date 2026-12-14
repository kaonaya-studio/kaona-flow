import React, { useEffect, useRef, useState } from "react";
import { osText, shortcutLabel as keyLabel } from "../platform";
import {
  Bookmark,
  Check,
  Command,
  Copy,
  Eye,
  FileText,
  HelpCircle,
  Layers,
  LayoutDashboard,
  Loader2,
  Mail,
  Mic,
  Plus,
  RotateCcw,
  ShieldCheck,
  Sparkles,
  Square,
  Volume1,
  Wand2,
  X,
} from "lucide-react";
import {
  apiFetch,
  openEngineSocket,
  playSoundCue,
  QuickRephraseVersionItem,
} from "../api";
import { useI18n } from "../i18n/I18nContext";
import { KaonaCheck } from "./KaonaCheck";
import {
  computePillVisuals,
  DEFAULT_PILL_APPEARANCE,
  extractPillAppearanceFromSettings,
  PillAppearanceConfig,
} from "../pillTheme";

export const FloatingPill: React.FC = () => {
  const { t, lang, syncFromSettingsPayload } = useI18n();
  const [state, setState] = useState<"idle" | "listening" | "processing" | "injected" | "error">("idle");
  const [mode, setMode] = useState<
    | "dictation"
    | "hands_free"
    | "command"
    | "conference"
    | "prompt_architect"
    | "quick_rephrase"
    | "email_reply"
    | "selection_qa"
    | "voice_companion"
  >("dictation");
  const [variationIndex, setVariationIndex] = useState<number>(0);
  const [variationStyleLabel, setVariationStyleLabel] = useState<string>("");
  const [rephraseVersions, setRephraseVersions] = useState<QuickRephraseVersionItem[]>([]);
  const [errorMessage, setErrorMessage] = useState<string>("");
  const [subDictationInConf, setSubDictationInConf] = useState<boolean>(false);
  const [bars, setBars] = useState<number[]>(Array(16).fill(0.12));
  const [appName, setAppName] = useState<string>(osText("Windows", "macOS", "Ubuntu"));
  const [styleName, setStyleName] = useState<string>("Universel");
  const [lastLatency, setLastLatency] = useState<number>(0);
  const [lastWordCount, setLastWordCount] = useState<number>(0);
  const [liveTranscript, setLiveTranscript] = useState<string>("");
  const [liveCommitted, setLiveCommitted] = useState<string>("");
  const [livePartial, setLivePartial] = useState<string>("");
  const [liveCorrected, setLiveCorrected] = useState<boolean>(false);
  const [livePillStreaming, setLivePillStreaming] = useState<boolean>(true);
  const [liveCursorTyping, setLiveCursorTyping] = useState<boolean>(false);
  const [pillAppearance, setPillAppearance] = useState<PillAppearanceConfig>(DEFAULT_PILL_APPEARANCE);
  const [elapsedSec, setElapsedSec] = useState<number>(0);
  const [hovered, setHovered] = useState<boolean>(false);
  const [wsSyncTick, setWsSyncTick] = useState<number>(0);
  const [shortcutLabel, setShortcutLabel] = useState<string>(keyLabel("RightCtrl"));
  // Visibility outside dictation (default: visible as a subtle compact capsule; user can toggle in Settings)
  const [oledAutoHide, setOledAutoHide] = useState<boolean>(false);
  // Visibility & Discreet / Streamer mode toggles
  const [showPillInDictation, setShowPillInDictation] = useState<boolean>(true);
  const [showPillInConference, setShowPillInConference] = useState<boolean>(true);
  const [streamerDiscreetMode, setStreamerDiscreetMode] = useState<boolean>(false);
  const [visionAwareActive, setVisionAwareActive] = useState<boolean>(false);
  const [whisperingMode, setWhisperingMode] = useState<boolean>(false);
  const [contextBasketCount, setContextBasketCount] = useState<number>(0);
  const [bookmarkFlash, setBookmarkFlash] = useState<string | null>(null);
  const [selectionQaPopup, setSelectionQaPopup] = useState<{
    question: string;
    selected_text: string;
    answer: string;
    provider?: string;
    model?: string;
    latency_ms?: number;
  } | null>(null);
  const [qaCopied, setQaCopied] = useState<boolean>(false);
  const [emailReplyPopup, setEmailReplyPopup] = useState<{
    id: string;
    reply_body: string;
    email_text?: string;
    suggested_subject?: string;
    sender_name?: string;
    mail_app?: string;
    provider?: string;
    latency_ms?: number;
    tone?: string;
    reply_intent?: string;
  } | null>(null);
  const [emailCopied, setEmailCopied] = useState<boolean>(false);
  const [emailRegenerating, setEmailRegenerating] = useState<boolean>(false);
  const [autoLearn, setAutoLearn] = useState<{
    id?: string;
    original: string;
    corrected: string;
    autoSaved?: boolean;
  } | null>(null);
  const [editingAutoLearn, setEditingAutoLearn] = useState<boolean>(false);
  const [editOriginal, setEditOriginal] = useState<string>("");
  const [editCorrected, setEditCorrected] = useState<string>("");
  const [recoverableToast, setRecoverableToast] = useState<{
    id: string;
    duration_sec: number;
    reason?: string;
  } | null>(null);
  const [retrievingToast, setRetrievingToast] = useState<boolean>(false);
  const [detectedCall, setDetectedCall] = useState<{
    app_name: string;
    window_title?: string;
  } | null>(null);
  const [uipiBlockedToast, setUipiBlockedToast] = useState<{
    app_name: string;
    window_title?: string;
    hwnd?: number;
  } | null>(null);
  const [enablingUipi, setEnablingUipi] = useState<boolean>(false);
  // Floating Temporary Notepad Widget (ONLY shown when a dictation finishes
  // and no editable text field was focused at the cursor)
  const [unfocusedNotepad, setUnfocusedNotepad] = useState<{
    text: string;
    raw_text?: string;
    mode?: string;
    app_name?: string;
    entryId?: string;
  } | null>(null);
  const [notepadCopied, setNotepadCopied] = useState<boolean>(false);

  const rootRef = useRef<HTMLDivElement | null>(null);
  const dragRef = useRef<{ dragging: boolean; moved: boolean; startX: number; startY: number; lastX: number; lastY: number }>({
    dragging: false,
    moved: false,
    startX: 0,
    startY: 0,
    lastX: 0,
    lastY: 0,
  });

  useEffect(() => {
    apiFetch("/api/settings")
      .then((s: any) => {
        if (s?.shortcut_ptt) setShortcutLabel(keyLabel(s.shortcut_ptt));
        if (s?.show_pill_outside_dictation !== undefined) {
          setOledAutoHide(!Boolean(s.show_pill_outside_dictation));
        } else if (s?.oled_auto_hide !== undefined) {
          setOledAutoHide(Boolean(s.oled_auto_hide));
        }
        if (s?.show_pill_in_dictation !== undefined) {
          setShowPillInDictation(Boolean(s.show_pill_in_dictation));
        }
        if (s?.show_pill_in_conference !== undefined) {
          setShowPillInConference(Boolean(s.show_pill_in_conference));
        }
        if (s?.streamer_discreet_mode !== undefined) {
          setStreamerDiscreetMode(Boolean(s.streamer_discreet_mode));
        }
        if (s?.whispering_mode !== undefined) {
          setWhisperingMode(Boolean(s.whispering_mode));
        }
        if (s?.live_pill_streaming !== undefined) {
          setLivePillStreaming(Boolean(s.live_pill_streaming));
        }
        if (s?.live_cursor_typing !== undefined) {
          setLiveCursorTyping(Boolean(s.live_cursor_typing));
        }
        if (s) {
          const parsed = extractPillAppearanceFromSettings(s);
          setPillAppearance(parsed);
          window.kaonaElectron?.setPillAnchor?.(parsed.pill_screen_anchor);
        }
      })
      .catch(() => {});
    apiFetch("/api/context-basket")
      .then((res: any) => {
        if (typeof res?.count === "number") setContextBasketCount(res.count);
      })
      .catch(() => {});
  }, [wsSyncTick]);

  useEffect(() => {
    let ws: WebSocket | null = null;
    let reconnectTimer: number | null = null;
    let resetIdleTimer: number | null = null;

    const connect = () => {
      ws = openEngineSocket();

      ws.onmessage = (ev) => {
        try {
          const data = JSON.parse(ev.data);
          if (data.type === "connected") {
            setState(data.state || "idle");
            setMode(data.mode || "dictation");
            setWsSyncTick((t) => t + 1);
            if (data.recoverable?.id && (Date.now() - (data.recoverable.timestamp_ms || 0)) < 600000) {
              setRecoverableToast(data.recoverable);
            }
            if (data.detected_call?.app_name) {
              setDetectedCall(data.detected_call);
            }
          } else if (data.type === "reload_renderer") {
            window.location.reload();
          } else if (data.type === "call_detected") {
            if (data.call?.app_name) {
              setDetectedCall(data.call);
            }
          } else if (data.type === "call_dismissed") {
            setDetectedCall(null);
          } else if (data.type === "state_changed") {
            if (resetIdleTimer) window.clearTimeout(resetIdleTimer);

            if (data.state === "listening") {
              setState("listening");
              setRecoverableToast(null);
              setUnfocusedNotepad(null);
              setRephraseVersions([]);
              setLiveTranscript("");
              setLiveCommitted("");
              setLivePartial("");
              setLiveCorrected(false);
              setElapsedSec(0);
              setMode(data.mode || "dictation");
              setSubDictationInConf(Boolean(data.sub_dictation_in_conference));
              if (data.app_name) setAppName(data.app_name);
              if (data.style_name) setStyleName(data.style_name);
              playSoundCue("start");
            } else if (data.state === "processing") {
              setState("processing");
              if (data.mode) setMode(data.mode);
              setVariationIndex(Number(data.variation_index || 0));
              setSubDictationInConf(Boolean(data.sub_dictation_in_conference));
              if (data.app_name) setAppName(data.app_name);
              const nextStyle = data.raw_style_name ?? data.style_name;
              if (nextStyle !== undefined) setStyleName(nextStyle);
              playSoundCue("stop");
            } else if (data.state === "injected") {
              setState("injected");
              if (data.mode) setMode(data.mode);
              setVariationIndex(Number(data.variation_index || 0));
              setVariationStyleLabel(data.style_label || "");
              if (Array.isArray(data.versions_bar) && data.versions_bar.length > 1) {
                setRephraseVersions(data.versions_bar);
              }
              setSubDictationInConf(Boolean(data.sub_dictation_in_conference));
              setRecoverableToast(null);
              setRetrievingToast(false);
              setLiveTranscript("");
              setLiveCommitted("");
              setLivePartial("");
              setLastLatency(data.total_latency_ms || 0);
              setLastWordCount(data.entry?.word_count || 0);
              setBars(Array(16).fill(0.12));
              playSoundCue("done");
              if (!data.sub_dictation_in_conference) {
                resetIdleTimer = window.setTimeout(() => setState("idle"), 1850);
              }
            } else if (data.state === "cancelled") {
              setState("idle");
              setSubDictationInConf(false);
              setLiveTranscript("");
              setLiveCommitted("");
              setLivePartial("");
              setBars(Array(16).fill(0.12));
              if (data.recoverable?.id) {
                setRecoverableToast(data.recoverable);
              }
              playSoundCue("cancel");
            } else if (data.state === "error") {
              setState("error");
              setErrorMessage(data.error || "Aucune voix détectée");
              playSoundCue("error");
              setSubDictationInConf(false);
              setLiveTranscript("");
              setLiveCommitted("");
              setLivePartial("");
              if (data.recoverable?.id) {
                setRecoverableToast(data.recoverable);
              }
              resetIdleTimer = window.setTimeout(() => setState("idle"), 1800);
            } else {
              setState("idle");
              setSubDictationInConf(false);
              setLiveTranscript("");
              setLiveCommitted("");
              setLivePartial("");
              setBars(Array(16).fill(0.12));
              if (data.recoverable?.id) {
                setRecoverableToast(data.recoverable);
              }
            }
          } else if (data.type === "live_transcript") {
            if (typeof data.text === "string") {
              setLiveTranscript(data.text);
            }
            if (typeof data.committed === "string") {
              setLiveCommitted(data.committed);
            }
            if (typeof data.partial === "string") {
              setLivePartial(data.partial);
            }
            setLiveCorrected(Boolean(data.corrected));
          } else if (data.type === "mcp_speak_alert") {
            if (data.audio_base64) {
              try {
                const mime = data.audio_mime || "audio/wav";
                const a = new Audio(`data:${mime};base64,${data.audio_base64}`);
                a.play().catch(() => {});
              } catch {}
            }
          } else if (data.type === "recoverable_updated") {
            if (data.recoverable?.id) {
              setRecoverableToast(data.recoverable);
            }
          } else if (data.type === "recoverable_removed") {
            setRecoverableToast((prev) => (prev?.id === data.id ? null : prev));
          } else if (data.type === "recoverable_cleared") {
            setRecoverableToast(null);
          } else if (data.type === "context_updated" || data.type === "mode_promoted") {
            if (data.mode) setMode(data.mode);
            if (data.app_name) setAppName(data.app_name);
            if (data.style_name) setStyleName(data.style_name);
          } else if (data.type === "audio_level") {
            if (Array.isArray(data.bars) && data.bars.length === 16) {
              setBars(data.bars);
            }
          } else if (data.type === "auto_learn_candidate") {
            setEditingAutoLearn(false);
            setEditOriginal(data.original || "");
            setEditCorrected(data.corrected || "");
            setAutoLearn({
              id: data.id,
              original: data.original,
              corrected: data.corrected,
              autoSaved: Boolean(data.auto_saved),
            });
          } else if (data.type === "auto_learn_removed") {
            setEditingAutoLearn(false);
            setAutoLearn(null);
          } else if (data.type === "unfocused_dictation_notepad") {
            if (data.text) {
              setNotepadCopied(false);
              setUnfocusedNotepad({
                text: data.text,
                raw_text: data.raw_text,
                mode: data.mode,
                app_name: data.app_name || osText("Bureau Windows", "Bureau macOS", "Bureau Ubuntu"),
                entryId: data.entry?.id,
              });
            }
          } else if (data.type === "dismiss_floating_notepad") {
            setUnfocusedNotepad(null);
          } else if (data.type === "uipi_admin_blocked") {
            setUipiBlockedToast({
              app_name: data.app_name || "Fenêtre Admin",
              window_title: data.window_title,
              hwnd: data.hwnd,
            });
          } else if (data.type === "uipi_bridge_updated") {
            if (data.status?.bridge_running) {
              setUipiBlockedToast(null);
            }
          } else if (data.type === "vision_aware_toggled") {
            setVisionAwareActive(Boolean(data.active));
          } else if (data.type === "context_basket_updated") {
            setContextBasketCount(Number(data.count || 0));
          } else if (data.type === "conference_bookmark_added") {
            const tsLbl = data.bookmark?.timestamp_label || "00:00";
            setBookmarkFlash(tsLbl);
            window.setTimeout(() => setBookmarkFlash(null), 2300);
          } else if (data.type === "selection_qa_popup") {
            if (data.answer) {
              setQaCopied(false);
              setSelectionQaPopup({
                question: data.question || "",
                selected_text: data.selected_text || "",
                answer: data.answer,
                provider: data.provider,
                model: data.model,
                latency_ms: data.latency_ms,
              });
            }
          } else if (data.type === "email_reply_generated") {
            if (data.result?.reply_body) {
              setEmailCopied(false);
              setEmailRegenerating(false);
              setEmailReplyPopup(null);
              if ((window.kaonaElectron as any)?.openReplyWindow) {
                (window.kaonaElectron as any).openReplyWindow(data.result);
              }
            }
          } else if (data.type === "reload_window") {
            window.location.reload();
          } else if (data.type === "pill_drag_finished") {
            dragRef.current.dragging = false;
            if (data.moved) {
              dragRef.current.moved = true;
              window.setTimeout(() => {
                dragRef.current.moved = false;
              }, 160);
            }
          } else if (data.type === "pill_move_by") {
            if ((window.kaonaElectron as any)?.movePillBy) {
              (window.kaonaElectron as any).movePillBy(
                typeof data.dx === "number" ? data.dx : undefined,
                typeof data.dy === "number" ? data.dy : undefined,
                true,
                typeof data.x === "number" ? data.x : undefined,
                typeof data.y === "number" ? data.y : undefined,
                Boolean(data.reset)
              );
            }
            if (typeof data.anchor === "string" && data.anchor) {
              window.kaonaElectron?.setPillAnchor?.(data.anchor);
            }
          } else if (data.type === "settings_updated") {
            syncFromSettingsPayload(data.settings);
            // A new push-to-talk shows at once, not after a restart (blank = the default).
            if (data.settings && "shortcut_ptt" in data.settings) {
              setShortcutLabel(keyLabel(data.settings.shortcut_ptt || "RightCtrl"));
            }
            if (data.settings?.show_pill_outside_dictation !== undefined) {
              setOledAutoHide(!Boolean(data.settings.show_pill_outside_dictation));
            } else if (data.settings?.oled_auto_hide !== undefined) {
              setOledAutoHide(Boolean(data.settings.oled_auto_hide));
            }
            if (data.settings?.show_pill_in_dictation !== undefined) {
              setShowPillInDictation(Boolean(data.settings.show_pill_in_dictation));
            }
            if (data.settings?.show_pill_in_conference !== undefined) {
              setShowPillInConference(Boolean(data.settings.show_pill_in_conference));
            }
            if (data.settings?.streamer_discreet_mode !== undefined) {
              setStreamerDiscreetMode(Boolean(data.settings.streamer_discreet_mode));
            }
            if (data.settings?.whispering_mode !== undefined) {
              setWhisperingMode(Boolean(data.settings.whispering_mode));
            }
            if (data.settings?.live_pill_streaming !== undefined) {
              setLivePillStreaming(Boolean(data.settings.live_pill_streaming));
            }
            if (data.settings?.live_cursor_typing !== undefined) {
              setLiveCursorTyping(Boolean(data.settings.live_cursor_typing));
            }
            if (data.settings) {
              const parsed = extractPillAppearanceFromSettings(data.settings);
              setPillAppearance((prev) => {
                if (parsed.pill_screen_anchor && parsed.pill_screen_anchor !== prev.pill_screen_anchor) {
                  window.kaonaElectron?.setPillAnchor?.(parsed.pill_screen_anchor);
                }
                return parsed;
              });
            }
          }
        } catch {
          // Ignore malformed WS packets
        }
      };

      ws.onclose = () => {
        reconnectTimer = window.setTimeout(connect, 1000);
      };
    };

    connect();
    return () => {
      if (reconnectTimer) window.clearTimeout(reconnectTimer);
      if (resetIdleTimer) window.clearTimeout(resetIdleTimer);
      if (ws) ws.close();
    };
  }, []);

  useEffect(() => {
    if (rephraseVersions.length === 0 || hovered) return;
    const t = window.setTimeout(() => setRephraseVersions([]), 9000);
    return () => window.clearTimeout(t);
  }, [rephraseVersions, hovered]);

  useEffect(() => {
    if (!autoLearn || editingAutoLearn || hovered || state !== "idle") return;
    const t = window.setTimeout(() => {
      setEditingAutoLearn(false);
      setAutoLearn(null);
    }, 22000);
    return () => window.clearTimeout(t);
  }, [autoLearn, editingAutoLearn, hovered, state]);

  useEffect(() => {
    if (!recoverableToast || retrievingToast) return;
    const t = window.setTimeout(() => setRecoverableToast(null), 14000);
    return () => window.clearTimeout(t);
  }, [recoverableToast, retrievingToast]);

  useEffect(() => {
    if (!uipiBlockedToast || enablingUipi || hovered) return;
    const t = window.setTimeout(() => setUipiBlockedToast(null), 13000);
    return () => window.clearTimeout(t);
  }, [uipiBlockedToast, enablingUipi, hovered]);

  useEffect(() => {
    if (state !== "listening") return;
    const t = window.setInterval(() => {
      setElapsedSec((prev) => prev + 1);
    }, 1000);
    return () => window.clearInterval(t);
  }, [state]);

  // Safety watchdog: never let the pill stay stuck on "Nettoyage IA…" for more than 10 seconds
  useEffect(() => {
    if (state !== "processing") return;
    const t = window.setTimeout(async () => {
      setState("idle");
      try {
        const recs = await apiFetch<any[]>("/api/recovery?limit=1");
        if (Array.isArray(recs) && recs[0]?.id) {
          setRecoverableToast(recs[0]);
        }
      } catch {}
    }, 10000);
    return () => window.clearTimeout(t);
  }, [state]);

  const isHiddenByModeSetting =
    streamerDiscreetMode ||
    mode === "voice_companion" ||
    (state !== "idle" &&
      (mode === "conference" ? !showPillInConference : !showPillInDictation));

  useEffect(() => {
    const showVisualOverlay =
      (!isHiddenByModeSetting && (state !== "idle" || !oledAutoHide)) ||
      Boolean(autoLearn) ||
      Boolean(recoverableToast) ||
      Boolean(detectedCall) ||
      Boolean(uipiBlockedToast) ||
      Boolean(unfocusedNotepad) ||
      Boolean(selectionQaPopup) ||
      Boolean(emailReplyPopup) ||
      rephraseVersions.length > 1;
    (window.kaonaElectron as any)?.setPillActiveOverlay?.(showVisualOverlay);

    const syncHitRects = () => {
      const root = rootRef.current;
      if (!root || !showVisualOverlay) {
        (window.kaonaElectron as any)?.setPillHitRects?.([]);
        apiFetch("/api/pill/hit-rects", {
          method: "POST",
          body: JSON.stringify({
            active: false,
            rects: [],
            viewport_w: window.innerWidth,
            viewport_h: window.innerHeight,
          }),
        }).catch(() => {});
        return;
      }
      const nodes = root.querySelectorAll<HTMLElement>("[data-pill-hit]");
      const rects: { x: number; y: number; w: number; h: number }[] = [];
      nodes.forEach((el) => {
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return;
        const kind = el.getAttribute("data-pill-hit");
        const inset = kind === "popup" ? 2 : 0;
        rects.push({
          x: Math.round(r.left + inset),
          y: Math.round(r.top + inset),
          w: Math.max(4, Math.round(r.width - inset * 2)),
          h: Math.max(4, Math.round(r.height - inset * 2)),
        });
      });
      (window.kaonaElectron as any)?.setPillHitRects?.(rects);
      apiFetch("/api/pill/hit-rects", {
        method: "POST",
        body: JSON.stringify({
          active: true,
          rects,
          viewport_w: window.innerWidth,
          viewport_h: window.innerHeight,
        }),
      }).catch(() => {});
    };

    const raf = window.requestAnimationFrame(syncHitRects);
    const t2 = window.setTimeout(syncHitRects, 140);
    let ro: ResizeObserver | null = null;
    let mo: MutationObserver | null = null;
    if (rootRef.current && showVisualOverlay) {
      try {
        ro = new ResizeObserver(() => window.requestAnimationFrame(syncHitRects));
        ro.observe(rootRef.current);
        mo = new MutationObserver(() => window.requestAnimationFrame(syncHitRects));
        mo.observe(rootRef.current, { childList: true, subtree: true });
      } catch {}
    }
    return () => {
      window.cancelAnimationFrame(raf);
      window.clearTimeout(t2);
      if (ro) ro.disconnect();
      if (mo) mo.disconnect();
    };
  }, [
    state,
    mode,
    oledAutoHide,
    autoLearn,
    editingAutoLearn,
    recoverableToast,
    detectedCall,
    uipiBlockedToast,
    unfocusedNotepad,
    selectionQaPopup,
    emailReplyPopup,
    rephraseVersions,
    isHiddenByModeSetting,
    streamerDiscreetMode,
    hovered,
    bookmarkFlash,
    liveTranscript,
    livePillStreaming,
    pillAppearance,
    wsSyncTick,
  ]);

  const handleMouseEnter = () => {
    setHovered(true);
  };

  const handleMouseLeave = () => {
    if (!dragRef.current.dragging) {
      setHovered(false);
    }
  };

  const onMouseDownDrag = (e: React.MouseEvent) => {
    if (e.button !== 0) return;
    const targetEl = e.target as HTMLElement;
    if (targetEl.closest("[data-no-drag], input, textarea, select, a")) return;

    dragRef.current = {
      dragging: true,
      moved: false,
      startX: e.screenX,
      startY: e.screenY,
      lastX: e.screenX,
      lastY: e.screenY,
    };

    const hasNativeDrag = typeof window.kaonaElectron?.startPillDrag === "function";
    if (hasNativeDrag) {
      window.kaonaElectron?.startPillDrag?.();
    } else {
      apiFetch("/api/pill/move", {
        method: "POST",
        body: JSON.stringify({ dragging: true }),
      }).catch(() => {});
    }

    const dpr = window.devicePixelRatio || 1;
    const onMove = (me: MouseEvent) => {
      if (!dragRef.current.dragging) return;
      const totalDist = Math.hypot(me.screenX - dragRef.current.startX, me.screenY - dragRef.current.startY);
      if (!dragRef.current.moved && totalDist < 5) return;
      dragRef.current.moved = true;

      if (hasNativeDrag) {
        // Native 85 FPS Win32 / Cocoa cursor-delta loop moves the physical window with zero DPI drift
        return;
      }

      const dx = me.screenX - dragRef.current.lastX;
      const dy = me.screenY - dragRef.current.lastY;
      dragRef.current.lastX = me.screenX;
      dragRef.current.lastY = me.screenY;
      if (dx === 0 && dy === 0) return;

      apiFetch("/api/pill/move", {
        method: "POST",
        body: JSON.stringify({
          dx: Math.round(dx * dpr),
          dy: Math.round(dy * dpr),
          dragging: true,
        }),
      }).catch(() => {});
    };

    const onUp = () => {
      const wasMoved = dragRef.current.moved;
      dragRef.current.dragging = false;
      window.removeEventListener("mousemove", onMove);
      window.removeEventListener("mouseup", onUp);
      window.removeEventListener("blur", onUp);

      if (hasNativeDrag) {
        window.kaonaElectron?.endPillDrag?.(wasMoved);
      } else {
        apiFetch("/api/pill/move", {
          method: "POST",
          body: JSON.stringify({ dragging: false, save: wasMoved }),
        }).catch(() => {});
      }

      if (wasMoved) {
        window.setTimeout(() => {
          dragRef.current.moved = false;
        }, 140);
      }
    };

    window.addEventListener("mousemove", onMove);
    window.addEventListener("mouseup", onUp);
    window.addEventListener("blur", onUp);
  };

  const toggleHandsfree = async () => {
    if (dragRef.current.moved) return;
    await apiFetch("/api/dictation/toggle-handsfree", { method: "POST" });
  };

  const stopDictation = async () => {
    await apiFetch("/api/dictation/stop", { method: "POST" });
  };

  // A conference ends by being saved and summarised (POST /api/conferences/stop), never pasted.
  const endConference = async () => {
    await apiFetch("/api/conferences/stop", { method: "POST" });
  };

  const cancelDictation = async () => {
    await apiFetch("/api/dictation/cancel", { method: "POST" });
  };

  useEffect(() => {
    if (!unfocusedNotepad || hovered) return;
    const t = window.setTimeout(() => setUnfocusedNotepad(null), 14000);
    return () => window.clearTimeout(t);
  }, [unfocusedNotepad, hovered]);

  useEffect(() => {
    if (!selectionQaPopup || hovered) return;
    const t = window.setTimeout(() => setSelectionQaPopup(null), 18000);
    return () => window.clearTimeout(t);
  }, [selectionQaPopup, hovered]);

  const confirmAutoLearn = async () => {
    const snapshot = autoLearn;
    const wasEditing = editingAutoLearn;
    setEditingAutoLearn(false);
    setHovered(false);
    setAutoLearn(null);
    if (wasEditing) {
      (window.kaonaElectron as any)?.setPillFocusable?.(false);
    }
    if (!snapshot) return;
    if (!snapshot.autoSaved) {
      try {
        await apiFetch("/api/dictionary", {
          method: "POST",
          body: JSON.stringify({
            word: snapshot.original,
            replacement: snapshot.corrected,
            category: "learned",
          }),
        });
      } catch {}
    }
  };

  const startEditAutoLearn = () => {
    if (!autoLearn) return;
    setEditOriginal(autoLearn.original);
    setEditCorrected(autoLearn.corrected);
    setEditingAutoLearn(true);
    (window.kaonaElectron as any)?.setPillFocusable?.(true);
  };

  const saveEditedAutoLearn = async () => {
    const snapshot = autoLearn;
    setEditingAutoLearn(false);
    setHovered(false);
    setAutoLearn(null);
    (window.kaonaElectron as any)?.setPillFocusable?.(false);
    if (!snapshot) return;
    const w = editOriginal.trim() || snapshot.original;
    const r = editCorrected.trim() || snapshot.corrected;
    try {
      if (snapshot.id && w.toLowerCase() !== snapshot.original.toLowerCase()) {
        await apiFetch(
          `/api/dictionary/${encodeURIComponent(snapshot.id)}?word=${encodeURIComponent(snapshot.original)}`,
          { method: "DELETE" }
        );
      }
      await apiFetch("/api/dictionary", {
        method: "POST",
        body: JSON.stringify({
          word: w,
          replacement: r,
          category: "learned",
        }),
      });
    } catch {}
  };

  const undoAutoLearn = async () => {
    const snapshot = autoLearn;
    const wasEditing = editingAutoLearn;
    // Optimistically dismiss popup immediately (0 ms delay)
    setEditingAutoLearn(false);
    setHovered(false);
    setAutoLearn(null);
    if (wasEditing) {
      (window.kaonaElectron as any)?.setPillFocusable?.(false);
    }
    if (!snapshot) return;
    try {
      if (snapshot.autoSaved || snapshot.id) {
        const targetKey = encodeURIComponent(snapshot.id || snapshot.original);
        const wordParam = encodeURIComponent(snapshot.original || "");
        await apiFetch(`/api/dictionary/${targetKey}?word=${wordParam}`, {
          method: "DELETE",
        });
      } else {
        await apiFetch("/api/dictionary/auto-learn/ignore", {
          method: "POST",
          body: JSON.stringify({
            original: snapshot.original || "",
            corrected: snapshot.corrected || "",
          }),
        });
      }
    } catch {}
  };

  const handleRetrieveFromPill = async () => {
    if (!recoverableToast || retrievingToast) return;
    setRetrievingToast(true);
    setState("processing");
    try {
      const entry = await apiFetch(`/api/recovery/${recoverableToast.id}/retrieve?inject=true`, {
        method: "POST",
      });
      if (entry?.polished_text) {
        try {
          await navigator.clipboard.writeText(entry.polished_text);
        } catch {
          // clipboard handled by backend injection
        }
      }
      setRecoverableToast(null);
    } catch {
      setState("idle");
    } finally {
      setRetrievingToast(false);
    }
  };

  // LG OLED & Streamer/Discreet Protection: Render 0 pixels when hidden and no toast is active
  if (
    ((state === "idle" && oledAutoHide) || isHiddenByModeSetting) &&
    !autoLearn &&
    !recoverableToast &&
    !detectedCall &&
    !uipiBlockedToast &&
    !unfocusedNotepad &&
    !selectionQaPopup &&
    !emailReplyPopup &&
    rephraseVersions.length <= 1
  ) {
    return <div ref={rootRef} className="w-screen h-screen bg-transparent pointer-events-none" />;
  }

  const isExpanded = state !== "idle" || hovered;
  const visuals = computePillVisuals(pillAppearance, state);
  const isTopAnchored = pillAppearance.pill_screen_anchor.startsWith("top-");
  const rootAlignClass = isTopAnchored
    ? "justify-start pt-3.5"
    : pillAppearance.pill_caption_position === "below"
    ? "justify-end pb-[74px]"
    : "justify-end pb-5";

  const showLiveBubble =
    !isHiddenByModeSetting &&
    livePillStreaming &&
    pillAppearance.live_pill_streaming &&
    state === "listening" &&
    Boolean(liveTranscript);

  const renderLiveTranscriptText = () => (
    <span className="line-clamp-2 break-words text-left">
      {liveCommitted || livePartial ? (
        <>
          {liveCommitted && (
            <span style={{ color: visuals.textPrimaryColor, opacity: 0.92 }}>
              {liveCommitted.length > 110 ? `…${liveCommitted.slice(-110)}` : liveCommitted}{" "}
            </span>
          )}
          {livePartial && (
            <span style={{ color: visuals.partialTextColor }} className="font-medium">
              {livePartial.length > 80 ? `…${livePartial.slice(-80)}` : livePartial}
            </span>
          )}
        </>
      ) : liveTranscript.length > 110 ? (
        `…${liveTranscript.slice(-110)}`
      ) : (
        liveTranscript
      )}
    </span>
  );

  return (
    <div
      ref={rootRef}
      className={`w-screen h-screen flex flex-col items-center ${rootAlignClass} px-3 bg-transparent select-none overflow-visible pointer-events-none`}
    >
      {/* Feature #3: Mode Sélection + Question Flash (Explain / Ask In-Place without overwriting selected text) */}
      {selectionQaPopup && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 w-[550px] max-w-[95vw] rounded-2xl bg-[#141413]/97 border border-sky-400/45 p-3.5 text-xs text-[#faf9f7] backdrop-blur-xl shadow-2xl flex flex-col gap-2 pointer-events-auto"
        >
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-2 min-w-0">
              <span className="w-6 h-6 rounded-lg bg-sky-500/20 border border-sky-400/40 flex items-center justify-center text-sky-300 shrink-0">
                <HelpCircle className="w-3.5 h-3.5" />
              </span>
              <div className="min-w-0">
                <div className="font-semibold text-[#faf9f7] text-[11.5px] flex items-center gap-1.5 truncate">
                  <span>Réponse Flash sur la sélection</span>
                  <span className="text-[10px] px-1.5 py-0.5 rounded-full bg-sky-500/20 text-sky-200 border border-sky-400/30 font-medium">
                    Texte non écrasé • {selectionQaPopup.latency_ms || 0} ms
                  </span>
                </div>
              </div>
            </div>
            <div className="flex items-center gap-1.5 shrink-0">
              <button
                type="button"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(selectionQaPopup.answer);
                  } catch {}
                  setQaCopied(true);
                  window.setTimeout(() => setQaCopied(false), 1200);
                }}
                className="px-2.5 py-1 rounded-lg bg-[#efefc9] hover:bg-white text-[#141413] font-semibold flex items-center gap-1 cursor-pointer transition-colors"
              >
                {qaCopied ? (
                  <>
                    <Check className="w-3.5 h-3.5 text-emerald-700" /> Copié !
                  </>
                ) : (
                  <>
                    <Copy className="w-3.5 h-3.5" /> Copier
                  </>
                )}
              </button>
              <button
                type="button"
                onClick={async () => {
                  const ans = selectionQaPopup.answer;
                  setSelectionQaPopup(null);
                  try {
                    await apiFetch("/api/email-reply/paste", {
                      method: "POST",
                      body: JSON.stringify({ reply_text: ans }),
                    });
                  } catch {}
                }}
                className="px-2.5 py-1 rounded-lg bg-emerald-500/20 hover:bg-emerald-500/35 border border-emerald-400/40 text-emerald-200 font-semibold flex items-center gap-1 cursor-pointer transition-colors"
                title="Remplacer la sélection par cette réponse"
              >
                <Check className="w-3.5 h-3.5" /> Remplacer
              </button>
              <button
                type="button"
                onClick={() => setSelectionQaPopup(null)}
                className="w-6 h-6 rounded-lg bg-white/8 hover:bg-white/16 flex items-center justify-center text-[#9d9c98] hover:text-white cursor-pointer"
                title="Fermer"
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </div>
          </div>
          <div className="max-h-[92px] overflow-y-auto rounded-xl bg-black/45 border border-white/10 px-3 py-2 text-[11.5px] leading-relaxed text-[#deddd7] select-text whitespace-pre-wrap">
            {selectionQaPopup.answer}
          </div>
        </div>
      )}

      {/* Feature #6: Mode Réponse E-mail Intelligente (Alt+M) Floating Card with 1-Click Tones & Intentions */}
      {emailReplyPopup && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 w-[580px] max-w-[95vw] rounded-2xl bg-[#0e1017]/98 border border-[#c4a8ff]/45 p-3.5 text-xs text-[#f5f6fa] backdrop-blur-xl shadow-2xl flex flex-col gap-2 pointer-events-auto"
        >
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-2 min-w-0">
              <span className="w-6 h-6 rounded-lg bg-[#c4a8ff]/20 border border-[#c4a8ff]/40 flex items-center justify-center text-[#c4a8ff] shrink-0">
                <Mail className="w-3.5 h-3.5" />
              </span>
              <div className="min-w-0">
                <div className="font-semibold text-[#f5f6fa] text-[11.5px] flex items-center gap-1.5 truncate">
                  <span>Réponse E-mail IA (Alt+M)</span>
                  {emailReplyPopup.sender_name && (
                    <span className="text-[10px] px-1.5 py-0.5 rounded-full bg-[#c4a8ff]/20 text-[#e4d5ff] border border-[#c4a8ff]/35 font-medium truncate">
                      À : {emailReplyPopup.sender_name}
                    </span>
                  )}
                  {emailRegenerating && (
                    <Loader2 className="w-3.5 h-3.5 text-[#c4a8ff] animate-spin shrink-0" />
                  )}
                </div>
              </div>
            </div>
            <div className="flex items-center gap-1.5 shrink-0">
              <button
                type="button"
                onClick={async () => {
                  const body = emailReplyPopup.reply_body;
                  setEmailReplyPopup(null);
                  try {
                    await apiFetch("/api/email-reply/paste", {
                      method: "POST",
                      body: JSON.stringify({ reply_text: body }),
                    });
                  } catch {}
                }}
                className="px-2.5 py-1 rounded-lg bg-emerald-400 hover:bg-emerald-300 text-[#0b0c10] font-semibold flex items-center gap-1 cursor-pointer transition-colors"
                title="Coller directement dans la messagerie"
              >
                <Check className="w-3.5 h-3.5" /> Coller dans le mail
              </button>
              <button
                type="button"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(emailReplyPopup.reply_body);
                  } catch {}
                  setEmailCopied(true);
                  window.setTimeout(() => setEmailCopied(false), 1200);
                }}
                className="px-2.5 py-1 rounded-lg bg-gradient-to-br from-[#c4a8ff] to-[#8fd3ff] hover:opacity-95 text-[#0b0c10] font-semibold flex items-center gap-1 cursor-pointer transition-opacity"
              >
                {emailCopied ? (
                  <>
                    <Check className="w-3.5 h-3.5 text-emerald-900" /> Copié !
                  </>
                ) : (
                  <>
                    <Copy className="w-3.5 h-3.5" /> Copier
                  </>
                )}
              </button>
              <button
                type="button"
                onClick={() => {
                  setEmailReplyPopup(null);
                  window.kaonaElectron?.openDashboard();
                }}
                className="px-2 py-1 rounded-lg bg-white/10 hover:bg-white/18 text-[#f5f6fa] font-medium flex items-center gap-1 cursor-pointer transition-colors"
                title="Ouvrir l'atelier Réponse E-mail dans Kaona Flow"
              >
                <LayoutDashboard className="w-3.5 h-3.5" />
              </button>
              <button
                type="button"
                onClick={() => setEmailReplyPopup(null)}
                className="w-6 h-6 rounded-lg bg-white/8 hover:bg-white/16 flex items-center justify-center text-[#9ba1b3] hover:text-white cursor-pointer"
                title="Fermer"
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </div>
          </div>

          {/* 1-Click Quick Intentions & Tones right inside the Floating Pill */}
          <div className="flex flex-wrap items-center gap-1 pt-0.5">
            {[
              { id: "auto", label: "Auto" },
              { id: "accept", label: "Accepter" },
              { id: "schedule", label: "Créneau" },
              { id: "clarify", label: "Précisions" },
              { id: "acknowledge", label: "Accuser réception" },
              { id: "decline", label: "Décliner" },
            ].map((it) => {
              const active = (emailReplyPopup.reply_intent || "auto") === it.id;
              return (
                <button
                  key={it.id}
                  type="button"
                  disabled={emailRegenerating}
                  onClick={async () => {
                    setEmailRegenerating(true);
                    try {
                      await apiFetch("/api/email-reply/generate", {
                        method: "POST",
                        body: JSON.stringify({
                          email_text: emailReplyPopup.email_text || "",
                          tone: emailReplyPopup.tone || "professional",
                          reply_intent: it.id,
                          sender_name: emailReplyPopup.sender_name || "",
                          subject: emailReplyPopup.suggested_subject || "",
                        }),
                      });
                    } catch {
                      setEmailRegenerating(false);
                    }
                  }}
                  className={`px-2 py-0.5 rounded-md text-[10.5px] font-medium cursor-pointer transition-all ${
                    active
                      ? "bg-[#c4a8ff]/25 border border-[#c4a8ff]/60 text-[#f5f6fa]"
                      : "bg-white/6 hover:bg-white/12 border border-white/10 text-[#9ba1b3] hover:text-white"
                  }`}
                >
                  {it.label}
                </button>
              );
            })}
            <span className="h-3 w-[1px] bg-white/15 mx-0.5" />
            {[
              { id: "professional", label: "Pro" },
              { id: "friendly", label: "Cordial" },
              { id: "concise", label: "Concis" },
              { id: "formal", label: "Formel" },
              { id: "english", label: "EN" },
            ].map((tn) => {
              const active = (emailReplyPopup.tone || "professional") === tn.id;
              return (
                <button
                  key={tn.id}
                  type="button"
                  disabled={emailRegenerating}
                  onClick={async () => {
                    setEmailRegenerating(true);
                    try {
                      await apiFetch("/api/email-reply/generate", {
                        method: "POST",
                        body: JSON.stringify({
                          email_text: emailReplyPopup.email_text || "",
                          tone: tn.id,
                          reply_intent: emailReplyPopup.reply_intent || "auto",
                          sender_name: emailReplyPopup.sender_name || "",
                          subject: emailReplyPopup.suggested_subject || "",
                        }),
                      });
                    } catch {
                      setEmailRegenerating(false);
                    }
                  }}
                  className={`px-2 py-0.5 rounded-md text-[10.5px] font-medium cursor-pointer transition-all ${
                    active
                      ? "bg-[#8fd3ff]/25 border border-[#8fd3ff]/60 text-[#f5f6fa]"
                      : "bg-white/6 hover:bg-white/12 border border-white/10 text-[#9ba1b3] hover:text-white"
                  }`}
                >
                  {tn.label}
                </button>
              );
            })}
          </div>

          <div className="max-h-[84px] overflow-y-auto rounded-xl bg-black/50 border border-white/10 px-3 py-2 text-[11.5px] leading-relaxed text-[#e2e5ef] select-text whitespace-pre-wrap">
            {emailReplyPopup.reply_body}
          </div>
        </div>
      )}

      {/* Feature #1: Sélecteur Rapide de Variantes Alt+; (`Original | #1 | #2 | #3...`) */}
      {rephraseVersions.length > 1 && state !== "listening" && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2 flex items-center gap-1.5 px-3 py-1 rounded-full bg-[#141413]/96 border border-[#efefc9]/35 text-[11px] text-[#faf9f7] backdrop-blur-md shadow-xl pointer-events-auto"
        >
          <RotateCcw className="w-3 h-3 text-[#efefc9] shrink-0" />
          <span className="text-[#9d9c98] text-[10.5px] mr-0.5">Variantes (Alt+;) :</span>
          {rephraseVersions.map((ver) => (
            <button
              key={ver.pos}
              type="button"
              onClick={async () => {
                try {
                  await apiFetch("/api/dictation/quick-rephrase/select-version", {
                    method: "POST",
                    body: JSON.stringify({ version_pos: ver.pos }),
                  });
                } catch {}
              }}
              className={`px-2 py-0.5 rounded-full font-semibold cursor-pointer transition-colors ${
                ver.is_active
                  ? "bg-[#efefc9] text-[#141413]"
                  : "bg-white/10 hover:bg-white/20 text-[#deddd7]"
              }`}
              title={ver.text}
            >
              {ver.label}
            </button>
          ))}
          <button
            type="button"
            onClick={async () => {
              try {
                await apiFetch("/api/dictation/quick-rephrase", { method: "POST" });
              } catch {}
            }}
            className="px-2 py-0.5 rounded-full bg-fuchsia-500/20 hover:bg-fuchsia-500/35 border border-fuchsia-400/40 text-fuchsia-200 font-semibold cursor-pointer transition-colors flex items-center gap-0.5"
            title="Générer une nouvelle reformulation (Alt+;)"
          >
            <Plus className="w-2.5 h-2.5" /> Nouvelle
          </button>
          <button
            type="button"
            onClick={() => setRephraseVersions([])}
            className="text-[#9d9c98] hover:text-white cursor-pointer ml-0.5"
            title="Masquer"
          >
            <X className="w-3 h-3" />
          </button>
        </div>
      )}
      {/* Floating Temporary Notepad Widget (ONLY shown when a dictation finishes and no text input was focused) */}
      {unfocusedNotepad && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 w-[540px] max-w-[95vw] rounded-2xl bg-[#141413]/97 border border-[#efefc9]/40 p-3.5 text-xs text-[#faf9f7] backdrop-blur-xl shadow-2xl flex flex-col gap-2 pointer-events-auto"
        >
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-2">
              <span className="w-6 h-6 rounded-lg bg-[#efefc9]/15 border border-[#efefc9]/35 flex items-center justify-center text-[#efefc9] shrink-0">
                <FileText className="w-3.5 h-3.5" />
              </span>
              <div>
                <div className="font-semibold text-[#faf9f7] text-[11.5px] flex items-center gap-1.5">
                  <span>Bloc-notes temporaire</span>
                  <span className="text-[10px] px-1.5 py-0.5 rounded-full bg-emerald-500/20 text-emerald-300 border border-emerald-500/30 font-medium">
                    Aucun champ texte détecté ({unfocusedNotepad.app_name})
                  </span>
                </div>
              </div>
            </div>
            <div className="flex items-center gap-1.5">
              <button
                type="button"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(unfocusedNotepad.text);
                  } catch {}
                  if (unfocusedNotepad.entryId) {
                    try {
                      await apiFetch(`/api/history/${unfocusedNotepad.entryId}/copy`, { method: "POST" });
                    } catch {}
                  }
                  setNotepadCopied(true);
                  window.setTimeout(() => {
                    setUnfocusedNotepad(null);
                    setNotepadCopied(false);
                  }, 650);
                }}
                className="px-3 py-1 rounded-lg bg-[#efefc9] hover:bg-white text-[#141413] font-semibold flex items-center gap-1.5 cursor-pointer transition-colors"
              >
                {notepadCopied ? (
                  <>
                    <Check className="w-3.5 h-3.5 text-emerald-700" /> Copié !
                  </>
                ) : (
                  <>
                    <Copy className="w-3.5 h-3.5" /> Copier le texte
                  </>
                )}
              </button>
              <button
                type="button"
                onClick={async () => {
                  setUnfocusedNotepad(null);
                  try {
                    await apiFetch("/api/dictation/paste-last", { method: "POST" });
                  } catch {}
                }}
                className="px-2.5 py-1 rounded-lg bg-emerald-500/20 hover:bg-emerald-500/35 border border-emerald-400/40 text-emerald-200 font-semibold flex items-center gap-1 cursor-pointer transition-colors"
                title="Coller directement dans la dernière fenêtre active"
              >
                <Check className="w-3.5 h-3.5" /> Coller dans la fenêtre
              </button>
              <button
                type="button"
                onClick={() => {
                  setUnfocusedNotepad(null);
                  window.kaonaElectron?.openDashboard();
                }}
                className="px-2.5 py-1 rounded-lg bg-white/10 hover:bg-white/18 text-[#faf9f7] font-medium flex items-center gap-1 cursor-pointer transition-colors"
                title="Ouvrir dans Kaona Flow"
              >
                <LayoutDashboard className="w-3.5 h-3.5" /> Dashboard
              </button>
              <button
                type="button"
                onClick={() => setUnfocusedNotepad(null)}
                className="w-6 h-6 rounded-lg bg-white/8 hover:bg-white/16 flex items-center justify-center text-[#9d9c98] hover:text-white cursor-pointer"
                title="Fermer"
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </div>
          </div>
          <div className="max-h-[76px] overflow-y-auto rounded-xl bg-black/40 border border-white/10 px-3 py-2 text-[11.5px] leading-relaxed text-[#deddd7] select-text whitespace-pre-wrap">
            {unfocusedNotepad.text}
          </div>
        </div>
      )}
      {/* Windows UIPI Elevated Target Window Toast (Deliverable #2) */}
      {uipiBlockedToast && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 flex items-center gap-2.5 px-4 py-1.5 rounded-full bg-[#141413]/96 pill-ambient-hover text-xs text-[#faf9f7] backdrop-blur-md whitespace-nowrap border border-amber-400/45 shadow-xl pointer-events-auto"
        >
          <ShieldCheck className="w-3.5 h-3.5 text-amber-300 shrink-0" />
          <span className="text-[#deddd7]">
            {lang === "fr" ? (
              <>
                Fenêtre Admin (<strong className="text-white">{uipiBlockedToast.app_name}</strong>) • Texte copié (
                <kbd className="px-1 py-0.5 rounded bg-white/10 font-mono text-[10px]">Ctrl+V</kbd>)
              </>
            ) : (
              <>
                Admin Window (<strong className="text-white">{uipiBlockedToast.app_name}</strong>) • Copied (
                <kbd className="px-1 py-0.5 rounded bg-white/10 font-mono text-[10px]">Ctrl+V</kbd>)
              </>
            )}
          </span>
          <button
            type="button"
            disabled={enablingUipi}
            onClick={async () => {
              setEnablingUipi(true);
              try {
                await apiFetch("/api/win32/uipi/enable", { method: "POST" });
                setUipiBlockedToast(null);
              } catch {
                // UAC cancelled; keep toast dismissable
              } finally {
                setEnablingUipi(false);
              }
            }}
            className="px-3 py-0.5 rounded-full bg-amber-300 hover:bg-amber-200 text-[#141413] font-semibold flex items-center gap-1 cursor-pointer transition-colors disabled:opacity-60"
            title={
              lang === "fr"
                ? "Active le pont Haute-Intégrité une seule fois (zéro UAC aux prochains démarrages)"
                : "Enable persistent Zero-UAC High-Integrity injection bridge"
            }
          >
            {enablingUipi ? (
              <>
                <Loader2 className="w-3 h-3 animate-spin" /> UAC…
              </>
            ) : (
              <span>{lang === "fr" ? "Activer l'injection Admin" : "Enable Admin Paste"}</span>
            )}
          </button>
          <button
            type="button"
            onClick={() => setUipiBlockedToast(null)}
            className="text-[#9d9c98] hover:text-white cursor-pointer"
            title={lang === "fr" ? "Masquer" : "Dismiss"}
          >
            <X className="w-3.5 h-3.5" />
          </button>
        </div>
      )}
      {/* Automatic Call Detection Toast (Discord / WhatsApp / Zoom / Meet / Teams) */}
      {detectedCall && state === "idle" && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 flex items-center gap-2.5 px-4 py-1.5 rounded-full bg-[#141413]/96 pill-ambient-hover text-xs text-[#faf9f7] backdrop-blur-md whitespace-nowrap border border-emerald-400/40 shadow-xl pointer-events-auto"
        >
          <span className="w-2 h-2 rounded-full bg-emerald-400 animate-pulse shrink-0" />
          <span className="text-[#deddd7]">
            Appel <strong className="text-white">{detectedCall.app_name}</strong> détecté
          </span>
          <button
            type="button"
            onClick={async () => {
              const appLabel = detectedCall.app_name;
              setDetectedCall(null);
              try {
                await apiFetch("/api/conferences/start", {
                  method: "POST",
                  body: JSON.stringify({
                    title: `Appel ${appLabel}`,
                    participants: ["Vous", "Interlocuteur 2"],
                  }),
                });
              } catch {}
            }}
            className="px-3 py-0.5 rounded-full bg-emerald-400 hover:bg-emerald-300 text-[#141413] font-semibold flex items-center gap-1 cursor-pointer transition-colors"
          >
            <Mic className="w-3 h-3" /> Activer Mode Conférence
          </button>
          <button
            type="button"
            onClick={async () => {
              setDetectedCall(null);
              try {
                await apiFetch("/api/conferences/dismiss-call-prompt", { method: "POST" });
              } catch {}
            }}
            className="text-[#9d9c98] hover:text-white cursor-pointer"
            title="Ignorer pour cet appel"
          >
            <X className="w-3.5 h-3.5" />
          </button>
        </div>
      )}
      {/* Recoverable Dictation Floating Toast */}
      {recoverableToast && state === "idle" && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 flex items-center gap-2.5 px-4 py-1.5 rounded-full bg-[#141413]/95 pill-ambient-hover text-xs text-[#faf9f7] backdrop-blur-md whitespace-nowrap border border-[#efefc9]/30 shadow-xl pointer-events-auto"
        >
          <img src="./orb-soft.png" alt="" className="w-4 h-4 object-contain shrink-0" />
          <span className="text-[#deddd7]">
            Dictée interrompue ({Number(recoverableToast.duration_sec || 0).toFixed(1)}s)
          </span>
          <button
            onClick={handleRetrieveFromPill}
            disabled={retrievingToast}
            className="px-3 py-0.5 rounded-full bg-[#efefc9] hover:bg-white text-[#141413] font-semibold flex items-center gap-1 cursor-pointer transition-colors"
          >
            {retrievingToast ? (
              <>
                <Loader2 className="w-3 h-3 animate-spin" /> Récupération…
              </>
            ) : (
              <span>↻ Récupérer ma dictée</span>
            )}
          </button>
          <button
            onClick={() => setRecoverableToast(null)}
            className="text-[#9d9c98] hover:text-white cursor-pointer"
            title="Ignorer"
          >
            <X className="w-3.5 h-3.5" />
          </button>
        </div>
      )}
      {/* Auto-Learn Interactive Popup (Confirm / Edit / Undo) */}
      {autoLearn && (
        <div
          data-pill-hit="popup"
          onMouseEnter={handleMouseEnter}
          onMouseLeave={handleMouseLeave}
          className="mb-2.5 flex items-center gap-2 px-3.5 py-1.5 rounded-full bg-[#141413]/96 pill-ambient-hover text-xs text-[#faf9f7] backdrop-blur-md whitespace-nowrap border border-[#efefc9]/35 shadow-2xl pointer-events-auto"
        >
          <Sparkles className="w-3.5 h-3.5 text-[#efefc9] shrink-0" />
          {editingAutoLearn ? (
            <>
              <input
                type="text"
                value={editOriginal}
                onChange={(e) => setEditOriginal(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") saveEditedAutoLearn();
                  if (e.key === "Escape") setEditingAutoLearn(false);
                }}
                placeholder="Mot dicté"
                className="w-24 px-2 py-0.5 rounded-md bg-white/10 border border-white/20 text-[#faf9f7] text-xs outline-none focus:border-[#efefc9]"
              />
              <span className="text-[#9d9c98]">→</span>
              <input
                type="text"
                value={editCorrected}
                onChange={(e) => setEditCorrected(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") saveEditedAutoLearn();
                  if (e.key === "Escape") setEditingAutoLearn(false);
                }}
                autoFocus
                placeholder="Correction"
                className="w-28 px-2 py-0.5 rounded-md bg-white/10 border border-[#efefc9]/50 text-[#ffffeb] font-semibold text-xs outline-none focus:border-[#efefc9]"
              />
              <button
                type="button"
                onMouseDown={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  saveEditedAutoLearn();
                }}
                onClick={saveEditedAutoLearn}
                className="px-2.5 py-0.5 rounded-full bg-[#efefc9] hover:bg-white text-[#141413] font-semibold flex items-center gap-1 cursor-pointer transition-colors"
                title="Enregistrer la modification"
              >
                <Check className="w-3 h-3" /> Enregistrer
              </button>
              <button
                type="button"
                onMouseDown={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  setEditingAutoLearn(false);
                  (window.kaonaElectron as any)?.setPillFocusable?.(false);
                }}
                onClick={() => {
                  setEditingAutoLearn(false);
                  (window.kaonaElectron as any)?.setPillFocusable?.(false);
                }}
                className="px-2 py-0.5 rounded-full bg-[#2b2b28] hover:bg-[#3d3d38] text-[#deddd7] cursor-pointer"
              >
                Retour
              </button>
            </>
          ) : (
            <>
              <span>
                Dictionnaire : <del className="text-[#9d9c98] mx-0.5">{autoLearn.original}</del> →{" "}
                <strong className="text-[#ffffeb]">{autoLearn.corrected}</strong>
              </span>
              <button
                type="button"
                onMouseDown={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  confirmAutoLearn();
                }}
                onClick={confirmAutoLearn}
                className="px-2.5 py-0.5 rounded-full bg-[#efefc9] hover:bg-white text-[#141413] font-semibold flex items-center gap-1 cursor-pointer transition-colors"
                title="Confirmer l'ajout au dictionnaire"
              >
                <Check className="w-3 h-3" /> Confirmer
              </button>
              <button
                type="button"
                onMouseDown={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  startEditAutoLearn();
                }}
                onClick={startEditAutoLearn}
                className="px-2.5 py-0.5 rounded-full bg-white/12 hover:bg-white/20 text-[#faf9f7] font-medium cursor-pointer transition-colors"
                title="Modifier le mot ou sa correction"
              >
                Modifier
              </button>
              <button
                type="button"
                onMouseDown={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  undoAutoLearn();
                }}
                onClick={undoAutoLearn}
                className="px-2.5 py-0.5 rounded-full bg-rose-500/20 hover:bg-rose-500/35 text-rose-200 font-medium cursor-pointer transition-colors"
                title="Annuler et retirer du dictionnaire"
              >
                Annuler
              </button>
            </>
          )}
        </div>
      )}

      {/* Unified Draggable Dual-Bubble Ensemble (Live Self-Correcting Bubble + Main Pill Capsule) */}
      {!isHiddenByModeSetting && (state !== "idle" || !oledAutoHide) && (
        <div
          className={`flex items-center gap-2 pointer-events-none ${
            pillAppearance.pill_caption_position === "below" ? "flex-col-reverse" : "flex-col"
          }`}
        >
          {/* Separate Live Streaming Bubble (when 'above' or 'below' — moves together with the Pill!) */}
          {showLiveBubble && pillAppearance.pill_caption_position !== "merged" && (
            <div
              data-pill-hit="pill"
              onMouseDown={onMouseDownDrag}
              onMouseEnter={handleMouseEnter}
              onMouseLeave={handleMouseLeave}
              style={{
                ...visuals.liveBubbleStyle,
                color: visuals.textPrimaryColor,
              }}
              title="Cliquer-glisser pour déplacer les deux bulles ensemble"
              className="max-w-[545px] px-3.5 py-2 rounded-2xl text-[12px] leading-snug pointer-events-auto cursor-grab active:cursor-grabbing select-none flex items-center gap-2.5 transition-all duration-150"
            >
              {!pillAppearance.pill_show_logo && (
                <span
                  style={visuals.pulseDotStyle}
                  className="w-2 h-2 rounded-full animate-pulse shrink-0"
                />
              )}
              {renderLiveTranscriptText()}
              {liveCorrected && (
                <span
                  style={visuals.badgeStyle}
                  className="text-[9.5px] font-semibold px-1.5 py-0.5 rounded-full shrink-0 flex items-center gap-0.5"
                  title="Orthographe et grammaire corrigées en temps réel"
                >
                  <Sparkles className="w-2.5 h-2.5" />
                  <span>Corrigé</span>
                </span>
              )}
            </div>
          )}

          {/* Main Floating Flow Bar Capsule (or Unified Merged Bubble when pill_caption_position === 'merged') */}
          <div
            data-pill-hit="pill"
            onMouseDown={onMouseDownDrag}
            onMouseEnter={handleMouseEnter}
            onMouseLeave={handleMouseLeave}
            style={{
              ...visuals.capsuleStyle,
              color: visuals.textPrimaryColor,
            }}
            title="Cliquer-glisser pour déplacer la pilule n'importe où à l'écran"
            className={`transition-all duration-150 ease-out pointer-events-auto cursor-grab active:cursor-grabbing select-none ${
              showLiveBubble && pillAppearance.pill_caption_position === "merged"
                ? "rounded-2xl px-4 py-2.5 min-w-[360px] max-w-[560px] flex flex-col gap-2"
                : state === "listening"
                ? "rounded-full flex items-center justify-between whitespace-nowrap min-w-[335px] max-w-[550px] h-[44px] px-4 gap-3"
                : state === "processing"
                ? "rounded-full flex items-center justify-between whitespace-nowrap w-auto min-w-[245px] max-w-[510px] h-[40px] px-4 gap-3"
                : state === "injected"
                ? "rounded-full flex items-center justify-between whitespace-nowrap w-auto min-w-[235px] max-w-[510px] h-[40px] px-4 gap-3"
                : isExpanded
                ? "rounded-full flex items-center justify-between whitespace-nowrap w-auto min-w-[235px] max-w-[490px] h-[38px] px-3.5 gap-3"
                : "rounded-full flex items-center justify-between whitespace-nowrap w-auto min-w-[148px] h-[33px] px-3 gap-2.5"
            }`}
          >
            {/* Merged Live Caption Row inside the single unified bubble (no redundant orb dot or nested pill box!) */}
            {showLiveBubble && pillAppearance.pill_caption_position === "merged" && (
              <div
                className="w-full flex items-center gap-2 pb-1.5 text-[12px] leading-snug border-b"
                style={{ borderColor: visuals.isLight ? "rgba(20,22,34,0.10)" : "rgba(255,255,255,0.10)" }}
              >
                <div className="flex-1 min-w-0">{renderLiveTranscriptText()}</div>
                {liveCorrected && (
                  <span
                    style={{ color: visuals.accent1 }}
                    className="shrink-0 inline-flex items-center opacity-90"
                    title="Orthographe et grammaire corrigées en temps réel"
                  >
                    <Sparkles className="w-3 h-3" />
                  </span>
                )}
              </div>
            )}

            <div className="w-full flex items-center justify-between gap-2.5 whitespace-nowrap">
              {/* 1. IDLE COMPACT STATE */}
              {state === "idle" && !isExpanded && (
                <button
                  type="button"
                  onClick={toggleHandsfree}
                  title={t("home.startDictation", { shortcut: shortcutLabel })}
                  style={{ color: visuals.textPrimaryColor }}
                  className="w-full flex items-center justify-between gap-2.5 text-[11.5px] font-medium cursor-pointer whitespace-nowrap"
                >
                  <span className="flex items-center gap-2">
                    {pillAppearance.pill_show_logo && (
                      <img src="./orb-soft.png" alt="" className="w-3.5 h-3.5 object-contain shrink-0 block" />
                    )}
                    <span>{lang === "fr" ? "Dicter" : t("status.ready")}</span>
                  </span>
                  {pillAppearance.pill_show_shortcut && (
                    <span
                      style={visuals.badgeStyle}
                      className="text-[10px] px-1.5 py-0.5 rounded font-mono"
                    >
                      {shortcutLabel}
                    </span>
                  )}
                </button>
              )}

              {/* 2. IDLE HOVERED STATE */}
              {state === "idle" && isExpanded && (
                <>
                  <button
                    type="button"
                    onClick={toggleHandsfree}
                    title={t("home.startDictation", { shortcut: shortcutLabel })}
                    style={{ color: visuals.textPrimaryColor }}
                    className="flex items-center gap-2 text-xs font-medium cursor-pointer whitespace-nowrap"
                  >
                    {pillAppearance.pill_show_logo ? (
                      <span
                        style={visuals.badgeStyle}
                        className="w-6 h-6 rounded-full flex items-center justify-center"
                      >
                        <Mic className="w-3.5 h-3.5" style={{ color: visuals.accent1 }} />
                      </span>
                    ) : (
                      <Mic className="w-3.5 h-3.5" style={{ color: visuals.accent1 }} />
                    )}
                    <span>{lang === "fr" ? "Dicter ou glisser" : t("status.ready")}</span>
                    {pillAppearance.pill_show_shortcut && (
                      <span
                        style={visuals.badgeStyle}
                        className="text-[10px] px-1.5 py-0.5 rounded font-mono"
                      >
                        {shortcutLabel}
                      </span>
                    )}
                  </button>
                  <button
                    type="button"
                    data-no-drag="true"
                    onMouseDown={(e) => {
                      e.preventDefault();
                      e.stopPropagation();
                    }}
                    onClick={(e) => {
                      e.stopPropagation();
                      window.kaonaElectron?.openDashboard();
                    }}
                    title="Ouvrir Kaona Flow"
                    style={{ color: visuals.textMutedColor }}
                    className="w-6 h-6 rounded-full hover:bg-white/10 flex items-center justify-center cursor-pointer shrink-0 transition"
                  >
                    <LayoutDashboard className="w-3.5 h-3.5" />
                  </button>
                </>
              )}

              {/* 3. LISTENING STATE */}
              {state === "listening" && (
                <>
                  <div className="inline-flex items-center gap-2 shrink-0 h-6">
                    {pillAppearance.pill_show_logo && (
                      <img src="./orb-soft.png" alt="" className="w-4 h-4 object-contain shrink-0 block" />
                    )}
                    {mode === "command" && (
                      <span className="inline-flex items-center gap-1 h-5 px-2 rounded-full bg-fuchsia-400/20 border border-fuchsia-400/45 text-[10.5px] leading-none font-semibold text-fuchsia-200 shrink-0">
                        <Command className="w-2.5 h-2.5 shrink-0" />
                        <span>Sélection (Alt+:)</span>
                      </span>
                    )}
                    {mode === "email_reply" && (
                      <span
                        style={visuals.badgeStyle}
                        className="inline-flex items-center gap-1 h-5 px-2 rounded-full text-[10.5px] leading-none font-semibold shrink-0"
                      >
                        <Mail className="w-2.5 h-2.5 shrink-0" />
                        <span>Réponse (Alt+M)</span>
                      </span>
                    )}
                    {mode === "prompt_architect" && (
                      <span
                        style={visuals.badgeStyle}
                        className="inline-flex items-center gap-1 h-5 px-2 rounded-full text-[10.5px] leading-none font-semibold shrink-0"
                      >
                        <Wand2 className="w-2.5 h-2.5 shrink-0" />
                        <span>Architecte</span>
                      </span>
                    )}
                    {contextBasketCount > 0 && mode !== "conference" && (
                      <span className="inline-flex items-center gap-1 h-5 px-2 rounded-full bg-indigo-400/20 border border-indigo-400/45 text-[10px] leading-none font-semibold text-indigo-200 shrink-0">
                        <Layers className="w-2.5 h-2.5 shrink-0" />
                        <span>Panier ({contextBasketCount})</span>
                      </span>
                    )}
                    {visionAwareActive && (
                      <span className="inline-flex items-center gap-1 h-5 px-2 rounded-full bg-sky-400/25 border border-sky-400/55 text-[10.5px] leading-none font-semibold text-sky-200 shrink-0">
                        <Eye className="w-2.5 h-2.5 shrink-0" />
                        <span>Vision (Alt+!)</span>
                      </span>
                    )}
                    {whisperingMode && (
                      <span className="inline-flex items-center gap-1 h-5 px-2 rounded-full bg-purple-400/20 border border-purple-400/45 text-[10px] leading-none font-semibold text-purple-200 shrink-0">
                        <Volume1 className="w-2.5 h-2.5 shrink-0" />
                        <span>Chuchotement</span>
                      </span>
                    )}
                    {liveCursorTyping && mode === "dictation" && (
                      <span className="inline-flex items-center gap-1 h-5 px-2 rounded-full bg-emerald-400/20 border border-emerald-400/45 text-[10px] leading-none font-semibold text-emerald-200 shrink-0">
                        <span>{t("pill.liveDirect")}</span>
                      </span>
                    )}
                    {mode === "conference" && (
                      <span className="inline-flex items-center gap-1 h-5 px-2 rounded-full bg-[#8fd3ff]/20 border border-[#8fd3ff]/45 text-[10.5px] leading-none font-semibold text-[#bfe6ff] shrink-0">
                        <span className="w-1.5 h-1.5 rounded-full bg-[#ef5350] animate-ping" />
                        <span>Conférence</span>
                      </span>
                    )}
                    {subDictationInConf && mode !== "conference" && (
                      <span
                        style={visuals.badgeStyle}
                        className="inline-flex items-center gap-1 h-5 px-2 rounded-full text-[10.5px] leading-none font-semibold shrink-0"
                      >
                        <Mic className="w-2.5 h-2.5 shrink-0" />
                        <span>Dictée (Conférence)</span>
                      </span>
                    )}
                    {(() => {
                      const resolvedTargetLabel =
                        !pillAppearance.pill_show_app_name || pillAppearance.pill_target_label_mode === "hidden"
                          ? ""
                          : pillAppearance.pill_target_label_mode === "style_name"
                            ? styleName
                            : appName;
                      return (
                        <>
                          {resolvedTargetLabel && (
                            <span
                              style={{ color: visuals.textPrimaryColor }}
                              className="inline-flex items-center h-5 text-[11.5px] leading-none font-medium tracking-wide whitespace-nowrap"
                            >
                              {resolvedTargetLabel}
                            </span>
                          )}
                          {resolvedTargetLabel && pillAppearance.pill_show_timer && (
                            <span
                              style={{ color: visuals.textMutedColor }}
                              className="inline-flex items-center h-5 text-[10px] leading-none select-none"
                            >
                              •
                            </span>
                          )}
                          {pillAppearance.pill_show_timer && (
                            <span
                              style={{ color: visuals.accent1 }}
                              className="inline-flex items-center h-5 text-[11.5px] leading-none font-semibold tabular-nums whitespace-nowrap"
                            >
                              {Math.floor(elapsedSec / 60)}:{String(elapsedSec % 60).padStart(2, "0")}
                            </span>
                          )}
                          {(pillAppearance.pill_show_logo || Boolean(resolvedTargetLabel) || pillAppearance.pill_show_timer) && (
                            <span
                              className="h-3.5 w-[1px] shrink-0 ml-0.5"
                              style={{ backgroundColor: visuals.isLight ? "rgba(20,22,34,0.14)" : "rgba(255,255,255,0.15)" }}
                            />
                          )}
                        </>
                      );
                    })()}
                  </div>

                  {/* 16-Bar Symmetric Audio Waveform (s7·e1, GPU scaleY only) */}
                  {/* Whole-pixel widths and heights, every bar a rounded capsule (min height = width): no
                      squashed caps or uneven bars. The glow is a filter on the container, never a box-shadow
                      on a bar, so it follows the bar's height instead of stretching. */}
                  <div
                    className="kf-wave-draw flex items-center justify-center gap-[3px] h-7 flex-1 min-w-[84px] px-1"
                    style={{ filter: visuals.activeBarGlow }}
                  >
                    {bars.map((v, i) => {
                      const isVoice = v > 0.11;
                      const heightPx = isVoice ? Math.max(4, Math.round(Math.min(1, v) * 26)) : 3;
                      const { boxShadow: _glow, ...barFill } = visuals.activeBarStyle;
                      return (
                        <span
                          key={i}
                          style={{
                            height: `${heightPx}px`,
                            animationDelay: `${i * 14}ms`,
                            ...(isVoice ? barFill : { backgroundColor: visuals.idleBarColor }),
                          }}
                          className="kf-wave-bar w-[3px] flex-none rounded-full"
                        />
                      );
                    })}
                  </div>

                  {/* Bulletproof Stop (■) & Cancel (×) Controls */}
                  <div data-pill-hit="controls" className="inline-flex items-center gap-1.5 shrink-0 h-7 pointer-events-auto">
                    {mode === "conference" && (
                      <button
                        type="button"
                        data-no-drag="true"
                        onMouseDown={(e) => {
                          e.preventDefault();
                          e.stopPropagation();
                        }}
                        onClick={async (e) => {
                          e.stopPropagation();
                          try {
                            await apiFetch("/api/conferences/bookmark", {
                              method: "POST",
                              body: JSON.stringify({}),
                            });
                          } catch {}
                        }}
                        title="Marquer un Temps Fort horodaté dans la conférence (Alt+B)"
                        className={`px-2.5 h-7 rounded-full text-[11px] font-semibold flex items-center gap-1 cursor-pointer transition-all shrink-0 ${
                          bookmarkFlash
                            ? "bg-emerald-400 text-[#0b0c10] shadow-[0_0_12px_rgba(52,211,153,0.5)]"
                            : "bg-amber-400/25 hover:bg-amber-400/45 border border-amber-400/60 text-amber-200 shadow-[0_0_10px_rgba(251,191,36,0.25)]"
                        }`}
                      >
                        <Bookmark className="w-3 h-3 fill-current shrink-0" />
                        <span>{bookmarkFlash ? `Marqué (${bookmarkFlash})` : "Temps Fort"}</span>
                      </button>
                    )}
                    <button
                      type="button"
                      data-no-drag="true"
                      onMouseDown={(e) => {
                        e.preventDefault();
                        e.stopPropagation();
                      }}
                      onClick={(e) => {
                        e.stopPropagation();
                        if (mode === "conference") endConference();
                        else stopDictation();
                      }}
                      title={mode === "conference" ? t("conf.endHint") : t("pill.stopAndPaste")}
                      aria-label={mode === "conference" ? t("conf.end") : t("pill.stopAndPaste")}
                      style={visuals.stopBtnStyle}
                      className="kf-rec-live w-7 h-7 rounded-full hover:brightness-110 active:scale-95 flex items-center justify-center cursor-pointer transition pointer-events-auto"
                    >
                      <Square className="w-2.5 h-2.5 fill-current" />
                    </button>
                    {/* No cancel during a conference: the engine never discards one (cancel_dictation). */}
                    {mode !== "conference" && (
                    <button
                      type="button"
                      data-no-drag="true"
                      onMouseDown={(e) => {
                        e.preventDefault();
                        e.stopPropagation();
                      }}
                      onClick={(e) => {
                        e.stopPropagation();
                        cancelDictation();
                      }}
                      title="Fermer / Annuler la dictée (Échap)"
                      style={visuals.cancelBtnStyle}
                      className="w-7 h-7 rounded-full hover:brightness-125 active:scale-95 flex items-center justify-center cursor-pointer transition pointer-events-auto"
                    >
                      <X className="w-3.5 h-3.5" />
                    </button>
                    )}
                  </div>
                </>
              )}

              {/* 4. PROCESSING STATE */}
              {state === "processing" && (
                <div className="w-full flex items-center justify-between gap-2.5 h-6 whitespace-nowrap">
                  <div className="inline-flex items-center gap-2 shrink-0 h-5">
                    <Loader2 className="w-3.5 h-3.5 animate-spin shrink-0" style={{ color: visuals.accent1 }} />
                    <span
                      style={{ color: visuals.textPrimaryColor }}
                      className="inline-flex items-center h-5 text-[11.5px] leading-none font-medium"
                    >
                      {mode === "quick_rephrase"
                        ? `${t("home.rephrase")} #${variationIndex || 1}…`
                        : t("pill.processing")}
                    </span>
                  </div>
                  <div className="inline-flex items-center gap-1.5 shrink-0 h-6">
                    {pillAppearance.pill_show_app_name && pillAppearance.pill_target_label_mode !== "hidden" && (
                      <span
                        style={visuals.badgeStyle}
                        className="inline-flex items-center h-5 text-[11px] leading-none px-2 rounded-full whitespace-nowrap"
                      >
                        {pillAppearance.pill_target_label_mode === "style_name" ? styleName : appName}
                      </span>
                    )}
                    <button
                      type="button"
                      data-no-drag="true"
                      data-pill-hit="controls"
                      onMouseDown={(e) => {
                        e.preventDefault();
                        e.stopPropagation();
                      }}
                      onClick={(e) => {
                        e.stopPropagation();
                        cancelDictation();
                      }}
                      title={t("pill.close")}
                      style={visuals.cancelBtnStyle}
                      className="w-6 h-6 rounded-full hover:brightness-125 active:scale-95 flex items-center justify-center cursor-pointer transition pointer-events-auto"
                    >
                      <X className="w-3 h-3" />
                    </button>
                  </div>
                </div>
              )}

              {/* 5. INJECTED CONFIRMATION STATE */}
              {state === "injected" && (
                <div className="w-full flex items-center justify-between gap-3 h-6 whitespace-nowrap">
                  <div className="inline-flex items-center gap-1.5 shrink-0 h-5">
                    <KaonaCheck className="w-3.5 h-3.5 shrink-0" />
                    <span
                      style={{ color: visuals.textPrimaryColor }}
                      className="inline-flex items-center h-5 text-[11.5px] leading-none font-medium tabular-nums"
                    >
                      {mode === "quick_rephrase"
                        ? `${t("home.rephrase")} (#${variationIndex || 1}${
                            variationStyleLabel
                              ? ` • ${variationStyleLabel.split("—")[1]?.trim() || variationStyleLabel}`
                              : ""
                          })`
                        : `${t("pill.injected")}${lastWordCount > 0 ? ` (${lastWordCount} ${t("home.words")})` : ""}`}
                    </span>
                  </div>
                  <span
                    style={{ color: visuals.textMutedColor }}
                    className="inline-flex items-center h-5 text-[11.5px] leading-none font-medium tabular-nums whitespace-nowrap"
                  >
                    {lastLatency} ms
                  </span>
                </div>
              )}

              {/* 6. ERROR STATE */}
              {state === "error" && (
                <div className="w-full flex items-center justify-center gap-2 px-2 text-xs text-[#e67c73] whitespace-nowrap">
                  <span>{errorMessage || t("pill.noVoice")}</span>
                </div>
              )}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};
