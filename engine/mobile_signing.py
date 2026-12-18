"""
Signature des requêtes de la passerelle mobile.

Le secret d'appairage ne circule plus sur le réseau. Chaque requête porte :

    X-Kaona-Timestamp  secondes Unix (entier, en texte)
    X-Kaona-Nonce      16 à 64 caractères [A-Za-z0-9_-], jamais réutilisé
    X-Kaona-Signature  hex( HMAC-SHA256( secret, chaîne canonique ) )

Chaîne canonique (lignes séparées par « \n », encodée en UTF-8) :

    KAONA-HMAC-V1
    MÉTHODE en majuscules
    chemin exact de la route, suivi de « ?requête » s'il y en a une
    horodatage
    nonce
    hex( SHA-256( octets exacts du corps ) )   (corps vide : SHA-256 de rien)

Limite de la v1 : elle empêche de voler le secret en écoutant le réseau et de rejouer une
requête, mais le contenu circule en clair (HTTP). Elle n'est plus acceptée que sur l'ancien port,
si l'utilisateur l'a réactivée (« anciens appareils »).

Appairage v3 : TLS épinglé + un secret par appareil, schéma KAONA-HMAC-V2.

    X-Kaona-Device     identifiant de l'appareil (32 caractères hexadécimaux), reçu à l'inscription
    X-Kaona-Timestamp, X-Kaona-Nonce, X-Kaona-Signature : comme en v1

    Chaîne canonique :
        KAONA-HMAC-V2
        identifiant de l'appareil
        MÉTHODE
        chemin (+ « ?requête »)
        horodatage
        nonce
        hex( SHA-256( corps ) )

Réponses signées (v1 et v2) : en-tête X-Kaona-Response-Signature =
hex( HMAC-SHA256( secret, chaîne ) ) avec, lignes séparées par « \n » :

    v2 : KAONA-HMAC-V2-RESP, identifiant de l'appareil, nonce de la requête, statut HTTP, hex(SHA-256(corps))
    v1 : KAONA-HMAC-V1-RESP, nonce de la requête, statut HTTP, hex(SHA-256(corps))

Le nonce de la requête lie la réponse à sa requête. Les apps refusent toute réponse 2xx dont la
signature manque ou est fausse, avant d'utiliser le texte qu'elle contient.
"""

from __future__ import annotations

import hashlib
import hmac
import re
import threading
import time
from typing import Callable, Dict, Mapping, Optional, Tuple

from .shared.ascii_int import parse_ascii_uint

SIG_VERSION = "KAONA-HMAC-V1"
SIG_VERSION_V2 = "KAONA-HMAC-V2"
RESP_VERSION_V1 = "KAONA-HMAC-V1-RESP"
RESP_VERSION_V2 = "KAONA-HMAC-V2-RESP"
HEADER_DEVICE = "x-kaona-device"
HEADER_RESP_SIG = "x-kaona-response-signature"
MAX_CLOCK_SKEW_S = 300
NONCE_TTL_S = 2 * MAX_CLOCK_SKEW_S + 60
MAX_TRACKED_NONCES = 50_000

HEADER_TS = "x-kaona-timestamp"
HEADER_NONCE = "x-kaona-nonce"
HEADER_SIG = "x-kaona-signature"

_NONCE_RE = re.compile(r"^[A-Za-z0-9_-]{16,64}$")
_SIG_RE = re.compile(r"^[0-9a-f]{64}$")
DEVICE_ID_RE = re.compile(r"^[0-9a-f]{32}$")


def canonical_bytes(method: str, path: str, ts: str, nonce: str, body: bytes) -> bytes:
    return "\n".join(
        [SIG_VERSION, method.upper(), path, ts, nonce, hashlib.sha256(body or b"").hexdigest()]
    ).encode("utf-8")


def sign(secret: str, method: str, path: str, ts: str, nonce: str, body: bytes) -> str:
    return hmac.new(
        secret.encode("utf-8"), canonical_bytes(method, path, ts, nonce, body), hashlib.sha256
    ).hexdigest()


def canonical_bytes_v2(device_id: str, method: str, path: str, ts: str, nonce: str, body: bytes) -> bytes:
    return "\n".join(
        [SIG_VERSION_V2, device_id, method.upper(), path, ts, nonce, hashlib.sha256(body or b"").hexdigest()]
    ).encode("utf-8")


def sign_v2(secret: str, device_id: str, method: str, path: str, ts: str, nonce: str, body: bytes) -> str:
    return hmac.new(
        secret.encode("utf-8"), canonical_bytes_v2(device_id, method, path, ts, nonce, body), hashlib.sha256
    ).hexdigest()


def sign_response(secret: str, nonce: str, status: int, body: bytes, device_id: Optional[str] = None) -> str:
    """Signature d'une réponse : v2 si `device_id` est donné, sinon v1."""
    parts = [RESP_VERSION_V2, device_id] if device_id else [RESP_VERSION_V1]
    parts += [nonce, str(int(status)), hashlib.sha256(body or b"").hexdigest()]
    return hmac.new(secret.encode("utf-8"), "\n".join(parts).encode("utf-8"), hashlib.sha256).hexdigest()


class RequestVerifier:
    """Vérifie horodatage, signature puis nonce (dans cet ordre : seules les requêtes
    correctement signées peuvent remplir le cache de nonces)."""

    def __init__(self, secret_getter: Callable[[], str], clock: Callable[[], float] = time.time) -> None:
        self._secret_getter = secret_getter
        self._clock = clock
        self._lock = threading.Lock()
        self._seen: Dict[str, float] = {}

    def reset(self) -> None:
        with self._lock:
            self._seen.clear()

    def precheck(self, headers: Mapping[str, str]) -> Tuple[bool, str]:
        """Contrôles bon marché, faits avant de lire le corps de la requête."""
        ts = (headers.get(HEADER_TS) or "").strip()
        nonce = (headers.get(HEADER_NONCE) or "").strip()
        sig = (headers.get(HEADER_SIG) or "").strip().lower()
        if not ts or not nonce or not sig:
            return False, "unsigned"
        # Chiffres ASCII seulement (« ² » passait isdigit() puis faisait planter int()).
        ts_value = parse_ascii_uint(ts)
        if ts_value is None or not _NONCE_RE.match(nonce) or not _SIG_RE.match(sig):
            return False, "bad_signature"
        if abs(self._clock() - ts_value) > MAX_CLOCK_SKEW_S:
            return False, "clock_skew"
        return True, "ok"

    def verify(
        self, method: str, path: str, headers: Mapping[str, str], body: bytes
    ) -> Tuple[bool, str]:
        ok, reason = self.precheck(headers)
        if not ok:
            return False, reason
        ts = (headers.get(HEADER_TS) or "").strip()
        nonce = (headers.get(HEADER_NONCE) or "").strip()
        sig = (headers.get(HEADER_SIG) or "").strip().lower()
        now = self._clock()
        secret = self._secret_getter() or ""
        if not secret:
            return False, "bad_signature"
        expected = sign(secret, method, path, ts, nonce, body)
        if not hmac.compare_digest(expected, sig):
            return False, "bad_signature"
        return self._remember_nonce(nonce, now)

    def _remember_nonce(self, nonce: str, now: float) -> Tuple[bool, str]:
        with self._lock:
            if len(self._seen) > MAX_TRACKED_NONCES // 2:
                self._seen = {n: exp for n, exp in self._seen.items() if exp > now}
            if nonce in self._seen and self._seen[nonce] > now:
                return False, "replay"
            if len(self._seen) >= MAX_TRACKED_NONCES:
                return False, "busy"
            self._seen[nonce] = now + NONCE_TTL_S
        return True, "ok"


class DeviceRequestVerifier(RequestVerifier):
    """
    Vérifie une requête KAONA-HMAC-V2 : l'appareil doit être inscrit et non révoqué.
    `secret_for_device(device_id)` renvoie son secret, ou None.
    """

    def __init__(self, secret_for_device: Callable[[str], Optional[str]], clock: Callable[[], float] = time.time) -> None:
        super().__init__(lambda: "", clock)
        self._secret_for_device = secret_for_device

    def precheck(self, headers: Mapping[str, str]) -> Tuple[bool, str]:
        ok, reason = super().precheck(headers)
        if not ok:
            return ok, reason
        device_id = (headers.get(HEADER_DEVICE) or "").strip().lower()
        if not device_id:
            return False, "unsigned"
        if not DEVICE_ID_RE.match(device_id) or not self._secret_for_device(device_id):
            return False, "unknown_device"
        return True, "ok"

    def verify(
        self, method: str, path: str, headers: Mapping[str, str], body: bytes
    ) -> Tuple[bool, str]:
        ok, reason = self.precheck(headers)
        if not ok:
            return False, reason
        device_id = (headers.get(HEADER_DEVICE) or "").strip().lower()
        ts = (headers.get(HEADER_TS) or "").strip()
        nonce = (headers.get(HEADER_NONCE) or "").strip()
        sig = (headers.get(HEADER_SIG) or "").strip().lower()
        secret = self._secret_for_device(device_id) or ""
        if not secret:
            return False, "unknown_device"
        expected = sign_v2(secret, device_id, method, path, ts, nonce, body)
        if not hmac.compare_digest(expected, sig):
            return False, "bad_signature"
        return self._remember_nonce(f"{device_id}:{nonce}", self._clock())


def legacy_secret_presented(headers: Mapping[str, str], secret: str) -> bool:
    """Vrai si un ancien client envoie le secret actuel en clair (en-tête d'avant la signature)."""
    if not secret:
        return False
    cands = [(headers.get("x-kaona-mobile-token") or "").strip()]
    auth = (headers.get("authorization") or "").strip()
    if auth.lower().startswith("bearer "):
        cands.append(auth[7:].strip())
    return any(c and hmac.compare_digest(c.encode("utf-8"), secret.encode("utf-8")) for c in cands)


def request_path(scope: Mapping[str, object]) -> str:
    path = str(scope.get("path") or "")
    qs = scope.get("query_string") or b""
    if isinstance(qs, bytes) and qs:
        return f"{path}?{qs.decode('latin-1')}"
    return path


def headers_from_scope(scope: Mapping[str, object]) -> Dict[str, str]:
    out: Dict[str, str] = {}
    for k, v in scope.get("headers") or []:  # type: ignore[union-attr]
        out[k.decode("latin-1").lower()] = v.decode("latin-1")
    return out


__all__ = [
    "SIG_VERSION",
    "SIG_VERSION_V2",
    "DeviceRequestVerifier",
    "canonical_bytes_v2",
    "sign_v2",
    "sign_response",
    "MAX_CLOCK_SKEW_S",
    "RequestVerifier",
    "canonical_bytes",
    "sign",
    "legacy_secret_presented",
    "request_path",
    "headers_from_scope",
]
