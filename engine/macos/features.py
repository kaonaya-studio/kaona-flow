"""The engine's advanced features on macOS: what differs from Windows (CUDA GPU, WASAPI loopback).
Installed by run.py after engine.main."""

import platform
import re
import subprocess
from typing import Any, Dict

# Hardware named in the desktop texts (voice clone studio, Salon Vocal), shown as this Mac's.
def _chip() -> str:
    try:
        out = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True, timeout=3).stdout
        return out.strip() or "puce Apple"
    except Exception:
        return "puce Apple"


CHIP = _chip()
REPLACEMENTS = [
    (re.compile(r"NVIDIA GeForce [^\")]+"), CHIP),
    (re.compile(r"CUDAExecutionProvider \([^\)]+\)"), f"Processeur ({CHIP})"),
    (re.compile(r"ONNX Runtime \([^\)]+\)"), f"Processeur ({CHIP})"),
    (re.compile(r"CPUExecutionProvider"), f"Processeur ({CHIP})"),
    (re.compile(r"CoreMLExecutionProvider"), f"Neural Engine ({CHIP})"),
    (re.compile(r"Kokoro-82M FP16 CUDA"), "Kokoro-82M"),
    (re.compile(r"GPU CUDA"), "puce Apple"),
    (re.compile(r"\bCUDA\b"), "Apple Silicon"),
]
# Only these routes carry hardware texts; dictations and notes are never rewritten.
TEXT_ROUTES = ("/api/voice-clone", "/api/voice-companion")


def mac_text(s: str) -> str:
    for rx, repl in REPLACEMENTS:
        s = rx.sub(repl, s)
    return s


def install(main_mod: Any) -> None:
    app = main_mod.app
    from starlette.responses import Response

    @app.middleware("http")
    async def _mac_hardware_texts(request, call_next):
        response = await call_next(request)
        if not request.url.path.startswith(TEXT_ROUTES):
            return response
        if "application/json" not in (response.headers.get("content-type") or ""):
            return response
        body = b"".join([chunk async for chunk in response.body_iterator])
        text = mac_text(body.decode("utf-8", errors="replace"))
        headers = {k: v for k, v in response.headers.items() if k.lower() != "content-length"}
        return Response(content=text, status_code=response.status_code, headers=headers, media_type="application/json")

    # System audio for Conference Mode on macOS:
    # 1. Native ScreenCaptureKit (`KaonaAudioTap` binary on macOS 13+, zero third-party driver needed!).
    # 2. Automatic fallback to any virtual loopback input device (`BlackHole`, `Loopback`, `Soundflower`, `VB-Cable`).
    import os
    from pathlib import Path
    import threading
    import time
    import numpy as np
    import engine.audio.loopback_recorder as lb

    _LOOPBACK_KEYWORDS = ("blackhole", "loopback", "soundflower", "vb-cable", "ishowu")

    def _find_kaona_audio_tap_bin() -> Any:
        root_dir = Path(__file__).resolve().parents[2]
        res_env = (os.environ.get("KAONA_RESOURCES_DIR") or "").strip()
        candidates = []
        if res_env:
            candidates.append(Path(res_env) / "bin" / "KaonaAudioTap")
        candidates.extend([
            root_dir.parent / "bin" / "KaonaAudioTap",
            Path("/Applications/Kaona Speech.app/Contents/Resources/bin/KaonaAudioTap"),
            Path.home() / "Applications" / "Kaona Speech.app" / "Contents" / "Resources" / "bin" / "KaonaAudioTap",
            root_dir / "apps" / "macos" / "build" / "Kaona Speech.app" / "Contents" / "Resources" / "bin" / "KaonaAudioTap",
            root_dir / "apps" / "macos" / "build" / "KaonaAudioTap",
        ])
        for c in candidates:
            if c.exists() and os.access(str(c), os.X_OK):
                return c
        return None

    def _list_mac_loopback_devices() -> list:
        devices = []
        tap_bin = _find_kaona_audio_tap_bin()
        if tap_bin is not None:
            devices.append(
                {
                    "index": -100,
                    "name": "Son système macOS (ScreenCaptureKit natif)",
                    "default_samplerate": 16000,
                    "channels": 1,
                    "is_default": True,
                }
            )
        try:
            import sounddevice as sd
            for idx, d in enumerate(sd.query_devices()):
                max_in = int(d.get("max_input_channels") or 0)
                nm = str(d.get("name") or "")
                if max_in > 0 and any(k in nm.lower() for k in _LOOPBACK_KEYWORDS):
                    devices.append(
                        {
                            "index": idx,
                            "name": nm,
                            "default_samplerate": int(d.get("default_samplerate") or 48000),
                            "channels": min(2, max_in),
                            "is_default": len(devices) == 0,
                        }
                    )
        except Exception:
            pass
        return devices

    class MacLoopbackRecorder(lb.SystemLoopbackRecorder):
        def __init__(self, preferred_loopback_substring: str = "") -> None:
            super().__init__(preferred_loopback_substring=preferred_loopback_substring)
            self._tap_proc: Any = None
            devs = _list_mac_loopback_devices()
            self.active_device_name = devs[0]["name"] if devs else "Son du Mac (ScreenCaptureKit / BlackHole)"

        def start_recording(self) -> Dict[str, Any]:
            devs = _list_mac_loopback_devices()
            if not devs:
                return {"started": False, "reason": "Autorise l'enregistrement de l'écran macOS ou installe BlackHole."}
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
            self._thread = threading.Thread(target=self._capture_loop, daemon=True, name="MacLoopback")
            self._thread.start()
            self._ready_event.wait(timeout=0.8)
            return {
                "started": self.is_recording,
                "device_name": self.active_device_name,
                "sample_rate": self.native_sr,
            }

        def _capture_loop(self) -> None:
            pref = (self.preferred_loopback_substring or "").strip().lower()
            tap_bin = _find_kaona_audio_tap_bin()
            # Use ScreenCaptureKit native tap unless user explicitly picked a BlackHole/Loopback virtual device
            if tap_bin is not None and (not pref or pref == "auto" or "screencapture" in pref or "natif" in pref):
                proc = None
                try:
                    proc = subprocess.Popen(
                        [str(tap_bin)],
                        stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                    )
                    self._tap_proc = proc
                    self.active_device_name = "Son système macOS (ScreenCaptureKit natif)"
                    self.native_sr = 16000
                    self.native_channels = 1
                    self._ready_event.set()
                    bytes_per_chunk = 800 * 4  # 50 ms @ 16 kHz float32
                    while not self._stop_event.is_set() and self.is_recording:
                        if proc.stdout is None:
                            break
                        raw = proc.stdout.read(bytes_per_chunk)
                        if not raw:
                            break
                        usable = len(raw) - (len(raw) % 4)
                        if usable <= 0:
                            continue
                        pcm = np.frombuffer(raw[:usable], dtype=np.float32).copy()
                        self.last_rms = float(np.sqrt(np.mean(pcm * pcm))) if pcm.size > 0 else 0.0
                        with self._lock:
                            if self.is_recording and pcm.size > 0:
                                self._pad_silence_up_to_now_locked(reserve_samples=pcm.size)
                                self._recorded_chunks_16k.append(pcm)
                                self._total_samples_16k += pcm.size
                    if self._stop_event.is_set():
                        return
                except Exception:
                    pass
                finally:
                    self._tap_proc = None
                    if proc is not None:
                        try:
                            proc.terminate()
                            proc.wait(timeout=0.5)
                        except Exception:
                            try:
                                proc.kill()
                            except Exception:
                                pass

            # Fallback to BlackHole / Loopback via sounddevice
            try:
                import sounddevice as sd
                devs = [d for d in _list_mac_loopback_devices() if int(d["index"]) >= 0]
                chosen = None
                if pref and pref != "auto":
                    for d in devs:
                        if pref in d["name"].lower():
                            chosen = d
                            break
                if chosen is None and devs:
                    chosen = devs[0]
                if chosen is None:
                    with self._lock:
                        self.is_recording = False
                    self._ready_event.set()
                    return

                self.active_device_name = chosen["name"]
                self.native_sr = int(chosen["default_samplerate"] or 48000)
                self.native_channels = int(chosen["channels"] or 2)

                def _sd_cb(indata: np.ndarray, frames: int, time_info: Any, status: Any) -> None:
                    if self._stop_event.is_set() or not self.is_recording:
                        return
                    mono = indata.mean(axis=1).astype(np.float32) if indata.ndim > 1 and indata.shape[1] > 1 else indata.reshape(-1).astype(np.float32)
                    self.last_rms = float(np.sqrt(np.mean(mono * mono))) if mono.size > 0 else 0.0
                    chunk_16k = self._resample_to_16k(mono, self.native_sr)
                    with self._lock:
                        if self.is_recording and chunk_16k.size > 0:
                            self._pad_silence_up_to_now_locked(reserve_samples=chunk_16k.size)
                            self._recorded_chunks_16k.append(chunk_16k)
                            self._total_samples_16k += chunk_16k.size

                with sd.InputStream(
                    device=int(chosen["index"]),
                    channels=self.native_channels,
                    samplerate=self.native_sr,
                    dtype="float32",
                    blocksize=max(512, int(self.native_sr * 0.05)),
                    callback=_sd_cb,
                ):
                    self._ready_event.set()
                    while not self._stop_event.is_set() and self.is_recording:
                        time.sleep(0.1)
            except Exception as e:
                with self._lock:
                    self.is_recording = False
                    self.active_device_name = f"Erreur Loopback macOS : {e}"
                self._ready_event.set()

        def stop_recording(self):
            proc = self._tap_proc
            if proc is not None:
                try:
                    proc.terminate()
                except Exception:
                    pass
            return super().stop_recording()

        def get_status(self) -> Dict[str, Any]:
            devs = _list_mac_loopback_devices()
            return {
                "available": len(devs) > 0,
                "is_recording": self.is_recording,
                "active_device": self.active_device_name if devs else "Autorise Enregistrement de l'écran (ou BlackHole)",
                "sample_rate": self.native_sr,
                "last_rms": round(self.last_rms, 4),
                "platform": "darwin",
                "devices": devs,
            }

    lb.list_wasapi_loopback_devices = _list_mac_loopback_devices
    lb.SystemLoopbackRecorder = MacLoopbackRecorder
    main_mod.SystemLoopbackRecorder = MacLoopbackRecorder
    try:
        pref_lb = main_mod.coordinator.db.get_settings().get("preferred_loopback_substring", "auto")
        main_mod.coordinator.loopback_recorder = MacLoopbackRecorder(preferred_loopback_substring=pref_lb)
    except Exception:
        pass
