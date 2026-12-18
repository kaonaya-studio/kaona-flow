#!/usr/bin/env node
// electron/lan/share-policy.cjs is a port of the share service's type rules. This compares its
// lists with the service's source file, given as argument:
//
//   node scripts/check-share-policy.mjs <path to share-worker/src/sniff.ts>
//
// Exit code 1 when a list differs: change both, or tell the service's maintainers.
import fs from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const policy = require('../electron/lan/share-policy.cjs');

const src = process.argv[2];
if (!src) {
  console.error('Usage: check-share-policy.mjs <path to sniff.ts>');
  process.exit(2);
}
const text = fs.readFileSync(src, 'utf8');

function literal(name) {
  const start = text.indexOf(`const ${name}`);
  if (start < 0) throw new Error(`${name} not found`);
  const open = text.indexOf('[', text.indexOf('=', start));
  let depth = 0;
  let end = open;
  for (; end < text.length; end += 1) {
    if (text[end] === '[') depth += 1;
    else if (text[end] === ']' && --depth === 0) break;
  }
  const body = text
    .slice(open, end + 1)
    .replace(/\/\/[^\n]*/g, '')
    .replace(/\/\*[\s\S]*?\*\//g, '');
  return Function(`"use strict"; return (${body});`)();
}

const diffs = [];
const sameSet = (name, theirs, ours) => {
  const a = [...new Set(theirs)].sort();
  const b = [...ours].sort();
  const missing = a.filter((x) => !ours.has(x));
  const extra = b.filter((x) => !theirs.includes(x));
  if (missing.length || extra.length) diffs.push(`${name}: missing ${JSON.stringify(missing)}, extra ${JSON.stringify(extra)}`);
};
sameSet('BLOCKED_EXTENSIONS', literal('BLOCKED_EXTENSIONS'), policy.BLOCKED_EXTENSIONS);
sameSet('BLOCKED_IN_ZIP', literal('BLOCKED_IN_ZIP'), policy.BLOCKED_IN_ZIP);
sameSet('OFFICE_CONTAINER', literal('OFFICE_CONTAINER'), policy.OFFICE_CONTAINER);
const norm = (list) => JSON.stringify(list.map(([r, m, o]) => [r, typeof m === 'string' ? m : Array.from(m), o || 0]));
if (norm(literal('MAGIC')) !== norm(policy.MAGIC)) diffs.push('MAGIC differs');

if (diffs.length) {
  console.error(diffs.join('\n'));
  process.exit(1);
}
console.log('Type rules match the service.');
