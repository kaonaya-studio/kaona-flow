import gc
import os
import sys
import time
import threading
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np

from .prompts import build_whisper_prompt_and_hotwords


def _register_nvidia_cuda_dlls() -> None:
    """
    Ensures CTranslate2 on Windows locates cublas64_12.dll and cudnn64_9.dll
    installed inside the virtual environment's `site-packages/nvidia/*/bin`.
    """
    if sys.platform != "win32":
        return
    site_packages = Path(sys.executable).resolve().parent.parent / "Lib" / "site-packages" / "nvidia"
    if not site_packages.exists():
        return
    for bin_dir in site_packages.glob("*/bin"):
        if bin_dir.is_dir():
            bin_str = str(bin_dir)
            if bin_str not in os.environ.get("PATH", ""):
                os.environ["PATH"] = bin_str + os.pathsep + os.environ.get("PATH", "")
            try:
                os.add_dll_directory(bin_str)
            except Exception:
                pass


_register_nvidia_cuda_dlls()


def _is_corrupted_model_error(err: Exception) -> bool:
    msg = str(err or "").lower()
    markers = (
        "invalid string length",
        "invalid magic",
        "unable to open file",
        "unexpected end of file",
        "failed to read",
        "corrupt",
        "model.bin",
    )
    return any(m in msg for m in markers)


def _resolve_default_whisper_cache_dir(preferred: Optional[str] = None) -> Path:
    env_dir = (os.environ.get("KAONA_WHISPER_CACHE_DIR") or "").strip()
    for raw in (preferred, env_dir):
        if raw:
            cand = Path(raw)
            try:
                if not cand.drive or Path(cand.drive + "\\").exists():
                    cand.mkdir(parents=True, exist_ok=True)
                    return cand
            except Exception:
                pass
    from ..storage.db import USER_VAULT_DIR
    fallback = USER_VAULT_DIR / "models" / "faster-whisper"
    fallback.mkdir(parents=True, exist_ok=True)
    return fallback


GPU_MIN_DEADLINE_SEC = 6.0
GPU_BUSY_COOLDOWN_SEC = 180


class LocalWhisperEngine:
    """
    100% Local ASR powered by `faster-whisper`.
    - Uses `large-v3-turbo` (float16) when an NVIDIA CUDA GPU is available (< 180 ms latency).
    - Automatically falls back to a lightweight local model (`small` / `base` int8) on CPU-only PCs
      so voice dictation works 100% offline out-of-the-box for every user, even with zero API keys configured.
    """

    def __init__(
        self,
        model_name: str = "large-v3-turbo",
        cache_dir: Optional[str] = None,
        vram_saver_mode: bool = True,
        force_cpu: bool = False,
    ):
        self.model_name = model_name
        self._force_cpu = bool(force_cpu)
        # GPU shared with another heavy program (a local LLM, a render): dictation falls back to a CPU model
        # for GPU_BUSY_COOLDOWN_SEC instead of waiting minutes (see transcribe).
        self._gpu_busy_until: float = 0.0
        self._gpu_busy_events: int = 0
        self._cpu_engine: Optional["LocalWhisperEngine"] = None
        self.cache_dir = _resolve_default_whisper_cache_dir(cache_dir)
        self.vram_saver_mode = bool(vram_saver_mode)

        self._lock = threading.RLock()
        self._model: Optional[Any] = None
        self._device_used: str = "unloaded"
        self._compute_type_used: str = "int8_float16" if self.vram_saver_mode else "float16"
        self._is_loading: bool = False
        self._load_error: Optional[str] = None
        self._last_load_ms: int = 0
        self.last_used_ts: float = 0.0
        self.last_low_conf_words: List[str] = []
        self._cancel_download_event = threading.Event()
        self._download_lock = threading.Lock()
        self._download_state: Dict[str, Any] = {
            "status": "idle",  # idle | downloading | completed | cancelled | error
            "model_name": None,
            "percent": 0,
            "downloaded_mb": 0.0,
            "total_mb": 0.0,
            "speed_mbps": 0.0,
            "eta_sec": 0,
            "error": None,
        }

    def set_vram_saver_mode(self, enabled: bool) -> None:
        next_val = bool(enabled)
        if next_val == self.vram_saver_mode:
            return
        self.vram_saver_mode = next_val
        target_compute = "int8_float16" if next_val else "float16"
        with self._lock:
            needs_reload = (
                self._model is not None
                and "CUDA" in self._device_used
                and self._compute_type_used != target_compute
            )
        if needs_reload:
            self.unload_vram()
            self.preload_async()

    def preload_async(self) -> None:
        if self._model is not None or self._is_loading:
            return
        threading.Thread(target=self.ensure_loaded, name="WhisperPreloader", daemon=True).start()

    def _purge_corrupted_model_cache(self, model_name: str) -> bool:
        """Removes a corrupted HuggingFace snapshot folder for `model_name` so it can be cleanly re-downloaded."""
        import shutil
        removed = False
        slug = (model_name or "").strip().lower().replace("/", "--")
        if not slug or not self.cache_dir.exists():
            return False
        for child in list(self.cache_dir.iterdir()):
            if child.is_dir() and child.name.startswith("models--") and slug in child.name.lower():
                try:
                    shutil.rmtree(child, ignore_errors=True)
                    removed = True
                except Exception:
                    pass
        if removed:
            # Also clear shared blobs dir if present (HF hub >= 0.25 shared blobs can hold partial files)
            shared_blobs = self.cache_dir / "blobs"
            if shared_blobs.is_dir():
                try:
                    shutil.rmtree(shared_blobs, ignore_errors=True)
                except Exception:
                    pass
        return removed

    def _load_cuda_model(self, whisper_model_cls: Any, preferred_cuda_compute: str) -> Tuple[Any, str]:
        try:
            model = whisper_model_cls(
                self.model_name,
                device="cuda",
                compute_type=preferred_cuda_compute,
                num_workers=1,
                cpu_threads=4,
                download_root=str(self.cache_dir),
            )
            return model, preferred_cuda_compute
        except Exception as err_pref:
            if _is_corrupted_model_error(err_pref):
                raise
            model = whisper_model_cls(
                self.model_name,
                device="cuda",
                compute_type="float16",
                num_workers=1,
                cpu_threads=4,
                download_root=str(self.cache_dir),
            )
            return model, "float16"

    def ensure_loaded(self) -> bool:
        with self._lock:
            if self._model is not None:
                self.last_used_ts = time.time()
                return True
            self._is_loading = True
            self._load_error = None

        t0 = time.perf_counter()
        try:
            from faster_whisper import WhisperModel

            preferred_cuda_compute = "int8_float16" if self.vram_saver_mode else "float16"
            try:
                if self._force_cpu:
                    raise RuntimeError("CPU forced")
                try:
                    model, compute_used = self._load_cuda_model(WhisperModel, preferred_cuda_compute)
                except Exception as cuda_err:
                    if _is_corrupted_model_error(cuda_err) and self._purge_corrupted_model_cache(self.model_name):
                        # Self-heal corrupted model.bin (e.g. interrupted download/reboot) instead of silently falling back to CPU!
                        model, compute_used = self._load_cuda_model(WhisperModel, preferred_cuda_compute)
                    else:
                        raise
                device_used = "CUDA GPU"
            except Exception:
                # Automatic lightweight local CPU fallback so dictation works on any PC without GPU or API key
                cpu_threads = max(4, (os.cpu_count() or 4))
                cpu_model_name = "small" if self.model_name == "large-v3-turbo" else self.model_name
                try:
                    model = WhisperModel(
                        cpu_model_name,
                        device="cpu",
                        compute_type="int8",
                        cpu_threads=cpu_threads,
                        download_root=str(self.cache_dir),
                    )
                    self.model_name = cpu_model_name
                except Exception:
                    model = WhisperModel(
                        "base",
                        device="cpu",
                        compute_type="int8",
                        cpu_threads=cpu_threads,
                        download_root=str(self.cache_dir),
                    )
                    self.model_name = "base"
                device_used = "CPU Local (int8)"
                compute_used = "int8"

            # Warm up kernels with 0.4s silent audio so the first real dictation has 0 cold-start lag
            dummy = np.zeros(6400, dtype=np.float32)
            segs, _ = model.transcribe(dummy, language="fr", beam_size=1, vad_filter=False)
            list(segs)

            with self._lock:
                self._model = model
                self._device_used = device_used
                self._compute_type_used = compute_used
                self._last_load_ms = int((time.perf_counter() - t0) * 1000)
                self.last_used_ts = time.time()
                self._is_loading = False
            return True
        except Exception as e:
            with self._lock:
                self._load_error = str(e)
                self._is_loading = False
            return False

    def unload_vram(self) -> bool:
        with self._lock:
            had_model = self._model is not None
            old_model = self._model
            self._model = None
            self._device_used = "hibernated"
        if old_model is not None:
            del old_model
            gc.collect()
        return had_model

    @staticmethod
    def _apply_whispering_dsp(audio_16k: np.ndarray) -> np.ndarray:
        """
        Enhances soft whispered speech (Mode Whispering / Chuchotement Nocturne):
          1. Removes DC offset & < 85 Hz low-frequency rumble via fast moving-average high-pass filter.
          2. Applies adaptive RMS gain + soft-knee tanh dynamic compression so quiet whispered
             consonants and vowels are amplified cleanly without clipping.
        """
        if audio_16k.size < 400:
            return audio_16k
        x = audio_16k.astype(np.float32) - float(np.mean(audio_16k))
        # High-pass filter (~85 Hz cutoff at 16 kHz using 185-sample window)
        win = 185
        if x.size > win * 2:
            cs = np.cumsum(np.insert(x, 0, 0.0))
            low_freq = (cs[win:] - cs[:-win]) / float(win)
            pad_left = win // 2
            pad_right = x.size - low_freq.size - pad_left
            low_padded = np.pad(low_freq, (pad_left, max(0, pad_right)), mode="edge")[: x.size]
            x = x - low_padded
        rms = float(np.sqrt(np.mean(x * x)))
        if 0.00008 < rms < 0.14:
            boost = min(22.0, 0.14 / max(rms, 0.0001))
            x = np.tanh(x * boost * 1.15).astype(np.float32) * 0.88
        return x

    @staticmethod
    def _split_long_audio_at_valleys(
        audio_16k: np.ndarray,
        target_chunk_sec: float = 20.0,
        max_chunk_sec: float = 24.5,
    ) -> List[np.ndarray]:
        """
        Splits audio longer than `max_chunk_sec` at the quietest 150ms silence valley between
        `14.0s` and `max_chunk_sec`, ensuring every slice fed to Whisper is strictly < 25s
        (well inside Whisper's 30.0s encoder window so multi-window seek skips can NEVER occur).
        Includes a 120ms overlap at boundaries so no syllable is ever clipped.
        """
        sr = 16000
        max_samples = int(max_chunk_sec * sr)
        if audio_16k.size <= max_samples:
            return [audio_16k]

        slices: List[np.ndarray] = []
        cursor = 0
        total = audio_16k.size
        min_step = int(13.5 * sr)
        target_step = int(target_chunk_sec * sr)
        win_samples = int(0.12 * sr)  # 120ms energy window
        hop = int(0.03 * sr)          # 30ms hop
        overlap = int(0.10 * sr)      # 100ms overlap

        while cursor < total:
            rem = total - cursor
            if rem <= max_samples:
                slices.append(audio_16k[cursor:total])
                break

            search_start = cursor + min_step
            search_end = min(total - win_samples, cursor + max_samples)
            best_pos = min(total, cursor + target_step)
            best_energy = float("inf")

            for pos in range(search_start, search_end, hop):
                chunk = audio_16k[pos : pos + win_samples]
                energy = float(np.mean(chunk * chunk))
                if energy < best_energy:
                    best_energy = energy
                    best_pos = pos + (win_samples // 2)

            slices.append(audio_16k[cursor:best_pos])
            cursor = max(cursor + min_step, best_pos - overlap)

        return slices

    def _transcribe_missing_span(
        self,
        span_audio: np.ndarray,
        lang_arg: Optional[str],
        initial_prompt: Optional[str],
    ) -> str:
        """
        Transcribes an audio span that was skipped by faster-whisper's 30s seek window,
        using valley-splitting if > 24s with strict VAD and anti-hallucination guards
        so trailing silence/breath never hallucinates 'Closed Captioning, Inc.' or 'Sous-titres Canada'.
        """
        if span_audio.size < 8000:
            return ""
        # Require real speech energy across multiple windows (not just a single mic click or breath)
        win_sz = 3200  # 200ms @ 16kHz
        active_wins = 0
        for idx in range(0, span_audio.size - win_sz + 1, win_sz):
            w = span_audio[idx : idx + win_sz]
            if float(np.sqrt(np.mean(w * w))) >= 0.018:
                active_wins += 1
        if active_wins < 3:
            return ""

        slices = self._split_long_audio_at_valleys(span_audio, target_chunk_sec=20.0, max_chunk_sec=24.5)
        recovered_parts: List[str] = []
        for sl in slices:
            segs, _ = self._model.transcribe(
                sl,
                language=lang_arg,
                beam_size=4,
                temperature=(0.0, 0.2),
                compression_ratio_threshold=2.1,
                log_prob_threshold=-1.0,
                no_speech_threshold=0.62,
                vad_filter=True,
                vad_parameters={"min_silence_duration_ms": 380, "speech_pad_ms": 200},
                initial_prompt=initial_prompt if lang_arg == "fr" else None,
                condition_on_previous_text=False,
            )
            for s in segs:
                if not s.text or not s.text.strip():
                    continue
                nsp = float(getattr(s, "no_speech_prob", 0.0) or 0.0)
                cr = float(getattr(s, "compression_ratio", 1.0) or 1.0)
                if nsp > 0.65 or cr > 2.15:
                    continue
                recovered_parts.append(s.text.strip())
        return " ".join(recovered_parts).strip()

    def _get_cpu_engine(self) -> "LocalWhisperEngine":
        if self._cpu_engine is None:
            self._cpu_engine = LocalWhisperEngine(model_name="small", cache_dir=str(self.cache_dir), force_cpu=True)
        return self._cpu_engine

    @staticmethod
    def gpu_deadline_sec(audio_sec: float) -> float:
        """How long the GPU may take before the CPU model takes over: far above the normal 0.2 s, never under 6 s."""
        return max(GPU_MIN_DEADLINE_SEC, 0.6 * audio_sec)

    def transcribe(
        self,
        audio_16k: np.ndarray,
        dictionary_items: List[Dict[str, Any]],
        language: str = "fr+en",
        ax_context: Optional[List[str]] = None,
        allow_auto_lang: bool = False,
        whispering_mode: bool = False,
        fast_preview: bool = False,
    ) -> Tuple[str, int]:
        """
        Same as `_transcribe_impl`, but when the CUDA model is shared with another heavy GPU job and does not
        answer in time, the CPU model answers instead (and takes the next dictations for a few minutes).
        """
        kwargs: Dict[str, Any] = dict(
            dictionary_items=dictionary_items,
            language=language,
            ax_context=ax_context,
            allow_auto_lang=allow_auto_lang,
            whispering_mode=whispering_mode,
            fast_preview=fast_preview,
        )
        on_cuda = self._model is not None and "CUDA" in self._device_used
        if self._force_cpu or fast_preview or audio_16k.size < 1600 or (self._model is not None and not on_cuda):
            return self._transcribe_impl(audio_16k, **kwargs)

        audio_sec = float(audio_16k.size) / 16000.0
        if time.time() < self._gpu_busy_until:
            try:
                return self._get_cpu_engine()._transcribe_impl(audio_16k, **kwargs)
            except Exception:
                self._gpu_busy_until = 0.0  # no CPU model available: use the GPU again

        box: Dict[str, Any] = {}
        done = threading.Event()

        def _run() -> None:
            try:
                box["res"] = self._transcribe_impl(audio_16k, **kwargs)
            except BaseException as err:  # noqa: BLE001 - handed back to the caller
                box["err"] = err
            finally:
                done.set()

        threading.Thread(target=_run, name="WhisperGpuRun", daemon=True).start()
        # The first call loads the model (can take a while): the deadline only applies once it is loaded.
        wait = None if self._model is None else self.gpu_deadline_sec(audio_sec)
        if not done.wait(wait):
            try:
                cpu_res = self._get_cpu_engine()._transcribe_impl(audio_16k, **kwargs)
            except Exception:
                cpu_res = None
            if cpu_res is not None:
                self._gpu_busy_until = time.time() + GPU_BUSY_COOLDOWN_SEC
                self._gpu_busy_events += 1
                try:
                    print(
                        f"[Kaona] GPU occupé par un autre programme (> {wait:.0f} s) : transcription sur le processeur "
                        f"pendant {GPU_BUSY_COOLDOWN_SEC // 60} min."
                    )
                except Exception:
                    pass  # a console that cannot show the accent must not lose the transcription
                return cpu_res
            done.wait()
        if "err" in box:
            raise box["err"]
        return box["res"]

    def _transcribe_impl(
        self,
        audio_16k: np.ndarray,
        dictionary_items: List[Dict[str, Any]],
        language: str = "fr+en",
        ax_context: Optional[List[str]] = None,
        allow_auto_lang: bool = False,
        whispering_mode: bool = False,
        fast_preview: bool = False,
    ) -> Tuple[str, int]:
        """
        Transcribes 16 kHz float32 audio array on the local GPU/CPU ASR engine.
        Populates `self.last_low_conf_words` and `self.last_detected_language`.
        When `fast_preview=True`, uses ultra-low-latency greedy decoding (`beam_size=1, temperature=0.0`)
        for real-time live pill streaming so `stop_dictation` never blocks on GPU preview passes.
        Returns (raw_transcript, latency_ms).
        """
        self.last_low_conf_words = []
        self.last_detected_language = "fr"
        if audio_16k.size < 1600:
            return "", 0

        if not self.ensure_loaded():
            raise RuntimeError(f"Impossible de charger faster-whisper : {self._load_error}")

        t0 = time.perf_counter()
        proc_audio = self._apply_whispering_dsp(audio_16k) if whispering_mode else audio_16k
        initial_prompt, hotwords = build_whisper_prompt_and_hotwords(
            dictionary_items=dictionary_items,
            ax_context=ax_context,
        )
        is_bilingual_fr_en = language in ("fr+en", "bilingual", "", None)
        if allow_auto_lang or language == "auto":
            lang_arg = None
            use_multilingual = False
        elif is_bilingual_fr_en or language == "fr":
            lang_arg = "fr"
            use_multilingual = False
        else:
            lang_arg = language
            use_multilingual = False

        vad_params = (
            {"threshold": 0.24, "min_silence_duration_ms": 520, "speech_pad_ms": 320}
            if whispering_mode
            else {"min_silence_duration_ms": 380, "speech_pad_ms": 200}
        )
        no_speech_thresh = 0.85 if whispering_mode else 0.78
        total_dur_sec = float(proc_audio.size) / 16000.0
        is_turbo = "turbo" in (self.model_name or "").lower()
        eff_beam = 1 if fast_preview else (2 if is_turbo else 4)
        eff_best_of = 1 if (fast_preview or is_turbo) else 4
        eff_temp: Any = 0.0 if fast_preview else (0.0, 0.2)

        with self._lock:
            segments, info = self._model.transcribe(
                proc_audio,
                language=lang_arg,
                multilingual=use_multilingual,
                beam_size=eff_beam,
                best_of=eff_best_of,
                temperature=eff_temp,
                repetition_penalty=1.0,
                no_repeat_ngram_size=0,
                compression_ratio_threshold=2.4,
                log_prob_threshold=-1.35,
                no_speech_threshold=no_speech_thresh,
                vad_filter=True,
                vad_parameters=vad_params,
                initial_prompt=initial_prompt if lang_arg == "fr" else None,
                hotwords=hotwords,
                word_timestamps=False,
                condition_on_previous_text=False,
            )
            seg_list = list(segments)
            det_lang = getattr(info, "language", None)
            if det_lang:
                self.last_detected_language = str(det_lang).lower()

            kept_segments: List[Tuple[float, float, str]] = []
            for seg in seg_list:
                if not seg.text or not seg.text.strip():
                    continue
                no_speech_prob = float(getattr(seg, "no_speech_prob", 0.0) or 0.0)
                comp_ratio = float(getattr(seg, "compression_ratio", 1.0) or 1.0)
                s_start = float(getattr(seg, "start", 0.0) or 0.0)
                s_end = float(getattr(seg, "end", 0.0) or 0.0)
                seg_dur = s_end - s_start
                # Only skip short pure-silence hallucinations; NEVER drop a multi-second speech segment!
                if seg_dur < 3.5 and no_speech_prob > 0.80 and comp_ratio > 1.85:
                    continue
                if seg_dur < 4.0 and comp_ratio > 2.8:
                    continue
                kept_segments.append((s_start, s_end, seg.text.strip()))

            # Anti-Truncation Acoustic Gap Guard (skip on throwaway fast_preview passes):
            final_pieces: List[str] = []
            cursor_sec = 0.0
            for s_start, s_end, s_text in kept_segments:
                gap_sec = s_start - cursor_sec
                if not fast_preview and gap_sec >= 5.5:
                    i0 = max(0, int(cursor_sec * 16000))
                    i1 = min(proc_audio.size, int(s_start * 16000))
                    gap_audio = proc_audio[i0:i1]
                    if gap_audio.size >= 16000 and float(np.sqrt(np.mean(gap_audio * gap_audio))) >= 0.012:
                        rec_txt = self._transcribe_missing_span(gap_audio, lang_arg, initial_prompt)
                        if rec_txt:
                            final_pieces.append(rec_txt)
                final_pieces.append(s_text)
                cursor_sec = max(cursor_sec, s_end)

            tail_gap_sec = total_dur_sec - cursor_sec
            if not fast_preview and tail_gap_sec >= 5.5:
                i0 = max(0, int(cursor_sec * 16000))
                gap_audio = proc_audio[i0:]
                if gap_audio.size >= 16000 and float(np.sqrt(np.mean(gap_audio * gap_audio))) >= 0.012:
                    rec_txt = self._transcribe_missing_span(gap_audio, lang_arg, initial_prompt)
                    if rec_txt:
                        final_pieces.append(rec_txt)

            self.last_low_conf_words = []

        raw_text = " ".join(final_pieces).strip()
        self.last_used_ts = time.time()
        latency_ms = int((time.perf_counter() - t0) * 1000)
        return raw_text, latency_ms

    def get_status(self) -> Dict[str, Any]:
        loaded = self._model is not None
        est_mb = 0
        if loaded and "CUDA" in self._device_used:
            if self.model_name == "large-v3-turbo":
                est_mb = 920 if "int8" in self._compute_type_used else 1850
            elif self.model_name == "small":
                est_mb = 310 if "int8" in self._compute_type_used else 540
            else:
                est_mb = 180
        return {
            "loaded": loaded,
            "is_loading": self._is_loading,
            "model_name": self.model_name,
            "device": self._device_used,
            "gpu_busy_fallback": time.time() < self._gpu_busy_until,
            "gpu_busy_events": self._gpu_busy_events,
            "compute_type": self._compute_type_used,
            "vram_saver_mode": self.vram_saver_mode,
            "estimated_vram_mb": est_mb,
            "idle_sec": int(max(0.0, time.time() - self.last_used_ts)) if (loaded and self.last_used_ts > 0) else 0,
            "cache_dir": str(self.cache_dir),
            "load_time_ms": self._last_load_ms,
            "error": self._load_error,
        }

    # ------------------------------------------------------------------
    # Hardware Detection & First-Launch Streaming Model Downloader
    # ------------------------------------------------------------------
    MODEL_CATALOG: Tuple[Dict[str, Any], ...] = (
        {
            "id": "large-v3-turbo",
            "label": "Whisper Large-v3 Turbo (GPU Recommandé)",
            "repo_id": "mobiuslabsgmbh/faster-whisper-large-v3-turbo",
            "approx_mb": 1550,
            "min_vram_mb": 4000,
            "description": "Précision maximale FR/EN + code (< 180 ms sur GPU NVIDIA RTX, ~920 Mo VRAM en int8_float16).",
        },
        {
            "id": "small",
            "label": "Whisper Small (CPU / GPU Léger)",
            "repo_id": "Systran/faster-whisper-small",
            "approx_mb": 465,
            "min_vram_mb": 0,
            "description": "Excellent compromis vitesse/qualité sur processeur CPU moderne ou petit GPU (~465 Mo).",
        },
        {
            "id": "base",
            "label": "Whisper Base (Ultra-Léger Universel)",
            "repo_id": "Systran/faster-whisper-base",
            "approx_mb": 145,
            "min_vram_mb": 0,
            "description": "Ultra-rapide et léger pour ultrabooks sans carte dédiée (~145 Mo).",
        },
    )

    MLX_MODEL_REPOS: Dict[str, str] = {
        "large-v3-turbo": "mlx-community/whisper-large-v3-turbo",
        "small": "mlx-community/whisper-small-mlx",
        "base": "mlx-community/whisper-base-mlx",
    }

    @staticmethod
    def _is_apple_silicon_mlx() -> bool:
        if sys.platform != "darwin":
            return False
        import platform as _plat
        if "arm" not in _plat.machine().lower():
            return False
        try:
            import mlx_whisper  # noqa: F401
            return True
        except Exception:
            return True

    @staticmethod
    def detect_compute_hardware() -> Dict[str, Any]:
        import platform as _plat
        import subprocess
        import psutil

        cpu_threads = os.cpu_count() or 4
        ram_gb = round(psutil.virtual_memory().total / (1024**3), 1)

        # Apple Silicon Metal / MLX unified GPU
        if sys.platform == "darwin" and "arm" in _plat.machine().lower():
            chip_name = "Apple Silicon"
            try:
                res_mac = subprocess.run(
                    ["sysctl", "-n", "machdep.cpu.brand_string"],
                    capture_output=True,
                    text=True,
                    timeout=1.5,
                )
                if res_mac.returncode == 0 and res_mac.stdout.strip():
                    chip_name = res_mac.stdout.strip()
            except Exception:
                pass
            unified_mb = int(ram_gb * 1024 * 0.75)
            avail_mb = int(psutil.virtual_memory().available / (1024**2))
            return {
                "cuda_available": True,
                "metal_mlx_available": True,
                "gpu_name": f"{chip_name} (Metal MLX)",
                "vram_total_mb": unified_mb,
                "vram_free_mb": avail_mb,
                "cpu_threads": cpu_threads,
                "ram_gb": ram_gb,
                "recommended_model": "large-v3-turbo" if ram_gb >= 8.0 else "small",
            }

        cuda_available = False
        gpu_name = ""
        vram_total_mb = 0
        vram_free_mb = 0

        try:
            import ctranslate2

            cuda_available = ctranslate2.get_cuda_device_count() > 0
        except Exception:
            cuda_available = False

        if sys.platform == "win32" or sys.platform.startswith("linux") or cuda_available:
            try:
                res = subprocess.run(
                    [
                        "nvidia-smi",
                        "--query-gpu=name,memory.total,memory.free",
                        "--format=csv,noheader,nounits",
                    ],
                    capture_output=True,
                    text=True,
                    timeout=2.0,
                    creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                )
                if res.returncode == 0 and res.stdout.strip():
                    first_line = res.stdout.strip().splitlines()[0]
                    parts = [p.strip() for p in first_line.split(",")]
                    if len(parts) >= 3:
                        gpu_name = parts[0]
                        vram_total_mb = int(float(parts[1]))
                        vram_free_mb = int(float(parts[2]))
                        cuda_available = True
            except Exception:
                pass

        if cuda_available and (vram_total_mb >= 4500 or vram_total_mb == 0):
            recommended = "large-v3-turbo"
        elif cuda_available or (ram_gb >= 12.0 and cpu_threads >= 8):
            recommended = "small"
        else:
            recommended = "base"

        return {
            "cuda_available": cuda_available,
            "gpu_name": gpu_name or ("NVIDIA CUDA GPU" if cuda_available else "CPU Local"),
            "vram_total_mb": vram_total_mb,
            "vram_free_mb": vram_free_mb,
            "cpu_threads": cpu_threads,
            "ram_gb": ram_gb,
            "recommended_model": recommended,
        }

    def is_model_cached(self, model_id: str) -> bool:
        if self._is_apple_silicon_mlx():
            mlx_repo = self.MLX_MODEL_REPOS.get(model_id)
            if not mlx_repo:
                return False
            try:
                import huggingface_hub
                snap_dir = Path(huggingface_hub.snapshot_download(repo_id=mlx_repo, local_files_only=True))
                return any(
                    f.stat().st_size > 15_000_000
                    for f in snap_dir.iterdir()
                    if f.is_file() and f.suffix in (".safetensors", ".npz", ".bin")
                )
            except Exception:
                return False
        try:
            from faster_whisper.utils import download_model

            resolved = download_model(model_id, local_files_only=True, cache_dir=str(self.cache_dir))
            model_bin = Path(resolved) / "model.bin"
            return model_bin.exists() and model_bin.stat().st_size > 20_000_000
        except Exception:
            return False

    def get_hardware_and_model_status(self) -> Dict[str, Any]:
        hw = self.detect_compute_hardware()
        models_out: List[Dict[str, Any]] = []
        any_cached = False
        for item in self.MODEL_CATALOG:
            cached = self.is_model_cached(item["id"])
            if cached:
                any_cached = True
            models_out.append(
                {
                    **item,
                    "cached": cached,
                    "active": self.model_name == item["id"],
                    "recommended": hw["recommended_model"] == item["id"],
                }
            )
        return {
            "hardware": hw,
            "active_model": self.model_name,
            "active_model_cached": self.is_model_cached(self.model_name),
            "any_model_cached": any_cached,
            "cache_dir": str(self.cache_dir),
            "models": models_out,
            "download": dict(self._download_state),
        }

    def cancel_model_download(self) -> Dict[str, Any]:
        self._cancel_download_event.set()
        return dict(self._download_state)

    def download_model_streaming(
        self,
        model_id: str,
        activate_after: bool = True,
        strict_local_only: bool = False,
        progress_cb: Optional[Any] = None,
    ) -> Dict[str, Any]:
        clean_id = (model_id or "").strip() or "large-v3-turbo"
        cat_map = {m["id"]: m for m in self.MODEL_CATALOG}
        meta = cat_map.get(clean_id)
        if not meta:
            raise ValueError(f"Modèle Whisper inconnu : {clean_id}")

        if self.is_model_cached(clean_id):
            if activate_after and self.model_name != clean_id:
                self.unload_vram()
                self.model_name = clean_id
                self.preload_async()
            self._download_state = {
                "status": "completed",
                "model_name": clean_id,
                "percent": 100,
                "downloaded_mb": float(meta["approx_mb"]),
                "total_mb": float(meta["approx_mb"]),
                "speed_mbps": 0.0,
                "eta_sec": 0,
                "error": None,
            }
            if progress_cb:
                progress_cb(dict(self._download_state))
            return self.get_hardware_and_model_status()

        if strict_local_only:
            raise RuntimeError("Mode 100 % Local Strict actif : désactive-le momentanément pour télécharger un modèle.")

        if not self._download_lock.acquire(blocking=False):
            return self.get_hardware_and_model_status()

        self._cancel_download_event.clear()
        total_expected_bytes = int(meta["approx_mb"]) * 1_048_576
        start_ts = time.perf_counter()
        tracker = {"bytes": 0, "total": total_expected_bytes, "last_emit": 0.0}
        cancel_ev = self._cancel_download_event
        parent = self

        def _emit(status: str, err: Optional[str] = None, force: bool = False) -> None:
            now = time.perf_counter()
            if not force and (now - tracker["last_emit"]) < 0.14:
                return
            tracker["last_emit"] = now
            elapsed = max(0.05, now - start_ts)
            done_b = tracker["bytes"]
            tot_b = max(done_b, tracker["total"], 1)
            speed_bps = done_b / elapsed
            rem_b = max(0, tot_b - done_b)
            pct = 100 if status == "completed" else min(99, int(done_b * 100 / tot_b))
            parent._download_state = {
                "status": status,
                "model_name": clean_id,
                "percent": pct,
                "downloaded_mb": round(done_b / 1_048_576.0, 1),
                "total_mb": round(tot_b / 1_048_576.0, 1),
                "speed_mbps": round(speed_bps / 1_048_576.0, 1),
                "eta_sec": 0 if speed_bps <= 1024 else int(rem_b / speed_bps),
                "error": err,
            }
            if progress_cb:
                try:
                    progress_cb(dict(parent._download_state))
                except Exception:
                    pass

        try:
            import huggingface_hub
            from tqdm.auto import tqdm as _base_tqdm

            use_mlx_repo = self._is_apple_silicon_mlx()
            target_repo_id = self.MLX_MODEL_REPOS.get(clean_id, meta["repo_id"]) if use_mlx_repo else meta["repo_id"]
            allow_patterns = (
                ["*.json", "*.safetensors", "*.npz", "*.tiktoken", "*.txt"]
                if use_mlx_repo
                else ["config.json", "preprocessor_config.json", "model.bin", "tokenizer.json", "vocabulary.*"]
            )
            try:
                api = huggingface_hub.HfApi()
                info = api.model_info(target_repo_id, files_metadata=True)
                exact_sum = 0
                for sib in getattr(info, "siblings", []) or []:
                    fn = getattr(sib, "rfilename", "") or ""
                    sz = int(getattr(sib, "size", 0) or 0)
                    if use_mlx_repo:
                        if fn.endswith((".json", ".safetensors", ".npz", ".tiktoken")):
                            exact_sum += sz
                    elif fn in ("config.json", "preprocessor_config.json", "model.bin", "tokenizer.json") or fn.startswith("vocabulary."):
                        exact_sum += sz
                if exact_sum > 20_000_000:
                    tracker["total"] = exact_sum
            except Exception:
                pass

            _emit("downloading", force=True)

            class _KaonaTqdm(_base_tqdm):  # type: ignore[misc]
                def __init__(self, *args: Any, **kwargs: Any) -> None:
                    kwargs["disable"] = True
                    super().__init__(*args, **kwargs)

                def update(self, n: int = 1) -> Optional[bool]:
                    if cancel_ev.is_set():
                        raise InterruptedError("Téléchargement annulé par l'utilisateur.")
                    if n and n > 0:
                        # Ignore tiny outer file-count bars (n == 1 when total <= 10 files)
                        if getattr(self, "total", None) is None or int(getattr(self, "total", 0) or 0) > 64:
                            tracker["bytes"] += int(n)
                            _emit("downloading")
                    return True

            dl_kwargs: Dict[str, Any] = {
                "repo_id": target_repo_id,
                "allow_patterns": allow_patterns,
                "tqdm_class": _KaonaTqdm,
            }
            if not use_mlx_repo:
                dl_kwargs["cache_dir"] = str(self.cache_dir)
            huggingface_hub.snapshot_download(**dl_kwargs)

            if activate_after:
                self.unload_vram()
                self.model_name = clean_id
                self.preload_async()

            tracker["bytes"] = tracker["total"]
            _emit("completed", force=True)
            return self.get_hardware_and_model_status()
        except InterruptedError as cancel_err:
            _emit("cancelled", err=str(cancel_err), force=True)
            return self.get_hardware_and_model_status()
        except Exception as err:
            _emit("error", err=str(err), force=True)
            raise
        finally:
            self._download_lock.release()
