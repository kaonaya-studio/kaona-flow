// Web demo of Kaona Flow (Kaona Studio, /apps/kaona-speech): real dictation with the browser's
// speech recognition. The engine does not run on the web: the page's shim (kaona-web-shim.js, in
// kaona-studio) answers /api/* and the engine socket. Its own dictation always ended on a fixed
// sentence, so in the web demo the dictation routes stop here and never reach the shim.
//
// No imports and only erasable TypeScript: `node --test` loads this file as it is
// (scripts/web-dictation.test.mjs, with a fake recognizer). Nothing here plays a sound.

export type WebDictationNotice =
  | "unsupported" // no SpeechRecognition in this browser
  | "denied" // microphone or speech service refused
  | "no-mic" // no microphone found
  | "network" // the browser's speech service could not be reached
  | "language" // the browser's speech service does not know this language
  | "no-speech"; // nothing was heard

export type WebDictationEvent = Record<string, unknown> & { type: string };

type Listener = (evt: WebDictationEvent) => void;

/** BCP-47 tags for the 15 interface languages (src/i18n/languages.ts). */
const SPEECH_TAGS: Record<string, string> = {
  en: "en-US",
  fr: "fr-FR",
  es: "es-ES",
  de: "de-DE",
  it: "it-IT",
  pt: "pt-PT",
  nl: "nl-NL",
  pl: "pl-PL",
  tr: "tr-TR",
  ru: "ru-RU",
  ar: "ar-SA",
  sv: "sv-SE",
  ja: "ja-JP",
  ko: "ko-KR",
  zh: "zh-CN",
};

export function speechLangTag(lang: string | null | undefined): string {
  const code = String(lang || "").trim().toLowerCase().slice(0, 2);
  return SPEECH_TAGS[code] || "en-US";
}

/** Recognition errors after which listening again cannot help. */
const FATAL_ERRORS: Record<string, WebDictationNotice> = {
  "not-allowed": "denied",
  "service-not-allowed": "denied",
  "audio-capture": "no-mic",
  network: "network",
  "language-not-supported": "language",
};

/** The Electron renderer has the engine token; the web build has the shim instead. */
export function isWebDemo(win: any = typeof window !== "undefined" ? window : undefined): boolean {
  if (!win || !win.document) return false;
  if (typeof win.kaonaElectron?.getEngineToken === "function") return false;
  return !!win.document.querySelector?.('script[src*="kaona-web-shim"]');
}

export interface WebDictationDeps {
  SpeechRecognition?: any;
  getUserMedia?: (c: MediaStreamConstraints) => Promise<any>;
  writeClipboard?: (text: string) => Promise<void>;
  now?: () => number;
  setTimeout?: (fn: () => void, ms: number) => any;
  clearTimeout?: (h: any) => void;
  setInterval?: (fn: () => void, ms: number) => any;
  clearInterval?: (h: any) => void;
  /** How long stop() waits for the last results (onend) before it finishes anyway. */
  stopTimeoutMs?: number;
}

function browserDeps(): WebDictationDeps {
  const w: any = typeof window !== "undefined" ? window : {};
  const nav: any = typeof navigator !== "undefined" ? navigator : {};
  return {
    SpeechRecognition: w.SpeechRecognition || w.webkitSpeechRecognition,
    getUserMedia: nav.mediaDevices?.getUserMedia ? (c) => nav.mediaDevices.getUserMedia(c) : undefined,
    writeClipboard: nav.clipboard?.writeText ? (t) => nav.clipboard.writeText(t) : undefined,
  };
}

export class WebDictation {
  private deps: Required<Pick<WebDictationDeps, "now" | "setTimeout" | "clearTimeout" | "setInterval" | "clearInterval">> &
    WebDictationDeps;
  private listeners = new Set<Listener>();
  private rec: any = null;
  private listening = false;
  private stopping = false;
  private fatal: WebDictationNotice | null = null;
  private finalText = "";
  private interimText = "";
  private startedAt = 0;
  private mode = "hands_free";
  private levelTimer: any = null;
  private recEnded = true;
  private restarts: number[] = [];
  private stopPromise: Promise<any> | null = null;
  /** Grows at each start: a start still waiting for the microphone knows it was overtaken. */
  private session = 0;
  private endWaiters: Array<() => void> = [];
  private history: Record<string, unknown>[] = [];

  lang = "en";
  /** The sentence written when nothing real can be written (no API, microphone refused). */
  demoSentence = "Demo sentence: live dictation needs a browser with speech recognition.";

  constructor(deps: WebDictationDeps = browserDeps()) {
    this.deps = {
      now: () => Date.now(),
      setTimeout: (fn, ms) => setTimeout(fn, ms),
      clearTimeout: (h) => clearTimeout(h),
      setInterval: (fn, ms) => setInterval(fn, ms),
      clearInterval: (h) => clearInterval(h),
      stopTimeoutMs: 1500,
      ...deps,
    };
  }

  get isListening(): boolean {
    return this.listening;
  }

  get supported(): boolean {
    return typeof this.deps.SpeechRecognition === "function";
  }

  /** Entries written in this page, newest first (the shim's /api/history does not know them). */
  get entries(): Record<string, unknown>[] {
    return this.history.slice();
  }

  /** A correction made in the history list. */
  updateEntry(id: string, polishedText: string): boolean {
    const entry = this.history.find((e) => e.id === id);
    const text = String(polishedText || "").trim();
    if (!entry || !text) return false;
    entry.polished_text = text;
    entry.word_count = text.split(/\s+/).filter(Boolean).length;
    entry.demo = false;
    return true;
  }

  isOwnEntry(id: string): boolean {
    return this.history.some((e) => e.id === id);
  }

  removeEntry(id: string): boolean {
    const i = this.history.findIndex((e) => e.id === id);
    if (i === -1) return false;
    this.history.splice(i, 1);
    return true;
  }

  subscribe(fn: Listener): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  private emit(evt: WebDictationEvent) {
    for (const fn of Array.from(this.listeners)) {
      try {
        fn(evt);
      } catch {
        /* one listener does not stop the others */
      }
    }
  }

  private notice(kind: WebDictationNotice) {
    this.emit({ type: "web_dictation_notice", notice: kind });
  }

  async start(mode = "hands_free"): Promise<{ ok: boolean; state: string; notice?: WebDictationNotice }> {
    if (this.listening) return { ok: true, state: "listening" };
    const session = ++this.session;
    this.listening = true;
    this.stopping = false;
    this.fatal = null;
    this.finalText = "";
    this.interimText = "";
    this.mode = mode;
    this.startedAt = this.deps.now();
    this.emit({ type: "web_dictation_notice", notice: null });
    this.emit({ type: "state_changed", state: "listening", mode });
    this.emit({ type: "dictation_live_text", text: "" });

    if (!this.supported) return this.failAtStart("unsupported");

    // A clear answer when the microphone is refused. The stream is released at once: holding it
    // while the recognizer listens can starve the recognizer on some browsers (Android, Safari).
    if (this.deps.getUserMedia) {
      try {
        const stream = await this.deps.getUserMedia({ audio: true });
        try {
          stream?.getTracks?.().forEach((t: any) => t.stop());
        } catch {
          /* already stopped */
        }
      } catch (err: any) {
        if (session !== this.session || !this.listening) return { ok: true, state: "idle" };
        const name = String(err?.name || "");
        return this.failAtStart(name === "NotFoundError" || name === "OverconstrainedError" ? "no-mic" : "denied");
      }
      // Stopped, or stopped and started again, while the browser asked for the microphone.
      if (session !== this.session || !this.listening) return { ok: true, state: "idle" };
    }

    this.startLevels();
    this.openRecognizer();
    return { ok: true, state: "listening" };
  }

  /** Nothing can listen: the notice, then the demo sentence at once. */
  private async failAtStart(kind: WebDictationNotice): Promise<{ ok: boolean; state: string; notice?: WebDictationNotice }> {
    this.fatal = kind;
    this.notice(kind);
    await this.stop();
    return { ok: true, state: "idle", notice: kind };
  }

  private openRecognizer() {
    if (this.rec) {
      // Never two recognizers: the previous one lets the microphone go.
      const old = this.rec;
      this.rec = null;
      try {
        old.abort();
      } catch {
        /* already stopped */
      }
    }
    let rec: any;
    try {
      rec = new this.deps.SpeechRecognition();
    } catch {
      this.fatal = "unsupported";
      this.notice("unsupported");
      void this.stop();
      return;
    }
    this.rec = rec;
    this.recEnded = false;
    this.restarts = [];
    rec.lang = speechLangTag(this.lang);
    rec.continuous = true;
    rec.interimResults = true;
    rec.maxAlternatives = 1;
    rec.onresult = (event: any) => {
      if (this.rec !== rec) return;
      let interim = "";
      for (let i = event.resultIndex; i < event.results.length; i++) {
        const res = event.results[i];
        const text = String(res?.[0]?.transcript || "");
        if (res.isFinal) {
          const clean = text.trim();
          if (clean) this.finalText = this.finalText ? `${this.finalText} ${clean}` : clean;
        } else {
          interim += text;
        }
      }
      this.interimText = interim.trim();
      this.restarts = [];
      this.pulse = 1;
      this.emit({ type: "dictation_live_text", text: this.combined() });
    };
    rec.onerror = (event: any) => {
      if (this.rec !== rec) return;
      const code = String(event?.error || "");
      const kind = FATAL_ERRORS[code];
      if (kind) {
        this.fatal = kind;
        this.notice(kind);
      }
      // "aborted" and "no-speech": nothing to say, listening goes on.
    };
    rec.onend = () => {
      if (this.rec !== rec) return;
      if (this.listening && !this.stopping && !this.fatal) {
        // Chrome ends a continuous session on its own after a while: listen again. A service that
        // ends at once, again and again, is not answering: no endless loop.
        const now = this.deps.now();
        this.restarts = this.restarts.filter((t) => now - t < 4000);
        this.restarts.push(now);
        if (this.restarts.length <= 5) {
          try {
            rec.start();
            return;
          } catch {
            /* falls through: finished */
          }
        } else {
          this.fatal = "network";
          this.notice("network");
        }
      }
      this.recEnded = true;
      const waiters = this.endWaiters;
      this.endWaiters = [];
      waiters.forEach((w) => w());
      // Nothing listens any more (refused, unreachable): finish now, the button and the meter stop.
      if (this.fatal && this.listening && !this.stopping) void this.stop();
    };
    try {
      rec.start();
    } catch {
      this.recEnded = true;
      this.fatal = "unsupported";
      this.notice("unsupported");
      void this.stop();
    }
  }

  /** A level meter that needs no audio graph: it moves while listening, more when words arrive. */
  private pulse = 0;

  private startLevels() {
    if (this.levelTimer) this.deps.clearInterval(this.levelTimer);
    let tick = 0;
    this.levelTimer = this.deps.setInterval(() => {
      if (!this.listening) return;
      tick++;
      this.pulse = Math.max(0, this.pulse - 0.08);
      const bars: number[] = [];
      for (let i = 0; i < 16; i++) {
        const wave = Math.abs(Math.sin(tick / 3 + i * 0.55));
        bars.push(Math.min(1, 0.1 + wave * (0.18 + this.pulse * 0.6)));
      }
      this.emit({ type: "audio_level", bars, rms: bars.reduce((a, b) => a + b, 0) / 16 });
    }, 80);
  }

  private releaseAudio() {
    if (this.levelTimer) {
      this.deps.clearInterval(this.levelTimer);
      this.levelTimer = null;
    }
    this.emit({ type: "audio_level", bars: Array(16).fill(0.08) });
  }

  private combined(): string {
    return [this.finalText, this.interimText].filter(Boolean).join(" ").replace(/\s+/g, " ").trim();
  }

  /** Waits for the recognizer's last results (its onend), at most stopTimeoutMs. */
  private waitForEnd(): Promise<void> {
    if (!this.rec || this.recEnded) return Promise.resolve();
    return new Promise((resolve) => {
      let done = false;
      const finish = () => {
        if (done) return;
        done = true;
        this.deps.clearTimeout(timer);
        resolve();
      };
      const timer = this.deps.setTimeout(finish, this.deps.stopTimeoutMs ?? 1500);
      this.endWaiters.push(finish);
    });
  }

  stop(): Promise<{ ok: boolean; state: string; text: string; demo?: boolean; entry?: Record<string, unknown> }> {
    // A second click while the last results arrive gets the same answer, not a second entry.
    if (this.stopPromise) return this.stopPromise;
    if (!this.listening) return Promise.resolve({ ok: true, state: "idle", text: "" });
    this.stopPromise = this.finishStop().finally(() => {
      this.stopPromise = null;
    });
    return this.stopPromise;
  }

  private async finishStop(): Promise<{ ok: boolean; state: string; text: string; demo?: boolean; entry?: Record<string, unknown> }> {
    this.stopping = true;
    const rec = this.rec;
    if (rec) {
      const ended = this.waitForEnd();
      try {
        rec.stop();
      } catch {
        /* already stopped */
      }
      await ended;
    }
    this.rec = null;
    this.listening = false;
    this.stopping = false;
    this.releaseAudio();

    const spoken = this.combined();
    if (!spoken && !this.fatal && this.supported) {
      // Recognition worked but heard nothing: no demo sentence, the visitor is told so.
      this.notice("no-speech");
      this.emit({ type: "state_changed", state: "cancelled", mode: this.mode });
      return { ok: true, state: "idle", text: "" };
    }

    const demo = !spoken;
    const text = demo ? this.demoSentence : polish(spoken);
    const durationSec = Math.max(1, Math.round((this.deps.now() - this.startedAt) / 100) / 10);
    const words = text.split(/\s+/).filter(Boolean).length;
    const now = this.deps.now();
    const entry: Record<string, unknown> = {
      id: `h-web-${now}`,
      created_at: new Date(now).toISOString(),
      timestamp_ms: now,
      raw_text: demo ? text : spoken,
      polished_text: text,
      mode: this.mode,
      pipeline_mode: "browser",
      llm_provider: "none",
      llm_model: demo ? "demo" : "browser-speech",
      app_name: "Kaona Flow (Web)",
      app_exe: "Browser",
      window_title: "Kaona Flow",
      style_id: "default",
      duration_sec: durationSec,
      word_count: words,
      wpm: Math.round((words / Math.max(durationSec, 1)) * 60),
      status: "completed",
      demo,
    };
    this.history.unshift(entry);
    // The demo sentence never replaces what the visitor has on the clipboard.
    if (!demo && this.deps.writeClipboard) {
      this.deps.writeClipboard(text).catch(() => {});
    }
    this.emit({ type: "dictation_live_text", text });
    this.emit({ type: "state_changed", state: "injected", mode: this.mode });
    this.emit({ type: "history_updated", entry });
    return { ok: true, state: "idle", text, demo, entry };
  }

  async cancel(): Promise<{ ok: boolean; state: string }> {
    if (this.stopPromise) {
      await this.stopPromise;
      return { ok: true, state: "idle" };
    }
    if (!this.listening) return { ok: true, state: "idle" };
    const rec = this.rec;
    this.rec = null;
    this.listening = false;
    this.stopping = false;
    if (rec) {
      try {
        rec.abort();
      } catch {
        /* already stopped */
      }
    }
    this.releaseAudio();
    this.emit({ type: "dictation_live_text", text: "" });
    this.emit({ type: "state_changed", state: "cancelled", mode: this.mode });
    return { ok: true, state: "idle" };
  }

  async toggle(mode = "hands_free") {
    return this.listening || this.stopPromise ? this.stop() : this.start(mode);
  }
}

/** First letter up, a closing full stop when the sentence has none (scripts that use one). */
export function polish(raw: string): string {
  let s = String(raw || "").replace(/\s+/g, " ").trim();
  if (!s) return "";
  s = s.charAt(0).toUpperCase() + s.slice(1);
  if (/[A-Za-zÀ-ÖØ-öø-ÿ0-9]$/.test(s)) s += ".";
  return s;
}

/** Answers a dictation route of apiFetch in the web demo, or returns undefined to let it through. */
export async function handleWebDictationRoute(
  dictation: WebDictation,
  path: string,
  method: string,
  body?: unknown
): Promise<unknown | undefined> {
  const p = path.split("?")[0];
  const m = method.toUpperCase();
  if (p === "/api/dictation/toggle-handsfree" || p === "/api/dictation/start") {
    return p === "/api/dictation/start" ? dictation.start("hands_free") : dictation.toggle("hands_free");
  }
  if (p === "/api/dictation/stop") return dictation.stop();
  if (p === "/api/dictation/cancel") return dictation.cancel();
  if (p.startsWith("/api/history/")) {
    // The page's own dictations live here: the shim does not know them, nothing goes to it.
    const [rawId, action] = p.slice("/api/history/".length).split("/");
    const id = decodeURIComponent(rawId || "");
    if (!dictation.isOwnEntry(id)) return undefined;
    if (!action && m === "DELETE") return { ok: dictation.removeEntry(id) };
    if (!action && (m === "PUT" || m === "PATCH")) {
      let parsed: any = body;
      if (typeof body === "string") {
        try {
          parsed = JSON.parse(body);
        } catch {
          parsed = {};
        }
      }
      const ok = dictation.updateEntry(id, parsed?.polished_text);
      if (!ok) throw new Error("Empty text");
      return { ok: true, entry: dictation.entries.find((e) => e.id === id) };
    }
    // retry, copy…: nothing to redo for a browser dictation.
    return { ok: true };
  }
  return undefined;
}

/**
 * apiFetch in the web demo: the dictation routes answered here, /api/history with the page's own
 * dictations first, everything else sent on to the shim (engineFetch).
 */
export async function webApiFetch(
  dictation: WebDictation,
  path: string,
  options: { method?: string; body?: unknown } | undefined,
  engineFetch: (path: string) => Promise<unknown>
): Promise<unknown> {
  const method = options?.method || "GET";
  const answer = await handleWebDictationRoute(dictation, path, method, options?.body);
  if (answer !== undefined) return answer;
  const rest = await engineFetch(path);
  if (path.split("?")[0] === "/api/history" && method.toUpperCase() === "GET" && Array.isArray(rest)) {
    const search = (new URLSearchParams(path.split("?")[1] || "").get("search") || "").trim().toLowerCase();
    const mine = dictation.entries.filter((e) => !search || String(e.polished_text || "").toLowerCase().includes(search));
    return [...mine, ...rest];
  }
  return rest;
}
