"""Kaona ID : connexion par le navigateur et jeton de session à part
dans le trousseau (macOS, Linux).

Sans réseau : kaona_id._send est remplacé par un faux kaona-api, et le sondage est appelé à la main
(_browser_poll_once) au lieu du fil d'arrière-plan."""

import json
import tempfile
import time
import unittest

from engine.tests import _services
from pathlib import Path
from unittest import mock

from engine.storage import db as storage_db
from engine.sync import kaona_id
from engine.tests.test_storage_security import MockDB

POLL_TOKEN = "pt_" + "A" * 40
SESSION = "sess_" + "B" * 40
USER = {"id": 7, "email": "camille@example.org", "handle": "camille"}


class FakeApi:
    """kaona-api's device-code routes (src/pairing.js on main), in memory."""

    def __init__(self):
        self.calls = []
        self.poll_answers = []  # (status, body) handed out in order, then {"pending": True}
        self.start_answer = (200, {"code": "ABCD-EFGH", "pollToken": POLL_TOKEN, "expiresAt": 0, "interval": 2, "app": "kaona-flow"})
        self.me = {"user": USER, "session": {"app": "kaona-flow"}}

    def __call__(self, method, path, body=None, token=None):
        self.calls.append((method, path, body, token))
        if path == "/v1/auth/device-code":
            return self.start_answer
        if path == "/v1/auth/device-code/poll":
            return self.poll_answers.pop(0) if self.poll_answers else (200, {"pending": True, "expiresAt": 0})
        if path == "/v1/auth/logout":
            return 200, {"ok": True}
        if path == "/v1/auth/me":
            return 200, self.me
        if path == "/v1/me/speech":
            return 200, {"items": [], "now": 1, "more": False}
        return 200, {}

    def paths(self):
        return [c[1] for c in self.calls]


class BrowserSignInTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.token_path = Path(self.tmp.name) / "session.dpapi"
        # Never this computer's keyring nor its vault key (macOS, Linux, the CI): a keyring in memory.
        self.keyring_store = {}
        fake_keyring = mock.MagicMock()
        fake_keyring.set_password.side_effect = lambda svc, name, pw: self.keyring_store.__setitem__((svc, name), pw)
        fake_keyring.get_password.side_effect = lambda svc, name: self.keyring_store.get((svc, name))
        for p in (
            mock.patch.object(kaona_id, "SESSION_TOKEN_PATH", self.token_path),
            mock.patch.dict("sys.modules", {"keyring": fake_keyring}),
        ):
            p.start()
            self.addCleanup(p.stop)
        self.api = FakeApi()
        p = mock.patch.object(kaona_id, "_send", self.api)
        p.start()
        self.addCleanup(p.stop)
        self.db = MockDB(Path(self.tmp.name) / "t.sqlite")
        self.sync = kaona_id.KaonaIdSync(self.db)
        self.spawned = []
        self.sync._spawn_poller = self.spawned.append
        self.sync._sync_keys = lambda token: 0

    def _start(self, locale="fr"):
        st = self.sync.browser_start(locale)
        self.assertEqual(len(self.spawned), 1)
        return st, self.spawned[0]

    def test_start_sends_kaona_flow_and_shows_the_code(self):
        st, _ = self._start("fr")
        method, path, body, token = self.api.calls[0]
        self.assertEqual((method, path, token), ("POST", "/v1/auth/device-code", None))
        self.assertEqual(body["app"], "kaona-flow")
        self.assertTrue(body["device"].startswith("Kaona Speech"))
        self.assertEqual(st["browser_sign_in"]["code"], "ABCD-EFGH")
        self.assertEqual(st["browser_sign_in"]["url"], "https://site.example.com/id/approve?lang=fr#code=ABCD-EFGH")
        self.assertEqual(st["browser_sign_in"]["page"], "site.example.com/id/approve")
        self.assertGreater(st["browser_sign_in"]["expires_in"], 290)

    def test_code_without_dash_is_shown_as_abcd_efgh_and_english_page_by_default(self):
        self.api.start_answer = (200, {"code": "abcdefgh", "pollToken": POLL_TOKEN, "interval": 2})
        st, _ = self._start("de")
        self.assertEqual(st["browser_sign_in"]["code"], "ABCD-EFGH")
        self.assertEqual(st["browser_sign_in"]["url"], "https://site.example.com/id/approve#code=ABCD-EFGH")

    def test_poll_token_never_leaves_the_engine(self):
        st, attempt = self._start()
        self.assertNotIn(POLL_TOKEN, json.dumps(st))
        self.assertNotIn(POLL_TOKEN, repr(attempt))
        self.assertNotIn(POLL_TOKEN, st["browser_sign_in"]["url"])
        self.assertFalse(self.token_path.exists())
        conn = self.db._connect()
        try:
            rows = conn.execute("SELECT key, value FROM kaona_id").fetchall()
        finally:
            conn.close()
        self.assertNotIn(POLL_TOKEN, json.dumps([tuple(r) for r in rows]))
        # Sent only to the poll route, in the body.
        self.sync._browser_poll_once(attempt)
        sent = [c for c in self.api.calls if c[2] and POLL_TOKEN in json.dumps(c[2])]
        self.assertEqual([c[1] for c in sent], ["/v1/auth/device-code/poll"])

    def test_bad_code_or_poll_token_from_the_server_is_refused(self):
        for answer in (
            {"code": "ABCD-EFG1", "pollToken": POLL_TOKEN},  # 1 is not in the alphabet
            {"code": "ABCD-EFGH", "pollToken": "short"},
            {"code": "ABCD-EFGH#x", "pollToken": POLL_TOKEN},
            {"code": "ABCD-EFGH"},
        ):
            self.api.start_answer = (200, answer)
            st = self.sync.browser_start("en")
            self.assertIsNone(st["browser_sign_in"], answer)
            self.assertEqual(st["browser_sign_in_error"], "unavailable", answer)
        self.assertEqual(self.spawned, [])

    def test_start_errors_are_named(self):
        self.api.start_answer = (429, {"error": "trop"})
        self.assertEqual(self.sync.browser_start("en")["browser_sign_in_error"], "rate_limited")
        self.api.start_answer = (503, {"error": "plein"})
        self.assertEqual(self.sync.browser_start("en")["browser_sign_in_error"], "unavailable")

    def test_strict_local_asks_nothing(self):
        self.sync._is_strict_local_only = lambda: True
        st = self.sync.browser_start("en")
        self.assertEqual(st["browser_sign_in_error"], "strict_local")
        self.assertEqual(self.api.calls, [])

    def test_pending_then_approved_signs_in(self):
        _, attempt = self._start()
        self.assertEqual(self.sync._browser_poll_once(attempt), 2.0)
        self.api.poll_answers.append((200, {"token": SESSION, "user": USER, "expiresAt": 0}))
        self.assertIsNone(self.sync._browser_poll_once(attempt))
        st = self.sync.status()
        self.assertTrue(st["connected"])
        self.assertEqual(st["email"], "camille@example.org")
        self.assertIsNone(st["browser_sign_in"])
        self.assertFalse(st["browser_sign_in_pending"])
        self.assertEqual(st["session_app"], "kaona-flow")
        self.assertEqual(self.sync._get("token"), SESSION)
        # Encrypted on disk, never in clear.
        self.assertNotIn(SESSION.encode(), self.token_path.read_bytes())
        self.assertIn("/v1/auth/me", self.api.paths())

    def test_cancel_then_late_session_is_revoked_and_not_kept(self):
        _, attempt = self._start()
        real = self.api.__call__

        def cancel_during_poll(method, path, body=None, token=None):
            if path == "/v1/auth/device-code/poll":
                self.sync.browser_cancel()
                self.api.calls.append((method, path, body, token))
                return 200, {"token": SESSION, "user": USER}
            return real(method, path, body, token)

        with mock.patch.object(kaona_id, "_send", cancel_during_poll):
            self.assertIsNone(self.sync._browser_poll_once(attempt))
        self.assertFalse(self.sync.status()["connected"])
        self.assertIn(("POST", "/v1/auth/logout", {}, SESSION), self.api.calls)

    def test_late_session_revoke_401_never_signs_out_the_stored_one(self):
        stored = "stored_" + "C" * 30
        _, attempt = self._start()
        self.sync._set(token=stored)
        revoked = []

        def late(method, path, body=None, token=None):
            if path == "/v1/auth/device-code/poll":
                self.sync.browser_cancel()
                return 200, {"token": SESSION, "user": USER}
            if path == "/v1/auth/logout":
                revoked.append(token)
                return 401, {"error": "session"}
            return 200, {}

        with mock.patch.object(kaona_id, "_send", late):
            self.assertIsNone(self.sync._browser_poll_once(attempt))
        self.assertEqual(revoked, [SESSION])
        self.assertEqual(self.sync._get("token"), stored)

    def test_expired_and_used_codes_end_the_wait(self):
        for status in (404, 410):
            self.spawned.clear()
            _, attempt = self._start()
            self.api.poll_answers.append((status, {"error": "code expiré"}))
            self.assertIsNone(self.sync._browser_poll_once(attempt))
            st = self.sync.status()
            self.assertEqual(st["browser_sign_in_error"], "expired")
            self.assertIsNone(st["browser_sign_in"])

    def test_rate_limit_and_server_errors_keep_waiting(self):
        _, attempt = self._start()
        self.api.poll_answers.append((429, {}))
        self.assertEqual(self.sync._browser_poll_once(attempt), 10.0)
        self.api.poll_answers.append((502, {}))
        self.assertEqual(self.sync._browser_poll_once(attempt), 2.0)
        self.assertIsNotNone(self.sync.status()["browser_sign_in"])

    def test_local_deadline_expires_the_code(self):
        _, attempt = self._start()
        attempt.deadline = time.monotonic() - 1
        self.assertIsNone(self.sync._browser_poll_once(attempt))
        self.assertEqual(self.sync.status()["browser_sign_in_error"], "expired")
        self.assertNotIn("/v1/auth/device-code/poll", self.api.paths())

    def test_token_without_user_is_revoked(self):
        _, attempt = self._start()
        self.api.poll_answers.append((200, {"token": SESSION}))
        self.assertIsNone(self.sync._browser_poll_once(attempt))
        self.assertEqual(self.sync.status()["browser_sign_in_error"], "failed")
        self.assertIn(("POST", "/v1/auth/logout", {}, SESSION), self.api.calls)
        self.assertFalse(self.sync.status()["connected"])

    def test_restart_replaces_the_attempt(self):
        _, first = self._start()
        self.spawned.clear()
        self._start()
        self.assertTrue(first.stop.is_set())
        self.assertIsNone(first.poll_token)
        self.assertIsNone(self.sync._browser_poll_once(first))

    def test_logout_revokes_on_the_server_and_says_so(self):
        self.sync._adopt_session({"token": SESSION, "user": USER})
        out = self.sync.logout()
        self.assertTrue(out["server_signed_out"])
        self.assertFalse(out["connected"])
        self.assertIn(("POST", "/v1/auth/logout", {}, SESSION), self.api.calls)
        self.assertFalse(self.token_path.exists())

    def test_logout_unreachable_server_is_reported(self):
        self.sync._adopt_session({"token": SESSION, "user": USER})

        def down(method, path, body=None, token=None):
            raise kaona_id.httpx.ConnectError("down")

        with mock.patch.object(kaona_id, "_send", down):
            out = self.sync.logout()
        self.assertFalse(out["server_signed_out"])
        self.assertFalse(out["connected"])

    def test_is_admin_only_from_a_literal_true(self):
        for me, want in (
            ({"user": USER}, False),
            ({"user": {**USER, "isAdmin": "true"}}, False),
            ({"user": USER, "isAdmin": 1}, False),
            ({"user": USER, "isAdmin": True}, True),
            ({"user": {**USER, "isAdmin": True}}, True),
        ):
            self.api.me = me
            self.sync._adopt_session({"token": SESSION, "user": USER})
            self.assertIs(self.sync.status()["is_admin"], want, me)
        self.sync.logout()
        self.assertFalse(self.sync.status()["is_admin"])


class SessionKeyringEntryTests(unittest.TestCase):
    """Off Windows, the session token and the BYOK keys each have their own keyring entry."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.store = {}
        fake = mock.MagicMock()
        fake.set_password.side_effect = lambda svc, name, pw: self.store.__setitem__((svc, name), pw)
        fake.get_password.side_effect = lambda svc, name: self.store.get((svc, name))
        for p in (
            mock.patch.dict("sys.modules", {"keyring": fake}),
            mock.patch.object(storage_db.sys, "platform", "darwin"),
            mock.patch.object(kaona_id, "SESSION_TOKEN_PATH", Path(self.tmp.name) / "session.dpapi"),
        ):
            p.start()
            self.addCleanup(p.stop)
        self.db = MockDB(Path(self.tmp.name) / "t.sqlite")
        self.sync = kaona_id.KaonaIdSync(self.db)

    def test_token_and_keys_do_not_overwrite_each_other(self):
        keys = storage_db._encrypt_bytes(b'{"GEMINI_API_KEY": "AIza-x"}')
        self.assertEqual(keys, b"keyring:v1")
        self.sync._set(token=SESSION)
        self.assertEqual(kaona_id.SESSION_TOKEN_PATH.read_bytes(), b"keyring:v1:kaona-id-session")
        self.assertEqual(storage_db._decrypt_bytes(keys), b'{"GEMINI_API_KEY": "AIza-x"}')
        self.assertEqual(self.sync._get("token"), SESSION)

    def test_old_token_file_moves_to_its_own_entry(self):
        self.store[("Kaona Speech", "api-keys")] = SESSION
        kaona_id.SESSION_TOKEN_PATH.write_bytes(b"keyring:v1")
        self.assertEqual(self.sync._get("token"), SESSION)
        self.assertEqual(kaona_id.SESSION_TOKEN_PATH.read_bytes(), b"keyring:v1:kaona-id-session")
        self.assertEqual(self.store[("Kaona Speech", "kaona-id-session")], SESSION)

    def test_old_token_file_pointing_at_the_keys_is_no_session(self):
        self.store[("Kaona Speech", "api-keys")] = '{"GEMINI_API_KEY": "AIza-x"}'
        kaona_id.SESSION_TOKEN_PATH.write_bytes(b"keyring:v1")
        self.assertIsNone(self.sync._get("token"))
        self.assertEqual(self.store[("Kaona Speech", "api-keys")], '{"GEMINI_API_KEY": "AIza-x"}')



def setUpModule():
    _services.start()


def tearDownModule():
    _services.stop()


if __name__ == "__main__":
    unittest.main()
