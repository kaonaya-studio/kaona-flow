"""Engine tests. On Linux, the Windows modules are stubbed first, as engine/linux/run.py does
before the engine imports anything: shared code such as engine/linux/hotkeys.py reaches
engine/win32/*, which calls ctypes.windll at import. (.github/workflows/linux-deb.yml)"""
import sys

if sys.platform.startswith("linux"):
    from engine.linux.run import _stub_windows_modules

    _stub_windows_modules()
