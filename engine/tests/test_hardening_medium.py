"""Contrôles sans réseau ni interface."""

import hashlib
import hmac
import secrets
import sys
import unittest
from pathlib import Path

from engine.storage import vault_backup as vb

ROOT = Path(__file__).resolve().parents[2]
ZIP = b"PK\x03\x04" + b"contenu de test" * 50


def _encrypt_v1(zip_bytes: bytes, password: str) -> bytes:
    """Ancien format (KAONABAK1, 210 000 itérations), pour vérifier qu'il reste lisible."""
    salt, nonce = secrets.token_bytes(16), secrets.token_bytes(16)
    enc_key, mac_key = vb._derive_keys(password, salt, vb.PBKDF2_ITERS_V1)
    body = vb.BACKUP_MAGIC_V1 + salt + nonce + vb._xor_blake2b_keystream(zip_bytes, enc_key, nonce)
    return body + hmac.new(mac_key, body, hashlib.sha256).digest()


class BackupFormatTests(unittest.TestCase):
    def test_new_archives_use_v2_with_600k_iterations(self):
        raw = vb.encrypt_backup_bytes(ZIP, "mot de passe")
        self.assertTrue(raw.startswith(vb.BACKUP_MAGIC_V2))
        self.assertEqual(int.from_bytes(raw[9:13], "big"), 600_000)
        self.assertEqual(vb.decrypt_backup_bytes(raw, "mot de passe"), ZIP)

    def test_v1_archives_still_open(self):
        self.assertEqual(vb.decrypt_backup_bytes(_encrypt_v1(ZIP, "pw"), "pw"), ZIP)

    def test_wrong_password_and_tampering_refused(self):
        raw = vb.encrypt_backup_bytes(ZIP, "pw")
        with self.assertRaises(PermissionError):
            vb.decrypt_backup_bytes(raw, "autre")
        # Baisser le nombre d'itérations dans l'en-tête casse le HMAC.
        tampered = raw[:9] + (300_000).to_bytes(4, "big") + raw[13:]
        with self.assertRaises(PermissionError):
            vb.decrypt_backup_bytes(tampered, "pw")

    def test_absurd_iteration_count_refused_before_derivation(self):
        raw = vb.encrypt_backup_bytes(ZIP, "pw")
        for n in (1, 4_000_000_000):
            with self.assertRaises(ValueError):
                vb.decrypt_backup_bytes(raw[:9] + n.to_bytes(4, "big") + raw[13:], "pw")


class ClipboardPrivacyTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "win32", "Windows")
    def test_dictation_clipboard_is_excluded_from_history_and_cloud(self):
        from engine.win32 import injector

        self.assertEqual(
            set(injector._PRIVATE_CLIPBOARD_FORMATS),
            {"ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"},
        )
        src = (ROOT / "engine/win32/injector.py").read_text(encoding="utf-8")
        body = src[src.index("def set_clipboard_unicode"):src.index("def capture_selected_text_non_destructive")]
        self.assertIn("_mark_clipboard_private()", body)

    def test_macos_marks_the_pasteboard_transient(self):
        src = (ROOT / "engine/macos/keys.py").read_text(encoding="utf-8")
        self.assertIn("org.nspasteboard.TransientType", src)


class ElectronHardeningTests(unittest.TestCase):
    def test_navigation_guards_and_scoped_token(self):
        main = (ROOT / "apps/desktop/electron/main.cjs").read_text(encoding="utf-8")
        self.assertIn('app.on("web-contents-created"', main)
        self.assertIn('return { action: "deny" }', main)
        self.assertIn("isAppWebContentsId(details.webContentsId)", main)
        # Since 608d78e the navigation and IPC guards come from window-security.cjs 1.1.0.
        self.assertIn("windowSecurity.installNavigationGuards(app, isAppUrl)", main)
        self.assertIn("windowSecurity.installIpcSenderGuard(ipcMain, isAppUrl)", main)
        sec = (ROOT / "apps/desktop/electron/window-security.cjs").read_text(encoding="utf-8")
        self.assertIn('contents.on("will-navigate"', sec)
        self.assertIn('contents.on("will-attach-webview"', sec)

    def test_electron_version_45_or_higher(self):
        import json, re
        pkg = json.loads((ROOT / "apps/desktop/package.json").read_text(encoding="utf-8"))
        spec = pkg["devDependencies"]["electron"]
        m = re.search(r"(\d+)\.", spec)
        self.assertIsNotNone(m, f"Unexpected electron version spec: {spec}")
        self.assertGreaterEqual(int(m.group(1)), 45)

    def test_strict_csp_only_in_the_built_page(self):
        # La CSP est posée par un plugin Vite au build seulement : en développement, le
        # rechargement à chaud injecte un script en ligne qu'elle bloquerait.
        cfg = (ROOT / "apps/desktop/vite.config.ts").read_text(encoding="utf-8")
        self.assertIn('apply: "build" as const', cfg)
        for directive in ("default-src 'self'", "script-src 'self'", "object-src 'none'", "base-uri 'none'"):
            self.assertIn(directive, cfg)
        self.assertIn("img-src 'self' data: blob: http://${ENGINE}", cfg)  # captures Vision du moteur
        self.assertNotIn("'unsafe-eval'", cfg)
        html = (ROOT / "apps/desktop/index.html").read_text(encoding="utf-8")
        self.assertNotIn("Content-Security-Policy", html)

    def test_all_browser_windows_sandboxed(self):
        import re
        main = (ROOT / "apps/desktop/electron/main.cjs").read_text(encoding="utf-8")
        # Since 608d78e every window takes appWebPreferences() (window-security.cjs), which
        # sets the locked options after `extra`, so a window cannot relax them.
        self.assertEqual(re.findall(r"webPreferences:\s*\{", main), [])
        self.assertEqual(len(re.findall(r"webPreferences:\s*appWebPreferences\(", main)), 4)
        sec = (ROOT / "apps/desktop/electron/window-security.cjs").read_text(encoding="utf-8")
        body = sec[sec.index("function secureWebPreferences"):]
        body = body[: body.index("module.exports")]
        self.assertLess(body.index("...extra"), body.index("contextIsolation: true"))
        for flag in ("contextIsolation: true", "nodeIntegration: false", "sandbox: true", "webviewTag: false"):
            self.assertIn(flag, body)


class AndroidManifestAndStringsTests(unittest.TestCase):
    def test_allow_backup_disabled_mob9(self):
        manifest = (ROOT / "apps/android/app/src/main/AndroidManifest.xml").read_text(encoding="utf-8")
        self.assertIn('android:allowBackup="false"', manifest)

    def test_accessibility_description_accurate_mob11(self):
        strings = (ROOT / "apps/android/app/src/main/res/values/strings.xml").read_text(encoding="utf-8")
        self.assertNotIn("No keystrokes or unrelated text are ever stored or sent", strings)
        self.assertIn("Password fields are always excluded", strings)


if __name__ == "__main__":
    unittest.main()
