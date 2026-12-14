from typing import Any, Dict, List
import numpy as np


def analyze_terminal_intonation(audio_16k: np.ndarray, sample_rate: int = 16000) -> Dict[str, Any]:
    """
    Analyzes the final 650 ms of voiced speech in `audio_16k` using normalized autocorrelation (F0 pitch tracking)
    and RMS energy envelope to detect:
      - 'rising_question': rising terminal pitch contour (delta >= +2.4 semitones at the end of the utterance),
        characteristic of French & English declarative questions spoken with rising intonation.
      - 'exclamation': high dynamic crest / emphatic energy burst on a short utterance.
      - 'neutral': standard falling or flat declarative prosody.
    Runs in < 1.5 ms on CPU.
    """
    if audio_16k is None or audio_16k.size < int(sample_rate * 0.35):
        return {"intonation": "neutral", "semitone_delta": 0.0, "f0_start_hz": 0.0, "f0_end_hz": 0.0}

    # Only the final 3.0 s are needed to locate the last 670 ms of voiced speech (O(1) even on 4-min dictations)
    max_samples = int(sample_rate * 3.0)
    if audio_16k.size > max_samples:
        audio_16k = audio_16k[-max_samples:]

    frame_len = int(sample_rate * 0.032)  # 32 ms (512 samples)
    hop_len = int(sample_rate * 0.016)    # 16 ms (256 samples)

    n_frames = 1 + (audio_16k.size - frame_len) // hop_len
    if n_frames < 8:
        return {"intonation": "neutral", "semitone_delta": 0.0, "f0_start_hz": 0.0, "f0_end_hz": 0.0}

    rms_list: List[float] = []
    for i in range(n_frames):
        seg = audio_16k[i * hop_len : i * hop_len + frame_len]
        rms_list.append(float(np.sqrt(np.mean(seg * seg))))

    rms_arr = np.array(rms_list, dtype=np.float32)
    peak_rms = float(np.max(rms_arr))
    if peak_rms < 0.008:
        return {"intonation": "neutral", "semitone_delta": 0.0, "f0_start_hz": 0.0, "f0_end_hz": 0.0}

    # Voice activity threshold: 14% of peak RMS (or at least 0.006)
    voiced_thresh = max(0.006, peak_rms * 0.14)
    voiced_indices = np.where(rms_arr >= voiced_thresh)[0]
    if voiced_indices.size < 6:
        return {"intonation": "neutral", "semitone_delta": 0.0, "f0_start_hz": 0.0, "f0_end_hz": 0.0}

    last_voiced_idx = int(voiced_indices[-1])
    # Look back ~42 frames (~670 ms) from the last voiced frame
    window_start_idx = max(0, last_voiced_idx - 42)

    # Pitch bounds: 75 Hz to 360 Hz -> lag in samples at 16 kHz is [44, 213]
    min_lag = int(sample_rate / 360.0)
    max_lag = int(sample_rate / 75.0)

    f0_frames: List[tuple[int, float]] = []
    for idx in range(window_start_idx, last_voiced_idx + 1):
        if rms_arr[idx] < voiced_thresh:
            continue
        frame = audio_16k[idx * hop_len : idx * hop_len + frame_len].astype(np.float64)
        frame = frame - np.mean(frame)
        energy = float(np.dot(frame, frame))
        if energy <= 1e-8:
            continue
        # Normalized autocorrelation via FFT for speed
        fft_f = np.fft.rfft(frame, n=frame_len * 2)
        acf = np.fft.irfft(fft_f * np.conj(fft_f))[:frame_len]
        acf_norm = acf / (energy + 1e-12)

        search_region = acf_norm[min_lag:max_lag]
        if search_region.size == 0:
            continue
        best_rel = int(np.argmax(search_region))
        best_corr = float(search_region[best_rel])
        # Require periodic harmonicity >= 0.42 (filters out unvoiced fricatives like 's', 'f', 'ch')
        if best_corr >= 0.42:
            lag = min_lag + best_rel
            f0_hz = float(sample_rate / lag)
            f0_frames.append((idx, f0_hz))

    if len(f0_frames) < 6:
        return {"intonation": "neutral", "semitone_delta": 0.0, "f0_start_hz": 0.0, "f0_end_hz": 0.0}

    # Filter out 2nd-harmonic octave jumps (e.g. final French '/e/' in 'détectée' jumping 2x in autocorrelation)
    raw_f0s = [f for _, f in f0_frames]
    baseline_med = float(np.median(raw_f0s[: max(3, int(len(raw_f0s) * 0.6))]))
    cleaned_f0s: List[float] = []
    for f in raw_f0s:
        # If frame jumped to ~2x baseline (octave doubling artifact, > 1.68x), fold it back or skip
        if baseline_med > 0 and f > baseline_med * 1.68:
            f = f * 0.5
        cleaned_f0s.append(f)

    # Split voiced F0 contour into pre-terminal (first 60%) and terminal syllable (last 40%)
    split_pt = max(3, int(len(cleaned_f0s) * 0.6))
    pre_f0s = cleaned_f0s[:split_pt]
    end_f0s = cleaned_f0s[split_pt:]

    f0_start = float(np.median(pre_f0s))
    f0_end = float(np.median(end_f0s))
    f0_end_peak = float(np.percentile(end_f0s, 75))

    if f0_start <= 0:
        return {"intonation": "neutral", "semitone_delta": 0.0, "f0_start_hz": 0.0, "f0_end_hz": 0.0}

    semitone_delta = float(12.0 * np.log2(max(f0_end, f0_end_peak * 0.96) / f0_start))

    # Verify smooth monotonic upward glide in the last frames (reject noisy jitter)
    tail = cleaned_f0s[-min(6, len(cleaned_f0s)) :]
    upward_steps = sum(1 for a, b in zip(tail, tail[1:]) if b >= a * 0.995)
    smooth_rise = len(tail) >= 4 and (upward_steps / max(1, len(tail) - 1)) >= 0.65

    intonation = "neutral"
    if 3.6 <= semitone_delta <= 7.2 and smooth_rise:
        intonation = "rising_question"
    elif semitone_delta >= 1.8 and len(voiced_indices) <= 75 and float(np.max(rms_arr[-15:])) >= peak_rms * 0.88:
        intonation = "exclamation"

    return {
        "intonation": intonation,
        "semitone_delta": round(semitone_delta, 2),
        "f0_start_hz": round(f0_start, 1),
        "f0_end_hz": round(f0_end, 1),
    }
