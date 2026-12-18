import UIKit
import SwiftUI
import Combine
import AppIntents

// MARK: - Native UIInputView Subclass (Preserves iOS 18 Variable Translucent Keyboard Blur + System Key Clicks)
public final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }
    public var onHierarchyAppearanceChange: (() -> Void)?

    public var targetKeyboardHeight: CGFloat = 272.0 {
        didSet {
            if abs(oldValue - targetKeyboardHeight) > 0.5 {
                invalidateIntrinsicContentSize()
                setNeedsLayout()
            }
        }
    }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: targetKeyboardHeight)
    }

    public init() {
        super.init(frame: .zero, inputViewStyle: .keyboard)
        self.allowsSelfSizing = true
        self.backgroundColor = .clear
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.onHierarchyAppearanceChange?()
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.allowsSelfSizing = true
        self.backgroundColor = .clear
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.onHierarchyAppearanceChange?()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        onHierarchyAppearanceChange?()
    }
}

// MARK: - Shared Keyboard Enums
public enum AppleKeyboardPage: Equatable {
    case letters
    case numbers      // "123"
    case symbols      // "#+="
    case emoji        // Apple 5-Row Horizontal Emoji Keyboard
    case aiAssistant  // ✨ In-Keyboard AI Rewrite & 1-Tap Smart Reply Drawer
    case clipboard    // 📋 Smart Clipboard History (15 Text + Images) & Face ID Express Vault
    case pogoKeywords // 🔴⚪ Pokémon GO Search Studio (PogoSphere)
}

public enum AppleShiftMode: Equatable {
    case lower
    case shift
    case capsLock
}

// MARK: - Zero-Jank Session Coordinator (Isolates Top Bar State & Voice IPC From 120Hz Key Canvas)
@MainActor
public final class KeyboardSessionCoordinator: ObservableObject {
    @Published public var page: AppleKeyboardPage = .letters {
        didSet {
            if page != .emoji && isSearchingEmoji {
                isSearchingEmoji = false
                emojiSearchQuery = ""
                emojiSearchCanvasPage = .letters
            }
        }
    }
    @Published public var isSearchingEmoji: Bool = false {
        didSet {
            if isSearchingEmoji {
                emojiSearchCanvasPage = .letters
                canvasView?.page = .letters
                canvasView?.syncAutoShiftFromEngine()
            } else {
                emojiSearchCanvasPage = .letters
            }
        }
    }
    @Published public var emojiSearchQuery: String = ""
    @Published public var emojiSearchCanvasPage: AppleKeyboardPage = .letters
    @Published public var quickTypeSlots: [QuickTypeSlot] = []
    @Published public var showPredictionsBar: Bool = true
    @Published public var smartReplyBarEnabled: Bool = true
    @Published public var isDark: Bool = true
    private var lastHostKeyboardAppearance: UIKeyboardAppearance = .default
    private var lastHostTraitStyle: UIUserInterfaceStyle = .unspecified
    private var lastSwiftUIColorSchemeIsDark: Bool? = nil
    public var onApplyControllerOverrideStyle: ((UIUserInterfaceStyle) -> Void)?
    public var onRequestHostAppearanceResync: (() -> Void)?

    // Localization & Physical Layout
    @Published public var uiLanguage: KaonaUILanguage = KaonaL10n.current
    @Published public var physicalLayout: KaonaPhysicalLayout = KaonaL10n.currentLayout

    // Host Text Field Traits
    @Published public var returnKeyLabel: String = KaonaL10n.returnDefaultLabel()
    @Published public var isReturnActionBlue: Bool = false
    @Published public var isReturnEnabled: Bool = true
    @Published public var isDefaultReturnIcon: Bool = true
    private var currentReturnKeyType: UIReturnKeyType = .default
    /// True in a password or one-time-code field (`isSecureTextEntry`, or
    /// `textContentType` .password / .newPassword / .oneTimeCode), see
    /// `KaonaSharedConfig.isSensitiveInputField`. No history, auto-learn, context or voice edit there.
    public var currentIsSecureField: Bool = false
    /// Reads the host field's traits now, without waiting for the next `textDidChange`.
    public var proxyIsSensitiveField: (() -> Bool)?
    /// The cached value or the live one: true as soon as either says the field is sensitive.
    public var isSensitiveFieldNow: Bool {
        currentIsSecureField || (proxyIsSensitiveField?() ?? false)
    }
    public var currentIsAutocorrectDisabledByHost: Bool = false
    public var currentIsTechnicalContentType: Bool = false
    private var lastLocalKeystrokeTime: CFTimeInterval = 0

    public func markLocalKeystroke() {
        lastLocalKeystrokeTime = CACurrentMediaTime()
        if !isApplyingProgrammaticStreamDiff {
            invalidateQuickRephraseOnManualTyping()
        }
    }

    /// True when Auto-Correction should actively apply on Space/punctuation in the current field.
    /// Deliberately ignores `currentIsAutocorrectDisabledByHost` (`proxy.autocorrectionType == .no`) on `.default` prose fields
    /// because rich-text / WebView / ProseMirror composers (Claude iOS, Discord, Slack, Notion) set `.no` to suppress WebKit's
    /// spellcheck underline while users still expect native keyboard auto-correction. Only password/credential/URL/email/numeric
    /// fields or active Pokémon GO search mode disable auto-correction.
    public var isAutoCorrectActiveInCurrentField: Bool {
        guard settings.autoCorrectEnabled,
              !currentIsSecureField,
              !isPogoBarActive,
              !currentIsTechnicalContentType else {
            return false
        }
        switch currentKeyboardType {
        case .URL, .emailAddress, .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .namePhonePad, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    // Pokémon GO (PogoSphere) App-Aware Search Mode State — off until a PogoSphere profile is chosen in Settings
    @Published public var isPogoAuthorized: Bool = KaonaSharedConfig.isPokemonGoAuthorizedUser
    @Published public var isSyncingPogoProfile: Bool = false
    @Published public var isPogoBarActive: Bool = false
    @Published public var isLikelyPogoField: Bool = false
    @Published public var pogoSuggestions: [KaonaPogoChip] = []
    @Published public var pogoSelectedCategory: KaonaPogoCategory = .myProfile
    private var userManuallyDismissedPogoBar: Bool = false
    private var userManuallyEnabledPogoBar: Bool = false

    // Voice Daemon State (Updated ONLY on actual change — zero SwiftUI churn when idle!)
    @Published public var voiceState: String = "idle"
    @Published public var isVoiceEditMode: Bool = false
    @Published public var bars: [Double] = Array(repeating: 0.09, count: 16)
    @Published public var livePartial: String = ""
    @Published public var isDaemonReadyForBackgroundStart: Bool = KaonaSharedConfig.isFlowDaemonReadyForBackgroundStart
    @Published public var isDirectKeyboardDictationActive: Bool = false
    @Published public var directKeyboardMicBlockedByOS: Bool = false
    private let directMicEngine = KaonaDirectKeyboardDictationEngine()

    // v3.4: Style Profile + Synced Kaona ID Styles + Direct Voice Edit Undo + In-Keyboard Memory Q&A
    @Published public var selectedStyleProfile: KaonaStyleProfile = KaonaSharedConfig.keyboardSettings.defaultStyleProfile
    @Published public var syncedStyleProfiles: [KaonaSyncedStyleProfile] = KaonaSharedConfig.syncedStyleProfiles
    @Published public var selectedCustomStyleId: String = KaonaSharedConfig.keyboardSettings.selectedCustomStyleId
    @Published public var detectedHostStyleHint: String = "personal"
    @Published public var showTopBarUndo: Bool = false
    @Published public var isMemorySubmodeInAI: Bool = false
    @Published public var isQueryingMemoryInKB: Bool = false
    @Published public var memoryAnswerInKB: KaonaMemoryAnswer? = nil
    private var topBarUndoDismissTask: Task<Void, Never>? = nil

    // v3.6 / v3.7: Real-Time Live Field Dictation (NFC LCP Diff) + Retroactive Time-Machine
    @Published public var liveFieldStreamingEnabled: Bool = KaonaSharedConfig.keyboardSettings.liveFieldStreamingDictation
    @Published public var daemonTimeMachineSeconds: Int = KaonaSharedConfig.timeMachineBufferedSecShared
    private var isLiveFieldStreamActive: Bool = false
    private var liveStreamLeadingSep: String = ""
    private var liveStreamCapFirst: Bool = true
    private var liveStreamedTextInField: String = ""
    private var lastFinalizedLiveStreamAt: TimeInterval = 0
    private var lastFinalizedLiveStreamText: String = ""
    private var preDictationBeforeContext: String = ""
    private var isApplyingProgrammaticStreamDiff: Bool = false
    private var suppressStreamEchoUntil: CFTimeInterval = 0
    private var lastSeenCancelSeq: Int = KaonaSharedConfig.sharedDefaults.integer(forKey: "kaona_cancel_seq")
    private var cachedPogoHostActive: Bool = false
    private var quickTypeCoalesceWorkItem: DispatchWorkItem? = nil

    // v3.7: 1-Tap Top-Bar Quick Rephrase Pill (`🔄 Reformuler` -> `#1/4`..`#4/4` + `↶` 0ms Undo)
    @Published public var quickRephraseVariants: [String] = []
    @Published public var quickRephraseIndex: Int = 0
    @Published public var isGeneratingQuickRephrase: Bool = false
    @Published public var quickRephraseActiveText: String = ""
    @Published public var isQuickRephraseArmed: Bool = false
    @Published public var hasSelectedTextForRephrase: Bool = false
    private var quickRephraseUsesSelectionOnFirstSwap: Bool = false
    private var quickRephraseGenerationId: UUID = UUID()
    private var quickRephraseExpiryTask: Task<Void, Never>? = nil

    // In-Keyboard AI Assistant State
    @Published public var isRunningAI: Bool = false
    @Published public var isAIDrawerExpanded: Bool = false
    @Published public var showFullConvContextInAI: Bool = false
    @Published public var showFullDraftInAI: Bool = false
    @Published public var smartReplyItems: [String] = []
    @Published public var aiStatusHint: String = ""
    @Published public var aiAppliedBadge: String = ""
    @Published public var aiDraftPreview: String = ""
    @Published public var aiSelectedText: String = ""
    @Published public var aiTreatSelectionAsIncoming: Bool = false
    @Published public var aiConversationPreview: String = ""
    @Published public var aiConversationSource: String = "" // "screen" | "clipboard" | "mail" | "selection" | ""
    @Published public var aiUndoSnapshot: String? = nil
    @Published public var clipboardPreview: String = ""
    @Published public var isOCRRunningInKB: Bool = false
    private var lastProcessedPasteboardImageChangeCount: Int = -1
    private var aiAsyncHydrateTask: Task<Void, Never>? = nil
    @Published public var agentToastBanner: String = ""
    @Published public var autoLearnCandidate: KaonaAutoLearnCandidate? = nil
    private var agentToastDismissTask: Task<Void, Never>? = nil
    private var preDictationPrefixLen: Int = 0
    /// What was last inserted, the base of the 45 s auto-learn window. Never kept when it
    /// went into a password or one-time-code field, so it cannot be learned from a later field.
    private var lastInjectedSnapshotStorage: String = ""
    private var lastInjectedSnapshot: String {
        get { lastInjectedSnapshotStorage }
        set { lastInjectedSnapshotStorage = (newValue.isEmpty || isSensitiveFieldNow) ? "" : newValue }
    }
    private var lastInjectedAt: Date = .distantPast
    private var dismissedAutoLearnOriginals: Set<String> = []
    private var autoLearnEvalTask: Task<Void, Never>? = nil
    private var autoLearnDismissTask: Task<Void, Never>? = nil

    public let typingEngine = KaonaFrenchTypingEngine()
    public var settings: KaonaKeyboardSettings = KaonaSharedConfig.keyboardSettings
    public var currentAutocapType: UITextAutocapitalizationType = .sentences
    public var currentKeyboardType: UIKeyboardType = .default

    public weak var canvasView: AppleUIKitKeyboardCanvas?
    public var detectedLiveHostAppId: String? = nil

    public var coldStartDictationURL: URL {
        if isPogoBarActive || isLikelyPogoField {
            return URL(string: "kaonaspeech://start-flow-session?autohop=1&host=pokemongo")!
        }
        if let liveHost = detectedLiveHostAppId, !liveHost.isEmpty,
           let encoded = liveHost.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: "kaonaspeech://start-flow-session?autohop=1&host=\(encoded)")!
        }
        if let recent = KaonaSharedConfig.recentForegroundHostAppId(maxAgeSeconds: 600.0), !recent.isEmpty,
           let encoded = recent.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: "kaonaspeech://start-flow-session?autohop=1&host=\(encoded)")!
        }
        let pref = settings.preferredReturnAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pref.isEmpty, let encoded = pref.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: "kaonaspeech://start-flow-session?autohop=1&host=\(encoded)")!
        }
        return URL(string: "kaonaspeech://start-flow-session?autohop=1")!
    }

    public var availableReturnHostApps: [KaonaHostAppTarget] {
        let ids = KaonaSharedConfig.installedHostAppIds
        let mapped = ids.compactMap { KaonaHostAppTarget.target(for: $0) }
        return mapped.isEmpty ? Array(KaonaHostAppTarget.catalog.prefix(10)) : mapped
    }

    public func selectReturnHostAppFromKeyboard(_ appId: String, triggerDictation: Bool = false) {
        fireSelectionHaptic()
        var next = KaonaSharedConfig.keyboardSettings
        next.preferredReturnAppId = appId
        KaonaSharedConfig.keyboardSettings = next
        settings = next
        if !appId.isEmpty {
            KaonaSharedConfig.recordForegroundHostApp(id: appId)
            KaonaSharedConfig.lastReturnedHostAppId = appId
        } else {
            KaonaSharedConfig.clearTrackedForegroundHostApp()
        }
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        if triggerDictation {
            if isDaemonReadyForBackgroundStart {
                triggerVoiceAction(endpoint: "/start")
            } else {
                startDirectInKeyboardDictation()
            }
        }
    }
    public var swiftUIOpenURL: ((URL) -> Void)?
    public var proxyInsertText: ((String) -> Void)?
    public var proxyDeleteBackward: (() -> Void)?
    public var proxyMoveCursor: ((Int) -> Void)?
    public var proxyReadContext: (() -> (String?, String?))?
    public var proxyReadSelectedText: (() -> String?)?
    // v3.9: Smart Clipboard History (15 Text + Images + Pinned) & Face ID Express Vault
    @Published public var clipboardItems: [KaonaClipboardItem] = []
    @Published public var clipboardThumbnails: [String: UIImage] = [:]
    @Published public var vaultItems: [KaonaVaultItem] = []
    @Published public var clipboardDrawerTab: Int = 0 // 0 = Récents, 1 = Épinglés, 2 = Coffre
    @Published public var isVaultUnlockedInKB: Bool = false
    @Published public var isAuthenticatingVaultInKB: Bool = false
    @Published public var hasPendingClipboardCaptureDot: Bool = false
    @Published public var clipboardStatusToast: String = ""
    private var clipboardToastDismissTask: Task<Void, Never>? = nil

    public var vaultUnlockAppURL: URL {
        if let liveHost = detectedLiveHostAppId, !liveHost.isEmpty,
           let encoded = liveHost.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: "kaonaspeech://unlock-vault?autohop=1&host=\(encoded)")!
        }
        return URL(string: "kaonaspeech://unlock-vault?autohop=1")!
    }

    public var proxyOpenMainApp: (() -> Void)?
    /// The keyboard's own view (hosts the hidden capture web view) and its Full Access state.
    public var proxyDirectCaptureHostView: (() -> UIView?)?
    public var proxyHasFullAccess: (() -> Bool)?
    private var isDirectDictationFinalizing: Bool = false
    private var lastDirectFallbackMessage: String = ""
    private var lastDirectFallbackAt: Date = .distantPast
    private var didCheckPersistedDirectFallback: Bool = false
    public var proxyOpenCustomURL: ((URL) -> Void)?
    public var proxyAdvanceInputMode: (() -> Void)?
    public var needsInputModeSwitchKey: Bool = false

    private var isPollingInFlight: Bool = false
    private var lastActionTimestamp: Date = .distantPast
    private var lastDeliveredInjectionId: String = ""
    private var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0
    private var pasteboardObserver: NSObjectProtocol?

    private static let ipcSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 0.85
        cfg.timeoutIntervalForResource = 1.3
        return URLSession(configuration: cfg)
    }()

    private let fallbackLightHaptic = UIImpactFeedbackGenerator(style: .light)
    private let fallbackMediumHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let fallbackSelectionHaptic = UISelectionFeedbackGenerator()

    public init() {
        reloadSettings()
        registerDarwinListeners()
        typingEngine.onAutoCorrectRevertedCandidate = { [weak self] revertedWord in
            Task { @MainActor [weak self] in
                self?.proposeManualDictionaryLearn(word: revertedWord)
            }
        }
        directMicEngine.onSpectrumBars = { [weak self] nextBars in
            guard let self = self, self.isDirectKeyboardDictationActive, self.voiceState == "listening" else { return }
            self.bars = nextBars
        }
        directMicEngine.onLivePartial = { [weak self] partial in
            guard let self = self, self.isDirectKeyboardDictationActive, self.voiceState == "listening" else { return }
            if self.livePartial != partial {
                self.livePartial = partial
            }
            self.applyLivePartialToHostField(partial)
        }
        directMicEngine.onCaptureStarted = { [weak self] in
            guard let self = self, self.isDirectKeyboardDictationActive else { return }
            // The microphone is open: this tick tells the user they can speak.
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.directKeyboardMicBlockedByOS = false
            self.bars = Array(repeating: 0.12, count: 16)
            self.noteDirectDictationDiag("capture_started " + self.directMicEngine.lastCaptureDescription)
        }
        directMicEngine.onStartFailed = { [weak self] reason in
            guard let self = self, self.isDirectKeyboardDictationActive else { return }
            self.isDirectKeyboardDictationActive = false
            self.rollbackLiveFieldStreamIfNeeded()
            self.voiceState = "idle"
            self.livePartial = ""
            self.bars = Array(repeating: 0.09, count: 16)
            self.fallBackToAppDictation(reason: reason)
        }
        directMicEngine.onCaptureEndedUnexpectedly = { [weak self] reason in
            guard let self = self, self.isDirectKeyboardDictationActive else { return }
            self.noteDirectDictationDiag("ended_early: " + reason)
            self.stopDirectInKeyboardDictation(insertRawOnly: false)
        }
    }

    public func proposeManualDictionaryLearn(word rawWord: String) {
        let cleaned = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentIsSecureField,
              !isPogoBarActive,
              cleaned.count >= 2,
              !dismissedAutoLearnOriginals.contains(cleaned.lowercased()) else {
            return
        }
        let cand = KaonaAutoLearnCandidate(original: cleaned, corrected: cleaned)
        if autoLearnCandidate != cand {
            autoLearnCandidate = cand
            autoLearnDismissTask?.cancel()
            autoLearnDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 14_000_000_000)
                guard !Task.isCancelled else { return }
                if self?.autoLearnCandidate == cand {
                    self?.autoLearnCandidate = nil
                }
            }
        }
    }

    public func fireKeyHaptic() {
        guard settings.hapticFeedbackEnabled else { return }
        if let cv = canvasView {
            cv.fireLightKeyHaptic()
        } else {
            switch settings.hapticStrength {
            case "strong":
                fallbackMediumHaptic.impactOccurred(intensity: 0.95)
                fallbackMediumHaptic.prepare()
            case "medium":
                fallbackLightHaptic.impactOccurred(intensity: 0.82)
                fallbackLightHaptic.prepare()
            default:
                fallbackLightHaptic.impactOccurred(intensity: 0.45)
                fallbackLightHaptic.prepare()
            }
        }
    }

    public func fireSelectionHaptic() {
        guard settings.hapticFeedbackEnabled else { return }
        fallbackSelectionHaptic.selectionChanged()
        fallbackSelectionHaptic.prepare()
    }

    public func fireMediumHaptic() {
        guard settings.hapticFeedbackEnabled else { return }
        fallbackMediumHaptic.impactOccurred()
        fallbackMediumHaptic.prepare()
    }

    public func hapticShortLabel(for lang: KaonaUILanguage) -> String {
        guard settings.hapticFeedbackEnabled else {
            return lang == .fr ? "Vibrations : Off" : "Haptics: Off"
        }
        switch settings.hapticStrength {
        case "strong":
            return lang == .fr ? "Vibrations : Franc" : "Haptics: Strong"
        case "medium":
            return lang == .fr ? "Vibrations : Moyen" : "Haptics: Medium"
        default:
            return lang == .fr ? "Vibrations : Léger" : "Haptics: Light"
        }
    }

    public func cycleHapticsFromKeyboard() {
        var next = KaonaSharedConfig.keyboardSettings
        if !next.hapticFeedbackEnabled {
            next.hapticFeedbackEnabled = true
            next.hapticStrength = "light"
        } else {
            switch next.hapticStrength {
            case "light":
                next.hapticStrength = "medium"
            case "medium":
                next.hapticStrength = "strong"
            default:
                next.hapticFeedbackEnabled = false
                next.hapticStrength = "light"
            }
        }
        KaonaSharedConfig.keyboardSettings = next
        settings = next
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        canvasView?.hapticsEnabled = next.hapticFeedbackEnabled
        canvasView?.hapticStrength = next.hapticStrength
        if next.hapticFeedbackEnabled {
            fireKeyHaptic()
        }
    }

    public func toggleAutoCorrectFromKeyboard() {
        var next = KaonaSharedConfig.keyboardSettings
        next.autoCorrectEnabled.toggle()
        KaonaSharedConfig.keyboardSettings = next
        settings = next
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        fireSelectionHaptic()
        refreshQuickType()
    }

    public func toggleBilingualFromKeyboard() {
        var next = KaonaSharedConfig.keyboardSettings
        next.bilingualKeyboardEnabled.toggle()
        KaonaSharedConfig.keyboardSettings = next
        settings = next
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        typingEngine.reloadUserLexicon()
        canvasView?.spaceLabel = KaonaL10n.bilingualSpaceLabel(
            uiLanguage,
            layout: physicalLayout,
            enabled: next.bilingualKeyboardEnabled
        )
        fireSelectionHaptic()
        refreshQuickType()
    }

    public func toggleLiveFieldStreamingFromKeyboard() {
        var next = KaonaSharedConfig.keyboardSettings
        next.liveFieldStreamingDictation.toggle()
        KaonaSharedConfig.keyboardSettings = next
        settings = next
        liveFieldStreamingEnabled = next.liveFieldStreamingDictation
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        fireSelectionHaptic()
        if !next.liveFieldStreamingDictation {
            finalizeLiveStreamAsCommittedIfNeeded()
        } else if voiceState == "listening" && !livePartial.isEmpty {
            applyLivePartialToHostField(livePartial)
        }
    }

    public func triggerTimeMachineFromKeyboard() {
        fireMediumHaptic()
        guard let url = URL(string: "http://127.0.0.1:28765/capture_time_machine") else {
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTimeMachineCapture)
            return
        }
        var req = URLRequest(url: url)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "seconds": settings.timeMachineWindowSeconds,
            "inject": true
        ])
        KaonaNetworkGate.dataTask(with: req, session: Self.ipcSession) { [weak self] _, resp, err in
            Task { @MainActor in
                if err != nil || (resp as? HTTPURLResponse)?.statusCode != 200 {
                    KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTimeMachineCapture)
                }
                self?.pollDaemonState()
            }
        }
    }

    public func cycleKeyboardThemeFromKeyboard() {
        var next = KaonaSharedConfig.keyboardSettings
        switch next.keyboardThemeMode {
        case "auto":
            next.keyboardThemeMode = "dark"
        case "dark":
            next.keyboardThemeMode = "light"
        default:
            next.keyboardThemeMode = "auto"
        }
        KaonaSharedConfig.keyboardSettings = next
        settings = next
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        fireSelectionHaptic()
        recomputeResolvedDark()
        if next.keyboardThemeMode == "auto" {
            DispatchQueue.main.async { [weak self] in
                self?.onRequestHostAppearanceResync?()
            }
        }
    }

    public func keyboardThemeShortLabel(for lang: KaonaUILanguage) -> String {
        switch settings.keyboardThemeMode {
        case "dark":
            return lang == .fr ? "Thème : Sombre" : "Theme: Dark"
        case "light":
            return lang == .fr ? "Thème : Clair" : "Theme: Light"
        default:
            return lang == .fr ? "Thème : Auto" : "Theme: Auto"
        }
    }

    public func ingestSwiftUIColorScheme(_ scheme: ColorScheme) {
        lastSwiftUIColorSchemeIsDark = (scheme == .dark)
        if settings.keyboardThemeMode == "auto" {
            onRequestHostAppearanceResync?()
        } else {
            recomputeResolvedDark()
        }
    }

    public func recomputeResolvedDark() {
        let mode = settings.keyboardThemeMode
        let resolvedDark: Bool
        switch mode {
        case "dark":
            onApplyControllerOverrideStyle?(.dark)
            resolvedDark = true
        case "light":
            onApplyControllerOverrideStyle?(.light)
            resolvedDark = false
        default:
            onApplyControllerOverrideStyle?(.unspecified)
            // Follows the iOS 13–26 `UIKBRenderConfig` values:
            // 1. `keyboardAppearance == .dark` forces Dark even when host/system is Light (e.g. Spotlight).
            // 2. Whenever the hosted `UIInputView` container (`lastHostTraitStyle`) is `.dark`,
            //    the keyboard MUST render Dark — legacy `keyboardAppearance == .light` (set by apps like
            //    Claude iOS, React Native, or WebView inputs) must NEVER paint white keys & black text
            //    over a dark Liquid Glass container!
            if lastHostKeyboardAppearance == .dark {
                resolvedDark = true
            } else if lastHostTraitStyle == .dark {
                resolvedDark = true
            } else if lastHostTraitStyle == .light {
                resolvedDark = false
            } else if let swiftUIDark = lastSwiftUIColorSchemeIsDark {
                resolvedDark = swiftUIDark
            } else {
                resolvedDark = (UITraitCollection.current.userInterfaceStyle == .dark)
            }
        }
        if isDark != resolvedDark {
            isDark = resolvedDark
        }
        canvasView?.isDark = resolvedDark
    }

    deinit {
        pollTimer?.invalidate()
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterRemoveEveryObserver(center, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
    }

    public func reloadSettings() {
        settings = KaonaSharedConfig.keyboardSettings
        recomputeResolvedDark()
        showPredictionsBar = settings.showPredictionsBar
        smartReplyBarEnabled = settings.smartReplyBarEnabled
        if liveFieldStreamingEnabled != settings.liveFieldStreamingDictation {
            liveFieldStreamingEnabled = settings.liveFieldStreamingDictation
        }
        if selectedStyleProfile != settings.defaultStyleProfile {
            selectedStyleProfile = settings.defaultStyleProfile
        }
        let nextSyncedStyles = KaonaSharedConfig.syncedStyleProfiles
        if syncedStyleProfiles != nextSyncedStyles {
            syncedStyleProfiles = nextSyncedStyles
        }
        if selectedCustomStyleId != settings.selectedCustomStyleId {
            selectedCustomStyleId = settings.selectedCustomStyleId
        }
        let nextLang = KaonaL10n.current
        let nextLayout = KaonaL10n.currentLayout
        if uiLanguage != nextLang { uiLanguage = nextLang }
        if physicalLayout != nextLayout { physicalLayout = nextLayout }

        typingEngine.reloadUserLexicon()
        canvasView?.uiLanguage = nextLang
        canvasView?.physicalLayout = nextLayout
        canvasView?.spaceLabel = KaonaL10n.bilingualSpaceLabel(
            nextLang,
            layout: nextLayout,
            enabled: settings.bilingualKeyboardEnabled
        )
        canvasView?.hapticsEnabled = settings.hapticFeedbackEnabled
        canvasView?.hapticStrength = settings.hapticStrength
        canvasView?.doubleSpacePeriodEnabled = settings.doubleSpacePeriodEnabled
        canvasView?.spaceTrackpadEnabled = settings.spaceTrackpadEnabled
        canvasView?.swipeToTypeEnabled = settings.swipeToTypeEnabled

        let (label, isBlue, isDefIcon) = Self.resolveReturnKeyAppearance(currentReturnKeyType, lang: nextLang)
        if returnKeyLabel != label { returnKeyLabel = label }
        if isReturnActionBlue != isBlue { isReturnActionBlue = isBlue }
        if isDefaultReturnIcon != isDefIcon { isDefaultReturnIcon = isDefIcon }
        canvasView?.updateReturnAppearance(
            label: label,
            isActionBlue: isBlue,
            isEnabled: isReturnEnabled,
            isDefaultIcon: isDefIcon
        )

        let pogoAuth = KaonaSharedConfig.isPokemonGoAuthorizedUser
        if isPogoAuthorized != pogoAuth {
            isPogoAuthorized = pogoAuth
        }
        cachedPogoHostActive = pogoAuth ? KaonaSharedConfig.isPokemonGoHostActive : false
        if !pogoAuth {
            if isPogoBarActive { isPogoBarActive = false }
            if isLikelyPogoField { isLikelyPogoField = false }
            if page == .pogoKeywords {
                page = .letters
                canvasView?.page = .letters
            }
        }

        if page == .aiAssistant {
            let prevDraft = aiDraftPreview
            let prevConv = aiConversationPreview
            syncAIDraftAndConversationState()
            if (aiDraftPreview != prevDraft || aiConversationPreview != prevConv) && !isRunningAI {
                refreshContextualSmartReplies()
            }
        } else if page == .clipboard {
            refreshClipboardAndVault(captureSystem: false)
        } else {
            isVaultUnlockedInKB = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
        }

        refreshQuickType()
    }

    public func startLifecycle() {
        reloadSettings()
        reshowRecentDirectFallbackReasonIfAny()
        if settings.smartClipboardEnabled {
            hasPendingClipboardCaptureDot = KaonaClipboardVaultStore.hasUncapturedSystemClipboardChange
            isVaultUnlockedInKB = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
        }
        if pasteboardObserver == nil {
            pasteboardObserver = NotificationCenter.default.addObserver(
                forName: UIPasteboard.changedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if self.settings.smartClipboardEnabled {
                        if !KaonaClipboardVaultStore.isSystemPasteboardConcealed() {
                            if self.page == .clipboard {
                                _ = KaonaClipboardVaultStore.captureSystemPasteboardIfChanged(force: false)
                                self.refreshClipboardAndVault(captureSystem: false)
                            } else {
                                self.hasPendingClipboardCaptureDot = KaonaClipboardVaultStore.hasUncapturedSystemClipboardChange
                            }
                        }
                    }
                    let rawClip = (UIPasteboard.general.hasStrings ? (UIPasteboard.general.string ?? UIPasteboard.general.strings?.first ?? "") : "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    self.clipboardPreview = KaonaPogoSearchCatalog.isLikelyPogoSearchString(rawClip) ? "" : String(rawClip.prefix(3000))
                    if self.page == .aiAssistant {
                        let prevConv = self.aiConversationPreview
                        self.syncAIDraftAndConversationState()
                        if self.aiConversationPreview != prevConv && !self.isRunningAI {
                            self.refreshContextualSmartReplies()
                        }
                    }
                }
            }
        }
        let warmReady = KaonaSharedConfig.isFlowDaemonReadyForBackgroundStart
        if isDaemonReadyForBackgroundStart != warmReady {
            isDaemonReadyForBackgroundStart = warmReady
        }
        checkPendingKeychainInjection()

        // Pull latest Kaona ID dictionary, snippets, styles & API keys directly in Keyboard Extension if stale!
        Task { @MainActor [weak self] in
            if await KaonaIdClient.shared.syncFromKeyboardExtensionIfStale(minIntervalSeconds: 35.0) {
                self?.reloadSettings()
            }
        }

        // If user just returned from KaonaSpeechApp while live dictation is already active,
        // reflect listening state & live partial on frame 0 without waiting for HTTP poll!
        let sharedState = KaonaSharedConfig.recordingState
        if warmReady && (sharedState == "listening" || sharedState == "processing") {
            if voiceState != sharedState {
                voiceState = sharedState
            }
            let sharedPartial = KaonaSharedConfig.livePartialShared
            if !sharedPartial.isEmpty {
                if livePartial != sharedPartial {
                    livePartial = sharedPartial
                }
                if sharedState == "listening" {
                    applyLivePartialToHostField(sharedPartial)
                }
            }
            bars = KaonaSharedConfig.spectrumBars
            configureAdaptivePolling(activeVoice: true)
        } else {
            configureAdaptivePolling(activeVoice: false)
        }
        pollDaemonState()
    }

    public func stopLifecycle() {
        if isDirectKeyboardDictationActive {
            cancelDirectInKeyboardDictation()
        }
        pollTimer?.invalidate()
        pollTimer = nil
        currentPollInterval = 0
        if let obs = pasteboardObserver {
            NotificationCenter.default.removeObserver(obs)
            pasteboardObserver = nil
        }
    }

    private func configureAdaptivePolling(activeVoice: Bool) {
        let desired: TimeInterval = activeVoice ? 0.065 : 2.4
        guard abs(desired - currentPollInterval) > 0.01 else { return }
        currentPollInterval = desired
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollDaemonState()
            }
        }
    }

    // MARK: - v3.6 Zero-Flicker LCP Real-Time Field Streaming (Apple Dictation Style)
    private func beginLiveFieldStreamIfEligible() {
        guard !isLiveFieldStreamActive,
              settings.liveFieldStreamingDictation,
              !isVoiceEditMode,
              !currentIsSecureField else {
            return
        }
        if let selected = proxyReadSelectedText?(), !selected.isEmpty {
            proxyDeleteBackward?()
        }
        let (beforeRaw, _) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let before = beforeRaw ?? ""
        preDictationBeforeContext = before
        preDictationPrefixLen = before.count

        if let lastCh = before.last, !lastCh.isWhitespace, !"\n\r([{'’\"/-".contains(lastCh) {
            liveStreamLeadingSep = " "
        } else {
            liveStreamLeadingSep = ""
        }

        if currentAutocapType == .none || isPogoBarActive {
            liveStreamCapFirst = false
        } else {
            let trimmedB = before.trimmingCharacters(in: .whitespaces)
            if trimmedB.isEmpty {
                liveStreamCapFirst = true
            } else if let lastNonSpace = trimmedB.last, ".!?\n\r".contains(lastNonSpace) {
                liveStreamCapFirst = true
            } else {
                liveStreamCapFirst = false
            }
        }

        liveStreamedTextInField = ""
        isLiveFieldStreamActive = true
    }

    private func applyLivePartialToHostField(_ rawPartial: String) {
        guard settings.liveFieldStreamingDictation,
              !isVoiceEditMode,
              !currentIsSecureField,
              voiceState == "listening" else {
            return
        }
        let trimmed = rawPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isLiveFieldStreamActive {
            beginLiveFieldStreamIfEligible()
        }
        guard isLiveFieldStreamActive else { return }

        let formatted = KaonaSharedConfig.formatLiveStreamingPartial(
            rawText: trimmed,
            shouldCapFirst: liveStreamCapFirst
        )
        guard !formatted.isEmpty else { return }
        let target = liveStreamLeadingSep + formatted
        guard target != liveStreamedTextInField else { return }

        // Anti-wipe guard: never allow a glitchy 1–2 word utterance reset to backspace a multi-word live sentence!
        let oldWords = liveStreamedTextInField.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.count
        let newWords = target.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.count
        if oldWords >= 5 && (newWords <= 2 || (oldWords >= 8 && Double(newWords) < Double(oldWords) * 0.42)) {
            return
        }

        applyLcpDiffInField(from: liveStreamedTextInField, to: target)
        liveStreamedTextInField = target
        if let lb = proxyReadContext?().0 {
            typingEngine.shadowBefore = lb
        }
    }

    private func applyLcpDiffInField(from oldText: String, to newText: String) {
        let oldNorm = oldText.precomposedStringWithCanonicalMapping
        let newNorm = newText.precomposedStringWithCanonicalMapping
        guard oldNorm != newNorm else { return }

        isApplyingProgrammaticStreamDiff = true
        defer {
            isApplyingProgrammaticStreamDiff = false
            suppressStreamEchoUntil = CACurrentMediaTime() + 0.14
        }

        let oldChars = Array(oldNorm)
        let newChars = Array(newNorm)
        var common = 0
        let minLen = min(oldChars.count, newChars.count)
        while common < minLen && oldChars[common] == newChars[common] {
            common += 1
        }
        let toDelete = oldChars.count - common
        if toDelete > 0 {
            for _ in 0..<toDelete {
                proxyDeleteBackward?()
            }
        }
        if common < newChars.count {
            let suffix = String(newChars[common...])
            proxyInsertText?(suffix)
        }
    }

    private func finalizeLiveStreamAsCommittedIfNeeded() {
        guard isLiveFieldStreamActive else { return }
        let committed = liveStreamedTextInField
        liveStreamedTextInField = ""
        isLiveFieldStreamActive = false
        if !committed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lastFinalizedLiveStreamAt = Date().timeIntervalSince1970
            lastFinalizedLiveStreamText = committed
            lastInjectedSnapshot = committed
            lastInjectedAt = Date()
            autoLearnCandidate = nil
            if let lb = proxyReadContext?().0 {
                typingEngine.shadowBefore = lb
            } else {
                typingEngine.shadowBefore = preDictationBeforeContext + committed
            }
            armQuickRephrase(for: committed)
            canvasView?.syncAutoShiftFromEngine()
            refreshQuickType()
        }
    }

    private static func isUnexpectedPostDictationReformulation(streamed: String, candidate: String) -> Bool {
        let sTokens = streamed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let cTokens = candidate.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard sTokens.count >= 4 else { return false }
        if cTokens.count <= 2 { return true }
        if sTokens.count >= 6 && Double(cTokens.count) < Double(sTokens.count) * 0.45 { return true }
        if Double(cTokens.count) > Double(sTokens.count) * 1.85 { return true }
        let cSet = Set(cTokens)
        let shared = sTokens.filter { cSet.contains($0) }.count
        let overlap = Double(shared) / Double(max(1, sTokens.count))
        return overlap < 0.52
    }

    private func rollbackLiveFieldStreamIfNeeded() {
        guard isLiveFieldStreamActive else { return }
        isApplyingProgrammaticStreamDiff = true
        defer {
            isApplyingProgrammaticStreamDiff = false
            suppressStreamEchoUntil = CACurrentMediaTime() + 0.14
        }
        let charCount = Array(liveStreamedTextInField.precomposedStringWithCanonicalMapping).count
        if charCount > 0 {
            for _ in 0..<charCount {
                proxyDeleteBackward?()
            }
        }
        liveStreamedTextInField = ""
        isLiveFieldStreamActive = false
        if let lb = proxyReadContext?().0 {
            typingEngine.shadowBefore = lb
        }
    }

    public func ingestSystemSupplementaryLexicon(_ lexicon: UILexicon) {
        var shortcuts: [KaonaSnippetEntry] = []
        var properWords: [String] = []
        var seenTriggers = Set<String>()

        for entry in lexicon.entries {
            let u = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let d = entry.documentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !u.isEmpty, !d.isEmpty else { continue }
            if u.lowercased() != d.lowercased() && !u.contains(" ") {
                let key = u.lowercased()
                if !seenTriggers.contains(key) {
                    seenTriggers.insert(key)
                    shortcuts.append(KaonaSnippetEntry(trigger: u, expansion: d))
                }
            } else if d.count >= 2 && !d.contains(" ") {
                properWords.append(d)
            }
        }

        if KaonaSharedConfig.syncedAppleTextReplacements != shortcuts {
            KaonaSharedConfig.syncedAppleTextReplacements = shortcuts
        }
        typingEngine.ingestSystemLexicon(shortcuts: shortcuts, properWords: properWords)
        refreshQuickType()
    }

    public func scheduleQuickTypeRefresh(immediate: Bool = false) {
        quickTypeCoalesceWorkItem?.cancel()
        if immediate {
            quickTypeCoalesceWorkItem = nil
            refreshQuickType()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshQuickType()
            }
        }
        quickTypeCoalesceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.022, execute: work)
    }

    public func refreshQuickType() {
        let isUpper = (canvasView?.shiftMode == .shift || canvasView?.shiftMode == .capsLock)
        let autoCorr = isAutoCorrectActiveInCurrentField
        let nextSlots = typingEngine.computeQuickTypeSlots(
            isUppercaseContext: isUpper,
            autoCorrectEnabled: autoCorr,
            isSecureField: currentIsSecureField
        )
        if nextSlots != quickTypeSlots {
            quickTypeSlots = nextSlots
        }

        if isPogoAuthorized && settings.pokemonGoModeEnabled && !currentIsSecureField {
            if KaonaPogoSearchCatalog.containsExplicitPogoSyntax(typingEngine.shadowBefore) && !userManuallyDismissedPogoBar {
                if !isPogoBarActive {
                    isPogoBarActive = true
                    triggerBackgroundPogoProfileSync(force: false)
                }
            }
            if isPogoBarActive {
                let nextPogo = KaonaPogoSearchCatalog.topSuggestions(for: typingEngine.shadowBefore, lang: uiLanguage)
                if nextPogo != pogoSuggestions {
                    pogoSuggestions = nextPogo
                }
            }
        } else if isPogoBarActive {
            isPogoBarActive = false
        }

        let endsWithBoundary = typingEngine.shadowBefore.last.map { $0.isWhitespace || $0.isNewline } ?? false
        schedulePostDictationAutoLearnCheck(immediate: endsWithBoundary)
    }

    public func schedulePostDictationAutoLearnCheck(immediate: Bool = false) {
        guard !lastInjectedSnapshot.isEmpty,
              !currentIsSecureField,
              !isLiveFieldStreamActive,
              voiceState != "listening",
              voiceState != "processing",
              CACurrentMediaTime() >= suppressStreamEchoUntil,
              Date().timeIntervalSince(lastInjectedAt) <= 45.0 else {
            return
        }
        autoLearnEvalTask?.cancel()
        let delayNs: UInt64 = immediate ? 60_000_000 : 950_000_000
        autoLearnEvalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self = self else { return }
            guard !self.lastInjectedSnapshot.isEmpty,
                  Date().timeIntervalSince(self.lastInjectedAt) <= 45.0 else {
                return
            }
            let (beforeNow, afterNow) = self.proxyReadContext?() ?? (self.typingEngine.shadowBefore, nil)
            let fullNow = (beforeNow ?? self.typingEngine.shadowBefore) + (afterNow ?? "")
            let safeDrop = min(max(0, self.preDictationPrefixLen), fullNow.count)
            let regionNow = String(fullNow.dropFirst(safeDrop))
            if let cand = KaonaSharedConfig.detectPostDictationCorrection(
                injectedText: self.lastInjectedSnapshot,
                currentText: regionNow
            ), !self.dismissedAutoLearnOriginals.contains(cand.original.lowercased()) {
                if self.autoLearnCandidate != cand {
                    self.autoLearnCandidate = cand
                    self.autoLearnDismissTask?.cancel()
                    self.autoLearnDismissTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 18_000_000_000)
                        guard !Task.isCancelled else { return }
                        self?.autoLearnCandidate = nil
                    }
                }
            }
        }
    }

    public func acceptAutoLearnCandidate() {
        guard let cand = autoLearnCandidate else { return }
        // A candidate shown before the user moved into a password field is never learned.
        guard !isSensitiveFieldNow else {
            autoLearnDismissTask?.cancel()
            autoLearnCandidate = nil
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UITextChecker.learnWord(cand.corrected)
        KaonaSharedConfig.addLearnedDictionaryEntry(original: cand.original, corrected: cand.corrected)
        typingEngine.reloadUserLexicon()
        Task {
            _ = await KaonaIdClient.shared.syncFromKeyboardExtensionIfStale(minIntervalSeconds: 0)
        }

        if let url = URL(string: "http://127.0.0.1:28765/learn_dict") {
            var req = URLRequest(url: url)
            KaonaSharedConfig.configureLocalIPCRequest(&req)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "word": cand.original,
                "replacement": cand.corrected
            ])
            KaonaNetworkGate.dataTask(with: req, session: Self.ipcSession) { _, _, _ in }
        }

        autoLearnDismissTask?.cancel()
        autoLearnCandidate = nil
        lastInjectedSnapshot = lastInjectedSnapshot.replacingOccurrences(of: cand.original, with: cand.corrected)
        agentToastBanner = "✓ \(cand.corrected)"
        agentToastDismissTask?.cancel()
        agentToastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.agentToastBanner = ""
        }
    }

    public func dismissAutoLearnCandidate() {
        if let cand = autoLearnCandidate {
            dismissedAutoLearnOriginals.insert(cand.original.lowercased())
        }
        autoLearnDismissTask?.cancel()
        autoLearnCandidate = nil
    }

    public func triggerBackgroundPogoProfileSync(force: Bool = false) {
        guard isPogoAuthorized, !isSyncingPogoProfile else { return }
        if force {
            isSyncingPogoProfile = true
        }
        Task { @MainActor [weak self] in
            let didUpdate: Bool
            if force {
                didUpdate = await KaonaPogoSearchCatalog.syncProfileFromPogoSphere()
            } else {
                didUpdate = await KaonaPogoSearchCatalog.syncPogoProfileIfStale(maxAgeSeconds: 45.0)
            }
            guard let self = self else { return }
            self.isSyncingPogoProfile = false
            if didUpdate {
                if force {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                let nextPogo = KaonaPogoSearchCatalog.topSuggestions(for: self.typingEngine.shadowBefore, lang: self.uiLanguage)
                if self.pogoSuggestions != nextPogo {
                    self.pogoSuggestions = nextPogo
                }
            }
        }
    }

    public func togglePogoBarOrDrawerFromTopButton() {
        guard isPogoAuthorized else { return }
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        if page == .pogoKeywords {
            page = .letters
            canvasView?.page = .letters
            return
        }
        if !isPogoBarActive {
            userManuallyDismissedPogoBar = false
            userManuallyEnabledPogoBar = true
            isPogoBarActive = true
            pogoSuggestions = KaonaPogoSearchCatalog.topSuggestions(for: typingEngine.shadowBefore, lang: uiLanguage)
            triggerBackgroundPogoProfileSync(force: false)
        } else {
            triggerBackgroundPogoProfileSync(force: false)
            page = .pogoKeywords
        }
    }

    public func openPogoDrawer() {
        guard isPogoAuthorized else { return }
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        userManuallyDismissedPogoBar = false
        userManuallyEnabledPogoBar = true
        isPogoBarActive = true
        pogoSuggestions = KaonaPogoSearchCatalog.topSuggestions(for: typingEngine.shadowBefore, lang: uiLanguage)
        triggerBackgroundPogoProfileSync(force: false)
        page = (page == .pogoKeywords) ? .letters : .pogoKeywords
        if page == .letters {
            canvasView?.page = .letters
        }
    }

    public func dismissPogoBarForCurrentField() {
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        userManuallyDismissedPogoBar = true
        userManuallyEnabledPogoBar = false
        isPogoBarActive = false
        if page == .pogoKeywords {
            page = .letters
            canvasView?.page = .letters
        }
        refreshQuickType()
    }

    public func clearCurrentHostField(silent: Bool = false) {
        if !silent {
            UIDevice.current.playInputClick()
            canvasView?.fireLightKeyHaptic()
        }
        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let afterLen = (after ?? "").count
        if afterLen > 0 {
            proxyMoveCursor?(afterLen)
        }
        let total = min(4000, (before ?? typingEngine.shadowBefore).count + afterLen)
        for _ in 0..<total {
            proxyDeleteBackward?()
        }
        typingEngine.syncFromHostDocument(before: "")
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
    }

    public func insertPogoChip(_ chip: KaonaPogoChip) {
        guard isPogoAuthorized, !KaonaStripDragGuard.isSuppressingTap else { return }
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()

        let currentBefore = typingEngine.shadowBefore
        if chip.isPresetFullQuery {
            // Full profile / PogoSphere search queries (e.g. 1,615-char `100%` or `Shiny` missing Dex list)
            // cleanly replace the entire search box in 1 tap instead of chaining `&` onto an old query!
            if !currentBefore.isEmpty {
                clearCurrentHostField(silent: true)
            }
            proxyInsertText?(chip.insertString)
            typingEngine.appendInserted(chip.insertString)
        } else if chip.category == .operators {
            proxyInsertText?(chip.insertString)
            typingEngine.appendInserted(chip.insertString)
        } else {
            // If a long Pokédex comma-list (`pogo_*`) was previously in the box and the user taps a standalone chip like `interaction&cadeau` or `RemoteTrade`,
            // replace the Pokédex list cleanly unless they explicitly ended with `&` or `,`!
            let trimmedBefore = currentBefore.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBefore.count > 24 && trimmedBefore.contains(",") && trimmedBefore.last?.isNumber == true {
                clearCurrentHostField(silent: true)
                proxyInsertText?(chip.insertString)
                typingEngine.appendInserted(chip.insertString)
                canvasView?.syncAutoShiftFromEngine()
                refreshQuickType()
                return
            }
            // Prevent duplicate `interaction&cadeau&interaction&cadeau` when tapping a multi-token chip twice
            let lowerBefore = trimmedBefore.lowercased()
            let lowerIns = chip.insertString.lowercased()
            if lowerBefore == lowerIns || lowerBefore.hasSuffix("&" + lowerIns) || lowerBefore.hasSuffix("," + lowerIns) {
                return
            }
            let sub = KaonaPogoSearchCatalog.activeSubtokenBeforeCursor(currentBefore)
            if sub.isEmpty {
                proxyInsertText?(chip.insertString)
                typingEngine.appendInserted(chip.insertString)
            } else {
                let foldSub = sub.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR")).lowercased()
                let foldIns = chip.insertString.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR")).lowercased()
                let foldLbl = chip.label.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR")).lowercased()
                let isAliasPrefix = chip.aliases.contains {
                    $0.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR")).lowercased().hasPrefix(foldSub)
                }

                if foldSub == foldIns {
                    // Already inserted right before cursor: no-op to avoid duplicate `4*&4*`
                } else if foldIns.hasPrefix(foldSub) || foldLbl.hasPrefix(foldSub) || isAliasPrefix {
                    // Replace typed partial subtoken (`4*&chr` -> `4*&chromatique`) with zero trailing space!
                    for _ in 0..<sub.count {
                        proxyDeleteBackward?()
                    }
                    let remaining = String(currentBefore.dropLast(min(sub.count, currentBefore.count)))
                    typingEngine.syncFromHostDocument(before: remaining)
                    proxyInsertText?(chip.insertString)
                    typingEngine.appendInserted(chip.insertString)
                } else {
                    // Previous tag is already complete (`4*` + tap `chromatique` -> auto-chain `4*&chromatique`!)
                    let chained = "&" + chip.insertString
                    proxyInsertText?(chained)
                    typingEngine.appendInserted(chained)
                }
            }
        }

        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
    }

    public func commitSwipedWordFromCanvas(_ bestWord: String, alternatives: [String], isUpperStart: Bool) {
        if isSearchingEmoji {
            if !emojiSearchQuery.isEmpty && !emojiSearchQuery.hasSuffix(" ") {
                emojiSearchQuery.append(" ")
            }
            emojiSearchQuery.append(bestWord.lowercased())
            return
        }
        markLocalKeystroke()
        typingEngine.commitSwipedWord(
            bestWord,
            isUppercaseStart: isUpperStart,
            proxyInsertText: { [weak self] text in self?.proxyInsertText?(text) }
        )
        canvasView?.syncAutoShiftFromEngine()

        // Surface swipe alternatives directly in the 3-slot QuickType bar so 1 tap replaces the swiped word!
        let casedBest: String = {
            guard isUpperStart, let f = bestWord.first else { return bestWord }
            return f.uppercased() + bestWord.dropFirst()
        }()
        let alt1: String = {
            guard let raw = alternatives.first else { return casedBest }
            guard isUpperStart, let f = raw.first else { return raw }
            return f.uppercased() + raw.dropFirst()
        }()
        let alt2: String = {
            guard alternatives.count >= 2 else { return "’" }
            let raw = alternatives[1]
            guard isUpperStart, let f = raw.first else { return raw }
            return f.uppercased() + raw.dropFirst()
        }()
        quickTypeSlots = [
            QuickTypeSlot(id: 0, display: "« \(casedBest) »", replacement: casedBest, isVerbatimLiteral: true),
            QuickTypeSlot(id: 1, display: alt1, replacement: alt1, isPrimaryAutoCorrect: alt1 != casedBest),
            QuickTypeSlot(id: 2, display: alt2, replacement: alt2)
        ]
    }

    private func syncAIDraftAndConversationState() {
        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let rawSelected = (proxyReadSelectedText?() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSelected = KaonaPogoSearchCatalog.isLikelyPogoSearchString(rawSelected) ? "" : rawSelected
        if aiSelectedText != cleanSelected {
            aiSelectedText = cleanSelected
            if cleanSelected.isEmpty && aiTreatSelectionAsIncoming {
                aiTreatSelectionAsIncoming = false
            }
        }

        // Reconstruct complete host field including any active `selectedText` (which UIKit excludes from before/after!)
        let combinedRaw = ((before ?? typingEngine.shadowBefore) + (proxyReadSelectedText?() ?? "") + (after ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCombined = KaonaPogoSearchCatalog.isLikelyPogoSearchString(combinedRaw) ? "" : combinedRaw

        var resolvedDraft = cleanSelected.isEmpty ? cleanCombined : cleanSelected
        var extractedMailQuote = ""

        // Auto-split Mail / quoted threads (`Le ... a écrit :`, `On ... wrote:`, `De :`, `> `) into draft + incoming message!
        if cleanSelected.isEmpty, let split = KaonaSharedConfig.splitQuotedConversationIfPresent(cleanCombined) {
            resolvedDraft = split.draft
            extractedMailQuote = split.quotedContext
        }

        // If user explicitly toggled `💬 Y répondre` on a selected text block, treat `cleanSelected` as incoming conversation!
        if !cleanSelected.isEmpty && aiTreatSelectionAsIncoming {
            if aiDraftPreview != "" { aiDraftPreview = "" }
            if aiConversationPreview != cleanSelected { aiConversationPreview = cleanSelected }
            if aiConversationSource != "selection" { aiConversationSource = "selection" }
            return
        }

        if aiDraftPreview != resolvedDraft {
            aiDraftPreview = resolvedDraft
        }

        if !extractedMailQuote.isEmpty {
            if aiConversationPreview != extractedMailQuote { aiConversationPreview = extractedMailQuote }
            if aiConversationSource != "mail" { aiConversationSource = "mail" }
            return
        }

        // Priority 1: Recent Screen OCR / Shared Conversation Context (from Back Tap / Action Button / Share Sheet / Copied Screenshot)
        if let screenCtx = KaonaSharedConfig.recentScreenConversationContext, !screenCtx.isEmpty {
            if aiConversationPreview != screenCtx { aiConversationPreview = screenCtx }
            if aiConversationSource != "screen" { aiConversationSource = "screen" }
            return
        }

        // Priority 2: Copied screenshot image in clipboard (`Capture d’écran → Copier et supprimer` on Discord / Messenger / SMS / Mail!)
        let pb = UIPasteboard.general
        if pb.hasImages && pb.changeCount != lastProcessedPasteboardImageChangeCount && !isOCRRunningInKB {
            lastProcessedPasteboardImageChangeCount = pb.changeCount
            if let clipImg = pb.image, let cg = clipImg.cgImage {
                isOCRRunningInKB = true
                Task.detached(priority: .userInitiated) {
                    let ocr = KaonaSharedConfig.extractConversationFromCGImage(cg)
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        self.isOCRRunningInKB = false
                        if !ocr.isEmpty {
                            KaonaSharedConfig.saveScreenConversationContext(ocr)
                            self.aiConversationPreview = ocr
                            self.aiConversationSource = "screen"
                            if self.page == .aiAssistant {
                                self.refreshContextualSmartReplies()
                            }
                        }
                    }
                }
            }
        }

        // Priority 3: Copied chat message in clipboard (supporting rich-text Discord/Messenger copies & multi-word messages with links)
        let rawClip = (pb.string ?? pb.strings?.first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isBareURL = (rawClip.hasPrefix("http://") || rawClip.hasPrefix("https://")) && !rawClip.contains(" ") && !rawClip.contains("\n")
        if !rawClip.isEmpty
            && rawClip != resolvedDraft
            && !isBareURL
            && !KaonaPogoSearchCatalog.isLikelyPogoSearchString(rawClip) {
            let clipped = String(rawClip.prefix(3000))
            if aiConversationPreview != clipped { aiConversationPreview = clipped }
            if aiConversationSource != "clipboard" { aiConversationSource = "clipboard" }
        } else {
            if !aiConversationPreview.isEmpty { aiConversationPreview = "" }
            if !aiConversationSource.isEmpty { aiConversationSource = "" }
        }
    }

    public func toggleSelectionContextRole() {
        guard !aiSelectedText.isEmpty else { return }
        fireSelectionHaptic()
        aiTreatSelectionAsIncoming.toggle()
        refreshContextualSmartReplies()
    }

    public func clearAIConversationContext() {
        UIDevice.current.playInputClick()
        KaonaSharedConfig.clearScreenConversationContext()
        aiConversationPreview = ""
        aiConversationSource = ""
        showFullConvContextInAI = false
        refreshContextualSmartReplies()
    }

    public func undoLastAIRewrite() {
        guard let original = aiUndoSnapshot else { return }
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        typingEngine.replaceCurrentFieldText(
            with: original,
            proxyDeleteBackward: { [weak self] in self?.proxyDeleteBackward?() },
            proxyMoveCursor: { [weak self] delta in self?.proxyMoveCursor?(delta) },
            proxyInsertText: { [weak self] txt in self?.proxyInsertText?(txt) },
            readHostContext: { [weak self] in self?.proxyReadContext?() ?? (nil, nil) }
        )
        aiDraftPreview = original
        aiUndoSnapshot = nil
        aiAppliedBadge = ""
        showTopBarUndo = false
        topBarUndoDismissTask?.cancel()
        aiAppliedBadge = ""
        aiStatusHint = ""
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
    }

    public func openAIAssistantDrawer() {
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        aiStatusHint = ""
        aiAppliedBadge = ""
        showFullConvContextInAI = false
        showFullDraftInAI = false
        if page == .aiAssistant {
            aiAsyncHydrateTask?.cancel()
            page = .letters
            canvasView?.page = .letters
            return
        }
        aiUndoSnapshot = nil
        let rawClip = (UIPasteboard.general.string ?? UIPasteboard.general.strings?.first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        clipboardPreview = KaonaPogoSearchCatalog.isLikelyPogoSearchString(rawClip) ? "" : String(rawClip.prefix(3000))
        syncAIDraftAndConversationState()
        smartReplyItems = []
        page = .aiAssistant
        refreshContextualSmartReplies()

        // Host apps (Discord, Messenger, WebKit) often hydrate `UITextDocumentProxy.selectedText` / `documentContextBeforeInput`
        // ~80–200ms after switching keyboards or opening the drawer: re-check automatically so the user never sees a false empty state!
        aiAsyncHydrateTask?.cancel()
        aiAsyncHydrateTask = Task { @MainActor [weak self] in
            for delayNs in [95_000_000 as UInt64, 240_000_000 as UInt64] {
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self = self, self.page == .aiAssistant else { return }
                let prevDraft = self.aiDraftPreview
                let prevConv = self.aiConversationPreview
                self.syncAIDraftAndConversationState()
                if (self.aiDraftPreview != prevDraft || self.aiConversationPreview != prevConv) && !self.isRunningAI {
                    self.refreshContextualSmartReplies()
                }
            }
        }
    }

    // MARK: - v3.9 Smart Clipboard History (15 Text + Images + Pinned) & Face ID Express Vault

    public func refreshClipboardAndVault(captureSystem: Bool, forceCapture: Bool = false) {
        if captureSystem && settings.smartClipboardEnabled {
            _ = KaonaClipboardVaultStore.captureSystemPasteboardIfChanged(force: forceCapture)
        }
        let loaded = KaonaClipboardVaultStore.loadItems()
        clipboardItems = loaded
        vaultItems = KaonaClipboardVaultStore.loadVaultItems()
        isVaultUnlockedInKB = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
        hasPendingClipboardCaptureDot = KaonaClipboardVaultStore.hasUncapturedSystemClipboardChange

        if page == .clipboard {
            var thumbs: [String: UIImage] = [:]
            let imageItems = loaded.filter { $0.kind == .image }.prefix(20)
            for item in imageItems {
                if let cached = clipboardThumbnails[item.id] {
                    thumbs[item.id] = cached
                } else if let loadedThumb = KaonaClipboardVaultStore.loadThumbnailImage(for: item.id) {
                    thumbs[item.id] = loadedThumb
                }
            }
            clipboardThumbnails = thumbs
        } else if !clipboardThumbnails.isEmpty {
            clipboardThumbnails.removeAll()
        }
    }

    public func openClipboardDrawer() {
        UIDevice.current.playInputClick()
        fireKeyHaptic()
        clipboardStatusToast = ""
        page = .clipboard
        refreshClipboardAndVault(captureSystem: true, forceCapture: false)
    }

    public func closeClipboardDrawer() {
        UIDevice.current.playInputClick()
        clipboardThumbnails.removeAll()
        page = .letters
        canvasView?.page = .letters
    }

    public func captureCurrentSystemClipboardInDrawer() {
        UIDevice.current.playInputClick()
        fireKeyHaptic()
        if KaonaClipboardVaultStore.isSystemPasteboardConcealed() {
            flashClipboardStatusToast(
                uiLanguage == .fr ? "🔒 Mot de passe ignoré (confidentialité)" : "🔒 Password skipped (privacy)"
            )
            return
        }
        if let item = KaonaClipboardVaultStore.captureSystemPasteboardIfChanged(force: true) {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            refreshClipboardAndVault(captureSystem: false)
            flashClipboardStatusToast(
                item.kind == .image
                    ? (uiLanguage == .fr ? "✓ Image ajoutée (\(item.text))" : "✓ Image saved (\(item.text))")
                    : (uiLanguage == .fr ? "✓ Copie capturée" : "✓ Clip captured")
            )
        } else {
            refreshClipboardAndVault(captureSystem: false)
            flashClipboardStatusToast(
                uiLanguage == .fr ? "Presse-papiers vide" : "System clipboard is empty"
            )
        }
    }

    public func insertClipboardItem(_ item: KaonaClipboardItem) {
        UIDevice.current.playInputClick()
        if item.kind == .image {
            let ok = KaonaClipboardVaultStore.writeImageItemToSystemPasteboard(item)
            if ok {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                hasPendingClipboardCaptureDot = false
                let bannerMsg = uiLanguage == .fr
                    ? "Image copiée ✓ Touche le champ → Coller"
                    : "Image ready ✓ Tap field → Paste"
                agentToastBanner = bannerMsg
                agentToastDismissTask?.cancel()
                agentToastDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard !Task.isCancelled else { return }
                    if self?.agentToastBanner == bannerMsg {
                        self?.agentToastBanner = ""
                    }
                }
                closeClipboardDrawer()
            } else {
                flashClipboardStatusToast(
                    uiLanguage == .fr ? "Image introuvable" : "Image unavailable"
                )
            }
            return
        }

        let clean = item.text
        guard !clean.isEmpty else { return }
        proxyInsertText?(clean)
        typingEngine.appendInserted(clean)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
        closeClipboardDrawer()
    }

    public func togglePinClipboardItem(_ item: KaonaClipboardItem) {
        UIDevice.current.playInputClick()
        fireSelectionHaptic()
        clipboardItems = KaonaClipboardVaultStore.togglePin(id: item.id)
    }

    public func deleteClipboardItem(_ item: KaonaClipboardItem) {
        UIDevice.current.playInputClick()
        fireKeyHaptic()
        clipboardThumbnails.removeValue(forKey: item.id)
        clipboardItems = KaonaClipboardVaultStore.deleteItem(id: item.id)
    }

    public func clearRecentClipboardItems() {
        UIDevice.current.playInputClick()
        fireMediumHaptic()
        clipboardItems = KaonaClipboardVaultStore.clearRecentUnpinned()
        refreshClipboardAndVault(captureSystem: false)
    }

    public func insertVaultItem(_ item: KaonaVaultItem) {
        UIDevice.current.playInputClick()
        if item.requiresBiometrics && !KaonaClipboardVaultStore.isVaultCurrentlyUnlocked {
            isVaultUnlockedInKB = false
            unlockVaultFromKeyboard()
            return
        }
        guard !item.value.isEmpty else { return }
        proxyInsertText?(item.value)
        typingEngine.appendInserted(item.value)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let msg = uiLanguage == .fr ? "✓ \(item.label) inséré" : "✓ Inserted \(item.label)"
        agentToastBanner = msg
        agentToastDismissTask?.cancel()
        agentToastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.agentToastBanner == msg {
                self?.agentToastBanner = ""
            }
        }
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
        closeClipboardDrawer()
    }

    public func unlockVaultFromKeyboard() {
        guard !isAuthenticatingVaultInKB else { return }
        isAuthenticatingVaultInKB = true
        let reason = uiLanguage == .fr
            ? "Déverrouiller le Coffre Express Kaona"
            : "Unlock Kaona Express Vault"
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let result = await KaonaClipboardVaultStore.authenticateVaultWithBiometrics(reason: reason)
            self.isAuthenticatingVaultInKB = false
            if result.success {
                self.isVaultUnlockedInKB = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.flashClipboardStatusToast(
                    self.uiLanguage == .fr ? "🔓 Coffre déverrouillé (10 min)" : "🔓 Vault unlocked (10 min)"
                )
            } else if result.needsAppFallback {
                let url = self.vaultUnlockAppURL
                if let openCustom = self.proxyOpenCustomURL {
                    openCustom(url)
                } else if let openFn = self.swiftUIOpenURL {
                    openFn(url)
                }
            }
        }
    }

    public func lockVaultFromKeyboard() {
        UIDevice.current.playInputClick()
        fireKeyHaptic()
        KaonaClipboardVaultStore.lockVaultImmediately()
        isVaultUnlockedInKB = false
        flashClipboardStatusToast(
            uiLanguage == .fr ? "🔒 Coffre verrouillé" : "🔒 Vault locked"
        )
    }

    public func openAppClipboardVaultManager() {
        UIDevice.current.playInputClick()
        if let url = URL(string: "kaonaspeech://clipboard-vault") {
            if let openCustom = proxyOpenCustomURL {
                openCustom(url)
            } else if let openFn = swiftUIOpenURL {
                openFn(url)
            }
        }
    }

    private func flashClipboardStatusToast(_ text: String) {
        clipboardStatusToast = text
        clipboardToastDismissTask?.cancel()
        clipboardToastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            if self?.clipboardStatusToast == text {
                self?.clipboardStatusToast = ""
            }
        }
    }

    public func performClipboardAction(_ mode: String) {
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        let rawClip = (UIPasteboard.general.hasStrings ? (UIPasteboard.general.string ?? "") : clipboardPreview)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawClip.isEmpty else { return }

        if mode == "clean_paste" {
            let clean = KaonaSmartReplyEngine.cleanClipboardTextLocally(rawClip)
            insertSmartReplyTemplate(clean, replaceExistingDraft: false)
            return
        }

        isRunningAI = true
        aiStatusHint = ""
        let lang = uiLanguage
        Task { @MainActor in
            let transformed = await KaonaSmartReplyEngine.transformClipboard(rawClip, mode: mode, lang: lang)
            self.isRunningAI = false
            if let out = transformed, !out.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.insertSmartReplyTemplate(out, replaceExistingDraft: false)
            } else {
                self.aiStatusHint = lang == .fr
                    ? "IA indisponible (ouvre Kaona Flow ou vérifie le réseau)"
                    : "AI unavailable (open Kaona Flow or check network)"
            }
        }
    }

    public func refreshContextualSmartReplies() {
        syncAIDraftAndConversationState()
        let draft = aiDraftPreview
        let incoming = aiConversationPreview
        guard draft.count >= 2 || incoming.count >= 3 else {
            smartReplyItems = []
            return
        }

        isRunningAI = true
        aiStatusHint = ""
        let lang = uiLanguage
        Task { @MainActor in
            let generated = await KaonaSmartReplyEngine.generateContextualSuggestions(
                draftText: draft,
                incomingContext: incoming,
                lang: lang
            )
            self.isRunningAI = false
            self.smartReplyItems = generated
        }
    }

    public func performKeyboardAIRewrite(_ action: KaonaKeyboardAIAction) {
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        syncAIDraftAndConversationState()

        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let rawSel = proxyReadSelectedText?() ?? ""
        let trimmedSel = rawSel.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullFieldText = ((before ?? typingEngine.shadowBefore) + rawSel + (after ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let targetToRewrite = !trimmedSel.isEmpty ? trimmedSel : aiDraftPreview.isEmpty ? fullFieldText : aiDraftPreview

        // If user selected text or wrote a draft, rewrite `targetToRewrite` (and replace ONLY the active selection if highlighted!)
        if !targetToRewrite.isEmpty && !(aiTreatSelectionAsIncoming && !trimmedSel.isEmpty) {
            if aiUndoSnapshot == nil {
                aiUndoSnapshot = fullFieldText
            }
            aiStatusHint = ""
            aiAppliedBadge = ""
            isRunningAI = true
            let lang = uiLanguage
            let convCtx = aiConversationPreview
            let hadActiveSelection = !trimmedSel.isEmpty
            Task { @MainActor in
                let rewritten = await KaonaSmartReplyEngine.rewriteText(
                    targetToRewrite,
                    conversationContext: convCtx,
                    action: action,
                    lang: lang
                )
                self.isRunningAI = false
                if let rewritten = rewritten, !rewritten.isEmpty {
                    let liveSel = (self.proxyReadSelectedText?() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if hadActiveSelection && !liveSel.isEmpty {
                        // Native UIKit `insertText` atomically replaces ONLY `selectedTextRange`, keeping surrounding text intact!
                        self.proxyInsertText?(rewritten)
                        let (bNow, _) = self.proxyReadContext?() ?? (nil, nil)
                        self.typingEngine.syncFromHostDocument(before: bNow ?? rewritten)
                    } else {
                        self.typingEngine.replaceCurrentFieldText(
                            with: rewritten,
                            proxyDeleteBackward: { [weak self] in self?.proxyDeleteBackward?() },
                            proxyMoveCursor: { [weak self] delta in self?.proxyMoveCursor?(delta) },
                            proxyInsertText: { [weak self] txt in self?.proxyInsertText?(txt) },
                            readHostContext: { [weak self] in self?.proxyReadContext?() ?? (nil, nil) }
                        )
                    }
                    self.aiDraftPreview = rewritten
                    self.aiAppliedBadge = "✓ \(action.title(for: lang))"
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.canvasView?.syncAutoShiftFromEngine()
                    self.refreshQuickType()
                } else {
                    self.aiStatusHint = lang == .fr
                        ? "IA indisponible (ouvre Kaona Flow ou vérifie la connexion)"
                        : "AI unavailable (open Kaona Flow or check connection)"
                }
            }
            return
        }

        // Compose box is empty, but user has an incoming conversation message (copied or screen-captured)
        // and tapped Translate / Concise -> act on the incoming message directly!
        if !aiConversationPreview.isEmpty {
            aiStatusHint = ""
            aiAppliedBadge = ""
            isRunningAI = true
            let lang = uiLanguage
            let incoming = aiConversationPreview
            Task { @MainActor in
                let transformed = await KaonaSmartReplyEngine.rewriteText(
                    incoming,
                    conversationContext: nil,
                    action: action,
                    lang: lang
                )
                self.isRunningAI = false
                if let transformed = transformed, !transformed.isEmpty {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.smartReplyItems = [transformed]
                    self.aiAppliedBadge = "✓ \(action.title(for: lang))"
                } else {
                    self.aiStatusHint = lang == .fr
                        ? "IA indisponible (ouvre Kaona Flow ou vérifie la connexion)"
                        : "AI unavailable (open Kaona Flow or check connection)"
                }
            }
            return
        }

        aiStatusHint = KaonaL10n.tr("kb.ai.empty_field", uiLanguage)
    }

    public func insertSmartReplyTemplate(_ reply: String, replaceExistingDraft: Bool = true) {
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let rawSel = proxyReadSelectedText?() ?? ""
        let trimmedSel = rawSel.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingFull = ((before ?? typingEngine.shadowBefore) + rawSel + (after ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if replaceExistingDraft && !trimmedSel.isEmpty && !aiTreatSelectionAsIncoming {
            // Replace ONLY the highlighted selection in 1 atomic UIKit call!
            if aiUndoSnapshot == nil {
                aiUndoSnapshot = existingFull
            }
            proxyInsertText?(cleaned)
            let (bNow, _) = proxyReadContext?() ?? (nil, nil)
            typingEngine.syncFromHostDocument(before: bNow ?? cleaned)
            aiDraftPreview = cleaned
        } else if replaceExistingDraft && !aiDraftPreview.isEmpty && aiConversationSource != "mail" {
            // When user started typing a rough draft and picked one of the 3 polished versions,
            // replace the rough draft cleanly instead of appending onto it!
            if aiUndoSnapshot == nil {
                aiUndoSnapshot = existingFull
            }
            typingEngine.replaceCurrentFieldText(
                with: cleaned,
                proxyDeleteBackward: { [weak self] in self?.proxyDeleteBackward?() },
                proxyMoveCursor: { [weak self] delta in self?.proxyMoveCursor?(delta) },
                proxyInsertText: { [weak self] txt in self?.proxyInsertText?(txt) },
                readHostContext: { [weak self] in self?.proxyReadContext?() ?? (nil, nil) }
            )
            aiDraftPreview = cleaned
        } else {
            let needsLeadSpace: Bool
            if let last = typingEngine.shadowBefore.last {
                needsLeadSpace = !last.isWhitespace && !last.isNewline
            } else {
                needsLeadSpace = false
            }
            let payload = (needsLeadSpace ? " " : "") + cleaned
            proxyInsertText?(payload)
            typingEngine.appendInserted(payload)
            aiDraftPreview = cleaned
        }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
        page = .letters
        canvasView?.page = .letters
    }

    public func syncAppearanceOnly(_ proxy: UITextDocumentProxy, traitStyle: UIUserInterfaceStyle) {
        lastHostKeyboardAppearance = proxy.keyboardAppearance ?? .default
        if traitStyle != .unspecified {
            lastHostTraitStyle = traitStyle
        }
        recomputeResolvedDark()
    }

    public func syncFromHostProxy(
        _ proxy: UITextDocumentProxy,
        traitStyle: UIUserInterfaceStyle,
        allowShadowOverwrite: Bool = false
    ) {
        // 1. Appearance (.dark vs .light) — Multi-source Apple `UIKBRenderConfig` parity
        lastHostKeyboardAppearance = proxy.keyboardAppearance ?? .default
        if traitStyle != .unspecified {
            lastHostTraitStyle = traitStyle
        }
        recomputeResolvedDark()

        // 2. Keyboard Type & Autocapitalization
        let kbType = proxy.keyboardType ?? .default
        let prevKbType = currentKeyboardType
        currentKeyboardType = kbType
        currentAutocapType = proxy.autocapitalizationType ?? .sentences

        if prevKbType != kbType {
            switch kbType {
            case .numberPad, .decimalPad, .numbersAndPunctuation, .phonePad:
                if page == .letters {
                    page = .numbers
                    canvasView?.page = .numbers
                }
            default:
                if (prevKbType == .numberPad || prevKbType == .decimalPad || prevKbType == .numbersAndPunctuation || prevKbType == .phonePad) && page == .numbers {
                    page = .letters
                    canvasView?.page = .letters
                }
            }
        }

        // 3. Return Key Label & Apple System Blue / SF Symbol Styling
        let retType = proxy.returnKeyType ?? .default
        currentReturnKeyType = retType
        let (label, isBlue, isDefIcon) = Self.resolveReturnKeyAppearance(retType, lang: uiLanguage)
        if returnKeyLabel != label { returnKeyLabel = label }
        if isReturnActionBlue != isBlue { isReturnActionBlue = isBlue }
        if isDefaultReturnIcon != isDefIcon { isDefaultReturnIcon = isDefIcon }

        let enablesAuto = proxy.enablesReturnKeyAutomatically ?? false
        let enabled = enablesAuto ? proxy.hasText : true
        if isReturnEnabled != enabled { isReturnEnabled = enabled }

        canvasView?.updateReturnAppearance(
            label: label,
            isActionBlue: isBlue,
            isEnabled: enabled,
            isDefaultIcon: isDefIcon
        )

        // 4. Sync shadow text buffer & evaluate App-Aware Pokémon GO / Unity Search Field Context
        // Protect `typingEngine.shadowBefore` & `pendingUndo` from asynchronous XPC lag (`textDidChange` / `selectionDidChange`)
        // during active typing so rapid Spacebar auto-correction and Backspace undo never lose characters!
        // Secure entry or a password / one-time-code content type. Updated before the
        // fast typing path below returns, so a new password field is known from its first key.
        let isSecure = KaonaSharedConfig.isSensitiveInputField(
            isSecureTextEntry: proxy.isSecureTextEntry,
            textContentTypeRaw: kaonaContentTypeRaw(of: proxy)
        )
        if currentIsSecureField != isSecure {
            currentIsSecureField = isSecure
            if isSecure {
                // Nothing typed or dictated before may be learned from this field.
                autoLearnEvalTask?.cancel()
                autoLearnDismissTask?.cancel()
                autoLearnCandidate = nil
                lastInjectedSnapshot = ""
            }
        }
        let rawSelCheck = (proxy.selectedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let nextHasSel = !isSecure && rawSelCheck.count >= 3
        if hasSelectedTextForRephrase != nextHasSel {
            hasSelectedTextForRephrase = nextHasSel
        }
        if isApplyingProgrammaticStreamDiff {
            return
        }

        // ZERO-STALL FAST PATH DURING RAPID TYPING:
        // Every `insertText` fires BOTH `textDidChange` AND `selectionDidChange`.
        // During active typing (< 0.28s since a local keystroke), our local `shadowBefore`, auto-shift, and coalesced QuickType
        // are ALREADY 100% authoritative — skip synchronous `documentContextBeforeInput` XPC, Keychain IPC, and duplicate QuickType work!
        let elapsedSinceKeystroke = CACurrentMediaTime() - lastLocalKeystrokeTime
        if !allowShadowOverwrite && !isLiveFieldStreamActive && elapsedSinceKeystroke < 0.28 {
            if elapsedSinceKeystroke > 0.18 && !proxy.hasText && typingEngine.shadowBefore.count >= 4 {
                if isQuickRephraseArmed {
                    invalidateQuickRephraseOnManualTyping()
                }
                typingEngine.syncFromHostDocument(before: "")
                canvasView?.syncAutoShiftFromEngine()
                scheduleQuickTypeRefresh(immediate: true)
            }
            return
        }

        let beforeInput = proxy.documentContextBeforeInput
        let afterInput = proxy.documentContextAfterInput
        let hostWasClearedAfterSend = elapsedSinceKeystroke > 0.18
            && !proxy.hasText
            && (beforeInput ?? "").isEmpty
            && (afterInput ?? "").isEmpty
            && typingEngine.shadowBefore.count >= 4
        if hostWasClearedAfterSend && isQuickRephraseArmed {
            invalidateQuickRephraseOnManualTyping()
        }
        if allowShadowOverwrite || (!isLiveFieldStreamActive && (elapsedSinceKeystroke > 0.55 || hostWasClearedAfterSend)) {
            typingEngine.syncFromHostDocument(before: beforeInput)
        }
        // NOTE: NEVER write `cursorBeforeText` / `cursorAfterText` to Keychain on every keystroke!
        // They are explicitly persisted right before starting dictation (`prepareColdStartFromKeyboard`, `triggerVoiceAction`, `startDirectVoiceEdit`).

        let isAutocorrNo = (proxy.autocorrectionType == .no)
        let contentType = proxy.textContentType
        let hasContent = (contentType != nil)
        currentIsAutocorrectDisabledByHost = isAutocorrNo
        if let ct = contentType {
            currentIsTechnicalContentType = (
                ct == .username
                || ct == .password
                || ct == .newPassword
                || ct == .oneTimeCode
                || ct == .emailAddress
                || ct == .URL
            )
        } else {
            currentIsTechnicalContentType = false
        }

        // Automatic Style Profile context hint based on host field traits (`.emailAddress` -> Mail Pro, default -> Perso)
        let hostStyleHint: String = {
            if kbType == .emailAddress || proxy.textContentType == .emailAddress {
                return "work_email"
            } else {
                return "personal"
            }
        }()
        if detectedHostStyleHint != hostStyleHint {
            detectedHostStyleHint = hostStyleHint
            KaonaSharedConfig.activeHostStyleHint = hostStyleHint
        }

        if allowShadowOverwrite {
            let pogoAuth = KaonaSharedConfig.isPokemonGoAuthorizedUser
            if isPogoAuthorized != pogoAuth {
                isPogoAuthorized = pogoAuth
            }
            cachedPogoHostActive = pogoAuth ? KaonaSharedConfig.isPokemonGoHostActive : false
        }

        if isPogoAuthorized && settings.pokemonGoModeEnabled && !isSecure {
            let shortcutActive = cachedPogoHostActive
            let ctx = KaonaPogoSearchCatalog.evaluateContext(
                beforeText: beforeInput ?? "",
                keyboardType: kbType == .default ? .defaultKeyboard : .nonDefault,
                isAutocorrectDisabledByHost: isAutocorrNo,
                isSearchOrDoneReturnKey: (retType == .done || retType == .search),
                isSecureField: isSecure,
                hasContentType: hasContent,
                shortcutHostFlagActive: shortcutActive
            )
            if isLikelyPogoField != ctx.isGameOrSearchField {
                isLikelyPogoField = ctx.isGameOrSearchField
            }

            // Unity TouchScreenKeyboard signature in Pokémon GO: `.default` keyboard + `.no` autocorrect + `.done` ("Terminé") + nil contentType!
            let isUnityDoneSearchBar = (kbType == .default && !hasContent && isAutocorrNo && retType == .done)
            let shouldAutoActivate = shortcutActive || ctx.hasExplicitPogoSyntax || isUnityDoneSearchBar || userManuallyEnabledPogoBar
            let nextActive = shouldAutoActivate && !userManuallyDismissedPogoBar
            if isPogoBarActive != nextActive {
                isPogoBarActive = nextActive
                if nextActive {
                    triggerBackgroundPogoProfileSync(force: false)
                }
            }
        } else {
            if isLikelyPogoField { isLikelyPogoField = false }
            if isPogoBarActive { isPogoBarActive = false }
        }

        if page == .aiAssistant {
            let prevDraft = aiDraftPreview
            let prevConv = aiConversationPreview
            syncAIDraftAndConversationState()
            if (aiDraftPreview != prevDraft || aiConversationPreview != prevConv) && !isRunningAI {
                refreshContextualSmartReplies()
            }
        }

        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
    }

    private static func resolveReturnKeyAppearance(_ type: UIReturnKeyType, lang: KaonaUILanguage) -> (String, Bool, Bool) {
        switch type {
        case .go, .route:
            return (KaonaL10n.returnGoLabel(lang), true, false)
        case .google, .search, .yahoo:
            return (KaonaL10n.returnSearchLabel(lang), true, false)
        case .join, .continue:
            return (KaonaL10n.returnNextLabel(lang), true, false)
        case .next:
            return (KaonaL10n.returnNextLabel(lang), false, false)
        case .send:
            return (KaonaL10n.returnSendLabel(lang), true, false)
        case .done:
            return (KaonaL10n.finishButton(lang), true, false)
        case .emergencyCall:
            return ("SOS", true, false)
        default:
            // iOS 18 French/English keyboard renders SF Symbol `return.left` on `.default`!
            return (KaonaL10n.returnDefaultLabel(lang), false, true)
        }
    }

    // MARK: - QuickType Tap Handler
    public func selectQuickTypeSlot(_ slot: QuickTypeSlot) {
        markLocalKeystroke()
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        typingEngine.acceptQuickTypeSlot(
            slot,
            proxyDeleteBackward: { [weak self] in self?.proxyDeleteBackward?() },
            proxyInsertText: { [weak self] text in self?.proxyInsertText?(text) }
        )
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
    }

    // MARK: - v3.4 Style Profile, Direct Voice Edit (`🪄`) & Ask Kaona Memory (`🧠`)
    public var hasEditableDraftInField: Bool {
        !currentIsSecureField
            && !isPogoBarActive
            && (!typingEngine.shadowBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(proxyReadSelectedText?() ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    public func selectStyleProfile(_ profile: KaonaStyleProfile) {
        fireSelectionHaptic()
        selectedStyleProfile = profile
        selectedCustomStyleId = ""
        var updated = KaonaSharedConfig.keyboardSettings
        updated.defaultStyleProfile = profile
        updated.selectedCustomStyleId = ""
        KaonaSharedConfig.keyboardSettings = updated
        settings = updated
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
    }

    public func selectCustomStyleProfile(_ custom: KaonaSyncedStyleProfile) {
        fireSelectionHaptic()
        var updated = KaonaSharedConfig.keyboardSettings
        if selectedCustomStyleId == custom.id {
            selectedCustomStyleId = ""
            updated.selectedCustomStyleId = ""
        } else {
            selectedCustomStyleId = custom.id
            updated.selectedCustomStyleId = custom.id
        }
        KaonaSharedConfig.keyboardSettings = updated
        settings = updated
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
    }

    // MARK: - v3.7 1-Tap Top-Bar Quick Rephrase (`🔄 Reformuler` `#1/4` + `↶` 0ms Undo)
    public func armQuickRephrase(for injectedText: String, durationSeconds: TimeInterval = 22.0) {
        let trimmed = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentIsSecureField,
              !isPogoBarActive,
              trimmed.count >= 4,
              !KaonaPogoSearchCatalog.isLikelyPogoSearchString(trimmed) else {
            invalidateQuickRephraseOnManualTyping()
            return
        }
        quickRephraseGenerationId = UUID()
        isGeneratingQuickRephrase = false
        quickRephraseVariants = []
        quickRephraseIndex = 0
        quickRephraseActiveText = injectedText
        quickRephraseUsesSelectionOnFirstSwap = false
        isQuickRephraseArmed = true
        scheduleQuickRephraseExpiry(seconds: durationSeconds)
    }

    private func scheduleQuickRephraseExpiry(seconds: TimeInterval) {
        quickRephraseExpiryTask?.cancel()
        quickRephraseExpiryTask = Task { @MainActor [weak self] in
            let ns = UInt64(max(1.0, seconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self = self else { return }
            if !self.isGeneratingQuickRephrase {
                self.invalidateQuickRephraseOnManualTyping()
            }
        }
    }

    public func invalidateQuickRephraseOnManualTyping() {
        quickRephraseExpiryTask?.cancel()
        quickRephraseExpiryTask = nil
        quickRephraseGenerationId = UUID()
        if isGeneratingQuickRephrase { isGeneratingQuickRephrase = false }
        if !quickRephraseVariants.isEmpty { quickRephraseVariants = [] }
        if quickRephraseIndex != 0 { quickRephraseIndex = 0 }
        if !quickRephraseActiveText.isEmpty { quickRephraseActiveText = "" }
        quickRephraseUsesSelectionOnFirstSwap = false
        if isQuickRephraseArmed { isQuickRephraseArmed = false }
    }

    public func dismissQuickRephrase() {
        fireSelectionHaptic()
        invalidateQuickRephraseOnManualTyping()
    }

    public func undoQuickRephrase() {
        guard quickRephraseVariants.count > 1, quickRephraseIndex > 0 else { return }
        let (beforeRaw, _) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let beforeNow = (beforeRaw ?? typingEngine.shadowBefore).precomposedStringWithCanonicalMapping
        let activeNorm = quickRephraseActiveText.precomposedStringWithCanonicalMapping
        guard !activeNorm.isEmpty, beforeNow.hasSuffix(activeNorm) else {
            invalidateQuickRephraseOnManualTyping()
            return
        }
        let original = quickRephraseVariants[0]
        applyLcpDiffInField(from: quickRephraseActiveText, to: original)
        quickRephraseActiveText = original
        quickRephraseIndex = 0
        lastInjectedSnapshot = original
        lastInjectedAt = Date()
        if let lb = proxyReadContext?().0 {
            typingEngine.shadowBefore = lb
        } else {
            typingEngine.shadowBefore = String(beforeNow.dropLast(activeNorm.count)) + original
        }
        scheduleQuickRephraseExpiry(seconds: 16.0)
        fireSelectionHaptic()
        canvasView?.syncAutoShiftFromEngine()
    }

    public func triggerOrCycleQuickRephrase() {
        guard !isGeneratingQuickRephrase, !currentIsSecureField else { return }

        // Instant 0ms RAM cycle when variants are already cached (`#1/4` -> `#2/4` -> `#3/4` -> `#4/4` -> `Original`)
        if quickRephraseVariants.count > 1 {
            let (beforeRaw, _) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
            let beforeNow = (beforeRaw ?? typingEngine.shadowBefore).precomposedStringWithCanonicalMapping
            let activeNorm = quickRephraseActiveText.precomposedStringWithCanonicalMapping
            guard !activeNorm.isEmpty, beforeNow.hasSuffix(activeNorm) else {
                invalidateQuickRephraseOnManualTyping()
                return
            }
            let nextIdx = (quickRephraseIndex + 1) % quickRephraseVariants.count
            let nextText = quickRephraseVariants[nextIdx]
            applyLcpDiffInField(from: quickRephraseActiveText, to: nextText)
            quickRephraseActiveText = nextText
            quickRephraseIndex = nextIdx
            lastInjectedSnapshot = nextText
            lastInjectedAt = Date()
            if let lb = proxyReadContext?().0 {
                typingEngine.shadowBefore = lb
            } else {
                typingEngine.shadowBefore = String(beforeNow.dropLast(activeNorm.count)) + nextText
            }
            scheduleQuickRephraseExpiry(seconds: 20.0)
            fireSelectionHaptic()
            canvasView?.syncAutoShiftFromEngine()
            return
        }

        // First tap: inspect selected text first, otherwise use the freshly injected dictation segment
        let rawSel = proxyReadSelectedText?() ?? ""
        let trimmedSel = rawSel.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceText: String
        let usesSelection: Bool
        if trimmedSel.count >= 3 {
            sourceText = rawSel
            usesSelection = true
        } else {
            let (beforeRaw, _) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
            let beforeNow = (beforeRaw ?? typingEngine.shadowBefore).precomposedStringWithCanonicalMapping
            let activeNorm = quickRephraseActiveText.precomposedStringWithCanonicalMapping
            guard !activeNorm.isEmpty, beforeNow.hasSuffix(activeNorm) else {
                invalidateQuickRephraseOnManualTyping()
                return
            }
            sourceText = quickRephraseActiveText
            usesSelection = false
        }

        fireMediumHaptic()
        syncAIDraftAndConversationState()
        let convCtx = aiConversationPreview
        let lang = uiLanguage
        let genId = UUID()
        quickRephraseGenerationId = genId
        quickRephraseUsesSelectionOnFirstSwap = usesSelection
        isGeneratingQuickRephrase = true
        quickRephraseExpiryTask?.cancel()

        Task { @MainActor [weak self] in
            let variants = await KaonaSmartReplyEngine.generateQuickRephraseVariants(
                sourceText,
                conversationContext: convCtx,
                lang: lang
            )
            guard let self = self, self.quickRephraseGenerationId == genId else { return }
            self.isGeneratingQuickRephrase = false

            guard let firstVariant = variants.first else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                self.scheduleQuickRephraseExpiry(seconds: 10.0)
                return
            }

            if usesSelection, (self.proxyReadSelectedText?() ?? "") == sourceText {
                self.isApplyingProgrammaticStreamDiff = true
                self.proxyInsertText?(firstVariant)
                self.isApplyingProgrammaticStreamDiff = false
                self.suppressStreamEchoUntil = CACurrentMediaTime() + 0.14
                self.hasSelectedTextForRephrase = false
            } else {
                let (bRaw, _) = self.proxyReadContext?() ?? (self.typingEngine.shadowBefore, nil)
                let bNow = (bRaw ?? self.typingEngine.shadowBefore).precomposedStringWithCanonicalMapping
                let srcNorm = sourceText.precomposedStringWithCanonicalMapping
                guard bNow.hasSuffix(srcNorm) else {
                    self.invalidateQuickRephraseOnManualTyping()
                    return
                }
                self.applyLcpDiffInField(from: sourceText, to: firstVariant)
            }

            self.quickRephraseVariants = [sourceText] + variants
            self.quickRephraseIndex = 1
            self.quickRephraseActiveText = firstVariant
            self.isQuickRephraseArmed = true
            self.lastInjectedSnapshot = firstVariant
            self.lastInjectedAt = Date()
            if let lb = self.proxyReadContext?().0 {
                self.typingEngine.shadowBefore = lb
            }
            self.scheduleQuickRephraseExpiry(seconds: 22.0)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            self.canvasView?.syncAutoShiftFromEngine()
        }
    }

    public func prepareColdDirectVoiceEdit() {
        // A voice edit sends the field's text to the app and the AI; never a password.
        guard !isSensitiveFieldNow else { return }
        syncAIDraftAndConversationState()
        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let sel = proxyReadSelectedText?() ?? ""
        let currentFieldText = ((before ?? typingEngine.shadowBefore) + sel + (after ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if page == .aiAssistant {
            page = .letters
            canvasView?.page = .letters
        }
        if !currentFieldText.isEmpty {
            isVoiceEditMode = true
            KaonaSharedConfig.armPendingVoiceEdit(
                targetText: currentFieldText,
                conversationContext: aiConversationPreview
            )
        }
        prepareColdStartFromKeyboard()
    }

    public func armColdDirectVoiceEdit() {
        prepareColdDirectVoiceEdit()
    }

    public func startDirectVoiceEdit() {
        // Same rule as prepareColdDirectVoiceEdit.
        guard !isSensitiveFieldNow else { return }
        syncAIDraftAndConversationState()
        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let sel = proxyReadSelectedText?() ?? ""
        let currentFieldText = ((before ?? typingEngine.shadowBefore) + sel + (after ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentFieldText.isEmpty else { return }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if page == .aiAssistant {
            page = .letters
            canvasView?.page = .letters
        }
        lastActionTimestamp = Date()
        isVoiceEditMode = true
        KaonaSharedConfig.persistCursorContextForCrossProcess(before: before ?? "", after: after ?? "", sensitive: isSensitiveFieldNow)
        KaonaSharedConfig.armPendingVoiceEdit(
            targetText: currentFieldText,
            conversationContext: aiConversationPreview
        )

        voiceState = "listening"
        livePartial = ""
        configureAdaptivePolling(activeVoice: true)

        guard let url = URL(string: "http://127.0.0.1:28765/start_voice_edit") else { return }
        var req = URLRequest(url: url)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = [
            "target_text": currentFieldText,
            "conversation_context": aiConversationPreview,
            "before_text": before ?? "",
            "after_text": after ?? ""
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        KaonaNetworkGate.dataTask(with: req, session: Self.ipcSession) { [weak self] data, resp, err in
            Task { @MainActor in
                guard let self = self else { return }
                if err != nil || (resp as? HTTPURLResponse)?.statusCode != 200 {
                    self.isDaemonReadyForBackgroundStart = false
                    self.voiceState = "idle"
                    self.configureAdaptivePolling(activeVoice: false)
                    self.openMainAppForDictation()
                    return
                }
                if let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (json["needs_foreground"] as? Bool) == true {
                    self.isDaemonReadyForBackgroundStart = false
                    self.voiceState = "idle"
                    self.configureAdaptivePolling(activeVoice: false)
                    self.openMainAppForDictation()
                }
            }
        }
    }

    public func askKaonaMemoryFromKeyboard(_ presetQuestion: String? = nil) {
        UIDevice.current.playInputClick()
        canvasView?.fireLightKeyHaptic()
        syncAIDraftAndConversationState()

        let q: String
        if let pq = presetQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !pq.isEmpty {
            q = pq
        } else if !aiDraftPreview.isEmpty {
            q = aiDraftPreview
        } else if !aiConversationPreview.isEmpty {
            q = aiConversationPreview
        } else {
            q = uiLanguage == .fr ? "Qu’est-ce que j’ai dicté récemment sur mon PC et mon iPhone ?" : "What did I dictate recently across my PC and iPhone?"
        }

        isMemorySubmodeInAI = true
        isQueryingMemoryInKB = true
        let lang = uiLanguage
        Task { @MainActor in
            let ans = await KaonaMemoryEngine.shared.ask(question: q, filterKind: .all, lang: lang)
            self.isQueryingMemoryInKB = false
            self.memoryAnswerInKB = ans
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    // MARK: - Voice Dictation IPC & Idempotent Delivery
    public func checkPendingKeychainInjection() {
        guard let payload = KaonaSharedConfig.pendingInjection else { return }
        deliverInjectedPayload(
            id: payload.id,
            text: payload.text,
            isReplaceField: payload.isReplaceField,
            badgeLabel: payload.badgeLabel
        )
    }

    private func deliverInjectedPayload(
        id: String,
        text: String,
        isReplaceField: Bool = false,
        badgeLabel: String? = nil
    ) {
        guard !text.isEmpty, id != lastDeliveredInjectionId else {
            KaonaSharedConfig.acknowledgeInjection(id: id)
            return
        }
        lastDeliveredInjectionId = id
        KaonaSharedConfig.acknowledgeInjection(id: id)
        acknowledgeDaemonInjection(id: id)

        let (beforePre, afterPre) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let currentFull = ((beforePre ?? typingEngine.shadowBefore) + (afterPre ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if isReplaceField {
            invalidateQuickRephraseOnManualTyping()
            if isLiveFieldStreamActive {
                rollbackLiveFieldStreamIfNeeded()
            }
            if !currentFull.isEmpty {
                aiUndoSnapshot = currentFull
                showTopBarUndo = true
                topBarUndoDismissTask?.cancel()
                topBarUndoDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 14_000_000_000)
                    self?.showTopBarUndo = false
                }
            }
            typingEngine.replaceCurrentFieldText(
                with: text,
                proxyDeleteBackward: { [weak self] in self?.proxyDeleteBackward?() },
                proxyMoveCursor: { [weak self] delta in self?.proxyMoveCursor?(delta) },
                proxyInsertText: { [weak self] txt in self?.proxyInsertText?(txt) },
                readHostContext: { [weak self] in self?.proxyReadContext?() ?? (nil, nil) }
            )
            aiDraftPreview = text
            aiAppliedBadge = badgeLabel ?? "🪄"
            autoLearnCandidate = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else if isLiveFieldStreamActive && !liveStreamedTextInField.isEmpty {
            let candidateFinal: String
            if liveStreamLeadingSep == " " && !text.hasPrefix(" ") {
                candidateFinal = " " + text
            } else if liveStreamLeadingSep.isEmpty && text.hasPrefix(" ") {
                candidateFinal = String(text.dropFirst())
            } else {
                candidateFinal = text
            }
            let streamedWords = liveStreamedTextInField.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.count
            // Anti-reformulation guard: NEVER let a late dictation payload paraphrase, truncate, or reply to what the user just dictated!
            let isUnexpectedRewrite = Self.isUnexpectedPostDictationReformulation(
                streamed: liveStreamedTextInField,
                candidate: candidateFinal
            )
            let targetFinal = isUnexpectedRewrite ? liveStreamedTextInField : candidateFinal
            if targetFinal != liveStreamedTextInField {
                let fullBeforeDiff = proxyReadContext?().0 ?? typingEngine.shadowBefore
                if !fullBeforeDiff.isEmpty && streamedWords >= 4 {
                    aiUndoSnapshot = fullBeforeDiff
                    showTopBarUndo = true
                    topBarUndoDismissTask?.cancel()
                    topBarUndoDismissTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 14_000_000_000)
                        self?.showTopBarUndo = false
                    }
                }
                applyLcpDiffInField(from: liveStreamedTextInField, to: targetFinal)
            }
            liveStreamedTextInField = ""
            isLiveFieldStreamActive = false
            lastFinalizedLiveStreamAt = Date().timeIntervalSince1970
            lastFinalizedLiveStreamText = targetFinal
            lastInjectedSnapshot = targetFinal
            lastInjectedAt = Date()
            autoLearnCandidate = nil
            if let lb = proxyReadContext?().0 {
                typingEngine.shadowBefore = lb
            } else {
                typingEngine.shadowBefore = preDictationBeforeContext + targetFinal
            }
            armQuickRephrase(for: targetFinal)
        } else {
            // Guard against late duplicate/reformulated post-dictation injections arriving seconds after the live stream already finalized in-field!
            let recentlyFinalizedLive = (Date().timeIntervalSince1970 - lastFinalizedLiveStreamAt) < 12.0
                && !lastFinalizedLiveStreamText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if recentlyFinalizedLive {
                let currentShadow = (beforePre ?? typingEngine.shadowBefore).precomposedStringWithCanonicalMapping
                let finalizedNorm = lastFinalizedLiveStreamText.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
                if currentShadow.contains(finalizedNorm) {
                    isLiveFieldStreamActive = false
                    liveStreamedTextInField = ""
                    isVoiceEditMode = false
                    voiceState = "idle"
                    livePartial = ""
                    configureAdaptivePolling(activeVoice: false)
                    return
                }
            }
            isLiveFieldStreamActive = false
            liveStreamedTextInField = ""
            preDictationPrefixLen = (beforePre ?? typingEngine.shadowBefore).count
            lastInjectedSnapshot = text
            lastInjectedAt = Date()
            autoLearnCandidate = nil
            proxyInsertText?(text)
            typingEngine.appendInserted(text)
            armQuickRephrase(for: text)
        }

        isVoiceEditMode = false
        voiceState = "idle"
        livePartial = ""
        configureAdaptivePolling(activeVoice: false)
        canvasView?.syncAutoShiftFromEngine()
        refreshQuickType()
    }

    private func acknowledgeDaemonInjection(id: String) {
        guard let url = URL(string: "http://127.0.0.1:28765/ack_inject") else { return }
        var req = URLRequest(url: url)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["id": id])
        KaonaNetworkGate.dataTask(with: req, session: Self.ipcSession) { _, _, _ in }
    }

    public func pollDaemonState() {
        if isDirectKeyboardDictationActive { return }
        guard !isPollingInFlight, let url = URL(string: "http://127.0.0.1:28765/state") else { return }
        isPollingInFlight = true
        var req = URLRequest(url: url)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        KaonaNetworkGate.dataTask(with: req, session: Self.ipcSession) { [weak self] data, resp, err in
            Task { @MainActor in
                guard let self = self else { return }
                self.isPollingInFlight = false
                // A reply that was already on its way when in-keyboard dictation started.
                if self.isDirectKeyboardDictationActive { return }
                guard err == nil,
                      let http = resp as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    if self.isDaemonReadyForBackgroundStart {
                        self.isDaemonReadyForBackgroundStart = false
                    }
                    return
                }

                let warm = (json["mic_hw_warm"] as? Bool) ?? (json["standby_warm"] as? Bool) ?? false
                if self.isDaemonReadyForBackgroundStart != warm {
                    self.isDaemonReadyForBackgroundStart = warm
                }

                // Live cross-process mirror of the Pokémon GO mode (PogoSphere profile chosen in Settings)
                if let hasTok = json["kaona_has_token"] as? Bool {
                    let authedEmail = ((json["kaona_email"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    KaonaSharedConfig.sharedDefaults.set(hasTok, forKey: "kaona_ipc_has_token")
                    KaonaSharedConfig.sharedDefaults.set(authedEmail, forKey: "kaona_ipc_authed_email")
                    let pogoAuth = KaonaSharedConfig.isPokemonGoAuthorizedUser
                    if self.isPogoAuthorized != pogoAuth {
                        self.isPogoAuthorized = pogoAuth
                        self.refreshQuickType()
                    }
                }

                if let ve = json["is_voice_edit"] as? Bool, self.isVoiceEditMode != ve {
                    self.isVoiceEditMode = ve
                }

                if let tmSec = json["time_machine_sec"] as? Int, self.daemonTimeMachineSeconds != tmSec {
                    self.daemonTimeMachineSeconds = tmSec
                }

                if let lfs = json["live_field_stream"] as? Bool, self.liveFieldStreamingEnabled != lfs {
                    self.liveFieldStreamingEnabled = lfs
                    self.settings.liveFieldStreamingDictation = lfs
                }

                if let cSeq = json["cancel_seq"] as? Int, cSeq > self.lastSeenCancelSeq {
                    self.lastSeenCancelSeq = cSeq
                    KaonaSharedConfig.sharedDefaults.set(cSeq, forKey: "kaona_cancel_seq")
                    self.rollbackLiveFieldStreamIfNeeded()
                }

                if let pendingText = json["pending_text"] as? String, !pendingText.isEmpty {
                    let pid = (json["pending_id"] as? String) ?? UUID().uuidString
                    let isRep = (json["pending_is_replace"] as? Bool) ?? false
                    let badge = json["pending_badge"] as? String
                    self.deliverInjectedPayload(id: pid, text: pendingText, isReplaceField: isRep, badgeLabel: badge)
                }

                if Date().timeIntervalSince(self.lastActionTimestamp) >= 0.45 {
                    if let st = json["state"] as? String, st != self.voiceState {
                        self.voiceState = st
                        self.configureAdaptivePolling(activeVoice: st == "listening" || st == "processing")
                        if st == "injected" || st == "idle" {
                            self.checkPendingKeychainInjection()
                            if st == "idle" && self.isLiveFieldStreamActive {
                                // Commit any in-field streamed dictation in place rather than backspacing it out on post-finish `idle`!
                                self.finalizeLiveStreamAsCommittedIfNeeded()
                            }
                        }
                    }
                }

                if self.voiceState == "listening", let b = json["bars"] as? [Double], b.count == 16 {
                    self.bars = b
                }

                if let lp = json["live_partial"] as? String {
                    if lp != self.livePartial {
                        self.livePartial = lp
                    }
                    if self.voiceState == "listening" && !lp.isEmpty {
                        self.applyLivePartialToHostField(lp)
                    }
                }
            }
        }
    }

    public func prepareColdStartFromKeyboard() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        KaonaSharedConfig.persistCursorContextForCrossProcess(before: before ?? "", after: after ?? "", sensitive: isSensitiveFieldNow)
        if isPogoBarActive || isLikelyPogoField {
            KaonaSharedConfig.recordForegroundHostApp(id: "pokemongo")
        }
        // Clear any stale non-autohop pending launch action so `.onOpenURL(autohop=1)` runs cleanly and auto-returns to the host app!
        KaonaSharedConfig.setSharedKeychainString(nil, forKey: "kaona_pending_launch_action")
    }

    public func openMainAppForDictation() {
        prepareColdStartFromKeyboard()
        if let openProxy = proxyOpenMainApp {
            openProxy()
        } else if let openFn = swiftUIOpenURL {
            openFn(coldStartDictationURL)
        }
    }

    // MARK: - v3.10 Zero-App-Switch Direct In-Keyboard Dictation (hidden `WKWebView` getUserMedia capture, iOS 26+)
    public func startDirectInKeyboardDictation() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        invalidateQuickRephraseOnManualTyping()
        isVoiceEditMode = false
        isLiveFieldStreamActive = false
        liveStreamedTextInField = ""
        let (before, _) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        preDictationBeforeContext = before ?? ""

        let res = directMicEngine.start(
            in: proxyDirectCaptureHostView?(),
            hasFullAccess: proxyHasFullAccess?() ?? false,
            language: uiLanguage,
            useBluetoothHFP: settings.useBluetoothMicHFP
        )
        switch res {
        case .starting:
            // The recording UI shows at once; the bars stay flat until `onCaptureStarted`.
            noteDirectDictationDiag("starting")
            isDirectKeyboardDictationActive = true
            isDirectDictationFinalizing = false
            voiceState = "listening"
            livePartial = ""
            bars = Array(repeating: 0.09, count: 16)
            configureAdaptivePolling(activeVoice: false)
            beginLiveFieldStreamIfEligible()
        case .unavailable(let reason):
            fallBackToAppDictation(reason: reason)
        }
    }

    /// In-keyboard capture can't run (or failed to start): say why, then open the app as before.
    private func fallBackToAppDictation(reason: String) {
        directKeyboardMicBlockedByOS = true
        noteDirectDictationDiag("fallback_app: " + reason)
        let fr = uiLanguage == .fr
        let message: String
        if reason == "no_full_access" {
            message = fr ? "Dictée sans app : active « Accès complet » du clavier" : "In-keyboard dictation needs Full Access"
        } else if reason == "mic_permission_denied" || reason.contains("NotAllowedError") {
            message = fr ? "Dictée sans app : micro refusé (" + reason + ")" : "In-keyboard dictation: microphone refused (" + reason + ")"
        } else if reason == "ios_below_26" {
            message = fr ? "Dictée sans app : iOS 26 minimum" : "In-keyboard dictation needs iOS 26"
        } else if reason == "strict_offline_mode" {
            message = fr
                ? "Mode sans réseau strict : la dictée se fait dans l'app, sur l'iPhone"
                : "Strict no-network mode: dictation runs in the app, on the iPhone"
        } else {
            message = (fr ? "Dictée sans app indisponible : " : "In-keyboard dictation unavailable: ") + reason
        }
        lastDirectFallbackMessage = message
        lastDirectFallbackAt = Date()
        showDirectFallbackToast(message)
        openMainAppForDictation()
    }

    private func showDirectFallbackToast(_ message: String) {
        agentToastBanner = message
        agentToastDismissTask?.cancel()
        agentToastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            self?.agentToastBanner = ""
        }
    }

    /// Back from the app after a fallback: the reason shows again, since the switch hid it.
    private func reshowRecentDirectFallbackReasonIfAny() {
        if !lastDirectFallbackMessage.isEmpty {
            let message = lastDirectFallbackMessage
            let isRecent = Date().timeIntervalSince(lastDirectFallbackAt) < 90
            lastDirectFallbackMessage = ""
            if isRecent { showDirectFallbackToast(message) }
            return
        }
        // iOS may have ended this keyboard's process during the switch: the keychain note survives it.
        guard !didCheckPersistedDirectFallback else { return }
        didCheckPersistedDirectFallback = true
        guard let note = KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_diag_direct_kb_mic"),
              let space = note.firstIndex(of: " ") else { return }
        let status = String(note[note.index(after: space)...])
        guard status.hasPrefix("fallback_app: "),
              let stamp = ISO8601DateFormatter().date(from: String(note[..<space])),
              Date().timeIntervalSince(stamp) < 90 else { return }
        let reason = String(status.dropFirst("fallback_app: ".count))
        showDirectFallbackToast((uiLanguage == .fr ? "Dictée sans app indisponible : " : "In-keyboard dictation unavailable: ") + reason)
    }

    /// Last in-keyboard dictation outcome, kept where the app can read it (shared keychain).
    private func noteDirectDictationDiag(_ status: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        KaonaSharedConfig.setSharedKeychainString(stamp + " " + status, forKey: "kaona_diag_direct_kb_mic")
    }

    public func stopDirectInKeyboardDictation(insertRawOnly: Bool = false) {
        guard isDirectKeyboardDictationActive, !isDirectDictationFinalizing else { return }
        isDirectDictationFinalizing = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        voiceState = "processing"
        let (beforeNow, afterNow) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let effectiveBefore = isLiveFieldStreamActive ? preDictationBeforeContext : (beforeNow ?? "")
        let lang = uiLanguage
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let finalText = await self.directMicEngine.stopAndFinalize(
                beforeText: effectiveBefore,
                afterText: afterNow,
                insertRawOnly: insertRawOnly,
                language: lang
            )
            // Cancelled (or the keyboard hid) while transcribing: nothing to insert.
            guard self.isDirectKeyboardDictationActive, self.isDirectDictationFinalizing else { return }
            self.isDirectKeyboardDictationActive = false
            self.isDirectDictationFinalizing = false
            let finalizeReport = self.directMicEngine.lastFinalizeReport
            if finalText.isEmpty {
                self.noteDirectDictationDiag("finished_empty " + finalizeReport)
                self.showDirectFallbackToast((self.uiLanguage == .fr ? "Rien transcrit : " : "Nothing transcribed: ") + finalizeReport)
            } else {
                self.noteDirectDictationDiag("finished_ok chars=" + String(finalText.count) + " " + finalizeReport)
            }

            if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if self.isLiveFieldStreamActive && !self.liveStreamedTextInField.isEmpty {
                    let targetFinal: String
                    if self.liveStreamLeadingSep == " " && !finalText.hasPrefix(" ") {
                        targetFinal = " " + finalText
                    } else if self.liveStreamLeadingSep.isEmpty && finalText.hasPrefix(" ") {
                        targetFinal = String(finalText.dropFirst())
                    } else {
                        targetFinal = finalText
                    }
                    if targetFinal != self.liveStreamedTextInField {
                        self.applyLcpDiffInField(from: self.liveStreamedTextInField, to: targetFinal)
                    }
                    self.liveStreamedTextInField = ""
                    self.isLiveFieldStreamActive = false
                    self.lastFinalizedLiveStreamAt = Date().timeIntervalSince1970
                    self.lastFinalizedLiveStreamText = targetFinal
                    self.lastInjectedSnapshot = targetFinal
                    self.lastInjectedAt = Date()
                    if let lb = self.proxyReadContext?().0 {
                        self.typingEngine.shadowBefore = lb
                    } else {
                        self.typingEngine.shadowBefore = self.preDictationBeforeContext + targetFinal
                    }
                    self.armQuickRephrase(for: targetFinal)
                } else {
                    self.isLiveFieldStreamActive = false
                    self.liveStreamedTextInField = ""
                    self.lastInjectedSnapshot = finalText
                    self.lastInjectedAt = Date()
                    self.proxyInsertText?(finalText)
                    self.typingEngine.appendInserted(finalText)
                    self.armQuickRephrase(for: finalText)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                self.rollbackLiveFieldStreamIfNeeded()
            }

            self.voiceState = "idle"
            self.livePartial = ""
            self.bars = Array(repeating: 0.09, count: 16)
            self.canvasView?.syncAutoShiftFromEngine()
            self.refreshQuickType()
        }
    }

    /// Memory warning: drop the idle capture web view; the next dictation makes a new one.
    public func releaseIdleDirectDictationResources() {
        directMicEngine.releaseIdleResources()
    }

    public func cancelDirectInKeyboardDictation() {
        directMicEngine.cancel()
        isDirectKeyboardDictationActive = false
        isDirectDictationFinalizing = false
        rollbackLiveFieldStreamIfNeeded()
        voiceState = "idle"
        livePartial = ""
        bars = Array(repeating: 0.09, count: 16)
    }

    public func triggerVoiceAction(endpoint: String) {
        if isDirectKeyboardDictationActive {
            if endpoint == "/stop" {
                stopDirectInKeyboardDictation(insertRawOnly: false)
                return
            } else if endpoint == "/insert_raw" {
                stopDirectInKeyboardDictation(insertRawOnly: true)
                return
            } else if endpoint == "/cancel" {
                cancelDirectInKeyboardDictation()
                return
            } else if endpoint == "/start" {
                // Already dictating in the keyboard.
                return
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        lastActionTimestamp = Date()

        let (before, after) = proxyReadContext?() ?? (typingEngine.shadowBefore, nil)
        let effectiveBeforeForDaemon = isLiveFieldStreamActive ? preDictationBeforeContext : (before ?? "")
        KaonaSharedConfig.persistCursorContextForCrossProcess(before: effectiveBeforeForDaemon, after: after ?? "", sensitive: isSensitiveFieldNow)

        if endpoint == "/start" {
            invalidateQuickRephraseOnManualTyping()
            isVoiceEditMode = false
            isLiveFieldStreamActive = false
            liveStreamedTextInField = ""
            preDictationBeforeContext = before ?? ""
            KaonaSharedConfig.clearPendingVoiceEdit()
            voiceState = "listening"
            livePartial = ""
            beginLiveFieldStreamIfEligible()
            configureAdaptivePolling(activeVoice: true)
        } else if endpoint == "/stop" {
            voiceState = "processing"
            configureAdaptivePolling(activeVoice: true)
        } else if endpoint == "/insert_raw" {
            if isVoiceEditMode {
                voiceState = "processing"
                configureAdaptivePolling(activeVoice: true)
            } else {
                // Instant 0 ms local escape hatch if daemon hasn't replied yet
                if !livePartial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let fastFormatted = KaonaSharedConfig.applyLocalKaonaRules(
                        rawText: livePartial,
                        beforeText: effectiveBeforeForDaemon,
                        afterText: after
                    )
                    if !fastFormatted.isEmpty {
                        if isLiveFieldStreamActive && !liveStreamedTextInField.isEmpty {
                            let targetFinal = (liveStreamLeadingSep == " " && !fastFormatted.hasPrefix(" "))
                                ? (" " + fastFormatted)
                                : ((liveStreamLeadingSep.isEmpty && fastFormatted.hasPrefix(" ")) ? String(fastFormatted.dropFirst()) : fastFormatted)
                            applyLcpDiffInField(from: liveStreamedTextInField, to: targetFinal)
                            liveStreamedTextInField = ""
                            isLiveFieldStreamActive = false
                            lastInjectedSnapshot = targetFinal
                            lastInjectedAt = Date()
                            autoLearnCandidate = nil
                            if let lb = proxyReadContext?().0 {
                                typingEngine.shadowBefore = lb
                            }
                            armQuickRephrase(for: targetFinal)
                        } else {
                            preDictationPrefixLen = (before ?? typingEngine.shadowBefore).count
                            lastInjectedSnapshot = fastFormatted
                            lastInjectedAt = Date()
                            autoLearnCandidate = nil
                            proxyInsertText?(fastFormatted)
                            typingEngine.appendInserted(fastFormatted)
                            armQuickRephrase(for: fastFormatted)
                        }
                        canvasView?.syncAutoShiftFromEngine()
                        refreshQuickType()
                    }
                }
                isLiveFieldStreamActive = false
                liveStreamedTextInField = ""
                voiceState = "idle"
                livePartial = ""
                configureAdaptivePolling(activeVoice: false)
            }
        } else if endpoint == "/cancel" {
            rollbackLiveFieldStreamIfNeeded()
            isVoiceEditMode = false
            KaonaSharedConfig.clearPendingVoiceEdit()
            voiceState = "idle"
            livePartial = ""
            configureAdaptivePolling(activeVoice: false)
        }

        guard let url = URL(string: "http://127.0.0.1:28765\(endpoint)") else { return }
        var req = URLRequest(url: url)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // From a password field, no context leaves the keyboard and the app is told to keep
        // the dictation out of history, memory, sync and clipboard.
        let sensitiveTarget = isSensitiveFieldNow
        let payload: [String: String] = [
            "before_text": sensitiveTarget ? "" : effectiveBeforeForDaemon,
            "after_text": sensitiveTarget ? "" : (after ?? ""),
            "sensitive": sensitiveTarget ? "1" : "0"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        KaonaNetworkGate.dataTask(with: req, session: Self.ipcSession) { [weak self] data, resp, err in
            Task { @MainActor in
                guard let self = self else { return }
                if err != nil || (resp as? HTTPURLResponse)?.statusCode != 200 {
                    if endpoint == "/start" {
                        // Kaona Flow isn't running: dictate inside the keyboard, no app switch.
                        self.rollbackLiveFieldStreamIfNeeded()
                        self.isDaemonReadyForBackgroundStart = false
                        self.voiceState = "idle"
                        self.configureAdaptivePolling(activeVoice: false)
                        self.startDirectInKeyboardDictation()
                    } else if endpoint == "/stop" {
                        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStopRecord)
                    } else if endpoint == "/cancel" || endpoint == "/insert_raw" {
                        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinCancelRecord)
                    }
                    return
                }
                if let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if endpoint != "/insert_raw",
                       let pendingText = json["pending_text"] as? String, !pendingText.isEmpty {
                        let pid = (json["pending_id"] as? String) ?? UUID().uuidString
                        let isRep = (json["pending_is_replace"] as? Bool) ?? false
                        let badge = json["pending_badge"] as? String
                        self.deliverInjectedPayload(id: pid, text: pendingText, isReplaceField: isRep, badgeLabel: badge)
                    } else if endpoint == "/insert_raw", let pid = json["pending_id"] as? String {
                        // Mark daemon's raw injection ID as already delivered locally so it doesn't double-insert!
                        self.lastDeliveredInjectionId = pid
                        KaonaSharedConfig.acknowledgeInjection(id: pid)
                        self.acknowledgeDaemonInjection(id: pid)
                    }
                    if endpoint == "/start", (json["needs_foreground"] as? Bool) == true {
                        // The app is alive but its microphone isn't warm: dictate inside the keyboard.
                        self.rollbackLiveFieldStreamIfNeeded()
                        self.isDaemonReadyForBackgroundStart = false
                        self.voiceState = "idle"
                        self.configureAdaptivePolling(activeVoice: false)
                        self.startDirectInKeyboardDictation()
                        return
                    }
                    self.isDaemonReadyForBackgroundStart = true
                    if endpoint != "/insert_raw", let st = json["state"] as? String {
                        self.voiceState = st
                        self.configureAdaptivePolling(activeVoice: st == "listening" || st == "processing")
                    }
                }
            }
        }
    }

    public func checkAgentToastBanner() {
        if let toast = KaonaSharedConfig.activeAgentToastForKeyboard, !toast.isEmpty {
            if agentToastBanner != toast {
                agentToastBanner = toast
            }
            agentToastDismissTask?.cancel()
            agentToastDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_200_000_000)
                guard !Task.isCancelled else { return }
                self?.agentToastBanner = ""
            }
        }
    }

    private func registerDarwinListeners() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, obs, _, _, _ in
                guard let obs = obs else { return }
                let coord = Unmanaged<KeyboardSessionCoordinator>.fromOpaque(obs).takeUnretainedValue()
                Task { @MainActor in
                    coord.checkAgentToastBanner()
                    coord.pollDaemonState()
                }
            },
            KaonaSharedConfig.darwinStateChanged as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, obs, _, _, _ in
                guard let obs = obs else { return }
                let coord = Unmanaged<KeyboardSessionCoordinator>.fromOpaque(obs).takeUnretainedValue()
                Task { @MainActor in
                    coord.checkPendingKeychainInjection()
                    coord.pollDaemonState()
                }
            },
            KaonaSharedConfig.darwinTextReady as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, obs, _, _, _ in
                guard let obs = obs else { return }
                let coord = Unmanaged<KeyboardSessionCoordinator>.fromOpaque(obs).takeUnretainedValue()
                Task { @MainActor in
                    coord.reloadSettings()
                }
            },
            KaonaSharedConfig.darwinSettingsChanged as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, obs, _, _, _ in
                guard let obs = obs else { return }
                let coord = Unmanaged<KeyboardSessionCoordinator>.fromOpaque(obs).takeUnretainedValue()
                Task { @MainActor in
                    let sharedLp = KaonaSharedConfig.livePartialShared
                    if !sharedLp.isEmpty && coord.voiceState == "listening" {
                        if coord.livePartial != sharedLp {
                            coord.livePartial = sharedLp
                        }
                        coord.applyLivePartialToHostField(sharedLp)
                    }
                    coord.pollDaemonState()
                }
            },
            KaonaSharedConfig.darwinLivePartialUpdated as CFString,
            nil,
            .deliverImmediately
        )
    }
}

// MARK: - Main UIInputViewController
public final class KeyboardViewController: UIInputViewController {
    private var hostingController: UIHostingController<KaonaKeyboardRootView>?
    private let coordinator = KeyboardSessionCoordinator()
    private var heightConstraint: NSLayoutConstraint?
    private var pageCancellable: AnyCancellable?

    public override func loadView() {
        let kbView = KeyboardInputView()
        kbView.onHierarchyAppearanceChange = { [weak self] in
            self?.syncAppearanceAndProxy()
        }
        self.inputView = kbView
    }

    private func resolveHostInterfaceStyle() -> UIUserInterfaceStyle {
        if coordinator.settings.keyboardThemeMode == "auto" {
            if self.overrideUserInterfaceStyle != .unspecified {
                self.overrideUserInterfaceStyle = .unspecified
            }
            if let kbView = self.inputView, kbView.overrideUserInterfaceStyle != .unspecified {
                kbView.overrideUserInterfaceStyle = .unspecified
            }
        }
        if let kbView = self.inputView, kbView.window != nil {
            let s = kbView.traitCollection.userInterfaceStyle
            if s != .unspecified { return s }
        }
        let vcStyle = self.traitCollection.userInterfaceStyle
        if vcStyle != .unspecified { return vcStyle }
        if let pStyle = self.parent?.traitCollection.userInterfaceStyle, pStyle != .unspecified {
            return pStyle
        }
        if let wStyle = self.viewIfLoaded?.window?.traitCollection.userInterfaceStyle, wStyle != .unspecified {
            return wStyle
        }
        return .unspecified
    }

    private func syncAppearanceAndProxy(allowShadowOverwrite: Bool = false) {
        coordinator.syncFromHostProxy(
            textDocumentProxy,
            traitStyle: resolveHostInterfaceStyle(),
            allowShadowOverwrite: allowShadowOverwrite
        )
    }

    private func syncAppearanceOnlyFromHost() {
        coordinator.syncAppearanceOnly(textDocumentProxy, traitStyle: resolveHostInterfaceStyle())
    }

    public override func viewDidLoad() {
        super.viewDidLoad()

        coordinator.onApplyControllerOverrideStyle = { [weak self] style in
            guard let self = self else { return }
            if self.overrideUserInterfaceStyle != style {
                self.overrideUserInterfaceStyle = style
            }
            if let kbView = self.inputView, kbView.overrideUserInterfaceStyle != style {
                kbView.overrideUserInterfaceStyle = style
            }
        }
        coordinator.onRequestHostAppearanceResync = { [weak self] in
            self?.syncAppearanceOnlyFromHost()
        }
        coordinator.needsInputModeSwitchKey = self.needsInputModeSwitchKey
        coordinator.proxyInsertText = { [weak self] text in
            self?.textDocumentProxy.insertText(text)
        }
        coordinator.proxyDeleteBackward = { [weak self] in
            self?.textDocumentProxy.deleteBackward()
        }
        coordinator.proxyMoveCursor = { [weak self] offset in
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        }
        coordinator.proxyReadContext = { [weak self] in
            guard let self = self else { return (nil, nil) }
            return (self.textDocumentProxy.documentContextBeforeInput, self.textDocumentProxy.documentContextAfterInput)
        }
        coordinator.proxyIsSensitiveField = { [weak self] in
            guard let proxy = self?.textDocumentProxy else { return false }
            return KaonaSharedConfig.isSensitiveInputField(
                isSecureTextEntry: proxy.isSecureTextEntry,
                textContentTypeRaw: kaonaContentTypeRaw(of: proxy)
            )
        }
        coordinator.proxyReadSelectedText = { [weak self] in
            self?.textDocumentProxy.selectedText
        }
        coordinator.proxyOpenMainApp = { [weak self] in
            guard let self = self else { return }
            self.refreshDetectedLiveHostApp()
            self.openURLFromKeyboard(self.coordinator.coldStartDictationURL)
        }
        coordinator.proxyOpenCustomURL = { [weak self] url in
            guard let self = self else { return }
            self.refreshDetectedLiveHostApp()
            self.openURLFromKeyboard(url)
        }
        coordinator.proxyDirectCaptureHostView = { [weak self] in
            self?.view
        }
        coordinator.proxyHasFullAccess = { [weak self] in
            self?.hasFullAccess ?? false
        }
        coordinator.proxyAdvanceInputMode = { [weak self] in
            self?.advanceToNextInputMode()
        }

        let rootView = KaonaKeyboardRootView(coordinator: coordinator)
        let host = UIHostingController(rootView: rootView)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        if #available(iOS 16.4, *) {
            host.safeAreaRegions = []
        }

        addChild(host)
        view.addSubview(host.view)

        let targetHeight = Self.preferredKeyboardHeight(
            forWidth: UIScreen.main.bounds.width,
            showBar: coordinator.showPredictionsBar,
            page: coordinator.page,
            aiExpanded: coordinator.isAIDrawerExpanded,
            emojiSearching: coordinator.isSearchingEmoji
        )
        (self.inputView as? KeyboardInputView)?.targetKeyboardHeight = targetHeight
        self.preferredContentSize = CGSize(width: UIScreen.main.bounds.width, height: targetHeight)
        let hc = view.heightAnchor.constraint(equalToConstant: targetHeight)
        hc.priority = .required
        self.heightConstraint = hc

        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hc
        ])
        host.didMove(toParent: self)
        self.hostingController = host

        pageCancellable = Publishers.CombineLatest3(
            coordinator.$page,
            coordinator.$isAIDrawerExpanded,
            coordinator.$isSearchingEmoji
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] nextPage, nextExpanded, nextEmojiSearching in
                self?.updateKeyboardHeightIfNeeded(
                    overridePage: nextPage,
                    overrideExpanded: nextExpanded,
                    overrideEmojiSearching: nextEmojiSearching
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.disableNativeScrollEdgeBlurs(in: self.view)
                }
            }

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.syncAppearanceOnlyFromHost()
        }

        refreshSystemSupplementaryLexicon()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        coordinator.needsInputModeSwitchKey = self.needsInputModeSwitchKey
        refreshDetectedLiveHostApp()
        coordinator.startLifecycle()
        syncAppearanceAndProxy(allowShadowOverwrite: true)
        refreshSystemSupplementaryLexicon()
        updateKeyboardHeightIfNeeded()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshDetectedLiveHostApp()
        syncAppearanceAndProxy(allowShadowOverwrite: true)
        DispatchQueue.main.async { [weak self] in
            self?.refreshDetectedLiveHostApp()
            self?.syncAppearanceAndProxy(allowShadowOverwrite: false)
        }
    }

    /// Safely detects the live host app hosting this keyboard extension (via zero-crash `responds(to:)` inspection)
    /// so Cold-Start Auto-Return bounces back to the EXACT previous app (Discord, WhatsApp, Messages, Notes, Claude, etc.)
    /// — or passes `__none__` for host apps without a public return URL scheme (e.g. Safari) so it NEVER hijacks to Messages!
    private func refreshDetectedLiveHostApp() {
        var foundBundleId: String? = nil
        let candidateSelectors = ["_hostBundleID", "_hostApplicationBundleIdentifier"]
        let candidateObjects: [NSObject?] = [self.parent, self]
        outerSearch: for obj in candidateObjects {
            guard let targetObj = obj else { continue }
            for selName in candidateSelectors {
                let sel = NSSelectorFromString(selName)
                if targetObj.responds(to: sel),
                   let unmanaged = targetObj.perform(sel),
                   let str = unmanaged.takeUnretainedValue() as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        foundBundleId = trimmed
                        break outerSearch
                    }
                }
            }
        }
        guard let bundleId = foundBundleId else {
            coordinator.detectedLiveHostAppId = nil
            return
        }
        if let mapped = KaonaHostAppTarget.target(for: bundleId) {
            coordinator.detectedLiveHostAppId = mapped.id
        } else {
            // Host app IS known (e.g. Safari `com.apple.mobilesafari`) and has no safe return URL scheme:
            // mark as `"__none__"` so Cold-Start NEVER hijacks you into Messages or a stale app!
            coordinator.detectedLiveHostAppId = "__none__"
        }
    }

    private func refreshSystemSupplementaryLexicon() {
        self.requestSupplementaryLexicon { [weak self] lexicon in
            Task { @MainActor [weak self] in
                self?.coordinator.ingestSystemSupplementaryLexicon(lexicon)
            }
        }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        coordinator.stopLifecycle()
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        coordinator.releaseIdleDirectDictationResources()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateKeyboardHeightIfNeeded()
        disableNativeScrollEdgeBlurs(in: view)
    }

    /// Disables iOS 26/27 automatic `UIScrollEdgeEffect` blur pockets on every embedded `UIScrollView`
    /// so horizontal suggestion chips (`pogoInlineQuickBar`) and drawer cards stay 100% razor-sharp!
    private func disableNativeScrollEdgeBlurs(in root: UIView) {
        if #available(iOS 26.0, *) {
            if let sv = root as? UIScrollView {
                sv.topEdgeEffect.isHidden = true
                sv.bottomEdgeEffect.isHidden = true
                sv.leftEdgeEffect.isHidden = true
                sv.rightEdgeEffect.isHidden = true
            }
            for child in root.subviews {
                disableNativeScrollEdgeBlurs(in: child)
            }
        }
    }

    public override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        syncAppearanceOnlyFromHost()
    }

    public override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        syncAppearanceAndProxy(allowShadowOverwrite: false)
    }

    public override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        syncAppearanceOnlyFromHost()
    }

    public override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        syncAppearanceAndProxy(allowShadowOverwrite: false)
    }

    private func updateKeyboardHeightIfNeeded(
        overridePage: AppleKeyboardPage? = nil,
        overrideExpanded: Bool? = nil,
        overrideEmojiSearching: Bool? = nil
    ) {
        let w = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let activePage = overridePage ?? coordinator.page
        let activeExpanded = overrideExpanded ?? coordinator.isAIDrawerExpanded
        let activeEmojiSearching = overrideEmojiSearching ?? coordinator.isSearchingEmoji
        let h = Self.preferredKeyboardHeight(
            forWidth: w,
            showBar: coordinator.showPredictionsBar,
            page: activePage,
            aiExpanded: activeExpanded,
            emojiSearching: activeEmojiSearching
        )
        if let kbInput = self.inputView as? KeyboardInputView, abs(kbInput.targetKeyboardHeight - h) > 0.5 {
            kbInput.targetKeyboardHeight = h
        }
        if abs(self.preferredContentSize.height - h) > 0.5 {
            self.preferredContentSize = CGSize(width: w, height: h)
        }
        if let hc = heightConstraint, abs(hc.constant - h) > 0.5 {
            hc.constant = h
            self.inputView?.invalidateIntrinsicContentSize()
            self.view.setNeedsUpdateConstraints()
            self.view.setNeedsLayout()
            UIView.performWithoutAnimation {
                self.view.layoutIfNeeded()
                self.inputView?.layoutIfNeeded()
                self.view.superview?.layoutIfNeeded()
            }
        }
    }

    /// Sizes follow the iOS 18 system keyboards:
    /// - Letters / 123 / #+= on Pro Max (`440 pt`): `barH = 45.0` + `227.0` = **`272.0 pt`**!
    /// - Emoji, AI & PogoSphere Drawer on Pro Max (`440 pt`): **`312.0 pt`** (`456.0 pt` when AI drawer is expanded for fullscreen reading)!
    /// - Emoji Search (`48 pt` horizontal emoji strip + `44 pt` search bar + `227 pt` full native Apple letter keyboard = **`319.0 pt`** on Pro Max)!
    fileprivate static func preferredKeyboardHeight(
        forWidth width: CGFloat,
        showBar: Bool,
        page: AppleKeyboardPage = .letters,
        aiExpanded: Bool = false,
        emojiSearching: Bool = false
    ) -> CGFloat {
        if page == .aiAssistant && aiExpanded {
            if width >= 420 {
                return 456.0
            } else if width >= 380 {
                return 432.0
            } else {
                return 408.0
            }
        }
        if page == .emoji && emojiSearching {
            if width >= 420 {
                return 319.0 // 48 emoji strip + 44 search field + 227.0 Apple canvas
            } else if width >= 380 {
                return 309.0 // 46 emoji strip + 44 search field + 219.0 Apple canvas
            } else {
                return 299.0 // 44 emoji strip + 44 search field + 211.0 Apple canvas
            }
        }
        if page == .emoji || page == .aiAssistant || page == .pogoKeywords || page == .clipboard {
            if width >= 420 {
                return 312.0
            } else if width >= 380 {
                return 300.0
            } else {
                return 290.0
            }
        }
        if width >= 420 {
            let keyH: CGFloat = 45.0
            let rowGap: CGFloat = 11.0
            let canvasH = 7.0 + keyH * 4.0 + rowGap * 3.0 + 7.0 // 227.0 pt
            let barH: CGFloat = showBar ? 45.0 : 39.0
            return barH + canvasH // 272.0 pt
        } else if width >= 380 {
            let keyH: CGFloat = 43.0
            let rowGap: CGFloat = 11.0
            let canvasH = 7.0 + keyH * 4.0 + rowGap * 3.0 + 7.0 // 219.0 pt
            let barH: CGFloat = showBar ? 44.0 : 38.0
            return barH + canvasH
        } else {
            let keyH: CGFloat = 41.0
            let rowGap: CGFloat = 10.5
            let canvasH = 6.5 + keyH * 4.0 + rowGap * 3.0 + 6.5
            let barH: CGFloat = showBar ? 43.0 : 38.0
            return barH + canvasH
        }
    }

    private func openURLFromKeyboard(_ url: URL) {
        // Modern iOS 18+ UIApplication.open(_:options:completionHandler:) responder walk + extensionContext fallback
        var responder: UIResponder? = self
        while let r = responder {
            if let app = r as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = r.next
        }
        self.extensionContext?.open(url, completionHandler: nil)
    }
}

// MARK: - 120Hz ProMotion Native UIKit Multitouch Keyboard Engine (iOS 18 Physics & Geometry)
private struct KeyDescriptor {
    enum Kind: Equatable {
        case char(String)
        case shift
        case delete
        case pageSwitch(String, AppleKeyboardPage)
        case emojiSwitch
        case globeSwitch
        case space
        case returnKey
    }

    let id: String
    let kind: Kind
    let frame: CGRect
}

private final class TouchTrack {
    var key: KeyDescriptor
    let initialKind: KeyDescriptor.Kind
    var startPoint: CGPoint
    var currentPoint: CGPoint
    var isSpaceTrackpad: Bool = false
    var lastTrackpadX: CGFloat = 0
    var trackpadRemainder: CGFloat = 0
    var lastMoveTimestamp: TimeInterval = 0
    let startTimestamp: TimeInterval
    var isAccentPopupActive: Bool = false
    var accentOptions: [String] = []
    var selectedAccentIndex: Int = 0
    var accentCellFrames: [CGRect] = []
    var holdTimer: Timer?
    var didSlideFromModifier: Bool = false
    var didChordWithOtherFinger: Bool = false
    var deleteSwipeLastWordStep: Int = 0
    var isDeleteWordSwiping: Bool = false
    var isSwipingWord: Bool = false
    var swipePoints: [CGPoint] = []
    var runnerUpChar: Character? = nil
    var runnerUpMargin: CGFloat = 999.0

    init(key: KeyDescriptor, point: CGPoint, runnerUpChar: Character? = nil, runnerUpMargin: CGFloat = 999.0) {
        self.key = key
        self.initialKind = key.kind
        self.startPoint = point
        self.currentPoint = point
        self.lastTrackpadX = point.x
        let now = CACurrentMediaTime()
        self.lastMoveTimestamp = now
        self.startTimestamp = now
        self.swipePoints = [point]
        self.runnerUpChar = runnerUpChar
        self.runnerUpMargin = runnerUpMargin
    }
}

public final class AppleUIKitKeyboardCanvas: UIView {
    public weak var coordinator: KeyboardSessionCoordinator?

    public var page: AppleKeyboardPage = .letters {
        didSet {
            if oldValue != page {
                rebuildKeysAndRedraw()
                if coordinator?.isSearchingEmoji == true {
                    if coordinator?.emojiSearchCanvasPage != page {
                        coordinator?.emojiSearchCanvasPage = page
                    }
                } else if coordinator?.page != page {
                    coordinator?.page = page
                }
            }
        }
    }

    public var shiftMode: AppleShiftMode = .shift {
        didSet {
            if oldValue != shiftMode {
                invalidateBaseCache()
                setNeedsDisplay()
            }
        }
    }

    public var isDark: Bool = true {
        didSet {
            if oldValue != isDark {
                invalidateBaseCache()
                setNeedsDisplay()
            }
        }
    }

    public var hapticsEnabled: Bool = true
    public var hapticStrength: String = "light"
    public var doubleSpacePeriodEnabled: Bool = true
    public var spaceTrackpadEnabled: Bool = true
    public var swipeToTypeEnabled: Bool = false
    public var uiLanguage: KaonaUILanguage = KaonaL10n.current {
        didSet {
            if oldValue != uiLanguage {
                rebuildKeysAndRedraw()
            }
        }
    }
    public var physicalLayout: KaonaPhysicalLayout = KaonaL10n.currentLayout {
        didSet {
            if oldValue != physicalLayout {
                rebuildKeysAndRedraw()
            }
        }
    }
    public var spaceLabel: String = KaonaL10n.spaceLabel() {
        didSet {
            if oldValue != spaceLabel {
                invalidateBaseCache()
                setNeedsDisplay()
            }
        }
    }
    public var showGlobeKey: Bool = false {
        didSet {
            if oldValue != showGlobeKey {
                rebuildKeysAndRedraw()
            }
        }
    }

    private var returnLabel: String = KaonaL10n.returnDefaultLabel()
    private var isReturnBlue: Bool = false
    private var isReturnEnabled: Bool = true
    private var isDefaultReturnIcon: Bool = true

    private var keys: [KeyDescriptor] = []
    private var row3YRange: ClosedRange<CGFloat> = 0...0
    private var row3LeftDividerX: CGFloat = 0
    private var row3RightDividerX: CGFloat = 0
    private var row4MinY: CGFloat = 175.0
    private var cachedBaseImage: UIImage? = nil

    private var activeTouches: [UITouch: TouchTrack] = [:]
    private var lastShiftTapTime: TimeInterval = 0
    private var lastSpaceTapTime: TimeInterval = 0
    private var deleteRepeatTimer: Timer?
    private var deleteHoldTicks: Int = 0
    private let swipeDecoder = KaonaSwipeDecoder()

    // Pre-warmed Taptic Engine generators (crisp `.rigid` impulse matching Apple iOS native keyboard mechanical feel!)
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let selectionFeedback = UISelectionFeedbackGenerator()

    private let overlayCalloutView = AppleCalloutOverlayView()

    // Bilingual FR+EN AZERTY, QWERTY & QWERTZ iPhone Layouts
    // Exact 7-key Row 3 (`w`, `x`, `c`, `v`, `b`, `n`, `'`) matching Apple's Bilingual FR+EN AZERTY (`71.56..368.43 pt` on Pro Max — zero empty gap!)
    private let azertyRow1 = ["a", "z", "e", "r", "t", "y", "u", "i", "o", "p"]
    private let azertyRow2 = ["q", "s", "d", "f", "g", "h", "j", "k", "l", "m"]
    private let azertyRow3 = ["w", "x", "c", "v", "b", "n", "'"]

    private let qwertyRow1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private let qwertyRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private let qwertySpanishRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l", "ñ"]
    private let qwertyRow3 = ["z", "x", "c", "v", "b", "n", "m"]

    private let qwertzRow1 = ["q", "w", "e", "r", "t", "z", "u", "i", "o", "p"]
    private let qwertzRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private let qwertzRow3 = ["y", "x", "c", "v", "b", "n", "m"]

    // "123" & "#+=" Layouts
    private let numRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
    private let numRow2 = ["-", "/", ":", ";", "(", ")", "€", "&", "@", "\""]
    private let numRow3 = [".", ",", "?", "!", "'"]

    private let symRow1 = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
    private let symRow2 = ["_", "\\", "|", "~", "<", ">", "$", "£", "¥", "•"]
    private let symRow3 = [".", ",", "?", "!", "'"]

    private func accentOptionsForKey(_ keyLower: String) -> [String]? {
        switch uiLanguage {
        case .de:
            switch keyLower {
            case "a": return ["ä", "à", "á", "â", "æ", "ã", "å", "ā"]
            case "o": return ["ö", "ô", "ò", "ó", "œ", "õ", "ø", "ō"]
            case "u": return ["ü", "ù", "ú", "û", "ū"]
            case "s": return ["ß", "ś", "š"]
            case "e": return ["é", "è", "ê", "ë", "ę", "€"]
            default: break
            }
        case .es:
            switch keyLower {
            case "a": return ["á", "à", "ä", "â", "ã", "å", "æ"]
            case "e": return ["é", "è", "ë", "ê", "€"]
            case "i": return ["í", "ï", "ì", "î"]
            case "o": return ["ó", "ò", "ö", "ô", "õ", "œ"]
            case "u": return ["ú", "ü", "ù", "û"]
            case "n": return ["ñ", "ń"]
            default: break
            }
        case .it:
            switch keyLower {
            case "e": return ["è", "é", "ê", "ë", "€"]
            case "a": return ["à", "á", "â", "ä", "æ"]
            case "i": return ["ì", "í", "î", "ï"]
            case "o": return ["ò", "ó", "ô", "ö", "œ"]
            case "u": return ["ù", "ú", "û", "ü"]
            default: break
            }
        case .pt:
            switch keyLower {
            case "a": return ["ã", "á", "à", "â", "ä", "æ"]
            case "e": return ["é", "ê", "è", "ë", "€"]
            case "i": return ["í", "ì", "î", "ï"]
            case "o": return ["õ", "ó", "ô", "ò", "ö", "œ"]
            case "u": return ["ú", "ü", "ù", "û"]
            case "c": return ["ç", "ć", "č"]
            default: break
            }
        case .sv:
            switch keyLower {
            case "a": return ["å", "ä", "à", "á", "â", "æ"]
            case "o": return ["ö", "ø", "ô", "ò", "ó", "œ"]
            case "e": return ["é", "è", "ê", "ë", "€"]
            default: break
            }
        default:
            break
        }
        // iOS URL / Email TLD long-press on `.`
        if keyLower == ".",
           let kbType = coordinator?.currentKeyboardType,
           (kbType == .URL || kbType == .emailAddress) {
            return [".fr", ".com", ".net", ".org", ".eu", "…"]
        }
        return accentsMap[keyLower]
    }

    // Complete iOS French AZERTY Long-Press Accents & Special Characters (ABC, 123 & #+=)
    // Base key is automatically prepended at slot 0; includes `°` & `º` on `o` and `0`, superscripts/fractions on `1..9`, `§`, `‰`, `≠`, `≈`, `±`, `×`, `≤`, `≥`, `\`!
    private let accentsMap: [String: [String]] = [
        // Letters (ABC)
        "e": ["é", "è", "ê", "ë", "ę", "ė", "ē", "€"],
        "a": ["à", "â", "æ", "á", "ä", "ã", "å", "ā", "ª"],
        "u": ["ù", "û", "ü", "ú", "ū"],
        "i": ["î", "ï", "í", "ì", "ī", "į"],
        "o": ["ô", "œ", "ö", "ò", "°", "º", "ó", "õ", "ø", "ō"],
        "c": ["ç", "ć", "č"],
        "y": ["ÿ", "ý"],
        "n": ["ñ", "ń"],
        "s": ["ß", "ś", "š"],
        "l": ["ł"],
        "z": ["ž", "ź", "ż"],
        "d": ["đ", "ð"],
        "g": ["ğ"],
        "r": ["ř"],
        "t": ["þ", "ť"],
        "m": ["'", "’", "«", "»"],
        // Numbers (123)
        "0": ["°", "⁰", "∅"],
        "1": ["¹", "½", "⅓", "¼", "1er", "1re"],
        "2": ["²", "⅔"],
        "3": ["³", "¾"],
        "4": ["⁴"],
        "5": ["⁵"],
        "6": ["⁶"],
        "7": ["⁷"],
        "8": ["⁸"],
        "9": ["⁹"],
        "-": ["–", "—", "•"],
        "/": ["\\"],
        ":": ["÷"],
        "€": ["$", "£", "¥", "¢", "₿", "₽", "₩"],
        "&": ["§"],
        "\"": ["«", "»", "“", "”", "„"],
        "'": ["’", "‘", "`", "\"", "«", "»"],
        ".": ["…"],
        "?": ["¿"],
        "!": ["¡"],
        // Symbols (#+=)
        "%": ["‰"],
        "=": ["≠", "≈", "±"],
        "+": ["±"],
        "*": ["×", "•", "★"],
        "<": ["≤", "«"],
        ">": ["≥", "»"],
        "$": ["€", "£", "¥", "¢", "₿", "₽", "₩"],
        "•": ["◦", "▪", "▫"]
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        clipsToBounds = false
        backgroundColor = .clear
        contentMode = .redraw

        overlayCalloutView.isUserInteractionEnabled = false
        overlayCalloutView.clipsToBounds = false
        overlayCalloutView.backgroundColor = .clear
        addSubview(overlayCalloutView)

        prepareHaptics()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func invalidateBaseCache() {
        cachedBaseImage = nil
    }

    private func prepareHaptics() {
        rigidImpact.prepare()
        mediumImpact.prepare()
        selectionFeedback.prepare()
    }

    public func fireLightKeyHaptic() {
        guard hapticsEnabled else { return }
        switch hapticStrength {
        case "strong":
            rigidImpact.impactOccurred(intensity: 0.96)
        case "medium":
            rigidImpact.impactOccurred(intensity: 0.74)
        default:
            rigidImpact.impactOccurred(intensity: 0.48)
        }
        rigidImpact.prepare()
    }

    public func updateReturnAppearance(
        label: String,
        isActionBlue: Bool,
        isEnabled: Bool,
        isDefaultIcon: Bool
    ) {
        if returnLabel != label || isReturnBlue != isActionBlue || isReturnEnabled != isEnabled || isDefaultReturnIcon != isDefaultIcon {
            returnLabel = label
            isReturnBlue = isActionBlue
            isReturnEnabled = isEnabled
            isDefaultReturnIcon = isDefaultIcon
            invalidateBaseCache()
            setNeedsDisplay()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        // Disable system screen-edge / ancestor gesture delays so left-edge keys (`a`, `q`, `⇧`) respond in 0 ms even on off-center edge touches
        var ancestor: UIView? = self
        while let view = ancestor {
            if let recognizers = view.gestureRecognizers {
                for gr in recognizers {
                    gr.delaysTouchesBegan = false
                    gr.delaysTouchesEnded = false
                }
            }
            ancestor = view.superview
        }
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        overlayCalloutView.frame = CGRect(x: 0, y: -76.0, width: bounds.width, height: bounds.height + 76.0)
        rebuildKeysAndRedraw()
    }

    // MARK: - iOS 18-style Pro Max & Standard iPhone Key Geometry
    private func rebuildKeysAndRedraw() {
        let W = bounds.width
        guard W > 100 else { return }

        // Exact Pro Max (`440 pt` / `1320 px` @3x): sidePad = 20px = 6.6667pt, keyGap = 18px = 6.0pt, keyH = 135px = 45.0pt, rowGap = 33px = 11.0pt!
        let sidePad: CGFloat = W >= 420 ? (20.0 / 3.0) : 4.0
        let keyGap: CGFloat = 6.0
        let keyH: CGFloat = W >= 420 ? 45.0 : (W < 380 ? 41.0 : 43.0)
        let rowGap: CGFloat = W < 380 ? 10.5 : 11.0
        let topPad: CGFloat = W < 380 ? 6.5 : 7.0

        // Standard 10-column letter key width (`37.2667 pt` = `112 px` @3x on Pro Max — 0.0 pt diff vs Apple!)
        let keyW = (W - sidePad * 2.0 - keyGap * 9.0) / 10.0

        let yRow1 = topPad
        let yRow2 = yRow1 + keyH + rowGap
        let yRow3 = yRow2 + keyH + rowGap
        let yRow4 = yRow3 + keyH + rowGap
        self.row3YRange = (yRow3 - rowGap * 0.5)...(yRow3 + keyH + rowGap * 0.5)

        var built: [KeyDescriptor] = []

        let r1: [String]
        let r2: [String]
        let letterRow3: [String]
        let resolvedLayout = physicalLayout.resolved(for: uiLanguage)
        switch resolvedLayout {
        case .azerty:
            letterRow3 = azertyRow3
        case .qwertz:
            letterRow3 = qwertzRow3
        default:
            letterRow3 = qwertyRow3
        }

        switch page {
        case .letters, .emoji, .aiAssistant, .clipboard, .pogoKeywords:
            switch resolvedLayout {
            case .azerty:
                r1 = azertyRow1
                r2 = azertyRow2
            case .qwertz:
                r1 = qwertzRow1
                r2 = qwertzRow2
            default:
                r1 = qwertyRow1
                r2 = (uiLanguage == .es) ? qwertySpanishRow2 : qwertyRow2
            }
        case .numbers:
            r1 = numRow1
            r2 = numRow2
        case .symbols:
            r1 = symRow1
            r2 = symRow2
        }

        // Row 1 (10 keys)
        for (i, ch) in r1.enumerated() {
            let x = sidePad + CGFloat(i) * (keyW + keyGap)
            built.append(KeyDescriptor(id: "r1_\(ch)", kind: .char(ch), frame: CGRect(x: x, y: yRow1, width: keyW, height: keyH)))
        }

        // Row 2 (10 keys on AZERTY/Spanish/123, or 9 centered half-staggered keys on QWERTY/QWERTZ)
        let row2Span = CGFloat(r2.count) * keyW + CGFloat(max(0, r2.count - 1)) * keyGap
        let row2StartX = r2.count == 10 ? sidePad : (W - row2Span) * 0.5
        for (i, ch) in r2.enumerated() {
            let x = row2StartX + CGFloat(i) * (keyW + keyGap)
            built.append(KeyDescriptor(id: "r2_\(ch)", kind: .char(ch), frame: CGRect(x: x, y: yRow2, width: keyW, height: keyH)))
        }

        // Row 3 — Shift & Delete sizing (`50.0 pt` on Pro Max, centering W..N directly under E..I / D..K!)
        if page == .letters || page == .emoji || page == .aiAssistant || page == .pogoKeywords {
            let totalRow3LettersWidth = CGFloat(letterRow3.count) * keyW + CGFloat(max(0, letterRow3.count - 1)) * keyGap
            let startX = (W - totalRow3LettersWidth) * 0.5
            let targetSideW: CGFloat = W >= 420 ? 50.0 : 44.0
            let sideSpecialW = min(targetSideW, max(38.0, startX - sidePad - keyGap))
            let deleteX = W - sidePad - sideSpecialW

            self.row3LeftDividerX = (sidePad + sideSpecialW + startX) * 0.5
            self.row3RightDividerX = (startX + totalRow3LettersWidth + deleteX) * 0.5

            built.append(KeyDescriptor(id: "shift", kind: .shift, frame: CGRect(x: sidePad, y: yRow3, width: sideSpecialW, height: keyH)))

            for (i, ch) in letterRow3.enumerated() {
                let x = startX + CGFloat(i) * (keyW + keyGap)
                built.append(KeyDescriptor(id: "r3_\(ch)", kind: .char(ch), frame: CGRect(x: x, y: yRow3, width: keyW, height: keyH)))
            }

            built.append(KeyDescriptor(id: "delete", kind: .delete, frame: CGRect(x: deleteX, y: yRow3, width: sideSpecialW, height: keyH)))
        } else {
            let r3 = (page == .numbers) ? numRow3 : symRow3
            let spanW = 6.5 * keyW + 5.5 * keyGap
            let startX = (W - spanW) * 0.5
            let targetSideW: CGFloat = W >= 420 ? 50.0 : 44.0
            let sideSpecialW = min(targetSideW, max(38.0, startX - sidePad - 8.0))
            let deleteX = W - sidePad - sideSpecialW

            self.row3LeftDividerX = (sidePad + sideSpecialW + startX) * 0.5
            self.row3RightDividerX = (startX + spanW + deleteX) * 0.5

            let leftLabel = (page == .numbers) ? "#+=" : "123"
            let leftTarget: AppleKeyboardPage = (page == .numbers) ? .symbols : .numbers
            built.append(KeyDescriptor(id: "symSwitch", kind: .pageSwitch(leftLabel, leftTarget), frame: CGRect(x: sidePad, y: yRow3, width: sideSpecialW, height: keyH)))

            let punctW = (spanW - CGFloat(r3.count - 1) * keyGap) / CGFloat(r3.count)
            for (i, ch) in r3.enumerated() {
                let x = startX + CGFloat(i) * (punctW + keyGap)
                built.append(KeyDescriptor(id: "r3_\(ch)", kind: .char(ch), frame: CGRect(x: x, y: yRow3, width: punctW, height: keyH)))
            }

            built.append(KeyDescriptor(id: "delete", kind: .delete, frame: CGRect(x: deleteX, y: yRow3, width: sideSpecialW, height: keyH)))
        }

        // Row 4: [ 123/ABC (50pt) ] [ 😊 (46pt) ] [ (optional 🌐 on non-FaceID devices) ] [ espace (210.67pt) ] [ ⏎ / Envoyer (102pt) ]
        let modeW: CGFloat = W >= 420 ? 50.0 : 44.0
        let emojiW: CGFloat = W >= 420 ? 46.0 : 42.0
        let returnW: CGFloat = W >= 420 ? 102.0 : 90.0

        let modeLabel = (page == .letters) ? "123" : "ABC"
        let modeTarget: AppleKeyboardPage = (page == .letters) ? .numbers : .letters
        built.append(KeyDescriptor(id: "mode123", kind: .pageSwitch(modeLabel, modeTarget), frame: CGRect(x: sidePad, y: yRow4, width: modeW, height: keyH)))

        var curX = sidePad + modeW + keyGap
        if showGlobeKey {
            let globeW: CGFloat = 38.0
            built.append(KeyDescriptor(id: "globe", kind: .globeSwitch, frame: CGRect(x: curX, y: yRow4, width: globeW, height: keyH)))
            curX += globeW + keyGap
        }

        built.append(KeyDescriptor(id: "emoji", kind: .emojiSwitch, frame: CGRect(x: curX, y: yRow4, width: emojiW, height: keyH)))
        curX += emojiW + keyGap

        let returnX = W - sidePad - returnW
        let spaceW = max(80.0, returnX - keyGap - curX)
        built.append(KeyDescriptor(id: "space", kind: .space, frame: CGRect(x: curX, y: yRow4, width: spaceW, height: keyH)))
        built.append(KeyDescriptor(id: "return", kind: .returnKey, frame: CGRect(x: returnX, y: yRow4, width: returnW, height: keyH)))

        self.row4MinY = yRow4
        self.keys = built
        invalidateBaseCache()
        setNeedsDisplay()
    }

    // MARK: - Symmetric Voronoi + Vertical Thumb Parallax + Dynamic Predictive Key Gravity
    private func resolveHitKey(
        at point: CGPoint,
        usePredictiveGravity: Bool = true
    ) -> (key: KeyDescriptor, runnerUp: Character?, runnerUpMargin: CGFloat)? {
        guard !keys.isEmpty else { return nil }

        // Special guard for Row 3 side margins so reaching for Shift or Delete NEVER mis-hits W or '
        if row3YRange.contains(point.y) {
            if point.x <= row3LeftDividerX, let leftK = keys.first(where: { $0.id == "shift" || $0.id == "symSwitch" }) {
                return (leftK, nil, 999.0)
            }
            if point.x >= row3RightDividerX, let delK = keys.first(where: { $0.id == "delete" }) {
                return (delK, nil, 999.0)
            }
        }

        // Subtle portrait thumb-pad parallax compensation (-1.35pt upward pull on letter rows 1..3, never interfering with Row 4 Spacebar!)
        let adjustedPoint = CGPoint(
            x: point.x,
            y: point.y < (row4MinY - 2.0) ? (point.y - 1.35) : point.y
        )

        // Compute true symmetric distance from adjustedPoint to EVERY key (zero array-order bias!)
        // For rectangular keys (like Space/Return/Shift/Delete), measure distance to the nearest point inside the key's horizontal span!
        let useGravity = usePredictiveGravity && page == .letters && coordinator?.isSearchingEmoji != true
        let gravityBoosts: [Character: CGFloat] = useGravity
            ? (coordinator?.typingEngine.nextLetterGravityBoosts() ?? [:])
            : [:]

        // Check if tap is dead-center inside a non-char special key (Space/Return/Delete/Shift/123/Emoji)
        for k in keys {
            if case .char = k.kind { continue }
            if k.frame.contains(point) {
                return (k, nil, 999.0)
            }
        }

        var bestKey: KeyDescriptor? = nil
        var bestEffectiveDist = CGFloat.greatestFiniteMagnitude

        // Also track top 2 pure geometric `.char` keys for spatial runner-up recording!
        var bestCharGeom: (char: Character, dist: CGFloat)? = nil
        var secondCharGeom: (char: Character, dist: CGFloat)? = nil

        // First find pure geometric nearest distance to check whether the tap is dead-center inside a letter key
        var closestGeomKeyId: String? = nil
        var closestGeomDist = CGFloat.greatestFiniteMagnitude
        var geomDistances: [(key: KeyDescriptor, geomDist: CGFloat)] = []
        geomDistances.reserveCapacity(keys.count)

        for k in keys {
            let clampedX = min(max(adjustedPoint.x, k.frame.minX + 4.0), k.frame.maxX - 4.0)
            let clampedY = min(max(adjustedPoint.y, k.frame.minY + 4.0), k.frame.maxY - 4.0)
            let dx = adjustedPoint.x - clampedX
            let dy = (adjustedPoint.y - clampedY) * 1.42
            // Tie-breaker using center distance (scaled very gently) so taps inside the gap pick the exact closer edge
            let centerDx = adjustedPoint.x - k.frame.midX
            let centerDy = (adjustedPoint.y - k.frame.midY) * 1.35
            let geomDist = hypot(dx, dy) + hypot(centerDx, centerDy) * 0.16
            geomDistances.append((k, geomDist))

            if geomDist < closestGeomDist {
                closestGeomDist = geomDist
                closestGeomKeyId = k.id
            }

            if case .char(let raw) = k.kind, raw.count == 1, let ch = raw.lowercased().first, ch.isLetter {
                if bestCharGeom == nil || geomDist < bestCharGeom!.dist {
                    secondCharGeom = bestCharGeom
                    bestCharGeom = (ch, geomDist)
                } else if secondCharGeom == nil || geomDist < secondCharGeom!.dist {
                    secondCharGeom = (ch, geomDist)
                }
            }
        }

        // Apply Apple Dynamic Predictive Key Gravity ONLY near key borders (never overrides a deliberate center-key tap!)
        for item in geomDistances {
            var effDist = item.geomDist
            if useGravity, case .char(let raw) = item.key.kind, raw.count == 1, let ch = raw.lowercased().first {
                let rawBoost = gravityBoosts[ch] ?? 0.0
                if rawBoost > 0 {
                    // Only attract if the tap wasn't dead-center on a DIFFERENT key (inner 9pt core stays 100% deterministic)
                    let isDeadCenterOther = (item.key.id != closestGeomKeyId && closestGeomDist < 1.8)
                    if !isDeadCenterOther {
                        effDist -= min(5.4, rawBoost)
                    }
                }
            }
            if effDist < bestEffectiveDist {
                bestEffectiveDist = effDist
                bestKey = item.key
            }
        }

        guard let winner = bestKey else { return nil }
        var runnerUp: Character? = nil
        var runnerMargin: CGFloat = 999.0
        if case .char(let raw) = winner.kind, raw.count == 1, let winCh = raw.lowercased().first {
            if let firstG = bestCharGeom, firstG.char != winCh {
                runnerUp = firstG.char
                runnerMargin = abs(firstG.dist - (secondCharGeom?.dist ?? firstG.dist))
            } else if let firstG = bestCharGeom, let secG = secondCharGeom {
                runnerUp = secG.char
                runnerMargin = max(0, secG.dist - firstG.dist)
            }
        }
        return (winner, runnerUp, runnerMargin)
    }

    private func nearestKey(at point: CGPoint) -> KeyDescriptor? {
        resolveHitKey(at: point, usePredictiveGravity: false)?.key
    }

    public var isUpper: Bool {
        shiftMode == .shift || shiftMode == .capsLock
    }

    private func displayString(for ch: String) -> String {
        if page == .letters && ch.count == 1 && ch != "'" && ch != "’" {
            return isUpper ? ch.uppercased() : ch.lowercased()
        }
        return ch
    }

    // MARK: - 120Hz Cached-Atlas CoreGraphics Rendering (< 0.08 ms per tap, iOS 18 Keycap Palette & SF Symbols)
    private func ensureBaseKeyboardImage() -> UIImage? {
        if let cached = cachedBaseImage,
           abs(cached.size.width - bounds.width) < 0.5,
           abs(cached.size.height - bounds.height) < 0.5 {
            return cached
        }
        guard bounds.width > 10, bounds.height > 10, !keys.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = window?.screen.scale ?? UIScreen.main.scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        let img = renderer.image { renderCtx in
            let ctx = renderCtx.cgContext
            for k in keys {
                drawSingleKey(k, in: ctx, isPressed: false, isTrackpad: false)
            }
        }
        cachedBaseImage = img
        return img
    }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        let isTrackpad = activeTouches.values.contains { $0.isSpaceTrackpad }
        let isSwiping = activeTouches.values.contains { $0.isSwipingWord }
        let pressedIds: Set<String> = isSwiping ? [] : Set(activeTouches.values.map { $0.key.id })

        if !isTrackpad, let baseImg = ensureBaseKeyboardImage() {
            baseImg.draw(in: bounds)
            if !pressedIds.isEmpty {
                for k in keys where pressedIds.contains(k.id) {
                    drawSingleKey(k, in: ctx, isPressed: true, isTrackpad: false)
                }
            }
            return
        }

        for k in keys {
            drawSingleKey(k, in: ctx, isPressed: pressedIds.contains(k.id), isTrackpad: isTrackpad)
        }
    }

    private func drawSingleKey(_ k: KeyDescriptor, in ctx: CGContext, isPressed: Bool, isTrackpad: Bool) {
        let letterFill = isDark
            ? UIColor(white: 0.38, alpha: 0.90)
            : UIColor(white: 1.0, alpha: 0.96)
        let specialFill = isDark
            ? UIColor(white: 0.25, alpha: 0.90)
            : UIColor(red: 0.67, green: 0.69, blue: 0.74, alpha: 0.90)
        let textColor = isDark ? UIColor.white : UIColor.black
        let shadowColor = UIColor.black.withAlphaComponent(isDark ? 0.42 : 0.30)

        let cornerR: CGFloat = 8.5
        let path = UIBezierPath(roundedRect: k.frame, cornerRadius: cornerR)

        // Crisp 1pt bottom keycap shadow
        ctx.saveGState()
        let shadowRect = k.frame.offsetBy(dx: 0, dy: 1.0)
        let shadowPath = UIBezierPath(roundedRect: shadowRect, cornerRadius: cornerR)
        shadowColor.setFill()
        shadowPath.fill()
        ctx.restoreGState()

        // Keycap fill color
        let fill: UIColor
        switch k.kind {
        case .char, .space:
            fill = isPressed ? specialFill : letterFill
        case .shift:
            if shiftMode == .shift || shiftMode == .capsLock {
                fill = UIColor.white
            } else {
                fill = isPressed ? letterFill : specialFill
            }
        case .returnKey:
            if !isReturnEnabled {
                fill = specialFill.withAlphaComponent(0.45)
            } else if isReturnBlue {
                fill = isPressed
                    ? UIColor.systemBlue.withAlphaComponent(0.78)
                    : UIColor.systemBlue
            } else {
                fill = isPressed ? letterFill : specialFill
            }
        case .delete, .pageSwitch, .emojiSwitch, .globeSwitch:
            fill = isPressed ? letterFill : specialFill
        }
        fill.setFill()
        path.fill()

        // In Apple Spacebar Trackpad mode, blank out all key legends!
        if isTrackpad {
            return
        }

        switch k.kind {
        case .char(let raw):
            let str = displayString(for: raw)
            let fontSize: CGFloat = (page == .letters && !isUpper && raw != "'") ? 23.0 : 21.0
            let font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor
            ]
            let size = (str as NSString).size(withAttributes: attrs)
            let yOffset: CGFloat = (page == .letters && !isUpper && raw != "'") ? -1.0 : 0.0
            let pt = CGPoint(
                x: k.frame.midX - size.width * 0.5,
                y: k.frame.midY - size.height * 0.5 + yOffset
            )
            (str as NSString).draw(at: pt, withAttributes: attrs)

        case .shift:
            let symName = (shiftMode == .capsLock) ? "capslock.fill" : ((shiftMode == .shift) ? "shift.fill" : "shift")
            let tint: UIColor = (shiftMode == .shift || shiftMode == .capsLock)
                ? UIColor.black
                : textColor
            drawCenteredSymbol(symName, pointSize: 17.5, weight: .semibold, tint: tint, in: k.frame)

        case .delete:
            let symName = isPressed ? "delete.left.fill" : "delete.left"
            drawCenteredSymbol(symName, pointSize: 18.5, weight: .regular, tint: textColor, in: k.frame)

        case .emojiSwitch:
            drawCenteredSymbol("face.smiling", pointSize: 20.0, weight: .regular, tint: textColor, in: k.frame)

        case .globeSwitch:
            drawCenteredSymbol("globe", pointSize: 18.0, weight: .regular, tint: textColor, in: k.frame)

        case .pageSwitch(let label, _):
            let font = UIFont.systemFont(ofSize: 15.5, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let size = (label as NSString).size(withAttributes: attrs)
            let pt = CGPoint(x: k.frame.midX - size.width * 0.5, y: k.frame.midY - size.height * 0.5)
            (label as NSString).draw(at: pt, withAttributes: attrs)

        case .space:
            let label = spaceLabel
            let isBilingualBadge = label.contains("  ")
            let font = UIFont.systemFont(ofSize: isBilingualBadge ? 15.5 : 16.0, weight: .regular)
            let fg = isBilingualBadge ? textColor.withAlphaComponent(0.88) : textColor
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
            let size = (label as NSString).size(withAttributes: attrs)
            let pt = CGPoint(x: k.frame.midX - size.width * 0.5, y: k.frame.midY - size.height * 0.5)
            (label as NSString).draw(at: pt, withAttributes: attrs)

        case .returnKey:
            let fg: UIColor
            if !isReturnEnabled {
                fg = textColor.withAlphaComponent(0.35)
            } else if isReturnBlue {
                fg = .white
            } else {
                fg = textColor
            }
            if isDefaultReturnIcon && !isReturnBlue {
                drawCenteredSymbol("return.left", pointSize: 18.5, weight: .regular, tint: fg, in: k.frame)
            } else {
                let fontSize: CGFloat = returnLabel.count > 8 ? 14.0 : 16.0
                let weight: UIFont.Weight = isReturnBlue ? .semibold : .regular
                let font = UIFont.systemFont(ofSize: fontSize, weight: weight)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
                let size = (returnLabel as NSString).size(withAttributes: attrs)
                let pt = CGPoint(x: k.frame.midX - size.width * 0.5, y: k.frame.midY - size.height * 0.5)
                (returnLabel as NSString).draw(at: pt, withAttributes: attrs)
            }
        }
    }

    private func drawCenteredSymbol(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight, tint: UIColor, in rect: CGRect) {
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let img = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(tint, renderingMode: .alwaysOriginal) else {
            return
        }
        let sz = img.size
        let pt = CGPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5)
        img.draw(at: pt)
    }

    // MARK: - Multitouch Rollover (Char + Spacebar!), Chords, Instant Touch-Down, 240ms Accent Popups & QuickPath Glide
    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let pt = touch.location(in: self)

            // 1. TWO-THUMB ROLLOVER (APPLE ORDER):
            // Commit ANY previously pressed `.char` OR `.space` (non-trackpad) BEFORE resolving the new touch's key & Shift casing!
            // This eliminates `"jes uis"` / `"pourq uoi"` space-swap typos when the other thumb hits the next word before Space finishes lifting!
            var committedPriorTracks: [(UITouch, TouchTrack)] = []
            for (otherTouch, otherTrack) in activeTouches {
                if case .char = otherTrack.key.kind, !otherTrack.isAccentPopupActive, !otherTrack.isSwipingWord {
                    committedPriorTracks.append((otherTouch, otherTrack))
                } else if case .space = otherTrack.key.kind, !otherTrack.isSpaceTrackpad {
                    committedPriorTracks.append((otherTouch, otherTrack))
                }
            }
            committedPriorTracks.sort { $0.1.startTimestamp < $1.1.startTimestamp }
            for (otherTouch, otherTrack) in committedPriorTracks {
                otherTrack.holdTimer?.invalidate()
                activeTouches.removeValue(forKey: otherTouch)
                if case .char = otherTrack.key.kind {
                    commitCharacterTrack(otherTrack)
                } else if case .space = otherTrack.key.kind {
                    handleSpaceTap()
                }
            }

            guard let resolved = resolveHitKey(at: pt, usePredictiveGravity: true) else { continue }
            let hitKey = resolved.key

            // Mark any held modifier (Shift / 123) if a second finger taps a character!
            if case .char = hitKey.kind {
                for (_, otherTrack) in activeTouches {
                    if case .shift = otherTrack.initialKind {
                        otherTrack.didChordWithOtherFinger = true
                    } else if case .pageSwitch = otherTrack.initialKind {
                        otherTrack.didChordWithOtherFinger = true
                    }
                }
            }

            let track = TouchTrack(
                key: hitKey,
                point: pt,
                runnerUpChar: resolved.runnerUp,
                runnerUpMargin: resolved.runnerUpMargin
            )
            activeTouches[touch] = track

            switch hitKey.kind {
            case .char(let raw):
                armAccentHoldTimer(for: track, raw: raw)
                updateCalloutOverlay()

            case .shift:
                let now = CACurrentMediaTime()
                if (now - lastShiftTapTime) < 0.30 && shiftMode != .capsLock {
                    shiftMode = .capsLock
                    lastShiftTapTime = 0
                } else {
                    shiftMode = (shiftMode == .lower) ? .shift : .lower
                    lastShiftTapTime = now
                }
                coordinator?.scheduleQuickTypeRefresh(immediate: true)

            case .pageSwitch(_, let target):
                page = target

            case .delete:
                performSingleBackspace()
                startDeleteRepeatTimer()

            case .space:
                // Hold Spacebar for 0.35s -> Immediate Apple Trackpad Mode (disabled while typing inside Emoji Search bar)
                if spaceTrackpadEnabled && coordinator?.isSearchingEmoji != true {
                    track.holdTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self, weak track] _ in
                        guard let self = self, let track = track, !track.isSpaceTrackpad else { return }
                        track.isSpaceTrackpad = true
                        track.lastTrackpadX = track.currentPoint.x
                        track.trackpadRemainder = 0
                        if self.hapticsEnabled {
                            self.mediumImpact.impactOccurred()
                            self.mediumImpact.prepare()
                        }
                        self.setNeedsDisplay()
                    }
                }

            case .emojiSwitch, .globeSwitch, .returnKey:
                break
            }

            setNeedsDisplay()

            // Native iOS audio click + crisp pre-warmed `.rigid` Taptic feedback fired right after visual/text update (< 0.5ms!)
            UIDevice.current.playInputClick()
            fireLightKeyHaptic()
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let track = activeTouches[touch] else { continue }
            let pt = touch.location(in: self)
            let now = CACurrentMediaTime()
            let dt = max(0.004, now - track.lastMoveTimestamp)
            track.currentPoint = pt
            track.lastMoveTimestamp = now

            // 1. Accent Popup horizontal selection (with generous outer-edge clamping & responsive nudge to primary accent `à`/`é`)
            if track.isAccentPopupActive && !track.accentCellFrames.isEmpty {
                var bestIdx = track.selectedAccentIndex
                var minDist = CGFloat.greatestFiniteMagnitude
                for (i, cellRect) in track.accentCellFrames.enumerated() {
                    let expandedRect = cellRect.insetBy(dx: -4.0, dy: -18.0)
                    if expandedRect.contains(CGPoint(x: pt.x, y: cellRect.midY)) {
                        let d = abs(pt.x - cellRect.midX)
                        if d < minDist {
                            minDist = d
                            bestIdx = i
                        }
                    } else {
                        let d = abs(pt.x - cellRect.midX)
                        if d < minDist {
                            minDist = d
                            bestIdx = i
                        }
                    }
                }
                // If holding a left-half key (like `a` -> `["a", "à", "â", ...]`) and the thumb nudged >= 11pt right of startPoint, select `à` (index 1) even if startPoint was near the left edge of `a`!
                let dxFromStart = pt.x - track.startPoint.x
                if bestIdx == 0 && track.accentOptions.count >= 2 && dxFromStart >= 11.0 && track.key.frame.midX <= (bounds.width * 0.52) {
                    bestIdx = 1
                } else if bestIdx == (track.accentOptions.count - 1) && track.accentOptions.count >= 2 && dxFromStart <= -11.0 && track.key.frame.midX > (bounds.width * 0.52) {
                    bestIdx = max(0, track.accentOptions.count - 2)
                }
                if bestIdx != track.selectedAccentIndex {
                    track.selectedAccentIndex = bestIdx
                    if hapticsEnabled {
                        selectionFeedback.selectionChanged()
                        selectionFeedback.prepare()
                    }
                    updateCalloutOverlay()
                }
                continue
            }

            // 2. Spacebar Trackpad (either already active from 0.35s hold, or horizontal drag > 11pt; disabled inside Emoji Search bar)
            if case .space = track.initialKind, spaceTrackpadEnabled, coordinator?.isSearchingEmoji != true {
                let totalDx = pt.x - track.startPoint.x
                if !track.isSpaceTrackpad && abs(totalDx) > 11.0 {
                    track.holdTimer?.invalidate()
                    track.isSpaceTrackpad = true
                    track.lastTrackpadX = pt.x
                    track.trackpadRemainder = 0
                    if hapticsEnabled {
                        mediumImpact.impactOccurred()
                        mediumImpact.prepare()
                    }
                    setNeedsDisplay()
                    continue
                }

                if track.isSpaceTrackpad {
                    let frameDx = pt.x - track.lastTrackpadX
                    track.lastTrackpadX = pt.x
                    let speedPtPerSec = abs(frameDx) / CGFloat(dt)
                    // Velocity-sensitive acceleration (1x fine precision -> up to 2.2x fast sweep)
                    let gain: CGFloat = speedPtPerSec > 420 ? 2.2 : (speedPtPerSec > 220 ? 1.45 : 1.0)
                    track.trackpadRemainder += frameDx * gain
                    let stepWidth: CGFloat = 9.2
                    let steps = Int((track.trackpadRemainder / stepWidth).rounded(.towardZero))
                    if steps != 0 {
                        track.trackpadRemainder -= CGFloat(steps) * stepWidth
                        coordinator?.proxyMoveCursor?(steps)
                        if hapticsEnabled {
                            selectionFeedback.selectionChanged()
                            selectionFeedback.prepare()
                        }
                    }
                }
                continue
            }

            // 3. Swipe-Left on Delete (`⌫`) -> Word-by-Word Fast Deletion!
            if case .delete = track.initialKind {
                let dx = pt.x - track.startPoint.x
                if dx < -22.0 {
                    stopDeleteRepeatTimer()
                    track.isDeleteWordSwiping = true
                    let wordSteps = Int(abs(dx + 22.0) / 26.0) + 1
                    if wordSteps > track.deleteSwipeLastWordStep {
                        let diff = wordSteps - track.deleteSwipeLastWordStep
                        track.deleteSwipeLastWordStep = wordSteps
                        for _ in 0..<diff {
                            performWordBackspace()
                        }
                        if hapticsEnabled {
                            selectionFeedback.selectionChanged()
                            selectionFeedback.prepare()
                        }
                    }
                }
                continue
            }

            // 4. Apple Modifier Slide Gestures:
            //    - `⇧` -> slide onto a letter -> types capital letter & releases Shift!
            //    - `123` / `#+=` -> slide onto a number/symbol -> types it & snaps back to ABC!
            if case .shift = track.initialKind {
                if !track.key.frame.insetBy(dx: -6.0, dy: -6.0).contains(pt),
                   let hovered = nearestKey(at: pt),
                   case .char(let newRaw) = hovered.kind {
                    if shiftMode == .lower { shiftMode = .shift }
                    track.key = hovered
                    track.didSlideFromModifier = true
                    armAccentHoldTimer(for: track, raw: newRaw)
                    updateCalloutOverlay()
                    setNeedsDisplay()
                }
                continue
            }

            if case .pageSwitch = track.initialKind {
                if let hovered = nearestKey(at: pt), case .char(let newRaw) = hovered.kind {
                    track.key = hovered
                    track.didSlideFromModifier = true
                    armAccentHoldTimer(for: track, raw: newRaw)
                    updateCalloutOverlay()
                    setNeedsDisplay()
                }
                continue
            }

            // 5. Optional QuickPath Swipe-to-Type Glide (OFF by default — enabled in Settings!)
            if swipeToTypeEnabled,
               page == .letters,
               activeTouches.count == 1,
               case .char = track.initialKind,
               !track.didSlideFromModifier {
                let distFromStart = hypot(pt.x - track.startPoint.x, pt.y - track.startPoint.y)
                if track.isSwipingWord || distFromStart > 22.0 {
                    if !track.isSwipingWord {
                        track.isSwipingWord = true
                        track.holdTimer?.invalidate()
                        setNeedsDisplay()
                    }
                    if let lastPt = track.swipePoints.last {
                        if hypot(pt.x - lastPt.x, pt.y - lastPt.y) >= 4.0 {
                            track.swipePoints.append(pt)
                            updateCalloutOverlay()
                        }
                    } else {
                        track.swipePoints.append(pt)
                        updateCalloutOverlay()
                    }
                    continue
                }
            }

            // 6. Character-to-Character Slide (ballistic fast-tap lock + hold-lock stabilization so rapid typing never smears onto neighbor keys!)
            if case .char = track.key.kind {
                let heldDuration = now - track.startTimestamp
                let distFromStart = hypot(pt.x - track.startPoint.x, pt.y - track.startPoint.y)
                let minSlideDist: CGFloat = heldDuration < 0.068 ? 17.5 : 14.5
                let hysteresisDx: CGFloat = heldDuration >= 0.08 ? -11.5 : -9.0
                let hysteresisDy: CGFloat = heldDuration >= 0.08 ? -11.5 : -9.5
                if !track.key.frame.insetBy(dx: hysteresisDx, dy: hysteresisDy).contains(pt),
                   distFromStart > minSlideDist,
                   let newKey = nearestKey(at: pt),
                   case .char(let newRaw) = newKey.kind,
                   newKey.id != track.key.id {
                    track.holdTimer?.invalidate()
                    track.key = newKey
                    track.runnerUpChar = nil
                    track.runnerUpMargin = 999.0
                    armAccentHoldTimer(for: track, raw: newRaw)
                    updateCalloutOverlay()
                    setNeedsDisplay()
                }
            }
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let track = activeTouches.removeValue(forKey: touch) else { continue }
            track.holdTimer?.invalidate()

            if track.isSwipingWord {
                track.swipePoints.append(touch.location(in: self))
                let keyCenters: [KaonaSwipeDecoder.KeyCenter] = keys.compactMap { k in
                    if case .char(let raw) = k.kind {
                        return KaonaSwipeDecoder.KeyCenter(char: raw, center: CGPoint(x: k.frame.midX, y: k.frame.midY))
                    }
                    return nil
                }
                let customWords = KaonaSharedConfig.customDictionary.map { $0.replacement.isEmpty ? $0.word : $0.replacement }
                    + KaonaSharedConfig.builtInContextualVocabulary
                let decoded = swipeDecoder.decode(
                    points: track.swipePoints,
                    keys: keyCenters,
                    lang: uiLanguage,
                    userWords: customWords
                )
                if let best = decoded.first {
                    let wasUpper = isUpper
                    coordinator?.commitSwipedWordFromCanvas(
                        best,
                        alternatives: Array(decoded.dropFirst().prefix(2)),
                        isUpperStart: wasUpper
                    )
                } else if let finalKey = nearestKey(at: touch.location(in: self)), case .char = finalKey.kind {
                    track.key = finalKey
                    track.isSwipingWord = false
                    commitCharacterTrack(track)
                }
                continue
            }

            switch track.key.kind {
            case .char:
                commitCharacterTrack(track)
                if track.didSlideFromModifier {
                    if case .pageSwitch = track.initialKind {
                        page = .letters
                    } else if case .shift = track.initialKind, shiftMode == .shift {
                        shiftMode = .lower
                    }
                }

            case .space:
                if track.isSpaceTrackpad {
                    // Cursor moved via trackpad: resync shadow buffer from host & disarm Quick Rephrase suffix
                    coordinator?.invalidateQuickRephraseOnManualTyping()
                    if let (before, _) = coordinator?.proxyReadContext?() {
                        coordinator?.typingEngine.syncFromHostDocument(before: before)
                    }
                    syncAutoShiftFromEngine()
                    coordinator?.refreshQuickType()
                } else {
                    handleSpaceTap()
                }

            case .returnKey:
                if coordinator?.isSearchingEmoji == true {
                    coordinator?.isSearchingEmoji = false
                    coordinator?.emojiSearchCanvasPage = .letters
                } else if isReturnEnabled {
                    commitDelimiterOrChar("\n")
                }

            case .emojiSwitch:
                if coordinator?.isSearchingEmoji == true {
                    coordinator?.isSearchingEmoji = false
                    coordinator?.emojiSearchCanvasPage = .letters
                } else {
                    coordinator?.page = .emoji
                }

            case .globeSwitch:
                coordinator?.proxyAdvanceInputMode?()

            case .delete:
                stopDeleteRepeatTimer()

            case .shift:
                // If user held Shift while tapping letters with the other thumb, release Shift cleanly on lift!
                if track.didChordWithOtherFinger && shiftMode == .shift {
                    shiftMode = .lower
                    coordinator?.refreshQuickType()
                }

            case .pageSwitch:
                // If user held 123 while tapping digits with the other thumb, return to ABC on lift!
                if track.didChordWithOtherFinger && page != .letters {
                    page = .letters
                }
            }
        }

        updateCalloutOverlay()
        setNeedsDisplay()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if let track = activeTouches.removeValue(forKey: touch) {
                track.holdTimer?.invalidate()
                if case .delete = track.initialKind {
                    stopDeleteRepeatTimer()
                }
            }
        }
        updateCalloutOverlay()
        setNeedsDisplay()
    }

    /// Snappy Apple French iOS Long-Press Accent Physics:
    /// - `0.24s` (`240 ms`) hold delay on `.common` RunLoop mode (instant feel even when pressing near the edge of `a`).
    /// - Base letter (`e`, `a`, `u`, `i`, `o`, `c`, …) is included as slot 0 over the held key, and if the user already nudged slightly toward the accent while holding (`>= 10 pt`), pre-selects the primary accent (`à`, `é`, `ù`, `î`, `ô`, `ç`) immediately on popup open!
    private func armAccentHoldTimer(for track: TouchTrack, raw: String) {
        track.holdTimer?.invalidate()
        guard let opts = accentOptionsForKey(raw.lowercased()), !opts.isEmpty else { return }
        let timer = Timer(timeInterval: 0.24, repeats: false) { [weak self, weak track] _ in
            guard let self = self, let track = track, !track.isSwipingWord else { return }
            track.isAccentPopupActive = true
            let baseDisplay = self.displayString(for: raw)
            let mappedAccents = opts.map { self.displayString(for: $0) }.filter { $0 != baseDisplay }
            let combined = [baseDisplay] + mappedAccents

            let isRightSide = track.key.frame.midX > (self.bounds.width * 0.52)
            let dxFromStart = track.currentPoint.x - track.startPoint.x
            if isRightSide {
                track.accentOptions = combined.reversed()
                let defaultIdx = max(0, track.accentOptions.count - 1)
                if dxFromStart <= -10.0 && track.accentOptions.count >= 2 {
                    track.selectedAccentIndex = max(0, defaultIdx - 1)
                } else {
                    track.selectedAccentIndex = defaultIdx
                }
            } else {
                track.accentOptions = combined
                if dxFromStart >= 10.0 && track.accentOptions.count >= 2 {
                    track.selectedAccentIndex = 1
                } else {
                    track.selectedAccentIndex = 0
                }
            }
            if self.hapticsEnabled {
                self.selectionFeedback.selectionChanged()
                self.selectionFeedback.prepare()
            }
            self.updateCalloutOverlay()
        }
        RunLoop.main.add(timer, forMode: .common)
        track.holdTimer = timer
    }

    private var isShiftFingerCurrentlyHeld: Bool {
        activeTouches.values.contains {
            if case .shift = $0.initialKind { return true }
            return false
        }
    }

    private func handleSpaceTap() {
        guard let coord = coordinator else { return }
        if coord.isSearchingEmoji {
            if !coord.emojiSearchQuery.isEmpty && !coord.emojiSearchQuery.hasSuffix(" ") {
                coord.emojiSearchQuery.append(" ")
            }
            if page == .numbers || page == .symbols {
                page = .letters
            }
            syncAutoShiftFromEngine()
            return
        }
        coord.markLocalKeystroke()
        let now = CACurrentMediaTime()
        let shadow = coord.typingEngine.shadowBefore
        let kbType = coord.currentKeyboardType
        let allowDoubleSpace = doubleSpacePeriodEnabled && kbType != .URL && kbType != .emailAddress

        if allowDoubleSpace,
           (now - lastSpaceTapTime) < 0.30,
           shadow.hasSuffix(" "),
           shadow.count >= 2,
           let prevChar = shadow.dropLast().last,
           (prevChar.isLetter || prevChar.isNumber) {
            coord.proxyDeleteBackward?()
            if !coord.typingEngine.shadowBefore.isEmpty {
                _ = coord.typingEngine.handleBackspace(
                    proxyDeleteBackward: {},
                    proxyInsertText: { _ in },
                    readHostBeforeIfEmpty: { nil }
                )
            }
            coord.proxyInsertText?(". ")
            coord.typingEngine.appendInserted(". ")
            lastSpaceTapTime = 0
        } else {
            let autoCorr = coord.isAutoCorrectActiveInCurrentField
            coord.typingEngine.commitDelimiter(
                " ",
                autoCorrectEnabled: autoCorr,
                isSecureField: coord.currentIsSecureField,
                proxyDeleteBackward: { coord.proxyDeleteBackward?() },
                proxyInsertText: { text in coord.proxyInsertText?(text) }
            )
            lastSpaceTapTime = now
            if page == .numbers || page == .symbols {
                let is123Held = activeTouches.values.contains {
                    if case .pageSwitch = $0.initialKind { return true }
                    return false
                }
                if !is123Held {
                    page = .letters
                }
            }
        }
        syncAutoShiftFromEngine()
        coord.scheduleQuickTypeRefresh(immediate: true)
    }

    private func commitDelimiterOrChar(
        _ str: String,
        runnerUpChar: Character? = nil,
        runnerUpMargin: CGFloat = 999.0
    ) {
        guard let coord = coordinator else { return }
        if coord.isSearchingEmoji {
            if str == "\n" {
                coord.isSearchingEmoji = false
                coord.emojiSearchCanvasPage = .letters
            } else {
                coord.emojiSearchQuery.append(str.lowercased())
            }
            syncAutoShiftFromEngine()
            return
        }
        coord.markLocalKeystroke()
        // In Pokémon GO search mode, `,`, `!`, `;`, `:` are Pogo query operators — only Return (`\n`) acts as a delimiter!
        let isPunctDelimiter = coord.isPogoBarActive
            ? (str == "\n")
            : (str == "\n" || str == "." || str == "," || str == "?" || str == "!" || str == ";" || str == ":")
        if isPunctDelimiter {
            let autoCorr = coord.isAutoCorrectActiveInCurrentField
            coord.typingEngine.commitDelimiter(
                str,
                autoCorrectEnabled: autoCorr,
                isSecureField: coord.currentIsSecureField,
                proxyDeleteBackward: { coord.proxyDeleteBackward?() },
                proxyInsertText: { text in coord.proxyInsertText?(text) }
            )
            syncAutoShiftFromEngine()
            coord.scheduleQuickTypeRefresh(immediate: true)
        } else {
            coord.proxyInsertText?(str)
            coord.typingEngine.appendInserted(str)
            coord.typingEngine.recordSpatialTap(char: str, runnerUp: runnerUpChar, marginPt: runnerUpMargin)
            syncAutoShiftFromEngine()
            // Coalesce QuickType SwiftUI bar updates by 22ms during rapid letter bursts so 120Hz touch frames NEVER stall!
            coord.scheduleQuickTypeRefresh(immediate: false)
        }
    }

    private func commitCharacterTrack(_ track: TouchTrack) {
        guard case .char(let raw) = track.key.kind else { return }
        let chosen: String
        let isFromAccentPopup = track.isAccentPopupActive && track.selectedAccentIndex < track.accentOptions.count
        if isFromAccentPopup {
            chosen = track.accentOptions[track.selectedAccentIndex]
        } else {
            chosen = displayString(for: raw)
        }

        commitDelimiterOrChar(
            chosen,
            runnerUpChar: isFromAccentPopup ? nil : track.runnerUpChar,
            runnerUpMargin: isFromAccentPopup ? 999.0 : track.runnerUpMargin
        )

        // Keep uppercase active if another finger is physically holding Shift; otherwise drop `.shift -> .lower`
        if shiftMode == .shift && !isShiftFingerCurrentlyHeld {
            syncAutoShiftFromEngine()
        }

        // Typing apostrophe in 123 mode returns to letters automatically (iOS FR behavior)
        if page != .letters && (chosen == "'" || chosen == "’") {
            page = .letters
        }
    }

    private func performSingleBackspace() {
        guard let coord = coordinator else { return }
        if coord.isSearchingEmoji {
            if !coord.emojiSearchQuery.isEmpty {
                coord.emojiSearchQuery.removeLast()
            }
            syncAutoShiftFromEngine()
            return
        }
        coord.markLocalKeystroke()
        _ = coord.typingEngine.handleBackspace(
            proxyDeleteBackward: { coord.proxyDeleteBackward?() },
            proxyInsertText: { text in coord.proxyInsertText?(text) },
            readHostBeforeIfEmpty: { coord.proxyReadContext?().0 }
        )
        syncAutoShiftFromEngine()
        coord.refreshQuickType()
    }

    private func performWordBackspace() {
        guard let coord = coordinator else { return }
        if coord.isSearchingEmoji {
            var q = coord.emojiSearchQuery
            while q.last?.isWhitespace == true { q.removeLast() }
            while let last = q.last, !last.isWhitespace { q.removeLast() }
            coord.emojiSearchQuery = q
            syncAutoShiftFromEngine()
            return
        }
        coord.markLocalKeystroke()
        coord.typingEngine.deleteWordBackward(
            proxyDeleteBackward: { coord.proxyDeleteBackward?() },
            readHostBeforeIfEmpty: { coord.proxyReadContext?().0 }
        )
        syncAutoShiftFromEngine()
        coord.refreshQuickType()
    }

    private func startDeleteRepeatTimer() {
        stopDeleteRepeatTimer()
        deleteHoldTicks = 0
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.deleteHoldTicks += 1
            if self.deleteHoldTicks < 4 { return } // 0.34s initial delay
            UIDevice.current.playInputClick()
            if self.deleteHoldTicks > 16 {
                // Smooth whole-word deletion after 1.36s sustained hold!
                if self.deleteHoldTicks % 2 == 0 {
                    self.performWordBackspace()
                    self.fireLightKeyHaptic()
                }
            } else {
                self.performSingleBackspace()
            }
        }
    }

    private func stopDeleteRepeatTimer() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
        deleteHoldTicks = 0
    }

    public func syncAutoShiftFromEngine() {
        guard shiftMode != .capsLock, !isShiftFingerCurrentlyHeld else { return }
        guard let coord = coordinator else { return }
        if coord.isSearchingEmoji {
            shiftMode = .lower
            return
        }
        if !coord.settings.autoCapitalizeEnabled {
            shiftMode = .lower
            return
        }
        let shouldCap = coord.typingEngine.shouldAutoCapitalize(
            autocapType: coord.currentAutocapType,
            keyboardType: coord.currentKeyboardType
        )
        shiftMode = shouldCap ? .shift : .lower
    }

    private func updateCalloutOverlay() {
        if let swipingTrack = activeTouches.values.first(where: { $0.isSwipingWord }) {
            overlayCalloutView.configureSwipeTrail(points: swipingTrack.swipePoints, isDark: isDark)
            return
        }

        if let track = activeTouches.values.first(where: {
            if case .char = $0.key.kind { return true }
            return false
        }), case .char(let raw) = track.key.kind {
            let label = displayString(for: raw)
            overlayCalloutView.configure(
                keyFrame: track.key.frame,
                label: label,
                isDark: isDark,
                isAccentMode: track.isAccentPopupActive,
                accentOptions: track.accentOptions,
                selectedAccentIndex: track.selectedAccentIndex,
                onComputedAccentCells: { cells in
                    let wereEmpty = track.accentCellFrames.isEmpty
                    track.accentCellFrames = cells
                    // Ensure initial highlighted cell is the exact cell closest to the user's held key when clamped near screen edges!
                    if wereEmpty && !cells.isEmpty {
                        var closest = track.selectedAccentIndex
                        var bestD = CGFloat.greatestFiniteMagnitude
                        for (idx, r) in cells.enumerated() {
                            let d = abs(r.midX - track.key.frame.midX)
                            if d < bestD {
                                bestD = d
                                closest = idx
                            }
                        }
                        if closest != track.selectedAccentIndex && track.accentOptions[closest] == label {
                            track.selectedAccentIndex = closest
                        }
                    }
                }
            )
        } else {
            overlayCalloutView.clear()
        }
    }
}

// MARK: - Unified Apple Key Paddle Callout, Screen-Clamped Accent Bar & QuickPath Glide Trail View
private final class AppleCalloutOverlayView: UIView {
    private var keyFrame: CGRect = .zero
    private var label: String = ""
    private var isDark: Bool = true
    private var isAccentMode: Bool = false
    private var accentOptions: [String] = []
    private var selectedAccentIndex: Int = 0
    private var swipeTrailPoints: [CGPoint] = []
    private var onComputedAccentCells: (([CGRect]) -> Void)?
    private var clearLingerWorkItem: DispatchWorkItem? = nil

    func configure(
        keyFrame: CGRect,
        label: String,
        isDark: Bool,
        isAccentMode: Bool,
        accentOptions: [String],
        selectedAccentIndex: Int,
        onComputedAccentCells: @escaping ([CGRect]) -> Void
    ) {
        clearLingerWorkItem?.cancel()
        clearLingerWorkItem = nil
        self.swipeTrailPoints = []
        self.keyFrame = keyFrame
        self.label = label
        self.isDark = isDark
        self.isAccentMode = isAccentMode
        self.accentOptions = accentOptions
        self.selectedAccentIndex = selectedAccentIndex
        self.onComputedAccentCells = onComputedAccentCells
        setNeedsDisplay()
    }

    func configureSwipeTrail(points: [CGPoint], isDark: Bool) {
        clearLingerWorkItem?.cancel()
        clearLingerWorkItem = nil
        self.label = ""
        self.isAccentMode = false
        self.accentOptions = []
        self.isDark = isDark
        self.swipeTrailPoints = points.suffix(36)
        setNeedsDisplay()
    }

    func clear(immediate: Bool = false) {
        clearLingerWorkItem?.cancel()
        clearLingerWorkItem = nil
        guard !label.isEmpty || !swipeTrailPoints.isEmpty else { return }
        if immediate || isAccentMode || !swipeTrailPoints.isEmpty {
            label = ""
            isAccentMode = false
            accentOptions = []
            swipeTrailPoints = []
            setNeedsDisplay()
            return
        }
        // Subtle 38ms Apple paddle fade-linger on ballistic fast taps (cancelled instantly when next key lands!)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.label = ""
            self.isAccentMode = false
            self.accentOptions = []
            self.swipeTrailPoints = []
            self.setNeedsDisplay()
        }
        clearLingerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.038, execute: work)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        // 1. Optional QuickPath Glide Trail
        if swipeTrailPoints.count >= 2 {
            let count = swipeTrailPoints.count
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for i in 1..<count {
                let p0 = CGPoint(x: swipeTrailPoints[i - 1].x, y: swipeTrailPoints[i - 1].y + 76.0)
                let p1 = CGPoint(x: swipeTrailPoints[i].x, y: swipeTrailPoints[i].y + 76.0)
                let frac = CGFloat(i) / CGFloat(count - 1)
                let width = 2.0 + frac * 5.5
                let alpha = 0.12 + frac * 0.72
                ctx.setLineWidth(width)
                UIColor(red: 0.48, green: 0.90, blue: 0.82, alpha: alpha).setStroke()
                ctx.move(to: p0)
                ctx.addLine(to: p1)
                ctx.strokePath()
            }
            ctx.restoreGState()
            return
        }

        guard !label.isEmpty else { return }

        // Offset keyFrame by +76pt vertically because AppleCalloutOverlayView starts at y = -76pt above Row 1
        let kf = keyFrame.offsetBy(dx: 0, dy: 76.0)

        let fill = isDark
            ? UIColor(red: 0.36, green: 0.36, blue: 0.38, alpha: 1.0)
            : UIColor.white
        let strokeColor = isDark
            ? UIColor.white.withAlphaComponent(0.18)
            : UIColor.black.withAlphaComponent(0.16)
        let textColor = isDark ? UIColor.white : UIColor.black

        if isAccentMode && !accentOptions.isEmpty {
            let pad: CGFloat = 4.0
            let count = accentOptions.count
            let hasMultiChar = accentOptions.contains { $0.count > 1 }
            let preferredCellW: CGFloat = hasMultiChar ? 48.0 : 38.0
            let maxAvailW = max(120.0, bounds.width - 8.0 - pad * 2.0)
            let cellW: CGFloat = min(preferredCellW, maxAvailW / CGFloat(max(1, count)))
            let cellH: CGFloat = 46.0
            let totalW = CGFloat(count) * cellW + pad * 2.0
            let barH = cellH + pad * 2.0

            // Unified 0.52 threshold matching `armAccentHoldTimer` so base letter cell sits directly over `kf.midX`!
            let isRightHalf = kf.midX > (bounds.width * 0.52)
            var barX: CGFloat = isRightHalf
                ? (kf.midX + cellW * 0.5 + pad - totalW)
                : (kf.midX - pad - cellW * 0.5)
            barX = max(3.0, min(bounds.width - totalW - 3.0, barX))

            let barY = kf.minY - barH - 6.0
            let barRect = CGRect(x: barX, y: barY, width: totalW, height: barH)
            let neckRect = CGRect(
                x: kf.minX,
                y: barRect.maxY - 6.0,
                width: kf.width,
                height: kf.maxY - (barRect.maxY - 6.0)
            )

            let unionPath = UIBezierPath(roundedRect: barRect, cornerRadius: 10.5)
            let neckPath = UIBezierPath(roundedRect: neckRect, cornerRadius: 8.5)
            unionPath.append(neckPath)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 9, color: UIColor.black.withAlphaComponent(0.40).cgColor)
            fill.setFill()
            unionPath.fill()
            ctx.restoreGState()

            strokeColor.setStroke()
            let barBorder = UIBezierPath(roundedRect: barRect, cornerRadius: 10.5)
            barBorder.lineWidth = 0.7
            barBorder.stroke()

            var computedCellsInCanvas: [CGRect] = []
            for (i, opt) in accentOptions.enumerated() {
                let cellRect = CGRect(
                    x: barX + pad + CGFloat(i) * cellW,
                    y: barY + pad,
                    width: cellW,
                    height: cellH
                )
                computedCellsInCanvas.append(cellRect.offsetBy(dx: 0, dy: -76.0))

                if i == selectedAccentIndex {
                    let selPath = UIBezierPath(roundedRect: cellRect.insetBy(dx: 1.5, dy: 2.0), cornerRadius: 7.5)
                    UIColor.systemBlue.setFill()
                    selPath.fill()
                }

                let fontSize: CGFloat = opt.count > 2 ? 14.0 : (opt.count == 2 ? 16.5 : (cellW < 34.0 ? 19.0 : 21.0))
                let font = UIFont.systemFont(ofSize: fontSize, weight: i == selectedAccentIndex ? .semibold : .regular)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: i == selectedAccentIndex ? UIColor.white : textColor
                ]
                let sz = (opt as NSString).size(withAttributes: attrs)
                let pt = CGPoint(x: cellRect.midX - sz.width * 0.5, y: cellRect.midY - sz.height * 0.5)
                (opt as NSString).draw(at: pt, withAttributes: attrs)
            }
            onComputedAccentCells?(computedCellsInCanvas)
        } else {
            // Authentic Apple Key Paddle Magnifier
            let upperW: CGFloat = max(kf.width + 15.0, 50.0)
            let upperH: CGFloat = 53.0
            var upperX = kf.midX - upperW * 0.5
            upperX = max(2.0, min(bounds.width - upperW - 2.0, upperX))
            let upperY = kf.minY - upperH + 4.0
            let upperRect = CGRect(x: upperX, y: upperY, width: upperW, height: upperH)

            let unionPath = UIBezierPath(roundedRect: upperRect, cornerRadius: 9.5)
            let basePath = UIBezierPath(roundedRect: kf, cornerRadius: 8.5)
            unionPath.append(basePath)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 7, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            fill.setFill()
            unionPath.fill()
            ctx.restoreGState()

            let font = UIFont.systemFont(ofSize: 31.0, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor
            ]
            let sz = (label as NSString).size(withAttributes: attrs)
            let pt = CGPoint(
                x: upperRect.midX - sz.width * 0.5,
                y: upperRect.minY + (upperH - 6.0 - sz.height) * 0.5
            )
            (label as NSString).draw(at: pt, withAttributes: attrs)
        }
    }
}

// MARK: - Zero-Churn UIViewRepresentable Bridge
private struct AppleUIKitKeyboardRepresentable: UIViewRepresentable {
    let coordinator: KeyboardSessionCoordinator
    let page: AppleKeyboardPage
    let isDark: Bool
    let showGlobeKey: Bool
    let uiLanguage: KaonaUILanguage
    let physicalLayout: KaonaPhysicalLayout

    func makeUIView(context: Context) -> AppleUIKitKeyboardCanvas {
        let view = AppleUIKitKeyboardCanvas(frame: .zero)
        view.coordinator = coordinator
        view.isDark = isDark
        view.showGlobeKey = showGlobeKey
        view.uiLanguage = uiLanguage
        view.physicalLayout = physicalLayout
        view.spaceLabel = KaonaL10n.bilingualSpaceLabel(
            uiLanguage,
            layout: physicalLayout,
            enabled: coordinator.settings.bilingualKeyboardEnabled
        )
        view.hapticsEnabled = coordinator.settings.hapticFeedbackEnabled
        view.hapticStrength = coordinator.settings.hapticStrength
        view.doubleSpacePeriodEnabled = coordinator.settings.doubleSpacePeriodEnabled
        view.spaceTrackpadEnabled = coordinator.settings.spaceTrackpadEnabled
        view.swipeToTypeEnabled = coordinator.settings.swipeToTypeEnabled
        if coordinator.isSearchingEmoji {
            view.shiftMode = .lower
            view.page = page
            view.updateReturnAppearance(
                label: uiLanguage == .fr ? "Terminé" : "Done",
                isActionBlue: true,
                isEnabled: true,
                isDefaultIcon: false
            )
        } else {
            view.updateReturnAppearance(
                label: coordinator.returnKeyLabel,
                isActionBlue: coordinator.isReturnActionBlue,
                isEnabled: coordinator.isReturnEnabled,
                isDefaultIcon: coordinator.isDefaultReturnIcon
            )
        }
        coordinator.canvasView = view
        return view
    }

    func updateUIView(_ uiView: AppleUIKitKeyboardCanvas, context: Context) {
        if uiView.isDark != isDark {
            uiView.isDark = isDark
        }
        if uiView.showGlobeKey != showGlobeKey {
            uiView.showGlobeKey = showGlobeKey
        }
        let desiredSpace = KaonaL10n.bilingualSpaceLabel(
            uiLanguage,
            layout: physicalLayout,
            enabled: coordinator.settings.bilingualKeyboardEnabled
        )
        if uiView.uiLanguage != uiLanguage {
            uiView.uiLanguage = uiLanguage
        }
        if uiView.physicalLayout != physicalLayout {
            uiView.physicalLayout = physicalLayout
        }
        if uiView.spaceLabel != desiredSpace {
            uiView.spaceLabel = desiredSpace
        }
        if uiView.hapticsEnabled != coordinator.settings.hapticFeedbackEnabled {
            uiView.hapticsEnabled = coordinator.settings.hapticFeedbackEnabled
        }
        if uiView.hapticStrength != coordinator.settings.hapticStrength {
            uiView.hapticStrength = coordinator.settings.hapticStrength
        }
        if uiView.doubleSpacePeriodEnabled != coordinator.settings.doubleSpacePeriodEnabled {
            uiView.doubleSpacePeriodEnabled = coordinator.settings.doubleSpacePeriodEnabled
        }
        if uiView.spaceTrackpadEnabled != coordinator.settings.spaceTrackpadEnabled {
            uiView.spaceTrackpadEnabled = coordinator.settings.spaceTrackpadEnabled
        }
        if uiView.swipeToTypeEnabled != coordinator.settings.swipeToTypeEnabled {
            uiView.swipeToTypeEnabled = coordinator.settings.swipeToTypeEnabled
        }
        if coordinator.isSearchingEmoji {
            if uiView.page != page {
                uiView.page = page
            }
            uiView.updateReturnAppearance(
                label: uiLanguage == .fr ? "Terminé" : "Done",
                isActionBlue: true,
                isEnabled: true,
                isDefaultIcon: false
            )
        } else {
            if page != .emoji && page != .aiAssistant && page != .pogoKeywords && page != .clipboard && uiView.page != page {
                uiView.page = page
            }
            uiView.updateReturnAppearance(
                label: coordinator.returnKeyLabel,
                isActionBlue: coordinator.isReturnActionBlue,
                isEnabled: coordinator.isReturnEnabled,
                isDefaultIcon: coordinator.isDefaultReturnIcon
            )
        }
    }
}

private struct AppleEmojiSection: Identifiable {
    let id: Int
    let title: String
    let icon: String
    let emojis: [String]
}

private struct EmojiSectionOffsetKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - Root Keyboard View (Translucent Native Backdrop + 3-Slot QuickType/Voice Bar + 120Hz UIKit Key Plane)
struct KaonaKeyboardRootView: View {
    @ObservedObject var coordinator: KeyboardSessionCoordinator
    @Environment(\.openURL) private var openURLAction
    @Environment(\.colorScheme) private var systemColorScheme

    private static let defaultFrequent30: [String] = [
        "😂", "🥹", "❤️", "🔥", "🙏", "😭", "😍", "😅", "👍", "🫡",
        "✨", "🎉", "🤔", "😎", "🥰", "👏", "🙌", "🤝", "💪", "✅",
        "🤣", "😘", "🥳", "🫶", "🚀", "💯", "👀", "😉", "🎶", "☀️"
    ]

    @State private var selectedEmojiCategory: Int = 0
    @State private var isProgrammaticEmojiScroll: Bool = false
    @State private var frequentEmojis: [String] = {
        let saved = KaonaSharedConfig.sharedDefaults.stringArray(forKey: "kaona_frequent_emojis") ?? []
        var merged = saved
        for em in Self.defaultFrequent30 where !merged.contains(em) {
            merged.append(em)
            if merged.count >= 30 { break }
        }
        return Array(merged.prefix(30))
    }()
    @State private var emojiDeleteTimer: Timer? = nil
    @State private var isEmojiBackspacePressed: Bool = false

    private var isDark: Bool { coordinator.isDark }

    private var letterKeyColor: Color {
        isDark ? Color(white: 0.38).opacity(0.90) : Color.white.opacity(0.96)
    }

    private var specialKeyColor: Color {
        isDark ? Color(white: 0.25).opacity(0.90) : Color(red: 0.67, green: 0.69, blue: 0.74).opacity(0.90)
    }

    private var keyTextColor: Color {
        isDark ? .white : .black
    }

    private var keyShadowColor: Color {
        Color.black.opacity(isDark ? 0.42 : 0.28)
    }

    private static let emojiCategoryIcons: [Int: String] = [
        0: "clock",
        1: "face.smiling",
        2: "pawprint.fill",
        3: "fork.knife",
        4: "soccerball",
        5: "car.fill",
        6: "lightbulb.fill",
        7: "character.textbox",
        8: "flag.fill"
    ]

    /// Exact 9 iOS Emoji Categories backed by `KaonaEmojiCatalog` (1,584 Apple emojis + 30 Frequent cells)
    private var emojiSections: [AppleEmojiSection] {
        let lang = coordinator.uiLanguage
        var sections: [AppleEmojiSection] = [
            AppleEmojiSection(
                id: 0,
                title: KaonaL10n.emojiCategoryTitle(0, lang),
                icon: "clock",
                emojis: Array(frequentEmojis.prefix(30))
            )
        ]
        for catId in 1...8 {
            sections.append(
                AppleEmojiSection(
                    id: catId,
                    title: KaonaL10n.emojiCategoryTitle(catId, lang),
                    icon: Self.emojiCategoryIcons[catId] ?? "face.smiling",
                    emojis: KaonaEmojiCatalog.sectionsByCategory[catId] ?? []
                )
            )
        }
        return sections
    }

    var body: some View {
        GeometryReader { geo in
            let barH: CGFloat = geo.size.width >= 420
                ? (coordinator.showPredictionsBar ? 45.0 : 39.0)
                : (coordinator.sizeBarHeightFallback)
            let canvasH = max(210.0, geo.size.height - barH)

            VStack(spacing: 0) {
                if coordinator.page == .emoji {
                    AnyView(appleFullEmojiKeyboardView(totalHeight: geo.size.height))
                } else if coordinator.page == .aiAssistant {
                    AnyView(kaonaAIAssistantDrawerView(totalHeight: geo.size.height))
                } else if coordinator.page == .clipboard {
                    AnyView(kaonaClipboardDrawerView(totalHeight: geo.size.height))
                } else if coordinator.page == .pogoKeywords {
                    AnyView(kaonaPogoKeywordsDrawerView(totalHeight: geo.size.height))
                } else {
                    AnyView(quickTypeVoiceBar)
                        .frame(height: barH)
                        .padding(.horizontal, 6)

                    AppleUIKitKeyboardRepresentable(
                        coordinator: coordinator,
                        page: coordinator.page,
                        isDark: isDark,
                        showGlobeKey: coordinator.needsInputModeSwitchKey,
                        uiLanguage: coordinator.uiLanguage,
                        physicalLayout: coordinator.physicalLayout
                    )
                    .frame(height: canvasH)
                    .zIndex(50)
                }
            }
        }
        // Transparent background so UIInputView's native iOS 18 system variable blur shines seamlessly!
        .background(Color.clear)
        .onAppear {
            coordinator.swiftUIOpenURL = { url in
                openURLAction(url)
            }
            coordinator.ingestSwiftUIColorScheme(systemColorScheme)
        }
        .onChange(of: systemColorScheme) { _, newScheme in
            coordinator.ingestSwiftUIColorScheme(newScheme)
        }
    }

    private func pokeballGraphic(highlighted: Bool, size: CGFloat = 15.5) -> some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(highlighted ? 0.96 : (isDark ? 0.78 : 0.92)))
            // Top half red (or subtle monochrome when idle in non-game fields)
            Circle()
                .fill(highlighted ? Color(red: 0.93, green: 0.22, blue: 0.23) : keyTextColor.opacity(0.42))
                .mask(
                    VStack(spacing: 0) {
                        Rectangle().frame(height: size * 0.5)
                        Color.clear
                    }
                )
            Rectangle()
                .fill(Color.black.opacity(highlighted ? 0.85 : 0.55))
                .frame(width: size, height: max(1.4, size * 0.10))
            Circle()
                .stroke(Color.black.opacity(highlighted ? 0.82 : 0.45), lineWidth: 1.1)
            Circle()
                .fill(Color.white)
                .frame(width: size * 0.36, height: size * 0.36)
                .overlay(
                    Circle()
                        .stroke(Color.black.opacity(highlighted ? 0.85 : 0.55), lineWidth: 1.2)
                )
        }
        .frame(width: size, height: size)
    }

    private var pogoInlineQuickBar: some View {
        // Full-width ranked PogoSphere chips with authentic vector icons (`interaction&cadeau` #1, `Shiny`, `Chanceux`, `XXL`, `XXS`, `Obscur`, `Purifié`, `100%`, `RemoteTrade`)
        // Operators `&`, `,`, `!` removed on request; strictly clipped hit-testing via `KaonaCrispHorizontalStrip` so swiping never triggers taps and never blocks `[✕]`!
        KaonaCrispHorizontalStrip(height: 30, resetSignature: coordinator.pogoSuggestions.map(\.id).joined(separator: "|")) {
            HStack(spacing: 5.5) {
                ForEach(coordinator.pogoSuggestions) { chip in
                    Button(action: {
                        guard !KaonaStripDragGuard.isSuppressingTap else { return }
                        coordinator.insertPogoChip(chip)
                    }) {
                        HStack(spacing: 4.5) {
                            if let kind = chip.iconKind {
                                KaonaPogoVectorIconView(kind: kind, size: 13.5)
                            }
                            Text(chip.label)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(keyTextColor)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 29)
                        .background(
                            Capsule()
                                .fill(letterKeyColor)
                                .overlay(
                                    Capsule()
                                        .stroke(
                                            Color.white.opacity(isDark ? 0.10 : 0.05),
                                            lineWidth: 0.7
                                        )
                                )
                                .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity)
        .zIndex(0)
    }

    private var dictatePillLabel: some View {
        HStack(spacing: 5) {
            Image("OrbSoft")
                .resizable()
                .scaledToFit()
                .frame(width: 17, height: 17)
            Image(systemName: "waveform")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(keyTextColor)
            Text(KaonaL10n.dictateButton(coordinator.uiLanguage))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(keyTextColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(letterKeyColor)
                .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
        )
    }

    // MARK: - 3-Slot Apple QuickType / PogoSphere Bar + Live Kaona Voice Dictation Bar + 🔴⚪ Pokéball & ✨ Smart Reply Buttons
    private var quickTypeVoiceBar: some View {
        HStack(spacing: 5) {
            if coordinator.voiceState == "listening" || coordinator.voiceState == "processing" {
                Button(action: {
                    coordinator.triggerVoiceAction(endpoint: "/cancel")
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(keyTextColor.opacity(0.85))
                        .frame(width: 29, height: 29)
                        .background(Circle().fill(specialKeyColor))
                }
                .buttonStyle(.plain)

                // Live Audio Spectrum + Real-Time Spoken Words / Explicit AI Cleanup or Voice Edit Status!
                HStack(spacing: 7) {
                    if coordinator.isVoiceEditMode {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(Color(red: 0.72, green: 0.54, blue: 1.0))
                    } else if coordinator.voiceState == "processing" {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    } else {
                        HStack(spacing: 2.0) {
                            ForEach(0..<9, id: \.self) { i in
                                let idx = min(15, Int(Double(i) * 1.6))
                                let v = idx < coordinator.bars.count ? coordinator.bars[idx] : 0.09
                                Capsule()
                                    .fill(v > 0.14 ? Color(red: 0.48, green: 0.90, blue: 0.82) : keyTextColor.opacity(0.32))
                                    .frame(width: 2.3, height: max(4, CGFloat(v * 20.0)))
                                    .animation(.linear(duration: 0.09), value: v)
                            }
                        }
                    }

                    Text(
                        !coordinator.livePartial.isEmpty
                            ? coordinator.livePartial
                            : (coordinator.voiceState == "processing"
                                ? (coordinator.isVoiceEditMode
                                    ? (coordinator.uiLanguage == .fr ? "🪄 Édition vocale IA…" : "🪄 Applying voice edit…")
                                    : KaonaL10n.aiCleanupPrompt(coordinator.uiLanguage))
                                : (coordinator.isVoiceEditMode
                                    ? KaonaL10n.tr("voice_edit.listening", coordinator.uiLanguage)
                                    : KaonaL10n.speakNowPrompt(coordinator.uiLanguage)))
                    )
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(!coordinator.livePartial.isEmpty ? keyTextColor : keyTextColor.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)

                if coordinator.voiceState == "processing" {
                    // Instant 0 ms Escape Hatch ("Insérer brut" / "Insert raw") if live stream already captured words!
                    if !coordinator.livePartial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(action: {
                            coordinator.triggerVoiceAction(endpoint: "/insert_raw")
                        }) {
                            Text(KaonaL10n.insertRawButton(coordinator.uiLanguage))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(keyTextColor)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(letterKeyColor))
                        }
                        .buttonStyle(.plain)
                    }

                    // Crystal-clear "Nettoyage IA…" badge (replaces cryptic "AI…")
                    HStack(spacing: 4) {
                        ProgressView()
                            .scaleEffect(0.68)
                            .tint(.white)
                        Text(KaonaL10n.aiCleanupPrompt(coordinator.uiLanguage))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(red: 0.24, green: 0.56, blue: 0.52)))
                } else {
                    if !coordinator.isVoiceEditMode && !coordinator.currentIsSecureField {
                        Button(action: {
                            coordinator.toggleLiveFieldStreamingFromKeyboard()
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: coordinator.liveFieldStreamingEnabled ? "bolt.fill" : "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                Text(
                                    coordinator.liveFieldStreamingEnabled
                                        ? (coordinator.uiLanguage == .fr ? "Direct" : "Live")
                                        : (coordinator.uiLanguage == .fr ? "Fin" : "End")
                                )
                                .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundColor(
                                coordinator.liveFieldStreamingEnabled
                                    ? Color(red: 0.56, green: 0.94, blue: 0.84)
                                    : Color(red: 0.82, green: 0.72, blue: 1.0)
                            )
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(specialKeyColor)
                                    .overlay(
                                        Capsule().stroke(
                                            (coordinator.liveFieldStreamingEnabled
                                                ? Color(red: 0.48, green: 0.90, blue: 0.82)
                                                : Color(red: 0.68, green: 0.54, blue: 1.0)).opacity(0.45),
                                            lineWidth: 0.9
                                        )
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: {
                        coordinator.triggerVoiceAction(endpoint: "/stop")
                    }) {
                        HStack(spacing: 5) {
                            Image("OrbSoft")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 17, height: 17)
                            Text(KaonaL10n.finishButton(coordinator.uiLanguage))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color(red: 0.88, green: 0.22, blue: 0.16)))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                if let cand = coordinator.autoLearnCandidate {
                    HStack(spacing: 5) {
                        Image(systemName: "character.book.closed.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        Text(
                            cand.original.caseInsensitiveCompare(cand.corrected) == .orderedSame
                                ? "« \(cand.corrected) »"
                                : "\(cand.original) → \(cand.corrected)"
                        )
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(keyTextColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: {
                            coordinator.acceptAutoLearnCandidate()
                        }) {
                            Text(coordinator.uiLanguage == .fr ? "+ Dico" : "+ Dict")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(red: 0.20, green: 0.54, blue: 0.50)))
                        }
                        .buttonStyle(.plain)
                        Button(action: {
                            coordinator.dismissAutoLearnCandidate()
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(keyTextColor.opacity(0.6))
                                .frame(width: 20, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, maxHeight: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(specialKeyColor.opacity(0.92))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.42), lineWidth: 0.9)
                            )
                    )
                } else if !coordinator.agentToastBanner.isEmpty {
                    Button(action: {
                        coordinator.agentToastBanner = ""
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                            Text(coordinator.agentToastBanner)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(keyTextColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, maxHeight: 32, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(red: 0.14, green: 0.34, blue: 0.32).opacity(0.55))
                        )
                    }
                    .buttonStyle(.plain)
                } else if coordinator.isPogoAuthorized && coordinator.isPogoBarActive {
                    pogoInlineQuickBar
                } else if !coordinator.currentIsSecureField
                    && coordinator.smartReplyBarEnabled
                    && (coordinator.isQuickRephraseArmed || coordinator.hasSelectedTextForRephrase || coordinator.isGeneratingQuickRephrase) {
                    quickRephraseInlinePill
                } else if coordinator.showPredictionsBar {
                    HStack(spacing: 0) {
                        ForEach(Array(coordinator.quickTypeSlots.prefix(3).enumerated()), id: \.element.id) { idx, slot in
                            if idx > 0 {
                                Rectangle()
                                    .fill(keyTextColor.opacity(0.16))
                                    .frame(width: 0.8, height: 20)
                                    .allowsHitTesting(false)
                            }
                            Button(action: {
                                coordinator.selectQuickTypeSlot(slot)
                            }) {
                                ZStack {
                                    // Full-bleed invisible hit surface so tapping the extreme left/right/top/bottom edges of "à" always registers!
                                    Color.white.opacity(0.001)

                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(
                                            slot.isPrimaryAutoCorrect
                                                ? (isDark
                                                    ? Color(red: 0.24, green: 0.48, blue: 0.92).opacity(0.42)
                                                    : Color(red: 0.20, green: 0.46, blue: 0.95).opacity(0.18))
                                                : Color.clear
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .stroke(
                                                    slot.isPrimaryAutoCorrect
                                                        ? Color(red: 0.38, green: 0.64, blue: 1.0).opacity(isDark ? 0.55 : 0.38)
                                                        : Color.clear,
                                                    lineWidth: 0.8
                                                )
                                        )
                                        .padding(.horizontal, 1.5)
                                        .padding(.vertical, 2.5)

                                    Text(slot.display)
                                        .font(.system(size: 15.5, weight: slot.isPrimaryAutoCorrect ? .semibold : .regular))
                                        .foregroundColor(
                                            slot.isPrimaryAutoCorrect
                                                ? (isDark ? Color.white : Color(red: 0.08, green: 0.24, blue: 0.54))
                                                : keyTextColor
                                        )
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.78)
                                        .padding(.horizontal, 4)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }

                // 🔴⚪ Pokémon GO (PogoSphere) 1-Tap Search Mode & Studio Button + Crisp `[✕]` Close Button — only when a PogoSphere profile is chosen
                if coordinator.isPogoAuthorized
                    && coordinator.settings.pokemonGoModeEnabled
                    && !coordinator.currentIsSecureField
                    && (coordinator.settings.alwaysShowPogoButtonInKeyboard || coordinator.isLikelyPogoField || coordinator.isPogoBarActive) {
                    Button(action: {
                        coordinator.togglePogoBarOrDrawerFromTopButton()
                    }) {
                        pokeballGraphic(
                            highlighted: coordinator.isPogoBarActive || coordinator.isLikelyPogoField,
                            size: 15.5
                        )
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(specialKeyColor)
                                .overlay(
                                    Circle()
                                        .stroke(
                                            coordinator.isPogoBarActive
                                                ? Color(red: 0.93, green: 0.24, blue: 0.25).opacity(0.65)
                                                : Color.clear,
                                            lineWidth: 1.1
                                        )
                                )
                                .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .zIndex(60)

                    if coordinator.isPogoBarActive {
                        Button(action: {
                            coordinator.dismissPogoBarForCurrentField()
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(keyTextColor.opacity(0.92))
                                .frame(width: 32, height: 30)
                                .background(
                                    Circle()
                                        .fill(specialKeyColor)
                                        .overlay(
                                            Circle()
                                                .stroke(keyTextColor.opacity(0.14), lineWidth: 0.8)
                                        )
                                        .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .zIndex(70)
                    }
                }

                // 🪄 Direct Voice Edit (`Speak to Edit`) or 1-Tap Undo right after a Voice Edit!
                if !coordinator.isPogoBarActive {
                    if coordinator.showTopBarUndo && coordinator.aiUndoSnapshot != nil {
                        Button(action: {
                            coordinator.undoLastAIRewrite()
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 11, weight: .bold))
                                Text(coordinator.uiLanguage == .fr ? "Annuler" : "Undo")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                            .background(
                                Capsule()
                                    .fill(specialKeyColor)
                                    .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    } else if coordinator.hasEditableDraftInField {
                        Button(action: {
                            coordinator.startDirectVoiceEdit()
                        }) {
                            voiceEditWandCircle
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 📋 Smart Clipboard (15 Text + Images) & Express Vault Button
                if coordinator.settings.smartClipboardEnabled
                    && !coordinator.isPogoBarActive
                    && !coordinator.currentIsSecureField {
                    Button(action: {
                        coordinator.openClipboardDrawer()
                    }) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(keyTextColor.opacity(0.90))
                                .frame(width: 30, height: 30)
                                .background(
                                    Circle()
                                        .fill(specialKeyColor)
                                        .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                                )
                            if coordinator.hasPendingClipboardCaptureDot {
                                Circle()
                                    .fill(Color(red: 0.42, green: 0.92, blue: 0.80))
                                    .frame(width: 7, height: 7)
                                    .offset(x: -1, y: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                // ✨ In-Keyboard AI Tone, Memory & Smart Reply Drawer Button
                if coordinator.smartReplyBarEnabled && !coordinator.isPogoBarActive {
                    Button(action: {
                        coordinator.openAIAssistantDrawer()
                    }) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                            .frame(width: 31, height: 30)
                            .background(
                                Circle()
                                    .fill(specialKeyColor)
                                    .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                // Compact Instant Kaona Voice Button (Always tries < 3 ms background IPC on 127.0.0.1:28765/start first with 0 app switch, and only auto-hops if daemon was swipe-killed!):
                Button(action: {
                    coordinator.triggerVoiceAction(endpoint: "/start")
                }) {
                    if coordinator.isPogoBarActive {
                        compactDictateCircle
                    } else {
                        dictatePillLabel
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        coordinator.selectReturnHostAppFromKeyboard("", triggerDictation: false)
                    } label: {
                        Label(
                            coordinator.uiLanguage == .fr ? "Retour auto : App précédente" : "Auto-Return: Previous App",
                            systemImage: coordinator.settings.preferredReturnAppId.isEmpty ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
                        )
                    }
                    Divider()
                    ForEach(coordinator.availableReturnHostApps) { target in
                        Button {
                            coordinator.selectReturnHostAppFromKeyboard(target.id, triggerDictation: true)
                        } label: {
                            Label(
                                coordinator.uiLanguage == .fr
                                    ? "Dicter & revenir vers \(target.displayName)"
                                    : "Dictate & return to \(target.displayName)",
                                systemImage: coordinator.settings.preferredReturnAppId == target.id ? "checkmark.circle.fill" : target.sfSymbol
                            )
                        }
                    }
                }
            }
        }
    }

    private var quickRephraseInlinePill: some View {
        let lang = coordinator.uiLanguage
        let totalVariants = max(0, coordinator.quickRephraseVariants.count - 1)
        let hasVariants = totalVariants > 0
        let idx = coordinator.quickRephraseIndex

        let pillTitle: String = {
            if coordinator.isGeneratingQuickRephrase {
                return KaonaL10n.tr("kb.rephrase_loading", lang)
            } else if hasVariants {
                if idx == 0 {
                    return KaonaL10n.tr("kb.rephrase_orig", lang)
                }
                return "\(KaonaL10n.tr("kb.rephrase_pill", lang)) #\(idx)/\(totalVariants)"
            } else {
                return KaonaL10n.tr("kb.rephrase_pill", lang)
            }
        }()

        return HStack(spacing: 5) {
            Button(action: {
                coordinator.triggerOrCycleQuickRephrase()
            }) {
                HStack(spacing: 5) {
                    if coordinator.isGeneratingQuickRephrase {
                        ProgressView()
                            .scaleEffect(0.68)
                            .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                            .frame(width: 13, height: 13)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(
                                (hasVariants && idx > 0)
                                    ? .white
                                    : Color(red: 0.56, green: 0.90, blue: 0.84)
                            )
                    }
                    Text(pillTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor((hasVariants && idx > 0) ? .white : keyTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(
                    Capsule()
                        .fill(
                            (hasVariants && idx > 0)
                                ? Color(red: 0.18, green: 0.54, blue: 0.50)
                                : specialKeyColor
                        )
                        .overlay(
                            Capsule()
                                .stroke(
                                    Color(red: 0.56, green: 0.90, blue: 0.84).opacity((hasVariants && idx > 0) ? 0.58 : 0.36),
                                    lineWidth: 0.9
                                )
                        )
                        .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isGeneratingQuickRephrase)

            if hasVariants && idx > 0 {
                Button(action: {
                    coordinator.undoQuickRephrase()
                }) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(keyTextColor.opacity(0.92))
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(specialKeyColor)
                                .overlay(
                                    Circle()
                                        .stroke(keyTextColor.opacity(0.16), lineWidth: 0.8)
                                )
                                .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            if coordinator.isQuickRephraseArmed && !coordinator.isGeneratingQuickRephrase {
                Button(action: {
                    coordinator.dismissQuickRephrase()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(keyTextColor.opacity(0.62))
                        .frame(width: 24, height: 28)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var voiceEditWandCircle: some View {
        Image(systemName: "wand.and.stars")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(Color(red: 0.74, green: 0.56, blue: 1.0))
            .frame(width: 30, height: 30)
            .background(
                Circle()
                    .fill(specialKeyColor)
                    .overlay(
                        Circle()
                            .stroke(Color(red: 0.70, green: 0.50, blue: 0.98).opacity(0.38), lineWidth: 0.9)
                    )
                    .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
            )
    }

    private var compactDictateCircle: some View {
        Image(systemName: "waveform")
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundColor(isDark ? Color(red: 0.56, green: 0.90, blue: 0.84) : keyTextColor)
            .frame(width: 30, height: 30)
            .background(
                Circle()
                    .fill(letterKeyColor)
                    .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
            )
    }

    // MARK: - 📋 Smart Clipboard History (15 Text + Images + Pinned) & 🔒 Face ID Express Vault Drawer
    private func kaonaClipboardDrawerView(totalHeight: CGFloat) -> some View {
        let lang = coordinator.uiLanguage
        let recentItems = coordinator.clipboardItems.filter { !$0.isPinned }
        let pinnedItems = coordinator.clipboardItems.filter(\.isPinned)
        let vaultItems = coordinator.vaultItems

        return VStack(alignment: .leading, spacing: 7) {
            // 1. Header Bar: Segmented Tabs + Capture Button + ABC Return
            HStack(spacing: 5) {
                HStack(spacing: 3) {
                    clipboardTabPill(
                        idx: 0,
                        icon: "clock",
                        title: lang == .fr ? "Récents" : "Recent",
                        count: recentItems.count
                    )
                    clipboardTabPill(
                        idx: 1,
                        icon: "pin.fill",
                        title: lang == .fr ? "Épinglés" : "Pinned",
                        count: pinnedItems.count
                    )
                    clipboardTabPill(
                        idx: 2,
                        icon: coordinator.isVaultUnlockedInKB ? "lock.open.fill" : "lock.fill",
                        title: lang == .fr ? "Coffre" : "Vault",
                        count: vaultItems.count
                    )
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(specialKeyColor))

                Spacer(minLength: 2)

                if coordinator.clipboardDrawerTab != 2 {
                    Button(action: {
                        coordinator.captureCurrentSystemClipboardInDrawer()
                    }) {
                        Image(systemName: "plus.square.on.square")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color(red: 0.52, green: 0.92, blue: 0.84))
                            .frame(width: 30, height: 28)
                            .background(Circle().fill(specialKeyColor))
                    }
                    .buttonStyle(.plain)
                } else if coordinator.isVaultUnlockedInKB {
                    Button(action: {
                        coordinator.lockVaultFromKeyboard()
                    }) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.orange)
                            .frame(width: 30, height: 28)
                            .background(Circle().fill(specialKeyColor))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    coordinator.closeClipboardDrawer()
                }) {
                    Text("ABC")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(keyTextColor)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(letterKeyColor).shadow(color: keyShadowColor, radius: 0, x: 0, y: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.top, 7)

            if !coordinator.clipboardStatusToast.isEmpty {
                Text(coordinator.clipboardStatusToast)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Color(red: 0.52, green: 0.94, blue: 0.84))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(red: 0.14, green: 0.34, blue: 0.32).opacity(0.45))
                    )
                    .padding(.horizontal, 8)
            }

            // 2. Active Tab Content
            if coordinator.clipboardDrawerTab == 0 {
                clipboardItemListView(
                    items: recentItems,
                    emptyTitle: lang == .fr
                        ? "Aucune copie récente — copie du texte ou une image puis touche +"
                        : "No recent clips — copy text or an image then tap +",
                    showClearAll: !recentItems.isEmpty
                )
            } else if coordinator.clipboardDrawerTab == 1 {
                clipboardItemListView(
                    items: pinnedItems,
                    emptyTitle: lang == .fr
                        ? "Aucun élément épinglé — touche 📌 sur un texte ou une image pour le garder"
                        : "No pinned clips — tap 📌 on any text or image to keep it permanently",
                    showClearAll: false
                )
            } else {
                vaultDrawerTabView(items: vaultItems)
            }
        }
        .frame(height: totalHeight, alignment: .top)
    }

    private func clipboardTabPill(idx: Int, icon: String, title: String, count: Int) -> some View {
        let selected = coordinator.clipboardDrawerTab == idx
        return Button(action: {
            UIDevice.current.playInputClick()
            coordinator.fireSelectionHaptic()
            coordinator.clipboardDrawerTab = idx
        }) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                Text(count > 0 ? "\(title) \(count)" : title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(selected ? (isDark ? .black : .white) : keyTextColor.opacity(0.82))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        selected
                            ? (isDark ? Color(red: 0.56, green: 0.90, blue: 0.84) : Color(red: 0.14, green: 0.44, blue: 0.92))
                            : Color.clear
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func clipboardItemListView(
        items: [KaonaClipboardItem],
        emptyTitle: String,
        showClearAll: Bool
    ) -> some View {
        let lang = coordinator.uiLanguage
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6.5) {
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 22, weight: .light))
                            .foregroundColor(keyTextColor.opacity(0.38))
                        Text(emptyTitle)
                            .font(.system(size: 12))
                            .foregroundColor(keyTextColor.opacity(0.62))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        Button(action: {
                            coordinator.captureCurrentSystemClipboardInDrawer()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text(lang == .fr ? "Capturer le presse-papiers actuel" : "Capture current clipboard")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundColor(isDark ? .black : .white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(red: 0.52, green: 0.90, blue: 0.82)))
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 34)
                } else {
                    ForEach(items) { item in
                        clipboardRowCard(item)
                    }

                    if showClearAll {
                        HStack {
                            Button(action: {
                                coordinator.openAppClipboardVaultManager()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(lang == .fr ? "Gérer dans l'app" : "Manage in app")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundColor(keyTextColor.opacity(0.75))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(specialKeyColor))
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button(action: {
                                coordinator.clearRecentClipboardItems()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(lang == .fr ? "Vider les récents" : "Clear recent")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(specialKeyColor))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
            .background(KaonaScrollPocketKiller())
        }
        .kaonaNoScrollEdgeBlur()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clipboardRowCard(_ item: KaonaClipboardItem) -> some View {
        let lang = coordinator.uiLanguage
        return HStack(spacing: 8) {
            Button(action: {
                coordinator.insertClipboardItem(item)
            }) {
                HStack(spacing: 9) {
                    if item.kind == .image {
                        if let thumb = coordinator.clipboardThumbnails[item.id] {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                                )
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(specialKeyColor)
                                    .frame(width: 48, height: 48)
                                Image(systemName: "photo.fill")
                                    .font(.system(size: 18))
                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(lang == .fr ? "Image copiée" : "Copied image")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(keyTextColor)
                                Text(item.text)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(keyTextColor.opacity(0.58))
                            }
                            HStack(spacing: 5) {
                                Image(systemName: "doc.on.clipboard.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(Color(red: 0.52, green: 0.92, blue: 0.84))
                                Text(lang == .fr ? "Toucher pour copier & coller" : "Tap to copy & paste")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(Color(red: 0.52, green: 0.92, blue: 0.84))
                                Text("· \(item.relativeTimeBadge)")
                                    .font(.system(size: 10))
                                    .foregroundColor(keyTextColor.opacity(0.48))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.text)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundColor(keyTextColor)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 5) {
                                if !item.sourceHint.isEmpty {
                                    Text(item.sourceHint)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(Color(red: 0.54, green: 0.90, blue: 0.84))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.white.opacity(isDark ? 0.10 : 0.08)))
                                }
                                Text(item.relativeTimeBadge)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(keyTextColor.opacity(0.48))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 4) {
                Button(action: {
                    coordinator.togglePinClipboardItem(item)
                }) {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(item.isPinned ? Color(red: 0.52, green: 0.92, blue: 0.84) : keyTextColor.opacity(0.55))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(specialKeyColor.opacity(0.85)))
                }
                .buttonStyle(.plain)

                Button(action: {
                    coordinator.deleteClipboardItem(item)
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(keyTextColor.opacity(0.50))
                        .frame(width: 24, height: 28)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(letterKeyColor)
                .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
        )
    }

    private func vaultDrawerTabView(items: [KaonaVaultItem]) -> some View {
        let lang = coordinator.uiLanguage
        let unlocked = coordinator.isVaultUnlockedInKB
        let directItems = items.filter { !$0.requiresBiometrics }
        let lockedProtectedCount = unlocked ? 0 : items.filter(\.requiresBiometrics).count
        let visibleItems = unlocked ? items : directItems

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 7) {
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 24, weight: .light))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        Text(
                            lang == .fr
                                ? "Coffre Express vide — ajoute ton IBAN, SIRET, adresse ou liens rapides dans Kaona Flow."
                                : "Express Vault is empty — add IBAN, tax ID, address or quick links in Kaona Flow."
                        )
                        .font(.system(size: 12))
                        .foregroundColor(keyTextColor.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)

                        Button(action: {
                            coordinator.openAppClipboardVaultManager()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 11.5, weight: .bold))
                                Text(lang == .fr ? "Configurer le Coffre Express" : "Set up Express Vault")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundColor(isDark ? .black : .white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color(red: 0.52, green: 0.90, blue: 0.82)))
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                } else {
                    if lockedProtectedCount > 0 {
                        HStack(spacing: 10) {
                            Image(systemName: "faceid")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(Color(red: 0.54, green: 0.92, blue: 0.84))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(
                                    lang == .fr
                                        ? "\(lockedProtectedCount) secret\(lockedProtectedCount > 1 ? "s" : "") protégé\(lockedProtectedCount > 1 ? "s" : "") par Face ID"
                                        : "\(lockedProtectedCount) Face ID protected item\(lockedProtectedCount > 1 ? "s" : "")"
                                )
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(keyTextColor)
                                Text(lang == .fr ? "Déverrouillage rapide (10 min)" : "Quick unlock (10 min)")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(keyTextColor.opacity(0.60))
                            }
                            Spacer()
                            Button(action: {
                                coordinator.unlockVaultFromKeyboard()
                            }) {
                                HStack(spacing: 4) {
                                    if coordinator.isAuthenticatingVaultInKB {
                                        ProgressView().scaleEffect(0.65)
                                    } else {
                                        Image(systemName: "faceid")
                                            .font(.system(size: 11, weight: .bold))
                                    }
                                    Text(lang == .fr ? "Déverrouiller" : "Unlock")
                                        .font(.system(size: 11.5, weight: .bold))
                                }
                                .foregroundColor(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color(red: 0.54, green: 0.92, blue: 0.84)))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(letterKeyColor)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color(red: 0.54, green: 0.92, blue: 0.84).opacity(0.40), lineWidth: 1)
                                )
                        )
                    }

                    ForEach(visibleItems) { vItem in
                        Button(action: {
                            coordinator.insertVaultItem(vItem)
                        }) {
                            HStack(spacing: 9) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(specialKeyColor)
                                        .frame(width: 30, height: 30)
                                    Image(systemName: vItem.category.sfSymbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(Color(red: 0.54, green: 0.92, blue: 0.84))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(vItem.label)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundColor(keyTextColor)
                                            .lineLimit(1)
                                        if vItem.requiresBiometrics {
                                            Image(systemName: "faceid")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundColor(Color(red: 0.54, green: 0.92, blue: 0.84))
                                        }
                                    }
                                    Text(vItem.maskedPreview)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(keyTextColor.opacity(0.58))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(lang == .fr ? "Insérer" : "Insert")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(Color(red: 0.54, green: 0.92, blue: 0.84))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(specialKeyColor))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(letterKeyColor)
                                    .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Spacer()
                        Button(action: {
                            coordinator.openAppClipboardVaultManager()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(lang == .fr ? "Ajouter / gérer dans l'app" : "Add / manage in app")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(keyTextColor.opacity(0.75))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(specialKeyColor))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
            .background(KaonaScrollPocketKiller())
        }
        .kaonaNoScrollEdgeBlur()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 🔴⚪ Pokémon GO Search Studio Drawer (`https://pogosphere.com/u/<username>` + `search-keywords`)
    private func kaonaPogoKeywordsDrawerView(totalHeight: CGFloat) -> some View {
        let lang = coordinator.uiLanguage
        let allChips = KaonaPogoSearchCatalog.catalog(for: lang)
        let operators = allChips.filter { $0.category == .operators }
        let visibleChips = allChips.filter { $0.category == coordinator.pogoSelectedCategory }
        let currentQuery = coordinator.typingEngine.shadowBefore.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 7) {
            // 1. Header Bar: PogoSphere Title + Live Query Preview + Live Sync (chosen profile) / Clear / Backspace / ABC
            HStack(spacing: 5) {
                pokeballGraphic(highlighted: true, size: 15)
                Text(KaonaSharedConfig.pogoProfileUsername.uppercased())
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(keyTextColor.opacity(0.85))

                Text(currentQuery.isEmpty ? (lang == .fr ? "Champ vide" : "Empty query") : currentQuery)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(currentQuery.isEmpty ? keyTextColor.opacity(0.42) : Color(red: 0.56, green: 0.90, blue: 0.84))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(specialKeyColor)
                    )

                // Live 1-tap sync from https://pogosphere.com/u/<username>
                Button(action: {
                    UIDevice.current.playInputClick()
                    coordinator.triggerBackgroundPogoProfileSync(force: true)
                }) {
                    Group {
                        if coordinator.isSyncingPogoProfile {
                            ProgressView()
                                .scaleEffect(0.68)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        }
                    }
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(specialKeyColor))
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isSyncingPogoProfile)

                if !currentQuery.isEmpty {
                    Button(action: {
                        coordinator.clearCurrentHostField()
                    }) {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.96, green: 0.36, blue: 0.36))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(specialKeyColor))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    UIDevice.current.playInputClick()
                    _ = coordinator.typingEngine.handleBackspace(
                        proxyDeleteBackward: { coordinator.proxyDeleteBackward?() },
                        proxyInsertText: { txt in coordinator.proxyInsertText?(txt) },
                        readHostBeforeIfEmpty: { coordinator.proxyReadContext?().0 }
                    )
                    coordinator.refreshQuickType()
                }) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(keyTextColor)
                        .frame(width: 30, height: 28)
                        .background(Circle().fill(specialKeyColor))
                }
                .buttonStyle(.plain)

                Button(action: {
                    UIDevice.current.playInputClick()
                    coordinator.page = .letters
                    coordinator.canvasView?.page = .letters
                }) {
                    Text("ABC")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(keyTextColor)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5.5)
                        .background(Capsule().fill(letterKeyColor))
                }
                .buttonStyle(.plain)

                // 1-Tap Full Dismiss `[✕]`: closes both the PogoSphere Studio drawer AND the top Pokémon GO bar back to standard AZERTY
                Button(action: {
                    coordinator.dismissPogoBarForCurrentField()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(keyTextColor.opacity(0.92))
                        .frame(width: 30, height: 28)
                        .background(Circle().fill(specialKeyColor))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)

            // 2. Quick Operator Strip (`&`, `,`, `!`, `!#`, `-`, `+`, `@`, `*`) — Zero UIScrollView blur!
            KaonaCrispHorizontalStrip(height: 28) {
                HStack(spacing: 6) {
                    ForEach(operators) { opChip in
                        Button(action: {
                            coordinator.insertPogoChip(opChip)
                        }) {
                            HStack(spacing: 4) {
                                Text(opChip.label)
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.98, green: 0.42, blue: 0.42))
                                Text(opChip.subtitle)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(keyTextColor.opacity(0.65))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(specialKeyColor)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }

            // 3. Category Filter Pills (`👤 Profil <username>`, `PogoSphere`, `Qualités & Méga`, `IV, Âge & Attaques`, `Liste d’Amis`)
            KaonaCrispHorizontalStrip(height: 28) {
                HStack(spacing: 6) {
                    ForEach(KaonaPogoCategory.allCases.filter { $0 != .operators }) { cat in
                        let selected = (coordinator.pogoSelectedCategory == cat)
                        Button(action: {
                            coordinator.fireSelectionHaptic()
                            coordinator.pogoSelectedCategory = cat
                        }) {
                            Text(cat.title(for: lang))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(selected ? .white : keyTextColor.opacity(0.78))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background(
                                    Capsule()
                                        .fill(selected ? Color(red: 0.86, green: 0.23, blue: 0.24) : specialKeyColor)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }

            // 4. Scrollable 2-Column PogoSphere Keyword Cards (with authentic vector attribute icons)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)],
                    spacing: 7
                ) {
                    ForEach(visibleChips) { chip in
                        Button(action: {
                            coordinator.insertPogoChip(chip)
                        }) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    if let kind = chip.iconKind {
                                        KaonaPogoVectorIconView(kind: kind, size: 14.5)
                                    }
                                    Text(chip.label)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(keyTextColor)
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text(chip.insertString)
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                        .lineLimit(1)
                                        .frame(maxWidth: 74, alignment: .trailing)
                                }
                                Text(chip.subtitle)
                                    .font(.system(size: 10.5, weight: .regular))
                                    .foregroundColor(keyTextColor.opacity(0.58))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(letterKeyColor)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(Color.white.opacity(isDark ? 0.09 : 0.05), lineWidth: 0.7)
                                    )
                                    .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .background(KaonaScrollPocketKiller())
            }
            .kaonaNoScrollEdgeBlur()
        }
        .frame(height: totalHeight)
    }

    // MARK: - ✨ In-Keyboard AI Rewrite, Selected Text / Conversation Context & Fullscreen Drawer
    private func kaonaAIAssistantDrawerView(totalHeight: CGFloat) -> some View {
        let lang = coordinator.uiLanguage
        let hasDraft = !coordinator.aiDraftPreview.isEmpty
        let hasConv = !coordinator.aiConversationPreview.isEmpty
        let hasSelection = !coordinator.aiSelectedText.isEmpty
        let draftWordCount = coordinator.aiDraftPreview.split(whereSeparator: { $0.isWhitespace }).count
        let selWordCount = coordinator.aiSelectedText.split(whereSeparator: { $0.isWhitespace }).count

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4.5) {
                Image(systemName: coordinator.isMemorySubmodeInAI ? "brain.head.profile" : "sparkles")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(coordinator.isMemorySubmodeInAI ? Color(red: 0.72, green: 0.56, blue: 1.0) : Color(red: 0.56, green: 0.90, blue: 0.84))
                Text(
                    coordinator.isMemorySubmodeInAI
                        ? KaonaL10n.tr("memory.title", lang)
                        : KaonaL10n.tr("kb.ai.title", lang)
                )
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(keyTextColor.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                    .layoutPriority(1)

                Spacer(minLength: 2)

                // 🧠 Ask Kaona Memory Quick Toggle Pill right in the keyboard!
                Button(action: {
                    coordinator.fireSelectionHaptic()
                    coordinator.isMemorySubmodeInAI.toggle()
                    if coordinator.isMemorySubmodeInAI && coordinator.memoryAnswerInKB == nil && (hasDraft || hasConv) {
                        coordinator.askKaonaMemoryFromKeyboard()
                    }
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 10, weight: .bold))
                        Text(lang == .fr ? "Mémoire" : "Memory")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(coordinator.isMemorySubmodeInAI ? .white : keyTextColor.opacity(0.85))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(
                            coordinator.isMemorySubmodeInAI
                                ? Color(red: 0.50, green: 0.34, blue: 0.92)
                                : specialKeyColor
                        )
                    )
                }
                .buttonStyle(.plain)

                if coordinator.aiUndoSnapshot != nil && !coordinator.isRunningAI {
                    Button(action: {
                        coordinator.undoLastAIRewrite()
                    }) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.orange)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(specialKeyColor))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // 1-Tap Fullscreen / Compact Drawer Height (`312 pt` ↔ `456 pt`) — expands `UIRemoteKeyboardWindow` & maximizes reading viewport!
                Button(action: {
                    UIDevice.current.playInputClick()
                    coordinator.fireSelectionHaptic()
                    coordinator.isAIDrawerExpanded.toggle()
                }) {
                    Image(systemName: coordinator.isAIDrawerExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(coordinator.isAIDrawerExpanded ? .white : keyTextColor.opacity(0.84))
                        .frame(width: 28, height: 28)
                        .background(
                            Circle().fill(
                                coordinator.isAIDrawerExpanded
                                    ? Color(red: 0.20, green: 0.58, blue: 0.52)
                                    : specialKeyColor
                            )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if coordinator.isRunningAI {
                    ProgressView()
                        .scaleEffect(0.75)
                        .frame(width: 24, height: 28)
                } else {
                    Button(action: {
                        UIDevice.current.playInputClick()
                        coordinator.refreshContextualSmartReplies()
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(keyTextColor.opacity(0.78))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(specialKeyColor))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    UIDevice.current.playInputClick()
                    coordinator.page = .letters
                    coordinator.canvasView?.page = .letters
                }) {
                    Text(coordinator.aiUndoSnapshot != nil ? "✓ OK" : "ABC")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(coordinator.aiUndoSnapshot != nil ? .white : keyTextColor)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule().fill(
                                coordinator.aiUndoSnapshot != nil
                                    ? Color(red: 0.20, green: 0.58, blue: 0.52)
                                    : letterKeyColor
                            )
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)

            if coordinator.isMemorySubmodeInAI {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        KaonaCrispHorizontalStrip(height: 29) {
                            HStack(spacing: 6) {
                                let presetQs: [(String, String)] = lang == .fr
                                    ? [
                                        ("💻 Dicté sur mon PC ?", "Qu’est-ce que j’ai dicté sur mon PC aujourd’hui ou récemment ?"),
                                        ("📝 Dernières notes", "Résume mes dernières notes vocales et idées importantes."),
                                        ("👥 Dernières réunions", "Quels étaient les points clés et actions de mes dernières réunions ?")
                                      ]
                                    : [
                                        ("💻 PC Dictations", "What did I dictate on my PC today or recently?"),
                                        ("📝 Recent Notes", "Summarize my latest voice notes and key ideas."),
                                        ("👥 Recent Meetings", "What were the key takeaways from my latest meetings?")
                                      ]
                                if hasDraft || hasConv {
                                    Button(action: {
                                        coordinator.askKaonaMemoryFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "magnifyingglass")
                                                .font(.system(size: 10.5, weight: .bold))
                                            Text(lang == .fr ? "Chercher le texte actif" : "Search active text")
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(Capsule().fill(Color(red: 0.50, green: 0.34, blue: 0.92)))
                                    }
                                    .buttonStyle(.plain)
                                }
                                ForEach(presetQs, id: \.0) { chipTitle, fullQ in
                                    Button(action: {
                                        coordinator.askKaonaMemoryFromKeyboard(fullQ)
                                    }) {
                                        Text(chipTitle)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(keyTextColor)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5.5)
                                            .background(Capsule().fill(letterKeyColor))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                        }

                        if coordinator.isQueryingMemoryInKB {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.8)
                                Text(lang == .fr ? "Recherche dans ta mémoire PC + iPhone…" : "Searching your PC + iPhone memory…")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(keyTextColor.opacity(0.75))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(specialKeyColor))
                            .padding(.horizontal, 10)
                        } else if let ans = coordinator.memoryAnswerInKB {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text("🧠 \(ans.engineUsed) • \(ans.totalIndexedCount) souvenirs")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(Color(red: 0.74, green: 0.58, blue: 1.0))
                                    Spacer()
                                    Button(action: {
                                        coordinator.insertSmartReplyTemplate(ans.answerText, replaceExistingDraft: false)
                                    }) {
                                        HStack(spacing: 3) {
                                            Image(systemName: "arrow.up.left.circle.fill")
                                            Text(lang == .fr ? "Insérer" : "Insert")
                                        }
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(Capsule().fill(Color(red: 0.22, green: 0.58, blue: 0.52)))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Text(ans.answerText)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineSpacing(1.8)
                                    .foregroundColor(keyTextColor)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !ans.sources.isEmpty {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(ans.sources.prefix(3)) { src in
                                            Text("\(src.sourceBadge) • \(src.formattedDateLabel) — \(String(src.content.prefix(80)))")
                                                .font(.system(size: 10.5, weight: .regular))
                                                .foregroundColor(keyTextColor.opacity(0.62))
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(.top, 2)
                                }
                            }
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(specialKeyColor))
                            .padding(.horizontal, 10)
                        } else {
                            Text(KaonaL10n.tr("memory.desc", lang))
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(keyTextColor.opacity(0.72))
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(specialKeyColor))
                                .padding(.horizontal, 10)
                        }
                    }
                    .padding(.bottom, 8)
                    .background(KaonaScrollPocketKiller())
                }
                .kaonaNoScrollEdgeBlur()
            } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    // 0A. Ultra-Compact Selected Text, Conversation Context & Draft Pill Bar (Zero-blur `KaonaCrispHorizontalStrip`)
                    if hasSelection || hasConv || (hasDraft && coordinator.aiAppliedBadge.isEmpty) {
                        KaonaCrispHorizontalStrip(height: 29) {
                            HStack(spacing: 6) {
                                // Highlighted `selectedText` on iPhone: 1-tap peek + 1-tap toggle between `✏️ Reformuler` and `💬 Y répondre`!
                                if hasSelection {
                                    Button(action: {
                                        coordinator.fireSelectionHaptic()
                                        if coordinator.aiTreatSelectionAsIncoming {
                                            coordinator.showFullConvContextInAI.toggle()
                                        } else {
                                            coordinator.showFullDraftInAI.toggle()
                                        }
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "selection.pin.in.out")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                            Text(lang == .fr ? "Texte sélectionné (\(selWordCount) mots)" : "Selected text (\(selWordCount) words)")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(keyTextColor.opacity(0.92))
                                                .fixedSize(horizontal: true, vertical: false)
                                            Image(
                                                systemName: (coordinator.aiTreatSelectionAsIncoming ? coordinator.showFullConvContextInAI : coordinator.showFullDraftInAI)
                                                    ? "chevron.up" : "chevron.down"
                                            )
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(keyTextColor.opacity(0.5))
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(
                                            Capsule()
                                                .fill(specialKeyColor)
                                                .overlay(
                                                    Capsule()
                                                        .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.45), lineWidth: 0.9)
                                                )
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        coordinator.toggleSelectionContextRole()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: coordinator.aiTreatSelectionAsIncoming ? "bubble.left.and.bubble.right.fill" : "pencil.and.outline")
                                                .font(.system(size: 10, weight: .bold))
                                            Text(
                                                coordinator.aiTreatSelectionAsIncoming
                                                    ? (lang == .fr ? "Mode : Y répondre ⇄" : "Mode: Reply to it ⇄")
                                                    : (lang == .fr ? "Mode : Reformuler ⇄" : "Mode: Rewrite it ⇄")
                                            )
                                            .font(.system(size: 11, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.aiTreatSelectionAsIncoming
                                                    ? Color(red: 0.20, green: 0.56, blue: 0.52)
                                                    : Color(red: 0.44, green: 0.30, blue: 0.86)
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }

                                if hasConv && coordinator.aiConversationSource != "selection" {
                                    let convIcon: String = {
                                        switch coordinator.aiConversationSource {
                                        case "screen": return "text.viewfinder"
                                        case "mail": return "envelope.open.fill"
                                        default: return "checkmark.bubble.fill"
                                        }
                                    }()
                                    let convLabel: String = {
                                        switch coordinator.aiConversationSource {
                                        case "screen":
                                            return lang == .fr ? "Conversation écran active" : "Screen chat active"
                                        case "mail":
                                            return lang == .fr ? "E-mail cité détecté" : "Quoted email detected"
                                        default:
                                            return lang == .fr ? "Message copié détecté" : "Copied message detected"
                                        }
                                    }()

                                    HStack(spacing: 5) {
                                        Button(action: {
                                            coordinator.fireSelectionHaptic()
                                            coordinator.showFullConvContextInAI.toggle()
                                        }) {
                                            HStack(spacing: 4) {
                                                Image(systemName: convIcon)
                                                    .font(.system(size: 10.5, weight: .bold))
                                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                                Text(convLabel)
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundColor(keyTextColor.opacity(0.88))
                                                    .fixedSize(horizontal: true, vertical: false)
                                                Image(systemName: coordinator.showFullConvContextInAI ? "chevron.up" : "chevron.down")
                                                    .font(.system(size: 8.5, weight: .bold))
                                                    .foregroundColor(keyTextColor.opacity(0.5))
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        if coordinator.aiConversationSource != "mail" {
                                            Button(action: {
                                                coordinator.clearAIConversationContext()
                                            }) {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundColor(keyTextColor.opacity(0.6))
                                                    .frame(width: 16, height: 16)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.leading, 9)
                                    .padding(.trailing, 6)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(specialKeyColor)
                                            .overlay(
                                                Capsule()
                                                    .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.32), lineWidth: 0.8)
                                            )
                                    )
                                }

                                if hasDraft && !hasSelection && coordinator.aiAppliedBadge.isEmpty {
                                    Button(action: {
                                        coordinator.fireSelectionHaptic()
                                        coordinator.showFullDraftInAI.toggle()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "pencil.line")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                            Text(lang == .fr ? "Brouillon (\(draftWordCount) mots)" : "Draft (\(draftWordCount) words)")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(keyTextColor.opacity(0.85))
                                                .fixedSize(horizontal: true, vertical: false)
                                            Image(systemName: coordinator.showFullDraftInAI ? "chevron.up" : "chevron.down")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundColor(keyTextColor.opacity(0.5))
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(specialKeyColor))
                                    }
                                    .buttonStyle(.plain)
                                }

                                if hasConv && coordinator.aiConversationSource == "clipboard" && !coordinator.clipboardPreview.isEmpty {
                                    let quickClipActions: [(String, String)] = [
                                        ("translate", KaonaL10n.tr("kb.ai.clip_translate", lang)),
                                        ("summary", KaonaL10n.tr("kb.ai.clip_summary", lang)),
                                        ("clean_paste", KaonaL10n.tr("kb.ai.clip_paste", lang))
                                    ]
                                    ForEach(quickClipActions, id: \.0) { mode, title in
                                        Button(action: {
                                            coordinator.performClipboardAction(mode)
                                        }) {
                                            Text(title)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(keyTextColor)
                                                .fixedSize(horizontal: true, vertical: false)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(Capsule().fill(letterKeyColor))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(coordinator.isRunningAI)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                        }
                    }

                    // Optional Peek: Only shown if user explicitly taps `Message sélectionné ▾`
                    if hasConv && coordinator.showFullConvContextInAI {
                        Text(coordinator.aiConversationPreview)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(keyTextColor.opacity(0.86))
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(specialKeyColor)
                            )
                            .padding(.horizontal, 10)
                    }

                    // 0B. Rewritten Draft Card (Auto-shown in full without truncation whenever user applies a Rewrite, or on manual peek)
                    if hasDraft && (!coordinator.aiAppliedBadge.isEmpty || coordinator.showFullDraftInAI) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "pencil.line")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                Text(KaonaL10n.tr("kb.ai.draft_label", lang))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(keyTextColor.opacity(0.62))

                                if !coordinator.aiAppliedBadge.isEmpty {
                                    Text(coordinator.aiAppliedBadge)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color(red: 0.20, green: 0.58, blue: 0.52)))
                                }
                                Spacer()
                            }

                            Text(coordinator.aiDraftPreview)
                                .font(.system(size: 13, weight: .medium))
                                .lineSpacing(1.8)
                                .foregroundColor(keyTextColor)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8.5)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(letterKeyColor.opacity(isDark ? 0.85 : 0.96))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(
                                            !coordinator.aiAppliedBadge.isEmpty
                                                ? Color(red: 0.48, green: 0.90, blue: 0.82).opacity(0.75)
                                                : keyTextColor.opacity(0.12),
                                            lineWidth: 1.0
                                        )
                                )
                        )
                        .padding(.horizontal, 10)
                    }

                    // 1. 1-Tap Full-Paragraph Contextual Suggestions & Smart Replies (Primary focus, ZERO 3-line truncation!)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(
                            hasDraft && !hasConv
                                ? (lang == .fr ? "REFORMULATIONS DE TON BROUILLON (1 TAP)" : "POLISHED VERSIONS OF YOUR DRAFT (1 TAP)")
                                : KaonaL10n.tr("kb.ai.reply_sec", lang)
                        )
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(keyTextColor.opacity(0.55))
                        .padding(.horizontal, 12)

                        if !coordinator.smartReplyItems.isEmpty {
                            VStack(spacing: 7) {
                                ForEach(Array(coordinator.smartReplyItems.prefix(4).enumerated()), id: \.offset) { _, reply in
                                    Button(action: {
                                        coordinator.insertSmartReplyTemplate(reply, replaceExistingDraft: true)
                                    }) {
                                        HStack(alignment: .top, spacing: 8) {
                                            Text(reply)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineSpacing(2.0)
                                                .foregroundColor(keyTextColor)
                                                .lineLimit(nil)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            Image(systemName: hasDraft ? "checkmark.circle.fill" : "arrow.up.left.circle.fill")
                                                .font(.system(size: 15.5))
                                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                                .padding(.top, 1)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .fill(specialKeyColor)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                        .stroke(keyTextColor.opacity(0.08), lineWidth: 0.8)
                                                )
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                        } else if coordinator.isRunningAI || coordinator.isOCRRunningInKB {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.8)
                                Text(
                                    coordinator.isOCRRunningInKB
                                        ? (lang == .fr ? "Lecture OCR de la conversation à l’écran…" : "Reading conversation screenshot via OCR…")
                                        : (lang == .fr ? "Analyse contextuelle en cours…" : "Generating contextual suggestions…")
                                )
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(keyTextColor.opacity(0.75))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(specialKeyColor))
                            .padding(.horizontal, 10)
                        } else {
                            // Honest, zero-filler contextual guide when compose field is empty and no message was copied/captured yet
                            VStack(alignment: .leading, spacing: 6) {
                                Text(KaonaL10n.tr("kb.ai.no_ctx_title", lang))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(keyTextColor)
                                Text(KaonaL10n.tr("kb.ai.no_ctx_hint", lang))
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundColor(keyTextColor.opacity(0.68))
                                    .fixedSize(horizontal: false, vertical: true)

                                HStack(spacing: 7) {
                                    Button(action: {
                                        UIDevice.current.playInputClick()
                                        coordinator.page = .letters
                                        coordinator.canvasView?.page = .letters
                                        coordinator.triggerVoiceAction(endpoint: "/start")
                                    }) {
                                        HStack(spacing: 5) {
                                            Image(systemName: "waveform")
                                                .font(.system(size: 11.5, weight: .bold))
                                            Text(lang == .fr ? "Dicter ma réponse" : "Dictate reply")
                                                .font(.system(size: 11.5, weight: .semibold))
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6.5)
                                        .background(Capsule().fill(Color(red: 0.22, green: 0.56, blue: 0.52)))
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        UIDevice.current.playInputClick()
                                        coordinator.refreshContextualSmartReplies()
                                    }) {
                                        HStack(spacing: 5) {
                                            Image(systemName: "text.viewfinder")
                                                .font(.system(size: 11.5, weight: .semibold))
                                            Text(lang == .fr ? "Relire sélection / écran" : "Re-scan selection / screen")
                                                .font(.system(size: 11.5, weight: .semibold))
                                        }
                                        .foregroundColor(keyTextColor)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6.5)
                                        .background(Capsule().fill(letterKeyColor))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.top, 2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(specialKeyColor))
                            .padding(.horizontal, 10)
                        }
                    }

                    // 2. Rewrite Current Draft / Incoming Text Section (Slim horizontal pills below suggestions)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(KaonaL10n.tr("kb.ai.rewrite_sec", lang))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(keyTextColor.opacity(0.55))
                            if !coordinator.aiStatusHint.isEmpty {
                                Spacer()
                                Text(coordinator.aiStatusHint)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(.orange)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 12)

                        KaonaCrispHorizontalStrip(height: 33) {
                            HStack(spacing: 7) {
                                if hasDraft {
                                    Button(action: {
                                        coordinator.startDirectVoiceEdit()
                                    }) {
                                        HStack(spacing: 5) {
                                            Image(systemName: "wand.and.stars")
                                                .font(.system(size: 11.5, weight: .bold))
                                            Text(KaonaL10n.tr("voice_edit.btn", lang))
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7.5)
                                        .background(
                                            Capsule()
                                                .fill(Color(red: 0.48, green: 0.30, blue: 0.92))
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }

                                ForEach(KaonaKeyboardAIAction.allCases) { action in
                                    Button(action: {
                                        coordinator.performKeyboardAIRewrite(action)
                                    }) {
                                        HStack(spacing: 5) {
                                            Image(systemName: action.iconName)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                            Text(action.title(for: lang))
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(keyTextColor)
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7.5)
                                        .background(
                                            Capsule()
                                                .fill(letterKeyColor)
                                                .shadow(color: keyShadowColor, radius: 0, x: 0, y: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(coordinator.isRunningAI)
                                }
                            }
                            .padding(.horizontal, 10)
                        }
                    }

                    // 3. Automatic / Manual Style Profile Selector (`Auto`, `Perso`, `Mail Pro`, `Vouvoiement`, `Prompt IA`, `Brut` — hidden in Fullscreen mode to maximize reading space!)
                    if !coordinator.isAIDrawerExpanded {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Text(KaonaL10n.tr("style.section", lang))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(keyTextColor.opacity(0.55))
                                if let activeCustom = coordinator.syncedStyleProfiles.first(where: { $0.id == coordinator.selectedCustomStyleId }) {
                                    Text("• ☁️ \(activeCustom.name)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(Color(red: 0.58, green: 0.78, blue: 1.0))
                                        .lineLimit(1)
                                } else if coordinator.selectedStyleProfile == .auto {
                                    let autoBadge: String = {
                                        switch coordinator.detectedHostStyleHint {
                                        case "work_email": return lang == .fr ? "• Détecté : Mail Pro" : "• Detected: Work Mail"
                                        case "ai_prompt": return lang == .fr ? "• Détecté : Prompt IA" : "• Detected: AI Prompt"
                                        default: return lang == .fr ? "• Détecté : Perso" : "• Detected: Chat"
                                        }
                                    }()
                                    Text(autoBadge)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                }
                            }
                            .padding(.horizontal, 12)

                            KaonaCrispHorizontalStrip(height: 30) {
                                HStack(spacing: 6) {
                                    ForEach(KaonaStyleProfile.allCases) { profile in
                                        let isSelected = coordinator.selectedCustomStyleId.isEmpty && (coordinator.selectedStyleProfile == profile)
                                        Button(action: {
                                            coordinator.selectStyleProfile(profile)
                                        }) {
                                            HStack(spacing: 4) {
                                                Image(systemName: profile.sfSymbol)
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                Text(profile.shortTitle(for: lang))
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .fixedSize(horizontal: true, vertical: false)
                                            }
                                            .foregroundColor(isSelected ? .white : keyTextColor.opacity(0.85))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5.5)
                                            .background(
                                                Capsule().fill(
                                                    isSelected
                                                        ? Color(red: 0.20, green: 0.56, blue: 0.52)
                                                        : specialKeyColor
                                                )
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    ForEach(coordinator.syncedStyleProfiles) { custom in
                                        let isCustomSelected = (coordinator.selectedCustomStyleId == custom.id)
                                        Button(action: {
                                            coordinator.selectCustomStyleProfile(custom)
                                        }) {
                                            HStack(spacing: 4) {
                                                Image(systemName: "icloud.fill")
                                                    .font(.system(size: 10, weight: .semibold))
                                                Text(custom.name)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .fixedSize(horizontal: true, vertical: false)
                                                if let langCode = custom.normalizedLanguageCode {
                                                    Text(langCode.uppercased())
                                                        .font(.system(size: 9.5, weight: .bold))
                                                        .padding(.horizontal, 4)
                                                        .padding(.vertical, 1)
                                                        .background(Capsule().fill(Color.white.opacity(isCustomSelected ? 0.22 : 0.12)))
                                                }
                                            }
                                            .foregroundColor(isCustomSelected ? .white : keyTextColor.opacity(0.88))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5.5)
                                            .background(
                                                Capsule().fill(
                                                    isCustomSelected
                                                        ? Color(red: 0.28, green: 0.44, blue: 0.88)
                                                        : specialKeyColor
                                                )
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 10)
                            }

                            // 4. 1-Tap Quick Typing Controls right inside the Keyboard (`🌓 Thème`, `📳 Vibrations`, `✨ Correction auto`, `FR  EN`)
                            KaonaCrispHorizontalStrip(height: 30) {
                                HStack(spacing: 6) {
                                    Button(action: {
                                        coordinator.cycleKeyboardThemeFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(
                                                systemName: coordinator.settings.keyboardThemeMode == "dark"
                                                    ? "moon.fill"
                                                    : (coordinator.settings.keyboardThemeMode == "light" ? "sun.max.fill" : "circle.lefthalf.filled")
                                            )
                                            .font(.system(size: 10.5, weight: .semibold))
                                            Text(coordinator.keyboardThemeShortLabel(for: lang))
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(coordinator.settings.keyboardThemeMode != "auto" ? .white : keyTextColor.opacity(0.82))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.settings.keyboardThemeMode != "auto"
                                                    ? Color(red: 0.34, green: 0.36, blue: 0.64)
                                                    : specialKeyColor
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        coordinator.cycleHapticsFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(
                                                systemName: coordinator.settings.hapticFeedbackEnabled
                                                    ? "iphone.radiowaves.left.and.right"
                                                    : "iphone.slash"
                                            )
                                            .font(.system(size: 10.5, weight: .semibold))
                                            Text(coordinator.hapticShortLabel(for: lang))
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(coordinator.settings.hapticFeedbackEnabled ? .white : keyTextColor.opacity(0.76))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.settings.hapticFeedbackEnabled
                                                    ? Color(red: 0.22, green: 0.54, blue: 0.50)
                                                    : specialKeyColor
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        coordinator.toggleLiveFieldStreamingFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: coordinator.liveFieldStreamingEnabled ? "bolt.fill" : "sparkles")
                                                .font(.system(size: 10.5, weight: .bold))
                                            Text(
                                                lang == .fr
                                                    ? (coordinator.liveFieldStreamingEnabled ? "Dictée : Direct champ" : "Dictée : Nettoyage IA")
                                                    : (coordinator.liveFieldStreamingEnabled ? "Dictation: Live Field" : "Dictation: AI Cleanup")
                                            )
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.liveFieldStreamingEnabled
                                                    ? Color(red: 0.16, green: 0.56, blue: 0.48)
                                                    : Color(red: 0.44, green: 0.32, blue: 0.84)
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        coordinator.triggerTimeMachineFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "gobackward.30")
                                                .font(.system(size: 10.5, weight: .bold))
                                            Text(
                                                coordinator.daemonTimeMachineSeconds >= 2
                                                    ? (lang == .fr ? "Rattraper -\(min(coordinator.settings.timeMachineWindowSeconds, coordinator.daemonTimeMachineSeconds)) s" : "Catch -\(min(coordinator.settings.timeMachineWindowSeconds, coordinator.daemonTimeMachineSeconds))s")
                                                    : (lang == .fr ? "Time-Machine -30 s" : "Time-Machine -30s")
                                            )
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(coordinator.daemonTimeMachineSeconds >= 2 ? .white : keyTextColor.opacity(0.76))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.daemonTimeMachineSeconds >= 2
                                                    ? Color(red: 0.78, green: 0.42, blue: 0.16)
                                                    : specialKeyColor
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        coordinator.toggleAutoCorrectFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: coordinator.settings.autoCorrectEnabled ? "checkmark.seal.fill" : "xmark.circle")
                                                .font(.system(size: 10.5, weight: .semibold))
                                            Text(
                                                lang == .fr
                                                    ? (coordinator.settings.autoCorrectEnabled ? "Correction auto : Oui" : "Correction auto : Non")
                                                    : (coordinator.settings.autoCorrectEnabled ? "Auto-Correct: On" : "Auto-Correct: Off")
                                            )
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(coordinator.settings.autoCorrectEnabled ? .white : keyTextColor.opacity(0.76))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.settings.autoCorrectEnabled
                                                    ? Color(red: 0.36, green: 0.44, blue: 0.88)
                                                    : specialKeyColor
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        coordinator.toggleBilingualFromKeyboard()
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "globe")
                                                .font(.system(size: 10.5, weight: .semibold))
                                            Text(coordinator.settings.bilingualKeyboardEnabled ? "FR  EN ✓" : "FR  EN Off")
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .foregroundColor(coordinator.settings.bilingualKeyboardEnabled ? .white : keyTextColor.opacity(0.76))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            Capsule().fill(
                                                coordinator.settings.bilingualKeyboardEnabled
                                                    ? Color(red: 0.24, green: 0.42, blue: 0.62)
                                                    : specialKeyColor
                                            )
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.bottom, 8)
                    } else {
                        Spacer(minLength: 10)
                    }
                }
                .background(KaonaScrollPocketKiller())
            }
            .kaonaNoScrollEdgeBlur()
            }
        }
        .frame(height: totalHeight)
    }

    private var filteredSearchEmojis: [String] {
        KaonaEmojiCatalog.search(
            query: coordinator.emojiSearchQuery,
            frequent: frequentEmojis,
            limit: 48
        )
    }

    // MARK: - Apple-style iOS Emoji Keyboard (`312 pt` grid / `319 pt` Original 4-Row Apple Keyboard Search Mode)
    @ViewBuilder
    private func appleFullEmojiKeyboardView(totalHeight: CGFloat) -> some View {
        let searchBarFill = isDark
            ? Color(red: 0.223, green: 0.235, blue: 0.270).opacity(0.94)
            : Color.black.opacity(0.075)

        if coordinator.isSearchingEmoji {
            appleEmojiSearchFullKeyboardView(totalHeight: totalHeight, searchBarFill: searchBarFill)
        } else {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    // 1. Top Translucent Blurred Search Header (`43 pt`)
                    HStack(spacing: 7) {
                        Button(action: {
                            UIDevice.current.playInputClick()
                            coordinator.fireKeyHaptic()
                            coordinator.emojiSearchCanvasPage = .letters
                            coordinator.isSearchingEmoji = true
                        }) {
                            HStack(spacing: 7) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundColor(keyTextColor.opacity(0.55))

                                Text(KaonaL10n.emojiSearchPlaceholder(coordinator.uiLanguage))
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundColor(keyTextColor.opacity(0.52))
                                    .lineLimit(1)

                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                                    .fill(searchBarFill)
                            )
                        }
                        .buttonStyle(.plain)

                        // Subtle Kaona Voice Trigger on trailing edge
                        if coordinator.voiceState == "listening" || coordinator.voiceState == "processing" {
                            Button(action: {
                                coordinator.triggerVoiceAction(endpoint: "/stop")
                            }) {
                                HStack(spacing: 4) {
                                    Image("OrbSoft")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 16, height: 16)
                                    Text(
                                        coordinator.voiceState == "processing"
                                            ? KaonaL10n.aiCleanupPrompt(coordinator.uiLanguage)
                                            : KaonaL10n.finishButton(coordinator.uiLanguage)
                                    )
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 34)
                                .background(Capsule().fill(Color(red: 0.88, green: 0.22, blue: 0.16)))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button(action: {
                                coordinator.triggerVoiceAction(endpoint: "/start")
                            }) {
                                Image("OrbSoft")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 20, height: 20)
                                    .frame(width: 34, height: 34)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                                            .fill(searchBarFill)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.top, 5)
                    .padding(.bottom, 4)
                    .background(
                        ZStack(alignment: .bottom) {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .opacity(isDark ? 0.42 : 0.68)
                            Rectangle()
                                .fill(keyTextColor.opacity(0.06))
                                .frame(height: 0.5)
                        }
                    )

                    // 2. Full 5-Row Apple Emoji Grid (`totalHeight - 93` leaves `50 pt` unclipped for bottom category scrubber!)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 20) {
                            ForEach(emojiSections) { section in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(section.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(keyTextColor.opacity(0.48))
                                        .lineLimit(1)
                                        .frame(height: 15, alignment: .leading)
                                        .padding(.leading, 2)
                                        .background(
                                            GeometryReader { secGeo in
                                                Color.clear.preference(
                                                    key: EmojiSectionOffsetKey.self,
                                                    value: [section.id: secGeo.frame(in: .named("kaonaEmojiScroll")).minX]
                                                )
                                            }
                                        )

                                    LazyHGrid(
                                        rows: Array(repeating: GridItem(.fixed(33.5), spacing: 2), count: 5),
                                        spacing: 6
                                    ) {
                                        ForEach(Array(section.emojis.enumerated()), id: \.offset) { _, em in
                                            Button(action: {
                                                UIDevice.current.playInputClick()
                                                coordinator.fireKeyHaptic()
                                                coordinator.proxyInsertText?(em)
                                                coordinator.typingEngine.appendInserted(em)
                                                recordFrequentEmoji(em)
                                            }) {
                                                Text(em)
                                                    .font(.system(size: 29.5))
                                                    .frame(width: 36, height: 33.5)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .id("emoji_sec_\(section.id)")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 2)
                    }
                    .kaonaNoScrollEdgeBlur()
                    .coordinateSpace(name: "kaonaEmojiScroll")
                    .onPreferenceChange(EmojiSectionOffsetKey.self) { offsets in
                        guard !isProgrammaticEmojiScroll, !offsets.isEmpty else { return }
                        let passed = offsets.filter { $0.value <= 85.0 }
                        if let current = passed.max(by: { $0.value < $1.value })?.key {
                            if selectedEmojiCategory != current {
                                selectedEmojiCategory = current
                            }
                        } else if let first = offsets.min(by: { $0.value < $1.value })?.key {
                            if selectedEmojiCategory != first {
                                selectedEmojiCategory = first
                            }
                        }
                    }
                    .frame(height: max(186, totalHeight - 93))

                    // 3. 9-Category Bottom Scrubber (`50 pt` total with `12 pt` bottom chin clearance — 100% unclipped!)
                    HStack(spacing: 2) {
                        Button(action: {
                            UIDevice.current.playInputClick()
                            coordinator.isSearchingEmoji = false
                            coordinator.emojiSearchQuery = ""
                            coordinator.emojiSearchCanvasPage = .letters
                            coordinator.page = .letters
                            coordinator.canvasView?.page = .letters
                        }) {
                            Text("ABC")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundColor(keyTextColor)
                                .frame(width: 42, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: 0) {
                            ForEach(emojiSections) { section in
                                let isSelected = (selectedEmojiCategory == section.id)
                                Button(action: {
                                    coordinator.fireSelectionHaptic()
                                    selectedEmojiCategory = section.id
                                    isProgrammaticEmojiScroll = true
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        proxy.scrollTo("emoji_sec_\(section.id)", anchor: .leading)
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
                                        isProgrammaticEmojiScroll = false
                                    }
                                }) {
                                    Image(systemName: section.icon)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(isSelected ? keyTextColor : keyTextColor.opacity(0.46))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 32)
                                        .background(
                                            Circle()
                                                .fill(isSelected ? (isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.11)) : Color.clear)
                                                .frame(width: 28, height: 28)
                                        )
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)

                        Image(systemName: isEmojiBackspacePressed ? "delete.left.fill" : "delete.left")
                            .font(.system(size: 17.5, weight: .regular))
                            .foregroundColor(keyTextColor)
                            .frame(width: 42, height: 34)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in
                                        if !isEmojiBackspacePressed {
                                            isEmojiBackspacePressed = true
                                            UIDevice.current.playInputClick()
                                            coordinator.fireKeyHaptic()
                                            coordinator.proxyDeleteBackward?()
                                            emojiDeleteTimer?.invalidate()
                                            emojiDeleteTimer = Timer.scheduledTimer(withTimeInterval: 0.10, repeats: true) { _ in
                                                DispatchQueue.main.async {
                                                    if isEmojiBackspacePressed {
                                                        UIDevice.current.playInputClick()
                                                        coordinator.fireKeyHaptic()
                                                        coordinator.proxyDeleteBackward?()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .onEnded { _ in
                                        isEmojiBackspacePressed = false
                                        emojiDeleteTimer?.invalidate()
                                        emojiDeleteTimer = nil
                                    }
                            )
                    }
                    .frame(height: 36)
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    /// iOS Emoji Search View:
    /// 1. Top `48 pt` crisp horizontal Emoji result strip (`KaonaCrispHorizontalStrip` — zero blur, zero swipe-tap bug)
    /// 2. `44 pt` Apple Search Input Bar (`🔍` + query with blue iOS insertion bar + `⊗` clear + `😊` return-to-grid button)
    /// 3. `AppleUIKitKeyboardRepresentable` (`totalHeight - 92` = `227 pt` on Pro Max) rendering the 100% original 4-row Apple keyboard!
    private func appleEmojiSearchFullKeyboardView(totalHeight: CGFloat, searchBarFill: Color) -> some View {
        let results = filteredSearchEmojis
        let canvasHeight = max(210.0, totalHeight - 92.0)

        return VStack(spacing: 0) {
            // 1. Top Emoji Result Strip (`48 pt`)
            ZStack(alignment: .leading) {
                if results.isEmpty {
                    Text(coordinator.uiLanguage == .fr ? "Aucun résultat" : "No Results")
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundColor(keyTextColor.opacity(0.46))
                        .padding(.horizontal, 14)
                } else {
                    KaonaCrispHorizontalStrip(height: 46, resetSignature: coordinator.emojiSearchQuery) {
                        HStack(spacing: 8) {
                            ForEach(Array(results.enumerated()), id: \.offset) { _, em in
                                Button(action: {
                                    guard !KaonaStripDragGuard.isSuppressingTap else { return }
                                    UIDevice.current.playInputClick()
                                    coordinator.fireKeyHaptic()
                                    coordinator.proxyInsertText?(em)
                                    coordinator.typingEngine.appendInserted(em)
                                    recordFrequentEmoji(em)
                                }) {
                                    Text(em)
                                        .font(.system(size: 32.5))
                                        .frame(width: 40, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)

            // 2. Apple Search Input Bar (`44 pt`)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundColor(keyTextColor.opacity(0.55))

                    HStack(spacing: 1.5) {
                        if coordinator.emojiSearchQuery.isEmpty {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color(red: 0.04, green: 0.52, blue: 1.0))
                                .frame(width: 2, height: 19)
                            Text(KaonaL10n.emojiSearchPlaceholder(coordinator.uiLanguage))
                                .font(.system(size: 16, weight: .regular))
                                .foregroundColor(keyTextColor.opacity(0.46))
                                .lineLimit(1)
                        } else {
                            Text(coordinator.emojiSearchQuery)
                                .font(.system(size: 16.5, weight: .regular))
                                .foregroundColor(keyTextColor)
                                .lineLimit(1)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color(red: 0.04, green: 0.52, blue: 1.0))
                                .frame(width: 2, height: 19)
                        }
                    }

                    Spacer(minLength: 4)

                    if !coordinator.emojiSearchQuery.isEmpty {
                        Button(action: {
                            UIDevice.current.playInputClick()
                            coordinator.emojiSearchQuery = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundColor(keyTextColor.opacity(0.48))
                                .frame(width: 28, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 11)
                .padding(.trailing, 6)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(searchBarFill)
                )

                // Right-side return-to-Emoji-grid button (matches Apple's native Emoji button beside Search field)
                Button(action: {
                    UIDevice.current.playInputClick()
                    coordinator.fireKeyHaptic()
                    coordinator.isSearchingEmoji = false
                    coordinator.emojiSearchCanvasPage = .letters
                }) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(keyTextColor.opacity(0.85))
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                                .fill(searchBarFill)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)

            // 3. 100% Original 4-Row Apple Keyboard Canvas (`AZERTY` / `QWERTY` / `QWERTZ`, Shift, Backspace, 123, Space, Terminé)
            AppleUIKitKeyboardRepresentable(
                coordinator: coordinator,
                page: coordinator.emojiSearchCanvasPage,
                isDark: isDark,
                showGlobeKey: coordinator.needsInputModeSwitchKey,
                uiLanguage: coordinator.uiLanguage,
                physicalLayout: coordinator.physicalLayout
            )
            .frame(height: canvasHeight)
            .zIndex(55)
        }
        .frame(height: totalHeight)
    }

    private func recordFrequentEmoji(_ emoji: String) {
        var updated = frequentEmojis.filter { $0 != emoji }
        updated.insert(emoji, at: 0)
        for em in Self.defaultFrequent30 where !updated.contains(em) {
            if updated.count >= 30 { break }
            updated.append(em)
        }
        updated = Array(updated.prefix(30))
        frequentEmojis = updated
        KaonaSharedConfig.sharedDefaults.set(updated, forKey: "kaona_frequent_emojis")
    }
}

private extension KeyboardSessionCoordinator {
    var sizeBarHeightFallback: CGFloat {
        showPredictionsBar ? 44.0 : 38.0
    }
}

// MARK: - Zero-Blur Pure SwiftUI Horizontal Chip Scroller & UIKit Scroll-Pocket Killer (iOS 26/27 Liquid Glass Fix)

@MainActor
fileprivate enum KaonaStripDragGuard {
    static var suppressUntil: TimeInterval = 0
    static var isSuppressingTap: Bool {
        ProcessInfo.processInfo.systemUptime < suppressUntil
    }
    static func markDragging(cooldown: TimeInterval = 0.22) {
        suppressUntil = ProcessInfo.processInfo.systemUptime + cooldown
    }
}

private struct KaonaStripContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Pure SwiftUI horizontal scroller with ZERO `UIScrollView` (`HostingScrollView`) in the UIKit hierarchy.
/// Guarantees 100% razor-sharp text & vector icons in `UIInputView` on iOS 26/27, never triggers child `Button` taps
/// when swiping horizontally (`highPriorityGesture` + `allowsHitTesting(!isDragging)` + `KaonaStripDragGuard`),
/// and strictly clips hit-testing to `viewportWidth` (`.contentShape(.interaction, Rectangle())`) so offscreen pills never block adjacent buttons!
private struct KaonaCrispHorizontalStrip<Content: View>: View {
    let height: CGFloat
    var resetSignature: String = ""
    @ViewBuilder let content: () -> Content

    @State private var committedOffset: CGFloat = 0
    @State private var dragDelta: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var isDragging: Bool = false

    var body: some View {
        GeometryReader { geo in
            let viewportWidth = max(1, geo.size.width)
            let minOffset = min(0, viewportWidth - contentWidth)
            let rawOffset = committedOffset + dragDelta
            let clampedLiveOffset: CGFloat = {
                if rawOffset > 0 {
                    return rawOffset * 0.24
                } else if rawOffset < minOffset {
                    return minOffset + (rawOffset - minOffset) * 0.24
                }
                return rawOffset
            }()

            content()
                .fixedSize(horizontal: true, vertical: false)
                .allowsHitTesting(!isDragging)
                .background(
                    GeometryReader { innerGeo in
                        Color.clear.preference(key: KaonaStripContentWidthKey.self, value: innerGeo.size.width)
                    }
                )
                .onPreferenceChange(KaonaStripContentWidthKey.self) { measured in
                    contentWidth = measured
                    let newMin = min(0, viewportWidth - measured)
                    if committedOffset < newMin {
                        committedOffset = newMin
                    }
                }
                .frame(height: height, alignment: .leading)
                .offset(x: clampedLiveOffset)
                .frame(width: viewportWidth, height: height, alignment: .leading)
                .clipped()
                .contentShape(.interaction, Rectangle())
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .local)
                        .onChanged { val in
                            if abs(val.translation.width) >= 4.5 {
                                if !isDragging {
                                    isDragging = true
                                }
                                KaonaStripDragGuard.markDragging(cooldown: 0.26)
                            }
                            dragDelta = val.translation.width
                        }
                        .onEnded { val in
                            KaonaStripDragGuard.markDragging(cooldown: 0.20)
                            let projected = committedOffset + val.translation.width + (val.predictedEndTranslation.width - val.translation.width) * 0.42
                            let target = min(0, max(minOffset, projected))
                            dragDelta = 0
                            withAnimation(.interpolatingSpring(stiffness: 260, damping: 30)) {
                                committedOffset = target
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                isDragging = false
                            }
                        }
                )
                .onChange(of: resetSignature) { _, _ in
                    committedOffset = 0
                    dragDelta = 0
                    isDragging = false
                }
        }
        .frame(height: height)
    }
}

/// Walks up the UIKit responder/superview chain from inside any vertical `ScrollView` the instant it mounts
/// into a window and disables iOS 26/27 `UIScrollEdgeEffect` pockets (`topEdgeEffect`, `bottomEdgeEffect`, etc.).
private struct KaonaScrollPocketKiller: UIViewRepresentable {
    func makeUIView(context: Context) -> PocketKillerProbeView {
        let v = PocketKillerProbeView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: PocketKillerProbeView, context: Context) {
        uiView.killAncestorScrollBlurs()
    }

    final class PocketKillerProbeView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            killAncestorScrollBlurs()
            DispatchQueue.main.async { [weak self] in
                self?.killAncestorScrollBlurs()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            killAncestorScrollBlurs()
        }

        func killAncestorScrollBlurs() {
            guard #available(iOS 26.0, *) else { return }
            var node: UIView? = superview
            var hops = 0
            while let cur = node, hops < 14 {
                if let sv = cur as? UIScrollView {
                    sv.topEdgeEffect.isHidden = true
                    sv.bottomEdgeEffect.isHidden = true
                    sv.leftEdgeEffect.isHidden = true
                    sv.rightEdgeEffect.isHidden = true
                    for sub in sv.subviews {
                        let cls = String(describing: type(of: sub))
                        if cls.contains("ScrollPocket") || cls.contains("EdgeEffect") {
                            sub.isHidden = true
                        }
                    }
                }
                node = cur.superview
                hops += 1
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func kaonaNoScrollEdgeBlur() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Raw value of the host field's `textContentType`. The protocol declares it as an optional
/// requirement of type `UITextContentType!`; binding it then widening to `UITextContentType?`
/// compiles whether Swift exposes it as a single or a double optional.
fileprivate func kaonaContentTypeRaw(of proxy: UITextDocumentProxy) -> String? {
    guard let ct = proxy.textContentType else { return nil }
    let type: UITextContentType? = ct
    return type?.rawValue
}
