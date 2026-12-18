"""
Kaona Flow — appairage des téléphones et passerelle réseau local (« Continuity »)

Sécurité et architecture :
  - Le moteur principal reste lié à `127.0.0.1:18765` (jamais exposé au réseau).
  - Désactivée par défaut (`mobile_gateway_enabled`).
  - Jamais d'écoute sur toutes les interfaces. La passerelle n'écoute que sur l'adresse
    du dernier QR Code affiché (plus les adresses VPN de la machine, pour le repli des apps),
    sinon sur les seules adresses privées de la machine ; elle suit les changements de réseau.
  - Appairage v3 :
      * écoute en TLS sur le port `18768`, certificat auto-signé du PC (`gateway_tls.py`) dont les
        apps épinglent l'empreinte SHA-256, reçue dans le QR Code ;
      * aucun secret dans le QR Code ni dans l'adresse de la page `/mic` : le téléphone s'inscrit
        avec un code à 8 chiffres, à usage unique, valable 10 minutes, affiché sur le PC et saisi
        sur le téléphone ; il reçoit alors, par le canal TLS, un identifiant et un secret qui lui
        sont propres (révocables un par un) ;
      * requêtes signées par appareil (KAONA-HMAC-V2) et réponses signées
        (X-Kaona-Response-Signature, voir `mobile_signing.py`) ;
      * l'ancien protocole (HTTP en clair sur `18766`, secret unique, KAONA-HMAC-V1) ne sert plus
        que si l'utilisateur réactive « anciens appareils » (`mobile_gateway_legacy_http`).
  - QR Codes générés localement (SVG), aucun service extérieur.
  - Usages :
      1. Clavier iOS et IME Android via `/api/mobile/transcribe`, apps natives (Continuity, agent...) ;
      2. Page `/mic` (HTTPS) : micro sans installation. Un navigateur ne peut pas épingler le
         certificat : il s'inscrit avec un code à part (« code navigateur ») et n'a ensuite droit
         qu'à `/ping` et `/continuity`. La page le dit et recommande l'app.
  - Chaque inscription déclenche une notification système sur le PC (`mobile_device_enrolled`).
  - L'agent PC et Prompt Architect ne sont servis que sur l'écoute TLS.
"""

from __future__ import annotations

import asyncio
import base64
import hmac
import io
import ipaddress
import json
import os
import secrets
import socket
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional
from urllib.parse import quote

import psutil
import qrcode
import qrcode.image.svg
import uvicorn
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import HTMLResponse, JSONResponse
from pydantic import BaseModel

from .gateway_tls import GatewayTlsIdentity, format_fingerprint_short
from .mobile_signing import (
    DEVICE_ID_RE,
    HEADER_DEVICE,
    HEADER_RESP_SIG,
    DeviceRequestVerifier,
    RequestVerifier,
    headers_from_scope,
    legacy_secret_presented,
    request_path,
    sign_response,
)
from .shared.ascii_int import ascii_digits, parse_ascii_uint
from .storage.db import USER_VAULT_DIR, write_secure_file

PAIRING_FILE = USER_VAULT_DIR / "mobile-pairing.json"
# Ancienne écoute HTTP (v1, apps déjà publiées) et écoute TLS (appairage v3).
DEFAULT_MOBILE_PORT = 18766
DEFAULT_MOBILE_TLS_PORT = 18768
# Format du lien d'appairage de l'ancien protocole (`psk` dans le lien).
PAIRING_FORMAT_VERSION = 2
# Format du lien v3 (`fp`, sans secret) et du fichier d'appairage (appareils inscrits).
PAIRING_LINK_VERSION = 3
PAIRING_FILE_VERSION = 3
LEGACY_SETTING = "mobile_gateway_legacy_http"

MAX_SIGNED_BODY_BYTES = 64 * 1024 * 1024
MAX_PLAIN_BODY_BYTES = 1024 * 1024
MAX_ENROLL_BODY_BYTES = 4096
_AUDIO_ROUTES = frozenset({"/api/mobile/continuity", "/api/mobile/transcribe", "/api/mobile/history-sync"})
ENROLL_PATH = "/api/mobile/v3/enroll"
MAX_AUTH_FAILURES_PER_MINUTE = 8
ENROLL_CODE_DIGITS = 8
ENROLL_CODE_TTL_S = 600
ENROLL_CODE_MAX_ATTEMPTS = 10
MAX_DEVICES = 20
_PLATFORMS = frozenset({"ios", "android", "web", "watch", "other"})
# Portée d'un appareil inscrit. Le PC la fixe selon le code saisi (code de l'app ou
# code du navigateur), jamais d'après ce que l'appareil déclare (`platform` vient du téléphone).
SCOPE_FULL = "full"
SCOPE_CONTINUITY = "continuity"
_SCOPES = frozenset({SCOPE_FULL, SCOPE_CONTINUITY})
# Un navigateur (page /mic) ne peut pas épingler le certificat : liste blanche stricte de chemins.
CONTINUITY_SCOPE_PATHS = frozenset({"/api/mobile/ping", "/api/mobile/continuity"})
# Routes qui pilotent le PC (agent, Prompt Architect). Écoute TLS seulement, jamais
# sur l'ancienne écoute HTTP en clair.
_PC_CONTROL_PREFIXES = ("/api/mobile/agent", "/api/mobile/prompt-architect/")
# TLS 1.2 et plus (défaut du module ssl) ; en 1.2, échange éphémère et chiffrement authentifié seulement.
TLS_CIPHERS = "ECDHE+AESGCM:ECDHE+CHACHA20"

# Plages où la passerelle a le droit d'écouter. Jamais 0.0.0.0 ni une adresse publique.
_LISTEN_NETWORKS = tuple(
    ipaddress.ip_network(n)
    for n in (
        "10.0.0.0/8",  # RFC 1918
        "172.16.0.0/12",  # RFC 1918
        "192.168.0.0/16",  # RFC 1918
        "100.64.0.0/10",  # CGNAT, plage utilisée par les VPN maillés
        "169.254.0.0/16",  # lien-local
    )
)
_TAILSCALE_NETWORK = ipaddress.ip_network("100.64.0.0/10")
# Intervalle de vérification du réseau : si l'adresse d'écoute disparaît ou change, l'écoute est relancée.
NETWORK_RECHECK_SECONDS = 10.0
_SERVER_STOP_TIMEOUT_S = 8.0

_REJECT_DETAIL = {
    "unsigned": "Requête non signée : mets à jour l'app et rescanne le QR Code.",
    "bad_signature": "Signature invalide : rescanne le QR Code.",
    "clock_skew": "L'heure du téléphone et celle du PC diffèrent de plus de 5 minutes.",
    "replay": "Requête déjà reçue (rejeu refusé).",
    "busy": "Passerelle saturée, réessaie dans une minute.",
    "unknown_device": "Appareil inconnu ou révoqué : réappaire-le depuis le PC.",
    "pairing_upgrade_required": "Ancien appairage : rescanne le QR Code du PC et saisis le code affiché.",
    "scope_denied": "Appareil appairé depuis un navigateur : il ne peut que dicter vers le PC. Utilise l'app Kaona Flow pour le reste.",
    "tls_required": "Action réservée à l'app à jour, en connexion chiffrée : mets l'app à jour et réappaire-la.",
}


def _render_qr_svg(data: str) -> str:
    qr = qrcode.QRCode(
        version=None,
        error_correction=qrcode.constants.ERROR_CORRECT_M,
        box_size=8,
        border=2,
    )
    qr.add_data(data)
    qr.make(fit=True)
    img = qr.make_image(image_factory=qrcode.image.svg.SvgPathImage)
    buf = io.BytesIO()
    img.save(buf)
    svg = buf.getvalue().decode("utf-8")
    # Ensure responsive crisp styling
    svg = svg.replace("<svg ", '<svg style="width:100%;height:100%;display:block;background:#ffffff" ', 1)
    return svg


def is_private_listen_address(ip: Any) -> bool:
    """Vrai si `ip` est une IPv4 privée (RFC 1918, 100.64.0.0/10, lien-local) : seules adresses d'écoute permises."""
    try:
        addr = ipaddress.IPv4Address(str(ip or "").strip())
    except (ipaddress.AddressValueError, ValueError):
        return False
    return any(addr in net for net in _LISTEN_NETWORKS)


def _is_tailscale_address(ip: str) -> bool:
    try:
        return ipaddress.IPv4Address(ip) in _TAILSCALE_NETWORK
    except (ipaddress.AddressValueError, ValueError):
        return False


def choose_listen_addresses(pairing_ip: Optional[str], candidates: List[str]) -> List[str]:
    """
    Adresses sur lesquelles la passerelle écoute.

    - `candidates` : adresses de la machine proposables dans un QR Code ; seules les privées sont gardées.
    - Adresse d'appairage encore présente : elle seule, plus les adresses VPN de la machine
      (les apps iOS et Android gardent une adresse VPN de repli, il ne faut pas la couper).
    - Sinon (inconnue, ou disparue après un changement de réseau) : toutes les adresses privées.
    - Aucune adresse privée : liste vide, la passerelle n'écoute nulle part.
    """
    private = [ip for ip in dict.fromkeys(candidates) if is_private_listen_address(ip)]
    if pairing_ip and pairing_ip in private:
        return [pairing_ip] + [ip for ip in private if ip != pairing_ip and _is_tailscale_address(ip)]
    return private


def _bind_listen_sockets(hosts: List[str], port: int) -> "tuple[List[socket.socket], List[str]]":
    """Ouvre un socket TCP par adresse. Une adresse qui refuse (disparue, port pris) est ignorée."""
    socks: List[socket.socket] = []
    bound: List[str] = []
    for host in hosts:
        if not is_private_listen_address(host):
            continue
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            if os.name != "nt":
                # Relance rapide sur la même adresse. Pas sous Windows : SO_REUSEADDR y permettrait
                # à un autre programme de se lier au même port.
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind((host, port))
        except OSError:
            sock.close()
            continue
        socks.append(sock)
        bound.append(host)
    return socks, bound


def discover_host_network_ips() -> Dict[str, Any]:
    """
    Detects LAN Wi-Fi/Ethernet IPv4 (`192.168.x.x` / `10.x.x.x` / `172.16-31.x.x`) and mesh-VPN IPv4 (`100.x.y.z`).
    """
    lan_ips: List[str] = []
    tailscale_ips: List[str] = []
    try:
        for iface_name, addrs in psutil.net_if_addrs().items():
            low_if = iface_name.lower()
            if any(v in low_if for v in ("loopback", "vethernet", "wsl", "docker", "vmware", "virtualbox")):
                continue
            for snic in addrs:
                if snic.family != socket.AF_INET:
                    continue
                ip = snic.address
                if not ip or ip.startswith(("127.", "169.254.")):
                    continue
                if ip.startswith("100.") or "tailscale" in low_if:
                    if ip not in tailscale_ips:
                        tailscale_ips.append(ip)
                else:
                    if ip not in lan_ips:
                        lan_ips.append(ip)
    except Exception:
        pass

    if not lan_ips:
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            primary = s.getsockname()[0]
            s.close()
            if primary and not primary.startswith("127."):
                lan_ips.insert(0, primary)
        except Exception:
            pass

    hostname = socket.gethostname().split(".")[0]
    preferred_ip = lan_ips[0] if lan_ips else (tailscale_ips[0] if tailscale_ips else "127.0.0.1")
    return {
        "hostname": hostname,
        "preferred_ip": preferred_ip,
        "lan_ips": lan_ips,
        "tailscale_ips": tailscale_ips,
    }


CONTINUITY_MIC_HTML = """<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no" />
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src data:; media-src blob:" />
<meta name="referrer" content="no-referrer" />
<title>Kaona Continuity Mic</title>
<style>
  :root { color-scheme: dark; }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  body {
    margin: 0; min-height: 100dvh; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    background: radial-gradient(circle at 50% 0%, #24193d 0%, #0d0e14 62%);
    color: #f5f6fa; display: flex; flex-direction: column; align-items: center; justify-content: space-between;
    padding: 22px 18px 28px; gap: 14px;
  }
  .glass {
    width: 100%; max-width: 420px; border-radius: 22px;
    background: rgba(255, 255, 255, 0.06); backdrop-filter: blur(22px); -webkit-backdrop-filter: blur(22px);
    border: 1px solid rgba(196, 168, 255, 0.22); padding: 16px;
    box-shadow: 0 16px 40px rgba(0,0,0,0.45);
  }
  .badge {
    display: inline-flex; align-items: center; gap: 7px; font-size: 12px; font-weight: 600;
    padding: 5px 11px; border-radius: 999px; background: rgba(52, 211, 153, 0.14);
    border: 1px solid rgba(52, 211, 153, 0.35); color: #86efac;
  }
  .modes { display: grid; grid-template-columns: 1fr 1fr 1fr; gap: 8px; margin-top: 14px; }
  .mode-btn {
    border: 1px solid rgba(255,255,255,0.12); background: rgba(255,255,255,0.04); color: #cbd0df;
    border-radius: 14px; padding: 10px 6px; font-size: 11.5px; font-weight: 600; cursor: pointer; text-align: center;
    display: flex; flex-direction: column; align-items: center; gap: 5px;
  }
  .mode-btn.active { background: rgba(196, 168, 255, 0.22); border-color: rgba(196, 168, 255, 0.65); color: #ffffff; }
  .ico { width: 18px; height: 18px; fill: none; stroke: currentColor; stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }
  .orb-wrap { display: flex; flex-direction: column; align-items: center; gap: 16px; margin: 10px 0; }
  .mic-orb {
    width: 128px; height: 128px; border-radius: 999px; border: 2px solid rgba(196,168,255,0.55);
    background: radial-gradient(circle at 35% 30%, rgba(196,168,255,0.42), rgba(143,211,255,0.14) 65%, rgba(20,22,32,0.9));
    color: #fff; font-size: 15px; font-weight: 700; cursor: pointer;
    box-shadow: 0 0 38px rgba(196,168,255,0.28); display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 6px;
    transition: transform 0.15s ease, box-shadow 0.2s ease;
  }
  .mic-orb .ico { width: 30px; height: 30px; }
  .mic-orb.rec {
    border-color: #f87171; background: radial-gradient(circle, rgba(248,113,113,0.55), rgba(153,27,27,0.35));
    box-shadow: 0 0 52px rgba(248,113,113,0.55); transform: scale(1.06);
  }
  .result-box { min-height: 92px; max-height: 210px; overflow-y: auto; font-size: 14px; line-height: 1.5; color: #eef0f8; white-space: pre-wrap; }
  .muted { color: #9ba1b3; font-size: 12px; }
  .warn { color: #fcd34d; font-size: 12px; line-height: 1.45; }
  .btn {
    margin-top: 10px; width: 100%; padding: 10px; border-radius: 12px; border: 1px solid rgba(196,168,255,0.35);
    background: rgba(196,168,255,0.16); color: #fff; font-weight: 600; font-size: 13px; cursor: pointer;
  }
  input.code {
    width: 100%; margin-top: 10px; padding: 12px; border-radius: 12px; border: 1px solid rgba(255,255,255,0.18);
    background: rgba(0,0,0,0.25); color: #fff; font-size: 22px; letter-spacing: 6px; text-align: center;
  }
  .hidden { display: none !important; }
</style>
</head>
<body>
  <div class="glass">
    <div style="display:flex;align-items:center;justify-content:space-between;gap:8px">
      <div>
        <div style="font-weight:700;font-size:16px">Kaona Continuity Mic</div>
        <div class="muted" id="pcName">Connexion au PC...</div>
      </div>
      <span class="badge" id="statusBadge">Prêt</span>
    </div>
    <div class="modes" id="modes">
      <button class="mode-btn active" data-mode="inject_pc" onclick="setMode('inject_pc')">
        <svg class="ico" viewBox="0 0 24 24"><rect x="2" y="6" width="20" height="12" rx="2"/><path d="M6 10h.01M10 10h.01M14 10h.01M18 10h.01M7 14h10"/></svg>Typer sur PC</button>
      <button class="mode-btn" data-mode="save_note" onclick="setMode('save_note')">
        <svg class="ico" viewBox="0 0 24 24"><path d="M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9z"/><path d="M14 3v6h6M8 13h8M8 17h5"/></svg>Mémoire</button>
      <button class="mode-btn" data-mode="copy_phone" onclick="setMode('copy_phone')">
        <svg class="ico" viewBox="0 0 24 24"><rect x="8" y="8" width="13" height="13" rx="2"/><path d="M4 16V5a2 2 0 0 1 2-2h11"/></svg>Copier ici</button>
    </div>
  </div>

  <div class="glass hidden" id="enrollBox">
    <div style="font-weight:700">Appairer ce navigateur</div>
    <div class="muted" style="margin-top:6px">Saisis le code navigateur à 8 chiffres affiché sur le PC (Réglages avancés, appairage mobile, onglet navigateur). Ce navigateur pourra seulement dicter vers le PC.</div>
    <input class="code" id="codeInput" inputmode="numeric" autocomplete="one-time-code" maxlength="9" placeholder="0000 0000" />
    <button class="btn" onclick="enroll()">Appairer</button>
    <div class="warn" style="margin-top:10px">Un navigateur ne peut pas vérifier le certificat du PC. Sur un réseau
      que tu ne maîtrises pas, préfère l'app Kaona Flow, qui le vérifie.</div>
  </div>

  <div class="orb-wrap" id="orbWrap">
    <button class="mic-orb" id="micBtn" onclick="toggleMic()">
      <span id="micIcon"></span>
      <span id="micLabel">Parler</span>
    </button>
    <input type="file" id="nativeAudioInput" accept="audio/*" capture style="display:none" onchange="handleNativeFile(event)" />
    <div class="muted" id="hintTxt" style="text-align:center;max-width:300px">
      Appuie pour enregistrer : transcrit sur le GPU de ton PC.
    </div>
  </div>

  <div class="glass" id="resultCard">
    <div class="muted" style="margin-bottom:6px">Dernière transcription :</div>
    <div class="result-box" id="resultBox">En attente de ta voix...</div>
    <button class="btn" id="copyBtn" style="display:none" onclick="copyLast()">Copier le texte</button>
    <button class="btn" id="forgetBtn" style="display:none;background:transparent" onclick="forgetPairing()">Oublier l'appairage de ce navigateur</button>
  </div>

<script>
/*KAONA_SIG_BEGIN*/
// Signatures HMAC-SHA256 (engine/mobile_signing.py). SHA-256 autonome : la page ne dépend pas
// de crypto.subtle, que certains navigateurs refusent après un certificat auto-signé.
const KAONA_SIG_VERSION = "KAONA-HMAC-V1";
const KAONA_SIG_V2 = "KAONA-HMAC-V2";
const KAONA_RESP_V2 = "KAONA-HMAC-V2-RESP";
const KAONA_NL = String.fromCharCode(10);
const kaonaSha = (function () {
  const K = [], H0 = [];
  for (let n = 2, c = 0; c < 64; n++) {
    let prime = true;
    for (let d = 2; d * d <= n; d++) { if (n % d === 0) { prime = false; break; } }
    if (!prime) continue;
    if (c < 8) H0[c] = (Math.pow(n, 1 / 2) * 4294967296) | 0;
    K[c] = (Math.pow(n, 1 / 3) * 4294967296) | 0;
    c++;
  }
  const W = new Int32Array(64);
  return function sha256(msg) {
    const len = msg.length;
    const total = ((len + 9 + 63) >> 6) << 6;
    const buf = new Uint8Array(total);
    buf.set(msg);
    buf[len] = 0x80;
    const dv = new DataView(buf.buffer);
    dv.setUint32(total - 8, Math.floor(len / 0x20000000));
    dv.setUint32(total - 4, (len * 8) >>> 0);
    const H = H0.slice();
    for (let off = 0; off < total; off += 64) {
      for (let i = 0; i < 16; i++) W[i] = dv.getInt32(off + 4 * i);
      for (let i = 16; i < 64; i++) {
        const a = W[i - 15], b = W[i - 2];
        const s0 = ((a >>> 7) | (a << 25)) ^ ((a >>> 18) | (a << 14)) ^ (a >>> 3);
        const s1 = ((b >>> 17) | (b << 15)) ^ ((b >>> 19) | (b << 13)) ^ (b >>> 10);
        W[i] = (W[i - 16] + s0 + W[i - 7] + s1) | 0;
      }
      let a = H[0], b = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
      for (let i = 0; i < 64; i++) {
        const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
        const t1 = (h + S1 + ((e & f) ^ (~e & g)) + K[i] + W[i]) | 0;
        const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
        const t2 = (S0 + ((a & b) ^ (a & c) ^ (b & c))) | 0;
        h = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
      }
      H[0] = (H[0] + a) | 0; H[1] = (H[1] + b) | 0; H[2] = (H[2] + c) | 0; H[3] = (H[3] + d) | 0;
      H[4] = (H[4] + e) | 0; H[5] = (H[5] + f) | 0; H[6] = (H[6] + g) | 0; H[7] = (H[7] + h) | 0;
    }
    const out = new Uint8Array(32);
    const odv = new DataView(out.buffer);
    for (let i = 0; i < 8; i++) odv.setInt32(4 * i, H[i]);
    return out;
  };
})();
function kaonaHex(bytes) {
  let s = "";
  for (let i = 0; i < bytes.length; i++) s += (bytes[i] < 16 ? "0" : "") + bytes[i].toString(16);
  return s;
}
function kaonaHmac(keyBytes, msgBytes) {
  let key = keyBytes.length > 64 ? kaonaSha(keyBytes) : keyBytes;
  const ipad = new Uint8Array(64 + msgBytes.length), opad = new Uint8Array(96);
  for (let i = 0; i < 64; i++) { const k = i < key.length ? key[i] : 0; ipad[i] = k ^ 0x36; opad[i] = k ^ 0x5c; }
  ipad.set(msgBytes, 64);
  opad.set(kaonaSha(ipad), 64);
  return kaonaSha(opad);
}
function kaonaSign(secret, method, path, ts, nonce, bodyBytes) {
  const enc = new TextEncoder();
  const canon = [KAONA_SIG_VERSION, method.toUpperCase(), path, ts, nonce, kaonaHex(kaonaSha(bodyBytes))].join(KAONA_NL);
  return kaonaHex(kaonaHmac(enc.encode(secret), enc.encode(canon)));
}
function kaonaSignV2(secret, deviceId, method, path, ts, nonce, bodyBytes) {
  const enc = new TextEncoder();
  const canon = [KAONA_SIG_V2, deviceId, method.toUpperCase(), path, ts, nonce, kaonaHex(kaonaSha(bodyBytes))].join(KAONA_NL);
  return kaonaHex(kaonaHmac(enc.encode(secret), enc.encode(canon)));
}
function kaonaResponseSigV2(secret, deviceId, nonce, status, bodyBytes) {
  const enc = new TextEncoder();
  const canon = [KAONA_RESP_V2, deviceId, nonce, String(status), kaonaHex(kaonaSha(bodyBytes))].join(KAONA_NL);
  return kaonaHex(kaonaHmac(enc.encode(secret), enc.encode(canon)));
}
/*KAONA_SIG_END*/

const ICONS = {
  mic: '<svg class="ico" viewBox="0 0 24 24"><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v4"/></svg>',
  stop: '<svg class="ico" viewBox="0 0 24 24"><rect x="6" y="6" width="12" height="12" rx="2"/></svg>',
  wait: '<svg class="ico" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>',
};
function setMicIcon(name) { document.getElementById("micIcon").innerHTML = ICONS[name]; }
setMicIcon("mic");

// Identité de ce navigateur, reçue à l'inscription. Jamais dans l'adresse de la page.
const CRED_KEY = "kaona_continuity_device_v3";
try {
  localStorage.removeItem("kaona_continuity_token");
  localStorage.removeItem("kaona_continuity_psk_v2");
} catch (e) {}
if (location.hash) history.replaceState(null, "", location.pathname);
let cred = null;
try { cred = JSON.parse(localStorage.getItem(CRED_KEY) || "null"); } catch (e) { cred = null; }

function showEnroll(show) {
  document.getElementById("enrollBox").classList.toggle("hidden", !show);
  document.getElementById("orbWrap").classList.toggle("hidden", show);
  document.getElementById("modes").classList.toggle("hidden", show);
  document.getElementById("forgetBtn").style.display = show ? "none" : "block";
}

function forgetPairing() {
  try { localStorage.removeItem(CRED_KEY); } catch (e) {}
  cred = null;
  showEnroll(true);
}

async function enroll() {
  const code = (document.getElementById("codeInput").value || "").replace(/[^0-9]/g, "");
  if (code.length !== 8) { document.getElementById("pcName").textContent = "Le code compte 8 chiffres"; return; }
  try {
    const r = await fetch("/api/mobile/v3/enroll", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code, device_name: "Navigateur", platform: "web" }),
    });
    const d = await r.json();
    if (r.ok && d.ok && d.device_id && d.secret) {
      cred = { id: d.device_id, secret: d.secret };
      try { localStorage.setItem(CRED_KEY, JSON.stringify(cred)); } catch (e) {}
      document.getElementById("codeInput").value = "";
      showEnroll(false);
      checkPing();
    } else {
      document.getElementById("pcName").textContent = d.detail || "Code refusé";
    }
  } catch (e) {
    document.getElementById("pcName").textContent = "PC hors de portée";
  }
}

// Signe au moment de l'envoi (octets exacts du corps, nonce neuf), puis vérifie la signature de la
// réponse avant d'en lire le contenu.
async function signedFetch(path, method, bodyStr) {
  const bodyBytes = bodyStr ? new TextEncoder().encode(bodyStr) : new Uint8Array(0);
  const ts = String(Math.floor(Date.now() / 1000));
  const rnd = new Uint8Array(16);
  crypto.getRandomValues(rnd);
  const nonce = kaonaHex(rnd);
  const headers = {
    "X-Kaona-Device": cred.id,
    "X-Kaona-Timestamp": ts,
    "X-Kaona-Nonce": nonce,
    "X-Kaona-Signature": kaonaSignV2(cred.secret, cred.id, method, path, ts, nonce, bodyBytes),
  };
  if (bodyStr) headers["Content-Type"] = "application/json";
  const r = await fetch(path, { method, headers, body: bodyStr ? bodyBytes : undefined });
  const raw = new Uint8Array(await r.arrayBuffer());
  let data = {};
  try { data = JSON.parse(new TextDecoder().decode(raw)); } catch (e) { data = {}; }
  if (r.ok) {
    const got = (r.headers.get("X-Kaona-Response-Signature") || "").toLowerCase();
    if (got !== kaonaResponseSigV2(cred.secret, cred.id, nonce, r.status, raw)) {
      return { status: 0, data: { ok: false, reason: "bad_response_signature" } };
    }
  }
  return { status: r.status, data };
}

function rejectMessage(d) {
  if (d && d.reason === "clock_skew") return "L'heure du téléphone diffère de celle du PC : active l'heure automatique";
  if (d && d.reason === "rate_limited") return "Trop d'essais refusés : réessaie dans une minute";
  if (d && d.reason === "bad_response_signature") return "Réponse du PC non authentifiée : ignorée";
  return "Appairage refusé : saisis un nouveau code";
}

let currentMode = "inject_pc";
let mediaRecorder = null;
let chunks = [];
let lastText = "";

function setMode(m) {
  currentMode = m;
  document.querySelectorAll(".mode-btn").forEach(b => b.classList.toggle("active", b.dataset.mode === m));
}

async function checkPing() {
  if (!cred || !cred.id || !cred.secret) {
    document.getElementById("pcName").textContent = "Navigateur non appairé";
    showEnroll(true);
    return;
  }
  showEnroll(false);
  try {
    const res = await signedFetch("/api/mobile/ping", "GET", "");
    if (res.data.ok) {
      document.getElementById("pcName").textContent = "Relié à " + res.data.hostname;
      document.getElementById("statusBadge").textContent = "Connecté";
    } else {
      document.getElementById("pcName").textContent = rejectMessage(res.data);
      if (res.data.reason === "unknown_device") forgetPairing();
    }
  } catch (e) {
    document.getElementById("pcName").textContent = "PC hors de portée Wi-Fi / Tailscale";
  }
}
checkPing();

async function toggleMic() {
  if (mediaRecorder && mediaRecorder.state === "recording") {
    mediaRecorder.stop();
    return;
  }
  if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    document.getElementById("nativeAudioInput").click();
    return;
  }
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    chunks = [];
    mediaRecorder = new MediaRecorder(stream);
    mediaRecorder.ondataavailable = e => { if (e.data.size > 0) chunks.push(e.data); };
    mediaRecorder.onstop = async () => {
      stream.getTracks().forEach(t => t.stop());
      document.getElementById("micBtn").classList.remove("rec");
      setMicIcon("wait");
      document.getElementById("micLabel").textContent = "GPU...";
      const blob = new Blob(chunks, { type: mediaRecorder.mimeType || "audio/webm" });
      await sendBlob(blob, "continuity.webm");
    };
    mediaRecorder.start();
    document.getElementById("micBtn").classList.add("rec");
    setMicIcon("stop");
    document.getElementById("micLabel").textContent = "Stop";
  } catch (err) {
    document.getElementById("nativeAudioInput").click();
  }
}

async function handleNativeFile(ev) {
  const f = ev.target.files && ev.target.files[0];
  if (!f) return;
  setMicIcon("wait");
  document.getElementById("micLabel").textContent = "GPU...";
  await sendBlob(f, f.name || "ios_capture.m4a");
  ev.target.value = "";
}

async function sendBlob(blob, filename) {
  try {
    const buf = await blob.arrayBuffer();
    let binary = "";
    const bytes = new Uint8Array(buf);
    for (let i = 0; i < bytes.byteLength; i++) binary += String.fromCharCode(bytes[i]);
    const b64 = btoa(binary);
    const res = await signedFetch(
      "/api/mobile/continuity",
      "POST",
      JSON.stringify({ audio_base64: b64, filename, action: currentMode })
    );
    const d = res.data;
    if (d.ok) {
      lastText = d.polished_text || d.raw_text || "";
      document.getElementById("resultBox").textContent = lastText;
      document.getElementById("copyBtn").style.display = "block";
      document.getElementById("hintTxt").textContent =
        d.injected_on_pc ? "Collé au curseur sur ton PC (" + d.total_latency_ms + " ms)" :
        d.saved_note ? "Enregistré dans Kaona Memory (" + d.total_latency_ms + " ms)" :
        "Transcrit en " + d.total_latency_ms + " ms";
    } else {
      document.getElementById("resultBox").textContent =
        "Erreur : " + (res.status === 0 || res.status === 401 || res.status === 429 ? rejectMessage(d) : (d.detail || d.reason || "échec"));
    }
  } catch (e) {
    document.getElementById("resultBox").textContent = "Erreur réseau : " + e.message;
  } finally {
    setMicIcon("mic");
    document.getElementById("micLabel").textContent = "Parler";
  }
}

function copyLast() {
  if (lastText && navigator.clipboard) navigator.clipboard.writeText(lastText);
}
</script>
</body>
</html>
"""


class ContinuityInput(BaseModel):
    audio_base64: str
    filename: str = "continuity.m4a"
    action: str = "inject_pc"  # 'inject_pc' | 'save_note' | 'copy_phone'
    language: Optional[str] = None


class MobileTranscribeGatewayInput(BaseModel):
    entry_id: Optional[str] = None
    created_at: Optional[str] = None
    timestamp_ms: Optional[int] = None
    audio_wav_base64: Optional[str] = None
    audio_base64: Optional[str] = None
    raw_text: Optional[str] = None
    polished_override: Optional[str] = None
    skip_llm_polish: bool = False
    llm_provider: Optional[str] = None
    before_text: Optional[str] = None
    after_text: Optional[str] = None
    selected_context: Optional[str] = None
    app_name: str = "iOS Keyboard"
    language: Optional[str] = None


class MobileAgentGatewayInput(BaseModel):
    instruction: str
    source: str = "Kaona Speech iOS (Hey Kaona)"
    language: str = "fr"
    prefer_headless_mcp: bool = True


class MobileDictionaryGatewayInput(BaseModel):
    word: str
    replacement: str
    category: str = "auto_learn"


class MobilePromptArchitectFormatInput(BaseModel):
    raw_text: str
    style: str = "structured"
    agent: str = "antigravity"
    repo_path: Optional[str] = None
    slash_prefix: Optional[str] = None


class MobilePromptArchitectInjectInput(BaseModel):
    prompt_text: str
    target_hwnd: Optional[int] = None
    agent: str = "antigravity"
    repo_path: Optional[str] = None
    delivery_mode: str = "active_window"
    auto_submit: bool = False
    slash_prefix: Optional[str] = None
    source: str = "Prompt Architect iOS"


class MobileHomeArrivalSummaryInput(BaseModel):
    flushed_prompts: int = 0
    upgraded_notes: int = 0
    synced_history: int = 0
    device_name: str = "iPhone"


class MobileEnrollInput(BaseModel):
    code: str
    device_name: str = "Téléphone"
    platform: str = "other"


class MobilePairingGateway:
    """
    Appairage des téléphones et passerelle réseau local.

    - Écoute principale : TLS sur `port` (18768), certificat auto-signé épinglé par les apps
      (empreinte dans le QR Code), un secret par appareil (KAONA-HMAC-V2), réponses signées.
    - Ancienne écoute HTTP sur `legacy_port` (18766), pour les versions déjà publiées des apps
      (KAONA-HMAC-V1, secret unique) : seulement si l'utilisateur l'active
      (`mobile_gateway_legacy_http`), désactivée par défaut.
    """

    def __init__(self, coordinator: Any, port: int = DEFAULT_MOBILE_TLS_PORT, legacy_port: int = DEFAULT_MOBILE_PORT) -> None:
        from .brain.pc_agent import ZeroTrustPcAgent

        self.coordinator = coordinator
        self.port = port
        self.legacy_port = legacy_port
        self._lock = threading.Lock()
        # Secret unique de l'ancien protocole (v1). Ne sert que si l'ancienne écoute est activée.
        self.token: str = ""
        # Appareils vus en v1, suivis par adresse IP (ancien protocole).
        self.paired_devices: List[Dict[str, Any]] = []
        # Appareils inscrits en v3 : {id, secret, name, platform, created_at, last_seen, last_ip}.
        self.devices: List[Dict[str, Any]] = []
        self._failed_auth_by_ip: Dict[str, List[float]] = {}
        self.pc_agent = ZeroTrustPcAgent(coordinator)
        self.tls = GatewayTlsIdentity(PAIRING_FILE.parent / "mobile-gateway-tls")
        self._servers: List[tuple] = []
        # Adresse du dernier QR Code affiché (persistée) : c'est là que les téléphones appairés se connectent.
        self.listen_ip: Optional[str] = None
        self._listening_on: tuple = ()
        self._listening_target: tuple = ()
        self._wanted = False
        self._generation = 0
        self._wake = threading.Event()
        self._lifecycle_lock = threading.RLock()
        # Deux codes, émis ensemble, même durée et mêmes essais : celui de l'app (portée complète)
        # et celui de la page /mic (portée « continuity »).
        self._enroll_code: str = ""
        self._browser_code: str = ""
        self._enroll_expires: float = 0.0
        self._enroll_attempts = 0
        self.verifier = RequestVerifier(lambda: self.token)
        self.device_verifier = DeviceRequestVerifier(self._secret_for_device)
        self._load_or_create_state()

    # --- État persistant ---------------------------------------------------------------------

    def _load_or_create_state(self) -> None:
        PAIRING_FILE.parent.mkdir(parents=True, exist_ok=True)
        if PAIRING_FILE.exists():
            try:
                data = json.loads(PAIRING_FILE.read_text(encoding="utf-8"))
                tok = str(data.get("secret") or "").strip()
                if int(data.get("version") or 0) >= PAIRING_FORMAT_VERSION and len(tok) >= 32:
                    self.token = tok
                    self.paired_devices = list(data.get("paired_devices") or [])
                    self.devices = [d for d in (data.get("devices") or []) if _valid_device_record(d)]
                    listen_ip = str(data.get("listen_ip") or "").strip()
                    self.listen_ip = listen_ip if is_private_listen_address(listen_ip) else None
                    if int(data.get("version") or 0) < PAIRING_FILE_VERSION:
                        self._save_state()
                    return
            except Exception:
                pass
        self.token = secrets.token_urlsafe(32)
        self.paired_devices = []
        self.devices = []
        self._save_state()

    def _save_state(self) -> None:
        try:
            payload = json.dumps(
                {
                    "version": PAIRING_FILE_VERSION,
                    "secret": self.token,
                    "paired_devices": self.paired_devices[-15:],
                    "devices": self.devices[-MAX_DEVICES:],
                    "listen_ip": self.listen_ip or "",
                },
                ensure_ascii=False,
                indent=2,
            ).encode("utf-8")
            write_secure_file(PAIRING_FILE, payload)
        except Exception:
            pass

    def _secret_for_device(self, device_id: str) -> Optional[str]:
        with self._lock:
            for d in self.devices:
                if d.get("id") == device_id and not d.get("revoked"):
                    return str(d.get("secret") or "") or None
        return None

    def _scope_for_device(self, device_id: str) -> str:
        """Portée de l'appareil ; inconnu ou révoqué : la plus étroite."""
        with self._lock:
            for d in self.devices:
                if d.get("id") == device_id and not d.get("revoked"):
                    return _device_scope(d)
        return SCOPE_CONTINUITY

    def fingerprint(self) -> str:
        return self.tls.fingerprint or self.tls.ensure()

    def rotate_token(self) -> Dict[str, Any]:
        """« Tout réinitialiser » : nouveau certificat, appareils révoqués, nouveau secret v1."""
        with self._lock:
            self.token = secrets.token_urlsafe(32)
            self.paired_devices = []
            self.devices = []
            self._enroll_code = ""
            self._browser_code = ""
            self._save_state()
        self.tls.regenerate()
        self.verifier.reset()
        self.device_verifier.reset()
        self._restart_listeners()
        return self.get_pairing_info()

    def rotate_legacy_secret(self) -> None:
        """
        Secret v1 vu en clair (ancien client) : seul ce secret est remplacé. Les appareils v3 et le
        certificat n'en dépendent pas ; une requête HTTP non authentifiée ne doit pas pouvoir les
        révoquer.
        """
        with self._lock:
            self.token = secrets.token_urlsafe(32)
            self.paired_devices = []
            self._save_state()
        self.verifier.reset()

    def revoke_device(self, device_id: str) -> Dict[str, Any]:
        with self._lock:
            before = len(self.devices)
            self.devices = [d for d in self.devices if d.get("id") != device_id]
            if len(self.devices) != before:
                self._save_state()
        return self.get_pairing_info()

    def new_enrollment_code(self) -> Dict[str, Any]:
        with self._lock:
            self._issue_code_locked()
        return self.get_pairing_info()

    def _issue_code_locked(self) -> None:
        self._enroll_code = _new_enroll_code()
        browser = _new_enroll_code()
        while browser == self._enroll_code:
            browser = _new_enroll_code()
        self._browser_code = browser
        self._enroll_expires = time.time() + ENROLL_CODE_TTL_S
        self._enroll_attempts = 0

    def _clear_codes_locked(self) -> None:
        self._enroll_code = ""
        self._browser_code = ""

    def _current_code(self, issue: bool = False) -> tuple:
        """
        (code de l'app, code du navigateur, secondes restantes) ; un code consommé, brûlé ou expiré
        vaut "". `issue` : l'écran d'appairage vient d'être ouvert, les deux codes sont recréés s'il
        en manque un. Le rafraîchissement périodique de l'écran n'en crée jamais : un code brûlé
        (trop d'essais) ou expiré ne revient que sur demande de l'utilisateur.
        """
        with self._lock:
            if time.time() >= self._enroll_expires:
                self._clear_codes_locked()
            if issue and not (self._enroll_code and self._browser_code):
                self._issue_code_locked()
            if not (self._enroll_code or self._browser_code):
                return "", "", 0
            return self._enroll_code, self._browser_code, max(0, int(self._enroll_expires - time.time()))

    def legacy_enabled(self) -> bool:
        try:
            return bool(self.coordinator.db.get_settings().get(LEGACY_SETTING, False))
        except Exception:
            return False

    @staticmethod
    def request_is_signed(request: Request) -> bool:
        """Défense en profondeur : vrai seulement si le middleware a vérifié la signature."""
        return bool(request.scope.get("kaona_signed_ok"))

    def _auth_rate_limited(self, ip: str) -> bool:
        now_ts = time.time()
        with self._lock:
            recent = [t for t in self._failed_auth_by_ip.get(ip, []) if now_ts - t < 60.0]
            self._failed_auth_by_ip[ip] = recent
            return len(recent) >= MAX_AUTH_FAILURES_PER_MINUTE

    def _record_auth_failure(self, ip: str) -> None:
        with self._lock:
            self._failed_auth_by_ip.setdefault(ip, []).append(time.time())

    # --- Inscription d'un appareil (v3) --------------------------------------------------------

    def enroll(self, code: str, device_name: str, platform: str, ip: str) -> tuple:
        """
        Inscrit un appareil avec le code à usage unique affiché sur le PC (jamais dans le QR Code).
        Renvoie (statut HTTP, corps).
        """
        if self._auth_rate_limited(ip):
            return 429, {"ok": False, "reason": "rate_limited", "detail": "Trop d'essais refusés, réessaie dans une minute."}
        # Chiffres ASCII seulement. Un chiffre Unicode passait isdigit(), puis
        # compare_digest levait TypeError (chaîne non ASCII) avant que l'essai soit compté.
        typed = ascii_digits(code)
        scope = ""
        with self._lock:
            active = bool(self._enroll_code or self._browser_code) and time.time() < self._enroll_expires
            if not active:
                self._clear_codes_locked()
                ok = False
                reason = "code_expired"
            else:
                if len(typed) == ENROLL_CODE_DIGITS:
                    app_ok = bool(self._enroll_code) and hmac.compare_digest(typed, self._enroll_code)
                    web_ok = bool(self._browser_code) and hmac.compare_digest(typed, self._browser_code)
                    # La portée vient du code saisi, jamais de `platform` (déclaré par l'appareil).
                    if app_ok:
                        scope = SCOPE_FULL
                        self._enroll_code = ""  # usage unique
                    elif web_ok:
                        scope = SCOPE_CONTINUITY
                        self._browser_code = ""  # usage unique
                ok = bool(scope)
                reason = "ok" if ok else "bad_code"
                if not ok:
                    self._enroll_attempts += 1
                    if self._enroll_attempts >= ENROLL_CODE_MAX_ATTEMPTS:
                        # Trop d'essais : les deux codes sont brûlés, le PC en affichera de nouveaux.
                        self._clear_codes_locked()
            if ok:
                if len([d for d in self.devices if not d.get("revoked")]) >= MAX_DEVICES:
                    return 409, {"ok": False, "reason": "too_many_devices", "detail": "Trop d'appareils appairés : révoque-en un sur le PC."}
                now_str = time.strftime("%d/%m %H:%M")
                device = {
                    "id": secrets.token_hex(16),
                    "secret": secrets.token_urlsafe(32),
                    "name": _clean_label(device_name, "Téléphone"),
                    "platform": platform if platform in _PLATFORMS else "other",
                    "scope": scope,
                    "created_at": now_str,
                    "last_seen": now_str,
                    "last_ip": ip,
                }
                self.devices.append(device)
                self._save_state()
        if not ok:
            self._record_auth_failure(ip)
            detail = "Code expiré : affiche un nouveau code sur le PC." if reason == "code_expired" else "Code incorrect."
            return 401, {"ok": False, "reason": reason, "detail": detail}
        self._wake.set()
        try:
            # Le bureau en fait une notification système à chaque inscription, avec ce
            # que le PC sait lui-même (portée, adresse), pas seulement le nom déclaré.
            self.coordinator.ws_manager.broadcast_threadsafe(
                {
                    "type": "mobile_device_enrolled",
                    "id": device["id"],
                    "name": device["name"],
                    "platform": device["platform"],
                    "scope": scope,
                    "ip": ip,
                }
            )
        except Exception:
            pass
        try:
            ts_hosts = [h for h in discover_host_network_ips()["tailscale_ips"] if is_private_listen_address(h)]
        except Exception:
            ts_hosts = []
        return 200, {
            "ok": True,
            "device_id": device["id"],
            "secret": device["secret"],
            "scope": scope,
            "pc": socket.gethostname().split(".")[0],
            "fingerprint": self.fingerprint(),
            "port": self.port,
            # Repli des apps hors du réseau local : mêmes certificat et port sur ces adresses.
            "tailscale_hosts": ts_hosts,
        }

    def record_device_seen(self, request: Request, label: str = "Mobile") -> None:
        ip = request.client.host if request.client else "unknown"
        device_id = request.scope.get("kaona_device_id")
        now_str = time.strftime("%d/%m %H:%M")
        if device_id:
            with self._lock:
                for d in self.devices:
                    if d.get("id") == device_id:
                        if d.get("last_seen") != now_str or d.get("last_ip") != ip:
                            d["last_seen"] = now_str
                            d["last_ip"] = ip
                            self._save_state()
                        return
            return
        ua = (request.headers.get("user-agent") or "")[:90]
        dev_type = "iPhone / iOS" if ("iPhone" in ua or "iOS" in ua or "Darwin" in ua) else ("Android" if "Android" in ua else label)
        with self._lock:
            for d in self.paired_devices:
                if d.get("ip") == ip:
                    d["last_seen"] = now_str
                    d["device"] = dev_type
                    self._save_state()
                    return
            self.paired_devices.append({"ip": ip, "device": dev_type, "last_seen": now_str})
            self._save_state()

    def get_pairing_info(self, selected_ip: Optional[str] = None, issue_code: bool = False) -> Dict[str, Any]:
        net = discover_host_network_ips()
        candidates = [ip for ip in net["lan_ips"] + net["tailscale_ips"] if is_private_listen_address(ip)]
        # Le QR Code ne propose qu'une adresse privée, et la passerelle écoute sur celle-ci.
        if selected_ip and selected_ip in candidates:
            host_ip = selected_ip
        elif self.listen_ip and self.listen_ip in candidates:
            host_ip = self.listen_ip
        elif net["preferred_ip"] in candidates:
            host_ip = net["preferred_ip"]
        elif candidates:
            host_ip = candidates[0]
        else:
            host_ip = net["preferred_ip"]
        if host_ip in candidates and host_ip != self.listen_ip:
            with self._lock:
                self.listen_ip = host_ip
                self._save_state()
            self._wake.set()  # la surveillance relance l'écoute sur cette adresse
        fp = self.fingerprint()
        code, browser_code, code_ttl = self._current_code(issue=issue_code)
        # Aucun secret dans le QR Code ni dans l'adresse de la page. Le QR porte
        # l'adresse et l'empreinte du certificat ; le code d'inscription est affiché, puis saisi.
        continuity_url = f"https://{host_ip}:{self.port}/mic"
        deeplink_uri = (
            f"kaonaspeech://pair?v={PAIRING_LINK_VERSION}&host={quote(host_ip)}&port={self.port}"
            f"&fp={fp}&pc={quote(net['hostname'])}"
        )
        legacy = self.legacy_enabled()
        info: Dict[str, Any] = {
            "enabled": bool(self._wanted or self.is_running()),
            "listening_on": list(self._listening_on),
            "port": self.port,
            "hostname": net["hostname"],
            "selected_ip": host_ip,
            "lan_ips": net["lan_ips"],
            "tailscale_ips": net["tailscale_ips"],
            "continuity_url": continuity_url,
            "deeplink_uri": deeplink_uri,
            "fingerprint": fp,
            "fingerprint_short": format_fingerprint_short(fp),
            "enrollment_code": code,
            # Code de la page /mic (navigateur) : l'appareil n'aura que /ping et /continuity.
            "browser_enrollment_code": browser_code,
            "enrollment_expires_in": code_ttl,
            "qr_continuity_svg": _render_qr_svg(continuity_url),
            "qr_native_svg": _render_qr_svg(deeplink_uri),
            "devices": [
                {
                    **{k: d.get(k, "") for k in ("id", "name", "platform", "created_at", "last_seen", "last_ip")},
                    "scope": _device_scope(d),
                }
                for d in self.devices
                if not d.get("revoked")
            ],
            "legacy_enabled": legacy,
            "legacy_port": self.legacy_port,
            "legacy_devices": list(self.paired_devices),
            "remote_submit_enabled": self._remote_submit_enabled(),
        }
        if legacy:
            # Ancien format, pour les versions publiées des apps : HTTP en clair, secret dans le lien.
            # Affiché seulement si l'utilisateur a réactivé l'ancienne écoute, avec un avertissement.
            legacy_uri = (
                f"kaonaspeech://pair?v={PAIRING_FORMAT_VERSION}&host={quote(host_ip)}&port={self.legacy_port}"
                f"&psk={quote(self.token)}&pc={quote(net['hostname'])}"
            )
            info["legacy_deeplink_uri"] = legacy_uri
            info["qr_legacy_svg"] = _render_qr_svg(legacy_uri)
        return info

    def _remote_submit_enabled(self) -> bool:
        try:
            return bool(self.coordinator.db.get_settings().get("mobile_remote_submit_enabled", False))
        except Exception:
            return False

    # --- Écoute ------------------------------------------------------------------------------

    def is_running(self) -> bool:
        for kind, server, thread, _ in self._servers:
            if kind == "tls" and thread.is_alive() and not server.should_exit:
                return True
        return False

    def start(self) -> None:
        """Active la passerelle. L'écoute est ouverte par un fil de surveillance (aucun blocage ici)."""
        with self._lock:
            if self._wanted:
                return
            self._wanted = True
            self._generation += 1
            gen = self._generation
        self._wake.set()
        threading.Thread(target=self._monitor_loop, args=(gen,), name="KaonaMobileGatewayNet", daemon=True).start()

    def stop(self) -> None:
        with self._lock:
            self._wanted = False
            self._generation += 1
        self._wake.set()
        for _, server, _, _ in list(self._servers):
            server.should_exit = True

    def _restart_listeners(self) -> None:
        """Force la relance (nouveau certificat, ancienne écoute activée ou coupée)."""
        with self._lifecycle_lock:
            self._listening_target = ()
        self._wake.set()

    def _monitor_loop(self, gen: int) -> None:
        """Ouvre l'écoute, puis la recalcule toutes les NETWORK_RECHECK_SECONDS ou à la demande."""
        while True:
            with self._lock:
                if gen != self._generation:
                    break
            self._wake.clear()
            try:
                self._apply_listen_addresses()
            except Exception:
                pass
            self._wake.wait(NETWORK_RECHECK_SECONDS)
        with self._lifecycle_lock:
            if not self._wanted:
                self._stop_server_locked()

    def _apply_listen_addresses(self) -> None:
        """
        Met l'écoute en accord avec le réseau actuel et l'état TLS / ancienne écoute.

        Changement de réseau : si l'adresse appairée disparaît, `choose_listen_addresses` retombe sur les
        adresses privées actuelles et l'écoute est relancée dessus ; une adresse disparue n'est jamais gardée.
        """
        with self._lifecycle_lock:
            if not self._wanted:
                self._stop_server_locked()
                return
            net = discover_host_network_ips()
            addresses = tuple(choose_listen_addresses(self.listen_ip, net["lan_ips"] + net["tailscale_ips"]))
            legacy = self.legacy_enabled()
            fp = self.fingerprint()
            desired = (addresses, legacy, fp)
            if addresses and desired == self._listening_target and self.is_running():
                return
            self._stop_server_locked()
            if not addresses:
                return
            socks, bound = _bind_listen_sockets(list(addresses), self.port)
            if not socks:
                return
            self._launch(
                "tls",
                socks,
                ssl_certfile=str(self.tls.cert_path),
                ssl_keyfile=str(self.tls.key_path),
                ssl_ciphers=TLS_CIPHERS,
            )
            if legacy:
                legacy_socks, _ = _bind_listen_sockets(list(addresses), self.legacy_port)
                if legacy_socks:
                    self._launch("legacy", legacy_socks)
            self._listening_target = desired
            self._listening_on = tuple(bound)

    def _launch(self, kind: str, socks: List[socket.socket], **ssl_kwargs: Any) -> None:
        # `host` n'est qu'une valeur inerte : uvicorn sert uniquement les sockets ouverts par nous.
        cfg = uvicorn.Config(
            self._build_gateway_app(tls=(kind == "tls")),
            host="127.0.0.1",
            port=self.port if kind == "tls" else self.legacy_port,
            log_level="warning",
            access_log=False,
            timeout_graceful_shutdown=5,
            **ssl_kwargs,
        )
        server = uvicorn.Server(cfg)

        def _run() -> None:
            try:
                asyncio.run(server.serve(sockets=socks))
            except Exception:
                pass

        t = threading.Thread(target=_run, name=f"KaonaMobileGateway-{kind}", daemon=True)
        self._servers.append((kind, server, t, socks))
        t.start()

    def _stop_server_locked(self) -> None:
        servers = list(self._servers)
        self._servers = []
        self._listening_on = ()
        self._listening_target = ()
        for _, server, _, _ in servers:
            server.should_exit = True
        for _, _, thread, socks in servers:
            if thread is not threading.current_thread():
                thread.join(timeout=_SERVER_STOP_TIMEOUT_S)
            for sock in socks:
                try:
                    sock.close()
                except OSError:
                    pass

    # --- Applications ------------------------------------------------------------------------

    def _build_gateway_app(self, tls: bool = True) -> FastAPI:
        """
        `tls=True` : application servie en TLS (port 18768) ; elle n'accepte que les appareils
        inscrits (KAONA-HMAC-V2), sert l'inscription et la page `/mic`.
        `tls=False` : ancienne application HTTP (port 18766), KAONA-HMAC-V1 seulement, sans page.
        """
        gw = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
        gw.add_middleware(_SignedMobileRequestMiddleware, gateway=self, mode="v2" if tls else "v1")
        parent = self

        if tls:

            @gw.get("/mic", response_class=HTMLResponse)
            async def serve_continuity_pwa():
                return HTMLResponse(
                    CONTINUITY_MIC_HTML,
                    headers={"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer"},
                )

            @gw.post("/api/mobile/v3/enroll")
            async def mobile_enroll(payload: MobileEnrollInput, request: Request):
                ip = request.client.host if request.client else "unknown"
                status, body = parent.enroll(payload.code, payload.device_name, payload.platform, ip)
                return JSONResponse(body, status_code=status, headers={"Cache-Control": "no-store"})

        @gw.get("/api/health")
        async def mobile_health():
            # Sans authentification : ni nom du PC ni autre détail.
            return {"ok": True, "service": "kaona-mobile-gateway", "tls": tls}

        @gw.get("/api/mobile/ping")
        async def mobile_ping(
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                return JSONResponse({"ok": False, "reason": "unauthorized"}, status_code=401)
            parent.record_device_seen(request)
            return {"ok": True, "hostname": socket.gethostname().split(".")[0], "port": parent.port}

        @gw.post("/api/mobile/continuity")
        async def mobile_continuity_transcribe(
            payload: ContinuityInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton d'appairage mobile invalide.")
            parent.record_device_seen(request, label="Continuity Mic")

            from .audio.storage_manager import DATA_DIR, load_audio_16k_any

            t0 = time.perf_counter()
            raw_bytes = base64.b64decode(payload.audio_base64)
            ext = Path(payload.filename or "continuity.m4a").suffix.lower() or ".m4a"
            tmp_f = DATA_DIR / "url_import_tmp" / f"cont_{int(time.time() * 1000)}_{secrets.token_hex(4)}{ext}"
            tmp_f.parent.mkdir(parents=True, exist_ok=True)
            try:
                tmp_f.write_bytes(raw_bytes)
                audio_16k = await asyncio.to_thread(load_audio_16k_any, tmp_f)
            finally:
                tmp_f.unlink(missing_ok=True)

            if audio_16k.size < 1600:
                return {"ok": False, "reason": "too_short"}

            coord = parent.coordinator
            settings = coord.db.get_settings()
            api_keys = coord.db.get_api_keys()
            d_items = coord.db.list_dictionary()
            snippets = coord.db.list_snippets()
            profiles = coord.db.list_style_profiles()

            if settings.get("studio_voice_enabled", False) and hasattr(coord, "studio_voice"):
                audio_16k, _ = await asyncio.to_thread(
                    coord.studio_voice.enhance_16k,
                    audio_16k,
                    float(settings.get("studio_voice_strength", 0.85)),
                    "Continuity Mic",
                )

            raw_text, asr_ms = await asyncio.to_thread(
                coord.whisper.transcribe,
                audio_16k,
                d_items,
                payload.language or settings.get("whisper_language", "fr+en"),
                [],
            )
            if not raw_text or not raw_text.strip():
                return {"ok": False, "reason": "empty_speech"}

            ext_win = coord.last_external_win_info or {"app_name": "Continuity Mic", "app_exe": "", "window_title": ""}
            style_prof = profiles[0] if profiles else {"id": "default"}
            polished, llm_ms, prov_used, model_used, _ = await asyncio.to_thread(
                coord.llm.polish,
                raw_text,
                None,
                d_items,
                snippets,
                style_prof,
                ext_win,
                settings,
                api_keys,
            )
            final_text = (polished or raw_text).strip()
            total_ms = int((time.perf_counter() - t0) * 1000)

            injected_on_pc = False
            saved_note = False
            if payload.action == "inject_pc":
                from .osbind import inject_text_at_cursor

                inj = await asyncio.to_thread(
                    inject_text_at_cursor,
                    final_text,
                    ext_win.get("hwnd"),
                    False,
                )
                injected_on_pc = bool(inj.get("injected", True)) if isinstance(inj, dict) else bool(inj)
            elif payload.action == "save_note":
                title_preview = " ".join(final_text.split()[:7]) + ("…" if len(final_text.split()) > 7 else "")
                note = coord.db.create_note(title=f"Continuity : {title_preview}", content=final_text)
                if hasattr(coord, "memory"):
                    coord.memory.upsert_single_item(
                        kind="note",
                        source_id=note["id"],
                        timestamp_ms=int(note.get("timestamp_ms") or 0),
                        title=note["title"],
                        body=final_text,
                        device_badge="Continuity Mic",
                    )
                saved_note = True

            entry = coord.db.add_history_entry(
                {
                    "raw_text": raw_text,
                    "polished_text": final_text,
                    "mode": "hands_free",
                    "pipeline_mode": settings.get("pipeline_mode", "hybrid_turbo"),
                    "llm_provider": prov_used,
                    "llm_model": model_used,
                    "app_name": "Continuity Mic",
                    "app_exe": "continuity_mobile",
                    "window_title": ext_win.get("window_title") or "Continuity Mic",
                    "style_id": style_prof.get("id", "default"),
                    "audio_path": None,
                    "duration_sec": round(audio_16k.size / 16000.0, 2),
                    "asr_latency_ms": asr_ms,
                    "llm_latency_ms": llm_ms,
                    "total_latency_ms": total_ms,
                    "status": "success",
                }
            )
            if hasattr(coord, "memory"):
                coord.memory.upsert_single_item(
                    kind="dictation",
                    source_id=entry["id"],
                    timestamp_ms=int(entry.get("timestamp_ms") or 0),
                    title="Continuity Mic",
                    body=final_text,
                    device_badge="Mobile",
                )
            coord.ws_manager.broadcast_threadsafe({"type": "history_updated", "entry": entry})
            return {
                "ok": True,
                "raw_text": raw_text,
                "polished_text": final_text,
                "injected_on_pc": injected_on_pc,
                "saved_note": saved_note,
                "total_latency_ms": total_ms,
            }

        @gw.post("/api/mobile/transcribe")
        async def mobile_keyboard_transcribe(
            payload: MobileTranscribeGatewayInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label=payload.app_name)
            return await parent.coordinator.handle_mobile_transcribe_dict(payload.model_dump())

        @gw.post("/api/mobile/history-sync")
        async def mobile_history_sync(
            payload: MobileTranscribeGatewayInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label=payload.app_name)
            dump = payload.model_dump()
            dump["skip_llm_polish"] = True
            return await parent.coordinator.handle_mobile_transcribe_dict(dump)

        @gw.post("/api/mobile/dictionary")
        async def mobile_upsert_dictionary(
            payload: MobileDictionaryGatewayInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label="Mobile Auto-Learn")
            word = payload.word.strip()
            repl = payload.replacement.strip()
            if not word or not repl:
                raise HTTPException(status_code=400, detail="word et replacement requis.")
            saved = parent.coordinator.db.upsert_dictionary_word(
                word=word,
                replacement=repl,
                category=payload.category or "auto_learn",
                source="auto_learned",
            )
            parent.coordinator.ws_manager.broadcast_threadsafe({"type": "dictionary_updated", "item": saved})
            return {"ok": True, "item": saved}

        @gw.post("/api/mobile/agent")
        async def mobile_pc_agent_execute(
            payload: MobileAgentGatewayInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Requête mobile non signée.")

            parent.record_device_seen(request, label=payload.source or "Hey Kaona iOS")
            return await asyncio.to_thread(
                parent.pc_agent.execute_instruction,
                payload.instruction,
                payload.language,
                payload.source,
            )

        @gw.get("/api/mobile/agent/logs")
        async def mobile_pc_agent_logs(
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            return {"ok": True, "logs": list(parent.pc_agent.recent_logs)}

        @gw.get("/api/mobile/prompt-architect/targets")
        async def mobile_prompt_architect_targets(
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label="Prompt Architect iOS")
            return await asyncio.to_thread(parent.pc_agent.list_prompt_architect_targets)

        @gw.post("/api/mobile/prompt-architect/format")
        async def mobile_prompt_architect_format(
            payload: MobilePromptArchitectFormatInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label="Prompt Architect iOS")
            return await asyncio.to_thread(
                parent.pc_agent.format_prompt_architect,
                payload.raw_text,
                payload.style,
                payload.agent,
                payload.repo_path,
                payload.slash_prefix,
            )

        @gw.post("/api/mobile/prompt-architect/inject")
        async def mobile_prompt_architect_inject(
            payload: MobilePromptArchitectInjectInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label=payload.source or "Prompt Architect iOS")
            return await asyncio.to_thread(
                parent.pc_agent.inject_prompt_architect,
                payload.prompt_text,
                payload.target_hwnd,
                payload.agent,
                payload.repo_path,
                payload.delivery_mode,
                payload.auto_submit,
                payload.slash_prefix,
                payload.source,
            )

        @gw.post("/api/mobile/home-arrival-summary")
        async def mobile_home_arrival_summary(
            payload: MobileHomeArrivalSummaryInput,
            request: Request,
            x_kaona_mobile_token: Optional[str] = Header(default=None),
            authorization: Optional[str] = Header(default=None),
        ):
            if not parent.request_is_signed(request):
                raise HTTPException(status_code=401, detail="Jeton mobile invalide.")
            parent.record_device_seen(request, label=payload.device_name or "Auto-Flush iOS")

            parts: List[str] = []
            if payload.flushed_prompts > 0:
                parts.append(f"{payload.flushed_prompts} prompt(s) injecte(s)")
            if payload.upgraded_notes > 0:
                parts.append(f"{payload.upgraded_notes} note(s) affinee(s) sur le moteur PC local")
            if payload.synced_history > 0:
                parts.append(f"{payload.synced_history} dictee(s) synchronisee(s)")
            summary_msg = " · ".join(parts) if parts else "Synchronisation Wi-Fi Maison terminee"

            # The dashboard shows it as a system notification (Electron): no PowerShell toast
            # any more. The old code also broadcast through a missing attribute.
            try:
                parent.coordinator.ws_manager.broadcast_threadsafe(
                    {
                        "type": "mobile_home_autoflush",
                        "device": payload.device_name,
                        "flushed_prompts": payload.flushed_prompts,
                        "upgraded_notes": payload.upgraded_notes,
                        "synced_history": payload.synced_history,
                        "summary": summary_msg,
                    }
                )
            except Exception:
                pass

            return {"ok": True, "summary": summary_msg}

        if not tls:
            # L'agent PC et Prompt Architect ne sont jamais servis en HTTP clair (le
            # middleware les refuse déjà avant toute signature ; ici, ils n'existent même pas).
            gw.router.routes = [
                r for r in gw.router.routes if not str(getattr(r, "path", "")).startswith(_PC_CONTROL_PREFIXES)
            ]
        return gw


class _SignedMobileRequestMiddleware:
    """
    Toute route `/api/mobile/*` exige une requête signée (voir `mobile_signing.py`) :
    - mode "v2" (écoute TLS) : appareil inscrit, KAONA-HMAC-V2 ; seule l'inscription est ouverte ;
    - mode "v1" (ancienne écoute HTTP) : secret unique, KAONA-HMAC-V1.
    Avant de lire le corps : en-têtes, appareil connu et taille annoncée. Le corps est
    lu ici une seule fois, avec un plafond par route, pour vérifier son empreinte avant toute
    validation. Une réponse à une requête authentifiée porte X-Kaona-Response-Signature.
    """

    def __init__(self, app: Any, gateway: "MobilePairingGateway", mode: str = "v2") -> None:
        self.app = app
        self.gateway = gateway
        self.mode = mode

    async def __call__(self, scope: Dict[str, Any], receive: Callable, send: Callable) -> None:
        path = str(scope.get("path") or "")
        if scope.get("type") != "http" or not path.startswith("/api/mobile/"):
            await self.app(scope, receive, send)
            return

        gw = self.gateway
        client = scope.get("client")
        ip = client[0] if client else "unknown"
        headers = headers_from_scope(scope)
        limit = _body_limit(path)

        declared = (headers.get("content-length") or "").strip()
        declared_len = parse_ascii_uint(declared) if declared else 0
        if declared_len is None or declared_len > limit:
            await self._reject(scope, receive, send, 413, "too_large", "Requête trop volumineuse.")
            return

        if self.mode == "v2" and path == ENROLL_PATH:
            # Seule route sans signature : le code saisi fait foi (plafond, essais et limite par IP).
            body = await self._read_body(scope, receive, send, limit)
            if body is None:
                return
            await self.app(scope, _replay(body, receive), send)
            return

        if self.mode == "v1":
            if legacy_secret_presented(headers, gw.token):
                # Un client envoie le secret actuel en clair : il est considéré comme compromis.
                gw.rotate_legacy_secret()
                await self._reject(scope, receive, send, 401, "secret_rotated", "Secret envoyé en clair : il a été remplacé. Rescanne le QR Code.")
                return
            if path.startswith(_PC_CONTROL_PREFIXES):
                # Piloter le PC (agent, Prompt Architect) jamais en HTTP clair.
                await self._reject(scope, receive, send, 403, "tls_required", _REJECT_DETAIL["tls_required"])
                return
            verifier = gw.verifier
        else:
            if not headers.get(HEADER_DEVICE) and headers.get("x-kaona-signature"):
                # App appairée avec l'ancien format : elle doit se réappairer (QR Code v3).
                await self._reject(scope, receive, send, 401, "pairing_upgrade_required", _REJECT_DETAIL["pairing_upgrade_required"])
                return
            verifier = gw.device_verifier

        # Sans signature (ex. ancienne version de l'app) : refus immédiat, sans lire le corps et
        # sans compter dans la limite, pour ne pas bloquer un téléphone déjà mis à jour.
        pre_ok, pre_reason = verifier.precheck(headers)
        if not pre_ok and pre_reason == "unsigned":
            await self._reject(scope, receive, send, 401, pre_reason, _REJECT_DETAIL[pre_reason])
            return
        if gw._auth_rate_limited(ip):
            await self._reject(scope, receive, send, 429, "rate_limited", "Trop de tentatives invalides, réessaie dans une minute.")
            return
        if not pre_ok:
            gw._record_auth_failure(ip)
            await self._reject(scope, receive, send, 401, pre_reason, _REJECT_DETAIL.get(pre_reason, "Requête refusée."))
            return

        body = await self._read_body(scope, receive, send, limit)
        if body is None:
            return

        ok, reason = verifier.verify(str(scope.get("method") or "GET"), request_path(scope), headers, body)
        if not ok:
            gw._record_auth_failure(ip)
            await self._reject(scope, receive, send, 401, reason, _REJECT_DETAIL.get(reason, "Requête refusée."))
            return

        nonce = (headers.get("x-kaona-nonce") or "").strip()
        if self.mode == "v2":
            device_id = (headers.get(HEADER_DEVICE) or "").strip().lower()
            if gw._scope_for_device(device_id) != SCOPE_FULL and path not in CONTINUITY_SCOPE_PATHS:
                # Appareil inscrit par le navigateur (sans épinglage possible).
                # 403 et non 401 : les apps oublient leur appairage sur un 401 `unknown_device`.
                await self._reject(scope, receive, send, 403, "scope_denied", _REJECT_DETAIL["scope_denied"])
                return
            secret = gw._secret_for_device(device_id) or ""
            scope["kaona_device_id"] = device_id
        else:
            device_id = None
            secret = gw.token
        scope["kaona_signed_ok"] = True
        await self.app(scope, _replay(body, receive), _signing_send(send, secret, nonce, device_id))

    async def _read_body(self, scope: Dict[str, Any], receive: Callable, send: Callable, limit: int) -> Optional[bytes]:
        chunks: List[bytes] = []
        size = 0
        more = True
        while more:
            message = await receive()
            if message.get("type") == "http.disconnect":
                return None
            part = message.get("body", b"") or b""
            size += len(part)
            if size > limit:
                await self._reject(scope, receive, send, 413, "too_large", "Requête trop volumineuse.")
                return None
            chunks.append(part)
            more = bool(message.get("more_body", False))
        return b"".join(chunks)

    @staticmethod
    async def _reject(scope: Dict[str, Any], receive: Callable, send: Callable, status: int, reason: str, detail: str) -> None:
        payload: Dict[str, Any] = {"ok": False, "reason": reason, "detail": detail}
        if reason == "clock_skew":
            payload["server_time"] = int(time.time())
        await JSONResponse(payload, status_code=status)(scope, receive, send)


def _body_limit(path: str) -> int:
    if path == ENROLL_PATH:
        return MAX_ENROLL_BODY_BYTES
    if path in _AUDIO_ROUTES:
        return MAX_SIGNED_BODY_BYTES
    return MAX_PLAIN_BODY_BYTES


def _replay(body: bytes, receive: Callable) -> Callable:
    delivered = False

    async def replay_receive() -> Dict[str, Any]:
        nonlocal delivered
        if not delivered:
            delivered = True
            return {"type": "http.request", "body": body, "more_body": False}
        return await receive()

    return replay_receive


def _signing_send(send: Callable, secret: str, nonce: str, device_id: Optional[str]) -> Callable:
    """Garde la réponse en mémoire (JSON court), la signe, puis l'envoie avec l'en-tête de signature."""
    start: Dict[str, Any] = {}
    parts: List[bytes] = []

    async def signing_send(message: Dict[str, Any]) -> None:
        kind = message.get("type")
        if kind == "http.response.start":
            start.update(message)
            return
        if kind != "http.response.body":
            await send(message)
            return
        parts.append(message.get("body", b"") or b"")
        if message.get("more_body", False):
            return
        body = b"".join(parts)
        status = int(start.get("status", 200))
        sig = sign_response(secret, nonce, status, body, device_id)
        headers = [
            (k, v)
            for k, v in (start.get("headers") or [])
            if k.lower() not in (b"content-length", HEADER_RESP_SIG.encode("latin-1"))
        ]
        headers.append((b"content-length", str(len(body)).encode("latin-1")))
        headers.append((HEADER_RESP_SIG.encode("latin-1"), sig.encode("latin-1")))
        headers.append((b"cache-control", b"no-store"))
        await send({"type": "http.response.start", "status": status, "headers": headers})
        await send({"type": "http.response.body", "body": body, "more_body": False})

    return signing_send


def _new_enroll_code() -> str:
    return f"{secrets.randbelow(10 ** ENROLL_CODE_DIGITS):0{ENROLL_CODE_DIGITS}d}"


def _device_scope(d: Dict[str, Any]) -> str:
    """
    Portée enregistrée. Un appareil inscrit avant l'arrivée des portées n'en a pas : celui de la page
    /mic (`platform` "web") est restreint ; les autres gardent la portée complète.
    """
    scope = d.get("scope")
    if scope in _SCOPES:
        return str(scope)
    return SCOPE_CONTINUITY if d.get("platform") == "web" else SCOPE_FULL


def _valid_device_record(d: Any) -> bool:
    return (
        isinstance(d, dict)
        and isinstance(d.get("id"), str)
        and DEVICE_ID_RE.match(d["id"]) is not None
        and isinstance(d.get("secret"), str)
        and len(d["secret"]) >= 32
    )


def _clean_label(value: Any, fallback: str) -> str:
    text = "".join(ch for ch in str(value or "") if ch.isprintable()).strip()
    return text[:60] or fallback
