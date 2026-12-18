"""macOS: a shortcut changed in Settings replaces the old one at once.

The Mac default of the alternate push-to-talk is "Ctrl+Win", rewritten "Ctrl+Cmd". "cmd" was not a
known key name and the parser dropped it, so the alternate push-to-talk was bare Control: whatever
shortcut the user chose, pressing Control alone kept starting dictations.

engine.macos.keys needs PyObjC (Quartz, AppKit); it is stubbed here so the manager runs anywhere.
"""
import sys
import time
import types
import unittest

from engine.shared import hotkeys_core as hk


class _FakeTap:
    def __init__(self, on_key):
        self.on_key = on_key

    def start(self):
        pass

    def stop(self):
        pass


def _mac_manager(events):
    fake_keys = types.ModuleType("engine.macos.keys")
    fake_keys.EventTap = _FakeTap
    saved = sys.modules.get("engine.macos.keys")
    sys.modules["engine.macos.keys"] = fake_keys
    sys.modules.pop("engine.macos.hotkeys", None)
    try:
        from engine.macos.hotkeys import MacHotkeyManager
    finally:
        if saved is not None:
            sys.modules["engine.macos.keys"] = saved
        else:
            sys.modules.pop("engine.macos.keys", None)
        sys.modules.pop("engine.macos.hotkeys", None)
    noop = lambda: None  # noqa: E731
    return MacHotkeyManager(
        on_ptt_start=lambda: events.append("ptt_start"),
        on_ptt_stop=lambda: events.append("ptt_stop"),
        on_handsfree_toggle=lambda: events.append("handsfree"),
        on_command_trigger=noop,
        on_dismiss=noop,
        on_paste_last=noop,
        on_promote_to_handsfree=lambda: events.append("promote"),
    )


def _hold(mgr, vks, seconds=0.3):
    for vk in vks:
        mgr._handle_key_event(vk, True, False)
    time.sleep(seconds)
    for vk in reversed(vks):
        mgr._handle_key_event(vk, False, True)


def _settle(events, n=1, timeout=1.0):
    deadline = time.time() + timeout
    while len(events) < n and time.time() < deadline:
        time.sleep(0.01)
    time.sleep(0.05)


class ParseTests(unittest.TestCase):
    def test_mac_key_names(self):
        self.assertEqual(hk.parse_shortcut_to_vks("Ctrl+Cmd"), {hk.VK_LCONTROL, hk.VK_LWIN})
        self.assertEqual(hk.parse_shortcut_to_vks("Option+Space"), {hk.VK_LMENU, hk.VK_SPACE})
        self.assertEqual(hk.parse_shortcut_to_vks("RightOption"), {hk.VK_RMENU})
        self.assertEqual(hk.parse_shortcut_to_vks("Control"), {hk.VK_LCONTROL})
        self.assertEqual(hk.parse_shortcut_to_vks("⌘+⇧+A"), {hk.VK_LWIN, hk.VK_LSHIFT, ord("A")})

    def test_unknown_part_matches_nothing(self):
        # Used to shrink to the known keys: "Ctrl+Hyper" became bare Control, "Hyper+Space" bare Space.
        self.assertEqual(hk.parse_shortcut_to_vks("Ctrl+Hyper"), set())
        self.assertEqual(hk.parse_shortcut_to_vks("Hyper+Space"), set())

    def test_windows_names_unchanged(self):
        self.assertEqual(hk.parse_shortcut_to_vks("Ctrl+Win"), {hk.VK_LCONTROL, hk.VK_LWIN})
        self.assertEqual(hk.parse_shortcut_to_vks("Alt+Shift+A"), {hk.VK_LMENU, hk.VK_LSHIFT, ord("A")})
        self.assertEqual(hk.parse_shortcut_to_vks("F5"), {0x74})


class MacShortcutChangeTests(unittest.TestCase):
    def test_bare_control_is_not_push_to_talk(self):
        events = []
        mgr = _mac_manager(events)
        mgr.update_config({"shortcut_ptt": "F5", "shortcut_ptt_alt": "Ctrl+Cmd"})
        _hold(mgr, [hk.VK_LCONTROL])
        _settle(events)
        self.assertEqual(events, [], "bare Control started a dictation")

        _hold(mgr, [hk.VK_LCONTROL, hk.VK_LWIN])
        _settle(events, 2)
        self.assertIn("ptt_start", events, "Control+Command (the alternate push-to-talk) did nothing")

    def test_old_ptt_stops_right_after_change(self):
        events = []
        mgr = _mac_manager(events)
        mgr.update_config({"shortcut_ptt": "Ctrl", "shortcut_ptt_alt": ""})
        _hold(mgr, [hk.VK_LCONTROL])
        _settle(events, 2)
        self.assertEqual(events[:1], ["ptt_start"])

        mgr.update_config({"shortcut_ptt": "F6", "shortcut_ptt_alt": ""})
        events.clear()
        _hold(mgr, [hk.VK_LCONTROL])
        _settle(events)
        self.assertEqual(events, [], "the old Control shortcut still started a dictation")

        _hold(mgr, [0x75])
        _settle(events, 2)
        self.assertEqual(events[:1], ["ptt_start"])

    def test_unreadable_ptt_is_off_not_right_control(self):
        events = []
        mgr = _mac_manager(events)
        mgr.update_config({"shortcut_ptt": "Ctrl+Hyper", "shortcut_ptt_alt": ""})
        self.assertEqual(mgr.ptt_vks, set())
        _hold(mgr, [hk.VK_LCONTROL])
        _hold(mgr, [hk.VK_RCONTROL])
        _settle(events)
        self.assertEqual(events, [])

    def test_blank_ptt_uses_mac_default(self):
        mgr = _mac_manager([])
        mgr.update_config({"shortcut_ptt": "", "shortcut_ptt_alt": ""})
        self.assertEqual(mgr.ptt_vks, {hk.VK_FN})

    def test_mac_defaults_are_fn_and_fn_space(self):
        mgr = _mac_manager([])
        mgr.update_config({"shortcut_ptt": "Ctrl+Win", "shortcut_ptt_alt": "", "shortcut_handsfree": "Ctrl+Win+Space"})
        self.assertEqual(mgr.ptt_vks, {hk.VK_FN})
        self.assertEqual(mgr.handsfree_vks, {hk.VK_FN, hk.VK_SPACE})

    def test_space_after_push_to_talk_goes_hands_free(self):
        events = []
        mgr = _mac_manager(events)
        mgr.update_config({"shortcut_ptt": "Ctrl+Win", "shortcut_ptt_alt": "", "shortcut_handsfree": "Ctrl+Win+Space"})
        mgr._handle_key_event(hk.VK_FN, True, False)
        _settle(events, 1)
        mgr._handle_key_event(hk.VK_SPACE, True, False)
        _settle(events, 2)
        mgr._handle_key_event(hk.VK_SPACE, False, True)
        mgr._handle_key_event(hk.VK_FN, False, True)
        _settle(events, 3)
        self.assertEqual(events, ["ptt_start", "promote"], events)

    def test_empty_shortcuts_are_off(self):
        mgr = _mac_manager([])
        mgr.update_config({"shortcut_command": "", "shortcut_selection_rewrite": "", "shortcut_quick_rephrase": "",
                           "shortcut_paste_last": ""})
        self.assertEqual(mgr.selection_rewrite_vks, set())
        self.assertEqual(mgr.quick_rephrase_vks, set())
        self.assertEqual(mgr.paste_last_vks, set())

    def test_change_clears_keys_held_under_old_config(self):
        mgr = _mac_manager([])
        mgr._handle_key_event(hk.VK_LCONTROL, True, False)
        mgr.update_config({"shortcut_ptt": "F6"})
        self.assertEqual(mgr._pressed_vks, {})
        self.assertFalse(mgr._combo_latched)


if __name__ == "__main__":
    unittest.main()
