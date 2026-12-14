import React, { useEffect, useRef, useState } from "react";
import {
  Check,
  Eye,
  Layers,
  Move,
  Palette,
  RotateCcw,
  Sparkles,
  Square,
  X,
} from "lucide-react";
import { apiFetch } from "../api";
import { KaonaToggleCheckbox } from "./KaonaMotionKit";
import {
  computePillVisuals,
  DEFAULT_PILL_APPEARANCE,
  extractPillAppearanceFromSettings,
  getReadableInkForAccent,
  hexToRgba,
  PILL_ACCENT_PRESETS,
  PillCaptionPosition,
  PillGlowIntensity,
  PillScreenAnchor,
  PillSurfaceStyle,
  PillTargetLabelMode,
} from "../pillTheme";

interface PillAppearanceStudioCardProps {
  settings: any;
  isDark: boolean;
  bgCard: string;
  bgSubtle: string;
  bgHoverRow: string;
  textPrimary: string;
  textSecondary: string;
  textMuted: string;
  btnSecondary: string;
  onPatchSettings: (patch: Record<string, any>) => Promise<void> | void;
}

const PREVIEW_BARS = [0.18, 0.34, 0.62, 0.88, 0.52, 0.28, 0.74, 0.96, 0.92, 0.68, 0.35, 0.58, 0.84, 0.48, 0.25, 0.16];

export const PillAppearanceStudioCard: React.FC<PillAppearanceStudioCardProps> = ({
  settings,
  isDark,
  bgCard,
  bgSubtle,
  bgHoverRow,
  textPrimary,
  textSecondary,
  textMuted,
  btnSecondary,
  onPatchSettings,
}) => {
  const baseCfg = extractPillAppearanceFromSettings(settings);
  const [draftOpacity, setDraftOpacity] = useState<number | null>(null);
  const [draftBlur, setDraftBlur] = useState<number | null>(null);
  const patchTimerRef = useRef<number | null>(null);
  const clearDraftTimerRef = useRef<number | null>(null);
  const pendingPatchRef = useRef<Record<string, any>>({});

  useEffect(() => {
    return () => {
      if (patchTimerRef.current) window.clearTimeout(patchTimerRef.current);
      if (clearDraftTimerRef.current) window.clearTimeout(clearDraftTimerRef.current);
    };
  }, []);

  const flushDebouncedPatch = (clearDrafts = false) => {
    if (patchTimerRef.current) {
      window.clearTimeout(patchTimerRef.current);
      patchTimerRef.current = null;
    }
    const payload = { ...pendingPatchRef.current };
    pendingPatchRef.current = {};
    if (Object.keys(payload).length > 0) {
      onPatchSettings(payload);
    }
    if (clearDrafts) {
      if (clearDraftTimerRef.current) window.clearTimeout(clearDraftTimerRef.current);
      clearDraftTimerRef.current = window.setTimeout(() => {
        setDraftOpacity(null);
        setDraftBlur(null);
      }, 180);
    }
  };

  const beginSliderDrag = () => {
    if (clearDraftTimerRef.current) {
      window.clearTimeout(clearDraftTimerRef.current);
      clearDraftTimerRef.current = null;
    }
    const handleGlobalRelease = () => {
      window.removeEventListener("pointerup", handleGlobalRelease);
      window.removeEventListener("pointercancel", handleGlobalRelease);
      window.removeEventListener("mouseup", handleGlobalRelease);
      flushDebouncedPatch(true);
    };
    window.addEventListener("pointerup", handleGlobalRelease);
    window.addEventListener("pointercancel", handleGlobalRelease);
    window.addEventListener("mouseup", handleGlobalRelease);
  };

  const scheduleSliderPatch = (patch: Record<string, any>) => {
    pendingPatchRef.current = { ...pendingPatchRef.current, ...patch };
    if (patchTimerRef.current) window.clearTimeout(patchTimerRef.current);
    patchTimerRef.current = window.setTimeout(() => {
      flushDebouncedPatch(false);
    }, 55);
  };

  const cfg = {
    ...baseCfg,
    pill_opacity: draftOpacity !== null ? draftOpacity : baseCfg.pill_opacity,
    pill_blur_px: draftBlur !== null ? draftBlur : baseCfg.pill_blur_px,
  };
  const visuals = computePillVisuals(cfg, "listening");
  const [anchorSnapped, setAnchorSnapped] = useState<string | null>(null);

  const handleAnchorSelect = async (anchor: PillScreenAnchor) => {
    onPatchSettings({
      pill_screen_anchor: anchor,
      pill_position: { x: null, y: null },
    });
    window.kaonaElectron?.setPillAnchor?.(anchor);
    await apiFetch("/api/pill/anchor", {
      method: "POST",
      body: JSON.stringify({ anchor }),
    }).catch(() => {});
    setAnchorSnapped(anchor);
    window.setTimeout(() => setAnchorSnapped(null), 1800);
  };

  const resetAppearanceDefaults = () => {
    setDraftOpacity(null);
    setDraftBlur(null);
    onPatchSettings({ ...DEFAULT_PILL_APPEARANCE });
  };

  const renderPreviewLiveRow = (isMerged: boolean) => (
    <>
      {!isMerged && !cfg.pill_show_logo && (
        <span style={visuals.pulseDotStyle} className="w-2 h-2 rounded-full shrink-0" />
      )}
      <span className="text-[11.5px] leading-snug text-left flex-1 min-w-0">
        <span style={{ color: visuals.textPrimaryColor, opacity: 0.94 }}>
          On déplace les deux bulles ensemble{" "}
        </span>
        <span style={{ color: visuals.partialTextColor }} className="font-medium">
          avec correction en direct…
        </span>
      </span>
      {cfg.live_pill_realtime_correction &&
        (isMerged ? (
          <span
            style={{ color: visuals.accent1 }}
            className="shrink-0 inline-flex items-center opacity-90"
            title="Corrigé"
          >
            <Sparkles className="w-3 h-3" />
          </span>
        ) : (
          <span
            style={visuals.badgeStyle}
            className="text-[9.5px] font-semibold px-1.5 py-0.5 rounded-full shrink-0 flex items-center gap-0.5"
          >
            <Sparkles className="w-2.5 h-2.5" />
            <span>Corrigé</span>
          </span>
        ))}
    </>
  );

  return (
    <div className={`p-5 rounded-2xl border space-y-5 ${bgCard}`}>
      {/* Header */}
      <div className="flex items-start justify-between gap-3 flex-wrap">
        <div>
          <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
            <Palette className="w-4 h-4 text-[#c4a8ff]" />
            <span>Studio d’apparence & Position des Bulles de Dictée</span>
          </h3>
          <p className={`text-xs mt-0.5 ${textSecondary}`}>
            Personnalisez la pilule et sa bulle temps réel : elles se déplacent ensemble au clic-glisser où vous voulez.
          </p>
        </div>
        <button
          type="button"
          onClick={resetAppearanceDefaults}
          className={`px-3 py-1.5 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
        >
          <RotateCcw className="w-3.5 h-3.5 text-[#c4a8ff]" />
          <span>Style par défaut</span>
        </button>
      </div>

      {/* Live Interactive Preview */}
      <div
        className="relative rounded-2xl border overflow-hidden p-5 flex flex-col items-center justify-center min-h-[156px]"
        style={{
          background:
            "radial-gradient(circle at 24% 32%, rgba(196,168,255,0.34), transparent 48%), radial-gradient(circle at 76% 68%, rgba(143,211,255,0.28), transparent 48%), linear-gradient(135deg, #101422 0%, #1b2236 50%, #111624 100%)",
          borderColor: isDark ? "rgba(255,255,255,0.12)" : "rgba(20,22,34,0.14)",
        }}
      >
        <div
          className="absolute inset-0 opacity-30 pointer-events-none"
          style={{
            backgroundImage:
              "linear-gradient(to right, rgba(255,255,255,0.16) 1px, transparent 1px), linear-gradient(to bottom, rgba(255,255,255,0.16) 1px, transparent 1px)",
            backgroundSize: "22px 22px",
          }}
        />
        {/* Subtle simulated editor lines behind the pill so Background Opacity & Blur are visibly testable */}
        <div className="absolute inset-x-10 inset-y-6 flex flex-col justify-center gap-2 pointer-events-none opacity-45 select-none">
          <div className="flex items-center gap-2 justify-center">
            <span className="h-2 w-20 rounded-full bg-[#c4a8ff]/45" />
            <span className="h-2 w-36 rounded-full bg-white/35" />
            <span className="h-2 w-24 rounded-full bg-[#8fd3ff]/45" />
          </div>
          <div className="flex items-center gap-2 justify-center">
            <span className="h-2 w-28 rounded-full bg-white/30" />
            <span className="h-2 w-44 rounded-full bg-emerald-300/35" />
            <span className="h-2 w-16 rounded-full bg-amber-300/35" />
          </div>
          <div className="flex items-center gap-2 justify-center">
            <span className="h-2 w-16 rounded-full bg-[#8fd3ff]/40" />
            <span className="h-2 w-32 rounded-full bg-white/35" />
            <span className="h-2 w-28 rounded-full bg-[#c4a8ff]/40" />
          </div>
        </div>
        <span className="absolute top-2.5 left-3 text-[10px] font-medium uppercase tracking-wider text-white/55">
          Aperçu interactif en direct
        </span>

        <div
          className={`relative z-10 flex items-center gap-2 ${
            cfg.pill_caption_position === "below" ? "flex-col-reverse" : "flex-col"
          }`}
        >
          {/* Preview Separate Live Bubble */}
          {cfg.live_pill_streaming && cfg.pill_caption_position !== "merged" && (
            <div
              style={{
                ...visuals.liveBubbleStyle,
                color: visuals.textPrimaryColor,
              }}
              className="max-w-[460px] px-3.5 py-2 rounded-2xl flex items-center gap-2.5 transition-all"
            >
              {renderPreviewLiveRow(false)}
            </div>
          )}

          {/* Preview Main Pill (or Merged Single Bubble) */}
          <div
            style={{
              ...visuals.capsuleStyle,
              color: visuals.textPrimaryColor,
            }}
            className={`transition-all ${
              cfg.live_pill_streaming && cfg.pill_caption_position === "merged"
                ? "rounded-2xl px-4 py-2.5 min-w-[340px] max-w-[480px] flex flex-col gap-2"
                : "rounded-full h-[44px] px-4 gap-3 min-w-[320px] max-w-[480px] flex items-center justify-between"
            }`}
          >
            {cfg.live_pill_streaming && cfg.pill_caption_position === "merged" && (
              <div
                className="w-full flex items-center gap-2 pb-1.5 border-b"
                style={{ borderColor: visuals.isLight ? "rgba(20,22,34,0.10)" : "rgba(255,255,255,0.10)" }}
              >
                {renderPreviewLiveRow(true)}
              </div>
            )}

            <div className="w-full flex items-center justify-between gap-2.5 whitespace-nowrap">
              <div className="inline-flex items-center gap-2 shrink-0">
                {cfg.pill_show_logo && (
                  <img src="./orb-soft.png" alt="" className="w-4 h-4 object-contain shrink-0 block" />
                )}
                {cfg.pill_show_app_name && cfg.pill_target_label_mode !== "hidden" && (
                  <span style={{ color: visuals.textPrimaryColor }} className="text-[11.5px] font-medium">
                    {cfg.pill_target_label_mode === "style_name" ? "Code & AI Agents" : "Antigravity"}
                  </span>
                )}
                {cfg.pill_show_app_name && cfg.pill_target_label_mode !== "hidden" && cfg.pill_show_timer && (
                  <span style={{ color: visuals.textMutedColor }} className="text-[10px]">
                    •
                  </span>
                )}
                {cfg.pill_show_timer && (
                  <span style={{ color: visuals.accent1 }} className="text-[11.5px] font-semibold tabular-nums">
                    0:14
                  </span>
                )}
              </div>

              <div className="flex items-center justify-center gap-[3px] h-6 flex-1 min-w-[80px] px-1">
                {PREVIEW_BARS.map((v, i) => (
                  <span
                    key={i}
                    style={{
                      height: `${Math.max(4, Math.round(v * 22))}px`,
                      ...(v > 0.2 ? visuals.activeBarStyle : { backgroundColor: visuals.idleBarColor }),
                    }}
                    className="w-[2.5px] rounded-full"
                  />
                ))}
              </div>

              <div className="inline-flex items-center gap-1.5 shrink-0">
                <span
                  style={visuals.stopBtnStyle}
                  className="w-6 h-6 rounded-full flex items-center justify-center"
                >
                  <Square className="w-2.5 h-2.5 fill-current" />
                </span>
                <span
                  style={visuals.cancelBtnStyle}
                  className="w-6 h-6 rounded-full flex items-center justify-center"
                >
                  <X className="w-3 h-3" />
                </span>
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* 1. Positionnement & Solidarité des Bulles */}
      <div className="space-y-3">
        <div className="flex items-center gap-2">
          <Move className="w-3.5 h-3.5 text-[#c4a8ff]" />
          <span className={`text-xs font-semibold ${textPrimary}`}>
            Position à l’écran & Disposition des deux bulles
          </span>
        </div>

        <div className="grid grid-cols-2 sm:grid-cols-5 gap-2">
          {(
            [
              { id: "bottom-center", label: "Bas Centre" },
              { id: "top-center", label: "Haut Centre" },
              { id: "bottom-right", label: "Bas Droite" },
              { id: "bottom-left", label: "Bas Gauche" },
              { id: "top-right", label: "Haut Droite" },
            ] as { id: PillScreenAnchor; label: string }[]
          ).map((anc) => {
            const hasCustomPos =
              settings?.pill_position &&
              settings.pill_position.x !== null &&
              settings.pill_position.x !== undefined;
            const active = cfg.pill_screen_anchor === anc.id && !hasCustomPos;
            return (
              <button
                key={anc.id}
                type="button"
                onClick={() => handleAnchorSelect(anc.id)}
                className={`px-2.5 py-2 rounded-xl border text-xs font-medium flex items-center justify-center gap-1.5 cursor-pointer transition ${
                  active
                    ? "border-[#c4a8ff]/65 bg-[#c4a8ff]/15 text-[#c4a8ff]"
                    : `${bgSubtle} ${textPrimary} ${bgHoverRow}`
                }`}
              >
                <span>{anchorSnapped === anc.id ? `${anc.label}` : anc.label}</span>
              </button>
            );
          })}
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
          {(
            [
              { id: "above", label: "Bulle live au-dessus", desc: "2 bulles solidaires (texte en haut)" },
              { id: "below", label: "Bulle live en dessous", desc: "2 bulles solidaires (texte en bas)" },
              { id: "merged", label: "Bulle unique fusionnée", desc: "Tout-en-un dans la même capsule" },
            ] as { id: PillCaptionPosition; label: string; desc: string }[]
          ).map((opt) => {
            const active = cfg.pill_caption_position === opt.id;
            return (
              <button
                key={opt.id}
                type="button"
                onClick={() => onPatchSettings({ pill_caption_position: opt.id })}
                className={`p-2.5 rounded-xl border text-left transition cursor-pointer ${
                  active
                    ? isDark
                      ? "border-[#c4a8ff]/65 bg-[#c4a8ff]/15"
                      : "border-[#14151a] bg-black/[0.04]"
                    : `${bgSubtle} ${bgHoverRow}`
                }`}
              >
                <div className="flex items-center justify-between gap-1.5">
                  <span className={`text-xs font-semibold ${textPrimary}`}>{opt.label}</span>
                  {active && <Check className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />}
                </div>
                <div className={`text-[10.5px] mt-0.5 ${textSecondary}`}>{opt.desc}</div>
              </button>
            );
          })}
        </div>
      </div>

      {/* 2. Style de Surface (Glassmorphism / Translucide / Sombre / Clair) + Opacité & Flou */}
      <div className="space-y-3 pt-2 border-t border-white/10">
        <div className="flex items-center gap-2">
          <Layers className="w-3.5 h-3.5 text-[#c4a8ff]" />
          <span className={`text-xs font-semibold ${textPrimary}`}>
            Matière des bulles, Transparence & Flou (Blur)
          </span>
        </div>

        <div className="grid grid-cols-2 sm:grid-cols-4 gap-2">
          {(
            [
              { id: "glassmorphism", label: "Glassmorphism", desc: "Verre dépoli & reflets" },
              { id: "translucent", label: "Translucide", desc: "Ultra léger & aérien" },
              { id: "dark_solid", label: "Sombre Opaque", desc: "Carbone OLED profond" },
              { id: "frosted_light", label: "Clair Givré", desc: "Perle lumineuse" },
            ] as { id: PillSurfaceStyle; label: string; desc: string }[]
          ).map((st) => {
            const active = cfg.pill_surface_style === st.id;
            return (
              <button
                key={st.id}
                type="button"
                onClick={() => onPatchSettings({ pill_surface_style: st.id })}
                className={`p-2.5 rounded-xl border text-left transition cursor-pointer ${
                  active
                    ? isDark
                      ? "border-[#c4a8ff]/65 bg-[#c4a8ff]/15"
                      : "border-[#14151a] bg-black/[0.04]"
                    : `${bgSubtle} ${bgHoverRow}`
                }`}
              >
                <div className="flex items-center justify-between gap-1">
                  <span className={`text-xs font-semibold ${textPrimary}`}>{st.label}</span>
                  {active && <Check className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />}
                </div>
                <div className={`text-[10.5px] mt-0.5 ${textSecondary}`}>{st.desc}</div>
              </button>
            );
          })}
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
          <div className={`p-3 rounded-xl border space-y-1.5 ${bgSubtle}`}>
            <div className="flex items-center justify-between text-xs">
              <span className={textPrimary}>Opacité du fond</span>
              <span className={`font-mono text-[11px] ${textMuted}`}>{Math.round(cfg.pill_opacity * 100)} %</span>
            </div>
            <input
              type="range"
              min={20}
              max={100}
              step={2}
              value={Math.round(cfg.pill_opacity * 100)}
              onPointerDown={beginSliderDrag}
              onChange={(e) => {
                const next = Number(e.target.value) / 100;
                setDraftOpacity(next);
                scheduleSliderPatch({ pill_opacity: next });
              }}
              onKeyUp={() => flushDebouncedPatch(true)}
              onBlur={() => flushDebouncedPatch(true)}
              className="w-full accent-[#c4a8ff] cursor-pointer"
            />
          </div>

          <div className={`p-3 rounded-xl border space-y-1.5 ${bgSubtle}`}>
            <div className="flex items-center justify-between text-xs">
              <span className={textPrimary}>Flou d’arrière-plan (Blur)</span>
              <span className={`font-mono text-[11px] ${textMuted}`}>{cfg.pill_blur_px} px</span>
            </div>
            <input
              type="range"
              min={0}
              max={32}
              step={2}
              value={cfg.pill_blur_px}
              onPointerDown={beginSliderDrag}
              onChange={(e) => {
                const next = Number(e.target.value);
                setDraftBlur(next);
                scheduleSliderPatch({ pill_blur_px: next });
              }}
              onKeyUp={() => flushDebouncedPatch(true)}
              onBlur={() => flushDebouncedPatch(true)}
              className="w-full accent-[#c4a8ff] cursor-pointer"
            />
          </div>
        </div>
      </div>

      {/* 3. Couleurs d'Accent (1 ou 2 couleurs) & Intensité du Glow */}
      <div className="space-y-3 pt-2 border-t border-white/10">
        <div className="flex items-center justify-between gap-2 flex-wrap">
          <div className="flex items-center gap-2">
            <Sparkles className="w-3.5 h-3.5 text-[#c4a8ff]" />
            <span className={`text-xs font-semibold ${textPrimary}`}>
              Couleurs d’accent (1 ou 2 couleurs) & Halo lumineux (Glow)
            </span>
          </div>
          <label className="flex items-center gap-2 text-xs cursor-pointer select-none">
            <KaonaToggleCheckbox
              checked={cfg.pill_dual_accent_enabled}
              onChange={(e) => onPatchSettings({ pill_dual_accent_enabled: e.target.checked })}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span className={textPrimary}>Activer une 2ᵉ couleur d’accent (Dégradé)</span>
          </label>
        </div>

        {/* Colored Accent Pills (no inner dots / puces — the pills themselves carry the accent color!) */}
        <div className="flex items-center gap-2 flex-wrap">
          {PILL_ACCENT_PRESETS.map((preset) => {
            const isMatch =
              cfg.pill_accent_primary.toLowerCase() === preset.primary.toLowerCase() &&
              cfg.pill_dual_accent_enabled === preset.dual &&
              (!preset.dual || cfg.pill_accent_secondary.toLowerCase() === preset.secondary.toLowerCase());
            const pillBg = preset.dual
              ? `linear-gradient(135deg, ${preset.primary} 0%, ${preset.secondary} 100%)`
              : preset.primary;
            const inkColor = getReadableInkForAccent(preset.primary, preset.dual ? preset.secondary : preset.primary);
            return (
              <button
                key={preset.id}
                type="button"
                onClick={() =>
                  onPatchSettings({
                    pill_accent_primary: preset.primary,
                    pill_dual_accent_enabled: preset.dual,
                    pill_accent_secondary: preset.secondary,
                  })
                }
                style={{
                  background: pillBg,
                  color: inkColor,
                  boxShadow: isMatch
                    ? isDark
                      ? `0 0 0 2px #0c0e14, 0 0 0 3.5px #ffffff, 0 4px 16px ${hexToRgba(preset.primary, 0.52)}, inset 0 1px 0 rgba(255,255,255,0.45)`
                      : `0 0 0 2px #ffffff, 0 0 0 3.5px #14151a, 0 4px 14px ${hexToRgba(preset.primary, 0.42)}, inset 0 1px 0 rgba(255,255,255,0.5)`
                    : "inset 0 1px 0 rgba(255,255,255,0.42), 0 2px 6px rgba(0,0,0,0.20)",
                }}
                className={`px-3.5 py-1.5 rounded-full text-[11.5px] font-semibold inline-flex items-center gap-1.5 cursor-pointer transition-all duration-150 ${
                  isMatch ? "opacity-100 scale-[1.02]" : "opacity-85 hover:opacity-100 hover:-translate-y-[0.5px]"
                }`}
              >
                {isMatch && <Check className="w-3 h-3 stroke-[2.75] shrink-0" />}
                <span>{preset.label}</span>
              </button>
            );
          })}
        </div>

        {/* Custom Color Pickers + Glow Selector */}
        <div className="grid grid-cols-1 sm:grid-cols-3 gap-2.5">
          <label className={`p-2.5 rounded-xl border flex items-center justify-between gap-2 cursor-pointer ${bgSubtle}`}>
            <span className={`text-xs font-medium ${textPrimary}`}>Couleur d’accent 1</span>
            <span
              style={{
                background: cfg.pill_accent_primary,
                color: getReadableInkForAccent(cfg.pill_accent_primary),
                boxShadow: "inset 0 1px 0 rgba(255,255,255,0.4), 0 2px 6px rgba(0,0,0,0.22)",
              }}
              className="relative px-3 py-1 rounded-full text-[11px] font-mono font-semibold uppercase inline-flex items-center justify-center shrink-0 transition hover:brightness-105"
            >
              <span>{cfg.pill_accent_primary}</span>
              <input
                type="color"
                value={cfg.pill_accent_primary}
                onChange={(e) => onPatchSettings({ pill_accent_primary: e.target.value })}
                className="absolute inset-0 w-full h-full opacity-0 cursor-pointer"
              />
            </span>
          </label>

          <label
            className={`p-2.5 rounded-xl border flex items-center justify-between gap-2 transition ${bgSubtle} ${
              cfg.pill_dual_accent_enabled ? "cursor-pointer opacity-100" : "opacity-45 pointer-events-none"
            }`}
          >
            <span className={`text-xs font-medium ${textPrimary}`}>Couleur d’accent 2</span>
            <span
              style={{
                background: cfg.pill_accent_secondary,
                color: getReadableInkForAccent(cfg.pill_accent_secondary),
                boxShadow: "inset 0 1px 0 rgba(255,255,255,0.4), 0 2px 6px rgba(0,0,0,0.22)",
              }}
              className="relative px-3 py-1 rounded-full text-[11px] font-mono font-semibold uppercase inline-flex items-center justify-center shrink-0 transition hover:brightness-105"
            >
              <span>{cfg.pill_accent_secondary}</span>
              <input
                type="color"
                disabled={!cfg.pill_dual_accent_enabled}
                value={cfg.pill_accent_secondary}
                onChange={(e) => onPatchSettings({ pill_accent_secondary: e.target.value })}
                className="absolute inset-0 w-full h-full opacity-0 cursor-pointer"
              />
            </span>
          </label>

          <div className={`p-2.5 rounded-xl border flex flex-col justify-center gap-1.5 ${bgSubtle}`}>
            <div className={`text-xs font-medium ${textPrimary}`}>Halo lumineux (Glow)</div>
            <div className="grid grid-cols-4 gap-1">
              {(
                [
                  { id: "none", label: "Aucun" },
                  { id: "subtle", label: "Subtil" },
                  { id: "medium", label: "Moyen" },
                  { id: "intense", label: "Intense" },
                ] as { id: PillGlowIntensity; label: string }[]
              ).map((g) => (
                <button
                  key={g.id}
                  type="button"
                  onClick={() => onPatchSettings({ pill_glow_intensity: g.id })}
                  className={`py-1 rounded-lg text-[10.5px] font-medium cursor-pointer transition ${
                    cfg.pill_glow_intensity === g.id
                      ? "bg-[#c4a8ff]/25 text-[#c4a8ff] border border-[#c4a8ff]/50"
                      : `${textSecondary} hover:bg-white/5`
                  }`}
                >
                  {g.label}
                </button>
              ))}
            </div>
          </div>
        </div>
      </div>

      {/* 4. Éléments visibles / masqués & Correction Temps Réel */}
      <div className="space-y-3 pt-2 border-t border-white/10">
        <div className="flex items-center gap-2">
          <Eye className="w-3.5 h-3.5 text-[#c4a8ff]" />
          <span className={`text-xs font-semibold ${textPrimary}`}>
            Éléments affichés ou masqués dans les bulles
          </span>
        </div>

        {/* Selector: Target App Name vs Style Profile vs Hidden */}
        <div className={`p-3 rounded-xl border space-y-2 ${bgSubtle}`}>
          <div className={`text-xs font-medium ${textPrimary}`}>
            Nom du logiciel cible dans la bulle de dictée
          </div>
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
            {(
              [
                {
                  id: "app_name",
                  label: "Nom du logiciel",
                  desc: "Ex : Antigravity, Claude Code, Discord",
                },
                {
                  id: "style_name",
                  label: "Profil de style",
                  desc: "Ex : Code & AI Agents, Messagerie",
                },
                {
                  id: "hidden",
                  label: "Masqué",
                  desc: "Aucun nom de logiciel ni profil",
                },
              ] as { id: PillTargetLabelMode; label: string; desc: string }[]
            ).map((opt) => {
              const active = cfg.pill_target_label_mode === opt.id;
              return (
                <button
                  key={opt.id}
                  type="button"
                  onClick={() =>
                    onPatchSettings({
                      pill_show_app_name: opt.id !== "hidden",
                      pill_target_label_mode: opt.id,
                    })
                  }
                  className={`p-2.5 rounded-xl border text-left transition cursor-pointer ${
                    active
                      ? isDark
                        ? "border-[#c4a8ff]/65 bg-[#c4a8ff]/15"
                        : "border-[#14151a] bg-black/[0.04]"
                      : `${bgCard} ${bgHoverRow}`
                  }`}
                >
                  <div className="flex items-center justify-between gap-1.5">
                    <span className={`text-xs font-semibold ${textPrimary}`}>{opt.label}</span>
                    {active && <Check className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />}
                  </div>
                  <div className={`text-[10.5px] mt-0.5 ${textSecondary}`}>{opt.desc}</div>
                </button>
              );
            })}
          </div>
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 md:grid-cols-3 gap-2">
          <label className={`p-2.5 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}>
            <KaonaToggleCheckbox
              checked={cfg.pill_show_logo}
              onChange={(e) => onPatchSettings({ pill_show_logo: e.target.checked })}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>Afficher le logo Kaona</span>
          </label>

          <label className={`p-2.5 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}>
            <KaonaToggleCheckbox
              checked={cfg.pill_show_app_name && cfg.pill_target_label_mode !== "hidden"}
              onChange={(e) =>
                onPatchSettings({
                  pill_show_app_name: e.target.checked,
                  pill_target_label_mode: e.target.checked
                    ? cfg.pill_target_label_mode === "hidden"
                      ? "app_name"
                      : cfg.pill_target_label_mode
                    : "hidden",
                })
              }
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>Afficher le nom de l’application</span>
          </label>

          <label className={`p-2.5 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}>
            <KaonaToggleCheckbox
              checked={cfg.pill_show_timer}
              onChange={(e) => onPatchSettings({ pill_show_timer: e.target.checked })}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>Afficher le chronomètre</span>
          </label>

          <label className={`p-2.5 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}>
            <KaonaToggleCheckbox
              checked={cfg.pill_show_shortcut}
              onChange={(e) => onPatchSettings({ pill_show_shortcut: e.target.checked })}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>Badge raccourci clavier (veille)</span>
          </label>

          <label className={`p-2.5 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}>
            <KaonaToggleCheckbox
              checked={cfg.live_pill_streaming}
              onChange={(e) => onPatchSettings({ live_pill_streaming: e.target.checked })}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>Bulle de texte en temps réel</span>
          </label>

          <label className={`p-2.5 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}>
            <KaonaToggleCheckbox
              checked={cfg.live_pill_realtime_correction}
              disabled={!cfg.live_pill_streaming}
              onChange={(e) => onPatchSettings({ live_pill_realtime_correction: e.target.checked })}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>Auto-correction IA en direct</span>
          </label>
        </div>
      </div>
    </div>
  );
};
