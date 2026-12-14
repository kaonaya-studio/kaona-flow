// The dashboard and the pill run on Windows, macOS, and Ubuntu/Linux: what differs on screen.

import { shortcutLabelFor, type ShortcutOs } from "./shortcutKeys";

const navStr =
  typeof navigator !== "undefined" ? `${navigator.platform || ""} ${navigator.userAgent || ""}` : "";

export const IS_MAC = /Mac/i.test(navStr);
export const IS_LINUX = !IS_MAC && /Linux/i.test(navStr) && !/Android/i.test(navStr);
export const IS_WIN = !IS_MAC && !IS_LINUX;
export const CURRENT_OS: ShortcutOs = IS_MAC ? "mac" : IS_LINUX ? "linux" : "win";
/** Microsoft Store (MSIX) build: no kaona-api updates, no UIPI bridge, no start-up shortcut. */
export const IS_WINDOWS_STORE =
  IS_WIN && typeof window !== "undefined" && window.kaonaElectron?.windowsStore === true;

/** The Windows text, or its macOS / Ubuntu counterpart. */
export const osText = (win: string, mac: string, linux?: string): string =>
  IS_MAC ? mac : IS_LINUX ? (linux ?? mac) : win;

/** A shortcut as the keyboard in front of the user names it (src/shortcutKeys.ts). */
export function shortcutLabel(spec: string | undefined | null): string {
  return shortcutLabelFor(spec, CURRENT_OS);
}
