import React from "react";
import type { SupportedLang } from "../i18n/languages";

/**
 * Flags drawn as SVG: the flag emoji shows as two letters on Windows, so none is used.
 * One 24 x 16 drawing per interface language (the flag of the country most associated with it).
 */

function star(cx: number, cy: number, r: number, rot = -90): string {
  const pts: string[] = [];
  for (let i = 0; i < 10; i++) {
    const rad = ((rot + i * 36) * Math.PI) / 180;
    const rr = i % 2 === 0 ? r : r * 0.382;
    pts.push(`${(cx + rr * Math.cos(rad)).toFixed(2)},${(cy + rr * Math.sin(rad)).toFixed(2)}`);
  }
  return pts.join(" ");
}

const DRAWINGS: Record<SupportedLang, React.ReactNode> = {
  en: (
    <>
      <rect width="24" height="16" fill="#012169" />
      <path d="M0 0L24 16M24 0L0 16" stroke="#fff" strokeWidth="3.2" />
      <path d="M0 0L24 16M24 0L0 16" stroke="#C8102E" strokeWidth="1.2" />
      <path d="M12 0V16M0 8H24" stroke="#fff" strokeWidth="5.2" />
      <path d="M12 0V16M0 8H24" stroke="#C8102E" strokeWidth="3" />
    </>
  ),
  fr: (
    <>
      <rect width="8" height="16" fill="#0055A4" />
      <rect x="8" width="8" height="16" fill="#fff" />
      <rect x="16" width="8" height="16" fill="#EF4135" />
    </>
  ),
  es: (
    <>
      <rect width="24" height="16" fill="#AA151B" />
      <rect y="4" width="24" height="8" fill="#F1BF00" />
    </>
  ),
  de: (
    <>
      <rect width="24" height="5.34" fill="#000" />
      <rect y="5.33" width="24" height="5.34" fill="#DD0000" />
      <rect y="10.66" width="24" height="5.34" fill="#FFCE00" />
    </>
  ),
  it: (
    <>
      <rect width="8" height="16" fill="#009246" />
      <rect x="8" width="8" height="16" fill="#fff" />
      <rect x="16" width="8" height="16" fill="#CE2B37" />
    </>
  ),
  pt: (
    <>
      <rect width="24" height="16" fill="#FF0000" />
      <rect width="9.6" height="16" fill="#006600" />
      <circle cx="9.6" cy="8" r="3.2" fill="#FFCC00" />
      <circle cx="9.6" cy="8" r="1.7" fill="#fff" stroke="#FF0000" strokeWidth="0.6" />
    </>
  ),
  nl: (
    <>
      <rect width="24" height="5.34" fill="#AE1C28" />
      <rect y="5.33" width="24" height="5.34" fill="#fff" />
      <rect y="10.66" width="24" height="5.34" fill="#21468B" />
    </>
  ),
  pl: (
    <>
      <rect width="24" height="8" fill="#fff" />
      <rect y="8" width="24" height="8" fill="#DC143C" />
    </>
  ),
  tr: (
    <>
      <rect width="24" height="16" fill="#E30A17" />
      <circle cx="9" cy="8" r="4.4" fill="#fff" />
      <circle cx="10.3" cy="8" r="3.5" fill="#E30A17" />
      <polygon points={star(13.6, 8, 2.1, -90)} fill="#fff" />
    </>
  ),
  ru: (
    <>
      <rect width="24" height="5.34" fill="#fff" />
      <rect y="5.33" width="24" height="5.34" fill="#0039A6" />
      <rect y="10.66" width="24" height="5.34" fill="#D52B1E" />
    </>
  ),
  ar: (
    <>
      <rect width="24" height="16" fill="#006C35" />
      <path d="M6 5.2h12M7.5 6.9h9" stroke="#fff" strokeWidth="1.3" strokeLinecap="round" />
      <path d="M6.5 11.2h11" stroke="#fff" strokeWidth="1.1" strokeLinecap="round" />
    </>
  ),
  sv: (
    <>
      <rect width="24" height="16" fill="#006AA7" />
      <rect x="7" width="3.4" height="16" fill="#FECC02" />
      <rect y="6.3" width="24" height="3.4" fill="#FECC02" />
    </>
  ),
  ja: (
    <>
      <rect width="24" height="16" fill="#fff" />
      <circle cx="12" cy="8" r="4.6" fill="#BC002D" />
    </>
  ),
  ko: (
    <>
      <rect width="24" height="16" fill="#fff" />
      <path d="M8.4 8a3.6 3.6 0 0 1 7.2 0z" fill="#CD2E3A" />
      <path d="M8.4 8a3.6 3.6 0 0 0 7.2 0z" fill="#0047A0" />
      <circle cx="10.2" cy="8" r="1.8" fill="#CD2E3A" />
      <circle cx="13.8" cy="8" r="1.8" fill="#0047A0" />
      <g stroke="#000" strokeWidth="0.9">
        <path d="M3.4 3.4l1.8 1.2M2.8 4.4l1.8 1.2M4 2.4l1.8 1.2" />
        <path d="M20.6 12.6l-1.8-1.2M21.2 11.6l-1.8-1.2M20 13.6l-1.8-1.2" />
        <path d="M20.6 3.4l-1.8 1.2M21.2 4.4l-1.8 1.2M20 2.4l-1.8 1.2" />
        <path d="M3.4 12.6l1.8-1.2M2.8 11.6l1.8-1.2M4 13.6l1.8-1.2" />
      </g>
    </>
  ),
  zh: (
    <>
      <rect width="24" height="16" fill="#DE2910" />
      <polygon points={star(4.4, 4.4, 2.6)} fill="#FFDE00" />
      <polygon points={star(8.6, 1.9, 0.9, -70)} fill="#FFDE00" />
      <polygon points={star(10.1, 3.7, 0.9, -40)} fill="#FFDE00" />
      <polygon points={star(10.1, 6.1, 0.9, -10)} fill="#FFDE00" />
      <polygon points={star(8.6, 7.9, 0.9, -80)} fill="#FFDE00" />
    </>
  ),
};

interface LanguageFlagProps {
  code: SupportedLang;
  className?: string;
}

export const LanguageFlag: React.FC<LanguageFlagProps> = ({ code, className }) => (
  <svg
    viewBox="0 0 24 16"
    className={className}
    aria-hidden="true"
    focusable="false"
    preserveAspectRatio="xMidYMid slice"
  >
    {DRAWINGS[code]}
  </svg>
);

export default LanguageFlag;
