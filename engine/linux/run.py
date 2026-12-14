"""Starts the Kaona Speech engine on Ubuntu / Linux.

    engine/.venv/bin/python -m engine.linux.run

1. Stubs Windows-only modules (`pywin32`, `winreg`, `ctypes.windll`, `ctypes.wintypes`) so all
   shared engine modules import cleanly, then swaps platform functions for `engine/linux/*`.
2. Stores API keys in GNOME Keyring / KDE Wallet (`keyring` SecretService) with a strict `0600`
   per-user vault fallback when running without an unlocked desktop keyring.
3. Neutralises Win32 HWND pill manipulation (Electron handles pill drag & anchor on Linux),
   installs PipeWire system loopback for Conference Mode, exposes `/api/linux/permissions`,
   and runs `uvicorn` on `127.0.0.1:18765`.
"""

from __future__ import annotations

import base64
import ctypes
import os
import sys
import types
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parents[2]
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

XDG_DATA = Path(os.environ.get("XDG_DATA_HOME") or str(Path.home() / ".local" / "share"))
SUPPORT_DIR = XDG_DATA / "kaona-speech"
SUPPORT_DIR.mkdir(parents=True, exist_ok=True)
os.environ.setdefault("HF_HOME", str(SUPPORT_DIR / "hf"))
os.environ.setdefault("KAONA_VAULT_DIR", str(SUPPORT_DIR))

KEYRING_SERVICE = "Kaona Speech"
KEYRING_ACCOUNT = "api-keys"
KEYRING_MARK = b"secretservice:v1"


def _use_secret_service_for_api_keys() -> None:
    """engine.storage.db natively protects API keys with Secret Service via keyring,
    atomic 0600 file permissions, and authenticated vault encryption fallback."""
    pass


class _Null:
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
            mod.__getattr__ = lambda _n: _Null()
            sys.modules[name] = mod
    # The stdlib's mimetypes reads the Windows registry whenever `import winreg` succeeds: with the
    # stub above, its first guess_type() (a file served by the engine) raised TypeError. Imported
    # here, after the stub, so the module every later import gets is the one corrected.
    import mimetypes

    mimetypes._winreg = None


def _patch_platform() -> None:
    from engine.linux import platform as lin
    from engine.linux.hotkeys import LinuxHotkeyManager
    from engine.linux.loopback import LinuxLoopbackRecorder, list_linux_loopback_devices

    _use_secret_service_for_api_keys()

    import engine.audio.maudio_shield as shield
    if lin._orig_list_input_devices is None:
        lin._orig_list_input_devices = shield.list_input_devices
    shield.list_input_devices = lin.list_linux_input_devices
    for fn in ("inspect_windows_mmdevice_rate", "set_maudio_endpoint_samplerate",
               "reset_maudio_usb_port_elevated", "resolve_best_input_device"):
        setattr(shield, fn, getattr(lin, fn))

    import engine.audio.recorder as rec
    for fn in ("inspect_windows_mmdevice_rate", "set_maudio_endpoint_samplerate", "resolve_best_input_device"):
        setattr(rec, fn, getattr(lin, fn))

    import engine.audio.loopback_recorder as lb
    lb.list_wasapi_loopback_devices = list_linux_loopback_devices
    lb.SystemLoopbackRecorder = LinuxLoopbackRecorder

    import engine.win32.context as ctx
    for fn in ("get_active_window_info", "is_cursor_in_editable_text_field",
               "try_read_uia_selection_and_context", "extract_window_ax_context"):
        setattr(ctx, fn, getattr(lin, fn))

    import engine.win32.injector as inj
    lin._format_for_cursor = inj.format_text_for_cursor_context
    for fn in ("set_clipboard_unicode", "snapshot_clipboard", "restore_clipboard", "_force_foreground_window",
               "select_left_chars", "send_backspaces", "can_live_type_into_hwnd",
               "resolve_effective_cursor_before_text", "apply_live_cursor_delta",
               "finalize_live_cursor_session", "capture_selected_text_non_destructive", "inject_text_at_cursor",
               "cancel_active_auto_learn_observation", "register_uipi_blocked_listener"):
        setattr(inj, fn, getattr(lin, fn))
    inj.try_read_uia_selection_and_context = lin.try_read_uia_selection_and_context

    import engine.win32.vision_capture as vis
    vis.capture_screen_rectangle = lin.capture_screen_rectangle

    import engine.win32.hotkeys as hk
    hk.GlobalHotkeyManager = LinuxHotkeyManager

    import engine.brain.asr_whisper as asr
    asr._resolve_default_whisper_cache_dir = lambda preferred=None: SUPPORT_DIR / "models" / "faster-whisper"


def _patch_coordinator(main_mod) -> None:
    from engine.linux import keys as lin_keys
    from engine.linux import platform as lin
    from engine.linux.loopback import LinuxLoopbackRecorder

    # Ensure main_mod uses the filtered microphone list (hiding PipeWire `.monitor` loopback sinks)
    main_mod.list_input_devices = lin.list_linux_input_devices
    main_mod.SystemLoopbackRecorder = LinuxLoopbackRecorder
    try:
        pref_lb = main_mod.coordinator.db.get_settings().get("preferred_loopback_substring", "auto")
        main_mod.coordinator.loopback_recorder = LinuxLoopbackRecorder(preferred_loopback_substring=pref_lb)
    except Exception:
        pass

    cls = main_mod.KaonaCoordinator
    ok = lambda *_a, **_k: {"ok": True, "platform": "linux"}
    cls._start_pill_win32_guardian = lambda self: None
    cls._ensure_pill_topmost_win32 = lambda self, *a, **k: None
    cls._get_active_monitor_pill_bounds_win32 = lambda self, *a, **k: lin.pill_bounds()

    def _linux_move_pill(self, x=None, y=None, dx=None, dy=None, dragging=False, save=False):
        if save and x is not None and y is not None:
            pos = {"x": int(x), "y": int(y)}
            self._cached_pill_pos = pos
            self.db.update_settings({"pill_position": pos})
        return {"ok": True, "platform": "linux", "x": x, "y": y}

    def _linux_set_pill_anchor(self, anchor: str = "bottom-center"):
        valid = {"bottom-center", "top-center", "bottom-right", "bottom-left", "top-right", "top-left"}
        clean = anchor if anchor in valid else "bottom-center"
        self._cached_pill_pos = None
        self._cached_pill_screen_anchor = clean
        new_settings = self.db.update_settings({"pill_screen_anchor": clean, "pill_position": {"x": None, "y": None}})
        self.ws_manager.broadcast_threadsafe({"type": "pill_anchor_changed", "anchor": clean, "settings": new_settings})
        self.ws_manager.broadcast_threadsafe({"type": "settings_updated", "settings": new_settings})
        return {"ok": True, "anchor": clean, "platform": "linux"}

    def _linux_reset_pill_position(self):
        self._cached_pill_pos = None
        new_settings = self.db.update_settings({"pill_position": {"x": None, "y": None}})
        self.ws_manager.broadcast_threadsafe({"type": "pill_position_reset", "settings": new_settings})
        return {"ok": True, "platform": "linux"}

    cls.move_pill_win32 = _linux_move_pill
    cls.set_pill_anchor_win32 = _linux_set_pill_anchor
    cls.reset_pill_position_win32 = _linux_reset_pill_position
    for name in ("start_native_pill_drag_win32", "stop_native_pill_drag_win32",
                 "reload_pill_window_win32", "set_pill_focusable_win32", "get_pill_status_win32"):
        setattr(cls, name, ok)

    @main_mod.app.get("/api/linux/permissions")
    async def api_linux_permissions():
        info = lin_keys.inspect_linux_environment()
        tap = getattr(main_mod.coordinator.hotkeys, "_tap", None)
        backend = getattr(tap, "backend_used", "unknown")
        info["hotkey_backend"] = backend
        # État mis en cache par l'écoute clavier : aucune connexion D-Bus par interrogation.
        info["portal_shortcuts"] = dict(getattr(tap, "portal_status", None) or {"state": "not_tried"})
        if backend == "portal":
            info["hotkeys_ok"] = True
        # Tells the UI when the vault key is a file next to the vault (no keyring).
        try:
            from engine.storage.db import vault_key_storage

            info["vault_key_storage"] = vault_key_storage()
        except Exception:
            info["vault_key_storage"] = "unknown"
        return info


def main() -> None:
    _stub_windows_modules()
    _patch_platform()
    import engine.main as engine_main
    _patch_coordinator(engine_main)

    import socket
    import uvicorn

    host = os.environ.get("KAONA_HOST", "127.0.0.1")
    port = int(os.environ.get("KAONA_PORT", "18765"))
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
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
