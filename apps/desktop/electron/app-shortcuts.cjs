// Global shortcuts the user adds to an action of the app (right click > Add a shortcut), and the
// detection of another dictation app that listens to the same keys.
//
// The page owns the list (id + combination as the shortcut recorder writes it); this module
// registers it with the system and reports, for each one, whether the system accepted it.

const { execFile } = require("child_process");

const KEY_NAMES = {
  ctrl: "Control",
  control: "Control",
  alt: "Alt",
  shift: "Shift",
  win: "Super",
  cmd: "Command",
  space: "Space",
  escape: "Escape",
  esc: "Escape",
  tab: "Tab",
};

/** "Ctrl+Shift+K" (recorder spelling) to an Electron accelerator, or null when it has no equivalent. */
function toAccelerator(combo) {
  if (typeof combo !== "string" || !combo.trim()) return null;
  const parts = combo.split("+").map((p) => p.trim()).filter(Boolean);
  if (parts.length < 2) return null;
  const out = [];
  let keys = 0;
  for (const part of parts) {
    const low = part.toLowerCase();
    if (KEY_NAMES[low]) {
      out.push(KEY_NAMES[low]);
      if (!["control", "alt", "shift", "super", "command"].includes(KEY_NAMES[low].toLowerCase())) keys++;
    } else if (/^f([1-9]|1[0-9]|2[0-4])$/i.test(part)) {
      out.push(part.toUpperCase());
      keys++;
    } else if (/^[a-z0-9]$/i.test(part)) {
      out.push(part.toUpperCase());
      keys++;
    } else {
      return null;
    }
  }
  return keys === 1 ? out.join("+") : null;
}

function createAppShortcuts({ globalShortcut, onFire }) {
  const registered = new Set();

  function clear() {
    for (const accel of registered) {
      try {
        globalShortcut.unregister(accel);
      } catch (_) {}
    }
    registered.clear();
  }

  /** Replaces every registration. list: [{ id, combo }]. Returns [{ id, ok, reason? }]. */
  function sync(list) {
    clear();
    const results = [];
    const seen = new Set();
    for (const item of Array.isArray(list) ? list.slice(0, 200) : []) {
      const id = item && typeof item.id === "string" ? item.id.slice(0, 200) : "";
      if (!id) continue;
      const accel = toAccelerator(item.combo);
      if (!accel) {
        results.push({ id, ok: false, reason: "unsupported" });
        continue;
      }
      if (seen.has(accel)) {
        results.push({ id, ok: false, reason: "duplicate" });
        continue;
      }
      let ok = false;
      try {
        ok = globalShortcut.register(accel, () => onFire(id));
      } catch (_) {
        ok = false;
      }
      if (ok) {
        seen.add(accel);
        registered.add(accel);
        results.push({ id, ok: true });
      } else {
        results.push({ id, ok: false, reason: "taken" });
      }
    }
    return results;
  }

  return { sync, clear };
}

/** True when Wispr Flow is running. Never rejects. */
function isWisprFlowRunning(platform, exec = execFile) {
  return new Promise((resolve) => {
    let cmd;
    let args;
    if (platform === "win32") {
      cmd = "tasklist";
      args = ["/FI", "IMAGENAME eq Wispr Flow.exe", "/NH", "/FO", "CSV"];
    } else if (platform === "darwin") {
      cmd = "pgrep";
      args = ["-x", "Wispr Flow"];
    } else {
      resolve(false);
      return;
    }
    try {
      exec(cmd, args, { timeout: 4000, windowsHide: true }, (err, stdout) => {
        if (platform === "darwin") resolve(!err && String(stdout || "").trim().length > 0);
        else resolve(!err && /wispr flow\.exe/i.test(String(stdout || "")));
      });
    } catch (_) {
      resolve(false);
    }
  });
}

module.exports = { toAccelerator, createAppShortcuts, isWisprFlowRunning };
