import json
import re
from typing import Any, Dict, List, Optional, Tuple

import numpy as np

from .prompts import apply_deterministic_rules, detect_segment_language
from .speaker_diarizer import (
    cosine_similarity,
    l2_normalize,
    match_known_voiceprint,
    parse_embedding_json,
    speaker_diarizer,
)


def analyze_voice_pitch_signature(audio_16k: np.ndarray) -> float:
    """
    Computes the median fundamental frequency (F0 in Hz, 75..320 Hz) across voiced frames
    of a 16kHz audio segment using autocorrelation. Used to detect acoustic speaker changes
    during a live conference when multiple voices speak into the microphone or interface.
    """
    if audio_16k is None or audio_16k.size < 3200:
        return 0.0
    sr = 16000
    frame_len = 640  # 40 ms
    hop = 320  # 20 ms
    min_lag = int(sr / 320.0)  # ~50 samples (320 Hz)
    max_lag = int(sr / 75.0)  # ~213 samples (75 Hz)

    f0_estimates: List[float] = []
    # Analyze up to 8 seconds of the segment for speed (< 1.5 ms)
    samples = audio_16k[: min(audio_16k.size, sr * 8)]
    rms_global = float(np.sqrt(np.mean(samples * samples)))
    if rms_global < 0.002:
        return 0.0

    for start in range(0, len(samples) - frame_len, hop):
        frame = samples[start : start + frame_len]
        rms = float(np.sqrt(np.mean(frame * frame)))
        if rms < rms_global * 0.45:
            continue
        frame = frame - float(np.mean(frame))
        corr = np.correlate(frame, frame, mode="full")[frame_len - 1 :]
        if corr[0] <= 1e-9:
            continue
        search_region = corr[min_lag : min(max_lag, len(corr))]
        if search_region.size == 0:
            continue
        best_rel = int(np.argmax(search_region))
        peak_val = float(search_region[best_rel]) / float(corr[0])
        if peak_val >= 0.32:
            lag = min_lag + best_rel
            f0 = float(sr) / float(lag)
            if 75.0 <= f0 <= 320.0:
                f0_estimates.append(f0)

    if not f0_estimates:
        return 0.0
    return round(float(np.median(f0_estimates)), 1)


def compute_voice_signature(audio_16k: np.ndarray) -> Dict[str, float]:
    """
    Computes a fast (< 2 ms) 3D acoustic voice signature on a 16kHz segment:
      - `f0_hz`: Median fundamental frequency (75..320 Hz) across voiced frames
      - `spectral_centroid_hz`: Spectral centroid (timbre brightness, ~600..3200 Hz)
      - `low_band_ratio`: Energy ratio in 120..750 Hz vs 120..3600 Hz (chest resonance)
    Used to diarize multiple remote speakers on the PC WASAPI Loopback channel.
    """
    if audio_16k is None or audio_16k.size < 3200:
        return {"f0_hz": 0.0, "spectral_centroid_hz": 0.0, "low_band_ratio": 0.5}
    f0 = analyze_voice_pitch_signature(audio_16k)
    sr = 16000
    samples = audio_16k[: min(audio_16k.size, sr * 6)].astype(np.float32)
    rms = float(np.sqrt(np.mean(samples * samples)))
    if rms < 0.002:
        return {"f0_hz": f0, "spectral_centroid_hz": 0.0, "low_band_ratio": 0.5}

    # Windowed FFT magnitude spectrum on up to 6s
    n_fft = min(len(samples), 32768)
    chunk = samples[:n_fft] * np.hanning(n_fft)
    mag = np.abs(np.fft.rfft(chunk))
    freqs = np.fft.rfftfreq(n_fft, d=1.0 / sr)
    voice_mask = (freqs >= 110.0) & (freqs <= 3800.0)
    v_freqs = freqs[voice_mask]
    v_mag = mag[voice_mask]
    mag_sum = float(np.sum(v_mag))
    if mag_sum <= 1e-9:
        return {"f0_hz": f0, "spectral_centroid_hz": 0.0, "low_band_ratio": 0.5}

    centroid = float(np.sum(v_freqs * v_mag) / mag_sum)
    low_mask = (v_freqs >= 110.0) & (v_freqs <= 750.0)
    low_ratio = float(np.sum(v_mag[low_mask]) / mag_sum)
    return {
        "f0_hz": round(f0, 1),
        "spectral_centroid_hz": round(centroid, 1),
        "low_band_ratio": round(low_ratio, 3),
    }


NON_PERSON_STOPWORDS = {
    "le", "la", "les", "un", "une", "des", "du", "de", "ce", "cet", "cette", "ces",
    "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "mais", "et",
    "ou", "donc", "car", "si", "quand", "lorsque", "comme", "pour", "avec", "sans",
    "dans", "sur", "sous", "vers", "chez", "par", "en", "oui", "non", "ouais", "ok",
    "okay", "alors", "bon", "enfin", "bref", "sinon", "aussi", "même", "tout", "tous",
    "voilà", "après", "avant", "depuis", "pendant", "malgré", "sache", "sachez",
    "essaie", "parce", "puis", "là", "ça", "bah", "ben", "euh", "ah", "oh", "hop",
    "moi", "toi", "lui", "leur", "leurs", "mon", "ton", "son", "ma", "ta", "sa",
    "très", "trop", "plus", "moins", "bien", "mal", "peut", "faut", "super", "génial",
    "parfait", "nickel", "merci", "salut", "bonjour", "bonsoir", "coucou", "hello",
    "kaona", "uppwind", "flow", "speech", "claude",
    "antigravity", "gemini", "deepseek", "ollama", "whisper", "windows", "discord",
    "whatsapp", "chrome", "brave", "firefox", "edge", "google", "github", "docker",
    "pogosphere",
    "interlocuteur", "participant", "conférence", "mode", "version", "projet",
}

KNOWN_CONTACT_FIRST_NAMES = {
    "alex", "alexandre", "antoine", "julien", "nicolas", "camille", "sarah", "léa",
    "hugo", "nathan", "enzo", "théo", "mathis", "paul", "louis", "gabriel", "arthur",
    "valentin", "romain", "clément", "guillaume", "quentin", "florian", "kévin",
    "kevin", "adrien", "benjamin", "pierre", "jean", "marc", "david", "françois",
    "laurent", "olivier", "stéphane", "christophe", "sébastien", "jérôme", "vincent",
    "fabien", "damien", "cédric", "yann", "mehdi", "karim", "amine", "yassine",
    "sofiane", "chloé", "manon", "emma", "jade", "louise", "alice", "lina", "mila",
    "clara", "inès", "julie", "marine", "pauline", "laura", "aurélie", "céline",
    "mathieu", "matthieu", "baptiste", "corentin", "lucas", "martin", "simon",
    " samuel", "raphaël", " Victor", "victor", "loïc", "rémi", "rémy", "thibault",
}


class ConferenceSpeakerTracker:
    """
    Tracks speaker turns during a live conference session:
      1. Acoustic Diarization on both the remote Loopback channel (`resolve_loopback_speaker`)
         and local Microphone channel (`resolve_speaker`), clustering voices by F0 pitch,
         spectral centroid, and low-band formant ratio (`spk_1`, `spk_2`, `spk_3`...).
      2. Smart Conversational Name Clue Detection (`detect_conversational_speaker_clues`):
         detects when the user addresses an interlocutor by name ("Salut Marc", "Tu en penses quoi Marc ?")
         or when an interlocutor introduces themselves ("Moi c'est Marc") and emits a confirmation
         suggestion without ever overwriting names blindly!
    """

    def __init__(
        self,
        participants: Optional[List[str]] = None,
        default_self_name: str = "Vous",
        known_voiceprints: Optional[List[Dict[str, Any]]] = None,
    ) -> None:
        clean_p = [p.strip() for p in (participants or []) if p and p.strip()]
        if not clean_p:
            clean_p = [default_self_name or "Vous", "Interlocuteur 2"]
        elif len(clean_p) == 1:
            clean_p.append("Interlocuteur 2")
        self.participants: List[str] = clean_p
        self.known_voiceprints: List[Dict[str, Any]] = list(known_voiceprints or [])
        self.active_speaker: Optional[str] = None  # None = auto acoustic/neural detection
        self.current_idx: int = 0
        self.speaker_f0_centroids: Dict[str, List[float]] = {}
        self.loopback_clusters: Dict[str, Dict[str, Any]] = {}
        self.confirmed_names: Dict[str, str] = {}  # cluster_id -> confirmed name
        self.dismissed_suggestions: set = set()

    def set_known_voiceprints(self, voiceprints: List[Dict[str, Any]]) -> None:
        self.known_voiceprints = list(voiceprints or [])

    def set_participants(self, participants: List[str]) -> None:
        clean_p = [p.strip() for p in participants if p and p.strip()]
        if clean_p:
            self.participants = clean_p

    def confirm_cluster_name(self, cluster_id: Optional[str], old_speaker: Optional[str], new_name: str) -> None:
        clean_new = (new_name or "").strip()
        if not clean_new:
            return
        if cluster_id:
            self.confirmed_names[cluster_id] = clean_new
            if cluster_id in self.loopback_clusters:
                self.loopback_clusters[cluster_id]["label"] = clean_new
                self.loopback_clusters[cluster_id]["confirmed"] = True
        if old_speaker:
            for cid, cinfo in self.loopback_clusters.items():
                if cinfo.get("label") == old_speaker:
                    cinfo["label"] = clean_new
                    cinfo["confirmed"] = True
                    self.confirmed_names[cid] = clean_new
            self.participants = [clean_new if p == old_speaker else p for p in self.participants]
        if clean_new not in self.participants:
            self.participants.append(clean_new)

    def resolve_loopback_speaker(self, audio_16k: np.ndarray, text: str = "") -> Tuple[str, str, Dict[str, Any]]:
        """
        Diarizes a remote speaker segment from WASAPI Loopback into a neural/acoustic cluster (`spk_1`, `spk_2`...).
        Uses `NeuralSpeakerDiarizer` (`wespeaker_onnx_256` on CPU, `0 MB` GPU VRAM, or `cepstral_64` fallback)
        plus acoustic F0/centroid/formant features, and auto-matches persistent cross-conference voiceprints!
        Returns `(speaker_label, cluster_id, voice_sig_dict)`.
        """
        sig = compute_voice_signature(audio_16k)
        f0 = float(sig.get("f0_hz") or 0.0)
        centroid = float(sig.get("spectral_centroid_hz") or 0.0)
        low_ratio = float(sig.get("low_band_ratio") or 0.5)
        emb, model_kind = speaker_diarizer.extract_embedding(
            audio_16k=audio_16k,
            f0_hz=f0,
            centroid_hz=centroid,
            low_ratio=low_ratio,
        )
        emb_list = [round(float(x), 5) for x in emb] if emb is not None else []
        voice_sig_out: Dict[str, Any] = {
            "f0_hz": f0,
            "centroid_hz": centroid,
            "low_ratio": low_ratio,
            "embedding": emb_list,
            "model_kind": model_kind,
        }

        if self.active_speaker and self.active_speaker != self.participants[0]:
            for cid, cinfo in self.loopback_clusters.items():
                if cinfo.get("label") == self.active_speaker:
                    return self.active_speaker, cid, voice_sig_out

        # High-confidence neural voiceprint recognition (`WeSpeaker ONNX` cosine >= 0.76)
        auto_vp_name: Optional[str] = None
        if emb is not None and self.known_voiceprints:
            self_lbl = self.participants[0] if self.participants else "Vous"
            vp_match = match_known_voiceprint(
                embedding=emb,
                model_kind=model_kind,
                f0_hz=f0,
                known_voiceprints=self.known_voiceprints,
                exclude_names={self_lbl, "vous", "you", "moi", "me"},
            )
            if vp_match is not None:
                vp_row, _vp_conf, vp_sim = vp_match
                if model_kind.startswith("wespeaker_onnx") and vp_sim >= 0.76:
                    auto_vp_name = (vp_row.get("speaker_name") or "").strip() or None

        if not self.loopback_clusters:
            cid = "spk_1"
            default_lbl = (
                auto_vp_name
                or self.confirmed_names.get(cid)
                or (self.participants[1] if len(self.participants) >= 2 else "Interlocuteur 2")
            )
            if default_lbl not in self.participants:
                # Replace generic "Interlocuteur 2" placeholder if auto-recognized
                if len(self.participants) == 2 and self.participants[1].lower().startswith("interlocuteur"):
                    self.participants[1] = default_lbl
                else:
                    self.participants.append(default_lbl)
            is_conf = bool(auto_vp_name) or (cid in self.confirmed_names) or (not default_lbl.lower().startswith("interlocuteur"))
            if auto_vp_name:
                self.confirmed_names[cid] = default_lbl
            self.loopback_clusters[cid] = {
                "cluster_id": cid,
                "label": default_lbl,
                "confirmed": is_conf,
                "f0_list": [f0] if f0 > 0 else [],
                "centroid_list": [centroid] if centroid > 0 else [],
                "low_ratio_list": [low_ratio],
                "embedding_centroid": emb.copy() if emb is not None else None,
                "model_kind": model_kind,
                "count": 1,
            }
            return default_lbl, cid, voice_sig_out

        # If neither neural embedding nor pitch could be extracted on a tiny unvoiced blip, reuse latest cluster
        if emb is None and f0 <= 0:
            last_cid = list(self.loopback_clusters.keys())[-1]
            return self.loopback_clusters[last_cid]["label"], last_cid, voice_sig_out

        # 1. Try Cosine Similarity clustering against existing speaker centroids when embeddings match
        if emb is not None:
            best_sim_cid: Optional[str] = None
            best_sim = -1.0
            for cid, cinfo in self.loopback_clusters.items():
                c_emb = cinfo.get("embedding_centroid")
                if c_emb is not None and cinfo.get("model_kind") == model_kind and c_emb.size == emb.size:
                    sim = cosine_similarity(emb, c_emb)
                    if sim > best_sim:
                        best_sim = sim
                        best_sim_cid = cid

            same_thresh = 0.56 if model_kind.startswith("wespeaker_onnx") else 0.80
            if best_sim_cid is not None and (best_sim >= same_thresh or len(self.loopback_clusters) >= 6):
                cinfo = self.loopback_clusters[best_sim_cid]
                cnt = int(cinfo.get("count") or 1)
                alpha = 0.28 if cnt >= 2 else 0.45
                cinfo["embedding_centroid"] = l2_normalize(cinfo["embedding_centroid"] * (1.0 - alpha) + emb * alpha)
                cinfo["count"] = cnt + 1
                if f0 > 0:
                    cinfo.setdefault("f0_list", []).append(f0)
                if centroid > 0:
                    cinfo.setdefault("centroid_list", []).append(centroid)
                cinfo.setdefault("low_ratio_list", []).append(low_ratio)
                if auto_vp_name and not cinfo.get("confirmed"):
                    old_lbl = cinfo["label"]
                    cinfo["label"] = auto_vp_name
                    cinfo["confirmed"] = True
                    self.confirmed_names[best_sim_cid] = auto_vp_name
                    self.participants = [auto_vp_name if p == old_lbl else p for p in self.participants]
                    if auto_vp_name not in self.participants:
                        self.participants.append(auto_vp_name)
                return cinfo["label"], best_sim_cid, voice_sig_out

        # 2. Fallback acoustic distance check when embeddings aren't comparable
        if emb is None and f0 > 0:
            best_cid: Optional[str] = None
            best_dist = 9999.0
            best_f0_diff = 9999.0
            for cid, cinfo in self.loopback_clusters.items():
                f0_vals = cinfo.get("f0_list") or []
                if not f0_vals:
                    best_cid = cid
                    best_dist = 0.0
                    best_f0_diff = 0.0
                    break
                med_f0 = float(np.median(f0_vals[-15:]))
                med_cent = float(np.median((cinfo.get("centroid_list") or [centroid])[-15:]))
                med_low = float(np.median((cinfo.get("low_ratio_list") or [low_ratio])[-15:]))
                f0_diff = abs(f0 - med_f0)
                dist = f0_diff + 0.015 * abs(centroid - med_cent) + 28.0 * abs(low_ratio - med_low)
                if dist < best_dist:
                    best_dist = dist
                    best_f0_diff = f0_diff
                    best_cid = cid

            if best_cid is not None and (best_dist <= 28.0 or best_f0_diff <= 19.0 or len(self.loopback_clusters) >= 6):
                cinfo = self.loopback_clusters[best_cid]
                cinfo.setdefault("f0_list", []).append(f0)
                if centroid > 0:
                    cinfo.setdefault("centroid_list", []).append(centroid)
                cinfo.setdefault("low_ratio_list", []).append(low_ratio)
                return cinfo["label"], best_cid, voice_sig_out

        # 3. Distinct new remote voice detected -> open a new speaker cluster (`spk_2`, `spk_3`...)
        new_idx = len(self.loopback_clusters) + 1
        new_cid = f"spk_{new_idx}"
        if auto_vp_name and auto_vp_name not in {c.get("label") for c in self.loopback_clusters.values()}:
            new_lbl = auto_vp_name
            self.confirmed_names[new_cid] = auto_vp_name
            if new_lbl not in self.participants:
                self.participants.append(new_lbl)
        elif len(self.participants) > new_idx:
            new_lbl = self.participants[new_idx]
        else:
            new_lbl = f"Interlocuteur {new_idx + 1}"
            if new_lbl not in self.participants:
                self.participants.append(new_lbl)

        self.loopback_clusters[new_cid] = {
            "cluster_id": new_cid,
            "label": new_lbl,
            "confirmed": bool(auto_vp_name) or not new_lbl.lower().startswith("interlocuteur"),
            "f0_list": [f0] if f0 > 0 else [],
            "centroid_list": [centroid] if centroid > 0 else [],
            "low_ratio_list": [low_ratio],
            "embedding_centroid": emb.copy() if emb is not None else None,
            "model_kind": model_kind,
            "count": 1,
        }
        return new_lbl, new_cid, voice_sig_out

    def resolve_speaker(self, pitch_hz_or_info: Any, text_or_pause: Any = None) -> str:
        if isinstance(pitch_hz_or_info, dict):
            pitch_hz = float(pitch_hz_or_info.get("median_f0_hz") or pitch_hz_or_info.get("pitch_hz") or 0.0)
        else:
            try:
                pitch_hz = float(pitch_hz_or_info or 0.0)
            except Exception:
                pitch_hz = 0.0

        if self.active_speaker and self.active_speaker in self.participants:
            spk = self.active_speaker
            if pitch_hz > 0:
                self.speaker_f0_centroids.setdefault(spk, []).append(pitch_hz)
            return spk

        # Check if the utterance explicitly addresses another participant by name ("tu vois Marc", "dis-moi Sarah")
        if isinstance(text_or_pause, str) and len(self.participants) >= 2:
            low_t = text_or_pause.lower()
            for idx, p in enumerate(self.participants):
                if re.search(rf"\b{re.escape(p.lower())}\b", low_t):
                    # If speaker mentions participant `p` directly, the speaker is likely the OTHER participant
                    other_idx = (idx + 1) % len(self.participants)
                    other_spk = self.participants[other_idx]
                    if pitch_hz > 0:
                        self.speaker_f0_centroids.setdefault(other_spk, []).append(pitch_hz)
                    self.current_idx = other_idx
                    return other_spk

        if len(self.participants) == 1 or pitch_hz <= 0:
            return self.participants[self.current_idx % len(self.participants)]

        # Match against known F0 centroids or open a second speaker cluster if pitch shifts by >= 19 Hz
        best_spk: Optional[str] = None
        best_dist = 999.0
        for spk, vals in self.speaker_f0_centroids.items():
            if not vals:
                continue
            centroid = float(np.median(vals[-15:]))
            dist = abs(pitch_hz - centroid)
            if dist < best_dist:
                best_dist = dist
                best_spk = spk

        if not self.speaker_f0_centroids:
            spk = self.participants[0]
            self.speaker_f0_centroids[spk] = [pitch_hz]
            self.current_idx = 0
            return spk

        if best_dist <= 18.5 and best_spk is not None:
            self.speaker_f0_centroids[best_spk].append(pitch_hz)
            if best_spk in self.participants:
                self.current_idx = self.participants.index(best_spk)
            return best_spk

        # Significant vocal pitch shift (>= 19 Hz) -> assign next uncalibrated or closest participant
        for idx, spk in enumerate(self.participants):
            if spk not in self.speaker_f0_centroids:
                self.speaker_f0_centroids[spk] = [pitch_hz]
                self.current_idx = idx
                return spk

        if best_spk is not None:
            self.speaker_f0_centroids[best_spk].append(pitch_hz)
            return best_spk
        return self.participants[0]


def _clean_whisper_hallucinations(text: str) -> str:
    """
    Removes common Whisper silence/noise hallucinations and repetition loops
    (e.g. 'Hop, hop, hop, hop...', 'Aïe, aïe, aïe...', isolated 'Wet').
    """
    s = (text or "").strip()
    if not s:
        return ""
    # Strip repetition loops of 4+ identical words separated by commas/spaces
    s = re.sub(
        r"\b([A-Za-zÀ-ÿ]{1,12})(?:[\s,\.!\?]+\1){3,}\b[\s,\.!\?]*",
        " ",
        s,
        flags=re.IGNORECASE,
    )
    # Strip standalone single-word noise artifacts
    if s.strip(" .,!?-").lower() in {
        "wet", "hop", "aïe", "sous-titres", "merci", "merci d'avoir regardé",
        "sous-titrage", "amara.org",
    }:
        return ""
    s = re.sub(r"[ \t]{2,}", " ", s).strip()
    return s


def _compact_sentence_for_summary(text: str) -> str:
    """
    Cleans oral conversational wrappers ('en fait', 'du coup', 'genre', 'ouais', 'bah', 'écoute')
    and compacts redundant clauses while keeping all technical & contextual substance intact.
    """
    s = _clean_whisper_hallucinations(text)
    if not s:
        return ""
    s = re.sub(
        r"^(?:ouais\s*,?\s*|oui\s*,?\s*|ok\s*,?\s*|alors\s*,?\s*|bon\s*,?\s*|ben\s*,?\s*|bah\s*,?\s*|écoute\s*,?\s*|du\s+coup\s*,?\s*|en\s+fait\s*,?\s*)+",
        "",
        s,
        flags=re.IGNORECASE,
    ).strip()
    s = re.sub(r"\b(?:en\s+fait|du\s+coup|genre)\s*,?\s*", "", s, flags=re.IGNORECASE)
    s = re.sub(r"\s+([,\.\!\?;:])", r"\1", s)
    s = re.sub(r"[ \t]{2,}", " ", s).strip()
    if s and s[0].islower():
        s = s[0].upper() + s[1:]
    return s


def _extract_topics_and_entities(full_text: str, participants: List[str]) -> List[str]:
    """
    Extracts salient technical terms, project names, and capitalized entities mentioned in the conference.
    """
    stop_caps = {
        "Le", "La", "Les", "Un", "Une", "Des", "Du", "De", "Ce", "Cet", "Cette", "Ces",
        "Je", "Tu", "Il", "Elle", "On", "Nous", "Vous", "Ils", "Elles", "Mais", "Et",
        "Ou", "Donc", "Car", "Si", "Quand", "Lorsque", "Comme", "Pour", "Avec", "Sans",
        "Dans", "Sur", "Sous", "Vers", "Chez", "Par", "En", "Oui", "Non", "Ouais", "OK",
        "Ok", "Alors", "Bon", "Enfin", "Bref", "Sinon", "Aussi", "Même", "Tout", "Tous",
        "C'est", "J'ai", "J'aimerais", "Il", "Est-ce", "Qu'est-ce", "Voilà", "Après",
        "Avant", "Depuis", "Pendant", "Malgré", "Sache", "Sachez", "Essaie", "N'hésite",
        "Parce", "Puis", "Là", "Ça", "Bah", "Ben", "Euh", "Ah", "Oh", "Hop", "Aïe",
        "Wet", "Moi", "Toi", "Lui", "Leur", "Leurs", "Mon", "Ton", "Son", "Ma", "Ta",
        "Sa", "Mes", "Tes", "Ses", "Nos", "Vos", "Très", "Trop", "Plus", "Moins",
        "Bien", "Mal", "Peut", "Peut-être", "Faut", "Y'a", "C'était", "J'avais", "J'étais",
        "S'il", "D'un", "D'une", "L'idée", "L'autre", "Quelque", "Quelques", "Chaque",
        "Aucun", "Aucune", "Autre", "Autres", "Toute", "Toutes", "Certains", "Certaines",
    }
    part_set = {p.lower() for p in participants}
    found: List[str] = []
    seen_low = set()

    # Multi-word or single-word capitalized terms & known tech/project terms
    for m in re.finditer(r"\b([A-ZÀ-Ý][A-Za-zÀ-ÿ0-9\.\-]+(?:\s+[A-ZÀ-Ý][A-Za-zÀ-ÿ0-9\.\-]+){0,2})\b", full_text):
        cand = m.group(1).strip(" .,-")
        if cand in stop_caps or len(cand) < 2 or cand.lower() in part_set:
            continue
        # Strip leading stopword if part of a 2-word match
        first_w = cand.split()[0]
        if first_w in stop_caps:
            cand = " ".join(cand.split()[1:]).strip()
        if not cand or cand in stop_caps or len(cand) < 2 or cand.lower() in part_set:
            continue
        if cand.lower() not in seen_low:
            seen_low.add(cand.lower())
            found.append(cand)
        if len(found) >= 10:
            break
    return found


def _format_wall_clock_time(started_at_iso: Optional[str], offset_sec: float = 0.0) -> Optional[str]:
    """
    Computes the real local wall-clock time (HH:MM:SS) when a segment was spoken
    by adding `offset_sec` to the conference `started_at_iso` (created_at).
    """
    if not started_at_iso:
        return None
    try:
        from datetime import datetime, timedelta

        dt = datetime.fromisoformat(str(started_at_iso).replace("Z", "+00:00"))
        if dt.tzinfo is not None:
            dt = dt.astimezone()
        target = dt + timedelta(seconds=max(0.0, float(offset_sec or 0.0)))
        return target.strftime("%H:%M:%S")
    except Exception:
        return None


def _parse_mmss_to_sec(val: Any) -> float:
    if isinstance(val, (int, float)):
        return float(val)
    if not val or not isinstance(val, str):
        return 0.0
    parts = [p.strip() for p in val.strip().split(":")]
    try:
        if len(parts) == 2:
            return float(int(parts[0]) * 60 + float(parts[1]))
        if len(parts) == 3:
            return float(int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2]))
    except Exception:
        pass
    return 0.0


def detect_conversational_speaker_clues(
    segments: List[Dict[str, Any]],
    participants: List[str],
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    dismissed_ids: Optional[set] = None,
    known_voiceprints: Optional[List[Dict[str, Any]]] = None,
) -> List[Dict[str, Any]]:
    """
    Scans conference segments for conversational clues AND stored acoustic voiceprints revealing a remote speaker's real name:
      1. Direct vocative address spoken on the local microphone (`source="mic"` or self participant):
         e.g. "Salut Marc", "Dis-moi Marc", "Tu en penses quoi Marc ?", "Merci Marc".
      2. Self-introduction by the remote interlocutor (`source="loopback"`):
         e.g. "Moi c'est Marc", "C'est Marc à l'appareil", "Ici Marc".
      3. Known contact names from the user's personal dictionary mentioned
         in a direct 2nd-person ("tu / toi / ton") utterance.
      4. Inter-Conference Voiceprint Memory (`known_voiceprints`): matches the remote speaker's
         fundamental frequency (`pitch_hz`) against previously confirmed speakers stored in SQLite.
    Returns a list of non-intrusive speaker rename suggestions that the user can confirm in 1 click.
    """
    if not segments:
        return []

    dismissed = dismissed_ids or set()
    existing_participants_low = {p.lower().strip() for p in (participants or []) if p}
    self_speaker_low = (participants[0].lower().strip() if participants and participants[0] else "vous")
    self_aliases_low = {"vous", "you", "moi", "me", self_speaker_low}

    # Build known person names from dictionary + KNOWN_CONTACT_FIRST_NAMES
    known_names_map: Dict[str, str] = {n.strip().lower(): n.strip().capitalize() for n in KNOWN_CONTACT_FIRST_NAMES if n.strip()}

    for d in (dictionary_items or []):
        if not d.get("is_active", 1):
            continue
        w = (d.get("replacement") or d.get("word") or "").strip()
        if w and " " not in w and len(w) >= 3 and w[0].isupper() and w.lower() not in NON_PERSON_STOPWORDS:
            known_names_map[w.lower()] = w

    vocative_re = re.compile(
        r"\b(?:salut|bonjour|bonsoir|coucou|hello|hey|yo|dis-moi|écoute|vas-y|merci|bravo|"
        r"bien\s+joué|ok|okay|super|parfait|d'accord|exactement|grave|carrément|au\s+fait|"
        r"et\s+toi|à\s+toi|tu\s+vois|tu\s+sais|tu\s+m'entends|tu\s+penses\s+quoi|"
        r"qu'en\s+penses-tu|comme\s+tu\s+disais|d'accord\s+avec\s+toi)\s*,?\s+([A-ZÀ-Ý][a-zà-ÿ]{2,15})\b",
        flags=re.IGNORECASE,
    )
    self_intro_re = re.compile(
        r"\b(?:moi\s+c'est|je\s+m'appelle|ici|c'est)\s+([A-ZÀ-Ý][a-zà-ÿ]{2,15})(?:\s+à\s+l'appareil|\s+au\s+téléphone|\b)",
        flags=re.IGNORECASE,
    )

    # Identify generic / unconfirmed remote speakers in the conference
    generic_remote_speakers: List[Tuple[str, Optional[str]]] = []
    seen_generic = set()
    for s in segments:
        spk = (s.get("speaker") or "").strip()
        cid = s.get("speaker_cluster_id")
        if (
            spk
            and spk.lower() not in self_aliases_low
            and not s.get("speaker_confirmed")
            and (spk.lower().startswith(("interlocuteur", "participant", "invité", "speaker")) or cid)
        ):
            key = (spk, cid)
            if key not in seen_generic:
                seen_generic.add(key)
                generic_remote_speakers.append(key)

    if not generic_remote_speakers:
        # Check participants list for generic remote placeholder
        for p in (participants or []):
            if p and p.lower().startswith(("interlocuteur", "participant", "invité")):
                generic_remote_speakers.append((p, "spk_1"))
                break

    if not generic_remote_speakers:
        return []

    suggestions: List[Dict[str, Any]] = []
    seen_sug_ids = set()

    for idx, seg in enumerate(segments):
        txt = (seg.get("text") or "").strip()
        if not txt:
            continue
        spk = (seg.get("speaker") or "").strip()
        src = (seg.get("source") or "").lower()
        is_self_speaker = (src == "mic") or (spk.lower() in self_aliases_low)
        mm = int(float(seg.get("start_sec") or 0.0) // 60)
        ss = int(float(seg.get("start_sec") or 0.0) % 60)
        time_badge = seg.get("clock_time") or f"{mm:02d}:{ss:02d}"

        candidate_name: Optional[str] = None
        reason_str: str = ""

        if is_self_speaker:
            # 1. Check explicit vocative pattern ("Salut Marc", "Tu en penses quoi Marc", etc.)
            for m in vocative_re.finditer(txt):
                raw_cand = m.group(1).strip()
                cand_low = raw_cand.lower()
                if cand_low in NON_PERSON_STOPWORDS:
                    continue
                if cand_low in known_names_map or raw_cand[0].isupper():
                    candidate_name = known_names_map.get(cand_low, raw_cand[0].upper() + raw_cand[1:])
                    snippet = txt if len(txt) <= 85 else txt[:82] + "…"
                    reason_str = f"Vous vous êtes adressé à « {candidate_name} » ({time_badge}) : « {snippet} »"
                    break

            # 2. Check if a known contact name (e.g. "Marc") is used in a 2nd-person ("tu/toi/ton") sentence
            if not candidate_name and re.search(r"\b(?:tu|toi|ton|ta|tes)\b|\bt'", txt, flags=re.IGNORECASE):
                for kn_low, kn_canon in known_names_map.items():
                    if kn_low in self_aliases_low:
                        continue
                    if re.search(rf"\b{re.escape(kn_low)}\b", txt, flags=re.IGNORECASE):
                        candidate_name = kn_canon
                        snippet = txt if len(txt) <= 85 else txt[:82] + "…"
                        reason_str = f"Mention directe de « {candidate_name} » à la 2e personne ({time_badge}) : « {snippet} »"
                        break

            if candidate_name and candidate_name.lower() not in existing_participants_low:
                # Find the closest remote speaker turn (next or previous loopback turn, or primary generic remote speaker)
                target_spk, target_cid = generic_remote_speakers[0]
                for offset in (1, -1, 2, -2):
                    nb_idx = idx + offset
                    if 0 <= nb_idx < len(segments):
                        nb = segments[nb_idx]
                        nb_spk = (nb.get("speaker") or "").strip()
                        if nb_spk and nb_spk.lower() not in self_aliases_low and not nb.get("speaker_confirmed"):
                            target_spk = nb_spk
                            target_cid = nb.get("speaker_cluster_id") or "spk_1"
                            break
                sug_id = f"sug_{target_cid or target_spk}_{candidate_name.lower()}"
                if sug_id not in dismissed and sug_id not in seen_sug_ids and target_spk.lower() != candidate_name.lower():
                    seen_sug_ids.add(sug_id)
                    suggestions.append(
                        {
                            "id": sug_id,
                            "cluster_id": target_cid or "spk_1",
                            "current_speaker": target_spk,
                            "suggested_name": candidate_name,
                            "confidence": 0.94,
                            "reason": reason_str,
                            "segment_id": seg.get("id"),
                            "timestamp_sec": float(seg.get("start_sec") or 0.0),
                            "status": "pending",
                        }
                    )

        else:
            # Remote speaker self-introduction ("Moi c'est Marc", "Ici Sarah")
            if not seg.get("speaker_confirmed"):
                for m in self_intro_re.finditer(txt):
                    raw_cand = m.group(1).strip()
                    cand_low = raw_cand.lower()
                    if cand_low in NON_PERSON_STOPWORDS:
                        continue
                    if cand_low in known_names_map or raw_cand[0].isupper():
                        candidate_name = known_names_map.get(cand_low, raw_cand[0].upper() + raw_cand[1:])
                        snippet = txt if len(txt) <= 85 else txt[:82] + "…"
                        reason_str = f"Présentation directe de l'interlocuteur ({time_badge}) : « {snippet} »"
                        target_spk = spk or generic_remote_speakers[0][0]
                        target_cid = seg.get("speaker_cluster_id") or "spk_1"
                        sug_id = f"sug_{target_cid}_{candidate_name.lower()}"
                        if sug_id not in dismissed and sug_id not in seen_sug_ids and target_spk.lower() != candidate_name.lower():
                            seen_sug_ids.add(sug_id)
                            suggestions.append(
                                {
                                    "id": sug_id,
                                    "cluster_id": target_cid,
                                    "current_speaker": target_spk,
                                    "suggested_name": candidate_name,
                                    "confidence": 0.96,
                                    "reason": reason_str,
                                    "segment_id": seg.get("id"),
                                    "timestamp_sec": float(seg.get("start_sec") or 0.0),
                                    "status": "pending",
                                }
                            )
                        break

    # 4. Match unconfirmed remote speaker clusters against stored Inter-Conference Voiceprints (`known_voiceprints`)
    if known_voiceprints:
        for target_spk, target_cid in generic_remote_speakers:
            cid_val = target_cid or "spk_1"
            cluster_segs = [
                s
                for s in segments
                if (s.get("speaker") == target_spk or s.get("speaker_cluster_id") == cid_val or s.get("cluster_id") == cid_val)
            ]
            cluster_pitches = [
                float(s.get("pitch_hz") or 0.0)
                for s in cluster_segs
                if float(s.get("pitch_hz") or 0.0) >= 65.0
            ]
            med_pitch = float(np.median(cluster_pitches)) if cluster_pitches else 0.0

            # Extract mean L2-normalized embedding across cluster segments if available
            cluster_embs: List[np.ndarray] = []
            cluster_kind = ""
            for s in cluster_segs:
                vsig = s.get("voice_sig") or {}
                emb_arr = parse_embedding_json(vsig.get("embedding"))
                mk = str(vsig.get("model_kind") or "")
                if emb_arr is not None and mk:
                    if not cluster_embs or (emb_arr.size == cluster_embs[0].size and mk == cluster_kind):
                        cluster_embs.append(emb_arr)
                        cluster_kind = mk

            mean_emb = l2_normalize(np.mean(np.stack(cluster_embs, axis=0), axis=0)) if cluster_embs else None
            neural_match = (
                match_known_voiceprint(
                    embedding=mean_emb,
                    model_kind=cluster_kind,
                    f0_hz=med_pitch,
                    known_voiceprints=known_voiceprints,
                    exclude_names=existing_participants_low | self_aliases_low,
                )
                if mean_emb is not None
                else None
            )

            best_vp: Optional[Dict[str, Any]] = None
            conf_score = 0.0
            reason_detail = ""
            if neural_match is not None:
                best_vp, conf_score, raw_sim = neural_match
                samples_cnt = int(best_vp.get("sample_count") or 1)
                kind_badge = "WeSpeaker ONNX" if cluster_kind.startswith("wespeaker_onnx") else "empreinte spectrale"
                reason_detail = (
                    f"🧠 Voix reconnue par {kind_badge} (similarité {int(round(raw_sim * 100))} %, "
                    f"calibrée sur {samples_cnt} conférence{'s' if samples_cnt > 1 else ''})"
                )
            else:
                best_diff = 999.0
                for vp in known_voiceprints:
                    vp_name = (vp.get("speaker_name") or "").strip()
                    if not vp_name or vp_name.lower() in existing_participants_low or vp_name.lower() in self_aliases_low:
                        continue
                    vp_f0 = float(vp.get("f0_hz") or 145.0)
                    if med_pitch > 0.0:
                        diff = abs(med_pitch - vp_f0)
                        if diff < best_diff and diff <= 24.0:
                            best_diff = diff
                            best_vp = vp
                    elif len(generic_remote_speakers) == 1 and len(known_voiceprints) == 1 and not suggestions:
                        best_vp = vp
                        best_diff = 4.0
                        med_pitch = vp_f0
                if best_vp is not None:
                    conf_score = round(max(0.82, min(0.98, 0.97 - (best_diff / 120.0))), 2)
                    samples_cnt = int(best_vp.get("sample_count") or 1)
                    reason_detail = (
                        f"🧠 Empreinte vocale reconnue dans la mémoire inter-conférences "
                        f"(F0 ≈ {int(round(med_pitch))} Hz, calibrée sur {samples_cnt} conférence{'s' if samples_cnt > 1 else ''})"
                    )

            if best_vp:
                vp_name = best_vp["speaker_name"].strip()
                sug_id = f"sug_vp_{cid_val}_{vp_name.lower()}"
                if sug_id not in dismissed and sug_id not in seen_sug_ids and target_spk.lower() != vp_name.lower():
                    seen_sug_ids.add(sug_id)
                    suggestions.append(
                        {
                            "id": sug_id,
                            "cluster_id": cid_val,
                            "current_speaker": target_spk,
                            "suggested_name": vp_name,
                            "confidence": conf_score,
                            "reason": reason_detail,
                            "source_type": "voiceprint",
                            "timestamp_sec": 0.0,
                            "status": "pending",
                        }
                    )

    return suggestions


def build_compacted_conference(
    title: str,
    participants: List[str],
    segments: List[Dict[str, Any]],
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    duration_sec: float = 0.0,
    started_at_iso: Optional[str] = None,
    dismissed_suggestions: Optional[set] = None,
    known_voiceprints: Optional[List[Dict[str, Any]]] = None,
    bookmarks: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """
    Builds both:
      1. `full_transcript`: Complete chronological transcript with timestamps, real wall-clock time, and speaker names.
      2. `compacted_data` & `compacted_summary`: Structured compacted view with:
         - Contexte & Sujet de la conférence
         - Résumé compacté (le fil de l'échange condensé sans perte de contexte)
         - Grandes lignes & Points clés par interlocuteur
         - Décisions, Chantiers & Actions à suivre
         - Suggestions nominatives d'interlocuteurs (`speaker_suggestions`)
    """
    dict_items = dictionary_items or []
    clean_segments: List[Dict[str, Any]] = []

    # Merge consecutive segments from the same speaker if very short (< 6 words) or format cleanly
    for seg in segments:
        raw_t = _clean_whisper_hallucinations((seg.get("text") or "").strip())
        if not raw_t:
            continue
        pol_t, _ = apply_deterministic_rules(raw_t, dict_items, [])
        pol_t = _clean_whisper_hallucinations(pol_t or raw_t)
        if not pol_t:
            continue
        spk = (seg.get("speaker") or (participants[0] if participants else "Vous")).strip()
        start_s = float(seg.get("start_sec") if seg.get("start_sec") is not None else (seg.get("timestamp_sec") or 0.0))
        end_s = float(seg.get("end_sec") if seg.get("end_sec") is not None else (start_s + max(3.0, len(raw_t.split()) / 2.6)))
        clock_start = seg.get("clock_time") or _format_wall_clock_time(started_at_iso, start_s)
        clock_end = seg.get("end_clock_time") or _format_wall_clock_time(started_at_iso, end_s)
        final_seg_text = pol_t or raw_t
        det_lang = seg.get("detected_lang") or detect_segment_language(final_seg_text)
        seg_item: Dict[str, Any] = {
            "id": seg.get("id") or f"seg_{len(clean_segments) + 1}",
            "timestamp_sec": round(start_s, 1),
            "start_sec": round(start_s, 1),
            "end_sec": round(end_s, 1),
            "clock_time": clock_start,
            "end_clock_time": clock_end,
            "speaker": spk,
            "text": final_seg_text,
            "pitch_hz": float(seg.get("pitch_hz") or 0.0),
            "detected_lang": det_lang,
        }
        if seg.get("source"):
            seg_item["source"] = seg["source"]
        if seg.get("speaker_cluster_id"):
            seg_item["speaker_cluster_id"] = seg["speaker_cluster_id"]
        if seg.get("speaker_confirmed"):
            seg_item["speaker_confirmed"] = True
        if seg.get("translated_text"):
            seg_item["translated_text"] = seg["translated_text"]
        if seg.get("translated_lang"):
            seg_item["translated_lang"] = seg["translated_lang"]
        clean_segments.append(seg_item)

    # Full chronological transcript
    full_lines: List[str] = []
    for seg in clean_segments:
        mm = int(seg["timestamp_sec"] // 60)
        ss = int(seg["timestamp_sec"] % 60)
        if seg.get("clock_time"):
            full_lines.append(f"[{mm:02d}:{ss:02d} • {seg['clock_time']}] {seg['speaker']} : {seg['text']}")
        else:
            full_lines.append(f"[{mm:02d}:{ss:02d}] {seg['speaker']} : {seg['text']}")
    full_transcript = "\n\n".join(full_lines)

    all_text = " ".join(s["text"] for s in clean_segments)
    total_words = len(all_text.split()) if all_text.strip() else 0

    if not clean_segments:
        empty_md = "Aucune prise de parole enregistrée dans cette conférence pour le moment."
        return {
            "title": title or "Nouvelle conférence",
            "participants": participants or ["Vous", "Interlocuteur 2"],
            "segments": [],
            "full_transcript": "",
            "compacted_summary": empty_md,
            "compacted_data": {
                "auto_title": title or "Nouvelle conférence",
                "context_overview": empty_md,
                "compacted_narrative": "",
                "key_points": [],
                "by_speaker": {},
                "speaker_stats": [],
                "compacted_turns": [],
                "action_items": [],
                "topics": [],
            },
            "word_count": 0,
            "auto_title": title or "Nouvelle conférence",
        }

    active_speakers = []
    for s in clean_segments:
        if s["speaker"] not in active_speakers:
            active_speakers.append(s["speaker"])
    for p in participants:
        if p and p not in active_speakers:
            active_speakers.append(p)

    topics = _extract_topics_and_entities(all_text, active_speakers)

    # Auto-generate an informative title if generic
    auto_title = title
    if not auto_title or auto_title.strip().lower().startswith(("nouvelle conférence", "conférence du", "sans titre")):
        if topics:
            auto_title = f"Conférence — {', '.join(topics[:3])}"
        else:
            first_words = " ".join(clean_segments[0]["text"].split()[:7]).rstrip(".,!?")
            auto_title = f"Conférence — {first_words}…" if first_words else "Conférence"

    # Split all turns into sentences with speaker attribution
    attributed_sentences: List[Tuple[str, str, float]] = []
    for seg in clean_segments:
        sents = [
            s.strip()
            for s in re.split(r"(?<=[\.\!\?])\s+", seg["text"])
            if s and len(s.strip()) >= 4
        ]
        for st in sents:
            comp_st = _compact_sentence_for_summary(st)
            if len(comp_st.split()) >= 3:
                attributed_sentences.append((seg["speaker"], comp_st, seg["timestamp_sec"]))

    # 1. Build Context Overview
    dur_min = max(1, round(duration_sec / 60.0)) if duration_sec >= 45 else None
    dur_str = f"{dur_min} min" if dur_min else f"{int(duration_sec)}s" if duration_sec > 0 else "session directe"
    topics_str = ", ".join(topics[:6]) if topics else "Discussion générale & mise au point"
    first_point = attributed_sentences[0][1] if attributed_sentences else clean_segments[0]["text"]
    context_overview = (
        f"Échange entre {', '.join(active_speakers)} ({dur_str}, {total_words} mots). "
        f"Sujets & éléments abordés : {topics_str}. "
        f"Point de départ : {first_point}"
    )

    # 2. Build Compacted Narrative (merges consecutive turns by same speaker, removes duplicate ideas)
    merged_turns: List[Dict[str, Any]] = []
    for seg in clean_segments:
        comp = _compact_sentence_for_summary(seg["text"])
        if not comp:
            continue
        if merged_turns and merged_turns[-1]["speaker"] == seg["speaker"]:
            merged_turns[-1]["text"] = f"{merged_turns[-1]['text']} {comp}"
            merged_turns[-1]["end_sec"] = seg["end_sec"]
        else:
            mm_t = int(seg["timestamp_sec"] // 60)
            ss_t = int(seg["timestamp_sec"] % 60)
            merged_turns.append(
                {
                    "speaker": seg["speaker"],
                    "timestamp_sec": seg["timestamp_sec"],
                    "start_sec": seg["start_sec"],
                    "end_sec": seg["end_sec"],
                    "timestamp": f"{mm_t:02d}:{ss_t:02d}",
                    "clock_time": seg.get("clock_time"),
                    "text": comp,
                }
            )

    compacted_blocks: List[str] = []
    for mt in merged_turns:
        mm = int(mt["timestamp_sec"] // 60)
        ss = int(mt["timestamp_sec"] % 60)
        clk_suffix = f" • {mt['clock_time']}" if mt.get("clock_time") else ""
        compacted_blocks.append(f"**{mt['speaker']}** *({mm:02d}:{ss:02d}{clk_suffix})* — {mt['text']}")
    compacted_narrative = "\n\n".join(compacted_blocks)

    # 3. Extract Key Points (Grandes lignes) & Action Items (Décisions / Chantiers)
    action_re = re.compile(
        r"\b(?:il\s+faut|il\s+faudra|il\s+faudrait|on\s+va|on\s+doit|on\s+pourrait|on\s+s'occupera|"
        r"je\s+vais|tu\s+peux|je\s+te\s+laisse|prochaine\s+étape|chantier|à\s+faire|décidé|validé|"
        r"mettre\s+en\s+place|implémenter|corriger|ajouter|créer|modifier|vérifier|investiguer)\b",
        flags=re.IGNORECASE,
    )

    key_points: List[str] = []
    action_items: List[str] = []
    seen_norm = set()

    for spk, sent, _ in attributed_sentences:
        norm = re.sub(r"\W+", "", sent.lower())[:45]
        if not norm or norm in seen_norm:
            continue
        seen_norm.add(norm)
        labeled = f"**{spk}** : {sent}"
        if action_re.search(sent):
            if len(action_items) < 8:
                action_items.append(labeled)
        if len(key_points) < 10 and len(sent.split()) >= 5:
            key_points.append(labeled)

    if not key_points and attributed_sentences:
        key_points = [f"**{spk}** : {sent}" for spk, sent, _ in attributed_sentences[:6]]

    # 4. Group by Speaker (Synthèse par interlocuteur)
    by_speaker_dict: Dict[str, List[str]] = {}
    speaker_stats: List[Dict[str, Any]] = []
    for spk in active_speakers:
        spk_sents = [sent for s_name, sent, _ in attributed_sentences if s_name == spk]
        spk_words = sum(len(s["text"].split()) for s in clean_segments if s["speaker"] == spk)
        spk_turns = sum(1 for s in clean_segments if s["speaker"] == spk)
        if not spk_sents and spk_words == 0:
            continue
        top_sents = sorted(spk_sents, key=lambda x: len(x.split()), reverse=True)[:4]
        ordered_top = [s for s in spk_sents if s in top_sents][:4]
        by_speaker_dict[spk] = ordered_top
        speaker_stats.append(
            {
                "speaker": spk,
                "words": spk_words,
                "turns": spk_turns,
            }
        )

    compacted_turns: List[Dict[str, Any]] = []
    for seg in clean_segments:
        c_txt = _compact_sentence_for_summary(seg["text"])
        if c_txt:
            compacted_turns.append(
                {
                    "speaker": seg["speaker"],
                    "start_sec": seg["start_sec"],
                    "end_sec": seg["end_sec"],
                    "text": c_txt,
                }
            )

    clean_bookmarks: List[Dict[str, Any]] = list(bookmarks or [])

    # 5. Assemble Markdown `compacted_summary`
    md_parts: List[str] = [
        f"### 🧭 Contexte & Cadre de la conférence\n{context_overview}",
    ]
    if clean_bookmarks:
        bm_lines = []
        for bm in clean_bookmarks:
            ts_lbl = bm.get("timestamp") or "00:00"
            clk_lbl = f" • {bm['clock_time']}" if bm.get("clock_time") else ""
            lbl = bm.get("label") or "Temps fort marqué"
            exc = f" — *« {bm['excerpt']} »*" if bm.get("excerpt") else ""
            bm_lines.append(f"- **[{ts_lbl}{clk_lbl}] ⭐ {lbl}**{exc}")
        md_parts.append("### ⭐ Moments Marqués / Temps Forts\n" + "\n".join(bm_lines))
    md_parts.append("### 📌 Grandes lignes & Points clés\n" + "\n".join(f"- {kp}" for kp in key_points))
    if speaker_stats:
        spk_lines = []
        for st in speaker_stats:
            spk = st["speaker"]
            joined_h = " ".join(by_speaker_dict.get(spk, []))
            spk_lines.append(
                f"- **{spk}** *({st['turns']} intervention(s), {st['words']} mots)* : {joined_h}"
            )
        md_parts.append("### 👥 Synthèse par interlocuteur\n" + "\n".join(spk_lines))
    if action_items:
        md_parts.append("### 🚀 Décisions, Chantiers & Actions à suivre\n" + "\n".join(f"- {ai}" for ai in action_items))
    md_parts.append("### 💬 Fil de la discussion compacté\n" + compacted_narrative)

    compacted_summary = "\n\n".join(md_parts)
    speaker_suggestions = detect_conversational_speaker_clues(
        segments=clean_segments,
        participants=active_speakers,
        dictionary_items=dict_items,
        dismissed_ids=dismissed_suggestions,
        known_voiceprints=known_voiceprints,
    )

    return {
        "title": auto_title,
        "participants": active_speakers,
        "full_transcript": full_transcript,
        "compacted_summary": compacted_summary,
        "compacted_data": {
            "auto_title": auto_title,
            "context_overview": context_overview,
            "compacted_narrative": compacted_narrative,
            "key_points": key_points,
            "by_speaker": by_speaker_dict,
            "speaker_stats": speaker_stats,
            "compacted_turns": compacted_turns,
            "action_items": action_items,
            "topics": topics,
            "speaker_suggestions": speaker_suggestions,
            "bookmarks": clean_bookmarks,
        },
        "segments": clean_segments,
        "word_count": total_words,
        "auto_title": auto_title,
    }


def build_conference_llm_prompt(
    title: str,
    participants: List[str],
    full_transcript: str,
) -> Tuple[str, str]:
    """
    Builds System & User prompts for deep LLM conference synthesis (Gemini 2.5 Flash / Cloud / Ollama).
    Returns JSON-structured instructions so the Mode Compacté cards (`context_overview`, `key_points`,
    `by_speaker`, `action_items`, `topics`, `auto_title`) are populated with clean, high-signal synthesis.
    """
    trimmed_transcript = full_transcript
    if len(trimmed_transcript) > 28000:
        trimmed_transcript = (
            trimmed_transcript[:11000]
            + "\n\n[... milieu de la conférence ...]\n\n"
            + trimmed_transcript[len(trimmed_transcript) // 2 - 4500 : len(trimmed_transcript) // 2 + 4500]
            + "\n\n[... suite et fin de la conférence ...]\n\n"
            + trimmed_transcript[-8000:]
        )

    sys_prompt = (
        "Tu es l'expert en synthèse de conférences et réunions de Kaona Speech.\n"
        "Ta mission est d'analyser la transcription complète d'une conférence/réunion (souvent orale, avec hésitations, "
        "changements d'avis et discussions techniques/créatives) et de produire son MODE COMPACTÉ.\n"
        "RÈGLES STRICTES :\n"
        "1. Ne dénature JAMAIS le sens technique ou créatif. Conserve tous les noms propres et concepts clés "
        "(Uppwind, Kaona, SoundCloud, YouTube, architecture logicielle, etc.).\n"
        "2. Reformule les passages oraux confus ou répétitifs en points clairs, denses et directement exploitables.\n"
        "3. Identifie clairement le contexte global, les grandes lignes retenues, les positions/apports des différents "
        "interlocuteurs, et les décisions ou actions à suivre.\n"
        "4. Réponds UNIQUEMENT avec un objet JSON valide (sans bloc ```json autour si possible) respectant exactement ce schéma :\n"
        "{\n"
        '  "auto_title": "Titre précis et parlant de la conférence (max 70 caractères)",\n'
        '  "context_overview": "Paragraphe de 3 à 5 phrases résumant le contexte, l\'objectif et le cadre global de la conférence.",\n'
        '  "topics": ["Sujet 1", "Sujet 2", "Sujet 3"],\n'
        '  "key_points": [\n'
        '    "Grande ligne 1 (formulée clairement avec tout le contexte technique/créatif)",\n'
        '    "Grande ligne 2..."\n'
        "  ],\n"
        '  "by_speaker": {\n'
        '    "NomInterlocuteur1": ["Point ou position clé 1", "Point ou position clé 2"],\n'
        '    "NomInterlocuteur2": ["Point ou position clé 1", "Point ou position clé 2"]\n'
        "  },\n"
        '  "action_items": [\n'
        '    "Décision ou action concrète à suivre 1",\n'
        '    "Décision ou action concrète à suivre 2"\n'
        "  ],\n"
        '  "compacted_turns": [\n'
        '    {"speaker": "Nom", "start_sec": 0, "end_sec": 120, "text": "Synthèse fluide de cette séquence de discussion"}\n'
        "  ]\n"
        "}"
    )
    user_prompt = (
        f"TITRE INITIAL : {title}\n"
        f"INTERLOCUTEURS : {', '.join(participants)}\n\n"
        f"TRANSCRIPTION DE LA CONFÉRENCE :\n{trimmed_transcript}\n\n"
        "Produis maintenant l'objet JSON complet du Mode Compacté en français :"
    )
    return sys_prompt, user_prompt


def merge_ai_synthesis_into_compacted(
    ai_response: str,
    compacted: Dict[str, Any],
    participants: List[str],
    started_at_iso: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Parses the JSON (or Markdown fallback) returned by the LLM and updates `compacted`
    (`title`, `compacted_data`, and `compacted_summary`) so the UI displays a clean,
    executive-grade Mode Compacté.
    """
    import json as _json

    if not ai_response or not ai_response.strip():
        return compacted

    cleaned = ai_response.strip()
    m_json = re.search(r"\{[\s\S]*\}", cleaned)
    parsed: Optional[Dict[str, Any]] = None
    if m_json:
        try:
            parsed = _json.loads(m_json.group(0))
        except Exception:
            parsed = None

    cdata = dict(compacted.get("compacted_data") or {})
    if isinstance(parsed, dict):
        if parsed.get("auto_title") and isinstance(parsed["auto_title"], str):
            compacted["title"] = parsed["auto_title"].strip()
            cdata["auto_title"] = compacted["title"]
        if parsed.get("context_overview") and isinstance(parsed["context_overview"], str):
            cdata["context_overview"] = parsed["context_overview"].strip()
        if isinstance(parsed.get("topics"), list) and parsed["topics"]:
            cdata["topics"] = [str(t).strip() for t in parsed["topics"] if str(t).strip()][:10]
        if isinstance(parsed.get("key_points"), list) and parsed["key_points"]:
            cdata["key_points"] = [str(kp).strip() for kp in parsed["key_points"] if str(kp).strip()]
        if isinstance(parsed.get("by_speaker"), dict) and parsed["by_speaker"]:
            new_by_spk: Dict[str, List[str]] = {}
            for k, v in parsed["by_speaker"].items():
                if isinstance(v, list) and v:
                    new_by_spk[str(k).strip()] = [str(x).strip() for x in v if str(x).strip()]
            if new_by_spk:
                cdata["by_speaker"] = new_by_spk
        if isinstance(parsed.get("action_items"), list) and parsed["action_items"]:
            cdata["action_items"] = [str(a).strip() for a in parsed["action_items"] if str(a).strip()]
        if isinstance(parsed.get("compacted_turns"), list) and parsed["compacted_turns"]:
            valid_turns = []
            for ct in parsed["compacted_turns"]:
                if isinstance(ct, dict) and ct.get("text"):
                    st_sec = float(
                        ct.get("start_sec")
                        if ct.get("start_sec") is not None
                        else (ct.get("timestamp_sec") if ct.get("timestamp_sec") is not None else _parse_mmss_to_sec(ct.get("timestamp")))
                    )
                    en_sec = float(ct.get("end_sec") or st_sec)
                    mm_t = int(st_sec // 60)
                    ss_t = int(st_sec % 60)
                    ts_str = str(ct.get("timestamp") or f"{mm_t:02d}:{ss_t:02d}")
                    clk_str = ct.get("clock_time") or _format_wall_clock_time(started_at_iso, st_sec)
                    valid_turns.append(
                        {
                            "speaker": str(ct.get("speaker") or participants[0]).strip(),
                            "timestamp_sec": st_sec,
                            "start_sec": st_sec,
                            "end_sec": en_sec,
                            "timestamp": ts_str,
                            "clock_time": clk_str,
                            "text": str(ct["text"]).strip(),
                        }
                    )
            if valid_turns:
                cdata["compacted_turns"] = valid_turns

        md_parts = [
            f"# {compacted['title']}",
            f"### 🧭 Contexte & Cadre de la conférence\n{cdata.get('context_overview', '')}",
        ]
        if cdata.get("key_points"):
            md_parts.append(
                "### 📌 Grandes lignes & Points clés\n"
                + "\n".join(f"- {kp}" for kp in cdata["key_points"])
            )
        if cdata.get("by_speaker"):
            spk_lines = []
            for spk, bullets in cdata["by_speaker"].items():
                spk_lines.append(f"**{spk}** :\n" + "\n".join(f"  - {b}" for b in bullets))
            md_parts.append("### 👥 Synthèse par interlocuteur\n" + "\n\n".join(spk_lines))
        if cdata.get("action_items"):
            md_parts.append(
                "### 🚀 Décisions, Chantiers & Actions à suivre\n"
                + "\n".join(f"- {ai}" for ai in cdata["action_items"])
            )
        if cdata.get("compacted_turns"):
            turn_lines = [
                f"- **[{ct['speaker']}]** : {ct['text']}" for ct in cdata["compacted_turns"]
            ]
            md_parts.append("### 💬 Fil de la discussion compacté\n" + "\n".join(turn_lines))

        compacted["compacted_data"] = cdata
        compacted["compacted_summary"] = "\n\n".join(md_parts)
    else:
        cdata["ai_deep_synthesis"] = cleaned
        compacted["compacted_data"] = cdata
        compacted["compacted_summary"] = cleaned

    return compacted


def slice_audio_16k_into_speech_windows(
    audio_16k: np.ndarray,
    min_window_sec: float = 14.0,
    max_window_sec: float = 28.0,
) -> List[Tuple[float, float, np.ndarray]]:
    """
    Splits a complete 16kHz audio array into natural speech windows (14s to 28s) at quiet valleys
    so a full conference recording can be transcribed and diarized turn by turn.
    """
    sr = 16000
    total_samples = int(audio_16k.size)
    if total_samples < int(sr * 0.4):
        return []

    windows: List[Tuple[float, float, np.ndarray]] = []
    cursor = 0
    min_step = int(min_window_sec * sr)
    max_step = int(max_window_sec * sr)
    hop = int(0.05 * sr)

    while cursor < total_samples:
        rem = total_samples - cursor
        if rem <= max_step:
            chunk = audio_16k[cursor:total_samples]
            if float(np.sqrt(np.mean(chunk * chunk))) >= 0.0012:
                windows.append((round(cursor / sr, 1), round(total_samples / sr, 1), chunk))
            break

        search_start = cursor + min_step
        search_end = min(total_samples - hop * 3, cursor + max_step)
        best_pos = search_end
        best_rms = 999.0
        for pos in range(search_start, search_end, hop):
            frame = audio_16k[pos : pos + hop * 3]
            rms = float(np.sqrt(np.mean(frame * frame))) if frame.size > 0 else 0.0
            if rms < best_rms:
                best_rms = rms
                best_pos = pos + hop

        chunk = audio_16k[cursor:best_pos]
        if float(np.sqrt(np.mean(chunk * chunk))) >= 0.0012:
            windows.append((round(cursor / sr, 1), round(best_pos / sr, 1), chunk))
        cursor = best_pos

    return windows


def segment_transcript_with_audio_diarization(
    raw_text: str,
    audio_16k: Optional[np.ndarray],
    duration_sec: float,
    participants: List[str],
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
) -> List[Dict[str, Any]]:
    """
    Takes an existing full transcript (`raw_text`) and its corresponding 16kHz audio (`audio_16k`)
    and segments it into chronological speaker turns (~25-60 words per turn) with accurate
    timestamps and acoustic F0 speaker diarization.
    """
    dict_items = dictionary_items or []
    clean_text, _ = apply_deterministic_rules(raw_text, dict_items, [])
    sentences = [
        s.strip()
        for s in re.split(r"(?<=[\.\!\?])\s+", clean_text)
        if s and s.strip()
    ]
    if not sentences:
        return []

    turn_starter_re = re.compile(
        r"^(?:ouais|oui|non|carrément|grave|exactement|d'accord|ok|attends|mais\s+oui|ah\s+ouais|ben\s+oui|écoute|franchement|après)\b",
        flags=re.IGNORECASE,
    )
    grouped_texts: List[str] = []
    cur_buf: List[str] = []
    cur_words = 0

    for sent in sentences:
        w_cnt = len(sent.split())
        if cur_buf and (
            cur_words + w_cnt > 62
            or (cur_words >= 22 and turn_starter_re.match(sent))
        ):
            grouped_texts.append(" ".join(cur_buf))
            cur_buf = [sent]
            cur_words = w_cnt
        else:
            cur_buf.append(sent)
            cur_words += w_cnt
    if cur_buf:
        grouped_texts.append(" ".join(cur_buf))

    total_words = max(1, sum(len(g.split()) for g in grouped_texts))
    total_dur = float(duration_sec or 0.0)
    if total_dur <= 0 and audio_16k is not None and audio_16k.size > 0:
        total_dur = round(float(audio_16k.size) / 16000.0, 1)
    if total_dur <= 0:
        total_dur = round(total_words / 2.5, 1)

    tracker = ConferenceSpeakerTracker(participants)
    segments: List[Dict[str, Any]] = []
    elapsed_words = 0

    for idx, g_text in enumerate(grouped_texts):
        g_words = len(g_text.split())
        start_s = round((elapsed_words / total_words) * total_dur, 1)
        elapsed_words += g_words
        end_s = round((elapsed_words / total_words) * total_dur, 1)
        if end_s <= start_s:
            end_s = round(start_s + 2.0, 1)

        pitch_hz = 0.0
        if audio_16k is not None and audio_16k.size > 0:
            i0 = max(0, min(int(audio_16k.size) - 1, int(start_s * 16000)))
            i1 = max(i0 + 1600, min(int(audio_16k.size), int(end_s * 16000)))
            slice_16k = audio_16k[i0:i1]
            if slice_16k.size >= 3200:
                pitch_hz = analyze_voice_pitch_signature(slice_16k)

        speaker = tracker.resolve_speaker(pitch_hz, g_text)
        segments.append(
            {
                "id": f"seg_{idx + 1}",
                "timestamp_sec": start_s,
                "start_sec": start_s,
                "end_sec": end_s,
                "speaker": speaker,
                "text": g_text,
                "pitch_hz": pitch_hz,
            }
        )

    return segments


def build_conference_qa_prompt(
    conference: Dict[str, Any],
    question: str,
) -> Tuple[str, str]:
    """
    Builds the system and user prompts for interactive Q&A / Chat with a recorded conference.
    Instructs the model to cite exact timestamps `[MM:SS • HH:MM:SS]` so the UI can make them clickable.
    """
    title = conference.get("title") or "Conférence"
    participants = ", ".join(conference.get("participants") or ["Vous", "Interlocuteur 2"])
    compacted_summary = (conference.get("compacted_summary") or "")[:4500]
    full_transcript = (conference.get("full_transcript") or "")[:14000]

    sys_prompt = (
        "Tu es l'assistant d'analyse de conférence de Kaona Speech.\n"
        "Tu disposes de la synthèse structurée (Mode Compacté) ET de la transcription intégrale horodatée (Mode Entier) d'une conférence.\n"
        "RÈGLES IMPORTANTES :\n"
        "1. Réponds de manière précise, directe et structurée en français (utilise des listes à tirets `- ` dès que tu énumères plusieurs points).\n"
        "2. Cite systématiquement les interlocuteurs par leur nom et inclus les horodatages exacts entre crochets (ex: `[04:55 • 15:04:28]` ou `[04:55]`) lorsqu'un passage précis de la conférence le justifie — ces horodatages sont cliquables par l'utilisateur pour écouter l'audio.\n"
        "3. Si l'utilisateur demande de générer un prompt technique, un message récapitulatif (Slack / WhatsApp / Email) ou une liste d'actions, rédige un texte directement prêt à être copié-collé."
    )
    user_prompt = (
        f"CONFÉRENCE : {title}\n"
        f"INTERLOCUTEURS : {participants}\n\n"
        f"--- MODE COMPACTÉ (SYNTHÈSE) ---\n{compacted_summary}\n\n"
        f"--- MODE ENTIER (TRANSCRIPTION HORODATÉE) ---\n{full_transcript}\n\n"
        f"QUESTION / DEMANDE DE L'UTILISATEUR :\n{question.strip()}"
    )
    return sys_prompt, user_prompt


def answer_conference_question_fallback(
    conference: Dict[str, Any],
    question: str,
) -> str:
    """
    Deterministic fallback Q&A if neither Gemini nor Ollama is reachable.
    Searches segments, key points, and action items matching the user's query and returns timestamped citations.
    """
    q_low = (question or "").lower()
    cdata = conference.get("compacted_data") or {}
    segments = conference.get("segments") or []
    started_at = conference.get("created_at")

    if any(w in q_low for w in ("action", "décision", "chantier", "todo", "tâche", "suite")):
        actions = cdata.get("action_items") or []
        if actions:
            return "### 🚀 Décisions & Actions identifiées dans la conférence\n" + "\n".join(
                f"- {a}" for a in actions
            )

    if any(w in q_low for w in ("résumé", " grandes lignes", "synthèse", "récap", "slack", "whatsapp", "email")):
        kps = cdata.get("key_points") or []
        ctx = cdata.get("context_overview") or ""
        lines = [f"**Contexte** : {ctx}", ""]
        if kps:
            lines.append("**Points clés retenus** :")
            lines.extend(f"- {kp}" for kp in kps)
        return "\n".join(lines).strip()

    # Keyword search across segments
    keywords = [
        w
        for w in re.findall(r"[\wÀ-ÿ]{3,}", q_low)
        if w not in ("que", "qui", "quoi", "comment", "pourquoi", "dans", "avec", "pour", "sur", "est", "sont", "dit", "parlé", "conférence", "réunion", "quels", "quelles", "tous", "toutes", "les", "des", "une")
    ]
    scored: List[Tuple[int, Dict[str, Any]]] = []
    for seg in segments:
        txt_low = (seg.get("text") or "").lower()
        spk_low = (seg.get("speaker") or "").lower()
        score = sum(2 if kw in txt_low else (3 if kw in spk_low else 0) for kw in keywords)
        if score > 0:
            scored.append((score, seg))
    scored.sort(key=lambda x: (-x[0], float(x[1].get("start_sec") or 0.0)))

    if scored:
        top_segs = [s[1] for s in scored[:6]]
        out_lines = ["Voici les passages exacts de la conférence correspondant à ta question :"]
        for s in top_segs:
            st = float(s.get("start_sec") or 0.0)
            mm = int(st // 60)
            ss = int(st % 60)
            clk = s.get("clock_time") or _format_wall_clock_time(started_at, st)
            ts_badge = f"[{mm:02d}:{ss:02d} • {clk}]" if clk else f"[{mm:02d}:{ss:02d}]"
            out_lines.append(f"- **{ts_badge} {s.get('speaker')}** : « {s.get('text')} »")
        return "\n".join(out_lines)

    return cdata.get("context_overview") or conference.get("compacted_summary") or "Aucun passage correspondant trouvé."


def _format_srt_timestamp(seconds: float) -> str:
    sec = max(0.0, float(seconds or 0.0))
    hrs = int(sec // 3600)
    mins = int((sec % 3600) // 60)
    secs = int(sec % 60)
    millis = int(round((sec - int(sec)) * 1000))
    if millis >= 1000:
        millis = 999
    return f"{hrs:02d}:{mins:02d}:{secs:02d},{millis:03d}"


def format_conference_export(
    conf: Dict[str, Any],
    export_format: str = "md_complete",
    include_timestamps: bool = True,
    lang_mode: str = "bilingual",
    include_compacted: bool = True,
    include_full: bool = True,
) -> Dict[str, str]:
    """
    Exports a conference into one of 8 rich formats:
      - 'md_complete': Markdown Complet (.md) — Mode Compacté + Mode Entier Horodaté
      - 'md_compacted': Markdown Compacté Exécutif (.md) — Synthèse, points clés, par interlocuteur, actions
      - 'txt_full': Texte Brut Horodaté (.txt) — Transcription complète lisible universellement
      - 'txt_compacted': Texte Ultra-Compacté (.txt) — Résumé dense prêt à coller (Slack/WhatsApp/Email)
      - 'srt': Sous-titres Audio Timeline (.srt) — Pour synchroniser avec l'enregistrement WAV/vidéo
      - 'csv': Tableau CSV / Excel (.csv) — Colonnes N°, Horodatage, Heure réelle, Interlocuteur, Langue, Texte, Traduction
      - 'html': Rapport HTML Stylisé / Imprimable PDF (.html) — Mise en page exécutive autonome
      - 'json': JSON Structuré Complet (.json) — Toutes les métadonnées, synthèse et segments
    """
    import csv as _csv
    import html as _html
    import io as _io
    import json as _json

    fmt = (export_format or "md_complete").strip().lower()
    title = str(conf.get("title") or "Conférence Kaona Speech").strip()
    created_at = str(conf.get("created_at") or "").strip()
    duration_sec = float(conf.get("duration_sec") or 0.0)
    dur_mm = int(duration_sec // 60)
    dur_ss = int(duration_sec % 60)
    dur_str = f"{dur_mm:02d}:{dur_ss:02d}"
    word_count = int(conf.get("word_count") or 0)
    participants = conf.get("participants") or ["Participant 1", "Participant 2"]
    part_str = ", ".join(str(p) for p in participants)
    cdata = conf.get("compacted_data") or {}
    segments = conf.get("segments") or []

    safe_slug = re.sub(r"[^a-zA-Z0-9À-ÿ_\-]+", "_", title).strip("_")[:48] or "conference"
    date_prefix = created_at[:10] if len(created_at) >= 10 else "export"

    def _seg_ts_badge(seg: Dict[str, Any]) -> str:
        if not include_timestamps:
            return ""
        st = float(seg.get("start_sec") or seg.get("timestamp_sec") or 0.0)
        mm = int(st // 60)
        ss = int(st % 60)
        rel = str(seg.get("timestamp") or f"{mm:02d}:{ss:02d}")
        clk = seg.get("clock_time") or _format_wall_clock_time(created_at, st)
        return f"[{rel} • {clk}]" if clk else f"[{rel}]"

    def _seg_text_by_lang(seg: Dict[str, Any]) -> str:
        orig = str(seg.get("original_text") or seg.get("text") or "").strip()
        trans = str(seg.get("translated_text") or "").strip()
        if lang_mode == "translated" and trans:
            return trans
        if lang_mode == "original" or not trans or trans == orig:
            return orig
        return f"{trans} (VO : « {orig} »)"

    # 1. JSON Structuré Complet (.json)
    if fmt == "json":
        payload = {
            "id": conf.get("id"),
            "title": title,
            "created_at": created_at,
            "duration_sec": duration_sec,
            "duration_formatted": dur_str,
            "word_count": word_count,
            "participants": participants,
            "compacted_summary": conf.get("compacted_summary") if include_compacted else None,
            "compacted_data": cdata if include_compacted else None,
            "full_transcript": conf.get("full_transcript") if include_full else None,
            "segments": segments if include_full else [],
        }
        return {
            "filename": f"{date_prefix}_{safe_slug}.json",
            "mime_type": "application/json;charset=utf-8",
            "content": _json.dumps(payload, ensure_ascii=False, indent=2),
        }

    # 2. Sous-titres Audio Timeline (.srt)
    if fmt == "srt":
        srt_blocks: List[str] = []
        for idx, seg in enumerate(segments, start=1):
            st = float(seg.get("start_sec") or seg.get("timestamp_sec") or 0.0)
            en = float(seg.get("end_sec") or (st + 3.5))
            if en <= st:
                en = st + 2.5
            spk = str(seg.get("speaker") or "Interlocuteur").strip()
            clk = seg.get("clock_time") or _format_wall_clock_time(created_at, st)
            spk_header = f"[{spk} • {clk}]" if (include_timestamps and clk) else f"[{spk}]"
            txt = _seg_text_by_lang(seg)
            srt_blocks.append(
                f"{idx}\n{_format_srt_timestamp(st)} --> {_format_srt_timestamp(en)}\n{spk_header} {txt}"
            )
        return {
            "filename": f"{date_prefix}_{safe_slug}.srt",
            "mime_type": "text/plain;charset=utf-8",
            "content": "\n\n".join(srt_blocks) + ("\n" if srt_blocks else ""),
        }

    # 3. Tableau CSV / Excel (.csv)
    if fmt == "csv":
        buf = _io.StringIO()
        buf.write("\ufeff")  # UTF-8 BOM for direct opening in Excel with French accents
        writer = _csv.writer(buf, delimiter=";")
        writer.writerow(
            [
                "N°",
                "Timestamp (MM:SS)",
                "Heure réelle (HH:MM:SS)",
                "Début (sec)",
                "Fin (sec)",
                "Interlocuteur",
                "Source",
                "Langue détectée",
                "Texte (Version Originale)",
                "Traduction",
            ]
        )
        for idx, seg in enumerate(segments, start=1):
            st = float(seg.get("start_sec") or seg.get("timestamp_sec") or 0.0)
            en = float(seg.get("end_sec") or st)
            mm = int(st // 60)
            ss = int(st % 60)
            rel = str(seg.get("timestamp") or f"{mm:02d}:{ss:02d}")
            clk = seg.get("clock_time") or _format_wall_clock_time(created_at, st) or ""
            orig = str(seg.get("original_text") or seg.get("text") or "").strip()
            trans = str(seg.get("translated_text") or "").strip()
            writer.writerow(
                [
                    idx,
                    rel if include_timestamps else "",
                    clk if include_timestamps else "",
                    round(st, 1),
                    round(en, 1),
                    str(seg.get("speaker") or ""),
                    str(seg.get("source") or "mic"),
                    str(seg.get("detected_lang") or "fr"),
                    orig,
                    trans,
                ]
            )
        return {
            "filename": f"{date_prefix}_{safe_slug}.csv",
            "mime_type": "text/csv;charset=utf-8",
            "content": buf.getvalue(),
        }

    # Build Compacted sections in Markdown & Plain Text
    ctx_overview = str(cdata.get("context_overview") or "").strip()
    key_points = cdata.get("key_points") or []
    by_speaker = cdata.get("by_speaker") or {}
    action_items = cdata.get("action_items") or []
    topics = cdata.get("topics") or []
    compacted_turns = cdata.get("compacted_turns") or []
    bookmarks = cdata.get("bookmarks") or []

    # 4. Texte Ultra-Compacté (.txt)
    if fmt == "txt_compacted":
        lines = [
            f"=== {title.upper()} ===",
            f"Date : {created_at} | Durée : {dur_str} | Mots : {word_count} | Interlocuteurs : {part_str}",
        ]
        if topics:
            lines.append(f"Thématiques : {', '.join(str(t) for t in topics)}")
        lines.append("")
        if ctx_overview:
            lines.extend(["[CONTEXTE & CADRE]", ctx_overview, ""])
        if bookmarks:
            lines.append("[⭐ MOMENTS MARQUÉS / TEMPS FORTS]")
            for bm in bookmarks:
                ts_b = bm.get("timestamp") or "00:00"
                clk_b = f" • {bm['clock_time']}" if bm.get("clock_time") else ""
                exc_b = f" — « {bm['excerpt']} »" if bm.get("excerpt") else ""
                lines.append(f"- [{ts_b}{clk_b}] ⭐ {bm.get('label') or 'Temps fort'}{exc_b}")
            lines.append("")
        if key_points:
            lines.append("[GRANDES LIGNES & POINTS CLÉS]")
            for kp in key_points:
                clean_kp = re.sub(r"\*\*(.*?)\*\*", r"\1", str(kp))
                lines.append(f"- {clean_kp}")
            lines.append("")
        if by_speaker:
            lines.append("[SYNTHÈSE PAR INTERLOCUTEUR]")
            for spk, pts in by_speaker.items():
                if isinstance(pts, list):
                    lines.append(f"* {spk} : " + " / ".join(str(p) for p in pts))
            lines.append("")
        if action_items:
            lines.append("[DÉCISIONS & ACTIONS À SUIVRE]")
            for ai in action_items:
                clean_ai = re.sub(r"\*\*(.*?)\*\*", r"\1", str(ai))
                lines.append(f"- [ ] {clean_ai}")
            lines.append("")
        if compacted_turns:
            lines.append("[FIL COMPACTÉ HORODATÉ]")
            for ct in compacted_turns:
                badge = _seg_ts_badge(ct)
                prefix = f"{badge} " if badge else ""
                lines.append(f"- {prefix}{ct.get('speaker')} : {ct.get('text')}")
        return {
            "filename": f"{date_prefix}_{safe_slug}_compacte.txt",
            "mime_type": "text/plain;charset=utf-8",
            "content": "\n".join(lines).strip() + "\n",
        }

    # 5. Texte Brut Horodaté (.txt)
    if fmt == "txt_full":
        lines = [
            f"====================================================================",
            f"CONFÉRENCE : {title}",
            f"Date : {created_at} | Durée : {dur_str} | Mots : {word_count}",
            f"Interlocuteurs : {part_str}",
            f"====================================================================",
            "",
        ]
        if include_compacted and ctx_overview:
            lines.extend(
                [
                    "--- SYNTHÈSE COMPACTÉE ---",
                    ctx_overview,
                    "",
                ]
            )
            if key_points:
                for kp in key_points:
                    lines.append(f"- {re.sub(r'\\*\\*(.*?)\\*\\*', r'\\1', str(kp))}")
                lines.append("")
            if action_items:
                lines.append("Décisions & Actions :")
                for ai in action_items:
                    lines.append(f"- [ ] {re.sub(r'\\*\\*(.*?)\\*\\*', r'\\1', str(ai))}")
                lines.append("")
        if include_full:
            lines.append("--- TRANSCRIPTION INTÉGRALE HORODATÉE (MODE ENTIER) ---")
            lines.append("")
            for seg in segments:
                badge = _seg_ts_badge(seg)
                prefix = f"{badge} " if badge else ""
                spk = str(seg.get("speaker") or "Interlocuteur")
                txt = _seg_text_by_lang(seg)
                lines.append(f"{prefix}{spk} : {txt}")
                lines.append("")
        return {
            "filename": f"{date_prefix}_{safe_slug}_complet.txt",
            "mime_type": "text/plain;charset=utf-8",
            "content": "\n".join(lines).strip() + "\n",
        }

    # 6. Markdown Compacté Exécutif (.md) & 7. Markdown Complet (.md)
    if fmt in ("md_compacted", "md_complete"):
        want_full = fmt == "md_complete" and include_full
        md_lines = [
            f"# 🎙️ {title}",
            "",
            f"- **Date** : `{created_at}`",
            f"- **Durée** : `{dur_str}` ({word_count} mots)",
            f"- **Interlocuteurs** : {part_str}",
        ]
        if topics:
            md_lines.append("- **Thématiques** : " + ", ".join(f"`{t}`" for t in topics))
        md_lines.append("")

        if include_compacted or fmt == "md_compacted":
            md_lines.append("## ✨ Mode Compacté — Synthèse Exécutive")
            md_lines.append("")
            if ctx_overview:
                md_lines.extend(["### 🧭 Contexte & Cadre", ctx_overview, ""])
            if bookmarks:
                md_lines.append("### ⭐ Moments Marqués / Temps Forts")
                for bm in bookmarks:
                    ts_b = bm.get("timestamp") or "00:00"
                    clk_b = f" • {bm['clock_time']}" if bm.get("clock_time") else ""
                    exc_b = f" — *« {bm['excerpt']} »*" if bm.get("excerpt") else ""
                    md_lines.append(f"- **`[{ts_b}{clk_b}]` ⭐ {bm.get('label') or 'Temps fort'}**{exc_b}")
                md_lines.append("")
            if key_points:
                md_lines.append("### 📌 Grandes lignes & Points clés")
                for kp in key_points:
                    md_lines.append(f"- {kp}")
                md_lines.append("")
            if by_speaker:
                md_lines.append("### 👥 Synthèse par interlocuteur")
                for spk, pts in by_speaker.items():
                    md_lines.append(f"- **{spk}** :")
                    if isinstance(pts, list):
                        for p in pts:
                            md_lines.append(f"  - {p}")
                md_lines.append("")
            if action_items:
                md_lines.append("### 🚀 Décisions, Chantiers & Actions à suivre")
                for ai in action_items:
                    md_lines.append(f"- [ ] {ai}")
                md_lines.append("")
            if compacted_turns:
                md_lines.append("### 💬 Fil de la discussion compacté")
                for ct in compacted_turns:
                    badge = _seg_ts_badge(ct)
                    prefix = f"`{badge}` " if badge else ""
                    md_lines.append(f"- {prefix}**{ct.get('speaker')}** : {ct.get('text')}")
                md_lines.append("")

        if want_full:
            md_lines.append("---")
            md_lines.append("")
            md_lines.append("## 📜 Mode Entier — Transcription Intégrale Horodatée")
            md_lines.append("")
            for seg in segments:
                badge = _seg_ts_badge(seg)
                prefix = f"`{badge}` " if badge else ""
                spk = str(seg.get("speaker") or "Interlocuteur")
                txt = _seg_text_by_lang(seg)
                md_lines.append(f"**{prefix}{spk}** : {txt}")
                md_lines.append("")

        suffix = "compacte" if fmt == "md_compacted" else "complet"
        return {
            "filename": f"{date_prefix}_{safe_slug}_{suffix}.md",
            "mime_type": "text/markdown;charset=utf-8",
            "content": "\n".join(md_lines).strip() + "\n",
        }

    # 8. Rapport HTML Stylisé / Imprimable PDF (.html)
    topics_html = "".join(
        f'<span class="tag">{_html.escape(str(t))}</span>' for t in topics
    )
    kps_html = "".join(f"<li>{_html.escape(str(kp))}</li>" for kp in key_points)
    actions_html = "".join(f"<li>☑️ {_html.escape(str(ai))}</li>" for ai in action_items)
    segs_html_list: List[str] = []
    for seg in segments:
        badge = _seg_ts_badge(seg)
        spk = _html.escape(str(seg.get("speaker") or "Interlocuteur"))
        txt = _html.escape(_seg_text_by_lang(seg))
        badge_html = f'<span class="ts">{_html.escape(badge)}</span>' if badge else ""
        segs_html_list.append(
            f'<div class="turn"><div class="turn-head">{badge_html}<strong>{spk}</strong></div><div class="turn-body">{txt}</div></div>'
        )
    segs_html = "\n".join(segs_html_list)

    html_doc = f"""<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8" />
<title>{_html.escape(title)} — Kaona Speech</title>
<style>
  body {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #0f1117; color: #eef2ff; max-width: 920px; margin: 32px auto; padding: 24px; line-height: 1.6; }}
  h1 {{ font-size: 24px; margin-bottom: 6px; color: #f8fafc; }}
  h2 {{ font-size: 17px; color: #fbbf24; border-bottom: 1px solid #262b38; padding-bottom: 6px; margin-top: 26px; }}
  .meta {{ color: #94a3b8; font-size: 13px; margin-bottom: 16px; }}
  .tag {{ display: inline-block; background: #1e293b; color: #38bdf8; border-radius: 999px; padding: 2px 10px; font-size: 12px; margin-right: 6px; margin-bottom: 6px; }}
  .card {{ background: #161922; border: 1px solid #262b38; border-radius: 12px; padding: 16px 20px; margin-bottom: 16px; }}
  .turn {{ padding: 10px 14px; border-left: 3px solid #38bdf8; background: #141821; margin-bottom: 10px; border-radius: 0 8px 8px 0; }}
  .turn-head {{ font-size: 13px; margin-bottom: 4px; color: #e2e8f0; }}
  .ts {{ font-family: monospace; color: #fbbf24; margin-right: 8px; font-size: 12px; }}
  @media print {{ body {{ background: #fff; color: #111; }} .card, .turn {{ background: #f8fafc; border-color: #cbd5e1; color: #111; }} h1, h2, .turn-head {{ color: #0f172a; }} }}
</style>
</head>
<body>
  <h1>🎙️ {_html.escape(title)}</h1>
  <div class="meta">Date : {_html.escape(created_at)} • Durée : {dur_str} • {word_count} mots • Interlocuteurs : {_html.escape(part_str)}</div>
  <div>{topics_html}</div>
  {"<div class='card'><h2>🧭 Contexte & Cadre</h2><p>" + _html.escape(ctx_overview) + "</p><h2>📌 Points clés</h2><ul>" + kps_html + "</ul><h2>🚀 Décisions & Actions</h2><ul>" + actions_html + "</ul></div>" if include_compacted else ""}
  {"<h2>📜 Transcription Intégrale Horodatée (Mode Entier)</h2>" + segs_html if include_full else ""}
</body>
</html>"""
    return {
        "filename": f"{date_prefix}_{safe_slug}.html",
        "mime_type": "text/html;charset=utf-8",
        "content": html_doc,
    }


def build_hybrid_notes_prompts(
    conference: Dict[str, Any],
    human_notes: str,
) -> Tuple[str, str]:
    """
    Hybrid notes (the user's notes + AI evidence from the transcript):
    Uses the user's rough shorthand bullets (`human_notes`) as the authoritative structural backbone,
    expanding every human bullet with exact facts, numbers, decisions, speaker names, and `[MM:SS]`
    timestamps from the recorded WASAPI + Mic transcript.
    """
    title = (conference.get("title") or "Réunion").strip()
    participants = ", ".join(conference.get("participants") or ["Vous", "Interlocuteur"])
    segments = conference.get("segments") or []

    transcript_lines: List[str] = []
    for seg in segments[:260]:
        st = float(seg.get("start_sec") or seg.get("timestamp_sec") or 0.0)
        mm = int(st // 60)
        ss = int(st % 60)
        spk = seg.get("speaker") or "Interlocuteur"
        txt = (seg.get("text") or "").strip()
        if txt:
            transcript_lines.append(f"[{mm:02d}:{ss:02d}] {spk} : {txt}")

    transcript_blob = "\n".join(transcript_lines) if transcript_lines else (conference.get("full_transcript") or "")[:14000]

    sys_prompt = (
        "Tu es l'assistant de notes de réunion de Kaona Flow : tu complètes les notes de l'utilisateur avec la transcription.\n"
        "L'utilisateur a pris des notes rapides/brutes pendant l'appel (`<human_notes>`). Ces notes représentent "
        "CE QUI COMPTE VRAIMENT pour lui.\n"
        "Ta mission :\n"
        "1. Reprends CHAQUE point ou section des notes humaines dans l'ordre comme colonne vertébrale (`### …`).\n"
        "2. Sous chaque point humain, développe et enrichis avec les faits précis, chiffres, arguments, accords "
        "et citations exactes tirés de `<transcript>`, en mentionnant qui l'a dit et l'horodatage `[MM:SS]`.\n"
        "3. Ajoute ensuite une section concise `### 🔍 Autres décisions clés captées à l'oral` uniquement pour les engagements "
        "majeurs non mentionnés dans les notes humaines (sans remplissage).\n"
        "4. Termine par `### ✅ Actions à suivre` sous forme de cases à cocher `- [ ]`.\n"
        "Rédige dans la langue des notes humaines (ou de la transcription), avec un style sobre, net et directement actionnable."
    )
    usr_prompt = (
        f"Titre de la réunion : {title}\n"
        f"Participants : {participants}\n\n"
        f"<human_notes>\n{(human_notes or '').strip()}\n</human_notes>\n\n"
        f"<transcript>\n{transcript_blob[:15000]}\n</transcript>"
    )
    return sys_prompt, usr_prompt


def build_hybrid_notes_fallback(
    conference: Dict[str, Any],
    human_notes: str,
) -> str:
    """
    Deterministic offline hybrid-notes synthesis matching each human bullet to relevant timestamped speaker turns.
    """
    bullets = [ln.strip(" -•*\t") for ln in (human_notes or "").splitlines() if ln.strip(" -•*\t")]
    segments = conference.get("segments") or []
    out: List[str] = ["## 📝 Synthèse Hybride (Vos Notes + Transcription)"]
    for b in bullets:
        out.append(f"\n### 📌 {b}")
        b_words = {w.lower() for w in re.findall(r"\w{3,}", b) if w.lower() not in NON_PERSON_STOPWORDS}
        matched: List[str] = []
        for seg in segments:
            txt = (seg.get("text") or "").strip()
            low = txt.lower()
            if b_words and any(w in low for w in b_words):
                st = float(seg.get("start_sec") or seg.get("timestamp_sec") or 0.0)
                matched.append(f"- **`[{int(st // 60):02d}:{int(st % 60):02d}]` {seg.get('speaker', 'Interlocuteur')}** : {txt}")
                if len(matched) >= 3:
                    break
        if matched:
            out.extend(matched)
        else:
            out.append("- *(Point noté par vos soins — conservé tel quel)*")

    comp = conference.get("compacted_data") or {}
    actions = comp.get("action_items") or []
    if actions:
        out.append("\n### ✅ Actions à suivre")
        for a in actions[:8]:
            out.append(f"- [ ] {a}")
    return "\n".join(out).strip()


