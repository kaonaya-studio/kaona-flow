import AVFoundation
import Combine
import Foundation
import Speech
import SwiftUI
import UIKit

// MARK: - Data Models for Prompt Architect Mobile

public enum KaonaArchitectStyle: String, CaseIterable, Codable, Identifiable {
    case structured = "structured"
    case bugFix = "bug_fix"
    case featureSpec = "feature_spec"
    case checklist = "checklist"
    case concise = "concise"

    public var id: String { rawValue }

    public func label(_ lang: KaonaUILanguage) -> String {
        if lang == .fr {
            switch self {
            case .structured: return "Structuré"
            case .bugFix: return "Bug Fix"
            case .featureSpec: return "Feature Spec"
            case .checklist: return "Checklist"
            case .concise: return "Concis"
            }
        }
        switch self {
        case .structured: return "Structured"
        case .bugFix: return "Bug Fix"
        case .featureSpec: return "Feature Spec"
        case .checklist: return "Checklist"
        case .concise: return "Concise"
        }
    }

    public var icon: String {
        switch self {
        case .structured: return "square.text.square.fill"
        case .bugFix: return "ladybug.fill"
        case .featureSpec: return "sparkles.rectangle.stack.fill"
        case .checklist: return "checklist"
        case .concise: return "bolt.fill"
        }
    }
}

public struct KaonaPcOpenTarget: Codable, Identifiable, Equatable {
    public var id: String
    public var hwnd: Int
    public var agent: String          // "antigravity" | "claude_code" | "cursor" | "vscode"
    public var agentLabel: String
    public var repoName: String
    public var repoPath: String
    public var windowTitle: String
    public var conversationHint: String
    public var isForeground: Bool
    public var isTerminal: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case hwnd
        case agent
        case agentLabel = "agent_label"
        case repoName = "repo_name"
        case repoPath = "repo_path"
        case windowTitle = "window_title"
        case conversationHint = "conversation_hint"
        case isForeground = "is_foreground"
        case isTerminal = "is_terminal"
    }
}

public struct KaonaPcRepoItem: Codable, Identifiable, Equatable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var isPriority: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case isPriority = "is_priority"
    }
}

public struct KaonaQueuedArchitectPrompt: Codable, Identifiable, Equatable {
    public var id: String
    public var promptText: String
    public var agent: String
    public var repoName: String
    public var repoPath: String
    public var deliveryMode: String
    public var autoSubmit: Bool
    public var slashPrefix: String
    public var createdAt: String

    public init(
        id: String = UUID().uuidString,
        promptText: String,
        agent: String,
        repoName: String,
        repoPath: String,
        deliveryMode: String,
        autoSubmit: Bool,
        slashPrefix: String,
        createdAt: String? = nil
    ) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        self.id = id
        self.promptText = promptText
        self.agent = agent
        self.repoName = repoName
        self.repoPath = repoPath
        self.deliveryMode = deliveryMode
        self.autoSubmit = autoSubmit
        self.slashPrefix = slashPrefix
        self.createdAt = createdAt ?? df.string(from: Date())
    }
}

// MARK: - Continuous Street Stream-of-Consciousness Engine + PC Target Coordinator

@MainActor
public final class KaonaPromptArchitectCoordinator: ObservableObject {
    public static let shared = KaonaPromptArchitectCoordinator()

    // Continuous Free-Thought Voice Capture State (never cuts off on 5-15s street pauses!)
    @Published public var isRecording: Bool = false
    @Published public var isPaused: Bool = false
    @Published public var rawThoughtText: String = ""
    @Published public var liveSegmentPartial: String = ""
    @Published public var audioLevel: Float = 0.08
    @Published public var elapsedSeconds: Int = 0

    // Prompt Formatting State
    @Published public var selectedStyle: KaonaArchitectStyle = .structured
    @Published public var selectedSlashPrefix: String = "" // "" | "/plan" | "/boost" | "/goal"
    @Published public var structuredPrompt: String = ""
    @Published public var isFormatting: Bool = false
    @Published public var lastFormatBadge: String = ""

    // Intuitive PC Destination Targeting ("Dans quelle conversation ça atterrit ?")
    @Published public var pcReachable: Bool = false
    @Published public var pcHostname: String = ""
    @Published public var pcLocked: Bool = false
    @Published public var isRefreshingTargets: Bool = false
    @Published public var openTargets: [KaonaPcOpenTarget] = []
    @Published public var availableRepos: [KaonaPcRepoItem] = []

    // Selection Mode: "active_window" (pick exact open window/conversation) vs "new_conversation" (fresh thread in repo)
    @Published public var deliveryMode: String = "active_window"
    @Published public var selectedOpenHwnd: Int = 0
    @Published public var selectedNewAgent: String = "antigravity" // "antigravity" | "claude_code"
    @Published public var selectedRepoName: String = ""
    @Published public var selectedRepoPath: String = ""
    @Published public var voiceDetectedHint: String = ""

    // Delivery & Offline Street Queue
    @Published public var isInjecting: Bool = false
    @Published public var statusBanner: String = ""
    @Published public var statusIsSuccess: Bool = true
    @Published public var queuedPrompts: [KaonaQueuedArchitectPrompt] = []

    private let cachedReposKey = "kaona_architect_cached_repos_v1"
    private let queuedPromptsKey = "kaona_architect_street_queue_v1"

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var committedPrefixBeforeCurrentTask: String = ""
    private var segmentGeneration: Int = 0
    private var segmentLockedPrefix: String = ""
    private var segmentPeakRaw: String = ""
    private var segmentRolloverTimer: Timer?
    private var elapsedTimer: Timer?
    private var isRollingOverSegment: Bool = false

    private static let defaultFallbackRepos: [KaonaPcRepoItem] = []

    private init() {
        if let data = KaonaSharedConfig.sharedDefaults.data(forKey: cachedReposKey),
           let decoded = try? JSONDecoder().decode([KaonaPcRepoItem].self, from: data),
           !decoded.isEmpty {
            self.availableRepos = decoded
            if let first = decoded.first {
                self.selectedRepoName = first.name
                self.selectedRepoPath = first.path
            }
        } else {
            self.availableRepos = Self.defaultFallbackRepos
        }

        if let qData = KaonaSharedConfig.sharedDefaults.data(forKey: queuedPromptsKey),
           let decodedQ = try? JSONDecoder().decode([KaonaQueuedArchitectPrompt].self, from: qData) {
            self.queuedPrompts = decodedQ
        }
    }

    // MARK: - Continuous Street Stream-of-Consciousness Capture

    public var combinedLiveTranscript: String {
        let base = rawThoughtText.trimmingCharacters(in: .whitespacesAndNewlines)
        let part = liveSegmentPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return part }
        if part.isEmpty { return base }
        return "\(base) \(part)"
    }

    public func startContinuousThoughtCapture() {
        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            Task { @MainActor in
                guard let self = self else { return }
                guard authStatus == .authorized else {
                    self.statusIsSuccess = false
                    self.statusBanner = KaonaL10n.current == .fr
                        ? "Autorise la Reconnaissance vocale dans Réglages iOS → Kaona Flow."
                        : "Please enable Speech Recognition in iOS Settings → Kaona Flow."
                    return
                }
                if #available(iOS 17.0, *) {
                    let granted = await AVAudioApplication.requestRecordPermission()
                    guard granted else { return }
                }
                self.beginAudioAndSpeechPipeline(resetElapsed: !self.isPaused)
            }
        }
    }

    public func pauseThoughtCapture() {
        guard isRecording else { return }
        commitLivePartialIntoRaw()
        teardownAudioPipeline(restoreOtherAudio: true)
        isRecording = false
        isPaused = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        autoDetectSpokenDestination(from: rawThoughtText)
    }

    public func stopAndStructureThought() {
        commitLivePartialIntoRaw()
        teardownAudioPipeline(restoreOtherAudio: true)
        isRecording = false
        isPaused = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        autoDetectSpokenDestination(from: rawThoughtText)

        let finalRaw = rawThoughtText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !finalRaw.isEmpty {
            Task {
                await generateStructuredPrompt()
            }
        }
    }

    public func clearAll() {
        teardownAudioPipeline(restoreOtherAudio: true)
        isRecording = false
        isPaused = false
        rawThoughtText = ""
        liveSegmentPartial = ""
        segmentLockedPrefix = ""
        segmentPeakRaw = ""
        structuredPrompt = ""
        lastFormatBadge = ""
        voiceDetectedHint = ""
        statusBanner = ""
        elapsedSeconds = 0
    }

    private func commitLivePartialIntoRaw() {
        let part = liveSegmentPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        segmentLockedPrefix = ""
        segmentPeakRaw = ""
        guard !part.isEmpty else { return }
        let base = rawThoughtText.trimmingCharacters(in: .whitespacesAndNewlines)
        rawThoughtText = base.isEmpty ? part : "\(base) \(part)"
        liveSegmentPartial = ""
    }

    private func beginAudioAndSpeechPipeline(resetElapsed: Bool) {
        teardownAudioPipeline(restoreOtherAudio: false)

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            statusIsSuccess = false
            statusBanner = error.localizedDescription
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        self.audioEngine = engine

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.recognitionRequest?.append(buffer)

            // Smooth RMS audio meter for visual feedback while walking
            if let ch = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                if n > 0 {
                    var sum: Float = 0
                    let step = max(1, n / 64)
                    var count = 0
                    var i = 0
                    while i < n {
                        let s = ch[i]
                        sum += s * s
                        count += 1
                        i += step
                    }
                    let rms = sqrt(sum / Float(max(1, count)))
                    let norm = min(1.0, max(0.06, rms * 8.5))
                    Task { @MainActor in
                        self.audioLevel = self.audioLevel * 0.65 + norm * 0.35
                    }
                }
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            statusIsSuccess = false
            statusBanner = error.localizedDescription
            return
        }

        if resetElapsed {
            elapsedSeconds = 0
        }
        isRecording = true
        isPaused = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        startRecognitionSegment()

        // Apple SFSpeechRecognizer caps single tasks at ~60s; seamlessly roll over every 48s without dropping a syllable!
        segmentRolloverTimer?.invalidate()
        segmentRolloverTimer = Timer.scheduledTimer(withTimeInterval: 48.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.rolloverSpeechSegmentSeamlessly()
            }
        }

        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.isRecording else { return }
                self.elapsedSeconds += 1
            }
        }
    }

    private func startRecognitionSegment() {
        let localeId = KaonaL10n.current == .fr ? "fr-FR" : "en-US"
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)) ?? SFSpeechRecognizer() else {
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        // Strict no-network mode: Apple's recognition stays on the iPhone, or doesn't run.
        guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: recognizer) else {
            statusBanner = KaonaL10n.tr("strict.no_dictation")
            statusIsSuccess = false
            return
        }
        req.shouldReportPartialResults = true
        if #available(iOS 16.0, *) {
            req.addsPunctuation = true
        }
        req.contextualStrings = [
            "Antigravity", "Claude Code", "Cursor", "Kaona Flow",
            "Kaona Wheel", "Kaona OS", "Kaona Darkroom", "Uppwind",
            "Google Calendar", "EventKit", "SwiftUI", "TypeScript"
        ]
        self.recognitionRequest = req
        self.committedPrefixBeforeCurrentTask = rawThoughtText
        self.segmentLockedPrefix = ""
        self.segmentPeakRaw = ""
        self.segmentGeneration &+= 1
        let gen = self.segmentGeneration

        self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in
                guard let self = self, self.segmentGeneration == gen, self.isRecording else { return }
                if let result = result {
                    let segText = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !segText.isEmpty {
                        let prevPeak = self.segmentPeakRaw
                        let prevWords = prevPeak.split(whereSeparator: \.isWhitespace)
                        let newWords = segText.split(whereSeparator: \.isWhitespace)
                        // Guard against iOS SFSpeechRecognizer resetting its utterance buffer after a 1s breathing pause:
                        if prevWords.count >= 2 && newWords.count < prevWords.count && newWords.count <= 2 {
                            let prevLow = prevPeak.lowercased()
                            let newLow = segText.lowercased()
                            if !prevLow.hasPrefix(newLow) {
                                self.segmentLockedPrefix = self.segmentLockedPrefix.isEmpty
                                    ? prevPeak
                                    : "\(self.segmentLockedPrefix) \(prevPeak)"
                                self.segmentPeakRaw = segText
                            }
                        } else if segText.count >= prevPeak.count || newWords.count >= prevWords.count {
                            self.segmentPeakRaw = segText
                        } else {
                            self.segmentPeakRaw = segText
                        }
                        let activeSeg = self.segmentPeakRaw.isEmpty ? segText : self.segmentPeakRaw
                        self.liveSegmentPartial = self.segmentLockedPrefix.isEmpty
                            ? activeSeg
                            : "\(self.segmentLockedPrefix) \(activeSeg)"
                        self.autoDetectSpokenDestination(from: self.combinedLiveTranscript)
                    }
                    if result.isFinal && self.isRecording && !self.isRollingOverSegment {
                        self.rolloverSpeechSegmentSeamlessly()
                    }
                } else if error != nil && self.isRecording && !self.isRollingOverSegment {
                    // Notice: in street mode, if user pauses 10s and iOS ends the recognition task, immediately chain a fresh segment!
                    self.rolloverSpeechSegmentSeamlessly()
                }
            }
        }
    }

    private func rolloverSpeechSegmentSeamlessly() {
        guard isRecording, !isRollingOverSegment else { return }
        isRollingOverSegment = true
        commitLivePartialIntoRaw()
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        startRecognitionSegment()
        isRollingOverSegment = false
    }

    private func teardownAudioPipeline(restoreOtherAudio: Bool) {
        segmentRolloverTimer?.invalidate()
        segmentRolloverTimer = nil
        elapsedTimer?.invalidate()
        elapsedTimer = nil

        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        audioLevel = 0.08

        if restoreOtherAudio {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Spoken Target Auto-Detection ("Dans Claude Code sur mon-projet...")

    public func autoDetectSpokenDestination(from text: String) {
        let low = text.lowercased()
        guard !low.isEmpty else { return }

        var detectedAgent: String? = nil
        if low.contains("claude code") || low.contains("dans claude") || low.contains("sur claude") || low.contains("pour claude") {
            detectedAgent = "claude_code"
        } else if low.contains("antigravity") || low.contains("anti gravity") || low.contains("anti-gravity") {
            detectedAgent = "antigravity"
        } else if low.contains("cursor") {
            detectedAgent = "cursor"
        }

        // Spoken names for repositories. Built-in entry plus the user's own, stored under the key
        // `spoken_repo_aliases` (JSON: {"repo-folder-name": ["spoken phrase", ...]}).
        var spokenAliases: [(keywords: [String], repo: String)] = [
            (["kaona speech", "kaona-flow", "kaonaflow"], "kaona-flow")
        ]
        if let data = KaonaSharedConfig.sharedDefaults.data(forKey: "spoken_repo_aliases"),
           let custom = try? JSONDecoder().decode([String: [String]].self, from: data) {
            for (repo, phrases) in custom {
                let words = phrases.map { $0.lowercased() }.filter { !$0.isEmpty }
                if !words.isEmpty { spokenAliases.append((words, repo)) }
            }
        }

        var detectedRepo: String? = nil
        for entry in spokenAliases {
            if entry.keywords.contains(where: { low.contains($0) }) {
                detectedRepo = entry.repo
                break
            }
        }
        if detectedRepo == nil {
            for r in availableRepos.sorted(by: { $0.name.count > $1.name.count }) where r.name.count >= 4 {
                if low.contains(r.name.lowercased()) {
                    detectedRepo = r.name
                    break
                }
            }
        }

        guard detectedAgent != nil || detectedRepo != nil else { return }

        if let ag = detectedAgent {
            selectedNewAgent = (ag == "claude_code") ? "claude_code" : "antigravity"
        }
        if let rpName = detectedRepo,
           let matchedRepo = availableRepos.first(where: { $0.name.lowercased() == rpName.lowercased() }) {
            selectedRepoName = matchedRepo.name
            selectedRepoPath = matchedRepo.path
        }

        // If an open PC window matches the spoken repo/agent, pre-select it automatically!
        if !openTargets.isEmpty {
            if let exactWin = openTargets.first(where: { win in
                let agOk = detectedAgent == nil || win.agent == detectedAgent
                let rpOk = detectedRepo == nil || win.repoName.lowercased() == detectedRepo?.lowercased()
                return agOk && rpOk
            }) {
                deliveryMode = "active_window"
                selectedOpenHwnd = exactWin.hwnd
                let label = "\(exactWin.agentLabel) · \(exactWin.repoName.isEmpty ? exactWin.conversationHint : exactWin.repoName)"
                voiceDetectedHint = KaonaL10n.current == .fr
                    ? "✨ Cible détectée dans ta voix : \(label)"
                    : "✨ Voice-detected target: \(label)"
                return
            }
        }

        if let rp = detectedRepo {
            if openTargets.isEmpty {
                deliveryMode = "new_conversation"
            }
            let agLabel = selectedNewAgent == "claude_code" ? "Claude Code" : "Antigravity"
            voiceDetectedHint = KaonaL10n.current == .fr
                ? "✨ Projet détecté dans ta voix : \(agLabel) · \(rp)"
                : "✨ Voice-detected project: \(agLabel) · \(rp)"
        }
    }

    // MARK: - Live PC Target Discovery (LAN + Tailscale Failover)

    private func candidatePcEndpoints() async -> [(base: String, timeout: TimeInterval)] {
        var primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        if primaryBase.isEmpty && tsBase.isEmpty && KaonaIdClient.shared.currentStatus.connected {
            await FlowAudioDaemon.shared.syncAll()
            primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let skipPrivateLan = FlowAudioDaemon.shared.isOnCellularOnly
            && KaonaSharedConfig.keyboardSettings.ecoMobileDataAutoFlushEnabled

        var list: [(base: String, timeout: TimeInterval)] = []
        if !primaryBase.isEmpty && !(skipPrivateLan && FlowAudioDaemon.isPrivateLanEndpoint(primaryBase)) {
            list.append((primaryBase, 2.2))
        }
        if !tsBase.isEmpty && tsBase != primaryBase && !(skipPrivateLan && FlowAudioDaemon.isPrivateLanEndpoint(tsBase)) {
            list.append((tsBase, 3.6))
        }
        return list
    }

    public func refreshPcTargets() async {
        isRefreshingTargets = true
        defer { isRefreshingTargets = false }

        let endpoints = await candidatePcEndpoints()

        guard !endpoints.isEmpty else {
            pcReachable = false
            return
        }

        for ep in endpoints {
            guard let url = URL(string: "\(ep.base)/api/mobile/prompt-architect/targets") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = ep.timeout
            let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/prompt-architect/targets")

            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                pcReachable = true
                pcHostname = (json["hostname"] as? String) ?? "Windows PC"
                pcLocked = (json["locked"] as? Bool) ?? false

                if let openArr = json["open_targets"],
                   let openData = try? JSONSerialization.data(withJSONObject: openArr),
                   let decodedOpen = try? JSONDecoder().decode([KaonaPcOpenTarget].self, from: openData) {
                    self.openTargets = decodedOpen
                    if !decodedOpen.isEmpty {
                        if !decodedOpen.contains(where: { $0.hwnd == selectedOpenHwnd }) {
                            selectedOpenHwnd = decodedOpen.first?.hwnd ?? 0
                        }
                    } else if deliveryMode == "active_window" {
                        deliveryMode = "new_conversation"
                    }
                }

                if let reposArr = json["available_repos"],
                   let reposData = try? JSONSerialization.data(withJSONObject: reposArr),
                   let decodedRepos = try? JSONDecoder().decode([KaonaPcRepoItem].self, from: reposData),
                   !decodedRepos.isEmpty {
                    self.availableRepos = decodedRepos
                    KaonaSharedConfig.sharedDefaults.set(reposData, forKey: cachedReposKey)
                    if !decodedRepos.contains(where: { $0.path == selectedRepoPath }),
                       let firstRepo = decodedRepos.first {
                        selectedRepoName = firstRepo.name
                        selectedRepoPath = firstRepo.path
                    }
                }
                return
            }
        }

        pcReachable = false
    }

    // MARK: - AI Structuring (PC Workspace-Aware First -> Cloud LLM Street Fallback)

    public var currentTargetAgent: String {
        if deliveryMode == "active_window",
           let win = openTargets.first(where: { $0.hwnd == selectedOpenHwnd }) {
            return win.agent
        }
        return selectedNewAgent
    }

    public var currentTargetRepoPath: String {
        if deliveryMode == "active_window",
           let win = openTargets.first(where: { $0.hwnd == selectedOpenHwnd }),
           !win.repoPath.isEmpty {
            return win.repoPath
        }
        return selectedRepoPath
    }

    public var currentTargetHumanSummary: String {
        if deliveryMode == "active_window",
           let win = openTargets.first(where: { $0.hwnd == selectedOpenHwnd }) {
            let repoPart = win.repoName.isEmpty ? win.conversationHint : "\(win.repoName) (\(win.conversationHint))"
            return "\(win.agentLabel) · \(repoPart)"
        }
        let agLabel = selectedNewAgent == "claude_code" ? "Claude Code" : "Antigravity"
        return "🆕 \(agLabel) · \(selectedRepoName)"
    }

    public func generateStructuredPrompt() async {
        commitLivePartialIntoRaw()
        let raw = rawThoughtText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        autoDetectSpokenDestination(from: raw)
        isFormatting = true
        defer { isFormatting = false }

        // 1. Try PC `/api/mobile/prompt-architect/format` first (uses live repo file index + the user's PC dictionary!)
        let endpoints = await candidatePcEndpoints()
        let reqBody: [String: Any] = [
            "raw_text": raw,
            "style": selectedStyle.rawValue,
            "agent": currentTargetAgent,
            "repo_path": currentTargetRepoPath,
            "slash_prefix": selectedSlashPrefix
        ]
        let reqData = try? JSONSerialization.data(withJSONObject: reqBody)

        for ep in endpoints {
            guard let url = URL(string: "\(ep.base)/api/mobile/prompt-architect/format") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = max(6.5, ep.timeout + 4.0)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = reqData
            let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/prompt-architect/format")

            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let promptOut = json["structured_prompt"] as? String,
               !promptOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                structuredPrompt = promptOut.trimmingCharacters(in: .whitespacesAndNewlines)
                let prov = (json["provider"] as? String) ?? "PC Engine"
                lastFormatBadge = "💻 \(prov)"
                pcReachable = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                return
            }
        }

        // 2. Street 4G/5G Direct Cloud LLM Fallback (Groq Llama 3.3 70B or Gemini 2.5 Flash directly from iPhone!)
        if let cloudPrompt = await formatDirectlyViaCloudLLM(raw: raw) {
            var finalOut = cloudPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !selectedSlashPrefix.isEmpty && !finalOut.hasPrefix(selectedSlashPrefix) {
                finalOut = "\(selectedSlashPrefix)\n\n\(finalOut)"
            }
            structuredPrompt = finalOut
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        }

        // 3. Offline Deterministic Fallback (even in subway / airplane mode!)
        var offlineOut = buildOfflineDeterministicPrompt(raw: raw)
        if !selectedSlashPrefix.isEmpty && !offlineOut.hasPrefix(selectedSlashPrefix) {
            offlineOut = "\(selectedSlashPrefix)\n\n\(offlineOut)"
        }
        structuredPrompt = offlineOut
        lastFormatBadge = "📱 Mode Hors-Ligne"
    }

    private func formatDirectlyViaCloudLLM(raw: String) async -> String? {
        let ideLabel = currentTargetAgent == "claude_code" ? "Claude Code" : "Google Antigravity"
        let repoHint = selectedRepoName.isEmpty ? "" : "Projet ciblé : `\(selectedRepoName)`.\n"

        let styleInstruction: String
        switch selectedStyle {
        case .structured:
            styleInstruction = "Structure avec **Contexte & Objectif**, puis **Spécifications & Actions demandées** en tirets (`- `), et **Contraintes** si pertinent."
        case .bugFix:
            styleInstruction = "Structure en **Symptôme observé**, **Contexte**, et **Correctif attendu** en tirets (`- `)."
        case .featureSpec:
            styleInstruction = "Structure en **Objectif**, **Expérience UI/UX**, et **Implémentation technique** en tirets (`- `)."
        case .checklist:
            styleInstruction = "Une phrase de contexte suivie d'une checklist numérotée ou à tirets (`- `) directement actionnable."
        case .concise:
            styleInstruction = "1 à 2 paragraphes denses, fluides et ultra-clairs sans titres superflus."
        }

        let sysPrompt = """
        Tu es le Mode Prompt Architect Mobile de Kaona Flow.
        Transforme ce flux de pensée dicté à l'oral (avec hésitations, retours en arrière ou idées dans le désordre) en un prompt d'ingénierie logicielle d'une clarté chirurgicale pour \(ideLabel).
        \(repoHint)\(styleInstruction)
        Règles strictes :
        - Conserve 100 % des détails techniques, exemples, noms de fonctionnalités et nuances exprimés par l'utilisateur.
        - Fusionne les répétitions et résous les auto-corrections (« en fait plutôt... », « non attends... »).
        - Mets les noms de fichiers, commandes, identifiants et projets entre backticks.
        - Ne réponds JAMAIS au prompt : renvoie UNIQUEMENT le prompt prêt à envoyer dans \(ideLabel), sans phrase d'introduction.
        """

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty, let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 9.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(groqKey)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "model": "llama-3.3-70b-versatile",
                "temperature": 0.15,
                "max_tokens": 1800,
                "messages": [
                    ["role": "system", "content": sysPrompt],
                    ["role": "user", "content": raw]
                ]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any],
               let content = msg["content"] as? String, !content.isEmpty {
                lastFormatBadge = "☁️ Groq 70B (4G/5G)"
                return content
            }
        }

        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !geminiKey.isEmpty {
            for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-2.5-flash"] {
                guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: geminiKey, timeout: 10.0) else { continue }
                var genCfg: [String: Any] = ["temperature": 0.15, "maxOutputTokens": 1800]
                if modelName.hasPrefix("gemini-3") {
                    genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
                }
                let body: [String: Any] = [
                    "systemInstruction": ["parts": [["text": sysPrompt]]],
                    "contents": [["role": "user", "parts": [["text": raw]]]],
                    "generationConfig": genCfg
                ]
                req.httpBody = try? JSONSerialization.data(withJSONObject: body)
                guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                      let http = resp as? HTTPURLResponse else {
                    continue
                }
                if http.statusCode == 401 || http.statusCode == 402 || http.statusCode == 403 {
                    break
                }
                if http.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let cands = json["candidates"] as? [[String: Any]],
                   let content = cands.first?["content"] as? [String: Any],
                   let parts = content["parts"] as? [[String: Any]],
                   let txt = parts.first?["text"] as? String, !txt.isEmpty {
                    lastFormatBadge = "✨ Gemini Flash (4G/5G)"
                    return txt
                }
            }
        }
        return nil
    }

    private func buildOfflineDeterministicPrompt(raw: String) -> String {
        let sentences = raw
            .components(separatedBy: CharacterSet(charactersIn: ".!?;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard sentences.count > 1 else { return raw }
        var lines = ["**Contexte & Objectif**", sentences[0] + ".", "", "**Actions demandées**"]
        for s in sentences.dropFirst() {
            lines.append("- \(s).")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Direct PC Injection + Street Offline Queue

    public func deliverToPc(autoSubmit: Bool) async {
        var textToSend = structuredPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if textToSend.isEmpty {
            await generateStructuredPrompt()
            textToSend = structuredPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !textToSend.isEmpty else { return }

        isInjecting = true
        defer { isInjecting = false }

        let targetAgent = currentTargetAgent
        let targetRepoPath = currentTargetRepoPath
        let targetRepoName: String = {
            if deliveryMode == "active_window",
               let win = openTargets.first(where: { $0.hwnd == selectedOpenHwnd }),
               !win.repoName.isEmpty {
                return win.repoName
            }
            return selectedRepoName
        }()

        let endpoints = await candidatePcEndpoints()
        let payload: [String: Any] = [
            "prompt_text": textToSend,
            "target_hwnd": deliveryMode == "active_window" ? selectedOpenHwnd : 0,
            "agent": targetAgent,
            "repo_path": targetRepoPath,
            "delivery_mode": deliveryMode,
            "auto_submit": autoSubmit,
            "slash_prefix": selectedSlashPrefix,
            "source": "Prompt Architect Mobile (iPhone)"
        ]
        let payloadData = try? JSONSerialization.data(withJSONObject: payload)

        for ep in endpoints {
            guard let url = URL(string: "\(ep.base)/api/mobile/prompt-architect/inject") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = deliveryMode == "new_conversation" ? 8.5 : 4.5
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = payloadData
            let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/prompt-architect/inject")

            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let okVal = (json["ok"] as? Bool) ?? true
                let msg = (json["message"] as? String) ?? "Prompt transmis au PC !"
                statusIsSuccess = okVal
                statusBanner = msg
                pcReachable = true
                UINotificationFeedbackGenerator().notificationOccurred(okVal ? .success : .warning)
                await refreshPcTargets()
                return
            }
        }

        // Street Offline Mode: queue safely so the user can flush 100% of street prompts in 1 tap once back on the home network!
        let queued = KaonaQueuedArchitectPrompt(
            promptText: textToSend,
            agent: targetAgent,
            repoName: targetRepoName,
            repoPath: targetRepoPath,
            deliveryMode: deliveryMode,
            autoSubmit: autoSubmit,
            slashPrefix: selectedSlashPrefix
        )
        queuedPrompts.insert(queued, at: 0)
        persistQueue()
        UIPasteboard.general.string = textToSend
        statusIsSuccess = true
        statusBanner = KaonaL10n.current == .fr
            ? "📦 PC hors de portée (mode rue) : prompt gardé en file d’attente (\(targetAgent == "claude_code" ? "Claude Code" : "Antigravity") · \(targetRepoName)) + copié dans ton presse-papiers !"
            : "📦 PC unreachable (street mode): prompt saved to queue (\(targetRepoName)) + copied to clipboard!"
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @discardableResult
    public func flushQueuedPrompts() async -> Int {
        guard !queuedPrompts.isEmpty else { return 0 }
        isInjecting = true
        defer { isInjecting = false }

        let endpoints = await candidatePcEndpoints()
        guard !endpoints.isEmpty else { return 0 }

        var remaining: [KaonaQueuedArchitectPrompt] = []
        var sentCount = 0

        for item in queuedPrompts.reversed() {
            var delivered = false
            let payload: [String: Any] = [
                "prompt_text": item.promptText,
                "target_hwnd": 0,
                "agent": item.agent,
                "repo_path": item.repoPath,
                "delivery_mode": item.deliveryMode,
                "auto_submit": item.autoSubmit,
                "slash_prefix": item.slashPrefix,
                "source": "Prompt Architect Auto-Flush (iPhone)"
            ]
            let payloadData = try? JSONSerialization.data(withJSONObject: payload)

            for ep in endpoints {
                guard let url = URL(string: "\(ep.base)/api/mobile/prompt-architect/inject") else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 7.0
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = payloadData
                let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/prompt-architect/inject")

                if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode),
                   KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce) {
                    delivered = true
                    sentCount += 1
                    break
                }
            }
            if !delivered {
                remaining.insert(item, at: 0)
            }
        }

        queuedPrompts = remaining
        persistQueue()
        if sentCount > 0 {
            statusIsSuccess = true
            statusBanner = KaonaL10n.current == .fr
                ? "🚀 \(sentCount) prompt(s) en attente injecté(s) sur ton PC !"
                : "🚀 Injected \(sentCount) queued prompt(s) onto your PC!"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        return sentCount
    }

    public func removeQueuedPrompt(_ id: String) {
        queuedPrompts.removeAll { $0.id == id }
        persistQueue()
    }

    private func persistQueue() {
        if let data = try? JSONEncoder().encode(queuedPrompts) {
            KaonaSharedConfig.sharedDefaults.set(data, forKey: queuedPromptsKey)
        }
    }
}

// MARK: - SwiftUI Sheet / Studio View

public struct KaonaPromptArchitectSheetView: View {
    @ObservedObject var coord = KaonaPromptArchitectCoordinator.shared
    @Environment(\.dismiss) private var dismiss

    private let lang = KaonaL10n.current
    private let bgDark = Color(red: 0.055, green: 0.062, blue: 0.095)
    private let cardFill = Color.white.opacity(0.06)
    private let accentPurple = Color(red: 0.68, green: 0.52, blue: 1.0)
    private let accentMint = Color(red: 0.38, green: 0.88, blue: 0.78)
    private let claudeAmber = Color(red: 0.95, green: 0.58, blue: 0.28)

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                bgDark.ignoresSafeArea()

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        headerConnectionBanner
                        if !coord.queuedPrompts.isEmpty {
                            streetQueueCard
                        }
                        freeThoughtRecorderCard
                        destinationPickerCard
                        styleAndSlashBar
                        structuredPromptPreviewCard
                        deliveryButtonsSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle(lang == .fr ? "Prompt Architect → PC" : "Prompt Architect → PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !coord.rawThoughtText.isEmpty || !coord.structuredPrompt.isEmpty {
                        Button(lang == .fr ? "Vider" : "Clear") {
                            coord.clearAll()
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(lang == .fr ? "Fermer" : "Done") {
                        if coord.isRecording {
                            coord.pauseThoughtCapture()
                        }
                        dismiss()
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(accentMint)
                }
            }
            .task {
                await coord.refreshPcTargets()
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: 1. PC Connection Status Pill

    private var headerConnectionBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(coord.pcReachable ? (coord.pcLocked ? Color.orange : Color.green) : Color.orange.opacity(0.85))
                .frame(width: 8.5, height: 8.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    coord.pcReachable
                        ? (coord.pcLocked
                            ? (lang == .fr ? "PC \(coord.pcHostname) connecté (écran verrouillé)" : "PC \(coord.pcHostname) connected (locked)")
                            : (lang == .fr ? "Relié en direct à \(coord.pcHostname)" : "Live connected to \(coord.pcHostname)"))
                        : (lang == .fr ? "Mode Rue / 4G-5G (mise en file d’attente auto)" : "Street Mode / 4G-5G (auto-queue ready)")
                )
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white)

                Text(
                    lang == .fr
                        ? "Parle librement sans te presser : les pauses de réflexion ne coupent jamais le micro."
                        : "Speak freely at your own pace: thinking pauses never cut off the mic."
                )
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.60))
            }

            Spacer()

            Button(action: {
                Task { await coord.refreshPcTargets() }
            }) {
                if coord.isRefreshingTargets {
                    ProgressView().scaleEffect(0.75).tint(.white)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
                )
        )
    }

    // MARK: 2. Street Offline Queue Banner

    private var streetQueueCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    lang == .fr
                        ? "\(coord.queuedPrompts.count) prompt(s) dicté(s) dans la rue en attente"
                        : "\(coord.queuedPrompts.count) street prompt(s) queued for PC",
                    systemImage: "tray.full.fill"
                )
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(claudeAmber)

                Spacer()

                if coord.pcReachable {
                    Button(action: {
                        Task { await coord.flushQueuedPrompts() }
                    }) {
                        Text(lang == .fr ? "⚡ Envoyer au PC" : "⚡ Flush to PC")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(accentMint))
                    }
                    .buttonStyle(.plain)
                }
            }

            ForEach(coord.queuedPrompts.prefix(3)) { item in
                HStack(spacing: 8) {
                    Text(item.agent == "claude_code" ? "🟠" : "🟣")
                        .font(.system(size: 12))
                    Text("\(item.repoName) · \(item.createdAt)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                    Text(item.promptText.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                    Spacer()
                    Button(action: { coord.removeQueuedPrompt(item.id) }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(claudeAmber.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(claudeAmber.opacity(0.32), lineWidth: 0.9)
                )
        )
    }

    // MARK: 3. Continuous Free-Thought Voice Capture Card

    private var freeThoughtRecorderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    lang == .fr ? "1. Flux de pensée libre (voix ou texte)" : "1. Stream of Consciousness",
                    systemImage: "waveform.and.mic"
                )
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white.opacity(0.92))

                Spacer()

                if coord.isRecording || coord.elapsedSeconds > 0 {
                    Text(String(format: "%02d:%02d", coord.elapsedSeconds / 60, coord.elapsedSeconds % 60))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(coord.isRecording ? Color.red.opacity(0.95) : .white.opacity(0.55))
                }
            }

            HStack(spacing: 10) {
                if coord.isRecording {
                    Button(action: { coord.pauseThoughtCapture() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "pause.fill")
                            Text(lang == .fr ? "Pause réflexion" : "Pause")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Button(action: { coord.stopAndStructureThought() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text(lang == .fr ? "Terminer & Structurer" : "Finish & Structure")
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(LinearGradient(colors: [accentPurple, Color(red: 0.44, green: 0.32, blue: 0.92)], startPoint: .leading, endPoint: .trailing))
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: { coord.startContinuousThoughtCapture() }) {
                        HStack(spacing: 8) {
                            Image(systemName: coord.isPaused ? "mic.badge.plus" : "mic.fill")
                                .font(.system(size: 15, weight: .bold))
                            Text(
                                coord.isPaused
                                    ? (lang == .fr ? "Reprendre mon flux de pensée" : "Resume speaking")
                                    : (coord.rawThoughtText.isEmpty
                                        ? (lang == .fr ? "Démarrer le flux de pensée libre" : "Start stream of consciousness")
                                        : (lang == .fr ? "Continuer à parler à la suite" : "Continue speaking"))
                            )
                            .font(.system(size: 13.5, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(LinearGradient(colors: [Color(red: 0.85, green: 0.24, blue: 0.28), accentPurple], startPoint: .leading, endPoint: .trailing))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if coord.isRecording && !coord.liveSegmentPartial.isEmpty {
                Text(coord.combinedLiveTranscript)
                    .font(.system(size: 13.5))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.28)))
            } else {
                TextEditor(text: $coord.rawThoughtText)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 13.5))
                    .foregroundColor(.white)
                    .frame(minHeight: 74, maxHeight: 135)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.28)))
                    .overlay(alignment: .topLeading) {
                        if coord.rawThoughtText.isEmpty {
                            Text(
                                lang == .fr
                                    ? "Ex : « Dans Claude Code sur kaona-flow, j’aimerais ajouter un filtre de recherche et corriger le tri… »"
                                    : "E.g., “In Antigravity on kaona-flow, fix the emoji search bar and add Google Calendar…”"
                            )
                            .font(.system(size: 12.5))
                            .foregroundColor(.white.opacity(0.34))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 13)
                            .allowsHitTesting(false)
                        }
                    }
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(coord.isRecording ? Color.red.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    // MARK: 4. Crystal-Clear Destination Picker ("Dans quelle conversation ça atterrit ?")

    private var destinationPickerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    lang == .fr ? "2. Dans quelle conversation ça atterrit ?" : "2. Where does this prompt land?",
                    systemImage: "arrow.up.right.Bottomleft.rectangle.fill"
                )
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white.opacity(0.92))

                Spacer()
            }

            if !coord.voiceDetectedHint.isEmpty {
                Text(coord.voiceDetectedHint)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(accentMint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(accentMint.opacity(0.14)))
            }

            // Segmented Switch: Existing Open Window vs Brand-New Conversation in Repo
            HStack(spacing: 6) {
                Button(action: {
                    coord.deliveryMode = "active_window"
                    if coord.selectedOpenHwnd == 0, let first = coord.openTargets.first {
                        coord.selectedOpenHwnd = first.hwnd
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(
                            lang == .fr
                                ? "Fenêtre ouverte (\(coord.openTargets.count))"
                                : "Open Window (\(coord.openTargets.count))"
                        )
                        .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(coord.deliveryMode == "active_window" ? .black : .white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(coord.deliveryMode == "active_window" ? accentMint : Color.white.opacity(0.07))
                    )
                }
                .buttonStyle(.plain)

                Button(action: {
                    coord.deliveryMode = "new_conversation"
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.bubble.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(lang == .fr ? "Nouvelle conv. projet" : "New Project Thread")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(coord.deliveryMode == "new_conversation" ? .black : .white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(coord.deliveryMode == "new_conversation" ? accentMint : Color.white.opacity(0.07))
                    )
                }
                .buttonStyle(.plain)
            }

            if coord.deliveryMode == "active_window" {
                if coord.openTargets.isEmpty {
                    Text(
                        coord.pcReachable
                            ? (lang == .fr
                                ? "Aucune fenêtre Antigravity ou Claude Code ouverte détectée. Bascule sur « Nouvelle conv. projet » pour en ouvrir une propre !"
                                : "No open Antigravity or Claude Code window detected. Switch to 'New Project Thread' to launch one!")
                            : (lang == .fr
                                ? "En déplacement : choisis « Nouvelle conv. projet » pour cibler le repo exact (ex. kaona-flow) dès ton retour !"
                                : "Out & about: pick 'New Project Thread' to target the exact repo when your PC reconnects!")
                    )
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.62))
                    .padding(.vertical, 4)
                } else {
                    VStack(spacing: 7) {
                        ForEach(coord.openTargets) { win in
                            let selected = coord.selectedOpenHwnd == win.hwnd
                            let badgeColor: Color = win.agent == "claude_code" ? claudeAmber : accentPurple
                            Button(action: {
                                UISelectionFeedbackGenerator().selectionChanged()
                                coord.selectedOpenHwnd = win.hwnd
                            }) {
                                HStack(spacing: 10) {
                                    Text(win.agent == "claude_code" ? "🟠" : (win.agent == "antigravity" ? "🟣" : "🔵"))
                                        .font(.system(size: 16))

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(win.agentLabel)
                                                .font(.system(size: 12.5, weight: .bold))
                                                .foregroundColor(badgeColor)
                                            if !win.repoName.isEmpty {
                                                Text("· \(win.repoName)")
                                                    .font(.system(size: 13, weight: .bold))
                                                    .foregroundColor(.white)
                                            }
                                            if win.isForeground {
                                                Text(lang == .fr ? "1er plan" : "Active")
                                                    .font(.system(size: 9.5, weight: .bold))
                                                    .foregroundColor(.green)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.green.opacity(0.16)))
                                            }
                                        }
                                        Text(win.conversationHint)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(.white.opacity(0.68))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 17))
                                        .foregroundColor(selected ? accentMint : .white.opacity(0.28))
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(selected ? badgeColor.opacity(0.16) : Color.black.opacity(0.24))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(selected ? accentMint.opacity(0.85) : Color.white.opacity(0.07), lineWidth: selected ? 1.2 : 0.7)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                // Brand-new conversation in chosen Agent + Repository
                HStack(spacing: 8) {
                    ForEach([("antigravity", "🟣 Antigravity"), ("claude_code", "🟠 Claude Code")], id: \.0) { agId, agTitle in
                        let isSel = coord.selectedNewAgent == agId
                        Button(action: {
                            UISelectionFeedbackGenerator().selectionChanged()
                            coord.selectedNewAgent = agId
                        }) {
                            Text(agTitle)
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSel ? (agId == "claude_code" ? claudeAmber.opacity(0.32) : accentPurple.opacity(0.34)) : Color.black.opacity(0.25))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(isSel ? (agId == "claude_code" ? claudeAmber : accentPurple) : Color.white.opacity(0.08), lineWidth: 1.1)
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(coord.availableRepos) { repo in
                            let isSel = coord.selectedRepoName.lowercased() == repo.name.lowercased()
                            Button(action: {
                                UISelectionFeedbackGenerator().selectionChanged()
                                coord.selectedRepoName = repo.name
                                coord.selectedRepoPath = repo.path
                            }) {
                                Text(repo.name)
                                    .font(.system(size: 12, weight: isSel ? .bold : .medium))
                                    .foregroundColor(isSel ? .black : .white.opacity(0.88))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule()
                                            .fill(isSel ? accentMint : Color.white.opacity(0.08))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                )
        )
    }

    // MARK: 5. Style & Slash Prefix Pills

    private var styleAndSlashBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(KaonaArchitectStyle.allCases) { st in
                        let sel = coord.selectedStyle == st
                        Button(action: {
                            UISelectionFeedbackGenerator().selectionChanged()
                            coord.selectedStyle = st
                            if !coord.rawThoughtText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Task { await coord.generateStructuredPrompt() }
                            }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: st.icon)
                                    .font(.system(size: 11))
                                Text(st.label(lang))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundColor(sel ? .white : .white.opacity(0.72))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(
                                Capsule()
                                    .fill(sel ? accentPurple.opacity(0.42) : Color.white.opacity(0.07))
                                    .overlay(
                                        Capsule().stroke(sel ? accentPurple : Color.clear, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 7) {
                Text("Slash :")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.52))

                ForEach(["", "/plan", "/boost", "/goal"], id: \.self) { slash in
                    let sel = coord.selectedSlashPrefix == slash
                    Button(action: {
                        UISelectionFeedbackGenerator().selectionChanged()
                        coord.selectedSlashPrefix = slash
                    }) {
                        Text(slash.isEmpty ? (lang == .fr ? "Aucun" : "None") : slash)
                            .font(.system(size: 11.5, weight: .semibold, design: slash.isEmpty ? .default : .monospaced))
                            .foregroundColor(sel ? .black : .white.opacity(0.78))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(sel ? accentMint : Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button(action: {
                    Task { await coord.generateStructuredPrompt() }
                }) {
                    HStack(spacing: 4) {
                        if coord.isFormatting {
                            ProgressView().scaleEffect(0.68).tint(.white)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        Text(lang == .fr ? "Structurer" : "Format")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(accentPurple.opacity(0.55)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 6. Editable Structured Prompt Preview

    private var structuredPromptPreviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    lang == .fr ? "3. Prompt structuré prêt à injecter" : "3. Structured Prompt Ready",
                    systemImage: "doc.text.magnifyingglass"
                )
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white.opacity(0.92))

                Spacer()

                if !coord.lastFormatBadge.isEmpty {
                    Text(coord.lastFormatBadge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(accentMint)
                }
            }

            TextEditor(text: $coord.structuredPrompt)
                .scrollContentBackground(.hidden)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(.white)
                .frame(minHeight: 115, maxHeight: 220)
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.black.opacity(0.32)))
                .overlay(alignment: .topLeading) {
                    if coord.structuredPrompt.isEmpty {
                        Text(
                            lang == .fr
                                ? "Le prompt structuré apparaîtra ici automatiquement dès que tu appuies sur « Terminer & Structurer » (modifiable avant envoi)."
                                : "Your structured engineering prompt will appear here automatically (editable before sending)."
                        )
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.34))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                    }
                }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                )
        )
    }

    // MARK: 7. Delivery Action Buttons

    private var deliveryButtonsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("🎯 Destination : \(coord.currentTargetHumanSummary)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accentMint)

            if !coord.statusBanner.isEmpty {
                Text(coord.statusBanner)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(coord.statusIsSuccess ? accentMint : Color.orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill((coord.statusIsSuccess ? accentMint : Color.orange).opacity(0.12))
                    )
            }

            HStack(spacing: 9) {
                Button(action: {
                    Task { await coord.deliverToPc(autoSubmit: false) }
                }) {
                    HStack(spacing: 6) {
                        if coord.isInjecting {
                            ProgressView().scaleEffect(0.75).tint(.black)
                        } else {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.system(size: 13.5, weight: .bold))
                        }
                        Text(lang == .fr ? "Déposer dans la saisie" : "Stage in Input")
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(accentMint))
                }
                .buttonStyle(.plain)
                .disabled(coord.isInjecting || (coord.rawThoughtText.isEmpty && coord.structuredPrompt.isEmpty))

                Button(action: {
                    Task { await coord.deliverToPc(autoSubmit: true) }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(lang == .fr ? "Injecter & Lancer" : "Inject & Run")
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(LinearGradient(colors: [accentPurple, Color(red: 0.45, green: 0.30, blue: 0.94)], startPoint: .leading, endPoint: .trailing))
                    )
                }
                .buttonStyle(.plain)
                .disabled(coord.isInjecting || (coord.rawThoughtText.isEmpty && coord.structuredPrompt.isEmpty))

                Button(action: {
                    let txt = coord.structuredPrompt.isEmpty ? coord.rawThoughtText : coord.structuredPrompt
                    guard !txt.isEmpty else { return }
                    UIPasteboard.general.string = txt
                    coord.statusIsSuccess = true
                    coord.statusBanner = lang == .fr ? "📋 Copié (Presse-papiers universel Apple) !" : "📋 Copied to clipboard!"
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 46, height: 44)
                        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.11)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
