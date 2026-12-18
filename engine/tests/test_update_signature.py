"""Ed25519 signature of updates (engine/update_signature.py).

Checks the pure-Python verifier against RFC 8032 and against Node.js, the message format
(app id, version, SHA-256), the pinned download address, and that the updater refuses an
unsigned, badly signed, older or foreign download before keeping any file.
"""
import asyncio
import sys
import tempfile
import unittest

from engine.tests import _services
from pathlib import Path
from unittest import mock

from engine import update_signature as us
from engine import updater as upd

# RFC 8032 section 7.1, TEST 1 to 3: (public key, message, signature).
RFC8032 = [
    (
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
        "",
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
    ),
    (
        "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
        "72",
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
    ),
    (
        "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
        "af82",
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a",
    ),
]

# Made by Node.js crypto.sign (Ed25519) with a throwaway key, in the Kaona Flow format.
NODE_KEY = "3ccf0cce3abadffa83ad5e61ab1d54c4ddc110c4616fb8834e18a5f37b886f14"
NODE_SIGS = [
    ("2.4.3", "0" * 64, "f42115c3adc8eaac6eb1fb89da4b08e7b34cbdf0d5da1f29d96979f7d4206ea61ba2c0d52634b5ebb540d2753e91c3497dc5ed2f26e6c53520ea4eeea4167b00"),
    ("10.20.30", "f" * 64, "5105432281fd0f73efc7add27ac6faffd5b059f96e9b320cc4004a6e48e05535f04ece007d9eaff1bd3de77a124f1fe4517e6ea98a6f165ab4bb0d49f53be204"),
]

GOOD_URL = "https://api.example.com/v1/updates/speech/files/Kaona-Flow-Setup-2.4.3.exe"

# v3: made by Node.js crypto.sign with another throwaway key (not the suite key),
# version 2.4.3, SHA-256 of b"installer". Same vectors in apps/desktop/scripts/check-updates.mjs.
V3_KEY = "c907ac404d9381ac8eb2e234bd89bfc43a3147c8a28a921d1362763986db0f74"
V3_SHA = "9c0d294c05fc1d88d698034609bb81c0c69196327594e4c69d2915c80fd9850c"
V3_SIGS = {
    "windows-x86_64": "4d6d0caf8352224a4b32a7c6e8c119872b2ccdde444508b55698cb4c396e7141c768ebcf58a7b7bcc88ca4f20b4ae049a01046fb9c7b34f786f191ab92f75a0e",
    "darwin-aarch64": "a672050c58fbb0dd6ee46633c164a957654aa076a3f5331e8eb441c9c7c24d50681bb4f563523d311014ee0f7c1d42bb9fc71b7cb8b4972d8c2dfb2dc194e50d",
    "linux-x86_64": "eb9bed356ba41b4910e9271b9ed904f68d5f73ad5070bd5d0aec2b79df2a7ca6318a1220ac6c4c0512e5bfdf36920286754c902fe74acbc9532bf37e3452c705",
    "linux-aarch64": "9bfa4fd2999ba0ea283175391bdb74908c8d14ac6c35d3d3516bf7b2afe46990188eac22c002989f1df76765b77cc82574cb5f0465836308dee6eada72c2c809",
}
V3_KEY_V2_SIG = "0fa88c19568df5f61e586bcad1b816095cafed1a24df742039e86f8785670d3cbbe65b34d06717ce6a12bcb0bd084295343c69fdbafdea234ea99d1ca677db0f"


class Ed25519Tests(unittest.TestCase):
    def test_rfc8032_vectors(self):
        for pk, msg, sig in RFC8032:
            self.assertTrue(us.ed25519_verify(bytes.fromhex(pk), bytes.fromhex(msg), bytes.fromhex(sig)))

    def test_tampering_is_refused(self):
        pk, msg, sig = (bytes.fromhex(x) for x in RFC8032[1])
        self.assertFalse(us.ed25519_verify(pk, b"\x73", sig))
        bad = bytearray(sig)
        bad[5] ^= 1
        self.assertFalse(us.ed25519_verify(pk, msg, bytes(bad)))
        other_pk = bytes.fromhex(RFC8032[2][0])
        self.assertFalse(us.ed25519_verify(other_pk, msg, sig))
        # S >= L (malleability) and wrong lengths.
        high_s = sig[:32] + (int.from_bytes(sig[32:], "little") + us._L).to_bytes(32, "little")
        self.assertFalse(us.ed25519_verify(pk, msg, high_s))
        self.assertFalse(us.ed25519_verify(pk, msg, sig[:63]))
        self.assertFalse(us.ed25519_verify(pk[:31], msg, sig))


class FormatTests(unittest.TestCase):
    def test_node_signatures_in_flow_format(self):
        for version, sha, sig in NODE_SIGS:
            self.assertTrue(us.verify_update_signature(version, sha, sig + "\n", NODE_KEY))

    def test_binds_version_sha_app_and_key(self):
        version, sha, sig = NODE_SIGS[0]
        self.assertFalse(us.verify_update_signature("2.4.4", sha, sig, NODE_KEY))
        self.assertFalse(us.verify_update_signature(version, "1" * 64, sig, NODE_KEY))
        self.assertFalse(us.verify_update_signature(version, sha, sig))  # suite key, not the test key
        self.assertFalse(us.verify_update_signature(version, sha, sig.upper()[:-1], NODE_KEY))
        self.assertFalse(us.verify_update_signature(version, sha, "", NODE_KEY))
        self.assertFalse(us.verify_update_signature("2.4", sha, sig, NODE_KEY))
        self.assertEqual(
            us.signed_message("2.4.3", "A" * 64),
            b"kaona-flow-update:v2:version:2.4.3:sha256:" + b"a" * 64,
        )

    def test_suite_public_key(self):
        self.assertEqual(us.UPDATE_PUBLIC_KEY_HEX, "c8a7c653db685cc726c96f31fe07babe3f18496cc2bc57d001874bc354f5389a")

    def test_pinned_download_address(self):
        self.assertTrue(us.is_trusted_download_url(GOOD_URL, "api.example.com"))
        for bad in (
            "http://api.example.com/v1/updates/speech/files/a.exe",
            "https://api.example.com.evil.test/v1/updates/speech/files/a.exe",
            "https://evil.test/v1/updates/speech/files/a.exe",
            "https://github.com/x/releases/download/a.exe",
            "https://api.example.com/v1/updates/wheel/files/a.exe",
            "https://api.example.com:8443/v1/updates/speech/files/a.exe",
            "https://user@api.example.com/v1/updates/speech/files/a.exe",
            "https://api.example.com/v1/updates/speech/files/../manifest",
            "https://api.example.com/v1/updates/speech/files/a%2fb.exe",
        ):
            self.assertFalse(us.is_trusted_download_url(bad, "api.example.com"), bad)
        self.assertEqual(us.signature_url_for(GOOD_URL + "?x=1"), GOOD_URL + ".sig")
        self.assertFalse(upd.is_safe_update_url("https://objects.githubusercontent.com/a.exe"))


class FormatV3Tests(unittest.TestCase):
    def test_v3_message_and_constants(self):
        self.assertEqual(
            us.signed_message_v3("linux-x86_64", "2.4.3", "A" * 64),
            b"kaona-flow-update:v3:platform:linux-x86_64:version:2.4.3:sha256:" + b"a" * 64,
        )
        self.assertEqual(us.UPDATE_PLATFORMS, ("windows-x86_64", "darwin-aarch64", "linux-x86_64", "linux-aarch64"))
        self.assertEqual(us.MIN_SIGNATURE_VERSION, 2)
        self.assertEqual(us.SIGNED_MESSAGE_PREFIX, "kaona-flow-update:v2")
        for bad in ("linux", "darwin-x86_64", "", "linux-x86_64:version:9.9.9", None):
            with self.assertRaises(ValueError):
                us.signed_message_v3(bad, "2.4.3", "a" * 64)
        with self.assertRaises(ValueError):
            us.signed_message_v3("linux-x86_64", "2.4", "a" * 64)
        self.assertEqual(us.signature_v3_url_for(GOOD_URL + "?x=1#f"), GOOD_URL + ".v3.sig")
        self.assertTrue(us.is_trusted_download_url(us.signature_v3_url_for(GOOD_URL), "api.example.com"))

    def test_node_v3_vectors_bind_the_platform(self):
        for plat, sig in V3_SIGS.items():
            for other in us.UPDATE_PLATFORMS:
                self.assertEqual(
                    us.verify_update_signature_v3(other, "2.4.3", V3_SHA, sig + "\n", V3_KEY), other == plat, (plat, other)
                )
        sig = V3_SIGS["linux-x86_64"]
        self.assertFalse(us.verify_update_signature_v3("linux-x86_64", "2.4.4", V3_SHA, sig, V3_KEY))
        self.assertFalse(us.verify_update_signature_v3("linux-x86_64", "2.4.3", "0" * 64, sig, V3_KEY))
        self.assertFalse(us.verify_update_signature_v3("linux-x86_64", "2.4.3", V3_SHA, sig))  # suite key
        self.assertFalse(us.verify_update_signature_v3("darwin-x86_64", "2.4.3", V3_SHA, sig, V3_KEY))
        # A v2 signature is not a v3 one and the other way round.
        self.assertTrue(us.verify_update_signature("2.4.3", V3_SHA, V3_KEY_V2_SIG, V3_KEY))
        self.assertFalse(us.verify_update_signature_v3("linux-x86_64", "2.4.3", V3_SHA, V3_KEY_V2_SIG, V3_KEY))
        self.assertFalse(us.verify_update_signature("2.4.3", V3_SHA, sig, V3_KEY))

    def test_transition_rule(self):
        def check(v3, v2, plat="linux-x86_64", min_version=None):
            return us.verify_update_signatures(plat, "2.4.3", V3_SHA, v3, v2, V3_KEY, min_version)

        self.assertEqual(check(V3_SIGS["linux-x86_64"], None), 3)
        self.assertEqual(check(V3_SIGS["linux-x86_64"], V3_KEY_V2_SIG), 3)
        self.assertEqual(check(None, V3_KEY_V2_SIG), 2)
        # A v3 that is present but for another platform (or garbage) refuses: no fallback to v2.
        self.assertEqual(check(V3_SIGS["windows-x86_64"], V3_KEY_V2_SIG), 0)
        self.assertEqual(check("", V3_KEY_V2_SIG), 0)
        self.assertEqual(check(None, None), 0)
        self.assertEqual(check(None, "ab" * 64), 0)
        # Once MIN_SIGNATURE_VERSION is 3, v2 alone no longer passes.
        self.assertEqual(check(None, V3_KEY_V2_SIG, min_version=3), 0)
        self.assertEqual(check(V3_SIGS["linux-x86_64"], None, min_version=3), 3)
        # Default key: the suite key, which did not make these vectors.
        self.assertEqual(us.verify_update_signatures("linux-x86_64", "2.4.3", V3_SHA, V3_SIGS["linux-x86_64"], None), 0)

    def test_standard_library_only(self):
        """A root installation helper runs it under the system python3: no third-party import."""
        import ast

        tree = ast.parse(Path(us.__file__).read_text(encoding="utf-8"))
        names = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                names.update(a.name.split(".")[0] for a in node.names)
            elif isinstance(node, ast.ImportFrom):
                self.assertEqual(node.level, 0, "no relative import")
                names.add((node.module or "").split(".")[0])
        self.assertLessEqual(names, {"__future__", "hashlib", "re", "typing", "urllib"})


class _Resp:
    def __init__(self, status, body=b""):
        self.status_code = status
        self.content = body
        self.headers = {"content-length": str(len(body))}

    def raise_for_status(self):
        if self.status_code != 200:
            raise RuntimeError(f"HTTP {self.status_code}")

    async def aiter_bytes(self, chunk_size=0):
        yield self.content


class _Client:
    """Stands in for httpx.AsyncClient: serves the installer and its .sig from a dict."""

    def __init__(self, files, seen):
        self.files, self.seen = files, seen

    def __call__(self, *a, **kw):
        self.seen.append(kw.get("follow_redirects"))
        return self

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    async def get(self, url, **kw):
        body = self.files.get(url)
        if isinstance(body, int):  # an HTTP status instead of a file
            return _Resp(body)
        return _Resp(200, body) if url in self.files else _Resp(404)

    def stream(self, method, url, **kw):
        client = self

        class _S:
            async def __aenter__(self):
                return _Resp(200, client.files[url]) if url in client.files else _Resp(404)

            async def __aexit__(self, *exc):
                return False

        return _S()


class UpdaterDownloadTests(unittest.TestCase):
    def _run(self, files, latest="2.4.3", url=GOOD_URL, current="2.4.2"):
        import hashlib

        body = files.get(url, b"")
        manifest = {
            "update_available": True,
            "download_url": url,
            "latest_version": latest,
            "sha256": hashlib.sha256(body).hexdigest(),
            "size_mb": 0,
        }
        seen = []
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(upd, "UPDATES_DIR", Path(tmp)), mock.patch.object(
            upd.httpx, "AsyncClient", _Client(files, seen)
        ):
            u = upd.SignedOTAUpdater(current)
            u.last_check = manifest
            res = asyncio.run(u.download_update())
            left = sorted(p.name for p in Path(tmp).iterdir())
        return res, left, seen

    def test_unsigned_update_is_refused_and_deleted(self):
        res, left, seen = self._run({GOOD_URL: b"installer"})
        self.assertFalse(res["ok"])
        self.assertIn("Signature", res["error"])
        self.assertEqual(left, [])
        self.assertTrue(seen and all(v is False for v in seen), "redirects must be refused")

    def test_wrong_signature_is_refused(self):
        res, left, _ = self._run({GOOD_URL: b"installer", GOOD_URL + ".sig": b"ab" * 64})
        self.assertFalse(res["ok"])
        self.assertEqual(left, [])

    def test_signed_update_is_kept(self):
        import hashlib

        body = b"installer"
        sha = hashlib.sha256(body).hexdigest()
        with mock.patch.object(upd, "verify_update_signature", side_effect=lambda v, s, t: v == "2.4.3" and s == sha and t == "ok"):
            res, left, _ = self._run({GOOD_URL: body, GOOD_URL + ".sig": b"ok"})
        self.assertTrue(res["ok"], res)
        # Saved under the extension of this OS (updater.download_update): .exe, .dmg or .deb.
        ext = {"win32": ".exe", "darwin": ".dmg"}.get(sys.platform, ".deb")
        self.assertEqual(left, [f"KaonaSpeech-Setup-2.4.3{ext}"])

    def _run_v3(self, files, plat="linux-x86_64", min_version=2):
        """The real verifiers, with the throwaway key of the v3 vectors, on a machine of `plat`."""
        with mock.patch.object(
            upd, "verify_update_signature_v3", side_effect=lambda p, v, s, t: us.verify_update_signature_v3(p, v, s, t, V3_KEY)
        ), mock.patch.object(
            upd, "verify_update_signature", side_effect=lambda v, s, t: us.verify_update_signature(v, s, t, V3_KEY)
        ), mock.patch.object(upd, "MIN_SIGNATURE_VERSION", min_version), mock.patch.object(
            upd.SignedOTAUpdater, "_kaona_platform", return_value=plat
        ):
            return self._run(files)

    def test_v3_for_this_platform_is_kept(self):
        res, left, seen = self._run_v3({GOOD_URL: b"installer", GOOD_URL + ".v3.sig": V3_SIGS["linux-x86_64"].encode()})
        self.assertTrue(res["ok"], res)
        self.assertEqual(len(left), 1)
        self.assertTrue(all(v is False for v in seen), "redirects must be refused")

    def test_v3_for_another_platform_is_refused_even_with_a_valid_v2(self):
        files = {
            GOOD_URL: b"installer",
            GOOD_URL + ".v3.sig": V3_SIGS["windows-x86_64"].encode(),
            GOOD_URL + ".sig": V3_KEY_V2_SIG.encode(),
        }
        res, left, _ = self._run_v3(files)
        self.assertFalse(res["ok"])
        self.assertIn("v3", res["error"])
        self.assertEqual(left, [])
        # The same files on a Windows machine pass.
        res, _, _ = self._run_v3(files, plat="windows-x86_64")
        self.assertTrue(res["ok"], res)

    def test_v2_alone_passes_only_while_the_minimum_is_2(self):
        files = {GOOD_URL: b"installer", GOOD_URL + ".sig": V3_KEY_V2_SIG.encode()}
        res, _, _ = self._run_v3(files)
        self.assertTrue(res["ok"], res)
        res, left, _ = self._run_v3(files, min_version=3)
        self.assertFalse(res["ok"])
        self.assertEqual(left, [])

    def test_v3_server_error_refuses_without_fallback(self):
        files = {GOOD_URL: b"installer", GOOD_URL + ".v3.sig": 500, GOOD_URL + ".sig": V3_KEY_V2_SIG.encode()}
        res, left, _ = self._run_v3(files)
        self.assertFalse(res["ok"])
        self.assertEqual(left, [])

    def test_downgrade_and_foreign_host_are_refused_before_download(self):
        res, _, seen = self._run({GOOD_URL: b"x"}, latest="2.4.2")
        self.assertFalse(res["ok"])
        self.assertIn("pas plus récente", res["error"])
        self.assertEqual(seen, [])
        bad = "https://github.com/a/Kaona-Flow-Setup-2.4.3.exe"
        res, _, seen = self._run({bad: b"x"}, url=bad)
        self.assertFalse(res["ok"])
        self.assertEqual(seen, [])



def setUpModule():
    _services.start()


def tearDownModule():
    _services.stop()


if __name__ == "__main__":
    unittest.main()
