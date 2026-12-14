#!/usr/bin/env node
// Publishes a Windows x86_64 build (.exe or .zip) of Kaona Speech on kaona-api:
//   node installer/publish_win_update.mjs speech "dist-release/Kaona-Speech-Setup-2.4.0.exe" 2.4.0 "Notes…"
// Mirrors apps/macos/publish-update.mjs: sends the binary through the SSH route
// (KAONA_UPLOAD_SSH_HOST, KAONA_UPLOAD_SSH_API), then updates the signed SHA-256 manifest over HTTPS
// without touching darwin-aarch64 or other platform entries.
// Addresses and token: installer/publish-endpoint.mjs (KAONA_API_ADMIN_URL, KAONA_UPDATES_TOKEN_FLOW),
// the token only via stdin / HTTP header (never CLI args or logs).
// --dry-run prints the address and stops.

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { signAndUploadSignature, checkPublishedSignature } from "./update-sig.mjs";
import { openPublication, assertPublishTargetReachable, uploadFileOverSsh } from "./publish-endpoint.mjs";

// --dry-run (or KAONA_DRY_RUN=1): prints the address and the token source, then stops.
const { args, target, tokenInfo, ssh } = openPublication(process.argv.slice(2), process.env);
const [appKey, artifactPath, version, notes = ""] = args;
if (!appKey || !artifactPath || !/^\d+\.\d+\.\d+$/.test(version || "")) {
  console.error("usage : node installer/publish_win_update.mjs <app> <exe-or-zip> <x.y.z> [notes]");
  process.exit(2);
}

// Manifest PUT: KAONA_API_ADMIN_URL if set, otherwise the public address
// (KAONA_API). Reads (/check, .sig) stay on the public address, the one the apps see.
const API = target.base;
const READ_API = target.readBase;
const PLATFORM = "windows-x86_64";

const token = tokenInfo.token; // never printed
await assertPublishTargetReachable(target);
console.log(`manifeste vers ${API} (${target.via === "admin" ? "adresse admin" : "adresse publique"}), jeton : ${tokenInfo.source}`);
const name = path.basename(artifactPath).replace(/[^A-Za-z0-9._ -]/g, "-");
const data = fs.readFileSync(artifactPath);
const sha = crypto.createHash("sha256").update(data).digest("hex");
console.log(`${name} : ${(data.length / 1048576).toFixed(1)} Mo, sha256 ${sha.slice(0, 12)}…`);

// 0. Ed25519 signature first: without it, nothing is published.
signAndUploadSignature({ appKey, artifactPath, name, version, platform: PLATFORM, token, ssh });

// 1. The binary, through the SSH route (installer/publish-endpoint.mjs, resolveSshUpload).
uploadFileOverSsh({ localPath: artifactPath, remoteName: name, appKey, token, ssh });
console.log("fichier Windows envoyé sur kaona-api");

// 2. Update Windows platform entry in signed manifest (leaves darwin-aarch64 untouched)
const res = await fetch(`${API}/v1/updates/${appKey}/manifest`, {
  method: "PUT",
  headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
  body: JSON.stringify({
    version,
    notes,
    pub_date: new Date().toISOString(),
    platforms: { [PLATFORM]: { file: name, signature: `sha256:${sha}` } },
  }),
});
const body = await res.json().catch(() => ({}));
if (!res.ok) throw new Error(`manifeste refusé : ${body.error || res.status}`);

// 3. Verify live check endpoint
const check = await (await fetch(`${READ_API}/v1/updates/${appKey}/check?version=0.0.0&platform=${PLATFORM}`)).json();
console.log(`publié : ${appKey} ${check.latestVersion} pour ${PLATFORM} (${check.url})`);
await checkPublishedSignature(check.url, artifactPath);
