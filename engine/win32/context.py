import ctypes
import os
import re
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple
import psutil

from ..brain.lexicon import COMMON_FRENCH_STOPWORDS
from engine.shared.workspace import (  # noqa: F401  (re-exported for callers of this module)
    CODE_EXTENSIONS,
    SKIP_SCAN_DIRS,
    _WORKSPACE_CACHE,
    discover_project_roots,
    get_workspace_file_index,
    match_style_profile,
)






user32 = getattr(ctypes, "windll", None).user32 if hasattr(ctypes, "windll") else None


APP_FRIENDLY_MAP = {
    "antigravity.exe": "Antigravity",
    "code.exe": "VS Code",
    "cursor.exe": "Cursor",
    "claude.exe": "Claude",
    "discord.exe": "Discord",
    "fl64.exe": "FL Studio",
    "fl.exe": "FL Studio",
    "resolve.exe": "DaVinci Resolve",
    "neothesia.exe": "Neothesia",
    "spark desktop.exe": "Spark Desktop",
    "spark.exe": "Spark Desktop",
    "winword.exe": "Word",
    "excel.exe": "Excel",
    "outlook.exe": "Outlook",
    "notion.exe": "Notion",
    "obsidian.exe": "Obsidian",
    "windowsterminal.exe": "Windows Terminal",
    "powershell.exe": "PowerShell",
    "pwsh.exe": "PowerShell",
    "cmd.exe": "Command Prompt",
    "brave.exe": "Brave",
    "chrome.exe": "Chrome",
    "msedge.exe": "Edge",
    "firefox.exe": "Firefox",
    "explorer.exe": "Windows Explorer",
}

UI_NOISE_WORDS: Set[str] = {
    "file", "edit", "selection", "view", "go", "run", "terminal", "help", "window",
    "close", "minimize", "maximize", "restore", "search", "settings", "button",
    "menu", "tab", "pane", "panel", "group", "document", "page", "section",
    "message", "input", "ask", "anything", "mention", "actions", "cancel", "review",
    "working", "thought", "analyzed", "reading", "load", "older", "messages",
    "conversation", "log", "worked", "high", "low", "medium", "new", "open", "save",
    "copy", "paste", "delete", "send", "submit", "back", "next", "previous",
    "fichier", "édition", "affichage", "aide", "fenêtre", "fermer", "réduire",
    "agrandir", "rechercher", "paramètres", "envoyer", "annuler", "nouveau",
    "aujourd'hui", "hier", "demain", "online", "offline", "friends", "direct",
}

PLACEHOLDER_PREFIXES = (
    "message input",
    "ask anything",
    "envoyer un message",
    "write a message",
    "type a message",
    "rechercher",
    "reply to",
    "répondre à",
)


def get_active_window_info() -> Dict[str, Any]:
    """
    Returns the foreground HWND, process executable, window title, and friendly app name.
    Never steals focus.
    """
    hwnd = user32.GetForegroundWindow()
    if not hwnd:
        return {
            "hwnd": 0,
            "pid": 0,
            "app_exe": "",
            "app_name": "Windows",
            "window_title": "",
            "is_terminal": False,
        }

    pid = ctypes.c_ulong(0)
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    pid_val = int(pid.value)

    length = user32.GetWindowTextLengthW(hwnd)
    title = ""
    if length > 0:
        buf = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buf, length + 1)
        title = buf.value.strip()

    exe_name = ""
    if pid_val > 0:
        try:
            proc = psutil.Process(pid_val)
            exe_name = proc.name()
        except Exception:
            exe_name = ""

    exe_low = exe_name.lower()
    friendly = APP_FRIENDLY_MAP.get(exe_low)

    is_terminal = exe_low in (
        "windowsterminal.exe",
        "powershell.exe",
        "pwsh.exe",
        "cmd.exe",
        "wezterm-gui.exe",
        "warp.exe",
        "mintty.exe",
        "alacritty.exe",
    )

    # Detect Claude Code CLI / IDE / Desktop & web apps from window title
    title_low = title.lower()
    title_stripped = title.lstrip()
    if (
        "claude code" in title_low
        or (is_terminal and ("claude" in title_low or title_stripped.startswith("✳")))
        or (exe_low == "claude.exe" and ("code" in title_low or "✳" in title_stripped))
    ):
        friendly = "Claude Code"
    elif exe_low in ("brave.exe", "chrome.exe", "msedge.exe", "firefox.exe"):
        if "antigravity" in title_low:
            friendly = "Antigravity"
        elif "claude" in title_low:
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
    elif exe_low in ("code.exe", "electron.exe") and "antigravity" in title_low:
        friendly = "Antigravity"

    if not friendly:
        if "antigravity" in title_low:
            friendly = "Antigravity"
        elif exe_name:
            friendly = exe_name.rsplit(".", 1)[0].capitalize()
        else:
            friendly = "Windows"

    cls_buf = ctypes.create_unicode_buffer(128)
    user32.GetClassNameW(hwnd, cls_buf, 128)
    class_name = cls_buf.value.strip()

    return {
        "hwnd": int(hwnd),
        "pid": pid_val,
        "app_exe": exe_name,
        "app_name": friendly,
        "window_title": title,
        "class_name": class_name,
        "is_terminal": is_terminal,
    }


class _RECT(ctypes.Structure):
    _fields_ = [
        ("left", ctypes.c_long),
        ("top", ctypes.c_long),
        ("right", ctypes.c_long),
        ("bottom", ctypes.c_long),
    ]


class _GUITHREADINFO(ctypes.Structure):
    _fields_ = [
        ("cbSize", ctypes.c_ulong),
        ("flags", ctypes.c_ulong),
        ("hwndActive", ctypes.c_void_p),
        ("hwndFocus", ctypes.c_void_p),
        ("hwndCapture", ctypes.c_void_p),
        ("hwndMenuOwner", ctypes.c_void_p),
        ("hwndMoveSize", ctypes.c_void_p),
        ("hwndCaret", ctypes.c_void_p),
        ("rcCaret", _RECT),
    ]


NON_EDITABLE_SHELL_CLASSES: Set[str] = {
    "Progman",
    "WorkerW",
    "Shell_TrayWnd",
    "Shell_SecondaryTrayWnd",
    "DV2ControlHost",
    "NotifyIconOverflowWindow",
    "MultitaskingViewFrame",
    "ForegroundStaging",
}

NON_TEXT_APP_EXES: Set[str] = {
    "taskmgr.exe",
    "spotify.exe",
    "vlc.exe",
    "mpv.exe",
    "wmplayer.exe",
    "photos.exe",
    "lockapp.exe",
    "snippingtool.exe",
    "screenclippinghost.exe",
}


def is_cursor_in_editable_text_field(
    win_info: Optional[Dict[str, Any]] = None,
    before_text: Optional[str] = None,
    after_text: Optional[str] = None,
) -> bool:
    """
    Determines whether the user's cursor is currently inside an editable text area where `Ctrl+V`
    can deposit text, or if the user dictated while focused on the Desktop, Taskbar, File Explorer
    (without a rename/search box), Kaona Speech's own non-input window, or a non-text utility app.
    When this returns `False`, Kaona Speech displays the Floating Temporary Notepad
    above the pill instead of pasting into thin air!
    """
    if win_info is None:
        win_info = get_active_window_info()

    hwnd = int(win_info.get("hwnd") or 0)
    if hwnd == 0 or bool(user32.IsIconic(hwnd)):
        return False

    class_name = (win_info.get("class_name") or "").strip()
    if not class_name:
        cls_buf = ctypes.create_unicode_buffer(128)
        user32.GetClassNameW(hwnd, cls_buf, 128)
        class_name = cls_buf.value.strip()

    if class_name in NON_EDITABLE_SHELL_CLASSES:
        return False

    title_low = (win_info.get("window_title") or "").lower()
    exe_low = (win_info.get("app_exe") or "").lower()

    # Only the floating pill or vision overlay windows themselves are non-editable overlays
    if "kaonaspeechpilloverlay" in title_low or "kaonaspeechvisionoverlay" in title_low:
        return False

    if exe_low in NON_TEXT_APP_EXES:
        return False

    # If UIA already extracted text around the caret, we definitely have an editable text field
    if before_text is not None or after_text is not None:
        return True

    # Inspect Win32 GUITHREADINFO for caret / focused child window class
    try:
        tid = user32.GetWindowThreadProcessId(hwnd, None)
        if tid:
            gti = _GUITHREADINFO()
            gti.cbSize = ctypes.sizeof(_GUITHREADINFO)
            if user32.GetGUIThreadInfo(tid, ctypes.byref(gti)):
                # GUI_CARETBLINKING = 0x1
                if gti.hwndCaret or (gti.flags & 0x1):
                    return True
                if exe_low == "explorer.exe" or class_name in ("CabinetWClass", "ExploreWClass"):
                    if gti.hwndFocus:
                        f_buf = ctypes.create_unicode_buffer(128)
                        user32.GetClassNameW(gti.hwndFocus, f_buf, 128)
                        f_cls = f_buf.value.strip().lower()
                        if "edit" in f_cls or "text" in f_cls:
                            return True
                    # In Windows Explorer with no Edit control focused (just browsing folders/desktop) -> not editable!
                    return False
    except Exception:
        if exe_low == "explorer.exe":
            return False

    return True




def _sanitize_before_text(raw_before: str) -> str:
    """
    Cleans text preceding the caret extracted via UIA TextPattern:
      - Strips outer Chromium/Electron widget boundary characters (`\\ufffc`)
      - Removes any UI timestamp headers above an empty chat input box
    """
    if not raw_before:
        return ""
    s = raw_before
    if "\ufffc" in s:
        s = s.rsplit("\ufffc", 1)[-1]
        # When an input box immediately follows an icon/button (\ufffc\n), the leading newline is the widget boundary
        if s.startswith("\r\n"):
            s = s[2:]
        elif s.startswith("\n") or s.startswith("\r"):
            s = s[1:]
    return s


def _sanitize_after_text(raw_after: str) -> str:
    """
    Cleans text following the caret extracted via UIA TextPattern:
      - Stops at the first Chromium/Electron widget boundary (`\\ufffc`)
      - Ignores input box placeholder text ('Message input\\nAsk anything...')
    """
    if not raw_after:
        return ""
    s = raw_after
    if "\ufffc" in s:
        s = s.split("\ufffc", 1)[0]
    s_low = s.lstrip().lower()
    for p in PLACEHOLDER_PREFIXES:
        if s_low.startswith(p):
            return ""
    return s


# Apps built on Chromium / Electron where calling Windows UIAutomationCore (WM_GETOBJECT / IUIAutomation)
# forces Chromium to enable full Renderer Accessibility (AXTree) and causes severe typing/click lag in long chats.
SKIP_UIA_EXES: Set[str] = {
    "antigravity.exe",
    "code.exe",
    "cursor.exe",
    "electron.exe",
    "claude.exe",
    "discord.exe",
    "brave.exe",
    "chrome.exe",
    "msedge.exe",
}


def try_read_uia_selection_and_context(win_info: Optional[Dict[str, Any]] = None) -> Dict[str, Optional[str]]:
    """
    Reads from the focused control via Windows UI Automation (without touching the clipboard):
      - `selected_text`: currently highlighted text (if any)
      - `before_text`: exact text immediately before the cursor in the active text field
      - `after_text`: exact text immediately after the cursor in the active text field
      - `surrounding_text`: full text of the active text field (up to 800 chars) for Auto-Learn diffing
    Automatically skips Chromium/Electron apps (like Antigravity) to avoid triggering Chromium AXTree lag.
    """
    selected_text: Optional[str] = None
    before_text: Optional[str] = None
    after_text: Optional[str] = None
    surrounding_text: Optional[str] = None

    if win_info is None:
        win_info = get_active_window_info()
    exe_low = (win_info.get("app_exe") or "").lower()
    if exe_low in SKIP_UIA_EXES:
        return {
            "selected_text": None,
            "before_text": None,
            "after_text": None,
            "surrounding_text": None,
        }

    try:
        import uiautomation as auto

        with auto.UIAutomationInitializerInThread():
            ctrl = auto.GetFocusedControl()
            if ctrl:
                # Exclure immédiatement les champs mot de passe
                try:
                    if getattr(ctrl, "IsPassword", False):
                        return {
                            "selected_text": None,
                            "before_text": None,
                            "after_text": None,
                            "surrounding_text": None,
                            # Lu par l'auto-apprentissage, qui abandonne alors.
                            "focused_is_password": True,
                        }
                except Exception:
                    pass
                try:
                    tp = ctrl.GetTextPattern()
                    if tp:
                        sels = tp.GetSelection()
                        if sels and len(sels) > 0:
                            caret = sels[0]
                            sel_str = caret.GetText(2000)
                            if sel_str and sel_str.strip():
                                selected_text = sel_str.strip()

                            # Extract exact text before the cursor (up to 160 chars)
                            try:
                                r_before = caret.Clone()
                                r_before.MoveEndpointByRange(
                                    auto.TextPatternRangeEndpoint.End,
                                    caret,
                                    auto.TextPatternRangeEndpoint.Start,
                                )
                                r_before.MoveEndpointByUnit(
                                    auto.TextPatternRangeEndpoint.Start,
                                    auto.TextUnit.Character,
                                    -160,
                                )
                                raw_b = r_before.GetText(160)
                                if raw_b is not None:
                                    before_text = _sanitize_before_text(raw_b)
                            except Exception:
                                pass

                            # Extract exact text after the cursor (up to 120 chars)
                            try:
                                r_after = caret.Clone()
                                r_after.MoveEndpointByRange(
                                    auto.TextPatternRangeEndpoint.Start,
                                    caret,
                                    auto.TextPatternRangeEndpoint.End,
                                )
                                r_after.MoveEndpointByUnit(
                                    auto.TextPatternRangeEndpoint.End,
                                    auto.TextUnit.Character,
                                    120,
                                )
                                raw_a = r_after.GetText(120)
                                if raw_a is not None:
                                    after_text = _sanitize_after_text(raw_a)
                            except Exception:
                                pass

                        doc_range = tp.DocumentRange
                        if doc_range:
                            doc_str = doc_range.GetText(800)
                            if doc_str and doc_str.strip():
                                surrounding_text = doc_str.strip()
                except Exception:
                    pass

                if not surrounding_text:
                    try:
                        vp = ctrl.GetValuePattern()
                        if vp and vp.Value:
                            val_str = str(vp.Value)
                            surrounding_text = val_str[:800]
                            if before_text is None:
                                before_text = val_str[-160:]
                    except Exception:
                        pass
    except Exception:
        pass

    # If we extracted clean before_text/after_text around the caret, build a focused surrounding_text
    if before_text is not None or after_text is not None:
        combined = f"{before_text or ''}{after_text or ''}".strip()
        if combined:
            surrounding_text = combined

    return {
        "selected_text": selected_text,
        "before_text": before_text,
        "after_text": after_text,
        "surrounding_text": surrounding_text,
    }


def _read_clipboard_context_identifiers() -> List[str]:
    """
    Non-destructively reads text currently on the Windows clipboard (if any) and extracts
    technical identifiers (CamelCase, snake_case, filenames, slash commands, proper nouns)
    so dictating about recently copied code/context in AI projects spells every symbol right.
    """
    out: List[str] = []
    CF_UNICODETEXT = 13
    try:
        if not user32.OpenClipboard(0):
            return out
        try:
            handle = user32.GetClipboardData(CF_UNICODETEXT)
            if handle:
                kernel32 = ctypes.windll.kernel32
                kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
                kernel32.GlobalLock.restype = ctypes.c_wchar_p
                kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
                ptr = kernel32.GlobalLock(handle)
                if ptr:
                    try:
                        clip_text = str(ptr)[:800]
                    finally:
                        kernel32.GlobalUnlock(handle)
                    for m in re.finditer(
                        r"(?:/[a-zA-Z0-9_-]{3,22}|\b[A-Za-z0-9_-]+\.(?:tsx|ts|py|js|mjs|cjs|json|md|sql|css)\b|\b[A-Z][a-zA-Z0-9_]{2,24}\b|\b[a-z]+[A-Z][a-zA-Z0-9]{1,22}\b|\b[a-z]{2,14}_[a-z0-9_]{2,18}\b)",
                        clip_text,
                    ):
                        tok = m.group(0).strip(".,:;()[]{}\"'")
                        if len(tok) >= 3 and not tok.isdigit():
                            out.append(tok)
                        if len(out) >= 12:
                            break
        finally:
            user32.CloseClipboard()
    except Exception:
        pass
    return out


def extract_window_ax_context(hwnd: Optional[int] = None, max_ms: int = 40) -> List[str]:
    """
    Scrapes visible proper nouns, Pokémon/agent names, technical identifiers, active workspace symbols,
    and recent clipboard identifiers from the active environment (`ax_context`).
    Runs in < 40 ms in a background thread while the user is speaking (0 ms added latency).
    """
    terms: List[str] = []
    seen: Set[str] = set()
    t_deadline = time.perf_counter() + (max_ms / 1000.0)

    def _add_candidates_from_text(text: str) -> None:
        if not text:
            return
        # Find capitalized words, CamelCase, snake_case, filenames, ALLCAPS, or slash commands
        for m in re.finditer(
            r"(?:/[a-zA-Z0-9_-]{3,20}|\b[A-Za-z0-9_-]+\.(?:tsx|ts|py|js|mjs|cjs|json|md)\b|\b[A-ZÀ-Ý][a-zA-ZÀ-ÿ0-9_-]{2,24}\b|\b[a-z]+[A-Z][a-zA-Z0-9]{1,20}\b)",
            text,
        ):
            w = m.group(0).strip(".,:;()[]{}\"'")
            w_low = w.lower()
            if (
                len(w) >= 3
                and w_low not in UI_NOISE_WORDS
                and w_low not in COMMON_FRENCH_STOPWORDS
                and w_low not in seen
                and not w.isdigit()
            ):
                seen.add(w_low)
                terms.append(w)

    win_info = get_active_window_info()
    _add_candidates_from_text(win_info.get("window_title") or "")
    for clip_tok in _read_clipboard_context_identifiers():
        c_low = clip_tok.lower()
        if c_low not in UI_NOISE_WORDS and c_low not in COMMON_FRENCH_STOPWORDS and c_low not in seen:
            seen.add(c_low)
            terms.append(clip_tok)
    _, ws_stems = get_workspace_file_index(win_info)
    for st in ws_stems:
        st_low = st.lower()
        if st_low not in seen:
            seen.add(st_low)
            terms.append(st)
    if (win_info.get("app_exe") or "").lower() in SKIP_UIA_EXES:
        return terms[:38]

    try:
        import uiautomation as auto

        with auto.UIAutomationInitializerInThread():
            root = auto.ControlFromHandle(hwnd) if hwnd else auto.GetForegroundControl()
            if not root:
                return terms

            _add_candidates_from_text(root.Name or "")
            queue = [root]
            visited = 0

            while queue and visited < 85 and time.perf_counter() < t_deadline:
                curr = queue.pop(0)
                visited += 1
                try:
                    name = curr.Name
                    if name and len(name) <= 180:
                        _add_candidates_from_text(name)
                except Exception:
                    pass

                if len(terms) >= 32 or time.perf_counter() >= t_deadline:
                    break

                try:
                    children = curr.GetChildren()
                    if children:
                        queue.extend(children[:12])
                except Exception:
                    pass
    except Exception:
        pass

    return terms[:30]
