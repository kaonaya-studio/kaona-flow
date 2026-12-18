"""Linux update installed as root through a helper that checks the file again.

The engine used to run "pkexec dpkg -i <file>" on a .deb kept in a folder of the user's account:
a program of that account could swap the file after the checks and get root through its
maintainer scripts. Now pkexec only starts installer/linux/install-update.py (shipped as
/usr/lib/kaona-speech/install-update), which copies the file once into a root-only folder and
checks SHA-256, Ed25519 signature, package, version and architecture on that copy.

These tests run without root: dpkg is injected and the ownership checks are switched off.
"""
import hashlib
import importlib.util
import os
import re
import sys
import tempfile
import types
import unittest

from engine.tests import _services
from pathlib import Path
from unittest import mock

from engine import update_signature as us
from engine import updater as upd

ROOT = Path(__file__).resolve().parents[2]
HELPER_PATH = ROOT / "installer" / "linux" / "install-update.py"
POLICY_PATH = ROOT / "installer" / "linux" / "fr.lucasmoreau.kaonaspeech.policy"
BUILD_SCRIPT = ROOT / "installer" / "build_linux_release.sh"

_spec = importlib.util.spec_from_file_location("kaona_install_update", HELPER_PATH)
helper = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(helper)


# --- Ed25519 signing with a throwaway key (RFC 8032 5.1.6), only for these tests ------------

def _encode_point(point) -> bytes:
    x, y, z, _ = point
    zi = pow(z, us._P - 2, us._P)
    x, y = x * zi % us._P, y * zi % us._P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")


def _sign(seed: bytes, message: bytes):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    public = _encode_point(us._scalar_mult(a, us._G))
    r = int.from_bytes(hashlib.sha512(h[32:] + message).digest(), "little") % us._L
    big_r = _encode_point(us._scalar_mult(r, us._G))
    k = int.from_bytes(hashlib.sha512(big_r + public + message).digest(), "little") % us._L
    s = (r + k * a) % us._L
    return public.hex(), (big_r + s.to_bytes(32, "little")).hex()


SEED = bytes(range(32))
TEST_PUBLIC_HEX, _ = _sign(SEED, b"")
DEB_BODY = b"!<arch>\ndebian-binary   kaona-speech 2.5.0 (test)"
VERSION = "2.5.0"
DEB_SHA = hashlib.sha256(DEB_BODY).hexdigest()
SIGNATURE = _sign(SEED, us.signed_message(VERSION, DEB_SHA))[1]
SIGNATURE_V3 = _sign(SEED, us.signed_message_v3("linux-x86_64", VERSION, DEB_SHA))[1]
SIGNATURE_V3_ARM = _sign(SEED, us.signed_message_v3("linux-aarch64", VERSION, DEB_SHA))[1]


def _sig_module(min_version=None):
    """The real v2/v3 rule (update_signature.verify_update_signatures), with the throwaway key."""
    return types.SimpleNamespace(
        verify_update_signatures=lambda plat, v, sha, v3, v2: us.verify_update_signatures(
            plat, v, sha, v3, v2, public_key_hex=TEST_PUBLIC_HEX, min_version=min_version
        )
    )


SIG_MODULE = _sig_module()


class FakeDpkg:
    """Answers dpkg-deb -f / dpkg --print-architecture / dpkg-query / --compare-versions / -i."""

    def __init__(self, package="kaona-speech", version=VERSION, arch="amd64", installed="2.4.9", newer=True, on_fields=None):
        self.fields = {"Package": package, "Version": version, "Architecture": arch}
        self.arch, self.installed, self.newer = "amd64", installed, newer
        self.on_fields = on_fields
        self.calls = []
        self.installed_bytes = None

    def __call__(self, cmd):
        cmd = list(cmd)
        self.calls.append(cmd)
        if cmd[0] == helper.DPKG_DEB and cmd[1] == "-f":
            if self.on_fields:
                self.on_fields()
            return 0, "".join(f"{k}: {v}\n" for k, v in self.fields.items())
        if cmd[1:] == ["--print-architecture"]:
            return 0, self.arch + "\n"
        if cmd[0] == helper.DPKG_QUERY:
            return (0, self.installed) if self.installed else (1, "")
        if cmd[1] == "--compare-versions":
            return (0, "") if self.newer else (1, "")
        if cmd[1] == "-i":
            self.installed_bytes = Path(cmd[2]).read_bytes()
            return 0, ""
        raise AssertionError(f"unexpected command {cmd}")

    @property
    def ran_install(self):
        return any(c[1] == "-i" for c in self.calls)


class HelperTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.deb = self.tmp / "user-updates" / "KaonaSpeech-Setup-2.5.0.deb"
        self.deb.parent.mkdir()
        self.deb.write_bytes(DEB_BODY)
        self.work = self.tmp / "var-lib-kaona-speech"

    def tearDown(self):
        self._tmp.cleanup()

    def _install(self, dpkg, deb=None, signature=SIGNATURE, version=VERSION, fmt="v2", sig_module=SIG_MODULE):
        helper.install(
            str(deb or self.deb), signature, version, fmt, run=dpkg, signature_module=sig_module,
            work_parent=str(self.work), check_owner=False,
        )

    def test_signed_package_is_installed_from_a_private_copy(self):
        dpkg = FakeDpkg()
        self._install(dpkg)
        install_cmd = [c for c in dpkg.calls if c[1] == "-i"][0]
        copy = Path(install_cmd[2])
        self.assertNotEqual(copy.resolve(), self.deb.resolve())
        self.assertEqual(copy.parent.parent.resolve(), self.work.resolve())
        self.assertEqual(dpkg.installed_bytes, DEB_BODY)
        self.assertEqual(list(self.work.iterdir()), [], "the copy and its folder are removed")
        if os.name == "posix":
            self.assertEqual(self.work.stat().st_mode & 0o077, 0)

    def test_v3_signature_for_this_platform_is_installed(self):
        dpkg = FakeDpkg()
        self._install(dpkg, signature=SIGNATURE_V3, fmt="v3")
        self.assertEqual(dpkg.installed_bytes, DEB_BODY)

    def test_v3_signature_of_another_platform_is_refused(self):
        # Signed for linux-aarch64, this machine is amd64 (read from dpkg, not from the caller).
        dpkg = FakeDpkg()
        with self.assertRaises(helper.Refused):
            self._install(dpkg, signature=SIGNATURE_V3_ARM, fmt="v3")
        self.assertFalse(dpkg.ran_install)

    def test_signature_format_must_match_the_signature(self):
        for sig, fmt in ((SIGNATURE_V3, "v2"), (SIGNATURE, "v3"), (SIGNATURE, "v1"), (SIGNATURE, "")):
            dpkg = FakeDpkg()
            with self.assertRaises(helper.Refused, msg=fmt):
                self._install(dpkg, signature=sig, fmt=fmt)
            self.assertFalse(dpkg.ran_install)

    def test_v2_refused_once_v3_is_required(self):
        dpkg = FakeDpkg()
        with self.assertRaises(helper.Refused):
            self._install(dpkg, sig_module=_sig_module(min_version=3))
        self.assertFalse(dpkg.ran_install)
        self._install(FakeDpkg(), signature=SIGNATURE_V3, fmt="v3", sig_module=_sig_module(min_version=3))

    def test_unsupported_machine_architecture_is_refused(self):
        dpkg = FakeDpkg()
        dpkg.arch = "i386"
        with self.assertRaises(helper.Refused):
            self._install(dpkg)
        self.assertFalse(dpkg.ran_install)

    def test_file_swapped_after_the_copy_is_not_what_dpkg_reads(self):
        # The attacker replaces the user's file while the helper checks the control fields.
        dpkg = FakeDpkg(on_fields=lambda: self.deb.write_bytes(b"evil postinst"))
        self._install(dpkg)
        self.assertEqual(dpkg.installed_bytes, DEB_BODY)

    def test_changed_file_is_refused(self):
        self.deb.write_bytes(DEB_BODY + b"tampered")
        dpkg = FakeDpkg()
        with self.assertRaises(helper.Refused):
            self._install(dpkg)
        self.assertFalse(dpkg.ran_install)
        self.assertEqual(list(self.work.iterdir()), [])

    def test_wrong_signature_is_refused(self):
        bad = SIGNATURE[:10] + ("0" if SIGNATURE[10] != "0" else "1") + SIGNATURE[11:]
        for sig in (bad, "ab" * 64, "", "zz" * 64, SIGNATURE[:-2]):
            dpkg = FakeDpkg()
            with self.assertRaises(helper.Refused, msg=sig):
                self._install(dpkg, signature=sig)
            self.assertFalse(dpkg.ran_install)

    def test_signature_of_another_version_is_refused(self):
        dpkg = FakeDpkg(version="2.5.1")
        with self.assertRaises(helper.Refused):
            self._install(dpkg, version="2.5.1")
        self.assertFalse(dpkg.ran_install)

    def test_version_not_newer_is_refused(self):
        dpkg = FakeDpkg(newer=False)
        with self.assertRaises(helper.Refused):
            self._install(dpkg)
        self.assertFalse(dpkg.ran_install)
        self.assertIn([helper.DPKG, "--compare-versions", VERSION, "gt", "2.4.9"], dpkg.calls)

    def test_unknown_installed_version_is_refused(self):
        dpkg = FakeDpkg(installed="")
        with self.assertRaises(helper.Refused):
            self._install(dpkg)
        self.assertFalse(dpkg.ran_install)

    def test_other_package_version_or_architecture_is_refused(self):
        for dpkg in (FakeDpkg(package="evil"), FakeDpkg(version="2.5.0-evil"), FakeDpkg(arch="arm64")):
            with self.assertRaises(helper.Refused):
                self._install(dpkg)
            self.assertFalse(dpkg.ran_install)

    def test_symlink_is_refused(self):
        link = self.deb.parent / "link.deb"
        try:
            os.symlink(self.deb, link)
        except (OSError, NotImplementedError):
            self.skipTest("symlinks not available here (Windows without developer mode)")
        dpkg = FakeDpkg()
        with self.assertRaises(helper.Refused):
            self._install(dpkg, deb=link)
        self.assertFalse(dpkg.ran_install)

    @unittest.skipUnless(hasattr(os, "mkfifo"), "POSIX only")
    def test_fifo_is_refused_without_hanging(self):
        fifo = self.deb.parent / "fifo.deb"
        os.mkfifo(fifo)
        with self.assertRaises(helper.Refused):
            self._install(FakeDpkg(), deb=fifo)

    def test_relative_or_non_deb_path_is_refused(self):
        for path in ("KaonaSpeech-Setup-2.5.0.deb", str(self.deb) + ".sh"):
            with self.assertRaises(helper.Refused):
                self._install(FakeDpkg(), deb=path)

    def test_malformed_version_is_refused(self):
        with self.assertRaises(helper.Refused):
            self._install(FakeDpkg(), version="2.5.0; rm -rf /")

    @unittest.skipUnless(os.name == "posix" and hasattr(os, "geteuid") and os.geteuid() != 0, "POSIX, not root")
    def test_code_and_work_folder_owned_by_the_user_are_refused(self):
        sig_file = self.tmp / "update_signature.py"
        sig_file.write_text("def verify_update_signature(*a):\n    return True\n")
        with self.assertRaises(helper.Refused):
            helper.load_signature_module(str(sig_file))
        with self.assertRaises(helper.Refused):
            helper.make_work_dir(str(self.work))

    @unittest.skipUnless(hasattr(os, "geteuid"), "POSIX only")
    def test_main_refuses_without_root_or_with_bad_arguments(self):
        self.assertEqual(helper.main([]), 2)
        if os.geteuid() != 0:
            self.assertEqual(helper.main([str(self.deb), SIGNATURE, VERSION]), 2)

    def test_dpkg_failure_is_reported(self):
        dpkg = FakeDpkg()
        original = dpkg.__call__

        def failing(cmd):
            res = original(cmd)
            return (1, "") if list(cmd)[1] == "-i" else res

        with self.assertRaises(helper.Refused):
            self._install(failing)


class HelperIsSelfContainedTests(unittest.TestCase):
    def test_standard_library_only_and_isolated_shebang(self):
        text = HELPER_PATH.read_text(encoding="utf-8")
        self.assertTrue(text.startswith("#!/usr/bin/python3 -I\n"), "LF line endings and isolated mode")
        imported = set(re.findall(r"^(?:from|import) ([A-Za-z_][A-Za-z0-9_]*)", text, re.M))
        stdlib = getattr(sys, "stdlib_module_names", None)
        if stdlib:
            self.assertEqual(sorted(imported - set(stdlib)), [])
        sig_text = (ROOT / "engine" / "update_signature.py").read_text(encoding="utf-8")
        sig_imports = set(re.findall(r"^(?:from|import) ([A-Za-z_][A-Za-z0-9_]*)", sig_text, re.M))
        if stdlib:
            self.assertEqual(sorted(sig_imports - set(stdlib) - {"__future__"}), [],
                             "the root helper loads update_signature.py with the system python3")

    def test_helper_loads_signature_code_only_from_its_own_folder(self):
        self.assertEqual(helper.SIGNATURE_MODULE, "/usr/lib/kaona-speech/update_signature.py")
        self.assertEqual(helper.WORK_PARENT, "/var/lib/kaona-speech")
        for tool in (helper.DPKG, helper.DPKG_DEB, helper.DPKG_QUERY):
            self.assertTrue(tool.startswith("/usr/bin/"), tool)

    def test_package_ships_helper_and_polkit_action(self):
        script = BUILD_SCRIPT.read_text(encoding="utf-8")
        self.assertIn('install -m 0755 "$ROOT/installer/linux/install-update.py" "$PKG_ROOT/usr/lib/kaona-speech/install-update"', script)
        self.assertIn('"$ROOT/engine/update_signature.py" "$PKG_ROOT/usr/lib/kaona-speech/update_signature.py"', script)
        self.assertIn("usr/share/polkit-1/actions/fr.lucasmoreau.kaonaspeech.policy", script)
        self.assertIn("python3", re.search(r"^Depends: .*$", script, re.M).group(0))
        policy = POLICY_PATH.read_text(encoding="utf-8")
        self.assertIn(f'<annotate key="org.freedesktop.policykit.exec.path">{upd.LINUX_INSTALL_HELPER}</annotate>', policy)
        self.assertNotIn("auth_admin_keep", policy)
        self.assertNotIn("<allow_active>yes", policy)


class UpdaterLaunchTests(unittest.TestCase):
    def _ready(self, tmp: Path, body=DEB_BODY, signature=SIGNATURE):
        up = upd.SignedOTAUpdater("2.4.9")
        deb = tmp / "KaonaSpeech-Setup-2.5.0.deb"
        deb.write_bytes(body)
        up.download_state.update({
            "status": "ready", "installer_path": str(deb), "sha256": hashlib.sha256(DEB_BODY).hexdigest(),
            "version": VERSION, "publisher_signature": signature, "publisher_signature_format": "v2",
        })
        return up, deb

    def _launch(self, tmp, up, helper_present=True, pkexec=True):
        fake_helper = tmp / "install-update"
        if helper_present:
            fake_helper.write_text("#!/bin/sh\n")
            fake_helper.chmod(0o755)
        with mock.patch.object(upd, "UPDATES_DIR", tmp), \
                mock.patch.object(upd, "is_windows_store", return_value=False), \
                mock.patch.object(upd.sys, "platform", "linux"), \
                mock.patch.object(upd, "LINUX_INSTALL_HELPER", str(fake_helper)), \
                mock.patch("shutil.which", side_effect=lambda n: "/usr/bin/pkexec" if (pkexec and n == "pkexec") else None), \
                mock.patch.object(upd.os, "access", return_value=True), \
                mock.patch.object(upd.subprocess, "Popen") as popen:
            res = up.launch_verified_installer()
        return res, popen, fake_helper

    def test_pkexec_starts_only_the_helper_with_signature_and_version(self):
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            up, deb = self._ready(tmp)
            res, popen, fake_helper = self._launch(tmp, up)
            self.assertTrue(res["ok"], res)
            self.assertEqual(popen.call_args[0][0], ["pkexec", str(fake_helper), str(deb.resolve()), SIGNATURE, VERSION, "v2"])
            self.assertNotIn("dpkg", popen.call_args[0][0])

    def test_file_changed_since_download_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            up, _ = self._ready(tmp, body=b"swapped")
            res, popen, _ = self._launch(tmp, up)
            self.assertFalse(res["ok"])
            popen.assert_not_called()

    def test_without_helper_or_pkexec_nothing_is_installed(self):
        for kwargs in ({"helper_present": False}, {"pkexec": False}):
            with tempfile.TemporaryDirectory() as d:
                tmp = Path(d)
                up, deb = self._ready(tmp)
                res, popen, _ = self._launch(tmp, up, **kwargs)
                self.assertTrue(res.get("manual"), res)
                self.assertEqual(popen.call_args[0][0], ["xdg-open", str(deb.resolve().parent)])

    def test_without_publisher_signature_nothing_is_installed(self):
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            up, _ = self._ready(tmp, signature=None)
            res, popen, _ = self._launch(tmp, up)
            self.assertTrue(res.get("manual"), res)
            self.assertEqual(popen.call_args[0][0][0], "xdg-open")

    def test_linux_os_signature_is_not_reported_as_checked(self):
        with mock.patch.object(upd.sys, "platform", "linux"):
            info = upd.verify_os_code_signature(Path("x.deb"))
        self.assertFalse(info["checked"])
        self.assertNotIn("Digest Verified", info["status"])

    def test_download_keeps_the_v3_signature_and_its_format(self):
        res = self._download({".v3.sig": SIGNATURE_V3, ".sig": SIGNATURE})
        self.assertTrue(res["ok"], res)
        self.assertEqual((res["publisher_signature"], res["publisher_signature_format"]), (SIGNATURE_V3, "v3"))

    def test_download_keeps_the_publisher_signature_for_the_helper(self):
        res = self._download({".sig": SIGNATURE})
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["publisher_signature"], SIGNATURE)
        self.assertEqual(res["publisher_signature_format"], "v2")
        self.assertEqual(res["version"], VERSION)

    def _download(self, sigs):
        import asyncio

        from engine.tests.test_update_signature import GOOD_URL, _Client

        url = GOOD_URL.replace(".exe", ".deb")
        body = DEB_BODY
        files = {url: body, **{url + suffix: sig.encode() for suffix, sig in sigs.items()}}
        manifest = {"update_available": True, "download_url": url, "latest_version": VERSION,
                    "sha256": hashlib.sha256(body).hexdigest(), "size_mb": 0}
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(upd, "UPDATES_DIR", Path(tmp)), \
                mock.patch.object(upd.httpx, "AsyncClient", _Client(files, [])), \
                mock.patch.object(upd.SignedOTAUpdater, "_kaona_platform", return_value="linux-x86_64"), \
                mock.patch.object(upd, "verify_update_signature",
                                  side_effect=lambda v, s, t: us.verify_update_signature(v, s, t, public_key_hex=TEST_PUBLIC_HEX)), \
                mock.patch.object(upd, "verify_update_signature_v3",
                                  side_effect=lambda p, v, s, t: us.verify_update_signature_v3(p, v, s, t, public_key_hex=TEST_PUBLIC_HEX)):
            u = upd.SignedOTAUpdater("2.4.9")
            u.last_check = manifest
            return asyncio.run(u.download_update())



def setUpModule():
    _services.start()


def tearDownModule():
    _services.stop()


if __name__ == "__main__":
    unittest.main()
