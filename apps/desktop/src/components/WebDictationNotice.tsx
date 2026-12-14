// Web demo only (src/webDictation.ts): one discreet line under the quick dictation box. Before the
// first recording it says where the audio goes; afterwards it says what went wrong, if anything,
// and marks the demo sentence as such. Nothing is rendered in the desktop app.
import React, { useEffect, useState } from "react";
import { webDictation } from "../api";
import { useI18n, type TranslationKey } from "../i18n/I18nContext";
import type { WebDictationNotice as NoticeKind } from "../webDictation";

const SEEN_KEY = "kaona:flow:web-speech-notice-seen";

const NOTICE_KEYS: Record<NoticeKind, TranslationKey> = {
  unsupported: "webDictation.unsupported",
  denied: "webDictation.denied",
  "no-mic": "webDictation.noMic",
  network: "webDictation.network",
  language: "webDictation.language",
  "no-speech": "webDictation.noSpeech",
};

function readSeen(): boolean {
  try {
    return localStorage.getItem(SEEN_KEY) === "1";
  } catch {
    return false;
  }
}

export const WebDictationNotice: React.FC<{ className?: string }> = ({ className = "" }) => {
  const { t } = useI18n();
  const dictation = webDictation();
  const [seen, setSeen] = useState(readSeen);
  const [notice, setNotice] = useState<NoticeKind | null>(null);
  const [demo, setDemo] = useState(false);

  useEffect(() => {
    if (!dictation) return;
    return dictation.subscribe((evt) => {
      if (evt.type === "web_dictation_notice") {
        setNotice((evt.notice as NoticeKind | null) ?? null);
      } else if (evt.type === "state_changed" && evt.state === "listening") {
        setDemo(false);
        setSeen(true);
        try {
          localStorage.setItem(SEEN_KEY, "1");
        } catch {
          /* private mode: the line simply comes back next visit */
        }
      } else if (evt.type === "history_updated") {
        setDemo(Boolean((evt.entry as { demo?: boolean } | undefined)?.demo));
      }
    });
  }, [dictation]);

  if (!dictation) return null;

  const lines: string[] = [];
  if (!seen) lines.push(t("webDictation.privacy"));
  if (notice) lines.push(t(NOTICE_KEYS[notice]));
  if (demo) lines.push(t("webDictation.demoLabel"));
  if (!lines.length) return null;

  return (
    <div className={`text-[11px] leading-snug opacity-70 space-y-0.5 ${className}`} role="status" aria-live="polite">
      {lines.map((line) => (
        <p key={line}>{line}</p>
      ))}
    </div>
  );
};
