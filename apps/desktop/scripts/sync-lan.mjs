#!/usr/bin/env node
// The local-transfer module is shared by several apps as an identical copy of the same files.
// The manifest lists them with their SHA-256 (line endings normalized), and a test fails when a
// copy drifts.
//
//   node scripts/sync-lan.mjs --check            compare the files with the manifest
//   node scripts/sync-lan.mjs --write            write the manifest from the files here
//   node scripts/sync-lan.mjs --from <checkout>  copy the files from another app's checkout,
//                                                 after checking them against its manifest
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const MANIFEST = 'electron/lan/MANIFEST.json';

export const SHARED = [
  'electron/lan/channel.cjs',
  'electron/lan/frames.cjs',
  'electron/lan/interfaces.cjs',
  'electron/lan/mdns.cjs',
  'electron/lan/node.cjs',
  'electron/lan/pairing.cjs',
  'electron/lan/paths.cjs',
  'electron/lan/share-link.cjs',
  'electron/lan/share-policy.cjs',
  'electron/lan/store.cjs',
  'electron/lan/transfer.cjs',
  'electron/lan/x509.cjs',
  'electron/share/lan-transport.cjs',
  'electron/share/share-client.cjs',
  'scripts/check-share-policy.mjs',
  'scripts/sync-lan.mjs',
];

export function hashOf(file) {
  const text = fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n');
  return crypto.createHash('sha256').update(text, 'utf8').digest('hex');
}

export function readManifest(root = ROOT) {
  return JSON.parse(fs.readFileSync(path.join(root, MANIFEST), 'utf8'));
}

/** The files that differ from the manifest of `root`: [{ file, why }]. */
export function check(root = ROOT) {
  const m = readManifest(root);
  const out = [];
  for (const rel of SHARED) {
    const want = m.files[rel];
    const p = path.join(root, rel);
    if (!want) out.push({ file: rel, why: 'not in the manifest' });
    else if (!fs.existsSync(p)) out.push({ file: rel, why: 'missing' });
    else if (hashOf(p) !== want) out.push({ file: rel, why: 'changed' });
  }
  for (const rel of Object.keys(m.files)) if (!SHARED.includes(rel)) out.push({ file: rel, why: 'unknown in the manifest' });
  return out;
}

function write() {
  const files = {};
  for (const rel of SHARED) files[rel] = hashOf(path.join(ROOT, rel));
  const body = { note: 'Identical copy in every app that uses it. Change it in one place, then copy it with scripts/sync-lan.mjs --from.', files };
  fs.writeFileSync(path.join(ROOT, MANIFEST), `${JSON.stringify(body, null, 2)}\n`);
}

function copyFrom(src) {
  const from = path.resolve(src);
  const bad = check(from);
  if (bad.length) {
    console.error(`The source does not match its own manifest:\n${bad.map((b) => `  ${b.file}: ${b.why}`).join('\n')}`);
    process.exit(1);
  }
  for (const rel of [...SHARED, MANIFEST]) {
    fs.mkdirSync(path.dirname(path.join(ROOT, rel)), { recursive: true });
    fs.copyFileSync(path.join(from, rel), path.join(ROOT, rel));
  }
  console.log(`${SHARED.length} files copied.`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [cmd, arg] = process.argv.slice(2);
  if (cmd === '--write') write();
  else if (cmd === '--from' && arg) copyFrom(arg);
  else if (cmd === '--check' || !cmd) {
    const bad = check();
    if (bad.length) {
      console.error(bad.map((b) => `${b.file}: ${b.why}`).join('\n'));
      process.exit(1);
    }
    console.log('Shared module matches its manifest.');
  } else {
    console.error('Usage: sync-lan.mjs --check | --write | --from <checkout>');
    process.exit(2);
  }
}
