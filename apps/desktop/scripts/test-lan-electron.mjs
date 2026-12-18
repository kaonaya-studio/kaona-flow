// Runs the kaona-lan/1 tests inside the Electron runtime (BoringSSL), not only in
// the system Node (OpenSSL): the study requires the TLS behaviour to be proven where it ships.
// Uses node_modules/electron, or the binary named by ELECTRON_BIN (e.g. in a git worktree whose
// node_modules has no downloaded Electron).
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import fs from 'node:fs';

const require = createRequire(import.meta.url);
let bin = process.env.ELECTRON_BIN;
if (!bin) {
  try {
    bin = require('electron'); // the package exports the binary path
  } catch {
    bin = null;
  }
}
if (!bin || typeof bin !== 'string' || !fs.existsSync(bin)) {
  console.error('Electron binary not found: run `npm install`, or set ELECTRON_BIN to electron(.exe).');
  process.exit(1);
}
const files = fs
  .readdirSync('tests')
  .filter((f) => /^(lan-.*|qr-bridge)\.test\.mjs$/.test(f))
  .map((f) => `tests/${f}`);
const r = spawnSync(bin, ['--test', ...files], { stdio: 'inherit', env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' } });
process.exit(r.status === null ? 1 : r.status);
