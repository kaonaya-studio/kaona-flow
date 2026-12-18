// Kaona Flow's clipboard items between two computers over kaona-lan/1, with fake dialogs: nothing
// listens until sharing is on, only a paired device may send, and each item waits for an OK.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { createFlowLan, buildPairDialogOptions, buildRevokeDialogOptions, PAIR_I18N } = require("../electron/flow-lan.cjs");

const HOST = "127.0.0.1";

function instance({ accept = true, pair = true } = {}) {
  const userData = fs.mkdtempSync(path.join(os.tmpdir(), "kaona-flowlan-"));
  const received = [];
  const asked = [];
  const boxes = [];
  let peerAddresses = [];
  let clip = "";
  const lan = createFlowLan({
    app: { getPath: () => userData },
    dialog: {
      showMessageBox: async (_w, opts) => {
        boxes.push(opts || _w);
        return { response: pair ? 1 : 0 };
      },
    },
    clipboard: { writeText: (t) => (clip = t), readText: () => clip, clear: () => (clip = "") },
    safeStorage: null,
    getParentWindow: () => null,
    getUiLanguage: () => "fr",
    confirmIncoming: async (info) => {
      asked.push(info);
      return typeof accept === "function" ? accept(info) : accept;
    },
    onReceived: async (r) => {
      received.push({ ...r, contents: r.files.map((f) => fs.readFileSync(f)) });
    },
    listAddresses: () => [{ ip: HOST }],
    browse: async () => peerAddresses,
    advertise: false,
  });
  return {
    lan,
    userData,
    received,
    asked,
    boxes,
    clipboard: () => clip,
    setClipboard: (t) => (clip = t),
    seePeerAt: (addrs) => (peerAddresses = addrs),
  };
}

async function waitFor(fn, ms = 4000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (fn()) return;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error("timeout");
}

async function pairByCode(A, B) {
  assert.deepEqual(await B.lan.pairStart("code"), { ok: true });
  const [addr] = (await B.lan.status()).addresses;
  const res = await A.lan.pairWithCode(addr);
  assert.equal(res.ok, true, JSON.stringify(res));
  await waitFor(() => B.lan.node.peers.list().length === 1);
  const toB = (await A.lan.status()).peers[0].id;
  const toA = (await B.lan.status()).peers[0].id;
  A.seePeerAt((await B.lan.status()).addresses.map((a) => ({ host: a.split(":")[0], port: Number(a.split(":")[1]) })));
  B.seePeerAt((await A.lan.status()).addresses.map((a) => ({ host: a.split(":")[0], port: Number(a.split(":")[1]) })));
  return { toB, toA };
}

test("nothing listens and nobody can pair until sharing is turned on", async () => {
  const A = instance();
  try {
    const st = await A.lan.status();
    assert.equal(st.listening, false);
    assert.deepEqual(await A.lan.pairStart("qr"), { ok: false, error: "hub-off" });
    assert.deepEqual(await A.lan.pairWithCode("192.0.2.10:40000"), { ok: false, error: "hub-off" });
    assert.deepEqual(await A.lan.sendItem("00", { text: "x" }), { ok: false, error: "hub-off" });
    await A.lan.start();
    assert.equal((await A.lan.status()).listening, true);
    await A.lan.stop();
    const off = await A.lan.status();
    assert.equal(off.listening, false, "turned off: no port");
    assert.deepEqual(off.addresses, []);
  } finally {
    await A.lan.shutdown();
  }
});

test("paired by code, a text and a file arrive after one OK each, then the staging folder is gone", async () => {
  const A = instance();
  const B = instance();
  try {
    await A.lan.start();
    await B.lan.start();
    const { toB } = await pairByCode(A, B);
    assert.equal(A.boxes.length, 1, "one pairing question on each device");
    assert.equal(B.boxes.length, 1);
    assert.match(A.boxes[0].message, /Appairer/);

    assert.deepEqual(await A.lan.sendItem(toB, { text: "Bonjour depuis l'autre PC" }), { ok: true });
    await waitFor(() => B.received.length === 1);
    assert.equal(B.received[0].text, "Bonjour depuis l'autre PC");
    assert.equal(B.asked[0].kind, "text");

    const src = path.join(A.userData, "photo.png");
    const bytes = crypto.randomBytes(200 * 1024);
    fs.writeFileSync(src, bytes);
    assert.deepEqual(await A.lan.sendItem(toB, { filePath: src }), { ok: true });
    await waitFor(() => B.received.length === 2);
    assert.equal(path.basename(B.received[1].files[0]), "photo.png");
    assert.deepEqual(B.received[1].contents[0], bytes);
    assert.equal(B.asked.length, 2, "one question per item");
    assert.ok(B.received[1].peer.nickname.length > 0, "named by the receiver, not the sender");

    const incoming = path.join(B.userData, "kaona-lan", "incoming");
    await waitFor(() => !fs.existsSync(incoming) || fs.readdirSync(incoming).length === 0);
  } finally {
    await A.lan.shutdown();
    await B.lan.shutdown();
  }
});

test("a declined item leaves nothing, and a removed device can no longer send", async () => {
  const A = instance();
  const B = instance({ accept: false });
  try {
    await A.lan.start();
    await B.lan.start();
    const { toB, toA } = await pairByCode(A, B);
    const r = await A.lan.sendItem(toB, { text: "non" });
    assert.equal(r.ok, false);
    assert.equal(r.refused, true);
    assert.equal(B.received.length, 0);

    assert.deepEqual(await B.lan.revoke(toA), { ok: true });
    assert.equal((await B.lan.status()).peers.length, 0);
    const after = await A.lan.sendItem(toB, { text: "encore" });
    assert.equal(after.ok, false);
    assert.equal(B.asked.length, 1, "the removed device was never asked about");
  } finally {
    await A.lan.shutdown();
    await B.lan.shutdown();
  }
});

test("a pairing declined on one side stores nothing on either side", async () => {
  const A = instance();
  const B = instance({ pair: false });
  try {
    await A.lan.start();
    await B.lan.start();
    await B.lan.pairStart("code");
    const [addr] = (await B.lan.status()).addresses;
    const res = await A.lan.pairWithCode(addr).catch((err) => ({ ok: false, error: err.code }));
    assert.equal(res.ok, false);
    assert.equal((await A.lan.status()).peers.length, 0);
    assert.equal((await B.lan.status()).peers.length, 0);
  } finally {
    await A.lan.shutdown();
    await B.lan.shutdown();
  }
});

test("the pairing link copied by Flow leaves the clipboard when the window ends", async () => {
  const A = instance();
  try {
    await A.lan.start();
    await A.lan.pairStart("qr");
    assert.match((await A.lan.status()).pairing.uri, /^kaona/);
    assert.deepEqual(await A.lan.pairCopy(), { ok: true });
    assert.ok(A.clipboard().length > 20);
    await A.lan.pairCancel();
    assert.equal(A.clipboard(), "");
    assert.equal((await A.lan.status()).pairing, null);

    await A.lan.pairStart("qr");
    await A.lan.pairCopy();
    A.setClipboard("autre chose");
    await A.lan.stop();
    assert.equal(A.clipboard(), "autre chose", "something copied afterwards is left alone");
  } finally {
    await A.lan.shutdown();
  }
});

test("pairing and removal dialogs exist in the 15 languages", () => {
  const langs = ["en", "fr", "es", "de", "it", "pt", "nl", "pl", "tr", "ru", "ar", "sv", "ja", "ko", "zh"];
  assert.deepEqual(Object.keys(PAIR_I18N).sort(), [...langs].sort());
  for (const l of langs) {
    for (const k of Object.keys(PAIR_I18N.en)) assert.ok(PAIR_I18N[l][k], `${l}.${k}`);
    const o = buildPairDialogOptions({ peerShortId: "AB12", code: "123456" }, l);
    assert.ok(o.message.includes("AB12"));
    assert.ok(o.detail.includes("123 456"));
    assert.equal(o.defaultId, 0, "the safe answer is the default");
    const r = buildRevokeDialogOptions({ nickname: "PC AB12" }, l);
    assert.ok(r.message.includes("PC AB12"));
    assert.equal(r.cancelId, 0);
  }
});
