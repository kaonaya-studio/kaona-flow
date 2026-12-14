import shutil
import subprocess
import sys
import threading
from typing import Dict, Optional, Set

SKIP_DUCK_EXES: Set[str] = {
    "kaonaspeech.exe",
    "kaona-speech",
    "python.exe",
    "python",
    "python3",
    "pythonw.exe",
    "discord.exe",
    "discord",
    "whatsapp.exe",
    "zoom.exe",
    "zoom",
    "teams.exe",
    "ms-teams.exe",
}


class AudioDucker:
    """
    Cross-Platform Intelligent Audio Auto-Ducker (Windows WASAPI / macOS CoreAudio / Linux PipeWire-PulseAudio).
    When enabled in Settings (`auto_duck_audio = True`, disabled by default), gently lowers
    active media/music playback to `target_level` (e.g. 15%) while the user is dictating,
    and restores the exact original volume as soon as dictation ends.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._saved_volumes: Dict[int, float] = {}
        self._saved_system_volume: Optional[float] = None
        self._is_ducked: bool = False

    def duck_async(self, target_level: float = 0.15) -> None:
        lvl = max(0.0, min(0.8, float(target_level)))
        threading.Thread(target=self._duck_sync, args=(lvl,), daemon=True, name="AudioDuck").start()

    def unduck_async(self) -> None:
        threading.Thread(target=self._unduck_sync, daemon=True, name="AudioUnduck").start()

    def _duck_sync(self, target_level: float) -> None:
        with self._lock:
            if sys.platform == "darwin":
                self._duck_macos(target_level)
                return
            if sys.platform.startswith("linux"):
                self._duck_linux(target_level)
                return
            try:
                import comtypes
                from pycaw.pycaw import AudioUtilities, ISimpleAudioVolume

                comtypes.CoInitialize()
                try:
                    sessions = AudioUtilities.GetAllSessions()
                    for s in sessions:
                        try:
                            proc = s.Process
                            if not proc:
                                continue
                            pid = int(proc.pid)
                            exe_low = (proc.name() or "").lower()
                            if exe_low in SKIP_DUCK_EXES:
                                continue
                            # Only duck sessions currently playing audio (AudioSessionStateActive == 1)
                            if int(getattr(s, "State", 0)) != 1 and pid not in self._saved_volumes:
                                continue
                            vol_iface = s._ctl.QueryInterface(ISimpleAudioVolume)
                            cur_vol = float(vol_iface.GetMasterVolume())
                            if pid not in self._saved_volumes:
                                if cur_vol <= target_level + 0.01:
                                    continue
                                self._saved_volumes[pid] = cur_vol
                            vol_iface.SetMasterVolume(min(cur_vol, target_level), None)
                        except Exception:
                            continue
                    self._is_ducked = bool(self._saved_volumes)
                finally:
                    try:
                        comtypes.CoUninitialize()
                    except Exception:
                        pass
            except Exception:
                pass

    def _unduck_sync(self) -> None:
        with self._lock:
            if sys.platform == "darwin":
                self._unduck_macos()
                return
            if sys.platform.startswith("linux"):
                self._unduck_linux()
                return
            if not self._saved_volumes:
                self._is_ducked = False
                return
            saved_copy = dict(self._saved_volumes)
            self._saved_volumes.clear()
            self._is_ducked = False
            try:
                import comtypes
                from pycaw.pycaw import AudioUtilities, ISimpleAudioVolume

                comtypes.CoInitialize()
                try:
                    sessions = AudioUtilities.GetAllSessions()
                    for s in sessions:
                        try:
                            proc = s.Process
                            if not proc:
                                continue
                            pid = int(proc.pid)
                            if pid in saved_copy:
                                orig_vol = max(0.0, min(1.0, float(saved_copy[pid])))
                                vol_iface = s._ctl.QueryInterface(ISimpleAudioVolume)
                                vol_iface.SetMasterVolume(orig_vol, None)
                        except Exception:
                            continue
                finally:
                    try:
                        comtypes.CoUninitialize()
                    except Exception:
                        pass
            except Exception:
                pass

    def _duck_macos(self, target_level: float) -> None:
        try:
            out = subprocess.check_output(
                ["osascript", "-e", "output volume of (get volume settings)"],
                text=True,
                timeout=1.5,
            ).strip()
            cur_pct = float(out) / 100.0
            if self._saved_system_volume is None:
                if cur_pct <= target_level + 0.01:
                    return
                self._saved_system_volume = cur_pct
            target_pct = int(round(min(cur_pct, target_level) * 100))
            subprocess.run(
                ["osascript", "-e", f"set volume output volume {target_pct}"],
                capture_output=True,
                timeout=1.5,
            )
            self._is_ducked = True
        except Exception:
            pass

    def _unduck_macos(self) -> None:
        orig = self._saved_system_volume
        self._saved_system_volume = None
        self._is_ducked = False
        if orig is None:
            return
        try:
            orig_pct = int(round(max(0.0, min(1.0, orig)) * 100))
            subprocess.run(
                ["osascript", "-e", f"set volume output volume {orig_pct}"],
                capture_output=True,
                timeout=1.5,
            )
        except Exception:
            pass

    def _duck_linux(self, target_level: float) -> None:
        import re as _re
        try:
            if shutil.which("wpctl"):
                out = subprocess.check_output(
                    ["wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@"],
                    text=True,
                    timeout=1.5,
                ).strip()
                if "[MUTED]" in out:
                    return
                m = _re.search(r"([0-9]+(?:\.[0-9]+)?)", out)
                if not m:
                    return
                cur_vol = float(m.group(1))
                if self._saved_system_volume is None:
                    if cur_vol <= target_level + 0.01:
                        return
                    self._saved_system_volume = cur_vol
                subprocess.run(
                    ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{min(cur_vol, target_level):.2f}"],
                    capture_output=True,
                    timeout=1.5,
                )
                self._is_ducked = True
            elif shutil.which("pactl"):
                out = subprocess.check_output(
                    ["pactl", "get-sink-volume", "@DEFAULT_SINK@"],
                    text=True,
                    timeout=1.5,
                )
                m = _re.search(r"(\d+)%", out)
                if not m:
                    return
                cur_vol = float(m.group(1)) / 100.0
                if self._saved_system_volume is None:
                    if cur_vol <= target_level + 0.01:
                        return
                    self._saved_system_volume = cur_vol
                target_pct = int(round(min(cur_vol, target_level) * 100))
                subprocess.run(
                    ["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{target_pct}%"],
                    capture_output=True,
                    timeout=1.5,
                )
                self._is_ducked = True
        except Exception:
            pass

    def _unduck_linux(self) -> None:
        orig = self._saved_system_volume
        self._saved_system_volume = None
        self._is_ducked = False
        if orig is None:
            return
        try:
            if shutil.which("wpctl"):
                subprocess.run(
                    ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{max(0.0, min(1.5, orig)):.2f}"],
                    capture_output=True,
                    timeout=1.5,
                )
            elif shutil.which("pactl"):
                orig_pct = int(round(max(0.0, min(1.5, orig)) * 100))
                subprocess.run(
                    ["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{orig_pct}%"],
                    capture_output=True,
                    timeout=1.5,
                )
        except Exception:
            pass
