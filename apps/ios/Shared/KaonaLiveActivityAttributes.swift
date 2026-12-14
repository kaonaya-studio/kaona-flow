import Foundation
import AppIntents
import Vision
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

#if canImport(ActivityKit)
@available(iOS 16.2, *)
public struct KaonaDictationActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// `"standby"`, `"listening"`, `"cleanup"`, `"continuity"`, `"injected"`
        public var phase: String
        public var liveSnippet: String
        public var engineBadge: String
        public var audioLevel: Double
        public var isVoiceNoteMode: Bool
        public var dictationCount: Int
        public var phaseStartedAt: Date

        public init(
            phase: String = "standby",
            liveSnippet: String = "",
            engineBadge: String = "A18 Pro",
            audioLevel: Double = 0.08,
            isVoiceNoteMode: Bool = false,
            dictationCount: Int = 0,
            phaseStartedAt: Date = Date()
        ) {
            self.phase = phase
            self.liveSnippet = liveSnippet
            self.engineBadge = engineBadge
            self.audioLevel = audioLevel
            self.isVoiceNoteMode = isVoiceNoteMode
            self.dictationCount = dictationCount
            self.phaseStartedAt = phaseStartedAt
        }
    }

    public var sessionStartedAt: Date

    public init(sessionStartedAt: Date = Date()) {
        self.sessionStartedAt = sessionStartedAt
    }
}
#endif

// MARK: - Interactive Live Activity, Dynamic Island, Keyboard & Control Center Intents
@available(iOS 18.0, *)
public struct KaonaBackgroundAudioDictationIntent: AudioRecordingIntent {
    public static var title: LocalizedStringResource = "Background Dictation (Kaona Flow)"
    public static var description = IntentDescription("Wakes Kaona Flow directly in the background on iOS 18+ and starts live dictation + Dynamic Island without switching apps.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { [.main] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if KAONA_MAIN_APP
        await MainActor.run {
            KaonaSharedConfig.setSharedKeychainString("main_app_ran_intent", forKey: "kaona_diag_last_intent_proc")
            let daemon = FlowAudioDaemon.shared
            daemon.startBackgroundFlowSession()
            if daemon.state == "listening" {
                daemon.stopAndTranscribe()
            } else if daemon.state != "processing" {
                daemon.captureNextDictationAsNote = false
                _ = daemon.startRecording(armSilenceWatchdog: true)
            }
            daemon.syncLiveActivityState(force: true)
        }
        #else
        KaonaSharedConfig.setSharedKeychainString("extension_ran_intent", forKey: "kaona_diag_last_intent_proc")
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStartRecord)
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaLiveToggleDictationIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Start or Finish Dictation"
    public static var description = IntentDescription("Toggles Kaona Flow voice dictation directly from Dynamic Island, Lock Screen, or Control Center.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { [.main] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if KAONA_MAIN_APP
        await MainActor.run {
            FlowAudioDaemon.shared.toggleRecording()
        }
        #else
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinToggleRecord)
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaLiveStopDictationIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Finish & Transcribe"
    public static var description = IntentDescription("Stops recording and runs instant Kaona AI transcription.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { [.main] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if KAONA_MAIN_APP
        await MainActor.run {
            if FlowAudioDaemon.shared.state == "listening" {
                FlowAudioDaemon.shared.stopAndTranscribe()
            }
        }
        #else
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStopRecord)
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaLiveVoiceNoteIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Quick Voice Note"
    public static var description = IntentDescription("Starts or finishes a synced Kaona Voice Note.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { [.main] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if KAONA_MAIN_APP
        await MainActor.run {
            FlowAudioDaemon.shared.toggleRecording(asVoiceNote: true)
        }
        #else
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinVoiceNoteStart)
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaLiveSleepStandbyIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Put Mic Standby to Sleep"
    public static var description = IntentDescription("Ends Kaona microphone standby and dismisses the Dynamic Island session.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { [.main] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if KAONA_MAIN_APP
        await MainActor.run {
            if FlowAudioDaemon.shared.state == "listening" {
                FlowAudioDaemon.shared.cancelRecording()
            }
            FlowAudioDaemon.shared.cutMicrophoneStandby()
        }
        #else
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStandbySleep)
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaOpenAndDictateControlIntent: AppIntent {
    public static var title: LocalizedStringResource = "Kaona Dictate"
    public static var description = IntentDescription("Arms Kaona Flow and immediately starts voice dictation from Control Center or Lock Screen.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        KaonaSharedConfig.setSharedKeychainString("dictate", forKey: "kaona_pending_launch_action")
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinStartRecord)
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaOpenAndVoiceNoteControlIntent: AppIntent {
    public static var title: LocalizedStringResource = "Kaona Voice Note"
    public static var description = IntentDescription("Opens Kaona Flow and immediately records a synced Voice Note.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        KaonaSharedConfig.setSharedKeychainString("voicenote", forKey: "kaona_pending_launch_action")
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinVoiceNoteStart)
        return .result()
    }
}

#if !KAONA_APP_STORE
// Personal build only: the App Store build must not show a Pokémon GO action in Shortcuts (5.2.1).
@available(iOS 17.0, *)
public struct KaonaSetPokemonGoModeIntent: AppIntent {
    public static var title: LocalizedStringResource = "Pokémon GO Keyboard Mode (PogoSphere)"
    public static var description = IntentDescription("Toggles Pokémon GO PogoSphere search suggestions in Kaona Flow Keyboard (ideal with an iOS Shortcuts automation when Pokémon GO opens and closes).")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Active", default: true)
    public var active: Bool

    public init() {
        self.active = true
    }

    public init(active: Bool) {
        self.active = active
    }

    public func perform() async throws -> some IntentResult {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else {
            return .result()
        }
        KaonaSharedConfig.isPokemonGoHostActive = active
        return .result()
    }
}
#endif

@available(iOS 17.0, *)
public struct KaonaCaptureConversationContextIntent: AppIntent {
    public static var title: LocalizedStringResource = "Capture Conversation for Smart Reply (Kaona)"
    public static var description = IntentDescription("Extracts visible chat messages from a screenshot (via on-device OCR) or passed text so Kaona Flow Keyboard can generate ultra-relevant contextual replies to the conversation above.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Screenshot Image")
    public var screenshot: IntentFile?

    @Parameter(title: "Conversation Text")
    public var conversationText: String?

    public init() {}

    public func perform() async throws -> some IntentResult {
        if let direct = conversationText?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
            KaonaSharedConfig.saveScreenConversationContext(direct)
            return .result()
        }

        if let file = screenshot,
           let uiImg = UIImage(data: file.data),
           let cgImg = uiImg.cgImage {
            let extracted = KaonaSharedConfig.extractConversationFromCGImage(cgImg)
            if !extracted.isEmpty {
                KaonaSharedConfig.saveScreenConversationContext(extracted)
            }
        }
        return .result()
    }
}

@available(iOS 17.0, *)
public struct KaonaTimeMachineCaptureIntent: AppIntent {
    public static var title: LocalizedStringResource = "Catch Last 30 Seconds (Kaona Time-Machine)"
    public static var description = IntentDescription("Retroactively captures and transcribes the last 30–60 seconds of speech from the RAM ring buffer into your Voice Notes, Clipboard, and Kaona Keyboard.")
    public static var openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { [.main] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if KAONA_MAIN_APP
        _ = await FlowAudioDaemon.shared.captureTimeMachineRetroactive(injectToKeyboard: true)
        #else
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTimeMachineCapture)
        #endif
        return .result()
    }
}
