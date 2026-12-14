"""Microsoft Store (MSIX) build of Kaona Flow.

Electron sets KAONA_WINDOWS_STORE=1 for the engine when the app runs from its MSIX package
(process.windowsStore). Then:
- the Store installs updates: no request to kaona-api, no installer download or launch;
- the UIPI administrator bridge (scheduled task + elevation) is not offered;
- no start-up shortcut: Windows Settings > Apps > Startup decides.
"""

import os

STORE_UPDATES_NOTE = "Kaona Flow est mis à jour par le Microsoft Store."


def is_windows_store() -> bool:
    return os.environ.get("KAONA_WINDOWS_STORE") == "1"
