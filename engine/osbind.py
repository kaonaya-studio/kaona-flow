"""The engine's operating-system layer, one import point for engine/main.py and the modules
that type, read the active window or capture the screen.

- Windows: engine/win32/*.
- macOS: engine/macos/* only. The macOS app does not ship engine/win32.
- Linux: engine/win32/*, whose platform functions engine/linux/run.py replaces before this
  module is first imported (unchanged behaviour).

Platform-neutral code (workspace discovery, text formatting, shortcut logic) lives in
engine/shared and is the same everywhere.
"""

import sys
from typing import Any, Dict

from engine.shared.cursor_text import (  # noqa: F401
    _extract_clean_tokens,
    _is_valid_correction_pair,
    _match_tokens_diff,
    format_text_for_cursor_context,
)
from engine.shared.hotkeys_core import align_rewrite_shortcuts, mirror_rewrite_shortcut  # noqa: F401
from engine.shared.workspace import (  # noqa: F401
    discover_project_roots,
    get_workspace_file_index,
    match_style_profile,
)

if sys.platform == "darwin":
    from engine.macos.hotkeys import MacHotkeyManager as GlobalHotkeyManager  # noqa: F401
    from engine.macos.platform import (  # noqa: F401
        _force_foreground_window,
        apply_live_cursor_delta,
        can_live_type_into_hwnd,
        cancel_active_auto_learn_observation,
        capture_screen_rectangle,
        capture_selected_text_non_destructive,
        extract_window_ax_context,
        finalize_live_cursor_session,
        get_active_window_info,
        inject_text_at_cursor,
        is_cursor_in_editable_text_field,
        register_uipi_blocked_listener,
        resolve_effective_cursor_before_text,
        restore_clipboard,
        select_left_chars,
        send_backspaces,
        set_clipboard_unicode,
        snapshot_clipboard,
        try_read_uia_selection_and_context,
    )

    # The administrator-window bridge exists only on Windows (same answers as
    # engine/win32/uipi_bridge.py gives off Windows).
    def get_uipi_bridge_status() -> Dict[str, Any]:
        return {
            "supported": False,
            "engine_elevated": False,
            "task_installed": False,
            "task_outdated": False,
            "bridge_running": False,
            "bridge_pid": None,
        }

    def enable_uipi_bridge() -> Dict[str, Any]:
        raise RuntimeError("Le pont UIPI est spécifique à Windows.")

    def disable_uipi_bridge() -> Dict[str, Any]:
        return get_uipi_bridge_status()

else:
    from engine.win32.context import (  # noqa: F401
        extract_window_ax_context,
        get_active_window_info,
        is_cursor_in_editable_text_field,
        try_read_uia_selection_and_context,
    )
    from engine.win32.hotkeys import GlobalHotkeyManager  # noqa: F401
    from engine.win32.injector import (  # noqa: F401
        _force_foreground_window,
        apply_live_cursor_delta,
        can_live_type_into_hwnd,
        cancel_active_auto_learn_observation,
        capture_selected_text_non_destructive,
        finalize_live_cursor_session,
        inject_text_at_cursor,
        register_uipi_blocked_listener,
        resolve_effective_cursor_before_text,
        restore_clipboard,
        select_left_chars,
        send_backspaces,
        set_clipboard_unicode,
        snapshot_clipboard,
    )
    from engine.win32.uipi_bridge import (  # noqa: F401
        disable_uipi_bridge,
        enable_uipi_bridge,
        get_uipi_bridge_status,
    )
    from engine.win32.vision_capture import capture_screen_rectangle  # noqa: F401
