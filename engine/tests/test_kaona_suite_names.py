"""Fiche 02 : la dictée ne remplace jamais un nom de la suite Kaona par un autre."""

import unittest

from engine.brain.lexicon import lexicon_engine

SUITE = ["Kaona Studio", "Kaona Frame", "Kaona Flow", "Kaona Files", "Kaona Lens", "Kaona Player",
         "Kaona Capture", "Kaona Wheel", "Kaona Clipboard", "Kaona Darkroom", "Kaona Sample", "Kaona Video"]


def fix(text: str) -> str:
    return lexicon_engine.fix_brand_compounds_and_context(text)[0]


class SuiteNamesTests(unittest.TestCase):
    def test_every_suite_name_is_kept(self):
        for name in SUITE:
            self.assertEqual(fix(name), name)
            self.assertEqual(fix(f"ouvre {name} maintenant"), f"ouvre {name} maintenant")

    def test_files_never_becomes_lens_and_back(self):
        self.assertEqual(fix("dans Kaona Files je range le PDF"), "dans Kaona Files je range le PDF")
        self.assertEqual(fix("Kaona Lens et Kaona Files"), "Kaona Lens et Kaona Files")
        self.assertEqual(fix("kaona files"), "Kaona Files")
        self.assertNotIn("Lens", fix("kaona files"))
        self.assertNotIn("Files", fix("kaona lens"))

    def test_wheel_is_not_reel(self):
        self.assertEqual(fix("Kaona Wheel"), "Kaona Wheel")

    def test_misheard_flow_still_snaps(self):
        self.assertEqual(fix("Kaona Flot"), "Kaona Flow")


if __name__ == "__main__":
    unittest.main()
