import React, { useState } from "react";
import { Send, X } from "lucide-react";
import { useI18n } from "../i18n/I18nContext";
import { playKaonaSound } from "../kaonaKit";
import { KaonaCheck } from "./KaonaCheck";
import { RELAY_BASE } from "../services";

interface BugReportModalProps {
  open: boolean;
  onClose: () => void;
  version: string;
  isDark: boolean;
  diagnostics?: Record<string, any>;
}

type BugCategory = "bug" | "crash" | "ui" | "performance" | "other";

// "" when this build has no relay address: the report is not sent and the error message shows.
const BUG_REPORT_ENDPOINT = RELAY_BASE ? `${RELAY_BASE}/api/kaona-os/bug-report` : "";

export const BugReportModal: React.FC<BugReportModalProps> = ({
  open,
  onClose,
  version,
  isDark,
  diagnostics,
}) => {
  const { t, lang } = useI18n();
  const [category, setCategory] = useState<BugCategory>("bug");
  const [message, setMessage] = useState("");
  const [contact, setContact] = useState("");
  const [sending, setSending] = useState(false);
  const [sent, setSent] = useState(false);
  const [error, setError] = useState<string | null>(null);

  if (!open) return null;

  const trimmed = message.trim();
  const isValid = trimmed.length >= 8 && trimmed.length <= 2000;

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!isValid || sending) return;
    setSending(true);
    setError(null);
    try {
      if (!BUG_REPORT_ENDPOINT) throw new Error("relay not configured");
      const res = await fetch(BUG_REPORT_ENDPOINT, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          app: "kaona-flow",
          version: version || "unknown",
          platform: navigator.platform || "win32",
          locale: lang,
          category,
          message: trimmed,
          contact: contact.trim() || undefined,
          diagnostics: {
            userAgent: navigator.userAgent,
            ...(diagnostics || {}),
          },
        }),
      });
      if (!res.ok) {
        throw new Error(`HTTP ${res.status}`);
      }
      playKaonaSound("done");
      setSent(true);
      setMessage("");
      window.setTimeout(() => {
        setSent(false);
        onClose();
      }, 1400);
    } catch {
      playKaonaSound("error");
      setError(t("bug.error"));
    } finally {
      setSending(false);
    }
  };

  const categories: Array<{ id: BugCategory; label: string }> = [
    { id: "bug", label: t("bug.cat.bug") },
    { id: "crash", label: t("bug.cat.crash") },
    { id: "ui", label: t("bug.cat.ui") },
    { id: "performance", label: t("bug.cat.performance") },
    { id: "other", label: t("bug.cat.other") },
  ];

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/65 app-no-drag"
      onClick={onClose}
    >
      <div
        onClick={(e) => e.stopPropagation()}
        style={{ backdropFilter: "blur(28px) saturate(1.4)", WebkitBackdropFilter: "blur(28px) saturate(1.4)" }}
        data-glass-pane=""
        className={`w-full max-w-md rounded-2xl border p-5 shadow-2xl space-y-4 ${
          isDark
            ? "bg-[#12131a]/80 border-white/12 text-[#f4f3f8]"
            : "bg-[#fcfbf9]/85 border-white/12 text-zinc-900"
        }`}
      >
        <div className="flex items-start justify-between gap-3">
          <div>
            <h3 className="text-base font-semibold">{t("bug.title")}</h3>
            <p className={`text-xs mt-0.5 ${isDark ? "text-zinc-400" : "text-zinc-600"}`}>
              {t("bug.subtitle")}
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            className={`k-aura k-aura--sm k-aura--icon k-aura--ghost cursor-pointer transition `}
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <form onSubmit={handleSubmit} className="space-y-3.5">
          <div>
            <label
              className={`block text-[11px] font-medium mb-1.5 ${
                isDark ? "text-zinc-400" : "text-zinc-600"
              }`}
            >
              {t("bug.catLabel")}
            </label>
            <div className="flex flex-wrap gap-1.5">
              {categories.map((cat) => {
                const active = category === cat.id;
                return (
                  <button
                    key={cat.id}
                    type="button"
                    onClick={() => setCategory(cat.id)}
                    aria-pressed={active}
                    className="k-liquid k-liquid--sm cursor-pointer transition"
                  >
                    <span className="k-lab">{cat.label}</span>
                  </button>
                );
              })}
            </div>
          </div>

          <div>
            <div className="flex items-center justify-between mb-1">
              <label
                className={`text-[11px] font-medium ${isDark ? "text-zinc-400" : "text-zinc-600"}`}
              >
                {t("bug.messageLabel")}
              </label>
              <span
                className={`text-[10px] font-mono ${
                  trimmed.length > 0 && trimmed.length < 8
                    ? isDark
                      ? "text-amber-400"
                      : "text-[#92400e]"
                    : isDark
                    ? "text-zinc-500"
                    : "text-zinc-600"
                }`}
              >
                {trimmed.length} / 2000
              </span>
            </div>
            <textarea
              value={message}
              onChange={(e) => setMessage(e.target.value.slice(0, 2000))}
              rows={4}
              placeholder={t("bug.messagePlaceholder")}
              className={`w-full rounded-xl border px-3 py-2.5 text-xs resize-none focus:outline-none select-text ${
                isDark
                  ? "bg-white/[0.04] border-white/10 text-zinc-100 placeholder:text-zinc-500 focus:border-(--kg-tint)/50"
                  : "bg-white border-white/12 text-zinc-900 placeholder:text-zinc-400 focus:border-violet-500"
              }`}
            />
          </div>

          <div>
            <label
              className={`block text-[11px] font-medium mb-1 ${
                isDark ? "text-zinc-400" : "text-zinc-600"
              }`}
            >
              {t("bug.contactLabel")}
            </label>
            <input
              type="text"
              value={contact}
              onChange={(e) => setContact(e.target.value.slice(0, 120))}
              placeholder={t("bug.contactPlaceholder")}
              className={`w-full rounded-xl border px-3 py-2 text-xs focus:outline-none select-text ${
                isDark
                  ? "bg-white/[0.04] border-white/10 text-zinc-100 placeholder:text-zinc-500 focus:border-(--kg-tint)/50"
                  : "bg-white border-white/12 text-zinc-900 placeholder:text-zinc-400 focus:border-violet-500"
              }`}
            />
          </div>

          {error && (
            <div
              className={`p-2.5 rounded-xl bg-red-500/15 border border-red-400/35 text-xs ${
                isDark ? "text-red-200" : "text-[#991b1b]"
              }`}
            >
              {error}
            </div>
          )}

          {sent && (
            <div
              className={`p-2.5 rounded-xl bg-emerald-500/15 border border-emerald-400/35 text-xs flex items-center gap-2 ${
                isDark ? "text-emerald-200" : "text-[#065f46]"
              }`}
            >
              <KaonaCheck className="w-3.5 h-3.5 shrink-0" />
              <span>{t("bug.sent")}</span>
            </div>
          )}

          <div className="flex items-center justify-end gap-2 pt-1">
            <button
              type="button"
              onClick={onClose}
              className={`k-liquid k-liquid--sm cursor-pointer `}
            >
              <span className="k-lab">{t("bug.cancel")}</span>
            </button>
            <button
              type="submit"
              disabled={!isValid || sending || sent}
              className={`k-liquid k-liquid--sm flex items-center gap-1.5 cursor-pointer transition disabled:opacity-45 disabled:cursor-not-allowed k-liquid--accent`}
            >
              <Send className="w-3.5 h-3.5" />
              <span className="k-lab">{sending ? t("bug.sending") : t("bug.send")}</span>
            </button>
          </div>
        </form>
      </div>
    </div>
  );
};

export default BugReportModal;
