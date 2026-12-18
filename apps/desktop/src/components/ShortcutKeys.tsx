import React from "react";

const MAC_SYMBOLS = /([⌘⌥⌃⇧])/;

/** A shortcut shown as one small key per part ("Ctrl", "Shift", "S"). */
export const ShortcutKeys: React.FC<{ value: string; className?: string; none?: string }> = ({ value, className, none }) => {
  if (!value.trim() && none) return <span className="k-keys-none">{none}</span>;
  const french = typeof document !== "undefined" && document.documentElement.lang.toLowerCase().startsWith("fr");
  const parts = (value.includes("+") ? value.split(/\s*\+\s*/) : value.split(MAC_SYMBOLS))
    .map((p) => p.trim())
    .filter(Boolean);
  return (
    <kbd className={`k-keys ${className || ""}`.trim()}>
      {parts.map((part, i) => (
        <span key={i} className="k-key">
          {french && part === "Shift" ? "Maj" : part}
        </span>
      ))}
    </kbd>
  );
};

export default ShortcutKeys;
