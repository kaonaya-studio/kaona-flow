"""Raccourcis Wayland par le portail GlobalShortcuts.

Faux transport D-Bus : vérifie l'ordre des appels, la prédiction du chemin de Request, les
signatures et le traitement des signaux. Ne prouve pas le comportement d'un vrai bureau GNOME/KDE.
"""

import threading
import unittest

from engine.linux import portal_shortcuts as ps


class FakeTransport:
    unique_name = ":1.42"

    def __init__(self, bind_code=0, registry_ok=True, has_portal=True, events=()):
        self.calls = []
        self.subscriptions = []
        self.bind_code = bind_code
        self.registry_ok = registry_ok
        self.has_portal = has_portal
        self.events = list(events)
        self._pending = {}

    def subscribe(self, path, iface, member=None):
        self.subscriptions.append((path, iface, member, len(self.calls)))
        return (path, iface, member)

    def unsubscribe(self, handle):
        pass

    def call(self, path, bus, iface, member, signature, body):
        self.calls.append((iface, member, signature, body))
        if iface == ps.IFACE_REGISTRY:
            if not self.registry_ok:
                raise ps.PortalError("dbus_error", "UnknownMethod")
            return ()
        if iface == ps.IFACE_PROPERTIES:
            if not self.has_portal:
                raise ps.PortalError("dbus_error", "UnknownInterface")
            return (("u", 1),)
        token = body[-1]["handle_token"][1]
        req = ps.request_path(self.unique_name, token)
        if member == "CreateSession":
            self._pending[req] = (0, {"session_handle": ("s", "/org/freedesktop/portal/desktop/session/1_42/s")})
        elif member == "BindShortcuts":
            ids = [s[0] for s in body[1]]
            self._pending[req] = (self.bind_code, {"shortcuts": ("a(sa{sv})", [(i, {}) for i in ids])})
        return (req,)

    def receive(self, handle, timeout):
        path, iface, member = handle
        if iface == ps.IFACE_REQUEST:
            code, res = self._pending.pop(path)
            return ps.Signal("Response", path, (code, res))
        if self.events:
            return self.events.pop(0)
        return None


class TestPreferredTrigger(unittest.TestCase):
    def test_conversions(self):
        self.assertEqual(ps.preferred_trigger("Alt+Shift+A"), "ALT+SHIFT+a")
        self.assertEqual(ps.preferred_trigger("Shift+Alt+Z"), "ALT+SHIFT+z")
        self.assertEqual(ps.preferred_trigger("Alt+:"), "ALT+colon")
        self.assertEqual(ps.preferred_trigger("Alt+;"), "ALT+semicolon")
        self.assertEqual(ps.preferred_trigger("Shift+Escape"), "SHIFT+Escape")
        self.assertEqual(ps.preferred_trigger("Ctrl+F9"), "CTRL+F9")

    def test_no_suggestion_for_modifier_only_super_or_mouse(self):
        for spec in ("RightCtrl", "Ctrl+Shift+Alt", "Ctrl+Win", "Mouse4", "", "Alt+A+B"):
            self.assertIsNone(ps.preferred_trigger(spec), spec)

    def test_shortcut_list_is_fixed_and_typed(self):
        lst = ps.build_shortcut_list({"shortcut_prompt_architect": "Alt+Shift+A"}, french=True)
        self.assertEqual([s[0] for s in lst], ps.ACTION_IDS)
        arch = dict(lst)["prompt_architect"]
        self.assertEqual(arch["preferred_trigger"], ("s", "ALT+SHIFT+a"))
        self.assertEqual(dict(lst)["ptt"]["description"][0], "s")
        self.assertNotIn("preferred_trigger", dict(lst)["ptt"])


class TestSessionProtocol(unittest.TestCase):
    def test_request_path_prediction(self):
        self.assertEqual(
            ps.request_path(":1.42", "tok"), "/org/freedesktop/portal/desktop/request/1_42/tok"
        )

    def test_open_registers_first_and_subscribes_before_each_request(self):
        t = FakeTransport()
        s = ps.GlobalShortcutsSession(t)
        ids = s.open(ps.build_shortcut_list({}, french=False))
        self.assertEqual(ids, ps.ACTION_IDS)
        self.assertEqual([c[1] for c in t.calls], ["Register", "Get", "CreateSession", "BindShortcuts"])
        self.assertEqual(t.calls[0][3][0], ps.APP_ID)
        self.assertEqual(t.calls[3][2], "oa(sa{sv})sa{sv}")
        # Chaque Response est écoutée avant l'appel correspondant.
        req_subs = [sub for sub in t.subscriptions if sub[1] == ps.IFACE_REQUEST]
        self.assertEqual([sub[3] for sub in req_subs], [2, 3])

    def test_registry_missing_is_tolerated(self):
        s = ps.GlobalShortcutsSession(FakeTransport(registry_ok=False))
        self.assertEqual(s.open(ps.build_shortcut_list({}, False)), ps.ACTION_IDS)

    def test_no_portal_reports_unavailable(self):
        s = ps.GlobalShortcutsSession(FakeTransport(has_portal=False))
        with self.assertRaises(ps.PortalError) as cm:
            s.open(ps.build_shortcut_list({}, False))
        self.assertEqual(cm.exception.state, "unavailable")

    def test_user_refusal_reported(self):
        s = ps.GlobalShortcutsSession(FakeTransport(bind_code=1))
        with self.assertRaises(ps.PortalError) as cm:
            s.open(ps.build_shortcut_list({}, False))
        self.assertEqual(cm.exception.state, "refused")

    def test_listen_forwards_only_own_session(self):
        sess = "/org/freedesktop/portal/desktop/session/1_42/s"
        events = [
            ps.Signal("Activated", ps.PORTAL_PATH, (sess, "ptt", 1, {})),
            ps.Signal("Activated", ps.PORTAL_PATH, ("/other/session", "ptt", 1, {})),
            ps.Signal("Deactivated", ps.PORTAL_PATH, (sess, "ptt", 2, {})),
        ]
        t = FakeTransport(events=events)
        s = ps.GlobalShortcutsSession(t)
        s.open(ps.build_shortcut_list({}, False))
        got = []
        stop = threading.Event()

        def on_event(i, pressed):
            got.append((i, pressed))
            if len(got) == 2:
                stop.set()

        s.listen(on_event, stop, poll_s=0.01)
        self.assertEqual(got, [("ptt", True), ("ptt", False)])


class _SyncThread:
    """Remplace threading.Thread dans le gestionnaire : exécute la cible tout de suite."""

    def __init__(self, target=None, daemon=None, **_):
        self._t = target

    def start(self):
        if self._t:
            self._t()


class TestManagerDispatch(unittest.TestCase):
    def make(self):
        from unittest import mock

        from engine.linux import hotkeys as lh

        self.events = []
        names = ["ptt_start", "ptt_stop", "handsfree_toggle", "command", "dismiss", "paste_last", "promote"]
        cbs = {n: (lambda n=n: self.events.append(n)) for n in names}
        p = mock.patch.object(lh.threading, "Thread", _SyncThread)
        p.start()
        self.addCleanup(p.stop)
        m = lh.LinuxHotkeyManager(
            cbs["ptt_start"], cbs["ptt_stop"], cbs["handsfree_toggle"], cbs["command"],
            cbs["dismiss"], cbs["paste_last"], on_promote_to_handsfree=cbs["promote"],
        )
        return m, lh

    def test_hold_ptt_starts_and_stops(self):
        from unittest import mock

        m, lh = self.make()
        with mock.patch.object(lh.time, "perf_counter", side_effect=[10.0, 11.0]):
            m._on_portal_shortcut("ptt", True)
            m._on_portal_shortcut("ptt", False)
        self.assertEqual(self.events, ["ptt_start", "ptt_stop"])

    def test_duplicate_signals_are_ignored(self):
        from unittest import mock

        m, lh = self.make()
        with mock.patch.object(lh.time, "perf_counter", side_effect=[10.0, 11.0]):
            m._on_portal_shortcut("ptt", True)
            m._on_portal_shortcut("ptt", True)
            m._on_portal_shortcut("ptt", False)
            m._on_portal_shortcut("ptt", False)
        self.assertEqual(self.events, ["ptt_start", "ptt_stop"])

    def test_short_tap_promotes_to_handsfree(self):
        from unittest import mock

        m, lh = self.make()
        with mock.patch.object(lh.time, "perf_counter", side_effect=[10.0, 10.1]):
            m._on_portal_shortcut("ptt", True)
            m._on_portal_shortcut("ptt", False)
        self.assertEqual(self.events, ["ptt_start", "promote"])

    def test_lost_release_stops_dictation(self):
        m, _ = self.make()
        m._on_portal_shortcut("ptt", True)
        m._release_portal_actions()
        self.assertEqual(self.events, ["ptt_start", "ptt_stop"])
        self.assertFalse(m._ptt_active)

    def test_dismiss_only_when_active_and_handsfree_toggle(self):
        m, _ = self.make()
        m._on_portal_shortcut("dismiss", True)
        m._on_portal_shortcut("dismiss", False)
        self.assertEqual(self.events, [])
        m._on_portal_shortcut("handsfree", True)
        m._on_portal_shortcut("dismiss", True)
        self.assertEqual(self.events, ["handsfree_toggle", "dismiss"])

    def test_command_uses_command_callback(self):
        m, _ = self.make()
        m._on_portal_shortcut("command", True)
        self.assertEqual(self.events, ["command"])


if __name__ == "__main__":
    unittest.main()
