"""The Linux UI says when the vault key is a file next to the vault.

Without Secret Service, engine/storage/db.py keeps the vault master key in .vault_key (0600):
safe from other accounts, not from a program of the same account. vault_key_storage() reports
where the key came from, without touching the keyring, for /api/linux/permissions.
"""
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

from engine.storage import db


def _keyring(works: bool):
    store = {}

    def get_password(service, name):
        if not works:
            raise RuntimeError("no Secret Service")
        return store.get((service, name))

    def set_password(service, name, value):
        if not works:
            raise RuntimeError("no Secret Service")
        store[(service, name)] = value

    return types.SimpleNamespace(get_password=get_password, set_password=set_password)


class VaultKeyStorageTests(unittest.TestCase):
    def _run(self, keyring_works: bool):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(db, "USER_VAULT_DIR", Path(d)), \
                mock.patch.object(db, "_VAULT_KEY_SOURCE", None), \
                mock.patch.dict(sys.modules, {"keyring": _keyring(keyring_works)}):
            before = db.vault_key_storage()
            key = db._get_or_create_vault_master_key()
            after = db.vault_key_storage()
            file_exists = (Path(d) / ".vault_key").exists()
        return before, key, after, file_exists

    def test_without_keyring_the_key_is_a_file_and_it_is_reported(self):
        before, key, after, file_exists = self._run(keyring_works=False)
        self.assertEqual(before, "unknown")
        self.assertEqual(len(key), 32)
        self.assertEqual(after, "file")
        self.assertTrue(file_exists)

    def test_with_keyring_no_file_and_keyring_reported(self):
        _, key, after, file_exists = self._run(keyring_works=True)
        self.assertEqual(len(key), 32)
        self.assertEqual(after, "keyring")
        self.assertFalse(file_exists)

    def test_linux_route_and_card_expose_it(self):
        root = Path(__file__).resolve().parents[2]
        run_py = (root / "engine" / "linux" / "run.py").read_text(encoding="utf-8")
        self.assertIn('info["vault_key_storage"] = vault_key_storage()', run_py)
        card = (root / "apps" / "desktop" / "src" / "components" / "LinuxPermissionsCard.tsx").read_text(encoding="utf-8")
        self.assertIn('info.vault_key_storage === "file"', card)


if __name__ == "__main__":
    unittest.main()
