"""
Studio Sous-Titres (.SRT / .VTT / .ASS / .TXT) & Transcription de Fichiers Media GPU.

Utilise la même instance unique `LocalWhisperEngine` en VRAM (zéro double allocation) et le
décodeur C natif PyAV (`faster_whisper.audio.decode_audio`) pour accepter tous les formats
audio et vidéo (.mp4, .mkv, .mov, .webm, .avi, .wav, .mp3, .m4a, .flac, .ogg, .opus).
"""

from __future__ import annotations

import os
import re
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np

from .lexicon import lexicon_engine
from .llm_polish import TranslationUnavailable, is_untranslated
from .prompts import (
    _strip_whisper_hallucinations_and_loops,
    build_whisper_prompt_and_hotwords,
)

SUPPORTED_MEDIA_EXTENSIONS = {
    ".mp4",
    ".mkv",
    ".mov",
    ".webm",
    ".avi",
    ".m4v",
    ".ts",
    ".mts",
    ".wav",
    ".mp3",
    ".m4a",
    ".aac",
    ".flac",
    ".ogg",
    ".opus",
    ".wma",
}

ORPHAN_TAIL_WORDS = {
    "a",
    "an",
    "the",
    "to",
    "of",
    "in",
    "on",
    "at",
    "by",
    "or",
    "and",
    "à",
    "au",
    "aux",
    "de",
    "du",
    "des",
    "d'",
    "l'",
    "le",
    "la",
    "les",
    "un",
    "une",
    "et",
    "ou",
    "en",
    "dans",
    "sur",
    "pour",
    "par",
    "sans",
    "chez",
    "ce",
    "cet",
    "cette",
    "ces",
    "mon",
    "ma",
    "mes",
    "ton",
    "ta",
    "tes",
    "son",
    "sa",
    "ses",
    "ne",
    "je",
    "tu",
    "il",
    "on",
}

LANG_NAMES_FOR_SUBS = {
    "en": "English",
    "fr": "French",
    "es": "Spanish",
    "de": "German",
    "it": "Italian",
    "pt": "Portuguese",
    "nl": "Dutch",
    "pl": "Polish",
    "tr": "Turkish",
    "ru": "Russian",
    "ar": "Arabic",
    "sv": "Swedish",
    "ja": "Japanese",
    "ko": "Korean",
    "zh": "Simplified Chinese",
}


def format_ts_srt(sec: float) -> str:
    ms_total = max(0, int(round(sec * 1000.0)))
    hh = ms_total // 3_600_000
    rem = ms_total % 3_600_000
    mm = rem // 60_000
    rem %= 60_000
    ss = rem // 1000
    ms = rem % 1000
    return f"{hh:02d}:{mm:02d}:{ss:02d},{ms:03d}"


def format_ts_vtt(sec: float) -> str:
    return format_ts_srt(sec).replace(",", ".")


def format_ts_ass(sec: float) -> str:
    cs_total = max(0, int(round(sec * 100.0)))
    hh = cs_total // 360_000
    rem = cs_total % 360_000
    mm = rem // 6_000
    rem %= 6_000
    ss = rem // 100
    cs = rem % 100
    return f"{hh:d}:{mm:02d}:{ss:02d}.{cs:02d}"


def format_ts_mmss(sec: float) -> str:
    s_tot = max(0, int(sec))
    hh = s_tot // 3600
    mm = (s_tot % 3600) // 60
    ss = s_tot % 60
    if hh > 0:
        return f"{hh:02d}:{mm:02d}:{ss:02d}"
    return f"{mm:02d}:{ss:02d}"


def balance_subtitle_lines(text: str, max_chars_per_line: int = 42, max_lines: int = 2) -> str:
    """
    Wraps a subtitle cue cleanly into at most `max_lines` balanced lines without leaving
    orphan determiners/prepositions ('de', 'le', 'à', 'the', 'to') dangling at the end of line 1.
    """
    clean = re.sub(r"\s+", " ", (text or "").strip())
    if not clean or max_lines <= 1 or len(clean) <= max_chars_per_line:
        return clean

    words = clean.split(" ")
    if len(words) < 3:
        return clean

    best_idx = len(words) // 2
    best_score = float("inf")
    total_len = len(clean)
    target = total_len / 2.0

    for i in range(1, len(words)):
        line1 = " ".join(words[:i])
        line2 = " ".join(words[i:])
        len1, len2 = len(line1), len(line2)
        score = abs(len1 - target) + abs(len2 - target) * 0.5
        if len1 > max_chars_per_line:
            score += (len1 - max_chars_per_line) * 6.0
        if len2 > max_chars_per_line:
            score += (len2 - max_chars_per_line) * 6.0
        prev_w = words[i - 1].lower().strip(",.;:!?")
        if prev_w in ORPHAN_TAIL_WORDS:
            score += 18.0
        if words[i - 1].endswith((",", ";", ":", "—", "-")):
            score -= 6.5
        if score < best_score:
            best_score = score
            best_idx = i

    return " ".join(words[:best_idx]) + "\n" + " ".join(words[best_idx:])


def _clean_cue_text(
    raw: str,
    dictionary_items: List[Dict[str, Any]],
) -> str:
    txt = _strip_whisper_hallucinations_and_loops((raw or "").strip())
    if not txt:
        return ""
    active_dict = [d for d in dictionary_items if d.get("is_active", 1) and d.get("word")]
    active_dict.sort(key=lambda d: len(d["word"]), reverse=True)
    for item in active_dict:
        word = item["word"]
        target = item.get("replacement") or word
        pat = re.compile(rf"(?<![\w\\/\\-]){re.escape(word)}(?![\w\\-])", flags=re.IGNORECASE)
        if pat.search(txt):
            txt = pat.sub(target, txt)
    txt, _ = lexicon_engine.scan_phonetic_candidates(txt)
    txt = re.sub(r"[ \t]{2,}", " ", txt).strip()
    return txt


def build_subtitle_cues(
    segments: List[Any],
    dictionary_items: List[Dict[str, Any]],
    max_chars_per_line: int = 42,
    max_lines: int = 2,
    max_cue_sec: float = 5.5,
    min_cue_sec: float = 0.85,
) -> List[Dict[str, Any]]:
    """
    Converts faster-whisper segments (with word_timestamps=True) into broadcast-grade cues.
    """
    max_cue_chars = max(24, max_chars_per_line * max(1, max_lines))
    raw_words: List[Dict[str, Any]] = []

    for seg in segments:
        nsp = float(getattr(seg, "no_speech_prob", 0.0) or 0.0)
        cr = float(getattr(seg, "compression_ratio", 1.0) or 1.0)
        s_start = float(getattr(seg, "start", 0.0) or 0.0)
        s_end = float(getattr(seg, "end", 0.0) or 0.0)
        if (s_end - s_start) < 3.5 and nsp > 0.82 and cr > 1.9:
            continue
        seg_words = getattr(seg, "words", None)
        if seg_words:
            for w in seg_words:
                w_txt = (getattr(w, "word", "") or "").strip()
                if not w_txt:
                    continue
                raw_words.append(
                    {
                        "word": w_txt,
                        "start": float(getattr(w, "start", s_start) or s_start),
                        "end": float(getattr(w, "end", s_end) or s_end),
                    }
                )
        elif getattr(seg, "text", None) and seg.text.strip():
            raw_words.append(
                {
                    "word": seg.text.strip(),
                    "start": s_start,
                    "end": s_end,
                }
            )

    if not raw_words:
        return []

    cues: List[Dict[str, Any]] = []
    cur_tokens: List[str] = []
    cur_start: float = raw_words[0]["start"]
    cur_end: float = raw_words[0]["end"]

    def _flush() -> None:
        nonlocal cur_tokens, cur_start, cur_end
        if not cur_tokens:
            return
        joined = " ".join(cur_tokens)
        # Attach French/English glued apostrophes or punctuation spacing cleanly
        joined = re.sub(r"\s+([,\.])", r"\1", joined)
        joined = re.sub(r"([ldjmtscnLDJMTSCN]['’])\s+", r"\1", joined)
        cleaned = _clean_cue_text(joined, dictionary_items)
        cur_tokens = []
        if not cleaned:
            return
        end_t = max(cur_end, cur_start + min_cue_sec)
        cues.append(
            {
                "id": f"cue_{len(cues) + 1}",
                "index": len(cues) + 1,
                "start_sec": round(cur_start, 3),
                "end_sec": round(end_t, 3),
                "text": cleaned,
                "translated_text": None,
            }
        )

    for idx, item in enumerate(raw_words):
        w = item["word"]
        w_start = item["start"]
        w_end = item["end"]

        if not cur_tokens:
            cur_start = w_start
            cur_end = w_end
            cur_tokens.append(w)
        else:
            pause_gap = w_start - cur_end
            candidate = " ".join(cur_tokens + [w])
            dur = w_end - cur_start
            prev_word = cur_tokens[-1]
            ends_sentence = prev_word.endswith((".", "!", "?", "…"))
            ends_clause = prev_word.endswith((",", ";", ":", "—"))

            should_split = (
                len(candidate) > max_cue_chars
                or dur > max_cue_sec
                or pause_gap >= 0.55
                or (ends_sentence and len(" ".join(cur_tokens)) >= 14)
                or (ends_clause and (len(candidate) > int(max_cue_chars * 0.72) or pause_gap >= 0.30))
            )
            if should_split:
                _flush()
                cur_start = w_start
                cur_end = w_end
                cur_tokens.append(w)
            else:
                cur_tokens.append(w)
                cur_end = max(cur_end, w_end)

    _flush()

    # Prevent overlapping cues when `min_cue_sec` extended `end_sec` past next `start_sec`
    for i in range(len(cues) - 1):
        if cues[i]["end_sec"] > cues[i + 1]["start_sec"] - 0.04:
            cues[i]["end_sec"] = round(max(cues[i]["start_sec"] + 0.25, cues[i + 1]["start_sec"] - 0.04), 3)

    return cues


def render_subtitles(
    cues: List[Dict[str, Any]],
    fmt: str = "srt",
    max_chars_per_line: int = 42,
    max_lines: int = 2,
    use_translated: bool = False,
    bilingual: bool = False,
    title: str = "Kaona Speech Subtitles",
) -> str:
    fmt_low = (fmt or "srt").lower().strip(".")
    if not cues:
        return ""

    def _cue_lines(cue: Dict[str, Any]) -> Tuple[str, Optional[str]]:
        orig = balance_subtitle_lines(cue.get("text") or "", max_chars_per_line, max_lines)
        tr_raw = (cue.get("translated_text") or "").strip()
        if bilingual and tr_raw:
            tr = balance_subtitle_lines(tr_raw, max_chars_per_line, max_lines)
            return tr, orig
        if use_translated and tr_raw:
            return balance_subtitle_lines(tr_raw, max_chars_per_line, max_lines), None
        return orig, None

    if fmt_low == "srt":
        blocks: List[str] = []
        for idx, cue in enumerate(cues, start=1):
            primary, secondary = _cue_lines(cue)
            body = f"{primary}\n{secondary}" if secondary else primary
            blocks.append(
                f"{idx}\n{format_ts_srt(float(cue['start_sec']))} --> {format_ts_srt(float(cue['end_sec']))}\n{body}"
            )
        return "\n\n".join(blocks) + "\n"

    if fmt_low == "vtt":
        blocks = ["WEBVTT", ""]
        for idx, cue in enumerate(cues, start=1):
            primary, secondary = _cue_lines(cue)
            body = f"{primary}\n{secondary}" if secondary else primary
            blocks.append(
                f"{idx}\n{format_ts_vtt(float(cue['start_sec']))} --> {format_ts_vtt(float(cue['end_sec']))}\n{body}\n"
            )
        return "\n".join(blocks).rstrip() + "\n"

    if fmt_low == "ass":
        header = [
            "[Script Info]",
            f"Title: {title}",
            "ScriptType: v4.00+",
            "WrapStyle: 0",
            "ScaledBorderAndShadow: yes",
            "YCbCr Matrix: TV.709",
            "PlayResX: 1920",
            "PlayResY: 1080",
            "",
            "[V4+ Styles]",
            "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding",
            "Style: Default,Inter,54,&H00FFFFFF,&H000000FF,&H0014151A,&H800B0C10,-1,0,0,0,100,100,0,0,1,2.6,1.2,2,80,80,58,1",
            "Style: Secondary,Inter,40,&H00D0D4E4,&H000000FF,&H0014151A,&H800B0C10,0,0,0,0,100,100,0,0,1,2.0,1.0,2,80,80,22,1",
            "",
            "[Events]",
            "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text",
        ]
        events: List[str] = []
        for cue in cues:
            st = format_ts_ass(float(cue["start_sec"]))
            en = format_ts_ass(float(cue["end_sec"]))
            primary, secondary = _cue_lines(cue)
            p_ass = primary.replace("\n", r"\N")
            events.append(f"Dialogue: 0,{st},{en},Default,,0,0,0,,{p_ass}")
            if secondary:
                s_ass = secondary.replace("\n", r"\N")
                events.append(f"Dialogue: 0,{st},{en},Secondary,,0,0,0,,{s_ass}")
        return "\n".join(header + events) + "\n"

    # Plain transcript / Markdown (.txt / .md)
    lines: List[str] = []
    for cue in cues:
        ts = format_ts_mmss(float(cue["start_sec"]))
        txt = (cue.get("translated_text") if use_translated and cue.get("translated_text") else cue.get("text")) or ""
        clean_single = txt.replace("\n", " ").strip()
        if fmt_low == "md":
            lines.append(f"- **`[{ts}]`** {clean_single}")
        else:
            lines.append(f"[{ts}] {clean_single}")
    return "\n".join(lines) + "\n"


def decode_media_16k_mono(file_path: str) -> np.ndarray:
    """
    Decodes any video or audio file (.mp4, .mkv, .mov, .webm, .avi, .wav, .mp3, .m4a, .flac, .ogg, .opus)
    directly to 16 kHz mono float32 [-1.0, 1.0] using PyAV (FFmpeg 7 C bindings, compatible with PyAV 19+).
    """
    import av

    chunks: List[np.ndarray] = []
    with av.open(str(file_path), mode="r") as container:
        if not container.streams.audio:
            return np.zeros(0, dtype=np.float32)
        resampler = av.AudioResampler(format="s16", layout="mono", rate=16000)
        for frame in container.decode(audio=0):
            for rframe in resampler.resample(frame):
                chunks.append(rframe.to_ndarray().reshape(-1))
        for rframe in resampler.resample(None):
            chunks.append(rframe.to_ndarray().reshape(-1))

    if not chunks:
        return np.zeros(0, dtype=np.float32)
    pcm16 = np.concatenate(chunks)
    return pcm16.astype(np.float32) / 32768.0


def transcribe_media_file_to_subtitles(
    file_path: str,
    whisper_engine: Any,
    dictionary_items: List[Dict[str, Any]],
    language: str = "auto",
    max_chars_per_line: int = 42,
    max_lines: int = 2,
    max_cue_sec: float = 5.5,
) -> Dict[str, Any]:
    """
    Decodes an audio or video file using PyAV and runs word-timestamped transcription
    on the shared GPU `LocalWhisperEngine` instance.
    """
    p = Path(file_path)
    if not p.exists() or not p.is_file():
        raise FileNotFoundError(f"Fichier introuvable : {file_path}")

    t0 = time.perf_counter()
    audio_16k = decode_media_16k_mono(str(p))

    duration_sec = round(float(audio_16k.size) / 16000.0, 2)
    if audio_16k.size < 1600:
        return {
            "ok": True,
            "filename": p.name,
            "duration_sec": duration_sec,
            "detected_language": "en",
            "latency_ms": int((time.perf_counter() - t0) * 1000),
            "cues": [],
            "full_text": "",
            "formats": {"srt": "", "vtt": "", "ass": "", "txt": ""},
        }

    if not whisper_engine.ensure_loaded():
        raise RuntimeError(f"Impossible de charger le moteur Whisper : {whisper_engine._load_error}")

    initial_prompt, hotwords = build_whisper_prompt_and_hotwords(dictionary_items=dictionary_items)
    lang_norm = (language or "auto").strip().lower()
    if lang_norm in ("auto", ""):
        lang_arg = None
    elif lang_norm in ("fr+en", "bilingual"):
        lang_arg = "fr"
    else:
        lang_arg = lang_norm

    with whisper_engine._lock:
        whisper_engine.last_used_ts = time.time()
        segments_iter, info = whisper_engine._model.transcribe(
            audio_16k,
            language=lang_arg,
            beam_size=4,
            best_of=4,
            temperature=(0.0, 0.2, 0.4),
            compression_ratio_threshold=2.4,
            log_prob_threshold=-1.35,
            no_speech_threshold=0.75,
            vad_filter=True,
            vad_parameters={"min_silence_duration_ms": 360, "speech_pad_ms": 200},
            initial_prompt=initial_prompt if lang_arg == "fr" else None,
            hotwords=hotwords,
            word_timestamps=True,
            condition_on_previous_text=False,
        )
        seg_list = list(segments_iter)
        detected_lang = str(getattr(info, "language", None) or lang_arg or "en").lower()
        whisper_engine.last_used_ts = time.time()

    cues = build_subtitle_cues(
        segments=seg_list,
        dictionary_items=dictionary_items,
        max_chars_per_line=max_chars_per_line,
        max_lines=max_lines,
        max_cue_sec=max_cue_sec,
    )
    full_text = " ".join((c["text"] or "").replace("\n", " ") for c in cues).strip()
    latency_ms = int((time.perf_counter() - t0) * 1000)

    return {
        "ok": True,
        "job_id": f"sub_{uuid.uuid4().hex[:10]}",
        "filename": p.name,
        "stem": p.stem,
        "file_size_mb": round(p.stat().st_size / (1024.0 * 1024.0), 2),
        "duration_sec": duration_sec,
        "detected_language": detected_lang,
        "latency_ms": latency_ms,
        "speedup_x": round(duration_sec / max(0.05, latency_ms / 1000.0), 1),
        "cues": cues,
        "cue_count": len(cues),
        "word_count": len(full_text.split()) if full_text else 0,
        "full_text": full_text,
        "formats": {
            "srt": render_subtitles(cues, "srt", max_chars_per_line, max_lines, title=p.stem),
            "vtt": render_subtitles(cues, "vtt", max_chars_per_line, max_lines, title=p.stem),
            "ass": render_subtitles(cues, "ass", max_chars_per_line, max_lines, title=p.stem),
            "txt": render_subtitles(cues, "txt", max_chars_per_line, max_lines, title=p.stem),
        },
    }


def translate_subtitle_cues(
    cues: List[Dict[str, Any]],
    target_lang: str,
    llm_engine: Any,
    settings: Dict[str, Any],
    api_keys: Dict[str, str],
) -> List[Dict[str, Any]]:
    """
    Translates subtitle cues in numbered batches while strictly preserving 1:1 cue indices and timings.
    """
    if not cues or not target_lang or target_lang == "off":
        return cues

    lang_name = LANG_NAMES_FOR_SUBS.get(target_lang.lower(), target_lang)
    updated = [dict(c) for c in cues]
    batch_size = 35
    translated = 0

    sys_prompt = (
        f"You are a professional audiovisual subtitle translator. Translate each numbered subtitle line into natural, "
        f"concise {lang_name} suitable for subtitles. Keep exact numbering `[N] <translated text>` on one line per cue. "
        f"Never merge or skip numbers, and output ONLY the numbered lines."
    )

    for start_i in range(0, len(updated), batch_size):
        batch = updated[start_i : start_i + batch_size]
        lines_in = [
            f"[{idx}] {(c.get('text') or '').replace(chr(10), ' ').strip()}"
            for idx, c in enumerate(batch, start=1)
        ]
        user_prompt = "\n".join(lines_in)
        raw_out, _provider, _model, _ms = llm_engine.generate_structured_text(
            system_prompt=sys_prompt,
            user_prompt=user_prompt,
            settings=settings,
            api_keys=api_keys,
            max_tokens=2200,
        )
        if not raw_out:
            # Fallback line-by-line via translate_text if structured batch returned empty
            for cue in batch:
                src_txt = (cue.get("text") or "").replace("\n", " ").strip()
                if not src_txt:
                    continue
                tr_txt, _, tr_mod, _ = llm_engine.translate_text(
                    text=src_txt,
                    target_lang=target_lang,
                    settings=settings,
                    api_keys=api_keys,
                    dictionary_items=[],
                )
                # Untranslated (no key, or the engine did not answer): never the cue copied as its translation.
                # Nothing translated yet: said at once; after a success, this cue stays untranslated.
                if is_untranslated(tr_mod):
                    if not translated:
                        raise TranslationUnavailable(tr_mod)
                    continue
                if tr_txt and tr_txt.strip():
                    cue["translated_text"] = tr_txt.strip()
                    cue["translated_lang"] = target_lang.lower()
                    translated += 1
            continue
        parsed: Dict[int, str] = {}
        for line in raw_out.splitlines():
            m = re.match(r"^\s*\[?(\d+)\]?[\.:\)\-\s]+(.+?)\s*$", line.strip())
            if m:
                parsed[int(m.group(1))] = m.group(2).strip()
        for local_idx, cue in enumerate(batch, start=1):
            if local_idx in parsed and parsed[local_idx]:
                cue["translated_text"] = parsed[local_idx]
                cue["translated_lang"] = target_lang.lower()
                translated += 1

    return updated


def count_untranslated_cues(cues: List[Dict[str, Any]], target_lang: str) -> int:
    """Cues with text but no translation into target_lang (a line the engine skipped, or one left in another language)."""
    lang = (target_lang or "").lower()
    if not lang or lang == "off":
        return 0
    return sum(
        1
        for c in cues or []
        if str(c.get("text") or "").strip()
        and not (str(c.get("translated_text") or "").strip() and str(c.get("translated_lang") or "").lower() == lang)
    )


def transcribe_audio_array_to_subtitles(
    audio_16k: np.ndarray,
    display_name: str,
    whisper_engine: Any,
    dictionary_items: List[Dict[str, Any]],
    language: str = "auto",
    max_chars_per_line: int = 42,
    max_lines: int = 2,
    max_cue_sec: float = 5.5,
) -> Dict[str, Any]:
    """
    Transcribes an in-memory 16 kHz mono float32 array (e.g. from URL import or file) into `.SRT`/`.VTT`/`.ASS`/`.TXT`.
    """
    t0 = time.perf_counter()
    duration_sec = round(float(audio_16k.size) / 16000.0, 2)
    stem = Path(display_name or "media").stem or "media"
    if audio_16k.size < 1600:
        return {
            "ok": True,
            "filename": display_name,
            "stem": stem,
            "duration_sec": duration_sec,
            "detected_language": "en",
            "latency_ms": int((time.perf_counter() - t0) * 1000),
            "cues": [],
            "cue_count": 0,
            "word_count": 0,
            "full_text": "",
            "formats": {"srt": "", "vtt": "", "ass": "", "txt": ""},
        }

    if not whisper_engine.ensure_loaded():
        raise RuntimeError(f"Impossible de charger le moteur Whisper : {whisper_engine._load_error}")

    initial_prompt, hotwords = build_whisper_prompt_and_hotwords(dictionary_items=dictionary_items)
    lang_norm = (language or "auto").strip().lower()
    if lang_norm in ("auto", ""):
        lang_arg = None
    elif lang_norm in ("fr+en", "bilingual"):
        lang_arg = "fr"
    else:
        lang_arg = lang_norm

    with whisper_engine._lock:
        whisper_engine.last_used_ts = time.time()
        segments_iter, info = whisper_engine._model.transcribe(
            audio_16k,
            language=lang_arg,
            beam_size=4,
            best_of=4,
            temperature=(0.0, 0.2, 0.4),
            compression_ratio_threshold=2.4,
            log_prob_threshold=-1.35,
            no_speech_threshold=0.75,
            vad_filter=True,
            vad_parameters={"min_silence_duration_ms": 360, "speech_pad_ms": 200},
            initial_prompt=initial_prompt if lang_arg == "fr" else None,
            hotwords=hotwords,
            word_timestamps=True,
            condition_on_previous_text=False,
        )
        seg_list = list(segments_iter)
        detected_lang = str(getattr(info, "language", None) or lang_arg or "en").lower()
        whisper_engine.last_used_ts = time.time()

    cues = build_subtitle_cues(
        segments=seg_list,
        dictionary_items=dictionary_items,
        max_chars_per_line=max_chars_per_line,
        max_lines=max_lines,
        max_cue_sec=max_cue_sec,
    )
    full_text = " ".join((c["text"] or "").replace("\n", " ") for c in cues).strip()
    latency_ms = int((time.perf_counter() - t0) * 1000)

    return {
        "ok": True,
        "job_id": f"sub_{uuid.uuid4().hex[:10]}",
        "filename": display_name,
        "stem": stem,
        "file_size_mb": 0.0,
        "duration_sec": duration_sec,
        "detected_language": detected_lang,
        "latency_ms": latency_ms,
        "speedup_x": round(duration_sec / max(0.05, latency_ms / 1000.0), 1),
        "cues": cues,
        "cue_count": len(cues),
        "word_count": len(full_text.split()) if full_text else 0,
        "full_text": full_text,
        "formats": {
            "srt": render_subtitles(cues, "srt", max_chars_per_line, max_lines, title=stem),
            "vtt": render_subtitles(cues, "vtt", max_chars_per_line, max_lines, title=stem),
            "ass": render_subtitles(cues, "ass", max_chars_per_line, max_lines, title=stem),
            "txt": render_subtitles(cues, "txt", max_chars_per_line, max_lines, title=stem),
        },
    }


def dub_subtitles_with_voice(
    cues: List[Dict[str, Any]],
    voice_cloner: Any,
    voice_id: str = "elise_studio_gpu",
    target_lang: str = "en",
    use_translated: bool = True,
) -> Dict[str, Any]:
    """
    Multilingual Auto-Dubbing (« Voice-to-Voice Dubbing ») on Local GPU:
      - Synthesizes each subtitle cue using the user's selected GPU Cloned Voice (`clone:...`).
      - Time-aligns each synthesized phrase onto a 24 kHz master timeline matching `[start_sec, end_sec]`,
        smoothly compressing/stretching cadence when a translated sentence is longer than its visual slot
        so dubbed segments never overlap.
      - Returns WAV base64 + Opus base64 ready for instant playback or DaVinci Resolve / Kaona Video import.
    """
    import base64
    import io
    import wave
    from scipy.signal import resample_poly

    if not cues:
        raise ValueError("Aucune piste de sous-titres à doubler.")
    if voice_cloner is None:
        raise RuntimeError("Le Studio de Clonage Vocal GPU n'est pas initialisé.")

    t0 = time.perf_counter()
    sr = 24000
    last_end = max(float(c.get("end_sec") or 0.0) for c in cues)
    total_samples = int((last_end + 1.5) * sr)
    timeline = np.zeros(max(sr, total_samples), dtype=np.float32)

    cursor_sample = 0
    dubbed_count = 0
    clean_vid = (voice_id or "elise_studio_gpu").replace("clone:", "").strip()

    for idx, cue in enumerate(cues):
        txt = (
            (cue.get("translated_text") or "").strip()
            if use_translated and cue.get("translated_text")
            else (cue.get("text") or "").strip()
        )
        txt = re.sub(r"\s+", " ", txt)
        if not txt:
            continue

        start_s = float(cue.get("start_sec") or 0.0)
        end_s = max(start_s + 0.4, float(cue.get("end_sec") or (start_s + 1.5)))
        next_start_s = float(cues[idx + 1]["start_sec"]) if idx + 1 < len(cues) else (end_s + 1.2)
        slot_dur = max(0.45, min(next_start_s - start_s, (end_s - start_s) + 0.35))

        # Estimate ideal speaking rate from character density before synthesis
        chars_per_sec = len(txt) / max(0.4, end_s - start_s)
        init_speed = float(np.clip(chars_per_sec / 14.5, 0.92, 1.28))

        _, _, _, samples_24k = voice_cloner.synthesize_clone_sync(
            text=txt,
            clone_id=clean_vid,
            speed_override=init_speed,
            lang_override=target_lang,
        )
        seg = np.asarray(samples_24k, dtype=np.float32).flatten()
        if seg.size < 240:
            continue

        max_allowed_samples = int(slot_dur * sr)
        if seg.size > max_allowed_samples and max_allowed_samples > 1200:
            # Gentle time-fit (up to 1.32x speedup) so cues never collide
            ratio = min(1.32, float(seg.size) / float(max_allowed_samples))
            up = 100
            down = max(101, int(round(100 * ratio)))
            seg = resample_poly(seg, up, down).astype(np.float32)

        # Apply 12ms cosine fade-in/out to prevent clicks
        fade = min(288, seg.size // 8)
        if fade > 8:
            ramp = np.linspace(0.0, 1.0, fade, dtype=np.float32)
            seg[:fade] *= ramp
            seg[-fade:] *= ramp[::-1]

        place_at = max(cursor_sample, int(start_s * sr))
        needed_len = place_at + seg.size + int(0.25 * sr)
        if needed_len > timeline.size:
            timeline = np.pad(timeline, (0, needed_len - timeline.size))

        timeline[place_at : place_at + seg.size] += seg
        cursor_sample = place_at + seg.size + int(0.03 * sr)
        dubbed_count += 1

    # Trim trailing silence & normalize cleanly to -1.0 dBFS
    actual_end = max(cursor_sample, int(last_end * sr))
    timeline = timeline[: min(timeline.size, actual_end + int(0.3 * sr))]
    peak = float(np.max(np.abs(timeline))) if timeline.size > 0 else 0.0
    if peak > 0.01:
        timeline = np.clip(timeline * min(2.5, 0.89 / peak), -0.98, 0.98)

    pcm16 = np.clip(timeline * 32767.0, -32768, 32767).astype(np.int16)
    wav_buf = io.BytesIO()
    with wave.open(wav_buf, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm16.tobytes())

    wav_b64 = base64.b64encode(wav_buf.getvalue()).decode("ascii")
    latency_ms = int((time.perf_counter() - t0) * 1000)
    return {
        "ok": True,
        "voice_id": clean_vid,
        "target_lang": target_lang,
        "dubbed_cues": dubbed_count,
        "duration_sec": round(float(timeline.size) / float(sr), 2),
        "latency_ms": latency_ms,
        "audio_wav_base64": wav_b64,
        "audio_mime": "audio/wav",
    }
