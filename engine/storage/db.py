import os
import sys
import csv
import io
import json
import uuid
import time
import base64
import sqlite3
import hashlib
import hmac
import secrets
import struct
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


def resolve_user_vault_dir() -> Path:
    """
    Returns the per-user OS application data vault directory:
      - Windows: %LOCALAPPDATA%\\KaonaSpeech
      - macOS:   ~/Library/Application Support/KaonaSpeech
      - Linux:   ${XDG_DATA_HOME:-~/.local/share}/kaona-speech
    """
    override = os.environ.get("KAONA_VAULT_DIR")
    if override and override.strip():
        return Path(override.strip()).expanduser()
    if sys.platform == "win32":
        return Path(os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")) / "KaonaSpeech"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "KaonaSpeech"
    xdg_data = os.environ.get("XDG_DATA_HOME") or str(Path.home() / ".local" / "share")
    return Path(xdg_data) / "kaona-speech"


ROOT_DIR = Path(__file__).resolve().parent.parent.parent
DATA_DIR = ROOT_DIR / "data"
AUDIO_DIR = DATA_DIR / "audio"
DB_PATH = DATA_DIR / "kaona_flow.sqlite"
USER_VAULT_DIR = resolve_user_vault_dir()
USER_VAULT_DIR.mkdir(parents=True, exist_ok=True)
try:
    os.chmod(USER_VAULT_DIR, 0o700)
except OSError:
    pass
SECRETS_PATH = USER_VAULT_DIR / "secrets.dpapi"
LEGACY_SECRETS_PATH = DATA_DIR / "secrets.dpapi"
ENV_PATH = ROOT_DIR / ".env"

DATA_DIR.mkdir(parents=True, exist_ok=True)
try:
    os.chmod(DATA_DIR, 0o700)
except OSError:
    pass
AUDIO_DIR.mkdir(parents=True, exist_ok=True)
try:
    os.chmod(AUDIO_DIR, 0o700)
except OSError:
    pass
# Ensure legacy secrets.dpapi inside the application directory is removed so it is never bundled
if LEGACY_SECRETS_PATH.exists():
    try:
        LEGACY_SECRETS_PATH.unlink()
    except Exception:
        pass


def write_secure_file(path: Path, data: bytes) -> Path:
    """Writes a file atomically with strict 0600 permissions and ensures parent directory is 0700."""
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(target.parent, 0o700)
    except OSError:
        pass
    tmp = target.with_name(f"{target.name}.tmp.{secrets.token_hex(4)}")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.replace(tmp, target)
        try:
            os.chmod(target, 0o600)
        except OSError:
            pass
    finally:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass
    return target


# Initial dictionary seed: only the names of the Kaona apps and their usual
# misrecognitions. Personal vocabulary belongs in each user's own dictionary.
# The seed is upserted at every start and never deletes, so words already in a
# user's database stay there.
INITIAL_DICTIONARY_SEED = [
    ("Kaona", None, "kaona"),
    ("Kaonaya", None, "kaona"),
    ("Kaona Flow", None, "kaona"),
    ("Kaona Speech", None, "kaona"),
    ("Kaona Capture", None, "kaona"),
    ("Kaona Files", None, "kaona"),
    ("Kaona Frame", None, "kaona"),
    ("Kaona Lens", None, "kaona"),
    ("Kaona Darkroom", None, "kaona"),
    ("Kaona Player", None, "kaona"),
    ("Kaona Video", None, "kaona"),
    ("Kaona Music", None, "kaona"),
    ("Kaona Sample", None, "kaona"),
    ("Kaona Ya", "Kaonaya", "kaona"),
    ("Kaona Ia", "Kaonaya", "kaona"),
    ("Kaonaia", "Kaonaya", "kaona"),
    ("Kona Ya", "Kaonaya", "kaona"),
    ("Kaona Speach", "Kaona Speech", "kaona"),
    ("Kona Speech", "Kaona Speech", "kaona"),
    ("Kaona Simple", "Kaona Sample", "kaona"),
    ("Kaona Sampo", "Kaona Sample", "kaona"),
    ("Kaona Semple", "Kaona Sample", "kaona"),
    ("Kona Player", "Kaona Player", "kaona"),
]

INITIAL_SNIPPETS_SEED = [
    (
        "formule de politesse",
        "Je vous prie d'agréer l'expression de mes salutations distinguées.",
        "general",
    ),
    (
        "organize thoughts prompt",
        "Organize these unstructured thoughts into a clear, polished version without adding, removing, or changing meaning. Improve flow and readability while keeping all original ideas intact.",
        "prompt",
    ),
]

INITIAL_STYLE_PROFILES = [
    {
        "id": "code",
        "name": "Code & AI Agents",
        "description": "Prompts techniques structurés pour Antigravity, VS Code, Claude, ChatGPT, Gemini & terminaux",
        "app_patterns": [
            "antigravity",
            "code",
            "cursor",
            "windsurf",
            "claude",
            "chatgpt",
            "gemini",
            "windowsterminal",
            "powershell",
            "cmd",
            "wezterm",
            "warp",
        ],
        "tone_prompt": (
            "Tu formates une dictée destinée à un assistant de code IA (Antigravity / Claude / IDE) ou un éditeur de code. "
            "Reste très fidèle à la formulation, à la longueur et aux mots naturels de l'utilisateur : ne raccourcis jamais ses phrases et ne supprime aucune proposition. "
            "Conserve scrupuleusement tous les termes techniques, noms de variables, chemins de fichiers et commandes. "
            "Entoure de backticks (`...`) uniquement les noms de fichiers, chemins ou symboles de code explicites."
        ),
        "auto_format_lists": 1,
        "preserve_technical_terms": 1,
    },
    {
        "id": "chat",
        "name": "Discord & Messagerie",
        "description": "Ton naturel, spontané et fluide pour Discord, WhatsApp, Messenger",
        "app_patterns": [
            "discord",
            "whatsapp",
            "telegram",
            "messenger",
            "signal",
            "slack",
        ],
        "tone_prompt": (
            "Tu formates un message instantané (Discord / Chat). Garde un ton naturel, spontané, humain et fluide, "
            "sans raccourcir ni condenser les phrases. "
            "Évite le style trop formel ou corporatif."
        ),
        "auto_format_lists": 0,
        "preserve_technical_terms": 1,
    },
    {
        "id": "email",
        "name": "Mail & Rédaction Pro",
        "description": "Style professionnel soigné, paragraphes aérés pour Spark, Gmail, Outlook, Word, Malt",
        "app_patterns": [
            "spark",
            "outlook",
            "thunderbird",
            "winword",
            "notion",
            "obsidian",
            "gmail",
            "malt.fr",
        ],
        "tone_prompt": (
            "Tu formates un e-mail ou un document professionnel. Utilise une syntaxe soignée, une ponctuation irréprochable "
            "et découpe le texte en paragraphes aérés et lisibles, tout en restant fidèle aux mots, à la longueur et au ton naturel de l'utilisateur."
        ),
        "auto_format_lists": 1,
        "preserve_technical_terms": 1,
    },
    {
        "id": "creative",
        "name": "MAO & Montage Vidéo",
        "description": "FL Studio, DaVinci Resolve, Rekordbox — orienté production musicale/vidéo",
        "app_patterns": [
            "fl64",
            "fl studio",
            "resolve",
            "ableton",
            "neothesia",
            "rekordbox",
        ],
        "tone_prompt": (
            "Tu formates une note ou recherche dans un logiciel de création musicale (FL Studio) ou vidéo (DaVinci Resolve). "
            "Privilégie l'orthographe exacte des plugins VST, accords, BPM et effets, sans raccourcir la dictée."
        ),
        "auto_format_lists": 0,
        "preserve_technical_terms": 1,
    },
    {
        "id": "default",
        "name": "Universel (Par défaut)",
        "description": "Nettoyage intelligent universel pour toutes les autres applications et navigateurs",
        "app_patterns": [],
        "tone_prompt": (
            "Nettoie la dictée vocale pour produire un texte fluide, naturel, correctement ponctué et fidèle à 100% "
            "à l'intention et au vocabulaire de l'utilisateur."
        ),
        "auto_format_lists": 1,
        "preserve_technical_terms": 1,
    },
]

DEFAULT_OLLAMA_MODEL = "qwen3.5:9b"
OLLAMA_KEEP_ALIVE = "10m"

# Shortcut defaults of earlier versions. A setting still holding one of them is moved to the
# current default once (stored value kept as is when the user had changed it).
LEGACY_SHORTCUT_DEFAULTS: Dict[str, Tuple[str, ...]] = {
    "shortcut_ptt": ("RightCtrl", "RightAlt"),
    "shortcut_handsfree": ("Ctrl+Shift+Alt",),
    "shortcut_command": ("Alt+:",),
    "shortcut_selection_rewrite": ("Alt+:",),
    "shortcut_quick_rephrase": ("Alt+;",),
    "shortcut_quick_rephrase_prev": ("Alt+Shift+;",),
    "shortcut_context_basket": ("Alt+Shift+!",),
    "shortcut_conference_bookmark": ("Alt+B",),
    "shortcut_vision_aware": ("Alt+!",),
    "shortcut_paste_last": ("Shift+Alt+Z",),
}
SHORTCUT_MIGRATION_MARKER = "__shortcut_defaults_v2"


def migrate_shortcut_defaults(stored: Dict[str, Any]) -> Dict[str, Any]:
    """Settings to write so that shortcuts left at an older default take the current one.

    Pure: `stored` is the settings table as read. Shortcuts the user changed are not touched."""
    changes: Dict[str, Any] = {}
    norm = lambda v: str(v or "").strip().lower().replace(" ", "")
    for key, olds in LEGACY_SHORTCUT_DEFAULTS.items():
        if key in stored and norm(stored[key]) in {norm(o) for o in olds}:
            changes[key] = DEFAULT_SETTINGS[key]
    # The second dictation shortcut used to be Ctrl+Win: it is now the main one.
    if norm(stored.get("shortcut_ptt_alt", "")) == "ctrl+win":
        main = changes.get("shortcut_ptt", stored.get("shortcut_ptt"))
        if norm(main) == "ctrl+win":
            changes["shortcut_ptt_alt"] = ""
    return changes


DEFAULT_SETTINGS: Dict[str, Any] = {
    # Shortcuts (Virtual-Key codes or readable names; supports both!)
    # Global defaults: hold Ctrl+Win to dictate, Ctrl+Win+Space for hands-free (macOS: Fn and
    # Fn+Space). Every other action has no default shortcut: an empty value means "none", and any
    # combination can be assigned in Settings. Shift+Escape cancels a dictation in progress.
    "shortcut_ptt": "Ctrl+Win",
    "shortcut_ptt_alt": "",
    "shortcut_handsfree": "Ctrl+Win+Space",
    "shortcut_command": "",
    "shortcut_selection_rewrite": "",
    "shortcut_quick_rephrase": "",
    "shortcut_quick_rephrase_prev": "",
    "shortcut_context_basket": "",
    "shortcut_conference_bookmark": "",
    "shortcut_vision_aware": "",
    "shortcut_paste_last": "",
    "shortcut_dismiss": "Shift+Escape",
    "double_tap_ptt_for_handsfree": True,
    "tap_ptt_to_toggle": True,
    "keyboard_layout": "azerty",  # 'azerty' | 'qwerty'
    # Audio & Microphone
    "preferred_mic_strategy": "auto",
    "preferred_mic_substring": "auto",
    "watchdog_enabled": True,
    "watchdog_timeout_ms": 95,
    "preroll_ms": 300,
    "play_sound_cues": True,
    "auto_duck_audio": False,
    "auto_duck_level": 0.15,
    "whispering_mode": False,  # Optional night/whisper boost mode
    # Brain / ASR + LLM Pipeline
    "pipeline_mode": "hybrid_turbo",  # 'hybrid_turbo' | 'multimodal_audio' | 'local_offline'
    "whisper_model": "large-v3-turbo",
    "whisper_language": "fr+en",  # 'fr+en' | 'fr' | 'en' | 'auto'
    "llm_provider": "gemini",  # 'gemini' | 'ollama' | 'deepseek' | 'claude' | 'openai'
    "gemini_model": "gemini-3.5-flash",
    "ollama_model": DEFAULT_OLLAMA_MODEL,
    "deepseek_model": "deepseek-chat",
    "claude_model": "claude-3-5-haiku-latest",
    "openai_model": "gpt-4o-mini",
    # Instant Translation
    "translate_dictation_to": "off",  # 'off' | 'en' | 'fr' | 'es' | 'de' | 'it' | 'pt' | 'ja'
    "voice_translation_commands": True,
    "voice_commands_config": {},
    "conference_live_translate_to": "fr",  # 'off' | 'fr' | 'en' | 'es' | 'de'
    # Features & Pill Visibility (Streamer / Discreet Modes)
    "auto_learn_dictionary": True,
    "style_detection_enabled": True,
    "remove_fillers": True,
    "resolve_backtracking": True,
    "merge_stutters": True,
    "detect_intonation": True,
    "open_at_login": False,
    "start_minimized": True,
    "pill_position": {"x": None, "y": None},
    "pill_screen_anchor": "bottom-center",  # 'bottom-center' | 'top-center' | 'bottom-right' | 'bottom-left' | 'top-right'
    "pill_caption_position": "above",  # 'above' | 'below' | 'merged'
    "pill_surface_style": "glassmorphism",  # 'glassmorphism' | 'translucent' | 'dark_solid' | 'frosted_light'
    "pill_opacity": 0.88,
    "pill_blur_px": 22,
    "pill_accent_primary": "#c4a8ff",
    "pill_dual_accent_enabled": True,
    "pill_accent_secondary": "#8fd3ff",
    "pill_glow_intensity": "medium",  # 'none' | 'subtle' | 'medium' | 'intense'
    "pill_show_logo": True,
    "pill_show_app_name": True,
    "pill_target_label_mode": "app_name",  # 'app_name' | 'style_name' | 'hidden'
    "pill_show_timer": True,
    "pill_show_shortcut": True,
    "hide_pill_in_screen_capture": False,
    "show_pill_in_dictation": True,
    "show_pill_outside_dictation": True,
    "oled_auto_hide": False,
    "show_pill_in_conference": True,
    "streamer_discreet_mode": False,
    "unfocused_floating_notepad": True,
    "conference_capture_system_audio": True,
    "preferred_loopback_substring": "auto",
    "auto_detect_calls": True,
    # Application Interface Language ('auto' detects installer/OS language; falls back to 'en')
    "ui_language": "auto",
    # Local GPU VRAM Optimization & Kaona Suite Shared Engine Bridge
    "vram_saver_mode": True,  # CUDA int8_float16 (~920 MB instead of ~1850 MB)
    "vram_idle_unload_minutes": 0,  # 0 = keep loaded (auto-yields if free VRAM < 1.4 GB), >0 = hibernate VRAM after N min idle
    "vram_auto_yield_pressure": True,  # Free VRAM automatically if GPU free memory < 1.4 GB
    "suite_bridge_enabled": True,  # Share engine on 127.0.0.1:18765/api/suite/* for Kaona apps
    # Storage Opus Compression, Disk Retention, Studio Voice, Live Pill, Mobile Continuity & Onboarding
    "audio_opus_compression": True,
    "audio_retention_days": 90,  # 0 = keep forever, 7 / 30 / 90 / 365 days
    "studio_voice_enabled": True,  # GTCRN 16 kHz Neural Denoise & Dereverb (0 MB GPU VRAM)
    "studio_voice_strength": 0.80,
    "live_pill_streaming": True,  # Real-time word-by-word caption in Floating Pill
    "live_pill_realtime_correction": True,  # Live sliding-context + deterministic + AI orthography correction in pill
    "live_cursor_typing": False,  # Optional Zero-Wait Live Cursor Typing while speaking
    "mobile_gateway_enabled": False,  # Passerelle mobile (TLS, port 18768) désactivée par défaut
    "mobile_gateway_legacy_http": False,  # Ancienne écoute HTTP en clair (18766), apps non mises à jour
    "mobile_remote_submit_enabled": False,  # Entrée / collage multi-ligne en terminal depuis le téléphone
    "onboarding_completed": False,
    "strict_local_only": False,  # 1-Click 100% Local Air-Gapped Sovereignty Lock (zero external cloud calls)
    # Kaona ID Cloud Sync Granular Opt-Ins (disabled by default for privacy sovereignty)
    "kaona_id_sync_keys": False,
    "kaona_id_sync_history": False,
    "kaona_id_sync_conferences": False,
    "kaona_id_sync_voiceprints": False,
    "user_display_name": "",
    "workspace_roots": [],
}

SUPPORTED_UI_LANGUAGES = (
    "en", "fr", "es", "de", "it", "pt", "nl", "pl", "tr", "ru", "ar", "sv", "ja", "ko", "zh",
)

# NSIS / Windows LCID primary & full IDs -> ISO 639-1 code
_LCID_TO_LANG: Dict[int, str] = {
    0x09: "en", 1033: "en", 2057: "en", 3081: "en", 4105: "en",
    0x0C: "fr", 1036: "fr", 2060: "fr", 3084: "fr", 4108: "fr",
    0x0A: "es", 1034: "es", 2058: "es", 3082: "es", 11274: "es",
    0x07: "de", 1031: "de", 2055: "de", 3079: "de",
    0x10: "it", 1040: "it", 2064: "it",
    0x16: "pt", 1046: "pt", 2070: "pt",
    0x13: "nl", 1043: "nl", 2067: "nl",
    0x15: "pl", 1045: "pl",
    0x1F: "tr", 1055: "tr",
    0x19: "ru", 1049: "ru",
    0x11: "ja", 1041: "ja",
    0x04: "zh", 2052: "zh", 1028: "zh", 3076: "zh",
    0x12: "ko", 1042: "ko",
    0x01: "ar", 1025: "ar", 3073: "ar",
    0x1D: "sv", 1053: "sv", 2077: "sv",
}

_detected_ui_lang_cache: Optional[Dict[str, str]] = None


def normalize_ui_language_code(raw: Optional[str]) -> Optional[str]:
    if not raw:
        return None
    clean = str(raw).strip().strip('"').strip("'")
    if not clean:
        return None
    if clean.isascii() and clean.isdigit() and len(clean) <= 12:  # chiffres ASCII
        lcid = int(clean)
        return _LCID_TO_LANG.get(lcid) or _LCID_TO_LANG.get(lcid & 0x3FF)
    lower = clean.lower().replace("_", "-")
    primary = lower.split("-")[0].split(".")[0]
    if primary in SUPPORTED_UI_LANGUAGES:
        return primary
    name_map = {
        "english": "en", "french": "fr", "francais": "fr", "français": "fr",
        "spanish": "es", "espanol": "es", "español": "es",
        "german": "de", "deutsch": "de", "italian": "it", "italiano": "it",
        "portuguese": "pt", "portugues": "pt", "português": "pt",
        "dutch": "nl", "nederlands": "nl", "polish": "pl", "polski": "pl",
        "turkish": "tr", "turkce": "tr", "türkçe": "tr",
        "russian": "ru", "japanese": "ja", "chinese": "zh",
        "simpchinese": "zh", "tradchinese": "zh",
        "korean": "ko", "arabic": "ar", "swedish": "sv", "svenska": "sv",
    }
    return name_map.get(primary)


def detect_system_ui_language(force: bool = False) -> Dict[str, str]:
    """
    Detect the language used during installation or configured on the host OS.
    Defaults strictly to English ('en') whenever unknown or unsupported.
    """
    global _detected_ui_lang_cache
    if _detected_ui_lang_cache is not None and not force:
        return _detected_ui_lang_cache

    source = "default"
    raw_locale = "en-US"
    resolved = "en"

    # 1. Explicit installer language marker (env var, install-language.txt, or Windows Registry)
    candidates: List[tuple[str, str]] = []
    for env_key in ("KAONA_INSTALL_LANG", "KAONA_LANG"):
        val = os.environ.get(env_key)
        if val:
            candidates.append(("installer_env", val))

    install_marker_paths = [
        USER_VAULT_DIR / "install-language.txt",
        Path.home() / "Library" / "Application Support" / "KaonaSpeech" / "install-language.txt",
        Path.home() / ".config" / "kaona-speech" / "install-language.txt",
    ]
    for mp in install_marker_paths:
        try:
            if mp.exists():
                txt = mp.read_text(encoding="utf-8", errors="ignore").strip()
                if txt:
                    candidates.append(("installer_file", txt))
                    break
        except Exception:
            pass

    if os.name == "nt":
        try:
            import winreg
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\KaonaSpeech") as rk:
                for reg_name in ("InstallLanguage", "Installer Language"):
                    try:
                        rval, _ = winreg.QueryValueEx(rk, reg_name)
                        if rval is not None:
                            candidates.append(("installer_registry", str(rval)))
                            break
                    except OSError:
                        pass
        except Exception:
            pass

        # 2. Windows native UI / User Locale (bypasses Chromium --lang=en-US)
        try:
            import ctypes
            k32 = ctypes.windll.kernel32
            ui_lcid = int(k32.GetUserDefaultUILanguage())
            buf = ctypes.create_unicode_buffer(85)
            if k32.GetUserDefaultLocaleName(buf, 85) > 0 and buf.value:
                candidates.append(("windows_locale", buf.value))
            if ui_lcid:
                candidates.append(("windows_ui_lcid", str(ui_lcid)))
        except Exception:
            pass
    else:
        # macOS / Linux native OS language
        try:
            import sys
            if sys.platform == "darwin":
                import subprocess
                out = subprocess.check_output(
                    ["defaults", "read", "-g", "AppleLanguages"],
                    text=True,
                    errors="ignore",
                    timeout=1.5,
                )
                for line in out.splitlines():
                    cleaned = line.strip().strip(",").strip('"').strip("'")
                    if cleaned and cleaned not in ("(", ")"):
                        candidates.append(("macos_apple_languages", cleaned))
                        break
        except Exception:
            pass
        for env_loc in ("LC_ALL", "LC_MESSAGES", "LANG"):
            val = os.environ.get(env_loc)
            if val and val.upper() not in ("C", "POSIX", "C.UTF-8"):
                candidates.append(("posix_env", val))

    for cand_source, cand_raw in candidates:
        norm = normalize_ui_language_code(cand_raw)
        if norm:
            source = cand_source
            raw_locale = str(cand_raw).strip()
            resolved = norm
            break

    _detected_ui_lang_cache = {
        "language": resolved,  # Always one of SUPPORTED_UI_LANGUAGES, default 'en'
        "raw_locale": raw_locale,
        "source": source,
    }
    return _detected_ui_lang_cache


def _xor_blake2b_stream(payload: bytes, key: bytes, nonce: bytes) -> bytes:
    if not payload:
        return b""
    blocks = (len(payload) + 63) // 64
    ks = bytearray()
    pack_u64 = struct.Struct("<Q").pack
    for i in range(blocks):
        ks.extend(hashlib.blake2b(nonce + pack_u64(i), key=key, digest_size=64).digest())
    return bytes(a ^ b for a, b in zip(payload, memoryview(ks)[: len(payload)]))


# Where the vault key came from the last time it was needed: "keyring" or "file" (None: not yet).
_VAULT_KEY_SOURCE: Optional[str] = None


def vault_key_storage() -> str:
    """"keyring", "file" or "unknown", without touching the keyring (polled by the Linux UI).

    Without Secret Service (no D-Bus session, minimal desktop) the key sits in
    .vault_key next to the vault, 0600: safe from other accounts, not from a program of the same
    account. The UI says so instead of letting BYOK keys look as protected as with a keyring."""
    if _VAULT_KEY_SOURCE:
        return _VAULT_KEY_SOURCE
    return "file" if (USER_VAULT_DIR / ".vault_key").exists() else "unknown"


def _get_or_create_vault_master_key() -> bytes:
    """Retrieves or creates a 256-bit symmetric key for encrypting secrets when OS DPAPI is not available.
    Prefers OS keyring (macOS Keychain / Linux Secret Service); falls back to a 0600 file in the vault."""
    global _VAULT_KEY_SOURCE
    try:
        import keyring

        k = keyring.get_password("Kaona Speech", "vault_master_key_v1")
        if k and len(k) == 64:
            _VAULT_KEY_SOURCE = "keyring"
            return bytes.fromhex(k)
        new_key = secrets.token_bytes(32)
        try:
            keyring.set_password("Kaona Speech", "vault_master_key_v1", new_key.hex())
            _VAULT_KEY_SOURCE = "keyring"
            return new_key
        except Exception:
            pass
    except Exception:
        pass

    _VAULT_KEY_SOURCE = "file"
    key_file = USER_VAULT_DIR / ".vault_key"
    if key_file.exists():
        try:
            raw = key_file.read_bytes()
            if len(raw) == 32:
                return raw
        except Exception:
            pass

    new_key = secrets.token_bytes(32)
    write_secure_file(key_file, new_key)
    return new_key


VAULT_MAGIC_V1 = b"KAONA_ENC_V1\x00\x01\x00\x00"  # 16 bytes


def _sync_net_guard(settings: Dict[str, Any]) -> None:
    """Applique le mode strict au garde réseau du processus."""
    try:
        from ..net_guard import set_strict
    except ImportError:
        from engine.net_guard import set_strict
    set_strict(bool((settings or {}).get("strict_local_only", False)))


# Keyring entry used by _encrypt_bytes when no entry is named: the BYOK keys (secrets.dpapi). Any
# other secret names its own entry, or it would overwrite the keys (and the keys would overwrite it).
DEFAULT_KEYRING_ENTRY = "api-keys"
_KEYRING_MARKER = b"keyring:v1"


class SecureStoreUnavailable(RuntimeError):
    """Neither DPAPI nor an OS keyring can hold this secret (_encrypt_bytes with require_os_store)."""


def is_file_key_blob(enc: bytes) -> bool:
    """True when what protects this blob is at most a key file next to it (or nothing: "local64:")."""
    return enc.startswith(VAULT_MAGIC_V1) or enc.strip().startswith(b"local64:")


def _encrypt_bytes(raw: bytes, keyring_entry: str = DEFAULT_KEYRING_ENTRY, require_os_store: bool = False) -> bytes:
    """Encrypts raw bytes using Windows DPAPI if on Windows/win32crypt is available.
    Otherwise uses OS keyring + authenticated stream encryption (blake2b + HMAC-SHA256).
    Never outputs plaintext base64.

    keyring_entry: the keyring entry (service "Kaona Speech") that holds this secret off Windows.
    The marker written to the file names it, except for the default entry (old files: b"keyring:v1").
    require_os_store: raise SecureStoreUnavailable instead of falling back to the vault key."""
    if sys.platform == "win32":
        try:
            import win32crypt

            return win32crypt.CryptProtectData(raw, "KaonaFlowSecrets", None, None, None, 0)
        except Exception:
            pass

    # Try OS keyring / system keychain for API keys if available
    try:
        import keyring

        keyring.set_password("Kaona Speech", keyring_entry, raw.decode("utf-8"))
        if keyring_entry == DEFAULT_KEYRING_ENTRY:
            return _KEYRING_MARKER
        return _KEYRING_MARKER + b":" + keyring_entry.encode("ascii")
    except Exception:
        pass

    if require_os_store:
        raise SecureStoreUnavailable("No DPAPI and no OS keyring on this computer")

    # Authenticated encryption with local vault master key
    mk = _get_or_create_vault_master_key()
    salt = secrets.token_bytes(16)
    nonce = secrets.token_bytes(16)
    enc_k = hashlib.blake2b(b"enc" + salt, key=mk, digest_size=32).digest()
    mac_k = hashlib.blake2b(b"mac" + salt, key=mk, digest_size=32).digest()
    ct = _xor_blake2b_stream(raw, enc_k, nonce)
    tag = hmac.new(mac_k, VAULT_MAGIC_V1 + salt + nonce + ct, hashlib.sha256).digest()
    return VAULT_MAGIC_V1 + salt + nonce + ct + tag


def _decrypt_bytes(enc: bytes) -> bytes:
    """Decrypts bytes produced by _encrypt_bytes, handling DPAPI, keyring, authenticated vault format,
    and legacy formats (with automatic migration)."""
    enc_clean = enc.strip()
    entry = None
    if enc_clean in (_KEYRING_MARKER, b"keychain:v1"):
        entry = DEFAULT_KEYRING_ENTRY
    elif enc_clean.startswith(_KEYRING_MARKER + b":") and len(enc_clean) <= 80:
        entry = enc_clean[len(_KEYRING_MARKER) + 1 :].decode("ascii", "replace")
    if entry:
        try:
            import keyring

            pw = keyring.get_password("Kaona Speech", entry)
            if pw:
                return pw.encode("utf-8")
        except Exception:
            pass

    if enc.startswith(VAULT_MAGIC_V1):
        if len(enc) < 16 + 16 + 16 + 32:
            raise ValueError("Corrupted encrypted secrets payload")
        salt = enc[16:32]
        nonce = enc[32:48]
        tag = enc[-32:]
        ct = enc[48:-32]
        mk = _get_or_create_vault_master_key()
        enc_k = hashlib.blake2b(b"enc" + salt, key=mk, digest_size=32).digest()
        mac_k = hashlib.blake2b(b"mac" + salt, key=mk, digest_size=32).digest()
        expected_tag = hmac.new(mac_k, VAULT_MAGIC_V1 + salt + nonce + ct, hashlib.sha256).digest()
        if not hmac.compare_digest(tag, expected_tag):
            raise ValueError("Invalid secrets MAC tag: vault key mismatch or tampered file")
        return _xor_blake2b_stream(ct, enc_k, nonce)

    if sys.platform == "win32":
        try:
            import win32crypt

            _, dec = win32crypt.CryptUnprotectData(enc, None, None, None, 0)
            return dec
        except Exception:
            pass

    # Legacy fallback formats (for seamless upgrade)
    if enc_clean.startswith(b"local64:"):
        return base64.b64decode(enc_clean[len(b"local64:") :])

    try:
        # Check if legacy base64
        dec = base64.b64decode(enc)
        # Verify if dec is valid UTF-8 JSON
        json.loads(dec.decode("utf-8"))
        return dec
    except Exception:
        pass

    raise ValueError("Unable to decrypt secrets: unsupported format or missing credentials")


class DatabaseManager:
    def __init__(self, db_path: Path = DB_PATH):
        self.db_path = db_path
        self._lock = threading.RLock()
        self._init_db()
        try:
            _sync_net_guard(self.get_settings())
        except Exception:
            pass

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path), timeout=15.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute("PRAGMA synchronous=NORMAL;")
        return conn

    def _init_db(self) -> None:
        with self._lock:
            conn = self._connect()
            try:
                conn.executescript(
                    """
                    CREATE TABLE IF NOT EXISTS history (
                        id TEXT PRIMARY KEY,
                        created_at TEXT NOT NULL,
                        timestamp_ms INTEGER NOT NULL,
                        raw_text TEXT NOT NULL,
                        polished_text TEXT NOT NULL,
                        selected_context TEXT,
                        mode TEXT NOT NULL DEFAULT 'dictation',
                        pipeline_mode TEXT NOT NULL DEFAULT 'hybrid_turbo',
                        llm_provider TEXT NOT NULL DEFAULT 'gemini',
                        llm_model TEXT,
                        app_name TEXT,
                        app_exe TEXT,
                        window_title TEXT,
                        style_id TEXT DEFAULT 'default',
                        audio_path TEXT,
                        duration_sec REAL DEFAULT 0.0,
                        word_count INTEGER DEFAULT 0,
                        wpm INTEGER DEFAULT 0,
                        asr_latency_ms INTEGER DEFAULT 0,
                        llm_latency_ms INTEGER DEFAULT 0,
                        total_latency_ms INTEGER DEFAULT 0,
                        watchdog_recoveries INTEGER DEFAULT 0,
                        status TEXT NOT NULL DEFAULT 'success',
                        error_message TEXT
                    );

                    CREATE INDEX IF NOT EXISTS idx_history_timestamp ON history(timestamp_ms DESC);

                    CREATE TABLE IF NOT EXISTS dictionary (
                        id TEXT PRIMARY KEY,
                        word TEXT NOT NULL UNIQUE COLLATE NOCASE,
                        replacement TEXT,
                        category TEXT NOT NULL DEFAULT 'personal',
                        source TEXT NOT NULL DEFAULT 'manual',
                        frequency_used INTEGER NOT NULL DEFAULT 0,
                        is_active INTEGER NOT NULL DEFAULT 1,
                        created_at TEXT NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS snippets (
                        id TEXT PRIMARY KEY,
                        trigger_phrase TEXT NOT NULL UNIQUE COLLATE NOCASE,
                        expansion TEXT NOT NULL,
                        category TEXT NOT NULL DEFAULT 'general',
                        frequency_used INTEGER NOT NULL DEFAULT 0,
                        is_active INTEGER NOT NULL DEFAULT 1,
                        created_at TEXT NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS style_profiles (
                        id TEXT PRIMARY KEY,
                        name TEXT NOT NULL,
                        description TEXT,
                        app_patterns TEXT NOT NULL,
                        tone_prompt TEXT NOT NULL,
                        auto_format_lists INTEGER NOT NULL DEFAULT 1,
                        preserve_technical_terms INTEGER NOT NULL DEFAULT 1,
                        language TEXT NOT NULL DEFAULT 'default',
                        is_builtin INTEGER NOT NULL DEFAULT 0,
                        updated_at TEXT NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS settings (
                        key TEXT PRIMARY KEY,
                        value TEXT NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS maudio_events (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        timestamp_ms INTEGER NOT NULL,
                        event_type TEXT NOT NULL,
                        details TEXT
                    );

                    CREATE TABLE IF NOT EXISTS notes (
                        id TEXT PRIMARY KEY,
                        title TEXT NOT NULL,
                        content TEXT NOT NULL,
                        created_at TEXT NOT NULL,
                        updated_at TEXT NOT NULL,
                        timestamp_ms INTEGER NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS recoverable_dictations (
                        id TEXT PRIMARY KEY,
                        timestamp_ms INTEGER NOT NULL,
                        created_at TEXT NOT NULL,
                        audio_path TEXT NOT NULL,
                        duration_sec REAL NOT NULL DEFAULT 0.0,
                        reason TEXT NOT NULL DEFAULT 'Interrompue',
                        app_name TEXT,
                        window_title TEXT,
                        partial_text TEXT
                    );

                    CREATE TABLE IF NOT EXISTS conferences (
                        id TEXT PRIMARY KEY,
                        title TEXT NOT NULL,
                        participants_json TEXT NOT NULL DEFAULT '[]',
                        segments_json TEXT NOT NULL DEFAULT '[]',
                        full_transcript TEXT NOT NULL DEFAULT '',
                        compacted_summary TEXT NOT NULL DEFAULT '',
                        compacted_data_json TEXT NOT NULL DEFAULT '{}',
                        human_notes TEXT NOT NULL DEFAULT '',
                        granola_summary TEXT NOT NULL DEFAULT '',
                        audio_path TEXT,
                        duration_sec REAL NOT NULL DEFAULT 0.0,
                        word_count INTEGER NOT NULL DEFAULT 0,
                        status TEXT NOT NULL DEFAULT 'completed',
                        created_at TEXT NOT NULL,
                        updated_at TEXT NOT NULL,
                        timestamp_ms INTEGER NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS speaker_voiceprints (
                        id TEXT PRIMARY KEY,
                        speaker_name TEXT NOT NULL UNIQUE COLLATE NOCASE,
                        f0_hz REAL NOT NULL DEFAULT 140.0,
                        centroid_hz REAL NOT NULL DEFAULT 1400.0,
                        low_ratio REAL NOT NULL DEFAULT 0.55,
                        embedding_json TEXT NOT NULL DEFAULT '[]',
                        model_kind TEXT NOT NULL DEFAULT 'acoustic',
                        sample_count INTEGER NOT NULL DEFAULT 1,
                        updated_at TEXT NOT NULL
                    );

                    CREATE INDEX IF NOT EXISTS idx_history_status_ts ON history(status, timestamp_ms DESC);
                    CREATE INDEX IF NOT EXISTS idx_conferences_ts ON conferences(timestamp_ms DESC);
                    CREATE INDEX IF NOT EXISTS idx_notes_ts ON notes(timestamp_ms DESC);
                    CREATE INDEX IF NOT EXISTS idx_recoverable_ts ON recoverable_dictations(timestamp_ms DESC);
                    """
                )
                existing_conf_cols = {c["name"] for c in conn.execute("PRAGMA table_info(conferences)").fetchall()}
                if "human_notes" not in existing_conf_cols:
                    conn.execute("ALTER TABLE conferences ADD COLUMN human_notes TEXT NOT NULL DEFAULT ''")
                # `granola_summary` holds the hybrid notes. Old name kept on purpose: it is the column of
                # existing databases and the field synced with the Kaona ID account and the phones.
                if "granola_summary" not in existing_conf_cols:
                    conn.execute("ALTER TABLE conferences ADD COLUMN granola_summary TEXT NOT NULL DEFAULT ''")
                existing_vp_cols = {c["name"] for c in conn.execute("PRAGMA table_info(speaker_voiceprints)").fetchall()}
                if "embedding_json" not in existing_vp_cols:
                    conn.execute("ALTER TABLE speaker_voiceprints ADD COLUMN embedding_json TEXT NOT NULL DEFAULT '[]'")
                if "model_kind" not in existing_vp_cols:
                    conn.execute("ALTER TABLE speaker_voiceprints ADD COLUMN model_kind TEXT NOT NULL DEFAULT 'acoustic'")
                existing_sp_cols = {c["name"] for c in conn.execute("PRAGMA table_info(style_profiles)").fetchall()}
                if "language" not in existing_sp_cols:
                    conn.execute("ALTER TABLE style_profiles ADD COLUMN language TEXT NOT NULL DEFAULT 'default'")
                if "is_builtin" not in existing_sp_cols:
                    conn.execute("ALTER TABLE style_profiles ADD COLUMN is_builtin INTEGER NOT NULL DEFAULT 0")
                    conn.execute("UPDATE style_profiles SET is_builtin=1 WHERE id IN ('code', 'chat', 'email', 'creative', 'default')")
                self._seed_defaults(conn)
                conn.commit()
            finally:
                conn.close()

    def _seed_defaults(self, conn: sqlite3.Connection) -> None:
        now_iso = datetime.now(timezone.utc).isoformat()
        # 1. Seed Dictionary
        for word, replacement, category in INITIAL_DICTIONARY_SEED:
            conn.execute(
                """
                INSERT INTO dictionary (id, word, replacement, category, source, frequency_used, is_active, created_at)
                VALUES (?, ?, ?, ?, 'seed', 0, 1, ?)
                ON CONFLICT(word) DO UPDATE SET
                    replacement = COALESCE(dictionary.replacement, excluded.replacement)
                """,
                (str(uuid.uuid4()), word, replacement, category, now_iso),
            )

        # Clean any legacy HTML <ul><li> tags from imported Wispr Flow history rows
        html_rows = conn.execute(
            "SELECT id, polished_text FROM history WHERE polished_text LIKE '%<li%' OR polished_text LIKE '%<ul%'"
        ).fetchall()
        if html_rows:
            import re
            for hr in html_rows:
                cleaned = re.sub(r"</?ul[^>]*>", "\n", hr["polished_text"], flags=re.IGNORECASE)
                cleaned = re.sub(r"<li[^>]*>\s*", "\n- ", cleaned, flags=re.IGNORECASE)
                cleaned = re.sub(r"\s*</li>", "", cleaned, flags=re.IGNORECASE)
                cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
                conn.execute("UPDATE history SET polished_text=? WHERE id=?", (cleaned, hr["id"]))

        # 2. Seed Snippets
        for trigger, expansion, category in INITIAL_SNIPPETS_SEED:
            conn.execute(
                """
                INSERT OR IGNORE INTO snippets (id, trigger_phrase, expansion, category, frequency_used, is_active, created_at)
                VALUES (?, ?, ?, ?, 0, 1, ?)
                """,
                (str(uuid.uuid4()), trigger, expansion, category, now_iso),
            )

        # 3. Seed Style Profiles
        for prof in INITIAL_STYLE_PROFILES:
            conn.execute(
                """
                INSERT OR IGNORE INTO style_profiles (id, name, description, app_patterns, tone_prompt, auto_format_lists, preserve_technical_terms, language, is_builtin, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'default', 1, ?)
                """,
                (
                    prof["id"],
                    prof["name"],
                    prof["description"],
                    json.dumps(prof["app_patterns"], ensure_ascii=False),
                    prof["tone_prompt"],
                    prof["auto_format_lists"],
                    prof["preserve_technical_terms"],
                    now_iso,
                ),
            )

        # 4. Seed Default Settings (adapting initial layout & dictation language on brand-new installs)
        existing_settings_count = conn.execute("SELECT COUNT(*) AS cnt FROM settings").fetchone()["cnt"]
        seed_settings = dict(DEFAULT_SETTINGS)
        if existing_settings_count == 0:
            det = detect_system_ui_language()
            det_lang = det.get("language", "en")
            det_raw = det.get("raw_locale", "").lower()
            seed_settings["keyboard_layout"] = "azerty" if (det_lang == "fr" and "ca" not in det_raw and "ch" not in det_raw) else "qwerty"
            if det_lang == "fr":
                seed_settings["whisper_language"] = "fr+en"
            elif det_lang == "en":
                seed_settings["whisper_language"] = "en"
            else:
                seed_settings["whisper_language"] = "auto"
                seed_settings["conference_live_translate_to"] = det_lang if det_lang in ("fr", "en", "es", "de") else "en"

        for k, v in seed_settings.items():
            conn.execute(
                "INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?)",
                (k, json.dumps(v, ensure_ascii=False)),
            )
        # Shortcuts left at an older default move to the current one, once.
        if not conn.execute("SELECT 1 FROM settings WHERE key=?", (SHORTCUT_MIGRATION_MARKER,)).fetchone():
            stored_rows = conn.execute("SELECT key, value FROM settings WHERE key LIKE 'shortcut\\_%' ESCAPE '\\'").fetchall()
            stored_values: Dict[str, Any] = {}
            for row in stored_rows:
                try:
                    stored_values[row["key"]] = json.loads(row["value"])
                except Exception:
                    stored_values[row["key"]] = row["value"]
            for k, v in migrate_shortcut_defaults(stored_values).items():
                conn.execute("UPDATE settings SET value=? WHERE key=?", (json.dumps(v, ensure_ascii=False), k))
            conn.execute(
                "INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", (SHORTCUT_MIGRATION_MARKER, "1")
            )
        # Upgrade legacy 'fr' default to 'fr+en' bilingual if not yet migrated
        cur_lang = conn.execute("SELECT value FROM settings WHERE key='whisper_language'").fetchone()
        if cur_lang and cur_lang["value"] == '"fr"':
            conn.execute("UPDATE settings SET value=? WHERE key='whisper_language'", ('"fr+en"',))
        # Upgrade legacy plain 'Escape' dismiss shortcut to 'Shift+Escape' so Escape never accidentally cancels dictations or conferences
        cur_dismiss = conn.execute("SELECT value FROM settings WHERE key='shortcut_dismiss'").fetchone()
        if cur_dismiss and cur_dismiss["value"] in ('"Escape"', '"Esc"', '"escape"'):
            conn.execute("UPDATE settings SET value=? WHERE key='shortcut_dismiss'", ('"Shift+Escape"',))
        # Purge any legacy plaintext API keys backup from SQLite so keys are NEVER stored inside kaona_flow.sqlite
        conn.execute("DELETE FROM settings WHERE key='__api_keys_vault__'")
        # Purge any legacy personal seed items by category without storing personal identifiers in source
        conn.execute(
            "DELETE FROM dictionary WHERE source='seed' AND category IN ('personal', 'uppwind')"
        )

    # ------------------------------------------------------------------
    # Settings
    # ------------------------------------------------------------------
    def get_settings(self) -> Dict[str, Any]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute("SELECT key, value FROM settings").fetchall()
                result = dict(DEFAULT_SETTINGS)
                for r in rows:
                    if str(r["key"]).startswith("__"):
                        continue
                    try:
                        result[r["key"]] = json.loads(r["value"])
                    except Exception:
                        result[r["key"]] = r["value"]
                return result
            finally:
                conn.close()

    def update_settings(self, updates: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            conn = self._connect()
            try:
                for k, v in updates.items():
                    if str(k).startswith("__"):
                        continue
                    conn.execute(
                        "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                        (k, json.dumps(v, ensure_ascii=False)),
                    )
                conn.commit()
            finally:
                conn.close()
        result = self.get_settings()
        _sync_net_guard(result)
        return result

    # ------------------------------------------------------------------
    # Secrets / API Keys (Strictly per-user Windows DPAPI in %LOCALAPPDATA%\KaonaSpeech, never stored in SQLite)
    # ------------------------------------------------------------------
    def get_api_keys(self) -> Dict[str, str]:
        keys = {
            "GEMINI_API_KEY": "",
            "XAI_API_KEY": "",
            "DEEPSEEK_API_KEY": "",
            "ANTHROPIC_API_KEY": "",
            "OPENAI_API_KEY": "",
        }
        # Load strictly from the current Windows user's DPAPI encrypted vault (%LOCALAPPDATA%\KaonaSpeech\secrets.dpapi)
        if SECRETS_PATH.exists():
            try:
                dec = _decrypt_bytes(SECRETS_PATH.read_bytes())
                vault = json.loads(dec.decode("utf-8"))
                if isinstance(vault, dict):
                    for k in keys:
                        if vault.get(k):
                            keys[k] = str(vault[k]).strip()
            except Exception:
                pass
        return keys

    def get_masked_api_keys(self) -> Dict[str, Dict[str, Any]]:
        raw = self.get_api_keys()
        masked: Dict[str, Dict[str, Any]] = {}
        for k, v in raw.items():
            if v and len(v) > 8:
                masked[k] = {
                    "configured": True,
                    "masked": f"{v[:4]}{'•' * 12}{v[-4:]}",
                }
            elif v:
                masked[k] = {
                    "configured": True,
                    "masked": "•" * 12,
                }
            else:
                masked[k] = {
                    "configured": False,
                    "masked": "",
                }
        return masked

    def save_api_keys(self, updates: Dict[str, str]) -> Dict[str, Dict[str, Any]]:
        current = self.get_api_keys()
        for k, v in updates.items():
            if k in current and v is not None:
                val = v.strip()
                # Les clés ne vont plus dans os.environ, dont héritaient tous les
                # processus enfants (FFmpeg, PowerShell…). Le moteur les lit dans le
                # coffre (get_api_keys) ; rien ne les relit dans l'environnement.
                os.environ.pop(k, None)
                if val == "__CLEAR__":
                    current[k] = ""
                elif "•" not in val:
                    current[k] = val
        enc = _encrypt_bytes(json.dumps(current, ensure_ascii=False).encode("utf-8"))
        write_secure_file(SECRETS_PATH, enc)
        return self.get_masked_api_keys()

    def clear_api_keys(self, key_name: Optional[str] = None) -> Dict[str, Dict[str, Any]]:
        if key_name:
            return self.save_api_keys({key_name: "__CLEAR__"})
        return self.save_api_keys(
            {
                "GEMINI_API_KEY": "__CLEAR__",
                "XAI_API_KEY": "__CLEAR__",
                "DEEPSEEK_API_KEY": "__CLEAR__",
                "ANTHROPIC_API_KEY": "__CLEAR__",
                "OPENAI_API_KEY": "__CLEAR__",
            }
        )

    # ------------------------------------------------------------------
    # Dictionary
    # ------------------------------------------------------------------
    def list_dictionary(self) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM dictionary ORDER BY frequency_used DESC, word ASC"
                ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    def upsert_dictionary_word(
        self,
        word: str,
        replacement: Optional[str] = None,
        category: str = "personal",
        source: str = "manual",
    ) -> Dict[str, Any]:
        word = word.strip()
        replacement = replacement.strip() if replacement and replacement.strip() else None
        now_iso = datetime.now(timezone.utc).isoformat()
        with self._lock:
            conn = self._connect()
            try:
                existing = conn.execute(
                    "SELECT id FROM dictionary WHERE word = ? COLLATE NOCASE", (word,)
                ).fetchone()
                if existing:
                    conn.execute(
                        "UPDATE dictionary SET word=?, replacement=?, category=?, is_active=1 WHERE id=?",
                        (word, replacement, category, existing["id"]),
                    )
                    item_id = existing["id"]
                else:
                    item_id = str(uuid.uuid4())
                    conn.execute(
                        """
                        INSERT INTO dictionary (id, word, replacement, category, source, frequency_used, is_active, created_at)
                        VALUES (?, ?, ?, ?, ?, 0, 1, ?)
                        """,
                        (item_id, word, replacement, category, source, now_iso),
                    )
                conn.commit()
                row = conn.execute("SELECT * FROM dictionary WHERE id=?", (item_id,)).fetchone()
                return dict(row)
            finally:
                conn.close()

    def delete_dictionary_word(self, item_id: str, word_fallback: Optional[str] = None) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM dictionary WHERE id=?", (item_id,))
                deleted = cur.rowcount > 0
                if not deleted:
                    target_w = (word_fallback or item_id or "").strip()
                    if target_w:
                        cur2 = conn.execute(
                            "DELETE FROM dictionary WHERE word = ? COLLATE NOCASE",
                            (target_w,),
                        )
                        deleted = cur2.rowcount > 0
                conn.commit()
                return deleted
            finally:
                conn.close()

    def increment_dictionary_usage(self, words_matched: List[str]) -> None:
        if not words_matched:
            return
        with self._lock:
            conn = self._connect()
            try:
                for w in set(words_matched):
                    conn.execute(
                        "UPDATE dictionary SET frequency_used = frequency_used + 1 WHERE word = ? COLLATE NOCASE",
                        (w,),
                    )
                conn.commit()
            finally:
                conn.close()

    def export_dictionary(self, fmt: str = "json") -> Any:
        rows = self.list_dictionary()
        clean_rows = [
            {
                "word": r.get("word") or "",
                "replacement": r.get("replacement") or "",
                "category": r.get("category") or "personal",
            }
            for r in rows
            if (r.get("word") or "").strip()
        ]
        if str(fmt).lower() == "csv":
            buf = io.StringIO()
            writer = csv.DictWriter(buf, fieldnames=["word", "replacement", "category"])
            writer.writeheader()
            writer.writerows(clean_rows)
            return buf.getvalue()
        return clean_rows

    def import_dictionary(self, payload: Any) -> Dict[str, Any]:
        entries: List[Dict[str, Optional[str]]] = []
        if isinstance(payload, str):
            raw_txt = payload.strip()
            if raw_txt.startswith("[") or raw_txt.startswith("{"):
                try:
                    parsed = json.loads(raw_txt)
                    return self.import_dictionary(parsed)
                except Exception:
                    pass
            reader = csv.reader(io.StringIO(raw_txt))
            for idx, row in enumerate(reader):
                if not row:
                    continue
                first = (row[0] or "").strip()
                if not first or first.startswith("#"):
                    continue
                if idx == 0 and first.lower() in ("word", "mot", "term", "terme", "source"):
                    continue
                if len(row) == 1 and "->" in first:
                    parts = [p.strip() for p in first.split("->", 1)]
                    entries.append({"word": parts[0], "replacement": parts[1] or None, "category": "personal"})
                else:
                    rep = (row[1] or "").strip() if len(row) > 1 else ""
                    cat = (row[2] or "").strip() if len(row) > 2 else "personal"
                    entries.append({"word": first, "replacement": rep or None, "category": cat or "personal"})
        elif isinstance(payload, dict) and isinstance(payload.get("items"), list):
            return self.import_dictionary(payload["items"])
        elif isinstance(payload, list):
            for item in payload:
                if isinstance(item, str) and item.strip():
                    entries.append({"word": item.strip(), "replacement": None, "category": "personal"})
                elif isinstance(item, dict):
                    w = str(item.get("word") or item.get("term") or item.get("source") or "").strip()
                    if w:
                        rep = str(item.get("replacement") or item.get("target") or "").strip()
                        cat = str(item.get("category") or "personal").strip() or "personal"
                        entries.append({"word": w, "replacement": rep or None, "category": cat})

        imported = 0
        for ent in entries:
            w = (ent.get("word") or "").strip()
            if not w:
                continue
            self.upsert_dictionary_word(
                word=w,
                replacement=ent.get("replacement"),
                category=ent.get("category") or "personal",
                source="import",
            )
            imported += 1
        return {"imported": imported, "items": self.list_dictionary()}

    # ------------------------------------------------------------------
    # Snippets
    # ------------------------------------------------------------------
    def list_snippets(self) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM snippets ORDER BY frequency_used DESC, trigger_phrase ASC"
                ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    def upsert_snippet(
        self, trigger_phrase: str, expansion: str, category: str = "general"
    ) -> Dict[str, Any]:
        trigger_phrase = trigger_phrase.strip()
        expansion = expansion.strip()
        now_iso = datetime.now(timezone.utc).isoformat()
        with self._lock:
            conn = self._connect()
            try:
                existing = conn.execute(
                    "SELECT id FROM snippets WHERE trigger_phrase = ? COLLATE NOCASE",
                    (trigger_phrase,),
                ).fetchone()
                if existing:
                    conn.execute(
                        "UPDATE snippets SET trigger_phrase=?, expansion=?, category=?, is_active=1 WHERE id=?",
                        (trigger_phrase, expansion, category, existing["id"]),
                    )
                    item_id = existing["id"]
                else:
                    item_id = str(uuid.uuid4())
                    conn.execute(
                        """
                        INSERT INTO snippets (id, trigger_phrase, expansion, category, frequency_used, is_active, created_at)
                        VALUES (?, ?, ?, ?, 0, 1, ?)
                        """,
                        (item_id, trigger_phrase, expansion, category, now_iso),
                    )
                conn.commit()
                row = conn.execute("SELECT * FROM snippets WHERE id=?", (item_id,)).fetchone()
                return dict(row)
            finally:
                conn.close()

    def delete_snippet(self, item_id: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM snippets WHERE id=?", (item_id,))
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    def export_snippets(self, fmt: str = "json") -> Any:
        rows = self.list_snippets()
        clean_rows = [
            {
                "trigger_phrase": r.get("trigger_phrase") or "",
                "expansion": r.get("expansion") or "",
                "category": r.get("category") or "general",
            }
            for r in rows
            if (r.get("trigger_phrase") or "").strip() and (r.get("expansion") or "").strip()
        ]
        if str(fmt).lower() == "csv":
            buf = io.StringIO()
            writer = csv.DictWriter(buf, fieldnames=["trigger_phrase", "expansion", "category"])
            writer.writeheader()
            writer.writerows(clean_rows)
            return buf.getvalue()
        return clean_rows

    def import_snippets(self, payload: Any) -> Dict[str, Any]:
        entries: List[Dict[str, str]] = []
        if isinstance(payload, str):
            raw_txt = payload.strip()
            if raw_txt.startswith("[") or raw_txt.startswith("{"):
                try:
                    parsed = json.loads(raw_txt)
                    return self.import_snippets(parsed)
                except Exception:
                    pass
            reader = csv.reader(io.StringIO(raw_txt))
            for idx, row in enumerate(reader):
                if not row or len(row) < 2:
                    continue
                trig = (row[0] or "").strip()
                exp = (row[1] or "").strip()
                if not trig or not exp or trig.startswith("#"):
                    continue
                if idx == 0 and trig.lower() in ("trigger_phrase", "trigger", "declencheur", "déclencheur", "shortcut"):
                    continue
                cat = (row[2] or "").strip() if len(row) > 2 else "general"
                entries.append({"trigger_phrase": trig, "expansion": exp, "category": cat or "general"})
        elif isinstance(payload, dict) and isinstance(payload.get("items"), list):
            return self.import_snippets(payload["items"])
        elif isinstance(payload, list):
            for item in payload:
                if isinstance(item, dict):
                    trig = str(item.get("trigger_phrase") or item.get("trigger") or item.get("shortcut") or "").strip()
                    exp = str(item.get("expansion") or item.get("content") or item.get("text") or "").strip()
                    cat = str(item.get("category") or "general").strip() or "general"
                    if trig and exp:
                        entries.append({"trigger_phrase": trig, "expansion": exp, "category": cat})

        imported = 0
        for ent in entries:
            self.upsert_snippet(
                trigger_phrase=ent["trigger_phrase"],
                expansion=ent["expansion"],
                category=ent.get("category") or "general",
            )
            imported += 1
        return {"imported": imported, "items": self.list_snippets()}

    # ------------------------------------------------------------------
    # Style Profiles
    # ------------------------------------------------------------------
    def list_style_profiles(self) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute("SELECT * FROM style_profiles").fetchall()
                result = []
                for r in rows:
                    d = dict(r)
                    try:
                        d["app_patterns"] = json.loads(d["app_patterns"])
                    except Exception:
                        d["app_patterns"] = []
                    if not d.get("language"):
                        d["language"] = "default"
                    d["is_builtin"] = int(d.get("is_builtin") or (1 if d.get("id") in ("code", "chat", "email", "creative", "default") else 0))
                    result.append(d)
                return result
            finally:
                conn.close()

    def create_style_profile(
        self,
        name: str,
        description: str = "",
        app_patterns: Optional[List[str]] = None,
        tone_prompt: str = "",
        auto_format_lists: int = 1,
        preserve_technical_terms: int = 1,
        language: str = "default",
    ) -> Dict[str, Any]:
        import re as _re
        clean_name = (name or "Mode personnalisé").strip()[:64]
        slug = _re.sub(r"[^a-z0-9]+", "-", clean_name.lower()).strip("-") or "mode"
        profile_id = f"custom-{slug[:24]}-{uuid.uuid4().hex[:6]}"
        now_iso = datetime.now(timezone.utc).isoformat()
        patterns = [str(p).strip().lower() for p in (app_patterns or []) if str(p).strip()]
        prompt_txt = (tone_prompt or "").strip() or (
            "Nettoie la dictée vocale de façon fluide, naturelle, fidèle aux mots et à l'intention de l'utilisateur."
        )
        lang_val = (language or "default").strip() or "default"
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    """
                    INSERT INTO style_profiles (
                        id, name, description, app_patterns, tone_prompt,
                        auto_format_lists, preserve_technical_terms, language, is_builtin, updated_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                    (
                        profile_id,
                        clean_name,
                        (description or "").strip(),
                        json.dumps(patterns, ensure_ascii=False),
                        prompt_txt,
                        int(bool(auto_format_lists)),
                        int(bool(preserve_technical_terms)),
                        lang_val,
                        now_iso,
                    ),
                )
                conn.commit()
            finally:
                conn.close()
        profiles = {p["id"]: p for p in self.list_style_profiles()}
        return profiles[profile_id]

    def update_style_profile(self, profile_id: str, updates: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        now_iso = datetime.now(timezone.utc).isoformat()
        with self._lock:
            conn = self._connect()
            try:
                existing = conn.execute("SELECT * FROM style_profiles WHERE id=?", (profile_id,)).fetchone()
                if not existing:
                    return None
                curr = dict(existing)
                name = updates.get("name", curr["name"])
                description = updates.get("description", curr["description"])
                app_patterns = updates.get("app_patterns")
                if app_patterns is not None:
                    app_patterns_str = json.dumps(app_patterns, ensure_ascii=False)
                else:
                    app_patterns_str = curr["app_patterns"]
                tone_prompt = updates.get("tone_prompt", curr["tone_prompt"])
                auto_format_lists = int(updates.get("auto_format_lists", curr["auto_format_lists"]))
                preserve_tech = int(updates.get("preserve_technical_terms", curr["preserve_technical_terms"]))
                language = str(updates.get("language", curr.get("language") or "default") or "default").strip()
                conn.execute(
                    """
                    UPDATE style_profiles
                    SET name=?, description=?, app_patterns=?, tone_prompt=?, auto_format_lists=?, preserve_technical_terms=?, language=?, updated_at=?
                    WHERE id=?
                    """,
                    (name, description, app_patterns_str, tone_prompt, auto_format_lists, preserve_tech, language, now_iso, profile_id),
                )
                conn.commit()
            finally:
                conn.close()
        profiles = {p["id"]: p for p in self.list_style_profiles()}
        return profiles.get(profile_id)

    def delete_style_profile(self, profile_id: str) -> bool:
        if profile_id == "default":
            return False
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM style_profiles WHERE id=? AND id != 'default'", (profile_id,))
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    # ------------------------------------------------------------------
    # History & Stats
    # ------------------------------------------------------------------
    def add_history_entry(self, entry: Dict[str, Any]) -> Dict[str, Any]:
        entry_id = entry.get("id") or str(uuid.uuid4())
        now_ms = int(entry.get("timestamp_ms") or time.time() * 1000)
        created_at = entry.get("created_at") or datetime.fromtimestamp(now_ms / 1000.0, tz=timezone.utc).isoformat()
        polished = entry.get("polished_text", "")
        words = len([w for w in polished.split() if w.strip()])
        duration = float(entry.get("duration_sec") or 0.0)
        wpm = int(round((words / duration) * 60.0)) if duration >= 0.8 and words > 0 else 0

        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    """
                    INSERT OR REPLACE INTO history (
                        id, created_at, timestamp_ms, raw_text, polished_text, selected_context,
                        mode, pipeline_mode, llm_provider, llm_model, app_name, app_exe,
                        window_title, style_id, audio_path, duration_sec, word_count, wpm,
                        asr_latency_ms, llm_latency_ms, total_latency_ms, watchdog_recoveries,
                        status, error_message
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        entry_id,
                        created_at,
                        now_ms,
                        entry.get("raw_text", ""),
                        polished,
                        entry.get("selected_context"),
                        entry.get("mode", "dictation"),
                        entry.get("pipeline_mode", "hybrid_turbo"),
                        entry.get("llm_provider", "gemini"),
                        entry.get("llm_model", ""),
                        entry.get("app_name", "Windows"),
                        entry.get("app_exe", ""),
                        entry.get("window_title", ""),
                        entry.get("style_id", "default"),
                        entry.get("audio_path"),
                        duration,
                        words,
                        wpm,
                        int(entry.get("asr_latency_ms") or 0),
                        int(entry.get("llm_latency_ms") or 0),
                        int(entry.get("total_latency_ms") or 0),
                        int(entry.get("watchdog_recoveries") or 0),
                        entry.get("status", "success"),
                        entry.get("error_message"),
                    ),
                )
                conn.commit()
                row = conn.execute("SELECT * FROM history WHERE id=?", (entry_id,)).fetchone()
                return dict(row)
            finally:
                conn.close()

    def list_history(self, limit: int = 100, offset: int = 0, search: str = "") -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                if search.strip():
                    q = f"%{search.strip()}%"
                    rows = conn.execute(
                        """
                        SELECT * FROM history
                        WHERE polished_text LIKE ? OR raw_text LIKE ? OR app_name LIKE ?
                        ORDER BY timestamp_ms DESC LIMIT ? OFFSET ?
                        """,
                        (q, q, q, limit, offset),
                    ).fetchall()
                else:
                    rows = conn.execute(
                        "SELECT * FROM history ORDER BY timestamp_ms DESC LIMIT ? OFFSET ?",
                        (limit, offset),
                    ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    def get_history_entry(self, entry_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT * FROM history WHERE id=?", (entry_id,)).fetchone()
                return dict(row) if row else None
            finally:
                conn.close()

    def update_history_entry_text(self, entry_id: str, polished_text: str) -> Optional[Dict[str, Any]]:
        polished = polished_text.strip()
        words = len([w for w in polished.split() if w.strip()])
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT duration_sec FROM history WHERE id=?", (entry_id,)).fetchone()
                if not row:
                    return None
                duration = float(row["duration_sec"] or 0.0)
                wpm = int(round((words / duration) * 60.0)) if duration >= 0.8 and words > 0 else 0
                conn.execute(
                    "UPDATE history SET polished_text=?, word_count=?, wpm=? WHERE id=?",
                    (polished, words, wpm, entry_id),
                )
                conn.commit()
                updated = conn.execute("SELECT * FROM history WHERE id=?", (entry_id,)).fetchone()
                return dict(updated) if updated else None
            finally:
                conn.close()

    def delete_history_entry(self, entry_id: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT audio_path FROM history WHERE id=?", (entry_id,)).fetchone()
                if row and row["audio_path"]:
                    audio_file = DATA_DIR / row["audio_path"]
                    if audio_file.exists():
                        try:
                            audio_file.unlink()
                        except Exception:
                            pass
                cur = conn.execute("DELETE FROM history WHERE id=?", (entry_id,))
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    def get_stats(self) -> Dict[str, Any]:
        with self._lock:
            conn = self._connect()
            try:
                now = datetime.now()
                today_start_ms = int(now.replace(hour=0, minute=0, second=0, microsecond=0).timestamp() * 1000)
                week_start_ms = today_start_ms - (now.weekday() * 86400 * 1000)

                total_row = conn.execute(
                    """
                    SELECT
                        COUNT(*) as total_dictations,
                        COALESCE(SUM(word_count), 0) as total_words,
                        COALESCE(SUM(duration_sec), 0.0) as total_duration_sec,
                        COALESCE(AVG(CASE WHEN wpm > 0 THEN wpm END), 0) as avg_wpm,
                        COALESCE(AVG(CASE WHEN total_latency_ms > 0 THEN total_latency_ms END), 0) as avg_latency_ms,
                        COALESCE(SUM(watchdog_recoveries), 0) as total_watchdog_recoveries
                    FROM history WHERE status = 'success'
                    """
                ).fetchone()

                today_words = conn.execute(
                    "SELECT COALESCE(SUM(word_count), 0) FROM history WHERE status = 'success' AND timestamp_ms >= ?",
                    (today_start_ms,),
                ).fetchone()[0]

                week_words = conn.execute(
                    "SELECT COALESCE(SUM(word_count), 0) FROM history WHERE status = 'success' AND timestamp_ms >= ?",
                    (week_start_ms,),
                ).fetchone()[0]

                top_apps = conn.execute(
                    """
                    SELECT app_name, COUNT(*) as count, SUM(word_count) as words
                    FROM history WHERE status = 'success' AND app_name IS NOT NULL AND app_name != ''
                    GROUP BY app_name ORDER BY words DESC LIMIT 8
                    """
                ).fetchall()

                total_words = int(total_row["total_words"] or 0)
                # Time saved compared to 45 WPM manual typing vs 160 WPM voice dictation
                minutes_saved = round(max(0.0, (total_words / 45.0) - (float(total_row["total_duration_sec"] or 0.0) / 60.0)), 1)

                return {
                    "total_dictations": int(total_row["total_dictations"] or 0),
                    "total_words": total_words,
                    "total_duration_sec": round(float(total_row["total_duration_sec"] or 0.0), 1),
                    "avg_wpm": int(round(float(total_row["avg_wpm"] or 162))),
                    "avg_latency_ms": int(round(float(total_row["avg_latency_ms"] or 0))),
                    "total_watchdog_recoveries": int(total_row["total_watchdog_recoveries"] or 0),
                    "words_today": int(today_words or 0),
                    "words_this_week": int(week_words or 0),
                    "minutes_saved": minutes_saved,
                    "top_apps": [dict(r) for r in top_apps],
                }
            finally:
                conn.close()

    def log_maudio_event(self, event_type: str, details: str) -> None:
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    "INSERT INTO maudio_events (timestamp_ms, event_type, details) VALUES (?, ?, ?)",
                    (int(time.time() * 1000), event_type, details),
                )
                conn.commit()
            finally:
                conn.close()

    def list_maudio_events(self, limit: int = 30) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM maudio_events ORDER BY timestamp_ms DESC LIMIT ?",
                    (limit,),
                ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    # ------------------------------------------------------------------
    # Notes / Scratchpad
    # ------------------------------------------------------------------
    def list_notes(self) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM notes ORDER BY timestamp_ms DESC"
                ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    def upsert_note(
        self, content: str, title: Optional[str] = None, note_id: Optional[str] = None
    ) -> Dict[str, Any]:
        now_ms = int(time.time() * 1000)
        now_iso = datetime.now(timezone.utc).isoformat()
        clean_content = content.strip()
        auto_title = (title or "").strip()
        if not auto_title:
            first_line = clean_content.splitlines()[0] if clean_content else "Note vocale"
            auto_title = first_line[:52] + ("…" if len(first_line) > 52 else "")

        with self._lock:
            conn = self._connect()
            try:
                if note_id:
                    existing = conn.execute("SELECT id FROM notes WHERE id=?", (note_id,)).fetchone()
                else:
                    existing = None

                if existing:
                    conn.execute(
                        "UPDATE notes SET title=?, content=?, updated_at=?, timestamp_ms=? WHERE id=?",
                        (auto_title, clean_content, now_iso, now_ms, note_id),
                    )
                    target_id = note_id
                else:
                    target_id = note_id or str(uuid.uuid4())
                    conn.execute(
                        """
                        INSERT INTO notes (id, title, content, created_at, updated_at, timestamp_ms)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (target_id, auto_title, clean_content, now_iso, now_iso, now_ms),
                    )
                conn.commit()
                row = conn.execute("SELECT * FROM notes WHERE id=?", (target_id,)).fetchone()
                return dict(row)
            finally:
                conn.close()

    def create_note(self, title: str, content: str) -> Dict[str, Any]:
        return self.upsert_note(content=content, title=title)

    def delete_note(self, note_id: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM notes WHERE id=?", (note_id,))
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    # ------------------------------------------------------------------
    # Recoverable Dictations (Retrieve Interrupted / Cancelled / Failed Dictation)
    # ------------------------------------------------------------------
    def add_recoverable_dictation(
        self,
        audio_path: str,
        duration_sec: float,
        reason: str = "Interrompue",
        app_name: str = "",
        window_title: str = "",
        partial_text: str = "",
    ) -> Dict[str, Any]:
        rec_id = str(uuid.uuid4())
        now_ms = int(time.time() * 1000)
        now_iso = datetime.now(timezone.utc).isoformat()
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    """
                    INSERT INTO recoverable_dictations (
                        id, timestamp_ms, created_at, audio_path, duration_sec, reason, app_name, window_title, partial_text
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        rec_id,
                        now_ms,
                        now_iso,
                        audio_path,
                        round(float(duration_sec or 0.0), 2),
                        reason,
                        app_name or "",
                        window_title or "",
                        partial_text or "",
                    ),
                )
                # Keep only the 20 most recent recoverable dictations
                conn.execute(
                    """
                    DELETE FROM recoverable_dictations
                    WHERE id NOT IN (
                        SELECT id FROM recoverable_dictations ORDER BY timestamp_ms DESC LIMIT 20
                    )
                    """
                )
                conn.commit()
                row = conn.execute("SELECT * FROM recoverable_dictations WHERE id=?", (rec_id,)).fetchone()
                return dict(row)
            finally:
                conn.close()

    def list_recoverable_dictations(self, limit: int = 15) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM recoverable_dictations ORDER BY timestamp_ms DESC LIMIT ?",
                    (limit,),
                ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    def get_recoverable_dictation(self, rec_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT * FROM recoverable_dictations WHERE id=?", (rec_id,)).fetchone()
                return dict(row) if row else None
            finally:
                conn.close()

    def delete_recoverable_dictation(self, rec_id: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT audio_path FROM recoverable_dictations WHERE id=?", (rec_id,)).fetchone()
                cur = conn.execute("DELETE FROM recoverable_dictations WHERE id=?", (rec_id,))
                if row and row["audio_path"]:
                    in_hist = conn.execute("SELECT 1 FROM history WHERE audio_path=? LIMIT 1", (row["audio_path"],)).fetchone()
                    if not in_hist and ("kaona_interrupted_" in row["audio_path"] or "kaona_cancel_" in row["audio_path"]):
                        wav_f = DATA_DIR / row["audio_path"]
                        if wav_f.exists():
                            try:
                                wav_f.unlink()
                            except Exception:
                                pass
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    def clear_all_recoverable_dictations(self) -> int:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute("SELECT audio_path FROM recoverable_dictations").fetchall()
                cur = conn.execute("DELETE FROM recoverable_dictations")
                for row in rows:
                    ap = row["audio_path"]
                    if ap and ("kaona_interrupted_" in ap or "kaona_cancel_" in ap):
                        in_hist = conn.execute("SELECT 1 FROM history WHERE audio_path=? LIMIT 1", (ap,)).fetchone()
                        if not in_hist:
                            wav_f = DATA_DIR / ap
                            if wav_f.exists():
                                try:
                                    wav_f.unlink()
                                except Exception:
                                    pass
                conn.commit()
                return cur.rowcount
            finally:
                conn.close()

    # ------------------------------------------------------------------
    # Conferences & Meetings (Mode Conférence & Réunions : Mode Entier + Mode Compacté)
    # ------------------------------------------------------------------
    def _hydrate_conference_row(self, row: sqlite3.Row) -> Dict[str, Any]:
        d = dict(row)
        try:
            d["participants"] = json.loads(d.pop("participants_json", "[]") or "[]")
        except Exception:
            d["participants"] = []
        try:
            d["segments"] = json.loads(d.pop("segments_json", "[]") or "[]")
        except Exception:
            d["segments"] = []
        try:
            d["compacted_data"] = json.loads(d.pop("compacted_data_json", "{}") or "{}")
        except Exception:
            d["compacted_data"] = {}
        return d

    def list_conferences(self, limit: int = 50) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM conferences ORDER BY timestamp_ms DESC LIMIT ?",
                    (limit,),
                ).fetchall()
                return [self._hydrate_conference_row(r) for r in rows]
            finally:
                conn.close()

    def get_conference(self, conf_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT * FROM conferences WHERE id=?", (conf_id,)).fetchone()
                return self._hydrate_conference_row(row) if row else None
            finally:
                conn.close()

    def upsert_conference(self, data: Dict[str, Any]) -> Dict[str, Any]:
        conf_id = data.get("id") or str(uuid.uuid4())
        now_ms = int(data.get("timestamp_ms") or time.time() * 1000)
        now_iso = datetime.now(timezone.utc).isoformat()
        created_at = data.get("created_at") or now_iso
        title = (data.get("title") or "Conférence").strip() or "Conférence"
        participants = data.get("participants") or []
        segments = data.get("segments") or []
        full_transcript = data.get("full_transcript") or ""
        compacted_summary = data.get("compacted_summary") or ""
        compacted_data = data.get("compacted_data") or {}
        human_notes = data.get("human_notes")
        granola_summary = data.get("granola_summary")
        audio_path = data.get("audio_path")
        duration_sec = round(float(data.get("duration_sec") or 0.0), 2)
        word_count = int(data.get("word_count") or len([w for w in full_transcript.split() if w.strip()]))
        status = data.get("status") or "completed"

        participants_json = json.dumps(participants, ensure_ascii=False)
        segments_json = json.dumps(segments, ensure_ascii=False)
        compacted_data_json = json.dumps(compacted_data, ensure_ascii=False)

        with self._lock:
            conn = self._connect()
            try:
                existing = conn.execute(
                    "SELECT id, created_at, timestamp_ms, audio_path, human_notes, granola_summary FROM conferences WHERE id=?",
                    (conf_id,),
                ).fetchone()
                if existing:
                    created_at = existing["created_at"]
                    if "timestamp_ms" not in data:
                        now_ms = existing["timestamp_ms"]
                    if audio_path is None:
                        audio_path = existing["audio_path"]
                    if human_notes is None:
                        human_notes = existing["human_notes"] or ""
                    if granola_summary is None:
                        granola_summary = existing["granola_summary"] or ""
                    conn.execute(
                        """
                        UPDATE conferences SET
                            title=?, participants_json=?, segments_json=?, full_transcript=?,
                            compacted_summary=?, compacted_data_json=?, human_notes=?, granola_summary=?,
                            audio_path=?, duration_sec=?, word_count=?, status=?, updated_at=?, timestamp_ms=?
                        WHERE id=?
                        """,
                        (
                            title,
                            participants_json,
                            segments_json,
                            full_transcript,
                            compacted_summary,
                            compacted_data_json,
                            human_notes,
                            granola_summary,
                            audio_path,
                            duration_sec,
                            word_count,
                            status,
                            now_iso,
                            now_ms,
                            conf_id,
                        ),
                    )
                else:
                    conn.execute(
                        """
                        INSERT INTO conferences (
                            id, title, participants_json, segments_json, full_transcript,
                            compacted_summary, compacted_data_json, human_notes, granola_summary,
                            audio_path, duration_sec, word_count, status, created_at, updated_at, timestamp_ms
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            conf_id,
                            title,
                            participants_json,
                            segments_json,
                            full_transcript,
                            compacted_summary,
                            compacted_data_json,
                            human_notes or "",
                            granola_summary or "",
                            audio_path,
                            duration_sec,
                            word_count,
                            status,
                            created_at,
                            now_iso,
                            now_ms,
                        ),
                    )
                conn.commit()
                row = conn.execute("SELECT * FROM conferences WHERE id=?", (conf_id,)).fetchone()
                return self._hydrate_conference_row(row)
            finally:
                conn.close()

    def delete_conference(self, conf_id: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute("SELECT audio_path FROM conferences WHERE id=?", (conf_id,)).fetchone()
                cur = conn.execute("DELETE FROM conferences WHERE id=?", (conf_id,))
                if row and row["audio_path"]:
                    in_hist = conn.execute("SELECT 1 FROM history WHERE audio_path=? LIMIT 1", (row["audio_path"],)).fetchone()
                    if not in_hist:
                        wav_f = DATA_DIR / row["audio_path"]
                        if wav_f.exists():
                            try:
                                wav_f.unlink()
                            except Exception:
                                pass
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    # ------------------------------------------------------------------
    # Inter-Conference Speaker Voiceprint Memory (Feature #2)
    # ------------------------------------------------------------------
    def list_speaker_voiceprints(self) -> List[Dict[str, Any]]:
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    "SELECT * FROM speaker_voiceprints ORDER BY sample_count DESC, updated_at DESC"
                ).fetchall()
                return [dict(r) for r in rows]
            finally:
                conn.close()

    def upsert_speaker_voiceprint(
        self,
        speaker_name: str,
        f0_hz: float,
        centroid_hz: float = 1400.0,
        low_ratio: float = 0.55,
        embedding: Optional[List[float]] = None,
        model_kind: str = "",
    ) -> Dict[str, Any]:
        clean_name = (speaker_name or "").strip()
        if not clean_name:
            return {}
        now_iso = datetime.now(timezone.utc).isoformat()
        clean_emb: List[float] = [round(float(x), 5) for x in (embedding or [])] if embedding else []
        clean_kind = (model_kind or ("acoustic" if not clean_emb else f"emb_{len(clean_emb)}")).strip()
        with self._lock:
            conn = self._connect()
            try:
                existing = conn.execute(
                    "SELECT * FROM speaker_voiceprints WHERE speaker_name = ? COLLATE NOCASE",
                    (clean_name,),
                ).fetchone()
                if existing:
                    ex_dict = dict(existing)
                    cnt = int(ex_dict.get("sample_count") or 1)
                    alpha = 0.35 if cnt >= 2 else 0.5
                    old_f0 = float(ex_dict.get("f0_hz") or 140.0)
                    old_c = float(ex_dict.get("centroid_hz") or 1400.0)
                    old_lr = float(ex_dict.get("low_ratio") or 0.55)
                    new_f0 = round(old_f0 * (1.0 - alpha) + float(f0_hz or old_f0) * alpha, 1) if f0_hz > 50.0 else old_f0
                    new_c = round(old_c * (1.0 - alpha) + float(centroid_hz or old_c) * alpha, 1) if centroid_hz > 100.0 else old_c
                    new_lr = round(old_lr * (1.0 - alpha) + float(low_ratio or old_lr) * alpha, 3) if low_ratio > 0.0 else old_lr

                    old_emb_raw = ex_dict.get("embedding_json") or "[]"
                    old_kind = str(ex_dict.get("model_kind") or "acoustic")
                    try:
                        old_emb = json.loads(old_emb_raw) if isinstance(old_emb_raw, str) else list(old_emb_raw)
                    except Exception:
                        old_emb = []

                    final_emb = old_emb
                    final_kind = old_kind
                    if clean_emb:
                        if old_emb and len(old_emb) == len(clean_emb) and old_kind == clean_kind:
                            import math

                            blended = [
                                float(old_emb[i]) * (1.0 - alpha) + float(clean_emb[i]) * alpha
                                for i in range(len(clean_emb))
                            ]
                            norm = math.sqrt(sum(v * v for v in blended)) or 1.0
                            final_emb = [round(v / norm, 5) for v in blended]
                            final_kind = clean_kind
                        elif not old_emb or clean_kind.startswith("wespeaker_onnx") or not old_kind.startswith("wespeaker_onnx"):
                            final_emb = clean_emb
                            final_kind = clean_kind

                    conn.execute(
                        """
                        UPDATE speaker_voiceprints
                        SET speaker_name=?, f0_hz=?, centroid_hz=?, low_ratio=?, embedding_json=?, model_kind=?, sample_count=?, updated_at=?
                        WHERE id=?
                        """,
                        (
                            clean_name,
                            new_f0,
                            new_c,
                            new_lr,
                            json.dumps(final_emb),
                            final_kind,
                            cnt + 1,
                            now_iso,
                            ex_dict["id"],
                        ),
                    )
                    vp_id = ex_dict["id"]
                else:
                    vp_id = str(uuid.uuid4())
                    conn.execute(
                        """
                        INSERT INTO speaker_voiceprints (
                            id, speaker_name, f0_hz, centroid_hz, low_ratio, embedding_json, model_kind, sample_count, updated_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            vp_id,
                            clean_name,
                            round(float(f0_hz or 145.0), 1),
                            round(float(centroid_hz or 1400.0), 1),
                            round(float(low_ratio or 0.55), 3),
                            json.dumps(clean_emb),
                            clean_kind,
                            1,
                            now_iso,
                        ),
                    )
                conn.commit()
                row = conn.execute("SELECT * FROM speaker_voiceprints WHERE id=?", (vp_id,)).fetchone()
                return dict(row) if row else {}
            finally:
                conn.close()

    def delete_speaker_voiceprint(self, speaker_name: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute(
                    "DELETE FROM speaker_voiceprints WHERE speaker_name = ? COLLATE NOCASE OR id = ?",
                    (speaker_name, speaker_name),
                )
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()


