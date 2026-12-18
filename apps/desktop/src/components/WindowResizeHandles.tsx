import React from "react";

// The Windows window is transparent (rounded by the page), so Windows draws no resize frame:
// these invisible strips along the edges and corners do the job.
const EDGES = ["n", "s", "e", "w", "ne", "nw", "se", "sw"];

export const WindowResizeHandles: React.FC = () => {
  const begin = (edge: string) => (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.button !== 0) return;
    e.preventDefault();
    const target = e.currentTarget;
    target.setPointerCapture?.(e.pointerId);
    window.kaonaElectron?.resizeDashboardBegin?.(edge, e.screenX, e.screenY);
    const onMove = (ev: PointerEvent) => window.kaonaElectron?.resizeDashboardMove?.(ev.screenX, ev.screenY);
    const onUp = () => {
      target.removeEventListener("pointermove", onMove);
      target.removeEventListener("pointerup", onUp);
      target.removeEventListener("pointercancel", onUp);
      window.kaonaElectron?.resizeDashboardEnd?.();
    };
    target.addEventListener("pointermove", onMove);
    target.addEventListener("pointerup", onUp);
    target.addEventListener("pointercancel", onUp);
  };
  return (
    <>
      {EDGES.map((edge) => (
        <div key={edge} className={`k-rz k-rz--${edge} app-no-drag`} onPointerDown={begin(edge)} aria-hidden="true" />
      ))}
    </>
  );
};

export default WindowResizeHandles;
