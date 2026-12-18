"""Decoding of audio and video files to 16 kHz mono float32 samples."""

from __future__ import annotations

from typing import List

import numpy as np


def decode_media_16k_mono(file_path: str) -> np.ndarray:
    """
    Decodes any video or audio file (.mp4, .mkv, .mov, .webm, .avi, .wav, .mp3, .m4a, .flac, .ogg, .opus)
    directly to 16 kHz mono float32 [-1.0, 1.0] using PyAV (FFmpeg 7 C bindings, compatible with PyAV 19+).
    """
    import av

    chunks: List[np.ndarray] = []
    with av.open(str(file_path), mode="r") as container:
        if not container.streams.audio:
            return np.zeros(0, dtype=np.float32)
        resampler = av.AudioResampler(format="s16", layout="mono", rate=16000)
        for frame in container.decode(audio=0):
            for rframe in resampler.resample(frame):
                chunks.append(rframe.to_ndarray().reshape(-1))
        for rframe in resampler.resample(None):
            chunks.append(rframe.to_ndarray().reshape(-1))

    if not chunks:
        return np.zeros(0, dtype=np.float32)
    pcm16 = np.concatenate(chunks)
    return pcm16.astype(np.float32) / 32768.0
