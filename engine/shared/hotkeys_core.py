"""Global shortcut logic shared by every platform (settings, combos, push-to-talk, double tap).
Each platform feeds key events to `_handle_key_event`: the Windows low-level keyboard hook
(engine/win32/hotkeys.py), a CGEventTap on macOS, evdev on Linux.
(Was the platform-neutral part of engine/win32/hotkeys.py.)"""
import subprocess
import threading
import time
from typing import Any, Callable, Dict, Optional, Set

from .ascii_int import parse_ascii_uint

WH_KEYBOARD_LL = 13

WM_KEYDOWN = 0x0100
WM_KEYUP = 0x0101
WM_SYSKEYDOWN = 0x0104
WM_SYSKEYUP = 0x0105
WM_QUIT = 0x0012

# Common Virtual-Key codes
VK_MBUTTON = 0x04
VK_XBUTTON1 = 0x05  # Mouse4 (Back side button)
VK_XBUTTON2 = 0x06  # Mouse5 (Forward side button)
VK_ESCAPE = 0x1B
VK_SPACE = 0x20
VK_LSHIFT = 0xA0
VK_RSHIFT = 0xA1
VK_SHIFT = 0x10
VK_LCONTROL = 0xA2
VK_RCONTROL = 0xA3
VK_CONTROL = 0x11
VK_LMENU = 0xA4
VK_RMENU = 0xA5
VK_MENU = 0x12
VK_LWIN = 0x5B
VK_RWIN = 0x5C

KAONA_SELF_INJECT_TAG = 0x4B414F4E

KEY_NAME_TO_VK: Dict[str, int] = {
    "mousemiddle": VK_MBUTTON,
    "mbutton": VK_MBUTTON,
    "mouse3": VK_MBUTTON,
    "mouse4": VK_XBUTTON1,
    "xbutton1": VK_XBUTTON1,
    "mouse5": VK_XBUTTON2,
    "xbutton2": VK_XBUTTON2,
    "rightctrl": VK_RCONTROL,
    "rctrl": VK_RCONTROL,
    "leftctrl": VK_LCONTROL,
    "lctrl": VK_LCONTROL,
    "ctrl": VK_LCONTROL,
    "rightalt": VK_RMENU,
    "ralt": VK_RMENU,
    "altgr": VK_RMENU,
    "leftalt": VK_LMENU,
    "lalt": VK_LMENU,
    "alt": VK_LMENU,
    "rightshift": VK_RSHIFT,
    "rshift": VK_RSHIFT,
    "leftshift": VK_LSHIFT,
    "lshift": VK_LSHIFT,
    "shift": VK_LSHIFT,
    "win": VK_LWIN,
    "lwin": VK_LWIN,
    "rwin": VK_RWIN,
    # macOS names (engine/macos/keys.py maps Command to the Win codes, Option to Alt).
    # Without them "Ctrl+Cmd", the Mac default of the alternate push-to-talk, parsed as
    # Control alone: bare Control kept starting dictations whatever shortcut was chosen.
    "cmd": VK_LWIN,
    "command": VK_LWIN,
    "leftcmd": VK_LWIN,
    "lcmd": VK_LWIN,
    "rightcmd": VK_RWIN,
    "rcmd": VK_RWIN,
    "meta": VK_LWIN,
    "super": VK_LWIN,
    "⌘": VK_LWIN,
    "option": VK_LMENU,
    "opt": VK_LMENU,
    "leftoption": VK_LMENU,
    "rightoption": VK_RMENU,
    "roption": VK_RMENU,
    "⌥": VK_LMENU,
    "control": VK_LCONTROL,
    "leftcontrol": VK_LCONTROL,
    "rightcontrol": VK_RCONTROL,
    "⌃": VK_LCONTROL,
    "⇧": VK_LSHIFT,
    "escape": VK_ESCAPE,
    "esc": VK_ESCAPE,
    "space": VK_SPACE,
    "capslock": 0x14,
    "tab": 0x09,
    "insert": 0x2D,
    "pause": 0x13,
    "scrolllock": 0x91,
    "²": 0xDE,
    "backquote": 0xDE,
    "!": 0xDF,
    "§": 0xDF,
    "exclamation": 0xDF,
    "slash": 0xDF,
    ":": 0xBF,
    "/": 0xBF,
    ";": 0xBE,
    ".": 0xBE,
    ",": 0xBC,
    "?": 0xBC,
    "=": 0xBB,
    "*": 0xDC,
    "$": 0xDD,
    ")": 0xDB,
    "f1": 0x70,
    "f2": 0x71,
    "f3": 0x72,
    "f4": 0x73,
    "f5": 0x74,
    "f6": 0x75,
    "f7": 0x76,
    "f8": 0x77,
    "f9": 0x78,
    "f10": 0x79,
    "f11": 0x7A,
    "f12": 0x7B,
    "f13": 0x7C,
    "f14": 0x7D,
    "f15": 0x7E,
    "f16": 0x7F,
    "f17": 0x80,
    "f18": 0x81,
    "f19": 0x82,
    "f20": 0x83,
    "f21": 0x84,
    "f22": 0x85,
    "f23": 0x86,
    "f24": 0x87,
}

# Resolves a one-character key name to a virtual-key code; set by the platform layer
# (Windows: VkKeyScanW). None: such keys are ignored, as before on macOS and Linux.
CHAR_TO_VK: Optional[Callable[[str], int]] = None


def mirror_rewrite_shortcut(updates: Dict[str, Any]) -> None:
    """shortcut_selection_rewrite and shortcut_command start the same action (the Linux portal
    registers the second): a change to one is a change to both."""
    if "shortcut_selection_rewrite" in updates:
        updates["shortcut_command"] = updates["shortcut_selection_rewrite"]
    elif "shortcut_command" in updates:
        updates["shortcut_selection_rewrite"] = updates["shortcut_command"]


def align_rewrite_shortcuts(db: Any, settings: Dict[str, Any]) -> Dict[str, Any]:
    """Older versions could leave the two settings different (Settings changed only one, the
    reset button set shortcut_command to Ctrl+Shift+C): the rewrite shortcut wins."""
    rewrite = settings.get("shortcut_selection_rewrite") or "Alt+:"
    if settings.get("shortcut_command") == rewrite:
        return settings
    return db.update_settings({"shortcut_command": rewrite})


def _part_to_vk(p: str) -> Optional[int]:
    if p in KEY_NAME_TO_VK:
        return KEY_NAME_TO_VK[p]
    if len(p) == 1 and p.isascii() and p.isalnum():
        return ord(p.upper())
    if len(p) == 1:
        try:
            vk_scan = (CHAR_TO_VK(p) if CHAR_TO_VK else 0) & 0xFF
            if vk_scan and vk_scan != 0xFF:
                return int(vk_scan)
        except Exception:
            pass
        return None
    # Code de touche en chiffres ASCII seulement.
    return parse_ascii_uint(p)


def parse_shortcut_to_vks(spec: str) -> Set[int]:
    """Parses a human shortcut string like 'RightCtrl', 'Ctrl+Win', 'Mouse4', 'Alt+!' into VK codes.

    All or nothing: a combination with a key name it does not know matches nothing. Dropping the
    unknown part turned 'Ctrl+Cmd' into bare Control and 'Cmd+Space' into bare Space."""
    if not spec:
        return set()
    vks: Set[int] = set()
    for part in spec.split("+"):
        p = part.strip().lower()
        if not p:
            continue
        vk = _part_to_vk(p)
        if vk is None:
            return set()
        vks.add(vk)
    return vks


class HotkeyManagerCore:
    """Shortcut state machine; a platform subclass provides start() and stop()."""

    def __init__(
        self,
        on_ptt_start: Callable[[], None],
        on_ptt_stop: Callable[[], None],
        on_handsfree_toggle: Callable[[], None],
        on_command_trigger: Callable[[], None],
        on_dismiss: Callable[[], None],
        on_paste_last: Callable[[], None],
        on_promote_to_handsfree: Optional[Callable[[], None]] = None,
        on_prompt_architect_trigger: Optional[Callable[[], None]] = None,
        on_vision_aware_trigger: Optional[Callable[[], None]] = None,
        on_selection_rewrite_trigger: Optional[Callable[[], None]] = None,
        on_quick_rephrase_trigger: Optional[Callable[[], None]] = None,
        on_quick_rephrase_prev_trigger: Optional[Callable[[], None]] = None,
        on_context_basket_trigger: Optional[Callable[[], None]] = None,
        on_conference_bookmark_trigger: Optional[Callable[[], None]] = None,
        on_email_reply_trigger: Optional[Callable[[], None]] = None,
    ):
        self.on_ptt_start = on_ptt_start
        self.on_ptt_stop = on_ptt_stop
        self.on_handsfree_toggle = on_handsfree_toggle
        self.on_command_trigger = on_command_trigger
        self.on_dismiss = on_dismiss
        self.on_paste_last = on_paste_last
        self.on_promote_to_handsfree = on_promote_to_handsfree
        self.on_prompt_architect_trigger = on_prompt_architect_trigger
        self.on_vision_aware_trigger = on_vision_aware_trigger
        self.on_selection_rewrite_trigger = on_selection_rewrite_trigger
        self.on_quick_rephrase_trigger = on_quick_rephrase_trigger
        self.on_quick_rephrase_prev_trigger = on_quick_rephrase_prev_trigger
        self.on_context_basket_trigger = on_context_basket_trigger
        self.on_conference_bookmark_trigger = on_conference_bookmark_trigger
        self.on_email_reply_trigger = on_email_reply_trigger

        self.ptt_vks: Set[int] = {VK_RCONTROL}
        self.ptt_alt_vks: Set[int] = {VK_LCONTROL, VK_LWIN}
        self.handsfree_vks: Set[int] = {VK_LCONTROL, VK_LSHIFT, VK_LMENU}
        self.command_vks: Set[int] = {VK_LMENU, 0xBF}
        self.selection_rewrite_vks: Set[int] = {VK_LMENU, 0xBF}
        self.quick_rephrase_vks: Set[int] = {VK_LMENU, 0xBE}
        self.quick_rephrase_prev_vks: Set[int] = {VK_LMENU, VK_LSHIFT, 0xBE}
        self.prompt_architect_vks: Set[int] = {VK_LMENU, VK_LSHIFT, ord("A")}
        self.vision_aware_vks: Set[int] = {VK_LMENU, 0xDF}
        self.context_basket_vks: Set[int] = {VK_LMENU, VK_LSHIFT, 0xDF}
        self.conference_bookmark_vks: Set[int] = {VK_LMENU, ord("B")}
        self.email_reply_vks: Set[int] = {VK_LMENU, ord("M")}
        self.paste_last_vks: Set[int] = {VK_LSHIFT, VK_LMENU, ord("Z")}
        self.dismiss_vks: Set[int] = {VK_LSHIFT, VK_ESCAPE}
        self.double_tap_handsfree: bool = True
        self.tap_ptt_to_toggle: bool = True

        self._watched_vks: Set[int] = set()
        self._watched_mouse_vks: Set[int] = set()
        self._rebuild_watched_vks()

        self._pressed_vks: Dict[int, float] = {}
        self._other_key_pressed_during_ptt: bool = False
        self._ptt_active: bool = False
        self._ptt_down_ts: float = 0.0
        self._last_ptt_tap_ts: float = 0.0
        self._handsfree_active: bool = False
        self._combo_latched: bool = False

        self._kb_hook_id: Optional[int] = None
        self._thread_id: Optional[int] = None
        self._kb_hook_proc_ref: Optional[Any] = None  # Windows: the HOOKPROC kept alive
        self._hook_proc: Optional[subprocess.Popen] = None
        self._thread: Optional[threading.Thread] = None
        self._mouse_poll_thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()

    def _rebuild_watched_vks(self) -> None:
        all_vks = (
            set(self.ptt_vks)
            | set(self.ptt_alt_vks)
            | set(self.handsfree_vks)
            | set(self.selection_rewrite_vks)
            | set(self.quick_rephrase_vks)
            | set(self.quick_rephrase_prev_vks)
            | set(self.prompt_architect_vks)
            | set(self.vision_aware_vks)
            | set(self.context_basket_vks)
            | set(self.conference_bookmark_vks)
            | set(self.email_reply_vks)
            | set(self.paste_last_vks)
            | set(self.dismiss_vks)
            | {
                VK_ESCAPE,
                VK_LCONTROL,
                VK_RCONTROL,
                VK_CONTROL,
                VK_LSHIFT,
                VK_RSHIFT,
                VK_SHIFT,
                VK_LMENU,
                VK_RMENU,
                VK_MENU,
                VK_LWIN,
                VK_RWIN,
            }
        )
        self._watched_vks = all_vks
        self._watched_mouse_vks = {
            vk for vk in all_vks if vk in (VK_MBUTTON, VK_XBUTTON1, VK_XBUTTON2)
        }

    def update_config(self, settings: Dict) -> None:
        # Called on every settings change (PUT /api/settings): the new combinations replace the old
        # ones at once. Keys seen as held under the old configuration must not complete a combo now.
        self._pressed_vks = {}
        self._combo_latched = False
        self._last_ptt_tap_ts = 0.0
        raw_ptt = str(settings.get("shortcut_ptt") or "").strip()
        # A blank push-to-talk falls back to the default; an unreadable one is off rather than
        # silently replaced by Right Control (which kept an old Control shortcut alive).
        self.ptt_vks = parse_shortcut_to_vks(raw_ptt) if raw_ptt else {VK_RCONTROL}
        if raw_ptt and not self.ptt_vks:
            print(f"[hotkeys] Raccourci de dictée illisible, désactivé : {raw_ptt!r}", flush=True)
        self.ptt_alt_vks = parse_shortcut_to_vks(settings.get("shortcut_ptt_alt", "Ctrl+Win"))
        self.handsfree_vks = parse_shortcut_to_vks(settings.get("shortcut_handsfree", "Ctrl+Shift+Alt"))
        self.command_vks = parse_shortcut_to_vks(settings.get("shortcut_command", "Alt+:"))
        self.selection_rewrite_vks = parse_shortcut_to_vks(settings.get("shortcut_selection_rewrite", "Alt+:")) or {VK_LMENU, 0xBF}
        self.quick_rephrase_vks = parse_shortcut_to_vks(settings.get("shortcut_quick_rephrase", "Alt+;")) or {VK_LMENU, 0xBE}
        self.quick_rephrase_prev_vks = parse_shortcut_to_vks(settings.get("shortcut_quick_rephrase_prev", "Alt+Shift+;")) or {VK_LMENU, VK_LSHIFT, 0xBE}
        self.prompt_architect_vks = parse_shortcut_to_vks(settings.get("shortcut_prompt_architect", "Alt+Shift+A"))
        self.vision_aware_vks = parse_shortcut_to_vks(settings.get("shortcut_vision_aware", "Alt+!")) or {VK_LMENU, 0xDF}
        self.context_basket_vks = parse_shortcut_to_vks(settings.get("shortcut_context_basket", "Alt+Shift+!")) or {VK_LMENU, VK_LSHIFT, 0xDF}
        self.conference_bookmark_vks = parse_shortcut_to_vks(settings.get("shortcut_conference_bookmark", "Alt+B")) or {VK_LMENU, ord("B")}
        self.email_reply_vks = parse_shortcut_to_vks(settings.get("shortcut_email_reply", "Alt+M")) or {VK_LMENU, ord("M")}
        self.paste_last_vks = parse_shortcut_to_vks(settings.get("shortcut_paste_last", "Shift+Alt+Z"))
        raw_dismiss = (settings.get("shortcut_dismiss") or "Shift+Escape").strip()
        if raw_dismiss.lower() in ("escape", "esc", ""):
            raw_dismiss = "Shift+Escape"
        self.dismiss_vks = parse_shortcut_to_vks(raw_dismiss) or {VK_LSHIFT, VK_ESCAPE}
        self.double_tap_handsfree = bool(settings.get("double_tap_ptt_for_handsfree", True))
        self.tap_ptt_to_toggle = bool(settings.get("tap_ptt_to_toggle", True))
        self._rebuild_watched_vks()

    def set_handsfree_state(self, active: bool) -> None:
        self._handsfree_active = active
        if not active:
            self._ptt_active = False

    def _normalize_vk(self, vk: int) -> int:
        if vk == VK_SHIFT:
            return VK_LSHIFT
        if vk == VK_CONTROL:
            return VK_LCONTROL
        if vk == VK_MENU:
            return VK_LMENU
        return vk

    def _cleanup_expired_keys(self, now: float) -> None:
        """Pure-Python timestamp cleanup (zero Win32 syscalls inside the hook!)."""
        for vk, ts in list(self._pressed_vks.items()):
            if (now - ts) > 1.8:
                self._pressed_vks.pop(vk, None)

    def _is_exact_combo_pressed(self, target_vks: Set[int]) -> bool:
        if not target_vks:
            return False
        effective_pressed = set(self._pressed_vks.keys())
        if VK_RMENU in effective_pressed and VK_RMENU in target_vks and VK_LCONTROL not in target_vks:
            effective_pressed.discard(VK_LCONTROL)

        if len(target_vks) > 1:
            norm_pressed = set()
            for k in effective_pressed:
                if k == VK_RCONTROL and VK_RCONTROL not in target_vks and VK_LCONTROL in target_vks:
                    norm_pressed.add(VK_LCONTROL)
                elif k == VK_RSHIFT and VK_RSHIFT not in target_vks and VK_LSHIFT in target_vks:
                    norm_pressed.add(VK_LSHIFT)
                elif k == VK_RMENU and VK_RMENU not in target_vks and VK_LMENU in target_vks:
                    norm_pressed.add(VK_LMENU)
                elif k == VK_RWIN and VK_RWIN not in target_vks and VK_LWIN in target_vks:
                    norm_pressed.add(VK_LWIN)
                else:
                    norm_pressed.add(k)
            return target_vks == norm_pressed

        return target_vks == effective_pressed

    def _is_combo_held(self, target_vks: Set[int]) -> bool:
        if not target_vks:
            return False
        pressed = set(self._pressed_vks.keys())
        if len(target_vks) > 1:
            norm_pressed = set()
            for k in pressed:
                if k == VK_RCONTROL and VK_RCONTROL not in target_vks and VK_LCONTROL in target_vks:
                    norm_pressed.add(VK_LCONTROL)
                elif k == VK_RSHIFT and VK_RSHIFT not in target_vks and VK_LSHIFT in target_vks:
                    norm_pressed.add(VK_LSHIFT)
                elif k == VK_RMENU and VK_RMENU not in target_vks and VK_LMENU in target_vks:
                    norm_pressed.add(VK_LMENU)
                else:
                    norm_pressed.add(k)
            return target_vks.issubset(norm_pressed)
        return target_vks.issubset(pressed)

    def _handle_key_event(self, raw_vk: int, is_down: bool, is_up: bool) -> None:
        now = time.perf_counter()

        if is_down:
            self._cleanup_expired_keys(now)
            already_down = raw_vk in self._pressed_vks
            self._pressed_vks[raw_vk] = now

            if self._is_exact_combo_pressed(self.dismiss_vks) and (self._ptt_active or self._handsfree_active):
                self._combo_latched = True
                self._ptt_active = False
                self._handsfree_active = False
                threading.Thread(target=self.on_dismiss, daemon=True).start()
                return

            if self._ptt_active and raw_vk not in self.ptt_vks and raw_vk not in self.ptt_alt_vks:
                self._other_key_pressed_during_ptt = True

            if already_down:
                return

            if not self._combo_latched:
                if self._is_exact_combo_pressed(self.handsfree_vks):
                    self._combo_latched = True
                    self._handsfree_active = not self._handsfree_active
                    self._ptt_active = False
                    threading.Thread(target=self.on_handsfree_toggle, daemon=True).start()
                    return

                if self._is_exact_combo_pressed(self.paste_last_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_paste_last, daemon=True).start()
                    return

                # shortcut_command is the same action under another name (the one the Linux portal
                # registers); the engine keeps it equal to shortcut_selection_rewrite. Matching both
                # left the old combination active after a change in Settings.
                if self._is_exact_combo_pressed(self.selection_rewrite_vks):
                    self._combo_latched = True
                    target_fn = self.on_selection_rewrite_trigger or self.on_command_trigger
                    threading.Thread(target=target_fn, daemon=True).start()
                    return

                if self.on_quick_rephrase_prev_trigger and self._is_exact_combo_pressed(self.quick_rephrase_prev_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_quick_rephrase_prev_trigger, daemon=True).start()
                    return

                if self.on_quick_rephrase_trigger and self._is_exact_combo_pressed(self.quick_rephrase_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_quick_rephrase_trigger, daemon=True).start()
                    return

                if self.on_prompt_architect_trigger and self._is_exact_combo_pressed(self.prompt_architect_vks):
                    self._combo_latched = True
                    self._handsfree_active = not self._handsfree_active
                    self._ptt_active = False
                    threading.Thread(target=self.on_prompt_architect_trigger, daemon=True).start()
                    return

                if self.on_context_basket_trigger and self._is_exact_combo_pressed(self.context_basket_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_context_basket_trigger, daemon=True).start()
                    return

                if self.on_conference_bookmark_trigger and self._is_exact_combo_pressed(self.conference_bookmark_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_conference_bookmark_trigger, daemon=True).start()
                    return

                if self.on_email_reply_trigger and self._is_exact_combo_pressed(self.email_reply_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_email_reply_trigger, daemon=True).start()
                    return

                if self.on_vision_aware_trigger and self._is_exact_combo_pressed(self.vision_aware_vks):
                    self._combo_latched = True
                    threading.Thread(target=self.on_vision_aware_trigger, daemon=True).start()
                    return

            ptt_match = (
                self._is_exact_combo_pressed(self.ptt_vks)
                or self._is_exact_combo_pressed(self.ptt_alt_vks)
            )
            if ptt_match:
                if self._handsfree_active:
                    self._handsfree_active = False
                    self._ptt_active = False
                    threading.Thread(target=self.on_handsfree_toggle, daemon=True).start()
                    return

                if self.double_tap_handsfree and (now - self._last_ptt_tap_ts) < 0.35:
                    self._last_ptt_tap_ts = 0.0
                    self._ptt_active = False
                    self._handsfree_active = True
                    threading.Thread(target=self.on_handsfree_toggle, daemon=True).start()
                    return

                if not self._ptt_active:
                    self._ptt_active = True
                    self._ptt_down_ts = now
                    self._other_key_pressed_during_ptt = False
                    threading.Thread(target=self.on_ptt_start, daemon=True).start()

        elif is_up:
            self._pressed_vks.pop(raw_vk, None)
            # Clear combo_latched whenever all keys are released OR a non-modifier trigger key is released
            # so holding Alt and pressing ';' repeatedly cycles variations effortlessly!
            if not self._pressed_vks or raw_vk not in (
                VK_LMENU, VK_RMENU, VK_MENU, VK_LCONTROL, VK_RCONTROL, VK_CONTROL,
                VK_LSHIFT, VK_RSHIFT, VK_SHIFT, VK_LWIN, VK_RWIN,
            ):
                self._combo_latched = False

            if self._ptt_active:
                still_holding_primary = self._is_combo_held(self.ptt_vks)
                still_holding_alt = self._is_combo_held(self.ptt_alt_vks)
                if not still_holding_primary and not still_holding_alt:
                    self._ptt_active = False
                    hold_dur = now - self._ptt_down_ts

                    if hold_dur < 0.24 and not self._other_key_pressed_during_ptt:
                        self._last_ptt_tap_ts = now
                        if self.tap_ptt_to_toggle:
                            self._handsfree_active = True
                            if self.on_promote_to_handsfree:
                                threading.Thread(target=self.on_promote_to_handsfree, daemon=True).start()
                            return

                    threading.Thread(target=self.on_ptt_stop, daemon=True).start()
