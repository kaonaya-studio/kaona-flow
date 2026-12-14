#!/usr/bin/env node
// Ed25519 signature of Kaona Flow installers (format: electron/update-signature.cjs, also checked
// by engine/update_signature.py). Adapted from kaona-wheel/scripts/sign-update.mjs.
// installer/publish_win_update.mjs, installer/publish_linux_update.mjs and
// apps/macos/publish-update.mjs call it before uploading, and upload the .sig.
//
// For each installer, writes `<installer>.sig`: one line of 128 hex chars, the
// signature of `kaona-flow-update:v2:version:<version>:sha256:<sha-256 hex>`.
// With --platform <windows-x86_64|darwin-aarch64|linux-x86_64|linux-aarch64>, also
// `<installer>.v3.sig`, the signature of
// `kaona-flow-update:v3:platform:<platform>:version:<version>:sha256:<sha-256 hex>`.
// Publish them in kaona-api next to the installer (PUT files/<installer>.sig and .v3.sig).
//
// Private key: the offline key of the Kaona Electron suite, kept outside the repository,
// as a PKCS#8 PEM file or a 32-byte seed in hex. Read in this order, no default:
//   1. --key-file <path>
//   2. env KAONA_UPDATE_SIGNING_KEY (path to the key file, same name as Kaona Files)
//   3. env KAONA_FLOW_UPDATE_PRIVATE_KEY (the seed itself, 64 hex chars)
// It is never printed. Before writing anything, the script checks that it matches
// UPDATE_PUBLIC_KEY_HEX in electron/update-signature.cjs: a wrong key would make
// every update refused.
//
// Usage:
//   node scripts/sign-update.mjs keygen --out <private-key-file>   (prints the public key only)
//   node scripts/sign-update.mjs sign   [--key-file <path>] [--release-version x.y.z] [--platform <p>] <installer>...
//   node scripts/sign-update.mjs verify [--release-version x.y.z] [--platform <p>] <installer>...

import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const sig = require("../electron/update-signature.cjs");
const PKCS8_ED25519_PREFIX = Buffer.from("302e020100300506032b657004220420", "hex");

const rawPublicKey = (keyObject) => keyObject.export({ format: "der", type: "spki" }).subarray(-32);
const sha256Of = (file) => crypto.createHash("sha256").update(fs.readFileSync(file)).digest("hex");
const packageVersion = () => JSON.parse(fs.readFileSync(path.join(ROOT, "package.json"), "utf8")).version;

function embeddedPublicKeyHex() {
  if (!sig.isSignatureCheckEnabled(sig.UPDATE_PUBLIC_KEY_HEX)) {
    throw new Error("UPDATE_PUBLIC_KEY_HEX est vide dans electron/update-signature.cjs : rien à signer pour l'instant.");
  }
  return sig.UPDATE_PUBLIC_KEY_HEX.toLowerCase();
}

function readKeyMaterial(keyFile) {
  if (keyFile) return fs.readFileSync(keyFile, "utf8");
  if (process.env.KAONA_UPDATE_SIGNING_KEY) return fs.readFileSync(process.env.KAONA_UPDATE_SIGNING_KEY, "utf8");
  if (process.env.KAONA_FLOW_UPDATE_PRIVATE_KEY) return process.env.KAONA_FLOW_UPDATE_PRIVATE_KEY;
  throw new Error("Clé privée absente : --key-file, KAONA_UPDATE_SIGNING_KEY (chemin du fichier de la clé) ou KAONA_FLOW_UPDATE_PRIVATE_KEY.");
}

/** Ed25519 private key from a PKCS#8 PEM or a 64-hex seed. */
export function privateKeyFromMaterial(material) {
  const text = String(material || "").trim();
  let privateKey;
  if (text.startsWith("-----BEGIN")) {
    privateKey = crypto.createPrivateKey(text);
  } else if (/^[0-9a-fA-F]{64}$/.test(text)) {
    privateKey = crypto.createPrivateKey({
      key: Buffer.concat([PKCS8_ED25519_PREFIX, Buffer.from(text, "hex")]),
      format: "der",
      type: "pkcs8",
    });
  } else {
    throw new Error("Clé privée invalide : PEM PKCS#8 ou 64 caractères hexadécimaux attendus.");
  }
  if (privateKey.asymmetricKeyType !== "ed25519") throw new Error("La clé privée n'est pas une clé Ed25519.");
  return privateKey;
}

export function loadPrivateKey({ keyFile = null } = {}) {
  const privateKey = privateKeyFromMaterial(readKeyMaterial(keyFile));
  if (rawPublicKey(crypto.createPublicKey(privateKey)).toString("hex") !== embeddedPublicKeyHex()) {
    throw new Error("Cette clé privée ne correspond pas à UPDATE_PUBLIC_KEY_HEX : aucune signature écrite.");
  }
  return privateKey;
}

export function signInstaller(file, privateKey, version) {
  const signature = crypto.sign(null, sig.signedMessage(version, sha256Of(file)), privateKey).toString("hex");
  fs.writeFileSync(`${file}.sig`, `${signature}\n`, "utf8");
  return `${file}.sig`;
}

/** v3: `<installer>.v3.sig`, the signature bound to the platform as well. */
export function signInstallerV3(file, privateKey, version, platform) {
  const signature = crypto.sign(null, sig.signedMessageV3(platform, version, sha256Of(file)), privateKey).toString("hex");
  fs.writeFileSync(`${file}.v3.sig`, `${signature}\n`, "utf8");
  return `${file}.v3.sig`;
}

export function verifyInstallerV3(file, version, platform, publicKeyHex = embeddedPublicKeyHex()) {
  if (!fs.existsSync(`${file}.v3.sig`)) return false;
  return sig.verifyUpdateSignatureV3({
    publicKeyHex,
    platform,
    version,
    sha256: sha256Of(file),
    signatureHex: fs.readFileSync(`${file}.v3.sig`, "utf8"),
  });
}

export function verifyInstaller(file, version, publicKeyHex = embeddedPublicKeyHex()) {
  if (!fs.existsSync(`${file}.sig`)) return false;
  return sig.verifyUpdateSignature({
    publicKeyHex,
    version,
    sha256: sha256Of(file),
    signatureHex: fs.readFileSync(`${file}.sig`, "utf8"),
  });
}

function main(argv) {
  const [cmd, ...rest] = argv;
  const opts = { keyFile: null, version: null, out: null, platform: null, files: [] };
  for (let i = 0; i < rest.length; i++) {
    if (rest[i] === "--key-file") opts.keyFile = rest[++i];
    else if (rest[i] === "--release-version") opts.version = rest[++i];
    else if (rest[i] === "--platform") opts.platform = rest[++i];
    else if (rest[i] === "--out") opts.out = rest[++i];
    else opts.files.push(rest[i]);
  }
  const version = opts.version || packageVersion();
  if (cmd === "keygen") {
    if (!opts.out) throw new Error("--out <fichier> requis (la clé privée y est écrite, jamais affichée).");
    if (fs.existsSync(opts.out)) throw new Error(`${opts.out} existe déjà : rien écrasé.`);
    const { privateKey, publicKey } = crypto.generateKeyPairSync("ed25519");
    const seed = privateKey.export({ format: "der", type: "pkcs8" }).subarray(-32).toString("hex");
    fs.writeFileSync(opts.out, `${seed}\n`, { encoding: "utf8", mode: 0o600 });
    console.log(`Clé privée écrite dans ${opts.out} (à garder hors des serveurs).`);
    console.log(`UPDATE_PUBLIC_KEY_HEX = "${rawPublicKey(publicKey).toString("hex")}"`);
    return 0;
  }
  if (!opts.files.length) throw new Error("Aucun installeur donné.");
  if (opts.platform !== null && !sig.UPDATE_PLATFORMS.includes(opts.platform)) {
    throw new Error(`--platform attendu parmi ${sig.UPDATE_PLATFORMS.join(", ")} (reçu ${opts.platform}).`);
  }
  if (cmd === "sign") {
    const key = loadPrivateKey({ keyFile: opts.keyFile });
    for (const f of opts.files) {
      const out = signInstaller(f, key, version);
      if (!verifyInstaller(f, version)) throw new Error(`Signature relue non valide : ${f}`);
      console.log(`✓ ${out} (version ${version})`);
      if (opts.platform) {
        const out3 = signInstallerV3(f, key, version, opts.platform);
        if (!verifyInstallerV3(f, version, opts.platform)) throw new Error(`Signature v3 relue non valide : ${f}`);
        console.log(`✓ ${out3} (v3, ${opts.platform}, version ${version})`);
      }
    }
    return 0;
  }
  if (cmd === "verify") {
    let bad = 0;
    for (const f of opts.files) {
      const ok = verifyInstaller(f, version) && (!opts.platform || verifyInstallerV3(f, version, opts.platform));
      console.log(`${ok ? "✓" : "✗"} ${f} (version ${version}${opts.platform ? `, v3 ${opts.platform}` : ""})`);
      if (!ok) bad++;
    }
    return bad ? 1 : 0;
  }
  throw new Error("Commande attendue : keygen, sign ou verify.");
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exit(main(process.argv.slice(2)));
  } catch (err) {
    console.error(`✗ ${err.message}`);
    process.exit(1);
  }
}
