"""Access control of the engine API.

Every HTTP request and the /ws WebSocket must carry the local token, created at each engine
launch and written to a file of the user's profile that only the Kaona interface reads:
  - Windows: %LOCALAPPDATA%\\KaonaSpeech\\engine-token
  - macOS:   ~/Library/Application Support/KaonaSpeech/engine-token
  - other:   ~/.config/kaona-speech/engine-token
  (KAONA_TOKEN_FILE overrides the path.)

The token goes in the `X-Kaona-Token` header. A browser cannot set headers on a WebSocket, so
/ws also accepts it as a subprotocol `kaona-token.<token>` (the engine then answers with the
plain `kaona` subprotocol: the token is never echoed back).

Loopback requests also have their `Host` checked (against DNS rebinding) and their `Origin`
when present (only the interface's own origins). A request from another machine (possible only
when KAONA_HOST opens the engine to the network) can reach POST /api/mobile/transcribe only,
with the separate mobile token KAONA_MOBILE_TOKEN (`X-Kaona-Mobile-Token` header or
`Authorization: Bearer`); without KAONA_MOBILE_TOKEN it is refused.
"""

from __future__ import annotations

import hmac
import json
import os
import secrets
import sys
from pathlib import Path
from typing import Iterable, Optional

TOKEN_HEADER = "x-kaona-token"
MOBILE_TOKEN_HEADER = "x-kaona-mobile-token"
WS_TOKEN_PREFIX = "kaona-token."
WS_SUBPROTOCOL = "kaona"
MOBILE_PATH = "/api/mobile/transcribe"

# Le jeton publié dans speech-bridge.json pour les autres apps Kaona n'ouvre que
# ces routes (transcription, sous-titres, synthèse vocale, état). Jamais l'historique, le
# coffre, les réglages, les mises à jour, ni /api/suite/action (dictée au curseur).
SUITE_SCOPED_PATHS = frozenset({
    "/api/suite/status",
    "/api/suite/transcribe",
    "/api/suite/subtitles",
    "/api/suite/tts",
    "/api/suite/vram/release",
})

# Origins of the interface & local Kaona Suite desktop apps (Electron / Tauri / Vite loopback).
DEFAULT_ALLOWED_ORIGINS = (
    "null",
    "file://",
    "app://.",
    "tauri://localhost",
    "http://tauri.localhost",
    "https://tauri.localhost",
    "kaona://localhost",
    "http://127.0.0.1:5179",
    "http://localhost:5179",
)


def _is_trusted_local_kaona_origin(origin: Optional[str], allowed: set) -> bool:
    if origin is None or origin in allowed:
        return True
    low = origin.strip().lower()
    if low.startswith(("http://127.0.0.1:", "http://localhost:")):
        return True
    return False
LOOPBACK_HOSTNAMES = {"127.0.0.1", "localhost", "[::1]"}
LOOPBACK_CLIENTS = {"127.0.0.1", "::1", "::ffff:127.0.0.1"}


def allowed_origins() -> list:
    extra = [o.strip() for o in os.environ.get("KAONA_ALLOWED_ORIGINS", "").split(",") if o.strip()]
    return list(DEFAULT_ALLOWED_ORIGINS) + extra


def is_loopback_host(host: str) -> bool:
    return host.strip().lower() in {"127.0.0.1", "localhost", "::1", "[::1]"}


def default_token_file() -> Path:
    override = os.environ.get("KAONA_TOKEN_FILE")
    if override:
        return Path(override)
    if sys.platform == "win32":
        base = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        return base / "KaonaSpeech" / "engine-token"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "KaonaSpeech" / "engine-token"
    return Path.home() / ".config" / "kaona-speech" / "engine-token"


def generate_token() -> str:
    return secrets.token_urlsafe(32)


def write_token_file(token: str, path: Optional[Path] = None) -> Path:
    """Write the token, readable by the current user only (0600; on Windows the profile's
    LOCALAPPDATA folder is already private to the user)."""
    path = Path(path or default_token_file())
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path.parent, 0o700)
    except OSError:
        pass
    tmp = path.with_name(path.name + ".tmp")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="ascii") as f:
        f.write(token)
    os.replace(tmp, path)
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass
    return path


def remove_token_file(token: str, path: Optional[Path] = None) -> None:
    """Remove the file only if it still holds our token (another engine may have replaced it)."""
    path = Path(path or default_token_file())
    try:
        if path.read_text(encoding="ascii").strip() == token:
            path.unlink()
    except OSError:
        pass


def _same(a: Optional[str], b: Optional[str]) -> bool:
    if not a or not b:
        return False
    return hmac.compare_digest(a.encode("utf-8"), b.encode("utf-8"))


def _hostname(host_header: str) -> str:
    h = host_header.strip().lower()
    if h.startswith("["):
        end = h.find("]")
        return h[: end + 1] if end != -1 else h
    return h.rsplit(":", 1)[0] if ":" in h else h


class EngineAccessMiddleware:
    """Pure ASGI middleware, to be the outermost layer (add it after CORSMiddleware).
    It also covers the static mounts (/audio, /vision_captures) and the Kaona ID routes."""

    def __init__(self, app, token: str, origins: Optional[Iterable[str]] = None,
                 mobile_token_env: str = "KAONA_MOBILE_TOKEN",
                 loopback_clients: Optional[Iterable[str]] = None,
                 suite_token: Optional[str] = None):
        self.app = app
        self.token = token
        self.suite_token = suite_token
        self.origins = set(origins if origins is not None else allowed_origins())
        self.mobile_token_env = mobile_token_env
        self.loopback_clients = set(loopback_clients if loopback_clients is not None else LOOPBACK_CLIENTS)

    def _mobile_token(self) -> str:
        return os.environ.get(self.mobile_token_env, "").strip()

    async def __call__(self, scope, receive, send):
        kind = scope.get("type")
        if kind not in ("http", "websocket"):
            return await self.app(scope, receive, send)

        headers = {}
        for k, v in scope.get("headers") or []:
            headers.setdefault(k.decode("latin-1").lower(), v.decode("latin-1"))
        path = scope.get("path", "")
        client = (scope.get("client") or ("", 0))[0] or ""
        origin = headers.get("origin")

        if client not in self.loopback_clients:
            # Another machine: the mobile route only, with the mobile token, never from a web page.
            mobile_token = self._mobile_token()
            supplied = headers.get(MOBILE_TOKEN_HEADER)
            auth = headers.get("authorization", "")
            if not supplied and auth.lower().startswith("bearer "):
                supplied = auth[7:].strip()
            if (kind == "http" and path == MOBILE_PATH and scope.get("method") == "POST"
                    and origin is None and mobile_token and _same(supplied, mobile_token)):
                return await self.app(scope, receive, send)
            return await self._deny(kind, send, 403, "Accès réseau refusé.")

        # Loopback: Host must be a loopback name (DNS rebinding), Origin one of the interface's or local Kaona Suite.
        if _hostname(headers.get("host", "")) not in LOOPBACK_HOSTNAMES:
            return await self._deny(kind, send, 403, "Hôte refusé.")
        if origin is not None and origin not in self.origins:
            if not (path.startswith("/api/suite") and _is_trusted_local_kaona_origin(origin, self.origins)):
                return await self._deny(kind, send, 403, "Origine refusée.")

        if kind == "http" and scope.get("method") == "OPTIONS" and "access-control-request-method" in headers:
            return await self.app(scope, receive, send)  # CORS preflight, answered by CORSMiddleware

        supplied = headers.get(TOKEN_HEADER)
        offered_ws = []
        if kind == "websocket":
            offered_ws = [p.strip() for p in headers.get("sec-websocket-protocol", "").split(",") if p.strip()]
            if not supplied:
                supplied = next((p[len(WS_TOKEN_PREFIX):] for p in offered_ws if p.startswith(WS_TOKEN_PREFIX)), None)
        ok = _same(supplied, self.token)
        if not ok and kind == "http" and path in SUITE_SCOPED_PATHS and self.suite_token:
            # Jeton limité des apps Kaona (X-Kaona-Token ou Authorization: Bearer).
            auth = headers.get("authorization", "")
            bearer = auth[7:].strip() if auth.lower().startswith("bearer ") else None
            ok = _same(supplied, self.suite_token) or _same(bearer, self.suite_token)
        if not ok and path == MOBILE_PATH:
            # A client on the same machine (Kaona Speech Mac) may use the mobile token instead.
            ok = _same(headers.get(MOBILE_TOKEN_HEADER), self._mobile_token())
        if not ok:
            return await self._deny(kind, send, 401, "Jeton manquant ou invalide.")

        if kind == "websocket" and offered_ws:
            async def send_ws(message):
                if (message.get("type") == "websocket.accept" and not message.get("subprotocol")
                        and WS_SUBPROTOCOL in offered_ws):
                    message = dict(message, subprotocol=WS_SUBPROTOCOL)
                return await send(message)
            return await self.app(scope, receive, send_ws)
        return await self.app(scope, receive, send)

    @staticmethod
    async def _deny(kind, send, status, detail):
        if kind == "websocket":
            # Closing before accept refuses the handshake (HTTP 403 from the server).
            await send({"type": "websocket.close", "code": 1008})
            return
        body = json.dumps({"detail": detail}).encode("utf-8")
        await send({
            "type": "http.response.start",
            "status": status,
            "headers": [(b"content-type", b"application/json"),
                        (b"content-length", str(len(body)).encode("ascii"))],
        })
        await send({"type": "http.response.body", "body": body})
