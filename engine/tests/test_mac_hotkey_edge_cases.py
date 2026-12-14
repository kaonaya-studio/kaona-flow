"""macOS shortcuts: edge cases left after PR #15 (from the closed PR #16, rewritten on #15).

1. Control as push-to-talk: a quick Control+C is not a short tap of Control (which starts
   hands-free dictation). The event tap used to drop C, a key no shortcut watches.
2. A non-modifier key (F5) held while push-to-talk is changed in Settings: its release still
   ends the dictation. #15 empties the held keys on every change and F5 is no longer watched,
   so the release was dropped and the dictation stayed open.

Like the Windows hook, the Mac tap now lets every key through while push-to-talk is held.
The clock and the callback threads are faked: the 0.24 s tap threshold is checked exactly.
engine.macos.keys needs PyObjC (Quartz, AppKit); it is stubbed so the test runs anywhere.
"""
import sys
import threading
import types
import unittest
from unittest import mock

from engine.shared import hotkeys_core as core
from engine.storage.db import DEFAULT_SETTINGS

LCTRL, LCMD, ROPT = core.VK_LCONTROL, core.VK_LWIN, core.VK_RMENU
KEY_C, KEY_X, KEY_F5 = ord("C"), ord("X"), 0x74


class _FakeTap:
    def __init__(self, on_key):
        self.on_key = on_key

    def start(self):
        pass

    def stop(self):
        pass


def _import_mac_manager():
    fake_keys = types.ModuleType("engine.macos.keys")
    fake_keys.EventTap = _FakeTap
    with mock.patch.dict(sys.modules, {"engine.macos.keys": fake_keys}):
        sys.modules.pop("engine.macos.hotkeys", None)
        from engine.macos.hotkeys import MacHotkeyManager
    return MacHotkeyManager


class _NowThread:
    """Runs the callback at start(), on the caller's thread."""

    def __init__(self, target, daemon=None):
        self.start = target


class MacHotkeyEdgeCases(unittest.TestCase):
    def setUp(self):
        self.clock = 100.0
        fakes = {
            "threading": types.SimpleNamespace(Thread=_NowThread, Event=threading.Event),
            "time": types.SimpleNamespace(perf_counter=lambda: self.clock, sleep=lambda _s: None),
        }
        for name, fake in fakes.items():
            patcher = mock.patch.object(core, name, fake)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.fired = []
        say = lambda word: lambda: self.fired.append(word)  # noqa: E731
        self.mgr = _import_mac_manager()(
            on_ptt_start=say("start"),
            on_ptt_stop=say("stop"),
            on_handsfree_toggle=say("handsfree"),
            on_command_trigger=say("command"),
            on_dismiss=say("dismiss"),
            on_paste_last=say("paste"),
            on_promote_to_handsfree=say("promote"),
        )
        self.apply()

    def apply(self, **changes):
        self.mgr.update_config(dict(DEFAULT_SETTINGS, **changes))

    def key(self, vk, down, after=0.02):
        self.clock += after
        self.mgr._tap.on_key(vk, down)

    def fresh(self):
        """Far from the previous press (no double tap), nothing fired yet."""
        self.clock += 2.0
        self.fired.clear()

    # 1. Quick Control+C with Control as push-to-talk

    def test_quick_control_c_is_not_a_tap(self):
        self.apply(shortcut_ptt="Ctrl")
        self.fresh()
        self.key(LCTRL, True)
        self.key(KEY_C, True)
        self.key(KEY_C, False)
        self.key(LCTRL, False)  # 0.06 s after Control went down: under the 0.24 s tap threshold
        self.assertEqual(self.fired, ["start", "stop"])
        self.assertFalse(self.mgr._handsfree_active)

    def test_quick_control_alone_is_still_a_tap(self):
        self.apply(shortcut_ptt="Ctrl")
        self.fresh()
        self.key(LCTRL, True)
        self.key(LCTRL, False, 0.05)
        self.assertEqual(self.fired, ["start", "promote"])

    def test_typing_while_holding_push_to_talk_keeps_dictating(self):
        self.apply(shortcut_ptt="Ctrl")
        self.fresh()
        self.key(LCTRL, True)
        self.key(KEY_X, True, 0.5)
        self.key(KEY_X, False)
        self.assertEqual(self.fired, ["start"], "releasing another key ended the dictation")
        self.key(LCTRL, False, 0.5)
        self.assertEqual(self.fired, ["start", "stop"])

    def test_control_released_before_c(self):
        # Ordinary rollover: Control up before C. C's release comes after the dictation ended;
        # dropped, C stayed "held" for 1.8 s and the next Control press matched nothing.
        self.apply(shortcut_ptt="Ctrl")
        self.fresh()
        self.key(LCTRL, True)
        self.key(KEY_C, True, 0.3)
        self.key(LCTRL, False, 0.3)
        self.key(KEY_C, False)
        self.assertEqual(self.fired, ["start", "stop"])
        self.assertEqual(self.mgr._pressed_vks, {})
        self.key(LCTRL, True, 0.5)  # under the 1.8 s expiry of a key seen as held
        self.key(LCTRL, False, 0.5)
        self.assertEqual(self.fired, ["start", "stop", "start", "stop"])

    def test_unwatched_keys_are_ignored_outside_dictation(self):
        self.fresh()
        self.key(KEY_C, True)
        self.key(KEY_C, False)
        self.assertEqual(self.fired, [])
        self.assertEqual(self.mgr._pressed_vks, {})

    # 2. Non-modifier key held while push-to-talk is changed

    def test_key_held_while_its_shortcut_changes(self):
        self.apply(shortcut_ptt="F5")
        self.fresh()
        self.key(KEY_F5, True)
        self.assertEqual(self.fired, ["start"])
        self.apply(shortcut_ptt="RightAlt")
        self.key(KEY_F5, False, 1.0)
        self.assertEqual(self.fired, ["start", "stop"], "the dictation stayed open")

        self.fresh()
        self.key(KEY_F5, True)
        self.key(KEY_F5, False, 1.0)
        self.assertEqual(self.fired, [], "F5 still starts a dictation after the change")

        self.fresh()
        self.key(ROPT, True)
        self.key(ROPT, False, 1.0)
        self.assertEqual(self.fired, ["start", "stop"])

    def test_modifier_held_while_its_shortcut_changes(self):
        self.apply(shortcut_ptt="Ctrl")
        self.fresh()
        self.key(LCTRL, True)
        self.apply(shortcut_ptt="F5")
        self.key(LCTRL, False, 1.0)
        self.assertEqual(self.fired, ["start", "stop"])

    # 3. What the recorder saves for the right Control / right Command of a Mac keyboard

    def test_recorded_right_control_and_right_command(self):
        for spec, vk, other in (("RCtrl", core.VK_RCONTROL, ROPT), ("RWin", core.VK_RWIN, LCMD)):
            self.apply(shortcut_ptt=spec)
            for pressed, expected in ((vk, ["start", "stop"]), (other, [])):
                self.fresh()
                self.key(pressed, True)
                self.key(pressed, False, 1.0)
                self.assertEqual(self.fired, expected, f"{spec}: key {pressed:#x}")

    def test_unrelated_settings_change_keeps_dictating(self):
        self.apply(shortcut_ptt="F5")
        self.fresh()
        self.key(KEY_F5, True)
        self.apply(shortcut_ptt="F5", play_sound_cues=False)
        self.assertEqual(self.fired, ["start"])
        self.key(KEY_F5, False, 1.0)
        self.assertEqual(self.fired, ["start", "stop"])


if __name__ == "__main__":
    unittest.main()
