import React, { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { Check, Cpu, Download, Keyboard, Mic, QrCode, Search, Sparkles, Volume2, X } from "lucide-react";
import { InlineIcon } from "./InlineIcon";
import { apiFetch, openEngineSocket, WhisperHardwareModelStatus, WhisperModelDownloadState } from "../api";
import { UI_LANGUAGES, UiLanguageSetting, useI18n } from "../i18n/I18nContext";
import { shortcutLabel } from "../platform";
import { KaonaSelect } from "./KaonaSelect";

interface OnboardingTourProps {
  open: boolean;
  isDark: boolean;
  liveBars: number[];
  pttShortcut: string;
  studioVoiceEnabled: boolean;
  userDisplayName: string;
  onUpdateSetting: (key: string, value: any) => void;
  onOpenAskMemory: () => void;
  onJumpToAccountSettings: () => void;
  /** Shows a page (and a section of the settings) so the tour can point at what is on it. */
  onNavigate: (tab: string, section?: string) => void;
  onCompleteOrSkip: () => void;
}

export const OnboardingTour: React.FC<OnboardingTourProps> = ({
  open,
  isDark,
  liveBars,
  pttShortcut,
  studioVoiceEnabled,
  userDisplayName,
  onUpdateSetting,
  onOpenAskMemory,
  onJumpToAccountSettings,
  onNavigate,
  onCompleteOrSkip,
}) => {
  const { lang, uiLanguageSetting, setUiLanguage } = useI18n();
  const [step, setStep] = useState<number>(0);
  const [rect, setRect] = useState<{ x: number; y: number; w: number; h: number } | null>(null);
  const [cardPos, setCardPos] = useState<{ left: number; top: number } | null>(null);
  const cardRef = useRef<HTMLElement | null>(null);
  const [nameDraft, setNameDraft] = useState<string>(userDisplayName || "");
  const [testingMic, setTestingMic] = useState<boolean>(false);
  const [hwStatus, setHwStatus] = useState<WhisperHardwareModelStatus | null>(null);
  const [dlState, setDlState] = useState<WhisperModelDownloadState | null>(null);
  const [dlBusy, setDlBusy] = useState<boolean>(false);
  const [dlError, setDlError] = useState<string | null>(null);

  useEffect(() => {
    if (!open) return;
    apiFetch<WhisperHardwareModelStatus>("/api/models/hardware-status")
      .then((res) => {
        setHwStatus(res);
        if (res.download?.status === "downloading") {
          setDlState(res.download);
        }
      })
      .catch(() => {});

    const ws = openEngineSocket();
    ws.onmessage = (ev) => {
      try {
        const data = JSON.parse(ev.data);
        if (data.type === "model_download_progress" && data.state) {
          setDlState(data.state);
          if (data.state.status === "completed") {
            apiFetch<WhisperHardwareModelStatus>("/api/models/hardware-status")
              .then(setHwStatus)
              .catch(() => {});
          }
        }
      } catch {}
    };
    return () => {
      try {
        ws.close();
      } catch {}
    };
  }, [open]);

  const isFr = lang === "fr";

  const handleDismiss = () => {
    if (nameDraft.trim() && nameDraft.trim() !== userDisplayName) {
      onUpdateSetting("user_display_name", nameDraft.trim());
    }
    onCompleteOrSkip();
  };

  const triggerTestDictation = async () => {
    setTestingMic(true);
    try {
      await apiFetch("/api/dictation/toggle-handsfree", { method: "POST" });
    } catch {}
    window.setTimeout(() => setTestingMic(false), 1200);
  };

  const handleDownloadRecommended = async (modelId: string) => {
    setDlBusy(true);
    setDlError(null);
    try {
      const res = await apiFetch<WhisperHardwareModelStatus>("/api/models/download", {
        method: "POST",
        body: JSON.stringify({ model_id: modelId, activate: true }),
      });
      setHwStatus(res);
      onUpdateSetting("whisper_model", modelId);
    } catch (err: any) {
      setDlError(err?.message || (isFr ? "Échec du téléchargement." : "Download failed."));
    } finally {
      setDlBusy(false);
    }
  };

  const handleCancelDownload = async () => {
    try {
      await apiFetch("/api/models/cancel-download", { method: "POST" });
    } catch {}
    setDlBusy(false);
  };

  const recModelId = hwStatus?.hardware?.recommended_model || "large-v3-turbo";
  const recMeta = hwStatus?.models?.find((m) => m.id === recModelId);
  const isDownloading = dlBusy || dlState?.status === "downloading";

  const field = `w-full px-2.5 py-1.5 rounded-xl border text-xs focus:outline-none ${
    isDark ? "bg-black/35 border-white/15 text-white" : "bg-white border-white/15 text-black"
  }`;

  const steps: TourStep[] = [
    {
      id: "welcome",
      title: isFr ? "Bienvenue" : "Welcome",
      text: isFr
        ? "Choisis ta langue et, si tu veux, ton prénom : il sert à reconnaître ta voix dans les réunions."
        : "Pick your language and, if you like, your name: it labels your voice in meetings.",
      extra: (
        <div className="grid grid-cols-2 gap-2">
          <div>
            <label className="block text-[10.5px] opacity-70 mb-1">{isFr ? "Langue de l'app" : "App language"}</label>
            <KaonaSelect
              value={uiLanguageSetting}
              onChange={(e) => setUiLanguage(e.target.value as UiLanguageSetting)}
              className={field}
            >
              <option value="auto">Auto</option>
              {UI_LANGUAGES.map((l) => (
                <option key={l.code} value={l.code}>
                  {l.nativeName}
                </option>
              ))}
            </KaonaSelect>
          </div>
          <div>
            <label className="block text-[10.5px] opacity-70 mb-1">{isFr ? "Ton prénom (optionnel)" : "Your name (optional)"}</label>
            <input
              type="text"
              value={nameDraft}
              onChange={(e) => setNameDraft(e.target.value)}
              placeholder={isFr ? "Ex : Alex" : "e.g. Alex"}
              className={field}
            />
          </div>
        </div>
      ),
    },
    {
      id: "model",
      nav: { tab: "settings", section: "audio" },
      target: '[data-kaona-action="nav:settings"]',
      title: isFr ? "Modèle vocal local" : "Local speech model",
      text: isFr
        ? "Flow choisit le modèle faster-whisper adapté à ton matériel. Les réglages du micro sont dans Paramètres, Audio."
        : "Flow picks the faster-whisper model that fits your hardware. Microphone settings live in Settings, Audio.",
      extra: (
        <div className="p-2.5 rounded-2xl bg-black/25 border border-white/12 space-y-2">
          <div className="flex items-center justify-between gap-2">
            <span className="flex items-center gap-1.5 font-medium truncate">
              <Cpu className="w-3.5 h-3.5 text-(--kg-tint-ink) shrink-0" />
              <span className="truncate">
                {hwStatus?.hardware?.gpu_name || "CPU / GPU Local"}
                {hwStatus?.hardware?.vram_total_mb
                  ? ` (${Math.round(hwStatus.hardware.vram_total_mb / 1024)} Go VRAM)`
                  : ""}
              </span>
            </span>
            {hwStatus?.active_model_cached || hwStatus?.any_model_cached ? (
              <span className="k-state k-state--ok shrink-0">
                {hwStatus?.active_model} {isFr ? "prêt" : "ready"}
              </span>
            ) : (
              <span className="k-state k-state--warn shrink-0">{isFr ? "À télécharger" : "Download needed"}</span>
            )}
          </div>
          {isDownloading ? (
            <div className="space-y-1.5">
              <div className="w-full h-2 rounded-full bg-white/10 overflow-hidden">
                <div
                  className="h-full bg-gradient-to-r from-(--kg-tint) to-[#68bdb0] transition-all duration-150"
                  style={{ width: `${Math.max(4, dlState?.percent || 5)}%` }}
                />
              </div>
              <div className="flex items-center justify-between text-[10.5px] font-mono opacity-85">
                <span>
                  {dlState?.downloaded_mb || 0} / {dlState?.total_mb || recMeta?.approx_mb || 0} Mo ({dlState?.speed_mbps || 0} Mo/s)
                </span>
                <button type="button" onClick={handleCancelDownload} className="text-rose-300 hover:underline cursor-pointer">
                  {isFr ? "Annuler" : "Cancel"}
                </button>
              </div>
            </div>
          ) : !hwStatus?.any_model_cached ? (
            <button
              type="button"
              onClick={() => handleDownloadRecommended(recModelId)}
              className="w-full py-1.5 px-3 rounded-xl bg-(--kg-tint) hover:bg-[#d2bcff] text-[#110e1b] font-semibold text-[11px] flex items-center justify-center gap-1.5 cursor-pointer transition"
            >
              <Download className="w-3.5 h-3.5" />
              <span>
                {isFr
                  ? `Télécharger ${recModelId} recommandé (~${recMeta?.approx_mb || 1550} Mo)`
                  : `Download recommended ${recModelId} (~${recMeta?.approx_mb || 1550} MB)`}
              </span>
            </button>
          ) : null}
          {dlError && <div className="text-[10.5px] text-amber-300">{dlError}</div>}
        </div>
      ),
    },
    {
      id: "studio",
      nav: { tab: "settings", section: "audio" },
      target: '[data-kaona-action="nav:settings"]',
      title: isFr ? "Filtre Studio Voice" : "Studio Voice filter",
      text: isFr
        ? "Un filtre neuronal léger retire ventilateurs, clavier et réverbération, sans charger la carte graphique."
        : "A light neural filter removes fan noise, keyboard clicks and room echo, without loading the GPU.",
      extra: (
        <div className="px-3 py-2 rounded-2xl bg-black/25 border border-white/10 flex items-center justify-between gap-2">
          <div className="flex items-center gap-1 h-5">
            {(liveBars.length ? liveBars.slice(0, 12) : Array(12).fill(0.15)).map((b, idx) => (
              <span
                key={idx}
                style={{ height: `${Math.max(4, Math.min(20, Math.round(b * 22)))}px` }}
                className="w-1 rounded-full bg-(--kg-tint) transition-all duration-75"
              />
            ))}
          </div>
          <button
            type="button"
            onClick={() => onUpdateSetting("studio_voice_enabled", !studioVoiceEnabled)}
            className={`px-2.5 py-1 rounded-xl text-[11px] font-semibold flex items-center gap-1.5 cursor-pointer transition ${
              studioVoiceEnabled ? "bg-[#68bdb0] text-[#091513]" : "bg-white/10 hover:bg-white/20 text-current"
            }`}
          >
            <Volume2 className="w-3.5 h-3.5" />
            <span>Studio Voice {studioVoiceEnabled ? "ON" : "OFF"}</span>
          </button>
        </div>
      ),
    },
    {
      id: "home",
      nav: { tab: "home" },
      target: '[data-kaona-action="nav:home"]',
      title: isFr ? "Accueil et dictées" : "Home and dictations",
      text: isFr
        ? "Place le curseur dans n'importe quelle application et maintiens ton raccourci : les mots s'affichent en direct dans la pilule. Tes dictées se retrouvent ici."
        : "Put the cursor in any app and hold your shortcut: words appear live in the pill. Your dictations are listed here.",
      extra: (
        <div className="p-2.5 rounded-2xl bg-(--kg-tint)/15 border border-(--kg-tint)/35 flex items-center justify-between gap-2">
          <span className="font-mono text-xs font-bold text-[#e6d7ff]">
            <InlineIcon icon={Keyboard} size={13} />
            {shortcutLabel(pttShortcut || "RightCtrl")}
          </span>
          <button
            type="button"
            onClick={triggerTestDictation}
            className="px-3 py-1 rounded-xl bg-(--kg-tint) text-[#110e1b] font-semibold text-[11px] flex items-center gap-1 cursor-pointer"
          >
            <Mic className="w-3 h-3" />
            <span>{testingMic ? "…" : isFr ? "Tester la pilule" : "Test Pill"}</span>
          </button>
        </div>
      ),
    },
    {
      id: "voice_companion",
      nav: { tab: "voice_companion" },
      target: '[data-kaona-action="nav:voice_companion"]',
      title: isFr ? "Salon vocal IA" : "AI Voice Lounge",
      text: isFr
        ? "Une conversation parlée avec une IA, en temps réel. Choisis une voix et un cerveau (cloud avec ta clé, ou local)."
        : "A spoken, real-time conversation with an AI. Pick a voice and a brain (cloud with your key, or local).",
    },
    {
      id: "voice_clone",
      nav: { tab: "voice_clone" },
      target: '[data-kaona-action="nav:voice_clone"]',
      title: isFr ? "Clone de voix" : "Voice Clone",
      text: isFr
        ? "Crée une voix à partir d'un court extrait audio ou de ton micro. Tout se passe sur ton ordinateur."
        : "Create a voice from a short audio clip or your microphone. It all runs on your computer.",
    },
    {
      id: "conference",
      nav: { tab: "conference" },
      target: '[data-kaona-action="nav:conference"]',
      title: isFr ? "Conférences" : "Conferences",
      text: isFr
        ? "Transcris une réunion avec plusieurs voix, obtiens un résumé et exporte-le en Markdown, texte ou sous-titres."
        : "Transcribe a meeting with several speakers, get a summary and export it as Markdown, text or subtitles.",
    },
    {
      id: "styles",
      nav: { tab: "styles" },
      target: '[data-kaona-action="nav:styles"]',
      title: isFr ? "Styles et tons" : "Styles and tones",
      text: isFr
        ? "Un style par application : ponctuation et ton s'adaptent à la fenêtre où tu dictes."
        : "One style per app: punctuation and tone follow the window you dictate in.",
    },
    {
      id: "dictionary",
      nav: { tab: "dictionary" },
      target: '[data-kaona-action="nav:dictionary"]',
      title: isFr ? "Dictionnaire" : "Dictionary",
      text: isFr
        ? "Ajoute les noms propres et les mots techniques que Flow doit écrire correctement."
        : "Add the names and technical words Flow should spell correctly.",
    },
    {
      id: "snippets",
      nav: { tab: "snippets" },
      target: '[data-kaona-action="nav:snippets"]',
      title: isFr ? "Snippets" : "Snippets",
      text: isFr
        ? "Une phrase dite déclenche un texte complet : adresse, lien, formule de politesse."
        : "A spoken phrase expands into a full text: an address, a link, a sign-off.",
    },
    {
      id: "notes",
      nav: { tab: "notes" },
      target: '[data-kaona-action="nav:notes"]',
      title: isFr ? "Notes" : "Notes",
      text: isFr
        ? "Dicte des notes vocales et retrouve-les ici."
        : "Dictate voice notes and find them here.",
    },
    {
      id: "memory",
      target: '[data-tour="ask-memory"]',
      title: "Ask Memory",
      text: isFr
        ? "Ctrl+K ouvre la recherche dans toute ta mémoire vocale : dictées, réunions et notes."
        : "Ctrl+K opens a search across your whole voice memory: dictations, meetings and notes.",
      extra: (
        <button
          type="button"
          onClick={onOpenAskMemory}
          className="w-full py-2 px-3 rounded-2xl bg-white/10 hover:bg-white/15 border border-white/15 flex items-center justify-between text-xs font-medium cursor-pointer transition"
        >
          <span className="flex items-center gap-2">
            <Search className="w-3.5 h-3.5 text-(--kg-tint-ink)" />
            <span>{isFr ? "Ouvrir Ask Memory" : "Open Ask Memory"}</span>
          </span>
          <kbd className="px-2 py-0.5 rounded bg-black/30 font-mono text-[10.5px]">Ctrl+K</kbd>
        </button>
      ),
    },
    {
      id: "account",
      nav: { tab: "settings", section: "account" },
      target: '[data-kaona-action="nav:settings"]',
      title: isFr ? "Paramètres et compte" : "Settings and account",
      text: isFr
        ? "Dans Compte : le QR code du micro mobile, le mode 100 % local et le serveur MCP."
        : "Under Account: the mobile microphone QR code, 100% local mode and the MCP server.",
      extra: (
        <button
          type="button"
          onClick={() => {
            onJumpToAccountSettings();
            handleDismiss();
          }}
          className="w-full py-2 px-3 rounded-2xl bg-[#68bdb0]/20 hover:bg-[#68bdb0]/30 border border-[#68bdb0]/40 flex items-center justify-center gap-2 text-xs font-semibold text-[#9fd9cf] cursor-pointer transition"
        >
          <QrCode className="w-3.5 h-3.5" />
          <span>{isFr ? "Voir le QR mobile, le mode local et MCP" : "View mobile QR, local mode and MCP"}</span>
        </button>
      ),
    },
  ];
  const totalSteps = steps.length;
  const current = steps[Math.min(step, totalSteps - 1)];

  const handleNext = () => {
    if (step === 0 && nameDraft.trim() && nameDraft.trim() !== userDisplayName) {
      onUpdateSetting("user_display_name", nameDraft.trim());
    }
    if (step + 1 >= totalSteps) {
      handleDismiss();
    } else {
      setStep(step + 1);
    }
  };

  // Moves to the page of the step, then finds the element to point at (the page may need a moment to draw).
  const currentId = current.id;
  useEffect(() => {
    if (!open) return;
    const s = steps.find((x) => x.id === currentId);
    if (s?.nav) onNavigate(s.nav.tab, s.nav.section);
    let tries = 0;
    let timer = 0;
    const measure = () => {
      const el = s?.target ? (document.querySelector(s.target) as HTMLElement | null) : null;
      if (el) {
        const r = el.getBoundingClientRect();
        if (r.width > 0 && r.height > 0) {
          setRect({ x: r.left, y: r.top, w: r.width, h: r.height });
          return;
        }
      }
      setRect(null);
      if (s?.target && tries++ < 6) timer = window.setTimeout(measure, 120);
    };
    timer = window.setTimeout(measure, s?.nav ? 90 : 0);
    // Measured again once the page has settled (the layout can shift as it appears).
    const settle = window.setTimeout(() => {
      tries = 0;
      measure();
    }, 450);
    const onResize = () => {
      tries = 0;
      measure();
    };
    window.addEventListener("resize", onResize);
    return () => {
      window.clearTimeout(timer);
      window.clearTimeout(settle);
      window.removeEventListener("resize", onResize);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, currentId]);

  // The card goes next to the highlighted element (right of the sidebar), else to the bottom-right corner.
  const placeCard = useCallback(() => {
    const card = cardRef.current;
    if (!card) return;
    const cw = card.offsetWidth;
    const ch = card.offsetHeight;
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    const margin = 16;
    let left = vw - cw - 20;
    let top = vh - ch - 20;
    if (rect) {
      if (rect.x + rect.w + margin + cw <= vw - 12) {
        left = rect.x + rect.w + margin;
        top = rect.y + rect.h / 2 - Math.min(ch / 2, 90);
      } else {
        left = Math.max(12, Math.min(rect.x, vw - cw - 12));
        top = rect.y + rect.h + margin;
        if (top + ch > vh - 12) top = Math.max(12, rect.y - ch - margin);
      }
      top = Math.max(12, Math.min(top, vh - ch - 12));
      left = Math.max(12, left);
    }
    setCardPos({ left: Math.round(left), top: Math.round(top) });
  }, [rect]);

  useLayoutEffect(() => {
    placeCard();
  }, [placeCard, step, dlState, hwStatus, nameDraft]);

  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") handleDismiss();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, nameDraft]);

  if (!open) return null;

  const pad = 6;
  return (
    <>
      {/* Dimmed page with a window on the highlighted element; it moves from one step to the next. */}
      <div className="k-tour__veil" aria-hidden="true">
        {rect ? (
          <div
            className="k-tour__hole"
            style={{ left: rect.x - pad, top: rect.y - pad, width: rect.w + pad * 2, height: rect.h + pad * 2 }}
          />
        ) : (
          <div className="k-tour__flat" />
        )}
      </div>
      <aside
        ref={cardRef as React.RefObject<HTMLElement>}
        role="dialog"
        aria-label={isFr ? "Guide rapide Kaona Flow" : "Kaona Flow Quick Tour"}
        className={`k-tour__card fixed z-[85] w-[360px] max-w-[calc(100vw-2rem)] rounded-3xl border p-4 select-none ${
          isDark ? "bg-[#11131d]/88 border-(--kg-tint)/35 text-[#f4f5fa]" : "bg-white/90 border-white/15 text-[#14151a]"
        }`}
        style={{
          left: cardPos?.left ?? undefined,
          top: cardPos?.top ?? undefined,
          right: cardPos ? undefined : 20,
          bottom: cardPos ? undefined : 20,
          backdropFilter: "blur(28px) saturate(185%)",
          WebkitBackdropFilter: "blur(28px) saturate(185%)",
        }}
      >
        <div className="flex items-center justify-between gap-2 pb-2.5 border-b border-white/10">
          <div className="flex items-center gap-2 min-w-0">
            <span className="w-7 h-7 rounded-xl bg-(--kg-tint)/20 border border-(--kg-tint)/40 flex items-center justify-center text-[#d8c4ff] shrink-0">
              <Sparkles className="w-3.5 h-3.5" />
            </span>
            <div className="min-w-0">
              <div className="text-xs font-semibold truncate">{current.title}</div>
              <div className="text-[10.5px] opacity-65">
                {isFr ? `Étape ${step + 1} sur ${totalSteps}` : `Step ${step + 1} of ${totalSteps}`}
              </div>
            </div>
          </div>
          <button
            type="button"
            onClick={handleDismiss}
            className="k-liquid k-liquid--sm flex items-center gap-1 cursor-pointer"
            title={isFr ? "Passer le tutoriel" : "Skip tutorial"}
          >
            <span>{isFr ? "Passer" : "Skip"}</span>
            <X className="w-3 h-3" />
          </button>
        </div>

        <div className="py-3.5 space-y-3 text-xs">
          <p className="leading-relaxed opacity-90">{current.text}</p>
          {current.extra}
        </div>

        <div className="pt-2.5 border-t border-white/10 flex items-center justify-between gap-2">
          <div className="flex items-center gap-1 flex-wrap">
            {steps.map((s, idx) => (
              <button
                key={s.id}
                type="button"
                onClick={() => setStep(idx)}
                aria-label={`${isFr ? "Étape" : "Step"} ${idx + 1}`}
                aria-current={idx === step ? "step" : undefined}
                className={`h-1.5 rounded-full transition-all cursor-pointer ${
                  idx === step ? "w-4 bg-(--kg-tint)" : "w-1.5 bg-white/25 hover:bg-white/45"
                }`}
              />
            ))}
          </div>
          <div className="flex items-center gap-1.5 shrink-0">
            {step > 0 && (
              <button
                type="button"
                onClick={() => setStep(step - 1)}
                className={`px-2.5 py-1 rounded-xl text-[11px] cursor-pointer ${
                  isDark ? "bg-white/10 hover:bg-white/15" : "bg-white/8 hover:bg-white/15"
                }`}
              >
                {isFr ? "Précédent" : "Back"}
              </button>
            )}
            <button
              type="button"
              onClick={handleNext}
              className="px-3.5 py-1 rounded-xl text-[11px] font-semibold bg-(--kg-tint) hover:bg-[#d2bcff] text-[#110e1b] flex items-center gap-1 cursor-pointer transition"
            >
              {step + 1 === totalSteps ? (
                <>
                  <Check className="w-3 h-3" />
                  <span>{isFr ? "Terminer" : "Done"}</span>
                </>
              ) : (
                <span>{isFr ? "Suivant" : "Next"}</span>
              )}
            </button>
          </div>
        </div>
      </aside>
    </>
  );
};

interface TourStep {
  id: string;
  /** Page (and settings section) to show for this step. */
  nav?: { tab: string; section?: string };
  /** CSS selector of the element the window and the card point at. */
  target?: string;
  title: string;
  text: string;
  extra?: React.ReactNode;
}

export default OnboardingTour;
