"""Addresses of the online services (account, updates, bug reports, share relay).

The repository holds no address: each one comes from the build. A build reads them from
`services.local.json` next to this file (ignored by git, copied into the installed engine by the
packaging scripts); an engine started from a git checkout also reads the environment variables below.
An installed engine never reads the environment, so a program of the user's account cannot redirect
updates or the account session.

    api    KAONA_API         account and update server (origin, https)
    relay  KAONA_RELAY_URL   share relay and release manifest (origin, https)
    site   KAONA_SITE_URL    public site that hosts the sign-in approval page (origin, https)

A missing or invalid address is an empty string: the feature that needs it reports "service not
configured" and every trust check built on it refuses.
"""

import json
import os
from pathlib import Path
from typing import Dict, Optional
from urllib.parse import urlparse

_ENV_NAMES = {"api": "KAONA_API", "relay": "KAONA_RELAY_URL", "site": "KAONA_SITE_URL"}
_FILE = Path(__file__).resolve().with_name("services.local.json")
_DEV_CHECKOUT = (Path(__file__).resolve().parents[1] / ".git").exists()
_override: Optional[Dict[str, str]] = None


def _origin(value: object) -> str:
    """`https://host` for an https origin with no path, user, query or port other than 443; else ""."""
    try:
        p = urlparse(str(value or "").strip())
        port = p.port
    except ValueError:
        return ""
    if p.scheme != "https" or not p.hostname or p.username or p.password or port not in (None, 443):
        return ""
    if p.path not in ("", "/") or p.query or p.fragment:
        return ""
    return f"https://{p.hostname.lower()}"


def configure(values: Optional[Dict[str, str]]) -> None:
    """Replaces the addresses (tests). None goes back to the build's own."""
    global _override
    _override = None if values is None else {k: _origin(values.get(k)) for k in _ENV_NAMES}


def _read() -> Dict[str, str]:
    if _override is not None:
        return _override
    stored: Dict[str, object] = {}
    try:
        data = json.loads(_FILE.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            stored = data
    except (OSError, ValueError):
        pass
    out: Dict[str, str] = {}
    for key, env in _ENV_NAMES.items():
        raw = (os.environ.get(env) if _DEV_CHECKOUT else None) or stored.get(key)
        out[key] = _origin(raw)
    return out


def api_base() -> str:
    return _read()["api"]


def relay_base() -> str:
    return _read()["relay"]


def site_host() -> str:
    """Host of the public site (no scheme), or ""."""
    return urlparse(_read()["site"]).hostname or ""


def api_host() -> str:
    """The only host an installer may be downloaded from, or "" (nothing is trusted)."""
    return urlparse(_read()["api"]).hostname or ""
