"""Frontmost app, focused text field and selection through the macOS Accessibility API."""

from typing import Any, Dict, List, Optional

from AppKit import NSWorkspace
from ApplicationServices import (
    AXUIElementCopyAttributeValue,
    AXUIElementCreateApplication,
    AXUIElementCreateSystemWide,
    AXValueGetValue,
    kAXValueCFRangeType,
)

TERMINAL_BUNDLES = {
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "dev.warp.Warp-Stable",
    "com.github.wez.wezterm",
    "net.kovidgoyal.kitty",
    "co.zeit.hyper",
    "com.mitchellh.ghostty",
}

EDITABLE_ROLES = {"AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea"}


def _attr(element: Any, name: str) -> Any:
    if element is None:
        return None
    try:
        err, value = AXUIElementCopyAttributeValue(element, name, None)
        return value if err == 0 else None
    except Exception:
        return None


def frontmost_app() -> Dict[str, Any]:
    app = NSWorkspace.sharedWorkspace().frontmostApplication()
    if app is None:
        return {"pid": 0, "name": "macOS", "bundle": ""}
    return {
        "pid": int(app.processIdentifier()),
        "name": str(app.localizedName() or "macOS"),
        "bundle": str(app.bundleIdentifier() or ""),
    }


def window_title(pid: int) -> str:
    if not pid:
        return ""
    win = _attr(AXUIElementCreateApplication(pid), "AXFocusedWindow")
    title = _attr(win, "AXTitle")
    return str(title or "")


def window_bounds(pid: int) -> Optional[Dict[str, int]]:
    if not pid:
        return None
    try:
        import Quartz
        win_list = Quartz.CGWindowListCopyWindowInfo(
            Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
            Quartz.kCGNullWindowID,
        ) or []
        for w in win_list:
            if int(w.get("kCGWindowOwnerPID") or 0) == int(pid) and int(w.get("kCGWindowLayer") or 0) == 0:
                b = w.get("kCGWindowBounds") or {}
                bw = int(float(b.get("Width") or 0))
                bh = int(float(b.get("Height") or 0))
                if bw >= 120 and bh >= 80:
                    return {
                        "x": int(float(b.get("X") or 0)),
                        "y": int(float(b.get("Y") or 0)),
                        "width": bw,
                        "height": bh,
                    }
    except Exception:
        pass
    return None


def focused_element() -> Any:
    return _attr(AXUIElementCreateSystemWide(), "AXFocusedUIElement")


def focused_role() -> str:
    return str(_attr(focused_element(), "AXRole") or "")


def _utf16_to_py_index(text: str, utf16_offset: int) -> int:
    """Converts a macOS CFRange UTF-16 code-unit offset into a Python Unicode codepoint index,
    handling emojis and supplementary-plane surrogate pairs accurately."""
    if utf16_offset <= 0 or not text:
        return 0
    u16_seen = 0
    for idx, ch in enumerate(text):
        u16_seen += 2 if ord(ch) > 0xFFFF else 1
        if u16_seen >= utf16_offset:
            return idx + 1 if u16_seen == utf16_offset else idx
    return len(text)


def selection_and_context(max_chars: int = 800) -> Dict[str, Optional[str]]:
    """Selected text plus the text just before and after the caret, when the app exposes them."""
    el = focused_element()
    out: Dict[str, Optional[str]] = {
        "selected_text": None,
        "before_text": None,
        "after_text": None,
        "surrounding_text": None,
    }
    if el is None:
        return out
    # Exclure immédiatement les champs sécurisés / mots de passe (AXSecureTextField)
    subrole = _attr(el, "AXSubrole")
    role = _attr(el, "AXRole")
    if subrole == "AXSecureTextField" or role == "AXSecureTextField":
        return out
    selected = _attr(el, "AXSelectedText")
    if isinstance(selected, str) and selected:
        out["selected_text"] = selected
    value = _attr(el, "AXValue")
    if not isinstance(value, str):
        return out
    out["surrounding_text"] = value[:max_chars]
    rng = _attr(el, "AXSelectedTextRange")
    if rng is not None:
        try:
            ok, cf_range = AXValueGetValue(rng, kAXValueCFRangeType, None)
            if ok:
                u16_loc, u16_len = max(0, int(cf_range.location)), max(0, int(cf_range.length))
                py_loc = _utf16_to_py_index(value, u16_loc)
                py_end = _utf16_to_py_index(value, u16_loc + u16_len)
                out["before_text"] = value[max(0, py_loc - max_chars):py_loc]
                out["after_text"] = value[py_end:py_end + max_chars]
                out["surrounding_text"] = value[max(0, py_loc - max_chars):min(len(value), py_end + max_chars)]
        except Exception:
            pass
    return out


def visible_texts(pid: int, limit: int = 12) -> List[str]:
    """A few short texts of the focused window (titles, labels) for context."""
    out: List[str] = []
    win = _attr(AXUIElementCreateApplication(pid), "AXFocusedWindow") if pid else None
    stack = [win] if win is not None else []
    seen = 0
    while stack and len(out) < limit and seen < 400:
        el = stack.pop()
        seen += 1
        subrole = _attr(el, "AXSubrole")
        role = _attr(el, "AXRole")
        if subrole == "AXSecureTextField" or role == "AXSecureTextField":
            continue
        for key in ("AXTitle", "AXValue", "AXDescription"):
            v = _attr(el, key)
            if isinstance(v, str) and 3 <= len(v.strip()) <= 80 and v.strip() not in out:
                out.append(v.strip())
                break
        kids = _attr(el, "AXChildren")
        if kids:
            stack.extend(list(kids)[:40])
    return out
