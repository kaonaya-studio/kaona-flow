"""Kaona ID : aucune session laissée ouverte et, sans DPAPI ni
trousseau, le jeton reste en mémoire. Sans réseau, sans le trousseau de cet ordinateur."""

import tempfile
import unittest
from pathlib import Path
from unittest import mock

from engine.storage import db as storage_db
from engine.sync import kaona_id
from engine.tests.test_kaona_id_browser_signin import SESSION, USER, FakeApi
from engine.tests.test_storage_security import MockDB

OLD = "old_" + "D" * 40


class _Base(unittest.TestCase):
    keyring_works = True

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.token_path = Path(self.tmp.name) / "session.dpapi"
        self.store = {}
        keyring = mock.MagicMock()
        if self.keyring_works:
            keyring.set_password.side_effect = lambda svc, name, pw: self.store.__setitem__((svc, name), pw)
            keyring.get_password.side_effect = lambda svc, name: self.store.get((svc, name))
        else:
            keyring.set_password.side_effect = RuntimeError("no Secret Service")
            keyring.get_password.side_effect = RuntimeError("no Secret Service")
        self.api = FakeApi()
        # "linux" on every runner: no DPAPI, the keyring above or nothing.
        for p in (
            mock.patch.dict("sys.modules", {"keyring": keyring}),
            mock.patch.object(storage_db.sys, "platform", "linux"),
            mock.patch.object(storage_db, "USER_VAULT_DIR", Path(self.tmp.name)),
            mock.patch.object(storage_db, "_VAULT_KEY_SOURCE", None),
            mock.patch.object(kaona_id, "SESSION_TOKEN_PATH", self.token_path),
            mock.patch.object(kaona_id, "_send", self.api),
        ):
            p.start()
            self.addCleanup(p.stop)
        self.db = MockDB(Path(self.tmp.name) / "t.sqlite")
        self.sync = self._new_sync()

    def _new_sync(self):
        sync = kaona_id.KaonaIdSync(self.db)
        self.spawned = []
        sync._spawn_poller = self.spawned.append
        return sync

    def _revoked(self):
        return [c[3] for c in self.api.calls if c[1] == "/v1/auth/logout"]

    def _sqlite_token(self):
        conn = self.db._connect()
        try:
            row = conn.execute("SELECT value FROM kaona_id WHERE key='token'").fetchone()
        finally:
            conn.close()
        return row["value"] if row else None

    def _legacy_sqlite_token(self, token):
        conn = self.db._connect()
        try:
            conn.execute("INSERT OR REPLACE INTO kaona_id (key, value) VALUES ('token', ?)", (token,))
            conn.commit()
        finally:
            conn.close()


class OpenSessionTests(_Base):
    def test_browser_start_when_signed_in_asks_nothing(self):
        self.sync._set(token=OLD)
        st = self.sync.browser_start("fr")
        self.assertTrue(st["connected"])
        self.assertFalse(st["browser_sign_in_pending"])
        self.assertEqual(self.api.calls, [])
        self.assertEqual(self.spawned, [])

    def test_a_new_session_closes_the_one_it_replaces(self):
        self.sync._set(token=OLD)
        self.sync._adopt_session({"token": SESSION, "user": USER})
        self.assertEqual(self._revoked(), [OLD])
        self.assertEqual(self.sync._get("token"), SESSION)

    def test_same_token_again_is_not_closed(self):
        self.sync._set(token=SESSION)
        self.sync._adopt_session({"token": SESSION, "user": USER})
        self.assertEqual(self._revoked(), [])

    def test_late_401_of_the_replaced_session_keeps_the_new_one(self):
        self.sync._set(token=SESSION)
        with mock.patch.object(kaona_id, "_send", lambda *a, **k: (401, {})):
            with self.assertRaises(RuntimeError):
                self.sync._http("GET", "/v1/me/speech", token=OLD)
        self.assertEqual(self.sync._get("token"), SESSION)

    def _approve_with_failing_disk(self):
        self.sync.browser_start("en")
        attempt = self.spawned[0]
        self.api.poll_answers.append((200, {"token": SESSION, "user": USER}))
        with mock.patch.object(kaona_id, "write_secure_file", side_effect=OSError("disk full")):
            self.assertIsNone(self.sync._browser_poll_once(attempt))

    def test_browser_session_that_cannot_be_saved_is_closed_and_said(self):
        self._approve_with_failing_disk()
        st = self.sync.status()
        self.assertEqual(self._revoked(), [SESSION])
        self.assertFalse(st["connected"])
        self.assertEqual(st["browser_sign_in_error"], "failed")
        self.assertEqual(st["last_error"], kaona_id.SESSION_NOT_SAVED_CLOSED)

    def test_unsaved_and_unclosable_session_says_to_remove_it(self):
        self.sync._revoke = lambda token: False
        self._approve_with_failing_disk()
        self.assertEqual(self.sync.status()["last_error"], kaona_id.SESSION_NOT_SAVED_OPEN)

    def test_email_code_whose_session_cannot_be_saved_keeps_the_previous_one(self):
        self.sync._set(token=OLD)
        real = self.api

        def send(method, path, body=None, token=None):
            if path == "/v1/auth/magic-link/verify":
                return 200, {"token": SESSION, "user": USER}
            return real(method, path, body, token)

        with mock.patch.object(kaona_id, "_send", send), \
                mock.patch.object(kaona_id, "write_secure_file", side_effect=OSError("disk full")):
            with self.assertRaises(kaona_id.SessionNotSaved):
                self.sync.verify("camille@example.org", "123456")
        self.assertEqual(self._revoked(), [SESSION])
        self.assertEqual(self.sync._get("token"), OLD)


class NoSecureStoreTests(_Base):
    keyring_works = False

    def _files_holding(self, token):
        return [p.name for p in Path(self.tmp.name).iterdir() if token.encode() in p.read_bytes()]

    def test_session_stays_in_memory_and_status_says_so(self):
        self.sync._adopt_session({"token": SESSION, "user": USER})
        st = self.sync.status()
        self.assertTrue(st["connected"])
        self.assertFalse(st["session_persisted"])
        self.assertEqual(self.sync._get("token"), SESSION)
        self.assertFalse(self.token_path.exists())
        self.assertFalse((Path(self.tmp.name) / ".vault_key").exists())
        self.assertEqual(self._files_holding(SESSION), [])
        # A restart forgets it.
        self.assertIsNone(self._new_sync()._get("token"))

    def test_logout_forgets_the_memory_session(self):
        self.sync._adopt_session({"token": SESSION, "user": USER})
        self.sync.logout()
        self.assertEqual(self._revoked(), [SESSION])
        self.assertIsNone(self.sync._get("token"))

    def test_legacy_plaintext_in_sqlite_is_removed(self):
        self._legacy_sqlite_token(OLD)
        self.assertEqual(self.sync._get("token"), OLD)
        self.assertIsNone(self._sqlite_token())
        self.assertFalse(self.token_path.exists())

    def test_old_key_file_session_is_read_once_then_removed(self):
        self.token_path.write_bytes(storage_db._encrypt_bytes(OLD.encode()))
        self.assertTrue(storage_db.is_file_key_blob(self.token_path.read_bytes()))
        self.assertEqual(self.sync._get("token"), OLD)
        self.assertFalse(self.token_path.exists())
        self.assertEqual(self.sync._get("token"), OLD)

    def test_api_keys_keep_their_fallback(self):
        enc = storage_db._encrypt_bytes(b'{"K": "v"}')
        self.assertEqual(storage_db._decrypt_bytes(enc), b'{"K": "v"}')


class MigrationWriteFailureTests(_Base):
    def test_plaintext_leaves_sqlite_even_when_the_file_cannot_be_written(self):
        self._legacy_sqlite_token(OLD)
        with mock.patch.object(kaona_id, "write_secure_file", side_effect=OSError("disk full")):
            self.assertEqual(self.sync._get("token"), OLD)
        self.assertIsNone(self._sqlite_token())
        self.assertEqual(self.sync._get("token"), OLD)
        self.assertFalse(self.sync.status()["session_persisted"])


if __name__ == "__main__":
    unittest.main()
