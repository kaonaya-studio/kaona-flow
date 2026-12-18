"""Clés hors de os.environ, réglages de sécurité protégés, variables de développement, textes sans promesse excessive."""

import os
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from engine.storage import db as dbmod
from engine.storage import vault_backup as vb

ROOT = Path(__file__).resolve().parents[2]


class ApiKeysNotInEnvironmentTests(unittest.TestCase):
    def test_save_api_keys_never_exports_to_environment(self):
        with tempfile.TemporaryDirectory() as tmp:
            secrets_path = Path(tmp) / "secrets.dpapi"
            fake = mock.Mock()
            fake.get_api_keys = lambda: {"GEMINI_API_KEY": ""}
            fake.get_masked_api_keys = lambda: {}
            os.environ["GEMINI_API_KEY"] = "ancienne-valeur"
            try:
                with mock.patch.object(dbmod, "SECRETS_PATH", secrets_path):
                    dbmod.DatabaseManager.save_api_keys(fake, {"GEMINI_API_KEY": "AIza-test-0123456789"})
                self.assertNotIn("GEMINI_API_KEY", os.environ)
                self.assertTrue(secrets_path.exists())
            finally:
                os.environ.pop("GEMINI_API_KEY", None)


class RestoreKeepsSecuritySettingsTests(unittest.TestCase):
    def test_protected_settings_list(self):
        for key in ("strict_local_only", "mobile_gateway_enabled", "mobile_remote_submit_enabled", "suite_bridge_enabled"):
            self.assertIn(key, vb.PROTECTED_SETTINGS)

    def test_restore_loop_skips_protected_settings(self):
        src = (ROOT / "engine/storage/vault_backup.py").read_text(encoding="utf-8")
        loop = src[src.index('SELECT key, value FROM settings'):]
        loop = loop[: loop.index("dst_conn.commit()")]
        self.assertIn("PROTECTED_SETTINGS", loop)

    def test_settings_route_requires_real_booleans(self):
        src = (ROOT / "engine/main.py").read_text(encoding="utf-8")
        route = src[src.index('@app.put("/api/settings")'):]
        route = route[: route.index("coordinator.db.update_settings(updates)")]
        self.assertIn("_VAULT_PROTECTED_SETTINGS", route)
        self.assertIn("isinstance(updates[key], bool)", route)


class EnvironmentOverridesTests(unittest.TestCase):
    def test_update_and_account_urls_ignore_env_outside_a_checkout(self):
        from engine import updater
        from engine.sync import kaona_id

        self.assertEqual(updater._dev_env("KAONA_UPDATE_URL", "x"), os.environ.get("KAONA_UPDATE_URL") or "x")
        with mock.patch.object(updater, "_DEV_CHECKOUT", False), mock.patch.dict(os.environ, {"KAONA_UPDATE_URL": "https://evil.example"}):
            self.assertEqual(updater._dev_env("KAONA_UPDATE_URL", "https://official"), "https://official")
        from engine import services_config

        env = {"KAONA_API": "https://evil.example"}
        with mock.patch.object(services_config, "_DEV_CHECKOUT", False), mock.patch.object(
            services_config, "_FILE", ROOT / "no-such-file.json"
        ), mock.patch.dict(os.environ, env):
            self.assertEqual(services_config.api_base(), "")
        with mock.patch.object(services_config, "_DEV_CHECKOUT", True), mock.patch.object(
            services_config, "_FILE", ROOT / "no-such-file.json"
        ), mock.patch.dict(os.environ, env):
            self.assertEqual(services_config.api_base(), "https://evil.example")


class DocumentationClaimsTests(unittest.TestCase):
    def test_no_overstated_claims(self):
        for rel in ("engine/brain/pc_agent.py", "engine/updater.py", "engine/main.py",
                    "apps/desktop/src/components/SettingsAdvancedCards.tsx", "apps/desktop/src/components/Dashboard.tsx"):
            text = (ROOT / rel).read_text(encoding="utf-8")
            for claim in ("Zero-Trust", "Signed OTA", "mise à jour signée", "Jeton chiffré"):
                self.assertNotIn(claim, text, f"{rel}: {claim}")


if __name__ == "__main__":
    unittest.main()
