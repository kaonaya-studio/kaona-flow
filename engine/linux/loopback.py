"""Native PipeWire / PulseAudio System Audio Loopback for Conference Mode on Ubuntu / Linux.
Zero virtual cable or kernel module needed: Ubuntu's PipeWire (`pipewire-pulse`) exposes
`<default_sink>.monitor` out of the box, streaming 16 kHz mono float32le directly via `parec`
(or `sounddevice` monitor source fallback)."""

from __future__ import annotations

import shutil
import subprocess
import threading
import time
from typing import Any, Dict, List, Optional

import numpy as np

from engine.audio import loopback_recorder as lb


def _get_default_pulse_monitor_source() -> Optional[str]:
    if shutil.which("pactl"):
        try:
            sink = subprocess.check_output(
                ["pactl", "get-default-sink"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=1.2,
            ).strip()
            if sink and not sink.startswith("@"):
                return f"{sink}.monitor"
        except Exception:
            pass
        try:
            sources = subprocess.check_output(
                ["pactl", "list", "short", "sources"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=1.5,
            )
            for line in sources.splitlines():
                cols = line.split("\t")
                if len(cols) >= 2 and cols[1].strip().endswith(".monitor"):
                    return cols[1].strip()
        except Exception:
            pass
    return "@DEFAULT_MONITOR@"


def list_linux_loopback_devices() -> List[Dict[str, Any]]:
    devices: List[Dict[str, Any]] = []
    if shutil.which("parec"):
        mon = _get_default_pulse_monitor_source() or "@DEFAULT_MONITOR@"
        devices.append(
            {
                "index": -200,
                "name": f"Son système Ubuntu PipeWire ({mon})",
                "source_id": mon,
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
            if max_in > 0 and ("monitor" in nm.lower() or "loopback" in nm.lower()):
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


class LinuxLoopbackRecorder(lb.SystemLoopbackRecorder):
    def __init__(self, preferred_loopback_substring: str = "") -> None:
        super().__init__(preferred_loopback_substring=preferred_loopback_substring)
        self._parec_proc: Optional[subprocess.Popen] = None
        devs = list_linux_loopback_devices()
        self.active_device_name = devs[0]["name"] if devs else "PipeWire / PulseAudio Monitor"

    def start_recording(self) -> Dict[str, Any]:
        devs = list_linux_loopback_devices()
        if not devs:
            return {"started": False, "reason": "Aucune source PipeWire / PulseAudio Monitor détectée (`pulseaudio-utils`)."}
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
        self._thread = threading.Thread(target=self._capture_loop, daemon=True, name="LinuxPipeWireLoopback")
        self._thread.start()
        self._ready_event.wait(timeout=0.7)
        return {
            "started": self.is_recording,
            "device_name": self.active_device_name,
            "sample_rate": self.native_sr,
        }

    def _capture_loop(self) -> None:
        if shutil.which("parec"):
            mon_src = _get_default_pulse_monitor_source() or "@DEFAULT_MONITOR@"
            proc = None
            try:
                proc = subprocess.Popen(
                    [
                        "parec",
                        "--format=float32le",
                        "--rate=16000",
                        "--channels=1",
                        "--latency-msec=40",
                        "-d",
                        mon_src,
                    ],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                )
                self._parec_proc = proc
                self.active_device_name = f"PipeWire Monitor ({mon_src})"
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
                self._parec_proc = None
                if proc is not None:
                    try:
                        proc.terminate()
                        proc.wait(timeout=0.4)
                    except Exception:
                        try:
                            proc.kill()
                        except Exception:
                            pass

        # Fallback: sounddevice monitor input
        try:
            import sounddevice as sd
            sd_devs = [d for d in list_linux_loopback_devices() if int(d["index"]) >= 0]
            if not sd_devs:
                with self._lock:
                    self.is_recording = False
                self._ready_event.set()
                return
            chosen = sd_devs[0]
            self.active_device_name = chosen["name"]
            self.native_sr = int(chosen["default_samplerate"] or 48000)
            self.native_channels = int(chosen["channels"] or 2)

            def _cb(indata: np.ndarray, frames: int, time_info: Any, status: Any) -> None:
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
                callback=_cb,
            ):
                self._ready_event.set()
                while not self._stop_event.is_set() and self.is_recording:
                    time.sleep(0.1)
        except Exception as e:
            with self._lock:
                self.is_recording = False
                self.active_device_name = f"Erreur Loopback Linux : {e}"
            self._ready_event.set()

    def stop_recording(self):
        proc = self._parec_proc
        if proc is not None:
            try:
                proc.terminate()
            except Exception:
                pass
        return super().stop_recording()

    def get_status(self) -> Dict[str, Any]:
        devs = list_linux_loopback_devices()
        return {
            "available": len(devs) > 0,
            "is_recording": self.is_recording,
            "active_device": self.active_device_name,
            "sample_rate": self.native_sr,
            "last_rms": round(self.last_rms, 4),
            "platform": "linux",
            "devices": devs,
        }
