import asyncio
import os
import sys
import time
import threading
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

import numpy as np
from scipy.io import wavfile
from fastapi import FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel
import uvicorn

# Enable Per-Monitor v2 DPI Awareness BEFORE any Win32 / user32 call so GetCursorPos,
# GetWindowRect, GetMonitorInfoW, and SetWindowPos match Electron's physical HWND 1:1 on 4K/HiDPI!
if sys.platform == "win32":
    try:
        import ctypes as _dpi_ctypes
        if not _dpi_ctypes.windll.user32.SetProcessDpiAwarenessContext(_dpi_ctypes.c_void_p(-4)):
            _dpi_ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            import ctypes as _dpi_ctypes2
            _dpi_ctypes2.windll.user32.SetProcessDPIAware()
        except Exception:
            pass

# Ensure project root is on sys.path
ROOT_DIR = Path(__file__).resolve().parent.parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from engine import security as engine_security
from engine.storage.db import AUDIO_DIR, DATA_DIR, DEFAULT_OLLAMA_MODEL, DatabaseManager, detect_system_ui_language
from engine.storage.wispr_importer import analyze_wispr_profile, import_from_wispr_flow
from engine.audio.maudio_shield import (
    inspect_windows_mmdevice_rate,
    list_input_devices,
    reset_maudio_usb_port_elevated,
)
from engine.audio.recorder import AudioRecorder
from engine.recovery_guard import RecoveryTracker
from engine.audio.loopback_recorder import SystemLoopbackRecorder
from engine.audio.audio_ducker import AudioDucker
from engine.audio.prosody import analyze_terminal_intonation
from engine.audio.studio_voice import StudioVoiceEnhancer
from engine.audio.storage_manager import (
    apply_audio_retention_policy,
    compress_all_legacy_wavs,
    compress_single_audio_record,
    get_audio_storage_stats,
    load_audio_16k_any,
)
# OS layer: engine/win32 on Windows (and Linux, patched by engine/linux/run.py),
# engine/macos on macOS, engine/shared everywhere. See engine/osbind.py.
from engine.store import is_windows_store
from engine.osbind import (
    _extract_clean_tokens,
    _force_foreground_window,
    _is_valid_correction_pair,
    _match_tokens_diff,
    apply_live_cursor_delta,
    can_live_type_into_hwnd,
    cancel_active_auto_learn_observation,
    capture_screen_rectangle,
    capture_selected_text_non_destructive,
    disable_uipi_bridge,
    discover_project_roots,
    enable_uipi_bridge,
    extract_window_ax_context,
    finalize_live_cursor_session,
    format_text_for_cursor_context,
    get_active_window_info,
    get_uipi_bridge_status,
    GlobalHotkeyManager,
    inject_text_at_cursor,
    is_cursor_in_editable_text_field,
    match_style_profile,
    register_uipi_blocked_listener,
    resolve_effective_cursor_before_text,
    restore_clipboard,
    select_left_chars,
    set_clipboard_unicode,
    snapshot_clipboard,
    try_read_uia_selection_and_context,
)
from engine.brain.asr_whisper import LocalWhisperEngine
from engine.brain.llm_polish import LLMPolishEngine, TranslationUnavailable, is_untranslated
from engine.brain.voice_companion import VoiceCompanionEngine
from engine.brain.prompts import (
    VOICE_COMMANDS_CATALOG,
    _strip_whisper_hallucinations_and_loops,
    apply_deterministic_rules,
    build_prompt_architect_fallback,
    build_prompt_architect_prompts,
    build_vision_prompt_architect_prompts,
    detect_prompt_architect_voice_trigger,
    detect_quick_action_voice_command,
    detect_segment_language,
    detect_translation_voice_trigger,
    is_spoken_selection_instruction,
    is_spoken_selection_question,
    is_voice_command_enabled,
    parse_email_metadata,
)
from engine.brain.conference_engine import (
    ConferenceSpeakerTracker,
    analyze_voice_pitch_signature,
    answer_conference_question_fallback,
    build_compacted_conference,
    build_conference_llm_prompt,
    build_conference_qa_prompt,
    build_hybrid_notes_fallback,
    build_hybrid_notes_prompts,
    format_conference_export,
    merge_ai_synthesis_into_compacted,
    segment_transcript_with_audio_diarization,
    slice_audio_16k_into_speech_windows,
)
from engine.brain.subtitle_studio import (
    SUPPORTED_MEDIA_EXTENSIONS,
    count_untranslated_cues,
    decode_media_16k_mono,
    dub_subtitles_with_voice,
    render_subtitles,
    transcribe_media_file_to_subtitles,
    translate_subtitle_cues,
)
from engine.brain.suite_bridge import KaonaSuiteBridgeManager
from engine.brain.memory_engine import KaonaMemoryEngine
from engine.brain.speaker_diarizer import l2_normalize, parse_embedding_json, speaker_diarizer
from engine.storage.vault_backup import (
    create_vault_backup,
    get_vault_summary,
    inspect_vault_backup,
    PROTECTED_SETTINGS as _VAULT_PROTECTED_SETTINGS,
    restore_vault_backup,
)
from engine.updater import SignedOTAUpdater
from engine.mcp_server import (
    KaonaMCPDispatcher,
    MCP_TOOLS_SCHEMA,
    build_mcp_client_config_snippet,
)
from engine.mobile_gateway import MobilePairingGateway

KAONA_VERSION = "2.6.1"
KAONA_BUILD_TAG = (
    "2026.11.11 • Kaona Memory (Ctrl+K) • Studio Voice GTCRN • Continuity Mic QR • "
    "Serveur MCP • Compression Opus • Notes hybrides • Doublage Vocal GPU"
)

VISION_CAPTURES_DIR = DATA_DIR / "vision_captures"
VISION_CAPTURES_DIR.mkdir(parents=True, exist_ok=True)
TMP_SUBTITLES_DIR = DATA_DIR / "tmp_subtitles"
TMP_SUBTITLES_DIR.mkdir(parents=True, exist_ok=True)
EXPORTS_DIR = ROOT_DIR / "exports" / "conferences"
EXPORTS_DIR.mkdir(parents=True, exist_ok=True)


class WSConnectionManager:
    def __init__(self) -> None:
        self.active_connections: Set[WebSocket] = set()
        self.loop: Optional[asyncio.AbstractEventLoop] = None

    async def connect(self, websocket: WebSocket) -> None:
        await websocket.accept()
        self.active_connections.add(websocket)

    def disconnect(self, websocket: WebSocket) -> None:
        self.active_connections.discard(websocket)

    async def broadcast(self, payload: Dict[str, Any]) -> None:
        if not self.active_connections:
            return
        dead: List[WebSocket] = []
        for ws in list(self.active_connections):
            try:
                await ws.send_json(payload)
            except Exception:
                dead.append(ws)
        for ws in dead:
            self.active_connections.discard(ws)

    def broadcast_threadsafe(self, payload: Dict[str, Any]) -> None:
        if self.loop and self.loop.is_running() and self.active_connections:
            asyncio.run_coroutine_threadsafe(self.broadcast(payload), self.loop)


from engine.shared.hotkeys_core import align_rewrite_shortcuts, mirror_rewrite_shortcut


class KaonaCoordinator:
    def __init__(self) -> None:
        self.db = DatabaseManager()
        self.ws_manager = WSConnectionManager()
        settings = self.db.get_settings()

        self.whisper = LocalWhisperEngine(
            model_name=settings.get("whisper_model", "large-v3-turbo"),
            cache_dir=os.environ.get("WHISPER_CACHE_DIR"),
            vram_saver_mode=bool(settings.get("vram_saver_mode", True)),
        )
        self.llm = LLMPolishEngine()
        self.voice_companion = VoiceCompanionEngine()
        self.suite_bridge = KaonaSuiteBridgeManager()
        self.studio_voice = StudioVoiceEnhancer()
        self.memory = KaonaMemoryEngine(self.db)
        self.updater = SignedOTAUpdater(KAONA_VERSION, KAONA_BUILD_TAG)
        self.mobile_gateway = MobilePairingGateway(self)
        self.mcp_dispatcher = KaonaMCPDispatcher(self.db, self.memory, self.llm)

        self.recorder = AudioRecorder(
            preferred_substring=settings.get("preferred_mic_substring", "auto"),
            preroll_ms=int(settings.get("preroll_ms", 300)),
            watchdog_timeout_ms=int(settings.get("watchdog_timeout_ms", 95)),
            on_level_callback=self._on_audio_level,
            on_watchdog_event=self._on_watchdog_event,
        )
        self.loopback_recorder = SystemLoopbackRecorder(
            preferred_loopback_substring=settings.get("preferred_loopback_substring", "auto")
        )
        self.audio_ducker = AudioDucker()

        self.hotkeys = GlobalHotkeyManager(
            on_ptt_start=lambda: self.start_dictation(mode="dictation"),
            on_ptt_stop=self.stop_dictation_and_inject,
            on_handsfree_toggle=self.toggle_handsfree,
            on_command_trigger=self.toggle_selection_rewrite_mode,
            on_dismiss=self.cancel_dictation,
            on_paste_last=self.paste_last_dictation,
            on_promote_to_handsfree=self.promote_to_handsfree,
            on_prompt_architect_trigger=self.toggle_prompt_architect_mode,
            on_vision_aware_trigger=self.toggle_vision_aware_zone,
            on_selection_rewrite_trigger=self.toggle_selection_rewrite_mode,
            on_quick_rephrase_trigger=self.trigger_quick_rephrase,
            on_quick_rephrase_prev_trigger=self.cycle_previous_quick_rephrase,
            on_context_basket_trigger=self.add_to_context_basket,
            on_conference_bookmark_trigger=self.add_conference_bookmark,
            on_email_reply_trigger=self.trigger_email_reply_shortcut,
        )
        settings = align_rewrite_shortcuts(self.db, settings)
        self.hotkeys.update_config(settings)

        self._lock = threading.RLock()
        self.state: str = "idle"  # 'idle' | 'listening' | 'processing'
        self.current_mode: str = "dictation"  # 'dictation' | 'hands_free' | 'command' | 'email_reply'
        self.target_win_info: Dict[str, Any] = {}
        self.last_external_win_info: Dict[str, Any] = {}
        self.active_style: Dict[str, Any] = {"id": "default", "name": "Universel"}
        self.selected_context: Optional[str] = None
        self.cursor_before_text: Optional[str] = None
        self.cursor_after_text: Optional[str] = None
        self.current_ax_context: List[str] = []
        self._last_level_emit_ts: float = 0.0
        self._streaming_asr_lock = threading.Lock()
        self._abort_live_preview = threading.Event()
        self._active_sv_stream: Optional[Any] = None
        self._streamed_segments: List[str] = []
        self._streamed_low_conf: List[str] = []

        # Quick Rephrase (`Alt+;` & `Alt+Shift+;`) multi-variation history state
        self._quick_rephrase_state: Dict[str, Any] = {
            "original_text": "",
            "last_output": "",
            "all_versions": [],
            "current_pos": 0,
            "variation_index": 0,
            "previous_variants": [],
            "hwnd": 0,
            "last_ts": 0.0,
        }
        self._quick_rephrase_busy: bool = False

        # Multi-Block Context Basket (`Alt+Shift+!`)
        self.context_basket: List[Dict[str, Any]] = []

        # Smart Email Reply (`Alt+M`)
        self.last_captured_email: Optional[Dict[str, Any]] = None
        self.email_reply_history: List[Dict[str, Any]] = []

        # Vision-Aware Screen Selection Zone (`Alt+!`)
        self.vision_aware_active: bool = False
        self.vision_aware_bounds: Dict[str, Any] = {
            "x": 360,
            "y": 220,
            "width": 540,
            "height": 340,
            "scale_factor": 1.0,
        }
        self.last_vision_capture: Optional[Dict[str, Any]] = None

        # Conference Mode state (Mode Conférence & Réunions : Mode Entier + Mode Compacté)
        self._active_conference_id: Optional[str] = None
        self._conf_title: str = "Conférence"
        self._conf_participants: List[str] = ["Vous", "Interlocuteur 2"]
        self._conf_segments: List[Dict[str, Any]] = []
        self._conf_bookmarks: List[Dict[str, Any]] = []
        self._conf_dismissed_suggestions: List[str] = []
        self._conf_elapsed_cursor_sec: float = 0.0
        self._conf_speaker_tracker: Optional[ConferenceSpeakerTracker] = None
        self._sub_dictation_active: bool = False
        self._sub_dictation_start_chunk: int = 0
        self._sub_dictation_mode: str = "dictation"
        self._detected_call_info: Optional[Dict[str, Any]] = None
        self._call_detect_dismissed_until: float = 0.0
        self._pill_hit_rects: List[Dict[str, int]] = []
        self._pill_hit_rects_updated: bool = False
        self._pill_overlay_visible: bool = False
        self._pill_focusable_keyboard: bool = False
        self._pill_fallback_popup_until: float = 0.0
        self._pill_dragging_until: float = 0.0
        self._pill_drag_active: bool = False
        self._pill_drag_lock = threading.Lock()
        self._pill_custom_pos: Optional[Tuple[int, int]] = None
        self._live_typing_lock = threading.Lock()
        self._context_enriched_ev = threading.Event()
        self._live_typing_session: Dict[str, Any] = {
            "enabled": False,
            "aborted": False,
            "typed_text": "",
            "target_hwnd": 0,
            "is_terminal": False,
            "before_text": None,
            "after_text": None,
            "clipboard_saved": False,
            "clipboard_snap": None,
            "last_inject_ts": 0.0,
        }
        register_uipi_blocked_listener(self._on_uipi_admin_blocked)

        init_settings = self.db.get_settings()
        self._cached_pill_screen_anchor: str = str(
            init_settings.get("pill_screen_anchor", "bottom-center") or "bottom-center"
        )
        saved_pill_pos = init_settings.get("pill_position")
        if isinstance(saved_pill_pos, dict) and saved_pill_pos.get("x") is not None and saved_pill_pos.get("y") is not None:
            try:
                px, py = int(saved_pill_pos["x"]), int(saved_pill_pos["y"])
                # Ignore legacy HiDPI top-left drift artifacts such as (0, -8)
                if abs(px) <= 8 and abs(py) <= 14:
                    self._pill_custom_pos = None
                    self.db.update_settings({"pill_position": {"x": None, "y": None}})
                else:
                    self._pill_custom_pos = (px, py)
            except Exception:
                self._pill_custom_pos = None
        self._cached_show_pill_in_dictation: bool = bool(init_settings.get("show_pill_in_dictation", True))
        self._cached_show_pill_outside_dictation: bool = bool(
            init_settings.get("show_pill_outside_dictation", not bool(init_settings.get("oled_auto_hide", True)))
        )
        if self._cached_show_pill_outside_dictation:
            self._pill_overlay_visible = True

        # Seed a reference Conference if none exist yet so the user can immediately explore Mode Compacté & Mode Entier
        try:
            if len(self.db.list_conferences(limit=1)) == 0:
                self._seed_initial_conference()
        except Exception:
            pass

    def _on_uipi_admin_blocked(self, target_hwnd: int, text: str) -> None:
        app_label = (
            (self.target_win_info or {}).get("app_name")
            or (self.last_external_win_info or {}).get("app_name")
            or "Fenêtre Administrateur"
        )
        self._pill_fallback_popup_until = max(self._pill_fallback_popup_until, time.time() + 14.0)
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "uipi_admin_blocked",
                "hwnd": int(target_hwnd or 0),
                "app_name": app_label,
                "text": text,
            }
        )

    def _reset_live_typing_session(self) -> None:
        with self._live_typing_lock:
            self._live_typing_session = {
                "enabled": False,
                "aborted": False,
                "typed_text": "",
                "target_hwnd": 0,
                "is_terminal": False,
                "before_text": None,
                "after_text": None,
                "clipboard_saved": False,
                "clipboard_snap": None,
                "last_inject_ts": 0.0,
            }

    def _rollback_live_typed_text(self, restore_clip: bool = True) -> None:
        with self._live_typing_lock:
            sess = self._live_typing_session
            cur_typed = str(sess.get("typed_text") or "")
            clip_saved = bool(sess.get("clipboard_saved"))
            clip_snap = sess.get("clipboard_snap")
            tgt_hwnd = int(sess.get("target_hwnd") or 0)
            is_term = bool(sess.get("is_terminal"))
            sess["aborted"] = True
            if cur_typed:
                ok_rb, rem_txt = apply_live_cursor_delta(
                    prev_text=cur_typed,
                    next_text="",
                    target_hwnd=tgt_hwnd or None,
                    is_terminal=is_term,
                    abort_if_unfocused=True,
                )
                sess["typed_text"] = "" if ok_rb else rem_txt
            if restore_clip and clip_saved:
                sess["clipboard_saved"] = False
                sess["clipboard_snap"] = None
                finalize_live_cursor_session(
                    final_text="",
                    clipboard_snap=clip_snap,
                    target_hwnd=tgt_hwnd or None,
                    on_auto_learn_suggestion=None,
                )

    def _push_live_cursor_chunk(
        self,
        candidate_text: str,
        dict_items: List[Dict[str, Any]],
        settings: Dict[str, Any],
        is_partial_tail: bool = True,
    ) -> None:
        """
        Optional Zero-Wait Live Cursor Typing (`live_cursor_typing`):
        Types/pastes validated speech chunks incrementally into the active cursor field while speaking,
        using LCP diffing (`apply_live_cursor_delta`) so only changed trailing characters are adjusted.
        """
        if not bool(settings.get("live_cursor_typing", False)):
            return
        if not candidate_text or len(candidate_text.strip()) < 2:
            return
        if self.state != "listening" or self._abort_live_preview.is_set():
            return
        # Ensure initial target window + UIA cursor context has settled (< 25 ms) before first live paste
        self._context_enriched_ev.wait(timeout=0.075)
        if self.state != "listening" or self._abort_live_preview.is_set():
            return

        with self._live_typing_lock:
            sess = self._live_typing_session
            if sess.get("aborted"):
                return
            if (
                self.current_mode not in ("dictation", "hands_free")
                or bool(self.selected_context)
                or self.vision_aware_active
                or bool(settings.get("direct_prompt_architect_mode", False))
                or str(settings.get("translate_dictation_to", "off") or "off") not in ("", "off")
            ):
                sess["aborted"] = True
                return

            vc_cfg = settings.get("voice_commands_config") if isinstance(settings.get("voice_commands_config"), dict) else {}
            qa_act, _ = detect_quick_action_voice_command(candidate_text, vc_cfg)
            arch_trig, _, _ = detect_prompt_architect_voice_trigger(candidate_text, vc_cfg)
            tr_lang, _ = detect_translation_voice_trigger(
                candidate_text,
                default_target_lang="off",
                voice_commands_enabled=bool(settings.get("voice_translation_commands", True)),
                voice_commands_config=vc_cfg,
            )
            if qa_act or arch_trig or tr_lang:
                if sess.get("typed_text"):
                    ok_rb, rem_t = apply_live_cursor_delta(
                        prev_text=str(sess["typed_text"]),
                        next_text="",
                        target_hwnd=sess.get("target_hwnd") or None,
                        is_terminal=bool(sess.get("is_terminal")),
                        abort_if_unfocused=True,
                    )
                    sess["typed_text"] = "" if ok_rb else rem_t
                sess["aborted"] = True
                return

            if not sess.get("enabled"):
                win_snap = dict(self.target_win_info or self.last_external_win_info or {})
                tgt_hwnd = int(win_snap.get("hwnd") or 0)
                raw_before = self.cursor_before_text
                raw_after = self.cursor_after_text
                if (
                    not is_cursor_in_editable_text_field(
                        win_info=win_snap,
                        before_text=raw_before,
                        after_text=raw_after,
                    )
                    or not can_live_type_into_hwnd(tgt_hwnd)
                ):
                    sess["aborted"] = True
                    return
                sess["clipboard_snap"] = snapshot_clipboard()
                sess["clipboard_saved"] = True
                sess["target_hwnd"] = tgt_hwnd
                sess["is_terminal"] = bool(win_snap.get("is_terminal"))
                sess["before_text"] = resolve_effective_cursor_before_text(tgt_hwnd, raw_before)
                sess["after_text"] = raw_after
                sess["enabled"] = True

            now_t = time.perf_counter()
            if is_partial_tail and (now_t - float(sess.get("last_inject_ts") or 0.0)) < 0.42:
                return

            text_clean = candidate_text.strip()
            # Strip provisional single trailing period on intermediate segments so continued speech appends with 0 backspaces
            if text_clean.endswith(".") and not text_clean.endswith(".."):
                text_clean = text_clean[:-1].rstrip()
            if not text_clean:
                return

            custom_proper = {
                (d.get("replacement") or d.get("word") or "").split()[0].lower()
                for d in dict_items
                if d.get("is_active", 1)
                and (d.get("replacement") or d.get("word"))
                and (d.get("replacement") or d.get("word"))[0].isupper()
            }
            formatted_live = format_text_for_cursor_context(
                text=text_clean,
                before_text=sess.get("before_text"),
                after_text=None,
                custom_proper_nouns=custom_proper,
            )
            if not formatted_live or formatted_live == sess.get("typed_text"):
                return
            if self.state != "listening" or self._abort_live_preview.is_set():
                return

            ok_delta, cur_editor_txt = apply_live_cursor_delta(
                prev_text=str(sess.get("typed_text") or ""),
                next_text=formatted_live,
                target_hwnd=sess.get("target_hwnd") or None,
                is_terminal=bool(sess.get("is_terminal")),
                abort_if_unfocused=True,
            )
            if ok_delta:
                sess["typed_text"] = cur_editor_txt
                sess["last_inject_ts"] = time.perf_counter()
            else:
                sess["aborted"] = True

    def startup(self, loop: asyncio.AbstractEventLoop) -> None:
        self.ws_manager.loop = loop
        try:
            interrupted = self.recorder.recover_interrupted_session()
            if interrupted and interrupted.get("audio_path"):
                self.db.add_recoverable_dictation(
                    audio_path=interrupted["audio_path"],
                    duration_sec=interrupted.get("duration_sec", 0.0),
                    reason=interrupted.get("reason", "Interrompue par redémarrage"),
                    app_name="Session interrompue",
                )
        except Exception:
            pass
        try:
            self.recorder.start_warm_standby()
        except Exception as e:
            self.db.log_maudio_event("startup_warning", str(e))
        self.whisper.preload_async()
        if bool(self.db.get_settings().get("studio_voice_enabled", True)):
            self.studio_voice.preload_async()
        self.llm.warmup_ollama_async(self.db.get_settings().get("ollama_model", DEFAULT_OLLAMA_MODEL))
        self.hotkeys.start()
        self._start_external_window_tracker()
        # Recovery entries whose dictation is still being transcribed: they are written BEFORE Whisper runs
        # (crash safety), so they must not be offered as "interrupted" nor retrieved (second Whisper run on a busy GPU).
        self.recovery = RecoveryTracker()
        self._start_call_detection_monitor()
        self._start_pill_win32_guardian()
        self._start_vram_governor()
        init_st = self.db.get_settings()
        if bool(init_st.get("open_at_login", False)):
            threading.Thread(
                target=lambda: _sync_os_startup_entry(
                    True,
                    start_minimized=bool(init_st.get("start_minimized", True)),
                ),
                daemon=True,
                name="StartupShortcutSync",
            ).start()
        if bool(init_st.get("mobile_gateway_enabled", False)):
            try:
                self.mobile_gateway.start()
            except Exception:
                pass
        threading.Thread(
            target=lambda: apply_audio_retention_policy(self.db),
            daemon=True,
            name="AudioRetentionInit",
        ).start()

    def get_user_self_label(self) -> str:
        st = self.db.get_settings()
        custom = str(st.get("user_display_name") or "").strip()
        return custom if custom else "Vous"

    def _start_vram_governor(self) -> None:
        """
        Periodically checks GPU VRAM usage and idle duration so Kaona Speech automatically
        releases VRAM when idle or when sibling Kaona apps (Video, Darkroom, Create, Capture)
        put high memory pressure on the GPU.
        """
        def _worker() -> None:
            while True:
                time.sleep(20.0)
                try:
                    res = self.suite_bridge.govern_idle_vram(
                        engine_state=self.state,
                        vc_call_active=bool(getattr(self.voice_companion, "call_active", False)),
                        whisper_engine=self.whisper,
                        voice_cloner=getattr(self.voice_companion, "voice_cloner", None),
                        settings=self.db.get_settings(),
                    )
                    if res:
                        self.ws_manager.broadcast_threadsafe(
                            {
                                "type": "vram_governor_event",
                                "result": res,
                            }
                        )
                except Exception:
                    pass

        threading.Thread(target=_worker, daemon=True, name="VRAMGovernor").start()

    def _start_external_window_tracker(self) -> None:
        """
        Continuously tracks the last real foreground application window (excluding the
        Floating Pill and Vision Overlay) so even if a pill popup momentarily held focus,
        dictation and selection rewrites always paste into the window where the user clicked!
        """
        def _worker() -> None:
            while True:
                time.sleep(0.35)
                try:
                    win = get_active_window_info()
                    hwnd = int(win.get("hwnd") or 0)
                    title_low = (win.get("window_title") or "").lower()
                    cls_name = (win.get("class_name") or "").strip()
                    if (
                        hwnd != 0
                        and "kaonaspeechpilloverlay" not in title_low
                        and "kaonaspeechvisionoverlay" not in title_low
                        and cls_name not in ("Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd")
                    ):
                        with self._lock:
                            self.last_external_win_info = win
                except Exception:
                    pass

        threading.Thread(target=_worker, daemon=True, name="ExternalWinTracker").start()

    def shutdown(self) -> None:
        self.audio_ducker.unduck_async()
        self.hotkeys.stop()
        self.recorder.shutdown()
        try:
            self.mobile_gateway.stop()
        except Exception:
            pass

    def _on_audio_level(self, rms: float, bars: List[float], watchdog_recovered: bool) -> None:
        now = time.perf_counter()
        if not watchdog_recovered and (now - self._last_level_emit_ts) < 0.025:
            return
        self._last_level_emit_ts = now
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "audio_level",
                "rms": round(rms, 3),
                "bars": bars,
                "watchdog_recovered": watchdog_recovered,
            }
        )

    def _on_watchdog_event(self, event_type: str, details: str) -> None:
        self.db.log_maudio_event(event_type, details)
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "watchdog_event",
                "event_type": event_type,
                "details": details,
                "timestamp_ms": int(time.time() * 1000),
            }
        )

    def _on_auto_learn_suggestion(self, original: str, corrected: str) -> None:
        if not self.db.get_settings().get("auto_learn_dictionary", True):
            return
        orig_clean = " ".join((original or "").strip().split())
        corr_clean = " ".join((corrected or "").strip().split())
        max_orig_words = 4 if ("." in corr_clean and " " not in corr_clean) else 2
        if (
            not orig_clean
            or not corr_clean
            or len(orig_clean.split()) > max_orig_words
            or len(corr_clean.split()) > 2
            or not _is_valid_correction_pair(orig_clean, corr_clean)
        ):
            return
        # Skip if user already ignored this pair in this session or if present in active dictionary
        try:
            orig_low = orig_clean.lower()
            corr_low = corr_clean.lower()
            if (orig_low, corr_low) in getattr(self, "_ignored_auto_learn_pairs", set()):
                return
            for item in self.db.list_dictionary():
                if not item.get("is_active", 1):
                    continue
                w = (item.get("word") or "").strip().lower()
                r = (item.get("replacement") or "").strip().lower()
                if (w == orig_low and r == corr_low) or (not r and w == corr_low and orig_low == corr_low):
                    return
        except Exception:
            pass
        # Never auto-save into the live dictionary without explicit user click on the Pill popup
        self._pill_fallback_popup_until = time.time() + 24.0
        self._ensure_pill_topmost_win32(click_through=False)
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "auto_learn_candidate",
                "id": None,
                "original": orig_clean,
                "corrected": corr_clean,
                "auto_saved": False,
            }
        )

    def start_dictation(self, mode: str = "dictation", force_selection_check: bool = False) -> Dict[str, Any]:
        cancel_active_auto_learn_observation()
        with self._lock:
            is_in_conf = self._active_conference_id is not None
            if is_in_conf:
                if self._sub_dictation_active:
                    return {"status": "already_listening", "mode": self._sub_dictation_mode}
                self._sub_dictation_active = True
                self._sub_dictation_start_chunk = self.recorder.mark_sub_dictation_start()
                if self.hotkeys._handsfree_active or mode == "hands_free":
                    self._sub_dictation_mode = "hands_free"
                else:
                    self._sub_dictation_mode = mode
                self.current_mode = self._sub_dictation_mode
                self.state = "listening"
                if self._sub_dictation_mode == "hands_free":
                    self.hotkeys.set_handsfree_state(True)
            else:
                if self.state == "listening":
                    if getattr(self.recorder, "_is_recording", False):
                        return {"status": "already_listening", "mode": self.current_mode}
                    # Auto-recover from a stale "listening" state when audio recording is no longer active
                    self.state = "idle"
                    self.hotkeys.set_handsfree_state(False)

                if mode == "command":
                    self.current_mode = "command"
                elif self.hotkeys._handsfree_active or mode == "hands_free":
                    self.current_mode = "hands_free"
                else:
                    self.current_mode = mode

                self.state = "listening"
                if self.current_mode in ("hands_free", "prompt_architect", "command"):
                    self.hotkeys.set_handsfree_state(True)

                # 1. Start audio capture & pre-roll buffer IMMEDIATELY (0.0 ms latency!)
                try:
                    self.recorder.start_recording()
                except Exception as rec_err:
                    self.state = "idle"
                    self.hotkeys.set_handsfree_state(False)
                    self.db.log_maudio_event("start_recording_error", str(rec_err))
                    return {"status": "error", "error": str(rec_err)}
                st_duck = self.db.get_settings()
                if st_duck.get("auto_duck_audio", False):
                    self.audio_ducker.duck_async(float(st_duck.get("auto_duck_level", 0.15)))

            self._abort_live_preview.clear()
            self._context_enriched_ev.clear()
            self._streamed_segments = []
            self._streamed_low_conf = []
            self._active_sv_stream = None
            if not is_in_conf:
                self._reset_live_typing_session()
                st_sv = self.db.get_settings()
                if bool(st_sv.get("studio_voice_enabled", False)):
                    mic_nm_init = (getattr(self.recorder, "_active_device", None) or {}).get("name")
                    self._active_sv_stream = self.studio_voice.create_live_stream(
                        strength=float(st_sv.get("studio_voice_strength", 0.80)),
                        active_mic_name=mic_nm_init,
                    )

            self.selected_context = None
            self.cursor_before_text = None
            self.cursor_after_text = None
            self.current_ax_context = []

            cached_app = self.last_external_win_info.get("app_name") or "Écoute…"
            cached_style = (
                "Réécriture Sélection (Alt+:)"
                if self.current_mode == "command"
                else (self.active_style.get("name") or "Universel")
            )

        # Ensure any previous Floating Notepad popup is dismissed and Pill is click-through
        self.ws_manager.broadcast_threadsafe({"type": "dismiss_floating_notepad"})

        # Warm Whisper asynchronously in parallel while user speaks if VRAM was hibernated (0 ms post-speech wait!)
        self.whisper.preload_async()

        # 2. Broadcast "listening" to the Floating Pill IMMEDIATELY (< 1.5 ms) so the pill & sound cue trigger instantaneously!
        initial_payload = {
            "type": "state_changed",
            "state": "listening",
            "mode": self.current_mode,
            "app_name": cached_app,
            "window_title": self.last_external_win_info.get("window_title", ""),
            "style_id": self.active_style.get("id", "default"),
            "style_name": cached_style,
            "selected_context": None,
            "sub_dictation_in_conference": is_in_conf,
            "conference_id": self._active_conference_id,
        }
        self.ws_manager.broadcast_threadsafe(initial_payload)

        # 3. Resolve Win32 window info, UIA cursor context (`before_text`/`after_text`/`selected_text`),
        #    and live screen `ax_context` in a background thread while the user is already speaking!
        def _enrich_context_bg() -> None:
            try:
                win = get_active_window_info()
                title_low = (win.get("window_title") or "").lower()
                # If the Pill or Vision overlay momentarily held focus, immediately restore focus to the last clicked app window!
                if (
                    "kaonaspeechpilloverlay" in title_low
                    or "kaonaspeechvisionoverlay" in title_low
                    or not win.get("hwnd")
                ) and self.last_external_win_info.get("hwnd"):
                    win = dict(self.last_external_win_info)
                    _force_foreground_window(int(win["hwnd"]))

                target_hwnd = win.get("hwnd")
                self._ensure_pill_topmost_win32(target_hwnd, click_through=True)
                profiles = self.db.list_style_profiles()
                matched_style = match_style_profile(win, profiles)
                uia_ctx = try_read_uia_selection_and_context()
                sel = uia_ctx.get("selected_text")
                if not sel and force_selection_check:
                    sel = capture_selected_text_non_destructive(force_ctrl_c_fallback=True)

                with self._lock:
                    self.target_win_info = win
                    if (
                        "kaonaspeechpilloverlay" not in (win.get("window_title") or "").lower()
                        and "kaonaspeechvisionoverlay" not in (win.get("window_title") or "").lower()
                    ):
                        self.last_external_win_info = win
                    self.active_style = matched_style
                    if self.current_mode != "email_reply" or not self.selected_context:
                        self.selected_context = sel
                    self.cursor_before_text = uia_ctx.get("before_text")
                    self.cursor_after_text = uia_ctx.get("after_text")
                    if sel and self.current_mode == "dictation":
                        self.current_mode = "command"
                    cur_mode = self.current_mode
                self._context_enriched_ev.set()

                # Notify the Pill of the resolved app/style/mode without re-triggering the start sound cue
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "context_updated",
                        "mode": cur_mode,
                        "app_name": win.get("app_name", "Windows"),
                        "window_title": win.get("window_title", ""),
                        "style_id": matched_style.get("id", "default"),
                        "style_name": (
                            "Réécriture Sélection (Alt+:)"
                            if cur_mode == "command"
                            else matched_style.get("name", "Universel")
                        ),
                        "selected_context": (sel[:140] + "…") if sel and len(sel) > 140 else sel,
                    }
                )

                ax_terms = extract_window_ax_context(target_hwnd, max_ms=42)
                with self._lock:
                    self.current_ax_context = ax_terms
                self._ensure_pill_topmost_win32(target_hwnd)
            except Exception:
                self._context_enriched_ev.set()

        threading.Thread(target=_enrich_context_bg, daemon=True, name="ContextEnricher").start()

        # 4. Continuous Background Streaming ASR + Real-Time Self-Correction Worker:
        #    - Keeps a generous 10.5s–16.5s active sliding window so Whisper continuously re-evaluates
        #      and self-corrects earlier words as full sentence context arrives
        #    - Applies StudioVoice (GTCRN) + deterministic dictionary/self-repair rules (< 1 ms) on every tick
        #    - Runs a non-blocking contextual AI orthography/homophone pass (~220 ms) when enabled
        def _live_streaming_asr_worker() -> None:
            last_peek_chunk_idx = 0
            last_emitted_combined = ""
            ai_state: Dict[str, Any] = {
                "busy": False,
                "last_ts": 0.0,
                "last_input": "",
                "corrected_map": {},  # raw_partial -> corrected_partial
                "corrected_committed": "",
                "raw_committed_ref": "",
            }

            def _clean_live_det(raw_s: str, d_list: List[Dict[str, Any]], cfg: Dict[str, Any], ax_ctx: List[str]) -> str:
                if not raw_s or not raw_s.strip():
                    return ""
                det_out, _ = apply_deterministic_rules(
                    raw_s.strip(),
                    dictionary_items=d_list,
                    snippets=[],
                    remove_fillers=bool(cfg.get("remove_fillers", True)),
                    prosody_intonation="neutral",
                    win_info=self.target_win_info or {},
                    ax_context=ax_ctx,
                    natural_self_repair=bool(cfg.get("resolve_backtracking", True)),
                )
                return (det_out or raw_s).strip()

            def _schedule_ai_live_pass(
                committed_txt: str,
                partial_txt: str,
                d_list: List[Dict[str, Any]],
                cfg: Dict[str, Any],
                ax_ctx: List[str],
            ) -> None:
                if not bool(cfg.get("live_pill_realtime_correction", True)):
                    return
                now_t = time.perf_counter()
                combined_in = f"{committed_txt} {partial_txt}".strip() if committed_txt else partial_txt.strip()
                prev_words = len((ai_state["last_input"] or "").split())
                curr_words = len(combined_in.split())
                if (
                    ai_state["busy"]
                    or curr_words < 3
                    or combined_in == ai_state["last_input"]
                    or (abs(curr_words - prev_words) < 2 and not combined_in.endswith((".", "!", "?", ",")))
                    or (now_t - ai_state["last_ts"]) < 2.0
                ):
                    return
                ai_state["busy"] = True
                ai_state["last_ts"] = now_t
                ai_state["last_input"] = combined_in

                def _bg_correct() -> None:
                    try:
                        api_keys = self.db.get_api_keys()
                        corr_p, applied = self.llm.polish_live_preview(
                            raw_text=partial_txt or committed_txt,
                            dictionary_items=d_list,
                            settings=cfg,
                            api_keys=api_keys,
                            win_info=self.target_win_info or {},
                            ax_context=ax_ctx,
                        )
                        if not applied or not corr_p or self.state != "listening":
                            return
                        if partial_txt:
                            ai_state["corrected_map"][partial_txt] = corr_p
                            cur_comm = self._join_streamed_asr_segments(self._streamed_segments)
                            cur_comm_det = _clean_live_det(cur_comm, d_list, cfg, ax_ctx) if cur_comm else ""
                            # Only emit directly if no newer conflicting speech overwrote partial_txt;
                            # if 1-3 extra trailing words arrived during the ~220ms call, preserve them!
                            latest_emitted = last_emitted_combined
                            expected_before = f"{cur_comm_det} {partial_txt}".strip() if cur_comm_det else partial_txt
                            if latest_emitted == expected_before:
                                next_comb = f"{cur_comm_det} {corr_p}".strip() if cur_comm_det else corr_p
                                if next_comb != latest_emitted:
                                    self.ws_manager.broadcast_threadsafe(
                                        {
                                            "type": "live_transcript",
                                            "committed": cur_comm_det,
                                            "partial": corr_p,
                                            "text": next_comb,
                                            "corrected": True,
                                        }
                                    )
                                    self._push_live_cursor_chunk(next_comb, d_list, cfg, is_partial_tail=True)
                            elif latest_emitted.startswith(expected_before + " "):
                                extra_tail = latest_emitted[len(expected_before) :].strip()
                                merged_p = f"{corr_p} {extra_tail}".strip()
                                next_comb = f"{cur_comm_det} {merged_p}".strip() if cur_comm_det else merged_p
                                self.ws_manager.broadcast_threadsafe(
                                    {
                                        "type": "live_transcript",
                                        "committed": cur_comm_det,
                                        "partial": merged_p,
                                        "text": next_comb,
                                        "corrected": True,
                                    }
                                )
                                self._push_live_cursor_chunk(next_comb, d_list, cfg, is_partial_tail=True)
                        else:
                            ai_state["raw_committed_ref"] = committed_txt
                            ai_state["corrected_committed"] = corr_p
                            if last_emitted_combined == committed_txt:
                                self.ws_manager.broadcast_threadsafe(
                                    {
                                        "type": "live_transcript",
                                        "committed": corr_p,
                                        "partial": "",
                                        "text": corr_p,
                                        "corrected": True,
                                    }
                                )
                                self._push_live_cursor_chunk(corr_p, d_list, cfg, is_partial_tail=False)
                    except Exception:
                        pass
                    finally:
                        ai_state["busy"] = False

                threading.Thread(target=_bg_correct, daemon=True, name="LivePillAICorrect").start()

            sv_stream_ref = self._active_sv_stream
            sv_fed_chunk_idx = 0

            while True:
                time.sleep(0.18)
                if self._abort_live_preview.is_set():
                    break
                with self._lock:
                    if self.state != "listening":
                        break
                    ax_snapshot = list(self.current_ax_context)

                # Incrementally feed StudioVoice (GTCRN 16 kHz) OUTSIDE `_streaming_asr_lock` so
                # background neural denoising takes ~10 ms per tick while speaking and < 8 ms at key-up!
                if sv_stream_ref is not None and not self._abort_live_preview.is_set():
                    try:
                        new_chunks, new_total, sr_live = self.recorder.snapshot_chunks_from(sv_fed_chunk_idx)
                        if new_chunks:
                            sv_fed_chunk_idx = new_total
                            raw_slice = np.concatenate(new_chunks, axis=0).astype(np.float32)
                            lin_16k = self.recorder.resample_linear_16k(raw_slice, sr_live)
                            if lin_16k.size > 0:
                                sv_stream_ref.feed_16k(lin_16k)
                    except Exception:
                        pass

                if self._abort_live_preview.is_set():
                    break
                # Acquire _streaming_asr_lock BEFORE popping/peeking so stop_dictation never contends on GPU
                # Never block _streaming_asr_lock while Whisper is still loading/reloading on GPU
                if getattr(self.whisper, "_model", None) is None:
                    continue
                if self.state != "listening" or self._abort_live_preview.is_set():
                    break

                # Prepare config, audio chunks, resampling & StudioVoice OUTSIDE _streaming_asr_lock
                # so stop_dictation_and_inject() never stalls on CPU DSP or DB reads!
                try:
                    st_cfg = self.db.get_settings()
                    d_items = self.db.list_dictionary()
                    style_lang_live = str((self.active_style or {}).get("language") or "default").strip()
                    w_lang = (
                        style_lang_live
                        if style_lang_live and style_lang_live != "default"
                        else st_cfg.get("whisper_language", "fr+en")
                    )
                    w_whisper = bool(st_cfg.get("whispering_mode", False))
                    use_sv = bool(st_cfg.get("studio_voice_enabled", False))
                    sv_strength = float(st_cfg.get("studio_voice_strength", 0.80))
                    mic_nm = (getattr(self.recorder, "_active_device", None) or {}).get("name")

                    prev_streamed_chunk = self.recorder._streamed_chunk_idx
                    seg_16k = self.recorder.pop_completed_speech_segment(min_chunk_sec=8.0, max_chunk_sec=15.0)
                    if seg_16k is not None and seg_16k.size >= 4000:
                        if use_sv:
                            used_cached_sv = False
                            if sv_stream_ref is not None:
                                try:
                                    enh_all = sv_stream_ref.get_enhanced_so_far()
                                    s0 = prev_streamed_chunk * 320
                                    s1 = s0 + seg_16k.size
                                    if enh_all.size >= s1:
                                        seg_16k = self.recorder.normalize_16k(enh_all[s0:s1])
                                        used_cached_sv = True
                                except Exception:
                                    used_cached_sv = False
                            if not used_cached_sv:
                                try:
                                    seg_16k, _ = self.studio_voice.enhance_16k(
                                        seg_16k, strength=sv_strength, active_mic_name=mic_nm
                                    )
                                except Exception:
                                    pass
                        if not self._streaming_asr_lock.acquire(timeout=0.25):
                            continue
                        try:
                            if getattr(self.whisper, "_model", None) is None:
                                continue
                            part_text, _ = self.whisper.transcribe(
                                audio_16k=seg_16k,
                                dictionary_items=d_items,
                                language=w_lang,
                                ax_context=ax_snapshot,
                                whispering_mode=w_whisper,
                                fast_preview=False,
                            )
                            # Append even if state just transitioned to "processing" while Whisper was decoding this popped chunk!
                            if part_text and part_text.strip() and self.state in ("listening", "processing"):
                                self._streamed_segments.append(part_text.strip())
                                self._streamed_low_conf.extend(self.whisper.last_low_conf_words)
                                last_peek_chunk_idx = self.recorder._streamed_chunk_idx
                        finally:
                            self._streaming_asr_lock.release()

                        if self.state == "listening" and not self._abort_live_preview.is_set() and self._streamed_segments:
                            raw_joined = self._join_streamed_asr_segments(self._streamed_segments)
                            live_joined = _clean_live_det(raw_joined, d_items, st_cfg, ax_snapshot)
                            last_emitted_combined = live_joined
                            self.ws_manager.broadcast_threadsafe(
                                {
                                    "type": "live_transcript",
                                    "committed": live_joined,
                                    "partial": "",
                                    "text": live_joined,
                                    "corrected": False,
                                }
                            )
                            self._push_live_cursor_chunk(live_joined, d_items, st_cfg, is_partial_tail=False)
                            _schedule_ai_live_pass(live_joined, "", d_items, st_cfg, ax_snapshot)
                    elif (
                        (bool(st_cfg.get("live_pill_streaming", True)) or bool(st_cfg.get("live_cursor_typing", False)))
                        and self.state == "listening"
                        and not self._abort_live_preview.is_set()
                    ):
                        with self.recorder._lock:
                            cur_total_chunks = len(self.recorder._recorded_chunks)
                        if (cur_total_chunks - last_peek_chunk_idx) >= 22:
                            peek_16k: Optional[np.ndarray] = None
                            if use_sv and sv_stream_ref is not None:
                                enh_so_far = sv_stream_ref.get_enhanced_so_far()
                                start_s = max(
                                    self.recorder._streamed_chunk_idx * 320,
                                    enh_so_far.size - int(5.5 * 16000),
                                )
                                if (enh_so_far.size - start_s) >= int(0.55 * 16000):
                                    cand = enh_so_far[start_s:]
                                    if float(np.max(np.abs(cand))) >= 0.002:
                                        peek_16k = self.recorder.normalize_16k(cand)
                                        last_peek_chunk_idx = cur_total_chunks
                            if peek_16k is None:
                                peek_16k, peek_total = self.recorder.peek_unstreamed_speech_tail(
                                    min_sec=0.55, max_sec=5.5
                                )
                                last_peek_chunk_idx = peek_total
                                if peek_16k is not None and peek_16k.size >= 3200 and use_sv and sv_stream_ref is None:
                                    try:
                                        peek_16k, _ = self.studio_voice.enhance_16k(
                                            peek_16k, strength=sv_strength, active_mic_name=mic_nm
                                        )
                                    except Exception:
                                        pass
                            if (
                                peek_16k is not None
                                and peek_16k.size >= 3200
                                and self.state == "listening"
                                and not self._abort_live_preview.is_set()
                            ):
                                if not self._streaming_asr_lock.acquire(timeout=0.15):
                                    continue
                                tail_preview = ""
                                try:
                                    if (
                                        self.state == "listening"
                                        and not self._abort_live_preview.is_set()
                                        and getattr(self.whisper, "_model", None) is not None
                                    ):
                                        tail_preview, _ = self.whisper.transcribe(
                                            audio_16k=peek_16k,
                                            dictionary_items=d_items,
                                            language=w_lang,
                                            ax_context=ax_snapshot,
                                            whispering_mode=w_whisper,
                                            fast_preview=True,
                                        )
                                finally:
                                    self._streaming_asr_lock.release()

                                clean_tail_p = _clean_live_det(tail_preview or "", d_items, st_cfg, ax_snapshot)
                                if clean_tail_p and self.state == "listening" and not self._abort_live_preview.is_set():
                                    cached_corr_p = ai_state["corrected_map"].get(clean_tail_p)
                                    shown_partial = cached_corr_p or clean_tail_p
                                    raw_comm = self._join_streamed_asr_segments(self._streamed_segments)
                                    det_comm = _clean_live_det(raw_comm, d_items, st_cfg, ax_snapshot) if raw_comm else ""
                                    if det_comm and ai_state["raw_committed_ref"] == det_comm and ai_state["corrected_committed"]:
                                        shown_comm = ai_state["corrected_committed"]
                                    else:
                                        shown_comm = det_comm
                                    combined = (
                                        f"{shown_comm} {shown_partial}".strip()
                                        if shown_comm
                                        else shown_partial
                                    )
                                    if combined != last_emitted_combined:
                                        last_emitted_combined = combined
                                        if bool(st_cfg.get("live_pill_streaming", True)):
                                            self.ws_manager.broadcast_threadsafe(
                                                {
                                                    "type": "live_transcript",
                                                    "committed": shown_comm,
                                                    "partial": shown_partial,
                                                    "text": combined,
                                                    "corrected": bool(cached_corr_p),
                                                }
                                            )
                                        self._push_live_cursor_chunk(combined, d_items, st_cfg, is_partial_tail=True)
                                    if not cached_corr_p:
                                        _schedule_ai_live_pass(shown_comm, clean_tail_p, d_items, st_cfg, ax_snapshot)
                except Exception:
                    pass

        if not is_in_conf:
            threading.Thread(target=_live_streaming_asr_worker, daemon=True, name="LiveStreamASR").start()
        return initial_payload

    def _get_active_monitor_pill_bounds_win32(self, target_hwnd: Optional[int] = None) -> Dict[str, Any]:
        """
        Computes the ideal (x, y, width=720, height=340) bounds for `KaonaSpeechPillOverlay`
        on the monitor containing the mouse cursor (or custom dragged position), using Win32 `GetMonitorInfoW`
        and respecting `self._cached_pill_screen_anchor`.
        """
        import ctypes

        if not hasattr(self, "_win32_mon_types"):
            class _POINT(ctypes.Structure):
                _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]

            class _RECT(ctypes.Structure):
                _fields_ = [
                    ("left", ctypes.c_long),
                    ("top", ctypes.c_long),
                    ("right", ctypes.c_long),
                    ("bottom", ctypes.c_long),
                ]

            class _MONITORINFO(ctypes.Structure):
                _fields_ = [
                    ("cbSize", ctypes.c_ulong),
                    ("rcMonitor", _RECT),
                    ("rcWork", _RECT),
                    ("dwFlags", ctypes.c_ulong),
                ]

            u32_init = ctypes.windll.user32
            u32_init.MonitorFromPoint.argtypes = [_POINT, ctypes.c_ulong]
            u32_init.MonitorFromPoint.restype = ctypes.c_void_p
            u32_init.GetMonitorInfoW.argtypes = [ctypes.c_void_p, ctypes.POINTER(_MONITORINFO)]
            u32_init.GetMonitorInfoW.restype = ctypes.c_int
            u32_init.SetWindowPos.argtypes = [
                ctypes.c_void_p,
                ctypes.c_void_p,
                ctypes.c_int,
                ctypes.c_int,
                ctypes.c_int,
                ctypes.c_int,
                ctypes.c_uint,
            ]
            u32_init.SetWindowPos.restype = ctypes.c_bool
            self._win32_mon_types = (_POINT, _RECT, _MONITORINFO)

        _POINT, _RECT, _MONITORINFO = self._win32_mon_types
        u32 = ctypes.windll.user32
        pt = _POINT()
        u32.GetCursorPos(ctypes.byref(pt))

        hmon = u32.MonitorFromPoint(pt, 2)  # MONITOR_DEFAULTTONEAREST = 2
        mi = _MONITORINFO()
        mi.cbSize = ctypes.sizeof(_MONITORINFO)
        if hmon and u32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
            work_left = int(mi.rcWork.left)
            work_top = int(mi.rcWork.top)
            work_right = int(mi.rcWork.right)
            work_bottom = int(mi.rcWork.bottom)
        else:
            work_left, work_top = 0, 0
            work_right = int(u32.GetSystemMetrics(0))
            work_bottom = int(u32.GetSystemMetrics(1)) - 48

        pill_w = 720
        pill_h = 340
        try:
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if pill_hwnd:
                rect = (ctypes.c_long * 4)()
                if u32.GetWindowRect(pill_hwnd, ctypes.byref(rect)):
                    rw = int(rect[2] - rect[0])
                    rh = int(rect[3] - rect[1])
                    if rw >= 300 and rh >= 120:
                        pill_w = rw
                        pill_h = rh
        except Exception:
            pass

        margin_y = 14
        margin_x = 18
        work_w = max(pill_w, work_right - work_left)
        anchor = self._cached_pill_screen_anchor or "bottom-center"
        if anchor == "top-center":
            ideal_x = work_left + (work_w - pill_w) // 2
            ideal_y = work_top + margin_y
        elif anchor == "bottom-right":
            ideal_x = work_right - pill_w - margin_x
            ideal_y = work_bottom - pill_h - margin_y
        elif anchor == "bottom-left":
            ideal_x = work_left + margin_x
            ideal_y = work_bottom - pill_h - margin_y
        elif anchor == "top-right":
            ideal_x = work_right - pill_w - margin_x
            ideal_y = work_top + margin_y
        elif anchor == "top-left":
            ideal_x = work_left + margin_x
            ideal_y = work_top + margin_y
        else:
            ideal_x = work_left + (work_w - pill_w) // 2
            ideal_y = work_bottom - pill_h - margin_y

        # If the user explicitly dragged the pill to a custom position, keep it at that custom position!
        if self._pill_custom_pos is not None:
            cx, cy = self._pill_custom_pos
            pt_custom = _POINT(cx + pill_w // 2, cy + pill_h // 2)
            hmon_c = u32.MonitorFromPoint(pt_custom, 2)
            mi_c = _MONITORINFO()
            mi_c.cbSize = ctypes.sizeof(_MONITORINFO)
            if hmon_c and u32.GetMonitorInfoW(hmon_c, ctypes.byref(mi_c)):
                c_left = int(mi_c.rcWork.left)
                c_top = int(mi_c.rcWork.top)
                c_right = int(mi_c.rcWork.right)
                c_bottom = int(mi_c.rcWork.bottom)
                ideal_x = max(c_left - pill_w // 2 + 60, min(c_right - pill_w // 2 - 60, cx))
                ideal_y = max(c_top - pill_h + 70, min(c_bottom - 44, cy))
            else:
                ideal_x, ideal_y = cx, cy

        return {
            "x": ideal_x,
            "y": ideal_y,
            "width": pill_w,
            "height": pill_h,
            "anchor": anchor,
            "work_left": work_left,
            "work_top": work_top,
            "work_right": work_right,
            "work_bottom": work_bottom,
            "cursor_x": int(pt.x),
            "cursor_y": int(pt.y),
            "custom_pos": list(self._pill_custom_pos) if self._pill_custom_pos else None,
        }

    def start_native_pill_drag_win32(self) -> Dict[str, Any]:
        """
        Starts an 85 FPS pure Win32 physical-pixel cursor-delta drag loop (`GetCursorPos` + `GetWindowRect`
        + `SetWindowPos` + `GetAsyncKeyState(VK_LBUTTON)`).
        Guarantees 1:1 cursor tracking on any DPI (100%..250%) with ZERO DIP/physical coordinate drift,
        even if the user flicks the mouse rapidly outside the overlay window.
        """
        try:
            import ctypes
            import math

            self._get_active_monitor_pill_bounds_win32()
            u32 = ctypes.windll.user32
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if not pill_hwnd:
                return {"ok": False, "error": "Pill window not found"}

            with self._pill_drag_lock:
                if self._pill_drag_active:
                    return {"ok": True, "already_dragging": True}
                self._pill_drag_active = True
                self._pill_dragging_until = time.time() + 60.0

            start_pt = (ctypes.c_long * 2)()
            u32.GetCursorPos(ctypes.byref(start_pt))
            start_rect = (ctypes.c_long * 4)()
            u32.GetWindowRect(pill_hwnd, ctypes.byref(start_rect))
            start_cx, start_cy = int(start_pt[0]), int(start_pt[1])
            start_wx, start_wy = int(start_rect[0]), int(start_rect[1])

            # Ensure window is immediately non-transparent during drag
            GWL_EXSTYLE = -20
            WS_EX_NOACTIVATE = 0x08000000
            WS_EX_LAYERED = 0x00080000
            WS_EX_TRANSPARENT = 0x00000020
            ex_style = u32.GetWindowLongW(pill_hwnd, GWL_EXSTYLE)
            u32.SetWindowLongW(pill_hwnd, GWL_EXSTYLE, (ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED) & ~WS_EX_TRANSPARENT)

            def _drag_worker() -> None:
                hwnd_topmost = ctypes.c_void_p(-1)
                cur_pt = (ctypes.c_long * 2)()
                moved = False
                last_nx, last_ny = start_wx, start_wy
                swap_btn = bool(u32.GetSystemMetrics(23))  # SM_SWAPBUTTON
                vk_primary = 0x02 if swap_btn else 0x01
                try:
                    while self._pill_drag_active:
                        # Check hardware mouse button state so release outside window always terminates cleanly
                        if (u32.GetAsyncKeyState(vk_primary) & 0x8000) == 0:
                            break
                        u32.GetCursorPos(ctypes.byref(cur_pt))
                        dx_p = int(cur_pt[0]) - start_cx
                        dy_p = int(cur_pt[1]) - start_cy
                        if not moved and math.hypot(dx_p, dy_p) >= 5.0:
                            moved = True
                        if moved:
                            nx = start_wx + dx_p
                            ny = start_wy + dy_p
                            if nx != last_nx or ny != last_ny:
                                last_nx, last_ny = nx, ny
                                self._pill_custom_pos = (nx, ny)
                                self._pill_dragging_until = time.time() + 1.5
                                u32.SetWindowPos(pill_hwnd, hwnd_topmost, nx, ny, 0, 0, 0x4011)
                        time.sleep(0.012)
                except Exception:
                    pass
                finally:
                    with self._pill_drag_lock:
                        self._pill_drag_active = False
                        self._pill_dragging_until = 0.0
                    if moved and self._pill_custom_pos is not None:
                        try:
                            new_st = self.db.update_settings(
                                {"pill_position": {"x": self._pill_custom_pos[0], "y": self._pill_custom_pos[1]}}
                            )
                            self.ws_manager.broadcast_threadsafe(
                                {
                                    "type": "pill_drag_finished",
                                    "moved": True,
                                    "x": self._pill_custom_pos[0],
                                    "y": self._pill_custom_pos[1],
                                    "settings": new_st,
                                }
                            )
                        except Exception:
                            pass
                    else:
                        self.ws_manager.broadcast_threadsafe(
                            {"type": "pill_drag_finished", "moved": False, "x": last_nx, "y": last_ny}
                        )

            threading.Thread(target=_drag_worker, daemon=True, name="NativePillDragWin32").start()
            return {"ok": True, "start_x": start_wx, "start_y": start_wy}
        except Exception as e:
            with self._pill_drag_lock:
                self._pill_drag_active = False
                self._pill_dragging_until = 0.0
            return {"ok": False, "error": str(e)}

    def stop_native_pill_drag_win32(self, save: bool = True) -> Dict[str, Any]:
        with self._pill_drag_lock:
            self._pill_drag_active = False
            self._pill_dragging_until = 0.0
        if save and self._pill_custom_pos is not None:
            self.db.update_settings(
                {"pill_position": {"x": self._pill_custom_pos[0], "y": self._pill_custom_pos[1]}}
            )
        return {
            "ok": True,
            "custom_pos": list(self._pill_custom_pos) if self._pill_custom_pos else None,
        }

    def set_pill_anchor_win32(self, anchor: str) -> Dict[str, Any]:
        valid = ("bottom-center", "top-center", "bottom-right", "bottom-left", "top-right", "top-left")
        clean_anchor = anchor if anchor in valid else "bottom-center"
        self._cached_pill_screen_anchor = clean_anchor
        self._pill_custom_pos = None
        self._pill_dragging_until = 0.0
        new_settings = self.db.update_settings(
            {
                "pill_screen_anchor": clean_anchor,
                "pill_position": {"x": None, "y": None},
            }
        )
        bounds = self._get_active_monitor_pill_bounds_win32()
        ix, iy = bounds["x"], bounds["y"]
        try:
            import ctypes
            u32 = ctypes.windll.user32
            hwnd_topmost = ctypes.c_void_p(-1)
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if pill_hwnd:
                rect = (ctypes.c_long * 4)()
                u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
                dx = int(ix - rect[0])
                dy = int(iy - rect[1])
                u32.SetWindowPos(pill_hwnd, hwnd_topmost, ix, iy, 0, 0, 0x4011)
                self.ws_manager.broadcast_threadsafe(
                    {"type": "pill_move_by", "dx": dx, "dy": dy, "x": ix, "y": iy, "reset": True, "anchor": clean_anchor}
                )
        except Exception:
            pass
        self.ws_manager.broadcast_threadsafe({"type": "settings_updated", "settings": new_settings})
        return {"ok": True, "anchor": clean_anchor, "x": ix, "y": iy, "settings": new_settings}

    def move_pill_win32(
        self,
        x: Optional[int] = None,
        y: Optional[int] = None,
        dx: Optional[int] = None,
        dy: Optional[int] = None,
        dragging: bool = False,
        save: bool = False,
    ) -> Dict[str, Any]:
        """
        Moves `KaonaSpeechPillOverlay` immediately via Win32 `SetWindowPos` using physical coordinates
        and updates `self._pill_custom_pos` ONLY when actual movement coordinates (`x, y` or `dx, dy`) are provided.
        """
        try:
            import ctypes
            self._get_active_monitor_pill_bounds_win32()
            u32 = ctypes.windll.user32
            hwnd_topmost = ctypes.c_void_p(-1)
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if dragging:
                self._pill_dragging_until = time.time() + 1.2
            elif not self._pill_drag_active:
                self._pill_dragging_until = 0.0

            cur_x, cur_y = 0, 0
            if pill_hwnd:
                rect = (ctypes.c_long * 4)()
                if u32.GetWindowRect(pill_hwnd, ctypes.byref(rect)):
                    cur_x, cur_y = int(rect[0]), int(rect[1])

            has_explicit_coords = (x is not None and y is not None) or (dx is not None or dy is not None)
            if x is not None and y is not None:
                nx, ny = int(x), int(y)
                self._pill_custom_pos = (nx, ny)
            elif dx is not None or dy is not None:
                base_x, base_y = self._pill_custom_pos if self._pill_custom_pos is not None else (cur_x, cur_y)
                nx = int(base_x + int(dx or 0))
                ny = int(base_y + int(dy or 0))
                self._pill_custom_pos = (nx, ny)
            elif self._pill_custom_pos is not None:
                nx, ny = self._pill_custom_pos
            else:
                nx, ny = cur_x, cur_y

            if pill_hwnd and has_explicit_coords:
                # 0x4000 (SWP_ASYNCWINDOWPOS) | 0x0010 (SWP_NOACTIVATE) | 0x0001 (SWP_NOSIZE)
                u32.SetWindowPos(pill_hwnd, hwnd_topmost, nx, ny, 0, 0, 0x4011)

            if save and self._pill_custom_pos is not None:
                self.db.update_settings({"pill_position": {"x": self._pill_custom_pos[0], "y": self._pill_custom_pos[1]}})
            return {"ok": True, "x": nx, "y": ny, "dragging": dragging}
        except Exception as e:
            return {"ok": False, "error": str(e)}

    def reset_pill_position_win32(self) -> Dict[str, Any]:
        """
        Resets `self._pill_custom_pos` to `None`, persists `pill_position: {"x": None, "y": None}`,
        and snaps `KaonaSpeechPillOverlay` back to the configured anchor on the active monitor.
        """
        with self._pill_drag_lock:
            self._pill_drag_active = False
            self._pill_dragging_until = 0.0
        self._pill_custom_pos = None
        new_settings = self.db.update_settings({"pill_position": {"x": None, "y": None}})
        bounds = self._get_active_monitor_pill_bounds_win32()
        ix, iy = bounds["x"], bounds["y"]
        try:
            import ctypes
            u32 = ctypes.windll.user32
            hwnd_topmost = ctypes.c_void_p(-1)
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if pill_hwnd:
                rect = (ctypes.c_long * 4)()
                u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
                dx = int(ix - rect[0])
                dy = int(iy - rect[1])
                u32.SetWindowPos(pill_hwnd, hwnd_topmost, ix, iy, 0, 0, 0x4011)
                self.ws_manager.broadcast_threadsafe({"type": "pill_move_by", "dx": dx, "dy": dy, "x": ix, "y": iy, "reset": True})
        except Exception:
            pass
        self.ws_manager.broadcast_threadsafe({"type": "settings_updated", "settings": new_settings})
        return {"ok": True, "x": ix, "y": iy, "settings": new_settings}

    def _is_cursor_in_pill_interactive_zone(
        self,
        rel_x: int,
        rel_y: int,
        win_w: int = 1020,
        win_h: int = 480,
    ) -> bool:
        """
        Returns True when the pill is currently being dragged OR when the cursor `(rel_x, rel_y)`
        relative to `KaonaSpeechPillOverlay` is inside an interactive `[data-pill-hit]` element
        (such as the draggable pill capsule, live streaming bubble, `Stop`, `Cancel`, or an open popup card).
        """
        if self._pill_drag_active or time.time() < self._pill_dragging_until:
            return True

        if rel_x < -6 or rel_x > win_w + 6 or rel_y < -6 or rel_y > win_h + 6:
            return False

        if self._pill_hit_rects_updated:
            pad = 6
            for r in list(self._pill_hit_rects):
                rx = int(r.get("x", 0)) - pad
                ry = int(r.get("y", 0)) - pad
                rw = int(r.get("w", 0)) + pad * 2
                rh = int(r.get("h", 0)) + pad * 2
                if rx <= rel_x <= rx + rw and ry <= rel_y <= ry + rh:
                    return True
            return False

        # Fallback hit-testing scaled to `win_w x win_h`:
        sx = win_w / 720.0
        sy = win_h / 340.0
        if time.time() < self._pill_fallback_popup_until:
            if int(110 * sx) <= rel_x <= int(610 * sx) and int(20 * sy) <= rel_y <= int(310 * sy):
                return True

        if (self.state in ("listening", "processing", "injected") and self.current_mode != "voice_companion") or self._cached_show_pill_outside_dictation:
            return int(140 * sx) <= rel_x <= int(580 * sx) and int(180 * sy) <= rel_y <= int(336 * sy)
        return False

    def _ensure_pill_topmost_win32(self, target_hwnd: Optional[int] = None, click_through: bool = True) -> None:
        """
        Ensures the Floating Pill overlay window (`KaonaSpeechPillOverlay`) is visible,
        positioned at its custom or bottom-center location, and elevated above all windows.
        """
        try:
            import ctypes

            if self.state != "idle" and not self._cached_show_pill_in_dictation and click_through:
                return

            self._pill_overlay_visible = True
            bounds = self._get_active_monitor_pill_bounds_win32(target_hwnd)
            u32 = ctypes.windll.user32
            hwnd_topmost = ctypes.c_void_p(-1)
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if not pill_hwnd:
                return

            GWL_EXSTYLE = -20
            WS_EX_NOACTIVATE = 0x08000000
            WS_EX_LAYERED = 0x00080000
            WS_EX_TRANSPARENT = 0x00000020

            ix, iy, iw, ih = bounds["x"], bounds["y"], bounds["width"], bounds["height"]
            rel_x = bounds["cursor_x"] - ix
            rel_y = bounds["cursor_y"] - iy
            effective_click_through = (
                False
                if self._pill_focusable_keyboard
                else (not self._is_cursor_in_pill_interactive_zone(rel_x, rel_y, iw, ih))
            )

            u32.EnableWindow(pill_hwnd, 1)
            ex_style = u32.GetWindowLongW(pill_hwnd, GWL_EXSTYLE)
            if effective_click_through:
                ex_style |= (WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT)
            else:
                ex_style = (ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED) & ~WS_EX_TRANSPARENT
            u32.SetWindowLongW(pill_hwnd, GWL_EXSTYLE, ex_style)

            if time.time() < self._pill_dragging_until:
                return

            rect = (ctypes.c_long * 4)()
            u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
            needs_move = abs(rect[0] - ix) > 6 or abs(rect[1] - iy) > 6
            if needs_move:
                dx = int(ix - rect[0])
                dy = int(iy - rect[1])
                # 0x4000 (SWP_ASYNCWINDOWPOS) | 0x0010 (SWP_NOACTIVATE) | 0x0001 (SWP_NOSIZE)
                u32.SetWindowPos(pill_hwnd, hwnd_topmost, ix, iy, 0, 0, 0x4011)
                self.ws_manager.broadcast_threadsafe({"type": "pill_move_by", "dx": dx, "dy": dy, "x": ix, "y": iy})
            else:
                # 0x4000 (SWP_ASYNCWINDOWPOS) | 0x0010 (SWP_NOACTIVATE) | 0x0002 (SWP_NOMOVE) | 0x0001 (SWP_NOSIZE)
                u32.SetWindowPos(pill_hwnd, hwnd_topmost, 0, 0, 0, 0, 0x4013)
        except Exception:
            pass

    def _start_pill_win32_guardian(self) -> None:
        """
        25ms Win32 guardian loop that:
        1. Respects the two separate visibility settings:
           - `show_pill_in_dictation` (during dictation)
           - `show_pill_outside_dictation` (outside dictation / idle)
        2. Keeps `KaonaSpeechPillOverlay` at the user's custom dragged position (or bottom-center of active monitor if default).
        3. Guarantees 100% click-through outside `[data-pill-hit]` elements while allowing smooth dragging and clicks on the pill.
        """
        def _guardian() -> None:
            import ctypes
            self._get_active_monitor_pill_bounds_win32()
            u32 = ctypes.windll.user32
            hwnd_topmost = ctypes.c_void_p(-1)
            GWL_EXSTYLE = -20
            WS_EX_NOACTIVATE = 0x08000000
            WS_EX_LAYERED = 0x00080000
            WS_EX_TRANSPARENT = 0x00000020

            time.sleep(0.25)

            last_pos_check = 0.0
            last_seen_state = "idle"
            last_affinity_hwnd = 0
            while True:
                time.sleep(0.025)
                try:
                    if self._pill_focusable_keyboard:
                        continue
                    pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
                    if not pill_hwnd:
                        continue
                    if pill_hwnd != last_affinity_hwnd:
                        last_affinity_hwnd = pill_hwnd
                        try:
                            hide_cap = bool(self.db.get_settings().get("hide_pill_in_screen_capture", False))
                            u32.SetWindowDisplayAffinity(pill_hwnd, 0x00000011 if hide_cap else 0x00000000)
                        except Exception:
                            pass

                    now = time.perf_counter()
                    cur_state = self.state
                    state_just_activated = (
                        cur_state != "idle"
                        and last_seen_state == "idle"
                        and self.current_mode != "voice_companion"
                    )
                    if state_just_activated and self._cached_show_pill_in_dictation:
                        self._pill_overlay_visible = True
                    last_seen_state = cur_state

                    should_show_pill = (
                        (cur_state != "idle" and self.current_mode != "voice_companion" and self._cached_show_pill_in_dictation)
                        or (cur_state == "idle" and self._cached_show_pill_outside_dictation)
                        or self._pill_overlay_visible
                        or (time.time() < self._pill_fallback_popup_until)
                        or (time.time() < self._pill_dragging_until)
                    )

                    if not should_show_pill:
                        ex_style = u32.GetWindowLongW(pill_hwnd, GWL_EXSTYLE)
                        if not (ex_style & WS_EX_TRANSPARENT):
                            u32.SetWindowLongW(
                                pill_hwnd,
                                GWL_EXSTYLE,
                                ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
                            )
                        continue

                    rect = (ctypes.c_long * 4)()
                    u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
                    win_w = max(300, int(rect[2] - rect[0]))
                    win_h = max(120, int(rect[3] - rect[1]))

                    # Check position every 450ms (unless user is actively dragging the pill)
                    if time.time() >= self._pill_dragging_until and (state_just_activated or (now - last_pos_check) >= 0.45):
                        last_pos_check = now
                        bounds = self._get_active_monitor_pill_bounds_win32()
                        ix, iy = bounds["x"], bounds["y"]
                        if abs(rect[0] - ix) > 8 or abs(rect[1] - iy) > 8:
                            dx = int(ix - rect[0])
                            dy = int(iy - rect[1])
                            u32.SetWindowPos(pill_hwnd, hwnd_topmost, ix, iy, 0, 0, 0x4011)
                            self.ws_manager.broadcast_threadsafe({"type": "pill_move_by", "dx": dx, "dy": dy, "x": ix, "y": iy})
                            u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
                        else:
                            u32.SetWindowPos(pill_hwnd, hwnd_topmost, 0, 0, 0, 0, 0x4013)

                    pt = (ctypes.c_long * 2)()
                    u32.GetCursorPos(ctypes.byref(pt))
                    rel_x = int(pt[0] - rect[0])
                    rel_y = int(pt[1] - rect[1])

                    in_zone = self._is_cursor_in_pill_interactive_zone(rel_x, rel_y, win_w, win_h)
                    ex_style = u32.GetWindowLongW(pill_hwnd, GWL_EXSTYLE)
                    is_currently_transparent = bool(ex_style & WS_EX_TRANSPARENT)
                    should_be_transparent = not in_zone

                    if should_be_transparent != is_currently_transparent:
                        if should_be_transparent:
                            new_ex = ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT
                        else:
                            new_ex = (ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED) & ~WS_EX_TRANSPARENT
                        u32.SetWindowLongW(pill_hwnd, GWL_EXSTYLE, new_ex)
                except Exception:
                    pass

        threading.Thread(target=_guardian, daemon=True, name="PillWin32Guardian").start()

    def set_pill_hit_rects(
        self,
        rects: List[Dict[str, Any]],
        viewport_w: int = 0,
        viewport_h: int = 0,
        active: Optional[bool] = None,
    ) -> Dict[str, Any]:
        sx = 1.0
        sy = 1.0
        try:
            import ctypes
            self._get_active_monitor_pill_bounds_win32()
            u32 = ctypes.windll.user32
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if pill_hwnd and viewport_w > 100 and viewport_h > 50:
                wrect = (ctypes.c_long * 4)()
                if u32.GetWindowRect(pill_hwnd, ctypes.byref(wrect)):
                    pw = int(wrect[2] - wrect[0])
                    ph = int(wrect[3] - wrect[1])
                    if pw > 100 and ph > 50:
                        sx = pw / float(viewport_w)
                        sy = ph / float(viewport_h)
        except Exception:
            pass

        cleaned: List[Dict[str, int]] = []
        for r in rects or []:
            try:
                cleaned.append(
                    {
                        "x": int(round(float(r.get("x", 0)) * sx)),
                        "y": int(round(float(r.get("y", 0)) * sy)),
                        "w": max(4, int(round(float(r.get("w", 0)) * sx))),
                        "h": max(4, int(round(float(r.get("h", 0)) * sy))),
                    }
                )
            except Exception:
                pass
        self._pill_hit_rects = cleaned
        self._pill_hit_rects_updated = True
        if active is not None:
            self._pill_overlay_visible = bool(active)
        else:
            self._pill_overlay_visible = bool(cleaned) or (self.state != "idle" and self._cached_show_pill_in_dictation)

        dx, dy = 0, 0
        try:
            import ctypes
            u32 = ctypes.windll.user32
            hwnd_topmost = ctypes.c_void_p(-1)
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if pill_hwnd and time.time() >= self._pill_dragging_until:
                if not self._pill_overlay_visible and self.state == "idle" and not self._cached_show_pill_outside_dictation:
                    GWL_EXSTYLE = -20
                    WS_EX_NOACTIVATE = 0x08000000
                    WS_EX_LAYERED = 0x00080000
                    WS_EX_TRANSPARENT = 0x00000020
                    ex_style = u32.GetWindowLongW(pill_hwnd, GWL_EXSTYLE)
                    u32.SetWindowLongW(
                        pill_hwnd,
                        GWL_EXSTYLE,
                        ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
                    )
                else:
                    rect = (ctypes.c_long * 4)()
                    u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
                    bounds = self._get_active_monitor_pill_bounds_win32()
                    if abs(rect[0] - bounds["x"]) > 6 or abs(rect[1] - bounds["y"]) > 6:
                        dx = int(bounds["x"] - rect[0])
                        dy = int(bounds["y"] - rect[1])
                        u32.SetWindowPos(pill_hwnd, hwnd_topmost, bounds["x"], bounds["y"], 0, 0, 0x4011)
                        self.ws_manager.broadcast_threadsafe({"type": "pill_move_by", "dx": dx, "dy": dy, "x": bounds["x"], "y": bounds["y"]})
        except Exception:
            pass
        return {
            "ok": True,
            "count": len(cleaned),
            "active": self._pill_overlay_visible,
            "scale_x": round(sx, 3),
            "scale_y": round(sy, 3),
            "dx": dx,
            "dy": dy,
        }

    def reload_pill_window_win32(self) -> Dict[str, Any]:
        """
        Triggers a clean reload of `KaonaSpeechPillOverlay` via WebSocket without mutating
        GWL_EXSTYLE or stealing focus.
        """
        self.ws_manager.broadcast_threadsafe({"type": "reload_window"})
        return {"ok": True, "reloaded": True}

    def set_pill_focusable_win32(self, focusable: bool, click_through: bool = False) -> Dict[str, Any]:
        """
        Toggles keyboard focusability and Win32 kernel click-through (`WS_EX_TRANSPARENT`)
        on `KaonaSpeechPillOverlay` via Win32 `GWL_EXSTYLE` WITHOUT ever setting `WS_DISABLED`.
        """
        try:
            import ctypes

            u32 = ctypes.windll.user32
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            if not pill_hwnd:
                return {"ok": False}

            GWL_EXSTYLE = -20
            WS_EX_NOACTIVATE = 0x08000000
            WS_EX_LAYERED = 0x00080000
            WS_EX_TRANSPARENT = 0x00000020

            self._pill_focusable_keyboard = bool(focusable)
            u32.EnableWindow(pill_hwnd, 1)
            ex_style = u32.GetWindowLongW(pill_hwnd, GWL_EXSTYLE)
            if focusable:
                ex_style = (ex_style | WS_EX_LAYERED) & ~(WS_EX_NOACTIVATE | WS_EX_TRANSPARENT)
                u32.SetWindowLongW(pill_hwnd, GWL_EXSTYLE, ex_style)
                u32.SetForegroundWindow(pill_hwnd)
                u32.SetFocus(pill_hwnd)
            else:
                rect = (ctypes.c_long * 4)()
                u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
                pt = (ctypes.c_long * 2)()
                u32.GetCursorPos(ctypes.byref(pt))
                rel_x = int(pt[0] - rect[0])
                rel_y = int(pt[1] - rect[1])
                effective_click_through = True if click_through else (not self._is_cursor_in_pill_interactive_zone(rel_x, rel_y))
                if effective_click_through:
                    ex_style |= (WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT)
                else:
                    ex_style = (ex_style | WS_EX_NOACTIVATE | WS_EX_LAYERED) & ~WS_EX_TRANSPARENT
                u32.SetWindowLongW(pill_hwnd, GWL_EXSTYLE, ex_style)
                prev_hwnd = (self.last_external_win_info or {}).get("hwnd")
                if prev_hwnd and not effective_click_through:
                    u32.SetForegroundWindow(prev_hwnd)
            return {"ok": True, "focusable": focusable, "click_through": click_through}
        except Exception as e:
            return {"ok": False, "error": str(e)}

    def get_pill_status_win32(self) -> Dict[str, Any]:
        try:
            import ctypes
            u32 = ctypes.windll.user32
            pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
            rect = (ctypes.c_long * 4)()
            if pill_hwnd:
                u32.GetWindowRect(pill_hwnd, ctypes.byref(rect))
            pt = (ctypes.c_long * 2)()
            u32.GetCursorPos(ctypes.byref(pt))
            return {
                "ok": bool(pill_hwnd),
                "pill_hwnd": pill_hwnd,
                "is_visible": bool(u32.IsWindowVisible(pill_hwnd)) if pill_hwnd else False,
                "is_iconic": bool(u32.IsIconic(pill_hwnd)) if pill_hwnd else False,
                "rect": list(rect) if pill_hwnd else None,
                "ex_style": hex(u32.GetWindowLongW(pill_hwnd, -20) & 0xFFFFFFFF) if pill_hwnd else None,
                "style": hex(u32.GetWindowLongW(pill_hwnd, -16) & 0xFFFFFFFF) if pill_hwnd else None,
                "cursor": list(pt),
                "screen": [u32.GetSystemMetrics(0), u32.GetSystemMetrics(1)],
                "ideal_bounds": self._get_active_monitor_pill_bounds_win32(),
                "hit_rects": self._pill_hit_rects,
                "hit_rects_updated": self._pill_hit_rects_updated,
                "ws_clients": len(self.ws_manager.active_connections),
                "state": self.state,
                "mode": self.current_mode,
            }
        except Exception as e:
            return {"ok": False, "error": str(e)}

    @staticmethod
    def _join_streamed_asr_segments(parts: List[str]) -> str:
        """
        Stitches consecutive Whisper segments from LiveStreamASR without artificial mid-sentence periods
        or boundary word duplicates caused by 40ms chunk overlap.
        """
        import re
        cleaned = [_strip_whisper_hallucinations_and_loops(p.strip()) for p in parts if p and p.strip()]
        cleaned = [p for p in cleaned if p]
        if not cleaned:
            return ""
        if len(cleaned) == 1:
            return cleaned[0]

        cont_re = re.compile(
            r"^(?:de|du|des|d'|pour|avec|sans|dans|sur|sous|vers|chez|par|en|à|au|aux|et|ou|ni|mais|car|donc|alors|soit|"
            r"qui|que|qu'|dont|où|lequel|laquelle|lesquels|lesquelles|afin|comme|si|quand|lorsque|puisque|parce|pendant|depuis|jusqu'|contre|entre|selon|malgré|"
            r"le|la|les|l'|un|une|mon|ton|son|ma|ta|sa|mes|tes|ses|notre|votre|leur|leurs|ce|cet|cette|ces|"
            r"actuel|actuelle|lancer|créé|créée|créer|programme|logiciel|application|"
            r"to|for|with|from|in|on|at|by|of|and|or|but|that|which|who|where|when|while|because|since)\b",
            re.IGNORECASE,
        )
        out = cleaned[0]
        for nxt in cleaned[1:]:
            # Remove 1-word overlap at boundary if identical
            out_words = out.rstrip(" .,!?…").split()
            nxt_words = nxt.split()
            if out_words and nxt_words and out_words[-1].lower() == nxt_words[0].lower().strip(".,!?"):
                nxt = " ".join(nxt_words[1:]).strip()
                if not nxt:
                    continue
            if out.endswith((".", "...")) and (nxt[0].islower() or cont_re.search(nxt)):
                out = out.rstrip(".… ")
                # Lowercase the first word of nxt if it's a continuation preposition/conjunction/determiner
                first_w = nxt.split()[0]
                if cont_re.match(first_w) and len(nxt) > 1:
                    nxt = nxt[0].lower() + nxt[1:]
                out = f"{out} {nxt}"
            else:
                out = f"{out} {nxt}"
        return _strip_whisper_hallucinations_and_loops(out)

    def promote_to_handsfree(self) -> Dict[str, Any]:
        with self._lock:
            self.hotkeys.set_handsfree_state(True)
            if self.state == "listening" and self.current_mode != "command":
                self.current_mode = "hands_free"
                payload = {
                    "type": "mode_promoted",
                    "mode": "hands_free",
                    "app_name": self.target_win_info.get("app_name", "Windows"),
                    "window_title": self.target_win_info.get("window_title", ""),
                    "style_id": self.active_style.get("id", "default"),
                    "style_name": self.active_style.get("name", "Universel"),
                }
                self.ws_manager.broadcast_threadsafe(payload)
                return payload
        return {"status": "promoted"}

    def toggle_handsfree(self) -> Dict[str, Any]:
        with self._lock:
            is_listening = (
                self._sub_dictation_active
                if self._active_conference_id is not None
                else (self.state == "listening")
            )
            if is_listening:
                self.hotkeys.set_handsfree_state(False)
        if is_listening:
            return self.stop_dictation_and_inject()
        return self.start_dictation(mode="hands_free")

    def toggle_command_mode(self) -> Dict[str, Any]:
        with self._lock:
            is_listening = (
                self._sub_dictation_active
                if self._active_conference_id is not None
                else (self.state == "listening")
            )
            if is_listening:
                self.hotkeys.set_handsfree_state(False)
        if is_listening:
            return self.stop_dictation_and_inject()
        res = self.start_dictation(mode="command", force_selection_check=True)
        self.hotkeys.set_handsfree_state(True)
        return res

    def toggle_selection_rewrite_mode(self) -> Dict[str, Any]:
        """
        Shortcut `Alt+:` (customizable via `shortcut_selection_rewrite` in Settings):
        - Highlights/captures the selected text in the active window (`force_selection_check=True`)
        - Starts a hands-free voice instruction (`mode="command"`) to rewrite, format, translate,
          or transform the selection in-place when `Alt+:` (or `RightCtrl`) is pressed again.
        """
        with self._lock:
            is_listening = (
                self._sub_dictation_active
                if self._active_conference_id is not None
                else (self.state == "listening")
            )
            if is_listening:
                self.hotkeys.set_handsfree_state(False)
        if is_listening:
            return self.stop_dictation_and_inject()
        res = self.start_dictation(mode="command", force_selection_check=True)
        self.hotkeys.set_handsfree_state(True)
        return res

    def trigger_quick_rephrase(self, custom_text: Optional[str] = None) -> Dict[str, Any]:
        """
        Shortcut `Alt+;` (customizable via `shortcut_quick_rephrase` in Settings):
        - Instantly rephrases the mouse-selected text in-place with AI (no speech needed).
        - Keeps the newly pasted text selected so pressing `Alt+;` again on the same selection
          cycles to a brand-new formulation (Variante #1 -> #2 -> #3 -> #4 -> #5+).
        """
        t0 = time.perf_counter()
        live_win = get_active_window_info()
        title_low = (live_win.get("window_title") or "").lower()
        if "kaonaspeechpilloverlay" in title_low or "kaonaspeechvisionoverlay" in title_low:
            if self.last_external_win_info.get("hwnd"):
                live_win = dict(self.last_external_win_info)
        else:
            if live_win.get("hwnd"):
                self.last_external_win_info = dict(live_win)

        sel_text = (custom_text or "").strip()
        if not sel_text:
            sel_text = (capture_selected_text_non_destructive(force_ctrl_c_fallback=True) or "").strip()

        # Fallback: if the user pressed Alt+; right after a previous Alt+; and the app lost selection highlight,
        # check if it was within 25 seconds and use original_text
        now_ts = time.time()
        with self._lock:
            qr_state = dict(self._quick_rephrase_state)

        if not sel_text:
            if qr_state.get("original_text") and (now_ts - float(qr_state.get("last_ts") or 0.0)) <= 20.0:
                sel_text = str(qr_state["original_text"])
            else:
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "state_changed",
                        "state": "error",
                        "error": "Sélectionnez d'abord un texte avec la souris avant d'appuyer sur Alt+;",
                    }
                )
                return {"ok": False, "reason": "no_selection"}

        prev_orig = str(qr_state.get("original_text") or "").strip()
        prev_last = str(qr_state.get("last_output") or "").strip()
        prev_list: List[str] = list(qr_state.get("previous_variants") or [])
        all_versions: List[Dict[str, Any]] = list(qr_state.get("all_versions") or [])
        cur_pos = int(qr_state.get("current_pos") or 0)

        is_same_chain = bool(
            sel_text
            and (
                sel_text == prev_last
                or sel_text == prev_orig
                or sel_text in prev_list
                or any(v.get("text") == sel_text for v in all_versions)
            )
        )

        # If the user stepped backward via Alt+Shift+; and now presses Alt+;, step forward in existing history first!
        if is_same_chain and all_versions and cur_pos < len(all_versions) - 1:
            next_pos = cur_pos + 1
            ver_obj = all_versions[next_pos]
            ver_text = str(ver_obj.get("text") or "")
            ver_lbl = str(ver_obj.get("label") or f"Variante #{next_pos}")
            inject_text_at_cursor(
                text=ver_text,
                target_hwnd=live_win.get("hwnd") or qr_state.get("hwnd"),
                is_terminal=bool(live_win.get("is_terminal")),
                is_command_replacement=True,
                reselect_after_paste=True,
            )
            with self._lock:
                self._quick_rephrase_state["current_pos"] = next_pos
                self._quick_rephrase_state["last_output"] = ver_text
                self._quick_rephrase_state["last_ts"] = time.time()
            done_payload = {
                "type": "state_changed",
                "state": "injected",
                "mode": "quick_rephrase",
                "polished_text": ver_text,
                "raw_text": prev_orig,
                "variation_index": next_pos,
                "style_label": ver_lbl,
                "all_versions": all_versions,
                "current_pos": next_pos,
                "asr_latency_ms": 0,
                "llm_latency_ms": 0,
                "total_latency_ms": 1,
            }
            self.ws_manager.broadcast_threadsafe(done_payload)
            return {
                "ok": True,
                "original_text": prev_orig,
                "rephrased_text": ver_text,
                "variation_index": next_pos,
                "style_label": ver_lbl,
                "all_versions": all_versions,
                "current_pos": next_pos,
            }

        if is_same_chain:
            original_text = prev_orig or sel_text
            variation_index = int(qr_state.get("variation_index") or 1) + 1
            previous_variants = prev_list
            if not all_versions:
                all_versions = [{"index": 0, "label": "Original", "short_label": "Original", "text": original_text}]
        else:
            original_text = sel_text
            variation_index = 1
            previous_variants = []
            all_versions = [{"index": 0, "label": "Original", "short_label": "Original", "text": original_text}]

        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        dict_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        profiles = self.db.list_style_profiles()
        style_prof = match_style_profile(live_win, profiles)

        self._ensure_pill_topmost_win32(live_win.get("hwnd"), click_through=True)
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "state_changed",
                "state": "processing",
                "mode": "quick_rephrase",
                "app_name": live_win.get("app_name", "Windows"),
                "style_name": f"Reformulation IA #{variation_index}",
                "variation_index": variation_index,
            }
        )

        rephrased, style_label, prov_used, model_used, llm_ms = self.llm.rephrase_selection(
            original_text=original_text,
            variation_index=variation_index,
            previous_variants=previous_variants,
            settings=settings,
            api_keys=api_keys,
            dictionary_items=dict_items,
            win_info=live_win,
        )

        if rephrased and rephrased.strip():
            inject_text_at_cursor(
                text=rephrased,
                target_hwnd=live_win.get("hwnd"),
                is_terminal=bool(live_win.get("is_terminal")),
                is_command_replacement=True,
                reselect_after_paste=True,
            )

        updated_variants = list(previous_variants)
        if rephrased and rephrased not in updated_variants:
            updated_variants.append(rephrased)

        all_versions.append(
            {
                "index": len(all_versions),
                "label": style_label,
                "short_label": f"#{len(all_versions)}",
                "text": rephrased,
            }
        )
        new_pos = len(all_versions) - 1

        with self._lock:
            self._quick_rephrase_state = {
                "original_text": original_text,
                "last_output": rephrased,
                "all_versions": all_versions,
                "current_pos": new_pos,
                "variation_index": variation_index,
                "previous_variants": updated_variants[-8:],
                "hwnd": int(live_win.get("hwnd") or 0),
                "is_terminal": bool(live_win.get("is_terminal")),
                "last_ts": time.time(),
            }

        total_ms = int((time.perf_counter() - t0) * 1000)
        entry = self.db.add_history_entry(
            {
                "raw_text": f"[Reformulation #{variation_index} — {style_label}] {original_text}",
                "polished_text": rephrased,
                "selected_context": original_text,
                "mode": "quick_rephrase",
                "pipeline_mode": "quick_rephrase",
                "llm_provider": prov_used,
                "llm_model": f"{model_used} • {style_label}",
                "app_name": live_win.get("app_name", "Windows"),
                "app_exe": live_win.get("app_exe", ""),
                "window_title": live_win.get("window_title", ""),
                "style_id": style_prof.get("id", "default"),
                "audio_path": None,
                "duration_sec": 0.0,
                "asr_latency_ms": 0,
                "llm_latency_ms": llm_ms,
                "total_latency_ms": total_ms,
                "watchdog_recoveries": 0,
                "status": "success",
            }
        )

        done_payload = {
            "type": "state_changed",
            "state": "injected",
            "mode": "quick_rephrase",
            "polished_text": rephrased,
            "raw_text": original_text,
            "variation_index": variation_index,
            "style_label": style_label,
            "all_versions": all_versions,
            "current_pos": new_pos,
            "asr_latency_ms": 0,
            "llm_latency_ms": llm_ms,
            "total_latency_ms": total_ms,
            "entry": entry,
        }
        self.ws_manager.broadcast_threadsafe(done_payload)
        self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": entry})
        return {
            "ok": True,
            "original_text": original_text,
            "rephrased_text": rephrased,
            "variation_index": variation_index,
            "style_label": style_label,
            "all_versions": all_versions,
            "current_pos": new_pos,
            "provider": prov_used,
            "model": model_used,
            "latency_ms": total_ms,
        }

    def cycle_previous_quick_rephrase(self) -> Dict[str, Any]:
        """
        Shortcut `Alt+Shift+;` (`shortcut_quick_rephrase_prev`):
        Steps backward in 0 ms through the generated `Alt+;` variations (`#3 -> #2 -> #1 -> Original`)
        and pastes the previous version in-place while keeping it selected!
        """
        with self._lock:
            qr_state = dict(self._quick_rephrase_state)
        all_versions: List[Dict[str, Any]] = list(qr_state.get("all_versions") or [])
        if len(all_versions) < 2:
            return {"ok": False, "reason": "no_previous_versions"}
        cur_pos = int(qr_state.get("current_pos") or 0)
        prev_pos = (cur_pos - 1) if cur_pos > 0 else (len(all_versions) - 1)
        return self.select_quick_rephrase_version(prev_pos)

    def select_quick_rephrase_version(self, version_index: int) -> Dict[str, Any]:
        """
        Selects a specific variation by index (`0` = Original, `1` = Variante #1, etc.)
        from the `Alt+;` history bar on the Floating Pill and replaces the selection in-place in 0 ms.
        """
        with self._lock:
            qr_state = dict(self._quick_rephrase_state)
        all_versions: List[Dict[str, Any]] = list(qr_state.get("all_versions") or [])
        if not all_versions:
            return {"ok": False, "reason": "empty_versions"}
        idx = max(0, min(len(all_versions) - 1, int(version_index)))
        ver_obj = all_versions[idx]
        ver_text = str(ver_obj.get("text") or "")
        ver_lbl = str(ver_obj.get("label") or ("Original" if idx == 0 else f"Variante #{idx}"))
        target_hwnd = int(qr_state.get("hwnd") or self.last_external_win_info.get("hwnd") or 0)
        is_term = bool(qr_state.get("is_terminal"))

        self.set_pill_focusable_win32(False, click_through=True)
        if ver_text:
            inject_text_at_cursor(
                text=ver_text,
                target_hwnd=target_hwnd,
                is_terminal=is_term,
                is_command_replacement=True,
                reselect_after_paste=True,
            )

        with self._lock:
            self._quick_rephrase_state["current_pos"] = idx
            self._quick_rephrase_state["last_output"] = ver_text
            self._quick_rephrase_state["last_ts"] = time.time()

        payload = {
            "type": "state_changed",
            "state": "injected",
            "mode": "quick_rephrase",
            "polished_text": ver_text,
            "raw_text": qr_state.get("original_text", ""),
            "variation_index": idx,
            "style_label": ver_lbl,
            "all_versions": all_versions,
            "current_pos": idx,
            "asr_latency_ms": 0,
            "llm_latency_ms": 0,
            "total_latency_ms": 1,
        }
        self.ws_manager.broadcast_threadsafe(payload)
        return {
            "ok": True,
            "version_index": idx,
            "label": ver_lbl,
            "text": ver_text,
            "all_versions": all_versions,
            "current_pos": idx,
        }

    # ------------------------------------------------------------------
    # Multi-Block Context Basket (`Alt+Shift+!`) — Feature #5
    # ------------------------------------------------------------------
    def add_to_context_basket(
        self,
        custom_text: Optional[str] = None,
        label: Optional[str] = None,
        kind: str = "selection",
    ) -> Dict[str, Any]:
        """
        Shortcut `Alt+Shift+!` (`shortcut_context_basket`):
        Captures the currently highlighted text/code/log on screen (or Vision-Aware OCR if active)
        and appends it as a numbered block in `self.context_basket` for Prompt Architect.
        """
        import uuid

        live_win = get_active_window_info()
        title_low = (live_win.get("window_title") or "").lower()
        if "kaonaspeechpilloverlay" in title_low or "kaonaspeechvisionoverlay" in title_low:
            if self.last_external_win_info.get("hwnd"):
                live_win = dict(self.last_external_win_info)

        content = (custom_text or "").strip()
        eff_kind = kind
        if not content:
            if self.vision_aware_active:
                try:
                    v_cap = capture_screen_rectangle(
                        x=int(self.vision_aware_bounds.get("x", 360)),
                        y=int(self.vision_aware_bounds.get("y", 220)),
                        width=int(self.vision_aware_bounds.get("width", 540)),
                        height=int(self.vision_aware_bounds.get("height", 340)),
                        scale_factor=float(self.vision_aware_bounds.get("scale_factor", 1.0)),
                        save_dir=VISION_CAPTURES_DIR,
                        run_ocr=True,
                    )
                    content = (v_cap.get("ocr_text") or "").strip()
                    eff_kind = "vision_ocr"
                except Exception:
                    content = ""
            if not content:
                content = (capture_selected_text_non_destructive(force_ctrl_c_fallback=True) or "").strip()
                eff_kind = "selection"

        if not content:
            return {"ok": False, "reason": "empty_selection", "items": list(self.context_basket)}

        app_name = live_win.get("app_name") or "Windows"
        win_title = live_win.get("window_title") or ""
        with self._lock:
            idx = len(self.context_basket) + 1
            first_line = content.splitlines()[0].strip()[:48]
            item_obj = {
                "id": f"ctx_{uuid.uuid4().hex[:8]}",
                "index": idx,
                "label": (label or "").strip() or first_line or f"Bloc #{idx}",
                "content": content,
                "kind": eff_kind,
                "app_name": app_name,
                "window_title": win_title,
                "created_at": time.strftime("%H:%M:%S"),
            }
            self.context_basket.append(item_obj)
            snap = list(self.context_basket)

        self.ws_manager.broadcast_threadsafe(
            {
                "type": "context_basket_updated",
                "items": snap,
                "added": item_obj,
            }
        )
        return {"ok": True, "item": item_obj, "items": snap}

    def remove_from_context_basket(self, item_id: str) -> Dict[str, Any]:
        with self._lock:
            self.context_basket = [it for it in self.context_basket if it.get("id") != item_id]
            for i, it in enumerate(self.context_basket, 1):
                it["index"] = i
            snap = list(self.context_basket)
        self.ws_manager.broadcast_threadsafe({"type": "context_basket_updated", "items": snap})
        return {"ok": True, "items": snap}

    def clear_context_basket(self) -> Dict[str, Any]:
        with self._lock:
            self.context_basket = []
        self.ws_manager.broadcast_threadsafe({"type": "context_basket_updated", "items": []})
        return {"ok": True, "items": []}

    # ------------------------------------------------------------------
    # Smart Email Reply (`Alt+M` / Sidebar Email Reply Studio) — Feature #6
    # ------------------------------------------------------------------
    def capture_selected_email(self, custom_email_text: Optional[str] = None) -> Dict[str, Any]:
        """
        Captures the currently highlighted email in a webmail browser tab (Gmail, Outlook Web, ProtonMail)
        or desktop mail app (Outlook, Thunderbird, Mail, Spark), extracts sender/subject/language metadata,
        and prepares an instant AI reply draft.
        """
        live_win = get_active_window_info()
        title_low = (live_win.get("window_title") or "").lower()
        if (
            "kaonaspeechpilloverlay" in title_low
            or "kaonaspeechvisionoverlay" in title_low
            or "kaona speech" in title_low
        ):
            if self.last_external_win_info.get("hwnd"):
                live_win = dict(self.last_external_win_info)
        else:
            if live_win.get("hwnd"):
                self.last_external_win_info = dict(live_win)

        email_text = (custom_email_text or "").strip()
        if not email_text:
            try:
                email_text = (
                    capture_selected_text_non_destructive(
                        force_ctrl_c_fallback=True,
                        target_hwnd=live_win.get("hwnd"),
                    )
                    or ""
                ).strip()
            except Exception:
                email_text = ""

        # Fallback for Spark Mail / Outlook / Webmail when an email is selected in the list
        # without highlighting text inside the email body: read via OCR on the active window!
        if len(email_text) < 15 and (live_win.get("hwnd") or live_win.get("bounds")):
            try:
                wx, wy, ww, wh = 0, 0, 0, 0
                win_bounds = live_win.get("bounds")
                if isinstance(win_bounds, dict) and win_bounds.get("width") and win_bounds.get("height"):
                    wx = max(0, int(win_bounds.get("x") or 0))
                    wy = max(0, int(win_bounds.get("y") or 0))
                    ww = max(320, int(win_bounds.get("width") or 0))
                    wh = max(240, int(win_bounds.get("height") or 0))
                elif sys.platform == "win32" and live_win.get("hwnd"):
                    import ctypes
                    u32 = ctypes.windll.user32
                    wrect = (ctypes.c_long * 4)()
                    if u32.GetWindowRect(int(live_win["hwnd"]), ctypes.byref(wrect)):
                        wx = max(0, int(wrect[0]))
                        wy = max(0, int(wrect[1]))
                        ww = max(320, int(wrect[2] - wrect[0]))
                        wh = max(240, int(wrect[3] - wrect[1]))
                if ww >= 320 and wh >= 240:
                    ocr_cap = capture_screen_rectangle(
                        x=wx,
                        y=wy,
                        width=ww,
                        height=wh,
                        scale_factor=1.0,
                        save_dir=VISION_CAPTURES_DIR,
                        run_ocr=True,
                    )
                    ocr_txt = (ocr_cap.get("ocr_text") or "").strip()
                    if len(ocr_txt) >= 15:
                        email_text = ocr_txt
            except Exception:
                pass

        meta = parse_email_metadata(email_text, live_win)
        captured = {
            "email_text": email_text,
            "sender_name": meta["sender_name"],
            "sender_email": meta["sender_email"],
            "subject": meta["subject"],
            "mail_app": meta["mail_app"],
            "window_title": meta["window_title"],
            "detected_lang": meta["detected_lang"],
            "target_hwnd": int(live_win.get("hwnd") or 0),
            "captured_at": time.strftime("%H:%M:%S"),
        }
        with self._lock:
            self.last_captured_email = captured

        self.ws_manager.broadcast_threadsafe(
            {
                "type": "email_reply_captured",
                "captured": captured,
            }
        )
        return captured

    def trigger_email_reply_shortcut(self) -> Dict[str, Any]:
        """
        Shortcut `Alt+M` (`shortcut_email_reply`):
        - If currently dictating in `email_reply` mode: stops dictation, generates the tailored email reply,
          and displays/pastes it.
        - Otherwise: captures the selected/open email from Spark Mail, Outlook, or Webmail (via selection or
          automatic window OCR fallback), immediately generates a smart reply draft displayed on the Floating Pill
          with 1-click Tone & Quick Intention buttons, AND starts `email_reply` dictation if the user wants to
          speak custom instructions!
        """
        with self._lock:
            is_listening = (
                self._sub_dictation_active
                if self._active_conference_id is not None
                else (self.state == "listening")
            )
            if is_listening:
                self.hotkeys.set_handsfree_state(False)
        if is_listening:
            return self.stop_dictation_and_inject()

        captured = self.capture_selected_email()
        res = self.start_dictation(mode="email_reply", force_selection_check=False)
        with self._lock:
            self.selected_context = captured.get("email_text") or ""
        self.hotkeys.set_handsfree_state(True)

        # Immediately generate and display the initial smart reply card on the Floating Pill!
        def _auto_gen_initial_reply() -> None:
            try:
                self.generate_email_reply_action(
                    email_text=captured.get("email_text") or "",
                    user_instructions="",
                    tone="professional",
                    reply_intent="auto",
                    sender_name=captured.get("sender_name") or "",
                    subject=captured.get("subject") or "",
                    auto_paste=False,
                )
            except Exception:
                pass

        threading.Thread(target=_auto_gen_initial_reply, daemon=True, name="AltMEmailAutoDraft").start()
        return {**res, "captured_email": captured}

    def get_available_email_reply_models(self) -> List[Dict[str, Any]]:
        """
        Returns the list of selectable AI models for `Rédiger une réponse` based on the API keys
        configured by the user in Settings (`/api/keys`) + Local GPU Ollama.
        """
        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        default_prov = (settings.get("llm_provider") or "gemini").lower()
        ollama_ok = bool(self.llm.get_ollama_status().get("available"))
        ollama_mod = settings.get("ollama_model") or DEFAULT_OLLAMA_MODEL

        has_gemini = bool((api_keys.get("GEMINI_API_KEY") or "").strip())
        has_deepseek = bool((api_keys.get("DEEPSEEK_API_KEY") or "").strip())
        has_claude = bool((api_keys.get("ANTHROPIC_API_KEY") or "").strip())
        has_xai = bool((api_keys.get("XAI_API_KEY") or "").strip())
        has_openai = bool((api_keys.get("OPENAI_API_KEY") or "").strip())

        catalog = [
            {
                "id": "gemini:gemini-3.5-flash",
                "provider": "gemini",
                "model": "gemini-3.5-flash",
                "label": "Gemini 3.5 Flash (Google AI)",
                "key_name": "GEMINI_API_KEY",
                "configured": has_gemini,
                "is_default": default_prov == "gemini",
            },
            {
                "id": "gemini:gemini-3-flash-preview",
                "provider": "gemini",
                "model": "gemini-3-flash-preview",
                "label": "Gemini 3 Flash (Google AI)",
                "key_name": "GEMINI_API_KEY",
                "configured": has_gemini,
                "is_default": False,
            },
            {
                "id": "gemini:gemini-3.5-flash-lite",
                "provider": "gemini",
                "model": "gemini-3.5-flash-lite",
                "label": "Gemini 3.5 Flash Lite (Google AI)",
                "key_name": "GEMINI_API_KEY",
                "configured": has_gemini,
                "is_default": False,
            },
            {
                "id": "deepseek:deepseek-chat",
                "provider": "deepseek",
                "model": "deepseek-chat",
                "label": "DeepSeek V3 (DeepSeek API)",
                "key_name": "DEEPSEEK_API_KEY",
                "configured": has_deepseek,
                "is_default": default_prov == "deepseek",
            },
            {
                "id": "claude:claude-3-5-sonnet-latest",
                "provider": "claude",
                "model": "claude-3-5-sonnet-latest",
                "label": "Claude 3.5 Sonnet (Anthropic)",
                "key_name": "ANTHROPIC_API_KEY",
                "configured": has_claude,
                "is_default": False,
            },
            {
                "id": "claude:claude-3-5-haiku-latest",
                "provider": "claude",
                "model": "claude-3-5-haiku-latest",
                "label": "Claude 3.5 Haiku (Anthropic)",
                "key_name": "ANTHROPIC_API_KEY",
                "configured": has_claude,
                "is_default": default_prov == "claude",
            },
            {
                "id": "xai:grok-3-mini-fast",
                "provider": "xai",
                "model": "grok-3-mini-fast",
                "label": "Grok 3 Mini Fast (xAI)",
                "key_name": "XAI_API_KEY",
                "configured": has_xai,
                "is_default": default_prov == "xai",
            },
            {
                "id": "openai:gpt-4o-mini",
                "provider": "openai",
                "model": "gpt-4o-mini",
                "label": "GPT-4o Mini (OpenAI)",
                "key_name": "OPENAI_API_KEY",
                "configured": has_openai,
                "is_default": default_prov == "openai",
            },
            {
                "id": "openai:gpt-4o",
                "provider": "openai",
                "model": "gpt-4o",
                "label": "GPT-4o (OpenAI)",
                "key_name": "OPENAI_API_KEY",
                "configured": has_openai,
                "is_default": False,
            },
            {
                "id": f"ollama:{ollama_mod}",
                "provider": "ollama",
                "model": ollama_mod,
                "label": f"Ollama Local GPU ({ollama_mod})",
                "key_name": "LOCAL_GPU",
                "configured": ollama_ok,
                "is_default": default_prov == "ollama",
            },
        ]
        # Sort so configured models come first
        catalog.sort(key=lambda m: (not m["configured"], not m["is_default"]))
        return catalog

    def generate_email_reply_action(
        self,
        email_text: str,
        user_instructions: str = "",
        tone: str = "professional",
        reply_intent: str = "auto",
        sender_name: str = "",
        subject: str = "",
        auto_paste: bool = False,
        preferred_provider: Optional[str] = None,
        preferred_model: Optional[str] = None,
    ) -> Dict[str, Any]:
        import uuid

        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        dict_items = self.db.list_dictionary()
        win_info = dict(self.last_external_win_info or get_active_window_info())

        src_email = (email_text or "").strip()
        if not src_email and self.last_captured_email:
            src_email = (self.last_captured_email.get("email_text") or "").strip()
        if not src_email:
            src_email = (capture_selected_text_non_destructive(force_ctrl_c_fallback=True) or "").strip()

        res = self.llm.generate_email_reply(
            email_text=src_email or "(Message ouvert dans la messagerie)",
            user_instructions=user_instructions,
            tone=tone,
            reply_intent=reply_intent,
            sender_name=sender_name,
            subject=subject,
            settings=settings,
            api_keys=api_keys,
            dictionary_items=dict_items,
            win_info=win_info,
            preferred_provider=preferred_provider,
            preferred_model=preferred_model,
        )
        reply_body = res.get("reply_body") or ""
        if reply_body:
            set_clipboard_unicode(reply_body)
            if auto_paste:
                target_hwnd = (
                    (self.last_captured_email or {}).get("target_hwnd")
                    or win_info.get("hwnd")
                )
                inject_text_at_cursor(
                    text=reply_body,
                    target_hwnd=target_hwnd,
                    is_terminal=False,
                )

        avail_models = self.get_available_email_reply_models()
        record = {
            "id": f"em_{uuid.uuid4().hex[:8]}",
            "created_at": time.strftime("%H:%M:%S"),
            "email_text": src_email,
            "user_instructions": user_instructions,
            "tone": tone,
            "reply_intent": reply_intent,
            "preferred_provider": preferred_provider,
            "preferred_model": preferred_model,
            "available_models": avail_models,
            **res,
        }
        with self._lock:
            self.email_reply_history.insert(0, record)
            self.email_reply_history = self.email_reply_history[:20]

        self.ws_manager.broadcast_threadsafe(
            {
                "type": "email_reply_generated",
                "result": record,
            }
        )
        return record

    def paste_email_reply(self, reply_text: str) -> Dict[str, Any]:
        txt = (reply_text or "").strip()
        if not txt:
            return {"ok": False, "reason": "empty"}
        target_hwnd = (
            (self.last_captured_email or {}).get("target_hwnd")
            or self.last_external_win_info.get("hwnd")
        )
        self.set_pill_focusable_win32(False, click_through=True)
        inject_text_at_cursor(
            text=txt,
            target_hwnd=target_hwnd,
            is_terminal=False,
        )
        return {"ok": True, "target_hwnd": target_hwnd}

    def toggle_prompt_architect_mode(self) -> Dict[str, Any]:
        with self._lock:
            is_listening = (
                self._sub_dictation_active
                if self._active_conference_id is not None
                else (self.state == "listening")
            )
            if is_listening:
                self.hotkeys.set_handsfree_state(False)
        if is_listening:
            return self.stop_dictation_and_inject()
        return self.start_dictation(mode="prompt_architect")

    def toggle_vision_aware_zone(self) -> Dict[str, Any]:
        """
        Shortcut `Alt+!`:
        - If a dictation is already in progress, toggles the interactive Vision-Aware selection rectangle ON/OFF.
        - If idle, starts a hands-free dictation AND activates the Vision-Aware selection rectangle.
        When the dictation finishes, Kaona captures the selected rectangle (PNG + native WinRT OCR + Vision LLM),
        runs Prompt Architect with that rectangle, and injects the structured prompt directly at the cursor.
        """
        need_start_dictation = False
        with self._lock:
            is_listening = (
                self._sub_dictation_active
                if self._active_conference_id is not None
                else (self.state == "listening")
            )
            if not is_listening:
                need_start_dictation = True
                self.vision_aware_active = True
            else:
                self.vision_aware_active = not self.vision_aware_active
            active_now = self.vision_aware_active
            bounds_now = dict(self.vision_aware_bounds)

        if need_start_dictation:
            self.start_dictation(mode="hands_free")
            self.hotkeys.set_handsfree_state(True)

        payload = {
            "type": "vision_aware_toggled",
            "active": active_now,
            "bounds": bounds_now,
        }
        self.ws_manager.broadcast_threadsafe(payload)
        return payload

    def update_vision_aware_bounds(self, bounds: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            for k in ("x", "y", "width", "height"):
                if k in bounds and bounds[k] is not None:
                    self.vision_aware_bounds[k] = int(round(float(bounds[k])))
            if "scale_factor" in bounds and bounds["scale_factor"] is not None:
                self.vision_aware_bounds["scale_factor"] = float(bounds["scale_factor"])
            snap = dict(self.vision_aware_bounds)
            is_active = self.vision_aware_active
        return {"ok": True, "active": is_active, "bounds": snap}

    def cancel_dictation(self) -> Dict[str, Any]:
        self.audio_ducker.unduck_async()
        with self._lock:
            if self.vision_aware_active:
                self.vision_aware_active = False
                self.ws_manager.broadcast_threadsafe(
                    {"type": "vision_aware_toggled", "active": False, "bounds": dict(self.vision_aware_bounds)}
                )
            in_conf = self._active_conference_id is not None
            is_sub = self._sub_dictation_active
            if in_conf and not is_sub:
                # Never cancel or stop an active conference on Escape / Shift+Escape!
                return {"status": "conference_continues", "conference_id": self._active_conference_id}

            if in_conf and is_sub:
                self._sub_dictation_active = False
                sub_start = self._sub_dictation_start_chunk
                self.current_mode = "conference"
                self.state = "listening"
                self.hotkeys.set_handsfree_state(False)
                win_info = dict(self.target_win_info or self.last_external_win_info)
                conf_id = self._active_conference_id
                conf_title = self._conf_title
                conf_parts = list(self._conf_participants)
            else:
                sub_start = 0
                conf_id = None
                conf_title = ""
                conf_parts = []
                self._abort_live_preview.set()
                self._active_sv_stream = None
                audio_rel_path, duration_sec = self.recorder.cancel_recording()
                partial_text = " ".join(self._streamed_segments).strip()
                self._streamed_segments = []
                self._streamed_low_conf = []
                win_info = dict(self.target_win_info or self.last_external_win_info)
                self.state = "idle"
                self.hotkeys.set_handsfree_state(False)

        if in_conf and is_sub:
            _, audio_rel_path, duration_sec = self.recorder.extract_sub_dictation_audio(sub_start)
            partial_text = ""
        else:
            # Erase any live-typed preview from the active editor and restore pre-dictation clipboard on Shift+Escape
            self._rollback_live_typed_text(restore_clip=True)

        rec_entry = None
        if audio_rel_path and duration_sec >= 0.5:
            try:
                rec_entry = self.db.add_recoverable_dictation(
                    audio_path=audio_rel_path,
                    duration_sec=duration_sec,
                    reason="Fermée (Shift+Échap — conservée dans l'historique)",
                    app_name=win_info.get("app_name", "Windows"),
                    window_title=win_info.get("window_title", ""),
                    partial_text=partial_text,
                )
            except Exception:
                pass

            # Transcribe & save into History in background so Shift+Escape NEVER loses or erases the dictation text!
            def _save_dismissed_to_history(rel_p: str, dur_s: float, w_info: Dict[str, Any], r_entry: Optional[Dict[str, Any]]) -> None:
                try:
                    wav_f = DATA_DIR / rel_p
                    if not wav_f.exists():
                        return
                    audio_f32 = load_audio_16k_any(wav_f)
                    st_cfg = self.db.get_settings()
                    d_items = self.db.list_dictionary()
                    snips = self.db.list_snippets()
                    raw_t, asr_ms = self.whisper.transcribe(
                        audio_16k=audio_f32,
                        dictionary_items=d_items,
                        language=st_cfg.get("whisper_language", "fr+en"),
                        whispering_mode=bool(st_cfg.get("whispering_mode", False)),
                    )
                    if raw_t and raw_t.strip():
                        pol_t, _ = apply_deterministic_rules(raw_t.strip(), d_items, snips)
                        hist_entry = self.db.add_history_entry(
                            {
                                "raw_text": raw_t.strip(),
                                "polished_text": pol_t or raw_t.strip(),
                                "selected_context": None,
                                "mode": "dictation",
                                "pipeline_mode": st_cfg.get("pipeline_mode", "hybrid_turbo"),
                                "llm_provider": "local",
                                "llm_model": "Shift+Échap (Conservée sans coller)",
                                "app_name": w_info.get("app_name", "Windows"),
                                "app_exe": w_info.get("app_exe", ""),
                                "window_title": w_info.get("window_title", ""),
                                "style_id": "default",
                                "audio_path": rel_p,
                                "duration_sec": dur_s,
                                "asr_latency_ms": asr_ms,
                                "llm_latency_ms": 0,
                                "total_latency_ms": asr_ms,
                                "watchdog_recoveries": 0,
                                "status": "saved_dismissed",
                            }
                        )
                        if r_entry and r_entry.get("id"):
                            self.db.delete_recoverable_dictation(r_entry["id"])
                        self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": hist_entry})
                except Exception:
                    pass

            threading.Thread(
                target=_save_dismissed_to_history,
                args=(audio_rel_path, duration_sec, win_info, rec_entry),
                daemon=True,
            ).start()

        if in_conf and is_sub:
            payload = {
                "type": "state_changed",
                "state": "listening",
                "mode": "conference",
                "app_name": conf_title,
                "window_title": f"Participants : {', '.join(conf_parts)}",
                "style_id": "conference",
                "style_name": "Mode Conférence",
                "conference_id": conf_id,
            }
            self.ws_manager.broadcast_threadsafe(payload)
            return payload

        payload = {"type": "state_changed", "state": "cancelled", "recoverable": rec_entry}
        self.ws_manager.broadcast_threadsafe(payload)
        if rec_entry:
            self.ws_manager.broadcast_threadsafe({"type": "recoverable_updated", "recoverable": rec_entry})
        return payload

    def stop_dictation_and_inject(self) -> Dict[str, Any]:
        with self._lock:
            if self.state != "listening":
                return {"status": "not_listening"}
            was_vision_aware = self.vision_aware_active
            vision_bounds_snapshot = dict(self.vision_aware_bounds)
            if self.vision_aware_active:
                self.vision_aware_active = False
            in_conf = self._active_conference_id is not None
            is_sub_dict = self._sub_dictation_active
            if in_conf and not is_sub_dict:
                should_stop_conf = True
                sub_start_chunk = 0
                conf_id_snapshot = self._active_conference_id
                conf_title_snapshot = self._conf_title
                conf_parts_snapshot = list(self._conf_participants)
            else:
                should_stop_conf = False
                if in_conf and is_sub_dict:
                    self._sub_dictation_active = False
                    sub_start_chunk = self._sub_dictation_start_chunk
                    conf_id_snapshot = self._active_conference_id
                    conf_title_snapshot = self._conf_title
                    conf_parts_snapshot = list(self._conf_participants)
                else:
                    sub_start_chunk = 0
                    conf_id_snapshot = None
                    conf_title_snapshot = ""
                    conf_parts_snapshot = []
                    self.state = "processing"
                self._abort_live_preview.set()
                active_sv = self._active_sv_stream
                self._active_sv_stream = None
                self.hotkeys.set_handsfree_state(False)
                mode_used = self.current_mode
                win_info = dict(self.target_win_info)
                style_prof = dict(self.active_style)
                sel_ctx = self.selected_context
                before_ctx = self.cursor_before_text
                after_ctx = self.cursor_after_text
                ax_ctx = list(self.current_ax_context)

        if was_vision_aware:
            self.ws_manager.broadcast_threadsafe(
                {"type": "vision_aware_toggled", "active": False, "bounds": vision_bounds_snapshot}
            )

        if should_stop_conf:
            return self.stop_conference()

        # Always refresh target window from the live foreground window at the moment dictation ends
        # (in case the user clicked into a text input box during dictation or right as it started)
        live_win = get_active_window_info()
        live_t_low = (live_win.get("window_title") or "").lower()
        if (
            live_win.get("hwnd")
            and "kaonaspeechpilloverlay" not in live_t_low
            and "kaonaspeechvisionoverlay" not in live_t_low
        ):
            win_info = live_win
            self.last_external_win_info = dict(live_win)
        elif (
            not win_info.get("hwnd")
            or "kaonaspeechpilloverlay" in (win_info.get("window_title") or "").lower()
            or "kaonaspeechvisionoverlay" in (win_info.get("window_title") or "").lower()
        ):
            if self.last_external_win_info.get("hwnd"):
                win_info = dict(self.last_external_win_info)

        # Always re-match style_prof from the latest SQLite style_profiles against win_info
        # so any recent edit in "Styles & Tons par App" (Personnaliser -> Enregistrer) takes effect immediately!
        try:
            latest_profiles = self.db.list_style_profiles()
            style_prof = match_style_profile(win_info, latest_profiles)
            with self._lock:
                self.active_style = dict(style_prof)
        except Exception:
            pass

        self._ensure_pill_topmost_win32(win_info.get("hwnd"))
        try:
            cur_st = self.db.get_settings()
        except Exception:
            cur_st = {}
        label_mode = str(
            cur_st.get("pill_target_label_mode")
            or ("app_name" if cur_st.get("pill_show_app_name", True) else "hidden")
        )
        raw_style_label = "Vision-Aware Architect" if was_vision_aware else style_prof.get("name", "Universel")
        effective_pill_label = (
            raw_style_label
            if (was_vision_aware or label_mode == "style_name")
            else ("" if label_mode == "hidden" else win_info.get("app_name", "Windows"))
        )
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "state_changed",
                "state": "processing",
                "mode": "vision_architect" if was_vision_aware else mode_used,
                "app_name": win_info.get("app_name", "Windows"),
                "style_name": effective_pill_label,
                "raw_style_name": raw_style_label,
                "sub_dictation_in_conference": bool(in_conf and is_sub_dict),
            }
        )

        # Capture the Vision-Aware rectangle immediately after hiding the selection overlay
        vision_capture_result: Optional[Dict[str, Any]] = None
        if was_vision_aware:
            time.sleep(0.055)
            try:
                vision_capture_result = capture_screen_rectangle(
                    x=int(vision_bounds_snapshot.get("x", 360)),
                    y=int(vision_bounds_snapshot.get("y", 220)),
                    width=int(vision_bounds_snapshot.get("width", 540)),
                    height=int(vision_bounds_snapshot.get("height", 340)),
                    scale_factor=float(vision_bounds_snapshot.get("scale_factor", 1.0)),
                    save_dir=VISION_CAPTURES_DIR,
                    run_ocr=True,
                )
            except Exception:
                vision_capture_result = None

        t_start = time.perf_counter()
        settings = self.db.get_settings()
        is_multimodal_audio = settings.get("pipeline_mode") == "multimodal_audio"
        if in_conf and is_sub_dict:
            audio_16k, audio_rel_path, duration_sec = self.recorder.extract_sub_dictation_audio(sub_start_chunk)
            watchdog_recoveries = 0
        else:
            audio_16k, audio_rel_path, duration_sec, watchdog_recoveries = self.recorder.stop_recording(
                defer_wav_write=(not is_multimodal_audio),
                fast_tail_only=(not is_multimodal_audio and bool(self._streamed_segments)),
            )
        self.audio_ducker.unduck_async()

        # Ignore ultra-short accidental key taps (< 0.22s or silent), EXCEPT in email_reply mode where
        # pressing Alt+M twice generates an automatic contextual reply without needing voice instructions!
        if (audio_16k.size < 2800 or duration_sec < 0.22) and mode_used != "email_reply":
            self._rollback_live_typed_text(restore_clip=True)
            with self._lock:
                if self._active_conference_id is not None:
                    self.state = "listening"
                    self.current_mode = "conference"
                else:
                    self.state = "idle"
            if self._active_conference_id is not None:
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "state_changed",
                        "state": "listening",
                        "mode": "conference",
                        "app_name": conf_title_snapshot,
                        "window_title": f"Participants : {', '.join(conf_parts_snapshot)}",
                        "style_id": "conference",
                        "style_name": "Mode Conférence",
                        "conference_id": conf_id_snapshot,
                    }
                )
            else:
                self.ws_manager.broadcast_threadsafe({"type": "state_changed", "state": "idle"})
            return {"status": "too_short"}

        # Register a crash-safe recovery entry BEFORE running Whisper/LLM so if the app restarts
        # or fails during transcription, the dictation audio is immediately recoverable!
        # (Skip pure digital-silence recordings where peak < 0.003 so dead silent files never clog recovery.)
        audio_peak = float(np.max(np.abs(audio_16k))) if audio_16k.size > 0 else 0.0
        pending_rec: Optional[Dict[str, Any]] = None
        if audio_rel_path and duration_sec >= 0.8 and audio_peak >= 0.003:
            try:
                pending_rec = self.db.add_recoverable_dictation(
                    audio_path=audio_rel_path,
                    duration_sec=duration_sec,
                    reason="Interrompue pendant la transcription IA",
                    app_name=win_info.get("app_name", "Windows"),
                    window_title=win_info.get("window_title", ""),
                )
            except Exception:
                pending_rec = None
        if pending_rec:
            self.recovery.start(pending_rec["id"])

        api_keys = self.db.get_api_keys()
        dict_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        style_lang_override = str((style_prof or {}).get("language") or "default").strip()
        if style_lang_override and style_lang_override != "default" and bool(settings.get("style_detection_enabled", True)):
            settings = {**settings, "whisper_language": style_lang_override}
        vc_cfg = settings.get("voice_commands_config") if isinstance(settings.get("voice_commands_config"), dict) else {}
        whispering_enabled = bool(settings.get("whispering_mode", False))

        try:
            # Optional Neural Studio Voice Filter (GTCRN 16kHz ONNX, 0 MB VRAM, skips if NVIDIA Broadcast active)
            # Uses stateful incremental `StudioVoiceLiveStream` (< 8 ms tail flush at key-up instead of 4–8s!)
            sv_enhanced_ok = False
            was_fast_tail = bool(getattr(self.recorder, "_last_stop_was_fast_tail", False))
            if bool(settings.get("studio_voice_enabled", False)) and audio_16k.size >= 1600:
                try:
                    mic_name = (getattr(self.recorder, "_active_device", None) or {}).get("name")
                    if was_fast_tail:
                        # Long streamed dictation (> 15 s): only enhance the unstreamed tail synchronously (< 15 ms);
                        # full archival WAV is written in background by DeferredFullWavSave!
                        prev_tail = self.recorder.get_last_tail_16k()
                        if prev_tail is not None and prev_tail.size >= 1600:
                            enh_tail, _ = self.studio_voice.enhance_16k(
                                prev_tail,
                                strength=float(settings.get("studio_voice_strength", 0.85)),
                                active_mic_name=mic_name,
                            )
                            self.recorder._last_tail_16k = enh_tail
                    else:
                        if active_sv is not None and not (in_conf and is_sub_dict):
                            lin_full = getattr(self.recorder, "_last_linear_16k", None)
                            if lin_full is not None and lin_full.size >= 1600:
                                already_fed = int(getattr(active_sv, "_total_fed", 0))
                                rem_lin = lin_full[already_fed:] if already_fed < lin_full.size else None
                                enh_lin = active_sv.finalize(rem_lin)
                                if enh_lin.size >= 1600:
                                    audio_16k = self.recorder.normalize_16k(enh_lin)
                                    prev_tail = self.recorder.get_last_tail_16k()
                                    if prev_tail is not None and 0 < prev_tail.size <= enh_lin.size:
                                        self.recorder._last_tail_16k = self.recorder.normalize_16k(
                                            enh_lin[-prev_tail.size :]
                                        )
                                    sv_enhanced_ok = True
                        if not sv_enhanced_ok:
                            audio_16k, _ = self.studio_voice.enhance_16k(
                                audio_16k,
                                strength=float(settings.get("studio_voice_strength", 0.85)),
                                active_mic_name=mic_name,
                            )
                            sv_enhanced_ok = True

                        if sv_enhanced_ok and audio_rel_path:
                            wav_p = DATA_DIR / audio_rel_path
                            if is_multimodal_audio:
                                self.recorder.write_wav_16k(wav_p, audio_16k)
                            else:
                                enh_copy = audio_16k.copy()

                                def _bg_write_enh_wav(p_out: Path, buf_out: np.ndarray) -> None:
                                    time.sleep(0.08)
                                    try:
                                        if p_out.suffix.lower() == ".wav":
                                            self.recorder.write_wav_16k(p_out, buf_out)
                                    except Exception:
                                        pass

                                threading.Thread(
                                    target=_bg_write_enh_wav,
                                    args=(wav_p, enh_copy),
                                    daemon=True,
                                    name="StudioVoiceWavFlush",
                                ).start()
                except Exception:
                    pass

            # Step 0: Acoustic Prosody & Terminal Pitch (F0) Intonation Analysis (< 1.5 ms)
            prosody_info = analyze_terminal_intonation(audio_16k) if audio_16k.size >= 1600 else {"intonation": "neutral"}
            prosody_intonation = prosody_info.get("intonation", "neutral")

            # Step 1: Local GPU/CPU Whisper ASR
            got_stream_lock = self._streaming_asr_lock.acquire(timeout=2.5)
            try:
                pre_parts = list(self._streamed_segments) if got_stream_lock else []
                pre_low_conf = list(self._streamed_low_conf) if got_stream_lock else []
                self._streamed_segments = []
                self._streamed_low_conf = []

                if audio_16k.size < 2800 or duration_sec < 0.22:
                    raw_text = ""
                    asr_latency_ms = 0
                    low_conf_words = []
                elif duration_sec <= 15.0 or not pre_parts:
                    # Always transcribe the complete, valley-sliced audio_16k buffer locally
                    # so Whisper has 100% full-sentence acoustic context and never drops any window!
                    raw_text, asr_latency_ms = self.whisper.transcribe(
                        audio_16k=audio_16k,
                        dictionary_items=dict_items,
                        language=settings.get("whisper_language", "fr+en"),
                        ax_context=ax_ctx,
                        whispering_mode=whispering_enabled,
                    )
                    low_conf_words = list(self.whisper.last_low_conf_words)
                    # Anti-truncation double safety net: if incremental streaming (`pre_parts`) captured
                    # significantly more words than `raw_text`, append `tail_16k` to `pre_parts` and keep the fuller text!
                    if pre_parts:
                        joined_pre_check = self._join_streamed_asr_segments(pre_parts)
                        if not raw_text.strip() or len(raw_text.split()) < len(joined_pre_check.split()) - 2:
                            tail_16k = self.recorder.get_last_tail_16k()
                            if tail_16k is not None and tail_16k.size >= 3200:
                                tail_text, tail_ms = self.whisper.transcribe(
                                    audio_16k=tail_16k,
                                    dictionary_items=dict_items,
                                    language=settings.get("whisper_language", "fr+en"),
                                    ax_context=ax_ctx,
                                    whispering_mode=whispering_enabled,
                                )
                                if tail_text and tail_text.strip():
                                    pre_parts.append(tail_text.strip())
                                asr_latency_ms += tail_ms
                            streamed_candidate = self._join_streamed_asr_segments(pre_parts)
                            if len(streamed_candidate.split()) > len(raw_text.split()):
                                raw_text = streamed_candidate
                else:
                    tail_16k = self.recorder.get_last_tail_16k()
                    if tail_16k is not None and tail_16k.size >= 3200:
                        tail_text, asr_latency_ms = self.whisper.transcribe(
                            audio_16k=tail_16k,
                            dictionary_items=dict_items,
                            language=settings.get("whisper_language", "fr+en"),
                            ax_context=ax_ctx,
                            whispering_mode=whispering_enabled,
                        )
                        if tail_text and tail_text.strip():
                            pre_parts.append(tail_text.strip())
                        low_conf_words = pre_low_conf + list(self.whisper.last_low_conf_words)
                    else:
                        asr_latency_ms = 5
                        low_conf_words = pre_low_conf
                    raw_text = self._join_streamed_asr_segments(pre_parts)
            finally:
                if got_stream_lock:
                    self._streaming_asr_lock.release()

            if (
                not raw_text.strip()
                and mode_used != "email_reply"
                and settings.get("pipeline_mode") != "multimodal_audio"
            ):
                self._rollback_live_typed_text(restore_clip=True)
                # Clean up pending_rec if Whisper found no speech so silent recordings don't stay stuck in recovery banner
                if pending_rec and pending_rec.get("id"):
                    try:
                        self.db.delete_recoverable_dictation(pending_rec["id"])
                    except Exception:
                        pass
                    pending_rec = None
                with self._lock:
                    self.state = "idle"
                self.ws_manager.broadcast_threadsafe(
                    {"type": "state_changed", "state": "idle", "recoverable": None}
                )
                return {"status": "empty_speech", "recoverable": None}

            # Step 1a: Mode Réponse E-mail Intelligente (`Alt+M` / `mode="email_reply"`)
            if mode_used == "email_reply":
                clean_instr = ""
                if raw_text.strip():
                    clean_instr, _ = apply_deterministic_rules(
                        raw_text.strip(),
                        dict_items,
                        snippets,
                        voice_commands_config=vc_cfg,
                    )
                email_res = self.generate_email_reply_action(
                    email_text=sel_ctx or "",
                    user_instructions=clean_instr or raw_text.strip(),
                    auto_paste=False,
                )
                reply_body = email_res.get("reply_body") or ""
                if pending_rec and pending_rec.get("id"):
                    self.db.delete_recoverable_dictation(pending_rec["id"])
                em_entry = self.db.add_history_entry(
                    {
                        "raw_text": raw_text or "[Réponse E-mail Automatique Alt+M]",
                        "polished_text": reply_body,
                        "selected_context": sel_ctx,
                        "mode": "email_reply",
                        "pipeline_mode": "email_reply",
                        "llm_provider": email_res.get("provider", "IA"),
                        "llm_model": f"Réponse E-mail ({email_res.get('model', 'auto')})",
                        "app_name": email_res.get("mail_app") or win_info.get("app_name", "Messagerie"),
                        "app_exe": win_info.get("app_exe", ""),
                        "window_title": win_info.get("window_title", ""),
                        "style_id": "email",
                        "audio_path": audio_rel_path,
                        "duration_sec": duration_sec,
                        "asr_latency_ms": asr_latency_ms,
                        "llm_latency_ms": int(email_res.get("latency_ms") or 0),
                        "total_latency_ms": asr_latency_ms + int(email_res.get("latency_ms") or 0),
                        "watchdog_recoveries": watchdog_recoveries,
                        "status": "success",
                    }
                )
                with self._lock:
                    self.state = "listening" if self._active_conference_id is not None else "idle"
                self._ensure_pill_topmost_win32(win_info.get("hwnd"), click_through=False)
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "state_changed",
                        "state": "injected",
                        "polished_text": reply_body,
                        "raw_text": raw_text or "Réponse E-mail Intelligente",
                        "asr_latency_ms": asr_latency_ms,
                        "llm_latency_ms": int(email_res.get("latency_ms") or 0),
                        "total_latency_ms": asr_latency_ms + int(email_res.get("latency_ms") or 0),
                        "entry": em_entry,
                    }
                )
                self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": em_entry})
                return {"status": "email_reply_generated", "result": email_res, "entry": em_entry}

            # Step 1b: Check Spoken Quick Action Voice Commands (Create Note, Add Dictionary, Context Basket, Conference Bookmark, Search Google/Perplexity, Vision-Aware)
            qa_action, qa_arg = detect_quick_action_voice_command(raw_text, vc_cfg)
            if qa_action == "vision_aware":
                was_vision_aware = True
                if qa_arg:
                    raw_text = qa_arg
                if vision_capture_result is None:
                    try:
                        vision_capture_result = capture_screen_rectangle(
                            x=int(vision_bounds_snapshot.get("x", 360)),
                            y=int(vision_bounds_snapshot.get("y", 220)),
                            width=int(vision_bounds_snapshot.get("width", 540)),
                            height=int(vision_bounds_snapshot.get("height", 340)),
                            scale_factor=float(vision_bounds_snapshot.get("scale_factor", 1.0)),
                            save_dir=VISION_CAPTURES_DIR,
                            run_ocr=True,
                        )
                    except Exception:
                        vision_capture_result = None
            elif qa_action in ("context_basket", "conference_bookmark") or (
                qa_action in ("create_note", "add_dictionary", "search_google", "search_perplexity") and qa_arg
            ):
                import urllib.parse
                import webbrowser

                qa_summary = ""
                if qa_action == "context_basket":
                    cb_res = self.add_to_context_basket(custom_text=sel_ctx, label=qa_arg)
                    qa_summary = (
                        f"Ajouté au Panier de Contexte ({cb_res.get('count', 1)} bloc(s))"
                        if cb_res.get("ok")
                        else "Aucun texte sélectionné à ajouter au Panier"
                    )
                elif qa_action == "conference_bookmark":
                    bm_res = self.add_conference_bookmark(note=qa_arg)
                    if bm_res.get("ok"):
                        bm_item = bm_res.get("bookmark") or {}
                        qa_summary = f"Temps fort marqué à [{bm_item.get('timestamp_label', '00:00')}] : {bm_item.get('note', '')}"
                    else:
                        qa_summary = "Aucune conférence active pour marquer un temps fort"
                elif qa_action == "create_note":
                    clean_note, _ = apply_deterministic_rules(qa_arg, dict_items, snippets, voice_commands_config=vc_cfg)
                    saved_note = self.db.upsert_note(content=clean_note or qa_arg, title=(clean_note or qa_arg)[:48])
                    qa_summary = f"Note vocale créée : « {saved_note.get('title')} »"
                    self.ws_manager.broadcast_threadsafe({"type": "notes_updated", "note": saved_note})
                elif qa_action == "add_dictionary":
                    saved_dw = self.db.upsert_dictionary_word(word=qa_arg, replacement=None, category="personal", source="voice_command")
                    qa_summary = f"Ajouté au Dictionnaire : « {qa_arg} »"
                    self.ws_manager.broadcast_threadsafe({"type": "dictionary_updated", "item": saved_dw})
                elif qa_action == "search_google":
                    url = f"https://www.google.com/search?q={urllib.parse.quote_plus(qa_arg)}"
                    webbrowser.open(url)
                    qa_summary = f"Recherche Google ouverte : « {qa_arg} »"
                elif qa_action == "search_perplexity":
                    url = f"https://www.perplexity.ai/search?q={urllib.parse.quote_plus(qa_arg)}"
                    webbrowser.open(url)
                    qa_summary = f"Recherche Perplexity ouverte : « {qa_arg} »"

                if pending_rec and pending_rec.get("id"):
                    self.db.delete_recoverable_dictation(pending_rec["id"])
                self._rollback_live_typed_text(restore_clip=True)
                qa_entry = self.db.add_history_entry(
                    {
                        "raw_text": raw_text,
                        "polished_text": qa_summary,
                        "selected_context": sel_ctx,
                        "mode": "command",
                        "pipeline_mode": "voice_macro",
                        "llm_provider": "Macro Vocale",
                        "llm_model": qa_action,
                        "app_name": win_info.get("app_name", "Windows"),
                        "app_exe": win_info.get("app_exe", ""),
                        "window_title": win_info.get("window_title", ""),
                        "style_id": "default",
                        "audio_path": audio_rel_path,
                        "duration_sec": duration_sec,
                        "asr_latency_ms": asr_latency_ms,
                        "llm_latency_ms": 0,
                        "total_latency_ms": asr_latency_ms,
                        "watchdog_recoveries": 0,
                        "status": "success",
                    }
                )
                with self._lock:
                    self.state = "listening" if self._active_conference_id is not None else "idle"
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "state_changed",
                        "state": "injected",
                        "polished_text": qa_summary,
                        "raw_text": raw_text,
                        "asr_latency_ms": asr_latency_ms,
                        "llm_latency_ms": 0,
                        "total_latency_ms": asr_latency_ms,
                        "entry": qa_entry,
                    }
                )
                self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": qa_entry})
                return {"status": "quick_action_executed", "action": qa_action, "summary": qa_summary}

            # Step 1c: Auto-detect spoken selection-rewrite instruction OR spoken question over selected text
            if not sel_ctx and (
                mode_used == "command"
                or is_spoken_selection_instruction(raw_text)
                or is_spoken_selection_question(raw_text)
            ):
                late_sel = capture_selected_text_non_destructive(force_ctrl_c_fallback=True)
                if late_sel and late_sel.strip():
                    sel_ctx = late_sel.strip()
                    if is_spoken_selection_instruction(raw_text):
                        mode_used = "command"
            elif sel_ctx and is_spoken_selection_instruction(raw_text):
                mode_used = "command"

            # Step 1d: Feature #3 — Mode « Sélection + Question Flash (Explain / Ask In-Place) »
            # If text is selected AND the user asked a question / explanation about it, answer in a floating
            # card above the pill WITHOUT overwriting the selected text!
            if sel_ctx and is_spoken_selection_question(raw_text):
                self._rollback_live_typed_text(restore_clip=False)
                qa_ans, qa_prov, qa_mod, qa_lat = self.llm.answer_selection_question(
                    question=raw_text,
                    selected_text=sel_ctx,
                    settings=settings,
                    api_keys=api_keys,
                    dictionary_items=dict_items,
                    win_info=win_info,
                )
                set_clipboard_unicode(qa_ans)
                if pending_rec and pending_rec.get("id"):
                    self.db.delete_recoverable_dictation(pending_rec["id"])
                sq_entry = self.db.add_history_entry(
                    {
                        "raw_text": raw_text,
                        "polished_text": qa_ans,
                        "selected_context": sel_ctx,
                        "mode": "selection_qa",
                        "pipeline_mode": "selection_qa",
                        "llm_provider": qa_prov,
                        "llm_model": f"Question Flash ({qa_mod})",
                        "app_name": win_info.get("app_name", "Windows"),
                        "app_exe": win_info.get("app_exe", ""),
                        "window_title": win_info.get("window_title", ""),
                        "style_id": "default",
                        "audio_path": audio_rel_path,
                        "duration_sec": duration_sec,
                        "asr_latency_ms": asr_latency_ms,
                        "llm_latency_ms": qa_lat,
                        "total_latency_ms": asr_latency_ms + qa_lat,
                        "watchdog_recoveries": watchdog_recoveries,
                        "status": "success",
                    }
                )
                with self._lock:
                    self.state = "listening" if self._active_conference_id is not None else "idle"
                self._ensure_pill_topmost_win32(win_info.get("hwnd"), click_through=False)
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "selection_qa_popup",
                        "question": raw_text,
                        "selected_text": sel_ctx,
                        "answer": qa_ans,
                        "provider": qa_prov,
                        "model": qa_mod,
                        "latency_ms": qa_lat,
                        "entry": sq_entry,
                    }
                )
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "state_changed",
                        "state": "injected",
                        "polished_text": qa_ans,
                        "raw_text": raw_text,
                        "asr_latency_ms": asr_latency_ms,
                        "llm_latency_ms": qa_lat,
                        "total_latency_ms": asr_latency_ms + qa_lat,
                        "entry": sq_entry,
                    }
                )
                self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": sq_entry})
                return {"status": "selection_qa_answered", "answer": qa_ans, "entry": sq_entry}

            # Step 2: Check Vision-Aware (`Alt+!`), Direct-at-Cursor Mode Prompt Architect, OR Spoken Voice Triggers
            arch_voice_triggered, arch_stripped_text, arch_style_override = detect_prompt_architect_voice_trigger(
                raw_text, vc_cfg
            )
            use_direct_architect = (
                was_vision_aware
                or mode_used == "prompt_architect"
                or bool(settings.get("direct_prompt_architect_mode", False))
                or arch_voice_triggered
            )
            trans_target_lang, text_for_polish = detect_translation_voice_trigger(
                arch_stripped_text if arch_voice_triggered else raw_text,
                default_target_lang=str(settings.get("translate_dictation_to", "off") or "off"),
                voice_commands_enabled=bool(settings.get("voice_translation_commands", True)),
                voice_commands_config=vc_cfg,
            )

            if use_direct_architect and not (mode_used == "command" and bool(sel_ctx)):
                arch_res = self.transform_prompt_architect(
                    raw_text=text_for_polish or raw_text,
                    target_ide=str(settings.get("prompt_architect_default_ide", "antigravity") or "antigravity"),
                    format_style=arch_style_override or str(settings.get("prompt_architect_default_style", "structured") or "structured"),
                    include_workspace_context=True,
                    vision_capture=vision_capture_result if was_vision_aware else None,
                )
                polished_text = arch_res.get("structured_prompt") or text_for_polish
                llm_latency_ms = int(arch_res.get("latency_ms") or 0)
                prov_used = str(arch_res.get("provider") or "Prompt Architect")
                model_used = (
                    f"Vision-Aware Architect ({arch_res.get('model') or 'auto'})"
                    if was_vision_aware
                    else f"Prompt Architect ({arch_res.get('model') or 'auto'})"
                )
                matched_words = []
                mode_used = "prompt_architect"
            else:
                # Standard LLM Polish & Formatting (with Phonetic RAG & Screen Context)
                polished_text, llm_latency_ms, prov_used, model_used, matched_words = self.llm.polish(
                    raw_text=text_for_polish or raw_text,
                    audio_rel_path=audio_rel_path,
                    dictionary_items=dict_items,
                    snippets=snippets,
                    style_profile=style_prof,
                    win_info=win_info,
                    settings=settings,
                    api_keys=api_keys,
                    selected_context=sel_ctx,
                    is_command_mode=(mode_used == "command" and bool(sel_ctx)),
                    prosody_intonation=prosody_intonation,
                    ax_context=ax_ctx,
                    low_conf_words=low_conf_words,
                    before_text=before_ctx,
                )

            # Step 2b: Instant On-the-Fly Voice Translation (if enabled or triggered by spoken command)
            if trans_target_lang and polished_text.strip():
                translated_out, tr_prov, tr_mod, tr_lat = self.llm.translate_text(
                    text=polished_text,
                    target_lang=trans_target_lang,
                    settings=settings,
                    api_keys=api_keys,
                    dictionary_items=dict_items,
                )
                if is_untranslated(tr_mod):
                    # Not translated (no key, or the engine did not answer): the text stays, the label says why.
                    model_used = f"{model_used} · Traduction {trans_target_lang.upper()} : {tr_mod}"
                elif translated_out and translated_out.strip():
                    polished_text = translated_out.strip()
                    llm_latency_ms += tr_lat
                    prov_used = tr_prov
                    model_used = f"Traduction {trans_target_lang.upper()} ({tr_mod})"

            if matched_words:
                self.db.increment_dictionary_usage(matched_words)

            total_latency_ms = int((time.perf_counter() - t_start) * 1000)

            # Build custom proper nouns set from user dictionary so mid-sentence injection preserves their capitalization
            custom_proper = {
                (d.get("replacement") or d.get("word") or "").split()[0].lower()
                for d in dict_items
                if d.get("is_active", 1) and (d.get("replacement") or d.get("word")) and (d.get("replacement") or d.get("word"))[0].isupper()
            }

            # Step 3: Inject at cursor (or surgical LCP delta if `live_cursor_typing` already typed live words!)
            #         OR open Floating Temporary Notepad when no editable text field is focused
            with self._live_typing_lock:
                live_sess_snap = dict(self._live_typing_session)
                had_live_typed = bool(live_sess_snap.get("typed_text"))
                had_live_clip = bool(live_sess_snap.get("clipboard_saved"))

            can_inject_at_cursor = is_cursor_in_editable_text_field(
                win_info=win_info,
                before_text=live_sess_snap.get("before_text") if had_live_typed else before_ctx,
                after_text=live_sess_snap.get("after_text") if had_live_typed else after_ctx,
            )
            opened_floating_notepad = False
            if polished_text.strip():
                if had_live_typed and not (mode_used == "command" and bool(sel_ctx)):
                    final_formatted = format_text_for_cursor_context(
                        text=polished_text,
                        before_text=live_sess_snap.get("before_text"),
                        after_text=live_sess_snap.get("after_text"),
                        custom_proper_nouns=custom_proper,
                    )
                    with self._live_typing_lock:
                        ok_final, applied_txt = apply_live_cursor_delta(
                            prev_text=str(self._live_typing_session.get("typed_text") or ""),
                            next_text=final_formatted,
                            target_hwnd=live_sess_snap.get("target_hwnd") or win_info.get("hwnd"),
                            is_terminal=bool(live_sess_snap.get("is_terminal") or win_info.get("is_terminal")),
                            abort_if_unfocused=False,
                        )
                    if ok_final:
                        finalize_live_cursor_session(
                            final_text=applied_txt,
                            clipboard_snap=live_sess_snap.get("clipboard_snap") if had_live_clip else None,
                            target_hwnd=live_sess_snap.get("target_hwnd") or win_info.get("hwnd"),
                            on_auto_learn_suggestion=self._on_auto_learn_suggestion,
                        )
                        self._reset_live_typing_session()
                    else:
                        if had_live_clip and live_sess_snap.get("clipboard_snap") is not None:
                            restore_clipboard(live_sess_snap.get("clipboard_snap"))
                        self._reset_live_typing_session()
                        inject_text_at_cursor(
                            text=polished_text,
                            target_hwnd=win_info.get("hwnd"),
                            is_terminal=bool(win_info.get("is_terminal")),
                            on_auto_learn_suggestion=self._on_auto_learn_suggestion,
                            before_text=before_ctx,
                            after_text=after_ctx,
                            custom_proper_nouns=custom_proper,
                            is_command_replacement=False,
                        )
                elif can_inject_at_cursor or not bool(settings.get("unfocused_floating_notepad", True)):
                    if had_live_clip and live_sess_snap.get("clipboard_snap") is not None:
                        restore_clipboard(live_sess_snap.get("clipboard_snap"))
                    self._reset_live_typing_session()
                    inject_text_at_cursor(
                        text=polished_text,
                        target_hwnd=win_info.get("hwnd"),
                        is_terminal=bool(win_info.get("is_terminal")),
                        on_auto_learn_suggestion=self._on_auto_learn_suggestion,
                        before_text=before_ctx,
                        after_text=after_ctx,
                        custom_proper_nouns=custom_proper,
                        is_command_replacement=(mode_used == "command" and bool(sel_ctx)),
                    )
                else:
                    if had_live_clip:
                        self._reset_live_typing_session()
                    set_clipboard_unicode(polished_text)
                    opened_floating_notepad = True
            elif had_live_typed or had_live_clip:
                self._rollback_live_typed_text(restore_clip=True)

            entry = self.db.add_history_entry(
                {
                    "raw_text": raw_text,
                    "polished_text": polished_text,
                    "selected_context": sel_ctx,
                    "mode": mode_used,
                    "pipeline_mode": settings.get("pipeline_mode", "hybrid_turbo"),
                    "llm_provider": prov_used,
                    "llm_model": model_used,
                    "app_name": win_info.get("app_name", "Windows"),
                    "app_exe": win_info.get("app_exe", ""),
                    "window_title": win_info.get("window_title", ""),
                    "style_id": style_prof.get("id", "default"),
                    "audio_path": audio_rel_path,
                    "duration_sec": duration_sec,
                    "asr_latency_ms": asr_latency_ms,
                    "llm_latency_ms": llm_latency_ms,
                    "total_latency_ms": total_latency_ms,
                    "watchdog_recoveries": watchdog_recoveries,
                    "status": "success",
                }
            )
            if pending_rec and pending_rec.get("id"):
                self.db.delete_recoverable_dictation(pending_rec["id"])

            with self._lock:
                still_in_conf = self._active_conference_id is not None
                if still_in_conf:
                    self.state = "listening"
                    self.current_mode = "conference"
                    c_id = self._active_conference_id
                    c_title = self._conf_title
                    c_parts = list(self._conf_participants)
                else:
                    self.state = "idle"
                    c_id = None
                    c_title = ""
                    c_parts = []

            self._ensure_pill_topmost_win32(win_info.get("hwnd"), click_through=(not opened_floating_notepad))
            done_payload = {
                "type": "state_changed",
                "state": "injected",
                "polished_text": polished_text,
                "raw_text": raw_text,
                "asr_latency_ms": asr_latency_ms,
                "llm_latency_ms": llm_latency_ms,
                "total_latency_ms": total_latency_ms,
                "entry": entry,
                "sub_dictation_in_conference": still_in_conf,
                "conference_id": c_id,
                "opened_floating_notepad": opened_floating_notepad,
            }
            self.ws_manager.broadcast_threadsafe(done_payload)
            if opened_floating_notepad:
                self.ws_manager.broadcast_threadsafe(
                    {
                        "type": "unfocused_dictation_notepad",
                        "text": polished_text,
                        "raw_text": raw_text,
                        "mode": mode_used,
                        "app_name": win_info.get("app_name", "Bureau Windows"),
                        "entry": entry,
                    }
                )
            self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": entry})
            try:
                self.memory.upsert_single_item(
                    kind="dictation",
                    source_id=entry["id"],
                    timestamp_ms=int(entry.get("timestamp_ms") or 0),
                    title=win_info.get("app_name", "PC"),
                    body=polished_text or raw_text,
                    device_badge="PC",
                    audio_path=entry.get("audio_path") or "",
                )
            except Exception:
                pass
            if audio_rel_path and bool(settings.get("audio_opus_compression", True)):
                def _bg_opus_compress(rel_a: str, eid: str) -> None:
                    new_rel = compress_single_audio_record(self.db, rel_a)
                    if new_rel and new_rel != rel_a:
                        updated_e = self.db.get_history_entry(eid)
                        if updated_e:
                            self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": updated_e})
                threading.Thread(
                    target=_bg_opus_compress,
                    args=(audio_rel_path, entry["id"]),
                    daemon=True,
                    name="OpusCompressDictation",
                ).start()
            if still_in_conf:
                def _restore_conf_pill_state() -> None:
                    time.sleep(1.1)
                    with self._lock:
                        if self._active_conference_id == c_id and not self._sub_dictation_active:
                            self.ws_manager.broadcast_threadsafe(
                                {
                                    "type": "state_changed",
                                    "state": "listening",
                                    "mode": "conference",
                                    "app_name": c_title,
                                    "window_title": f"Participants : {', '.join(c_parts)}",
                                    "style_id": "conference",
                                    "style_name": "Mode Conférence",
                                    "conference_id": c_id,
                                }
                            )
                threading.Thread(target=_restore_conf_pill_state, daemon=True).start()
            return done_payload

        except Exception as e:
            with self._live_typing_lock:
                if self._live_typing_session.get("clipboard_saved"):
                    snap_err = self._live_typing_session.get("clipboard_snap")
                    finalize_live_cursor_session(
                        final_text=str(self._live_typing_session.get("typed_text") or ""),
                        clipboard_snap=snap_err,
                        target_hwnd=self._live_typing_session.get("target_hwnd") or None,
                        on_auto_learn_suggestion=None,
                    )
            self._reset_live_typing_session()
            with self._lock:
                if self._active_conference_id is not None:
                    self.state = "listening"
                    self.current_mode = "conference"
                else:
                    self.state = "idle"
            err_payload = {
                "type": "state_changed",
                "state": "error",
                "error": str(e),
                "recoverable": pending_rec,
            }
            self.ws_manager.broadcast_threadsafe(err_payload)
            if pending_rec:
                self.ws_manager.broadcast_threadsafe({"type": "recoverable_updated", "recoverable": pending_rec})
            return err_payload
        finally:
            if pending_rec:
                self.recovery.finish(pending_rec["id"])
            with self._lock:
                if self.state == "processing":
                    if self._active_conference_id is not None:
                        self.state = "listening"
                        self.current_mode = "conference"
                    else:
                        self.state = "idle"

    def paste_last_dictation(self) -> Dict[str, Any]:
        items = self.db.list_history(limit=1)
        if not items:
            return {"ok": False, "reason": "no_history"}
        last_text = items[0].get("polished_text", "")
        if not last_text:
            return {"ok": False, "reason": "empty"}
        win = get_active_window_info()
        t_low = (win.get("window_title") or "").lower()
        if "kaonaspeechpilloverlay" in t_low or "kaonaspeechvisionoverlay" in t_low or not win.get("hwnd"):
            if self.last_external_win_info.get("hwnd"):
                win = dict(self.last_external_win_info)
        self.set_pill_focusable_win32(False, click_through=True)
        self.ws_manager.broadcast_threadsafe({"type": "dismiss_floating_notepad"})
        inject_text_at_cursor(last_text, target_hwnd=win.get("hwnd"), is_terminal=bool(win.get("is_terminal")))
        return {"ok": True, "text": last_text, "target_app": win.get("app_name", "Windows")}

    def retry_history_entry(self, entry_id: str) -> Dict[str, Any]:
        entry = self.db.get_history_entry(entry_id)
        if not entry:
            raise HTTPException(status_code=404, detail="Dictée introuvable.")

        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        dict_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        profiles = self.db.list_style_profiles()
        win_info = {
            "app_name": entry.get("app_name", "Windows"),
            "app_exe": entry.get("app_exe", ""),
            "window_title": entry.get("window_title", ""),
        }
        style_prof = match_style_profile(win_info, profiles)

        raw_text = entry.get("raw_text", "")
        asr_latency_ms = int(entry.get("asr_latency_ms") or 0)
        audio_rel_path = entry.get("audio_path")

        # Re-run Whisper if archived audio (.wav or .opus) exists locally
        prosody_intonation = "neutral"
        if audio_rel_path:
            wav_file = DATA_DIR / audio_rel_path
            if wav_file.exists():
                try:
                    audio_f32 = load_audio_16k_any(wav_file)
                    prosody_intonation = analyze_terminal_intonation(audio_f32).get("intonation", "neutral")
                    new_raw, new_asr_ms = self.whisper.transcribe(
                        audio_16k=audio_f32,
                        dictionary_items=dict_items,
                        language=settings.get("whisper_language", "fr+en"),
                    )
                    if new_raw.strip():
                        raw_text = new_raw
                        asr_latency_ms = new_asr_ms
                except Exception:
                    pass

        polished_text, llm_latency_ms, prov_used, model_used, matched_words = self.llm.polish(
            raw_text=raw_text,
            audio_rel_path=audio_rel_path,
            dictionary_items=dict_items,
            snippets=snippets,
            style_profile=style_prof,
            win_info=win_info,
            settings=settings,
            api_keys=api_keys,
            selected_context=entry.get("selected_context"),
            is_command_mode=(entry.get("mode") == "command"),
            prosody_intonation=prosody_intonation,
        )
        if matched_words:
            self.db.increment_dictionary_usage(matched_words)

        updated = self.db.add_history_entry(
            {
                **entry,
                "raw_text": raw_text,
                "polished_text": polished_text,
                "llm_provider": prov_used,
                "llm_model": model_used,
                "asr_latency_ms": asr_latency_ms,
                "llm_latency_ms": llm_latency_ms,
                "total_latency_ms": asr_latency_ms + llm_latency_ms,
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": updated})
        return updated

    def list_offered_recoverable_dictations(self, limit: int = 15) -> List[Dict[str, Any]]:
        """Recoverable dictations the user can act on: not the ones still being transcribed."""
        recs = self.db.list_recoverable_dictations(limit=limit + len(self.recovery.inflight_ids()))
        return self.recovery.offered(recs, limit)

    def retrieve_recoverable_dictation(self, rec_id: str, inject: bool = False) -> Dict[str, Any]:
        """
        Recovers an interrupted, cancelled, or failed dictation from its saved WAV file:
        runs Whisper GPU + Prosody + Lexicon + Gemini 2.5 Flash, saves the result into History,
        copies the polished text to clipboard (and optionally injects into the active window),
        and removes the entry from `recoverable_dictations`.
        """
        if rec_id == "latest":
            recs = self.list_offered_recoverable_dictations(limit=1)
            rec = recs[0] if recs else None
        else:
            rec = self.db.get_recoverable_dictation(rec_id)
        if not rec:
            raise HTTPException(status_code=404, detail="Dictée récupérable introuvable.")
        busy = self.recovery.begin_retrieve(rec["id"])
        if busy:
            raise HTTPException(status_code=409, detail=busy)
        try:
            return self._retrieve_recoverable_dictation_locked(rec, inject)
        finally:
            self.recovery.end_retrieve(rec["id"])

    def _retrieve_recoverable_dictation_locked(self, rec: Dict[str, Any], inject: bool) -> Dict[str, Any]:

        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        dict_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        profiles = self.db.list_style_profiles()
        win_info = {
            "app_name": rec.get("app_name") or "Windows",
            "app_exe": "",
            "window_title": rec.get("window_title") or "",
        }
        style_prof = match_style_profile(win_info, profiles)

        audio_rel_path = rec.get("audio_path")
        raw_text = (rec.get("partial_text") or "").strip()
        asr_latency_ms = 0
        asr_error: Optional[BaseException] = None
        prosody_intonation = "neutral"

        if audio_rel_path:
            wav_file = DATA_DIR / audio_rel_path
            if wav_file.exists():
                try:
                    audio_f32 = load_audio_16k_any(wav_file)
                    prosody_intonation = analyze_terminal_intonation(audio_f32).get("intonation", "neutral")
                    new_raw, new_asr_ms = self.whisper.transcribe(
                        audio_16k=audio_f32,
                        dictionary_items=dict_items,
                        language=settings.get("whisper_language", "fr+en"),
                    )
                    if new_raw and new_raw.strip():
                        raw_text = new_raw.strip()
                        asr_latency_ms = new_asr_ms
                except Exception as err:
                    asr_error = err

        if asr_error is not None and not raw_text.strip():
            # The transcription itself failed (GPU out of memory or busy, model not loaded): that is not a
            # silent recording. Keep the entry and its audio so the user can try again.
            raise HTTPException(
                status_code=503,
                detail=f"Transcription impossible pour l'instant ({type(asr_error).__name__}: {str(asr_error)[:160]}). La dictée est conservée, réessaie dans un moment.",
            )

        if not raw_text.strip() and settings.get("pipeline_mode") != "multimodal_audio":
            self.db.delete_recoverable_dictation(rec["id"])
            self.ws_manager.broadcast_threadsafe({"type": "recoverable_removed", "id": rec["id"]})
            raise HTTPException(
                status_code=422,
                detail="Enregistrement silencieux (aucune parole détectée) — entrée nettoyée.",
            )

        polished_text, llm_latency_ms, prov_used, model_used, matched_words = self.llm.polish(
            raw_text=raw_text,
            audio_rel_path=audio_rel_path,
            dictionary_items=dict_items,
            snippets=snippets,
            style_profile=style_prof,
            win_info=win_info,
            settings=settings,
            api_keys=api_keys,
            selected_context=None,
            is_command_mode=False,
            prosody_intonation=prosody_intonation,
        )
        if matched_words:
            self.db.increment_dictionary_usage(matched_words)

        entry = self.db.add_history_entry(
            {
                "raw_text": raw_text,
                "polished_text": polished_text,
                "selected_context": None,
                "mode": "dictation",
                "pipeline_mode": settings.get("pipeline_mode", "hybrid_turbo"),
                "llm_provider": prov_used,
                "llm_model": model_used,
                "app_name": win_info.get("app_name", "Windows"),
                "app_exe": "",
                "window_title": win_info.get("window_title", ""),
                "style_id": style_prof.get("id", "default"),
                "audio_path": audio_rel_path,
                "duration_sec": float(rec.get("duration_sec") or 0.0),
                "asr_latency_ms": asr_latency_ms,
                "llm_latency_ms": llm_latency_ms,
                "total_latency_ms": asr_latency_ms + llm_latency_ms,
                "watchdog_recoveries": 0,
                "status": "recovered",
            }
        )
        self.db.delete_recoverable_dictation(rec["id"])

        if inject and polished_text.strip():
            active_win = get_active_window_info()
            inject_text_at_cursor(
                text=polished_text,
                target_hwnd=active_win.get("hwnd"),
                is_terminal=bool(active_win.get("is_terminal")),
            )

        self.ws_manager.broadcast_threadsafe(
            {
                "type": "state_changed",
                "state": "injected",
                "polished_text": polished_text,
                "raw_text": raw_text,
                "asr_latency_ms": asr_latency_ms,
                "llm_latency_ms": llm_latency_ms,
                "total_latency_ms": asr_latency_ms + llm_latency_ms,
                "entry": entry,
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": entry})
        self.ws_manager.broadcast_threadsafe({"type": "recoverable_removed", "id": rec["id"]})
        return entry

    # ------------------------------------------------------------------
    # Mode Conférence & Réunions (Mode Entier + Mode Compacté)
    # ------------------------------------------------------------------
    def _seed_initial_conference(self) -> None:
        """
        Seeds a generic sample conference on first launch so the user
        can immediately explore Mode Compacté, Mode Entier, and Vue Côte-à-Côte.
        """
        sample_segments = [
            {
                "id": "seg_1",
                "speaker": "Participant A",
                "start_sec": 0.0,
                "end_sec": 18.4,
                "text": "On fait un point rapide sur l'intégration du Mode Conférence dans Kaona Speech. L'objectif est d'avoir à la fois la transcription entière horodatée avec les différents interlocuteurs et un Mode Compacté qui résume les grandes lignes sans dénaturer le sens.",
                "pitch_hz": 124.0,
            },
            {
                "id": "seg_2",
                "speaker": "Participant B",
                "start_sec": 18.4,
                "end_sec": 39.2,
                "text": "Tout à fait, si le Mode Compacté permet de voir directement qui a proposé quoi et quelles sont les actions à suivre, on gagne énormément de temps après nos réunions d'équipe.",
                "pitch_hz": 148.0,
            },
            {
                "id": "seg_3",
                "speaker": "Participant A",
                "start_sec": 39.2,
                "end_sec": 62.0,
                "text": "Exactement. On valide ces deux étapes prioritaires : finaliser la bascule instantanée entre Mode Compacté et Mode Entier, puis préparer la prochaine mise à jour.",
                "pitch_hz": 122.5,
            },
        ]
        dict_items = self.db.list_dictionary()
        compacted = build_compacted_conference(
            title="Exemple — Point Produit & Réunion d'Équipe",
            participants=["Participant A", "Participant B"],
            segments=sample_segments,
            dictionary_items=dict_items,
            duration_sec=62.0,
        )
        self.db.upsert_conference(
            {
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": None,
                "duration_sec": 62.0,
                "word_count": compacted["word_count"],
                "status": "completed",
            }
        )

    def start_conference(
        self,
        title: str = "",
        participants: Optional[List[str]] = None,
    ) -> Dict[str, Any]:
        with self._lock:
            if self.state == "listening":
                return {
                    "status": "already_listening",
                    "mode": self.current_mode,
                    "conference_id": self._active_conference_id,
                }
            self_lbl = self.get_user_self_label()
            clean_parts = [p.strip() for p in (participants or [self_lbl, "Interlocuteur 2"]) if p and p.strip()]
            if not clean_parts:
                clean_parts = [self_lbl, "Interlocuteur 2"]
            self._conf_participants = clean_parts
            self._conf_title = (title or "").strip() or "Conférence en cours"
            self._conf_segments = []
            self._conf_elapsed_cursor_sec = 0.0
            self._conf_speaker_tracker = ConferenceSpeakerTracker(
                clean_parts,
                default_self_name=self_lbl,
                known_voiceprints=self.db.list_speaker_voiceprints(),
            )
            self._conf_dismissed_suggestions = []
            self._conf_bookmarks = []

            self.current_mode = "conference"
            self.state = "listening"
            self._sub_dictation_active = False
            self.hotkeys.set_handsfree_state(False)
            self.recorder.start_recording()
            st_conf = self.db.get_settings()
            if st_conf.get("conference_capture_system_audio", True):
                self.loopback_recorder.preferred_loopback_substring = st_conf.get("preferred_loopback_substring", "auto")
                self.loopback_recorder.start_recording()

            initial_row = self.db.upsert_conference(
                {
                    "title": self._conf_title,
                    "participants": list(self._conf_participants),
                    "segments": [],
                    "full_transcript": "",
                    "compacted_summary": "",
                    "compacted_data": {
                        "context_overview": "Enregistrement de la conférence en cours…",
                        "compacted_narrative": "",
                        "key_points": [],
                        "by_speaker": {},
                        "action_items": [],
                        "topics": [],
                        "speaker_stats": [],
                        "bookmarks": [],
                    },
                    "duration_sec": 0.0,
                    "word_count": 0,
                    "status": "recording",
                }
            )
            self._active_conference_id = initial_row["id"]
            conf_id = initial_row["id"]

        self._ensure_pill_topmost_win32()
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "state_changed",
                "state": "listening",
                "mode": "conference",
                "app_name": self._conf_title,
                "window_title": f"Participants : {', '.join(self._conf_participants)}",
                "style_id": "conference",
                "style_name": "Mode Conférence",
                "conference_id": conf_id,
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": initial_row})

        def _conference_streaming_worker() -> None:
            while True:
                time.sleep(0.25)
                with self._lock:
                    if self._active_conference_id is None:
                        break
                    active_conf_id = self._active_conference_id
                if not self._streaming_asr_lock.acquire(timeout=0.5):
                    continue
                try:
                    if self._active_conference_id is None:
                        break
                    # 1. Check System Audio WASAPI Loopback (Remote participants on Headphones/Speakers)
                    lb_pop = (
                        self.loopback_recorder.pop_completed_speech_segment(min_chunk_sec=4.2, max_chunk_sec=10.5)
                        if self.loopback_recorder.is_recording
                        else None
                    )
                    if lb_pop is not None:
                        lb_16k, lb_start, lb_end = lb_pop
                        st_cfg = self.db.get_settings()
                        d_items = self.db.list_dictionary()
                        snippets = self.db.list_snippets()
                        raw_lb, _ = self.whisper.transcribe(
                            audio_16k=lb_16k,
                            dictionary_items=d_items,
                            language=st_cfg.get("whisper_language", "fr+en"),
                            allow_auto_lang=True,
                        )
                        det_lb_lang = getattr(self.whisper, "last_detected_language", "fr") or "fr"
                        if raw_lb and raw_lb.strip() and self.state in ("listening", "processing"):
                            clean_lb, matched_lb = apply_deterministic_rules(raw_lb.strip(), d_items, snippets)
                            if matched_lb:
                                self.db.increment_dictionary_usage(matched_lb)
                            if clean_lb.strip():
                                if det_lb_lang == "fr":
                                    det_lb_lang = detect_segment_language(clean_lb)
                                conf_tr_target = str(st_cfg.get("conference_live_translate_to", "fr") or "fr").lower().strip()
                                lb_translated_text = None
                                if conf_tr_target != "off" and det_lb_lang != conf_tr_target:
                                    try:
                                        lb_tr_out, _, _, _ = self.llm.translate_text(
                                            text=clean_lb.strip(),
                                            target_lang=conf_tr_target,
                                            settings=st_cfg,
                                            api_keys=self.db.get_api_keys(),
                                            dictionary_items=d_items,
                                        )
                                        if lb_tr_out and lb_tr_out.strip() and lb_tr_out.strip() != clean_lb.strip():
                                            lb_translated_text = lb_tr_out.strip()
                                    except Exception:
                                        pass
                                with self._lock:
                                    tracker = self._conf_speaker_tracker
                                    if tracker is not None:
                                        remote_sp, lb_cluster_id, lb_sig = tracker.resolve_loopback_speaker(lb_16k, clean_lb)
                                        for tp in tracker.participants:
                                            if tp not in self._conf_participants:
                                                self._conf_participants.append(tp)
                                    else:
                                        remote_sp = (
                                            self._conf_participants[1]
                                            if len(self._conf_participants) >= 2
                                            else "Interlocuteur 2"
                                        )
                                        lb_cluster_id = "spk_1"
                                        lb_sig = {}
                                    if remote_sp not in self._conf_participants:
                                        self._conf_participants.append(remote_sp)
                                    self._conf_elapsed_cursor_sec = max(self._conf_elapsed_cursor_sec, lb_end)
                                    lb_seg_obj = {
                                        "id": f"seg_{len(self._conf_segments) + 1}",
                                        "speaker": remote_sp,
                                        "cluster_id": lb_cluster_id,
                                        "voice_sig": lb_sig,
                                        "pitch_hz": float(lb_sig.get("f0_hz") or 0.0),
                                        "start_sec": lb_start,
                                        "end_sec": lb_end,
                                        "text": clean_lb.strip(),
                                        "source": "loopback",
                                        "detected_lang": det_lb_lang,
                                    }
                                    if lb_translated_text:
                                        lb_seg_obj["translated_text"] = lb_translated_text
                                        lb_seg_obj["translated_lang"] = conf_tr_target
                                    self._conf_segments.append(lb_seg_obj)
                                    self._conf_segments.sort(key=lambda s: float(s.get("start_sec") or 0.0))
                                    cur_segments = list(self._conf_segments)
                                    cur_parts = list(self._conf_participants)
                                    cur_title = self._conf_title
                                    cur_dur = self._conf_elapsed_cursor_sec
                                    cur_dismissed = list(self._conf_dismissed_suggestions)
                                    cur_bookmarks = list(self._conf_bookmarks)

                                compacted = build_compacted_conference(
                                    title=cur_title,
                                    participants=cur_parts,
                                    segments=cur_segments,
                                    dictionary_items=d_items,
                                    duration_sec=cur_dur,
                                    started_at_iso=initial_row.get("created_at"),
                                    dismissed_suggestions=cur_dismissed,
                                    known_voiceprints=self.db.list_speaker_voiceprints(),
                                    bookmarks=cur_bookmarks,
                                )
                                saved_conf = self.db.upsert_conference(
                                    {
                                        "id": active_conf_id,
                                        "title": compacted["title"],
                                        "participants": compacted["participants"],
                                        "segments": compacted["segments"],
                                        "full_transcript": compacted["full_transcript"],
                                        "compacted_summary": compacted["compacted_summary"],
                                        "compacted_data": compacted["compacted_data"],
                                        "duration_sec": cur_dur,
                                        "word_count": compacted["word_count"],
                                        "status": "recording",
                                    }
                                )
                                self.ws_manager.broadcast_threadsafe(
                                    {
                                        "type": "conference_segment",
                                        "conference_id": active_conf_id,
                                        "segment": lb_seg_obj,
                                        "conference": saved_conf,
                                    }
                                )
                                self.ws_manager.broadcast_threadsafe(
                                    {
                                        "type": "live_transcript",
                                        "text": f"[{remote_sp}] {clean_lb.strip()}",
                                    }
                                )

                    # 2. Check User Microphone (local speaker: the user)
                    seg_16k = self.recorder.pop_completed_speech_segment(min_chunk_sec=4.2, max_chunk_sec=10.5)
                    if seg_16k is not None and seg_16k.size >= 3600:
                        seg_dur = round(float(seg_16k.size) / 16000.0, 2)
                        pitch_hz = float(analyze_voice_pitch_signature(seg_16k) or 0.0)
                        st_cfg = self.db.get_settings()
                        d_items = self.db.list_dictionary()
                        snippets = self.db.list_snippets()
                        raw_seg, _ = self.whisper.transcribe(
                            audio_16k=seg_16k,
                            dictionary_items=d_items,
                            language=st_cfg.get("whisper_language", "fr+en"),
                        )
                        if raw_seg and raw_seg.strip() and self.state in ("listening", "processing"):
                            clean_seg, matched_w = apply_deterministic_rules(raw_seg.strip(), d_items, snippets)
                            if matched_w:
                                self.db.increment_dictionary_usage(matched_w)
                            if not clean_seg.strip():
                                continue
                            det_mic_lang = detect_segment_language(clean_seg)
                            conf_tr_target = str(st_cfg.get("conference_live_translate_to", "fr") or "fr").lower().strip()
                            mic_translated_text = None
                            if conf_tr_target != "off" and det_mic_lang != conf_tr_target:
                                try:
                                    mic_tr_out, _, _, _ = self.llm.translate_text(
                                        text=clean_seg.strip(),
                                        target_lang=conf_tr_target,
                                        settings=st_cfg,
                                        api_keys=self.db.get_api_keys(),
                                        dictionary_items=d_items,
                                    )
                                    if mic_tr_out and mic_tr_out.strip() and mic_tr_out.strip() != clean_seg.strip():
                                        mic_translated_text = mic_tr_out.strip()
                                except Exception:
                                    pass
                            with self._lock:
                                start_s = round(self._conf_elapsed_cursor_sec, 1)
                                end_s = round(start_s + seg_dur, 1)
                                self._conf_elapsed_cursor_sec = end_s
                                tracker = self._conf_speaker_tracker
                                # If WASAPI Loopback is active and no manual speaker override is set,
                                # the microphone channel belongs directly to participants[0] (the user)
                                if (
                                    self.loopback_recorder.is_recording
                                    and (not tracker or not tracker.active_speaker)
                                    and self._conf_participants
                                ):
                                    speaker = self._conf_participants[0]
                                else:
                                    speaker = (
                                        tracker.resolve_speaker(pitch_hz, clean_seg)
                                        if tracker
                                        else self._conf_participants[0]
                                    )
                                if speaker not in self._conf_participants:
                                    self._conf_participants.append(speaker)
                                seg_obj = {
                                    "id": f"seg_{len(self._conf_segments) + 1}",
                                    "speaker": speaker,
                                    "start_sec": start_s,
                                    "end_sec": end_s,
                                    "text": clean_seg.strip(),
                                    "pitch_hz": pitch_hz,
                                    "source": "mic",
                                    "detected_lang": det_mic_lang,
                                }
                                if mic_translated_text:
                                    seg_obj["translated_text"] = mic_translated_text
                                    seg_obj["translated_lang"] = conf_tr_target
                                self._conf_segments.append(seg_obj)
                                self._conf_segments.sort(key=lambda s: float(s.get("start_sec") or 0.0))
                                cur_segments = list(self._conf_segments)
                                cur_parts = list(self._conf_participants)
                                cur_title = self._conf_title
                                cur_dismissed = list(self._conf_dismissed_suggestions)
                                cur_bookmarks = list(self._conf_bookmarks)

                            compacted = build_compacted_conference(
                                title=cur_title,
                                participants=cur_parts,
                                segments=cur_segments,
                                dictionary_items=d_items,
                                duration_sec=end_s,
                                started_at_iso=initial_row.get("created_at"),
                                dismissed_suggestions=cur_dismissed,
                                known_voiceprints=self.db.list_speaker_voiceprints(),
                                bookmarks=cur_bookmarks,
                            )
                            saved_conf = self.db.upsert_conference(
                                {
                                    "id": active_conf_id,
                                    "title": compacted["title"],
                                    "participants": compacted["participants"],
                                    "segments": compacted["segments"],
                                    "full_transcript": compacted["full_transcript"],
                                    "compacted_summary": compacted["compacted_summary"],
                                    "compacted_data": compacted["compacted_data"],
                                    "duration_sec": end_s,
                                    "word_count": compacted["word_count"],
                                    "status": "recording",
                                }
                            )
                            self.ws_manager.broadcast_threadsafe(
                                {
                                    "type": "conference_segment",
                                    "conference_id": active_conf_id,
                                    "segment": seg_obj,
                                    "conference": saved_conf,
                                }
                            )
                            self.ws_manager.broadcast_threadsafe(
                                {
                                    "type": "live_transcript",
                                    "text": f"[{speaker}] {clean_seg.strip()}",
                                }
                            )
                except Exception:
                    pass
                finally:
                    self._streaming_asr_lock.release()

        threading.Thread(target=_conference_streaming_worker, daemon=True, name="ConferenceStreamASR").start()
        return initial_row

    def set_conference_speaker(self, speaker: Optional[str]) -> Dict[str, Any]:
        with self._lock:
            clean_sp = (speaker or "").strip()
            if not clean_sp or clean_sp.lower() == "auto":
                if self._conf_speaker_tracker:
                    self._conf_speaker_tracker.active_speaker = None
                active = None
            else:
                if clean_sp not in self._conf_participants:
                    self._conf_participants.append(clean_sp)
                if self._conf_speaker_tracker:
                    if clean_sp not in self._conf_speaker_tracker.participants:
                        self._conf_speaker_tracker.participants.append(clean_sp)
                    self._conf_speaker_tracker.active_speaker = clean_sp
                active = clean_sp
            parts = list(self._conf_participants)
        payload = {"active_speaker": active, "participants": parts}
        self.ws_manager.broadcast_threadsafe({"type": "conference_speaker_changed", **payload})
        return payload

    def stop_conference(self) -> Dict[str, Any]:
        with self._lock:
            if self.state != "listening" and self.current_mode != "conference":
                if self._active_conference_id:
                    existing = self.db.get_conference(self._active_conference_id)
                    if existing:
                        return existing
                return {"status": "not_recording_conference"}
            self.state = "processing"
            self.hotkeys.set_handsfree_state(False)
            conf_id = self._active_conference_id
            cur_title = self._conf_title
            cur_parts = list(self._conf_participants)

        self.ws_manager.broadcast_threadsafe(
            {
                "type": "state_changed",
                "state": "processing",
                "mode": "conference",
                "app_name": cur_title,
                "style_name": "Synthèse & Compactage…",
            }
        )

        audio_16k, audio_rel_path, duration_sec, _ = self.recorder.stop_recording()
        was_loopback_active = self.loopback_recorder.is_recording
        loopback_full_16k, _ = self.loopback_recorder.stop_recording()
        st_cfg = self.db.get_settings()
        d_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()

        # Mix WASAPI Loopback audio (Headphones/Speakers) with Microphone audio into the saved WAV file
        # so the Conference Audio Player plays BOTH the user's mic AND remote participants' voices!
        if audio_rel_path and loopback_full_16k is not None and loopback_full_16k.size > 1600:
            try:
                wav_file_path = DATA_DIR / audio_rel_path
                max_len = max(int(audio_16k.size), int(loopback_full_16k.size))
                mix_buf = np.zeros(max_len, dtype=np.float32)
                if audio_16k.size > 0:
                    mix_buf[: audio_16k.size] += audio_16k
                mix_buf[: loopback_full_16k.size] += loopback_full_16k * 0.85
                mix_buf = np.clip(mix_buf, -0.98, 0.98)
                pcm16 = (mix_buf * 32767.0).astype(np.int16)
                wavfile.write(str(wav_file_path), 16000, pcm16)
            except Exception:
                pass

        got_lock = self._streaming_asr_lock.acquire(timeout=5.0)
        try:
            # Flush any remaining WASAPI Loopback speech tail (remote speaker)
            lb_tail, lb_tail_start = self.loopback_recorder.get_last_tail_16k()
            if lb_tail is not None and lb_tail.size >= 2800:
                lb_dur = round(float(lb_tail.size) / 16000.0, 2)
                lb_raw, _ = self.whisper.transcribe(
                    audio_16k=lb_tail,
                    dictionary_items=d_items,
                    language=st_cfg.get("whisper_language", "fr+en"),
                )
                if lb_raw and lb_raw.strip():
                    clean_lb_tail, matched_lb = apply_deterministic_rules(lb_raw.strip(), d_items, snippets)
                    if matched_lb:
                        self.db.increment_dictionary_usage(matched_lb)
                    if clean_lb_tail.strip():
                        with self._lock:
                            tracker = self._conf_speaker_tracker
                            if tracker is not None:
                                remote_sp, lb_cluster_id, lb_sig = tracker.resolve_loopback_speaker(lb_tail, clean_lb_tail)
                            else:
                                remote_sp = cur_parts[1] if len(cur_parts) >= 2 else "Interlocuteur 2"
                                lb_cluster_id = "spk_1"
                                lb_sig = {}
                            if remote_sp not in self._conf_participants:
                                self._conf_participants.append(remote_sp)
                            self._conf_segments.append(
                                {
                                    "id": f"seg_{len(self._conf_segments) + 1}",
                                    "speaker": remote_sp,
                                    "cluster_id": lb_cluster_id,
                                    "voice_sig": lb_sig,
                                    "pitch_hz": float(lb_sig.get("f0_hz") or 0.0),
                                    "start_sec": round(lb_tail_start, 1),
                                    "end_sec": round(lb_tail_start + lb_dur, 1),
                                    "text": clean_lb_tail.strip(),
                                    "source": "loopback",
                                }
                            )

            with self._lock:
                has_streamed = len(self._conf_segments) > 0
            tail_16k = self.recorder.get_last_tail_16k() if has_streamed else audio_16k
            if tail_16k is not None and tail_16k.size >= 2800:
                seg_dur = round(float(tail_16k.size) / 16000.0, 2)
                if seg_dur > 28.0:
                    # Slice long unstreamed audio into 14s-28s speech windows for clean turn-by-turn diarization
                    windows = slice_audio_16k_into_speech_windows(tail_16k)
                    base_offset = self._conf_elapsed_cursor_sec
                    for w_start, w_end, w_chunk in windows:
                        pitch_hz = float(analyze_voice_pitch_signature(w_chunk) or 0.0)
                        w_raw, _ = self.whisper.transcribe(
                            audio_16k=w_chunk,
                            dictionary_items=d_items,
                            language=st_cfg.get("whisper_language", "fr+en"),
                        )
                        if w_raw and w_raw.strip():
                            clean_w, matched_w = apply_deterministic_rules(w_raw.strip(), d_items, snippets)
                            if matched_w:
                                self.db.increment_dictionary_usage(matched_w)
                            if clean_w.strip():
                                with self._lock:
                                    s_sec = round(base_offset + w_start, 1)
                                    e_sec = round(base_offset + w_end, 1)
                                    self._conf_elapsed_cursor_sec = e_sec
                                    tracker = self._conf_speaker_tracker
                                    if was_loopback_active and (not tracker or not tracker.active_speaker):
                                        speaker = cur_parts[0]
                                    else:
                                        speaker = (
                                            tracker.resolve_speaker(pitch_hz, clean_w)
                                            if tracker
                                            else cur_parts[0]
                                        )
                                    if speaker not in self._conf_participants:
                                        self._conf_participants.append(speaker)
                                    self._conf_segments.append(
                                        {
                                            "id": f"seg_{len(self._conf_segments) + 1}",
                                            "speaker": speaker,
                                            "start_sec": s_sec,
                                            "end_sec": e_sec,
                                            "text": clean_w.strip(),
                                            "pitch_hz": pitch_hz,
                                            "source": "mic",
                                        }
                                    )
                else:
                    pitch_hz = float(analyze_voice_pitch_signature(tail_16k) or 0.0)
                    tail_raw, _ = self.whisper.transcribe(
                        audio_16k=tail_16k,
                        dictionary_items=d_items,
                        language=st_cfg.get("whisper_language", "fr+en"),
                    )
                    if tail_raw and tail_raw.strip():
                        clean_tail, matched_w = apply_deterministic_rules(tail_raw.strip(), d_items, snippets)
                        if matched_w:
                            self.db.increment_dictionary_usage(matched_w)
                        if clean_tail.strip():
                            with self._lock:
                                start_s = round(self._conf_elapsed_cursor_sec, 1)
                                end_s = round(max(duration_sec, start_s + seg_dur), 1)
                                self._conf_elapsed_cursor_sec = end_s
                                tracker = self._conf_speaker_tracker
                                if was_loopback_active and (not tracker or not tracker.active_speaker):
                                    speaker = cur_parts[0]
                                else:
                                    speaker = (
                                        tracker.resolve_speaker(pitch_hz, clean_tail)
                                        if tracker
                                        else cur_parts[0]
                                    )
                                if speaker not in self._conf_participants:
                                    self._conf_participants.append(speaker)
                                self._conf_segments.append(
                                    {
                                        "id": f"seg_{len(self._conf_segments) + 1}",
                                        "speaker": speaker,
                                        "start_sec": start_s,
                                        "end_sec": end_s,
                                        "text": clean_tail.strip(),
                                        "pitch_hz": pitch_hz,
                                        "source": "mic",
                                    }
                                )
        except Exception:
            pass
        finally:
            if got_lock:
                self._streaming_asr_lock.release()

        with self._lock:
            self._conf_segments.sort(key=lambda s: float(s.get("start_sec") or 0.0))
            final_segments = list(self._conf_segments)
            final_parts = list(self._conf_participants)
            final_title = self._conf_title
            final_dismissed = list(self._conf_dismissed_suggestions)
            final_bookmarks = list(self._conf_bookmarks)
            self._active_conference_id = None
            self.current_mode = "dictation"
            self.state = "idle"

        existing_conf_row = self.db.get_conference(conf_id) if conf_id else None
        compacted = build_compacted_conference(
            title=final_title,
            participants=final_parts,
            segments=final_segments,
            dictionary_items=d_items,
            duration_sec=duration_sec,
            started_at_iso=existing_conf_row.get("created_at") if existing_conf_row else None,
            dismissed_suggestions=final_dismissed,
            known_voiceprints=self.db.list_speaker_voiceprints(),
            bookmarks=final_bookmarks,
        )
        saved_conf = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": audio_rel_path,
                "duration_sec": duration_sec,
                "word_count": compacted["word_count"],
                "status": "completed",
            }
        )

        # Automatically run AI deep synthesis if segments exist so Mode Compacté has an executive summary
        if final_segments and saved_conf.get("id"):
            try:
                saved_conf = self.enrich_conference_ai(saved_conf["id"])
            except Exception:
                pass

        # The summary is no longer put on the clipboard when a conference ends: that replaced what
        # the user had just copied from the live transcript. It stays one click away in the
        # Conferences tab (copy buttons of the compacted / full views).

        self.ws_manager.broadcast_threadsafe(
            {
                "type": "state_changed",
                "state": "idle",
                "mode": "dictation",
            }
        )
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "conference_completed",
                "conference": saved_conf,
            }
        )
        try:
            self.memory.ensure_index(force_rebuild=True)
        except Exception:
            pass
        if audio_rel_path and bool(st_cfg.get("audio_opus_compression", True)):
            def _bg_conf_opus(rel_c: str, cid_val: Optional[str]) -> None:
                new_rel = compress_single_audio_record(self.db, rel_c)
                if new_rel and new_rel != rel_c and cid_val:
                    upd_c = self.db.get_conference(cid_val)
                    if upd_c:
                        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": upd_c})
            threading.Thread(
                target=_bg_conf_opus,
                args=(audio_rel_path, saved_conf.get("id")),
                daemon=True,
                name="OpusCompressConference",
            ).start()
        return saved_conf

    def add_conference_bookmark(
        self,
        conf_id: Optional[str] = None,
        note: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Feature #4 — Signet Vocal / Temps Fort (`⭐ Temps Fort` button on the Conference overlay pill,
        shortcut `Alt+B`, or voice command « Marque ce moment »):
        Records a timestamped bookmark in the active (or specified) conference.
        """
        import uuid

        with self._lock:
            target_id = conf_id or self._active_conference_id
            is_live = target_id is not None and target_id == self._active_conference_id
            if is_live:
                cur_sec = float(self.recorder.get_recording_duration_sec() or self._conf_elapsed_cursor_sec or 0.0)
                last_seg = self._conf_segments[-1] if self._conf_segments else None
            else:
                cur_sec = 0.0
                last_seg = None

        if not target_id:
            return {"ok": False, "reason": "no_active_conference"}

        existing = self.db.get_conference(target_id)
        if not existing:
            return {"ok": False, "reason": "conference_not_found"}

        if not is_live:
            segs = existing.get("segments") or []
            last_seg = segs[-1] if segs else None
            cur_sec = float(existing.get("duration_sec") or 0.0)

        mm = int(max(0.0, cur_sec) // 60)
        ss = int(max(0.0, cur_sec) % 60)
        ts_label = f"{mm:02d}:{ss:02d}"
        auto_note = (note or "").strip()
        if not auto_note:
            if last_seg and (last_seg.get("text") or "").strip():
                sp = last_seg.get("speaker") or "Intervenant"
                snippet = (last_seg.get("text") or "").strip()[:110]
                auto_note = f"{sp} : « {snippet} »"
            else:
                auto_note = f"Temps fort marqué à {ts_label}"

        bookmark = {
            "id": f"bm_{uuid.uuid4().hex[:8]}",
            "timestamp_sec": round(cur_sec, 1),
            "timestamp_label": ts_label,
            "note": auto_note,
            "speaker": (last_seg or {}).get("speaker") or "",
            "created_at": time.strftime("%H:%M:%S"),
        }

        with self._lock:
            if is_live:
                self._conf_bookmarks.append(bookmark)

        comp_data = dict(existing.get("compacted_data") or {})
        bms = list(comp_data.get("bookmarks") or [])
        bms.append(bookmark)
        comp_data["bookmarks"] = bms

        saved = self.db.upsert_conference(
            {
                "id": target_id,
                "title": existing["title"],
                "participants": existing["participants"],
                "segments": existing["segments"],
                "full_transcript": existing["full_transcript"],
                "compacted_summary": existing["compacted_summary"],
                "compacted_data": comp_data,
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": existing.get("word_count", 0),
                "status": existing.get("status", "recording" if is_live else "completed"),
            }
        )
        self.ws_manager.broadcast_threadsafe(
            {
                "type": "conference_bookmark_added",
                "conference_id": target_id,
                "bookmark": bookmark,
                "conference": saved,
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return {"ok": True, "conference_id": target_id, "bookmark": bookmark, "conference": saved}

    def delete_conference_bookmark(self, conf_id: str, bookmark_id: str) -> Dict[str, Any]:
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")
        with self._lock:
            if self._active_conference_id == conf_id:
                self._conf_bookmarks = [b for b in self._conf_bookmarks if b.get("id") != bookmark_id]

        comp_data = dict(existing.get("compacted_data") or {})
        comp_data["bookmarks"] = [
            b for b in list(comp_data.get("bookmarks") or []) if b.get("id") != bookmark_id
        ]
        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": existing["title"],
                "participants": existing["participants"],
                "segments": existing["segments"],
                "full_transcript": existing["full_transcript"],
                "compacted_summary": existing["compacted_summary"],
                "compacted_data": comp_data,
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": existing.get("word_count", 0),
                "status": existing.get("status", "completed"),
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def create_conference_from_text(
        self,
        title: str,
        participants: List[str],
        raw_transcript: str,
    ) -> Dict[str, Any]:
        """
        Parses a raw or pasted transcript (with optional `Speaker: ...` or `[MM:SS] Speaker: ...` lines)
        and builds both the Mode Entier and Mode Compacté conference entry.
        """
        import re as _re

        d_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        clean_parts = [p.strip() for p in (participants or []) if p and p.strip()]
        if not clean_parts:
            clean_parts = [self.get_user_self_label(), "Interlocuteur 2"]

        lines = [ln.strip() for ln in (raw_transcript or "").splitlines() if ln.strip()]
        segments: List[Dict[str, Any]] = []
        cursor_sec = 0.0
        speaker_line_re = _re.compile(
            r"^(?:\[(\d{1,2}):(\d{2})\]\s*)?(?:\*\*|\[)?([A-Za-zÀ-ÿ0-9 _.-]{2,28}?)(?:\*\*|\])?\s*:\s+(.+)$"
        )
        for idx, ln in enumerate(lines):
            m = speaker_line_re.match(ln)
            if m:
                mm, ss, sp_name, body = m.group(1), m.group(2), m.group(3).strip(), m.group(4).strip()
                if mm is not None and ss is not None:
                    start_s = float(int(mm) * 60 + int(ss))
                else:
                    start_s = cursor_sec
                if sp_name not in clean_parts:
                    clean_parts.append(sp_name)
            else:
                sp_name = clean_parts[idx % len(clean_parts)]
                body = ln
                start_s = cursor_sec

            clean_body, _ = apply_deterministic_rules(body, d_items, snippets)
            est_dur = max(3.0, round(len(clean_body.split()) / 2.6, 1))
            end_s = round(start_s + est_dur, 1)
            cursor_sec = end_s
            segments.append(
                {
                    "id": f"seg_{idx + 1}",
                    "speaker": sp_name,
                    "start_sec": round(start_s, 1),
                    "end_sec": end_s,
                    "text": clean_body,
                }
            )

        compacted = build_compacted_conference(
            title=title,
            participants=clean_parts,
            segments=segments,
            dictionary_items=d_items,
            duration_sec=cursor_sec,
            known_voiceprints=self.db.list_speaker_voiceprints(),
        )
        saved = self.db.upsert_conference(
            {
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "duration_sec": cursor_sec,
                "word_count": compacted["word_count"],
                "status": "completed",
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def update_conference(self, conf_id: str, updates: Dict[str, Any]) -> Dict[str, Any]:
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")

        title = updates.get("title") if updates.get("title") is not None else existing["title"]
        participants = list(updates.get("participants") if updates.get("participants") is not None else existing["participants"])
        segments = list(updates.get("segments") if updates.get("segments") is not None else existing["segments"])

        # Handle speaker rename across all segments & participant list
        rename_map = updates.get("rename_speaker")
        if isinstance(rename_map, dict):
            old_sp = (rename_map.get("old") or "").strip()
            new_sp = (rename_map.get("new") or "").strip()
            if old_sp and new_sp and old_sp != new_sp:
                participants = [new_sp if p == old_sp else p for p in participants]
                if new_sp not in participants:
                    participants.append(new_sp)
                for seg in segments:
                    if seg.get("speaker") == old_sp:
                        seg["speaker"] = new_sp

        # Deduplicate participants while preserving order
        dedup_parts: List[str] = []
        for p in participants:
            if p and p.strip() and p.strip() not in dedup_parts:
                dedup_parts.append(p.strip())

        d_items = self.db.list_dictionary()
        prev_dismissed = list((existing.get("compacted_data") or {}).get("dismissed_suggestions") or [])
        prev_bookmarks = list((existing.get("compacted_data") or {}).get("bookmarks") or [])
        compacted = build_compacted_conference(
            title=title,
            participants=dedup_parts,
            segments=segments,
            dictionary_items=d_items,
            duration_sec=float(existing.get("duration_sec") or 0.0),
            started_at_iso=existing.get("created_at"),
            dismissed_suggestions=prev_dismissed,
            known_voiceprints=self.db.list_speaker_voiceprints(),
            bookmarks=prev_bookmarks,
        )
        compacted["compacted_data"]["dismissed_suggestions"] = prev_dismissed
        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": title.strip() or compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": compacted["word_count"],
                "status": existing.get("status", "completed"),
                "human_notes": updates.get("human_notes") if updates.get("human_notes") is not None else existing.get("human_notes", ""),
                "granola_summary": updates.get("granola_summary") if updates.get("granola_summary") is not None else existing.get("granola_summary", ""),
            }
        )
        try:
            self.memory.ensure_index(force_rebuild=True)
        except Exception:
            pass
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def save_conference_human_notes(self, conf_id: str, human_notes: str) -> Dict[str, Any]:
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")
        saved = self.db.upsert_conference(
            {
                **existing,
                "id": conf_id,
                "human_notes": human_notes or "",
            }
        )
        try:
            self.memory.ensure_index(force_rebuild=True)
        except Exception:
            pass
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def enrich_conference_hybrid_notes(self, conf_id: str, human_notes_override: Optional[str] = None) -> Dict[str, Any]:
        """
        Hybrid notes (the user's notes + AI evidence from the transcript):
        Merges the user's shorthand bullets (`human_notes`) as the structural spine with exact `[MM:SS]`
        speaker facts & quotes from the recorded transcript.
        """
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")
        notes_text = (
            human_notes_override
            if human_notes_override is not None
            else (existing.get("human_notes") or "")
        ).strip()
        if not notes_text:
            raise HTTPException(
                status_code=400,
                detail="Écris d'abord quelques notes ou puces rapides à fusionner avec la transcription.",
            )
        sys_p, usr_p = build_hybrid_notes_prompts(existing, notes_text)
        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        hybrid_md = ""
        try:
            out_txt, _, _, _ = self.llm.generate_structured_text(
                system_prompt=sys_p,
                user_prompt=usr_p,
                settings=settings,
                api_keys=api_keys,
                max_tokens=1600,
            )
            if out_txt and len(out_txt.strip()) >= 20:
                hybrid_md = out_txt.strip()
        except Exception:
            pass
        if not hybrid_md:
            hybrid_md = build_hybrid_notes_fallback(existing, notes_text)

        saved = self.db.upsert_conference(
            {
                **existing,
                "id": conf_id,
                "human_notes": notes_text,
                "granola_summary": hybrid_md,
            }
        )
        try:
            self.memory.ensure_index(force_rebuild=True)
        except Exception:
            pass
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def confirm_conference_speaker(
        self,
        conf_id: str,
        old_speaker: str,
        new_name: str,
        cluster_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Confirms a speaker identity suggestion (e.g. renaming `Interlocuteur 2` / `spk_1` -> `Marc`):
        - Updates all matching segments in the saved conference (and live `_conf_segments` if active)
        - Updates `ConferenceSpeakerTracker` so future segments from that voice cluster automatically
          use the confirmed name (`Marc`)
        - Persists the speaker's acoustic signature in `speaker_voiceprints` (Feature #2: Voiceprint Memory)
        - Also adds the confirmed first name to the Personal Dictionary (`category="personal"`)
        """
        clean_old = (old_speaker or "").strip()
        clean_new = (new_name or "").strip()
        if not clean_new:
            raise HTTPException(status_code=400, detail="Nom d'interlocuteur invalide.")

        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")

        # Update live recording state if this conference is currently recording
        with self._lock:
            if self._active_conference_id == conf_id:
                self._conf_participants = [
                    clean_new if p == clean_old else p for p in self._conf_participants
                ]
                if clean_new not in self._conf_participants:
                    self._conf_participants.append(clean_new)
                for seg in self._conf_segments:
                    if seg.get("speaker") == clean_old or (cluster_id and seg.get("cluster_id") == cluster_id):
                        seg["speaker"] = clean_new
                if self._conf_speaker_tracker is not None:
                    self._conf_speaker_tracker.confirm_cluster_name(cluster_id, clean_old, clean_new)

        # Update stored conference segments & participants
        participants = [clean_new if p == clean_old else p for p in list(existing.get("participants") or [])]
        if clean_new not in participants:
            participants.append(clean_new)
        dedup_parts: List[str] = []
        for p in participants:
            if p and p.strip() and p.strip() not in dedup_parts:
                dedup_parts.append(p.strip())

        segments = []
        f0_vals: List[float] = []
        cent_vals: List[float] = []
        low_vals: List[float] = []
        emb_vecs: List[np.ndarray] = []
        emb_kind = ""
        for seg in list(existing.get("segments") or []):
            s_copy = dict(seg)
            if s_copy.get("speaker") == clean_old or (cluster_id and s_copy.get("cluster_id") == cluster_id):
                s_copy["speaker"] = clean_new
            if s_copy.get("speaker") == clean_new:
                vsig = s_copy.get("voice_sig") or {}
                f0 = float(vsig.get("f0_hz") or s_copy.get("pitch_hz") or 0.0)
                if f0 > 55.0:
                    f0_vals.append(f0)
                if float(vsig.get("centroid_hz") or 0.0) > 100.0:
                    cent_vals.append(float(vsig["centroid_hz"]))
                if float(vsig.get("low_ratio") or 0.0) > 0.01:
                    low_vals.append(float(vsig["low_ratio"]))
                e_arr = parse_embedding_json(vsig.get("embedding"))
                mk = str(vsig.get("model_kind") or "")
                if e_arr is not None and mk:
                    if not emb_vecs or (e_arr.size == emb_vecs[0].size and mk == emb_kind):
                        emb_vecs.append(e_arr)
                        emb_kind = mk
            segments.append(s_copy)

        # Save acoustic + neural voiceprint into SQLite (`speaker_voiceprints`) for cross-conference recognition
        if f0_vals or emb_vecs:
            try:
                med_f0 = float(np.median(f0_vals)) if f0_vals else 145.0
                med_cent = float(np.median(cent_vals)) if cent_vals else 1400.0
                med_low = float(np.median(low_vals)) if low_vals else 0.55
                avg_emb_list = (
                    [round(float(x), 5) for x in l2_normalize(np.mean(np.stack(emb_vecs, axis=0), axis=0))]
                    if emb_vecs
                    else None
                )
                vp_saved = self.db.upsert_speaker_voiceprint(
                    speaker_name=clean_new,
                    f0_hz=med_f0,
                    centroid_hz=med_cent,
                    low_ratio=med_low,
                    embedding=avg_emb_list,
                    model_kind=emb_kind,
                )
                if self._conf_speaker_tracker is not None:
                    self._conf_speaker_tracker.set_known_voiceprints(self.db.list_speaker_voiceprints())
                self.ws_manager.broadcast_threadsafe(
                    {"type": "voiceprints_updated", "voiceprint": vp_saved}
                )
            except Exception:
                pass

        # Save confirmed name in personal lexicon so Whisper & LLM always spell it right
        try:
            self.db.upsert_dictionary_word(
                word=clean_new,
                replacement=None,
                category="personal",
                source="speaker_diarization",
            )
        except Exception:
            pass

        d_items = self.db.list_dictionary()
        prev_dismissed = list((existing.get("compacted_data") or {}).get("dismissed_suggestions") or [])
        prev_bookmarks = list((existing.get("compacted_data") or {}).get("bookmarks") or [])
        compacted = build_compacted_conference(
            title=existing["title"],
            participants=dedup_parts,
            segments=segments,
            dictionary_items=d_items,
            duration_sec=float(existing.get("duration_sec") or 0.0),
            started_at_iso=existing.get("created_at"),
            dismissed_suggestions=prev_dismissed,
            known_voiceprints=self.db.list_speaker_voiceprints(),
            bookmarks=prev_bookmarks,
        )
        compacted["compacted_data"]["dismissed_suggestions"] = prev_dismissed
        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": compacted["word_count"],
                "status": existing.get("status", "completed"),
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def dismiss_conference_speaker_suggestion(
        self,
        conf_id: str,
        suggested_name: str,
        target_speaker: Optional[str] = None,
    ) -> Dict[str, Any]:
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")

        key_low = (suggested_name or "").strip().lower()
        pair_key = f"{(target_speaker or '').strip()}:{key_low}"
        with self._lock:
            if self._active_conference_id == conf_id:
                for k in (key_low, pair_key):
                    if k and k not in self._conf_dismissed_suggestions:
                        self._conf_dismissed_suggestions.append(k)

        prev_dismissed = list((existing.get("compacted_data") or {}).get("dismissed_suggestions") or [])
        prev_bookmarks = list((existing.get("compacted_data") or {}).get("bookmarks") or [])
        for k in (key_low, pair_key):
            if k and k not in prev_dismissed:
                prev_dismissed.append(k)

        d_items = self.db.list_dictionary()
        compacted = build_compacted_conference(
            title=existing["title"],
            participants=existing["participants"],
            segments=existing["segments"],
            dictionary_items=d_items,
            duration_sec=float(existing.get("duration_sec") or 0.0),
            started_at_iso=existing.get("created_at"),
            dismissed_suggestions=prev_dismissed,
            known_voiceprints=self.db.list_speaker_voiceprints(),
            bookmarks=prev_bookmarks,
        )
        compacted["compacted_data"]["dismissed_suggestions"] = prev_dismissed
        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": compacted["word_count"],
                "status": existing.get("status", "completed"),
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def enrich_conference_ai(self, conf_id: str) -> Dict[str, Any]:
        """
        Runs an optional deep LLM synthesis over the entire conference transcript to enrich
        `compacted_summary` and `compacted_data` while always falling back gracefully to the
        deterministic compacted conference if offline or quota-limited.
        """
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")

        d_items = self.db.list_dictionary()
        prev_dismissed = list((existing.get("compacted_data") or {}).get("dismissed_suggestions") or [])
        prev_bookmarks = list((existing.get("compacted_data") or {}).get("bookmarks") or [])
        compacted = build_compacted_conference(
            title=existing["title"],
            participants=existing["participants"],
            segments=existing["segments"],
            dictionary_items=d_items,
            duration_sec=float(existing.get("duration_sec") or 0.0),
            started_at_iso=existing.get("created_at"),
            dismissed_suggestions=prev_dismissed,
            known_voiceprints=self.db.list_speaker_voiceprints(),
            bookmarks=prev_bookmarks,
        )

        # Try LLM enrichment if available (DeepSeek, Gemini, Claude, OpenAI, or Local Ollama)
        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        sys_prompt, usr_prompt = build_conference_llm_prompt(
            title=compacted["title"],
            participants=compacted["participants"],
            full_transcript=compacted["full_transcript"],
        )
        ai_markdown, _, _, _ = self.llm.generate_structured_text(
            system_prompt=sys_prompt,
            user_prompt=usr_prompt,
            settings=settings,
            api_keys=api_keys,
            max_tokens=1600,
        )

        if ai_markdown and len(ai_markdown.strip()) > 60:
            compacted = merge_ai_synthesis_into_compacted(
                ai_response=ai_markdown,
                compacted=compacted,
                participants=compacted["participants"],
                started_at_iso=existing.get("created_at"),
            )

        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": compacted["word_count"],
                "status": "completed",
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def reconstruct_conference_from_audio(
        self,
        conf_id: str,
        existing_raw_text: Optional[str] = None,
        audio_path_override: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Reconstructs a conference's full timestamped speaker segments (`Mode Entier`) and structured
        synthesis (`Mode Compacté`) directly from its saved WAV file (and/or an already-transcribed
        `existing_raw_text`).
        """
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")

        audio_rel = audio_path_override or existing.get("audio_path")
        participants = existing.get("participants") or ["Vous", "Interlocuteur 2"]
        d_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        st_cfg = self.db.get_settings()

        audio_f32: Optional[np.ndarray] = None
        duration_sec = float(existing.get("duration_sec") or 0.0)

        if audio_rel:
            wav_file = DATA_DIR / audio_rel
            if wav_file.exists():
                audio_f32 = load_audio_16k_any(wav_file)
                duration_sec = round(float(audio_f32.size) / 16000.0, 1)

        segments: List[Dict[str, Any]] = []
        if existing_raw_text and existing_raw_text.strip():
            segments = segment_transcript_with_audio_diarization(
                raw_text=existing_raw_text,
                audio_16k=audio_f32,
                duration_sec=duration_sec,
                participants=participants,
                dictionary_items=d_items,
            )
        elif audio_f32 is not None and audio_f32.size >= 3200:
            windows = slice_audio_16k_into_speech_windows(audio_f32, min_window_sec=14.0, max_window_sec=28.0)
            tracker = ConferenceSpeakerTracker(participants)
            for idx, (w_start, w_end, w_chunk) in enumerate(windows):
                pitch_hz = float(analyze_voice_pitch_signature(w_chunk) or 0.0)
                w_raw, _ = self.whisper.transcribe(
                    audio_16k=w_chunk,
                    dictionary_items=d_items,
                    language=st_cfg.get("whisper_language", "fr+en"),
                )
                if w_raw and w_raw.strip():
                    clean_w, _ = apply_deterministic_rules(w_raw.strip(), d_items, snippets)
                    if clean_w.strip():
                        speaker = tracker.resolve_speaker(pitch_hz, clean_w)
                        segments.append(
                            {
                                "id": f"seg_{len(segments) + 1}",
                                "timestamp_sec": w_start,
                                "start_sec": w_start,
                                "end_sec": w_end,
                                "speaker": speaker,
                                "text": clean_w.strip(),
                                "pitch_hz": pitch_hz,
                            }
                        )

        compacted = build_compacted_conference(
            title=existing.get("title") or "Conférence",
            participants=participants,
            segments=segments,
            dictionary_items=d_items,
            duration_sec=duration_sec,
            started_at_iso=existing.get("created_at"),
        )
        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": compacted["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": compacted["compacted_summary"],
                "compacted_data": compacted["compacted_data"],
                "audio_path": audio_rel,
                "duration_sec": duration_sec,
                "word_count": compacted["word_count"],
                "status": "completed",
            }
        )
        try:
            saved = self.enrich_conference_ai(conf_id)
        except Exception:
            pass
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def ask_conference_question(self, conf_id: str, question: str) -> Dict[str, Any]:
        """
        Answers any natural-language question or action request about a conference
        (citing exact timestamps `[MM:SS • HH:MM:SS]`), using DeepSeek, Gemini Flash, local Ollama,
        or the deterministic timestamped segment search fallback.
        """
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")
        q_clean = (question or "").strip()
        if not q_clean:
            raise HTTPException(status_code=400, detail="Question vide.")

        t0 = time.perf_counter()
        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        sys_prompt, usr_prompt = build_conference_qa_prompt(existing, q_clean)
        answer_md, prov_name, model_name, _ = self.llm.generate_structured_text(
            system_prompt=sys_prompt,
            user_prompt=usr_prompt,
            settings=settings,
            api_keys=api_keys,
            max_tokens=1024,
        )
        provider_used = f"{prov_name} ({model_name})" if answer_md else "Recherche locale horodatée"

        if not answer_md or len(answer_md.strip()) < 10:
            answer_md = answer_conference_question_fallback(existing, q_clean)
            provider_used = "Recherche locale horodatée"

        latency_ms = int((time.perf_counter() - t0) * 1000)
        return {
            "question": q_clean,
            "answer": answer_md.strip(),
            "provider": provider_used,
            "latency_ms": latency_ms,
        }

    def translate_conference(self, conf_id: str, target_lang: str = "en") -> Dict[str, Any]:
        """
        Translates all segments (and compacted summary) of an existing or live conference into
        `target_lang` ('fr', 'en', 'es', 'de') so the user can toggle between Version Originale,
        Version Traduite, and Bilingue Côte-à-Côte!
        """
        existing = self.db.get_conference(conf_id)
        if not existing:
            raise HTTPException(status_code=404, detail="Conférence introuvable.")

        t_lang = (target_lang or "en").lower().strip()
        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        d_items = self.db.list_dictionary()
        segments = list(existing.get("segments") or [])

        untranslated_why = None
        translated_now = 0
        for seg in segments:
            src_txt = (seg.get("text") or "").strip()
            if not src_txt:
                continue
            if seg.get("translated_text") and seg.get("translated_lang") == t_lang:
                continue
            tr_txt, _, tr_mod, _ = self.llm.translate_text(
                text=src_txt,
                target_lang=t_lang,
                settings=settings,
                api_keys=api_keys,
                dictionary_items=d_items,
            )
            if is_untranslated(tr_mod):
                # Never the original text stored as its own translation. Nothing translated yet (no key, 100 %
                # Local without Ollama): said at once. After a success, a blip leaves this segment for later.
                untranslated_why = tr_mod
                if not translated_now:
                    break
                continue
            if tr_txt and tr_txt.strip():
                seg["translated_text"] = tr_txt.strip()
                seg["translated_lang"] = t_lang
                translated_now += 1
        if untranslated_why and not translated_now:
            raise TranslationUnavailable(untranslated_why)

        compacted = build_compacted_conference(
            title=existing["title"],
            participants=existing["participants"],
            segments=segments,
            dictionary_items=d_items,
            duration_sec=float(existing.get("duration_sec") or 0.0),
            started_at_iso=existing.get("created_at"),
        )

        # Also translate context_overview & compacted_summary if present
        comp_data = dict(existing.get("compacted_data") or compacted["compacted_data"] or {})
        src_summary = existing.get("compacted_summary") or compacted["compacted_summary"] or ""
        if src_summary.strip():
            tr_sum, _, sum_mod, _ = self.llm.translate_text(
                text=src_summary[:3500],
                target_lang=t_lang,
                settings=settings,
                api_keys=api_keys,
                dictionary_items=d_items,
            )
            if tr_sum and tr_sum.strip() and not is_untranslated(sum_mod):
                comp_data["translated_summary"] = tr_sum.strip()
                comp_data["translated_lang"] = t_lang

        saved = self.db.upsert_conference(
            {
                "id": conf_id,
                "title": existing["title"],
                "participants": compacted["participants"],
                "segments": compacted["segments"],
                "full_transcript": compacted["full_transcript"],
                "compacted_summary": existing.get("compacted_summary") or compacted["compacted_summary"],
                "compacted_data": comp_data,
                "audio_path": existing.get("audio_path"),
                "duration_sec": existing.get("duration_sec", 0.0),
                "word_count": compacted["word_count"],
                "status": existing.get("status", "completed"),
            }
        )
        self.ws_manager.broadcast_threadsafe({"type": "conference_updated", "conference": saved})
        return saved

    def transform_prompt_architect(
        self,
        raw_text: str,
        target_ide: str = "antigravity",
        format_style: str = "structured",
        preferred_provider: Optional[str] = None,
        include_workspace_context: bool = True,
        vision_capture: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        """
        Mode Prompt Architect (+ Vision-Aware `Alt+!`): transforms an oral dictation (with self-corrections,
        repetitions, or scattered explanations, plus an optional screen selection rectangle capture + OCR)
        into a structured, copy-ready IDE prompt for Antigravity, Claude Code, or Cursor using DeepSeek,
        Gemini, Claude, OpenAI, or Local Ollama (`qwen2.5:7b`).
        """
        text_in = (raw_text or "").strip()
        if not text_in:
            raise HTTPException(status_code=400, detail="Texte vide.")

        t0 = time.perf_counter()
        settings = self.db.get_settings()
        api_keys = self.db.get_api_keys()
        d_items = self.db.list_dictionary()
        snippets = self.db.list_snippets()
        win_info = self.last_external_win_info or get_active_window_info()
        vc_cfg = settings.get("voice_commands_config") if isinstance(settings.get("voice_commands_config"), dict) else {}

        ax_ctx: List[str] = []
        if include_workspace_context:
            try:
                ax_ctx = extract_window_ax_context(win_info)
            except Exception:
                ax_ctx = []

        cleaned_text, _ = apply_deterministic_rules(
            text_in,
            dictionary_items=d_items,
            snippets=snippets,
            remove_fillers=True,
            win_info=win_info,
            ax_context=ax_ctx,
            voice_commands_config=vc_cfg,
        )

        has_vision = bool(vision_capture and vision_capture.get("ok"))
        ocr_text = str((vision_capture or {}).get("ocr_text") or "").strip()
        v_bounds = (vision_capture or {}).get("bounds") or {}
        img_b64 = (vision_capture or {}).get("image_b64") if has_vision else None

        with self._lock:
            basket_snapshot = list(self.context_basket)

        if has_vision:
            sys_prompt, usr_prompt = build_vision_prompt_architect_prompts(
                raw_dictation=cleaned_text or text_in,
                ocr_text=ocr_text,
                bounds=v_bounds,
                target_ide=target_ide,
                format_style=format_style,
                workspace_context=ax_ctx,
                dictionary_items=d_items,
            )
            if basket_snapshot:
                basket_lines = [
                    f"#### 📋 Bloc #{idx} — {b.get('label', 'Extrait')} ({b.get('app_name', 'Windows')})\n```\n{(b.get('text') or '').strip()[:1500]}\n```"
                    for idx, b in enumerate(basket_snapshot, start=1)
                    if (b.get("text") or "").strip()
                ]
                if basket_lines:
                    usr_prompt = f"{usr_prompt}\n\n<context_basket>\n" + "\n\n".join(basket_lines) + "\n</context_basket>"
        else:
            sys_prompt, usr_prompt = build_prompt_architect_prompts(
                raw_dictation=cleaned_text or text_in,
                target_ide=target_ide,
                format_style=format_style,
                workspace_context=ax_ctx,
                dictionary_items=d_items,
                context_basket=basket_snapshot,
            )

        llm_out, prov_name, model_name, _ = self.llm.generate_structured_text(
            system_prompt=sys_prompt,
            user_prompt=usr_prompt,
            settings=settings,
            api_keys=api_keys,
            preferred_provider=preferred_provider,
            max_tokens=2048,
            image_b64=img_b64,
        )

        if not llm_out or len(llm_out.strip()) < 12:
            fallback_input = cleaned_text or text_in
            if has_vision and ocr_text:
                fallback_input = (
                    f"{fallback_input}\n\n"
                    f"### 🖼️ Contenu extrait du rectangle Vision-Aware ({v_bounds.get('width', 0)}×{v_bounds.get('height', 0)} px)\n"
                    f"```\n{ocr_text[:2500]}\n```"
                )
            final_prompt = build_prompt_architect_fallback(
                cleaned_dictation=fallback_input,
                target_ide=target_ide,
                format_style=format_style,
                workspace_context=ax_ctx,
                context_basket=basket_snapshot,
            )
            prov_label = "Architecte Vision Déterministe Local" if has_vision else "Architecte Déterministe Local"
            model_label = "fallback"
        else:
            final_prompt = llm_out.strip()
            prov_label = prov_name
            model_label = model_name

        latency_ms = int((time.perf_counter() - t0) * 1000)
        res_payload: Dict[str, Any] = {
            "raw_text": text_in,
            "cleaned_text": cleaned_text,
            "structured_prompt": final_prompt,
            "provider": prov_label,
            "model": model_label,
            "latency_ms": latency_ms,
            "workspace_terms": ax_ctx[:16],
            "vision_aware": has_vision,
            "context_basket_count": len(basket_snapshot),
        }
        if has_vision and vision_capture:
            rel_img = None
            saved_p = vision_capture.get("saved_path")
            if saved_p:
                rel_img = f"/vision_captures/{Path(str(saved_p)).name}"
            res_payload["vision_capture"] = {
                "bounds": v_bounds,
                "ocr_text": ocr_text,
                "image_url": rel_img,
                "captured_at": time.strftime("%H:%M:%S"),
            }
            self.last_vision_capture = res_payload
            self.ws_manager.broadcast_threadsafe(
                {"type": "vision_architect_completed", "result": res_payload}
            )
        return res_payload

    def dismiss_call_detection(self, cooldown_sec: int = 900) -> Dict[str, Any]:
        self._call_detect_dismissed_until = time.time() + max(60, cooldown_sec)
        self._detected_call_info = None
        self.ws_manager.broadcast_threadsafe({"type": "call_dismissed"})
        return {"ok": True, "dismissed_until": int(self._call_detect_dismissed_until)}

    def _start_call_detection_monitor(self) -> None:
        """
        Lightweight background monitor that checks every 6 seconds if the user is in an active
        voice/video call (Discord Voice, WhatsApp Call, Zoom Meeting, Google Meet, Microsoft Teams)
        and offers a 1-click prompt to start Mode Conférence.
        """
        import ctypes
        import re as _re

        CALL_TITLE_PATTERNS = [
            (_re.compile(r"(?:Zoom\s+Meeting|Réunion\s+Zoom)", _re.IGNORECASE), "Zoom"),
            (_re.compile(r"Meet\s*[-–]\s*[a-z]{3}-[a-z]{4}-[a-z]{3}", _re.IGNORECASE), "Google Meet"),
            (_re.compile(r"(?:Appel\s+vocal|Appel\s+vidéo|Voice\s+call|Video\s+call|Appel\s+WhatsApp).*WhatsApp|WhatsApp.*(?:Appel|Call)", _re.IGNORECASE), "WhatsApp"),
            (_re.compile(r"(?:Voice\s+Connected|Vocal\s+connecté|Appel\s+en\s+cours).*Discord|Discord.*(?:Voice\s+Connected|Vocal\s+connecté)", _re.IGNORECASE), "Discord"),
            (_re.compile(r"(?:Réunion|Meeting|Appel\s+avec).*Microsoft\s+Teams", _re.IGNORECASE), "Microsoft Teams"),
        ]

        def _scan_active_call_windows() -> Optional[Dict[str, Any]]:
            try:
                if sys.platform == "win32":
                    u32 = ctypes.WinDLL("user32")
                    u32.IsWindowVisible.argtypes = [ctypes.c_void_p]
                    u32.GetWindowTextLengthW.argtypes = [ctypes.c_void_p]
                    u32.GetWindowTextW.argtypes = [ctypes.c_void_p, ctypes.c_wchar_p, ctypes.c_int]
                    found: List[Dict[str, str]] = []
                    WNDENUMPROC = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)

                    def _cb(hwnd: int, _lparam: int) -> bool:
                        if not u32.IsWindowVisible(hwnd):
                            return True
                        length = u32.GetWindowTextLengthW(hwnd)
                        if length <= 2:
                            return True
                        buf = ctypes.create_unicode_buffer(length + 1)
                        u32.GetWindowTextW(hwnd, buf, length + 1)
                        title = buf.value.strip()
                        if not title:
                            return True
                        for pat, app_label in CALL_TITLE_PATTERNS:
                            if pat.search(title):
                                found.append({"app_name": app_label, "window_title": title[:90]})
                                return False
                        return True

                    u32.EnumWindows(WNDENUMPROC(_cb), 0)
                    return found[0] if found else None

                if sys.platform == "darwin":
                    import Quartz
                    win_list = Quartz.CGWindowListCopyWindowInfo(
                        Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
                        Quartz.kCGNullWindowID,
                    ) or []
                    for w in win_list:
                        title = str(w.get("kCGWindowName") or "").strip()
                        owner = str(w.get("kCGWindowOwnerName") or "").strip()
                        combined = f"{title} — {owner}" if title and owner else (title or owner)
                        if len(combined) <= 2:
                            continue
                        for pat, app_label in CALL_TITLE_PATTERNS:
                            if pat.search(combined):
                                return {"app_name": app_label, "window_title": combined[:90]}
                    return None

                if sys.platform.startswith("linux"):
                    import shutil as _shutil
                    import subprocess as _sub
                    if _shutil.which("wmctrl"):
                        out = _sub.check_output(["wmctrl", "-l"], text=True, errors="ignore", timeout=1.5)
                        for line in out.splitlines():
                            parts = line.split(None, 3)
                            title = parts[3].strip() if len(parts) >= 4 else ""
                            if not title:
                                continue
                            for pat, app_label in CALL_TITLE_PATTERNS:
                                if pat.search(title):
                                    return {"app_name": app_label, "window_title": title[:90]}
                    return None
                return None
            except Exception:
                return None

        def _worker() -> None:
            while True:
                time.sleep(6.0)
                try:
                    if self._active_conference_id is not None or self.state != "idle":
                        if self._detected_call_info is not None:
                            self._detected_call_info = None
                            self.ws_manager.broadcast_threadsafe({"type": "call_dismissed"})
                        continue
                    if time.time() < self._call_detect_dismissed_until:
                        continue
                    if not self.db.get_settings().get("auto_detect_calls", True):
                        continue

                    call_match = _scan_active_call_windows()
                    if call_match:
                        if not self._detected_call_info or self._detected_call_info.get("app_name") != call_match["app_name"]:
                            self._detected_call_info = {
                                "app_name": call_match["app_name"],
                                "window_title": call_match["window_title"],
                                "detected_at": int(time.time()),
                            }
                            self._ensure_pill_topmost_win32(click_through=False)
                            self.ws_manager.broadcast_threadsafe(
                                {
                                    "type": "call_detected",
                                    "call": self._detected_call_info,
                                }
                            )
                    else:
                        if self._detected_call_info is not None:
                            self._detected_call_info = None
                            self.ws_manager.broadcast_threadsafe({"type": "call_dismissed"})
                except Exception:
                    pass

        threading.Thread(target=_worker, daemon=True, name="CallDetector").start()


coordinator = KaonaCoordinator()


@asynccontextmanager
async def lifespan(app: FastAPI):
    loop = asyncio.get_running_loop()
    # Written here, after the entry points' "port in use" probe: a duplicate engine that exits
    # must not replace the running engine's token.
    try:
        token_path = engine_security.write_token_file(ENGINE_TOKEN)
        print(f"[Kaona] Jeton local : {token_path}", flush=True)
    except OSError as e:
        print(f"[Kaona] Jeton local non écrit : {e}", flush=True)
    try:
        if bool(coordinator.db.get_settings().get("suite_bridge_enabled", True)):
            manifest_p = coordinator.suite_bridge.write_discovery_manifest(SUITE_TOKEN)
            print(f"[Kaona] Pont Suite Kaona actif : {manifest_p}", flush=True)
    except Exception as e:
        print(f"[Kaona] Manifest Pont Suite non écrit : {e}", flush=True)
    coordinator.startup(loop)
    yield
    coordinator.shutdown()
    coordinator.suite_bridge.remove_discovery_manifest()
    engine_security.remove_token_file(ENGINE_TOKEN)


ENGINE_TOKEN = engine_security.generate_token()
# Jeton distinct, limité aux routes de engine_security.SUITE_SCOPED_PATHS, publié
# dans speech-bridge.json pour les autres apps Kaona (le jeton complet n'y figure plus).
SUITE_TOKEN = engine_security.generate_token()
app = FastAPI(title="Kaona Speech Engine", version=KAONA_VERSION, lifespan=lifespan)


@app.exception_handler(TranslationUnavailable)
async def _translation_unavailable(_request, exc):
    # No key nor Ollama, or the engine did not answer: a plain message, never the source text as its translation.
    from fastapi.responses import JSONResponse

    return JSONResponse(status_code=400, content={"detail": str(exc)})


# CORS limited to the interface's origins (no credentials), and every route,
# /ws and the static mounts behind the local token (engine/security.py). Added after CORS so
# that it is the outer layer.
app.add_middleware(
    CORSMiddleware,
    allow_origins=engine_security.allowed_origins(),
    allow_origin_regex=r"^https?://(127\.0\.0\.1|localhost)(:\d+)?$",
    allow_credentials=False,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["Content-Type", "X-Kaona-Token", "X-Kaona-App", "X-Kaona-Filename", "Authorization"],
)
app.add_middleware(engine_security.EngineAccessMiddleware, token=ENGINE_TOKEN, suite_token=SUITE_TOKEN)

app.mount("/audio", StaticFiles(directory=str(AUDIO_DIR)), name="audio")
app.mount("/vision_captures", StaticFiles(directory=str(VISION_CAPTURES_DIR)), name="vision_captures")


# ------------------------------------------------------------------
# Pydantic Schemas
# ------------------------------------------------------------------
class DictionaryInput(BaseModel):
    word: str
    replacement: Optional[str] = None
    category: str = "personal"


class SnippetInput(BaseModel):
    trigger_phrase: str
    expansion: str
    category: str = "general"


class StyleCreateInput(BaseModel):
    name: str
    description: str = ""
    app_patterns: List[str] = []
    tone_prompt: str = ""
    auto_format_lists: int = 1
    preserve_technical_terms: int = 1
    language: str = "default"


class StyleUpdateInput(BaseModel):
    name: Optional[str] = None
    description: Optional[str] = None
    app_patterns: Optional[List[str]] = None
    tone_prompt: Optional[str] = None
    auto_format_lists: Optional[int] = None
    preserve_technical_terms: Optional[int] = None
    language: Optional[str] = None


class BulkImportInput(BaseModel):
    data: Any = None
    csv: Optional[str] = None
    items: Optional[List[Any]] = None


class ApiKeysInput(BaseModel):
    GEMINI_API_KEY: Optional[str] = None
    XAI_API_KEY: Optional[str] = None
    DEEPSEEK_API_KEY: Optional[str] = None
    ANTHROPIC_API_KEY: Optional[str] = None
    OPENAI_API_KEY: Optional[str] = None


class NoteInput(BaseModel):
    id: Optional[str] = None
    title: Optional[str] = None
    content: str


class HistoryUpdateInput(BaseModel):
    polished_text: str
    learn_diff: bool = True


class ConferenceStartInput(BaseModel):
    title: Optional[str] = "Conférence"
    participants: Optional[List[str]] = None


class ConferenceSpeakerInput(BaseModel):
    speaker: Optional[str] = None


class ConferenceFromTextInput(BaseModel):
    title: Optional[str] = "Conférence"
    participants: Optional[List[str]] = None
    raw_transcript: str


class ConferenceUpdateInput(BaseModel):
    title: Optional[str] = None
    participants: Optional[List[str]] = None
    segments: Optional[List[Dict[str, Any]]] = None
    rename_speaker: Optional[Dict[str, str]] = None
    human_notes: Optional[str] = None
    granola_summary: Optional[str] = None


class ConferenceHumanNotesInput(BaseModel):
    human_notes: str = ""


class ConferenceHybridNotesInput(BaseModel):
    human_notes: Optional[str] = None


class ConferenceQuestionInput(BaseModel):
    question: str


class ConferenceTranslateInput(BaseModel):
    target_lang: str = "en"


class PromptArchitectInput(BaseModel):
    raw_text: str
    target_ide: str = "antigravity"
    format_style: str = "structured"
    preferred_provider: Optional[str] = None
    include_workspace_context: bool = True
    use_last_vision_capture: bool = False


class ConferenceExportInput(BaseModel):
    export_format: str = "md_complete"
    include_timestamps: bool = True
    lang_mode: str = "bilingual"
    include_compacted: bool = True
    include_full: bool = True


class VisionBoundsInput(BaseModel):
    x: Optional[int] = None
    y: Optional[int] = None
    width: Optional[int] = None
    height: Optional[int] = None
    scale_factor: Optional[float] = None


class QuickRephraseInput(BaseModel):
    text: Optional[str] = None


class ConfirmSpeakerInput(BaseModel):
    old_speaker: str
    new_name: str
    cluster_id: Optional[str] = None


class DismissSpeakerSuggestionInput(BaseModel):
    suggested_name: str
    target_speaker: Optional[str] = None


class SelectRephraseVersionInput(BaseModel):
    version_pos: int


class ConferenceBookmarkInput(BaseModel):
    conference_id: Optional[str] = None
    note: Optional[str] = None


class ContextBasketAddInput(BaseModel):
    text: Optional[str] = None
    label: Optional[str] = None


class EmailReplyCaptureInput(BaseModel):
    email_text: Optional[str] = None


class EmailReplyGenerateInput(BaseModel):
    email_text: str = ""
    user_instructions: str = ""
    tone: str = "professional"
    reply_intent: str = "auto"
    sender_name: str = ""
    subject: str = ""
    auto_paste: bool = False
    preferred_provider: Optional[str] = None
    preferred_model: Optional[str] = None


class EmailReplyPasteInput(BaseModel):
    reply_text: str


def _sync_os_startup_entry(enabled: bool, start_minimized: bool = True) -> bool:
    """
    Synchronizes 'Open at login' (`open_at_login`) and `start_minimized` across Windows,
    macOS, and Ubuntu/Linux for both packaged installers and local dev checkouts.
    """
    if is_windows_store():
        # Microsoft Store build: the packaged exe cannot be started from a Startup shortcut, and
        # start-up apps are Windows' choice (Settings > Apps > Startup). Never write one.
        return False
    try:
        if sys.platform == "win32":
            startup_dir = Path(os.environ.get("APPDATA", "")) / "Microsoft" / "Windows" / "Start Menu" / "Programs" / "Startup"
            legacy_lnk = startup_dir / ("Kaona " + "Flow.lnk")
            new_lnk = startup_dir / "Kaona Speech.lnk"
            if not enabled:
                for p in (legacy_lnk, new_lnk):
                    if p.exists():
                        p.unlink(missing_ok=True)
                return False
            # Resolve packaged Kaona Speech.exe first, then fall back to dev .vbs launcher
            packaged_candidates = [
                ROOT_DIR.parent.parent / "Kaona Speech.exe",
                ROOT_DIR.parent / "Kaona Speech.exe",
                Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Kaona Speech" / "Kaona Speech.exe",
                Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "Kaona Speech" / "Kaona Speech.exe",
            ]
            exe_target = next((c for c in packaged_candidates if c.exists()), None)
            import pythoncom
            import win32com.client
            pythoncom.CoInitialize()
            try:
                shell = win32com.client.Dispatch("WScript.Shell")
                if legacy_lnk.exists():
                    legacy_lnk.unlink(missing_ok=True)
                shortcut = shell.CreateShortCut(str(new_lnk))
                if exe_target is not None:
                    shortcut.TargetPath = str(exe_target)
                    shortcut.Arguments = "--silent" if start_minimized else ""
                    shortcut.WorkingDirectory = str(exe_target.parent)
                else:
                    shortcut.TargetPath = str(ROOT_DIR / "Lancer Kaona Speech (Silencieux).vbs")
                    shortcut.Arguments = "--silent" if start_minimized else ""
                    shortcut.WorkingDirectory = str(ROOT_DIR)
                shortcut.Description = "Kaona Speech - Dictée Vocale IA Hybride"
                shortcut.save()
            finally:
                try:
                    pythoncom.CoUninitialize()
                except Exception:
                    pass
            return True

        if sys.platform == "darwin":
            plist_dir = Path.home() / "Library" / "LaunchAgents"
            plist_path = plist_dir / "com.kaona.speech.plist"
            if not enabled:
                plist_path.unlink(missing_ok=True)
                return False
            plist_dir.mkdir(parents=True, exist_ok=True)
            app_bin = Path("/Applications/Kaona Speech.app/Contents/MacOS/Kaona Speech")
            user_app_bin = Path.home() / "Applications" / "Kaona Speech.app" / "Contents" / "MacOS" / "Kaona Speech"
            chosen_bin = app_bin if app_bin.exists() else (user_app_bin if user_app_bin.exists() else None)
            silent_tag = "\n        <string>--silent</string>" if start_minimized else ""
            if chosen_bin is not None:
                prog_args = f"<string>{chosen_bin}</string>{silent_tag}"
            else:
                open_args = "\n        <string>--args</string>\n        <string>--silent</string>" if start_minimized else ""
                prog_args = f"<string>/usr/bin/open</string>\n        <string>-a</string>\n        <string>Kaona Speech</string>{open_args}"
            plist_xml = (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
                '<plist version="1.0">\n'
                '<dict>\n'
                '    <key>Label</key>\n'
                '    <string>com.kaona.speech</string>\n'
                '    <key>ProgramArguments</key>\n'
                '    <array>\n'
                f'        {prog_args}\n'
                '    </array>\n'
                '    <key>RunAtLoad</key>\n'
                '    <true/>\n'
                '</dict>\n'
                '</plist>\n'
            )
            plist_path.write_text(plist_xml, encoding="utf-8")
            return True

        if sys.platform.startswith("linux"):
            autostart_dir = Path(os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")) / "autostart"
            desktop_path = autostart_dir / "kaona-speech.desktop"
            if not enabled:
                desktop_path.unlink(missing_ok=True)
                return False
            autostart_dir.mkdir(parents=True, exist_ok=True)
            linux_candidates = [
                Path("/opt/Kaona Speech/kaona-speech"),
                Path("/usr/bin/kaona-speech"),
                Path.home() / ".local" / "bin" / "kaona-speech",
            ]
            exec_bin = next((str(c) for c in linux_candidates if c.exists()), "kaona-speech")
            arg_str = " --silent" if start_minimized else ""
            exec_line = f'"{exec_bin}"{arg_str}' if " " in exec_bin else f"{exec_bin}{arg_str}"
            desktop_txt = (
                "[Desktop Entry]\n"
                "Type=Application\n"
                "Name=Kaona Speech\n"
                "Comment=Kaona Speech - Hybrid AI Voice Dictation\n"
                f"Exec={exec_line}\n"
                "Icon=kaona-speech\n"
                "Terminal=false\n"
                "StartupNotify=false\n"
                "X-GNOME-Autostart-enabled=true\n"
            )
            desktop_path.write_text(desktop_txt, encoding="utf-8")
            return True
        return False
    except Exception:
        return False


_sync_windows_startup_shortcut = _sync_os_startup_entry


_wispr_running_cache_ts: float = 0.0
_wispr_running_cache_val: bool = False


def _check_wispr_flow_running(force: bool = False) -> bool:
    global _wispr_running_cache_ts, _wispr_running_cache_val
    now = time.monotonic()
    if not force and (now - _wispr_running_cache_ts) < 15.0:
        return _wispr_running_cache_val
    try:
        import subprocess
        if sys.platform == "win32":
            out = subprocess.check_output(
                ["tasklist", "/FI", "IMAGENAME eq Wispr Flow.exe", "/NH"],
                creationflags=0x08000000,
                text=True,
                errors="ignore",
            )
            _wispr_running_cache_val = "wispr flow.exe" in out.lower()
        elif sys.platform == "darwin":
            res = subprocess.run(["pgrep", "-f", "Wispr Flow"], capture_output=True, timeout=1.5)
            _wispr_running_cache_val = res.returncode == 0
        else:
            _wispr_running_cache_val = False
    except Exception:
        _wispr_running_cache_val = False
    _wispr_running_cache_ts = now
    return _wispr_running_cache_val


def _apply_pill_screen_capture_affinity_win32(hide_in_capture: bool) -> None:
    if sys.platform != "win32":
        return
    try:
        import ctypes
        u32 = ctypes.windll.user32
        pill_hwnd = u32.FindWindowW(None, "KaonaSpeechPillOverlay")
        if pill_hwnd:
            # WDA_EXCLUDEFROMCAPTURE = 0x00000011, WDA_NONE = 0x00000000
            u32.SetWindowDisplayAffinity(pill_hwnd, 0x00000011 if hide_in_capture else 0x00000000)
    except Exception:
        pass


# ------------------------------------------------------------------
# WebSocket
# ------------------------------------------------------------------
@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
    await coordinator.ws_manager.connect(websocket)
    try:
        recs = coordinator.list_offered_recoverable_dictations(limit=5)
        await websocket.send_json(
            {
                "type": "connected",
                "state": coordinator.state,
                "mode": coordinator.current_mode,
                "audio": coordinator.recorder.get_status(),
                "whisper": coordinator.whisper.get_status(),
                "settings": coordinator.db.get_settings(),
                "detected_system_language": detect_system_ui_language(),
                "recoverable": recs[0] if recs else None,
                "detected_call": coordinator._detected_call_info,
            }
        )
        while True:
            msg = await websocket.receive_json()
            action = msg.get("action")
            if action == "start_dictation":
                await asyncio.to_thread(coordinator.start_dictation, msg.get("mode", "dictation"))
            elif action == "stop_dictation":
                await asyncio.to_thread(coordinator.stop_dictation_and_inject)
            elif action == "cancel_dictation":
                await asyncio.to_thread(coordinator.cancel_dictation)
            elif action == "toggle_handsfree":
                await asyncio.to_thread(coordinator.toggle_handsfree)
            elif action == "retrieve_dictation":
                await asyncio.to_thread(
                    coordinator.retrieve_recoverable_dictation,
                    msg.get("id", "latest"),
                    bool(msg.get("inject", True)),
                )
    except WebSocketDisconnect:
        coordinator.ws_manager.disconnect(websocket)
    except Exception:
        coordinator.ws_manager.disconnect(websocket)


def _get_win32_desktop_name() -> str:
    if sys.platform != "win32":
        return "default"
    try:
        import ctypes
        u32 = ctypes.windll.user32
        k32 = ctypes.windll.kernel32
        u32.GetThreadDesktop.argtypes = [ctypes.c_uint32]
        u32.GetThreadDesktop.restype = ctypes.c_void_p
        h_desk = u32.GetThreadDesktop(k32.GetCurrentThreadId())
        if not h_desk:
            return "Default"
        buf = ctypes.create_unicode_buffer(256)
        needed = ctypes.c_uint32(0)
        # UOI_NAME = 2
        if u32.GetUserObjectInformationW(ctypes.c_void_p(h_desk), 2, buf, 512, ctypes.byref(needed)):
            return buf.value or "Default"
    except Exception:
        pass
    return "Default"


_CURRENT_WIN32_DESKTOP = _get_win32_desktop_name()


# ------------------------------------------------------------------
# REST Endpoints
# ------------------------------------------------------------------
@app.get("/api/status")
async def get_status():
    settings = coordinator.db.get_settings()
    raw_keys = coordinator.db.get_api_keys()
    return {
        "state": coordinator.state,
        "mode": coordinator.current_mode,
        "engine_pid": os.getpid(),
        "win32_desktop": _CURRENT_WIN32_DESKTOP,
        "audio": coordinator.recorder.get_status(),
        "loopback": coordinator.loopback_recorder.get_status(),
        "whisper": coordinator.whisper.get_status(),
        "ollama": coordinator.llm.get_ollama_status(),
        "llm_status": coordinator.llm.get_llm_status(settings, raw_keys),
        "settings": settings,
        "detected_system_language": detect_system_ui_language(),
        "api_keys": coordinator.db.get_masked_api_keys(),
        "active_window": get_active_window_info(),
        "detected_call": coordinator._detected_call_info,
        "context_basket_count": len(coordinator.context_basket),
        "voiceprints_count": len(coordinator.db.list_speaker_voiceprints()),
        "suite_bridge": coordinator.suite_bridge.get_bridge_status(
            coordinator.whisper,
            getattr(coordinator.voice_companion, "voice_cloner", None),
            settings,
        ),
        "studio_voice": coordinator.studio_voice.get_status(
            active_mic_name=(coordinator.recorder.get_status().get("active_device") or {}).get("name"),
            settings=settings,
        ),
        "mobile_gateway_running": coordinator.mobile_gateway.is_running(),
        "uipi_bridge": get_uipi_bridge_status(),
        "diarization": speaker_diarizer.get_status(),
    }


@app.post("/api/engine/shutdown")
async def api_engine_shutdown():
    """Cleanly shut down this engine instance (loopback + X-Kaona-Token required)
    when the interactive desktop app needs to replace an orphaned background/sandbox instance."""
    def _terminate_self() -> None:
        time.sleep(0.15)
        try:
            coordinator.shutdown()
        except Exception:
            pass
        try:
            coordinator.suite_bridge.remove_discovery_manifest()
        except Exception:
            pass
        try:
            engine_security.remove_token_file(ENGINE_TOKEN)
        except Exception:
            pass
        os._exit(0)

    threading.Thread(target=_terminate_self, daemon=True).start()
    return {"ok": True, "shutting_down": True, "pid": os.getpid()}


@app.post("/api/dictation/start")
async def api_start_dictation(mode: str = "dictation"):
    return await asyncio.to_thread(coordinator.start_dictation, mode)


@app.post("/api/dictation/stop")
async def api_stop_dictation():
    return await asyncio.to_thread(coordinator.stop_dictation_and_inject)


@app.post("/api/dictation/cancel")
async def api_cancel_dictation():
    return await asyncio.to_thread(coordinator.cancel_dictation)


@app.get("/api/recovery")
async def api_list_recovery(limit: int = 15):
    return coordinator.list_offered_recoverable_dictations(limit=limit)


@app.post("/api/recovery/{rec_id}/retrieve")
async def api_retrieve_dictation(rec_id: str, inject: bool = False):
    return await asyncio.to_thread(coordinator.retrieve_recoverable_dictation, rec_id, inject)


@app.delete("/api/recovery/{rec_id}")
async def api_delete_recovery(rec_id: str):
    ok = coordinator.db.delete_recoverable_dictation(rec_id)
    coordinator.ws_manager.broadcast_threadsafe({"type": "recoverable_removed", "id": rec_id})
    return {"deleted": ok}


@app.delete("/api/recovery")
async def api_clear_all_recovery():
    cleared = coordinator.db.clear_all_recoverable_dictations()
    coordinator.ws_manager.broadcast_threadsafe({"type": "recoverable_cleared"})
    return {"cleared": cleared}


@app.post("/api/dictation/toggle-handsfree")
async def api_toggle_handsfree():
    return await asyncio.to_thread(coordinator.toggle_handsfree)


@app.post("/api/dictation/paste-last")
async def api_paste_last():
    return await asyncio.to_thread(coordinator.paste_last_dictation)


@app.post("/api/dictation/quick-rephrase")
async def api_quick_rephrase(payload: Optional[QuickRephraseInput] = None):
    custom_txt = payload.text if payload else None
    return await asyncio.to_thread(coordinator.trigger_quick_rephrase, custom_txt)


@app.post("/api/dictation/quick-rephrase-prev")
async def api_quick_rephrase_prev():
    return await asyncio.to_thread(coordinator.cycle_previous_quick_rephrase)


@app.post("/api/dictation/quick-rephrase/select-version")
async def api_select_quick_rephrase_version(payload: SelectRephraseVersionInput):
    return await asyncio.to_thread(coordinator.select_quick_rephrase_version, payload.version_pos)


@app.post("/api/dictation/selection-rewrite")
async def api_selection_rewrite():
    return await asyncio.to_thread(coordinator.toggle_selection_rewrite_mode)


@app.get("/api/history")
async def api_list_history(limit: int = 100, offset: int = 0, search: str = ""):
    return coordinator.db.list_history(limit=limit, offset=offset, search=search)


@app.delete("/api/history/{entry_id}")
async def api_delete_history(entry_id: str):
    ok = coordinator.db.delete_history_entry(entry_id)
    return {"deleted": ok}


@app.put("/api/history/{entry_id}")
async def api_update_history(entry_id: str, payload: HistoryUpdateInput):
    import difflib
    import re as _re

    existing = coordinator.db.get_history_entry(entry_id)
    if not existing:
        raise HTTPException(status_code=404, detail="Dictée introuvable")

    old_text = (existing.get("polished_text") or "").strip()
    new_text = payload.polished_text.strip()
    updated = coordinator.db.update_history_entry_text(entry_id, new_text)
    if not updated:
        raise HTTPException(status_code=404, detail="Dictée introuvable")

    set_clipboard_unicode(new_text)

    learned_pair = None
    if payload.learn_diff and old_text and new_text and old_text != new_text:
        matched = _match_tokens_diff(_extract_clean_tokens(old_text), _extract_clean_tokens(new_text))
        if matched:
            orig_span, corr_span = matched
            coordinator._on_auto_learn_suggestion(orig_span, corr_span)
            learned_pair = {"original": orig_span, "corrected": corr_span}

    coordinator.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": updated})
    return {"entry": updated, "learned": learned_pair}


@app.post("/api/history/{entry_id}/retry")
async def api_retry_history(entry_id: str):
    return await asyncio.to_thread(coordinator.retry_history_entry, entry_id)


@app.post("/api/history/{entry_id}/copy")
async def api_copy_history(entry_id: str):
    entry = coordinator.db.get_history_entry(entry_id)
    if not entry:
        raise HTTPException(status_code=404, detail="Introuvable")
    ok = set_clipboard_unicode(entry.get("polished_text", ""))
    return {"copied": ok}


@app.get("/api/stats")
async def api_get_stats():
    return coordinator.db.get_stats()


@app.get("/api/dictionary")
async def api_list_dictionary():
    return coordinator.db.list_dictionary()


@app.post("/api/dictionary")
async def api_upsert_dictionary(item: DictionaryInput):
    saved = coordinator.db.upsert_dictionary_word(
        word=item.word,
        replacement=item.replacement,
        category=item.category,
        source="manual",
    )
    if item.replacement and " " not in item.replacement.strip() and len(item.replacement.strip()) >= 4:
        target_w = item.replacement.strip()
        if any(c.isupper() for c in target_w):
            try:
                coordinator.db.upsert_dictionary_word(
                    word=target_w,
                    replacement=None,
                    category=item.category,
                    source="manual",
                )
            except Exception:
                pass
    coordinator.ws_manager.broadcast_threadsafe({"type": "dictionary_updated", "item": saved})
    return saved


@app.get("/api/dictionary/export")
async def api_export_dictionary(format: str = "json"):
    fmt = format.lower().strip()
    exported = coordinator.db.export_dictionary(fmt=fmt)
    if fmt == "csv":
        from fastapi.responses import PlainTextResponse
        return PlainTextResponse(content=str(exported), media_type="text/csv; charset=utf-8")
    return {"format": "json", "count": len(exported), "items": exported}


@app.post("/api/dictionary/import")
async def api_import_dictionary(payload: BulkImportInput):
    raw_in = payload.csv if payload.csv is not None else (payload.items if payload.items is not None else payload.data)
    res = coordinator.db.import_dictionary(raw_in)
    coordinator.ws_manager.broadcast_threadsafe({"type": "dictionary_updated", "imported": res.get("imported", 0)})
    return res


@app.delete("/api/dictionary/{item_id}")
async def api_delete_dictionary(item_id: str, word: Optional[str] = None):
    deleted = coordinator.db.delete_dictionary_word(item_id, word_fallback=word)
    coordinator.ws_manager.broadcast_threadsafe(
        {"type": "auto_learn_removed", "id": item_id, "word": word or item_id}
    )
    coordinator.ws_manager.broadcast_threadsafe({"type": "dictionary_updated", "deleted_id": item_id})
    return {"deleted": deleted}


class AutoLearnIgnoreInput(BaseModel):
    original: str = ""
    corrected: str = ""


@app.post("/api/dictionary/auto-learn/ignore")
async def api_ignore_auto_learn(payload: AutoLearnIgnoreInput):
    orig = " ".join((payload.original or "").strip().split()).lower()
    corr = " ".join((payload.corrected or "").strip().split()).lower()
    if orig and corr:
        ignored = getattr(coordinator, "_ignored_auto_learn_pairs", None)
        if ignored is None:
            ignored = set()
            coordinator._ignored_auto_learn_pairs = ignored
        ignored.add((orig, corr))
    return {"ignored": True}


@app.get("/api/pill/status")
async def api_get_pill_status():
    return coordinator.get_pill_status_win32()


@app.post("/api/pill/hit-rects")
async def api_set_pill_hit_rects(payload: Dict[str, Any]):
    return coordinator.set_pill_hit_rects(
        payload.get("rects") or [],
        int(payload.get("viewport_w") or 0),
        int(payload.get("viewport_h") or 0),
        payload.get("active"),
    )


@app.post("/api/pill/reload")
async def api_reload_pill_window():
    return await asyncio.to_thread(coordinator.reload_pill_window_win32)


@app.post("/api/pill/focusable")
async def api_set_pill_focusable(payload: Dict[str, Any]):
    return coordinator.set_pill_focusable_win32(
        bool(payload.get("focusable", False)),
        bool(payload.get("click_through", False)),
    )


@app.post("/api/pill/move")
async def api_move_pill(payload: Dict[str, Any]):
    return coordinator.move_pill_win32(
        x=payload.get("x"),
        y=payload.get("y"),
        dx=payload.get("dx"),
        dy=payload.get("dy"),
        dragging=bool(payload.get("dragging", False)),
        save=bool(payload.get("save", False)),
    )


@app.post("/api/pill/drag")
async def api_pill_drag(payload: Dict[str, Any]):
    action = str(payload.get("action") or "start")
    if action == "stop":
        return await asyncio.to_thread(coordinator.stop_native_pill_drag_win32, bool(payload.get("save", True)))
    return await asyncio.to_thread(coordinator.start_native_pill_drag_win32)


@app.post("/api/pill/anchor")
async def api_set_pill_anchor(payload: Dict[str, Any]):
    return await asyncio.to_thread(coordinator.set_pill_anchor_win32, str(payload.get("anchor") or "bottom-center"))


@app.post("/api/pill/reset-position")
async def api_reset_pill_position():
    return await asyncio.to_thread(coordinator.reset_pill_position_win32)


@app.get("/api/snippets")
async def api_list_snippets():
    return coordinator.db.list_snippets()


@app.post("/api/snippets")
async def api_upsert_snippet(item: SnippetInput):
    return coordinator.db.upsert_snippet(
        trigger_phrase=item.trigger_phrase,
        expansion=item.expansion,
        category=item.category,
    )


@app.get("/api/snippets/export")
async def api_export_snippets(format: str = "json"):
    fmt = format.lower().strip()
    exported = coordinator.db.export_snippets(fmt=fmt)
    if fmt == "csv":
        from fastapi.responses import PlainTextResponse
        return PlainTextResponse(content=str(exported), media_type="text/csv; charset=utf-8")
    return {"format": "json", "count": len(exported), "items": exported}


@app.post("/api/snippets/import")
async def api_import_snippets(payload: BulkImportInput):
    raw_in = payload.csv if payload.csv is not None else (payload.items if payload.items is not None else payload.data)
    res = coordinator.db.import_snippets(raw_in)
    return res


@app.delete("/api/snippets/{item_id}")
async def api_delete_snippet(item_id: str):
    return {"deleted": coordinator.db.delete_snippet(item_id)}


@app.get("/api/styles")
async def api_list_styles():
    return coordinator.db.list_style_profiles()


@app.post("/api/styles")
async def api_create_style(payload: StyleCreateInput):
    created = coordinator.db.create_style_profile(
        name=payload.name,
        description=payload.description,
        app_patterns=payload.app_patterns,
        tone_prompt=payload.tone_prompt,
        auto_format_lists=payload.auto_format_lists,
        preserve_technical_terms=payload.preserve_technical_terms,
        language=payload.language,
    )
    all_styles = coordinator.db.list_style_profiles()
    coordinator.ws_manager.broadcast_threadsafe(
        {"type": "styles_updated", "style": created, "styles": all_styles}
    )
    return created


@app.delete("/api/styles/{profile_id}")
async def api_delete_style(profile_id: str):
    if profile_id == "default":
        raise HTTPException(status_code=400, detail="Le profil par défaut ne peut pas être supprimé.")
    deleted = coordinator.db.delete_style_profile(profile_id)
    if not deleted:
        raise HTTPException(status_code=404, detail="Profil introuvable")
    all_styles = coordinator.db.list_style_profiles()
    with coordinator._lock:
        if coordinator.active_style.get("id") == profile_id:
            win_ref = coordinator.target_win_info or coordinator.last_external_win_info or {}
            coordinator.active_style = match_style_profile(win_ref, all_styles)
    coordinator.ws_manager.broadcast_threadsafe(
        {"type": "styles_updated", "deleted_id": profile_id, "styles": all_styles}
    )
    return {"deleted": True, "styles": all_styles}


@app.put("/api/styles/{profile_id}")
async def api_update_style(profile_id: str, updates: StyleUpdateInput):
    clean_updates = {k: v for k, v in updates.model_dump().items() if v is not None}
    updated = coordinator.db.update_style_profile(profile_id, clean_updates)
    if not updated:
        raise HTTPException(status_code=404, detail="Profil introuvable")
    all_styles = coordinator.db.list_style_profiles()
    with coordinator._lock:
        if coordinator.active_style.get("id") == profile_id:
            coordinator.active_style = dict(updated)
        else:
            win_ref = coordinator.target_win_info or coordinator.last_external_win_info
            if win_ref:
                coordinator.active_style = match_style_profile(win_ref, all_styles)
    coordinator.ws_manager.broadcast_threadsafe(
        {"type": "styles_updated", "style": updated, "styles": all_styles}
    )
    return updated


@app.get("/api/settings")
async def api_get_settings():
    s = dict(coordinator.db.get_settings())
    s["__detected_system_language__"] = detect_system_ui_language()
    return s


@app.get("/api/system-locale")
async def api_get_system_locale():
    return detect_system_ui_language()


@app.put("/api/settings")
async def api_update_settings(updates: Dict[str, Any]):
    # Les réglages de sécurité sont des booléens stricts ("false" en texte serait vrai).
    for key in _VAULT_PROTECTED_SETTINGS:
        if key in updates and not isinstance(updates[key], bool):
            raise HTTPException(status_code=400, detail=f"Le réglage {key} doit valoir true ou false.")
    # Keep show_pill_outside_dictation and oled_auto_hide synchronized
    if "show_pill_outside_dictation" in updates and "oled_auto_hide" not in updates:
        updates["oled_auto_hide"] = not bool(updates["show_pill_outside_dictation"])
    elif "oled_auto_hide" in updates and "show_pill_outside_dictation" not in updates:
        updates["show_pill_outside_dictation"] = not bool(updates["oled_auto_hide"])

    mirror_rewrite_shortcut(updates)
    new_settings = coordinator.db.update_settings(updates)
    if "open_at_login" in updates or "start_minimized" in updates:
        await asyncio.to_thread(
            _sync_windows_startup_shortcut,
            bool(new_settings.get("open_at_login", False)),
            bool(new_settings.get("start_minimized", True)),
        )
    coordinator._cached_show_pill_in_dictation = bool(new_settings.get("show_pill_in_dictation", True))
    coordinator._cached_show_pill_outside_dictation = bool(
        new_settings.get("show_pill_outside_dictation", not bool(new_settings.get("oled_auto_hide", True)))
    )
    if "pill_screen_anchor" in updates:
        coordinator._cached_pill_screen_anchor = str(new_settings.get("pill_screen_anchor") or "bottom-center")
    if "pill_position" in updates:
        pp = new_settings.get("pill_position")
        if isinstance(pp, dict) and pp.get("x") is not None and pp.get("y") is not None:
            coordinator._pill_custom_pos = (int(pp["x"]), int(pp["y"]))
        else:
            coordinator._pill_custom_pos = None
    if coordinator._cached_show_pill_outside_dictation:
        coordinator._ensure_pill_topmost_win32()
    elif coordinator.state == "idle":
        coordinator._pill_overlay_visible = False
    if "hide_pill_in_screen_capture" in updates:
        _apply_pill_screen_capture_affinity_win32(bool(new_settings.get("hide_pill_in_screen_capture", False)))
    coordinator.hotkeys.update_config(new_settings)
    if "preferred_mic_substring" in updates:
        coordinator.recorder.preferred_substring = new_settings.get("preferred_mic_substring", "auto")
        await asyncio.to_thread(
            coordinator.recorder._recover_from_stall,
            f"Sélection microphone -> {coordinator.recorder.preferred_substring}",
        )
    if "ollama_model" in updates:
        coordinator.llm.warmup_ollama_async(new_settings.get("ollama_model", DEFAULT_OLLAMA_MODEL))
    if "vram_saver_mode" in updates:
        coordinator.whisper.set_vram_saver_mode(bool(new_settings.get("vram_saver_mode", True)))
    if "suite_bridge_enabled" in updates:
        if bool(new_settings.get("suite_bridge_enabled", True)):
            try:
                coordinator.suite_bridge.write_discovery_manifest(SUITE_TOKEN)
            except Exception:
                pass
        else:
            coordinator.suite_bridge.remove_discovery_manifest()
    if "mobile_gateway_enabled" in updates:
        if bool(new_settings.get("mobile_gateway_enabled", False)):
            coordinator.mobile_gateway.start()
        else:
            coordinator.mobile_gateway.stop()
    if "mobile_gateway_legacy_http" in updates:
        coordinator.mobile_gateway._restart_listeners()
    if "audio_retention_days" in updates:
        threading.Thread(
            target=lambda: apply_audio_retention_policy(coordinator.db, int(new_settings.get("audio_retention_days", 90))),
            daemon=True,
        ).start()
    coordinator.ws_manager.broadcast_threadsafe({"type": "settings_updated", "settings": new_settings})
    return new_settings


@app.get("/api/notes")
async def api_list_notes():
    return coordinator.db.list_notes()


@app.post("/api/notes")
async def api_upsert_note(item: NoteInput):
    saved_note = coordinator.db.upsert_note(content=item.content, title=item.title, note_id=item.id)
    try:
        coordinator.memory.upsert_single_item(
            kind="note",
            source_id=saved_note["id"],
            timestamp_ms=int(saved_note.get("timestamp_ms") or 0),
            title=saved_note.get("title") or "Note vocale",
            body=saved_note.get("content") or "",
            device_badge="PC",
        )
    except Exception:
        pass
    return saved_note


@app.delete("/api/notes/{note_id}")
async def api_delete_note(note_id: str):
    return {"deleted": coordinator.db.delete_note(note_id)}


# ------------------------------------------------------------------
# Mode Conférence & Réunions REST Endpoints
# ------------------------------------------------------------------
@app.get("/api/conferences")
async def api_list_conferences(limit: int = 50):
    return coordinator.db.list_conferences(limit=limit)


@app.get("/api/conferences/{conf_id}")
async def api_get_conference(conf_id: str):
    conf = coordinator.db.get_conference(conf_id)
    if not conf:
        raise HTTPException(status_code=404, detail="Conférence introuvable")
    return conf


@app.post("/api/conferences/start")
async def api_start_conference(payload: ConferenceStartInput):
    return await asyncio.to_thread(
        coordinator.start_conference,
        payload.title or "Conférence",
        payload.participants,
    )


@app.post("/api/conferences/stop")
async def api_stop_conference():
    return await asyncio.to_thread(coordinator.stop_conference)


@app.post("/api/conferences/speaker")
async def api_set_conference_speaker(payload: ConferenceSpeakerInput):
    return coordinator.set_conference_speaker(payload.speaker)


@app.post("/api/conferences/from-text")
async def api_create_conference_from_text(payload: ConferenceFromTextInput):
    return await asyncio.to_thread(
        coordinator.create_conference_from_text,
        payload.title or "Conférence",
        payload.participants or [coordinator.get_user_self_label(), "Interlocuteur 2"],
        payload.raw_transcript,
    )


@app.put("/api/conferences/{conf_id}/human-notes")
async def api_save_conference_human_notes(conf_id: str, payload: ConferenceHumanNotesInput):
    return await asyncio.to_thread(coordinator.save_conference_human_notes, conf_id, payload.human_notes)


@app.post("/api/conferences/{conf_id}/hybrid-notes")
async def api_enrich_conference_hybrid_notes(conf_id: str, payload: Optional[ConferenceHybridNotesInput] = None):
    override = payload.human_notes if payload else None
    return await asyncio.to_thread(coordinator.enrich_conference_hybrid_notes, conf_id, override)


@app.put("/api/conferences/{conf_id}")
async def api_update_conference(conf_id: str, payload: ConferenceUpdateInput):
    updates = {k: v for k, v in payload.model_dump().items() if v is not None}
    return await asyncio.to_thread(coordinator.update_conference, conf_id, updates)


@app.post("/api/conferences/{conf_id}/enrich")
async def api_enrich_conference(conf_id: str):
    return await asyncio.to_thread(coordinator.enrich_conference_ai, conf_id)


@app.post("/api/conferences/{conf_id}/reconstruct")
async def api_reconstruct_conference(conf_id: str):
    return await asyncio.to_thread(coordinator.reconstruct_conference_from_audio, conf_id)


@app.post("/api/conferences/{conf_id}/ask")
async def api_ask_conference_question(conf_id: str, payload: ConferenceQuestionInput):
    return await asyncio.to_thread(coordinator.ask_conference_question, conf_id, payload.question)


@app.post("/api/conferences/{conf_id}/translate")
async def api_translate_conference(conf_id: str, payload: ConferenceTranslateInput):
    return await asyncio.to_thread(coordinator.translate_conference, conf_id, payload.target_lang)


@app.post("/api/conferences/{conf_id}/confirm-speaker")
async def api_confirm_conference_speaker(conf_id: str, payload: ConfirmSpeakerInput):
    return await asyncio.to_thread(
        coordinator.confirm_conference_speaker,
        conf_id,
        payload.old_speaker,
        payload.new_name,
        payload.cluster_id,
    )


@app.post("/api/conferences/{conf_id}/dismiss-speaker-suggestion")
async def api_dismiss_conference_speaker_suggestion(conf_id: str, payload: DismissSpeakerSuggestionInput):
    return await asyncio.to_thread(
        coordinator.dismiss_conference_speaker_suggestion,
        conf_id,
        payload.suggested_name,
        payload.target_speaker,
    )


@app.post("/api/conferences/{conf_id}/export")
async def api_export_conference(conf_id: str, payload: ConferenceExportInput):
    conf = coordinator.db.get_conference(conf_id)
    if not conf:
        raise HTTPException(status_code=404, detail="Conférence introuvable")
    exported = await asyncio.to_thread(
        format_conference_export,
        conf,
        payload.export_format,
        payload.include_timestamps,
        payload.lang_mode,
        payload.include_compacted,
        payload.include_full,
    )
    saved_path: Optional[str] = None
    try:
        out_f = EXPORTS_DIR / exported["filename"]
        out_f.write_text(exported["content"], encoding="utf-8")
        saved_path = str(out_f)
    except Exception:
        saved_path = None
    return {
        "ok": True,
        "filename": exported["filename"],
        "mime_type": exported["mime_type"],
        "content": exported["content"],
        "saved_path": saved_path,
    }


@app.post("/api/conferences/dismiss-call-prompt")
async def api_dismiss_call_prompt():
    return coordinator.dismiss_call_detection(cooldown_sec=900)


@app.get("/api/conferences/voiceprints/list")
@app.get("/api/voiceprints")
async def api_list_voiceprints():
    return coordinator.db.list_speaker_voiceprints()


@app.delete("/api/voiceprints/{speaker_name}")
async def api_delete_voiceprint(speaker_name: str):
    ok = coordinator.db.delete_speaker_voiceprint(speaker_name)
    coordinator.ws_manager.broadcast_threadsafe({"type": "voiceprints_updated", "deleted": speaker_name})
    return {"deleted": ok}


@app.post("/api/conferences/bookmark")
async def api_add_conference_bookmark(payload: Optional[ConferenceBookmarkInput] = None):
    cid = payload.conference_id if payload else None
    note = payload.note if payload else None
    return await asyncio.to_thread(coordinator.add_conference_bookmark, cid, note)


@app.delete("/api/conferences/{conf_id}/bookmarks/{bookmark_id}")
async def api_delete_conference_bookmark(conf_id: str, bookmark_id: str):
    return await asyncio.to_thread(coordinator.delete_conference_bookmark, conf_id, bookmark_id)


@app.get("/api/context-basket")
async def api_get_context_basket():
    return {"items": list(coordinator.context_basket), "count": len(coordinator.context_basket)}


@app.post("/api/context-basket/add")
async def api_add_to_context_basket(payload: Optional[ContextBasketAddInput] = None):
    txt = payload.text if payload else None
    lbl = payload.label if payload else None
    return await asyncio.to_thread(coordinator.add_to_context_basket, txt, lbl)


@app.delete("/api/context-basket/{item_id}")
async def api_remove_from_context_basket(item_id: str):
    return coordinator.remove_from_context_basket(item_id)


@app.delete("/api/context-basket")
async def api_clear_context_basket():
    return coordinator.clear_context_basket()


@app.get("/api/email-reply/state")
async def api_get_email_reply_state():
    return {
        "captured_email": coordinator.last_captured_email,
        "history": list(coordinator.email_reply_history),
        "available_models": coordinator.get_available_email_reply_models(),
    }


@app.get("/api/email-reply/models")
async def api_get_email_reply_models():
    return {
        "models": coordinator.get_available_email_reply_models(),
    }


@app.post("/api/email-reply/capture")
async def api_capture_email_reply(payload: Optional[EmailReplyCaptureInput] = None):
    custom_txt = payload.email_text if payload else None
    return await asyncio.to_thread(coordinator.capture_selected_email, custom_txt)


@app.post("/api/email-reply/generate")
async def api_generate_email_reply(payload: EmailReplyGenerateInput):
    return await asyncio.to_thread(
        coordinator.generate_email_reply_action,
        payload.email_text,
        payload.user_instructions,
        payload.tone,
        payload.reply_intent,
        payload.sender_name,
        payload.subject,
        payload.auto_paste,
        payload.preferred_provider,
        payload.preferred_model,
    )


@app.post("/api/email-reply/paste")
async def api_paste_email_reply(payload: EmailReplyPasteInput):
    return await asyncio.to_thread(coordinator.paste_email_reply, payload.reply_text)


@app.post("/api/email-reply/shortcut")
async def api_trigger_email_reply_shortcut():
    return await asyncio.to_thread(coordinator.trigger_email_reply_shortcut)


@app.post("/api/prompt-architect/transform")
async def api_transform_prompt_architect(payload: PromptArchitectInput):
    v_cap = None
    if payload.use_last_vision_capture:
        bounds = dict(coordinator.vision_aware_bounds)
        v_cap = await asyncio.to_thread(
            capture_screen_rectangle,
            int(bounds.get("x", 360)),
            int(bounds.get("y", 220)),
            int(bounds.get("width", 540)),
            int(bounds.get("height", 340)),
            float(bounds.get("scale_factor", 1.0)),
            VISION_CAPTURES_DIR,
            True,
        )
    return await asyncio.to_thread(
        coordinator.transform_prompt_architect,
        payload.raw_text,
        payload.target_ide,
        payload.format_style,
        payload.preferred_provider,
        payload.include_workspace_context,
        v_cap,
    )


@app.post("/api/vision-aware/toggle")
async def api_toggle_vision_aware():
    return await asyncio.to_thread(coordinator.toggle_vision_aware_zone)


@app.post("/api/vision-aware/bounds")
async def api_update_vision_bounds(payload: VisionBoundsInput):
    return coordinator.update_vision_aware_bounds(payload.model_dump())


@app.get("/api/vision-aware/state")
async def api_get_vision_state():
    return {
        "active": coordinator.vision_aware_active,
        "bounds": coordinator.vision_aware_bounds,
        "last_capture": coordinator.last_vision_capture,
    }


@app.get("/api/voice-commands")
async def api_list_voice_commands():
    settings = coordinator.db.get_settings()
    vc_cfg = settings.get("voice_commands_config") if isinstance(settings.get("voice_commands_config"), dict) else {}
    items = []
    for cmd in VOICE_COMMANDS_CATALOG:
        cid = cmd["id"]
        enabled = bool(vc_cfg[cid]) if cid in vc_cfg else bool(cmd.get("default_enabled", True))
        items.append({**cmd, "enabled": enabled})
    return {
        "commands": items,
        "config": vc_cfg,
    }


@app.delete("/api/conferences/{conf_id}")
async def api_delete_conference(conf_id: str):
    ok = coordinator.db.delete_conference(conf_id)
    coordinator.ws_manager.broadcast_threadsafe({"type": "conference_deleted", "id": conf_id})
    return {"deleted": ok}


@app.get("/api/keys")
async def api_get_keys():
    return coordinator.db.get_masked_api_keys()


@app.put("/api/keys")
async def api_save_keys(payload: ApiKeysInput):
    updates = {k: v for k, v in payload.model_dump().items() if v is not None}
    # If the user pasted an xai-... key into the quick GEMINI_API_KEY box, route it to XAI_API_KEY automatically!
    gem_val = (updates.get("GEMINI_API_KEY") or "").strip()
    if gem_val.startswith("xai-"):
        updates["XAI_API_KEY"] = gem_val
        del updates["GEMINI_API_KEY"]
    coordinator.llm._gemini_depleted_key = None
    coordinator.llm.last_cloud_warning = None
    coordinator.voice_companion._xai_depleted_key = None
    return coordinator.db.save_api_keys(updates)


@app.delete("/api/keys")
async def api_clear_keys(key: Optional[str] = None):
    coordinator.llm._gemini_depleted_key = None
    coordinator.llm.last_cloud_warning = None
    coordinator.voice_companion._xai_depleted_key = None
    return coordinator.db.clear_api_keys(key)


@app.post("/api/keys/test")
async def api_test_llm():
    settings = coordinator.db.get_settings()
    api_keys = coordinator.db.get_api_keys()
    dict_items = coordinator.db.list_dictionary()
    snippets = coordinator.db.list_snippets()
    profiles = coordinator.db.list_style_profiles()
    sample = "Euh du coup on va mettre ça dans le dossier test... non attends mets-le plutôt dans le dossier principal de l'application Kaona Speech."
    out, latency_ms, prov, model, _ = await asyncio.to_thread(
        coordinator.llm.polish,
        sample,
        None,
        dict_items,
        snippets,
        profiles[0],
        {"app_name": "Antigravity", "window_title": "Test Kaona Speech"},
        settings,
        api_keys,
        None,
        False,
    )
    return {
        "input": sample,
        "output": out,
        "latency_ms": latency_ms,
        "provider": prov,
        "model": model,
    }


@app.get("/api/audio/devices")
async def api_audio_devices(refresh: bool = False):
    settings = coordinator.db.get_settings()
    return {
        "devices": list_input_devices(refresh_portaudio=refresh),
        "status": coordinator.recorder.get_status(),
        "mmdevice": inspect_windows_mmdevice_rate(settings.get("preferred_mic_substring", "M-Audio")),
        "events": coordinator.db.list_maudio_events(limit=25),
    }


@app.post("/api/audio/reopen")
async def api_reopen_audio():
    await asyncio.to_thread(
        coordinator.recorder._recover_from_stall,
        "Réouverture & scan des microphones depuis le Dashboard",
    )
    settings = coordinator.db.get_settings()
    return {
        "devices": list_input_devices(refresh_portaudio=False),
        "status": coordinator.recorder.get_status(),
        "mmdevice": inspect_windows_mmdevice_rate(settings.get("preferred_mic_substring", "M-Audio")),
    }


@app.post("/api/audio/reset-usb")
async def api_reset_maudio_usb():
    res = await asyncio.to_thread(reset_maudio_usb_port_elevated)
    await asyncio.to_thread(
        coordinator.recorder._recover_from_stall,
        "Réinitialisation du port USB M-Audio AIR 192|4",
    )
    return {
        "usb_reset": res,
        "status": coordinator.recorder.get_status(),
    }


@app.post("/api/whisper/preload")
async def api_whisper_preload():
    ok = await asyncio.to_thread(coordinator.whisper.ensure_loaded)
    return {"ok": ok, "whisper": coordinator.whisper.get_status()}


@app.post("/api/whisper/unload")
async def api_whisper_unload():
    coordinator.whisper.unload_vram()
    return {"ok": True, "whisper": coordinator.whisper.get_status()}


@app.post("/api/import-wispr")
async def api_import_wispr():
    res = await asyncio.to_thread(import_from_wispr_flow, coordinator.db)
    return res


@app.get("/api/wispr-profile")
async def api_wispr_profile():
    # Called only when the Wispr Flow import screen is open: reading
    # Wispr's database and looking for its process never happen at start-up.
    res = await asyncio.to_thread(analyze_wispr_profile)
    if isinstance(res, dict):
        res["wispr_running"] = await asyncio.to_thread(_check_wispr_flow_running, True)
    return res


@app.get("/api/version")
async def api_get_version():
    return {
        "version": KAONA_VERSION,
        "build_tag": KAONA_BUILD_TAG,
        "up_to_date": True,
        "dictionary_count": len(coordinator.db.list_dictionary()),
        "ota_state": coordinator.updater.download_state,
    }


@app.post("/api/version/check-update")
async def api_check_update():
    # Sync workspace project names dynamically from discovered user roots + check the OTA release manifest
    profile_import = await asyncio.to_thread(import_from_wispr_flow, coordinator.db)
    settings = coordinator.db.get_settings()
    roots = discover_project_roots(settings.get("workspace_roots"))
    synced_projects = 0
    existing = {d["word"].lower() for d in coordinator.db.list_dictionary()}
    for root_dir in roots[:4]:
        try:
            for sub in root_dir.iterdir():
                if sub.is_dir() and not sub.name.startswith((".", "_")):
                    clean_name = sub.name.strip()
                    if clean_name.lower() not in existing and len(clean_name) >= 3:
                        coordinator.db.upsert_dictionary_word(
                            word=clean_name,
                            replacement=None,
                            category="kaona" if "kaona" in clean_name.lower() else ("uppwind" if "uppwind" in clean_name.lower() else "tech"),
                            source="workspace_sync",
                        )
                        existing.add(clean_name.lower())
                        synced_projects += 1
        except Exception:
            pass

    ota_info = await coordinator.updater.check_for_updates(
        strict_local_only=bool(settings.get("strict_local_only", False))
    )
    msg = (
        f"Nouvelle mise à jour v{ota_info.get('latest_version')} disponible !"
        if ota_info.get("update_available")
        else f"Kaona Flow v{KAONA_VERSION} est à jour ({ota_info.get('note') or 'Canal signé vérifié'}). Dictionnaire synchronisé ({len(coordinator.db.list_dictionary())} entrées)."
    )
    return {
        **ota_info,
        "version": KAONA_VERSION,
        "build_tag": KAONA_BUILD_TAG,
        "synced_projects": synced_projects,
        "profile_import": profile_import,
        "dictionary_count": len(coordinator.db.list_dictionary()),
        "message": msg,
    }


@app.post("/api/version/download-update")
async def api_download_update():
    settings = coordinator.db.get_settings()
    strict_local = bool(settings.get("strict_local_only", False))

    def _emit_prog(st: Dict[str, Any]) -> None:
        coordinator.ws_manager.broadcast_threadsafe({"type": "ota_update_progress", "state": dict(st)})

    return await coordinator.updater.download_update(on_progress=_emit_prog, strict_local_only=strict_local)


@app.post("/api/version/apply-update")
async def api_apply_update(silent: bool = False):
    # silent=true: one-step update from the Updates button (no installer wizard, the app restarts by itself).
    return await asyncio.to_thread(coordinator.updater.launch_verified_installer, silent)


class MobileTranscribeInput(BaseModel):
    entry_id: Optional[str] = None
    created_at: Optional[str] = None
    timestamp_ms: Optional[int] = None
    audio_wav_base64: Optional[str] = None
    audio_base64: Optional[str] = None
    filename: Optional[str] = None
    raw_text: Optional[str] = None
    polished_override: Optional[str] = None
    skip_llm_polish: bool = False
    llm_provider: Optional[str] = None
    before_text: Optional[str] = None
    after_text: Optional[str] = None
    selected_context: Optional[str] = None
    app_name: str = "iOS Keyboard"
    language: Optional[str] = None


async def _handle_mobile_transcribe_payload(payload_dict: Dict[str, Any]) -> Dict[str, Any]:
    """
    Shared handler for both loopback `/api/mobile/transcribe` (port 18765) and
    `MobilePairingGateway` (TLS port 18768 on the paired private address, per-device HMAC-signed requests).
    Supports WAV/M4A/Opus/WebM base64 (`audio_wav_base64` or `audio_base64`) and `raw_text`.
    """
    import base64
    import secrets
    from engine.shared.cursor_text import format_text_for_cursor_context

    t0 = time.perf_counter()
    settings = coordinator.db.get_settings()
    api_keys = coordinator.db.get_api_keys()
    dict_items = coordinator.db.list_dictionary()
    snippets = coordinator.db.list_snippets()
    profiles = coordinator.db.list_style_profiles()
    app_name = str(payload_dict.get("app_name") or "Mobile Keyboard")
    win_info = {"app_name": app_name, "app_exe": app_name.lower(), "window_title": app_name}
    style_prof = match_style_profile(win_info, profiles)

    raw_text = str(payload_dict.get("raw_text") or "").strip()
    asr_latency_ms = 0
    prosody_intonation = "neutral"
    duration_sec = 0.0
    low_conf_words: List[str] = []

    b64_audio = payload_dict.get("audio_wav_base64") or payload_dict.get("audio_base64")
    if b64_audio:
        audio_bytes = base64.b64decode(b64_audio)
        ext = Path(str(payload_dict.get("filename") or "mobile.wav")).suffix.lower() or ".wav"
        tmp_f = TMP_SUBTITLES_DIR / f"mob_{int(time.time() * 1000)}_{secrets.token_hex(4)}{ext}"
        try:
            tmp_f.write_bytes(audio_bytes)
            audio_f32 = await asyncio.to_thread(load_audio_16k_any, tmp_f)
        finally:
            tmp_f.unlink(missing_ok=True)

        duration_sec = round(float(audio_f32.size) / 16000.0, 2)
        peak = float(np.max(np.abs(audio_f32))) if audio_f32.size > 0 else 0.0
        if 0.0006 < peak < 0.35:
            audio_f32 = np.clip(audio_f32 * min(140.0, 0.65 / peak), -0.98, 0.98)

        if bool(settings.get("studio_voice_enabled", False)) and audio_f32.size >= 1600:
            audio_f32, _ = await asyncio.to_thread(
                coordinator.studio_voice.enhance_16k,
                audio_f32,
                float(settings.get("studio_voice_strength", 0.85)),
                app_name,
            )

        prosody_intonation = analyze_terminal_intonation(audio_f32).get("intonation", "neutral")
        raw_text, asr_latency_ms = await asyncio.to_thread(
            coordinator.whisper.transcribe,
            audio_f32,
            dict_items,
            payload_dict.get("language") or settings.get("whisper_language", "fr+en"),
            [],
        )
        low_conf_words = list(coordinator.whisper.last_low_conf_words)

    if not raw_text.strip():
        return {"ok": False, "polished_text": "", "final_text": "", "raw_text": "", "reason": "empty_speech"}

    sel_ctx = payload_dict.get("selected_context")
    before_txt = payload_dict.get("before_text")
    after_txt = payload_dict.get("after_text")
    polished_override = str(payload_dict.get("polished_override") or "").strip()
    skip_llm = bool(payload_dict.get("skip_llm_polish")) or bool(polished_override)

    if skip_llm:
        polished_text = polished_override or raw_text
        llm_latency_ms = 0
        prov_used = str(payload_dict.get("llm_provider") or "iOS Direct")
        model_used = "ios"
        formatted_text = polished_text
    else:
        polished_text, llm_latency_ms, prov_used, model_used, _ = await asyncio.to_thread(
            coordinator.llm.polish,
            raw_text,
            None,
            dict_items,
            snippets,
            style_prof,
            win_info,
            settings,
            api_keys,
            sel_ctx,
            bool(sel_ctx),
            prosody_intonation,
            [],
            low_conf_words,
            before_txt,
        )

        # Guard against destructive LLM truncation (e.g. long sentence collapsed to 1-2 words)
        raw_wc = len([w for w in raw_text.split() if w.strip()])
        pol_wc = len([w for w in polished_text.split() if w.strip()])
        if raw_wc >= 5 and (pol_wc <= 2 or (raw_wc >= 8 and pol_wc < int(raw_wc * 0.42))):
            polished_text = raw_text
            prov_used = f"{prov_used} (verbatim-guard)"

        custom_proper = {
            (d.get("replacement") or d.get("word") or "").split()[0].lower()
            for d in dict_items
            if d.get("is_active", 1) and (d.get("replacement") or d.get("word")) and (d.get("replacement") or d.get("word"))[0].isupper()
        }
        formatted_text = format_text_for_cursor_context(
            text=polished_text,
            before_text=before_txt,
            after_text=after_txt,
            custom_proper_nouns=custom_proper,
        )
    total_ms = int((time.perf_counter() - t0) * 1000)

    entry_payload: Dict[str, Any] = {
        "raw_text": raw_text,
        "polished_text": formatted_text,
        "selected_context": sel_ctx,
        "mode": "hands_free",
        "pipeline_mode": settings.get("pipeline_mode", "hybrid_turbo"),
        "llm_provider": prov_used,
        "llm_model": model_used,
        "app_name": app_name,
        "app_exe": app_name.lower(),
        "window_title": app_name,
        "style_id": style_prof.get("id", "default"),
        "audio_path": None,
        "duration_sec": duration_sec,
        "asr_latency_ms": asr_latency_ms,
        "llm_latency_ms": llm_latency_ms,
        "total_latency_ms": total_ms,
        "watchdog_recoveries": 0,
        "status": "success",
    }
    if payload_dict.get("entry_id"):
        entry_payload["id"] = str(payload_dict["entry_id"])
    if payload_dict.get("created_at"):
        entry_payload["created_at"] = str(payload_dict["created_at"])
    if payload_dict.get("timestamp_ms"):
        entry_payload["timestamp_ms"] = int(payload_dict["timestamp_ms"])

    entry = coordinator.db.add_history_entry(entry_payload)
    try:
        coordinator.memory.upsert_single_item(
            kind="dictation",
            source_id=entry["id"],
            timestamp_ms=int(entry.get("timestamp_ms") or 0),
            title=app_name,
            body=formatted_text,
            device_badge="Mobile",
        )
    except Exception:
        pass
    coordinator.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": entry})
    return {
        "ok": True,
        "raw_text": raw_text,
        "polished_text": formatted_text,
        "final_text": formatted_text,
        "asr_latency_ms": asr_latency_ms,
        "llm_latency_ms": llm_latency_ms,
        "total_latency_ms": total_ms,
    }


coordinator.handle_mobile_transcribe_dict = _handle_mobile_transcribe_payload  # type: ignore[attr-defined]


@app.post("/api/mobile/transcribe")
async def api_mobile_transcribe(payload: MobileTranscribeInput):
    return await _handle_mobile_transcribe_payload(payload.model_dump())


# ------------------------------------------------------------------
# Salon Vocal IA Temps Réel (Mode 1 Bêta : voix temps réel + modèle de pointe)
# ------------------------------------------------------------------
class VoiceCompanionChatInput(BaseModel):
    text: str
    brain_id: str = "gemini_argon"
    voice_id: str = "gemini:Fola"
    speech_rate: str = "+6%"
    include_context: bool = True
    asr_latency_ms: int = 0
    replace_last_turn: bool = False
    was_interrupted: bool = False
    privacy_mode: bool = False
    zero_api_key: bool = False
    persona_id: str = "natural"
    roundtable_mode: bool = False
    roundtable_brain_a: str = "gemini_argon"
    roundtable_voice_a: str = "gemini:Fola"
    roundtable_brain_b: str = "claude_max_opus"
    roundtable_voice_b: str = "gemini:Cleo"
    roundtable_style: str = "clash_constructif"


class VoiceCompanionRecordStopInput(BaseModel):
    brain_id: str = "gemini_argon"
    voice_id: str = "gemini:Fola"
    speech_rate: str = "+6%"
    include_context: bool = True
    privacy_mode: bool = False
    zero_api_key: bool = False
    persona_id: str = "natural"
    roundtable_mode: bool = False
    roundtable_brain_a: str = "gemini_argon"
    roundtable_voice_a: str = "gemini:Fola"
    roundtable_brain_b: str = "claude_max_opus"
    roundtable_voice_b: str = "gemini:Cleo"
    roundtable_style: str = "clash_constructif"


class VoiceCompanionTTSInput(BaseModel):
    text: str
    voice_id: str = "gemini:Fola"
    speech_rate: str = "+6%"


@app.get("/api/voice-companion/status")
async def api_voice_companion_status():
    return coordinator.voice_companion.get_status()


@app.post("/api/voice-companion/clear")
async def api_voice_companion_clear():
    msgs = coordinator.voice_companion.clear_history()
    return {"ok": True, "messages": msgs}


@app.post("/api/voice-companion/record/start")
async def api_voice_companion_record_start(
    voice_id: str = "gemini:Fola",
    brain_id: str = "gemini_argon",
):
    with coordinator._lock:
        if coordinator.state == "listening" and coordinator.current_mode == "conference":
            raise HTTPException(
                status_code=409,
                detail="Une conférence est actuellement en cours d'enregistrement.",
            )
        coordinator.state = "listening"
        coordinator.current_mode = "voice_companion"
        coordinator.recorder.start_recording()

    # Pre-warm Gemini Live WebSocket in the background WHILE the user is speaking (saves ~575ms handshake!)
    try:
        api_keys = coordinator.db.get_api_keys()
        gem_key = (api_keys.get("GEMINI_API_KEY") or "").strip()
        if gem_key and voice_id.startswith("gemini:"):
            v_name = voice_id.split(":", 1)[1].strip() or "Fola"
            t_budget = 128 if brain_id == "gemini_argon" else 0
            asyncio.create_task(
                coordinator.voice_companion.prewarm_gemini_live_ws_async(
                    api_key=gem_key,
                    voice_name=v_name,
                    thinking_budget=t_budget,
                )
            )
    except Exception:
        pass

    # Refresh live UIA screen context (`ax_context`, `selected_text`, `cursor_before_text`) in background
    def _refresh_vc_screen_context() -> None:
        try:
            ext_win = coordinator.last_external_win_info or get_active_window_info()
            target_hwnd = ext_win.get("hwnd")
            uia_ctx = try_read_uia_selection_and_context()
            ax_terms = extract_window_ax_context(target_hwnd, max_ms=42) if target_hwnd else []
            with coordinator._lock:
                if uia_ctx.get("selected_text"):
                    coordinator.selected_context = uia_ctx.get("selected_text")
                if uia_ctx.get("before_text"):
                    coordinator.cursor_before_text = uia_ctx.get("before_text")
                if ax_terms:
                    coordinator.current_ax_context = ax_terms
        except Exception:
            pass

    threading.Thread(target=_refresh_vc_screen_context, daemon=True, name="VcCtxEnrich").start()

    coordinator.ws_manager.broadcast_threadsafe(
        {
            "type": "state_changed",
            "state": "listening",
            "mode": "voice_companion",
            "app_name": "Salon Vocal IA",
            "window_title": "Appel en direct actif (Écoute permanente)…",
            "style_id": "default",
            "style_name": "Salon Vocal IA",
        }
    )
    return {"ok": True, "state": "listening"}


@app.post("/api/voice-companion/call/trim-preroll")
async def api_voice_companion_call_trim_preroll():
    kept = coordinator.recorder.trim_voice_call_preroll(keep_seconds=0.45)
    return {"ok": True, "kept_chunks": kept}


@app.post("/api/voice-companion/call/pop-transcribe")
async def api_voice_companion_call_pop_transcribe():
    """
    Pops the latest speech segment from the continuous full-duplex call stream
    WITHOUT stopping `recorder._is_recording`, and transcribes it locally.
    """
    audio_16k, duration_sec = coordinator.recorder.pop_voice_call_utterance()
    if audio_16k.size < 1600:
        return {"ok": False, "reason": "too_short", "text": "", "asr_latency_ms": 0}

    settings = coordinator.db.get_settings()
    dict_items = coordinator.db.list_dictionary()
    snippets = coordinator.db.list_snippets()

    raw_text, asr_latency_ms = await asyncio.to_thread(
        coordinator.whisper.transcribe,
        audio_16k,
        dict_items,
        settings.get("whisper_language", "fr+en"),
        [],
    )
    clean_text, _ = apply_deterministic_rules(raw_text or "", dict_items, snippets)
    spoken_query = (clean_text or raw_text or "").strip()
    if not spoken_query:
        return {"ok": False, "reason": "empty_speech", "text": "", "asr_latency_ms": asr_latency_ms}

    coordinator.voice_companion.cancel_active_stream()
    return {
        "ok": True,
        "text": spoken_query,
        "duration_sec": duration_sec,
        "asr_latency_ms": asr_latency_ms,
    }


@app.post("/api/voice-companion/call/stop")
async def api_voice_companion_call_stop():
    coordinator.voice_companion.cancel_active_stream()
    with coordinator._lock:
        coordinator.recorder.cancel_recording()
        coordinator.state = "idle"
        coordinator.current_mode = "dictation"
    coordinator.ws_manager.broadcast_threadsafe({"type": "state_changed", "state": "idle"})
    return {"ok": True, "state": "idle"}


@app.post("/api/voice-companion/record/stop")
async def api_voice_companion_record_stop(payload: VoiceCompanionRecordStopInput):
    with coordinator._lock:
        audio_16k, wav_rel_path, duration_sec, _ = coordinator.recorder.stop_recording()
        coordinator.state = "idle"
        coordinator.current_mode = "dictation"

    # In Privacy Mode, immediately shred any WAV file written to disk so zero audio ever persists!
    if payload.privacy_mode and wav_rel_path:
        try:
            (DATA_DIR / wav_rel_path).unlink(missing_ok=True)
        except Exception:
            pass

    coordinator.ws_manager.broadcast_threadsafe({"type": "state_changed", "state": "idle"})

    if audio_16k.size < 1600:
        return {"ok": False, "reason": "too_short", "message": "Enregistrement trop court."}

    settings = coordinator.db.get_settings()
    api_keys = coordinator.db.get_api_keys()
    dict_items = coordinator.db.list_dictionary()
    snippets = coordinator.db.list_snippets()

    raw_text, asr_latency_ms = await asyncio.to_thread(
        coordinator.whisper.transcribe,
        audio_16k,
        dict_items,
        settings.get("whisper_language", "fr+en"),
        [],
    )
    clean_text, _ = apply_deterministic_rules(raw_text or "", dict_items, snippets)
    spoken_query = (clean_text or raw_text or "").strip()
    if not spoken_query:
        return {"ok": False, "reason": "empty_speech", "message": "Aucune parole détectée."}

    active_ctx: Optional[Dict[str, Any]] = None
    if payload.include_context and not payload.privacy_mode:
        hist = coordinator.db.list_history(limit=1)
        last_dict = hist[0].get("polished_text", "") if hist else ""
        ext_win = coordinator.last_external_win_info or {}
        vision_ocr = (coordinator.last_vision_capture or {}).get("ocr_text", "") if coordinator.vision_aware_active else ""
        active_ctx = {
            "app_name": ext_win.get("app_name") or "",
            "window_title": ext_win.get("window_title") or "",
            "selected_text": coordinator.selected_context or "",
            "cursor_before": coordinator.cursor_before_text or "",
            "ax_terms": list(coordinator.current_ax_context or [])[:35],
            "context_basket": list(coordinator.context_basket or [])[:4],
            "vision_ocr": vision_ocr,
            "last_dictation": last_dict,
        }

    if not payload.privacy_mode:
        coordinator.ws_manager.broadcast_threadsafe(
            {
                "type": "vc_user_transcript_ready",
                "text": spoken_query,
                "asr_latency_ms": asr_latency_ms,
            }
        )

    turn = await coordinator.voice_companion.chat_turn(
        user_text=spoken_query,
        llm_engine=coordinator.llm,
        settings=settings,
        api_keys=api_keys,
        brain_id=payload.brain_id,
        voice_id=payload.voice_id,
        speech_rate=payload.speech_rate,
        active_context=active_ctx,
        asr_latency_ms=asr_latency_ms,
        privacy_mode=payload.privacy_mode,
        zero_api_key=payload.zero_api_key,
        persona_id=payload.persona_id,
        roundtable_mode=payload.roundtable_mode,
        roundtable_brain_a=payload.roundtable_brain_a,
        roundtable_voice_a=payload.roundtable_voice_a,
        roundtable_brain_b=payload.roundtable_brain_b,
        roundtable_voice_b=payload.roundtable_voice_b,
        roundtable_style=payload.roundtable_style,
        on_pcm_chunk=coordinator.ws_manager.broadcast_threadsafe,
    )
    if not payload.privacy_mode:
        coordinator.ws_manager.broadcast_threadsafe({"type": "voice_companion_turn", **turn})
    return {"ok": True, **turn}


@app.post("/api/voice-companion/chat")
async def api_voice_companion_chat(payload: VoiceCompanionChatInput):
    settings = coordinator.db.get_settings()
    api_keys = coordinator.db.get_api_keys()
    active_ctx: Optional[Dict[str, Any]] = None
    if payload.include_context and not payload.privacy_mode:
        hist = coordinator.db.list_history(limit=1)
        last_dict = hist[0].get("polished_text", "") if hist else ""
        ext_win = coordinator.last_external_win_info or {}
        vision_ocr = (coordinator.last_vision_capture or {}).get("ocr_text", "") if coordinator.vision_aware_active else ""
        active_ctx = {
            "app_name": ext_win.get("app_name") or "",
            "window_title": ext_win.get("window_title") or "",
            "selected_text": coordinator.selected_context or "",
            "cursor_before": coordinator.cursor_before_text or "",
            "ax_terms": list(coordinator.current_ax_context or [])[:35],
            "context_basket": list(coordinator.context_basket or [])[:4],
            "vision_ocr": vision_ocr,
            "last_dictation": last_dict,
        }
    turn = await coordinator.voice_companion.chat_turn(
        user_text=payload.text,
        llm_engine=coordinator.llm,
        settings=settings,
        api_keys=api_keys,
        brain_id=payload.brain_id,
        voice_id=payload.voice_id,
        speech_rate=payload.speech_rate,
        active_context=active_ctx,
        asr_latency_ms=payload.asr_latency_ms,
        replace_last_turn=payload.replace_last_turn,
        was_interrupted=payload.was_interrupted,
        privacy_mode=payload.privacy_mode,
        zero_api_key=payload.zero_api_key,
        persona_id=payload.persona_id,
        roundtable_mode=payload.roundtable_mode,
        roundtable_brain_a=payload.roundtable_brain_a,
        roundtable_voice_a=payload.roundtable_voice_a,
        roundtable_brain_b=payload.roundtable_brain_b,
        roundtable_voice_b=payload.roundtable_voice_b,
        roundtable_style=payload.roundtable_style,
        on_pcm_chunk=coordinator.ws_manager.broadcast_threadsafe,
    )
    if not payload.privacy_mode:
        coordinator.ws_manager.broadcast_threadsafe({"type": "voice_companion_turn", **turn})
    return {"ok": True, **turn}


@app.post("/api/voice-companion/tts")
async def api_voice_companion_tts(payload: VoiceCompanionTTSInput):
    api_keys = coordinator.db.get_api_keys()
    audio_b64, audio_mime, tts_ms = await coordinator.voice_companion.synthesize_speech_mp3_b64(
        text=payload.text,
        voice_id=payload.voice_id,
        rate=payload.speech_rate,
        api_key=api_keys.get("GEMINI_API_KEY"),
    )
    return {
        "ok": True,
        "audio_mp3_base64": audio_b64,
        "audio_mime": audio_mime,
        "tts_latency_ms": tts_ms,
    }


# ------------------------------------------------------------------
# Studio Clonage Vocal Zero-Shot 100 % Local (ONNX / CUDA / CPU)
# ------------------------------------------------------------------
class VoiceCloneCreateInput(BaseModel):
    name: str
    audio_base64: str
    filename: str = "reference.wav"
    language: str = "fr-fr"
    description: str = ""


class VoiceCloneRecordCreateInput(BaseModel):
    name: str
    language: str = "fr-fr"
    description: str = ""


class VoiceCloneTuneInput(BaseModel):
    clone_id: str
    name: Optional[str] = None
    pitch_semitones: Optional[float] = None
    warmth_db: Optional[float] = None
    presence_db: Optional[float] = None
    speed: Optional[float] = None
    language: Optional[str] = None


class VoiceClonePreviewInput(BaseModel):
    clone_id: str
    text: str
    speed: Optional[float] = None


@app.get("/api/voice-clone/status")
async def api_voice_clone_status():
    cloner = coordinator.voice_companion.voice_cloner
    if cloner is None:
        return {"ok": False, "error": "Moteur de clonage non initialisé."}
    return cloner.get_studio_status()


@app.post("/api/voice-clone/create")
async def api_voice_clone_create(payload: VoiceCloneCreateInput):
    cloner = coordinator.voice_companion.voice_cloner
    if cloner is None:
        raise HTTPException(status_code=500, detail="Moteur de clonage local indisponible.")
    try:
        raw_b64 = payload.audio_base64.strip()
        if "," in raw_b64 and raw_b64.startswith("data:"):
            raw_b64 = raw_b64.split(",", 1)[1]
        raw_bytes = base64.b64decode(raw_b64)
        created = await asyncio.to_thread(
            cloner.create_clone_from_audio,
            payload.name,
            raw_bytes,
            payload.filename,
            payload.language,
            payload.description,
            coordinator.whisper,
        )
        return {
            "ok": True,
            "clone": created,
            "clones": cloner.clones,
            "voices": coordinator.voice_companion.get_all_voices(),
        }
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


@app.post("/api/voice-clone/record/start")
async def api_voice_clone_record_start():
    with coordinator._lock:
        coordinator.state = "listening"
        coordinator.current_mode = "voice_clone"
        coordinator.recorder.start_recording()
    return {"ok": True, "state": "listening"}


@app.post("/api/voice-clone/record/stop-and-clone")
async def api_voice_clone_record_stop(payload: VoiceCloneRecordCreateInput):
    cloner = coordinator.voice_companion.voice_cloner
    if cloner is None:
        raise HTTPException(status_code=500, detail="Moteur de clonage local indisponible.")
    with coordinator._lock:
        audio_16k, wav_rel_path, duration_sec, _ = coordinator.recorder.stop_recording()
        coordinator.state = "idle"
        coordinator.current_mode = "dictation"
    coordinator.ws_manager.broadcast_threadsafe({"type": "state_changed", "state": "idle"})
    if audio_16k.size < 1600 * 2 or not wav_rel_path:
        raise HTTPException(status_code=400, detail="Enregistrement trop court (parle au moins 3 à 6 secondes).")
    wav_full = DATA_DIR / wav_rel_path
    st_vc = coordinator.db.get_settings()
    if bool(st_vc.get("studio_voice_enabled", False)):
        try:
            mic_nm = (coordinator.recorder.get_status().get("active_device") or {}).get("name")
            enh_16k, _ = await asyncio.to_thread(
                coordinator.studio_voice.enhance_16k,
                audio_16k,
                float(st_vc.get("studio_voice_strength", 0.85)),
                mic_nm,
            )
            pcm16_vc = np.clip(enh_16k * 32767.0, -32768, 32767).astype(np.int16)
            wavfile.write(str(wav_full), 16000, pcm16_vc)
        except Exception:
            pass
    raw_bytes = wav_full.read_bytes()
    created = await asyncio.to_thread(
        cloner.create_clone_from_audio,
        payload.name,
        raw_bytes,
        "micro_maudio_air192.wav",
        payload.language,
        payload.description or "Cloné en direct depuis le micro M-Audio AIR 192|4.",
        coordinator.whisper,
    )
    return {
        "ok": True,
        "clone": created,
        "clones": cloner.clones,
        "voices": coordinator.voice_companion.get_all_voices(),
    }


@app.post("/api/voice-clone/tune")
async def api_voice_clone_tune(payload: VoiceCloneTuneInput):
    cloner = coordinator.voice_companion.voice_cloner
    if cloner is None:
        raise HTTPException(status_code=500, detail="Moteur de clonage local indisponible.")
    try:
        updated = cloner.update_clone_tuning(
            clone_id=payload.clone_id,
            name=payload.name,
            pitch_semitones=payload.pitch_semitones,
            warmth_db=payload.warmth_db,
            presence_db=payload.presence_db,
            speed=payload.speed,
            language=payload.language,
        )
        return {
            "ok": True,
            "clone": updated,
            "clones": cloner.clones,
            "voices": coordinator.voice_companion.get_all_voices(),
        }
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


@app.post("/api/voice-clone/preview")
async def api_voice_clone_preview(payload: VoiceClonePreviewInput):
    cloner = coordinator.voice_companion.voice_cloner
    if cloner is None:
        raise HTTPException(status_code=500, detail="Moteur de clonage local indisponible.")
    b64_wav, mime, tts_ms, _ = await asyncio.to_thread(
        cloner.synthesize_clone_sync,
        payload.text,
        payload.clone_id,
        payload.speed,
    )
    return {
        "ok": True,
        "audio_mp3_base64": b64_wav,
        "audio_mime": mime,
        "tts_latency_ms": tts_ms,
        "provider": cloner._kokoro_provider,
    }


@app.delete("/api/voice-clone/{clone_id}")
async def api_voice_clone_delete(clone_id: str):
    cloner = coordinator.voice_companion.voice_cloner
    if cloner is None:
        raise HTTPException(status_code=500, detail="Moteur de clonage local indisponible.")
    deleted = cloner.delete_clone(clone_id)
    return {
        "ok": deleted,
        "clones": cloner.clones,
        "voices": coordinator.voice_companion.get_all_voices(),
    }


# ------------------------------------------------------------------
# Studio Sous-Titres (.SRT / .VTT / .ASS) & Fichiers Media
# ------------------------------------------------------------------
class SubtitleTranscribePathInput(BaseModel):
    file_path: str
    language: str = "auto"
    max_chars_per_line: int = 42
    max_lines: int = 2
    max_cue_sec: float = 5.5


class SubtitleRenderInput(BaseModel):
    cues: List[Dict[str, Any]]
    format: str = "srt"
    max_chars_per_line: int = 42
    max_lines: int = 2
    use_translated: bool = False
    bilingual: bool = False
    title: str = "Kaona Speech Subtitles"


class SubtitleTranslateInput(BaseModel):
    cues: List[Dict[str, Any]]
    target_lang: str
    max_chars_per_line: int = 42
    max_lines: int = 2
    bilingual: bool = False
    title: str = "Kaona Speech Subtitles"


@app.post("/api/subtitles/transcribe-path")
async def api_subtitles_transcribe_path(payload: SubtitleTranscribePathInput):
    dict_items = coordinator.db.list_dictionary()
    try:
        return await asyncio.to_thread(
            transcribe_media_file_to_subtitles,
            payload.file_path,
            coordinator.whisper,
            dict_items,
            payload.language,
            int(payload.max_chars_per_line),
            int(payload.max_lines),
            float(payload.max_cue_sec),
        )
    except FileNotFoundError as e:
        raise HTTPException(status_code=404, detail=str(e))
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"Erreur transcription média : {e}")


@app.post("/api/subtitles/upload")
async def api_subtitles_upload(
    request: Request,
    filename: str = "media.mp4",
    language: str = "auto",
    max_chars_per_line: int = 42,
    max_lines: int = 2,
    max_cue_sec: float = 5.5,
):
    import uuid as _uuid

    safe_name = Path(filename or "media.mp4").name
    ext = Path(safe_name).suffix.lower() or ".mp4"
    tmp_path = TMP_SUBTITLES_DIR / f"upload_{_uuid.uuid4().hex[:10]}_{safe_name}"
    try:
        with open(tmp_path, "wb") as out_f:
            async for chunk in request.stream():
                if chunk:
                    out_f.write(chunk)
        dict_items = coordinator.db.list_dictionary()
        res = await asyncio.to_thread(
            transcribe_media_file_to_subtitles,
            str(tmp_path),
            coordinator.whisper,
            dict_items,
            language,
            int(max_chars_per_line),
            int(max_lines),
            float(max_cue_sec),
        )
        res["filename"] = safe_name
        res["stem"] = Path(safe_name).stem
        for fmt_k in ("srt", "vtt", "ass", "txt"):
            res["formats"][fmt_k] = render_subtitles(
                res["cues"],
                fmt_k,
                int(max_chars_per_line),
                int(max_lines),
                title=Path(safe_name).stem,
            )
        return res
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"Erreur transcription média : {e}")
    finally:
        try:
            if tmp_path.exists():
                tmp_path.unlink()
        except Exception:
            pass


@app.post("/api/subtitles/render")
async def api_subtitles_render(payload: SubtitleRenderInput):
    fmt = payload.format.lower().strip(".")
    rendered = render_subtitles(
        cues=payload.cues,
        fmt=fmt,
        max_chars_per_line=int(payload.max_chars_per_line),
        max_lines=int(payload.max_lines),
        use_translated=bool(payload.use_translated),
        bilingual=bool(payload.bilingual),
        title=payload.title,
    )
    return {"ok": True, "format": fmt, "content": rendered}


@app.post("/api/subtitles/translate")
async def api_subtitles_translate(payload: SubtitleTranslateInput):
    settings = coordinator.db.get_settings()
    api_keys = coordinator.db.get_api_keys()
    translated_cues = await asyncio.to_thread(
        translate_subtitle_cues,
        payload.cues,
        payload.target_lang,
        coordinator.llm,
        settings,
        api_keys,
    )
    formats = {
        fmt_k: render_subtitles(
            translated_cues,
            fmt_k,
            int(payload.max_chars_per_line),
            int(payload.max_lines),
            use_translated=True,
            bilingual=bool(payload.bilingual),
            title=payload.title,
        )
        for fmt_k in ("srt", "vtt", "ass", "txt")
    }
    return {
        "ok": True,
        "target_lang": payload.target_lang,
        "cues": translated_cues,
        "formats": formats,
        # Lines left untranslated after a first success (the engine did not answer for them): shown, not hidden.
        "untranslated": count_untranslated_cues(translated_cues, payload.target_lang),
    }


class SubtitleDubInput(BaseModel):
    cues: List[Dict[str, Any]]
    voice_id: str = "elise_studio_gpu"
    target_lang: str = "en"
    use_translated: bool = True


@app.post("/api/subtitles/dub")
async def api_subtitles_dub(payload: SubtitleDubInput):
    cloner = getattr(coordinator.voice_companion, "voice_cloner", None)
    if cloner is None:
        raise HTTPException(status_code=500, detail="Moteur de clonage vocal GPU indisponible.")
    try:
        return await asyncio.to_thread(
            dub_subtitles_with_voice,
            payload.cues,
            cloner,
            payload.voice_id,
            payload.target_lang,
            bool(payload.use_translated),
        )
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err))
    except Exception as err:
        raise HTTPException(status_code=500, detail=f"Erreur doublage vocal : {err}")


# ------------------------------------------------------------------
# Pont Local « Kaona Suite Bridge » & Gouverneur VRAM GPU (/api/suite/*)
# ------------------------------------------------------------------
class SuiteTranscribeInput(BaseModel):
    file_path: Optional[str] = None
    audio_base64: Optional[str] = None
    language: str = "fr+en"
    polish: bool = True


class SuiteTtsInput(BaseModel):
    text: str
    voice_id: str = "clone:kokoro_siwis"
    speed: float = 1.0
    play_immediately: bool = False


class SuiteActionInput(BaseModel):
    action: str
    mode: str = "dictation"


@app.get("/api/suite/status")
async def api_suite_status(request: Request):
    caller = request.headers.get("x-kaona-app")
    if caller:
        coordinator.suite_bridge.record_suite_call(caller, "/api/suite/status", 0)
    settings = coordinator.db.get_settings()
    return coordinator.suite_bridge.get_bridge_status(
        coordinator.whisper,
        getattr(coordinator.voice_companion, "voice_cloner", None),
        settings,
    )


@app.post("/api/suite/vram/release")
async def api_suite_vram_release(request: Request):
    caller = request.headers.get("x-kaona-app", "kaona-speech-ui")
    res = await asyncio.to_thread(
        coordinator.suite_bridge.release_all_vram,
        coordinator.whisper,
        getattr(coordinator.voice_companion, "voice_cloner", None),
        f"manual:{caller}",
    )
    return res


@app.post("/api/suite/transcribe")
async def api_suite_transcribe(payload: SuiteTranscribeInput, request: Request):
    import base64 as _b64
    import uuid as _uuid

    t0 = time.perf_counter()
    caller = request.headers.get("x-kaona-app", "kaona-suite-client")
    settings = coordinator.db.get_settings()
    if not bool(settings.get("suite_bridge_enabled", True)):
        raise HTTPException(status_code=403, detail="Le Pont Kaona Suite est désactivé dans les paramètres.")

    dict_items = coordinator.db.list_dictionary()
    snippets = coordinator.db.list_snippets()
    tmp_path: Optional[Path] = None
    try:
        target_path = payload.file_path
        if not target_path and payload.audio_base64:
            raw_bytes = _b64.b64decode(payload.audio_base64)
            tmp_path = TMP_SUBTITLES_DIR / f"suite_{_uuid.uuid4().hex[:10]}.wav"
            tmp_path.write_bytes(raw_bytes)
            target_path = str(tmp_path)
        if not target_path:
            raise HTTPException(status_code=400, detail="Fournissez file_path ou audio_base64.")

        audio_f32 = await asyncio.to_thread(decode_media_16k_mono, target_path)
        raw_text, asr_ms = await asyncio.to_thread(
            coordinator.whisper.transcribe,
            audio_f32,
            dict_items,
            payload.language,
        )
        final_text = raw_text
        if payload.polish and raw_text.strip():
            final_text, _ = apply_deterministic_rules(
                raw_text,
                dictionary_items=dict_items,
                snippets=snippets,
                remove_fillers=bool(settings.get("remove_fillers", True)),
                natural_self_repair=bool(settings.get("resolve_backtracking", True)),
            )
        total_ms = int((time.perf_counter() - t0) * 1000)
        coordinator.suite_bridge.record_suite_call(caller, "/api/suite/transcribe", total_ms)
        return {
            "ok": True,
            "raw_text": raw_text,
            "text": final_text,
            "asr_latency_ms": asr_ms,
            "total_latency_ms": total_ms,
        }
    finally:
        if tmp_path and tmp_path.exists():
            try:
                tmp_path.unlink()
            except Exception:
                pass


@app.post("/api/suite/subtitles")
async def api_suite_subtitles(payload: SubtitleTranscribePathInput, request: Request):
    t0 = time.perf_counter()
    caller = request.headers.get("x-kaona-app", "kaona-suite-client")
    if not bool(coordinator.db.get_settings().get("suite_bridge_enabled", True)):
        raise HTTPException(status_code=403, detail="Le Pont Kaona Suite est désactivé dans les paramètres.")
    dict_items = coordinator.db.list_dictionary()
    res = await asyncio.to_thread(
        transcribe_media_file_to_subtitles,
        payload.file_path,
        coordinator.whisper,
        dict_items,
        payload.language,
        int(payload.max_chars_per_line),
        int(payload.max_lines),
        float(payload.max_cue_sec),
    )
    coordinator.suite_bridge.record_suite_call(caller, "/api/suite/subtitles", int((time.perf_counter() - t0) * 1000))
    return res


@app.post("/api/suite/tts")
async def api_suite_tts(payload: SuiteTtsInput, request: Request):
    t0 = time.perf_counter()
    caller = request.headers.get("x-kaona-app", "kaona-suite-client")
    if not bool(coordinator.db.get_settings().get("suite_bridge_enabled", True)):
        raise HTTPException(status_code=403, detail="Le Pont Kaona Suite est désactivé dans les paramètres.")
    cloner = getattr(coordinator.voice_companion, "voice_cloner", None)
    strict_local = bool(coordinator.db.get_settings().get("strict_local_only", False))

    if payload.voice_id.startswith("clone:") and cloner is not None:
        b64_wav, mime, tts_ms, _ = await asyncio.to_thread(
            cloner.synthesize_clone_sync,
            payload.text,
            payload.voice_id,
            float(payload.speed),
        )
    elif strict_local:
        # En mode 100 % local strict, pas de synthèse cloud (Gemini/Edge TTS)
        raise HTTPException(
            status_code=403,
            detail="Mode 100 % Local Strict actif : seules les voix clonées locales sont autorisées pour la synthèse."
        )
    else:
        api_keys = coordinator.db.get_api_keys()
        b64_wav, mime, tts_ms = await coordinator.voice_companion.synthesize_speech_mp3_b64(
            text=payload.text,
            voice_id=payload.voice_id,
            api_key=api_keys.get("GEMINI_API_KEY"),
        )
    coordinator.suite_bridge.record_suite_call(caller, "/api/suite/tts", int((time.perf_counter() - t0) * 1000))
    if payload.play_immediately and b64_wav:
        coordinator.ws_manager.broadcast_threadsafe(
            {
                "type": "mcp_speak_alert",
                "text": payload.text,
                "audio_base64": b64_wav,
                "audio_mime": mime,
            }
        )
    return {
        "ok": bool(b64_wav),
        "audio_base64": b64_wav,
        "audio_mime": mime,
        "tts_latency_ms": tts_ms,
    }


@app.post("/api/suite/action")
async def api_suite_action(payload: SuiteActionInput, request: Request):
    caller = request.headers.get("x-kaona-app", "kaona-suite-client")
    if not bool(coordinator.db.get_settings().get("suite_bridge_enabled", True)):
        raise HTTPException(status_code=403, detail="Le Pont Kaona Suite est désactivé dans les paramètres.")
    act = (payload.action or "").strip().lower()
    coordinator.suite_bridge.record_suite_call(caller, f"/api/suite/action:{act}", 0)
    if act == "start_dictation":
        return await asyncio.to_thread(coordinator.start_dictation, payload.mode or "dictation")
    if act == "stop_dictation":
        return await asyncio.to_thread(coordinator.stop_dictation_and_inject)
    if act == "toggle_handsfree":
        return await asyncio.to_thread(coordinator.toggle_handsfree)
    if act == "cancel_dictation":
        return await asyncio.to_thread(coordinator.cancel_dictation)
    if act == "quick_rephrase":
        return await asyncio.to_thread(coordinator.trigger_quick_rephrase, None)
    raise HTTPException(status_code=400, detail=f"Action inconnue : {act}")


# ------------------------------------------------------------------
# Compression Audio Opus & Rétention Disque (/api/storage/*)
# ------------------------------------------------------------------
class StorageCleanupInput(BaseModel):
    retention_days: Optional[int] = None


@app.get("/api/storage/stats")
async def api_storage_stats():
    return await asyncio.to_thread(get_audio_storage_stats, coordinator.db)


@app.post("/api/storage/compress")
async def api_storage_compress():
    return await asyncio.to_thread(compress_all_legacy_wavs, coordinator.db)


@app.post("/api/storage/cleanup")
async def api_storage_cleanup(payload: Optional[StorageCleanupInput] = None):
    days = payload.retention_days if payload else None
    return await asyncio.to_thread(apply_audio_retention_policy, coordinator.db, days)


# ------------------------------------------------------------------
# Filtre Neuronal « Studio Voice » GTCRN (/api/audio/studio-voice/*)
# ------------------------------------------------------------------
class StudioVoicePreviewInput(BaseModel):
    strength: float = 0.88
    entry_id: Optional[str] = None


@app.get("/api/audio/studio-voice/status")
async def api_studio_voice_status():
    mic_name = (coordinator.recorder.get_status().get("active_device") or {}).get("name")
    return coordinator.studio_voice.get_status(active_mic_name=mic_name, settings=coordinator.db.get_settings())


@app.post("/api/audio/studio-voice/preview")
async def api_studio_voice_preview(payload: Optional[StudioVoicePreviewInput] = None):
    strength = float(payload.strength) if payload else 0.88
    sample_audio: Optional[np.ndarray] = None
    # Pick a recent real dictation clip (> 1.5s) from History/Audio for authentic A/B comparison
    for row in coordinator.db.list_history(limit=40):
        ap = row.get("audio_path")
        if ap and (DATA_DIR / ap).exists():
            try:
                cand = await asyncio.to_thread(load_audio_16k_any, DATA_DIR / ap)
                if cand.size >= 24000 and float(np.sqrt(np.mean(cand * cand))) >= 0.015:
                    sample_audio = cand
                    break
            except Exception:
                pass
    if sample_audio is None:
        raise HTTPException(
            status_code=404,
            detail="Aucune archive vocale récente disponible pour l'écoute comparative A/B (dicte d'abord une phrase).",
        )
    return await asyncio.to_thread(coordinator.studio_voice.build_ab_preview, sample_audio, strength)


# ------------------------------------------------------------------
# Appairage Mobile QR Code & Continuity Mic (/api/mobile/pairing*)
# ------------------------------------------------------------------
class MobileGatewayToggleInput(BaseModel):
    enabled: bool


@app.get("/api/mobile/pairing")
async def api_get_mobile_pairing(ip: Optional[str] = None, new_code: bool = False):
    # `new_code` : ouverture de l'écran d'appairage (crée un code s'il n'y en a pas de valable).
    # Le rafraîchissement périodique ne le passe pas : un code brûlé ne revient pas tout seul.
    return coordinator.mobile_gateway.get_pairing_info(selected_ip=ip, issue_code=new_code)


@app.post("/api/mobile/pairing/rotate")
async def api_rotate_mobile_pairing():
    return coordinator.mobile_gateway.rotate_token()


@app.post("/api/mobile/pairing/toggle")
async def api_toggle_mobile_pairing(payload: MobileGatewayToggleInput):
    coordinator.db.update_settings({"mobile_gateway_enabled": bool(payload.enabled)})
    if payload.enabled:
        coordinator.mobile_gateway.start()
    else:
        coordinator.mobile_gateway.stop()
    return coordinator.mobile_gateway.get_pairing_info()


@app.post("/api/mobile/pairing/code")
async def api_new_mobile_pairing_code():
    """Nouveau code d'inscription (8 chiffres, usage unique, 10 minutes), affiché sur le PC seulement."""
    return coordinator.mobile_gateway.new_enrollment_code()


@app.post("/api/mobile/pairing/devices/{device_id}/revoke")
async def api_revoke_mobile_device(device_id: str):
    return coordinator.mobile_gateway.revoke_device(device_id)


@app.post("/api/mobile/pairing/legacy")
async def api_toggle_mobile_pairing_legacy(payload: MobileGatewayToggleInput):
    """Ancienne écoute HTTP en clair (apps pas encore mises à jour), désactivée par défaut."""
    from engine.mobile_gateway import LEGACY_SETTING

    coordinator.db.update_settings({LEGACY_SETTING: bool(payload.enabled)})
    coordinator.mobile_gateway._restart_listeners()
    return coordinator.mobile_gateway.get_pairing_info()


# ------------------------------------------------------------------
# « Ask Kaona Memory » — Mémoire Vocale Globale Cross-Device (/api/memory/*)
# ------------------------------------------------------------------
class MemoryAskInput(BaseModel):
    question: str
    kind_filter: str = "all"


@app.get("/api/memory/search")
async def api_memory_search(q: str = "", kind: str = "all", limit: int = 20):
    return await asyncio.to_thread(coordinator.memory.search, q, kind, int(limit))


@app.post("/api/memory/ask")
async def api_memory_ask(payload: MemoryAskInput):
    settings = coordinator.db.get_settings()
    api_keys = coordinator.db.get_api_keys()
    return await asyncio.to_thread(
        coordinator.memory.ask_memory,
        payload.question,
        coordinator.llm,
        settings,
        api_keys,
        payload.kind_filter,
    )


@app.post("/api/memory/rebuild")
async def api_memory_rebuild():
    stats = await asyncio.to_thread(coordinator.memory.ensure_index, True)
    return {"ok": True, "stats": stats}


# ------------------------------------------------------------------
# Serveur MCP Local Intégré (/api/mcp*)
# ------------------------------------------------------------------
@app.get("/api/mcp/info")
async def api_mcp_info():
    return {
        "ok": True,
        "server_name": "kaona-speech-mcp",
        "http_endpoint": "http://127.0.0.1:18765/api/mcp",
        "tools_count": len(MCP_TOOLS_SCHEMA),
        "tools": [
            {"name": t["name"], "description": t["description"]}
            for t in MCP_TOOLS_SCHEMA
        ],
        "client_config": build_mcp_client_config_snippet(),
    }


@app.post("/api/mcp")
async def api_mcp_rpc(request: Request):
    body = await request.json()
    if isinstance(body, list):
        out = []
        for item in body:
            resp = await asyncio.to_thread(coordinator.mcp_dispatcher.handle_rpc, item)
            if resp is not None:
                out.append(resp)
        return out
    resp = await asyncio.to_thread(coordinator.mcp_dispatcher.handle_rpc, body)
    return resp if resp is not None else {"ok": True}


# ------------------------------------------------------------------
# Deliverable #1: Hardware-Aware Whisper Model Downloader (/api/models/*)
# ------------------------------------------------------------------
class WhisperModelDownloadInput(BaseModel):
    model_id: str = "large-v3-turbo"
    activate: bool = True


@app.get("/api/models/hardware-status")
async def api_models_hardware_status():
    return await asyncio.to_thread(coordinator.whisper.get_hardware_and_model_status)


@app.post("/api/models/download")
async def api_models_download(payload: WhisperModelDownloadInput):
    settings = coordinator.db.get_settings()
    strict_local = bool(settings.get("strict_local_only", False))

    def _on_prog(st: Dict[str, Any]) -> None:
        coordinator.ws_manager.broadcast_threadsafe({"type": "model_download_progress", "state": st})

    try:
        res = await asyncio.to_thread(
            coordinator.whisper.download_model_streaming,
            payload.model_id,
            payload.activate,
            strict_local,
            _on_prog,
        )
        if payload.activate and res.get("active_model_cached"):
            coordinator.db.update_settings({"whisper_model": payload.model_id})
        return res
    except (RuntimeError, ValueError) as err:
        raise HTTPException(status_code=400, detail=str(err))


@app.post("/api/models/cancel-download")
async def api_models_cancel_download():
    return coordinator.whisper.cancel_model_download()


# ------------------------------------------------------------------
# Deliverable #2: Windows UIPI Zero-UAC Elevated Bridge (/api/win32/uipi/*)
# ------------------------------------------------------------------
@app.get("/api/win32/uipi/status")
async def api_uipi_status():
    return await asyncio.to_thread(get_uipi_bridge_status)


@app.post("/api/win32/uipi/enable")
async def api_uipi_enable():
    try:
        st = await asyncio.to_thread(enable_uipi_bridge)
        coordinator.ws_manager.broadcast_threadsafe({"type": "uipi_bridge_updated", "status": st})
        return {"ok": True, **st}
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


@app.post("/api/win32/uipi/disable")
async def api_uipi_disable():
    st = await asyncio.to_thread(disable_uipi_bridge)
    coordinator.ws_manager.broadcast_threadsafe({"type": "uipi_bridge_updated", "status": st})
    return {"ok": True, **st}


# ------------------------------------------------------------------
# Deliverable #4: Neural CPU Speaker Diarization (/api/diarization/*)
# ------------------------------------------------------------------
@app.get("/api/diarization/status")
async def api_diarization_status():
    return speaker_diarizer.get_status()


@app.post("/api/diarization/download-model")
async def api_diarization_download():
    strict_local = bool(coordinator.db.get_settings().get("strict_local_only", False))

    def _on_prog(st: Dict[str, Any]) -> None:
        coordinator.ws_manager.broadcast_threadsafe({"type": "diarization_download_progress", "state": st})

    try:
        return await asyncio.to_thread(speaker_diarizer.download_model, _on_prog, strict_local)
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


# ------------------------------------------------------------------
# Deliverable #6: Encrypted .kaona-backup Vault Export & Restore (/api/vault/*)
# ------------------------------------------------------------------
class VaultExportInput(BaseModel):
    include_audio: bool = False
    include_voice_clones: bool = True
    password: Optional[str] = None


class VaultInspectInput(BaseModel):
    archive_base64: str
    password: Optional[str] = None


class VaultRestoreInput(BaseModel):
    archive_base64: str
    mode: str = "merge"  # 'merge' | 'replace'
    password: Optional[str] = None


@app.get("/api/vault/summary")
async def api_vault_summary():
    return await asyncio.to_thread(get_vault_summary, coordinator.db)


@app.post("/api/vault/export")
async def api_vault_export(payload: VaultExportInput):
    try:
        raw_bytes, filename, manifest = await asyncio.to_thread(
            create_vault_backup,
            coordinator.db,
            KAONA_VERSION,
            payload.include_audio,
            payload.include_voice_clones,
            payload.password,
        )
        return {
            "ok": True,
            "filename": filename,
            "size_mb": round(len(raw_bytes) / 1_048_576.0, 2),
            "manifest": manifest,
            "archive_base64": base64.b64encode(raw_bytes).decode("ascii"),
        }
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


@app.post("/api/vault/inspect")
async def api_vault_inspect(payload: VaultInspectInput):
    try:
        raw = base64.b64decode(payload.archive_base64)
        return await asyncio.to_thread(inspect_vault_backup, raw, payload.password)
    except PermissionError as err:
        raise HTTPException(status_code=403, detail=str(err))
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


@app.post("/api/vault/restore")
async def api_vault_restore(payload: VaultRestoreInput):
    try:
        raw = base64.b64decode(payload.archive_base64)
        res = await asyncio.to_thread(
            restore_vault_backup,
            coordinator.db,
            raw,
            payload.mode,
            payload.password,
        )
        # Refresh hotkeys & memory index after restore
        st = coordinator.db.get_settings()
        coordinator.hotkeys.update_config(st)
        threading.Thread(target=coordinator.memory.ensure_index, args=(True,), daemon=True).start()
        coordinator.ws_manager.broadcast_threadsafe({"type": "vault_restored", "mode": payload.mode})
        return res
    except PermissionError as err:
        raise HTTPException(status_code=403, detail=str(err))
    except Exception as err:
        raise HTTPException(status_code=400, detail=str(err))


# Kaona ID: sign in with the Kaona account and keep the dictionary, snippets, styles, notes,
# dictation history and LLM keys the same on every computer (engine/sync/kaona_id.py).
try:
    from engine.sync.kaona_id import install_kaona_id

    kaona_id_sync = install_kaona_id(app, coordinator)
except Exception as _kaona_id_err:  # the engine must start even if the sync cannot
    print(f"[Kaona ID] indisponible : {_kaona_id_err}", flush=True)


if __name__ == "__main__":
    # Loopback only by default. Opening to the network is an explicit choice
    # (KAONA_HOST=0.0.0.0), and then only /api/mobile/transcribe with KAONA_MOBILE_TOKEN.
    host = os.environ.get("KAONA_HOST", "127.0.0.1")
    if not engine_security.is_loopback_host(host):
        if os.environ.get("KAONA_MOBILE_TOKEN", "").strip():
            print(f"[Kaona] Écoute réseau sur {host} : seule /api/mobile/transcribe est joignable, avec le jeton mobile.", flush=True)
        else:
            print(f"[Kaona] Écoute réseau sur {host} sans KAONA_MOBILE_TOKEN : toute requête réseau sera refusée.", flush=True)
    port = int(os.environ.get("KAONA_PORT", "18765"))
    # Bail out BEFORE uvicorn runs the lifespan: startup() installs the global keyboard hook,
    # and a duplicate engine that dies on "port in use" would leave that hook orphaned.
    import socket
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    if hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
        probe.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
    try:
        probe.bind((host, port))
    except OSError:
        print(f"[Kaona] Port {port} already in use: another engine is running, exiting.", flush=True)
        sys.exit(0)
    finally:
        probe.close()
    uvicorn.run(app, host=host, port=port, log_level="info")
