import React, { useEffect, useState } from "react";
import { Eye, Mouse } from "lucide-react";
import { InlineIcon } from "./InlineIcon";
import { openEngineSocket } from "../api";
import { useI18n } from "../i18n/I18nContext";

export const VisionOverlay: React.FC = () => {
  const { t } = useI18n();
  const [active, setActive] = useState(false);
  const [locked, setLocked] = useState(false);
  const [dims, setDims] = useState({ width: 540, height: 340 });

  useEffect(() => {
    const off = window.kaonaElectron?.onVisionState?.((data) => {
      if (typeof data?.active === "boolean") setActive(data.active);
      if (typeof data?.locked === "boolean") setLocked(data.locked);
      if (data?.width && data?.height) {
        setDims({ width: data.width, height: data.height });
      }
    });
    return () => {
      if (off) off();
    };
  }, []);

  useEffect(() => {
    let ws: WebSocket | null = null;
    let retryTimer: any = null;

    const connect = () => {
      ws = openEngineSocket();
      ws.onmessage = (ev) => {
        try {
          const msg = JSON.parse(ev.data);
          if (msg.type === "vision_aware_toggled") {
            const isAct = Boolean(msg.active);
            setActive(isAct);
            if (!isAct) setLocked(false);
            window.kaonaElectron?.setVisionActive?.(isAct);
          } else if (
            msg.type === "state_changed" &&
            (msg.state === "idle" || msg.state === "cancelled" || msg.state === "injected")
          ) {
            setActive(false);
            setLocked(false);
            window.kaonaElectron?.setVisionActive?.(false);
          }
        } catch {}
      };
      ws.onclose = () => {
        retryTimer = setTimeout(connect, 1400);
      };
    };

    connect();
    return () => {
      if (retryTimer) clearTimeout(retryTimer);
      if (ws) ws.close();
    };
  }, []);

  const handleWheel = (e: React.WheelEvent<HTMLDivElement>) => {
    e.preventDefault();
    e.stopPropagation();
    // Scroll UP (deltaY < 0) = agrandir la zone ; Scroll DOWN (deltaY > 0) = rétrécir la zone
    const dir = e.deltaY < 0 ? 1 : -1;
    let dw = dir * 48;
    let dh = dir * 34;
    if (e.shiftKey && !e.ctrlKey) {
      dw = dir * 56;
      dh = 0;
    } else if (e.ctrlKey && !e.shiftKey) {
      dw = 0;
      dh = dir * 48;
    }
    window.kaonaElectron?.resizeVisionBy?.(dw, dh);
  };

  const handleClick = (e: React.MouseEvent<HTMLDivElement>) => {
    e.preventDefault();
    e.stopPropagation();
    window.kaonaElectron?.toggleVisionLock?.();
  };

  if (!active) {
    return <div style={{ width: "100vw", height: "100vh", background: "transparent" }} />;
  }

  const accent = locked ? "#f59e0b" : "#38bdf8";

  return (
    <div
      onWheel={handleWheel}
      onClick={handleClick}
      style={{
        width: "100vw",
        height: "100vh",
        boxSizing: "border-box",
        position: "relative",
        border: `2px dashed ${accent}`,
        borderRadius: 12,
        background: locked ? "rgba(245, 158, 11, 0.04)" : "rgba(56, 189, 248, 0.05)",
        boxShadow: `inset 0 0 24px ${locked ? "rgba(245, 158, 11, 0.14)" : "rgba(56, 189, 248, 0.16)"}`,
        cursor: locked ? "default" : "crosshair",
        userSelect: "none",
        overflow: "hidden",
      }}
    >
      {/* Corner Brackets */}
      <div
        style={{
          position: "absolute",
          top: 0,
          left: 0,
          width: 22,
          height: 22,
          borderTop: `4px solid ${accent}`,
          borderLeft: `4px solid ${accent}`,
          borderTopLeftRadius: 10,
        }}
      />
      <div
        style={{
          position: "absolute",
          top: 0,
          right: 0,
          width: 22,
          height: 22,
          borderTop: `4px solid ${accent}`,
          borderRight: `4px solid ${accent}`,
          borderTopRightRadius: 10,
        }}
      />
      <div
        style={{
          position: "absolute",
          bottom: 0,
          left: 0,
          width: 22,
          height: 22,
          borderBottom: `4px solid ${accent}`,
          borderLeft: `4px solid ${accent}`,
          borderBottomLeftRadius: 10,
        }}
      />
      <div
        style={{
          position: "absolute",
          bottom: 0,
          right: 0,
          width: 22,
          height: 22,
          borderBottom: `4px solid ${accent}`,
          borderRight: `4px solid ${accent}`,
          borderBottomRightRadius: 10,
        }}
      />

      {/* Top HUD Badge */}
      <div
        style={{
          position: "absolute",
          top: 8,
          left: "50%",
          transform: "translateX(-50%)",
          background: "rgba(12, 14, 20, 0.92)",
          border: `1px solid ${accent}`,
          borderRadius: 999,
          padding: "4px 12px",
          display: "flex",
          alignItems: "center",
          gap: 8,
          fontSize: 11.5,
          fontWeight: 700,
          color: "#f8fafc",
          whiteSpace: "nowrap",
          boxShadow: "0 4px 14px rgba(0,0,0,0.45)",
        }}
      >
        <span style={{ color: accent }}><InlineIcon icon={Eye} size={12} />VISION-AWARE (Alt+!)</span>
        <span style={{ color: "#94a3b8" }}>•</span>
        <span style={{ fontFamily: "monospace", color: "#fde68a" }}>
          {dims.width} × {dims.height} px
        </span>
        <span
          style={{
            background: locked ? "rgba(245, 158, 11, 0.22)" : "rgba(56, 189, 248, 0.2)",
            color: accent,
            padding: "1px 7px",
            borderRadius: 999,
            fontSize: 10.5,
          }}
        >
          {locked ? t("vision.locked", { shortcut: "Alt+!" }) : t("vision.follow")}
        </span>
      </div>

      {/* Center subtle target */}
      {!locked && (
        <div
          style={{
            position: "absolute",
            top: "50%",
            left: "50%",
            transform: "translate(-50%, -50%)",
            width: 14,
            height: 14,
            borderRadius: "50%",
            border: `1.5px solid ${accent}`,
            opacity: 0.55,
            pointerEvents: "none",
          }}
        />
      )}

      {/* Bottom Helper Bar */}
      <div
        style={{
          position: "absolute",
          bottom: 8,
          left: "50%",
          transform: "translateX(-50%)",
          background: "rgba(12, 14, 20, 0.9)",
          border: "1px solid rgba(148, 163, 184, 0.28)",
          borderRadius: 999,
          padding: "3px 12px",
          fontSize: 10.5,
          color: "#cbd5e1",
          whiteSpace: "nowrap",
          boxShadow: "0 4px 12px rgba(0,0,0,0.4)",
        }}
      >
        <InlineIcon icon={Mouse} size={12} /><b>Molette Haut/Bas</b> : Agrandir/Rétrécir • <b>Shift/Ctrl+Molette</b> : Largeur/Hauteur •{" "}
        <b>Clic</b> : Figer • <b>Fin de dictée</b> = Génère & colle le Prompt Architect
      </div>
    </div>
  );
};
