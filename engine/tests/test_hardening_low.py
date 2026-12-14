"""Contrôles sans réseau ni installation."""

import io
import unittest
import zipfile
from pathlib import Path
from unittest import mock

from engine.storage import vault_backup as vb

ROOT = Path(__file__).resolve().parents[2]


class GeminiKeyNotInUrlTests(unittest.TestCase):
    def test_no_api_key_in_any_gemini_url(self):
        for rel in ("engine/brain/llm_polish.py", "engine/brain/voice_companion.py"):
            src = (ROOT / rel).read_text(encoding="utf-8")
            self.assertNotIn("?key=", src, rel)
            self.assertIn("x-goog-api-key", src, rel)


class ArchiveLimitTests(unittest.TestCase):
    def _zip(self, files):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for name, data in files.items():
                zf.writestr(name, data)
        return zipfile.ZipFile(io.BytesIO(buf.getvalue()))

    def test_normal_archive_passes(self):
        vb._check_archive_limits(self._zip({"kaona_flow.sqlite": b"x" * 1000, "audio/a.wav": b"y" * 5000}))

    def test_zip_bomb_refused(self):
        with mock.patch.object(vb, "MAX_RESTORE_RATIO", 10), mock.patch.object(vb, "MAX_RESTORE_TOTAL_BYTES", 10**12):
            zf = self._zip({"audio/zero.wav": b"\0" * (65 * 1024 ** 2)})
            with self.assertRaises(ValueError):
                vb._check_archive_limits(zf)

    def test_total_size_refused(self):
        with mock.patch.object(vb, "MAX_RESTORE_TOTAL_BYTES", 100):
            with self.assertRaises(ValueError):
                vb._check_archive_limits(self._zip({"kaona_flow.sqlite": b"x" * 200}))

    def test_inside_rejects_sibling_prefix_and_traversal(self):
        base = ROOT / "engine" / "tests"
        self.assertIsNone(vb._inside(base, "../tests_evil/x"))
        self.assertIsNone(vb._inside(base, "../../x"))
        self.assertIsNotNone(vb._inside(base, "sub/x.wav"))


class PackagingTests(unittest.TestCase):
    def test_qr_is_not_injected_as_html(self):
        src = (ROOT / "apps/desktop/src/components/SettingsAdvancedCards.tsx").read_text(encoding="utf-8")
        self.assertNotIn("dangerouslySetInnerHTML", src)

    def test_protocol_handlers_use_double_dash(self):
        nsi = (ROOT / "installer/kaona-speech.nsi").read_text(encoding="utf-8")
        self.assertIn('-- "%1"', nsi)
        deb = (ROOT / "installer/build_linux_release.sh").read_text(encoding="utf-8")
        self.assertIn("-- %U", deb)

    def test_dev_flag_ignored_when_packaged(self):
        main = (ROOT / "apps/desktop/electron/main.cjs").read_text(encoding="utf-8")
        self.assertIn('process.argv.includes("--dev") && Boolean(process.defaultApp)', main)

    def test_uninstaller_does_not_blindly_wipe_install_dir(self):
        nsi = (ROOT / "installer/kaona-speech.nsi").read_text(encoding="utf-8")
        guard = nsi.index('StrCmp $0 "\\Kaona Speech" 0 partial_remove')
        self.assertLess(guard, nsi.index('RMDir /r "$INSTDIR"'))


if __name__ == "__main__":
    unittest.main()
