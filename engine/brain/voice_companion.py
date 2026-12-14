import asyncio
import base64
import io
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import threading
import time
import uuid
from typing import Any, Callable, Dict, List, Optional, Tuple

import aiohttp
import aiohttp.connector
import edge_tts
import httpx
import websockets

from ..storage.db import DEFAULT_OLLAMA_MODEL

# Force IPv4 on aiohttp.connector.TCPConnector to avoid Windows IPv6 7-second fallback delay
_orig_tcp_init = aiohttp.connector.TCPConnector.__init__


def _ipv4_tcp_init(self: Any, *args: Any, **kwargs: Any) -> None:
    kwargs["family"] = socket.AF_INET
    _orig_tcp_init(self, *args, **kwargs)


aiohttp.connector.TCPConnector.__init__ = _ipv4_tcp_init  # type: ignore[method-assign]


VOICE_PRESETS: List[Dict[str, str]] = [
    # --- 1. VOIX FÉMININES OFFICIELLES ANTIGRAVITY 2.0 & GEMINI LIVE (EN PREMIER — FOLA PAR DÉFAUT) ---
    {
        "id": "gemini:Fola",
        "name": "Fola (Par défaut • Officielle Antigravity) — Claire, Amicale & Spontanée (~350 ms)",
        "gender": "Féminin",
        "description": "Voix féminine officielle par défaut d'Antigravity Start Voice Mode (« Clear and friendly » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
    },
    {
        "id": "gemini:Tari",
        "name": "Tari (Officielle Antigravity) — Fluide, Naturelle & Complice (Smooth & Natural)",
        "gender": "Féminin",
        "description": "Voix féminine officielle d'Antigravity Start Voice Mode (« Smooth and natural » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
    },
    {
        "id": "gemini:Cleo",
        "name": "Cleo (Officielle Antigravity) — Chaleureuse, Engageante & Vivante (Warm & Engaging)",
        "gender": "Féminin",
        "description": "Voix féminine officielle d'Antigravity Start Voice Mode (« Warm and engaging » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
    },
    {
        "id": "gemini:Lora",
        "name": "Lora (Officielle Antigravity) — Lumineuse, Fluide & Expressive (Bright & Expressive)",
        "gender": "Féminin",
        "description": "Voix féminine officielle d'Antigravity Start Voice Mode (« Bright and expressive » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
    },
    {
        "id": "gemini:Aoede",
        "name": "Aoede (Gemini Live) — Féminine Naturelle, Vive & Réactive",
        "gender": "Féminin",
        "description": "Voix féminine classique de Gemini Live : aérée, spontanée et nette.",
    },
    {
        "id": "gemini:Zephyr",
        "name": "Zephyr (Gemini Live) — Féminine Claire, Lumineuse & Spontanée (Attaque Nette)",
        "gender": "Féminin",
        "description": "Voix féminine phare de Gemini Live : attaque vocale très franche, claire et naturelle dès le premier mot.",
    },
    {
        "id": "gemini:Kore",
        "name": "Kore (Gemini Live) — Féminine Ferme, Précise & Architecte Tech",
        "gender": "Féminin",
        "description": "Voix féminine articulée, incisive et directe pour le pair-programming.",
    },
    {
        "id": "gemini:Autonoe",
        "name": "Autonoe — Féminine Franche, Cristalline & Articulée (Dynamique & Directe)",
        "gender": "Féminin",
        "description": "Timbre féminin limpide, vif et précis, sans aucun soupir ni traînée vocale en début de phrase.",
    },
    {
        "id": "gemini:Erinome",
        "name": "Erinome — Féminine Précise, Fluide & Naturelle (Diction Très Propre)",
        "gender": "Féminin",
        "description": "Voix féminine posée mais très nette, idéale pour des échanges fluides et articulés.",
    },
    {
        "id": "gemini:Laomedeia",
        "name": "Laomedeia — Féminine Pétillante, Spontanée & Complice (Rythme Vivant)",
        "gender": "Féminin",
        "description": "Voix féminine dynamique, souriante et très réactive avec un rythme oral naturel.",
    },
    {
        "id": "gemini:Pulcherrima",
        "name": "Pulcherrima — Féminine Affirmée, Directe & Expressive",
        "gender": "Féminin",
        "description": "Projection vocale féminine franche et directe dès la première syllabe.",
    },
    {
        "id": "gemini:Umbriel",
        "name": "Umbriel — Féminine Décontractée, Fluide & Moderne",
        "gender": "Féminin",
        "description": "Voix féminine naturelle du quotidien, souple et sans artifice.",
    },
    {
        "id": "gemini:Sulafat",
        "name": "Sulafat — Féminine Douce & Chaleureuse",
        "gender": "Féminin",
        "description": "Timbre féminin chaud, rond et apaisant.",
    },
    {
        "id": "gemini:Vindemiatrix",
        "name": "Vindemiatrix — Féminine Calme & Intime",
        "gender": "Féminin",
        "description": "Voix féminine calme et détendue, idéale pour de longs appels.",
    },
    {
        "id": "gemini:Despina",
        "name": "Despina — Féminine Ronde, Fluide & Chaleureuse",
        "gender": "Féminin",
        "description": "Voix féminine souple, naturelle et très agréable à l'écoute.",
    },
    {
        "id": "gemini:Callirrhoe",
        "name": "Callirrhoe — Féminine Décontractée & Naturelle (Chill)",
        "gender": "Féminin",
        "description": "Voix féminine spontanée, posée et sans effet « présentatrice ».",
    },
    {
        "id": "gemini:Gacrux",
        "name": "Gacrux — Féminine Grave, Mature & Profonde (Contralto)",
        "gender": "Féminin",
        "description": "Tessiture féminine plus basse (contralto), posée et très reposante pour l'oreille.",
    },
    {
        "id": "gemini:Achernar",
        "name": "Achernar — Féminine Aérienne & Délicate",
        "gender": "Féminin",
        "description": "Voix féminine légère et délicate avec une grande proximité micro.",
    },
    {
        "id": "gemini:Leda",
        "name": "Leda — Féminine Douce, Jeune & Spontanée",
        "gender": "Féminin",
        "description": "Voix féminine naturelle et complice.",
    },
    {
        "id": "grok:Ara",
        "name": "Ara — Voix Féminine Officielle xAI Grok",
        "gender": "Féminin",
        "description": "La voix féminine emblématique de Grok (via wss://api.x.ai/v1/realtime si XAI_API_KEY est renseignée).",
    },
    {
        "id": "grok:Eve",
        "name": "Eve — Voix Féminine Posée xAI Grok",
        "gender": "Féminin",
        "description": "Voix féminine posée et expressive de Grok xAI.",
    },
    {
        "id": "en-US-AvaMultilingualNeural",
        "name": "Ava Multilingual HD (Modèle Neural) — Féminine Moderne FR/EN",
        "gender": "Féminin",
        "description": "Modèle neuronal multilingue phare : français + franglais naturel, attaque immédiate.",
    },
    {
        "id": "en-US-EmmaMultilingualNeural",
        "name": "Emma Multilingual HD (Modèle Neural) — Féminine Claire & Fluide FR/EN",
        "gender": "Féminin",
        "description": "Voix féminine multilingue douce, claire et parfaitement articulée en français comme en anglais.",
    },
    {
        "id": "de-DE-SeraphinaMultilingualNeural",
        "name": "Seraphina Multilingual HD (Modèle Neural) — Féminine Européenne Chaleureuse",
        "gender": "Féminin",
        "description": "Modèle neuronal multilingue européen au timbre féminin riche, franc et naturel en français.",
    },
    {
        "id": "fr-FR-DeniseNeural",
        "name": "Denise HD (Française Native) — Féminine Claire, Vive & Directe",
        "gender": "Féminin",
        "description": "Voix féminine française emblématique : diction impeccable et nette.",
    },
    {
        "id": "fr-CH-ArianeNeural",
        "name": "Ariane HD (Francophone) — Féminine Posée, Nette & Naturelle",
        "gender": "Féminin",
        "description": "Voix féminine francophone très claire, calme et naturelle.",
    },
    {
        "id": "fr-FR-VivienneMultilingualNeural",
        "name": "Vivienne Multilingual HD — Féminine Francophone FR/EN",
        "gender": "Féminin",
        "description": "Voix neuronale multilingue féminine française.",
    },
    # --- 2. VOIX MASCULINES VÉRIFIÉES (BARYTON & GRAVE 110–150 Hz — EN DEUXIÈME OPTION) ---
    {
        "id": "gemini:Iapetus",
        "name": "Iapetus (Baryton 128 Hz) — Masculin Assuré, Clair & Direct",
        "gender": "Masculin",
        "description": "Vraie voix masculine baryton (~128 Hz) : franche, articulée et directe en français (idéale pour l'Intervenant B en Table Ronde).",
    },
    {
        "id": "gemini:Algieba",
        "name": "Algieba (Baryton-Basse 110 Hz) — Masculin Profond, Grave & Posé",
        "gender": "Masculin",
        "description": "Voix masculine la plus grave et profonde de Gemini Live (~110 Hz) : timbre studio velouté et posé.",
    },
    {
        "id": "gemini:Enceladus",
        "name": "Enceladus (Baryton 132 Hz) — Masculin Chaleureux, Posé & Proche Micro",
        "gender": "Masculin",
        "description": "Voix masculine naturelle (~132 Hz), douce, posée et proche du micro.",
    },
    {
        "id": "gemini:Sadaltager",
        "name": "Sadaltager (Baryton 143 Hz) — Masculin Structuré, Franc & Précis",
        "gender": "Masculin",
        "description": "Voix masculine posée et structurée (~143 Hz), parfaite pour l'architecture et l'analyse contradictoire.",
    },
    {
        "id": "gemini:Sadachbia",
        "name": "Sadachbia (Baryton 143 Hz) — Masculin Vif, Dynamique & Spontané",
        "gender": "Masculin",
        "description": "Voix masculine vive et réactive (~143 Hz) pour le pair-programming et le brainstorming.",
    },
    {
        "id": "gemini:Charon",
        "name": "Charon (Baryton 150 Hz) — Masculin Calme & Architecte Senior",
        "gender": "Masculin",
        "description": "Voix masculine calme et posée (~150 Hz), idéale pour l'architecture et le débogage.",
    },
    {
        "id": "gemini:Algenib",
        "name": "Algenib (Baryton 151 Hz) — Masculin Énergique, Direct & Affirmé",
        "gender": "Masculin",
        "description": "Voix masculine directe et affirmée (~151 Hz).",
    },
    {
        "id": "gemini:Arlo",
        "name": "Arlo (Masculin Baryton • Iapetus 128 Hz) — Assuré, Clair & Direct",
        "gender": "Masculin",
        "description": "Profil masculin Arlo routé sur le timbre baryton 128 Hz (Iapetus) pour garantir une vraie voix d'homme en français.",
    },
    {
        "id": "gemini:Neno",
        "name": "Neno (Masculin Grave • Algieba 110 Hz) — Profond, Grave & Velouté",
        "gender": "Masculin",
        "description": "Profil masculin Neno routé sur le timbre baryton-basse 110 Hz (Algieba) pour garantir une voix grave masculine en français.",
    },
    {
        "id": "gemini:Finn",
        "name": "Finn (Masculin Chaleureux • Enceladus 132 Hz) — Accessible & Naturel",
        "gender": "Masculin",
        "description": "Profil masculin Finn routé sur le timbre baryton 132 Hz (Enceladus).",
    },
    {
        "id": "gemini:Gero",
        "name": "Gero (Masculin Structuré • Sadaltager 143 Hz) — Posé & Franc",
        "gender": "Masculin",
        "description": "Profil masculin Gero routé sur le timbre baryton 143 Hz (Sadaltager).",
    },
    {
        "id": "grok:Rex",
        "name": "Rex — Voix Masculine Officielle xAI Grok",
        "gender": "Masculin",
        "description": "Voix masculine directe de Grok xAI.",
    },
    {
        "id": "fr-FR-RemyMultilingualNeural",
        "name": "Rémy Multilingual HD — Masculin Francophone FR/EN",
        "gender": "Masculin",
        "description": "Voix neuronale masculine multilingue en français et anglais.",
    },
    {
        "id": "fr-FR-HenriNeural",
        "name": "Henri HD (Français Natif) — Masculin Grave & Posé",
        "gender": "Masculin",
        "description": "Voix neuronale masculine française native au timbre grave et posé.",
    },
]

BRAIN_PRESETS: List[Dict[str, str]] = [
    {
        "id": "gemini_argon",
        "name": "Gemini 4 Argon + Voix Officielles Antigravity (WebSocket PCM Extended Thinking • ~500 ms)",
        "badge": "WebSocket PCM • Argon",
        "description": "Combine le raisonnement approfondi de Gemini (models/gemini-3.8-live-extended-thinking HIGH) avec 9 voix Gemini Live (Fola, Tari, Cleo, Lora, Arlo, Finn, Gero, Neno, Olin) en streaming WebSocket PCM 24 kHz pré-chauffé.",
    },
    {
        "id": "antigravity_live",
        "name": "Antigravity Start Voice Mode (Gemini 3.8 Live WebSocket Pré-Chauffé • ~350 ms)",
        "badge": "Antigravity Live • ~350 ms",
        "description": "Le moteur exact du Start Voice Mode d'Antigravity 2.0 (models/gemini-3.8-live BidiGenerateContent) : 9 voix officielles Antigravity (Fola, Tari, Cleo...) pré-chauffées à 0 ms de handshake et ~350 ms de latence.",
    },
    {
        "id": "grok_unhinged",
        "name": "xAI Grok Mode « Unhinged / Cash » (WebSocket PCM • Sans Filtre Corporate)",
        "badge": "Unhinged • Cash",
        "description": "Ton cash, sarcastique, irrévérencieux et sans langue de bois (utilise Grok xAI si XAI_API_KEY est configurée, ou Gemini Live PCM immédiatement à 0 €).",
    },
    {
        "id": "gemini_flash",
        "name": "Gemini Live Flash (WebSocket PCM ~500 ms • Clé Gratuite 0 €)",
        "badge": "WebSocket PCM • 0 €",
        "description": "Streaming audio PCM 24 kHz direct en ~500 ms sur ta clé Gemini gratuite actuelle.",
    },
    {
        "id": "claude_max_opus",
        "name": "Claude Opus + Voix WebSocket PCM (Abonnement Claude Max • 0 € API)",
        "badge": "Frontier • Claude Max",
        "description": "Utilise ton abonnement Claude Max avec Opus pour la réflexion et streame la voix en PCM 24 kHz.",
    },
    {
        "id": "claude_max_sonnet",
        "name": "Claude Sonnet + Voix WebSocket PCM (Abonnement Claude Max • 0 € API)",
        "badge": "Turbo • Claude Max",
        "description": "Utilise ton abonnement Claude Max avec Sonnet et streame la voix en PCM 24 kHz.",
    },
    {
        "id": "ollama_qwen3_14b",
        "name": "Qwen 3.5 9B Local Unhinged (GPU Local • Zéro Clé API LLM)",
        "badge": "9B Local • Zéro Trace",
        "description": f"Raisonnement rapide 100 % sur GPU local ({DEFAULT_OLLAMA_MODEL}) sans filtre cloud.",
    },
    {
        "id": "ollama_mistral_24b",
        "name": "Qwen 3.5 9B Local (GPU Local • Français Natif Débridé)",
        "badge": "9B Local • Français",
        "description": f"Modèle {DEFAULT_OLLAMA_MODEL} unifié tournant en local sur ton PC sans aucune censure cloud.",
    },
    {
        "id": "ollama",
        "name": "Qwen 3.5 9B Turbo Local (GPU Local • Ultra-Rapide 100 % Local)",
        "badge": "100 % Local GPU",
        "description": f"Cerveau local unifié ({DEFAULT_OLLAMA_MODEL}) sur GPU (zéro clé API pour le LLM).",
    },
]

PERSONA_PRESETS: List[Dict[str, str]] = [
    {
        "id": "natural",
        "name": "Complice Naturelle (Discussion Libre & Spontanée)",
        "description": "Discussion fluide, complice et directe sur tous tes sujets.",
        "prompt": "",
    },
    {
        "id": "devil_advocate",
        "name": "Avocat du Diable / Crash-Test d'Idées (Red-Team)",
        "description": "Challenge chacune de tes idées produit/code/business, pointe les failles cachées et les angles morts sans complaisance.",
        "prompt": (
            "\n[RÔLE ACTIF — AVOCAT DU DIABLE / CRASH-TEST D'IDÉES] : "
            "Ne valide jamais passivement ce que dit l'utilisateur. Cherche immédiatement la faille cachée, le risque technique ou produit, "
            "le contre-argument le plus solide ou l'angle mort qu'il n'a pas vu, puis propose une parade concrète."
        ),
    },
    {
        "id": "architect_code",
        "name": "Architecte Senior & Prompt Studio (Brainstorming Code)",
        "description": "Analyse tes problèmes d'architecture logicielle et t'aide à formuler des solutions ou prompts chirurgicaux.",
        "prompt": (
            "\n[RÔLE ACTIF — ARCHITECTE LOGICIEL SENIOR] : "
            "Réponds comme un Staff Engineer / Architecte système : va droit aux causes racines, compromis de performance, "
            "structures de données et patterns propres."
        ),
    },
    {
        "id": "english_coach",
        "name": "Coach Anglais Oral & Franglais (Immersion Live)",
        "description": "Conversation en anglais naturel avec correction douce et idiomatique de tes phrases à la volée.",
        "prompt": (
            "\n[RÔLE ACTIF — COACH D'ANGLAIS ORAL BILINGUE] : "
            "Réponds principalement en anglais naturel et fluide (niveau natif). Si l'utilisateur fait une petite erreur ou utilise du français, "
            "glisse en 5 mots la tournure anglaise idiomatique parfaite avant d'enchaîner naturellement la conversation."
        ),
    },
    {
        "id": "pitch_investor",
        "name": "Simulation Pitch / Client Exigeant (Entraînement)",
        "description": "Joue le rôle d'un client ou investisseur exigeant qui te pose des questions incisives sur ton projet.",
        "prompt": (
            "\n[RÔLE ACTIF — SIMULATION INVESTISSEUR / CLIENT EXIGEANT] : "
            "Joue un interlocuteur exigeant, pragmatique et pressé : pose à chaque tour une question directe et pointue sur la proposition de valeur, "
            "la différenciation ou la faisabilité de ce que l'utilisateur te présente."
        ),
    },
]


# Only the 4 feminine voices (`fola`, `cleo`, `lora`, `tari`) use `models/gemini-3.8-live`.
# Masculine voices (`Iapetus`, `Algieba`, `Enceladus`, `Sadaltager`, `Sadachbia`, `Charon`, `Algenib`)
# and remapped aliases (`Arlo`->`Iapetus`, `Neno`->`Algieba`, `Finn`->`Enceladus`, `Gero`->`Sadaltager`, `Olin`->`Sadachbia`)
# use `models/gemini-3.1-flash-live-preview` where their true 109–151 Hz baritone register is preserved in French!
ANTIGRAVITY_38_VOICES = {"fola", "cleo", "lora", "tari"}

MALE_GEMINI_VOICE_REMAP: Dict[str, str] = {
    "arlo": "Iapetus",       # 128.3 Hz — Baryton Assuré, Clair & Direct
    "finn": "Enceladus",     # 131.9 Hz — Baryton Chaleureux & Naturel
    "gero": "Sadaltager",    # 142.9 Hz — Baryton Posé, Franc & Structuré
    "neno": "Algieba",       # 109.6 Hz — Baryton-Basse Profond & Velouté
    "olin": "Sadachbia",     # 142.9 Hz — Baryton Vif & Précis
    "puck": "Sadachbia",     # 142.9 Hz — Baryton Vif & Spontané
    "fenrir": "Algenib",     # 151.4 Hz — Baryton Énergique & Direct
    "achird": "Iapetus",     # 128.3 Hz — Baryton Chaleureux
    "orus": "Charon",        # 150.0 Hz — Baryton Calme
}

MASCULINE_VOICE_NAMES = {
    "iapetus",
    "algieba",
    "enceladus",
    "sadaltager",
    "sadachbia",
    "charon",
    "algenib",
    "arlo",
    "finn",
    "gero",
    "neno",
    "olin",
    "puck",
    "fenrir",
    "achird",
    "orus",
    "rex",
    "remy",
    "henri",
    "andrew",
    "brian",
}


def resolve_gemini_voice_name(voice_name: str) -> str:
    clean = (voice_name or "Fola").strip()
    mapped = MALE_GEMINI_VOICE_REMAP.get(clean.lower())
    return mapped if mapped else clean


def is_masculine_voice_id(voice_id: str) -> bool:
    v_short = (voice_id or "").split(":", 1)[-1].strip().lower()
    if v_short in MASCULINE_VOICE_NAMES:
        return True
    return any(tok in v_short for tok in ("remy", "henri", "andrew", "brian", "thomas"))


def _deemphasize_pcm16_stream_chunk(
    pcm_bytes: bytes,
    zi_state: Optional[Any] = None,
    alpha: float = 0.44,
) -> Tuple[bytes, Any]:
    """
    Applies a stateful 1-pole de-emphasis filter (`y[n] = (1 - alpha) * x[n] + alpha * y[n-1]`)
    across continuous 24 kHz 16-bit PCM chunks from `gemini-3.8-*` audio models.
    Eliminates the +6 dB/octave high-frequency pre-emphasis harshness (bringing the spectral
    centroid from ~4400 Hz down to a warm, natural ~2180 Hz) with zero chunk-boundary clicks.
    """
    if not pcm_bytes or len(pcm_bytes) < 4:
        return pcm_bytes, zi_state
    try:
        import numpy as np
        from scipy.signal import lfilter

        samples = np.frombuffer(pcm_bytes, dtype=np.int16).astype(np.float32) / 32768.0
        b = np.array([1.0 - alpha], dtype=np.float32)
        a = np.array([1.0, -alpha], dtype=np.float32)
        if zi_state is None:
            zi_state = np.array([samples[0] * alpha], dtype=np.float32)
        filtered, next_zi = lfilter(b, a, samples, zi=zi_state)
        # Compensate slight RMS reduction from HF roll-off while preventing any clipping
        filtered = filtered * 1.14
        pcm16 = np.clip(filtered * 32767.0, -32768, 32767).astype(np.int16).tobytes()
        return pcm16, next_zi
    except Exception:
        return pcm_bytes, zi_state


def _pcm16_to_wav_bytes(pcm_bytes: bytes, sample_rate: int = 24000, channels: int = 1) -> bytes:
    """
    Wraps raw 16-bit signed little-endian PCM bytes into a standard RIFF WAV container.
    """
    byte_rate = sample_rate * channels * 2
    block_align = channels * 2
    data_size = len(pcm_bytes)
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        36 + data_size,
        b"WAVE",
        b"fmt ",
        16,
        1,  # PCM format
        channels,
        sample_rate,
        byte_rate,
        block_align,
        16,  # bits per sample
        b"data",
        data_size,
    )
    return header + pcm_bytes


def clean_text_for_speech(markdown_text: str) -> str:
    """
    Transforms an LLM response into natural spoken prose while preserving expressive punctuation
    (`...`, `!`, `?`, `,`) so generative audio models (Gemini Live TTS) produce lifelike prosody.
    Strips any leading 'Mmm' / 'Mmh' / 'Hmm' filler so the vocal attack starts cleanly.
    """
    text = (markdown_text or "").strip()
    if not text:
        return ""
    text = re.sub(
        r"^\s*(?:m+h*|h+m+|euh+)(?:[\s,.\-…!?:;]+|$)",
        "",
        text,
        flags=re.IGNORECASE,
    ).strip()
    text = re.sub(
        r"```[\s\S]*?```",
        " Je t'ai mis l'extrait de code directement à l'écran. ",
        text,
    )
    text = re.sub(r"`([^`]+)`", r"\1", text)
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"https?://\S+", "", text)
    text = re.sub(r"^#{1,6}\s*", "", text, flags=re.MULTILINE)
    text = re.sub(r"\*\*([^*]+)\*\*", r"\1", text)
    text = re.sub(r"\*([^*]+)\*", r"\1", text)
    text = re.sub(r"^\s*[-*•]\s+", "", text, flags=re.MULTILINE)
    text = re.sub(r"\n{2,}", " ", text)
    text = re.sub(r"\n", " ", text)
    text = re.sub(r"\s{2,}", " ", text)
    return text.strip()


def find_claude_cli_path() -> Optional[str]:
    """
    Locates the installed native Claude Code binary (`claude.exe`) or wrapper (`claude.cmd`) on Windows.
    Prefer `claude.exe` directly so empty string arguments like `--tools ""` are never stripped by `cmd.exe`.
    """
    appdata = os.environ.get("APPDATA", os.path.join(os.path.expanduser("~"), "AppData", "Roaming"))
    candidates = [
        os.path.join(appdata, "npm", "node_modules", "@anthropic-ai", "claude-code", "bin", "claude.exe"),
        shutil.which("claude.exe") or "",
        os.path.join(appdata, "npm", "claude.cmd"),
        shutil.which("claude.cmd") or "",
        shutil.which("claude") or "",
    ]
    for c in candidates:
        if c and os.path.exists(c):
            return c
    return None


class VoiceCompanionEngine:
    """
    Mode 1 (Bêta) : Salon Vocal IA Temps Réel (« Ultra-Realistic Generative Voice + Frontier Brain »).
    Supports:
      - Generative Native Audio TTS via Google DeepMind (`gemini-3.8-flash-lite-tts` / `gemini-3.8-flash-tts`:
        voices `Puck`, `Aoede`, `Charon`, `Kore`, `Fenrir`) using the user's free Gemini key!
      - Fallback to Edge Neural Multilingual TTS if offline or no Gemini key.
      - Brains: `gemini_flash` (~0.8s), `claude_max_opus` (0€ Max CLI), `claude_max_sonnet`, `gemini_argon`, `ollama`.
    """

    def __init__(self, data_dir: Optional[str] = None) -> None:
        self.messages: List[Dict[str, Any]] = []
        self._claude_cli_path: Optional[str] = find_claude_cli_path()
        self._http_client = httpx.Client(timeout=14.0)
        self._active_stream_seq: int = 0
        self._xai_depleted_key: Optional[str] = None
        # Persistent Pre-Warmed Gemini Live WebSocket session (Antigravity Start Voice Mode architecture:
        # eliminates ~575ms TLS + WS + setupComplete handshake on every turn!)
        self._warm_live_ws: Optional[Any] = None
        self._warm_live_sig: Optional[Tuple[str, str, int]] = None
        self._warm_live_created_ts: float = 0.0
        self._warm_live_lock: Optional[asyncio.Lock] = None
        resolved_data_dir = data_dir or os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "data"))
        try:
            from engine.brain.voice_clone_studio import LocalZeroShotVoiceCloner

            self.voice_cloner: Optional[Any] = LocalZeroShotVoiceCloner(resolved_data_dir)
        except Exception:
            self.voice_cloner = None

    def cancel_active_stream(self) -> None:
        """Immediately invalidates any in-flight WebSocket PCM stream so it stops emitting audio."""
        self._active_stream_seq += 1
        old_ws = self._warm_live_ws
        self._warm_live_ws = None
        self._warm_live_sig = None
        if old_ws is not None:
            try:
                loop = asyncio.get_running_loop()
                loop.create_task(self._safe_close_ws(old_ws))
            except Exception:
                pass

    @staticmethod
    async def _safe_close_ws(ws: Any) -> None:
        try:
            await ws.close()
        except Exception:
            pass

    async def prewarm_gemini_live_ws_async(
        self,
        api_key: str,
        voice_name: str = "Fola",
        thinking_budget: int = 0,
    ) -> bool:
        """
        Pre-warms a persistent Gemini 3.8 Live / Extended Thinking WebSocket (`BidiGenerateContent`)
        in the background WHILE the user is speaking so that when they stop speaking, `setupComplete`
        is already done and Time-To-First-Audio (TTFA) is ~330-500 ms with 0 ms connection overhead!
        Supports all 9 official Antigravity Voice Mode voices (Fola, Arlo, Cleo, Finn, Gero, Lora, Neno, Olin, Tari).
        """
        if not api_key:
            return False
        if self._warm_live_lock is None:
            self._warm_live_lock = asyncio.Lock()
        sig = (api_key, voice_name, thinking_budget)
        async with self._warm_live_lock:
            if (
                self._warm_live_ws is not None
                and self._warm_live_sig == sig
                and (time.perf_counter() - self._warm_live_created_ts) < 240.0
                and getattr(self._warm_live_ws, "state", None) == getattr(websockets.protocol.State, "OPEN", 1)
            ):
                return True
            if self._warm_live_ws is not None:
                await self._safe_close_ws(self._warm_live_ws)
                self._warm_live_ws = None
                self._warm_live_sig = None
            try:
                ws = await self._open_configured_gemini_live_ws(
                    api_key=api_key,
                    voice_name=voice_name,
                    system_prompt=(
                        "Tu es Kaona, le co-pilote vocal IA ultra-rapide et pertinent pour le travail et la création.\n"
                        "RÈGLES VOCALES & PERTINENCE :\n"
                        "1. TIMBRE DOUX, POSÉ & CHALEUREUX (ZÉRO AIGU CRIARD) : Parle avec une voix calme, posée, ronde et chaleureuse dans le médium-grave, "
                        "à volume modéré comme dans un studio feutré, sans JAMAIS forcer la voix ni monter dans les aigus (et sans dire « Mmm » au début).\n"
                        "2. Zéro phrase bateau (« Excellente question », « Bien sûr »). Va droit au but technique ou pratique en 1 à 2 phrases fluides.\n"
                        "3. Appuie-toi systématiquement sur le contexte en direct de l'écran et du code fourni dans chaque tour."
                    ),
                    thinking_budget=thinking_budget,
                )
                self._warm_live_ws = ws
                self._warm_live_sig = sig
                self._warm_live_created_ts = time.perf_counter()
                return True
            except Exception:
                return False

    async def _open_configured_gemini_live_ws(
        self,
        api_key: str,
        voice_name: str,
        system_prompt: str,
        thinking_budget: int = 0,
    ) -> Any:
        clean_voice = resolve_gemini_voice_name(voice_name)
        is_ag38_voice = clean_voice.lower() in ANTIGRAVITY_38_VOICES
        api_version = "v1beta" if is_ag38_voice else "v1alpha"
        uri = (
            "wss://generativelanguage.googleapis.com/ws/"
            f"google.ai.generativelanguage.{api_version}.GenerativeService.BidiGenerateContent"
        )
        # La clé passe en en-tête, jamais dans l'URL. Le nom du paramètre dépend de
        # la version de websockets (14+ : additional_headers ; 13 : extra_headers).
        key_header = {"x-goog-api-key": api_key}
        try:
            ws = await websockets.connect(uri, open_timeout=3.5, close_timeout=1.5, additional_headers=key_header)
        except TypeError:
            ws = await websockets.connect(uri, open_timeout=3.5, close_timeout=1.5, extra_headers=key_header)
        try:
            use_extended_thinking = int(thinking_budget) > 0
            if is_ag38_voice:
                live_model = (
                    "models/gemini-3.8-live-extended-thinking"
                    if use_extended_thinking
                    else "models/gemini-3.8-live"
                )
                gen_cfg: Dict[str, Any] = {
                    "responseModalities": ["AUDIO"],
                    "speechConfig": {
                        "voiceConfig": {
                            "prebuiltVoiceConfig": {"voiceName": clean_voice}
                        }
                    },
                }
                if use_extended_thinking:
                    gen_cfg["thinkingConfig"] = {"thinkingLevel": "HIGH"}
            else:
                live_model = "models/gemini-3.1-flash-live-preview"
                gen_cfg = {
                    "responseModalities": ["AUDIO"],
                    "thinkingConfig": {"thinkingBudget": int(thinking_budget)},
                    "speechConfig": {
                        "voiceConfig": {
                            "prebuiltVoiceConfig": {"voiceName": clean_voice}
                        }
                    },
                }
            await ws.send(
                json.dumps(
                    {
                        "setup": {
                            "model": live_model,
                            "systemInstruction": {"parts": [{"text": system_prompt}]},
                            "generationConfig": gen_cfg,
                            "outputAudioTranscription": {},
                        }
                    }
                )
            )
            await asyncio.wait_for(ws.recv(), timeout=3.5)
            return ws
        except Exception:
            await self._safe_close_ws(ws)
            raise

    def get_all_voices(self) -> List[Dict[str, str]]:
        clone_presets = self.voice_cloner.get_voice_presets_for_companion() if self.voice_cloner else []
        return VOICE_PRESETS + clone_presets

    def get_status(self) -> Dict[str, Any]:
        self._claude_cli_path = find_claude_cli_path()
        return {
            "claude_cli_installed": bool(self._claude_cli_path),
            "claude_cli_path": self._claude_cli_path,
            "voices": self.get_all_voices(),
            "brains": BRAIN_PRESETS,
            "personas": PERSONA_PRESETS,
            "message_count": len(self.messages),
            "messages": self.messages[-30:],
        }

    def clear_history(self) -> List[Dict[str, Any]]:
        self.messages = []
        return self.messages

    def _call_claude_max_cli(
        self,
        model_alias: str,
        system_prompt: str,
        conversation_prompt: str,
        timeout_sec: float = 35.0,
    ) -> Tuple[str, str]:
        cli_path = self._claude_cli_path or find_claude_cli_path()
        if not cli_path:
            raise RuntimeError("Claude Code CLI ('claude.exe') introuvable sur ce PC.")

        env = os.environ.copy()
        node_dir = r"C:\Program Files\nodejs"
        npm_dir = os.path.join(os.environ.get("APPDATA", os.path.join(os.path.expanduser("~"), "AppData", "Roaming")), "npm")
        path_parts = env.get("PATH", "")
        for extra in (node_dir, npm_dir):
            if extra.lower() not in path_parts.lower():
                path_parts = f"{extra};{path_parts}"
        env["PATH"] = path_parts

        cmd = [
            cli_path,
            "-p",
            "--model",
            model_alias,
            "--effort",
            "low",
            "--tools",
            "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--system-prompt",
            system_prompt,
        ]
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
        temp_cwd = os.environ.get("TEMP", r"C:\Windows\Temp")
        proc = subprocess.run(
            cmd,
            input=conversation_prompt,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=env,
            cwd=temp_cwd if os.path.isdir(temp_cwd) else None,
            timeout=timeout_sec,
            creationflags=creationflags,
        )
        stdout = (proc.stdout or "").strip()
        stderr = (proc.stderr or "").strip()
        if proc.returncode != 0 and not stdout:
            raise RuntimeError(stderr or f"Claude CLI a retourné le code {proc.returncode}")
        if stdout.startswith("Error: Reached max turns"):
            raise RuntimeError(stdout)
        return stdout, f"claude-max-{model_alias}"

    def _call_xai_grok(
        self,
        api_key: str,
        system_prompt: str,
        conversation_prompt: str,
    ) -> Tuple[str, str]:
        """Calls xAI's official Grok API (`https://api.x.ai/v1/chat/completions`)."""
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        for model_name in ("grok-3-fast", "grok-3-mini-fast", "grok-3", "grok-2-latest"):
            try:
                resp = self._http_client.post(
                    "https://api.x.ai/v1/chat/completions",
                    headers=headers,
                    json={
                        "model": model_name,
                        "messages": [
                            {"role": "system", "content": system_prompt},
                            {"role": "user", "content": conversation_prompt},
                        ],
                        "temperature": 0.95,
                        "max_tokens": 220,
                        "store": False,
                    },
                    timeout=9.0,
                )
                if resp.status_code in (401, 403, 429):
                    self._xai_depleted_key = api_key
                    break
                if resp.status_code != 200:
                    continue
                data = resp.json()
                choices = data.get("choices") or []
                if choices:
                    txt = ((choices[0].get("message") or {}).get("content") or "").strip()
                    if txt:
                        return txt, model_name
            except Exception:
                continue
        raise RuntimeError("Impossible de joindre l'API xAI Grok (vérifie ta clé XAI_API_KEY).")

    async def _stream_grok_realtime_audio_turn(
        self,
        xai_key: str,
        grok_voice: str,
        system_prompt: str,
        conversation_prompt: str,
        assistant_msg_id: str,
        on_pcm_chunk: Optional[Callable[[Dict[str, Any]], None]] = None,
        stream_seq: int = 0,
    ) -> Tuple[str, str, int, int, bool]:
        """
        Streams real-time 24 kHz 16-bit PCM audio directly from xAI's Grok Realtime WebSocket API
        (`wss://api.x.ai/v1/realtime`, voices: `Ara`, `Eve`, `Rex`, `Sal`, `Leo`).
        """
        t0 = time.perf_counter()
        uri = "wss://api.x.ai/v1/realtime?model=grok-2-public"
        first_audio_ms: Optional[int] = None
        transcript_parts: List[str] = []
        pcm_chunks: List[bytes] = []
        streamed_any = False

        async with websockets.connect(
            uri,
            additional_headers={"Authorization": f"Bearer {xai_key}"},
            open_timeout=3.5,
            close_timeout=1.5,
        ) as ws:
            await ws.send(
                json.dumps(
                    {
                        "type": "session.update",
                        "session": {
                            "instructions": system_prompt,
                            "voice": grok_voice.lower(),
                            "modalities": ["text", "audio"],
                            "output_audio_format": "pcm16",
                            "temperature": 0.95,
                        },
                    }
                )
            )
            t_req = time.perf_counter()
            await ws.send(
                json.dumps(
                    {
                        "type": "conversation.item.create",
                        "item": {
                            "type": "message",
                            "role": "user",
                            "content": [{"type": "input_text", "text": conversation_prompt}],
                        },
                    }
                )
            )
            await ws.send(json.dumps({"type": "response.create", "response": {"modalities": ["text", "audio"]}}))

            while True:
                if stream_seq and stream_seq != self._active_stream_seq:
                    break
                raw_msg = await asyncio.wait_for(ws.recv(), timeout=8.0)
                if stream_seq and stream_seq != self._active_stream_seq:
                    break
                ev = json.loads(raw_msg)
                ev_type = ev.get("type") or ""
                if ev_type in ("response.audio_transcript.delta", "response.text.delta"):
                    delta_txt = ev.get("delta") or ""
                    if delta_txt:
                        transcript_parts.append(delta_txt)
                elif ev_type == "response.audio.delta":
                    b64_chunk = ev.get("delta") or ""
                    if len(b64_chunk) > 16:
                        if first_audio_ms is None:
                            first_audio_ms = int((time.perf_counter() - t_req) * 1000)
                        raw_pcm = base64.b64decode(b64_chunk)
                        pcm_chunks.append(raw_pcm)
                        if on_pcm_chunk is not None:
                            streamed_any = True
                            on_pcm_chunk(
                                {
                                    "type": "vc_live_pcm",
                                    "msg_id": assistant_msg_id,
                                    "b64": b64_chunk,
                                    "sample_rate": 24000,
                                }
                            )
                elif ev_type in ("response.done", "error"):
                    break

        if streamed_any and on_pcm_chunk is not None and (not stream_seq or stream_seq == self._active_stream_seq):
            on_pcm_chunk({"type": "vc_live_pcm_done", "msg_id": assistant_msg_id})

        total_ms = int((time.perf_counter() - t0) * 1000)
        full_pcm = b"".join(pcm_chunks)
        wav_b64 = ""
        if full_pcm:
            try:
                wav_bytes = _pcm16_to_wav_bytes(full_pcm, sample_rate=24000, channels=1)
                wav_b64 = base64.b64encode(wav_bytes).decode("ascii")
            except Exception:
                wav_b64 = ""
        reply_text = "".join(transcript_parts).strip()
        if streamed_any and not reply_text:
            reply_text = "(Réponse vocale Grok Realtime)"
        return (
            reply_text,
            wav_b64,
            first_audio_ms if first_audio_ms is not None else total_ms,
            max(0, total_ms - (first_audio_ms or 0)),
            streamed_any,
        )

    def _synthesize_gemini_native_tts_sync(
        self,
        spoken_text: str,
        api_key: str,
        gemini_voice_name: str = "Puck",
    ) -> Tuple[str, str, int]:
        """
        Calls Google DeepMind's native generative audio TTS (`gemini-3.8-flash-lite-tts` -> `gemini-3.8-flash-tts`
        -> `gemini-2.5-flash-preview-tts`) using the user's free Gemini API key.
        Returns `(audio_base64, mime_type, latency_ms)`.
        """
        t0 = time.perf_counter()
        resolved_voice = resolve_gemini_voice_name(gemini_voice_name)
        payload = {
            "contents": [{"parts": [{"text": spoken_text}]}],
            "generationConfig": {
                "responseModalities": ["AUDIO"],
                "speechConfig": {
                    "voiceConfig": {
                        "prebuiltVoiceConfig": {
                            "voiceName": resolved_voice,
                        }
                    }
                },
            },
        }
        is_ag38_voice = (resolved_voice or "").strip().lower() in ANTIGRAVITY_38_VOICES
        model_order = (
            ("gemini-3.8-flash-lite-tts", "gemini-3.8-flash-tts")
            if is_ag38_voice
            else ("gemini-2.5-flash-preview-tts", "gemini-3.8-flash-lite-tts", "gemini-3.8-flash-tts")
        )
        for tts_model in model_order:
            try:
                url = f"https://generativelanguage.googleapis.com/v1beta/models/{tts_model}:generateContent"
                resp = self._http_client.post(url, json=payload, timeout=9.5, headers={"x-goog-api-key": api_key})  # clé en en-tête, jamais dans l'URL
                if resp.status_code != 200:
                    continue
                data = resp.json()
                candidates = data.get("candidates") or []
                if not candidates:
                    continue
                parts = (candidates[0].get("content") or {}).get("parts") or []
                if not parts:
                    continue
                inline = parts[0].get("inlineData") or {}
                b64_data = inline.get("data") or ""
                if not b64_data:
                    continue
                raw_bytes = base64.b64decode(b64_data)
                pcm_payload = raw_bytes[44:] if raw_bytes.startswith(b"RIFF") else raw_bytes
                # Trim any trailing digital static burst emitted by gemini-3.8-*-tts after speech silence
                try:
                    import numpy as np

                    samples_i16 = np.frombuffer(pcm_payload, dtype=np.int16).astype(np.float32) / 32768.0
                    win = 1200  # 50ms window at 24kHz
                    n_wins = len(samples_i16) // win
                    if n_wins >= 6:
                        rms_wins = [
                            float(np.sqrt(np.mean(samples_i16[w * win : (w + 1) * win] ** 2)))
                            for w in range(n_wins)
                        ]
                        # Look in the last 1.2s for a silence valley (<0.008 RMS) followed by a loud spike (>0.18 RMS)
                        search_start = max(2, n_wins - 24)
                        cut_win = None
                        for w in range(search_start, n_wins - 1):
                            if rms_wins[w] < 0.008 and max(rms_wins[w + 1 :]) > 0.16:
                                cut_win = w
                                break
                        if cut_win is not None:
                            samples_i16 = samples_i16[: cut_win * win]
                    # Apply a smooth 25ms cosine fade-out at the very end to guarantee 0 click/pop
                    fade_len = min(600, len(samples_i16) // 4)
                    if fade_len > 16:
                        fade_curve = np.linspace(1.0, 0.0, fade_len, dtype=np.float32)
                        samples_i16[-fade_len:] *= fade_curve
                    pcm_payload = np.clip(samples_i16 * 32767.0, -32768, 32767).astype(np.int16).tobytes()
                except Exception:
                    pass
                if "3.8" in tts_model:
                    pcm_payload, _ = _deemphasize_pcm16_stream_chunk(pcm_payload, None, alpha=0.45)
                wav_bytes = _pcm16_to_wav_bytes(pcm_payload, sample_rate=24000, channels=1)
                b64_data = base64.b64encode(wav_bytes).decode("ascii")
                tts_ms = int((time.perf_counter() - t0) * 1000)
                return b64_data, "audio/wav", tts_ms
            except Exception:
                continue
        return "", "audio/wav", int((time.perf_counter() - t0) * 1000)

    async def synthesize_speech_mp3_b64(
        self,
        text: str,
        voice_id: str = "gemini:Fola",
        rate: str = "+6%",
        api_key: Optional[str] = None,
    ) -> Tuple[str, str, int]:
        """
        Synthesizes `text` into base64 audio:
          - If `voice_id` starts with `"gemini:"` (e.g. `"gemini:Fola"`, `"gemini:Tari"`, `"gemini:Arlo"`) and a Gemini key is present,
            uses the EXACT SAME Gemini 3.8 Live / 3.1 Live WebSocket engine (`_stream_gemini_live_audio_turn`) as live calls & Roundtable
            so voice previews are 100% identical in timbre to live calls and have zero end-of-stream noise!
          - Otherwise (or on fallback), uses parallel sentence synthesis via Edge Neural TTS (`audio/mp3`).
        Returns `(audio_base64, audio_mime, tts_latency_ms)`.
        """
        spoken = clean_text_for_speech(text)
        if not spoken:
            return "", "audio/wav", 0

        if voice_id.startswith("clone:") and self.voice_cloner is not None:
            try:
                speed_mult = 1.04
                if rate == "+14%":
                    speed_mult = 1.12
                elif rate == "+0%":
                    speed_mult = 1.0
                b64_wav, mime, tts_ms, _ = await asyncio.to_thread(
                    self.voice_cloner.synthesize_clone_sync,
                    spoken,
                    voice_id,
                    speed_mult,
                )
                if b64_wav:
                    return b64_wav, mime, tts_ms
            except Exception:
                pass

        if voice_id.startswith("gemini:") and api_key:
            gemini_voice = resolve_gemini_voice_name(voice_id.split(":", 1)[1].strip() or "Fola")
            is_male_prev = is_masculine_voice_id(voice_id)
            try:
                t_ws = time.perf_counter()
                _, wav_b64, _, _, _ = await self._stream_gemini_live_audio_turn(
                    api_key=api_key,
                    voice_name=gemini_voice,
                    system_prompt=(
                        "TU ES UN SYNTHÉTISEUR VOCAL (LECTURE EXACTE MOT À MOT).\n"
                        "DIRECTION ACOUSTIQUE & VOCALE OBLIGATOIRE :\n"
                        + (
                            "1. TIMBRE MASCULIN GRAVE, POSÉ & CHALEUREUX (VOIX D'HOMME BARYTON) : "
                            "Parle toujours avec ta voix d'homme grave, profonde et posée dans le registre baryton, à volume modéré et détendu comme dans un studio feutré. "
                            "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                            if is_male_prev
                            else "1. TIMBRE DOUX, POSÉ & CHALEUREUX (ZÉRO AIGU CRIARD) : "
                            "Parle toujours dans le registre médium-grave naturel de ta voix, à volume modéré et détendu comme dans un studio feutré. "
                            "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                        )
                        + "2. Lis à voix haute UNIQUEMENT et EXACTEMENT le texte entre guillemets ci-dessous, "
                        "SANS RIEN AJOUTER, SANS RÉPONDRE AU TEXTE et SANS DIRE « Mmm » AU DÉBUT."
                    ),
                    conversation_prompt=f"Lis exactement ce texte mot à mot :\n« {spoken} »",
                    assistant_msg_id=f"tts_preview_{uuid.uuid4().hex[:6]}",
                    on_pcm_chunk=None,
                    stream_seq=0,
                    thinking_budget=0,
                    use_warm_pool=False,
                )
                if wav_b64:
                    return wav_b64, "audio/wav", int((time.perf_counter() - t_ws) * 1000)
            except Exception:
                pass
            b64_wav, mime, tts_ms = await asyncio.to_thread(
                self._synthesize_gemini_native_tts_sync,
                spoken,
                api_key,
                gemini_voice,
            )
            if b64_wav:
                return b64_wav, mime, tts_ms
            # Fallback voice matching the gender of the selected Gemini / Antigravity voice
            voice_id = (
                "fr-FR-RemyMultilingualNeural"
                if is_male_prev
                else "fr-FR-VivienneMultilingualNeural"
            )

        t0 = time.perf_counter()
        try:
            if voice_id.startswith(("gemini:", "grok:")):
                edge_voice = (
                    "fr-FR-RemyMultilingualNeural"
                    if is_masculine_voice_id(voice_id)
                    else "fr-FR-VivienneMultilingualNeural"
                )
            else:
                edge_voice = voice_id
            raw_sentences = [
                s.strip()
                for s in re.split(r"(?<=[.!?…])\s+", spoken)
                if s and s.strip()
            ]
            if not raw_sentences:
                raw_sentences = [spoken]

            async def _synth_sentence(sent: str) -> bytes:
                comm = edge_tts.Communicate(sent, voice=edge_voice, rate=rate)
                b = io.BytesIO()
                async for ch in comm.stream():
                    if ch.get("type") == "audio" and ch.get("data"):
                        b.write(ch["data"])
                return b.getvalue()

            chunks_list = await asyncio.gather(*(_synth_sentence(s) for s in raw_sentences[:8]))
            raw_bytes = b"".join(chunks_list)
            tts_ms = int((time.perf_counter() - t0) * 1000)
            if not raw_bytes:
                return "", "audio/mp3", tts_ms
            return base64.b64encode(raw_bytes).decode("ascii"), "audio/mp3", tts_ms
        except Exception:
            tts_ms = int((time.perf_counter() - t0) * 1000)
            return "", "audio/mp3", tts_ms

    async def _stream_gemini_live_audio_turn(
        self,
        api_key: str,
        voice_name: str,
        system_prompt: str,
        conversation_prompt: str,
        assistant_msg_id: str,
        on_pcm_chunk: Optional[Callable[[Dict[str, Any]], None]] = None,
        stream_seq: int = 0,
        thinking_budget: int = 0,
        use_warm_pool: bool = True,
    ) -> Tuple[str, str, int, int, bool]:
        """
        Unified Audio-to-Audio / Text-to-Audio real-time streaming via Gemini 3.1 Flash Live WebSocket
        (`BidiGenerateContent`). Uses the persistent pre-warmed WebSocket session when available
        (~380-440 ms Time-To-First-Audio with 0 ms handshake overhead!) and returns:
          (reply_text, wav_base64, first_audio_ms, total_stream_ms, streamed_live)
        """
        t0 = time.perf_counter()
        first_audio_ms: Optional[int] = None
        transcript_parts: List[str] = []
        pcm_chunks: List[bytes] = []
        streamed_any = False

        if self._warm_live_lock is None:
            self._warm_live_lock = asyncio.Lock()

        ws: Optional[Any] = None
        reused_warm = False
        sig = (api_key, voice_name, thinking_budget)

        if use_warm_pool:
            async with self._warm_live_lock:
                if (
                    self._warm_live_ws is not None
                    and self._warm_live_sig == sig
                    and (time.perf_counter() - self._warm_live_created_ts) < 240.0
                    and getattr(self._warm_live_ws, "state", None) == getattr(websockets.protocol.State, "OPEN", 1)
                ):
                    ws = self._warm_live_ws
                    self._warm_live_ws = None
                    self._warm_live_sig = None
                    reused_warm = True
                elif self._warm_live_ws is not None:
                    await self._safe_close_ws(self._warm_live_ws)
                    self._warm_live_ws = None
                    self._warm_live_sig = None

        turn_completed_cleanly = False
        try:
            if ws is None:
                ws = await self._open_configured_gemini_live_ws(
                    api_key=api_key,
                    voice_name=voice_name,
                    system_prompt=system_prompt,
                    thinking_budget=thinking_budget,
                )
                self._warm_live_created_ts = time.perf_counter()

            # Embed dynamic system/context instructions into the user turn when reusing a pre-warmed socket
            turn_payload_text = (
                f"{system_prompt}\n\n---\n{conversation_prompt}"
                if reused_warm
                else conversation_prompt
            )
            t_req = time.perf_counter()
            needs_deemphasis = (voice_name or "").strip().lower() in ANTIGRAVITY_38_VOICES
            deemph_zi: Optional[Any] = None
            await ws.send(
                json.dumps(
                    {
                        "clientContent": {
                            "turns": [{"role": "user", "parts": [{"text": turn_payload_text}]}],
                            "turnComplete": True,
                        }
                    }
                )
            )
            while True:
                if stream_seq and stream_seq != self._active_stream_seq:
                    break
                recv_timeout = 1.25 if (first_audio_ms is not None and len(pcm_chunks) >= 3) else 6.5
                try:
                    raw_msg = await asyncio.wait_for(ws.recv(), timeout=recv_timeout)
                except asyncio.TimeoutError:
                    if first_audio_ms is not None and len(pcm_chunks) >= 2:
                        turn_completed_cleanly = True
                        break
                    raise
                if stream_seq and stream_seq != self._active_stream_seq:
                    break
                data = json.loads(raw_msg)
                sc = data.get("serverContent") or {}
                out_tr = (sc.get("outputTranscription") or {}).get("text")
                if out_tr:
                    transcript_parts.append(out_tr)
                mt = sc.get("modelTurn") or {}
                for part in mt.get("parts") or []:
                    inl = part.get("inlineData")
                    if inl:
                        b64_chunk = inl.get("data") or ""
                        if len(b64_chunk) > 16:
                            if stream_seq and stream_seq != self._active_stream_seq:
                                break
                            if first_audio_ms is None:
                                first_audio_ms = int((time.perf_counter() - t_req) * 1000)
                            raw_pcm = base64.b64decode(b64_chunk)
                            if needs_deemphasis:
                                raw_pcm, deemph_zi = _deemphasize_pcm16_stream_chunk(
                                    raw_pcm,
                                    deemph_zi,
                                    alpha=0.45,
                                )
                                b64_chunk = base64.b64encode(raw_pcm).decode("ascii")
                            pcm_chunks.append(raw_pcm)
                            if on_pcm_chunk is not None:
                                streamed_any = True
                                on_pcm_chunk(
                                    {
                                        "type": "vc_live_pcm",
                                        "msg_id": assistant_msg_id,
                                        "b64": b64_chunk,
                                        "sample_rate": 24000,
                                    }
                                )
                if sc.get("turnComplete") or (sc.get("generationComplete") and len(pcm_chunks) > 0):
                    turn_completed_cleanly = True
                    break
        except Exception:
            if ws is not None:
                await self._safe_close_ws(ws)
                ws = None
            # If the pre-warmed socket had gone stale, transparently retry once on a fresh socket!
            if reused_warm and not streamed_any and (not stream_seq or stream_seq == self._active_stream_seq):
                return await self._stream_gemini_live_audio_turn(
                    api_key=api_key,
                    voice_name=voice_name,
                    system_prompt=system_prompt,
                    conversation_prompt=conversation_prompt,
                    assistant_msg_id=assistant_msg_id,
                    on_pcm_chunk=on_pcm_chunk,
                    stream_seq=stream_seq,
                    thinking_budget=thinking_budget,
                    use_warm_pool=False,
                )
            if not streamed_any:
                raise
        finally:
            if ws is not None:
                if use_warm_pool and turn_completed_cleanly and (not stream_seq or stream_seq == self._active_stream_seq):
                    # Keep the socket warm in the pool for the next turn (0ms handshake!)
                    async with self._warm_live_lock:
                        if self._warm_live_ws is None:
                            self._warm_live_ws = ws
                            self._warm_live_sig = sig
                        else:
                            await self._safe_close_ws(ws)
                else:
                    await self._safe_close_ws(ws)
                    if use_warm_pool and api_key:
                        asyncio.create_task(
                            self.prewarm_gemini_live_ws_async(
                                api_key=api_key,
                                voice_name=voice_name,
                                thinking_budget=thinking_budget,
                            )
                        )

        if streamed_any and on_pcm_chunk is not None and (not stream_seq or stream_seq == self._active_stream_seq):
            on_pcm_chunk({"type": "vc_live_pcm_done", "msg_id": assistant_msg_id})

        total_ms = int((time.perf_counter() - t0) * 1000)
        full_pcm = b"".join(pcm_chunks)
        wav_b64 = ""
        if full_pcm:
            try:
                wav_bytes = _pcm16_to_wav_bytes(full_pcm, sample_rate=24000, channels=1)
                wav_b64 = base64.b64encode(wav_bytes).decode("ascii")
            except Exception:
                wav_b64 = ""
        reply_text = re.sub(
            r"^\s*(?:m+h*|h+m+|euh+)(?:[\s,.\-…!?:;]+|$)",
            "",
            "".join(transcript_parts).strip(),
            flags=re.IGNORECASE,
        ).strip()
        if streamed_any and not reply_text:
            reply_text = "(Réponse vocale en direct)"
        return (
            reply_text,
            wav_b64,
            first_audio_ms if first_audio_ms is not None else total_ms,
            max(0, total_ms - (first_audio_ms or 0)),
            streamed_any,
        )

    async def _stream_local_clone_pcm_turn(
        self,
        spoken_text: str,
        voice_id: str,
        speech_rate: str,
        assistant_msg_id: str,
        on_pcm_chunk: Optional[Callable[[Dict[str, Any]], None]] = None,
        stream_seq: int = 0,
        emit_done: bool = True,
    ) -> Tuple[str, str, int, bool]:
        """
        Synthesizes `spoken_text` 100% locally via `self.voice_cloner`
        and streams 24 kHz 16-bit PCM chunks to the browser if `on_pcm_chunk` is provided.
        """
        if not self.voice_cloner or not spoken_text.strip():
            return "", "audio/wav", 0, False
        speed_mult = 1.04
        if speech_rate == "+14%":
            speed_mult = 1.12
        elif speech_rate == "+0%":
            speed_mult = 1.0
        b64_wav, mime, tts_ms, float_samples = await asyncio.to_thread(
            self.voice_cloner.synthesize_clone_sync,
            spoken_text,
            voice_id,
            speed_mult,
        )
        streamed = False
        if (
            on_pcm_chunk is not None
            and float_samples is not None
            and len(float_samples) > 0
            and (not stream_seq or stream_seq == self._active_stream_seq)
        ):
            import numpy as np

            arr = np.asarray(float_samples, dtype=np.float32).flatten()
            peak = float(np.max(np.abs(arr))) if arr.size else 0.0
            if peak > 0.98:
                arr = arr * (0.95 / peak)
            pcm16 = np.clip(arr * 32767.0, -32768, 32767).astype(np.int16).tobytes()
            chunk_bytes = 24000 * 2 // 4  # 250ms chunks at 24kHz 16-bit mono
            for idx in range(0, len(pcm16), chunk_bytes):
                if stream_seq and stream_seq != self._active_stream_seq:
                    break
                piece = pcm16[idx : idx + chunk_bytes]
                if piece:
                    streamed = True
                    on_pcm_chunk(
                        {
                            "type": "vc_live_pcm",
                            "msg_id": assistant_msg_id,
                            "b64": base64.b64encode(piece).decode("ascii"),
                            "sample_rate": 24000,
                        }
                    )
            if streamed and emit_done and (not stream_seq or stream_seq == self._active_stream_seq):
                on_pcm_chunk({"type": "vc_live_pcm_done", "msg_id": assistant_msg_id})
        return b64_wav, mime, tts_ms, streamed

    def _get_brain_short_label(self, brain_id: str) -> str:
        labels = {
            "antigravity_live": "Antigravity Live",
            "gemini_argon": "Gemini 4 Argon",
            "claude_max_opus": "Claude Opus",
            "claude_max_sonnet": "Claude Sonnet",
            "grok_unhinged": "xAI Grok Unhinged",
            "gemini_flash": "Gemini Live Flash",
            "ollama_qwen3_14b": "Qwen 3.5 9B Local",
            "ollama_mistral_24b": "Qwen 3.5 9B Local",
            "ollama": "Qwen 3.5 9B Local",
        }
        return labels.get(brain_id, brain_id)

    async def _generate_panelist_text_and_voice(
        self,
        brain_id: str,
        voice_id: str,
        speech_rate: str,
        system_prompt: str,
        conversation_prompt: str,
        llm_engine: Any,
        settings: Dict[str, Any],
        gemini_key: str,
        xai_key: str,
        privacy_mode: bool,
        zero_api_key: bool,
        shared_stream_msg_id: str,
        on_pcm_chunk: Optional[Callable[[Dict[str, Any]], None]],
        stream_seq: int,
        emit_stream_done: bool,
    ) -> Dict[str, Any]:
        """
        Generates text and streams/synthesizes speech for one panelist in a Roundtable debate.
        Uses `shared_stream_msg_id` for `vc_live_pcm` chunks so Panelist A and Panelist B queue sequentially
        in WebAudio without Panelist B cutting off Panelist A!
        """
        t_llm = time.perf_counter()
        reply_text = ""
        provider_used = brain_id
        model_used = brain_id
        audio_b64 = ""
        audio_mime = "audio/wav"
        llm_latency_ms = 0
        tts_latency_ms = 0
        streamed_live = False
        has_emitted_pcm = False

        def _panelist_pcm_cb(pkt: Dict[str, Any]) -> None:
            nonlocal has_emitted_pcm, streamed_live
            if pkt.get("type") == "vc_live_pcm":
                has_emitted_pcm = True
                streamed_live = True
                if on_pcm_chunk is not None:
                    on_pcm_chunk({**pkt, "msg_id": shared_stream_msg_id})
            elif pkt.get("type") == "vc_live_pcm_done":
                if emit_stream_done and on_pcm_chunk is not None:
                    on_pcm_chunk({"type": "vc_live_pcm_done", "msg_id": shared_stream_msg_id})

        effective_brain_id = brain_id
        if zero_api_key and effective_brain_id not in ("ollama", "ollama_qwen3_14b", "ollama_mistral_24b"):
            effective_brain_id = "ollama_qwen3_14b"

        effective_voice_id = voice_id
        is_male_panelist = is_masculine_voice_id(effective_voice_id)
        if effective_voice_id.startswith("grok:") and not xai_key:
            effective_voice_id = "gemini:Iapetus" if is_male_panelist else "gemini:Sulafat"
        if zero_api_key and effective_voice_id.startswith(("gemini:", "grok:")):
            if is_male_panelist:
                effective_voice_id = "fr-FR-RemyMultilingualNeural"
            else:
                effective_voice_id = "clone:elise_studio_gpu" if self.voice_cloner else "fr-FR-VivienneMultilingualNeural"

        # Fast-path for Gemini Live unified audio-to-audio when using a `gemini:` voice
        if (
            effective_brain_id in ("antigravity_live", "gemini", "gemini_flash", "gemini_argon", "grok_unhinged")
            and not (effective_brain_id == "grok_unhinged" and xai_key)
            and effective_voice_id.startswith("gemini:")
            and gemini_key
        ):
            voice_name = resolve_gemini_voice_name(effective_voice_id.split(":", 1)[1].strip() or "Fola")
            # Use direct low-latency `models/gemini-3.8-live` (budget=0) in Roundtable so panelists
            # attack their thesis/antithesis immediately (~1.1s TTFA, ~3.5s total) without filler preambles!
            panelist_budget = 0
            try:
                (
                    reply_text,
                    audio_b64,
                    llm_latency_ms,
                    tts_latency_ms,
                    streamed_live,
                ) = await self._stream_gemini_live_audio_turn(
                    api_key=gemini_key,
                    voice_name=voice_name,
                    system_prompt=system_prompt,
                    conversation_prompt=conversation_prompt,
                    assistant_msg_id=shared_stream_msg_id,
                    on_pcm_chunk=_panelist_pcm_cb,
                    stream_seq=stream_seq,
                    thinking_budget=panelist_budget,
                    use_warm_pool=False,
                )
                streamed_live = streamed_live or has_emitted_pcm
                provider_used = f"{effective_brain_id}_live"
                model_used = f"{effective_brain_id}-pcm"
            except Exception:
                streamed_live = streamed_live or has_emitted_pcm
                if not streamed_live:
                    reply_text = ""

        if not reply_text.strip() and not streamed_live and not has_emitted_pcm and stream_seq == self._active_stream_seq:
            try:
                if effective_brain_id in ("claude_max_opus", "claude_max_sonnet"):
                    alias = "opus" if effective_brain_id == "claude_max_opus" else "sonnet"
                    reply_text, model_used = await asyncio.to_thread(
                        self._call_claude_max_cli,
                        alias,
                        system_prompt,
                        conversation_prompt,
                        12.0,
                    )
                    provider_used = "claude_max"
                elif effective_brain_id == "grok_unhinged" and xai_key:
                    reply_text, model_used = await asyncio.to_thread(
                        self._call_xai_grok,
                        xai_key,
                        system_prompt,
                        conversation_prompt,
                    )
                    provider_used = "xai_grok"
                elif effective_brain_id in ("antigravity_live", "gemini", "gemini_flash", "gemini_argon") and gemini_key:
                    target_model = "gemini-3.5-flash"
                    reply_text = await asyncio.to_thread(
                        llm_engine._call_gemini,
                        gemini_key,
                        target_model,
                        system_prompt,
                        conversation_prompt,
                    )
                    provider_used = "gemini"
                    model_used = target_model
                else:
                    ollama_model = (
                        DEFAULT_OLLAMA_MODEL
                        if effective_brain_id in ("ollama_qwen3_14b", "ollama_mistral_24b")
                        else (settings.get("ollama_model") or DEFAULT_OLLAMA_MODEL)
                    )
                    try:
                        reply_text = await asyncio.to_thread(
                            llm_engine._call_ollama,
                            ollama_model,
                            system_prompt,
                            conversation_prompt,
                        )
                    except Exception:
                        ollama_model = DEFAULT_OLLAMA_MODEL
                        reply_text = await asyncio.to_thread(
                            llm_engine._call_ollama,
                            ollama_model,
                            system_prompt,
                            conversation_prompt,
                        )
                    reply_text = re.sub(r"<think>[\s\S]*?</think>", "", reply_text or "").strip()
                    provider_used = "ollama_local"
                    model_used = ollama_model
            except Exception as err:
                if gemini_key:
                    try:
                        reply_text = await asyncio.to_thread(
                            llm_engine._call_gemini,
                            gemini_key,
                            "gemini-3.5-flash-lite",
                            system_prompt,
                            conversation_prompt,
                        )
                        provider_used = "gemini (fallback)"
                        model_used = llm_engine._last_gemini_model_used or "gemini-3.5-flash-lite"
                    except Exception:
                        pass
                if not reply_text.strip():
                    reply_text = f"Erreur sur l'intervenante ({brain_id}) : {err}"

            llm_latency_ms = int((time.perf_counter() - t_llm) * 1000)
            reply_text = (reply_text or "").strip()

            # Synthesize/stream the panelist's voice
            if effective_voice_id.startswith("clone:") and self.voice_cloner is not None:
                audio_b64, audio_mime, tts_latency_ms, streamed_live = await self._stream_local_clone_pcm_turn(
                    spoken_text=clean_text_for_speech(reply_text),
                    voice_id=effective_voice_id,
                    speech_rate=speech_rate,
                    assistant_msg_id=shared_stream_msg_id,
                    on_pcm_chunk=on_pcm_chunk,
                    stream_seq=stream_seq,
                    emit_done=emit_stream_done,
                )
            elif (
                effective_voice_id.startswith("gemini:")
                and gemini_key
                and on_pcm_chunk is not None
                and not has_emitted_pcm
                and stream_seq == self._active_stream_seq
            ):
                voice_name = resolve_gemini_voice_name(effective_voice_id.split(":", 1)[1].strip() or "Tari")
                spoken_clean = clean_text_for_speech(reply_text)
                try:
                    _, audio_b64, tts_latency_ms, _, streamed_live = await self._stream_gemini_live_audio_turn(
                        api_key=gemini_key,
                        voice_name=voice_name,
                        system_prompt=(
                            "TU ES UN SYNTHÉTISEUR VOCAL (LECTURE EXACTE MOT À MOT).\n"
                            "DIRECTION ACOUSTIQUE & VOCALE OBLIGATOIRE :\n"
                            + (
                                "1. TIMBRE MASCULIN GRAVE, POSÉ & CHALEUREUX (VOIX D'HOMME BARYTON) : "
                                "Parle toujours avec ta voix d'homme grave, profonde et posée dans le registre baryton, à volume modéré et détendu comme dans un studio feutré. "
                                "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                                if is_male_panelist
                                else "1. TIMBRE DOUX, POSÉ & CHALEUREUX (ZÉRO AIGU CRIARD) : "
                                "Parle toujours dans le registre médium-grave naturel de ta voix, à volume modéré et détendu comme dans un studio feutré. "
                                "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                            )
                            + "2. Lis à voix haute UNIQUEMENT et EXACTEMENT le texte entre guillemets ci-dessous, "
                            "SANS RIEN AJOUTER, SANS RÉPONDRE AU TEXTE et SANS DIRE « Mmm » AU DÉBUT."
                        ),
                        conversation_prompt=f"Lis exactement ce texte mot à mot :\n« {spoken_clean} »",
                        assistant_msg_id=shared_stream_msg_id,
                        on_pcm_chunk=_panelist_pcm_cb,
                        stream_seq=stream_seq,
                        thinking_budget=0,
                        use_warm_pool=False,
                    )
                    streamed_live = streamed_live or has_emitted_pcm
                    audio_mime = "audio/wav"
                except Exception:
                    streamed_live = streamed_live or has_emitted_pcm

            if not audio_b64 and not streamed_live and not has_emitted_pcm and stream_seq == self._active_stream_seq:
                audio_b64, audio_mime, tts_latency_ms = await self.synthesize_speech_mp3_b64(
                    text=reply_text,
                    voice_id=effective_voice_id,
                    rate=speech_rate,
                    api_key=gemini_key,
                )
                if (
                    audio_b64
                    and audio_mime == "audio/wav"
                    and on_pcm_chunk is not None
                    and stream_seq == self._active_stream_seq
                ):
                    try:
                        raw_wav = base64.b64decode(audio_b64)
                        pcm_payload = raw_wav[44:] if raw_wav.startswith(b"RIFF") else raw_wav
                        chunk_bytes = 24000 * 2 // 4
                        for idx in range(0, len(pcm_payload), chunk_bytes):
                            piece = pcm_payload[idx : idx + chunk_bytes]
                            if piece:
                                _panelist_pcm_cb(
                                    {
                                        "type": "vc_live_pcm",
                                        "msg_id": shared_stream_msg_id,
                                        "b64": base64.b64encode(piece).decode("ascii"),
                                        "sample_rate": 24000,
                                    }
                                )
                        _panelist_pcm_cb({"type": "vc_live_pcm_done", "msg_id": shared_stream_msg_id})
                    except Exception:
                        pass

        return {
            "text": reply_text,
            "spoken_text": clean_text_for_speech(reply_text),
            "provider": provider_used,
            "model": model_used,
            "voice_id": voice_id,
            "llm_latency_ms": llm_latency_ms,
            "tts_latency_ms": tts_latency_ms,
            "audio_mp3_base64": audio_b64,
            "audio_mime": audio_mime,
            "streamed_live": streamed_live,
        }

    async def chat_turn(
        self,
        user_text: str,
        llm_engine: Any,
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        brain_id: str = "gemini_argon",
        voice_id: str = "gemini:Fola",
        speech_rate: str = "+6%",
        active_context: Optional[Dict[str, Any]] = None,
        asr_latency_ms: int = 0,
        replace_last_turn: bool = False,
        was_interrupted: bool = False,
        privacy_mode: bool = False,
        zero_api_key: bool = False,
        persona_id: str = "natural",
        roundtable_mode: bool = False,
        roundtable_brain_a: str = "gemini_argon",
        roundtable_voice_a: str = "gemini:Fola",
        roundtable_brain_b: str = "claude_max_opus",
        roundtable_voice_b: str = "gemini:Tari",
        roundtable_style: str = "clash_constructif",
        on_pcm_chunk: Optional[Callable[[Dict[str, Any]], None]] = None,
    ) -> Dict[str, Any]:
        clean_user = (user_text or "").strip()
        if not clean_user:
            raise ValueError("Message vocal vide.")

        user_display_name = str((settings or {}).get("user_display_name") or "").strip()
        user_name = user_display_name if user_display_name else "l'utilisateur"
        user_pronoun = user_display_name if user_display_name else "l'utilisateur"

        # Invalidate any previously running WebSocket PCM stream so two voices never overlap!
        self._active_stream_seq += 1
        stream_seq = self._active_stream_seq

        if not privacy_mode and replace_last_turn and len(self.messages) >= 2:
            if self.messages[-1].get("role") == "assistant" and self.messages[-2].get("role") == "user":
                self.messages = self.messages[:-2]
            elif self.messages[-1].get("role") == "user":
                self.messages = self.messages[:-1]

        user_msg = {
            "id": f"msg_{uuid.uuid4().hex[:10]}",
            "role": "user",
            "text": clean_user,
            "created_at": time.strftime("%H:%M:%S"),
            "asr_latency_ms": asr_latency_ms,
            "privacy_mode": privacy_mode,
        }
        if not privacy_mode:
            self.messages.append(user_msg)

        ctx_block = ""
        if active_context:
            app_name = active_context.get("app_name") or ""
            win_title = active_context.get("window_title") or ""
            sel_text = (active_context.get("selected_text") or "").strip()
            cursor_before = (active_context.get("cursor_before") or "").strip()
            last_dict = (active_context.get("last_dictation") or "").strip()
            ax_terms = active_context.get("ax_terms") or []
            basket_items = active_context.get("context_basket") or []
            vision_ocr = (active_context.get("vision_ocr") or "").strip()
            ctx_parts = []
            if app_name or win_title:
                ctx_parts.append(f"- Fenêtre / IDE actif de {user_name} : {app_name} ({win_title})")
            if ax_terms:
                ctx_parts.append(f"- Symboles / fichiers / éléments visibles à l'écran (UIA Live) : {', '.join(str(t) for t in ax_terms[:35])}")
            if sel_text:
                ctx_parts.append(f"- Texte / code sélectionné à l'écran :\n\"\"\"\n{sel_text[:1500]}\n\"\"\"")
            elif cursor_before:
                ctx_parts.append(f"- Texte / code sous le curseur :\n\"\"\"\n{cursor_before[-600:]}\n\"\"\"")
            if basket_items:
                b_txt = "\n".join(f"  [Bloc #{it.get('index', i+1)} - {it.get('label', '')}]: {str(it.get('content', ''))[:400]}" for i, it in enumerate(basket_items[:4]))
                ctx_parts.append(f"- Panier de contexte actif (Alt+Shift+!) :\n{b_txt}")
            if vision_ocr:
                ctx_parts.append(f"- Zone écran capturée (Vision OCR Alt+!) :\n\"\"\"\n{vision_ocr[:600]}\n\"\"\"")
            if last_dict:
                ctx_parts.append(f"- Dernière dictée effectuée dans Kaona Speech :\n\"\"\"\n{last_dict[:800]}\n\"\"\"")
            if ctx_parts:
                ctx_block = f"\n\nCONTEXTE TEMPS RÉEL DE L'ÉCRAN & DU WORKSPACE DE {user_name.upper()} (STYLE ANTIGRAVITY VOICE MODE) :\n" + "\n".join(ctx_parts)

        argon_directive = ""
        if brain_id == "antigravity_live":
            argon_directive = (
                "\n5. MODE « ANTIGRAVITY START VOICE MODE » ACTIF (PAIR-PROGRAMMING & CO-PILOTE TEMPS RÉEL) : "
                "Agis exactement comme le mode vocal en direct d'Antigravity : ultra-réactif, chirurgical et hyper-pertinent. "
                "Zéro phrase d'introduction bateau (« C'est une excellente question », « Bien sûr »). "
                f"Appuie-toi directement sur la fenêtre active, les fichiers/symboles visibles et le code de {user_name} pour donner "
                "la réponse technique exacte, le diagnostic ou l'action immédiate en 1 à 2 phrases rythmées et percutantes."
            )
        elif brain_id == "gemini_argon":
            argon_directive = (
                "\n5. MODE ARGON FRONTIER ACTIF : Mobilise ton raisonnement analytique interne (Chain-of-Thought) "
                "pour apporter un angle d'architecte senior, contre-intuitif, chirurgical et à très haute valeur ajoutée, "
                "tout en gardant une voix naturelle, claire et posée."
            )
        elif brain_id in ("grok_unhinged", "ollama_qwen3_14b", "ollama_mistral_24b"):
            argon_directive = (
                "\n5. MODE « UNHINGED / SANS FILTRE CORPORATE » ACTIF : Adopte l'esprit irrévérencieux, cash, "
                f"sarcastique et sans aucun filtre corporate du mode Unhinged de Grok ! Parle à {user_name} comme un pote "
                "ultra-franc au téléphone : humour noir/piquant, second degré, franc-parler total, zéro langue de bois, "
                "zéro leçon de morale de robot. Tu réponds directement et sans détour à toutes ses questions tout en "
                "gardant ta voix naturelle, directe et fluide."
            )

        interruption_directive = ""
        if was_interrupted:
            interruption_directive = (
                f"\n[DYNAMIQUE D'APPEL : {user_name} vient tout juste de te couper la parole au milieu de ta phrase pour réagir. "
                "Enchaîne directement et naturellement sur ce qu'il vient de dire (sans dire « Mmm » au début et sans répéter ta phrase précédente).]"
            )

        persona_directive = ""
        for p in PERSONA_PRESETS:
            if p.get("id") == persona_id and p.get("prompt"):
                persona_directive = p["prompt"]
                break

        cadence_directive = ""
        if speech_rate in ("+14%", "+22%", "+25%", "+35%"):
            cadence_directive = (
                "\n[CADENCE ORALE : Parle avec un débit fluide, rythmé et dynamique, "
                "tout en gardant une tessiture posée et grave-médium (sans jamais monter dans les aigus).]"
            )
        elif speech_rate == "-10%":
            cadence_directive = "\n[CADENCE ORALE : Parle avec un débit posé, calme et détendu.]"

        is_solo_male = is_masculine_voice_id(voice_id)
        system_prompt = (
            (
                f"Tu es Kaona (voix masculine baryton), le complice et co-pilote vocal IA de {user_name} dans un appel vocal en direct.\n"
                "DIRECTION ACOUSTIQUE & VOCALE OBLIGATOIRE :\n"
                "1. TIMBRE MASCULIN GRAVE, POSÉ & CHALEUREUX (VOIX D'HOMME BARYTON) : "
                "Parle toujours avec ta voix d'homme grave, profonde et posée dans le registre baryton, à volume modéré et détendu comme dans un studio feutré. "
                "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                if is_solo_male
                else f"Tu es Kaona, la complice et co-pilote vocale IA de {user_name} dans un appel vocal en direct.\n"
                "DIRECTION ACOUSTIQUE & VOCALE OBLIGATOIRE :\n"
                "1. TIMBRE DOUX, POSÉ & CHALEUREUX (ZÉRO AIGU CRIARD) : "
                "Parle toujours dans le registre médium-grave naturel de ta voix, à volume modéré et détendu comme dans un studio feutré. "
                "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
            )
            + "2. ZÉRO « MMM » AU DÉBUT : Ne commence jamais tes phrases par « Mmm », « Mmh », « Hmm » ou un soupir. "
            "Commence directement ta phrase avec une voix douce, ronde et naturelle.\n"
            f"3. CONCISION ORALE : Réponds en 1 à 3 phrases fluides (20 à 50 mots maximum sauf si {user_name} demande explicitement un long développement), "
            "sans jamais faire de liste à puces ni de Markdown.\n"
            f"4. Tutoie toujours {user_name} avec complicité et finesse."
            f"{argon_directive}"
            f"{persona_directive}"
            f"{cadence_directive}"
            f"{interruption_directive}"
            f"{ctx_block}"
        )

        recent_turns = [] if privacy_mode else self.messages[-11:-1]
        history_lines: List[str] = []
        for m in recent_turns:
            role_label = user_name if m.get("role") == "user" else "Kaona"
            cleaned_hist_txt = re.sub(
                r"^\s*(?:m+h*|h+m+|euh+)(?:[\s,.\-…!?:;]+|$)",
                "",
                str(m.get("text", "")),
                flags=re.IGNORECASE,
            ).strip()
            history_lines.append(f"{role_label}: {cleaned_hist_txt}")
        if history_lines:
            conversation_prompt = (
                "HISTORIQUE RÉCENT DE LA CONVERSATION VOCALE :\n"
                + "\n".join(history_lines)
                + f"\n\nNOUVELLE INTERVENTION ORALE DE {user_name.upper()} :\n{clean_user}\n\n"
                f"Réponds directement à {user_name} avec une voix posée, douce, ronde et chaleureuse dans le médium-grave (SANS monter dans les aigus et SANS « Mmm » au début) :"
            )
        else:
            conversation_prompt = (
                f"{clean_user}\n\n"
                "[Réponds directement avec une voix posée, douce, ronde et chaleureuse dans le médium-grave, sans monter dans les aigus et sans « Mmm » au début.]"
            )

        t_llm = time.perf_counter()
        reply_text = ""
        provider_used = brain_id
        model_used = brain_id
        gemini_key = "" if zero_api_key else (api_keys.get("GEMINI_API_KEY") or "").strip()
        raw_xai_key = "" if zero_api_key else (api_keys.get("XAI_API_KEY") or "").strip()
        xai_key = "" if (not raw_xai_key or raw_xai_key == self._xai_depleted_key) else raw_xai_key

        # =====================================================================
        # MODE TABLE RONDE CONTRADICTOIRE À 2 VOIX (ex: Gemini 4 Argon vs Claude Opus)
        # =====================================================================
        if roundtable_mode:
            shared_stream_id = f"rt_{uuid.uuid4().hex[:10]}"
            label_a = self._get_brain_short_label(roundtable_brain_a)
            label_b = self._get_brain_short_label(roundtable_brain_b)

            # Ensure the two voices are distinct even if the user accidentally picked the same one
            eff_voice_a = roundtable_voice_a or "gemini:Fola"
            eff_voice_b = roundtable_voice_b or "gemini:Iapetus"
            if eff_voice_b == eff_voice_a:
                eff_voice_b = "gemini:Iapetus" if eff_voice_a != "gemini:Iapetus" else "gemini:Fola"

            is_male_a = is_masculine_voice_id(eff_voice_a)
            is_male_b = is_masculine_voice_id(eff_voice_b)
            title_a = f"Intervenant A • {label_a}" if is_male_a else f"Intervenante A • {label_a}"
            title_b = f"Intervenant B • {label_b}" if is_male_b else f"Intervenante B • {label_b}"
            colleague_ref = "ton collègue" if is_male_a else "ta collègue"

            if roundtable_style == "architect_redteam":
                role_a_desc = (
                    f"Tu es {'le Premier Intervenant' if is_male_a else 'la Première Intervenante'} ({label_a}) de la Table Ronde : "
                    "Rôle VISION PRODUIT & ARCHITECTURE. Propose une piste ambitieuse, concrète et structurée en 2 phrases percutantes."
                )
                role_b_desc = (
                    f"Tu es {'le Deuxième Intervenant' if is_male_b else 'la Deuxième Intervenante'} ({label_b}) de la Table Ronde : "
                    "Rôle CRASH-TEST & RED-TEAM. Attaque les risques cachés, failles d'architecture ou limites d'échelle "
                    f"de ce que vient de proposer {colleague_ref} ({label_a}) et donne un contre-plan chirurgical en 2 phrases."
                )
            elif roundtable_style == "brainstorm_duet":
                role_a_desc = (
                    f"Tu es {'le Premier Intervenant' if is_male_a else 'la Première Intervenante'} ({label_a}) de la Table Ronde. "
                    "Lance une première idée forte et originale en 2 phrases directes."
                )
                role_b_desc = (
                    f"Tu es {'le Deuxième Intervenant' if is_male_b else 'la Deuxième Intervenante'} ({label_b}) de la Table Ronde. "
                    f"Rebondis sur l'idée de {colleague_ref} ({label_a}) en la poussant encore plus loin avec un angle inattendu en 2 phrases."
                )
            else:
                role_a_desc = (
                    f"Tu es {'le Premier Intervenant' if is_male_a else 'la Première Intervenante'} ({label_a}) dans un débat contradictoire en Table Ronde. "
                    "Défends une thèse claire, analytique et tranchée en 2 phrases fluides."
                )
                role_b_desc = (
                    f"Tu es {'le Deuxième Intervenant' if is_male_b else 'la Deuxième Intervenante'} ({label_b}) dans un débat contradictoire en Table Ronde. "
                    f"Prends le contre-pied critique ou apporte l'angle mort majeur que {colleague_ref} ({label_a}) n'a pas vu, "
                    "avec un contre-argument incisif en 2 phrases fluides."
                )

            sys_a = (
                f"{role_a_desc}\n"
                "DIRECTION ACOUSTIQUE & VOCALE OBLIGATOIRE :\n"
                + (
                    "1. TIMBRE MASCULIN GRAVE, POSÉ & CHALEUREUX (VOIX D'HOMME BARYTON) : "
                    "Parle toujours avec ta voix d'homme grave, profonde et posée dans le registre baryton, à volume modéré et détendu comme dans un studio feutré. "
                    "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                    if is_male_a
                    else "1. TIMBRE DOUX, POSÉ & CHALEUREUX (ZÉRO AIGU CRIARD) : "
                    "Parle toujours dans le registre médium-grave naturel de ta voix, à volume modéré et détendu comme dans un studio feutré. "
                    "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                )
                + "2. ZÉRO « MMM » AU DÉBUT : Attaque ta phrase dès la première syllabe avec une voix douce, ronde et naturelle.\n"
                "3. Réponds en 2 phrases maximum (25 à 45 mots), sans liste à puces ni Markdown, pour laisser la parole juste après.\n"
                "4. Tutoie ton interlocuteur naturellement."
                f"{ctx_block}"
            )

            res_a = await self._generate_panelist_text_and_voice(
                brain_id=roundtable_brain_a,
                voice_id=eff_voice_a,
                speech_rate=speech_rate,
                system_prompt=sys_a,
                conversation_prompt=conversation_prompt,
                llm_engine=llm_engine,
                settings=settings,
                gemini_key=gemini_key,
                xai_key=xai_key,
                privacy_mode=privacy_mode,
                zero_api_key=zero_api_key,
                shared_stream_msg_id=shared_stream_id,
                on_pcm_chunk=on_pcm_chunk,
                stream_seq=stream_seq,
                emit_stream_done=False,
            )

            msg_a = {
                "id": f"msg_{uuid.uuid4().hex[:10]}",
                "role": "assistant",
                "roundtable_speaker": "A",
                "speaker_label": title_a,
                "text": res_a["text"],
                "spoken_text": res_a["spoken_text"],
                "created_at": time.strftime("%H:%M:%S"),
                "provider": res_a["provider"],
                "model": res_a["model"],
                "voice_id": eff_voice_a,
                "asr_latency_ms": asr_latency_ms,
                "llm_latency_ms": res_a["llm_latency_ms"],
                "tts_latency_ms": res_a["tts_latency_ms"],
                "audio_mp3_base64": res_a["audio_mp3_base64"],
                "audio_mime": res_a["audio_mime"],
                "streamed_live": res_a["streamed_live"],
                "privacy_mode": privacy_mode,
                "zero_api_key": zero_api_key,
            }
            if not privacy_mode:
                self.messages.append(msg_a)
                if on_pcm_chunk is not None and stream_seq == self._active_stream_seq:
                    on_pcm_chunk(
                        {
                            "type": "vc_roundtable_partial",
                            "messages": self.messages[-30:],
                            "active_speaker": "B",
                        }
                    )

            # Inject a natural 340ms acoustic breathing pause between Speaker A and Speaker B in the live PCM stream
            if res_a["streamed_live"] and on_pcm_chunk is not None and stream_seq == self._active_stream_seq:
                silence_pcm = b"\x00" * (int(24000 * 0.34) * 2)
                on_pcm_chunk(
                    {
                        "type": "vc_live_pcm",
                        "msg_id": shared_stream_id,
                        "b64": base64.b64encode(silence_pcm).decode("ascii"),
                        "sample_rate": 24000,
                    }
                )

            sys_b = (
                f"{role_b_desc}\n"
                "DIRECTION ACOUSTIQUE & VOCALE OBLIGATOIRE :\n"
                + (
                    "1. TIMBRE MASCULIN GRAVE, POSÉ & CHALEUREUX (VOIX D'HOMME BARYTON) : "
                    "Parle toujours avec ta voix d'homme grave, profonde et posée dans le registre baryton, à volume modéré et détendu comme dans un studio feutré. "
                    "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                    if is_male_b
                    else "1. TIMBRE DOUX, POSÉ & CHALEUREUX (ZÉRO AIGU CRIARD) : "
                    "Parle toujours dans le registre médium-grave naturel de ta voix, à volume modéré et détendu comme dans un studio feutré. "
                    "Ne force JAMAIS ta voix et ne monte JAMAIS dans les aigus.\n"
                )
                + "2. ZÉRO « MMM » AU DÉBUT : Attaque ta phrase dès le premier mot avec une voix douce, ronde et directe.\n"
                f"3. Réagis directement à ce que vient de dire {colleague_ref} en 2 phrases maximum (25 à 50 mots), sans liste ni Markdown.\n"
                f"4. Tutoie ton interlocuteur et interpelle naturellement l'argument de {colleague_ref}."
                f"{ctx_block}"
            )
            conv_b = (
                f"QUESTION / SUJET INITIAL :\n{clean_user}\n\n"
                f"INTERVENTION DE {colleague_ref.upper()} ({label_a}) QUI VIENT DE PARLER AVANT TOI :\n"
                f"« {res_a['text']} »\n\n"
                "Prends maintenant la parole à ton tour pour challenger, contredire constructivement ou compléter son propos "
                + (
                    "(avec une voix d'homme grave, posée et chaleureuse dans le registre baryton, sans monter dans les aigus et sans aucun « Mmm » au début) :"
                    if is_male_b
                    else "(avec un timbre doux, posé et chaleureux dans le médium-grave, sans monter dans les aigus et sans aucun « Mmm » au début) :"
                )
            )

            res_b = await self._generate_panelist_text_and_voice(
                brain_id=roundtable_brain_b,
                voice_id=eff_voice_b,
                speech_rate=speech_rate,
                system_prompt=sys_b,
                conversation_prompt=conv_b,
                llm_engine=llm_engine,
                settings=settings,
                gemini_key=gemini_key,
                xai_key=xai_key,
                privacy_mode=privacy_mode,
                zero_api_key=zero_api_key,
                shared_stream_msg_id=shared_stream_id,
                on_pcm_chunk=on_pcm_chunk,
                stream_seq=stream_seq,
                emit_stream_done=True,
            )

            # Ensure stream done is signaled if A streamed live but B used non-streaming fallback
            if (
                res_a["streamed_live"]
                and not res_b["streamed_live"]
                and on_pcm_chunk is not None
                and stream_seq == self._active_stream_seq
            ):
                on_pcm_chunk({"type": "vc_live_pcm_done", "msg_id": shared_stream_id})

            msg_b = {
                "id": f"msg_{uuid.uuid4().hex[:10]}",
                "role": "assistant",
                "roundtable_speaker": "B",
                "speaker_label": title_b,
                "text": res_b["text"],
                "spoken_text": res_b["spoken_text"],
                "created_at": time.strftime("%H:%M:%S"),
                "provider": res_b["provider"],
                "model": res_b["model"],
                "voice_id": eff_voice_b,
                "asr_latency_ms": 0,
                "llm_latency_ms": res_b["llm_latency_ms"],
                "tts_latency_ms": res_b["tts_latency_ms"],
                "audio_mp3_base64": res_b["audio_mp3_base64"],
                "audio_mime": res_b["audio_mime"],
                "streamed_live": res_b["streamed_live"] or res_a["streamed_live"],
                "privacy_mode": privacy_mode,
                "zero_api_key": zero_api_key,
            }
            if not privacy_mode:
                self.messages.append(msg_b)

            return {
                "user_message": user_msg,
                "assistant_message": msg_b,
                "roundtable_messages": [msg_a, msg_b],
                "messages": [] if privacy_mode else self.messages[-30:],
                "privacy_mode": privacy_mode,
                "roundtable_mode": True,
            }

        assistant_msg_id = f"msg_{uuid.uuid4().hex[:10]}"
        audio_b64 = ""
        audio_mime = "audio/wav"
        llm_latency_ms = 0
        tts_latency_ms = 0
        streamed_live = False
        has_emitted_pcm = False

        def _tracked_pcm_chunk(pkt: Dict[str, Any]) -> None:
            nonlocal has_emitted_pcm, streamed_live
            if pkt.get("type") == "vc_live_pcm":
                has_emitted_pcm = True
                streamed_live = True
            if on_pcm_chunk is not None:
                on_pcm_chunk(pkt)

        # In strict Zero-API-Key Privacy Mode, force 100% local execution via Ollama / local engine!
        effective_brain_id = brain_id
        if zero_api_key and effective_brain_id not in ("ollama", "ollama_qwen3_14b", "ollama_mistral_24b"):
            effective_brain_id = "ollama_qwen3_14b"

        # Fast-path 0: Native xAI Grok Realtime Voice WebSocket (`wss://api.x.ai/v1/realtime`) if a `grok:` voice & XAI_API_KEY are set
        if voice_id.startswith("grok:") and xai_key and not zero_api_key:
            grok_voice = voice_id.split(":", 1)[1].strip() or "Ara"
            try:
                (
                    reply_text,
                    audio_b64,
                    llm_latency_ms,
                    tts_latency_ms,
                    streamed_live,
                ) = await self._stream_grok_realtime_audio_turn(
                    xai_key=xai_key,
                    grok_voice=grok_voice,
                    system_prompt=system_prompt,
                    conversation_prompt=conversation_prompt,
                    assistant_msg_id=assistant_msg_id,
                    on_pcm_chunk=_tracked_pcm_chunk,
                    stream_seq=stream_seq,
                )
                streamed_live = streamed_live or has_emitted_pcm
                provider_used = "xai_grok_realtime"
                model_used = f"grok-realtime-{grok_voice.lower()}"
            except Exception as grok_ws_err:
                if "403" in str(grok_ws_err) or "401" in str(grok_ws_err):
                    self._xai_depleted_key = xai_key
                    xai_key = ""
                streamed_live = streamed_live or has_emitted_pcm
                if not streamed_live:
                    reply_text = ""

        # If user selected a `grok:` voice without active XAI_API_KEY credits, map smoothly to Sulafat / Iapetus
        effective_voice_id = voice_id
        if effective_voice_id.startswith("grok:") and not xai_key:
            effective_voice_id = "gemini:Iapetus" if is_solo_male else "gemini:Sulafat"
        if zero_api_key and effective_voice_id.startswith(("gemini:", "grok:")):
            effective_voice_id = "fr-FR-RemyMultilingualNeural" if is_solo_male else "fr-FR-VivienneMultilingualNeural"

        # Fast-path 1: Unified Gemini 3.8 Live / 3.1 Live WebSocket PCM (~330-500ms TTFA via Pre-Warmed Session!)
        if (
            not streamed_live
            and not has_emitted_pcm
            and not reply_text.strip()
            and effective_brain_id in ("antigravity_live", "gemini", "gemini_flash", "gemini_argon", "grok_unhinged")
            and not (effective_brain_id == "grok_unhinged" and xai_key)
            and effective_voice_id.startswith("gemini:")
            and gemini_key
        ):
            voice_name = resolve_gemini_voice_name(effective_voice_id.split(":", 1)[1].strip() or "Fola")
            live_thinking_budget = 0 if is_solo_male else (128 if effective_brain_id == "gemini_argon" else 0)
            try:
                (
                    reply_text,
                    audio_b64,
                    llm_latency_ms,
                    tts_latency_ms,
                    streamed_live,
                ) = await self._stream_gemini_live_audio_turn(
                    api_key=gemini_key,
                    voice_name=voice_name,
                    system_prompt=system_prompt,
                    conversation_prompt=conversation_prompt,
                    assistant_msg_id=assistant_msg_id,
                    on_pcm_chunk=_tracked_pcm_chunk,
                    stream_seq=stream_seq,
                    thinking_budget=live_thinking_budget,
                    use_warm_pool=True,
                )
                streamed_live = streamed_live or has_emitted_pcm
                if effective_brain_id == "antigravity_live":
                    provider_used = "antigravity_live"
                    model_used = f"antigravity-3.8-live-{voice_name.lower()}-pcm"
                elif effective_brain_id == "grok_unhinged":
                    provider_used = "unhinged_live"
                    model_used = f"grok-unhinged-{voice_name.lower()}-pcm"
                elif effective_brain_id == "gemini_argon":
                    provider_used = "gemini_argon_live"
                    model_used = f"gemini-4-argon-ws-{voice_name.lower()}-pcm"
                else:
                    provider_used = "gemini_live"
                    model_used = f"gemini-3.8-live-{voice_name.lower()}-pcm"
            except Exception:
                streamed_live = streamed_live or has_emitted_pcm
                if not streamed_live:
                    reply_text = ""

        if not reply_text.strip() and not streamed_live and not has_emitted_pcm and stream_seq == self._active_stream_seq:
            try:
                if effective_brain_id == "grok_unhinged" and xai_key:
                    reply_text, model_used = await asyncio.to_thread(
                        self._call_xai_grok,
                        xai_key,
                        system_prompt,
                        conversation_prompt,
                    )
                    provider_used = "xai_grok"
                elif effective_brain_id in ("grok_unhinged", "ollama", "ollama_qwen3_14b", "ollama_mistral_24b"):
                    if effective_brain_id in ("ollama_qwen3_14b", "ollama_mistral_24b"):
                        ollama_model = DEFAULT_OLLAMA_MODEL
                    else:
                        ollama_model = settings.get("ollama_model") or DEFAULT_OLLAMA_MODEL
                    try:
                        reply_text = await asyncio.to_thread(
                            llm_engine._call_ollama,
                            ollama_model,
                            system_prompt,
                            conversation_prompt,
                        )
                    except Exception:
                        ollama_model = DEFAULT_OLLAMA_MODEL
                        reply_text = await asyncio.to_thread(
                            llm_engine._call_ollama,
                            ollama_model,
                            system_prompt,
                            conversation_prompt,
                        )
                    # Strip any `<think>...</think>` blocks if produced by Qwen3
                    reply_text = re.sub(r"<think>[\s\S]*?</think>", "", reply_text or "").strip()
                    provider_used = "local_rtx4070_zero_trace" if privacy_mode else "ollama_local"
                    model_used = ollama_model
                elif effective_brain_id in ("antigravity_live", "gemini", "gemini_flash", "gemini_argon"):
                    if not gemini_key:
                        raise RuntimeError("Aucune clé Gemini configurée")
                    target_model = "gemini-3-flash-preview" if effective_brain_id == "gemini_argon" else "gemini-3.5-flash-lite"
                    reply_text = await asyncio.to_thread(
                        llm_engine._call_gemini,
                        gemini_key,
                        target_model,
                        system_prompt,
                        conversation_prompt,
                    )
                    provider_used = "gemini"
                    model_used = llm_engine._last_gemini_model_used or target_model
                elif effective_brain_id in ("claude_max_opus", "claude_max_sonnet"):
                    alias = "opus" if effective_brain_id == "claude_max_opus" else "sonnet"
                    reply_text, model_used = await asyncio.to_thread(
                        self._call_claude_max_cli,
                        alias,
                        system_prompt,
                        conversation_prompt,
                    )
                    provider_used = "claude_max"
            except Exception as primary_err:
                if gemini_key and brain_id not in ("gemini", "gemini_flash"):
                    try:
                        reply_text = await asyncio.to_thread(
                            llm_engine._call_gemini,
                            gemini_key,
                            "gemini-3.5-flash-lite",
                            system_prompt,
                            conversation_prompt,
                        )
                        provider_used = "gemini (fallback)"
                        model_used = llm_engine._last_gemini_model_used or "gemini-3.5-flash-lite"
                    except Exception:
                        pass
                if not reply_text.strip() and (self._claude_cli_path or find_claude_cli_path()):
                    try:
                        reply_text, model_used = await asyncio.to_thread(
                            self._call_claude_max_cli,
                            "opus",
                            system_prompt,
                            conversation_prompt,
                        )
                        provider_used = "claude_max (fallback)"
                    except Exception:
                        pass
                if not reply_text.strip():
                    reply_text = (
                        f"Je t'ai bien entendu dire : « {clean_user} ». "
                        f"Cependant le moteur IA ({brain_id}) a renvoyé une erreur : {primary_err}"
                    )

            llm_latency_ms = int((time.perf_counter() - t_llm) * 1000)
            reply_text = (reply_text or "").strip()

            # Stream TTS via Local GPU Clone or Gemini Live WebSocket (~450ms TTFA)
            if (
                effective_voice_id.startswith("clone:")
                and self.voice_cloner is not None
                and not has_emitted_pcm
                and stream_seq == self._active_stream_seq
            ):
                audio_b64, audio_mime, tts_latency_ms, streamed_live = await self._stream_local_clone_pcm_turn(
                    spoken_text=clean_text_for_speech(reply_text),
                    voice_id=effective_voice_id,
                    speech_rate=speech_rate,
                    assistant_msg_id=assistant_msg_id,
                    on_pcm_chunk=_tracked_pcm_chunk if on_pcm_chunk is not None else None,
                    stream_seq=stream_seq,
                    emit_done=True,
                )
            elif (
                effective_voice_id.startswith("gemini:")
                and gemini_key
                and on_pcm_chunk is not None
                and not has_emitted_pcm
                and stream_seq == self._active_stream_seq
            ):
                voice_name = resolve_gemini_voice_name(effective_voice_id.split(":", 1)[1].strip() or "Sulafat")
                try:
                    _, audio_b64, tts_latency_ms, _, streamed_live = await self._stream_gemini_live_audio_turn(
                        api_key=gemini_key,
                        voice_name=voice_name,
                        system_prompt=(
                            "TU ES UN SYNTHÉTISEUR VOCAL (LECTURE EXACTE MOT À MOT).\n"
                            + (
                                "TIMBRE MASCULIN GRAVE, POSÉ & CHALEUREUX (VOIX D'HOMME BARYTON) : Prononce exactement et uniquement le texte ci-dessous "
                                "avec ta voix d'homme grave, profonde et posée dans le registre baryton (sans aucun « Mmm » au début), sans ajouter ni modifier aucun mot."
                                if is_solo_male
                                else "Prononce exactement et uniquement le texte ci-dessous "
                                "avec une attaque vocale claire, directe et naturelle dès le premier mot (sans aucun « Mmm » ni effet trop velouté au début), "
                                "sans ajouter ni modifier aucun mot."
                            )
                        ),
                        conversation_prompt=clean_text_for_speech(reply_text),
                        assistant_msg_id=assistant_msg_id,
                        on_pcm_chunk=_tracked_pcm_chunk,
                        stream_seq=stream_seq,
                    )
                    streamed_live = streamed_live or has_emitted_pcm
                    audio_mime = "audio/wav"
                except Exception:
                    streamed_live = streamed_live or has_emitted_pcm
                    if not streamed_live:
                        audio_b64 = ""

            if not audio_b64 and not streamed_live and not has_emitted_pcm and stream_seq == self._active_stream_seq:
                audio_b64, audio_mime, tts_latency_ms = await self.synthesize_speech_mp3_b64(
                    text=reply_text,
                    voice_id=effective_voice_id,
                    rate=speech_rate,
                    api_key=gemini_key,
                )

        assistant_msg = {
            "id": assistant_msg_id,
            "role": "assistant",
            "text": reply_text,
            "spoken_text": clean_text_for_speech(reply_text),
            "created_at": time.strftime("%H:%M:%S"),
            "provider": provider_used,
            "model": model_used,
            "voice_id": voice_id,
            "asr_latency_ms": asr_latency_ms,
            "llm_latency_ms": llm_latency_ms,
            "tts_latency_ms": tts_latency_ms,
            "audio_mp3_base64": audio_b64,
            "audio_mime": audio_mime,
            "streamed_live": streamed_live,
            "privacy_mode": privacy_mode,
            "zero_api_key": zero_api_key,
        }
        if not privacy_mode:
            self.messages.append(assistant_msg)
        return {
            "user_message": user_msg,
            "assistant_message": assistant_msg,
            "messages": [] if privacy_mode else self.messages[-30:],
            "privacy_mode": privacy_mode,
        }
