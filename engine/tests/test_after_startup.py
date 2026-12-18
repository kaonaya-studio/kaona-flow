"""Automatic network work starts once the app has opened, within 30 seconds.

The Kaona ID sync of an already signed-in session waits a short delay before its first request,
then keeps its usual rhythm; signing in (wake) still goes out at once. Strict local mode stays
without any request.
"""
import unittest
from unittest import mock

from engine.sync import after_startup as after, kaona_id


class _Stop(Exception):
    pass


class _FakeEvent:
    """Event whose wait() records its timeout and stops the loop after `limit` waits."""

    def __init__(self, limit: int):
        self.waits = []
        self.limit = limit

    def wait(self, timeout=None):
        self.waits.append(timeout)
        if len(self.waits) >= self.limit:
            raise _Stop()
        return False

    def clear(self):
        pass

    def set(self):
        pass


class AfterStartupTest(unittest.TestCase):
    def test_no_automatic_task_waits_more_than_60_seconds(self):
        self.assertLessEqual(after.STARTUP_SETTLE_MAX_SEC, 60)
        self.assertTrue(0 < after.ACCOUNT_SYNC_AFTER_SEC <= after.STARTUP_SETTLE_MAX_SEC)

    def test_delay_is_capped(self):
        self.assertEqual(after.after_startup(10 * 60), after.STARTUP_SETTLE_MAX_SEC)
        self.assertEqual(after.after_startup(-5), 0)
        self.assertEqual(after.after_startup(after.ACCOUNT_SYNC_AFTER_SEC), after.ACCOUNT_SYNC_AFTER_SEC)

    def test_first_sync_waits_a_short_delay_then_usual_rhythm(self):
        sync = kaona_id.KaonaIdSync.__new__(kaona_id.KaonaIdSync)
        sync._wake = _FakeEvent(limit=3)
        sync._is_strict_local_only = lambda: False
        sync._get = lambda key: "token"
        calls = []
        sync.sync_now = lambda: calls.append(1)
        with self.assertRaises(_Stop):
            sync.run_forever()
        self.assertEqual(sync._wake.waits, [after.ACCOUNT_SYNC_AFTER_SEC, kaona_id.SYNC_EVERY_SEC, kaona_id.SYNC_EVERY_SEC])
        # Two sync rounds ran between the three waits, none before the first wait.
        self.assertEqual(len(calls), 2)

    def test_strict_local_makes_no_request(self):
        sync = kaona_id.KaonaIdSync.__new__(kaona_id.KaonaIdSync)
        sync._wake = _FakeEvent(limit=3)
        sync._is_strict_local_only = lambda: True
        sync._get = lambda key: "token"
        calls = []
        sync.sync_now = lambda: calls.append(1)
        with self.assertRaises(_Stop):
            sync.run_forever()
        self.assertEqual(calls, [])

    def test_install_does_not_wake_the_sync_at_start(self):
        import inspect

        src = inspect.getsource(kaona_id.install_kaona_id)
        self.assertNotIn("sync.wake()", src.replace("# No sync.wake() here", ""))


if __name__ == "__main__":
    unittest.main()
