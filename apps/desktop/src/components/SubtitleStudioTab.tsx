import React, { useEffect, useRef, useState } from "react";
import { Copy, Download, FileAudio, Film, Languages, Mic2, RefreshCw, Sparkles, Upload, Volume2 } from "lucide-react";
import { apiFetch, ENGINE_HTTP, engineHeaders } from "../api";
import { UI_LANGUAGES, useI18n } from "../i18n/I18nContext";
import { KaonaSelect } from "./KaonaSelect";
import { KaonaCheck } from "./KaonaCheck";
import { KaonaSwapText, KaonaToggleCheckbox, useKaonaPill } from "./KaonaMotionKit";
import { flyToClipboardChip, playKaonaSound } from "../kaonaKit";

export interface SubtitleCue {
  id: string;
  index: number;
  start_sec: number;
  end_sec: number;
  text: string;
  translated_text?: string | null;
  translated_lang?: string | null;
}

interface SubtitleJobResult {
  job_id: string;
  filename: string;
  stem: string;
  file_size_mb?: number;
  duration_sec: number;
  detected_language: string;
  latency_ms: number;
  speedup_x?: number;
  cues: SubtitleCue[];
  cue_count: number;
  word_count: number;
  full_text: string;
  formats: Record<"srt" | "vtt" | "ass" | "txt", string>;
}

interface SubtitleStudioTabProps {
  isDark: boolean;
  bgCard: string;
  bgSubtle: string;
  textPrimary: string;
  textSecondary: string;
  btnPrimary: string;
  btnSecondary: string;
}

type ExportFormat = "srt" | "vtt" | "ass" | "txt";

function formatClock(sec: number): string {
  const total = Math.max(0, Math.floor(sec));
  const mm = Math.floor(total / 60);
  const ss = total % 60;
  const ms = Math.round((sec - Math.floor(sec)) * 10);
  return `${String(mm).padStart(2, "0")}:${String(ss).padStart(2, "0")}.${ms}`;
}

export const SubtitleStudioTab: React.FC<SubtitleStudioTabProps> = ({
  isDark,
  bgCard,
  bgSubtle,
  textPrimary,
  textSecondary,
  btnPrimary,
  btnSecondary,
}) => {
  const { t } = useI18n();
  const fileInputRef = useRef<HTMLInputElement | null>(null);

  const [sourceLang, setSourceLang] = useState<string>("auto");
  const [maxCharsPerLine, setMaxCharsPerLine] = useState<number>(42);
  const [translateTarget, setTranslateTarget] = useState<string>("off");
  const [bilingual, setBilingual] = useState<boolean>(false);
  const [activeFormat, setActiveFormat] = useState<ExportFormat>("srt");

  const [isDragging, setIsDragging] = useState(false);
  const [transcribing, setTranscribing] = useState(false);
  const [translating, setTranslating] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [copiedFmt, setCopiedFmt] = useState<string | null>(null);
  const formatTabsRef = useRef<HTMLDivElement | null>(null);

  const [job, setJob] = useState<SubtitleJobResult | null>(null);
  const [cues, setCues] = useState<SubtitleCue[]>([]);
  const [formats, setFormats] = useState<Record<ExportFormat, string>>({
    srt: "",
    vtt: "",
    ass: "",
    txt: "",
  });

  // Multilingual GPU Voice-Clone Auto-Dubbing
  const [clonedVoices, setClonedVoices] = useState<Array<{ id: string; name: string; language?: string }>>([]);
  const [dubVoiceId, setDubVoiceId] = useState<string>("elise_studio_gpu");
  const [dubLang, setDubLang] = useState<string>("en");
  const [dubbing, setDubbing] = useState<boolean>(false);
  const [dubResult, setDubResult] = useState<{
    audio_wav_base64: string;
    duration_sec: number;
    dubbed_cues?: number;
    rendered_cues?: number;
    latency_ms: number;
    voice_name?: string;
    target_lang: string;
  } | null>(null);

  useEffect(() => {
    apiFetch<any>("/api/voice-clone/status")
      .then((res) => {
        if (Array.isArray(res?.clones) && res.clones.length > 0) {
          setClonedVoices(res.clones);
          setDubVoiceId(res.clones[0].id);
        }
      })
      .catch(() => {});
  }, []);

  const handleRunDubbing = async () => {
    if (!cues.length || dubbing) return;
    setErrorMsg(null);
    setDubbing(true);
    try {
      const effectiveLang = translateTarget !== "off" ? translateTarget : dubLang;
      const res = await apiFetch<any>("/api/subtitles/dub", {
        method: "POST",
        body: JSON.stringify({
          cues,
          voice_id: dubVoiceId,
          target_lang: effectiveLang,
          use_translated: translateTarget !== "off",
        }),
      });
      setDubResult(res);
    } catch (err: any) {
      setErrorMsg(err?.message || "Échec du doublage vocal GPU.");
    } finally {
      setDubbing(false);
    }
  };

  const handleDownloadDubWav = () => {
    if (!dubResult?.audio_wav_base64) return;
    const bin = atob(dubResult.audio_wav_base64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    const blob = new Blob([bytes], { type: "audio/wav" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `${job?.stem || "dubbed"}.dub-${dubResult.target_lang}.wav`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
  };

  const refreshRenderedFormats = async (
    nextCues: SubtitleCue[],
    useTranslated: boolean,
    isBilingual: boolean,
    charsLimit: number,
    stemTitle: string
  ) => {
    const out: Partial<Record<ExportFormat, string>> = {};
    await Promise.all(
      (["srt", "vtt", "ass", "txt"] as ExportFormat[]).map(async (fmt) => {
        try {
          const r = await apiFetch<{ content: string }>("/api/subtitles/render", {
            method: "POST",
            body: JSON.stringify({
              cues: nextCues,
              format: fmt,
              max_chars_per_line: charsLimit,
              max_lines: 2,
              use_translated: useTranslated,
              bilingual: isBilingual,
              title: stemTitle || "Kaona Subtitles",
            }),
          });
          out[fmt] = r.content || "";
        } catch {}
      })
    );
    setFormats((prev) => ({ ...prev, ...out }));
  };

  const processFile = async (file: File) => {
    setErrorMsg(null);
    setTranscribing(true);
    try {
      let localPath = "";
      try {
        localPath =
          window.kaonaElectron?.getPathForFile?.(file) ||
          ((file as any).path as string) ||
          "";
      } catch {
        localPath = "";
      }

      let res: SubtitleJobResult;
      if (localPath && localPath.length > 2) {
        res = await apiFetch<SubtitleJobResult>("/api/subtitles/transcribe-path", {
          method: "POST",
          body: JSON.stringify({
            file_path: localPath,
            language: sourceLang,
            max_chars_per_line: maxCharsPerLine,
            max_lines: 2,
          }),
        });
      } else {
        const qs = new URLSearchParams({
          filename: file.name || "media.mp4",
          language: sourceLang,
          max_chars_per_line: String(maxCharsPerLine),
          max_lines: "2",
        });
        const resp = await fetch(`${ENGINE_HTTP}/api/subtitles/upload?${qs.toString()}`, {
          method: "POST",
          headers: engineHeaders({ "Content-Type": "application/octet-stream" }),
          body: file,
        });
        if (!resp.ok) {
          const errText = await resp.text();
          throw new Error(errText || `HTTP ${resp.status}`);
        }
        res = (await resp.json()) as SubtitleJobResult;
      }

      setJob(res);
      setCues(res.cues || []);
      setFormats(res.formats || { srt: "", vtt: "", ass: "", txt: "" });

      // Auto-run subtitle translation if user already picked a target language
      if (translateTarget !== "off" && res.cues?.length > 0) {
        setTranslating(true);
        try {
          const trRes = await apiFetch<{
            cues: SubtitleCue[];
            formats: Record<ExportFormat, string>;
            untranslated?: number;
          }>("/api/subtitles/translate", {
            method: "POST",
            body: JSON.stringify({
              cues: res.cues,
              target_lang: translateTarget,
              max_chars_per_line: maxCharsPerLine,
              max_lines: 2,
              bilingual,
              title: res.stem || res.filename,
            }),
          });
          setCues(trRes.cues);
          setFormats(trRes.formats);
          if (trRes.untranslated) setErrorMsg(t("subs.untranslated", { n: trRes.untranslated }));
        } finally {
          setTranslating(false);
        }
      }
    } catch (err: any) {
      setErrorMsg(err?.message || "Transcription failed.");
    } finally {
      setTranscribing(false);
    }
  };

  const handleTranslateNow = async (targetCode?: string, nextBilingual?: boolean) => {
    const langCode = targetCode ?? translateTarget;
    const bi = nextBilingual ?? bilingual;
    if (!cues.length) return;
    if (langCode === "off") {
      await refreshRenderedFormats(cues, false, false, maxCharsPerLine, job?.stem || "Subtitles");
      return;
    }
    setTranslating(true);
    setErrorMsg(null);
    try {
      const trRes = await apiFetch<{
        cues: SubtitleCue[];
        formats: Record<ExportFormat, string>;
        untranslated?: number;
      }>("/api/subtitles/translate", {
        method: "POST",
        body: JSON.stringify({
          cues,
          target_lang: langCode,
          max_chars_per_line: maxCharsPerLine,
          max_lines: 2,
          bilingual: bi,
          title: job?.stem || "Kaona Subtitles",
        }),
      });
      setCues(trRes.cues);
      setFormats(trRes.formats);
      if (trRes.untranslated) setErrorMsg(t("subs.untranslated", { n: trRes.untranslated }));
    } catch (err: any) {
      setErrorMsg(err?.message || "Subtitle translation failed.");
    } finally {
      setTranslating(false);
    }
  };

  const handleCueChange = (cueId: string, field: "text" | "translated_text", value: string) => {
    const updated = cues.map((c) => (c.id === cueId ? { ...c, [field]: value } : c));
    setCues(updated);
    refreshRenderedFormats(
      updated,
      translateTarget !== "off",
      bilingual && translateTarget !== "off",
      maxCharsPerLine,
      job?.stem || "Subtitles"
    );
  };

  const handleDownload = (fmt: ExportFormat) => {
    const content = formats[fmt] || "";
    if (!content) return;
    const mime =
      fmt === "vtt"
        ? "text/vtt;charset=utf-8"
        : "text/plain;charset=utf-8";
    const blob = new Blob([content], { type: mime });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    const langSuffix = translateTarget !== "off" ? `.${translateTarget}` : "";
    a.href = url;
    a.download = `${job?.stem || "subtitles"}${langSuffix}.${fmt}`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
  };

  useKaonaPill(formatTabsRef, `${activeFormat}|${Object.keys(formats).length}`);

  const handleCopyFormat = async (fmt: ExportFormat, fromEl?: Element | null) => {
    const content = formats[fmt] || "";
    if (!content) return;
    await navigator.clipboard.writeText(content);
    // s9·g6 / s3·c3 — the subtitles fly to Kaona Clipboard, the label swaps to « Copied ».
    playKaonaSound("copy");
    flyToClipboardChip(fromEl || null);
    setCopiedFmt(fmt);
    window.setTimeout(() => setCopiedFmt(null), 1600);
  };

  return (
    <div className="max-w-5xl mx-auto space-y-5">
      {/* Header */}
      <div className="flex items-center justify-between flex-wrap gap-3">
        <div>
          <h1 className={`text-xl font-bold tracking-tight ${textPrimary}`}>{t("subs.title")}</h1>
          <p className={`text-xs mt-0.5 ${textSecondary}`}>{t("subs.subtitle")}</p>
        </div>
        {job && (
          <button
            type="button"
            onClick={() => fileInputRef.current?.click()}
            className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
          >
            <Upload className="w-3.5 h-3.5" />
            <span>{t("subs.newFile")}</span>
          </button>
        )}
      </div>

      <input
        ref={fileInputRef}
        type="file"
        accept=".mp4,.mkv,.mov,.webm,.avi,.m4v,.wav,.mp3,.m4a,.aac,.flac,.ogg,.opus"
        className="hidden"
        onChange={(e) => {
          const f = e.target.files?.[0];
          if (f) processFile(f);
          e.target.value = "";
        }}
      />

      {/* Compact Options Bar */}
      <div className={`p-4 rounded-2xl border grid grid-cols-1 sm:grid-cols-4 gap-3 items-end ${bgCard}`}>
        <div>
          <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
            {t("subs.sourceLang")}
          </label>
          <KaonaSelect
            value={sourceLang}
            onChange={(e) => setSourceLang(e.target.value)}
            className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
          >
            <option value="auto">{t("subs.langAuto")}</option>
            {UI_LANGUAGES.map((l) => (
              <option key={l.code} value={l.code}>
                {l.flag} · {l.nativeName}
              </option>
            ))}
          </KaonaSelect>
        </div>

        <div>
          <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
            {t("subs.charsPerLine")}
          </label>
          <KaonaSelect
            value={maxCharsPerLine}
            onChange={(e) => {
              const next = Number(e.target.value);
              setMaxCharsPerLine(next);
              if (cues.length > 0) {
                refreshRenderedFormats(
                  cues,
                  translateTarget !== "off",
                  bilingual && translateTarget !== "off",
                  next,
                  job?.stem || "Subtitles"
                );
              }
            }}
            className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
          >
            <option value={36}>36 (Shorts / Reels)</option>
            <option value={42}>42 (Cinema / YouTube Standard)</option>
            <option value={52}>52 (Wide Desktop)</option>
          </KaonaSelect>
        </div>

        <div>
          <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
            {t("subs.translateTo")}
          </label>
          <KaonaSelect
            value={translateTarget}
            onChange={(e) => {
              const val = e.target.value;
              setTranslateTarget(val);
              if (cues.length > 0) {
                handleTranslateNow(val, bilingual);
              }
            }}
            className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
          >
            <option value="off">{t("subs.translateOff")}</option>
            {UI_LANGUAGES.map((l) => (
              <option key={l.code} value={l.code}>
                {l.flag} · {l.nativeName}
              </option>
            ))}
          </KaonaSelect>
        </div>

        <label
          className={`px-3 py-2 rounded-xl border flex items-center gap-2 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
        >
          <KaonaToggleCheckbox
            checked={bilingual}
            onChange={(e) => {
              const next = e.target.checked;
              setBilingual(next);
              if (cues.length > 0 && translateTarget !== "off") {
                refreshRenderedFormats(
                  cues,
                  true,
                  next,
                  maxCharsPerLine,
                  job?.stem || "Subtitles"
                );
              }
            }}
            className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
          />
          <span className="truncate">{t("subs.bilingual")}</span>
        </label>
      </div>

      {/* Drop Zone (shown prominently when no job or while transcribing) */}
      {(!job || transcribing) && (
        <div
          onDragOver={(e) => {
            e.preventDefault();
            setIsDragging(true);
          }}
          onDragLeave={() => setIsDragging(false)}
          onDrop={(e) => {
            e.preventDefault();
            setIsDragging(false);
            const f = e.dataTransfer.files?.[0];
            if (f) processFile(f);
          }}
          onClick={() => !transcribing && fileInputRef.current?.click()}
          className={`p-10 rounded-2xl border-2 border-dashed text-center transition cursor-pointer ${
            isDragging
              ? "border-[#c4a8ff] bg-[#c4a8ff]/10"
              : isDark
              ? "border-white/15 bg-white/[0.02] hover:border-white/25 hover:bg-white/[0.04]"
              : "border-black/15 bg-black/[0.02] hover:border-black/25"
          }`}
        >
          {transcribing ? (
            <div className="flex flex-col items-center gap-3 py-4">
              <RefreshCw className="w-8 h-8 text-[#c4a8ff] animate-spin" />
              <div className={`text-sm font-semibold ${textPrimary}`}>{t("subs.transcribing")}</div>
            </div>
          ) : (
            <div className="flex flex-col items-center gap-3">
              <div className="w-12 h-12 rounded-2xl bg-[#c4a8ff]/15 border border-[#c4a8ff]/35 flex items-center justify-center text-[#c4a8ff]">
                <Film className="w-6 h-6" />
              </div>
              <div>
                <div className={`text-sm font-semibold ${textPrimary}`}>{t("subs.dropTitle")}</div>
                <div className={`text-xs mt-1 ${textSecondary}`}>{t("subs.dropHint")}</div>
              </div>
              <button
                type="button"
                className={`mt-1 px-4 py-2 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
              >
                <FileAudio className="w-3.5 h-3.5" />
                <span>{t("subs.browseBtn")}</span>
              </button>
            </div>
          )}
        </div>
      )}

      {errorMsg && (
        <div className="p-3.5 rounded-2xl bg-red-500/15 border border-red-400/35 text-red-200 text-xs">
          {errorMsg}
        </div>
      )}

      {/* Results & Export Workspace */}
      {job && !transcribing && (
        <div className="space-y-4">
          {/* Export Bar */}
          <div className={`p-4 rounded-2xl border flex items-center justify-between flex-wrap gap-3 ${bgCard}`}>
            <div className="flex items-center gap-2.5 flex-wrap">
              <span className={`text-xs font-semibold ${textPrimary}`}>{job.filename}</span>
              <span className="px-2 py-0.5 rounded-lg text-[11px] font-mono bg-[#c4a8ff]/15 text-[#d7c2ff]">
                {t("subs.cuesCount", { count: cues.length })}
              </span>
              <span className="px-2 py-0.5 rounded-lg text-[11px] font-mono bg-emerald-500/15 text-emerald-300">
                {job.duration_sec}s • {job.detected_language.toUpperCase()}
                {job.speedup_x ? ` • ${job.speedup_x}×` : ""}
              </span>
              {translating && (
                <span className="px-2 py-0.5 rounded-lg text-[11px] bg-amber-500/15 text-amber-300 flex items-center gap-1">
                  <Languages className="w-3 h-3 animate-pulse" />
                  {t("subs.translating")}
                </span>
              )}
            </div>

            <div className="flex items-center gap-2 flex-wrap">
              {/* s3·a3 — the pill slides to the chosen format (pill) */}
              <div
                ref={formatTabsRef}
                className={`flex items-center gap-0.5 p-0.5 rounded-xl border [--kpill-bg:rgba(196,168,255,0.22)] [--kpill-radius:10px] ${bgSubtle}`}
              >
                {(["srt", "vtt", "ass", "txt"] as ExportFormat[]).map((fmt) => (
                  <button
                    key={fmt}
                    type="button"
                    onClick={() => setActiveFormat(fmt)}
                    data-kpill-active={activeFormat === fmt ? "true" : undefined}
                    aria-pressed={activeFormat === fmt}
                    className={`px-2.5 py-1 rounded-lg text-xs font-mono uppercase cursor-pointer transition-colors ${
                      activeFormat === fmt ? "text-[#dfd0ff] font-semibold" : textSecondary
                    }`}
                  >
                    .{fmt}
                  </button>
                ))}
              </div>

              <button
                type="button"
                onClick={(e) => void handleCopyFormat(activeFormat, e.currentTarget)}
                className={`px-3 py-1.5 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
              >
                {copiedFmt === activeFormat ? (
                  <KaonaCheck className="w-3.5 h-3.5 text-emerald-400" />
                ) : (
                  <Copy className="w-3.5 h-3.5" />
                )}
                <KaonaSwapText
                  text={copiedFmt === activeFormat ? t("home.copied") : t("subs.copyFormat", { ext: activeFormat.toUpperCase() })}
                />
              </button>

              <button
                type="button"
                onClick={() => handleDownload(activeFormat)}
                className={`px-3.5 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
              >
                <Download className="w-3.5 h-3.5" />
                <span>{t("subs.download", { ext: activeFormat.toUpperCase() })}</span>
              </button>
            </div>
          </div>

          {/* Multilingual GPU Cloned-Voice Auto-Dubbing Bar */}
          <div className={`p-4 rounded-2xl border space-y-3 ${bgCard}`}>
            <div className="flex items-center justify-between flex-wrap gap-3">
              <div className="flex items-center gap-2.5">
                <div className="w-8 h-8 rounded-xl bg-[#c4a8ff]/15 border border-[#c4a8ff]/35 flex items-center justify-center text-[#c4a8ff]">
                  <Mic2 className="w-4 h-4" />
                </div>
                <div>
                  <div className={`text-xs font-semibold ${textPrimary}`}>
                    Doublage Vocal Multilingue GPU (Auto-Dubbing Synchronisé)
                  </div>
                  <div className={`text-[11px] ${textSecondary}`}>
                    Synthétise une piste voix 24 kHz calée au milliseconde près sur les sous-titres avec vos voix clonées locales.
                  </div>
                </div>
              </div>

              <div className="flex items-center gap-2 flex-wrap">
                <KaonaSelect
                  value={dubVoiceId}
                  onChange={(e) => setDubVoiceId(e.target.value)}
                  className={`px-3 py-1.5 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                >
                  {clonedVoices.length > 0 ? (
                    clonedVoices.map((v) => (
                      <option key={v.id} value={v.id}>
                        {v.name}
                      </option>
                    ))
                  ) : (
                    <>
                      <option value="elise_studio_gpu">Élise Studio (GPU)</option>
                      <option value="kokoro_siwis">Siwis Claire (Local)</option>
                    </>
                  )}
                </KaonaSelect>

                <KaonaSelect
                  value={translateTarget !== "off" ? translateTarget : dubLang}
                  onChange={(e) => setDubLang(e.target.value)}
                  disabled={translateTarget !== "off"}
                  title={translateTarget !== "off" ? "Suit automatiquement la langue de traduction choisie ci-dessus" : "Langue parlée du doublage"}
                  className={`px-2.5 py-1.5 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                >
                  {UI_LANGUAGES.map((l) => (
                    <option key={l.code} value={l.code}>
                      {l.flag} · {l.nativeName}
                    </option>
                  ))}
                </KaonaSelect>

                <button
                  type="button"
                  onClick={handleRunDubbing}
                  disabled={dubbing || cues.length === 0}
                  className={`px-3.5 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer disabled:opacity-45 ${btnPrimary}`}
                >
                  {dubbing ? (
                    <>
                      <RefreshCw className="w-3.5 h-3.5 animate-spin" />
                      <span>Doublage GPU…</span>
                    </>
                  ) : (
                    <>
                      <Volume2 className="w-3.5 h-3.5" />
                      <span>Générer la piste doublée</span>
                    </>
                  )}
                </button>
              </div>
            </div>

            {dubResult?.audio_wav_base64 && (
              <div className={`p-3 rounded-xl border flex items-center justify-between flex-wrap gap-3 ${bgSubtle}`}>
                <div className="flex items-center gap-3 flex-1 min-w-[240px]">
                  <audio
                    controls
                    src={`data:audio/wav;base64,${dubResult.audio_wav_base64}`}
                    className="h-8 flex-1 max-w-md"
                  />
                  <span className={`text-[11px] font-mono ${textSecondary}`}>
                    {dubResult.dubbed_cues ?? dubResult.rendered_cues ?? cues.length} répliques • {dubResult.duration_sec}s • {(dubResult.latency_ms / 1000).toFixed(1)}s GPU
                  </span>
                </div>
                <button
                  type="button"
                  onClick={handleDownloadDubWav}
                  className={`px-3 py-1.5 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                >
                  <Download className="w-3.5 h-3.5" />
                  <span>Télécharger .WAV ({dubResult.target_lang.toUpperCase()})</span>
                </button>
              </div>
            )}
          </div>

          {/* Two-Column Cue Editor + Live Format Preview */}
          <div className="grid grid-cols-1 lg:grid-cols-12 gap-4">
            <div className={`lg:col-span-7 p-4 rounded-2xl border space-y-2.5 max-h-[520px] overflow-y-auto ${bgCard}`}>
              <div className={`text-[11px] flex items-center gap-1.5 ${textSecondary}`}>
                <Sparkles className="w-3.5 h-3.5 text-[#c4a8ff]" />
                <span>{t("subs.editHint")}</span>
              </div>

              {cues.map((cue, idx) => (
                <div
                  key={cue.id}
                  className={`p-2.5 rounded-xl border space-y-1.5 ${bgSubtle}`}
                >
                  <div className="flex items-center justify-between text-[11px] font-mono text-[#c4a8ff]">
                    <span>#{idx + 1}</span>
                    <span>
                      {formatClock(cue.start_sec)} → {formatClock(cue.end_sec)}
                    </span>
                  </div>
                  <textarea
                    value={cue.text}
                    rows={Math.max(1, cue.text.split("\n").length)}
                    onChange={(e) => handleCueChange(cue.id, "text", e.target.value)}
                    className={`w-full bg-transparent text-xs resize-none focus:outline-none select-text ${textPrimary}`}
                  />
                  {translateTarget !== "off" && (
                    <textarea
                      value={cue.translated_text || ""}
                      rows={1}
                      placeholder={`[${translateTarget.toUpperCase()}]…`}
                      onChange={(e) => handleCueChange(cue.id, "translated_text", e.target.value)}
                      className="w-full bg-transparent text-xs text-emerald-300 border-t border-white/10 pt-1.5 resize-none focus:outline-none select-text"
                    />
                  )}
                </div>
              ))}
            </div>

            <div className={`lg:col-span-5 p-4 rounded-2xl border flex flex-col max-h-[520px] ${bgCard}`}>
              <div className="flex items-center justify-between mb-2">
                <span className={`text-xs font-mono uppercase font-semibold ${textPrimary}`}>
                  .{activeFormat}
                </span>
                <span className={`text-[11px] font-mono ${textSecondary}`}>
                  {(formats[activeFormat] || "").split("\n").length} lines
                </span>
              </div>
              <pre
                className={`flex-1 overflow-auto rounded-xl p-3 text-[11px] font-mono whitespace-pre-wrap select-text ${bgSubtle} ${textPrimary}`}
              >
                {formats[activeFormat] || ""}
              </pre>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

export default SubtitleStudioTab;
