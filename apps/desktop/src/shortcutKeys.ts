// Shortcut names shared by the Settings recorder and the labels (dashboard, pill).
// No imports: scripts/check-shortcuts.mjs loads this file on its own (npm test).
//
// The engine keeps Windows key names (RightCtrl, Alt, Win…). On the Mac they are Option (Alt),
// Command (Win), Control, Shift (engine/macos/keys.py), and "RightCtrl", the Windows default
// push-to-talk, means Right Option there (a MacBook has no right Control, engine/macos/hotkeys.py).
// The right Control and right Command of a Mac keyboard are therefore "RCtrl" and "RWin".

export type ShortcutOs = "win" | "mac" | "linux";

const MAC_KEYS: Array<[RegExp, string]> = [
  [/\bRCtrl\b|\bRightControl\b/gi, "⌃ droite"],
  [/\bRWin\b|\bRCmd\b|\bRightCmd\b/gi, "⌘ droite"],
  [/RightCtrl|RightAlt|RAlt|AltGr/gi, "⌥ droite"],
  [/LeftAlt|LAlt\b|\bAlt\b/g, "⌥"],
  [/RightShift/gi, "⇧ droite"],
  [/LeftShift|\bShift\b/g, "⇧"],
  [/LeftCtrl|LCtrl\b|\bCtrl\b/g, "⌃"],
  [/\bWin\b|\bCmd\b/g, "⌘"],
  [/\bEscape\b|\bEsc\b/g, "Échap"],
];

const LINUX_KEYS: Array<[RegExp, string]> = [[/\bWin\b/g, "Super"]];

/** A shortcut as the keyboard of `os` names it. */
export function shortcutLabelFor(spec: string | undefined | null, os: ShortcutOs): string {
  const s = spec || "";
  if (!s) return s;
  if (os === "mac") {
    let out = s;
    for (const [re, v] of MAC_KEYS) out = out.replace(re, v);
    return out.replace(/\s*\+\s*/g, " ");
  }
  if (os === "linux") {
    let out = s;
    for (const [re, v] of LINUX_KEYS) out = out.replace(re, v);
    return out;
  }
  return s;
}

/** Physical keys of an AZERTY keyboard, as the engine names the characters printed on them. */
export const AZERTY_MAP: Record<string, string> = {
  KeyQ: "A",
  KeyW: "Z",
  KeyA: "Q",
  KeyZ: "W",
  Semicolon: "M",
  Period: ":",
  Comma: ";",
  Slash: "!",
};

/** The fields of a KeyboardEvent the recorder reads. */
export type RecordedKey = {
  code: string;
  key: string;
  ctrlKey: boolean;
  shiftKey: boolean;
  altKey: boolean;
  metaKey: boolean;
};

const MODIFIER_CODE = /^(Control|Shift|Alt|Meta)(Left|Right)$/;

/**
 * The shortcut parts for a key pressed in the recorder (Settings › Shortcuts), or null when the
 * key cannot be named (Return, arrows…): the recorder then keeps listening. Recording the
 * modifiers alone would save "Ctrl" for ⌃ + Return, and Control alone would start dictations.
 */
export function recordShortcutParts(
  e: RecordedKey,
  { os, azerty }: { os: ShortcutOs; azerty: boolean }
): string[] | null {
  const parts: string[] = [];
  if (e.code === "ControlRight" && !e.altKey && !e.shiftKey && !e.metaKey) {
    // On the Mac "RightCtrl" is read as Right Option (MacBook default): name the real key.
    parts.push(os === "mac" ? "RCtrl" : "RightCtrl");
  } else if (e.code === "ControlLeft" || e.ctrlKey) {
    parts.push("Ctrl");
  }
  if (e.code === "ShiftRight" && !parts.length) parts.push("RightShift");
  else if (e.code === "ShiftLeft" || e.shiftKey) parts.push("Shift");
  if (e.code === "AltRight") parts.push("RightAlt");
  else if (e.code === "AltLeft" || e.altKey) parts.push("Alt");
  // Right Command alone, on the Mac: "Win" would be the left one.
  if (os === "mac" && e.code === "MetaRight" && !parts.length) parts.push("RWin");
  else if (e.metaKey || e.code === "MetaLeft" || e.code === "MetaRight") parts.push("Win");
  const modifierCount = parts.length;

  if (/^F([1-9]|1[0-9]|2[0-4])$/.test(e.code)) {
    parts.push(e.code);
  } else if (e.code === "Escape") {
    parts.push("Escape");
  } else if (e.code === "Space") {
    parts.push("Space");
  } else if (e.code === "CapsLock") {
    parts.push("CapsLock");
  } else if (e.code === "Backquote") {
    parts.push("²");
  } else if (azerty && AZERTY_MAP[e.code]) {
    parts.push(AZERTY_MAP[e.code]);
  } else if (e.key === ":" || e.key === "/") {
    parts.push(":");
  } else if (e.key === ";" || e.key === ".") {
    parts.push(";");
  } else if (e.key === "!" || e.key === "§") {
    parts.push("!");
  } else if (e.key && e.key.length === 1 && /^[a-zA-Z0-9]$/.test(e.key)) {
    parts.push(e.key.toUpperCase());
  } else if (e.code.startsWith("Key")) {
    parts.push(e.code.slice(3).toUpperCase());
  } else if (e.code.startsWith("Digit")) {
    parts.push(e.code.slice(5));
  }

  if (parts.length === modifierCount && !MODIFIER_CODE.test(e.code)) return null;
  return Array.from(new Set(parts));
}
