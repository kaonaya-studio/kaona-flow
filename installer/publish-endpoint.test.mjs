// node --test installer/publish-endpoint.test.mjs: the address Flow's publication scripts choose.
// Same cases as kaona-capture/scripts/publish-endpoint.test.mjs, plus a dry run of the three scripts.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  PUBLIC_API,
  parseAdminUrl,
  resolvePublishTarget,
  resolveUpdatesToken,
  resolveSshUpload,
  appTokenNames,
  sharedTokenWarning,
  missingTokenMessage,
  isDryRun,
  describeTarget,
} from "./publish-endpoint.mjs";

const ADMIN = "https://admin.example.net";
const here = path.dirname(fileURLToPath(import.meta.url));
// No file of the machine running the tests may decide a result.
const noFile = () => "";
const files = (map) => (file) => map[path.basename(file)] || "";
const target = (env, options) => resolvePublishTarget(env, { readFile: noFile, ...options });

test("without KAONA_API_ADMIN_URL: public address, as before", () => {
  assert.deepEqual(target({}), { base: PUBLIC_API, via: "public", readBase: PUBLIC_API });
  assert.equal(target({ KAONA_API_ADMIN_URL: "" }).via, "public", "empty = unset");
  assert.equal(target({ KAONA_API_ADMIN_URL: "   " }).via, "public", "blank = unset");
});

test("the old public-address variables still apply", () => {
  assert.equal(target({ KAONA_API_URL: "https://x.example/" }).base, "https://x.example");
  assert.equal(target({ KAONA_API: "https://y.example" }, { legacyVar: "KAONA_API" }).base, "https://y.example");
  assert.equal(target({ KAONA_API: "https://y.example" }).base, PUBLIC_API, "each script its own variable");
});

test("KAONA_API_ADMIN_URL set: every PUT goes to the admin address, reads stay public", () => {
  const t = target({ KAONA_API_ADMIN_URL: ADMIN, KAONA_API_URL: "https://x.example" });
  assert.deepEqual(t, { base: ADMIN, via: "admin", readBase: "https://x.example" });
  assert.equal(target({ KAONA_API_ADMIN_URL: `${ADMIN}/` }).base, ADMIN, "trailing slash removed");
  assert.equal(target({ KAONA_API_ADMIN_URL: ` ${ADMIN} ` }).base, ADMIN, "spaces trimmed");
  assert.equal(parseAdminUrl("http://127.0.0.1:8443"), "http://127.0.0.1:8443", "http allowed on loopback only");
  assert.equal(parseAdminUrl("http://localhost:8443/"), "http://localhost:8443");
});

test("an unusable admin address is refused, never replaced by the public address", () => {
  for (const bad of [
    "http://admin.example.net", // token in clear text on the network
    "https://user:pass@admin.example.net",
    "https://admin.example.net/v1/updates",
    "https://admin.example.net/?x=1",
    "ftp://admin.example.net",
    "admin-host:8443",
    "pas une adresse",
  ]) {
    assert.throws(() => target({ KAONA_API_ADMIN_URL: bad }), /KAONA_API_ADMIN_URL/, bad);
  }
});

test("admin address: the variable first, then the file named by KAONA_API_ADMIN_URL_FILE", () => {
  const readFile = files({ "admin-url.txt": `﻿${ADMIN}\r\n` });
  const fileEnv = { KAONA_API_ADMIN_URL_FILE: "/secrets/admin-url.txt" };
  assert.deepEqual(resolvePublishTarget(fileEnv, { readFile }), { base: ADMIN, via: "admin", readBase: PUBLIC_API });
  assert.equal(resolvePublishTarget({ ...fileEnv, KAONA_API_ADMIN_URL: "http://127.0.0.1:8443" }, { readFile }).base, "http://127.0.0.1:8443");
  assert.throws(() => resolvePublishTarget(fileEnv, { readFile: files({ "admin-url.txt": "admin-host:8443" }) }), /KAONA_API_ADMIN_URL/);
  let read = 0;
  assert.equal(resolvePublishTarget({}, { readFile: () => (read++, ADMIN) }).via, "public", "no file by default");
  assert.equal(read, 0, "nothing read without KAONA_API_ADMIN_URL_FILE");
});

const FILE_ENV = { KAONA_UPDATES_TOKEN_FLOW_FILE: "/secrets/own.txt", KAONA_UPDATES_TOKEN_FILE: "/secrets/common.txt" };

test("token: the app's own one (variable, then file) before any shared name", () => {
  const env = { ...FILE_ENV, KAONA_UPDATES_TOKEN_FLOW: "own-env", KAONA_UPDATES_TOKEN: "common", UPDATES_TOKEN: "global" };
  const readFile = files({ "own.txt": " own-file \n", "common.txt": "common-file" });
  const pick = (e, options) => resolveUpdatesToken(e, { readFile, ...options });
  assert.equal(appTokenNames("flow").fileVar, "KAONA_UPDATES_TOKEN_FLOW_FILE");
  assert.deepEqual(pick(env), { token: "own-env", source: "KAONA_UPDATES_TOKEN_FLOW", shared: false });
  assert.deepEqual(pick({ ...env, KAONA_UPDATES_TOKEN_FLOW: "  " }), { token: "own-file", source: "/secrets/own.txt", shared: false });
  assert.equal(pick(env, { app: "wheel" }).token, "common", "never another app's token");
});

test("token: shared names as a fallback, flagged", () => {
  const readFile = files({ "common.txt": " common-file \n", "own.txt": "own-file" });
  const pick = (env) => resolveUpdatesToken({ KAONA_UPDATES_TOKEN_FILE: FILE_ENV.KAONA_UPDATES_TOKEN_FILE, ...env }, { readFile });
  assert.deepEqual(pick({ KAONA_UPDATES_TOKEN: "common", UPDATES_TOKEN: "global" }), { token: "common", source: "KAONA_UPDATES_TOKEN", shared: true });
  assert.deepEqual(pick({ UPDATES_TOKEN: "global" }), { token: "global", source: "UPDATES_TOKEN", shared: true });
  assert.equal(pick({}).token, "common-file");
  assert.equal(pick({}).shared, true);
  assert.deepEqual(resolveUpdatesToken({}, { readFile: noFile }), { token: "", source: "", shared: false });
  let read = 0;
  assert.equal(resolveUpdatesToken({}, { readFile: () => (read++, "x") }).token, "", "no file by default");
  assert.equal(read, 0, "nothing read without a *_FILE variable");
});

test("SSH route: both variables required, no default, values checked", () => {
  assert.throws(() => resolveSshUpload({}), /KAONA_UPLOAD_SSH_HOST et KAONA_UPLOAD_SSH_API/);
  assert.throws(() => resolveSshUpload({ KAONA_UPLOAD_SSH_HOST: "build-host" }), /KAONA_UPLOAD_SSH_API/);
  assert.deepEqual(resolveSshUpload({ KAONA_UPLOAD_SSH_HOST: " build-host ", KAONA_UPLOAD_SSH_API: "http://127.0.0.1:8080/" }), {
    host: "build-host",
    api: "http://127.0.0.1:8080",
  });
  for (const host of ["-oProxyCommand=x", "a b", "h;rm"]) {
    assert.throws(() => resolveSshUpload({ KAONA_UPLOAD_SSH_HOST: host, KAONA_UPLOAD_SSH_API: "http://127.0.0.1:8080" }), /KAONA_UPLOAD_SSH_HOST/, host);
  }
  for (const api of ["ftp://x", "http://x/path", "http://u:p@x", "pas une adresse", "http://x/?q=1"]) {
    assert.throws(() => resolveSshUpload({ KAONA_UPLOAD_SSH_HOST: "h", KAONA_UPLOAD_SSH_API: api }), /KAONA_UPLOAD_SSH_API/, api);
  }
});

test("shared token warning: names what to set, never the token", () => {
  const secret = "s".repeat(40);
  const info = resolveUpdatesToken({ UPDATES_TOKEN: secret }, { readFile: noFile });
  const warning = sharedTokenWarning("flow", info);
  assert.match(warning, /UPDATES_TOKEN\).*KAONA_UPDATES_TOKEN_FLOW/);
  assert.ok(!warning.includes(secret));
  assert.equal(sharedTokenWarning("flow", resolveUpdatesToken({ KAONA_UPDATES_TOKEN_FLOW: secret }, { readFile: noFile })), "");
  assert.match(missingTokenMessage("flow"), /KAONA_UPDATES_TOKEN_FLOW.*KAONA_UPDATES_TOKEN_FLOW_FILE/);
});

test("dry run: flag or variable, and the token never appears in the output", () => {
  assert.equal(isDryRun(["--dry-run"], {}), true);
  assert.equal(isDryRun([], { KAONA_DRY_RUN: "1" }), true);
  assert.equal(isDryRun(["speech"], {}), false);
  const secret = "s".repeat(40);
  const out = describeTarget("speech", target({ KAONA_API_ADMIN_URL: ADMIN }), { token: secret, source: "KAONA_UPDATES_TOKEN_FLOW", shared: false }).join("\n");
  assert.match(out, /admin\.example\.net\/v1\/updates\/speech\//);
  assert.ok(!out.includes(secret));
});

// The real scripts, in dry run: they print their choice and touch nothing (no network, no binary).
// Fake tokens, no *_FILE variable and an empty home folder: nothing of this machine is read, and should
// the dry-run guard fail, the server would answer 401 instead of publishing.
const emptyHome = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-publish-test-"));
process.on("exit", () => fs.rmSync(emptyHome, { recursive: true, force: true }));
const FAKE = "jeton-factice-de-test";

const repo = path.resolve(here, "..");
for (const script of ["installer/publish_win_update.mjs", "installer/publish_linux_update.mjs", "apps/macos/publish-update.mjs"]) {
  const run = (env) =>
    spawnSync(process.execPath, [path.join(repo, script), "--dry-run"], {
      env: {
        ...process.env,
        HOME: emptyHome,
        USERPROFILE: emptyHome,
        KAONA_API_ADMIN_URL: "",
        KAONA_API_URL: "",
        KAONA_API: "",
        KAONA_API_ADMIN_URL_FILE: "",
        KAONA_UPDATES_TOKEN_FLOW_FILE: "",
        KAONA_UPDATES_TOKEN_FILE: "",
        KAONA_UPLOAD_SSH_HOST: "",
        KAONA_UPLOAD_SSH_API: "",
        KAONA_UPDATES_TOKEN_FLOW: FAKE,
        KAONA_UPDATES_TOKEN: FAKE,
        UPDATES_TOKEN: FAKE,
        ...env,
      },
      encoding: "utf8",
      timeout: 20000,
    });

  test(`${script} --dry-run: admin address if configured, public otherwise`, () => {
    const admin = run({ KAONA_API_ADMIN_URL: ADMIN });
    assert.equal(admin.status, 0, admin.stderr);
    assert.match(admin.stdout, /PUT\) : https:\/\/admin\.example\.net\/v1\/updates\/speech\/… \(KAONA_API_ADMIN_URL/);
    assert.match(admin.stdout, /GET \/check\) : https:\/\/kaona-api\.lucasmoreau\.fr\//);
    assert.ok(!admin.stdout.includes(FAKE));
    assert.doesNotMatch(admin.stdout + admin.stderr, /signature Ed25519/, "nothing signed in a dry run");
    assert.match(admin.stdout, /KAONA_UPLOAD_SSH_HOST et KAONA_UPLOAD_SSH_API doivent être définis/, "no SSH host by default");
    const ssh = run({ KAONA_UPLOAD_SSH_HOST: "build-host", KAONA_UPLOAD_SSH_API: "http://127.0.0.1:8080" });
    assert.match(ssh.stdout, /par SSH, build-host \(KAONA_UPLOAD_SSH_HOST\)/);

    const pub = run({});
    assert.equal(pub.status, 0, pub.stderr);
    assert.match(pub.stdout, /PUT\) : https:\/\/kaona-api\.lucasmoreau\.fr\/v1\/updates\/speech\/… \(adresse publique/);

    const bad = run({ KAONA_API_ADMIN_URL: "http://admin.example.net" });
    assert.equal(bad.status, 1);
    assert.match(bad.stderr, /https/);
  });

  test(`${script} --dry-run: Flow's own token, a warning with the shared one`, () => {
    const own = run({});
    assert.match(own.stdout, /jeton : présent \(KAONA_UPDATES_TOKEN_FLOW\)/);
    assert.doesNotMatch(own.stdout, /AVERTISSEMENT/);

    const common = run({ KAONA_UPDATES_TOKEN_FLOW: "" });
    assert.equal(common.status, 0, common.stderr);
    assert.match(common.stdout, /jeton : présent \(KAONA_UPDATES_TOKEN\)/);
    assert.match(common.stdout, /AVERTISSEMENT/);
    assert.ok(!common.stdout.includes(FAKE));
  });
}

test("the publication and signing files hold no personal path, private address or default key location", () => {
  const files = [
    "installer/publish-endpoint.mjs",
    "installer/publish_win_update.mjs",
    "installer/publish_linux_update.mjs",
    "installer/update-sig.mjs",
    "apps/macos/publish-update.mjs",
    "apps/desktop/scripts/sign-update.mjs",
    "apps/desktop/electron/update-signature.cjs",
  ];
  // An account folder other than an example name (user, example…) is a personal path.
  const personalPath =
    /[a-z]:[\\/]+users[\\/]+(?!(?:user|example|public)[\\/])[^\\/\s"'`]+[\\/]|\/(?:Users|home)\/(?!(?:user|example|Shared)\/)[^/\s"'`]+\//i;
  // Private ranges (RFC 1918, CGNAT), local host names, loopback with a fixed port.
  const privateHost =
    /\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}\b|\b[a-z0-9-]+\.(?:local|lan|internal)\b|\b(?:127\.0\.0\.1|localhost):\d/i;
  // Key and token files come from variables only, never from the home folder.
  const homeKey = /homedir|~[\\/]\.|\$HOME\b|%USERPROFILE%/;
  for (const file of files) {
    const text = fs.readFileSync(path.join(repo, file), "utf8");
    assert.doesNotMatch(text, personalPath, file);
    assert.doesNotMatch(text, privateHost, file);
    assert.doesNotMatch(text, homeKey, file);
  }
});
