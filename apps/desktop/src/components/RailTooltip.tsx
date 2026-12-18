import React, { useEffect, useState } from "react";
import { createPortal } from "react-dom";

/**
 * Tooltip of the collapsed sidebar: shows the `data-rail-tip` text of the hovered or focused element
 * inside `root`, beside it, in a layer at the root of the page. Being outside the islands, its blur
 * reaches what it covers and no container can cut it.
 */
export function RailTooltip({ root, enabled }: { root: React.RefObject<HTMLElement | null>; enabled: boolean }) {
  const [tip, setTip] = useState<{ text: string; top: number; start: number } | null>(null);

  useEffect(() => {
    const host = root.current;
    if (!enabled || !host) {
      setTip(null);
      return;
    }
    const show = (target: EventTarget | null) => {
      const el = target instanceof Element ? (target.closest("[data-rail-tip]") as HTMLElement | null) : null;
      if (!el || !host.contains(el)) {
        setTip(null);
        return;
      }
      const r = el.getBoundingClientRect();
      const rtl = document.documentElement.dir === "rtl";
      setTip({
        text: el.dataset.railTip || "",
        top: r.top + r.height / 2,
        start: rtl ? window.innerWidth - r.left + 10 : r.right + 10,
      });
    };
    const onOver = (e: Event) => show(e.target);
    const onFocus = (e: Event) => {
      if ((e.target as HTMLElement | null)?.matches?.(":focus-visible")) show(e.target);
    };
    const hide = () => setTip(null);
    host.addEventListener("pointerover", onOver);
    host.addEventListener("pointerleave", hide);
    host.addEventListener("focusin", onFocus);
    host.addEventListener("focusout", hide);
    host.addEventListener("scroll", hide, true);
    host.addEventListener("click", hide);
    return () => {
      host.removeEventListener("pointerover", onOver);
      host.removeEventListener("pointerleave", hide);
      host.removeEventListener("focusin", onFocus);
      host.removeEventListener("focusout", hide);
      host.removeEventListener("scroll", hide, true);
      host.removeEventListener("click", hide);
    };
  }, [root, enabled]);

  if (!tip || !tip.text) return null;
  const rtl = document.documentElement.dir === "rtl";
  return createPortal(
    <div
      className="k-tip"
      role="tooltip"
      style={{
        top: tip.top,
        transform: "translateY(-50%)",
        ...(rtl ? { right: tip.start } : { left: tip.start }),
      }}
    >
      {tip.text}
    </div>,
    document.body
  );
}

export default RailTooltip;
