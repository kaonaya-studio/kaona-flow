// Automatic network work (the update check) starts once the app has opened, staggered within the
// first 30 seconds so it does not slow the first screen. The user's own actions run at once.
// Same limits as electron/after-startup.cjs; npm test checks both.
export const STARTUP_SETTLE_MAX_MS = 30 * 1000;
export const UPDATE_CHECK_AFTER_MS = 10 * 1000;

/** Runs `task` once, `delayMs` after now (capped at STARTUP_SETTLE_MAX_MS). Returns a cancel function. */
export function afterStartup(task: () => void, delayMs: number): () => void {
  const id = window.setTimeout(task, Math.min(Math.max(0, delayMs), STARTUP_SETTLE_MAX_MS));
  return () => window.clearTimeout(id);
}
