// Shortcuts the user adds to an action of the app (right click > Add a shortcut): the combination
// rules, the conflict checks and the stored list. No imports besides types: scripts/check-app-shortcuts.mjs
// loads this file on its own (npm test).

export type AppOs = "win" | "mac" | "linux";

export type AppShortcut = {
  /** "nav:<tab>" for a sidebar entry, "btn:<label>" for any other button. */
  id: string;
  /** What the action is called in the list (the label it had when the shortcut was added). */
  label: string;
  /** Recorder spelling: "Ctrl+Shift+K". */
  combo: string;
  /** Registered with the system (works while another app has the focus) instead of inside Kaona Flow. */
  global: boolean;
};

export type ComboProblem =
  | "empty"
  | "noKey"
  | "needModifier"
  | "altGraph"
  | "optionLetter"
  | "superKey"
  | "reserved";

const MODS = ["Ctrl", "Shift", "Alt", "Win"] as const;
const MOD_SET = new Set<string>([...MODS, "RightCtrl", "RightShift", "RightAlt", "RCtrl", "RWin"]);

export function splitCombo(combo: string): string[] {
  return (combo || "")
    .split("+")
    .map((p) => p.trim())
    .filter(Boolean);
}

/** One spelling per combination: modifiers in a fixed order, then the key. */
export function canonicalCombo(combo: string): string {
  const parts = splitCombo(combo);
  const mods = MODS.filter((m) => parts.includes(m));
  const keys = parts.filter((p) => !(MODS as readonly string[]).includes(p));
  return [...mods, ...keys].join("+");
}

export function mainKey(combo: string): string | null {
  const keys = splitCombo(combo).filter((p) => !MOD_SET.has(p));
  return keys.length === 1 ? keys[0] : null;
}

const isLetterOrDigit = (k: string) => /^[A-Z0-9]$/i.test(k);

// Editing and window shortcuts every app (and the text fields of this one) relies on.
const RESERVED = new Set(["Ctrl+C", "Ctrl+V", "Ctrl+X", "Ctrl+A", "Ctrl+Z", "Ctrl+Y", "Alt+F4", "Ctrl+W", "Ctrl+Q"]);

/** Why this combination cannot be used, or null when it can. */
export function comboProblem(combo: string, os: AppOs, { global }: { global: boolean }): ComboProblem | null {
  const parts = splitCombo(combo);
  if (parts.length === 0) return "empty";
  const key = mainKey(combo);
  if (!key) return "noKey";
  const has = (m: string) => parts.includes(m);
  const mods = parts.filter((p) => (MODS as readonly string[]).includes(p));
  if (os === "mac") {
    // ⌘ is "Win" in the recorder spelling. Option plus a letter types a character.
    if (has("Alt") && !has("Ctrl") && !has("Win") && (isLetterOrDigit(key) || key === "Space")) return "optionLetter";
    if (RESERVED.has(`Ctrl+${key}`) && has("Win") && mods.length === 1) return "reserved";
  } else {
    // On AZERTY and other layouts Ctrl+Alt is AltGr: it types @, # or €.
    if (has("Ctrl") && has("Alt") && isLetterOrDigit(key)) return "altGraph";
    if (has("Win")) return "superKey";
    if (RESERVED.has(canonicalCombo(combo))) return "reserved";
  }
  const isFKey = /^F([1-9]|1[0-9]|2[0-4])$/.test(key);
  if (mods.length === 0 && !(isFKey && !global)) return "needModifier";
  if (global && mods.length === 0) return "needModifier";
  return null;
}

/** Default shortcuts of the other Kaona apps (global ones): a combination meant for another app. */
const OTHER_APPS: Array<{ app: string; win: string[]; mac: string[] }> = [
  { app: "Kaona Capture", win: ["PrintScreen", "Shift+PrintScreen", "Ctrl+PrintScreen"], mac: ["Win+Shift+2", "Win+Shift+7", "Win+Shift+8"] },
  { app: "Kaona Wheel", win: ["Alt+Win"], mac: ["Alt+Space"] },
];

export function otherAppUsing(combo: string, os: AppOs): string | null {
  const c = canonicalCombo(combo);
  for (const entry of OTHER_APPS) {
    const list = os === "mac" ? entry.mac : entry.win;
    if (list.some((x) => canonicalCombo(x) === c)) return entry.app;
  }
  return null;
}

export type ComboOwner = { id: string; label: string; combo: string };

/** Another action of Kaona Flow already using the combination (the one being edited is skipped). */
export function ownerOf(combo: string, owners: ComboOwner[], selfId?: string): ComboOwner | null {
  const c = canonicalCombo(combo);
  if (!c) return null;
  return owners.find((o) => o.id !== selfId && o.combo && canonicalCombo(o.combo) === c) ?? null;
}

const STORE_KEY = "kaona:flow:app-shortcuts";

export function parseStored(raw: string | null): AppShortcut[] {
  if (!raw) return [];
  try {
    const data = JSON.parse(raw);
    if (!Array.isArray(data)) return [];
    const out: AppShortcut[] = [];
    for (const item of data) {
      if (!item || typeof item.id !== "string" || typeof item.combo !== "string" || !item.combo) continue;
      out.push({
        id: item.id.slice(0, 200),
        label: typeof item.label === "string" ? item.label.slice(0, 80) : item.id,
        combo: canonicalCombo(item.combo),
        global: item.global === true,
      });
    }
    return out.slice(0, 200);
  } catch {
    return [];
  }
}

export function loadAppShortcuts(): AppShortcut[] {
  try {
    return parseStored(localStorage.getItem(STORE_KEY));
  } catch {
    return [];
  }
}

export function saveAppShortcuts(list: AppShortcut[]): void {
  try {
    localStorage.setItem(STORE_KEY, JSON.stringify(list));
  } catch {
    /* private mode: the list lives for this session only */
  }
}
