"""Automatic network work starts once the app has opened, after a short delay (30 s at most).

A request the user starts (sign-in, a sync by hand) goes out at once. Settings still come first:
strict local mode and a signed-out session are checked by the sync loop before each round.
Same limits as apps/desktop/electron/after-startup.cjs; npm test checks both.
"""

STARTUP_SETTLE_MAX_SEC = 30
ACCOUNT_SYNC_AFTER_SEC = 20


def after_startup(delay_sec: float) -> float:
    """Delay to wait after the start before an automatic task, capped at STARTUP_SETTLE_MAX_SEC."""
    return min(max(0.0, float(delay_sec)), float(STARTUP_SETTLE_MAX_SEC))
