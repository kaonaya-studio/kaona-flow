import React, { useEffect, useState } from "react";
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
  onCompleteOrSkip,
}) => {
  const { lang, uiLanguageSetting, setUiLanguage } = useI18n();
  const [step, setStep] = useState<number>(0);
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

  if (!open) return null;

  const isFr = lang === "fr";
  const totalSteps = 6;

  const handleDismiss = () => {
    if (nameDraft.trim() && nameDraft.trim() !== userDisplayName) {
      onUpdateSetting("user_display_name", nameDraft.trim());
    }
    onCompleteOrSkip();
  };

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

  return (
    <aside
      aria-label={isFr ? "Guide de bienvenue Kaona Flow" : "Kaona Flow Quick Guide"}
      style={{
        backdropFilter: "blur(28px) saturate(185%)",
        WebkitBackdropFilter: "blur(28px) saturate(185%)",
      }}
      className={`fixed bottom-5 right-5 z-[85] w-[392px] max-w-[calc(100vw-2rem)] rounded-3xl border p-4 shadow-[0_22px_56px_rgba(0,0,0,0.52),0_0_28px_rgba(196,168,255,0.16)] transition-all duration-200 select-none ${
        isDark
          ? "bg-[#11131d]/76 border-[#c4a8ff]/35 text-[#f4f5fa]"
          : "bg-white/80 border-black/15 text-[#14151a]"
      }`}
    >
      {/* Glass Top Header + Always-Visible Skip Button */}
      <div className="flex items-center justify-between gap-2 pb-2.5 border-b border-white/10">
        <div className="flex items-center gap-2 min-w-0">
          <span className="w-7 h-7 rounded-xl bg-[#c4a8ff]/20 border border-[#c4a8ff]/40 flex items-center justify-center text-[#d8c4ff] shrink-0">
            <Sparkles className="w-3.5 h-3.5" />
          </span>
          <div className="min-w-0">
            <div className="text-xs font-semibold truncate">
              {isFr ? "Guide rapide Kaona Flow" : "Kaona Flow Quick Tour"}
            </div>
            <div className="text-[10.5px] opacity-65">
              {isFr
                ? `Étape ${step + 1}/${totalSteps} • Fenêtre non-bloquante`
                : `Step ${step + 1}/${totalSteps} • Non-blocking guide`}
            </div>
          </div>
        </div>

        <button
          type="button"
          onClick={handleDismiss}
          className={`px-2.5 py-1 rounded-full text-[11px] font-medium flex items-center gap-1 cursor-pointer transition ${
            isDark
              ? "bg-white/10 hover:bg-white/20 text-zinc-200"
              : "bg-black/8 hover:bg-black/15 text-zinc-700"
          }`}
          title={isFr ? "Passer le tutoriel" : "Skip tutorial"}
        >
          <span>{isFr ? "Passer" : "Skip"}</span>
          <X className="w-3 h-3" />
        </button>
      </div>

      {/* Step Content */}
      <div className="py-3.5 space-y-3 text-xs">
        {step === 0 && (
          <>
            <p className="leading-relaxed opacity-90">
              {isFr
                ? "Bienvenue ! Choisis ta langue d'interface et ton prénom (utilisé pour identifier ta voix dans les réunions)."
                : "Welcome! Confirm your interface language and optional display name (used to label your voice in meetings)."}
            </p>
            <div className="grid grid-cols-2 gap-2">
              <div>
                <label className="block text-[10.5px] opacity-70 mb-1">
                  {isFr ? "Langue de l'app" : "App language"}
                </label>
                <KaonaSelect
                  value={uiLanguageSetting}
                  onChange={(e) => setUiLanguage(e.target.value as UiLanguageSetting)}
                  className={`w-full px-2.5 py-1.5 rounded-xl border text-xs ${
                    isDark ? "bg-black/35 border-white/15 text-white" : "bg-white border-black/15 text-black"
                  }`}
                >
                  <option value="auto">Auto</option>
                  {UI_LANGUAGES.map((l) => (
                    <option key={l.code} value={l.code}>
                      {l.flag} · {l.nativeName}
                    </option>
                  ))}
                </KaonaSelect>
              </div>
              <div>
                <label className="block text-[10.5px] opacity-70 mb-1">
                  {isFr ? "Ton prénom (optionnel)" : "Your name (optional)"}
                </label>
                <input
                  type="text"
                  value={nameDraft}
                  onChange={(e) => setNameDraft(e.target.value)}
                  placeholder={isFr ? "Ex : Alex" : "e.g. Alex"}
                  className={`w-full px-2.5 py-1.5 rounded-xl border text-xs focus:outline-none ${
                    isDark ? "bg-black/35 border-white/15 text-white" : "bg-white border-black/15 text-black"
                  }`}
                />
              </div>
            </div>
          </>
        )}

        {step === 1 && (
          <>
            <p className="leading-relaxed opacity-90">
              {isFr
                ? "Détection automatique de ton matériel pour calibrer le modèle vocal local faster-whisper optimal :"
                : "Automatic hardware check to select the optimal local faster-whisper speech model:"}
            </p>
            <div className="p-2.5 rounded-2xl bg-black/25 border border-white/12 space-y-2">
              <div className="flex items-center justify-between gap-2">
                <span className="flex items-center gap-1.5 font-medium truncate">
                  <Cpu className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />
                  <span className="truncate">
                    {hwStatus?.hardware?.gpu_name || "CPU / GPU Local"}
                    {hwStatus?.hardware?.vram_total_mb
                      ? ` (${Math.round(hwStatus.hardware.vram_total_mb / 1024)} Go VRAM)`
                      : ""}
                  </span>
                </span>
                {hwStatus?.active_model_cached || hwStatus?.any_model_cached ? (
                  <span className="px-2 py-0.5 rounded-full bg-emerald-500/20 border border-emerald-400/40 text-emerald-300 text-[10.5px] font-semibold shrink-0">
                    {hwStatus?.active_model} {isFr ? "prêt" : "ready"}
                  </span>
                ) : (
                  <span className="px-2 py-0.5 rounded-full bg-amber-500/20 border border-amber-400/40 text-amber-200 text-[10.5px] font-medium shrink-0">
                    {isFr ? "À télécharger" : "Download needed"}
                  </span>
                )}
              </div>

              {isDownloading ? (
                <div className="space-y-1.5">
                  <div className="w-full h-2 rounded-full bg-white/10 overflow-hidden">
                    <div
                      className="h-full bg-gradient-to-r from-[#c4a8ff] to-[#68bdb0] transition-all duration-150"
                      style={{ width: `${Math.max(4, dlState?.percent || 5)}%` }}
                    />
                  </div>
                  <div className="flex items-center justify-between text-[10.5px] font-mono opacity-85">
                    <span>
                      {dlState?.downloaded_mb || 0} / {dlState?.total_mb || recMeta?.approx_mb || 0} Mo (
                      {dlState?.speed_mbps || 0} Mo/s)
                    </span>
                    <button
                      type="button"
                      onClick={handleCancelDownload}
                      className="text-rose-300 hover:underline cursor-pointer"
                    >
                      {isFr ? "Annuler" : "Cancel"}
                    </button>
                  </div>
                </div>
              ) : !hwStatus?.any_model_cached ? (
                <button
                  type="button"
                  onClick={() => handleDownloadRecommended(recModelId)}
                  className="w-full py-1.5 px-3 rounded-xl bg-[#c4a8ff] hover:bg-[#d2bcff] text-[#110e1b] font-semibold text-[11px] flex items-center justify-center gap-1.5 cursor-pointer transition"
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
          </>
        )}

        {step === 2 && (
          <>
            <p className="leading-relaxed opacity-90">
              {isFr
                ? "Ton micro est prêt. Active si besoin le filtre neuronal « Studio Voice » (GTCRN, 0 Mo de VRAM GPU) pour supprimer ventilateurs, clavier et réverbération."
                : "Your mic is live. Enable the neural 'Studio Voice' filter (GTCRN, 0 MB GPU VRAM) anytime to remove fan noise, keyboard clicks, and room echo."}
            </p>
            <div className="px-3 py-2 rounded-2xl bg-black/25 border border-white/10 flex items-center justify-between gap-2">
              <div className="flex items-center gap-1 h-5">
                {(liveBars.length ? liveBars.slice(0, 12) : Array(12).fill(0.15)).map((b, idx) => (
                  <span
                    key={idx}
                    style={{ height: `${Math.max(4, Math.min(20, Math.round(b * 22)))}px` }}
                    className="w-1 rounded-full bg-[#c4a8ff] transition-all duration-75"
                  />
                ))}
              </div>
              <button
                type="button"
                onClick={() => onUpdateSetting("studio_voice_enabled", !studioVoiceEnabled)}
                className={`px-2.5 py-1 rounded-xl text-[11px] font-semibold flex items-center gap-1.5 cursor-pointer transition ${
                  studioVoiceEnabled
                    ? "bg-[#68bdb0] text-[#091513]"
                    : "bg-white/10 hover:bg-white/20 text-current"
                }`}
              >
                <Volume2 className="w-3.5 h-3.5" />
                <span>Studio Voice {studioVoiceEnabled ? "ON" : "OFF"}</span>
              </button>
            </div>
          </>
        )}

        {step === 3 && (
          <>
            <p className="leading-relaxed opacity-90">
              {isFr
                ? "Place ton curseur dans n'importe quelle application et maintiens ton raccourci pour dicter instantanément avec aperçu des mots en direct dans la Pilule :"
                : "Place your cursor in any app and hold your Push-to-Talk shortcut to dictate with real-time streaming words in the Floating Pill:"}
            </p>
            <div className="p-2.5 rounded-2xl bg-[#c4a8ff]/15 border border-[#c4a8ff]/35 flex items-center justify-between gap-2">
              <span className="font-mono text-xs font-bold text-[#e6d7ff]">
                <InlineIcon icon={Keyboard} size={13} />{shortcutLabel(pttShortcut || "RightCtrl")}
              </span>
              <button
                type="button"
                onClick={triggerTestDictation}
                className="px-3 py-1 rounded-xl bg-[#c4a8ff] text-[#110e1b] font-semibold text-[11px] flex items-center gap-1 cursor-pointer"
              >
                <Mic className="w-3 h-3" />
                <span>{testingMic ? "…" : isFr ? "Tester la pilule" : "Test Pill"}</span>
              </button>
            </div>
          </>
        )}

        {step === 4 && (
          <>
            <p className="leading-relaxed opacity-90">
              {isFr
                ? "Presse Ctrl+K à tout moment pour ouvrir « Ask Kaona Memory » et interroger l'intégralité de ta mémoire vocale (dictées PC & Mobile, réunions et notes)."
                : "Press Ctrl+K anytime to open 'Ask Kaona Memory' and search or question your entire vocal memory across PC, Mobile, meetings, and notes."}
            </p>
            <button
              type="button"
              onClick={onOpenAskMemory}
              className="w-full py-2 px-3 rounded-2xl bg-white/10 hover:bg-white/15 border border-white/15 flex items-center justify-between text-xs font-medium cursor-pointer transition"
            >
              <span className="flex items-center gap-2">
                <Search className="w-3.5 h-3.5 text-[#c4a8ff]" />
                <span>{isFr ? "Ouvrir Ask Kaona Memory" : "Open Ask Kaona Memory"}</span>
              </span>
              <kbd className="px-2 py-0.5 rounded bg-black/30 font-mono text-[10.5px]">Ctrl+K</kbd>
            </button>
          </>
        )}

        {step === 5 && (
          <>
            <p className="leading-relaxed opacity-90">
              {isFr
                ? "Dans Paramètres → Compte, scanne le QR Code « Continuity Mic » (ou installe la bulle Android Kaona Flow), active le Mode 100 % Local Strict ou connecte le serveur MCP !"
                : "In Settings → Account, scan the 'Continuity Mic' QR Code (or pair the Android Floating Bubble), enable 100% Strict Local Mode, or connect the MCP server!"}
            </p>
            <button
              type="button"
              onClick={() => {
                onJumpToAccountSettings();
                handleDismiss();
              }}
              className="w-full py-2 px-3 rounded-2xl bg-[#68bdb0]/20 hover:bg-[#68bdb0]/30 border border-[#68bdb0]/40 flex items-center justify-center gap-2 text-xs font-semibold text-[#9fd9cf] cursor-pointer transition"
            >
              <QrCode className="w-3.5 h-3.5" />
              <span>{isFr ? "Voir QR Mobile, 100% Local & MCP" : "View Mobile QR, 100% Local & MCP"}</span>
            </button>
          </>
        )}
      </div>

      {/* Progress Dots + Navigation Footer */}
      <div className="pt-2.5 border-t border-white/10 flex items-center justify-between gap-2">
        <div className="flex items-center gap-1.5">
          {Array.from({ length: totalSteps }).map((_, idx) => (
            <button
              key={idx}
              type="button"
              onClick={() => setStep(idx)}
              aria-label={`Step ${idx + 1}`}
              className={`h-1.5 rounded-full transition-all cursor-pointer ${
                idx === step ? "w-5 bg-[#c4a8ff]" : "w-1.5 bg-white/25 hover:bg-white/45"
              }`}
            />
          ))}
        </div>

        <div className="flex items-center gap-1.5">
          {step > 0 && (
            <button
              type="button"
              onClick={() => setStep(step - 1)}
              className={`px-2.5 py-1 rounded-xl text-[11px] cursor-pointer ${
                isDark ? "bg-white/10 hover:bg-white/15" : "bg-black/8 hover:bg-black/15"
              }`}
            >
              {isFr ? "Précédent" : "Back"}
            </button>
          )}
          <button
            type="button"
            onClick={handleNext}
            className="px-3.5 py-1 rounded-xl text-[11px] font-semibold bg-[#c4a8ff] hover:bg-[#d2bcff] text-[#110e1b] flex items-center gap-1 cursor-pointer transition"
          >
            {step + 1 === totalSteps ? (
              <>
                <Check className="w-3 h-3" />
                <span>{isFr ? "Terminer" : "Done"}</span>
              </>
            ) : (
              <span>{isFr ? "Suivant →" : "Next →"}</span>
            )}
          </button>
        </div>
      </div>
    </aside>
  );
};

export default OnboardingTour;
