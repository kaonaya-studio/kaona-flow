import React, { useEffect, useRef } from "react";
import { getKaonaMotion } from "../kaonaKit";

interface KaonaCheckProps {
  draw?: boolean;
  className?: string;
}

/**
 * Renders the official Kaona Kit 1.0.0 animated SVG checkmark (`KaonaMotion.check()`).
 * Never uses the U+2713 character.
 */
export const KaonaCheck: React.FC<KaonaCheckProps> = ({ draw = true, className = "" }) => {
  const hostRef = useRef<HTMLSpanElement | null>(null);

  useEffect(() => {
    const host = hostRef.current;
    if (!host) return;
    const motion = getKaonaMotion();
    if (motion && typeof motion.check === "function") {
      host.replaceChildren(motion.check({ draw }));
    } else {
      const ns = "http://www.w3.org/2000/svg";
      const svg = document.createElementNS(ns, "svg");
      svg.setAttribute("viewBox", "0 0 24 24");
      svg.setAttribute("width", "1em");
      svg.setAttribute("height", "1em");
      svg.setAttribute("fill", "none");
      svg.setAttribute("stroke", "currentColor");
      svg.setAttribute("stroke-width", "2.4");
      svg.setAttribute("stroke-linecap", "round");
      svg.setAttribute("stroke-linejoin", "round");
      svg.setAttribute("aria-hidden", "true");
      const path = document.createElementNS(ns, "path");
      path.setAttribute("d", "M5.5 12.5 L9.7 16.7 L18.5 7.3");
      svg.appendChild(path);
      host.replaceChildren(svg);
    }
  }, [draw]);

  return (
    <span
      ref={hostRef}
      className={`inline-flex items-center justify-center align-middle leading-none shrink-0 ${className}`}
      aria-hidden="true"
    />
  );
};

export default KaonaCheck;
