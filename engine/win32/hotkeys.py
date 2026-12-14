import ctypes
from ctypes import wintypes
import os
import subprocess
import sys
import threading
import time
from typing import Any, Callable, Dict, Optional, Set

user32 = ctypes.windll.user32
kernel32 = ctypes.windll.kernel32

from engine.shared import hotkeys_core as _core
from engine.shared.hotkeys_core import (  # noqa: F401  (re-exported for callers of this module)
    WH_KEYBOARD_LL,
    WM_KEYDOWN,
    WM_KEYUP,
    WM_SYSKEYDOWN,
    WM_SYSKEYUP,
    WM_QUIT,
    VK_MBUTTON,
    VK_XBUTTON1,
    VK_XBUTTON2,
    VK_ESCAPE,
    VK_SPACE,
    VK_LSHIFT,
    VK_RSHIFT,
    VK_SHIFT,
    VK_LCONTROL,
    VK_RCONTROL,
    VK_CONTROL,
    VK_LMENU,
    VK_RMENU,
    VK_MENU,
    VK_LWIN,
    VK_RWIN,
    KAONA_SELF_INJECT_TAG,
    KEY_NAME_TO_VK,
    mirror_rewrite_shortcut,
    align_rewrite_shortcuts,
    parse_shortcut_to_vks,
    HotkeyManagerCore,
)

_core.CHAR_TO_VK = lambda ch: user32.VkKeyScanW(ord(ch))


class KBDLLHOOKSTRUCT(ctypes.Structure):
    _fields_ = [
        ("vkCode", wintypes.DWORD),
        ("scanCode", wintypes.DWORD),
        ("flags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ctypes.c_ulonglong),
    ]


HOOKPROC = ctypes.WINFUNCTYPE(ctypes.c_longlong, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM)

user32.SetWindowsHookExW.argtypes = [ctypes.c_int, HOOKPROC, wintypes.HINSTANCE, wintypes.DWORD]
user32.SetWindowsHookExW.restype = wintypes.HHOOK
user32.CallNextHookEx.argtypes = [wintypes.HHOOK, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM]
user32.CallNextHookEx.restype = ctypes.c_longlong
user32.UnhookWindowsHookEx.argtypes = [wintypes.HHOOK]
user32.UnhookWindowsHookEx.restype = wintypes.BOOL


class GlobalHotkeyManager(HotkeyManagerCore):
    """
    Ultra-fast Win32 shortcut & mouse-macro detector:
      1. Uses `WH_KEYBOARD_LL` ONLY for shortcut VKs (`self._watched_vks`) with an O(1) fast-bypass
         for normal typing keys (< 1 µs, zero `GetAsyncKeyState` calls during normal typing!).
      2. Does NOT install `WH_MOUSE_LL` (zero mouse hook, so mouse movement and clicks never touch Python!).
         Instead, if `Mouse4`/`Mouse5`/`MouseMiddle` is configured as a shortcut, polls only that mouse button.
      3. Catches 0.1 ms mouse macros (Logi Options+, G Hub, Razer) 100% reliably via `WH_KEYBOARD_LL`.
    """

    def start(self) -> None:
        if self._thread and self._thread.is_alive():
            return
        self._stop_event.clear()
        self._thread = threading.Thread(target=self._run_hook_loop, name="Win32KbHook", daemon=True)
        self._thread.start()
        self._mouse_poll_thread = threading.Thread(
            target=self._poll_mouse_buttons_loop, name="MouseBtnPoller", daemon=True
        )
        self._mouse_poll_thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        if self._hook_proc is not None:
            try:
                self._hook_proc.terminate()
            except Exception:
                pass
            self._hook_proc = None
        if self._thread_id:
            user32.PostThreadMessageW(self._thread_id, WM_QUIT, 0, 0)

    def _poll_mouse_buttons_loop(self) -> None:
        """Polls ONLY Mouse4/Mouse5/MouseMiddle if configured, avoiding WH_MOUSE_LL completely."""
        prev_down: Set[int] = set()
        while not self._stop_event.is_set():
            if not self._watched_mouse_vks:
                time.sleep(0.1)
                continue
            time.sleep(0.01)
            for mvk in list(self._watched_mouse_vks):
                is_down = bool(user32.GetAsyncKeyState(mvk) & 0x8000)
                if is_down and mvk not in prev_down:
                    prev_down.add(mvk)
                    self._handle_key_event(mvk, True, False)
                elif not is_down and mvk in prev_down:
                    prev_down.discard(mvk)
                    self._handle_key_event(mvk, False, True)

    def _run_hook_loop(self) -> None:
        """
        Runs `WH_KEYBOARD_LL` inside a tiny dedicated 1-thread child Python process (stdlib ctypes only)
        so that `WH_KEYBOARD_LL` NEVER shares the Python GIL with Whisper, NumPy, Audio, or UIAutomation COM.

        Safety: Windows holds EVERY keystroke system-wide until the hook callback returns, so the callback
        never touches the pipe (a full pipe would block it). A writer thread drains a bounded queue instead,
        and the child exits on its own as soon as the engine process dies or the pipe breaks.
        """
        child_code = r"""
import ctypes, sys, os, threading, collections
from ctypes import wintypes
u32 = ctypes.windll.user32
k32 = ctypes.windll.kernel32
events = collections.deque(maxlen=4096)
wake = threading.Event()
def writer():
    try:
        while True:
            wake.wait()
            wake.clear()
            while events:
                sys.stdout.write(events.popleft())
            sys.stdout.flush()
    except Exception:
        pass
    os._exit(0)
def watch_parent():
    k32.OpenProcess.restype = wintypes.HANDLE
    h = k32.OpenProcess(0x00100000, False, int(sys.argv[1]))  # SYNCHRONIZE
    if h:
        k32.WaitForSingleObject(wintypes.HANDLE(h), 0xFFFFFFFF)
    os._exit(0)
threading.Thread(target=writer, daemon=True).start()
threading.Thread(target=watch_parent, daemon=True).start()
class KBDLLHOOKSTRUCT(ctypes.Structure):
    _fields_ = [("vkCode", wintypes.DWORD), ("scanCode", wintypes.DWORD), ("flags", wintypes.DWORD), ("time", wintypes.DWORD), ("dwExtraInfo", ctypes.c_ulonglong)]
HOOKPROC = ctypes.WINFUNCTYPE(ctypes.c_longlong, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM)
u32.SetWindowsHookExW.argtypes = [ctypes.c_int, HOOKPROC, wintypes.HINSTANCE, wintypes.DWORD]
u32.SetWindowsHookExW.restype = wintypes.HHOOK
u32.CallNextHookEx.argtypes = [wintypes.HHOOK, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM]
u32.CallNextHookEx.restype = ctypes.c_longlong
hk = None
def cb(n_code, w_param, l_param):
    if n_code >= 0 and l_param:
        kb = ctypes.cast(l_param, ctypes.POINTER(KBDLLHOOKSTRUCT)).contents
        if int(kb.dwExtraInfo) != 0x4B414F4E:
            if w_param in (0x0100, 0x0104):
                events.append(f"1 {int(kb.vkCode)} {int(kb.scanCode)}\n")
                wake.set()
            elif w_param in (0x0101, 0x0105):
                events.append(f"0 {int(kb.vkCode)} {int(kb.scanCode)}\n")
                wake.set()
    return u32.CallNextHookEx(hk, n_code, w_param, l_param)
ref = HOOKPROC(cb)
hk = u32.SetWindowsHookExW(13, ref, None, 0)
msg = wintypes.MSG()
while u32.GetMessageW(ctypes.byref(msg), None, 0, 0) != 0:
    u32.TranslateMessage(ctypes.byref(msg))
    u32.DispatchMessageW(ctypes.byref(msg))
"""
        while not self._stop_event.is_set():
            try:
                # The venv's python.exe is a launcher that re-spawns the real interpreter, so terminate()
                # would only kill the launcher. The child is stdlib-only: run the base interpreter directly.
                interpreter = getattr(sys, "_base_executable", None) or sys.executable
                proc = subprocess.Popen(
                    [interpreter, "-u", "-c", child_code, str(os.getpid())],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                    bufsize=1,
                    creationflags=0x08000000,  # CREATE_NO_WINDOW
                )
                self._hook_proc = proc
                assert proc.stdout is not None
                hook_shift_vks: Set[int] = set()
                hook_ctrl_vks: Set[int] = set()
                hook_alt_vks: Set[int] = set()
                hook_altgr_down = False
                for line in proc.stdout:
                    if self._stop_event.is_set():
                        break
                    parts = line.strip().split()
                    if len(parts) < 2:
                        continue
                    is_down = parts[0] == "1"
                    is_up = not is_down
                    raw_vk = int(parts[1])
                    scan_code = int(parts[2]) if len(parts) > 2 else 0
                    if raw_vk in (0x10, 0xA0, 0xA1):
                        if is_down:
                            hook_shift_vks.add(raw_vk)
                        else:
                            hook_shift_vks.discard(raw_vk)
                    elif raw_vk in (0x11, 0xA2, 0xA3):
                        if is_down:
                            hook_ctrl_vks.add(raw_vk)
                        else:
                            hook_ctrl_vks.discard(raw_vk)
                    elif raw_vk in (0x12, 0xA4):
                        if is_down:
                            hook_alt_vks.add(raw_vk)
                        else:
                            hook_alt_vks.discard(raw_vk)
                    elif raw_vk == 0xA5:
                        hook_altgr_down = is_down
                    if is_down and not self._ptt_active and not self._handsfree_active:
                        try:
                            from .injector import record_user_keystroke_activity
                            record_user_keystroke_activity(
                                raw_vk,
                                scan_code,
                                shift_held=bool(hook_shift_vks),
                                ctrl_held=bool(hook_ctrl_vks) and not hook_altgr_down and not bool(hook_alt_vks),
                                altgr_held=hook_altgr_down,
                            )
                        except Exception:
                            pass
                    if raw_vk not in self._watched_vks and not self._ptt_active:
                        if self._pressed_vks and is_down:
                            self._pressed_vks.clear()
                        continue
                    vk = self._normalize_vk(raw_vk)
                    self._handle_key_event(vk, is_down, is_up)
            except Exception:
                pass
            finally:
                if self._hook_proc is not None:
                    try:
                        self._hook_proc.terminate()
                    except Exception:
                        pass
                    self._hook_proc = None
            if not self._stop_event.is_set():
                time.sleep(0.5)
