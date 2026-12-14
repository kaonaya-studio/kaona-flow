"""
Kaona Speech — Windows UIPI (Administrator Window) Detection & Zero-UAC High-Integrity Injector Bridge

Problem Solved:
  Windows UIPI (User Interface Privilege Isolation) silently drops `SendInput` (`Ctrl+V`) sent from a
  standard Medium-Integrity process (`Kaona Speech`) into an Elevated High-Integrity window
  (`PowerShell Admin`, `Windows Terminal Admin`, `CMD Admin`, `Regedit`, `Taskmgr`, elevated IDEs).

Two-Tier Solution:
  1. Instant Zero-Config Detection & Clipboard Preservation:
     `is_hwnd_elevated(hwnd)` inspects `TokenElevation` via `PROCESS_QUERY_LIMITED_INFORMATION`.
     When the target window is Elevated and the bridge isn't active yet, `injector.py` keeps the
     polished text on the clipboard (instead of restoring old clipboard over a dropped `SendInput`)
     and notifies the Floating Pill so the user knows `Ctrl+V` is ready or can enable the bridge in 1 click.
  2. 1-Click Persistent Zero-UAC Elevated Bridge (`KaonaSpeechUIPIBridge` on `127.0.0.1:18767`):
     A tiny High-Integrity localhost micro-daemon started at logon via Windows Task Scheduler (`/RL HIGHEST`),
     authenticated in constant time via `%LOCALAPPDATA%\\KaonaSpeech\\engine-token` (`X-Kaona-Token`),
     whose sole capability is dispatching `Ctrl+V` / `Ctrl+Shift+V` keystrokes into elevated HWNDs in < 6 ms.
     The daemon is a native executable (`native/uipi-bridge`) installed in
     `Program Files\\Kaona Speech\\UipiBridge`; this module only installs it and talks to it.
"""

from __future__ import annotations

import ctypes
import http.client
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, Optional

from engine.store import is_windows_store

if sys.platform == "win32":
    from ctypes import wintypes
else:
    class _PosixWintypes:
        DWORD = ctypes.c_uint32
        BOOL = ctypes.c_int
        HANDLE = ctypes.c_void_p
    wintypes = _PosixWintypes()  # type: ignore[assignment]

UIPI_BRIDGE_HOST = "127.0.0.1"
UIPI_BRIDGE_PORT = 18767
SCHEDULED_TASK_NAME = "KaonaSpeechUIPIBridge"

PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
TOKEN_QUERY = 0x0008
TokenElevation = 20
ERROR_ACCESS_DENIED = 5

INPUT_KEYBOARD = 1
KEYEVENTF_EXTENDEDKEY = 0x0001
KEYEVENTF_KEYUP = 0x0002
VK_LSHIFT = 0xA0
VK_RSHIFT = 0xA1
VK_LCONTROL = 0xA2
VK_RCONTROL = 0xA3
VK_LMENU = 0xA4
VK_RMENU = 0xA5
VK_LWIN = 0x5B
VK_RWIN = 0x5C
VK_V = 0x56
KAONA_SELF_INJECT_TAG = 0x4B414F4E


class _TOKEN_ELEVATION(ctypes.Structure):
    _fields_ = [("TokenIsElevated", wintypes.DWORD)]


if sys.platform == "win32":
    _user32 = ctypes.windll.user32
    _kernel32 = ctypes.windll.kernel32
    _advapi32 = ctypes.windll.advapi32

    _kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    _kernel32.OpenProcess.restype = wintypes.HANDLE
    _kernel32.GetCurrentProcess.argtypes = []
    _kernel32.GetCurrentProcess.restype = wintypes.HANDLE
    _kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    _kernel32.CloseHandle.restype = wintypes.BOOL
    _advapi32.OpenProcessToken.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE)]
    _advapi32.OpenProcessToken.restype = wintypes.BOOL
    _advapi32.GetTokenInformation.argtypes = [
        wintypes.HANDLE,
        ctypes.c_int,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
    ]
    _advapi32.GetTokenInformation.restype = wintypes.BOOL


def _token_file_path() -> Path:
    override = os.environ.get("KAONA_TOKEN_FILE")
    if override:
        return Path(override)
    local_app = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    return Path(local_app) / "KaonaSpeech" / "engine-token"


def _read_local_engine_token() -> str:
    try:
        p = _token_file_path()
        if p.exists():
            return p.read_text(encoding="ascii", errors="ignore").strip()
    except Exception:
        pass
    return ""


def is_current_process_elevated() -> bool:
    if sys.platform != "win32":
        return False
    h_tok = wintypes.HANDLE()
    if not _advapi32.OpenProcessToken(_kernel32.GetCurrentProcess(), TOKEN_QUERY, ctypes.byref(h_tok)):
        return False
    try:
        elev = _TOKEN_ELEVATION()
        ret_len = wintypes.DWORD()
        ok = _advapi32.GetTokenInformation(
            h_tok,
            TokenElevation,
            ctypes.byref(elev),
            ctypes.sizeof(elev),
            ctypes.byref(ret_len),
        )
        return bool(ok and elev.TokenIsElevated)
    finally:
        _kernel32.CloseHandle(h_tok)


def is_hwnd_elevated(hwnd: Optional[int]) -> bool:
    """
    Returns True if `hwnd` belongs to an Elevated (Administrator / High or System Integrity) process.
    """
    if sys.platform != "win32" or not hwnd:
        return False
    pid = wintypes.DWORD(0)
    _user32.GetWindowThreadProcessId(int(hwnd), ctypes.byref(pid))
    if not pid.value:
        return False

    h_proc = _kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
    if not h_proc:
        err = ctypes.get_last_error() or _kernel32.GetLastError()
        return err == ERROR_ACCESS_DENIED

    h_tok = wintypes.HANDLE()
    try:
        if not _advapi32.OpenProcessToken(h_proc, TOKEN_QUERY, ctypes.byref(h_tok)):
            err = ctypes.get_last_error() or _kernel32.GetLastError()
            return err == ERROR_ACCESS_DENIED
        try:
            elev = _TOKEN_ELEVATION()
            ret_len = wintypes.DWORD()
            ok = _advapi32.GetTokenInformation(
                h_tok,
                TokenElevation,
                ctypes.byref(elev),
                ctypes.sizeof(elev),
                ctypes.byref(ret_len),
            )
            return bool(ok and elev.TokenIsElevated)
        finally:
            _kernel32.CloseHandle(h_tok)
    finally:
        _kernel32.CloseHandle(h_proc)


def ping_uipi_bridge(timeout: float = 0.25) -> Dict[str, Any]:
    tok = _read_local_engine_token()
    conn = http.client.HTTPConnection(UIPI_BRIDGE_HOST, UIPI_BRIDGE_PORT, timeout=timeout)
    try:
        headers = {"X-Kaona-Token": tok} if tok else {}
        conn.request("GET", "/health", headers=headers)
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8", errors="ignore")
        if resp.status == 200:
            data = json.loads(raw)
            if data.get("ok") and data.get("elevated"):
                return {
                    "running": True,
                    "elevated": True,
                    "pid": data.get("pid"),
                    "native": bool(data.get("native")),
                }
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass
    return {"running": False, "elevated": False, "pid": None, "native": False}


def paste_via_uipi_bridge(target_hwnd: int, ctrl_shift_v: bool = False, timeout: float = 0.65) -> bool:
    """
    Asks the running High-Integrity UIPI Bridge (`127.0.0.1:18767`) to send `Ctrl+V` into `target_hwnd`.
    Assumes the caller has already placed the formatted Unicode text onto the Windows Clipboard.
    """
    tok = _read_local_engine_token()
    if not tok:
        return False
    body = json.dumps({"hwnd": int(target_hwnd or 0), "ctrl_shift_v": bool(ctrl_shift_v)}).encode("utf-8")
    conn = http.client.HTTPConnection(UIPI_BRIDGE_HOST, UIPI_BRIDGE_PORT, timeout=timeout)
    try:
        conn.request(
            "POST",
            "/paste",
            body=body,
            headers={
                "Content-Type": "application/json",
                "Content-Length": str(len(body)),
                "X-Kaona-Token": tok,
            },
        )
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8", errors="ignore")
        if resp.status == 200:
            data = json.loads(raw)
            return bool(data.get("ok") and data.get("injected"))
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass
    return False


# ==============================================================================
# Installation du pont natif
# ==============================================================================
#
# Avant : la tâche planifiée élevée lançait `pythonw.exe -m engine.win32.uipi_bridge` depuis le
# dossier du moteur, dans le profil de l'utilisateur. N'importe quel programme de la session
# pouvait modifier un fichier .py de ce dossier et obtenir les droits administrateur à la
# connexion suivante, sans demande UAC.
#
# Maintenant : la tâche lance `KaonaUipiBridge.exe` (native/uipi-bridge, Rust sans dépendance)
# copié dans `Program Files\Kaona Speech\UipiBridge`, où seuls les administrateurs écrivent.
# Plus aucun fichier du profil n'est exécuté avec les droits élevés.

BRIDGE_EXE_NAME = "KaonaUipiBridge.exe"
BRIDGE_INSTALL_SUBDIR = ("Kaona Speech", "UipiBridge")


def _system_dir() -> Path:
    """`C:\\Windows\\System32` demandé à Windows, pas lu dans une variable d'environnement."""
    buf = ctypes.create_unicode_buffer(260)
    n = _kernel32.GetSystemDirectoryW(buf, 260) if sys.platform == "win32" else 0
    return Path(buf.value) if n else Path(r"C:\Windows\System32")


def _powershell_exe() -> str:
    return str(_system_dir() / "WindowsPowerShell" / "v1.0" / "powershell.exe")


def _schtasks_exe() -> str:
    return str(_system_dir() / "schtasks.exe")


def _program_files_dir() -> Path:
    """Dossier Program Files demandé au shell (CSIDL_PROGRAM_FILES), pas à l'environnement."""
    if sys.platform == "win32":
        buf = ctypes.create_unicode_buffer(260)
        if ctypes.windll.shell32.SHGetFolderPathW(None, 0x0026, None, 0, buf) == 0 and buf.value:
            return Path(buf.value)
    return Path(r"C:\Program Files")


def bridge_install_path() -> Path:
    return _program_files_dir().joinpath(*BRIDGE_INSTALL_SUBDIR, BRIDGE_EXE_NAME)


def find_bridge_source_exe() -> Optional[Path]:
    """Exécutable du pont livré avec l'app (ou compilé en développement)."""
    here = Path(__file__).resolve().parent
    candidates = [
        here / BRIDGE_EXE_NAME,  # version installée : resources\engine\win32\
        here.parent.parent / "native" / "uipi-bridge" / "target" / "release" / BRIDGE_EXE_NAME,
    ]
    for cand in candidates:
        if cand.is_file():
            return cand
    return None


def _sha256_file(path: Path) -> str:
    import hashlib

    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(65536), b""):
            digest.update(block)
    return digest.hexdigest().upper()


def _ps_quote(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


# En-tête commun des scripts élevés : rien n'y dépend d'une variable d'environnement que
# l'utilisateur (donc un programme de sa session) peut redéfinir.
_PS_PREAMBLE = """$ErrorActionPreference = 'Stop'
$sys = [Environment]::GetFolderPath('System')
$env:PSModulePath = $sys + '\\WindowsPowerShell\\v1.0\\Modules'
$taskName = {task}
$dir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) {subdir}
$dst = Join-Path $dir {exe}
function Stop-KaonaBridge {{
  $t = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  if ($t) {{
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
  }}
  Get-Process -Name 'KaonaUipiBridge' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 300
}}
"""


def _ps_preamble() -> str:
    return _PS_PREAMBLE.format(
        task=_ps_quote(SCHEDULED_TASK_NAME),
        subdir=_ps_quote("\\".join(BRIDGE_INSTALL_SUBDIR)),
        exe=_ps_quote(BRIDGE_EXE_NAME),
    )


def build_install_script(source_exe: Path, sha256_hex: str, full_user: str) -> str:
    """Script exécuté une fois avec les droits administrateur (une demande UAC).

    L'exécutable est copié dans Program Files PUIS son empreinte est contrôlée sur la copie,
    qui n'est plus modifiable sans droits : pas de fenêtre entre contrôle et utilisation.
    """
    if not (len(sha256_hex) == 64 and all(ch in "0123456789ABCDEFabcdef" for ch in sha256_hex)):
        raise ValueError("empreinte SHA-256 invalide")
    return _ps_preamble() + f"""$src = {_ps_quote(str(source_exe))}
$expected = {_ps_quote(sha256_hex.upper())}
$user = {_ps_quote(full_user)}
try {{
  Stop-KaonaBridge
  if (Test-Path -LiteralPath $dir) {{ Remove-Item -LiteralPath $dir -Recurse -Force }}
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $got = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($got -ne $expected) {{
    Remove-Item -LiteralPath $dir -Recurse -Force
    throw 'Empreinte du pont inattendue'
  }}
  $action = New-ScheduledTaskAction -Execute ('"' + $dst + '"')
  $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
  Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
  Start-ScheduledTask -TaskName $taskName
  exit 0
}} catch {{
  exit 1
}}
"""


def build_uninstall_script() -> str:
    return _ps_preamble() + """try {
  Stop-KaonaBridge
  if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
  $parent = Split-Path -Parent $dir
  if ((Test-Path -LiteralPath $parent) -and -not (Get-ChildItem -LiteralPath $parent -Force)) {
    Remove-Item -LiteralPath $parent -Force
  }
  exit 0
} catch {
  exit 1
}
"""


def _run_elevated_powershell(script: str, timeout: float = 90.0) -> int:
    """Lance `script` avec les droits administrateur (demande UAC) et renvoie son code de sortie.

    Le script voyage dans la ligne de commande (-EncodedCommand) : aucun fichier .ps1 dans le
    profil qu'un autre programme pourrait remplacer entre l'écriture et la confirmation UAC.
    """
    import base64 as _b64

    encoded = _b64.b64encode(script.encode("utf-16-le")).decode("ascii")
    ps = _powershell_exe()
    launcher = (
        f"$p = Start-Process -FilePath {_ps_quote(ps)} "
        f"-ArgumentList @('-NoProfile','-NonInteractive','-WindowStyle','Hidden','-EncodedCommand','{encoded}') "
        f"-Verb RunAs -WindowStyle Hidden -Wait -PassThru; exit $p.ExitCode"
    )
    res = subprocess.run(
        [ps, "-NoProfile", "-NonInteractive", "-Command", launcher],
        capture_output=True,
        text=True,
        timeout=timeout,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    return int(res.returncode)


def parse_task_command(task_xml: str) -> str:
    """Programme lancé par la tâche, lu dans l'export XML de `schtasks /Query /XML`."""
    import re

    match = re.search(r"<Command>\s*(.*?)\s*</Command>", task_xml or "", re.S | re.I)
    if not match:
        return ""
    command = match.group(1)
    for entity, char in (("&quot;", '"'), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">")):
        command = command.replace(entity, char)
    return command.strip().strip('"').strip()


def get_uipi_task_command() -> Optional[str]:
    """`None` si la tâche n'existe pas, sinon le programme qu'elle lance."""
    if sys.platform != "win32":
        return None
    try:
        res = subprocess.run(
            [_schtasks_exe(), "/Query", "/TN", SCHEDULED_TASK_NAME, "/XML"],
            capture_output=True,
            timeout=4.0,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except Exception:
        return None
    if res.returncode != 0:
        return None
    raw = res.stdout or b""
    for enc in ("utf-16", "utf-8", "mbcs"):
        try:
            text = raw.decode(enc)
        except Exception:
            continue
        if "<Task" in text:
            return parse_task_command(text)
    return ""


def is_task_command_current(command: Optional[str]) -> bool:
    """Vrai si la tâche lance bien l'exécutable installé dans Program Files."""
    if not command:
        return False
    import ntpath

    return ntpath.normcase(ntpath.normpath(command)) == ntpath.normcase(str(bridge_install_path()))


def is_uipi_scheduled_task_installed() -> bool:
    return get_uipi_task_command() is not None


def get_uipi_bridge_status() -> Dict[str, Any]:
    if sys.platform != "win32" or is_windows_store():
        return {
            "supported": False,
            "engine_elevated": False,
            "task_installed": False,
            "task_outdated": False,
            "bridge_running": False,
            "bridge_pid": None,
        }
    ping = ping_uipi_bridge()
    command = get_uipi_task_command()
    installed = command is not None
    return {
        "supported": True,
        "engine_elevated": is_current_process_elevated(),
        "task_installed": installed,
        # Tâche d'une ancienne version (elle lance Python depuis le profil) : à réinstaller.
        "task_outdated": installed and not is_task_command_current(command),
        "bridge_running": bool(ping.get("running")),
        "bridge_pid": ping.get("pid"),
        "bridge_available": find_bridge_source_exe() is not None,
        "port": UIPI_BRIDGE_PORT,
    }


def enable_uipi_bridge() -> Dict[str, Any]:
    """Installe (ou réinstalle) le pont natif et sa tâche planifiée : une seule demande UAC."""
    if sys.platform != "win32":
        raise RuntimeError("Le pont UIPI est spécifique à Windows.")
    if is_windows_store():
        # Microsoft Store build: no scheduled task nor elevated helper (Store policy); the
        # package does not even ship KaonaUipiBridge.exe. Pastes use the clipboard instead.
        raise RuntimeError("Le pont administrateur n'est pas disponible dans la version Microsoft Store.")
    source = find_bridge_source_exe()
    if source is None:
        raise RuntimeError("Le pont administrateur n'est pas fourni avec cette version de Kaona Speech.")

    current_user = os.environ.get("USERNAME") or ""
    user_domain = os.environ.get("USERDOMAIN") or ""
    full_user = f"{user_domain}\\{current_user}" if user_domain and current_user else current_user

    # Ancien script d'installation éventuel (versions précédentes).
    try:
        local_vault = Path(os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")) / "KaonaSpeech"
        (local_vault / "install_uipi_bridge.ps1").unlink(missing_ok=True)
    except Exception:
        pass

    script = build_install_script(source, _sha256_file(source), full_user)
    if _run_elevated_powershell(script) != 0:
        raise RuntimeError("Confirmation UAC annulée, ou installation du pont refusée.")

    for _ in range(20):
        time.sleep(0.18)
        st = get_uipi_bridge_status()
        if st.get("bridge_running"):
            return st
    return get_uipi_bridge_status()


def disable_uipi_bridge() -> Dict[str, Any]:
    if sys.platform != "win32" or is_windows_store():
        return get_uipi_bridge_status()
    tok = _read_local_engine_token()
    if tok:
        try:
            conn = http.client.HTTPConnection(UIPI_BRIDGE_HOST, UIPI_BRIDGE_PORT, timeout=0.4)
            conn.request("POST", "/shutdown", body=b"{}", headers={"X-Kaona-Token": tok, "Content-Length": "2"})
            conn.getresponse().read()
            conn.close()
        except Exception:
            pass

    if is_uipi_scheduled_task_installed() or bridge_install_path().parent.exists():
        try:
            _run_elevated_powershell(build_uninstall_script(), timeout=45.0)
        except Exception:
            pass
    time.sleep(0.2)
    return get_uipi_bridge_status()


# Le démon élevé n'est plus dans ce module : voir native/uipi-bridge. Ce fichier ne
# contient plus aucun code prévu pour tourner avec les droits administrateur.
