"""Kaona Clipboard's relay token for Kaona Flow (lot G2).

The clipboard relay (kaona-capture, relay-server/) only takes uploads from a vault an account has
linked. The account proves itself with a short token that kaona-api signs for the relay alone
(POST /v1/clipboard/token, kaona-api src/clipboard-token.js). In Kaona Flow the Kaona ID session
lives here, in the engine, so the engine asks for that token and hands it to the desktop app:

    POST /api/kaona-id/relay-token   (engine token, like every local route: engine/security.py)
      200 {"token": "kcr1.…", "expiresAt": "…", "expiresIn": 900}   a token for the relay
      200 {"token": null, "reason": "signed_out" | "strict_local"}  nothing to ask for
      503 {"detail": …}   kaona-api gave none (offline, refused, older server): the app waits

The Kaona ID session goes to kaona-api only (kaona_id.API, never an address from the settings) and
never leaves the engine: the desktop app gets the relay token, which the relay alone accepts.
A refusal here never closes the session; the sync does that on its own calls.
"""

from __future__ import annotations

import re
from typing import Any, Dict, Optional

import httpx

ROUTE = "/api/kaona-id/relay-token"
_TOKEN_RE = re.compile(r"^kcr1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$")
_MAX_TOKEN_CHARS = 1024


# A share waits for this token before it falls back to the local link: kaona-api gets 8 s, not the 20 s of
# the other Kaona ID calls (Electron gives the whole request 10 s, main.cjs).
RELAY_TOKEN_TIMEOUT_S = 8.0


class RelayTokenUnavailable(Exception):
    """kaona-api gave no token (network, refusal, malformed answer)."""


def fetch_relay_token(sync: Any) -> Dict[str, Any]:
    """The token kaona-api gives this account for the relay, or {"token": None, "reason": …}."""
    from engine.sync import kaona_id

    if sync._is_strict_local_only():
        return {"token": None, "reason": "strict_local"}
    session = sync._get("token")
    if not session:
        return {"token": None, "reason": "signed_out"}
    try:
        status, data = kaona_id._send("POST", "/v1/clipboard/token", None, session, timeout=RELAY_TOKEN_TIMEOUT_S)
    except httpx.HTTPError:
        raise RelayTokenUnavailable("Kaona ID injoignable : vérifie la connexion Internet.")
    if status != 200 or not isinstance(data, dict):
        raise RelayTokenUnavailable(f"Kaona ID n'a pas donné de jeton pour le relais ({status}).")
    token = data.get("token")
    if not isinstance(token, str) or len(token) > _MAX_TOKEN_CHARS or not _TOKEN_RE.match(token):
        raise RelayTokenUnavailable("Kaona ID a répondu sans jeton lisible pour le relais.")
    out: Dict[str, Any] = {"token": token}
    expires_at: Optional[str] = data.get("expiresAt") if isinstance(data.get("expiresAt"), str) else None
    if expires_at and len(expires_at) <= 40:
        out["expiresAt"] = expires_at
    if isinstance(data.get("expiresIn"), int):
        out["expiresIn"] = data["expiresIn"]
    return out


def install_clipboard_relay(app: Any, sync: Any) -> None:
    """Adds POST /api/kaona-id/relay-token to the engine (install_kaona_id calls it)."""
    import asyncio

    from fastapi import HTTPException

    @app.post(ROUTE)
    async def api_kaona_id_relay_token():
        try:
            return await asyncio.to_thread(fetch_relay_token, sync)
        except RelayTokenUnavailable as e:
            raise HTTPException(status_code=503, detail=str(e))
