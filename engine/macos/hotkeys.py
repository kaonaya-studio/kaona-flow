"""GlobalHotkeyManager for macOS: same shortcut logic as Windows (engine/shared/hotkeys_core.py)
(settings, combos, push-to-talk, double tap), fed by a CGEventTap instead of WH_KEYBOARD_LL."""

from typing import Dict

from engine.shared import hotkeys_core as win_hotkeys
from engine.macos.keys import EventTap

# A MacBook has no right Control: the Windows default push-to-talk (RightCtrl) becomes
# Right Option, and the Win key of the Windows defaults is Command.
MAC_DEFAULTS = {
    "rightctrl": "RightAlt",
    "ctrl+win": "Ctrl+Cmd",
}


def _mac_shortcut(spec: str) -> str:
    return MAC_DEFAULTS.get((spec or "").strip().lower().replace(" ", ""), spec)


class MacHotkeyManager(win_hotkeys.HotkeyManagerCore):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.ptt_vks = {win_hotkeys.VK_RMENU}
        self._rebuild_watched_vks()
        self._tap = EventTap(self._on_mac_key)

    def update_config(self, settings: Dict) -> None:
        patched = dict(settings or {})
        # A blank value means the default too (the core would fall back to Right Control).
        patched["shortcut_ptt"] = _mac_shortcut(patched.get("shortcut_ptt") or "RightCtrl")
        patched["shortcut_ptt_alt"] = _mac_shortcut(patched.get("shortcut_ptt_alt", "Ctrl+Win"))
        super().update_config(patched)

    def _on_mac_key(self, vk: int, is_down: bool) -> None:
        # Like the Windows hook (engine/win32/hotkeys.py): while push-to-talk is held, every key
        # goes through, not only the shortcut keys. Otherwise:
        #  - Control+C typed quickly with Control as push-to-talk looked like a short tap of
        #    Control alone, which starts hands-free dictation;
        #  - the release of a key held while its shortcut was changed in Settings (F5 → another
        #    key) was dropped, and the dictation stayed open.
        # The release of a key seen as held also goes through (Control+C with Control released
        # first): dropped, C stayed held for 1.8 s and the next Control press matched nothing.
        # (Kaona's own ⌘V and backspaces never reach here: EventTap drops SELF_TAG events.)
        if vk in self._watched_vks or self._ptt_active or (not is_down and vk in self._pressed_vks):
            self._handle_key_event(vk, is_down, not is_down)

    def start(self) -> None:
        self._stop_event.clear()
        self._tap.start()

    def stop(self) -> None:
        self._stop_event.set()
        self._tap.stop()
