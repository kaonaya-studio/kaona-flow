"""Interrupted-dictation recovery while a transcription is slow (GPU busy): no duplicate Whisper run,
no "interrupted" banner for a dictation still being transcribed, and a real error is not a "silent recording"."""
import unittest
from pathlib import Path

from engine.recovery_guard import INFLIGHT_MESSAGE, RETRIEVING_MESSAGE, RecoveryTracker

MAIN = Path(__file__).resolve().parents[1] / "main.py"


class RecoveryTrackerTest(unittest.TestCase):
    def test_inflight_entry_is_hidden_and_cannot_be_retrieved(self):
        t = RecoveryTracker()
        t.start("a")
        recs = [{"id": "a"}, {"id": "b"}]
        self.assertEqual([r["id"] for r in t.offered(recs, 5)], ["b"])
        self.assertEqual(t.begin_retrieve("a"), INFLIGHT_MESSAGE)
        t.finish("a")
        self.assertEqual([r["id"] for r in t.offered(recs, 5)], ["a", "b"])
        self.assertIsNone(t.begin_retrieve("a"))

    def test_second_retrieval_of_the_same_entry_is_refused(self):
        t = RecoveryTracker()
        self.assertIsNone(t.begin_retrieve("x"))
        self.assertEqual(t.begin_retrieve("x"), RETRIEVING_MESSAGE)
        t.end_retrieve("x")
        self.assertIsNone(t.begin_retrieve("x"))

    def test_offered_respects_the_limit(self):
        t = RecoveryTracker()
        self.assertEqual(len(t.offered([{"id": str(i)} for i in range(10)], 3)), 3)


class WiringTest(unittest.TestCase):
    """engine/main.py is too heavy to import in a test: check the wiring in its source."""

    @classmethod
    def setUpClass(cls):
        cls.src = MAIN.read_text(encoding="utf-8")

    def test_pipeline_registers_and_releases_the_entry(self):
        self.assertIn('self.recovery.start(pending_rec["id"])', self.src)
        self.assertIn('self.recovery.finish(pending_rec["id"])', self.src)

    def test_lists_and_retrieval_use_the_tracker(self):
        self.assertIn("coordinator.list_offered_recoverable_dictations(limit=limit)", self.src)
        self.assertIn("self.recovery.begin_retrieve(rec[\"id\"])", self.src)

    def test_a_failed_transcription_keeps_the_entry(self):
        i = self.src.index("asr_error = err")
        j = self.src.index("Enregistrement silencieux", i)
        k = self.src.index("Transcription impossible pour l'instant", i)
        self.assertLess(k, j, "the transcription error must be raised before the silent-recording cleanup")

    def test_call_detection_uses_pointer_sized_window_handles(self):
        self.assertIn("u32.IsWindowVisible.argtypes = [ctypes.c_void_p]", self.src)


if __name__ == "__main__":
    unittest.main()
