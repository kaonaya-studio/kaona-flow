"""
Certificat TLS de la passerelle mobile (appairage v3).

Le PC génère une fois une clé ECDSA P-256 et un certificat auto-signé. Les apps iOS et Android
n'utilisent pas de chaîne de confiance : elles épinglent l'empreinte SHA-256 du certificat (DER),
reçue dans le QR Code d'appairage. Un attaquant sur le réseau ne peut donc ni lire ni modifier
le trafic sans être détecté.

Bibliothèque standard seulement : `cryptography` n'est pas dans les verrous Windows et macOS du
moteur (voir `update_signature.py`). La poignée de main TLS elle-même est faite par OpenSSL
(module `ssl`) ; ce fichier ne sert qu'à produire la clé et le certificat, une seule fois.

Arithmétique P-256 en Python pur : elle n'est pas à temps constant, mais elle ne tourne qu'au
moment de la génération (dérivation de la clé publique et signature du certificat, nonce
déterministe RFC 6979). Aucune opération secrète n'est répétée ensuite par ce code.
"""

from __future__ import annotations

import base64
import datetime as _dt
import hashlib
import hmac
import secrets
import ssl
from pathlib import Path
from typing import Optional, Tuple

from .storage.db import USER_VAULT_DIR, write_secure_file

TLS_DIR = USER_VAULT_DIR / "mobile-gateway-tls"
CERT_VALIDITY_DAYS = 3650

# --- Courbe P-256 (SEC 2, FIPS 186-4) ---------------------------------------------------------
_P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
_A = _P - 3
_B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
_N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
_GX = 0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296
_GY = 0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5


def _jac_double(p):
    x, y, z = p
    if y == 0 or z == 0:
        return (0, 1, 0)
    ysq = (y * y) % _P
    s = (4 * x * ysq) % _P
    m = (3 * x * x + _A * pow(z, 4, _P)) % _P
    nx = (m * m - 2 * s) % _P
    ny = (m * (s - nx) - 8 * ysq * ysq) % _P
    nz = (2 * y * z) % _P
    return (nx, ny, nz)


def _jac_add(p, q):
    if p[2] == 0:
        return q
    if q[2] == 0:
        return p
    x1, y1, z1 = p
    x2, y2, z2 = q
    z1z1 = (z1 * z1) % _P
    z2z2 = (z2 * z2) % _P
    u1 = (x1 * z2z2) % _P
    u2 = (x2 * z1z1) % _P
    s1 = (y1 * z2 * z2z2) % _P
    s2 = (y2 * z1 * z1z1) % _P
    if u1 == u2:
        if s1 != s2:
            return (0, 1, 0)
        return _jac_double(p)
    h = (u2 - u1) % _P
    r = (s2 - s1) % _P
    h2 = (h * h) % _P
    h3 = (h * h2) % _P
    u1h2 = (u1 * h2) % _P
    nx = (r * r - h3 - 2 * u1h2) % _P
    ny = (r * (u1h2 - nx) - s1 * h3) % _P
    nz = (h * z1 * z2) % _P
    return (nx, ny, nz)


def _to_affine(p) -> Tuple[int, int]:
    x, y, z = p
    if z == 0:
        raise ValueError("point à l'infini")
    zinv = pow(z, -1, _P)
    zinv2 = (zinv * zinv) % _P
    return (x * zinv2) % _P, (y * zinv2 * zinv) % _P


def _scalar_mult(k: int, point: Tuple[int, int]) -> Tuple[int, int]:
    result = (0, 1, 0)
    addend = (point[0], point[1], 1)
    while k:
        if k & 1:
            result = _jac_add(result, addend)
        addend = _jac_double(addend)
        k >>= 1
    return _to_affine(result)


def _on_curve(x: int, y: int) -> bool:
    return (y * y - (x * x * x + _A * x + _B)) % _P == 0


def _int_to_bytes(v: int, length: int = 32) -> bytes:
    return v.to_bytes(length, "big")


def _rfc6979_k(priv: int, digest: bytes) -> int:
    """Nonce déterministe (RFC 6979, section 3.2) pour SHA-256 et P-256."""
    qlen = 32
    x = _int_to_bytes(priv, qlen)
    h1 = _int_to_bytes(int.from_bytes(digest, "big") % _N, qlen)
    v = b"\x01" * 32
    k = b"\x00" * 32
    k = hmac.new(k, v + b"\x00" + x + h1, hashlib.sha256).digest()
    v = hmac.new(k, v, hashlib.sha256).digest()
    k = hmac.new(k, v + b"\x01" + x + h1, hashlib.sha256).digest()
    v = hmac.new(k, v, hashlib.sha256).digest()
    while True:
        v = hmac.new(k, v, hashlib.sha256).digest()
        cand = int.from_bytes(v, "big")
        if 1 <= cand < _N:
            return cand
        k = hmac.new(k, v + b"\x00", hashlib.sha256).digest()
        v = hmac.new(k, v, hashlib.sha256).digest()


def ecdsa_sign(priv: int, message: bytes) -> Tuple[int, int]:
    digest = hashlib.sha256(message).digest()
    e = int.from_bytes(digest, "big")
    while True:
        k = _rfc6979_k(priv, digest)
        rx, _ = _scalar_mult(k, (_GX, _GY))
        r = rx % _N
        if r == 0:
            digest = hashlib.sha256(digest).digest()
            continue
        s = (pow(k, -1, _N) * (e + r * priv)) % _N
        if s == 0:
            digest = hashlib.sha256(digest).digest()
            continue
        return r, s


def ecdsa_verify(pub: Tuple[int, int], message: bytes, r: int, s: int) -> bool:
    """Vérification (données publiques) : sert aux tests et au contrôle du certificat généré."""
    if not (1 <= r < _N and 1 <= s < _N) or not _on_curve(*pub):
        return False
    e = int.from_bytes(hashlib.sha256(message).digest(), "big")
    w = pow(s, -1, _N)
    u1 = (e * w) % _N
    u2 = (r * w) % _N
    p1 = _scalar_mult(u1, (_GX, _GY))
    p2 = _scalar_mult(u2, pub)
    pt = _jac_add((p1[0], p1[1], 1), (p2[0], p2[1], 1))
    if pt[2] == 0:
        return False
    x, _ = _to_affine(pt)
    return x % _N == r


# --- DER ------------------------------------------------------------------------------------


def _der_len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    out = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(out)]) + out


def _tlv(tag: int, value: bytes) -> bytes:
    return bytes([tag]) + _der_len(len(value)) + value


def _seq(*items: bytes) -> bytes:
    return _tlv(0x30, b"".join(items))


def _der_int(v: int) -> bytes:
    raw = v.to_bytes(max(1, (v.bit_length() + 7) // 8), "big")
    if raw[0] & 0x80:
        raw = b"\x00" + raw
    return _tlv(0x02, raw)


def _der_oid(dotted: str) -> bytes:
    parts = [int(p) for p in dotted.split(".")]
    body = bytes([40 * parts[0] + parts[1]])
    for p in parts[2:]:
        chunk = [p & 0x7F]
        p >>= 7
        while p:
            chunk.append(0x80 | (p & 0x7F))
            p >>= 7
        body += bytes(reversed(chunk))
    return _tlv(0x06, body)


def _der_utf8(s: str) -> bytes:
    return _tlv(0x0C, s.encode("utf-8"))


def _der_time(t: _dt.datetime) -> bytes:
    if t.year < 2050:
        return _tlv(0x17, t.strftime("%y%m%d%H%M%SZ").encode("ascii"))
    return _tlv(0x18, t.strftime("%Y%m%d%H%M%SZ").encode("ascii"))


def _der_bitstring(data: bytes) -> bytes:
    return _tlv(0x03, b"\x00" + data)


_OID_EC_PUBLIC_KEY = "1.2.840.10045.2.1"
_OID_P256 = "1.2.840.10045.3.1.7"
_OID_ECDSA_SHA256 = "1.2.840.10045.4.3.2"
_OID_CN = "2.5.4.3"
_OID_BASIC_CONSTRAINTS = "2.5.29.19"
_OID_EXT_KEY_USAGE = "2.5.29.37"
_OID_SERVER_AUTH = "1.3.6.1.5.5.7.3.1"


def _pem(label: str, der: bytes) -> bytes:
    b64 = base64.b64encode(der).decode("ascii")
    lines = [b64[i : i + 64] for i in range(0, len(b64), 64)]
    return (f"-----BEGIN {label}-----\n" + "\n".join(lines) + f"\n-----END {label}-----\n").encode("ascii")


def pem_to_der(pem: bytes) -> bytes:
    lines = [ln.strip() for ln in pem.decode("ascii").splitlines()]
    body = "".join(ln for ln in lines if ln and not ln.startswith("-----"))
    return base64.b64decode(body)


def generate_self_signed(common_name: str, now: Optional[_dt.datetime] = None) -> Tuple[bytes, bytes]:
    """Renvoie (certificat PEM, clé privée PEM SEC1) pour une nouvelle clé P-256."""
    priv = secrets.randbelow(_N - 1) + 1
    pub = _scalar_mult(priv, (_GX, _GY))
    pub_point = b"\x04" + _int_to_bytes(pub[0]) + _int_to_bytes(pub[1])

    now = (now or _dt.datetime.now(_dt.timezone.utc)).replace(microsecond=0)
    not_before = now - _dt.timedelta(days=1)
    not_after = now + _dt.timedelta(days=CERT_VALIDITY_DAYS)
    name = _seq(_tlv(0x31, _seq(_der_oid(_OID_CN), _der_utf8(common_name[:64]))))
    alg = _seq(_der_oid(_OID_ECDSA_SHA256))
    spki = _seq(_seq(_der_oid(_OID_EC_PUBLIC_KEY), _der_oid(_OID_P256)), _der_bitstring(pub_point))
    extensions = _seq(
        _seq(_der_oid(_OID_BASIC_CONSTRAINTS), _tlv(0x01, b"\xff"), _tlv(0x04, _seq())),
        _seq(_der_oid(_OID_EXT_KEY_USAGE), _tlv(0x04, _seq(_der_oid(_OID_SERVER_AUTH)))),
    )
    serial = int.from_bytes(secrets.token_bytes(16), "big") >> 1 or 1
    tbs = _seq(
        _tlv(0xA0, _der_int(2)),
        _der_int(serial),
        alg,
        name,
        _seq(_der_time(not_before), _der_time(not_after)),
        name,
        spki,
        _tlv(0xA3, extensions),
    )
    r, s = ecdsa_sign(priv, tbs)
    cert_der = _seq(tbs, alg, _der_bitstring(_seq(_der_int(r), _der_int(s))))
    key_der = _seq(
        _der_int(1),
        _tlv(0x04, _int_to_bytes(priv)),
        _tlv(0xA0, _der_oid(_OID_P256)),
        _tlv(0xA1, _der_bitstring(pub_point)),
    )
    return _pem("CERTIFICATE", cert_der), _pem("EC PRIVATE KEY", key_der)


def fingerprint_of_pem(cert_pem: bytes) -> str:
    """Empreinte épinglée par les apps : SHA-256 du certificat DER, en hexadécimal minuscule."""
    return hashlib.sha256(pem_to_der(cert_pem)).hexdigest()


def format_fingerprint_short(fp: str) -> str:
    """Forme lisible des 16 premiers caractères (à comparer à l'œil avec l'app)."""
    head = (fp or "").upper()[:16]
    return " ".join(head[i : i + 4] for i in range(0, len(head), 4))


class GatewayTlsIdentity:
    """Clé et certificat du PC, rangés dans le coffre de l'utilisateur (fichiers 0600)."""

    def __init__(self, directory: Optional[Path] = None) -> None:
        self.directory = Path(directory or TLS_DIR)
        self.cert_path = self.directory / "gateway-cert.pem"
        self.key_path = self.directory / "gateway-key.pem"
        self.fingerprint = ""

    def ensure(self, common_name: str = "Kaona Flow") -> str:
        """Charge le certificat existant, ou en crée un. Renvoie l'empreinte."""
        try:
            if self.cert_path.is_file() and self.key_path.is_file():
                cert_pem = self.cert_path.read_bytes()
                self._check_pair()
                self.fingerprint = fingerprint_of_pem(cert_pem)
                return self.fingerprint
        except Exception:
            pass
        return self.regenerate(common_name)

    def regenerate(self, common_name: str = "Kaona Flow") -> str:
        cert_pem, key_pem = generate_self_signed(f"{common_name} {secrets.token_hex(3)}")
        self.directory.mkdir(parents=True, exist_ok=True)
        write_secure_file(self.key_path, key_pem)
        write_secure_file(self.cert_path, cert_pem)
        self.fingerprint = fingerprint_of_pem(cert_pem)
        return self.fingerprint

    def _check_pair(self) -> None:
        # load_cert_chain refuse une clé qui ne correspond pas au certificat.
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(str(self.cert_path), str(self.key_path))

    def server_context(self) -> ssl.SSLContext:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_cert_chain(str(self.cert_path), str(self.key_path))
        return ctx


__all__ = [
    "GatewayTlsIdentity",
    "generate_self_signed",
    "fingerprint_of_pem",
    "format_fingerprint_short",
    "pem_to_der",
    "ecdsa_sign",
    "ecdsa_verify",
]
