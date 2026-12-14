// app.asar + Electron fuses on every OS (scripts/pack-app.mjs), and where the builds call it.
// `npm test` runs it. The macOS half (Info.plist, codesign) only runs on a Mac: here its
// settings and its place in apps/macos/build_full_app.sh are checked.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createPackageWithOptions, getRawHeader } from "@electron/asar";
import { FuseV1Options } from "@electron/fuses";
import crypto from "node:crypto";
import { FUSES, fusesFor, asarHeaderHash } from "./pack-app.mjs";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const repo = path.resolve(root, "../..");
let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  ✓ ${name}`);
}

console.log("=== app.asar and fuses ===\n");

await test("Windows and Linux: fuses unchanged, asar integrity off", () => {
  for (const exe of ["C:/Program Files/Kaona Flow/Kaona Flow.exe", "/opt/Kaona Speech/kaona-speech"]) {
    assert.equal(fusesFor(exe), FUSES, exe);
  }
  assert.equal(FUSES[FuseV1Options.EnableEmbeddedAsarIntegrityValidation], false);
  assert.equal(FUSES[FuseV1Options.RunAsNode], false);
  assert.equal(FUSES[FuseV1Options.OnlyLoadAppFromAsar], true);
});

await test("macOS (.app): asar integrity on, bundle re-signed ad hoc, the rest as elsewhere", () => {
  const mac = fusesFor("/Users/x/kaona-flow/apps/macos/build/Kaona Speech.app");
  assert.equal(mac[FuseV1Options.EnableEmbeddedAsarIntegrityValidation], true);
  assert.equal(mac.resetAdHocDarwinSignature, true);
  for (const k of Object.keys(FUSES)) {
    if (Number(k) === FuseV1Options.EnableEmbeddedAsarIntegrityValidation) continue;
    assert.equal(mac[k], FUSES[k], `fuse ${k}`);
  }
  assert.equal(fusesFor("/x/Kaona Speech.app/")[FuseV1Options.EnableEmbeddedAsarIntegrityValidation], true, "trailing slash");
});

await test("integrity hash: SHA-256 of the archive header (Electron's ElectronAsarIntegrity)", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-pack-"));
  try {
    fs.mkdirSync(path.join(dir, "app"));
    fs.writeFileSync(path.join(dir, "app", "package.json"), "{}");
    const asar = path.join(dir, "app.asar");
    await createPackageWithOptions(path.join(dir, "app"), asar, {});
    const want = crypto.createHash("sha256").update(getRawHeader(asar).headerString).digest("hex");
    assert.equal(asarHeaderHash(asar), want);
    assert.match(want, /^[0-9a-f]{64}$/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

await test("build_full_app.sh: packs after the last Info.plist edit, verifies, then signs", () => {
  const sh = fs.readFileSync(path.join(repo, "apps/macos/build_full_app.sh"), "utf8");
  const pack = sh.indexOf('node scripts/pack-app.mjs pack "$RES" "$APP"');
  const verify = sh.indexOf('node scripts/pack-app.mjs verify "$RES" "$APP"');
  const lastPlist = sh.lastIndexOf('plutil -replace');
  const sign = sh.indexOf("codesign --force");
  assert.ok(pack > 0 && verify > pack, "pack then verify");
  assert.ok(pack > lastPlist, "after the last Info.plist edit (the integrity entry would be lost)");
  assert.ok(sign > verify, "before codesign");
  assert.ok(sh.slice(verify, sign).includes('[ -f "$RES/app.asar" ]'), "stops when app.asar is missing");
  assert.ok(pack > sh.indexOf('cp -R "$DESK/electron" "$DESK/dist" "$RES/app/"'), "after the app is staged");
});

await test("uv installs the engine with an allow-listed environment", async () => {
  const { createRequire } = await import("node:module");
  const { uvSafeEnv } = createRequire(import.meta.url)("../electron/uv-env.cjs");
  const env = uvSafeEnv(
    { UV_PYTHON_INSTALL_DIR: "/x/python", UV_PYTHON_PREFERENCE: "only-managed" },
    {
      HOME: "/home/u", PATH: "/usr/bin", XDG_CACHE_HOME: "/home/u/.cache", HTTPS_PROXY: "http://p:3128",
      https_proxy: "http://p:3128", SystemRoot: "C:\\Windows", LOCALAPPDATA: "C:\\L",
      UV_INDEX_URL: "https://evil", UV_EXTRA_INDEX_URL: "https://evil", UV_DEFAULT_INDEX: "https://evil",
      UV_PYTHON_INSTALL_MIRROR: "https://evil", UV_PYTHON_INSTALL_DIR: "/evil", PIP_INDEX_URL: "https://evil",
      SSL_CERT_FILE: "/evil.pem", SSL_CERT_DIR: "/evil", PYTHONPATH: "/evil", NODE_OPTIONS: "--require /evil",
      LD_PRELOAD: "/evil.so", DYLD_INSERT_LIBRARIES: "/evil.dylib", REQUESTS_CA_BUNDLE: "/evil.pem",
    }
  );
  for (const k of ["HOME", "PATH", "XDG_CACHE_HOME", "HTTPS_PROXY", "https_proxy", "SystemRoot", "LOCALAPPDATA"]) {
    assert.ok(k in env, `${k} kept`);
  }
  for (const k of ["UV_INDEX_URL", "UV_EXTRA_INDEX_URL", "UV_DEFAULT_INDEX", "UV_PYTHON_INSTALL_MIRROR", "PIP_INDEX_URL",
    "SSL_CERT_FILE", "SSL_CERT_DIR", "PYTHONPATH", "NODE_OPTIONS", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES", "REQUESTS_CA_BUNDLE"]) {
    assert.ok(!(k in env), `${k} dropped`);
  }
  assert.equal(env.UV_PYTHON_INSTALL_DIR, "/x/python", "our values win");
  assert.equal(env.UV_NO_CONFIG, "1");
  const main = fs.readFileSync(path.join(root, "electron/main.cjs"), "utf8");
  assert.equal((main.match(/uvSafeEnv\(/g) || []).length, 2, "Mac/Linux and Windows engine installs");
  assert.ok(!/\.\.\.process\.env,\s*UV_PYTHON/.test(main), "no ...process.env for uv");
});

console.log(`\n${passed}/${passed} passed.`);
