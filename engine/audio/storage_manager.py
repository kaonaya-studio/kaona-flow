"""
Kaona Speech — Audio Archive Opus Compressor (`libopus` VoIP) & Disk Retention Manager

Solves unbounded `.wav` accumulation in `data/audio/` (e.g., 2.26 GB for 1,678 WAV files -> ~175 MB in `.opus`):
  1. Lossless-perceptual speech compression via PyAV `libopus` (`28 kbps` VBR @ 16/24 kHz mono) — ~12x smaller,
     natively playable in Chromium/Electron `<audio>` tags AND decodable back to 16 kHz float32 for Whisper retry.
  2. Atomic SQLite path updates across `history` and `conferences` (`audio/foo.wav` -> `audio/foo.opus`),
     never touching active `recoverable_dictations` or `voice_clones`.
  3. Configurable retention policy (`audio_retention_days`: 0 = Forever, 7 / 30 / 90 days) that removes expired
     audio blobs while preserving 100% of text transcripts, summaries, and metadata forever.
"""

from __future__ import annotations

import os
import threading
import time
import wave
from pathlib import Path
from typing import Any, Dict, List, Optional, Set

import av
import numpy as np

from ..storage.db import AUDIO_DIR, DATA_DIR, DatabaseManager

_STORAGE_LOCK = threading.Lock()


def load_audio_16k_any(file_path: str | Path) -> np.ndarray:
    """
    Universal 16 kHz mono float32 loader supporting `.wav`, `.opus`, `.ogg`, `.mp3`, `.m4a`, `.flac`, `.mp4`.
    """
    p = Path(file_path)
    if not p.exists():
        raise FileNotFoundError(f"Fichier audio introuvable : {p}")

    if p.suffix.lower() == ".wav":
        try:
            with wave.open(str(p), "rb") as wf:
                sr = wf.getframerate() or 16000
                ch = wf.getnchannels() or 1
                sw = wf.getsampwidth()
                raw = wf.readframes(wf.getnframes())
            if sw == 2:
                arr = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
                if ch > 1:
                    arr = arr.reshape(-1, ch).mean(axis=1)
                if sr != 16000 and arr.size > 0:
                    from scipy.signal import resample_poly

                    gcd = int(np.gcd(16000, sr))
                    arr = resample_poly(arr, 16000 // gcd, sr // gcd).astype(np.float32)
                return arr
        except Exception:
            pass

    resampler = av.AudioResampler(format="s16", layout="mono", rate=16000)
    chunks: List[np.ndarray] = []
    with av.open(str(p), mode="r") as container:
        audio_streams = [s for s in container.streams if s.type == "audio"]
        if not audio_streams:
            return np.zeros(0, dtype=np.float32)
        for frame in container.decode(audio_streams[0]):
            for rframe in resampler.resample(frame):
                pcm = rframe.to_ndarray().reshape(-1)
                chunks.append(pcm)
        for rframe in resampler.resample(None):
            pcm = rframe.to_ndarray().reshape(-1)
            chunks.append(pcm)

    if not chunks:
        return np.zeros(0, dtype=np.float32)
    return np.concatenate(chunks).astype(np.float32) / 32768.0


def encode_wav_to_opus(wav_path: str | Path, opus_path: Optional[str | Path] = None, bitrate: int = 28000) -> Path:
    """
    Transcodes a `.wav` speech file into a compact `.opus` Ogg container (`libopus`, 28 kbps VoIP).
    """
    src = Path(wav_path)
    dst = Path(opus_path) if opus_path else src.with_suffix(".opus")
    tmp_dst = dst.with_name(dst.name + ".tmp.opus")

    audio_16k = load_audio_16k_any(src)
    if audio_16k.size == 0:
        # Silent/empty clip: create valid minimal 0.1s silent opus so references stay valid
        audio_16k = np.zeros(1600, dtype=np.float32)

    pcm16 = np.clip(audio_16k * 32767.0, -32768, 32767).astype(np.int16)

    with av.open(str(tmp_dst), mode="w", format="ogg") as out_container:
        stream = out_container.add_stream("libopus", rate=16000)
        stream.bit_rate = int(bitrate)
        stream.layout = "mono"
        frame_size = 960  # 60 ms @ 16 kHz (optimal Opus VoIP frame)
        pts = 0
        for idx in range(0, len(pcm16), frame_size):
            sl = pcm16[idx : idx + frame_size]
            aframe = av.AudioFrame.from_ndarray(sl.reshape(1, -1), format="s16", layout="mono")
            aframe.sample_rate = 16000
            aframe.pts = pts
            pts += len(sl)
            for pkt in stream.encode(aframe):
                out_container.mux(pkt)
        for pkt in stream.encode(None):
            out_container.mux(pkt)

    if not tmp_dst.exists() or tmp_dst.stat().st_size < 64:
        tmp_dst.unlink(missing_ok=True)
        raise RuntimeError(f"Échec de l'encodage Opus pour {src.name}")

    os.replace(tmp_dst, dst)
    return dst


def get_audio_storage_stats(db: DatabaseManager) -> Dict[str, Any]:
    """
    Computes live disk usage of `data/audio/`: WAV count/MB, Opus count/MB, estimated savings, and retention policy.
    """
    wav_count = 0
    wav_bytes = 0
    opus_count = 0
    opus_bytes = 0
    other_count = 0
    other_bytes = 0

    if AUDIO_DIR.exists():
        for entry in os.scandir(AUDIO_DIR):
            if not entry.is_file():
                continue
            try:
                sz = entry.stat().st_size
            except OSError:
                continue
            low = entry.name.lower()
            if low.endswith(".tmp.opus"):
                continue
            if low.endswith(".wav"):
                wav_count += 1
                wav_bytes += sz
            elif low.endswith((".opus", ".ogg")):
                opus_count += 1
                opus_bytes += sz
            else:
                other_count += 1
                other_bytes += sz

    total_bytes = wav_bytes + opus_bytes + other_bytes
    est_savings_bytes = int(wav_bytes * 0.91)
    settings = db.get_settings()
    return {
        "wav_count": wav_count,
        "wav_mb": round(wav_bytes / 1048576.0, 1),
        "opus_count": opus_count,
        "opus_mb": round(opus_bytes / 1048576.0, 1),
        "total_files": wav_count + opus_count + other_count,
        "total_mb": round(total_bytes / 1048576.0, 1),
        "estimated_opus_savings_mb": round(est_savings_bytes / 1048576.0, 1),
        "estimated_savings_mb": round(est_savings_bytes / 1048576.0, 1),
        "audio_opus_compression": bool(settings.get("audio_opus_compression", True)),
        "audio_retention_days": int(settings.get("audio_retention_days", 90)),
    }


def _protected_recovery_paths(db: DatabaseManager) -> Set[str]:
    protected: Set[str] = set()
    try:
        for r in db.list_recoverable_dictations(limit=100):
            ap = (r.get("audio_path") or "").strip().replace("\\", "/")
            if ap:
                protected.add(ap)
                protected.add(Path(ap).name)
    except Exception:
        pass
    return protected


def compress_single_audio_record(db: DatabaseManager, rel_audio_path: Optional[str], bitrate: int = 28000) -> Optional[str]:
    """
    Compresses a single newly-finished dictation or conference `.wav` into `.opus` and atomically updates SQLite.
    """
    if not rel_audio_path:
        return rel_audio_path
    norm_rel = rel_audio_path.strip().replace("\\", "/")
    if not norm_rel.lower().endswith(".wav"):
        return norm_rel

    protected = _protected_recovery_paths(db)
    if norm_rel in protected or Path(norm_rel).name in protected:
        return norm_rel

    full_wav = DATA_DIR / norm_rel
    if not full_wav.exists():
        return norm_rel

    with _STORAGE_LOCK:
        try:
            opus_file = encode_wav_to_opus(full_wav, bitrate=bitrate)
            new_rel = f"audio/{opus_file.name}"
            with db._lock:
                conn = db._connect()
                try:
                    conn.execute(
                        "UPDATE history SET audio_path=? WHERE audio_path=? OR audio_path=?",
                        (new_rel, norm_rel, rel_audio_path),
                    )
                    conn.execute(
                        "UPDATE conferences SET audio_path=? WHERE audio_path=? OR audio_path=?",
                        (new_rel, norm_rel, rel_audio_path),
                    )
                    conn.commit()
                finally:
                    conn.close()
            try:
                full_wav.unlink(missing_ok=True)
            except OSError:
                pass
            return new_rel
        except Exception:
            return rel_audio_path


def compress_all_legacy_wavs(
    db: DatabaseManager,
    min_age_sec: float = 20.0,
    max_files: int = 5000,
    bitrate: int = 28000,
) -> Dict[str, Any]:
    """
    Batch-compresses all historical `.wav` files in `data/audio/` to `.opus`, updating SQLite references atomically.
    """
    t0 = time.perf_counter()
    protected = _protected_recovery_paths(db)
    now = time.time()
    compressed = 0
    skipped = 0
    bytes_before = 0
    bytes_after = 0

    if not AUDIO_DIR.exists():
        return {"ok": True, "compressed": 0, "saved_mb": 0.0, "elapsed_ms": 0}

    wav_entries: List[Path] = []
    for entry in os.scandir(AUDIO_DIR):
        if not entry.is_file() or not entry.name.lower().endswith(".wav"):
            continue
        try:
            st = entry.stat()
        except OSError:
            continue
        if (now - st.st_mtime) < min_age_sec:
            skipped += 1
            continue
        if entry.name in protected or f"audio/{entry.name}" in protected:
            skipped += 1
            continue
        wav_entries.append(Path(entry.path))
        if len(wav_entries) >= max_files:
            break

    def _commit_chunk(batch: List[tuple[str, str]]) -> None:
        if not batch:
            return
        with db._lock:
            conn = db._connect()
            try:
                conn.executemany("UPDATE history SET audio_path=? WHERE audio_path=?", batch)
                conn.executemany("UPDATE conferences SET audio_path=? WHERE audio_path=?", batch)
                conn.commit()
            finally:
                conn.close()
        # Delete original WAVs only AFTER SQLite commit succeeded!
        for _, old_rel in batch:
            try:
                (DATA_DIR / old_rel).unlink(missing_ok=True)
            except OSError:
                pass

    db_updates: List[tuple[str, str]] = []
    with _STORAGE_LOCK:
        for wav_p in wav_entries:
            try:
                old_sz = wav_p.stat().st_size
                cand_opus = wav_p.with_suffix(".opus")
                if cand_opus.exists() and cand_opus.stat().st_size >= 64:
                    opus_p = cand_opus
                else:
                    opus_p = encode_wav_to_opus(wav_p, bitrate=bitrate)
                new_sz = opus_p.stat().st_size
                old_rel = f"audio/{wav_p.name}"
                new_rel = f"audio/{opus_p.name}"
                db_updates.append((new_rel, old_rel))
                bytes_before += old_sz
                bytes_after += new_sz
                compressed += 1
                if len(db_updates) >= 100:
                    _commit_chunk(db_updates)
                    db_updates = []
            except Exception:
                skipped += 1

        if db_updates:
            _commit_chunk(db_updates)

    saved_mb = round(max(0, bytes_before - bytes_after) / 1048576.0, 1)
    return {
        "ok": True,
        "compressed": compressed,
        "skipped": skipped,
        "before_mb": round(bytes_before / 1048576.0, 1),
        "after_mb": round(bytes_after / 1048576.0, 1),
        "saved_mb": saved_mb,
        "elapsed_ms": int((time.perf_counter() - t0) * 1000),
        "stats": get_audio_storage_stats(db),
    }


def apply_audio_retention_policy(db: DatabaseManager, retention_days: Optional[int] = None) -> Dict[str, Any]:
    """
    Removes audio files older than `retention_days` (if > 0) while preserving 100% of text transcripts in SQLite.
    Also cleans orphan audio files unreferenced by `history`, `conferences`, or `recoverable_dictations` older than 7 days.
    """
    settings = db.get_settings()
    days = int(retention_days if retention_days is not None else settings.get("audio_retention_days", 90))
    if days <= 0:
        return {"ok": True, "deleted_files": 0, "freed_mb": 0.0, "retention_days": 0, "stats": get_audio_storage_stats(db)}

    cutoff_ts = time.time() - (days * 86400.0)
    cutoff_ms = int(cutoff_ts * 1000)
    protected = _protected_recovery_paths(db)
    deleted = 0
    freed_bytes = 0

    with _STORAGE_LOCK:
        expired_paths: Set[str] = set()
        referenced_paths: Set[str] = set()
        with db._lock:
            conn = db._connect()
            try:
                for row in conn.execute("SELECT id, timestamp_ms, audio_path FROM history WHERE audio_path IS NOT NULL").fetchall():
                    ap = (row["audio_path"] or "").strip().replace("\\", "/")
                    if not ap:
                        continue
                    if int(row["timestamp_ms"] or 0) < cutoff_ms:
                        expired_paths.add(ap)
                    else:
                        referenced_paths.add(Path(ap).name)

                for row in conn.execute("SELECT id, timestamp_ms, audio_path FROM conferences WHERE audio_path IS NOT NULL").fetchall():
                    ap = (row["audio_path"] or "").strip().replace("\\", "/")
                    if not ap:
                        continue
                    if int(row["timestamp_ms"] or 0) < cutoff_ms:
                        expired_paths.add(ap)
                    else:
                        referenced_paths.add(Path(ap).name)

                if expired_paths:
                    conn.executemany(
                        "UPDATE history SET audio_path=NULL WHERE audio_path=?",
                        [(p,) for p in expired_paths],
                    )
                    conn.executemany(
                        "UPDATE conferences SET audio_path=NULL WHERE audio_path=?",
                        [(p,) for p in expired_paths],
                    )
                    conn.commit()
            finally:
                conn.close()

        for rel_p in expired_paths:
            if rel_p in protected or Path(rel_p).name in protected:
                continue
            fp = DATA_DIR / rel_p
            if fp.exists():
                try:
                    sz = fp.stat().st_size
                    fp.unlink()
                    freed_bytes += sz
                    deleted += 1
                except OSError:
                    pass

        # Also clean orphan files in data/audio older than max(days, 7) days
        orphan_cutoff = time.time() - (max(days, 7) * 86400.0)
        if AUDIO_DIR.exists():
            for entry in os.scandir(AUDIO_DIR):
                if not entry.is_file():
                    continue
                if entry.name in referenced_paths or entry.name in protected:
                    continue
                try:
                    st = entry.stat()
                    if st.st_mtime < orphan_cutoff:
                        os.unlink(entry.path)
                        freed_bytes += st.st_size
                        deleted += 1
                except OSError:
                    pass

    return {
        "ok": True,
        "deleted_files": deleted,
        "freed_mb": round(freed_bytes / 1048576.0, 1),
        "retention_days": days,
        "stats": get_audio_storage_stats(db),
    }
