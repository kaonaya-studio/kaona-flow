"""Starts the Kaona Speech engine on macOS.

    engine/.venv/bin/python -m engine.macos.run

1. Stands in for the Windows-only modules (pywin32, winreg, ctypes.windll…) so the
   Windows files import, then swaps their platform functions for engine/macos/*.
2. Imports engine.main unchanged and neutralises the Win32 pill helpers (the Electron
   pill places itself on macOS).
3. Runs uvicorn like engine/main.py's __main__ block.
"""

import ctypes
import os
import sys
import types
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parents[2]
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

# Models (Whisper, Hugging Face cache) live outside the app, in the user's Library.
SUPPORT_DIR = Path.home() / "Library" / "Application Support" / "KaonaSpeech"
SUPPORT_DIR.mkdir(parents=True, exist_ok=True)
os.environ.setdefault("HF_HOME", str(SUPPORT_DIR / "hf"))
# storage/db.py puts its key vault under %LOCALAPPDATA%\KaonaSpeech: on the Mac, Application Support.
os.environ.setdefault("LOCALAPPDATA", str(SUPPORT_DIR.parent))

KEYCHAIN_SERVICE = "Kaona Speech"
KEYCHAIN_ACCOUNT = "api-keys"
KEYCHAIN_MARK = b"keychain:v1"


def _use_keychain_for_api_keys() -> None:
    """engine.storage.db natively protects API keys with login Keychain via keyring,
    atomic 0600 file permissions, and authenticated vault encryption fallback."""
    pass


class _Null:
    """Any attribute, any call, returns a falsy Null: Win32 calls become no-ops."""

    def __getattr__(self, _name):
        return _Null()

    def __call__(self, *_a, **_k):
        return _Null()

    def __bool__(self):
        return False

    def __int__(self):
        return 0

    def __index__(self):
        return 0

    def __or__(self, _other):
        return 0

    __ror__ = __and__ = __rand__ = __add__ = __radd__ = __or__

    def __iter__(self):
        return iter(())


def _stub_windows_modules() -> None:
    ctypes.windll = _Null()
    ctypes.oledll = _Null()
    ctypes.WinDLL = lambda *_a, **_k: _Null()
    if not hasattr(ctypes, "WINFUNCTYPE"):
        ctypes.WINFUNCTYPE = ctypes.CFUNCTYPE
    if not hasattr(ctypes, "WinError"):
        ctypes.WinError = lambda *_a, **_k: OSError("Windows only")
    if "ctypes.wintypes" not in sys.modules:
        wt = types.ModuleType("ctypes.wintypes")
        wt.BYTE = ctypes.c_ubyte
        wt.WORD = ctypes.c_uint16
        wt.DWORD = ctypes.c_uint32
        wt.BOOL = ctypes.c_int
        wt.INT = ctypes.c_int
        wt.UINT = ctypes.c_uint
        wt.LONG = ctypes.c_int32
        wt.ULONG = ctypes.c_uint32
        wt.WPARAM = ctypes.c_size_t
        wt.LPARAM = ctypes.c_ssize_t
        wt.HWND = ctypes.c_void_p
        wt.HDC = ctypes.c_void_p
        wt.HBITMAP = ctypes.c_void_p
        wt.HGDIOBJ = ctypes.c_void_p
        wt.HHOOK = ctypes.c_void_p
        wt.HINSTANCE = ctypes.c_void_p
        wt.HANDLE = ctypes.c_void_p
        wt.LPVOID = ctypes.c_void_p
        wt.LPCWSTR = ctypes.c_wchar_p
        wt.LPWSTR = ctypes.c_wchar_p
        wt.__getattr__ = lambda _n: ctypes.c_void_p
        sys.modules["ctypes.wintypes"] = wt
        ctypes.wintypes = wt
    for name in (
        "win32clipboard", "win32con", "win32api", "win32gui", "win32process", "win32event",
        "win32com", "win32com.client", "pythoncom", "pywintypes", "winreg",
        "pycaw", "pycaw.pycaw", "comtypes", "comtypes.client", "uiautomation",
    ):
        if name not in sys.modules:
            mod = types.ModuleType(name)
            mod.__getattr__ = lambda _n: _Null()  # PEP 562
            sys.modules[name] = mod


def _patch_platform() -> None:
    from engine.macos import platform as mac
    from engine.macos.hotkeys import MacHotkeyManager

    _use_keychain_for_api_keys()

    import engine.audio.maudio_shield as shield
    if mac._orig_list_input_devices is None:
        mac._orig_list_input_devices = shield.list_input_devices
    shield.list_input_devices = mac.list_mac_input_devices
    for fn in ("inspect_windows_mmdevice_rate", "set_maudio_endpoint_samplerate",
               "reset_maudio_usb_port_elevated", "resolve_best_input_device"):
        setattr(shield, fn, getattr(mac, fn))

    # The recorder binds these names at import: patch its module too.
    import engine.audio.recorder as rec
    for fn in ("inspect_windows_mmdevice_rate", "set_maudio_endpoint_samplerate", "resolve_best_input_device"):
        setattr(rec, fn, getattr(mac, fn))

    # Windows keeps the microphone open between dictations (0 ms start, pre-roll). On a Mac
    # that keeps the orange microphone indicator on all day: open it only while dictating.
    _orig_stop = rec.AudioRecorder.stop_recording

    def _stop_and_release(self, *a, **k):
        result = _orig_stop(self, *a, **k)
        try:
            with self._lock:
                self._close_stream()
        except Exception:
            pass
        return result

    rec.AudioRecorder.start_warm_standby = lambda self: self.get_status()
    rec.AudioRecorder.stop_recording = _stop_and_release

    # engine/osbind.py takes the OS functions from engine/macos directly: the macOS app ships no
    # engine/win32. macos/platform.py borrows the shared text helpers.
    from engine.shared import cursor_text
    mac._format_for_cursor = cursor_text.format_text_for_cursor_context
    mac._extract_tokens_fn = cursor_text._extract_clean_tokens
    mac._match_diff_fn = cursor_text._match_tokens_diff

    # Whisper on the Apple GPU (MLX) with automatic faster-whisper CPU fallback.
    import engine.brain.asr_whisper as asr
    from engine.macos import whisper_mlx
    asr._resolve_default_whisper_cache_dir = lambda preferred=None: SUPPORT_DIR / "models"
    if whisper_mlx._ORIG_FASTER_WHISPER_ENSURE_LOADED is None:
        whisper_mlx._ORIG_FASTER_WHISPER_ENSURE_LOADED = asr.LocalWhisperEngine.ensure_loaded
    asr.LocalWhisperEngine.ensure_loaded = whisper_mlx.ensure_loaded


def _patch_coordinator(main_mod) -> None:
    from engine.macos import platform as mac

    main_mod.list_input_devices = mac.list_mac_input_devices

    cls = main_mod.KaonaCoordinator
    ok = lambda *_a, **_k: {"ok": True, "platform": "darwin"}
    cls._start_pill_win32_guardian = lambda self: None
    cls._ensure_pill_topmost_win32 = lambda self, *a, **k: None
    cls._get_active_monitor_pill_bounds_win32 = lambda self, *a, **k: mac.pill_bounds()

    def _mac_move_pill(self, x=None, y=None, dx=None, dy=None, dragging=False, save=False):
        if save and x is not None and y is not None:
            pos = {"x": int(x), "y": int(y)}
            self._cached_pill_pos = pos
            self.db.update_settings({"pill_position": pos})
        return {"ok": True, "platform": "darwin", "x": x, "y": y}

    def _mac_set_pill_anchor(self, anchor: str = "bottom-center"):
        valid = {"bottom-center", "top-center", "bottom-right", "bottom-left", "top-right", "top-left"}
        clean = anchor if anchor in valid else "bottom-center"
        self._cached_pill_pos = None
        self._cached_pill_screen_anchor = clean
        new_settings = self.db.update_settings({"pill_screen_anchor": clean, "pill_position": {"x": None, "y": None}})
        self.ws_manager.broadcast_threadsafe({"type": "pill_anchor_changed", "anchor": clean, "settings": new_settings})
        self.ws_manager.broadcast_threadsafe({"type": "settings_updated", "settings": new_settings})
        return {"ok": True, "anchor": clean, "platform": "darwin"}

    def _mac_reset_pill_position(self):
        self._cached_pill_pos = None
        new_settings = self.db.update_settings({"pill_position": {"x": None, "y": None}})
        self.ws_manager.broadcast_threadsafe({"type": "pill_position_reset", "settings": new_settings})
        return {"ok": True, "platform": "darwin"}

    cls.move_pill_win32 = _mac_move_pill
    cls.set_pill_anchor_win32 = _mac_set_pill_anchor
    cls.reset_pill_position_win32 = _mac_reset_pill_position
    for name in ("start_native_pill_drag_win32", "stop_native_pill_drag_win32",
                 "reload_pill_window_win32", "set_pill_focusable_win32", "get_pill_status_win32"):
        setattr(cls, name, ok)

    # "Open at login": LaunchAgents/com.kaona.speech.plist passes `--silent` so Kaona Speech starts
    # discreetly in the menu bar without popping up the Dashboard window; also clean up any legacy
    # non-silent System Events Login Item.
    def _login_item(enable: bool) -> bool:
        import subprocess
        ok_res = main_mod._sync_os_startup_entry(enable)
        try:
            subprocess.run(
                ["osascript", "-e", 'tell application "System Events" to delete (every login item whose name is "Kaona Speech")'],
                capture_output=True,
                timeout=4,
            )
        except Exception:
            pass
        return bool(ok_res)

    main_mod._sync_windows_startup_shortcut = _login_item

    # The macOS permissions, for the dashboard (Paramètres › Autorisations macOS).
    from engine.macos import keys as mac_keys

    @main_mod.app.get("/api/macos/permissions")
    async def api_macos_permissions():
        import sounddevice  # noqa: F401
        from AVFoundation import AVCaptureDevice, AVMediaTypeAudio

        mic = int(AVCaptureDevice.authorizationStatusForMediaType_(AVMediaTypeAudio))
        import Quartz

        return {
            "input_monitoring": mac_keys.listen_access(),
            "accessibility": mac_keys.post_access(),
            "microphone": mic == 3,  # AVAuthorizationStatusAuthorized
            "screen_recording": bool(Quartz.CGPreflightScreenCaptureAccess()),
        }

    @main_mod.app.post("/api/macos/permissions/request")
    async def api_macos_permissions_request():
        import Quartz

        try:
            Quartz.CGRequestListenEventAccess()
            Quartz.CGRequestScreenCaptureAccess()
        except Exception:
            pass
        mac_keys.request_accessibility()
        return await api_macos_permissions()

    # Ask for Accessibility at start if missing (macOS shows its own dialog once).
    if not mac_keys.post_access():
        mac_keys.request_accessibility()

    # A MacBook has no right Control: show and use Right Option for push-to-talk
    # (stored, so the dashboard displays the real shortcut).
    try:
        db = main_mod.coordinator.db
        current = db.get_settings()
        moved = {}
        if (current.get("shortcut_ptt") or "Ctrl+Win") in ("RightCtrl", "Ctrl+Win"):
            moved["shortcut_ptt"] = "Fn"
        if (current.get("shortcut_handsfree") or "Ctrl+Win+Space") == "Ctrl+Win+Space":
            moved["shortcut_handsfree"] = "Fn+Space"
        if moved:
            main_mod.coordinator.hotkeys.update_config(db.update_settings(moved))
    except Exception:
        pass


def main() -> None:
    _stub_windows_modules()
    _patch_platform()
    import engine.main as engine_main
    _patch_coordinator(engine_main)
    from engine.macos import features
    features.install(engine_main)

    import socket
    import uvicorn

    host = os.environ.get("KAONA_HOST", "127.0.0.1")
    port = int(os.environ.get("KAONA_PORT", "18765"))
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    # Like uvicorn: on macOS, half-closed connections left by the previous engine would
    # otherwise block the port although nothing listens on it any more.
    probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        probe.bind((host, port))
    except OSError:
        print(f"[Kaona] Port {port} already in use: another engine is running, exiting.", flush=True)
        sys.exit(0)
    finally:
        probe.close()
    uvicorn.run(engine_main.app, host=host, port=port, log_level="info")


if __name__ == "__main__":
    main()
