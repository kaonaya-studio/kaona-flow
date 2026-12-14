"""GlobalHotkeyManager for Ubuntu / Linux: shares 100% of shortcut state-machine logic with
`engine/win32/hotkeys.py` (Push-to-Talk, Hands-Free toggle, double-tap, Alt+; / Alt+: / Alt+! / Alt+M),
driven by `LinuxEventTap`:
  - Wayland : portail `org.freedesktop.portal.GlobalShortcuts`, qui envoie des
    actions (appui / relâchement) et non des touches ; elles sont traitées par `_on_portal_shortcut`.
  - X11 (ou /dev/input ouvert par l'administrateur) : touches via `evdev` / `pynput`."""

import threading
import time
from typing import Dict, Set

from engine.win32 import hotkeys as win_hotkeys
from engine.linux.keys import LinuxEventTap, set_keyboard_layout_hint


class LinuxHotkeyManager(win_hotkeys.GlobalHotkeyManager):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._rebuild_watched_vks()
        self._raw_settings: Dict = {}
        self._portal_lock = threading.Lock()
        self._portal_active: Set[str] = set()
        self._tap = LinuxEventTap(
            self._on_linux_key,
            on_action=self._on_portal_shortcut,
            settings_getter=lambda: dict(self._raw_settings),
            on_actions_reset=self._release_portal_actions,
        )

    def update_config(self, settings: Dict) -> None:
        if settings and "keyboard_layout" in settings:
            set_keyboard_layout_hint(str(settings.get("keyboard_layout") or "azerty"))
        if settings:
            self._raw_settings = dict(settings)
        super().update_config(settings)

    def _on_linux_key(self, vk: int, is_down: bool) -> None:
        if vk in self._watched_vks:
            self._handle_key_event(vk, is_down, not is_down)

    @staticmethod
    def _spawn(fn) -> None:
        if fn is not None:
            threading.Thread(target=fn, daemon=True).start()

    def _on_portal_shortcut(self, action_id: str, pressed: bool) -> None:
        """Même logique que `_handle_key_event`, mais au niveau des actions. Idempotent : un appui
        déjà vu ou un relâchement sans appui est ignoré."""
        with self._portal_lock:
            if pressed:
                if action_id in self._portal_active:
                    return
                self._portal_active.add(action_id)
            else:
                if action_id not in self._portal_active:
                    return
                self._portal_active.discard(action_id)
            self._dispatch_portal_action(action_id, pressed, time.perf_counter())

    def _dispatch_portal_action(self, action_id: str, pressed: bool, now: float) -> None:
        if action_id == "ptt":
            if pressed:
                if self._handsfree_active:
                    self._handsfree_active = False
                    self._ptt_active = False
                    self._spawn(self.on_handsfree_toggle)
                    return
                if self.double_tap_handsfree and (now - self._last_ptt_tap_ts) < 0.35:
                    self._last_ptt_tap_ts = 0.0
                    self._ptt_active = False
                    self._handsfree_active = True
                    self._spawn(self.on_handsfree_toggle)
                    return
                if not self._ptt_active:
                    self._ptt_active = True
                    self._ptt_down_ts = now
                    self._other_key_pressed_during_ptt = False
                    self._spawn(self.on_ptt_start)
                return
            if self._ptt_active:
                self._ptt_active = False
                if (now - self._ptt_down_ts) < 0.24 and not self._other_key_pressed_during_ptt:
                    self._last_ptt_tap_ts = now
                    if self.tap_ptt_to_toggle:
                        self._handsfree_active = True
                        self._spawn(self.on_promote_to_handsfree)
                        return
                self._spawn(self.on_ptt_stop)
            return

        if not pressed:
            return
        if self._ptt_active:
            self._other_key_pressed_during_ptt = True

        if action_id == "dismiss":
            if self._ptt_active or self._handsfree_active:
                self._ptt_active = False
                self._handsfree_active = False
                self._spawn(self.on_dismiss)
        elif action_id == "handsfree":
            self._handsfree_active = not self._handsfree_active
            self._ptt_active = False
            self._spawn(self.on_handsfree_toggle)
        elif action_id == "paste_last":
            self._spawn(self.on_paste_last)
        elif action_id == "command":
            self._spawn(self.on_selection_rewrite_trigger or self.on_command_trigger)
        elif action_id == "quick_rephrase":
            self._spawn(self.on_quick_rephrase_trigger)
        elif action_id == "quick_rephrase_prev":
            self._spawn(self.on_quick_rephrase_prev_trigger)
        elif action_id == "prompt_architect":
            if self.on_prompt_architect_trigger:
                self._handsfree_active = not self._handsfree_active
                self._ptt_active = False
                self._spawn(self.on_prompt_architect_trigger)
        elif action_id == "context_basket":
            self._spawn(self.on_context_basket_trigger)
        elif action_id == "conference_bookmark":
            self._spawn(self.on_conference_bookmark_trigger)
        elif action_id == "email_reply":
            self._spawn(self.on_email_reply_trigger)
        elif action_id == "vision_aware":
            self._spawn(self.on_vision_aware_trigger)

    def _release_portal_actions(self) -> None:
        """Arrêt, perte de session ou de connexion : relâche tout ce qui est tenu (micro compris)."""
        with self._portal_lock:
            held = set(self._portal_active)
            self._portal_active.clear()
            # Seul le push-to-talk a un effet au relâchement. Relâchement forcé : on arrête la
            # dictée, sans la règle « appui bref → mains libres ».
            if "ptt" in held and self._ptt_active:
                self._ptt_active = False
                self._spawn(self.on_ptt_stop)

    def start(self) -> None:
        self._stop_event.clear()
        self._tap.start()

    def stop(self) -> None:
        self._stop_event.set()
        self._tap.stop()
        self._release_portal_actions()
