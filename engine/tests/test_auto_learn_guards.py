"""The dictionary suggestion bubble must not propose words the user did not edit."""
import unittest

from engine.shared.cursor_text import _extract_clean_tokens, _is_valid_correction_pair, _match_tokens_diff
from engine.win32 import injector as inj

SENTENCE = "Bonjour, je voulais savoir si on peut organiser la réunion demain avec Claude Code et Kaona sur le serveur Jellyfin."


def _events(*items):
    return [(i, kind, val) for i, (kind, val) in enumerate(items, start=1)]


class AutoLearnGuardsTests(unittest.TestCase):
    def test_deleting_a_space_between_ordinary_words_is_not_a_dictionary_entry(self):
        self.assertFalse(_is_valid_correction_pair("réunion demain", "réuniondemain"))
        after = _extract_clean_tokens(SENTENCE.replace("réunion demain", "réuniondemain"))
        self.assertIsNone(_match_tokens_diff(_extract_clean_tokens(SENTENCE), after))

    def test_fusing_a_brand_is_still_suggested(self):
        self.assertTrue(_is_valid_correction_pair("Kaona ya", "Kaonaya"))

    def test_mouse_guess_ignores_deleted_space_and_stray_letter(self):
        toks = _extract_clean_tokens(SENTENCE)
        self.assertIsNone(inj._solve_mouse_full_word_edit(toks, _events(("MOUSE_CLICK", ""), ("BS", ""))))
        self.assertIsNone(inj._solve_mouse_full_word_edit(toks, _events(("MOUSE_CLICK", ""), ("CHAR", "e"))))

    def test_mouse_edit_of_a_known_brand_still_works(self):
        toks = _extract_clean_tokens("On utilise Upwind pour le suivi")
        pair = inj._solve_mouse_full_word_edit(toks, _events(("MOUSE_CLICK", ""), ("CHAR", "p")))
        self.assertEqual(pair, ("Upwind", "Uppwind"))


if __name__ == "__main__":
    unittest.main()
