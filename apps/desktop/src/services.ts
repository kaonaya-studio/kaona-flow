// Addresses of the online services, read when the app is built (VITE_KAONA_API_URL and
// VITE_KAONA_RELAY_URL, from the environment or an ignored .env.local). None is written in the
// repository: a missing one is "" and the feature that needs it reports "service not configured".

function origin(value: unknown): string {
  try {
    const u = new URL(String(value ?? "").trim());
    if (u.protocol !== "https:" || !u.hostname || u.username || u.password) return "";
    if (u.port && u.port !== "443") return "";
    if ((u.pathname !== "/" && u.pathname !== "") || u.search || u.hash) return "";
    return `https://${u.hostname.toLowerCase()}`;
  } catch {
    return "";
  }
}

const env = ((import.meta as unknown as { env?: Record<string, unknown> }).env ?? {}) as Record<string, unknown>;

/** Account and update server, or "". */
export const API_BASE = origin(env.VITE_KAONA_API_URL);
/** Share relay and bug-report relay, or "". */
export const RELAY_BASE = origin(env.VITE_KAONA_RELAY_URL);
