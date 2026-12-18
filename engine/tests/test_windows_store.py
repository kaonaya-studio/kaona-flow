"""Microsoft Store (MSIX) build: KAONA_WINDOWS_STORE=1 (set by Electron from process.windowsStore).

- the updater never reaches kaona-api and never downloads or launches an installer;
- the UIPI administrator bridge is not offered (no scheduled task, no elevation);
- no start-up shortcut is written.
"""

import ast
import asyncio
import os
import sys
import unittest

from engine.tests import _services
from pathlib import Path
from unittest import mock

from engine import store, updater
from engine.win32 import uipi_bridge as ub

ROOT = Path(__file__).resolve().parents[2]


class _NoNetwork:
    """Any httpx client creation fails the test: the Store build must not reach the network."""

    def __init__(self, *_a, **_k):
        raise AssertionError("network request in the Microsoft Store build")


class WindowsStoreGuards(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.dict(os.environ, {"KAONA_WINDOWS_STORE": "1"})
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_flag(self):
        self.assertTrue(store.is_windows_store())
        with mock.patch.dict(os.environ, {"KAONA_WINDOWS_STORE": ""}):
            self.assertFalse(store.is_windows_store())

    def test_update_check_makes_no_request(self):
        up = updater.SignedOTAUpdater("2.4.4")
        with mock.patch.object(updater.httpx, "AsyncClient", _NoNetwork):
            res = asyncio.run(up.check_for_updates())
        self.assertTrue(res["store_managed"])
        self.assertFalse(res["update_available"])
        self.assertFalse(res["remote_checked"])

    def test_download_and_launch_refused_without_request(self):
        up = updater.SignedOTAUpdater("2.4.4")
        # Even with a stale offer in memory, nothing is downloaded or run.
        up.last_check = {"update_available": True, "download_url": "https://api.example.com/x.exe"}
        up.download_state.update({"status": "ready", "installer_path": sys.executable})
        with mock.patch.object(updater.httpx, "AsyncClient", _NoNetwork), \
                mock.patch.object(updater.subprocess, "Popen", side_effect=AssertionError("installer launched")):
            res = asyncio.run(up.download_update())
            self.assertTrue(res["store_managed"])
            self.assertFalse(res["ok"])
            res = up.launch_verified_installer()
            self.assertTrue(res["store_managed"])
            self.assertFalse(res["ok"])

    def test_uipi_bridge_not_offered(self):
        with mock.patch.object(ub, "ping_uipi_bridge", side_effect=AssertionError("bridge probed")), \
                mock.patch.object(ub.subprocess, "run", side_effect=AssertionError("schtasks / powershell run")):
            st = ub.get_uipi_bridge_status()
            self.assertFalse(st["supported"])
            self.assertFalse(st["task_installed"])
            with self.assertRaises(RuntimeError):
                ub.enable_uipi_bridge()
            self.assertFalse(ub.disable_uipi_bridge()["supported"])

    def test_no_startup_shortcut(self):
        # engine/main.py is not imported here (it builds the coordinator): its start-up sync must
        # return before touching the Startup folder in the Store build.
        tree = ast.parse((ROOT / "engine" / "main.py").read_text(encoding="utf-8"))
        fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "_sync_os_startup_entry")
        first = next(s for s in fn.body if not (isinstance(s, ast.Expr) and isinstance(s.value, ast.Constant)))
        self.assertIsInstance(first, ast.If)
        self.assertEqual(ast.unparse(first.test), "is_windows_store()")
        self.assertEqual(ast.unparse(first.body[-1]), "return False")


class NormalBuildUnchanged(unittest.TestCase):
    def test_store_flag_off_by_default(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("KAONA_WINDOWS_STORE", None)
            self.assertFalse(store.is_windows_store())



def setUpModule():
    _services.start()


def tearDownModule():
    _services.stop()


if __name__ == "__main__":
    unittest.main()
