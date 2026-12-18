// Ed25519 signature of a Kaona Flow update, for the three publish scripts
// (installer/publish_win_update.mjs, installer/publish_linux_update.mjs, apps/macos/publish-update.mjs).
//
// Signs the artifact with the offline Kaona suite key (apps/desktop/scripts/sign-update.mjs,
// key file named by KAONA_UPDATE_SIGNING_KEY, never printed), checks the signature, then uploads
// `<name>.sig` next to it in kaona-api, through the SSH route like the artifact itself. Called BEFORE the artifact and
// the manifest are sent: no signature, nothing is published. Since 2.4.3, Kaona Flow refuses an
// update without a valid .sig (engine/update_signature.py, electron/update-signature.cjs).
//
// Since the v3 format, two files are published side by side:
//   <name>.sig     v2, kaona-flow-update:v2:version:<x.y.z>:sha256:<hex>, the only one that the
//                  already published clients read (one line of 128 hex chars: unchanged);
//   <name>.v3.sig  v3, kaona-flow-update:v3:platform:<platform>:version:<x.y.z>:sha256:<hex>,
//                  read first by the clients that know v3, and then binding.
// kaona-api serves any name ending in .sig as text, uncached, never listed as an installer.

import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { uploadFileOverSsh } from "./publish-endpoint.mjs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const SIGNER = path.join(ROOT, "apps", "desktop", "scripts", "sign-update.mjs");
const { UPDATE_PLATFORMS } = createRequire(import.meta.url)("../apps/desktop/electron/update-signature.cjs");

/** The signature files of an artifact, in upload order: [suffix, local path]. */
export function signatureFiles(artifactPath) {
  return [
    [".sig", `${artifactPath}.sig`],
    [".v3.sig", `${artifactPath}.v3.sig`],
  ];
}

export function assertUpdatePlatform(platform) {
  if (!UPDATE_PLATFORMS.includes(platform)) {
    throw new Error(`plateforme de signature v3 inconnue : ${platform} (attendu ${UPDATE_PLATFORMS.join(", ")})`);
  }
  return platform;
}

export function signAndUploadSignature({ appKey, artifactPath, name, version, platform, token, ssh }) {
  if (appKey !== "speech") throw new Error(`signature Kaona Flow réservée à l'appli « speech » (reçu ${appKey})`);
  assertUpdatePlatform(platform);
  const sign = spawnSync(
    process.execPath,
    [SIGNER, "sign", "--release-version", version, "--platform", platform, artifactPath],
    { stdio: "inherit" }
  );
  if (sign.status !== 0) throw new Error("signature Ed25519 impossible : rien n'est publié");
  for (const [, sigPath] of signatureFiles(artifactPath)) {
    if (!/^[a-f0-9]{128}\s*$/.test(fs.readFileSync(sigPath, "utf8"))) throw new Error(`${sigPath} mal formé`);
  }
  for (const [suffix, sigPath] of signatureFiles(artifactPath)) {
    uploadFileOverSsh({ localPath: sigPath, remoteName: `${name}${suffix}`, appKey, token, ssh });
    console.log(`signature Ed25519 envoyée : ${name}${suffix}`);
  }
}

/** After publishing: the public .sig and .v3.sig must be the ones just made (served next to the artifact). */
export async function checkPublishedSignature(artifactUrl, artifactPath) {
  for (const [suffix, sigPath] of signatureFiles(artifactPath)) {
    const res = await fetch(`${artifactUrl}${suffix}`, { redirect: "error" });
    const local = fs.readFileSync(sigPath, "utf8").trim();
    const remote = res.ok ? (await res.text()).trim() : "";
    if (remote !== local) throw new Error(`signature ${suffix} publiée différente ou absente (HTTP ${res.status})`);
  }
  console.log("signatures publiées vérifiées (.sig v2 et .v3.sig)");
}
