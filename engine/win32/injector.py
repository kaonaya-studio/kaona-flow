import ctypes
from ctypes import wintypes
import difflib
import re
import threading
import time
import unicodedata
from typing import Any, Callable, Dict, List, Optional, Set, Tuple

import win32clipboard
import win32con

from .context import try_read_uia_selection_and_context
from .uipi_bridge import get_uipi_bridge_status, is_current_process_elevated, is_hwnd_elevated, paste_via_uipi_bridge
from ..brain.lexicon import COMMON_FRENCH_STOPWORDS, FRENCH_GRAMMAR_NON_SUBAPPS, phonetic_fr_key
from engine.shared.cursor_text import (  # noqa: F401  (re-exported for callers of this module)
    ALWAYS_PROPER_NOUNS,
    format_text_for_cursor_context,
    _PUNCT_STRIP,
    _FRENCH_INFLECTION_SUFFIXES,
    _FRENCH_ALT_PAIRS,
    _strip_url_scheme_and_path,
    _extract_clean_tokens,
    _is_stopword_or_compound,
    _is_proper_or_tech_term,
    _is_grammatical_inflection,
    _is_valid_correction_pair,
    _match_tokens_diff,
)

user32 = ctypes.windll.user32

# Win32 SendInput structures
INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_EXTENDEDKEY = 0x0001

VK_SHIFT = 0x10
VK_LSHIFT = 0xA0
VK_RSHIFT = 0xA1
VK_CONTROL = 0x11
VK_LCONTROL = 0xA2
VK_RCONTROL = 0xA3
VK_MENU = 0x12
VK_LMENU = 0xA4
VK_RMENU = 0xA5
VK_LWIN = 0x5B
VK_RWIN = 0x5C
VK_INSERT = 0x2D
VK_C = 0x43
VK_V = 0x56

ULONG_PTR = wintypes.WPARAM


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", wintypes.DWORD),
        ("wParamL", wintypes.WORD),
        ("wParamH", wintypes.WORD),
    ]


class _INPUTunion(ctypes.Union):
    _fields_ = [
        ("mi", MOUSEINPUT),
        ("ki", KEYBDINPUT),
        ("hi", HARDWAREINPUT),
    ]


class INPUT(ctypes.Structure):
    _fields_ = [
        ("type", wintypes.DWORD),
        ("union", _INPUTunion),
    ]


KAONA_SELF_INJECT_TAG = 0x4B414F4E


# Track last injection state for apps that don't expose UIA TextPattern
_last_injection_state: Dict[str, Any] = {
    "hwnd": 0,
    "text": "",
    "timestamp": 0.0,
    "gen_id": 0,
    "last_injected_via": "send_input",
}

_uipi_blocked_listener: Optional[Callable[[int, str], None]] = None


def register_uipi_blocked_listener(cb: Optional[Callable[[int, str], None]]) -> None:
    global _uipi_blocked_listener
    _uipi_blocked_listener = cb

# Shared post-paste keystroke activity tracker updated by GlobalHotkeyManager
post_paste_key_activity: Dict[str, float] = {
    "last_backspace_ts": 0.0,
    "last_edit_nav_ts": 0.0,
    "last_mouse_click_ts": 0.0,
    "last_enter_ts": 0.0,
    "last_char_ts": 0.0,
    "last_any_key_ts": 0.0,
}

_events_lock = threading.Lock()
_post_paste_events: List[Tuple[float, str, str]] = []
_pending_dead_accent: Dict[str, str] = {"accent": ""}
_active_observer_flush: Dict[str, Optional[Callable[[], None]]] = {"fn": None}

_DEAD_ACCENT_COMPOSE: Dict[Tuple[str, str], str] = {
    ("^", "a"): "â", ("^", "e"): "ê", ("^", "i"): "î", ("^", "o"): "ô", ("^", "u"): "û",
    ("^", "A"): "Â", ("^", "E"): "Ê", ("^", "I"): "Î", ("^", "O"): "Ô", ("^", "U"): "Û",
    ("¨", "a"): "ä", ("¨", "e"): "ë", ("¨", "i"): "ï", ("¨", "o"): "ö", ("¨", "u"): "ü", ("¨", "y"): "ÿ",
    ("¨", "A"): "Ä", ("¨", "E"): "Ë", ("¨", "I"): "Ï", ("¨", "O"): "Ö", ("¨", "U"): "Ü",
    ("`", "a"): "à", ("`", "e"): "è", ("`", "u"): "ù",
    ("`", "A"): "À", ("`", "E"): "È", ("`", "U"): "Ù",
    ("~", "n"): "ñ", ("~", "N"): "Ñ", ("~", "o"): "õ", ("~", "a"): "ã",
}


def cancel_active_auto_learn_observation() -> None:
    """
    Flushes any completed post-dictation word edit before invalidating the active observer thread
    (so if the user fixes a word like 'MATIS' -> 'Mathis' and immediately presses RightCtrl to
    dictate the next sentence, their manual correction is still captured and proposed!).
    """
    flush_fn = _active_observer_flush.get("fn")
    if flush_fn is not None:
        _active_observer_flush["fn"] = None
        try:
            flush_fn()
        except Exception:
            pass
    with _events_lock:
        _last_injection_state["gen_id"] = int(_last_injection_state.get("gen_id", 0)) + 1
        _post_paste_events.clear()
        _pending_dead_accent["accent"] = ""


def _vk_to_char(
    vk: int,
    scan_code: int = 0,
    shift_held: Optional[bool] = None,
    altgr_held: Optional[bool] = None,
) -> str:
    """
    Translates a physical virtual-key press (`vk`, `scan_code`) into the actual Unicode character
    produced by the active window's keyboard layout (e.g. French AZERTY) using Win32 `ToUnicodeEx`
    with `wFlags=4` (Windows 10/11 flag that never mutates kernel dead-key state), while supporting
    French AZERTY dead keys (`^`, `¨`, `` ` ``, `~`).
    """
    if vk in (
        0x08, 0x09, 0x0D, 0x10, 0x11, 0x12, 0x13, 0x14, 0x1B,
        0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E,
        0x5B, 0x5C, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5,
    ) or (0x70 <= vk <= 0x87):
        return ""
    try:
        fg_hwnd = user32.GetForegroundWindow()
        tid = user32.GetWindowThreadProcessId(fg_hwnd, None) if fg_hwnd else 0
        hkl = user32.GetKeyboardLayout(tid)
        state = (ctypes.c_ubyte * 256)()
        use_shift = shift_held if shift_held is not None else bool(user32.GetAsyncKeyState(0x10) & 0x8000)
        use_altgr = altgr_held if altgr_held is not None else bool(user32.GetAsyncKeyState(0xA5) & 0x8000)
        if use_shift:
            state[0x10] = 0x80
        if user32.GetKeyState(0x14) & 0x0001:
            state[0x14] = 0x01
        # RightAlt (AltGr on French AZERTY) sets Ctrl + Alt in Windows keyboard state
        if use_altgr:
            state[0x11] = 0x80
            state[0x12] = 0x80
        buf = ctypes.create_unicode_buffer(8)
        res = user32.ToUnicodeEx(vk, scan_code, state, buf, 8, 4, hkl)
        if res < 0:
            dead_ch = buf.value[:1]
            if dead_ch in ("^", "¨", "`", "~"):
                _pending_dead_accent["accent"] = dead_ch
            return ""
        if res > 0:
            ch = buf.value
            if ch and ch.isprintable():
                pending = _pending_dead_accent.get("accent") or ""
                _pending_dead_accent["accent"] = ""
                if pending and len(ch) == 1:
                    return _DEAD_ACCENT_COMPOSE.get((pending, ch), pending + ch)
                return ch
    except Exception:
        pass
    return ""


def record_user_keystroke_activity(
    vk: int,
    scan_code: int = 0,
    shift_held: Optional[bool] = None,
    ctrl_held: Optional[bool] = None,
    altgr_held: Optional[bool] = None,
) -> None:
    """
    Called by GlobalHotkeyManager on physical keydowns so post-dictation Auto-Learn
    can reconstruct word corrections accurately without guessing or corrupting unrelated words.
    """
    now = time.perf_counter()
    post_paste_key_activity["last_any_key_ts"] = now

    if ctrl_held is None:
        ctrl_held = bool(
            (user32.GetAsyncKeyState(0x11) & 0x8000)
            and not (user32.GetAsyncKeyState(0xA5) & 0x8000)
        )
    if shift_held is None:
        shift_held = bool(user32.GetAsyncKeyState(0x10) & 0x8000)
    in_watch_window = (now - _last_injection_state.get("timestamp", 0.0)) <= 48.0

    if vk == 0x08:  # VK_BACK
        _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_backspace_ts"] = now
        post_paste_key_activity["last_edit_nav_ts"] = now
        if in_watch_window:
            with _events_lock:
                _post_paste_events.append((now, "CTRL_BS" if ctrl_held else "BS", ""))
    elif vk == 0x2E:  # VK_DELETE
        _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_backspace_ts"] = now
        post_paste_key_activity["last_edit_nav_ts"] = now
        if in_watch_window:
            with _events_lock:
                _post_paste_events.append((now, "CTRL_DEL" if ctrl_held else "DEL", ""))
    elif vk == 0x25:  # VK_LEFT
        _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_edit_nav_ts"] = now
        if in_watch_window:
            kind = (
                "CTRL_SHIFT_LEFT" if (ctrl_held and shift_held)
                else "CTRL_LEFT" if ctrl_held
                else "SHIFT_LEFT" if shift_held
                else "LEFT"
            )
            with _events_lock:
                _post_paste_events.append((now, kind, ""))
    elif vk == 0x27:  # VK_RIGHT
        _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_edit_nav_ts"] = now
        if in_watch_window:
            kind = (
                "CTRL_SHIFT_RIGHT" if (ctrl_held and shift_held)
                else "CTRL_RIGHT" if ctrl_held
                else "SHIFT_RIGHT" if shift_held
                else "RIGHT"
            )
            with _events_lock:
                _post_paste_events.append((now, kind, ""))
    elif vk in (0x24, 0x23):  # VK_HOME, VK_END
        _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_edit_nav_ts"] = now
        if in_watch_window:
            base = "HOME" if vk == 0x24 else "END"
            kind = f"SHIFT_{base}" if shift_held else base
            with _events_lock:
                _post_paste_events.append((now, kind, ""))
    elif vk in (0x26, 0x28, 0x21, 0x22, 0x09):  # UP, DOWN, PGUP, PGDN, TAB -> vertical/focus jump
        _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_edit_nav_ts"] = now
        if in_watch_window:
            with _events_lock:
                _post_paste_events.append((now, "UNTRACKED_NAV", ""))
    elif vk == 0x0D:  # VK_RETURN
        _pending_dead_accent["accent"] = ""
        if not shift_held:
            post_paste_key_activity["last_enter_ts"] = now
            if in_watch_window:
                with _events_lock:
                    _post_paste_events.append((now, "ENTER", ""))
        else:
            if in_watch_window:
                with _events_lock:
                    _post_paste_events.append((now, "CHAR", "\n"))
    elif ctrl_held:
        _pending_dead_accent["accent"] = ""
        if in_watch_window:
            if vk == 0x41:  # Ctrl+A
                post_paste_key_activity["last_edit_nav_ts"] = now
                with _events_lock:
                    _post_paste_events.append((now, "CTRL_A", ""))
            elif vk in (0x5A, 0x59, 0x56, 0x58):  # Ctrl+Z, Ctrl+Y, Ctrl+V, Ctrl+X
                with _events_lock:
                    _post_paste_events.append((now, "UNTRACKED_CMD", ""))
    else:
        ch = _vk_to_char(vk, scan_code, shift_held=shift_held, altgr_held=altgr_held)
        if ch:
            if ch != " ":
                post_paste_key_activity["last_char_ts"] = now
            if in_watch_window:
                with _events_lock:
                    _post_paste_events.append((now, "CHAR", ch))


def _make_key_input(vk: int, key_up: bool = False, extended: bool = False) -> INPUT:
    flags = (KEYEVENTF_KEYUP if key_up else 0) | (KEYEVENTF_EXTENDEDKEY if extended else 0)
    inp = INPUT()
    inp.type = INPUT_KEYBOARD
    inp.union.ki = KEYBDINPUT(wVk=vk, wScan=0, dwFlags=flags, time=0, dwExtraInfo=KAONA_SELF_INJECT_TAG)
    return inp


def _release_held_modifiers() -> None:
    """
    Ensures any modifier keys from the dictation shortcut (Alt, Shift, RightCtrl, Win)
    are logically released before sending Ctrl+V so the target app receives a pure Ctrl+V.
    """
    to_release = []
    for vk, ext in [
        (VK_LMENU, False),
        (VK_RMENU, True),
        (VK_MENU, False),
        (VK_LSHIFT, False),
        (VK_RSHIFT, False),
        (VK_SHIFT, False),
        (VK_RCONTROL, True),
        (VK_LWIN, True),
        (VK_RWIN, True),
    ]:
        if user32.GetAsyncKeyState(vk) & 0x8000:
            to_release.append(_make_key_input(vk, key_up=True, extended=ext))
    if to_release:
        arr = (INPUT * len(to_release))(*to_release)
        user32.SendInput(len(to_release), arr, ctypes.sizeof(INPUT))
        time.sleep(0.015)


def _open_clipboard_safe(retries: int = 12, delay: float = 0.015) -> bool:
    for _ in range(retries):
        try:
            win32clipboard.OpenClipboard()
            return True
        except Exception:
            time.sleep(delay)
    return False


def snapshot_clipboard() -> Dict[int, Any]:
    """
    Saves the user's current clipboard contents across ALL standard and registered formats —
    including images/screenshots (CF_DIB, CF_DIBV5, PNG, JFIF), HTML/RTF, copied Explorer files (CF_HDROP),
    and Unicode text (CF_UNICODETEXT) — so dictating never wipes out a copied image or file!
    """
    saved: Dict[int, Any] = {}
    if not _open_clipboard_safe():
        return saved
    try:
        fmt = 0
        while True:
            fmt = win32clipboard.EnumClipboardFormats(fmt)
            if not fmt:
                break
            # Capture Unicode/ANSI text, Device-Independent Bitmaps (Windows auto-synthesizes CF_BITMAP from CF_DIB/CF_DIBV5),
            # Explorer file drops (CF_HDROP), and all registered formats >= 0xC000 ("PNG", "JFIF", "HTML Format", etc.)
            if (
                fmt in (
                    win32con.CF_UNICODETEXT,
                    win32con.CF_TEXT,
                    win32con.CF_DIB,
                    win32con.CF_DIBV5,
                    win32con.CF_HDROP,
                )
                or fmt >= 0xC000
            ):
                try:
                    data = win32clipboard.GetClipboardData(fmt)
                    if data is not None:
                        saved[fmt] = data
                except Exception:
                    pass
    finally:
        try:
            win32clipboard.CloseClipboard()
        except Exception:
            pass
    return saved


def restore_clipboard(snapshot: Dict[int, Any]) -> None:
    if not snapshot:
        return
    if not _open_clipboard_safe():
        return
    try:
        import struct

        win32clipboard.EmptyClipboard()
        for fmt, val in snapshot.items():
            try:
                if fmt == win32con.CF_UNICODETEXT and isinstance(val, str):
                    win32clipboard.SetClipboardText(val, win32con.CF_UNICODETEXT)
                elif fmt == win32con.CF_HDROP and isinstance(val, (tuple, list)):
                    # Reconstruct Win32 DROPFILES structure (20-byte header + UTF-16LE double-null-terminated file list)
                    files_blob = ("\0".join(str(p) for p in val) + "\0\0").encode("utf-16le")
                    dropfiles = struct.pack("IIIII", 20, 0, 0, 0, 1) + files_blob
                    win32clipboard.SetClipboardData(win32con.CF_HDROP, dropfiles)
                elif isinstance(val, (bytes, bytearray)):
                    win32clipboard.SetClipboardData(fmt, bytes(val))
            except Exception:
                pass
    except Exception:
        pass
    finally:
        try:
            win32clipboard.CloseClipboard()
        except Exception:
            pass


_PRIVATE_CLIPBOARD_FORMATS: Dict[str, bytes] = {
    # La dictée transite par le presse-papiers ; ces formats la tiennent à l'écart
    # de l'historique Windows (Win+V), du presse-papiers cloud et des gestionnaires tiers.
    "ExcludeClipboardContentFromMonitorProcessing": b"\x00\x00\x00\x00",
    "CanIncludeInClipboardHistory": b"\x00\x00\x00\x00",  # DWORD 0
    "CanUploadToCloudClipboard": b"\x00\x00\x00\x00",  # DWORD 0
}


def _mark_clipboard_private() -> None:
    """À appeler presse-papiers ouvert, après y avoir mis le texte."""
    for name, value in _PRIVATE_CLIPBOARD_FORMATS.items():
        try:
            fmt = win32clipboard.RegisterClipboardFormat(name)
            if fmt:
                win32clipboard.SetClipboardData(fmt, value)
        except Exception:
            pass


def set_clipboard_unicode(text: str) -> bool:
    if not _open_clipboard_safe():
        return False
    try:
        win32clipboard.EmptyClipboard()
        win32clipboard.SetClipboardText(text, win32con.CF_UNICODETEXT)
        _mark_clipboard_private()
        return True
    except Exception:
        return False
    finally:
        try:
            win32clipboard.CloseClipboard()
        except Exception:
            pass


def capture_selected_text_non_destructive(
    force_ctrl_c_fallback: bool = False,
    target_hwnd: Optional[int] = None,
) -> Optional[str]:
    """
    Reads highlighted text in the active window:
      1. First via Windows UI Automation (zero clipboard touch).
      2. If force_ctrl_c_fallback=True and UIA returned nothing, snapshots the clipboard,
         sends Ctrl+C, reads the copied selection, and restores the clipboard.
    """
    if target_hwnd:
        _force_foreground_window(int(target_hwnd))
    uia_res = try_read_uia_selection_and_context()
    if uia_res.get("selected_text"):
        return uia_res["selected_text"]

    if not force_ctrl_c_fallback:
        return None

    snap = snapshot_clipboard()
    sentinel = "__KAONA_EMPTY_SEL__"
    set_clipboard_unicode(sentinel)

    _release_held_modifiers()
    seq = [
        _make_key_input(VK_LCONTROL, key_up=False),
        _make_key_input(VK_C, key_up=False),
        _make_key_input(VK_C, key_up=True),
        _make_key_input(VK_LCONTROL, key_up=True),
    ]
    arr = (INPUT * len(seq))(*seq)
    user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))
    time.sleep(0.065)

    copied: Optional[str] = None
    if _open_clipboard_safe():
        try:
            if win32clipboard.IsClipboardFormatAvailable(win32con.CF_UNICODETEXT):
                raw = win32clipboard.GetClipboardData(win32con.CF_UNICODETEXT)
                if isinstance(raw, str) and raw != sentinel and raw.strip():
                    copied = raw.strip()
        except Exception:
            pass
        finally:
            try:
                win32clipboard.CloseClipboard()
            except Exception:
                pass

    restore_clipboard(snap)
    return copied




def _force_foreground_window(target_hwnd: int) -> None:
    """
    Ensures `target_hwnd` has foreground keyboard focus before sending Ctrl+V / Ctrl+C,
    even if a floating overlay window momentarily had focus.
    """
    if not target_hwnd:
        return
    try:
        fg = int(user32.GetForegroundWindow() or 0)
        if fg == target_hwnd:
            return
        kernel32 = ctypes.windll.kernel32
        cur_tid = int(kernel32.GetCurrentThreadId())
        fg_tid = int(user32.GetWindowThreadProcessId(fg, None)) if fg else 0
        tgt_tid = int(user32.GetWindowThreadProcessId(target_hwnd, None))
        if fg_tid and fg_tid != cur_tid:
            user32.AttachThreadInput(cur_tid, fg_tid, True)
        if tgt_tid and tgt_tid != cur_tid:
            user32.AttachThreadInput(cur_tid, tgt_tid, True)
        user32.SetForegroundWindow(target_hwnd)
        user32.BringWindowToTop(target_hwnd)
        if fg_tid and fg_tid != cur_tid:
            user32.AttachThreadInput(cur_tid, fg_tid, False)
        if tgt_tid and tgt_tid != cur_tid:
            user32.AttachThreadInput(cur_tid, tgt_tid, False)
        time.sleep(0.02)
    except Exception:
        try:
            user32.SetForegroundWindow(target_hwnd)
            time.sleep(0.02)
        except Exception:
            pass


def select_left_chars(char_count: int) -> None:
    """
    Selects `char_count` characters to the left of the caret (`Shift+Left` x `char_count`)
    in a single atomic `SendInput` batch (< 1 ms) so a newly pasted rephrase remains highlighted.
    """
    if char_count <= 0 or char_count > 650:
        return
    VK_LEFT = 0x25
    _release_held_modifiers()
    seq: List[INPUT] = [_make_key_input(VK_LSHIFT, key_up=False)]
    for _ in range(char_count):
        seq.append(_make_key_input(VK_LEFT, key_up=False, extended=True))
        seq.append(_make_key_input(VK_LEFT, key_up=True, extended=True))
    seq.append(_make_key_input(VK_LSHIFT, key_up=True))
    arr = (INPUT * len(seq))(*seq)
    user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))


def compute_live_text_lcp(prev_text: str, next_text: str) -> Tuple[int, int, str]:
    """
    Normalizes `prev_text` and `next_text` (NFC + LF newlines) and computes their
    Longest Common Prefix (LCP), returning `(chars_to_delete, lcp_len, delta_to_paste)`.
    """
    p = unicodedata.normalize("NFC", prev_text or "").replace("\r\n", "\n")
    n = unicodedata.normalize("NFC", next_text or "").replace("\r\n", "\n")
    max_lcp = min(len(p), len(n))
    lcp_len = 0
    while lcp_len < max_lcp and p[lcp_len] == n[lcp_len]:
        lcp_len += 1
    chars_to_delete = len(p) - lcp_len
    delta_to_paste = n[lcp_len:]
    return chars_to_delete, lcp_len, delta_to_paste


def can_live_type_into_hwnd(target_hwnd: Optional[int]) -> bool:
    """
    Returns True if live incremental cursor typing is allowed in `target_hwnd`.
    Returns False if `target_hwnd` is an elevated Administrator window while Kaona runs
    unelevated (since UIPI blocks incremental `VK_BACK` keystrokes across integrity levels).
    """
    if not target_hwnd:
        return True
    try:
        if is_hwnd_elevated(int(target_hwnd)) and not is_current_process_elevated():
            return False
    except Exception:
        pass
    return True


def resolve_effective_cursor_before_text(
    target_hwnd: Optional[int],
    before_text: Optional[str],
) -> Optional[str]:
    """
    Resolves `before_text` using UIA context when available, or falls back to the last
    injected dictation in the same window (< 45s without intervening keystrokes) so
    back-to-back dictations get a leading space from the very first live-typed chunk.
    """
    if before_text is not None:
        return before_text
    now = time.perf_counter()
    active_hwnd = int(target_hwnd or user32.GetForegroundWindow() or 0)
    if (
        active_hwnd
        and _last_injection_state["hwnd"] == active_hwnd
        and (now - _last_injection_state["timestamp"]) < 45.0
        and post_paste_key_activity["last_any_key_ts"] < _last_injection_state["timestamp"]
    ):
        return _last_injection_state["text"]
    return None


def send_backspaces(char_count: int) -> None:
    """
    Deletes `char_count` characters to the left of the caret via atomic Win32 `SendInput`
    `VK_BACK` packets tagged with `KAONA_SELF_INJECT_TAG`, after logically releasing any
    held shortcut modifiers so editors never interpret it as `Ctrl+Backspace` or `Alt+Backspace`.
    """
    total = max(0, int(char_count))
    if total <= 0:
        return
    VK_BACK = 0x08
    _release_held_modifiers()
    remaining = min(total, 1500)
    while remaining > 0:
        batch = min(remaining, 250)
        seq: List[INPUT] = []
        for _ in range(batch):
            seq.append(_make_key_input(VK_BACK, key_up=False))
            seq.append(_make_key_input(VK_BACK, key_up=True))
        arr = (INPUT * len(seq))(*seq)
        user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))
        remaining -= batch
        if remaining > 0:
            time.sleep(0.008)


def apply_live_cursor_delta(
    prev_text: str,
    next_text: str,
    target_hwnd: Optional[int] = None,
    is_terminal: bool = False,
    abort_if_unfocused: bool = True,
) -> Tuple[bool, str]:
    """
    Incrementally updates the text already typed at the active cursor from `prev_text`
    to `next_text` using Longest Common Prefix (LCP):
      - Deletes ONLY `len(prev_text) - lcp_len` characters via `send_backspaces`
      - Pastes ONLY `next_text[lcp_len:]` via `Ctrl+V` (without touching clipboard snapshot/restore per chunk)
    Returns `(applied_ok, current_editor_text)`.
    """
    p = unicodedata.normalize("NFC", prev_text or "").replace("\r\n", "\n")
    n = unicodedata.normalize("NFC", next_text or "").replace("\r\n", "\n")
    if p == n:
        return True, n

    fg = int(user32.GetForegroundWindow() or 0)
    if target_hwnd:
        tgt = int(target_hwnd)
        if fg != tgt:
            if abort_if_unfocused:
                return False, p
            _force_foreground_window(tgt)
            fg = int(user32.GetForegroundWindow() or 0)
            if fg != tgt:
                return False, p

    active_hwnd = int(target_hwnd or fg or 0)
    if active_hwnd and is_hwnd_elevated(active_hwnd) and not is_current_process_elevated():
        return False, p

    chars_to_delete, _, delta_to_paste = compute_live_text_lcp(p, n)
    if delta_to_paste:
        if not set_clipboard_unicode(delta_to_paste):
            return False, p

    if chars_to_delete > 0:
        send_backspaces(chars_to_delete)
        if delta_to_paste:
            time.sleep(0.014)

    if delta_to_paste:
        time.sleep(0.008)
        _release_held_modifiers()
        seq = [
            _make_key_input(VK_LCONTROL, key_up=False),
            _make_key_input(VK_V, key_up=False),
            _make_key_input(VK_V, key_up=True),
            _make_key_input(VK_LCONTROL, key_up=True),
        ]
        arr = (INPUT * len(seq))(*seq)
        user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))
        # Hold briefly so the target app's UI thread finishes reading `delta_to_paste` from clipboard
        time.sleep(0.032)

    return True, n


def finalize_live_cursor_session(
    final_text: str,
    clipboard_snap: Optional[Dict[int, Any]],
    target_hwnd: Optional[int] = None,
    on_auto_learn_suggestion: Optional[Callable[[str, str], None]] = None,
) -> None:
    """
    Completes a Live Cursor Typing session:
      1. Records `final_text` in `_last_injection_state` for back-to-back spacing & Auto-Learn.
      2. Restores the user's pre-dictation clipboard snapshot once (~145 ms after last paste).
      3. Launches `_observe_post_dictation_corrections` so manual spelling fixes still trigger Auto-Learn!
    """
    norm_final = unicodedata.normalize("NFC", final_text or "").replace("\r\n", "\n")
    active_hwnd = int(target_hwnd or user32.GetForegroundWindow() or 0)
    paste_done_ts = time.perf_counter()

    if norm_final:
        with _events_lock:
            my_gen_id = int(_last_injection_state.get("gen_id", 0)) + 1
            _last_injection_state["gen_id"] = my_gen_id
            _last_injection_state["hwnd"] = active_hwnd
            _last_injection_state["text"] = norm_final
            _last_injection_state["timestamp"] = paste_done_ts
            _last_injection_state["last_injected_via"] = "live_cursor_typing"
            _post_paste_events.clear()
            _pending_dead_accent["accent"] = ""
        post_paste_key_activity["last_backspace_ts"] = 0.0
        post_paste_key_activity["last_edit_nav_ts"] = 0.0
        post_paste_key_activity["last_mouse_click_ts"] = 0.0
        post_paste_key_activity["last_enter_ts"] = 0.0
        post_paste_key_activity["last_char_ts"] = 0.0
        user32.GetAsyncKeyState(0x01)
        user32.GetAsyncKeyState(0x02)
    else:
        my_gen_id = int(_last_injection_state.get("gen_id", 0))

    def _delayed_restore_and_observe() -> None:
        time.sleep(0.145)
        if clipboard_snap is not None:
            restore_clipboard(clipboard_snap)
        if norm_final and on_auto_learn_suggestion is not None:
            _observe_post_dictation_corrections(
                injected_text=norm_final,
                target_hwnd=active_hwnd,
                paste_ts=paste_done_ts,
                gen_id=my_gen_id,
                initially_selected=False,
                on_suggestion=on_auto_learn_suggestion,
            )

    threading.Thread(target=_delayed_restore_and_observe, daemon=True, name="LiveCursorFinalize").start()


def inject_text_at_cursor(
    text: str,
    target_hwnd: Optional[int] = None,
    is_terminal: bool = False,
    on_auto_learn_suggestion: Optional[Callable[[str, str], None]] = None,
    before_text: Optional[str] = None,
    after_text: Optional[str] = None,
    custom_proper_nouns: Optional[Set[str]] = None,
    is_command_replacement: bool = False,
    reselect_after_paste: bool = False,
) -> str:
    """
    Injects `text` right at the active cursor in any Windows application (Antigravity, Discord,
    Chrome, Word, FL Studio, etc.) without overwriting the user's existing clipboard,
    applying Smart Cursor-Aware Spacing & Punctuation first.
    Returns the final `pasted_text` string that was injected.
    """
    if not text:
        return ""

    # Ensure target window still has focus if provided
    if target_hwnd and user32.GetForegroundWindow() != target_hwnd:
        _force_foreground_window(target_hwnd)

    now = time.perf_counter()
    active_hwnd = target_hwnd or int(user32.GetForegroundWindow() or 0)

    # Read fresh cursor context right before pasting if not already provided
    if not is_command_replacement and before_text is None and after_text is None:
        uia_now = try_read_uia_selection_and_context()
        before_text = uia_now.get("before_text")
        after_text = uia_now.get("after_text")

    # Fallback if the target app doesn't expose UIA TextPattern:
    # if we injected into this same window recently (< 45s) and the user hasn't pressed Enter or typed,
    # use the last injected text as `before_text` so back-to-back dictations get a space automatically!
    if (
        not is_command_replacement
        and before_text is None
        and _last_injection_state["hwnd"] == active_hwnd
        and (now - _last_injection_state["timestamp"]) < 45.0
        and post_paste_key_activity["last_any_key_ts"] < _last_injection_state["timestamp"]
    ):
        before_text = _last_injection_state["text"]

    pasted_text = (
        text
        if is_command_replacement
        else format_text_for_cursor_context(
            text=text,
            before_text=before_text,
            after_text=after_text,
            custom_proper_nouns=custom_proper_nouns,
        )
    )

    snap = snapshot_clipboard()
    if not set_clipboard_unicode(pasted_text):
        return ""

    # Windows UIPI check: if the foreground target window is running Elevated as Administrator
    # while Kaona Speech runs at Medium Integrity, standard SendInput would be silently dropped by the kernel.
    target_is_admin = bool(active_hwnd and is_hwnd_elevated(active_hwnd) and not is_current_process_elevated())
    if target_is_admin:
        # Tier 1: Try the Zero-UAC High-Integrity UIPI Bridge (`127.0.0.1:18767`) if enabled
        if paste_via_uipi_bridge(active_hwnd, ctrl_shift_v=False):
            injected_via = "uipi_elevated_bridge"
        else:
            # Tier 2: Keep `pasted_text` on the Windows Clipboard (do NOT overwrite with `snap`!)
            # and emit `uipi_admin_blocked` so the Floating Pill tells the user `Ctrl+V` is ready
            # and offers 1-click activation of the Zero-UAC Admin Bridge!
            with _events_lock:
                _last_injection_state["last_injected_via"] = "uipi_clipboard_ready"
            if _uipi_blocked_listener is not None:
                try:
                    _uipi_blocked_listener(active_hwnd, pasted_text)
                except Exception:
                    pass
            return pasted_text
    else:
        time.sleep(0.015)
        _release_held_modifiers()

        # Send Ctrl+V (standard across Windows 11, including Windows Terminal, browsers, IDEs, Discord, FL Studio)
        seq = [
            _make_key_input(VK_LCONTROL, key_up=False),
            _make_key_input(VK_V, key_up=False),
            _make_key_input(VK_V, key_up=True),
            _make_key_input(VK_LCONTROL, key_up=True),
        ]
        arr = (INPUT * len(seq))(*seq)
        user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))
        injected_via = "send_input"

    if reselect_after_paste and not target_is_admin:
        time.sleep(0.045)
        norm_len = len(pasted_text.replace("\r\n", "\n"))
        select_left_chars(norm_len)

    paste_done_ts = time.perf_counter()
    with _events_lock:
        my_gen_id = int(_last_injection_state.get("gen_id", 0)) + 1
        _last_injection_state["gen_id"] = my_gen_id
        _last_injection_state["hwnd"] = active_hwnd
        _last_injection_state["text"] = pasted_text
        _last_injection_state["timestamp"] = paste_done_ts
        _last_injection_state["last_injected_via"] = injected_via
        _post_paste_events.clear()
        _pending_dead_accent["accent"] = ""
    post_paste_key_activity["last_backspace_ts"] = 0.0
    post_paste_key_activity["last_edit_nav_ts"] = 0.0
    post_paste_key_activity["last_mouse_click_ts"] = 0.0
    post_paste_key_activity["last_enter_ts"] = 0.0
    post_paste_key_activity["last_char_ts"] = 0.0
    # Flush stale GetAsyncKeyState bit 0 (0x0001) on mouse buttons right at paste completion
    user32.GetAsyncKeyState(0x01)
    user32.GetAsyncKeyState(0x02)

    # Restore clipboard asynchronously after target app finishes processing WM_PASTE (~140 ms)
    def _delayed_restore_and_observe() -> None:
        time.sleep(0.145)
        restore_clipboard(snap)
        if on_auto_learn_suggestion is not None:
            _observe_post_dictation_corrections(
                injected_text=pasted_text,
                target_hwnd=active_hwnd,
                paste_ts=paste_done_ts,
                gen_id=my_gen_id,
                initially_selected=reselect_after_paste,
                on_suggestion=on_auto_learn_suggestion,
            )

    threading.Thread(target=_delayed_restore_and_observe, daemon=True).start()
    return pasted_text




















def _is_word_char(ch: str) -> bool:
    return ch.isalnum() or ch in ("_", "-")


def _replay_shadow_buffer(
    injected_text: str,
    events: List[Tuple[float, str, str]],
    initially_selected: bool = False,
) -> Optional[str]:
    """
    Replays deterministic keyboard navigation, selection (`SHIFT+Arrows`, `CTRL+A`),
    deletions (`BS`, `CTRL_BS`, `DEL`, `CTRL_DEL`), and typed characters (`CHAR`) onto
    a virtual copy of `injected_text`.
    Immediately returns `None` if ANY non-deterministic navigation or command occurred
    (`MOUSE_CLICK`, `UNTRACKED_NAV` like Up/Down/Tab, or `UNTRACKED_CMD` like Ctrl+Z/Ctrl+V),
    so it NEVER guesses a wrong caret position or corrupts the last word of the sentence!
    """
    buf = list(injected_text)
    caret = len(buf)
    sel_anchor = 0 if initially_selected else len(buf)
    used_explicit_nav = initially_selected
    leading_bs_at_end = 0
    typed_any_char = False

    def _has_sel() -> bool:
        return sel_anchor != caret

    def _del_sel() -> None:
        nonlocal caret, sel_anchor
        lo = min(sel_anchor, caret)
        hi = max(sel_anchor, caret)
        del buf[lo:hi]
        caret = lo
        sel_anchor = lo

    for _, kind, val in events:
        if kind == "ENTER":
            continue
        if kind in ("MOUSE_CLICK", "UNTRACKED_NAV", "UNTRACKED_CMD"):
            return None

        if kind in ("LEFT", "SHIFT_LEFT"):
            used_explicit_nav = True
            shift = kind.startswith("SHIFT_")
            if not shift and _has_sel():
                caret = min(sel_anchor, caret)
                sel_anchor = caret
            else:
                caret = max(0, caret - 1)
                if not shift:
                    sel_anchor = caret
        elif kind in ("RIGHT", "SHIFT_RIGHT"):
            used_explicit_nav = True
            shift = kind.startswith("SHIFT_")
            if not shift and _has_sel():
                caret = max(sel_anchor, caret)
                sel_anchor = caret
            else:
                caret = min(len(buf), caret + 1)
                if not shift:
                    sel_anchor = caret
        elif kind in ("HOME", "SHIFT_HOME"):
            used_explicit_nav = True
            shift = kind.startswith("SHIFT_")
            while caret > 0 and buf[caret - 1] != "\n":
                caret -= 1
            if not shift:
                sel_anchor = caret
        elif kind in ("END", "SHIFT_END"):
            used_explicit_nav = True
            shift = kind.startswith("SHIFT_")
            while caret < len(buf) and buf[caret] != "\n":
                caret += 1
            if not shift:
                sel_anchor = caret
        elif kind in ("CTRL_LEFT", "CTRL_SHIFT_LEFT"):
            used_explicit_nav = True
            shift = "SHIFT" in kind
            while caret > 0 and not _is_word_char(buf[caret - 1]):
                caret -= 1
            while caret > 0 and _is_word_char(buf[caret - 1]):
                caret -= 1
            if not shift:
                sel_anchor = caret
        elif kind in ("CTRL_RIGHT", "CTRL_SHIFT_RIGHT"):
            used_explicit_nav = True
            shift = "SHIFT" in kind
            while caret < len(buf) and not _is_word_char(buf[caret]):
                caret += 1
            while caret < len(buf) and _is_word_char(buf[caret]):
                caret += 1
            if not shift:
                sel_anchor = caret
        elif kind == "CTRL_A":
            used_explicit_nav = True
            sel_anchor = 0
            caret = len(buf)
        elif kind == "BS":
            if _has_sel():
                _del_sel()
            elif caret > 0:
                if not used_explicit_nav and not typed_any_char:
                    leading_bs_at_end += 1
                del buf[caret - 1]
                caret -= 1
                sel_anchor = caret
        elif kind == "DEL":
            if _has_sel():
                _del_sel()
            elif caret < len(buf):
                del buf[caret]
                sel_anchor = caret
        elif kind == "CTRL_BS":
            used_explicit_nav = True
            if _has_sel():
                _del_sel()
            else:
                while caret > 0 and not _is_word_char(buf[caret - 1]):
                    del buf[caret - 1]
                    caret -= 1
                while caret > 0 and _is_word_char(buf[caret - 1]):
                    del buf[caret - 1]
                    caret -= 1
                sel_anchor = caret
        elif kind == "CTRL_DEL":
            used_explicit_nav = True
            if _has_sel():
                _del_sel()
            else:
                while caret < len(buf) and not _is_word_char(buf[caret]):
                    del buf[caret]
                while caret < len(buf) and _is_word_char(buf[caret]):
                    del buf[caret]
                sel_anchor = caret
        elif kind == "CHAR" and val:
            typed_any_char = True
            if _has_sel():
                _del_sel()
            for c in val:
                buf.insert(caret, c)
                caret += 1
            sel_anchor = caret

    # Extra guard against sub-millisecond untracked touchpad taps:
    # If the user never pressed any navigation/selection key and only erased a tiny suffix (<= 4 chars)
    # of a longer final word (>= 6 chars), reject splicing a >= 3-char unrelated fragment onto it.
    if not used_explicit_nav and 0 < leading_bs_at_end <= 4:
        orig_toks = _extract_clean_tokens(injected_text)
        if orig_toks and len(orig_toks[-1]) >= 6:
            after_toks = _extract_clean_tokens("".join(buf))
            if after_toks and len(after_toks) == len(orig_toks):
                erased = injected_text.rstrip()[-leading_bs_at_end:].strip(_PUNCT_STRIP)
                kept_len = max(0, len(orig_toks[-1]) - len(erased))
                added = after_toks[-1][kept_len:]
                if kept_len >= 4 and len(added) >= 3:
                    e_sim = (
                        difflib.SequenceMatcher(None, phonetic_fr_key(erased), phonetic_fr_key(added)).ratio()
                        if erased
                        else 0.0
                    )
                    if e_sim < 0.75:
                        return None

    return "".join(buf)


_KNOWN_PROPER_AND_URL_STEMS: Set[str] = {
    "uppwind", "kaona", "kaonaya", "antigravity", "claude",
    "pogosphere", "tailscale", "valhalla", "fabfilter", "davinci", "lumetri",
}


def _parse_local_mouse_edit_ops(events: List[Tuple[float, str, str]]) -> Optional[List[Tuple[int, int, bool, str]]]:
    """
    Segments `events` into sequential local edit operations `(del_left, del_right, ctrl_del_word, ins_text)`
    separated by `MOUSE_CLICK` / `UNTRACKED_NAV` or cursor jumps after typing.
    Returns `None` if an untracked command (`Ctrl+Z`/`Ctrl+V`) occurred or if the user typed a multi-word phrase.
    """
    if any(k == "UNTRACKED_CMD" for _, k, _ in events):
        return None

    ops: List[Tuple[int, int, bool, str]] = []
    del_left = 0
    del_right = 0
    ctrl_del_word = False
    buf: List[str] = []
    pos = 0

    def _flush() -> None:
        nonlocal del_left, del_right, ctrl_del_word, buf, pos
        ins_s = "".join(buf)
        if del_left > 0 or del_right > 0 or ctrl_del_word or ins_s:
            ops.append((del_left, del_right, ctrl_del_word, ins_s))
        del_left = 0
        del_right = 0
        ctrl_del_word = False
        buf = []
        pos = 0

    for _, kind, val in events:
        if kind == "ENTER":
            continue
        if kind in ("MOUSE_CLICK", "UNTRACKED_NAV", "HOME", "END", "CTRL_LEFT", "CTRL_RIGHT"):
            _flush()
        elif kind == "LEFT":
            if pos > 0:
                pos -= 1
            elif buf or del_left > 0 or del_right > 0:
                _flush()
        elif kind == "RIGHT":
            if pos < len(buf):
                pos += 1
            elif buf or del_left > 0 or del_right > 0:
                _flush()
        elif kind == "BS":
            if pos > 0:
                buf.pop(pos - 1)
                pos -= 1
            else:
                del_left += 1
        elif kind == "DEL":
            if pos < len(buf):
                buf.pop(pos)
            else:
                del_right += 1
        elif kind in ("CTRL_BS", "CTRL_DEL"):
            ctrl_del_word = True
            buf = []
            pos = 0
        elif kind == "CHAR" and val:
            for ch in val:
                buf.insert(pos, ch)
                pos += 1

    _flush()
    clean_ops: List[Tuple[int, int, bool, str]] = []
    for dl, dr, cdw, ins_raw in ops:
        ins_t = ins_raw.strip("\r\n\t")
        if not ins_t and dl == 0 and dr == 0 and not cdw:
            continue
        # If the user typed multiple space-separated words (unless fixing a 2-word proper noun like "Claude Code"), abort!
        words_in_ins = [w for w in ins_t.strip().split() if w]
        if len(words_in_ins) > 2:
            return None
        if len(words_in_ins) == 2 and not all(w[0].isupper() for w in words_in_ins):
            return None
        clean_ops.append((dl, dr, cdw, ins_t.strip()))

    if not clean_ops or len(clean_ops) > 3:
        return None
    return clean_ops


def _apply_single_local_op_candidates(
    cur_w: str, op: Tuple[int, int, bool, str]
) -> List[Tuple[float, str]]:
    """
    Given a single candidate token `cur_w` and one local edit `(del_left, del_right, ctrl_del_word, ins)`,
    returns scored `(score, next_w)` reconstructions covering:
      1. Full-word replacement (`Upwind` -> `Uppwind`, `CloudCode` -> `Claude Code`)
      2. Dotted domain/identifier sub-token replacement (`docs.exampel.fr`: double-click `exampel` -> `example`)
      3. Pure in-word insertion (`Upwind` + `'p'` -> `Uppwind`, `docs.exaple.fr` + `'m'` -> `docs.example.fr`)
      4. Partial substring replacement (`docs.exampel.fr` + `BS*2` + `"le"` -> `docs.example.fr`, `BS*4` + `"mple"` -> `docs.example.fr`)
    """
    dl, dr, cdw, ins = op
    total_del = dl + dr
    results: Dict[str, float] = {}

    def _add(cand: str, sc: float) -> None:
        c = _strip_url_scheme_and_path(cand)
        if not c or c.lower() == cur_w.lower():
            return
        if sc > results.get(c, -999.0):
            results[c] = sc

    def _lex_bonus(cand: str) -> float:
        cl = cand.lower()
        if cl in _KNOWN_PROPER_AND_URL_STEMS or cl in ALWAYS_PROPER_NOUNS:
            return 0.32
        if "." in cl:
            subs = cl.split(".")
            hits = sum(1 for s in subs if s in _KNOWN_PROPER_AND_URL_STEMS)
            if hits > 0:
                return 0.28 * min(2, hits)
        return 0.0

    # 1. Full-word replacement
    if len(ins) >= 3 and (total_del == 0 or cdw or abs(total_del - len(cur_w)) <= 2):
        # Do not treat a lowercase suffix edit (e.g. typing 'this' over 'tis' in 'Matis') as a full-word replacement
        if not (cur_w[0].isupper() and ins[0].islower() and ins[0] != cur_w[0].lower()):
            c_sim = difflib.SequenceMatcher(None, cur_w.lower(), ins.lower()).ratio()
            p_o, p_n = phonetic_fr_key(cur_w), phonetic_fr_key(ins)
            p_sim = difflib.SequenceMatcher(None, p_o, p_n).ratio() if (p_o and p_n) else 0.0
            sc = max(c_sim, p_sim * 0.96) + (0.04 if cur_w[0].lower() == ins[0].lower() else 0.0) + _lex_bonus(ins)
            if sc >= 0.70:
                _add(ins, sc)

    # 2. Dotted URL / identifier sub-token replacement (e.g. double-clicking `exampel` in `docs.exampel.fr`)
    if "." in cur_w and " " not in ins and len(ins) >= 2:
        parts = cur_w.split(".")
        for idx, sub in enumerate(parts):
            if not sub or sub.lower() == ins.lower():
                continue
            if total_del == 0 or cdw or abs(total_del - len(sub)) <= 2:
                c_sim = difflib.SequenceMatcher(None, sub.lower(), ins.lower()).ratio()
                p_o, p_n = phonetic_fr_key(sub), phonetic_fr_key(ins)
                p_sim = difflib.SequenceMatcher(None, p_o, p_n).ratio() if (p_o and p_n) else 0.0
                sc = max(c_sim, p_sim * 0.96)
                if sc >= 0.62:
                    rebuilt = ".".join(parts[:idx] + [ins] + parts[idx + 1 :])
                    _add(rebuilt, sc + 0.08 + _lex_bonus(rebuilt))

    # 3. Pure in-word insertion (`total_del == 0`, `not cdw`, `1 <= len(ins) <= 4`, 1 or 2 word token)
    if total_del == 0 and not cdw and 1 <= len(ins) <= 4 and " " not in ins and cur_w.count(" ") <= 1:
        if (_is_proper_or_tech_term(cur_w) and not _is_stopword_or_compound(cur_w)) or "." in cur_w:
            ins_low = ins.lower()
            for pos in range(1, len(cur_w) + 1):
                # Never treat word-final French plural/verb suffix insertions as dictionary words
                if pos == len(cur_w) and ins_low in ("s", "x", "e", "es", "nt", "r", "z", "d", "t"):
                    continue
                # Inside dotted URLs, don't glue right onto a dot unless appropriate
                if cur_w[pos - 1] == "." and len(ins) == 1:
                    continue
                seg_start = max(cur_w.rfind(".", 0, pos), cur_w.rfind(" ", 0, pos), cur_w.rfind("-", 0, pos)) + 1
                # Never double the initial character of a word segment (e.g. "Speech" + "s" -> "Sspeech")
                if len(ins) == 1 and pos <= seg_start + 1 and (
                    cur_w[pos - 1].lower() == ins_low or (pos < len(cur_w) and cur_w[pos].lower() == ins_low)
                ):
                    continue
                dot_end = cur_w.find(".", pos)
                spc_end = cur_w.find(" ", pos)
                dsh_end = cur_w.find("-", pos)
                ends = [e for e in (dot_end, spc_end, dsh_end) if e >= 0]
                seg_end = min(ends) if ends else len(cur_w)
                seg_len = seg_end - seg_start
                prev_same = pos > seg_start and cur_w[pos - 1].lower() == ins_low
                next_same = pos < seg_end and cur_w[pos].lower() == ins_low
                # When 1 single char is typed with zero Backspaces, only allow real consonant doubling
                # (`Upwind` -> `Uppwind`) or silent `h` (`Matis` -> `Mathis`), not arbitrary `Speech` -> `Speesch`.
                if len(ins) == 1 and not (prev_same or next_same or ins_low == "h"):
                    continue
                cand = cur_w[:pos] + ins + cur_w[pos:]
                p_o, p_c = phonetic_fr_key(cur_w), phonetic_fr_key(cand)
                p_sim = difflib.SequenceMatcher(None, p_o, p_c).ratio() if (p_o and p_c) else 0.0
                sc = p_sim * 0.82 + _lex_bonus(cand)
                if p_o and p_o == p_c:
                    sc += 0.14
                # Gemination bonus: clicking next to a single consonant to double it (`Upwind` + `p` -> `Uppwind`),
                # but NEVER on short 1-3 char URL subdomains/TLDs (`os` -> `oss`, `fr` -> `frr`)!
                if len(ins) == 1 and ins_low.isalpha() and ins_low not in "aeiouy" and seg_len >= 4 and pos > seg_start + 1:
                    already_double = (
                        (pos >= seg_start + 2 and cur_w[pos - 1].lower() == ins_low and cur_w[pos - 2].lower() == ins_low)
                        or (pos + 1 < seg_end and cur_w[pos].lower() == ins_low and cur_w[pos + 1].lower() == ins_low)
                    )
                    if (prev_same or next_same) and not already_double:
                        # Canonicalize `pos` so `Up`+`p`+`wind` and `U`+`p`+`pwind` produce the exact same string with upper preserved!
                        if next_same and not prev_same and cur_w[pos].isupper():
                            continue
                        sc += 0.26
                # Stem completion inside >= 4-char segment (`docs.exaple.fr`: `exa` + `m` + `ple` -> `docs.example.fr`, `Mat` + `h` + `is` -> `Mathis`)
                if ins_low in ("s", "h", "e", "u", "a") and seg_len >= 4 and seg_start < pos < seg_end:
                    sc += 0.08
                if sc >= 0.78:
                    _add(cand, sc)

    # 4. Partial in-word substring replacement or deletion (`1 <= total_del < len(cur_w)` and `0 <= len(ins) <= 12`, 1 or 2 word token)
    #    Covers e.g. `"Kaona Ya"` + `BS*3` (`" Ya"`) + `"ya"` -> `"Kaonaya"`, `"Kaona ya"` + `BS` (`" "`) -> `"Kaonaya"`,
    #    `"Matis"` + `BS*3` (`"tis"`) + `"this"` -> `"Mathis"`, `"docs.exampel.fr"` + `BS*2` + `"le"` -> `"docs.example.fr"`
    if 1 <= total_del < len(cur_w) and not cdw and 0 <= len(ins) <= 12 and " " not in ins and cur_w.count(" ") <= 1:
        if (_is_proper_or_tech_term(cur_w) and not _is_stopword_or_compound(cur_w)) or "." in cur_w or " " in cur_w:
            for pos in range(0, len(cur_w) - total_del + 1):
                removed = cur_w[pos : pos + total_del]
                # Don't erase dot separators inside URLs unless replacement also contains a dot
                if "." in removed and "." not in ins:
                    continue
                cand = cur_w[:pos] + ins + cur_w[pos + total_del :]
                if " " in cand or _is_grammatical_inflection(cur_w, cand):
                    continue
                p_o_w, p_c_w = phonetic_fr_key(cur_w), phonetic_fr_key(cand)
                whole_p_sim = difflib.SequenceMatcher(None, p_o_w, p_c_w).ratio() if (p_o_w and p_c_w) else 0.0
                if ins:
                    p_rem, p_ins = phonetic_fr_key(removed), phonetic_fr_key(ins)
                    frag_p_sim = difflib.SequenceMatcher(None, p_rem, p_ins).ratio() if (p_rem and p_ins) else 0.0
                    frag_c_sim = difflib.SequenceMatcher(None, removed.lower(), ins.lower()).ratio()
                    sc = max(frag_p_sim, frag_c_sim) * 0.55 + whole_p_sim * 0.35 + _lex_bonus(cand)
                else:
                    # Pure deletion (e.g. deleting space in "Kaona ya" -> "Kaonaya" or silent letter in "Mathis" -> "Matis")
                    if whole_p_sim < 0.88:
                        continue
                    sc = whole_p_sim * 0.85 + _lex_bonus(cand)
                if p_o_w and p_o_w == p_c_w:
                    sc += 0.14
                # Strong boundary bonus when user clicked at the end of the word or right before `.` (`docs.exampel.fr` before `.fr`)
                end_pos = pos + total_del
                if end_pos == len(cur_w) or (end_pos < len(cur_w) and cur_w[end_pos] in ".-_ "):
                    sc += 0.18
                if sc >= 0.76:
                    _add(cand, sc)

    # 4b. Mouse drag-selection substring overwrite (`total_del == 0`, `1 <= len(ins) < len(cur_w)`, lowercase suffix/infix)
    #     When the user highlights a substring with the mouse (e.g. selecting `" Ya"` in `"Kaona Ya"` and typing `"ya"`,
    #     or selecting `"tis"` in `"Matis"` and typing `"this"`), Windows sends NO Backspace key (`total_del == 0`);
    #     the first typed character directly overwrites the mouse-selected span `cur_w[pos : pos + rem_len]`.
    if (
        total_del == 0
        and not cdw
        and 2 <= len(ins) <= len(cur_w) + 2
        and not ins[0].isupper()
        and " " not in ins
        and cur_w.count(" ") <= 1
    ):
        if (_is_proper_or_tech_term(cur_w) and not _is_stopword_or_compound(cur_w)) or "." in cur_w or " " in cur_w:
            p_o_w = phonetic_fr_key(cur_w)
            for pos in range(1, len(cur_w)):
                for rem_len in range(1, len(cur_w) - pos + 1):
                    removed = cur_w[pos : pos + rem_len]
                    if "." in removed and "." not in ins:
                        continue
                    cand = cur_w[:pos] + ins + cur_w[pos + rem_len :]
                    if " " in cand or _is_grammatical_inflection(cur_w, cand):
                        continue
                    p_c_w = phonetic_fr_key(cand)
                    whole_p_sim = difflib.SequenceMatcher(None, p_o_w, p_c_w).ratio() if (p_o_w and p_c_w) else 0.0
                    if whole_p_sim < 0.88:
                        continue
                    p_rem, p_ins = phonetic_fr_key(removed), phonetic_fr_key(ins)
                    frag_p_sim = difflib.SequenceMatcher(None, p_rem, p_ins).ratio() if (p_rem and p_ins) else 0.0
                    frag_c_sim = difflib.SequenceMatcher(None, removed.lower(), ins.lower()).ratio()
                    if max(frag_p_sim, frag_c_sim) < 0.55:
                        continue
                    sc = whole_p_sim * 0.58 + max(frag_p_sim, frag_c_sim) * 0.30 + _lex_bonus(cand)
                    if p_o_w and p_o_w == p_c_w:
                        sc += 0.14
                    if pos + rem_len == len(cur_w):
                        sc += 0.14
                    if sc >= 0.86:
                        _add(cand, sc)

    return sorted(((sc, cand) for cand, sc in results.items()), reverse=True)[:5]


def _solve_mouse_full_word_edit(
    orig_tokens: List[str], events: List[Tuple[float, str, str]]
) -> Optional[Tuple[str, str]]:
    """
    Solves both full-word AND surgical in-word mouse edits (`Upwind` + click + `'p'` -> `Uppwind`,
    `Kaona Ya` -> `Kaonaya`, `Matis` -> `Mathis`, `docs.exampel.fr` + click + `BS*2` + `"le"` -> `docs.example.fr`,
    double-click sub-token in URL, and 2-click edits on the same token) while strictly blocking ordinary
    grammatical inflections and ambiguous guesses.
    """
    ops = _parse_local_mouse_edit_ops(events)
    if not ops:
        return None

    orig_low_set = {t.lower() for t in orig_tokens}
    candidates: List[str] = []
    seen_low: Set[str] = set()
    for t in orig_tokens:
        tl = t.lower()
        if tl not in seen_low:
            seen_low.add(tl)
            candidates.append(t)
    if len(ops) <= 2:
        for span in (2, 3, 4, 5):
            for i in range(len(orig_tokens) - span + 1):
                sub_toks = orig_tokens[i : i + span]
                phrase = " ".join(sub_toks)
                # Multi-word spans > 2 are only considered if replacing spoken "point"/"dot" into a dotted URL
                if span > 2 and "." not in ops[0][3]:
                    continue
                if "." not in ops[0][3] and any(_is_stopword_or_compound(w) for w in sub_toks):
                    continue
                pl = phrase.lower()
                if pl not in seen_low:
                    seen_low.add(pl)
                    candidates.append(phrase)

    scored_final: List[Tuple[float, str, str]] = []
    for ow in candidates:
        if _is_stopword_or_compound(ow):
            continue
        # Beam of `(avg_score, current_token)` across sequential `ops` on `ow`
        beam: List[Tuple[float, str]] = [(0.0, ow)]
        for step_idx, op in enumerate(ops):
            next_beam_map: Dict[str, float] = {}
            for acc_sc, cur_tok in beam:
                for step_sc, nxt_tok in _apply_single_local_op_candidates(cur_tok, op):
                    new_avg = (acc_sc * step_idx + step_sc) / float(step_idx + 1)
                    if new_avg > next_beam_map.get(nxt_tok, -999.0):
                        next_beam_map[nxt_tok] = new_avg
            if not next_beam_map:
                beam = []
                break
            beam = sorted(((s, k) for k, s in next_beam_map.items()), reverse=True)[:5]

        for final_sc, nw in beam:
            if nw.lower() in orig_low_set:
                continue
            if not _is_valid_correction_pair(ow, nw):
                continue
            # The mouse path does not know WHICH word the user clicked: it guesses from the typed keys. A tiny
            # edit (one or two characters) is therefore only trusted for a known brand or a dotted address;
            # otherwise "e" typed somewhere would be "learned" as Firefox -> Fireefox.
            if "." not in nw and nw.lower() not in _KNOWN_PROPER_AND_URL_STEMS and nw.lower() not in ALWAYS_PROPER_NOUNS:
                changed = sum(
                    max(i2 - i1, j2 - j1)
                    for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, ow.lower(), nw.lower()).get_opcodes()
                    if tag != "equal"
                )
                if changed <= 2:
                    continue
            adj_sc = final_sc
            # Multi-word fusion bonus: when a 2-word original phrase ("Kaona Ya") is fused into a single word ("Kaonaya")
            # whose phonetic skeleton or joined characters match the full 2-word phrase, strongly prefer "Kaona Ya" -> "Kaonaya"
            # over partial 1-word sub-tokens ("Kaona" -> "Kaonaya")!
            if " " in ow and " " not in nw:
                ow_joined = ow.replace(" ", "").lower()
                if phonetic_fr_key(ow) == phonetic_fr_key(nw) or difflib.SequenceMatcher(None, ow_joined, nw.lower()).ratio() >= 0.85:
                    adj_sc += 0.28
            scored_final.append((adj_sc, ow, nw))

    if not scored_final:
        return None

    scored_final.sort(key=lambda x: x[0], reverse=True)
    best_score, best_ow, best_nw = scored_final[0]
    min_req_score = 0.88
    if best_score < min_req_score:
        return None

    # Ambiguity guard across DIFFERENT original tokens in the sentence:
    # if a completely different word in `orig_tokens` also scores within 0.12, don't guess!
    for alt_score, alt_ow, _ in scored_final[1:]:
        if alt_ow.lower() != best_ow.lower() and best_ow.lower() not in alt_ow.lower() and alt_ow.lower() not in best_ow.lower():
            if (best_score - alt_score) < 0.12:
                return None
            break

    return (best_ow, best_nw)


def _observe_post_dictation_corrections(
    injected_text: str,
    target_hwnd: int,
    paste_ts: float,
    gen_id: int,
    initially_selected: bool,
    on_suggestion: Callable[[str, str], None],
) -> None:
    """
    High-Precision Post-Dictation Correction Observer:
      - Generation-fenced (`gen_id`) so back-to-back dictations NEVER cross-contaminate!
      - Automatically flushes pending edits if the user immediately triggers a new dictation (`cancel_active_auto_learn_observation`)!
      - 25ms mouse-click polling (`VK_LBUTTON` & `VK_RBUTTON` with `0x8001`) so short 40ms clicks
        are never missed and never corrupt the last word of the sentence!
      - Strict inflection, homophone, and full-word validation so unrelated words are never suggested.
    """
    orig_tokens = _extract_clean_tokens(injected_text)
    if not orig_tokens:
        return

    user_edited = False
    prev_mouse_down = False
    emitted_lock = threading.Lock()
    already_emitted = False

    def _evaluate_and_emit() -> None:
        nonlocal already_emitted
        with emitted_lock:
            if already_emitted or not user_edited:
                return
            already_emitted = True
        with _events_lock:
            events_snapshot = list(_post_paste_events)

        # Layer 1: Try UIAutomation surrounding_text diff (for native Windows apps)
        # Skip if surrounding_text contains much more unrelated context than the dictated text
        uia_after = try_read_uia_selection_and_context()
        # Si le focus est passé dans un champ mot de passe, ou dans une autre
        # fenêtre, les frappes observées ne concernent plus la dictée : on n'apprend rien.
        if uia_after.get("focused_is_password"):
            return
        try:
            if target_hwnd:
                fg_root = int(user32.GetAncestor(int(user32.GetForegroundWindow() or 0), 2) or 0)
                tgt_root = int(user32.GetAncestor(int(target_hwnd), 2) or 0) or int(target_hwnd)
                if fg_root and fg_root != tgt_root:
                    return
        except Exception:
            pass
        surrounding = uia_after.get("surrounding_text")
        if surrounding:
            injected_clean = " ".join(injected_text.split())
            surrounding_clean = " ".join(surrounding.split())
            if injected_clean in surrounding_clean or difflib.SequenceMatcher(None, injected_clean, surrounding_clean).ratio() >= 0.70:
                after_tokens = _extract_clean_tokens(surrounding)
                if len(after_tokens) <= max(len(orig_tokens) + 4, int(len(orig_tokens) * 1.5)):
                    pair = _match_tokens_diff(orig_tokens, after_tokens)
                    if pair:
                        try:
                            on_suggestion(pair[0], pair[1])
                            return
                        except Exception:
                            pass

        # Layer 2: Deterministic Virtual Keystroke Shadow Buffer (ONLY when zero mouse clicks & zero untracked nav!)
        shadow_after = _replay_shadow_buffer(injected_text, events_snapshot, initially_selected=initially_selected)
        if shadow_after is not None:
            pair = _match_tokens_diff(orig_tokens, _extract_clean_tokens(shadow_after))
            if pair:
                try:
                    on_suggestion(pair[0], pair[1])
                    return
                except Exception:
                    pass

        # Layer 3: Strict Full-Word & Substring Mouse-Selection / Backspace Reconstructor
        pair = _solve_mouse_full_word_edit(orig_tokens, events_snapshot)
        if pair:
            try:
                on_suggestion(pair[0], pair[1])
                return
            except Exception:
                pass

    _active_observer_flush["fn"] = _evaluate_and_emit

    try:
        # Poll every 25ms for up to 45.0s (1800 iterations) — 0% CPU, catches corrections even after reading a long prompt
        for _ in range(1800):
            time.sleep(0.025)
            if _last_injection_state.get("gen_id") != gen_id:
                return
            if target_hwnd and user32.GetForegroundWindow() != target_hwnd:
                if user_edited:
                    _evaluate_and_emit()
                return

            now = time.perf_counter()
            l_state = user32.GetAsyncKeyState(0x01)
            r_state = user32.GetAsyncKeyState(0x02)
            is_mouse_down = bool((l_state | r_state) & 0x8000)
            was_clicked_since_last = bool((l_state | r_state) & 0x0001)
            if (is_mouse_down and not prev_mouse_down) or (was_clicked_since_last and not prev_mouse_down):
                post_paste_key_activity["last_mouse_click_ts"] = now
                with _events_lock:
                    _post_paste_events.append((now, "MOUSE_CLICK", ""))
            prev_mouse_down = is_mouse_down

            last_enter = post_paste_key_activity["last_enter_ts"]
            last_bs = post_paste_key_activity["last_backspace_ts"]
            last_nav = post_paste_key_activity["last_edit_nav_ts"]
            last_mc = post_paste_key_activity["last_mouse_click_ts"]
            last_ch = post_paste_key_activity["last_char_ts"]

            has_edit_gesture = (last_bs > paste_ts) or (last_nav > paste_ts) or (last_mc > paste_ts) or initially_selected
            has_text_mutation = (last_ch > paste_ts) or (last_bs > paste_ts)

            # If the user pressed Enter (sent message) without having modified any text, stop observing!
            if last_enter > paste_ts and not (has_edit_gesture and has_text_mutation):
                return

            if has_edit_gesture and has_text_mutation:
                user_edited = True
                last_text_edit = max(last_bs, last_ch)
                # Solve immediately on Enter, or after 1.35s without further typing/backspace
                if last_enter > last_text_edit or (now - last_text_edit) >= 1.35:
                    break

        if user_edited and _last_injection_state.get("gen_id") == gen_id:
            _evaluate_and_emit()
    finally:
        if _active_observer_flush.get("fn") == _evaluate_and_emit:
            _active_observer_flush["fn"] = None
