import React from "react";

export type PillScreenAnchor =
  | "bottom-center"
  | "top-center"
  | "bottom-right"
  | "bottom-left"
  | "top-right"
  | "top-left";

export type PillCaptionPosition = "above" | "below" | "merged";

export type PillSurfaceStyle = "glassmorphism" | "translucent" | "dark_solid" | "frosted_light";

export type PillGlowIntensity = "none" | "subtle" | "medium" | "intense";

export type PillTargetLabelMode = "app_name" | "style_name" | "hidden";

export interface PillAppearanceConfig {
  pill_screen_anchor: PillScreenAnchor;
  pill_caption_position: PillCaptionPosition;
  pill_surface_style: PillSurfaceStyle;
  pill_opacity: number;
  pill_blur_px: number;
  pill_accent_primary: string;
  pill_dual_accent_enabled: boolean;
  pill_accent_secondary: string;
  pill_glow_intensity: PillGlowIntensity;
  pill_show_logo: boolean;
  pill_show_app_name: boolean;
  pill_target_label_mode: PillTargetLabelMode;
  pill_show_timer: boolean;
  pill_show_shortcut: boolean;
  live_pill_streaming: boolean;
  live_pill_realtime_correction: boolean;
}

export const DEFAULT_PILL_APPEARANCE: PillAppearanceConfig = {
  pill_screen_anchor: "bottom-center",
  pill_caption_position: "above",
  pill_surface_style: "glassmorphism",
  pill_opacity: 0.88,
  pill_blur_px: 22,
  pill_accent_primary: "#c4a8ff",
  pill_dual_accent_enabled: true,
  pill_accent_secondary: "#8fd3ff",
  pill_glow_intensity: "medium",
  pill_show_logo: true,
  pill_show_app_name: true,
  pill_target_label_mode: "app_name",
  pill_show_timer: true,
  pill_show_shortcut: true,
  live_pill_streaming: true,
  live_pill_realtime_correction: true,
};

export const PILL_ACCENT_PRESETS: {
  id: string;
  label: string;
  primary: string;
  secondary: string;
  dual: boolean;
}[] = [
  { id: "kaona", label: "Kaona Aurore", primary: "#c4a8ff", secondary: "#8fd3ff", dual: true },
  { id: "cyber", label: "Néon Cyan & Émeraude", primary: "#38bdf8", secondary: "#34d399", dual: true },
  { id: "sunset", label: "Ambre & Corail", primary: "#fbbf24", secondary: "#fb7185", dual: true },
  { id: "orchid", label: "Fuchsia & Violet", primary: "#f472b6", secondary: "#a78bfa", dual: true },
  { id: "mono_violet", label: "Lavande Pure", primary: "#c4a8ff", secondary: "#c4a8ff", dual: false },
  { id: "mono_ice", label: "Blanc Cristal", primary: "#e2e8f0", secondary: "#e2e8f0", dual: false },
  { id: "mono_mint", label: "Menthe Studio", primary: "#68bdb0", secondary: "#68bdb0", dual: false },
];

export function normalizeHexColor(raw: string | undefined | null, fallback: string): string {
  if (!raw || typeof raw !== "string") return fallback;
  const trimmed = raw.trim();
  if (/^#[0-9a-fA-F]{6}$/.test(trimmed)) return trimmed.toLowerCase();
  if (/^#[0-9a-fA-F]{3}$/.test(trimmed)) {
    const r = trimmed[1];
    const g = trimmed[2];
    const b = trimmed[3];
    return `#${r}${r}${g}${g}${b}${b}`.toLowerCase();
  }
  return fallback;
}

function hexToRgbTuple(hex: string, fallback = "#c4a8ff"): [number, number, number] {
  const clean = normalizeHexColor(hex, fallback).slice(1);
  return [
    parseInt(clean.slice(0, 2), 16),
    parseInt(clean.slice(2, 4), 16),
    parseInt(clean.slice(4, 6), 16),
  ];
}

export function hexToRgba(hex: string, alpha: number): string {
  const [r, g, b] = hexToRgbTuple(hex, "#c4a8ff");
  const a = Math.max(0, Math.min(1, Number.isFinite(alpha) ? alpha : 1));
  return `rgba(${r}, ${g}, ${b}, ${Number(a.toFixed(3))})`;
}

export function mixHexColors(baseHex: string, tintHex: string, tintWeight: number): string {
  const [r1, g1, b1] = hexToRgbTuple(baseHex, "#121522");
  const [r2, g2, b2] = hexToRgbTuple(tintHex, "#c4a8ff");
  const w = Math.max(0, Math.min(1, Number.isFinite(tintWeight) ? tintWeight : 0));
  const r = Math.round(r1 * (1 - w) + r2 * w);
  const g = Math.round(g1 * (1 - w) + g2 * w);
  const b = Math.round(b1 * (1 - w) + b2 * w);
  return `#${r.toString(16).padStart(2, "0")}${g.toString(16).padStart(2, "0")}${b.toString(16).padStart(2, "0")}`;
}

export function mixHexToRgba(baseHex: string, tintHex: string, tintWeight: number, alpha: number): string {
  return hexToRgba(mixHexColors(baseHex, tintHex, tintWeight), alpha);
}

export function getReadableInkForAccent(primaryHex: string, secondaryHex?: string): string {
  const [r1, g1, b1] = hexToRgbTuple(primaryHex, "#c4a8ff");
  const [r2, g2, b2] = hexToRgbTuple(secondaryHex || primaryHex, primaryHex);
  const r = (r1 + r2) / 2;
  const g = (g1 + g2) / 2;
  const b = (b1 + b2) / 2;
  const srgb = [r, g, b].map((v) => {
    const c = v / 255;
    return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  });
  const lum = 0.2126 * srgb[0] + 0.7152 * srgb[1] + 0.0722 * srgb[2];
  return lum > 0.28 ? "#0b0d14" : "#f8fafc";
}

export function extractPillAppearanceFromSettings(s: any): PillAppearanceConfig {
  if (!s || typeof s !== "object") return { ...DEFAULT_PILL_APPEARANCE };
  const validAnchors: PillScreenAnchor[] = [
    "bottom-center",
    "top-center",
    "bottom-right",
    "bottom-left",
    "top-right",
    "top-left",
  ];
  const validCaptionPos: PillCaptionPosition[] = ["above", "below", "merged"];
  const validStyles: PillSurfaceStyle[] = ["glassmorphism", "translucent", "dark_solid", "frosted_light"];
  const validGlows: PillGlowIntensity[] = ["none", "subtle", "medium", "intense"];

  const anchor = validAnchors.includes(s.pill_screen_anchor) ? s.pill_screen_anchor : DEFAULT_PILL_APPEARANCE.pill_screen_anchor;
  const captionPos = validCaptionPos.includes(s.pill_caption_position)
    ? s.pill_caption_position
    : DEFAULT_PILL_APPEARANCE.pill_caption_position;
  const surface = validStyles.includes(s.pill_surface_style) ? s.pill_surface_style : DEFAULT_PILL_APPEARANCE.pill_surface_style;
  const glow = validGlows.includes(s.pill_glow_intensity) ? s.pill_glow_intensity : DEFAULT_PILL_APPEARANCE.pill_glow_intensity;

  const rawOp = Number(s.pill_opacity);
  const opacity = Number.isFinite(rawOp) ? Math.max(0.18, Math.min(1, rawOp)) : DEFAULT_PILL_APPEARANCE.pill_opacity;

  const rawBlur = Number(s.pill_blur_px);
  const blurPx = Number.isFinite(rawBlur) ? Math.max(0, Math.min(36, Math.round(rawBlur))) : DEFAULT_PILL_APPEARANCE.pill_blur_px;

  return {
    pill_screen_anchor: anchor,
    pill_caption_position: captionPos,
    pill_surface_style: surface,
    pill_opacity: opacity,
    pill_blur_px: blurPx,
    pill_accent_primary: normalizeHexColor(s.pill_accent_primary, DEFAULT_PILL_APPEARANCE.pill_accent_primary),
    pill_dual_accent_enabled:
      s.pill_dual_accent_enabled !== undefined ? Boolean(s.pill_dual_accent_enabled) : DEFAULT_PILL_APPEARANCE.pill_dual_accent_enabled,
    pill_accent_secondary: normalizeHexColor(s.pill_accent_secondary, DEFAULT_PILL_APPEARANCE.pill_accent_secondary),
    pill_glow_intensity: glow,
    pill_show_logo: s.pill_show_logo !== undefined ? Boolean(s.pill_show_logo) : true,
    pill_show_app_name:
      s.pill_target_label_mode === "hidden"
        ? false
        : s.pill_show_app_name !== undefined
          ? Boolean(s.pill_show_app_name)
          : true,
    pill_target_label_mode:
      s.pill_show_app_name === false
        ? "hidden"
        : s.pill_target_label_mode === "style_name" || s.pill_target_label_mode === "hidden" || s.pill_target_label_mode === "app_name"
          ? s.pill_target_label_mode
          : "app_name",
    pill_show_timer: s.pill_show_timer !== undefined ? Boolean(s.pill_show_timer) : true,
    pill_show_shortcut: s.pill_show_shortcut !== undefined ? Boolean(s.pill_show_shortcut) : true,
    live_pill_streaming: s.live_pill_streaming !== undefined ? Boolean(s.live_pill_streaming) : true,
    live_pill_realtime_correction:
      s.live_pill_realtime_correction !== undefined ? Boolean(s.live_pill_realtime_correction) : true,
  };
}

export interface ComputedPillVisuals {
  isLight: boolean;
  accent1: string;
  accent2: string;
  capsuleStyle: React.CSSProperties;
  liveBubbleStyle: React.CSSProperties;
  textPrimaryColor: string;
  textMutedColor: string;
  partialTextColor: string;
  badgeStyle: React.CSSProperties;
  stopBtnStyle: React.CSSProperties;
  cancelBtnStyle: React.CSSProperties;
  activeBarStyle: React.CSSProperties;
  /** Glow of the pill waveform: a filter on the bars' container, so it is not stretched with each bar. */
  activeBarGlow: string;
  idleBarColor: string;
  pulseDotStyle: React.CSSProperties;
}

export function computePillVisuals(
  cfg: PillAppearanceConfig,
  state: "idle" | "listening" | "processing" | "injected" | "error"
): ComputedPillVisuals {
  const accent1 = normalizeHexColor(cfg.pill_accent_primary, "#c4a8ff");
  const accent2 = cfg.pill_dual_accent_enabled
    ? normalizeHexColor(cfg.pill_accent_secondary, "#8fd3ff")
    : accent1;
  const isLight = cfg.pill_surface_style === "frosted_light";
  const op = Math.max(0.18, Math.min(1, cfg.pill_opacity));
  const blur = Math.max(0, Math.min(36, cfg.pill_blur_px));

  let bgCss = `rgba(14, 16, 24, ${op})`;
  let liveBgCss = `rgba(14, 16, 25, ${op})`;
  let effectiveBlur = blur;
  let innerHighlight = "inset 0 1px 0 rgba(255, 255, 255, 0.12)";

  if (cfg.pill_surface_style === "glassmorphism") {
    // True dark frosted aurora glass: blend accent RGB into deep glass base while preserving
    // the user's exact `op` alpha across 100% of every gradient stop (never fading alpha to ~12%).
    bgCss = cfg.pill_dual_accent_enabled
      ? `linear-gradient(135deg, ${mixHexToRgba("#151826", accent1, 0.10, op)} 0%, ${mixHexToRgba(
          "#131624",
          accent1,
          0.22,
          op
        )} 54%, ${mixHexToRgba("#101320", accent2, 0.18, op)} 100%)`
      : `linear-gradient(135deg, ${mixHexToRgba("#151826", accent1, 0.09, op)} 0%, ${mixHexToRgba(
          "#111421",
          accent1,
          0.20,
          op
        )} 100%)`;
    liveBgCss = cfg.pill_dual_accent_enabled
      ? `linear-gradient(135deg, ${mixHexToRgba("#141724", accent1, 0.08, op)} 0%, ${mixHexToRgba(
          "#121522",
          accent1,
          0.17,
          op
        )} 58%, ${mixHexToRgba("#0f121e", accent2, 0.15, op)} 100%)`
      : `linear-gradient(135deg, ${mixHexToRgba("#141724", accent1, 0.08, op)} 0%, ${mixHexToRgba(
          "#111420",
          accent1,
          0.16,
          op
        )} 100%)`;
    innerHighlight = "inset 0 1px 0.5px rgba(255, 255, 255, 0.22), inset 0 -1px 0 rgba(255, 255, 255, 0.05)";
  } else if (cfg.pill_surface_style === "translucent") {
    // Neutral smoked slate glass respecting `op` linearly from 18% to 100%
    bgCss = `linear-gradient(180deg, rgba(24, 27, 38, ${op}) 0%, rgba(14, 16, 24, ${op}) 100%)`;
    liveBgCss = `linear-gradient(180deg, rgba(22, 25, 36, ${op}) 0%, rgba(13, 15, 23, ${op}) 100%)`;
    effectiveBlur = Math.max(0, Math.round(blur * 0.7));
    innerHighlight = "inset 0 1px 0 rgba(255, 255, 255, 0.14)";
  } else if (cfg.pill_surface_style === "dark_solid") {
    // Deep OLED carbon respecting `op` across the entire slider (no 0.88 clamp!)
    bgCss = `rgba(7, 8, 12, ${op})`;
    liveBgCss = `rgba(8, 9, 14, ${op})`;
    effectiveBlur = blur;
    innerHighlight = "inset 0 1px 0 rgba(255, 255, 255, 0.08)";
  } else if (cfg.pill_surface_style === "frosted_light") {
    // Soft pearl glass tinted gently with accents while keeping exact `op` alpha end-to-end
    bgCss = cfg.pill_dual_accent_enabled
      ? `linear-gradient(135deg, ${mixHexToRgba("#eff1f8", accent1, 0.10, op)} 0%, ${mixHexToRgba(
          "#eaedf6",
          accent1,
          0.16,
          op
        )} 58%, ${mixHexToRgba("#e6eaf5", accent2, 0.15, op)} 100%)`
      : `linear-gradient(135deg, ${mixHexToRgba("#eff1f8", accent1, 0.08, op)} 0%, ${mixHexToRgba(
          "#e8ecf5",
          accent1,
          0.15,
          op
        )} 100%)`;
    liveBgCss = cfg.pill_dual_accent_enabled
      ? `linear-gradient(135deg, ${mixHexToRgba("#f1f3f9", accent1, 0.08, op)} 0%, ${mixHexToRgba(
          "#e9edf6",
          accent2,
          0.13,
          op
        )} 100%)`
      : mixHexToRgba("#eef0f7", accent1, 0.10, op);
    innerHighlight = "inset 0 1px 0 rgba(255, 255, 255, 0.82)";
  }

  const activeBoost = state === "listening" || state === "processing" ? 1.25 : 0.85;
  const baseDrop = isLight ? "0 8px 26px rgba(15, 18, 28, 0.22)" : "0 10px 28px rgba(0, 0, 0, 0.58)";
  let glowShadow = "";
  if (cfg.pill_glow_intensity === "subtle") {
    glowShadow = `, 0 0 ${Math.round(14 * activeBoost)}px ${hexToRgba(accent1, 0.22 * activeBoost)}${
      cfg.pill_dual_accent_enabled ? `, 0 0 ${Math.round(22 * activeBoost)}px ${hexToRgba(accent2, 0.14 * activeBoost)}` : ""
    }`;
  } else if (cfg.pill_glow_intensity === "medium") {
    glowShadow = `, 0 0 ${Math.round(20 * activeBoost)}px ${hexToRgba(accent1, 0.36 * activeBoost)}${
      cfg.pill_dual_accent_enabled ? `, 0 0 ${Math.round(34 * activeBoost)}px ${hexToRgba(accent2, 0.24 * activeBoost)}` : ""
    }`;
  } else if (cfg.pill_glow_intensity === "intense") {
    glowShadow = `, 0 0 ${Math.round(26 * activeBoost)}px ${hexToRgba(accent1, 0.58 * activeBoost)}, 0 0 ${Math.round(
      48 * activeBoost
    )}px ${hexToRgba(accent2, 0.40 * activeBoost)}`;
  }

  const borderAlpha = state === "listening" ? 0.54 : 0.38;
  const borderColor =
    cfg.pill_surface_style === "translucent"
      ? isLight
        ? "rgba(20, 22, 34, 0.22)"
        : "rgba(255, 255, 255, 0.18)"
      : hexToRgba(accent1, isLight ? Math.min(0.75, borderAlpha + 0.15) : borderAlpha);
  const filterVal = effectiveBlur > 0 ? `blur(${effectiveBlur}px) saturate(180%)` : "none";
  const readableTextShadow = isLight ? "0 1px 0 rgba(255, 255, 255, 0.55)" : "0 1px 2px rgba(0, 0, 0, 0.62)";

  const capsuleStyle: React.CSSProperties = {
    background: bgCss,
    border: `1px solid ${borderColor}`,
    boxShadow: `${innerHighlight}, ${baseDrop}${glowShadow}`,
    backdropFilter: filterVal,
    WebkitBackdropFilter: filterVal,
    textShadow: readableTextShadow,
  };

  const liveBubbleStyle: React.CSSProperties = {
    background: liveBgCss,
    border: `1px solid ${
      cfg.pill_surface_style === "translucent"
        ? "rgba(255, 255, 255, 0.16)"
        : hexToRgba(accent2, isLight ? 0.48 : 0.38)
    }`,
    boxShadow: `${innerHighlight}, ${baseDrop}${
      cfg.pill_glow_intensity === "intense" || cfg.pill_glow_intensity === "medium"
        ? `, 0 0 18px ${hexToRgba(accent2, cfg.pill_glow_intensity === "intense" ? 0.34 : 0.18)}`
        : ""
    }`,
    backdropFilter: filterVal,
    WebkitBackdropFilter: filterVal,
    textShadow: readableTextShadow,
  };

  return {
    isLight,
    accent1,
    accent2,
    capsuleStyle,
    liveBubbleStyle,
    textPrimaryColor: isLight ? "#151722" : "#f7f8fc",
    textMutedColor: isLight ? "rgba(21, 23, 34, 0.65)" : "rgba(247, 248, 252, 0.72)",
    partialTextColor: isLight ? mixHexColors("#1b1f33", accent1, 0.52) : mixHexColors("#ffffff", accent2, 0.78),
    badgeStyle: {
      background: hexToRgba(accent1, isLight ? 0.18 : 0.20),
      border: `1px solid ${hexToRgba(accent1, isLight ? 0.44 : 0.38)}`,
      color: isLight ? "#1a1d2c" : "#f7f8fc",
    },
    stopBtnStyle: {
      background: cfg.pill_dual_accent_enabled
        ? `linear-gradient(135deg, ${hexToRgba(accent1, 0.34)}, ${hexToRgba(accent2, 0.30)})`
        : hexToRgba(accent1, 0.30),
      border: `1px solid ${hexToRgba(accent1, 0.58)}`,
      color: isLight ? "#151722" : "#ffffff",
    },
    cancelBtnStyle: {
      background: isLight ? "rgba(20, 22, 34, 0.09)" : "rgba(255, 255, 255, 0.11)",
      border: `1px solid ${isLight ? "rgba(20, 22, 34, 0.16)" : "rgba(255, 255, 255, 0.16)"}`,
      color: isLight ? "rgba(21, 23, 34, 0.80)" : "rgba(247, 248, 252, 0.85)",
    },
    activeBarStyle: {
      background: `linear-gradient(to top, ${accent1}, ${accent2})`,
      boxShadow:
        cfg.pill_glow_intensity === "none"
          ? "none"
          : `0 0 ${cfg.pill_glow_intensity === "intense" ? 10 : 6}px ${hexToRgba(accent1, 0.65)}`,
    },
    activeBarGlow:
      cfg.pill_glow_intensity === "none"
        ? "none"
        : `drop-shadow(0 0 ${cfg.pill_glow_intensity === "intense" ? 5 : 3}px ${hexToRgba(accent1, 0.65)})`,
    idleBarColor: isLight ? "rgba(21, 23, 34, 0.30)" : "rgba(247, 248, 252, 0.34)",
    pulseDotStyle: {
      background: `linear-gradient(135deg, ${accent1}, ${accent2})`,
      boxShadow: `0 0 8px ${hexToRgba(accent1, 0.8)}`,
    },
  };
}
