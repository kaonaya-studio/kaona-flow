import React, { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { ArrowDown, Check, Copy, TextSelect } from "lucide-react";
import type { ConferenceSegment } from "../api";
import { useI18n } from "../i18n/I18nContext";

/**
 * Live transcript of a conference being recorded (Mode Conférence).
 *
 * One selectable block: a passage can be selected freely, from one speaker to the next, and
 * copied (button or ⌘C / Ctrl+C) while the conference keeps recording. Speaker names are text,
 * not buttons, so a drag runs across turns; times are left out of the selection.
 *
 * New segments arrive every few seconds (conference_segment). The view follows them only while
 * it is scrolled to the bottom and nothing is selected in it, so a selection is never moved away.
 */
type Props = {
  segments: ConferenceSegment[];
  clockOf: (seg: ConferenceSegment) => string;
  textPrimary: string;
  textMuted: string;
  bgSubtle: string;
  btnSecondary: string;
};

const NEAR_BOTTOM_PX = 28;

export function liveTranscriptText(segments: ConferenceSegment[], clockOf: (s: ConferenceSegment) => string): string {
  return segments
    .filter((s) => (s.text || "").trim())
    .map((s) => {
      const clock = clockOf(s);
      return `${clock ? `[${clock}] ` : ""}${s.speaker} : ${s.text.trim()}`;
    })
    .join("\n\n");
}

export const LiveConferenceTranscript: React.FC<Props> = ({
  segments,
  clockOf,
  textPrimary,
  textMuted,
  bgSubtle,
  btnSecondary,
}) => {
  const { t } = useI18n();
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const stickRef = useRef(true);
  const [following, setFollowing] = useState(true);
  const [selectionText, setSelectionText] = useState("");
  const [copied, setCopied] = useState<"selection" | "all" | null>(null);

  const visible = segments.filter((s) => (s.text || "").trim());

  // The selection, if it lies inside this transcript.
  useEffect(() => {
    const onSelectionChange = () => {
      const root = scrollRef.current;
      const sel = window.getSelection();
      if (!root || !sel || sel.isCollapsed || sel.rangeCount === 0) {
        setSelectionText("");
        return;
      }
      const inside = root.contains(sel.anchorNode) && root.contains(sel.focusNode);
      setSelectionText(inside ? sel.toString().trim() : "");
    };
    document.addEventListener("selectionchange", onSelectionChange);
    return () => document.removeEventListener("selectionchange", onSelectionChange);
  }, []);

  useLayoutEffect(() => {
    const el = scrollRef.current;
    if (!el || !stickRef.current || selectionText) return;
    el.scrollTop = el.scrollHeight;
  }, [visible.length, selectionText]);

  const onScroll = () => {
    const el = scrollRef.current;
    if (!el) return;
    const atBottom = el.scrollHeight - el.scrollTop - el.clientHeight < NEAR_BOTTOM_PX;
    stickRef.current = atBottom;
    setFollowing(atBottom);
  };

  const jumpToLive = () => {
    const el = scrollRef.current;
    if (!el) return;
    stickRef.current = true;
    setFollowing(true);
    el.scrollTo({ top: el.scrollHeight, behavior: "smooth" });
  };

  const copy = useCallback(async (text: string, which: "selection" | "all") => {
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      setCopied(which);
      window.setTimeout(() => setCopied(null), 1600);
    } catch {}
  }, []);

  return (
    <div className={`rounded-2xl border ${bgSubtle}`}>
      <div className="flex items-center justify-between gap-3 flex-wrap px-4 pt-3.5 pb-2.5">
        <div className="min-w-0">
          <div className={`text-xs font-semibold flex items-center gap-2 ${textPrimary}`}>
            <span className="w-2 h-2 rounded-full bg-[#ef5350] animate-pulse shrink-0" />
            {t("conf.live.title")}
            <span className={`font-normal ${textMuted}`}>· {visible.length}</span>
          </div>
          <div className={`text-[11px] mt-0.5 ${textMuted}`}>{t("conf.live.hint")}</div>
        </div>
        <div className="flex items-center gap-1.5 shrink-0">
          <button
            type="button"
            // Keeps the selection: a mousedown on a button would otherwise clear it before the click.
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => copy(selectionText, "selection")}
            disabled={!selectionText}
            className={`px-3 py-1.5 text-[11px] font-medium flex items-center gap-1.5 cursor-pointer transition disabled:opacity-40 disabled:cursor-default ${btnSecondary}`}
          >
            {copied === "selection" ? <Check className="w-3.5 h-3.5" /> : <TextSelect className="w-3.5 h-3.5" />}
            <span className="k-lab">{copied === "selection" ? t("conf.live.copied") : t("conf.live.copySelection")}</span>
          </button>
          <button
            type="button"
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => copy(liveTranscriptText(visible, clockOf), "all")}
            disabled={visible.length === 0}
            className={`px-3 py-1.5 text-[11px] font-medium flex items-center gap-1.5 cursor-pointer transition disabled:opacity-40 disabled:cursor-default ${btnSecondary}`}
          >
            {copied === "all" ? <Check className="w-3.5 h-3.5" /> : <Copy className="w-3.5 h-3.5" />}
            <span className="k-lab">{copied === "all" ? t("conf.live.copied") : t("conf.live.copyAll")}</span>
          </button>
        </div>
      </div>

      <div className="relative">
        <div
          ref={scrollRef}
          onScroll={onScroll}
          className={`kf-live-transcript max-h-[46vh] min-h-[120px] overflow-y-auto px-4 pb-4 space-y-3 select-text cursor-text text-[13px] leading-relaxed ${textPrimary}`}
        >
          {visible.length === 0 ? (
            <p className={`select-none cursor-default text-xs py-6 text-center ${textMuted}`}>{t("conf.live.waiting")}</p>
          ) : (
            visible.map((seg) => {
              const clock = clockOf(seg);
              const translated =
                seg.translated_text && seg.translated_text.trim() && seg.translated_text !== seg.text
                  ? seg.translated_text.trim()
                  : "";
              return (
                <p key={seg.id} className="whitespace-pre-wrap break-words">
                  {clock && (
                    <span className={`select-none mr-2 text-[10.5px] font-mono tabular-nums ${textMuted}`}>{clock}</span>
                  )}
                  <span className="font-semibold text-[#9fd9cf]">{seg.speaker} :</span> {seg.text.trim()}
                  {translated && (
                    <>
                      {"\n"}
                      <span className={`text-[12px] italic ${textMuted}`}>{translated}</span>
                    </>
                  )}
                </p>
              );
            })
          )}
        </div>
        {!following && visible.length > 0 && (
          <button
            type="button"
            onMouseDown={(e) => e.preventDefault()}
            onClick={jumpToLive}
            className={`absolute bottom-3 right-5 px-3 py-1 text-[11px] font-medium flex items-center gap-1 shadow-lg cursor-pointer ${btnSecondary}`}
          >
            <ArrowDown className="w-3 h-3" />
            <span className="k-lab">{t("conf.live.follow")}</span>
          </button>
        )}
      </div>
    </div>
  );
};

export default LiveConferenceTranscript;
