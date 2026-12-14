"""
Kaona Suite Local Bridge & Gouverneur Dynamique de VRAM GPU.

Permet à tous les logiciels de la suite Kaona installés sur le poste (`Kaona Capture`, `Kaona Wheel`,
`Kaona Video`, `Kaona PDF`, `Kaona Darkroom`, `Kaona Create`, `Kaona Sample`, `Kaona OS`) de partager
l'unique moteur GPU local de Kaona Speech (Faster-Whisper + Kokoro TTS) sur `127.0.0.1:18765/api/suite/*`
sans jamais charger un second modèle vocal en VRAM, et libère automatiquement la VRAM au repos ou sous
forte pression mémoire de la carte graphique.
"""

from __future__ import annotations

import collections
import gc
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any, Deque, Dict, List, Optional


def default_suite_manifest_path() -> Path:
    if sys.platform == "win32":
        base = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        return base / "KaonaSuite" / "speech-bridge.json"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "KaonaSuite" / "speech-bridge.json"
    return Path.home() / ".config" / "kaona-suite" / "speech-bridge.json"


class KaonaSuiteBridgeManager:
    def __init__(self, host: str = "127.0.0.1", port: int = 18765, version: str = "1.5.0") -> None:
        self.host = host
        self.port = port
        self.version = version
        self._lock = threading.Lock()
        self._gpu_cache: Optional[Dict[str, Any]] = None
        self._gpu_cache_ts: float = 0.0
        self._recent_calls: Deque[Dict[str, Any]] = collections.deque(maxlen=30)
        self._total_suite_requests: int = 0
        self._auto_hibernations_count: int = 0
        self._last_hibernation_reason: Optional[str] = None
        self.manifest_path = default_suite_manifest_path()

    def write_discovery_manifest(self, token: str) -> Path:
        """
        Writes `%LOCALAPPDATA%\\KaonaSuite\\speech-bridge.json` (private to the current OS user)
        so sibling Kaona apps on the same machine can discover the shared GPU engine in 0 ms.
        """
        payload = {
            "service": "kaona-speech",
            "version": self.version,
            "pid": os.getpid(),
            "updated_at": int(time.time() * 1000),
            "host": self.host,
            "port": self.port,
            "base_url": f"http://{self.host}:{self.port}",
            "suite_url": f"http://{self.host}:{self.port}/api/suite",
            # Jeton limité aux routes ci-dessous (pas le jeton complet du moteur).
            # Accepté dans X-Kaona-Token ou dans Authorization: Bearer <jeton>.
            "token_scope": "suite",
            "token_header": "X-Kaona-Token",
            "token": token,
            "capabilities": [
                "asr_transcribe",
                "subtitles_srt_vtt_ass",
                "neural_tts_gpu",
                "deterministic_polish",
                "vram_governor",
            ],
            "endpoints": {
                "status": "/api/suite/status",
                "transcribe": "/api/suite/transcribe",
                "subtitles": "/api/suite/subtitles",
                "tts": "/api/suite/tts",
                "vram_release": "/api/suite/vram/release",
            },
        }
        path = self.manifest_path
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            os.chmod(path.parent, 0o700)
        except OSError:
            pass
        tmp = path.with_name(path.name + ".tmp")
        fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
        os.replace(tmp, path)
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
        return path

    def remove_discovery_manifest(self) -> None:
        try:
            if self.manifest_path.exists():
                data = json.loads(self.manifest_path.read_text(encoding="utf-8"))
                if data.get("pid") == os.getpid():
                    self.manifest_path.unlink()
        except Exception:
            pass

    def query_gpu_vram(self, force: bool = False) -> Dict[str, Any]:
        now = time.time()
        if not force and self._gpu_cache is not None and (now - self._gpu_cache_ts) < 8.0:
            return self._gpu_cache

        info: Dict[str, Any] = {
            "available": False,
            "gpu_name": None,
            "total_mb": 0,
            "used_mb": 0,
            "free_mb": 0,
            "utilization_pct": 0,
        }
        try:
            creationflags = subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0
            proc = subprocess.run(
                [
                    "nvidia-smi",
                    "--query-gpu=name,memory.total,memory.used,memory.free,utilization.gpu",
                    "--format=csv,noheader,nounits",
                ],
                capture_output=True,
                text=True,
                timeout=1.8,
                creationflags=creationflags,
            )
            if proc.returncode == 0 and proc.stdout.strip():
                first_line = proc.stdout.strip().splitlines()[0]
                parts = [p.strip() for p in first_line.split(",")]
                if len(parts) >= 4:
                    info = {
                        "available": True,
                        "gpu_name": parts[0],
                        "total_mb": int(float(parts[1])),
                        "used_mb": int(float(parts[2])),
                        "free_mb": int(float(parts[3])),
                        "utilization_pct": int(float(parts[4])) if len(parts) >= 5 and parts[4].isascii() and parts[4].isdigit() else 0,
                    }
        except Exception:
            pass

        with self._lock:
            self._gpu_cache = info
            self._gpu_cache_ts = now
        return info

    def record_suite_call(self, app_name: str, endpoint: str, latency_ms: int = 0) -> None:
        clean_app = (app_name or "kaona-client").strip()[:64]
        with self._lock:
            self._total_suite_requests += 1
            self._recent_calls.appendleft(
                {
                    "app": clean_app,
                    "endpoint": endpoint,
                    "latency_ms": latency_ms,
                    "timestamp_ms": int(time.time() * 1000),
                }
            )

    def release_all_vram(self, whisper_engine: Any, voice_cloner: Any, reason: str = "manual") -> Dict[str, Any]:
        freed_whisper = False
        freed_kokoro = False
        try:
            if whisper_engine is not None:
                freed_whisper = bool(whisper_engine.unload_vram())
        except Exception:
            pass
        try:
            if voice_cloner is not None and hasattr(voice_cloner, "unload_vram"):
                freed_kokoro = bool(voice_cloner.unload_vram())
        except Exception:
            pass
        gc.collect()
        with self._lock:
            if freed_whisper or freed_kokoro:
                self._auto_hibernations_count += 1
                self._last_hibernation_reason = reason
        gpu_after = self.query_gpu_vram(force=True)
        return {
            "ok": True,
            "freed_whisper": freed_whisper,
            "freed_kokoro": freed_kokoro,
            "reason": reason,
            "gpu": gpu_after,
        }

    def govern_idle_vram(
        self,
        engine_state: str,
        vc_call_active: bool,
        whisper_engine: Any,
        voice_cloner: Any,
        settings: Dict[str, Any],
    ) -> Optional[Dict[str, Any]]:
        """
        Called periodically when Kaona Speech is idle:
        1. Unloads Kokoro TTS CUDA session after 180s of inactivity outside a voice call.
        2. Unloads Whisper after `vram_idle_unload_minutes` (if > 0).
        3. Immediately yields VRAM if `vram_auto_yield_pressure` is True and GPU free VRAM < 1400 MB.
        """
        if engine_state != "idle" or vc_call_active:
            return None

        now = time.time()
        freed_any = False
        reason = None

        # 1. Auto-hibernate Kokoro TTS after 3 minutes idle
        if voice_cloner is not None and getattr(voice_cloner, "_kokoro", None) is not None:
            last_tts = float(getattr(voice_cloner, "last_used_ts", 0.0) or 0.0)
            if last_tts > 0 and (now - last_tts) >= 180.0:
                if voice_cloner.unload_vram():
                    freed_any = True
                    reason = "kokoro_idle_3m"

        # 2. Auto-hibernate Whisper after N minutes idle (if configured; default 0 = stay warm, auto-yield handles GPU pressure)
        idle_mins = int(settings.get("vram_idle_unload_minutes", 0) or 0)
        if idle_mins > 0 and whisper_engine is not None and getattr(whisper_engine, "_model", None) is not None:
            last_asr = float(getattr(whisper_engine, "last_used_ts", 0.0) or 0.0)
            if last_asr > 0 and (now - last_asr) >= (idle_mins * 60.0):
                if whisper_engine.unload_vram():
                    freed_any = True
                    reason = f"idle_{idle_mins}m"

        # 3. High GPU pressure auto-yield (< 1400 MB free VRAM while sibling app renders)
        if bool(settings.get("vram_auto_yield_pressure", True)):
            has_loaded = (
                (whisper_engine is not None and getattr(whisper_engine, "_model", None) is not None)
                or (voice_cloner is not None and getattr(voice_cloner, "_kokoro", None) is not None)
            )
            if has_loaded:
                gpu = self.query_gpu_vram(force=False)
                if gpu.get("available") and 0 < int(gpu.get("free_mb", 9999)) < 1400:
                    return self.release_all_vram(whisper_engine, voice_cloner, reason="gpu_pressure_yield")

        if freed_any:
            with self._lock:
                self._auto_hibernations_count += 1
                self._last_hibernation_reason = reason
            return {"freed": True, "reason": reason}
        return None

    def get_bridge_status(
        self,
        whisper_engine: Any,
        voice_cloner: Any,
        settings: Dict[str, Any],
    ) -> Dict[str, Any]:
        gpu = self.query_gpu_vram(force=False)
        w_st = whisper_engine.get_status() if whisper_engine is not None else {}
        k_loaded = bool(voice_cloner is not None and getattr(voice_cloner, "_kokoro", None) is not None)
        kaona_vram_mb = int(w_st.get("estimated_vram_mb", 0)) + (240 if k_loaded else 0)
        saved_vs_unoptimized_mb = max(0, (1850 + 2048) - kaona_vram_mb)
        with self._lock:
            recent = list(self._recent_calls)
            total_reqs = self._total_suite_requests
            hibernations = self._auto_hibernations_count
            last_reason = self._last_hibernation_reason

        connected_apps = sorted({c["app"] for c in recent if c.get("app")})
        return {
            "enabled": bool(settings.get("suite_bridge_enabled", True)),
            "manifest_path": str(self.manifest_path),
            "suite_url": f"http://{self.host}:{self.port}/api/suite",
            "vram_saver_mode": bool(settings.get("vram_saver_mode", True)),
            "vram_idle_unload_minutes": int(settings.get("vram_idle_unload_minutes", 10) or 0),
            "vram_auto_yield_pressure": bool(settings.get("vram_auto_yield_pressure", True)),
            "kaona_estimated_vram_mb": kaona_vram_mb,
            "vram_saved_mb": saved_vs_unoptimized_mb,
            "whisper_loaded": bool(w_st.get("loaded")),
            "whisper_compute_type": w_st.get("compute_type", "int8_float16"),
            "kokoro_loaded": k_loaded,
            "gpu": gpu,
            "total_suite_requests": total_reqs,
            "connected_apps": connected_apps,
            "recent_calls": recent[:10],
            "auto_hibernations_count": hibernations,
            "last_hibernation_reason": last_reason,
        }
