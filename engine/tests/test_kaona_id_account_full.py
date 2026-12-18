"""Un compte Kaona Speech plein (413) ne doit ni perdre les
suppressions ni faire échouer la synchro toutes les minutes."""

import tempfile
import unittest

from engine.tests import _services
from pathlib import Path
from unittest import mock

from engine.sync import kaona_id
from engine.tests.test_storage_security import MockDB

API_MSG = "Kaona Speech garde déjà 200 Mo sur ce compte (200 Mo au plus) : supprime des conférences…"


class AccountFullTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        # Never touch the real session file of this computer (logout deletes it).
        patcher = mock.patch.object(kaona_id, "SESSION_TOKEN_PATH", Path(self.tmp.name) / "session.dpapi")
        patcher.start()
        self.addCleanup(patcher.stop)
        self.db = MockDB(Path(self.tmp.name) / "t.sqlite")
        self.sync = kaona_id.KaonaIdSync(self.db)
        self.puts = []  # one list of items per PUT, in order
        self.full = False

        def fake_http(method, path, body=None, token=None):
            if path != "/v1/me/speech":
                return {}
            if method == "GET":
                return {"items": [], "now": 1, "more": False}
            self.puts.append(list(body["items"]))
            # Like kaona-api: a PUT that makes the account grow is refused whole.
            if self.full and any(not it.get("deleted") for it in body["items"]):
                raise kaona_id.SpeechAccountFull(API_MSG)
            return {}

        self.sync._http = fake_http
        self.sync._sync_keys = lambda token: 0

    def tearDown(self):
        self.tmp.cleanup()

    def _sql(self, sql):
        conn = self.db._connect()
        try:
            conn.execute(sql)
            conn.commit()
        finally:
            conn.close()

    def _synced_then_full(self):
        """Everything synced once, then a word deleted and another added while the account is full."""
        self._sql("INSERT INTO notes (id, title) VALUES ('n1', 'gardée')")
        self.sync._sync_items("tok")
        self.puts.clear()
        self._sql("DELETE FROM dictionary WHERE word='Kaona'")
        self._sql("INSERT INTO dictionary (word) VALUES ('Nouveau')")
        self.full = True

    def _sync_now(self, manual=False):
        real_get = kaona_id.KaonaIdSync._get
        with mock.patch.object(self.sync, "_get", side_effect=lambda k: "tok" if k == "token" else real_get(self.sync, k)):
            return self.sync.sync_now(manual=manual)

    def test_deletions_travel_alone_and_first(self):
        self._synced_then_full()
        self.sync._sync_items("tok")
        self.assertGreaterEqual(len(self.puts), 2, self.puts)
        self.assertTrue(all(it.get("deleted") for it in self.puts[0]), self.puts[0])
        for put in self.puts[1:]:
            self.assertFalse(any(it.get("deleted") for it in put), put)

    def test_deletion_recorded_even_when_additions_get_413(self):
        self._synced_then_full()
        self.sync._sync_items("tok")
        state = self.sync._state()
        deleted = [k for k, s in state.items() if s["deleted"]]
        self.assertEqual([k[0] for k in deleted], ["dictionary"])
        # The refused addition stays pending: not recorded as sent.
        self.assertNotIn(("dictionary", kaona_id._key_id("Nouveau")), state)

    def test_full_account_is_a_clear_message_not_an_error(self):
        self._synced_then_full()
        status = self._sync_now()
        self.assertEqual(status["account_full"], API_MSG)
        self.assertIsNone(status["last_error"])
        self.assertIsNotNone(status["last_sync_at"])

    def test_no_retry_every_minute_while_nothing_changed(self):
        self._synced_then_full()
        self._sync_now()
        self.puts.clear()
        self._sync_now()
        self._sync_now()
        self.assertEqual(self.puts, [])
        self.assertEqual(self.sync.status()["account_full"], API_MSG)

    def test_retry_after_a_local_change(self):
        self._synced_then_full()
        self._sync_now()
        self.puts.clear()
        self._sql("INSERT INTO dictionary (word) VALUES ('Autre')")
        self._sync_now()
        self.assertTrue(self.puts)

    def test_retry_after_a_local_deletion_frees_space(self):
        self._synced_then_full()
        self._sync_now()
        self.puts.clear()
        self.full = False  # the deletion below makes room; nothing else changed
        self._sql("DELETE FROM notes WHERE id='n1'")
        self._sync_now()
        self.assertTrue(any(not it.get("deleted") for put in self.puts for it in put), self.puts)
        self.assertIsNone(self.sync.status()["account_full"])

    def test_manual_sync_always_retries(self):
        self._synced_then_full()
        self._sync_now()
        self.puts.clear()
        self.full = False  # space freed on another computer
        status = self._sync_now(manual=True)
        self.assertTrue(self.puts)
        self.assertIsNone(status["account_full"])

    def test_413_on_deletions_does_not_loop_either(self):
        # kaona-api counts a tombstone for an item it never had as growth: it can get 413 too.
        self._synced_then_full()
        self._sql("DELETE FROM dictionary WHERE word='Nouveau'")  # only the deletion is pending

        def refuse_all(method, path, body=None, token=None):
            if path != "/v1/me/speech":
                return {}
            if method == "GET":
                return {"items": [], "now": 1, "more": False}
            self.puts.append(list(body["items"]))
            raise kaona_id.SpeechAccountFull(API_MSG)

        self.sync._http = refuse_all
        status = self._sync_now()
        self.assertEqual(status["account_full"], API_MSG)
        self.assertIsNone(status["last_error"])
        self.puts.clear()
        self._sync_now()
        self.assertEqual(self.puts, [])

    def test_no_extra_put_after_deletions_went_through(self):
        # Deletions accepted, additions refused: the next automatic pass sends nothing.
        self._synced_then_full()
        self._sync_now()
        self.puts.clear()
        self._sync_now()
        self.assertEqual(self.puts, [])

    def test_logout_forgets_the_full_account(self):
        self._synced_then_full()
        self._sync_now()
        self.sync.logout()
        self.assertIsNone(self.sync.status()["account_full"])


class HttpMappingTests(unittest.TestCase):
    """The real _http turns a 413 into SpeechAccountFull, with the API's message or a French fallback."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        patcher = mock.patch.object(kaona_id, "SESSION_TOKEN_PATH", Path(self.tmp.name) / "session.dpapi")
        patcher.start()
        self.addCleanup(patcher.stop)
        self.sync = kaona_id.KaonaIdSync(MockDB(Path(self.tmp.name) / "t.sqlite"))

    def tearDown(self):
        self.tmp.cleanup()

    def _call(self, status, payload=None):
        resp = mock.Mock(status_code=status)
        if payload is None:
            resp.json.side_effect = ValueError("not json")
        else:
            resp.json.return_value = payload
        client = mock.MagicMock()
        client.__enter__.return_value.request.return_value = resp
        with mock.patch.object(kaona_id.httpx, "Client", return_value=client):
            return self.sync._http("PUT", "/v1/me/speech", {"items": []}, "tok")

    def test_413_with_api_message(self):
        with self.assertRaises(kaona_id.SpeechAccountFull) as cm:
            self._call(413, {"error": API_MSG})
        self.assertEqual(str(cm.exception), API_MSG)
        self.assertIsInstance(cm.exception, RuntimeError)  # _guard still maps it to a 400

    def test_413_without_body(self):
        with self.assertRaises(kaona_id.SpeechAccountFull) as cm:
            self._call(413)
        self.assertIn("plein", str(cm.exception))

    def test_other_errors_unchanged(self):
        with self.assertRaises(RuntimeError) as cm:
            self._call(500, {"error": "boum"})
        self.assertNotIsInstance(cm.exception, kaona_id.SpeechAccountFull)
        self.assertEqual(str(cm.exception), "boum")



def setUpModule():
    _services.start()


def tearDownModule():
    _services.stop()


if __name__ == "__main__":
    unittest.main()
