"""
Kaona Speech — OTA Updater (update server, release manifest + GitHub Releases)

Besides the SHA-256 of the manifest, every installer must
carry an Ed25519 signature made offline with the Kaona suite key (engine/update_signature.py), so a
compromised manifest server can no longer serve an update of its choice.

Features:
  - Queries the release manifest of the configured relay (engine/services_config.py)
    (`KAONA_UPDATE_URL` override in a development checkout only; GitHub Releases fallback).
  - Real semantic version comparison (`1.0.0` vs `1.1.0`, etc.).
  - Streaming background download to `%LOCALAPPDATA%\\KaonaSpeech\\updates\\` with progress events.
  - Mandatory verification BEFORE any execution, in this order:
      1. Version strictly newer than the running one (no downgrade).
      2. Installer and `.sig` only from https://<update server>/v1/updates/speech/files/,
         redirects refused.
      3. SHA-256 / SHA-512 digest match against the manifest.
      4. Ed25519 signature: `<url>.v3.sig` of `kaona-flow-update:v3:platform:<this platform>:version:
         <x.y.z>:sha256:<computed sha-256>` when published (then mandatory), else `<url>.sig` of
         `kaona-flow-update:v2:version:<x.y.z>:sha256:<computed sha-256>` while
         MIN_SIGNATURE_VERSION is 2 (update_signature.py).
      5. OS code-signature report (`Get-AuthenticodeSignature` on Windows, `codesign --verify` on macOS).
     Any failure deletes the download before anything runs.
"""

from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, Optional, Tuple

from engine import services_config
from engine.store import STORE_UPDATES_NOTE, is_windows_store

import httpx

from .shared.ascii_int import parse_ascii_uint
from .storage.db import USER_VAULT_DIR
from .update_signature import (
    MAX_SIGNATURE_BYTES,
    MIN_SIGNATURE_VERSION,
    is_trusted_download_url,
    parse_signature_text,
    signature_url_for,
    signature_v3_url_for,
    verify_update_signature,
    verify_update_signature_v3,
)

# Les variables KAONA_UPDATE_URL et KAONA_API ne sont lues qu'en développement
# (moteur lancé depuis le dépôt git). Dans une version installée, un programme qui les définit
# dans l'environnement de l'utilisateur ne peut plus détourner les mises à jour.
_DEV_CHECKOUT = (Path(__file__).resolve().parents[1] / ".git").exists()


def _dev_env(name: str, default: str) -> str:
    return (os.environ.get(name) or default) if _DEV_CHECKOUT else default


# An address that is not configured stays empty: the matching channel is skipped.
PRIMARY_MANIFEST_URL = _dev_env(
    "KAONA_UPDATE_URL",
    (services_config.relay_base() + "/api/kaona-os/releases/kaona-speech") if services_config.relay_base() else "",
)
KAONA_API_UPDATES_URL = (services_config.api_base() + "/v1/updates/speech/check") if services_config.api_base() else ""
UPDATES_DIR = USER_VAULT_DIR / "updates"
UPDATES_DIR.mkdir(parents=True, exist_ok=True)
if os.name == "posix":
    try:
        os.chmod(UPDATES_DIR, 0o700)
    except OSError:
        pass

# On Linux the .deb is never handed to "pkexec dpkg -i" from this folder,
# which belongs to the user's account (a program of the account could swap it after our checks).
# pkexec starts this root helper, shipped by the .deb, which copies the file into a root-only
# folder and checks SHA-256, Ed25519 signature, package name, version and architecture again on
# that copy before dpkg reads it (installer/linux/install-update.py).
LINUX_INSTALL_HELPER = "/usr/lib/kaona-speech/install-update"

def is_safe_update_url(url: str) -> bool:
    """Installers come from kaona-api only: no other host, no GitHub."""
    return is_trusted_download_url(url, services_config.api_host())


def parse_semver(ver: str) -> Tuple[int, int, int, str]:
    clean = re.sub(r"^[vV]", "", (ver or "0.0.0").strip())
    main_part, _, pre = clean.partition("-")
    # Chiffres ASCII seulement (une version « 2.６.0 » ou « 2.²» ne casse rien).
    nums = [parse_ascii_uint(p) or 0 for p in main_part.split(".")[:3]]
    while len(nums) < 3:
        nums.append(0)
    return (nums[0], nums[1], nums[2], pre)


def is_newer_version(current_ver: str, candidate_ver: str) -> bool:
    cur = parse_semver(current_ver)
    cand = parse_semver(candidate_ver)
    if cand[:3] != cur[:3]:
        return cand[:3] > cur[:3]
    # Release without pre-release tag is newer than a pre-release of the same version
    if cur[3] and not cand[3]:
        return True
    return False


def verify_file_digest(file_path: Path, expected_sha256: Optional[str] = None, expected_sha512: Optional[str] = None) -> Tuple[bool, str]:
    if not file_path.exists():
        return False, "Fichier d'installation introuvable."
    h256 = hashlib.sha256()
    h512 = hashlib.sha512()
    with open(file_path, "rb") as f:
        while True:
            chunk = f.read(1024 * 256)
            if not chunk:
                break
            h256.update(chunk)
            h512.update(chunk)

    got256 = h256.hexdigest().lower()
    got512 = h512.hexdigest().lower()

    if expected_sha256:
        exp256 = expected_sha256.strip().lower()
        # Handle base64 sha256 if provided
        if len(exp256) != 64:
            import base64
            try:
                exp256 = base64.b64decode(expected_sha256.strip()).hex().lower()
            except Exception:
                pass
        if got256 != exp256:
            return False, f"Empreinte SHA-256 invalide (attendu {exp256[:12]}…, reçu {got256[:12]}…)."

    if expected_sha512:
        exp512 = expected_sha512.strip().lower()
        if len(exp512) != 128:
            import base64
            try:
                exp512 = base64.b64decode(expected_sha512.strip()).hex().lower()
            except Exception:
                pass
        if got512 != exp512:
            return False, "Empreinte SHA-512 du manifeste signé invalide."

    if not expected_sha256 and not expected_sha512:
        return False, "Le manifeste distant ne fournit aucune empreinte cryptographique SHA-256/SHA-512."

    return True, got256


# WinVerifyTrust result codes -> the status names Get-AuthenticodeSignature used to give.
_WVT_STATUS = {
    0: "Valid",
    0x800B0100: "NotSigned",  # TRUST_E_NOSIGNATURE
    0x800B0101: "Expired",  # CERT_E_EXPIRED
    0x800B0109: "UnknownError",  # CERT_E_UNTRUSTEDROOT
    0x80096010: "HashMismatch",  # TRUST_E_BAD_DIGEST
    0x800B0111: "NotTrusted",  # TRUST_E_EXPLICIT_DISTRUST
    0x800B010C: "Revoked",  # CERT_E_REVOKED
}


def _win_verify_trust(file_path: Path) -> str:
    """Authenticode status of a file through wintrust.dll (WINTRUST_ACTION_GENERIC_VERIFY_V2),
    without UI and without network revocation checks."""
    import ctypes
    from ctypes import wintypes

    class GUID(ctypes.Structure):
        _fields_ = [("Data1", wintypes.DWORD), ("Data2", wintypes.WORD), ("Data3", wintypes.WORD),
                    ("Data4", ctypes.c_ubyte * 8)]

    class WINTRUST_FILE_INFO(ctypes.Structure):
        _fields_ = [("cbStruct", wintypes.DWORD), ("pcwszFilePath", wintypes.LPCWSTR),
                    ("hFile", wintypes.HANDLE), ("pgKnownSubject", ctypes.c_void_p)]

    class WINTRUST_DATA(ctypes.Structure):
        _fields_ = [("cbStruct", wintypes.DWORD), ("pPolicyCallbackData", ctypes.c_void_p),
                    ("pSIPClientData", ctypes.c_void_p), ("dwUIChoice", wintypes.DWORD),
                    ("fdwRevocationChecks", wintypes.DWORD), ("dwUnionChoice", wintypes.DWORD),
                    ("pFile", ctypes.POINTER(WINTRUST_FILE_INFO)), ("dwStateAction", wintypes.DWORD),
                    ("hWVTStateData", wintypes.HANDLE), ("pwszURLReference", wintypes.LPCWSTR),
                    ("dwProvFlags", wintypes.DWORD), ("dwUIContext", wintypes.DWORD),
                    ("pSignatureSettings", ctypes.c_void_p)]

    action = GUID(0x00AAC56B, 0xCD44, 0x11D0, (ctypes.c_ubyte * 8)(0x8C, 0xC2, 0x00, 0xC0, 0x4F, 0xC2, 0x95, 0xEE))
    finfo = WINTRUST_FILE_INFO(ctypes.sizeof(WINTRUST_FILE_INFO), str(file_path), None, None)
    data = WINTRUST_DATA()
    data.cbStruct = ctypes.sizeof(WINTRUST_DATA)
    data.dwUIChoice = 2  # WTD_UI_NONE
    data.fdwRevocationChecks = 0  # WTD_REVOKE_NONE
    data.dwUnionChoice = 1  # WTD_CHOICE_FILE
    data.pFile = ctypes.pointer(finfo)
    data.dwStateAction = 1  # WTD_STATEACTION_VERIFY
    data.dwProvFlags = 0x00001000  # WTD_CACHE_ONLY_URL_RETRIEVAL: no network
    wvt = ctypes.WinDLL("wintrust.dll").WinVerifyTrust
    wvt.argtypes = [wintypes.HWND, ctypes.POINTER(GUID), ctypes.POINTER(WINTRUST_DATA)]
    wvt.restype = ctypes.c_long
    hwnd = wintypes.HWND(-1)  # INVALID_HANDLE_VALUE: no UI
    try:
        res = wvt(hwnd, ctypes.byref(action), ctypes.byref(data)) & 0xFFFFFFFF
    finally:
        data.dwStateAction = 2  # WTD_STATEACTION_CLOSE
        wvt(hwnd, ctypes.byref(action), ctypes.byref(data))
    return _WVT_STATUS.get(res, f"UnknownError(0x{res:08X})")


def verify_os_code_signature(file_path: Path) -> Dict[str, Any]:
    """
    Verifies Windows Authenticode or macOS codesign status on a downloaded installer binary.
    """
    if sys.platform == "win32":
        # Native WinVerifyTrust (no PowerShell child process).
        try:
            status = _win_verify_trust(file_path)
            return {"checked": True, "valid": status == "Valid", "status": status, "signer": ""}
        except Exception as err:
            return {"checked": False, "valid": False, "status": f"error: {err}", "signer": ""}
    elif sys.platform == "darwin":
        try:
            res = subprocess.run(
                ["codesign", "--verify", "--deep", "--strict", str(file_path)],
                capture_output=True,
                text=True,
                timeout=8.0,
            )
            return {
                "checked": True,
                "valid": res.returncode == 0,
                "status": "Valid" if res.returncode == 0 else (res.stderr.strip()[:160] or "Invalid"),
                "signer": "Apple Developer ID",
            }
        except Exception as err:
            return {"checked": False, "valid": False, "status": str(err), "signer": ""}
    elif sys.platform.startswith("linux"):
        # A .deb carries no OS signature that could be checked here, so
        # require_authenticode has no effect on Linux. What protects the update is the publisher's
        # Ed25519 signature, checked in download_update before this point and again, as root, by
        # the install helper (LINUX_INSTALL_HELPER). "valid" only means "nothing more to check".
        return {
            "checked": False,
            "valid": True,
            "status": "No OS package signature on Linux (Ed25519 publisher signature checked)",
            "signer": "Kaona Ed25519",
        }
    return {"checked": False, "valid": False, "status": "UnsupportedOS", "signer": ""}


_FALLBACK_TOP_FIELDS = ("version", "notes", "release_notes", "published_at", "releaseDate")
_FALLBACK_ASSET_FIELDS = ("version", "url", "download_url", "sha256", "sha512", "require_authenticode", "size_bytes")


def _fallback_platform_entry(data: Dict[str, Any], kaona_plat: str) -> Optional[Dict[str, Any]]:
    """Fallback manifest (PRIMARY_MANIFEST_URL): its entry for this platform, flattened, or None.

    kaona-api's answer is refused when it names no build for this platform; the
    fallback now follows the same rule. Only `platforms[<kaona key>]` (or `assets[...]`), the keys
    of kaona-api ("linux-x86_64", "windows-x86_64"...), count: no top-level url standing for every
    OS, no entry for another one, no "linux"-style key that says nothing of the architecture.
    """
    assets = data.get("platforms") or data.get("assets")
    entry = assets.get(kaona_plat) if isinstance(assets, dict) else None
    if not isinstance(entry, dict) or not (entry.get("url") or entry.get("download_url")):
        return None
    flat = {k: data[k] for k in _FALLBACK_TOP_FIELDS if k in data}
    flat.update({k: entry[k] for k in _FALLBACK_ASSET_FIELDS if k in entry})
    return flat


class SignedOTAUpdater:
    def __init__(self, current_version: str, build_tag: str = "") -> None:
        self.current_version = current_version
        self.build_tag = build_tag
        self._lock = threading.Lock()
        self.last_check: Optional[Dict[str, Any]] = None
        self.download_state: Dict[str, Any] = {
            "status": "idle",  # idle | downloading | ready | error
            "progress_pct": 0,
            "downloaded_mb": 0.0,
            "total_mb": 0.0,
            "installer_path": None,
            "sha256": None,
            "signature": None,
            "version": None,
            "publisher_signature": None,
            "publisher_signature_format": None,
            "error": None,
        }
        self._publisher_signature: Optional[str] = None
        self._publisher_signature_format: Optional[str] = None

    def _platform_key(self) -> str:
        if sys.platform == "win32":
            return "windows"
        if sys.platform == "darwin":
            return "macos"
        return "linux"

    def _kaona_platform(self) -> str:
        """kaona-api's key for this machine (also the <platform> of a v3 signature)."""
        plat = self._platform_key()
        arch = platform.machine().lower()
        if plat == "windows":
            return "windows-x86_64"
        if plat == "macos":
            return "darwin-aarch64" if "arm" in arch else "darwin-x86_64"
        return "linux-aarch64" if ("arm" in arch or "aarch64" in arch) else "linux-x86_64"

    async def check_for_updates(self, strict_local_only: bool = False) -> Dict[str, Any]:
        checked_at = time.strftime("%H:%M:%S")
        if is_windows_store():
            # Microsoft Store build: the Store installs updates, never a request to kaona-api.
            result = {
                "version": self.current_version,
                "latest_version": self.current_version,
                "build_tag": self.build_tag,
                "up_to_date": True,
                "update_available": False,
                "remote_checked": False,
                "store_managed": True,
                "channel": "microsoft-store",
                "checked_at": checked_at,
                "release_notes": "",
                "download_state": self.download_state,
                "note": STORE_UPDATES_NOTE,
            }
            self.last_check = result
            return result
        if strict_local_only:
            result = {
                "version": self.current_version,
                "latest_version": self.current_version,
                "build_tag": self.build_tag,
                "up_to_date": True,
                "update_available": False,
                "remote_checked": False,
                "strict_local_only": True,
                "channel": "local-strict",
                "checked_at": checked_at,
                "release_notes": "",
                "download_state": self.download_state,
                "note": "Mode 100 % Local Strict actif : vérification réseau des mises à jour désactivée.",
            }
            self.last_check = result
            return result

        plat = self._platform_key()
        arch = platform.machine().lower()
        kaona_plat = self._kaona_platform()
        headers = {
            "Accept": "application/json",
            "User-Agent": f"KaonaSpeech/{self.current_version} ({plat}; {arch})",
        }
        remote_manifest: Optional[Dict[str, Any]] = None
        source_url = PRIMARY_MANIFEST_URL
        remote_reachable = False
        net_note = ""

        async with httpx.AsyncClient(timeout=4.5, follow_redirects=True) as client:
            # 1. Query kaona-api unified updates endpoint (shared with publish_win_update.mjs / publish-update.mjs)
            try:
                if not KAONA_API_UPDATES_URL:
                    raise RuntimeError("update server not configured")
                r_api = await client.get(
                    KAONA_API_UPDATES_URL,
                    params={"version": self.current_version, "platform": kaona_plat},
                    headers=headers,
                )
                if r_api.status_code == 200:
                    d_api = r_api.json()
                    remote_reachable = True
                    api_platforms = d_api.get("platforms") if isinstance(d_api, dict) else None
                    if isinstance(api_platforms, dict) and kaona_plat not in api_platforms:
                        # kaona-api answers another platform's build when this one has none
                        # (mac-updater.cjs checks the same): a Windows .exe must never be saved
                        # as a .deb and handed to dpkg. No update for this OS.
                        net_note = f"Aucune version publiée pour {kaona_plat}."
                    elif isinstance(d_api, dict) and d_api.get("latestVersion"):
                        sig_str = str(d_api.get("signature") or "")
                        sha_val = sig_str.split("sha256:", 1)[1].strip() if "sha256:" in sig_str else sig_str.strip()
                        remote_manifest = {
                            "version": d_api["latestVersion"],
                            "notes": d_api.get("notes") or "",
                            "published_at": d_api.get("pub_date") or "",
                            "url": d_api.get("url") or "",
                            "sha256": sha_val,
                        }
                        source_url = KAONA_API_UPDATES_URL
                elif r_api.status_code in (204, 404):
                    remote_reachable = True
                    net_note = "Canal de publication officiel joint (aucune version plus récente publiée)."
            except Exception:
                pass

            # 2. Fallback to the release manifest
            if not remote_manifest:
                for url in ((PRIMARY_MANIFEST_URL,) if PRIMARY_MANIFEST_URL else ()):
                    try:
                        resp = await client.get(url, params={"platform": plat, "arch": arch, "current": self.current_version}, headers=headers)
                        if resp.status_code == 200:
                            data = resp.json()
                            if isinstance(data, dict) and data.get("version"):
                                remote_reachable = True
                                # The same platform guard as kaona-api's branch above.
                                entry = _fallback_platform_entry(data, kaona_plat)
                                if entry is None:
                                    net_note = f"Aucune version publiée pour {kaona_plat}."
                                    break
                                remote_manifest = entry
                                source_url = url
                                break
                        elif resp.status_code == 404:
                            remote_reachable = True
                            net_note = "Canal de publication officiel joint (aucune version plus récente publiée)."
                    except Exception as err:
                        if not remote_reachable:
                            net_note = f"Serveur de mise à jour hors-ligne ou injoignable ({type(err).__name__})."
        if not remote_manifest:
            result = {
                "version": self.current_version,
                "latest_version": self.current_version,
                "build_tag": self.build_tag,
                "up_to_date": True,
                "update_available": False,
                "remote_checked": remote_reachable,
                "channel": source_url,
                "checked_at": checked_at,
                "release_notes": "",
                "download_state": self.download_state,
                "note": net_note or "Vous utilisez la dernière version disponible.",
            }
            self.last_check = result
            return result

        latest_ver = str(remote_manifest.get("version") or self.current_version).strip()
        has_update = is_newer_version(self.current_version, latest_ver)
        assets = remote_manifest.get("platforms") or remote_manifest.get("assets") or {}
        plat_asset = assets.get(plat) if isinstance(assets, dict) else None
        if not isinstance(plat_asset, dict):
            plat_asset = remote_manifest

        result = {
            "version": self.current_version,
            "latest_version": latest_ver,
            "build_tag": self.build_tag,
            "up_to_date": not has_update,
            "update_available": has_update,
            "remote_checked": True,
            "channel": source_url,
            "checked_at": checked_at,
            "published_at": remote_manifest.get("published_at") or remote_manifest.get("releaseDate") or "",
            "release_notes": remote_manifest.get("notes") or remote_manifest.get("release_notes") or "",
            "download_url": plat_asset.get("url") or plat_asset.get("download_url") or "",
            "sha256": plat_asset.get("sha256") or "",
            "sha512": plat_asset.get("sha512") or "",
            "require_authenticode": bool(plat_asset.get("require_authenticode", False)),
            "size_mb": round(float(plat_asset.get("size_bytes") or 0) / 1048576.0, 1),
            "download_state": self.download_state,
        }
        self.last_check = result
        return result

    async def download_update(self, on_progress: Optional[Callable[[Dict[str, Any]], None]] = None, strict_local_only: bool = False) -> Dict[str, Any]:
        if is_windows_store():
            return {"ok": False, "store_managed": True, "error": STORE_UPDATES_NOTE}
        if strict_local_only:
            return {"ok": False, "error": "Mode 100 % Local Strict actif : téléchargement de mise à jour interdit."}
        manifest = self.last_check or await self.check_for_updates(strict_local_only=strict_local_only)
        if not manifest.get("update_available") or not manifest.get("download_url"):
            return {"ok": False, "error": "Aucune mise à jour disponible au téléchargement."}

        url = str(manifest["download_url"])
        if not is_safe_update_url(url):
            return {"ok": False, "error": f"URL de mise à jour non autorisée ou non sécurisée ({url[:40]}…)."}
        latest_version = str(manifest.get("latest_version") or "")
        if not is_newer_version(self.current_version, latest_version):
            return {"ok": False, "error": f"Version {latest_version} refusée : pas plus récente que {self.current_version}."}
        if sys.platform == "darwin":
            ext = ".dmg"
        elif sys.platform.startswith("linux"):
            ext = ".tar.gz" if url.lower().endswith(".tar.gz") else ".deb"
        else:
            ext = ".exe"
        safe_ver = re.sub(r"[^a-zA-Z0-9._-]", "", str(manifest["latest_version"]))
        dest_path = UPDATES_DIR / f"KaonaSpeech-Setup-{safe_ver}{ext}"
        tmp_path = dest_path.with_suffix(ext + ".part")

        self.download_state = {
            "status": "downloading",
            "progress_pct": 0,
            "downloaded_mb": 0.0,
            "total_mb": manifest.get("size_mb") or 0.0,
            "installer_path": None,
            "sha256": None,
            "signature": None,
            "version": None,
            "publisher_signature": None,
            "publisher_signature_format": None,
            "error": None,
        }
        self._publisher_signature = None
        self._publisher_signature_format = None
        if on_progress:
            on_progress(self.download_state)

        try:
            # No redirect: a 3xx would leave the pinned host (raise_for_status refuses it).
            async with httpx.AsyncClient(timeout=120.0, follow_redirects=False) as client:
                async with client.stream("GET", url) as resp:
                    resp.raise_for_status()
                    total_bytes = int(resp.headers.get("content-length") or 0)
                    got_bytes = 0
                    last_emit = 0.0
                    with open(tmp_path, "wb") as out_f:
                        async for chunk in resp.aiter_bytes(chunk_size=131072):
                            if not chunk:
                                continue
                            out_f.write(chunk)
                            got_bytes += len(chunk)
                            now = time.perf_counter()
                            if now - last_emit >= 0.15:
                                last_emit = now
                                pct = int((got_bytes * 100) / total_bytes) if total_bytes > 0 else 50
                                self.download_state.update(
                                    {
                                        "progress_pct": min(99, pct),
                                        "downloaded_mb": round(got_bytes / 1048576.0, 1),
                                        "total_mb": round(total_bytes / 1048576.0, 1) if total_bytes else 0.0,
                                    }
                                )
                                if on_progress:
                                    on_progress(self.download_state)

            ok_hash, digest_or_err = verify_file_digest(
                tmp_path,
                expected_sha256=manifest.get("sha256") or None,
                expected_sha512=manifest.get("sha512") or None,
            )
            if not ok_hash:
                tmp_path.unlink(missing_ok=True)
                self.download_state.update({"status": "error", "error": digest_or_err})
                if on_progress:
                    on_progress(self.download_state)
                return {"ok": False, "error": digest_or_err}

            sig_ok, sig_err = await self._check_publisher_signature(url, latest_version, digest_or_err)
            if not sig_ok:
                tmp_path.unlink(missing_ok=True)
                self.download_state.update({"status": "error", "error": sig_err})
                if on_progress:
                    on_progress(self.download_state)
                return {"ok": False, "error": sig_err}

            os.replace(tmp_path, dest_path)
            sig_info = verify_os_code_signature(dest_path)
            if manifest.get("require_authenticode") and not sig_info.get("valid"):
                dest_path.unlink(missing_ok=True)
                err_msg = f"Signature Authenticode/OS refusée ({sig_info.get('status')})."
                self.download_state.update({"status": "error", "error": err_msg})
                if on_progress:
                    on_progress(self.download_state)
                return {"ok": False, "error": err_msg}

            self.download_state.update(
                {
                    "status": "ready",
                    "progress_pct": 100,
                    "installer_path": str(dest_path),
                    "sha256": digest_or_err,
                    "signature": sig_info,
                    # Handed to the Linux install helper, which checks them again as root.
                    "version": latest_version,
                    "publisher_signature": self._publisher_signature,
                    "publisher_signature_format": self._publisher_signature_format,
                    "error": None,
                }
            )
            self._remove_old_installers(dest_path)
            if on_progress:
                on_progress(self.download_state)
            return {"ok": True, **self.download_state}
        except Exception as err:
            tmp_path.unlink(missing_ok=True)
            self.download_state.update({"status": "error", "error": str(err)})
            if on_progress:
                on_progress(self.download_state)
            return {"ok": False, "error": str(err)}

    @staticmethod
    def _remove_old_installers(keep: Path) -> None:
        """The installer just verified replaces the ones kept from earlier updates (about 125 MB each)."""
        try:
            for old in UPDATES_DIR.glob("KaonaSpeech-Setup-*"):
                if old.resolve() != keep.resolve():
                    old.unlink(missing_ok=True)
        except Exception:
            pass

    async def _check_publisher_signature(self, installer_url: str, version: str, sha256_hex: str) -> Tuple[bool, str]:
        """Fetches the signature from kaona-api and checks it. Fail-closed.

        <installer>.v3.sig first (bound to this platform): when served, it alone decides. A clean
        404 means "not published": then <installer>.sig (v2), while MIN_SIGNATURE_VERSION is 2.
        Any other answer or error refuses the update.
        """
        sig3_url = signature_v3_url_for(installer_url)
        sig_url = signature_url_for(installer_url)
        if not (is_safe_update_url(sig3_url) and is_safe_update_url(sig_url)):
            return False, "Adresse de la signature non autorisée : mise à jour refusée."
        kaona_plat = self._kaona_platform()
        try:
            async with httpx.AsyncClient(timeout=15.0, follow_redirects=False) as client:
                resp3 = await client.get(sig3_url)
                if resp3.status_code == 200 and len(resp3.content) <= MAX_SIGNATURE_BYTES:
                    sig3_text = resp3.content.decode("ascii", "replace")
                    ok = verify_update_signature_v3(kaona_plat, version, sha256_hex, sig3_text)
                    if not ok:
                        return False, f"Signature de l'éditeur (v3) invalide pour cette version ou pour {kaona_plat} : mise à jour refusée."
                    # Handed to the Linux install helper, which checks it again as root.
                    self._publisher_signature = parse_signature_text(sig3_text)
                    self._publisher_signature_format = "v3"
                    return True, ""
                if resp3.status_code != 404:
                    return False, f"Signature de l'éditeur (v3) illisible (HTTP {resp3.status_code}) : mise à jour refusée."
                if MIN_SIGNATURE_VERSION > 2:
                    return False, "Signature de l'éditeur liée à la plateforme (v3) absente : mise à jour refusée."
                resp = await client.get(sig_url)
        except Exception as err:
            return False, f"Signature de l'éditeur introuvable ({type(err).__name__}) : mise à jour refusée."
        if resp.status_code != 200 or len(resp.content) > MAX_SIGNATURE_BYTES:
            return False, f"Signature de l'éditeur absente (HTTP {resp.status_code}) : mise à jour refusée."
        sig_text = resp.content.decode("ascii", "replace")
        if not verify_update_signature(version, sha256_hex, sig_text):
            return False, "Signature de l'éditeur invalide pour cette version : mise à jour refusée."
        self._publisher_signature = parse_signature_text(sig_text)
        self._publisher_signature_format = "v2"
        return True, ""

    def _launch_linux_deb(self, p: Path) -> Dict[str, Any]:
        """Root installs only through the helper, never "pkexec dpkg -i <user file>".

        Without pkexec or the helper (tar.gz install, old package), nothing is installed: the
        folder holding the verified .deb is shown, to be installed by hand."""
        import shutil as _shutil

        version = str(self.download_state.get("version") or "")
        signature = str(self.download_state.get("publisher_signature") or "")
        sig_format = str(self.download_state.get("publisher_signature_format") or "")
        expected = str(self.download_state.get("sha256") or "")
        # Early, user-visible check (the helper checks again on its own copy, as root): a file
        # changed since the download is refused here with a message instead of a silent failure.
        ok_hash, _ = verify_file_digest(p, expected_sha256=expected or None)
        if not expected or not ok_hash:
            return {"ok": False, "error": "Le fichier de mise à jour a changé depuis sa vérification : installation refusée."}
        helper = Path(LINUX_INSTALL_HELPER)
        if (_shutil.which("pkexec") and helper.is_file() and os.access(helper, os.X_OK) and version and signature
                and sig_format in ("v2", "v3")):
            subprocess.Popen(["pkexec", str(helper), str(p), signature, version, sig_format], close_fds=True)
            return {"ok": True, "launched": str(p)}
        subprocess.Popen(["xdg-open", str(p.parent)], close_fds=True)
        return {
            "ok": True,
            "manual": True,
            "launched": str(p.parent),
            "message": "Installation automatique indisponible : installe le paquet affiché avec « sudo apt install ./<fichier>.deb ».",
        }

    def launch_verified_installer(self, silent: bool = False) -> Dict[str, Any]:
        """silent (Windows): the installer runs without its wizard (/S), closes the app through its
        quit-request file, replaces it in place and starts it again (/RELAUNCH)."""
        if is_windows_store():
            return {"ok": False, "store_managed": True, "error": STORE_UPDATES_NOTE}
        inst = self.download_state.get("installer_path")
        if self.download_state.get("status") != "ready" or not inst:
            return {"ok": False, "error": "Aucun installeur vérifié prêt à être exécuté."}
        p = Path(inst).resolve()
        updates_root = UPDATES_DIR.resolve()
        try:
            p.relative_to(updates_root)
        except ValueError:
            return {"ok": False, "error": "Chemin d'installation non autorisé (hors du dossier updates)."}
        if not p.exists():
            return {"ok": False, "error": "Le fichier d'installation vérifié n'existe plus."}
        try:
            if sys.platform == "win32":
                args = [str(p), "/S", "/RELAUNCH"] if silent else [str(p)]
                # Detached: the installer outlives the engine, which stops when the app quits.
                flags = (subprocess.DETACHED_PROCESS | subprocess.CREATE_NEW_PROCESS_GROUP) if silent else 0
                subprocess.Popen(args, close_fds=True, creationflags=flags)
            elif sys.platform == "darwin":
                subprocess.Popen(["open", str(p)], close_fds=True)
            elif sys.platform.startswith("linux"):
                if str(p).lower().endswith(".deb"):
                    return self._launch_linux_deb(p)
                subprocess.Popen(["xdg-open", str(p.parent)], close_fds=True)
            return {"ok": True, "launched": str(p)}
        except Exception as err:
            return {"ok": False, "error": str(err)}
