import React from "react";
import type { LucideIcon } from "lucide-react";

// A lucide icon that sits in a line of text, where the UI used to put an emoji.
// It stays a sibling of the text, so the text node is unchanged for the studio phrase translation (i18n/domPhrases.ts).
export function InlineIcon({
  icon: Icon,
  size = 14,
  className = "",
}: {
  icon: LucideIcon;
  size?: number;
  className?: string;
}) {
  return (
    <Icon
      size={size}
      strokeWidth={1.85}
      aria-hidden="true"
      className={`inline-block shrink-0 ${className}`}
      style={{ verticalAlign: "-0.15em", marginRight: "0.35em" }}
    />
  );
}

// Language code shown where a flag used to be (EN, FR, ES…).
export function LangBadge({ code, className = "" }: { code: string; className?: string }) {
  return (
    <span
      className={`inline-flex items-center justify-center shrink-0 px-1.5 py-0.5 rounded-md border border-current text-[10px] font-semibold tracking-wide leading-none opacity-70 ${className}`}
    >
      {code.toUpperCase()}
    </span>
  );
}
