"""Textes des App Intents de Kaona Flow iPhone : jamais « Apple » ni « Siri ».

Le 04/12, App Store Connect a refusé le build 44 (ITMS-90626) : la description d'un App Intent
contenait « via Apple Vision OCR ». Apple refuse ces deux mots dans les titres, descriptions,
paramètres et raccourcis des App Intents.
"""

import re
import unittest
from pathlib import Path

IOS = Path(__file__).resolve().parents[2] / "apps" / "ios"
FORBIDDEN = re.compile(r"\b(apple|siri)\b", re.I)
# Metadata the App Intents compiler extracts: descriptions, titles, parameters, shortcut titles,
# display representations.
METADATA = re.compile(
    r"(IntentDescription\(|static var title\b|shortTitle:|@Parameter\(|DisplayRepresentation\(|"
    r"TypeDisplayRepresentation\(|\btitle:\s*\"|\bdescription:\s*\")"
)
LITERAL = re.compile(r'"((?:[^"\\]|\\.)*)"')


class AppIntentTextTests(unittest.TestCase):
    def test_no_apple_or_siri_in_app_intent_text(self):
        hits = []
        for path in sorted(IOS.rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            if "AppIntent" not in text and "AppEnum" not in text and "AppEntity" not in text:
                continue
            for n, line in enumerate(text.splitlines(), 1):
                if line.lstrip().startswith("//") or not METADATA.search(line):
                    continue
                for lit in LITERAL.findall(line):
                    if FORBIDDEN.search(lit):
                        hits.append(f"{path.relative_to(IOS)}:{n}: {lit[:80]}")
        self.assertEqual(hits, [], "\n".join(hits))


if __name__ == "__main__":
    unittest.main()
