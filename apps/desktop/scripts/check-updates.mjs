// Checks the Ed25519 update signature on the Electron side (electron/update-signature.cjs,
// electron/mac-updater.cjs) and that it matches the engine's format. `npm test` runs it.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import Module, { createRequire } from "node:module";

const require = createRequire(import.meta.url);
// Addresses of the tests: example.com only, never those of a build.
require("../electron/services.cjs").configure({ api: "https://api.example.com", relay: "https://relay.example.com" });
const sig = require("../electron/update-signature.cjs");

// mac-updater.cjs needs electron's app/dialog only when started: stub them.
const realLoad = Module._load;
Module._load = function (request, ...rest) {
  if (request === "electron") return { app: {}, dialog: {} };
  return realLoad.call(this, request, ...rest);
};
const mac = require("../electron/mac-updater.cjs");
Module._load = realLoad;

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

const { privateKey, publicKey } = crypto.generateKeyPairSync("ed25519");
const testKeyHex = publicKey.export({ format: "der", type: "spki" }).subarray(-32).toString("hex");
const sha = crypto.createHash("sha256").update("installer").digest("hex");
const sign = (v, s, key = privateKey) => crypto.sign(null, sig.signedMessage(v, s), key).toString("hex");
const URL_OK = "https://api.example.com/v1/updates/speech/files/Kaona-Flow-2.4.3-darwin-aarch64.zip";

await test("format: kaona-flow-update:v2, suite key, kaona-api speech files", () => {
  assert.equal(
    sig.signedMessage("2.4.3", "A".repeat(64)).toString(),
    `kaona-flow-update:v2:version:2.4.3:sha256:${"a".repeat(64)}`
  );
  assert.equal(sig.UPDATE_PUBLIC_KEY_HEX, "c8a7c653db685cc726c96f31fe07babe3f18496cc2bc57d001874bc354f5389a");
  assert.ok(sig.isSignatureCheckEnabled());
  // Same constants as the engine (engine/update_signature.py).
  const py = fs.readFileSync(new URL("../../../engine/update_signature.py", import.meta.url), "utf8");
  assert.ok(py.includes(`UPDATE_PUBLIC_KEY_HEX = "${sig.UPDATE_PUBLIC_KEY_HEX}"`));
  assert.ok(py.includes(`SIGNED_MESSAGE_PREFIX = "${sig.SIGNED_MESSAGE_PREFIX}"`));
  assert.ok(py.includes(`UPDATE_DOWNLOAD_PATH_PREFIX = "${sig.UPDATE_DOWNLOAD_PATH_PREFIX}"`));
});

await test("signature bound to version, SHA-256 and key", () => {
  const s = sign("2.4.3", sha);
  assert.ok(sig.verifyUpdateSignature({ publicKeyHex: testKeyHex, version: "2.4.3", sha256: sha, signatureHex: `${s}\n` }));
  assert.ok(!sig.verifyUpdateSignature({ publicKeyHex: testKeyHex, version: "2.4.4", sha256: sha, signatureHex: s }));
  assert.ok(!sig.verifyUpdateSignature({ publicKeyHex: testKeyHex, version: "2.4.3", sha256: "0".repeat(64), signatureHex: s }));
  assert.ok(!sig.verifyUpdateSignature({ publicKeyHex: sig.UPDATE_PUBLIC_KEY_HEX, version: "2.4.3", sha256: sha, signatureHex: s }));
  const wheelMsg = Buffer.from(`kaona-wheel-update:v2:version:2.4.3:sha256:${sha}`);
  const wheelSig = crypto.sign(null, wheelMsg, privateKey).toString("hex");
  assert.ok(!sig.verifyUpdateSignature({ publicKeyHex: testKeyHex, version: "2.4.3", sha256: sha, signatureHex: wheelSig }));
});

await test("mac-updater: pinned host, no downgrade", () => {
  assert.ok(mac.isSafeUpdateUrl(URL_OK));
  for (const bad of [
    "https://github.com/x/a.zip",
    "https://objects.githubusercontent.com/a.zip",
    "https://relay.example.com/v1/updates/speech/files/a.zip",
    "http://api.example.com/v1/updates/speech/files/a.zip",
    "https://api.example.com/v1/updates/capture/files/a.zip",
  ]) assert.ok(!mac.isSafeUpdateUrl(bad), bad);
  assert.ok(mac.newerThan("2.4.3", "2.4.2"));
  assert.ok(mac.newerThan("2.10.0", "2.9.9"));
  assert.ok(!mac.newerThan("2.4.2", "2.4.2"));
  assert.ok(!mac.newerThan("2.4.1", "2.4.2"));
});

await test("mac-updater: an installed app ignores KAONA_API and KAONA_UPDATE_AUTO", () => {
  const env = { KAONA_API: "https://evil.test/", KAONA_UPDATE_AUTO: "1" };
  // Installed (process.defaultApp undefined): the pinned host, no automatic acceptance.
  assert.equal(mac.apiBase({ env }), "https://api.example.com");
  assert.equal(mac.devEnv("KAONA_UPDATE_AUTO", { env }), undefined);
  assert.equal(mac.apiBase({ defaultApp: false, env }), "https://api.example.com");
  // Development build (`electron .`): the variables count.
  assert.equal(mac.apiBase({ defaultApp: true, env }), "https://evil.test");
  assert.equal(mac.devEnv("KAONA_UPDATE_AUTO", { defaultApp: true, env }), "1");
  assert.equal(mac.apiBase({ defaultApp: true, env: {} }), "https://api.example.com");
  const src = fs.readFileSync(new URL("../electron/mac-updater.cjs", import.meta.url), "utf8");
  assert.doesNotMatch(src, /process\.env\.KAONA_/, "no direct read of a KAONA_ variable");
  assert.match(src, /devEnv\("KAONA_UPDATE_AUTO"\) === "1"/);
});

await test("mac-updater: missing, malformed or foreign .sig refuses the update", async () => {
  const realFetch = globalThis.fetch;
  const calls = [];
  const serve = (status, body) => async (url, opts) => {
    calls.push([url, opts && opts.redirect]);
    return new Response(body, { status });
  };
  try {
    globalThis.fetch = serve(404, "");
    await assert.rejects(mac.checkPublisherSignature(URL_OK, "2.4.3", sha), /absente/);
    globalThis.fetch = serve(200, "not a signature");
    await assert.rejects(mac.checkPublisherSignature(URL_OK, "2.4.3", sha), /invalide/);
    // Valid for a test key, not for the suite key: refused.
    globalThis.fetch = serve(200, sign("2.4.3", sha));
    await assert.rejects(mac.checkPublisherSignature(URL_OK, "2.4.3", sha), /invalide/);
    globalThis.fetch = serve(200, "a".repeat(5000));
    await assert.rejects(mac.checkPublisherSignature(URL_OK, "2.4.3", sha), /trop longue/);
    await assert.rejects(mac.checkPublisherSignature("https://github.com/a.zip", "2.4.3", sha), /non autorisée/);
  } finally {
    globalThis.fetch = realFetch;
  }
  assert.ok(
    calls.every(([u, r]) => (u === `${URL_OK}.v3.sig` || u === `${URL_OK}.sig`) && r === "error"),
    "only <zip>.v3.sig and <zip>.sig, redirects refused"
  );
});

// v3: the same vectors as engine/tests/test_update_signature.py, made by Node.js with
// another throwaway key (never the suite key), version 2.4.3, SHA-256 of "installer".
const V3_KEY = "c907ac404d9381ac8eb2e234bd89bfc43a3147c8a28a921d1362763986db0f74";
const V3_SIGS = {
  "windows-x86_64": "4d6d0caf8352224a4b32a7c6e8c119872b2ccdde444508b55698cb4c396e7141c768ebcf58a7b7bcc88ca4f20b4ae049a01046fb9c7b34f786f191ab92f75a0e",
  "darwin-aarch64": "a672050c58fbb0dd6ee46633c164a957654aa076a3f5331e8eb441c9c7c24d50681bb4f563523d311014ee0f7c1d42bb9fc71b7cb8b4972d8c2dfb2dc194e50d",
  "linux-x86_64": "eb9bed356ba41b4910e9271b9ed904f68d5f73ad5070bd5d0aec2b79df2a7ca6318a1220ac6c4c0512e5bfdf36920286754c902fe74acbc9532bf37e3452c705",
  "linux-aarch64": "9bfa4fd2999ba0ea283175391bdb74908c8d14ac6c35d3d3516bf7b2afe46990188eac22c002989f1df76765b77cc82574cb5f0465836308dee6eada72c2c809",
};
const V3_KEY_V2_SIG = "0fa88c19568df5f61e586bcad1b816095cafed1a24df742039e86f8785670d3cbbe65b34d06717ce6a12bcb0bd084295343c69fdbafdea234ea99d1ca677db0f";

await test("v3: platform bound, same format and constants as the engine, transition rule", () => {
  assert.equal(
    sig.signedMessageV3("darwin-aarch64", "2.4.3", "A".repeat(64)).toString(),
    `kaona-flow-update:v3:platform:darwin-aarch64:version:2.4.3:sha256:${"a".repeat(64)}`
  );
  assert.deepEqual([...sig.UPDATE_PLATFORMS], ["windows-x86_64", "darwin-aarch64", "linux-x86_64", "linux-aarch64"]);
  assert.equal(sig.MIN_SIGNATURE_VERSION, 2);
  for (const bad of ["linux", "darwin-x86_64", "", undefined]) assert.throws(() => sig.signedMessageV3(bad, "2.4.3", sha));
  assert.equal(sig.signatureV3UrlFor(`${URL_OK}?x=1#f`), `${URL_OK}.v3.sig`);
  assert.ok(mac.isSafeUpdateUrl(sig.signatureV3UrlFor(URL_OK)));
  const py = fs.readFileSync(new URL("../../../engine/update_signature.py", import.meta.url), "utf8");
  assert.ok(py.includes(`SIGNED_MESSAGE_PREFIX_V3 = "${sig.SIGNED_MESSAGE_PREFIX_V3}"`));
  assert.ok(py.includes(`MIN_SIGNATURE_VERSION = ${sig.MIN_SIGNATURE_VERSION}`));
  assert.ok(py.includes(`UPDATE_PLATFORMS = (${sig.UPDATE_PLATFORMS.map((p) => `"${p}"`).join(", ")})`));
  assert.equal(sha, "9c0d294c05fc1d88d698034609bb81c0c69196327594e4c69d2915c80fd9850c");

  const v3 = (platform, signatureHex, extra = {}) =>
    sig.verifyUpdateSignatureV3({ publicKeyHex: V3_KEY, platform, version: "2.4.3", sha256: sha, signatureHex, ...extra });
  for (const [plat, s] of Object.entries(V3_SIGS)) {
    for (const other of sig.UPDATE_PLATFORMS) assert.equal(v3(other, `${s}\n`), other === plat, `${plat} as ${other}`);
  }
  const lin = V3_SIGS["linux-x86_64"];
  assert.ok(!v3("linux-x86_64", lin, { version: "2.4.4" }));
  assert.ok(!v3("linux-x86_64", lin, { sha256: "0".repeat(64) }));
  assert.ok(!v3("linux-x86_64", lin, { publicKeyHex: sig.UPDATE_PUBLIC_KEY_HEX }));
  assert.ok(sig.verifyUpdateSignature({ publicKeyHex: V3_KEY, version: "2.4.3", sha256: sha, signatureHex: V3_KEY_V2_SIG }));
  assert.ok(!v3("linux-x86_64", V3_KEY_V2_SIG), "a v2 signature is not a v3 one");
  assert.ok(!sig.verifyUpdateSignature({ publicKeyHex: V3_KEY, version: "2.4.3", sha256: sha, signatureHex: lin }));

  const rule = (v3Text, v2Text, minVersion) =>
    sig.verifyUpdateSignatures({ publicKeyHex: V3_KEY, platform: "linux-x86_64", version: "2.4.3", sha256: sha, v3Text, v2Text, minVersion });
  assert.equal(rule(lin, null), 3);
  assert.equal(rule(lin, V3_KEY_V2_SIG), 3);
  assert.equal(rule(null, V3_KEY_V2_SIG), 2);
  assert.equal(rule(V3_SIGS["windows-x86_64"], V3_KEY_V2_SIG), 0, "a v3 for another platform refuses, no fallback to v2");
  assert.equal(rule("", V3_KEY_V2_SIG), 0);
  assert.equal(rule(null, null), 0);
  assert.equal(rule(null, V3_KEY_V2_SIG, 3), 0, "v2 alone refused once the minimum is 3");
  assert.equal(rule(lin, null, 3), 3);
});

await test("mac-updater: <zip>.v3.sig for darwin-aarch64 first, <zip>.sig only when it is absent", async () => {
  const realFetch = globalThis.fetch;
  const realKey = sig.UPDATE_PUBLIC_KEY_HEX;
  const sign3 = (platform) => crypto.sign(null, sig.signedMessageV3(platform, "2.4.3", sha), privateKey).toString("hex");
  let calls = [];
  const serve = (files) => async (url, opts) => {
    calls.push(url);
    assert.equal(opts && opts.redirect, "error");
    const v = files[url];
    return typeof v === "number" ? new Response("", { status: v }) : v === undefined ? new Response("", { status: 404 }) : new Response(v, { status: 200 });
  };
  const run = (files) => {
    calls = [];
    globalThis.fetch = serve(files);
    return mac.checkPublisherSignature(URL_OK, "2.4.3", sha);
  };
  try {
    // The test key stands in for the suite key (mac-updater reads sig.UPDATE_PUBLIC_KEY_HEX at each check).
    sig.UPDATE_PUBLIC_KEY_HEX = testKeyHex;
    assert.equal(await run({ [`${URL_OK}.v3.sig`]: sign3("darwin-aarch64") }), 3);
    assert.deepEqual(calls, [`${URL_OK}.v3.sig`], "v2 not even fetched");
    assert.equal(await run({ [`${URL_OK}.sig`]: sign("2.4.3", sha) }), 2);
    assert.deepEqual(calls, [`${URL_OK}.v3.sig`, `${URL_OK}.sig`]);
    await assert.rejects(run({ [`${URL_OK}.v3.sig`]: sign3("linux-x86_64"), [`${URL_OK}.sig`]: sign("2.4.3", sha) }), /invalide/);
    await assert.rejects(run({ [`${URL_OK}.v3.sig`]: 500, [`${URL_OK}.sig`]: sign("2.4.3", sha) }), /illisible \(HTTP 500\)/);
    assert.deepEqual(calls, [`${URL_OK}.v3.sig`], "no fallback after a server error");
    const good = sign3("darwin-aarch64");
    const tampered = good.slice(0, 10) + (good[10] === "0" ? "1" : "0") + good.slice(11);
    await assert.rejects(run({ [`${URL_OK}.v3.sig`]: tampered }), /invalide/);
  } finally {
    globalThis.fetch = realFetch;
    sig.UPDATE_PUBLIC_KEY_HEX = realKey;
  }
});

await test("sign-update.mjs writes <installer>.v3.sig next to <installer>.sig (in-memory test key)", async () => {
  const signer = await import("./sign-update.mjs");
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-sig-test-"));
  try {
    const file = path.join(tmp, "Kaona-Flow-2.4.3-linux-x86_64.deb");
    fs.writeFileSync(file, "installer");
    assert.equal(signer.signInstaller(file, privateKey, "2.4.3"), `${file}.sig`);
    assert.equal(signer.signInstallerV3(file, privateKey, "2.4.3", "linux-x86_64"), `${file}.v3.sig`);
    for (const f of [`${file}.sig`, `${file}.v3.sig`]) assert.match(fs.readFileSync(f, "utf8"), /^[a-f0-9]{128}\n$/);
    assert.ok(signer.verifyInstaller(file, "2.4.3", testKeyHex));
    assert.ok(signer.verifyInstallerV3(file, "2.4.3", "linux-x86_64", testKeyHex));
    assert.ok(!signer.verifyInstallerV3(file, "2.4.3", "linux-aarch64", testKeyHex));
    assert.ok(!signer.verifyInstallerV3(file, "2.4.3", "linux-x86_64"), "suite key by default");
    assert.throws(() => signer.signInstallerV3(file, privateKey, "2.4.3", "linux"), /invalid platform/);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

await test("publish scripts sign (v2 and v3) and upload the .sig before the manifest", async () => {
  const platforms = {
    "../../../installer/publish_win_update.mjs": "platform: PLATFORM",
    "../../../installer/publish_linux_update.mjs": "platform: PLATFORM",
    "../../macos/publish-update.mjs": 'platform: "darwin-aarch64"',
  };
  for (const [f, platformArg] of Object.entries(platforms)) {
    const src = fs.readFileSync(new URL(f, import.meta.url), "utf8");
    const signAt = src.indexOf("signAndUploadSignature(");
    assert.ok(signAt > 0, `${f}: no signature`);
    const uploadAt = src.indexOf("uploadFileOverSsh({");
    assert.ok(uploadAt > 0 && signAt < uploadAt, `${f}: signature after the artifact upload`);
    assert.ok(signAt < src.indexOf("/manifest`"), `${f}: signature after the manifest`);
    assert.ok(src.slice(signAt, signAt + 200).includes(platformArg), `${f}: v3 platform not passed`);
  }
  assert.match(fs.readFileSync(new URL("../../../installer/publish_win_update.mjs", import.meta.url), "utf8"), /const PLATFORM = "windows-x86_64";/);
  const up = await import("../../../installer/update-sig.mjs");
  assert.deepEqual(up.signatureFiles("a/b.deb"), [[".sig", "a/b.deb.sig"], [".v3.sig", "a/b.deb.v3.sig"]]);
  for (const p of sig.UPDATE_PLATFORMS) assert.equal(up.assertUpdatePlatform(p), p);
  for (const bad of ["linux-x86_64-deb", "darwin-x86_64", "", undefined]) assert.throws(() => up.assertUpdatePlatform(bad), /inconnue/);
  assert.throws(() => up.signAndUploadSignature({ appKey: "speech", artifactPath: "x", name: "x", version: "2.4.3", token: "t", ssh: { host: "n", api: "http://127.0.0.1:1" } }), /inconnue/);
  const upSrc = fs.readFileSync(new URL("../../../installer/update-sig.mjs", import.meta.url), "utf8");
  assert.match(upSrc, /"--platform", platform/);
});

await test("publish-update.mjs refuses a macOS archive without a stapled notarization ticket", async () => {
  const { assertNotarizedMacArchive, zipEntries } = await import("../../macos/notarized-archive.mjs");
  // Minimal zip (stored entries, local headers + central directory), as ditto -c -k writes them.
  const makeZip = (entries) => {
    const locals = [];
    const centrals = [];
    let offset = 0;
    for (const [name, body] of entries) {
      const n = Buffer.from(name, "utf8");
      const data = Buffer.from(body);
      const lh = Buffer.alloc(30);
      lh.writeUInt32LE(0x04034b50, 0);
      lh.writeUInt32LE(data.length, 18);
      lh.writeUInt32LE(data.length, 22);
      lh.writeUInt16LE(n.length, 26);
      const ch = Buffer.alloc(46);
      ch.writeUInt32LE(0x02014b50, 0);
      ch.writeUInt32LE(data.length, 20);
      ch.writeUInt32LE(data.length, 24);
      ch.writeUInt16LE(n.length, 28);
      ch.writeUInt32LE(offset, 42);
      locals.push(lh, n, data);
      centrals.push(ch, n);
      offset += 30 + n.length + data.length;
    }
    const cd = Buffer.concat(centrals);
    const eocd = Buffer.alloc(22);
    eocd.writeUInt32LE(0x06054b50, 0);
    eocd.writeUInt16LE(entries.length, 8);
    eocd.writeUInt16LE(entries.length, 10);
    eocd.writeUInt32LE(cd.length, 12);
    eocd.writeUInt32LE(offset, 16);
    return Buffer.concat([...locals, cd, eocd]);
  };
  const A = "Kaona Speech.app";
  const signed = [
    [`${A}/`, ""],
    [`${A}/Contents/Info.plist`, "<plist/>"],
    [`${A}/Contents/_CodeSignature/CodeResources`, "<plist/>"],
    [`__MACOSX/${A}/._Info.plist`, "x"],
  ];
  const stapled = [...signed, [`${A}/Contents/CodeResources`, "ticket"]];
  const NAME = "Kaona-Flow-2.6.1-darwin-aarch64.zip";
  assert.deepEqual(zipEntries(makeZip(stapled)).map((e) => e.name), stapled.map(([n]) => n));
  assert.equal(assertNotarizedMacArchive(makeZip(stapled), NAME), A);
  assert.throws(() => assertNotarizedMacArchive(makeZip(signed), NAME), /aucun ticket de notarisation/);
  assert.throws(
    () => assertNotarizedMacArchive(makeZip(stapled), "Kaona-Flow-2.6.1-darwin-aarch64-ARCHIVE-DE-TEST-NE-PAS-PUBLIER.zip"),
    /archive de test/
  );
  assert.throws(() => assertNotarizedMacArchive(makeZip(stapled.filter(([n]) => !n.includes("_CodeSignature"))), NAME), /pas signée/);
  assert.throws(() => assertNotarizedMacArchive(makeZip([...stapled, ["Other.app/Contents/CodeResources", "t"]]), NAME), /une seule \.app/);
  assert.throws(() => assertNotarizedMacArchive(makeZip([...stapled, ["install.sh", "#!/bin/sh"]]), NAME), /inattendu/);
  assert.throws(() => assertNotarizedMacArchive(Buffer.from("not a zip"), NAME), /illisible/);
  // The script checks the archive before anything is signed or sent.
  const src = fs.readFileSync(new URL("../../macos/publish-update.mjs", import.meta.url), "utf8");
  const at = src.indexOf("assertNotarizedMacArchive(data");
  assert.ok(at > 0 && at < src.indexOf("signAndUploadSignature("), "archive checked before signing");
  // release_mac.command: no "ZIP OK" without notarization, the test archive carries the mark.
  const cmd = fs.readFileSync(new URL("../../macos/release_mac.command", import.meta.url), "utf8");
  assert.equal((cmd.match(/echo "ZIP OK/g) || []).length, 1, "ZIP OK only after sign-notarize-macos.sh");
  assert.match(cmd, /RELEASE ECHEC : profil notarytool absent/);
  assert.match(cmd, /KAONA_ALLOW_UNNOTARIZED:-\}" = "1"/);
  assert.match(cmd, /ARCHIVE-DE-TEST-NE-PAS-PUBLIER\.zip/);
  // The App Store Connect key ID has no default: it comes from the Mac (ASC_KEY_ID).
  const notarize = fs.readFileSync(new URL("./sign-notarize-macos.sh", import.meta.url), "utf8");
  for (const s of [cmd, notarize]) assert.doesNotMatch(s, /ASC_KEY_ID:-[A-Za-z0-9]/, "no default App Store Connect key ID");
  assert.match(cmd, /RELEASE ECHEC : ASC_KEY_ID manquant/);
  assert.match(notarize, /ASC_KEY_ID manquant/);
});

await test("mac-updater: the app is replaced by two renames, never two apps or none", () => {
  // Same cases as kaona-capture scripts/check.mts § 41.4 (swapBundle, sweepLeftovers).
  const fakeFs = (entries, failRm = []) => {
    const files = new Map(Object.entries(entries));
    return {
      files,
      renameSync: (from, to) => {
        if (!files.has(from)) throw Object.assign(new Error(`ENOENT ${from}`), { code: "ENOENT" });
        files.set(to, files.get(from));
        files.delete(from);
      },
      rmSync: (q) => {
        if (failRm.includes(q)) throw Object.assign(new Error("busy"), { code: "EBUSY" });
        for (const k of [...files.keys()]) if (k === q || k.startsWith(q + "/")) files.delete(k);
      },
      readdirSync: (dir) => [
        ...new Set([...files.keys()].filter((k) => k.startsWith(dir + "/")).map((k) => k.slice(dir.length + 1).split("/")[0])),
      ],
    };
  };
  const T = "/Applications/Kaona Speech.app";
  const F = "/tmp/kaona-update-x/x/Kaona Speech.app";
  const leftovers = (fsx) => [...fsx.files.keys()].filter((q) => q !== T && q.startsWith("/Applications/"));
  const ditto = (fsx) => (cmd, [from, to]) => {
    assert.equal(cmd, "/usr/bin/ditto");
    fsx.files.set(to, fsx.files.get(from));
  };

  let f1 = fakeFs({ [T]: "2.6.0", [F]: "2.6.1" });
  const verified = [];
  let r = mac.swapBundle({ fresh: F, target: T, now: 7, fsx: f1, exec: ditto(f1), verify: (dir) => (verified.push(dir), true) });
  assert.equal(f1.files.get(T), "2.6.1", "the new version is in place");
  assert.deepEqual(leftovers(f1), [], "no old app, no staging folder left in /Applications");
  assert.equal(r.oldRemoved, true);
  assert.deepEqual(verified, ["/Applications/.Kaona Speech.app.new-7/Kaona Speech.app"], "signature checked on a copy still named .app");

  // The old app cannot be deleted yet: the swap holds, the delete waits for the next start.
  f1 = fakeFs({ [T]: "2.6.0", [F]: "2.6.1" }, [`${T}.old-8`]);
  r = mac.swapBundle({ fresh: F, target: T, now: 8, fsx: f1, exec: ditto(f1), verify: () => true });
  assert.equal(f1.files.get(T), "2.6.1");
  assert.equal(r.oldRemoved, false);
  assert.equal(mac.sweepLeftovers(T, { fsx: { ...f1, rmSync: (q) => f1.files.delete(q) } }), 1, "removed at the next start");
  assert.deepEqual(leftovers(f1), []);

  // Incomplete copy: the running app is untouched.
  f1 = fakeFs({ [T]: "2.6.0", [F]: "2.6.1" });
  assert.throws(() => mac.swapBundle({ fresh: F, target: T, now: 9, fsx: f1, exec: ditto(f1), verify: () => false }), /incomplète/);
  assert.equal(f1.files.get(T), "2.6.0");
  assert.deepEqual(leftovers(f1), []);

  // The second rename fails: the old app is put back.
  f1 = fakeFs({ [T]: "2.6.0", [F]: "2.6.1" });
  const realRename = f1.renameSync;
  let n = 0;
  f1.renameSync = (from, to) => {
    if (++n === 2) throw new Error("EIO");
    realRename(from, to);
  };
  assert.throws(() => mac.swapBundle({ fresh: F, target: T, now: 11, fsx: f1, exec: ditto(f1), verify: () => true }), /EIO/);
  assert.equal(f1.files.get(T), "2.6.0", "rolled back");
  assert.deepEqual(leftovers(f1), []);

  // Protected folder: nothing touched, the reason goes to the log, no elevation.
  f1 = fakeFs({ [T]: "2.6.0", [F]: "2.6.1" });
  const lines = [];
  const denied = () => {
    throw Object.assign(new Error("ditto: Permission denied"), { status: 1 });
  };
  assert.throws(() => mac.swapBundle({ fresh: F, target: T, now: 10, fsx: f1, exec: denied, log: (m) => lines.push(m) }), /protégé/);
  assert.equal(f1.files.get(T), "2.6.0");
  assert.match(lines.join("\n"), /droits insuffisants/);

  const updSrc = fs.readFileSync(new URL("../electron/mac-updater.cjs", import.meta.url), "utf8");
  assert.doesNotMatch(updSrc, /administrator privileges|osascript/, "no privilege elevation");
  assert.match(updSrc, /sweepLeftovers\(bundlePath\(\), \{ log \}\)/, "leftovers swept at start");
  assert.match(updSrc, /verify: \(dir\) => teamOf\(dir\) === TEAM_ID/, "the staged copy is checked with the Team ID");
});

await test("automatic network work starts after the app opens, within 30 seconds", () => {
  const s = require("../electron/after-startup.cjs");
  assert.equal(s.STARTUP_SETTLE_MAX_MS, 30 * 1000);
  for (const ms of [s.UPDATE_CHECK_AFTER_MS, s.ACCOUNT_SYNC_AFTER_MS, s.CLIPBOARD_POLL_AFTER_MS]) {
    assert.ok(ms > 0 && ms <= s.STARTUP_SETTLE_MAX_MS, String(ms));
  }
  // Never an immediate call, delay capped, cancel works.
  let delay = -1, ran = 0, cleared = null;
  const cancel = s.afterStartup(() => ran++, s.UPDATE_CHECK_AFTER_MS, (_f, ms) => { delay = ms; return 7; }, (id) => { cleared = id; });
  assert.equal(delay, s.UPDATE_CHECK_AFTER_MS);
  assert.equal(ran, 0);
  s.afterStartup(() => {}, 10 * 60 * 1000, (_f, ms) => { delay = ms; return 1; });
  assert.equal(delay, s.STARTUP_SETTLE_MAX_MS);
  cancel();
  assert.equal(cleared, 7);
  const src = (f) => fs.readFileSync(new URL(`../electron/${f}`, import.meta.url), "utf8");
  // The first automatic update check and the Clipboard cloud poll both go through afterStartup.
  assert.ok(src("mac-updater.cjs").includes("afterStartup(run, UPDATE_CHECK_AFTER_MS)"));
  const clip = src("kaona-clipboard.cjs");
  const at = clip.indexOf("function startCloudRelayPolling");
  assert.ok(at > 0 && clip.slice(at, at + 900).includes("CLIPBOARD_POLL_AFTER_MS"));
  // The window's update check (Windows, Linux) too, with the same limits as the electron side.
  const dash = fs.readFileSync(new URL("../src/components/Dashboard.tsx", import.meta.url), "utf8");
  assert.ok(dash.includes("afterStartup(run, UPDATE_CHECK_AFTER_MS)"));
  const ts = fs.readFileSync(new URL("../src/afterStartup.ts", import.meta.url), "utf8");
  assert.ok(ts.includes("STARTUP_SETTLE_MAX_MS = " + s.STARTUP_SETTLE_MAX_MS / 1000 + " * 1000"));
  assert.ok(ts.includes("UPDATE_CHECK_AFTER_MS = " + s.UPDATE_CHECK_AFTER_MS / 1000 + " * 1000"));
  // The engine's Kaona ID sync has the same limits (engine/sync/after_startup.py).
  const py = fs.readFileSync(new URL("../../../engine/sync/after_startup.py", import.meta.url), "utf8");
  assert.ok(py.includes("STARTUP_SETTLE_MAX_SEC = " + s.STARTUP_SETTLE_MAX_MS / 1000));
  assert.ok(py.includes("ACCOUNT_SYNC_AFTER_SEC = " + s.ACCOUNT_SYNC_AFTER_MS / 1000));
});

await test("no address configured: no download is trusted and no update server is asked", async () => {
  const services = require("../electron/services.cjs");
  services.configure({});
  try {
    assert.ok(!mac.isSafeUpdateUrl(URL_OK));
    assert.equal(mac.apiBase({}), "");
    assert.equal(await mac.check("speech", "1.0.0", async () => false), null);
  } finally {
    services.configure({ api: "https://api.example.com", relay: "https://relay.example.com" });
  }
});

console.log(`\n${passed}/13 passed.`);
