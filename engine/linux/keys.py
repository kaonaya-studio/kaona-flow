"""Keyboard, clipboard, synthetic paste & environment diagnostics on Ubuntu / Linux (Wayland + X11).

Architecture:
  1. Global Hotkeys (`LinuxEventTap`):
     - Primary (Wayland & X11): `evdev` reading `/dev/input/event*` via `selectors.DefaultSelector`
       (zero X11 dependency, works natively under GNOME Wayland, KDE Plasma Wayland, Sway, Hyprland, X11).
     - Automatic X11 Fallback: `pynput` keyboard + mouse listeners when `/dev/input/event*` is not readable.
  2. Clipboard (`get_clipboard`, `set_clipboard`, `get_primary_selection`):
     - Wayland: `wl-copy` / `wl-paste` (`wl-clipboard`)
     - X11 / XWayland: `xclip` or `xsel`
  3. Synthetic Keystrokes (`send_paste`, `send_copy`, `select_left_chars`):
     - Wayland: `wtype` -> `ydotool` -> `xdotool` (XWayland)
     - X11: `xdotool` -> `pynput.keyboard.Controller`
"""

from __future__ import annotations

import glob
import os
import selectors
import shutil
import subprocess
import threading
import time
from typing import Any, Callable, Dict, List, Optional

# Linux input-event-codes.h (`evdev`) -> Windows Virtual-Key codes used by `GlobalHotkeyManager`
EVDEV_TO_VK: Dict[int, int] = {
    # Modifiers
    29: 0xA2,   # KEY_LEFTCTRL -> VK_LCONTROL
    97: 0xA3,   # KEY_RIGHTCTRL -> VK_RCONTROL
    42: 0xA0,   # KEY_LEFTSHIFT -> VK_LSHIFT
    54: 0xA1,   # KEY_RIGHTSHIFT -> VK_RSHIFT
    56: 0xA4,   # KEY_LEFTALT -> VK_LMENU
    100: 0xA5,  # KEY_RIGHTALT (AltGr) -> VK_RMENU
    125: 0x5B,  # KEY_LEFTMETA (Super) -> VK_LWIN
    126: 0x5C,  # KEY_RIGHTMETA -> VK_RWIN
    # Navigation & control
    1: 0x1B,    # KEY_ESC
    57: 0x20,   # KEY_SPACE
    28: 0x0D,   # KEY_ENTER
    15: 0x09,   # KEY_TAB
    14: 0x08,   # KEY_BACKSPACE
    58: 0x14,   # KEY_CAPSLOCK
    110: 0x2D,  # KEY_INSERT
    119: 0x13,  # KEY_PAUSE
    70: 0x91,   # KEY_SCROLLLOCK
    105: 0x25,  # KEY_LEFT
    106: 0x27,  # KEY_RIGHT
    108: 0x28,  # KEY_DOWN
    103: 0x26,  # KEY_UP
    # Letters (QWERTY physical scancodes; AZERTY letters handled + punctuation mapped below)
    30: ord("A"), 48: ord("B"), 46: ord("C"), 32: ord("D"), 18: ord("E"),
    33: ord("F"), 34: ord("G"), 35: ord("H"), 23: ord("I"), 36: ord("J"),
    37: ord("K"), 38: ord("L"), 50: ord("M"), 49: ord("N"), 24: ord("O"),
    25: ord("P"), 16: ord("Q"), 19: ord("R"), 31: ord("S"), 20: ord("T"),
    22: ord("U"), 47: ord("V"), 17: ord("W"), 45: ord("X"), 21: ord("Y"),
    44: ord("Z"),
    # Top-row digits
    11: ord("0"), 2: ord("1"), 3: ord("2"), 4: ord("3"), 5: ord("4"),
    6: ord("5"), 7: ord("6"), 8: ord("7"), 9: ord("8"), 10: ord("9"),
    # Punctuation scancodes: QWERTY physical defaults in EVDEV_TO_VK, AZERTY overrides below
    39: 0xBE,   # KEY_SEMICOLON (`;` on QWERTY -> VK_OEM_PERIOD used by `Alt+;`)
    52: 0xBF,   # KEY_DOT (`.` / `>` on QWERTY, `:` / `/` on AZERTY)
    51: 0xBC,   # KEY_COMMA (`,` on QWERTY)
    53: 0xDF,   # KEY_SLASH (`/` / `?` on QWERTY, `!` / `§` on AZERTY)
    40: 0xDE,   # KEY_APOSTROPHE (`'` on QWERTY)
    41: 0xC0,   # KEY_GRAVE (`` ` `` on QWERTY)
    13: 0xBB,   # KEY_EQUAL (`=`)
    12: 0xBD,   # KEY_MINUS (`-` on QWERTY)
    26: 0xDB,   # KEY_LEFTBRACE (`[` on QWERTY)
    27: 0xDD,   # KEY_RIGHTBRACE (`]` on QWERTY)
    43: 0xDC,   # KEY_BACKSLASH (`\` on QWERTY)
    # Function keys F1..F24
    59: 0x70, 60: 0x71, 61: 0x72, 62: 0x73, 63: 0x74, 64: 0x75,
    65: 0x76, 66: 0x77, 67: 0x78, 68: 0x79, 87: 0x7A, 88: 0x7B,
    183: 0x7C, 184: 0x7D, 185: 0x7E, 186: 0x7F, 187: 0x80, 188: 0x81,
    189: 0x82, 190: 0x83, 191: 0x84, 192: 0x85, 193: 0x86, 194: 0x87,
    # Mouse buttons (`BTN_MIDDLE`, `BTN_SIDE` / Mouse4, `BTN_EXTRA` / Mouse5)
    274: 0x04,
    275: 0x05,
    276: 0x06,
}

# AZERTY physical scancode overrides when keyboard_layout == "azerty"
EVDEV_AZERTY_OVERRIDES: Dict[int, int] = {
    16: ord("A"),  # physical Q -> A
    17: ord("Z"),  # physical W -> Z
    30: ord("Q"),  # physical A -> Q
    44: ord("W"),  # physical Z -> W
    39: ord("M"),  # physical ; -> M
    12: 0xDB,      # physical - -> `)` on AZERTY
    41: 0xDE,      # physical ` -> `²` on AZERTY
    50: 0xBC,      # physical M -> `,` / `?` on AZERTY
    51: 0xBE,      # `;` / `.`
    52: 0xBF,      # `:` / `/`
    53: 0xDF,      # `!` / `§`
}

_suppress_self_until: float = 0.0
_active_layout: str = "azerty"
_uinput_lock = threading.Lock()
_uinput_dev: Any = None


def _has_uinput_write_access() -> bool:
    try:
        return os.path.exists("/dev/uinput") and os.access("/dev/uinput", os.W_OK)
    except Exception:
        return False


def _get_uinput_keyboard() -> Any:
    """Lazy-initializes a kernel-level `evdev.UInput` virtual keyboard when `/dev/uinput` is writable.
    Le paquet n'accorde plus cet accès (ancienne règle udev `uaccess` retirée) ;
    ce chemin ne sert que si l'administrateur l'a ouvert lui-même."""
    global _uinput_dev
    if not _has_uinput_write_access():
        return None
    with _uinput_lock:
        if _uinput_dev is not None:
            return _uinput_dev
        try:
            import evdev
            from evdev import ecodes

            cap = {
                ecodes.EV_KEY: [
                    ecodes.KEY_LEFTCTRL,
                    ecodes.KEY_RIGHTCTRL,
                    ecodes.KEY_LEFTSHIFT,
                    ecodes.KEY_RIGHTSHIFT,
                    ecodes.KEY_LEFTALT,
                    ecodes.KEY_RIGHTALT,
                    ecodes.KEY_V,
                    ecodes.KEY_C,
                    ecodes.KEY_N,
                    ecodes.KEY_ENTER,
                    ecodes.KEY_BACKSPACE,
                    ecodes.KEY_LEFT,
                ]
            }
            _uinput_dev = evdev.UInput(cap, name="Kaona Speech Virtual Keyboard")
            time.sleep(0.04)  # Let compositor register the new libinput keyboard device
            return _uinput_dev
        except Exception:
            _uinput_dev = None
            return None


def _uinput_emit_combo(mods: List[int], keycode: int, repeats: int = 1, clear_mods: bool = True) -> bool:
    ui = _get_uinput_keyboard()
    if ui is None:
        return False
    try:
        from evdev import ecodes

        with _uinput_lock:
            if clear_mods:
                for m in (
                    ecodes.KEY_LEFTCTRL,
                    ecodes.KEY_RIGHTCTRL,
                    ecodes.KEY_LEFTALT,
                    ecodes.KEY_RIGHTALT,
                    ecodes.KEY_LEFTSHIFT,
                    ecodes.KEY_RIGHTSHIFT,
                ):
                    ui.write(ecodes.EV_KEY, m, 0)
                ui.syn()
            for m in mods:
                ui.write(ecodes.EV_KEY, m, 1)
            if mods:
                ui.syn()
            for idx in range(max(1, repeats)):
                ui.write(ecodes.EV_KEY, keycode, 1)
                ui.syn()
                ui.write(ecodes.EV_KEY, keycode, 0)
                ui.syn()
                if repeats > 1 and idx % 12 == 11:
                    time.sleep(0.0015)
            for m in reversed(mods):
                ui.write(ecodes.EV_KEY, m, 0)
            if mods:
                ui.syn()
        return True
    except Exception:
        return False


def set_keyboard_layout_hint(layout: str) -> None:
    global _active_layout
    _active_layout = "azerty" if str(layout or "").lower().startswith("az") else "qwerty"


def is_wayland_session() -> bool:
    st = (os.environ.get("XDG_SESSION_TYPE") or "").strip().lower()
    if st == "wayland":
        return True
    return bool(os.environ.get("WAYLAND_DISPLAY"))


def _user_in_input_group() -> bool:
    try:
        import grp

        return grp.getgrnam("input").gr_gid in os.getgroups()
    except Exception:
        return False


def has_evdev_input_access() -> bool:
    try:
        paths = sorted(glob.glob("/dev/input/event*"))
        if not paths:
            return False
        return any(os.access(p, os.R_OK) for p in paths)
    except Exception:
        return False


def inspect_linux_environment() -> Dict[str, Any]:
    wayland = is_wayland_session()
    desktop = (os.environ.get("XDG_CURRENT_DESKTOP") or os.environ.get("DESKTOP_SESSION") or "Linux").strip()
    evdev_ok = has_evdev_input_access()
    has_wl_clip = bool(shutil.which("wl-copy") and shutil.which("wl-paste"))
    has_xclip = bool(shutil.which("xclip") or shutil.which("xsel"))
    has_wtype = bool(shutil.which("wtype"))
    has_ydotool = bool(shutil.which("ydotool"))
    has_xdotool = bool(shutil.which("xdotool"))
    uinput_ok = _has_uinput_write_access()
    has_pipewire = bool(shutil.which("parec") or shutil.which("pw-cat") or shutil.which("pactl") or shutil.which("wpctl"))
    has_ocr = bool(shutil.which("tesseract"))

    clipboard_ok = has_wl_clip if wayland else (has_xclip or has_wl_clip)
    # GNOME (Mutter) n'implémente pas le protocole virtual-keyboard dont `wtype` a besoin : sur
    # GNOME Wayland, `wtype` installé ne suffit pas à coller.
    is_gnome = "gnome" in desktop.lower()
    wtype_usable = has_wtype and not is_gnome
    paste_ok = (uinput_ok or wtype_usable or has_ydotool) if wayland else (has_xdotool or True)
    hotkeys_ok = evdev_ok or (not wayland)
    in_input_group = _user_in_input_group()

    missing_pkgs: List[str] = []
    if wayland:
        if not has_wl_clip:
            missing_pkgs.append("wl-clipboard")
        if not has_wtype:
            missing_pkgs.append("wtype")
        if not shutil.which("grim"):
            missing_pkgs.append("grim")
    else:
        if not has_xclip:
            missing_pkgs.append("xclip")
        if not has_xdotool:
            missing_pkgs.append("xdotool")
    if not shutil.which("wmctrl"):
        missing_pkgs.append("wmctrl")
    if not has_ocr:
        missing_pkgs.append("tesseract-ocr tesseract-ocr-fra")

    apt_cmd = f"sudo apt install -y {' '.join(missing_pkgs)}" if missing_pkgs else ""
    # On ne conseille plus jamais le groupe `input` (lecture de toutes les frappes par
    # tout programme, de façon permanente). On aide au contraire à en sortir.
    leave_input_group_cmd = "sudo gpasswd -d $USER input" if in_input_group else ""

    return {
        "platform": "linux",
        "session_type": "wayland" if wayland else "x11",
        "desktop": desktop,
        "hotkeys_ok": hotkeys_ok,
        "evdev_input_access": evdev_ok,
        "in_input_group": in_input_group,
        "clipboard_ok": clipboard_ok,
        "paste_ok": paste_ok,
        "system_audio_loopback": has_pipewire,
        "ocr_available": has_ocr,
        "tools": {
            "wl_clipboard": has_wl_clip,
            "xclip": has_xclip,
            "wtype": has_wtype,
            "ydotool": has_ydotool,
            "xdotool": has_xdotool,
            "pipewire_pulse": has_pipewire,
            "tesseract": has_ocr,
        },
        "setup_commands": {
            "apt": apt_cmd,
            "leave_input_group": leave_input_group_cmd,
        },
    }


def _mark_self_inject(duration_sec: float = 0.085) -> None:
    global _suppress_self_until
    _suppress_self_until = max(_suppress_self_until, time.monotonic() + duration_sec)


def get_clipboard() -> Optional[str]:
    try:
        if is_wayland_session() and shutil.which("wl-paste"):
            res = subprocess.run(
                ["wl-paste", "--no-newline"],
                capture_output=True,
                text=True,
                timeout=1.2,
            )
            if res.returncode == 0:
                return res.stdout
        if shutil.which("xclip"):
            res = subprocess.run(
                ["xclip", "-selection", "clipboard", "-o"],
                capture_output=True,
                text=True,
                timeout=1.2,
            )
            if res.returncode == 0:
                return res.stdout
        if shutil.which("xsel"):
            res = subprocess.run(
                ["xsel", "--clipboard", "--output"],
                capture_output=True,
                text=True,
                timeout=1.2,
            )
            if res.returncode == 0:
                return res.stdout
    except Exception:
        pass
    return None


def get_primary_selection() -> Optional[str]:
    """Reads highlighted mouse selection on Wayland/X11 without touching Ctrl+C or clipboard."""
    try:
        if is_wayland_session() and shutil.which("wl-paste"):
            res = subprocess.run(
                ["wl-paste", "--primary", "--no-newline"],
                capture_output=True,
                text=True,
                timeout=0.8,
            )
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout
        if shutil.which("xclip"):
            res = subprocess.run(
                ["xclip", "-selection", "primary", "-o"],
                capture_output=True,
                text=True,
                timeout=0.8,
            )
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout
        if shutil.which("xsel"):
            res = subprocess.run(
                ["xsel", "--primary", "--output"],
                capture_output=True,
                text=True,
                timeout=0.8,
            )
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout
    except Exception:
        pass
    return None


def set_clipboard(text: str) -> bool:
    data = (text or "").encode("utf-8")
    try:
        if is_wayland_session() and shutil.which("wl-copy"):
            proc = subprocess.Popen(["wl-copy"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            proc.communicate(input=data, timeout=1.5)
            if proc.returncode == 0:
                return True
        if shutil.which("xclip"):
            proc = subprocess.Popen(
                ["xclip", "-selection", "clipboard", "-i"],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            proc.communicate(input=data, timeout=1.5)
            if proc.returncode == 0:
                return True
        if shutil.which("xsel"):
            proc = subprocess.Popen(
                ["xsel", "--clipboard", "--input"],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            proc.communicate(input=data, timeout=1.5)
            if proc.returncode == 0:
                return True
    except Exception:
        pass
    return False


def snapshot_clipboard_payload() -> Dict[str, Any]:
    """Snapshots either `image/png` binary bytes or UTF-8 text on Wayland/X11 so screenshots
    in the user's clipboard are never lost when Kaona pastes dictated text."""
    wayland = is_wayland_session()
    try:
        if wayland and shutil.which("wl-paste"):
            types_res = subprocess.run(["wl-paste", "--list-types"], capture_output=True, text=True, timeout=0.8)
            mimes = [m.strip() for m in (types_res.stdout or "").splitlines() if m.strip()] if types_res.returncode == 0 else []
            for img_mime in ("image/png", "image/jpeg", "image/webp"):
                if img_mime in mimes:
                    raw = subprocess.run(["wl-paste", "--type", img_mime], capture_output=True, timeout=1.2)
                    if raw.returncode == 0 and raw.stdout:
                        return {"kind": "binary", "mime": img_mime, "data": raw.stdout}
        elif shutil.which("xclip"):
            t_res = subprocess.run(
                ["xclip", "-selection", "clipboard", "-t", "TARGETS", "-o"],
                capture_output=True,
                text=True,
                timeout=0.8,
            )
            targets = [m.strip() for m in (t_res.stdout or "").splitlines() if m.strip()] if t_res.returncode == 0 else []
            if "image/png" in targets:
                raw = subprocess.run(
                    ["xclip", "-selection", "clipboard", "-t", "image/png", "-o"],
                    capture_output=True,
                    timeout=1.2,
                )
                if raw.returncode == 0 and raw.stdout:
                    return {"kind": "binary", "mime": "image/png", "data": raw.stdout}
    except Exception:
        pass
    return {"kind": "text", "text": get_clipboard()}


def restore_clipboard_payload(snap: Optional[Dict[str, Any]], expected_text: Optional[str] = None) -> None:
    """Restores a previously snapshotted clipboard unless the user copied new content in the meantime."""
    if not snap:
        return
    if expected_text is not None:
        cur = get_clipboard()
        if cur is not None and cur != expected_text:
            return
    kind = snap.get("kind")
    if kind == "binary" and snap.get("data") and snap.get("mime"):
        mime = str(snap["mime"])
        data = bytes(snap["data"])
        try:
            if is_wayland_session() and shutil.which("wl-copy"):
                proc = subprocess.Popen(
                    ["wl-copy", "--type", mime],
                    stdin=subprocess.PIPE,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                proc.communicate(input=data, timeout=1.5)
                return
            if shutil.which("xclip"):
                proc = subprocess.Popen(
                    ["xclip", "-selection", "clipboard", "-t", mime, "-i"],
                    stdin=subprocess.PIPE,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                proc.communicate(input=data, timeout=1.5)
                return
        except Exception:
            return
    old_text = snap.get("text") if "text" in snap else snap.get(0)
    if old_text is not None:
        set_clipboard(str(old_text))


def activate_window(win_id: Optional[int]) -> None:
    if not win_id:
        return
    try:
        if shutil.which("xdotool"):
            subprocess.run(
                ["xdotool", "windowactivate", "--sync", str(int(win_id))],
                capture_output=True,
                timeout=1.0,
            )
            time.sleep(0.03)
    except Exception:
        pass


def send_paste(is_terminal: bool = False) -> bool:
    """Dispatches Ctrl+V (or Ctrl+Shift+V in Linux terminals) on Wayland or X11,
    clearing held PTT modifiers first so target apps receive a clean paste."""
    _mark_self_inject(0.12)
    wayland = is_wayland_session()
    try:
        if wayland and shutil.which("wtype"):
            cmd = (
                ["wtype", "-m", "alt", "-M", "ctrl", "-M", "shift", "-k", "v", "-m", "shift", "-m", "ctrl"]
                if is_terminal
                else ["wtype", "-m", "alt", "-m", "shift", "-M", "ctrl", "-k", "v", "-m", "ctrl"]
            )
            if subprocess.run(cmd, capture_output=True, timeout=1.5).returncode == 0:
                return True
        if _has_uinput_write_access():
            # 29 = KEY_LEFTCTRL, 42 = KEY_LEFTSHIFT, 47 = KEY_V
            mods = [29, 42] if is_terminal else [29]
            if _uinput_emit_combo(mods, 47, repeats=1, clear_mods=True):
                return True
        if wayland and shutil.which("ydotool"):
            # Release right-ctrl/alt first (97:0, 56:0, 100:0), then 29=LEFTCTRL, 42=LEFTSHIFT, 47=V
            seq = (
                ["97:0", "56:0", "100:0", "29:1", "42:1", "47:1", "47:0", "42:0", "29:0"]
                if is_terminal
                else ["97:0", "56:0", "100:0", "42:0", "29:1", "47:1", "47:0", "29:0"]
            )
            if subprocess.run(["ydotool", "key", *seq], capture_output=True, timeout=1.5).returncode == 0:
                return True
        if shutil.which("xdotool"):
            combo = "ctrl+shift+v" if is_terminal else "ctrl+v"
            if subprocess.run(["xdotool", "key", "--clearmodifiers", combo], capture_output=True, timeout=1.5).returncode == 0:
                return True
        # Final X11 fallback via pynput
        from pynput.keyboard import Controller, Key
        kb = Controller()
        with kb.pressed(Key.ctrl):
            if is_terminal:
                with kb.pressed(Key.shift):
                    kb.tap("v")
            else:
                kb.tap("v")
        return True
    except Exception:
        return False


def send_copy() -> bool:
    _mark_self_inject(0.12)
    wayland = is_wayland_session()
    try:
        if wayland and shutil.which("wtype"):
            if subprocess.run(["wtype", "-M", "ctrl", "-k", "c", "-m", "ctrl"], capture_output=True, timeout=1.2).returncode == 0:
                return True
        if _has_uinput_write_access():
            if _uinput_emit_combo([29], 46, repeats=1, clear_mods=True):
                return True
        if wayland and shutil.which("ydotool"):
            if subprocess.run(["ydotool", "key", "29:1", "46:1", "46:0", "29:0"], capture_output=True, timeout=1.2).returncode == 0:
                return True
        if shutil.which("xdotool"):
            if subprocess.run(["xdotool", "key", "--clearmodifiers", "ctrl+c"], capture_output=True, timeout=1.2).returncode == 0:
                return True
        from pynput.keyboard import Controller, Key
        kb = Controller()
        with kb.pressed(Key.ctrl):
            kb.tap("c")
        return True
    except Exception:
        return False


def select_left_chars(char_count: int) -> None:
    count = min(max(0, int(char_count)), 650)
    if count <= 0:
        return
    _mark_self_inject(max(0.25, 0.12 + count * 0.004))
    wayland = is_wayland_session()
    try:
        if wayland and shutil.which("wtype"):
            args = ["wtype", "-m", "ctrl", "-m", "alt", "-M", "shift"]
            for _ in range(count):
                args.extend(["-k", "Left"])
            args.extend(["-m", "shift"])
            if subprocess.run(args, capture_output=True, timeout=2.5).returncode == 0:
                return
        if _has_uinput_write_access():
            # 42 = KEY_LEFTSHIFT, 105 = KEY_LEFT
            if _uinput_emit_combo([42], 105, repeats=count, clear_mods=True):
                return
        if wayland and shutil.which("ydotool"):
            seq = ["29:0", "97:0", "56:0", "100:0", "42:1"]
            for _ in range(count):
                seq.extend(["105:1", "105:0"])
            seq.append("42:0")
            if subprocess.run(["ydotool", "key", *seq], capture_output=True, timeout=2.5).returncode == 0:
                return
        if shutil.which("xdotool"):
            if subprocess.run(
                ["xdotool", "key", "--clearmodifiers", "--repeat", str(count), "--delay", "2", "Shift+Left"],
                capture_output=True,
                timeout=3.0,
            ).returncode == 0:
                return
        from pynput.keyboard import Controller, Key
        kb = Controller()
        with kb.pressed(Key.shift):
            for _ in range(count):
                kb.tap(Key.left)
    except Exception:
        pass


def send_backspaces(char_count: int) -> None:
    """Deletes `char_count` characters left of caret on Wayland (`wtype`/`uinput`/`ydotool`) or X11 (`xdotool`/`pynput`),
    clearing held modifiers first so PTT keys never turn BackSpace into word-delete."""
    count = min(max(0, int(char_count)), 1200)
    if count <= 0:
        return
    _mark_self_inject(max(0.25, 0.12 + count * 0.004))
    wayland = is_wayland_session()
    try:
        if wayland and shutil.which("wtype"):
            rem = count
            wtype_ok = True
            while rem > 0:
                batch = min(rem, 250)
                args = ["wtype", "-m", "ctrl", "-m", "alt", "-m", "shift"]
                for _ in range(batch):
                    args.extend(["-k", "BackSpace"])
                if subprocess.run(args, capture_output=True, timeout=2.0).returncode != 0:
                    wtype_ok = False
                    break
                rem -= batch
            if wtype_ok:
                return
        if _has_uinput_write_access():
            # 14 = KEY_BACKSPACE
            if _uinput_emit_combo([], 14, repeats=count, clear_mods=True):
                return
        if wayland and shutil.which("ydotool"):
            rem = count
            ydo_ok = True
            while rem > 0:
                batch = min(rem, 200)
                seq = ["29:0", "97:0", "56:0", "100:0", "42:0"]
                for _ in range(batch):
                    seq.extend(["14:1", "14:0"])
                if subprocess.run(["ydotool", "key", *seq], capture_output=True, timeout=2.0).returncode != 0:
                    ydo_ok = False
                    break
                rem -= batch
            if ydo_ok:
                return
        if shutil.which("xdotool"):
            if subprocess.run(
                ["xdotool", "key", "--clearmodifiers", "--repeat", str(count), "--delay", "2", "BackSpace"],
                capture_output=True,
                timeout=3.0,
            ).returncode == 0:
                return
        from pynput.keyboard import Controller, Key
        kb = Controller()
        for _ in range(count):
            kb.tap(Key.backspace)
    except Exception:
        pass


class LinuxEventTap:
    """Global non-blocking key & mouse shortcut listener for Ubuntu (`evdev` primary, `pynput` X11 fallback)."""

    def __init__(
        self,
        on_key: Callable[[int, bool], None],
        on_action: Optional[Callable[[str, bool], None]] = None,
        settings_getter: Optional[Callable[[], Dict[str, Any]]] = None,
        on_actions_reset: Optional[Callable[[], None]] = None,
    ):
        self.on_key = on_key
        # Sous Wayland, raccourcis par le portail GlobalShortcuts (actions, pas touches).
        self.on_action = on_action
        self._settings_getter = settings_getter or (lambda: {})
        self._on_actions_reset = on_actions_reset
        self._stop_event = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._pynput_kb = None
        self._pynput_mouse = None
        self.backend_used: str = "unstarted"
        self.portal_status: Dict[str, Any] = {"state": "not_tried"}

    def start(self) -> None:
        if self._thread and self._thread.is_alive():
            return
        self._stop_event.clear()
        self._thread = threading.Thread(target=self._run_loop, name="LinuxKeyTap", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        self._release_actions()
        for lst in (self._pynput_kb, self._pynput_mouse):
            if lst is not None:
                try:
                    lst.stop()
                except Exception:
                    pass

    def _emit(self, vk: int, is_down: bool) -> None:
        if time.monotonic() < _suppress_self_until:
            return
        try:
            self.on_key(vk, is_down)
        except Exception:
            pass

    def _run_loop(self) -> None:
        # Wayland : portail d'abord ; evdev seulement si l'administrateur a lui-même ouvert /dev/input.
        if self._try_run_portal():
            return
        if self._stop_event.is_set():
            return
        if self._try_run_evdev():
            return
        self._run_pynput_fallback()

    def _release_actions(self) -> None:
        if self._on_actions_reset is not None:
            try:
                self._on_actions_reset()
            except Exception:
                pass

    def _try_run_portal(self) -> bool:
        if self.on_action is None or not is_wayland_session():
            return False
        try:
            from .portal_shortcuts import (
                GlobalShortcutsSession,
                JeepneyTransport,
                PortalError,
                build_shortcut_list,
            )
        except Exception as e:
            self.portal_status = {"state": "unavailable", "detail": f"Module portail indisponible : {e}"}
            return False
        try:
            transport = JeepneyTransport()
        except Exception as e:
            self.portal_status = {"state": "unavailable", "detail": f"Bus D-Bus de session inaccessible : {e}"}
            return False

        french = (os.environ.get("LANG") or os.environ.get("LANGUAGE") or "").lower().startswith("fr")
        session = GlobalShortcutsSession(transport)
        bound = False
        try:
            self.portal_status = {"state": "binding", "detail": "En attente de ta validation dans la fenêtre du bureau"}
            ids = session.open(build_shortcut_list(self._settings_getter() or {}, french))
            bound = True
            self.backend_used = "portal"
            self.portal_status = {"state": "bound", "bound": ids, "version": session.version}
            print(f"[linux] Raccourcis globaux actifs via le portail GlobalShortcuts ({len(ids)} liés).", flush=True)

            def _forward(action_id: str, pressed: bool) -> None:
                # Pas de filtre `_suppress_self_until` : un relâchement perdu laisserait le micro ouvert.
                try:
                    self.on_action(action_id, pressed)  # type: ignore[misc]
                except Exception:
                    pass

            session.listen(_forward, self._stop_event)
            return True
        except PortalError as e:
            self.portal_status = {"state": e.state, "detail": e.detail}
            print(f"[linux] Portail GlobalShortcuts : {e.detail}", flush=True)
            return False
        except Exception as e:
            self.portal_status = {"state": "lost" if bound else "error", "detail": str(e)}
            print(f"[linux] Portail GlobalShortcuts interrompu : {e}", flush=True)
            return False
        finally:
            self._release_actions()
            if self.backend_used == "portal" and not self._stop_event.is_set():
                self.backend_used = "unstarted"
            transport.close()

    def _try_run_evdev(self) -> bool:
        try:
            import evdev
            from evdev import ecodes
        except Exception:
            return False

        def _open_input_devices() -> List[Any]:
            opened = []
            for path in evdev.list_devices():
                try:
                    dev = evdev.InputDevice(path)
                    caps = dev.capabilities()
                    if ecodes.EV_KEY in caps:
                        keys = set(caps[ecodes.EV_KEY])
                        # Keyboard (has Space/Enter/Ctrl) or Mouse with side/middle buttons
                        if (ecodes.KEY_SPACE in keys and ecodes.KEY_ENTER in keys) or (274 in keys or 275 in keys):
                            opened.append(dev)
                        else:
                            dev.close()
                    else:
                        dev.close()
                except Exception:
                    continue
            return opened

        devices = _open_input_devices()
        if not devices:
            return False

        self.backend_used = "evdev"
        print(f"[linux] Raccourcis globaux actifs via evdev ({len(devices)} périphériques).", flush=True)
        sel = selectors.DefaultSelector()
        for d in devices:
            sel.register(d, selectors.EVENT_READ)

        last_rescan = time.monotonic()
        try:
            while not self._stop_event.is_set():
                events = sel.select(timeout=0.5)
                for key, _ in events:
                    dev = key.fileobj
                    try:
                        for ev in dev.read():
                            if ev.type == ecodes.EV_KEY and ev.value in (0, 1):
                                code = int(ev.code)
                                vk = (
                                    EVDEV_AZERTY_OVERRIDES.get(code)
                                    if _active_layout == "azerty" and code in EVDEV_AZERTY_OVERRIDES
                                    else EVDEV_TO_VK.get(code)
                                )
                                if vk is not None:
                                    self._emit(vk, ev.value == 1)
                    except OSError:
                        try:
                            sel.unregister(dev)
                            dev.close()
                        except Exception:
                            pass

                # Periodically rescan every 12s in case a USB keyboard/mouse was plugged in
                if time.monotonic() - last_rescan >= 12.0:
                    last_rescan = time.monotonic()
                    known_paths = {k.fileobj.path for k in sel.get_map().values()}
                    for path in evdev.list_devices():
                        if path in known_paths:
                            continue
                        try:
                            dev = evdev.InputDevice(path)
                            caps = dev.capabilities()
                            if ecodes.EV_KEY in caps:
                                keys = set(caps[ecodes.EV_KEY])
                                if (ecodes.KEY_SPACE in keys and ecodes.KEY_ENTER in keys) or (274 in keys or 275 in keys):
                                    sel.register(dev, selectors.EVENT_READ)
                                else:
                                    dev.close()
                            else:
                                dev.close()
                        except Exception:
                            pass
        finally:
            for k in list(sel.get_map().values()):
                try:
                    k.fileobj.close()
                except Exception:
                    pass
            sel.close()
        return True

    def _run_pynput_fallback(self) -> None:
        try:
            from pynput import keyboard, mouse
        except Exception as e:
            print(f"[linux] Impossible de démarrer l'écoute clavier (evdev & pynput indisponibles: {e})", flush=True)
            return

        if is_wayland_session():
            print(
                "[linux] Session Wayland : raccourcis globaux indisponibles (Kaona Speech ne demande plus "
                "l'accès à /dev/input, qui exposerait toutes les frappes à tout programme). Repli pynput : "
                "seules les fenêtres XWayland reçoivent les raccourcis.",
                flush=True,
            )

        key_map = {
            keyboard.Key.ctrl_l: 0xA2,
            keyboard.Key.ctrl_r: 0xA3,
            keyboard.Key.ctrl: 0xA2,
            keyboard.Key.shift_l: 0xA0,
            keyboard.Key.shift_r: 0xA1,
            keyboard.Key.shift: 0xA0,
            keyboard.Key.alt_l: 0xA4,
            keyboard.Key.alt_r: 0xA5,
            keyboard.Key.alt_gr: 0xA5,
            keyboard.Key.alt: 0xA4,
            keyboard.Key.cmd_l: 0x5B,
            keyboard.Key.cmd_r: 0x5C,
            keyboard.Key.cmd: 0x5B,
            keyboard.Key.esc: 0x1B,
            keyboard.Key.space: 0x20,
            keyboard.Key.tab: 0x09,
            keyboard.Key.caps_lock: 0x14,
            keyboard.Key.insert: 0x2D,
        }
        for idx in range(1, 25):
            fk = getattr(keyboard.Key, f"f{idx}", None)
            if fk is not None:
                key_map[fk] = 0x6F + idx

        punct_char_to_vk = {
            ":": 0xBF, "/": 0xBF,
            ";": 0xBE, ".": 0xBE,
            "!": 0xDF, "§": 0xDF,
            ",": 0xBC, "?": 0xBC,
            "²": 0xDE, "=": 0xBB,
        }

        def _resolve_pynput_vk(k: Any) -> Optional[int]:
            if k in key_map:
                return key_map[k]
            ch = getattr(k, "char", None)
            if isinstance(ch, str) and len(ch) == 1:
                if ch.isalnum():
                    return ord(ch.upper())
                if ch in punct_char_to_vk:
                    return punct_char_to_vk[ch]
            return None

        def _on_press(k: Any) -> None:
            vk = _resolve_pynput_vk(k)
            if vk is not None:
                self._emit(vk, True)

        def _on_release(k: Any) -> None:
            vk = _resolve_pynput_vk(k)
            if vk is not None:
                self._emit(vk, False)

        def _on_click(_x: int, _y: int, button: Any, pressed: bool) -> None:
            btn_name = getattr(button, "name", "")
            if btn_name == "middle":
                self._emit(0x04, bool(pressed))
            elif btn_name in ("x1", "button8"):
                self._emit(0x05, bool(pressed))
            elif btn_name in ("x2", "button9"):
                self._emit(0x06, bool(pressed))

        self.backend_used = "pynput"
        self._pynput_kb = keyboard.Listener(on_press=_on_press, on_release=_on_release)
        self._pynput_mouse = mouse.Listener(on_click=_on_click)
        self._pynput_kb.start()
        self._pynput_mouse.start()
        while not self._stop_event.is_set():
            time.sleep(0.5)
