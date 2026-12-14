"""Le paquet Linux ne doit plus ouvrir le clavier à toute la session."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class TestLinuxInputAccess(unittest.TestCase):
    def test_build_script_installs_no_uaccess_rule(self):
        lines = (ROOT / "installer" / "build_linux_release.sh").read_text(encoding="utf-8").splitlines()
        src = "\n".join(l for l in lines if not l.lstrip().startswith("#"))
        self.assertNotIn("uaccess", src)
        self.assertNotIn("lib/udev/rules.d\"", src)
        self.assertNotIn("> \"$PKG_ROOT/lib/udev", src)

    def test_build_script_has_postrm_reloading_udev(self):
        src = (ROOT / "installer" / "build_linux_release.sh").read_text(encoding="utf-8")
        self.assertIn('"$PKG_ROOT/DEBIAN/postrm" <<\'EOF\'', src)
        self.assertIn("--subsystem-match=misc", src)

    def test_engine_never_suggests_joining_input_group(self):
        for path in (ROOT / "engine" / "linux").glob("*.py"):
            src = path.read_text(encoding="utf-8")
            self.assertIsNone(re.search(r"usermod\s+-a?G\s+input", src), path.name)

    def test_ui_never_suggests_joining_input_group(self):
        for path in (ROOT / "apps" / "desktop" / "src").rglob("*.tsx"):
            src = path.read_text(encoding="utf-8")
            self.assertIsNone(re.search(r"usermod\s+-a?G\s+input", src), path.name)


if __name__ == "__main__":
    unittest.main()
