#!/usr/bin/env node
// Publishes a macOS build of a Kaona Electron app on kaona-api, for mac-updater.cjs:
//   node publish-update.mjs <app> <zip> <version> [notes]
//   e.g. node apps/macos/publish-update.mjs speech "Kaona-Speech-2.4.0-darwin-aarch64.zip" 2.4.0 "…"
// The zip goes through the SSH route (KAONA_UPLOAD_SSH_HOST, KAONA_UPLOAD_SSH_API, no default):
// large files are sent from that host rather than through the public address. The manifest
// (small) goes by HTTPS: to KAONA_API_ADMIN_URL if set, otherwise to the public address.
// The publication token (installer/publish-endpoint.mjs: KAONA_UPDATES_TOKEN_FLOW or its _FILE,
// then the shared names) only ever travels on stdin or in a header: never as an argument, never
// printed. --dry-run prints the address and stops.
// Started from the same file as kaona-capture/scripts; since 2.4.3 Flow's also signs (Ed25519).

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { signAndUploadSignature, checkPublishedSignature } from "../../installer/update-sig.mjs";
import { openPublication, assertPublishTargetReachable, uploadFileOverSsh } from "../../installer/publish-endpoint.mjs";
import { assertNotarizedMacArchive } from "./notarized-archive.mjs";

// --dry-run (or KAONA_DRY_RUN=1): prints the address and the token source, then stops.
const { args, target, tokenInfo, ssh } = openPublication(process.argv.slice(2), process.env);
const [appKey, zipPath, version, notes = ""] = args;
if (!appKey || !zipPath || !/^\d+\.\d+\.\d+$/.test(version || "")) {
  console.error("usage : node publish-update.mjs <app> <zip> <x.y.z> [notes]");
  process.exit(2);
}
// Manifest PUT: KAONA_API_ADMIN_URL if set, otherwise the public address
// (KAONA_API). Reads (/check, .sig) stay on the public address, the one the apps see.
const API = target.base;
const READ_API = target.readBase;
const token = tokenInfo.token; // never printed
await assertPublishTargetReachable(target);
console.log(`manifeste vers ${API} (${target.via === "admin" ? "adresse admin" : "adresse publique"}), jeton : ${tokenInfo.source}`);
const name = path.basename(zipPath).replace(/[^A-Za-z0-9._ -]/g, "-");
const data = fs.readFileSync(zipPath);
// A signed app whose notarization ticket is not stapled (or a test archive of
// release_mac.command) is never published. Checked from the zip itself, before signing anything.
const bundle = assertNotarizedMacArchive(data, path.basename(zipPath));
console.log(`${bundle} : signée, ticket de notarisation agrafé`);
const sha = crypto.createHash("sha256").update(data).digest("hex");
console.log(`${name} : ${(data.length / 1048576).toFixed(1)} Mo, sha256 ${sha.slice(0, 12)}…`);

// 0. Ed25519 signatures first (.v3.sig bound to darwin-aarch64): without them, nothing is published.
signAndUploadSignature({ appKey, artifactPath: zipPath, name, version, platform: "darwin-aarch64", token, ssh });

// 1. The archive, through the SSH route.
uploadFileOverSsh({ localPath: zipPath, remoteName: name, appKey, token, ssh });
console.log("fichier envoyé");

// 2. The manifest: this platform at this version, the others untouched (updates.js keeps them).
const res = await fetch(`${API}/v1/updates/${appKey}/manifest`, {
  method: "PUT",
  headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
  body: JSON.stringify({
    version,
    notes,
    pub_date: new Date().toISOString(),
    platforms: { "darwin-aarch64": { file: name, signature: `sha256:${sha}` } },
  }),
});
const body = await res.json().catch(() => ({}));
if (!res.ok) throw new Error(`manifeste refusé : ${body.error || res.status}`);

// 3. What an app will see.
const check = await (await fetch(`${READ_API}/v1/updates/${appKey}/check?version=0.0.0&platform=darwin-aarch64`)).json();
console.log(`publié : ${appKey} ${check.latestVersion} pour darwin-aarch64 (${check.url})`);
await checkPublishedSignature(check.url, zipPath);
