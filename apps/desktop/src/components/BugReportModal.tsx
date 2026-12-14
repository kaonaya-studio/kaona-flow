import React, { useState } from "react";
import { Send, X } from "lucide-react";
import { useI18n } from "../i18n/I18nContext";
import { playKaonaSound } from "../kaonaKit";
import { KaonaCheck } from "./KaonaCheck";

interface BugReportModalProps {
  open: boolean;
  onClose: () => void;
  version: string;
  isDark: boolean;
  diagnostics?: Record<string, any>;
}

type BugCategory = "bug" | "crash" | "ui" | "performance" | "other";

const BUG_REPORT_ENDPOINT = "https://os.lucasmoreau.fr/api/kaona-os/bug-report";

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
      className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/65 backdrop-blur-sm app-no-drag"
      onClick={onClose}
    >
      <div
        onClick={(e) => e.stopPropagation()}
        className={`w-full max-w-md rounded-2xl border p-5 shadow-2xl space-y-4 ${
          isDark
            ? "bg-[#12131a] border-white/12 text-[#f4f3f8]"
            : "bg-[#fcfbf9] border-black/12 text-zinc-900"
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
            className={`p-1.5 rounded-xl cursor-pointer transition ${
              isDark ? "hover:bg-white/10 text-zinc-400" : "hover:bg-black/5 text-zinc-500"
            }`}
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
                    className={`px-2.5 py-1.5 rounded-xl text-xs font-medium border cursor-pointer transition ${
                      active
                        ? "bg-[#c4a8ff]/20 border-[#c4a8ff]/60 text-[#d8c4ff]"
                        : isDark
                        ? "bg-white/[0.04] border-white/10 text-zinc-300 hover:bg-white/[0.08]"
                        : "bg-black/[0.03] border-black/10 text-zinc-700 hover:bg-black/[0.06]"
                    }`}
                  >
                    {cat.label}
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
                    ? "text-amber-400"
                    : isDark
                    ? "text-zinc-500"
                    : "text-zinc-400"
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
                  ? "bg-white/[0.04] border-white/10 text-zinc-100 placeholder:text-zinc-500 focus:border-[#c4a8ff]/50"
                  : "bg-white border-black/12 text-zinc-900 placeholder:text-zinc-400 focus:border-violet-500"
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
                  ? "bg-white/[0.04] border-white/10 text-zinc-100 placeholder:text-zinc-500 focus:border-[#c4a8ff]/50"
                  : "bg-white border-black/12 text-zinc-900 placeholder:text-zinc-400 focus:border-violet-500"
              }`}
            />
          </div>

          {error && (
            <div className="p-2.5 rounded-xl bg-red-500/15 border border-red-400/35 text-red-200 text-xs">
              {error}
            </div>
          )}

          {sent && (
            <div className="p-2.5 rounded-xl bg-emerald-500/15 border border-emerald-400/35 text-emerald-200 text-xs flex items-center gap-2">
              <KaonaCheck className="w-3.5 h-3.5 shrink-0" />
              <span>{t("bug.sent")}</span>
            </div>
          )}

          <div className="flex items-center justify-end gap-2 pt-1">
            <button
              type="button"
              onClick={onClose}
              className={`px-3.5 py-2 rounded-xl text-xs font-medium border cursor-pointer ${
                isDark
                  ? "bg-white/[0.04] border-white/10 text-zinc-300 hover:bg-white/[0.08]"
                  : "bg-black/[0.04] border-black/10 text-zinc-700 hover:bg-black/[0.08]"
              }`}
            >
              {t("bug.cancel")}
            </button>
            <button
              type="submit"
              disabled={!isValid || sending || sent}
              className={`px-4 py-2 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition disabled:opacity-45 disabled:cursor-not-allowed ${
                isDark
                  ? "bg-[#c4a8ff] text-[#111218] hover:bg-[#d3bcff]"
                  : "bg-zinc-900 text-white hover:bg-zinc-800"
              }`}
            >
              <Send className="w-3.5 h-3.5" />
              <span>{sending ? t("bug.sending") : t("bug.send")}</span>
            </button>
          </div>
        </form>
      </div>
    </div>
  );
};

export default BugReportModal;
