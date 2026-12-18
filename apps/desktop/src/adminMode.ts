// Administrator options. isAdmin comes from the engine (/api/kaona-id, read from kaona-api's
// /v1/auth/me, false unless kaona-api says true). An administrator can look at the app as a standard
// account sees it: "Aperçu utilisateur standard", kept in localStorage under kaona:previewNonAdmin.
// Only what is technical (server, session details, debug) is gated: never a feature people use.
import { useEffect, useState } from "react";
import { apiFetch } from "./api";

export const PREVIEW_NON_ADMIN_KEY = "kaona:previewNonAdmin";
const EVENT = "kaona:admin-mode";

let isAdmin = false;
// The Kaona ID account last seen ("" signed out); undefined before the first status read.
let lastAccount: string | undefined;

function readPreview(): boolean {
  try {
    return localStorage.getItem(PREVIEW_NON_ADMIN_KEY) === "1";
  } catch {
    return false;
  }
}

/** Called with each Kaona ID status the dashboard reads (KaonaIdCard, the hook below). */
export function reportKaonaIdStatus(
  status: { is_admin?: unknown; connected?: unknown; email?: unknown } | null | undefined
): void {
  noteKaonaIdAccount(status);
  const next = status?.is_admin === true;
  if (next === isAdmin) return;
  isAdmin = next;
  window.dispatchEvent(new Event(EVENT));
}

/**
 * Signed out, or signed in to another account, since the last read: the clipboard hub drops the relay
 * token it keeps (lot G2), so a share no longer links the vault to the old account. A sign-out the
 * dashboard does not see (kaona-api closing the session) keeps it until it expires, 15 minutes at most.
 */
function noteKaonaIdAccount(status: { connected?: unknown; email?: unknown } | null | undefined): void {
  if (!status || typeof status !== "object") return;
  const account = status.connected === true ? `in:${typeof status.email === "string" ? status.email : ""}` : "";
  const changed = lastAccount !== undefined && lastAccount !== account;
  lastAccount = account;
  if (changed) window.kaonaElectron?.clipboard?.resetRelayToken?.().catch(() => {});
}

export function setPreviewNonAdmin(on: boolean): void {
  try {
    if (on) localStorage.setItem(PREVIEW_NON_ADMIN_KEY, "1");
    else localStorage.removeItem(PREVIEW_NON_ADMIN_KEY);
  } catch {}
  window.dispatchEvent(new Event(EVENT));
}

export type AdminMode = {
  /** The Kaona ID account is an administrator. */
  isAdmin: boolean;
  /** The administrator chose to see the app as a standard account. */
  previewNonAdmin: boolean;
  /** Show the administrator options. */
  showAdminOptions: boolean;
};

export function useAdminMode(): AdminMode {
  const read = (): AdminMode => {
    const preview = readPreview();
    return { isAdmin, previewNonAdmin: preview, showAdminOptions: isAdmin && !preview };
  };
  const [mode, setMode] = useState<AdminMode>(read);
  useEffect(() => {
    const sync = () => setMode(read());
    window.addEventListener(EVENT, sync);
    window.addEventListener("storage", sync);
    // The engine answers locally (no request to kaona-api here); KaonaIdCard reports its own reads too.
    apiFetch<{ is_admin?: unknown }>("/api/kaona-id")
      .then(reportKaonaIdStatus)
      .catch(() => {});
    sync();
    return () => {
      window.removeEventListener(EVENT, sync);
      window.removeEventListener("storage", sync);
    };
  }, []);
  return mode;
}
