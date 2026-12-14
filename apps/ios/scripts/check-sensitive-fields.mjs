#!/usr/bin/env node
// Static check for password fields on iOS: dictations and typing in a password or one-time-code field never
// reach the history, the memory, Kaona ID sync, the clipboard, auto-learn or the AI context, as on
// Android (EditorInfo password variations, node.isPassword) and on the desktop (IsPassword,
// AXSecureTextField).
//
// It fails (exit 1) when one of these rules is no longer visible in the sources:
//   1. KaonaSharedConfig.isSensitiveInputField treats secure entry and the content types
//      password, new-password and one-time-code (UITextContentType raw values) as sensitive;
//   2. the keyboard computes it from the proxy before the fast typing path can return;
//   3. every persistCursorContextForCrossProcess call of the keyboard says whether the field is
//      sensitive, and the dictation request tells the app ("sensitive");
//   4. auto-learn, manual learning and voice edit refuse a sensitive field;
//   5. the app reads the flag in deliverFinalDictationResult before it writes any history, and
//      the sensitive branch writes neither history, memory, note, clipboard nor sync.
//
// What it cannot prove: that the app builds (Xcode, on the Mac) or how a given host app tags its
// fields. Usage: node apps/ios/scripts/check-sensitive-fields.mjs

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const iosRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const read = (rel) => fs.readFileSync(path.join(iosRoot, rel), "utf8").replace(/\r\n/g, "\n");

const shared = read("Shared/KaonaSharedConfig.swift");
const keyboard = read("KaonaSpeechKeyboard/KeyboardViewController.swift");
const daemon = read("KaonaSpeechApp/FlowAudioDaemon.swift");

const failures = [];
const check = (ok, msg) => {
  if (!ok) failures.push(msg);
};

/** Body of `func name(` in src, braces balanced (strings with braces are rare enough here). */
function funcBody(src, name) {
  const start = src.search(new RegExp(`func ${name}\\(`));
  if (start < 0) return null;
  const open = src.indexOf("{", src.indexOf(")", start));
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}" && --depth === 0) return src.slice(open, i + 1);
  }
  return null;
}

// 1. The rule itself, then a table run against the cases it lists.
const rule = funcBody(shared, "isSensitiveInputField");
check(rule, "KaonaSharedConfig.isSensitiveInputField is missing");
if (rule) {
  check(/isSecureTextEntry == true\s*\{\s*return true/.test(rule), "isSensitiveInputField: secure entry must be sensitive");
  const caseLine = rule.match(/case ([^:]+):\s*return true/);
  const listed = caseLine ? [...caseLine[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]) : [];
  const isSensitive = (secure, ct) => secure === true || listed.includes(ct ?? "");
  const table = [
    [true, null, true],
    [false, "password", true], // UITextContentType.password
    [false, "new-password", true], // .newPassword
    [false, "one-time-code", true], // .oneTimeCode
    [null, "username", false],
    [false, "emailAddress", false],
    [null, null, false],
  ];
  for (const [secure, ct, want] of table) {
    check(isSensitive(secure, ct) === want, `isSensitiveInputField(${secure}, ${ct}) should be ${want}`);
  }
}
const persist = funcBody(shared, "persistCursorContextForCrossProcess");
check(
  persist && /dictationTargetIsSensitiveField = sensitive/.test(persist) && /sensitive \? "" : before/.test(persist),
  "persistCursorContextForCrossProcess must store the flag and drop the context of a sensitive field"
);

// 2. Keyboard: traits read before the fast path.
const sync = funcBody(keyboard, "syncFromHostProxy");
check(sync, "KeyboardSessionCoordinator.syncFromHostProxy is missing");
if (sync) {
  const ruleAt = sync.indexOf("isSensitiveInputField(");
  const fastAt = sync.indexOf("elapsedSinceKeystroke < 0.28");
  check(ruleAt >= 0 && fastAt >= 0 && ruleAt < fastAt, "syncFromHostProxy: sensitivity must be computed before the fast typing path");
  check(/kaonaContentTypeRaw\(of: proxy\)/.test(sync.slice(0, fastAt)), "syncFromHostProxy: textContentType must be part of the rule");
  const rawHelper = funcBody(keyboard, "kaonaContentTypeRaw");
  check(rawHelper && /proxy\.textContentType/.test(rawHelper) && /rawValue/.test(rawHelper), "kaonaContentTypeRaw must read textContentType");
}
check(/proxyIsSensitiveField = \{/.test(keyboard), "KeyboardViewController must give the coordinator proxyIsSensitiveField");

// 3. Every context handed to the app says whether the field is sensitive.
const persistCalls = [...keyboard.matchAll(/persistCursorContextForCrossProcess\(([^\n]*)\)/g)];
check(persistCalls.length > 0, "no persistCursorContextForCrossProcess call found in the keyboard");
for (const m of persistCalls) {
  check(/sensitive: isSensitiveFieldNow/.test(m[1]), `keyboard context without the sensitive flag: ${m[0]}`);
}
const trigger = funcBody(keyboard, "triggerVoiceAction");
check(trigger && /"sensitive": sensitiveTarget \? "1" : "0"/.test(trigger), "triggerVoiceAction must send \"sensitive\" to the app");
check(trigger && /"before_text": sensitiveTarget \? ""/.test(trigger), "triggerVoiceAction must not send the context of a sensitive field");

// 4. Learning and voice edit.
for (const name of [
  "acceptAutoLearnCandidate",
  "proposeManualDictionaryLearn",
  "schedulePostDictationAutoLearnCheck",
  "prepareColdDirectVoiceEdit",
  "startDirectVoiceEdit",
  "beginLiveFieldStreamIfEligible",
]) {
  const body = funcBody(keyboard, name);
  check(body && /isSensitiveFieldNow|currentIsSecureField/.test(body), `${name} must refuse a sensitive field`);
}
check(
  /set \{ lastInjectedSnapshotStorage = \(newValue\.isEmpty \|\| isSensitiveFieldNow\)/.test(keyboard),
  "lastInjectedSnapshot must not keep what went into a sensitive field"
);

// 5. The app.
const deliver = funcBody(daemon, "deliverFinalDictationResult");
check(deliver, "FlowAudioDaemon.deliverFinalDictationResult is missing");
if (deliver) {
  const flagAt = deliver.indexOf("dictationTargetIsSensitiveField");
  const histAt = deliver.indexOf("history.insert");
  check(flagAt >= 0 && histAt > flagAt, "deliverFinalDictationResult must read the flag before writing history");
  check(/deliverSensitiveFieldDictation\([^)]*\)\s*return/.test(deliver), "the sensitive branch must return early");
}
const sensitiveBranch = funcBody(daemon, "deliverSensitiveFieldDictation");
check(sensitiveBranch, "FlowAudioDaemon.deliverSensitiveFieldDictation is missing");
if (sensitiveBranch) {
  for (const [re, what] of [
    [/history|savedHistory/, "history"],
    [/KaonaMemoryEngine/, "memory"],
    [/saveVoiceNote/, "notes"],
    [/UIPasteboard/, "clipboard"],
    [/syncAll|enqueueMutation|pushPendingCloud/, "Kaona ID sync"],
  ]) {
    check(!re.test(sensitiveBranch), `deliverSensitiveFieldDictation must not touch ${what}`);
  }
  check(/pendingInjection = /.test(sensitiveBranch), "deliverSensitiveFieldDictation must still hand the text to the keyboard");
}
check(/json\["sensitive"\] as\? String\) == "1"/.test(daemon), "the app must read \"sensitive\" from the keyboard's request");

if (failures.length) {
  console.error(`check-sensitive-fields: ${failures.length} problem(s)`);
  for (const f of failures) console.error(` - ${f}`);
  process.exit(1);
}
console.log("check-sensitive-fields: OK (iOS keyboard and app)");
