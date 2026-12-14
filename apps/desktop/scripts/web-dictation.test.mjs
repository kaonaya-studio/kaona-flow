// Web demo dictation (src/webDictation.ts) with a fake SpeechRecognition: real speech recognition
// cannot run headless, and nothing here touches a microphone or plays a sound. `npm test` runs it.
import assert from "node:assert/strict";
import { test } from "node:test";
import {
  WebDictation,
  handleWebDictationRoute,
  isWebDemo,
  polish,
  speechLangTag,
  webApiFetch,
} from "../src/webDictation.ts";

class FakeRecognition {
  static last = null;
  static instances = 0;
  constructor() {
    FakeRecognition.last = this;
    FakeRecognition.instances++;
    this.started = 0;
    this.stopped = 0;
    this.aborted = 0;
  }
  start() {
    this.started++;
  }
  stop() {
    this.stopped++;
    // Like Chrome: the last final result arrives after stop(), then onend.
    queueMicrotask(() => {
      if (this.pendingFinal) this.emit([[this.pendingFinal, true]]);
      this.onend?.();
    });
  }
  abort() {
    this.aborted++;
    queueMicrotask(() => this.onend?.());
  }
  /** results: [[transcript, isFinal], ...] from resultIndex 0 */
  emit(results, resultIndex = 0) {
    const list = results.map(([transcript, isFinal]) => Object.assign([{ transcript }], { isFinal }));
    this.onresult?.({ resultIndex, results: list });
  }
}

function make(extra = {}) {
  let now = 1_000_000;
  const events = [];
  const clipboard = [];
  const d = new WebDictation({
    SpeechRecognition: FakeRecognition,
    writeClipboard: async (t) => {
      clipboard.push(t);
    },
    now: () => (now += 500),
    setInterval: () => 1, // the level meter: no live timer in tests
    clearInterval: () => {},
    stopTimeoutMs: 50,
    ...extra,
  });
  d.subscribe((e) => events.push(e));
  return { d, events, clipboard };
}

const live = (events) => events.filter((e) => e.type === "dictation_live_text").map((e) => e.text);
const notices = (events) => events.filter((e) => e.type === "web_dictation_notice" && e.notice).map((e) => e.notice);

test("speechLangTag: every interface language has its BCP-47 tag", () => {
  const langs = ["en", "fr", "es", "de", "it", "pt", "nl", "pl", "tr", "ru", "ar", "sv", "ja", "ko", "zh"];
  const tags = langs.map(speechLangTag);
  assert.deepEqual(tags.slice(0, 2), ["en-US", "fr-FR"]);
  for (const [i, tag] of tags.entries()) assert.match(tag, new RegExp(`^${langs[i]}-[A-Z]{2}$`));
  assert.equal(speechLangTag("xx"), "en-US");
  assert.equal(speechLangTag(undefined), "en-US");
});

test("start: the recognizer listens continuously, with interim results, in the interface language", async () => {
  const { d, events } = make();
  d.lang = "de";
  await d.start();
  const rec = FakeRecognition.last;
  assert.equal(rec.lang, "de-DE");
  assert.equal(rec.continuous, true);
  assert.equal(rec.interimResults, true);
  assert.equal(rec.started, 1);
  assert.ok(events.some((e) => e.type === "state_changed" && e.state === "listening"));
});

test("interim text shows live, then the final text is written: not the demo sentence", async () => {
  const { d, events, clipboard } = make();
  d.lang = "fr";
  await d.start();
  const rec = FakeRecognition.last;
  rec.emit([["bonjour", false]]);
  rec.emit([["bonjour tout", false]]);
  rec.emit([["bonjour tout le monde", true]]);
  rec.emit([["bonjour tout le monde", true], ["ça", false]], 1);
  rec.pendingFinal = "ça marche";
  const res = await d.stop();
  assert.deepEqual(live(events).slice(0, 4), ["", "bonjour", "bonjour tout", "bonjour tout le monde"]);
  assert.equal(live(events)[4], "bonjour tout le monde ça");
  assert.equal(res.demo, false);
  assert.equal(res.text, "Bonjour tout le monde ça marche.");
  assert.ok(!res.text.includes("Kaona Studio"));
  assert.equal(rec.stopped, 1);
  assert.deepEqual(clipboard, [res.text]);
  assert.ok(events.some((e) => e.type === "history_updated" && e.entry.polished_text === res.text));
  assert.ok(events.some((e) => e.type === "state_changed" && e.state === "injected"));
  assert.equal(d.entries[0].polished_text, res.text);
  assert.equal(d.isListening, false);
});

test("stop does not hang when the recognizer never ends", async () => {
  const { d } = make();
  await d.start();
  const rec = FakeRecognition.last;
  rec.stop = function () {
    this.stopped++;
  };
  rec.emit([["still here", false]]);
  const res = await d.stop();
  assert.equal(res.text, "Still here.");
});

test("Chrome ending a session on its own: listening starts again", async () => {
  const { d } = make();
  await d.start();
  const rec = FakeRecognition.last;
  rec.onend();
  assert.equal(rec.started, 2);
  rec.onerror({ error: "no-speech" });
  rec.onend();
  assert.equal(rec.started, 3);
  await d.cancel();
});

test("no API: a clear notice, then the demo sentence at once, marked as demo, clipboard untouched", async () => {
  const { d, events, clipboard } = make({ SpeechRecognition: undefined });
  d.demoSentence = "Demo sentence.";
  const started = await d.start();
  assert.equal(started.notice, "unsupported");
  assert.equal(started.state, "idle");
  assert.equal(d.isListening, false);
  assert.deepEqual(notices(events), ["unsupported"]);
  assert.equal(d.entries[0].demo, true);
  assert.equal(d.entries[0].polished_text, "Demo sentence.");
  assert.deepEqual(clipboard, [], "the demo sentence must not replace the visitor's clipboard");
  assert.ok(events.some((e) => e.type === "state_changed" && e.state === "injected"));
});

test("microphone refused (getUserMedia): no recognizer, a notice, then the demo sentence at once", async () => {
  const before = FakeRecognition.instances;
  const { d, events, clipboard } = make({
    getUserMedia: async () => {
      throw Object.assign(new Error("denied"), { name: "NotAllowedError" });
    },
  });
  const started = await d.start();
  assert.equal(started.state, "idle");
  assert.equal(FakeRecognition.instances, before);
  assert.deepEqual(notices(events), ["denied"]);
  assert.equal(d.entries[0].demo, true);
  assert.deepEqual(clipboard, []);
});

test("speech service refused mid-session: notice, no restart, the session ends by itself", async () => {
  const { d, events } = make();
  await d.start();
  const rec = FakeRecognition.last;
  rec.onerror({ error: "not-allowed" });
  rec.onend();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(rec.started, 1);
  assert.deepEqual(notices(events), ["denied"]);
  assert.equal(d.isListening, false, "the button must leave the stop state");
  assert.equal(d.entries[0].demo, true);
  assert.deepEqual(events.at(-1).type, "history_updated");
  assert.ok(events.some((e) => e.type === "audio_level" && e.bars.every((b) => b === 0.08)));
});

test("network error after some text: the text is kept", async () => {
  const { d, events } = make();
  await d.start();
  const rec = FakeRecognition.last;
  rec.emit([["hello there", true]]);
  rec.onerror({ error: "network" });
  const res = await d.stop();
  assert.deepEqual(notices(events), ["network"]);
  assert.equal(res.demo, false);
  assert.equal(res.text, "Hello there.");
});

test("nothing heard: a notice and no entry, never the demo sentence", async () => {
  const { d, events } = make();
  await d.start();
  const res = await d.stop();
  assert.equal(res.text, "");
  assert.deepEqual(notices(events), ["no-speech"]);
  assert.equal(d.entries.length, 0);
});

test("cancel aborts the recognizer and writes nothing", async () => {
  const { d, events } = make();
  await d.start();
  const rec = FakeRecognition.last;
  rec.emit([["throw away", false]]);
  await d.cancel();
  assert.equal(rec.aborted, 1);
  assert.equal(rec.started, 1);
  assert.equal(d.entries.length, 0);
  assert.ok(events.some((e) => e.type === "state_changed" && e.state === "cancelled"));
});

test("the microphone probe is released before the recognizer starts listening", async () => {
  const order = [];
  const tracks = [{ stop() { order.push("track stopped"); } }];
  class Rec extends FakeRecognition {
    start() {
      order.push("recognizer started");
      super.start();
    }
  }
  const { d } = make({ SpeechRecognition: Rec, getUserMedia: async () => ({ getTracks: () => tracks }) });
  await d.start();
  assert.deepEqual(order, ["track stopped", "recognizer started"]);
  await d.cancel();
});

test("two stops at once (double click): one answer, one entry", async () => {
  const { d } = make();
  await d.start();
  FakeRecognition.last.emit([["only once", true]]);
  const [a, b] = await Promise.all([d.stop(), d.stop()]);
  assert.equal(a, b);
  assert.equal(d.entries.length, 1);
  assert.equal(FakeRecognition.last.stopped, 1);
});

test("a recognizer that already ended is not waited for", async () => {
  let waited = false;
  const { d } = make({
    setTimeout: (fn, ms) => {
      waited = true;
      return setTimeout(fn, ms);
    },
  });
  await d.start();
  const rec = FakeRecognition.last;
  rec.emit([["done", true]]);
  rec.onerror({ error: "network" });
  rec.onend();
  rec.stop = function () {
    this.stopped++;
  };
  const res = await d.stop();
  assert.equal(waited, false);
  assert.equal(res.text, "Done.");
});

test("a service that ends at once again and again: no endless restart loop, the session ends", async () => {
  const { d, events } = make();
  await d.start();
  const rec = FakeRecognition.last;
  for (let i = 0; i < 10; i++) rec.onend();
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(rec.started <= 6, `restarted ${rec.started} times`);
  assert.deepEqual(notices(events), ["network"]);
  assert.equal(d.isListening, false);
  assert.equal(d.entries[0].demo, true);
});

test("stop then start again while the microphone is being asked: one recognizer, one meter", async () => {
  const pending = [];
  let timers = 0;
  let cleared = 0;
  const { d } = make({
    getUserMedia: () => new Promise((resolve) => pending.push(() => resolve({ getTracks: () => [] }))),
    setInterval: () => ++timers,
    clearInterval: () => cleared++,
  });
  const before = FakeRecognition.instances;
  const first = d.start();
  await d.stop(); // the visitor stops while the browser still asks
  const second = d.start(); // and starts again
  pending.forEach((answer) => answer()); // both microphone answers arrive
  const [a, b] = await Promise.all([first, second]);
  assert.equal(a.state, "idle", "the overtaken start gives up");
  assert.equal(b.state, "listening");
  assert.equal(FakeRecognition.instances - before, 1, "only one recognizer");
  assert.equal(timers - cleared, 1, "only one level meter running");
  const rec = FakeRecognition.last;
  rec.emit([["second session", true]]);
  const res = await d.stop();
  assert.equal(res.text, "Second session.");
  assert.equal(timers - cleared, 0, "no meter left running");
});

test("a second recognizer always aborts the first one", async () => {
  const { d } = make();
  await d.start();
  const first = FakeRecognition.last;
  d["openRecognizer"]();
  assert.equal(first.aborted, 1);
  assert.notEqual(FakeRecognition.last, first);
  await d.cancel();
});

test("routes: the dictation routes of apiFetch are answered here, the others go through", async () => {
  const { d } = make();
  assert.equal((await handleWebDictationRoute(d, "/api/dictation/toggle-handsfree", "POST")).state, "listening");
  FakeRecognition.last.emit([["routed", true]]);
  const stopped = await handleWebDictationRoute(d, "/api/dictation/toggle-handsfree", "POST");
  assert.equal(stopped.text, "Routed.");
  const id = d.entries[0].id;
  assert.deepEqual(await handleWebDictationRoute(d, `/api/history/${id}`, "DELETE"), { ok: true });
  assert.equal(d.entries.length, 0);
  assert.equal(await handleWebDictationRoute(d, "/api/history/other-id", "DELETE"), undefined);
  assert.equal(await handleWebDictationRoute(d, "/api/history/other-id", "PUT", "{}"), undefined);
  assert.equal(await handleWebDictationRoute(d, "/api/settings", "GET"), undefined);
  assert.equal(await handleWebDictationRoute(d, "/api/voice-companion/record/start", "POST"), undefined);
});

async function dictate(d, words) {
  await d.start();
  FakeRecognition.last.emit([[words, true]]);
  return (await d.stop()).entry;
}

test("webApiFetch: dictation routes never reach the shim, other routes do", async () => {
  const { d } = make();
  const sent = [];
  const shim = async (path) => {
    sent.push(path);
    return { from: "shim" };
  };
  const started = await webApiFetch(d, "/api/dictation/toggle-handsfree", { method: "POST" }, shim);
  assert.equal(started.state, "listening");
  FakeRecognition.last.emit([["through apiFetch", true]]);
  const stopped = await webApiFetch(d, "/api/dictation/stop", { method: "POST" }, shim);
  assert.equal(stopped.text, "Through apiFetch.");
  await webApiFetch(d, "/api/dictation/cancel", { method: "POST" }, shim);
  assert.deepEqual(sent, []);
  assert.deepEqual(await webApiFetch(d, "/api/settings", undefined, shim), { from: "shim" });
  assert.deepEqual(sent, ["/api/settings"]);
});

test("webApiFetch: /api/history puts the page's dictations first, and the search applies to them", async () => {
  const { d } = make();
  await dictate(d, "first words");
  await dictate(d, "other words");
  const shimHistory = [{ id: "h-demo-1", polished_text: "From the shim." }];
  const shim = async () => shimHistory;
  const all = await webApiFetch(d, "/api/history?limit=100&search=", undefined, shim);
  assert.deepEqual(all.map((e) => e.polished_text), ["Other words.", "First words.", "From the shim."]);
  const found = await webApiFetch(d, "/api/history?limit=100&search=FIRST", undefined, shim);
  assert.deepEqual(found.map((e) => e.polished_text), ["First words.", "From the shim."]);
  // not an array (an error answer): passed on as it is
  assert.deepEqual(await webApiFetch(d, "/api/history", undefined, async () => ({ detail: "x" })), { detail: "x" });
});

test("webApiFetch: editing, retrying or copying a page dictation stays here", async () => {
  const { d } = make();
  const entry = await dictate(d, "typo here");
  const sent = [];
  const shim = async (path) => (sent.push(path), {});
  const res = await webApiFetch(
    d,
    `/api/history/${entry.id}`,
    { method: "PUT", body: JSON.stringify({ polished_text: "Fixed here.", learn_diff: true }) },
    shim
  );
  assert.equal(res.ok, true);
  assert.equal(d.entries[0].polished_text, "Fixed here.");
  assert.equal(d.entries[0].word_count, 2);
  assert.deepEqual(await webApiFetch(d, `/api/history/${entry.id}/retry`, { method: "POST" }, shim), { ok: true });
  assert.deepEqual(await webApiFetch(d, `/api/history/${entry.id}/copy`, { method: "POST" }, shim), { ok: true });
  await assert.rejects(
    webApiFetch(d, `/api/history/${entry.id}`, { method: "PUT", body: JSON.stringify({ polished_text: " " }) }, shim)
  );
  assert.deepEqual(sent, []);
  await webApiFetch(d, "/api/history/h-demo-1", { method: "PUT", body: "{}" }, shim);
  assert.deepEqual(sent, ["/api/history/h-demo-1"]);
});

test("isWebDemo: only the web build with the shim, never the desktop app", () => {
  const doc = (shim) => ({ querySelector: (sel) => (shim && sel.includes("kaona-web-shim") ? {} : null) });
  assert.equal(isWebDemo({ document: doc(true) }), true);
  assert.equal(isWebDemo({ document: doc(true), kaonaElectron: { getEngineToken: () => "t" } }), false);
  assert.equal(isWebDemo({ document: doc(false), kaonaElectron: { getEngineToken: () => "t" } }), false);
  assert.equal(isWebDemo({ document: doc(false) }), false);
  assert.equal(isWebDemo(undefined), false);
});

test("polish: capital first letter, a full stop only after a letter or digit", () => {
  assert.equal(polish("  hello   world "), "Hello world.");
  assert.equal(polish("déjà fini ?"), "Déjà fini ?");
  assert.equal(polish("こんにちは"), "こんにちは");
  assert.equal(polish(""), "");
});
