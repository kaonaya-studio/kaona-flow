"""GPU shared with another heavy job (a local LLM): dictation falls back to the CPU model instead of waiting minutes."""
import time
import unittest
from unittest import mock

import numpy as np

from engine.brain import asr_whisper as aw


def _engine_on_cuda():
    eng = aw.LocalWhisperEngine()
    eng._model = object()
    eng._device_used = "CUDA GPU"
    return eng


class _FakeCpu:
    def __init__(self, text="texte cpu", fail=False):
        self.text, self.fail, self.calls = text, fail, 0

    def _transcribe_impl(self, audio, **kw):
        self.calls += 1
        if self.fail:
            raise RuntimeError("no cpu model")
        return self.text, 1234


AUDIO = np.zeros(16000, dtype=np.float32)  # 1 s: deadline max(0.2, 0.6) = 0.6 s in the tests


class GpuBusyFallbackTest(unittest.TestCase):
    def test_deadline_is_generous(self):
        self.assertEqual(aw.LocalWhisperEngine.gpu_deadline_sec(2.0), aw.GPU_MIN_DEADLINE_SEC)
        self.assertGreater(aw.LocalWhisperEngine.gpu_deadline_sec(60.0), 30.0)

    def test_fast_gpu_answers_and_cpu_is_not_used(self):
        eng = _engine_on_cuda()
        cpu = _FakeCpu()
        eng._get_cpu_engine = lambda: cpu
        with mock.patch.object(eng, "_transcribe_impl", return_value=("texte gpu", 200)):
            self.assertEqual(eng.transcribe(AUDIO, []), ("texte gpu", 200))
        self.assertEqual(cpu.calls, 0)
        self.assertEqual(eng._gpu_busy_events, 0)

    def test_busy_gpu_hands_over_to_cpu_then_stays_on_cpu(self):
        eng = _engine_on_cuda()
        cpu = _FakeCpu()
        eng._get_cpu_engine = lambda: cpu
        with mock.patch.object(aw, "GPU_MIN_DEADLINE_SEC", 0.2), \
                mock.patch.object(eng, "_transcribe_impl", side_effect=lambda *a, **k: (time.sleep(1.0), ("gpu lent", 1000))[1]):
            self.assertEqual(eng.transcribe(AUDIO, []), ("texte cpu", 1234))
            self.assertEqual(eng._gpu_busy_events, 1)
            self.assertTrue(eng.get_status()["gpu_busy_fallback"])
            # the next dictations go straight to the CPU model during the cooldown
            t0 = time.time()
            self.assertEqual(eng.transcribe(AUDIO, [])[0], "texte cpu")
            self.assertLess(time.time() - t0, 0.5)
        self.assertEqual(cpu.calls, 2)

    def test_no_cpu_model_keeps_waiting_for_the_gpu(self):
        eng = _engine_on_cuda()
        eng._get_cpu_engine = lambda: _FakeCpu(fail=True)
        with mock.patch.object(aw, "GPU_MIN_DEADLINE_SEC", 0.2), \
                mock.patch.object(eng, "_transcribe_impl", side_effect=lambda *a, **k: (time.sleep(1.0), ("gpu lent", 600))[1]):
            self.assertEqual(eng.transcribe(AUDIO, []), ("gpu lent", 600))
        self.assertEqual(eng._gpu_busy_events, 0)

    def test_gpu_error_is_raised_to_the_caller(self):
        eng = _engine_on_cuda()
        with mock.patch.object(eng, "_transcribe_impl", side_effect=RuntimeError("CUDA out of memory")):
            with self.assertRaises(RuntimeError):
                eng.transcribe(AUDIO, [])

    def test_cpu_only_engine_and_previews_are_untouched(self):
        eng = aw.LocalWhisperEngine(force_cpu=True)
        with mock.patch.object(eng, "_transcribe_impl", return_value=("ok", 5)) as impl:
            self.assertEqual(eng.transcribe(AUDIO, []), ("ok", 5))
            impl.assert_called_once()
        gpu = _engine_on_cuda()
        with mock.patch.object(gpu, "_transcribe_impl", return_value=("apercu", 5)):
            self.assertEqual(gpu.transcribe(AUDIO, [], fast_preview=True), ("apercu", 5))


if __name__ == "__main__":
    unittest.main()
