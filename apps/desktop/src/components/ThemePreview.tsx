import React from "react";

/** The colours a theme gives to the window: enough to draw a small copy of the interface. */
export interface ThemePreviewColors {
  bg: string;
  side: string;
  card: string;
  line: string;
  fg: string;
  accent: string;
}

/**
 * A small mock-up of the interface in the colours of a theme: window, sidebar with its items,
 * a title, two cards and an accent button. Purely decorative (the theme name sits next to it).
 */
export const ThemePreview: React.FC<{ colors: ThemePreviewColors; className?: string }> = ({ colors, className }) => {
  const { bg, side, card, line, fg, accent } = colors;
  return (
    <svg
      viewBox="0 0 64 42"
      className={className}
      aria-hidden="true"
      focusable="false"
      role="presentation"
    >
      <rect x="0.5" y="0.5" width="63" height="41" rx="5" fill={bg} stroke={line} />
      <rect x="3" y="3" width="15" height="36" rx="3" fill={side} />
      <circle cx="7" cy="8" r="1.6" fill={accent} />
      <rect x="10" y="7" width="6" height="2" rx="1" fill={fg} opacity="0.7" />
      <rect x="5" y="14" width="11" height="3.4" rx="1.7" fill={accent} opacity="0.35" />
      <rect x="5" y="20" width="9" height="2" rx="1" fill={fg} opacity="0.35" />
      <rect x="5" y="25" width="10" height="2" rx="1" fill={fg} opacity="0.35" />
      <rect x="5" y="30" width="8" height="2" rx="1" fill={fg} opacity="0.35" />
      <rect x="21" y="6" width="22" height="3" rx="1.5" fill={fg} opacity="0.85" />
      <rect x="21" y="12" width="38" height="2" rx="1" fill={fg} opacity="0.35" />
      <rect x="21" y="18" width="17" height="15" rx="3" fill={card} stroke={line} strokeWidth="0.6" />
      <rect x="42" y="18" width="17" height="15" rx="3" fill={card} stroke={line} strokeWidth="0.6" />
      <rect x="24" y="22" width="11" height="2" rx="1" fill={fg} opacity="0.6" />
      <rect x="24" y="26" width="8" height="2" rx="1" fill={fg} opacity="0.3" />
      <rect x="45" y="22" width="11" height="2" rx="1" fill={fg} opacity="0.6" />
      <rect x="45" y="26" width="8" height="2" rx="1" fill={fg} opacity="0.3" />
      <rect x="47" y="35" width="12" height="4" rx="2" fill={accent} />
    </svg>
  );
};

export default ThemePreview;
