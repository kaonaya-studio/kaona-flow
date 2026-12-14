"""Windows installer hygiene, checked in the sources.

R1 no start with Windows by default, R2 nothing launched by a silent install and "Launch" unticked
on a first install, R3 no LAN traffic (Kaona Clipboard hub, UDP 53318) until the user turns it on,
R4 no process-injection API in what ships.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


class InstallerHygieneTests(unittest.TestCase):
    def test_r1_no_autostart_by_default(self):
        nsi = read("installer/kaona-speech.nsi")
        self.assertNotRegex(nsi, r"CurrentVersion\\Run")
        self.assertNotIn("$SMSTARTUP", nsi)
        self.assertRegex(read("engine/storage/db.py"), r'"open_at_login": False,')

    def test_r2_launch_unticked_on_first_install(self):
        nsi = read("installer/kaona-speech.nsi")
        finish = nsi.index("!insertmacro MUI_PAGE_FINISH")
        self.assertIn("!define MUI_PAGE_CUSTOMFUNCTION_SHOW FinishShow", nsi[:finish])
        self.assertIn('ReadRegStr $IsUpdate HKCU "Software\\KaonaSpeech" "InstallDir"', nsi)
        body = nsi[nsi.index("Function FinishShow"):]
        body = body[: body.index("FunctionEnd")]
        self.assertIn('StrCmp $IsUpdate ""', body)
        self.assertIn("SendMessage $mui.FinishPage.Run 0x00F1 0 0", body)
        # Nothing in the install section starts the app (a silent install shows no finish page).
        section = nsi[nsi.index('Section "Kaona Speech"'):]
        section = section[: section.index("SectionEnd")]
        self.assertNotRegex(section, r"\bExec(Shell|Wait)?\b[^\n]*\$\{APP_EXE\}")

    def test_uninstaller_uses_no_plugin(self):
        # A plugin call (nsExec::, System::...) drops its DLL in %TEMP%.
        sources = read("installer/kaona-speech.nsi") + "\n" + read("installer/kaona-i18n.nsh")
        code = "\n".join(line for line in sources.splitlines() if not line.lstrip().startswith(";"))
        self.assertNotRegex(code, r"\b\w+::\w+")
        # The elevated bridge task is still detected (through its task file) and then removed.
        section = code[code.index('Section "Uninstall"'):]
        section = section[: section.index("SectionEnd")]
        self.assertIn(r'FileOpen $0 "$WINDIR\Sysnative\Tasks\KaonaSpeechUIPIBridge" r', section)
        self.assertIn("/Delete /TN KaonaSpeechUIPIBridge /F", section)

    def test_r3_lan_hub_off_until_enabled(self):
        hub = read("apps/desktop/electron/clipboard-hub.cjs")
        self.assertIn("lanHubEnabled: false,", hub)
        self.assertIn("lanHubEnabled: raw.lanHubEnabled === true,", hub)

    def test_r4_no_injection_api(self):
        pattern = re.compile(r"WriteProcessMemory|CreateRemoteThread|VirtualAllocEx|NtCreateThreadEx|QueueUserAPC")
        roots = ["engine", "native/uipi-bridge/src", "apps/desktop/electron", "installer"]
        hits = []
        for r in roots:
            for p in (ROOT / r).rglob("*"):
                if p.suffix not in {".py", ".rs", ".cjs", ".mjs", ".nsi", ".nsh", ".ps1"}:
                    continue
                if ".venv" in p.parts or "tests" in p.parts or "target" in p.parts:
                    continue
                if pattern.search(p.read_text(encoding="utf-8", errors="ignore")):
                    hits.append(str(p.relative_to(ROOT)))
        self.assertEqual(hits, [])


if __name__ == "__main__":
    unittest.main()
