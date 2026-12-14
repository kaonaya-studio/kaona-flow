import React, { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from "react";
import { apiFetch, webDictation } from "../api";
import {
  detectInitialSystemLanguage,
  getLanguageOption,
  normalizeLangCode,
  resolveUiLanguage,
  SupportedLang,
  UI_LANGUAGES,
  UiLanguageSetting,
} from "./languages";
import { translateKey, TranslationKey } from "./translations";
import { translateStudioPhrase } from "./domPhrases";
import { configureKaonaToasts } from "../kaonaKit";

interface I18nContextValue {
  lang: SupportedLang;
  uiLanguageSetting: UiLanguageSetting;
  detectedSystemLang: SupportedLang;
  dir: "ltr" | "rtl";
  setUiLanguage: (next: UiLanguageSetting) => Promise<void>;
  syncFromSettingsPayload: (settingsObj: Record<string, any> | null | undefined, sysInfo?: any) => void;
  t: (key: TranslationKey, vars?: Record<string, string | number>) => string;
}

const I18nContext = createContext<I18nContextValue>({
  lang: "en",
  uiLanguageSetting: "auto",
  detectedSystemLang: "en",
  dir: "ltr",
  setUiLanguage: async () => {},
  syncFromSettingsPayload: () => {},
  t: (key, vars) => translateKey("en", key, vars),
});

const origTextMap = new WeakMap<CharacterData, string>();
const lastOutMap = new WeakMap<CharacterData, string>();
const origPlaceholderMap = new WeakMap<Element, string>();
const lastPlaceholderMap = new WeakMap<Element, string>();

function applyDomLocalization(root: HTMLElement, lang: SupportedLang) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node = walker.nextNode() as CharacterData | null;
  while (node) {
    const parent = node.parentElement;
    if (
      parent &&
      !parent.closest(".select-text, pre, code, textarea, script, style, [data-no-i18n]")
    ) {
      const cur = node.data;
      if (lastOutMap.get(node) !== cur) {
        origTextMap.set(node, cur);
      }
      const orig = origTextMap.get(node) ?? cur;
      if (lang === "fr") {
        if (cur !== orig) {
          node.data = orig;
        }
        lastOutMap.set(node, orig);
      } else {
        const tr = translateStudioPhrase(orig, lang);
        if (tr !== null && tr !== cur) {
          node.data = tr;
          lastOutMap.set(node, tr);
        }
      }
    }
    node = walker.nextNode() as CharacterData | null;
  }

  const inputs = root.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>("input[placeholder], textarea[placeholder]");
  inputs.forEach((el) => {
    const cur = el.getAttribute("placeholder") || "";
    if (lastPlaceholderMap.get(el) !== cur) {
      origPlaceholderMap.set(el, cur);
    }
    const orig = origPlaceholderMap.get(el) ?? cur;
    if (lang === "fr") {
      if (cur !== orig) el.setAttribute("placeholder", orig);
      lastPlaceholderMap.set(el, orig);
    } else {
      const tr = translateStudioPhrase(orig, lang);
      if (tr !== null && tr !== cur) {
        el.setAttribute("placeholder", tr);
        lastPlaceholderMap.set(el, tr);
      }
    }
  });
}

export const I18nProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const [detectedSystemLang, setDetectedSystemLang] = useState<SupportedLang>(() => detectInitialSystemLanguage());
  const [uiLanguageSetting, setUiLanguageSetting] = useState<UiLanguageSetting>(() => {
    try {
      const saved = localStorage.getItem("kaona:locale") || localStorage.getItem("kaona_ui_language");
      if (saved === "auto") return "auto";
      const norm = normalizeLangCode(saved);
      if (norm) return norm;
    } catch {}
    return "auto";
  });

  const lang = useMemo(
    () => resolveUiLanguage(uiLanguageSetting, detectedSystemLang),
    [uiLanguageSetting, detectedSystemLang]
  );

  const opt = useMemo(() => getLanguageOption(lang), [lang]);
  const bcRef = useRef<BroadcastChannel | null>(null);

  const syncFromSettingsPayload = useCallback(
    (settingsObj: Record<string, any> | null | undefined, sysInfo?: any) => {
      const rawSys =
        sysInfo?.language ||
        settingsObj?.__detected_system_language__?.language;
      const normSys = normalizeLangCode(rawSys);
      if (normSys) {
        setDetectedSystemLang(normSys);
        try {
          localStorage.setItem("kaona_detected_system_lang", normSys);
        } catch {}
      }
      const rawUi = settingsObj?.ui_language;
      if (typeof rawUi === "string" && rawUi.trim()) {
        const nextSetting: UiLanguageSetting =
          rawUi === "auto" ? "auto" : normalizeLangCode(rawUi) || "auto";
        setUiLanguageSetting(nextSetting);
        try {
          localStorage.setItem("kaona:locale", nextSetting);
          localStorage.setItem("kaona_ui_language", nextSetting);
        } catch {}
      }
    },
    []
  );

  useEffect(() => {
    // Query native OS / installer locale & saved ui_language from Python engine on mount
    apiFetch<any>("/api/settings")
      .then((s) => {
        if (s) syncFromSettingsPayload(s);
      })
      .catch(() => {});

    try {
      const bc = new BroadcastChannel("kaona_i18n_sync");
      bcRef.current = bc;
      bc.onmessage = (ev) => {
        const next = ev.data?.uiLanguageSetting as UiLanguageSetting | undefined;
        if (next) {
          setUiLanguageSetting(next);
        }
      };
      return () => {
        bc.close();
        bcRef.current = null;
      };
    } catch {
      return;
    }
  }, [syncFromSettingsPayload]);

  useEffect(() => {
    document.documentElement.lang = lang;
    document.documentElement.dir = opt.dir;
    configureKaonaToasts(
      translateKey(lang, "notifications.label"),
      translateKey(lang, "notifications.close")
    );
    try {
      window.kaonaElectron?.setUiLanguage?.(lang);
    } catch {}

    // Apply lossless phrase localization on secondary studio panels. One pass per burst of DOM
    // changes, in a task (no requestAnimationFrame: Kaona Kit rule, 0 rAF after a gesture).
    let timer = window.setTimeout(() => {
      applyDomLocalization(document.body, lang);
    }, 0);
    const obs = new MutationObserver(() => {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        applyDomLocalization(document.body, lang);
      }, 0);
    });
    obs.observe(document.body, { childList: true, subtree: true });
    return () => {
      window.clearTimeout(timer);
      obs.disconnect();
    };
  }, [lang, opt.dir]);

  const setUiLanguage = useCallback(async (next: UiLanguageSetting) => {
    setUiLanguageSetting(next);
    try {
      localStorage.setItem("kaona:locale", next);
      localStorage.setItem("kaona_ui_language", next);
    } catch {}
    try {
      bcRef.current?.postMessage({ uiLanguageSetting: next });
    } catch {}
    await apiFetch("/api/settings", {
      method: "PUT",
      body: JSON.stringify({ ui_language: next }),
    }).catch(() => {});
  }, []);

  const t = useCallback(
    (key: TranslationKey, vars?: Record<string, string | number>) => translateKey(lang, key, vars),
    [lang]
  );

  // Web demo: the browser's dictation listens in the interface language (src/webDictation.ts).
  useEffect(() => {
    const dictation = webDictation();
    if (!dictation) return;
    dictation.lang = lang;
    dictation.demoSentence = translateKey(lang, "webDictation.demoSentence");
  }, [lang]);

  const value = useMemo<I18nContextValue>(
    () => ({
      lang,
      uiLanguageSetting,
      detectedSystemLang,
      dir: opt.dir,
      setUiLanguage,
      syncFromSettingsPayload,
      t,
    }),
    [lang, uiLanguageSetting, detectedSystemLang, opt.dir, setUiLanguage, syncFromSettingsPayload, t]
  );

  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
};

export function useI18n() {
  return useContext(I18nContext);
}

export { UI_LANGUAGES, getLanguageOption };
export type { SupportedLang, UiLanguageSetting, TranslationKey };
