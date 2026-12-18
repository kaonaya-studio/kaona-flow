import { WebDictation, isWebDemo, webApiFetch } from "./webDictation";

export const ENGINE_HTTP = "http://127.0.0.1:18765";
export const ENGINE_WS = "ws://127.0.0.1:18765/ws";

// The engine requires its local token. The Electron main process reads it from the
// user's profile and also adds it to every request to the engine; the renderer sends it too.
export function engineToken(): string {
  try {
    return window.kaonaElectron?.getEngineToken?.() || "";
  } catch {
    return "";
  }
}

export function engineHeaders(extra: Record<string, string> = {}): Record<string, string> {
  const token = engineToken();
  return token ? { ...extra, "X-Kaona-Token": token } : extra;
}

// A browser cannot set headers on a WebSocket: the token travels as a subprotocol, and the
// engine answers with the plain "kaona" subprotocol.
export function openEngineSocket(): WebSocket {
  const token = engineToken();
  const ws = token ? new WebSocket(ENGINE_WS, ["kaona", `kaona-token.${token}`]) : new WebSocket(ENGINE_WS);
  const dictation = webDictation();
  if (dictation) {
    // Web demo: the browser's dictation speaks to the screens through their engine socket.
    const unsubscribe = dictation.subscribe((evt) => {
      if (ws.readyState === 3) {
        unsubscribe();
        return;
      }
      const msg = { data: JSON.stringify(evt) } as MessageEvent;
      try {
        ws.onmessage?.(msg);
      } catch {
        /* the screen's own handler */
      }
    });
  }
  return ws;
}

// ─── Web demo dictation (Kaona Studio, src/webDictation.ts) ───────────────────
let webDictationSingleton: WebDictation | null | undefined;

/** The browser's dictation in the web demo, null in the desktop app. */
export function webDictation(): WebDictation | null {
  if (webDictationSingleton !== undefined) return webDictationSingleton;
  if (!isWebDemo()) {
    webDictationSingleton = null;
    return null;
  }
  const dictation = new WebDictation();
  webDictationSingleton = dictation;
  // The shim's own Right Ctrl listener (on window, bubbling) would start its fixed-sentence
  // dictation: this one runs first, in the capture phase, and keeps the key for itself.
  window.addEventListener(
    "keydown",
    (e) => {
      if (e.code !== "ControlRight" || e.repeat) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      void dictation.toggle("hands_free");
    },
    { capture: true }
  );
  return dictation;
}

export type EngineSetupState = "ready" | "needs-consent" | "installing" | "failed";

export type WindowPrefs = {
  closeToBackground: boolean;
  hideFromDockWhenMinimized: boolean;
  /** No tray / menu bar icon: hiding from the Dock or taskbar is refused by the main process. */
  trayAvailable: boolean;
};

declare global {
  interface Window {
    kaonaElectron?: {
      getEngineToken?: () => string;
      getPathForFile?: (file: File) => string;
      getSystemLocale?: () => string;
      setUiLanguage?: (lang: string) => void;
      setDictationLanguage?: (lang: string) => void;
      setPillIgnoreMouse: (ignore: boolean) => void;
      setPillActiveOverlay?: (active: boolean) => void;
      setPillFocusable?: (focusable: boolean) => void;
      setPillCaptureProtection?: (hide: boolean) => void;
      setPillHitRects?: (rects: { x: number; y: number; w: number; h: number }[]) => void;
      startPillDrag?: () => void;
      endPillDrag?: (save?: boolean) => void;
      setPillAnchor?: (anchor: string) => void;
      resetPillPosition?: () => void;
      openDashboard: () => void;
      minimizeDashboard: () => void;
      maximizeDashboard: () => void;
      closeDashboard: () => void;
      resizeDashboardBegin?: (edge: string, x: number, y: number) => void;
      resizeDashboardMove?: (x: number, y: number) => void;
      resizeDashboardEnd?: () => void;
      onDashboardMaximized?: (cb: (maximized: boolean) => void) => () => void;
      quitApp: () => void;
      movePillBy: (dx: number, dy: number, fromEngine?: boolean, x?: number, y?: number, reset?: boolean) => void;
      openExternal?: (url: string) => void;
      checkMacUpdate?: () => Promise<string>;
      /** macOS: mac-updater.cjs found a newer version. */
      onUpdateAvailable?: (cb: (info: { version: string }) => void) => () => void;
      /** Settings > Startup & System Tray (electron/window-prefs.cjs). */
      appShortcuts?: {
        sync: (list: { id: string; combo: string }[]) => Promise<{ id: string; ok: boolean; reason?: string }[]>;
        onFire: (cb: (id: string) => void) => () => void;
      };
      isWisprFlowRunning?: () => Promise<boolean>;
      windowPrefs?: {
        get: () => Promise<WindowPrefs>;
        set: (patch: Partial<Omit<WindowPrefs, "trayAvailable">>) => Promise<WindowPrefs>;
      };
      /** Microsoft Store (MSIX) build: the Store updates the app. */
      windowsStore?: boolean;
      engineSetup?: {
        getState: () => Promise<EngineSetupState>;
        start: () => Promise<EngineSetupState>;
      };
      setVisionActive?: (active: boolean) => void;
      resizeVisionBy?: (dw: number, dh: number) => void;
      toggleVisionLock?: () => void;
      onVisionState?: (cb: (data: any) => void) => () => void;
      clipboard?: KaonaClipboardBridge;
    };
  }
}

// ─── Kaona Clipboard (electron/clipboard-hub.cjs) ───
export type ClipboardExpiry = "24h" | "7d" | "30d" | "forever";

export interface ClipboardItemView {
  id: string;
  kind: "text" | "image" | "video" | "file";
  title?: string;
  textPreview?: string;
  fileName?: string;
  mimeType?: string;
  thumbnailDataUrl?: string;
  shareUrl?: string;
  cloudSynced: boolean;
  expiresIn?: ClipboardExpiry;
  /** The date the relay gave the share (ISO), when it sent one. */
  expiresAt?: string;
  deviceName?: string;
  sizeBytes: number;
  pinned: boolean;
  createdAt?: string;
  expired: boolean;
}

/** A computer paired over kaona-lan: its key was checked at pairing, the name is chosen here. */
export interface ClipboardPeerView {
  id: string;
  nickname: string;
  platform: string;
  shortId: string;
}

export interface ClipboardDevicesView {
  listening: boolean;
  /** This computer's addresses while sharing is on (to type on the other one, code pairing). */
  addresses: string[];
  shortId: string;
  /** False when the OS keystore is unavailable: pairings last until the app quits. */
  persistent: boolean;
  pairing: { mode: "qr" | "code"; expiresAt: number; qrSvg: string } | null;
  peers: ClipboardPeerView[];
}

export interface ClipboardHubView {
  lanIp: string;
  lanPort: number;
  dropUrl: string;
  qrSvg: string;
  iphoneHubUrl: string;
  iphoneQrSvg: string;
}

export interface ClipboardState {
  ok: boolean;
  lanHubEnabled: boolean;
  hubRunning: boolean;
  devices: ClipboardDevicesView;
  defaultExpiry: ClipboardExpiry;
  strictLocal: boolean;
  syncKeyLocked: boolean;
  /** "ABCD-1234": first 8 hex digits of the relay key's SHA-256 (the phones show the same). */
  syncKeyFingerprint?: string;
  hub: ClipboardHubView | null;
  items: ClipboardItemView[];
}

export interface KaonaClipboardBridge {
  getState: () => Promise<ClipboardState>;
  setHubEnabled: (enabled: boolean) => Promise<ClipboardState>;
  setExpiry: (expiry: ClipboardExpiry) => Promise<ClipboardState>;
  addText: (text: string) => Promise<{ ok: boolean; copied?: boolean; error?: string }>;
  addFiles: () => Promise<{ ok: boolean; added?: number; copied?: boolean; canceled?: boolean }>;
  pasteFromOs: () => Promise<{ ok: boolean; empty?: boolean }>;
  deleteItem: (id: string) => Promise<{ ok: boolean }>;
  togglePin: (id: string) => Promise<{ ok: boolean }>;
  copyLink: (id: string) => Promise<{ ok: boolean }>;
  sendToPeer: (itemId: string, peerId: string) => Promise<{ ok: boolean; refused?: boolean; canceled?: boolean; error?: string }>;
  syncCloud: () => Promise<{ ok: boolean; importedCount?: number; strictLocal?: boolean }>;
  pairStart: (mode: "qr" | "code") => Promise<{ ok: boolean; error?: string }>;
  pairCancel: () => Promise<{ ok: boolean }>;
  /** Copies the pairing link; it leaves the clipboard when the pairing window ends. */
  pairCopy: () => Promise<{ ok: boolean }>;
  pairWithLink: (uri: string) => Promise<{ ok: boolean; error?: string }>;
  pairWithCode: (address: string) => Promise<{ ok: boolean; error?: string }>;
  removeDevice: (peerId: string) => Promise<{ ok: boolean; canceled?: boolean; error?: string }>;
  /** New relay key. `pairingQrSvg` is empty in 100% Local mode. */
  regenerateKey?: () => Promise<ClipboardState & { pairingQrSvg?: string; error?: string }>;
  /** Kaona ID signed out or another account: drops the relay token kept by the main process. */
  resetRelayToken?: () => Promise<{ ok: boolean }>;
  onUpdated: (cb: (items: ClipboardItemView[]) => void) => () => void;
  /** Clips from another device only (LAN hub, relay). */
  onReceived?: (cb: (info: { count: number; deviceName: string }) => void) => () => void;
}

export interface HistoryEntry {
  id: string;
  created_at: string;
  timestamp_ms: number;
  raw_text: string;
  polished_text: string;
  selected_context?: string | null;
  mode: "dictation" | "hands_free" | "command" | string;
  pipeline_mode: string;
  llm_provider: string;
  llm_model: string;
  app_name: string;
  app_exe: string;
  window_title: string;
  style_id: string;
  audio_path?: string | null;
  duration_sec: number;
  word_count: number;
  wpm: number;
  asr_latency_ms: number;
  llm_latency_ms: number;
  total_latency_ms: number;
  watchdog_recoveries: number;
  status: string;
  error_message?: string | null;
}

export interface DictionaryItem {
  id: string;
  word: string;
  replacement?: string | null;
  category: string;
  source: string;
  frequency_used: number;
  is_active: number;
  created_at: string;
}

export interface SnippetItem {
  id: string;
  trigger_phrase: string;
  expansion: string;
  category: string;
  frequency_used: number;
  is_active: number;
  created_at: string;
}

export interface StyleProfile {
  id: string;
  name: string;
  description: string;
  app_patterns: string[];
  tone_prompt: string;
  auto_format_lists: number;
  preserve_technical_terms: number;
  language?: string;
  is_builtin?: number;
  updated_at: string;
}

export interface NoteItem {
  id: string;
  title: string;
  content: string;
  created_at: string;
  updated_at: string;
  timestamp_ms: number;
}

export interface ConferenceSegment {
  id: string;
  speaker: string;
  cluster_id?: string | null;
  voice_sig?: { f0_hz?: number; centroid_hz?: number; low_ratio?: number } | null;
  start_sec: number;
  end_sec: number;
  timestamp_sec?: number;
  clock_time?: string | null;
  end_clock_time?: string | null;
  text: string;
  pitch_hz?: number;
  source?: string;
  detected_lang?: string;
  translated_text?: string | null;
  translated_lang?: string | null;
}

export interface ConferenceSpeakerSuggestion {
  id: string;
  target_speaker: string;
  cluster_id?: string | null;
  suggested_name: string;
  confidence: number;
  reason: string;
  evidence_quote: string;
  segment_id: string;
  start_sec: number;
  status: string;
  source?: string;
}

export interface ConferenceBookmark {
  id: string;
  timestamp_sec: number;
  timestamp_label: string;
  note: string;
  speaker?: string;
  created_at?: string;
  offset_sec?: number;
  timestamp?: string;
  wall_clock?: string;
  excerpt?: string;
}

export interface SpeakerVoiceprint {
  id: string;
  speaker_name: string;
  f0_hz: number;
  centroid_hz: number;
  low_ratio: number;
  sample_count: number;
  embedding_json?: string | null;
  model_kind?: string;
  updated_at: string;
}

export interface ContextBasketItem {
  id: string;
  index?: number;
  text?: string;
  content?: string;
  label: string;
  kind?: string;
  app_name: string;
  window_title: string;
  added_at?: string;
  created_at?: string;
}

export interface QuickRephraseVersionItem {
  pos: number;
  label: string;
  text: string;
  is_active: boolean;
}

export interface ConferenceCompactedData {
  auto_title?: string;
  context_overview?: string;
  compacted_narrative?: string;
  key_points?: string[];
  by_speaker?: Record<string, string[]>;
  action_items?: string[];
  topics?: string[];
  speaker_stats?: { speaker: string; turns: number; words: number }[];
  compacted_turns?: {
    speaker: string;
    start_sec?: number;
    end_sec?: number;
    timestamp_sec?: number;
    timestamp?: string;
    clock_time?: string | null;
    text: string;
    source?: string;
    detected_lang?: string;
    translated_text?: string | null;
    translated_lang?: string | null;
  }[];
  speaker_suggestions?: ConferenceSpeakerSuggestion[];
  dismissed_suggestions?: string[];
  bookmarks?: ConferenceBookmark[];
  ai_deep_synthesis?: string;
  translated_summary?: string | null;
  translated_lang?: string | null;
  translated_full_transcript?: string | null;
}

export interface ConferenceItem {
  id: string;
  title: string;
  participants: string[];
  segments: ConferenceSegment[];
  full_transcript: string;
  compacted_summary: string;
  compacted_data: ConferenceCompactedData;
  human_notes?: string | null;
  granola_summary?: string | null; // hybrid notes (field name kept: existing databases and synced accounts)
  audio_path?: string | null;
  duration_sec: number;
  word_count: number;
  status: "recording" | "completed" | string;
  created_at: string;
  updated_at: string;
  timestamp_ms: number;
}

export interface MemorySearchItem {
  doc_key: string;
  kind: "conference" | "dictation" | "note" | string;
  source_id: string;
  timestamp_ms: number;
  date_label: string;
  device_badge: string;
  title: string;
  snippet: string;
  full_text: string;
  audio_url?: string | null;
  score: number;
}

export interface MemoryAskResponse {
  ok: boolean;
  question: string;
  answer: string;
  provider: string;
  latency_ms: number;
  sources: MemorySearchItem[];
}

export interface AudioStorageStats {
  total_files: number;
  total_mb: number;
  wav_count: number;
  wav_mb: number;
  opus_count: number;
  opus_mb: number;
  estimated_opus_savings_mb: number;
  audio_opus_compression: boolean;
  audio_retention_days: number;
}

export interface StudioVoiceStatus {
  enabled: boolean;
  strength: number;
  model_ready: boolean;
  model_loaded: boolean;
  model_name: string;
  model_size_kb: number;
  vram_mb: number;
  nvidia_broadcast_detected: boolean;
  active_mic: string;
  bypass_reason?: string | null;
  last_latency_ms: number;
  last_snr_gain_db: number;
}

export interface MobilePairingInfo {
  enabled: boolean;
  port: number;
  hostname: string;
  selected_ip: string;
  lan_ips: string[];
  tailscale_ips: string[];
  listening_on: string[];
  /** https://<ip>:<port>/mic : aucun secret dans l'adresse. */
  continuity_url: string;
  /** kaonaspeech://pair?v=3&host&port&fp&pc : adresse et empreinte du certificat, aucun secret. */
  deeplink_uri: string;
  fingerprint: string;
  fingerprint_short: string;
  /** Code d'inscription à 8 chiffres, usage unique : affiché ici, saisi sur le téléphone, jamais dans le QR. */
  enrollment_code: string;
  /** Code de la page /mic (navigateur) : l'appareil inscrit n'aura que la dictée. */
  browser_enrollment_code?: string;
  enrollment_expires_in: number;
  qr_continuity_svg: string;
  qr_native_svg: string;
  devices: {
    id: string;
    name: string;
    platform: string;
    /** "full" (code de l'app) ou "continuity" (code navigateur : /ping et /continuity seulement). */
    scope?: "full" | "continuity";
    created_at: string;
    last_seen: string;
    last_ip: string;
  }[];
  /** Ancienne écoute HTTP en clair (apps pas encore mises à jour), désactivée par défaut. */
  legacy_enabled: boolean;
  legacy_port: number;
  legacy_devices: { ip: string; device: string; last_seen: string }[];
  legacy_deeplink_uri?: string;
  qr_legacy_svg?: string;
  remote_submit_enabled?: boolean;
}

export interface StatsData {
  total_dictations: number;
  total_words: number;
  total_duration_sec: number;
  avg_wpm: number;
  avg_latency_ms: number;
  total_watchdog_recoveries: number;
  words_today: number;
  words_this_week: number;
  minutes_saved: number;
  top_apps: { app_name: string; count: number; words: number }[];
}

export interface WhisperHardwareInfo {
  cuda_available: boolean;
  gpu_name: string;
  vram_total_mb: number;
  vram_free_mb: number;
  cpu_threads: number;
  ram_gb: number;
  recommended_model: string;
}

export interface WhisperModelCatalogItem {
  id: string;
  label: string;
  repo_id: string;
  approx_mb: number;
  tier: string;
  cached: boolean;
  active: boolean;
  recommended: boolean;
}

export interface WhisperModelDownloadState {
  status: "idle" | "downloading" | "completed" | "cancelled" | "error" | string;
  model_name?: string | null;
  percent: number;
  downloaded_mb: number;
  total_mb: number;
  speed_mbps: number;
  eta_sec: number;
  error?: string | null;
}

export interface WhisperHardwareModelStatus {
  hardware: WhisperHardwareInfo;
  active_model: string;
  active_model_cached: boolean;
  any_model_cached: boolean;
  cache_dir: string;
  models: WhisperModelCatalogItem[];
  download: WhisperModelDownloadState;
}

export interface UipiBridgeStatus {
  supported: boolean;
  engine_elevated: boolean;
  task_installed: boolean;
  /** Tâche d'une ancienne version (elle lance Python depuis le profil) : à réinstaller. */
  task_outdated?: boolean;
  /** L'exécutable du pont est fourni avec cette version. */
  bridge_available?: boolean;
  bridge_running: boolean;
  bridge_pid?: number | null;
  port?: number;
}

export interface DiarizationStatus {
  neural_ready: boolean;
  session_loaded: boolean;
  active_backend: "wespeaker_onnx_256" | "cepstral_64" | string;
  vram_mb: number;
  model_path: string;
  model_size_mb: number;
  last_latency_ms: number;
  load_error?: string | null;
  download: {
    status: string;
    percent: number;
    downloaded_mb: number;
    total_mb: number;
    error?: string | null;
  };
}

export interface VaultSummary {
  counts: {
    dictionary: number;
    snippets: number;
    styles: number;
    notes: number;
    history: number;
    conferences: number;
    voiceprints: number;
  };
  db_size_mb: number;
  audio_files: number;
  audio_size_mb: number;
  voice_clone_files: number;
  voice_clones_size_mb: number;
  local_snapshots: number;
  local_snapshots_mb: number;
  strict_local_only: boolean;
}

export interface VaultInspectResult {
  ok: boolean;
  encrypted: boolean;
  locked: boolean;
  size_mb: number;
  manifest?: Record<string, any> | null;
}

import { playKaonaSound, playDictationCue, KAONA_DICTATION_SOUNDS } from "./kaonaKit";

// Kaona Kit 1.0.0 WebAudio tactile sound cues (`KaonaSons`)
export function playSoundCue(type: "start" | "stop" | "cancel" | "copy" | "done" | "notify" | "error") {
  // Dictation cues have their own switches (Settings > Appearance > Interface sounds).
  if (KAONA_DICTATION_SOUNDS.some((e) => e.cue === type)) {
    playDictationCue(type);
  } else {
    playKaonaSound(type as Parameters<typeof playKaonaSound>[0]);
  }
}

export async function apiFetch<T = any>(path: string, options?: RequestInit): Promise<T> {
  const dictation = webDictation();
  if (dictation) {
    return (await webApiFetch(dictation, path, options, (p) => engineFetchJson(p, options))) as T;
  }
  return engineFetchJson<T>(path, options);
}

async function engineFetchJson<T>(path: string, options?: RequestInit): Promise<T> {
  const res = await fetch(`${ENGINE_HTTP}${path}`, {
    ...options,
    headers: engineHeaders({ "Content-Type": "application/json", ...((options?.headers as Record<string, string>) || {}) }),
  });
  if (!res.ok) {
    const text = await res.text();
    throw new Error(engineErrorMessage(text) || `HTTP ${res.status}`);
  }
  return res.json();
}

/** The engine's error as a sentence: FastAPI's `{"detail": "…"}` gives its text, anything else stays as sent. */
export function engineErrorMessage(text: string): string {
  try {
    const body = JSON.parse(text);
    if (body && typeof body.detail === "string" && body.detail.trim()) return body.detail.trim();
  } catch {
    /* not JSON: the text as it came */
  }
  return text;
}
