// Automatic network work (update check, account sync, Clipboard cloud poll) starts once the app
// has opened, each task after its own short delay, staggered within the first 30 seconds so the
// first screen is not slowed down. A request the user starts (« Check for updates », Kaona ID
// sign-in, an action he launches) goes out at once. Settings still come first: strict local mode,
// automatic updates off and sharing off are checked by each task when it runs.
// The engine has the same limits (engine/sync/after_startup.py); npm test checks both.
const STARTUP_SETTLE_MAX_MS = 30 * 1000;
const UPDATE_CHECK_AFTER_MS = 10 * 1000;
const ACCOUNT_SYNC_AFTER_MS = 20 * 1000;
const CLIPBOARD_POLL_AFTER_MS = 20 * 1000;

/** Runs `task` once, `delayMs` after now (capped at STARTUP_SETTLE_MAX_MS). Returns a cancel function. */
function afterStartup(task, delayMs, setTimer = setTimeout, clearTimer = clearTimeout) {
  const id = setTimer(task, Math.min(Math.max(0, Number(delayMs) || 0), STARTUP_SETTLE_MAX_MS));
  return () => clearTimer(id);
}

module.exports = {
  STARTUP_SETTLE_MAX_MS,
  UPDATE_CHECK_AFTER_MS,
  ACCOUNT_SYNC_AFTER_MS,
  CLIPBOARD_POLL_AFTER_MS,
  afterStartup,
};
