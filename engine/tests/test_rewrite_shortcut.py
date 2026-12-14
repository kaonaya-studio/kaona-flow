"""A changed "rewrite selection" shortcut must replace the old one at once.

shortcut_selection_rewrite and shortcut_command start the same action. The matcher used to
accept either, so after changing the first in Settings the old combination (still held by
shortcut_command) kept working.
"""
import time
import unittest

from engine.win32.hotkeys import align_rewrite_shortcuts, mirror_rewrite_shortcut
from engine.win32 import hotkeys as hk


def _press_combo(mgr, spec):
    vks = sorted(hk.parse_shortcut_to_vks(spec))
    for vk in vks:
        mgr._handle_key_event(vk, True, False)
    for vk in reversed(vks):
        mgr._handle_key_event(vk, False, True)


class RewriteShortcutTests(unittest.TestCase):
    def _manager(self, fired):
        noop = lambda: None  # noqa: E731
        return hk.GlobalHotkeyManager(
            on_ptt_start=noop,
            on_ptt_stop=noop,
            on_handsfree_toggle=noop,
            on_command_trigger=lambda: fired.append("command"),
            on_dismiss=noop,
            on_paste_last=noop,
            on_selection_rewrite_trigger=lambda: fired.append("rewrite"),
        )

    def _wait(self, fired, n):
        deadline = time.time() + 1.0
        while len(fired) < n and time.time() < deadline:
            time.sleep(0.01)

    def test_old_combination_stops_after_change(self):
        fired = []
        mgr = self._manager(fired)
        mgr.update_config({"shortcut_selection_rewrite": "Alt+:", "shortcut_command": "Alt+:"})
        _press_combo(mgr, "Alt+:")
        self._wait(fired, 1)
        self.assertEqual(fired, ["rewrite"])

        # What Settings used to save: only shortcut_selection_rewrite changes.
        mgr.update_config({"shortcut_selection_rewrite": "Alt+Shift+R", "shortcut_command": "Alt+:"})
        fired.clear()
        _press_combo(mgr, "Alt+:")
        time.sleep(0.2)
        self.assertEqual(fired, [], "the old Alt+: still started the rewrite")
        _press_combo(mgr, "Alt+Shift+R")
        self._wait(fired, 1)
        self.assertEqual(fired, ["rewrite"])

    def test_settings_api_mirrors_both_names(self):
        u = {"shortcut_selection_rewrite": "Alt+Shift+R"}
        mirror_rewrite_shortcut(u)
        self.assertEqual(u["shortcut_command"], "Alt+Shift+R")
        u = {"shortcut_command": "Ctrl+Alt+K"}
        mirror_rewrite_shortcut(u)
        self.assertEqual(u["shortcut_selection_rewrite"], "Ctrl+Alt+K")

    def test_startup_aligns_a_stale_command_shortcut(self):
        class FakeDb:
            def __init__(self):
                self.calls = []

            def update_settings(self, updates):
                self.calls.append(updates)
                return {"shortcut_selection_rewrite": "Alt+Shift+R", **updates}

        db = FakeDb()
        out = align_rewrite_shortcuts(
            db, {"shortcut_selection_rewrite": "Alt+Shift+R", "shortcut_command": "Ctrl+Shift+C"}
        )
        self.assertEqual(db.calls, [{"shortcut_command": "Alt+Shift+R"}])
        self.assertEqual(out["shortcut_command"], "Alt+Shift+R")
        db2 = FakeDb()
        same = {"shortcut_selection_rewrite": "Alt+:", "shortcut_command": "Alt+:"}
        self.assertIs(align_rewrite_shortcuts(db2, same), same)
        self.assertEqual(db2.calls, [])


if __name__ == "__main__":
    unittest.main()
