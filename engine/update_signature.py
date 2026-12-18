"""Ed25519 signature of Kaona Flow updates (suite key).

Why: the manifest (version, URL, SHA-256) comes from kaona-api. Whoever controls that server
could point every Kaona Flow at a file of their choice with its matching SHA-256. A signature
made offline, with a private key that never sits on a server, closes that gap.

Format, the same for the whole Kaona Electron suite:
  <installer URL>.sig, next to the installer in kaona-api: one line of 128 lowercase hex
  chars, the Ed25519 signature (64 bytes) of the UTF-8 text
      kaona-flow-update:v2:version:<x.y.z>:sha256:<sha-256 hex of the installer>
  The app id stops a package signed for another Kaona app (same suite key) from passing as a
  Flow update; the version stops an older signed installer from being replayed as a new one.

A missing, malformed or wrong signature refuses the update: there is no fallback.

v3, the same key and the same .sig content (128 hex chars), published
at <installer URL>.v3.sig next to the v2 one, signs
      kaona-flow-update:v3:platform:<platform>:version:<x.y.z>:sha256:<sha-256 hex>
with <platform> one of UPDATE_PLATFORMS: an installer signed for another OS or architecture no
longer passes. During the transition, clients accept v2 and v3 (verify_update_signatures):
  - <url>.v3.sig present: it must be a valid v3 for the client's own platform, else refused
    (no fallback to v2 then);
  - <url>.v3.sig absent (404): v2 at <url>.sig, as long as MIN_SIGNATURE_VERSION is 2.
Until MIN_SIGNATURE_VERSION is 3, a server that hides the .v3.sig still gets the v2 accepted: the
platform binding only holds from then on. The already published clients read <url>.sig only.

Standard library only: an installation helper run as root under the system python3 reuses it.

The engine has no Ed25519 library on Windows and macOS (cryptography is only in the Linux lock
file), so verification is done here in pure Python, following RFC 8032 section 5.1.7. Only
verification: it handles public data (key, message, signature), so it needs no constant-time
code. Checked against the RFC 8032 test vectors and against signatures made by Node.js
(engine/tests/test_update_signature.py). Signing happens on the maintainer's build machine with
apps/desktop/scripts/sign-update.mjs.
"""

from __future__ import annotations

import hashlib
import re
from typing import Optional
from urllib.parse import urlparse

# Raw 32-byte Ed25519 public key of the Kaona Electron suite.
UPDATE_PUBLIC_KEY_HEX = "c8a7c653db685cc726c96f31fe07babe3f18496cc2bc57d001874bc354f5389a"

SIGNED_MESSAGE_PREFIX = "kaona-flow-update:v2"
SIGNED_MESSAGE_PREFIX_V3 = "kaona-flow-update:v3"
# Platforms a v3 signature can name (the keys of kaona-api's manifest).
UPDATE_PLATFORMS = ("windows-x86_64", "darwin-aarch64", "linux-x86_64", "linux-aarch64")
# Oldest signature format still accepted: 2 during the transition, 3 to require the platform binding.
MIN_SIGNATURE_VERSION = 2

# Installers and their .sig are only ever downloaded from here.
UPDATE_DOWNLOAD_PATH_PREFIX = "/v1/updates/speech/files/"
MAX_SIGNATURE_BYTES = 4096

_VERSION_RE = re.compile(r"^\d{1,6}\.\d{1,6}\.\d{1,6}$")
_SHA256_RE = re.compile(r"^[a-f0-9]{64}$")
_SIG_RE = re.compile(r"^[a-f0-9]{128}$")
_KEY_RE = re.compile(r"^[a-f0-9]{64}$")
_NAME_RE = re.compile(r"^[A-Za-z0-9._%-]+$")

# --- Ed25519 verification (RFC 8032) -----------------------------------------------------

_P = 2**255 - 19
_L = 2**252 + 27742317777372353535851937790883648493
_D = (-121665 * pow(121666, _P - 2, _P)) % _P
_SQRT_M1 = pow(2, (_P - 1) // 4, _P)


def _edwards_add(p1, p2):
    # Extended coordinates (X, Y, Z, T), x = X/Z, y = Y/Z, x*y = T/Z.
    x1, y1, z1, t1 = p1
    x2, y2, z2, t2 = p2
    a = (y1 - x1) * (y2 - x2) % _P
    b = (y1 + x1) * (y2 + x2) % _P
    c = 2 * t1 * t2 * _D % _P
    d = 2 * z1 * z2 % _P
    e, f, g, h = b - a, d - c, d + c, b + a
    return (e * f % _P, g * h % _P, f * g % _P, e * h % _P)


def _scalar_mult(s: int, point):
    q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            q = _edwards_add(q, point)
        point = _edwards_add(point, point)
        s >>= 1
    return q


def _point_equal(p1, p2) -> bool:
    x1, y1, z1, _ = p1
    x2, y2, z2, _ = p2
    return (x1 * z2 - x2 * z1) % _P == 0 and (y1 * z2 - y2 * z1) % _P == 0


def _recover_x(y: int, sign: int) -> Optional[int]:
    if y >= _P:
        return None
    x2 = (y * y - 1) * pow(_D * y * y + 1, _P - 2, _P)
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P != 0:
        x = x * _SQRT_M1 % _P
    if (x * x - x2) % _P != 0:
        return None
    if (x & 1) != sign:
        x = _P - x
    return x


def _point_decompress(s: bytes):
    if len(s) != 32:
        return None
    y = int.from_bytes(s, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    x = _recover_x(y, sign)
    if x is None:
        return None
    return (x, y, 1, x * y % _P)


_G_Y = 4 * pow(5, _P - 2, _P) % _P
_G = (_recover_x(_G_Y, 0), _G_Y, 1, _recover_x(_G_Y, 0) * _G_Y % _P)


def ed25519_verify(public_key: bytes, message: bytes, signature: bytes) -> bool:
    """RFC 8032 5.1.7: True only if signature is a valid Ed25519 signature of message."""
    if len(public_key) != 32 or len(signature) != 64:
        return False
    a = _point_decompress(public_key)
    if a is None:
        return False
    r_bytes = signature[:32]
    r = _point_decompress(r_bytes)
    if r is None:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _L:
        return False
    h = int.from_bytes(hashlib.sha512(r_bytes + public_key + message).digest(), "little") % _L
    sb = _scalar_mult(s, _G)
    ha = _scalar_mult(h, a)
    return _point_equal(sb, _edwards_add(r, ha))


# --- Kaona Flow update format -------------------------------------------------------------


def signed_message(version: str, sha256_hex: str) -> bytes:
    v = str(version or "")
    sha = str(sha256_hex or "").lower()
    if not _VERSION_RE.match(v):
        raise ValueError(f"invalid release version: {v!r}")
    if not _SHA256_RE.match(sha):
        raise ValueError("invalid sha256")
    return f"{SIGNED_MESSAGE_PREFIX}:version:{v}:sha256:{sha}".encode("utf-8")


def parse_signature_text(text: str) -> Optional[str]:
    """Content of a .sig file: 128 hex chars (surrounding whitespace allowed)."""
    clean = str(text or "").strip().lower()
    return clean if _SIG_RE.match(clean) else None


def verify_update_signature(
    version: str, sha256_hex: str, signature_text: str, public_key_hex: str = UPDATE_PUBLIC_KEY_HEX
) -> bool:
    """True only for a valid signature of exactly this version and this SHA-256."""
    try:
        key = str(public_key_hex or "").strip().lower()
        sig = parse_signature_text(signature_text)
        if not _KEY_RE.match(key) or not sig:
            return False
        return ed25519_verify(bytes.fromhex(key), signed_message(version, sha256_hex), bytes.fromhex(sig))
    except Exception:
        return False


def signed_message_v3(platform: str, version: str, sha256_hex: str) -> bytes:
    """kaona-flow-update:v3:platform:<platform>:version:<x.y.z>:sha256:<hex>."""
    plat = str(platform or "")
    if plat not in UPDATE_PLATFORMS:
        raise ValueError(f"invalid platform: {plat!r}")
    v2 = signed_message(version, sha256_hex).decode("utf-8")  # validates version and sha256
    return f"{SIGNED_MESSAGE_PREFIX_V3}:platform:{plat}{v2[len(SIGNED_MESSAGE_PREFIX):]}".encode("utf-8")


def verify_update_signature_v3(
    platform: str, version: str, sha256_hex: str, signature_text: str, public_key_hex: str = UPDATE_PUBLIC_KEY_HEX
) -> bool:
    """True only for a valid v3 signature of exactly this platform, version and SHA-256."""
    try:
        key = str(public_key_hex or "").strip().lower()
        sig = parse_signature_text(signature_text)
        if not _KEY_RE.match(key) or not sig:
            return False
        return ed25519_verify(bytes.fromhex(key), signed_message_v3(platform, version, sha256_hex), bytes.fromhex(sig))
    except Exception:
        return False


def verify_update_signatures(
    platform: str,
    version: str,
    sha256_hex: str,
    v3_text: Optional[str],
    v2_text: Optional[str],
    public_key_hex: Optional[str] = None,
    min_version: Optional[int] = None,
) -> int:
    """Transition rule between v2 and v3. Returns the format that passed (3 or 2), 0 when refused.

    v3_text / v2_text: content of <url>.v3.sig / <url>.sig, None when the file is absent.
    A v3 that is present must be valid for this platform: no fallback to v2 then. v2 only counts
    when no v3 is published and min_version (MIN_SIGNATURE_VERSION by default) is still 2.
    """
    key = UPDATE_PUBLIC_KEY_HEX if public_key_hex is None else public_key_hex
    floor = MIN_SIGNATURE_VERSION if min_version is None else int(min_version)
    if v3_text is not None:
        return 3 if verify_update_signature_v3(platform, version, sha256_hex, v3_text, key) else 0
    if floor <= 2 and v2_text is not None and verify_update_signature(version, sha256_hex, v2_text, key):
        return 2
    return 0


def is_trusted_download_url(url: str, host: str = "") -> bool:
    """True only for https://<host>/v1/updates/speech/files/<name>; False when no host is given."""
    try:
        p = urlparse(str(url or ""))
        port = p.port  # raises ValueError on a malformed port
    except Exception:
        return False
    host = (host or "").lower()
    if not host or p.scheme != "https" or (p.hostname or "").lower() != host:
        return False
    if port not in (None, 443) or p.username or p.password:
        return False
    if not p.path.startswith(UPDATE_DOWNLOAD_PATH_PREFIX):
        return False
    name = p.path[len(UPDATE_DOWNLOAD_PATH_PREFIX):]
    return bool(_NAME_RE.match(name)) and ".." not in name and not re.search(r"%2f|%5c", name, re.I)


def signature_url_for(installer_url: str) -> str:
    """Where the signature of an installer is published: same URL, ".sig" appended to the path."""
    p = urlparse(installer_url)
    return p._replace(path=p.path + ".sig", query="", fragment="").geturl()


def signature_v3_url_for(installer_url: str) -> str:
    """Where the v3 signature is published: same URL, ".v3.sig" appended (kaona-api serves any
    name ending in .sig as text, uncached, and never lists it as an installer)."""
    p = urlparse(installer_url)
    return p._replace(path=p.path + ".v3.sig", query="", fragment="").geturl()
