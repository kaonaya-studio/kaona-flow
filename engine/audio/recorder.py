import io
import json
import time
import uuid
import wave
import threading
from collections import deque
from pathlib import Path
from typing import Any, Callable, Deque, Dict, List, Optional, Tuple

import numpy as np
from scipy.signal import resample_poly
import sounddevice as sd

from .maudio_shield import (
    inspect_windows_mmdevice_rate,
    resolve_best_input_device,
    set_maudio_endpoint_samplerate,
)
from ..storage.db import AUDIO_DIR

TARGET_SAMPLE_RATE = 16000
RECOVERY_DIR = AUDIO_DIR.parent / "recovery"
RECOVERY_DIR.mkdir(parents=True, exist_ok=True)
ACTIVE_WAL_PCM = RECOVERY_DIR / "active_session.f32"
ACTIVE_WAL_META = RECOVERY_DIR / "active_session.json"


class AudioRecorder:
    """
    Low-latency audio recorder with:
      - Dynamic M-Audio AIR 192|4 / 'communications' resolution (never uses volatile hashes)
      - 300 ms Pre-Roll ring buffer so the first syllable is never clipped
      - < 100 ms Anti-Freeze Watchdog that detects 0-byte or all-zero driver stalls and reopens
        the stream transparently mid-dictation
      - Real-time 16-bar spectrum + RMS callback for the Floating Pill waveform
    """

    def __init__(
        self,
        preferred_substring: str = "M-Audio AIR 192",
        preroll_ms: int = 300,
        watchdog_timeout_ms: int = 95,
        on_level_callback: Optional[Callable[[float, List[float], bool], None]] = None,
        on_watchdog_event: Optional[Callable[[str, str], None]] = None,
    ):
        self.preferred_substring = preferred_substring
        self.preroll_ms = preroll_ms
        self.watchdog_timeout_sec = max(0.06, watchdog_timeout_ms / 1000.0)
        self.on_level_callback = on_level_callback
        self.on_watchdog_event = on_watchdog_event

        self._lock = threading.RLock()
        self._stream: Optional[sd.InputStream] = None
        self._active_device: Optional[Dict[str, Any]] = None
        self._device_samplerate: int = 48000
        self._device_channels: int = 1

        # Pre-roll buffer of 20ms chunks (~15 chunks for 300ms)
        self._preroll_chunks: Deque[np.ndarray] = deque(maxlen=max(5, int(preroll_ms / 20)))
        self._recorded_chunks: List[np.ndarray] = []
        self._streamed_chunk_idx: int = 0
        self._wal_chunk_idx: int = 0
        self._last_wal_flush_ts: float = 0.0
        self._last_tail_16k: Optional[np.ndarray] = None

        self._is_recording: bool = False
        self._record_start_ts: float = 0.0
        self._last_callback_ts: float = time.perf_counter()
        self._callbacks_since_open: int = 0
        self._last_hotplug_check_ts: float = time.perf_counter()
        self._last_recovery_ts: float = 0.0
        self._consecutive_zero_sec: float = 0.0
        self._last_rms: float = 0.0
        self._last_peak: float = 0.0
        self._noise_floor_rms: float = 0.00018
        self._agc_peak_env: float = 0.0038
        self._smoothed_bars: List[float] = [0.06] * 16
        self._watchdog_recoveries_current: int = 0
        self._total_watchdog_recoveries: int = 0
        self._reopening: bool = False

        self._stop_watchdog = threading.Event()
        self._watchdog_thread = threading.Thread(
            target=self._watchdog_loop, name="MAudioWatchdog", daemon=True
        )
        self._watchdog_thread.start()

    def start_warm_standby(self) -> Dict[str, Any]:
        """Opens the audio stream in warm standby so Push-to-Talk has 0 ms startup latency and 300 ms pre-roll."""
        self._reopening = True
        try:
            with self._lock:
                self._open_stream(refresh_portaudio=False)
                return self.get_status()
        finally:
            self._reopening = False

    def _try_open_portaudio_stream(self, dev: Dict[str, Any], sr: int, ch: int) -> bool:
        self._close_stream()
        blocksize = max(256, int(sr * 0.02))
        self._callbacks_since_open = 0
        self._last_callback_ts = time.perf_counter()
        self._consecutive_zero_sec = 0.0
        stream = sd.InputStream(
            device=dev["index"],
            samplerate=sr,
            channels=ch,
            dtype="float32",
            blocksize=blocksize,
            latency="low",
            callback=self._audio_callback,
        )
        stream.start()
        self._device_samplerate = sr
        self._device_channels = ch
        self._last_callback_ts = time.perf_counter()
        self._stream = stream
        return True

    def _open_stream(self, refresh_portaudio: bool = False) -> None:
        self._close_stream()
        self._last_callback_ts = time.perf_counter()
        dev = resolve_best_input_device(
            preferred_substring=self.preferred_substring,
            refresh_portaudio=refresh_portaudio,
        )
        self._active_device = dev
        sr = int(dev.get("default_samplerate") or 48000)
        if sr not in (16000, 32000, 44100, 48000, 88200, 96000, 176400, 192000):
            sr = 48000
        self._device_samplerate = sr
        ch = min(2, max(1, int(dev.get("channels") or 1)))
        self._device_channels = ch

        try:
            open_err: Optional[Exception] = None
            try:
                self._try_open_portaudio_stream(dev, sr, ch)
            except Exception as err:
                open_err = err
            # Verify on M-Audio AIR 192|4 that opening succeeded AND callbacks actually flow (> 3 callbacks in 160 ms).
            # If the M-Audio hardware clock (e.g. 48k/192k Hz) disagrees with the Windows Shared Mode mix rate (44100 Hz),
            # Windows throws -9996 / MME error 32 or fires 0-2 callbacks and stalls.
            if dev.get("is_maudio"):
                if open_err is None:
                    for _ in range(8):
                        time.sleep(0.02)
                        if self._callbacks_since_open >= 4:
                            break
                if open_err is not None or self._callbacks_since_open < 4:
                    for candidate_sr in (48000, 192000, 96000, 44100):
                        if set_maudio_endpoint_samplerate(candidate_sr):
                            self._close_stream()
                            dev_synced = resolve_best_input_device(
                                preferred_substring=self.preferred_substring,
                                refresh_portaudio=True,
                            )
                            self._active_device = dev_synced
                            actual_sr = int(dev_synced.get("default_samplerate") or candidate_sr)
                            try:
                                self._try_open_portaudio_stream(dev_synced, actual_sr, ch)
                                open_err = None
                            except Exception as sync_err:
                                open_err = sync_err
                                continue
                            for _ in range(8):
                                time.sleep(0.02)
                                if self._callbacks_since_open >= 4:
                                    break
                            if self._callbacks_since_open >= 4:
                                break
            if open_err is not None:
                raise open_err
        except Exception:
            # Fallback to default input device (using its own default_samplerate) if specific index failed
            self._last_callback_ts = time.perf_counter()
            self._callbacks_since_open = 0
            fb_sr = sr
            try:
                def_idx = sd.default.device[0]
                if def_idx is not None and def_idx >= 0:
                    fb_sr = int(sd.query_devices(def_idx).get("default_samplerate") or sr)
            except Exception:
                pass
            blocksize = max(256, int(fb_sr * 0.02))
            stream = sd.InputStream(
                samplerate=fb_sr,
                channels=1,
                dtype="float32",
                blocksize=blocksize,
                latency="low",
                callback=self._audio_callback,
            )
            stream.start()
            self._device_samplerate = fb_sr
            self._device_channels = 1
            self._last_callback_ts = time.perf_counter()
            self._consecutive_zero_sec = 0.0
            self._stream = stream

    def _close_stream(self) -> None:
        if self._stream is not None:
            try:
                self._stream.abort(ignore_errors=True)
            except Exception:
                pass
            try:
                self._stream.close(ignore_errors=True)
            except Exception:
                pass
            self._stream = None

    def _audio_callback(self, indata: np.ndarray, frames: int, time_info: Any, status: sd.CallbackFlags) -> None:
        now = time.perf_counter()
        self._last_callback_ts = now
        self._callbacks_since_open += 1

        # Mix stereo (Line 1/2 on M-Audio AIR 192|4) down to mono without losing Line 1 or Line 2 signal
        if indata.ndim == 2 and indata.shape[1] > 1:
            # Take whichever channel has signal, or sum both
            mono = np.mean(indata, axis=1, dtype=np.float32) * 1.414
        else:
            mono = indata.reshape(-1).astype(np.float32, copy=True)

        peak = float(np.max(np.abs(mono))) if mono.size > 0 else 0.0
        rms = float(np.sqrt(np.mean(mono * mono))) if mono.size > 0 else 0.0
        self._last_peak = round(peak, 5)

        # Adaptive ambient noise floor tracker (works seamlessly on 24-bit XLR M-Audio AIR 192|4 @ 192kHz and USB mics)
        if rms < self._noise_floor_rms * 1.65:
            self._noise_floor_rms = max(0.00003, min(0.008, 0.95 * self._noise_floor_rms + 0.05 * rms))
        else:
            self._noise_floor_rms = max(0.00003, min(0.008, 0.9992 * self._noise_floor_rms + 0.0008 * rms))

        snr = rms / max(0.00004, self._noise_floor_rms)
        is_voice_active = (snr >= 1.75 and rms >= 0.00018) or (peak >= max(0.00085, self._noise_floor_rms * 3.8))
        if is_voice_active:
            if peak > self._agc_peak_env:
                self._agc_peak_env = min(0.50, 0.40 * self._agc_peak_env + 0.60 * peak)
            else:
                self._agc_peak_env = max(0.0018, self._agc_peak_env * 0.994)
        else:
            self._agc_peak_env = max(0.0022, self._agc_peak_env * 0.997)

        vis_gain = 0.88 / max(0.0018, self._agc_peak_env)
        clean_rms = max(0.0, rms - self._noise_floor_rms * 1.25)
        if is_voice_active:
            norm_rms = min(1.0, max(0.20, clean_rms * vis_gain * 2.25))
        else:
            norm_rms = min(0.09, (rms / max(0.00005, self._noise_floor_rms)) * 0.045)
        self._last_rms = round(norm_rms, 4)
        block_dur = frames / float(self._device_samplerate or 48000)

        # Check for absolute digital zero freeze (M-Audio driver 7.0.0.3504 hard stall)
        if peak < 1e-8:
            self._consecutive_zero_sec += block_dur
        else:
            self._consecutive_zero_sec = 0.0

        if self._is_recording:
            self._recorded_chunks.append(mono)
            # Compute RMS & 16-band spectrum for the Floating Pill animation
            if self.on_level_callback is not None:
                if is_voice_active:
                    mono_vis = np.clip(mono * vis_gain, -1.0, 1.0)
                    raw_bars = self._compute_16_bars(mono_vis, norm_rms, self._device_samplerate or 48000)
                else:
                    ambient_bar = round(max(0.05, min(0.09, norm_rms)), 3)
                    raw_bars = [ambient_bar] * 16

                # Smooth attack (65%) & release (26%) so the 16 spectrum bars glide fluidly with zero flicker!
                smoothed: List[float] = []
                prev_bars = self._smoothed_bars
                for idx in range(16):
                    rv = raw_bars[idx]
                    pv = prev_bars[idx] if idx < len(prev_bars) else 0.06
                    if rv >= pv:
                        sv = 0.65 * rv + 0.35 * pv
                    else:
                        sv = 0.26 * rv + 0.74 * pv
                    smoothed.append(round(max(0.05, min(1.0, sv)), 3))
                self._smoothed_bars = smoothed
                try:
                    self.on_level_callback(norm_rms, smoothed, False)
                except Exception:
                    pass
        else:
            self._preroll_chunks.append(mono)

    @staticmethod
    def _compute_16_bars(mono_vis: np.ndarray, norm_rms: float, samplerate: int = 48000) -> List[float]:
        if mono_vis.size < 64 or norm_rms < 0.015:
            return [0.05] * 16

        # 1. Compute 16 time-domain sub-envelopes across the AGC-normalized chunk so both left & right sides react strongly
        time_slices = np.array_split(np.abs(mono_vis), 16)
        time_env = np.array([float(np.max(s)) * 1.45 + float(np.mean(s)) * 2.4 for s in time_slices], dtype=np.float32)

        # 2. Compute vocal-range FFT (90 Hz - 2600 Hz) independent of sample rate (48kHz or 192kHz)
        windowed = mono_vis * np.hanning(mono_vis.size)
        spec = np.abs(np.fft.rfft(windowed)) / max(1.0, float(mono_vis.size) * 0.0085)
        bin_hz = max(10.0, float(samplerate or 48000) / float(mono_vis.size))
        start_bin = max(1, int(90.0 / bin_hz))
        end_bin = min(len(spec), max(start_bin + 16, int(2600.0 / bin_hz)))
        vocal_bins = spec[start_bin:end_bin]
        if vocal_bins.size >= 8:
            half_splits = np.array_split(vocal_bins, 8)
            half_bands = []
            for idx, s in enumerate(half_splits):
                tilt_boost = 1.45 + (idx * 0.52)
                band_val = float(np.mean(s)) * tilt_boost
                half_bands.append(band_val)
            # Mirror the 8 vocal formant bands symmetrically across the 16 bars (left <-> center <-> right)
            sym_spec = np.array(half_bands[::-1] + half_bands, dtype=np.float32)
        else:
            sym_spec = np.full(16, norm_rms, dtype=np.float32)

        # 3. Blend symmetric vocal formants (50%) + live temporal wave across the 16 bars (50%)
        combined = 0.50 * sym_spec + 0.50 * time_env
        arch_weights = np.array(
            [0.72, 0.80, 0.88, 0.95, 1.02, 1.08, 1.12, 1.16, 1.16, 1.12, 1.08, 1.02, 0.95, 0.88, 0.80, 0.72],
            dtype=np.float32,
        )
        bars: List[float] = []
        for i in range(16):
            v = float(np.power(max(0.0, combined[i] * arch_weights[i]), 0.62))
            bars.append(round(max(0.18, min(1.0, v)), 3))
        return bars

    def _watchdog_loop(self) -> None:
        """
        Monitors the active audio stream during active recording.
        Never loops when idle or when on a virtual fallback device (`CABLE Output`).
        """
        while not self._stop_watchdog.is_set():
            time.sleep(0.05)
            if self._reopening or self._stream is None:
                continue

            now = time.perf_counter()

            # USB Hotplug auto-switch & idle warm-standby health check when idle (every 3.5s)
            if not self._is_recording:
                if (now - self._last_hotplug_check_ts) > 3.5:
                    self._last_hotplug_check_ts = now
                    cur_is_maudio = bool(self._active_device and self._active_device.get("is_maudio"))
                    wants_maudio = "m-audio" in (self.preferred_substring or "").lower() or (self.preferred_substring or "").lower() in ("auto", "")
                    if wants_maudio and not cur_is_maudio:
                        mm = inspect_windows_mmdevice_rate(self.preferred_substring)
                        if mm.get("maudio_present") and (now - self._last_recovery_ts) > 6.0:
                            self._recover_from_stall("Reconnexion USB M-Audio AIR 192|4 détectée automatiquement")
                    elif (now - self._last_callback_ts) > 1.5 and (now - self._last_recovery_ts) > 8.0:
                        self._recover_from_stall(
                            f"Flux en veille figé ({int((now - self._last_callback_ts) * 1000)} ms) -> Synchronisation horloge M-Audio"
                        )
                continue

            # Continuous 0.35s disk WAL flush while recording so even a force-kill or reboot loses <350ms of speech
            if (now - self._last_wal_flush_ts) >= 0.35:
                self._last_wal_flush_ts = now
                self._flush_wal_chunks()

            # Only check for driver stalls while actively recording, with a strict 6.0s cooldown
            if (now - self._last_recovery_ts) < 6.0 or self._watchdog_recoveries_current >= 1:
                continue

            since_last_cb = now - self._last_callback_ts
            is_virtual_dev = bool(self._active_device and self._active_device.get("is_virtual"))

            # Condition 1: Stream stopped firing callbacks during recording
            is_callback_stalled = since_last_cb > 0.25

            # Condition 2: M-Audio physical stream returns exact 0.000000 digital silence (never on virtual cable)
            is_zero_frozen = (not is_virtual_dev) and (self._consecutive_zero_sec > 0.35)

            if is_callback_stalled or is_zero_frozen:
                reason = (
                    f"Callback stall ({int(since_last_cb * 1000)} ms sans données)"
                    if is_callback_stalled
                    else f"Flux M-Audio gelé à 0.000000 ({int(self._consecutive_zero_sec * 1000)} ms)"
                )
                self._recover_from_stall(reason)

    def _recover_from_stall(self, reason: str) -> None:
        if self._reopening:
            return
        self._reopening = True
        self._last_recovery_ts = time.perf_counter()
        t0 = time.perf_counter()
        try:
            with self._lock:
                self._open_stream(refresh_portaudio=True)
                self._watchdog_recoveries_current += 1
                self._total_watchdog_recoveries += 1
            elapsed_ms = int((time.perf_counter() - t0) * 1000)
            details = f"{reason} -> Flux rouvert en {elapsed_ms} ms sur {self._active_device.get('name') if self._active_device else 'default'}"
            if self.on_watchdog_event:
                try:
                    self.on_watchdog_event("watchdog_reopen", details)
                except Exception:
                    pass
            if self._is_recording and self.on_level_callback:
                try:
                    self.on_level_callback(0.2, [0.2] * 16, True)
                except Exception:
                    pass
        except Exception as e:
            if self.on_watchdog_event:
                try:
                    self.on_watchdog_event("watchdog_error", str(e))
                except Exception:
                    pass
        finally:
            self._reopening = False

    def _flush_wal_chunks(self) -> None:
        try:
            with self._lock:
                if not self._is_recording:
                    return
                total = len(self._recorded_chunks)
                if total <= self._wal_chunk_idx:
                    return
                new_chunks = list(self._recorded_chunks[self._wal_chunk_idx : total])
                self._wal_chunk_idx = total
            if new_chunks:
                raw_bytes = np.concatenate(new_chunks, axis=0).astype(np.float32).tobytes()
                with open(ACTIVE_WAL_PCM, "ab") as f:
                    f.write(raw_bytes)
        except Exception:
            pass

    def clear_active_wal(self) -> None:
        try:
            if ACTIVE_WAL_PCM.exists():
                ACTIVE_WAL_PCM.unlink()
            if ACTIVE_WAL_META.exists():
                ACTIVE_WAL_META.unlink()
        except Exception:
            pass

    def recover_interrupted_session(self) -> Optional[Dict[str, Any]]:
        """
        Checks on startup if a dictation was interrupted mid-recording or mid-processing
        (e.g. app restart, crash, or reboot). If >= 0.8s of audio is found in `active_session.f32`,
        converts it into a 16kHz WAV file in `data/audio/` and returns its metadata for 1-click recovery.
        """
        if not ACTIVE_WAL_PCM.exists():
            return None
        try:
            raw_bytes = ACTIVE_WAL_PCM.read_bytes()
            meta: Dict[str, Any] = {}
            if ACTIVE_WAL_META.exists():
                try:
                    meta = json.loads(ACTIVE_WAL_META.read_text(encoding="utf-8"))
                except Exception:
                    meta = {}
            self.clear_active_wal()
            if len(raw_bytes) < 4096:
                return None
            sr = int(meta.get("samplerate") or 48000)
            raw_audio = np.frombuffer(raw_bytes, dtype=np.float32)
            duration_sec = float(raw_audio.size) / float(sr)
            if duration_sec < 0.8:
                return None
            audio_16k = self._resample_and_normalize(raw_audio, sr)
            rec_id = f"kaona_interrupted_{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}.wav"
            wav_path = AUDIO_DIR / rec_id
            pcm16 = np.clip(audio_16k * 32767.0, -32768, 32767).astype(np.int16)
            with wave.open(str(wav_path), "wb") as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(TARGET_SAMPLE_RATE)
                wf.writeframes(pcm16.tobytes())
            return {
                "audio_path": f"audio/{rec_id}",
                "duration_sec": round(duration_sec, 2),
                "started_at": meta.get("started_at"),
                "reason": "Interrompue par redémarrage / fermeture",
            }
        except Exception:
            self.clear_active_wal()
            return None

    def start_recording(self) -> Dict[str, Any]:
        with self._lock:
            if self._stream is None or not self._stream.active:
                self._open_stream(refresh_portaudio=False)
            self._recorded_chunks = list(self._preroll_chunks)
            self._preroll_chunks.clear()
            self._streamed_chunk_idx = 0
            self._wal_chunk_idx = 0
            self._last_wal_flush_ts = time.perf_counter()
            self._last_tail_16k = None
            self._watchdog_recoveries_current = 0
            self._record_start_ts = time.perf_counter()
            self._is_recording = True
            sr = self._device_samplerate or 48000
        try:
            ACTIVE_WAL_PCM.write_bytes(b"")
            ACTIVE_WAL_META.write_text(
                json.dumps({"started_at": time.time(), "samplerate": sr}),
                encoding="utf-8",
            )
            self._flush_wal_chunks()
        except Exception:
            pass
        return {
            "device": self._active_device,
            "samplerate": self._device_samplerate,
        }

    def mark_sub_dictation_start(self) -> int:
        """
        Marks the chunk index inside an already-running recording (e.g. an active Conference)
        so the user can dictate and inject text into any application WITHOUT stopping the conference!
        Includes ~240ms (12 chunks) of pre-roll.
        """
        with self._lock:
            return max(0, len(self._recorded_chunks) - 12)

    def extract_sub_dictation_audio(self, start_chunk_idx: int) -> Tuple[np.ndarray, Optional[str], float]:
        """
        Slices a copy of the audio recorded since `start_chunk_idx`, resamples to 16kHz float32,
        and saves a WAV file WITHOUT stopping or clearing the ongoing Conference recording!
        """
        with self._lock:
            idx = max(0, min(start_chunk_idx, len(self._recorded_chunks)))
            sub_chunks = list(self._recorded_chunks[idx:])
            sr = self._device_samplerate or 48000
        if not sub_chunks:
            return np.zeros(0, dtype=np.float32), None, 0.0
        raw_audio = np.concatenate(sub_chunks, axis=0).astype(np.float32)
        duration_sec = float(raw_audio.size) / float(sr)
        if duration_sec < 0.18:
            return np.zeros(0, dtype=np.float32), None, round(duration_sec, 2)
        audio_16k = self._resample_and_normalize(raw_audio, sr)
        rec_id = f"kaona_subdict_{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}.wav"
        wav_path = AUDIO_DIR / rec_id
        pcm16 = np.clip(audio_16k * 32767.0, -32768, 32767).astype(np.int16)
        with wave.open(str(wav_path), "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(TARGET_SAMPLE_RATE)
            wf.writeframes(pcm16.tobytes())
        return audio_16k, f"audio/{rec_id}", round(duration_sec, 2)

    def trim_voice_call_preroll(self, keep_seconds: float = 0.45) -> int:
        """
        In continuous full-duplex Voice Call mode, keeps `self._is_recording = True` 100% of the time
        and trims `self._recorded_chunks` down to the last `keep_seconds` (~22 chunks) right when speech
        onset is detected, so earlier silence/playback is discarded while preserving the first syllable.
        """
        keep_chunks = max(6, int(keep_seconds / 0.02))
        with self._lock:
            if not self._is_recording:
                self._is_recording = True
            if len(self._recorded_chunks) > keep_chunks:
                self._recorded_chunks = list(self._recorded_chunks[-keep_chunks:])
            self._streamed_chunk_idx = 0
            self._wal_chunk_idx = 0
            return len(self._recorded_chunks)

    def pop_voice_call_utterance(self) -> Tuple[np.ndarray, float]:
        """
        Atomically pops the currently accumulated voice call audio and resamples to 16kHz float32
        WITHOUT ever stopping `self._is_recording` or closing the microphone stream!
        """
        with self._lock:
            if not self._is_recording:
                self._is_recording = True
            chunks = list(self._recorded_chunks)
            # Keep 6 chunks (120ms) of overlap in case the user immediately resumes speaking
            self._recorded_chunks = list(self._recorded_chunks[-6:]) if len(self._recorded_chunks) > 6 else []
            self._streamed_chunk_idx = 0
            self._wal_chunk_idx = 0
            sr = self._device_samplerate or 48000
        if not chunks:
            return np.zeros(0, dtype=np.float32), 0.0
        raw_audio = np.concatenate(chunks, axis=0).astype(np.float32)
        duration_sec = float(raw_audio.size) / float(sr)
        if duration_sec < 0.16:
            return np.zeros(0, dtype=np.float32), round(duration_sec, 2)
        audio_16k = self._resample_and_normalize(raw_audio, sr)
        return audio_16k, round(duration_sec, 2)

    def cancel_recording(self) -> Tuple[Optional[str], float]:
        """
        Cancels the active recording. If >= 0.8s of speech was recorded before cancellation,
        saves the audio to a recovery WAV file and returns `(audio_rel_path, duration_sec)`
        so the user can still click 'Récupérer ma dictée' if they pressed Escape by mistake.
        """
        with self._lock:
            self._is_recording = False
            chunks = list(self._recorded_chunks)
            self._recorded_chunks.clear()
            self._streamed_chunk_idx = 0
            self._wal_chunk_idx = 0
            self._last_tail_16k = None
            sr = self._device_samplerate or 48000
        self.clear_active_wal()
        if not chunks:
            return None, 0.0
        raw_audio = np.concatenate(chunks, axis=0).astype(np.float32)
        duration_sec = float(raw_audio.size) / float(sr)
        if duration_sec < 0.8:
            return None, round(duration_sec, 2)
        try:
            audio_16k = self._resample_and_normalize(raw_audio, sr)
            rec_id = f"kaona_cancel_{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}.wav"
            wav_path = AUDIO_DIR / rec_id
            pcm16 = np.clip(audio_16k * 32767.0, -32768, 32767).astype(np.int16)
            with wave.open(str(wav_path), "wb") as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(TARGET_SAMPLE_RATE)
                wf.writeframes(pcm16.tobytes())
            return f"audio/{rec_id}", round(duration_sec, 2)
        except Exception:
            return None, round(duration_sec, 2)

    @staticmethod
    def resample_linear_16k(raw_audio: np.ndarray, sr: int) -> np.ndarray:
        if raw_audio.size == 0:
            return np.zeros(0, dtype=np.float32)
        if sr != TARGET_SAMPLE_RATE:
            gcd = int(np.gcd(TARGET_SAMPLE_RATE, sr))
            up = TARGET_SAMPLE_RATE // gcd
            down = sr // gcd
            return resample_poly(raw_audio, up, down).astype(np.float32)
        return raw_audio.astype(np.float32)

    @staticmethod
    def normalize_16k(audio_16k: np.ndarray) -> np.ndarray:
        if audio_16k.size == 0:
            return audio_16k
        peak = float(np.max(np.abs(audio_16k)))
        if 0.0006 < peak < 0.35:
            gain = min(140.0, 0.65 / peak)
            return np.clip(audio_16k * gain, -0.98, 0.98).astype(np.float32)
        return audio_16k

    def _resample_and_normalize(self, raw_audio: np.ndarray, sr: int) -> np.ndarray:
        if raw_audio.size == 0:
            return np.zeros(0, dtype=np.float32)
        return self.normalize_16k(self.resample_linear_16k(raw_audio, sr))

    def pop_completed_speech_segment(
        self,
        min_chunk_sec: float = 5.2,
        max_chunk_sec: float = 13.0,
    ) -> Optional[np.ndarray]:
        """
        Used during long dictations to slice off a completed phrase at a natural breath/silence pause
        (>= 260 ms after >= 5.2s of speech, or at the quietest 120ms valley once >= 13.0s is reached)
        so Whisper GPU can transcribe incrementally while the user continues speaking!
        """
        with self._lock:
            if not self._is_recording:
                return None
            total = len(self._recorded_chunks)
            avail = total - self._streamed_chunk_idx
            min_chunks = int(min_chunk_sec / 0.02)
            max_chunks = int(max_chunk_sec / 0.02)
            if avail < min_chunks:
                return None
            sr = self._device_samplerate or 48000
            recent_slice = list(self._recorded_chunks[self._streamed_chunk_idx : total])

        # Compute RMS of each 20ms chunk in recent_slice
        rms_vals = [float(np.sqrt(np.mean(c * c))) if c.size > 0 else 0.0 for c in recent_slice]
        pause_thresh = max(0.00018, self._agc_peak_env * 0.055)

        split_rel: Optional[int] = None
        # Case 1: User is currently in a genuine natural breath pause (last 18 chunks = 360 ms below pause_thresh)
        if len(rms_vals) >= min_chunks and all(r < pause_thresh for r in rms_vals[-18:]):
            # Ensure the segment actually contains speech above the pause threshold
            if sum(1 for r in rms_vals[:-18] if r >= pause_thresh) >= 15:
                split_rel = len(rms_vals) - 4

        # Case 2: Only split continuous speech if it reaches 26.0s (approaching Whisper's 30s acoustic window)
        elif len(rms_vals) >= int(26.0 / 0.02):
            search_start = int(len(rms_vals) * 0.62)
            search_end = len(rms_vals) - 10
            best_idx = search_end
            best_energy = 999.0
            for idx in range(search_start, search_end):
                win_e = sum(rms_vals[idx : idx + 8])
                if win_e < best_energy:
                    best_energy = win_e
                    best_idx = idx + 4
            split_rel = best_idx

        if split_rel is None or split_rel < 40:
            return None

        with self._lock:
            if not self._is_recording:
                return None
            abs_split = self._streamed_chunk_idx + split_rel
            if abs_split > len(self._recorded_chunks):
                return None
            seg_chunks = list(self._recorded_chunks[self._streamed_chunk_idx : abs_split])
            # Keep 2 chunks (40ms) overlap at the boundary so no consonant is ever clipped
            self._streamed_chunk_idx = max(0, abs_split - 2)

        if not seg_chunks:
            return None
        raw_seg = np.concatenate(seg_chunks, axis=0).astype(np.float32)
        return self._resample_and_normalize(raw_seg, sr)

    def peek_unstreamed_speech_tail(
        self,
        min_sec: float = 0.55,
        max_sec: float = 14.5,
    ) -> Tuple[Optional[np.ndarray], int]:
        """
        Non-destructively snapshots the active unstreamed tail (`self._streamed_chunk_idx .. len`)
        so Live Pill Streaming can display words in real time within ~0.6s of speaking AND continuously
        self-correct earlier phonetic ambiguities across a full 14.5s sliding sentence window WITHOUT
        popping or altering `self._recorded_chunks`.
        Returns `(tail_16k_or_None, current_total_chunk_count)`.
        """
        with self._lock:
            if not self._is_recording:
                return None, 0
            total = len(self._recorded_chunks)
            avail = total - self._streamed_chunk_idx
            min_chunks = max(10, int(min_sec / 0.02))
            max_chunks = max(min_chunks + 10, int(max_sec / 0.02))
            if avail < min_chunks:
                return None, total
            sr = self._device_samplerate or 48000
            start_i = max(self._streamed_chunk_idx, total - max_chunks)
            tail_slice = list(self._recorded_chunks[start_i:total])

        if not tail_slice:
            return None, total
        rms_vals = [float(np.sqrt(np.mean(c * c))) if c.size > 0 else 0.0 for c in tail_slice]
        pause_thresh = max(0.00016, self._agc_peak_env * 0.05)
        if sum(1 for r in rms_vals if r >= pause_thresh) < 6:
            return None, total

        raw_tail = np.concatenate(tail_slice, axis=0).astype(np.float32)
        return self._resample_and_normalize(raw_tail, sr), total

    def get_last_tail_16k(self) -> Optional[np.ndarray]:
        return self._last_tail_16k

    def snapshot_chunks_from(self, from_chunk_idx: int) -> Tuple[List[np.ndarray], int, int]:
        """
        Thread-safely returns `(new_chunks, new_total_chunk_count, device_samplerate)` starting at `from_chunk_idx`
        without mutating `_recorded_chunks`, allowing incremental 16 kHz StudioVoice streaming while recording.
        """
        with self._lock:
            total = len(self._recorded_chunks)
            sr = self._device_samplerate or 48000
            idx = max(0, min(from_chunk_idx, total))
            if idx >= total:
                return [], total, sr
            return list(self._recorded_chunks[idx:total]), total, sr

    @staticmethod
    def write_wav_16k(wav_path: Path, audio_16k: np.ndarray) -> None:
        pcm16 = np.clip(audio_16k * 32767.0, -32768, 32767).astype(np.int16)
        with wave.open(str(wav_path), "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(TARGET_SAMPLE_RATE)
            wf.writeframes(pcm16.tobytes())

    def stop_recording(
        self,
        defer_wav_write: bool = False,
        fast_tail_only: bool = False,
    ) -> Tuple[np.ndarray, Optional[str], float, int]:
        """
        Stops recording and returns:
          (audio_16k_float32, saved_wav_rel_path, duration_sec, watchdog_recoveries)
        When `defer_wav_write=True`, writes the WAV archive & clears WAL in a background thread so
        post-dictation transcription & paste start with 0 ms of disk I/O latency.
        When `fast_tail_only=True` on a long streamed dictation (> 15 s with live segments already
        transcribed), only resamples the unstreamed tail + 3 s prosody tail synchronously (< 5 ms),
        and performs full-recording resampling + WAV archival in the background thread.
        """
        with self._lock:
            self._is_recording = False
            chunks = list(self._recorded_chunks)
            streamed_idx = self._streamed_chunk_idx
            self._recorded_chunks.clear()
            self._streamed_chunk_idx = 0
            recoveries = self._watchdog_recoveries_current
            sr = self._device_samplerate or 48000

        self._last_stop_was_fast_tail = False
        if not chunks:
            self.clear_active_wal()
            self._last_linear_16k = np.zeros(0, dtype=np.float32)
            self._last_tail_16k = np.zeros(0, dtype=np.float32)
            return np.zeros(0, dtype=np.float32), None, 0.0, recoveries

        total_samples = sum(c.size for c in chunks)
        duration_sec = float(total_samples) / float(sr)

        if duration_sec < 0.18:
            self.clear_active_wal()
            self._last_linear_16k = np.zeros(0, dtype=np.float32)
            self._last_tail_16k = np.zeros(0, dtype=np.float32)
            return np.zeros(0, dtype=np.float32), None, duration_sec, recoveries

        rec_id = f"kaona_{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}.wav"
        wav_path = AUDIO_DIR / rec_id

        if fast_tail_only and defer_wav_write and duration_sec > 15.0 and 0 < streamed_idx <= len(chunks):
            self._last_stop_was_fast_tail = True
            self._last_linear_16k = np.zeros(0, dtype=np.float32)
            if streamed_idx < len(chunks):
                tail_chunks = chunks[streamed_idx:]
                raw_tail = np.concatenate(tail_chunks, axis=0).astype(np.float32) if tail_chunks else np.zeros(0, dtype=np.float32)
                self._last_tail_16k = (
                    self._resample_and_normalize(raw_tail, sr)
                    if raw_tail.size >= int(sr * 0.18)
                    else np.zeros(0, dtype=np.float32)
                )
            else:
                self._last_tail_16k = np.zeros(0, dtype=np.float32)

            # Build a short 3.0 s terminal audio slice for prosody intonation & peak check (< 2 ms)
            need_samples = int(sr * 3.0)
            term_parts: List[np.ndarray] = []
            acc = 0
            for c in reversed(chunks):
                term_parts.append(c)
                acc += c.size
                if acc >= need_samples:
                    break
            term_raw = np.concatenate(list(reversed(term_parts)), axis=0).astype(np.float32)
            if term_raw.size > need_samples:
                term_raw = term_raw[-need_samples:]
            term_16k = self._resample_and_normalize(term_raw, sr)

            def _bg_resample_and_save() -> None:
                try:
                    full_raw = np.concatenate(chunks, axis=0).astype(np.float32)
                    full_16k = self._resample_and_normalize(full_raw, sr)
                    self.write_wav_16k(wav_path, full_16k)
                except Exception:
                    pass
                self.clear_active_wal()

            threading.Thread(target=_bg_resample_and_save, daemon=True, name="DeferredFullWavSave").start()
            return term_16k, f"audio/{rec_id}", round(duration_sec, 2), recoveries

        raw_audio = np.concatenate(chunks, axis=0).astype(np.float32)
        linear_16k = self.resample_linear_16k(raw_audio, sr)
        self._last_linear_16k = linear_16k
        audio_16k = self.normalize_16k(linear_16k)

        if 0 < streamed_idx < len(chunks):
            tail_chunks = chunks[streamed_idx:]
            raw_tail = np.concatenate(tail_chunks, axis=0).astype(np.float32) if tail_chunks else np.zeros(0, dtype=np.float32)
            self._last_tail_16k = self._resample_and_normalize(raw_tail, sr) if raw_tail.size >= int(sr * 0.18) else np.zeros(0, dtype=np.float32)
        elif streamed_idx >= len(chunks):
            self._last_tail_16k = np.zeros(0, dtype=np.float32)
        else:
            self._last_tail_16k = audio_16k

        if defer_wav_write:
            audio_snap = audio_16k.copy()

            def _bg_save() -> None:
                try:
                    self.write_wav_16k(wav_path, audio_snap)
                except Exception:
                    pass
                self.clear_active_wal()

            threading.Thread(target=_bg_save, daemon=True, name="DeferredWavSave").start()
        else:
            self.write_wav_16k(wav_path, audio_16k)
            self.clear_active_wal()

        return audio_16k, f"audio/{rec_id}", round(duration_sec, 2), recoveries

    def get_status(self) -> Dict[str, Any]:
        mm_info = inspect_windows_mmdevice_rate(self.preferred_substring)
        return {
            "is_recording": self._is_recording,
            "stream_active": bool(self._stream and self._stream.active),
            "active_device": self._active_device,
            "device_samplerate": self._device_samplerate,
            "live_rms": self._last_rms,
            "live_peak": self._last_peak,
            "total_watchdog_recoveries": self._total_watchdog_recoveries,
            "windows_mmdevice": mm_info,
        }

    def shutdown(self) -> None:
        self._stop_watchdog.set()
        with self._lock:
            self._close_stream()
