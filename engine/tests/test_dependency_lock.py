"""Le moteur s'installe depuis des fichiers verrouillés, avec empreintes."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLATFORMS = ("engine", "engine/macos", "engine/linux")


def _name(spec: str) -> str:
    return re.split(r"[<>=!~;\[ ]", spec.strip(), 1)[0].lower().replace("_", "-")


def _lock_entries(path: Path):
    """{paquet: bloc de texte} pour chaque paquet du fichier verrouillé."""
    entries, current = {}, None
    for line in path.read_text(encoding="utf-8").splitlines():
        if line and line[0].isalnum():
            current = _name(line)
            entries[current] = line
        elif current and line.strip().startswith("--hash="):
            entries[current] += "\n" + line
    return entries


class DependencyLockTests(unittest.TestCase):
    def test_every_locked_package_is_pinned_and_hashed(self):
        for folder in PLATFORMS:
            lock = ROOT / folder / "requirements.lock.txt"
            self.assertTrue(lock.is_file(), lock)
            entries = _lock_entries(lock)
            self.assertGreater(len(entries), 20, lock)
            for pkg, block in entries.items():
                self.assertRegex(block.splitlines()[0], r"^[A-Za-z0-9._\-\[\],]+==[^ ]+", f"{lock}: {pkg}")
                self.assertIn("--hash=sha256:", block, f"{lock}: {pkg} sans empreinte")

    def test_every_direct_dependency_is_in_the_lock(self):
        for folder in PLATFORMS:
            wanted = [
                _name(line)
                for line in (ROOT / folder / "requirements.txt").read_text(encoding="utf-8").splitlines()
                if line.strip() and not line.lstrip().startswith("#")
            ]
            locked = _lock_entries(ROOT / folder / "requirements.lock.txt")
            missing = [w for w in wanted if w not in locked]
            self.assertEqual(missing, [], f"{folder} : relancer installer/lock_requirements.py")

    def test_app_installs_only_from_the_lock_with_hashes(self):
        main = (ROOT / "apps/desktop/electron/main.cjs").read_text(encoding="utf-8")
        self.assertEqual(main.count('"requirements.lock.txt")'), 3)
        self.assertNotIn('"requirements.txt")', main)
        installs = re.findall(r'\["pip", "install"[^\]]*\]', main)
        self.assertEqual(len(installs), 3)
        for call in installs:
            self.assertIn('"--require-hashes"', call)
            self.assertIn('"--no-config"', call)

    def test_build_scripts_pin_the_same_uv_version(self):
        versions = set()
        for rel, pattern in (
            ("installer/build_win_release.ps1", r'\$UvVersion = "([0-9.]+)"'),
            ("installer/build_linux_release.sh", r'UV_VERSION="([0-9.]+)"'),
            ("apps/macos/build_full_app.sh", r'UV_VERSION="([0-9.]+)"'),
        ):
            text = (ROOT / rel).read_text(encoding="utf-8")
            match = re.search(pattern, text)
            self.assertIsNotNone(match, rel)
            versions.add(match.group(1))
            self.assertNotIn("releases/latest", text, rel)
            self.assertNotIn("install.sh | sh", text, rel)
        self.assertEqual(len(versions), 1, versions)


if __name__ == "__main__":
    unittest.main()
