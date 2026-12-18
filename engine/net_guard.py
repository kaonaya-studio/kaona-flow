"""Point de passage unique du mode « 100 % Local Strict ».

Quand le mode strict est actif, toute connexion sortante vers une adresse non locale est
refusée au niveau socket (getaddrinfo + connect). Cela couvre d'un coup httpx, aiohttp,
websockets, edge-tts, urllib… sans dépendre de chaque appelant.

Adresses autorisées : boucle locale, réseaux privés RFC 1918, lien-local, VPN maillé
(100.64.0.0/10), ULA IPv6. Le reste lève `StrictLocalBlocked` (sous-classe d'OSError, donc
traité comme une simple erreur réseau par les bibliothèques).
"""

import ipaddress
import socket
import threading
from typing import Any

_lock = threading.Lock()
_strict = False
_installed = False
_orig_getaddrinfo = socket.getaddrinfo
_orig_connect = socket.socket.connect
_orig_connect_ex = socket.socket.connect_ex

_TAILSCALE = ipaddress.ip_network("100.64.0.0/10")


class StrictLocalBlocked(ConnectionRefusedError):
    pass


def is_local_address(host: str) -> bool:
    try:
        ip = ipaddress.ip_address(str(host).split("%", 1)[0])
    except ValueError:
        return False
    if getattr(ip, "ipv4_mapped", None):
        ip = ip.ipv4_mapped
    if ip.is_loopback or ip.is_link_local or ip.is_unspecified:
        return True
    if ip.version == 4 and (ip in _TAILSCALE or ip.is_private):
        return True
    if ip.version == 6 and ip in ipaddress.ip_network("fc00::/7"):
        return True
    return False


def is_strict() -> bool:
    return _strict


def set_strict(enabled: bool) -> None:
    global _strict
    _strict = bool(enabled)
    if _strict:
        install()


def _check(host: Any) -> None:
    if _strict and host is not None and not is_local_address(str(host)):
        raise StrictLocalBlocked(f"Mode 100 % Local Strict : connexion vers {host} refusée.")


def _guarded_getaddrinfo(host, *args, **kwargs):
    res = _orig_getaddrinfo(host, *args, **kwargs)
    if not _strict or host is None:
        return res
    if str(host).lower() in ("localhost", "localhost.localdomain"):
        return res
    kept = [r for r in res if is_local_address(r[4][0])]
    if not kept:
        raise StrictLocalBlocked(f"Mode 100 % Local Strict : résolution de {host} refusée.")
    return kept


def _addr_host(address: Any):
    if isinstance(address, tuple) and address:
        return address[0]
    return None  # sockets Unix, etc.


def _guarded_connect(self, address):
    if self.family in (socket.AF_INET, socket.AF_INET6):
        _check(_addr_host(address))
    return _orig_connect(self, address)


def _guarded_connect_ex(self, address):
    if self.family in (socket.AF_INET, socket.AF_INET6):
        _check(_addr_host(address))
    return _orig_connect_ex(self, address)


def install() -> None:
    global _installed
    with _lock:
        if _installed:
            return
        socket.getaddrinfo = _guarded_getaddrinfo
        socket.socket.connect = _guarded_connect
        socket.socket.connect_ex = _guarded_connect_ex
        _installed = True
