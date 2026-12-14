import React, { useEffect, useMemo, useRef } from "react";
import { getKaonaMotion } from "../kaonaKit";

/**
 * Kaona Kit 1.1.0: the frosted-glass menu `KaonaMotion.select` in place of
 * an opaque native <select>. Same use as <select>: `value`, `onChange={(e) => … e.target.value}`
 * and <option> / <optgroup> children, so a <select> becomes <KaonaSelect> with nothing else to
 * change. The menu follows html[data-theme], has full keyboard navigation and the kit's
 * hover/click sounds, and never shows the U+2713 character (drawn check).
 */

export interface KaonaSelectChange {
  target: { value: string };
  currentTarget: { value: string };
}

interface KaonaSelectProps {
  value?: string | number;
  defaultValue?: string | number;
  onChange?: (e: KaonaSelectChange) => void;
  children?: React.ReactNode;
  /** Only layout classes (width, flex, margins) are kept: the glass button has its own look. */
  className?: string;
  style?: React.CSSProperties;
  disabled?: boolean;
  title?: string;
  id?: string;
  "aria-label"?: string;
  align?: "left" | "right";
}

interface KitOption {
  value: string;
  label: string;
  sub?: string;
  disabled?: boolean;
}

interface KitSelect {
  el: HTMLElement;
  setValue: (v: string) => void;
  setOptions: (opts: KitOption[], value?: string) => void;
  destroy: () => void;
}

const LAYOUT_CLASS = /^(?:[a-z]+:)?(?:w-|min-w-|max-w-|flex-|grow|shrink|basis-|self-|col-|row-|m[trblxy]?-|-m[trblxy]?-|order-|hidden$|block$|inline-block$)/;

function textOf(node: React.ReactNode): string {
  if (node == null || typeof node === "boolean") return "";
  if (typeof node === "string" || typeof node === "number") return String(node);
  if (Array.isArray(node)) return node.map(textOf).join("");
  if (React.isValidElement(node)) return textOf((node.props as { children?: React.ReactNode }).children);
  return "";
}

function readOptions(children: React.ReactNode, group = ""): KitOption[] {
  const out: KitOption[] = [];
  React.Children.forEach(children, (child) => {
    if (!React.isValidElement(child)) return;
    const props = child.props as { value?: unknown; children?: React.ReactNode; disabled?: boolean; label?: string };
    if (child.type === "option") {
      const label = textOf(props.children).trim();
      out.push({
        value: props.value === undefined ? label : String(props.value),
        label,
        sub: group || undefined,
        disabled: Boolean(props.disabled),
      });
    } else if (child.type === "optgroup") {
      out.push(...readOptions(props.children, String(props.label || "")));
    } else if (child.type === React.Fragment) {
      out.push(...readOptions(props.children, group));
    }
  });
  return out;
}

export function KaonaSelect(props: KaonaSelectProps) {
  const { value, defaultValue, onChange, children, className, style, disabled, title, id, align } = props;
  const label = props["aria-label"] || title || "";
  const hostRef = useRef<HTMLSpanElement | null>(null);
  const instRef = useRef<KitSelect | null>(null);
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;

  const options = useMemo(() => readOptions(children), [children]);
  const optionsKey = JSON.stringify(options);
  const current = value !== undefined ? String(value) : defaultValue !== undefined ? String(defaultValue) : undefined;
  const layout = (className || "").split(/\s+/).filter((c) => LAYOUT_CLASS.test(c)).join(" ");

  useEffect(() => {
    const motion = getKaonaMotion() as unknown as { select?: { create: (o: object) => KitSelect } } | undefined;
    const host = hostRef.current;
    if (!motion?.select || !host) return;
    const inst = motion.select.create({
      options,
      value: current,
      label,
      align: align === "right" ? "right" : undefined,
      disabled,
      className: "kaona-select",
      onChange: (v: string) => {
        const ev = { target: { value: v }, currentTarget: { value: v } };
        onChangeRef.current?.(ev);
      },
    });
    host.appendChild(inst.el);
    instRef.current = inst;
    return () => {
      inst.destroy();
      instRef.current = null;
    };
    // Re-created only when its fixed settings change; options and value are synced below.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [label, align, disabled]);

  useEffect(() => {
    instRef.current?.setOptions(options, current);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [optionsKey, current]);

  return (
    <span
      ref={hostRef}
      id={id}
      title={title}
      className={`kaona-select-host ${layout}`.trim()}
      style={{ display: "inline-block", ...style }}
    />
  );
}

export default KaonaSelect;
