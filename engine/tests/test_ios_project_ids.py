"""Projet Xcode de Kaona Flow iPhone : chaque objet a son propre identifiant.

Le 04/12, la traduction hors ligne (#17) a repris A1000046 / F1000032, déjà pris par le Privacy
Manifest de l'app (#10). Xcode a gardé un seul des deux : KaonaOfflineTranslation.swift n'était
plus compilé (archive en échec) et le manifeste passait dans les sources au lieu des ressources.
"""

import re
import unittest
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "apps" / "ios"
PBXPROJ = ROOT / "KaonaSpeech.xcodeproj" / "project.pbxproj"
GENERATOR = ROOT / "generate_xcodeproj.py"
DEFINITION = re.compile(r"^\s*([0-9A-F]{8}) /\* (.+?) \*/ = \{isa = (\w+);", re.M)


class XcodeProjectIdsTests(unittest.TestCase):
    def _definitions(self, text):
        return DEFINITION.findall(text)

    def test_each_object_defined_once(self):
        for path in (PBXPROJ, GENERATOR):
            ids = Counter(i for i, _, _ in self._definitions(path.read_text(encoding="utf-8")))
            dupes = sorted(i for i, n in ids.items() if n > 1)
            self.assertEqual(dupes, [], f"{path.name} : identifiants en double {dupes}")

    def test_privacy_manifests_are_resources_not_sources(self):
        text = PBXPROJ.read_text(encoding="utf-8")
        for target in ("App", "Keyboard", "Widgets", "Share"):
            self.assertIn(f"PrivacyInfo.xcprivacy in Resources ({target})", text)
        self.assertNotIn("PrivacyInfo.xcprivacy in Sources", text)

    def test_offline_translation_is_compiled(self):
        text = PBXPROJ.read_text(encoding="utf-8")
        self.assertIn("KaonaOfflineTranslation.swift in Sources (App)", text)
        build_files = {name: i for i, name, isa in self._definitions(text) if isa == "PBXBuildFile"}
        bf = build_files["KaonaOfflineTranslation.swift in Sources (App)"]
        # Listed in the app's Sources phase under its own id, not shadowed by another object.
        self.assertRegex(text, rf"\n\s+{bf} /\* KaonaOfflineTranslation\.swift in Sources \(App\) \*/,")
        self.assertEqual(sum(1 for i, _, _ in self._definitions(text) if i == bf), 1)


if __name__ == "__main__":
    unittest.main()
