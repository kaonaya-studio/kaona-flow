// Right click on a tab, a sidebar entry or a button > "Add a shortcut…": records a key combination
// for that action, inside the app or (checkbox) everywhere. The list lives in Settings > Shortcuts.
// Also: the one-time notice when Wispr Flow is running (it listens to the same keys).
import React, { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { useI18n, type TranslationKey } from "../i18n/I18nContext";
import { CURRENT_OS, shortcutLabel } from "../platform";
import { recordShortcutParts } from "../shortcutKeys";
import {
  canonicalCombo,
  comboProblem,
  loadAppShortcuts,
  mainKey,
  otherAppUsing,
  ownerOf,
  saveAppShortcuts,
  type AppShortcut,
  type ComboOwner,
} from "../appShortcuts";
import ShortcutKeys from "./ShortcutKeys";

// ── Store: one list for the host (right click, key presses) and the Settings list ──

let current: AppShortcut[] = loadAppShortcuts();
let failures: Record<string, string> = {};
const listeners = new Set<() => void>();
const emit = () => listeners.forEach((l) => l());
const subscribe = (l: () => void) => {
  listeners.add(l);
  return () => listeners.delete(l);
};

function setList(next: AppShortcut[]) {
  current = next;
  saveAppShortcuts(next);
  emit();
}

/** Registers the global ones with the system; the answer says which were refused. */
async function syncGlobals(list: AppShortcut[]): Promise<Record<string, string>> {
  const api = window.kaonaElectron?.appShortcuts;
  if (!api) return {};
  const wanted = list.filter((s) => s.global).map((s) => ({ id: s.id, combo: s.combo }));
  try {
    const res = await api.sync(wanted);
    const out: Record<string, string> = {};
    for (const r of res) if (!r.ok) out[r.id] = r.reason || "taken";
    return out;
  } catch {
    return {};
  }
}

export function useAppShortcuts() {
  const list = useSyncExternalStore(subscribe, () => current);
  const fails = useSyncExternalStore(subscribe, () => failures);
  return { list, failures: fails, remove: (id: string) => setList(current.filter((s) => s.id !== id)) };
}

// ── What a right click landed on ──

type Target = { id: string; label: string };

function targetAt(node: EventTarget | null): Target | null {
  if (!(node instanceof Element)) return null;
  if (node.closest("input, textarea, select, [contenteditable='true'], [data-no-app-shortcut], .k-winbtn")) return null;
  const tagged = node.closest<HTMLElement>("[data-kaona-action]");
  const el = tagged || node.closest<HTMLElement>("button, [role='tab'], [role='radio']");
  if (!el) return null;
  const clean = (s: string | null | undefined) => (s || "").replace(/\s+/g, " ").trim().slice(0, 60);
  const label = clean(el.getAttribute("data-kaona-label")) || clean(el.getAttribute("aria-label")) || clean(el.textContent) || clean(el.getAttribute("title"));
  if (!label) return null;
  return { id: el.getAttribute("data-kaona-action") || `btn:${label}`, label };
}

function findAction(id: string): HTMLElement | null {
  if (!id.startsWith("btn:")) {
    const el = document.querySelector<HTMLElement>(`[data-kaona-action="${id.replace(/"/g, '\\"')}"]`);
    return el;
  }
  const label = id.slice(4);
  const norm = (s: string | null | undefined) => (s || "").replace(/\s+/g, " ").trim();
  const all = Array.from(document.querySelectorAll<HTMLElement>("button, [role='tab'], [role='radio']"));
  return (
    all.find((el) => el.offsetParent !== null && (norm(el.getAttribute("aria-label")) === label || norm(el.textContent) === label || norm(el.getAttribute("title")) === label)) || null
  );
}

function runAction(id: string) {
  const el = findAction(id);
  if (el && !(el as HTMLButtonElement).disabled) el.click();
}

// ── Host ──

export const AppShortcutsHost: React.FC<{
  /** The shortcuts of Settings (name + value): a combination used there is refused here. */
  builtin: ComboOwner[];
  azerty: boolean;
}> = ({ builtin, azerty }) => {
  const { t } = useI18n();
  const list = useSyncExternalStore(subscribe, () => current);
  const [menu, setMenu] = useState<{ x: number; y: number; target: Target } | null>(null);
  const [editing, setEditing] = useState<Target | null>(null);
  const editingRef = useRef(false);
  editingRef.current = editing !== null;
  const listRef = useRef(list);
  listRef.current = list;

  // Global ones: registered at start and after every change.
  useEffect(() => {
    let alive = true;
    void syncGlobals(list).then((f) => {
      if (!alive) return;
      failures = f;
      emit();
    });
    return () => {
      alive = false;
    };
  }, [list]);
  useEffect(() => window.kaonaElectron?.appShortcuts?.onFire((id) => runAction(id)), []);

  // Right click.
  useEffect(() => {
    const onContext = (e: MouseEvent) => {
      if (editingRef.current) return;
      const target = targetAt(e.target);
      if (!target) {
        setMenu(null);
        return;
      }
      e.preventDefault();
      setMenu({ x: Math.min(e.clientX, window.innerWidth - 230), y: Math.min(e.clientY, window.innerHeight - 56), target });
    };
    const close = () => setMenu(null);
    document.addEventListener("contextmenu", onContext, true);
    window.addEventListener("blur", close);
    window.addEventListener("resize", close);
    document.addEventListener("scroll", close, true);
    return () => {
      document.removeEventListener("contextmenu", onContext, true);
      window.removeEventListener("blur", close);
      window.removeEventListener("resize", close);
      document.removeEventListener("scroll", close, true);
    };
  }, []);
  useEffect(() => {
    if (!menu) return;
    const onDown = (e: Event) => {
      if (!(e.target instanceof Element) || !e.target.closest(".kas-menu")) setMenu(null);
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setMenu(null);
    };
    document.addEventListener("pointerdown", onDown, true);
    document.addEventListener("keydown", onKey, true);
    return () => {
      document.removeEventListener("pointerdown", onDown, true);
      document.removeEventListener("keydown", onKey, true);
    };
  }, [menu]);

  // In-app shortcuts.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (editingRef.current || e.repeat) return;
      const parts = recordShortcutParts(e, { os: CURRENT_OS, azerty });
      if (!parts || parts.length === 0) return;
      const combo = canonicalCombo(parts.join("+"));
      const hit = listRef.current.find((s) => s.combo === combo);
      if (!hit) return;
      const typing = e.target instanceof Element && e.target.closest("input, textarea, select, [contenteditable='true']");
      if (typing && !(e.ctrlKey || e.altKey || e.metaKey)) return;
      e.preventDefault();
      e.stopPropagation();
      runAction(hit.id);
    };
    document.addEventListener("keydown", onKey, true);
    return () => document.removeEventListener("keydown", onKey, true);
  }, [azerty]);

  return (
    <>
      {menu && (
        <div className="kas-menu" role="menu" style={{ left: menu.x, top: menu.y }}>
          <button
            type="button"
            role="menuitem"
            className="kas-menu__item"
            onClick={() => {
              setEditing(menu.target);
              setMenu(null);
            }}
          >
            {list.some((s) => s.id === menu.target.id) ? t("as.menu.edit") : t("as.menu.add")}
          </button>
        </div>
      )}
      {editing && <RecorderDialog target={editing} builtin={builtin} azerty={azerty} onClose={() => setEditing(null)} />}
    </>
  );
};

// ── Recorder ──

const PROBLEM_KEYS: Record<string, TranslationKey> = {
  empty: "as.p.empty",
  noKey: "as.p.noKey",
  needModifier: "as.p.needModifier",
  altGraph: "as.p.altGraph",
  optionLetter: "as.p.optionLetter",
  superKey: "as.p.superKey",
  reserved: "as.p.reserved",
};

const RecorderDialog: React.FC<{ target: Target; builtin: ComboOwner[]; azerty: boolean; onClose: () => void }> = ({
  target,
  builtin,
  azerty,
  onClose,
}) => {
  const { t } = useI18n();
  const existing = current.find((s) => s.id === target.id);
  const [combo, setCombo] = useState(existing?.combo || "");
  const [live, setLive] = useState<string[]>([]);
  const [global, setGlobal] = useState(existing?.global === true);
  const [systemError, setSystemError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const boxRef = useRef<HTMLDivElement | null>(null);
  useEffect(() => boxRef.current?.focus(), []);

  const canGlobal = Boolean(window.kaonaElectron?.appShortcuts);
  const effectiveGlobal = global && canGlobal;

  const message = useMemo(() => {
    if (!combo) return null;
    const problem = comboProblem(combo, CURRENT_OS, { global: effectiveGlobal });
    if (problem) return { error: true, text: t(PROBLEM_KEYS[problem]) };
    const owners: ComboOwner[] = [...current.map((s) => ({ id: s.id, label: s.label, combo: s.combo })), ...builtin];
    const owner = ownerOf(combo, owners, target.id);
    if (owner) return { error: true, text: t("as.used", { name: owner.label }) };
    if (effectiveGlobal) {
      const app = otherAppUsing(combo, CURRENT_OS);
      if (app) return { error: true, text: t("as.otherApp", { app }) };
    }
    return null;
  }, [combo, effectiveGlobal, builtin, target.id, t]);

  const save = useCallback(async () => {
    if (!combo || message?.error) return;
    setBusy(true);
    setSystemError(null);
    const entry: AppShortcut = { id: target.id, label: target.label, combo, global: effectiveGlobal };
    const next = [...current.filter((s) => s.id !== target.id), entry];
    if (effectiveGlobal) {
      const fails = await syncGlobals(next);
      if (fails[target.id]) {
        // The system refused it: put the previous registrations back and say why.
        failures = await syncGlobals(current);
        emit();
        setSystemError(t(fails[target.id] === "unsupported" ? "as.unsupported" : "as.taken"));
        setBusy(false);
        return;
      }
    }
    setList(next);
    setBusy(false);
    onClose();
  }, [combo, message, target, effectiveGlobal, onClose, t]);

  return (
    <div className="kas-scrim" onMouseDown={onClose}>
      <div
        ref={boxRef}
        tabIndex={0}
        role="dialog"
        aria-modal="true"
        aria-label={t("as.title", { label: target.label })}
        className="kas-dialog"
        onMouseDown={(e) => e.stopPropagation()}
        onKeyDown={(e) => {
          e.stopPropagation();
          if (e.key === "Escape" && !e.ctrlKey && !e.altKey && !e.shiftKey && !e.metaKey) {
            onClose();
            return;
          }
          if (e.target instanceof HTMLElement && e.target.closest("button, input")) return;
          e.preventDefault();
          const parts = recordShortcutParts(e, { os: CURRENT_OS, azerty });
          if (parts === null) return;
          setSystemError(null);
          if (mainKey(parts.join("+"))) {
            setCombo(canonicalCombo(parts.join("+")));
            setLive([]);
          } else {
            setLive(parts);
          }
        }}
        onKeyUp={() => setLive([])}
      >
        <h3 className="kas-dialog__title">{t("as.title", { label: target.label })}</h3>
        <p className="kas-dialog__hint">{t("as.hint")}</p>
        <div className="kas-dialog__keys" aria-live="polite">
          {live.length > 0 ? (
            <ShortcutKeys value={shortcutLabel(live.join("+"))} />
          ) : combo ? (
            <ShortcutKeys value={shortcutLabel(combo)} />
          ) : (
            <span className="kas-dialog__empty">{t("settings.shortcuts.listening")}</span>
          )}
        </div>
        {(message || systemError) && (
          <p className={`kas-dialog__note ${message?.error || systemError ? "is-error" : ""}`}>{systemError || message?.text}</p>
        )}
        {canGlobal && (
          <label className="kas-dialog__check">
            <input type="checkbox" checked={global} onChange={(e) => setGlobal(e.target.checked)} />
            <span>{t("as.global")}</span>
          </label>
        )}
        <p className="kas-dialog__hint kas-dialog__hint--small">{effectiveGlobal ? t("as.globalOn") : t("as.globalOff")}</p>
        <div className="kas-dialog__actions">
          {existing && (
            <button
              type="button"
              className="k-aura k-aura--sm k-aura--ghost"
              onClick={() => {
                setList(current.filter((s) => s.id !== target.id));
                onClose();
              }}
            >
              <span className="k-lab">{t("as.remove")}</span>
            </button>
          )}
          <span className="kas-dialog__spacer" />
          <button type="button" className="k-aura k-aura--sm k-aura--ghost" onClick={onClose}>
            <span className="k-lab">{t("as.cancel")}</span>
          </button>
          <button
            type="button"
            className="k-liquid k-liquid--sm k-liquid--accent"
            disabled={!combo || Boolean(message?.error) || busy}
            onClick={() => void save()}
          >
            <span className="k-lab">{t("as.save")}</span>
          </button>
        </div>
      </div>
    </div>
  );
};

// ── Settings list ──

export const AppShortcutsList: React.FC = () => {
  const { t } = useI18n();
  const { list, failures: fails, remove } = useAppShortcuts();
  return (
    <div className="kas-list">
      <div className="kas-list__head">
        <h4>{t("as.list.title")}</h4>
      </div>
      {list.length === 0 ? (
        <p className="kas-list__empty">{t("as.list.empty")}</p>
      ) : (
        <div className="kas-list__rows">
          {list.map((s) => (
            <div key={s.id} className="kas-list__row">
              <span className="kas-list__label">{s.label}</span>
              <span className="kas-list__scope">{s.global ? t("as.scope.global") : t("as.scope.app")}</span>
              {fails[s.id] && <span className="kas-list__fail">{t(fails[s.id] === "unsupported" ? "as.unsupported" : "as.taken")}</span>}
              <ShortcutKeys value={shortcutLabel(s.combo)} />
              <button type="button" className="k-aura k-aura--sm k-aura--ghost" onClick={() => remove(s.id)}>
                <span className="k-lab">{t("as.reset")}</span>
              </button>
            </div>
          ))}
        </div>
      )}
    </div>
  );
};

// ── Wispr Flow notice (first opening only) ──

const WISPR_SEEN = "kaona:flow:wispr-notice-seen";

export const WisprFlowNotice: React.FC<{ keys: string; onOpenShortcuts: () => void }> = ({ keys, onOpenShortcuts }) => {
  const { t } = useI18n();
  const [show, setShow] = useState(false);
  useEffect(() => {
    let seen = false;
    try {
      seen = localStorage.getItem(WISPR_SEEN) === "1";
    } catch {
      /* no storage: the notice may come back */
    }
    const check = window.kaonaElectron?.isWisprFlowRunning;
    if (seen || !check) return;
    let alive = true;
    void check().then((running) => {
      if (alive && running) setShow(true);
    });
    return () => {
      alive = false;
    };
  }, []);
  if (!show) return null;
  const dismiss = () => {
    try {
      localStorage.setItem(WISPR_SEEN, "1");
    } catch {
      /* ignore */
    }
    setShow(false);
  };
  return (
    <div className="kas-scrim" onMouseDown={dismiss}>
      <div role="dialog" aria-modal="true" className="kas-dialog" onMouseDown={(e) => e.stopPropagation()}>
        <h3 className="kas-dialog__title">{t("wisprRun.title")}</h3>
        <p className="kas-dialog__hint">{t("wisprRun.body", { keys })}</p>
        <div className="kas-dialog__actions">
          <span className="kas-dialog__spacer" />
          <button
            type="button"
            className="k-aura k-aura--sm k-aura--ghost"
            onClick={() => {
              dismiss();
              onOpenShortcuts();
            }}
          >
            <span className="k-lab">{t("wisprRun.settings")}</span>
          </button>
          <button type="button" className="k-liquid k-liquid--sm k-liquid--accent" onClick={dismiss}>
            <span className="k-lab">{t("wisprRun.ok")}</span>
          </button>
        </div>
      </div>
    </div>
  );
};
