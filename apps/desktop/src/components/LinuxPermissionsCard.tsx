import React, { useEffect, useState } from "react";
import { Check, Copy, ShieldAlert, ShieldCheck, Terminal } from "lucide-react";
import { ENGINE_HTTP, engineHeaders } from "../api";
import { KaonaCheck } from "./KaonaCheck";
import { useI18n } from "../i18n/I18nContext";

type LinuxEnvInfo = {
  platform: string;
  session_type: "wayland" | "x11";
  desktop: string;
  hotkey_backend?: string;
  hotkeys_ok: boolean;
  evdev_input_access: boolean;
  in_input_group?: boolean;
  portal_shortcuts?: { state: string; detail?: string; bound?: string[] };
  clipboard_ok: boolean;
  paste_ok: boolean;
  system_audio_loopback: boolean;
  ocr_available: boolean;
  /** "file" when no Secret Service holds the vault key (engine/storage/db.py). */
  vault_key_storage?: "keyring" | "file" | "unknown";
  setup_commands?: {
    apt?: string;
    leave_input_group?: string;
  };
};

type Props = {
  bgCard: string;
  bgSubtle: string;
  textPrimary: string;
  textSecondary: string;
  btnSecondary: string;
};

export default function LinuxPermissionsCard(p: Props) {
  const { lang } = useI18n();
  const isFr = lang === "fr";
  const [info, setInfo] = useState<LinuxEnvInfo | null>(null);
  const [copiedKey, setCopiedKey] = useState<string | null>(null);

  const refresh = () =>
    fetch(`${ENGINE_HTTP}/api/linux/permissions`, { headers: engineHeaders() })
      .then((r) => (r.ok ? r.json() : null))
      .then((d) => d && setInfo(d))
      .catch(() => {});

  useEffect(() => {
    refresh();
    const t = window.setInterval(refresh, 5000);
    return () => window.clearInterval(t);
  }, []);

  if (!info) return null;

  const copyCmd = async (key: string, cmd: string) => {
    try {
      await navigator.clipboard.writeText(cmd);
      setCopiedKey(key);
      window.setTimeout(() => setCopiedKey(null), 2000);
    } catch {}
  };

  const allCriticalOk = info.hotkeys_ok && info.clipboard_ok && info.paste_ok;
  // Plus jamais de commande qui ouvre /dev/input ; seulement celle qui retire le compte du groupe.
  const inputCmd = info.setup_commands?.leave_input_group || "";
  const aptCmd = info.setup_commands?.apt || "";

  const portalState = info.portal_shortcuts?.state || "not_tried";
  const hotkeyDetail = (() => {
    if (info.hotkey_backend === "portal") {
      return isFr
        ? "Portail du bureau : les touches se règlent dans les paramètres du système"
        : "Desktop portal: keys are set in your system settings";
    }
    if (info.session_type === "wayland" && portalState === "binding") {
      return isFr
        ? "Valide les raccourcis dans la fenêtre ouverte par le bureau"
        : "Confirm the shortcuts in the window opened by your desktop";
    }
    if (info.session_type === "wayland" && portalState === "refused") {
      return isFr
        ? "Raccourcis refusés dans la fenêtre du bureau : relance Kaona Flow pour réessayer"
        : "Shortcuts were declined in the desktop window: restart Kaona Flow to try again";
    }
    if (info.evdev_input_access) return `evdev (/dev/input)`;
    if (info.session_type === "x11") return `X11 (${info.hotkey_backend || "pynput"})`;
    if (portalState === "unavailable") {
      return isFr
        ? "Ton bureau ne propose pas le portail de raccourcis globaux (GNOME 48+ / Ubuntu 25.04+, KDE Plasma 6)"
        : "Your desktop has no global shortcuts portal (GNOME 48+ / Ubuntu 25.04+, KDE Plasma 6)";
    }
    return isFr
      ? "Indisponibles pour l'instant sous Wayland"
      : "Not available on Wayland right now";
  })();

  const rows = [
    {
      ok: info.hotkeys_ok,
      label: isFr ? "Raccourcis globaux (Push-to-Talk)" : "Global Shortcuts (Push-to-Talk)",
      detail: hotkeyDetail,
    },
    {
      ok: info.clipboard_ok && info.paste_ok,
      label: isFr ? "Presse-papiers & Injection au curseur" : "Clipboard & Cursor Paste",
      detail:
        info.session_type === "wayland"
          ? "wl-clipboard + wtype / ydotool"
          : "xclip / xsel + xdotool",
    },
    {
      ok: info.system_audio_loopback,
      label: isFr ? "Capture Audio Système (Mode Conférence)" : "System Audio Loopback (Conference Mode)",
      detail: info.system_audio_loopback ? "PipeWire / PulseAudio Monitor (parec)" : "pulseaudio-utils (parec)",
    },
    {
      ok: info.ocr_available,
      label: isFr ? "OCR Vision Locale" : "Local Vision OCR",
      detail: info.ocr_available ? "tesseract-ocr" : isFr ? "Optionnel (tesseract-ocr)" : "Optional (tesseract-ocr)",
    },
  ];

  return (
    <div className={`p-5 rounded-2xl border space-y-3 ${p.bgCard}`}>
      <div className="flex items-center justify-between gap-2 flex-wrap">
        <div className="flex items-center gap-2">
          {allCriticalOk ? (
            <ShieldCheck className="w-5 h-5 text-[#68bdb0]" />
          ) : (
            <ShieldAlert className="w-5 h-5 text-amber-300" />
          )}
          <h3 className={`text-sm font-semibold ${p.textPrimary}`}>
            {isFr ? "Intégration Ubuntu / Linux" : "Ubuntu / Linux System Integration"}
          </h3>
        </div>
        <span className={`px-2.5 py-0.5 rounded-full text-[10px] font-mono border ${p.bgSubtle} ${p.textSecondary}`}>
          {info.session_type.toUpperCase()} • {info.desktop || "Linux"}
        </span>
      </div>

      <div className="space-y-1.5">
        {rows.map((r, idx) => (
          <div key={idx} className={`text-xs flex items-center justify-between gap-2 ${p.textSecondary}`}>
            <div>
              <span className={r.ok ? "text-[#68bdb0] font-bold" : "text-amber-300 font-bold"}>
                {r.ok ? <KaonaCheck className="w-3.5 h-3.5 text-emerald-400" draw={false} /> : "×"}
              </span>{" "}
              <strong className={p.textPrimary}>{r.label}</strong> — {r.detail}
            </div>
          </div>
        ))}
      </div>

      {info.vault_key_storage === "file" && (
        <p className="text-[11px] text-amber-300">
          {isFr
            ? "Aucun trousseau (Secret Service) : la clé de ton coffre est un fichier à côté de lui. Tes clés API sont protégées des autres comptes, pas d'un programme lancé par le tien. Installe gnome-keyring ou KWallet pour les mettre au trousseau."
            : "No keyring (Secret Service): your vault key is a file next to the vault. Your API keys are safe from other accounts, not from a program run by yours. Install gnome-keyring or KWallet to keep them in a keyring."}
        </p>
      )}

      {(inputCmd || aptCmd) && (
        <div className="space-y-2 pt-1">
          {inputCmd && (
            <p className="text-[11px] text-amber-300">
              {isFr
                ? "Ton compte est dans le groupe « input » : tout programme que tu lances peut lire tes frappes, mots de passe compris. Retire-le, puis reconnecte-toi :"
                : "Your account is in the “input” group: any program you run can read your keystrokes, passwords included. Remove it, then log in again:"}
            </p>
          )}
          {inputCmd && (
            <div className={`p-2.5 rounded-xl border flex items-center justify-between gap-2 ${p.bgSubtle}`}>
              <div className="flex items-center gap-2 min-w-0">
                <Terminal className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />
                <code className={`text-[11px] font-mono truncate ${p.textPrimary}`}>{inputCmd}</code>
              </div>
              <button
                type="button"
                onClick={() => copyCmd("input", inputCmd)}
                className={`px-2.5 py-1 rounded-lg text-[11px] flex items-center gap-1 cursor-pointer shrink-0 ${p.btnSecondary}`}
              >
                {copiedKey === "input" ? <Check className="w-3 h-3 text-[#68bdb0]" /> : <Copy className="w-3 h-3" />}
                <span>{copiedKey === "input" ? (isFr ? "Copié" : "Copied") : isFr ? "Copier" : "Copy"}</span>
              </button>
            </div>
          )}
          {aptCmd && (
            <div className={`p-2.5 rounded-xl border flex items-center justify-between gap-2 ${p.bgSubtle}`}>
              <div className="flex items-center gap-2 min-w-0">
                <Terminal className="w-3.5 h-3.5 text-[#68bdb0] shrink-0" />
                <code className={`text-[11px] font-mono truncate ${p.textPrimary}`}>{aptCmd}</code>
              </div>
              <button
                type="button"
                onClick={() => copyCmd("apt", aptCmd)}
                className={`px-2.5 py-1 rounded-lg text-[11px] flex items-center gap-1 cursor-pointer shrink-0 ${p.btnSecondary}`}
              >
                {copiedKey === "apt" ? <Check className="w-3 h-3 text-[#68bdb0]" /> : <Copy className="w-3 h-3" />}
                <span>{copiedKey === "apt" ? (isFr ? "Copié" : "Copied") : isFr ? "Copier" : "Copy"}</span>
              </button>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
