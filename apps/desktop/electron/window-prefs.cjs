// Window behaviour chosen in Settings > Appearance > Startup & System Tray, kept by the main process
// itself: it needs them at once (a close, a minimize, the launch) and before the engine answers.
//
//   closeToBackground          closing the dashboard hides it, Kaona Flow keeps running (the tray /
//                              menu bar icon opens it again). false: closing quits.
//   hideFromDockWhenMinimized  minimizing (or closing to the background) hides the window instead, and
//                              on macOS the Dock icon too (app.dock.hide()); on Windows and Linux the
//                              hidden window has no taskbar button.
//
// "Start minimized" stays an engine setting (start_minimized): it writes the --silent argument of the
// login item. A missing or unreadable file means today's behaviour: close hides, minimize minimizes.

const fs = require("fs");
const path = require("path");

const DEFAULTS = Object.freeze({ closeToBackground: true, hideFromDockWhenMinimized: false });
const FILE_NAME = "window-prefs.json";

function normalize(raw) {
  const out = { ...DEFAULTS };
  if (raw && typeof raw === "object") {
    for (const key of Object.keys(DEFAULTS)) {
      if (typeof raw[key] === "boolean") out[key] = raw[key];
    }
  }
  return out;
}

function createWindowPrefs(dir, { fsImpl = fs } = {}) {
  const file = path.join(dir, FILE_NAME);
  let prefs = { ...DEFAULTS };
  try {
    prefs = normalize(JSON.parse(fsImpl.readFileSync(file, "utf8")));
  } catch (_) {}

  return {
    get: () => ({ ...prefs }),
    /** Only the known keys, only booleans; returns the prefs as saved. */
    set(patch) {
      const next = normalize({ ...prefs, ...(patch && typeof patch === "object" ? patch : {}) });
      prefs = next;
      try {
        fsImpl.mkdirSync(dir, { recursive: true });
        const tmp = `${file}.tmp`;
        fsImpl.writeFileSync(tmp, JSON.stringify(next, null, 2), "utf8");
        fsImpl.renameSync(tmp, file);
      } catch (_) {}
      return { ...prefs };
    },
  };
}

module.exports = { DEFAULTS, FILE_NAME, normalize, createWindowPrefs };
