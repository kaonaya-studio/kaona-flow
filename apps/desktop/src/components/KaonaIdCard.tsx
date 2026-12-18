import React, { useEffect, useRef, useState } from "react";
import {
  AlertTriangle,
  Cloud,
  ExternalLink,
  Globe,
  Loader2,
  LogOut,
  PauseCircle,
  RefreshCw,
  Shield,
  UserCircle2,
  X,
} from "lucide-react";
import { ENGINE_HTTP, apiFetch, engineHeaders } from "../api";
import { reportKaonaIdStatus, useAdminMode } from "../adminMode";
import { useI18n } from "../i18n/I18nContext";
import type { TranslationKey } from "../i18n/translations";

// Kaona ID: sign in with the Kaona account so the dictionary, snippets, styles, and notes follow
// across your computers. Sensitive data (keys, history, conferences, voiceprints) are strictly
// opt-in.
// Two ways in: the browser (the engine asks kaona-api for a device
// code for kaona-flow, this card opens Kaona ID's approval page and shows the code, the engine
// polls; the poll token never reaches this window) or a code by e-mail.
// The engine does the work (engine/sync/kaona_id.py, routes /api/kaona-id/*).

type BrowserSignIn = { code: string; page: string; url: string; expires_in: number };
type BrowserError = "unavailable" | "rate_limited" | "expired" | "failed" | "strict_local";

type Status = {
  connected: boolean;
  browser_sign_in?: BrowserSignIn | null;
  browser_sign_in_pending?: boolean;
  browser_sign_in_error?: BrowserError | null;
  session_persisted?: boolean;
  is_admin?: boolean;
  session_app?: string | null;
  api?: string;
  server_signed_out?: boolean;
  paused_strict_local?: boolean;
  email?: string | null;
  name?: string | null;
  device?: string;
  last_sync_at?: number | null;
  last_error?: string | null;
  // kaona-api's message when the account is full (413). Not an error: the sync goes on.
  account_full?: string | null;
  counts?: { pulled?: number; pushed?: number; keys?: number };
  sync_keys?: boolean;
  sync_history?: boolean;
  sync_conferences?: boolean;
  sync_voiceprints?: boolean;
};

type Props = {
  bgCard: string;
  textPrimary: string;
  textSecondary: string;
  textMuted: string;
  btnPrimary: string;
  btnSecondary: string;
};

async function call(path: string, body?: unknown): Promise<Status> {
  const res = await fetch(`${ENGINE_HTTP}${path}`, {
    method: body === undefined ? "GET" : "POST",
    headers: engineHeaders(body === undefined ? {} : { "Content-Type": "application/json" }),
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data?.detail || `Erreur ${res.status}`);
  return data as Status;
}

export default function KaonaIdCard(p: Props) {
  const { t, lang } = useI18n();
  const [status, setStatus] = useState<Status | null>(null);
  const [email, setEmail] = useState("");
  const [code, setCode] = useState("");
  const [step, setStep] = useState<"email" | "code">("email");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // Signed out here, but kaona-api could not be told (the session stays open there until it expires).
  const [logoutNotice, setLogoutNotice] = useState(false);
  // Seconds left on the code, counted down here between two status reads.
  const [secondsLeft, setSecondsLeft] = useState<number | null>(null);
  const deadlineRef = useRef<number | null>(null);
  const { showAdminOptions } = useAdminMode();

  const fmtAgo = (ts?: number | null): string => {
    if (!ts) return t("kaonaId.never");
    const s = Math.max(0, Math.round(Date.now() / 1000 - ts));
    if (s < 60) return t("kaonaId.justNow");
    if (s < 3600) return t("kaonaId.minutesAgo", { n: Math.round(s / 60) });
    return t("kaonaId.hoursAgo", { n: Math.round(s / 3600) });
  };

  const applyStatus = (st: Status) => {
    setStatus(st);
    reportKaonaIdStatus(st);
    const left = st.browser_sign_in?.expires_in;
    deadlineRef.current = typeof left === "number" ? Date.now() + left * 1000 : null;
    setSecondsLeft(typeof left === "number" ? left : null);
  };

  const refresh = () => call("/api/kaona-id").then(applyStatus).catch(() => {});
  const waiting = Boolean(status?.browser_sign_in_pending);
  useEffect(() => {
    refresh();
    // Every 2 s while a browser sign-in waits (the engine polls kaona-api), 15 s otherwise.
    const timer = window.setInterval(refresh, waiting ? 2000 : 15000);
    return () => window.clearInterval(timer);
  }, [waiting]);
  useEffect(() => {
    if (!waiting) return;
    const tick = window.setInterval(() => {
      if (deadlineRef.current) setSecondsLeft(Math.max(0, Math.round((deadlineRef.current - Date.now()) / 1000)));
    }, 1000);
    return () => window.clearInterval(tick);
  }, [waiting]);

  const openPage = (url?: string) => {
    if (!url || !url.startsWith("https://")) return;
    if (window.kaonaElectron?.openExternal) window.kaonaElectron.openExternal(url);
    else window.open(url, "_blank", "noopener,noreferrer");
  };

  const startBrowser = () =>
    run(async () => {
      setLogoutNotice(false);
      const st = await call("/api/kaona-id/browser/start", { locale: lang });
      applyStatus(st);
      openPage(st.browser_sign_in?.url);
    });
  const cancelBrowser = () => run(() => call("/api/kaona-id/browser/cancel", {}).then(applyStatus));

  const run = async (fn: () => Promise<unknown>) => {
    setBusy(true);
    setError(null);
    try {
      await fn();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
      refresh();
    }
  };

  const sendCode = () =>
    run(async () => {
      await call("/api/kaona-id/send-code", { email });
      setStep("code");
    });
  const verify = () =>
    run(async () => {
      await call("/api/kaona-id/verify", { email, code });
      setCode("");
      setStep("email");
    });
  const syncNow = () => run(() => call("/api/kaona-id/sync", {}));
  const logout = () =>
    run(async () => {
      const st = await call("/api/kaona-id/logout", {});
      setLogoutNotice(st.server_signed_out === false);
    });

  const fmtLeft = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
  const browserError = status?.browser_sign_in_error;
  const browser = status?.browser_sign_in;

  const toggleOptIn = async (key: string, currentVal?: boolean) => {
    try {
      await apiFetch("/api/settings", {
        method: "PUT",
        body: JSON.stringify({ [key]: !currentVal }),
      });
      refresh();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const input = `px-3 py-2 rounded-xl text-sm bg-black/20 border border-white/10 outline-none focus:border-[#68bdb0]/60 ${p.textPrimary}`;

  return (
    <div className={`p-5 rounded-2xl border space-y-4 ${p.bgCard}`}>
      <div className="flex items-center justify-between flex-wrap gap-3">
        <div className="flex items-center gap-2">
          <UserCircle2 className="w-5 h-5 text-[#68bdb0]" />
          <div>
            <h3 className={`text-sm font-semibold ${p.textPrimary}`}>Kaona ID</h3>
            <p className={`text-xs ${p.textSecondary}`}>
              {t("kaonaId.desc")}
            </p>
          </div>
        </div>
        {status?.paused_strict_local && (
          <span className="k-state k-state--warn">
            <PauseCircle className="w-3 h-3" />
            {t("kaonaId.pausedStrict")}
          </span>
        )}
      </div>

      {status?.connected ? (
        <div className="space-y-3">
          <div className="flex items-center justify-between flex-wrap gap-3">
            <div className={`text-sm ${p.textPrimary}`}>
              {t("kaonaId.connected")} <strong>{status.name || status.email}</strong>
              {status.email && status.name ? <span className={p.textMuted}> ({status.email})</span> : null}
            </div>
            <div className="flex items-center gap-2">
              <button
                onClick={syncNow}
                disabled={busy}
                className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${p.btnSecondary}`}
              >
                <RefreshCw className={`w-3.5 h-3.5 ${busy ? "animate-spin" : ""}`} /> <span className="k-lab">{t("kaonaId.sync")}</span>
              </button>
              <button
                onClick={logout}
                disabled={busy}
                className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${p.btnSecondary}`}
              >
                <LogOut className="w-3.5 h-3.5" /> <span className="k-lab">{t("kaonaId.logout")}</span>
              </button>
            </div>
          </div>
          <div className={`text-xs flex items-center gap-1.5 ${p.textMuted}`}>
            <Cloud className="w-3.5 h-3.5" />
            {t("kaonaId.lastSync")} {fmtAgo(status.last_sync_at)}
            {status.device ? ` · ${status.device}` : ""}
          </div>
          {status.session_persisted === false ? (
            <div className="text-[11px] text-amber-200">{t("kaonaId.sessionMemoryOnly")}</div>
          ) : null}
          {/* Data Sovereignty & Privacy Opt-Ins */}
          <div className="pt-2 border-t border-white/5 space-y-2">
            <div className="flex items-center gap-1.5 text-xs font-medium text-emerald-400">
              <Shield className="w-3.5 h-3.5" />
              <span>{t("kaonaId.privacyTitle")}</span>
            </div>
            <p className={`text-[11px] leading-relaxed ${p.textMuted}`}>
              {t("kaonaId.privacyDesc")}
            </p>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-2 pt-1">
              {[
                { key: "kaona_id_sync_keys", label: t("kaonaId.optKeys"), active: !!status.sync_keys },
                { key: "kaona_id_sync_history", label: t("kaonaId.optHistory"), active: !!status.sync_history },
                { key: "kaona_id_sync_conferences", label: t("kaonaId.optConferences"), active: !!status.sync_conferences },
                { key: "kaona_id_sync_voiceprints", label: t("kaonaId.optVoiceprints"), active: !!status.sync_voiceprints },
              ].map((opt) => (
                <button
                  key={opt.key}
                  type="button"
                  onClick={() => toggleOptIn(opt.key, opt.active)}
                  className={`flex items-center justify-between p-2.5 rounded-xl border text-left text-xs transition cursor-pointer ${
                    opt.active
                      ? "bg-emerald-500/10 border-emerald-500/30 text-emerald-300"
                      : "bg-white/20 border-white/5 text-neutral-400 hover:border-white/10"
                  }`}
                >
                  <span className="truncate pr-2">{opt.label}</span>
                  <span
                    className={`w-7 h-4 rounded-full transition-colors relative flex items-center px-0.5 ${
                      opt.active ? "bg-emerald-500" : "bg-neutral-700"
                    }`}
                  >
                    <span
                      className={`w-3 h-3 rounded-full bg-white transition-transform ${
                        opt.active ? "translate-x-3" : "translate-x-0"
                      }`}
                    />
                  </span>
                </button>
              ))}
            </div>
          </div>
          {status.account_full ? (
            <div className="p-3 rounded-xl border border-amber-400/35 bg-amber-500/10 space-y-1">
              <div className="flex items-center gap-1.5 text-xs font-semibold text-amber-200">
                <AlertTriangle className="w-3.5 h-3.5" />
                {t("kaonaId.accountFullTitle")}
              </div>
              <p className="text-[11px] leading-relaxed text-amber-100/90">{status.account_full}</p>
              <p className={`text-[11px] leading-relaxed ${p.textMuted}`}>{t("kaonaId.accountFullHint")}</p>
            </div>
          ) : null}
          {status.last_error ? <div className="text-xs text-red-300">{status.last_error}</div> : null}
          {showAdminOptions ? (
            <div className={`pt-2 border-t border-white/5 text-[11px] space-y-0.5 ${p.textMuted}`}>
              <div className="font-medium">{t("kaonaId.adminDetails")}</div>
              <div>
                {t("kaonaId.adminServer")} : <code>{status.api}</code>
              </div>
              <div>
                {t("kaonaId.adminSessionApp")} : <code>{status.session_app || "-"}</code>
              </div>
            </div>
          ) : null}
        </div>
      ) : (
        <div className="space-y-4">
          {/* Sign in with the browser, first: no e-mail to type. */}
          {waiting ? (
            <div className="p-4 rounded-xl border border-white/10 bg-black/20 space-y-3" aria-live="polite">
              <div className={`flex items-center gap-2 text-xs ${p.textSecondary}`}>
                <Loader2 className="w-3.5 h-3.5 animate-spin" />
                <span>{t("kaonaId.browser.waiting")}</span>
                {secondsLeft !== null ? (
                  <span className={`ml-auto tabular-nums ${p.textMuted}`}>
                    {t("kaonaId.browser.expiresIn", { time: fmtLeft(secondsLeft) })}
                  </span>
                ) : null}
              </div>
              {browser ? (
                <>
                  <div>
                    <p className={`text-xs ${p.textSecondary}`}>{t("kaonaId.browser.codeLabel")}</p>
                    <div
                      className={`mt-1.5 font-mono text-2xl font-semibold tracking-[0.18em] select-all ${p.textPrimary}`}
                      data-no-i18n="true"
                    >
                      {browser.code}
                    </div>
                  </div>
                  <p className={`text-[11px] leading-relaxed ${p.textMuted}`}>
                    {t("kaonaId.browser.manual", { page: browser.page })}
                  </p>
                </>
              ) : null}
              <div className="flex items-center gap-2 flex-wrap">
                <button
                  type="button"
                  onClick={() => openPage(browser?.url)}
                  disabled={!browser}
                  className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${p.btnSecondary}`}
                >
                  <ExternalLink className="w-3.5 h-3.5" /> <span className="k-lab">{t("kaonaId.browser.reopen")}</span>
                </button>
                <button
                  type="button"
                  onClick={cancelBrowser}
                  className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${p.btnSecondary}`}
                >
                  <X className="w-3.5 h-3.5" /> <span className="k-lab">{t("kaonaId.browser.cancel")}</span>
                </button>
              </div>
            </div>
          ) : (
            <div className="space-y-2">
              <button
                type="button"
                onClick={startBrowser}
                disabled={busy}
                className={`px-4 py-2.5 rounded-xl text-xs font-semibold flex items-center gap-2 cursor-pointer ${p.btnPrimary}`}
              >
                {busy ? <Loader2 className="w-4 h-4 animate-spin" /> : <Globe className="w-4 h-4" />}
                <span className="k-lab">{t("kaonaId.browser.button")}</span>
              </button>
              <p className={`text-[11px] ${p.textMuted}`}>{t("kaonaId.browser.hint")}</p>
              {browserError ? (
                <div className="text-xs text-red-300">
                  {t(`kaonaId.browser.err.${browserError}` as TranslationKey)}
                </div>
              ) : null}
            </div>
          )}

          <div className={`pt-3 border-t border-white/5 space-y-2 ${waiting ? "opacity-60" : ""}`}>
            <p className={`text-[11px] font-medium ${p.textSecondary}`}>{t("kaonaId.orEmail")}</p>
      {step === "email" ? (
        <div className="flex items-center gap-2 flex-wrap">
          <input
            type="email"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && email && sendCode()}
            placeholder={t("kaonaId.emailPlaceholder")}
            className={`${input} flex-1 min-w-[220px]`}
          />
          <button
            onClick={sendCode}
            disabled={busy || !email}
            className={`px-3.5 py-2 rounded-xl text-xs font-medium cursor-pointer ${p.btnPrimary}`}
          >
            <span className="k-lab">{t("kaonaId.sendCode")}</span>
          </button>
        </div>
      ) : (
        <div className="space-y-2">
          <p className={`text-xs ${p.textSecondary}`}>
            {t("kaonaId.codeSent", { email })}
          </p>
          <div className="flex items-center gap-2 flex-wrap">
            <input
              inputMode="numeric"
              value={code}
              onChange={(e) => setCode(e.target.value.replace(/\D/g, "").slice(0, 6))}
              onKeyDown={(e) => e.key === "Enter" && code.length === 6 && verify()}
              placeholder="123456"
              className={`${input} w-32 tracking-widest`}
            />
            <button
              onClick={verify}
              disabled={busy || code.length !== 6}
              className={`px-3.5 py-2 rounded-xl text-xs font-medium cursor-pointer ${p.btnPrimary}`}
            >
              <span className="k-lab">{t("kaonaId.verify")}</span>
            </button>
            <button
              onClick={() => setStep("email")}
              className={`px-3 py-2 rounded-xl text-xs cursor-pointer ${p.btnSecondary}`}
            >
              <span className="k-lab">{t("kaonaId.changeEmail")}</span>
            </button>
          </div>
        </div>
      )}
          </div>
        </div>
      )}
      {/* A browser sign-in whose session could not be saved: the engine's reason (e.g. still open there). */}
      {!status?.connected && status?.browser_sign_in_error === "failed" && status.last_error && !error ? (
        <div className="text-xs text-red-300">{status.last_error}</div>
      ) : null}
      {logoutNotice && !status?.connected ? (
        <div className="text-xs text-amber-200">{t("kaonaId.logoutServerFailed")}</div>
      ) : null}
      {/* The same message already shows above while signed in; after a 401 (signed out) only here. */}
      {error && !(status?.connected && error === status.last_error) ? <div className="text-xs text-red-300">{error}</div> : null}
    </div>
  );
}
