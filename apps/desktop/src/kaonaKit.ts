import "../../../vendor/kaona-kit/1.3.0/kaona-sons.js";
import "../../../vendor/kaona-kit/1.3.0/kaona-motion.js";
import "../../../vendor/kaona-kit/1.3.0/kaona-motion.css";
import "../../../vendor/kaona-kit/1.3.0/kaona-sons-reglages.js";

export type KaonaSoundId =
  | "hover"
  | "click"
  | "notify"
  | "message"
  | "chime"
  | "done"
  | "cancel"
  | "error"
  | "copy"
  | "toggle-on"
  | "toggle-off"
  | "open"
  | "close"
  | "drop"
  | "shutter";

export interface KaonaToastAction {
  label: string;
  run: () => void;
}

export interface KaonaToastOptions {
  title: string;
  text?: string;
  when?: string;
  icon?: Node | string;
  timeout?: number;
  sound?: KaonaSoundId | false;
  actions?: KaonaToastAction[];
}

interface KaonaSonsApi {
  version?: string;
  jouer: (id: string, opts?: { volume?: number; pan?: number }) => boolean;
  couper: (off?: boolean) => boolean;
  volume: (v?: number) => number;
  ecouter: (root?: Document | Element) => () => void;
  liste: () => Array<{ id: string; fr: string; famille: string; nom: string; pour: string; survol?: boolean; groupe?: string }>;
  etat: () => "aucun" | "running" | "suspended";
  // Kaona Kit 1.3.0 (kaona-sons 1.1.0): the sound types, filtered inside jouer().
  groupes: () => Array<{ id: string; sons: string[]; coupe: boolean }>;
  groupeCoupe: (id: string) => boolean;
  couperGroupe: (id: string, coupe?: boolean) => boolean;
  groupeDe: (id: string) => string | null;
  jouerBrut: (id: string, opts?: { volume?: number; pan?: number }) => boolean;
  reglages?: (host: Element, opts: KaonaSoundSettingsOptions) => KaonaSoundSettingsApi | null;
}

export interface KaonaSoundSettingsOptions {
  labels: { title: string; desc?: string; types?: string; groups?: Record<string, string>; extras?: string };
  groupes?: string[];
  extras?: Array<{ id: string; label: string; son?: string }>;
  onChange?: (state: { coupe: boolean; groupes: string[] }) => void;
}

export interface KaonaSoundSettingsApi {
  el: HTMLElement;
  refresh: () => void;
  destroy: () => void;
}

interface KaonaMotionApi {
  swap: (el: Element | null, next: string, opts?: { html?: boolean }) => void;
  check: (opts?: { draw?: boolean }) => SVGSVGElement;
  drawCheck: (svg: Element | null) => void;
  shake: (el: Element | null) => void;
  invalid: (el: Element | null) => void;
  valid: (el: Element | null) => void;
  flash: (el: Element | null, cb?: () => void, ev?: Event) => void;
  flip: (target: Element | Element[] | (() => Element[]), mutate: () => void, opts?: { stagger?: number }) => void;
  leave: (el: Element | null, cb?: () => void) => void;
  closeShrink: (el: Element | null, cb?: () => void) => void;
  openGrow: (el: Element | null) => void;
  toast: (opts: KaonaToastOptions) => string | undefined;
  toasts: {
    configure: (opts: { label?: string; closeLabel?: string }) => void;
    silence: (off?: boolean) => boolean;
    close: (id: string) => void;
    closeAll: () => void;
    list: () => unknown[];
  };
  // Kaona Kit 1.2.0: the second wave of gestures.
  version?: string;
  calm?: () => boolean;
  bump?: (el: Element | null, opts?: { scale?: number }) => boolean;
  counter?: (el: Element | null, value: number | string, opts?: { hideZero?: boolean; dir?: number }) => boolean;
  flyTo?: (
    src: Element | null,
    dst: Element | null,
    opts?: { el?: Element; scale?: number; arc?: number; duration?: number; bump?: boolean; sound?: boolean | string; onArrive?: () => void }
  ) => boolean;
  like?: ((btn: Element | null, on: boolean, opts?: { target?: Element | null; sound?: boolean | string; burst?: boolean }) => boolean) & {
    icon: (opts?: { full?: boolean; className?: string }) => SVGSVGElement;
  };
  pill?: (host: Element | null, active: Element | null, opts?: { instant?: boolean; duration?: number }) => HTMLElement | null;
  toggle?: {
    enhance: (input: HTMLInputElement, opts?: { label?: string; sound?: boolean; onChange?: (on: boolean) => void }) => KaonaToggleApi | null;
  };
  themeRipple?: (origin: Element | Event | null, apply: () => void, opts?: { mode?: "cover" | "wave"; color?: string }) => boolean;
  confirm?: (btn: Element | null, opts?: KaonaConfirmOptions) => KaonaConfirmApi | null;
  cascade?: (items: Element | Element[], opts?: { key?: (el: Element) => string; stagger?: number; distance?: number; max?: number }) => number;
  highlight?: ((root: Element | null, query: string, opts?: { min?: number }) => number) & { clear: (root: Element | null) => void };
  undoBar?: (opts: {
    text: string;
    actionLabel: string;
    label?: string;
    timeout?: number;
    sound?: boolean;
    onUndo?: () => void;
    onCommit?: () => void;
  }) => { el: HTMLElement | null; undo: () => void; commit: () => void; close: () => void };
  dissolve?: (target: Element | Element[] | null, then: () => void, opts?: { mode?: "pop" | "sink" | "tiles"; sound?: boolean | string }) => boolean;
}

export interface KaonaToggleApi {
  el: HTMLButtonElement;
  checked: () => boolean;
  set: (on: boolean) => void;
  toggle: () => boolean;
  destroy: () => void;
}

export interface KaonaConfirmOptions {
  label?: string;
  doneLabel?: string;
  failLabel?: string;
  hold?: number;
  sound?: boolean;
  work?: Promise<unknown> | ((api: KaonaConfirmApi) => Promise<unknown> | unknown);
}

export interface KaonaConfirmApi {
  progress: (p: number) => void;
  done: (text?: string) => void;
  fail: (text?: string) => void;
  reset: () => void;
  busy: () => boolean;
}

declare global {
  interface Window {
    KaonaSons?: KaonaSonsApi;
    KaonaMotion?: KaonaMotionApi;
  }
}

export function getKaonaSons(): KaonaSonsApi | undefined {
  return (globalThis as unknown as { KaonaSons?: KaonaSonsApi }).KaonaSons;
}

export function getKaonaMotion(): KaonaMotionApi | undefined {
  return (globalThis as unknown as { KaonaMotion?: KaonaMotionApi }).KaonaMotion;
}

export function playKaonaSound(id: KaonaSoundId, opts?: { volume?: number; pan?: number }): boolean {
  try {
    return Boolean(getKaonaSons()?.jouer(id, opts));
  } catch {
    return false;
  }
}

export function isSoundsMuted(): boolean {
  try {
    const sons = getKaonaSons();
    if (sons) return Boolean(sons.couper());
    return localStorage.getItem("kaona:sons") === "off";
  } catch {
    return false;
  }
}

export function setSoundsMuted(muted: boolean): boolean {
  try {
    const sons = getKaonaSons();
    if (sons) return Boolean(sons.couper(muted));
    localStorage.setItem("kaona:sons", muted ? "off" : "on");
  } catch {}
  return muted;
}

// The sound types (hover, click, toggles, notify, feedback, windows) live in the Kit since 1.3.0:
// KaonaSons.groupes() / groupeCoupe() / couperGroupe(), filtered inside jouer(), saved under the same key as before
// (localStorage "kaona:sons:off", a JSON array of ids), so the settings users already had stay as they were.
// The dictation cues (api.ts playSoundCue) are Flow's own ids in that same list, each on or off on its own. They reuse
// sounds of the types (toggle-on / toggle-off / done...) but are played by jouerBrut, so muting "Switches" keeps the
// start of a dictation.
export const KAONA_DICTATION_SOUNDS: ReadonlyArray<{ id: string; cue: string; sound: KaonaSoundId }> = [
  { id: "dict-start", cue: "start", sound: "toggle-on" },
  { id: "dict-stop", cue: "stop", sound: "toggle-off" },
  { id: "dict-done", cue: "done", sound: "done" },
  { id: "dict-cancel", cue: "cancel", sound: "cancel" },
  { id: "dict-error", cue: "error", sound: "error" },
];

/** A dictation cue (start, stop, done, cancel, error): played unless its own switch is off; not filtered by type. */
export function playDictationCue(cue: string): boolean {
  const entry = KAONA_DICTATION_SOUNDS.find((e) => e.cue === cue);
  if (!entry) return false;
  try {
    const sons = getKaonaSons();
    if (!sons || sons.groupeCoupe(entry.id)) return false;
    return Boolean(sons.jouerBrut(entry.sound));
  } catch {
    return false;
  }
}

/**
 * Hover sounds (type "Hover"): KaonaSons.ecouter on the document plays `hover` on rows marked
 * `data-kaona-survol` (menus and lists), with the mouse only; the Kit's select menus play it themselves.
 */
let stopSoundListener: (() => void) | null = null;
export function listenKaonaSounds(): void {
  if (stopSoundListener || typeof document === "undefined") return;
  try {
    stopSoundListener = getKaonaSons()?.ecouter(document) || null;
  } catch {}
}

export function isCalmMode(): boolean {
  try {
    return localStorage.getItem("kaona:calm") === "1";
  } catch {
    return false;
  }
}

export function setCalmMode(calm: boolean): void {
  try {
    localStorage.setItem("kaona:calm", calm ? "1" : "0");
  } catch {}
  if (typeof document !== "undefined") {
    document.documentElement.classList.toggle("kaona-calm", calm);
  }
}

export function isMotionReduced(): boolean {
  if (typeof document === "undefined") return true;
  const root = document.documentElement;
  if (
    root.classList.contains("kaona-calm") ||
    root.classList.contains("kaona-lite") ||
    root.dataset.perf === "low"
  ) {
    return true;
  }
  try {
    return window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  } catch {
    return false;
  }
}

export function initKaonaKitEnvironment(): void {
  if (typeof document === "undefined") return;
  const root = document.documentElement;
  root.classList.toggle("kaona-calm", isCalmMode());

  // Modest hardware guardrail: mark kaona-lite + data-perf="low"
  try {
    const cores = navigator.hardwareConcurrency || 4;
    const mem = (navigator as unknown as { deviceMemory?: number }).deviceMemory || 8;
    if (cores <= 2 || mem <= 2) {
      root.classList.add("kaona-lite");
      root.dataset.perf = "low";
    }
  } catch {}
}

export function configureKaonaToasts(label: string, closeLabel: string): void {
  try {
    getKaonaMotion()?.toasts.configure({ label, closeLabel });
  } catch {}
}

export function showKaonaToast(opts: KaonaToastOptions): string | undefined {
  try {
    return getKaonaMotion()?.toast(opts);
  } catch {
    return undefined;
  }
}

export function swapKaonaText(el: Element | null, next: string, opts?: { html?: boolean }): void {
  if (!el) return;
  try {
    const motion = getKaonaMotion();
    if (motion) {
      motion.swap(el, next, opts);
      return;
    }
  } catch {}
  if (opts?.html) {
    (el as HTMLElement).innerHTML = next;
  } else {
    el.textContent = next;
  }
}

export function shakeKaonaElement(el: Element | null): void {
  if (!el) return;
  try {
    getKaonaMotion()?.shake(el);
  } catch {}
}

/**
 * Gesture s9·g6 / s3·c3 (Kaona Kit 1.2.0 `flyTo`): a copy of the clicked element flies in an arc to
 * the Kaona Clipboard entry of the sidebar (`[data-kaona-clip-target]`), which bumps on arrival.
 * Nothing when that entry is not on screen or motion is reduced (the kit checks the guard-rails).
 */
export function flyToClipboardChip(fromEl: Element | null): void {
  if (!fromEl || typeof document === "undefined") return;
  try {
    const target = Array.from(document.querySelectorAll("[data-kaona-clip-target]")).find(
      (el) => (el as HTMLElement).getClientRects().length > 0
    );
    if (!target) return;
    getKaonaMotion()?.flyTo?.(fromEl, target, { scale: 0.45, arc: 50 });
  } catch {}
}
