// Addresses of the online services (account and updates, share relay, public site).
//
// The repository holds none: a build reads them from services.local.json next to this file (ignored
// by git, packed with the app). A development run (`electron .`) also reads the environment variables
// below; an installed app never does, so a program of the user's account cannot redirect updates.
//
//   api    KAONA_API         account and update server (https origin)
//   relay  KAONA_RELAY_URL   share relay (https origin)
//   site   KAONA_SITE_URL    public site (https origin)
//
// A missing or invalid address is "": the feature reports "service not configured" and every trust
// check built on it refuses.

const fs = require("fs");
const path = require("path");

const ENV_NAMES = { api: "KAONA_API", relay: "KAONA_RELAY_URL", site: "KAONA_SITE_URL" };
const FILE = path.join(__dirname, "services.local.json");
let injected = null;

/** `https://host` for an https origin without path, credentials, query or a port other than 443; else "". */
function origin(value) {
  try {
    const u = new URL(String(value || "").trim());
    if (u.protocol !== "https:" || !u.hostname || u.username || u.password) return "";
    if (u.port && u.port !== "443") return "";
    if ((u.pathname !== "/" && u.pathname !== "") || u.search || u.hash) return "";
    return `https://${u.hostname.toLowerCase()}`;
  } catch {
    return "";
  }
}

/** Replaces the addresses (tests); null goes back to the build's own. */
function configure(values) {
  injected = values == null ? null : Object.fromEntries(Object.keys(ENV_NAMES).map((k) => [k, origin(values[k])]));
}

function read(proc = process) {
  let stored = injected || {};
  if (!injected) {
    try {
      const data = JSON.parse(fs.readFileSync(FILE, "utf8"));
      if (data && typeof data === "object") stored = data;
    } catch {
      /* no local file: nothing is configured */
    }
  }
  const dev = Boolean(proc && proc.defaultApp);
  const env = (proc && proc.env) || {};
  return Object.fromEntries(
    Object.entries(ENV_NAMES).map(([k, name]) => [k, origin((dev && env[name]) || stored[k])])
  );
}

const apiBase = (proc) => read(proc).api;
const relayBase = (proc) => read(proc).relay;
const siteBase = (proc) => read(proc).site;
/** The only host an installer may be downloaded from, or "" (nothing is trusted). */
const apiHost = (proc) => {
  const a = read(proc).api;
  return a ? new URL(a).hostname : "";
};

module.exports = { configure, apiBase, relayBase, siteBase, apiHost, origin };
