"""macOS versions of the Windows-only functions the engine imports.
Signatures and return shapes follow engine/win32/* so engine/main.py works unchanged."""

import base64
import subprocess
import tempfile
import threading
import time
import unicodedata
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Set, Tuple

from . import ax, keys

# ---------------------------------------------------------------- context (engine/win32/context.py)


_MAC_APP_FRIENDLY_MAP = {
    "com.microsoft.vscode": "VS Code",
    "com.todesktop.230313mzl4w4u92": "Cursor",
    "com.anthropic.claudefordesktop": "Claude",
    "com.hnc.discord": "Discord",
    "com.readdle.smartemail-mac": "Spark Desktop",
    "com.apple.mail": "Apple Mail",
    "com.apple.dt.xcode": "Xcode",
    "com.blackmagic-design.davinciresolve": "DaVinci Resolve",
    "com.image-line.flstudio": "FL Studio",
    "md.obsidian": "Obsidian",
    "notion.id": "Notion",
}

_BROWSER_BUNDLES = {
    "com.brave.browser",
    "com.google.chrome",
    "com.apple.safari",
    "org.mozilla.firefox",
    "company.thebrowser.browser",
    "com.microsoft.edgemac",
}


def get_active_window_info() -> Dict[str, Any]:
    app = ax.frontmost_app()
    pid = app["pid"]
    bundle = str(app.get("bundle") or "")
    bundle_low = bundle.lower()
    raw_name = str(app.get("name") or "macOS")
    title = ax.window_title(pid)
    title_low = title.lower()
    title_stripped = title.lstrip()
    is_terminal = bundle in ax.TERMINAL_BUNDLES

    friendly = _MAC_APP_FRIENDLY_MAP.get(bundle_low) or raw_name
    if (
        "claude code" in title_low
        or (is_terminal and ("claude" in title_low or title_stripped.startswith("✳")))
        or ("claude" in bundle_low and ("code" in title_low or "✳" in title_stripped))
    ):
        friendly = "Claude Code"
    elif "antigravity" in bundle_low or ("antigravity" in title_low and ("electron" in raw_name.lower() or "code" in raw_name.lower() or bundle_low in _BROWSER_BUNDLES)):
        friendly = "Antigravity"
    elif bundle_low in _BROWSER_BUNDLES:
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

    return {
        # The engine passes "hwnd" back to the injector: on the Mac it is the app's pid.
        "hwnd": pid,
        "pid": pid,
        "app_exe": bundle or raw_name,
        "app_name": friendly,
        "window_title": title,
        "class_name": ax.focused_role(),
        "is_terminal": is_terminal,
        "bounds": ax.window_bounds(pid),
    }


def is_cursor_in_editable_text_field(
    win_info: Optional[Dict[str, Any]] = None,
    before_text: Optional[str] = None,
    after_text: Optional[str] = None,
) -> bool:
    if win_info:
        t_low = str(win_info.get("window_title") or "").lower()
        if "kaonaspeechpilloverlay" in t_low or "kaonaspeechvisionoverlay" in t_low:
            return False
    role = ax.focused_role()
    # Apps that expose no AX role (some Electron/Java apps): assume a text field, as Windows does.
    return (not role) or role in ax.EDITABLE_ROLES


def try_read_uia_selection_and_context(win_info: Optional[Dict[str, Any]] = None) -> Dict[str, Optional[str]]:
    try:
        return ax.selection_and_context()
    except Exception:
        return {"selected_text": None, "before_text": None, "after_text": None, "surrounding_text": None}


def extract_window_ax_context(hwnd: Optional[int] = None, max_ms: int = 40) -> List[str]:
    terms: List[str] = []
    seen: Set[str] = set()
    try:
        win_info = get_active_window_info()
        for t in ax.visible_texts(int(hwnd or win_info.get("pid") or 0)):
            tl = t.lower()
            if tl not in seen:
                seen.add(tl)
                terms.append(t)
        from ..shared.workspace import get_workspace_file_index
        _, ws_stems = get_workspace_file_index(win_info)
        for st in ws_stems:
            sl = st.lower()
            if sl not in seen:
                seen.add(sl)
                terms.append(st)
    except Exception:
        pass
    return terms[:36]


# ---------------------------------------------------------------- injector (engine/win32/injector.py)

_format_for_cursor: Optional[Callable[..., str]] = None  # set by run.py from the Windows module (pure Python)
_extract_tokens_fn: Optional[Callable[[str], List[str]]] = None
_match_diff_fn: Optional[Callable[[List[str], List[str]], Optional[Any]]] = None
_auto_learn_cancel_ev = threading.Event()
_mac_last_injection: Dict[str, Any] = {"pid": 0, "text": "", "timestamp": 0.0}


def cancel_active_auto_learn_observation() -> None:
    _auto_learn_cancel_ev.set()


def register_uipi_blocked_listener(cb: Optional[Callable[..., None]]) -> None:
    # macOS does not have Windows UIPI elevation blocking; Accessibility API covers all apps.
    return None


def can_live_type_into_hwnd(target_hwnd: Optional[int]) -> bool:
    return bool(keys.post_access())


def resolve_effective_cursor_before_text(
    target_hwnd: Optional[int],
    before_text: Optional[str],
) -> Optional[str]:
    if before_text is not None:
        return before_text
    pid = int(target_hwnd or ax.frontmost_app().get("pid") or 0)
    if pid and _mac_last_injection.get("pid") == pid and (time.perf_counter() - float(_mac_last_injection.get("timestamp") or 0.0)) < 45.0:
        return str(_mac_last_injection.get("text") or "") or None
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

    front_pid = int(ax.frontmost_app().get("pid") or 0)
    if target_hwnd and front_pid != int(target_hwnd):
        if abort_if_unfocused:
            return False, p
        keys.activate_pid(int(target_hwnd))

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
            time.sleep(0.016)
    if delta_to_paste:
        time.sleep(0.012)
        keys.command_v()
        time.sleep(0.036)
    return True, n


def finalize_live_cursor_session(
    final_text: str,
    clipboard_snap: Optional[Dict[int, Any]],
    target_hwnd: Optional[int] = None,
    on_auto_learn_suggestion: Optional[Callable[[str, str], None]] = None,
) -> None:
    norm_final = unicodedata.normalize("NFC", final_text or "").replace("\r\n", "\n")
    watch_pid = int(target_hwnd or ax.frontmost_app().get("pid") or 0)
    if norm_final:
        _mac_last_injection["pid"] = watch_pid
        _mac_last_injection["text"] = norm_final
        _mac_last_injection["timestamp"] = time.perf_counter()
    cc_at_finalize = keys.clipboard_change_count()

    def _restore() -> None:
        time.sleep(0.35)
        if clipboard_snap is not None:
            payload = clipboard_snap.get(0) if isinstance(clipboard_snap, dict) else None
            if isinstance(payload, dict):
                keys.restore_pasteboard(payload, expected_change_count=cc_at_finalize)
            else:
                restore_clipboard(clipboard_snap)

    threading.Thread(target=_restore, daemon=True, name="MacLiveClipRestore").start()

    if (
        norm_final
        and on_auto_learn_suggestion is not None
        and len(norm_final.strip()) >= 3
        and _extract_tokens_fn is not None
        and _match_diff_fn is not None
    ):
        cancel_active_auto_learn_observation()
        local_cancel = threading.Event()
        global _auto_learn_cancel_ev
        _auto_learn_cancel_ev = local_cancel
        orig_tokens = _extract_tokens_fn(norm_final)

        def _watch_ax_edits() -> None:
            emitted: Set[str] = set()
            for wait_s in (3.2, 4.0, 4.5, 4.5):
                if local_cancel.wait(timeout=wait_s):
                    return
                try:
                    if watch_pid and ax.frontmost_app().get("pid") != watch_pid:
                        continue
                    live_surr = (ax.selection_and_context(max_chars=1200).get("surrounding_text") or "").strip()
                    if not live_surr or live_surr == norm_final.strip():
                        continue
                    live_tokens = _extract_tokens_fn(live_surr)
                    diff_pair = _match_diff_fn(orig_tokens, live_tokens)
                    if diff_pair:
                        orig_w, corr_w = diff_pair
                        pair_key = f"{orig_w.lower()}->{corr_w.lower()}"
                        if pair_key not in emitted:
                            emitted.add(pair_key)
                            on_auto_learn_suggestion(orig_w, corr_w)
                except Exception:
                    pass

        if orig_tokens:
            threading.Thread(target=_watch_ax_edits, daemon=True, name="MacAutoLearnWatcher").start()


def set_clipboard_unicode(text: str) -> bool:
    return keys.set_clipboard(text)


def snapshot_clipboard() -> Dict[int, Any]:
    return {0: keys.snapshot_pasteboard()}


def restore_clipboard(snapshot: Dict[int, Any]) -> None:
    old = (snapshot or {}).get(0)
    if isinstance(old, dict):
        keys.restore_pasteboard(old)
    elif old is not None:
        keys.set_clipboard(str(old))


def _force_foreground_window(target_hwnd: int) -> None:
    keys.activate_pid(target_hwnd)


def select_left_chars(char_count: int) -> None:
    total = min(max(0, int(char_count)), 1200)
    for idx in range(total):
        keys.tap_key(keys.KEY_LEFT, keys.Quartz.kCGEventFlagMaskShift)
        if idx and idx % 12 == 0:
            time.sleep(0.0015)


def capture_selected_text_non_destructive(
    force_ctrl_c_fallback: bool = False,
    target_hwnd: Optional[int] = None,
) -> Optional[str]:
    sel = try_read_uia_selection_and_context().get("selected_text")
    if sel or not force_ctrl_c_fallback:
        return sel
    # Fallback: ⌘C, read, then put the full pasteboard back.
    old_snap = keys.snapshot_pasteboard()
    before = keys.clipboard_change_count()
    keys.command_c()
    for _ in range(25):
        time.sleep(0.01)
        if keys.clipboard_change_count() != before:
            break
    text = keys.get_clipboard() if keys.clipboard_change_count() != before else None
    keys.restore_pasteboard(old_snap)
    return text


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
    """Pastes `text` at the caret with ⌘V, then restores the previous pasteboard."""
    if not text:
        return ""
    pasted = text
    if _format_for_cursor is not None and not is_command_replacement:
        try:
            pasted = _format_for_cursor(text, before_text, after_text, custom_proper_nouns)
        except Exception:
            pasted = text
    if target_hwnd and target_hwnd != ax.frontmost_app()["pid"]:
        keys.activate_pid(target_hwnd)
    old_snap = keys.snapshot_pasteboard()
    keys.set_clipboard(pasted)
    paste_cc = keys.clipboard_change_count()
    time.sleep(0.02)
    keys.command_v()
    if reselect_after_paste:
        time.sleep(0.05)
        select_left_chars(len(pasted))

    _mac_last_injection["pid"] = int(target_hwnd or ax.frontmost_app().get("pid") or 0)
    _mac_last_injection["text"] = pasted
    _mac_last_injection["timestamp"] = time.perf_counter()

    def _restore() -> None:
        time.sleep(0.45)
        keys.restore_pasteboard(old_snap, expected_change_count=paste_cc)

    threading.Thread(target=_restore, daemon=True, name="MacClipRestore").start()

    # Post-paste AX Auto-Learn watcher (detects user manual spelling corrections within ~16s)
    if (
        on_auto_learn_suggestion is not None
        and not is_terminal
        and not is_command_replacement
        and len(pasted.strip()) >= 3
        and _extract_tokens_fn is not None
        and _match_diff_fn is not None
    ):
        cancel_active_auto_learn_observation()
        local_cancel = threading.Event()
        global _auto_learn_cancel_ev
        _auto_learn_cancel_ev = local_cancel
        watch_pid = int(target_hwnd or ax.frontmost_app().get("pid") or 0)
        orig_tokens = _extract_tokens_fn(pasted)

        def _watch_ax_edits() -> None:
            emitted: Set[str] = set()
            for wait_s in (3.2, 4.0, 4.5, 4.5):
                if local_cancel.wait(timeout=wait_s):
                    return
                try:
                    if watch_pid and ax.frontmost_app().get("pid") != watch_pid:
                        continue
                    live_surr = (ax.selection_and_context(max_chars=1200).get("surrounding_text") or "").strip()
                    if not live_surr or live_surr == pasted.strip():
                        continue
                    live_tokens = _extract_tokens_fn(live_surr)
                    diff_pair = _match_diff_fn(orig_tokens, live_tokens)
                    if diff_pair:
                        orig_w, corr_w = diff_pair
                        pair_key = f"{orig_w.lower()}->{corr_w.lower()}"
                        if pair_key not in emitted:
                            emitted.add(pair_key)
                            on_auto_learn_suggestion(orig_w, corr_w)
                except Exception:
                    pass

        if orig_tokens:
            threading.Thread(target=_watch_ax_edits, daemon=True, name="MacAutoLearnWatcher").start()

    return pasted


# ---------------------------------------------------------------- vision (engine/win32/vision_capture.py)


def _ocr_png(path: Path) -> str:
    try:
        import Vision
        from Foundation import NSURL

        handler = Vision.VNImageRequestHandler.alloc().initWithURL_options_(NSURL.fileURLWithPath_(str(path)), None)
        req = Vision.VNRecognizeTextRequest.alloc().init()
        req.setRecognitionLanguages_(["fr-FR", "en-US"])
        req.setUsesLanguageCorrection_(True)
        ok, _err = handler.performRequests_error_([req], None)
        if not ok:
            return ""
        lines = []
        for obs in req.results() or []:
            cand = obs.topCandidates_(1)
            if cand:
                lines.append(str(cand[0].string()))
        return "\n".join(lines)
    except Exception:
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
    # screencapture takes points; -x: no sound.
    res = subprocess.run(
        ["screencapture", "-x", "-R", f"{int(x)},{int(y)},{int(width)},{int(height)}", str(path)],
        capture_output=True,
        timeout=10,
    )
    if res.returncode != 0 or not path.exists():
        return {"ok": False, "error": "screencapture a échoué (autorisation Enregistrement de l'écran ?)"}
    data = path.read_bytes()
    ocr_text = _ocr_png(path) if run_ocr else ""
    return {
        "ok": True,
        "bounds": {"x": x, "y": y, "width": width, "height": height, "scale_factor": sf},
        "pixel_size": {"width": int(width * sf), "height": int(height * sf)},
        "png_b64": base64.b64encode(data).decode("ascii"),
        "image_rel_path": f"vision_captures/{fname}" if save_dir else None,
        "ocr_text": ocr_text,
        "capture_ms": int((time.perf_counter() - t0) * 1000),
    }


# ---------------------------------------------------------------- M-Audio shield (engine/audio/maudio_shield.py)


def inspect_windows_mmdevice_rate(target_substring: str = "M-Audio") -> Dict[str, Any]:
    return {"ok": False, "platform": "darwin", "found": False}


def set_maudio_endpoint_samplerate(target_sr: int = 192000) -> bool:
    return False


def reset_maudio_usb_port_elevated() -> Dict[str, Any]:
    return {"ok": False, "error": "Sans objet sur macOS"}


# Continuity microphones (iPhone, iPad) appear as inputs: opening one wakes the phone.
_REMOTE_MIC_WORDS = ("iphone", "ipad", "continuity")
_MAC_LOOPBACK_WORDS = ("blackhole", "loopback", "soundflower", "vb-cable", "ishowu")
_orig_list_input_devices: Optional[Callable[..., List[Dict[str, Any]]]] = None


def list_mac_input_devices(refresh_portaudio: bool = False) -> List[Dict[str, Any]]:
    base_fn = _orig_list_input_devices
    if base_fn is None:
        from engine.audio.maudio_shield import list_input_devices as base_fn
    raw = base_fn(refresh_portaudio=refresh_portaudio)
    filtered = [d for d in raw if not any(w in str(d.get("name") or "").lower() for w in _MAC_LOOPBACK_WORDS)]
    return filtered or raw


def resolve_best_input_device(
    preferred_substring: str = "M-Audio AIR 192",
    refresh_portaudio: bool = False,
) -> Dict[str, Any]:
    """macOS: the microphone the user picked by name, else the system's default input,
    else the first built-in one. Never an iPhone/iPad or BlackHole loopback unless picked explicitly."""
    inputs = list_mac_input_devices(refresh_portaudio=refresh_portaudio)
    if not inputs:
        raise RuntimeError("Aucune entrée audio active détectée sur ce Mac.")
    wanted = (preferred_substring or "").strip().lower()
    if wanted and wanted not in ("auto", "m-audio", "m-audio air 192"):
        for dev in inputs:
            if wanted in dev["name"].lower():
                return dev
    local = [d for d in inputs if not any(w in d["name"].lower() for w in _REMOTE_MIC_WORDS)]
    for dev in local:
        if dev.get("is_default"):
            return dev
    for dev in local:
        if "macbook" in dev["name"].lower() or "built-in" in dev["name"].lower() or "intégré" in dev["name"].lower():
            return dev
    if local:
        return local[0]
    raise RuntimeError("Seul un micro d'iPhone/iPad est disponible : choisis-le dans les réglages pour l'utiliser.")


# ---------------------------------------------------------------- floating pill (KaonaCoordinator *_win32)


def pill_bounds() -> Dict[str, int]:
    from AppKit import NSScreen

    frame = NSScreen.mainScreen().visibleFrame()
    w, h = 220, 56
    return {
        "x": int(frame.origin.x + (frame.size.width - w) / 2),
        "y": int(frame.origin.y + 18),
        "width": w,
        "height": h,
    }
