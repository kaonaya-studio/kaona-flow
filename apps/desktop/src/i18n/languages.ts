export type SupportedLang =
  | "en"
  | "fr"
  | "es"
  | "de"
  | "it"
  | "pt"
  | "nl"
  | "pl"
  | "tr"
  | "ru"
  | "ar"
  | "sv"
  | "ja"
  | "ko"
  | "zh";

export type UiLanguageSetting = "auto" | SupportedLang;

export interface LanguageOption {
  code: SupportedLang;
  nativeName: string;
  englishName: string;
  flag: string;
  dir: "ltr" | "rtl";
}

export const UI_LANGUAGES: LanguageOption[] = [
  { code: "en", nativeName: "English", englishName: "English (Default)", flag: "EN", dir: "ltr" },
  { code: "fr", nativeName: "Français", englishName: "French", flag: "FR", dir: "ltr" },
  { code: "es", nativeName: "Español", englishName: "Spanish", flag: "ES", dir: "ltr" },
  { code: "de", nativeName: "Deutsch", englishName: "German", flag: "DE", dir: "ltr" },
  { code: "it", nativeName: "Italiano", englishName: "Italian", flag: "IT", dir: "ltr" },
  { code: "pt", nativeName: "Português", englishName: "Portuguese", flag: "PT", dir: "ltr" },
  { code: "nl", nativeName: "Nederlands", englishName: "Dutch", flag: "NL", dir: "ltr" },
  { code: "pl", nativeName: "Polski", englishName: "Polish", flag: "PL", dir: "ltr" },
  { code: "tr", nativeName: "Türkçe", englishName: "Turkish", flag: "TR", dir: "ltr" },
  { code: "ru", nativeName: "Русский", englishName: "Russian", flag: "RU", dir: "ltr" },
  { code: "ar", nativeName: "العربية", englishName: "Arabic", flag: "AR", dir: "rtl" },
  { code: "sv", nativeName: "Svenska", englishName: "Swedish", flag: "SV", dir: "ltr" },
  { code: "ja", nativeName: "日本語", englishName: "Japanese", flag: "JA", dir: "ltr" },
  { code: "ko", nativeName: "한국어", englishName: "Korean", flag: "KO", dir: "ltr" },
  { code: "zh", nativeName: "简体中文", englishName: "Chinese (Simplified)", flag: "ZH", dir: "ltr" },
];

const SUPPORTED_SET = new Set<string>(UI_LANGUAGES.map((l) => l.code));

export function normalizeLangCode(raw?: string | null): SupportedLang | null {
  if (!raw) return null;
  const clean = String(raw).trim().toLowerCase().replace(/_/g, "-");
  if (!clean) return null;
  const primary = clean.split("-")[0].split(".")[0];
  if (SUPPORTED_SET.has(primary)) {
    return primary as SupportedLang;
  }
  return null;
}

export function getLanguageOption(code: SupportedLang): LanguageOption {
  return UI_LANGUAGES.find((l) => l.code === code) || UI_LANGUAGES[0];
}

/**
 * Detects the installation / host OS language synchronously on startup,
 * defaulting strictly to English ("en") if unknown or unsupported.
 */
export function detectInitialSystemLanguage(): SupportedLang {
  // 1. Electron main process IPC (if preload exposes getSystemLocale)
  try {
    const ipcLoc = window.kaonaElectron?.getSystemLocale?.();
    const norm = normalizeLangCode(ipcLoc);
    if (norm) return norm;
  } catch {}

  // 2. Previously cached native OS / installer language reported by the Python engine
  try {
    const cached = localStorage.getItem("kaona_detected_system_lang");
    const norm = normalizeLangCode(cached);
    if (norm) return norm;
  } catch {}

  // 3. Intl regional format locale (reflects OS Regional Format on Windows/macOS even when Chromium runs --lang=en-US)
  try {
    const intlLoc = Intl.DateTimeFormat().resolvedOptions().locale;
    const norm = normalizeLangCode(intlLoc);
    if (norm) return norm;
  } catch {}

  // 4. Browser navigator languages
  try {
    const navLangs = navigator.languages || [navigator.language];
    for (const loc of navLangs) {
      const norm = normalizeLangCode(loc);
      if (norm) return norm;
    }
  } catch {}

  // Default fallback is always English ("en")
  return "en";
}

export function resolveUiLanguage(
  settingValue?: string | null,
  detectedSystemLang?: string | null
): SupportedLang {
  if (settingValue && settingValue !== "auto") {
    const explicit = normalizeLangCode(settingValue);
    if (explicit) return explicit;
  }
  const sys = normalizeLangCode(detectedSystemLang);
  if (sys) return sys;
  return detectInitialSystemLanguage();
}
