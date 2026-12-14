"""Which recoverable dictations the user may act on (interrupted-dictation recovery).

A recovery entry is written BEFORE Whisper runs, so that the audio survives a crash. While the
transcription is still running the entry must neither be shown as "interrupted" nor be retrieved:
on a busy GPU (a long local LLM job, for instance) the transcription can take minutes, and a second
Whisper run started from the banner doubled the load and produced duplicate history entries.
"""
import threading
from typing import Any, Dict, Iterable, List, Optional, Set

INFLIGHT_MESSAGE = (
    "Cette dictée est encore en cours de transcription (le GPU est peut-être occupé) : "
    "patiente, elle s'enregistrera toute seule."
)
RETRIEVING_MESSAGE = "Cette dictée est déjà en cours de récupération."


class RecoveryTracker:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._inflight: Set[str] = set()
        self._retrieving: Set[str] = set()

    def start(self, rec_id: str) -> None:
        with self._lock:
            self._inflight.add(rec_id)

    def finish(self, rec_id: str) -> None:
        with self._lock:
            self._inflight.discard(rec_id)

    def inflight_ids(self) -> Set[str]:
        with self._lock:
            return set(self._inflight)

    def begin_retrieve(self, rec_id: str) -> Optional[str]:
        """None when the retrieval may start, else the message to show (HTTP 409)."""
        with self._lock:
            if rec_id in self._inflight:
                return INFLIGHT_MESSAGE
            if rec_id in self._retrieving:
                return RETRIEVING_MESSAGE
            self._retrieving.add(rec_id)
            return None

    def end_retrieve(self, rec_id: str) -> None:
        with self._lock:
            self._retrieving.discard(rec_id)

    def offered(self, recs: Iterable[Dict[str, Any]], limit: int) -> List[Dict[str, Any]]:
        inflight = self.inflight_ids()
        return [r for r in recs if r.get("id") not in inflight][:limit]
