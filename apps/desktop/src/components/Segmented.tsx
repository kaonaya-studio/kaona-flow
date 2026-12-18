import React from "react";

export type SegmentedOption<T extends string> = {
  id: T;
  label: React.ReactNode;
  icon?: React.ReactNode;
  /** Tooltip with the longer explanation, when the label is short. */
  title?: string;
};

/**
 * Glass-bubble selector for two to four exclusive choices (styles in aura-g.css). The bubble is
 * placed and moved by aura-g.js from aria-checked, so the only state here is the selected option.
 */
export function Segmented<T extends string>({
  value,
  options,
  onChange,
  ariaLabel,
  className,
}: {
  value: T;
  options: SegmentedOption<T>[];
  onChange: (id: T) => void;
  ariaLabel?: string;
  className?: string;
}) {
  return (
    <div className={`k-seg ${className || ""}`.trim()} role="radiogroup" aria-label={ariaLabel}>
      <span className="k-seg__th" aria-hidden="true" />
      {options.map((o) => (
        <button
          key={o.id}
          type="button"
          role="radio"
          title={o.title}
          aria-checked={o.id === value}
          onClick={() => onChange(o.id)}
        >
          {o.icon}
          <span className="k-lab">{o.label}</span>
        </button>
      ))}
    </div>
  );
}
