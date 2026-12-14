import React, { useCallback, useEffect, useState } from "react";
import { Download, Loader2, RotateCcw, Cpu } from "lucide-react";
import type { EngineSetupState } from "../api";
import { useI18n } from "../i18n/I18nContext";

/**
 * The packaged app no longer installs its local speech engine
 * (uv, Python 3.12 and its packages) by itself on the very first start. This card asks first,
 * and shows the install while it runs. Hidden in development and once the engine is installed.
 */
export const EngineSetupCard: React.FC = () => {
  const { t } = useI18n();
  const bridge = typeof window !== "undefined" ? window.kaonaElectron?.engineSetup : undefined;
  const [state, setState] = useState<EngineSetupState>("ready");

  const refresh = useCallback(async () => {
    if (!bridge) return;
    try {
      setState(await bridge.getState());
    } catch {
      /* main process busy: next poll */
    }
  }, [bridge]);

  useEffect(() => {
    if (!bridge) return;
    void refresh();
    // Only polls while something is pending; stops once the engine is ready.
    if (state === "ready") return;
    const id = window.setInterval(refresh, state === "installing" ? 2000 : 5000);
    return () => window.clearInterval(id);
  }, [bridge, refresh, state]);

  if (!bridge || state === "ready") return null;

  const start = async () => {
    setState("installing");
    try {
      setState(await bridge.start());
    } catch {
      setState("failed");
    }
  };

  return (
    <div
      role="status"
      className="max-w-4xl mx-auto p-4 rounded-2xl border bg-[#c4a8ff]/[0.08] border-[#c4a8ff]/35 text-sm flex items-start gap-3"
    >
      <Cpu className="w-5 h-5 shrink-0 mt-0.5 text-[#c4a8ff]" />
      <div className="flex-1 min-w-0 space-y-1">
        <div className="font-semibold">{t("engineSetup.title")}</div>
        <p className="text-xs opacity-80">
          {state === "installing"
            ? t("engineSetup.installing")
            : state === "failed"
            ? t("engineSetup.failed")
            : t("engineSetup.desc")}
        </p>
      </div>
      {state === "installing" ? (
        <Loader2 className="w-5 h-5 shrink-0 animate-spin text-[#c4a8ff]" aria-hidden="true" />
      ) : (
        <button
          type="button"
          onClick={start}
          className="shrink-0 px-3.5 py-2 rounded-xl text-xs font-semibold bg-[#c4a8ff] text-[#1a1325] hover:brightness-110 flex items-center gap-1.5"
        >
          {state === "failed" ? <RotateCcw className="w-3.5 h-3.5" /> : <Download className="w-3.5 h-3.5" />}
          {state === "failed" ? t("engineSetup.retry") : t("engineSetup.install")}
        </button>
      )}
    </div>
  );
};
