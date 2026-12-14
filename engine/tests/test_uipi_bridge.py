"""Le pont administrateur Windows ne lance plus rien depuis le profil.

Ces tests ne déclenchent aucune demande UAC, n'enregistrent aucune tâche planifiée et
n'envoient aucune touche : les appels système sont remplacés.
"""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from engine.win32 import uipi_bridge as ub

LEGACY_TASK_XML = """<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Actions Context="Author">
    <Exec>
      <Command>C:\\Users\\x\\AppData\\Local\\KaonaSpeech\\runtime\\engine\\.venv\\Scripts\\pythonw.exe</Command>
      <Arguments>-m engine.win32.uipi_bridge --serve</Arguments>
      <WorkingDirectory>C:\\Users\\x\\AppData\\Local\\KaonaSpeech\\runtime</WorkingDirectory>
    </Exec>
  </Actions>
</Task>"""

HASH = "AB" * 32


class InstallScriptTests(unittest.TestCase):
    def setUp(self):
        self.script = ub.build_install_script(Path(r"C:\Users\o'brien\runtime\KaonaUipiBridge.exe"), HASH, r"PC\o'brien")

    def test_task_runs_the_program_files_copy_only(self):
        self.assertIn("New-ScheduledTaskAction -Execute ('\"' + $dst + '\"')", self.script)
        self.assertIn("[Environment]::GetFolderPath('ProgramFiles')", self.script)
        # Ni interpréteur, ni argument, ni dossier de travail dans le profil.
        for forbidden in ("python", "-Argument", "-WorkingDirectory", "--serve", "engine.win32"):
            self.assertNotIn(forbidden, self.script)

    def test_hash_is_checked_on_the_copy_before_the_task_is_registered(self):
        copy = self.script.index("Copy-Item -LiteralPath $src -Destination $dst")
        check = self.script.index("Get-FileHash -LiteralPath $dst")
        register = self.script.index("Register-ScheduledTask")
        self.assertTrue(copy < check < register)
        self.assertIn(f"$expected = '{HASH}'", self.script)

    def test_no_user_controlled_environment_variable(self):
        # Seule affectation tolérée : PSModulePath, forcé vers le dossier système.
        uses = [line for line in self.script.splitlines() if "$env:" in line]
        self.assertEqual(len(uses), 1)
        self.assertTrue(uses[0].startswith("$env:PSModulePath = $sys + "))

    def test_quotes_are_escaped(self):
        self.assertIn(r"'C:\Users\o''brien\runtime\KaonaUipiBridge.exe'", self.script)
        self.assertIn(r"$user = 'PC\o''brien'", self.script)

    def test_rejects_a_malformed_hash(self):
        for bad in ("", "abc", "G" * 64, HASH + "'; calc; '"):
            with self.assertRaises(ValueError):
                ub.build_install_script(Path("x.exe"), bad, "u")

    def test_uninstall_removes_task_and_folder(self):
        script = ub.build_uninstall_script()
        self.assertIn("Unregister-ScheduledTask", script)
        self.assertIn("Remove-Item -LiteralPath $dir -Recurse -Force", script)

    @unittest.skipUnless(sys.platform == "win32", "PowerShell")
    def test_scripts_are_valid_powershell(self):
        # Analyse syntaxique seulement : rien n'est exécuté.
        for script in (self.script, ub.build_uninstall_script()):
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "s.ps1"
                path.write_text(script, encoding="utf-8-sig")
                probe = (
                    "$e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile("
                    f"'{path}', [ref]$null, [ref]$e); exit $e.Count"
                )
                res = subprocess.run(
                    [ub._powershell_exe(), "-NoProfile", "-NonInteractive", "-Command", probe],
                    capture_output=True,
                    timeout=60,
                )
                self.assertEqual(res.returncode, 0, res.stderr)


class TaskDetectionTests(unittest.TestCase):
    def test_parse_legacy_command(self):
        self.assertTrue(ub.parse_task_command(LEGACY_TASK_XML).lower().endswith("pythonw.exe"))

    def test_parse_quoted_and_escaped_command(self):
        xml = "<Exec><Command>&quot;C:\\Program Files\\A &amp; B\\x.exe&quot;</Command></Exec>"
        self.assertEqual(ub.parse_task_command(xml), "C:\\Program Files\\A & B\\x.exe")
        self.assertEqual(ub.parse_task_command("<Task/>"), "")

    def test_legacy_task_is_outdated_and_native_task_is_current(self):
        target = Path(r"C:\Program Files\Kaona Speech\UipiBridge\KaonaUipiBridge.exe")
        with mock.patch.object(ub, "bridge_install_path", return_value=target):
            self.assertFalse(ub.is_task_command_current(ub.parse_task_command(LEGACY_TASK_XML)))
            self.assertFalse(ub.is_task_command_current(""))
            self.assertFalse(ub.is_task_command_current(None))
            self.assertFalse(ub.is_task_command_current(str(target) + ".bak"))
            self.assertTrue(ub.is_task_command_current(str(target).upper()))

    @unittest.skipUnless(sys.platform == "win32", "Windows")
    def test_status_flags_an_old_task(self):
        legacy = ub.parse_task_command(LEGACY_TASK_XML)
        ping = {"running": True, "elevated": True, "pid": 1, "native": False}
        with mock.patch.object(ub, "get_uipi_task_command", return_value=legacy), mock.patch.object(
            ub, "ping_uipi_bridge", return_value=ping
        ):
            st = ub.get_uipi_bridge_status()
        self.assertTrue(st["task_installed"])
        self.assertTrue(st["task_outdated"])
        with mock.patch.object(ub, "get_uipi_task_command", return_value=None), mock.patch.object(
            ub, "ping_uipi_bridge", return_value={"running": False, "pid": None}
        ):
            st = ub.get_uipi_bridge_status()
        self.assertFalse(st["task_installed"])
        self.assertFalse(st["task_outdated"])


class EnableTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "win32", "Windows")
    def test_enable_refuses_without_the_native_executable(self):
        with mock.patch.object(ub, "find_bridge_source_exe", return_value=None), mock.patch.object(
            ub, "_run_elevated_powershell"
        ) as run:
            with self.assertRaises(RuntimeError):
                ub.enable_uipi_bridge()
            run.assert_not_called()

    @unittest.skipUnless(sys.platform == "win32", "Windows")
    def test_enable_reports_a_refused_uac(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "KaonaUipiBridge.exe"
            exe.write_bytes(b"MZ-test")
            with mock.patch.object(ub, "find_bridge_source_exe", return_value=exe), mock.patch.object(
                ub, "_run_elevated_powershell", return_value=1
            ) as run:
                with self.assertRaises(RuntimeError):
                    ub.enable_uipi_bridge()
            script = run.call_args[0][0]
            self.assertIn(ub._sha256_file(exe), script)

    def test_module_no_longer_contains_an_elevated_daemon(self):
        source = Path(ub.__file__).read_text(encoding="utf-8")
        for gone in ("run_uipi_bridge_daemon", "ThreadingHTTPServer", "def _elevated_send_paste", '"--serve" in'):
            self.assertNotIn(gone, source)


if __name__ == "__main__":
    unittest.main()
