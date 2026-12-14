"""Whisper large-v3-turbo on the Apple GPU (MLX) behind the faster-whisper interface that
engine/brain/asr_whisper.py expects (`model.transcribe(...) -> (segments, info)`).
Measured on an M3 Pro: about 0.6 s for 6 s of speech (CPU faster-whisper: about 4 s)."""

import threading
import time
from types import SimpleNamespace
from typing import Any, Iterable, Tuple

import numpy as np

MLX_REPO = "mlx-community/whisper-large-v3-turbo"
MLX_REPOS = {
    "large-v3-turbo": "mlx-community/whisper-large-v3-turbo",
    "small": "mlx-community/whisper-small-mlx",
    "base": "mlx-community/whisper-base-mlx",
}

_ORIG_FASTER_WHISPER_ENSURE_LOADED = None


class MlxWhisperModel:
    def __init__(self, repo: str = MLX_REPO):
        import mlx_whisper  # noqa: F401  (fails early if MLX is missing)

        self.repo = repo
        self._lock = threading.Lock()

    def transcribe(self, audio: Any, **kw: Any) -> Tuple[Iterable[Any], Any]:
        import mlx_whisper

        temperature = kw.get("temperature", 0.0)
        if isinstance(temperature, list):
            temperature = tuple(temperature)
        args = dict(
            path_or_hf_repo=self.repo,
            language=kw.get("language"),
            initial_prompt=kw.get("initial_prompt"),
            temperature=temperature,
            condition_on_previous_text=bool(kw.get("condition_on_previous_text", False)),
            verbose=None,
        )
        for src, dst in (
            ("compression_ratio_threshold", "compression_ratio_threshold"),
            ("log_prob_threshold", "logprob_threshold"),
            ("no_speech_threshold", "no_speech_threshold"),
        ):
            if kw.get(src) is not None:
                args[dst] = kw[src]
        audio = np.asarray(audio, dtype=np.float32)
        rms = float(np.sqrt(np.mean(audio * audio))) if audio.size > 0 else 0.0
        if audio.size == 0 or rms < 0.0012:
            info = SimpleNamespace(
                language=kw.get("language") or "fr",
                language_probability=1.0,
                duration=float(audio.size) / 16000.0,
            )
            return iter([]), info
        with self._lock:
            result = mlx_whisper.transcribe(audio, **args)
        segments = [
            SimpleNamespace(
                text=s.get("text", ""),
                start=float(s.get("start", 0.0)),
                end=float(s.get("end", 0.0)),
                no_speech_prob=float(s.get("no_speech_prob", 0.0)),
                compression_ratio=float(s.get("compression_ratio", 1.0)),
                avg_logprob=float(s.get("avg_logprob", 0.0)),
            )
            for s in result.get("segments", [])
        ]
        info = SimpleNamespace(
            language=result.get("language") or kw.get("language") or "fr",
            language_probability=1.0,
            duration=float(audio.size) / 16000.0,
        )
        return iter(segments), info


def ensure_loaded(self) -> bool:
    """Replaces LocalWhisperEngine.ensure_loaded on macOS (Apple Silicon Metal MLX)."""
    with self._lock:
        if self._model is not None:
            self.last_used_ts = time.time()
            return True
        self._is_loading = True
        self._load_error = None
        requested_name = getattr(self, "model_name", None) or "large-v3-turbo"
    t0 = time.perf_counter()
    try:
        repo = MLX_REPOS.get(requested_name, MLX_REPO)
        model = MlxWhisperModel(repo=repo)
        # Downloads the model the first time, then warms the GPU kernels.
        segs, _ = model.transcribe(np.zeros(6400, dtype=np.float32), language="fr")
        list(segs)
        with self._lock:
            self._model = model
            self.model_name = requested_name if requested_name in MLX_REPOS else "large-v3-turbo"
            self._device_used = "Apple GPU (MLX)"
            self._compute_type_used = "float16"
            self._last_load_ms = int((time.perf_counter() - t0) * 1000)
            self.last_used_ts = time.time()
            self._is_loading = False
        return True
    except Exception as e:
        with self._lock:
            self._load_error = str(e)
            self._is_loading = False
        # Automatic CPU Int8 fallback via faster-whisper (e.g. Intel Mac or missing Metal MLX runtime)
        if callable(_ORIG_FASTER_WHISPER_ENSURE_LOADED):
            try:
                return bool(_ORIG_FASTER_WHISPER_ENSURE_LOADED(self))
            except Exception:
                pass
        return False
