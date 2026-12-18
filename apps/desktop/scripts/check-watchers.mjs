// npm test: a watched folder that turns unreadable raises an "error" event on its watcher; with no
// listener that event ends the main process with a crash dialog. Every fs.watch / chokidar watcher
// of the Electron code must listen for it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const electronDir = path.resolve(here, "..", "electron");

function* files(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) yield* files(full);
    else if (/\.(cjs|mjs|js)$/.test(entry.name)) yield full;
  }
}

let watchers = 0;
for (const file of files(electronDir)) {
  const src = fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n");
  const calls = [...src.matchAll(/(?:fs\.watch|\bwatch)\(|chokidar\.watch\(/g)];
  for (const call of calls) {
    watchers += 1;
    const after = src.slice(call.index, call.index + 900);
    assert.match(after, /\.on\(\s*["']error["']/, `${path.relative(electronDir, file)}: a watcher without an "error" listener`);
  }
}
assert.ok(watchers >= 1, "the installer quit request is watched");
console.log(`check-watchers: ${watchers} watcher(s), each with an error listener`);
