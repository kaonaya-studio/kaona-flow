// Where Kaona Flow's update publication scripts write (installer/publish_win_update.mjs,
// installer/publish_linux_update.mjs, apps/macos/publish-update.mjs), and with which token.
// Same functions as kaona-capture/scripts/publish-endpoint.mjs, tested by publish-endpoint.test.mjs.
//
// Address of the manifest:
//   - KAONA_API_ADMIN_URL (https origin, no path), otherwise the file named by KAONA_API_ADMIN_URL_FILE:
//     the manifest PUT goes there. Invalid or unreachable: the script stops, with no fallback to the
//     public address.
//   - Neither set: public address (KAONA_API / KAONA_API_URL, no default: without it the script stops).
//   - Reads (/check, what an app will see) always use the public address.
// Installers and their .sig are large: they go through SSH (resolveSshUpload), copied to
// KAONA_UPLOAD_SSH_HOST, then sent from there to KAONA_UPLOAD_SSH_API. Both required, no default.
// Token (never printed), in this order: Flow's own one (KAONA_UPDATES_TOKEN_FLOW, then the file
// named by KAONA_UPDATES_TOKEN_FLOW_FILE), then a shared name with a warning (KAONA_UPDATES_TOKEN,
// UPDATES_TOKEN, then the file named by KAONA_UPDATES_TOKEN_FILE). No file is read by default.

import fs from "node:fs";
import { spawnSync } from "node:child_process";

export const ADMIN_API_EXAMPLE = "https://admin.example.net";
// The token names of this repository (the kaona-api app key stays "speech").
export const TOKEN_APP = "flow";
const appSlug = (app) => String(app || TOKEN_APP).toLowerCase().replace(/[^a-z0-9]/g, "");
const fileFrom = (env, name) => (env[name] || "").trim();

/** Where one app's own token is looked for: { env, fileVar } (fileVar names a file, no default). */
export function appTokenNames(app) {
  const env = `KAONA_UPDATES_TOKEN_${appSlug(app).toUpperCase()}`;
  return { env, fileVar: `${env}_FILE` };
}

const isLoopback = (host) => host === "localhost" || host === "[::1]" || /^127(?:\.\d{1,3}){3}$/.test(host);

/**
 * Validates the admin address: https (http on loopback only), without credentials, path,
 * query or fragment. Returns the origin (without a trailing /). Throws if the address is unusable:
 * the token is sent there, so a wrong address must never be used.
 */
export function parseAdminUrl(raw) {
  let url;
  try {
    url = new URL(String(raw).trim());
  } catch {
    throw new Error(`KAONA_API_ADMIN_URL invalide : « ${raw} » (attendu : ${ADMIN_API_EXAMPLE})`);
  }
  if (url.protocol !== "https:" && !(url.protocol === "http:" && isLoopback(url.hostname))) {
    throw new Error(`KAONA_API_ADMIN_URL doit être en https (http seulement vers 127.0.0.1) : ${url.protocol}//${url.host}`);
  }
  if (url.username || url.password) {
    throw new Error("KAONA_API_ADMIN_URL ne doit pas contenir d'identifiants");
  }
  if ((url.pathname && url.pathname !== "/") || url.search || url.hash) {
    throw new Error(`KAONA_API_ADMIN_URL : l'origine seule, sans chemin (${ADMIN_API_EXAMPLE})`);
  }
  return url.origin;
}

/**
 * Picks the publication address.
 * @param env process.env or equivalent
 * @param legacyVar the public-address variable the script already used (KAONA_API_URL, KAONA_API)
 * @returns {{ base: string, via: "admin" | "public", readBase: string }}
 *   base: where PUTs go; readBase: the public address, for reads.
 */
export function resolvePublishTarget(env, { legacyVar = "KAONA_API_URL", readFile = defaultReadFile } = {}) {
  const readBase = (env[legacyVar] || "").trim().replace(/\/+$/, "");
  if (!readBase) throw new Error(`${legacyVar} doit être défini (adresse publique du serveur de mises à jour). Rien n'a été publié.`);
  const adminFile = fileFrom(env, "KAONA_API_ADMIN_URL_FILE");
  const admin = (env.KAONA_API_ADMIN_URL || "").trim() || (adminFile ? (readFile(adminFile) || "").trim() : "");
  if (!admin) return { base: readBase, via: "public", readBase };
  return { base: parseAdminUrl(admin), via: "admin", readBase };
}

/**
 * The publication token and where it comes from (never its value in the logs).
 * @returns {{ token: string, source: string, shared: boolean }}
 *   source: the variable or file it was read from, "" if none; shared: not the app's own name.
 */
export function resolveUpdatesToken(env, { app = TOKEN_APP, readFile = defaultReadFile } = {}) {
  const own = appTokenNames(app);
  const places = [
    { env: own.env, shared: false },
    { file: fileFrom(env, own.fileVar), shared: false },
    { env: "KAONA_UPDATES_TOKEN", shared: true },
    { env: "UPDATES_TOKEN", shared: true },
    { file: fileFrom(env, "KAONA_UPDATES_TOKEN_FILE"), shared: true },
  ];
  for (const place of places) {
    if (!place.env && !place.file) continue;
    const token = ((place.env ? env[place.env] : readFile(place.file)) || "").trim();
    if (token) return { token, source: place.env || place.file, shared: place.shared };
  }
  return { token: "", source: "", shared: false };
}

/** The warning to print when the token comes from a shared name, otherwise "". */
export function sharedTokenWarning(app, tokenInfo) {
  if (!tokenInfo.shared) return "";
  const own = appTokenNames(app);
  return `AVERTISSEMENT : jeton lu sous un nom commun (${tokenInfo.source}). Poser ${own.env} ou ${own.fileVar}.`;
}

/** The message when no token is found. */
export function missingTokenMessage(app) {
  const own = appTokenNames(app);
  return `jeton de publication absent : ${own.env}, ${own.fileVar}, KAONA_UPDATES_TOKEN, UPDATES_TOKEN ou KAONA_UPDATES_TOKEN_FILE`;
}

/**
 * The SSH route for large files: the file is copied to KAONA_UPLOAD_SSH_HOST (scp), then sent from
 * there to KAONA_UPLOAD_SSH_API (an origin that host reaches). Both required, no default.
 * @returns {{ host: string, api: string }}
 */
export function resolveSshUpload(env) {
  const host = (env.KAONA_UPLOAD_SSH_HOST || "").trim();
  const rawApi = (env.KAONA_UPLOAD_SSH_API || "").trim();
  if (!host || !rawApi) {
    throw new Error("envoi par SSH : KAONA_UPLOAD_SSH_HOST et KAONA_UPLOAD_SSH_API doivent être définis. Rien n'a été publié.");
  }
  if (!/^[A-Za-z0-9_.@-]+$/.test(host) || host.startsWith("-")) {
    throw new Error("KAONA_UPLOAD_SSH_HOST invalide (nom d'hôte ou alias SSH attendu)");
  }
  let url;
  try {
    url = new URL(rawApi);
  } catch {
    throw new Error("KAONA_UPLOAD_SSH_API invalide (origine http ou https attendue)");
  }
  if (!/^https?:$/.test(url.protocol) || url.username || url.password || (url.pathname && url.pathname !== "/") || url.search || url.hash) {
    throw new Error("KAONA_UPLOAD_SSH_API : une origine http ou https, sans chemin ni identifiants");
  }
  return { host, api: url.origin };
}

/**
 * Sends one file through the SSH route: scp to the host, then a PUT from there to
 * <api>/v1/updates/<app>/files/<name>. The token travels on stdin, never as an argument.
 */
export function uploadFileOverSsh({ localPath, remoteName, appKey, token, ssh }) {
  const remote = `/tmp/kaona-update-${process.pid}-${remoteName.replace(/[^A-Za-z0-9._-]/g, "_")}`;
  const scp = spawnSync("scp", ["-q", localPath, `${ssh.host}:${remote}`], { stdio: "inherit" });
  if (scp.status !== 0) throw new Error(`scp de ${remoteName} vers ${ssh.host} impossible`);
  const url = `${ssh.api}/v1/updates/${encodeURIComponent(appKey)}/files/${encodeURIComponent(remoteName)}`;
  const put = spawnSync(
    "ssh",
    [ssh.host, `curl -sS -f -X PUT -H @- --data-binary @'${remote}' '${url}'; s=$?; rm -f '${remote}'; exit $s`],
    { input: `Authorization: Bearer ${token}\n`, encoding: "utf8" }
  );
  if (put.status !== 0) {
    throw new Error(`envoi de ${remoteName} refusé : ${((put.stdout || "") + (put.stderr || "")).slice(0, 300)}`);
  }
}

function defaultReadFile(file) {
  return fs.existsSync(file) ? fs.readFileSync(file, "utf8") : "";
}

export function isDryRun(argv, env) {
  return argv.includes("--dry-run") || env.KAONA_DRY_RUN === "1";
}

/** What the dry run prints: address, route and token source, never the token itself. */
export function describeTarget(app, target, tokenInfo) {
  const lines = [
    `[dry-run] appli : ${app}`,
    `[dry-run] publication (PUT) : ${target.base}/v1/updates/${app}/… (${target.via === "admin" ? "KAONA_API_ADMIN_URL" : "adresse publique"})`,
    `[dry-run] lecture (GET /check) : ${target.readBase}/v1/updates/${app}/check`,
    `[dry-run] jeton : ${tokenInfo.token ? `présent (${tokenInfo.source})` : "absent"}`,
  ];
  const warning = sharedTokenWarning(TOKEN_APP, tokenInfo);
  if (warning) lines.push(`[dry-run] ${warning}`);
  if (target.via === "public") {
    lines.push("[dry-run] KAONA_API_ADMIN_URL non défini : adresse publique.");
  }
  return lines;
}

/**
 * Common start of the three scripts: --dry-run removed from the arguments, address, token and SSH
 * route resolved; an invalid address exits (1); a dry run prints its choice and exits (0),
 * before any signature, file read or network access.
 * @returns {{ args: string[], target: ReturnType<typeof resolvePublishTarget>, tokenInfo: ReturnType<typeof resolveUpdatesToken>, ssh: ReturnType<typeof resolveSshUpload> }}
 */
export function openPublication(argv, env, { defaultApp = "speech" } = {}) {
  const dryRun = isDryRun(argv, env);
  const args = argv.filter((a) => a !== "--dry-run");
  let target;
  try {
    target = resolvePublishTarget(env, { legacyVar: "KAONA_API" });
  } catch (err) {
    console.error(err.message);
    process.exit(1);
  }
  const tokenInfo = resolveUpdatesToken(env);
  if (dryRun) {
    for (const line of describeTarget(args[0] || defaultApp, target, tokenInfo)) console.log(line);
    let route;
    try {
      route = `${resolveSshUpload(env).host} (KAONA_UPLOAD_SSH_HOST), puis KAONA_UPLOAD_SSH_API`;
    } catch (err) {
      route = err.message;
    }
    console.log(`[dry-run] fichiers et .sig : par SSH, ${route} ; le manifeste seul part à l'adresse ci-dessus.`);
    process.exit(0);
  }
  if (!tokenInfo.token) {
    console.error(missingTokenMessage(TOKEN_APP));
    process.exit(2);
  }
  const warning = sharedTokenWarning(TOKEN_APP, tokenInfo);
  if (warning) console.warn(warning);
  let ssh;
  try {
    ssh = resolveSshUpload(env);
  } catch (err) {
    console.error(err.message);
    process.exit(1);
  }
  return { args, target, tokenInfo, ssh };
}

/** Admin address: /healthz must answer before the first upload, otherwise nothing is published. */
export async function assertPublishTargetReachable(target) {
  if (target.via !== "admin") return;
  const ok = await fetch(`${target.base}/healthz`).then((r) => r.ok, () => false);
  if (!ok) {
    console.error(`Adresse admin injoignable : ${target.base}/healthz. Rien n'a été publié.`);
    process.exit(1);
  }
}
