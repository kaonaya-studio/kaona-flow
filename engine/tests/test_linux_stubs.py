"""Linux: the Windows stubs of engine/linux/run.py must not break the standard library.

The `winreg` stub made mimetypes believe it ran on Windows: its first guess_type() tried to read
the registry and raised TypeError (found by .github/workflows/linux-deb.yml). Linux only: on
Windows the stubs would replace the real modules.
"""
import mimetypes
import sys
import unittest


@unittest.skipUnless(sys.platform.startswith("linux"), "the stubs are only installed on Linux")
class LinuxStubsTests(unittest.TestCase):
    def test_mimetypes_ignores_the_winreg_stub(self):
        from engine.linux.run import _stub_windows_modules

        _stub_windows_modules()
        self.assertIn("winreg", sys.modules)
        self.assertIsNone(mimetypes._winreg)
        db = mimetypes.MimeTypes()
        db.read_windows_registry()  # returns at once instead of raising
        mimetypes.inited = False
        self.assertEqual(mimetypes.guess_type("clip.png")[0], "image/png")


if __name__ == "__main__":
    unittest.main()
