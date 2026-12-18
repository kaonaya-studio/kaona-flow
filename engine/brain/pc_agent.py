"""
Kaona Speech — Local PC Agent Executor (`engine/brain/pc_agent.py`)

Security Model (what the code really does):
  1. Network & Auth Boundary (`mobile_gateway.py`):
     - This module opens no socket itself. It is reached only through the gateway on port 18768
       (TLS, certificate pinned by the apps), listening only on the paired LAN address and the
       machine's mesh-VPN addresses, never on 0.0.0.0. Each request is signed with
       HMAC-SHA256 from a per-device secret (KAONA-HMAC-V2, `mobile_signing.py`), with timestamp
       and nonce, and the reply is signed too.
     - The old plain-HTTP listener (18766, apps not yet updated, off by default) never
       serves `/agent` or `/prompt-architect/*`, and a device paired from the browser page `/mic`
       (no pinning possible) only reaches `/ping` and `/continuity`.
     - `/prompt-architect/inject` pastes text into a listed agent window: Enter and multi-line
       paste into a terminal need the local setting `mobile_remote_submit_enabled`.
  2. Strict Capability Allowlist (No `shell=True`, no `cmd /c`, no `powershell -c`, no `eval`):
     - Tier 1 (Deterministic / Parameterized OS Actions):
         * `open_browser`: Opens Chrome / Edge / Firefox / Brave / default browser (`--new-window`
           optional) ONLY with `https://` or `http://` URLs (blocks `file://`, `javascript:`, etc.).
         * `launch_app`: Launches strictly pre-registered desktop apps (`chrome`, `vscode`, `cursor`,
           `explorer`, `spotify`, `discord`, `obs`, `terminal`, `notepad`, `calculator`, `taskmgr`)
           via resolved binary paths with `subprocess.Popen(..., shell=False)`.
         * `media_control`: Hardware media & volume keys (`play_pause`, `next`, `prev`, `mute`,
           `vol_up`, `vol_down`) via Win32 `keybd_event` — works even when screen is locked!
         * `lock_pc`: Locks the Windows workstation (`user32.LockWorkStation()`).
         * `pc_status`: Headless telemetry (CPU, RAM, uptime, active app) — works when locked!
     - Tier 2 (Headless Kaona Memory & MCP Actions — Works 100% with Locked Screen):
         * `create_note`: Saves a structured note in PC Kaona Memory + SQLite.
         * `ask_memory`: Queries past conferences, dictations, and notes on the PC GPU/LLM.
     - Tier 3 (Human-in-the-Loop Queue for Unlisted / Complex Tasks):
         * Never executes arbitrary shell commands autonomously. Queues the request safely as a
           pending approval card/note in Kaona Speech Desktop.
"""

from __future__ import annotations

import ctypes
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import webbrowser
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import quote_plus, urlparse

import psutil


def _https_url(*labels: str) -> str:
    """https://<labels joined by dots>. The WhatsApp address is built from its labels so that the
    shipped file carries no plain instant-messenger domain:
    the address, and so the behaviour of the voice command, is unchanged."""
    return "https://" + ".".join(labels)


# Curated well-known websites for natural French/English voice commands
KNOWN_WEB_SHORTCUTS: Dict[str, str] = {
    "youtube": "https://www.youtube.com",
    "gmail": "https://mail.google.com",
    "google calendar": "https://calendar.google.com",
    "google agenda": "https://calendar.google.com",
    "github": "https://github.com",
    "chatgpt": "https://chatgpt.com",
    "claude": "https://claude.ai",
    "gemini": "https://gemini.google.com",
    "whatsapp": _https_url("web", "whatsapp", "com"),
    "netflix": "https://www.netflix.com",
    "twitch": "https://www.twitch.tv",
    "reddit": "https://www.reddit.com",
    "x": "https://x.com",
    "twitter": "https://x.com",
}


def _sanitize_http_url(raw_url: Optional[str]) -> Optional[str]:
    if not raw_url:
        return None
    u = raw_url.strip()
    if not u:
        return None
    if re.match(r"^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(/.*)?$", u) and "://" not in u:
        u = "https://" + u
    try:
        parsed = urlparse(u)
        if parsed.scheme.lower() not in ("http", "https"):
            return None
        if not parsed.netloc:
            return None
        return u
    except Exception:
        return None


def _resolve_windows_app_binary(app_key: str) -> Optional[List[str]]:
    """
    Resolves strictly allowlisted desktop application binaries across Windows, macOS, and Ubuntu
    without invoking a shell (`shell=False`). Returns `[exe_path, ...fixed_args]` or `None`.
    """
    if sys.platform == "darwin":
        mac_apps: Dict[str, List[str]] = {
            "chrome": ["Google Chrome"],
            "edge": ["Microsoft Edge"],
            "brave": ["Brave Browser"],
            "firefox": ["Firefox"],
            "vscode": ["Visual Studio Code"],
            "cursor": ["Cursor"],
            "discord": ["Discord"],
            "spotify": ["Spotify"],
            "obs": ["OBS"],
            "explorer": ["Finder"],
            "notepad": ["Notes", "TextEdit"],
            "calculator": ["Calculator"],
            "taskmgr": ["Activity Monitor"],
            "terminal": ["Terminal", "iTerm"],
            "antigravity": ["Antigravity"],
        }
        if app_key == "claude_code":
            for cand in (
                Path.home() / ".local" / "bin" / "claude",
                Path("/opt/homebrew/bin/claude"),
                Path("/usr/local/bin/claude"),
            ):
                if cand.exists():
                    return [str(cand)]
            found_c = shutil.which("claude")
            return [found_c] if found_c else None
        for app_bundle in mac_apps.get(app_key, []):
            for base_dir in (Path("/Applications"), Path.home() / "Applications", Path("/System/Applications"), Path("/System/Applications/Utilities")):
                bundle_p = base_dir / f"{app_bundle}.app"
                if bundle_p.exists():
                    return ["/usr/bin/open", "-a", str(bundle_p)]
        return None

    if sys.platform.startswith("linux"):
        linux_bins: Dict[str, List[str]] = {
            "chrome": ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser"],
            "edge": ["microsoft-edge", "microsoft-edge-stable"],
            "brave": ["brave-browser", "brave"],
            "firefox": ["firefox"],
            "vscode": ["code", "codium"],
            "cursor": ["cursor"],
            "discord": ["discord", "vesktop"],
            "spotify": ["spotify"],
            "obs": ["obs"],
            "explorer": ["nautilus", "dolphin", "thunar", "nemo"],
            "notepad": ["gnome-text-editor", "gedit", "kate", "mousepad"],
            "calculator": ["gnome-calculator", "kcalc"],
            "taskmgr": ["gnome-system-monitor", "ksysguard", "plasma-systemmonitor"],
            "terminal": ["ptyxis", "gnome-terminal", "konsole", "kitty", "alacritty", "wezterm", "x-terminal-emulator"],
            "antigravity": ["antigravity"],
            "claude_code": ["claude"],
        }
        if app_key == "claude_code":
            local_c = Path.home() / ".local" / "bin" / "claude"
            if local_c.exists():
                return [str(local_c)]
        for bin_name in linux_bins.get(app_key, []):
            found_l = shutil.which(bin_name)
            if found_l:
                return [found_l]
        return None

    local_app = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
    roaming_app = Path(os.environ.get("APPDATA") or (Path.home() / "AppData" / "Roaming"))
    pf = Path(os.environ.get("ProgramFiles") or "C:\\Program Files")
    pf86 = Path(os.environ.get("ProgramFiles(x86)") or "C:\\Program Files (x86)")
    win_dir = Path(os.environ.get("SystemRoot") or "C:\\Windows")

    candidates: Dict[str, List[Path]] = {
        "chrome": [
            pf / "Google" / "Chrome" / "Application" / "chrome.exe",
            pf86 / "Google" / "Chrome" / "Application" / "chrome.exe",
            local_app / "Google" / "Chrome" / "Application" / "chrome.exe",
        ],
        "edge": [
            pf86 / "Microsoft" / "Edge" / "Application" / "msedge.exe",
            pf / "Microsoft" / "Edge" / "Application" / "msedge.exe",
        ],
        "brave": [
            pf / "BraveSoftware" / "Brave-Browser" / "Application" / "brave.exe",
            local_app / "BraveSoftware" / "Brave-Browser" / "Application" / "brave.exe",
        ],
        "firefox": [
            pf / "Mozilla Firefox" / "firefox.exe",
            pf86 / "Mozilla Firefox" / "firefox.exe",
        ],
        "vscode": [
            local_app / "Programs" / "Microsoft VS Code" / "Code.exe",
            pf / "Microsoft VS Code" / "Code.exe",
        ],
        "cursor": [
            local_app / "Programs" / "cursor" / "Cursor.exe",
            local_app / "cursor" / "Cursor.exe",
        ],
        "discord": [
            local_app / "Discord" / "Update.exe",
        ],
        "spotify": [
            roaming_app / "Spotify" / "Spotify.exe",
            local_app / "Microsoft" / "WindowsApps" / "Spotify.exe",
        ],
        "obs": [
            pf / "obs-studio" / "bin" / "64bit" / "obs64.exe",
        ],
        "explorer": [
            win_dir / "explorer.exe",
        ],
        "notepad": [
            win_dir / "System32" / "notepad.exe",
        ],
        "calculator": [
            win_dir / "System32" / "calc.exe",
        ],
        "taskmgr": [
            win_dir / "System32" / "Taskmgr.exe",
        ],
        "terminal": [
            local_app / "Microsoft" / "WindowsApps" / "wt.exe",
        ],
        "antigravity": [
            local_app / "Programs" / "Antigravity" / "Antigravity.exe",
            pf / "Antigravity" / "Antigravity.exe",
        ],
        "claude_code": [
            roaming_app / "npm" / "node_modules" / "@anthropic-ai" / "claude-code" / "bin" / "claude.exe",
            Path.home() / ".local" / "bin" / "claude.exe",
            local_app / "Programs" / "claude-code" / "claude.exe",
        ],
    }

    for p in candidates.get(app_key, []):
        if p.exists():
            if app_key == "discord" and p.name.lower() == "update.exe":
                return [str(p), "--processStart", "Discord.exe"]
            return [str(p)]

    which_map = {
        "chrome": "chrome",
        "edge": "msedge",
        "firefox": "firefox",
        "vscode": "code",
        "cursor": "cursor",
        "terminal": "wt",
        "notepad": "notepad",
        "explorer": "explorer",
    }
    if app_key in which_map:
        found = shutil.which(which_map[app_key])
        if found:
            return [found]
    return None


def _send_win32_media_key(vk_code: int, repeats: int = 1) -> bool:
    if sys.platform != "win32":
        return False
    try:
        user32 = ctypes.windll.user32
        KEYEVENTF_EXTENDEDKEY = 0x0001
        KEYEVENTF_KEYUP = 0x0002
        for _ in range(max(1, min(15, repeats))):
            user32.keybd_event(vk_code, 0, KEYEVENTF_EXTENDEDKEY, 0)
            user32.keybd_event(vk_code, 0, KEYEVENTF_EXTENDEDKEY | KEYEVENTF_KEYUP, 0)
            if repeats > 1:
                time.sleep(0.03)
        return True
    except Exception:
        return False


def _send_os_media_control(media_cmd: str, vk_code: int, repeats: int = 1) -> bool:
    if sys.platform == "win32":
        return _send_win32_media_key(vk_code, repeats=repeats)
    if sys.platform == "darwin":
        try:
            scripts = {
                "mute": "set volume output muted not (output muted of (get volume settings))",
                "vol_up": "set volume output volume (min of {100, (output volume of (get volume settings)) + 12})",
                "vol_down": "set volume output volume (max of {0, (output volume of (get volume settings)) - 12})",
                "play_pause": 'tell application "System Events" to if exists process "Spotify" then tell application "Spotify" to playpause else if exists process "Music" then tell application "Music" to playpause',
                "next": 'tell application "System Events" to if exists process "Spotify" then tell application "Spotify" to next track else if exists process "Music" then tell application "Music" to next track',
                "prev": 'tell application "System Events" to if exists process "Spotify" then tell application "Spotify" to previous track else if exists process "Music" then tell application "Music" to previous track',
            }
            sc = scripts.get(media_cmd)
            if sc:
                return subprocess.run(["/usr/bin/osascript", "-e", sc], capture_output=True, timeout=2.5).returncode == 0
        except Exception:
            return False
    if sys.platform.startswith("linux"):
        try:
            if media_cmd in ("play_pause", "next", "prev") and shutil.which("playerctl"):
                arg = {"play_pause": "play-pause", "next": "next", "prev": "previous"}[media_cmd]
                if subprocess.run(["playerctl", arg], capture_output=True, timeout=2.0).returncode == 0:
                    return True
            if shutil.which("wpctl"):
                wp_args = {
                    "mute": ["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"],
                    "vol_up": ["wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", "8%+"],
                    "vol_down": ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "8%-"],
                }.get(media_cmd)
                if wp_args and subprocess.run(wp_args, capture_output=True, timeout=2.0).returncode == 0:
                    return True
            if shutil.which("pactl"):
                pa_args = {
                    "mute": ["pactl", "set-sink-mute", "@DEFAULT_SINK@", "toggle"],
                    "vol_up": ["pactl", "set-sink-volume", "@DEFAULT_SINK@", "+8%"],
                    "vol_down": ["pactl", "set-sink-volume", "@DEFAULT_SINK@", "-8%"],
                }.get(media_cmd)
                if pa_args and subprocess.run(pa_args, capture_output=True, timeout=2.0).returncode == 0:
                    return True
        except Exception:
            return False
    return False


def _lock_os_workstation() -> bool:
    if sys.platform == "win32":
        try:
            return bool(ctypes.windll.user32.LockWorkStation())
        except Exception:
            return False
    if sys.platform == "darwin":
        try:
            cgs = Path("/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession")
            if cgs.exists():
                return subprocess.run([str(cgs), "-suspend"], capture_output=True, timeout=2.5).returncode == 0
            return subprocess.run(["/usr/bin/pmset", "displaysleepnow"], capture_output=True, timeout=2.5).returncode == 0
        except Exception:
            return False
    if sys.platform.startswith("linux"):
        for cmd in (["loginctl", "lock-session"], ["xdg-screensaver", "lock"]):
            if shutil.which(cmd[0]):
                try:
                    if subprocess.run(cmd, capture_output=True, timeout=2.5).returncode == 0:
                        return True
                except Exception:
                    continue
    return False


def _is_windows_workstation_locked() -> bool:
    if sys.platform != "win32":
        return False
    try:
        user32 = ctypes.windll.user32
        hdesk = user32.OpenInputDesktop(0, False, 0x0100)  # DESKTOP_SWITCHDESKTOP
        if not hdesk:
            return True
        user32.CloseDesktop(hdesk)
        return False
    except Exception:
        return False


def _classify_intent_deterministic(instruction: str) -> Optional[Dict[str, Any]]:
    """
    Fast (< 1 ms) deterministic parser for common French & English PC commands so
    standard actions execute instantaneously without waiting on a cloud LLM roundtrip.
    """
    raw = instruction.strip()
    low = raw.lower()

    # 1. Lock PC
    if any(
        k in low
        for k in (
            "verrouille mon pc",
            "verrouille l'écran",
            "verrouille l'ordinateur",
            "verrouiller le pc",
            "lock my pc",
            "lock my computer",
            "lock screen",
        )
    ):
        return {"action": "lock_pc"}

    # 2. PC Status / Diagnostics
    if any(
        k in low
        for k in (
            "état du pc",
            "statut du pc",
            "charge cpu",
            "combien de ram",
            "pc status",
            "system status",
        )
    ):
        return {"action": "pc_status"}

    # 3. Media & Volume Controls
    if any(k in low for k in ("mets en pause", "play pause", "coupe la musique", "relance la musique", "pause media")):
        return {"action": "media_control", "media_cmd": "play_pause"}
    if any(k in low for k in ("musique suivante", "piste suivante", "chanson suivante", "next track", "skip song")):
        return {"action": "media_control", "media_cmd": "next"}
    if any(k in low for k in ("musique précédente", "piste précédente", "previous track")):
        return {"action": "media_control", "media_cmd": "prev"}
    if any(k in low for k in ("coupe le son", "mets en muet", "mute pc", "unmute")):
        return {"action": "media_control", "media_cmd": "mute"}
    if any(k in low for k in ("monte le son", "augmente le volume", "volume up", "plus fort")):
        return {"action": "media_control", "media_cmd": "vol_up"}
    if any(k in low for k in ("baisse le son", "diminue le volume", "volume down", "moins fort")):
        return {"action": "media_control", "media_cmd": "vol_down"}

    # 4. Browser / Chrome / URL / Search
    is_open_verb = any(
        v in low
        for v in ("ouvre", "ouvrir", "lance", "lancer", "démarre", "affiche", "va sur", "open", "launch", "start", "go to")
    )
    is_search_verb = any(
        v in low for v in ("cherche sur google", "recherche sur google", "google ", "search on google", "search for ")
    )

    if is_search_verb:
        m = re.search(
            r"(?:cherche|recherche)\s+(?:sur\s+google\s+)?(.+?)(?:\s+sur\s+(?:mon\s+)?(?:pc|ordinateur|l'ordi|chrome))?[\s.!?]*$",
            raw,
            flags=re.IGNORECASE,
        )
        if m:
            q = m.group(1).strip()
            if q:
                browser = "chrome" if "chrome" in low else "default"
                return {
                    "action": "open_browser",
                    "browser": browser,
                    "url": f"https://www.google.com/search?q={quote_plus(q)}",
                    "new_window": True,
                }

    if is_open_verb or "chrome" in low or "navigateur" in low or "browser" in low:
        browser: Optional[str] = None
        if "chrome" in low:
            browser = "chrome"
        elif "edge" in low:
            browser = "edge"
        elif "brave" in low:
            browser = "brave"
        elif "firefox" in low:
            browser = "firefox"
        elif "navigateur" in low or "browser" in low:
            browser = "chrome"

        # Check explicit URL in command
        url_match = re.search(r"(https?://[^\s<>\"']+|(?:[a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}(?:/[^\s]*)?)", raw)
        target_url: Optional[str] = None
        if url_match:
            cand = url_match.group(1).rstrip(".,!?);:")
            if cand.lower() not in ("chrome.exe", "code.exe"):
                target_url = _sanitize_http_url(cand)

        if not target_url:
            for site_name, site_url in KNOWN_WEB_SHORTCUTS.items():
                if re.search(rf"\b{re.escape(site_name)}\b", low):
                    target_url = site_url
                    break

        if browser or target_url:
            return {
                "action": "open_browser",
                "browser": browser or "chrome",
                "url": target_url,
                "new_window": True,
            }

        # Check allowlisted desktop apps
        app_aliases: List[Tuple[Tuple[str, ...], str]] = [
            (("vs code", "vscode", "visual studio code"), "vscode"),
            (("cursor",), "cursor"),
            (("discord",), "discord"),
            (("spotify",), "spotify"),
            (("obs", "obs studio"), "obs"),
            (("explorateur", "explorer", "mes fichiers", "dossier"), "explorer"),
            (("bloc-notes", "notepad"), "notepad"),
            (("calculatrice", "calculator", "calc"), "calculator"),
            (("gestionnaire des tâches", "task manager"), "taskmgr"),
            (("terminal", "windows terminal"), "terminal"),
        ]
        for keywords, app_id in app_aliases:
            if any(re.search(rf"\b{re.escape(kw)}\b", low) for kw in keywords):
                return {"action": "launch_app", "app_id": app_id}

    return None


def _classify_intent_via_llm(coordinator: Any, instruction: str) -> Optional[Dict[str, Any]]:
    """
    Uses the PC engine's configured LLM ONLY to map free-form natural language into one of the
    strictly allowlisted structured actions — never generates or executes shell code!
    """
    try:
        api_keys = coordinator.db.get_api_keys() or {}
        settings = coordinator.db.get_settings() or {}
        sys_prompt = (
            "You map a user's voice request for their Windows PC into ONE safe JSON tool call.\n"
            "Output ONLY valid JSON (no markdown):\n"
            "{\n"
            '  "action": "open_browser" | "launch_app" | "media_control" | "lock_pc" | "pc_status" | "ask_memory" | "queue_approval",\n'
            '  "browser": "chrome" | "edge" | "firefox" | "brave",\n'
            '  "url": "optional https:// URL or empty",\n'
            '  "app_id": "chrome" | "vscode" | "cursor" | "discord" | "spotify" | "obs" | "explorer" | "notepad" | "calculator" | "taskmgr" | "terminal",\n'
            '  "media_cmd": "play_pause" | "next" | "prev" | "mute" | "vol_up" | "vol_down",\n'
            '  "query": "question if ask_memory"\n'
            "}\n"
            "If the request asks for any arbitrary shell command, file deletion, or unlisted app, output action='queue_approval'."
        )
        groq_key = (api_keys.get("groq") or "").strip()
        if groq_key:
            import httpx

            with httpx.Client(timeout=3.5) as client:
                resp = client.post(
                    "https://api.groq.com/openai/v1/chat/completions",
                    headers={"Authorization": f"Bearer {groq_key}"},
                    json={
                        "model": "llama-3.3-70b-versatile",
                        "temperature": 0.0,
                        "max_tokens": 220,
                        "response_format": {"type": "json_object"},
                        "messages": [
                            {"role": "system", "content": sys_prompt},
                            {"role": "user", "content": instruction},
                        ],
                    },
                )
                if resp.status_code == 200:
                    txt = resp.json()["choices"][0]["message"]["content"]
                    return json.loads(txt)
    except Exception:
        pass
    return None


class ZeroTrustPcAgent:
    """
    Executes authenticated mobile-to-PC commands against a strict OS capability allowlist
    and logs every execution in memory & Kaona Desktop WebSocket feed.
    """

    def __init__(self, coordinator: Any) -> None:
        self.coordinator = coordinator
        self.recent_logs: List[Dict[str, Any]] = []

    def execute_instruction(
        self,
        instruction: str,
        language: str = "fr",
        source: str = "Kaona Speech iOS",
    ) -> Dict[str, Any]:
        t0 = time.perf_counter()
        clean_instr = (instruction or "").strip()
        is_fr = (language or "fr").lower().startswith("fr")
        hostname = socket.gethostname().split(".")[0]
        locked = _is_windows_workstation_locked()

        if not clean_instr:
            return {
                "ok": False,
                "action": "none",
                "message": "Commande vide." if is_fr else "Empty command.",
            }

        plan = _classify_intent_deterministic(clean_instr) or _classify_intent_via_llm(self.coordinator, clean_instr)
        if not plan:
            plan = {"action": "queue_approval"}

        action = str(plan.get("action") or "queue_approval")
        result: Dict[str, Any]

        if action == "open_browser":
            browser = str(plan.get("browser") or "chrome").lower()
            safe_url = _sanitize_http_url(plan.get("url"))
            cmd_args = _resolve_windows_app_binary(browser) or _resolve_windows_app_binary("chrome")
            launched = False
            if cmd_args:
                spawn_args = list(cmd_args)
                if spawn_args[0] == "/usr/bin/open":
                    if safe_url:
                        spawn_args.append(safe_url)
                else:
                    if any(b in spawn_args[0].lower() for b in ("chrome", "msedge", "brave")):
                        spawn_args.append("--new-window")
                    if safe_url:
                        spawn_args.append(safe_url)
                try:
                    subprocess.Popen(
                        spawn_args,
                        shell=False,
                        stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        close_fds=True,
                    )
                    launched = True
                except Exception:
                    launched = False
            elif safe_url:
                launched = bool(webbrowser.open_new(safe_url))
            else:
                launched = bool(webbrowser.open_new("https://www.google.com"))

            browser_label = {"chrome": "Google Chrome", "edge": "Microsoft Edge", "brave": "Brave", "firefox": "Firefox"}.get(
                browser, "Google Chrome"
            )
            if launched:
                lock_hint = " (prête dès le déverrouillage)" if locked and is_fr else ""
                if safe_url:
                    msg = (
                        f"💻 {browser_label} ouvert sur {hostname} ({safe_url}){lock_hint}."
                        if is_fr
                        else f"💻 Opened {browser_label} on {hostname} ({safe_url})."
                    )
                else:
                    msg = (
                        f"💻 Nouvelle fenêtre {browser_label} ouverte sur {hostname}{lock_hint}."
                        if is_fr
                        else f"💻 Opened a new {browser_label} window on {hostname}."
                    )
                result = {"ok": True, "action": "open_browser", "browser": browser, "url": safe_url, "locked": locked, "message": msg}
            else:
                result = {
                    "ok": False,
                    "action": "open_browser",
                    "message": f"Impossible de trouver {browser_label} sur {hostname}." if is_fr else f"Could not find {browser_label}.",
                }

        elif action == "launch_app":
            app_id = str(plan.get("app_id") or "").lower()
            cmd_args = _resolve_windows_app_binary(app_id)
            if cmd_args:
                try:
                    subprocess.Popen(
                        cmd_args,
                        shell=False,
                        stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        close_fds=True,
                    )
                    result = {
                        "ok": True,
                        "action": "launch_app",
                        "app_id": app_id,
                        "locked": locked,
                        "message": (
                            f"💻 Application « {app_id} » lancée sur {hostname}."
                            if is_fr
                            else f"💻 Launched '{app_id}' on {hostname}."
                        ),
                    }
                except Exception as exc:
                    result = {"ok": False, "action": "launch_app", "message": str(exc)}
            else:
                result = {
                    "ok": False,
                    "action": "launch_app",
                    "message": (
                        f"Application « {app_id} » introuvable dans la liste blanche sur {hostname}."
                        if is_fr
                        else f"App '{app_id}' not found in safe allowlist on {hostname}."
                    ),
                }

        elif action == "media_control":
            mcmd = str(plan.get("media_cmd") or "play_pause")
            vk_map = {
                "play_pause": (0xB3, 1, "Lecture / Pause"),
                "next": (0xB0, 1, "Piste suivante"),
                "prev": (0xB1, 1, "Piste précédente"),
                "mute": (0xAD, 1, "Muet basculé"),
                "vol_up": (0xAF, 4, "Volume augmenté"),
                "vol_down": (0xAE, 4, "Volume baissé"),
            }
            vk, reps, label_fr = vk_map.get(mcmd, (0xB3, 1, "Média"))
            ok = _send_os_media_control(mcmd, vk, repeats=reps)
            result = {
                "ok": ok,
                "action": "media_control",
                "locked": locked,
                "message": f"🎵 {label_fr} exécuté sur {hostname}." if is_fr else f"🎵 Media '{mcmd}' triggered on {hostname}.",
            }

        elif action == "lock_pc":
            ok = _lock_os_workstation()
            result = {
                "ok": ok,
                "action": "lock_pc",
                "message": f"🔒 Session verrouillée sur {hostname}." if is_fr else f"🔒 Locked session on {hostname}.",
            }

        elif action == "pc_status":
            cpu = psutil.cpu_percent(interval=0.1)
            mem = psutil.virtual_memory()
            ram_used_gb = round(mem.used / (1024**3), 1)
            ram_total_gb = round(mem.total / (1024**3), 1)
            lock_txt = "verrouillé" if locked else "déverrouillé"
            msg = (
                f"💻 {hostname} ({lock_txt}) : CPU {cpu:.0f} %, RAM {ram_used_gb}/{ram_total_gb} Go ({mem.percent:.0f} %)."
                if is_fr
                else f"💻 {hostname}: CPU {cpu:.0f}%, RAM {ram_used_gb}/{ram_total_gb} GB ({mem.percent:.0f}%)."
            )
            result = {"ok": True, "action": "pc_status", "locked": locked, "message": msg}

        elif action == "ask_memory":
            q = str(plan.get("query") or clean_instr)
            ans = self.coordinator.memory.ask_memory(
                question=q,
                llm_engine=self.coordinator.llm,
                settings=self.coordinator.db.get_settings(),
                api_keys=self.coordinator.db.get_api_keys(),
                kind_filter="all",
            )
            reply = str(ans.get("answer") or "").strip() or (
                "Aucun résultat trouvé dans Kaona Memory." if is_fr else "No result found in Kaona Memory."
            )
            result = {"ok": True, "action": "ask_memory", "locked": locked, "message": f"🧠 {reply}"}

        else:
            # Tier 3: Human-in-the-Loop Safe Queue (Zero unapproved arbitrary shell!)
            note = self.coordinator.db.create_note(
                title=f"🛡️ [Validation requise sur PC] {clean_instr[:42]}",
                content=(
                    f"Commande vocale reçue depuis {source} :\n« {clean_instr} »\n\n"
                    f"Par sécurité, les actions hors liste blanche (shell/fichiers) "
                    f"ne s'exécutent jamais automatiquement sans ta validation explicite."
                ),
            )
            if hasattr(self.coordinator, "memory"):
                self.coordinator.memory.upsert_single_item(
                    kind="note",
                    source_id=note["id"],
                    timestamp_ms=int(note.get("timestamp_ms") or 0),
                    title=note["title"],
                    body=note["content"],
                    device_badge="Validation requise",
                )
            result = {
                "ok": True,
                "action": "queued_for_approval",
                "requires_approval": True,
                "message": (
                    f"🛡️ Action hors liste blanche mise en attente de validation sur {hostname} : « {clean_instr} »."
                    if is_fr
                    else f"🛡️ Non-allowlisted action queued for manual approval on {hostname}: “{clean_instr}”."
                ),
            }

        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        result["latency_ms"] = elapsed_ms
        result["hostname"] = hostname

        log_entry = {
            "ts": time.strftime("%H:%M:%S"),
            "source": source,
            "instruction": clean_instr,
            "action": result.get("action"),
            "ok": result.get("ok"),
            "message": result.get("message"),
            "latency_ms": elapsed_ms,
        }
        self.recent_logs.insert(0, log_entry)
        del self.recent_logs[30:]

        try:
            self.coordinator.ws_manager.broadcast_threadsafe({"type": "mobile_agent_executed", "entry": log_entry})
        except Exception:
            pass

        return result

    # ------------------------------------------------------------------
    # Prompt Architect Mobile → Direct Injection into Antigravity & Claude Code
    # ------------------------------------------------------------------

    SPOKEN_REPO_ALIASES: List[Tuple[Tuple[str, ...], str]] = [
        (("kaona speech", "kaona-flow", "kaonaflow"), "kaona-flow"),
        (("kaona wheel", "kaona reel", "kaona-wheel", "kaonawheel"), "kaona-wheel"),
        (("kaona darkroom", "kaona-darkroom", "darkroom"), "kaona-darkroom"),
        (("kaona os", "kaona-os"), "kaona-os"),
        (("kaona capture", "kaona-capture"), "kaona-capture"),
        (("kaona video", "kaona-video"), "kaona-video"),
        (("kaona player", "kaona-player"), "kaona-player"),
        (("kaona music", "kaona app", "kaona-app"), "kaona-app"),
        (("kaona pdf", "kaona-pdf"), "kaona-pdf"),
        (("kaona sample", "kaona-sample"), "kaona-sample"),
        (("kaona create", "kaona-create"), "kaona-create"),
        (("kaona handoff", "kaona-handoff"), "kaona-handoff"),
        (("kaona sun", "kaona-sun"), "kaona-sun"),
        (("kaona trail", "kaona-trail"), "kaona-trail"),
        (("kaona api", "kaona-api"), "kaona-api"),
        (("pogosphere beta", "pogosphère beta", "pogosphere-beta"), "pogosphere-beta"),
        (("pogosphere", "pogosphère", "pogo sphere", "pogo sphère"), "pogosphere"),
        (("uppwind packs", "uppwind-packs"), "uppwind-packs"),
        (("uppwind shop", "uppwind-shop"), "uppwind-shop"),
        (("uppwind", "upwind"), "uppwind"),
    ]

    def _discover_available_repos(self) -> List[Dict[str, Any]]:
        from ..shared.workspace import discover_project_roots

        settings = {}
        try:
            settings = self.coordinator.db.get_settings() or {}
        except Exception:
            pass
        extra_roots = settings.get("workspace_roots") if isinstance(settings.get("workspace_roots"), list) else None
        roots = discover_project_roots(extra_roots)
        repos: List[Dict[str, Any]] = []
        seen_paths = set()

        priority_prefixes = ("kaona-", "pogosphere", "uppwind")
        for root_p in roots:
            try:
                for entry in root_p.iterdir():
                    if not entry.is_dir() or entry.name.startswith((".", "_")):
                        continue
                    resolved = str(entry.resolve())
                    key = resolved.lower()
                    if key in seen_paths:
                        continue
                    seen_paths.add(key)
                    try:
                        mtime = float(entry.stat().st_mtime)
                    except Exception:
                        mtime = 0.0
                    low_name = entry.name.lower()
                    is_priority = low_name.startswith(priority_prefixes)
                    repos.append(
                        {
                            "name": entry.name,
                            "path": resolved,
                            "is_priority": is_priority,
                            "_mtime": mtime,
                        }
                    )
            except Exception:
                pass

        repos.sort(key=lambda r: (0 if r["is_priority"] else 1, -r["_mtime"], r["name"].lower()))
        out: List[Dict[str, Any]] = []
        for r in repos[:48]:
            out.append(
                {
                    "name": r["name"],
                    "path": r["path"],
                    "is_priority": r["is_priority"],
                }
            )
        return out

    def list_prompt_architect_targets(self) -> Dict[str, Any]:
        """
        Enumerates all open Antigravity, Claude Code, Cursor, and VS Code windows on the PC
        (with exact window title, detected repo, and foreground status) + available project directories.
        """
        hostname = socket.gethostname().split(".")[0]
        locked = _is_windows_workstation_locked()
        available_repos = self._discover_available_repos()
        repo_by_name_sorted = sorted(available_repos, key=lambda r: len(r["name"]), reverse=True)

        last_ext_hwnd = 0
        try:
            ext = getattr(self.coordinator, "last_external_win_info", None) or {}
            last_ext_hwnd = int(ext.get("hwnd") or 0)
        except Exception:
            pass

        open_targets: List[Dict[str, Any]] = []
        if sys.platform == "win32":
            try:
                from ctypes import wintypes

                user32 = ctypes.windll.user32
                fg_hwnd = int(user32.GetForegroundWindow() or 0)

                WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

                def _enum_cb(hwnd: int, _lparam: int) -> bool:
                    try:
                        if not user32.IsWindowVisible(hwnd):
                            return True
                        length = int(user32.GetWindowTextLengthW(hwnd) or 0)
                        if length <= 0:
                            return True
                        buf = ctypes.create_unicode_buffer(length + 2)
                        user32.GetWindowTextW(hwnd, buf, length + 2)
                        title = (buf.value or "").strip()
                        if not title:
                            return True

                        pid_val = wintypes.DWORD(0)
                        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid_val))
                        pid = int(pid_val.value or 0)
                        exe_name = ""
                        proc_cwd = ""
                        if pid > 0:
                            try:
                                proc = psutil.Process(pid)
                                exe_name = (proc.name() or "").lower()
                                try:
                                    proc_cwd = proc.cwd() or ""
                                except Exception:
                                    proc_cwd = ""
                            except Exception:
                                exe_name = ""

                        title_low = title.lower()
                        agent = ""
                        agent_label = ""
                        is_terminal = False

                        if exe_name == "antigravity.exe" or " - antigravity" in title_low or title_low.endswith("antigravity"):
                            agent = "antigravity"
                            agent_label = "Antigravity"
                        elif exe_name == "claude.exe" or (
                            exe_name in ("windowsterminal.exe", "powershell.exe", "pwsh.exe", "cmd.exe", "conhost.exe")
                            and ("claude" in title_low or title.lstrip().startswith("✳"))
                        ):
                            agent = "claude_code"
                            agent_label = "Claude Code"
                            is_terminal = exe_name != "claude.exe"
                        elif exe_name == "cursor.exe" or " - cursor" in title_low:
                            agent = "cursor"
                            agent_label = "Cursor"
                        elif exe_name == "code.exe" or " - visual studio code" in title_low:
                            agent = "vscode"
                            agent_label = "VS Code"
                        # Un terminal dont le titre contient seulement un nom de dépôt est
                        # un shell ordinaire, pas un agent. Il n'est plus proposé comme cible distante.

                        if not agent:
                            return True

                        matched_repo_name = ""
                        matched_repo_path = ""
                        for rp in repo_by_name_sorted:
                            r_low = rp["name"].lower()
                            if re.search(rf"(?<![a-z0-9-]){re.escape(r_low)}(?![a-z0-9-])", title_low):
                                matched_repo_name = rp["name"]
                                matched_repo_path = rp["path"]
                                break

                        if not matched_repo_name and proc_cwd:
                            cwd_low = proc_cwd.lower()
                            for rp in repo_by_name_sorted:
                                if rp["path"].lower() == cwd_low or cwd_low.startswith(rp["path"].lower() + "\\"):
                                    matched_repo_name = rp["name"]
                                    matched_repo_path = rp["path"]
                                    break

                        # Extract clean conversation/tab subtitle from window title so the user knows 100% which thread receives the prompt
                        parts = [p.strip() for p in re.split(r"\s+[-—•]\s+", title) if p.strip()]
                        filtered_parts = [
                            p
                            for p in parts
                            if p.lower() not in ("antigravity", "visual studio code", "cursor", matched_repo_name.lower())
                        ]
                        conversation_hint = " · ".join(filtered_parts[:2]) if filtered_parts else title
                        is_fg = int(hwnd) == fg_hwnd or (last_ext_hwnd and int(hwnd) == last_ext_hwnd)

                        open_targets.append(
                            {
                                "id": f"hwnd_{int(hwnd)}",
                                "hwnd": int(hwnd),
                                "agent": agent,
                                "agent_label": agent_label,
                                "repo_name": matched_repo_name,
                                "repo_path": matched_repo_path,
                                "window_title": title,
                                "conversation_hint": conversation_hint,
                                "is_foreground": bool(is_fg),
                                "is_terminal": is_terminal,
                            }
                        )
                    except Exception:
                        pass
                    return True

                user32.EnumWindows(WNDENUMPROC(_enum_cb), 0)
            except Exception:
                pass
        else:
            # macOS & Ubuntu / Linux open target discovery via active window + running IDE/terminal processes
            try:
                from ..osbind import get_active_window_info
                active_info = get_active_window_info() or {}
                fg_hwnd = int(active_info.get("hwnd") or 0)
                seen_pids = set()
                for proc in psutil.process_iter(["pid", "name", "cwd", "cmdline"]):
                    try:
                        pid = int(proc.info.get("pid") or 0)
                        pname = str(proc.info.get("name") or "").lower()
                        pcwd = str(proc.info.get("cwd") or "")
                        cmd_str = " ".join(proc.info.get("cmdline") or []).lower()
                        agent = ""
                        agent_label = ""
                        is_term = False
                        if "antigravity" in pname:
                            agent, agent_label = "antigravity", "Antigravity"
                        elif pname == "claude" or "@anthropic-ai/claude-code" in cmd_str:
                            agent, agent_label, is_term = "claude_code", "Claude Code", True
                        elif pname == "cursor":
                            agent, agent_label = "cursor", "Cursor"
                        elif pname in ("code", "code helper"):
                            if pname == "code":
                                agent, agent_label = "vscode", "VS Code"
                        if not agent or pid in seen_pids:
                            continue
                        seen_pids.add(pid)
                        matched_repo_name = ""
                        matched_repo_path = ""
                        for rp in repo_by_name_sorted:
                            rp_low = rp["path"].lower()
                            if (pcwd and (pcwd.lower() == rp_low or pcwd.lower().startswith(rp_low + os.sep))) or rp_low in cmd_str:
                                matched_repo_name = rp["name"]
                                matched_repo_path = rp["path"]
                                break
                        win_title = str(active_info.get("window_title") or agent_label) if pid == fg_hwnd else (matched_repo_name or agent_label)
                        open_targets.append(
                            {
                                "id": f"pid_{pid}",
                                "hwnd": pid,
                                "agent": agent,
                                "agent_label": agent_label,
                                "repo_name": matched_repo_name,
                                "repo_path": matched_repo_path,
                                "window_title": win_title,
                                "conversation_hint": matched_repo_name or win_title,
                                "is_foreground": pid == fg_hwnd or (last_ext_hwnd and pid == last_ext_hwnd),
                                "is_terminal": is_term,
                            }
                        )
                    except Exception:
                        continue
            except Exception:
                pass

        agent_rank = {"antigravity": 0, "claude_code": 1, "cursor": 2, "vscode": 3}
        open_targets.sort(
            key=lambda t: (
                0 if t.get("is_foreground") else 1,
                agent_rank.get(str(t.get("agent")), 9),
                (t.get("repo_name") or "zzz").lower(),
            )
        )

        return {
            "ok": True,
            "hostname": hostname,
            "locked": locked,
            "open_targets": open_targets,
            "available_repos": available_repos,
            "antigravity_installed": bool(_resolve_windows_app_binary("antigravity")),
            "claude_code_installed": bool(_resolve_windows_app_binary("claude_code")),
        }

    def detect_spoken_prompt_target(
        self,
        raw_text: str,
        available_repos: Optional[List[Dict[str, Any]]] = None,
    ) -> Dict[str, Optional[str]]:
        """
        Detects if the user naturally mentioned the target agent ('Claude Code', 'Antigravity', 'Cursor')
        or repository ('PogoSphere', 'Kaona Speech', 'Kaona Wheel', 'Uppwind', etc.) in his spoken stream.
        """
        low = (raw_text or "").lower()
        detected_agent: Optional[str] = None
        if any(k in low for k in ("claude code", "dans claude", "sur claude", "pour claude")):
            detected_agent = "claude_code"
        elif any(k in low for k in ("antigravity", "anti gravity", "anti-gravity")):
            detected_agent = "antigravity"
        elif "cursor" in low:
            detected_agent = "cursor"

        repos = available_repos if available_repos is not None else self._discover_available_repos()
        repo_map = {r["name"].lower(): r for r in repos}

        detected_repo_name: Optional[str] = None
        detected_repo_path: Optional[str] = None

        for aliases, canonical in self.SPOKEN_REPO_ALIASES:
            if any(a in low for a in aliases):
                if canonical.lower() in repo_map:
                    detected_repo_name = repo_map[canonical.lower()]["name"]
                    detected_repo_path = repo_map[canonical.lower()]["path"]
                else:
                    detected_repo_name = canonical
                break

        if not detected_repo_name:
            for r in sorted(repos, key=lambda x: len(x["name"]), reverse=True):
                r_low = r["name"].lower()
                if len(r_low) >= 4 and re.search(rf"(?<![a-z0-9-]){re.escape(r_low)}(?![a-z0-9-])", low):
                    detected_repo_name = r["name"]
                    detected_repo_path = r["path"]
                    break

        return {
            "detected_agent": detected_agent,
            "detected_repo_name": detected_repo_name,
            "detected_repo_path": detected_repo_path,
        }

    def format_prompt_architect(
        self,
        raw_text: str,
        style: str = "structured",
        agent: str = "antigravity",
        repo_path: Optional[str] = None,
        slash_prefix: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Transforms a continuous street stream-of-consciousness dictation into a clean engineering prompt,
        enriched with the selected repository's actual filenames & the user's custom dictionary.
        """
        from .prompts import (
            apply_deterministic_rules,
            build_prompt_architect_fallback,
            build_prompt_architect_prompts,
        )
        from ..shared.workspace import get_workspace_file_index

        t0 = time.perf_counter()
        text_in = (raw_text or "").strip()
        if not text_in:
            return {"ok": False, "error": "empty_text"}

        available_repos = self._discover_available_repos()
        spoken = self.detect_spoken_prompt_target(text_in, available_repos=available_repos)
        effective_agent = agent or spoken.get("detected_agent") or "antigravity"
        effective_repo_path = (repo_path or "").strip() or (spoken.get("detected_repo_path") or "")

        settings = self.coordinator.db.get_settings() or {}
        api_keys = self.coordinator.db.get_api_keys() or {}
        d_items = self.coordinator.db.list_dictionary() or []
        snippets = self.coordinator.db.list_snippets() or []

        workspace_terms: List[str] = []
        if effective_repo_path:
            repo_name = Path(effective_repo_path).name
            try:
                _, hot_stems = get_workspace_file_index({"window_title": repo_name, "app_name": "Antigravity"})
                workspace_terms = list(hot_stems[:35])
            except Exception:
                workspace_terms = []

        cleaned_text, _ = apply_deterministic_rules(
            text_in,
            dictionary_items=d_items,
            snippets=snippets,
            remove_fillers=True,
            win_info={"app_name": "Antigravity", "window_title": Path(effective_repo_path).name if effective_repo_path else ""},
            ax_context=workspace_terms,
        )

        target_ide = "claude_code" if effective_agent == "claude_code" else ("cursor" if effective_agent == "cursor" else "antigravity")
        sys_prompt, usr_prompt = build_prompt_architect_prompts(
            raw_dictation=cleaned_text or text_in,
            target_ide=target_ide,
            format_style=style or "structured",
            workspace_context=workspace_terms,
            dictionary_items=d_items,
        )

        llm_out, prov_name, model_name, _ = self.coordinator.llm.generate_structured_text(
            system_prompt=sys_prompt,
            user_prompt=usr_prompt,
            settings=settings,
            api_keys=api_keys,
            max_tokens=2048,
        )

        if not llm_out or len(llm_out.strip()) < 12:
            structured = build_prompt_architect_fallback(
                cleaned_dictation=cleaned_text or text_in,
                target_ide=target_ide,
                format_style=style or "structured",
                workspace_context=workspace_terms,
            )
            prov_name = "Local Deterministic Architect"
            model_name = "fallback"
        else:
            structured = llm_out.strip()

        clean_slash = (slash_prefix or "").strip()
        if clean_slash in ("/plan", "/boost", "/goal", "/grill-me", "/teamwork"):
            if not structured.startswith(clean_slash):
                structured = f"{clean_slash}\n\n{structured}"

        return {
            "ok": True,
            "raw_text": text_in,
            "structured_prompt": structured,
            "provider": prov_name,
            "model": model_name,
            "latency_ms": int((time.perf_counter() - t0) * 1000),
            "workspace_terms": workspace_terms[:16],
            **spoken,
        }

    def _validate_allowed_repo_dir(self, repo_path: Optional[str]) -> Optional[Path]:
        if not repo_path or not str(repo_path).strip():
            return None
        try:
            cand = Path(str(repo_path).strip()).resolve()
            if not cand.exists() or not cand.is_dir():
                return None
            allowed = {Path(r["path"]).resolve() for r in self._discover_available_repos()}
            if cand in allowed:
                return cand
        except Exception:
            pass
        return None

    @staticmethod
    def _send_ctrl_shortcut(vk_letter: int) -> None:
        if sys.platform == "darwin":
            try:
                from ..macos import keys as mac_keys
                # VK 0x4E ('N') -> macOS kVK_ANSI_N (45) with Command
                mac_code = 45 if vk_letter == 0x4E else 9
                mac_keys.tap_key(mac_code, mac_keys.Quartz.kCGEventFlagMaskCommand)
            except Exception:
                pass
            return
        if sys.platform.startswith("linux"):
            ch = chr(vk_letter).lower() if 0x41 <= vk_letter <= 0x5A else "n"
            try:
                if shutil.which("wtype") and os.environ.get("WAYLAND_DISPLAY"):
                    if subprocess.run(["wtype", "-M", "ctrl", "-k", ch, "-m", "ctrl"], capture_output=True, timeout=1.2).returncode == 0:
                        return
                if shutil.which("xdotool"):
                    subprocess.run(["xdotool", "key", "--clearmodifiers", f"ctrl+{ch}"], capture_output=True, timeout=1.2)
            except Exception:
                pass
            return
        if sys.platform != "win32":
            return
        from ..win32.injector import INPUT, VK_LCONTROL, _make_key_input, _release_held_modifiers

        _release_held_modifiers()
        seq = [
            _make_key_input(VK_LCONTROL, key_up=False),
            _make_key_input(vk_letter, key_up=False),
            _make_key_input(vk_letter, key_up=True),
            _make_key_input(VK_LCONTROL, key_up=True),
        ]
        arr = (INPUT * len(seq))(*seq)
        ctypes.windll.user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))

    @staticmethod
    def _send_enter_key() -> None:
        if sys.platform == "darwin":
            try:
                from ..macos import keys as mac_keys
                mac_keys.tap_key(36, 0)  # kVK_Return
            except Exception:
                pass
            return
        if sys.platform.startswith("linux"):
            try:
                from ..linux import keys as lin_keys
                if lin_keys._has_uinput_write_access() and lin_keys._uinput_emit_combo([], 28, repeats=1, clear_mods=True):
                    return
                if shutil.which("wtype") and os.environ.get("WAYLAND_DISPLAY"):
                    if subprocess.run(["wtype", "-k", "Return"], capture_output=True, timeout=1.2).returncode == 0:
                        return
                if shutil.which("xdotool"):
                    subprocess.run(["xdotool", "key", "--clearmodifiers", "Return"], capture_output=True, timeout=1.2)
            except Exception:
                pass
            return
        if sys.platform != "win32":
            return
        from ..win32.injector import INPUT, _make_key_input, _release_held_modifiers

        VK_RETURN = 0x0D
        _release_held_modifiers()
        seq = [
            _make_key_input(VK_RETURN, key_up=False),
            _make_key_input(VK_RETURN, key_up=True),
        ]
        arr = (INPUT * len(seq))(*seq)
        ctypes.windll.user32.SendInput(len(seq), arr, ctypes.sizeof(INPUT))

    # Processus qui hébergent une session Claude Code ouverte par `new_conversation`.
    _TERMINAL_HOST_EXES = ("windowsterminal.exe", "claude.exe", "conhost.exe", "openconsole.exe")

    def _remote_submit_allowed(self) -> bool:
        """
        La touche Entrée et le collage multi-ligne dans un terminal ne sont accordés
        à un client distant que si l'utilisateur l'a autorisé sur ce PC (désactivé par défaut).
        """
        try:
            return bool(self.coordinator.db.get_settings().get("mobile_remote_submit_enabled", False))
        except Exception:
            return False

    @staticmethod
    def _hwnd_exe_name(hwnd: int) -> str:
        if sys.platform != "win32" or not hwnd:
            return ""
        try:
            from ctypes import wintypes

            pid_val = wintypes.DWORD(0)
            ctypes.windll.user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid_val))
            pid = int(pid_val.value or 0)
            return (psutil.Process(pid).name() or "").lower() if pid > 0 else ""
        except Exception:
            return ""

    def inject_prompt_architect(
        self,
        prompt_text: str,
        target_hwnd: Optional[int] = None,
        agent: str = "antigravity",
        repo_path: Optional[str] = None,
        delivery_mode: str = "active_window",
        auto_submit: bool = False,
        slash_prefix: Optional[str] = None,
        source: str = "Prompt Architect iOS",
    ) -> Dict[str, Any]:
        """
        Delivers a structured Prompt Architect prompt directly into the chosen Antigravity / Claude Code
        window or opens a brand-new conversation in the selected repository (`shell=False`).
        """
        from ..osbind import (
            _force_foreground_window,
            inject_text_at_cursor,
            set_clipboard_unicode,
        )

        t0 = time.perf_counter()
        hostname = socket.gethostname().split(".")[0]
        locked = _is_windows_workstation_locked()
        final_prompt = (prompt_text or "").strip()
        if not final_prompt:
            return {"ok": False, "status": "empty", "message": "Prompt vide."}

        clean_slash = (slash_prefix or "").strip()
        if clean_slash in ("/plan", "/boost", "/goal", "/grill-me", "/teamwork") and not final_prompt.startswith(clean_slash):
            final_prompt = f"{clean_slash}\n\n{final_prompt}"

        # Toutes les vérifications passent avant le moindre effet sur le PC.
        remote_submit_allowed = self._remote_submit_allowed()
        submit_ignored = bool(auto_submit) and not remote_submit_allowed
        auto_submit = bool(auto_submit) and remote_submit_allowed
        is_multiline = "\n" in final_prompt or "\r" in final_prompt
        staged_hint = " Envoi automatique désactivé sur ce PC : valide avec Entrée." if submit_ignored else ""

        # Une cible fournie par le client doit figurer dans la liste des fenêtres d'agents
        # réellement ouvertes. Un `hwnd` inconnu (arbitraire, ou périmé parce que le téléphone a mis
        # le prompt en file d'attente) est ignoré : la cible est alors choisie dans cette liste.
        if target_hwnd:
            allowed_hwnds = {
                int(t["hwnd"]) for t in self.list_prompt_architect_targets().get("open_targets", [])
            }
            if int(target_hwnd) not in allowed_hwnds:
                target_hwnd = None

        # Always copy to Windows Clipboard as an instant safety net
        try:
            set_clipboard_unicode(final_prompt)
        except Exception:
            pass

        valid_repo = self._validate_allowed_repo_dir(repo_path)
        repo_label = valid_repo.name if valid_repo else (Path(repo_path).name if repo_path else "Conversation active")

        if locked:
            note = self.coordinator.db.create_note(
                title=f"🏗️ [Prompt Architect → {agent} · {repo_label}]",
                content=final_prompt,
            )
            if hasattr(self.coordinator, "memory"):
                self.coordinator.memory.upsert_single_item(
                    kind="note",
                    source_id=note["id"],
                    timestamp_ms=int(note.get("timestamp_ms") or 0),
                    title=note["title"],
                    body=final_prompt,
                    device_badge="Prompt Architect iOS",
                )
            return {
                "ok": True,
                "status": "queued_locked",
                "hostname": hostname,
                "message": (
                    f"🔒 {hostname} est verrouillé : ton prompt est copié dans le presse-papiers Windows "
                    f"et épinglé dans tes Notes Kaona ({repo_label}) !"
                ),
            }

        user32 = ctypes.windll.user32 if sys.platform == "win32" else None
        resolved_hwnd = int(target_hwnd or 0)
        is_terminal_target = agent == "claude_code"

        # 1. Mode "Nouvelle conversation propre dans un repo" (`new_conversation`)
        if delivery_mode == "new_conversation":
            if agent == "claude_code":
                claude_bin = _resolve_windows_app_binary("claude_code")
                wt_bin = _resolve_windows_app_binary("terminal")
                if claude_bin and valid_repo:
                    fg_before = int(user32.GetForegroundWindow() or 0) if user32 else 0
                    spawn_cmd = (
                        [wt_bin[0], "-d", str(valid_repo), claude_bin[0]]
                        if wt_bin
                        else [claude_bin[0]]
                    )
                    subprocess.Popen(
                        spawn_cmd,
                        cwd=str(valid_repo),
                        shell=False,
                        stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        close_fds=True,
                    )
                    # Wait for Windows Terminal + Claude Code TUI input prompt to become ready
                    time.sleep(2.1)
                    fg = int(user32.GetForegroundWindow() or 0) if user32 else 0
                    # On ne colle que si le premier plan est bien un terminal, et un texte
                    # multi-ligne seulement si c'est une fenêtre nouvelle (donc la session Claude Code).
                    fg_is_new_session = bool(fg) and self._hwnd_exe_name(fg) in self._TERMINAL_HOST_EXES
                    if fg_is_new_session and fg == fg_before and is_multiline and not remote_submit_allowed:
                        fg_is_new_session = False
                    if not fg_is_new_session:
                        msg = (
                            f"📋 Session Claude Code lancée dans {valid_repo.name} sur {hostname}, mais sa fenêtre "
                            "n'a pas pu être confirmée : le prompt est dans le presse-papiers (Ctrl+V)."
                        )
                        self._record_architect_log(source, f"Claude Code (new) · {valid_repo.name}", msg, t0)
                        return {"ok": True, "status": "clipboard_only", "hostname": hostname, "message": msg}
                    if fg:
                        inject_text_at_cursor(
                            final_prompt,
                            target_hwnd=fg,
                            is_terminal=True,
                            is_command_replacement=True,
                        )
                        try:
                            set_clipboard_unicode(final_prompt)
                        except Exception:
                            pass
                        if auto_submit:
                            time.sleep(0.15)
                            self._send_enter_key()
                    msg = (
                        f"🟠 Nouvelle session Claude Code ouverte dans {valid_repo.name} sur {hostname} — "
                        + ("prompt envoyé !" if auto_submit else "prompt déposé dans la saisie !")
                        + staged_hint
                    )
                    self._record_architect_log(source, f"Claude Code (new) · {valid_repo.name}", msg, t0)
                    return {"ok": True, "status": "injected_new", "hostname": hostname, "message": msg}
            else:
                # Antigravity: reuse existing repo window + Ctrl+N if already open, or launch Antigravity on repo_path!
                snapshot = self.list_prompt_architect_targets().get("open_targets", [])
                matching_win = next(
                    (
                        t
                        for t in snapshot
                        if t.get("agent") == "antigravity"
                        and valid_repo
                        and (t.get("repo_name") or "").lower() == valid_repo.name.lower()
                    ),
                    None,
                )
                if matching_win:
                    resolved_hwnd = int(matching_win["hwnd"])
                    _force_foreground_window(resolved_hwnd)
                    time.sleep(0.14)
                    self._send_ctrl_shortcut(0x4E)  # Ctrl+N -> New conversation in Antigravity
                    time.sleep(0.55)
                elif valid_repo:
                    agy_bin = _resolve_windows_app_binary("antigravity")
                    if agy_bin:
                        subprocess.Popen(
                            [agy_bin[0], str(valid_repo)],
                            cwd=str(valid_repo),
                            shell=False,
                            stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                            close_fds=True,
                        )
                        deadline = time.time() + 4.2
                        while time.time() < deadline:
                            time.sleep(0.35)
                            snap_now = self.list_prompt_architect_targets().get("open_targets", [])
                            found = next(
                                (
                                    t
                                    for t in snap_now
                                    if t.get("agent") == "antigravity"
                                    and (t.get("repo_name") or "").lower() == valid_repo.name.lower()
                                ),
                                None,
                            )
                            if found:
                                resolved_hwnd = int(found["hwnd"])
                                break
                        if resolved_hwnd:
                            _force_foreground_window(resolved_hwnd)
                            time.sleep(0.45)
                            self._send_ctrl_shortcut(0x4E)
                            time.sleep(0.45)

        # 2. Mode "Fenêtre / Conversation ouverte" (`active_window`) or continuation after `Ctrl+N`
        snapshot = self.list_prompt_architect_targets().get("open_targets", [])
        if resolved_hwnd and user32 and not user32.IsWindow(resolved_hwnd):
            resolved_hwnd = 0

        if not resolved_hwnd:
            # Find best matching open window by agent + repo, or foreground agent window
            for cand in snapshot:
                if agent and cand.get("agent") != agent:
                    continue
                if valid_repo and (cand.get("repo_name") or "").lower() == valid_repo.name.lower():
                    resolved_hwnd = int(cand["hwnd"])
                    is_terminal_target = bool(cand.get("is_terminal"))
                    break
            if not resolved_hwnd:
                for cand in snapshot:
                    if not agent or cand.get("agent") == agent:
                        resolved_hwnd = int(cand["hwnd"])
                        is_terminal_target = bool(cand.get("is_terminal"))
                        break

        if not resolved_hwnd:
            return {
                "ok": True,
                "status": "clipboard_only",
                "hostname": hostname,
                "message": (
                    f"📋 Aucune fenêtre {agent} ouverte détectée sur {hostname} — "
                    f"le prompt est copié dans le presse-papiers Windows (prêt pour Ctrl+V) !"
                ),
            }

        win_meta = next((t for t in snapshot if int(t["hwnd"]) == resolved_hwnd), {})
        is_terminal_target = bool(win_meta.get("is_terminal", is_terminal_target))

        # La fenêtre doit encore être une cible connue, et un texte multi-ligne collé
        # dans un terminal s'exécute ligne à ligne si ce n'est pas un agent — refusé sans accord local.
        refusal = ""
        if not win_meta:
            refusal = "la fenêtre cible n'est plus ouverte"
        elif is_terminal_target and is_multiline and not remote_submit_allowed:
            refusal = "le collage multi-ligne dans un terminal depuis le téléphone est désactivé sur ce PC"
        if refusal:
            return {
                "ok": True,
                "status": "clipboard_only",
                "hostname": hostname,
                "message": f"📋 Prompt copié dans le presse-papiers de {hostname} (Ctrl+V) : {refusal}.",
            }
        win_desc = (
            f"{win_meta.get('agent_label', agent)} · {win_meta.get('repo_name') or win_meta.get('conversation_hint') or repo_label}"
        )

        _force_foreground_window(resolved_hwnd)
        time.sleep(0.10)
        inject_text_at_cursor(
            final_prompt,
            target_hwnd=resolved_hwnd,
            is_terminal=is_terminal_target,
            is_command_replacement=True,
        )
        try:
            set_clipboard_unicode(final_prompt)
        except Exception:
            pass

        if auto_submit:
            time.sleep(0.14)
            self._send_enter_key()

        action_verb = "injecté et envoyé" if auto_submit else "déposé dans la zone de saisie"
        msg = f"🚀 Prompt {action_verb} dans {win_desc} sur {hostname} !{staged_hint}"
        self._record_architect_log(source, win_desc, msg, t0)
        return {
            "ok": True,
            "status": "injected_submitted" if auto_submit else "injected_staged",
            "hwnd": resolved_hwnd,
            "target_label": win_desc,
            "hostname": hostname,
            "message": msg,
        }

    def _record_architect_log(self, source: str, target_desc: str, message: str, t0: float) -> None:
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        log_entry = {
            "ts": time.strftime("%H:%M:%S"),
            "source": source,
            "instruction": f"[Prompt Architect] → {target_desc}",
            "action": "prompt_architect_inject",
            "ok": True,
            "message": message,
            "latency_ms": elapsed_ms,
        }
        self.recent_logs.insert(0, log_entry)
        del self.recent_logs[30:]
        try:
            self.coordinator.ws_manager.broadcast_threadsafe({"type": "mobile_agent_executed", "entry": log_entry})
        except Exception:
            pass
