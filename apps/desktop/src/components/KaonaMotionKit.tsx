import React, { useEffect, useLayoutEffect, useRef } from "react";
import {
  getKaonaMotion,
  getKaonaSons,
  type KaonaConfirmApi,
  type KaonaConfirmOptions,
  type KaonaSoundSettingsOptions,
  type KaonaToggleApi,
} from "../kaonaKit";

/**
 * Kaona Kit 1.2.0 for React.
 *
 * Several bricks rewrite the DOM they are given (swap, counter, highlight replace text; confirm
 * relabels its button; toggle.enhance adds a switch next to a checkbox). React must never own the
 * nodes the kit replaces, otherwise a later render would update a detached node. So:
 * - KaonaSwapText, KaonaCounter and KaonaHighlight render an EMPTY span that only the kit fills;
 * - KaonaConfirmLabel gives `confirm` a stable label span, with React's content one level below
 *   (the kit detaches and restores that same node);
 * - KaonaToggleCheckbox keeps the real checkbox (the source of truth) and syncs the switch.
 * Every brick follows the kit's guard-rails (prefers-reduced-motion, html.kaona-calm,
 * html.kaona-lite, data-perf="low"): the result is shown at once, without motion.
 */

/** Text that changes with `swap` (blur-out / rise-in of the old text). */
export const KaonaSwapText: React.FC<{ text: string; className?: string }> = ({ text, className }) => {
  const ref = useRef<HTMLSpanElement | null>(null);
  const first = useRef(true);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    if (first.current) {
      first.current = false;
      el.textContent = text;
      return;
    }
    const m = getKaonaMotion();
    if (m) m.swap(el, text);
    else el.textContent = text;
  }, [text]);
  return (
    <span className={`relative inline-block ${className || ""}`}>
      <span ref={ref} />
    </span>
  );
};

/** A number that changes with `counter` (jumps up a notch, deflates down; hidden at zero). */
export const KaonaCounter: React.FC<{ value: number; hideZero?: boolean; className?: string; title?: string }> = ({
  value,
  hideZero,
  className,
  title,
}) => {
  const ref = useRef<HTMLSpanElement | null>(null);
  const first = useRef(true);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    if (first.current) {
      first.current = false;
      el.textContent = String(value);
      el.hidden = Boolean(hideZero) && !value;
      return;
    }
    const m = getKaonaMotion();
    if (m?.counter) m.counter(el, value, { hideZero });
    else {
      el.textContent = String(value);
      el.hidden = Boolean(hideZero) && !value;
    }
  }, [value, hideZero]);
  return <span ref={ref} className={className} title={title} />;
};

/** A text whose matches of `query` get the highlighter sweep (`highlight`, accents and case ignored). */
export const KaonaHighlight: React.FC<{ text: string; query: string; className?: string; title?: string }> = ({
  text,
  query,
  className,
  title,
}) => {
  const ref = useRef<HTMLSpanElement | null>(null);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    el.textContent = text;
    const q = (query || "").trim();
    if (q) getKaonaMotion()?.highlight?.(el, q);
  }, [text, query]);
  return <span ref={ref} className={className} title={title} />;
};

/** The label span `confirm` relabels; React's content stays in the inner span. */
export const KaonaConfirmLabel: React.FC<{ children: React.ReactNode; className?: string }> = ({ children, className }) => (
  <span className={`kconfirm__lbl ${className || ""}`}>
    <span className="inline-flex items-center gap-1.5">{children}</span>
  </span>
);

/**
 * Save / Export / Send that confirm (`confirm`): shine while `work` runs, then green with a drawn
 * check, or a head shake. Ignores the click while busy. Falls back to running `work` alone.
 */
export async function runKaonaConfirm(
  btn: Element | null,
  work: () => Promise<unknown>,
  opts: Omit<KaonaConfirmOptions, "work"> = {}
): Promise<boolean> {
  if (btn && (btn as HTMLElement).dataset?.kaonaBusy === "1") return false;
  const m = getKaonaMotion();
  let api: KaonaConfirmApi | null = null;
  try {
    api = m?.confirm ? m.confirm(btn, opts) : null;
  } catch {
    api = null;
  }
  try {
    await work();
    api?.done(opts.doneLabel);
    return true;
  } catch {
    api?.fail(opts.failLabel);
    return false;
  }
}

type CheckboxProps = Omit<React.InputHTMLAttributes<HTMLInputElement>, "type">;

/**
 * A settings checkbox shown as the kit's stretchy switch (`toggle.enhance`, s2·d2). The checkbox
 * stays the source of truth (its <label> still works); `onChange` receives an event-like object
 * whose `target.checked` is the new value, as with a plain checkbox.
 */
export const KaonaToggleCheckbox: React.FC<CheckboxProps> = ({ checked, onChange, disabled, ...rest }) => {
  const ref = useRef<HTMLInputElement | null>(null);
  const api = useRef<KaonaToggleApi | null>(null);
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;

  useEffect(() => {
    const input = ref.current;
    const m = getKaonaMotion();
    if (!input || !m?.toggle) return;
    api.current = m.toggle.enhance(input, {
      onChange: (on) => {
        // React drives checkbox onChange from `click`, not from the `change` the kit dispatches.
        onChangeRef.current?.({ target: { checked: on }, currentTarget: { checked: on } } as unknown as React.ChangeEvent<HTMLInputElement>);
      },
    });
    return () => {
      api.current?.destroy();
      api.current = null;
    };
  }, []);

  useEffect(() => {
    api.current?.set(Boolean(checked));
  }, [checked]);

  useEffect(() => {
    if (api.current) api.current.el.disabled = Boolean(disabled);
  }, [disabled]);

  return <input ref={ref} type="checkbox" checked={Boolean(checked)} onChange={onChange} disabled={disabled} {...rest} />;
};

/**
 * The pill that slides between tabs (`pill`, s3·a3): `hostRef` is the tab bar, the active tab
 * carries `data-kpill-active="true"`. Instant on first paint and on resize.
 */
export function useKaonaPill(hostRef: React.RefObject<HTMLElement | null>, activeKey: string | number | null | undefined): void {
  const shown = useRef(false);
  useLayoutEffect(() => {
    const host = hostRef.current;
    const m = getKaonaMotion();
    if (!host || !m?.pill) return;
    const active = host.querySelector<HTMLElement>('[data-kpill-active="true"]');
    m.pill(host, active, { instant: !shown.current });
    shown.current = true;
  }, [hostRef, activeKey]);
  useEffect(() => {
    const host = hostRef.current;
    const m = getKaonaMotion();
    if (!host || !m?.pill || typeof ResizeObserver === "undefined") return;
    const ro = new ResizeObserver(() => {
      m.pill?.(host, host.querySelector('[data-kpill-active="true"]'), { instant: true });
    });
    ro.observe(host);
    return () => ro.disconnect();
  }, [hostRef]);
}

/**
 * Items that arrive one after the other (`cascade`, s3·a2); while typing, only the new ones
 * (keyed by `data-kcascade-key`). `trigger` changes when the list does.
 */
export function useKaonaCascade(listRef: React.RefObject<HTMLElement | null>, trigger: unknown): void {
  useLayoutEffect(() => {
    const list = listRef.current;
    const m = getKaonaMotion();
    if (!list || !m?.cascade) return;
    const items = Array.from(list.querySelectorAll<HTMLElement>("[data-kcascade-key]"));
    if (!items.length) return;
    m.cascade(items, { key: (el: Element) => (el as HTMLElement).dataset.kcascadeKey || "", container: list } as never);
  }, [listRef, trigger]);
}

/**
 * Delete with « Undo » (`dissolve` + `undoBar`, s15·m2 / s6·a8). The row dissolves, `hide()` takes
 * it out of the list at once; Undo → `restore()`; after the delay (or another delete) → `commit()`,
 * the real deletion.
 */
export function deleteWithUndo(
  rowEl: Element | null,
  o: { text: string; undoLabel: string; hide: () => void; restore: () => void; commit: () => void | Promise<unknown> }
): void {
  const m = getKaonaMotion();
  const showBar = () => {
    if (!m?.undoBar) {
      void o.commit();
      return;
    }
    m.undoBar({
      text: o.text,
      actionLabel: o.undoLabel,
      timeout: 5000,
      sound: true,
      onUndo: o.restore,
      onCommit: () => void o.commit(),
    });
  };
  const after = () => {
    o.hide();
    showBar();
  };
  if (rowEl && m?.dissolve) m.dissolve(rowEl, after, { mode: "pop", sound: true });
  else after();
}

/** The heart for pinned / favourite items (`like`, s5·a3), in the app's accent (--kaona-like). */
export const KaonaLikeIcon: React.FC<{ on: boolean }> = ({ on }) => {
  const ref = useRef<HTMLSpanElement | null>(null);
  useLayoutEffect(() => {
    const host = ref.current;
    const m = getKaonaMotion();
    if (!host || !m?.like) return;
    if (!host.firstChild) host.appendChild(m.like.icon());
    host.querySelector("svg")?.classList.toggle("is-full", on);
  }, [on]);
  return <span ref={ref} className="inline-flex items-center justify-center leading-none" aria-hidden="true" />;
};

/** Plays `like` on the button after the state is set (aria-pressed and .is-liked at once). */
export function playKaonaLike(btn: Element | null, on: boolean): void {
  try {
    getKaonaMotion()?.like?.(btn, on, { sound: true });
  } catch {}
}

/** The theme that opens in a circle from the button (`themeRipple` cover, s3·b1). */
export function kaonaThemeRipple(origin: Element | null, apply: () => void, color?: string, mode: "cover" | "wave" = "cover"): void {
  const m = getKaonaMotion();
  if (m?.themeRipple) m.themeRipple(origin, apply, { mode, color });
  else apply();
}

/** `swap` + drawn check on a copy button: the label says « Copied » for 1.6 s. */
export function useCopiedFlag(): [string | null, (id: string) => void] {
  const [copied, setCopied] = React.useState<string | null>(null);
  const timer = useRef<number | undefined>(undefined);
  useEffect(() => () => window.clearTimeout(timer.current), []);
  const flag = (id: string) => {
    setCopied(id);
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => setCopied(null), 1600);
  };
  return [copied, flag];
}

/**
 * « Interface sounds » and one switch per sound type (Kaona Kit 1.3.0, `KaonaSons.reglages`): the master switch,
 * then Hover, Clicks, Switches, Notifications, Done/copy/cancel/error, Windows, then the app's own `extras`.
 * The Kit owns the block's DOM (React renders an empty host only) and saves to `kaona:sons` / `kaona:sons:off`.
 * No Hover row where there is no mouse (touch screen). Rebuilt when the labels change (language switch).
 */
export const KaonaSoundSettings: React.FC<Omit<KaonaSoundSettingsOptions, "groupes"> & { className?: string }> = ({
  labels,
  extras,
  onChange,
  className,
}) => {
  const ref = useRef<HTMLDivElement | null>(null);
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;
  const signature = JSON.stringify([labels, extras]);
  useEffect(() => {
    const host = ref.current;
    const sons = getKaonaSons();
    if (!host || !sons?.reglages) return;
    let groupes: string[] | undefined;
    try {
      if (window.matchMedia("(hover: none) and (pointer: coarse)").matches) {
        groupes = sons.groupes().map((g) => g.id).filter((id) => id !== "hover");
      }
    } catch {}
    const block = sons.reglages(host, {
      labels,
      extras,
      groupes,
      onChange: (state) => onChangeRef.current?.(state),
    });
    return () => block?.destroy();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [signature]);
  return <div ref={ref} className={className} data-testid="kaona-sound-settings" />;
};
