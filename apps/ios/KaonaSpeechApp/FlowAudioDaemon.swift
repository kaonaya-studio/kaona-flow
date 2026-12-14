import AVFoundation
import Combine
import Darwin
import Foundation
import MediaPlayer
import NaturalLanguage
import Network
import Speech
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum KaonaAIRewriteStyle: String, CaseIterable, Identifiable {
    case fixGrammar = "fix"
    case concise = "concise"
    case proEmail = "email"
    case translateEN = "translate_en"
    case translateFR = "translate_fr"
    case bulletList = "bullets"

    public var id: String { rawValue }
}

private final class SpeechSynthDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            FlowAudioDaemon.shared.didFinishSpeechSynthesis()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            FlowAudioDaemon.shared.didFinishSpeechSynthesis()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            FlowAudioDaemon.shared.didFinishSpeechSynthesis()
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            FlowAudioDaemon.shared.didFinishSpeechSynthesis()
        }
    }
}

/// Lock-protected real-time bridge so CoreAudio's `installTap` render thread NEVER touches `@MainActor` properties directly.
private final class AudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCapturing: Bool = false
    private var _speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var _noiseGateEnabled: Bool = true
    private var _thresholdDb: Float = -45.0
    private var _whisperBoostEnabled: Bool = false
    private var _meterInIdle: Bool = true
    private var _lastIdleMeterTs: TimeInterval = 0
    private var _lastTapHeartbeatTs: TimeInterval = 0

    // Pre-allocated 60s circular RAM ring buffer (60 * 16,000 * 2 bytes = 1.83 MB RAM, 0 heap allocs, 0 SSD writes!)
    private static let ringCapacitySamples: Int = 960_000
    private var _ringSamples: [Int16] = [Int16](repeating: 0, count: 960_000)
    private var _ringWritePos: Int = 0
    private var _ringValidSamples: Int = 0
    private var _lastRingUiSyncTs: TimeInterval = 0

    func setCapturing(_ active: Bool, request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        _isCapturing = active
        _speechRequest = request
        lock.unlock()
    }

    func updateSpeechRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        _speechRequest = request
        lock.unlock()
    }

    func updateDSP(noiseGateEnabled: Bool, thresholdDb: Float, whisperBoostEnabled: Bool) {
        lock.lock()
        _noiseGateEnabled = noiseGateEnabled
        _thresholdDb = thresholdDb
        _whisperBoostEnabled = whisperBoostEnabled
        lock.unlock()
    }

    func setMeterInIdle(_ active: Bool) {
        lock.lock()
        _meterInIdle = active
        lock.unlock()
    }

    func shouldEmitIdleMeter(nowTs: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if (nowTs - _lastIdleMeterTs) >= 0.11 {
            _lastIdleMeterTs = nowTs
            return true
        }
        return false
    }

    func shouldTouchBackgroundHeartbeat(nowTs: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if (nowTs - _lastTapHeartbeatTs) >= 4.5 {
            _lastTapHeartbeatTs = nowTs
            return true
        }
        return false
    }

    func snapshot() -> (
        isCapturing: Bool,
        request: SFSpeechAudioBufferRecognitionRequest?,
        noiseGateEnabled: Bool,
        thresholdDb: Float,
        whisperBoostEnabled: Bool,
        meterInIdle: Bool
    ) {
        lock.lock()
        let cap = _isCapturing
        let req = _speechRequest
        let ng = _noiseGateEnabled
        let th = _thresholdDb
        let wb = _whisperBoostEnabled
        let mi = _meterInIdle
        lock.unlock()
        return (cap, req, ng, th, wb, mi)
    }

    /// Appends downsampled 16kHz PCM samples into the circular RAM ring buffer.
    /// Returns updated buffered seconds at most once per second so UI stays reactive with zero overhead.
    func appendTimeMachineSamples(_ chunk: [Int16], nowTs: TimeInterval) -> Int? {
        guard !chunk.isEmpty else { return nil }
        lock.lock()
        let cap = Self.ringCapacitySamples
        for s in chunk {
            _ringSamples[_ringWritePos] = s
            _ringWritePos += 1
            if _ringWritePos >= cap {
                _ringWritePos = 0
            }
        }
        _ringValidSamples = min(cap, _ringValidSamples + chunk.count)
        var secToPublish: Int? = nil
        if (nowTs - _lastRingUiSyncTs) >= 1.0 {
            _lastRingUiSyncTs = nowTs
            secToPublish = _ringValidSamples / 16_000
        }
        lock.unlock()
        return secToPublish
    }

    func bufferedSeconds() -> Int {
        lock.lock()
        let sec = _ringValidSamples / 16_000
        lock.unlock()
        return sec
    }

    func snapshotTimeMachineSamples(lastSeconds: Int) -> [Int16] {
        lock.lock()
        defer { lock.unlock() }
        let wanted = min(_ringValidSamples, max(8_000, min(60, lastSeconds) * 16_000))
        guard wanted > 0 else { return [] }
        let cap = Self.ringCapacitySamples
        var out = [Int16]()
        out.reserveCapacity(wanted)
        var readIdx = (_ringWritePos - wanted + cap) % cap
        for _ in 0..<wanted {
            out.append(_ringSamples[readIdx])
            readIdx += 1
            if readIdx >= cap {
                readIdx = 0
            }
        }
        return out
    }
}

/// Thread-safe one-shot state box for `SFSpeechURLRecognitionRequest` continuation bridging.
private final class SingleLocaleFileBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    var bestText = ""
    var bestSegs: [SFTranscriptionSegment] = []
    weak var task: SFSpeechRecognitionTask?

    func tryFinish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }
}

@MainActor
public final class FlowAudioDaemon: ObservableObject {
    public static let shared = FlowAudioDaemon()

    @Published public var state: String = "idle"
    @Published public var bars: [Double] = Array(repeating: 0.09, count: 16)
    @Published public var isDaemonRunning: Bool = false
    @Published public var isKeyboardAddedInSettings: Bool = false
    @Published public var isKeyboardFullAccessActive: Bool = UserDefaults.standard.bool(forKey: "kaona_kb_full_access_seen")
    @Published public var hasRecoverableAudio: Bool = false
    @Published public var livePartialTranscript: String = ""
    @Published public var lastTranscript: String = ""
    @Published public var lastLatencyMs: Int = 0
    @Published public var lastEngineUsed: String = "Apple Neural Engine"
    @Published public var statusMessage: String = ""
    @Published public var isSyncingHistory: Bool = false
    @Published public var isRewritingAI: Bool = false
    @Published public var isPcConnected: Bool = false

    // Localization & Preferences reactive state
    @Published public var uiLanguage: KaonaUILanguage = KaonaL10n.current
    @Published public var languagePreference: String = KaonaL10n.languagePreference
    @Published public var layoutPreference: KaonaPhysicalLayout = KaonaL10n.layoutPreference
    @Published public var keyboardSettings: KaonaKeyboardSettings = KaonaSharedConfig.keyboardSettings

    // Persistent Collections & Kaona ID Cloud Status
    @Published public var history: [KaonaHistoryEntry] = KaonaSharedConfig.savedHistory
    @Published public var notes: [KaonaNoteEntry] = KaonaSharedConfig.savedNotes
    @Published public var customDictionary: [KaonaDictEntry] = KaonaSharedConfig.customDictionary
    @Published public var customSnippets: [KaonaSnippetEntry] = KaonaSharedConfig.customSnippets
    @Published public var syncedStyles: [KaonaSyncedStyleProfile] = KaonaSharedConfig.syncedStyleProfiles
    @Published public var kaonaIdStatus: KaonaIdAccountStatus = KaonaIdClient.shared.currentStatus
    private var cancelSequence: Int = KaonaSharedConfig.sharedDefaults.integer(forKey: "kaona_cancel_seq")

    // Optional target: when true, next completed dictation in the app also creates a Voice Note automatically
    @Published public var captureNextDictationAsNote: Bool = false

    // v3.4: Direct Voice Editing (`🪄`) & Ask Kaona Memory Voice Input (`🧠`)
    @Published public var isVoiceEditSession: Bool = false
    private var activeVoiceEditRequest: KaonaPendingVoiceEditRequest? = nil
    @Published public var isMemoryVoiceQuerySession: Bool = false
    public var onMemoryVoiceQuestionCaptured: ((String) -> Void)? = nil

    // Input Sensitivity / Noise Gate & Live Meter + AI Digest + Voice Readback (v3.1)
    @Published public var liveInputDb: Double = -60.0
    @Published public var isGateOpen: Bool = false
    @Published public var structuringNoteId: String? = nil
    @Published public var speakingItemId: String? = nil

    private let speechSynthesizer = AVSpeechSynthesizer()
    private let speechSynthDelegate = SpeechSynthDelegateProxy()
    private var audioReplayPlayer: AVAudioPlayer? = nil

    // Thread-safe CoreAudio tap state
    private let tapBridge = AudioTapBridge()
    private var audioEngine: AVAudioEngine?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speechTask: SFSpeechRecognitionTask?
    private var recordedSamples16k: [Int16] = []
    private var liveStreamFinalContinuation: CheckedContinuation<String, Never>?
    private var skipCleanupRequested: Bool = false

    // Continuity Hands-Free VAD state
    private var vadSpeechActiveFrames: Int = 0
    private var vadTrailingSilenceSec: Double = 0.0
    private var isFlushingContinuitySegment: Bool = false

    // Standby Keep-Alive & Configurable Auto-Sleep Timer
    private var silentKeepAlivePlayer: AVAudioPlayer?
    private var standbySleepTimer: Timer?
    private var standbySleepDeadline: Date? = nil
    private var lastWarmAccountingDate: Date? = nil
    private var initialSilenceWatchdogTimer: Timer?
    private var speechDetectedDuringCurrentSession: Bool = false
    private var activeVoiceFramesInCurrentSession: Int = 0
    @Published public var isStandbyMicWarm: Bool = false
    @Published public var isSilentKeepAliveActive: Bool = false
    @Published public var isAutoHopBannerVisible: Bool = false
    public var pendingAutoStartDictation: Bool = false
    private var pendingColdStartAutoHopReturn: Bool = false
    private var pendingColdStartExplicitHostId: String? = nil
    private var pendingFollowUpCloudSync: Bool = false
    private var lastBackgroundCloudSyncCheck: Date = .distantPast

    // Live Battery, Thermal & Process Memory Telemetry (v3.2.2)
    @Published public var warmMicSecondsToday: Double = 0.0
    @Published public var standbyRemainingSeconds: Int = 0
    @Published public var processMemoryMB: Double = 0.0
    @Published public var batteryPercent: Int = 100
    @Published public var isChargingBattery: Bool = false
    @Published public var thermalStateBadge: String = "Nominal"

    public var estimatedBatteryDrainPercentToday: Double {
        // ~2.7% / hour (~0.045% / min) on iPhone 16 Pro Max (4685 mAh) when .playAndRecord blocks S2R deep sleep
        return warmMicSecondsToday * (2.7 / 3600.0)
    }

    // Dynamic Island / Live Activity state
    private var liveActivityBox: AnyObject?
    private var lastLiveActivityUpdateTs: TimeInterval = 0
    private var sessionDictationCount: Int = 0

    // Live Speech & LAN Probe stabilization
    private var lastPartialUpdateTime: Date = .distantPast
    private var lastSpectrumUIUpdateTime: TimeInterval = 0
    private var lastPcProbeTime: Date = .distantPast
    private var liveSpeechRolloverTimer: Timer? = nil
    private var liveSpeechAccumulatedPrefix: String = ""
    private var liveSegmentPeakRaw: String = ""
    private var liveTaskGeneration: UInt64 = 0
    private var pendingRecordedAudioFileName: String? = nil

    // v3.6: Retroactive Audio Time-Machine (-30s / -60s RAM Ring Buffer + Auto-Cutout Walk Mode)
    @Published public var isTimeMachineWalkArmed: Bool = false
    @Published public var timeMachineBufferedSeconds: Int = 0
    @Published public var timeMachineWalkRemainingSec: Int = 0
    @Published public var isCapturingTimeMachine: Bool = false
    private var timeMachineWalkDeadline: Date? = nil
    private var timeMachineWalkTimer: Timer? = nil

    // v3.6: NWPathMonitor 4G/5G Zero-Data Mode & Instant Home Wi-Fi PC Auto-Flush
    @Published public var isOnWiFiNetwork: Bool = true
    @Published public var isOnCellularOnly: Bool = false
    @Published public var isAutoFlushingHome: Bool = false
    @Published public var pendingHomeRtxUpgradesCount: Int = KaonaSharedConfig.pendingHomeRtxUpgrades.count
    @Published public var lastAutoFlushSummary: String = ""
    private var networkMonitor: NWPathMonitor? = nil
    private let networkMonitorQueue = DispatchQueue(label: "fr.lucasmoreau.kaonaspeech.netmonitor")
    private var lastAutoFlushAttemptTime: Date = .distantPast
    private var pendingStreetNoteRawSamples: [Int16]? = nil

    private var heartbeatTimer: Timer?
    private var ipcListener: NWListener?

    private var tempWavURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kaona_ios_capture.wav")
    }

    private var recoveryWavURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("kaona_ios_recovery.wav")
    }

    private init() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.endReceivingRemoteControlEvents()
        UIDevice.current.isBatteryMonitoringEnabled = true
        speechSynthesizer.delegate = speechSynthDelegate
        tapBridge.updateDSP(
            noiseGateEnabled: keyboardSettings.noiseGateEnabled,
            thresholdDb: Float(keyboardSettings.inputNoiseGateDb),
            whisperBoostEnabled: keyboardSettings.whisperBoostEnabled
        )

        loadDailyWarmSecondsFromDisk()
        refreshEnergyAndPerfMetrics()
        cleanupOrphanedLiveActivities()
        registerDarwinObservers()
        observeAudioSessionAndRouteEvents()
        startNetworkPathMonitor()
        startLocalIPCServer()
        refreshKeyboardStatus()

        try? FileManager.default.removeItem(at: recoveryWavURL)
        hasRecoverableAudio = false
        KaonaSharedConfig.hasRecoverableAudio = false
        KaonaSharedConfig.recordingState = "idle"
        KaonaSharedConfig.livePartialShared = ""
        KaonaSharedConfig.timeMachineBufferedSecShared = 0
        pendingHomeRtxUpgradesCount = KaonaSharedConfig.pendingHomeRtxUpgrades.count
        if let firstHist = history.first {
            lastTranscript = firstHist.text
        }

        ingestExtensionAddedNotes()
        migrateSharedKeychainBridgeOnLaunch()
        if KaonaIdClient.shared.ingestDeviceBootstrapIfPresent() {
            self.kaonaIdStatus = KaonaIdClient.shared.currentStatus
        }
        probePcReachabilityInBackground(force: true)

        Task {
            await syncAll()
            if KaonaSharedConfig.isPokemonGoAuthorizedUser {
                _ = await KaonaPogoSearchCatalog.syncPogoProfileIfStale(maxAgeSeconds: 15.0)
            }
            probePcReachabilityInBackground(force: true)
            await triggerHomeWiFiAutoFlushIfNeeded(reason: "launch")
        }
    }

    /// Ensures any existing Keychain / UserDefaults credentials in `KaonaSpeechApp` are mirrored
    /// into the cross-process Keychain group (`P5XGV7D886.fr.lucasmoreau.kaonaspeech.shared`)
    /// so `KaonaSpeechKeyboard`, `KaonaSpeechWidgets`, and `KaonaSpeechShareExtension` read them immediately.
    private func migrateSharedKeychainBridgeOnLaunch() {
        let gem = KaonaSharedConfig.storedGeminiApiKey
        if !gem.isEmpty { KaonaSharedConfig.storedGeminiApiKey = gem }
        let grq = KaonaSharedConfig.storedGroqApiKey
        if !grq.isEmpty { KaonaSharedConfig.storedGroqApiKey = grq }
        // Réécrit le secret v2 et efface toujours l'ancien jeton v1.
        KaonaSharedConfig.mobileEngineToken = KaonaSharedConfig.mobileEngineToken
        let engUrl = KaonaSharedConfig.engineBaseURL
        if !engUrl.isEmpty { KaonaSharedConfig.engineBaseURL = engUrl }
        let pcName = KaonaSharedConfig.pairedPcName
        if !pcName.isEmpty { KaonaSharedConfig.pairedPcName = pcName }
        let dictLang = KaonaSharedConfig.dictationLanguage
        if !dictLang.isEmpty { KaonaSharedConfig.dictationLanguage = dictLang }
        if let tok = KaonaIdClient.shared.token, !tok.isEmpty {
            KaonaIdClient.shared.token = tok
        }
        if let em = KaonaIdClient.shared.email, !em.isEmpty {
            KaonaIdClient.shared.email = em
        }
        KaonaSharedConfig.keyboardSettings = self.keyboardSettings
        KaonaSharedConfig.customDictionary = self.customDictionary
        KaonaSharedConfig.customSnippets = self.customSnippets
        KaonaSharedConfig.syncedStyleProfiles = self.syncedStyles
        KaonaSharedConfig.savedHistory = self.history
        KaonaSharedConfig.savedNotes = self.notes
    }

    // MARK: - Live Energy, Thermal & Process Memory Monitor
    private static var todayDayStamp: String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }

    private func loadDailyWarmSecondsFromDisk() {
        let defs = KaonaSharedConfig.sharedDefaults
        let stamp = Self.todayDayStamp
        if defs.string(forKey: "kaona_energy_day_stamp") == stamp {
            warmMicSecondsToday = max(0.0, defs.double(forKey: "kaona_energy_warm_sec"))
        } else {
            defs.set(stamp, forKey: "kaona_energy_day_stamp")
            defs.set(0.0, forKey: "kaona_energy_warm_sec")
            warmMicSecondsToday = 0.0
        }
    }

    public func refreshEnergyAndPerfMetrics() {
        let now = Date()
        let stamp = Self.todayDayStamp
        let defs = KaonaSharedConfig.sharedDefaults
        if defs.string(forKey: "kaona_energy_day_stamp") != stamp {
            defs.set(stamp, forKey: "kaona_energy_day_stamp")
            defs.set(0.0, forKey: "kaona_energy_warm_sec")
            warmMicSecondsToday = 0.0
        }
        if isStandbyMicWarm || state == "listening" {
            if let last = lastWarmAccountingDate {
                let delta = max(0.0, min(15.0, now.timeIntervalSince(last)))
                if delta > 0 {
                    warmMicSecondsToday += delta
                    defs.set(warmMicSecondsToday, forKey: "kaona_energy_warm_sec")
                }
            }
            lastWarmAccountingDate = now
        } else {
            lastWarmAccountingDate = nil
        }

        if isStandbyMicWarm, let dl = standbySleepDeadline {
            standbyRemainingSeconds = max(0, Int(dl.timeIntervalSince(now).rounded()))
        } else {
            standbyRemainingSeconds = 0
        }

        if isTimeMachineWalkArmed, let tmDl = timeMachineWalkDeadline {
            timeMachineWalkRemainingSec = max(0, Int(tmDl.timeIntervalSince(now).rounded()))
        } else {
            timeMachineWalkRemainingSec = 0
        }
        let latestBufSec = tapBridge.bufferedSeconds()
        if timeMachineBufferedSeconds != latestBufSec {
            timeMachineBufferedSeconds = latestBufSec
            KaonaSharedConfig.timeMachineBufferedSecShared = latestBufSec
        }

        processMemoryMB = Self.currentProcessFootprintMB()
        let rawLvl = UIDevice.current.batteryLevel
        if rawLvl >= 0 {
            batteryPercent = Int((rawLvl * 100.0).rounded())
        }
        let bState = UIDevice.current.batteryState
        isChargingBattery = (bState == .charging || bState == .full)

        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            thermalStateBadge = "Nominal ❄️"
        case .fair:
            thermalStateBadge = "Tiède"
        case .serious:
            thermalStateBadge = "Chaud ⚠️"
        case .critical:
            thermalStateBadge = "Critique 🔥"
        @unknown default:
            thermalStateBadge = "Nominal"
        }
    }

    private static func currentProcessFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0.0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    // MARK: - Language & Keyboard Preferences Management
    public func setLanguagePreference(_ pref: String) {
        KaonaL10n.languagePreference = pref
        languagePreference = pref
        uiLanguage = KaonaL10n.current
    }

    public func setLayoutPreference(_ layout: KaonaPhysicalLayout) {
        KaonaL10n.layoutPreference = layout
        layoutPreference = layout
    }

    public func updateKeyboardSettings(_ updated: KaonaKeyboardSettings) {
        let wasKeepWarm = keyboardSettings.backgroundMicKeepWarmEnabled
        let btRouteChanged = (updated.useBluetoothMicHFP != keyboardSettings.useBluetoothMicHFP)
        let clearedPinnedReturnApp = updated.preferredReturnAppId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !keyboardSettings.preferredReturnAppId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        keyboardSettings = updated
        KaonaSharedConfig.keyboardSettings = updated
        if clearedPinnedReturnApp {
            KaonaSharedConfig.clearTrackedForegroundHostApp()
        }
        tapBridge.updateDSP(
            noiseGateEnabled: updated.noiseGateEnabled,
            thresholdDb: Float(updated.inputNoiseGateDb),
            whisperBoostEnabled: updated.whisperBoostEnabled
        )
        if !updated.backgroundMicKeepWarmEnabled && state == "idle" {
            cutMicrophoneStandby()
            return
        } else if btRouteChanged && (isStandbyMicWarm || state == "listening") {
            handleAudioHardwareRouteChanged()
        } else if !wasKeepWarm && updated.backgroundMicKeepWarmEnabled && state == "idle" {
            _ = ensureAudioEngineWarm()
        } else {
            resetStandbyAutoSleepTimer()
        }
        if updated.continuityMicEnabled {
            probePcReachabilityInBackground(force: true)
        }
        syncLiveActivityState(force: true)
        refreshEnergyAndPerfMetrics()
    }

    // MARK: - Non-Blocking Background PC LAN / Tailscale Reachability Probe & Home Wi-Fi Auto-Flush
    public nonisolated static func isPrivateLanEndpoint(_ urlStr: String) -> Bool {
        let trimmed = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmed)?.host?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasSuffix(".local") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    private func startNetworkPathMonitor() {
        guard networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let onWifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let onCellOnly = path.usesInterfaceType(.cellular) && !onWifi
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let wasWifi = self.isOnWiFiNetwork
                self.isOnWiFiNetwork = onWifi
                self.isOnCellularOnly = onCellOnly
                if onCellOnly && self.keyboardSettings.ecoMobileDataAutoFlushEnabled {
                    let primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if tsBase.isEmpty && Self.isPrivateLanEndpoint(primaryBase) && self.isPcConnected {
                        self.isPcConnected = false
                    }
                } else if onWifi && !wasWifi {
                    self.probePcReachabilityInBackground(force: true)
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    await self.triggerHomeWiFiAutoFlushIfNeeded(reason: "wifi_arrival")
                }
            }
        }
        monitor.start(queue: networkMonitorQueue)
        self.networkMonitor = monitor
    }

    private var homeFlushQueueDirURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("HomeFlushQueue", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func enqueueNoteForHomeRtxUpgrade(noteId: String, samples16k: [Int16]) {
        guard samples16k.count >= 6_000 else { return }
        let fileName = "rtx_\(noteId).wav"
        let fileURL = homeFlushQueueDirURL.appendingPathComponent(fileName)
        let wavData = Self.makeWavData(from: samples16k, sampleRate: 16000)
        do {
            try wavData.write(to: fileURL, options: .atomic)
            var queue = KaonaSharedConfig.pendingHomeRtxUpgrades.filter { $0.noteId != noteId }
            queue.append(
                KaonaPendingRtxUpgradeItem(
                    noteId: noteId,
                    audioFileName: fileName,
                    language: uiLanguage == .fr ? "fr+en" : uiLanguage.rawValue
                )
            )
            KaonaSharedConfig.pendingHomeRtxUpgrades = queue
            pendingHomeRtxUpgradesCount = queue.count
        } catch {
            // Non-fatal if disk full
        }
    }

    public func triggerHomeWiFiAutoFlushIfNeeded(reason: String = "auto") async {
        guard !isAutoFlushingHome else { return }
        if reason != "manual" {
            guard keyboardSettings.ecoMobileDataAutoFlushEnabled else { return }
            guard isOnWiFiNetwork || !isOnCellularOnly else { return }
            guard Date().timeIntervalSince(lastAutoFlushAttemptTime) >= 3.5 else { return }
        }
        lastAutoFlushAttemptTime = Date()

        let hasPrompts = !KaonaPromptArchitectCoordinator.shared.queuedPrompts.isEmpty
        let hasRtxNotes = !KaonaSharedConfig.pendingHomeRtxUpgrades.isEmpty
        let unsyncedHistCount = history.filter { $0.device.hasPrefix("iPhone") && !$0.syncedToPC }.count
        guard hasPrompts || hasRtxNotes || unsyncedHistCount > 0 || reason == "manual" else { return }

        let primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [primaryBase, tsBase].filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return }

        var reachableBase: String? = nil
        for base in candidates {
            if isOnCellularOnly && keyboardSettings.ecoMobileDataAutoFlushEnabled && Self.isPrivateLanEndpoint(base) {
                continue
            }
            guard let url = URL(string: "\(base)/api/health") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 0.85
            if let (_, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                reachableBase = base
                break
            }
        }

        guard let activeBase = reachableBase else { return }
        isPcConnected = true
        isAutoFlushingHome = true
        defer {
            isAutoFlushingHome = false
            pendingHomeRtxUpgradesCount = KaonaSharedConfig.pendingHomeRtxUpgrades.count
        }

        let flushedPrompts = await KaonaPromptArchitectCoordinator.shared.flushQueuedPrompts()
        let upgradedNotes = await flushPendingHomeRtxNoteUpgrades(activeBase: activeBase)
        let beforeUnsynced = history.filter { $0.device.hasPrefix("iPhone") && !$0.syncedToPC }.count
        await syncOfflineEntriesWithPC()
        let afterUnsynced = history.filter { $0.device.hasPrefix("iPhone") && !$0.syncedToPC }.count
        let syncedHist = max(0, beforeUnsynced - afterUnsynced)

        if flushedPrompts > 0 || upgradedNotes > 0 || (reason == "manual" && syncedHist > 0) {
            let summaryFr = "🏠 Auto-Flush RTX 4070S : \(flushedPrompts) prompt(s) · \(upgradedNotes) note(s) affinée(s)"
            let summaryEn = "🏠 Home RTX Auto-Flush: \(flushedPrompts) prompt(s) · \(upgradedNotes) note(s) refined"
            let summary = uiLanguage == .fr ? summaryFr : summaryEn
            lastAutoFlushSummary = summary
            statusMessage = summary
            KaonaSharedConfig.postAgentToastForKeyboard(summary)

            // Notify Windows desktop toast via `/api/mobile/home-arrival-summary`
            if let sumUrl = URL(string: "\(activeBase)/api/mobile/home-arrival-summary") {
                var req = URLRequest(url: sumUrl)
                req.httpMethod = "POST"
                req.timeoutInterval = 2.0
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let payload: [String: Any] = [
                    "flushed_prompts": flushedPrompts,
                    "upgraded_notes": upgradedNotes,
                    "synced_history": syncedHist,
                    "device_name": UIDevice.current.name
                ]
                req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
                KaonaGatewaySigner.sign(&req, path: "/api/mobile/home-arrival-summary")
                _ = try? await KaonaNetworkGate.data(for: req)
            }
        }
    }

    private func flushPendingHomeRtxNoteUpgrades(activeBase: String) async -> Int {
        let currentQueue = KaonaSharedConfig.pendingHomeRtxUpgrades
        guard !currentQueue.isEmpty else { return 0 }
        var remaining: [KaonaPendingRtxUpgradeItem] = []
        var upgradedCount = 0

        for item in currentQueue {
            let fileURL = homeFlushQueueDirURL.appendingPathComponent(item.audioFileName)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let wavData = try? Data(contentsOf: fileURL),
                  wavData.count > 2048 else {
                try? FileManager.default.removeItem(at: fileURL)
                continue
            }

            guard let url = URL(string: "\(activeBase)/api/mobile/transcribe") else {
                remaining.append(item)
                continue
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 8.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let existingHint = notes.first(where: { $0.id == item.noteId })?.content ?? ""
            let payload: [String: Any] = [
                "audio_wav_base64": wavData.base64EncodedString(),
                "raw_text": existingHint,
                "app_name": "Kaona Auto-Flush RTX (iPhone)",
                "language": item.language
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/transcribe")

            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = json["ok"] as? Bool, ok,
               let polished = (json["polished_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !polished.isEmpty {
                if let idx = notes.firstIndex(where: { $0.id == item.noteId }) {
                    let nowIso = ISO8601DateFormatter().string(from: Date())
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                    notes[idx].content = polished
                    if !notes[idx].title.contains("RTX") {
                        notes[idx].title = "\(notes[idx].title) · ✨ RTX"
                    }
                    notes[idx].updatedAt = nowIso
                    notes[idx].timestampMs = nowMs
                    KaonaSharedConfig.savedNotes = notes
                    let updated = notes[idx]
                    KaonaMemoryEngine.shared.upsertEntry(
                        KaonaMemoryEntry(
                            id: "note_\(updated.id)",
                            kind: "note",
                            title: updated.title,
                            content: updated.content,
                            device: "iPhone → RTX 4070S",
                            appName: "Notes",
                            windowTitle: updated.title,
                            createdAtISO: updated.createdAt,
                            timestampMs: updated.timestampMs
                        )
                    )
                    KaonaIdClient.shared.enqueueMutation(
                        kind: "note",
                        naturalKey: updated.id,
                        dataDict: [
                            "id": updated.id,
                            "title": updated.title,
                            "content": updated.content,
                            "created_at": updated.createdAt,
                            "updated_at": updated.updatedAt,
                            "timestamp_ms": updated.timestampMs
                        ],
                        deleted: false
                    )
                }
                try? FileManager.default.removeItem(at: fileURL)
                upgradedCount += 1
            } else {
                remaining.append(item)
            }
        }

        KaonaSharedConfig.pendingHomeRtxUpgrades = remaining
        pendingHomeRtxUpgradesCount = remaining.count
        if upgradedCount > 0 {
            await pushPendingCloudIfConnected()
        }
        return upgradedCount
    }

    // MARK: - v3.6 Retroactive Audio Time-Machine (-30s / -60s RAM Ring Buffer + Auto-Cutout Walk Mode)
    public func armTimeMachineWalkMode(minutes: Int? = nil) {
        let mins = max(5, min(120, minutes ?? keyboardSettings.timeMachineWalkDurationMinutes))
        timeMachineWalkTimer?.invalidate()
        let deadline = Date().addingTimeInterval(TimeInterval(mins * 60))
        timeMachineWalkDeadline = deadline
        timeMachineWalkRemainingSec = mins * 60
        isTimeMachineWalkArmed = true

        guard ensureAudioEngineWarm() else {
            isTimeMachineWalkArmed = false
            timeMachineWalkDeadline = nil
            timeMachineWalkRemainingSec = 0
            statusMessage = KaonaL10n.tr("err.mic_perm", uiLanguage)
            return
        }

        resetStandbyAutoSleepTimer()
        timeMachineWalkTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(mins * 60), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isTimeMachineWalkArmed = false
                self.timeMachineWalkDeadline = nil
                self.timeMachineWalkRemainingSec = 0
                if self.state == "idle" {
                    self.cutMicrophoneStandby()
                }
            }
        }
        let msg = uiLanguage == .fr
            ? "⏪ Time-Machine activée pour \(mins) min (coupe-circuit batterie auto)"
            : "⏪ Time-Machine armed for \(mins) min (auto battery cutout)"
        statusMessage = msg
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public func disarmTimeMachineWalkMode() {
        timeMachineWalkTimer?.invalidate()
        timeMachineWalkTimer = nil
        timeMachineWalkDeadline = nil
        timeMachineWalkRemainingSec = 0
        isTimeMachineWalkArmed = false
        if state == "idle" {
            cutMicrophoneStandby()
        }
    }

    @discardableResult
    public func captureTimeMachineRetroactive(seconds: Int? = nil, injectToKeyboard: Bool = false) async -> String? {
        guard !isCapturingTimeMachine else { return nil }
        let reqSec = max(10, min(60, seconds ?? keyboardSettings.timeMachineWindowSeconds))
        let rawSamples = tapBridge.snapshotTimeMachineSamples(lastSeconds: reqSec)
        guard rawSamples.count >= 8_000 else {
            let emptyMsg = uiLanguage == .fr
                ? "⏪ Micro en veille profonde (0 % batterie) : active le Mode Balade (15–60 min) ou ouvre le micro pour mémoriser les 30 dernières secondes."
                : "⏪ Mic in deep sleep (0% battery): arm Walk Mode (15–60 min) or warm mic first to buffer the last 30s."
            statusMessage = emptyMsg
            KaonaSharedConfig.postAgentToastForKeyboard(emptyMsg)
            return nil
        }

        isCapturingTimeMachine = true
        defer { isCapturingTimeMachine = false }
        let t0 = Date()
        let actualSec = max(1, rawSamples.count / 16_000)
        let trimmed = KaonaSharedConfig.trimLeadingAndTrailingSilence(rawSamples, sampleRate: 16000)
        let wavData = Self.makeWavData(from: trimmed, sampleRate: 16000)
        let tmURL = FileManager.default.temporaryDirectory.appendingPathComponent("kaona_timemachine_capture.wav")
        try? wavData.write(to: tmURL, options: .atomic)

        let skipCellular = isOnCellularOnly && keyboardSettings.ecoMobileDataAutoFlushEnabled
        var finalOut = ""
        var rawOut = ""
        var usedSource = "Time-Machine A18 Pro"
        var syncedPC = false

        if !skipCellular && KaonaSharedConfig.useHomePcWhenAvailable && isPcConnected {
            if let remote = await callRemoteKaonaEngineFast(
                wavData: wavData,
                rawText: "",
                beforeText: nil,
                afterText: nil,
                language: uiLanguage == .fr ? "fr+en" : uiLanguage.rawValue,
                appName: "Kaona Time-Machine (-\(actualSec)s)"
            ) {
                let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(remote.text)
                let cleanedRaw = KaonaSharedConfig.stripSubtitleHallucinations(remote.rawText)
                if !cleaned.isEmpty {
                    rawOut = cleanedRaw
                    finalOut = Self.isDestructiveTruncation(verbatim: cleanedRaw, candidate: cleaned)
                        ? KaonaSharedConfig.applyLocalKaonaRules(rawText: cleanedRaw)
                        : cleaned
                    usedSource = "⏪ \(remote.source)"
                    syncedPC = true
                }
            }
        }

        if finalOut.isEmpty, KaonaLocalModelManager.shared.activeModelId != KaonaLocalModelManager.builtInModelId {
            if let customRes = await KaonaLocalModelManager.shared.transcribeIfCustomModelReady(wavURL: tmURL, language: uiLanguage),
               !customRes.text.isEmpty {
                rawOut = customRes.text
                finalOut = KaonaSharedConfig.applyLocalKaonaRules(rawText: customRes.text)
                usedSource = "⏪ \(customRes.modelLabel)"
            }
        }

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalOut.isEmpty && !skipCellular && !groqKey.isEmpty {
            if let groqRaw = await callDirectGroqWhisperTurbo(apiKey: groqKey, wavData: wavData) {
                rawOut = groqRaw
                finalOut = KaonaSharedConfig.applyLocalKaonaRules(rawText: groqRaw)
                usedSource = "⏪ Groq Whisper Turbo"
            }
        }

        if finalOut.isEmpty {
            if let localText = await transcribeOnDeviceMultilingualSpeechFile(url: tmURL, liveHint: ""), !localText.isEmpty {
                rawOut = localText
                finalOut = KaonaSharedConfig.applyLocalKaonaRules(rawText: localText)
                usedSource = "⏪ A18 Pro Neural Engine"
            }
        }

        guard !finalOut.isEmpty else {
            let noSpeech = uiLanguage == .fr
                ? "⏪ Aucune parole intelligible détectée sur les \(actualSec) dernières secondes."
                : "⏪ No speech detected in the last \(actualSec) seconds."
            statusMessage = noSpeech
            KaonaSharedConfig.postAgentToastForKeyboard(noSpeech)
            return nil
        }

        let elapsedMs = max(20, Int(Date().timeIntervalSince(t0) * 1000.0))
        let noteTitle = "⏪ Time-Machine (-\(actualSec) s)"
        let noteId = saveVoiceNote(content: finalOut, customTitle: noteTitle)
        if !syncedPC && (skipCellular || !isPcConnected) && keyboardSettings.ecoMobileDataAutoFlushEnabled {
            enqueueNoteForHomeRtxUpgrade(noteId: noteId, samples16k: trimmed)
        }

        let entryId = UUID().uuidString
        let savedAudio = saveRollingDictationAudio(entryId: entryId, samples16k: trimmed)
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        let histEntry = KaonaHistoryEntry(
            id: entryId,
            text: finalOut,
            rawText: rawOut.isEmpty ? finalOut : rawOut,
            audioFileName: savedAudio,
            time: df.string(from: Date()),
            ms: elapsedMs,
            engine: usedSource,
            device: "iPhone Time-Machine",
            syncedToPC: syncedPC,
            syncedToCloud: false
        )
        history.insert(histEntry, at: 0)
        KaonaSharedConfig.savedHistory = history
        lastTranscript = finalOut
        lastLatencyMs = elapsedMs
        lastEngineUsed = usedSource
        UIPasteboard.general.string = finalOut
        UINotificationFeedbackGenerator().notificationOccurred(.success)

        let okMsg = uiLanguage == .fr
            ? "⏪ -\(actualSec) s rattrapées & sauvées dans Notes !"
            : "⏪ Caught last \(actualSec)s & saved to Notes!"
        statusMessage = okMsg
        KaonaSharedConfig.postAgentToastForKeyboard(okMsg)

        if injectToKeyboard {
            KaonaSharedConfig.pendingInjection = KaonaPendingInjection(
                text: finalOut,
                isReplaceField: false,
                badgeLabel: "⏪ -\(actualSec)s"
            )
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTextReady)
        }
        return finalOut
    }

    public func probePcReachabilityInBackground(force: Bool = false) {
        let now = Date()
        if !force && now.timeIntervalSince(lastPcProbeTime) < 18.0 {
            return
        }
        lastPcProbeTime = now
        let primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let skipPrivateLan = isOnCellularOnly && keyboardSettings.ecoMobileDataAutoFlushEnabled
        let candidates = [primaryBase, tsBase].filter { base in
            guard !base.isEmpty else { return false }
            if skipPrivateLan && Self.isPrivateLanEndpoint(base) { return false }
            return true
        }
        guard !candidates.isEmpty, (KaonaSharedConfig.useHomePcWhenAvailable || keyboardSettings.continuityMicEnabled) else {
            if isPcConnected { isPcConnected = false }
            return
        }
        Task.detached(priority: .utility) {
            var reachable = false
            for base in candidates {
                guard let url = URL(string: "\(base)/api/health") ?? URL(string: base) else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                req.timeoutInterval = 1.05
                if let (_, resp) = try? await KaonaNetworkGate.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode) {
                    reachable = true
                    break
                }
            }
            let isReachable = reachable
            await MainActor.run {
                let wasConnected = FlowAudioDaemon.shared.isPcConnected
                if FlowAudioDaemon.shared.isPcConnected != isReachable {
                    FlowAudioDaemon.shared.isPcConnected = isReachable
                }
                if isReachable && !wasConnected {
                    Task { @MainActor in
                        await FlowAudioDaemon.shared.triggerHomeWiFiAutoFlushIfNeeded(reason: "pc_reachable")
                    }
                }
            }
        }
    }

    // MARK: - Dynamic Island & Lock Screen Live Activity Lifecycle
    private func cleanupOrphanedLiveActivities() {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            Task {
                for activity in Activity<KaonaDictationActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        #endif
    }

    private var activeEngineShortBadge: String {
        if keyboardSettings.continuityMicEnabled && isPcConnected {
            return "PC Mic"
        }
        let groq = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groq.isEmpty { return "Groq Turbo" }
        let gem = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !gem.isEmpty && gem.hasPrefix("AIza") { return "Gemini" }
        let localId = KaonaLocalModelManager.shared.activeModelId
        if localId.hasPrefix("whisperkit") { return "Whisper ANE" }
        if localId.hasPrefix("moonshine") { return "Moonshine" }
        return "A18 Pro"
    }

    public func syncLiveActivityState(force: Bool = false) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }

        // Discreet Dynamic Island by default: ONLY display during active dictation ("listening") or AI cleanup ("processing"),
        // unless the user explicitly enabled `showStandbyInDynamicIsland` in Settings!
        let isActivelyDictating = (state == "listening" || state == "processing")
        let allowStandbyIsland = (isStandbyMicWarm && keyboardSettings.showStandbyInDynamicIsland)
        if !isActivelyDictating && !allowStandbyIsland {
            let boxed = liveActivityBox as? Activity<KaonaDictationActivityAttributes>
            liveActivityBox = nil
            Task {
                if let boxed = boxed {
                    await boxed.end(nil, dismissalPolicy: .immediate)
                }
                for activity in Activity<KaonaDictationActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
            return
        }

        let nowTs = CACurrentMediaTime()
        if !force && state == "listening" && (nowTs - lastLiveActivityUpdateTs) < 0.34 {
            return
        }
        lastLiveActivityUpdateTs = nowTs

        let phase: String
        let snippet: String
        switch state {
        case "listening":
            phase = "listening"
            snippet = livePartialTranscript.isEmpty ? KaonaL10n.speakNowPrompt(uiLanguage) : livePartialTranscript
        case "processing":
            phase = "cleanup"
            snippet = livePartialTranscript.isEmpty ? KaonaL10n.aiCleanupPrompt(uiLanguage) : livePartialTranscript
        case "injected":
            phase = "injected"
            snippet = lastTranscript
        default:
            phase = keyboardSettings.continuityMicEnabled ? "continuity" : "standby"
            snippet = lastTranscript
        }

        let peakBar = bars.max() ?? 0.09
        let contentState = KaonaDictationActivityAttributes.ContentState(
            phase: phase,
            liveSnippet: String(snippet.suffix(96)),
            engineBadge: activeEngineShortBadge,
            audioLevel: peakBar,
            isVoiceNoteMode: captureNextDictationAsNote,
            dictationCount: sessionDictationCount,
            phaseStartedAt: Date()
        )
        let content = ActivityContent(state: contentState, staleDate: nil)

        if let existing = liveActivityBox as? Activity<KaonaDictationActivityAttributes> {
            Task {
                await existing.update(content)
            }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                let attrs = KaonaDictationActivityAttributes(sessionStartedAt: Date())
                let created = try Activity.request(attributes: attrs, content: content, pushType: nil)
                liveActivityBox = created
            } catch {
                // Live Activities may be disabled in Settings or background-restricted; non-fatal.
            }
        }
        #endif
    }

    // MARK: - Audio Interruptions & AirPods / Bluetooth Route Switch Resilience
    private func observeAudioSessionAndRouteEvents() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeVal = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if typeVal == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor in
                    guard let self = self else { return }
                    if self.state == "listening" {
                        self.stopAndTranscribe()
                    }
                }
            } else if typeVal == AVAudioSession.InterruptionType.ended.rawValue {
                Task { @MainActor in
                    guard let self = self else { return }
                    guard self.isDaemonRunning else { return }
                    // Recover .playAndRecord ONLY if Keep-Warm is enabled and the mic session was still warm:
                    // an interruption must not re-open a standby its timeout had already ended.
                    if self.keyboardSettings.backgroundMicKeepWarmEnabled && self.isStandbyMicWarm {
                        if let old = self.audioEngine, !old.isRunning {
                            old.inputNode.removeTap(onBus: 0)
                            old.stop()
                            self.audioEngine = nil
                        }
                        if !self.ensureAudioEngineWarm() {
                            for delay in [0.55, 1.35] {
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                                    guard let self = self, self.isDaemonRunning, self.keyboardSettings.backgroundMicKeepWarmEnabled else { return }
                                    if !self.isStandbyMicWarm {
                                        _ = self.ensureAudioEngineWarm()
                                    }
                                }
                            }
                        }
                    } else if self.state == "idle" {
                        self.cutMicrophoneStandby(allowSilentKeepAlive: self.keyboardSettings.backgroundMicKeepWarmEnabled)
                    }
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.audioEngine = nil
                self.silentKeepAlivePlayer = nil
                self.isStandbyMicWarm = false
                self.isSilentKeepAliveActive = false
                if self.isDaemonRunning {
                    self.startBackgroundFlowSession()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonVal = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal)
            guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
            Task { @MainActor in
                self?.handleAudioHardwareRouteChanged()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleAudioHardwareRouteChanged()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.tapBridge.setMeterInIdle(true)
                self.refreshEnergyAndPerfMetrics()
                self.ensureHeartbeatTimerRunning()
                _ = self.installedHostReturnApps()
                if self.pendingAutoStartDictation || self.pendingColdStartAutoHopReturn {
                    self.executePendingColdStartDictationAndAutoReturnIfNeeded()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.tapBridge.setMeterInIdle(false)
                self.refreshEnergyAndPerfMetrics()
                // Keep heartbeat alive whenever hardware mic OR zero-mic-dot silent keep-alive is active!
                if !self.isStandbyMicWarm && !self.isSilentKeepAliveActive && self.state == "idle" {
                    self.heartbeatTimer?.invalidate()
                    self.heartbeatTimer = nil
                }
            }
        }
    }

    private var activeSpeechLocaleId: String {
        if let custom = KaonaSharedConfig.resolvedActiveCustomStyle(),
           let code = custom.normalizedLanguageCode {
            if let langEnum = KaonaUILanguage(rawValue: code) {
                return langEnum.primarySpeechLocale
            }
            if code.contains("-") {
                return code
            }
        }
        return uiLanguage.primarySpeechLocale
    }

    private func handleAudioHardwareRouteChanged() {
        if state == "listening" {
            if let old = audioEngine {
                old.inputNode.removeTap(onBus: 0)
                old.stop()
                audioEngine = nil
            }
            if ensureAudioEngineWarm() {
                startLiveSpeechRecognizerTask(localeId: activeSpeechLocaleId)
                tapBridge.setCapturing(true, request: speechRequest)
            }
        } else if isStandbyMicWarm && state == "idle" {
            if let old = audioEngine {
                old.inputNode.removeTap(onBus: 0)
                old.stop()
                audioEngine = nil
            }
            _ = ensureAudioEngineWarm()
        }
    }

    public func refreshKeyboardStatus() {
        var modeDescriptions: [String] = []
        let added = UITextInputMode.activeInputModes.contains { mode in
            let desc = String(describing: mode)
            let id = (mode.value(forKey: "identifier") as? String) ?? ""
            modeDescriptions.append("\(mode.primaryLanguage ?? "nil")|\(id)|\(desc)")
            return desc.lowercased().contains("kaonaspeech") || id.lowercased().contains("kaonaspeech")
        }
        KaonaSharedConfig.sharedDefaults.set(modeDescriptions, forKey: "diag_input_modes")
        isKeyboardAddedInSettings = added || isKeyboardFullAccessActive
    }

    public func requestPermissionsAndStartSession() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            SFSpeechRecognizer.requestAuthorization { _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    if granted {
                        self.startBackgroundFlowSession()
                        self.consumePendingLaunchActionIfNeeded()
                        if self.pendingAutoStartDictation {
                            let shouldReturn = self.pendingColdStartAutoHopReturn
                            self.pendingAutoStartDictation = false
                            self.pendingColdStartAutoHopReturn = false
                            if self.state != "listening" && self.state != "processing" {
                                self.captureNextDictationAsNote = false
                                if self.startRecording(armSilenceWatchdog: true) && shouldReturn {
                                    self.triggerAutoReturnAfterColdStart()
                                }
                            } else if shouldReturn {
                                self.triggerAutoReturnAfterColdStart()
                            }
                        }
                    } else {
                        self.statusMessage = KaonaL10n.tr("err.mic_perm", self.uiLanguage)
                    }
                }
            }
        }
    }

    public func handleAutoHopColdStartURL(isAutoHop: Bool, hostHint: String? = nil) {
        KaonaSharedConfig.setSharedKeychainString(nil, forKey: "kaona_pending_launch_action")
        if let hint = hostHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            pendingColdStartExplicitHostId = hint
            if hint != "__none__" {
                KaonaSharedConfig.recordForegroundHostApp(id: hint)
            }
        } else {
            pendingColdStartExplicitHostId = nil
        }
        if isAutoHop {
            isAutoHopBannerVisible = true
        }
        captureNextDictationAsNote = false
        pendingAutoStartDictation = true
        pendingColdStartAutoHopReturn = isAutoHop

        if UIApplication.shared.applicationState == .active {
            executePendingColdStartDictationAndAutoReturnIfNeeded()
        } else {
            // App is cold-launching (.inactive -> .active): `didBecomeActiveNotification` will run it immediately,
            // plus this 0.35s fallback guarantees execution even if `.onOpenURL` arrived right on the transition edge.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self = self else { return }
                if self.pendingAutoStartDictation || self.pendingColdStartAutoHopReturn {
                    self.executePendingColdStartDictationAndAutoReturnIfNeeded()
                }
            }
        }
    }

    private func executePendingColdStartDictationAndAutoReturnIfNeeded() {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            requestPermissionsAndStartSession()
            return
        }
        let shouldReturn = pendingColdStartAutoHopReturn
        startBackgroundFlowSession()
        if state != "listening" && state != "processing" {
            captureNextDictationAsNote = false
            if startRecording(armSilenceWatchdog: true) {
                pendingAutoStartDictation = false
                pendingColdStartAutoHopReturn = false
                if shouldReturn {
                    triggerAutoReturnAfterColdStart()
                }
            }
        } else {
            pendingAutoStartDictation = false
            pendingColdStartAutoHopReturn = false
            if shouldReturn {
                triggerAutoReturnAfterColdStart()
            }
        }
    }

    public func installedHostReturnApps() -> [KaonaHostAppTarget] {
        let detected = KaonaHostAppTarget.catalog.filter { target in
            guard let url = target.launchURL else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
        let ids = detected.map(\.id)
        if !ids.isEmpty && KaonaSharedConfig.installedHostAppIds != ids {
            KaonaSharedConfig.installedHostAppIds = ids
        }
        return detected
    }

    public func jumpToHostApp(_ target: KaonaHostAppTarget, pinAsDefault: Bool = false) {
        guard let url = target.launchURL else { return }
        if pinAsDefault {
            KaonaSharedConfig.recordForegroundHostApp(id: target.id)
            KaonaSharedConfig.lastReturnedHostAppId = target.id
            var next = keyboardSettings
            next.preferredReturnAppId = target.id
            updateKeyboardSettings(next)
        }
        isAutoHopBannerVisible = false
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    private func resolveAutoReturnTarget() -> (url: URL, appId: String?)? {
        // Explicit "__none__" means the keyboard detected a real host app without a public return URL scheme (e.g. Safari):
        // NEVER hijack the user into Messages or another unrelated app!
        if pendingColdStartExplicitHostId == "__none__" {
            return nil
        }
        // Priority 0: Explicit `?host=` detected live from the keyboard extension
        if let explicit = pendingColdStartExplicitHostId,
           let target = KaonaHostAppTarget.target(for: explicit),
           let url = target.launchURL,
           UIApplication.shared.canOpenURL(url) {
            return (url, target.id)
        }
        // Priority 1: Fresh foreground host app tracked via `KaonaTrackOpenedAppIntent` / `KaonaRememberHostAppIntent` / PoGo (10-min TTL)
        if let recentId = KaonaSharedConfig.recentForegroundHostAppId(maxAgeSeconds: 600.0),
           let target = KaonaHostAppTarget.target(for: recentId),
           let url = target.launchURL,
           UIApplication.shared.canOpenURL(url) {
            return (url, target.id)
        }
        // Priority 2: User-selected fixed Cold-Start Return App in Settings (only when user explicitly pinned an app)
        let prefId = keyboardSettings.preferredReturnAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefId.isEmpty,
           let target = KaonaHostAppTarget.target(for: prefId),
           let url = target.launchURL,
           UIApplication.shared.canOpenURL(url) {
            return (url, target.id)
        }
        // Priority 3: Optional Apple Shortcut bridge (`Kaona Return`)
        if keyboardSettings.autoReturnShortcutEnabled {
            let rawName = keyboardSettings.autoReturnShortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortcutName = rawName.isEmpty ? "Kaona Return" : rawName
            if let encoded = shortcutName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "shortcuts://run-shortcut?name=\(encoded)") {
                return (url, nil)
            }
        }
        // In Auto mode when iOS sandbox hides the previous app and no Shortcut tracked it,
        // NEVER blindly redirect to Messages or a stale app — let the user tap iOS's top-left `◀` back breadcrumb!
        return nil
    }

    public func triggerAutoReturnAfterColdStart() {
        guard let resolved = resolveAutoReturnTarget() else { return }
        pendingColdStartExplicitHostId = nil
        let targetURL = resolved.url
        let targetAppId = resolved.appId
        // Wait 0.26s so CoreAudio (.playAndRecord), Dynamic Island Live Activity, and incoming SpringBoard transition settle cleanly!
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            self?.attemptOpenAutoReturnURL(targetURL, appId: targetAppId, remainingRetries: 2)
        }
    }

    private func attemptOpenAutoReturnURL(_ targetURL: URL, appId: String?, remainingRetries: Int) {
        UIApplication.shared.open(targetURL, options: [:]) { [weak self] success in
            if success {
                Task { @MainActor in
                    if let appId = appId {
                        KaonaSharedConfig.lastReturnedHostAppId = appId
                    }
                    self?.isAutoHopBannerVisible = false
                }
            } else if remainingRetries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in
                    self?.attemptOpenAutoReturnURL(targetURL, appId: appId, remainingRetries: remainingRetries - 1)
                }
            }
        }
    }

    public func consumePendingLaunchActionIfNeeded() {
        guard let action = KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_pending_launch_action"),
              !action.isEmpty else {
            return
        }
        KaonaSharedConfig.setSharedKeychainString(nil, forKey: "kaona_pending_launch_action")
        pendingAutoStartDictation = false
        startBackgroundFlowSession()
        if state != "listening" && state != "processing" {
            captureNextDictationAsNote = (action == "voicenote")
            _ = startRecording(armSilenceWatchdog: true)
        }
    }

    // MARK: - Local Loopback HTTP IPC Server (127.0.0.1:28765)
    public func startLocalIPCServer() {
        guard ipcListener == nil else { return }
        do {
            _ = KaonaSharedConfig.getOrCreateLocalIpcToken()
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: 28765)
            listener.newConnectionHandler = { [weak self] conn in
                conn.start(queue: .main)
                Task { @MainActor in
                    self?.handleIPCConnection(conn)
                }
            }
            listener.start(queue: .main)
            self.ipcListener = listener
        } catch {
            print("Failed to start local IPC server on 28765: \(error)")
        }
    }

    private func handleIPCConnection(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, let rawReq = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            Task { @MainActor in
                // Security check: enforce Host header and shared token verification
                let lines = rawReq.components(separatedBy: "\r\n")
                var hostValid = false
                var tokenValid = false
                let expectedToken = KaonaSharedConfig.getLocalIpcToken()

                for line in lines.dropFirst() {
                    if line.isEmpty { break } // End of HTTP headers
                    let lower = line.lowercased()
                    if lower.hasPrefix("host:") {
                        let hostVal = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if hostVal == "127.0.0.1:28765" || hostVal == "localhost:28765" || hostVal == "127.0.0.1" || hostVal == "localhost" {
                            hostValid = true
                        }
                    } else if lower.hasPrefix("x-kaona-ipc-token:") {
                        let clientTok = line.dropFirst(18).trimmingCharacters(in: .whitespacesAndNewlines)
                        if let expected = expectedToken, !expected.isEmpty, clientTok == expected {
                            tokenValid = true
                        }
                    }
                }

                if !hostValid {
                    let forbiddenHeader = "HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: 24\r\nConnection: close\r\n\r\n{\"error\":\"invalid_host\"}"
                    conn.send(content: Data(forbiddenHeader.utf8), completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                    return
                }

                if !tokenValid {
                    let unauthHeader = "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: 24\r\nConnection: close\r\n\r\n{\"error\":\"unauthorized\"}"
                    conn.send(content: Data(unauthHeader.utf8), completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                    return
                }

                let responseDict = await self.processIPCRequest(rawReq)
                let bodyData = (try? JSONSerialization.data(withJSONObject: responseDict)) ?? Data("{}".utf8)
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
                var fullData = Data(header.utf8)
                fullData.append(bodyData)
                conn.send(content: fullData, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
    }

    private func processIPCRequest(_ rawReq: String) async -> [String: Any] {
        if !isKeyboardFullAccessActive {
            isKeyboardFullAccessActive = true
            isKeyboardAddedInSettings = true
            UserDefaults.standard.set(true, forKey: "kaona_kb_full_access_seen")
        }
        let lines = rawReq.components(separatedBy: "\r\n")
        let firstLine = lines.first ?? ""
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/state"

        var parsedJson: [String: Any]? = nil
        if let bodyRange = rawReq.range(of: "\r\n\r\n") {
            let bodyStr = String(rawReq[bodyRange.upperBound...])
            if let bodyData = bodyStr.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                parsedJson = json
                // The keyboard says when it dictates into a password / one-time-code field.
                // Only a raise is taken from here; the flag is lowered by the keyboard's next
                // ordinary dictation or once the result is delivered.
                let sensitiveTarget = (json["sensitive"] as? String) == "1"
                if sensitiveTarget {
                    KaonaSharedConfig.dictationTargetIsSensitiveField = true
                }
                if let b = json["before_text"] as? String {
                    KaonaSharedConfig.cursorBeforeText = sensitiveTarget ? "" : b
                }
                if let a = json["after_text"] as? String {
                    KaonaSharedConfig.cursorAfterText = sensitiveTarget ? "" : a
                }
            }
        }

        if path == "/ai_assist" {
            return await handleAIAssistIPC(parsedJson)
        }
        if path == "/memory_ask" {
            let q = ((parsedJson?["question"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let filterRaw = (parsedJson?["filter"] as? String) ?? "all"
            let langRaw = (parsedJson?["lang"] as? String) ?? uiLanguage.rawValue
            let filter = KaonaMemoryFilterKind(rawValue: filterRaw) ?? .all
            let lang = KaonaUILanguage(rawValue: langRaw) ?? uiLanguage
            let answer = await KaonaMemoryEngine.shared.ask(question: q, filterKind: filter, lang: lang)
            if let encoded = try? JSONEncoder().encode(answer),
               let dict = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] {
                return dict
            }
            return ["question": q, "answerText": "", "sources": [], "engineUsed": "Error", "totalIndexedCount": 0]
        }

        var needsForeground = false
        switch path {
        case "/ack_inject":
            if let ackId = parsedJson?["id"] as? String, !ackId.isEmpty {
                KaonaSharedConfig.acknowledgeInjection(id: ackId)
            }
        case "/learn_dict":
            if let orig = parsedJson?["word"] as? String,
               let repl = parsedJson?["replacement"] as? String,
               !orig.isEmpty, !repl.isEmpty {
                addDictionaryEntry(word: orig, replacement: repl)
            }
        case "/start_voice_edit":
            if state != "listening" && state != "processing" {
                captureNextDictationAsNote = false
                isMemoryVoiceQuerySession = false
                let targetText = ((parsedJson?["target_text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let convCtx = ((parsedJson?["conversation_context"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !targetText.isEmpty {
                    activeVoiceEditRequest = KaonaPendingVoiceEditRequest(
                        targetText: targetText,
                        conversationContext: convCtx
                    )
                    isVoiceEditSession = true
                    KaonaSharedConfig.clearPendingVoiceEdit()
                } else if let armed = KaonaSharedConfig.consumePendingVoiceEdit() {
                    activeVoiceEditRequest = armed
                    isVoiceEditSession = true
                }
                let started = startRecording(armSilenceWatchdog: true)
                if !started {
                    needsForeground = true
                }
            }
        case "/start":
            if state != "listening" && state != "processing" {
                captureNextDictationAsNote = false
                isMemoryVoiceQuerySession = false
                if let armed = KaonaSharedConfig.consumePendingVoiceEdit() {
                    activeVoiceEditRequest = armed
                    isVoiceEditSession = true
                } else {
                    activeVoiceEditRequest = nil
                    isVoiceEditSession = false
                }
                let started = startRecording(armSilenceWatchdog: true)
                if !started {
                    needsForeground = true
                }
            }
        case "/stop":
            if state == "listening" {
                stopAndTranscribe()
            }
        case "/insert_raw":
            if isVoiceEditSession {
                stopAndTranscribe()
            } else {
                insertRawImmediatelyFromLiveHint()
            }
        case "/toggle":
            toggleRecording()
        case "/cancel":
            cancelRecording()
        case "/retry":
            retryLastRecording()
        case "/capture_time_machine":
            let sec = (parsedJson?["seconds"] as? Int) ?? keyboardSettings.timeMachineWindowSeconds
            let inject = (parsedJson?["inject"] as? Bool) ?? true
            Task { @MainActor in
                _ = await self.captureTimeMachineRetroactive(seconds: sec, injectToKeyboard: inject)
            }
        default:
            if path == "/state" && state == "idle" && Date().timeIntervalSince(lastBackgroundCloudSyncCheck) >= 45.0 {
                lastBackgroundCloudSyncCheck = Date()
                let lastCloudTs = KaonaSharedConfig.sharedDefaults.double(forKey: "kaona_id_last_sync_ts")
                if (Date().timeIntervalSince1970 - lastCloudTs) >= 45.0 && KaonaIdClient.shared.isAuthenticated {
                    Task { @MainActor [weak self] in
                        await self?.syncAll()
                    }
                }
            }
        }

        let pending = KaonaSharedConfig.pendingInjection
        let hasKaonaTok = !(KaonaIdClient.shared.token ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let authedEmail = KaonaSharedConfig.authenticatedKaonaEmail ?? ""
        return [
            "ok": !needsForeground,
            "needs_foreground": needsForeground,
            "state": state,
            "is_voice_edit": isVoiceEditSession,
            "bars": bars,
            "live_partial": livePartialTranscript,
            "has_recoverable": hasRecoverableAudio,
            "daemon_active": isDaemonRunning,
            "standby_warm": isStandbyMicWarm,
            "mic_hw_warm": isStandbyMicWarm,
            "pending_id": pending?.id ?? "",
            "pending_text": pending?.text ?? "",
            "pending_is_replace": pending?.isReplaceField ?? false,
            "pending_badge": pending?.badgeLabel ?? "",
            "pogo_auth": KaonaSharedConfig.isPokemonGoAuthorizedUser,
            "kaona_has_token": hasKaonaTok,
            "kaona_email": authedEmail,
            "time_machine_sec": timeMachineBufferedSeconds,
            "live_field_stream": keyboardSettings.liveFieldStreamingDictation,
            "cancel_seq": cancelSequence,
            "is_cellular_eco": (isOnCellularOnly && keyboardSettings.ecoMobileDataAutoFlushEnabled)
        ]
    }

    private func handleAIAssistIPC(_ json: [String: Any]?) async -> [String: Any] {
        let mode = (json?["mode"] as? String) ?? "rewrite"
        let text = ((json?["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let action = (json?["action"] as? String) ?? "fix"
        // Security check: Do not allow arbitrary, untrusted system_prompt override via IPC.
        guard !text.isEmpty else {
            return ["ok": false]
        }

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if mode == "replies" || mode == "rephrase_variants" {
            let maxItems = (mode == "rephrase_variants") ? 4 : 3
            let sys = (mode == "rephrase_variants")
                ? "Propose 4 distinct, natural, ready-to-send ways to rephrase the user's text in the exact same language (1 fluid & natural, 2 concise & direct, 3 polished & professional, 4 warm & friendly) while keeping 100% of its facts, names, and intent. Output ONLY the 4 variants separated by a line containing exactly --- with no numbering, labels, or quotes."
                : "Generate exactly 3 natural, genuinely specific smart replies in the exact same language as the message (1 helpful/affirmative, 1 follow-up question or concrete suggestion, 1 polite alternative/deferral). Output ONLY the 3 replies separated by a line containing exactly --- with no numbering or quotes."
            var rawOut: String? = nil
            if !groqKey.isEmpty {
                rawOut = await callGroqChatRewrite(apiKey: groqKey, text: text, instruction: sys)
            }
            if rawOut == nil && !geminiKey.isEmpty {
                rawOut = await callGeminiTextRewrite(apiKey: geminiKey, text: text, instruction: sys)
            }
            if rawOut == nil {
                rawOut = await callAppleFoundationModel(text: text, instruction: sys)
            }
            if let rawOut = rawOut {
                let rawChunks: [String]
                if rawOut.contains("---") {
                    let pattern = "(?:^|\\n)\\s*---+\\s*(?:\\n|$)"
                    if let rx = try? NSRegularExpression(pattern: pattern, options: []) {
                        let ns = rawOut as NSString
                        let matches = rx.matches(in: rawOut, options: [], range: NSRange(location: 0, length: ns.length))
                        var parts: [String] = []
                        var lastLoc = 0
                        for m in matches {
                            parts.append(ns.substring(with: NSRange(location: lastLoc, length: m.range.location - lastLoc)))
                            lastLoc = m.range.location + m.range.length
                        }
                        parts.append(ns.substring(from: lastLoc))
                        rawChunks = parts
                    } else {
                        rawChunks = rawOut.components(separatedBy: "---")
                    }
                } else {
                    rawChunks = rawOut.components(separatedBy: .newlines)
                }
                let items = rawChunks
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !items.isEmpty {
                    return ["ok": true, "replies": Array(items.prefix(maxItems)), "result": rawOut]
                }
            }
            return ["ok": false]
        } else {
            let instruction: String
            switch action {
            case "rephrase":
                instruction = "Turn this rough draft or shorthand into a smooth, natural, ready-to-send message in the exact same language while preserving its exact intent. Output ONLY the rewritten text."
            case "pro", "email":
                instruction = "Rewrite this text in a polished, confident, professional tone in the exact same language. Output ONLY the rewritten text."
            case "concise":
                instruction = "Make this text shorter, clearer, and more direct while keeping the same language. Output ONLY the rewritten text."
            case "warm":
                instruction = "Rewrite this text in a warm, friendly, natural tone in the exact same language. Output ONLY the rewritten text."
            case "translate_en", "tr_en":
                instruction = "Translate this text into natural, idiomatic English. Output ONLY the English translation."
            case "translate_fr", "tr_fr":
                instruction = "Traduis ce texte dans un français naturel et fluide. Retourne UNIQUEMENT la traduction française."
            default:
                instruction = "Fix all spelling, grammar, apostrophes, and punctuation cleanly while preserving the exact language and meaning. Output ONLY the corrected text."
            }

            var out: String? = nil
            if !groqKey.isEmpty {
                out = await callGroqChatRewrite(apiKey: groqKey, text: text, instruction: instruction)
            }
            if out == nil && !geminiKey.isEmpty {
                out = await callGeminiTextRewrite(apiKey: geminiKey, text: text, instruction: instruction)
            }
            if out == nil {
                out = await callAppleFoundationModel(text: text, instruction: instruction)
            }
            if let out = out?.trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty {
                return ["ok": true, "result": out]
            }
            return ["ok": false]
        }
    }

    /// Instant 0ms escape hatch when user taps `"Insérer brut"` during post-dictation AI cleanup!
    public func insertRawImmediatelyFromLiveHint() {
        let raw = livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        skipCleanupRequested = true
        if state == "listening" {
            pauseCaptureKeepEngineWarm()
        }
        let formatted = KaonaSharedConfig.applyLocalKaonaRules(
            rawText: raw,
            beforeText: KaonaSharedConfig.cursorBeforeText,
            afterText: KaonaSharedConfig.cursorAfterText
        )
        let out = formatted.isEmpty ? raw : formatted
        let rawAudioSamples = recordedSamples16k
        let entryId = UUID().uuidString
        let savedAudio = saveRollingDictationAudio(entryId: entryId, samples16k: rawAudioSamples)
        livePartialTranscript = ""
        KaonaSharedConfig.livePartialShared = ""
        deliverFinalDictationResult(
            entryId: entryId,
            finalOut: out,
            rawVerbatim: raw,
            audioFileName: savedAudio,
            elapsedMs: 12,
            usedSource: "Instant Raw ANE",
            syncedWithPC: false,
            saveAsNote: captureNextDictationAsNote
        )
        captureNextDictationAsNote = false
    }

    private static func makeWavData(from samples: [Int16], sampleRate: UInt32 = 16000) -> Data {
        let dataSize = UInt32(samples.count * 2)
        let fileSize = 36 + dataSize
        var data = Data(capacity: Int(44 + dataSize))
        data.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: fileSize.littleEndian) { data.append(contentsOf: $0) }
        data.append("WAVEfmt ".data(using: .ascii)!)
        let fmtSize: UInt32 = 16
        let audioFormat: UInt16 = 1
        let numChannels: UInt16 = 1
        let byteRate: UInt32 = sampleRate * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        withUnsafeBytes(of: fmtSize.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: audioFormat.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: numChannels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        samples.withUnsafeBufferPointer { ptr in
            data.append(
                UnsafeBufferPointer(
                    start: UnsafeRawPointer(ptr.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                    count: Int(dataSize)
                )
            )
        }
        return data
    }

    // MARK: - Instant-Standby Audio Engine (0 ms Start From Keyboard + Zero-Mic-Dot All-Day Silent Keep-Alive)
    private func ensureHeartbeatTimerRunning() {
        guard heartbeatTimer == nil else { return }
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 3.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.isStandbyMicWarm || self.isSilentKeepAliveActive || UIApplication.shared.applicationState == .active {
                    KaonaSharedConfig.touchDaemonHeartbeat(
                        micWarm: self.isStandbyMicWarm,
                        ipcAlive: self.isStandbyMicWarm || self.isSilentKeepAliveActive
                    )
                }
                self.refreshKeyboardStatus()
                self.probePcReachabilityInBackground()
                self.refreshEnergyAndPerfMetrics()
            }
        }
    }

    public func startBackgroundFlowSession() {
        startLocalIPCServer()
        if keyboardSettings.backgroundMicKeepWarmEnabled {
            _ = ensureAudioEngineWarm()
        } else {
            isStandbyMicWarm = false
            isSilentKeepAliveActive = false
            KaonaSharedConfig.touchDaemonHeartbeat(micWarm: false, ipcAlive: false)
        }
        isDaemonRunning = true
        probePcReachabilityInBackground()
        syncLiveActivityState(force: true)
        refreshEnergyAndPerfMetrics()
        ensureHeartbeatTimerRunning()
    }

    private func resetStandbyAutoSleepTimer() {
        standbySleepTimer?.invalidate()
        standbySleepTimer = nil
        if isTimeMachineWalkArmed, let tmDl = timeMachineWalkDeadline, tmDl > Date() {
            standbySleepDeadline = tmDl
            standbyRemainingSeconds = max(0, Int(tmDl.timeIntervalSinceNow.rounded()))
            return
        }
        guard keyboardSettings.backgroundMicKeepWarmEnabled else {
            standbySleepDeadline = nil
            standbyRemainingSeconds = 0
            return
        }
        let mins = keyboardSettings.standbyTimeoutMinutes
        guard mins > 0 else {
            // 0 = ∞ Always On while armed
            standbySleepDeadline = nil
            standbyRemainingSeconds = 0
            return
        }
        let interval = TimeInterval(mins * 60)
        standbySleepDeadline = Date().addingTimeInterval(interval)
        standbyRemainingSeconds = mins * 60
        standbySleepTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.state == "idle" {
                    // Release hardware mic (turning OFF orange Dynamic Island mic dot!) while keeping silent IPC alive all day!
                    self.cutMicrophoneStandby(allowSilentKeepAlive: self.keyboardSettings.backgroundMicKeepWarmEnabled)
                }
            }
        }
    }

    @discardableResult
    public func ensureAudioEngineWarm() -> Bool {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        resetStandbyAutoSleepTimer()

        if let existing = audioEngine, existing.isRunning {
            isStandbyMicWarm = true
            isSilentKeepAliveActive = false
            isDaemonRunning = true
            KaonaSharedConfig.touchDaemonHeartbeat(micWarm: true, ipcAlive: true)
            syncLiveActivityState()
            return true
        }

        silentKeepAlivePlayer?.stop()
        silentKeepAlivePlayer = nil
        isSilentKeepAliveActive = false

        if let old = audioEngine {
            old.inputNode.removeTap(onBus: 0)
            old.stop()
            audioEngine = nil
        }

        do {
            try KaonaSharedConfig.configureHiFiPlayAndRecordSession(
                mode: .default,
                useBluetoothMicHFP: keyboardSettings.useBluetoothMicHFP
            )
        } catch {
            print("AVAudioSession setActive(.playAndRecord) failed: \(error)")
            isStandbyMicWarm = false
            KaonaSharedConfig.isStandbyMicWarmShared = false
            return false
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let bridge = self.tapBridge
        bridge.updateDSP(
            noiseGateEnabled: keyboardSettings.noiseGateEnabled,
            thresholdDb: Float(keyboardSettings.inputNoiseGateDb),
            whisperBoostEnabled: keyboardSettings.whisperBoostEnabled
        )

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            let snap = bridge.snapshot()
            guard let channelPtrs = buffer.floatChannelData else { return }
            let channelData = channelPtrs[0]
            let frameLength = Int(buffer.frameLength)
            if frameLength == 0 { return }
            let hwRate = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : 48000.0
            let nowTs = CACurrentMediaTime()

            // Refresh background heartbeat directly from CoreAudio tap every 4.5s so iOS RunLoop timer throttling never marks daemon stale!
            if bridge.shouldTouchBackgroundHeartbeat(nowTs: nowTs) {
                KaonaSharedConfig.sharedDefaults.set(Date().timeIntervalSince1970, forKey: "daemon_heartbeat_ts")
            }

            // Feed the zero-disk circular RAM Time-Machine ring buffer (1.83 MB max) whenever the mic engine is warm!
            let tmStep = max(1.0, hwRate / 16000.0)
            var tmChunk16k: [Int16] = []
            tmChunk16k.reserveCapacity(Int(Double(frameLength) / tmStep) + 2)
            var tmIdx: Double = 0.0
            while Int(tmIdx) < frameLength {
                let s = max(-1.0, min(1.0, channelData[Int(tmIdx)]))
                tmChunk16k.append(Int16(s * 32767.0))
                tmIdx += tmStep
            }
            if let publishedRingSec = bridge.appendTimeMachineSamples(tmChunk16k, nowTs: nowTs) {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if self.timeMachineBufferedSeconds != publishedRingSec {
                        self.timeMachineBufferedSeconds = publishedRingSec
                        KaonaSharedConfig.timeMachineBufferedSecShared = publishedRingSec
                    }
                }
            }

            guard snap.isCapturing || snap.meterInIdle else { return }

            var rawSumSq: Float = 0.0
            for i in 0..<frameLength {
                let s = channelData[i]
                rawSumSq += s * s
            }
            let rawRms = sqrt(rawSumSq / Float(frameLength))
            let rawDb = max(-60.0, min(0.0, 20.0 * log10(max(1e-4, Double(rawRms)))))
            let effectiveDb = snap.whisperBoostEnabled ? min(0.0, rawDb + 10.0) : rawDb
            let gateOpen = !snap.noiseGateEnabled || (effectiveDb >= Double(snap.thresholdDb))

            // Foreground standby calibration meter (live dB bar even before Dictate!)
            if !snap.isCapturing {
                if bridge.shouldEmitIdleMeter(nowTs: nowTs) {
                    Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        self.liveInputDb = effectiveDb
                        self.isGateOpen = gateOpen
                    }
                }
                return
            }

            // Soft-knee Noise Gate + Whisper Mode (+10 dB = 3.162x with tanh soft limiter)
            let gateGain: Float
            if !snap.noiseGateEnabled {
                gateGain = 1.0
            } else {
                let diffDb = Float(effectiveDb) - snap.thresholdDb
                if diffDb >= 0 {
                    gateGain = 1.0
                } else if diffDb > -5.0 {
                    let ratio = (diffDb + 5.0) / 5.0 // smooth 5 dB knee
                    gateGain = 0.03 + 0.97 * (ratio * ratio)
                } else {
                    gateGain = 0.03
                }
            }

            let channelCount = Int(buffer.format.channelCount)
            if snap.whisperBoostEnabled || gateGain < 0.999 {
                let boostFactor: Float = snap.whisperBoostEnabled ? 3.1622777 : 1.0
                for ch in 0..<max(1, channelCount) {
                    let ptr = channelPtrs[ch]
                    for i in 0..<frameLength {
                        var s = ptr[i] * boostFactor
                        if snap.whisperBoostEnabled {
                            s = tanhf(s)
                        }
                        ptr[i] = s * gateGain
                    }
                }
            }

            snap.request?.append(buffer)

            let chunkDurationSec = Double(frameLength) / hwRate

            var sumSq: Float = 0.0
            var peak: Float = 0.0
            for i in 0..<frameLength {
                let s = channelData[i]
                let absS = abs(s)
                sumSq += s * s
                if absS > peak { peak = absS }
            }
            let rms = sqrt(sumSq / Float(frameLength))

            let step = max(1.0, hwRate / 16000.0)
            var chunk16k: [Int16] = []
            chunk16k.reserveCapacity(Int(Double(frameLength) / step) + 2)
            var idx: Double = 0.0
            while Int(idx) < frameLength {
                let sample = max(-1.0, min(1.0, channelData[Int(idx)]))
                chunk16k.append(Int16(sample * 32767.0))
                idx += step
            }

            Task { @MainActor [weak self] in
                guard let self = self, self.state == "listening" else { return }
                self.recordedSamples16k.append(contentsOf: chunk16k)

                if (nowTs - self.lastSpectrumUIUpdateTime) >= 0.095 {
                    self.lastSpectrumUIUpdateTime = nowTs
                    self.liveInputDb = effectiveDb
                    self.isGateOpen = gateOpen
                    self.updateSpectrumFromRms(rms: Double(rms), peak: Double(peak))
                }

                if !self.speechDetectedDuringCurrentSession && gateOpen && rms >= 0.014 {
                    self.activeVoiceFramesInCurrentSession += 1
                    if self.activeVoiceFramesInCurrentSession >= 6 {
                        self.speechDetectedDuringCurrentSession = true
                        self.disarmInitialSilenceWatchdog()
                    }
                }

                // Continuity Hands-Free VAD Auto-Segmentation (respects Discord Noise Gate!)
                if self.keyboardSettings.continuityMicEnabled && self.keyboardSettings.continuityHandsFreeVAD && !self.isFlushingContinuitySegment {
                    if gateOpen && rms >= 0.010 {
                        self.vadSpeechActiveFrames += 1
                        self.vadTrailingSilenceSec = 0.0
                    } else if self.vadSpeechActiveFrames >= 10 {
                        self.vadTrailingSilenceSec += chunkDurationSec
                        if self.vadTrailingSilenceSec >= 0.85 && self.recordedSamples16k.count >= 8000 {
                            self.flushContinuityHandsFreeSegment()
                        }
                    }
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            if !self.isStandbyMicWarm {
                self.lastWarmAccountingDate = Date()
            }
            self.isStandbyMicWarm = true
            self.isSilentKeepAliveActive = false
            self.isDaemonRunning = true
            KaonaSharedConfig.touchDaemonHeartbeat(micWarm: true, ipcAlive: true)
            ensureHeartbeatTimerRunning()
            syncLiveActivityState(force: true)
            refreshEnergyAndPerfMetrics()
            return true
        } catch {
            print("AVAudioEngine start error: \(error)")
            inputNode.removeTap(onBus: 0)
            self.audioEngine = nil
            self.isStandbyMicWarm = false
            KaonaSharedConfig.isStandbyMicWarmShared = false
            return false
        }
    }

    private func armInitialSilenceWatchdog(seconds: TimeInterval = 12.0) {
        initialSilenceWatchdogTimer?.invalidate()
        speechDetectedDuringCurrentSession = false
        activeVoiceFramesInCurrentSession = 0
        initialSilenceWatchdogTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.state == "listening"
                    && !self.speechDetectedDuringCurrentSession
                    && self.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // Pause capture while keeping `.playAndRecord` warm so the next keyboard dictation remains 0-switch!
                    self.cancelRecording()
                }
            }
        }
    }

    private func disarmInitialSilenceWatchdog() {
        initialSilenceWatchdogTimer?.invalidate()
        initialSilenceWatchdogTimer = nil
    }

    public func cutMicrophoneStandby(allowSilentKeepAlive: Bool = false) {
        disarmInitialSilenceWatchdog()
        liveSpeechRolloverTimer?.invalidate()
        liveSpeechRolloverTimer = nil
        timeMachineWalkTimer?.invalidate()
        timeMachineWalkTimer = nil
        timeMachineWalkDeadline = nil
        timeMachineWalkRemainingSec = 0
        isTimeMachineWalkArmed = false
        refreshEnergyAndPerfMetrics()
        standbySleepTimer?.invalidate()
        standbySleepTimer = nil
        standbySleepDeadline = nil
        standbyRemainingSeconds = 0
        lastWarmAccountingDate = nil
        tapBridge.setCapturing(false, request: nil)
        speechRequest?.endAudio()
        speechRequest = nil
        speechTask?.cancel()
        speechTask = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        isStandbyMicWarm = false
        liveInputDb = -60.0
        isGateOpen = false
        state = "idle"
        KaonaSharedConfig.recordingState = "idle"
        syncLiveActivityState(force: true)

        if allowSilentKeepAlive {
            // Hardware mic is powered OFF (orange Dynamic Island dot OFF, stereo 48kHz Bluetooth A2DP intact!),
            // while `.playback` `[.mixWithOthers]` keeps localhost:28765 ready all day with 0 app switches!
            enterIdleBackgroundKeepAlive()
            KaonaSharedConfig.touchDaemonHeartbeat(micWarm: false, ipcAlive: isSilentKeepAliveActive)
            ensureHeartbeatTimerRunning()
        } else {
            silentKeepAlivePlayer?.stop()
            silentKeepAlivePlayer = nil
            isSilentKeepAliveActive = false
            KaonaSharedConfig.touchDaemonHeartbeat(micWarm: false, ipcAlive: false)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            if UIApplication.shared.applicationState == .background {
                heartbeatTimer?.invalidate()
                heartbeatTimer = nil
            }
        }
        refreshEnergyAndPerfMetrics()
    }

    private func enterIdleBackgroundKeepAlive() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
            try session.setActive(true)

            if silentKeepAlivePlayer == nil {
                // 1 LSB (-90.3 dBFS, inaudible below DAC noise floor) at 0.01 volume prevents
                // iOS 18+ mediaserverd from suspending zero-amplitude muted players in background!
                var inaudibleSamples = [Int16](repeating: 0, count: 8000)
                for i in stride(from: 0, to: inaudibleSamples.count, by: 64) {
                    inaudibleSamples[i] = (i % 128 == 0) ? 1 : -1
                }
                let silentData = Self.makeWavData(from: inaudibleSamples, sampleRate: 8000)
                let player = try AVAudioPlayer(data: silentData)
                player.numberOfLoops = -1
                player.volume = 0.01
                player.prepareToPlay()
                player.play()
                self.silentKeepAlivePlayer = player
            } else if silentKeepAlivePlayer?.isPlaying == false {
                silentKeepAlivePlayer?.play()
            }
            isSilentKeepAliveActive = true
            isDaemonRunning = true
        } catch {
            isSilentKeepAliveActive = false
            print("Failed to enter idle background keep-alive: \(error)")
        }
    }

    public func toggleRecording(asVoiceNote: Bool = false) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if state == "listening" {
            stopAndTranscribe()
        } else if state != "processing" {
            captureNextDictationAsNote = asVoiceNote
            _ = startRecording()
        }
    }

    @discardableResult
    public func startRecording(armSilenceWatchdog: Bool = false) -> Bool {
        stopSpeaking()
        if state == "listening" { return true }

        // If cold-woken via `KaonaBackgroundAudioDictationIntent` right after the user tapped `🪄` in the keyboard,
        // automatically promote the recording session into Direct Voice Edit mode!
        if activeVoiceEditRequest == nil && !isMemoryVoiceQuerySession,
           let armedVE = KaonaSharedConfig.consumePendingVoiceEdit() {
            activeVoiceEditRequest = armedVE
            isVoiceEditSession = true
        }

        // Strict no-network mode: without on-device recognition for this language, nothing could
        // transcribe the audio without sending it away. Say so instead of recording for nothing.
        if KaonaNetworkGate.isStrictMode,
           SFSpeechRecognizer(locale: Locale(identifier: activeSpeechLocaleId))?.supportsOnDeviceRecognition != true {
            statusMessage = KaonaL10n.tr("strict.no_dictation", uiLanguage)
            return false
        }

        guard ensureAudioEngineWarm() else {
            statusMessage = KaonaL10n.tr("err.mic_perm", uiLanguage)
            return false
        }

        // When starting dictation directly inside KaonaSpeechApp (foreground), clear any stale host keyboard style hint.
        if UIApplication.shared.applicationState == .active && !pendingColdStartAutoHopReturn {
            KaonaSharedConfig.activeHostStyleHint = "personal"
        }

        skipCleanupRequested = false
        vadSpeechActiveFrames = 0
        vadTrailingSilenceSec = 0.0
        speechDetectedDuringCurrentSession = false
        activeVoiceFramesInCurrentSession = 0
        if armSilenceWatchdog {
            armInitialSilenceWatchdog(seconds: 12.0)
        } else {
            disarmInitialSilenceWatchdog()
        }
        livePartialTranscript = ""
        liveSpeechAccumulatedPrefix = ""
        liveSegmentPeakRaw = ""
        pendingRecordedAudioFileName = nil
        KaonaSharedConfig.livePartialShared = ""
        statusMessage = ""
        recordedSamples16k.removeAll(keepingCapacity: true)
        probePcReachabilityInBackground()

        startLiveSpeechRecognizerTask(localeId: activeSpeechLocaleId, resetAccumulated: true)
        tapBridge.setCapturing(true, request: speechRequest)
        updateState("listening")
        syncLiveActivityState(force: true)
        return true
    }

    private static func wordTokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func wordCount(_ text: String) -> Int {
        wordTokens(text).count
    }

    private static func sharesLeadingWords(previous: String, current: String) -> Bool {
        let p = wordTokens(previous)
        let c = wordTokens(current)
        guard let p0 = p.first, let c0 = c.first else { return false }
        if p0 == c0 || p0.hasPrefix(c0) || c0.hasPrefix(p0) {
            return true
        }
        if p.count >= 2 && c.count >= 2 && p[1] == c[1] {
            return true
        }
        return false
    }

    /// Protects multi-word dictations from ever being overwritten by a 1–2 word ASR utterance reset or LLM glitch.
    private static func isDestructiveTruncation(verbatim: String, candidate: String) -> Bool {
        let vWords = wordCount(verbatim)
        let cWords = wordCount(candidate)
        guard vWords >= 5 else { return false }
        if cWords <= 2 { return true }
        if vWords >= 8 && Double(cWords) < Double(vWords) * 0.42 {
            return true
        }
        return false
    }

    private func startLiveSpeechRecognizerTask(localeId: String, resetAccumulated: Bool = false) {
        liveSpeechRolloverTimer?.invalidate()
        liveSpeechRolloverTimer = nil
        liveTaskGeneration &+= 1
        let taskGen = liveTaskGeneration
        if resetAccumulated {
            liveSpeechAccumulatedPrefix = ""
        }
        liveSegmentPeakRaw = ""
        speechRequest?.endAudio()
        speechTask?.cancel()
        speechRequest = nil
        speechTask = nil
        if let pendingCont = liveStreamFinalContinuation {
            liveStreamFinalContinuation = nil
            pendingCont.resume(returning: livePartialTranscript)
        }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

        guard let recognizer = recognizer, recognizer.isAvailable else {
            tapBridge.updateSpeechRequest(nil)
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        // Strict no-network mode: Apple's recognition stays on the iPhone, or doesn't run.
        guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: recognizer) else {
            tapBridge.updateSpeechRequest(nil)
            statusMessage = KaonaL10n.tr("strict.no_dictation", uiLanguage)
            return
        }
        req.shouldReportPartialResults = true
        req.contextualStrings = KaonaSharedConfig.speechContextualVocabulary
        if #available(iOS 16.0, *) {
            req.addsPunctuation = true
        }
        self.speechRequest = req
        tapBridge.updateSpeechRequest(req)

        self.speechTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let rawSeg = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)

            Task { @MainActor [weak self] in
                guard let self = self, self.liveTaskGeneration == taskGen else { return }

                var effectiveSeg = rawSeg
                if !rawSeg.isEmpty {
                    self.speechDetectedDuringCurrentSession = true
                    self.disarmInitialSilenceWatchdog()

                    if self.liveSegmentPeakRaw.count >= 12
                        && Self.wordCount(self.liveSegmentPeakRaw) >= 3
                        && rawSeg.count * 2 < self.liveSegmentPeakRaw.count {
                        if !Self.sharesLeadingWords(previous: self.liveSegmentPeakRaw, current: rawSeg) {
                            // Apple's SFSpeechRecognizer reset its utterance buffer after a pause (>1s) and started a new word:
                            // lock the entire previous sentence into `liveSpeechAccumulatedPrefix` so nothing is ever erased!
                            if self.liveSpeechAccumulatedPrefix.isEmpty {
                                self.liveSpeechAccumulatedPrefix = self.liveSegmentPeakRaw
                            } else {
                                self.liveSpeechAccumulatedPrefix = "\(self.liveSpeechAccumulatedPrefix) \(self.liveSegmentPeakRaw)"
                            }
                            self.liveSegmentPeakRaw = rawSeg
                            effectiveSeg = rawSeg
                        } else {
                            // Recognizer spuriously truncated the hypothesis to its opening word(s): keep the full peak segment!
                            effectiveSeg = self.liveSegmentPeakRaw
                        }
                    } else {
                        self.liveSegmentPeakRaw = rawSeg
                        effectiveSeg = rawSeg
                    }
                } else {
                    effectiveSeg = self.liveSegmentPeakRaw
                }

                let candidate: String
                if self.liveSpeechAccumulatedPrefix.isEmpty {
                    candidate = effectiveSeg
                } else if effectiveSeg.isEmpty {
                    candidate = self.liveSpeechAccumulatedPrefix
                } else {
                    candidate = "\(self.liveSpeechAccumulatedPrefix) \(effectiveSeg)"
                }

                if !candidate.isEmpty && !Self.isDestructiveTruncation(verbatim: self.livePartialTranscript, candidate: candidate) {
                    let now = Date()
                    let allowReplace = !(candidate.count + 2 < self.livePartialTranscript.count && !isFinal && now.timeIntervalSince(self.lastPartialUpdateTime) < 0.85)
                    if allowReplace && (isFinal || (candidate != self.livePartialTranscript && now.timeIntervalSince(self.lastPartialUpdateTime) >= 0.055)) {
                        self.lastPartialUpdateTime = now
                        self.livePartialTranscript = candidate
                        KaonaSharedConfig.livePartialShared = candidate
                        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinLivePartialUpdated)
                        self.syncLiveActivityState()
                    }
                }

                if isFinal || hasError {
                    if let cont = self.liveStreamFinalContinuation {
                        self.liveStreamFinalContinuation = nil
                        let safeFinal = Self.isDestructiveTruncation(verbatim: self.livePartialTranscript, candidate: candidate)
                            ? self.livePartialTranscript
                            : (!candidate.isEmpty ? candidate : self.livePartialTranscript)
                        cont.resume(returning: safeFinal)
                    } else if self.state == "listening" {
                        // Recognizer ended mid-dictation during a natural reading pause: lock accumulated text and seamlessly continue!
                        let snap = self.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !snap.isEmpty {
                            self.liveSpeechAccumulatedPrefix = snap
                        }
                        self.startLiveSpeechRecognizerTask(localeId: localeId, resetAccumulated: false)
                        self.tapBridge.setCapturing(true, request: self.speechRequest)
                    }
                }
            }
        }

        // Seamless 50s rollover so continuous real-time field dictation never hits Apple's 60s task ceiling!
        self.liveSpeechRolloverTimer = Timer.scheduledTimer(withTimeInterval: 50.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.state == "listening", self.liveTaskGeneration == taskGen else { return }
                let snapPrefix = self.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !snapPrefix.isEmpty {
                    self.liveSpeechAccumulatedPrefix = snapPrefix
                }
                self.startLiveSpeechRecognizerTask(localeId: localeId, resetAccumulated: false)
                self.tapBridge.setCapturing(true, request: self.speechRequest)
            }
        }
    }

    /// Gracefully flushes the live Apple Neural Engine stream (`endAudio()`) with a tight 160ms ceiling!
    /// Cuts post-dictation latency from ~4.0s down to ~110–170ms!
    private func finalizeLiveSpeechStreamFast(initialHint: String) async -> String {
        guard speechRequest != nil, speechTask != nil else {
            pauseCaptureKeepEngineWarm()
            return initialHint
        }
        speechRequest?.endAudio()

        let flushed = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            self.liveStreamFinalContinuation = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self = self, let cont = self.liveStreamFinalContinuation else { return }
                self.liveStreamFinalContinuation = nil
                cont.resume(returning: self.livePartialTranscript)
            }
        }
        pauseCaptureKeepEngineWarm()
        let cleaned = flushed.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count >= initialHint.count ? cleaned : initialHint
    }

    // MARK: - Continuity Wireless Mic Auto-Segmenter (Hands-Free iPhone -> PC/Mac)
    private func flushContinuityHandsFreeSegment() {
        guard !isFlushingContinuitySegment, state == "listening" else { return }
        isFlushingContinuitySegment = true
        let segmentSamples = KaonaSharedConfig.trimLeadingAndTrailingSilence(recordedSamples16k, sampleRate: 16000)
        let hint = livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        recordedSamples16k.removeAll(keepingCapacity: true)
        vadSpeechActiveFrames = 0
        vadTrailingSilenceSec = 0.0
        livePartialTranscript = ""
        KaonaSharedConfig.livePartialShared = ""
        startLiveSpeechRecognizerTask(localeId: uiLanguage.primarySpeechLocale)
        tapBridge.setCapturing(true, request: speechRequest)

        Task { @MainActor in
            defer { self.isFlushingContinuitySegment = false }
            let entryId = UUID().uuidString
            let wavData = Self.makeWavData(from: segmentSamples, sampleRate: 16000)
            if let remote = await self.callRemoteKaonaEngineFast(
                entryId: entryId,
                wavData: wavData,
                rawText: hint,
                beforeText: nil,
                afterText: nil,
                language: self.uiLanguage == .fr ? "fr+en" : self.uiLanguage.rawValue,
                appName: "iPhone Continuity Mic"
            ) {
                let rawVerbatim = KaonaSharedConfig.stripSubtitleHallucinations(remote.rawText.isEmpty ? hint : remote.rawText)
                let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(remote.text)
                let text = Self.isDestructiveTruncation(verbatim: rawVerbatim, candidate: cleaned)
                    ? KaonaSharedConfig.applyLocalKaonaRules(rawText: rawVerbatim)
                    : cleaned
                if !text.isEmpty {
                    let savedAudio = self.saveRollingDictationAudio(entryId: entryId, samples16k: segmentSamples)
                    self.lastTranscript = text
                    self.lastEngineUsed = remote.source
                    self.isPcConnected = true
                    self.sessionDictationCount += 1
                    let df = DateFormatter()
                    df.dateFormat = "HH:mm"
                    let entry = KaonaHistoryEntry(
                        id: entryId,
                        text: text,
                        rawText: rawVerbatim.isEmpty ? text : rawVerbatim,
                        audioFileName: savedAudio,
                        time: df.string(from: Date()),
                        ms: 180,
                        engine: remote.source,
                        device: "iPhone → PC",
                        syncedToPC: true,
                        syncedToCloud: false
                    )
                    self.history.insert(entry, at: 0)
                    KaonaSharedConfig.savedHistory = self.history
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self.syncLiveActivityState(force: true)
                }
            }
        }
    }

    private func updateSpectrumFromRms(rms: Double, peak: Double) {
        let level = (rms * 0.65) + (peak * 0.35)
        let norm = min(1.0, max(0.0, level * 9.0))
        if norm < 0.02 {
            var nextBars = bars
            for i in 0..<16 {
                nextBars[i] = max(0.09, bars[i] * 0.60)
            }
            bars = nextBars
        } else {
            let profile: [Double] = [0.55, 0.68, 0.80, 0.92, 1.02, 1.12, 1.20, 1.26, 1.26, 1.20, 1.12, 1.02, 0.92, 0.80, 0.68, 0.55]
            var nextBars = bars
            for i in 0..<16 {
                let target = min(1.0, max(0.12, pow(norm * profile[i], 0.55)))
                nextBars[i] = (bars[i] * 0.45) + (target * 0.55)
            }
            bars = nextBars
        }
        syncLiveActivityState()
    }

    private func pauseCaptureKeepEngineWarm() {
        disarmInitialSilenceWatchdog()
        liveSpeechRolloverTimer?.invalidate()
        liveSpeechRolloverTimer = nil
        tapBridge.setCapturing(false, request: nil)
        if let pendingCont = liveStreamFinalContinuation {
            liveStreamFinalContinuation = nil
            pendingCont.resume(returning: livePartialTranscript)
        }
        speechRequest?.endAudio()
        speechRequest = nil
        speechTask?.cancel()
        speechTask = nil
        resetStandbyAutoSleepTimer()
    }

    private func bumpCancelSequence() {
        cancelSequence += 1
        KaonaSharedConfig.sharedDefaults.set(cancelSequence, forKey: "kaona_cancel_seq")
    }

    public func cancelRecording() {
        let capturedSamples = recordedSamples16k
        captureNextDictationAsNote = false
        activeVoiceEditRequest = nil
        isVoiceEditSession = false
        isMemoryVoiceQuerySession = false
        KaonaSharedConfig.clearPendingVoiceEdit()
        skipCleanupRequested = true
        bumpCancelSequence()
        pauseCaptureKeepEngineWarm()
        bars = Array(repeating: 0.09, count: 16)
        KaonaSharedConfig.spectrumBars = bars
        KaonaSharedConfig.livePartialShared = ""
        livePartialTranscript = ""
        if capturedSamples.count > 9600 {
            let wavData = Self.makeWavData(from: capturedSamples, sampleRate: 16000)
            try? wavData.write(to: recoveryWavURL, options: .atomic)
            hasRecoverableAudio = true
            KaonaSharedConfig.hasRecoverableAudio = true
        }
        updateState("idle")
    }

    public func dismissRecoverable() {
        try? FileManager.default.removeItem(at: recoveryWavURL)
        hasRecoverableAudio = false
        KaonaSharedConfig.hasRecoverableAudio = false
        statusMessage = ""
    }

    // MARK: - Dictionary, Snippets, Styles & Voice Notes (Synced via Kaona ID)
    public func addDictionaryEntry(word: String, replacement: String) {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return }
        let target = r.isEmpty ? w : r
        if let idx = customDictionary.firstIndex(where: { $0.word.caseInsensitiveCompare(w) == .orderedSame }) {
            customDictionary[idx].word = w
            customDictionary[idx].replacement = target
        } else {
            customDictionary.insert(KaonaDictEntry(word: w, replacement: target), at: 0)
        }
        KaonaSharedConfig.customDictionary = customDictionary
        KaonaIdClient.shared.enqueueMutation(
            kind: "dictionary",
            naturalKey: w,
            dataDict: [
                "word": w,
                "replacement": target,
                "category": (w.contains(".") || target.contains(".")) ? "url" : "general",
                "source": "ios",
                "is_auto_learned": false,
                "is_active": 1
            ],
            deleted: false
        )
        Task { await pushPendingCloudIfConnected() }
    }

    public func removeDictionaryEntry(id: String) {
        if let item = customDictionary.first(where: { $0.id == id }) {
            KaonaIdClient.shared.enqueueMutation(kind: "dictionary", naturalKey: item.word, dataDict: nil, deleted: true)
        }
        customDictionary.removeAll { $0.id == id }
        KaonaSharedConfig.customDictionary = customDictionary
        Task { await pushPendingCloudIfConnected() }
    }

    public func addSnippetEntry(trigger: String, expansion: String) {
        let t = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && !e.isEmpty else { return }
        if let idx = customSnippets.firstIndex(where: { $0.trigger.caseInsensitiveCompare(t) == .orderedSame }) {
            customSnippets[idx].trigger = t
            customSnippets[idx].expansion = e
        } else {
            customSnippets.insert(KaonaSnippetEntry(trigger: t, expansion: e), at: 0)
        }
        KaonaSharedConfig.customSnippets = customSnippets
        KaonaIdClient.shared.enqueueMutation(
            kind: "snippet",
            naturalKey: t,
            dataDict: [
                "trigger_phrase": t,
                "expansion": e,
                "category": "general",
                "is_active": 1
            ],
            deleted: false
        )
        Task { await pushPendingCloudIfConnected() }
    }

    public func removeSnippetEntry(id: String) {
        if let item = customSnippets.first(where: { $0.id == id }) {
            KaonaIdClient.shared.enqueueMutation(kind: "snippet", naturalKey: item.trigger, dataDict: nil, deleted: true)
        }
        customSnippets.removeAll { $0.id == id }
        KaonaSharedConfig.customSnippets = customSnippets
        Task { await pushPendingCloudIfConnected() }
    }

    public func saveCustomStyleProfile(_ profile: KaonaSyncedStyleProfile, selectImmediately: Bool = true) {
        let cleanName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        var normalized = profile
        normalized.name = cleanName
        normalized.isBuiltin = false
        let cleanLang = normalized.normalizedLanguageCode ?? ""
        normalized.language = cleanLang

        if let idx = syncedStyles.firstIndex(where: { $0.id == normalized.id }) {
            syncedStyles[idx] = normalized
        } else {
            syncedStyles.append(normalized)
        }
        KaonaSharedConfig.syncedStyleProfiles = syncedStyles

        if selectImmediately {
            var nextSettings = keyboardSettings
            nextSettings.selectedCustomStyleId = normalized.id
            updateKeyboardSettings(nextSettings)
        }

        KaonaIdClient.shared.enqueueMutation(
            kind: "style",
            naturalKey: normalized.id,
            dataDict: [
                "id": normalized.id,
                "name": normalized.name,
                "description": normalized.description,
                "app_patterns": normalized.appPatterns,
                "tone_prompt": normalized.tonePrompt,
                "auto_format_lists": normalized.autoFormatLists ? 1 : 0,
                "preserve_technical_terms": normalized.preserveTechnicalTerms ? 1 : 0,
                "language": cleanLang.isEmpty ? "default" : cleanLang,
                "is_builtin": 0
            ],
            deleted: false
        )
        Task { await pushPendingCloudIfConnected() }
    }

    public func deleteCustomStyleProfile(id: String) {
        guard let target = syncedStyles.first(where: { $0.id == id }), !target.isBuiltin else { return }
        syncedStyles.removeAll { $0.id == id }
        KaonaSharedConfig.syncedStyleProfiles = syncedStyles
        if keyboardSettings.selectedCustomStyleId == id {
            var nextSettings = keyboardSettings
            nextSettings.selectedCustomStyleId = ""
            updateKeyboardSettings(nextSettings)
        }
        KaonaIdClient.shared.enqueueMutation(kind: "style", naturalKey: id, dataDict: nil, deleted: true)
        Task { await pushPendingCloudIfConnected() }
    }

    @discardableResult
    public func saveVoiceNote(content rawContent: String, customTitle: String? = nil) -> String {
        let content = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return "" }
        let autoTitle: String
        if let ct = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !ct.isEmpty {
            autoTitle = ct
        } else {
            let firstLine = content.components(separatedBy: .newlines).first ?? content
            autoTitle = String(firstLine.prefix(48))
        }
        let note = KaonaNoteEntry(title: autoTitle, content: content)
        notes.insert(note, at: 0)
        KaonaSharedConfig.savedNotes = notes
        KaonaMemoryEngine.shared.upsertEntry(
            KaonaMemoryEntry(
                id: "note_\(note.id)",
                kind: "note",
                title: note.title,
                content: note.content,
                device: "iPhone",
                appName: "Notes",
                windowTitle: note.title,
                createdAtISO: note.createdAt,
                timestampMs: note.timestampMs
            )
        )

        KaonaIdClient.shared.enqueueMutation(
            kind: "note",
            naturalKey: note.id,
            dataDict: [
                "id": note.id,
                "title": note.title,
                "content": note.content,
                "created_at": note.createdAt,
                "updated_at": note.updatedAt,
                "timestamp_ms": note.timestampMs
            ],
            deleted: false
        )
        Task { await pushPendingCloudIfConnected() }
        return note.id
    }

    /// Pulls any Voice Notes created by `KaonaSpeechShareExtension` (WhatsApp / Telegram / Instagram summaries) and queues them for Kaona ID sync.
    public func ingestExtensionAddedNotes() {
        let updatedNotes = KaonaSharedConfig.savedNotes
        if updatedNotes != notes {
            notes = updatedNotes
        }
        let addedIds = Set(KaonaSharedConfig.consumeExtensionAddedNoteIds())
        guard !addedIds.isEmpty else { return }
        for note in notes where addedIds.contains(note.id) {
            KaonaIdClient.shared.enqueueMutation(
                kind: "note",
                naturalKey: note.id,
                dataDict: [
                    "id": note.id,
                    "title": note.title,
                    "content": note.content,
                    "created_at": note.createdAt,
                    "updated_at": note.updatedAt,
                    "timestamp_ms": note.timestampMs
                ],
                deleted: false
            )
        }
        Task { await pushPendingCloudIfConnected() }
    }

    public func deleteVoiceNote(id: String) {
        if speakingItemId == id {
            stopSpeaking()
        }
        notes.removeAll { $0.id == id }
        KaonaSharedConfig.savedNotes = notes
        KaonaIdClient.shared.enqueueMutation(kind: "note", naturalKey: id, dataDict: nil, deleted: true)
        Task { await pushPendingCloudIfConnected() }
    }

    public func deleteHistoryEntry(id: String) {
        if speakingItemId == id || speakingItemId == "raw_audio_\(id)" {
            stopSpeaking()
        }
        if let target = history.first(where: { $0.id == id }) {
            if let fn = target.audioFileName, !fn.isEmpty {
                let wavURL = recentDictationsAudioDirURL.appendingPathComponent(fn)
                try? FileManager.default.removeItem(at: wavURL)
            }
            if lastTranscript == target.text {
                lastTranscript = ""
            }
        }
        history.removeAll { $0.id == id }
        KaonaSharedConfig.savedHistory = history
        KaonaMemoryEngine.shared.upsertBatch([], deletedIds: ["hist_\(id)"])
        KaonaIdClient.shared.enqueueMutation(kind: "history", naturalKey: id, dataDict: nil, deleted: true)
        Task { await pushPendingCloudIfConnected() }
    }

    // MARK: - v3.1 AI Structured Meeting / Voice Memo Digest & Natural Voice Readback (Pocket Interpreter)

    public func structureNoteAsMeetingDigest(noteId: String) async {
        guard structuringNoteId == nil,
              let idx = notes.firstIndex(where: { $0.id == noteId }) else { return }
        let rawContent = notes[idx].content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawContent.isEmpty else { return }

        structuringNoteId = noteId
        defer { structuringNoteId = nil }

        let instruction = uiLanguage == .fr
            ? """
            Transforme cette note vocale ou transcription de réunion en un compte-rendu structuré, clair et synthétique dans la MÊME langue que le texte, avec ces 4 sections exactes :
            📌 Résumé
            (2 à 3 phrases claires)

            🔑 Points clés
            (liste à puces avec « • »)

            ✅ Actions à suivre
            (prochaines étapes concrètes avec « • », ou « • Aucune action immédiate »)

            📝 Transcription nettoyée
            (texte intégral proprement ponctué)

            Retourne UNIQUEMENT le compte-rendu sans balises markdown superflues.
            """
            : """
            Transform this voice note or meeting transcript into a crisp, structured executive digest in the EXACT SAME language as the text, using these 4 sections:
            📌 Summary
            (2–3 concise sentences)

            🔑 Key Points
            (bullet list starting with "• ")

            ✅ Action Items
            (concrete next steps with "• ", or "• None")

            📝 Clean Transcript
            (cleanly punctuated text)

            Output ONLY the structured digest without code fences.
            """

        var structured: String? = nil
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if !groqKey.isEmpty {
            structured = await callGroqChatRewrite(apiKey: groqKey, text: rawContent, instruction: instruction)
        }
        if structured == nil && !geminiKey.isEmpty {
            structured = await callGeminiTextRewrite(apiKey: geminiKey, text: rawContent, instruction: instruction)
        }
        if structured == nil {
            structured = await callAppleFoundationModel(text: String(rawContent.prefix(4000)), instruction: instruction)
        }

        if structured == nil {
            let cleaned = KaonaSharedConfig.applyLocalKaonaRules(rawText: rawContent)
            let sentences = cleaned
                .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let summaryLine = sentences.prefix(2).joined(separator: ". ") + (sentences.isEmpty ? "" : ".")
            let bullets = sentences.map { "• \($0)" }.joined(separator: "\n")
            if uiLanguage == .fr {
                structured = "📌 Résumé\n\(summaryLine)\n\n🔑 Points clés\n\(bullets)\n\n📝 Transcription nettoyée\n\(cleaned)"
            } else {
                structured = "📌 Summary\n\(summaryLine)\n\n🔑 Key Points\n\(bullets)\n\n📝 Clean Transcript\n\(cleaned)"
            }
        }

        guard let finalDigest = structured?.trimmingCharacters(in: .whitespacesAndNewlines),
              !finalDigest.isEmpty,
              let currentIdx = notes.firstIndex(where: { $0.id == noteId }) else { return }

        let nowIso = ISO8601DateFormatter().string(from: Date())
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        notes[currentIdx].content = finalDigest
        notes[currentIdx].updatedAt = nowIso
        notes[currentIdx].timestampMs = nowMs
        KaonaSharedConfig.savedNotes = notes

        let updatedNote = notes[currentIdx]
        KaonaIdClient.shared.enqueueMutation(
            kind: "note",
            naturalKey: updatedNote.id,
            dataDict: [
                "id": updatedNote.id,
                "title": updatedNote.title,
                "content": updatedNote.content,
                "created_at": updatedNote.createdAt,
                "updated_at": updatedNote.updatedAt,
                "timestamp_ms": updatedNote.timestampMs
            ],
            deleted: false
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        await pushPendingCloudIfConnected()
    }

    private var recentDictationsAudioDirURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("RecentDictations", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func saveRollingDictationAudio(entryId: String, samples16k: [Int16]) -> String? {
        let trimmed = KaonaSharedConfig.trimLeadingAndTrailingSilence(samples16k, sampleRate: 16000)
        guard trimmed.count >= 2_400 else { return nil }
        let fileName = "dict_\(entryId).wav"
        let fileURL = recentDictationsAudioDirURL.appendingPathComponent(fileName)
        let wavData = Self.makeWavData(from: trimmed, sampleRate: 16000)
        do {
            try wavData.write(to: fileURL, options: .atomic)
            // Keep only the 15 most recent dictation WAV backups (~1–3 MB total)
            if let urls = try? FileManager.default.contentsOfDirectory(
                at: recentDictationsAudioDirURL,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ), urls.count > 15 {
                let sorted = urls.sorted { u1, u2 in
                    let d1 = (try? u1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let d2 = (try? u2.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return d1 > d2
                }
                for staleURL in sorted.dropFirst(15) {
                    try? FileManager.default.removeItem(at: staleURL)
                }
            }
            return fileName
        } catch {
            return nil
        }
    }

    public func hasLocalDictationAudio(for item: KaonaHistoryEntry) -> Bool {
        guard let fn = item.audioFileName, !fn.isEmpty else { return false }
        let url = recentDictationsAudioDirURL.appendingPathComponent(fn)
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func togglePlayOriginalAudio(for item: KaonaHistoryEntry) {
        let playId = "raw_audio_\(item.id)"
        if speakingItemId == playId {
            stopSpeaking()
            return
        }
        guard let fn = item.audioFileName, !fn.isEmpty else {
            toggleSpeak(text: item.rawText ?? item.text, itemId: item.id)
            return
        }
        let fileURL = recentDictationsAudioDirURL.appendingPathComponent(fn)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            toggleSpeak(text: item.rawText ?? item.text, itemId: item.id)
            return
        }

        stopSpeaking()
        if !isStandbyMicWarm {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? session.setActive(true)
        }
        do {
            let player = try AVAudioPlayer(contentsOf: fileURL)
            player.delegate = speechSynthDelegate
            player.prepareToPlay()
            audioReplayPlayer = player
            speakingItemId = playId
            player.play()
        } catch {
            toggleSpeak(text: item.rawText ?? item.text, itemId: item.id)
        }
    }

    public func toggleSpeak(text: String, itemId: String) {
        if speakingItemId == itemId && speechSynthesizer.isSpeaking {
            stopSpeaking()
            return
        }
        stopSpeaking()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        if !isStandbyMicWarm {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? session.setActive(true)
        }

        let bcp47 = Self.detectBestSpeechLocale(for: clean, fallback: uiLanguage.primarySpeechLocale)
        let langPrefix = String(bcp47.prefix(2)).lowercased()
        let bestVoice = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(langPrefix) }
            .max(by: { $0.quality.rawValue < $1.quality.rawValue })
            ?? AVSpeechSynthesisVoice(language: bcp47)

        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = bestVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        utterance.pitchMultiplier = 1.0
        speakingItemId = itemId
        speechSynthesizer.speak(utterance)
    }

    public func stopSpeaking() {
        if let player = audioReplayPlayer {
            if player.isPlaying {
                player.stop()
            }
            audioReplayPlayer = nil
        }
        if speechSynthesizer.isSpeaking || speechSynthesizer.isPaused {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        speakingItemId = nil
    }

    fileprivate func didFinishSpeechSynthesis() {
        audioReplayPlayer = nil
        speakingItemId = nil
        if state == "idle" && !isStandbyMicWarm {
            enterIdleBackgroundKeepAlive()
        }
    }

    private static func detectBestSpeechLocale(for text: String, fallback: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dom = recognizer.dominantLanguage else { return fallback }
        switch dom {
        case .french: return "fr-FR"
        case .english: return "en-US"
        case .spanish: return "es-ES"
        case .german: return "de-DE"
        case .italian: return "it-IT"
        case .portuguese: return "pt-PT"
        case .dutch: return "nl-NL"
        case .polish: return "pl-PL"
        case .turkish: return "tr-TR"
        case .russian: return "ru-RU"
        case .arabic: return "ar-SA"
        case .swedish: return "sv-SE"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .simplifiedChinese, .traditionalChinese: return "zh-CN"
        default: return fallback
        }
    }

    public func clearHistory() {
        stopSpeaking()
        for item in history {
            KaonaIdClient.shared.enqueueMutation(kind: "history", naturalKey: item.id, dataDict: nil, deleted: true)
        }
        if let urls = try? FileManager.default.contentsOfDirectory(at: recentDictationsAudioDirURL, includingPropertiesForKeys: nil) {
            for u in urls {
                try? FileManager.default.removeItem(at: u)
            }
        }
        history.removeAll()
        KaonaSharedConfig.savedHistory = []
        Task { await pushPendingCloudIfConnected() }
    }

    // MARK: - Kaona ID Cloud Auth & Bidirectional Sync
    public func sendKaonaIdCode(email: String) async -> String? {
        do {
            try await KaonaIdClient.shared.sendMagicCode(to: email)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func verifyKaonaIdCode(email: String, code: String) async -> String? {
        do {
            let st = try await KaonaIdClient.shared.verifyMagicCode(email: email, code: code)
            self.kaonaIdStatus = st
            await syncAll()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func logoutKaonaId() async {
        await KaonaIdClient.shared.logout()
        self.kaonaIdStatus = KaonaIdClient.shared.currentStatus
    }

    public enum KaonaIdDeletionResult {
        /// kaona-api a confirmé la suppression.
        case deleted
        /// kaona-api a refusé la session (401) : déconnecté ici, suppression non confirmée.
        case sessionEnded
        /// Rien n'a changé ; le texte est l'erreur à afficher.
        case failed(String)
    }

    /// Supprime le compte Kaona ID sur kaona-api, puis le déconnecte ici.
    public func deleteKaonaIdAccount() async -> KaonaIdDeletionResult {
        defer { self.kaonaIdStatus = KaonaIdClient.shared.currentStatus }
        do {
            switch try await KaonaIdClient.shared.deleteAccount() {
            case .deleted: return .deleted
            case .sessionEnded: return .sessionEnded
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func pushPendingCloudIfConnected() async {
        guard KaonaIdClient.shared.currentStatus.connected else { return }
        await syncAll()
    }

    public func syncAll() async {
        if isSyncingHistory {
            pendingFollowUpCloudSync = true
            return
        }
        isSyncingHistory = true
        defer {
            isSyncingHistory = false
            if pendingFollowUpCloudSync {
                pendingFollowUpCloudSync = false
                Task { @MainActor [weak self] in
                    await self?.syncAll()
                }
            }
        }

        ingestExtensionAddedNotes()

        if KaonaIdClient.shared.currentStatus.connected {
            await syncWithKaonaId()
        } else {
            kaonaIdStatus = KaonaIdClient.shared.currentStatus
        }

        if KaonaSharedConfig.useHomePcWhenAvailable && isPcConnected {
            await syncOfflineEntriesWithPC()
        }
    }

    public func syncWithKaonaId() async {
        // Hydrate cross-process mutations written to Shared Keychain by `KaonaSpeechKeyboard` / `ShareExtension`
        // BEFORE syncing so stale in-memory arrays never clobber newly learned `+ Dico` entries, styles, or notes!
        let sharedDict = KaonaSharedConfig.customDictionary
        for entry in sharedDict {
            if !customDictionary.contains(where: { $0.word.caseInsensitiveCompare(entry.word) == .orderedSame }) {
                customDictionary.insert(entry, at: 0)
            }
        }
        let sharedSnips = KaonaSharedConfig.customSnippets
        for snip in sharedSnips {
            if !customSnippets.contains(where: { $0.trigger.caseInsensitiveCompare(snip.trigger) == .orderedSame }) {
                customSnippets.insert(snip, at: 0)
            }
        }
        let sharedStyles = KaonaSharedConfig.syncedStyleProfiles
        for st in sharedStyles {
            if !syncedStyles.contains(where: { $0.id == st.id }) {
                syncedStyles.append(st)
            }
        }

        let snapshotDict = customDictionary
        let snapshotSnips = customSnippets
        let snapshotStyles = syncedStyles
        let snapshotHist = history
        let snapshotNotes = notes

        do {
            let outcome = try await KaonaIdClient.shared.syncNow(
                currentDictionary: snapshotDict,
                currentSnippets: snapshotSnips,
                currentStyles: snapshotStyles,
                currentHistory: snapshotHist,
                currentNotes: snapshotNotes
            )
            // Preserve any new dictation / note created locally while network I/O was in flight
            var mergedHist = outcome.history
            for liveH in history where !snapshotHist.contains(where: { $0.id == liveH.id }) {
                if !mergedHist.contains(where: { $0.id == liveH.id }) {
                    mergedHist.insert(liveH, at: 0)
                }
            }
            var mergedNotes = outcome.notes
            for liveN in notes where !snapshotNotes.contains(where: { $0.id == liveN.id }) {
                if !mergedNotes.contains(where: { $0.id == liveN.id }) {
                    mergedNotes.insert(liveN, at: 0)
                }
            }

            if outcome.dictionary != customDictionary {
                customDictionary = outcome.dictionary
                KaonaSharedConfig.customDictionary = outcome.dictionary
            }
            if outcome.snippets != customSnippets {
                customSnippets = outcome.snippets
                KaonaSharedConfig.customSnippets = outcome.snippets
            }
            if outcome.styles != syncedStyles {
                syncedStyles = outcome.styles
                KaonaSharedConfig.syncedStyleProfiles = outcome.styles
            }
            if mergedHist != history {
                history = mergedHist
                KaonaSharedConfig.savedHistory = mergedHist
            }
            if mergedNotes != notes {
                notes = mergedNotes
                KaonaSharedConfig.savedNotes = mergedNotes
            }
            kaonaIdStatus = KaonaIdClient.shared.currentStatus
        } catch {
            var st = KaonaIdClient.shared.currentStatus
            st.lastError = error.localizedDescription
            kaonaIdStatus = st
        }
    }

    private func syncOfflineEntriesWithPC() async {
        // When Kaona ID is connected, history already syncs bidirectionally via `/v1/me/speech`
        // without hitting `/api/mobile/transcribe` (preventing duplicate PC LLM rewrites).
        if KaonaIdClient.shared.currentStatus.connected {
            return
        }
        let base = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let syncURL = URL(string: "\(base)/api/mobile/history-sync") else {
            return
        }
        var localItems = self.history
        var anySuccess = false
        var modified = false

        for idx in localItems.indices where localItems[idx].device.hasPrefix("iPhone") && !localItems[idx].syncedToPC {
            var req = URLRequest(url: syncURL)
            req.httpMethod = "POST"
            req.timeoutInterval = 1.8
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let item = localItems[idx]
            let payload: [String: Any] = [
                "entry_id": item.id,
                "created_at": item.createdAtISO,
                "timestamp_ms": item.timestampMs,
                "raw_text": item.rawText ?? item.text,
                "polished_override": item.text,
                "skip_llm_polish": true,
                "llm_provider": item.engine,
                "app_name": "Kaona Speech iOS",
                "language": uiLanguage == .fr ? "fr+en" : uiLanguage.rawValue
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/history-sync")
            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce) {
                localItems[idx].syncedToPC = true
                modified = true
                anySuccess = true
            } else {
                break
            }
        }
        if modified {
            self.history = localItems
            KaonaSharedConfig.savedHistory = localItems
        }
        if anySuccess {
            isPcConnected = true
        }
    }

    // MARK: - Ultra-Fast Stop & Quad-Engine Transcription Pipeline (~120–280 ms!)
    public func retryLastRecording() {
        guard state != "listening" && state != "processing" else { return }
        guard FileManager.default.fileExists(atPath: recoveryWavURL.path) else {
            dismissRecoverable()
            return
        }
        skipCleanupRequested = false
        transcribeSavedFile(at: recoveryWavURL, liveHint: "")
    }

    public func stopAndTranscribe() {
        guard state == "listening" else { return }
        let rawSamples = recordedSamples16k
        let initialHint = livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        // Stop feeding new mic frames immediately while keeping `speechTask` alive for 160ms final flush!
        tapBridge.setCapturing(false, request: nil)
        bars = Array(repeating: 0.09, count: 16)
        KaonaSharedConfig.spectrumBars = bars

        if rawSamples.count < 3600 && initialHint.isEmpty {
            bumpCancelSequence()
            pauseCaptureKeepEngineWarm()
            captureNextDictationAsNote = false
            activeVoiceEditRequest = nil
            isVoiceEditSession = false
            isMemoryVoiceQuerySession = false
            updateState("idle")
            return
        }

        updateState("processing")
        let url = tempWavURL
        let effectiveStyle = KaonaSharedConfig.resolvedEffectiveStyleProfile()
        // ALWAYS finalize standard live-field dictations directly from the live ANE stream in ~0.1s with ZERO automatic LLM reformulation!
        // Users can still trigger AI rewrites on demand anytime via `🔄 Reformuler`, `✨`, or `🪄` in the keyboard.
        let useInstantLiveFieldFastPath = keyboardSettings.liveFieldStreamingDictation
            && !isVoiceEditSession
            && !isMemoryVoiceQuerySession
            && !captureNextDictationAsNote
            && !keyboardSettings.continuityMicEnabled

        Task { @MainActor in
            let t0 = Date()
            let flushedHint = await self.finalizeLiveSpeechStreamFast(initialHint: initialHint)
            guard !self.skipCleanupRequested else { return }

            let entryId = UUID().uuidString
            let savedRollingAudio = self.saveRollingDictationAudio(entryId: entryId, samples16k: rawSamples)
            self.pendingRecordedAudioFileName = savedRollingAudio

            // FAST PATH (~110ms): In Real-Time Field Dictation mode, finalize strictly verbatim from the live ANE stream
            // (deterministic punctuation + custom dictionary only — NEVER sent to a cloud/PC LLM that replaces the text seconds later!).
            if useInstantLiveFieldFastPath && !flushedHint.isEmpty {
                let finalDirect: String
                if effectiveStyle == .raw {
                    finalDirect = KaonaSharedConfig.stripSubtitleHallucinations(flushedHint)
                } else {
                    finalDirect = KaonaSharedConfig.applyLocalKaonaRules(
                        rawText: flushedHint,
                        beforeText: KaonaSharedConfig.cursorBeforeText,
                        afterText: KaonaSharedConfig.cursorAfterText
                    )
                }
                if !finalDirect.isEmpty {
                    let elapsedMs = max(18, Int(Date().timeIntervalSince(t0) * 1000.0))
                    KaonaSharedConfig.livePartialShared = ""
                    self.livePartialTranscript = ""
                    self.pendingRecordedAudioFileName = nil
                    self.deliverFinalDictationResult(
                        entryId: entryId,
                        finalOut: finalDirect,
                        rawVerbatim: flushedHint,
                        audioFileName: savedRollingAudio,
                        elapsedMs: elapsedMs,
                        usedSource: effectiveStyle == .raw ? "⚡ Direct Live ANE (Brut)" : "⚡ Direct Live ANE",
                        syncedWithPC: false,
                        saveAsNote: false,
                        deviceLabel: "iPhone"
                    )
                    return
                }
            }

            let trimmedSamples = KaonaSharedConfig.trimLeadingAndTrailingSilence(rawSamples, sampleRate: 16000)
            if self.captureNextDictationAsNote {
                self.pendingStreetNoteRawSamples = trimmedSamples
            } else {
                self.pendingStreetNoteRawSamples = nil
            }
            let wavData = Self.makeWavData(from: trimmedSamples, sampleRate: 16000)
            try? wavData.write(to: url, options: .atomic)
            self.transcribeSavedFile(at: url, liveHint: flushedHint, prebuiltWavData: wavData, entryId: entryId, audioFileName: savedRollingAudio)
        }
    }

    private func transcribeSavedFile(
        at wavURL: URL,
        liveHint: String,
        prebuiltWavData: Data? = nil,
        entryId: String = UUID().uuidString,
        audioFileName: String? = nil
    ) {
        if state != "processing" {
            updateState("processing")
        }
        let beforeCtx = KaonaSharedConfig.cursorBeforeText
        let afterCtx = KaonaSharedConfig.cursorAfterText
        let saveAsNote = captureNextDictationAsNote
        let isContinuity = keyboardSettings.continuityMicEnabled
        let skipHeavyCellular = isOnCellularOnly && keyboardSettings.ecoMobileDataAutoFlushEnabled
        let resolvedAudioFile = audioFileName ?? pendingRecordedAudioFileName
        pendingRecordedAudioFileName = nil
        captureNextDictationAsNote = false

        Task {
            let t0 = Date()
            var rawCandidate = liveHint
            var bestVerbatim = liveHint
            var finalOut = ""
            var usedSource = "Apple Neural Engine"
            var syncedWithPC = false

            let wavData = prebuiltWavData ?? (try? Data(contentsOf: wavURL))
            let activeCustomStyle = KaonaSharedConfig.resolvedActiveCustomStyle()
            let forcedStyleLang = activeCustomStyle?.normalizedLanguageCode
            let effectiveEngineLang = forcedStyleLang ?? (uiLanguage == .fr ? "fr+en" : uiLanguage.rawValue)

            // 1. Priority 1: Continuity Wireless Mic OR Home PC RTX Engine (STRICTLY verbatim `skip_llm_polish: true` for iPhone dictations!)
            let shouldUsePC = !skipHeavyCellular && (isContinuity || (KaonaSharedConfig.useHomePcWhenAvailable && self.isPcConnected))
            if shouldUsePC, let wavData = wavData, wavData.count > 2048 {
                if let remote = await callRemoteKaonaEngineFast(
                    entryId: entryId,
                    wavData: wavData,
                    rawText: rawCandidate,
                    beforeText: beforeCtx,
                    afterText: afterCtx,
                    language: effectiveEngineLang,
                    appName: isContinuity ? "iPhone Continuity Mic" : "Kaona Speech iOS",
                    skipLlmPolish: !isContinuity
                ) {
                    let cleanedRemoteRaw = KaonaSharedConfig.stripSubtitleHallucinations(remote.rawText)
                    if Self.wordCount(cleanedRemoteRaw) >= Self.wordCount(bestVerbatim) && !cleanedRemoteRaw.isEmpty {
                        bestVerbatim = cleanedRemoteRaw
                    }
                    let cleanedRemote = KaonaSharedConfig.stripSubtitleHallucinations(remote.text)
                    // For normal iPhone dictations, ALWAYS prefer verbatim Whisper transcription (`raw_text`) with local Kaona rules
                    // so the PC's LLM polish NEVER replaces the user's dictated message with a reformulated reply!
                    if !isContinuity && !cleanedRemoteRaw.isEmpty {
                        finalOut = KaonaSharedConfig.applyLocalKaonaRules(
                            rawText: cleanedRemoteRaw,
                            beforeText: beforeCtx,
                            afterText: afterCtx
                        )
                        usedSource = "\(remote.source) (Verbatim)"
                        syncedWithPC = true
                        self.isPcConnected = true
                    } else if !cleanedRemote.isEmpty {
                        if Self.isDestructiveTruncation(verbatim: bestVerbatim, candidate: cleanedRemote) {
                            finalOut = KaonaSharedConfig.applyLocalKaonaRules(
                                rawText: bestVerbatim,
                                beforeText: beforeCtx,
                                afterText: afterCtx
                            )
                            usedSource = "\(remote.source) (Verbatim)"
                        } else {
                            finalOut = cleanedRemote
                            usedSource = remote.source
                        }
                        syncedWithPC = true
                        self.isPcConnected = true
                    }
                } else {
                    self.isPcConnected = false
                }
            }

            guard !self.skipCleanupRequested else { return }

            // 2. Priority 2: Custom Downloaded A18 Pro Local Model (WhisperKit CoreML / Moonshine) if selected
            if finalOut.isEmpty, KaonaLocalModelManager.shared.activeModelId != KaonaLocalModelManager.builtInModelId {
                if let customRes = await KaonaLocalModelManager.shared.transcribeIfCustomModelReady(wavURL: wavURL, language: uiLanguage),
                   !customRes.text.isEmpty {
                    let safeRaw = Self.isDestructiveTruncation(verbatim: bestVerbatim, candidate: customRes.text) ? bestVerbatim : customRes.text
                    if Self.wordCount(safeRaw) >= Self.wordCount(bestVerbatim) {
                        bestVerbatim = safeRaw
                    }
                    finalOut = KaonaSharedConfig.applyLocalKaonaRules(
                        rawText: safeRaw,
                        beforeText: beforeCtx,
                        afterText: afterCtx
                    )
                    if !finalOut.isEmpty {
                        usedSource = customRes.modelLabel
                    }
                }
            }

            // 3. Priority 3: Ultra-Fast Groq Whisper Large v3 Turbo (~190–260ms pure verbatim ASR; skipped on 4G/5G Éco-Data!)
            let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if finalOut.isEmpty, !skipHeavyCellular, !groqKey.isEmpty, let wavData = wavData, wavData.count > 2048 {
                if let groqRaw = await callDirectGroqWhisperTurbo(apiKey: groqKey, wavData: wavData) {
                    let safeRaw = Self.isDestructiveTruncation(verbatim: bestVerbatim, candidate: groqRaw) ? bestVerbatim : groqRaw
                    if Self.wordCount(safeRaw) >= Self.wordCount(bestVerbatim) {
                        bestVerbatim = safeRaw
                    }
                    finalOut = KaonaSharedConfig.applyLocalKaonaRules(
                        rawText: safeRaw,
                        beforeText: beforeCtx,
                        afterText: afterCtx
                    )
                    if !finalOut.isEmpty {
                        usedSource = "Groq Whisper v3 Turbo"
                    }
                }
            }

            guard !self.skipCleanupRequested else { return }

            // 4. Priority 4: Instant On-Device Apple Neural Engine (Pure verbatim ASR — prioritized BEFORE any multimodal LLM!)
            if finalOut.isEmpty {
                if rawCandidate.isEmpty {
                    if let localFileText = await transcribeOnDeviceMultilingualSpeechFile(url: wavURL, liveHint: ""),
                       !localFileText.isEmpty {
                        rawCandidate = localFileText
                        if Self.wordCount(localFileText) >= Self.wordCount(bestVerbatim) {
                            bestVerbatim = localFileText
                        }
                    }
                }
                if !rawCandidate.isEmpty {
                    finalOut = KaonaSharedConfig.applyLocalKaonaRules(
                        rawText: rawCandidate,
                        beforeText: beforeCtx,
                        afterText: afterCtx
                    )
                    usedSource = "A18 Pro Neural Engine"
                }
            }

            guard !self.skipCleanupRequested else { return }

            // 5. Priority 5: Last-resort Gemini Flash Multimodal ONLY if all pure ASR engines returned completely empty
            let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if finalOut.isEmpty, !skipHeavyCellular, !geminiKey.isEmpty, let wavData = wavData {
                if let geminiPolished = await callDirectGeminiCloud(
                    apiKey: geminiKey,
                    wavData: wavData,
                    rawHint: rawCandidate,
                    beforeText: beforeCtx
                ) {
                    let safeGemini = Self.isDestructiveTruncation(verbatim: bestVerbatim, candidate: geminiPolished)
                        ? bestVerbatim
                        : geminiPolished
                    finalOut = KaonaSharedConfig.applyLocalKaonaRules(
                        rawText: safeGemini,
                        beforeText: beforeCtx,
                        afterText: afterCtx
                    )
                    if !finalOut.isEmpty {
                        usedSource = "Gemini Flash"
                    }
                }
            }

            guard !self.skipCleanupRequested else { return }

            let pendingVoiceEdit = self.activeVoiceEditRequest
            let wasMemoryQuery = self.isMemoryVoiceQuerySession
            self.activeVoiceEditRequest = nil
            self.isVoiceEditSession = false
            self.isMemoryVoiceQuerySession = false

            // Normal dictations NEVER run automatic post-hoc LLM reformulations!
            // Respect `.raw` (Brut) verbatim mode only; all AI rewrites are triggered strictly on-demand by the user (`🔄 Reformuler`, `✨`, `🪄`).
            let effectiveStyle = KaonaSharedConfig.resolvedEffectiveStyleProfile()
            if pendingVoiceEdit == nil && !wasMemoryQuery && !saveAsNote && effectiveStyle == .raw && !bestVerbatim.isEmpty {
                let leadSpaces = String(finalOut.prefix(while: { $0 == " " }))
                let trailSpaces = finalOut.count > leadSpaces.count
                    ? String(finalOut.reversed().prefix(while: { $0 == " " }))
                    : ""
                let cleanVerbatim = KaonaSharedConfig.stripSubtitleHallucinations(bestVerbatim)
                if !cleanVerbatim.isEmpty {
                    finalOut = "\(leadSpaces)\(cleanVerbatim)\(trailSpaces)"
                    usedSource = "\(usedSource) (Brut)"
                }
            }

            let elapsedMs = max(18, Int(Date().timeIntervalSince(t0) * 1000.0))
            KaonaSharedConfig.livePartialShared = ""
            self.livePartialTranscript = ""

            if !finalOut.isEmpty {
                if wasMemoryQuery {
                    let cleanQ = finalOut.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.dismissRecoverable()
                    self.statusMessage = ""
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.updateState("idle")
                    self.onMemoryVoiceQuestionCaptured?(cleanQ)
                    return
                }

                if let editReq = pendingVoiceEdit {
                    let spokenInstruction = finalOut.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let edited = await self.performSpokenVoiceEdit(instruction: spokenInstruction, request: editReq) {
                        let totalMs = max(elapsedMs, Int(Date().timeIntervalSince(t0) * 1000.0))
                        self.dismissRecoverable()
                        self.lastTranscript = edited
                        self.lastLatencyMs = totalMs
                        self.lastEngineUsed = "🪄 Édition vocale"
                        self.statusMessage = ""
                        UIPasteboard.general.string = edited
                        let badge = self.uiLanguage == .fr ? "🪄 Édité à la voix" : "🪄 Voice Edited"
                        KaonaSharedConfig.pendingInjection = KaonaPendingInjection(
                            text: edited,
                            isReplaceField: true,
                            badgeLabel: badge
                        )
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        self.updateState("injected")
                        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTextReady)
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 380_000_000)
                            if self.state == "injected" {
                                self.updateState("idle")
                            }
                        }
                    } else {
                        let failMsg = self.uiLanguage == .fr
                            ? "Édition vocale indisponible (brouillon conservé intact)"
                            : "Voice edit unavailable (draft kept intact)"
                        KaonaSharedConfig.postAgentToastForKeyboard(failMsg)
                        self.statusMessage = failMsg
                        self.updateState("idle")
                    }
                    return
                }

                deliverFinalDictationResult(
                    entryId: entryId,
                    finalOut: finalOut,
                    rawVerbatim: bestVerbatim.isEmpty ? finalOut : bestVerbatim,
                    audioFileName: resolvedAudioFile,
                    elapsedMs: elapsedMs,
                    usedSource: usedSource,
                    syncedWithPC: syncedWithPC,
                    saveAsNote: saveAsNote,
                    deviceLabel: (isContinuity && syncedWithPC) ? "iPhone → PC" : "iPhone"
                )
            } else if !bestVerbatim.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let fallbackText = KaonaSharedConfig.applyLocalKaonaRules(
                    rawText: bestVerbatim,
                    beforeText: beforeCtx,
                    afterText: afterCtx
                )
                let resolvedFallback = fallbackText.isEmpty ? bestVerbatim : fallbackText
                deliverFinalDictationResult(
                    entryId: entryId,
                    finalOut: resolvedFallback,
                    rawVerbatim: bestVerbatim,
                    audioFileName: resolvedAudioFile,
                    elapsedMs: elapsedMs,
                    usedSource: "⚡ Direct Live ANE",
                    syncedWithPC: false,
                    saveAsNote: saveAsNote,
                    deviceLabel: "iPhone"
                )
            } else {
                if let attr = try? FileManager.default.attributesOfItem(atPath: wavURL.path),
                   let size = attr[.size] as? Int, size > 24000 {
                    try? FileManager.default.removeItem(at: recoveryWavURL)
                    try? FileManager.default.copyItem(at: wavURL, to: recoveryWavURL)
                    hasRecoverableAudio = true
                    KaonaSharedConfig.hasRecoverableAudio = true
                }
                statusMessage = KaonaL10n.tr("err.no_voice", uiLanguage)
                updateState("idle")
            }
        }
    }

    private func performSpokenVoiceEdit(
        instruction: String,
        request: KaonaPendingVoiceEditRequest
    ) async -> String? {
        let target = request.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cmd = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !cmd.isEmpty else { return nil }

        let convSection = request.conversationContext.isEmpty
            ? ""
            : "\n\nCONVERSATION CONTEXT (for reference only, do NOT output this):\n\(request.conversationContext)"

        let sys = """
        You are Kaona Voice Editor. The user spoke a voice instruction describing how to edit, rewrite, translate, shorten, expand, or modify their EXISTING_TEXT.
        Apply the user's SPOKEN_INSTRUCTION directly to EXISTING_TEXT.
        CRITICAL RULES:
        - Output ONLY the final edited text ready to replace the text field (no quotes, no markdown fences, no commentary, no preamble).
        - NEVER append or echo SPOKEN_INSTRUCTION literally into the text.
        - Preserve the language of EXISTING_TEXT unless SPOKEN_INSTRUCTION asks to translate into another language.
        """

        let payloadText = """
        EXISTING_TEXT:
        \(target)

        SPOKEN_INSTRUCTION:
        \(cmd)\(convSection)
        """

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        var out: String? = nil
        if !groqKey.isEmpty {
            out = await callGroqChatRewrite(apiKey: groqKey, text: payloadText, instruction: sys)
        }
        if out == nil && !geminiKey.isEmpty {
            out = await callGeminiTextRewrite(apiKey: geminiKey, text: payloadText, instruction: sys)
        }
        if out == nil {
            out = await callAppleFoundationModel(text: payloadText, instruction: sys)
        }
        guard var cleaned = out?.trimmingCharacters(in: .whitespacesAndNewlines), !cleaned.isEmpty else {
            return nil
        }
        if cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"") && cleaned.count > 2 {
            cleaned.removeFirst()
            cleaned.removeLast()
        }
        return cleaned.isEmpty ? nil : cleaned
    }

    private func deliverFinalDictationResult(
        entryId: String = UUID().uuidString,
        finalOut: String,
        rawVerbatim: String? = nil,
        audioFileName: String? = nil,
        elapsedMs: Int,
        usedSource: String,
        syncedWithPC: Bool,
        saveAsNote: Bool,
        deviceLabel: String = "iPhone"
    ) {
        // Dictated into a password / one-time-code field (flag set by the keyboard). The
        // text only goes back to that field: no agent command, history, memory, note, audio file,
        // clipboard or Kaona ID sync. The flag is read once, then lowered for the next dictation.
        let sensitiveTarget = KaonaSharedConfig.dictationTargetIsSensitiveField
        if sensitiveTarget {
            KaonaSharedConfig.dictationTargetIsSensitiveField = false
            deliverSensitiveFieldDictation(finalOut: finalOut, audioFileName: audioFileName)
            return
        }
        if !saveAsNote && keyboardSettings.heyKaonaEnabled,
           let agentCommand = KaonaAssistantAgent.extractWakeCommand(from: finalOut) {
            dismissRecoverable()
            self.lastTranscript = "🤖 « \(agentCommand) »"
            self.lastLatencyMs = elapsedMs
            self.lastEngineUsed = "Agent Kaona (\(usedSource))"
            self.statusMessage = ""
            self.bumpCancelSequence()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            KaonaSharedConfig.postAgentToastForKeyboard("🤖 Exécution : « \(agentCommand) »…")
            updateState("idle")
            Task { @MainActor in
                await KaonaAssistantAgent.shared.executeCommand(agentCommand, speakResponse: true)
                if let latest = KaonaAssistantAgent.shared.logs.first {
                    KaonaSharedConfig.postAgentToastForKeyboard(latest.summary)
                }
            }
            return
        }

        dismissRecoverable()
        self.lastTranscript = finalOut
        self.lastLatencyMs = elapsedMs
        self.lastEngineUsed = usedSource
        self.statusMessage = ""
        self.sessionDictationCount += 1

        let cleanRaw = rawVerbatim?.trimmingCharacters(in: .whitespacesAndNewlines)
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        let newEntry = KaonaHistoryEntry(
            id: entryId,
            text: finalOut,
            rawText: (cleanRaw?.isEmpty == false) ? cleanRaw : finalOut,
            audioFileName: audioFileName,
            time: df.string(from: Date()),
            ms: elapsedMs,
            engine: usedSource,
            device: deviceLabel,
            syncedToPC: syncedWithPC,
            syncedToCloud: false
        )
        self.history.insert(newEntry, at: 0)
        KaonaSharedConfig.savedHistory = self.history
        KaonaMemoryEngine.shared.upsertEntry(
            KaonaMemoryEntry(
                id: "hist_\(newEntry.id)",
                kind: "history",
                title: "",
                content: finalOut,
                device: deviceLabel,
                appName: "Kaona Speech iOS",
                windowTitle: "",
                createdAtISO: newEntry.createdAtISO,
                timestampMs: newEntry.timestampMs
            )
        )

        if saveAsNote {
            let createdNoteId = self.saveVoiceNote(content: finalOut.trimmingCharacters(in: .whitespacesAndNewlines))
            if let streetSamples = self.pendingStreetNoteRawSamples {
                self.pendingStreetNoteRawSamples = nil
                if !createdNoteId.isEmpty && !syncedWithPC && (self.isOnCellularOnly || !self.isPcConnected) && self.keyboardSettings.ecoMobileDataAutoFlushEnabled {
                    self.enqueueNoteForHomeRtxUpgrade(noteId: createdNoteId, samples16k: streetSamples)
                }
            }
        } else {
            self.pendingStreetNoteRawSamples = nil
        }

        UIPasteboard.general.string = finalOut
        KaonaSharedConfig.pendingInjection = KaonaPendingInjection(text: finalOut)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        updateState("injected")
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTextReady)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 380_000_000)
            if self.state == "injected" {
                self.updateState("idle")
            }
            await self.syncAll()
        }
    }

    /// The part of deliverFinalDictationResult kept for a password field. The keyboard
    /// inserts `pendingInjection` and clears it; nothing else keeps the text.
    private func deliverSensitiveFieldDictation(finalOut: String, audioFileName: String?) {
        dismissRecoverable()
        pendingStreetNoteRawSamples = nil
        if let fn = audioFileName, !fn.isEmpty {
            try? FileManager.default.removeItem(at: recentDictationsAudioDirURL.appendingPathComponent(fn))
        }
        lastTranscript = ""
        statusMessage = ""
        KaonaSharedConfig.cursorBeforeText = ""
        KaonaSharedConfig.cursorAfterText = ""
        KaonaSharedConfig.pendingInjection = KaonaPendingInjection(text: finalOut)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        updateState("injected")
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTextReady)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 380_000_000)
            if self.state == "injected" {
                self.updateState("idle")
            }
        }
    }

    // MARK: - Instant 1-Tap AI Rewrite On Last Dictation
    public func rewriteLastTranscript(style: KaonaAIRewriteStyle) async {
        let baseText = lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseText.isEmpty, !isRewritingAI else { return }
        isRewritingAI = true
        defer { isRewritingAI = false }

        let instruction: String
        switch style {
        case .fixGrammar:
            instruction = "Correct all spelling, grammar, and punctuation cleanly while preserving the exact language and tone. Output ONLY the corrected text."
        case .concise:
            instruction = "Make this text shorter, punchier, and clearer while keeping the original language. Output ONLY the rewritten text."
        case .proEmail:
            instruction = "Format and polish this text as a warm, concise, professional email message in the same language. Output ONLY the email body."
        case .translateEN:
            instruction = "Translate this text into natural, idiomatic English. Output ONLY the English translation."
        case .translateFR:
            instruction = "Traduis ce texte dans un français naturel et fluide. Retourne UNIQUEMENT la traduction française."
        case .bulletList:
            instruction = "Structure the key points of this text as a clean bulleted list (using '• ') in the same language. Output ONLY the bulleted list."
        }

        var resultText: String? = nil

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if !groqKey.isEmpty {
            resultText = await callGroqChatRewrite(apiKey: groqKey, text: baseText, instruction: instruction)
        }
        if resultText == nil && !geminiKey.isEmpty {
            resultText = await callGeminiTextRewrite(apiKey: geminiKey, text: baseText, instruction: instruction)
        }
        if resultText == nil {
            resultText = await callAppleFoundationModel(text: baseText, instruction: instruction)
        }
        if resultText == nil {
            switch style {
            case .bulletList:
                let parts = baseText
                    .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                resultText = parts.map { "• \($0)" }.joined(separator: "\n")
            default:
                resultText = KaonaSharedConfig.applyLocalKaonaRules(rawText: baseText)
            }
        }

        if let finalRewrite = resultText?.trimmingCharacters(in: .whitespacesAndNewlines), !finalRewrite.isEmpty {
            if !history.isEmpty && history[0].text.trimmingCharacters(in: .whitespacesAndNewlines) == baseText {
                if history[0].rawText == nil || history[0].rawText?.isEmpty == true {
                    history[0].rawText = baseText
                }
                history[0].text = finalRewrite
                history[0].syncedToCloud = false
                KaonaSharedConfig.savedHistory = history
            }
            lastTranscript = finalRewrite
            UIPasteboard.general.string = finalRewrite
            KaonaSharedConfig.pendingInjection = KaonaPendingInjection(text: finalRewrite)
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTextReady)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    // MARK: - Cloud & LAN Network Clients
    private func callDirectGroqWhisperTurbo(apiKey: String, wavData: Data) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return nil }
        let boundary = "KaonaBoundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.2
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let vocabHint = KaonaSharedConfig.speechContextualVocabulary.prefix(32).joined(separator: ", ")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", "whisper-large-v3-turbo")
        appendField("response_format", "json")
        appendField("temperature", "0")
        appendField("prompt", vocabHint)
        if uiLanguage != .fr && uiLanguage != .en {
            appendField("language", uiLanguage.rawValue)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        do {
            let (data, resp) = try await KaonaNetworkGate.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["text"] as? String else {
                return nil
            }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }

    private func callGroqChatRewrite(apiKey: String, text: String, instruction: String) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.2
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "model": "llama-3.3-70b-versatile",
            "temperature": 0.15,
            "max_tokens": 1800,
            "messages": [
                ["role": "system", "content": instruction],
                ["role": "user", "content": text]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let out = msg["content"] as? String else {
            return nil
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func callAppleFoundationModel(text: String, instruction: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                return nil
            }
            do {
                let session = LanguageModelSession(instructions: instruction)
                let response = try await session.respond(to: text)
                let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return cleaned.isEmpty ? nil : cleaned
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static let geminiCooldownLock = NSLock()
    private static var geminiModelCooldownUntil: [String: Date] = [:]
    private static let geminiFastModels: [String] = [
        "gemini-3.8-flash",
        "gemini-flash-latest",
        "gemini-flash-lite-latest",
        "gemini-2.5-flash",
        "gemini-2.5-flash-lite"
    ]

    private static func orderedActiveGeminiModels() -> [String] {
        let now = Date()
        geminiCooldownLock.lock()
        let active = geminiFastModels.filter { (geminiModelCooldownUntil[$0] ?? .distantPast) <= now }
        geminiCooldownLock.unlock()
        return active.isEmpty ? Array(geminiFastModels.prefix(2)) : active
    }

    private static func markGeminiModelCooldown(_ model: String, seconds: TimeInterval) {
        geminiCooldownLock.lock()
        geminiModelCooldownUntil[model] = Date().addingTimeInterval(seconds)
        geminiCooldownLock.unlock()
    }

    private func callGeminiTextRewrite(apiKey: String, text: String, instruction: String) async -> String? {
        // Strict mode: stop here, so refused calls don't put every model in cooldown.
        guard !KaonaNetworkGate.isStrictMode else { return nil }
        let fallbackModels = Self.orderedActiveGeminiModels()
        for modelName in fallbackModels {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 3.2) else { continue }

            var genCfg: [String: Any] = [
                "temperature": 0.15,
                "maxOutputTokens": 1800
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": instruction]]],
                "contents": [["role": "user", "parts": [["text": text]]]],
                "generationConfig": genCfg
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: bodyDict)
            guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                Self.markGeminiModelCooldown(modelName, seconds: 120)
                continue
            }
            if http.statusCode == 401 || http.statusCode == 402 || http.statusCode == 403 {
                return nil
            }
            if http.statusCode == 429 {
                Self.markGeminiModelCooldown(modelName, seconds: 300)
                continue
            }
            if http.statusCode == 404 {
                Self.markGeminiModelCooldown(modelName, seconds: 86400)
                continue
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }
            let out = parts
                .filter { ($0["thought"] as? Bool) != true }
                .compactMap { $0["text"] as? String }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !out.isEmpty {
                return out
            }
        }
        return nil
    }

    private func callDirectGeminiCloud(
        apiKey: String,
        wavData: Data,
        rawHint: String,
        beforeText: String?
    ) async -> String? {
        // Strict mode: stop here, so refused calls don't put every model in cooldown.
        guard !KaonaNetworkGate.isStrictMode else { return nil }
        let fallbackModels = Self.orderedActiveGeminiModels()
        let vocabHint = KaonaSharedConfig.speechContextualVocabulary.prefix(28).joined(separator: ", ")
        let sysPrompt = """
        You are Kaona Flow's high-accuracy verbatim voice dictation engine (custom terms: \(vocabHint)).
        Preserve the exact wording, meaning, and language(s) spoken in the audio (including bilingual code-switching without translating).
        NEVER paraphrase, summarize, shorten, or answer the speaker. Remove ONLY spoken fillers ('um', 'uh', 'euh', 'hum'), stutters, and explicit retractions ('euh non pardon').
        NEVER treat comparative or nuance expressions like 'plutôt que', 'ou plutôt', 'au lieu de', or 'rather than' as false starts—always keep both sides of the comparison intact.
        Never add a question mark '?' to declarative statements. Return ONLY the clean final text without quotes.
        """
        var parts: [[String: Any]] = [
            [
                "inline_data": [
                    "mime_type": "audio/wav",
                    "data": wavData.base64EncodedString()
                ]
            ]
        ]
        let promptText = rawHint.isEmpty
            ? "Transcribe accurately in the spoken language(s) and clean up disfluencies."
            : "Live hint: \(rawHint)\nTranscribe the audio faithfully and clean up disfluencies."
        parts.append(["text": promptText])

        for modelName in fallbackModels {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 3.2) else { continue }

            var genCfg: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 768
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": sysPrompt]]],
                "contents": [["role": "user", "parts": parts]],
                "generationConfig": genCfg
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else { continue }
            req.httpBody = body

            do {
                let (data, resp) = try await KaonaNetworkGate.data(for: req)
                guard let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode == 401 || http.statusCode == 402 || http.statusCode == 403 {
                    return nil
                }
                if http.statusCode == 429 {
                    Self.markGeminiModelCooldown(modelName, seconds: 300)
                    continue
                }
                if http.statusCode == 404 {
                    Self.markGeminiModelCooldown(modelName, seconds: 86400)
                    continue
                }
                guard http.statusCode == 200 else { continue }
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let candidates = json["candidates"] as? [[String: Any]],
                   let content = candidates.first?["content"] as? [String: Any],
                   let respParts = content["parts"] as? [[String: Any]] {
                    let cleaned = respParts
                        .filter { ($0["thought"] as? Bool) != true }
                        .compactMap { $0["text"] as? String }
                        .joined()
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        return cleaned
                    }
                }
            } catch {
                Self.markGeminiModelCooldown(modelName, seconds: 120)
                continue
            }
        }
        return nil
    }

    private func callRemoteKaonaEngineFast(
        entryId: String? = nil,
        wavData: Data,
        rawText: String,
        beforeText: String?,
        afterText: String?,
        language: String,
        appName: String = "Kaona Speech iOS",
        skipLlmPolish: Bool = false
    ) async -> (text: String, rawText: String, source: String)? {
        let base = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let url = URL(string: "\(base)/api/mobile/transcribe") else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 2.4
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any?] = [
            "entry_id": entryId,
            "audio_wav_base64": wavData.base64EncodedString(),
            "raw_text": rawText.isEmpty ? nil : rawText,
            "before_text": beforeText,
            "after_text": afterText,
            "app_name": appName,
            "language": language,
            "skip_llm_polish": skipLlmPolish ? true : nil
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload.compactMapValues { $0 }) else {
            return nil
        }
        req.httpBody = body
        let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/transcribe")

        do {
            let (data, resp) = try await KaonaNetworkGate.data(for: req)
            // Appareil révoqué sur le PC ou ancien appairage (v3) : on oublie
            // l'appairage local et on dit pourquoi ; la dictée continue sur les autres moteurs.
            if let rejection = KaonaGatewaySigner.handlePairingRejection(resp, data: data) {
                statusMessage = rejection
                KaonaSharedConfig.postAgentToastForKeyboard(rejection)
                return nil
            }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ok = json["ok"] as? Bool, ok,
                  let polished = json["polished_text"] as? String, !polished.isEmpty else {
                return nil
            }
            let serverRaw = ((json["raw_text"] as? String) ?? rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            let isTailscale = base.contains("100.")
            return (polished, serverRaw, isTailscale ? "PC Engine (Tailscale)" : "PC Engine (Wi-Fi)")
        } catch {
            return nil
        }
    }

    // MARK: - Parallel On-Device Multilingual Speech File Fallback (`async let`, 0.95s max)
    private struct RecognizedFileResult {
        let text: String
        let avgConfidence: Float
        let segments: [SFTranscriptionSegment]
    }

    private func transcribeOnDeviceMultilingualSpeechFile(
        url: URL,
        liveHint: String
    ) async -> String? {
        let primaryLocale = uiLanguage.primarySpeechLocale
        let secondaryLocale = (primaryLocale == "en-US") ? "fr-FR" : "en-US"

        async let primaryTask = recognizeSingleLocaleFile(url: url, localeId: primaryLocale)
        async let secondaryTask = recognizeSingleLocaleFile(url: url, localeId: secondaryLocale)
        let (primaryRes, secondaryRes) = await (primaryTask, secondaryTask)

        switch (primaryRes, secondaryRes) {
        case (nil, nil):
            return liveHint.isEmpty ? nil : liveHint
        case (let p?, nil):
            return p.text.count >= liveHint.count ? p.text : liveHint
        case (nil, let s?):
            return s.text.count >= liveHint.count ? s.text : liveHint
        case (let p?, let s?):
            let merged = Self.mergeBilingualSegments(primary: p, secondary: s, liveHint: liveHint)
            return merged.isEmpty ? p.text : merged
        }
    }

    private static func mergeBilingualSegments(
        primary: RecognizedFileResult,
        secondary: RecognizedFileResult,
        liveHint: String
    ) -> String {
        if liveHint.count > max(primary.text.count, secondary.text.count) + 12 {
            return liveHint
        }
        if secondary.avgConfidence > primary.avgConfidence + 0.08 && secondary.text.count >= Int(Double(primary.text.count) * 0.75) {
            return secondary.text
        }
        if primary.avgConfidence > secondary.avgConfidence + 0.08 && primary.text.count >= Int(Double(secondary.text.count) * 0.75) {
            return primary.text
        }

        let maxTime = max(
            primary.segments.last.map { $0.timestamp + $0.duration } ?? 0,
            secondary.segments.last.map { $0.timestamp + $0.duration } ?? 0
        )
        guard maxTime > 1.5, !primary.segments.isEmpty, !secondary.segments.isEmpty else {
            return secondary.avgConfidence > primary.avgConfidence ? secondary.text : primary.text
        }

        let windowSize: TimeInterval = 2.0
        var words: [String] = []
        var t: TimeInterval = 0.0
        while t < maxTime {
            let winEnd = t + windowSize
            let pSegs = primary.segments.filter { ($0.timestamp + $0.duration * 0.5) >= t && ($0.timestamp + $0.duration * 0.5) < winEnd }
            let sSegs = secondary.segments.filter { ($0.timestamp + $0.duration * 0.5) >= t && ($0.timestamp + $0.duration * 0.5) < winEnd }

            let pConf: Float = pSegs.isEmpty ? 0 : (pSegs.map { $0.confidence > 0 ? $0.confidence : 0.5 }.reduce(0, +) / Float(pSegs.count))
            let sConf: Float = sSegs.isEmpty ? 0 : (sSegs.map { $0.confidence > 0 ? $0.confidence : 0.5 }.reduce(0, +) / Float(sSegs.count))

            let chosen = (sConf > pConf + 0.05 && !sSegs.isEmpty) ? sSegs : pSegs
            for s in chosen {
                let sub = s.substring.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sub.isEmpty {
                    words.append(sub)
                }
            }
            t = winEnd
        }

        let stitched = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return stitched.isEmpty ? (secondary.avgConfidence > primary.avgConfidence ? secondary.text : primary.text) : stitched
    }

    private func recognizeSingleLocaleFile(url: URL, localeId: String) async -> RecognizedFileResult? {
        await withCheckedContinuation { continuation in
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)), recognizer.isAvailable else {
                continuation.resume(returning: nil)
                return
            }
            let req = SFSpeechURLRecognitionRequest(url: url)
            if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
            }
            // Strict no-network mode: no server recognition when the device can't do it.
            guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: recognizer) else {
                continuation.resume(returning: nil)
                return
            }
            req.shouldReportPartialResults = true
            req.contextualStrings = KaonaSharedConfig.speechContextualVocabulary
            if #available(iOS 16.0, *) {
                req.addsPunctuation = true
            }

            let box = SingleLocaleFileBox()

            let timeoutWork = DispatchWorkItem {
                guard box.tryFinish() else { return }
                box.task?.cancel()
                if box.bestText.isEmpty {
                    continuation.resume(returning: nil)
                } else {
                    let confs = box.bestSegs.map { $0.confidence }.filter { $0 > 0 }
                    let avg = confs.isEmpty ? Float(0.5) : (confs.reduce(0, +) / Float(confs.count))
                    continuation.resume(returning: RecognizedFileResult(text: box.bestText, avgConfidence: avg, segments: box.bestSegs))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.95, execute: timeoutWork)

            let task = recognizer.recognitionTask(with: req) { result, error in
                if let result = result {
                    let str = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !str.isEmpty {
                        box.bestText = str
                        box.bestSegs = result.bestTranscription.segments
                    }
                    if result.isFinal && box.tryFinish() {
                        timeoutWork.cancel()
                        if box.bestText.isEmpty {
                            continuation.resume(returning: nil)
                        } else {
                            let confs = box.bestSegs.map { $0.confidence }.filter { $0 > 0 }
                            let avg = confs.isEmpty ? Float(0.5) : (confs.reduce(0, +) / Float(confs.count))
                            continuation.resume(returning: RecognizedFileResult(text: box.bestText, avgConfidence: avg, segments: box.bestSegs))
                        }
                    }
                } else if error != nil && box.tryFinish() {
                    timeoutWork.cancel()
                    if box.bestText.isEmpty {
                        continuation.resume(returning: nil)
                    } else {
                        let confs = box.bestSegs.map { $0.confidence }.filter { $0 > 0 }
                        let avg = confs.isEmpty ? Float(0.5) : (confs.reduce(0, +) / Float(confs.count))
                        continuation.resume(returning: RecognizedFileResult(text: box.bestText, avgConfidence: avg, segments: box.bestSegs))
                    }
                }
            }
            box.task = task
        }
    }

    private func updateState(_ next: String) {
        self.state = next
        KaonaSharedConfig.recordingState = next
        if next == "idle" {
            if !keyboardSettings.backgroundMicKeepWarmEnabled {
                cutMicrophoneStandby()
                KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStateChanged)
                return
            }
            resetStandbyAutoSleepTimer()
        }
        syncLiveActivityState(force: true)
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStateChanged)
    }

    private func registerDarwinObservers() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    FlowAudioDaemon.shared.toggleRecording()
                }
            },
            KaonaSharedConfig.darwinToggleRecord as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    if FlowAudioDaemon.shared.state != "listening" && FlowAudioDaemon.shared.state != "processing" {
                        FlowAudioDaemon.shared.captureNextDictationAsNote = false
                        _ = FlowAudioDaemon.shared.startRecording(armSilenceWatchdog: true)
                    }
                }
            },
            KaonaSharedConfig.darwinStartRecord as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    FlowAudioDaemon.shared.toggleRecording(asVoiceNote: true)
                }
            },
            KaonaSharedConfig.darwinVoiceNoteStart as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    if FlowAudioDaemon.shared.state == "listening" {
                        FlowAudioDaemon.shared.stopAndTranscribe()
                    }
                }
            },
            KaonaSharedConfig.darwinStopRecord as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    FlowAudioDaemon.shared.cancelRecording()
                }
            },
            KaonaSharedConfig.darwinCancelRecord as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    FlowAudioDaemon.shared.retryLastRecording()
                }
            },
            KaonaSharedConfig.darwinRetryRecord as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    FlowAudioDaemon.shared.cutMicrophoneStandby()
                }
            },
            KaonaSharedConfig.darwinStandbySleep as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    FlowAudioDaemon.shared.ingestExtensionAddedNotes()
                }
            },
            KaonaSharedConfig.darwinNotesChanged as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    let latest = KaonaSharedConfig.keyboardSettings
                    if FlowAudioDaemon.shared.keyboardSettings != latest {
                        FlowAudioDaemon.shared.keyboardSettings = latest
                    }
                    var shouldPushCloud = false
                    let latestStyles = KaonaSharedConfig.syncedStyleProfiles
                    if FlowAudioDaemon.shared.syncedStyles != latestStyles {
                        FlowAudioDaemon.shared.syncedStyles = latestStyles
                        shouldPushCloud = true
                    }
                    let latestDict = KaonaSharedConfig.customDictionary
                    if FlowAudioDaemon.shared.customDictionary != latestDict {
                        FlowAudioDaemon.shared.customDictionary = latestDict
                        shouldPushCloud = true
                    }
                    let latestSnips = KaonaSharedConfig.customSnippets
                    if FlowAudioDaemon.shared.customSnippets != latestSnips {
                        FlowAudioDaemon.shared.customSnippets = latestSnips
                        shouldPushCloud = true
                    }
                    if shouldPushCloud {
                        await FlowAudioDaemon.shared.pushPendingCloudIfConnected()
                    }
                }
            },
            KaonaSharedConfig.darwinSettingsChanged as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    _ = await FlowAudioDaemon.shared.captureTimeMachineRetroactive(injectToKeyboard: true)
                }
            },
            KaonaSharedConfig.darwinTimeMachineCapture as CFString,
            nil,
            .deliverImmediately
        )
    }
}
