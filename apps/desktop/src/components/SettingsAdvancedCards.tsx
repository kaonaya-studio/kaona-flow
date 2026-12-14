import React, { useEffect, useRef, useState } from "react";
import {
  BookOpen,
  Check,
  Copy,
  Database,
  Cpu,
  Download,
  Fingerprint,
  Globe,
  HardDrive,
  Lock,
  Mic,
  Package,
  QrCode,
  RefreshCw,
  ShieldCheck,
  Smartphone,
  Sparkles,
  TriangleAlert,
  Upload,
  Users,
  Volume2,
  X,
} from "lucide-react";
import {
  apiFetch,
  AudioStorageStats,
  DiarizationStatus,
  MobilePairingInfo,
  openEngineSocket,
  StudioVoiceStatus,
  UipiBridgeStatus,
  VaultInspectResult,
  VaultSummary,
  WhisperHardwareModelStatus,
  WhisperModelDownloadState,
} from "../api";
import { useI18n } from "../i18n/I18nContext";
import { KaonaToggleCheckbox } from "./KaonaMotionKit";
import { IS_MAC, IS_WIN, IS_WINDOWS_STORE } from "../platform";
import { KaonaSelect } from "./KaonaSelect";

interface SharedCardThemeProps {
  isDark: boolean;
  bgCard: string;
  bgSubtle: string;
  textPrimary: string;
  textSecondary: string;
  btnPrimary: string;
  btnSecondary: string;
  settings: Record<string, any>;
  onUpdateSetting: (key: string, value: any) => void;
}

export const StudioVoiceAndStorageCards: React.FC<SharedCardThemeProps> = ({
  isDark,
  bgCard,
  bgSubtle,
  textPrimary,
  textSecondary,
  btnPrimary,
  btnSecondary,
  settings,
  onUpdateSetting,
}) => {
  const { t } = useI18n();

  const [svStatus, setSvStatus] = useState<StudioVoiceStatus | null>(null);
  const [abLoading, setAbLoading] = useState(false);
  const [abPreview, setAbPreview] = useState<{
    original_wav_base64: string;
    enhanced_wav_base64: string;
    metrics?: { noise_floor_drop_db?: number; latency_ms?: number };
  } | null>(null);
  const [abError, setAbError] = useState<string | null>(null);

  const [storageStats, setStorageStats] = useState<AudioStorageStats | null>(null);
  const [compressing, setCompressing] = useState(false);
  const [cleaning, setCleaning] = useState(false);
  const [storageFlash, setStorageFlash] = useState<string | null>(null);

  const loadBoth = async () => {
    try {
      const [sv, st] = await Promise.all([
        apiFetch<StudioVoiceStatus>("/api/audio/studio-voice/status"),
        apiFetch<AudioStorageStats>("/api/storage/stats"),
      ]);
      setSvStatus(sv);
      setStorageStats(st);
    } catch {}
  };

  useEffect(() => {
    loadBoth();
  }, [settings.studio_voice_enabled, settings.audio_retention_days]);

  const handleBuildAbPreview = async () => {
    setAbLoading(true);
    setAbError(null);
    try {
      const res = await apiFetch<any>("/api/audio/studio-voice/preview", {
        method: "POST",
        body: JSON.stringify({ strength: Number(settings.studio_voice_strength ?? 0.85) }),
      });
      setAbPreview(res);
    } catch (err: any) {
      setAbError(err?.message || t("adv.studioVoice.abError"));
    } finally {
      setAbLoading(false);
    }
  };

  const handleCompressWavs = async () => {
    setCompressing(true);
    setStorageFlash(null);
    try {
      const res = await apiFetch<any>("/api/storage/compress", { method: "POST" });
      if (res?.stats) setStorageStats(res.stats);
      setStorageFlash(
        t("adv.compressedArchivesCompressedToOpus", { compressed: res.compressed, savedMb: res.saved_mb, elapsedMs: res.elapsed_ms })
      );
    } catch (err: any) {
      setStorageFlash(err?.message || t("adv.storage.compressError"));
    } finally {
      setCompressing(false);
    }
  };

  const handleRunCleanup = async () => {
    setCleaning(true);
    setStorageFlash(null);
    try {
      const res = await apiFetch<any>("/api/storage/cleanup", {
        method: "POST",
        body: JSON.stringify({ retention_days: Number(settings.audio_retention_days ?? 90) }),
      });
      if (res?.stats) setStorageStats(res.stats);
      setStorageFlash(
        t("adv.retentionAppliedDeletedfilesExpiredAudio", { deletedFiles: res.deleted_files, freedMb: res.freed_mb })
      );
    } catch {}
    setCleaning(false);
  };

  const svEnabled = Boolean(settings.studio_voice_enabled);
  const svStrength = Number(settings.studio_voice_strength ?? 0.85);

  return (
    <div className="space-y-4">
      {/* 1. Neural Studio Voice Filter (GTCRN) */}
      <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <div className="flex items-center gap-2 flex-wrap">
              <h3 className={`text-sm font-semibold flex items-center gap-1.5 ${textPrimary}`}>
                <Mic className="w-4 h-4 text-[#c4a8ff]" />
                <span>{t("adv.neuralStudioVoiceFilterGtcrn")}</span>
              </h3>
              <span className="px-2 py-0.5 rounded-full text-[10px] font-mono bg-[#68bdb0]/20 text-[#9fd9cf]">
                0 MB VRAM • CPU ONNX
              </span>
              {svStatus?.nvidia_broadcast_detected && (
                <span className="px-2 py-0.5 rounded-full text-[10px] font-semibold bg-emerald-500/20 text-emerald-300">
                  NVIDIA Broadcast détecté (anti double-filtre)
                </span>
              )}
            </div>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.suppressesFanHumKeyboardClicks")}
            </p>
          </div>

          <KaonaToggleCheckbox
            aria-label={t("adv.neuralStudioVoiceFilterGtcrn")}
            checked={svEnabled}
            onChange={(e) => onUpdateSetting("studio_voice_enabled", e.target.checked)}
          />
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-12 gap-3 items-center">
          <div className={`sm:col-span-7 p-3 rounded-xl border flex items-center gap-3 ${bgSubtle}`}>
            <span className={`text-xs shrink-0 ${textSecondary}`}>
              {t("adv.studioMixStrength")}
            </span>
            <input
              type="range"
              min={0.35}
              max={1.0}
              step={0.05}
              value={svStrength}
              onChange={(e) => onUpdateSetting("studio_voice_strength", parseFloat(e.target.value))}
              className="flex-1 accent-[#c4a8ff] cursor-pointer"
            />
            <span className={`text-xs font-mono font-semibold w-10 text-end ${textPrimary}`}>
              {Math.round(svStrength * 100)}%
            </span>
          </div>

          <div className="sm:col-span-5 flex justify-end">
            <button
              type="button"
              onClick={handleBuildAbPreview}
              disabled={abLoading}
              className={`w-full sm:w-auto px-3.5 py-2.5 rounded-xl text-xs font-medium flex items-center justify-center gap-1.5 cursor-pointer ${btnSecondary}`}
            >
              <Volume2 className="w-3.5 h-3.5 text-[#c4a8ff]" />
              <span>
                {abLoading
                  ? t("adv.enhancing")
                  : t("adv.aBVoicePreview")}
              </span>
            </button>
          </div>
        </div>

        {abError && <div className="text-xs text-amber-300">{abError}</div>}

        {abPreview && (
          <div className={`p-3 rounded-xl border grid grid-cols-1 sm:grid-cols-2 gap-3 text-xs ${bgSubtle}`}>
            <div className="space-y-1">
              <div className={`font-medium ${textSecondary}`}>
                A • {t("adv.rawMicOriginal")}
              </div>
              <audio
                controls
                src={`data:audio/wav;base64,${abPreview.original_wav_base64}`}
                className="w-full h-8"
              />
            </div>
            <div className="space-y-1">
              <div className="font-semibold text-[#c4a8ff] flex items-center justify-between">
                <span>B • Studio Voice GTCRN</span>
                {abPreview.metrics?.noise_floor_drop_db !== undefined && (
                  <span className="font-mono text-[10.5px] text-emerald-300">
                    −{abPreview.metrics.noise_floor_drop_db} dB bruit ({abPreview.metrics.latency_ms} ms)
                  </span>
                )}
              </div>
              <audio
                controls
                src={`data:audio/wav;base64,${abPreview.enhanced_wav_base64}`}
                className="w-full h-8"
              />
            </div>
          </div>
        )}
      </div>

      {/* 2. Audio Opus Compression & Disk Retention Policy */}
      <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
              <HardDrive className="w-4 h-4 text-[#68bdb0]" />
              <span>
                {t("adv.opusAudioCompressionDiskRetention")}
              </span>
            </h3>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.automaticallyCompressesDictationsMeeting")}
            </p>
          </div>

          {storageStats && (
            <div className="px-3 py-1.5 rounded-xl bg-[#68bdb0]/15 border border-[#68bdb0]/35 text-xs font-mono text-[#9fd9cf]">
              {storageStats.total_mb} Mo ({storageStats.opus_count} Opus • {storageStats.wav_count} WAV)
            </div>
          )}
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-12 gap-3 items-center">
          <label
            className={`sm:col-span-5 p-3 rounded-xl border flex items-center gap-2.5 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
          >
            <KaonaToggleCheckbox
              checked={settings.audio_opus_compression !== false}
              onChange={(e) => onUpdateSetting("audio_opus_compression", e.target.checked)}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span>{t("adv.autoCompressToOpus28")}</span>
          </label>

          <div className="sm:col-span-4">
            <KaonaSelect
              value={String(settings.audio_retention_days ?? 90)}
              onChange={(e) => onUpdateSetting("audio_retention_days", parseInt(e.target.value, 10))}
              className={`w-full px-3 py-2.5 rounded-xl border text-xs ${bgSubtle} ${textPrimary}`}
            >
              <option value="7">{t("adv.keepAudio7Days")}</option>
              <option value="30">{t("adv.keepAudio30Days")}</option>
              <option value="90">{t("adv.keepAudio90Days")}</option>
              <option value="365">{t("adv.keepAudio1Year")}</option>
              <option value="0">{t("adv.keepAudioForever")}</option>
            </KaonaSelect>
          </div>

          <div className="sm:col-span-3 flex justify-end gap-2">
            {storageStats && storageStats.wav_count > 0 ? (
              <button
                type="button"
                onClick={handleCompressWavs}
                disabled={compressing}
                className={`w-full px-3 py-2.5 rounded-xl text-xs font-semibold flex items-center justify-center gap-1.5 cursor-pointer ${btnPrimary}`}
              >
                <RefreshCw className={`w-3.5 h-3.5 ${compressing ? "animate-spin" : ""}`} />
                <span className="truncate">
                  {compressing
                    ? "Opus…"
                    : t("adv.compressEstimatedopussavingsmbMb", { estimatedOpusSavingsMb: storageStats.estimated_opus_savings_mb })}
                </span>
              </button>
            ) : (
              <button
                type="button"
                onClick={handleRunCleanup}
                disabled={cleaning}
                className={`w-full px-3 py-2.5 rounded-xl text-xs font-medium cursor-pointer ${btnSecondary}`}
              >
                {cleaning ? "…" : t("adv.cleanExpired")}
              </button>
            )}
          </div>
        </div>

        {storageFlash && <div className="text-xs text-[#9fd9cf] font-medium">{storageFlash}</div>}
      </div>
    </div>
  );
};

export const MobileMcpAndOtaCards: React.FC<SharedCardThemeProps & { versionInfo: any }> = ({
  isDark,
  bgCard,
  bgSubtle,
  textPrimary,
  textSecondary,
  btnPrimary,
  btnSecondary,
  versionInfo,
}) => {
  const { t } = useI18n();

  const [pairing, setPairing] = useState<MobilePairingInfo | null>(null);
  const [qrMode, setQrMode] = useState<"continuity" | "native" | "legacy">("native");
  const [selectedIp, setSelectedIp] = useState<string>("");
  const [copiedId, setCopiedId] = useState<string | null>(null);

  const [mcpInfo, setMcpInfo] = useState<any>(null);
  const [showMcpTools, setShowMcpTools] = useState(false);

  const [otaInfo, setOtaInfo] = useState<any>(null);
  const [otaBusy, setOtaBusy] = useState(false);

  const loadPairing = async (ipArg?: string, newCode = false) => {
    try {
      const params = new URLSearchParams();
      if (ipArg) params.set("ip", ipArg);
      // Code d'inscription créé seulement à l'ouverture de la carte ou sur « Nouveau code ».
      if (newCode) params.set("new_code", "1");
      const qs = params.toString() ? `?${params.toString()}` : "";
      const p = await apiFetch<MobilePairingInfo>(`/api/mobile/pairing${qs}`);
      setPairing(p);
      if (!selectedIp && p.selected_ip) setSelectedIp(p.selected_ip);
    } catch {}
  };

  useEffect(() => {
    loadPairing(undefined, true);
    // Code d'inscription (10 min) et liste des appareils : rafraîchis tant que la carte est ouverte.
    const timer = window.setInterval(() => loadPairing(), 20000);
    apiFetch("/api/mcp/info")
      .then(setMcpInfo)
      .catch(() => {});
    return () => window.clearInterval(timer);
  }, []);

  const copyText = async (txt: string, id: string) => {
    await navigator.clipboard.writeText(txt);
    setCopiedId(id);
    window.setTimeout(() => setCopiedId(null), 1600);
  };

  const handleCheckSignedOta = async () => {
    if (IS_WINDOWS_STORE) return; // the Store updates the app
    setOtaBusy(true);
    try {
      const res = await apiFetch("/api/version/check-update", { method: "POST" });
      setOtaInfo(res);
    } catch {}
    setOtaBusy(false);
  };

  const handleDownloadSignedOta = async () => {
    if (IS_WINDOWS_STORE) return;
    setOtaBusy(true);
    try {
      const res = await apiFetch("/api/version/download-update", { method: "POST" });
      setOtaInfo((prev: any) => ({ ...(prev || {}), download_state: res }));
    } catch {}
    setOtaBusy(false);
  };

  const handleApplySignedOta = async () => {
    if (IS_WINDOWS_STORE) return;
    await apiFetch("/api/version/apply-update", { method: "POST" });
  };

  const allIps = pairing ? [...(pairing.lan_ips || []), ...(pairing.tailscale_ips || [])] : [];
  const qrSvg = !pairing
    ? ""
    : qrMode === "continuity"
      ? pairing.qr_continuity_svg
      : qrMode === "legacy"
        ? pairing.qr_legacy_svg || ""
        : pairing.qr_native_svg;
  const qrLink = !pairing
    ? ""
    : qrMode === "continuity"
      ? pairing.continuity_url
      : qrMode === "legacy"
        ? pairing.legacy_deeplink_uri || ""
        : pairing.deeplink_uri;
  const formatCode = (code: string) => (code || "").replace(/^(\d{4})(\d{4})$/, "$1 $2");
  // La page /mic a son propre code ; l'appareil inscrit avec n'a que la dictée.
  const shownCode = !pairing ? "" : qrMode === "continuity" ? pairing.browser_enrollment_code || "" : pairing.enrollment_code;

  return (
    <div className="space-y-4">
      {/* 1. Mobile QR Code Pairing & Wireless Continuity Mic (TLS épinglé, code saisi, appareils révocables) */}
      <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
              <QrCode className="w-4 h-4 text-[#c4a8ff]" />
              <span>
                {t("adv.mobileQrPairingWirelessContinuity")}
              </span>
            </h3>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.pairingScanThenCode")}
            </p>
          </div>

          {pairing && (
            <button
              type="button"
              onClick={async () => {
                const next = await apiFetch<MobilePairingInfo>("/api/mobile/pairing/toggle", {
                  method: "POST",
                  body: JSON.stringify({ enabled: !pairing.enabled }),
                });
                setPairing(next);
              }}
              className={`px-3 py-1.5 rounded-xl text-xs font-semibold cursor-pointer transition ${
                pairing.enabled
                  ? "bg-emerald-500/20 text-emerald-300 border border-emerald-400/40"
                  : `${btnSecondary}`
              }`}
            >
              {pairing.enabled && (
                <span className="inline-block w-1.5 h-1.5 rounded-full bg-emerald-400 align-middle mr-1.5" />
              )}
              {pairing.enabled
                ? t("adv.gatewayActivePort", { port: pairing.port })
                : t("adv.gatewayPaused")}
            </button>
          )}
        </div>

        {pairing && (
          <div className="grid grid-cols-1 md:grid-cols-12 gap-4 items-start">
            {/* QR flush left with the title above and level with the mode tabs, not floating in the middle of its column */}
            <div className="md:col-span-4 flex flex-col items-start gap-2">
              {/* Le SVG est affiché comme image (aucun script possible), pas injecté en HTML. */}
              <div className="w-40 h-40 rounded-2xl overflow-hidden shadow-lg border border-white/15 bg-white p-1">
                <img
                  className="w-full h-full"
                  alt={t("adv.pairingQrCode")}
                  src={`data:image/svg+xml;charset=utf-8,${encodeURIComponent(qrSvg)}`}
                />
              </div>
              {qrMode !== "legacy" && (
                <div className={`w-40 p-2 rounded-xl border text-center ${bgSubtle}`}>
                  <div className={`text-[10px] uppercase tracking-wide ${textSecondary}`}>
                    {qrMode === "continuity" ? t("adv.pairingBrowserCode") : t("adv.pairingCode")}
                  </div>
                  <div className={`text-lg font-mono font-semibold tracking-[0.18em] ${textPrimary}`}>
                    {shownCode ? formatCode(shownCode) : "---- ----"}
                  </div>
                  {qrMode === "continuity" && shownCode && (
                    <div className={`text-[10px] ${textSecondary}`}>{t("adv.pairingBrowserCodeHint")}</div>
                  )}
                  <div className={`text-[10px] ${textSecondary}`}>
                    {shownCode
                      ? t("adv.pairingCodeExpires", { minutes: Math.max(1, Math.ceil((pairing.enrollment_expires_in || 0) / 60)) })
                      : t("adv.pairingNoCode")}
                  </div>
                  <button
                    type="button"
                    onClick={async () => {
                      const next = await apiFetch<MobilePairingInfo>("/api/mobile/pairing/code", { method: "POST" });
                      setPairing(next);
                    }}
                    className={`mt-1 px-2 py-0.5 rounded-lg text-[10px] inline-flex items-center gap-1 cursor-pointer ${btnSecondary}`}
                  >
                    <RefreshCw className="w-3 h-3" />
                    <span>{t("adv.pairingNewCode")}</span>
                  </button>
                </div>
              )}
            </div>

            <div className="md:col-span-8 space-y-3">
              <div className="flex items-center gap-1.5 flex-wrap">
                <button
                  type="button"
                  onClick={() => setQrMode("native")}
                  className={`px-3 py-1.5 rounded-xl text-xs font-medium border cursor-pointer inline-flex items-center gap-1.5 ${
                    qrMode === "native"
                      ? "bg-[#c4a8ff]/20 border-[#c4a8ff]/55 text-[#e6d8ff]"
                      : `${bgSubtle} ${textSecondary}`
                  }`}
                >
                  <Smartphone className="w-3.5 h-3.5" />
                  <span>{t("adv.nativeIosAndroidKeyboard")}</span>
                </button>
                <button
                  type="button"
                  onClick={() => setQrMode("continuity")}
                  className={`px-3 py-1.5 rounded-xl text-xs font-medium border cursor-pointer inline-flex items-center gap-1.5 ${
                    qrMode === "continuity"
                      ? "bg-[#c4a8ff]/20 border-[#c4a8ff]/55 text-[#e6d8ff]"
                      : `${bgSubtle} ${textSecondary}`
                  }`}
                >
                  <Mic className="w-3.5 h-3.5" />
                  <span>{t("adv.continuityMicZeroInstallWeb")}</span>
                </button>
                {pairing.legacy_enabled && pairing.legacy_deeplink_uri && (
                  <button
                    type="button"
                    onClick={() => setQrMode("legacy")}
                    className={`px-3 py-1.5 rounded-xl text-xs font-medium border cursor-pointer inline-flex items-center gap-1.5 ${
                      qrMode === "legacy"
                        ? "bg-amber-500/15 border-amber-400/50 text-amber-200"
                        : `${bgSubtle} ${textSecondary}`
                    }`}
                  >
                    <TriangleAlert className="w-3.5 h-3.5" />
                    <span>{t("adv.pairingLegacyQr")}</span>
                  </button>
                )}
              </div>

              {allIps.length > 1 && (
                <div className="flex items-center gap-2 text-xs">
                  <span className={textSecondary}>{t("adv.network")}</span>
                  <KaonaSelect
                    value={selectedIp}
                    onChange={(e) => {
                      setSelectedIp(e.target.value);
                      loadPairing(e.target.value);
                    }}
                    className={`px-2.5 py-1.5 rounded-xl border text-xs font-mono ${bgSubtle} ${textPrimary}`}
                  >
                    {pairing.lan_ips.map((ip) => (
                      <option key={ip} value={ip}>
                        Wi-Fi / LAN • {ip}
                      </option>
                    ))}
                    {pairing.tailscale_ips.map((ip) => (
                      <option key={ip} value={ip}>
                        Tailscale VPN • {ip}
                      </option>
                    ))}
                  </KaonaSelect>
                </div>
              )}

              <div className={`p-2.5 rounded-xl border flex items-center justify-between gap-2 text-xs font-mono ${bgSubtle}`}>
                <span className={`truncate ${textPrimary}`}>{qrLink}</span>
                <button
                  type="button"
                  onClick={() => copyText(qrLink, "pair_url")}
                  className={`px-2.5 py-1 rounded-lg text-[11px] shrink-0 flex items-center gap-1 cursor-pointer ${btnSecondary}`}
                >
                  {copiedId === "pair_url" ? <Check className="w-3 h-3 text-emerald-400" /> : <Copy className="w-3 h-3" />}
                  <span>{copiedId === "pair_url" ? "OK" : t("adv.copy")}</span>
                </button>
              </div>

              <div className={`text-[11px] flex items-start gap-1.5 ${qrMode === "native" ? textSecondary : "text-amber-300"}`}>
                {qrMode === "native" ? (
                  <ShieldCheck className="w-3.5 h-3.5 mt-px shrink-0 text-emerald-400" />
                ) : (
                  <TriangleAlert className="w-3.5 h-3.5 mt-px shrink-0" />
                )}
                <span>
                  {qrMode === "native"
                    ? t("adv.pairingFingerprint", { fp: pairing.fingerprint_short })
                    : qrMode === "continuity"
                      ? t("adv.pairingBrowserWarning")
                      : t("adv.pairingLegacyWarning")}
                </span>
              </div>

              {pairing.devices.length > 0 && (
                <div className={`rounded-xl border divide-y divide-white/5 ${bgSubtle}`}>
                  {pairing.devices.map((d) => (
                    <div key={d.id} className="flex items-center justify-between gap-2 px-2.5 py-1.5 text-[11px]">
                      <span className={`flex items-center gap-1.5 min-w-0 ${textPrimary}`}>
                        {d.platform === "web" ? <Globe className="w-3.5 h-3.5 shrink-0" /> : <Smartphone className="w-3.5 h-3.5 shrink-0" />}
                        <span className="truncate">{d.name}</span>
                        {d.scope === "continuity" && (
                          <span className="px-1.5 rounded-md border border-amber-400/40 text-amber-200 shrink-0">
                            {t("adv.pairingScopeContinuity")}
                          </span>
                        )}
                        <span className={textSecondary}>• {t("adv.pairingLastSeen", { when: d.last_seen })}</span>
                      </span>
                      <button
                        type="button"
                        onClick={async () => {
                          const next = await apiFetch<MobilePairingInfo>(
                            `/api/mobile/pairing/devices/${encodeURIComponent(d.id)}/revoke`,
                            { method: "POST" }
                          );
                          setPairing(next);
                        }}
                        className={`px-2 py-0.5 rounded-lg text-[10px] shrink-0 cursor-pointer ${btnSecondary}`}
                      >
                        {t("adv.pairingRevoke")}
                      </button>
                    </div>
                  ))}
                </div>
              )}

              <div className="flex items-center justify-between gap-2 text-[11px] flex-wrap">
                <span className={textSecondary}>
                  {pairing.devices.length > 0
                    ? `${pairing.devices.length} ${t("adv.pairedDeviceS")}`
                    : t("adv.pairingNoDevice", { hostname: pairing.hostname })}
                </span>
                <button
                  type="button"
                  onClick={async () => {
                    const rotated = await apiFetch<MobilePairingInfo>("/api/mobile/pairing/rotate", {
                      method: "POST",
                    });
                    setPairing(rotated);
                  }}
                  title={t("adv.pairingResetHint")}
                  className={`px-2.5 py-1 rounded-lg text-[11px] cursor-pointer ${btnSecondary}`}
                >
                  {t("adv.pairingReset")}
                </button>
              </div>

              <label className={`flex items-start gap-2 text-[11px] cursor-pointer ${textSecondary}`}>
                <KaonaToggleCheckbox
                  className="mt-0.5"
                  checked={!!pairing.remote_submit_enabled}
                  onChange={async (e) => {
                    await apiFetch("/api/settings", {
                      method: "PUT",
                      body: JSON.stringify({ mobile_remote_submit_enabled: e.target.checked }),
                    });
                    await loadPairing(selectedIp || undefined);
                  }}
                />
                <span>
                  {t("adv.letThePhoneSubmitPrompts")}
                </span>
              </label>

              <label className={`flex items-start gap-2 text-[11px] cursor-pointer ${textSecondary}`}>
                <KaonaToggleCheckbox
                  className="mt-0.5"
                  checked={!!pairing.legacy_enabled}
                  onChange={async (e) => {
                    const next = await apiFetch<MobilePairingInfo>("/api/mobile/pairing/legacy", {
                      method: "POST",
                      body: JSON.stringify({ enabled: e.target.checked }),
                    });
                    setPairing(next);
                    if (!next.legacy_enabled && qrMode === "legacy") setQrMode("native");
                  }}
                />
                <span>
                  {t("adv.pairingLegacyToggle", { port: pairing.legacy_port })}
                  {pairing.legacy_devices.length > 0 && (
                    <span className="block text-amber-300">
                      {t("adv.pairingLegacySeen", { count: pairing.legacy_devices.length })}
                    </span>
                  )}
                </span>
              </label>
            </div>
          </div>
        )}
      </div>

      {/* 2. Built-in Local MCP Server (`kaona-speech-mcp`) */}
      <div className={`p-5 rounded-2xl border space-y-3.5 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
              <Cpu className="w-4 h-4 text-[#68bdb0]" />
              <span>
                {t("adv.builtInLocalMcpServer")}
              </span>
            </h3>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.giveAntigravityClaudeCodeOr")}
            </p>
          </div>

          {mcpInfo?.client_config && (
            <button
              type="button"
              onClick={() => copyText(JSON.stringify(mcpInfo.client_config, null, 2), "mcp_json")}
              className={`px-3.5 py-2 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
            >
              {copiedId === "mcp_json" ? <Check className="w-3.5 h-3.5" /> : <Copy className="w-3.5 h-3.5" />}
              <span>
                {copiedId === "mcp_json"
                  ? t("adv.mcpConfigCopied")
                  : t("adv.copyMcpJsonConfig")}
              </span>
            </button>
          )}
        </div>

        {mcpInfo && (
          <div className="flex items-center justify-between text-[11px] flex-wrap gap-2">
            <span className={`font-mono ${textSecondary}`}>
              stdio: <code>python -m engine.mcp_server</code> • HTTP: <code>POST {mcpInfo.http_endpoint}</code>
            </span>
            <button
              type="button"
              onClick={() => setShowMcpTools((v) => !v)}
              className="text-[#c4a8ff] hover:underline cursor-pointer"
            >
              {showMcpTools
                ? t("adv.hide8McpTools")
                : t("adv.viewToolscountExposedTools", { toolsCount: mcpInfo.tools_count })}
            </button>
          </div>
        )}

        {showMcpTools && mcpInfo?.tools && (
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-2 pt-1">
            {mcpInfo.tools.map((tool: any) => (
              <div key={tool.name} className={`p-2.5 rounded-xl border text-[11px] ${bgSubtle}`}>
                <div className="font-mono font-semibold text-[#c4a8ff]">{tool.name}</div>
                <div className={`mt-0.5 line-clamp-2 ${textSecondary}`}>{tool.description}</div>
              </div>
            ))}
          </div>
        )}
      </div>

      {/* 3. Microsoft Store build: the Store installs updates (no kaona-api request, no button). */}
      {IS_WINDOWS_STORE && (
        <div className={`p-5 rounded-2xl border space-y-1 ${bgCard}`}>
          <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
            <ShieldCheck className="w-4 h-4 text-emerald-400" />
            <span>{t("settings.storeVersion", { version: versionInfo?.version || "" })}</span>
          </h3>
          <p className={`text-xs ${textSecondary}`}>{t("settings.storeManaged")}</p>
        </div>
      )}

      {/* 3. Signed Cryptographic OTA Auto-Updater (not in the Store build) */}
      {!IS_WINDOWS_STORE && (
      <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
        <div className="flex items-center justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
              <ShieldCheck className="w-4 h-4 text-emerald-400" />
              <span>
                {t("adv.signedAutomaticUpdatesVVersion", { version: versionInfo?.version || "2.6.1" })}
              </span>
            </h3>
            <p className={`text-xs ${textSecondary}`}>{t("updates.desc")}</p>
          </div>

          <div className="flex items-center gap-2">
            <button
              type="button"
              onClick={handleCheckSignedOta}
              disabled={otaBusy}
              className={`px-3.5 py-2 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
            >
              <RefreshCw className={`w-3.5 h-3.5 ${otaBusy ? "animate-spin" : ""}`} />
              <span>{t("adv.checkSignedChannel")}</span>
            </button>

            {otaInfo?.update_available && otaInfo?.download_state?.status !== "ready" && (
              <button
                type="button"
                onClick={handleDownloadSignedOta}
                disabled={otaBusy}
                className={`px-3.5 py-2 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer ${btnPrimary}`}
              >
                <Download className="w-3.5 h-3.5" />
                <span>v{otaInfo.latest_version}</span>
              </button>
            )}

            {otaInfo?.download_state?.status === "ready" && (
              <button
                type="button"
                onClick={handleApplySignedOta}
                className="px-3.5 py-2 rounded-xl text-xs font-semibold bg-emerald-500 text-black flex items-center gap-1.5 cursor-pointer"
              >
                <Sparkles className="w-3.5 h-3.5" />
                <span>{t("adv.installVerifiedUpdate")}</span>
              </button>
            )}
          </div>
        </div>

        {/* A clear "up to date" state (never a reinstall offer), and the notes of an
            available version in 3 to 4 short points. */}
        {otaInfo?.up_to_date && otaInfo?.remote_checked && (
          <div className="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-medium bg-emerald-500/12 text-emerald-400 border border-emerald-500/25">
            <ShieldCheck className="w-3.5 h-3.5" />
            <span>{t("updates.upToDate", { version: otaInfo.version || versionInfo?.version || "" })}</span>
          </div>
        )}
        {otaInfo?.update_available && (
          <div className={`p-3 rounded-xl border text-xs space-y-1.5 ${bgSubtle}`}>
            <div className={`font-semibold ${textPrimary}`}>{t("updates.available", { version: otaInfo.latest_version })}</div>
            {shortReleaseNotes(otaInfo.release_notes).length > 0 && (
              <ul className={`list-disc ps-4 space-y-0.5 ${textSecondary}`}>
                {shortReleaseNotes(otaInfo.release_notes).map((n) => (
                  <li key={n}>{n}</li>
                ))}
              </ul>
            )}
          </div>
        )}
        {otaInfo?.message && !otaInfo?.remote_checked && (
          <div className={`p-3 rounded-xl border text-xs ${bgSubtle} ${textSecondary}`}>{otaInfo.message}</div>
        )}
      </div>
      )}
    </div>
  );
};

/**
 * Release notes as 3 to 4 short points. kaona-api notes are one sentence
 * ("Kaona Flow 2.4.3 : a, b, c.") or lines: the "Kaona Flow x.y.z :" lead is dropped, then the
 * text is cut at line breaks, bullets, ";" and top-level commas (not inside parentheses).
 */
export function shortReleaseNotes(raw: unknown, max = 4): string[] {
  let text = String(raw || "").trim();
  if (!text) return [];
  text = text.replace(/^Kaona\s+\S+\s+v?\d+\.\d+\.\d+\s*:\s*/i, "");
  const parts: string[] = [];
  let depth = 0;
  let cur = "";
  for (const ch of text) {
    if (ch === "(" || ch === "«") depth++;
    if ((ch === ")" || ch === "»") && depth > 0) depth--;
    if (ch === "\n" || ch === "•" || ch === ";" || (ch === "," && depth === 0)) {
      parts.push(cur);
      cur = "";
      continue;
    }
    cur += ch;
  }
  parts.push(cur);
  const clean = parts
    .map((p) => p.replace(/^[\s\-*–]+/, "").replace(/[\s.]+$/, "").trim())
    .filter((p) => p.length > 0)
    .map((p) => p.charAt(0).toUpperCase() + p.slice(1));
  return clean.slice(0, max);
}

function arrayBufferToBase64(buffer: ArrayBuffer): string {
  const bytes = new Uint8Array(buffer);
  const chunkSize = 0x8000;
  const parts: string[] = [];
  for (let i = 0; i < bytes.length; i += chunkSize) {
    parts.push(String.fromCharCode(...bytes.subarray(i, i + chunkSize)));
  }
  return btoa(parts.join(""));
}

function base64ToBlob(b64: string, mime = "application/octet-stream"): Blob {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return new Blob([out], { type: mime });
}

export const HardwareModelsAndDiarizationCards: React.FC<SharedCardThemeProps> = ({
  bgCard,
  bgSubtle,
  textPrimary,
  textSecondary,
  btnPrimary,
  btnSecondary,
  settings,
  onUpdateSetting,
}) => {
  const { t } = useI18n();

  const [hwStatus, setHwStatus] = useState<WhisperHardwareModelStatus | null>(null);
  const [whisperDl, setWhisperDl] = useState<WhisperModelDownloadState | null>(null);
  const [whisperBusyId, setWhisperBusyId] = useState<string | null>(null);
  const [whisperErr, setWhisperErr] = useState<string | null>(null);

  const [diarStatus, setDiarStatus] = useState<DiarizationStatus | null>(null);
  const [diarBusy, setDiarBusy] = useState<boolean>(false);
  const [diarErr, setDiarErr] = useState<string | null>(null);

  const loadStatus = async () => {
    try {
      const [hw, di] = await Promise.all([
        apiFetch<WhisperHardwareModelStatus>("/api/models/hardware-status"),
        apiFetch<DiarizationStatus>("/api/diarization/status"),
      ]);
      setHwStatus(hw);
      if (hw.download?.status === "downloading") {
        setWhisperDl(hw.download);
      }
      setDiarStatus(di);
    } catch {}
  };

  useEffect(() => {
    loadStatus();
    const ws = openEngineSocket();
    ws.onmessage = (ev) => {
      try {
        const data = JSON.parse(ev.data);
        if (data.type === "model_download_progress" && data.state) {
          setWhisperDl(data.state);
          if (data.state.status === "completed" || data.state.status === "cancelled") {
            loadStatus();
          }
        } else if (data.type === "diarization_download_progress" && data.state) {
          setDiarStatus((prev) => (prev ? { ...prev, download: data.state } : prev));
          if (data.state.status === "completed") {
            loadStatus();
          }
        }
      } catch {}
    };
    return () => {
      try {
        ws.close();
      } catch {}
    };
  }, [settings.whisper_model]);

  const handleDownloadOrActivateWhisper = async (modelId: string) => {
    setWhisperBusyId(modelId);
    setWhisperErr(null);
    try {
      const res = await apiFetch<WhisperHardwareModelStatus>("/api/models/download", {
        method: "POST",
        body: JSON.stringify({ model_id: modelId, activate: true }),
      });
      setHwStatus(res);
      onUpdateSetting("whisper_model", modelId);
    } catch (err: any) {
      setWhisperErr(err?.message || (t("adv.whisperDownloadFailed")));
    } finally {
      setWhisperBusyId(null);
    }
  };

  const handleCancelWhisperDl = async () => {
    try {
      await apiFetch("/api/models/cancel-download", { method: "POST" });
    } catch {}
    setWhisperBusyId(null);
  };

  const handleDownloadDiarization = async () => {
    setDiarBusy(true);
    setDiarErr(null);
    try {
      const res = await apiFetch<DiarizationStatus>("/api/diarization/download-model", { method: "POST" });
      setDiarStatus(res);
    } catch (err: any) {
      setDiarErr(err?.message || (t("adv.wespeakerDownloadFailed")));
    } finally {
      setDiarBusy(false);
    }
  };

  const isWhisperDownloading = whisperDl?.status === "downloading" || Boolean(whisperBusyId);
  const isDiarDownloading = diarBusy || diarStatus?.download?.status === "downloading";

  return (
    <div className="space-y-4">
      {/* 1. Hardware-Aware Whisper Model Manager */}
      <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
              <Cpu className="w-4 h-4 text-[#c4a8ff]" />
              <span>
                {t("adv.hardwareProfileLocalFasterWhisper")}
              </span>
            </h3>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.automaticGpuCpuCalibrationAnd")}
              {hwStatus?.cache_dir ? ` (${hwStatus.cache_dir})` : ""}
            </p>
          </div>

          {hwStatus?.hardware && (
            <div className="px-3 py-1.5 rounded-xl bg-[#c4a8ff]/15 border border-[#c4a8ff]/35 text-xs font-mono text-[#e6d7ff]">
              {hwStatus.hardware.gpu_name}
              {hwStatus.hardware.vram_total_mb > 0
                ? ` • ${(hwStatus.hardware.vram_total_mb / 1024).toFixed(1)} Go VRAM`
                : ` • ${hwStatus.hardware.cpu_threads} threads • ${hwStatus.hardware.ram_gb} Go RAM`}
            </div>
          )}
        </div>

        {isWhisperDownloading && (
          <div className={`p-3 rounded-xl border space-y-2 ${bgSubtle}`}>
            <div className="flex items-center justify-between text-xs">
              <span className={`font-semibold ${textPrimary}`}>
                <Download className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{whisperDl?.model_name || whisperBusyId} — {whisperDl?.percent || 0}%
              </span>
              <div className="flex items-center gap-3 font-mono text-[11px]">
                <span className={textSecondary}>
                  {whisperDl?.downloaded_mb || 0} / {whisperDl?.total_mb || 0} Mo • {whisperDl?.speed_mbps || 0} Mo/s
                  {whisperDl?.eta_sec ? ` • ETA ${whisperDl.eta_sec}s` : ""}
                </span>
                <button
                  type="button"
                  onClick={handleCancelWhisperDl}
                  className="text-rose-400 hover:underline cursor-pointer flex items-center gap-1"
                >
                  <X className="w-3 h-3" />
                  <span>{t("adv.cancel")}</span>
                </button>
              </div>
            </div>
            <div className="w-full h-2 rounded-full bg-black/30 overflow-hidden">
              <div
                className="h-full bg-gradient-to-r from-[#c4a8ff] to-[#68bdb0] transition-all duration-150"
                style={{ width: `${Math.max(3, whisperDl?.percent || 4)}%` }}
              />
            </div>
          </div>
        )}

        {whisperErr && <div className="text-xs text-amber-300">{whisperErr}</div>}

        {hwStatus?.models && (
          <div className="grid grid-cols-1 md:grid-cols-3 gap-3">
            {hwStatus.models.map((m) => (
              <div
                key={m.id}
                className={`p-3.5 rounded-xl border flex flex-col justify-between gap-2.5 text-xs ${
                  m.active ? "border-[#c4a8ff]/55 bg-[#c4a8ff]/[0.07]" : bgSubtle
                }`}
              >
                <div className="space-y-1">
                  <div className="flex items-center justify-between gap-1.5 flex-wrap">
                    <span className={`font-mono font-semibold ${textPrimary}`}>{m.id}</span>
                    <div className="flex items-center gap-1">
                      {m.recommended && (
                        <span className="px-1.5 py-0.5 rounded-md bg-[#c4a8ff]/20 text-[#e4d5ff] text-[10px] font-semibold">
                          {t("adv.recommended")}
                        </span>
                      )}
                      {m.cached && (
                        <span className="px-1.5 py-0.5 rounded-md bg-emerald-500/20 text-emerald-300 text-[10px] font-semibold">
                          {t("adv.cached")}
                        </span>
                      )}
                    </div>
                  </div>
                  <div className={`text-[11px] leading-snug ${textSecondary}`}>
                    {m.label} (~{m.approx_mb} Mo)
                  </div>
                </div>

                {m.active && m.cached ? (
                  <div className="py-1.5 px-2.5 rounded-lg bg-emerald-500/15 border border-emerald-400/35 text-emerald-300 font-semibold text-[11px] flex items-center justify-center gap-1">
                    <Check className="w-3.5 h-3.5" />
                    <span>{t("adv.activeModel")}</span>
                  </div>
                ) : (
                  <button
                    type="button"
                    disabled={isWhisperDownloading}
                    onClick={() => handleDownloadOrActivateWhisper(m.id)}
                    className={`py-1.5 px-3 rounded-lg text-[11px] font-semibold flex items-center justify-center gap-1.5 cursor-pointer disabled:opacity-50 ${
                      m.cached ? btnSecondary : btnPrimary
                    }`}
                  >
                    {m.cached ? (
                      <>
                        <Check className="w-3 h-3" />
                        <span>{t("adv.activate")}</span>
                      </>
                    ) : (
                      <>
                        <Download className="w-3 h-3" />
                        <span>{t("adv.downloadApproxmbMb", { approxMb: m.approx_mb })}</span>
                      </>
                    )}
                  </button>
                )}
              </div>
            ))}
          </div>
        )}
      </div>

      {/* 2. Neural CPU Speaker Diarization (WeSpeaker ResNet34 ONNX — 0 MB VRAM) */}
      <div className={`p-5 rounded-2xl border space-y-3.5 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5">
            <div className="flex items-center gap-2 flex-wrap">
              <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
                <Users className="w-4 h-4 text-[#68bdb0]" />
                <span>
                  {t("adv.neuralConferenceSpeakerDiarizationWespea")}
                </span>
              </h3>
              <span className="px-2 py-0.5 rounded-full text-[10px] font-mono bg-[#68bdb0]/20 text-[#9fd9cf]">
                0 MB VRAM • CPU ONNX 256-D
              </span>
            </div>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.separatesUpTo8Speakers")}
            </p>
          </div>

          {diarStatus?.neural_ready ? (
            <span className="px-3 py-1.5 rounded-xl bg-emerald-500/15 border border-emerald-400/35 text-emerald-300 text-xs font-semibold flex items-center gap-1.5">
              <Check className="w-3.5 h-3.5" />
              <span>
                WeSpeaker 256-D ({diarStatus.model_size_mb} Mo
                {diarStatus.last_latency_ms > 0 ? ` • ${diarStatus.last_latency_ms} ms` : ""})
              </span>
            </span>
          ) : (
            <button
              type="button"
              disabled={isDiarDownloading}
              onClick={handleDownloadDiarization}
              className={`px-3.5 py-2 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer disabled:opacity-55 ${btnPrimary}`}
            >
              <Download className="w-3.5 h-3.5" />
              <span>
                {isDiarDownloading
                  ? `${diarStatus?.download?.percent || 0}%…`
                  : t("adv.enableWespeakerOnnx26Mb")}
              </span>
            </button>
          )}
        </div>

        {isDiarDownloading && (
          <div className={`p-3 rounded-xl border space-y-1.5 text-xs ${bgSubtle}`}>
            <div className="flex items-center justify-between font-mono text-[11px]">
              <span>WeSpeaker VoxCeleb ResNet34 ONNX</span>
              <span>
                {diarStatus?.download?.downloaded_mb || 0} / {diarStatus?.download?.total_mb || 26.5} Mo (
                {diarStatus?.download?.percent || 0}%)
              </span>
            </div>
            <div className="w-full h-2 rounded-full bg-black/30 overflow-hidden">
              <div
                className="h-full bg-[#68bdb0] transition-all duration-150"
                style={{ width: `${Math.max(4, diarStatus?.download?.percent || 5)}%` }}
              />
            </div>
          </div>
        )}

        {!diarStatus?.neural_ready && !isDiarDownloading && (
          <div className={`text-[11px] ${textSecondary}`}>
            {t("adv.activeFallbackBeforeDownloadInstant")}
          </div>
        )}

        {diarErr && <div className="text-xs text-amber-300">{diarErr}</div>}
      </div>
    </div>
  );
};

export const SovereigntyVaultAndUipiCards: React.FC<
  SharedCardThemeProps & { onVaultRestored?: () => void }
> = ({
  isDark,
  bgCard,
  bgSubtle,
  textPrimary,
  textSecondary,
  btnPrimary,
  btnSecondary,
  settings,
  onUpdateSetting,
  onVaultRestored,
}) => {
  const { t } = useI18n();
  const strictLocal = Boolean(settings.strict_local_only);

  const [vault, setVault] = useState<VaultSummary | null>(null);
  const [includeAudio, setIncludeAudio] = useState<boolean>(false);
  const [exportPassword, setExportPassword] = useState<string>("");
  const [exporting, setExporting] = useState<boolean>(false);
  const [vaultFlash, setVaultFlash] = useState<string | null>(null);
  const [vaultErr, setVaultErr] = useState<string | null>(null);

  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const [pendingArchive, setPendingArchive] = useState<{
    filename: string;
    base64: string;
    inspect: VaultInspectResult | null;
  } | null>(null);
  const [restorePassword, setRestorePassword] = useState<string>("");
  const [restoring, setRestoring] = useState<boolean>(false);

  const [uipi, setUipi] = useState<UipiBridgeStatus | null>(null);
  const [uipiBusy, setUipiBusy] = useState<boolean>(false);
  const [uipiErr, setUipiErr] = useState<string | null>(null);

  const refreshAll = async () => {
    try {
      const v = await apiFetch<VaultSummary>("/api/vault/summary");
      setVault(v);
    } catch {}
    if (IS_WIN && !IS_WINDOWS_STORE) {
      try {
        const u = await apiFetch<UipiBridgeStatus>("/api/win32/uipi/status");
        setUipi(u);
      } catch {}
    }
  };

  useEffect(() => {
    refreshAll();
  }, [strictLocal]);

  const handleExportVault = async () => {
    setExporting(true);
    setVaultErr(null);
    setVaultFlash(null);
    try {
      const res = await apiFetch<{
        ok: boolean;
        filename: string;
        size_mb: number;
        archive_base64: string;
      }>("/api/vault/export", {
        method: "POST",
        body: JSON.stringify({
          include_audio: includeAudio,
          include_voice_clones: true,
          password: exportPassword.trim() || null,
        }),
      });
      const blob = base64ToBlob(res.archive_base64);
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = res.filename || "kaona-speech.kaona-backup";
      document.body.appendChild(a);
      a.click();
      a.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 4000);
      setVaultFlash(
        t(exportPassword.trim() ? "adv.vault.exportedEncrypted" : "adv.vault.exported", {
          filename: res.filename,
          sizeMb: res.size_mb,
        })
      );
    } catch (err: any) {
      setVaultErr(err?.message || (t("adv.exportFailed")));
    } finally {
      setExporting(false);
    }
  };

  const handlePickBackupFile = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    setVaultErr(null);
    setVaultFlash(null);
    setRestorePassword("");
    try {
      const buf = await file.arrayBuffer();
      const b64 = arrayBufferToBase64(buf);
      const info = await apiFetch<VaultInspectResult>("/api/vault/inspect", {
        method: "POST",
        body: JSON.stringify({ archive_base64: b64 }),
      });
      setPendingArchive({ filename: file.name, base64: b64, inspect: info });
    } catch (err: any) {
      setVaultErr(err?.message || (t("adv.invalidKaonaBackupArchive")));
    }
  };

  const handleUnlockArchivePreview = async () => {
    if (!pendingArchive) return;
    setVaultErr(null);
    try {
      const info = await apiFetch<VaultInspectResult>("/api/vault/inspect", {
        method: "POST",
        body: JSON.stringify({
          archive_base64: pendingArchive.base64,
          password: restorePassword.trim() || null,
        }),
      });
      setPendingArchive({ ...pendingArchive, inspect: info });
    } catch (err: any) {
      setVaultErr(err?.message || (t("adv.wrongPassword")));
    }
  };

  const handleExecuteRestore = async (mode: "merge" | "replace") => {
    if (!pendingArchive) return;
    setRestoring(true);
    setVaultErr(null);
    try {
      const res = await apiFetch<any>("/api/vault/restore", {
        method: "POST",
        body: JSON.stringify({
          archive_base64: pendingArchive.base64,
          mode,
          password: restorePassword.trim() || null,
        }),
      });
      setPendingArchive(null);
      setRestorePassword("");
      await refreshAll();
      onVaultRestored?.();
      setVaultFlash(
        t(mode === "merge" ? "adv.vault.restoredMerge" : "adv.vault.restoredReplace")
      );
      return res;
    } catch (err: any) {
      setVaultErr(err?.message || (t("adv.restoreFailed")));
    } finally {
      setRestoring(false);
    }
  };

  const handleToggleUipi = async () => {
    if (IS_WINDOWS_STORE) return; // no scheduled task nor elevation in the Store build
    if (!uipi) return;
    setUipiBusy(true);
    setUipiErr(null);
    try {
      const endpoint = uipi.bridge_running ? "/api/win32/uipi/disable" : "/api/win32/uipi/enable";
      const next = await apiFetch<UipiBridgeStatus>(endpoint, { method: "POST" });
      setUipi(next);
    } catch (err: any) {
      setUipiErr(err?.message || (t("adv.uacConfirmationCancelled")));
    } finally {
      setUipiBusy(false);
    }
  };

  // Réinstalle le pont par-dessus une tâche d'ancienne version.
  const handleUpdateUipi = async () => {
    if (IS_WINDOWS_STORE) return;
    setUipiBusy(true);
    setUipiErr(null);
    try {
      setUipi(await apiFetch<UipiBridgeStatus>("/api/win32/uipi/enable", { method: "POST" }));
    } catch (err: any) {
      setUipiErr(err?.message || (t("adv.uacConfirmationCancelled")));
    } finally {
      setUipiBusy(false);
    }
  };

  return (
    <div className="space-y-4">
      {/* 1. 1-Click Mode 100% Local Strict (Air-Gapped Sovereignty) + Encrypted .kaona-backup Vault */}
      <div className={`p-5 rounded-2xl border space-y-4 ${bgCard}`}>
        <div className="flex items-start justify-between gap-3 flex-wrap">
          <div className="space-y-0.5 max-w-2xl">
            <div className="flex items-center gap-2 flex-wrap">
              <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
                <Lock className="w-4 h-4 text-[#c4a8ff]" />
                <span>
                  {t("adv.100StrictLocalModeEncrypted")}
                </span>
              </h3>
              {strictLocal && (
                <span className="px-2 py-0.5 rounded-full text-[10px] font-semibold bg-emerald-500/20 border border-emerald-400/40 text-emerald-300">
                  <Lock className="w-3 h-3 inline-block align-[-2px] mr-0.5" />{t("adv.airGappedActive")}
                </span>
              )}
            </div>
            <p className={`text-xs ${textSecondary}`}>
              {t("adv.blocks100OfOutboundNetwork")}
            </p>
          </div>

          <KaonaToggleCheckbox
            aria-label={t("adv.toggle100StrictLocalMode")}
            checked={strictLocal}
            onChange={(e) => onUpdateSetting("strict_local_only", e.target.checked)}
          />
        </div>

        {vault && (
          <div className={`p-3 rounded-xl border flex flex-wrap items-center gap-x-4 gap-y-1 text-[11px] font-mono ${bgSubtle} ${textSecondary}`}>
            <span><BookOpen className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{vault.counts.dictionary} {t("adv.words")}</span>
            <span>{vault.counts.snippets} snippets</span>
            <span><Mic className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{vault.counts.history} {t("adv.dictations")}</span>
            <span><Users className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{vault.counts.conferences} {t("adv.meetings")}</span>
            <span><Fingerprint className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{vault.counts.voiceprints} {t("adv.voiceprints")}</span>
            <span><Database className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />SQLite {vault.db_size_mb} Mo</span>
            {vault.audio_files > 0 && (
              <span><Volume2 className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{vault.audio_files} audio ({vault.audio_size_mb} Mo)</span>
            )}
          </div>
        )}

        <div className="grid grid-cols-1 md:grid-cols-12 gap-3 items-center">
          <label
            className={`md:col-span-4 p-2.5 rounded-xl border flex items-center gap-2 text-xs cursor-pointer select-none ${bgSubtle} ${textPrimary}`}
          >
            <KaonaToggleCheckbox
              checked={includeAudio}
              onChange={(e) => setIncludeAudio(e.target.checked)}
              className="w-4 h-4 rounded accent-[#c4a8ff] cursor-pointer"
            />
            <span className="truncate">
              {t("adv.includeAudioAudiosizembMb", { audioSizeMb: vault?.audio_size_mb || 0 })}
            </span>
          </label>

          <div className="md:col-span-4">
            <input
              type="password"
              value={exportPassword}
              onChange={(e) => setExportPassword(e.target.value)}
              placeholder={
                t("adv.optionalBackupPassword")
              }
              className={`w-full px-3 py-2.5 rounded-xl border text-xs focus:outline-none select-text ${bgSubtle} ${textPrimary}`}
            />
          </div>

          <div className="md:col-span-4 flex items-center gap-2">
            <button
              type="button"
              onClick={handleExportVault}
              disabled={exporting}
              className={`flex-1 px-3 py-2.5 rounded-xl text-xs font-semibold flex items-center justify-center gap-1.5 cursor-pointer disabled:opacity-50 ${btnPrimary}`}
            >
              <Download className="w-3.5 h-3.5" />
              <span className="truncate">
                {exporting ? "…" : t("adv.exportBackup")}
              </span>
            </button>

            <input
              ref={fileInputRef}
              type="file"
              accept=".kaona-backup,.zip,application/octet-stream"
              onChange={handlePickBackupFile}
              className="hidden"
            />
            <button
              type="button"
              onClick={() => fileInputRef.current?.click()}
              disabled={restoring}
              className={`px-3 py-2.5 rounded-xl text-xs font-medium flex items-center gap-1.5 cursor-pointer ${btnSecondary}`}
            >
              <Upload className="w-3.5 h-3.5" />
              <span>{t("adv.restore")}</span>
            </button>
          </div>
        </div>

        {pendingArchive && (
          <div className={`p-3.5 rounded-xl border space-y-3 text-xs ${bgSubtle}`}>
            <div className="flex items-center justify-between gap-2">
              <span className={`font-semibold ${textPrimary}`}>
                <Package className="w-3.5 h-3.5 inline-block align-[-2px] mr-1" />{pendingArchive.filename} ({pendingArchive.inspect?.size_mb || 0} Mo)
              </span>
              <button
                type="button"
                onClick={() => setPendingArchive(null)}
                className={`${textSecondary} hover:opacity-100 cursor-pointer`}
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </div>

            {pendingArchive.inspect?.locked ? (
              <div className="flex items-center gap-2 flex-wrap">
                <input
                  type="password"
                  value={restorePassword}
                  onChange={(e) => setRestorePassword(e.target.value)}
                  placeholder={t("adv.decryptionPassword")}
                  className={`flex-1 min-w-[200px] px-3 py-2 rounded-xl border text-xs focus:outline-none select-text ${bgCard} ${textPrimary}`}
                />
                <button
                  type="button"
                  onClick={handleUnlockArchivePreview}
                  className={`px-3.5 py-2 rounded-xl text-xs font-semibold cursor-pointer ${btnPrimary}`}
                >
                  {t("adv.unlockArchive")}
                </button>
              </div>
            ) : (
              <div className="flex items-center justify-between gap-3 flex-wrap">
                <span className={textSecondary}>
                  {pendingArchive.inspect?.manifest?.created_at
                    ? `${t("adv.created")} ${String(
                        pendingArchive.inspect.manifest.created_at
                      ).slice(0, 16).replace("T", " ")}`
                    : t("adv.verifiedArchiveReady")}
                  {pendingArchive.inspect?.manifest?.hostname
                    ? ` • ${pendingArchive.inspect.manifest.hostname}`
                    : ""}
                </span>
                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    disabled={restoring}
                    onClick={() => handleExecuteRestore("merge")}
                    className={`px-3.5 py-1.5 rounded-xl text-xs font-semibold cursor-pointer ${btnPrimary}`}
                  >
                    {restoring
                      ? "…"
                      : t("adv.mergeSafelyRecommended")}
                  </button>
                  <button
                    type="button"
                    disabled={restoring}
                    onClick={() => handleExecuteRestore("replace")}
                    className={`px-3 py-1.5 rounded-xl text-xs font-medium cursor-pointer ${btnSecondary}`}
                    title={
                      t("adv.anAutomaticSnapshotOfYour")
                    }
                  >
                    {t("adv.fullReplace")}
                  </button>
                </div>
              </div>
            )}
          </div>
        )}

        {vaultFlash && <div className="text-xs text-emerald-300 font-medium">{vaultFlash}</div>}
        {vaultErr && <div className="text-xs text-amber-300">{vaultErr}</div>}
      </div>

      {/* 2. Windows UIPI bridge: not in the Microsoft Store build (scheduled task + elevation). */}
      {IS_WINDOWS_STORE && (
        <div className={`p-5 rounded-2xl border space-y-1 ${bgCard}`}>
          <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
            <ShieldCheck className="w-4 h-4 text-amber-300" />
            <span>{t("adv.windowsAdministratorWindowInjectionZero")}</span>
          </h3>
          <p className={`text-xs ${textSecondary}`}>{t("adv.uipiStoreUnavailable")}</p>
        </div>
      )}

      {/* 2. Windows UIPI Zero-UAC Administrator Injection Bridge */}
      {IS_WIN && !IS_WINDOWS_STORE && (
        <div className={`p-5 rounded-2xl border space-y-3 ${bgCard}`}>
          <div className="flex items-start justify-between gap-3 flex-wrap">
            <div className="space-y-0.5 max-w-2xl">
              <div className="flex items-center gap-2 flex-wrap">
                <h3 className={`text-sm font-semibold flex items-center gap-2 ${textPrimary}`}>
                  <ShieldCheck className="w-4 h-4 text-amber-300" />
                  <span>
                    {t("adv.windowsAdministratorWindowInjectionZero")}
                  </span>
                </h3>
                {uipi?.bridge_running || uipi?.engine_elevated ? (
                  <span className="px-2 py-0.5 rounded-full text-[10px] font-semibold bg-emerald-500/20 border border-emerald-400/40 text-emerald-300">
                    <span className="inline-block w-1.5 h-1.5 rounded-full bg-emerald-400 align-middle mr-1" />{t("adv.active")}
                  </span>
                ) : (
                  <span className={`px-2 py-0.5 rounded-full text-[10px] font-mono border ${bgSubtle} ${textSecondary}`}>
                    {t("adv.clipboardFallback")}
                  </span>
                )}
              </div>
              <p className={`text-xs ${textSecondary}`}>
                {t("adv.windowsUipiBlocksStandardApps")}
              </p>
              <p className={`text-[11px] ${textSecondary}`}>
                {t("adv.noteWhileTheBridgeIs")}
              </p>
            </div>

            {!uipi?.engine_elevated && (
              <button
                type="button"
                disabled={uipiBusy}
                onClick={handleToggleUipi}
                className={`px-3.5 py-2 rounded-xl text-xs font-semibold flex items-center gap-1.5 cursor-pointer disabled:opacity-50 ${
                  uipi?.bridge_running ? btnSecondary : btnPrimary
                }`}
              >
                <ShieldCheck className="w-3.5 h-3.5" />
                <span>
                  {uipiBusy
                    ? "UAC…"
                    : uipi?.bridge_running
                    ? t("adv.disableAdminBridge")
                    : t("adv.enableAdminBridge1Time")}
                </span>
              </button>
            )}
          </div>

          {uipi?.task_outdated && !uipi?.engine_elevated && (
            <div className="flex items-center justify-between gap-3 flex-wrap rounded-xl border border-amber-400/40 bg-amber-500/10 px-3 py-2">
              <p className="text-xs text-amber-200 max-w-xl">
                {t("adv.theInstalledBridgeComesFrom")}
              </p>
              <button
                type="button"
                disabled={uipiBusy}
                onClick={handleUpdateUipi}
                className={`px-3 py-1.5 rounded-xl text-xs font-semibold cursor-pointer disabled:opacity-50 ${btnPrimary}`}
              >
                {uipiBusy ? "UAC…" : t("adv.updateTheBridge")}
              </button>
            </div>
          )}

          {uipiErr && <div className="text-xs text-amber-300">{uipiErr}</div>}
        </div>
      )}
    </div>
  );
};
