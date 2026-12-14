import threading
import time
from math import gcd
from typing import Any, Dict, List, Optional, Tuple

import numpy as np
from scipy.signal import resample_poly

try:
    import pyaudiowpatch as pyaudio
    HAS_PYAUDIOWPATCH = True
except ImportError:
    pyaudio = None
    HAS_PYAUDIOWPATCH = False

TARGET_SR = 16000


def list_wasapi_loopback_devices() -> List[Dict[str, Any]]:
    """Lists all available Windows WASAPI Loopback output capture devices."""
    if not HAS_PYAUDIOWPATCH:
        return []
    devices: List[Dict[str, Any]] = []
    p = None
    try:
        p = pyaudio.PyAudio()
        default_lb = None
        try:
            default_lb = p.get_default_wasapi_loopback()
        except Exception:
            default_lb = None
        default_idx = default_lb.get("index") if default_lb else None

        for lb in p.get_loopback_device_info_generator():
            devices.append(
                {
                    "index": int(lb.get("index", -1)),
                    "name": str(lb.get("name", "WASAPI Loopback")),
                    "default_samplerate": int(lb.get("defaultSampleRate", 48000)),
                    "channels": int(lb.get("maxInputChannels", 2)),
                    "is_default": bool(lb.get("index") == default_idx),
                }
            )
    except Exception:
        pass
    finally:
        if p is not None:
            try:
                p.terminate()
            except Exception:
                pass
    return devices


class SystemLoopbackRecorder:
    """
    Captures Windows system audio output (Headphones / Speakers via WASAPI Loopback)
    in parallel with the user's microphone during Conference Mode.
    Because Windows WASAPI Loopback pauses callbacks when no app is playing audio,
    this recorder automatically inserts zero-padding for silent intervals so the
    16kHz loopback stream stays 100% time-aligned with the microphone stream.
    """

    def __init__(self, preferred_loopback_substring: str = "") -> None:
        self.preferred_loopback_substring = preferred_loopback_substring
        self._lock = threading.Lock()
        self.is_recording: bool = False
        self.active_device_name: str = "Auto (Sortie Windows par défaut)"
        self.native_sr: int = 48000
        self.native_channels: int = 2
        self._recorded_chunks_16k: List[np.ndarray] = []
        self._total_samples_16k: int = 0
        self._drained_sample_cursor: int = 0
        self._last_tail_16k: Optional[np.ndarray] = None
        self._last_tail_start_sec: float = 0.0
        self._start_perf: float = 0.0
        self._thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()
        self._ready_event = threading.Event()
        self.last_rms: float = 0.0

    def _select_loopback_device(self, p: "pyaudio.PyAudio") -> Optional[Dict[str, Any]]:
        pref = (self.preferred_loopback_substring or "").strip().lower()
        if pref and pref != "auto":
            try:
                for lb in p.get_loopback_device_info_generator():
                    if pref in str(lb.get("name", "")).lower():
                        return lb
            except Exception:
                pass
        try:
            return p.get_default_wasapi_loopback()
        except Exception:
            try:
                for lb in p.get_loopback_device_info_generator():
                    return lb
            except Exception:
                return None

    def _resample_to_16k(self, mono_float: np.ndarray, orig_sr: int) -> np.ndarray:
        if orig_sr == TARGET_SR or mono_float.size == 0:
            return mono_float.astype(np.float32)
        g = gcd(orig_sr, TARGET_SR)
        up = TARGET_SR // g
        down = orig_sr // g
        resampled = resample_poly(mono_float, up, down)
        return resampled.astype(np.float32)

    def start_recording(self) -> Dict[str, Any]:
        if not HAS_PYAUDIOWPATCH:
            return {"started": False, "reason": "PyAudioWPatch non disponible"}
        self.stop_recording()
        with self._lock:
            self._recorded_chunks_16k = []
            self._total_samples_16k = 0
            self._drained_sample_cursor = 0
            self._last_tail_16k = None
            self._last_tail_start_sec = 0.0
            self._start_perf = time.perf_counter()
            self.is_recording = True
            self.last_rms = 0.0
        self._stop_event.clear()
        self._ready_event.clear()
        self._thread = threading.Thread(target=self._capture_loop, daemon=True)
        self._thread.start()
        self._ready_event.wait(timeout=0.45)
        return {
            "started": self.is_recording,
            "device_name": self.active_device_name,
            "sample_rate": self.native_sr,
        }

    def _pad_silence_up_to_now_locked(self, reserve_samples: int = 0) -> None:
        if not self.is_recording or self._start_perf <= 0:
            return
        elapsed = max(0.0, time.perf_counter() - self._start_perf)
        target_samples = max(0, int(elapsed * TARGET_SR) - reserve_samples)
        gap = target_samples - self._total_samples_16k
        if gap >= int(0.06 * TARGET_SR):  # > 60ms of WASAPI silence gap
            gap = min(gap, 60 * TARGET_SR)
            silence = np.zeros(gap, dtype=np.float32)
            self._recorded_chunks_16k.append(silence)
            self._total_samples_16k += gap

    def _capture_loop(self) -> None:
        p = None
        stream = None
        try:
            p = pyaudio.PyAudio()
            dev = self._select_loopback_device(p)
            if not dev:
                with self._lock:
                    self.is_recording = False
                    self.active_device_name = "Aucune sortie WASAPI Loopback"
                self._ready_event.set()
                return

            self.active_device_name = str(dev.get("name", "WASAPI Loopback"))
            self.native_sr = int(dev.get("defaultSampleRate", 48000))
            self.native_channels = max(1, int(dev.get("maxInputChannels", 2)))
            frames_per_buffer = max(512, int(self.native_sr * 0.05))  # 50ms blocks

            def _callback(in_data: bytes, frame_count: int, time_info: Any, status: int) -> Tuple[None, int]:
                if self._stop_event.is_set() or not self.is_recording:
                    return (None, pyaudio.paComplete)
                try:
                    pcm = np.frombuffer(in_data, dtype=np.float32)
                    if self.native_channels > 1 and pcm.size >= self.native_channels:
                        pcm = pcm.reshape(-1, self.native_channels).mean(axis=1)
                    else:
                        pcm = pcm.copy()
                    rms = float(np.sqrt(np.mean(np.square(pcm)))) if pcm.size > 0 else 0.0
                    self.last_rms = rms
                    chunk_16k = self._resample_to_16k(pcm, self.native_sr)
                    with self._lock:
                        if self.is_recording and chunk_16k.size > 0:
                            self._pad_silence_up_to_now_locked(reserve_samples=chunk_16k.size)
                            self._recorded_chunks_16k.append(chunk_16k)
                            self._total_samples_16k += chunk_16k.size
                except Exception:
                    pass
                return (None, pyaudio.paContinue)

            stream = p.open(
                format=pyaudio.paFloat32,
                channels=self.native_channels,
                rate=self.native_sr,
                frames_per_buffer=frames_per_buffer,
                input=True,
                input_device_index=int(dev["index"]),
                stream_callback=_callback,
            )
            stream.start_stream()
            self._ready_event.set()
            while not self._stop_event.is_set() and self.is_recording:
                time.sleep(0.1)
        except Exception as e:
            with self._lock:
                self.active_device_name = f"Erreur Loopback: {e}"
            self._ready_event.set()
        finally:
            if stream is not None:
                try:
                    stream.stop_stream()
                    stream.close()
                except Exception:
                    pass
            if p is not None:
                try:
                    p.terminate()
                except Exception:
                    pass

    def pop_completed_speech_segment(
        self,
        min_chunk_sec: float = 4.2,
        max_chunk_sec: float = 10.5,
    ) -> Optional[Tuple[np.ndarray, float, float]]:
        """
        Slices off a completed speech segment from the system loopback track when remote
        participants speak on headphones/speakers.
        If the window is silent, advances the cursor so silent gaps are skipped with 0 GPU cost.
        Returns `(speech_16k, start_sec, end_sec)` or `None`.
        """
        with self._lock:
            if not self.is_recording:
                return None
            self._pad_silence_up_to_now_locked(reserve_samples=0)
            avail = self._total_samples_16k - self._drained_sample_cursor
            if avail < int(min_chunk_sec * TARGET_SR):
                return None
            if not self._recorded_chunks_16k:
                return None
            full_track = np.concatenate(self._recorded_chunks_16k).astype(np.float32)
            candidate = full_track[self._drained_sample_cursor :]
            start_sample = self._drained_sample_cursor

        if candidate.size < int(min_chunk_sec * TARGET_SR):
            return None

        peak = float(np.max(np.abs(candidate))) if candidate.size > 0 else 0.0
        rms = float(np.sqrt(np.mean(candidate * candidate))) if candidate.size > 0 else 0.0

        # If the entire window is silent (no remote audio playing), skip ahead leaving 0.3s tail
        if peak < 0.006 or rms < 0.0012:
            with self._lock:
                self._drained_sample_cursor = max(
                    self._drained_sample_cursor,
                    full_track.size - int(0.3 * TARGET_SR),
                )
            return None

        avail_sec = float(candidate.size) / float(TARGET_SR)
        tail_400ms = candidate[-int(0.35 * TARGET_SR) :]
        tail_rms = float(np.sqrt(np.mean(tail_400ms * tail_400ms))) if tail_400ms.size > 0 else 0.0

        # Emit when the remote speaker pauses (tail_rms < 0.0022) or once max_chunk_sec is reached
        if tail_rms >= 0.0022 and avail_sec < max_chunk_sec:
            return None

        with self._lock:
            self._drained_sample_cursor = int(full_track.size)

        # Trim leading/trailing silence inside candidate for accurate start_sec / end_sec
        abs_c = np.abs(candidate)
        active_idx = np.where(abs_c >= 0.004)[0]
        if active_idx.size > 0:
            i0 = max(0, int(active_idx[0]) - int(0.15 * TARGET_SR))
            i1 = min(int(candidate.size), int(active_idx[-1]) + int(0.2 * TARGET_SR))
            speech_slice = candidate[i0:i1].copy()
            start_sec = round((start_sample + i0) / float(TARGET_SR), 1)
            end_sec = round((start_sample + i1) / float(TARGET_SR), 1)
        else:
            speech_slice = candidate.copy()
            start_sec = round(start_sample / float(TARGET_SR), 1)
            end_sec = round(full_track.size / float(TARGET_SR), 1)

        if 0.002 < peak < 0.35:
            gain = min(40.0, 0.65 / peak)
            speech_slice = np.clip(speech_slice * gain, -0.98, 0.98)

        return speech_slice, start_sec, max(round(start_sec + 0.5, 1), end_sec)

    def get_last_tail_16k(self) -> Tuple[Optional[np.ndarray], float]:
        return self._last_tail_16k, self._last_tail_start_sec

    def drain_new_chunks_16k(self) -> Tuple[np.ndarray, float]:
        """
        Drains newly recorded system loopback audio since the last drain call,
        keeping the full buffer intact for the final mixed conference WAV.
        """
        with self._lock:
            self._pad_silence_up_to_now_locked(reserve_samples=0)
            if not self._recorded_chunks_16k:
                return np.zeros(0, dtype=np.float32), 0.0
            full_track = np.concatenate(self._recorded_chunks_16k).astype(np.float32)
            if full_track.size <= self._drained_sample_cursor:
                return np.zeros(0, dtype=np.float32), 0.0
            new_slice = full_track[self._drained_sample_cursor :].copy()
            self._drained_sample_cursor = int(full_track.size)

        dur = float(new_slice.size) / float(TARGET_SR)
        return new_slice, dur

    def stop_recording(self) -> Tuple[np.ndarray, float]:
        """
        Stops loopback capture and returns the entire time-aligned 16kHz system audio track.
        Also saves any unstreamed speech tail in `self._last_tail_16k`.
        """
        with self._lock:
            if self.is_recording:
                self._pad_silence_up_to_now_locked(reserve_samples=0)
            self.is_recording = False
            chunks = list(self._recorded_chunks_16k)
            drained_cursor = self._drained_sample_cursor
            self._recorded_chunks_16k = []
            self._total_samples_16k = 0
            self._drained_sample_cursor = 0
        self._stop_event.set()

        if self._thread and self._thread.is_alive():
            try:
                self._thread.join(timeout=0.6)
            except Exception:
                pass
        self._thread = None

        if not chunks:
            self._last_tail_16k = None
            self._last_tail_start_sec = 0.0
            return np.zeros(0, dtype=np.float32), 0.0

        full_audio = np.concatenate(chunks).astype(np.float32)
        if full_audio.size > drained_cursor:
            tail = full_audio[drained_cursor:].copy()
            peak = float(np.max(np.abs(tail))) if tail.size > 0 else 0.0
            if peak >= 0.006:
                if peak < 0.35:
                    tail = np.clip(tail * min(40.0, 0.65 / peak), -0.98, 0.98)
                self._last_tail_16k = tail
                self._last_tail_start_sec = round(drained_cursor / float(TARGET_SR), 1)
            else:
                self._last_tail_16k = None
                self._last_tail_start_sec = 0.0
        else:
            self._last_tail_16k = None
            self._last_tail_start_sec = 0.0

        dur = float(full_audio.size) / float(TARGET_SR)
        return full_audio, dur

    def get_status(self) -> Dict[str, Any]:
        return {
            "available": HAS_PYAUDIOWPATCH,
            "is_recording": self.is_recording,
            "active_device": self.active_device_name,
            "sample_rate": self.native_sr,
            "last_rms": round(self.last_rms, 4),
            "devices": list_wasapi_loopback_devices(),
        }
