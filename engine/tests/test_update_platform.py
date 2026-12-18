"""kaona-api answers another platform's build when the asked one has none (the check falls back).
The engine updater (Windows, Linux) must then offer nothing, like mac-updater.cjs: on Linux a
Windows .exe used to be saved as a .deb and handed to `pkexec dpkg -i`.
"""
import asyncio
import os
import unittest

from engine.tests import _services
from unittest import mock

from engine import updater

SHA = "a" * 64


class _Resp:
    def __init__(self, status, data=None):
        self.status_code = status
        self._data = data

    def json(self):
        return self._data


class _Client:
    """Stands in for httpx.AsyncClient: kaona-api answers `api`, the old manifest 404."""

    def __init__(self, api, fallback=None):
        self.api = api
        self.fallback = fallback
        self.asked = []

    def __call__(self, *_a, **_k):
        return self

    async def __aenter__(self):
        return self

    async def __aexit__(self, *_a):
        return False

    async def get(self, url, params=None, headers=None):
        self.asked.append((url, dict(params or {})))
        if url == updater.KAONA_API_UPDATES_URL:
            return _Resp(200, self.api) if self.api is not None else _Resp(404)
        if url == updater.PRIMARY_MANIFEST_URL and self.fallback is not None:
            return _Resp(200, self.fallback)
        return _Resp(404)


def _api(platforms):
    data = {
        "updateAvailable": True,
        "latestVersion": "9.9.9",
        "url": "https://api.example.com/v1/updates/speech/files/Kaona-Flow-Setup-9.9.9.exe",
        "signature": f"sha256:{SHA}",
        "notes": "",
    }
    if platforms is not None:
        data["platforms"] = platforms
    return data


class UpdatePlatformTests(unittest.TestCase):
    def check(self, api, os_key="linux", machine="x86_64", fallback=None):
        up = updater.SignedOTAUpdater("2.6.0")
        client = _Client(api, fallback)
        with mock.patch.dict(os.environ, {"KAONA_WINDOWS_STORE": ""}), \
                mock.patch.object(updater.httpx, "AsyncClient", client), \
                mock.patch.object(updater.platform, "machine", return_value=machine), \
                mock.patch.object(up, "_platform_key", return_value=os_key):
            res = asyncio.run(up.check_for_updates())
        return res, client.asked

    def test_linux_gets_nothing_when_only_windows_is_published(self):
        res, asked = self.check(_api({"windows-x86_64": {"url": "x"}}))
        self.assertEqual(asked[0][1]["platform"], "linux-x86_64")
        self.assertFalse(res["update_available"])
        self.assertEqual(res.get("download_url", ""), "")

    def test_linux_gets_its_own_build(self):
        res, _ = self.check(_api({"linux-x86_64": {"url": "x"}, "windows-x86_64": {"url": "y"}}))
        self.assertTrue(res["update_available"])

    def test_windows_unchanged(self):
        res, asked = self.check(_api({"windows-x86_64": {"url": "x"}}), os_key="windows")
        self.assertEqual(asked[0][1]["platform"], "windows-x86_64")
        self.assertTrue(res["update_available"])
        res, _ = self.check(_api({"darwin-aarch64": {"url": "x"}}), os_key="windows")
        self.assertFalse(res["update_available"])

    def test_answer_without_platforms_is_read_as_before(self):
        res, _ = self.check(_api(None))
        self.assertTrue(res["update_available"])


DEB_URL = "https://api.example.com/v1/updates/speech/files/Kaona-Flow-9.9.9-linux-x86_64.deb"


class FallbackManifestPlatformTests(unittest.TestCase):
    """kaona-api unreachable, the fallback manifest gets the same platform guard."""

    check = UpdatePlatformTests.check

    def fallback(self, data, **kw):
        return self.check(None, fallback=data, **kw)[0]

    def test_entry_for_this_platform_is_used(self):
        res = self.fallback({
            "version": "9.9.9",
            "notes": "n",
            "platforms": {"linux-x86_64": {"url": DEB_URL, "sha256": SHA}, "windows-x86_64": {"url": "y", "sha256": "b" * 64}},
        })
        self.assertTrue(res["update_available"])
        self.assertEqual(res["download_url"], DEB_URL)
        self.assertEqual(res["sha256"], SHA)
        self.assertEqual(res["release_notes"], "n")
        res = self.fallback({"version": "9.9.9", "assets": {"linux-x86_64": {"download_url": DEB_URL, "sha256": SHA}}})
        self.assertEqual(res["download_url"], DEB_URL)

    def test_manifest_without_an_entry_for_this_platform_is_refused(self):
        for data in (
            # The old flat shape: one url standing for every OS.
            {"version": "9.9.9", "url": DEB_URL, "sha256": SHA},
            # Another platform's build only.
            {"version": "9.9.9", "platforms": {"windows-x86_64": {"url": DEB_URL, "sha256": SHA}}},
            # A key that says nothing of the architecture.
            {"version": "9.9.9", "platforms": {"linux": {"url": DEB_URL, "sha256": SHA}}},
            # An entry without an address.
            {"version": "9.9.9", "platforms": {"linux-x86_64": {"sha256": SHA}}},
            {"version": "9.9.9", "platforms": ["linux-x86_64"]},
        ):
            res = self.fallback(data)
            self.assertFalse(res["update_available"], data)
            self.assertEqual(res.get("download_url", ""), "", data)
        self.assertIn("linux-x86_64", res["note"])

    def test_architecture_counts(self):
        data = {"version": "9.9.9", "platforms": {"linux-x86_64": {"url": DEB_URL, "sha256": SHA}}}
        self.assertFalse(self.fallback(data, machine="aarch64")["update_available"])
        self.assertTrue(self.fallback(data, machine="x86_64")["update_available"])



def setUpModule():
    _services.start()


def tearDownModule():
    _services.stop()


if __name__ == "__main__":
    unittest.main()
