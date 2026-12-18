// Small behaviours of the interface kit: the slider fill and the fade of a scrolling selector.

function setFill(input: HTMLInputElement): void {
  const min = Number(input.min || 0);
  const max = Number(input.max || 100);
  const pct = max > min ? ((Number(input.value) - min) / (max - min)) * 100 : 0;
  input.style.setProperty("--fill", `${Math.max(0, Math.min(100, pct))}%`);
}

// A selector row never scrolls to be read: when it is wider than its container its buttons first lose
// their icons and tighten (data-compact), then the row wraps and the active choice is marked on its own
// button (data-wrap). The fade of a scrolling row only remains as a last guard (data-ov).
function fitSegmented(seg: HTMLElement): void {
  seg.removeAttribute("data-compact");
  seg.removeAttribute("data-wrap");
  const over = () => seg.scrollWidth - seg.clientWidth > 1;
  if (over()) {
    seg.setAttribute("data-compact", "");
    if (over()) seg.setAttribute("data-wrap", "");
  }
  markOverflow(seg);
}

function markOverflow(seg: HTMLElement): void {
  const max = seg.scrollWidth - seg.clientWidth;
  const v = max > 1 ? (seg.scrollLeft > 1 ? "l" : "") + (seg.scrollLeft < max - 1 ? "r" : "") : "";
  if (v) seg.setAttribute("data-ov", v);
  else seg.removeAttribute("data-ov");
}

export function initLocalUi(): void {
  const fitAll = (target: Element) => {
    if (target.classList.contains("k-seg")) fitSegmented(target as HTMLElement);
    else target.querySelectorAll<HTMLElement>(":scope > .k-seg").forEach(fitSegmented);
  };
  const ro = new ResizeObserver((entries) => entries.forEach((e) => fitAll(e.target)));
  const adopt = () => {
    document.querySelectorAll<HTMLElement>(".k-seg:not([data-k-ov])").forEach((seg) => {
      seg.setAttribute("data-k-ov", "");
      seg.addEventListener("scroll", () => markOverflow(seg), { passive: true });
      ro.observe(seg);
      if (seg.parentElement) ro.observe(seg.parentElement);
      fitSegmented(seg);
    });
    document.querySelectorAll<HTMLInputElement>('input[type="range"]').forEach(setFill);
  };
  document.addEventListener("input", (e) => {
    if (e.target instanceof HTMLInputElement && e.target.type === "range") setFill(e.target);
  });
  new MutationObserver(adopt).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ["value", "min", "max"] });
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", adopt);
  else adopt();
}
