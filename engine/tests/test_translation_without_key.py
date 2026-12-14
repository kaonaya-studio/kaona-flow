"""Translation without a key: no fallback to an undocumented translation service. With neither the
user's key nor Ollama, the text stays as dictated and the label says why. Without network."""

import unittest
from pathlib import Path
from unittest import mock

from engine.brain import llm_polish, subtitle_studio

SOURCE = Path(llm_polish.__file__).read_text(encoding="utf-8")
MAIN = (Path(llm_polish.__file__).resolve().parents[1] / "main.py").read_text(encoding="utf-8")


class TranslationWithoutKeyTests(unittest.TestCase):
    def setUp(self):
        self.engine = llm_polish.LLMPolishEngine()
        self.engine._client = mock.MagicMock()
        self.engine._client.get.side_effect = AssertionError("no request without a key")
        self.engine._client.post.side_effect = AssertionError("no request without a key")

    def test_no_engine_keeps_the_text_and_says_why(self):
        with mock.patch.object(self.engine, "generate_structured_text", return_value=("", "", "", 0)):
            out, prov, model, ms = self.engine.translate_text("Bonjour à tous", "en", {}, {})
        self.assertEqual(out, "Bonjour à tous")
        self.assertEqual(prov, "Local")
        self.assertEqual(model, llm_polish.TRANSLATION_UNAVAILABLE)
        self.assertIn("clé", model)
        self.assertIsInstance(ms, int)
        self.engine._client.get.assert_not_called()

    def test_strict_local_still_passes_through(self):
        with mock.patch.object(self.engine, "generate_structured_text", return_value=("", "", "", 0)):
            out, prov, model, _ = self.engine.translate_text("Bonjour", "en", {"strict_local_only": True}, {})
        self.assertEqual((out, prov, model), ("Bonjour", "Local Strict", llm_polish.TRANSLATION_STRICT_LOCAL))
        self.assertTrue(llm_polish.is_untranslated(model))
        self.assertEqual(str(llm_polish.TranslationUnavailable(model)),
                         "Pas de traduction : mode 100 % Local actif et Ollama n'a pas répondu.")

    def test_with_a_configured_engine_its_answer_is_used(self):
        with mock.patch.object(self.engine, "generate_structured_text", return_value=("Hello everyone", "Gemini", "m", 12)):
            self.assertEqual(self.engine.translate_text("Bonjour à tous", "en", {}, {"gemini": "k"})[:2], ("Hello everyone", "Gemini"))

    def test_a_configured_engine_that_does_not_answer_is_not_told_to_add_a_key(self):
        with mock.patch.object(self.engine, "generate_structured_text", return_value=("", "", "", 0)):
            out, _, model, _ = self.engine.translate_text("Bonjour", "en", {}, {"gemini": "cle-de-test"})
        self.assertEqual((out, model), ("Bonjour", llm_polish.TRANSLATION_FAILED))
        self.assertTrue(llm_polish.is_untranslated(model))
        self.assertFalse(llm_polish.is_untranslated("gemini-flash"))

    def test_ollama_chosen_but_stopped_is_not_told_to_add_ollama(self):
        with mock.patch.object(self.engine, "generate_structured_text", return_value=("", "", "", 0)):
            out, _, model, _ = self.engine.translate_text("Bonjour", "en", {"llm_provider": "ollama"}, {})
        self.assertEqual((out, model), ("Bonjour", llm_polish.TRANSLATION_OLLAMA_DOWN))
        self.assertNotIn("ajoute une clé API ou Ollama", model)
        self.assertIn("Ollama n'a pas répondu", model)

    def test_every_untranslated_label_is_recognised(self):
        # A label is_untranslated does not know would have the source stored as its own translation again.
        labels = [v for k, v in vars(llm_polish).items() if k.startswith("TRANSLATION_") and isinstance(v, str)]
        self.assertGreaterEqual(len(labels), 4)
        for label in labels:
            self.assertTrue(llm_polish.is_untranslated(label), label)

    def test_subtitles_lines_left_untranslated_are_counted(self):
        cues = [
            {"text": "Bonjour", "translated_text": "Hello", "translated_lang": "en"},
            {"text": "Salut"},
            {"text": "Monde", "translated_text": "Mundo", "translated_lang": "es"},
            {"text": "   "},
            {"text": "Merci", "translated_text": "", "translated_lang": "en"},
        ]
        self.assertEqual(subtitle_studio.count_untranslated_cues(cues, "EN"), 3)
        self.assertEqual(subtitle_studio.count_untranslated_cues(cues, "off"), 0)
        self.assertEqual(subtitle_studio.count_untranslated_cues([], "en"), 0)

    def test_subtitles_route_reports_the_untranslated_lines(self):
        route = MAIN[MAIN.index('@app.post("/api/subtitles/translate")'):MAIN.index("class SubtitleDubInput")]
        self.assertIn('"untranslated": count_untranslated_cues(translated_cues, payload.target_lang)', route)

    def test_the_message_is_a_plain_sentence(self):
        self.assertEqual(str(llm_polish.TranslationUnavailable(llm_polish.TRANSLATION_UNAVAILABLE)),
                         "Pas de traduction : ajoute une clé API ou Ollama.")

    def test_subtitles_without_an_engine_say_so_instead_of_copying_the_cues(self):
        llm = mock.MagicMock()
        llm.generate_structured_text.return_value = ("", "", "", 0)
        llm.translate_text.side_effect = lambda text, **k: (text, "Local", llm_polish.TRANSLATION_UNAVAILABLE, 0)
        cues = [{"index": 1, "start": 0.0, "end": 1.0, "text": "Bonjour"}]
        with self.assertRaises(llm_polish.TranslationUnavailable) as err:
            subtitle_studio.translate_subtitle_cues(cues, "en", llm, {}, {})
        self.assertIn("clé API", str(err.exception))
        llm.translate_text.side_effect = lambda text, **k: ("Hello", "Gemini", "m", 3)
        out = subtitle_studio.translate_subtitle_cues(cues, "en", llm, {}, {})
        self.assertEqual(out[0]["translated_text"], "Hello")

    def test_subtitles_a_blip_after_a_success_keeps_what_was_translated(self):
        llm = mock.MagicMock()
        llm.generate_structured_text.return_value = ("", "", "", 0)
        answers = iter([("Hello", "Gemini", "m", 3), ("Salut", "Local", llm_polish.TRANSLATION_FAILED, 0), ("World", "Gemini", "m", 3)])
        llm.translate_text.side_effect = lambda text, **k: next(answers)
        cues = [{"index": i, "start": float(i), "end": i + 1.0, "text": t} for i, t in enumerate(["Bonjour", "Salut", "Monde"], 1)]
        out = subtitle_studio.translate_subtitle_cues(cues, "en", llm, {}, {})
        self.assertEqual([c.get("translated_text") for c in out], ["Hello", None, "World"])
        self.assertEqual(subtitle_studio.count_untranslated_cues(out, "en"), 1, "the skipped line is reported")

    def test_the_engine_never_stores_the_source_as_its_translation(self):
        # engine/main.py is too heavy to import here: its callers are checked in the source.
        conf = MAIN[MAIN.index("def translate_conference"):MAIN.index("def transform_prompt_architect")]
        self.assertIn("is_untranslated(tr_mod)", conf)
        self.assertIn("raise TranslationUnavailable(untranslated_why)", conf)
        self.assertIn("if untranslated_why and not translated_now:", conf)
        self.assertIn("not is_untranslated(sum_mod)", conf)
        self.assertIn("@app.exception_handler(TranslationUnavailable)", MAIN)
        self.assertIn("if is_untranslated(tr_mod):", MAIN[MAIN.index("Step 2b"):MAIN.index("Step 2b") + 1500])

    def test_no_undocumented_translation_endpoint_is_left(self):
        for needle in ("translate.googleapis.com", "translate_a/single", '"gtx"', "mymemory"):
            self.assertNotIn(needle, SOURCE)


if __name__ == "__main__":
    unittest.main()
