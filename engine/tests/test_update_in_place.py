"""One-step update from the app (Settings > Check for updates): the verified installer runs without its
wizard, replaces the installed version in place and restarts Kaona Flow; old installers do not pile up."""
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from engine import updater as upd

NSI = Path(__file__).resolve().parents[2] / "installer" / "kaona-speech.nsi"


class UpdateInPlaceTest(unittest.TestCase):
    def _ready_updater(self, tmp: Path):
        up = upd.SignedOTAUpdater("2.4.4")
        inst = tmp / "KaonaSpeech-Setup-2.4.8.exe"
        inst.write_bytes(b"MZ")
        up.download_state.update({"status": "ready", "installer_path": str(inst)})
        return up, inst

    def test_silent_launch_passes_silent_and_relaunch_detached(self):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(upd, "UPDATES_DIR", Path(d)), \
                mock.patch.object(upd, "is_windows_store", return_value=False), \
                mock.patch.object(upd.sys, "platform", "win32"), \
                mock.patch.object(upd.subprocess, "Popen") as popen, \
                mock.patch.object(upd.subprocess, "DETACHED_PROCESS", 8, create=True), \
                mock.patch.object(upd.subprocess, "CREATE_NEW_PROCESS_GROUP", 512, create=True):
            up, inst = self._ready_updater(Path(d))
            res = up.launch_verified_installer(silent=True)
            self.assertTrue(res["ok"], res)
            args, kwargs = popen.call_args
            self.assertEqual(args[0], [str(inst.resolve()), "/S", "/RELAUNCH"])
            self.assertEqual(kwargs["creationflags"], 8 | 512)

    def test_default_launch_keeps_the_wizard(self):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(upd, "UPDATES_DIR", Path(d)), \
                mock.patch.object(upd, "is_windows_store", return_value=False), \
                mock.patch.object(upd.sys, "platform", "win32"), \
                mock.patch.object(upd.subprocess, "Popen") as popen:
            up, inst = self._ready_updater(Path(d))
            self.assertTrue(up.launch_verified_installer()["ok"])
            self.assertEqual(popen.call_args[0][0], [str(inst.resolve())])

    def test_old_installers_are_removed_after_a_verified_download(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(upd, "UPDATES_DIR", Path(d)):
            keep = Path(d) / "KaonaSpeech-Setup-2.4.8.exe"
            old = Path(d) / "KaonaSpeech-Setup-2.4.4.exe"
            other = Path(d) / "notes.txt"
            for f in (keep, old, other):
                f.write_bytes(b"x")
            upd.SignedOTAUpdater._remove_old_installers(keep)
            self.assertTrue(keep.exists())
            self.assertFalse(old.exists())
            self.assertTrue(other.exists())

    def test_installer_restarts_the_app_only_when_asked(self):
        src = NSI.read_text(encoding="utf-8")
        self.assertIn("Function .onInstSuccess", src)
        self.assertIn('${GetOptions} $R0 "/RELAUNCH" $R1', src)
        self.assertIn("IfErrors kaona_no_relaunch", src)


if __name__ == "__main__":
    unittest.main()
