"""Shortcut defaults: hold Ctrl+Win to dictate, Ctrl+Win+Space for hands-free, no other global default.

A shortcut left at an older default moves to the current one; a shortcut the user changed stays."""
import time
import unittest

from engine.shared import hotkeys_core as hk
from engine.storage import db as dbmod


class _Manager(hk.HotkeyManagerCore):
    def start(self):
        pass

    def stop(self):
        pass


def _manager(events):
    noop = lambda: None  # noqa: E731
    return _Manager(
        on_ptt_start=lambda: events.append("ptt_start"),
        on_ptt_stop=lambda: events.append("ptt_stop"),
        on_handsfree_toggle=lambda: events.append("handsfree"),
        on_command_trigger=noop,
        on_dismiss=noop,
        on_paste_last=noop,
        on_promote_to_handsfree=lambda: events.append("promote"),
    )


def _wait(events, n):
    deadline = time.time() + 1.0
    while len(events) < n and time.time() < deadline:
        time.sleep(0.01)
    time.sleep(0.05)


class DefaultsTests(unittest.TestCase):
    def test_only_dictation_has_a_global_default(self):
        d = dbmod.DEFAULT_SETTINGS
        self.assertEqual(d["shortcut_ptt"], "Ctrl+Win")
        self.assertEqual(d["shortcut_handsfree"], "Ctrl+Win+Space")
        for key in (
            "shortcut_ptt_alt", "shortcut_command", "shortcut_selection_rewrite", "shortcut_quick_rephrase",
            "shortcut_quick_rephrase_prev", "shortcut_context_basket", "shortcut_conference_bookmark",
            "shortcut_vision_aware", "shortcut_paste_last",
        ):
            self.assertEqual(d[key], "", key)

    def test_empty_shortcut_matches_nothing(self):
        mgr = _manager([])
        mgr.update_config(dict(dbmod.DEFAULT_SETTINGS))
        for attr in (
            "command_vks", "selection_rewrite_vks", "quick_rephrase_vks", "quick_rephrase_prev_vks",
            "vision_aware_vks", "context_basket_vks", "conference_bookmark_vks",
            "paste_last_vks", "ptt_alt_vks",
        ):
            self.assertEqual(getattr(mgr, attr), set(), attr)
        self.assertEqual(mgr.ptt_vks, {hk.VK_LCONTROL, hk.VK_LWIN})
        self.assertEqual(mgr.handsfree_vks, {hk.VK_LCONTROL, hk.VK_LWIN, hk.VK_SPACE})

    def test_space_while_holding_ctrl_win_keeps_the_dictation_hands_free(self):
        events = []
        mgr = _manager(events)
        mgr.update_config(dict(dbmod.DEFAULT_SETTINGS))
        mgr._handle_key_event(hk.VK_LCONTROL, True, False)
        mgr._handle_key_event(hk.VK_LWIN, True, False)
        _wait(events, 1)
        mgr._handle_key_event(hk.VK_SPACE, True, False)
        _wait(events, 2)
        for vk in (hk.VK_SPACE, hk.VK_LWIN, hk.VK_LCONTROL):
            mgr._handle_key_event(vk, False, True)
        _wait(events, 3)
        self.assertEqual(events, ["ptt_start", "promote"])


class MigrationTests(unittest.TestCase):
    def test_old_defaults_take_the_new_ones(self):
        stored = {
            "shortcut_ptt": "RightCtrl", "shortcut_ptt_alt": "Ctrl+Win", "shortcut_handsfree": "Ctrl+Shift+Alt",
            "shortcut_paste_last": "Shift+Alt+Z", "shortcut_command": "Alt+:",
        }
        out = dbmod.migrate_shortcut_defaults(stored)
        self.assertEqual(out["shortcut_ptt"], "Ctrl+Win")
        self.assertEqual(out["shortcut_ptt_alt"], "")
        self.assertEqual(out["shortcut_handsfree"], "Ctrl+Win+Space")
        self.assertEqual(out["shortcut_paste_last"], "")
        self.assertEqual(out["shortcut_command"], "")

    def test_changed_shortcuts_are_kept(self):
        stored = {
            "shortcut_ptt": "F9", "shortcut_ptt_alt": "Ctrl+Win", "shortcut_handsfree": "Ctrl+F9",
            "shortcut_paste_last": "Ctrl+Shift+E", "shortcut_quick_rephrase": "",
        }
        out = dbmod.migrate_shortcut_defaults(stored)
        self.assertEqual(out, {})

    def test_case_and_spaces_do_not_hide_an_old_default(self):
        out = dbmod.migrate_shortcut_defaults({"shortcut_paste_last": "shift + alt + z"})
        self.assertEqual(out, {"shortcut_paste_last": ""})


if __name__ == "__main__":
    unittest.main()
