#!/usr/bin/env node
// Static check for the iOS « Mode sans réseau strict ».
//
// Every request that leaves the iPhone must go through Shared/KaonaNetworkGate.swift, the one door
// that refuses everything (except loopback) when the user turned strict mode on. This script fails
// (exit 1) when a Swift file under apps/ios/:
//   1. sends a request without the gate: URLSession.shared, .data(for:), .dataTask(, .bytes(from:),
//      upload/download/webSocket tasks, NWConnection(to:/host:) called on anything else than
//      `KaonaNetworkGate`;
//   2. loads a web view (loadHTMLString, loadFileURL, load(URLRequest)) or creates/downloads a
//      WhisperKit model in a function that never asks the gate;
//   3. creates a speech request (SFSpeechAudioBufferRecognitionRequest / SFSpeechURLRecognitionRequest)
//      in a function that doesn't call KaonaNetworkGate.applyRecognitionPolicy (or, in the Translate
//      tab, KaonaOfflinePolicy.shared.allowsNetwork, which includes strict mode);
//   4. uses KaonaNetworkGate in a target that doesn't compile Shared/KaonaNetworkGate.swift
//      (project.pbxproj), or project.pbxproj differs from generate_xcodeproj.py's template.
//
// Building a URLRequest is fine: only sending it counts. What this check cannot prove: that a guard
// it finds in the function actually runs before the call, that a third-party library makes no
// request of its own, or that the app builds (Xcode, on the Mac).
//
// Usage: node apps/ios/scripts/check-network-gate.mjs

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const iosRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const GATE_FILE = "Shared/KaonaNetworkGate.swift";

// Allowed exceptions: file + what is matched + why. No line numbers, so they survive edits.
const WHITELIST = [
  {
    file: "KaonaSpeechWatch/KaonaSpeechWatchApp.swift",
    match: /.*/,
    reason:
      "Apple Watch: its own device. The iPhone's shared Keychain (where strict mode is stored) does not reach it " +
      "and the iPhone sends it no WatchConnectivity message; strict.desc says the Watch is not covered.",
  },
  {
    file: "KaonaSpeechApp/KaonaLocalModelManager.swift",
    match: /SFSpeechURLRecognitionRequest\(url: wavURL\)/,
    requireInScope: /req\.requiresOnDeviceRecognition = true/,
    reason: "runAcceleratedOnDeviceSpeechPass always sets requiresOnDeviceRecognition = true (checked).",
  },
];

// 1. Sending primitives: must be called on KaonaNetworkGate.
const SEND = [
  /URLSession\.shared\b/g,
  /\.data\(for:/g,
  /\.data\(from:/g,
  /\.dataTask\(/g,
  /\.bytes\(from:/g,
  /\.bytes\(for:/g,
  /\.upload\(for:/g,
  /\.upload\(from:/g,
  /\.download\(for:/g,
  /\.download\(from:/g,
  /\buploadTask\(/g,
  /\bdownloadTask\(/g,
  /\bwebSocketTask\(/g,
  /\bstreamTask\(/g,
  /\bNWConnection\(\s*(?:to|host)\b/g,
];

// 2 and 3. Calls that can't be wrapped: the enclosing function must ask the gate.
const SCOPED = [
  { re: /\.loadHTMLString\(|\.loadFileURL\(|\bwebView\.load\(|\.load\(URLRequest/, need: /KaonaNetworkGate\./, what: "web view load" },
  { re: /\bWhisperKit\.download\(|\bWhisperKit\(/, need: /KaonaNetworkGate\./, what: "WhisperKit download/load" },
  {
    re: /SFSpeechAudioBufferRecognitionRequest\(\)|SFSpeechURLRecognitionRequest\(/,
    need: /KaonaNetworkGate\.applyRecognitionPolicy\(|KaonaOfflinePolicy\.shared\.allowsNetwork/,
    what: "speech request",
  },
];

function walk(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (entry.name.endsWith(".xcodeproj") || entry.name.endsWith(".xcassets") || entry.name === "scripts") continue;
      walk(full, out);
    } else if (entry.name.endsWith(".swift")) {
      out.push(full);
    }
  }
  return out;
}

// Code part of a line: drops `//` comments outside string literals (good enough for this code base).
function codeOf(line) {
  const trimmed = line.trimStart();
  if (trimmed.startsWith("//")) return "";
  let inString = false;
  for (let i = 0; i < line.length - 1; i++) {
    const c = line[i];
    if (c === "\\") { i++; continue; }
    if (c === '"') inString = !inString;
    if (!inString && c === "/" && line[i + 1] === "/") return line.slice(0, i);
  }
  return line;
}

const indentOf = (line) => line.length - line.trimStart().length;
const DECL = /^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|open|static|class|nonisolated|override|final|mutating|convenience|required)\s+)*(?:func\s|init\s*[(<]|init\?\s*\()/;

// The function (or init) that contains line `idx`: from its declaration to its closing brace.
function scopeOf(lines, idx) {
  const callIndent = indentOf(lines[idx]);
  let start = -1;
  for (let i = idx; i >= 0; i--) {
    if (DECL.test(lines[i]) && (i === idx || indentOf(lines[i]) < callIndent)) { start = i; break; }
  }
  if (start < 0) return lines.slice(Math.max(0, idx - 40), idx + 40).join("\n");
  const declIndent = indentOf(lines[start]);
  let end = lines.length - 1;
  for (let i = start + 1; i < lines.length; i++) {
    if (lines[i].trim().startsWith("}") && indentOf(lines[i]) === declIndent) { end = i; break; }
  }
  return lines.slice(start, end + 1).map(codeOf).join("\n");
}

function whitelisted(rel, code, scope) {
  for (const w of WHITELIST) {
    if (w.file !== rel || !w.match.test(code)) continue;
    if (w.requireInScope && !w.requireInScope.test(scope)) return null;
    return w;
  }
  return null;
}

const violations = [];
const usedWhitelist = new Set();
const filesUsingGate = new Set();
let sendCount = 0;
let scopedCount = 0;

for (const full of walk(iosRoot)) {
  const rel = path.relative(iosRoot, full).split(path.sep).join("/");
  if (rel === GATE_FILE) continue;
  const lines = fs.readFileSync(full, "utf8").split(/\r?\n/);
  if (lines.some((l) => /KaonaNetworkGate\.|KaonaStrictOfflineError/.test(codeOf(l)))) filesUsingGate.add(rel);

  lines.forEach((line, idx) => {
    const code = codeOf(line);
    if (!code.trim()) return;

    let lineFlagged = false;
    for (const re of SEND) {
      re.lastIndex = 0;
      let m;
      while ((m = re.exec(code))) {
        const before = code.slice(0, m.index);
        if (/KaonaNetworkGate\s*$/.test(before)) { sendCount++; continue; }
        const w = whitelisted(rel, code, scopeOf(lines, idx));
        if (w) { usedWhitelist.add(w); continue; }
        if (!lineFlagged) violations.push(`${rel}:${idx + 1}: request sent without KaonaNetworkGate: ${code.trim()}`);
        lineFlagged = true;
      }
    }

    for (const s of SCOPED) {
      if (!s.re.test(code)) continue;
      const scope = scopeOf(lines, idx);
      const w = whitelisted(rel, code, scope);
      if (w) { usedWhitelist.add(w); continue; }
      if (s.need.test(scope)) { scopedCount++; continue; }
      violations.push(`${rel}:${idx + 1}: ${s.what} in a function that never asks KaonaNetworkGate: ${code.trim()}`);
    }
  });
}

// 4. Target membership and generator/pbxproj agreement.
const pbxPath = path.join(iosRoot, "KaonaSpeech.xcodeproj/project.pbxproj");
const pbx = fs.readFileSync(pbxPath, "utf8");
const generator = fs.readFileSync(path.join(iosRoot, "generate_xcodeproj.py"), "utf8");
const template = /pbxproj = """([\s\S]*?)"""/.exec(generator)?.[1];
if (template === undefined) {
  violations.push("generate_xcodeproj.py: pbxproj template not found");
} else if (template.replace(/\r\n/g, "\n") !== pbx.replace(/\r\n/g, "\n")) {
  violations.push("project.pbxproj differs from the template in generate_xcodeproj.py (edit both)");
}

// "A1000050 /* KaonaNetworkGate.swift in Sources (App) */" lists, per target, the files it compiles.
const compiled = new Map(); // file name -> Set of targets
for (const m of pbx.matchAll(/\b[A-Z0-9]{8} \/\* ([\w+.-]+\.swift) in Sources \((\w+)\) \*\/ = \{isa = PBXBuildFile/g)) {
  if (!compiled.has(m[1])) compiled.set(m[1], new Set());
  compiled.get(m[1]).add(m[2]);
}
const gateTargets = compiled.get("KaonaNetworkGate.swift") ?? new Set();
if (gateTargets.size === 0) violations.push("project.pbxproj: KaonaNetworkGate.swift is in no target");
for (const rel of filesUsingGate) {
  const name = path.basename(rel);
  for (const target of compiled.get(name) ?? []) {
    if (!gateTargets.has(target)) {
      violations.push(`${rel} uses KaonaNetworkGate but target ${target} does not compile ${GATE_FILE}`);
    }
  }
}

console.log("=== iOS network gate (strict no-network mode) ===");
console.log(`  requests through KaonaNetworkGate: ${sendCount}`);
console.log(`  web view / WhisperKit / speech calls with a gate check in their function: ${scopedCount}`);
console.log(`  files using the gate: ${filesUsingGate.size}; gate compiled in: ${[...gateTargets].sort().join(", ")}`);
for (const w of usedWhitelist) console.log(`  allowed: ${w.file} (${w.reason})`);
if (violations.length) {
  console.error(`\n✗ ${violations.length} problem(s):`);
  for (const v of violations) console.error("  " + v);
  process.exit(1);
}
console.log("\n✓ every request, web view load and speech request goes through the gate");
