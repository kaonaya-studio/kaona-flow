"""Ubuntu / Linux implementations of the platform functions imported by `engine/main.py`.
Supports X11 (`xdotool`/`xprop`), GNOME Wayland, KDE Plasma (`kdotool`), Sway (`swaymsg`),
Hyprland (`hyprctl`), PipeWire/PulseAudio microphones, PRIMARY selection, and Tesseract OCR."""

from __future__ import annotations

import base64
import json
import os
import re
import shutil
import subprocess
import tempfile
import threading
import time
import unicodedata
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Set, Tuple

import psutil

from ..shared.ascii_int import is_ascii_uint, parse_ascii_uint
from . import keys

TERMINAL_EXES: Set[str] = {
    "gnome-terminal",
    "gnome-terminal-server",
    "kgx",
    "ptyxis",
    "konsole",
    "kitty",
    "alacritty",
    "wezterm",
    "wezterm-gui",
    "foot",
    "tilix",
    "xfce4-terminal",
    "mate-terminal",
    "terminator",
    "warp",
    "warp-terminal",
    "xterm",
    "urxvt",
    "ghostty",
}

LINUX_APP_FRIENDLY_MAP: Dict[str, str] = {
    "antigravity": "Antigravity",
    "code": "VS Code",
    "code-oss": "VS Code",
    "codium": "VSCodium",
    "cursor": "Cursor",
    "windsurf": "Windsurf",
    "claude": "Claude",
    "discord": "Discord",
    "vesktop": "Discord",
    "slack": "Slack",
    "telegram-desktop": "Telegram",
    "thunderbird": "Thunderbird",
    "obsidian": "Obsidian",
    "notion-app": "Notion",
    "resolve": "DaVinci Resolve",
    "ardour": "Ardour",
    "bitwig-studio": "Bitwig Studio",
    "brave": "Brave",
    "brave-browser": "Brave",
    "google-chrome": "Chrome",
    "chromium": "Chromium",
    "firefox": "Firefox",
    "nautilus": "Files",
    "dolphin": "Dolphin",
}

BROWSER_EXES: Set[str] = {
    "brave", "brave-browser", "google-chrome", "chrome", "chromium", "firefox", "microsoft-edge", "vivaldi", "zen",
}

NON_TEXT_LINUX_EXES: Set[str] = {
    "spotify", "vlc", "mpv", "totem", "eog", "loupe", "gnome-system-monitor",
}

DESKTOP_SHELL_EXES: Set[str] = {
    "gnome-shell", "plasmashell", "xfdesktop", "ding", "nautilus-desktop", "nemo-desktop",
}


def _query_hyprland_window() -> Optional[Dict[str, Any]]:
    if not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE") or not shutil.which("hyprctl"):
        return None
    try:
        out = subprocess.check_output(["hyprctl", "activewindow", "-j"], text=True, timeout=0.6)
        data = json.loads(out)
        if not isinstance(data, dict) or not data.get("pid"):
            return None
        pid = int(data.get("pid") or 0)
        at = data.get("at") or [0, 0]
        sz = data.get("size") or [0, 0]
        bounds = (
            {"x": int(at[0]), "y": int(at[1]), "width": int(sz[0]), "height": int(sz[1])}
            if len(at) >= 2 and len(sz) >= 2 and int(sz[0]) > 0
            else None
        )
        return {
            "hwnd": pid,
            "pid": pid,
            "class_name": str(data.get("class") or ""),
            "window_title": str(data.get("title") or ""),
            "bounds": bounds,
        }
    except Exception:
        return None


def _query_sway_window() -> Optional[Dict[str, Any]]:
    if not os.environ.get("SWAYSOCK") or not shutil.which("swaymsg"):
        return None
    try:
        out = subprocess.check_output(["swaymsg", "-t", "get_tree"], text=True, timeout=0.8)
        tree = json.loads(out)

        def _find_focused(node: Dict[str, Any]) -> Optional[Dict[str, Any]]:
            if node.get("focused") and (node.get("pid") or node.get("name")):
                return node
            for child in (node.get("nodes") or []) + (node.get("floating_nodes") or []):
                found = _find_focused(child)
                if found:
                    return found
            return None

        foc = _find_focused(tree)
        if not foc:
            return None
        pid = int(foc.get("pid") or 0)
        rect = foc.get("rect") or {}
        bounds = (
            {
                "x": int(rect.get("x") or 0),
                "y": int(rect.get("y") or 0),
                "width": int(rect.get("width") or 0),
                "height": int(rect.get("height") or 0),
            }
            if int(rect.get("width") or 0) > 0
            else None
        )
        return {
            "hwnd": int(foc.get("id") or pid),
            "pid": pid,
            "class_name": str(foc.get("app_id") or (foc.get("window_properties") or {}).get("class") or ""),
            "window_title": str(foc.get("name") or ""),
            "bounds": bounds,
        }
    except Exception:
        return None


def _query_kdotool_window() -> Optional[Dict[str, Any]]:
    if not shutil.which("kdotool"):
        return None
    try:
        wid = subprocess.check_output(["kdotool", "getactivewindow"], text=True, timeout=0.6).strip()
        if not wid:
            return None
        title = subprocess.check_output(["kdotool", "getwindowname", wid], text=True, timeout=0.6).strip()
        pid_s = subprocess.check_output(["kdotool", "getwindowpid", wid], text=True, timeout=0.6).strip()
        cls_s = subprocess.check_output(["kdotool", "getwindowclassname", wid], text=True, timeout=0.6).strip()
        pid = parse_ascii_uint(pid_s) or 0
        return {
            "hwnd": pid or hash(wid) & 0x7FFFFFFF,
            "pid": pid,
            "class_name": cls_s,
            "window_title": title,
            "bounds": None,
        }
    except Exception:
        return None


def _query_xdotool_window() -> Optional[Dict[str, Any]]:
    if not shutil.which("xdotool"):
        return None
    try:
        wid = subprocess.check_output(
            ["xdotool", "getactivewindow"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=0.6,
        ).strip()
        if not is_ascii_uint(wid):
            return None
        win_id = int(wid)
        title = ""
        try:
            title = subprocess.check_output(
                ["xdotool", "getwindowname", wid],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=0.5,
            ).strip()
        except Exception:
            pass
        pid = 0
        try:
            pid_s = subprocess.check_output(
                ["xdotool", "getwindowpid", wid],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=0.5,
            ).strip()
            if is_ascii_uint(pid_s):
                pid = int(pid_s)
        except Exception:
            pass
        cls_name = ""
        if shutil.which("xprop"):
            try:
                xp = subprocess.check_output(
                    ["xprop", "-id", wid, "WM_CLASS"],
                    stderr=subprocess.DEVNULL,
                    text=True,
                    timeout=0.5,
                )
                m = re.findall(r'"([^"]+)"', xp)
                if m:
                    cls_name = m[-1]
            except Exception:
                pass
        bounds = None
        try:
            geom = subprocess.check_output(
                ["xdotool", "getwindowgeometry", "--shell", wid],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=0.5,
            )
            kv: Dict[str, int] = {}
            for ln in geom.splitlines():
                if "=" in ln:
                    k, v = ln.split("=", 1)
                    if is_ascii_uint(v.strip().lstrip("-")):
                        kv[k.strip()] = int(v.strip())
            if kv.get("WIDTH", 0) > 0 and kv.get("HEIGHT", 0) > 0:
                bounds = {"x": kv.get("X", 0), "y": kv.get("Y", 0), "width": kv["WIDTH"], "height": kv["HEIGHT"]}
        except Exception:
            pass
        return {
            "hwnd": win_id,
            "pid": pid,
            "class_name": cls_name,
            "window_title": title,
            "bounds": bounds,
        }
    except Exception:
        return None


def get_active_window_info() -> Dict[str, Any]:
    raw = (
        _query_hyprland_window()
        or _query_sway_window()
        or _query_kdotool_window()
        or _query_xdotool_window()
        or {"hwnd": 1, "pid": 0, "class_name": "", "window_title": "", "bounds": None}
    )
    pid = int(raw.get("pid") or 0)
    exe_name = ""
    if pid > 0:
        try:
            exe_name = psutil.Process(pid).name()
        except Exception:
            exe_name = ""
    cls_name = str(raw.get("class_name") or "").strip()
    title = str(raw.get("window_title") or "").strip()
    exe_low = (exe_name or cls_name).lower()
    cls_low = cls_name.lower()
    title_low = title.lower()
    title_stripped = title.lstrip()

    is_terminal = exe_low in TERMINAL_EXES or cls_low in TERMINAL_EXES or any(
        t in cls_low for t in ("terminal", "konsole", "kitty", "alacritty", "wezterm", "ptyxis")
    )

    friendly = LINUX_APP_FRIENDLY_MAP.get(exe_low) or LINUX_APP_FRIENDLY_MAP.get(cls_low)
    if (
        "claude code" in title_low
        or (is_terminal and ("claude" in title_low or title_stripped.startswith("✳")))
    ):
        friendly = "Claude Code"
    elif "antigravity" in exe_low or "antigravity" in cls_low or ("antigravity" in title_low and ("code" in exe_low or "electron" in exe_low or exe_low in BROWSER_EXES)):
        friendly = "Antigravity"
    elif exe_low in BROWSER_EXES or cls_low in BROWSER_EXES:
        if "claude" in title_low:
            friendly = "Claude"
        elif "chatgpt" in title_low:
            friendly = "ChatGPT"
        elif "gemini" in title_low:
            friendly = "Gemini"
        elif "uppwind" in title_low:
            friendly = "Uppwind"
        elif "pogosphere" in title_low:
            friendly = "Pogosphere"
        elif "kaona" in title_low:
            friendly = "Kaona"
        elif "gmail" in title_low or "mail" in title_low:
            friendly = "Gmail"
        elif "discord" in title_low:
            friendly = "Discord"
        elif "malt" in title_low:
            friendly = "Malt"

    if not friendly:
        if cls_name:
            friendly = cls_name[:1].upper() + cls_name[1:]
        elif exe_name:
            friendly = exe_name.capitalize()
        else:
            friendly = "Ubuntu"

    return {
        "hwnd": int(raw.get("hwnd") or 1),
        "pid": pid,
        "app_exe": exe_name or cls_name,
        "app_name": friendly,
        "window_title": title,
        "class_name": cls_name,
        "is_terminal": is_terminal,
        "bounds": raw.get("bounds"),
    }


def is_cursor_in_editable_text_field(
    win_info: Optional[Dict[str, Any]] = None,
    before_text: Optional[str] = None,
    after_text: Optional[str] = None,
) -> bool:
    info = win_info or get_active_window_info()
    t_low = str(info.get("window_title") or "").strip().lower()
    if "kaonaspeechpilloverlay" in t_low or "kaonaspeechvisionoverlay" in t_low:
        return False
    exe_low = str(info.get("app_exe") or "").strip().lower()
    cls_low = str(info.get("class_name") or "").strip().lower()
    if exe_low in NON_TEXT_LINUX_EXES or cls_low in NON_TEXT_LINUX_EXES:
        return False
    if (exe_low in DESKTOP_SHELL_EXES or cls_low in DESKTOP_SHELL_EXES) and not t_low:
        return False
    return True


def try_read_uia_selection_and_context(win_info: Optional[Dict[str, Any]] = None) -> Dict[str, Optional[str]]:
    sel = keys.get_primary_selection()
    return {
        "selected_text": sel.strip() if sel and sel.strip() else None,
        "before_text": None,
        "after_text": None,
        "surrounding_text": None,
    }


def extract_window_ax_context(hwnd: Optional[int] = None, max_ms: int = 40) -> List[str]:
    terms: List[str] = []
    seen: Set[str] = set()
    try:
        win_info = get_active_window_info()
        title = win_info.get("window_title") or ""
        for m in re.finditer(
            r"(?:/[a-zA-Z0-9_-]{3,20}|\b[A-Za-z0-9_-]+\.(?:tsx|ts|py|js|mjs|cjs|json|md|sh)\b|\b[A-ZÀ-Ý][a-zA-ZÀ-ÿ0-9_-]{2,24}\b|\b[a-z]+[A-Z][a-zA-Z0-9]{1,20}\b)",
            title,
        ):
            tok = m.group(0).strip(".,:;()[]{}\"'")
            tl = tok.lower()
            if len(tok) >= 3 and tl not in seen and not tok.isdigit():
                seen.add(tl)
                terms.append(tok)
        clip = keys.get_clipboard() or ""
        for m in re.finditer(
            r"(?:/[a-zA-Z0-9_-]{3,20}|\b[A-Za-z0-9_-]+\.(?:tsx|ts|py|js|mjs|cjs|json|md|sh)\b|\b[a-z]+[A-Z][a-zA-Z0-9]{1,20}\b)",
            clip[:800],
        ):
            tok = m.group(0).strip(".,:;()[]{}\"'")
            tl = tok.lower()
            if len(tok) >= 3 and tl not in seen:
                seen.add(tl)
                terms.append(tok)
                if len(terms) >= 16:
                    break
        from ..win32.context import get_workspace_file_index
        _, ws_stems = get_workspace_file_index(win_info)
        for st in ws_stems:
            sl = st.lower()
            if sl not in seen:
                seen.add(sl)
                terms.append(st)
    except Exception:
        pass
    return terms[:36]


# ---------------------------------------------------------------- injector

_format_for_cursor: Optional[Callable[..., str]] = None
_linux_last_injection: Dict[str, Any] = {"hwnd": 0, "text": "", "timestamp": 0.0}


def cancel_active_auto_learn_observation() -> None:
    return None


def register_uipi_blocked_listener(cb: Optional[Callable[..., None]]) -> None:
    return None


def can_live_type_into_hwnd(target_hwnd: Optional[int]) -> bool:
    return True


def resolve_effective_cursor_before_text(
    target_hwnd: Optional[int],
    before_text: Optional[str],
) -> Optional[str]:
    if before_text is not None:
        return before_text
    hwnd = int(target_hwnd or 0)
    if hwnd and _linux_last_injection.get("hwnd") == hwnd and (time.perf_counter() - float(_linux_last_injection.get("timestamp") or 0.0)) < 45.0:
        return str(_linux_last_injection.get("text") or "") or None
    return None


def send_backspaces(char_count: int) -> None:
    keys.send_backspaces(char_count)


def apply_live_cursor_delta(
    prev_text: str,
    next_text: str,
    target_hwnd: Optional[int] = None,
    is_terminal: bool = False,
    abort_if_unfocused: bool = True,
) -> Tuple[bool, str]:
    p = unicodedata.normalize("NFC", prev_text or "").replace("\r\n", "\n")
    n = unicodedata.normalize("NFC", next_text or "").replace("\r\n", "\n")
    if p == n:
        return True, n

    if target_hwnd and not keys.is_wayland_session():
        cur_hwnd = int(get_active_window_info().get("hwnd") or 0)
        if cur_hwnd and cur_hwnd != int(target_hwnd):
            if abort_if_unfocused:
                return False, p
            keys.activate_window(int(target_hwnd))

    max_lcp = min(len(p), len(n))
    lcp_len = 0
    while lcp_len < max_lcp and p[lcp_len] == n[lcp_len]:
        lcp_len += 1
    chars_to_delete = len(p) - lcp_len
    delta_to_paste = n[lcp_len:]

    if delta_to_paste:
        if not keys.set_clipboard(delta_to_paste):
            return False, p
    if chars_to_delete > 0:
        keys.send_backspaces(chars_to_delete)
        if delta_to_paste:
            time.sleep(0.018)
    if delta_to_paste:
        time.sleep(0.012)
        keys.send_paste(is_terminal=is_terminal)
        time.sleep(0.038)
    return True, n


def finalize_live_cursor_session(
    final_text: str,
    clipboard_snap: Optional[Dict[int, Any]],
    target_hwnd: Optional[int] = None,
    on_auto_learn_suggestion: Optional[Callable[[str, str], None]] = None,
) -> None:
    norm_final = unicodedata.normalize("NFC", final_text or "").replace("\r\n", "\n")
    if norm_final:
        _linux_last_injection["hwnd"] = int(target_hwnd or 0)
        _linux_last_injection["text"] = norm_final
        _linux_last_injection["timestamp"] = time.perf_counter()

    def _restore() -> None:
        time.sleep(0.38)
        if clipboard_snap is not None:
            restore_clipboard(clipboard_snap)

    threading.Thread(target=_restore, daemon=True, name="LinuxLiveClipRestore").start()


def set_clipboard_unicode(text: str) -> bool:
    return keys.set_clipboard(text)


def snapshot_clipboard() -> Dict[int, Any]:
    return {0: keys.snapshot_clipboard_payload()}


def restore_clipboard(snapshot: Dict[int, Any]) -> None:
    payload = (snapshot or {}).get(0)
    if isinstance(payload, dict):
        keys.restore_clipboard_payload(payload)
    elif payload is not None:
        keys.set_clipboard(str(payload))


def _force_foreground_window(target_hwnd: int) -> None:
    keys.activate_window(target_hwnd)


def select_left_chars(char_count: int) -> None:
    keys.select_left_chars(char_count)


def capture_selected_text_non_destructive(
    force_ctrl_c_fallback: bool = False,
    target_hwnd: Optional[int] = None,
) -> Optional[str]:
    primary = keys.get_primary_selection()
    if primary and primary.strip():
        return primary.strip()
    if not force_ctrl_c_fallback:
        return None
    old_snap = keys.snapshot_clipboard_payload()
    sentinel = f"__kaona_sel_{int(time.time() * 1000)}__"
    keys.set_clipboard(sentinel)
    keys.send_copy()
    captured: Optional[str] = None
    for _ in range(18):
        time.sleep(0.015)
        cur = keys.get_clipboard()
        if cur and cur != sentinel:
            captured = cur
            break
    keys.restore_clipboard_payload(old_snap)
    return captured.strip() if captured and captured.strip() else None


def inject_text_at_cursor(
    text: str,
    target_hwnd: Optional[int] = None,
    is_terminal: bool = False,
    on_auto_learn_suggestion: Optional[Callable[[str, str], None]] = None,
    before_text: Optional[str] = None,
    after_text: Optional[str] = None,
    custom_proper_nouns: Optional[Set[str]] = None,
    is_command_replacement: bool = False,
    reselect_after_paste: bool = False,
) -> str:
    if not text:
        return ""
    pasted = text
    if _format_for_cursor is not None and not is_command_replacement:
        try:
            pasted = _format_for_cursor(text, before_text, after_text, custom_proper_nouns)
        except Exception:
            pasted = text
    if target_hwnd and not keys.is_wayland_session():
        keys.activate_window(target_hwnd)
    old_snap = keys.snapshot_clipboard_payload()
    keys.set_clipboard(pasted)
    time.sleep(0.025)
    keys.send_paste(is_terminal=is_terminal)
    if reselect_after_paste:
        time.sleep(0.05)
        keys.select_left_chars(len(pasted))

    _linux_last_injection["hwnd"] = int(target_hwnd or 0)
    _linux_last_injection["text"] = pasted
    _linux_last_injection["timestamp"] = time.perf_counter()

    def _restore() -> None:
        time.sleep(0.45)
        keys.restore_clipboard_payload(old_snap, expected_text=pasted)

    threading.Thread(target=_restore, daemon=True, name="LinuxClipRestore").start()
    return pasted


# ---------------------------------------------------------------- vision & OCR

def _ocr_png_tesseract(path: Path) -> str:
    if not shutil.which("tesseract"):
        return ""
    for lang_spec in ("fra+eng", "eng"):
        try:
            res = subprocess.run(
                ["tesseract", str(path), "stdout", "-l", lang_spec, "--psm", "6"],
                capture_output=True,
                text=True,
                timeout=8.0,
            )
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout.strip()
        except Exception:
            continue
    return ""


def capture_screen_rectangle(
    x: int,
    y: int,
    width: int,
    height: int,
    scale_factor: float = 1.0,
    save_dir: Optional[Path] = None,
    run_ocr: bool = True,
) -> Dict[str, Any]:
    t0 = time.perf_counter()
    sf = max(1.0, float(scale_factor or 1.0))
    out_dir = Path(save_dir) if save_dir else Path(tempfile.gettempdir())
    out_dir.mkdir(parents=True, exist_ok=True)
    fname = f"vision_{int(time.time() * 1000)}.png"
    path = out_dir / fname
    ix, iy, iw, ih = int(x), int(y), max(16, int(width)), max(16, int(height))

    captured_ok = False
    if keys.is_wayland_session() and shutil.which("grim"):
        res = subprocess.run(
            ["grim", "-g", f"{ix},{iy} {iw}x{ih}", str(path)],
            capture_output=True,
            timeout=6.0,
        )
        captured_ok = res.returncode == 0 and path.exists()
    if not captured_ok and shutil.which("maim"):
        res = subprocess.run(
            ["maim", "-g", f"{iw}x{ih}+{ix}+{iy}", str(path)],
            capture_output=True,
            timeout=6.0,
        )
        captured_ok = res.returncode == 0 and path.exists()
    if not captured_ok and shutil.which("import"):
        res = subprocess.run(
            ["import", "-window", "root", "-crop", f"{iw}x{ih}+{ix}+{iy}", str(path)],
            capture_output=True,
            timeout=6.0,
        )
        captured_ok = res.returncode == 0 and path.exists()
    if not captured_ok and shutil.which("scrot"):
        res = subprocess.run(
            ["scrot", "-a", f"{ix},{iy},{iw},{ih}", str(path)],
            capture_output=True,
            timeout=6.0,
        )
        captured_ok = res.returncode == 0 and path.exists()

    if not captured_ok or not path.exists():
        return {
            "ok": False,
            "error": "Outil de capture introuvable sur Linux (installe `grim` sous Wayland ou `maim`/`scrot` sous X11).",
        }

    data = path.read_bytes()
    ocr_text = _ocr_png_tesseract(path) if run_ocr else ""
    return {
        "ok": True,
        "bounds": {"x": ix, "y": iy, "width": iw, "height": ih, "scale_factor": sf},
        "pixel_size": {"width": int(iw * sf), "height": int(ih * sf)},
        "png_b64": base64.b64encode(data).decode("ascii"),
        "image_rel_path": f"vision_captures/{fname}" if save_dir else None,
        "ocr_text": ocr_text,
        "capture_ms": int((time.perf_counter() - t0) * 1000),
    }


# ---------------------------------------------------------------- Audio devices (PipeWire / PulseAudio)

def inspect_windows_mmdevice_rate(target_substring: str = "M-Audio") -> Dict[str, Any]:
    return {"ok": False, "platform": "linux", "found": False}


def set_maudio_endpoint_samplerate(target_sr: int = 192000) -> bool:
    return False


def reset_maudio_usb_port_elevated() -> Dict[str, Any]:
    return {"ok": False, "error": "Sans objet sur Ubuntu / Linux"}


_orig_list_input_devices: Optional[Callable[..., List[Dict[str, Any]]]] = None


def list_linux_input_devices(refresh_portaudio: bool = False) -> List[Dict[str, Any]]:
    base_fn = _orig_list_input_devices
    if base_fn is None:
        from engine.audio.maudio_shield import list_input_devices as base_fn
    raw = base_fn(refresh_portaudio=refresh_portaudio)
    # Exclude PipeWire/PulseAudio `.monitor` output sinks from microphone choices
    filtered = [
        d for d in raw
        if "monitor of " not in str(d.get("name") or "").lower()
        and not str(d.get("name") or "").lower().endswith(".monitor")
    ]
    return filtered or raw


def resolve_best_input_device(
    preferred_substring: str = "auto",
    refresh_portaudio: bool = False,
) -> Dict[str, Any]:
    inputs = list_linux_input_devices(refresh_portaudio=refresh_portaudio)
    if not inputs:
        raise RuntimeError("Aucun microphone actif détecté sous PipeWire / PulseAudio / ALSA.")
    wanted = (preferred_substring or "").strip().lower()
    if wanted and wanted not in ("auto", "default", "m-audio", "m-audio air 192"):
        for dev in inputs:
            if wanted in dev["name"].lower():
                return dev
    for dev in inputs:
        if dev.get("is_default"):
            return dev
    for dev in inputs:
        if dev["name"].lower() in ("pipewire", "pulse", "default"):
            return dev
    return inputs[0]


def pill_bounds() -> Dict[str, int]:
    return {"x": 560, "y": 900, "width": 220, "height": 56}
