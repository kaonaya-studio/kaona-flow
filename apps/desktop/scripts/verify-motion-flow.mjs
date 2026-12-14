#!/usr/bin/env node
/* Kaona Flow: Kaona Kit 1.3.0 gestures in the built dashboard (dist/), in a headless Chrome with
   the sound muted. Adapted from the Kaona Kit's verifier-motion.mjs.
   No dependency: Node 22+ (fetch, WebSocket) and Chrome over CDP.

   The page gets scripts/motion-mock.js first (a stand-in for the local engine and the Electron
   bridge, test data only). Each gesture is a real mouse click or keystroke through CDP, then:
     - normal mode: an animation starts (else the test proves nothing); 2 s after the gesture (or
       after the app's own wait) document.getAnimations().length === 0; no requestAnimationFrame
       during the gesture nor in the next second; the expected final state is there;
     - guard-rail modes (prefers-reduced-motion emulated, html.kaona-calm, html.kaona-lite,
       html[data-perf="low"]): 0 motion at the gesture (an opacity fade of 200 ms at most is
       allowed), the final state at once, 0 rAF;
     - everywhere: no console error and no CSP report.

   Usage: npm run build && node scripts/verify-motion-flow.mjs [--cdp=9614] [--http=5614]
          [--modes=normal,reduced,calm,lite,perf] [--only=search,copy] [--out=results.json]
          [--shots=<dossier>/kit-1.3-flow] (screenshots of the sound settings and of two gestures)

   Kit 1.3.0: the sound settings block (master switch, one switch per type, the dictation
   cues) is clicked like the rest in the five modes; then, once, the sound checks: versions, a muted type is silent
   while the others play, the settings survive a reload, the settings saved before 1.3.0 (dict-* ids) are kept. */
import { spawn, execFileSync } from "node:child_process";
import http from "node:http";
import net from "node:net";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const DIST = path.resolve(HERE, "..", "dist");
const A = {};
for (const a of process.argv.slice(2)) {
  const m = a.match(/^--([^=]+)(?:=(.*))?$/);
  if (m) A[m[1]] = m[2] == null ? "1" : m[2];
}
const PORT_CDP = +(A.cdp || 9614);
const PORT_HTTP = +(A.http || 5614);
const PROFILE = path.resolve(A.profile || path.join(os.tmpdir(), `kaona-flow-motion-${process.pid}`));
const MODES = (A.modes || "normal,reduced,calm,lite,perf").split(",");
const ONLY = A.only ? new Set(A.only.split(",")) : null;
const SHOTS = A.shots ? path.resolve(A.shots) : null;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const log = (...x) => console.log(...x);

function findChrome() {
  if (A.chrome) return A.chrome;
  const c =
    process.platform === "win32"
      ? [
          path.join(process.env.ProgramFiles || "C:/Program Files", "Google/Chrome/Application/chrome.exe"),
          path.join(process.env["ProgramFiles(x86)"] || "C:/Program Files (x86)", "Google/Chrome/Application/chrome.exe"),
          path.join(process.env.LOCALAPPDATA || "", "Google/Chrome/Application/chrome.exe"),
          path.join(process.env["ProgramFiles(x86)"] || "C:/Program Files (x86)", "Microsoft/Edge/Application/msedge.exe"),
        ]
      : process.platform === "darwin"
      ? ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/Applications/Chromium.app/Contents/MacOS/Chromium"]
      : ["/usr/bin/google-chrome", "/usr/bin/google-chrome-stable", "/usr/bin/chromium", "/usr/bin/chromium-browser"];
  const t = c.find((x) => x && fs.existsSync(x));
  if (!t) throw new Error("Chrome not found: pass --chrome=path");
  return t;
}
const portFree = (port) =>
  new Promise((res) => {
    const s = net.createServer();
    s.once("error", () => res(false));
    s.once("listening", () => s.close(() => res(true)));
    s.listen(port, "127.0.0.1");
  });

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8", ".png": "image/png", ".jpg": "image/jpeg", ".woff2": "font/woff2", ".svg": "image/svg+xml", ".json": "application/json" };
function server() {
  const s = http.createServer((req, res) => {
    const u = new URL(req.url, "http://127.0.0.1");
    let file;
    if (u.pathname === "/motion-mock.js") file = path.join(HERE, "motion-mock.js");
    else file = path.resolve(DIST, "." + decodeURIComponent(u.pathname === "/" ? "/index.html" : u.pathname));
    if ((!file.startsWith(DIST) && !file.endsWith("motion-mock.js")) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
      res.writeHead(404);
      res.end();
      return;
    }
    let data = fs.readFileSync(file);
    if (file.endsWith("index.html")) {
      // The mock runs first; the page keeps its own CSP (script-src 'self').
      data = Buffer.from(String(data).replace('<script type="module"', '<script src="/motion-mock.js"></script>\n    <script type="module"'));
    }
    res.writeHead(200, { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream", "Cache-Control": "no-store" });
    res.end(data);
  });
  return new Promise((r) => s.listen(PORT_HTTP, "127.0.0.1", () => r(s)));
}

class Cdp {
  constructor(ws) {
    this.ws = ws;
    this.n = 0;
    this.wait = new Map();
    this.ls = [];
    ws.addEventListener("message", (e) => this.got(JSON.parse(e.data)));
  }
  static open(url) {
    return new Promise((res, rej) => {
      const ws = new WebSocket(url);
      ws.addEventListener("open", () => res(new Cdp(ws)));
      ws.addEventListener("error", rej);
    });
  }
  got(m) {
    if (m.id && this.wait.has(m.id)) {
      const { res, rej } = this.wait.get(m.id);
      this.wait.delete(m.id);
      if (m.error) rej(new Error(m.error.message));
      else res(m.result);
      return;
    }
    if (m.method) for (const f of this.ls) f(m.method, m.params);
  }
  send(method, params = {}) {
    const id = ++this.n;
    this.ws.send(JSON.stringify({ id, method, params }));
    return new Promise((res, rej) => this.wait.set(id, { res, rej }));
  }
  on(f) {
    this.ls.push(f);
  }
}

const RAF = `(() => { const o = window.requestAnimationFrame.bind(window); window.__kraf = 0;
  window.requestAnimationFrame = (cb) => { window.__kraf++; return o(cb); }; })();`;

let cdp = null;
const errors = [];
async function ev(expr) {
  const r = await cdp.send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true });
  if (r.exceptionDetails) throw new Error("evaluate: " + ((r.exceptionDetails.exception && r.exceptionDetails.exception.description) || r.exceptionDetails.text));
  return r.result.value;
}
const J = JSON.stringify;
/** Tags the element an expression returns with data-vt, then clicks its centre like a mouse. */
async function clickEl(expr, tag = "x") {
  const p = await ev(`(() => { document.querySelectorAll('[data-vt=${J(tag)}]').forEach((e) => e.removeAttribute('data-vt'));
    const e = (${expr}); if (!e) return null; e.setAttribute('data-vt', ${J(tag)}); e.scrollIntoView({ block: 'center', inline: 'nearest' });
    const r = e.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  if (!p) throw new Error("not found: " + expr);
  await mouse("mouseMoved", p.x, p.y, { button: "none", clickCount: 0 });
  await sleep(40);
  await mouse("mousePressed", p.x, p.y, { buttons: 1 });
  await mouse("mouseReleased", p.x, p.y, { buttons: 0 });
}
async function mouse(type, x, y, extra = {}) {
  await cdp.send("Input.dispatchMouseEvent", Object.assign({ type, x, y, button: "left", clickCount: 1 }, extra));
}
async function key(k, code) {
  await cdp.send("Input.dispatchKeyEvent", { type: "keyDown", key: k, code: k, windowsVirtualKeyCode: code });
  await cdp.send("Input.dispatchKeyEvent", { type: "keyUp", key: k, code: k, windowsVirtualKeyCode: code });
}
async function type(t) {
  await cdp.send("Input.insertText", { text: t });
}
const nAnim = () => ev("document.getAnimations().length");
const FADE = `((a) => a.transitionProperty === 'opacity' && a.effect && a.effect.getTiming().duration <= 200)`;
const nMotion = () => ev(`document.getAnimations().filter((a) => !${FADE}(a)).length`);
const nFades = () => ev(`document.getAnimations().filter((a) => ${FADE}(a)).length`);
const whichAnims = () =>
  ev(`document.getAnimations().map((a) => { const t = a.effect && a.effect.target; const c = t ? (typeof t.className === 'string' ? t.className : (t.className && t.className.baseVal) || t.tagName) : '?';
    const where = t ? (t.tagName + (t.parentElement ? '<' + t.parentElement.tagName + '.' + String(t.parentElement.className && t.parentElement.className.baseVal != null ? t.parentElement.className.baseVal : t.parentElement.className).slice(0, 40) : '')) : '';
    return String(c).slice(0, 60) + ' ' + where + ' / ' + (a.animationName || a.transitionProperty || 'waapi') + ' / ' + a.playState + ' / fill ' + (a.effect && a.effect.getTiming().fill); })`);
async function waitFor(expr, max = 9000) {
  const t0 = Date.now();
  while (Date.now() - t0 < max) {
    if (await ev(`!!(${expr})`)) return true;
    await sleep(50);
  }
  return false;
}

// Helpers in the page.
const btnText = (txt, root = "document") =>
  `[...${root}.querySelectorAll('button')].find((b) => b.textContent.trim() === ${J(txt)} && b.getClientRects().length)`;
const navBtn = (label) => `[...document.querySelectorAll('nav .nav__item, .side__foot .nav__item')].find((b) => b.querySelector('.nav__label') && b.querySelector('.nav__label').textContent.trim() === ${J(label)})`;
const historyRows = `document.querySelectorAll('.kaona__main [data-kcascade-key^="h"]')`;
const clipRow = (id) => `document.querySelector('[data-kcascade-key=${J(id)}]')`;

/* The gestures, in order (each starts from the state the previous one left, on a fresh page per mode).
   nav: a plain navigation step (no kit motion expected). */
const GESTURES = [
  { id: "search", brick: "cascade + highlight (history)", go: async () => {
      await clickEl(`document.querySelector('input[placeholder="Search dictations…"], .kaona__main input[type="text"]')`);
      await type("kaona");
    }, ready: `${historyRows}.length === 2 && document.querySelectorAll('.kaona__main mark.kmark').length >= 2`,
    state: `${historyRows}.length === 2 && document.querySelectorAll('.kaona__main mark.kmark').length >= 2` },
  { id: "search-clear", brick: "cascade (new rows only)", go: async () => {
      await ev(`(() => { const i = document.querySelector('[data-vt="x"]'); i && i.focus(); i && i.select(); })()`);
      await key("Backspace", 8);
    }, ready: `${historyRows}.length === 3`, state: `${historyRows}.length === 3 && !document.querySelector('.kaona__main mark.kmark')` },
  { id: "copy", brick: "flyTo + swap + check", go: () => clickEl(`[...document.querySelectorAll('.kaona__main [data-kcascade-key="h1"] button')].find((b) => b.textContent.trim() === 'Copy')`, "copy"),
    shot: "gesture-copy",
    mid: `!!document.querySelector('[data-vt="copy"] svg.kcheck') && document.querySelector('[data-vt="copy"]').textContent.includes('Copied')`,
    ready: `document.querySelector('[data-vt="copy"]').textContent.trim() === 'Copy' && !document.querySelector('[data-vt="copy"] svg.kcheck')`, max: 4000,
    state: `!document.querySelector('.kfly') && document.querySelector('[data-vt="copy"]').textContent.trim() === 'Copy'` },
  { id: "delete-undo", brick: "dissolve + undoBar (Undo)", go: async () => {
      await clickEl(`document.querySelector('.kaona__main [data-kcascade-key="h2"] button[title="Supprimer"]')`);
      await waitFor(`document.querySelector('.kundo.is-on')`, 3000);
      await sleep(300);
      await clickEl(`document.querySelector('.kundo__btn')`);
    }, ready: `!document.querySelector('.kundo') && ${historyRows}.length === 3`,
    state: `${historyRows}.length === 3 && !window.__kfMock.deleted.includes('/api/history/h2')` },
  { id: "delete-commit", brick: "dissolve + undoBar (delay)", go: () => clickEl(`document.querySelector('.kaona__main [data-kcascade-key="h3"] button[title="Supprimer"]')`),
    ready: `!document.querySelector('.kundo') && window.__kfMock.deleted.includes('/api/history/h3')`, max: 9000,
    state: `window.__kfMock.deleted.includes('/api/history/h3') && !document.querySelector('[data-kcascade-key="h3"]')` },
  { id: "received", brick: "toast + counter (clip received)", go: () => ev(`window.__kfMock.receive('iPhone')`),
    ready: `!document.querySelector('.ktoast')`, max: 8000,
    state: `(() => { const c = document.querySelector('.nav__count'); return c && !c.hidden && c.textContent === '1'; })()` },
  { id: "to-settings", nav: true, brick: "(navigation)", go: () => clickEl(`document.querySelector('.side__foot .nav__item')`),
    ready: `!!document.querySelector('.kpill-host .kpill')`, state: `!!document.querySelector('.kpill-host .kpill')` },
  { id: "pill", brick: "pill (settings tabs)", go: () => clickEl(`document.querySelectorAll('.kpill-host > button')[1]`),
    state: `(() => { const h = document.querySelector('.kpill-host'); const p = h.querySelector('.kpill').getBoundingClientRect(); const b = h.querySelectorAll(':scope > button')[1].getBoundingClientRect();
      return Math.abs(p.left - b.left) < 1.5 && Math.abs(p.width - b.width) < 1.5; })()` },
  { id: "select", brick: "select (1.1)", go: () => clickEl(`document.querySelector('.kaona__main .kselect__btn')`), state: `!!document.querySelector('.kselect.is-open')` },
  { id: "select-close", brick: "select (1.1, Escape)", go: () => key("Escape", 27), state: `!document.querySelector('.kselect.is-open')` },
  { id: "pill-back", brick: "pill (back)", go: () => clickEl(`document.querySelectorAll('.kpill-host > button')[0]`),
    state: `(() => { const h = document.querySelector('.kpill-host'); const p = h.querySelector('.kpill').getBoundingClientRect(); const b = h.querySelectorAll(':scope > button')[0].getBoundingClientRect();
      return Math.abs(p.left - b.left) < 1.5; })()` },
  { id: "toggle", brick: "toggle.enhance (settings)", go: () => clickEl(`[...document.querySelectorAll('.kaona__main label .ktoggle[aria-checked="false"]')].find((b) => !b.closest('.ksons'))`, "tg"),
    state: `document.querySelector('[data-vt="tg"]').getAttribute('aria-checked') === 'true' && document.querySelector('[data-vt="tg"]').previousElementSibling.checked` },
  { id: "toggle-label", brick: "toggle.enhance (its label)", go: () => clickEl(`document.querySelector('[data-vt="tg"]').closest('label').querySelector('span')`),
    state: `document.querySelector('[data-vt="tg"]').getAttribute('aria-checked') === 'false'` },
  { id: "theme", brick: "themeRipple (cover)", go: () => clickEl(`[...document.querySelectorAll('.kaona__main button')].find((b) => { const s = b.querySelector('span[style]'); return s && /243, 244, 248/.test(s.getAttribute('style') || ''); })`),
    ready: `document.documentElement.dataset.theme === 'light'`, state: `document.documentElement.dataset.theme === 'light' && !document.querySelector('.kripple')` },
  { id: "theme-back", brick: "themeRipple (cover, back)", go: () => clickEl(`[...document.querySelectorAll('.kaona__main button')].find((b) => { const s = b.querySelector('span[style]'); return s && /18, 19, 26/.test(s.getAttribute('style') || ''); })`),
    ready: `document.documentElement.dataset.theme !== 'light'`, state: `document.documentElement.dataset.theme !== 'light' && !document.querySelector('.kripple')` },
  { id: "sound-type-off", brick: "toggle (sound type Clicks off)", go: () => clickEl(`document.querySelector('.ksons__ligne[data-groupe="click"] > .ktoggle')`, "ks"),
    state: `KaonaSons.groupeCoupe('click') && JSON.parse(localStorage.getItem('kaona:sons:off') || '[]').includes('click') && document.querySelector('[data-vt="ks"]').getAttribute('aria-checked') === 'false'` },
  { id: "sound-type-on", brick: "toggle (sound type Clicks on)", go: () => clickEl(`document.querySelector('.ksons__ligne[data-groupe="click"] > .ktoggle')`, "ks"),
    state: `!KaonaSons.groupeCoupe('click') && document.querySelector('[data-vt="ks"]').getAttribute('aria-checked') === 'true'` },
  { id: "sound-extra", brick: "toggle (Dictation starts off)", go: () => clickEl(`document.querySelector('.ksons__ligne[data-groupe="dict-start"] > .ktoggle')`, "ke"),
    state: `KaonaSons.groupeCoupe('dict-start') && !KaonaSons.groupeCoupe('toggles')` },
  { id: "sound-master-off", brick: "toggle (Interface sounds off)", go: () => clickEl(`document.querySelector('.ksons__ligne--general > .ktoggle')`, "km"),
    state: `KaonaSons.couper() && localStorage.getItem('kaona:sons') === 'off' && document.querySelector('.ksons__types').hidden` },
  { id: "sound-master-on", brick: "toggle (Interface sounds on)", go: () => clickEl(`document.querySelector('.ksons__ligne--general > .ktoggle')`, "km"),
    state: `!KaonaSons.couper() && !document.querySelector('.ksons__types').hidden && KaonaSons.groupeCoupe('dict-start') && !KaonaSons.groupeCoupe('click')` },
  { id: "sound-extra-back", brick: "toggle (Dictation starts on)", go: () => clickEl(`document.querySelector('.ksons__ligne[data-groupe="dict-start"] > .ktoggle')`, "ke"),
    state: `!KaonaSons.groupeCoupe('dict-start') && !localStorage.getItem('kaona:sons:off')` },
  { id: "to-clipboard", nav: true, brick: "(navigation)", go: () => clickEl(`document.querySelector('[data-kaona-clip-target]')`),
    ready: `!!${clipRow("c1")}`, state: `!!${clipRow("c1")} && document.querySelector('.nav__count').hidden` },
  { id: "like", brick: "like (pin a clip)", shot: "gesture-like", go: () => clickEl(`${clipRow("c1")}.querySelector('button.klike')`),
    ready: `${clipRow("c1")}.querySelector('button.klike').getAttribute('aria-pressed') === 'true'`,
    state: `${clipRow("c1")}.querySelector('button.klike').getAttribute('aria-pressed') === 'true' && !document.querySelector('.kburst')` },
  { id: "send", brick: "confirm (send to a device)", go: () => clickEl(`${clipRow("c1")}.querySelector('button[title="Send to device"], button[title*="Send"]')`, "send"),
    ready: `!document.querySelector('[data-vt="send"]').dataset.kaonaBusy && !document.querySelector('[data-vt="send"]').classList.contains('is-done')`, max: 6000,
    state: `!document.querySelector('[data-vt="send"]').classList.contains('is-done') && !document.querySelector('[data-vt="send"]').hasAttribute('aria-busy')` },
  { id: "copy-link", brick: "confirm + flyTo (share link)", go: () => clickEl(`${clipRow("c2")}.querySelector('button[title*="link"], button[title*="Link"]')`, "link"),
    ready: `!document.querySelector('[data-vt="link"]').dataset.kaonaBusy && !document.querySelector('[data-vt="link"]').classList.contains('is-done')`, max: 6000,
    state: `!document.querySelector('[data-vt="link"]').classList.contains('is-done') && !document.querySelector('.kfly')` },
  { id: "clip-search", brick: "cascade + highlight (clips)", go: async () => {
      await clickEl(`document.querySelector('input[type="search"]')`);
      await type("kaona");
    }, state: `document.querySelectorAll('[data-kcascade-key^="c"]').length === 1 && document.querySelectorAll('[data-kcascade-key^="c"] mark.kmark').length === 1` },
  { id: "clip-search-clear", brick: "cascade (back)", go: async () => {
      await ev(`(() => { const i = document.querySelector('input[type="search"]'); i.focus(); i.select(); })()`);
      await key("Backspace", 8);
    }, ready: `document.querySelectorAll('[data-kcascade-key^="c"]').length === 3`, state: `document.querySelectorAll('[data-kcascade-key^="c"]').length === 3` },
  { id: "clip-delete-undo", brick: "dissolve + undoBar (clip)", go: async () => {
      await clickEl(`${clipRow("c2")}.querySelector('button[title="Delete"], button[title*="elete"]')`);
      await waitFor(`document.querySelector('.kundo.is-on')`, 3000);
      await sleep(300);
      await clickEl(`document.querySelector('.kundo__btn')`);
    }, ready: `!document.querySelector('.kundo') && !!${clipRow("c2")}`, state: `!!${clipRow("c2")} && !window.__kfMock.deleted.includes('clip:c2')` },
];

async function shot(name, clip) {
  const r = await cdp.send("Page.captureScreenshot", Object.assign({ format: "png" }, clip ? { clip: Object.assign({ scale: 1 }, clip) } : {}));
  fs.mkdirSync(SHOTS, { recursive: true });
  fs.writeFileSync(path.join(SHOTS, name + ".png"), Buffer.from(r.data, "base64"));
}
async function toSoundSettings() {
  await clickEl(`document.querySelector('.side__foot .nav__item')`);
  if (!(await waitFor(`!!document.querySelector('.ksons')`, 5000))) throw new Error("sound settings not found");
  await ev(`document.querySelector('.ksons').scrollIntoView({ block: 'center' })`);
  await sleep(400);
}
const box = (sel) =>
  ev(`(() => { const r = document.querySelector(${J(sel)}).getBoundingClientRect(); return { x: Math.max(0, r.left - 56), y: Math.max(0, r.top - 16), width: r.width + 72, height: r.height + 32 }; })()`);
const ksRow = (g) => `document.querySelector('.ksons__ligne[data-groupe="${g}"] > .ktoggle')`;

/* Once, after the five modes: the Kit 1.3.0 sound checks. */
async function soundChecks() {
  const out = [];
  const check = async (id, expr) => {
    const e0 = errors.length;
    let ok = false, note = "";
    try {
      ok = !!(await ev(`!!(${expr})`));
    } catch (e) {
      note = String(e.message || e);
    }
    if (errors.length > e0) {
      ok = false;
      note += "console: " + errors.slice(e0).join(" | ");
    }
    out.push({ mode: "sounds", id, brick: "Kit 1.3.0 sounds", ok, note });
    log(`${ok ? "OK " : "NO "} sounds  ${id.padEnd(22)} ${note}`);
  };
  await ev(`localStorage.clear()`);
  await load("normal");
  await check("versions", `KaonaMotion.version === '1.3.0' && KaonaSons.version === '1.1.0' && typeof KaonaSons.reglages === 'function' && KaonaSons.__groupFilter === true`);
  await toSoundSettings();
  await check("one-switch-per-type", `['hover','click','toggles','notify','feedback','windows','dict-start','dict-stop','dict-done','dict-cancel','dict-error'].every((g) => document.querySelector('.ksons__ligne[data-groupe="' + g + '"] > .ktoggle'))`);
  await check("english-labels", `document.querySelector('.ksons__ligne--general .ksons__titre').textContent === 'Interface sounds' && document.querySelector('.ksons__ligne[data-groupe="hover"] .ksons__titre').textContent === 'Hover (mouse over)'`);
  if (SHOTS) await shot("settings-sounds", await box(".ksons"));
  // a muted type is silent, the other types and the dictation cues still play (the audio is muted in Chrome)
  await clickEl(ksRow("click"));
  await sleep(400);
  await check("muted-type-silent", `KaonaSons.jouer('click') === false && KaonaSons.jouer('done') === true && KaonaSons.jouerBrut('click') === true`);
  if (SHOTS) await shot("settings-sounds-clicks-off", await box(".ksons"));
  // hover for real: the mouse over a sidebar row plays one sound (a gain node), none once the type is off
  const hoverSounds = async () => {
    await ev(`(() => { if (!window.__kgain) { const o = AudioContext.prototype.createGain; window.__kgain = 0;
      AudioContext.prototype.createGain = function () { window.__kgain++; return o.apply(this, arguments); }; } })()`);
    const p = await ev(`(() => { const r = document.querySelectorAll('.nav__item[data-kaona-survol]')[2].getBoundingClientRect(); return { x: r.left + 20, y: r.top + r.height / 2 }; })()`);
    await mouse("mouseMoved", 700, 900, { button: "none", clickCount: 0 });
    await sleep(120);
    const g0 = await ev("window.__kgain");
    await mouse("mouseMoved", p.x, p.y, { button: "none", clickCount: 0 });
    await sleep(200);
    return (await ev("window.__kgain")) - g0;
  };
  const hoverOn = await hoverSounds();
  await toSoundSettings();
  await clickEl(ksRow("hover"));
  await sleep(400);
  const hoverOff = await hoverSounds();
  await check("hover-mouse-on-lists", `${J(hoverOn)} >= 1 && ${J(hoverOff)} === 0`);
  await check("hover-type-silent", `KaonaSons.groupeCoupe('hover') && KaonaSons.jouer('hover') === false && document.querySelectorAll('.nav__item[data-kaona-survol]').length >= 3`);
  // the switches moved to the Kit toggle: one click, one flip (and back)
  const flips = async (label, expr) => {
    const btn = `document.querySelector('.kaona__main .ktoggle[aria-label=${J(label)}]')`;
    const before = await ev(`!!(${expr})`);
    await clickEl(btn);
    await sleep(500);
    const once = await ev(`!!(${expr})`);
    await clickEl(btn);
    await sleep(500);
    const back = await ev(`!!(${expr})`);
    return once === !before && back === before;
  };
  const calmOk = await flips("Reduce animations", `document.documentElement.classList.contains('kaona-calm') && localStorage.getItem('kaona:calm') === '1'`);
  await check("switch-reduce-animations", `${J(calmOk)}`);
  const coverOk = await flips("Living Cover (Ambient Halo)", `localStorage.getItem('kaona_living_cover') !== '0'`);
  await check("switch-living-cover", `${J(coverOk)}`);
  // the settings survive a restart (reload, same profile)
  await load("normal");
  await toSoundSettings();
  await check("survives-reload", `KaonaSons.groupeCoupe('click') && KaonaSons.groupeCoupe('hover') && ${ksRow("click")}.getAttribute('aria-checked') === 'false'`);
  // the settings saved before 1.3.0 (Flow's own key and format) are kept, dict-* ids included
  await ev(`localStorage.setItem('kaona:sons:off', '["hover","dict-start"]'); localStorage.setItem('kaona:sons', 'on')`);
  await load("normal");
  await toSoundSettings();
  await check("legacy-settings-read", `!KaonaSons.couper() && KaonaSons.groupeCoupe('hover') && KaonaSons.groupeCoupe('dict-start') && !KaonaSons.groupeCoupe('click')
    && ${ksRow("hover")}.getAttribute('aria-checked') === 'false' && ${ksRow("dict-start")}.getAttribute('aria-checked') === 'false'`);
  await clickEl(ksRow("windows"));
  await sleep(400);
  await check("legacy-ids-kept", `(() => { const l = JSON.parse(localStorage.getItem('kaona:sons:off')); return ['hover', 'dict-start', 'windows'].every((x) => l.includes(x)); })()`);
  await ev(`localStorage.clear()`);
  return out;
}

async function load(mode) {
  await cdp.send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-reduced-motion", value: mode === "reduced" ? "reduce" : "no-preference" }] });
  await cdp.send("Page.navigate", { url: `http://127.0.0.1:${PORT_HTTP}/` });
  const t0 = Date.now();
  while (Date.now() - t0 < 15000) {
    try {
      if (await ev(`document.readyState === 'complete' && !!window.KaonaMotion && document.querySelectorAll('.kaona__main [data-kcascade-key]').length >= 3`)) break;
    } catch (e) {
      /* navigating */
    }
    await sleep(100);
  }
  if (mode === "calm") await ev(`document.documentElement.classList.add('kaona-calm')`);
  if (mode === "lite") await ev(`document.documentElement.classList.add('kaona-lite')`);
  if (mode === "perf") await ev(`document.documentElement.dataset.perf = 'low'`);
  await sleep(2500); // the first cascade of the page ends
}

async function pass(mode) {
  await load(mode);
  const rows = [];
  for (const g of GESTURES) {
    if (ONLY && !ONLY.has(g.id) && !g.nav) continue;
    const e0 = errors.length;
    const r0 = await ev("window.__kraf");
    let ok = true, note = "", a1 = 0, a2 = 0, rafDuring = 0, rafAfter = 0, state = false;
    try {
      await g.go();
      await sleep(mode === "normal" ? 60 : 30);
      a1 = await nAnim();
      if (SHOTS && g.shot && mode === "normal") await shot(g.shot);
      if (g.mid && !(await waitFor(g.mid, 1200))) {
        ok = false;
        note += "intermediate state missing; ";
      }
      let tReady = Date.now();
      if (g.ready) {
        if (!(await waitFor(g.ready, g.max || 9000))) {
          ok = false;
          note += "app wait never ended; ";
        }
        tReady = Date.now();
        if (mode === "normal") a1 = Math.max(a1, await nAnim());
      }
      if (mode === "normal") {
        await sleep(Math.max(0, tReady + 2000 - Date.now()));
        a2 = await nAnim();
        if (a2) note += "running at 2 s: " + (await whichAnims()).join(", ") + "; ";
        const r1 = await ev("window.__kraf");
        rafDuring = r1 - r0;
        await sleep(1000);
        rafAfter = (await ev("window.__kraf")) - r1;
        if (!g.nav && a1 === 0) {
          ok = false;
          note += "no animation at the gesture (empty test); ";
        }
        if (a2 !== 0) ok = false;
      } else {
        const fades = await nFades();
        a1 = await nMotion();
        if (fades) note += fades + " opacity fade(s) <= 200 ms (allowed); ";
        if (a1 !== 0) {
          ok = false;
          note += "motion despite the guard-rail: " + (await whichAnims()).join(", ") + "; ";
        }
        await sleep(150);
        a2 = await nMotion();
        if (a2 !== 0) {
          ok = false;
          note += "motion afterwards: " + (await whichAnims()).join(", ") + "; ";
        }
        rafDuring = (await ev("window.__kraf")) - r0;
      }
      state = await ev(`!!(${g.state})`);
      if (!state) {
        ok = false;
        note += "final state missing; ";
      }
      if (rafDuring || rafAfter) {
        ok = false;
        note += "rAF called; ";
      }
    } catch (e) {
      ok = false;
      note += String(e.message || e);
    }
    const errs = errors.slice(e0);
    if (errs.length) {
      ok = false;
      note += "console: " + errs.join(" | ");
    }
    rows.push({ mode, id: g.id, brick: g.brick, animAtGesture: a1, animAt2s: a2, rafDuring, rafAfter, state, ok, note: note.trim() });
    log(`${ok ? "OK " : "NO "} ${mode.padEnd(7)} ${g.id.padEnd(17)} gesture:${String(a1).padStart(2)}  2s:${a2}  rAF:${rafDuring}/${rafAfter}  ${note}`);
  }
  const r0 = await ev("window.__kraf");
  await sleep(2000);
  const rest = { mode, id: "rest", brick: "page at rest (2 s)", animAtGesture: 0, animAt2s: await nAnim(), rafDuring: 0, rafAfter: (await ev("window.__kraf")) - r0, state: true };
  rest.ok = rest.animAt2s === 0 && rest.rafAfter === 0;
  rows.push(rest);
  log(`${rest.ok ? "OK " : "NO "} ${mode.padEnd(7)} rest              2s:${rest.animAt2s}  rAF:${rest.rafAfter}`);
  return rows;
}

async function main() {
  if (!fs.existsSync(path.join(DIST, "index.html"))) throw new Error("dist/ missing: npm run build first");
  if (!(await portFree(PORT_CDP))) throw new Error(`CDP port ${PORT_CDP} is taken: --cdp=other`);
  if (!(await portFree(PORT_HTTP))) throw new Error(`port ${PORT_HTTP} is taken: --http=other`);
  const srv = await server();
  fs.mkdirSync(PROFILE, { recursive: true });
  const chrome = spawn(findChrome(), ["--headless=new", `--remote-debugging-port=${PORT_CDP}`, `--user-data-dir=${PROFILE}`, "--mute-audio", "--no-first-run",
    "--no-default-browser-check", "--disable-extensions", "--disable-background-networking", "--disable-component-update", "--disable-sync",
    "--disable-features=Translate,MediaRouter", "--lang=en-US", "--window-size=1440,1000", "--force-device-scale-factor=1", "about:blank"], { stdio: "ignore" });
  const end = async () => {
    try {
      // Our own headless Chrome (started above), by its process id.
      if (process.platform === "win32") execFileSync("taskkill", ["/PID", String(chrome.pid), "/T", "/F"], { stdio: "ignore" });
      else chrome.kill("SIGKILL");
    } catch (e) {
      /* gone */
    }
    srv.close();
    for (let k = 0; k < 10; k++) {
      try {
        fs.rmSync(PROFILE, { recursive: true, force: true });
        break;
      } catch (e) {
        await sleep(300);
      }
    }
  };
  let result = null;
  try {
    let list = null;
    for (let k = 0; k < 60 && !list; k++) {
      try {
        list = await (await fetch(`http://127.0.0.1:${PORT_CDP}/json/list`)).json();
      } catch (e) {
        await sleep(250);
      }
    }
    const page = list && list.find((x) => x.type === "page");
    if (!page) throw new Error("Chrome does not answer on " + PORT_CDP);
    cdp = await Cdp.open(page.webSocketDebuggerUrl);
    cdp.on((m, p) => {
      if (m === "Runtime.exceptionThrown") errors.push("exception: " + ((p.exceptionDetails.exception && p.exceptionDetails.exception.description) || p.exceptionDetails.text));
      else if (m === "Runtime.consoleAPICalled" && (p.type === "error" || p.type === "warning")) errors.push(p.type + ": " + p.args.map((a) => a.value || a.description).join(" "));
      else if (m === "Log.entryAdded" && (p.entry.level === "error" || /Content Security Policy/i.test(p.entry.text))) errors.push("log: " + p.entry.text);
    });
    await cdp.send("Page.enable");
    await cdp.send("Runtime.enable");
    await cdp.send("Log.enable");
    await cdp.send("Page.addScriptToEvaluateOnNewDocument", { source: RAF });
    await cdp.send("Emulation.setDeviceMetricsOverride", { width: 1440, height: 1000, deviceScaleFactor: 1, mobile: false });
    await load("normal");
    const version = await ev("window.KaonaMotion && window.KaonaMotion.version");
    const rows = [];
    for (const m of MODES) rows.push(...(await pass(m)));
    if (!ONLY) rows.push(...(await soundChecks()));
    result = { date: new Date().toISOString(), chrome: (await (await fetch(`http://127.0.0.1:${PORT_CDP}/json/version`)).json()).Browser, kit: version, rows };
  } finally {
    await end();
  }
  const nOk = result.rows.filter((l) => l.ok).length;
  log(`\n${result.chrome}, Kaona Kit ${result.kit}: ${nOk}/${result.rows.length} OK`);
  if (A.out) fs.writeFileSync(A.out, JSON.stringify(result, null, 2));
  process.exitCode = nOk === result.rows.length && result.kit === "1.3.0" ? 0 : 1;
}
main().catch((e) => {
  console.error("verify-motion-flow:", e.message || e);
  process.exitCode = 2;
});
