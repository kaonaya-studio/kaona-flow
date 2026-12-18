"""Tests for secure key storage and Kaona ID data sovereignty & opt-ins.

Run: engine\\.venv\\Scripts\\python.exe -m unittest discover -s engine/tests -t .
"""

import json
import os
import shutil
import stat
import tempfile
import unittest
from unittest import mock
from pathlib import Path

from engine.storage import db
from engine.sync import kaona_id


class StorageSecurityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_write_secure_file(self):
        dest = self.tmp_path / "subdir" / "test.secret"
        content = b"super-confidential-bytes-12345"
        saved = db.write_secure_file(dest, content)
        self.assertTrue(dest.exists())
        self.assertEqual(dest.read_bytes(), content)
        # On POSIX, verify file mode 0600 and dir mode 0700
        if hasattr(os, "stat"):
            mode = stat.S_IMODE(os.stat(dest).st_mode)
            # On Windows, stat only has read/write bits; on Linux/macOS, check 0600
            if os.name != "nt":
                self.assertEqual(mode, 0o600)
                parent_mode = stat.S_IMODE(os.stat(dest.parent).st_mode)
                self.assertEqual(parent_mode, 0o700)

    def test_vault_encryption_roundtrip(self):
        # Test custom authenticated format VAULT_MAGIC_V1
        raw = b'{"GEMINI_API_KEY": "AIzaSyFakeKeyTest123456"}'
        enc = db._encrypt_bytes(raw)
        self.assertNotEqual(enc, raw)
        dec = db._decrypt_bytes(enc)
        self.assertEqual(dec, raw)

    def test_vault_tamper_detection(self):
        # Tampering with authenticated ciphertext raises ValueError
        mk = b"0" * 32
        salt = b"1" * 16
        nonce = b"2" * 16
        enc_k = db.hashlib.blake2b(b"enc" + salt, key=mk, digest_size=32).digest()
        mac_k = db.hashlib.blake2b(b"mac" + salt, key=mk, digest_size=32).digest()
        ct = db._xor_blake2b_stream(b"secret", enc_k, nonce)
        tag = db.hmac.new(mac_k, db.VAULT_MAGIC_V1 + salt + nonce + ct, db.hashlib.sha256).digest()

        # Corrupt one byte of tag
        bad_tag = bytes([tag[0] ^ 0x01]) + tag[1:]
        bad_blob = db.VAULT_MAGIC_V1 + salt + nonce + ct + bad_tag

        # Temporarily mock _get_or_create_vault_master_key to return mk
        orig_getter = db._get_or_create_vault_master_key
        try:
            db._get_or_create_vault_master_key = lambda: mk
            with self.assertRaises(ValueError):
                db._decrypt_bytes(bad_blob)
        finally:
            db._get_or_create_vault_master_key = orig_getter

    def test_legacy_format_backwards_compatibility(self):
        # Legacy local64: format
        payload = b'{"OPENAI_API_KEY": "sk-legacy-test"}'
        legacy_local64 = b"local64:" + db.base64.b64encode(payload)
        self.assertEqual(db._decrypt_bytes(legacy_local64), payload)

        # Legacy raw base64 format
        legacy_b64 = db.base64.b64encode(payload)
        self.assertEqual(db._decrypt_bytes(legacy_b64), payload)


class MockDB:
    def __init__(self, db_path: Path):
        self._lock = db.threading.RLock()
        self.db_path = db_path
        self._settings = {
            "strict_local_only": False,
            "kaona_id_sync_keys": False,
            "kaona_id_sync_history": False,
            "kaona_id_sync_conferences": False,
            "kaona_id_sync_voiceprints": False,
        }
        self.api_keys = {"OPENAI_API_KEY": "sk-mock-key"}
        self._init_sqlite()

    def _connect(self):
        conn = db.sqlite3.connect(str(self.db_path), check_same_thread=False)
        conn.row_factory = db.sqlite3.Row
        return conn

    def _init_sqlite(self):
        conn = self._connect()
        try:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS dictionary (word TEXT, replacement TEXT, category TEXT, source TEXT, is_active INTEGER);
                CREATE TABLE IF NOT EXISTS snippets (id TEXT, trigger_phrase TEXT, expansion TEXT, category TEXT, is_active INTEGER);
                CREATE TABLE IF NOT EXISTS style_profiles (id TEXT, name TEXT, description TEXT, app_patterns TEXT, tone_prompt TEXT, auto_format_lists INTEGER, preserve_technical_terms INTEGER, language TEXT, is_builtin INTEGER);
                CREATE TABLE IF NOT EXISTS notes (id TEXT, title TEXT, content TEXT, created_at TEXT, updated_at TEXT, timestamp_ms INTEGER);
                CREATE TABLE IF NOT EXISTS history (id TEXT, created_at TEXT, timestamp_ms INTEGER, raw_text TEXT, polished_text TEXT, mode TEXT, llm_provider TEXT, llm_model TEXT, app_name TEXT, window_title TEXT, style_id TEXT, duration_sec REAL, word_count INTEGER, wpm INTEGER, status TEXT);
                CREATE TABLE IF NOT EXISTS conferences (id TEXT, title TEXT, participants_json TEXT, segments_json TEXT, full_transcript TEXT, compacted_summary TEXT, compacted_data_json TEXT, human_notes TEXT, granola_summary TEXT, duration_sec REAL, word_count INTEGER, status TEXT, created_at TEXT, updated_at TEXT, timestamp_ms INTEGER, audio_path TEXT);
                CREATE TABLE IF NOT EXISTS speaker_voiceprints (id TEXT, speaker_name TEXT, f0_hz REAL, centroid_hz REAL, low_ratio REAL, embedding_json TEXT, model_kind TEXT, sample_count INTEGER, updated_at TEXT);
                CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
                """
            )
            # Insert sample rows
            conn.execute("INSERT INTO dictionary (word) VALUES ('Kaona')")
            conn.execute("INSERT INTO history (id, raw_text) VALUES ('h1', 'secret dictation')")
            conn.execute("INSERT INTO conferences (id, title) VALUES ('c1', 'confidential meeting')")
            conn.execute("INSERT INTO speaker_voiceprints (id, speaker_name) VALUES ('v1', 'Camille')")
            conn.commit()
        finally:
            conn.close()

    def get_settings(self):
        return dict(self._settings)

    def get_api_keys(self):
        return dict(self.api_keys)


class KaonaIdSecurityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self.tmp.name)
        self.sqlite_file = self.tmp_path / "test.sqlite"
        self.mock_db = MockDB(self.sqlite_file)

        # Patch SESSION_TOKEN_PATH to isolate test
        self.orig_session_path = kaona_id.SESSION_TOKEN_PATH
        kaona_id.SESSION_TOKEN_PATH = self.tmp_path / "kaona-id-session.dpapi"

        # A keyring in memory: never this computer's, and a CI runner has none.
        store = {}
        fake_keyring = mock.MagicMock()
        fake_keyring.set_password.side_effect = lambda svc, name, pw: store.__setitem__((svc, name), pw)
        fake_keyring.get_password.side_effect = lambda svc, name: store.get((svc, name))
        patcher = mock.patch.dict("sys.modules", {"keyring": fake_keyring})
        patcher.start()
        self.addCleanup(patcher.stop)

    def tearDown(self):
        kaona_id.SESSION_TOKEN_PATH = self.orig_session_path
        self.tmp.cleanup()

    def test_mobile_pairing_never_synced(self):
        sync = kaona_id.KaonaIdSync(self.mock_db)
        items = sync._local_items()
        # Verify that pc_mobile_gateway_pairing is NEVER in items
        pairing_keys = [k for k in items.keys() if "pc_mobile_gateway_pairing" in str(k)]
        self.assertEqual(pairing_keys, [])

    def test_granular_opt_ins_default_false(self):
        sync = kaona_id.KaonaIdSync(self.mock_db)
        items = sync._local_items()

        # When opt-ins are False (default):
        kinds = {k[0] for k in items.keys()}
        self.assertIn("dictionary", kinds)
        self.assertNotIn("history", kinds)
        self.assertNotIn("conference", kinds)
        self.assertNotIn("voiceprint", kinds)

        # Keys sync should be 0 (no keys sent)
        pushed_keys = sync._sync_keys("fake-token")
        self.assertEqual(pushed_keys, 0)

        # Enable opt-ins
        self.mock_db._settings["kaona_id_sync_history"] = True
        self.mock_db._settings["kaona_id_sync_conferences"] = True
        self.mock_db._settings["kaona_id_sync_voiceprints"] = True

        items_opted = sync._local_items()
        kinds_opted = {k[0] for k in items_opted.keys()}
        self.assertIn("history", kinds_opted)
        self.assertIn("conference", kinds_opted)
        self.assertIn("voiceprint", kinds_opted)

    def test_session_token_stored_encrypted_not_in_sqlite(self):
        sync = kaona_id.KaonaIdSync(self.mock_db)
        # Set token
        sync._set(token="secret-kaona-token-xyz789")

        # Verify file exists on disk
        self.assertTrue(kaona_id.SESSION_TOKEN_PATH.exists())
        raw_file = kaona_id.SESSION_TOKEN_PATH.read_bytes()
        # Token must not be stored in plaintext in the file
        self.assertNotIn(b"secret-kaona-token-xyz789", raw_file)

        # Verify plaintext token is NOT in SQLite kaona_id table
        conn = self.mock_db._connect()
        try:
            row = conn.execute("SELECT value FROM kaona_id WHERE key='token'").fetchone()
            self.assertIsNone(row)
        finally:
            conn.close()

        # Verify _get("token") retrieves decrypted token
        self.assertEqual(sync._get("token"), "secret-kaona-token-xyz789")

        # Verify logout clears encrypted file
        sync._set(token=None)
        self.assertFalse(kaona_id.SESSION_TOKEN_PATH.exists())
        self.assertIsNone(sync._get("token"))

    def test_session_token_migration_from_legacy_sqlite(self):
        sync = kaona_id.KaonaIdSync(self.mock_db)
        # Simulate legacy plaintext token in SQLite
        conn = self.mock_db._connect()
        try:
            conn.execute("INSERT OR REPLACE INTO kaona_id (key, value) VALUES ('token', 'legacy-plaintext-token')")
            conn.commit()
        finally:
            conn.close()

        # Calling _get("token") should migrate it
        tok = sync._get("token")
        self.assertEqual(tok, "legacy-plaintext-token")

        # Verify encrypted file was created
        self.assertTrue(kaona_id.SESSION_TOKEN_PATH.exists())

        # Verify legacy plaintext was deleted from SQLite
        conn = self.mock_db._connect()
        try:
            row = conn.execute("SELECT value FROM kaona_id WHERE key='token'").fetchone()
            self.assertIsNone(row)
        finally:
            conn.close()


if __name__ == "__main__":
    unittest.main()
