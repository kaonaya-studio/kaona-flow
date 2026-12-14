import React, { useEffect, useRef, useState } from "react";
import { CURRENT_OS, IS_LINUX, IS_MAC, IS_WINDOWS_STORE, osText, shortcutLabel } from "../platform";
import { recordShortcutParts } from "../shortcutKeys";
import KaonaIdCard from "./KaonaIdCard";
import MacPermissionsCard from "./MacPermissionsCard";
import LinuxPermissionsCard from "./LinuxPermissionsCard";
import BugReportModal from "./BugReportModal";
import KaonaClipboardPanel from "./KaonaClipboardPanel";
import SubtitleStudioTab from "./SubtitleStudioTab";
import OnboardingTour from "./OnboardingTour";
import AskMemoryModal from "./AskMemoryModal";
import {
  StudioVoiceAndStorageCards,
  MobileMcpAndOtaCards,
  HardwareModelsAndDiarizationCards,
  SovereigntyVaultAndUipiCards,
} from "./SettingsAdvancedCards";
import { PillAppearanceStudioCard } from "./PillAppearanceStudioCard";
import {
  getLanguageOption,
  TranslationKey,
  UI_LANGUAGES,
  UiLanguageSetting,
  useI18n,
} from "../i18n/I18nContext";
import { LiveConferenceTranscript } from "./LiveConferenceTranscript";
import {
  AlertTriangle,
  ArrowLeftRight,
  Ban,
  Bookmark,
  BookOpen,
  Bot,
  Brain,
  Briefcase,
  Bug,
  Building2,
  CalendarClock,
  Check,
  CheckCircle2,
  ChevronDown,
  CircleHelp,
  ClipboardList,
  Clock,
  Code2,
  Columns2,
  Compass,
  Copy,
  Cpu,
  Dna,
  Download,
  Drama,
  ExternalLink,
  Eye,
  FileText,
  Film,
  Fingerprint,
  Flame,
  FolderOpen,
  Globe,
  Handshake,
  Headphones,
  KeyRound,
  Landmark,
  Languages,
  Layers,
  Lightbulb,
  ListChecks,
  Lock,
  Mail,
  MessageSquare,
  Mic,
  Minus,
  Moon,
  Pencil,
  PhoneCall,
  Pin,
  Play,
  Plus,
  RefreshCw,
  Rocket,
  RotateCcw,
  Ruler,
  ScrollText,
  Search,
  Send,
  Settings,
  ShieldCheck,
  Shuffle,
  SlidersHorizontal,
  Sparkles,
  Speech,
  Square,
  Star,
  Sun,
  Swords,
  Target,
  ThumbsUp,
  Trash2,
  Upload,
  User,
  UserCheck,
  Users,
  Volume2,
  VolumeX,
  Wand2,
  Wifi,
  WifiOff,
  Wrench,
  X,
  Zap,
} from "lucide-react";
import { InlineIcon, LangBadge } from "./InlineIcon";
import {
  flyToClipboardChip,
  isCalmMode,
  isSoundsMuted,
  KAONA_DICTATION_SOUNDS,
  playKaonaSound,
  setCalmMode,
  showKaonaToast,
} from "../kaonaKit";
import { KaonaCheck } from "./KaonaCheck";
import { WebDictationNotice } from "./WebDictationNotice";
import {
  KaonaConfirmLabel,
  KaonaCounter,
  KaonaHighlight,
  KaonaLikeIcon,
  KaonaSwapText,
  KaonaSoundSettings,
  KaonaToggleCheckbox,
  deleteWithUndo,
  kaonaThemeRipple,
  playKaonaLike,
  runKaonaConfirm,
  useKaonaCascade,
  useKaonaPill,
} from "./KaonaMotionKit";
import {
  apiFetch,
  CapturedEmailInfo,
  ConferenceItem,
  ContextBasketItem,
  DictionaryItem,
  EmailReplyResult,
  ENGINE_HTTP,
  engineHeaders,
  openEngineSocket,
  HistoryEntry,
  NoteItem,
  playSoundCue,
  SnippetItem,
  SpeakerVoiceprint,
  StatsData,
  StyleProfile,
  type WindowPrefs,
} from "../api";
import { setPreviewNonAdmin, useAdminMode } from "../adminMode";
import { KaonaSelect } from "./KaonaSelect";
import { EngineSetupCard } from "./EngineSetupCard";

type TabId =
  | "home"
  | "voice_companion"
  | "voice_clone"
  | "prompt_architect"
  | "email_reply"
  | "conference"
  | "subtitles"
  | "dictionary"
  | "snippets"
  | "styles"
  | "notes"
  | "clipboard"
  | "wispr"
  | "audio"
  | "settings";

function formatDayGroupLabel(tsMs: number, localeCode: string = "en"): string {
  const d = new Date(tsMs);
  const now = new Date();
  const todayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const yesterdayStart = todayStart - 86400000;
  try {
    const rtf = new Intl.RelativeTimeFormat(localeCode, { numeric: "auto" });
    if (tsMs >= todayStart) return rtf.format(0, "day").toUpperCase();
    if (tsMs >= yesterdayStart) return rtf.format(-1, "day").toUpperCase();
    return d
      .toLocaleDateString(localeCode, {
        weekday: "long",
        day: "numeric",
        month: "long",
      })
      .toUpperCase();
  } catch {
    if (tsMs >= todayStart) return "TODAY";
    if (tsMs >= yesterdayStart) return "YESTERDAY";
    return d.toDateString().toUpperCase();
  }
}

const KAONA_THEMES: Array<{
  id: string;
  i18nKey: "kaona-dark" | "oled-black" | "violet-studio" | "warm-amber" | "frosted-slate" | "light-cream";
  label: string;
  desc: string;
  swatchBg: string;
  swatchAccent: string;
}> = [
  {
    id: "default",
    i18nKey: "kaona-dark",
    label: "Sombre Kaona",
    desc: "Anthracite doux & reflets argent",
    swatchBg: "#121317",
    swatchAccent: "#e3e6ec",
  },
  {
    id: "oled",
    i18nKey: "oled-black",
    label: "Noir OLED",
    desc: "Noir pur contraste infini",
    swatchBg: "#000000",
    swatchAccent: "#c4a8ff",
  },
  {
    id: "violet",
    i18nKey: "violet-studio",
    label: "Violet Studio",
    desc: "Ambiance nocturne créative",
    swatchBg: "#171126",
    swatchAccent: "#d5b8ff",
  },
  {
    id: "warm",
    i18nKey: "warm-amber",
    label: "Ambre Chaud",
    desc: "Tons chauds apaisants",
    swatchBg: "#191512",
    swatchAccent: "#f0c987",
  },
  {
    id: "glass",
    i18nKey: "frosted-slate",
    label: "Verre Dépoli",
    desc: "Translucidité givrée moderne",
    swatchBg: "#161b24",
    swatchAccent: "#8fd3ff",
  },
  {
    id: "light",
    i18nKey: "light-cream",
    label: "Clair",
    desc: "Interface lumineuse de jour",
    swatchBg: "#f3f4f8",
    swatchAccent: "#14151a",
  },
];

type SettingsSectionId = "appearance" | "audio" | "shortcuts" | "voice_commands" | "account";

// Default sidebar width: the longest navigation label of the 15 languages ("Ondertitels & Bestanden",
// 23 characters) with its icon and badge fits on one line. Narrower, labels wrap (never cut).
const SIDEBAR_DEFAULT_WIDTH = 280;
// Windows and Linux: kaona-api's update check, the one the "Check for updates" button makes, also
// runs by itself 5 minutes after launch and every 6 hours, never in 100 % Strict
// Local mode nor in the Store build. macOS: mac-updater.cjs checks and tells the window.
const UPDATE_AUTO_FIRST_MS = 5 * 60 * 1000;
const UPDATE_AUTO_EVERY_MS = 6 * 60 * 60 * 1000;

export const Dashboard: React.FC = () => {
  const {
    lang,
    uiLanguageSetting,
    detectedSystemLang,
    setUiLanguage,
    syncFromSettingsPayload,
    t,
  } = useI18n();
  const [activeTab, setActiveTab] = useState<TabId>("home");
  const [settingsSection, setSettingsSection] = useState<SettingsSectionId>("appearance");
  const [kaonaTheme, setKaonaTheme] = useState<string>(() => {
    const saved = localStorage.getItem("kaona_theme") || "default";
    return KAONA_THEMES.some((t) => t.id === saved) ? saved : "default";
  });
  const [livingCoverOn, setLivingCoverOn] = useState<boolean>(() => {
    return localStorage.getItem("kaona_living_cover") !== "0";
  });
  const [soundsEnabled, setSoundsEnabled] = useState<boolean>(() => !isSoundsMuted());
  useEffect(() => {
    // The Kit sends "kaona-sons" on any sound setting change (this window, another one, the tray).
    const sync = () => setSoundsEnabled(!isSoundsMuted());
    window.addEventListener("kaona-sons", sync);
    return () => window.removeEventListener("kaona-sons", sync);
  }, []);
  const [calmMode, setCalmModeState] = useState<boolean>(() => isCalmMode());
  const [netBanner, setNetBanner] = useState<"offline" | "restored" | null>(
    typeof navigator !== "undefined" && navigator.onLine === false ? "offline" : null
  );
  const [sideWidth, setSideWidth] = useState<number>(() => {
    const w = Number(localStorage.getItem("kaona_side_width"));
    // 248 was the old default (kept by its double-click reset): it cut the longest labels.
    return w >= 200 && w <= 340 && w !== 248 ? w : SIDEBAR_DEFAULT_WIDTH;
  });
  const [styleSavedFlash, setStyleSavedFlash] = useState<string | null>(null);
  const [pillResetFlash, setPillResetFlash] = useState<boolean>(false);
  const [bugModalOpen, setBugModalOpen] = useState<boolean>(false);
  const [suiteBridgeStatus, setSuiteBridgeStatus] = useState<any>(null);
  const [uipiBridgeInfo, setUipiBridgeInfo] = useState<any>(null);
  const [diarizationInfo, setDiarizationInfo] = useState<any>(null);
  const [vramFreedFlash, setVramFreedFlash] = useState<boolean>(false);

  const isDark = kaonaTheme !== "light";

  useEffect(() => {
    if (kaonaTheme === "default") {
      delete document.documentElement.dataset.theme;
    } else {
      document.documentElement.dataset.theme = kaonaTheme;
    }
  }, [kaonaTheme]);

  const selectKaonaTheme = (themeId: string) => {
    if (!KAONA_THEMES.some((t) => t.id === themeId)) return;
    setKaonaTheme(themeId);
    localStorage.setItem("kaona_theme", themeId);
    apiFetch("/api/settings", {
      method: "PUT",
      body: JSON.stringify({ ui_theme: themeId === "light" ? "light" : "dark" }),
    }).catch(() => {});
  };

  const cycleKaonaTheme = () => {
    const idx = KAONA_THEMES.findIndex((t) => t.id === kaonaTheme);
    const next = KAONA_THEMES[(idx + 1) % KAONA_THEMES.length];
    selectKaonaTheme(next.id);
  };
  const toggleTheme = cycleKaonaTheme;

  const toggleLivingCover = () => {
    setLivingCoverOn((prev) => {
      const next = !prev;
      localStorage.setItem("kaona_living_cover", next ? "1" : "0");
      playKaonaSound(next ? "toggle-on" : "toggle-off");
      return next;
    });
  };

  const toggleCalmMode = () => {
    setCalmModeState((prev) => {
      const next = !prev;
      setCalmMode(next);
      playKaonaSound(next ? "toggle-on" : "toggle-off");
      return next;
    });
  };

  // s7·d5 — Network offline banner & Wi-Fi restored indicator
  useEffect(() => {
    let restoreTimer: number | null = null;
    const onOffline = () => {
      if (restoreTimer) window.clearTimeout(restoreTimer);
      setNetBanner("offline");
    };
    const onOnline = () => {
      if (restoreTimer) window.clearTimeout(restoreTimer);
      setNetBanner("restored");
      playKaonaSound("toggle-on");
      restoreTimer = window.setTimeout(() => setNetBanner(null), 2200);
    };
    window.addEventListener("offline", onOffline);
    window.addEventListener("online", onOnline);
    return () => {
      if (restoreTimer) window.clearTimeout(restoreTimer);
      window.removeEventListener("offline", onOffline);
      window.removeEventListener("online", onOnline);
    };
  }, []);

  // s1·b9 + s13·w5 + s9·b3 — a clip from another device (LAN hub, relay; never a local add): the
  // Kaona Kit toast, and the counter on the Kaona Clipboard entry (`counter`) until the tab opens.
  const [clipUnseen, setClipUnseen] = useState<number>(0);
  const activeTabRef = useRef<string>("home");
  useEffect(() => {
    const bridge = window.kaonaElectron?.clipboard;
    if (!bridge?.onReceived) return;
    const off = bridge.onReceived((info) => {
      const count = Math.max(1, Number(info?.count) || 1);
      if (activeTabRef.current !== "clipboard") setClipUnseen((n) => Math.min(99, n + count));
      showKaonaToast({
        title: "Kaona Flow",
        text: info?.deviceName ? t("clip.toast.received", { device: info.deviceName }) : t("clip.toast.receivedAny"),
        when: t("clip.toast.now"),
        timeout: 4000,
        sound: "notify",
        actions: [
          {
            label: t("clip.toast.open"),
            run: () => setActiveTab("clipboard"),
          },
        ],
      });
    });
    return () => off();
  }, [t]);
  useEffect(() => {
    activeTabRef.current = activeTab;
    if (activeTab === "clipboard") setClipUnseen(0);
  }, [activeTab]);

  const handleStartSidebarResize = (e: React.PointerEvent<HTMLDivElement>) => {
    e.preventDefault();
    const target = e.currentTarget;
    target.setPointerCapture?.(e.pointerId);
    const onMove = (ev: PointerEvent) => {
      const nextW = Math.max(200, Math.min(340, ev.clientX));
      setSideWidth(nextW);
      localStorage.setItem("kaona_side_width", String(nextW));
    };
    const onUp = () => {
      target.removeEventListener("pointermove", onMove);
      target.removeEventListener("pointerup", onUp);
      target.removeEventListener("pointercancel", onUp);
    };
    target.addEventListener("pointermove", onMove);
    target.addEventListener("pointerup", onUp);
    target.addEventListener("pointercancel", onUp);
  };

  const [engineState, setEngineState] = useState<string>("idle");
  const [engineMode, setEngineMode] = useState<string>("dictation");
  const [liveBars, setLiveBars] = useState<number[]>(Array(16).fill(0.08));

  // Version & Update checker state
  const [versionInfo, setVersionInfo] = useState<{
    version: string;
    build_date: string;
    edition: string;
    changelog?: string[];
  }>({
    version: "1.4.0",
    build_date: "2026-10-30",
    edition: "Kaona Studio • Dictée & Salon Vocal IA",
  });
  const [checkingUpdate, setCheckingUpdate] = useState<boolean>(false);
  const [updateBanner, setUpdateBanner] = useState<string | null>(null);
  // Windows / Linux: a newer version found by « Check for updates », installed from the same place (no detour through Advanced).
  const [updateOffer, setUpdateOffer] = useState<{ version: string; notes: string } | null>(null);
  // A newer version known to exist (it drives the window bar's icon; the banner can be dismissed).
  const [availableUpdate, setAvailableUpdate] = useState<{ version: string; notes: string } | null>(null);
  // Settings > Startup & System Tray: close / Dock behaviour, kept by the main process.
  const [windowPrefs, setWindowPrefs] = useState<WindowPrefs | null>(null);
  useEffect(() => {
    window.kaonaElectron?.windowPrefs?.get().then(setWindowPrefs).catch(() => {});
  }, []);
  const updateWindowPrefs = (patch: Partial<Omit<WindowPrefs, "trayAvailable">>) => {
    window.kaonaElectron?.windowPrefs?.set(patch).then(setWindowPrefs).catch(() => {});
  };
  const adminMode = useAdminMode();
  const [updatePhase, setUpdatePhase] = useState<"idle" | "downloading" | "installing" | "error">("idle");
  const [updatePct, setUpdatePct] = useState<number>(0);
  const [updateError, setUpdateError] = useState<string>("");

  // Wispr Flow import screen (profile read from the other app, only when the user opens it)
  const [wisprProfile, setWisprProfile] = useState<any>(null);

  // Data states
  const [stats, setStats] = useState<StatsData | null>(null);
  const [history, setHistory] = useState<HistoryEntry[]>([]);
  const [searchQuery, setSearchQuery] = useState<string>("");
  const [showRawMap, setShowRawMap] = useState<Record<string, boolean>>({});
  const [copiedId, setCopiedId] = useState<string | null>(null);
  const [retryingId, setRetryingId] = useState<string | null>(null);
  const [editingHistoryId, setEditingHistoryId] = useState<string | null>(null);
  const [editingHistoryText, setEditingHistoryText] = useState<string>("");
  const [llmStatus, setLlmStatus] = useState<any>(null);

  // Dictionary
  const [dictionary, setDictionary] = useState<DictionaryItem[]>([]);
  const [dictFilter, setDictFilter] = useState<string>("all");
  const [dictSearch, setDictSearch] = useState<string>("");
  const [dictOnlyReplacements, setDictOnlyReplacements] = useState<boolean>(false);
  const [editingDictId, setEditingDictId] = useState<string | null>(null);
  const [editingDictOrigWord, setEditingDictOrigWord] = useState<string>("");
  const [editingDictWord, setEditingDictWord] = useState<string>("");
  const [editingDictReplacement, setEditingDictReplacement] = useState<string>("");
  const [editingDictCategory, setEditingDictCategory] = useState<string>("kaona");
  const [newWord, setNewWord] = useState<string>("");
  const [newReplacement, setNewReplacement] = useState<string>("");
  const [newCategory, setNewCategory] = useState<string>("kaona");
  const dictImportRef = useRef<HTMLInputElement | null>(null);
  const [dictIoFlash, setDictIoFlash] = useState<string | null>(null);

  // Snippets
  const [snippets, setSnippets] = useState<SnippetItem[]>([]);
  const [newTrigger, setNewTrigger] = useState<string>("");
  const [newExpansion, setNewExpansion] = useState<string>("");
  const snipImportRef = useRef<HTMLInputElement | null>(null);
  const [snipIoFlash, setSnipIoFlash] = useState<string | null>(null);

  // Styles
  const [styles, setStyles] = useState<StyleProfile[]>([]);
  const [editingStyleId, setEditingStyleId] = useState<string | null>(null);
  const [stylePromptDraft, setStylePromptDraft] = useState<string>("");
  const [stylePatternsDraft, setStylePatternsDraft] = useState<string>("");
  const [styleLangDraft, setStyleLangDraft] = useState<string>("default");
  const [showNewStyleForm, setShowNewStyleForm] = useState<boolean>(false);
  const [newStyleName, setNewStyleName] = useState<string>("");
  const [newStyleDesc, setNewStyleDesc] = useState<string>("");
  const [newStylePatterns, setNewStylePatterns] = useState<string>("");
  const [newStylePrompt, setNewStylePrompt] = useState<string>("");
  const [newStyleLang, setNewStyleLang] = useState<string>("default");

  // Audio & GPU status
  const [audioData, setAudioData] = useState<any>(null);
  const [whisperStatus, setWhisperStatus] = useState<any>(null);
  const [ollamaStatus, setOllamaStatus] = useState<any>(null);

  // Notes / Scratchpad
  const [notes, setNotes] = useState<NoteItem[]>([]);
  const [activeNoteId, setActiveNoteId] = useState<string | null>(null);
  const [noteTitleDraft, setNoteTitleDraft] = useState<string>("");
  const [noteContentDraft, setNoteContentDraft] = useState<string>("");
  const [recordingShortcutKey, setRecordingShortcutKey] = useState<string | null>(null);
  const [recordedParts, setRecordedParts] = useState<string[]>([]);
  const recordedPartsRef = useRef<string[]>([]);

  // Settings & API Keys (cached in localStorage so UI never flashes 'unconfigured' while Python engine boots)
  const [settings, setSettings] = useState<Record<string, any>>(() => {
    try {
      const s = localStorage.getItem("kaona_cached_settings");
      return s ? JSON.parse(s) : {};
    } catch {
      return {};
    }
  });
  const [maskedKeys, setMaskedKeys] = useState<Record<string, { configured: boolean; masked: string }>>(() => {
    try {
      const m = localStorage.getItem("kaona_cached_masked_keys");
      return m ? JSON.parse(m) : {};
    } catch {
      return {};
    }
  });
  const [keyInputs, setKeyInputs] = useState<Record<string, string>>({
    GEMINI_API_KEY: "",
    XAI_API_KEY: "",
    DEEPSEEK_API_KEY: "",
    ANTHROPIC_API_KEY: "",
    OPENAI_API_KEY: "",
  });
  const [quickGeminiInput, setQuickGeminiInput] = useState<string>("");
  const [quickGeminiSaved, setQuickGeminiSaved] = useState<boolean>(false);
  const [testResult, setTestResult] = useState<any>(null);
  const [testingLlm, setTestingLlm] = useState<boolean>(false);
  const [importStatus, setImportStatus] = useState<string>("");
  const [autoLearnCandidate, setAutoLearnCandidate] = useState<{
    id?: string;
    original: string;
    corrected: string;
    autoSaved?: boolean;
  } | null>(null);
  const [sandboxText, setSandboxText] = useState<string>("");
  const [recoverableList, setRecoverableList] = useState<any[]>([]);
  const [retrievingId, setRetrievingId] = useState<string | null>(null);

  // Mode Conférence & Réunions (Mode Compacté + Mode Entier + Côte-à-Côte)
  const [conferences, setConferences] = useState<ConferenceItem[]>([]);
  const [activeConferenceId, setActiveConferenceId] = useState<string | null>(null);
  const [confViewMode, setConfViewMode] = useState<"compacted" | "full" | "split">("compacted");
  const [confTitleInput, setConfTitleInput] = useState<string>("");
  const [confParticipantsInput, setConfParticipantsInput] = useState<string[]>(["Vous", "Interlocuteur 2"]);
  const [newParticipantDraft, setNewParticipantDraft] = useState<string>("");
  const [liveActiveSpeaker, setLiveActiveSpeaker] = useState<string | null>(null);
  const [confSpeakerFilter, setConfSpeakerFilter] = useState<string>("all");
  const [renamingSpeaker, setRenamingSpeaker] = useState<string | null>(null);
  const [renameSpeakerDraft, setRenameSpeakerDraft] = useState<string>("");
  const [editingSegmentId, setEditingSegmentId] = useState<string | null>(null);
  const [editingSegmentText, setEditingSegmentText] = useState<string>("");
  const [showImportTranscriptModal, setShowImportTranscriptModal] = useState<boolean>(false);
  const [importTranscriptText, setImportTranscriptText] = useState<string>("");
  const [enrichingConferenceId, setEnrichingConferenceId] = useState<string | null>(null);
  const [confCopiedBadge, setConfCopiedBadge] = useState<string | null>(null);
  const [confSearchQuery, setConfSearchQuery] = useState<string>("");
  const [confQaQuestion, setConfQaQuestion] = useState<string>("");
  const [askingConfQa, setAskingConfQa] = useState<boolean>(false);
  const [confQaAnswers, setConfQaAnswers] = useState<
    Record<string, Array<{ question: string; answer: string; provider: string; latency_ms: number }>>
  >({});
  const [loopbackStatus, setLoopbackStatus] = useState<any>(null);
  const confAudioRef = useRef<HTMLAudioElement | null>(null);

  // v2.4.0: Global Cross-Device Memory (`Ctrl+K`), Non-Blocking Glassmorphism Onboarding & Hybrid Notes
  const [askMemoryOpen, setAskMemoryOpen] = useState<boolean>(false);
  const [onboardingOpen, setOnboardingOpen] = useState<boolean>(false);
  const onboardingCheckedRef = useRef<boolean>(false);
  const [confHumanNotesDraft, setConfHumanNotesDraft] = useState<string>("");
  const [savingHumanNotes, setSavingHumanNotes] = useState<boolean>(false);
  const [enrichingHybridNotes, setEnrichingHybridNotes] = useState<boolean>(false);
  const [humanNotesSavedFlash, setHumanNotesSavedFlash] = useState<boolean>(false);

  // Mode Prompt Architect state
  type PromptStyleId =
    | "structured"
    | "bug_fix"
    | "feature_spec"
    | "refactoring"
    | "checklist"
    | "concise";
  const [paRawInput, setPaRawInput] = useState<string>("");
  const [paStructuredOutput, setPaStructuredOutput] = useState<string>("");
  const [paTargetIde, setPaTargetIde] = useState<"antigravity" | "claude_code" | "cursor">("antigravity");
  const [paFormatStyle, setPaFormatStyle] = useState<PromptStyleId>("structured");
  const [paLoading, setPaLoading] = useState<boolean>(false);
  const [paMeta, setPaMeta] = useState<{
    provider?: string;
    model?: string;
    latency_ms?: number;
    workspace_terms?: string[];
  } | null>(null);
  const [paQuickKeyInput, setPaQuickKeyInput] = useState<string>("");
  const [paQuickKeySaved, setPaQuickKeySaved] = useState<string | null>(null);
  const [paCopied, setPaCopied] = useState<boolean>(false);

  // Conference Bilingual / Translation state
  const [confLangView, setConfLangView] = useState<"original" | "translated" | "bilingual">("bilingual");
  const [translatingConfId, setTranslatingConfId] = useState<string | null>(null);
  const [confTranslateError, setConfTranslateError] = useState<{ confId: string; message: string } | null>(null);
  const [confTargetLang, setConfTargetLang] = useState<string>("fr");

  // Automatic Call Detection state
  const [detectedCall, setDetectedCall] = useState<{
    app_name: string;
    window_title?: string;
  } | null>(null);

  // Vision-Aware (`Alt+!`) & Voice Commands Catalog & Conference Multi-Format Export state
  const [voiceCommandsCatalog, setVoiceCommandsCatalog] = useState<any[]>([]);
  const [lastVisionCapture, setLastVisionCapture] = useState<any>(null);
  const [showExportConfDrawer, setShowExportConfDrawer] = useState<boolean>(false);
  const [exportConfFormat, setExportConfFormat] = useState<string>("md_complete");
  const [exportIncludeTimestamps, setExportIncludeTimestamps] = useState<boolean>(true);
  const [exportLangMode, setExportLangMode] = useState<"bilingual" | "original" | "translated">("bilingual");
  const [exportIncludeCompacted, setExportIncludeCompacted] = useState<boolean>(true);
  const [exportIncludeFull, setExportIncludeFull] = useState<boolean>(true);
  const [exportingConf, setExportingConf] = useState<boolean>(false);
  const [exportedConfResult, setExportedConfResult] = useState<{
    filename: string;
    mime_type: string;
    content: string;
    saved_path?: string;
  } | null>(null);
  const [exportCopied, setExportCopied] = useState<boolean>(false);
  const [editingSuggestionId, setEditingSuggestionId] = useState<string | null>(null);
  const [editingSuggestionCustomName, setEditingSuggestionCustomName] = useState<string>("");

  // v2.1.0: Context Basket (`Alt+Shift+!`), Voiceprints, Conference Bookmarks (`Alt+B`), & Smart Email Reply (`Alt+M`)
  const [contextBasket, setContextBasket] = useState<ContextBasketItem[]>([]);
  const [newBasketText, setNewBasketText] = useState<string>("");
  const [newBasketLabel, setNewBasketLabel] = useState<string>("");
  const [voiceprints, setVoiceprints] = useState<SpeakerVoiceprint[]>([]);
  const [bookmarkNoteDraft, setBookmarkNoteDraft] = useState<string>("");
  const [bookmarkFlash, setBookmarkFlash] = useState<string | null>(null);

  // Smart Email Reply (`Alt+M`) state
  const [capturedEmail, setCapturedEmail] = useState<CapturedEmailInfo | null>(null);
  const [emailSourceText, setEmailSourceText] = useState<string>("");
  const [emailSenderName, setEmailSenderName] = useState<string>("");
  const [emailSubject, setEmailSubject] = useState<string>("");
  const [emailInstructions, setEmailInstructions] = useState<string>("");
  const [emailTone, setEmailTone] = useState<string>("professional");
  const [emailIntent, setEmailIntent] = useState<string>("auto");
  const [emailGeneratedReply, setEmailGeneratedReply] = useState<string>("");
  const [emailLoading, setEmailLoading] = useState<boolean>(false);
  const [emailCopied, setEmailCopied] = useState<boolean>(false);
  const [emailPasted, setEmailPasted] = useState<boolean>(false);
  const [emailHistory, setEmailHistory] = useState<EmailReplyResult[]>([]);
  const [emailMeta, setEmailMeta] = useState<{
    provider?: string;
    model?: string;
    latency_ms?: number;
  } | null>(null);
  const [emailAvailableModels, setEmailAvailableModels] = useState<
    Array<{ id: string; provider: string; model: string; label: string; configured?: boolean }>
  >([]);
  const [emailSelectedModelId, setEmailSelectedModelId] = useState<string>("");

  // v2.2.0-beta: Salon Vocal IA Temps Réel (Mode 1 : Appel Téléphonique Full-Duplex + Barge-In + Voix Générative Puck)
  const [vcMessages, setVcMessages] = useState<any[]>([]);
  const [vcVoices, setVcVoices] = useState<any[]>([]);
  const [vcBrains, setVcBrains] = useState<any[]>([]);
  const [vcClaudeCliInstalled, setVcClaudeCliInstalled] = useState<boolean>(true);
  const [vcSelectedBrain, setVcSelectedBrain] = useState<string>("gemini_argon");
  const [vcSelectedVoice, setVcSelectedVoice] = useState<string>("gemini:Fola");
  const [vcSpeechRate, setVcSpeechRate] = useState<string>("+0%");
  const [vcIncludeContext, setVcIncludeContext] = useState<boolean>(true);
  const [vcRecording, setVcRecording] = useState<boolean>(false);
  const [vcProcessing, setVcProcessing] = useState<boolean>(false);
  const [vcPlayingId, setVcPlayingId] = useState<string | null>(null);
  const [vcTextInput, setVcTextInput] = useState<string>("");
  const [vcError, setVcError] = useState<string | null>(null);
  const [vcCallActive, setVcCallActive] = useState<boolean>(false);
  const [vcCallPhase, setVcCallPhase] = useState<
    "idle" | "listening_waiting" | "user_speaking" | "thinking" | "ai_speaking"
  >("idle");
  const [vcCallSilenceMs, setVcCallSilenceMs] = useState<number>(460);
  const [vcBargeInEnabled, setVcBargeInEnabled] = useState<boolean>(true);
  // Input sensitivity / noise gate (Min) & Anti-Coupure Ceiling (Max) in [0.05..0.98]
  const [vcInputMinThreshold, setVcInputMinThreshold] = useState<number>(() => {
    const saved = Number(localStorage.getItem("kaona_vc_input_min"));
    return saved >= 0.05 && saved <= 0.80 ? saved : 0.24;
  });
  const [vcInputMaxThreshold, setVcInputMaxThreshold] = useState<number>(() => {
    const saved = Number(localStorage.getItem("kaona_vc_input_max"));
    return saved >= 0.25 && saved <= 0.99 ? saved : 0.68;
  });
  const [vcLiveDraftText, setVcLiveDraftText] = useState<string>("");
  const [vcPrivacyMode, setVcPrivacyMode] = useState<boolean>(false);
  const [vcZeroApiKey, setVcZeroApiKey] = useState<boolean>(false);
  const [vcVoiceMenuOpen, setVcVoiceMenuOpen] = useState<boolean>(false);
  const [vcBrainMenuOpen, setVcBrainMenuOpen] = useState<boolean>(false);
  const [vcVoiceFilterGender, setVcVoiceFilterGender] = useState<"all" | "female" | "male">("all");
  const [vcSelectedPersona, setVcSelectedPersona] = useState<string>("natural");

  // Mode Table Ronde / Débat Contradictoire à 2 Voix (Gemini 4 Argon + Claude Opus)
  const [vcRoundtableMode, setVcRoundtableMode] = useState<boolean>(false);
  const [vcRoundtableBrainA, setVcRoundtableBrainA] = useState<string>("gemini_argon");
  const [vcRoundtableVoiceA, setVcRoundtableVoiceA] = useState<string>("gemini:Fola");
  const [vcRoundtableBrainB, setVcRoundtableBrainB] = useState<string>("claude_max_opus");
  const [vcRoundtableVoiceB, setVcRoundtableVoiceB] = useState<string>("gemini:Tari");
  const [vcRoundtableStyle, setVcRoundtableStyle] = useState<string>("clash_constructif");

  // Studio Clonage Vocal Zero-Shot 100% Local (GPU CUDA)
  const [cloneStudioStatus, setCloneStudioStatus] = useState<any>(null);
  const [clonesList, setClonesList] = useState<any[]>([]);
  const [cloneSelectedId, setCloneSelectedId] = useState<string>("elise_studio_gpu");
  const [cloneNewName, setCloneNewName] = useState<string>("");
  const [cloneNewLang, setCloneNewLang] = useState<string>("fr-fr");
  const [cloneNewDesc, setCloneNewDesc] = useState<string>("");
  const [cloneRecordingMic, setCloneRecordingMic] = useState<boolean>(false);
  const [cloneCreating, setCloneCreating] = useState<boolean>(false);
  const [clonePreviewText, setClonePreviewText] = useState<string>(
    "Bonjour ! Voici le rendu de ma voix clonée cent pour cent en local sur GPU."
  );
  const [clonePreviewLoading, setClonePreviewLoading] = useState<boolean>(false);
  const [cloneLastLatencyMs, setCloneLastLatencyMs] = useState<number | null>(null);
  const [cloneFlashMsg, setCloneFlashMsg] = useState<string | null>(null);

  const vcSelectedVoiceRef = useRef<string>(vcSelectedVoice);
  const vcSelectedBrainRef = useRef<string>(vcSelectedBrain);
  const vcSpeechRateRef = useRef<string>(vcSpeechRate);
  const vcSelectedPersonaRef = useRef<string>(vcSelectedPersona);
  const vcRoundtableModeRef = useRef<boolean>(vcRoundtableMode);
  const vcRoundtableBrainARef = useRef<string>(vcRoundtableBrainA);
  const vcRoundtableVoiceARef = useRef<string>(vcRoundtableVoiceA);
  const vcRoundtableBrainBRef = useRef<string>(vcRoundtableBrainB);
  const vcRoundtableVoiceBRef = useRef<string>(vcRoundtableVoiceB);
  const vcRoundtableStyleRef = useRef<string>(vcRoundtableStyle);
  const vcInputMinThresholdRef = useRef<number>(vcInputMinThreshold);
  const vcInputMaxThresholdRef = useRef<number>(vcInputMaxThreshold);
  vcSelectedVoiceRef.current = vcSelectedVoice;
  vcSelectedBrainRef.current = vcSelectedBrain;
  vcSpeechRateRef.current = vcSpeechRate;
  vcSelectedPersonaRef.current = vcSelectedPersona;
  vcRoundtableModeRef.current = vcRoundtableMode;
  vcRoundtableBrainARef.current = vcRoundtableBrainA;
  vcRoundtableVoiceARef.current = vcRoundtableVoiceA;
  vcRoundtableBrainBRef.current = vcRoundtableBrainB;
  vcRoundtableVoiceBRef.current = vcRoundtableVoiceB;
  vcRoundtableStyleRef.current = vcRoundtableStyle;
  vcInputMinThresholdRef.current = vcInputMinThreshold;
  vcInputMaxThresholdRef.current = vcInputMaxThreshold;

  const vcAudioRef = useRef<HTMLAudioElement | null>(null);
  const vcAudioUrlRef = useRef<string | null>(null);
  const vcAudioCtxRef = useRef<AudioContext | null>(null);
  const vcWarmInputNodeRef = useRef<AudioNode | null>(null);
  const vcMasterGainRef = useRef<GainNode | null>(null);
  const vcFadeTimerRef = useRef<number | null>(null);
  const vcWasInterruptedRef = useRef<boolean>(false);
  const vcPcmNodesRef = useRef<AudioBufferSourceNode[]>([]);
  const vcNextPcmTimeRef = useRef<number>(0);
  const vcActiveStreamMsgIdRef = useRef<string | null>(null);
  const vcStreamDoneMsgIdRef = useRef<string | null>(null);
  const vcAudioStartTsRef = useRef<number>(0);
  const vcCallActiveRef = useRef<boolean>(false);
  const vcRecordingRef = useRef<boolean>(false);
  const vcProcessingRef = useRef<boolean>(false);
  const vcPlayingRef = useRef<boolean>(false);
  const vcHasSpokenInTurnRef = useRef<boolean>(false);
  const vcSpeechFramesRef = useRef<number>(0);
  const vcBargeInFramesRef = useRef<number>(0);
  const vcLastVoiceTsRef = useRef<number>(0);
  const vcPendingTranscriptRef = useRef<string>("");
  const vcShouldReplaceTurnRef = useRef<boolean>(false);
  const vcTurnGenIdRef = useRef<number>(0);
  const vcChatAbortRef = useRef<AbortController | null>(null);
  const vcTranscribingCountRef = useRef<number>(0);
  const vcBlockedMsgIdsRef = useRef<Set<string>>(new Set());
  const vcStreamedMsgIdsRef = useRef<Set<string>>(new Set());
  const vcPopInFlightRef = useRef<boolean>(false);

  const getVcPlaybackRateMultiplier = (rateStr: string): number => {
    if (rateStr === "+35%") return 1.35;
    if (rateStr === "+25%") return 1.25;
    if (rateStr === "+22%") return 1.22;
    if (rateStr === "+14%") return 1.14;
    if (rateStr === "+6%") return 1.06;
    if (rateStr === "-10%") return 0.9;
    return 1.0;
  };

  const ensureVcWarmAudioGraph = (sampleRate: number = 24000): { ctx: AudioContext; inputNode: AudioNode } => {
    if (!vcAudioCtxRef.current || vcAudioCtxRef.current.state === "closed") {
      const AudioCtx = window.AudioContext || (window as any).webkitAudioContext;
      const ctx: AudioContext = new AudioCtx({ sampleRate, latencyHint: "interactive" });
      vcAudioCtxRef.current = ctx;

      // 3-stage Warm Studio Broadcast & Anti-Screech Filter:
      // 1) Warm Chest Shelf (220 Hz, +2.0 dB)
      const warmShelf = ctx.createBiquadFilter();
      warmShelf.type = "lowshelf";
      warmShelf.frequency.value = 220;
      warmShelf.gain.value = 2.0;

      // 2) Anti-Screech De-Harsher Notch (3500 Hz, -4.5 dB, Q=1.0) — eliminates "voix criarde"
      const antiScreech = ctx.createBiquadFilter();
      antiScreech.type = "peaking";
      antiScreech.frequency.value = 3500;
      antiScreech.Q.value = 1.0;
      antiScreech.gain.value = -4.5;

      // 3) Silk High-Frequency Low-Pass (7600 Hz, Q=0.707) — removes metallic sibilance
      const silkLowPass = ctx.createBiquadFilter();
      silkLowPass.type = "lowpass";
      silkLowPass.frequency.value = 7600;
      silkLowPass.Q.value = 0.707;

      const masterGain = ctx.createGain();
      masterGain.gain.value = 0.95;

      warmShelf.connect(antiScreech);
      antiScreech.connect(silkLowPass);
      silkLowPass.connect(masterGain);
      masterGain.connect(ctx.destination);

      vcWarmInputNodeRef.current = warmShelf;
      vcMasterGainRef.current = masterGain;
    }
    const ctx = vcAudioCtxRef.current!;
    if (ctx.state === "suspended") {
      ctx.resume().catch(() => {});
    }
    return { ctx, inputNode: vcWarmInputNodeRef.current || ctx.destination };
  };

  const stopVcAudio = () => {
    if (vcFadeTimerRef.current !== null) {
      window.clearTimeout(vcFadeTimerRef.current);
      vcFadeTimerRef.current = null;
    }
    if (vcActiveStreamMsgIdRef.current) {
      vcBlockedMsgIdsRef.current.add(vcActiveStreamMsgIdRef.current);
    }
    if (vcAudioRef.current) {
      try {
        vcAudioRef.current.onended = null;
        vcAudioRef.current.onerror = null;
        vcAudioRef.current.pause();
        vcAudioRef.current.currentTime = 0;
      } catch {}
      vcAudioRef.current = null;
    }
    if (vcAudioUrlRef.current) {
      try {
        URL.revokeObjectURL(vcAudioUrlRef.current);
      } catch {}
      vcAudioUrlRef.current = null;
    }
    if (vcPcmNodesRef.current.length > 0) {
      for (const node of vcPcmNodesRef.current) {
        try {
          node.onended = null;
          node.stop();
          node.disconnect();
        } catch {}
      }
      vcPcmNodesRef.current = [];
    }
    if (vcMasterGainRef.current && vcAudioCtxRef.current) {
      try {
        const now = vcAudioCtxRef.current.currentTime;
        vcMasterGainRef.current.gain.cancelScheduledValues(now);
        vcMasterGainRef.current.gain.setValueAtTime(1.0, now);
      } catch {}
    }
    vcNextPcmTimeRef.current = 0;
    vcActiveStreamMsgIdRef.current = null;
    vcStreamDoneMsgIdRef.current = null;
    vcPlayingRef.current = false;
    setVcPlayingId(null);
  };

  // Organic human trail-off when the user interrupts Kaona (~340ms smooth fade instead of a 0ms digital cut!)
  const fadeOutVcAudioHumanly = (fadeMs: number = 340) => {
    if (vcActiveStreamMsgIdRef.current) {
      vcBlockedMsgIdsRef.current.add(vcActiveStreamMsgIdRef.current);
    }
    vcActiveStreamMsgIdRef.current = null;
    vcStreamDoneMsgIdRef.current = null;
    vcPlayingRef.current = false;
    setVcPlayingId(null);

    const ctx = vcAudioCtxRef.current;
    const gainNode = vcMasterGainRef.current;
    if (ctx && gainNode && vcPcmNodesRef.current.length > 0) {
      try {
        const now = ctx.currentTime;
        gainNode.gain.cancelScheduledValues(now);
        gainNode.gain.setValueAtTime(Math.max(0.05, gainNode.gain.value), now);
        gainNode.gain.linearRampToValueAtTime(0.0001, now + fadeMs / 1000);
      } catch {}
      if (vcFadeTimerRef.current !== null) {
        window.clearTimeout(vcFadeTimerRef.current);
      }
      vcFadeTimerRef.current = window.setTimeout(() => {
        vcFadeTimerRef.current = null;
        stopVcAudio();
      }, fadeMs + 25);
    } else {
      stopVcAudio();
    }
  };

  const enqueueVcLivePcmChunk = (msgId: string, b64: string, sampleRate: number = 24000) => {
    if (vcHasSpokenInTurnRef.current || !msgId || vcBlockedMsgIdsRef.current.has(msgId)) return;
    vcStreamedMsgIdsRef.current.add(msgId);
    try {
      if (vcFadeTimerRef.current !== null) {
        window.clearTimeout(vcFadeTimerRef.current);
        vcFadeTimerRef.current = null;
        stopVcAudio();
      }
      if (vcActiveStreamMsgIdRef.current && vcActiveStreamMsgIdRef.current !== msgId) {
        // Never allow two message streams to interleave or overlap!
        stopVcAudio();
      }
      const { ctx, inputNode } = ensureVcWarmAudioGraph(sampleRate);
      if (vcMasterGainRef.current && vcActiveStreamMsgIdRef.current !== msgId) {
        try {
          const now = ctx.currentTime;
          vcMasterGainRef.current.gain.cancelScheduledValues(now);
          vcMasterGainRef.current.gain.setValueAtTime(1.0, now);
        } catch {}
      }

      const binStr = window.atob(b64);
      const byteLen = binStr.length;
      const sampleCount = Math.floor(byteLen / 2);
      if (sampleCount <= 0) return;
      const float32 = new Float32Array(sampleCount);
      for (let i = 0; i < sampleCount; i++) {
        const lo = binStr.charCodeAt(i * 2);
        const hi = binStr.charCodeAt(i * 2 + 1);
        let val = (hi << 8) | lo;
        if (val >= 0x8000) val -= 0x10000;
        float32[i] = val / 32768.0;
      }

      const audioBuf = ctx.createBuffer(1, sampleCount, sampleRate);
      audioBuf.getChannelData(0).set(float32);

      // CRITICAL: Never set playbackRate != 1.0 on WebAudio AudioBufferSourceNode!
      // AudioBufferSourceNode.playbackRate does NOT preserve pitch (shifts pitch up by +4 semitones at 1.25x -> chipmunk screech)
      // and causes buffer underruns on live WebSocket streams. Native cadence is controlled server-side.
      const src = ctx.createBufferSource();
      src.buffer = audioBuf;
      src.playbackRate.value = 1.0;
      src.connect(inputNode);

      if (vcActiveStreamMsgIdRef.current !== msgId) {
        vcActiveStreamMsgIdRef.current = msgId;
        vcStreamDoneMsgIdRef.current = null;
        vcPlayingRef.current = true;
        vcAudioStartTsRef.current = Date.now();
        vcBargeInFramesRef.current = 0;
        setVcPlayingId(msgId);
        if (vcCallActiveRef.current) {
          setVcCallPhase("ai_speaking");
        }
        // 38ms initial jitter buffer for 100% gapless WebSocket PCM streaming
        vcNextPcmTimeRef.current = ctx.currentTime + 0.038;
      }

      const startAt = Math.max(ctx.currentTime + 0.005, vcNextPcmTimeRef.current);
      src.start(startAt);
      vcNextPcmTimeRef.current = startAt + audioBuf.duration;
      vcPcmNodesRef.current.push(src);

      src.onended = () => {
        vcPcmNodesRef.current = vcPcmNodesRef.current.filter((n) => n !== src);
        if (vcPcmNodesRef.current.length === 0 && vcStreamDoneMsgIdRef.current === msgId) {
          vcPlayingRef.current = false;
          vcActiveStreamMsgIdRef.current = null;
          setVcPlayingId(null);
          vcPendingTranscriptRef.current = "";
          vcShouldReplaceTurnRef.current = false;
          setVcLiveDraftText("");
          if (vcCallActiveRef.current && !vcHasSpokenInTurnRef.current) {
            apiFetch("/api/voice-companion/call/trim-preroll", { method: "POST" }).catch(() => {});
            setVcCallPhase("listening_waiting");
          }
        }
      };
    } catch (err) {
      console.error("PCM stream error:", err);
    }
  };

  const finishVcLivePcmStream = (msgId: string) => {
    vcStreamDoneMsgIdRef.current = msgId;
    if (vcPcmNodesRef.current.length === 0 && vcActiveStreamMsgIdRef.current === msgId) {
      vcPlayingRef.current = false;
      vcActiveStreamMsgIdRef.current = null;
      setVcPlayingId(null);
      vcPendingTranscriptRef.current = "";
      vcShouldReplaceTurnRef.current = false;
      setVcLiveDraftText("");
      if (vcCallActiveRef.current && !vcHasSpokenInTurnRef.current) {
        apiFetch("/api/voice-companion/call/trim-preroll", { method: "POST" }).catch(() => {});
        setVcCallPhase("listening_waiting");
      }
    }
  };

  const startVcListeningTurn = async () => {
    try {
      const qs = new URLSearchParams({
        voice_id: vcSelectedVoiceRef.current,
        brain_id: vcSelectedBrainRef.current,
      }).toString();
      await apiFetch(`/api/voice-companion/record/start?${qs}`, { method: "POST" });
      vcRecordingRef.current = true;
      vcHasSpokenInTurnRef.current = false;
      vcSpeechFramesRef.current = 0;
      vcBargeInFramesRef.current = 0;
      vcLastVoiceTsRef.current = Date.now();
      setVcRecording(true);
      if (vcCallActiveRef.current) {
        setVcCallPhase("listening_waiting");
      }
    } catch (err: any) {
      setVcError(err?.message || "Impossible de démarrer l'écoute micro.");
    }
  };

  const playVcAudioBase64 = (
    msgId: string,
    b64: string,
    mime?: string,
    expectedGenId?: number,
    forceReplay: boolean = false,
    onEndedCallback?: () => void
  ) => {
    if (!forceReplay && vcStreamedMsgIdsRef.current.has(msgId)) {
      if (onEndedCallback) onEndedCallback();
      return;
    }
    if (expectedGenId !== undefined && expectedGenId !== vcTurnGenIdRef.current) {
      return;
    }
    if (!b64) {
      if (onEndedCallback) {
        onEndedCallback();
        return;
      }
      if (vcCallActiveRef.current && !vcHasSpokenInTurnRef.current) {
        setVcCallPhase("listening_waiting");
      }
      return;
    }
    stopVcAudio();
    try {
      const binStr = window.atob(b64);
      const len = binStr.length;
      const bytes = new Uint8Array(len);
      for (let i = 0; i < len; i++) {
        bytes[i] = binStr.charCodeAt(i);
      }

      const { ctx, inputNode } = ensureVcWarmAudioGraph(24000);
      vcPlayingRef.current = true;
      vcAudioStartTsRef.current = Date.now();
      vcBargeInFramesRef.current = 0;
      setVcPlayingId(msgId);
      if (vcCallActiveRef.current) {
        setVcCallPhase("ai_speaking");
      }

      const onFinish = () => {
        vcPlayingRef.current = false;
        setVcPlayingId(null);
        vcPendingTranscriptRef.current = "";
        vcShouldReplaceTurnRef.current = false;
        setVcLiveDraftText("");
        if (onEndedCallback) {
          onEndedCallback();
          return;
        }
        if (vcCallActiveRef.current && !vcHasSpokenInTurnRef.current) {
          apiFetch("/api/voice-companion/call/trim-preroll", { method: "POST" }).catch(() => {});
          setVcCallPhase("listening_waiting");
        }
      };

      const arrayBuf = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      ctx
        .decodeAudioData(arrayBuf)
        .then((audioBuf) => {
          if (expectedGenId !== undefined && expectedGenId !== vcTurnGenIdRef.current) {
            onFinish();
            return;
          }
          // Apply a 25ms cosine fade-out on the last samples of the decoded buffer to guarantee zero tail click/pop
          for (let ch = 0; ch < audioBuf.numberOfChannels; ch++) {
            const channelData = audioBuf.getChannelData(ch);
            const fadeSamples = Math.min(Math.floor(audioBuf.sampleRate * 0.025), channelData.length);
            const startIdx = channelData.length - fadeSamples;
            for (let i = 0; i < fadeSamples; i++) {
              const env = 0.5 * (1 + Math.cos((Math.PI * i) / Math.max(1, fadeSamples)));
              channelData[startIdx + i] *= env;
            }
          }

          const src = ctx.createBufferSource();
          src.buffer = audioBuf;
          src.playbackRate.value = getVcPlaybackRateMultiplier(vcSpeechRateRef.current);
          src.connect(inputNode);
          vcPcmNodesRef.current.push(src);
          src.onended = () => {
            vcPcmNodesRef.current = vcPcmNodesRef.current.filter((n) => n !== src);
            onFinish();
          };
          src.start(0);
        })
        .catch(() => {
          // Fallback HTMLAudioElement if decodeAudioData fails
          if (vcAudioUrlRef.current) {
            try {
              URL.revokeObjectURL(vcAudioUrlRef.current);
            } catch {}
          }
          const resolvedMime = mime || (b64.startsWith("UklGR") ? "audio/wav" : "audio/mp3");
          const blob = new Blob([bytes], { type: resolvedMime });
          const blobUrl = URL.createObjectURL(blob);
          vcAudioUrlRef.current = blobUrl;
          const audio = new Audio(blobUrl);
          audio.volume = 0.95;
          (audio as any).preservesPitch = true;
          audio.playbackRate = getVcPlaybackRateMultiplier(vcSpeechRateRef.current);
          vcAudioRef.current = audio;
          audio.onended = onFinish;
          audio.onerror = onFinish;
          audio.play().catch(() => onFinish());
        });
    } catch (err) {
      console.error("Audio decode failed:", err);
      vcPlayingRef.current = false;
      setVcPlayingId(null);
      if (onEndedCallback) {
        onEndedCallback();
      } else if (vcCallActiveRef.current) {
        setVcCallPhase("listening_waiting");
      }
    }
  };

  const playVcTurnResponseAudio = (res: any, expectedGenId?: number) => {
    if (Array.isArray(res?.roundtable_messages) && res.roundtable_messages.length > 0) {
      const pending = res.roundtable_messages.filter(
        (m: any) => m && !m.streamed_live && m.audio_mp3_base64
      );
      if (pending.length > 0 && !vcPlayingRef.current) {
        const playNext = (idx: number) => {
          if (idx >= pending.length) return;
          const cur = pending[idx];
          playVcAudioBase64(
            cur.id,
            cur.audio_mp3_base64,
            cur.audio_mime,
            expectedGenId,
            true,
            idx + 1 < pending.length ? () => playNext(idx + 1) : undefined
          );
        };
        playNext(0);
        return;
      }
    }
    if (!res?.assistant_message?.streamed_live && res?.assistant_message?.audio_mp3_base64) {
      playVcAudioBase64(
        res.assistant_message.id,
        res.assistant_message.audio_mp3_base64,
        res.assistant_message.audio_mime,
        expectedGenId
      );
    } else if (vcCallActiveRef.current && !vcPlayingRef.current) {
      setVcCallPhase("listening_waiting");
    }
  };

  const handleInterruptAndSpeak = async () => {
    vcTurnGenIdRef.current += 1;
    if (vcChatAbortRef.current) {
      try {
        vcChatAbortRef.current.abort();
      } catch {}
      vcChatAbortRef.current = null;
    }
    stopVcAudio();
    vcProcessingRef.current = false;
    setVcProcessing(false);
    vcPendingTranscriptRef.current = "";
    vcShouldReplaceTurnRef.current = false;
    setVcLiveDraftText("");
    apiFetch("/api/voice-companion/call/trim-preroll", { method: "POST" }).catch(() => {});
    if (vcCallActiveRef.current) {
      setVcCallPhase("listening_waiting");
    } else {
      await startVcListeningTurn();
    }
  };

  const launchSpeculativeCallReply = async (fullUserText: string, totalAsrMs: number) => {
    const myGenId = ++vcTurnGenIdRef.current;
    if (vcChatAbortRef.current) {
      try {
        vcChatAbortRef.current.abort();
      } catch {}
    }
    const abortCtrl = new AbortController();
    vcChatAbortRef.current = abortCtrl;
    vcProcessingRef.current = true;
    setVcProcessing(true);
    if (vcCallActiveRef.current && !vcHasSpokenInTurnRef.current) {
      setVcCallPhase("thinking");
    }
    const replacePrev = vcShouldReplaceTurnRef.current;
    const wasInterrupted = vcWasInterruptedRef.current;
    vcWasInterruptedRef.current = false;
    try {
      const resp = await fetch(`${ENGINE_HTTP}/api/voice-companion/chat`, {
        method: "POST",
        headers: engineHeaders({ "Content-Type": "application/json" }),
        signal: abortCtrl.signal,
        body: JSON.stringify({
          text: fullUserText,
          brain_id: vcSelectedBrainRef.current,
          voice_id: vcSelectedVoiceRef.current,
          speech_rate: vcSpeechRateRef.current,
          include_context: vcPrivacyMode ? false : vcIncludeContext,
          asr_latency_ms: totalAsrMs,
          replace_last_turn: replacePrev,
          was_interrupted: wasInterrupted,
          privacy_mode: vcPrivacyMode,
          zero_api_key: vcPrivacyMode && vcZeroApiKey,
          persona_id: vcSelectedPersonaRef.current,
          roundtable_mode: vcRoundtableModeRef.current,
          roundtable_brain_a: vcRoundtableBrainARef.current,
          roundtable_voice_a: vcRoundtableVoiceARef.current,
          roundtable_brain_b: vcRoundtableBrainBRef.current,
          roundtable_voice_b: vcRoundtableVoiceBRef.current,
          roundtable_style: vcRoundtableStyleRef.current,
        }),
      });
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const res = await resp.json();
      // If the user resumed speaking while the LLM/TTS was generating, ignore this stale reply!
      if (myGenId !== vcTurnGenIdRef.current || vcHasSpokenInTurnRef.current) {
        vcShouldReplaceTurnRef.current = true;
        return;
      }
      vcShouldReplaceTurnRef.current = true;
      if (!vcPrivacyMode && Array.isArray(res?.messages)) {
        setVcMessages(res.messages);
      }
      vcProcessingRef.current = false;
      setVcProcessing(false);
      playVcTurnResponseAudio(res, myGenId);
    } catch (err: any) {
      if (err?.name === "AbortError") {
        return;
      }
      if (myGenId === vcTurnGenIdRef.current) {
        vcProcessingRef.current = false;
        setVcProcessing(false);
        if (vcCallActiveRef.current && !vcHasSpokenInTurnRef.current) {
          setVcCallPhase("listening_waiting");
        }
      }
    }
  };

  // Triggered on a micro-pause in continuous call mode WITHOUT stopping the microphone!
  const handleContinuousSegmentSilence = async () => {
    if (vcPopInFlightRef.current) return;
    vcPopInFlightRef.current = true;
    vcHasSpokenInTurnRef.current = false;
    vcSpeechFramesRef.current = 0;
    vcTranscribingCountRef.current += 1;
    try {
      const segRes = await apiFetch<any>("/api/voice-companion/call/pop-transcribe", {
        method: "POST",
      });
      vcTranscribingCountRef.current = Math.max(0, vcTranscribingCountRef.current - 1);
      if (!vcCallActiveRef.current) return;
      const segText = (segRes?.text || "").trim();
      if (!segRes?.ok || !segText) {
        if (!vcHasSpokenInTurnRef.current && !vcPlayingRef.current && !vcProcessingRef.current) {
          setVcCallPhase("listening_waiting");
        }
        return;
      }
      const combined = vcPendingTranscriptRef.current
        ? `${vcPendingTranscriptRef.current} ${segText}`
        : segText;
      vcPendingTranscriptRef.current = combined;
      setVcLiveDraftText(combined);

      // If the user ALREADY resumed speaking during the ~120ms Whisper transcription, wait for them to finish!
      if (vcHasSpokenInTurnRef.current || vcTranscribingCountRef.current > 0) {
        return;
      }
      await launchSpeculativeCallReply(combined, segRes.asr_latency_ms || 0);
    } catch {
      vcTranscribingCountRef.current = Math.max(0, vcTranscribingCountRef.current - 1);
    } finally {
      vcPopInFlightRef.current = false;
    }
  };

  const commitVcTurn = async () => {
    if (vcCallActiveRef.current) {
      await handleContinuousSegmentSilence();
      return;
    }
    if (vcProcessingRef.current) return;
    vcRecordingRef.current = false;
    vcProcessingRef.current = true;
    vcHasSpokenInTurnRef.current = false;
    setVcRecording(false);
    setVcProcessing(true);
    try {
      const res = await apiFetch<any>("/api/voice-companion/record/stop", {
        method: "POST",
        body: JSON.stringify({
          brain_id: vcSelectedBrainRef.current,
          voice_id: vcSelectedVoiceRef.current,
          speech_rate: vcSpeechRateRef.current,
          include_context: vcPrivacyMode ? false : vcIncludeContext,
          privacy_mode: vcPrivacyMode,
          zero_api_key: vcPrivacyMode && vcZeroApiKey,
          persona_id: vcSelectedPersonaRef.current,
          roundtable_mode: vcRoundtableModeRef.current,
          roundtable_brain_a: vcRoundtableBrainARef.current,
          roundtable_voice_a: vcRoundtableVoiceARef.current,
          roundtable_brain_b: vcRoundtableBrainBRef.current,
          roundtable_voice_b: vcRoundtableVoiceBRef.current,
          roundtable_style: vcRoundtableStyleRef.current,
        }),
      });
      if (res?.ok === false) {
        setVcError(res.message || "Aucune parole détectée.");
      } else if (res?.assistant_message) {
        if (!vcPrivacyMode && Array.isArray(res.messages)) {
          setVcMessages(res.messages);
        }
        vcProcessingRef.current = false;
        setVcProcessing(false);
        playVcTurnResponseAudio(res);
        return;
      }
    } catch (err: any) {
      setVcError(err?.message || "Erreur lors du traitement vocal.");
    } finally {
      vcProcessingRef.current = false;
      setVcProcessing(false);
    }
  };

  const handleToggleVcCall = async () => {
    setVcError(null);
    if (!vcCallActive) {
      stopVcAudio();
      vcCallActiveRef.current = true;
      vcPendingTranscriptRef.current = "";
      vcShouldReplaceTurnRef.current = false;
      setVcLiveDraftText("");
      setVcCallActive(true);
      await startVcListeningTurn();
    } else {
      vcTurnGenIdRef.current += 1;
      if (vcChatAbortRef.current) {
        try {
          vcChatAbortRef.current.abort();
        } catch {}
        vcChatAbortRef.current = null;
      }
      vcCallActiveRef.current = false;
      vcRecordingRef.current = false;
      vcProcessingRef.current = false;
      vcHasSpokenInTurnRef.current = false;
      vcPendingTranscriptRef.current = "";
      vcShouldReplaceTurnRef.current = false;
      setVcLiveDraftText("");
      setVcCallActive(false);
      setVcRecording(false);
      setVcProcessing(false);
      setVcCallPhase("idle");
      stopVcAudio();
      apiFetch("/api/voice-companion/call/stop", { method: "POST" }).catch(() => {});
    }
  };

  // Continuous Full-Duplex Call VAD, noise gate (Min) & Anti-Coupure Ceiling (Max) watcher (25 FPS)
  useEffect(() => {
    if (!vcCallActiveRef.current) return;
    const peak = liveBars.reduce((m, v) => Math.max(m, v), 0);
    const now = Date.now();
    const minGate = vcInputMinThresholdRef.current;
    const maxBargeGate = Math.max(minGate + 0.12, vcInputMaxThresholdRef.current);

    // 1. While Kaona's voice is playing: only interrupt if Barge-In is enabled, NOT in Table Ronde mode,
    // and the user's voice exceeds the Max Anti-Coupure threshold (`maxBargeGate`) for >= 6 frames (~240ms)!
    if (vcPlayingRef.current) {
      if (
        vcBargeInEnabled &&
        !vcRoundtableModeRef.current &&
        now - vcAudioStartTsRef.current > 350 &&
        peak >= maxBargeGate
      ) {
        vcBargeInFramesRef.current += 1;
        // Frames 1..5 (~40-200ms): gentle volume ducking to 52% so both voices briefly overlap like real humans
        if (vcBargeInFramesRef.current === 1 && vcMasterGainRef.current && vcAudioCtxRef.current) {
          try {
            const t = vcAudioCtxRef.current.currentTime;
            vcMasterGainRef.current.gain.cancelScheduledValues(t);
            vcMasterGainRef.current.gain.setTargetAtTime(0.52, t, 0.05);
          } catch {}
        }
        // Frame 6 (~240ms of sustained speech above Seuil Max): user takes the floor -> Kaona trails off smoothly over 340ms!
        if (vcBargeInFramesRef.current >= 6) {
          const playedMs = now - vcAudioStartTsRef.current;
          vcTurnGenIdRef.current += 1;
          vcWasInterruptedRef.current = true;
          fadeOutVcAudioHumanly(340);
          if (playedMs >= 1400) {
            vcPendingTranscriptRef.current = "";
            vcShouldReplaceTurnRef.current = false;
            setVcLiveDraftText("");
          }
          apiFetch("/api/voice-companion/call/trim-preroll", { method: "POST" }).catch(() => {});
          vcHasSpokenInTurnRef.current = true;
          vcSpeechFramesRef.current = 6;
          vcLastVoiceTsRef.current = now;
          setVcCallPhase("user_speaking");
        }
      } else {
        // Restore volume smoothly to 100% if sound stays below Seuil Max
        if (vcBargeInFramesRef.current > 0 && vcMasterGainRef.current && vcAudioCtxRef.current) {
          try {
            const t = vcAudioCtxRef.current.currentTime;
            vcMasterGainRef.current.gain.cancelScheduledValues(t);
            vcMasterGainRef.current.gain.setTargetAtTime(1.0, t, 0.08);
          } catch {}
        }
        vcBargeInFramesRef.current = 0;
      }
      return;
    }

    // 2. While the AI (or Table Ronde) is thinking (`vcProcessingRef.current === true`):
    // NEVER abort a Table Ronde turn on mic noise! And in single mode, only abort if voice exceeds `maxBargeGate` for >= 8 frames (~320ms).
    if (vcProcessingRef.current) {
      if (!vcRoundtableModeRef.current && vcBargeInEnabled && peak >= maxBargeGate) {
        vcSpeechFramesRef.current += 1;
        if (vcSpeechFramesRef.current >= 8 && !vcHasSpokenInTurnRef.current) {
          vcTurnGenIdRef.current += 1;
          stopVcAudio();
          if (vcChatAbortRef.current) {
            try {
              vcChatAbortRef.current.abort();
            } catch {}
            vcChatAbortRef.current = null;
          }
          vcProcessingRef.current = false;
          setVcProcessing(false);
          vcHasSpokenInTurnRef.current = true;
          vcLastVoiceTsRef.current = now;
          setVcCallPhase("user_speaking");
        }
      } else {
        vcSpeechFramesRef.current = 0;
      }
      return;
    }

    // 3. Normal Listening Turn: anything below `minGate` (`Seuil Minimum / Noise Gate`) is ignored as background noise!
    if (peak >= minGate) {
      vcLastVoiceTsRef.current = now;
      vcSpeechFramesRef.current += 1;
      if (vcSpeechFramesRef.current >= 2 && !vcHasSpokenInTurnRef.current) {
        if (!vcPendingTranscriptRef.current) {
          apiFetch("/api/voice-companion/call/trim-preroll", { method: "POST" }).catch(() => {});
        }
        vcHasSpokenInTurnRef.current = true;
        setVcCallPhase("user_speaking");
      }
    } else {
      vcSpeechFramesRef.current = 0;
      if (vcHasSpokenInTurnRef.current && !vcPopInFlightRef.current && now - vcLastVoiceTsRef.current >= vcCallSilenceMs) {
        handleContinuousSegmentSilence();
      }
    }
  }, [liveBars, vcCallActive, vcCallSilenceMs, vcBargeInEnabled, vcInputMinThreshold, vcInputMaxThreshold]);

  const handleToggleVcRecord = async () => {
    setVcError(null);
    if (!vcRecording) {
      stopVcAudio();
      await startVcListeningTurn();
    } else {
      await commitVcTurn();
    }
  };

  const handleSendVcText = async (e?: React.FormEvent, textOverride?: string) => {
    if (e) e.preventDefault();
    const q = (textOverride !== undefined ? textOverride : vcTextInput).trim();
    if (!q || vcProcessing) return;
    if (textOverride === undefined) setVcTextInput("");
    setVcError(null);
    stopVcAudio();
    vcProcessingRef.current = true;
    setVcProcessing(true);
    try {
      const res = await apiFetch<any>("/api/voice-companion/chat", {
        method: "POST",
        body: JSON.stringify({
          text: q,
          brain_id: vcSelectedBrainRef.current,
          voice_id: vcSelectedVoiceRef.current,
          speech_rate: vcSpeechRateRef.current,
          include_context: vcPrivacyMode ? false : vcIncludeContext,
          privacy_mode: vcPrivacyMode,
          zero_api_key: vcPrivacyMode && vcZeroApiKey,
          persona_id: vcSelectedPersonaRef.current,
          roundtable_mode: vcRoundtableModeRef.current,
          roundtable_brain_a: vcRoundtableBrainARef.current,
          roundtable_voice_a: vcRoundtableVoiceARef.current,
          roundtable_brain_b: vcRoundtableBrainBRef.current,
          roundtable_voice_b: vcRoundtableVoiceBRef.current,
          roundtable_style: vcRoundtableStyleRef.current,
        }),
      });
      if (!vcPrivacyMode && Array.isArray(res?.messages)) {
        setVcMessages(res.messages);
      }
      playVcTurnResponseAudio(res);
    } catch (err: any) {
      setVcError(err?.message || "Erreur lors de l'envoi.");
    } finally {
      vcProcessingRef.current = false;
      setVcProcessing(false);
    }
  };

  const handleAddContextBasketItem = async (captureSelection: boolean = false) => {
    try {
      const res = await apiFetch<any>("/api/context-basket/add", {
        method: "POST",
        body: JSON.stringify({
          text: captureSelection ? undefined : newBasketText.trim(),
          label: newBasketLabel.trim() || undefined,
          capture_selection: captureSelection,
        }),
      });
      const items = res?.items || res?.basket;
      if (Array.isArray(items)) {
        setContextBasket(items);
      }
      if (!captureSelection) {
        setNewBasketText("");
        setNewBasketLabel("");
      }
    } catch {}
  };

  const handleDeleteContextBasketItem = async (itemId: string) => {
    try {
      const res = await apiFetch<any>(`/api/context-basket/${itemId}`, { method: "DELETE" });
      const items = res?.items || res?.basket;
      if (Array.isArray(items)) {
        setContextBasket(items);
      }
    } catch {}
  };

  const handleClearContextBasket = async () => {
    try {
      await apiFetch("/api/context-basket", { method: "DELETE" });
      setContextBasket([]);
    } catch {}
  };

  const handleDeleteVoiceprint = async (speakerName: string) => {
    if (!speakerName) return;
    try {
      await apiFetch(`/api/voiceprints/${encodeURIComponent(speakerName)}`, { method: "DELETE" });
      setVoiceprints((prev) => prev.filter((vp) => vp.speaker_name !== speakerName));
    } catch {}
  };

  const handleAddConferenceBookmark = async (noteOverride?: string) => {
    const noteText = (noteOverride !== undefined ? noteOverride : bookmarkNoteDraft).trim();
    try {
      const res = await apiFetch<any>("/api/conferences/bookmark", {
        method: "POST",
        body: JSON.stringify({ note: noteText }),
      });
      if (res?.ok && res?.bookmark) {
        setBookmarkNoteDraft("");
        const tsLbl = res.bookmark.timestamp_label || res.bookmark.timestamp || "00:00";
        setBookmarkFlash(`Temps fort marqué à ${tsLbl}`);
        window.setTimeout(() => setBookmarkFlash(null), 2500);
        refreshConferences();
      }
    } catch {}
  };

  const handleCaptureOpenEmail = async () => {
    try {
      const res = await apiFetch<any>("/api/email-reply/capture", { method: "POST" });
      const cap: CapturedEmailInfo | undefined = res?.captured_email || (res?.email_text !== undefined ? res : undefined);
      if (cap) {
        setCapturedEmail(cap);
        setEmailSourceText(cap.email_text || "");
        setEmailSenderName(cap.sender_name || "");
        setEmailSubject(cap.subject || "");
      }
    } catch {}
  };

  const handleStartEmailReplyDictation = async () => {
    try {
      await apiFetch("/api/email-reply/shortcut", { method: "POST" });
    } catch {}
  };

  const handleGenerateEmailReply = async (
    intentOverride?: string,
    toneOverride?: string,
    pasteToApp: boolean = false,
    modelIdOverride?: string
  ) => {
    const srcEmail = (emailSourceText || capturedEmail?.email_text || "").trim();
    if (!srcEmail) return;
    const toneVal = toneOverride || emailTone;
    const intentVal = intentOverride || emailIntent;
    const selModelId = modelIdOverride !== undefined ? modelIdOverride : emailSelectedModelId;
    const selModelObj = emailAvailableModels.find((m) => m.id === selModelId);
    if (toneOverride) setEmailTone(toneOverride);
    if (intentOverride) setEmailIntent(intentOverride);
    if (modelIdOverride !== undefined) setEmailSelectedModelId(modelIdOverride);
    setEmailLoading(true);
    try {
      const res = await apiFetch<any>("/api/email-reply/generate", {
        method: "POST",
        body: JSON.stringify({
          email_text: srcEmail,
          user_instructions: emailInstructions.trim(),
          tone: toneVal,
          reply_intent: intentVal,
          sender_name: emailSenderName.trim(),
          subject: emailSubject.trim(),
          auto_paste: pasteToApp,
          preferred_provider: selModelObj?.provider,
          preferred_model: selModelObj?.model,
        }),
      });
      const replyObj = res?.result || res;
      const replyTxt = replyObj?.reply_body ?? replyObj?.reply_text ?? "";
      if (replyTxt) {
        setEmailGeneratedReply(replyTxt);
        setEmailMeta({
          provider: replyObj.provider,
          model: replyObj.model,
          latency_ms: replyObj.latency_ms,
        });
        if (replyObj.sender_name && !emailSenderName) {
          setEmailSenderName(replyObj.sender_name);
        }
        if ((replyObj.suggested_subject || replyObj.subject) && !emailSubject) {
          setEmailSubject(replyObj.suggested_subject || replyObj.subject);
        }
        if (replyObj.id) {
          setEmailHistory((prev) => [replyObj, ...prev.filter((h) => h.id !== replyObj.id)].slice(0, 20));
        }
      }
      if (Array.isArray(res?.history)) {
        setEmailHistory(res.history);
      }
    } catch {}
    setEmailLoading(false);
  };

  const handlePasteEmailReply = async (textToPaste?: string) => {
    const reply = (textToPaste ?? emailGeneratedReply).trim();
    if (!reply) return;
    try {
      await apiFetch("/api/email-reply/paste", {
        method: "POST",
        body: JSON.stringify({ reply_text: reply }),
      });
      setEmailPasted(true);
      window.setTimeout(() => setEmailPasted(false), 2200);
    } catch {}
  };

  const handleConfirmSpeakerSuggestion = async (
    confId: string,
    oldSpeaker: string,
    newName: string,
    clusterId?: string | null
  ) => {
    const cleanNew = (newName || "").trim();
    if (!confId || !cleanNew) return;
    try {
      const updated = await apiFetch<ConferenceItem>(`/api/conferences/${confId}/confirm-speaker`, {
        method: "POST",
        body: JSON.stringify({
          old_speaker: oldSpeaker,
          new_name: cleanNew,
          cluster_id: clusterId || null,
        }),
      });
      if (updated?.id) {
        setConferences((prev) => prev.map((c) => (c.id === updated.id ? updated : c)));
      }
      setEditingSuggestionId(null);
      setEditingSuggestionCustomName("");
    } catch {}
  };

  const handleDismissSpeakerSuggestion = async (
    confId: string,
    suggestedName: string,
    targetSpeaker?: string
  ) => {
    if (!confId || !suggestedName) return;
    try {
      const updated = await apiFetch<ConferenceItem>(
        `/api/conferences/${confId}/dismiss-speaker-suggestion`,
        {
          method: "POST",
          body: JSON.stringify({
            suggested_name: suggestedName,
            target_speaker: targetSpeaker || null,
          }),
        }
      );
      if (updated?.id) {
        setConferences((prev) => prev.map((c) => (c.id === updated.id ? updated : c)));
      }
    } catch {}
  };

  const handleExportConference = async (
    confId: string,
    fmtOverride?: string,
    triggerDownload: boolean = true
  ): Promise<boolean> => {
    if (!confId) return false;
    let ok = false;
    const fmt = fmtOverride || exportConfFormat;
    if (fmtOverride) setExportConfFormat(fmtOverride);
    setExportingConf(true);
    try {
      const res = await apiFetch<any>(`/api/conferences/${confId}/export`, {
        method: "POST",
        body: JSON.stringify({
          export_format: fmt,
          include_timestamps: exportIncludeTimestamps,
          lang_mode: exportLangMode,
          include_compacted: exportIncludeCompacted,
          include_full: exportIncludeFull,
        }),
      });
      if (res?.ok && res?.content !== undefined) {
        ok = true;
        setExportedConfResult(res);
        if (triggerDownload) {
          const blob = new Blob([res.content], { type: res.mime_type || "text/plain;charset=utf-8" });
          const url = URL.createObjectURL(blob);
          const a = document.createElement("a");
          a.href = url;
          a.download = res.filename || `conference.${fmt}`;
          document.body.appendChild(a);
          a.click();
          document.body.removeChild(a);
          URL.revokeObjectURL(url);
        }
      }
    } catch {}
    setExportingConf(false);
    return ok;
  };

  const handleToggleVoiceCommand = async (cmdId: string, enabled: boolean) => {
    const curCfg =
      settings.voice_commands_config && typeof settings.voice_commands_config === "object"
        ? { ...settings.voice_commands_config }
        : {};
    curCfg[cmdId] = enabled;
    await handleUpdateSetting("voice_commands_config", curCfg);
    setVoiceCommandsCatalog((prev) =>
      prev.map((c) => (c.id === cmdId ? { ...c, enabled } : c))
    );
  };

  const handleToggleAllVoiceCommands = async (enableAll: boolean, categoryFilter?: string) => {
    const curCfg =
      settings.voice_commands_config && typeof settings.voice_commands_config === "object"
        ? { ...settings.voice_commands_config }
        : {};
    for (const c of voiceCommandsCatalog) {
      if (!categoryFilter || c.category === categoryFilter) {
        curCfg[c.id] = enableAll;
      }
    }
    await handleUpdateSetting("voice_commands_config", curCfg);
    setVoiceCommandsCatalog((prev) =>
      prev.map((c) =>
        !categoryFilter || c.category === categoryFilter ? { ...c, enabled: enableAll } : c
      )
    );
  };

  const transformInPromptArchitect = async (
    textOverride?: string,
    ideOverride?: "antigravity" | "claude_code" | "cursor",
    styleOverride?: PromptStyleId,
    providerOverride?: string
  ) => {
    const srcText = (textOverride !== undefined ? textOverride : paRawInput).trim();
    if (!srcText) return;
    if (textOverride !== undefined) setPaRawInput(srcText);
    setPaLoading(true);
    try {
      const res = await apiFetch<any>("/api/prompt-architect/transform", {
        method: "POST",
        body: JSON.stringify({
          raw_text: srcText,
          target_ide: ideOverride || paTargetIde,
          format_style: styleOverride || paFormatStyle,
          preferred_provider: providerOverride || undefined,
          include_workspace_context: true,
        }),
      });
      if (res?.structured_prompt) {
        setPaStructuredOutput(res.structured_prompt);
        setPaMeta({
          provider: res.provider,
          model: res.model,
          latency_ms: res.latency_ms,
          workspace_terms: res.workspace_terms || [],
        });
      }
    } catch {}
    setPaLoading(false);
  };

  const handleSaveQuickKeyInArchitect = async (e: React.FormEvent) => {
    e.preventDefault();
    const keyVal = paQuickKeyInput.trim();
    if (!keyVal) return;
    const isDeepSeek = keyVal.startsWith("sk-");
    const payload = isDeepSeek ? { DEEPSEEK_API_KEY: keyVal } : { GEMINI_API_KEY: keyVal };
    const nextProvider = isDeepSeek ? "deepseek" : "gemini";
    const saved = await apiFetch("/api/keys", {
      method: "PUT",
      body: JSON.stringify(payload),
    });
    setMaskedKeys(saved);
    await apiFetch("/api/settings", {
      method: "PUT",
      body: JSON.stringify({ llm_provider: nextProvider }),
    });
    setPaQuickKeyInput("");
    setPaQuickKeySaved(
      isDeepSeek
        ? "Clé API DeepSeek enregistrée et activée par défaut !"
        : "Clé API Google Gemini enregistrée et activée par défaut !"
    );
    setTimeout(() => setPaQuickKeySaved(null), 5000);
    await loadAll();
    if (paRawInput.trim()) {
      transformInPromptArchitect(paRawInput, paTargetIde, paFormatStyle, nextProvider);
    }
  };

  const searchQueryRef = useRef<string>(searchQuery);
  searchQueryRef.current = searchQuery;
  const initialLoadedRef = useRef<boolean>(false);

  const refreshHistory = async (q?: string) => {
    try {
      const query = q !== undefined ? q : searchQueryRef.current;
      const [hist, stat, recs] = await Promise.all([
        apiFetch<HistoryEntry[]>(`/api/history?limit=100&search=${encodeURIComponent(query)}`),
        apiFetch<StatsData>("/api/stats"),
        apiFetch<any[]>("/api/recovery").catch(() => []),
      ]);
      setHistory(hist);
      if (Array.isArray(hist) && hist.length > 0) {
        setPaRawInput((prev) => (prev.trim() ? prev : hist[0].polished_text || hist[0].raw_text || ""));
      }
      setStats(stat);
      setRecoverableList(Array.isArray(recs) ? recs : []);
    } catch {}
  };

  const refreshDictionary = async () => {
    try {
      const dict = await apiFetch<DictionaryItem[]>("/api/dictionary");
      setDictionary(dict);
    } catch {}
  };

  const refreshSnippets = async () => {
    try {
      const snips = await apiFetch<SnippetItem[]>("/api/snippets");
      setSnippets(snips);
    } catch {}
  };

  const refreshNotes = async () => {
    try {
      const nts = await apiFetch<NoteItem[]>("/api/notes");
      setNotes(nts);
    } catch {}
  };

  const refreshConferences = async () => {
    try {
      const confs = await apiFetch<ConferenceItem[]>("/api/conferences");
      if (Array.isArray(confs)) {
        setConferences(confs);
        setActiveConferenceId((prev) => {
          if (prev && confs.some((c) => c.id === prev)) return prev;
          return confs.length > 0 ? confs[0].id : null;
        });
      }
    } catch {}
  };

  const refreshAudioDevices = async () => {
    try {
      const aud = await apiFetch("/api/audio/devices");
      setAudioData(aud);
    } catch {}
  };

  const loadCore = async () => {
    try {
      const [st, hist, stat, recs] = await Promise.all([
        apiFetch("/api/status"),
        apiFetch<HistoryEntry[]>(`/api/history?limit=100&search=${encodeURIComponent(searchQueryRef.current)}`),
        apiFetch<StatsData>("/api/stats"),
        apiFetch<any[]>("/api/recovery").catch(() => []),
      ]);
      setEngineState(st.state || "idle");
      setEngineMode(st.mode || "dictation");
      setWhisperStatus(st.whisper);
      setSuiteBridgeStatus(st.suite_bridge || null);
      setUipiBridgeInfo(st.uipi_bridge || null);
      setDiarizationInfo(st.diarization || null);
      setOllamaStatus(st.ollama);
      setLlmStatus(st.llm_status || null);
      setLoopbackStatus(st.loopback || null);
      if (st.detected_call?.app_name) {
        setDetectedCall(st.detected_call);
      }
      setSettings(st.settings || {});
      syncFromSettingsPayload(st.settings, st.detected_system_language);
      if (!onboardingCheckedRef.current && st.settings) {
        onboardingCheckedRef.current = true;
        if (
          !st.settings.onboarding_completed &&
          localStorage.getItem("kaona_onboarding_seen") !== "1"
        ) {
          setOnboardingOpen(true);
        }
        const customSelf = (st.settings.user_display_name || "").trim();
        if (customSelf) {
          setConfParticipantsInput((prev) =>
            prev[0] === "Vous" ? [customSelf, ...prev.slice(1)] : prev
          );
        }
      }
      setMaskedKeys(st.api_keys || {});
      try {
        localStorage.setItem("kaona_cached_settings", JSON.stringify(st.settings || {}));
        if (st.api_keys) {
          localStorage.setItem("kaona_cached_masked_keys", JSON.stringify(st.api_keys));
        }
      } catch {}
      setHistory(hist);
      if (Array.isArray(hist) && hist.length > 0) {
        setPaRawInput((prev) => (prev.trim() ? prev : hist[0].polished_text || hist[0].raw_text || ""));
      }
      setStats(stat);
      setRecoverableList(Array.isArray(recs) ? recs : []);
      return true;
    } catch {
      return false;
    }
  };

  const loadExtras = async (includeStaticProfile: boolean = false) => {
    try {
      const [dict, snips, styls, aud, nts, confs, vcRes, visState, basketRes, vpRes, emailSt, vcCompSt, vcCloneSt] =
        await Promise.all([
          apiFetch<DictionaryItem[]>("/api/dictionary").catch(() => []),
          apiFetch<SnippetItem[]>("/api/snippets").catch(() => []),
          apiFetch<StyleProfile[]>("/api/styles").catch(() => []),
          apiFetch("/api/audio/devices").catch(() => null),
          apiFetch<NoteItem[]>("/api/notes").catch(() => []),
          apiFetch<ConferenceItem[]>("/api/conferences").catch(() => []),
          apiFetch("/api/voice-commands").catch(() => null),
          apiFetch("/api/vision-aware/state").catch(() => null),
          apiFetch("/api/context-basket").catch(() => null),
          apiFetch("/api/voiceprints").catch(() => null),
          apiFetch("/api/email-reply/state").catch(() => null),
          apiFetch("/api/voice-companion/status").catch(() => null),
          apiFetch("/api/voice-clone/status").catch(() => null),
        ]);
      setDictionary(dict);
      setSnippets(snips);
      setStyles(styls);
      if (aud) setAudioData(aud);
      setNotes(nts);
      if (Array.isArray(confs)) {
        setConferences(confs);
        setActiveConferenceId((prev) => {
          if (prev && confs.some((c) => c.id === prev)) return prev;
          return confs.length > 0 ? confs[0].id : null;
        });
      }
      if (vcRes?.commands) setVoiceCommandsCatalog(vcRes.commands);
      if (visState?.last_capture) setLastVisionCapture(visState.last_capture);
      const basketItems = basketRes?.items || basketRes?.basket;
      if (Array.isArray(basketItems)) setContextBasket(basketItems);
      const vpList = Array.isArray(vpRes) ? vpRes : vpRes?.voiceprints;
      if (Array.isArray(vpList)) setVoiceprints(vpList);
      if (vcCompSt) {
        if (Array.isArray(vcCompSt.voices) && vcCompSt.voices.length > 0) setVcVoices(vcCompSt.voices);
        if (Array.isArray(vcCompSt.brains) && vcCompSt.brains.length > 0) setVcBrains(vcCompSt.brains);
        if (typeof vcCompSt.claude_cli_installed === "boolean") {
          setVcClaudeCliInstalled(vcCompSt.claude_cli_installed);
        }
        if (Array.isArray(vcCompSt.messages)) setVcMessages(vcCompSt.messages);
      }
      if (vcCloneSt) {
        setCloneStudioStatus(vcCloneSt);
        if (Array.isArray(vcCloneSt.clones)) {
          setClonesList(vcCloneSt.clones);
        }
      }
      if (emailSt) {
        if (emailSt.captured_email?.email_text) {
          setCapturedEmail(emailSt.captured_email);
          setEmailSourceText((prev) => (prev.trim() ? prev : emailSt.captured_email.email_text || ""));
          setEmailSenderName((prev) => (prev.trim() ? prev : emailSt.captured_email.sender_name || ""));
          setEmailSubject((prev) => (prev.trim() ? prev : emailSt.captured_email.subject || ""));
        }
        if (Array.isArray(emailSt.history)) {
          setEmailHistory(emailSt.history);
        }
        if (Array.isArray(emailSt.available_models) && emailSt.available_models.length > 0) {
          setEmailAvailableModels(emailSt.available_models);
          setEmailSelectedModelId((prev) =>
            prev && emailSt.available_models.some((m: any) => m.id === prev)
              ? prev
              : emailSt.default_model_id || emailSt.available_models[0].id
          );
        }
      }
      if (includeStaticProfile) {
        // The Wispr profile is read when its screen opens (see the effect on activeTab), never
        // at start-up: it reads another app's data and looks for its process.
        const ver = await apiFetch("/api/version").catch(() => null);
        if (ver?.version) setVersionInfo(ver);
      }
    } catch {}
  };

  const loadAll = async (full: boolean = false) => {
    const ok = await loadCore();
    if (!ok) {
      window.setTimeout(() => loadAll(full), 700);
      return;
    }
    if (!initialLoadedRef.current || full) {
      initialLoadedRef.current = true;
      await loadExtras(true);
    }
  };

  useEffect(() => {
    loadAll(true);
  }, []);

  // Global `Ctrl+K` / `Cmd+K` shortcut to open « Ask Kaona Memory » from anywhere in the app
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setAskMemoryOpen((prev) => !prev);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  useEffect(() => {
    if (!initialLoadedRef.current) return;
    const t = window.setTimeout(() => {
      refreshHistory(searchQuery);
    }, 180);
    return () => window.clearTimeout(t);
  }, [searchQuery]);

  useEffect(() => {
    let ws: WebSocket | null = null;
    let reconnectTimer: number | null = null;

    const connect = () => {
      ws = openEngineSocket();
      ws.onmessage = (ev) => {
        try {
          const data = JSON.parse(ev.data);
          if (data.type === "connected") {
            if (data.detected_call?.app_name) {
              setDetectedCall(data.detected_call);
            }
            if (Array.isArray(data.context_basket)) {
              setContextBasket(data.context_basket);
            }
            loadCore();
          } else if (data.type === "settings_updated" && data.settings) {
            setSettings(data.settings);
            syncFromSettingsPayload(data.settings);
            try {
              localStorage.setItem("kaona_cached_settings", JSON.stringify(data.settings));
            } catch {}
          } else if (data.type === "call_detected") {
            if (data.call?.app_name) {
              setDetectedCall(data.call);
            }
          } else if (data.type === "call_dismissed") {
            setDetectedCall(null);
          } else if (data.type === "state_changed") {
            setEngineState(data.state === "injected" || data.state === "cancelled" ? "idle" : data.state);
            if (data.mode) setEngineMode(data.mode);
            if (data.state === "injected" || data.recoverable?.id) {
              refreshHistory();
            }
          } else if (
            data.type === "recoverable_updated" ||
            data.type === "recoverable_removed" ||
            data.type === "recoverable_cleared"
          ) {
            refreshHistory();
          } else if (data.type === "context_updated" || data.type === "mode_promoted") {
            if (data.mode) setEngineMode(data.mode);
          } else if (data.type === "audio_level") {
            if (Array.isArray(data.bars)) setLiveBars(data.bars);
          } else if (data.type === "dictation_live_text" && typeof data.text === "string") {
            setSandboxText(data.text);
          } else if (data.type === "mobile_home_autoflush" && typeof data.summary === "string") {
            // Phone back home and synced: a system notification (was a PowerShell toast).
            try {
              if (typeof Notification !== "undefined" && Notification.permission !== "denied") {
                new Notification("Kaona Flow", { body: data.summary, silent: true });
              }
            } catch {}
          } else if (data.type === "mobile_device_enrolled") {
            // Chaque inscription d'un appareil sur la passerelle est signalée par une
            // notification système (sonore), avec la portée et l'adresse vues par le PC.
            try {
              if (typeof Notification !== "undefined" && Notification.permission !== "denied") {
                const vars = {
                  name: String(data.name || "?").slice(0, 60),
                  ip: String(data.ip || "?").slice(0, 45),
                };
                new Notification(t("adv.pairingEnrolledTitle"), {
                  body:
                    data.scope === "full"
                      ? t("adv.pairingEnrolledFull", vars)
                      : t("adv.pairingEnrolledContinuity", vars),
                  silent: false,
                });
              }
            } catch {}
          } else if (data.type === "history_updated") {
            if (data.entry?.polished_text) {
              setPaRawInput(data.entry.polished_text);
              setSandboxText(data.entry.polished_text);
            }
            refreshHistory();
          } else if (data.type === "watchdog_event") {
            loadCore();
          } else if (data.type === "auto_learn_candidate") {
            setAutoLearnCandidate({
              id: data.id,
              original: data.original,
              corrected: data.corrected,
              autoSaved: Boolean(data.auto_saved),
            });
            refreshDictionary();
          } else if (data.type === "auto_learn_removed") {
            setAutoLearnCandidate(null);
            refreshDictionary();
          } else if (data.type === "mcp_speak_alert") {
            if (!window.kaonaElectron && data.audio_base64) {
              try {
                const mime = data.audio_mime || "audio/wav";
                new Audio(`data:${mime};base64,${data.audio_base64}`).play().catch(() => {});
              } catch {}
            }
          } else if (data.type === "dictionary_updated") {
            refreshDictionary();
          } else if (data.type === "styles_updated") {
            if (Array.isArray(data.styles)) {
              setStyles(data.styles);
            }
          } else if (
            data.type === "conference_updated" ||
            data.type === "conference_segment" ||
            data.type === "conference_completed" ||
            data.type === "conference_deleted" ||
            data.type === "conference_bookmark_added"
          ) {
            if (data.conference?.id) {
              setActiveConferenceId(data.conference.id);
            }
            refreshConferences();
          } else if (data.type === "context_basket_updated") {
            const items = data.items || data.basket;
            if (Array.isArray(items)) {
              setContextBasket(items);
            }
          } else if (data.type === "voiceprints_updated") {
            if (Array.isArray(data.voiceprints)) {
              setVoiceprints(data.voiceprints);
            } else {
              apiFetch<any>("/api/voiceprints")
                .then((vpRes) => {
                  const vpList = Array.isArray(vpRes) ? vpRes : vpRes?.voiceprints;
                  if (Array.isArray(vpList)) setVoiceprints(vpList);
                })
                .catch(() => {});
            }
          } else if (data.type === "email_reply_captured") {
            const cap = data.captured || data.captured_email;
            if (cap) {
              setCapturedEmail(cap);
              setEmailSourceText(cap.email_text || "");
              setEmailSenderName(cap.sender_name || "");
              setEmailSubject(cap.subject || "");
            }
          } else if (data.type === "email_reply_generated") {
            if (data.result) {
              const replyTxt = data.result.reply_body ?? data.result.reply_text ?? "";
              setEmailGeneratedReply(replyTxt);
              if (data.result.email_text) setEmailSourceText(data.result.email_text);
              if (data.result.sender_name) setEmailSenderName(data.result.sender_name);
              if (data.result.suggested_subject || data.result.subject) {
                setEmailSubject(data.result.suggested_subject || data.result.subject);
              }
              setEmailMeta({
                provider: data.result.provider,
                model: data.result.model,
                latency_ms: data.result.latency_ms,
              });
              if (data.result.id) {
                setEmailHistory((prev) =>
                  [data.result, ...prev.filter((h) => h.id !== data.result.id)].slice(0, 20)
                );
              }
            }
          } else if (data.type === "vision_architect_completed") {
            if (data.result) {
              setLastVisionCapture(data.result);
              if (data.result.raw_text) setPaRawInput(data.result.raw_text);
              if (data.result.structured_prompt) setPaStructuredOutput(data.result.structured_prompt);
              setPaMeta({
                provider: data.result.provider,
                model: data.result.model,
                latency_ms: data.result.latency_ms,
                workspace_terms: data.result.workspace_terms || [],
              });
            }
          } else if (data.type === "notes_updated") {
            refreshNotes();
          } else if (data.type === "vc_roundtable_partial" && Array.isArray(data.messages)) {
            if (!vcPrivacyMode) {
              setVcMessages(data.messages);
            }
          } else if (data.type === "vc_user_transcript_ready" && data.text) {
            if (!vcPrivacyMode) {
              setVcLiveDraftText(data.text);
            }
          } else if (data.type === "vc_live_pcm" && data.b64 && data.msg_id) {
            enqueueVcLivePcmChunk(data.msg_id, data.b64, data.sample_rate || 24000);
          } else if (data.type === "vc_live_pcm_done" && data.msg_id) {
            finishVcLivePcmStream(data.msg_id);
          } else if (data.type === "reload_window") {
            window.location.reload();
          } else if (data.type === "vram_governor_event") {
            loadCore();
          } else if (data.type === "vault_restored") {
            loadAll(true);
          } else if (data.type === "uipi_bridge_updated") {
            if (data.status) setUipiBridgeInfo(data.status);
          } else if (data.type === "conference_speaker_changed") {
            setLiveActiveSpeaker(data.active_speaker || null);
            if (Array.isArray(data.participants)) {
              setConfParticipantsInput(data.participants);
            }
          }
        } catch {}
      };
      ws.onclose = () => {
        reconnectTimer = window.setTimeout(connect, 1500);
      };
    };

    connect();
    return () => {
      if (reconnectTimer) window.clearTimeout(reconnectTimer);
      if (ws) ws.close();
    };
  }, []);

  // Wispr Flow import screen: its profile (and the "is Wispr running" check) only while it is open.
  useEffect(() => {
    if (activeTab !== "wispr") return;
    let alive = true;
    apiFetch("/api/wispr-profile")
      .then((prof) => {
        if (alive && prof) setWisprProfile(prof);
      })
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [activeTab]);

  const handleCheckUpdate = async () => {
    // Microsoft Store build: the Store installs updates, never a request to kaona-api.
    if (IS_WINDOWS_STORE) return;
    setCheckingUpdate(true);
    setUpdateBanner(null);
    // macOS: the app updates itself (electron/mac-updater.cjs asks, installs and relaunches).
    const macUpdate = (window as any).kaonaElectron?.checkMacUpdate;
    if (Boolean(settings?.strict_local_only)) {
      setUpdateBanner("Mode 100 % Local Strict actif : vérification des mises à jour en ligne désactivée.");
      setCheckingUpdate(false);
      return;
    }
    if (IS_MAC && macUpdate) {
      try {
        const r = await macUpdate();
        setUpdateBanner(
          r === "up-to-date"
            ? `Kaona Flow v${versionInfo.version} est à jour.`
            : r === "later"
              ? "Mise à jour reportée : elle sera reproposée plus tard."
              : r === "installed"
                ? "Mise à jour installée : redémarrage…"
                : `Vérification impossible (${r}).`
        );
      } finally {
        setCheckingUpdate(false);
      }
      return;
    }
    try {
      let remoteData: any = null;
      try {
        const r = await fetch(
          `https://kaona-api.lucasmoreau.fr/v1/updates/speech/check?version=${encodeURIComponent(versionInfo.version)}&platform=${IS_MAC ? "darwin-aarch64" : IS_LINUX ? "linux-x86_64" : "windows-x86_64"}`,
          { signal: AbortSignal.timeout(3500) }
        );
        if (r.ok) remoteData = await r.json();
      } catch {
        // fallback local engine
      }
      const res = await apiFetch("/api/version/check-update", { method: "POST" }).catch(() => null);
      const latestVer = remoteData?.latestVersion || res?.version || versionInfo.version;
      if (res?.version) {
        setVersionInfo((prev) => ({ ...prev, version: res.version, build_date: res?.build_date || prev.build_date }));
      }
      if (remoteData?.updateAvailable && remoteData?.url) {
        // The installer is never opened from a browser download (it would skip the Ed25519 check):
        // the engine downloads it, checks its SHA-256 and signature, and only
        // then runs it. On macOS, mac-updater.cjs does the same and asks before installing.
        setAvailableUpdate({ version: String(latestVer).slice(0, 32), notes: String(remoteData?.notes || "").slice(0, 400) });
        if (IS_MAC) {
          setUpdateBanner(t("win.updateAvailable", { version: String(latestVer) }));
          const kaonaEl = (window as unknown as { kaonaElectron?: { checkMacUpdate?: () => Promise<string> } }).kaonaElectron;
          void kaonaEl?.checkMacUpdate?.().catch(() => {});
        } else {
          setUpdatePhase("idle");
          setUpdateError("");
          setUpdateOffer({ version: String(latestVer), notes: String(remoteData?.notes || res?.release_notes || "").slice(0, 400) });
        }
      } else {
        // A plain "up to date" state, nothing offered to reinstall.
        setUpdateBanner(`Kaona Flow · ${t("updates.upToDate", { version: latestVer })}`);
      }
      await loadAll();
    } catch {
      setUpdateBanner(`Kaona Flow · ${t("updates.upToDate", { version: versionInfo.version })}`);
    } finally {
      setCheckingUpdate(false);
    }
  };

  // The small "update available" icon next to Minimize: shown from the moment a newer version is
  // known (button, automatic check below, or mac-updater.cjs), even after "Later" on the banner.
  useEffect(() => {
    const off = window.kaonaElectron?.onUpdateAvailable?.((info) => {
      const version = String(info?.version || "").slice(0, 32);
      if (version) setAvailableUpdate((prev) => prev ?? { version, notes: "" });
    });
    if (IS_MAC || IS_WINDOWS_STORE) return () => off?.();
    let stopped = false;
    const run = async () => {
      if (stopped) return;
      try {
        // As mac-updater.cjs: the engine's own answer, read now. No answer (engine not
        // ready) or 100 % Strict Local: no request this time.
        const [engineSettings, engineVersion] = await Promise.all([
          apiFetch<Record<string, unknown>>("/api/settings"),
          apiFetch<{ version?: unknown }>("/api/version"),
        ]);
        const version = String(engineVersion?.version || "");
        if (stopped || engineSettings?.strict_local_only !== false || !version) return;
        const r = await fetch(
          `https://kaona-api.lucasmoreau.fr/v1/updates/speech/check?version=${encodeURIComponent(version)}&platform=${IS_LINUX ? "linux-x86_64" : "windows-x86_64"}`,
          { signal: AbortSignal.timeout(5000) }
        );
        if (!r.ok) return;
        const data = await r.json();
        if (!stopped && data?.updateAvailable && data?.url && data?.latestVersion) {
          setAvailableUpdate({ version: String(data.latestVersion).slice(0, 32), notes: String(data.notes || "").slice(0, 400) });
        }
      } catch {}
    };
    const first = window.setTimeout(run, UPDATE_AUTO_FIRST_MS);
    const every = window.setInterval(run, UPDATE_AUTO_EVERY_MS);
    return () => {
      stopped = true;
      off?.();
      window.clearTimeout(first);
      window.clearInterval(every);
    };
  }, []);

  const openAvailableUpdate = () => {
    if (!availableUpdate) return;
    if (IS_MAC) {
      // mac-updater.cjs asks « Installer et relancer » / « Plus tard » itself.
      void window.kaonaElectron?.checkMacUpdate?.().catch(() => {});
      return;
    }
    if (!updateOffer) {
      setUpdatePhase("idle");
      setUpdateError("");
      setUpdateOffer(availableUpdate);
    }
    document.querySelector(".kaona__main")?.scrollTo({ top: 0, behavior: "smooth" });
  };

  // One step: download, verify (SHA-256 + Ed25519, in the engine), install over the current version, restart.
  const handleInstallUpdateNow = async () => {
    if (!updateOffer || IS_WINDOWS_STORE) return;
    setUpdateError("");
    setUpdatePhase("downloading");
    setUpdatePct(0);
    const poll = window.setInterval(async () => {
      try {
        const v = await apiFetch<any>("/api/version");
        const pct = Number(v?.ota_state?.progress_pct);
        if (Number.isFinite(pct)) setUpdatePct(Math.max(0, Math.min(100, Math.round(pct))));
      } catch {}
    }, 700);
    try {
      const dl = await apiFetch<any>("/api/version/download-update", { method: "POST" });
      if (!dl?.ok) throw new Error(String(dl?.error || "Téléchargement impossible."));
      setUpdatePct(100);
      setUpdatePhase("installing");
      const ap = await apiFetch<any>("/api/version/apply-update?silent=true", { method: "POST" });
      if (!ap?.ok) throw new Error(String(ap?.error || "Installation impossible."));
      // The installer now closes this window, replaces the files and starts the new version.
    } catch (e: any) {
      setUpdateError(String(e?.message || e));
      setUpdatePhase("error");
    } finally {
      window.clearInterval(poll);
    }
  };

  const handleQuickSaveGemini = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!quickGeminiInput.trim()) return;
    const res = await apiFetch("/api/keys", {
      method: "PUT",
      body: JSON.stringify({ GEMINI_API_KEY: quickGeminiInput.trim() }),
    });
    setMaskedKeys(res);
    setQuickGeminiInput("");
    setQuickGeminiSaved(true);
    setTimeout(() => setQuickGeminiSaved(false), 4000);
    await apiFetch("/api/settings", {
      method: "PUT",
      body: JSON.stringify({ llm_provider: "gemini", pipeline_mode: "hybrid_turbo" }),
    });
    loadAll();
  };

  // Kaona Kit 1.2.0: a deleted row leaves at once (dissolve), the real deletion waits for the
  // « Undo » bar (undoBar). Keys: "history:<id>", "dict:<id>", "snippet:<id>", "note:<id>".
  const [pendingDelete, setPendingDelete] = useState<Set<string>>(() => new Set());
  const markPendingDelete = (key: string, on: boolean) =>
    setPendingDelete((prev) => {
      const next = new Set(prev);
      if (on) next.add(key);
      else next.delete(key);
      return next;
    });
  const rowOf = (el?: Element | null) => (el ? el.closest("[data-kcascade-key]") : null);
  const historyListRef = useRef<HTMLDivElement | null>(null);
  const settingsTabsRef = useRef<HTMLDivElement | null>(null);
  const dictListRef = useRef<HTMLDivElement | null>(null);
  const snippetListRef = useRef<HTMLDivElement | null>(null);
  const noteListRef = useRef<HTMLDivElement | null>(null);

  const handleCopy = async (entry: HistoryEntry, fromEl?: Element | null) => {
    await navigator.clipboard.writeText(entry.polished_text);
    playKaonaSound("copy");
    flyToClipboardChip(fromEl || null);
    setCopiedId(entry.id);
    setTimeout(() => setCopiedId(null), 1500);
  };

  const handleRetry = async (entryId: string) => {
    setRetryingId(entryId);
    try {
      await apiFetch(`/api/history/${entryId}/retry`, { method: "POST" });
      await refreshHistory();
    } finally {
      setRetryingId(null);
    }
  };

  const handleDeleteHistory = (entryId: string, fromEl?: Element | null) => {
    const key = `history:${entryId}`;
    deleteWithUndo(rowOf(fromEl), {
      text: t("undo.dictationDeleted"),
      undoLabel: t("undo.undo"),
      hide: () => markPendingDelete(key, true),
      restore: () => markPendingDelete(key, false),
      commit: async () => {
        await apiFetch(`/api/history/${entryId}`, { method: "DELETE" });
        setHistory((prev) => prev.filter((h) => h.id !== entryId));
        markPendingDelete(key, false);
        refreshHistory();
      },
    });
  };

  const handleSaveHistoryEdit = async (entryId: string) => {
    if (!editingHistoryText.trim()) return;
    await apiFetch(`/api/history/${entryId}`, {
      method: "PUT",
      body: JSON.stringify({ polished_text: editingHistoryText.trim(), learn_diff: true }),
    });
    try {
      await navigator.clipboard.writeText(editingHistoryText.trim());
      setCopiedId(entryId);
      setTimeout(() => setCopiedId(null), 1500);
    } catch {}
    setEditingHistoryId(null);
    setEditingHistoryText("");
    refreshHistory();
  };

  const handleAddDictionary = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!newWord.trim()) return;
    await apiFetch("/api/dictionary", {
      method: "POST",
      body: JSON.stringify({
        word: newWord.trim(),
        replacement: newReplacement.trim() || null,
        category: newCategory,
      }),
    });
    setNewWord("");
    setNewReplacement("");
    refreshDictionary();
  };

  const handleDeleteDictionary = (id: string, fromEl?: Element | null) => {
    const key = `dict:${id}`;
    if (editingDictId === id) {
      setEditingDictId(null);
    }
    deleteWithUndo(rowOf(fromEl), {
      text: t("undo.wordDeleted"),
      undoLabel: t("undo.undo"),
      hide: () => markPendingDelete(key, true),
      restore: () => markPendingDelete(key, false),
      commit: async () => {
        await apiFetch(`/api/dictionary/${id}`, { method: "DELETE" });
        setDictionary((prev) => prev.filter((d) => d.id !== id));
        markPendingDelete(key, false);
      },
    });
  };

  const handleStartEditDictionary = (item: DictionaryItem) => {
    setEditingDictId(item.id);
    setEditingDictOrigWord(item.word);
    setEditingDictWord(item.word);
    setEditingDictReplacement(item.replacement || "");
    setEditingDictCategory(item.category || "tech");
  };

  const handleSaveEditDictionary = async (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    const w = editingDictWord.trim();
    if (!w || !editingDictId) return;
    if (w.toLowerCase() !== editingDictOrigWord.trim().toLowerCase()) {
      await apiFetch(`/api/dictionary/${editingDictId}`, { method: "DELETE" });
    }
    await apiFetch("/api/dictionary", {
      method: "POST",
      body: JSON.stringify({
        word: w,
        replacement: editingDictReplacement.trim() || null,
        category: editingDictCategory,
      }),
    });
    setEditingDictId(null);
    refreshDictionary();
  };

  const handleExportDictionary = async (fmt: "csv" | "json") => {
    try {
      const r = await fetch(`${ENGINE_HTTP}/api/dictionary/export?format=${fmt}`, {
        headers: engineHeaders(),
      });
      if (!r.ok) return;
      const content = fmt === "csv" ? await r.text() : JSON.stringify(await r.json(), null, 2);
      const blob = new Blob([content], {
        type: fmt === "csv" ? "text/csv;charset=utf-8" : "application/json;charset=utf-8",
      });
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = `kaona-dictionary.${fmt}`;
      document.body.appendChild(a);
      a.click();
      a.remove();
      URL.revokeObjectURL(url);
    } catch {}
  };

  const handleImportDictionaryFile = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    try {
      const rawText = await file.text();
      let bodyPayload: Record<string, any> = { csv: rawText };
      if (file.name.toLowerCase().endsWith(".json") || rawText.trim().startsWith("{") || rawText.trim().startsWith("[")) {
        try {
          const parsed = JSON.parse(rawText);
          bodyPayload = Array.isArray(parsed) ? { items: parsed } : { data: parsed };
        } catch {}
      }
      const res = await apiFetch<{ imported?: number }>("/api/dictionary/import", {
        method: "POST",
        body: JSON.stringify(bodyPayload),
      });
      setDictIoFlash(`${res?.imported ?? 0} mot(s) importé(s)`);
      window.setTimeout(() => setDictIoFlash(null), 4000);
      refreshDictionary();
    } catch {}
  };

  const handleAddSnippet = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!newTrigger.trim() || !newExpansion.trim()) return;
    await apiFetch("/api/snippets", {
      method: "POST",
      body: JSON.stringify({
        trigger_phrase: newTrigger.trim(),
        expansion: newExpansion.trim(),
        category: "general",
      }),
    });
    setNewTrigger("");
    setNewExpansion("");
    refreshSnippets();
  };

  const handleDeleteSnippet = (id: string, fromEl?: Element | null) => {
    const key = `snippet:${id}`;
    deleteWithUndo(rowOf(fromEl), {
      text: t("undo.snippetDeleted"),
      undoLabel: t("undo.undo"),
      hide: () => markPendingDelete(key, true),
      restore: () => markPendingDelete(key, false),
      commit: async () => {
        await apiFetch(`/api/snippets/${id}`, { method: "DELETE" });
        setSnippets((prev) => prev.filter((s) => s.id !== id));
        markPendingDelete(key, false);
      },
    });
  };

  const handleExportSnippets = async (fmt: "csv" | "json") => {
    try {
      const r = await fetch(`${ENGINE_HTTP}/api/snippets/export?format=${fmt}`, {
        headers: engineHeaders(),
      });
      if (!r.ok) return;
      const content = fmt === "csv" ? await r.text() : JSON.stringify(await r.json(), null, 2);
      const blob = new Blob([content], {
        type: fmt === "csv" ? "text/csv;charset=utf-8" : "application/json;charset=utf-8",
      });
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = `kaona-snippets.${fmt}`;
      document.body.appendChild(a);
      a.click();
      a.remove();
      URL.revokeObjectURL(url);
    } catch {}
  };

  const handleImportSnippetsFile = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    try {
      const rawText = await file.text();
      let bodyPayload: Record<string, any> = { csv: rawText };
      if (file.name.toLowerCase().endsWith(".json") || rawText.trim().startsWith("{") || rawText.trim().startsWith("[")) {
        try {
          const parsed = JSON.parse(rawText);
          bodyPayload = Array.isArray(parsed) ? { items: parsed } : { data: parsed };
        } catch {}
      }
      const res = await apiFetch<{ imported?: number }>("/api/snippets/import", {
        method: "POST",
        body: JSON.stringify(bodyPayload),
      });
      setSnipIoFlash(`${res?.imported ?? 0} snippet(s) importé(s)`);
      window.setTimeout(() => setSnipIoFlash(null), 4000);
      refreshSnippets();
    } catch {}
  };

  const handleCreateStyle = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!newStyleName.trim()) return;
    const patterns = newStylePatterns
      .split(",")
      .map((s) => s.trim())
      .filter(Boolean);
    const created = await apiFetch<StyleProfile>("/api/styles", {
      method: "POST",
      body: JSON.stringify({
        name: newStyleName.trim(),
        description: newStyleDesc.trim(),
        app_patterns: patterns,
        tone_prompt:
          newStylePrompt.trim() ||
          "Corrige la ponctuation et les hésitations tout en respectant le ton naturel de l'utilisateur.",
        language: newStyleLang || "default",
      }),
    });
    setNewStyleName("");
    setNewStyleDesc("");
    setNewStylePatterns("");
    setNewStylePrompt("");
    setNewStyleLang("default");
    setShowNewStyleForm(false);
    if (created?.id) {
      setStyleSavedFlash(created.id);
      window.setTimeout(() => {
        setStyleSavedFlash((prev) => (prev === created.id ? null : prev));
      }, 3500);
    }
    const styls = await apiFetch<StyleProfile[]>("/api/styles").catch(() => null);
    if (styls) setStyles(styls);
  };

  const handleDeleteStyle = async (profileId: string) => {
    if (profileId === "default") return;
    await apiFetch(`/api/styles/${profileId}`, { method: "DELETE" });
    setStyles((prev) => prev.filter((s) => s.id !== profileId));
  };

  const handleSaveStyle = async (profileId: string) => {
    const patterns = stylePatternsDraft
      .split(",")
      .map((s) => s.trim())
      .filter(Boolean);
    await apiFetch(`/api/styles/${profileId}`, {
      method: "PUT",
      body: JSON.stringify({
        tone_prompt: stylePromptDraft,
        app_patterns: patterns,
        language: styleLangDraft || "default",
      }),
    });
    setEditingStyleId(null);
    setStyleSavedFlash(profileId);
    window.setTimeout(() => {
      setStyleSavedFlash((prev) => (prev === profileId ? null : prev));
    }, 3500);
    const styls = await apiFetch<StyleProfile[]>("/api/styles").catch(() => null);
    if (styls) setStyles(styls);
  };

  const handleUpdateSetting = async (key: string, value: any) => {
    const next = { ...settings, [key]: value };
    setSettings(next);
    if (key === "whisper_language") {
      window.kaonaElectron?.setDictationLanguage?.(String(value));
    }
    try {
      localStorage.setItem("kaona_cached_settings", JSON.stringify(next));
    } catch {}
    const updated = await apiFetch<Record<string, any>>("/api/settings", {
      method: "PUT",
      body: JSON.stringify({ [key]: value }),
    }).catch(() => null);
    if (updated && typeof updated === "object") {
      setSettings(updated);
      try {
        localStorage.setItem("kaona_cached_settings", JSON.stringify(updated));
      } catch {}
    }
    if (key === "preferred_mic_substring") {
      refreshAudioDevices();
    } else if (key === "whisper_model" || key === "llm_provider") {
      loadCore();
    }
  };

  const handleSaveKeys = async (e: React.FormEvent) => {
    e.preventDefault();
    const payload: Record<string, string> = {};
    for (const [k, v] of Object.entries(keyInputs)) {
      if (v.trim()) payload[k] = v.trim();
    }
    const res = await apiFetch("/api/keys", {
      method: "PUT",
      body: JSON.stringify(payload),
    });
    setMaskedKeys(res);
    setKeyInputs({
      GEMINI_API_KEY: "",
      XAI_API_KEY: "",
      DEEPSEEK_API_KEY: "",
      ANTHROPIC_API_KEY: "",
      OPENAI_API_KEY: "",
    });
  };

  const handleTestLlm = async () => {
    setTestingLlm(true);
    try {
      const res = await apiFetch("/api/keys/test", { method: "POST" });
      setTestResult(res);
    } finally {
      setTestingLlm(false);
    }
  };

  const handleImportWispr = async () => {
    const res = await apiFetch("/api/import-wispr", { method: "POST" });
    setImportStatus(
      `Synchronisé : ${res.imported_words} mots, ${res.imported_snippets} snippets et ${res.imported_history} dictées depuis ton compte Wispr Flow.`
    );
    loadAll();
  };

  const handleSaveNote = async (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    if (!noteContentDraft.trim()) return;
    const saved = await apiFetch<NoteItem>("/api/notes", {
      method: "POST",
      body: JSON.stringify({
        id: activeNoteId,
        title: noteTitleDraft.trim() || null,
        content: noteContentDraft,
      }),
    });
    setActiveNoteId(saved.id);
    setNoteTitleDraft(saved.title);
    loadAll();
  };

  const handleDeleteNote = (id: string, fromEl?: Element | null) => {
    const key = `note:${id}`;
    deleteWithUndo(rowOf(fromEl), {
      text: t("undo.noteDeleted"),
      undoLabel: t("undo.undo"),
      hide: () => markPendingDelete(key, true),
      restore: () => markPendingDelete(key, false),
      commit: async () => {
        await apiFetch(`/api/notes/${id}`, { method: "DELETE" });
        markPendingDelete(key, false);
        if (activeNoteId === id) {
          setActiveNoteId(null);
          setNoteTitleDraft("");
          setNoteContentDraft("");
        }
        loadAll();
      },
    });
  };

  // ------------------------------------------------------------------
  // Mode Conférence & Réunions Handlers
  // ------------------------------------------------------------------
  const formatSecMMSS = (sec: number): string => {
    const s = Math.max(0, Math.round(sec || 0));
    const mm = Math.floor(s / 60);
    const ss = s % 60;
    return `${String(mm).padStart(2, "0")}:${String(ss).padStart(2, "0")}`;
  };

  const formatConferenceWallClock = (
    createdAtIso: string | undefined,
    offsetSec: number = 0,
    explicitClock?: string | null
  ): string | null => {
    if (explicitClock && explicitClock.trim()) return explicitClock.trim();
    if (!createdAtIso) return null;
    try {
      const baseMs = new Date(createdAtIso).getTime();
      if (Number.isNaN(baseMs)) return null;
      const d = new Date(baseMs + Math.max(0, offsetSec || 0) * 1000);
      return d.toLocaleTimeString("fr-FR", {
        hour: "2-digit",
        minute: "2-digit",
        second: "2-digit",
      });
    } catch {
      return null;
    }
  };

  const seekConferenceAudioTo = (sec: number) => {
    const el = confAudioRef.current;
    if (!el) return;
    try {
      el.currentTime = Math.max(0, sec || 0);
      el.play().catch(() => {});
    } catch {}
  };

  const handleAskConferenceQuestion = async (confId: string, customQuestion?: string) => {
    const q = (customQuestion ?? confQaQuestion).trim();
    if (!q || askingConfQa) return;
    setAskingConfQa(true);
    if (!customQuestion) setConfQaQuestion("");
    try {
      const res = await apiFetch<{
        question: string;
        answer: string;
        provider: string;
        latency_ms: number;
      }>(`/api/conferences/${confId}/ask`, {
        method: "POST",
        body: JSON.stringify({ question: q }),
      });
      if (res?.answer) {
        setConfQaAnswers((prev) => ({
          ...prev,
          [confId]: [res, ...(prev[confId] || [])].slice(0, 8),
        }));
      }
    } catch {
      // Ignore error
    } finally {
      setAskingConfQa(false);
    }
  };

  const renderQaAnswerWithTimestamps = (answerText: string) => {
    const parts = answerText.split(/(\[\d{1,2}:\d{2}(?:\s*•\s*[^\]]+)?\])/g);
    return parts.map((part, idx) => {
      const m = part.match(/^\[(\d{1,2}):(\d{2})(?:\s*•\s*([^\]]+))?\]$/);
      if (m) {
        const sec = parseInt(m[1], 10) * 60 + parseInt(m[2], 10);
        return (
          <button
            key={idx}
            type="button"
            onClick={() => seekConferenceAudioTo(sec)}
            className="inline-flex items-center gap-1 px-2 py-0.5 mx-0.5 rounded-full text-[10.5px] font-mono font-semibold bg-[#68bdb0]/20 text-[#9fd9cf] border border-[#68bdb0]/40 hover:bg-[#68bdb0]/35 cursor-pointer transition"
            title="Cliquer pour écouter ce passage dans l'audio de la conférence"
          >
            ▶ {m[1]}:{m[2]}
            {m[3] ? ` • ${m[3].trim()}` : ""}
          </button>
        );
      }
      return <React.Fragment key={idx}>{part}</React.Fragment>;
    });
  };

  const activeConference = React.useMemo(
    () => conferences.find((c) => c.id === activeConferenceId) || conferences[0] || null,
    [conferences, activeConferenceId]
  );
  // The conference being recorded, whichever one is open in the detail panel.
  const recordingConference = React.useMemo(
    () =>
      conferences.find((c) => c.id === activeConferenceId && c.status === "recording") ||
      conferences.find((c) => c.status === "recording") ||
      null,
    [conferences, activeConferenceId]
  );

  useEffect(() => {
    setConfHumanNotesDraft(activeConference?.human_notes || "");
  }, [activeConference?.id]);

  const handleSaveHumanNotes = async (overrideNotes?: string) => {
    if (!activeConference?.id || savingHumanNotes) return;
    const textVal = overrideNotes !== undefined ? overrideNotes : confHumanNotesDraft;
    setSavingHumanNotes(true);
    try {
      const saved = await apiFetch<ConferenceItem>(
        `/api/conferences/${activeConference.id}/human-notes`,
        {
          method: "PUT",
          body: JSON.stringify({ human_notes: textVal }),
        }
      );
      if (saved?.id) {
        setConferences((prev) => prev.map((c) => (c.id === saved.id ? saved : c)));
        setHumanNotesSavedFlash(true);
        window.setTimeout(() => setHumanNotesSavedFlash(false), 1800);
      }
    } catch {} finally {
      setSavingHumanNotes(false);
    }
  };

  const handleEnrichHybridNotes = async () => {
    if (!activeConference?.id || enrichingHybridNotes) return;
    setEnrichingHybridNotes(true);
    try {
      const saved = await apiFetch<ConferenceItem>(
        `/api/conferences/${activeConference.id}/hybrid-notes`,
        {
          method: "POST",
          body: JSON.stringify({ human_notes: confHumanNotesDraft }),
        }
      );
      if (saved?.id) {
        setConferences((prev) => prev.map((c) => (c.id === saved.id ? saved : c)));
      }
    } catch (err: any) {
      alert(err?.message || "Erreur lors de la fusion des notes hybrides.");
    } finally {
      setEnrichingHybridNotes(false);
    }
  };

  const handleStartConference = async () => {
    playSoundCue("start");
    const res = await apiFetch<ConferenceItem>("/api/conferences/start", {
      method: "POST",
      body: JSON.stringify({
        title: confTitleInput.trim() || "Conférence",
        participants: confParticipantsInput.length > 0 ? confParticipantsInput : ["Vous", "Interlocuteur 2"],
      }),
    });
    if (res?.id) {
      setActiveConferenceId(res.id);
    }
    setLiveActiveSpeaker(null);
    loadAll();
  };

  const handleStopConference = async () => {
    playSoundCue("stop");
    const res = await apiFetch<ConferenceItem>("/api/conferences/stop", {
      method: "POST",
    });
    if (res?.id) {
      setActiveConferenceId(res.id);
    }
    setConfViewMode("compacted");
    loadAll();
  };

  const handleSetLiveSpeaker = async (speaker: string | null) => {
    setLiveActiveSpeaker(speaker);
    await apiFetch("/api/conferences/speaker", {
      method: "POST",
      body: JSON.stringify({ speaker: speaker || "auto" }),
    });
  };

  const handleAddParticipantInput = (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    const clean = newParticipantDraft.trim();
    if (!clean) return;
    if (!confParticipantsInput.includes(clean)) {
      const next = [...confParticipantsInput, clean];
      setConfParticipantsInput(next);
      if (engineState === "listening" && engineMode === "conference") {
        handleSetLiveSpeaker(clean);
      }
    }
    setNewParticipantDraft("");
  };

  const handleRemoveParticipantInput = (name: string) => {
    if (confParticipantsInput.length <= 1) return;
    setConfParticipantsInput((prev) => prev.filter((p) => p !== name));
  };

  const handleRenameConferenceTitle = async (conf: ConferenceItem, newTitle: string) => {
    const clean = newTitle.trim();
    if (!clean || clean === conf.title) return;
    await apiFetch(`/api/conferences/${conf.id}`, {
      method: "PUT",
      body: JSON.stringify({ title: clean }),
    });
    loadAll();
  };

  const handleRenameSpeakerInConference = async (conf: ConferenceItem, oldName: string, newName: string) => {
    const clean = newName.trim();
    setRenamingSpeaker(null);
    setRenameSpeakerDraft("");
    if (!clean || clean === oldName) return;
    await apiFetch(`/api/conferences/${conf.id}`, {
      method: "PUT",
      body: JSON.stringify({ rename_speaker: { old: oldName, new: clean } }),
    });
    loadAll();
  };

  const handleCycleSegmentSpeaker = async (conf: ConferenceItem, segId: string) => {
    const parts = conf.participants?.length > 0 ? conf.participants : ["Vous", "Interlocuteur 2"];
    const nextSegments = conf.segments.map((seg) => {
      if (seg.id !== segId) return seg;
      const idx = parts.indexOf(seg.speaker);
      const nextSp = parts[(idx + 1) % parts.length];
      return { ...seg, speaker: nextSp };
    });
    await apiFetch(`/api/conferences/${conf.id}`, {
      method: "PUT",
      body: JSON.stringify({ segments: nextSegments }),
    });
    loadAll();
  };

  const handleSaveSegmentEdit = async (conf: ConferenceItem, segId: string) => {
    const clean = editingSegmentText.trim();
    setEditingSegmentId(null);
    setEditingSegmentText("");
    if (!clean) return;
    const nextSegments = conf.segments.map((seg) =>
      seg.id === segId ? { ...seg, text: clean } : seg
    );
    await apiFetch(`/api/conferences/${conf.id}`, {
      method: "PUT",
      body: JSON.stringify({ segments: nextSegments }),
    });
    loadAll();
  };

  const handleEnrichConference = async (confId: string) => {
    setEnrichingConferenceId(confId);
    try {
      await apiFetch(`/api/conferences/${confId}/enrich`, { method: "POST" });
      await loadAll();
    } finally {
      setEnrichingConferenceId(null);
    }
  };

  const handleReconstructConference = async (confId: string) => {
    setEnrichingConferenceId(confId);
    try {
      await apiFetch(`/api/conferences/${confId}/reconstruct`, { method: "POST" });
      await loadAll();
    } finally {
      setEnrichingConferenceId(null);
    }
  };

  const handleTranslateConference = async (confId: string, targetLang?: string) => {
    const lang = targetLang || confTargetLang || "fr";
    setTranslatingConfId(confId);
    setConfTranslateError(null);
    try {
      await apiFetch(`/api/conferences/${confId}/translate`, {
        method: "POST",
        body: JSON.stringify({ target_lang: lang }),
      });
      await loadAll();
      if (confLangView === "original") {
        setConfLangView("bilingual");
      }
    } catch (err: any) {
      // E.g. no API key nor Ollama: the engine says so (engine/brain/llm_polish.py, TranslationUnavailable).
      setConfTranslateError({ confId, message: err?.message || "La traduction de la conférence a échoué." });
    } finally {
      setTranslatingConfId(null);
    }
  };

  const handleCreateConferenceFromText = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!importTranscriptText.trim()) return;
    const created = await apiFetch<ConferenceItem>("/api/conferences/from-text", {
      method: "POST",
      body: JSON.stringify({
        title: confTitleInput.trim() || "Conférence",
        participants: confParticipantsInput,
        raw_transcript: importTranscriptText.trim(),
      }),
    });
    setImportTranscriptText("");
    setShowImportTranscriptModal(false);
    if (created?.id) {
      setActiveConferenceId(created.id);
      setConfViewMode("compacted");
    }
    loadAll();
  };

  const handleDeleteConference = async (confId: string) => {
    await apiFetch(`/api/conferences/${confId}`, { method: "DELETE" });
    loadAll();
  };

  const copyConferenceText = async (text: string, badgeKey: string) => {
    await navigator.clipboard.writeText(text);
    setConfCopiedBadge(badgeKey);
    setTimeout(() => setConfCopiedBadge(null), 1800);
  };

  const openExternalUrl = (url: string) => {
    if (window.kaonaElectron?.openExternal) {
      window.kaonaElectron.openExternal(url);
    } else {
      window.open(url, "_blank");
    }
  };

  const filteredDictionary = dictionary.filter((d) => {
    if (pendingDelete.has(`dict:${d.id}`)) return false;
    if (dictFilter !== "all" && d.category !== dictFilter) return false;
    if (dictOnlyReplacements && !d.replacement) return false;
    const q = dictSearch.trim().toLowerCase();
    if (!q) return true;
    return (
      d.word.toLowerCase().includes(q) ||
      (d.replacement || "").toLowerCase().includes(q) ||
      (d.category || "").toLowerCase().includes(q)
    );
  });

  const mmInfo = audioData?.mmdevice;

  const groupedHistory = React.useMemo(() => {
    const groups: { label: string; items: HistoryEntry[] }[] = [];
    for (const item of history) {
      if (pendingDelete.has(`history:${item.id}`)) continue;
      const label = formatDayGroupLabel(item.timestamp_ms, lang);
      const last = groups[groups.length - 1];
      if (!last || last.label !== label) {
        groups.push({ label, items: [item] });
      } else {
        last.items.push(item);
      }
    }
    return groups;
  }, [history, lang, pendingDelete]);
  useKaonaCascade(historyListRef, groupedHistory);
  useKaonaPill(settingsTabsRef, `${activeTab}|${settingsSection}`);
  useKaonaCascade(dictListRef, filteredDictionary.length + "|" + dictSearch + "|" + dictFilter);
  useKaonaCascade(snippetListRef, snippets);
  useKaonaCascade(noteListRef, notes);

  // Kaona Studio Semantic Tokens (matching Kaona Capture & Kaona Player)
  const bgMain = isDark
    ? "bg-[#0b0c10] text-[#f3f4f8]"
    : "bg-[#f3f4f8] text-[#14151a]";
  const bgSidebar = isDark ? "kaona-glass-dock-dark" : "kaona-glass-dock-light";
  const bgCard = isDark
    ? "kaona-glass-card-dark rounded-2xl"
    : "kaona-glass-card-light rounded-2xl";
  const bgSubtle = isDark
    ? "kaona-glass-subtle-dark rounded-xl"
    : "kaona-glass-subtle-light rounded-xl";
  const bgHoverRow = isDark ? "hover:bg-white/[0.04]" : "hover:bg-black/[0.03]";
  const textPrimary = isDark ? "text-[#f3f4f8]" : "text-[#14151a]";
  const textSecondary = isDark ? "text-[#b6bad0]" : "text-[#545863]";
  const textMuted = isDark ? "text-[#7d8299]" : "text-[#858994]";
  const btnPrimary = isDark
    ? "bg-[#c4a8ff] hover:bg-[#d3beff] text-[#0b0c10] font-semibold shadow-[0_4px_16px_rgba(196,168,255,0.25)]"
    : "bg-[#14151a] hover:bg-[#282a30] text-white font-semibold shadow-[0_4px_14px_rgba(0,0,0,0.15)]";
  const btnSecondary = isDark
    ? "bg-white/[0.05] hover:bg-white/[0.10] border border-white/[0.10] text-[#f3f4f8]"
    : "bg-white/85 hover:bg-white border border-black/[0.08] text-[#14151a]";
  const calloutLumen = isDark
    ? "kaona-glass-lumen-dark text-[#f3f4f8] rounded-2xl"
    : "kaona-glass-lumen-light text-[#14151a] rounded-2xl";
  const inputStyle = isDark
    ? "bg-white/[0.04] border border-white/[0.12] text-[#f3f4f8] placeholder:text-[#7d8299] focus:border-[#c4a8ff]"
    : "bg-white border border-black/[0.12] text-[#14151a] placeholder:text-[#858994] focus:border-[#c4a8ff]";

  const geminiConfigured = Boolean(maskedKeys["GEMINI_API_KEY"]?.configured);
  const geminiKeyFormatInvalid = Boolean(
    geminiConfigured &&
      maskedKeys["GEMINI_API_KEY"]?.masked &&
      !maskedKeys["GEMINI_API_KEY"].masked.startsWith("AIza") &&
      !maskedKeys["GEMINI_API_KEY"].masked.startsWith("AQ.")
  );

  const currentThemeLabel =
    KAONA_THEMES.find((t) => t.id === kaonaTheme)?.label || "Sombre Kaona";

  return (
    <div
      className="kaona-shell"
      style={{ ["--side-w" as any]: `${sideWidth}px` }}
    >
      {/* ─── LIVING COVER AMBIENT GLOW (matching Kaona Capture & Kaona Player) ─── */}
      <div className={`living-cover ${livingCoverOn ? "is-on" : ""}`}>
        <div className="living-cover__blob living-cover__blob--0" />
        <div className="living-cover__blob living-cover__blob--1" />
        <div className="living-cover__blob living-cover__blob--2" />
      </div>

      {/* ─── TOP-RIGHT KAONA WINDOW CONTROLS (.k-winbar) ─── */}
      <div className={`k-winbar${IS_MAC ? " k-winbar--mac" : ""}`} aria-label="Kaona Window Controls">
        <div className="k-winbtns">
          <div className="k-winbtns k-winbar__ctl">
            {availableUpdate && !IS_WINDOWS_STORE && (
              <button
                type="button"
                className="k-winbtn k-winbtn--ctl k-winbtn--update"
                title={t("win.updateAvailable", { version: availableUpdate.version })}
                aria-label={t("win.updateAvailable", { version: availableUpdate.version })}
                onClick={openAvailableUpdate}
              >
                <svg viewBox="0 0 12 12" width="11" height="11" fill="none" stroke="currentColor" strokeWidth="1.1" strokeLinecap="round" strokeLinejoin="round">
                  <path d="M6 1.5v6.2" />
                  <path d="M3.4 5.2 6 7.8l2.6-2.6" />
                  <path d="M1.8 10.4h8.4" />
                </svg>
                <span className="k-winbtn__dot" aria-hidden="true" />
              </button>
            )}
            <button
              type="button"
              className="k-winbtn k-winbtn--ctl k-winbtn--min"
              title={t("win.minimize")}
              aria-label={t("win.minimize")}
              onClick={() => window.kaonaElectron?.minimizeDashboard()}
            >
              <svg
                viewBox="0 0 11 11"
                width="10"
                height="10"
                fill="none"
                stroke="currentColor"
                strokeWidth="1"
              >
                <path d="M0.5 5.5h10" />
              </svg>
            </button>

            <button
              type="button"
              className="k-winbtn k-winbtn--ctl k-winbtn--max"
              title={t("win.maximize")}
              aria-label={t("win.maximize")}
              onClick={() => window.kaonaElectron?.maximizeDashboard()}
            >
              <svg
                viewBox="0 0 11 11"
                width="10"
                height="10"
                fill="none"
                stroke="currentColor"
                strokeWidth="1"
              >
                <rect x="0.5" y="0.5" width="10" height="10" />
              </svg>
            </button>

            <button
              type="button"
              className="k-winbtn k-winbtn--ctl k-winbtn--close"
              title={t("win.close")}
              aria-label={t("win.close")}
              onClick={() => window.kaonaElectron?.closeDashboard()}
            >
              <svg
                viewBox="0 0 11 11"
                width="10"
                height="10"
                fill="none"
                stroke="currentColor"
                strokeWidth="1"
              >
                <path d="m0.5 0.5 10 10" />
                <path d="m10.5 0.5-10 10" />
              </svg>
            </button>
          </div>
        </div>
      </div>

      {/* ─── LEFT SIDEBAR (.kaona__side) ─── */}
      <aside className="kaona__side">
        {/* Top-left: the Kaona Flow app icon + wordmark, as in Kaona Capture (no version clutter) */}
        <div className="brand app-drag-region" data-no-i18n="true">
          <img
            src="./kaona-flow.png"
            alt=""
            className="brand__dot object-contain"
          />
          <span className="brand__name">
            Kaona <span className="brand__light">Flow</span>
          </span>
        </div>

        {/* Primary Quick Dictation CTA (s4·c3 breathing wave while listening only) */}
        <button
          type="button"
          className={`side__open-btn app-no-drag ${
            engineState === "listening" ? "is-listening kf-rec-live" : ""
          }`}
          title={
            engineState === "listening" && engineMode === "conference"
              ? t("conf.endHint")
              : t("home.startDictation", { shortcut: shortcutLabel(settings.shortcut_ptt || "RightCtrl") })
          }
          onClick={async () => {
            if (engineState === "listening" && engineMode === "conference") {
              await handleStopConference();
            } else if (engineState === "listening") {
              playSoundCue("stop");
              await apiFetch("/api/dictation/stop", { method: "POST" });
            } else {
              playSoundCue("start");
              await apiFetch("/api/dictation/toggle-handsfree", { method: "POST" });
            }
          }}
        >
          {engineState === "listening" ? (
            <>
              <Square className="h-3.5 w-3.5 fill-current text-red-300" />
              <span>{engineMode === "conference" ? t("conf.end") : t("home.stopDictation")}</span>
            </>
          ) : (
            <>
              <Mic className="h-4 w-4 text-[#c4a8ff]" />
              <span>{t("status.ready")}</span>
            </>
          )}
          <kbd>{shortcutLabel(settings.shortcut_ptt || "RightCtrl")}</kbd>
        </button>

        {/* Global Cross-Device Vocal Memory Trigger (`Ctrl+K`) */}
        <button
          type="button"
          onClick={() => setAskMemoryOpen(true)}
          title="Interroger toute votre Mémoire Vocale PC + Mobile (Ctrl+K)"
          className={`app-no-drag mx-3 mb-2 px-3 py-2 rounded-xl border text-xs flex items-center justify-between gap-2 cursor-pointer transition ${
            isDark
              ? "bg-white/[0.03] hover:bg-white/[0.07] border-white/10 text-zinc-300"
              : "bg-black/[0.03] hover:bg-black/[0.06] border-black/10 text-zinc-700"
          }`}
        >
          <span className="flex items-center gap-2 min-w-0">
            <Search className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />
            <span className="truncate font-medium">Ask Memory</span>
          </span>
          <kbd className="px-1.5 py-0.5 rounded text-[10px] font-mono opacity-75 border border-current/20">
            {IS_MAC ? "⌘K" : "Ctrl+K"}
          </kbd>
        </button>

        {Boolean(settings.strict_local_only) && (
          <button
            type="button"
            onClick={() => {
              setActiveTab("settings");
              setSettingsSection("account");
            }}
            title="Mode 100 % Local Strict actif : zéro requête Cloud sortante"
            className="app-no-drag mx-3 mb-2 px-3 py-1.5 rounded-xl bg-emerald-500/15 hover:bg-emerald-500/25 border border-emerald-400/40 text-emerald-300 text-[11px] font-semibold flex items-center justify-between gap-2 cursor-pointer transition"
          >
            <span className="flex items-center gap-1.5 min-w-0"><Lock className="w-3 h-3 shrink-0" /><span className="truncate">{t("nav.strictLocal")}</span></span>
            <span className="text-[10px] font-mono opacity-80">Air-Gapped</span>
          </button>
        )}

        {/* Grouped Sidebar Navigation Links */}
        <nav className="nav app-no-drag">
          <div className="nav__title">{t("nav.section.dictation")}</div>

          {[
            { id: "home", label: t("nav.home"), icon: Clock, badge: history.length },
            {
              id: "voice_companion",
              label: t("nav.voice_companion"),
              icon: Volume2,
              badge: vcRoundtableMode ? "2×" : "Live",
            },
            {
              id: "voice_clone",
              label: t("nav.voice_clone"),
              icon: Mic,
              badge: `${clonesList.length || 3}`,
            },
            {
              id: "prompt_architect",
              label: t("nav.prompt_architect"),
              icon: Sparkles,
              badge: contextBasket.length > 0 ? `${contextBasket.length}` : undefined,
            },
            {
              id: "email_reply",
              label: t("nav.email_reply"),
              icon: Mail,
              badge: shortcutLabel(settings.shortcut_email_reply || "Alt+M"),
            },
            { id: "conference", label: t("nav.conference"), icon: Users, badge: conferences.length || undefined },
            { id: "subtitles", label: t("nav.subtitles"), icon: Film, badge: ".SRT" },
          ].map((item) => {
            const Icon = item.icon;
            const active = activeTab === item.id;
            return (
              <button
                key={item.id}
                type="button"
                onClick={() => setActiveTab(item.id as TabId)}
                data-kaona-survol=""
                className={`nav__item ${active ? "is-active" : ""}`}
              >
                <Icon className="nav__icon h-4 w-4 shrink-0" />
                <span className="nav__label">{item.label}</span>
                {item.badge !== undefined && <small>{item.badge}</small>}
              </button>
            );
          })}

          <div className="nav__title">{t("nav.section.customize")}</div>

          {[
            { id: "styles", label: t("nav.styles"), icon: Wand2, badge: styles.length },
            { id: "dictionary", label: t("nav.dictionary"), icon: BookOpen, badge: dictionary.length },
            { id: "snippets", label: t("nav.snippets"), icon: Zap, badge: snippets.length },
            { id: "notes", label: t("nav.notes"), icon: FileText, badge: notes.length || undefined },
            ...(window.kaonaElectron?.clipboard
              ? [{ id: "clipboard", label: t("nav.clipboard"), icon: ClipboardList, badge: undefined as number | undefined }]
              : []),
          ].map((item) => {
            const Icon = item.icon;
            const active = activeTab === item.id;
            return (
              <button
                key={item.id}
                type="button"
                onClick={() => setActiveTab(item.id as TabId)}
                data-kaona-survol=""
                className={`nav__item ${active ? "is-active" : ""}`}
                data-kaona-clip-target={item.id === "clipboard" ? "" : undefined}
              >
                <Icon className="nav__icon h-4 w-4 shrink-0" />
                <span className="nav__label">{item.label}</span>
                {item.id === "clipboard" ? (
                  <KaonaCounter value={clipUnseen} hideZero className="nav__count" title={t("clip.badge.received")} />
                ) : (
                  item.badge !== undefined && <small>{item.badge}</small>
                )}
              </button>
            );
          })}
        </nav>

        {/* Sidebar Footer: Full-width Settings Button */}
        <div className="side__foot app-no-drag">
          <button
            type="button"
            onClick={() => setActiveTab("settings")}
            data-kaona-survol=""
            className={`nav__item w-full ${activeTab === "settings" || activeTab === "audio" ? "is-active" : ""}`}
          >
            <Settings className="nav__icon h-4 w-4 shrink-0" />
            <span className="nav__label">{t("nav.settings")}</span>
          </button>
        </div>
      </aside>

      {/* Sidebar Resize Handle */}
      <div
        className="side-resize"
        onPointerDown={handleStartSidebarResize}
        onDoubleClick={() => {
          setSideWidth(SIDEBAR_DEFAULT_WIDTH);
          localStorage.removeItem("kaona_side_width");
        }}
        title="Glisser pour redimensionner la barre latérale (double-clic pour réinitialiser)"
      />

      {/* ─── MAIN WORKSPACE CONTENT (.kaona__main) ─── */}
      <main className="kaona__main space-y-6">
          {/* The local engine is installed only once the user asks for it */}
          <EngineSetupCard />
          {/* s7·d5 — Network offline / Wi-Fi restored banner */}
          {netBanner && (
            <div
              role="status"
              className={`kf-net-banner max-w-4xl mx-auto px-4 py-2.5 rounded-2xl border flex items-center gap-2.5 text-xs font-medium ${
                netBanner === "offline"
                  ? "bg-amber-500/12 border-amber-400/35 text-amber-200"
                  : "bg-emerald-500/12 border-emerald-400/35 text-emerald-200"
              }`}
            >
              {netBanner === "offline" ? (
                <WifiOff className="w-4 h-4 shrink-0" />
              ) : (
                <Wifi className="w-4 h-4 shrink-0 kf-wifi-back" />
              )}
              <span>{netBanner === "offline" ? t("net.offline") : t("net.online")}</span>
            </div>
          )}
          {/* Automatic Call Detection Banner (Discord / WhatsApp / Zoom / Meet / Teams) */}
          {detectedCall && engineState === "idle" && (
            <div className="max-w-5xl mx-auto p-4 rounded-2xl bg-emerald-950/60 border border-emerald-400/45 text-[#faf9f7] flex items-center justify-between gap-4 flex-wrap shadow-lg">
              <div className="flex items-center gap-3">
                <span className="w-3 h-3 rounded-full bg-emerald-400 animate-pulse shrink-0" />
                <div>
                  <div className="text-xs font-semibold text-emerald-200">
                    <InlineIcon icon={PhoneCall} size={12} />Appel détecté sur <strong>{detectedCall.app_name}</strong>
                    {detectedCall.window_title ? ` (${detectedCall.window_title})` : ""}
                  </div>
                  <div className="text-[11px] text-emerald-100/80">
                    Veux-tu activer le Mode Conférence (capture Microphone + Audio Système WASAPI Loopback) pour transcrire et compacter cet appel ?
                  </div>
                </div>
              </div>
              <div className="flex items-center gap-2 shrink-0">
                <button
                  type="button"
                  onClick={async () => {
                    const appLabel = detectedCall.app_name;
                    setDetectedCall(null);
                    setActiveTab("conference");
                    await apiFetch("/api/conferences/start", {
                      method: "POST",
                      body: JSON.stringify({
                        title: `Appel ${appLabel}`,
                        participants: confParticipantsInput,
                      }),
                    });
                    loadAll();
                  }}
                  className="px-3.5 py-1.5 rounded-full bg-emerald-400 hover:bg-emerald-300 text-[#0c0d10] text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition"
                >
                  <Mic className="w-3.5 h-3.5" /> Activer le Mode Conférence
                </button>
                <button
                  type="button"
                  onClick={async () => {
                    setDetectedCall(null);
                    await apiFetch("/api/conferences/dismiss-call-prompt", { method: "POST" });
                  }}
                  className={`px-3 py-1.5 rounded-full text-xs cursor-pointer ${btnSecondary}`}
                >
                  Ignorer
                </button>
              </div>
            </div>
          )}

          {/* Recoverable Dictations Banner */}
          {recoverableList.length > 0 && (
            <div className="max-w-4xl mx-auto p-4 rounded-2xl bg-[#18211f] border border-[#68bdb0]/45 text-[#faf9f7] space-y-3 shadow-lg">
              <div className="flex items-center justify-between gap-2 flex-wrap">
                <div className="flex items-center gap-2.5">
                  <img src="./orb-soft.png" alt="" className="w-5 h-5 object-contain" />
                  <span className="text-xs font-semibold text-[#9fd9cf]">
                    {t("home.recoverableCount", { count: recoverableList.length })}
                  </span>
                </div>
                <button
                  onClick={async () => {
                    await apiFetch("/api/recovery", { method: "DELETE" });
                    setRecoverableList([]);
                  }}
                  className="px-2.5 py-1 rounded-lg bg-white/8 hover:bg-white/15 border border-white/10 text-[11px] text-[#deddd7] hover:text-white cursor-pointer transition"
                >
                  {t("home.clearAll")}
                </button>
              </div>
              <div className="space-y-2">
                {recoverableList.slice(0, 3).map((rec) => (
                  <div
                    key={rec.id}
                    className="p-3 rounded-xl bg-[#111514] border border-white/10 flex items-center justify-between gap-3 flex-wrap text-xs"
                  >
                    <div className="flex items-center gap-3">
                      <span className="px-2 py-0.5 rounded-md bg-[#263834] text-[#9fd9cf] font-mono text-[11px]">
                        {Number(rec.duration_sec || 0).toFixed(1)}s
                      </span>
                      <div>
                        <div className="font-medium text-white">
                          {rec.reason || "Interrupted"}{" "}
                          {rec.app_name ? <span className="text-[#9d9c98]">• {rec.app_name}</span> : null}
                        </div>
                        {rec.partial_text && (
                          <div className="text-[11px] text-[#9d9c98] line-clamp-1 mt-0.5 select-text">
                            « {rec.partial_text} »
                          </div>
                        )}
                      </div>
                    </div>
                    <div className="flex items-center gap-2">
                      {rec.audio_path && (
                        <audio
                          controls
                          preload="none"
                          src={`${ENGINE_HTTP}/${rec.audio_path}`}
                          className="h-7 w-40 opacity-85"
                        />
                      )}
                      <button
                        onClick={async () => {
                          setRetrievingId(rec.id);
                          try {
                            const entry = await apiFetch<HistoryEntry>(
                              `/api/recovery/${rec.id}/retrieve?inject=false`,
                              { method: "POST" }
                            );
                            if (entry?.polished_text) {
                              await navigator.clipboard.writeText(entry.polished_text);
                              setCopiedId(entry.id);
                              setTimeout(() => setCopiedId(null), 2500);
                            }
                            await refreshHistory();
                          } finally {
                            setRetrievingId(null);
                          }
                        }}
                        disabled={retrievingId === rec.id}
                        className="px-3.5 py-1.5 rounded-xl bg-[#efefc9] hover:bg-white text-[#141413] font-semibold flex items-center gap-1.5 cursor-pointer transition"
                      >
                        <RefreshCw className={`w-3.5 h-3.5 ${retrievingId === rec.id ? "animate-spin" : ""}`} />
                        <span>
                          {retrievingId === rec.id ? t("home.recovering") : t("home.recoverAndCopy")}
                        </span>
                      </button>
                      <button
                        onClick={async () => {
                          await apiFetch(`/api/recovery/${rec.id}`, { method: "DELETE" });
                          await refreshHistory();
                        }}
                        title={t("home.delete")}
                        className="p-1.5 rounded-lg text-[#9d9c98] hover:text-white hover:bg-white/10 cursor-pointer"
                      >
                        <X className="w-4 h-4" />
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}
          {/* A newer version: installed from here, over the current one, then Kaona Flow restarts */}
          {updateOffer && (
            <div className={`p-3.5 rounded-xl border flex items-center justify-between gap-3 text-xs ${calloutLumen}`}>
              <div className="flex items-center gap-2 min-w-0">
                <RefreshCw className={`w-4 h-4 text-[#68bdb0] shrink-0 ${updatePhase === "downloading" || updatePhase === "installing" ? "animate-spin" : ""}`} />
                <div className="min-w-0">
                  <div className="font-medium">
                    {updatePhase === "downloading"
                      ? t("updates.downloading", { version: updateOffer.version, pct: updatePct })
                      : updatePhase === "installing"
                        ? t("updates.installing", { version: updateOffer.version })
                        : t("updates.offer", { version: updateOffer.version, current: versionInfo.version })}
                  </div>
                  {updatePhase === "error" && <div className="text-red-400 mt-0.5 break-words">{updateError}</div>}
                  {updatePhase === "idle" && updateOffer.notes && (
                    <div className={`${textSecondary} mt-0.5 line-clamp-2`}>{updateOffer.notes}</div>
                  )}
                </div>
              </div>
              {(updatePhase === "idle" || updatePhase === "error") && (
                <div className="flex items-center gap-2 shrink-0">
                  <button
                    type="button"
                    onClick={handleInstallUpdateNow}
                    className={`px-3 py-1.5 rounded-lg text-xs font-semibold cursor-pointer ${btnSecondary}`}
                  >
                    {t("updates.installNow")}
                  </button>
                  <button
                    type="button"
                    onClick={() => setUpdateOffer(null)}
                    className={`${textSecondary} hover:underline text-xs cursor-pointer`}
                  >
                    {t("updates.later")}
                  </button>
                </div>
              )}
            </div>
          )}

          {/* Update Check Notification Banner */}
          {updateBanner && (
            <div className={`p-3.5 rounded-xl border flex items-center justify-between text-xs ${calloutLumen}`}>
              <div className="flex items-center gap-2">
                <CheckCircle2 className="w-4 h-4 text-[#68bdb0] shrink-0" />
                <span className="font-medium">{updateBanner}</span>
              </div>
              <button
                onClick={() => setUpdateBanner(null)}
                className={`${textSecondary} hover:underline text-xs cursor-pointer`}
              >
                Fermer
              </button>
            </div>
          )}

          {/* Auto-Learn Banner if detected */}
          {autoLearnCandidate && (
            <div className={`p-3.5 rounded-xl border flex items-center justify-between ${calloutLumen}`}>
              <div className="flex items-center gap-2.5 text-xs">
                <Sparkles className="w-4 h-4 text-[#68bdb0]" />
                {autoLearnCandidate.autoSaved ? (
                  <span>
                    Ajouté automatiquement à ton dictionnaire après ta correction :{" "}
                    <del className={`${textMuted} mx-1`}>{autoLearnCandidate.original}</del> →{" "}
                    <strong className="underline">{autoLearnCandidate.corrected}</strong>
                  </span>
                ) : (
                  <span>
                    Correction après dictée détectée :{" "}
                    <del className={`${textMuted} mx-1`}>{autoLearnCandidate.original}</del> →{" "}
                    <strong>{autoLearnCandidate.corrected}</strong>. L'ajouter au dictionnaire ?
                  </span>
                )}
              </div>
              <div className="flex items-center gap-2">
                {autoLearnCandidate.autoSaved ? (
                  <button
                    onClick={async () => {
                      const snap = autoLearnCandidate;
                      setAutoLearnCandidate(null);
                      try {
                        const targetKey = encodeURIComponent(snap.id || snap.original);
                        const wordParam = encodeURIComponent(snap.original || "");
                        await apiFetch(`/api/dictionary/${targetKey}?word=${wordParam}`, {
                          method: "DELETE",
                        });
                      } catch {}
                      loadAll();
                    }}
                    className={`px-3 py-1 rounded-lg text-xs font-medium cursor-pointer ${btnSecondary}`}
                  >
                    Annuler
                  </button>
                ) : (
                  <button
                    onClick={async () => {
                      await apiFetch("/api/dictionary", {
                        method: "POST",
                        body: JSON.stringify({
                          word: autoLearnCandidate.original,
                          replacement: autoLearnCandidate.corrected,
                          category: "learned",
                        }),
                      });
                      setAutoLearnCandidate(null);
                      loadAll();
                    }}
                    className={`px-3 py-1 rounded-lg text-xs font-medium cursor-pointer ${btnPrimary}`}
                  >
                    Ajouter au dictionnaire
                  </button>
                )}
                <button
                  onClick={() => setAutoLearnCandidate(null)}
                  className={`${textSecondary} text-xs cursor-pointer`}
                >
                  Fermer
                </button>
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 1: HOME
             ========================================================= */}
          {activeTab === "home" && (
            <div className="max-w-4xl mx-auto space-y-5">
              {/* Top Header + Compact Stat Pills */}
              <div className="flex items-center justify-between flex-wrap gap-4">
                <div>
                  <h1 className={`text-2xl font-semibold tracking-tight ${textPrimary}`}>
                    {t("home.title")}
                  </h1>
                  <p className={`text-xs mt-0.5 ${textSecondary}`}>
                    {t("home.subtitle", { shortcut: shortcutLabel(settings.shortcut_ptt || "RightCtrl") })}
                  </p>
                </div>

                <div className="flex items-center gap-2 flex-wrap">
                  <div className={`flex items-center gap-1.5 px-3 py-1.5 rounded-full border text-xs font-medium ${bgCard}`}>
                    <Flame className="w-3.5 h-3.5 text-[#f57c00]" />
                    <span>{stats?.avg_wpm || 150} WPM</span>
                  </div>
                  <div className={`flex items-center gap-1.5 px-3 py-1.5 rounded-full border text-xs font-medium ${bgCard}`}>
                    <Sparkles className="w-3.5 h-3.5 text-[#68bdb0]" />
                    <span>
                      {(stats?.total_words || 0).toLocaleString(lang)} {t("home.words")}
                    </span>
                  </div>
                </div>
              </div>

              {/* Minimal Quick Dictation Zone */}
              <div className={`p-4 rounded-2xl border space-y-2.5 ${calloutLumen}`}>
                <div className="flex items-center justify-between gap-3 flex-wrap">
                  <div className="flex items-center gap-2">
                    <span className={`text-xs font-semibold ${textPrimary}`}>{t("home.sandboxTitle")}</span>
                    <span className={`text-[11px] ${textMuted}`}>
                      • {shortcutLabel(settings.shortcut_ptt || "RightCtrl")}
                    </span>
                  </div>

                  <div className="flex items-center gap-2 shrink-0">
                    {engineState === "listening" && (
                      <div className="kf-wave-draw flex items-center gap-1 h-7 px-3 py-1 rounded-full bg-[#141413] border border-white/10">
                        {liveBars.slice(0, 10).map((b, i) => (
                          <span
                            key={i}
                            style={{
                              height: "16px",
                              transform: `scaleY(${Math.max(0.24, Math.min(1, b)).toFixed(3)})`,
                              animationDelay: `${i * 18}ms`,
                            }}
                            className="kf-wave-bar w-1 rounded-full bg-[#c4a8ff]"
                          />
                        ))}
                      </div>
                    )}
                    {sandboxText.trim() && (
                      <>
                        <button
                          type="button"
                          onClick={async (e) => {
                            const btnEl = e.currentTarget;
                            await navigator.clipboard.writeText(sandboxText);
                            playKaonaSound("copy");
                            flyToClipboardChip(btnEl);
                            setCopiedId("__sandbox__");
                            setTimeout(() => setCopiedId(null), 1500);
                          }}
                          className={`px-2.5 py-1.5 rounded-xl text-[11px] font-medium flex items-center gap-1 cursor-pointer ${btnSecondary}`}
                        >
                          {copiedId === "__sandbox__" ? (
                            <KaonaCheck className="w-3 h-3 text-[#68bdb0]" />
                          ) : (
                            <Copy className="w-3 h-3" />
                          )}
                          <KaonaSwapText text={copiedId === "__sandbox__" ? t("home.copied") : t("home.copy")} />
                        </button>
                        <button
                          type="button"
                          onClick={() => {
                            playKaonaSound("cancel");
                            setSandboxText("");
                          }}
                          className={`px-2.5 py-1.5 rounded-xl text-[11px] cursor-pointer ${btnSecondary}`}
                        >
                          {t("home.clear")}
                        </button>
                      </>
                    )}
                    <button
                      type="button"
                      onClick={async () => {
                        if (engineState === "listening") {
                          playSoundCue("stop");
                          await apiFetch("/api/dictation/stop", { method: "POST" });
                        } else {
                          playSoundCue("start");
                          await apiFetch("/api/dictation/toggle-handsfree", { method: "POST" });
                        }
                      }}
                      className={`px-3.5 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-2 cursor-pointer transition ${
                        engineState === "listening"
                          ? "kf-rec-live bg-red-500/20 hover:bg-red-500/30 text-red-200 border border-red-400/40"
                          : btnPrimary
                      }`}
                    >
                      {engineState === "listening" ? (
                        <>
                          <Square className="w-3.5 h-3.5 fill-current text-red-300" />
                          <span>{t("home.stopDictation")}</span>
                        </>
                      ) : (
                        <>
                          <Mic className="w-3.5 h-3.5" />
                          <span>{t("status.ready")}</span>
                        </>
                      )}
                    </button>
                  </div>
                </div>

                <textarea
                  value={sandboxText}
                  onChange={(e) => setSandboxText(e.target.value)}
                  placeholder={t("home.sandboxPlaceholder")}
                  rows={2}
                  className={`w-full rounded-xl border focus:outline-none p-3 text-xs resize-none select-text ${bgCard} ${textPrimary}`}
                />
                <WebDictationNotice className={textMuted} />
              </div>

              {/* Search Bar */}
              <div className="flex items-center justify-between gap-4 pt-1">
                <div className={`text-xs font-semibold uppercase tracking-wider ${textSecondary}`}>
                  {t("nav.home")} ({history.length})
                </div>
                <div className="relative w-72">
                  <Search className={`w-3.5 h-3.5 absolute left-3 top-1/2 -translate-y-1/2 ${textMuted}`} />
                  <input
                    type="text"
                    value={searchQuery}
                    onChange={(e) => setSearchQuery(e.target.value)}
                    placeholder={t("home.searchPlaceholder")}
                    className={`w-full pl-8 pr-3 py-1.5 rounded-xl border text-xs focus:outline-none ${bgCard} ${textPrimary}`}
                  />
                </div>
              </div>

              {/* Chronological History Feed Grouped by Day */}
              {groupedHistory.length === 0 ? (
                <div className={`p-12 rounded-2xl border text-center text-xs space-y-1 ${bgCard} ${textSecondary}`}>
                  <div className={`font-medium ${textPrimary}`}>{t("home.emptyTitle")}</div>
                  <div>{t("home.emptyHint", { shortcut: shortcutLabel(settings.shortcut_ptt || "RightCtrl") })}</div>
                </div>
              ) : (
                <div ref={historyListRef} className="space-y-5">
                  {groupedHistory.map((group) => (
                    <div key={group.label} className="space-y-2">
                      <div className={`text-[11px] font-semibold tracking-wider uppercase px-1 ${textMuted}`}>
                        {group.label}
                      </div>
                      <div
                        className={`border rounded-2xl divide-y overflow-hidden ${bgCard} ${
                          isDark ? "divide-[#262624]" : "divide-[#eeebe3]"
                        }`}
                      >
                        {group.items.map((item) => {
                          const showRaw = Boolean(showRawMap[item.id]);
                          const timeStr = new Date(item.timestamp_ms).toLocaleTimeString("fr-FR", {
                            hour: "2-digit",
                            minute: "2-digit",
                          });
                          const audioUrl = item.audio_path ? `${ENGINE_HTTP}/${item.audio_path}` : null;

                          return (
                            <div
                              key={item.id}
                              data-kcascade-key={item.id}
                              data-kaona-survol=""
                              className={`px-5 py-3.5 transition group space-y-2 ${bgHoverRow}`}
                            >
                              <div className="flex items-start gap-4">
                                {/* Left Time Column */}
                                <div className="w-16 shrink-0 pt-0.5">
                                  <div className={`text-xs font-medium ${textSecondary}`}>{timeStr}</div>
                                  <div className={`text-[10px] truncate mt-0.5 ${textMuted}`}>
                                    {item.app_name || osText("Windows", "macOS", "Ubuntu")}
                                  </div>
                                </div>

                                {/* Center Dictated Text */}
                                <div className="flex-1 min-w-0 space-y-2">
                                  {editingHistoryId === item.id ? (
                                    <div className="space-y-2">
                                      <textarea
                                        value={editingHistoryText}
                                        onChange={(e) => setEditingHistoryText(e.target.value)}
                                        rows={3}
                                        className={`w-full rounded-xl border p-2.5 text-[13px] leading-relaxed focus:outline-none ${bgSubtle} ${textPrimary}`}
                                      />
                                      <div className="flex items-center justify-between gap-2 text-[11px]">
                                        <span className={textSecondary}>
                                          Les corrections de mots sont mémorisées dans ton dictionnaire.
                                        </span>
                                        <div className="flex items-center gap-1.5">
                                          <button
                                            onClick={() => {
                                              setEditingHistoryId(null);
                                              setEditingHistoryText("");
                                            }}
                                            className={`px-2.5 py-1 rounded-lg cursor-pointer ${btnSecondary}`}
                                          >
                                            Annuler
                                          </button>
                                          <button
                                            onClick={() => handleSaveHistoryEdit(item.id)}
                                            className={`px-3 py-1 rounded-lg font-semibold cursor-pointer ${btnPrimary}`}
                                          >
                                            Enregistrer & Copier
                                          </button>
                                        </div>
                                      </div>
                                    </div>
                                  ) : (
                                    <div className={`text-[13.5px] leading-relaxed select-text whitespace-pre-wrap ${textPrimary}`}>
                                      <KaonaHighlight text={item.polished_text} query={searchQuery} />
                                    </div>
                                  )}

                                  {showRaw && (
                                    <div className={`p-3 rounded-xl border text-xs space-y-1 ${bgSubtle}`}>
                                      <div className={`text-[10px] font-semibold uppercase tracking-wider ${textSecondary}`}>
                                        Transcription brute ({item.asr_latency_ms} ms) :
                                      </div>
                                      <div className={`font-mono select-text ${textPrimary}`}>
                                        {item.raw_text}
                                      </div>
                                      <div className={`text-[10px] pt-1 ${textMuted}`}>
                                        Moteur : {item.llm_provider} • Total : {item.total_latency_ms} ms
                                      </div>
                                    </div>
                                  )}

                                  {audioUrl && showRaw && (
                                    <div className="pt-1 flex items-center gap-2.5">
                                      <Volume2 className={`w-3.5 h-3.5 shrink-0 ${textSecondary}`} />
                                      <audio
                                        controls
                                        preload="none"
                                        src={audioUrl}
                                        className="h-7 w-full max-w-sm"
                                      />
                                      <span className={`text-[11px] font-mono ${textMuted}`}>
                                        {item.duration_sec}s
                                      </span>
                                    </div>
                                  )}
                                </div>

                                {/* Right Actions: Copy visible, secondary tools revealed on hover */}
                                <div className="flex items-center gap-1 shrink-0">
                                  <div className="flex items-center gap-1 opacity-0 group-hover:opacity-100 focus-within:opacity-100 transition-opacity">
                                    <button
                                      onClick={() => {
                                        const txt = item.polished_text || item.raw_text || "";
                                        setPaRawInput(txt);
                                        setActiveTab("prompt_architect");
                                        transformInPromptArchitect(txt);
                                      }}
                                      className={`px-2 py-1 rounded-lg text-[11px] flex items-center gap-1 cursor-pointer ${btnSecondary}`}
                                      title="Ouvrir dans Prompt Architect"
                                    >
                                      <Sparkles className="w-3 h-3 text-[#c4a8ff]" /> Architect
                                    </button>
                                    <button
                                      onClick={() => {
                                        if (editingHistoryId === item.id) {
                                          setEditingHistoryId(null);
                                          setEditingHistoryText("");
                                        } else {
                                          setEditingHistoryId(item.id);
                                          setEditingHistoryText(item.polished_text);
                                        }
                                      }}
                                      className={`px-2 py-1 rounded-lg text-[11px] cursor-pointer ${btnSecondary}`}
                                      title="Modifier le texte"
                                    >
                                      {editingHistoryId === item.id ? "Fermer" : "Éditer"}
                                    </button>
                                    <button
                                      onClick={() =>
                                        setShowRawMap((prev) => ({
                                          ...prev,
                                          [item.id]: !prev[item.id],
                                        }))
                                      }
                                      className={`px-2 py-1 rounded-lg text-[11px] cursor-pointer ${btnSecondary}`}
                                      title="Écouter l'audio et voir la transcription brute"
                                    >
                                      {showRaw ? "Masquer" : "Audio"}
                                    </button>
                                    <button
                                      onClick={() => handleRetry(item.id)}
                                      disabled={retryingId === item.id}
                                      className={`p-1.5 rounded-lg cursor-pointer disabled:opacity-50 ${btnSecondary}`}
                                      title="Relancer la transcription"
                                    >
                                      <RotateCcw
                                        className={`w-3.5 h-3.5 ${
                                          retryingId === item.id ? "animate-spin" : ""
                                        }`}
                                      />
                                    </button>
                                    <button
                                      onClick={(e) => handleDeleteHistory(item.id, e.currentTarget)}
                                      className={`p-1.5 rounded-lg hover:bg-[#c62828]/20 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                                      title="Supprimer"
                                    >
                                      <Trash2 className="w-3.5 h-3.5" />
                                    </button>
                                  </div>

                                  <button
                                    onClick={(e) => handleCopy(item, e.currentTarget)}
                                    className={`px-2.5 py-1 rounded-lg text-[11px] flex items-center gap-1 cursor-pointer ${btnSecondary}`}
                                  >
                                    {copiedId === item.id ? (
                                      <KaonaCheck className="w-3 h-3 text-[#68bdb0]" />
                                    ) : (
                                      <Copy className="w-3 h-3" />
                                    )}
                                    <KaonaSwapText text={copiedId === item.id ? t("home.copied") : t("home.copy")} />
                                  </button>
                                </div>
                              </div>
                            </div>
                          );
                        })}
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>
          )}

          {/* =========================================================
              TAB 1A: SALON VOCAL IA TEMPS RÉEL
             ========================================================= */}
          {activeTab === "voice_companion" && (
            <div className="max-w-6xl mx-auto space-y-5">
              {/* Header Card */}
              <div className={`p-4 border ${calloutLumen}`}>
                <div className="flex items-center justify-between gap-4 flex-wrap">
                  <div className="flex items-center gap-3">
                    <span className="w-9 h-9 rounded-2xl bg-[#68bdb0]/20 border border-[#68bdb0]/45 flex items-center justify-center text-[#9fd9cf] shrink-0">
                      <Volume2 className="w-4 h-4" />
                    </span>
                    <div>
                      <div className="flex items-center gap-2 flex-wrap">
                        <h2 className={`text-lg font-semibold tracking-tight ${textPrimary}`}>
                          {t("vc.title")}
                        </h2>
                        {vcClaudeCliInstalled && (
                          <span className="px-2 py-0.5 rounded-full text-[10px] font-semibold bg-emerald-500/20 border border-emerald-400/40 text-emerald-300">
                            Claude Max
                          </span>
                        )}
                      </div>
                      <p className={`text-xs ${textSecondary}`}>
                        {t("vc.subtitle")}
                      </p>
                    </div>
                  </div>

                  <div className="flex items-center gap-2 shrink-0 flex-wrap">
                    <button
                      type="button"
                      onClick={() => {
                        const next = !vcPrivacyMode;
                        setVcPrivacyMode(next);
                        if (next) {
                          setVcLiveDraftText("");
                          vcPendingTranscriptRef.current = "";
                        }
                      }}
                      className={`px-3.5 py-2 rounded-full text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition border ${
                        vcPrivacyMode
                          ? "bg-purple-500/25 border-purple-400/70 text-purple-200 shadow-[0_0_18px_rgba(168,85,247,0.3)]"
                          : btnSecondary
                      }`}
                      title="Active une session vocale 100 % éphémère : aucun historique stocké dans Kaona Flow, aucun fichier audio écrit sur le disque, aucune trace dans SQLite."
                    >
                      <Lock className="w-3.5 h-3.5" />
                      {vcPrivacyMode ? "Mode Privacy Zéro-Trace : ACTIF" : "Mode Privacy (Zéro Historique)"}
                    </button>

                    {vcPrivacyMode && (
                      <label
                        title="Si coché, aucune clé API cloud (Gemini / xAI) n'est sollicitée : le LLM tourne 100 % sur ton GPU en local (Qwen 3 14B) et la voix n'utilise aucune clé API."
                        className="px-3 py-1.5 rounded-full text-[11px] font-medium bg-purple-950/60 border border-purple-400/40 text-purple-200 flex items-center gap-1.5 cursor-pointer select-none"
                      >
                        <input
                          type="checkbox"
                          checked={vcZeroApiKey}
                          onChange={(e) => setVcZeroApiKey(e.target.checked)}
                          className="w-3.5 h-3.5 rounded cursor-pointer"
                        />
                        <span><InlineIcon icon={Lock} size={12} />Zéro Clé API (100 % Local GPU)</span>
                      </label>
                    )}

                    {vcPlayingId && (
                      <button
                        type="button"
                        onClick={stopVcAudio}
                        className="px-3.5 py-2 rounded-full text-xs font-semibold bg-amber-500/20 border border-amber-400/45 text-amber-200 hover:bg-amber-500/30 flex items-center gap-1.5 cursor-pointer transition"
                      >
                        <Square className="w-3.5 h-3.5" />
                        Couper la voix
                      </button>
                    )}
                    {vcMessages.length > 0 && (
                      <button
                        type="button"
                        onClick={async () => {
                          stopVcAudio();
                          await apiFetch("/api/voice-companion/clear", { method: "POST" });
                          setVcMessages([]);
                        }}
                        className={`px-3.5 py-2 rounded-full text-xs font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                      >
                        <Trash2 className="w-3.5 h-3.5" />
                        Nouvelle conversation
                      </button>
                    )}
                  </div>
                </div>

                {/* Brain & Voice Selectors (Custom Persistent Popovers — Usable Live During Calls!) */}
                <div className="grid grid-cols-12 gap-3 pt-1">
                  {/* Brain Selector */}
                  <div className={`col-span-5 p-3.5 rounded-2xl border space-y-2 relative ${bgCard}`}>
                    <div className="flex items-center justify-between">
                      <span className={`text-xs font-semibold ${textPrimary}`}>
                        <InlineIcon icon={Brain} />Cerveau Frontier (LLM)
                      </span>
                      <span className="text-[10px] font-mono text-[#9fd9cf]">
                        {vcSelectedBrain.startsWith("claude_max") ? "OAuth Claude Max" : vcSelectedBrain}
                      </span>
                    </div>
                    {(() => {
                      const brainList =
                        vcBrains.length > 0
                          ? vcBrains
                          : [
                              {
                                id: "gemini_argon",
                                name: "Gemini 4 Argon (WebSocket PCM + Thinking Analytique)",
                              },
                              {
                                id: "grok_unhinged",
                                name: "xAI Grok Mode « Unhinged / Cash » (Sans Filtre Corporate)",
                              },
                              {
                                id: "gemini_flash",
                                name: "Gemini Live Flash (WebSocket PCM ~500 ms • 0 €)",
                              },
                              {
                                id: "claude_max_opus",
                                name: "Claude Opus (Abonnement Claude Max • 0 € API)",
                              },
                              {
                                id: "claude_max_sonnet",
                                name: "Claude Sonnet (Abonnement Claude Max • Rapide)",
                              },
                              {
                                id: "ollama_qwen3_14b",
                                name: "Qwen 3.5 9B Local Unhinged (GPU Local)",
                              },
                            ];
                      const activeBrainObj =
                        brainList.find((b: any) => b.id === vcSelectedBrain) || brainList[0];
                      return (
                        <div className="relative">
                          <button
                            type="button"
                            onClick={() => {
                              setVcBrainMenuOpen((prev) => !prev);
                              setVcVoiceMenuOpen(false);
                            }}
                            className={`w-full px-3 py-2 rounded-xl text-xs font-medium flex items-center justify-between gap-2 text-left cursor-pointer transition ${inputStyle}`}
                          >
                            <span className="truncate">{activeBrainObj?.name || vcSelectedBrain}</span>
                            <ChevronDown
                              className={`w-4 h-4 shrink-0 transition-transform ${
                                vcBrainMenuOpen ? "rotate-180" : ""
                              }`}
                            />
                          </button>

                          {vcBrainMenuOpen && (
                            <div className="absolute left-0 right-0 top-[calc(100%+6px)] z-50 rounded-2xl bg-[#14151a] border border-white/20 shadow-[0_18px_48px_rgba(0,0,0,0.75)] p-1.5 max-h-72 overflow-y-auto space-y-1">
                              {brainList.map((b: any) => {
                                const isSel = b.id === vcSelectedBrain;
                                return (
                                  <button
                                    key={b.id}
                                    type="button"
                                    onClick={() => {
                                      vcSelectedBrainRef.current = b.id;
                                      setVcSelectedBrain(b.id);
                                      setVcBrainMenuOpen(false);
                                    }}
                                    className={`w-full px-3 py-2 rounded-xl text-left text-xs transition flex flex-col gap-0.5 cursor-pointer ${
                                      isSel
                                        ? "bg-[#68bdb0]/20 border border-[#68bdb0]/45 text-white font-semibold"
                                        : "hover:bg-white/[0.07] text-white/90 border border-transparent"
                                    }`}
                                  >
                                    <span className="truncate">{b.name}</span>
                                    {b.description && (
                                      <span className="text-[10.5px] text-white/55 font-normal line-clamp-1">
                                        {b.description}
                                      </span>
                                    )}
                                  </button>
                                );
                              })}
                            </div>
                          )}
                        </div>
                      );
                    })()}
                  </div>

                  {/* Voice Selector (Persistent Custom Menu — Works Live Mid-Call Without Closing!) */}
                  <div className={`col-span-5 p-3.5 rounded-2xl border space-y-2 relative ${bgCard}`}>
                    <div className="flex items-center justify-between gap-2">
                      <span className={`text-xs font-semibold ${textPrimary}`}>
                        <InlineIcon icon={Speech} />Voix Générative (Changeable en plein appel)
                      </span>
                      <button
                        type="button"
                        onClick={async () => {
                          try {
                            const res = await apiFetch<any>("/api/voice-companion/tts", {
                              method: "POST",
                              body: JSON.stringify({
                                text: "Bonjour ! Voici ma nouvelle voix, claire, fluide et directe dès le premier mot.",
                                voice_id: vcSelectedVoiceRef.current,
                                speech_rate: vcSpeechRateRef.current,
                              }),
                            });
                            if (res?.audio_mp3_base64) {
                              playVcAudioBase64(
                                "preview_voice",
                                res.audio_mp3_base64,
                                res.audio_mime,
                                undefined,
                                true
                              );
                            }
                          } catch {}
                        }}
                        className="text-[10.5px] text-[#9fd9cf] hover:underline cursor-pointer shrink-0"
                      >
                        <InlineIcon icon={Volume2} size={12} />Tester cette voix
                      </button>
                    </div>

                    {(() => {
                      const fallbackVoices = [
                        // 1. VOIX FÉMININES (Fola par défaut en n°1)
                        {
                          id: "gemini:Fola",
                          name: "Fola (Par Défaut • Officielle Antigravity) — Claire, Douce & Spontanée (~350 ms)",
                          gender: "Féminin",
                          description: "Voix féminine par défaut du Salon Vocal (« Clear and friendly » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Tari",
                          name: "Tari (Officielle Antigravity) — Fluide, Naturelle & Complice (Smooth & Natural)",
                          gender: "Féminin",
                          description: "Voix féminine officielle d'Antigravity Start Voice Mode (« Smooth and natural » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Cleo",
                          name: "Cleo (Officielle Antigravity) — Chaleureuse, Engageante & Vivante (Warm & Engaging)",
                          gender: "Féminin",
                          description: "Voix féminine officielle d'Antigravity Start Voice Mode (« Warm and engaging » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Lora",
                          name: "Lora (Officielle Antigravity) — Lumineuse, Fluide & Expressive (Bright & Expressive)",
                          gender: "Féminin",
                          description: "Voix féminine officielle d'Antigravity Start Voice Mode (« Bright and expressive » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Aoede",
                          name: "Aoede — Féminine Dynamique, Douce & Vive",
                          gender: "Féminin",
                        },
                        {
                          id: "gemini:Zephyr",
                          name: "Zephyr (Gemini Live) — Féminine Claire, Lumineuse & Spontanée",
                          gender: "Féminin",
                          description: "Attaque vocale très franche, claire et naturelle dès le premier mot.",
                        },
                        {
                          id: "gemini:Kore",
                          name: "Kore — Féminine Posée, Chaleureuse & Analytique",
                          gender: "Féminin",
                        },
                        {
                          id: "gemini:Autonoe",
                          name: "Autonoe — Féminine Franche, Cristalline & Articulée",
                          gender: "Féminin",
                          description: "Timbre féminin limpide, vif et précis.",
                        },
                        // 2. VOIX MASCULINES (En 2e option)
                        {
                          id: "gemini:Arlo",
                          name: "Arlo (Officielle Antigravity) — Masculin Assuré, Clair & Direct (Confident & Clear)",
                          gender: "Masculin",
                          description: "Voix masculine officielle d'Antigravity Start Voice Mode (« Confident and clear » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Finn",
                          name: "Finn (Officielle Antigravity) — Masculin Chaleureux, Accessible & Naturel",
                          gender: "Masculin",
                          description: "Voix masculine officielle d'Antigravity Start Voice Mode (« Warm and approachable » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Gero",
                          name: "Gero (Officielle Antigravity) — Masculin Posé, Franc & Structuré (Calm & Grounded)",
                          gender: "Masculin",
                          description: "Voix masculine officielle d'Antigravity Start Voice Mode (« Calm and grounded » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Neno",
                          name: "Neno (Officielle Antigravity) — Masculin Profond, Posé & Velouté (Deep & Velvety)",
                          gender: "Masculin",
                          description: "Voix masculine grave officielle d'Antigravity Start Voice Mode (« Deep and velvety » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Olin",
                          name: "Olin (Officielle Antigravity) — Masculin Vif, Léger & Précis (Light & Precise)",
                          gender: "Masculin",
                          description: "Voix masculine vive officielle d'Antigravity Start Voice Mode (« Light and precise » • Gemini 3.8 Live & Argon WebSocket 24 kHz).",
                        },
                        {
                          id: "gemini:Puck",
                          name: "Puck — Masculin Vif, Naturel & Spontané",
                          gender: "Masculin",
                        },
                        {
                          id: "gemini:Charon",
                          name: "Charon — Masculin Posé, Grave & Analytique",
                          gender: "Masculin",
                        },
                        {
                          id: "gemini:Fenrir",
                          name: "Fenrir — Masculin Énergique, Direct & Franc",
                          gender: "Masculin",
                        },
                      ];
                      const rawVoices = vcVoices.length > 0 ? vcVoices : fallbackVoices;
                      const femaleVoices = rawVoices.filter((v: any) => v.gender !== "Masculin");
                      const maleVoices = rawVoices.filter((v: any) => v.gender === "Masculin");
                      const allVoices = [...femaleVoices, ...maleVoices];
                      const activeVoiceObj =
                        allVoices.find((v: any) => v.id === vcSelectedVoice) || allVoices[0];
                      const filteredVoices =
                        vcVoiceFilterGender === "female"
                          ? femaleVoices
                          : vcVoiceFilterGender === "male"
                          ? maleVoices
                          : allVoices;

                      return (
                        <div className="relative">
                          <button
                            type="button"
                            onClick={() => {
                              setVcVoiceMenuOpen((prev) => !prev);
                              setVcBrainMenuOpen(false);
                            }}
                            className={`w-full px-3 py-2 rounded-xl text-xs font-medium flex items-center justify-between gap-2 text-left cursor-pointer transition ${inputStyle}`}
                          >
                            <span className="truncate">{activeVoiceObj?.name || vcSelectedVoice}</span>
                            <ChevronDown
                              className={`w-4 h-4 shrink-0 transition-transform ${
                                vcVoiceMenuOpen ? "rotate-180" : ""
                              }`}
                            />
                          </button>

                          {vcVoiceMenuOpen && (
                            <div className="absolute left-0 right-0 top-[calc(100%+6px)] z-50 rounded-2xl bg-[#14151a] border border-white/20 shadow-[0_20px_55px_rgba(0,0,0,0.85)] p-2 max-h-96 overflow-y-auto space-y-1.5">
                              {/* Filter bar inside dropdown: 1. Féminines, 2. Masculines, 3. Toutes */}
                              <div className="flex items-center justify-between gap-1.5 pb-1.5 mb-1 border-b border-white/10 sticky top-0 bg-[#14151a] z-10">
                                <div className="flex items-center gap-1 flex-wrap">
                                  <button
                                    type="button"
                                    onClick={() => setVcVoiceFilterGender("female")}
                                    className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold cursor-pointer transition ${
                                      vcVoiceFilterGender === "female"
                                        ? "bg-white/15 text-white border border-white/25"
                                        : "text-white/60 hover:text-white"
                                    }`}
                                  >
                                    Féminines ({femaleVoices.length})
                                  </button>
                                  <button
                                    type="button"
                                    onClick={() => setVcVoiceFilterGender("male")}
                                    className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold cursor-pointer transition ${
                                      vcVoiceFilterGender === "male"
                                        ? "bg-white/15 text-white border border-white/25"
                                        : "text-white/60 hover:text-white"
                                    }`}
                                  >
                                    Masculines ({maleVoices.length})
                                  </button>
                                  <button
                                    type="button"
                                    onClick={() => setVcVoiceFilterGender("all")}
                                    className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold cursor-pointer transition ${
                                      vcVoiceFilterGender === "all"
                                        ? "bg-white/15 text-white border border-white/25"
                                        : "text-white/60 hover:text-white"
                                    }`}
                                  >
                                    Toutes ({allVoices.length})
                                  </button>
                                </div>
                                <button
                                  type="button"
                                  onClick={() => setVcVoiceMenuOpen(false)}
                                  className="px-2 py-1 rounded-lg text-[10.5px] text-white/60 hover:text-white hover:bg-white/10 cursor-pointer"
                                >
                                  Fermer ✕
                                </button>
                              </div>

                              {filteredVoices.map((v: any) => {
                                const isSel = v.id === vcSelectedVoice;
                                return (
                                  <div
                                    key={v.id}
                                    className={`w-full px-2.5 py-2 rounded-xl text-left text-xs transition flex items-center justify-between gap-2 ${
                                      isSel
                                        ? "bg-[#68bdb0]/20 border border-[#68bdb0]/45 text-white"
                                        : "hover:bg-white/[0.07] text-white/90 border border-transparent"
                                    }`}
                                  >
                                    <button
                                      type="button"
                                      onClick={() => {
                                        vcSelectedVoiceRef.current = v.id;
                                        setVcSelectedVoice(v.id);
                                        setVcVoiceMenuOpen(false);
                                      }}
                                      className="flex-1 min-w-0 text-left flex flex-col gap-0.5 cursor-pointer"
                                    >
                                      <span className="font-medium truncate">{v.name}</span>
                                      {v.description && (
                                        <span className="text-[10.5px] text-white/55 line-clamp-1">
                                          {v.description}
                                        </span>
                                      )}
                                    </button>
                                    <button
                                      type="button"
                                      title="Écouter un aperçu de cette voix"
                                      onClick={async (e) => {
                                        e.stopPropagation();
                                        vcSelectedVoiceRef.current = v.id;
                                        setVcSelectedVoice(v.id);
                                        try {
                                          const res = await apiFetch<any>("/api/voice-companion/tts", {
                                            method: "POST",
                                            body: JSON.stringify({
                                              text: "Bonjour ! Voici un aperçu en direct de ma voix dans le salon vocal.",
                                              voice_id: v.id,
                                              speech_rate: vcSpeechRateRef.current,
                                            }),
                                          });
                                          if (res?.audio_mp3_base64) {
                                            playVcAudioBase64(
                                              "preview_voice",
                                              res.audio_mp3_base64,
                                              res.audio_mime,
                                              undefined,
                                              true
                                            );
                                          }
                                        } catch {}
                                      }}
                                      className="px-2 py-1 rounded-lg text-[10.5px] font-medium bg-white/10 hover:bg-white/20 text-[#9fd9cf] shrink-0 cursor-pointer"
                                    >
                                      <InlineIcon icon={Volume2} size={12} />Écouter
                                    </button>
                                  </div>
                                );
                              })}
                            </div>
                          )}
                        </div>
                      );
                    })()}
                  </div>

                  <div className={`col-span-2 p-3.5 rounded-2xl border space-y-2 ${bgCard}`}>
                    <span className={`text-xs font-semibold block ${textPrimary}`}>Cadence (/voice speed)</span>
                    <KaonaSelect
                      value={vcSpeechRate}
                      onChange={(e) => setVcSpeechRate(e.target.value)}
                      className={`w-full px-2.5 py-2 rounded-xl text-xs font-medium outline-none cursor-pointer ${inputStyle}`}
                    >
                      <option value="-10%" className="bg-[#18191e] text-white">
                        Posée (0.9x)
                      </option>
                      <option value="+0%" className="bg-[#18191e] text-white">
                        Normale (1.0x)
                      </option>
                      <option value="+6%" className="bg-[#18191e] text-white">
                        Naturelle (1.06x)
                      </option>
                      <option value="+14%" className="bg-[#18191e] text-white">
                        Vive Antigravity (1.14x)
                      </option>
                      <option value="+22%" className="bg-[#18191e] text-white">
                        Rapide Live (1.22x)
                      </option>
                      <option value="+25%" className="bg-[#18191e] text-white">
                        Ta Vitesse Antigravity (1.25x)
                      </option>
                      <option value="+35%" className="bg-[#18191e] text-white">
                        Turbo (1.35x)
                      </option>
                    </KaonaSelect>
                  </div>
                </div>

                {/* Antigravity Official 9 Voices + Gemini 4 Argon WebSocket Quick Bar */}
                <div className="p-3.5 rounded-2xl border border-[#68bdb0]/35 bg-[#68bdb0]/[0.07] space-y-2.5">
                  <div className="flex items-center justify-between gap-3 flex-wrap">
                    <div className="flex items-center gap-2 flex-wrap">
                      <span className="px-2.5 py-0.5 rounded-full text-[10px] font-bold uppercase tracking-wider bg-[#68bdb0]/25 text-[#9fd9cf] border border-[#68bdb0]/45">
                        9 Voix Officielles Antigravity 2.0 • WebSocket 24 kHz
                      </span>
                      <span className={`text-xs ${textSecondary}`}>
                        Compatibles en WebSocket direct avec <strong>Gemini 4 Argon (Extended Thinking)</strong> et <strong>Antigravity Live (~350 ms)</strong> :
                      </span>
                    </div>
                    <div className="flex items-center gap-1.5">
                      <button
                        type="button"
                        onClick={() => {
                          vcSelectedBrainRef.current = "gemini_argon";
                          setVcSelectedBrain("gemini_argon");
                        }}
                        className={`px-2.5 py-1 rounded-lg text-[10.5px] font-semibold cursor-pointer transition ${
                          vcSelectedBrain === "gemini_argon"
                            ? "bg-amber-400/25 border border-amber-300/60 text-amber-200"
                            : "bg-white/[0.06] hover:bg-white/[0.12] text-white/75 border border-white/10"
                        }`}
                      >
                        <InlineIcon icon={Brain} size={12} />Cerveau : Gemini 4 Argon (WS)
                      </button>
                      <button
                        type="button"
                        onClick={() => {
                          vcSelectedBrainRef.current = "antigravity_live";
                          setVcSelectedBrain("antigravity_live");
                        }}
                        className={`px-2.5 py-1 rounded-lg text-[10.5px] font-semibold cursor-pointer transition ${
                          vcSelectedBrain === "antigravity_live"
                            ? "bg-[#68bdb0]/30 border border-[#68bdb0]/60 text-[#9fd9cf]"
                            : "bg-white/[0.06] hover:bg-white/[0.12] text-white/75 border border-white/10"
                        }`}
                      >
                        Cerveau : Antigravity Live (~350 ms)
                      </button>
                    </div>
                  </div>
                  <div className="flex items-center gap-1.5 flex-wrap">
                    {[
                      { voice: "gemini:Fola", label: "Fola (Par Défaut • Clear & Friendly)" },
                      { voice: "gemini:Tari", label: "Tari (Smooth & Natural)" },
                      { voice: "gemini:Cleo", label: "Cleo (Warm & Engaging)" },
                      { voice: "gemini:Lora", label: "Lora (Bright & Expressive)" },
                      { voice: "gemini:Iapetus", label: "Iapetus (Baryton 128 Hz • Assuré & Clair)" },
                      { voice: "gemini:Algieba", label: "Algieba (Baryton-Basse 110 Hz • Profond)" },
                      { voice: "gemini:Enceladus", label: "Enceladus (Baryton 132 Hz • Chaleureux)" },
                      { voice: "gemini:Sadaltager", label: "Sadaltager (Baryton 143 Hz • Structuré)" },
                      { voice: "gemini:Sadachbia", label: "Sadachbia (Baryton 143 Hz • Vif)" },
                    ].map((preset) => {
                      const active = vcSelectedVoice === preset.voice;
                      return (
                        <button
                          key={preset.voice}
                          type="button"
                          onClick={() => {
                            if (
                              vcSelectedBrainRef.current !== "gemini_argon" &&
                              vcSelectedBrainRef.current !== "antigravity_live"
                            ) {
                              vcSelectedBrainRef.current = "gemini_argon";
                              setVcSelectedBrain("gemini_argon");
                            }
                            vcSelectedVoiceRef.current = preset.voice;
                            setVcSelectedVoice(preset.voice);
                            setVcCallSilenceMs(360);
                          }}
                          className={`px-2.5 py-1.5 rounded-xl text-[11px] font-semibold cursor-pointer transition ${
                            active
                              ? "bg-[#68bdb0] text-[#0c0d10] shadow-[0_4px_14px_rgba(104,189,176,0.35)]"
                              : "bg-white/[0.06] hover:bg-white/[0.12] text-white/85 border border-white/10"
                          }`}
                        >
                          {preset.label}
                        </button>
                      );
                    })}
                  </div>
                </div>

                {/* Live Voice Persona / Role Selector (changeable mid-call) */}
                <div className={`p-3 rounded-2xl border flex items-center justify-between gap-3 flex-wrap ${bgSubtle}`}>
                  <div className="flex items-center gap-2">
                    <span className={`text-[11px] font-bold uppercase tracking-wider ${textSecondary}`}>
                      <InlineIcon icon={Drama} size={12} />Rôle / Posture Vocale en Direct :
                    </span>
                  </div>
                  <div className="flex items-center gap-1.5 flex-wrap">
                    {[
                      { id: "natural", label: "Complice Naturelle", icon: MessageSquare },
                      { id: "devil_advocate", label: "Avocat du Diable (Crash-Test)", icon: Swords },
                      { id: "architect_code", label: "Architecte Senior & Code", icon: Building2 },
                      { id: "english_coach", label: "Coach Anglais Oral", icon: Languages },
                      { id: "pitch_investor", label: "Simulation Pitch / Client", icon: Target },
                    ].map((p) => {
                      const active = vcSelectedPersona === p.id;
                      return (
                        <button
                          key={p.id}
                          type="button"
                          onClick={() => {
                            setVcSelectedPersona(p.id);
                            vcSelectedPersonaRef.current = p.id;
                          }}
                          className={`px-2.5 py-1.5 rounded-xl text-[11px] font-semibold transition-all cursor-pointer flex items-center gap-1.5 ${
                            active
                              ? "bg-[#9fd9cf]/20 text-[#9fd9cf] border border-[#9fd9cf]/50 shadow-sm"
                              : "bg-white/5 text-white/65 border border-white/10 hover:text-white hover:bg-white/10"
                          }`}
                        >
                          <span><InlineIcon icon={p.icon} size={12} />{p.label}</span>
                        </button>
                      );
                    })}
                  </div>
                </div>

                {/* =========================================================
                    MODE TABLE RONDE — DÉBAT CONTRADICTOIRE À 2 VOIX (Gemini 4 Argon + Claude Opus)
                   ========================================================= */}
                <div
                  className={`p-4 rounded-2xl border transition-all space-y-3.5 ${
                    vcRoundtableMode
                      ? "bg-gradient-to-r from-[#1a2826]/90 via-[#1f1e2e]/90 to-[#271d30]/90 border-[#9fd9cf]/50 shadow-[0_8px_30px_rgba(159,217,207,0.12)]"
                      : bgSubtle
                  }`}
                >
                  <div className="flex items-center justify-between gap-3 flex-wrap">
                    <div className="flex items-center gap-3">
                      <button
                        type="button"
                        onClick={() => {
                          const next = !vcRoundtableMode;
                          setVcRoundtableMode(next);
                          vcRoundtableModeRef.current = next;
                        }}
                        className={`px-3.5 py-2 rounded-xl text-xs font-semibold flex items-center gap-2 transition-all cursor-pointer border ${
                          vcRoundtableMode
                            ? "bg-[#9fd9cf] text-[#0c0d10] border-[#9fd9cf] shadow-md"
                            : "bg-white/8 text-white/85 border-white/15 hover:bg-white/15"
                        }`}
                      >
                        <span><InlineIcon icon={Shuffle} />Mode Table Ronde : Débat Contradictoire à 2 Voix</span>
                        <span
                          className={`px-2 py-0.5 rounded-full text-[10px] font-bold ${
                            vcRoundtableMode ? "bg-black/20 text-[#0c0d10]" : "bg-[#9fd9cf]/20 text-[#9fd9cf]"
                          }`}
                        >
                          {vcRoundtableMode ? "ACTIF (2 Voix)" : "Activer"}
                        </span>
                      </button>
                      <span className={`text-xs ${textSecondary}`}>
                        Sollicite simultanément <strong className="text-[#9fd9cf]">Gemini 4 Argon</strong> et{" "}
                        <strong className="text-[#efefc9]">Claude Opus</strong> avec{" "}
                        <strong className="text-white">deux voix distinctes (féminines ou masculines)</strong> qui se répondent à voix haute.
                      </span>
                    </div>

                    {vcRoundtableMode && (
                      <div className="flex items-center gap-2">
                        <button
                          type="button"
                          onClick={() => {
                            const tmpBrain = vcRoundtableBrainA;
                            const tmpVoice = vcRoundtableVoiceA;
                            setVcRoundtableBrainA(vcRoundtableBrainB);
                            vcRoundtableBrainARef.current = vcRoundtableBrainB;
                            setVcRoundtableVoiceA(vcRoundtableVoiceB);
                            vcRoundtableVoiceARef.current = vcRoundtableVoiceB;
                            setVcRoundtableBrainB(tmpBrain);
                            vcRoundtableBrainBRef.current = tmpBrain;
                            setVcRoundtableVoiceB(tmpVoice);
                            vcRoundtableVoiceBRef.current = tmpVoice;
                          }}
                          className="px-2.5 py-1.5 rounded-xl text-[11px] font-semibold bg-white/10 hover:bg-white/15 text-white border border-white/15 cursor-pointer transition"
                          title="Inverser l'ordre de prise de parole entre l'Intervenant A et l'Intervenant B"
                        >
                          Inverser A ⇄ B
                        </button>
                        <button
                          type="button"
                          onClick={() => setActiveTab("voice_clone")}
                          className="px-2.5 py-1.5 rounded-xl text-[11px] font-semibold bg-[#9fd9cf]/15 hover:bg-[#9fd9cf]/25 text-[#9fd9cf] border border-[#9fd9cf]/35 cursor-pointer transition"
                        >
                          <InlineIcon icon={Dna} size={12} />Cloner une voix GPU
                        </button>
                      </div>
                    )}
                  </div>

                  {vcRoundtableMode && (
                    <div className="space-y-3 pt-1">
                      {/* Style de débat contradictoire */}
                      <div className="flex items-center gap-2 flex-wrap">
                        <span className={`text-[11px] font-semibold ${textSecondary}`}>Dynamique du débat :</span>
                        {[
                          {
                            id: "clash_constructif",
                            label: "Thèse vs Antithèse (Débat Contradictoire)",
                          },
                          {
                            id: "architect_redteam",
                            label: "Vision Produit (A) vs Crash-Test Red-Team (B)",
                          },
                          {
                            id: "brainstorm_duet",
                            label: "Ping-Pong Créatif & Surenchère d'Idées",
                          },
                        ].map((st) => (
                          <button
                            key={st.id}
                            type="button"
                            onClick={() => {
                              setVcRoundtableStyle(st.id);
                              vcRoundtableStyleRef.current = st.id;
                            }}
                            className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold cursor-pointer border transition ${
                              vcRoundtableStyle === st.id
                                ? "bg-[#efefc9]/20 text-[#efefc9] border-[#efefc9]/50"
                                : "bg-white/5 text-white/65 border-white/10 hover:text-white"
                            }`}
                          >
                            {st.label}
                          </button>
                        ))}
                      </div>

                      {/* 2-Column Panelists Configuration (Intervenant A vs Intervenant B — Féminines en 1re option, Masculines en 2e option) */}
                      {(() => {
                        const rtAllVoices =
                          vcVoices.length > 0
                            ? vcVoices
                            : [
                                { id: "gemini:Fola", name: "Fola (Par Défaut) — Féminine Claire, Douce & Spontanée", gender: "Féminin" },
                                { id: "gemini:Tari", name: "Tari — Féminine Fluide, Naturelle & Complice", gender: "Féminin" },
                                { id: "gemini:Cleo", name: "Cleo — Féminine Chaleureuse & Engageante", gender: "Féminin" },
                                { id: "gemini:Lora", name: "Lora — Féminine Lumineuse & Expressive", gender: "Féminin" },
                                { id: "gemini:Aoede", name: "Aoede — Féminine Dynamique & Vive", gender: "Féminin" },
                                { id: "gemini:Zephyr", name: "Zephyr — Féminine Claire & Spontanée", gender: "Féminin" },
                                { id: "gemini:Kore", name: "Kore — Féminine Posée & Chaleureuse", gender: "Féminin" },
                                { id: "gemini:Autonoe", name: "Autonoe — Féminine Franche & Articulée", gender: "Féminin" },
                                { id: "gemini:Iapetus", name: "Iapetus (Baryton 128 Hz) — Masculin Assuré, Clair & Direct", gender: "Masculin" },
                                { id: "gemini:Algieba", name: "Algieba (Baryton-Basse 110 Hz) — Masculin Profond, Grave & Posé", gender: "Masculin" },
                                { id: "gemini:Enceladus", name: "Enceladus (Baryton 132 Hz) — Masculin Chaleureux & Posé", gender: "Masculin" },
                                { id: "gemini:Sadaltager", name: "Sadaltager (Baryton 143 Hz) — Masculin Structuré & Franc", gender: "Masculin" },
                                { id: "gemini:Sadachbia", name: "Sadachbia (Baryton 143 Hz) — Masculin Vif & Spontané", gender: "Masculin" },
                                { id: "gemini:Charon", name: "Charon (Baryton 150 Hz) — Masculin Calme & Architecte", gender: "Masculin" },
                                { id: "gemini:Algenib", name: "Algenib (Baryton 151 Hz) — Masculin Énergique & Direct", gender: "Masculin" },
                                { id: "fr-FR-RemyMultilingualNeural", name: "FR · Rémy Multilingual HD — Masculin Francophone FR/EN", gender: "Masculin" },
                              ];
                        const rtFemaleVoices = rtAllVoices.filter((v: any) => v.gender !== "Masculin");
                        const rtMaleVoices = rtAllVoices.filter((v: any) => v.gender === "Masculin");

                        return (
                          <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
                            {/* INTERVENANT A */}
                            <div className="p-3.5 rounded-2xl bg-black/30 border border-[#9fd9cf]/35 space-y-2.5">
                              <div className="flex items-center justify-between">
                                <span className="text-xs font-bold text-[#9fd9cf] flex items-center gap-1.5">
                                  <User className="w-3.5 h-3.5 shrink-0" />
                                  Intervenant A (Prend la parole en 1er)
                                </span>
                                <button
                                  type="button"
                                  onClick={async () => {
                                    const res = await apiFetch<any>("/api/voice-companion/tts", {
                                      method: "POST",
                                      body: JSON.stringify({
                                        text: "Bonjour, je suis le premier intervenant de la table ronde.",
                                        voice_id: vcRoundtableVoiceARef.current,
                                        speech_rate: vcSpeechRateRef.current,
                                      }),
                                    });
                                    if (res?.audio_mp3_base64) {
                                      playVcAudioBase64("rt_preview_a", res.audio_mp3_base64, res.audio_mime, undefined, true);
                                    }
                                  }}
                                  className="px-2 py-0.5 rounded-lg text-[10.5px] font-semibold bg-[#9fd9cf]/20 hover:bg-[#9fd9cf]/30 text-[#9fd9cf] cursor-pointer"
                                >
                                  <InlineIcon icon={Volume2} size={12} />Tester Voix A
                                </button>
                              </div>
                              <div className="space-y-1.5">
                                <label className={`text-[10.5px] block ${textSecondary}`}>Cerveau IA (Intervenant A) :</label>
                                <KaonaSelect
                                  value={vcRoundtableBrainA}
                                  onChange={(e) => {
                                    setVcRoundtableBrainA(e.target.value);
                                    vcRoundtableBrainARef.current = e.target.value;
                                  }}
                                  className={`w-full px-2.5 py-1.5 rounded-xl text-xs font-medium outline-none cursor-pointer ${inputStyle}`}
                                >
                                  {(vcBrains.length > 0
                                    ? vcBrains
                                    : [
                                        { id: "gemini_argon", name: "Gemini 4 Argon (Thinking Analytique)" },
                                        { id: "claude_max_opus", name: "Claude Opus (Abonnement Max)" },
                                        { id: "grok_unhinged", name: "xAI Grok Mode Unhinged / Cash" },
                                        { id: "gemini_flash", name: "Gemini Live Flash" },
                                        { id: "ollama_qwen3_14b", name: "Qwen 3.5 9B Local (GPU)" },
                                      ]
                                  ).map((b: any) => (
                                    <option key={b.id} value={b.id} className="bg-[#18191e] text-white">
                                      {b.name}
                                    </option>
                                  ))}
                                </KaonaSelect>
                              </div>
                              <div className="space-y-1.5">
                                <label className={`text-[10.5px] block ${textSecondary}`}>
                                  Voix Intervenant A (Féminines puis Masculines) :
                                </label>
                                <KaonaSelect
                                  value={vcRoundtableVoiceA}
                                  onChange={(e) => {
                                    setVcRoundtableVoiceA(e.target.value);
                                    vcRoundtableVoiceARef.current = e.target.value;
                                  }}
                                  className={`w-full px-2.5 py-1.5 rounded-xl text-xs font-medium outline-none cursor-pointer ${inputStyle}`}
                                >
                                  <optgroup label="Voix Féminines (1re option)" className="bg-[#18191e] text-[#9fd9cf]">
                                    {rtFemaleVoices.map((v: any) => (
                                      <option key={v.id} value={v.id} className="bg-[#18191e] text-white">
                                        {v.name}
                                      </option>
                                    ))}
                                  </optgroup>
                                  <optgroup label="Voix Masculines (2e option)" className="bg-[#18191e] text-[#efefc9]">
                                    {rtMaleVoices.map((v: any) => (
                                      <option key={v.id} value={v.id} className="bg-[#18191e] text-white">
                                        {v.name}
                                      </option>
                                    ))}
                                  </optgroup>
                                </KaonaSelect>
                              </div>
                            </div>

                            {/* INTERVENANT B */}
                            <div className="p-3.5 rounded-2xl bg-black/30 border border-[#efefc9]/35 space-y-2.5">
                              <div className="flex items-center justify-between">
                                <span className="text-xs font-bold text-[#efefc9] flex items-center gap-1.5">
                                  <User className="w-3.5 h-3.5 shrink-0" />
                                  Intervenant B (Contradiction & Réplique)
                                </span>
                                <button
                                  type="button"
                                  onClick={async () => {
                                    const res = await apiFetch<any>("/api/voice-companion/tts", {
                                      method: "POST",
                                      body: JSON.stringify({
                                        text: "Et moi je suis le deuxième intervenant, prêt à challenger chaque argument.",
                                        voice_id: vcRoundtableVoiceBRef.current,
                                        speech_rate: vcSpeechRateRef.current,
                                      }),
                                    });
                                    if (res?.audio_mp3_base64) {
                                      playVcAudioBase64("rt_preview_b", res.audio_mp3_base64, res.audio_mime, undefined, true);
                                    }
                                  }}
                                  className="px-2 py-0.5 rounded-lg text-[10.5px] font-semibold bg-[#efefc9]/20 hover:bg-[#efefc9]/30 text-[#efefc9] cursor-pointer"
                                >
                                  <InlineIcon icon={Volume2} size={12} />Tester Voix B
                                </button>
                              </div>
                              <div className="space-y-1.5">
                                <label className={`text-[10.5px] block ${textSecondary}`}>Cerveau IA (Intervenant B) :</label>
                                <KaonaSelect
                                  value={vcRoundtableBrainB}
                                  onChange={(e) => {
                                    setVcRoundtableBrainB(e.target.value);
                                    vcRoundtableBrainBRef.current = e.target.value;
                                  }}
                                  className={`w-full px-2.5 py-1.5 rounded-xl text-xs font-medium outline-none cursor-pointer ${inputStyle}`}
                                >
                                  {(vcBrains.length > 0
                                    ? vcBrains
                                    : [
                                        { id: "claude_max_opus", name: "Claude Opus (Abonnement Max)" },
                                        { id: "gemini_argon", name: "Gemini 4 Argon (Thinking Analytique)" },
                                        { id: "grok_unhinged", name: "xAI Grok Mode Unhinged / Cash" },
                                        { id: "claude_max_sonnet", name: "Claude Sonnet (Abonnement Max)" },
                                        { id: "ollama_qwen3_14b", name: "Qwen 3.5 9B Local (GPU)" },
                                      ]
                                  ).map((b: any) => (
                                    <option key={b.id} value={b.id} className="bg-[#18191e] text-white">
                                      {b.name}
                                    </option>
                                  ))}
                                </KaonaSelect>
                              </div>
                              <div className="space-y-1.5">
                                <label className={`text-[10.5px] block ${textSecondary}`}>
                                  Voix Intervenant B (Féminines puis Masculines — distincte de A) :
                                </label>
                                <KaonaSelect
                                  value={vcRoundtableVoiceB}
                                  onChange={(e) => {
                                    setVcRoundtableVoiceB(e.target.value);
                                    vcRoundtableVoiceBRef.current = e.target.value;
                                  }}
                                  className={`w-full px-2.5 py-1.5 rounded-xl text-xs font-medium outline-none cursor-pointer ${inputStyle}`}
                                >
                                  <optgroup label="Voix Féminines (1re option)" className="bg-[#18191e] text-[#9fd9cf]">
                                    {rtFemaleVoices.map((v: any) => (
                                      <option key={v.id} value={v.id} className="bg-[#18191e] text-white">
                                        {v.name}
                                      </option>
                                    ))}
                                  </optgroup>
                                  <optgroup label="Voix Masculines (2e option)" className="bg-[#18191e] text-[#efefc9]">
                                    {rtMaleVoices.map((v: any) => (
                                      <option key={v.id} value={v.id} className="bg-[#18191e] text-white">
                                        {v.name}
                                      </option>
                                    ))}
                                  </optgroup>
                                </KaonaSelect>
                              </div>
                            </div>
                          </div>
                        );
                      })()}
                    </div>
                  )}
                </div>

                {/* Context awareness + Full-Duplex Phone Call reactivity controls */}
                <div className={`p-3 rounded-2xl border flex items-center justify-between gap-4 flex-wrap ${bgSubtle}`}>
                  <label className={`flex items-center gap-2.5 text-xs cursor-pointer select-none ${textPrimary}`}>
                    <input
                      type="checkbox"
                      checked={vcIncludeContext}
                      onChange={(e) => setVcIncludeContext(e.target.checked)}
                      className="w-4 h-4 rounded cursor-pointer"
                    />
                    <span>
                      <strong className="text-[#9fd9cf]">Conscience du contexte actif :</strong>{" "}
                      transmettre ma dernière dictée et la fenêtre active
                    </span>
                  </label>

                  <div className="flex items-center gap-3 flex-wrap">
                    <label
                      title="Active l'écoute du micro pendant que l'IA parle. À n'activer qu'avec un casque fermé pour éviter que le micro ne capte les enceintes."
                      className={`flex items-center gap-2 text-xs cursor-pointer select-none ${textPrimary}`}
                    >
                      <input
                        type="checkbox"
                        checked={vcBargeInEnabled}
                        onChange={(e) => setVcBargeInEnabled(e.target.checked)}
                        className="w-4 h-4 rounded cursor-pointer"
                      />
                      <span>
                        <strong className="text-[#efefc9]"><InlineIcon icon={Headphones} />Barge-In Micro Auto (Casque fermé uniquement)</strong>
                      </span>
                    </label>

                    <div className="flex items-center gap-1.5">
                      <span className={`text-[11px] ${textSecondary}`}>Réactivité d'appel :</span>
                      <KaonaSelect
                        value={vcCallSilenceMs}
                        onChange={(e) => setVcCallSilenceMs(Number(e.target.value))}
                        className={`px-2.5 py-1 rounded-lg text-[11px] font-medium outline-none cursor-pointer ${inputStyle}`}
                      >
                        <option value={460} className="bg-[#18191e] text-white">
                          0,46s (Ultra-vif • Coupe-parole immédiat)
                        </option>
                        <option value={620} className="bg-[#18191e] text-white">
                          0,62s (Conversation Naturelle)
                        </option>
                        <option value={1000} className="bg-[#18191e] text-white">
                          1,0s (Posé • Laisse le temps de réfléchir)
                        </option>
                      </KaonaSelect>
                    </div>
                  </div>
                </div>

                {/* =========================================================
                    CALIBRAGE & SEUIL D'ENTRÉE MICRO (MIN NOISE GATE & MAX ANTI-COUPURE)
                   ========================================================= */}
                {(() => {
                  const rawPeak = liveBars.reduce((m, v) => Math.max(m, v), 0);
                  const livePct = Math.min(100, Math.max(0, Math.round(rawPeak * 100)));
                  const minPct = Math.round(vcInputMinThreshold * 100);
                  const maxPct = Math.round(vcInputMaxThreshold * 100);
                  const liveDb = rawPeak <= 0.01 ? -60 : Math.max(-60, Math.min(0, Math.round(20 * Math.log10(rawPeak))));
                  const isIgnoredNoise = livePct < minPct;
                  const isActiveVoice = livePct >= minPct && livePct < maxPct;
                  const isBargePeak = livePct >= maxPct;

                  return (
                    <div className={`p-3.5 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                      <div className="flex items-center justify-between gap-3 flex-wrap">
                        <div className="flex items-center gap-2 flex-wrap">
                          <span className={`text-xs font-semibold flex items-center gap-1.5 ${textPrimary}`}>
                            <Mic className="w-3.5 h-3.5 text-[#68bdb0]" />
                            <span>Seuil d'entrée micro (porte de bruit min. & plafond anti-coupure max.)</span>
                          </span>
                          <span
                            className={`px-2 py-0.5 rounded-full text-[10.5px] font-mono font-semibold border ${
                              isBargePeak
                                ? "bg-[#c4a8ff]/20 text-[#e5d8ff] border-[#c4a8ff]/45"
                                : isActiveVoice
                                ? "bg-emerald-500/20 text-emerald-300 border-emerald-400/45"
                                : "bg-amber-500/15 text-amber-200 border-amber-400/35"
                            }`}
                          >
                            <InlineIcon icon={isBargePeak ? Volume2 : isActiveVoice ? Mic : VolumeX} size={12} />
                            {isBargePeak
                              ? `Voix Forte (${livePct}% / ${liveDb} dB) • Seuil Coupure IA atteint`
                              : isActiveVoice
                              ? `Voix Détectée (${livePct}% / ${liveDb} dB) • Écoute active`
                              : `Bruit de fond ignoré (${livePct}% < Seuil Min ${minPct}%)`}
                          </span>
                        </div>

                        <div className="flex items-center gap-2">
                          <button
                            type="button"
                            onClick={() => {
                              const nextMin = Math.min(0.65, Math.max(0.14, Number((rawPeak + 0.09).toFixed(2))));
                              const nextMax = Math.max(nextMin + 0.20, vcInputMaxThreshold);
                              setVcInputMinThreshold(nextMin);
                              vcInputMinThresholdRef.current = nextMin;
                              localStorage.setItem("kaona_vc_input_min", String(nextMin));
                              if (nextMax !== vcInputMaxThreshold) {
                                setVcInputMaxThreshold(nextMax);
                                vcInputMaxThresholdRef.current = nextMax;
                                localStorage.setItem("kaona_vc_input_max", String(nextMax));
                              }
                            }}
                            className={`px-2.5 py-1 rounded-lg text-[10.5px] font-semibold cursor-pointer transition ${btnSecondary}`}
                            title="Mesure le bruit ambiant actuel de ta pièce et place automatiquement le Seuil Min juste au-dessus"
                          >
                            <InlineIcon icon={Wand2} size={12} />Calibrer sur mon bruit ambiant ({livePct}%)
                          </button>
                          <button
                            type="button"
                            onClick={() => {
                              setVcInputMinThreshold(0.24);
                              vcInputMinThresholdRef.current = 0.24;
                              setVcInputMaxThreshold(0.68);
                              vcInputMaxThresholdRef.current = 0.68;
                              localStorage.setItem("kaona_vc_input_min", "0.24");
                              localStorage.setItem("kaona_vc_input_max", "0.68");
                            }}
                            className={`px-2 py-1 rounded-lg text-[10.5px] cursor-pointer transition ${textMuted} hover:text-white`}
                          >
                            Réinitialiser (24% / 68%)
                          </button>
                        </div>
                      </div>

                      {/* Segmented Live Meter Bar with Min & Max Markers */}
                      <div className="relative h-4 w-full rounded-full overflow-hidden bg-black/55 border border-white/10 select-none">
                        {/* Background Zone Tint: Left = Ignored Noise (Amber), Middle = Normal Voice (Green), Right = Barge-In Ceiling (Purple) */}
                        <div
                          className="absolute inset-y-0 left-0 bg-amber-500/15"
                          style={{ width: `${minPct}%` }}
                        />
                        <div
                          className="absolute inset-y-0 bg-emerald-500/15"
                          style={{ left: `${minPct}%`, width: `${Math.max(0, maxPct - minPct)}%` }}
                        />
                        <div
                          className="absolute inset-y-0 right-0 bg-[#c4a8ff]/15"
                          style={{ left: `${maxPct}%` }}
                        />

                        {/* Live Microphone Fill Bar */}
                        <div
                          className={`h-full transition-all duration-75 rounded-full ${
                            isBargePeak
                              ? "bg-gradient-to-r from-emerald-400 via-[#68bdb0] to-[#c4a8ff]"
                              : isActiveVoice
                              ? "bg-gradient-to-r from-emerald-500 to-[#68bdb0]"
                              : "bg-amber-400/55"
                          }`}
                          style={{ width: `${livePct}%` }}
                        />

                        {/* Min Threshold Marker Line (Noise Gate) */}
                        <div
                          className="absolute inset-y-0 w-0.5 bg-amber-300 shadow-[0_0_6px_rgba(252,211,77,0.95)] z-10"
                          style={{ left: `${minPct}%` }}
                          title={`Seuil Min (Noise Gate) : ${minPct}%`}
                        />

                        {/* Max Threshold Marker Line (Anti-Coupure IA) */}
                        <div
                          className="absolute inset-y-0 w-0.5 bg-[#c4a8ff] shadow-[0_0_6px_rgba(196,168,255,0.95)] z-10"
                          style={{ left: `${maxPct}%` }}
                          title={`Seuil Max (Anti-Coupure IA) : ${maxPct}%`}
                        />
                      </div>

                      {/* Dual Sliders: Seuil Minimum (Noise Gate) & Seuil Maximum (Anti-Coupure IA) */}
                      <div className="grid grid-cols-1 md:grid-cols-2 gap-3 pt-0.5">
                        <div className="space-y-1">
                          <div className="flex items-center justify-between text-[11px]">
                            <span className="font-semibold text-amber-200">
                              1. Seuil Minimum (Noise Gate — ignore les bruits de fond) :
                            </span>
                            <span className="font-mono font-bold text-amber-300">{minPct} %</span>
                          </div>
                          <input
                            type="range"
                            min={5}
                            max={75}
                            step={1}
                            value={minPct}
                            onChange={(e) => {
                              const val = Number(e.target.value) / 100;
                              const clamped = Math.min(val, vcInputMaxThreshold - 0.10);
                              setVcInputMinThreshold(clamped);
                              vcInputMinThresholdRef.current = clamped;
                              localStorage.setItem("kaona_vc_input_min", String(clamped));
                            }}
                            className="w-full accent-amber-400 cursor-pointer h-1.5"
                          />
                          <p className={`text-[10.5px] ${textMuted}`}>
                            Tout bruit sous <strong>{minPct}%</strong> est ignoré : l'IA détecte immédiatement la fin de ta phrase et te répond même s'il y a du bruit ambiant.
                          </p>
                        </div>

                        <div className="space-y-1">
                          <div className="flex items-center justify-between text-[11px]">
                            <span className="font-semibold text-[#e5d8ff]">
                              2. Seuil Maximum (Anti-Coupure pendant que l'IA parle/réfléchit) :
                            </span>
                            <span className="font-mono font-bold text-[#c4a8ff]">{maxPct} %</span>
                          </div>
                          <input
                            type="range"
                            min={25}
                            max={98}
                            step={1}
                            value={maxPct}
                            onChange={(e) => {
                              const val = Number(e.target.value) / 100;
                              const clamped = Math.max(val, vcInputMinThreshold + 0.10);
                              setVcInputMaxThreshold(clamped);
                              vcInputMaxThresholdRef.current = clamped;
                              localStorage.setItem("kaona_vc_input_max", String(clamped));
                            }}
                            className="w-full accent-[#c4a8ff] cursor-pointer h-1.5"
                          />
                          <p className={`text-[10.5px] ${textMuted}`}>
                            Tant que ton micro ne dépasse pas <strong>{maxPct}%</strong>, l'IA (et la Table Ronde) ne sera jamais coupée ni annulée pendant qu'elle réfléchit ou parle.
                          </p>
                        </div>
                      </div>
                    </div>
                  );
                })()}
              </div>

              {/* Central Interactive Translucent White Voice Orb Visualizer & Controls */}
              <div className={`p-7 border rounded-[28px] flex flex-col items-center justify-center text-center space-y-5 ${bgCard}`}>
                {(() => {
                  const isListeningOrInCall = vcCallActive || vcRecording;
                  const voicePeak = isListeningOrInCall
                    ? liveBars.reduce((m, v) => Math.max(m, v), 0)
                    : 0;
                  const voiceAvg =
                    isListeningOrInCall && liveBars.length > 0
                      ? liveBars.reduce((s, v) => s + v, 0) / liveBars.length
                      : 0;
                  const voiceEnergy = Math.min(1, voicePeak * 0.68 + voiceAvg * 0.32);
                  const isSpeakingNow =
                    isListeningOrInCall &&
                    (vcCallPhase === "user_speaking" || voicePeak >= vcInputMinThreshold);
                  const orbScale = isListeningOrInCall
                    ? Number(
                        (
                          1.0 +
                          (vcCallPhase === "ai_speaking" && !isSpeakingNow
                            ? 0.045
                            : Math.min(0.24, Math.max(0, voiceEnergy - 0.025) * 0.32))
                        ).toFixed(3)
                      )
                    : 1;
                  const outerHaloScale = isListeningOrInCall
                    ? Number(
                        (
                          1.08 +
                          Math.min(0.42, Math.max(0, voiceEnergy - 0.02) * 0.52)
                        ).toFixed(3)
                      )
                    : 1;
                  const innerNucleusScale = isListeningOrInCall
                    ? Number((0.92 + Math.min(0.48, voiceEnergy * 0.58)).toFixed(3))
                    : 0.85;

                  return (
                    <div className="flex flex-col items-center justify-center space-y-3.5 py-2">
                      <div className="relative flex items-center justify-center w-48 h-48 select-none">
                        {/* Outer soft diffused Kaona atmospheric mist (no sharp border) */}
                        <div
                          className="absolute w-44 h-44 rounded-full pointer-events-none"
                          style={{
                            transform: `scale(${outerHaloScale})`,
                            transition: "transform 110ms cubic-bezier(0.22, 1, 0.36, 1), opacity 260ms ease",
                            opacity: isListeningOrInCall ? Math.min(0.95, 0.45 + voiceEnergy * 0.55) : 0.32,
                            background:
                              "radial-gradient(circle, rgba(196,168,255,0.42) 0%, rgba(143,211,255,0.24) 38%, rgba(239,239,201,0.10) 64%, rgba(0,0,0,0) 82%)",
                            filter: "blur(22px)",
                          }}
                        />

                        {/* Secondary soft estompée aura when active */}
                        <div
                          className="absolute w-36 h-36 rounded-full pointer-events-none"
                          style={{
                            transform: `scale(${Number((1.0 + voiceEnergy * 0.36).toFixed(3))})`,
                            transition: "transform 95ms cubic-bezier(0.22, 1, 0.36, 1), opacity 220ms ease",
                            opacity: isListeningOrInCall ? Math.min(0.92, 0.42 + voiceEnergy * 0.52) : 0.24,
                            background:
                              "radial-gradient(circle, rgba(255,255,255,0.48) 0%, rgba(196,168,255,0.32) 45%, rgba(143,211,255,0.12) 72%, rgba(0,0,0,0) 100%)",
                            filter: "blur(14px)",
                          }}
                        />

                        {/* Soft Estompée Kaona Orb Button (Feathered & Diffused — Zero Sharp Spherical Border) */}
                        <button
                          type="button"
                          onClick={handleToggleVcCall}
                          aria-label={
                            vcCallActive
                              ? "Raccrocher l'appel vocal"
                              : "Démarrer l'appel vocal"
                          }
                          title={
                            vcCallActive
                              ? "Cliquer sur l'orbe Kaona pour raccrocher l'appel vocal"
                              : "Cliquer sur l'orbe Kaona pour lancer l'appel vocal"
                          }
                          className="relative w-32 h-32 rounded-full flex items-center justify-center cursor-pointer outline-none group focus:outline-none border-0 bg-transparent"
                          style={{
                            transform: `scale(${orbScale})`,
                            transition: "transform 85ms cubic-bezier(0.22, 1, 0.36, 1)",
                          }}
                        >
                          {/* Soft feathered Kaona orb image */}
                          <img
                            src="./orb-soft.png"
                            alt="Kaona Soft Orb"
                            draggable={false}
                            className="pointer-events-none w-32 h-32 object-contain select-none"
                            style={{
                              filter: isListeningOrInCall
                                ? `blur(1.5px) brightness(${(1.06 + voiceEnergy * 0.22).toFixed(2)}) saturate(1.18) drop-shadow(0 0 ${Math.round(24 + voiceEnergy * 34)}px rgba(196,168,255,0.55))`
                                : "blur(2px) brightness(0.98) saturate(1.08) drop-shadow(0 0 18px rgba(196,168,255,0.28))",
                              opacity: isListeningOrInCall ? 0.96 : 0.86,
                              maskImage:
                                "radial-gradient(circle, rgba(0,0,0,1) 38%, rgba(0,0,0,0.68) 62%, rgba(0,0,0,0) 86%)",
                              WebkitMaskImage:
                                "radial-gradient(circle, rgba(0,0,0,1) 38%, rgba(0,0,0,0.68) 62%, rgba(0,0,0,0) 86%)",
                              transition: "filter 180ms ease, opacity 220ms ease",
                            }}
                          />

                          {/* Inner soft luminous core */}
                          <span
                            className="pointer-events-none absolute rounded-full w-16 h-16"
                            style={{
                              transform: `scale(${innerNucleusScale})`,
                              transition: "transform 80ms ease-out, opacity 180ms ease",
                              opacity: isListeningOrInCall
                                ? Math.min(0.92, 0.42 + voiceEnergy * 0.52)
                                : 0.28,
                              background:
                                "radial-gradient(circle, rgba(255,255,255,0.88) 0%, rgba(229,216,255,0.45) 48%, rgba(143,211,255,0) 100%)",
                              filter: "blur(8px)",
                            }}
                          />
                        </button>
                      </div>

                      {/* Subtle status & click instruction underneath the orb */}
                      <div className="space-y-1">
                        <div className={`text-xs font-medium tracking-wide ${textPrimary}`}>
                          {vcCallActive
                            ? vcCallPhase === "user_speaking" || isSpeakingNow
                              ? "Écoute de ta voix en direct…"
                              : vcCallPhase === "thinking"
                              ? "Réflexion en cours…"
                              : vcCallPhase === "ai_speaking"
                              ? "Kaona te répond en direct…"
                              : "Appel vocal actif — Parle librement"
                            : "Cliquer sur l'orbe pour lancer l'appel vocal"}
                        </div>
                        <div className={`text-[11px] ${textMuted}`}>
                          {vcCallActive
                            ? "Clique une nouvelle fois sur l'orbe pour raccrocher"
                            : "L'orbe s'anime au son de ta voix pendant l'écoute"}
                        </div>
                      </div>
                    </div>
                  );
                })()}

                <div className="flex items-center justify-center gap-3 flex-wrap">
                  {/* Instant Barge-In Button while Kaona is speaking */}
                  {vcPlayingId && (
                    <button
                      type="button"
                      onClick={handleInterruptAndSpeak}
                      className="px-5 py-3 rounded-full text-xs font-semibold flex items-center gap-2 bg-white/10 hover:bg-white/15 text-white border border-white/25 transition cursor-pointer"
                    >
                      <Mic className="w-4 h-4" />
                      <span>Couper la parole & parler</span>
                    </button>
                  )}

                  {vcCallActive && vcRecording && !vcPlayingId && (
                    <button
                      type="button"
                      onClick={commitVcTurn}
                      disabled={vcProcessing}
                      className={`px-4 py-2.5 rounded-full text-xs font-semibold border transition cursor-pointer ${bgSubtle} text-white/90 border-white/25 hover:bg-white/10`}
                    >
                      Envoyer maintenant
                    </button>
                  )}
                </div>

                {/* Live speech transcript preview while speaking */}
                {vcCallActive && vcLiveDraftText && (
                  <div className="px-4 py-2 rounded-2xl bg-white/[0.06] border border-white/15 text-xs text-white/90 max-w-2xl">
                    <span className="font-semibold text-white">Phrase captée : </span>«{" "}
                    {vcLiveDraftText}
                    {vcCallPhase === "user_speaking" ? " …" : ""} »
                  </div>
                )}

                {vcError && (
                  <div className="text-xs text-red-300 bg-red-950/40 border border-red-400/35 px-4 py-2 rounded-xl">
                    {vcError}
                  </div>
                )}

                {/* Quick text input & starter prompts */}
                <form onSubmit={(e) => handleSendVcText(e)} className="w-full max-w-3xl flex items-center gap-2 pt-1">
                  <input
                    type="text"
                    value={vcTextInput}
                    onChange={(e) => setVcTextInput(e.target.value)}
                    placeholder="Ou écris une question ici pour que Kaona te réponde à voix haute…"
                    className={`flex-1 px-4 py-2.5 rounded-full text-xs outline-none ${inputStyle}`}
                  />
                  <button
                    type="submit"
                    disabled={vcProcessing || !vcTextInput.trim()}
                    className={`px-4 py-2.5 rounded-full text-xs font-semibold flex items-center gap-1.5 cursor-pointer disabled:opacity-50 ${btnPrimary}`}
                  >
                    <Send className="w-3.5 h-3.5" />
                    <span>Envoyer</span>
                  </button>
                </form>

                <div className="flex items-center justify-center gap-2 flex-wrap pt-1">
                  {[
                    "Salut Kaona ! On fait un test vocal rapide, dis-moi comment tu fonctionnes.",
                    "Donne-moi ton avis critique sur ma dernière dictée et comment l'améliorer.",
                    "Explique-moi en 3 phrases comment fonctionne l'architecture hybride Whisper + Opus + TTS.",
                  ].map((sample, i) => (
                    <button
                      key={i}
                      type="button"
                      disabled={vcProcessing}
                      onClick={() => handleSendVcText(undefined, sample)}
                      className={`px-3 py-1.5 rounded-full text-[11px] border transition cursor-pointer ${bgSubtle} ${textSecondary} hover:text-white`}
                    >
                      <InlineIcon icon={MessageSquare} size={12} />« {sample.slice(0, 58)}… »
                    </button>
                  ))}
                </div>
              </div>

              {/* Conversation History */}
              <div className={`p-5 border rounded-[28px] space-y-3 ${bgCard}`}>
                <div className="flex items-center justify-between">
                  <h3 className={`text-sm font-semibold ${textPrimary}`}>
                    Fil de la discussion vocale ({vcMessages.length} message{vcMessages.length > 1 ? "s" : ""})
                  </h3>
                  <span className={`text-[11px] ${textMuted}`}>
                    La réponse vocale se lance automatiquement à chaque tour
                  </span>
                </div>

                {vcMessages.length === 0 ? (
                  <div className={`p-8 rounded-2xl border text-center space-y-2 ${bgSubtle}`}>
                    <div className={`text-xs font-medium ${textSecondary}`}>
                      Aucun échange vocal pour le moment.
                    </div>
                    <div className={`text-[11px] ${textMuted}`}>
                      Clique sur <strong>l'orbe blanche transparente</strong> ci-dessus (ou sur l'une des suggestions rapides) pour entamer une discussion vocale avec <strong>Claude Opus (Max)</strong> ou <strong>Gemini</strong> !
                    </div>
                  </div>
                ) : (
                  <div className="space-y-3 max-h-[460px] overflow-y-auto pr-1">
                    {vcMessages.map((m: any) => {
                      const isUser = m.role === "user";
                      const isPlaying = vcPlayingId === m.id;
                      const isSpeakerA = m.roundtable_speaker === "A";
                      const isSpeakerB = m.roundtable_speaker === "B";
                      return (
                        <div
                          key={m.id}
                          className={`p-4 rounded-2xl border space-y-2 ${
                            isUser
                              ? "bg-[#68bdb0]/[0.08] border-[#68bdb0]/30 ml-8"
                              : isSpeakerA
                              ? "bg-[#162724]/80 border-[#9fd9cf]/40 mr-8"
                              : isSpeakerB
                              ? "bg-[#221d2a]/80 border-[#efefc9]/40 mr-4 ml-4"
                              : `${bgSubtle} mr-8`
                          }`}
                        >
                          <div className="flex items-center justify-between gap-2 flex-wrap">
                            <div className="flex items-center gap-2">
                              <span
                                className={`text-xs font-semibold ${
                                  isUser
                                    ? "text-[#9fd9cf]"
                                    : isSpeakerA
                                    ? "text-[#9fd9cf]"
                                    : "text-[#efefc9]"
                                }`}
                              >
                                {isUser
                                  ? "Vous"
                                  : m.speaker_label || "Kaona IA"}
                              </span>
                              <span className={`text-[10.5px] font-mono ${textMuted}`}>
                                {m.created_at}
                              </span>
                              {!isUser && m.model && (
                                <span className="px-2 py-0.5 rounded-full text-[10px] font-mono bg-white/10 text-white/90">
                                  {m.model}
                                </span>
                              )}
                              {!isUser && m.voice_id && (
                                <span className="px-2 py-0.5 rounded-full text-[10px] font-mono bg-white/5 text-white/70">
                                  {String(m.voice_id).replace(/^(gemini:|clone:|grok:)/, "")}
                                </span>
                              )}
                              {!isUser && m.llm_latency_ms !== undefined && (
                                <span className={`text-[10px] font-mono ${textMuted}`}>
                                  LLM {m.llm_latency_ms} ms • TTS {m.tts_latency_ms || 0} ms
                                </span>
                              )}
                            </div>

                            <div className="flex items-center gap-1.5">
                              {!isUser && (
                                <button
                                  type="button"
                                  onClick={async () => {
                                    if (isPlaying) {
                                      stopVcAudio();
                                      return;
                                    }
                                    if (m.audio_mp3_base64) {
                                      playVcAudioBase64(m.id, m.audio_mp3_base64, m.audio_mime, undefined, true);
                                    } else {
                                      const res = await apiFetch<any>("/api/voice-companion/tts", {
                                        method: "POST",
                                        body: JSON.stringify({
                                          text: m.text,
                                          voice_id: m.voice_id || vcSelectedVoice,
                                          speech_rate: vcSpeechRate,
                                        }),
                                      });
                                      if (res?.audio_mp3_base64) {
                                        playVcAudioBase64(m.id, res.audio_mp3_base64, res.audio_mime, undefined, true);
                                      }
                                    }
                                  }}
                                  className={`px-2.5 py-1 rounded-full text-[11px] font-semibold flex items-center gap-1 cursor-pointer transition ${
                                    isPlaying
                                      ? "bg-amber-500/25 text-amber-200 border border-amber-400/40"
                                      : "bg-[#68bdb0]/20 text-[#9fd9cf] hover:bg-[#68bdb0]/30"
                                  }`}
                                >
                                  <Volume2 className="w-3 h-3" />
                                  <span>{isPlaying ? "En lecture (Stop)" : "Réécouter"}</span>
                                </button>
                              )}
                              <button
                                type="button"
                                onClick={() => navigator.clipboard.writeText(m.text || "")}
                                className={`px-2.5 py-1 rounded-full text-[11px] flex items-center gap-1 cursor-pointer transition ${btnSecondary}`}
                              >
                                <Copy className="w-3 h-3" />
                                <span>Copier</span>
                              </button>
                            </div>
                          </div>

                          <div className={`text-xs leading-relaxed whitespace-pre-wrap select-text ${textPrimary}`}>
                            {m.text}
                          </div>
                        </div>
                      );
                    })}
                  </div>
                )}
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 1A-BIS: STUDIO CLONAGE VOCAL ZERO-SHOT 100 % LOCAL
             ========================================================= */}
          {activeTab === "voice_clone" && (
            <div className="max-w-6xl mx-auto space-y-5">
              {/* Header Banner */}
              <div className={`p-4 border space-y-3 ${calloutLumen}`}>
                <div className="flex items-center justify-between gap-4 flex-wrap">
                  <div className="flex items-center gap-3">
                    <span className="w-9 h-9 rounded-2xl bg-[#68bdb0]/20 border border-[#68bdb0]/40 flex items-center justify-center text-[#9fd9cf] shrink-0">
                      <Mic className="w-4 h-4" />
                    </span>
                    <div>
                      <h2 className={`text-lg font-semibold tracking-tight ${textPrimary}`}>
                        {t("vclone.title")}
                      </h2>
                      <p className={`text-xs ${textSecondary}`}>
                        {t("vclone.subtitle")}
                      </p>
                    </div>
                  </div>

                  <button
                    type="button"
                    onClick={() => setActiveTab("voice_companion")}
                    className={`px-3.5 py-2 rounded-full text-xs font-semibold cursor-pointer ${btnSecondary}`}
                  >
                    {t("vclone.backToLounge")}
                  </button>
                </div>

                {cloneFlashMsg && (
                  <div className="px-4 py-2.5 rounded-2xl bg-emerald-500/20 border border-emerald-400/45 text-xs font-semibold text-emerald-200">
                    {cloneFlashMsg}
                  </div>
                )}
              </div>

              {/* Create New Zero-Shot Voice Clone (Upload File OR Record Live Mic) */}
              <div className="grid grid-cols-1 md:grid-cols-12 gap-4">
                <div className={`md:col-span-5 p-5 border rounded-[28px] space-y-4 ${bgCard}`}>
                  <div className="flex items-center justify-between">
                    <h3 className={`text-sm font-semibold ${textPrimary}`}>
                      <InlineIcon icon={Plus} />Créer un nouveau Clone Vocal Zero-Shot
                    </h3>
                    <span className="text-[10.5px] font-mono text-[#9fd9cf]">GPU Local</span>
                  </div>

                  <div className="space-y-3">
                    <div>
                      <label className={`text-xs font-medium block mb-1 ${textSecondary}`}>
                        Nom de la voix clonée :
                      </label>
                      <input
                        type="text"
                        value={cloneNewName}
                        onChange={(e) => setCloneNewName(e.target.value)}
                        placeholder="Ex: Voix Studio Clara, Voix Narratrice..."
                        className={`w-full px-3.5 py-2 rounded-xl text-xs outline-none ${inputStyle}`}
                      />
                    </div>

                    <div className="grid grid-cols-2 gap-2.5">
                      <div>
                        <label className={`text-xs font-medium block mb-1 ${textSecondary}`}>
                          Langue principale :
                        </label>
                        <KaonaSelect
                          value={cloneNewLang}
                          onChange={(e) => setCloneNewLang(e.target.value)}
                          className={`w-full px-3 py-2 rounded-xl text-xs outline-none cursor-pointer ${inputStyle}`}
                        >
                          <option value="fr-fr" className="bg-[#18191e] text-white">
                            Français (fr-fr)
                          </option>
                          <option value="en-us" className="bg-[#18191e] text-white">
                            Anglais US (en-us)
                          </option>
                          <option value="en-gb" className="bg-[#18191e] text-white">
                            Anglais UK (en-gb)
                          </option>
                        </KaonaSelect>
                      </div>
                      <div>
                        <label className={`text-xs font-medium block mb-1 ${textSecondary}`}>
                          Note / Description :
                        </label>
                        <input
                          type="text"
                          value={cloneNewDesc}
                          onChange={(e) => setCloneNewDesc(e.target.value)}
                          placeholder="Optionnel..."
                          className={`w-full px-3 py-2 rounded-xl text-xs outline-none ${inputStyle}`}
                        />
                      </div>
                    </div>

                    {/* Method 1: Upload Audio File (.wav, .mp3, .m4a, .ogg) */}
                    <div className={`p-4 rounded-2xl border border-dashed border-[#9fd9cf]/45 text-center space-y-2 ${bgSubtle}`}>
                      <div className="text-xs font-semibold text-[#9fd9cf]">
                        <InlineIcon icon={FolderOpen} />Méthode 1 : Importer un extrait audio (5 à 15 sec)
                      </div>
                      <div className={`text-[11px] ${textMuted}`}>
                        Formats acceptés : WAV, MP3, M4A, OGG, FLAC (voix claire sans musique de fond)
                      </div>
                      <label className={`inline-flex items-center gap-2 px-4 py-2 rounded-full text-xs font-semibold cursor-pointer transition ${btnPrimary}`}>
                        <span>Choisir un fichier audio & Cloner</span>
                        <input
                          type="file"
                          accept=".wav,.mp3,.m4a,.ogg,.flac,.webm,audio/*"
                          className="hidden"
                          disabled={cloneCreating}
                          onChange={async (e) => {
                            const file = e.target.files?.[0];
                            if (!file) return;
                            setCloneCreating(true);
                            try {
                              const reader = new FileReader();
                              reader.onload = async () => {
                                try {
                                  const b64 = String(reader.result || "");
                                  const autoName =
                                    cloneNewName.trim() ||
                                    file.name.replace(/\.[^.]+$/, "").replace(/[_-]+/g, " ");
                                  const res = await apiFetch<any>("/api/voice-clone/create", {
                                    method: "POST",
                                    body: JSON.stringify({
                                      name: autoName,
                                      audio_base64: b64,
                                      filename: file.name,
                                      language: cloneNewLang,
                                      description: cloneNewDesc,
                                    }),
                                  });
                                  if (res?.ok && res.clone) {
                                    setClonesList(res.clones || []);
                                    if (Array.isArray(res.voices)) setVcVoices(res.voices);
                                    setCloneSelectedId(res.clone.id);
                                    setCloneNewName("");
                                    setCloneNewDesc("");
                                    setCloneFlashMsg(
                                      `Voix « ${res.clone.name} » clonée ${cloneStudioStatus?.gpu_name ? `sur ${cloneStudioStatus.gpu_name}` : osText("sur GPU/CPU local", "sur ce Mac", "sur ce PC Ubuntu")} (${res.clone.f0_median_hz} Hz • ${res.clone.register_label}) !`
                                    );
                                    window.setTimeout(() => setCloneFlashMsg(null), 5000);
                                  }
                                } catch (err: any) {
                                  setCloneFlashMsg(`Erreur de clonage : ${err?.message || err}`);
                                } finally {
                                  setCloneCreating(false);
                                }
                              };
                              reader.readAsDataURL(file);
                            } catch {
                              setCloneCreating(false);
                            }
                            e.target.value = "";
                          }}
                        />
                      </label>
                    </div>

                    {/* Method 2: Direct Microphone Recording */}
                    <div className={`p-4 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-semibold text-[#efefc9]">
                          <InlineIcon icon={Mic} />Méthode 2 : Enregistrer en direct au microphone
                        </span>
                        {cloneRecordingMic && (
                          <span className="px-2 py-0.5 rounded-full text-[10px] font-bold bg-red-500/25 text-red-200 animate-pulse">
                            ● REC EN COURS
                          </span>
                        )}
                      </div>
                      <p className={`text-[11px] italic ${textSecondary}`}>
                        Phrase d'étalonnage conseillée : « Salut, je teste le clonage vocal en temps réel sur ma carte graphique pour créer une voix naturelle et fluide. »
                      </p>
                      <button
                        type="button"
                        disabled={cloneCreating}
                        onClick={async () => {
                          if (!cloneRecordingMic) {
                            await apiFetch("/api/voice-clone/record/start", { method: "POST" });
                            setCloneRecordingMic(true);
                          } else {
                            setCloneRecordingMic(false);
                            setCloneCreating(true);
                            try {
                              const res = await apiFetch<any>("/api/voice-clone/record/stop-and-clone", {
                                method: "POST",
                                body: JSON.stringify({
                                  name: cloneNewName.trim() || `Clone Micro (${new Date().toLocaleTimeString("fr-FR", { hour: "2-digit", minute: "2-digit" })})`,
                                  language: cloneNewLang,
                                  description: cloneNewDesc,
                                }),
                              });
                              if (res?.ok && res.clone) {
                                setClonesList(res.clones || []);
                                if (Array.isArray(res.voices)) setVcVoices(res.voices);
                                setCloneSelectedId(res.clone.id);
                                setCloneNewName("");
                                setCloneFlashMsg(
                                  `Voix micro « ${res.clone.name} » clonée ${cloneStudioStatus?.gpu_name ? `sur ${cloneStudioStatus.gpu_name}` : osText("sur GPU/CPU local", "sur ce Mac", "sur ce PC Ubuntu")} (${res.clone.f0_median_hz} Hz) !`
                                );
                                window.setTimeout(() => setCloneFlashMsg(null), 5000);
                              }
                            } catch (err: any) {
                              setCloneFlashMsg(`Erreur : ${err?.message || "Enregistrement trop court"}`);
                            } finally {
                              setCloneCreating(false);
                            }
                          }
                        }}
                        className={`w-full py-2.5 px-4 rounded-xl text-xs font-semibold cursor-pointer transition flex items-center justify-center gap-2 ${
                          cloneRecordingMic
                            ? "bg-red-500 hover:bg-red-400 text-white shadow-lg"
                            : "bg-white/10 hover:bg-white/15 text-white border border-white/15"
                        }`}
                      >
                        <Mic className="w-4 h-4" />
                        <span>
                          {cloneRecordingMic
                            ? "Arrêter l'enregistrement & Cloner maintenant"
                            : "Démarrer l'enregistrement micro (6 à 10 sec)"}
                        </span>
                      </button>
                    </div>
                  </div>
                </div>

                {/* Right Column: Clone Library + Biometric Inspector + Real-time DSP Studio + CUDA Test Bench */}
                <div className={`md:col-span-7 p-5 border rounded-[28px] space-y-4 ${bgCard}`}>
                  <div className="flex items-center justify-between flex-wrap gap-2">
                    <h3 className={`text-sm font-semibold ${textPrimary}`}>
                      <InlineIcon icon={SlidersHorizontal} />Bibliothèque & Console de Profilage Acoustique ({clonesList.length} voix GPU)
                    </h3>
                    <span className={`text-[11px] ${textMuted}`}>
                      {cloneStudioStatus?.provider || osText("CUDA / CPU ExecutionProvider", "CPU (Apple Silicon)", "CUDA / CPU ExecutionProvider (Ubuntu)")}
                    </span>
                  </div>

                  {/* Clones Selector Pills */}
                  <div className="flex items-center gap-2 flex-wrap">
                    {clonesList.map((c: any) => {
                      const active = cloneSelectedId === c.id;
                      return (
                        <button
                          key={c.id}
                          type="button"
                          onClick={() => setCloneSelectedId(c.id)}
                          className={`px-3 py-2 rounded-2xl text-xs font-semibold transition cursor-pointer flex items-center gap-2 border ${
                            active
                              ? "bg-[#9fd9cf]/20 text-[#9fd9cf] border-[#9fd9cf]/55 shadow-sm"
                              : "bg-white/5 text-white/75 border-white/10 hover:bg-white/10 hover:text-white"
                          }`}
                        >
                          <span><InlineIcon icon={Dna} size={12} />{c.name}</span>
                          <span className="text-[10px] font-mono opacity-75">
                            {Math.round(c.f0_median_hz || 200)} Hz
                          </span>
                        </button>
                      );
                    })}
                  </div>

                  {/* Active Clone Details & DSP Sliders */}
                  {(() => {
                    const activeClone =
                      clonesList.find((c: any) => c.id === cloneSelectedId) || clonesList[0];
                    if (!activeClone) return null;
                    return (
                      <div className="space-y-4">
                        <div className={`p-4 rounded-2xl border space-y-3 ${bgSubtle}`}>
                          <div className="flex items-start justify-between gap-3 flex-wrap">
                            <div>
                              <div className="text-sm font-bold text-white flex items-center gap-2">
                                <span><InlineIcon icon={Dna} />{activeClone.name}</span>
                                <span className="px-2 py-0.5 rounded-full text-[10px] font-semibold bg-[#9fd9cf]/20 text-[#9fd9cf]">
                                  {activeClone.register_label || activeClone.gender}
                                </span>
                              </div>
                              <div className={`text-xs mt-0.5 ${textSecondary}`}>
                                {activeClone.description}
                              </div>
                            </div>

                            {!activeClone.builtin && (
                              <button
                                type="button"
                                onClick={async () => {
                                  const res = await apiFetch<any>(`/api/voice-clone/${activeClone.id}`, {
                                    method: "DELETE",
                                  });
                                  if (res?.clones) {
                                    setClonesList(res.clones);
                                    if (Array.isArray(res.voices)) setVcVoices(res.voices);
                                    if (res.clones.length > 0) setCloneSelectedId(res.clones[0].id);
                                  }
                                }}
                                className="px-2.5 py-1 rounded-xl text-[11px] bg-red-500/15 hover:bg-red-500/25 text-red-300 border border-red-400/30 cursor-pointer"
                              >
                                Supprimer ce clone
                              </button>
                            )}
                          </div>

                          {/* Biometric Telemetry Cards */}
                          <div className="grid grid-cols-4 gap-2 text-center">
                            <div className="p-2.5 rounded-xl bg-black/25 border border-white/10">
                              <div className={`text-[10px] ${textMuted}`}>Pitch F0 Médian</div>
                              <div className="text-xs font-bold text-[#9fd9cf] font-mono">
                                {activeClone.f0_median_hz} Hz
                              </div>
                            </div>
                            <div className="p-2.5 rounded-xl bg-black/25 border border-white/10">
                              <div className={`text-[10px] ${textMuted}`}>Chaleur Grave</div>
                              <div className="text-xs font-bold text-[#efefc9] font-mono">
                                {Math.round((activeClone.warmth_index || 0.55) * 100)} %
                              </div>
                            </div>
                            <div className="p-2.5 rounded-xl bg-black/25 border border-white/10">
                              <div className={`text-[10px] ${textMuted}`}>Clarté / Présence</div>
                              <div className="text-xs font-bold text-white font-mono">
                                {Math.round((activeClone.brightness_index || 0.6) * 100)} %
                              </div>
                            </div>
                            <div className="p-2.5 rounded-xl bg-black/25 border border-white/10">
                              <div className={`text-[10px] ${textMuted}`}>Souffle Naturel</div>
                              <div className="text-xs font-bold text-white/85 font-mono">
                                {Math.round((activeClone.breathiness_index || 0.22) * 100)} %
                              </div>
                            </div>
                          </div>

                          {/* Real-Time DSP Timbre Sliders (Pitch, Warmth, Presence, Speed) */}
                          <div className="grid grid-cols-2 gap-3 pt-1">
                            <div className="space-y-1">
                              <div className="flex justify-between text-[11px]">
                                <span className={textSecondary}>Hauteur tonale (Pitch) :</span>
                                <span className="font-mono text-[#9fd9cf]">
                                  {Number(activeClone.pitch_semitones || 0) > 0 ? "+" : ""}
                                  {activeClone.pitch_semitones || 0} demi-tons
                                </span>
                              </div>
                              <input
                                type="range"
                                min="-4"
                                max="4"
                                step="0.2"
                                value={activeClone.pitch_semitones || 0}
                                onChange={async (e) => {
                                  const val = parseFloat(e.target.value);
                                  setClonesList((prev) =>
                                    prev.map((c) =>
                                      c.id === activeClone.id ? { ...c, pitch_semitones: val } : c
                                    )
                                  );
                                  await apiFetch("/api/voice-clone/tune", {
                                    method: "POST",
                                    body: JSON.stringify({
                                      clone_id: activeClone.id,
                                      pitch_semitones: val,
                                    }),
                                  });
                                }}
                                className="w-full cursor-pointer"
                              />
                            </div>

                            <div className="space-y-1">
                              <div className="flex justify-between text-[11px]">
                                <span className={textSecondary}>Vitesse d'élocution :</span>
                                <span className="font-mono text-[#9fd9cf]">
                                  {activeClone.speed || 1.04}x
                                </span>
                              </div>
                              <input
                                type="range"
                                min="0.85"
                                max="1.25"
                                step="0.02"
                                value={activeClone.speed || 1.04}
                                onChange={async (e) => {
                                  const val = parseFloat(e.target.value);
                                  setClonesList((prev) =>
                                    prev.map((c) =>
                                      c.id === activeClone.id ? { ...c, speed: val } : c
                                    )
                                  );
                                  await apiFetch("/api/voice-clone/tune", {
                                    method: "POST",
                                    body: JSON.stringify({
                                      clone_id: activeClone.id,
                                      speed: val,
                                    }),
                                  });
                                }}
                                className="w-full cursor-pointer"
                              />
                            </div>

                            <div className="space-y-1">
                              <div className="flex justify-between text-[11px]">
                                <span className={textSecondary}>Chaleur coffre (150-480 Hz) :</span>
                                <span className="font-mono text-[#efefc9]">
                                  {Number(activeClone.warmth_db || 0) > 0 ? "+" : ""}
                                  {activeClone.warmth_db || 0} dB
                                </span>
                              </div>
                              <input
                                type="range"
                                min="-5"
                                max="5"
                                step="0.5"
                                value={activeClone.warmth_db || 0}
                                onChange={async (e) => {
                                  const val = parseFloat(e.target.value);
                                  setClonesList((prev) =>
                                    prev.map((c) =>
                                      c.id === activeClone.id ? { ...c, warmth_db: val } : c
                                    )
                                  );
                                  await apiFetch("/api/voice-clone/tune", {
                                    method: "POST",
                                    body: JSON.stringify({
                                      clone_id: activeClone.id,
                                      warmth_db: val,
                                    }),
                                  });
                                }}
                                className="w-full cursor-pointer"
                              />
                            </div>

                            <div className="space-y-1">
                              <div className="flex justify-between text-[11px]">
                                <span className={textSecondary}>Clarté & attaque (2-5 kHz) :</span>
                                <span className="font-mono text-[#efefc9]">
                                  {Number(activeClone.presence_db || 0) > 0 ? "+" : ""}
                                  {activeClone.presence_db || 0} dB
                                </span>
                              </div>
                              <input
                                type="range"
                                min="-5"
                                max="5"
                                step="0.5"
                                value={activeClone.presence_db || 0}
                                onChange={async (e) => {
                                  const val = parseFloat(e.target.value);
                                  setClonesList((prev) =>
                                    prev.map((c) =>
                                      c.id === activeClone.id ? { ...c, presence_db: val } : c
                                    )
                                  );
                                  await apiFetch("/api/voice-clone/tune", {
                                    method: "POST",
                                    body: JSON.stringify({
                                      clone_id: activeClone.id,
                                      presence_db: val,
                                    }),
                                  });
                                }}
                                className="w-full cursor-pointer"
                              />
                            </div>
                          </div>

                          {/* 1-Click Assignment to Salon Vocal or Roundtable */}
                          <div className="flex items-center gap-2 flex-wrap pt-2 border-t border-white/10">
                            <button
                              type="button"
                              onClick={() => {
                                const fullId = `clone:${activeClone.id}`;
                                setVcSelectedVoice(fullId);
                                vcSelectedVoiceRef.current = fullId;
                                setCloneFlashMsg(
                                  `« ${activeClone.name} » est maintenant ta voix active dans le Salon Vocal IA !`
                                );
                                window.setTimeout(() => setCloneFlashMsg(null), 4000);
                              }}
                              className="px-3 py-1.5 rounded-xl text-[11px] font-semibold bg-[#9fd9cf]/20 hover:bg-[#9fd9cf]/30 text-[#9fd9cf] border border-[#9fd9cf]/40 cursor-pointer transition"
                            >
                              <InlineIcon icon={MessageSquare} size={12} />Utiliser comme voix principale du Salon Vocal
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                const fullId = `clone:${activeClone.id}`;
                                setVcRoundtableVoiceA(fullId);
                                vcRoundtableVoiceARef.current = fullId;
                                setVcRoundtableMode(true);
                                vcRoundtableModeRef.current = true;
                                setCloneFlashMsg(
                                  `« ${activeClone.name} » assignée à l'Intervenant A de la Table Ronde !`
                                );
                                window.setTimeout(() => setCloneFlashMsg(null), 4000);
                              }}
                              className="px-3 py-1.5 rounded-xl text-[11px] font-semibold bg-white/10 hover:bg-white/15 text-white border border-white/15 cursor-pointer transition"
                            >
                              <InlineIcon icon={User} size={12} />Assigner à Intervenant A (Table Ronde)
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                const fullId = `clone:${activeClone.id}`;
                                setVcRoundtableVoiceB(fullId);
                                vcRoundtableVoiceBRef.current = fullId;
                                setVcRoundtableMode(true);
                                vcRoundtableModeRef.current = true;
                                setCloneFlashMsg(
                                  `« ${activeClone.name} » assignée à l'Intervenant B de la Table Ronde !`
                                );
                                window.setTimeout(() => setCloneFlashMsg(null), 4000);
                              }}
                              className="px-3 py-1.5 rounded-xl text-[11px] font-semibold bg-white/10 hover:bg-white/15 text-white border border-white/15 cursor-pointer transition"
                            >
                              <InlineIcon icon={User} size={12} />Assigner à Intervenant B (Table Ronde)
                            </button>
                          </div>
                        </div>

                        {/* Live GPU Synthesis Test Bench */}
                        <div className={`p-4 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                          <div className="flex items-center justify-between">
                            <span className="text-xs font-semibold text-white">
                              <InlineIcon icon={Volume2} />Banc d'essai temps réel (Synthèse 100 % locale {cloneStudioStatus?.gpu_name || osText("GPU / CPU local", "sur ce Mac", "GPU / CPU Ubuntu")})
                            </span>
                            {cloneLastLatencyMs !== null && (
                              <span className="text-[11px] font-mono text-[#9fd9cf]">
                                Généré sur GPU en {cloneLastLatencyMs} ms
                              </span>
                            )}
                          </div>
                          <div className="flex items-center gap-2">
                            <input
                              type="text"
                              value={clonePreviewText}
                              onChange={(e) => setClonePreviewText(e.target.value)}
                              className={`flex-1 px-3.5 py-2 rounded-xl text-xs outline-none ${inputStyle}`}
                            />
                            <button
                              type="button"
                              disabled={clonePreviewLoading || !clonePreviewText.trim()}
                              onClick={async () => {
                                setClonePreviewLoading(true);
                                try {
                                  const res = await apiFetch<any>("/api/voice-clone/preview", {
                                    method: "POST",
                                    body: JSON.stringify({
                                      clone_id: activeClone.id,
                                      text: clonePreviewText,
                                    }),
                                  });
                                  if (res?.audio_mp3_base64) {
                                    setCloneLastLatencyMs(res.tts_latency_ms || 0);
                                    playVcAudioBase64(
                                      `clone_prev_${activeClone.id}`,
                                      res.audio_mp3_base64,
                                      res.audio_mime,
                                      undefined,
                                      true
                                    );
                                  }
                                } finally {
                                  setClonePreviewLoading(false);
                                }
                              }}
                              className={`px-4 py-2 rounded-xl text-xs font-semibold cursor-pointer shrink-0 disabled:opacity-50 ${btnPrimary}`}
                            >
                              {!clonePreviewLoading && <InlineIcon icon={Play} size={12} />}
                              {clonePreviewLoading ? "Synthèse GPU…" : "Synthétiser & Écouter"}
                            </button>
                          </div>
                        </div>
                      </div>
                    );
                  })()}
                </div>
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 1B: MODE PROMPT ARCHITECT (Dictée Orale -> Prompt IDE Structuré)
             ========================================================= */}
          {activeTab === "prompt_architect" && (
            <div className="max-w-6xl mx-auto space-y-5">
              {/* Clean Header & Compact Toolbar */}
              <div className={`p-4 border space-y-3.5 ${calloutLumen}`}>
                <div className="flex items-center justify-between gap-4 flex-wrap">
                  <div className="flex items-center gap-3">
                    <span className="w-9 h-9 rounded-2xl bg-[#efefc9]/20 border border-[#efefc9]/40 flex items-center justify-center text-[#efefc9] shrink-0">
                      <Sparkles className="w-4 h-4" />
                    </span>
                    <div>
                      <h2 className={`text-lg font-semibold tracking-tight ${textPrimary}`}>
                        {t("pa.title")}
                      </h2>
                      <p className={`text-xs ${textSecondary}`}>
                        {t("pa.subtitle")}
                      </p>
                    </div>
                  </div>

                  <div className="flex items-center gap-2 shrink-0 flex-wrap">
                    {history.length > 0 && (
                      <button
                        type="button"
                        onClick={() => {
                          const latest = history[0]?.polished_text || history[0]?.raw_text || "";
                          if (latest) {
                            setPaRawInput(latest);
                            transformInPromptArchitect(latest);
                          }
                        }}
                        className={`px-3 py-1.5 rounded-full text-xs font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                      >
                        <RotateCcw className="w-3.5 h-3.5 text-[#9fd9cf]" />
                        <span>{t("pa.importLast")}</span>
                      </button>
                    )}
                    <button
                      type="button"
                      onClick={async () => {
                        if (engineState === "listening") {
                          playSoundCue("stop");
                          await apiFetch("/api/dictation/stop", { method: "POST" });
                        } else {
                          playSoundCue("start");
                          await apiFetch("/api/dictation/toggle-handsfree", { method: "POST" });
                        }
                      }}
                      className={`px-3.5 py-1.5 rounded-full text-xs font-semibold flex items-center gap-2 cursor-pointer transition ${
                        engineState === "listening"
                          ? "bg-[#d9381e] hover:bg-[#b82e18] text-white"
                          : btnPrimary
                      }`}
                    >
                      {engineState === "listening" ? (
                        <>
                          <Square className="w-3.5 h-3.5 fill-current" /> <span>{t("home.stopDictation")}</span>
                        </>
                      ) : (
                        <>
                          <Mic className="w-3.5 h-3.5" /> <span>{t("pa.dictatePrompt")}</span>
                        </>
                      )}
                    </button>
                  </div>
                </div>

                {/* Single Compact Controls Row: LLM Provider + Direct at Cursor + Vision Zone */}
                <div className={`p-3 rounded-2xl border flex items-center justify-between gap-3 flex-wrap ${bgSubtle}`}>
                  <div className="flex items-center gap-1.5 flex-wrap text-xs">
                    <span className={`font-medium mr-1 ${textSecondary}`}>{t("pa.activeLlm")}</span>
                    {[
                      { id: "deepseek", label: `DeepSeek V3 ${maskedKeys.DEEPSEEK_API_KEY?.configured ? "" : ""}` },
                      { id: "gemini", label: `Gemini 2.5 Flash ${maskedKeys.GEMINI_API_KEY?.configured ? "" : ""}` },
                      { id: "ollama", label: `Ollama (${settings.ollama_model || "qwen3.5:9b"})` },
                    ].map((prov) => {
                      const isSel = (settings.llm_provider || "gemini") === prov.id;
                      return (
                        <button
                          key={prov.id}
                          type="button"
                          onClick={async () => {
                            await handleUpdateSetting("llm_provider", prov.id);
                            if (paRawInput.trim()) {
                              transformInPromptArchitect(paRawInput, paTargetIde, paFormatStyle, prov.id);
                            }
                          }}
                          className={`px-2.5 py-1 rounded-full text-[11px] font-medium cursor-pointer transition border ${
                            isSel
                              ? "bg-[#68bdb0]/20 border-[#68bdb0]/60 text-[#9fd9cf] font-semibold"
                              : `${bgHoverRow} border-white/10 ${textSecondary}`
                          }`}
                        >
                          {prov.label}
                        </button>
                      );
                    })}
                    <button
                      type="button"
                      onClick={() => {
                        setSettingsSection("account");
                        setActiveTab("settings");
                      }}
                      className={`px-2.5 py-1 rounded-full text-[11px] flex items-center gap-1 cursor-pointer ${btnSecondary}`}
                    >
                      <KeyRound className="w-3 h-3 text-[#efefc9]" />
                      <span>{t("pa.apiKeysBtn")}</span>
                    </button>
                  </div>

                  <div className="flex items-center gap-3 flex-wrap">
                    <label className={`flex items-center gap-2 text-xs cursor-pointer select-none ${textPrimary}`}>
                      <input
                        type="checkbox"
                        checked={Boolean(settings.direct_prompt_architect_mode)}
                        onChange={(e) => handleUpdateSetting("direct_prompt_architect_mode", e.target.checked)}
                        className="w-3.5 h-3.5 rounded cursor-pointer"
                      />
                      <span>
                        {t("pa.directCursor", {
                          shortcut: shortcutLabel(settings.shortcut_prompt_architect || "Alt+Shift+A"),
                        })}
                      </span>
                    </label>

                    <button
                      type="button"
                      onClick={async () => {
                        await apiFetch("/api/vision-aware/toggle", { method: "POST" });
                      }}
                      className="px-3 py-1 rounded-full text-[11px] font-semibold bg-sky-400/20 hover:bg-sky-400/30 border border-sky-400/45 text-sky-200 flex items-center gap-1.5 cursor-pointer transition"
                    >
                      <span>
                        <InlineIcon icon={Eye} size={12} />{t("pa.visionZone", { shortcut: shortcutLabel(settings.shortcut_vision_aware || "Alt+!") })}
                      </span>
                    </button>
                  </div>
                </div>

                {lastVisionCapture?.vision_capture && (
                  <div className={`p-3 rounded-xl border grid grid-cols-12 gap-3 items-start ${bgCard}`}>
                    {lastVisionCapture.vision_capture.image_url && (
                      <div className="col-span-4">
                        <img
                          src={`${ENGINE_HTTP}${lastVisionCapture.vision_capture.image_url}`}
                          alt="Vision Capture"
                          className="w-full max-h-32 object-contain rounded-lg border border-white/15 bg-black/50"
                        />
                      </div>
                    )}
                    <div className={lastVisionCapture.vision_capture.image_url ? "col-span-8" : "col-span-12"}>
                      <div className={`p-2.5 rounded-lg border font-mono text-[11px] max-h-28 overflow-y-auto whitespace-pre-wrap select-text ${bgSubtle} ${textPrimary}`}>
                        {lastVisionCapture.vision_capture.ocr_text || "(Vision LLM)"}
                      </div>
                    </div>
                  </div>
                )}

                {/* Target IDE & 6 Specialized Prompt Styles Selectors */}
                <div className="space-y-2.5 pt-1">
                  <div className="flex items-center justify-between gap-4 flex-wrap">
                    <div className="flex items-center gap-2 flex-wrap">
                      <span className={`text-[11px] font-medium ${textSecondary}`}>IDE Cible :</span>
                      {[
                        { id: "antigravity", label: "Antigravity", icon: Rocket },
                        { id: "claude_code", label: "Claude Code", icon: Bot },
                        { id: "cursor", label: "Cursor / Universel" },
                      ].map((ide) => (
                        <button
                          key={ide.id}
                          type="button"
                          onClick={() => {
                            const nextIde = ide.id as "antigravity" | "claude_code" | "cursor";
                            setPaTargetIde(nextIde);
                            handleUpdateSetting("prompt_architect_default_ide", nextIde);
                            if (paRawInput.trim()) {
                              transformInPromptArchitect(paRawInput, nextIde, paFormatStyle);
                            }
                          }}
                          className={`px-3 py-1.5 rounded-full text-xs font-medium cursor-pointer transition ${
                            paTargetIde === ide.id ? btnPrimary : btnSecondary
                          }`}
                        >
                          {ide.icon && <InlineIcon icon={ide.icon} size={12} />}
                          {ide.label}
                        </button>
                      ))}
                    </div>
                  </div>

                  <div className="flex items-center gap-1.5 flex-wrap">
                    <span className={`text-[11px] font-medium mr-1 ${textSecondary}`}>
                      Style de Prompt (6 modes) :
                    </span>
                    {[
                      { id: "structured", label: "Structuré (Contexte + Tirets)", icon: Ruler },
                      { id: "bug_fix", label: "Debug & Correctif", icon: Bug },
                      { id: "feature_spec", label: "Nouvelle Feature", icon: Sparkles },
                      { id: "refactoring", label: "Refactoring & Perf", icon: Wrench },
                      { id: "checklist", label: "Checklist directe (- )", icon: ListChecks },
                      { id: "concise", label: "Dense & Concis", icon: Target },
                    ].map((st) => (
                      <button
                        key={st.id}
                        type="button"
                        onClick={() => {
                          const nextStyle = st.id as PromptStyleId;
                          setPaFormatStyle(nextStyle);
                          handleUpdateSetting("prompt_architect_default_style", nextStyle);
                          if (paRawInput.trim()) {
                            transformInPromptArchitect(paRawInput, paTargetIde, nextStyle);
                          }
                        }}
                        className={`px-3 py-1.5 rounded-full text-xs font-medium cursor-pointer transition ${
                          paFormatStyle === st.id ? btnPrimary : btnSecondary
                        }`}
                      >
                        <InlineIcon icon={st.icon} size={12} />
                        {st.label}
                      </button>
                    ))}
                  </div>
                </div>
              </div>

              {/* Side-by-Side Workspace: Oral Dictation Input (Left) -> Structured IDE Prompt (Right) */}
              <div className="grid grid-cols-12 gap-5">
                {/* Left Column: Raw / Oral Dictation Input + Recent Dictations Picker */}
                <div className={`col-span-6 p-5 border flex flex-col justify-between space-y-4 ${bgCard}`}>
                  <div className="space-y-3">
                    <div className="flex items-center justify-between">
                      <span className={`text-xs font-semibold uppercase tracking-wider ${textSecondary}`}>
                        1. Ta dictée à l'oral (brute ou modifiée)
                      </span>
                      {paRawInput && (
                        <button
                          type="button"
                          onClick={() => setPaRawInput("")}
                          className={`text-[11px] hover:underline cursor-pointer ${textMuted}`}
                        >
                          Vider
                        </button>
                      )}
                    </div>

                    <textarea
                      value={paRawInput}
                      onChange={(e) => setPaRawInput(e.target.value)}
                      rows={10}
                      placeholder="Dicte avec ton raccourci habituel ou colle ici une explication orale longue/confuse que tu veux restructurer en prompt parfait pour Antigravity ou Claude Code…"
                      className={`w-full p-3.5 rounded-2xl border text-[13px] leading-relaxed focus:outline-none ${bgSubtle} ${textPrimary}`}
                    />

                    <button
                      type="button"
                      onClick={() => transformInPromptArchitect()}
                      disabled={paLoading || !paRawInput.trim()}
                      className={`w-full py-2.5 px-4 rounded-xl text-xs font-semibold flex items-center justify-center gap-2 cursor-pointer transition disabled:opacity-50 ${btnPrimary}`}
                    >
                      <Sparkles className={`w-4 h-4 ${paLoading ? "animate-spin" : ""}`} />
                      <span>
                        {paLoading
                          ? "Restructuration par le LLM en cours…"
                          : "Restructurer en Prompt IDE (Antigravity / Claude Code)"}
                      </span>
                    </button>
                  </div>

                  {/* Quick picker from recent dictations */}
                  {history.length > 0 && (
                    <div className="pt-3 border-t border-white/10 space-y-2">
                      <div className={`text-[11px] font-medium ${textSecondary}`}>
                        Charger rapidement une de tes dernières dictées :
                      </div>
                      <div className="space-y-1.5 max-h-40 overflow-y-auto pr-1">
                        {history.slice(0, 5).map((h) => (
                          <div
                            key={h.id}
                            onClick={() => {
                              const txt = h.polished_text || h.raw_text || "";
                              setPaRawInput(txt);
                              transformInPromptArchitect(txt);
                            }}
                            className={`p-2 rounded-xl border text-[11.5px] truncate cursor-pointer transition ${bgSubtle} ${bgHoverRow} ${textPrimary}`}
                            title="Cliquer pour restructurer cette dictée"
                          >
                            <span className={`font-mono text-[10px] mr-2 ${textMuted}`}>
                              {new Date(h.timestamp_ms).toLocaleTimeString("fr-FR", {
                                hour: "2-digit",
                                minute: "2-digit",
                              })}
                            </span>
                            {h.polished_text}
                          </div>
                        ))}
                      </div>
                    </div>
                  )}
                </div>

                {/* Right Column: Structured Prompt Output Ready to Copy */}
                <div className={`col-span-6 p-5 border flex flex-col justify-between space-y-4 ${bgCard}`}>
                  <div className="space-y-3 flex-1 flex flex-col">
                    <div className="flex items-center justify-between gap-2 flex-wrap">
                      <span className={`text-xs font-semibold uppercase tracking-wider text-[#9fd9cf]`}>
                        2. Prompt restructuré prêt pour l'IDE
                      </span>
                      {paMeta && (
                        <span className={`text-[10.5px] px-2.5 py-0.5 rounded-full font-mono ${bgSubtle} ${textSecondary}`}>
                          {paMeta.provider} ({paMeta.model}) • {paMeta.latency_ms} ms
                        </span>
                      )}
                    </div>

                    <textarea
                      value={paStructuredOutput}
                      onChange={(e) => setPaStructuredOutput(e.target.value)}
                      rows={12}
                      placeholder="Clique sur « Restructurer en Prompt IDE » à gauche pour générer ici ton prompt structuré (avec Contexte, Spécifications en tirets - , et identifiants techniques en backticks)…"
                      className={`w-full flex-1 p-3.5 rounded-2xl border text-[13px] font-mono leading-relaxed focus:outline-none ${bgSubtle} ${textPrimary}`}
                    />

                    {paMeta?.workspace_terms && paMeta.workspace_terms.length > 0 && (
                      <div className="flex items-center gap-1.5 flex-wrap pt-1">
                        <span className={`text-[10px] ${textMuted}`}>Contexte Workspace injecté :</span>
                        {paMeta.workspace_terms.slice(0, 8).map((t, i) => (
                          <span
                            key={i}
                            className={`text-[10px] px-2 py-0.5 rounded-md font-mono ${bgSubtle} ${textSecondary}`}
                          >
                            {t}
                          </span>
                        ))}
                      </div>
                    )}
                  </div>

                  <div className="flex items-center gap-2 pt-2">
                    <button
                      type="button"
                      disabled={!paStructuredOutput.trim()}
                      onClick={async () => {
                        if (!paStructuredOutput.trim()) return;
                        await navigator.clipboard.writeText(paStructuredOutput);
                        setPaCopied(true);
                        setTimeout(() => setPaCopied(false), 2500);
                      }}
                      className={`flex-1 py-2.5 px-4 rounded-xl text-xs font-semibold flex items-center justify-center gap-2 cursor-pointer transition disabled:opacity-50 ${btnPrimary}`}
                    >
                      {paCopied ? (
                        <>
                          <Check className="w-4 h-4 text-emerald-600" /> Prompt copié dans le presse-papier !
                        </>
                      ) : (
                        <>
                          <Copy className="w-4 h-4" /> Copier le Prompt restructuré
                        </>
                      )}
                    </button>
                  </div>
                </div>
              </div>

              {/* =========================================================
                  PANIER DE CONTEXTE MULTI-BLOCS (`Alt+Shift+!`)
                 ========================================================= */}
              <div className={`p-5 border space-y-3.5 ${bgCard}`}>
                <div className="flex items-center justify-between gap-3 flex-wrap">
                  <div>
                    <div className="flex items-center gap-2">
                      <span className="text-xs font-semibold text-[#9fd9cf]">
                        <InlineIcon icon={ClipboardList} />Panier de Contexte Multi-Blocs ({shortcutLabel(settings.shortcut_context_basket || "Alt+Shift+!")})
                      </span>
                      <span className="text-[10.5px] px-2 py-0.5 rounded-full bg-[#68bdb0]/20 text-[#9fd9cf] border border-[#68bdb0]/35 font-mono">
                        {contextBasket.length} bloc{contextBasket.length > 1 ? "s" : ""} accumulé{contextBasket.length > 1 ? "s" : ""}
                      </span>
                    </div>
                    <p className={`text-[11px] mt-0.5 ${textSecondary}`}>
                      Sélectionne un bout de code dans VS Code, puis un log dans ton terminal ou une doc dans Chrome en appuyant sur{" "}
                      <kbd className="px-1.5 py-0.5 rounded bg-white/10 font-mono text-[10.5px]">
                        {shortcutLabel(settings.shortcut_context_basket || "Alt+Shift+!")}
                      </kbd>{" "}
                      (ou dis <em>« Ajoute au panier »</em>). Tous les blocs sont automatiquement tissés dans ton prochain Prompt Architect !
                    </p>
                  </div>
                  <div className="flex items-center gap-2">
                    <button
                      type="button"
                      onClick={() => handleAddContextBasketItem(true)}
                      className={`px-3 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                    >
                      <Plus className="w-3.5 h-3.5 text-[#9fd9cf]" />
                      Capturer la sélection / presse-papier
                    </button>
                    {contextBasket.length > 0 && (
                      <button
                        type="button"
                        onClick={handleClearContextBasket}
                        className="px-3 py-1.5 rounded-xl text-xs font-medium bg-[#ef5350]/15 hover:bg-[#ef5350]/25 text-[#ff8a80] border border-[#ef5350]/30 cursor-pointer transition"
                      >
                        Vider le panier ({contextBasket.length})
                      </button>
                    )}
                  </div>
                </div>

                {/* Add manual block to Context Basket */}
                <div className="flex items-center gap-2">
                  <input
                    type="text"
                    value={newBasketLabel}
                    onChange={(e) => setNewBasketLabel(e.target.value)}
                    placeholder="Source / Label (ex: Terminal Log, api.ts)…"
                    className={`w-48 px-3 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                  />
                  <input
                    type="text"
                    value={newBasketText}
                    onChange={(e) => setNewBasketText(e.target.value)}
                    placeholder="Colle ou saisis un bloc de contexte supplémentaire à inclure dans le prompt…"
                    className={`flex-1 px-3 py-2 rounded-xl border text-xs font-mono focus:outline-none ${bgSubtle} ${textPrimary}`}
                  />
                  <button
                    type="button"
                    disabled={!newBasketText.trim()}
                    onClick={() => handleAddContextBasketItem(false)}
                    className={`px-3.5 py-2 rounded-xl text-xs font-semibold cursor-pointer disabled:opacity-40 ${btnPrimary}`}
                  >
                    + Ajouter au panier
                  </button>
                </div>

                {contextBasket.length > 0 && (
                  <div className="grid grid-cols-2 gap-2.5 pt-1">
                    {contextBasket.map((blk, bi) => (
                      <div
                        key={blk.id}
                        className={`p-3 rounded-xl border space-y-1.5 ${bgSubtle}`}
                      >
                        <div className="flex items-center justify-between gap-2">
                          <span className="text-[11px] font-semibold text-[#efefc9] truncate">
                            #{bi + 1} • {blk.label || blk.app_name || "Contexte"}
                          </span>
                          <button
                            type="button"
                            onClick={() => handleDeleteContextBasketItem(blk.id)}
                            className={`text-xs hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                            title="Retirer ce bloc du panier"
                          >
                            ×
                          </button>
                        </div>
                        <pre className={`text-[11px] font-mono line-clamp-3 whitespace-pre-wrap leading-relaxed ${textSecondary}`}>
                          {blk.content || blk.text}
                        </pre>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            </div>
          )}

          {/* =========================================================
              TAB: MODE RÉPONSE E-MAIL INTELLIGENTE (`Alt+M`)
             ========================================================= */}
          {activeTab === "email_reply" && (
            <div className="max-w-6xl mx-auto space-y-5">
              {/* Clean Header & Actions */}
              <div className={`p-4 border ${calloutLumen}`}>
                <div className="flex items-center justify-between gap-4 flex-wrap">
                  <div className="flex items-center gap-3">
                    <span className="w-9 h-9 rounded-2xl bg-[#68bdb0]/20 border border-[#68bdb0]/40 flex items-center justify-center text-[#9fd9cf] shrink-0">
                      <Mail className="w-4 h-4" />
                    </span>
                    <div>
                      <h2 className={`text-lg font-semibold tracking-tight ${textPrimary}`}>
                        {t("email.title")}
                      </h2>
                      <p className={`text-xs ${textSecondary}`}>
                        {t("email.subtitle", {
                          shortcut: shortcutLabel(settings.shortcut_email_reply || "Alt+M"),
                        })}
                      </p>
                    </div>
                  </div>

                  <div className="flex items-center gap-2 flex-wrap">
                    <button
                      type="button"
                      onClick={() => {
                        (window.kaonaElectron as any)?.openReplyWindow?.({
                          email_text: emailSourceText,
                          sender_name: emailSenderName,
                          subject: emailSubject,
                          user_instructions: emailInstructions,
                          reply_body: emailGeneratedReply,
                          tone: emailTone,
                          reply_intent: emailIntent,
                        });
                      }}
                      className={`px-3 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                    >
                      <ExternalLink className="w-3.5 h-3.5 shrink-0" />
                      <span>{t("email.openPopup")}</span>
                    </button>
                    <button
                      type="button"
                      onClick={handleCaptureOpenEmail}
                      className={`px-3 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                    >
                      <Copy className="w-3.5 h-3.5 text-[#9fd9cf]" />
                      <span>{t("email.captureSelected")}</span>
                    </button>
                    <button
                      type="button"
                      onClick={handleStartEmailReplyDictation}
                      className={`px-3.5 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition ${btnPrimary}`}
                    >
                      <Mic className="w-3.5 h-3.5" />
                      <span>
                        {t("email.dictateReply", {
                          shortcut: shortcutLabel(settings.shortcut_email_reply || "Alt+M"),
                        })}
                      </span>
                    </button>
                  </div>
                </div>
              </div>

              {/* Tone & Quick Intent Selector Bar */}
              <div className={`p-4 border space-y-3 ${bgCard}`}>
                <div className="flex items-center justify-between gap-3 flex-wrap">
                  <div className="flex items-center gap-1.5 flex-wrap">
                    <span className={`text-xs font-semibold mr-1 ${textPrimary}`}><InlineIcon icon={Drama} />Ton de la réponse :</span>
                    {[
                      { id: "professional", label: "Pro & Cordial", icon: Briefcase },
                      { id: "concise", label: "Direct & Concis" },
                      { id: "friendly", label: "Chaleureux", icon: Handshake },
                      { id: "formal", label: "Formel / Administratif", icon: Landmark },
                      { id: "english", label: "In English", icon: Languages },
                    ].map((t) => (
                      <button
                        key={t.id}
                        type="button"
                        onClick={() => {
                          setEmailTone(t.id);
                          handleUpdateSetting("email_reply_default_tone", t.id);
                          if (emailSourceText.trim()) {
                            handleGenerateEmailReply(emailIntent, t.id, false);
                          }
                        }}
                        className={`px-3 py-1.5 rounded-full text-xs font-semibold cursor-pointer transition ${
                          emailTone === t.id ? btnPrimary : btnSecondary
                        }`}
                      >
                        {t.icon && <InlineIcon icon={t.icon} size={12} />}
                        {t.label}
                      </button>
                    ))}
                  </div>

                  <div className="flex items-center gap-3 flex-wrap">
                    <div className="flex items-center gap-1.5">
                      <span className={`text-xs font-semibold ${textPrimary}`}><InlineIcon icon={Brain} />Modèle IA :</span>
                      <KaonaSelect
                        value={emailSelectedModelId}
                        onChange={(e) => {
                          const newId = e.target.value;
                          setEmailSelectedModelId(newId);
                          if (emailSourceText.trim()) {
                            handleGenerateEmailReply(emailIntent, emailTone, false, newId);
                          }
                        }}
                        className={`px-2.5 py-1.5 rounded-xl text-xs font-medium outline-none cursor-pointer ${inputStyle}`}
                        title="Modèle IA selon les clés API renseignées dans les Paramètres"
                      >
                        {(emailAvailableModels.length > 0
                          ? emailAvailableModels
                          : [
                              {
                                id: "gemini:gemini-2.5-flash",
                                provider: "gemini",
                                model: "gemini-2.5-flash",
                                label: "Google Gemini 2.5 Flash (Clé Gemini)",
                              },
                              {
                                id: "ollama:qwen3.5:9b",
                                provider: "ollama",
                                model: "qwen3.5:9b",
                                label: "Ollama Local GPU (Sans clé API)",
                              },
                            ]
                        ).map((m) => (
                          <option key={m.id} value={m.id} className="bg-[#18191e] text-white">
                            {m.label}
                          </option>
                        ))}
                      </KaonaSelect>
                    </div>

                    <label className={`flex items-center gap-2 text-xs cursor-pointer select-none ${textSecondary}`}>
                      <input
                        type="checkbox"
                        checked={Boolean(settings.email_reply_auto_paste)}
                        onChange={(e) => handleUpdateSetting("email_reply_auto_paste", e.target.checked)}
                        className="w-3.5 h-3.5 rounded cursor-pointer"
                      />
                      <span>Coller automatiquement ({shortcutLabel(settings.shortcut_email_reply || "Alt+M")})</span>
                    </label>
                  </div>
                </div>

                <div className="flex items-center gap-1.5 flex-wrap pt-1 border-t border-white/[0.06]">
                  <span className={`text-xs font-semibold mr-1 ${textPrimary}`}>
                    Intentions rapides en 1 clic :
                  </span>
                  {[
                    { id: "auto", label: "Auto (selon consignes)", icon: Sparkles },
                    { id: "accept", label: "Accepter / Confirmer" },
                    { id: "schedule", label: "Proposer un créneau / Appel", icon: CalendarClock },
                    { id: "clarify", label: "Demander des précisions", icon: CircleHelp },
                    { id: "acknowledge", label: "Accuser bonne réception", icon: ThumbsUp },
                    { id: "decline", label: "Décliner poliment", icon: Ban },
                  ].map((it) => (
                    <button
                      key={it.id}
                      type="button"
                      onClick={() => {
                        setEmailIntent(it.id);
                        if (emailSourceText.trim()) {
                          handleGenerateEmailReply(it.id, emailTone, false);
                        }
                      }}
                      className={`px-2.5 py-1 rounded-full text-[11px] font-medium border cursor-pointer transition ${
                        emailIntent === it.id
                          ? "bg-[#68bdb0]/25 text-[#9fd9cf] border-[#68bdb0]/50 font-semibold"
                          : `${bgSubtle} ${textSecondary} hover:text-white`
                      }`}
                    >
                      {it.icon && <InlineIcon icon={it.icon} size={12} />}
                      {it.label}
                    </button>
                  ))}
                </div>
              </div>

              {/* Main 2-Column Email Studio */}
              <div className="grid grid-cols-12 gap-4 items-stretch">
                {/* Left Column: Incoming Email + Voice / Text Instructions */}
                <div className={`col-span-6 p-5 border flex flex-col justify-between space-y-4 ${bgCard}`}>
                  <div className="space-y-3">
                    <div className="flex items-center justify-between gap-2 flex-wrap">
                      <span className={`text-xs font-semibold uppercase tracking-wider ${textSecondary}`}>
                        {t("email.incoming", { shortcut: shortcutLabel(settings.shortcut_email_reply || "Alt+M") })}
                      </span>
                      {(capturedEmail?.mail_app || capturedEmail?.source_label) && (
                        <span className="text-[10.5px] px-2.5 py-0.5 rounded-full bg-white/10 text-[#9fd9cf] font-mono">
                          {capturedEmail.mail_app || capturedEmail.source_label}
                        </span>
                      )}
                    </div>

                    <div className="grid grid-cols-2 gap-2.5">
                      <div>
                        <label className={`block text-[10.5px] font-medium mb-1 ${textMuted}`}>
                          Expéditeur détecté (optionnel)
                        </label>
                        <input
                          type="text"
                          value={emailSenderName}
                          onChange={(e) => setEmailSenderName(e.target.value)}
                          placeholder="Ex: Camille, Marie, Client…"
                          className={`w-full px-3 py-1.5 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                        />
                      </div>
                      <div>
                        <label className={`block text-[10.5px] font-medium mb-1 ${textMuted}`}>
                          Objet du mail (optionnel)
                        </label>
                        <input
                          type="text"
                          value={emailSubject}
                          onChange={(e) => setEmailSubject(e.target.value)}
                          placeholder="Ex: Proposition commerciale / Réunion…"
                          className={`w-full px-3 py-1.5 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                        />
                      </div>
                    </div>

                    <textarea
                      value={emailSourceText}
                      onChange={(e) => setEmailSourceText(e.target.value)}
                      rows={8}
                      placeholder="Sélectionne un e-mail dans ton navigateur ou client mail et appuie sur Alt+M (ou clique sur « Capturer l'e-mail sélectionné » ci-dessus, ou colle le texte de l'e-mail ici)…"
                      className={`w-full p-3.5 rounded-2xl border text-xs leading-relaxed focus:outline-none ${bgSubtle} ${textPrimary}`}
                    />

                    <div>
                      <div className="flex items-center justify-between mb-1">
                        <label className={`text-[11px] font-semibold text-[#efefc9]`}>
                          <InlineIcon icon={Mic} size={12} />Tes consignes pour la réponse (optionnel — tu peux dicter ici)
                        </label>
                        <span className={`text-[10px] ${textMuted}`}>
                          Laisse vide pour une réponse automatique selon l'intention
                        </span>
                      </div>
                      <textarea
                        value={emailInstructions}
                        onChange={(e) => setEmailInstructions(e.target.value)}
                        rows={3}
                        placeholder="Ex: Dis-lui que je valide le devis, qu'on peut faire un point mardi à 15h sur Meet et remercie-le pour sa réactivité…"
                        className={`w-full p-3 rounded-xl border text-xs leading-relaxed focus:outline-none ${bgSubtle} ${textPrimary}`}
                      />
                    </div>
                  </div>

                  <div className="flex items-center gap-2 pt-1">
                    <button
                      type="button"
                      disabled={emailLoading || !emailSourceText.trim()}
                      onClick={() => handleGenerateEmailReply(emailIntent, emailTone, false)}
                      className={`flex-1 py-2.5 px-4 rounded-xl text-xs font-semibold flex items-center justify-center gap-2 cursor-pointer transition disabled:opacity-50 ${btnPrimary}`}
                    >
                      <Sparkles className={`w-4 h-4 ${emailLoading ? "animate-spin" : ""}`} />
                      <span>
                        {emailLoading ? "Rédaction de la réponse IA…" : "Générer la réponse à cet e-mail"}
                      </span>
                    </button>
                  </div>
                </div>

                {/* Right Column: Generated Reply Ready to Copy / Paste */}
                <div className={`col-span-6 p-5 border flex flex-col justify-between space-y-4 ${bgCard}`}>
                  <div className="space-y-3 flex-1 flex flex-col">
                    <div className="flex items-center justify-between gap-2 flex-wrap">
                      <span className="text-xs font-semibold uppercase tracking-wider text-[#9fd9cf]">
                        2. Réponse générée prête à envoyer
                      </span>
                      {emailMeta && (
                        <span className={`text-[10.5px] px-2.5 py-0.5 rounded-full font-mono ${bgSubtle} ${textSecondary}`}>
                          {emailMeta.provider} ({emailMeta.model}) • {emailMeta.latency_ms} ms
                        </span>
                      )}
                    </div>

                    <textarea
                      value={emailGeneratedReply}
                      onChange={(e) => setEmailGeneratedReply(e.target.value)}
                      rows={13}
                      placeholder="La réponse générée apparaîtra ici, prête à être collée dans Gmail, Outlook, ProtonMail ou Thunderbird…"
                      className={`w-full flex-1 p-3.5 rounded-2xl border text-[13px] leading-relaxed focus:outline-none ${bgSubtle} ${textPrimary}`}
                    />
                  </div>

                  <div className="flex items-center gap-2 pt-2">
                    <button
                      type="button"
                      disabled={!emailGeneratedReply.trim()}
                      onClick={() => handlePasteEmailReply(emailGeneratedReply)}
                      className="flex-1 py-2.5 px-4 rounded-xl text-xs font-semibold flex items-center justify-center gap-2 bg-[#68bdb0] hover:bg-[#7cd0c3] text-[#081311] cursor-pointer transition disabled:opacity-50"
                    >
                      {emailPasted ? (
                        <>
                          <Check className="w-4 h-4" /> Collé dans la messagerie !
                        </>
                      ) : (
                        <>
                          <Send className="w-4 h-4" /> Coller dans la messagerie
                        </>
                      )}
                    </button>
                    <button
                      type="button"
                      disabled={!emailGeneratedReply.trim()}
                      onClick={async () => {
                        if (!emailGeneratedReply.trim()) return;
                        await navigator.clipboard.writeText(emailGeneratedReply);
                        setEmailCopied(true);
                        setTimeout(() => setEmailCopied(false), 2200);
                      }}
                      className={`flex-1 py-2.5 px-4 rounded-xl text-xs font-semibold flex items-center justify-center gap-2 cursor-pointer transition disabled:opacity-50 ${btnPrimary}`}
                    >
                      {emailCopied ? (
                        <>
                          <Check className="w-4 h-4 text-emerald-600" /> Réponse copiée !
                        </>
                      ) : (
                        <>
                          <Copy className="w-4 h-4" /> Copier la réponse
                        </>
                      )}
                    </button>
                  </div>

                  {emailHistory.length > 0 && (
                    <div className="space-y-1.5 pt-2 border-t border-white/[0.06]">
                      <div className={`text-[11px] font-medium ${textSecondary}`}>
                        Réponses e-mail récentes (cliquer pour recharger) :
                      </div>
                      <div className="max-h-28 overflow-y-auto space-y-1 pr-1">
                        {emailHistory.slice(0, 5).map((item) => (
                          <div
                            key={item.id}
                            onClick={() => {
                              setEmailSourceText(item.email_text || "");
                              setEmailSenderName(item.sender_name || "");
                              setEmailSubject(item.suggested_subject || item.subject || "");
                              setEmailInstructions(item.user_instructions || item.reply_instructions || "");
                              setEmailGeneratedReply(item.reply_body || item.reply_text || "");
                            }}
                            className={`p-2 rounded-xl border text-[11px] cursor-pointer truncate flex items-center justify-between gap-2 ${bgSubtle} ${bgHoverRow} ${textPrimary}`}
                          >
                            <span className="truncate select-text">
                              <strong className="text-[#9fd9cf]">{item.sender_name || "E-mail"}</strong>
                              {(item.suggested_subject || item.subject)
                                ? ` — ${item.suggested_subject || item.subject}`
                                : ""}{" "}
                              : {item.reply_body || item.reply_text}
                            </span>
                            <span className={`text-[10px] font-mono shrink-0 ${textMuted}`}>{item.tone}</span>
                          </div>
                        ))}
                      </div>
                    </div>
                  )}
                </div>
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 2: IMPORT DEPUIS WISPR FLOW
             ========================================================= */}
          {activeTab === "wispr" && (
            <div className="max-w-4xl mx-auto space-y-6">
              <div className="flex items-center justify-between flex-wrap gap-4">
                <div>
                  <h2 className={`text-xl font-semibold ${textPrimary}`}>
                    Profil & Mémoire de ton compte Wispr Flow
                  </h2>
                  <p className={`text-xs mt-1 ${textSecondary}`}>
                    Extrait de <code className="px-1.5 py-0.5 rounded font-mono">%APPDATA%\Wispr Flow\flow.sqlite</code> et compilé dans Kaona Flow.
                  </p>
                </div>
                <button
                  onClick={handleImportWispr}
                  className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-2 cursor-pointer ${btnPrimary}`}
                >
                  <RefreshCw className="w-3.5 h-3.5" />
                  <span>Synchroniser depuis Wispr Flow</span>
                </button>
              </div>

              {importStatus && (
                <div className={`p-3 rounded-xl border text-xs font-medium ${calloutLumen}`}>
                  {importStatus}
                </div>
              )}

              <div className="grid grid-cols-4 gap-3">
                <div className={`p-4 rounded-2xl border ${bgCard}`}>
                  <div className={`text-xs ${textSecondary}`}>Palier compte Wispr</div>
                  <div className={`text-xl font-bold mt-1 ${textPrimary}`}>20 000+ mots</div>
                  <div className="text-[11px] text-[#68bdb0] mt-0.5">Historique SQLite actif</div>
                </div>
                <div className={`p-4 rounded-2xl border ${bgCard}`}>
                  <div className={`text-xs ${textSecondary}`}>Mots appris (Dictionary)</div>
                  <div className={`text-xl font-bold mt-1 ${textPrimary}`}>
                    {wisprProfile?.stats?.dictionary_count || 21} mots
                  </div>
                  <div className={`text-[11px] mt-0.5 ${textMuted}`}>Dont auto-appris (Kaona 42×)</div>
                </div>
                <div className={`p-4 rounded-2xl border ${bgCard}`}>
                  <div className={`text-xs ${textSecondary}`}>Corrections IA & Éditions</div>
                  <div className={`text-xl font-bold mt-1 ${textPrimary}`}>
                    {(wisprProfile?.ai_smart_corrections?.length || 12) +
                      (wisprProfile?.manual_edits?.length || 8)}{" "}
                    règles
                  </div>
                  <div className={`text-[11px] mt-0.5 ${textMuted}`}>Actives en &lt; 1 ms</div>
                </div>
                <div className={`p-4 rounded-2xl border ${bgCard}`}>
                  <div className={`text-xs ${textSecondary}`}>Banques VST & Contextes</div>
                  <div className={`text-xl font-bold mt-1 ${textPrimary}`}>
                    {(wisprProfile?.vst_and_sound_banks?.length || 22) +
                      (wisprProfile?.ax_context_entities?.length || 24)}{" "}
                    entités
                  </div>
                  <div className={`text-[11px] mt-0.5 ${textMuted}`}>Injectées dans Whisper GPU</div>
                </div>
              </div>

              <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
                <h3 className={`text-sm font-semibold ${textPrimary}`}>
                  1. Corrections phonétiques & Franglais extraites de tes dictées Wispr Flow
                </h3>
                <div className="grid grid-cols-2 gap-2.5">
                  {(wisprProfile?.ai_smart_corrections || []).map((c: any, idx: number) => (
                    <div
                      key={idx}
                      className={`p-3 rounded-xl border flex items-center justify-between gap-2 text-xs ${bgSubtle}`}
                    >
                      <div className="min-w-0">
                        <div className="flex items-center gap-1.5 flex-wrap">
                          <del className={textMuted}>{c.heard}</del>
                          <span className={textSecondary}>→</span>
                          <strong className={`font-semibold ${textPrimary}`}>{c.corrected}</strong>
                        </div>
                        <div className={`text-[10px] mt-0.5 ${textMuted}`}>{c.category}</div>
                      </div>
                      <span className="px-2 py-0.5 rounded bg-[#68bdb0]/20 text-[#68bdb0] text-[10px] font-medium shrink-0">
                        Actif
                      </span>
                    </div>
                  ))}
                </div>
              </div>

              <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
                <h3 className={`text-sm font-semibold ${textPrimary}`}>
                  2. Tes rectifications manuelles après dictée (`formattedText → editedText`)
                </h3>
                <div className="grid grid-cols-2 gap-2.5">
                  {(wisprProfile?.manual_edits || []).map((m: any, i: number) => (
                    <div key={i} className={`p-3 rounded-xl border text-xs space-y-1 ${bgSubtle}`}>
                      <div className={`text-[10px] font-medium ${textSecondary}`}>{m.app}</div>
                      <div className={`${textMuted} line-through`}>{m.before}</div>
                      <div className={`font-semibold ${textPrimary}`}>{m.after}</div>
                    </div>
                  ))}
                </div>
              </div>

              <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
                <h3 className={`text-sm font-semibold ${textPrimary}`}>
                  3. Mots de ton dictionnaire Wispr Flow ({wisprProfile?.dictionary_words?.length || 21})
                </h3>
                <div className="flex flex-wrap gap-2">
                  {(wisprProfile?.dictionary_words || []).map((w: any, i: number) => (
                    <span
                      key={i}
                      className={`px-2.5 py-1 rounded-lg border text-xs flex items-center gap-1.5 ${bgSubtle} ${textPrimary}`}
                    >
                      {w.observed_source ? (
                        <>
                          <del className={textMuted}>{w.observed_source}</del>
                          <span>→</span>
                          <strong>{w.word}</strong>
                        </>
                      ) : (
                        <strong>{w.word}</strong>
                      )}
                      {w.num_used > 0 && (
                        <span className={`text-[10px] px-1.5 py-0.2 rounded ${textSecondary}`}>
                          {w.num_used}×
                        </span>
                      )}
                    </span>
                  ))}
                </div>
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 2: MODE CONFÉRENCE & RÉUNIONS (Mode Compacté + Mode Entier)
             ========================================================= */}
          {activeTab === "conference" && (
            <div className="max-w-6xl mx-auto space-y-5">
              {/* Top Studio Header & Live Recording Bar */}
              <div className={`p-5 border space-y-4 ${calloutLumen}`}>
                <div className="flex items-start justify-between gap-4 flex-wrap">
                  <div className="space-y-1">
                    <div className="flex items-center gap-2.5">
                      <span className="w-8 h-8 rounded-2xl bg-[#68bdb0]/20 border border-[#68bdb0]/40 flex items-center justify-center text-[#9fd9cf]">
                        <Users className="w-4 h-4" />
                      </span>
                      <div>
                        <h2 className={`text-lg font-semibold tracking-tight ${textPrimary}`}>
                          {t("conf.title")}
                        </h2>
                        <p className={`text-xs ${textSecondary}`}>
                          {t("conf.subtitle")}
                        </p>
                      </div>
                    </div>
                  </div>

                  <div className="flex items-center gap-2.5">
                    <button
                      type="button"
                      onClick={() => setShowImportTranscriptModal((v) => !v)}
                      className={`px-3.5 py-2 rounded-full text-xs font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                    >
                      <FileText className="w-3.5 h-3.5 text-[#9fd9cf]" />
                      {showImportTranscriptModal ? "Fermer l'import" : "Coller / Compacter un échange"}
                    </button>

                    {engineState === "listening" && engineMode === "conference" ? (
                      <button
                        type="button"
                        onClick={handleStopConference}
                        title={t("conf.endHint")}
                        className="px-4 py-2 rounded-full text-xs font-semibold flex items-center gap-2 bg-[#d9381e] hover:bg-[#b82e18] text-white shadow-[0_0_24px_rgba(217,56,30,0.55)] cursor-pointer transition"
                      >
                        <Square className="w-3.5 h-3.5 fill-current" />
                        {t("conf.end")}
                      </button>
                    ) : (
                      <button
                        type="button"
                        onClick={handleStartConference}
                        className={`px-4 py-2 rounded-full text-xs font-semibold flex items-center gap-2 cursor-pointer transition ${btnPrimary}`}
                      >
                        <span className="w-2.5 h-2.5 rounded-full bg-[#ef5350] animate-pulse" />
                        Démarrer une conférence
                      </button>
                    )}
                  </div>
                </div>

                {/* Conference Setup Row: Title & Interlocuteurs */}
                <div className="grid grid-cols-12 gap-3 items-center pt-1">
                  <div className="col-span-5">
                    <label className={`block text-[10.5px] font-medium mb-1 ${textSecondary}`}>
                      Titre ou sujet de la conférence (auto-généré si laissé vide)
                    </label>
                    <input
                      type="text"
                      value={confTitleInput}
                      onChange={(e) => setConfTitleInput(e.target.value)}
                      placeholder="Ex: Point Architecture Uppwind Studio & Kaona Flow…"
                      className={`w-full px-3.5 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                    />
                  </div>

                  <div className="col-span-7">
                    <label className={`block text-[10.5px] font-medium mb-1 ${textSecondary}`}>
                      Interlocuteurs de la conférence (détection vocale F0 automatique + attribution en 1 clic)
                    </label>
                    <div className="flex items-center gap-1.5 flex-wrap">
                      {confParticipantsInput.map((sp) => (
                        <span
                          key={sp}
                          className={`inline-flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-medium border ${bgSubtle} ${textPrimary}`}
                        >
                          <span className="w-2 h-2 rounded-full bg-[#68bdb0]" />
                          {sp}
                          {confParticipantsInput.length > 1 && (
                            <button
                              type="button"
                              onClick={() => handleRemoveParticipantInput(sp)}
                              className={`ml-0.5 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                              title="Retirer cet interlocuteur"
                            >
                              ×
                            </button>
                          )}
                        </span>
                      ))}
                      <form onSubmit={handleAddParticipantInput} className="inline-flex items-center gap-1">
                        <input
                          type="text"
                          value={newParticipantDraft}
                          onChange={(e) => setNewParticipantDraft(e.target.value)}
                          placeholder="+ Ajouter (ex: Alex)…"
                          className={`w-36 px-2.5 py-1.5 rounded-full border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                        />
                        <button
                          type="submit"
                          className={`px-2.5 py-1.5 rounded-full text-xs font-medium cursor-pointer ${btnSecondary}`}
                        >
                          <Plus className="w-3.5 h-3.5" />
                        </button>
                      </form>
                    </div>
                  </div>
                </div>

                {/* WASAPI Loopback Dual-Channel System Audio Capture + Live Translation Bar */}
                <div className={`px-3.5 py-2.5 rounded-xl border flex items-center justify-between gap-3 flex-wrap ${bgSubtle}`}>
                  <label className={`flex items-center gap-2.5 text-xs cursor-pointer select-none ${textPrimary}`}>
                    <input
                      type="checkbox"
                      checked={settings.conference_capture_system_audio !== false}
                      onChange={(e) => handleUpdateSetting("conference_capture_system_audio", e.target.checked)}
                      className="w-4 h-4 rounded cursor-pointer"
                    />
                    <span className="font-semibold text-[#9fd9cf]">
                      <InlineIcon icon={Headphones} />Capture Audio Système ({osText("WASAPI Loopback — Casque + Micro en double canal", "ScreenCaptureKit / BlackHole — Casque + Micro en double canal", "PipeWire Monitor — Casque + Micro en double canal")})
                    </span>
                  </label>
                  <div className="flex items-center gap-3 flex-wrap">
                    <div className="flex items-center gap-1.5 text-[11px]">
                      <span className={textSecondary}><InlineIcon icon={Languages} size={12} />Traduction en direct si autre langue :</span>
                      <KaonaSelect
                        value={settings.conference_live_translate_to || "fr"}
                        onChange={(e) =>
                          handleUpdateSetting("conference_live_translate_to", e.target.value)
                        }
                        className={`px-2.5 py-1 rounded-lg border text-[11px] font-medium ${bgCard} ${textPrimary}`}
                      >
                        <option value="fr">FR · Traduire vers le Français (+ Original)</option>
                        <option value="en">EN · Traduire vers l'Anglais (+ Original)</option>
                        <option value="es">ES · Traduire vers l'Espagnol (+ Original)</option>
                        <option value="de">DE · Traduire vers l'Allemand (+ Original)</option>
                        <option value="off">Désactivé (Version Originale seule)</option>
                      </KaonaSelect>
                    </div>
                    <span className={`text-[11px] font-mono ${textSecondary}`}>
                      Canal 1 = <strong>{confParticipantsInput[0] || "Vous"}</strong> • Canal 2 ={" "}
                      <strong>{confParticipantsInput[1] || "Interlocuteur 2"}</strong>
                    </span>
                  </div>
                </div>

                {/* Voiceprint Memory Bar (Inter-Conference Acoustic Speaker Recognition) */}
                {voiceprints.length > 0 && (
                  <div className={`px-3.5 py-2 rounded-xl border flex items-center justify-between gap-2 flex-wrap ${bgSubtle}`}>
                    <div className="flex items-center gap-1.5 flex-wrap">
                      <span className="text-[11px] font-semibold text-[#9fd9cf]">
                        <InlineIcon icon={Fingerprint} size={12} />Empreintes Vocales Mémorisées ({voiceprints.length}) :
                      </span>
                      {voiceprints.map((vp) => (
                        <span
                          key={vp.speaker_name}
                          className={`inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-[10.5px] font-medium border ${bgCard} ${textPrimary}`}
                          title={`Empreinte vocale : F0=${vp.f0_hz} Hz • Centroïde=${vp.centroid_hz} Hz (${vp.sample_count} échantillon(s))`}
                        >
                          <span className="w-1.5 h-1.5 rounded-full bg-emerald-400" />
                          <strong>{vp.speaker_name}</strong>
                          <span className={`font-mono text-[9.5px] ${textMuted}`}>{vp.f0_hz} Hz</span>
                          <button
                            type="button"
                            onClick={() => handleDeleteVoiceprint(vp.speaker_name)}
                            className={`ml-0.5 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                            title="Oublier cette empreinte vocale"
                          >
                            ×
                          </button>
                        </span>
                      ))}
                    </div>
                    <span className={`text-[10px] ${textMuted}`}>
                      Reconnues automatiquement lors des prochaines conférences
                    </span>
                  </div>
                )}

                {/* Live Recording Banner when Conference is active */}
                {engineState === "listening" && engineMode === "conference" && (
                  <div className="p-3.5 rounded-2xl border border-[#ef5350]/40 bg-[#ef5350]/10 flex items-center justify-between gap-4 flex-wrap">
                    <div className="flex items-center gap-3">
                      <span className="w-3 h-3 rounded-full bg-[#ef5350] animate-ping" />
                      <div>
                        <div className="text-xs font-semibold text-white">
                          Conférence en cours d'enregistrement et de transcription continue…
                        </div>
                        <div className="text-[11px] text-white/75">
                          Les segments sont transcrits et compactés en direct toutes les 5 à 10 secondes.
                        </div>
                      </div>
                    </div>

                    {/* Live Voice Bookmark (`Alt+B`) + Live Speaker Selector */}
                    <div className="flex items-center gap-2 flex-wrap">
                      <button
                        type="button"
                        onClick={() => handleAddConferenceBookmark()}
                        className="px-3.5 py-1.5 rounded-full text-[11.5px] font-bold bg-[#ffca28] hover:bg-[#ffd54f] text-[#141413] shadow-[0_0_16px_rgba(255,202,40,0.45)] cursor-pointer transition flex items-center gap-1.5"
                        title="Marquer ce moment comme Temps Fort (Raccourci : Alt+B ou bouton sur la pilule)"
                      >
                        <span><InlineIcon icon={Star} size={12} />{bookmarkFlash || `Temps Fort (${shortcutLabel(settings.shortcut_conference_bookmark || "Alt+B")})`}</span>
                      </button>

                      <span className="text-[11px] text-white/80 ml-1">Qui parle :</span>
                      <button
                        type="button"
                        onClick={() => handleSetLiveSpeaker(null)}
                        className={`px-3 py-1 rounded-full text-[11px] font-semibold cursor-pointer transition ${
                          liveActiveSpeaker === null
                            ? "bg-[#68bdb0] text-[#081311] shadow"
                            : "bg-white/10 text-white/80 hover:bg-white/20"
                        }`}
                      >
                        Auto (Voix F0)
                      </button>
                      {confParticipantsInput.map((sp) => (
                        <button
                          key={sp}
                          type="button"
                          onClick={() => handleSetLiveSpeaker(sp)}
                          className={`px-3 py-1 rounded-full text-[11px] font-semibold cursor-pointer transition ${
                            liveActiveSpeaker === sp
                              ? "bg-white text-[#0c0d10] shadow"
                              : "bg-white/10 text-white/80 hover:bg-white/20"
                          }`}
                        >
                          {sp}
                        </button>
                      ))}
                    </div>
                  </div>
                )}

                {/* Live transcript: selectable and copyable while the conference keeps recording */}
                {engineState === "listening" && engineMode === "conference" && (
                  <LiveConferenceTranscript
                    segments={recordingConference?.segments || []}
                    clockOf={(seg) =>
                      formatConferenceWallClock(recordingConference?.created_at, seg.start_sec, seg.clock_time) ||
                      formatSecMMSS(seg.start_sec)
                    }
                    textPrimary={textPrimary}
                    textMuted={textMuted}
                    bgSubtle={bgSubtle}
                    btnSecondary={btnSecondary}
                  />
                )}

                {/* Paste / Compact Raw Transcript Drawer */}
                {showImportTranscriptModal && (
                  <div className={`p-4 rounded-2xl border space-y-3.5 ${bgSubtle}`}>
                    <form onSubmit={handleCreateConferenceFromText} className="space-y-3">
                      <div className="flex items-center justify-between">
                        <span className={`text-xs font-semibold ${textPrimary}`}>
                          Coller une transcription texte (format libre ou « Nom : texte »)
                        </span>
                        <button
                          type="button"
                          onClick={() => setShowImportTranscriptModal(false)}
                          className={`text-xs cursor-pointer ${textMuted}`}
                        >
                          Fermer ×
                        </button>
                      </div>
                      <textarea
                        rows={4}
                        value={importTranscriptText}
                        onChange={(e) => setImportTranscriptText(e.target.value)}
                        placeholder={
                          "Intervenant 1 : On fait le point sur la feuille de route produit, on priorise la nouvelle interface.\nIntervenant 2 : Parfait, je m'occupe de finaliser les composants d'ici demain."
                        }
                        className={`w-full p-3 rounded-xl border text-xs leading-relaxed focus:outline-none ${bgCard} ${textPrimary}`}
                      />
                      <div className="flex justify-end gap-2">
                        <button
                          type="submit"
                          className={`px-4 py-2 rounded-full text-xs font-semibold flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
                        >
                          <Sparkles className="w-3.5 h-3.5" />
                          Générer le Mode Compacté & Mode Entier
                        </button>
                      </div>
                    </form>
                  </div>
                )}
              </div>

              {/* Main 2-Column Conference Explorer */}
              <div className="grid grid-cols-12 gap-4 items-start">
                {/* Left Column: Conferences List */}
                <div className="col-span-4 space-y-2.5 max-h-[68vh] overflow-y-auto pr-1">
                  {conferences.length === 0 ? (
                    <div className={`p-6 rounded-2xl border text-xs text-center ${bgCard} ${textSecondary}`}>
                      Aucune conférence enregistrée. Clique sur « Démarrer une conférence » ci-dessus.
                    </div>
                  ) : (
                    conferences.map((conf) => {
                      const isSelected = activeConference?.id === conf.id;
                      return (
                        <div
                          key={conf.id}
                          onClick={() => {
                            setActiveConferenceId(conf.id);
                            setConfSpeakerFilter("all");
                          }}
                          className={`p-4 rounded-2xl border transition cursor-pointer space-y-2 ${
                            isSelected ? calloutLumen : `${bgCard} ${bgHoverRow}`
                          }`}
                        >
                          <div className="flex items-start justify-between gap-2">
                            <div className="min-w-0 flex-1">
                              <div className="flex items-center gap-1.5">
                                {conf.status === "recording" && (
                                  <span className="w-2 h-2 rounded-full bg-[#ef5350] animate-ping shrink-0" />
                                )}
                                <div className={`text-xs font-semibold truncate ${textPrimary}`}>
                                  {conf.title}
                                </div>
                              </div>
                              <div className={`text-[10.5px] mt-0.5 flex items-center gap-1.5 flex-wrap ${textMuted}`}>
                                {conf.created_at && (
                                  <>
                                    <span className="font-mono text-[#9fd9cf]">
                                      <InlineIcon icon={Clock} size={12} />{formatConferenceWallClock(conf.created_at, 0)}
                                    </span>
                                    <span>•</span>
                                  </>
                                )}
                                <span>{formatSecMMSS(conf.duration_sec)}</span>
                                <span>•</span>
                                <span>{conf.word_count} mots</span>
                                <span>•</span>
                                <span>{(conf.segments || []).length} tours</span>
                              </div>
                            </div>
                            <button
                              type="button"
                              onClick={(e) => {
                                e.stopPropagation();
                                handleDeleteConference(conf.id);
                              }}
                              className={`p-1 rounded-lg hover:bg-[#c62828]/20 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                              title="Supprimer la conférence"
                            >
                              <Trash2 className="w-3.5 h-3.5" />
                            </button>
                          </div>

                          {/* Interlocutors Badges */}
                          <div className="flex items-center gap-1 flex-wrap">
                            {(conf.participants || []).map((p) => (
                              <span
                                key={p}
                                className={`text-[10px] px-2 py-0.5 rounded-full border ${bgSubtle} ${textSecondary}`}
                              >
                                {p}
                              </span>
                            ))}
                          </div>

                          {conf.compacted_data?.context_overview && (
                            <p className={`text-[11px] line-clamp-2 leading-relaxed ${textSecondary}`}>
                              {conf.compacted_data.context_overview}
                            </p>
                          )}
                        </div>
                      );
                    })
                  )}
                </div>

                {/* Right Column: Active Conference Detail (Mode Compacté / Mode Entier / Côte-à-Côte) */}
                <div className="col-span-8 space-y-4">
                  {activeConference ? (
                    <div className={`p-5 rounded-2xl border space-y-5 ${bgCard}`}>
                      {/* Conference Title, Speaker Rename Pills & Audio Player */}
                      <div className="space-y-3 border-b pb-4 border-white/[0.08]">
                        <div className="flex items-start justify-between gap-3 flex-wrap">
                          <div className="flex-1 min-w-[240px]">
                            <input
                              type="text"
                              key={activeConference.id + ":" + activeConference.title}
                              defaultValue={activeConference.title}
                              onBlur={(e) => handleRenameConferenceTitle(activeConference, e.target.value)}
                              onKeyDown={(e) => {
                                if (e.key === "Enter") {
                                  (e.target as HTMLInputElement).blur();
                                }
                              }}
                              className={`w-full text-base font-semibold bg-transparent border-b border-transparent hover:border-white/20 focus:border-[#68bdb0] focus:outline-none pb-0.5 ${textPrimary}`}
                              title="Cliquer pour renommer la conférence"
                            />
                            <div className={`text-[11px] mt-1 flex items-center gap-2.5 flex-wrap ${textMuted}`}>
                              {activeConference.created_at && (
                                <>
                                  <span className="font-mono text-[#9fd9cf]">
                                    <InlineIcon icon={Clock} size={12} />{formatConferenceWallClock(activeConference.created_at, 0)} →{" "}
                                    {formatConferenceWallClock(
                                      activeConference.created_at,
                                      activeConference.duration_sec || 0
                                    )}
                                  </span>
                                  <span>•</span>
                                </>
                              )}
                              <span>Durée : {formatSecMMSS(activeConference.duration_sec)}</span>
                              <span>•</span>
                              <span>{activeConference.word_count} mots transcrits</span>
                              <span>•</span>
                              <span>{(activeConference.segments || []).length} interventions</span>
                            </div>
                          </div>

                          {/* Mode Switcher Pill: Mode Compacté / Mode Entier / Côte-à-Côte */}
                          <div className={`p-1 rounded-full flex items-center gap-1 border ${bgSubtle}`}>
                            {[
                              { id: "compacted", label: "Mode Compacté", icon: Sparkles },
                              { id: "full", label: "Mode Entier", icon: ScrollText },
                              { id: "split", label: "Côte-à-Côte", icon: Columns2 },
                            ].map((m) => (
                              <button
                                key={m.id}
                                type="button"
                                onClick={() => setConfViewMode(m.id as "compacted" | "full" | "split")}
                                className={`px-3 py-1.5 rounded-full text-xs font-semibold cursor-pointer transition ${
                                  confViewMode === m.id
                                    ? btnPrimary
                                    : `${textSecondary} hover:text-white`
                                }`}
                              >
                                <InlineIcon icon={m.icon} size={12} />
                                {m.label}
                              </button>
                            ))}
                          </div>
                        </div>

                        {/* Interlocutors Bar (Click to Rename a Speaker across the entire conference) */}
                        <div className="flex items-center justify-between gap-3 flex-wrap">
                          <div className="flex items-center gap-1.5 flex-wrap">
                            <span className={`text-[11px] ${textMuted}`}>Interlocuteurs (clic pour renommer) :</span>
                            {(activeConference.participants || []).map((sp) =>
                              renamingSpeaker === sp ? (
                                <form
                                  key={sp}
                                  onSubmit={(e) => {
                                    e.preventDefault();
                                    handleRenameSpeakerInConference(activeConference, sp, renameSpeakerDraft);
                                  }}
                                  className="inline-flex items-center gap-1"
                                >
                                  <input
                                    type="text"
                                    autoFocus
                                    value={renameSpeakerDraft}
                                    onChange={(e) => setRenameSpeakerDraft(e.target.value)}
                                    onBlur={() =>
                                      handleRenameSpeakerInConference(activeConference, sp, renameSpeakerDraft)
                                    }
                                    className={`w-28 px-2.5 py-0.5 rounded-full border border-[#68bdb0] text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                                  />
                                </form>
                              ) : (
                                <button
                                  key={sp}
                                  type="button"
                                  onClick={() => {
                                    setRenamingSpeaker(sp);
                                    setRenameSpeakerDraft(sp);
                                  }}
                                  className={`px-2.5 py-1 rounded-full text-[11px] font-medium border flex items-center gap-1.5 cursor-pointer transition hover:border-[#68bdb0] ${bgSubtle} ${textPrimary}`}
                                  title="Cliquer pour renommer cet interlocuteur dans toute la conférence"
                                >
                                  <span className="w-1.5 h-1.5 rounded-full bg-[#68bdb0]" />
                                  {sp}
                                </button>
                              )
                            )}
                          </div>

                          {/* Copy & AI Enrichment Actions */}
                          <div className="flex items-center gap-1.5 flex-wrap">
                            <button
                              type="button"
                              onClick={() =>
                                copyConferenceText(activeConference.compacted_summary, "compacted")
                              }
                              className={`px-3 py-1.5 rounded-full text-[11px] font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                            >
                              {confCopiedBadge === "compacted" ? (
                                <>
                                  <Check className="w-3.5 h-3.5 text-[#81c784]" /> Compacté copié !
                                </>
                              ) : (
                                <>
                                  <Copy className="w-3.5 h-3.5" /> Copier Mode Compacté
                                </>
                              )}
                            </button>
                            <button
                              type="button"
                              onClick={() =>
                                copyConferenceText(activeConference.full_transcript, "full")
                              }
                              className={`px-3 py-1.5 rounded-full text-[11px] font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                            >
                              {confCopiedBadge === "full" ? (
                                <>
                                  <Check className="w-3.5 h-3.5 text-[#81c784]" /> Entier copié !
                                </>
                              ) : (
                                <>
                                  <Copy className="w-3.5 h-3.5" /> Copier Mode Entier
                                </>
                              )}
                            </button>
                            {activeConference.audio_path && (
                              <button
                                type="button"
                                disabled={enrichingConferenceId === activeConference.id}
                                onClick={() => handleReconstructConference(activeConference.id)}
                                className={`px-3 py-1.5 rounded-full text-[11px] font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                                title="Retranscrire et recompacter l'enregistrement audio complet"
                              >
                                <RefreshCw
                                  className={`w-3.5 h-3.5 text-[#9fd9cf] ${
                                    enrichingConferenceId === activeConference.id ? "animate-spin" : ""
                                  }`}
                                />
                                Retranscrire l'audio
                              </button>
                            )}
                            <button
                              type="button"
                              disabled={enrichingConferenceId === activeConference.id}
                              onClick={() => handleEnrichConference(activeConference.id)}
                              className={`px-3 py-1.5 rounded-full text-[11px] font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                              title="Affiner la synthèse compactée avec Gemini / IA"
                            >
                              <Sparkles
                                className={`w-3.5 h-3.5 text-[#efefc9] ${
                                  enrichingConferenceId === activeConference.id ? "animate-spin" : ""
                                }`}
                              />
                              {enrichingConferenceId === activeConference.id
                                ? "Synthèse IA…"
                                : "Affiner par IA"}
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                const srcText =
                                  activeConference.compacted_summary ||
                                  activeConference.full_transcript ||
                                  "";
                                if (!srcText) return;
                                setPaRawInput(srcText);
                                setActiveTab("prompt_architect");
                                transformInPromptArchitect(srcText);
                              }}
                              className={`px-3 py-1.5 rounded-full text-[11px] font-semibold flex items-center gap-1.5 cursor-pointer transition ${btnPrimary}`}
                              title="Envoyer la synthèse de cette conférence dans Prompt Architect pour générer un Prompt IDE prêt à coller"
                            >
                              <Zap className="w-3.5 h-3.5" />
                              Ouvrir dans Prompt Architect
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                setShowExportConfDrawer((prev) => !prev);
                                if (!showExportConfDrawer) {
                                  handleExportConference(activeConference.id, exportConfFormat, false);
                                }
                              }}
                              className="px-3 py-1.5 rounded-full text-[11px] font-semibold flex items-center gap-1.5 bg-[#efefc9] hover:bg-white text-[#141413] cursor-pointer transition shadow-sm"
                              title="Exporter la conférence en Markdown (.md), Texte (.txt), Sous-titres (.srt), CSV Excel (.csv), Rapport HTML/PDF (.html) ou JSON (.json)"
                            >
                              <FileText className="w-3.5 h-3.5" />
                              Exporter (8 formats)
                            </button>
                          </div>
                        </div>

                        {/* Smart Speaker Identification Suggestion Banner (Conversational & Acoustic Diarization) */}
                        {(activeConference.compacted_data?.speaker_suggestions || []).length > 0 && (
                          <div className="space-y-2 pt-1">
                            {(activeConference.compacted_data?.speaker_suggestions || []).map((sug) => {
                              const isEditingCustom = editingSuggestionId === sug.id;
                              return (
                                <div
                                  key={sug.id}
                                  className="p-3.5 rounded-2xl border border-[#efefc9]/45 bg-[#efefc9]/[0.08] flex items-center justify-between gap-3 flex-wrap shadow-sm"
                                >
                                  <div className="space-y-0.5 flex-1 min-w-[260px]">
                                    <div className="text-xs font-semibold text-[#efefc9] flex items-center gap-2 flex-wrap">
                                      <span>
                                        <InlineIcon icon={Lightbulb} size={12} />Interlocuteur détecté : s'agit-il de{" "}
                                        <strong className="text-white underline decoration-[#68bdb0]">
                                          {sug.suggested_name}
                                        </strong>{" "}
                                        (actuellement identifié comme « {sug.target_speaker} ») ?
                                      </span>
                                      <span className="text-[10px] px-2 py-0.5 rounded-full bg-[#68bdb0]/20 text-[#9fd9cf] border border-[#68bdb0]/35 font-mono">
                                        Confiance {Math.round((sug.confidence || 0.9) * 100)} %
                                      </span>
                                    </div>
                                    <div className={`text-[11px] ${textSecondary}`}>
                                      {sug.reason} —{" "}
                                      <span className="italic opacity-90">« {sug.evidence_quote} »</span>
                                    </div>
                                  </div>

                                  {isEditingCustom ? (
                                    <form
                                      onSubmit={(e) => {
                                        e.preventDefault();
                                        handleConfirmSpeakerSuggestion(
                                          activeConference.id,
                                          sug.target_speaker,
                                          editingSuggestionCustomName,
                                          sug.cluster_id
                                        );
                                      }}
                                      className="flex items-center gap-1.5"
                                    >
                                      <input
                                        type="text"
                                        autoFocus
                                        value={editingSuggestionCustomName}
                                        onChange={(e) => setEditingSuggestionCustomName(e.target.value)}
                                        placeholder="Prénom de l'interlocuteur…"
                                        className={`w-36 px-2.5 py-1 rounded-xl border border-[#efefc9] text-xs focus:outline-none ${bgCard} ${textPrimary}`}
                                      />
                                      <button
                                        type="submit"
                                        className="px-3 py-1 rounded-xl bg-[#efefc9] hover:bg-white text-[#141413] text-xs font-semibold cursor-pointer"
                                      >
                                        Valider
                                      </button>
                                      <button
                                        type="button"
                                        onClick={() => setEditingSuggestionId(null)}
                                        className={`px-2.5 py-1 rounded-xl text-xs cursor-pointer ${btnSecondary}`}
                                      >
                                        Annuler
                                      </button>
                                    </form>
                                  ) : (
                                    <div className="flex items-center gap-1.5 shrink-0">
                                      <button
                                        type="button"
                                        onClick={() =>
                                          handleConfirmSpeakerSuggestion(
                                            activeConference.id,
                                            sug.target_speaker,
                                            sug.suggested_name,
                                            sug.cluster_id
                                          )
                                        }
                                        className="px-3 py-1.5 rounded-xl bg-[#efefc9] hover:bg-white text-[#141413] text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition shadow-sm"
                                      >
                                        <Check className="w-3.5 h-3.5 text-emerald-700" />
                                        <span>Confirmer « {sug.suggested_name} »</span>
                                      </button>
                                      <button
                                        type="button"
                                        onClick={() => {
                                          setEditingSuggestionId(sug.id);
                                          setEditingSuggestionCustomName(sug.suggested_name);
                                        }}
                                        className={`px-2.5 py-1.5 rounded-xl text-xs font-medium cursor-pointer transition ${btnSecondary}`}
                                        title="Saisir un autre prénom pour cet interlocuteur"
                                      >
                                        <InlineIcon icon={Pencil} size={12} />Autre nom
                                      </button>
                                      <button
                                        type="button"
                                        onClick={() =>
                                          handleDismissSpeakerSuggestion(
                                            activeConference.id,
                                            sug.suggested_name,
                                            sug.target_speaker
                                          )
                                        }
                                        className="px-2.5 py-1.5 rounded-xl bg-white/8 hover:bg-white/15 text-xs text-[#9d9c98] hover:text-white cursor-pointer transition"
                                        title="Ignorer cette suggestion"
                                      >
                                        Ignorer
                                      </button>
                                    </div>
                                  )}
                                </div>
                              );
                            })}
                          </div>
                        )}

                        {/* Comprehensive 8-Format Conference Export Drawer */}
                        {showExportConfDrawer && (
                          <div className={`p-4 rounded-2xl border border-[#efefc9]/40 bg-[#efefc9]/[0.05] space-y-3.5`}>
                            <div className="flex items-center justify-between gap-2 flex-wrap">
                              <div>
                                <div className="text-xs font-semibold text-[#efefc9] flex items-center gap-2">
                                  <span><InlineIcon icon={Download} />Centre d'Export Multi-Formats de la Conférence</span>
                                  <span className="text-[10.5px] px-2 py-0.5 rounded-full bg-white/10 text-[#9fd9cf] font-mono">
                                    8 formats disponibles
                                  </span>
                                </div>
                                <div className={`text-[11px] ${textSecondary}`}>
                                  Choisis le format, les horodatages (<code className="font-mono">[MM:SS • HH:MM:SS]</code>) et le niveau de compactage à exporter ou copier.
                                </div>
                              </div>
                              <button
                                type="button"
                                onClick={() => setShowExportConfDrawer(false)}
                                className={`text-xs px-2.5 py-1 rounded-lg cursor-pointer ${btnSecondary}`}
                              >
                                Fermer ×
                              </button>
                            </div>

                            {/* 8 Format Selector Cards */}
                            <div className="grid grid-cols-4 gap-2">
                              {[
                                {
                                  id: "md_complete",
                                  ext: ".MD",
                                  title: "Markdown Complet",
                                  desc: "Mode Compacté + Transcription Entière horodatée",
                                },
                                {
                                  id: "md_compacted",
                                  ext: ".MD",
                                  title: "Markdown Compacté",
                                  desc: "Synthèse exécutive, points clés, par interlocuteur & actions",
                                },
                                {
                                  id: "txt_full",
                                  ext: ".TXT",
                                  title: "Texte Brut Horodaté",
                                  desc: "Transcription intégrale lisible partout avec timestamps",
                                },
                                {
                                  id: "txt_compacted",
                                  ext: ".TXT",
                                  title: "Texte Ultra-Compacté",
                                  desc: "Format dense prêt à coller (Slack / WhatsApp / Email / Notes)",
                                },
                                {
                                  id: "srt",
                                  ext: ".SRT",
                                  title: "Sous-titres Audio",
                                  desc: "Timecodes HH:MM:SS,mmm synchronisés avec le fichier WAV",
                                },
                                {
                                  id: "csv",
                                  ext: ".CSV",
                                  title: "Tableau CSV / Excel",
                                  desc: "Colonnes N°, MM:SS, Heure réelle, Interlocuteur, VO & Traduction",
                                },
                                {
                                  id: "html",
                                  ext: ".HTML",
                                  title: "Rapport HTML / PDF",
                                  desc: "Page autonome stylisée prête à ouvrir ou imprimer en PDF",
                                },
                                {
                                  id: "json",
                                  ext: ".JSON",
                                  title: "JSON Structuré",
                                  desc: "Métadonnées complètes, synthèse IA et segments horodatés",
                                },
                              ].map((fmt) => {
                                const isSel = exportConfFormat === fmt.id;
                                return (
                                  <button
                                    key={fmt.id}
                                    type="button"
                                    onClick={() =>
                                      handleExportConference(activeConference.id, fmt.id, false)
                                    }
                                    className={`p-2.5 rounded-xl border text-left transition cursor-pointer flex flex-col justify-between gap-1 ${
                                      isSel
                                        ? "border-[#efefc9] bg-[#efefc9]/15 text-white shadow-sm"
                                        : `${bgCard} ${bgHoverRow} ${textPrimary}`
                                    }`}
                                  >
                                    <div className="flex items-center justify-between gap-1">
                                      <span className="text-[11.5px] font-semibold truncate">
                                        {fmt.title}
                                      </span>
                                      <span className="text-[10px] px-1.5 py-0.5 rounded bg-white/10 font-mono text-[#efefc9] shrink-0">
                                        {fmt.ext}
                                      </span>
                                    </div>
                                    <div className={`text-[10px] leading-snug line-clamp-2 ${textSecondary}`}>
                                      {fmt.desc}
                                    </div>
                                  </button>
                                );
                              })}
                            </div>

                            {/* Export Customization Options */}
                            <div className={`p-3 rounded-xl border flex items-center justify-between gap-3 flex-wrap ${bgCard}`}>
                              <div className="flex items-center gap-4 flex-wrap text-xs">
                                <label className="flex items-center gap-1.5 cursor-pointer select-none">
                                  <input
                                    type="checkbox"
                                    checked={exportIncludeTimestamps}
                                    onChange={(e) => {
                                      setExportIncludeTimestamps(e.target.checked);
                                    }}
                                    className="w-3.5 h-3.5 rounded cursor-pointer"
                                  />
                                  <span>Horodatages (<code className="font-mono">[MM:SS • HH:MM:SS]</code>)</span>
                                </label>
                                <label className="flex items-center gap-1.5 cursor-pointer select-none">
                                  <input
                                    type="checkbox"
                                    checked={exportIncludeCompacted}
                                    onChange={(e) => setExportIncludeCompacted(e.target.checked)}
                                    className="w-3.5 h-3.5 rounded cursor-pointer"
                                  />
                                  <span>Inclure Mode Compacté</span>
                                </label>
                                <label className="flex items-center gap-1.5 cursor-pointer select-none">
                                  <input
                                    type="checkbox"
                                    checked={exportIncludeFull}
                                    onChange={(e) => setExportIncludeFull(e.target.checked)}
                                    className="w-3.5 h-3.5 rounded cursor-pointer"
                                  />
                                  <span>Inclure Mode Entier</span>
                                </label>
                                <KaonaSelect
                                  value={exportLangMode}
                                  onChange={(e) =>
                                    setExportLangMode(
                                      e.target.value as "bilingual" | "original" | "translated"
                                    )
                                  }
                                  className={`px-2.5 py-1 rounded-lg border text-[11px] ${bgSubtle} ${textPrimary}`}
                                >
                                  <option value="bilingual">Bilingue (Traduction + VO)</option>
                                  <option value="original">Version Originale uniquement</option>
                                  <option value="translated">Version Traduite uniquement</option>
                                </KaonaSelect>
                              </div>

                              <div className="flex items-center gap-2">
                                <button
                                  type="button"
                                  disabled={exportingConf}
                                  onClick={async () => {
                                    if (exportedConfResult?.content) {
                                      await navigator.clipboard.writeText(exportedConfResult.content);
                                      setExportCopied(true);
                                      setTimeout(() => setExportCopied(false), 2000);
                                    } else {
                                      await handleExportConference(
                                        activeConference.id,
                                        exportConfFormat,
                                        false
                                      );
                                    }
                                  }}
                                  className={`px-3 py-1.5 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                                >
                                  {exportCopied ? (
                                    <>
                                      <Check className="w-3.5 h-3.5 text-emerald-400" /> Copié !
                                    </>
                                  ) : (
                                    <>
                                      <Copy className="w-3.5 h-3.5" /> Copier l'export
                                    </>
                                  )}
                                </button>
                                <button
                                  type="button"
                                  disabled={exportingConf}
                                  onClick={(e) => {
                                    // s6·c4 — Export: the button works, then green with a drawn check (confirm).
                                    const confId = activeConference.id;
                                    void runKaonaConfirm(
                                      e.currentTarget,
                                      async () => {
                                        if (!(await handleExportConference(confId, exportConfFormat, true))) {
                                          throw new Error("export failed");
                                        }
                                      },
                                      { sound: true }
                                    );
                                  }}
                                  className="px-4 py-1.5 rounded-xl text-xs font-semibold bg-[#efefc9] hover:bg-white text-[#141413] flex items-center gap-1.5 cursor-pointer transition"
                                >
                                  <KaonaConfirmLabel>
                                    <Download className="w-3.5 h-3.5 shrink-0" />
                                    Télécharger ({exportedConfResult?.filename || exportConfFormat})
                                  </KaonaConfirmLabel>
                                </button>
                              </div>
                            </div>

                            {exportedConfResult && (
                              <div className="space-y-1">
                                <div className="flex items-center justify-between text-[10.5px] text-[#9fd9cf] font-mono">
                                  <span>Aperçu : {exportedConfResult.filename}</span>
                                  {exportedConfResult.saved_path && (
                                    <span>Sauvegardé dans : {exportedConfResult.saved_path}</span>
                                  )}
                                </div>
                                <textarea
                                  readOnly
                                  rows={6}
                                  value={exportedConfResult.content}
                                  className={`w-full p-3 rounded-xl border font-mono text-[11px] leading-relaxed select-text focus:outline-none ${bgCard} ${textPrimary}`}
                                />
                              </div>
                            )}
                          </div>
                        )}

                        {/* Language & Translation Switcher Bar: Version Originale ↔ Version Traduite ↔ Bilingue */}
                        <div className={`px-3.5 py-2.5 rounded-xl border flex items-center justify-between gap-3 flex-wrap ${bgSubtle}`}>
                          <div className="flex items-center gap-1.5 flex-wrap">
                            <span className={`text-[11px] font-medium mr-1 ${textSecondary}`}>
                              <InlineIcon icon={Languages} size={12} />Affichage linguistique :
                            </span>
                            {[
                              { id: "original", label: "Version Originale", icon: Globe },
                              { id: "translated", label: "Version Traduite", icon: Languages },
                              { id: "bilingual", label: "Bilingue (Original + Traduction)", icon: ArrowLeftRight },
                            ].map((lv) => (
                              <button
                                key={lv.id}
                                type="button"
                                onClick={() =>
                                  setConfLangView(lv.id as "original" | "translated" | "bilingual")
                                }
                                className={`px-2.5 py-1 rounded-full text-[11px] font-medium cursor-pointer transition ${
                                  confLangView === lv.id ? btnPrimary : btnSecondary
                                }`}
                              >
                                <InlineIcon icon={lv.icon} size={12} />
                                {lv.label}
                              </button>
                            ))}
                            {(activeConference.segments || []).some((s) => s.translated_text) && (
                              <span className="text-[10.5px] px-2 py-0.5 rounded-full bg-[#68bdb0]/15 text-[#9fd9cf] border border-[#68bdb0]/30 font-medium">
                                {(activeConference.segments || []).filter((s) => s.translated_text).length}{" "}
                                segment(s) traduit(s)
                              </span>
                            )}
                          </div>

                          <div className="flex items-center gap-1.5 flex-wrap">
                            <KaonaSelect
                              value={confTargetLang}
                              onChange={(e) => setConfTargetLang(e.target.value)}
                              className={`px-2.5 py-1 rounded-full border text-[11px] font-medium ${bgCard} ${textPrimary}`}
                            >
                              <option value="fr">FR · Traduire en Français</option>
                              <option value="en">EN · Traduire en Anglais</option>
                              <option value="es">ES · Traduire en Espagnol</option>
                              <option value="de">DE · Traduire en Allemand</option>
                            </KaonaSelect>
                            <button
                              type="button"
                              disabled={translatingConfId === activeConference.id}
                              onClick={() =>
                                handleTranslateConference(activeConference.id, confTargetLang)
                              }
                              className={`px-3 py-1 rounded-full text-[11px] font-semibold flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                              title="Traduire tous les segments et la synthèse de la conférence tout en conservant la version originale"
                            >
                              <RefreshCw
                                className={`w-3 h-3 text-[#9fd9cf] ${
                                  translatingConfId === activeConference.id ? "animate-spin" : ""
                                }`}
                              />
                              {translatingConfId === activeConference.id
                                ? "Traduction en cours…"
                                : "Traduire la conférence"}
                            </button>
                            {confTranslateError?.confId === activeConference.id && (
                              <span role="alert" className="basis-full text-[11px] text-red-400">
                                {confTranslateError.message}
                              </span>
                            )}
                          </div>
                        </div>

                        {/* Audio Player if conference was recorded from microphone */}
                        {activeConference.audio_path && (
                          <div className="pt-1">
                            <audio
                              ref={confAudioRef}
                              controls
                              src={`${ENGINE_HTTP}/${activeConference.audio_path}`}
                              className="w-full h-8 opacity-90"
                            />
                          </div>
                        )}

                        {/* Interactive Q&A / Chat with this Conference */}
                        <div className={`p-3.5 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                          <div className="flex items-center justify-between gap-2 flex-wrap">
                            <span className="text-xs font-semibold text-[#9fd9cf] flex items-center gap-1.5">
                              <MessageSquare className="w-3.5 h-3.5 shrink-0" />
                              Chat & Q&A instantané avec cette conférence (horodatages cliquables)
                            </span>
                            <div className="flex items-center gap-1.5 flex-wrap">
                              {[
                                {
                                  label: "Résumé 5 tirets",
                                  icon: ClipboardList,
                                  q: "Fais-moi un résumé exécutif de cette conférence en 5 tirets (- ) avec les horodatages clés.",
                                },
                                {
                                  label: "Actions & Décisions",
                                  icon: ListChecks,
                                  q: "Liste sous forme de tirets (- ) toutes les décisions prises et les actions à mener par interlocuteur avec leurs horodatages.",
                                },
                                {
                                  label: "Générer un Prompt IA",
                                  icon: Code2,
                                  q: "Rédige un prompt technique complet et structuré (avec contexte et liste à tirets) prêt à être donné à un agent de code IA à partir de ce qui a été décidé dans cette conférence.",
                                },
                                {
                                  label: "Message Récap (Slack / WhatsApp)",
                                  icon: MessageSquare,
                                  q: "Rédige un message récapitulatif court, clair et structuré avec des tirets prêt à être envoyé sur WhatsApp, Discord ou Slack aux participants.",
                                },
                              ].map((preset) => (
                                <button
                                  key={preset.label}
                                  type="button"
                                  disabled={askingConfQa}
                                  onClick={() => handleAskConferenceQuestion(activeConference.id, preset.q)}
                                  className={`px-2.5 py-1 rounded-full text-[10.5px] font-medium border cursor-pointer transition hover:border-[#68bdb0] ${bgCard} ${textSecondary}`}
                                >
                                  <InlineIcon icon={preset.icon} size={12} />
                                  {preset.label}
                                </button>
                              ))}
                            </div>
                          </div>

                          <form
                            onSubmit={(e) => {
                              e.preventDefault();
                              handleAskConferenceQuestion(activeConference.id);
                            }}
                            className="flex items-center gap-2"
                          >
                            <input
                              type="text"
                              value={confQaQuestion}
                              onChange={(e) => setConfQaQuestion(e.target.value)}
                              placeholder="Pose une question (ou dicte-la au curseur) : « Quelles décisions ont été prises ? », « Quels sont les points en suspens ? »…"
                              className={`flex-1 px-3.5 py-2 rounded-xl border text-xs focus:outline-none focus:border-[#68bdb0] ${bgCard} ${textPrimary}`}
                            />
                            <button
                              type="submit"
                              disabled={askingConfQa || !confQaQuestion.trim()}
                              className={`px-4 py-2 rounded-xl text-xs font-semibold cursor-pointer transition ${btnPrimary}`}
                            >
                              {askingConfQa ? "Analyse IA…" : "Demander"}
                            </button>
                          </form>

                          {/* Q&A Answers History for this Conference */}
                          {(confQaAnswers[activeConference.id] || []).length > 0 && (
                            <div className="space-y-2 pt-1 max-h-60 overflow-y-auto pr-1">
                              {(confQaAnswers[activeConference.id] || []).map((qa, qi) => (
                                <div
                                  key={qi}
                                  className={`p-3 rounded-xl border space-y-1.5 text-xs ${bgCard}`}
                                >
                                  <div className="flex items-center justify-between gap-2">
                                    <span className="font-semibold text-[#efefc9]">
                                      <InlineIcon icon={CircleHelp} size={12} />{qa.question}
                                    </span>
                                    <div className="flex items-center gap-2">
                                      <span className={`text-[10px] font-mono ${textMuted}`}>
                                        {qa.provider} • {qa.latency_ms} ms
                                      </span>
                                      <button
                                        type="button"
                                        onClick={() => copyConferenceText(qa.answer, "compacted")}
                                        className={`px-2 py-0.5 rounded-full text-[10px] border cursor-pointer ${btnSecondary}`}
                                      >
                                        Copier
                                      </button>
                                    </div>
                                  </div>
                                  <div
                                    className={`text-xs leading-relaxed whitespace-pre-wrap ${textPrimary}`}
                                  >
                                    {renderQaAnswerWithTimestamps(qa.answer)}
                                  </div>
                                </div>
                              ))}
                            </div>
                          )}
                        </div>
                      </div>

                      {/* NOTES HYBRIDES : vos notes brutes + Enrichissement IA horodaté */}
                      <div className={`p-4 rounded-2xl border space-y-3 ${bgCard}`}>
                        <div className="flex items-center justify-between gap-2 flex-wrap">
                          <div>
                            <div className={`text-xs font-semibold flex items-center gap-1.5 ${textPrimary}`}>
                              <FileText className="w-3.5 h-3.5 text-[#c4a8ff]" />
                              <span>Notes hybrides (vos notes + citations de la transcription)</span>
                            </div>
                            <div className={`text-[11px] mt-0.5 ${textSecondary}`}>
                              Notez vos points clés à la volée : l’IA garde votre structure et l’enrichit des citations exactes [MM:SS].
                            </div>
                          </div>
                          <div className="flex items-center gap-2">
                            {humanNotesSavedFlash && (
                              <span className="text-[11px] text-[#68bdb0] font-medium">Sauvegardé</span>
                            )}
                            <button
                              type="button"
                              onClick={() => handleSaveHumanNotes()}
                              disabled={savingHumanNotes}
                              className={`px-3 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnSecondary}`}
                            >
                              {savingHumanNotes ? "…" : "Sauvegarder"}
                            </button>
                            <button
                              type="button"
                              onClick={handleEnrichHybridNotes}
                              disabled={enrichingHybridNotes}
                              className={`px-3.5 py-1.5 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer disabled:opacity-45 ${btnPrimary}`}
                            >
                              {enrichingHybridNotes ? (
                                <>
                                  <RefreshCw className="w-3.5 h-3.5 animate-spin" />
                                  <span>Fusion IA…</span>
                                </>
                              ) : (
                                <>
                                  <Sparkles className="w-3.5 h-3.5" />
                                  <span>Fusionner mes notes + IA</span>
                                </>
                              )}
                            </button>
                          </div>
                        </div>

                        <textarea
                          rows={3}
                          value={confHumanNotesDraft}
                          onChange={(e) => setConfHumanNotesDraft(e.target.value)}
                          onBlur={() => {
                            if (confHumanNotesDraft !== (activeConference.human_notes || "")) {
                              handleSaveHumanNotes(confHumanNotesDraft);
                            }
                          }}
                          placeholder="• Budget validé à 24k€&#10;• Relancer l'équipe mobile vendredi&#10;• Point de vigilance latence API…"
                          className={`w-full p-3 rounded-xl border text-xs leading-relaxed focus:outline-none focus:border-[#c4a8ff]/50 ${bgSubtle} ${textPrimary}`}
                        />

                        {activeConference.granola_summary && (
                          <div className={`p-3.5 rounded-xl border space-y-2 ${calloutLumen}`}>
                            <div className="flex items-center justify-between gap-2">
                              <span className="text-xs font-semibold text-[#9fd9cf] flex items-center gap-1.5">
                                <Sparkles className="w-3.5 h-3.5" />
                                <span>Synthèse Hybride Structurée (Vos notes + Verbatim)</span>
                              </span>
                              <button
                                type="button"
                                onClick={() =>
                                  copyConferenceText(activeConference.granola_summary || "", "compacted")
                                }
                                className={`px-2.5 py-1 rounded-lg text-[11px] border cursor-pointer ${btnSecondary}`}
                              >
                                Copier
                              </button>
                            </div>
                            <div className={`text-xs leading-relaxed whitespace-pre-wrap ${textPrimary}`}>
                              {renderQaAnswerWithTimestamps(activeConference.granola_summary)}
                            </div>
                          </div>
                        )}
                      </div>

                      {/* CONTENT BODY: COMPACTED / FULL / SPLIT */}
                      <div
                        className={
                          confViewMode === "split"
                            ? "grid grid-cols-12 gap-4 items-start"
                            : "space-y-4"
                        }
                      >
                        {/* =================================================
                            PANE A: MODE COMPACTÉ (Grandes lignes & Contexte)
                           ================================================= */}
                        {(confViewMode === "compacted" || confViewMode === "split") && (
                          <div
                            className={`${
                              confViewMode === "split" ? "col-span-6" : "w-full"
                            } space-y-4 max-h-[58vh] overflow-y-auto pr-1`}
                          >
                            {/* 0. Moments Marqués / Temps Forts (`Alt+B` ou bouton sur la pilule) */}
                            <div className="p-4 rounded-2xl border border-[#ffca28]/35 bg-[#ffca28]/[0.07] space-y-2.5">
                              <div className="flex items-center justify-between gap-2 flex-wrap">
                                <span className="text-xs font-semibold text-[#ffca28] flex items-center gap-1.5">
                                  <Bookmark className="w-3.5 h-3.5 fill-current" />
                                  <span>
                                    Moments Marqués / Temps Forts (
                                    {(activeConference.compacted_data?.bookmarks || []).length})
                                  </span>
                                </span>
                                <div className="flex items-center gap-1.5">
                                  <input
                                    type="text"
                                    value={bookmarkNoteDraft}
                                    onChange={(e) => setBookmarkNoteDraft(e.target.value)}
                                    placeholder="Note du temps fort (optionnel)…"
                                    className={`w-48 px-2.5 py-1 rounded-lg border text-[11px] focus:outline-none ${bgCard} ${textPrimary}`}
                                  />
                                  <button
                                    type="button"
                                    onClick={() => handleAddConferenceBookmark()}
                                    className="px-3 py-1 rounded-lg bg-[#ffca28] hover:bg-[#ffd54f] text-[#141413] text-[11px] font-bold cursor-pointer transition"
                                  >
                                    + Marquer ({shortcutLabel(settings.shortcut_conference_bookmark || "Alt+B")})
                                  </button>
                                </div>
                              </div>

                              {(activeConference.compacted_data?.bookmarks || []).length === 0 ? (
                                <p className={`text-[11px] ${textSecondary}`}>
                                  Clique sur le bouton <strong>« Temps Fort »</strong> directement sur la pastille de conférence en direct (ou appuie sur{" "}
                                  <code className="font-mono">{shortcutLabel(settings.shortcut_conference_bookmark || "Alt+B")}</code>) pour épingler un moment clé avec son horodatage audio.
                                </p>
                              ) : (
                                <div className="space-y-1.5">
                                  {(activeConference.compacted_data?.bookmarks || []).map((bm) => (
                                    <div
                                      key={bm.id}
                                      className={`p-2.5 rounded-xl border flex items-start justify-between gap-2 text-xs ${bgCard}`}
                                    >
                                      <div className="space-y-0.5">
                                        <div className="flex items-center gap-2 flex-wrap">
                                          <button
                                            type="button"
                                            onClick={() =>
                                              seekConferenceAudioTo(
                                                bm.timestamp_sec ?? bm.offset_sec ?? 0
                                              )
                                            }
                                            className="px-2 py-0.5 rounded bg-[#ffca28]/20 hover:bg-[#ffca28]/35 text-[#ffca28] font-mono text-[10.5px] font-semibold cursor-pointer transition"
                                            title="Cliquer pour écouter ce moment dans l'enregistrement audio"
                                          >
                                            ▶ [
                                            {bm.timestamp_label ||
                                              bm.timestamp ||
                                              formatSecMMSS(bm.timestamp_sec ?? bm.offset_sec ?? 0)}
                                            ]
                                          </button>
                                          {(bm.created_at || bm.wall_clock) && (
                                            <span className={`text-[10px] font-mono ${textMuted}`}>
                                              <InlineIcon icon={Clock} size={11} />{bm.created_at || bm.wall_clock}
                                            </span>
                                          )}
                                          {bm.speaker && (
                                            <span className="text-[11px] font-semibold text-[#9fd9cf]">
                                              {bm.speaker}
                                            </span>
                                          )}
                                          {bm.note && (
                                            <span className="text-[11px] font-semibold text-[#efefc9]">
                                              — {bm.note}
                                            </span>
                                          )}
                                        </div>
                                        {bm.excerpt && (
                                          <div className={`text-[11px] italic ${textSecondary}`}>
                                            « {bm.excerpt} »
                                          </div>
                                        )}
                                      </div>
                                    </div>
                                  ))}
                                </div>
                              )}
                            </div>

                            {/* 1. Contexte & Cadre de la conférence */}
                            <div className={`p-4 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                              <div className="flex items-center justify-between gap-2">
                                <span className="text-xs font-semibold text-[#9fd9cf] flex items-center gap-1.5">
                                  <Compass className="w-3.5 h-3.5 shrink-0" />
                                  Contexte & Cadre de la conférence
                                </span>
                                {(activeConference.compacted_data?.topics || []).length > 0 && (
                                  <div className="flex items-center gap-1 flex-wrap">
                                    {(activeConference.compacted_data.topics || []).map((t) => (
                                      <span
                                        key={t}
                                        className="text-[10px] px-2 py-0.5 rounded-full bg-[#68bdb0]/15 text-[#9fd9cf] border border-[#68bdb0]/30 font-medium"
                                      >
                                        {t}
                                      </span>
                                    ))}
                                  </div>
                                )}
                              </div>
                              <p className={`text-xs leading-relaxed ${textPrimary}`}>
                                {activeConference.compacted_data?.context_overview ||
                                  "Aucun contexte extrait pour le moment."}
                              </p>
                            </div>

                            {/* 2. Grandes lignes & Points clés */}
                            {(activeConference.compacted_data?.key_points || []).length > 0 && (
                              <div className={`p-4 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                                <div className="text-xs font-semibold text-[#efefc9] flex items-center gap-1.5">
                                  <Pin className="w-3.5 h-3.5 shrink-0" />
                                  Grandes lignes & Points clés retenus
                                </div>
                                <ul className="space-y-2">
                                  {(activeConference.compacted_data.key_points || []).map((pt, i) => (
                                    <li
                                      key={i}
                                      className={`text-xs leading-relaxed flex items-start gap-2 ${textPrimary}`}
                                    >
                                      <span className="text-[#68bdb0] font-bold mt-0.5">•</span>
                                      <span>{pt}</span>
                                    </li>
                                  ))}
                                </ul>
                              </div>
                            )}

                            {/* 3. Positions & Synthèse par interlocuteur */}
                            {activeConference.compacted_data?.by_speaker &&
                              Object.keys(activeConference.compacted_data.by_speaker).length > 0 && (
                                <div className={`p-4 rounded-2xl border space-y-3 ${bgSubtle}`}>
                                  <div className="text-xs font-semibold text-[#9fd9cf] flex items-center gap-1.5">
                                    <Users className="w-3.5 h-3.5 shrink-0" />
                                    Synthèse par interlocuteur
                                  </div>
                                  <div className="grid grid-cols-1 gap-2.5">
                                    {Object.entries(activeConference.compacted_data.by_speaker).map(
                                      ([sp, bullets]) => {
                                        const st = (
                                          activeConference.compacted_data?.speaker_stats || []
                                        ).find((s) => s.speaker === sp);
                                        return (
                                          <div
                                            key={sp}
                                            className={`p-3 rounded-xl border space-y-1.5 ${bgCard}`}
                                          >
                                            <div className="flex items-center justify-between">
                                              <span className={`text-xs font-semibold ${textPrimary}`}>
                                                <InlineIcon icon={User} size={12} />{sp}
                                              </span>
                                              {st && (
                                                <span className={`text-[10.5px] ${textMuted}`}>
                                                  {st.turns} intervention{st.turns > 1 ? "s" : ""} •{" "}
                                                  {st.words} mots
                                                </span>
                                              )}
                                            </div>
                                            <ul className="space-y-1">
                                              {(bullets || []).map((b, bi) => (
                                                <li
                                                  key={bi}
                                                  className={`text-xs leading-relaxed flex items-start gap-1.5 ${textSecondary}`}
                                                >
                                                  <span className="text-[#9fd9cf]">▸</span>
                                                  <span>{b}</span>
                                                </li>
                                              ))}
                                            </ul>
                                          </div>
                                        );
                                      }
                                    )}
                                  </div>
                                </div>
                              )}

                            {/* 4. Décisions, Chantiers & Actions à suivre */}
                            {(activeConference.compacted_data?.action_items || []).length > 0 && (
                              <div className="p-4 rounded-2xl border border-[#81c784]/35 bg-[#2e7d32]/10 space-y-2">
                                <div className="text-xs font-semibold text-[#81c784] flex items-center gap-1.5">
                                  <ListChecks className="w-3.5 h-3.5 shrink-0" />
                                  Décisions, Chantiers & Actions à suivre
                                </div>
                                <ul className="space-y-1.5">
                                  {(activeConference.compacted_data.action_items || []).map(
                                    (act, ai) => (
                                      <li
                                        key={ai}
                                        className={`text-xs leading-relaxed flex items-start gap-2 ${textPrimary}`}
                                      >
                                        <CheckCircle2 className="w-3.5 h-3.5 text-[#81c784] shrink-0 mt-0.5" />
                                        <span>{act}</span>
                                      </li>
                                    )
                                  )}
                                </ul>
                              </div>
                            )}

                            {/* Translated Summary Card when available and confLangView !== "original" */}
                            {confLangView !== "original" &&
                              activeConference.compacted_data?.translated_summary && (
                                <div className="p-4 rounded-2xl border border-[#68bdb0]/40 bg-[#68bdb0]/10 space-y-2">
                                  <div className="flex items-center justify-between gap-2">
                                    <span className="text-xs font-semibold text-[#9fd9cf] flex items-center gap-1.5">
                                      <Languages className="w-3.5 h-3.5 shrink-0" />
                                      Synthèse traduite (
                                      {(
                                        activeConference.compacted_data?.translated_lang || "fr"
                                      ).toUpperCase()}
                                      )
                                    </span>
                                    <button
                                      type="button"
                                      onClick={() =>
                                        copyConferenceText(
                                          activeConference.compacted_data?.translated_summary || "",
                                          "compacted"
                                        )
                                      }
                                      className={`px-2.5 py-0.5 rounded-full text-[10.5px] border cursor-pointer ${btnSecondary}`}
                                    >
                                      Copier la synthèse traduite
                                    </button>
                                  </div>
                                  <div
                                    className={`text-xs leading-relaxed whitespace-pre-wrap ${textPrimary}`}
                                  >
                                    {activeConference.compacted_data.translated_summary}
                                  </div>
                                </div>
                              )}

                            {/* 5. Fil de la discussion compacté (sans hésitations ni redites) */}
                            {(activeConference.compacted_data?.compacted_turns || []).length > 0 && (
                              <div className={`p-4 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                                <div className="text-xs font-semibold text-[#9fd9cf] flex items-center justify-between">
                                  <span><InlineIcon icon={MessageSquare} />Fil de la discussion compacté</span>
                                  <span className={`text-[10.5px] font-normal ${textMuted}`}>
                                    Hésitations, auto-corrections et doublons nettoyés
                                  </span>
                                </div>
                                <div className="space-y-2">
                                  {(activeConference.compacted_data.compacted_turns || []).map(
                                    (turn, ti) => {
                                      const turnClock = formatConferenceWallClock(
                                        activeConference.created_at,
                                        turn.start_sec || 0,
                                        turn.clock_time
                                      );
                                      const hasTrans = Boolean(
                                        turn.translated_text && turn.translated_text !== turn.text
                                      );
                                      return (
                                        <div
                                          key={ti}
                                          className={`p-2.5 rounded-xl border text-xs leading-relaxed space-y-1 ${bgCard}`}
                                        >
                                          <div className="flex items-center justify-between gap-2 mb-0.5">
                                            <div className="flex items-center gap-1.5">
                                              <span className="font-semibold text-[#9fd9cf]">
                                                [{turn.speaker}]
                                              </span>
                                              {hasTrans && (
                                                <span className="text-[9.5px] px-1.5 py-0.5 rounded-full bg-[#68bdb0]/20 text-[#9fd9cf] border border-[#68bdb0]/35 font-mono">
                                                  {(turn.detected_lang || "ORIG").toUpperCase()} →{" "}
                                                  {(turn.translated_lang || "FR").toUpperCase()}
                                                </span>
                                              )}
                                            </div>
                                            {(turn.timestamp || turnClock) && (
                                              <button
                                                type="button"
                                                onClick={() => seekConferenceAudioTo(turn.start_sec || 0)}
                                                className={`text-[10.5px] font-mono px-2 py-0.5 rounded-full border cursor-pointer hover:border-[#68bdb0] hover:text-[#9fd9cf] transition ${bgSubtle} ${textMuted}`}
                                                title="Cliquer pour écouter ce passage dans l'enregistrement audio"
                                              >
                                                {turn.timestamp || formatSecMMSS(turn.start_sec || 0)}
                                                {turnClock ? ` • ${turnClock}` : ""}
                                              </button>
                                            )}
                                          </div>
                                          {confLangView === "translated" && hasTrans ? (
                                            <div className={textPrimary}>{turn.translated_text}</div>
                                          ) : confLangView === "bilingual" && hasTrans ? (
                                            <div className="space-y-1">
                                              <div className={textPrimary}>{turn.text}</div>
                                              <div className="pl-2.5 border-l-2 border-[#68bdb0]/60 text-[11.5px] text-[#9fd9cf]">
                                                <InlineIcon icon={Languages} size={12} />{turn.translated_text}
                                              </div>
                                            </div>
                                          ) : (
                                            <div className={textPrimary}>{turn.text}</div>
                                          )}
                                        </div>
                                      );
                                    }
                                  )}
                                </div>
                              </div>
                            )}
                          </div>
                        )}

                        {/* =================================================
                            PANE B: MODE ENTIER (Transcription intégrale)
                           ================================================= */}
                        {(confViewMode === "full" || confViewMode === "split") && (
                          <div
                            className={`${
                              confViewMode === "split" ? "col-span-6" : "w-full"
                            } space-y-3 max-h-[58vh] overflow-y-auto pr-1`}
                          >
                            {/* Speaker Filter & Search Bar */}
                            <div className="flex items-center justify-between gap-2 flex-wrap">
                              <div className="flex items-center gap-1.5 flex-wrap">
                                <button
                                  type="button"
                                  onClick={() => setConfSpeakerFilter("all")}
                                  className={`px-2.5 py-1 rounded-full text-[11px] font-medium cursor-pointer transition ${
                                    confSpeakerFilter === "all" ? btnPrimary : btnSecondary
                                  }`}
                                >
                                  Tous ({(activeConference.segments || []).length})
                                </button>
                                {(activeConference.participants || []).map((sp) => {
                                  const count = (activeConference.segments || []).filter(
                                    (s) => s.speaker === sp
                                  ).length;
                                  return (
                                    <button
                                      key={sp}
                                      type="button"
                                      onClick={() => setConfSpeakerFilter(sp)}
                                      className={`px-2.5 py-1 rounded-full text-[11px] font-medium cursor-pointer transition ${
                                        confSpeakerFilter === sp ? btnPrimary : btnSecondary
                                      }`}
                                    >
                                      {sp} ({count})
                                    </button>
                                  );
                                })}
                              </div>
                              <div className="flex items-center gap-2">
                                <input
                                  type="text"
                                  value={confSearchQuery}
                                  onChange={(e) => setConfSearchQuery(e.target.value)}
                                  placeholder="Rechercher un mot ou une heure (ex: 15:12)…"
                                  className={`w-56 px-2.5 py-1 rounded-full border text-[11px] focus:outline-none focus:border-[#68bdb0] ${bgSubtle} ${textPrimary}`}
                                />
                              </div>
                            </div>
                            <div className={`text-[10.5px] ${textMuted}`}>
                              Clic sur l'horodatage = écouter l'audio à cette heure précise • Clic sur le nom = changer l'interlocuteur • Clic sur le texte = modifier
                            </div>

                            {/* Full Chronological Segments */}
                            <div className="space-y-2">
                              {(activeConference.segments || [])
                                .filter((seg) =>
                                  confSpeakerFilter === "all"
                                    ? true
                                    : seg.speaker === confSpeakerFilter
                                )
                                .filter((seg) => {
                                  const q = confSearchQuery.trim().toLowerCase();
                                  if (!q) return true;
                                  const startClock = formatConferenceWallClock(
                                    activeConference.created_at,
                                    seg.start_sec,
                                    seg.clock_time
                                  );
                                  return (
                                    (seg.text || "").toLowerCase().includes(q) ||
                                    (seg.translated_text || "").toLowerCase().includes(q) ||
                                    (seg.speaker || "").toLowerCase().includes(q) ||
                                    formatSecMMSS(seg.start_sec).includes(q) ||
                                    (startClock || "").toLowerCase().includes(q)
                                  );
                                })
                                .map((seg) => {
                                  const startClock = formatConferenceWallClock(
                                    activeConference.created_at,
                                    seg.start_sec,
                                    seg.clock_time
                                  );
                                  const endClock = formatConferenceWallClock(
                                    activeConference.created_at,
                                    seg.end_sec,
                                    seg.end_clock_time
                                  );
                                  const hasTrans = Boolean(
                                    seg.translated_text && seg.translated_text !== seg.text
                                  );
                                  return (
                                  <div
                                    key={seg.id}
                                    className={`p-3.5 rounded-2xl border space-y-1.5 transition ${bgSubtle}`}
                                  >
                                    <div className="flex items-center justify-between gap-2 flex-wrap">
                                      <div className="flex items-center gap-2 flex-wrap">
                                        <button
                                          type="button"
                                          onClick={() =>
                                            handleCycleSegmentSpeaker(activeConference, seg.id)
                                          }
                                          className="px-2.5 py-0.5 rounded-full text-[11px] font-semibold bg-[#68bdb0]/20 text-[#9fd9cf] border border-[#68bdb0]/35 hover:bg-[#68bdb0]/30 cursor-pointer transition"
                                          title="Cliquer pour basculer l'interlocuteur de cette intervention"
                                        >
                                          {seg.speaker}
                                        </button>
                                        {hasTrans && (
                                          <span className="px-2 py-0.5 rounded-full text-[10px] font-mono bg-[#68bdb0]/15 text-[#9fd9cf] border border-[#68bdb0]/30">
                                            {(seg.detected_lang || "ORIG").toUpperCase()} →{" "}
                                            {(seg.translated_lang || "FR").toUpperCase()}
                                          </span>
                                        )}
                                        <button
                                          type="button"
                                          onClick={() => seekConferenceAudioTo(seg.start_sec)}
                                          className={`px-2 py-0.5 rounded-full border text-[10.5px] font-mono flex items-center gap-1.5 cursor-pointer hover:border-[#68bdb0] hover:text-[#9fd9cf] transition ${bgCard} ${textMuted}`}
                                          title="Cliquer pour écouter l'audio à cet instant exact"
                                        >
                                          <span>
                                            {formatSecMMSS(seg.start_sec)} → {formatSecMMSS(seg.end_sec)}
                                          </span>
                                          {startClock && (
                                            <>
                                              <span className="opacity-50">•</span>
                                              <span className="text-[#9fd9cf] font-semibold">
                                                <InlineIcon icon={Clock} size={12} />{startClock}
                                                {endClock && endClock !== startClock
                                                  ? ` → ${endClock}`
                                                  : ""}
                                              </span>
                                            </>
                                          )}
                                        </button>
                                      </div>

                                      <button
                                        type="button"
                                        onClick={() => {
                                          setEditingSegmentId(seg.id);
                                          setEditingSegmentText(seg.text);
                                        }}
                                        className={`text-[10.5px] hover:underline cursor-pointer ${textMuted}`}
                                      >
                                        Modifier
                                      </button>
                                    </div>

                                    {editingSegmentId === seg.id ? (
                                      <div className="space-y-2 pt-1">
                                        <textarea
                                          rows={3}
                                          value={editingSegmentText}
                                          onChange={(e) => setEditingSegmentText(e.target.value)}
                                          className={`w-full p-2.5 rounded-xl border text-xs leading-relaxed focus:outline-none ${bgCard} ${textPrimary}`}
                                        />
                                        <div className="flex justify-end gap-1.5">
                                          <button
                                            type="button"
                                            onClick={() => setEditingSegmentId(null)}
                                            className={`px-3 py-1 rounded-full text-[11px] cursor-pointer ${btnSecondary}`}
                                          >
                                            Annuler
                                          </button>
                                          <button
                                            type="button"
                                            onClick={() =>
                                              handleSaveSegmentEdit(activeConference, seg.id)
                                            }
                                            className={`px-3 py-1 rounded-full text-[11px] font-semibold cursor-pointer ${btnPrimary}`}
                                          >
                                            Enregistrer & Recompacter
                                          </button>
                                        </div>
                                      </div>
                                    ) : confLangView === "translated" && hasTrans ? (
                                      <p
                                        onClick={() => {
                                          setEditingSegmentId(seg.id);
                                          setEditingSegmentText(seg.text);
                                        }}
                                        className={`text-xs leading-relaxed cursor-text ${textPrimary}`}
                                      >
                                        {seg.translated_text}
                                      </p>
                                    ) : confLangView === "bilingual" && hasTrans ? (
                                      <div className="space-y-1.5">
                                        <p
                                          onClick={() => {
                                            setEditingSegmentId(seg.id);
                                            setEditingSegmentText(seg.text);
                                          }}
                                          className={`text-xs leading-relaxed cursor-text ${textPrimary}`}
                                        >
                                          {seg.text}
                                        </p>
                                        <div className="p-2 rounded-xl border border-[#68bdb0]/35 bg-[#68bdb0]/10 text-xs text-[#9fd9cf] leading-relaxed">
                                          <span className="font-semibold mr-1.5">
                                            <InlineIcon icon={Languages} size={12} />Traduction ({(seg.translated_lang || "FR").toUpperCase()}) :
                                          </span>
                                          <span>{seg.translated_text}</span>
                                        </div>
                                      </div>
                                    ) : (
                                      <p
                                        onClick={() => {
                                          setEditingSegmentId(seg.id);
                                          setEditingSegmentText(seg.text);
                                        }}
                                        className={`text-xs leading-relaxed cursor-text ${textPrimary}`}
                                      >
                                        {seg.text}
                                      </p>
                                    )}
                                  </div>
                                  );
                                })}
                            </div>
                          </div>
                        )}
                      </div>
                    </div>
                  ) : null}
                </div>
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 3: DICTIONARY
             ========================================================= */}
          {activeTab === "subtitles" && (
            <SubtitleStudioTab
              isDark={isDark}
              bgCard={bgCard}
              bgSubtle={bgSubtle}
              textPrimary={textPrimary}
              textSecondary={textSecondary}
              btnPrimary={btnPrimary}
              btnSecondary={btnSecondary}
            />
          )}

          {activeTab === "dictionary" && (
            <div className="max-w-4xl mx-auto space-y-6">
              <div className="flex items-start justify-between gap-3 flex-wrap">
                <div>
                  <h2 className={`text-xl font-semibold ${textPrimary}`}>{t("dict.title")}</h2>
                  <p className={`text-xs mt-1 ${textSecondary}`}>
                    {t("dict.subtitle")}
                  </p>
                </div>
                <div className="flex items-center gap-2 flex-wrap">
                  {dictIoFlash && (
                    <span className="text-xs font-medium text-emerald-300 px-2.5 py-1 rounded-full bg-emerald-500/15 border border-emerald-400/30">
                      {dictIoFlash}
                    </span>
                  )}
                  <input
                    ref={dictImportRef}
                    type="file"
                    accept=".csv,.json,.txt"
                    className="hidden"
                    onChange={handleImportDictionaryFile}
                  />
                  <button
                    type="button"
                    onClick={() => dictImportRef.current?.click()}
                    className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                  >
                    <Upload className="w-3.5 h-3.5" /> Importer CSV / JSON
                  </button>
                  <button
                    type="button"
                    onClick={() => handleExportDictionary("csv")}
                    className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                  >
                    <Download className="w-3.5 h-3.5" /> CSV
                  </button>
                  <button
                    type="button"
                    onClick={() => handleExportDictionary("json")}
                    className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                  >
                    <Download className="w-3.5 h-3.5" /> JSON
                  </button>
                </div>
              </div>

              <form
                onSubmit={handleAddDictionary}
                className={`p-4 rounded-2xl border grid grid-cols-12 gap-3 items-end ${bgCard}`}
              >
                <div className="col-span-4">
                  <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                    Mot propre ou forme mal reconnue (ex: « Kona »)
                  </label>
                  <input
                    type="text"
                    value={newWord}
                    onChange={(e) => setNewWord(e.target.value)}
                    placeholder="Ex: Kaona Flow, Kona, Synplant…"
                    className={`w-full px-3 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                  />
                </div>
                <div className="col-span-4">
                  <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                    Remplacement forcé (optionnel, ex: « Kaona »)
                  </label>
                  <input
                    type="text"
                    value={newReplacement}
                    onChange={(e) => setNewReplacement(e.target.value)}
                    placeholder="Laisser vide si déjà bien orthographié"
                    className={`w-full px-3 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                  />
                </div>
                <div className="col-span-2">
                  <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                    Catégorie
                  </label>
                  <KaonaSelect
                    value={newCategory}
                    onChange={(e) => setNewCategory(e.target.value)}
                    className={`w-full px-3 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                  >
                    <option value="kaona">Kaona</option>
                    <option value="uppwind">Uppwind</option>
                    <option value="music">Musique & MAO</option>
                    <option value="video_photo">Vidéo & Photo</option>
                    <option value="tech">Tech & Serveur</option>
                    <option value="personal">Perso & PoGO</option>
                  </KaonaSelect>
                </div>
                <div className="col-span-2">
                  <button
                    type="submit"
                    className={`w-full py-2 px-3 rounded-xl text-xs font-medium flex items-center justify-center gap-1.5 cursor-pointer ${btnPrimary}`}
                  >
                    <Plus className="w-3.5 h-3.5" /> Ajouter
                  </button>
                </div>
              </form>

              <div className="flex items-center gap-2.5 flex-wrap">
                <div className="relative flex-1 min-w-[240px]">
                  <Search className={`w-3.5 h-3.5 absolute left-3 top-1/2 -translate-y-1/2 pointer-events-none ${textMuted}`} />
                  <input
                    type="text"
                    value={dictSearch}
                    onChange={(e) => setDictSearch(e.target.value)}
                    placeholder="Rechercher un mot ou un remplacement (ex: Player, Kaona)…"
                    className={`w-full pl-8 pr-8 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                  />
                  {dictSearch && (
                    <button
                      type="button"
                      onClick={() => setDictSearch("")}
                      className={`absolute right-2.5 top-1/2 -translate-y-1/2 p-0.5 rounded hover:bg-white/10 cursor-pointer ${textMuted}`}
                      title="Effacer la recherche"
                    >
                      <X className="w-3.5 h-3.5" />
                    </button>
                  )}
                </div>
                <button
                  type="button"
                  onClick={() => setDictOnlyReplacements((v) => !v)}
                  className={`px-3 py-2 rounded-xl text-xs font-medium cursor-pointer transition border ${
                    dictOnlyReplacements ? btnPrimary : `${bgCard} ${textSecondary} hover:opacity-90`
                  }`}
                  title="Afficher uniquement les mots qui renomment automatiquement un autre terme (→)"
                >
                  Renommages (→) uniquement
                </button>
                <span className={`text-xs font-mono px-2 ${textMuted}`}>
                  {filteredDictionary.length} / {dictionary.length}
                </span>
              </div>

              <div className="flex items-center gap-2 flex-wrap">
                {[
                  { id: "all", label: "Tous" },
                  { id: "kaona", label: "Kaona" },
                  { id: "uppwind", label: "Uppwind" },
                  { id: "music", label: "Musique & MAO" },
                  { id: "video_photo", label: "Vidéo & Photo" },
                  { id: "tech", label: "Tech & Self-Hosted" },
                  { id: "personal", label: "Perso & PoGO" },
                  { id: "learned", label: "Appris / importés" },
                ].map((cat) => (
                  <button
                    key={cat.id}
                    onClick={() => setDictFilter(cat.id)}
                    className={`px-3 py-1 rounded-full text-xs font-medium cursor-pointer transition ${
                      dictFilter === cat.id ? btnPrimary : btnSecondary
                    }`}
                  >
                    {cat.label}
                  </button>
                ))}
              </div>

              {filteredDictionary.length === 0 ? (
                <div className={`p-6 rounded-2xl border text-center text-xs ${bgCard} ${textMuted}`}>
                  Aucun mot trouvé dans le dictionnaire pour « {dictSearch || dictFilter} ».
                </div>
              ) : (
                <div ref={dictListRef} className="grid grid-cols-3 gap-2.5">
                  {filteredDictionary.map((item) =>
                    editingDictId === item.id ? (
                      <form
                        key={item.id}
                        onSubmit={handleSaveEditDictionary}
                        className={`p-3 rounded-xl border space-y-2 col-span-1 ${bgCard}`}
                      >
                        <input
                          type="text"
                          value={editingDictWord}
                          onChange={(e) => setEditingDictWord(e.target.value)}
                          placeholder="Mot dicté"
                          autoFocus
                          className={`w-full px-2.5 py-1.5 rounded-lg border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                        />
                        <input
                          type="text"
                          value={editingDictReplacement}
                          onChange={(e) => setEditingDictReplacement(e.target.value)}
                          placeholder="Remplacement (vide = aucun)"
                          className={`w-full px-2.5 py-1.5 rounded-lg border text-xs font-mono focus:outline-none ${bgSubtle} ${textPrimary}`}
                        />
                        <div className="flex items-center gap-1.5">
                          <KaonaSelect
                            value={editingDictCategory}
                            onChange={(e) => setEditingDictCategory(e.target.value)}
                            className={`flex-1 px-2 py-1 rounded-lg border text-[11px] focus:outline-none ${bgSubtle} ${textPrimary}`}
                          >
                            <option value="kaona">Kaona</option>
                            <option value="uppwind">Uppwind</option>
                            <option value="music">Musique & MAO</option>
                            <option value="video_photo">Vidéo & Photo</option>
                            <option value="tech">Tech & Serveur</option>
                            <option value="personal">Perso & PoGO</option>
                            <option value="learned">Appris</option>
                          </KaonaSelect>
                          <button
                            type="submit"
                            className={`px-2.5 py-1 rounded-lg text-[11px] font-medium cursor-pointer flex items-center gap-1 ${btnPrimary}`}
                          >
                            <Check className="w-3 h-3" /> OK
                          </button>
                          <button
                            type="button"
                            onClick={() => setEditingDictId(null)}
                            className={`px-2 py-1 rounded-lg text-[11px] cursor-pointer ${btnSecondary}`}
                          >
                            <X className="w-3 h-3" />
                          </button>
                        </div>
                      </form>
                    ) : (
                      <div
                        key={item.id}
                        data-kcascade-key={item.id}
                        data-kaona-survol=""
                        onClick={() => handleStartEditDictionary(item)}
                        className={`p-3 rounded-xl border flex items-center justify-between group cursor-pointer transition hover:border-[#c4a8ff]/40 ${bgCard}`}
                        title="Cliquer pour modifier ce mot ou son remplacement"
                      >
                        <div className="min-w-0">
                          <div className="flex items-center gap-1.5 flex-wrap">
                            <KaonaHighlight
                              className={`text-xs font-semibold truncate ${textPrimary}`}
                              text={item.word}
                              query={dictSearch}
                            />
                            {item.replacement && (
                              <span className="text-xs text-[#68bdb0] font-mono">
                                → <KaonaHighlight text={item.replacement} query={dictSearch} />
                              </span>
                            )}
                          </div>
                          <div className={`flex items-center gap-2 mt-0.5 text-[10px] ${textMuted}`}>
                            <span className="uppercase">{item.category}</span>
                            {item.frequency_used > 0 && <span>• utilisé {item.frequency_used}×</span>}
                          </div>
                        </div>
                        <button
                          type="button"
                          onClick={(e) => {
                            e.stopPropagation();
                            handleDeleteDictionary(item.id, e.currentTarget);
                          }}
                          className={`opacity-0 group-hover:opacity-100 p-1 rounded hover:bg-[#c62828]/20 hover:text-[#ef5350] transition cursor-pointer ${textMuted}`}
                          title="Supprimer"
                        >
                          <Trash2 className="w-3.5 h-3.5" />
                        </button>
                      </div>
                    )
                  )}
                </div>
              )}
            </div>
          )}

          {/* =========================================================
              TAB 4: SNIPPETS
             ========================================================= */}
          {activeTab === "snippets" && (
            <div className="max-w-4xl mx-auto space-y-6">
              <div className="flex items-start justify-between gap-3 flex-wrap">
                <div>
                  <h2 className={`text-xl font-semibold ${textPrimary}`}>{t("snip.title")}</h2>
                  <p className={`text-xs mt-1 ${textSecondary}`}>
                    {t("snip.subtitle")}
                  </p>
                </div>
                <div className="flex items-center gap-2 flex-wrap">
                  {snipIoFlash && (
                    <span className="text-xs font-medium text-emerald-300 px-2.5 py-1 rounded-full bg-emerald-500/15 border border-emerald-400/30">
                      {snipIoFlash}
                    </span>
                  )}
                  <input
                    ref={snipImportRef}
                    type="file"
                    accept=".csv,.json,.txt"
                    className="hidden"
                    onChange={handleImportSnippetsFile}
                  />
                  <button
                    type="button"
                    onClick={() => snipImportRef.current?.click()}
                    className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                  >
                    <Upload className="w-3.5 h-3.5" /> Importer CSV / JSON
                  </button>
                  <button
                    type="button"
                    onClick={() => handleExportSnippets("csv")}
                    className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                  >
                    <Download className="w-3.5 h-3.5" /> CSV
                  </button>
                  <button
                    type="button"
                    onClick={() => handleExportSnippets("json")}
                    className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                  >
                    <Download className="w-3.5 h-3.5" /> JSON
                  </button>
                </div>
              </div>

              <form
                onSubmit={handleAddSnippet}
                className={`p-4 rounded-2xl border grid grid-cols-12 gap-3 items-end ${bgCard}`}
              >
                <div className="col-span-4">
                  <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                    Expression vocale déclencheur
                  </label>
                  <input
                    type="text"
                    value={newTrigger}
                    onChange={(e) => setNewTrigger(e.target.value)}
                    placeholder="Ex: mon adresse mail, lien kaona…"
                    className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                  />
                </div>
                <div className="col-span-6">
                  <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                    Texte développé à coller au curseur
                  </label>
                  <input
                    type="text"
                    value={newExpansion}
                    onChange={(e) => setNewExpansion(e.target.value)}
                    placeholder="Ex: contact@exemple.fr"
                    className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                  />
                </div>
                <div className="col-span-2">
                  <button
                    type="submit"
                    className={`w-full py-2 px-3 rounded-xl text-xs font-medium flex items-center justify-center gap-1.5 cursor-pointer ${btnPrimary}`}
                  >
                    <Plus className="w-3.5 h-3.5" /> Créer
                  </button>
                </div>
              </form>

              <div
                ref={snippetListRef}
                className={`border rounded-2xl divide-y ${bgCard} ${
                  isDark ? "divide-[#262624]" : "divide-[#eeebe3]"
                }`}
              >
                {snippets.filter((snip) => !pendingDelete.has(`snippet:${snip.id}`)).map((snip) => (
                  <div
                    key={snip.id}
                    data-kcascade-key={snip.id}
                    data-kaona-survol=""
                    className={`p-4 flex items-center justify-between gap-4 ${bgHoverRow}`}
                  >
                    <div className="space-y-1 min-w-0 flex-1">
                      <span className={`px-2.5 py-0.5 rounded-md border text-xs font-semibold ${bgSubtle} ${textPrimary}`}>
                        « {snip.trigger_phrase} »
                      </span>
                      <div className={`text-xs font-mono truncate select-text pt-1 ${textSecondary}`}>
                        {snip.expansion}
                      </div>
                    </div>
                    <button
                      onClick={(e) => handleDeleteSnippet(snip.id, e.currentTarget)}
                      className={`p-1.5 rounded-lg hover:bg-[#c62828]/20 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                ))}
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 5: STYLES & TONS PAR APPLICATION
             ========================================================= */}
          {activeTab === "styles" && (
            <div className="max-w-4xl mx-auto space-y-6">
              <div className="flex items-start justify-between gap-3 flex-wrap">
                <div>
                  <h2 className={`text-xl font-semibold ${textPrimary}`}>{t("styles.title")}</h2>
                  <p className={`text-xs mt-1 ${textSecondary}`}>
                    {t("styles.subtitle")}
                  </p>
                </div>
                <button
                  type="button"
                  onClick={() => setShowNewStyleForm((prev) => !prev)}
                  className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
                >
                  <Plus className="w-3.5 h-3.5" /> Nouveau Mode / Style
                </button>
              </div>

              {showNewStyleForm && (
                <form
                  onSubmit={handleCreateStyle}
                  className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}
                >
                  <div className="flex items-center justify-between">
                    <h3 className={`text-sm font-semibold ${textPrimary}`}>
                      Créer un Mode / Style personnalisé par application
                    </h3>
                    <button
                      type="button"
                      onClick={() => setShowNewStyleForm(false)}
                      className={`p-1 rounded-lg cursor-pointer ${textMuted}`}
                    >
                      <X className="w-4 h-4" />
                    </button>
                  </div>
                  <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                    <div>
                      <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                        Nom du Mode
                      </label>
                      <input
                        type="text"
                        required
                        value={newStyleName}
                        onChange={(e) => setNewStyleName(e.target.value)}
                        placeholder="Ex: Notion & Docs, WhatsApp Anglais…"
                        className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                      />
                    </div>
                    <div>
                      <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                        Applications associées (séparées par virgule)
                      </label>
                      <input
                        type="text"
                        value={newStylePatterns}
                        onChange={(e) => setNewStylePatterns(e.target.value)}
                        placeholder="Ex: notion, obsidian, whatsapp, figma"
                        className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                      />
                    </div>
                    <div>
                      <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                        Langue de dictée dédiée
                      </label>
                      <KaonaSelect
                        value={newStyleLang}
                        onChange={(e) => setNewStyleLang(e.target.value)}
                        className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                      >
                        <option value="default">Langue globale par défaut</option>
                        <option value="auto">Auto (Multilingue)</option>
                        <option value="fr+en">FR+EN · Français + English</option>
                        <option value="fr">FR · Français</option>
                        <option value="en">EN · English</option>
                        <option value="es">ES · Español</option>
                        <option value="de">DE · Deutsch</option>
                        <option value="it">IT · Italiano</option>
                        <option value="pt">PT · Português</option>
                        <option value="nl">NL · Nederlands</option>
                        <option value="pl">PL · Polski</option>
                        <option value="tr">TR · Türkçe</option>
                        <option value="ru">RU · Русский</option>
                        <option value="ar">AR · العربية</option>
                        <option value="sv">SV · Svenska</option>
                        <option value="ja">JA · 日本語</option>
                        <option value="ko">KO · 한국어</option>
                        <option value="zh">ZH · 简体中文</option>
                      </KaonaSelect>
                    </div>
                  </div>
                  <input
                    type="text"
                    value={newStyleDesc}
                    onChange={(e) => setNewStyleDesc(e.target.value)}
                    placeholder="Description courte (optionnelle)"
                    className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                  />
                  <textarea
                    rows={3}
                    value={newStylePrompt}
                    onChange={(e) => setNewStylePrompt(e.target.value)}
                    placeholder="Instruction de ton & formatage IA (ex: Formate en listes concises Markdown, garde les termes techniques anglais intacts…)"
                    className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                  />
                  <div className="flex justify-end gap-2">
                    <button
                      type="button"
                      onClick={() => setShowNewStyleForm(false)}
                      className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${btnSecondary}`}
                    >
                      Annuler
                    </button>
                    <button
                      type="submit"
                      className={`px-4 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnPrimary}`}
                    >
                      Créer ce Style
                    </button>
                  </div>
                </form>
              )}

              <div className="space-y-3">
                {styles.map((prof) => {
                  const isEditing = editingStyleId === prof.id;
                  const profLang = prof.language && prof.language !== "default" ? prof.language : null;
                  const isCustom = !prof.is_builtin && prof.id !== "default";
                  return (
                    <div
                      key={prof.id}
                      className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}
                    >
                      <div className="flex items-center justify-between gap-2 flex-wrap">
                        <div>
                          <div className="flex items-center gap-2 flex-wrap">
                            <h3 className={`text-sm font-semibold ${textPrimary}`}>{prof.name}</h3>
                            <span className={`text-[10px] px-2 py-0.5 rounded-md border font-mono ${bgSubtle} ${textSecondary}`}>
                              {prof.id}
                            </span>
                            {profLang && (
                              <span className="text-[10px] px-2 py-0.5 rounded-full border border-[#68bdb0]/40 bg-[#68bdb0]/15 text-[#9fd9cf] font-mono">
                                {profLang}
                              </span>
                            )}
                            {styleSavedFlash === prof.id && (
                              <span className="inline-flex items-center gap-1 rounded-full border border-emerald-400/40 bg-emerald-500/20 px-2.5 py-0.5 text-[10.5px] font-semibold text-emerald-200">
                                <Check className="h-3 w-3" /> Enregistré & actif immédiatement !
                              </span>
                            )}
                          </div>
                          <p className={`text-xs mt-0.5 ${textSecondary}`}>{prof.description}</p>
                        </div>

                        {!isEditing ? (
                          <div className="flex items-center gap-2">
                            <button
                              onClick={() => {
                                setEditingStyleId(prof.id);
                                setStylePromptDraft(prof.tone_prompt);
                                setStylePatternsDraft((prof.app_patterns || []).join(", "));
                                setStyleLangDraft(prof.language || "default");
                              }}
                              className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${btnSecondary}`}
                            >
                              Personnaliser
                            </button>
                            {isCustom && (
                              <button
                                onClick={() => handleDeleteStyle(prof.id)}
                                title="Supprimer ce style personnalisé"
                                className={`p-1.5 rounded-xl hover:bg-[#c62828]/20 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                              >
                                <Trash2 className="w-3.5 h-3.5" />
                              </button>
                            )}
                          </div>
                        ) : (
                          <div className="flex items-center gap-2">
                            <button
                              onClick={() => handleSaveStyle(prof.id)}
                              className={`px-3 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnPrimary}`}
                            >
                              Enregistrer
                            </button>
                            <button
                              onClick={() => setEditingStyleId(null)}
                              className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${btnSecondary}`}
                            >
                              Annuler
                            </button>
                          </div>
                        )}
                      </div>

                      <div className="flex items-center gap-1.5 flex-wrap">
                        <span className={`text-[11px] mr-1 ${textMuted}`}>Applications :</span>
                        {(prof.app_patterns || []).length === 0 ? (
                          <span className={`text-[11px] italic ${textMuted}`}>
                            Toutes les autres applications (Profil par défaut)
                          </span>
                        ) : (
                          prof.app_patterns.map((pat) => (
                            <span
                              key={pat}
                              className={`px-2 py-0.5 rounded-md border text-[11px] font-mono ${bgSubtle} ${textPrimary}`}
                            >
                              {pat}
                            </span>
                          ))
                        )}
                      </div>

                      {isEditing ? (
                        <div className="space-y-3 pt-2">
                          <div className="grid grid-cols-1 sm:grid-cols-12 gap-3">
                            <div className="sm:col-span-8">
                              <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                                Applications associées (séparées par virgule)
                              </label>
                              <input
                                type="text"
                                value={stylePatternsDraft}
                                onChange={(e) => setStylePatternsDraft(e.target.value)}
                                className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                              />
                            </div>
                            <div className="sm:col-span-4">
                              <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                                Langue de dictée dédiée
                              </label>
                              <KaonaSelect
                                value={styleLangDraft}
                                onChange={(e) => setStyleLangDraft(e.target.value)}
                                className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                              >
                                <option value="default">Langue globale par défaut</option>
                                <option value="auto">Auto (Multilingue)</option>
                                <option value="fr+en">FR+EN · Français + English</option>
                                <option value="fr">FR · Français</option>
                                <option value="en">EN · English</option>
                                <option value="es">ES · Español</option>
                                <option value="de">DE · Deutsch</option>
                                <option value="it">IT · Italiano</option>
                                <option value="pt">PT · Português</option>
                                <option value="nl">NL · Nederlands</option>
                                <option value="pl">PL · Polski</option>
                                <option value="tr">TR · Türkçe</option>
                                <option value="ru">RU · Русский</option>
                                <option value="ar">AR · العربية</option>
                                <option value="sv">SV · Svenska</option>
                                <option value="ja">JA · 日本語</option>
                                <option value="ko">KO · 한국어</option>
                                <option value="zh">ZH · 简体中文</option>
                              </KaonaSelect>
                            </div>
                          </div>
                          <textarea
                            rows={3}
                            value={stylePromptDraft}
                            onChange={(e) => setStylePromptDraft(e.target.value)}
                            className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                          />
                        </div>
                      ) : (
                        <div className={`p-3 rounded-xl border text-xs ${bgSubtle} ${textSecondary}`}>
                          {prof.tone_prompt}
                        </div>
                      )}
                    </div>
                  );
                })}
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 6: NOTES / SCRATCHPAD VOCAL
             ========================================================= */}
          {activeTab === "clipboard" && (
            <KaonaClipboardPanel
              theme={{ textPrimary, textSecondary, textMuted, bgCard, bgSubtle, btnPrimary, btnSecondary, inputStyle }}
            />
          )}

          {activeTab === "notes" && (
            <div className="max-w-4xl mx-auto space-y-6">
              <div className="flex items-center justify-between">
                <div>
                  <h2 className={`text-xl font-semibold ${textPrimary}`}>{t("notes.title")}</h2>
                  <p className={`text-xs mt-1 ${textSecondary}`}>
                    {t("notes.subtitle")}
                  </p>
                </div>
                <button
                  onClick={() => {
                    setActiveNoteId(null);
                    setNoteTitleDraft("");
                    setNoteContentDraft("");
                  }}
                  className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
                >
                  <Plus className="w-3.5 h-3.5" /> {t("notes.new")}
                </button>
              </div>

              <div className="grid grid-cols-12 gap-4">
                <div ref={noteListRef} className="col-span-4 space-y-2 max-h-[65vh] overflow-y-auto pr-1">
                  {notes.length === 0 ? (
                    <div className={`p-6 rounded-2xl border text-xs text-center ${bgCard} ${textSecondary}`}>
                      Aucune note enregistrée.
                    </div>
                  ) : (
                    notes.filter((n) => !pendingDelete.has(`note:${n.id}`)).map((n) => (
                      <div
                        key={n.id}
                        data-kcascade-key={n.id}
                        data-kaona-survol=""
                        onClick={() => {
                          setActiveNoteId(n.id);
                          setNoteTitleDraft(n.title);
                          setNoteContentDraft(n.content);
                        }}
                        className={`p-3.5 rounded-2xl border transition cursor-pointer flex items-start justify-between gap-2 ${
                          activeNoteId === n.id ? calloutLumen : `${bgCard} ${bgHoverRow}`
                        }`}
                      >
                        <div className="min-w-0 flex-1 space-y-1">
                          <div className="text-xs font-semibold truncate">{n.title}</div>
                          <div className={`text-[11px] line-clamp-2 ${textSecondary}`}>{n.content}</div>
                        </div>
                        <button
                          onClick={(e) => {
                            e.stopPropagation();
                            handleDeleteNote(n.id, e.currentTarget);
                          }}
                          className={`p-1 rounded-lg hover:bg-[#c62828]/20 hover:text-[#ef5350] cursor-pointer ${textMuted}`}
                        >
                          <Trash2 className="w-3.5 h-3.5" />
                        </button>
                      </div>
                    ))
                  )}
                </div>

                <form
                  onSubmit={handleSaveNote}
                  className={`col-span-8 p-5 rounded-2xl border space-y-3 flex flex-col ${bgCard}`}
                >
                  <div className="flex items-center justify-between gap-3">
                    <input
                      type="text"
                      value={noteTitleDraft}
                      onChange={(e) => setNoteTitleDraft(e.target.value)}
                      placeholder="Titre de la note…"
                      className={`flex-1 px-3 py-2 rounded-xl border text-xs font-medium focus:outline-none ${bgSubtle} ${textPrimary}`}
                    />
                    <button
                      type="button"
                      onClick={() => navigator.clipboard.writeText(noteContentDraft)}
                      className={`px-3 py-2 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                    >
                      <Copy className="w-3.5 h-3.5" /> Copier
                    </button>
                    <button
                      type="submit"
                      className={`px-4 py-2 rounded-xl text-xs font-medium cursor-pointer ${btnPrimary}`}
                    >
                      Enregistrer
                    </button>
                  </div>
                  <textarea
                    value={noteContentDraft}
                    onChange={(e) => setNoteContentDraft(e.target.value)}
                    rows={14}
                    placeholder="Clique ici et déclenche ton raccourci pour dicter ta note vocale…"
                    className={`w-full flex-1 p-3.5 rounded-xl border text-sm leading-relaxed focus:outline-none resize-none ${bgSubtle} ${textPrimary}`}
                  />
                </form>
              </div>
            </div>
          )}

          {/* =========================================================
              TAB 8: SETTINGS (APPEARANCE & LANGUAGE, AUDIO, SHORTCUTS, VOICE COMMANDS, ACCOUNT & API KEYS)
             ========================================================= */}
          {(activeTab === "settings" || activeTab === "audio") && (
            <div className="max-w-4xl mx-auto space-y-5">
              {/* Header */}
              <div className="flex items-center justify-between flex-wrap gap-3">
                <div>
                  <h2 className={`text-xl font-semibold ${textPrimary}`}>{t("settings.title")}</h2>
                  <p className={`text-xs mt-0.5 ${textSecondary}`}>{t("settings.subtitle")}</p>
                </div>
                <div className="flex items-center gap-2 flex-wrap">
                  {IS_WINDOWS_STORE ? (
                    <span className={`px-3.5 py-2 rounded-xl text-xs font-medium border ${bgSubtle} ${textSecondary}`}>
                      {t("settings.storeVersion", { version: versionInfo.version })} · {t("settings.storeManaged")}
                    </span>
                  ) : (
                    <button
                      type="button"
                      onClick={handleCheckUpdate}
                      disabled={checkingUpdate}
                      className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-2 cursor-pointer ${btnSecondary}`}
                    >
                      <RefreshCw className={`w-3.5 h-3.5 ${checkingUpdate ? "animate-spin" : ""}`} />
                      <span>{t("settings.checkUpdate", { version: versionInfo.version })}</span>
                    </button>
                  )}
                  <button
                    type="button"
                    onClick={() => setBugModalOpen(true)}
                    title={t("bug.btn")}
                    aria-label={t("bug.btn")}
                    className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-2 cursor-pointer transition border ${
                      isDark
                        ? "border-white/10 hover:border-white/20 bg-white/[0.03] hover:bg-white/[0.07] text-zinc-300 hover:text-white"
                        : "border-black/10 hover:border-black/20 bg-black/[0.03] hover:bg-black/[0.06] text-zinc-700 hover:text-zinc-950"
                    }`}
                  >
                    <svg
                      viewBox="0 0 16 16"
                      fill="none"
                      stroke="currentColor"
                      strokeWidth="1.4"
                      strokeLinecap="round"
                      strokeLinejoin="round"
                      className="w-3.5 h-3.5 shrink-0"
                      aria-hidden="true"
                    >
                      <rect x="5" y="5.5" width="6" height="7" rx="3" />
                      <path d="M6.5 5.2V4.3a1.5 1.5 0 0 1 3 0v.9" />
                      <path d="M2.5 7.5H5M11 7.5h2.5M2.8 11.2 5 10.2M13.2 11.2 11 10.2M3 4.8l2.1 1.2M13 4.8l-2.1 1.2" />
                    </svg>
                    <span>{t("bug.btn")}</span>
                  </button>
                </div>
              </div>

              {/* Clean Sub-Tab Navigation — s3·a3: the pill slides to the active tab (pill) */}
              <div
                ref={settingsTabsRef}
                className={`p-1.5 rounded-2xl border flex items-center gap-1 flex-wrap ${bgCard} ${
                  isDark ? "[--kpill-bg:rgba(196,168,255,0.2)]" : "[--kpill-bg:#14151a]"
                } [--kpill-radius:12px]`}
              >
                {(
                  [
                    { id: "appearance" as const, icon: Sparkles, label: t("settings.tab.appearance") },
                    { id: "audio" as const, icon: Mic, label: t("settings.tab.audio") },
                    { id: "shortcuts" as const, icon: Zap, label: t("settings.tab.shortcuts") },
                    { id: "voice_commands" as const, icon: Volume2, label: t("settings.tab.voice_commands") },
                    { id: "account" as const, icon: KeyRound, label: t("settings.tab.account") },
                  ] as const
                ).map((tab) => {
                  const Icon = tab.icon;
                  const active = settingsSection === tab.id;
                  return (
                    <button
                      key={tab.id}
                      type="button"
                      onClick={() => setSettingsSection(tab.id)}
                      data-kpill-active={active ? "true" : undefined}
                      aria-pressed={active}
                      className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-2 transition-colors cursor-pointer ${
                        active ? (isDark ? "text-[#f3f4f8]" : "text-white") : `${textSecondary} ${bgHoverRow}`
                      }`}
                    >
                      <Icon className={`w-3.5 h-3.5 ${active && isDark ? "text-[#c4a8ff]" : ""}`} />
                      <span>{tab.label}</span>
                    </button>
                  );
                })}
              </div>

              {/* ─── SECTION 1: APPEARANCE & LANGUAGE ─── */}
              {settingsSection === "appearance" && (
                <div className="space-y-4">
                  {/* Startup & System Tray */}
                  <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
                    <div>
                      <h3 className={`text-sm font-semibold ${textPrimary}`}>
                        {t("settings.startup.startupSystemTray")}
                      </h3>
                      <p className={`text-xs mt-0.5 ${textSecondary}`}>
                        {t("settings.startup.automaticallyLaunchKaonaFlowWhen")}
                      </p>
                    </div>
                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
                      {IS_WINDOWS_STORE ? (
                        // Store build: start-up apps are Windows' choice (no Startup shortcut written).
                        <p className={`p-3 rounded-xl border text-xs ${bgSubtle} ${textSecondary}`}>
                          {t("settings.storeStartup")}
                        </p>
                      ) : (
                        <label
                          className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${
                            Boolean(settings.open_at_login) ? calloutLumen : `${bgSubtle} ${textPrimary}`
                          }`}
                        >
                          <KaonaToggleCheckbox
                            checked={Boolean(settings.open_at_login)}
                            onChange={(e) => handleUpdateSetting("open_at_login", e.target.checked)}
                            className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                          />
                          <span>{t("settings.pill.openAtLogin")}</span>
                        </label>
                      )}

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${
                          settings.start_minimized !== false ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.start_minimized !== false}
                          onChange={(e) => handleUpdateSetting("start_minimized", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <span>
                          {t("settings.startup.startMinimizedInSystemTray")}
                        </span>
                      </label>

                      {/* Window behaviour, kept by the main process (electron/window-prefs.cjs) */}
                      {windowPrefs && (
                        <>
                          <label
                            className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${
                              windowPrefs.closeToBackground ? calloutLumen : `${bgSubtle} ${textPrimary}`
                            }`}
                          >
                            <KaonaToggleCheckbox
                              checked={windowPrefs.closeToBackground}
                              onChange={(e) => updateWindowPrefs({ closeToBackground: e.target.checked })}
                              className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                            />
                            <span>{t("settings.window.closeToBackground")}</span>
                          </label>
                          <label
                            className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs select-none ${
                              windowPrefs.trayAvailable ? "cursor-pointer" : "opacity-60 cursor-not-allowed"
                            } ${windowPrefs.hideFromDockWhenMinimized && windowPrefs.trayAvailable ? calloutLumen : `${bgSubtle} ${textPrimary}`}`}
                            title={windowPrefs.trayAvailable ? undefined : t("settings.window.noTray")}
                          >
                            <KaonaToggleCheckbox
                              checked={windowPrefs.hideFromDockWhenMinimized && windowPrefs.trayAvailable}
                              disabled={!windowPrefs.trayAvailable}
                              onChange={(e) => updateWindowPrefs({ hideFromDockWhenMinimized: e.target.checked })}
                              className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                            />
                            <span>{t(IS_MAC ? "settings.window.hideDockMac" : "settings.window.hideTaskbar")}</span>
                          </label>
                        </>
                      )}
                    </div>
                    {windowPrefs && (
                      <p className={`text-[11px] ${textSecondary}`}>
                        {windowPrefs.trayAvailable
                          ? t(IS_MAC ? "settings.window.trayHintMac" : "settings.window.trayHint")
                          : t("settings.window.noTray")}
                      </p>
                    )}
                  </div>

                  {/* Application Language */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <div className="flex items-start justify-between gap-3 flex-wrap">
                      <div>
                        <h3 className={`text-sm font-semibold ${textPrimary}`}>
                          {t("settings.lang.title")}
                        </h3>
                        <p className={`text-xs mt-0.5 ${textSecondary}`}>
                          {t("settings.lang.desc")}
                        </p>
                      </div>
                      <button
                        type="button"
                        onClick={() => setUiLanguage("auto")}
                        className={`px-3.5 py-2 rounded-xl border text-xs font-medium flex items-center gap-2 transition cursor-pointer ${
                          uiLanguageSetting === "auto"
                            ? "border-[#c4a8ff]/60 bg-[#c4a8ff]/15 text-[#f3f4f8]"
                            : `${bgSubtle} ${textPrimary} ${bgHoverRow}`
                        }`}
                      >
                        <Globe className="w-3.5 h-3.5 shrink-0" />
                        <span>
                          {t("settings.lang.auto", {
                            detected: getLanguageOption(detectedSystemLang).nativeName,
                          })}
                        </span>
                        {uiLanguageSetting === "auto" && (
                          <Check className="w-3.5 h-3.5 text-[#c4a8ff]" />
                        )}
                      </button>
                    </div>

                    <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-2">
                      {UI_LANGUAGES.map((opt) => {
                        const isSelected =
                          uiLanguageSetting === opt.code ||
                          (uiLanguageSetting === "auto" && lang === opt.code);
                        const isExplicit = uiLanguageSetting === opt.code;
                        return (
                          <button
                            key={opt.code}
                            type="button"
                            onClick={() => setUiLanguage(opt.code as UiLanguageSetting)}
                            className={`px-3 py-2.5 rounded-xl border text-left flex items-center justify-between gap-2 transition cursor-pointer ${
                              isExplicit
                                ? isDark
                                  ? "border-[#c4a8ff]/65 bg-[#c4a8ff]/15 text-[#f3f4f8]"
                                  : "border-[#14151a] bg-[#14151a]/5 text-[#14151a]"
                                : isSelected
                                ? isDark
                                  ? "border-[#68bdb0]/45 bg-[#68bdb0]/10 text-[#f3f4f8]"
                                  : "border-[#68bdb0]/60 bg-[#68bdb0]/10 text-[#14151a]"
                                : `${bgSubtle} ${textPrimary} ${bgHoverRow}`
                            }`}
                          >
                            <div className="flex items-center gap-2 min-w-0">
                              <span
                                className="w-7 h-5 shrink-0 rounded-md border border-current/20 text-[10px] font-semibold uppercase tracking-wide flex items-center justify-center opacity-80"
                                aria-hidden="true"
                              >
                                {opt.code}
                              </span>
                              <div className="min-w-0">
                                <div className="text-xs font-semibold truncate">
                                  {opt.nativeName}
                                </div>
                                <div className={`text-[10.5px] truncate ${textMuted}`}>
                                  {opt.englishName}
                                </div>
                              </div>
                            </div>
                            {isSelected && (
                              <Check
                                className={`w-3.5 h-3.5 shrink-0 ${
                                  isExplicit ? "text-[#c4a8ff]" : "text-[#68bdb0]"
                                }`}
                              />
                            )}
                          </button>
                        );
                      })}
                    </div>
                  </div>

                  {/* Interface Theme (Moved from top-right window bar) */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <div>
                      <h3 className={`text-sm font-semibold ${textPrimary}`}>
                        {t("settings.theme.title")}
                      </h3>
                      <p className={`text-xs mt-0.5 ${textSecondary}`}>
                        {t("settings.theme.desc")}
                      </p>
                    </div>

                    <div className="grid grid-cols-2 sm:grid-cols-3 gap-2.5">
                      {KAONA_THEMES.map((th) => {
                        const active = kaonaTheme === th.id;
                        return (
                          <button
                            key={th.id}
                            type="button"
                            onClick={(e) => {
                              // s3·b1 — the new theme opens in a circle from the card (themeRipple).
                              if (th.id === kaonaTheme) return;
                              kaonaThemeRipple(e.currentTarget, () => selectKaonaTheme(th.id), th.swatchBg);
                            }}
                            className={`p-3 rounded-xl border text-left flex items-center justify-between gap-2.5 transition cursor-pointer ${
                              active
                                ? isDark
                                  ? "border-[#c4a8ff]/65 bg-[#c4a8ff]/15"
                                  : "border-[#14151a] bg-black/[0.04]"
                                : `${bgSubtle} ${bgHoverRow}`
                            }`}
                          >
                            <div className="flex items-center gap-2.5 min-w-0">
                              <span
                                className="w-7 h-7 rounded-lg border border-white/15 shrink-0 flex items-center justify-center shadow-inner"
                                style={{ backgroundColor: th.swatchBg }}
                              >
                                <span
                                  className="w-2.5 h-2.5 rounded-full"
                                  style={{ backgroundColor: th.swatchAccent }}
                                />
                              </span>
                              <div className="min-w-0">
                                <div className={`text-xs font-semibold truncate ${textPrimary}`}>
                                  {t(`theme.${th.i18nKey}.label` as TranslationKey)}
                                </div>
                                <div className={`text-[10.5px] truncate ${textSecondary}`}>
                                  {t(`theme.${th.i18nKey}.desc` as TranslationKey)}
                                </div>
                              </div>
                            </div>
                            {active && (
                              <Check className="w-3.5 h-3.5 text-[#c4a8ff] shrink-0" />
                            )}
                          </button>
                        );
                      })}
                    </div>

                    {/* Living Cover Ambient Halo (Moved from top-right window bar) */}
                    <div
                      className={`pt-3.5 border-t flex items-center justify-between gap-4 ${
                        isDark ? "border-white/10" : "border-black/10"
                      }`}
                    >
                      <div className="flex items-center gap-3">
                        <div className="w-8 h-8 rounded-xl bg-[#c4a8ff]/15 border border-[#c4a8ff]/30 flex items-center justify-center text-[#c4a8ff] shrink-0">
                          <Sparkles className="w-4 h-4" />
                        </div>
                        <div>
                          <div className={`text-xs font-semibold ${textPrimary}`}>
                            {t("settings.livingCover.title")}
                          </div>
                          <div className={`text-[11px] ${textSecondary}`}>
                            {t("settings.livingCover.desc")}
                          </div>
                        </div>
                      </div>
                      <KaonaToggleCheckbox
                        aria-label={t("settings.livingCover.title")}
                        checked={livingCoverOn}
                        onChange={toggleLivingCover}
                      />
                    </div>

                    {/* Interface Sounds (Kaona Kit 1.3.0, `KaonaSons.reglages`): the master switch, one switch per type, the dictation cues */}
                    <div
                      className={`pt-3.5 border-t flex items-start gap-3 ${
                        isDark ? "border-white/10" : "border-black/10"
                      }`}
                    >
                      <div className="w-8 h-8 rounded-xl bg-[#8fd3ff]/15 border border-[#8fd3ff]/30 flex items-center justify-center text-[#8fd3ff] shrink-0">
                        {soundsEnabled ? <Volume2 className="w-4 h-4" /> : <VolumeX className="w-4 h-4" />}
                      </div>
                      <KaonaSoundSettings
                        className={`kf-sound-settings flex-1 min-w-0 text-xs ${textPrimary}`}
                        labels={{
                          title: t("settings.sounds.title"),
                          desc: t("settings.sounds.desc"),
                          types: t("settings.sounds.types"),
                          extras: t("settings.sounds.dictation"),
                          groups: {
                            hover: t("settings.sounds.group.hover"),
                            click: t("settings.sounds.group.click"),
                            toggles: t("settings.sounds.group.toggles"),
                            notify: t("settings.sounds.group.notify"),
                            feedback: t("settings.sounds.group.feedback"),
                            windows: t("settings.sounds.group.windows"),
                          },
                        }}
                        extras={KAONA_DICTATION_SOUNDS.map((g) => ({
                          id: g.id,
                          label: t(`settings.sounds.group.${g.id}` as Parameters<typeof t>[0]),
                          son: g.sound,
                        }))}
                        onChange={(state) => setSoundsEnabled(!state.coupe)}
                      />
                    </div>

                    {/* Reduce Animations (`html.kaona-calm`) */}
                    <div
                      className={`pt-3.5 border-t flex items-center justify-between gap-4 ${
                        isDark ? "border-white/10" : "border-black/10"
                      }`}
                    >
                      <div className="flex items-center gap-3">
                        <div className="w-8 h-8 rounded-xl bg-white/[0.06] border border-white/15 flex items-center justify-center text-[#c4a8ff] shrink-0">
                          <Moon className="w-4 h-4" />
                        </div>
                        <div>
                          <div className={`text-xs font-semibold ${textPrimary}`}>
                            {t("settings.calm.title")}
                          </div>
                          <div className={`text-[11px] ${textSecondary}`}>
                            {t("settings.calm.desc")}
                          </div>
                        </div>
                      </div>
                      <KaonaToggleCheckbox
                        aria-label={t("settings.calm.title")}
                        data-testid="kaona-calm-toggle"
                        checked={calmMode}
                        onChange={toggleCalmMode}
                      />
                    </div>
                  </div>

                  {/* Floating Pill & System Startup */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <div className="flex items-center justify-between flex-wrap gap-2">
                      <div>
                        <h3 className={`text-sm font-semibold ${textPrimary}`}>
                          {t("settings.pill.title")}
                        </h3>
                        <p className={`text-xs mt-0.5 ${textSecondary}`}>
                          {t("settings.pill.desc")}
                        </p>
                      </div>
                      <button
                        type="button"
                        onClick={async () => {
                          await apiFetch("/api/pill/reset-position", { method: "POST" }).catch(() => {});
                          window.kaonaElectron?.resetPillPosition?.();
                          setPillResetFlash(true);
                          window.setTimeout(() => setPillResetFlash(false), 2500);
                        }}
                        className={`px-3 py-1.5 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer transition ${btnSecondary}`}
                      >
                        <RotateCcw className="w-3.5 h-3.5 text-[#c4a8ff]" />
                        <span>
                          {pillResetFlash ? t("settings.pill.resetDone") : t("settings.pill.resetPos")}
                        </span>
                      </button>
                    </div>

                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.show_pill_in_dictation !== false && !settings.streamer_discreet_mode}
                          disabled={Boolean(settings.streamer_discreet_mode)}
                          onChange={(e) => handleUpdateSetting("show_pill_in_dictation", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.pill.inDictation")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={
                            Boolean(settings.show_pill_outside_dictation ?? settings.oled_auto_hide === false) &&
                            !settings.streamer_discreet_mode
                          }
                          disabled={Boolean(settings.streamer_discreet_mode)}
                          onChange={async (e) => {
                            const showOutside = e.target.checked;
                            setSettings((prev: any) => ({
                              ...prev,
                              show_pill_outside_dictation: showOutside,
                              oled_auto_hide: !showOutside,
                            }));
                            await apiFetch("/api/settings", {
                              method: "PUT",
                              body: JSON.stringify({
                                show_pill_outside_dictation: showOutside,
                                oled_auto_hide: !showOutside,
                              }),
                            }).catch(() => {});
                          }}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.pill.outsideDictation")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.show_pill_in_conference !== false && !settings.streamer_discreet_mode}
                          disabled={Boolean(settings.streamer_discreet_mode)}
                          onChange={(e) => handleUpdateSetting("show_pill_in_conference", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.pill.inConference")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${
                          settings.streamer_discreet_mode ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={Boolean(settings.streamer_discreet_mode)}
                          onChange={(e) => handleUpdateSetting("streamer_discreet_mode", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.pill.streamerMode")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={Boolean(settings.hide_pill_in_screen_capture)}
                          onChange={(e) => {
                            handleUpdateSetting("hide_pill_in_screen_capture", e.target.checked);
                            window.kaonaElectron?.setPillCaptureProtection?.(e.target.checked);
                          }}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.pill.hideCapture")}</span>
                      </label>

                      <label
                        className={`sm:col-span-2 p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${
                          settings.live_pill_streaming !== false ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.live_pill_streaming !== false}
                          onChange={(e) => handleUpdateSetting("live_pill_streaming", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>Aperçu des mots en temps réel dans la Pilule pendant la dictée (~0,9 s)</span>
                      </label>

                      <label
                        className={`sm:col-span-2 p-3 rounded-xl border flex items-start gap-2.5 text-xs cursor-pointer select-none ${
                          Boolean(settings.live_cursor_typing) ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={Boolean(settings.live_cursor_typing)}
                          onChange={(e) => handleUpdateSetting("live_cursor_typing", e.target.checked)}
                          className="w-4 h-4 mt-0.5 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <div className="space-y-0.5">
                          <div className="font-semibold">{t("settings.options.liveCursorTyping")}</div>
                          <div className={`text-[11px] leading-snug ${textSecondary}`}>
                            {t("settings.options.liveCursorTypingDesc")}
                          </div>
                        </div>
                      </label>
                    </div>
                  </div>

                  {/* Pill & Live Bubble Appearance Studio (Surface, 1-2 Accents, Glow, Position & Visible Elements) */}
                  <PillAppearanceStudioCard
                    settings={settings}
                    isDark={isDark}
                    bgCard={bgCard}
                    bgSubtle={bgSubtle}
                    bgHoverRow={bgHoverRow}
                    textPrimary={textPrimary}
                    textSecondary={textSecondary}
                    textMuted={textMuted}
                    btnSecondary={btnSecondary}
                    onPatchSettings={async (patch) => {
                      setSettings((prev: any) => ({ ...prev, ...patch }));
                      await apiFetch("/api/settings", {
                        method: "PUT",
                        body: JSON.stringify(patch),
                      }).catch(() => {});
                    }}
                  />

                  {/* User Display Name & Non-Blocking Onboarding Guide Replay */}
                  <div className={`p-5 rounded-2xl border flex items-center justify-between gap-4 flex-wrap ${bgCard}`}>
                    <div className="flex-1 min-w-[220px] space-y-1.5">
                      <label className={`block text-xs font-semibold ${textPrimary}`}>
                        Votre prénom / nom affiché (Conférences & Signatures)
                      </label>
                      <input
                        type="text"
                        value={settings.user_display_name || ""}
                        onChange={(e) => handleUpdateSetting("user_display_name", e.target.value)}
                        placeholder="Ex. : Vous"
                        className={`w-full max-w-xs px-3 py-2 rounded-xl border text-xs focus:outline-none ${bgSubtle} ${textPrimary}`}
                      />
                    </div>
                    <button
                      type="button"
                      onClick={() => setOnboardingOpen(true)}
                      className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                    >
                      <Sparkles className="w-3.5 h-3.5 text-[#c4a8ff]" />
                      <span>Revoir le guide de bienvenue</span>
                    </button>
                  </div>
                </div>
              )}

              {/* ─── SECTION 2: AUDIO & DICTATION ─── */}
              {settingsSection === "audio" && (
                <div className="space-y-4">
                  {/* Microphone & Local Model */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <div className="flex items-center justify-between flex-wrap gap-2">
                      <div>
                        <h3 className={`text-sm font-semibold ${textPrimary}`}>
                          {t("settings.audio.title")}
                        </h3>
                        <p className={`text-xs mt-0.5 ${textSecondary}`}>
                          {t("settings.audio.desc")}
                        </p>
                      </div>
                      <button
                        type="button"
                        onClick={async () => {
                          await apiFetch("/api/audio/reopen", { method: "POST" }).catch(() => {});
                          refreshAudioDevices();
                        }}
                        className={`px-3 py-1.5 rounded-xl text-xs flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
                      >
                        <RefreshCw className="w-3.5 h-3.5" />
                        <span>{t("settings.audio.refresh")}</span>
                      </button>
                    </div>

                    <div className="grid grid-cols-1 md:grid-cols-12 gap-3 items-center">
                      <div className="md:col-span-7">
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.audio.micLabel")}
                        </label>
                        <KaonaSelect
                          value={settings.preferred_mic_substring || "auto"}
                          onChange={(e) => handleUpdateSetting("preferred_mic_substring", e.target.value)}
                          className={`w-full px-3 py-2.5 rounded-xl border text-xs font-medium focus:outline-none ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="auto">{t("settings.audio.micAuto")}</option>
                          {(audioData?.devices || []).map((dev: any) => (
                            <option key={dev.index} value={dev.name}>
                              {dev.name} ({dev.default_samplerate} Hz)
                            </option>
                          ))}
                        </KaonaSelect>
                      </div>

                      <div className={`md:col-span-5 p-3 rounded-xl border space-y-1 text-xs ${bgSubtle}`}>
                        <div className="flex items-center justify-between gap-2">
                          <span className={textSecondary}>{t("settings.audio.activeDevice")}</span>
                          <span className={`font-mono font-semibold truncate max-w-[180px] ${textPrimary}`}>
                            {audioData?.status?.active_device?.name || "Auto"}
                          </span>
                        </div>
                        <div className="flex items-center justify-between gap-2">
                          <span className={textSecondary}>{t("settings.audio.stream")}</span>
                          <span className="text-[#68bdb0] font-semibold">
                            {t("settings.audio.streamReady")} (
                            {mmInfo?.sample_rate_hz ? `${mmInfo.sample_rate_hz} Hz` : "48000 Hz"})
                          </span>
                        </div>
                      </div>
                    </div>

                    <div
                      className={`grid grid-cols-1 md:grid-cols-12 gap-3 items-center pt-3 border-t ${
                        isDark ? "border-white/10" : "border-black/10"
                      }`}
                    >
                      <div className="md:col-span-7">
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.audio.modelLabel")}
                        </label>
                        <KaonaSelect
                          value={settings.whisper_model || "large-v3-turbo"}
                          onChange={(e) => handleUpdateSetting("whisper_model", e.target.value)}
                          className={`w-full px-3 py-2 rounded-xl border text-xs font-medium focus:outline-none ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="large-v3-turbo">
                            {osText(
                              "Large-v3-Turbo (CUDA GPU) / Small Int8 (CPU)",
                              "Large-v3-Turbo (Apple Silicon MLX)",
                              "Large-v3-Turbo (CUDA GPU) / Small Int8 (CPU)"
                            )}
                          </option>
                          <option value="small">Small Int8 (~460 MB • CPU/GPU)</option>
                          <option value="base">Base Int8 (~145 MB • CPU)</option>
                        </KaonaSelect>
                      </div>

                      <div
                        className={`md:col-span-5 p-3 rounded-xl border flex items-center justify-between gap-2 text-xs ${bgSubtle}`}
                      >
                        <div className="min-w-0">
                          <div className="font-semibold text-[#68bdb0] truncate">
                            {whisperStatus?.device || "Local"} ({whisperStatus?.compute_type || "auto"})
                          </div>
                          <div className={`text-[11px] font-mono truncate ${textSecondary}`}>
                            {whisperStatus?.model_name || "large-v3-turbo"}
                          </div>
                        </div>
                        {whisperStatus?.loaded ? (
                          <button
                            type="button"
                            onClick={async () => {
                              await apiFetch("/api/whisper/unload", { method: "POST" });
                              loadCore();
                            }}
                            className={`px-2.5 py-1.5 rounded-xl text-[11px] cursor-pointer shrink-0 ${btnSecondary}`}
                          >
                            {t("settings.audio.unload")}
                          </button>
                        ) : (
                          <button
                            type="button"
                            onClick={async () => {
                              await apiFetch("/api/whisper/preload", { method: "POST" });
                              loadCore();
                            }}
                            className={`px-2.5 py-1.5 rounded-xl text-[11px] cursor-pointer shrink-0 ${btnPrimary}`}
                          >
                            {t("settings.audio.preload")}
                          </button>
                        )}
                      </div>
                    </div>
                  </div>

                  {/* Languages, Keyboard & Pipeline */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <h3 className={`text-sm font-semibold ${textPrimary}`}>
                      {t("settings.pipeline.title")}
                    </h3>
                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                      <div>
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.pipeline.dictLang")}
                        </label>
                        <KaonaSelect
                          value={settings.whisper_language || "auto"}
                          onChange={(e) => handleUpdateSetting("whisper_language", e.target.value)}
                          className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="auto">Auto (Multilingual)</option>
                          <option value="fr+en">FR+EN · Français + English</option>
                          <option value="en">EN · English</option>
                          <option value="fr">FR · Français</option>
                          <option value="es">ES · Español</option>
                          <option value="de">DE · Deutsch</option>
                          <option value="it">IT · Italiano</option>
                          <option value="pt">PT · Português</option>
                          <option value="nl">NL · Nederlands</option>
                          <option value="pl">PL · Polski</option>
                          <option value="tr">TR · Türkçe</option>
                          <option value="ru">RU · Русский</option>
                          <option value="ar">AR · العربية</option>
                          <option value="sv">SV · Svenska</option>
                          <option value="ja">JA · 日本語</option>
                          <option value="ko">KO · 한국어</option>
                          <option value="zh">ZH · 中文</option>
                        </KaonaSelect>
                      </div>

                      <div>
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.pipeline.kbLayout")}
                        </label>
                        <KaonaSelect
                          value={settings.keyboard_layout || "qwerty"}
                          onChange={(e) => handleUpdateSetting("keyboard_layout", e.target.value)}
                          className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="qwerty">QWERTY (International / US)</option>
                          <option value="azerty">AZERTY (FR / BE)</option>
                        </KaonaSelect>
                      </div>

                      <div>
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.pipeline.mode")}
                        </label>
                        <KaonaSelect
                          value={settings.pipeline_mode || "hybrid_turbo"}
                          onChange={(e) => handleUpdateSetting("pipeline_mode", e.target.value)}
                          className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="hybrid_turbo">1. Hybrid Turbo (&lt; 250 ms)</option>
                          <option value="multimodal_audio">2. Multimodal Audio (Gemini Flash)</option>
                          <option value="local_offline">3. 100% Local Offline (&lt; 200 ms)</option>
                        </KaonaSelect>
                      </div>
                    </div>
                  </div>

                  {/* Voice Options & Live Translation */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <h3 className={`text-sm font-semibold ${textPrimary}`}>
                      {t("settings.options.title")}
                    </h3>

                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
                      <label
                        className={`sm:col-span-2 p-3 rounded-xl border flex items-start gap-2.5 text-xs cursor-pointer select-none ${
                          Boolean(settings.live_cursor_typing) ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={Boolean(settings.live_cursor_typing)}
                          onChange={(e) => handleUpdateSetting("live_cursor_typing", e.target.checked)}
                          className="w-4 h-4 mt-0.5 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <div className="space-y-0.5">
                          <div className="font-semibold">{t("settings.options.liveCursorTyping")}</div>
                          <div className={`text-[11px] leading-snug ${textSecondary}`}>
                            {t("settings.options.liveCursorTypingDesc")}
                          </div>
                        </div>
                      </label>

                      <label
                        className={`sm:col-span-2 p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.resolve_backtracking !== false}
                          onChange={(e) => handleUpdateSetting("resolve_backtracking", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <span className="font-medium">{t("settings.options.selfRepair")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.detect_intonation !== false}
                          onChange={(e) => handleUpdateSetting("detect_intonation", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.options.intonation")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.tap_ptt_to_toggle !== false}
                          onChange={(e) => handleUpdateSetting("tap_ptt_to_toggle", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.options.tapToggle")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.unfocused_floating_notepad !== false}
                          onChange={(e) =>
                            handleUpdateSetting("unfocused_floating_notepad", e.target.checked)
                          }
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.options.floatingNotepad")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.auto_detect_calls !== false}
                          onChange={(e) => handleUpdateSetting("auto_detect_calls", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.options.autoDetectCalls")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${
                          settings.whispering_mode ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={Boolean(settings.whispering_mode)}
                          onChange={(e) => handleUpdateSetting("whispering_mode", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff]"
                        />
                        <span>{t("settings.options.whisperMode")}</span>
                      </label>

                      <div
                        className={`p-2.5 rounded-xl border flex items-center justify-between gap-2 text-xs ${
                          settings.auto_duck_audio ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <label className="flex items-center gap-2.5 cursor-pointer select-none min-w-0">
                          <KaonaToggleCheckbox
                            checked={Boolean(settings.auto_duck_audio)}
                            onChange={(e) => handleUpdateSetting("auto_duck_audio", e.target.checked)}
                            className="w-4 h-4 rounded cursor-pointer shrink-0 accent-[#c4a8ff]"
                          />
                          <span className="truncate">{t("settings.options.autoDuck")}</span>
                        </label>
                        {Boolean(settings.auto_duck_audio) && (
                          <KaonaSelect
                            value={String(settings.auto_duck_level ?? 0.15)}
                            onChange={(e) =>
                              handleUpdateSetting("auto_duck_level", parseFloat(e.target.value))
                            }
                            className={`px-2 py-1 rounded-lg border text-[11px] shrink-0 ${bgCard} ${textPrimary}`}
                          >
                            <option value="0.15">15%</option>
                            <option value="0.1">10%</option>
                            <option value="0.25">25%</option>
                            <option value="0">0%</option>
                          </KaonaSelect>
                        )}
                      </div>
                    </div>

                    <div
                      className={`pt-3 border-t grid grid-cols-1 sm:grid-cols-3 gap-3 items-end ${
                        isDark ? "border-white/10" : "border-black/10"
                      }`}
                    >
                      <div>
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.options.translateDict")}
                        </label>
                        <KaonaSelect
                          value={settings.translate_dictation_to || "off"}
                          onChange={(e) => handleUpdateSetting("translate_dictation_to", e.target.value)}
                          className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="off">{t("settings.options.translateOff")}</option>
                          <option value="en">EN · English</option>
                          <option value="fr">FR · Français</option>
                          <option value="es">ES · Español</option>
                          <option value="de">DE · Deutsch</option>
                          <option value="it">IT · Italiano</option>
                          <option value="pt">PT · Português</option>
                          <option value="ja">JA · 日本語</option>
                        </KaonaSelect>
                      </div>

                      <div>
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.options.translateConf")}
                        </label>
                        <KaonaSelect
                          value={settings.conference_live_translate_to || "en"}
                          onChange={(e) =>
                            handleUpdateSetting("conference_live_translate_to", e.target.value)
                          }
                          className={`w-full px-3 py-2 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="off">{t("settings.options.translateOff")}</option>
                          <option value="en">EN · English</option>
                          <option value="fr">FR · Français</option>
                          <option value="es">ES · Español</option>
                          <option value="de">DE · Deutsch</option>
                        </KaonaSelect>
                      </div>

                      <label
                        className={`p-2.5 rounded-xl border flex items-center gap-2 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.voice_translation_commands !== false}
                          onChange={(e) =>
                            handleUpdateSetting("voice_translation_commands", e.target.checked)
                          }
                          className="w-4 h-4 rounded cursor-pointer shrink-0 accent-[#c4a8ff]"
                        />
                        <span className="truncate">{t("settings.options.voiceTransCmds")}</span>
                      </label>
                    </div>
                  </div>

                  {/* GPU VRAM Governor & Kaona Suite Local Bridge */}
                  <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                    <div className="flex items-center justify-between flex-wrap gap-2">
                      <div>
                        <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
                          <Cpu className="w-4 h-4 text-[#c4a8ff]" />
                          <span>{t("settings.vram.title")}</span>
                        </h3>
                        <p className={`text-xs mt-0.5 ${textSecondary}`}>
                          {t("settings.vram.desc")}
                        </p>
                      </div>
                      <button
                        type="button"
                        onClick={async () => {
                          await apiFetch("/api/suite/vram/release", { method: "POST" }).catch(() => {});
                          setVramFreedFlash(true);
                          window.setTimeout(() => setVramFreedFlash(false), 2000);
                          loadCore();
                        }}
                        className={`px-3 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnSecondary}`}
                      >
                        {vramFreedFlash ? t("settings.vram.freed") : t("settings.vram.freeNow")}
                      </button>
                    </div>

                    {suiteBridgeStatus?.gpu?.available && (
                      <div className={`p-3 rounded-xl border space-y-2 text-xs ${bgSubtle}`}>
                        <div className="flex items-center justify-between flex-wrap gap-2">
                          <span className={`font-semibold ${textPrimary}`}>
                            {suiteBridgeStatus.gpu.gpu_name}
                          </span>
                          <span className="font-mono text-[#68bdb0]">
                            Kaona Flow : ~{suiteBridgeStatus.kaona_estimated_vram_mb ?? 0} MB • GPU :{" "}
                            {suiteBridgeStatus.gpu.used_mb} / {suiteBridgeStatus.gpu.total_mb} MB
                          </span>
                        </div>
                        <div className="w-full h-2 rounded-full bg-white/10 overflow-hidden">
                          <div
                            className="h-full bg-gradient-to-r from-[#68bdb0] to-[#c4a8ff] transition-all"
                            style={{
                              width: `${Math.min(
                                100,
                                Math.round(
                                  ((suiteBridgeStatus.gpu.used_mb || 0) /
                                    Math.max(1, suiteBridgeStatus.gpu.total_mb || 1)) *
                                    100
                                )
                              )}%`,
                            }}
                          />
                        </div>
                      </div>
                    )}

                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.vram_saver_mode !== false}
                          onChange={(e) => handleUpdateSetting("vram_saver_mode", e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <span>{t("settings.vram.saverMode")}</span>
                      </label>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.vram_auto_yield_pressure !== false}
                          onChange={(e) =>
                            handleUpdateSetting("vram_auto_yield_pressure", e.target.checked)
                          }
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <span>{t("settings.vram.autoYield")}</span>
                      </label>

                      <div>
                        <label className={`block text-[11px] font-medium mb-1 ${textSecondary}`}>
                          {t("settings.vram.idleLabel")}
                        </label>
                        <KaonaSelect
                          value={String(settings.vram_idle_unload_minutes ?? 0)}
                          onChange={(e) =>
                            handleUpdateSetting("vram_idle_unload_minutes", Number(e.target.value))
                          }
                          className={`w-full px-3 py-2.5 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
                        >
                          <option value="0">{t("settings.vram.idleNever")}</option>
                          <option value="5">{t("settings.vram.idleMin", { min: 5 })}</option>
                          <option value="10">{t("settings.vram.idleMin", { min: 10 })}</option>
                          <option value="20">{t("settings.vram.idleMin", { min: 20 })}</option>
                        </KaonaSelect>
                      </div>

                      <label
                        className={`p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none self-end ${bgSubtle} ${textPrimary}`}
                      >
                        <KaonaToggleCheckbox
                          checked={settings.suite_bridge_enabled !== false}
                          onChange={(e) =>
                            handleUpdateSetting("suite_bridge_enabled", e.target.checked)
                          }
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0"
                        />
                        <span>{t("settings.vram.suiteBridge")}</span>
                      </label>
                    </div>
                  </div>

                  {/* Neural Studio Voice Filter (GTCRN) & Opus Audio Compression / Disk Retention */}
                  <StudioVoiceAndStorageCards
                    isDark={isDark}
                    bgCard={bgCard}
                    bgSubtle={bgSubtle}
                    textPrimary={textPrimary}
                    textSecondary={textSecondary}
                    btnPrimary={btnPrimary}
                    btnSecondary={btnSecondary}
                    settings={settings}
                    onUpdateSetting={handleUpdateSetting}
                  />

                  {/* Hardware-Aware Local Whisper Models & Neural CPU Speaker Diarization (WeSpeaker ONNX) */}
                  <HardwareModelsAndDiarizationCards
                    isDark={isDark}
                    bgCard={bgCard}
                    bgSubtle={bgSubtle}
                    textPrimary={textPrimary}
                    textSecondary={textSecondary}
                    btnPrimary={btnPrimary}
                    btnSecondary={btnSecondary}
                    settings={settings}
                    onUpdateSetting={handleUpdateSetting}
                  />
                </div>
              )}

              {/* ─── SECTION 3: SHORTCUTS ─── */}
              {settingsSection === "shortcuts" && (
                <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                  <div className="flex items-center justify-between flex-wrap gap-2">
                    <div>
                      <h3 className={`text-sm font-semibold ${textPrimary}`}>
                        {t("settings.shortcuts.title")}
                      </h3>
                      <p className={`text-xs mt-0.5 ${textSecondary}`}>
                        {t("settings.shortcuts.desc")}
                      </p>
                    </div>
                    <button
                      type="button"
                      onClick={async () => {
                        const defaults = {
                          shortcut_ptt: "RightCtrl",
                          shortcut_ptt_alt: "Ctrl+Win",
                          shortcut_handsfree: "Ctrl+Shift+Alt",
                          shortcut_command: "Alt+:",
                          shortcut_selection_rewrite: "Alt+:",
                          shortcut_quick_rephrase: "Alt+;",
                          shortcut_quick_rephrase_prev: "Alt+Shift+;",
                          shortcut_prompt_architect: "Alt+Shift+A",
                          shortcut_vision_aware: "Alt+!",
                          shortcut_context_basket: "Alt+Shift+!",
                          shortcut_conference_bookmark: "Alt+B",
                          shortcut_email_reply: "Alt+M",
                          shortcut_paste_last: "Shift+Alt+Z",
                          shortcut_dismiss: "Shift+Escape",
                        };
                        setSettings((prev: any) => ({ ...prev, ...defaults }));
                        await apiFetch("/api/settings", {
                          method: "PUT",
                          body: JSON.stringify(defaults),
                        }).catch(() => {});
                      }}
                      className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${btnSecondary}`}
                    >
                      {t("settings.shortcuts.reset")}
                    </button>
                  </div>

                  <div className="divide-y divide-white/[0.06]">
                    {[
                      "shortcut_ptt",
                      "shortcut_handsfree",
                      "shortcut_email_reply",
                      "shortcut_prompt_architect",
                      "shortcut_selection_rewrite",
                      "shortcut_quick_rephrase",
                      "shortcut_quick_rephrase_prev",
                      "shortcut_vision_aware",
                      "shortcut_context_basket",
                      "shortcut_conference_bookmark",
                      "shortcut_ptt_alt",
                      "shortcut_paste_last",
                      "shortcut_dismiss",
                    ].map((scKey) => {
                      const isRecording = recordingShortcutKey === scKey;
                      const isAzerty = (settings.keyboard_layout || "azerty") === "azerty";
                      return (
                        <div
                          key={scKey}
                          className="flex items-center justify-between gap-3 py-2.5 first:pt-0 last:pb-0"
                        >
                          <span className={`text-xs font-medium ${textPrimary}`}>
                            {t(`sc.${scKey}` as TranslationKey)}
                          </span>
                          <div className="flex items-center gap-2 shrink-0">
                            <button
                              type="button"
                              onClick={() => {
                                if (isRecording) {
                                  setRecordingShortcutKey(null);
                                  setRecordedParts([]);
                                  recordedPartsRef.current = [];
                                } else {
                                  setRecordingShortcutKey(scKey);
                                  setRecordedParts([]);
                                  recordedPartsRef.current = [];
                                }
                              }}
                              onMouseDown={(e) => {
                                if (!isRecording) return;
                                if (e.button === 1 || e.button === 3 || e.button === 4) {
                                  e.preventDefault();
                                  e.stopPropagation();
                                  const mName =
                                    e.button === 3 ? "Mouse4" : e.button === 4 ? "Mouse5" : "MouseMiddle";
                                  setRecordingShortcutKey(null);
                                  setRecordedParts([]);
                                  recordedPartsRef.current = [];
                                  handleUpdateSetting(scKey, mName);
                                }
                              }}
                              onKeyDown={(e) => {
                                if (!isRecording) return;
                                e.preventDefault();
                                e.stopPropagation();
                                // src/shortcutKeys.ts (tested by scripts/check-shortcuts.mjs).
                                const uniq = recordShortcutParts(e, { os: CURRENT_OS, azerty: isAzerty });
                                if (uniq === null) {
                                  // A key it cannot name (Return, arrows…): keep listening rather
                                  // than save its modifiers alone ("Ctrl").
                                  recordedPartsRef.current = [];
                                  setRecordedParts([]);
                                } else if (uniq.length > 0) {
                                  recordedPartsRef.current = uniq;
                                  setRecordedParts(uniq);
                                }
                              }}
                              onKeyUp={() => {
                                if (!isRecording || recordedPartsRef.current.length === 0) return;
                                const combo = recordedPartsRef.current.join("+");
                                setRecordingShortcutKey(null);
                                setRecordedParts([]);
                                recordedPartsRef.current = [];
                                handleUpdateSetting(scKey, combo);
                              }}
                              className={`px-3 py-1.5 rounded-lg border text-xs font-mono transition cursor-pointer ${
                                isRecording ? calloutLumen : `${bgSubtle} ${textPrimary}`
                              }`}
                            >
                              {isRecording
                                ? recordedParts.length > 0
                                  ? shortcutLabel(recordedParts.join("+"))
                                  : t("settings.shortcuts.listening")
                                : shortcutLabel(settings[scKey]) || t("settings.shortcuts.define")}
                            </button>
                            {/* Applied on blur / Enter, not on every keystroke: a half-typed "Ctrl+"
                                was saved as bare Control and started dictations while typing. */}
                            <input
                              key={`${scKey}:${settings[scKey] || ""}`}
                              type="text"
                              defaultValue={settings[scKey] || ""}
                              onBlur={(e) => {
                                const next = e.target.value.trim();
                                if (next !== (settings[scKey] || "")) handleUpdateSetting(scKey, next);
                              }}
                              onKeyDown={(e) => {
                                if (e.key === "Enter") (e.target as HTMLInputElement).blur();
                              }}
                              className={`w-28 px-2 py-1.5 rounded-lg border text-[11px] font-mono text-center focus:outline-none ${bgSubtle} ${textSecondary}`}
                            />
                          </div>
                        </div>
                      );
                    })}
                  </div>
                </div>
              )}

              {/* ─── SECTION 4: VOICE COMMANDS ─── */}
              {settingsSection === "voice_commands" && (
                <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
                  <div className="flex items-center justify-between flex-wrap gap-2">
                    <div>
                      <div className="flex items-center gap-2">
                        <h3 className={`text-sm font-semibold ${textPrimary}`}>
                          {t("settings.vc.title")}
                        </h3>
                        <span className="text-[10.5px] px-2 py-0.5 rounded-full bg-[#68bdb0]/20 text-[#9fd9cf] font-mono">
                          {t("settings.vc.activeCount", {
                            enabled: voiceCommandsCatalog.filter((c) => c.enabled !== false).length,
                            total: voiceCommandsCatalog.length || 26,
                          })}
                        </span>
                      </div>
                      <p className={`text-xs mt-0.5 ${textSecondary}`}>{t("settings.vc.desc")}</p>
                    </div>
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        onClick={() => handleToggleAllVoiceCommands(true)}
                        className={`px-3 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnSecondary}`}
                      >
                        {t("settings.vc.enableAll")}
                      </button>
                      <button
                        type="button"
                        onClick={() => handleToggleAllVoiceCommands(false)}
                        className={`px-3 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnSecondary}`}
                      >
                        {t("settings.vc.disableAll")}
                      </button>
                    </div>
                  </div>

                  <div className="space-y-3.5">
                    {(["punctuation", "formatting", "ai_modes", "quick_actions"] as const).map((cat) => {
                      const groupCmds = voiceCommandsCatalog.filter((c) => c.category === cat);
                      if (groupCmds.length === 0) return null;
                      return (
                        <div key={cat} className={`p-3.5 rounded-2xl border space-y-2.5 ${bgSubtle}`}>
                          <div className="flex items-center justify-between gap-2">
                            <span className={`text-xs font-semibold ${textPrimary}`}>
                              {t(`settings.vc.cat.${cat}` as TranslationKey)}
                            </span>
                            <div className="flex items-center gap-2 text-[11px]">
                              <button
                                type="button"
                                onClick={() => handleToggleAllVoiceCommands(true, cat)}
                                className="text-[#9fd9cf] hover:underline cursor-pointer"
                              >
                                {t("settings.vc.enableCat")}
                              </button>
                              <span className={textMuted}>•</span>
                              <button
                                type="button"
                                onClick={() => handleToggleAllVoiceCommands(false, cat)}
                                className={`${textMuted} hover:underline cursor-pointer`}
                              >
                                {t("settings.vc.disableCat")}
                              </button>
                            </div>
                          </div>

                          <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                            {groupCmds.map((cmd) => {
                              const isOn = cmd.enabled !== false;
                              return (
                                <label
                                  key={cmd.id}
                                  className={`p-2.5 rounded-xl border flex items-start justify-between gap-2.5 cursor-pointer select-none transition ${
                                    isOn
                                      ? `${bgCard} border-white/15`
                                      : "bg-black/15 border-white/5 opacity-60"
                                  }`}
                                >
                                  <div className="flex items-start gap-2 min-w-0">
                                    <KaonaToggleCheckbox
                                      checked={isOn}
                                      onChange={(e) =>
                                        handleToggleVoiceCommand(cmd.id, e.target.checked)
                                      }
                                      className="w-4 h-4 mt-0.5 rounded cursor-pointer shrink-0 accent-[#c4a8ff]"
                                    />
                                    <div className="min-w-0">
                                      <div className={`text-xs font-semibold ${textPrimary}`}>
                                        {cmd.title || cmd.label}
                                      </div>
                                      <div className="text-[10.5px] font-mono text-[#9fd9cf] mt-0.5 truncate">
                                        {Array.isArray(cmd.triggers) ? cmd.triggers.join(" • ") : ""}
                                      </div>
                                    </div>
                                  </div>
                                  <span
                                    className={`text-[10px] px-2 py-0.5 rounded-full font-semibold shrink-0 ${
                                      isOn
                                        ? "bg-[#68bdb0]/20 text-[#9fd9cf]"
                                        : "bg-white/5 text-[#8a8984]"
                                    }`}
                                  >
                                    {isOn ? "ON" : "OFF"}
                                  </span>
                                </label>
                              );
                            })}
                          </div>
                        </div>
                      );
                    })}
                  </div>
                </div>
              )}

              {/* ─── SECTION 5: ACCOUNT & API KEYS ─── */}
              {settingsSection === "account" && (
                <div className="space-y-4">
                  {IS_MAC ? (
                    <MacPermissionsCard
                      bgCard={bgCard}
                      textPrimary={textPrimary}
                      textSecondary={textSecondary}
                      btnSecondary={btnSecondary}
                    />
                  ) : IS_LINUX ? (
                    <LinuxPermissionsCard
                      bgCard={bgCard}
                      bgSubtle={bgSubtle}
                      textPrimary={textPrimary}
                      textSecondary={textSecondary}
                      btnSecondary={btnSecondary}
                    />
                  ) : null}

                  {/* 1-Click 100% Strict Local Sovereignty, Encrypted .kaona-backup Vault & Windows UIPI Admin Bridge */}
                  <SovereigntyVaultAndUipiCards
                    isDark={isDark}
                    bgCard={bgCard}
                    bgSubtle={bgSubtle}
                    textPrimary={textPrimary}
                    textSecondary={textSecondary}
                    btnPrimary={btnPrimary}
                    btnSecondary={btnSecondary}
                    settings={settings}
                    onUpdateSetting={handleUpdateSetting}
                    onVaultRestored={() => loadAll(true)}
                  />

                  <KaonaIdCard
                    bgCard={bgCard}
                    textPrimary={textPrimary}
                    textSecondary={textSecondary}
                    textMuted={textMuted}
                    btnPrimary={btnPrimary}
                    btnSecondary={btnSecondary}
                  />

                  {/* Administrator (isAdmin from /v1/auth/me): its own options, and a preview as a standard
                      account sees the app (kaona:previewNonAdmin). Never shown to a standard account. */}
                  {adminMode.isAdmin && (
                    <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
                      <div>
                        <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
                          <ShieldCheck className="w-4 h-4" />
                          <span>{t("settings.admin.title")}</span>
                        </h3>
                        <p className={`text-xs mt-0.5 ${textSecondary}`}>{t("settings.admin.desc")}</p>
                      </div>
                      <label
                        className={`p-3 rounded-xl border flex items-start gap-2.5 text-xs cursor-pointer select-none ${
                          adminMode.previewNonAdmin ? calloutLumen : `${bgSubtle} ${textPrimary}`
                        }`}
                      >
                        <KaonaToggleCheckbox
                          checked={adminMode.previewNonAdmin}
                          onChange={(e) => setPreviewNonAdmin(e.target.checked)}
                          className="w-4 h-4 rounded cursor-pointer accent-[#c4a8ff] shrink-0 mt-0.5"
                        />
                        <span>
                          <span className="font-medium">{t("settings.admin.previewNonAdmin")}</span>
                          <span className={`block mt-0.5 ${textSecondary}`}>{t("settings.admin.previewNonAdminDesc")}</span>
                        </span>
                      </label>
                    </div>
                  )}

                  {/* Mobile Continuity Mic QR Pairing, Local MCP Server & OTA Updater */}
                  <MobileMcpAndOtaCards
                    isDark={isDark}
                    bgCard={bgCard}
                    bgSubtle={bgSubtle}
                    textPrimary={textPrimary}
                    textSecondary={textSecondary}
                    btnPrimary={btnPrimary}
                    btnSecondary={btnSecondary}
                    settings={settings}
                    onUpdateSetting={handleUpdateSetting}
                    versionInfo={versionInfo}
                  />

                  {/* Concise Privacy Guarantee */}
                  <div className={`p-4 rounded-2xl border flex items-center gap-3 ${calloutLumen}`}>
                    <div className="w-9 h-9 rounded-xl bg-[#68bdb0]/20 border border-[#68bdb0]/40 flex items-center justify-center text-[#9fd9cf] shrink-0">
                      <ShieldCheck className="w-4 h-4" />
                    </div>
                    <div className="min-w-0">
                      <div className={`text-xs font-semibold ${textPrimary}`}>
                        {t("settings.privacy.title")}
                      </div>
                      <div className={`text-[11px] mt-0.5 ${textSecondary}`}>
                        {t("settings.privacy.desc")}
                      </div>
                    </div>
                  </div>

                  {/* Personal Cloud API Keys Vault */}
                  <form
                    onSubmit={handleSaveKeys}
                    className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}
                  >
                    <div className="flex items-center justify-between flex-wrap gap-2">
                      <div>
                        <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
                          <KeyRound className="w-4 h-4 text-[#c4a8ff]" />
                          <span>{t("settings.keys.title")}</span>
                        </h3>
                        <p className={`text-xs mt-0.5 ${textSecondary}`}>
                          {t("settings.keys.desc")}
                        </p>
                      </div>
                      <div className="flex items-center gap-2">
                        {Object.values(maskedKeys || {}).some((k: any) => k?.configured) && (
                          <button
                            type="button"
                            onClick={async () => {
                              const res = await apiFetch("/api/keys", { method: "DELETE" });
                              setMaskedKeys(res || {});
                              try {
                                localStorage.removeItem("kaona_cached_masked_keys");
                              } catch {}
                              loadCore();
                            }}
                            className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer text-red-300 hover:text-red-200 ${btnSecondary}`}
                          >
                            {t("settings.keys.clear")}
                          </button>
                        )}
                        <button
                          type="button"
                          onClick={handleTestLlm}
                          disabled={testingLlm}
                          className={`px-3 py-1.5 rounded-xl text-xs cursor-pointer ${btnSecondary}`}
                        >
                          {testingLlm ? t("settings.keys.testing") : t("settings.keys.test")}
                        </button>
                        <button
                          type="submit"
                          className={`px-4 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnPrimary}`}
                        >
                          {t("settings.keys.save")}
                        </button>
                      </div>
                    </div>

                    {llmStatus?.cloud_warning && (
                      <div className="p-2.5 rounded-xl bg-[#2a1d12]/80 border border-[#f57c00]/40 text-[11px] text-[#ffb74d] flex items-center justify-between gap-3 flex-wrap">
                        <span><InlineIcon icon={AlertTriangle} size={12} />{llmStatus.cloud_warning}</span>
                        {ollamaStatus?.available && settings.llm_provider !== "ollama" && (
                          <button
                            type="button"
                            onClick={() => handleUpdateSetting("llm_provider", "ollama")}
                            className="px-2.5 py-1 rounded-lg bg-[#68bdb0] hover:bg-[#7cd0c3] text-[#0c0d10] font-semibold cursor-pointer"
                          >
                            Ollama Local
                          </button>
                        )}
                      </div>
                    )}

                    <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
                      {[
                        {
                          key: "GEMINI_API_KEY",
                          label: "Google Gemini",
                          linkLabel: "AI Studio",
                          linkUrl: "https://aistudio.google.com/app/apikey",
                          hint: "AIzaSy…",
                        },
                        {
                          key: "XAI_API_KEY",
                          label: "xAI Grok",
                          linkLabel: "xAI Console",
                          linkUrl: "https://console.x.ai/",
                          hint: "xai-…",
                        },
                        {
                          key: "DEEPSEEK_API_KEY",
                          label: "DeepSeek V3 / R1",
                          linkLabel: "DeepSeek",
                          linkUrl: "https://platform.deepseek.com/api_keys",
                          hint: "sk-…",
                        },
                        {
                          key: "ANTHROPIC_API_KEY",
                          label: "Anthropic Claude",
                          linkLabel: "Anthropic",
                          linkUrl: "https://console.anthropic.com/settings/keys",
                          hint: "sk-ant-…",
                        },
                        {
                          key: "OPENAI_API_KEY",
                          label: "OpenAI GPT-4o",
                          linkLabel: "OpenAI",
                          linkUrl: "https://platform.openai.com/api-keys",
                          hint: "sk-…",
                        },
                      ].map((item) => {
                        const info = maskedKeys[item.key];
                        return (
                          <div key={item.key} className={`p-3 rounded-xl border space-y-2 ${bgSubtle}`}>
                            <div className="flex items-center justify-between gap-2">
                              <span className={`text-xs font-semibold ${textPrimary}`}>{item.label}</span>
                              <button
                                type="button"
                                onClick={() => openExternalUrl(item.linkUrl)}
                                className="inline-flex items-center gap-1 px-2 py-0.5 rounded-lg text-[11px] font-medium bg-[#c4a8ff]/15 hover:bg-[#c4a8ff]/25 text-[#e5d8ff] border border-[#c4a8ff]/35 cursor-pointer transition"
                              >
                                <ExternalLink className="w-3 h-3" />
                                <span>{item.linkLabel}</span>
                              </button>
                            </div>

                            <div className="flex items-center gap-2">
                              <input
                                type="password"
                                value={keyInputs[item.key] || ""}
                                onChange={(e) =>
                                  setKeyInputs((prev) => ({ ...prev, [item.key]: e.target.value }))
                                }
                                placeholder={
                                  info?.configured
                                    ? t("settings.keys.activePlaceholder", { masked: info.masked })
                                    : t("settings.keys.emptyPlaceholder", { hint: item.hint })
                                }
                                className={`flex-1 px-3 py-2 rounded-xl border text-xs ${
                                  info?.configured ? "border-[#68bdb0]/50" : ""
                                } ${bgCard} ${textPrimary}`}
                              />
                              {info?.configured && (
                                <button
                                  type="button"
                                  onClick={async () => {
                                    const res = await apiFetch(
                                      `/api/keys?key=${encodeURIComponent(item.key)}`,
                                      { method: "DELETE" }
                                    );
                                    setMaskedKeys(res || {});
                                    loadCore();
                                  }}
                                  className={`px-2.5 py-2 rounded-xl text-xs cursor-pointer text-zinc-400 hover:text-red-300 ${btnSecondary}`}
                                >
                                  ✕
                                </button>
                              )}
                            </div>
                          </div>
                        );
                      })}
                    </div>

                    {testResult && (
                      <div className={`p-3 rounded-xl border text-xs space-y-1 ${bgSubtle}`}>
                        <div className={`flex items-center justify-between font-semibold ${textPrimary}`}>
                          <span>
                            {testResult.provider} ({testResult.model})
                          </span>
                          <span className="font-mono text-[#68bdb0]">{testResult.latency_ms} ms</span>
                        </div>
                        <div className={textSecondary}>{testResult.input}</div>
                        <div className={`font-medium ${textPrimary}`}>{testResult.output}</div>
                      </div>
                    )}
                  </form>
                </div>
              )}
            </div>
          )}
      </main>

      <BugReportModal
        open={bugModalOpen}
        onClose={() => setBugModalOpen(false)}
        version={versionInfo?.version || "2.6.1"}
        isDark={isDark}
        diagnostics={{
          engineState,
          whisperModel: settings.whisper_model || whisperStatus?.model_name,
          whisperDevice: whisperStatus?.device,
          computeType: whisperStatus?.compute_type,
          gpuName: suiteBridgeStatus?.gpu?.gpu_name,
          vramUsedMb: suiteBridgeStatus?.gpu?.used_mb,
          strictLocalOnly: Boolean(settings.strict_local_only),
          uipiBridgeRunning: Boolean(uipiBridgeInfo?.bridge_running || uipiBridgeInfo?.engine_elevated),
          diarizationBackend: diarizationInfo?.active_backend || "cepstral_64",
        }}
      />

      <AskMemoryModal
        open={askMemoryOpen}
        isDark={isDark}
        onClose={() => setAskMemoryOpen(false)}
        onOpenConference={(confId) => {
          setActiveConferenceId(confId);
          setActiveTab("conference");
        }}
        onOpenNotesTab={() => setActiveTab("notes")}
      />

      <OnboardingTour
        open={onboardingOpen}
        isDark={isDark}
        liveBars={liveBars}
        pttShortcut={settings.shortcut_ptt || "RightCtrl"}
        studioVoiceEnabled={Boolean(settings.studio_voice_enabled)}
        userDisplayName={settings.user_display_name || ""}
        onUpdateSetting={handleUpdateSetting}
        onOpenAskMemory={() => {
          setOnboardingOpen(false);
          setAskMemoryOpen(true);
        }}
        onJumpToAccountSettings={() => {
          setActiveTab("settings");
          setSettingsSection("account");
        }}
        onCompleteOrSkip={() => {
          setOnboardingOpen(false);
          try {
            localStorage.setItem("kaona_onboarding_seen", "1");
          } catch {}
          if (!settings.onboarding_completed) {
            handleUpdateSetting("onboarding_completed", true);
          }
        }}
      />
    </div>
  );
};
