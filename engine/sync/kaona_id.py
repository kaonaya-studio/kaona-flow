"""Kaona ID for Kaona Speech: sign in with the account (in the browser, or a code by e-mail) and keep the
dictionary, snippets, styles, notes, dictation history (text only) and the LLM keys the
same on every computer signed in to it.

Server side: kaona-api, /v1/me/speech and /v1/me/speech/keys (src/speech.js there).

Sync, every minute and on demand, pull first then push:
  - pull: items changed on the account since our cursor; newer than what we last saw → applied here;
  - push: what changed here since the last sync (a hash per item in kaona_sync_state),
    deletions as tombstones, sent first and on their own (a full account refuses only what grows it).
Items are keyed by their natural key (the word, the trigger phrase, the id of a note…),
hashed, since the local ids differ from one computer to the other.
The session token stays on this computer, encrypted (DPAPI on Windows, the keyring's own entry
"kaona-id-session" on macOS and Linux), never in the settings the dashboard reads. Without DPAPI
nor a keyring it is kept in memory only: sign in again after a restart.

Sign in with the browser: device code asked with app = kaona-flow
(kaona-api gives the keys of Kaona Speech, /v1/me/speech/keys, only to that app), approval page
opened in the default browser by the dashboard, poll here until the person approves. The poll
token stays in this process's memory: never written, never in a URL, never sent to the dashboard.
"""

import hashlib
import json
import os
import platform
import re
import socket
import threading
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import httpx

from .. import services_config
from .after_startup import ACCOUNT_SYNC_AFTER_SEC, after_startup
from ..storage.db import (
    USER_VAULT_DIR,
    SecureStoreUnavailable,
    _decrypt_bytes,
    _encrypt_bytes,
    is_file_key_blob,
    write_secure_file,
)

# L'adresse vient du build (services_config) : une variable d'environnement ne compte que dans un
# dépôt git, sinon elle enverrait le jeton du compte au serveur de son choix.
# Empty when no address is configured (engine/services_config.py): every call then reports it.
API = services_config.api_base()
SESSION_TOKEN_PATH = USER_VAULT_DIR / "kaona-id-session.dpapi"
# Off Windows, the session token's own keyring entry: until 2.6.1 it shared "api-keys" with the BYOK
# keys, and each overwrote the other.
SESSION_KEYRING_ENTRY = "kaona-id-session"

# Sign in with the browser. The app id is one of kaona-api's closed list (pairing.js APPS).
APP_ID = "kaona-flow"
APPROVE_PAGE = (services_config.site_host() + "/id/approve") if services_config.site_host() else ""
# kaona-api's alphabet (src/pairing.js): eight letters and digits that do not look alike, shown ABCD-EFGH.
_CODE_RE = re.compile(r"^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}-?[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}$")
_POLL_TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{16,200}$")
# A code lives five minutes on the server. Counted here (monotonic): the server's clock is not compared.
CODE_TTL_SEC = 5 * 60
# How often /v1/auth/me is asked again (is the account an administrator?), besides each sign-in and
# each sync started by hand.
ME_REFRESH_SEC = 6 * 3600
SYNC_EVERY_SEC = 60
# The first automatic round waits for the app to finish opening (after_startup.py);
# signing in wakes the sync at once.
# Bumped when new kinds travel: an engine that synced with an older version pulls
# everything again, so what it could not apply then (unknown kinds) arrives now.
SYNC_FORMAT = 2
HISTORY_LIMIT = 5000
MAX_ITEM_BYTES = 250 * 1024   # kaona-api's limit is 256 KB per item
MAX_BATCH_BYTES = 3 * 1024 * 1024   # its body limit is 4 MB
# Au-delà de 200 Mo (ou de son nombre d'éléments), kaona-api refuse en 413 tout envoi qui
# fait grossir le compte, et n'en garde rien. Son message dit quoi supprimer ; celui-ci sert si un 413
# arrive sans corps lisible.
ACCOUNT_FULL_FALLBACK = (
    "Le compte Kaona Speech est plein : supprime des conférences ou de l'historique de dictée, "
    "ou décoche leur synchronisation Kaona ID, puis relance la synchro."
)


class SpeechAccountFull(RuntimeError):
    """413 de kaona-api : le compte Kaona Speech est plein, rien de l'envoi n'a été gardé."""


SESSION_NOT_SAVED_CLOSED = (
    "La session n'a pas pu être enregistrée sur cet ordinateur : elle a été fermée. Réessaie."
)
SESSION_NOT_SAVED_OPEN = (
    "La session n'a pas pu être enregistrée sur cet ordinateur, ni fermée sur Kaona ID : "
    "retire-la de tes appareils connectés."
)


class SessionNotSaved(RuntimeError):
    """A new session could not be written here: it is not kept."""


class ServiceNotConfigured(httpx.HTTPError):
    """No address for kaona-api in this build: nothing is sent."""


class ApiError(Exception):
    """An answer of kaona-api with an error status, for the calls that must not touch the stored session."""

    def __init__(self, status: int, message: str = ""):
        super().__init__(message or f"Kaona ID : erreur {status}")
        self.status = status


def _send(
    method: str, path: str, body: Any = None, token: Optional[str] = None, timeout: float = 20.0
) -> Tuple[int, Any]:
    """One request to kaona-api: (status, JSON body or None). Network errors are raised (httpx.HTTPError)."""
    if not API:
        raise ServiceNotConfigured("Kaona ID : service non configuré.")
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    with httpx.Client(timeout=timeout) as c:
        r = c.request(method, API + path, json=body, headers=headers)
    try:
        data = r.json()
    except Exception:
        data = None
    return r.status_code, data


def approval_url(code: str, locale: Optional[str]) -> str:
    """Kaona ID's approval page, in English or French only. The code stays in the fragment, out of server logs."""
    if not APPROVE_PAGE:
        return ""
    lang = "?lang=fr" if (locale or "").lower().startswith("fr") else ""
    return f"https://{APPROVE_PAGE}{lang}#code={code}"


def _is_admin(me: Any) -> bool:
    """Strict: only a literal true from kaona-api (top level or in user) counts."""
    if not isinstance(me, dict):
        return False
    user = me.get("user") if isinstance(me.get("user"), dict) else {}
    return me.get("isAdmin") is True or user.get("isAdmin") is True


class _BrowserAttempt:
    """One "sign in with the browser" under way. Only this object holds the poll token."""

    __slots__ = ("code", "poll_token", "url", "deadline", "interval", "stop")

    def __init__(self) -> None:
        self.code: Optional[str] = None
        self.poll_token: Optional[str] = None
        self.url: Optional[str] = None
        self.deadline = 0.0
        self.interval = 3.0
        self.stop = threading.Event()

    def __repr__(self) -> str:  # never the poll token, even in a traceback
        return f"<_BrowserAttempt code={self.code!r}>"

# Columns that travel, per kind (local-only ones such as usage counters or audio paths stay here).
DICT_COLS = ("word", "replacement", "category", "source", "is_active")
SNIPPET_COLS = ("trigger_phrase", "expansion", "category", "is_active")
STYLE_COLS = (
    "id",
    "name",
    "description",
    "app_patterns",
    "tone_prompt",
    "auto_format_lists",
    "preserve_technical_terms",
    "language",
    "is_builtin",
)
NOTE_COLS = ("id", "title", "content", "created_at", "updated_at", "timestamp_ms")
HISTORY_COLS = (
    "id", "created_at", "timestamp_ms", "raw_text", "polished_text", "mode", "llm_provider", "llm_model",
    "app_name", "window_title", "style_id", "duration_sec", "word_count", "wpm", "status",
)
# Conferences travel without their audio (audio_path stays on the computer that recorded).
CONFERENCE_COLS = (
    "id", "title", "participants_json", "segments_json", "full_transcript", "compacted_summary",
    "compacted_data_json", "human_notes", "granola_summary", "duration_sec", "word_count", "status",
    "created_at", "updated_at", "timestamp_ms",
)
VOICEPRINT_COLS = ("speaker_name", "f0_hz", "centroid_hz", "low_ratio", "embedding_json", "model_kind", "sample_count")

# Settings that follow the account. The others belong to one computer: microphone, pill
# position, open at login, Whisper model and device, audio ducking, and the push-to-talk
# shortcuts (Right Ctrl on the PC, Right Option on a MacBook).
SHARED_SETTINGS = frozenset({
    "llm_provider", "gemini_model", "claude_model", "deepseek_model", "openai_model", "ollama_model",
    "pipeline_mode", "whisper_language", "translate_dictation_to", "conference_live_translate_to",
    "remove_fillers", "merge_stutters", "resolve_backtracking", "detect_intonation", "whispering_mode",
    "auto_learn_dictionary", "style_detection_enabled", "voice_commands_config", "voice_translation_commands",
    "play_sound_cues", "ui_theme", "keyboard_layout", "streamer_discreet_mode",
    "show_pill_in_dictation", "show_pill_in_conference", "show_pill_outside_dictation", "oled_auto_hide",
    "live_pill_streaming", "live_cursor_typing",
    "double_tap_ptt_for_handsfree", "tap_ptt_to_toggle",
    "shortcut_handsfree", "shortcut_command", "shortcut_selection_rewrite", "shortcut_quick_rephrase",
    "shortcut_quick_rephrase_prev", "shortcut_vision_aware",
    "shortcut_context_basket", "shortcut_conference_bookmark",
    "shortcut_paste_last", "shortcut_dismiss",
})


def _hash(data: Any) -> str:
    return hashlib.sha256(json.dumps(data, sort_keys=True, ensure_ascii=False).encode("utf-8")).hexdigest()


def _key_id(natural: str) -> str:
    return hashlib.sha1(natural.strip().lower().encode("utf-8")).hexdigest()


def _device_name() -> str:
    system = {"Darwin": "Mac", "Windows": "PC Windows", "Linux": "Ubuntu"}.get(platform.system(), platform.system())
    name = socket.gethostname().split(".")[0]
    if platform.system() == "Darwin":
        # The name shown in System Settings (« MacBook Pro de Camille »), not the host name.
        try:
            import subprocess

            name = subprocess.run(["scutil", "--get", "ComputerName"], capture_output=True, text=True, timeout=3).stdout.strip() or name
        except Exception:
            pass
    return f"Kaona Speech · {name} ({system})"[:120]


class KaonaIdSync:
    def __init__(self, db: Any):
        self.db = db
        self._lock = threading.RLock()
        self._sync_lock = threading.Lock()
        self.last_sync_at: Optional[float] = None
        self.last_error: Optional[str] = None
        self.last_counts: Dict[str, int] = {}
        # Message de kaona-api quand le compte est plein (413), et l'empreinte des ajouts
        # alors refusés. Tant qu'elle ne change pas, la synchro automatique ne les renvoie pas.
        self.account_full: Optional[str] = None
        self._blocked_push: Optional[str] = None
        self._wake = threading.Event()
        self._settings_changed = False
        # Sign in with the browser: the attempt under way (or None) and the reason the last one ended
        # ("unavailable", "rate_limited", "expired", "failed", "strict_local"), translated by the dashboard.
        self._browser: Optional[_BrowserAttempt] = None
        self._browser_error: Optional[str] = None
        self._spawn_poller = lambda attempt: threading.Thread(
            target=self._browser_poll_loop, args=(attempt,), name="KaonaIdBrowserSignIn", daemon=True
        ).start()
        self._me_checked_at: Optional[float] = None
        # The session token when this computer has no secure place for it (never written).
        self._memory_token: Optional[str] = None
        # Called after settings came from the account, so the running engine uses them.
        self.on_settings_changed = None
        self._init_tables()

    # ---------------------------------------------------------------- local storage

    def _init_tables(self) -> None:
        with self.db._lock:
            conn = self.db._connect()
            try:
                conn.executescript(
                    """
                    CREATE TABLE IF NOT EXISTS kaona_id (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    CREATE TABLE IF NOT EXISTS kaona_sync_state (
                        kind TEXT NOT NULL, id TEXT NOT NULL, hash TEXT NOT NULL,
                        at INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
                        PRIMARY KEY (kind, id)
                    );
                    """
                )
                conn.commit()
                row = conn.execute("SELECT value FROM kaona_id WHERE key='format'").fetchone()
                if not row or int(row["value"]) < SYNC_FORMAT:
                    conn.execute("DELETE FROM kaona_sync_state WHERE deleted=1")
                    conn.execute("DELETE FROM kaona_id WHERE key='cursor'")
                    conn.execute(
                        "INSERT INTO kaona_id (key, value) VALUES ('format', ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                        (str(SYNC_FORMAT),),
                    )
                    conn.commit()
            finally:
                conn.close()

    def _get(self, key: str) -> Optional[str]:
        if key == "token":
            return self._load_token()

        with self.db._lock:
            conn = self.db._connect()
            try:
                row = conn.execute("SELECT value FROM kaona_id WHERE key=?", (key,)).fetchone()
                return row["value"] if row else None
            finally:
                conn.close()

    def _set(self, **values: Optional[str]) -> None:
        if "token" in values:
            tok = values.pop("token")
            if tok is None:
                self._memory_token = None
                self._unlink_token_file()
                self._delete_sqlite_token()
            else:
                self._store_token(str(tok))

        if not values:
            return

        with self.db._lock:
            conn = self.db._connect()
            try:
                for k, v in values.items():
                    if v is None:
                        conn.execute("DELETE FROM kaona_id WHERE key=?", (k,))
                    else:
                        conn.execute(
                            "INSERT INTO kaona_id (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                            (k, str(v)),
                        )
                conn.commit()
            finally:
                conn.close()

    # ---------------------------------------------------------------- session token

    def _load_token(self) -> Optional[str]:
        if self._memory_token:
            return self._memory_token
        if SESSION_TOKEN_PATH.exists():
            try:
                raw = SESSION_TOKEN_PATH.read_bytes()
                tok = _decrypt_bytes(raw).decode("utf-8").strip()
                # Written before the token had its own keyring entry: that entry is the BYOK keys'
                # (a JSON object) unless the token overwrote them.
                shared_entry = raw.strip() in (b"keyring:v1", b"keychain:v1")
                if shared_entry and (not tok or tok.startswith("{")):
                    return None
                if tok:
                    # Moved to its own keyring entry, or away from the key file.
                    if shared_entry or is_file_key_blob(raw):
                        self._migrate_token(tok, weak_file=is_file_key_blob(raw))
                    return tok
            except Exception:
                pass
        # Migration: legacy plaintext in SQLite
        with self.db._lock:
            conn = self.db._connect()
            try:
                row = conn.execute("SELECT value FROM kaona_id WHERE key='token'").fetchone()
            finally:
                conn.close()
        tok = str(row["value"]).strip() if row and row["value"] else ""
        if not tok:
            return None
        self._migrate_token(tok, weak_file=True)
        return tok

    def _store_token(self, token: str) -> None:
        """DPAPI or the OS keyring, otherwise memory only. Raises when writing there fails."""
        try:
            enc = _encrypt_bytes(token.encode("utf-8"), keyring_entry=SESSION_KEYRING_ENTRY, require_os_store=True)
        except SecureStoreUnavailable:
            self._memory_token = token
            self._unlink_token_file()
        else:
            write_secure_file(SESSION_TOKEN_PATH, enc)
            self._memory_token = None
        self._delete_sqlite_token()

    def _migrate_token(self, token: str, weak_file: bool) -> None:
        """Moves an older copy to where tokens go now. Failing that, the weak copy (plaintext in SQLite,
        key file) is removed all the same and this run keeps the token in memory."""
        try:
            self._store_token(token)
        except Exception:
            self._memory_token = token
            if weak_file:
                self._unlink_token_file()
            try:
                self._delete_sqlite_token()
            except Exception:
                pass

    def _unlink_token_file(self) -> None:
        try:
            SESSION_TOKEN_PATH.unlink()
        except OSError:
            pass

    def _delete_sqlite_token(self) -> None:
        with self.db._lock:
            conn = self.db._connect()
            try:
                conn.execute("DELETE FROM kaona_id WHERE key='token'")
                conn.commit()
            finally:
                conn.close()

    # ---------------------------------------------------------------- account

    def _is_strict_local_only(self) -> bool:
        try:
            return bool(self.db.get_settings().get("strict_local_only", False))
        except Exception:
            return False

    def _is_opted_in(self, key: str) -> bool:
        try:
            return bool(self.db.get_settings().get(key, False))
        except Exception:
            return False

    def status(self) -> Dict[str, Any]:
        token = self._get("token")
        strict_local = self._is_strict_local_only()
        attempt = self._browser
        browser = None
        if attempt is not None and attempt.code:
            browser = {
                "code": attempt.code,
                "page": APPROVE_PAGE,
                "url": attempt.url,
                "expires_in": max(0, int(attempt.deadline - time.monotonic())),
            }
        return {
            "connected": bool(token),
            # False: no DPAPI nor keyring here, the session lasts until the engine stops.
            "session_persisted": bool(token) and self._memory_token is None,
            # Sign in with the browser: the code to approve (never the poll token), or why it ended.
            "browser_sign_in": browser,
            "browser_sign_in_pending": attempt is not None,
            "browser_sign_in_error": self._browser_error,
            # From /v1/auth/me: false unless kaona-api says true (it does not send it yet).
            "is_admin": bool(token) and self._get("is_admin") == "1",
            "session_app": self._get("session_app") if token else None,
            "paused_strict_local": strict_local,
            "email": self._get("email"),
            "name": self._get("name"),
            "device": _device_name(),
            "last_sync_at": self.last_sync_at,
            "last_error": self.last_error,
            "account_full": self.account_full,
            "counts": self.last_counts,
            "api": API,
            "sync_keys": self._is_opted_in("kaona_id_sync_keys"),
            "sync_history": self._is_opted_in("kaona_id_sync_history"),
            "sync_conferences": self._is_opted_in("kaona_id_sync_conferences"),
            "sync_voiceprints": self._is_opted_in("kaona_id_sync_voiceprints"),
        }

    def _http(self, method: str, path: str, body: Any = None, token: Optional[str] = None) -> Any:
        status, data = _send(method, path, body, token)
        if status == 401 and token:
            # Session revoked or expired: sign out here, the account is untouched. Not when a newer
            # session replaced it while this request was on its way.
            if self._get("token") in (None, token):
                self._set(token=None, is_admin=None, session_app=None)
            raise RuntimeError("Session Kaona ID expirée : reconnecte-toi.")
        if status >= 400:
            msg = (data or {}).get("error") if isinstance(data, dict) else None
            if status == 413:
                raise SpeechAccountFull(msg or ACCOUNT_FULL_FALLBACK)
            raise RuntimeError(msg or f"Kaona ID : erreur {status}")
        return data

    def _raw(self, method: str, path: str, body: Any = None, token: Optional[str] = None) -> Any:
        """Like _http, but a 401 never signs out the stored session: for a token that is not the stored one
        (a session arriving after a cancel) and for the sign-in calls, which carry none."""
        status, data = _send(method, path, body, token)
        if status >= 400:
            msg = (data or {}).get("error") if isinstance(data, dict) else None
            raise ApiError(status, msg or "")
        return data

    def _revoke(self, token: str) -> bool:
        """Closes one session on the server. True when kaona-api answered (a 401: already closed)."""
        try:
            self._raw("POST", "/v1/auth/logout", {}, token)
            return True
        except ApiError as e:
            return e.status == 401
        except Exception:
            return False

    def send_code(self, email: str) -> Dict[str, Any]:
        email = (email or "").strip().lower()
        if "@" not in email:
            raise ValueError("Adresse e-mail invalide")
        self._http("POST", "/v1/auth/magic-link", {"email": email})
        return {"ok": True, "email": email}

    def verify(self, email: str, code: str) -> Dict[str, Any]:
        email = (email or "").strip().lower()
        data = self._http(
            "POST", "/v1/auth/magic-link/verify",
            {"email": email, "code": (code or "").strip(), "device": _device_name()},
        )
        self.browser_cancel()
        self._adopt_session(data, email)
        return self.status()

    def _adopt_session(self, data: Dict[str, Any], email_hint: str = "") -> None:
        """Keeps a new session (e-mail code or browser): token stored, account named, sync woken. The one
        it replaces is closed on the server. A session that cannot be saved is closed too (SessionNotSaved)."""
        user = (data or {}).get("user") or {}
        email = user.get("email") or email_hint or ""
        token = data["token"]
        previous = None
        try:
            previous = self._get("token")
            # A new account link starts a full sync: forget what another account left here.
            if self._get("user_id") != str(user.get("id")):
                self._reset_sync_state()
            self._set(
                token=token,
                email=email or None,
                name=user.get("name") or user.get("handle") or (email.split("@")[0] if email else None),
                user_id=str(user.get("id")),
                is_admin=None,
                session_app=None,
            )
        except Exception as e:
            closed = self._discard_session(token, previous)
            raise SessionNotSaved(SESSION_NOT_SAVED_CLOSED if closed else SESSION_NOT_SAVED_OPEN) from e
        if previous and previous != token:
            self._revoke(previous)
        self.last_error = None
        self.account_full = self._blocked_push = None
        self._me_checked_at = None
        try:
            self._refresh_me(token)
        except Exception:
            pass
        self.wake()

    def _discard_session(self, token: str, previous: Optional[str]) -> bool:
        """Closes a session that could not be saved and puts the previous one back. False: still open there."""
        closed = self._revoke(token)
        try:
            if previous and previous != token:
                # Written again: the keyring entry may already hold the new token.
                self._store_token(previous)
            else:
                self._set(token=None)
        except Exception:
            self._memory_token = previous if previous != token else None
        return closed

    def _refresh_me(self, token: str) -> None:
        """GET /v1/auth/me: is the account an administrator, which app the session belongs to."""
        me = self._http("GET", "/v1/auth/me", token=token)
        session = me.get("session") if isinstance(me, dict) and isinstance(me.get("session"), dict) else {}
        app = session.get("app")
        self._set(
            is_admin="1" if _is_admin(me) else "0",
            session_app=app if isinstance(app, str) and re.fullmatch(r"[a-z-]{1,40}", app) else None,
        )
        self._me_checked_at = time.monotonic()

    def logout(self) -> Dict[str, Any]:
        """Closes the session on kaona-api, then here. server_signed_out is false when kaona-api could not
        be reached: the session then stays open there until it expires or is removed from Kaona ID."""
        self.browser_cancel()
        token = self._get("token")
        server_ok = self._revoke(token) if token else True
        self._set(token=None, is_admin=None, session_app=None)
        self.last_sync_at = None
        self.account_full = None
        self._blocked_push = None
        self._me_checked_at = None
        return {**self.status(), "server_signed_out": server_ok}

    # ---------------------------------------------------------------- sign in with the browser

    def browser_start(self, locale: Optional[str] = None) -> Dict[str, Any]:
        """Asks kaona-api for a device code for kaona-flow. The dashboard opens status()["browser_sign_in"]["url"].
        Nothing is asked when already signed in."""
        with self._lock:
            self._drop_browser()
            self._browser_error = None
            if self._get("token"):
                return self.status()
            if self._is_strict_local_only():
                self._browser_error = "strict_local"
                return self.status()
            attempt = _BrowserAttempt()
            self._browser = attempt
        try:
            res = self._raw("POST", "/v1/auth/device-code", {"device": _device_name(), "app": APP_ID})
        except ApiError as e:
            return self._browser_fail(attempt, "rate_limited" if e.status == 429 else "unavailable")
        except Exception:
            return self._browser_fail(attempt, "unavailable")
        res = res if isinstance(res, dict) else {}
        code = str(res.get("code") or "").upper()
        poll_token = res.get("pollToken")
        # Checked before the code goes into a URL handed to the system.
        if not _CODE_RE.match(code) or not isinstance(poll_token, str) or not _POLL_TOKEN_RE.match(poll_token):
            return self._browser_fail(attempt, "unavailable")
        if len(code) == 8:
            code = f"{code[:4]}-{code[4:]}"
        try:
            interval = float(res.get("interval") or 3)
        except (TypeError, ValueError):
            interval = 3.0
        with self._lock:
            if self._browser is not attempt:
                return self.status()
            attempt.code = code
            attempt.poll_token = poll_token
            attempt.url = approval_url(code, locale)
            attempt.deadline = time.monotonic() + CODE_TTL_SEC
            attempt.interval = min(10.0, max(2.0, interval))
        self._spawn_poller(attempt)
        return self.status()

    def browser_cancel(self) -> Dict[str, Any]:
        """kaona-api has no cancel route: unpolled, the code expires and no session is ever opened."""
        with self._lock:
            self._drop_browser()
            self._browser_error = None
        return self.status()

    def _drop_browser(self) -> None:
        if self._browser is not None:
            self._browser.stop.set()
            self._browser.poll_token = None
        self._browser = None

    def _browser_fail(self, attempt: _BrowserAttempt, reason: str) -> Dict[str, Any]:
        with self._lock:
            if self._browser is attempt:
                self._drop_browser()
                self._browser_error = reason
        return self.status()

    def _browser_poll_loop(self, attempt: _BrowserAttempt) -> None:
        delay: Optional[float] = attempt.interval
        while delay is not None and not attempt.stop.wait(delay):
            try:
                delay = self._browser_poll_once(attempt)
            except Exception:
                delay = attempt.interval

    def _browser_poll_once(self, attempt: _BrowserAttempt) -> Optional[float]:
        """One poll. Returns the delay before the next one, or None when this attempt is over."""
        with self._lock:
            if self._browser is not attempt or not attempt.poll_token:
                return None
            poll_token = attempt.poll_token
        if time.monotonic() >= attempt.deadline:
            self._browser_fail(attempt, "expired")
            return None
        try:
            res = self._raw("POST", "/v1/auth/device-code/poll", {"pollToken": poll_token})
        except ApiError as e:
            # Only an unknown or used code ends the wait; a 429 or a server restarting does not.
            if e.status in (404, 410):
                self._browser_fail(attempt, "expired")
                return None
            return attempt.interval * (5 if e.status == 429 else 1)
        except Exception:
            return attempt.interval
        res = res if isinstance(res, dict) else {}
        token = res.get("token") if isinstance(res.get("token"), str) else ""
        with self._lock:
            current = self._browser is attempt
            if current and token and isinstance(res.get("user"), dict):
                # Taken now, under the lock: a cancel arriving later finds no attempt to drop.
                self._drop_browser()
                self._browser_error = None
                adopt = True
            else:
                adopt = False
        if adopt:
            try:
                self._adopt_session(res)
            except SessionNotSaved as e:
                # The attempt is already dropped, so _browser_fail would say nothing.
                with self._lock:
                    if self._browser is None:
                        self._browser_error = "failed"
                self.last_error = str(e)
            return None
        if not current:
            # Cancelled (or signed out) while this request was in flight: nobody will use that session.
            if token:
                self._revoke(token)
            return None
        if token:
            # A token without its account: not kept, and closed.
            self._revoke(token)
            self._browser_fail(attempt, "failed")
            return None
        if res.get("pending"):
            return attempt.interval
        self._browser_fail(attempt, "failed")
        return None

    def _reset_sync_state(self) -> None:
        with self.db._lock:
            conn = self.db._connect()
            try:
                conn.execute("DELETE FROM kaona_sync_state")
                conn.execute("DELETE FROM kaona_id WHERE key IN ('cursor', 'keys_hash', 'keys_at')")
                conn.commit()
            finally:
                conn.close()

    # ---------------------------------------------------------------- local items

    def _rows(self, sql: str, args: Tuple = ()) -> List[Dict[str, Any]]:
        with self.db._lock:
            conn = self.db._connect()
            try:
                return [dict(r) for r in conn.execute(sql, args).fetchall()]
            finally:
                conn.close()

    def _local_items(self) -> Dict[Tuple[str, str], Dict[str, Any]]:
        out: Dict[Tuple[str, str], Dict[str, Any]] = {}
        for r in self._rows(f"SELECT {', '.join(DICT_COLS)} FROM dictionary"):
            out[("dictionary", _key_id(r["word"]))] = r
        for r in self._rows(f"SELECT {', '.join(SNIPPET_COLS)} FROM snippets"):
            out[("snippet", _key_id(r["trigger_phrase"]))] = r
        for r in self._rows(f"SELECT {', '.join(STYLE_COLS)} FROM style_profiles"):
            out[("style", _key_id(r["id"]))] = r
        for r in self._rows(f"SELECT {', '.join(NOTE_COLS)} FROM notes"):
            out[("note", _key_id(r["id"]))] = r
        if self._is_opted_in("kaona_id_sync_history"):
            for r in self._rows(
                f"SELECT {', '.join(HISTORY_COLS)} FROM history ORDER BY timestamp_ms DESC LIMIT {HISTORY_LIMIT}"
            ):
                out[("history", _key_id(r["id"]))] = r
        if self._is_opted_in("kaona_id_sync_conferences"):
            for r in self._rows(f"SELECT {', '.join(CONFERENCE_COLS)} FROM conferences"):
                out[("conference", _key_id(r["id"]))] = r
        if self._is_opted_in("kaona_id_sync_voiceprints"):
            for r in self._rows(f"SELECT {', '.join(VOICEPRINT_COLS)} FROM speaker_voiceprints"):
                out[("voiceprint", _key_id(r["speaker_name"]))] = r
        for r in self._rows("SELECT key, value FROM settings"):
            if r["key"] in SHARED_SETTINGS:
                try:
                    value = json.loads(r["value"])
                except Exception:
                    value = r["value"]
                out[("setting", _key_id(r["key"]))] = {"key": r["key"], "value": value}

        return out

    def _apply(self, kind: str, data: Optional[Dict[str, Any]], deleted: bool, old: Optional[Dict[str, Any]]) -> None:
        """Writes one item from the account into the local database."""
        with self.db._lock:
            conn = self.db._connect()
            try:
                now_iso = datetime.now(timezone.utc).isoformat()
                if kind == "dictionary":
                    word = (data or old or {}).get("word")
                    if not word:
                        return
                    if deleted:
                        conn.execute("DELETE FROM dictionary WHERE word=? COLLATE NOCASE", (word,))
                    else:
                        d = data or {}
                        cur = conn.execute(
                            "SELECT id, category, source, is_active FROM dictionary WHERE word=? COLLATE NOCASE",
                            (word,),
                        ).fetchone()
                        repl = d.get("replacement") if d.get("replacement") is not None else word
                        cat = d.get("category") or (cur["category"] if cur else None) or "personal"
                        src = d.get("source") or (cur["source"] if cur else None) or "ios"
                        active = (
                            int(bool(d.get("is_active")))
                            if d.get("is_active") is not None
                            else (int(cur["is_active"]) if cur and cur["is_active"] is not None else 1)
                        )
                        vals = [word, repl, cat, src, active]
                        if cur:
                            conn.execute(
                                "UPDATE dictionary SET word=?, replacement=?, category=?, source=?, is_active=? WHERE id=?",
                                (*vals, cur["id"]),
                            )
                        else:
                            conn.execute(
                                "INSERT INTO dictionary (id, word, replacement, category, source, is_active, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                (str(uuid.uuid4()), *vals, now_iso),
                            )
                elif kind == "snippet":
                    trig = (data or old or {}).get("trigger_phrase")
                    if not trig:
                        return
                    if deleted:
                        conn.execute("DELETE FROM snippets WHERE trigger_phrase=? COLLATE NOCASE", (trig,))
                    else:
                        d = data or {}
                        cur = conn.execute(
                            "SELECT id, category, is_active FROM snippets WHERE trigger_phrase=? COLLATE NOCASE",
                            (trig,),
                        ).fetchone()
                        exp = d.get("expansion") if d.get("expansion") is not None else ""
                        cat = d.get("category") or (cur["category"] if cur else None) or "general"
                        active = (
                            int(bool(d.get("is_active")))
                            if d.get("is_active") is not None
                            else (int(cur["is_active"]) if cur and cur["is_active"] is not None else 1)
                        )
                        vals = [trig, exp, cat, active]
                        if cur:
                            conn.execute(
                                "UPDATE snippets SET trigger_phrase=?, expansion=?, category=?, is_active=? WHERE id=?",
                                (*vals, cur["id"]),
                            )
                        else:
                            conn.execute(
                                "INSERT INTO snippets (id, trigger_phrase, expansion, category, is_active, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                                (str(uuid.uuid4()), *vals, now_iso),
                            )
                elif kind == "style":
                    sid = (data or old or {}).get("id")
                    if not sid:
                        return
                    if deleted:
                        conn.execute("DELETE FROM style_profiles WHERE id=? AND COALESCE(is_builtin, 0) = 0", (sid,))
                    else:
                        d = data or {}
                        cur = conn.execute(
                            "SELECT language, is_builtin FROM style_profiles WHERE id=?",
                            (sid,),
                        ).fetchone()
                        default_builtin = 1 if str(sid) in ("code", "chat", "email", "creative", "default") else 0
                        lang_val = d.get("language") or (cur["language"] if cur else None) or "default"
                        builtin_val = (
                            int(bool(d.get("is_builtin")))
                            if d.get("is_builtin") is not None
                            else (int(cur["is_builtin"]) if cur and cur["is_builtin"] is not None else default_builtin)
                        )
                        auto_lists = 1 if d.get("auto_format_lists", 1) else 0
                        preserve_tech = 1 if d.get("preserve_technical_terms", 1) else 0
                        conn.execute(
                            "INSERT OR REPLACE INTO style_profiles (id, name, description, app_patterns, tone_prompt, auto_format_lists, preserve_technical_terms, language, is_builtin, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                            (
                                sid,
                                d.get("name") or sid,
                                d.get("description") or "",
                                d.get("app_patterns") or "",
                                d.get("tone_prompt") or "",
                                auto_lists,
                                preserve_tech,
                                lang_val,
                                builtin_val,
                                now_iso,
                            ),
                        )
                elif kind == "note":
                    nid = (data or old or {}).get("id")
                    if not nid:
                        return
                    if deleted:
                        conn.execute("DELETE FROM notes WHERE id=?", (nid,))
                    else:
                        conn.execute(
                            "INSERT OR REPLACE INTO notes (id, title, content, created_at, updated_at, timestamp_ms) VALUES (?, ?, ?, ?, ?, ?)",
                            tuple(data.get(c) for c in NOTE_COLS),
                        )
                elif kind == "history":
                    if not self._is_opted_in("kaona_id_sync_history"):
                        return
                    hid = (data or old or {}).get("id")
                    if not hid:
                        return
                    if deleted:
                        conn.execute("DELETE FROM history WHERE id=?", (hid,))
                    else:
                        cols = [c for c in HISTORY_COLS if data.get(c) is not None]
                        conn.execute(
                            f"INSERT OR REPLACE INTO history ({', '.join(cols)}) VALUES ({', '.join('?' for _ in cols)})",
                            tuple(data.get(c) for c in cols),
                        )
                elif kind == "conference":
                    if not self._is_opted_in("kaona_id_sync_conferences"):
                        return
                    cid = (data or old or {}).get("id")
                    if not cid:
                        return
                    if deleted:
                        conn.execute("DELETE FROM conferences WHERE id=?", (cid,))
                    else:
                        # Keep this computer's audio path if it recorded the conference.
                        cur = conn.execute("SELECT audio_path FROM conferences WHERE id=?", (cid,)).fetchone()
                        cols = [c for c in CONFERENCE_COLS if data.get(c) is not None]
                        vals = [data.get(c) for c in cols]
                        if cur and cur["audio_path"]:
                            cols.append("audio_path")
                            vals.append(cur["audio_path"])
                        conn.execute(
                            f"INSERT OR REPLACE INTO conferences ({', '.join(cols)}) VALUES ({', '.join('?' for _ in cols)})",
                            vals,
                        )
                elif kind == "voiceprint":
                    if not self._is_opted_in("kaona_id_sync_voiceprints"):
                        return
                    name = (data or old or {}).get("speaker_name")
                    if not name:
                        return
                    if deleted:
                        conn.execute("DELETE FROM speaker_voiceprints WHERE speaker_name=? COLLATE NOCASE", (name,))
                    else:
                        cur = conn.execute(
                            "SELECT id FROM speaker_voiceprints WHERE speaker_name=? COLLATE NOCASE", (name,)
                        ).fetchone()
                        d = data or {}
                        vals = (
                            d.get("speaker_name") or name,
                            float(d.get("f0_hz") or 140.0),
                            float(d.get("centroid_hz") or 1400.0),
                            float(d.get("low_ratio") or 0.55),
                            str(d.get("embedding_json") or "[]"),
                            str(d.get("model_kind") or "acoustic"),
                            int(d.get("sample_count") or 1),
                        )
                        if cur:
                            conn.execute(
                                "UPDATE speaker_voiceprints SET speaker_name=?, f0_hz=?, centroid_hz=?, low_ratio=?, embedding_json=?, model_kind=?, sample_count=?, updated_at=? WHERE id=?",
                                (*vals, now_iso, cur["id"]),
                            )
                        else:
                            conn.execute(
                                "INSERT INTO speaker_voiceprints (id, speaker_name, f0_hz, centroid_hz, low_ratio, embedding_json, model_kind, sample_count, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                (str(uuid.uuid4()), *vals, now_iso),
                            )
                elif kind == "setting":
                    key = (data or old or {}).get("key")
                    if key not in SHARED_SETTINGS:
                        return
                    if deleted:
                        conn.execute("DELETE FROM settings WHERE key=?", (key,))
                    else:
                        conn.execute(
                            "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                            (key, json.dumps(data.get("value"), ensure_ascii=False)),
                        )
                    self._settings_changed = True
                conn.commit()
            finally:
                conn.close()

    # ---------------------------------------------------------------- sync

    def wake(self) -> None:
        self._wake.set()

    def sync_now(self, manual: bool = False) -> Dict[str, Any]:
        """manual: asked from the settings (button), so additions refused for a full account go again."""
        if self._is_strict_local_only():
            raise RuntimeError("Mode 100 % Local Strict actif : synchronisation cloud Kaona ID en pause.")
        token = self._get("token")
        if not token:
            raise RuntimeError("Pas connecté à Kaona ID")
        with self._sync_lock:
            try:
                if manual or self._me_checked_at is None or time.monotonic() - self._me_checked_at > ME_REFRESH_SEC:
                    try:
                        self._refresh_me(token)
                    except Exception:
                        # A blip or an older server: the sync goes on. A 401 has already signed out (_http).
                        self._me_checked_at = time.monotonic()
                        token = self._get("token")
                        if not token:
                            raise RuntimeError("Session Kaona ID expirée : reconnecte-toi.")
                counts = self._sync_items(token, retry_blocked=manual)
                counts["keys"] = self._sync_keys(token)
                if self._settings_changed and self.on_settings_changed:
                    self._settings_changed = False
                    try:
                        self.on_settings_changed()
                    except Exception:
                        pass
                self.last_counts = counts
                self.last_sync_at = time.time()
                self.last_error = None
            except Exception as e:
                self.last_error = str(e)
                raise
        return self.status()

    def _state(self) -> Dict[Tuple[str, str], Dict[str, Any]]:
        return {(r["kind"], r["id"]): r for r in self._rows("SELECT kind, id, hash, at, deleted FROM kaona_sync_state")}

    def _save_state(self, rows: List[Tuple[str, str, str, int, int]]) -> None:
        if not rows:
            return
        with self.db._lock:
            conn = self.db._connect()
            try:
                conn.executemany(
                    "INSERT OR REPLACE INTO kaona_sync_state (kind, id, hash, at, deleted) VALUES (?, ?, ?, ?, ?)",
                    rows,
                )
                conn.commit()
            finally:
                conn.close()

    def _sync_items(self, token: str, retry_blocked: bool = True) -> Dict[str, int]:
        pulled = pushed = 0
        state = self._state()
        local = self._local_items()

        # 1. Pull: the account's changes since our cursor.
        cursor = int(self._get("cursor") or 0)
        applied: Dict[Tuple[str, str], Tuple[int, bool]] = {}
        while True:
            page = self._http("GET", f"/v1/me/speech?since={cursor}", token=token)
            for it in page.get("items", []):
                k = (it["kind"], it["id"])
                seen = state.get(k)
                if seen and seen["at"] >= it["at"]:
                    continue
                deleted = bool(it.get("deleted"))
                self._apply(it["kind"], it.get("data"), deleted, local.get(k))
                applied[k] = (int(it["at"]), deleted)
                pulled += 1
            cursor = int(page.get("now") or cursor)
            if not page.get("more"):
                break

        # Remember what was applied as it reads back here (SQLite types, defaults), so an
        # item that comes back slightly different is not taken for a change made here.
        local = self._local_items()
        new_state = []
        for k, (at, deleted) in applied.items():
            if not deleted and k not in local:
                # Received but not applied here (a kind this version does not keep):
                # never record it as deleted, or it would be skipped for good.
                continue
            h = "" if deleted else _hash(local[k])
            new_state.append((k[0], k[1], h, at, 1 if deleted else 0))
            state[k] = {"hash": h, "at": at, "deleted": 1 if deleted else 0}
        self._save_state(new_state)
        self._set(cursor=str(cursor))

        # 2. Push: what changed here since the last sync.
        now_ms = int(time.time() * 1000)
        adds, dels, new_state = [], [], []
        for (kind, iid), data in local.items():
            h = _hash(data)
            seen = state.get((kind, iid))
            if seen and not seen["deleted"] and seen["hash"] == h:
                continue
            adds.append({"kind": kind, "id": iid, "data": data, "at": now_ms})
            new_state.append((kind, iid, h, now_ms, 0))
        # Types non synchronisés sur ce poste (cases Kaona ID décochées, ce qui est le réglage par
        # défaut) : leur absence dans `local` n'est pas une suppression. Sans cela, la
        # première synchro après la mise à jour enverrait la suppression de tout l'historique, des
        # conférences et des empreintes vocales déjà synchronisés, puis les autres appareils
        # l'appliqueraient.
        excluded_kinds = {
            kind
            for kind, setting in (
                ("history", "kaona_id_sync_history"),
                ("conference", "kaona_id_sync_conferences"),
                ("voiceprint", "kaona_id_sync_voiceprints"),
            )
            if not self._is_opted_in(setting)
        }
        for (kind, iid), seen in state.items():
            if kind in excluded_kinds:
                continue
            if not seen["deleted"] and (kind, iid) not in local:
                # History beyond the last HISTORY_LIMIT entries is not a deletion.
                if kind == "history" and self._rows("SELECT 1 FROM history LIMIT 1") and len(
                    [k for k in local if k[0] == "history"]
                ) >= HISTORY_LIMIT:
                    continue
                dels.append({"kind": kind, "id": iid, "deleted": True, "at": now_ms})
                new_state.append((kind, iid, "", now_ms, 1))
        # Batches of at most 500 items and about 3 MB; an item over the account's limit
        # (256 KB, a whole conference) stays on this computer instead of blocking the rest.
        sent_ids: set = set()

        def send(items: List[Dict[str, Any]]) -> None:
            batch, size = [], 0
            for item in items:
                n = len(json.dumps(item.get("data"), ensure_ascii=False).encode("utf-8"))
                if n > MAX_ITEM_BYTES:
                    continue
                if batch and (len(batch) >= 500 or size + n > MAX_BATCH_BYTES):
                    self._http("PUT", "/v1/me/speech", {"items": batch}, token)
                    sent_ids.update((b["kind"], b["id"]) for b in batch)
                    batch, size = [], 0
                batch.append(item)
                size += n
            if batch:
                self._http("PUT", "/v1/me/speech", {"items": batch}, token)
                sent_ids.update((b["kind"], b["id"]) for b in batch)

        # Un envoi est gardé en entier ou pas du tout, et un compte plein refuse (413) tout
        # envoi qui le fait grossir. Les suppressions partent donc seules et d'abord : elles passent
        # toujours et font de la place. Ce qui est parti est noté même si un envoi suivant échoue.
        # Après un 413, on retient l'empreinte de ce qui reste à envoyer (sans `at`, qui change à chaque
        # passage). La synchro automatique ne renvoie rien tant qu'elle ne change pas, sauf si une
        # suppression reçue d'un autre appareil a pu faire de la place. Une suppression peut elle aussi
        # recevoir 413 (élément que le compte n'a jamais reçu) : même traitement.
        def pending_key(skip: set) -> str:
            return _hash(sorted([s[0], s[1], s[2], s[4]] for s in new_state if (s[0], s[1]) not in skip))

        pulled_deletion = any(deleted for _, deleted in applied.values())
        try:
            if not new_state:
                self.account_full = self._blocked_push = None
            elif retry_blocked or pulled_deletion or pending_key(set()) != self._blocked_push:
                try:
                    send(dels)
                    send(adds)
                    self.account_full = self._blocked_push = None
                except SpeechAccountFull as e:
                    self.account_full = str(e)
                    self._blocked_push = pending_key(sent_ids)
        finally:
            self._save_state([s for s in new_state if (s[0], s[1]) in sent_ids])
        pushed = len(sent_ids)
        return {"pulled": pulled, "pushed": pushed}

    def _sync_keys(self, token: str) -> int:
        if not self._is_opted_in("kaona_id_sync_keys"):
            return 0
        local = {k: v for k, v in (self.db.get_api_keys() or {}).items() if v}
        h = _hash(local)
        changed_here = h != (self._get("keys_hash") or "")
        if changed_here and local:
            at = int(time.time() * 1000)
            res = self._http("PUT", "/v1/me/speech/keys", {"keys": local, "at": at}, token)
            if _hash(res.get("keys") or {}) == h:
                self._set(keys_hash=h, keys_at=str(res.get("at") or at))
                return len(local)
        remote = self._http("GET", "/v1/me/speech/keys", token=token)
        r_at = int(remote.get("at") or 0)
        if r_at > int(self._get("keys_at") or 0) and remote.get("keys"):
            self.db.save_api_keys(remote["keys"])
            merged = {k: v for k, v in (self.db.get_api_keys() or {}).items() if v}
            self._set(keys_hash=_hash(merged), keys_at=str(r_at))
            return len(remote["keys"])
        return 0

    def run_forever(self) -> None:
        first_wait = after_startup(ACCOUNT_SYNC_AFTER_SEC)
        while True:
            self._wake.wait(first_wait)
            first_wait = SYNC_EVERY_SEC
            self._wake.clear()
            if self._is_strict_local_only() or not self._get("token"):
                continue
            try:
                self.sync_now()
            except Exception:
                pass


def install_kaona_id(app: Any, coordinator: Any) -> KaonaIdSync:
    """Adds the /api/kaona-id routes to the engine and starts the background sync."""
    from fastapi import HTTPException
    from pydantic import BaseModel

    sync = KaonaIdSync(coordinator.db)

    def _refresh_engine_settings() -> None:
        s = coordinator.db.get_settings()
        coordinator.hotkeys.update_config(s)
        if hasattr(coordinator, "_cached_show_pill_in_dictation"):
            coordinator._cached_show_pill_in_dictation = bool(s.get("show_pill_in_dictation", True))
        if hasattr(coordinator, "_cached_show_pill_outside_dictation"):
            coordinator._cached_show_pill_outside_dictation = bool(
                s.get("show_pill_outside_dictation", not bool(s.get("oled_auto_hide", True)))
            )

    sync.on_settings_changed = _refresh_engine_settings

    class EmailIn(BaseModel):
        email: str

    class CodeIn(BaseModel):
        email: str
        code: str

    class BrowserIn(BaseModel):
        locale: Optional[str] = None

    def _guard(fn, *args):
        try:
            return fn(*args)
        except (RuntimeError, ValueError) as e:
            raise HTTPException(status_code=400, detail=str(e))
        except httpx.HTTPError:
            raise HTTPException(status_code=502, detail="Kaona ID injoignable : vérifie la connexion Internet.")

    @app.get("/api/kaona-id")
    async def api_kaona_id_status():
        return sync.status()

    @app.post("/api/kaona-id/send-code")
    async def api_kaona_id_send_code(body: EmailIn):
        import asyncio
        return await asyncio.to_thread(_guard, sync.send_code, body.email)

    @app.post("/api/kaona-id/verify")
    async def api_kaona_id_verify(body: CodeIn):
        import asyncio
        return await asyncio.to_thread(_guard, sync.verify, body.email, body.code)

    @app.post("/api/kaona-id/browser/start")
    async def api_kaona_id_browser_start(body: BrowserIn):
        import asyncio
        return await asyncio.to_thread(_guard, sync.browser_start, (body.locale or "")[:12])

    @app.post("/api/kaona-id/browser/cancel")
    async def api_kaona_id_browser_cancel():
        return sync.browser_cancel()

    @app.post("/api/kaona-id/sync")
    async def api_kaona_id_sync():
        import asyncio
        # The button always retries, even what a full account refused (its message says to relaunch).
        return await asyncio.to_thread(_guard, sync.sync_now, True)

    @app.post("/api/kaona-id/logout")
    async def api_kaona_id_logout():
        import asyncio
        return await asyncio.to_thread(_guard, sync.logout)

    # Kaona Clipboard's relay token (clipboard_relay.py): the session stays here, the desktop app gets the token.
    from engine.sync.clipboard_relay import install_clipboard_relay

    install_clipboard_relay(app, sync)

    # No sync.wake() here: an already signed-in session waits ACCOUNT_SYNC_AFTER_SEC (20 s) before its first request.
    threading.Thread(target=sync.run_forever, name="KaonaIdSync", daemon=True).start()
    return sync
