"""Une case Kaona ID décochée ne doit jamais envoyer de suppressions."""

import tempfile
import unittest
from pathlib import Path
from unittest import mock

from engine.sync import kaona_id
from engine.tests.test_storage_security import MockDB


class OptOutIsNotDeletionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db = MockDB(Path(self.tmp.name) / "t.sqlite")
        self.sync = kaona_id.KaonaIdSync(self.db)
        self.sent = []

        def fake_http(method, path, body=None, token=None):
            if method == "GET":
                return {"items": [], "now": 1, "more": False}
            self.sent.extend(body["items"])
            return {}

        self.sync._http = fake_http

    def tearDown(self):
        self.tmp.cleanup()

    def _synced_before_update(self):
        # Avant la mise à jour : tout était synchronisé.
        for key in ("kaona_id_sync_history", "kaona_id_sync_conferences", "kaona_id_sync_voiceprints"):
            self.db._settings[key] = True
        self.sync._sync_items("tok")
        self.sent.clear()
        # Après la mise à jour : les cases valent False par défaut.
        for key in ("kaona_id_sync_history", "kaona_id_sync_conferences", "kaona_id_sync_voiceprints"):
            self.db._settings[key] = False

    def test_no_deletion_sent_for_opted_out_kinds(self):
        self._synced_before_update()
        self.sync._sync_items("tok")
        deletions = [i for i in self.sent if i.get("deleted")]
        self.assertEqual(deletions, [], deletions)

    def test_real_local_deletion_still_sent_when_opted_in(self):
        self._synced_before_update()
        self.db._settings["kaona_id_sync_history"] = True
        conn = self.db._connect()
        try:
            conn.execute("DELETE FROM history WHERE id='h1'")
            conn.commit()
        finally:
            conn.close()
        self.sync._sync_items("tok")
        deleted = {(i["kind"], i["id"]) for i in self.sent if i.get("deleted")}
        self.assertEqual({k for k, _ in deleted}, {"history"})


if __name__ == "__main__":
    unittest.main()
