import CryptoKit
import Foundation
import Security
#if KAONA_MAIN_APP
import AVFoundation
#endif
#if canImport(WidgetKit) && !os(watchOS)
import WidgetKit
#endif
#if canImport(Vision) && canImport(UIKit) && !os(watchOS)
import UIKit
import Vision
#endif

public struct KaonaHostAppTarget: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let urlScheme: String
    public let sfSymbol: String
    public let aliases: [String]

    public init(id: String, displayName: String, urlScheme: String, sfSymbol: String, aliases: [String] = []) {
        self.id = id
        self.displayName = displayName
        self.urlScheme = urlScheme
        self.sfSymbol = sfSymbol
        self.aliases = aliases
    }

    public var launchURL: URL? {
        URL(string: "\(urlScheme)://")
    }

    public static let catalog: [KaonaHostAppTarget] = [
        KaonaHostAppTarget(id: "discord", displayName: "Discord", urlScheme: "discord", sfSymbol: "bubble.left.and.bubble.right.fill", aliases: ["com.hammerandchisel.discord"]),
        KaonaHostAppTarget(id: "messages", displayName: "Messages", urlScheme: "sms", sfSymbol: "message.fill", aliases: ["imessage", "sms", "com.apple.mobilesms"]),
        KaonaHostAppTarget(id: "whatsapp", displayName: "WhatsApp", urlScheme: "whatsapp", sfSymbol: "phone.bubble.fill", aliases: ["whats app", "net.whatsapp.whatsapp"]),
        KaonaHostAppTarget(id: "claude", displayName: "Claude", urlScheme: "claude", sfSymbol: "sparkles", aliases: ["com.anthropic.claude"]),
        KaonaHostAppTarget(id: "telegram", displayName: "Telegram", urlScheme: "tg", sfSymbol: "paperplane.fill", aliases: ["tg", "ph.telegra.telegraph"]),
        KaonaHostAppTarget(id: "messenger", displayName: "Messenger", urlScheme: "fb-messenger", sfSymbol: "bolt.horizontal.circle.fill", aliases: ["facebook messenger", "com.facebook.messenger"]),
        KaonaHostAppTarget(id: "mail", displayName: "Mail", urlScheme: "message", sfSymbol: "envelope.fill", aliases: ["apple mail", "com.apple.mobilemail"]),
        KaonaHostAppTarget(id: "gmail", displayName: "Gmail", urlScheme: "googlegmail", sfSymbol: "envelope.badge.fill", aliases: ["google mail", "com.google.gmail"]),
        KaonaHostAppTarget(id: "outlook", displayName: "Outlook", urlScheme: "ms-outlook", sfSymbol: "tray.full.fill", aliases: ["microsoft outlook", "com.microsoft.office.outlook"]),
        KaonaHostAppTarget(id: "slack", displayName: "Slack", urlScheme: "slack", sfSymbol: "number", aliases: ["com.tinyspeck.chatlyio"]),
        KaonaHostAppTarget(id: "notion", displayName: "Notion", urlScheme: "notion", sfSymbol: "doc.text.fill", aliases: ["notion.id"]),
        KaonaHostAppTarget(id: "notes", displayName: "Notes", urlScheme: "mobilenotes", sfSymbol: "note.text", aliases: ["apple notes", "com.apple.mobilenotes"]),
        KaonaHostAppTarget(id: "chatgpt", displayName: "ChatGPT", urlScheme: "chatgpt", sfSymbol: "bubble.left.fill", aliases: ["chat gpt", "openai", "com.openai.chat"]),
        KaonaHostAppTarget(id: "instagram", displayName: "Instagram", urlScheme: "instagram", sfSymbol: "camera.fill", aliases: ["insta", "com.burbn.instagram"]),
        KaonaHostAppTarget(id: "chrome", displayName: "Chrome", urlScheme: "googlechrome", sfSymbol: "globe", aliases: ["google chrome", "com.google.chrome.ios"]),
        KaonaHostAppTarget(id: "firefox", displayName: "Firefox", urlScheme: "firefox", sfSymbol: "globe", aliases: ["org.mozilla.ios.firefox"]),
        KaonaHostAppTarget(id: "brave", displayName: "Brave", urlScheme: "brave", sfSymbol: "shield.lefthalf.filled", aliases: ["com.brave.ios.browser"]),
        KaonaHostAppTarget(id: "signal", displayName: "Signal", urlScheme: "sgnl", sfSymbol: "lock.circle.fill", aliases: ["org.whispersystems.signal"]),
        KaonaHostAppTarget(id: "twitter", displayName: "X (Twitter)", urlScheme: "twitter", sfSymbol: "at", aliases: ["x", "twitter", "com.atebits.tweetie2"]),
        KaonaHostAppTarget(id: "reddit", displayName: "Reddit", urlScheme: "reddit", sfSymbol: "bubble.middle.bottom.fill", aliases: ["com.reddit.reddit"]),
        KaonaHostAppTarget(id: "youtube", displayName: "YouTube", urlScheme: "youtube", sfSymbol: "play.rectangle.fill", aliases: ["com.google.ios.youtube"]),
        KaonaHostAppTarget(id: "twitch", displayName: "Twitch", urlScheme: "twitch", sfSymbol: "video.bubble.fill", aliases: ["tv.twitch"]),
        KaonaHostAppTarget(id: "linkedin", displayName: "LinkedIn", urlScheme: "linkedin", sfSymbol: "briefcase.fill", aliases: ["com.linkedin.linkedin"]),
        KaonaHostAppTarget(id: "tiktok", displayName: "TikTok", urlScheme: "snssdk1233", sfSymbol: "music.note", aliases: ["com.zhiliaoapp.musically"]),
        KaonaHostAppTarget(id: "snapchat", displayName: "Snapchat", urlScheme: "snapchat", sfSymbol: "camera.viewfinder", aliases: ["snap", "com.toyopagroup.picaboo"]),
        KaonaHostAppTarget(id: "pokemongo", displayName: "Pokémon GO", urlScheme: "pokemongo", sfSymbol: "circle.circle.fill", aliases: ["pokemon go", "pokémon go", "com.nianticlabs.pokemongo"])
    ]

    public static func target(for rawInput: String) -> KaonaHostAppTarget? {
        let folded = rawInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
        guard !folded.isEmpty else { return nil }
        if let exact = catalog.first(where: {
            $0.id == folded
                || $0.displayName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased() == folded
                || $0.aliases.contains(where: { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased() == folded })
        }) {
            return exact
        }
        return catalog.first(where: { item in
            let disp = item.displayName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased()
            return folded.contains(item.id) || disp.contains(folded) || item.aliases.contains(where: { folded.contains($0.lowercased()) })
        })
    }
}

public struct KaonaAutoLearnCandidate: Codable, Equatable {
    public let original: String
    public let corrected: String

    public init(original: String, corrected: String) {
        self.original = original
        self.corrected = corrected
    }
}

public struct KaonaDictEntry: Codable, Identifiable, Equatable {
    public var id: String
    public var word: String
    public var replacement: String

    public init(id: String = UUID().uuidString, word: String, replacement: String) {
        self.id = id
        self.word = word
        self.replacement = replacement
    }
}

public struct KaonaSnippetEntry: Codable, Identifiable, Equatable {
    public var id: String
    public var trigger: String
    public var expansion: String

    public init(id: String = UUID().uuidString, trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

public struct KaonaNoteEntry: Codable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var content: String
    public var createdAt: String
    public var updatedAt: String
    public var timestampMs: Int64

    public init(
        id: String = UUID().uuidString,
        title: String,
        content: String,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        timestampMs: Int64? = nil
    ) {
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt ?? nowIso
        self.updatedAt = updatedAt ?? nowIso
        self.timestampMs = timestampMs ?? nowMs
    }
}

public struct KaonaHistoryEntry: Codable, Identifiable, Equatable {
    public var id: String
    public var text: String
    public var rawText: String?
    public var audioFileName: String?
    public var time: String
    public var createdAtISO: String
    public var timestampMs: Int64
    public var ms: Int
    public var engine: String
    public var device: String
    public var syncedToPC: Bool
    public var syncedToCloud: Bool

    public init(
        id: String = UUID().uuidString,
        text: String,
        rawText: String? = nil,
        audioFileName: String? = nil,
        time: String,
        createdAtISO: String? = nil,
        timestampMs: Int64? = nil,
        ms: Int,
        engine: String,
        device: String = "iPhone",
        syncedToPC: Bool = false,
        syncedToCloud: Bool = false
    ) {
        let now = Date()
        let cleanRaw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAudio = audioFileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.text = text
        self.rawText = (cleanRaw?.isEmpty == false) ? cleanRaw : nil
        self.audioFileName = (cleanAudio?.isEmpty == false) ? cleanAudio : nil
        self.time = time
        self.createdAtISO = createdAtISO ?? ISO8601DateFormatter().string(from: now)
        self.timestampMs = timestampMs ?? Int64(now.timeIntervalSince1970 * 1000.0)
        self.ms = ms
        self.engine = engine
        self.device = device
        self.syncedToPC = syncedToPC
        self.syncedToCloud = syncedToCloud
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let now = Date()
        let decodedRaw = (try? c.decodeIfPresent(String.self, forKey: .rawText))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedAudio = (try? c.decodeIfPresent(String.self, forKey: .audioFileName))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
        self.rawText = (decodedRaw?.isEmpty == false) ? decodedRaw : nil
        self.audioFileName = (decodedAudio?.isEmpty == false) ? decodedAudio : nil
        self.time = (try? c.decode(String.self, forKey: .time)) ?? ""
        self.createdAtISO = (try? c.decode(String.self, forKey: .createdAtISO)) ?? ISO8601DateFormatter().string(from: now)
        self.timestampMs = (try? c.decode(Int64.self, forKey: .timestampMs)) ?? Int64(now.timeIntervalSince1970 * 1000.0)
        self.ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
        self.engine = (try? c.decode(String.self, forKey: .engine)) ?? "Kaona Speech"
        self.device = (try? c.decode(String.self, forKey: .device)) ?? "iPhone"
        self.syncedToPC = (try? c.decode(Bool.self, forKey: .syncedToPC)) ?? false
        self.syncedToCloud = (try? c.decode(Bool.self, forKey: .syncedToCloud)) ?? false
    }

    private static func lexicalWordTokens(_ input: String) -> [String] {
        let folded = input.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// True whenever the original verbatim voice transcript (`rawText`) differs in actual words from `text`
    /// (e.g. AI reformulation, snippet expansion, dictionary replacement, or truncation).
    public var hasDistinctRawText: Bool {
        guard let raw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let cleanFinal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.caseInsensitiveCompare(cleanFinal) != .orderedSame else {
            return false
        }
        return Self.lexicalWordTokens(raw) != Self.lexicalWordTokens(cleanFinal)
    }
}

public enum KaonaStyleProfile: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case personal = "personal"
    case workEmail = "work_email"
    case formalVous = "formal_vous"
    case aiPrompt = "ai_prompt"
    case raw = "raw"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .auto: return "sparkles"
        case .personal: return "bubble.left.fill"
        case .workEmail: return "envelope.fill"
        case .formalVous: return "person.text.rectangle.fill"
        case .aiPrompt: return "terminal.fill"
        case .raw: return "waveform"
        }
    }

    public func shortTitle(for lang: KaonaUILanguage) -> String {
        switch self {
        case .auto:
            return "Auto"
        case .personal:
            return lang == .fr ? "Perso" : "Chat"
        case .workEmail:
            return lang == .fr ? "Mail Pro" : "Work Mail"
        case .formalVous:
            return lang == .fr ? "Vouvoiement" : "Formal"
        case .aiPrompt:
            return lang == .fr ? "Prompt IA" : "AI Prompt"
        case .raw:
            return lang == .fr ? "Brut" : "Verbatim"
        }
    }

    public func subtitle(for lang: KaonaUILanguage) -> String {
        switch self {
        case .auto:
            return lang == .fr ? "S’adapte au champ (Mail, Chat, Prompt)" : "Adapts automatically to Mail, Chat or Prompt"
        case .personal:
            return lang == .fr ? "Naturel, fluide, tutoiement conservé" : "Natural, conversational messaging tone"
        case .workEmail:
            return lang == .fr ? "Structuré en paragraphes pro clairs" : "Structured, polished professional email"
        case .formalVous:
            return lang == .fr ? "Poli, soigné, vouvoiement systématique" : "Polite, courteous formal register"
        case .aiPrompt:
            return lang == .fr ? "Concis, technique, prêt pour Claude/GPT" : "Crisp, structured technical AI prompt"
        case .raw:
            return lang == .fr ? "Mot à mot exact sans reformulation IA" : "Exact spoken words without AI rewrite"
        }
    }

    public var llmInstruction: String? {
        switch self {
        case .auto, .personal, .raw:
            return nil
        case .workEmail:
            return "Format and lightly polish the dictated text as a clear, natural, professional email or work message (keep the exact same language, facts, names, and intent; split into clean short paragraphs if needed; never invent a subject line or fake signature unless spoken)."
        case .formalVous:
            return "Rewrite the dictated text into a polite, courteous, well-written register using 'vous' (vouvoiement) if in French (or polite formal register in the spoken language), preserving 100% of the meaning, names, and facts without adding filler."
        case .aiPrompt:
            return "Clean and structure the dictated text as a crisp, unambiguous technical instruction / AI coding prompt (preserve every technical term, identifier, file name, and requirement accurately; use bullet points only when listing multiple distinct requirements)."
        }
    }
}

public struct KaonaSyncedStyleProfile: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var description: String
    public var appPatterns: String
    public var tonePrompt: String
    public var autoFormatLists: Bool
    public var preserveTechnicalTerms: Bool
    public var language: String
    public var isBuiltin: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        description: String = "",
        appPatterns: String = "",
        tonePrompt: String = "",
        autoFormatLists: Bool = true,
        preserveTechnicalTerms: Bool = true,
        language: String = "",
        isBuiltin: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.appPatterns = appPatterns
        self.tonePrompt = tonePrompt
        self.autoFormatLists = autoFormatLists
        self.preserveTechnicalTerms = preserveTechnicalTerms
        self.language = language
        self.isBuiltin = isBuiltin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.name = (try? c.decode(String.self, forKey: .name)) ?? "Style"
        self.description = (try? c.decode(String.self, forKey: .description)) ?? ""
        self.appPatterns = (try? c.decode(String.self, forKey: .appPatterns)) ?? ""
        self.tonePrompt = (try? c.decode(String.self, forKey: .tonePrompt)) ?? ""
        self.autoFormatLists = (try? c.decode(Bool.self, forKey: .autoFormatLists)) ?? true
        self.preserveTechnicalTerms = (try? c.decode(Bool.self, forKey: .preserveTechnicalTerms)) ?? true
        self.language = (try? c.decode(String.self, forKey: .language)) ?? ""
        self.isBuiltin = (try? c.decode(Bool.self, forKey: .isBuiltin)) ?? false
    }

    public var normalizedLanguageCode: String? {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "auto", trimmed != "default" else { return nil }
        return trimmed
    }
}

public struct KaonaPendingVoiceEditRequest: Codable, Equatable {
    public let id: String
    public let targetText: String
    public let conversationContext: String
    public let timestamp: TimeInterval

    public init(
        id: String = UUID().uuidString,
        targetText: String,
        conversationContext: String = "",
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.targetText = targetText
        self.conversationContext = conversationContext
        self.timestamp = timestamp
    }
}

public struct KaonaKeyboardSettings: Codable, Equatable {
    public var hapticFeedbackEnabled: Bool
    public var hapticStrength: String
    public var autoCorrectEnabled: Bool
    public var autoCapitalizeEnabled: Bool
    public var doubleSpacePeriodEnabled: Bool
    public var showPredictionsBar: Bool
    public var spaceTrackpadEnabled: Bool
    public var swipeToTypeEnabled: Bool
    public var smartReplyBarEnabled: Bool
    public var bilingualKeyboardEnabled: Bool
    public var noiseGateEnabled: Bool
    public var inputNoiseGateDb: Double
    public var whisperBoostEnabled: Bool
    public var heyKaonaEnabled: Bool
    public var heyKaonaHandsFreeStandby: Bool
    public var continuityMicEnabled: Bool
    public var continuityHandsFreeVAD: Bool
    public var preferredLocalModelId: String
    public var standbyTimeoutMinutes: Int
    public var backgroundMicKeepWarmEnabled: Bool
    public var showStandbyInDynamicIsland: Bool
    public var autoReturnShortcutEnabled: Bool
    public var autoReturnShortcutName: String
    public var useBluetoothMicHFP: Bool
    public var textReplacementsEnabled: Bool
    public var pokemonGoModeEnabled: Bool
    public var alwaysShowPogoButtonInKeyboard: Bool
    public var defaultStyleProfile: KaonaStyleProfile
    public var selectedCustomStyleId: String
    public var liveFieldStreamingDictation: Bool
    public var ecoMobileDataAutoFlushEnabled: Bool
    public var timeMachineWindowSeconds: Int
    public var timeMachineWalkDurationMinutes: Int
    public var keyboardThemeMode: String
    public var preferredReturnAppId: String
    public var contextualGrammarEnabled: Bool
    public var smartClipboardEnabled: Bool

    public init(
        hapticFeedbackEnabled: Bool = true,
        hapticStrength: String = "light",
        autoCorrectEnabled: Bool = true,
        autoCapitalizeEnabled: Bool = true,
        doubleSpacePeriodEnabled: Bool = true,
        showPredictionsBar: Bool = true,
        spaceTrackpadEnabled: Bool = true,
        swipeToTypeEnabled: Bool = false,
        smartReplyBarEnabled: Bool = true,
        bilingualKeyboardEnabled: Bool = true,
        noiseGateEnabled: Bool = true,
        inputNoiseGateDb: Double = -45.0,
        whisperBoostEnabled: Bool = false,
        heyKaonaEnabled: Bool = true,
        heyKaonaHandsFreeStandby: Bool = false,
        continuityMicEnabled: Bool = false,
        continuityHandsFreeVAD: Bool = false,
        preferredLocalModelId: String = "apple_ane",
        standbyTimeoutMinutes: Int = 15,
        backgroundMicKeepWarmEnabled: Bool = true,
        showStandbyInDynamicIsland: Bool = false,
        autoReturnShortcutEnabled: Bool = false,
        autoReturnShortcutName: String = "Kaona Return",
        useBluetoothMicHFP: Bool = false,
        textReplacementsEnabled: Bool = true,
        pokemonGoModeEnabled: Bool = true,
        alwaysShowPogoButtonInKeyboard: Bool = true,
        defaultStyleProfile: KaonaStyleProfile = .auto,
        selectedCustomStyleId: String = "",
        liveFieldStreamingDictation: Bool = true,
        ecoMobileDataAutoFlushEnabled: Bool = true,
        timeMachineWindowSeconds: Int = 30,
        timeMachineWalkDurationMinutes: Int = 30,
        keyboardThemeMode: String = "auto",
        preferredReturnAppId: String = "",
        contextualGrammarEnabled: Bool = true,
        smartClipboardEnabled: Bool = true
    ) {
        self.hapticFeedbackEnabled = hapticFeedbackEnabled
        self.hapticStrength = hapticStrength
        self.autoCorrectEnabled = autoCorrectEnabled
        self.autoCapitalizeEnabled = autoCapitalizeEnabled
        self.doubleSpacePeriodEnabled = doubleSpacePeriodEnabled
        self.showPredictionsBar = showPredictionsBar
        self.spaceTrackpadEnabled = spaceTrackpadEnabled
        self.swipeToTypeEnabled = swipeToTypeEnabled
        self.smartReplyBarEnabled = smartReplyBarEnabled
        self.bilingualKeyboardEnabled = bilingualKeyboardEnabled
        self.noiseGateEnabled = noiseGateEnabled
        self.inputNoiseGateDb = inputNoiseGateDb
        self.whisperBoostEnabled = whisperBoostEnabled
        self.heyKaonaEnabled = heyKaonaEnabled
        self.heyKaonaHandsFreeStandby = heyKaonaHandsFreeStandby
        self.continuityMicEnabled = continuityMicEnabled
        self.continuityHandsFreeVAD = continuityHandsFreeVAD
        self.preferredLocalModelId = preferredLocalModelId
        self.standbyTimeoutMinutes = standbyTimeoutMinutes
        self.backgroundMicKeepWarmEnabled = backgroundMicKeepWarmEnabled
        self.showStandbyInDynamicIsland = showStandbyInDynamicIsland
        self.autoReturnShortcutEnabled = autoReturnShortcutEnabled
        self.autoReturnShortcutName = autoReturnShortcutName
        self.useBluetoothMicHFP = useBluetoothMicHFP
        self.textReplacementsEnabled = textReplacementsEnabled
        self.pokemonGoModeEnabled = pokemonGoModeEnabled
        self.alwaysShowPogoButtonInKeyboard = alwaysShowPogoButtonInKeyboard
        self.defaultStyleProfile = defaultStyleProfile
        self.selectedCustomStyleId = selectedCustomStyleId
        self.liveFieldStreamingDictation = liveFieldStreamingDictation
        self.ecoMobileDataAutoFlushEnabled = ecoMobileDataAutoFlushEnabled
        self.timeMachineWindowSeconds = timeMachineWindowSeconds
        self.timeMachineWalkDurationMinutes = timeMachineWalkDurationMinutes
        self.keyboardThemeMode = keyboardThemeMode
        self.preferredReturnAppId = preferredReturnAppId
        self.contextualGrammarEnabled = contextualGrammarEnabled
        self.smartClipboardEnabled = smartClipboardEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hapticFeedbackEnabled = (try? c.decode(Bool.self, forKey: .hapticFeedbackEnabled)) ?? true
        self.hapticStrength = (try? c.decode(String.self, forKey: .hapticStrength)) ?? "light"
        self.autoCorrectEnabled = (try? c.decode(Bool.self, forKey: .autoCorrectEnabled)) ?? true
        self.autoCapitalizeEnabled = (try? c.decode(Bool.self, forKey: .autoCapitalizeEnabled)) ?? true
        self.doubleSpacePeriodEnabled = (try? c.decode(Bool.self, forKey: .doubleSpacePeriodEnabled)) ?? true
        self.showPredictionsBar = (try? c.decode(Bool.self, forKey: .showPredictionsBar)) ?? true
        self.spaceTrackpadEnabled = (try? c.decode(Bool.self, forKey: .spaceTrackpadEnabled)) ?? true
        self.swipeToTypeEnabled = (try? c.decode(Bool.self, forKey: .swipeToTypeEnabled)) ?? false
        self.smartReplyBarEnabled = (try? c.decode(Bool.self, forKey: .smartReplyBarEnabled)) ?? true
        self.bilingualKeyboardEnabled = (try? c.decode(Bool.self, forKey: .bilingualKeyboardEnabled)) ?? true
        self.noiseGateEnabled = (try? c.decode(Bool.self, forKey: .noiseGateEnabled)) ?? true
        self.inputNoiseGateDb = (try? c.decode(Double.self, forKey: .inputNoiseGateDb)) ?? -45.0
        self.whisperBoostEnabled = (try? c.decode(Bool.self, forKey: .whisperBoostEnabled)) ?? false
        self.heyKaonaEnabled = (try? c.decode(Bool.self, forKey: .heyKaonaEnabled)) ?? true
        self.heyKaonaHandsFreeStandby = (try? c.decode(Bool.self, forKey: .heyKaonaHandsFreeStandby)) ?? false
        self.continuityMicEnabled = (try? c.decode(Bool.self, forKey: .continuityMicEnabled)) ?? false
        self.continuityHandsFreeVAD = (try? c.decode(Bool.self, forKey: .continuityHandsFreeVAD)) ?? false
        self.preferredLocalModelId = (try? c.decode(String.self, forKey: .preferredLocalModelId)) ?? "apple_ane"
        self.standbyTimeoutMinutes = (try? c.decode(Int.self, forKey: .standbyTimeoutMinutes)) ?? 15
        self.backgroundMicKeepWarmEnabled = (try? c.decode(Bool.self, forKey: .backgroundMicKeepWarmEnabled)) ?? true
        self.showStandbyInDynamicIsland = (try? c.decode(Bool.self, forKey: .showStandbyInDynamicIsland)) ?? false
        self.autoReturnShortcutEnabled = (try? c.decode(Bool.self, forKey: .autoReturnShortcutEnabled)) ?? false
        self.autoReturnShortcutName = (try? c.decode(String.self, forKey: .autoReturnShortcutName)) ?? "Kaona Return"
        self.useBluetoothMicHFP = (try? c.decode(Bool.self, forKey: .useBluetoothMicHFP)) ?? false
        self.textReplacementsEnabled = (try? c.decode(Bool.self, forKey: .textReplacementsEnabled)) ?? true
        self.pokemonGoModeEnabled = (try? c.decode(Bool.self, forKey: .pokemonGoModeEnabled)) ?? true
        self.alwaysShowPogoButtonInKeyboard = (try? c.decode(Bool.self, forKey: .alwaysShowPogoButtonInKeyboard)) ?? true
        self.defaultStyleProfile = (try? c.decode(KaonaStyleProfile.self, forKey: .defaultStyleProfile)) ?? .auto
        self.selectedCustomStyleId = (try? c.decode(String.self, forKey: .selectedCustomStyleId)) ?? ""
        self.liveFieldStreamingDictation = (try? c.decode(Bool.self, forKey: .liveFieldStreamingDictation)) ?? true
        self.ecoMobileDataAutoFlushEnabled = (try? c.decode(Bool.self, forKey: .ecoMobileDataAutoFlushEnabled)) ?? true
        self.timeMachineWindowSeconds = (try? c.decode(Int.self, forKey: .timeMachineWindowSeconds)) ?? 30
        self.timeMachineWalkDurationMinutes = (try? c.decode(Int.self, forKey: .timeMachineWalkDurationMinutes)) ?? 30
        self.keyboardThemeMode = (try? c.decode(String.self, forKey: .keyboardThemeMode)) ?? "auto"
        self.preferredReturnAppId = (try? c.decode(String.self, forKey: .preferredReturnAppId)) ?? ""
        self.contextualGrammarEnabled = (try? c.decode(Bool.self, forKey: .contextualGrammarEnabled)) ?? true
        self.smartClipboardEnabled = (try? c.decode(Bool.self, forKey: .smartClipboardEnabled)) ?? true
    }
}

public struct KaonaPendingRtxUpgradeItem: Codable, Equatable, Identifiable {
    public var id: String
    public var noteId: String
    public var audioFileName: String
    public var createdAt: TimeInterval
    public var language: String

    public init(
        id: String = UUID().uuidString,
        noteId: String,
        audioFileName: String,
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        language: String = "fr+en"
    ) {
        self.id = id
        self.noteId = noteId
        self.audioFileName = audioFileName
        self.createdAt = createdAt
        self.language = language
    }
}

public struct KaonaPendingInjection: Codable, Equatable {
    public let id: String
    public let text: String
    public let timestamp: TimeInterval
    public let isReplaceField: Bool
    public let badgeLabel: String?

    public init(
        id: String = UUID().uuidString,
        text: String,
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        isReplaceField: Bool = false,
        badgeLabel: String? = nil
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.isReplaceField = isReplaceField
        self.badgeLabel = badgeLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
        self.timestamp = (try? c.decode(TimeInterval.self, forKey: .timestamp)) ?? Date().timeIntervalSince1970
        self.isReplaceField = (try? c.decode(Bool.self, forKey: .isReplaceField)) ?? false
        self.badgeLabel = try? c.decodeIfPresent(String.self, forKey: .badgeLabel)
    }
}

public enum KaonaBugCategory: String, CaseIterable, Identifiable {
    case bug = "bug"
    case crash = "crash"
    case ui = "ui"
    case performance = "performance"
    case other = "other"

    public var id: String { rawValue }
}

// MARK: - Addresses of the online services
//
// Read from the target's Info.plist (KaonaApiHost, KaonaRelayHost), filled at build time from
// Config/Kaona.xcconfig and the git-ignored Config/Kaona.local.xcconfig. The repository holds none.
// A missing or invalid host is "": the feature that needs it is off, nothing is sent, nothing pairs.
public enum KaonaServices {
    /// Kaona ID account server (`https://host`), or "".
    public static let apiBase = origin(host: Bundle.main.object(forInfoDictionaryKey: "KaonaApiHost") as? String)
    /// Share relay and bug-report relay (`https://host`), or "".
    public static let relayBase = origin(host: Bundle.main.object(forInfoDictionaryKey: "KaonaRelayHost") as? String)
    /// Host of `relayBase`, or "".
    public static var relayHost: String { relayBase.isEmpty ? "" : String(relayBase.dropFirst("https://".count)) }

    /// `https://host` for a plain host name (letters, digits, dots, hyphens, at least one dot), else "".
    public static func origin(host raw: String?) -> String {
        let host = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard host.range(of: #"^[a-z0-9.-]+\.[a-z0-9-]+$"#, options: .regularExpression) != nil else { return "" }
        return "https://" + host
    }
}

public enum KaonaBugReportClient {
    /// The relay's bug-report endpoint, or nil when the build has no relay.
    public static var relayEndpoint: URL? {
        KaonaServices.relayBase.isEmpty ? nil : URL(string: KaonaServices.relayBase + "/api/kaona-os/bug-report")
    }

    public static func submit(
        category: KaonaBugCategory,
        message: String,
        contact: String,
        locale: String,
        version: String = "3.10.1",
        diagnostics: [String: String] = [:]
    ) async throws {
        let trimmedMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedMsg.count >= 8 else {
            throw NSError(domain: "KaonaBugReport", code: 400, userInfo: [NSLocalizedDescriptionKey: "Message too short (min 8 chars)."])
        }
        guard let endpoint = relayEndpoint else {
            throw NSError(domain: "KaonaBugReport", code: 503, userInfo: [NSLocalizedDescriptionKey: "Bug reports are not configured in this build."])
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "app": "kaona-flow",
            "version": version,
            "platform": "ios",
            "locale": locale,
            "category": category.rawValue,
            "message": String(trimmedMsg.prefix(2000)),
            "contact": String(contact.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)),
            "diagnostics": diagnostics
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, resp) = try await KaonaNetworkGate.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "KaonaBugReport", code: 502, userInfo: [NSLocalizedDescriptionKey: "Relay unavailable."])
        }
    }
}

public enum KaonaSharedConfig {
    public static let appGroupId = "group.fr.lucasmoreau.kaonaspeech"
    public static let keychainService = "fr.lucasmoreau.kaonaspeech.shared"
    /// Kaona ID account server of the build, or "" (Kaona ID is then off).
    public static var kaonaApiBaseURL: String { KaonaServices.apiBase }

    public static let darwinToggleRecord    = "fr.lucasmoreau.kaonaspeech.toggleRecording"
    public static let darwinStartRecord     = "fr.lucasmoreau.kaonaspeech.startRecording"
    public static let darwinStopRecord      = "fr.lucasmoreau.kaonaspeech.stopRecording"
    public static let darwinCancelRecord    = "fr.lucasmoreau.kaonaspeech.cancelRecording"
    public static let darwinRetryRecord     = "fr.lucasmoreau.kaonaspeech.retryRecording"
    public static let darwinVoiceNoteStart  = "fr.lucasmoreau.kaonaspeech.startVoiceNote"
    public static let darwinStandbySleep    = "fr.lucasmoreau.kaonaspeech.standbySleep"
    public static let darwinStateChanged    = "fr.lucasmoreau.kaonaspeech.stateChanged"
    public static let darwinTextReady          = "fr.lucasmoreau.kaonaspeech.textReady"
    public static let darwinSettingsChanged    = "fr.lucasmoreau.kaonaspeech.settingsChanged"
    public static let darwinNotesChanged       = "fr.lucasmoreau.kaonaspeech.notesChanged"
    public static let darwinLivePartialUpdated = "fr.lucasmoreau.kaonaspeech.livePartial"
    public static let darwinTimeMachineCapture = "fr.lucasmoreau.kaonaspeech.captureTimeMachine"

    public static let defaultLanURL        = ""
    public static let fallbackTailscaleURL = ""

    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupId) ?? .standard
    }

    public static func reloadWidgetsIfAvailable() {
        #if canImport(WidgetKit) && !os(watchOS)
        if #available(iOS 14.0, *) {
            WidgetCenter.shared.reloadAllTimelines()
        }
        #endif
    }

    // Core vocabulary biased into Apple's Neural Engine (SFSpeechRecognitionRequest.contextualStrings)
    // Only the Kaona app names and generic terms: each user's own words come from
    // their dictionary (speechContextualVocabulary adds them first).
    public static let builtInContextualVocabulary: [String] = [
        "Kaona", "Kaonaya", "Kaona Flow", "Kaona Speech", "Kaona Files", "Kaona Frame", "Kaona Studio", "Kaona Sample", "Kaona Player",
        "Kaona Lens", "Kaona Darkroom", "Kaona Video", "Kaona Capture", "Kaona ID",
        "Dynamic Island", "AZERTY", "QWERTY"
    ]

    public static var speechContextualVocabulary: [String] {
        var list = builtInContextualVocabulary
        for entry in customDictionary {
            let target = entry.replacement.isEmpty ? entry.word : entry.replacement
            if !target.isEmpty && !list.contains(target) {
                list.insert(target, at: 0)
            }
        }
        return Array(list.prefix(90))
    }

    // MARK: - Shared Keychain Bridge (Works across App, Keyboard, Widgets & Share Extension via Team ID P5XGV7D886)
    public static let sharedKeychainAccessGroup = "P5XGV7D886.fr.lucasmoreau.kaonaspeech.shared"

    public static func setSharedKeychainData(_ data: Data?, forKey key: String) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key
        ]
        var sharedQuery = baseQuery
        sharedQuery[kSecAttrAccessGroup as String] = sharedKeychainAccessGroup
        SecItemDelete(sharedQuery as CFDictionary)
        SecItemDelete(baseQuery as CFDictionary)

        guard let data = data, !data.isEmpty else { return }

        var addShared = sharedQuery
        addShared[kSecValueData as String] = data
        addShared[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let sharedStatus = SecItemAdd(addShared as CFDictionary, nil)
        if sharedStatus != errSecSuccess {
            // Fallback for unsigned Simulator builds lacking `keychain-access-groups` entitlement (`-34018`)
            var addFallback = baseQuery
            addFallback[kSecValueData as String] = data
            addFallback[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(addFallback as CFDictionary, nil)
        }
    }

    public static func getSharedKeychainData(forKey key: String) -> Data? {
        var sharedQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecAttrAccessGroup as String: sharedKeychainAccessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var sharedResult: AnyObject?
        let sharedStatus = SecItemCopyMatching(sharedQuery as CFDictionary, &sharedResult)
        if sharedStatus == errSecSuccess, let data = sharedResult as? Data {
            return data
        }

        // Seamless auto-migration from legacy per-process Keychain into `P5XGV7D886.fr.lucasmoreau.kaonaspeech.shared`
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var legacyResult: AnyObject?
        let legacyStatus = SecItemCopyMatching(legacyQuery as CFDictionary, &legacyResult)
        guard legacyStatus == errSecSuccess, let legacyData = legacyResult as? Data else {
            return nil
        }

        sharedQuery.removeValue(forKey: kSecReturnData as String)
        sharedQuery.removeValue(forKey: kSecMatchLimit as String)
        sharedQuery[kSecValueData as String] = legacyData
        sharedQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(sharedQuery as CFDictionary, nil) == errSecSuccess {
            let deleteLegacy: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: key
            ]
            SecItemDelete(deleteLegacy as CFDictionary)
        }
        return legacyData
    }

    public static func setSharedKeychainString(_ value: String?, forKey key: String) {
        guard let value = value, !value.isEmpty else {
            setSharedKeychainData(nil, forKey: key)
            return
        }
        setSharedKeychainData(value.data(using: .utf8), forKey: key)
    }

    public static func getSharedKeychainString(forKey key: String) -> String? {
        guard let data = getSharedKeychainData(forKey: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Local Loopback IPC Security Token
    public static let localIpcTokenKeychainKey = "kaona_local_ipc_token_v1"

    public static func getOrCreateLocalIpcToken() -> String {
        if let existing = getSharedKeychainString(forKey: localIpcTokenKeychainKey), !existing.isEmpty {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        setSharedKeychainString(token, forKey: localIpcTokenKeychainKey)
        return token
    }

    public static func getLocalIpcToken() -> String? {
        return getSharedKeychainString(forKey: localIpcTokenKeychainKey)
    }

    public static func configureLocalIPCRequest(_ req: inout URLRequest) {
        let token = getLocalIpcToken() ?? getOrCreateLocalIpcToken()
        req.setValue(token, forHTTPHeaderField: "X-Kaona-IPC-Token")
    }

    // MARK: - Cross-Process Keyboard Preferences
    public static var keyboardSettings: KaonaKeyboardSettings {
        get {
            var resolved: KaonaKeyboardSettings? = nil
            if let data = getSharedKeychainData(forKey: "kaona_kb_settings_v1"),
               let decoded = try? JSONDecoder().decode(KaonaKeyboardSettings.self, from: data) {
                resolved = decoded
            } else if let data = sharedDefaults.data(forKey: "kaona_kb_settings_v1"),
                      let decoded = try? JSONDecoder().decode(KaonaKeyboardSettings.self, from: data) {
                resolved = decoded
            }
            if var settings = resolved {
                #if KAONA_MAIN_APP
                // One-time v3.2.3 migration tracked in Shared Keychain so extension cold launches NEVER clobber user settings!
                if getSharedKeychainString(forKey: "kaona_migrated_hifi_v323_kc") != "1"
                    && !sharedDefaults.bool(forKey: "kaona_migrated_hifi_v323") {
                    sharedDefaults.set(true, forKey: "kaona_migrated_hifi_v323")
                    sharedDefaults.set(true, forKey: "kaona_migrated_eco_v322")
                    setSharedKeychainString("1", forKey: "kaona_migrated_hifi_v323_kc")
                    var changed = false
                    if settings.standbyTimeoutMinutes == 0 || settings.standbyTimeoutMinutes == 10 || settings.standbyTimeoutMinutes == 15 {
                        settings.standbyTimeoutMinutes = 1
                        changed = true
                    }
                    if settings.showStandbyInDynamicIsland {
                        settings.showStandbyInDynamicIsland = false
                        changed = true
                    }
                    if changed, let migratedData = try? JSONEncoder().encode(settings) {
                        sharedDefaults.set(migratedData, forKey: "kaona_kb_settings_v1")
                        setSharedKeychainData(migratedData, forKey: "kaona_kb_settings_v1")
                    }
                } else if getSharedKeychainString(forKey: "kaona_migrated_hifi_v323_kc") != "1" {
                    setSharedKeychainString("1", forKey: "kaona_migrated_hifi_v323_kc")
                }
                // One-time v3.7.3 migration: extend 1-min mic standby to 15 min so active Discord/chat sessions stay 100% zero-switch!
                if getSharedKeychainString(forKey: "kaona_migrated_standby15_v373_kc") != "1" {
                    setSharedKeychainString("1", forKey: "kaona_migrated_standby15_v373_kc")
                    if settings.standbyTimeoutMinutes == 1 {
                        settings.standbyTimeoutMinutes = 15
                        if let migratedData = try? JSONEncoder().encode(settings) {
                            sharedDefaults.set(migratedData, forKey: "kaona_kb_settings_v1")
                            setSharedKeychainData(migratedData, forKey: "kaona_kb_settings_v1")
                        }
                    }
                }
                // One-time v3.8.0 migration: clear accidentally pinned Messages cold-start return app & stale lastReturnedHostAppId
                if getSharedKeychainString(forKey: "kaona_migrated_autoreturn_v380_kc") != "1" {
                    setSharedKeychainString("1", forKey: "kaona_migrated_autoreturn_v380_kc")
                    clearTrackedForegroundHostApp()
                    if settings.preferredReturnAppId.lowercased() == "messages" {
                        settings.preferredReturnAppId = ""
                        if let migratedData = try? JSONEncoder().encode(settings) {
                            sharedDefaults.set(migratedData, forKey: "kaona_kb_settings_v1")
                            setSharedKeychainData(migratedData, forKey: "kaona_kb_settings_v1")
                        }
                    }
                }
                // One-time v3.10.1 (build 43) migration: back to the 15-minute standby. The keyboard now dictates
                // by itself when the app isn't running, so the unlimited standby v3.10.1 (build 39) had forced
                // (microphone powered around the clock) is no longer needed. Unlimited stays available in Settings.
                if getSharedKeychainString(forKey: "kaona_migrated_standby15_v3101b43_kc") != "1" {
                    setSharedKeychainString("1", forKey: "kaona_migrated_standby15_v3101b43_kc")
                    if settings.standbyTimeoutMinutes == 0 {
                        settings.standbyTimeoutMinutes = 15
                        if let migratedData = try? JSONEncoder().encode(settings) {
                            sharedDefaults.set(migratedData, forKey: "kaona_kb_settings_v1")
                            setSharedKeychainData(migratedData, forKey: "kaona_kb_settings_v1")
                        }
                    }
                }
                #endif
                return settings
            }
            #if KAONA_MAIN_APP
            sharedDefaults.set(true, forKey: "kaona_migrated_hifi_v323")
            sharedDefaults.set(true, forKey: "kaona_migrated_eco_v322")
            setSharedKeychainString("1", forKey: "kaona_migrated_hifi_v323_kc")
            setSharedKeychainString("1", forKey: "kaona_migrated_standby15_v373_kc")
            setSharedKeychainString("1", forKey: "kaona_migrated_autoreturn_v380_kc")
            #endif
            return KaonaKeyboardSettings()
        }
        set {
            sharedDefaults.set(true, forKey: "kaona_migrated_hifi_v323")
            sharedDefaults.set(true, forKey: "kaona_migrated_eco_v322")
            setSharedKeychainString("1", forKey: "kaona_migrated_hifi_v323_kc")
            setSharedKeychainString("1", forKey: "kaona_migrated_standby15_v373_kc")
            setSharedKeychainString("1", forKey: "kaona_migrated_autoreturn_v380_kc")
            if let data = try? JSONEncoder().encode(newValue) {
                sharedDefaults.set(data, forKey: "kaona_kb_settings_v1")
                setSharedKeychainData(data, forKey: "kaona_kb_settings_v1")
                postDarwinNotification(darwinSettingsChanged)
            }
        }
    }

    // MARK: - Persistent Custom Dictionary, Snippets, Notes & History (Mirrored to Keychain for Extensions)
    public static let defaultDictionary: [KaonaDictEntry] = [
        KaonaDictEntry(word: "Kaonaya", replacement: "Kaonaya"),
        KaonaDictEntry(word: "Kaonaia", replacement: "Kaonaya"),
        KaonaDictEntry(word: "Kona Speech", replacement: "Kaona Speech")
    ]

    private static func encodeBoundedKeychainSlice<T: Encodable>(
        _ items: [T],
        maxItems: Int,
        maxBytes: Int = 45_000
    ) -> Data? {
        var limit = min(items.count, maxItems)
        while limit > 0 {
            let slice = Array(items.prefix(limit))
            if let data = try? JSONEncoder().encode(slice), data.count <= maxBytes {
                return data
            }
            limit /= 2
        }
        return try? JSONEncoder().encode([T]())
    }

    public static var customDictionary: [KaonaDictEntry] {
        get {
            // Shared Keychain (`kaona_custom_dict_kc`) is ALWAYS the authoritative cross-process source
            // so edits, deletions, and clears in `KaonaSpeechApp` propagate 100% to `KaonaSpeechKeyboard`!
            var loaded: [KaonaDictEntry]? = nil
            var loadedFromKeychain = false
            if let kcData = getSharedKeychainData(forKey: "kaona_custom_dict_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaDictEntry].self, from: kcData) {
                loaded = kcItems
                loadedFromKeychain = true
            } else if let data = sharedDefaults.data(forKey: "kaona_custom_dict"),
                      let items = try? JSONDecoder().decode([KaonaDictEntry].self, from: data) {
                loaded = items
            }
            if var items = loaded {
                #if KAONA_MAIN_APP
                if getSharedKeychainString(forKey: "kaona_migrated_dict_v331_kc") != "1"
                    && !sharedDefaults.bool(forKey: "kaona_migrated_dict_v331") {
                    sharedDefaults.set(true, forKey: "kaona_migrated_dict_v331")
                    setSharedKeychainString("1", forKey: "kaona_migrated_dict_v331_kc")
                    var changed = false
                    for seed in defaultDictionary {
                        if !items.contains(where: { $0.word.caseInsensitiveCompare(seed.word) == .orderedSame }) {
                            items.append(seed)
                            changed = true
                        }
                    }
                    if changed, let encoded = try? JSONEncoder().encode(items) {
                        sharedDefaults.set(encoded, forKey: "kaona_custom_dict")
                        if let kcData = encodeBoundedKeychainSlice(items, maxItems: 600) {
                            setSharedKeychainData(kcData, forKey: "kaona_custom_dict_kc")
                        }
                    }
                } else if !loadedFromKeychain {
                    setSharedKeychainString("1", forKey: "kaona_migrated_dict_v331_kc")
                    if let kcData = encodeBoundedKeychainSlice(items, maxItems: 600) {
                        setSharedKeychainData(kcData, forKey: "kaona_custom_dict_kc")
                    }
                }
                if getSharedKeychainString(forKey: "kaona_migrated_kaonaya_v373_kc") != "1" {
                    setSharedKeychainString("1", forKey: "kaona_migrated_kaonaya_v373_kc")
                    var addedKaonaya = false
                    for seed in [
                        KaonaDictEntry(word: "Kaonaya", replacement: "Kaonaya"),
                        KaonaDictEntry(word: "Kaonaia", replacement: "Kaonaya")
                    ] {
                        if !items.contains(where: { $0.word.caseInsensitiveCompare(seed.word) == .orderedSame }) {
                            items.insert(seed, at: 0)
                            addedKaonaya = true
                        }
                    }
                    if addedKaonaya, let encoded = try? JSONEncoder().encode(items) {
                        sharedDefaults.set(encoded, forKey: "kaona_custom_dict")
                        if let kcData = encodeBoundedKeychainSlice(items, maxItems: 600) {
                            setSharedKeychainData(kcData, forKey: "kaona_custom_dict_kc")
                        }
                    }
                }
                #endif
                return items
            }
            #if KAONA_MAIN_APP
            sharedDefaults.set(true, forKey: "kaona_migrated_dict_v331")
            setSharedKeychainString("1", forKey: "kaona_migrated_dict_v331_kc")
            #endif
            return defaultDictionary
        }
        set {
            sharedDefaults.set(true, forKey: "kaona_migrated_dict_v331")
            setSharedKeychainString("1", forKey: "kaona_migrated_dict_v331_kc")
            if let data = try? JSONEncoder().encode(newValue) {
                sharedDefaults.set(data, forKey: "kaona_custom_dict")
                if let kcData = encodeBoundedKeychainSlice(newValue, maxItems: 600) {
                    setSharedKeychainData(kcData, forKey: "kaona_custom_dict_kc")
                }
                postDarwinNotification(darwinSettingsChanged)
            }
        }
    }

    public static let defaultSnippets: [KaonaSnippetEntry] = []

    public static var customSnippets: [KaonaSnippetEntry] {
        get {
            if let kcData = getSharedKeychainData(forKey: "kaona_custom_snippets_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaSnippetEntry].self, from: kcData) {
                return kcItems
            }
            if let data = sharedDefaults.data(forKey: "kaona_custom_snippets"),
               let items = try? JSONDecoder().decode([KaonaSnippetEntry].self, from: data) {
                #if KAONA_MAIN_APP
                if let kcData = encodeBoundedKeychainSlice(items, maxItems: 200) {
                    setSharedKeychainData(kcData, forKey: "kaona_custom_snippets_kc")
                }
                #endif
                return items
            }
            return defaultSnippets
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                sharedDefaults.set(data, forKey: "kaona_custom_snippets")
                if let kcData = encodeBoundedKeychainSlice(newValue, maxItems: 200) {
                    setSharedKeychainData(kcData, forKey: "kaona_custom_snippets_kc")
                }
                postDarwinNotification(darwinSettingsChanged)
            }
        }
    }

    public static var syncedStyleProfiles: [KaonaSyncedStyleProfile] {
        get {
            if let kcData = getSharedKeychainData(forKey: "kaona_synced_styles_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaSyncedStyleProfile].self, from: kcData) {
                return kcItems
            }
            if let data = sharedDefaults.data(forKey: "kaona_synced_styles_v1"),
               let items = try? JSONDecoder().decode([KaonaSyncedStyleProfile].self, from: data) {
                #if KAONA_MAIN_APP
                if let kcData = encodeBoundedKeychainSlice(items, maxItems: 80) {
                    setSharedKeychainData(kcData, forKey: "kaona_synced_styles_kc")
                }
                #endif
                return items
            }
            return []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                sharedDefaults.set(data, forKey: "kaona_synced_styles_v1")
                if let kcData = encodeBoundedKeychainSlice(newValue, maxItems: 80) {
                    setSharedKeychainData(kcData, forKey: "kaona_synced_styles_kc")
                }
                postDarwinNotification(darwinSettingsChanged)
            }
        }
    }

    // MARK: - Synced Apple iOS Keyboard Text Replacements (`UIInputViewController.requestSupplementaryLexicon`)
    public static var syncedAppleTextReplacements: [KaonaSnippetEntry] {
        get {
            if let data = getSharedKeychainData(forKey: "kaona_apple_lexicon_repl_kc"),
               let items = try? JSONDecoder().decode([KaonaSnippetEntry].self, from: data) {
                return items
            }
            if let data = sharedDefaults.data(forKey: "kaona_apple_lexicon_repl"),
               let items = try? JSONDecoder().decode([KaonaSnippetEntry].self, from: data) {
                return items
            }
            return []
        }
        set {
            let trimmed = Array(newValue.prefix(200))
            if trimmed == syncedAppleTextReplacements {
                return
            }
            if let data = try? JSONEncoder().encode(trimmed) {
                sharedDefaults.set(data, forKey: "kaona_apple_lexicon_repl")
                setSharedKeychainData(data, forKey: "kaona_apple_lexicon_repl_kc")
                postDarwinNotification(darwinSettingsChanged)
            }
        }
    }

    // MARK: - Pokémon GO Mode: Kaona administrator only, with a user-chosen PogoSphere profile
    private static let kaonaAdminFlagKey = "kaona_id_is_admin"

    /// `isAdmin` of kaona-api's GET /v1/auth/me for the signed-in Kaona ID session, mirrored by the app
    /// into the shared keychain and App Group so the keyboard can read it. Cleared on sign-out.
    public static var isKaonaAdminSession: Bool {
        get {
            guard let tok = getSharedKeychainString(forKey: "kaona_id_token"),
                  !tok.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let kc = getSharedKeychainString(forKey: kaonaAdminFlagKey) { return kc == "1" }
            return sharedDefaults.bool(forKey: kaonaAdminFlagKey)
        }
        set {
            if newValue {
                setSharedKeychainString("1", forKey: kaonaAdminFlagKey)
                sharedDefaults.set(true, forKey: kaonaAdminFlagKey)
            } else {
                setSharedKeychainString(nil, forKey: kaonaAdminFlagKey)
                sharedDefaults.removeObject(forKey: kaonaAdminFlagKey)
            }
            postDarwinNotification(darwinSettingsChanged)
        }
    }

    private static let pogoProfileUsernameKey = "kaona_pogo_profile_username"

    /// Keeps only what a PogoSphere username can contain (ASCII letters, digits, `_`, `-`, `.`), 40 chars max.
    public static func sanitizedPogoUsername(_ raw: String) -> String {
        let allowed = raw.trimmingCharacters(in: .whitespacesAndNewlines).filter { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == ".")
        }
        return String(allowed.prefix(40))
    }

    /// PogoSphere profile chosen by the user in Settings (shared with the keyboard through the App Group).
    public static var pogoProfileUsername: String {
        // Shared keychain first (what the keyboard extension reliably sees), App Group defaults as fallback.
        get {
            if let kc = getSharedKeychainString(forKey: pogoProfileUsernameKey) {
                return sanitizedPogoUsername(kc)
            }
            return sanitizedPogoUsername(sharedDefaults.string(forKey: pogoProfileUsernameKey) ?? "")
        }
        set {
            let clean = sanitizedPogoUsername(newValue)
            if clean.isEmpty {
                setSharedKeychainString(nil, forKey: pogoProfileUsernameKey)
                sharedDefaults.removeObject(forKey: pogoProfileUsernameKey)
            } else {
                setSharedKeychainString(clean, forKey: pogoProfileUsernameKey)
                sharedDefaults.set(clean, forKey: pogoProfileUsernameKey)
            }
            postDarwinNotification(darwinSettingsChanged)
        }
    }

    /// The Pokémon GO mode exists only outside App Store builds (guidelines 2.3.1, 5.2.1),
    /// and only for a Kaona ID session that kaona-api reports as administrator.
    public static var isPokemonGoAvailableInBuild: Bool {
        #if KAONA_APP_STORE
        return false
        #else
        return isKaonaAdminSession
        #endif
    }

    public static var authenticatedKaonaEmail: String? {
        if let tok = getSharedKeychainString(forKey: "kaona_id_token"),
           !tok.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let kcEmail = getSharedKeychainString(forKey: "kaona_id_email")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !kcEmail.isEmpty {
                return kcEmail
            }
            if let defEmail = sharedDefaults.string(forKey: "kaona_id_authed_email")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !defEmail.isEmpty {
                return defEmail
            }
        }
        // Live loopback IPC mirror (`127.0.0.1:28765/state`) synced directly from `KaonaSpeechApp`
        if sharedDefaults.bool(forKey: "kaona_ipc_has_token"),
           let ipcEmail = sharedDefaults.string(forKey: "kaona_ipc_authed_email")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !ipcEmail.isEmpty {
            return ipcEmail
        }
        return nil
    }

    /// Kept for existing callers: the mode depends on the administrator session and the chosen profile.
    public static func isPokemonGoAuthorizedEmail(_ rawEmail: String?) -> Bool {
        isPokemonGoAuthorizedUser
    }

    /// True outside App Store builds, for an administrator session, once a PogoSphere profile is chosen.
    public static var isPokemonGoAuthorizedUser: Bool {
        isPokemonGoAvailableInBuild && !pogoProfileUsername.isEmpty
    }

    // MARK: - Screen Conversation OCR Context Bridge (`KaonaCaptureConversationContextIntent`, 5-minute TTL)
    private struct ScreenConversationPayload: Codable {
        let text: String
        let capturedAt: TimeInterval
    }

    public static var recentScreenConversationContext: String? {
        guard let data = getSharedKeychainData(forKey: "kaona_screen_chat_ctx_v1"),
              let payload = try? JSONDecoder().decode(ScreenConversationPayload.self, from: data) else {
            return nil
        }
        guard Date().timeIntervalSince1970 - payload.capturedAt <= 300.0 else {
            return nil
        }
        let cleaned = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    public static func saveScreenConversationContext(_ rawText: String) {
        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            setSharedKeychainData(nil, forKey: "kaona_screen_chat_ctx_v1")
            return
        }
        let payload = ScreenConversationPayload(
            text: String(cleaned.suffix(1400)),
            capturedAt: Date().timeIntervalSince1970
        )
        if let data = try? JSONEncoder().encode(payload) {
            setSharedKeychainData(data, forKey: "kaona_screen_chat_ctx_v1")
            postDarwinNotification(darwinSettingsChanged)
        }
    }

    public static func clearScreenConversationContext() {
        setSharedKeychainData(nil, forKey: "kaona_screen_chat_ctx_v1")
        postDarwinNotification(darwinSettingsChanged)
    }

    /// Automatically separates a user's top reply draft from quoted email / message thread history below it
    /// (Apple Mail, Gmail, Outlook, quoted `>` replies) so Smart Reply immediately understands the incoming email!
    public static func splitQuotedConversationIfPresent(_ rawText: String) -> (draft: String, quotedContext: String)? {
        let normalized = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        let quotePatterns = [
            "(?m)^\\s*Le\\s+.+a\\s+écrit\\s*:\\s*$",
            "(?m)^\\s*On\\s+.+wrote:\\s*$",
            "(?m)^\\s*-{3,}\\s*(?:Original Message|Message d['’]origine)\\s*-{3,}\\s*$",
            "(?m)^\\s*(?:De|From)\\s*:\\s*.+\\n\\s*(?:Envoyé|Sent|Date|À|To|Objet|Subject)\\s*:"
        ]
        for pat in quotePatterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               let match = rx.firstMatch(in: normalized, options: [], range: NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)),
               let matchRange = Range(match.range, in: normalized) {
                let draftPart = String(normalized[..<matchRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let quotedPart = String(normalized[matchRange.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if quotedPart.count >= 12 {
                    return (draft: draftPart, quotedContext: String(quotedPart.prefix(2000)))
                }
            }
        }
        // Check contiguous `>` quoted lines block
        let lines = normalized.components(separatedBy: "\n")
        let quoteLines = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
        if quoteLines.count >= 2 {
            let nonQuoteLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
            let draftPart = nonQuoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let quotedPart = quoteLines
                .map { $0.trimmingCharacters(in: .whitespaces).drop(while: { $0 == ">" || $0 == " " }) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if quotedPart.count >= 12 {
                return (draft: draftPart, quotedContext: String(quotedPart.prefix(2000)))
            }
        }
        return nil
    }

    #if canImport(Vision) && canImport(UIKit) && !os(watchOS)
    /// Extracts visible conversation messages from a Discord, Messenger, Messages, WhatsApp, or Mail screenshot
    /// using on-device Apple Vision OCR (`VNRecognizeTextRequest`), filtering out status bar, keyboard keys & UI chrome.
    public static func extractConversationFromCGImage(_ cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["fr-FR", "en-US"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        guard let observations = request.results, !observations.isEmpty else {
            return ""
        }

        // Detect whether an on-screen keyboard is visible in the bottom ~38% so we crop right above it
        var minContentY: CGFloat = 0.08
        for obs in observations where obs.boundingBox.midY < 0.40 {
            let txt = (obs.topCandidates(1).first?.string ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if txt == "espace" || txt == "space" || txt == "fr en" || txt == "123" || txt == "a z e r t y u i o p" {
                minContentY = max(minContentY, 0.39)
            }
        }

        let chromePlaceholders: Set<String> = [
            "imessage", "message texte", "text message", "message", "aa", "envoyer", "send",
            "écrire un message...", "écrire un message", "write a message...", "message...",
            "assistant ia clavier", "ia clavier & smart reply", "mémoire", "abc"
        ]

        let chatObs = observations
            .filter { obs in
                let box = obs.boundingBox
                return box.midY >= minContentY && box.midY <= 0.89 && box.height >= 0.0075
            }
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY } // Top-to-bottom reading order

        var lines: [String] = []
        for obs in chatObs {
            guard let candidate = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                  candidate.count >= 2 else {
                continue
            }
            let low = candidate.lowercased()
            if chromePlaceholders.contains(low)
                || low.hasPrefix("envoyer un message dans ")
                || low.hasPrefix("message @")
                || low.hasPrefix("message #") {
                continue
            }
            let box = obs.boundingBox
            let speakerTag: String
            if box.minX < 0.22 && box.maxX < 0.84 {
                speakerTag = "[Interlocuteur]"
            } else if box.minX >= 0.28 && box.maxX > 0.76 {
                speakerTag = "[Moi]"
            } else {
                speakerTag = ""
            }
            if speakerTag.isEmpty {
                lines.append(candidate)
            } else {
                lines.append("\(speakerTag) \(candidate)")
            }
        }
        return Array(lines.suffix(16)).joined(separator: "\n")
    }
    #endif

    // MARK: - Pokémon GO Host Context Bridge (`KaonaSetPokemonGoModeIntent` + 2-hour safety expiry)
    public static var isPokemonGoHostActive: Bool {
        get {
            guard isPokemonGoAuthorizedUser else { return false }
            guard let raw = getSharedKeychainString(forKey: "kaona_pogo_host_active_ts"),
                  let ts = Double(raw) else {
                return false
            }
            // Auto-expire after 2 hours in case user only configured an Open automation without a Close automation
            return Date().timeIntervalSince1970 - ts < 7200.0
        }
        set {
            guard isPokemonGoAuthorizedUser else {
                setSharedKeychainString(nil, forKey: "kaona_pogo_host_active_ts")
                return
            }
            if newValue {
                setSharedKeychainString(String(Date().timeIntervalSince1970), forKey: "kaona_pogo_host_active_ts")
            } else {
                setSharedKeychainString(nil, forKey: "kaona_pogo_host_active_ts")
            }
            postDarwinNotification(darwinSettingsChanged)
        }
    }

    public static var savedNotes: [KaonaNoteEntry] {
        get {
            #if KAONA_MAIN_APP
            let pendingExtIds = Set(
                (getSharedKeychainData(forKey: "kaona_ext_note_ids")
                    .flatMap { try? JSONDecoder().decode([String].self, from: $0) }) ?? []
            )
            if let localData = sharedDefaults.data(forKey: "kaona_saved_notes"),
               let localItems = try? JSONDecoder().decode([KaonaNoteEntry].self, from: localData) {
                if !pendingExtIds.isEmpty,
                   let kcData = getSharedKeychainData(forKey: "kaona_saved_notes_kc"),
                   let kcItems = try? JSONDecoder().decode([KaonaNoteEntry].self, from: kcData) {
                    var mergedById: [String: KaonaNoteEntry] = [:]
                    for n in localItems { mergedById[n.id] = n }
                    for n in kcItems where pendingExtIds.contains(n.id) {
                        mergedById[n.id] = n
                    }
                    return mergedById.values.sorted { $0.timestampMs > $1.timestampMs }
                }
                return localItems
            }
            if let kcData = getSharedKeychainData(forKey: "kaona_saved_notes_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaNoteEntry].self, from: kcData) {
                return kcItems
            }
            return []
            #else
            if let kcData = getSharedKeychainData(forKey: "kaona_saved_notes_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaNoteEntry].self, from: kcData) {
                return kcItems
            }
            guard let data = sharedDefaults.data(forKey: "kaona_saved_notes"),
                  let items = try? JSONDecoder().decode([KaonaNoteEntry].self, from: data) else {
                return []
            }
            return items
            #endif
        }
        set {
            let trimmed = Array(newValue.prefix(150))
            if let data = try? JSONEncoder().encode(trimmed) {
                sharedDefaults.set(data, forKey: "kaona_saved_notes")
            }
            if let kcData = encodeBoundedKeychainSlice(trimmed, maxItems: 65) {
                setSharedKeychainData(kcData, forKey: "kaona_saved_notes_kc")
            }
            reloadWidgetsIfAvailable()
        }
    }

    public static func appendNoteFromExtension(_ note: KaonaNoteEntry) {
        var current = savedNotes
        current.removeAll { $0.id == note.id }
        current.insert(note, at: 0)
        // Queue pending cloud sync id BEFORE writing `savedNotes` so Main App sees the pending ID cleanly
        var pendingIds = (getSharedKeychainData(forKey: "kaona_ext_note_ids").flatMap { try? JSONDecoder().decode([String].self, from: $0) }) ?? []
        if !pendingIds.contains(note.id) {
            pendingIds.append(note.id)
            if let d = try? JSONEncoder().encode(Array(pendingIds.suffix(40))) {
                setSharedKeychainData(d, forKey: "kaona_ext_note_ids")
            }
        }
        savedNotes = current
        postDarwinNotification(darwinNotesChanged)
    }

    public static func consumeExtensionAddedNoteIds() -> [String] {
        guard let d = getSharedKeychainData(forKey: "kaona_ext_note_ids"),
              let ids = try? JSONDecoder().decode([String].self, from: d), !ids.isEmpty else {
            return []
        }
        setSharedKeychainData(nil, forKey: "kaona_ext_note_ids")
        return ids
    }

    public static var savedHistory: [KaonaHistoryEntry] {
        get {
            #if KAONA_MAIN_APP
            if let data = sharedDefaults.data(forKey: "kaona_saved_history"),
               let items = try? JSONDecoder().decode([KaonaHistoryEntry].self, from: data) {
                return items
            }
            if let kcData = getSharedKeychainData(forKey: "kaona_saved_history_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaHistoryEntry].self, from: kcData) {
                return kcItems
            }
            return []
            #else
            if let kcData = getSharedKeychainData(forKey: "kaona_saved_history_kc"),
               let kcItems = try? JSONDecoder().decode([KaonaHistoryEntry].self, from: kcData) {
                return kcItems
            }
            if let data = sharedDefaults.data(forKey: "kaona_saved_history"),
               let items = try? JSONDecoder().decode([KaonaHistoryEntry].self, from: data) {
                return items
            }
            return []
            #endif
        }
        set {
            let trimmed = Array(newValue.prefix(100))
            if let data = try? JSONEncoder().encode(trimmed) {
                sharedDefaults.set(data, forKey: "kaona_saved_history")
            }
            if let kcData = encodeBoundedKeychainSlice(trimmed, maxItems: 50) {
                setSharedKeychainData(kcData, forKey: "kaona_saved_history_kc")
            }
            reloadWidgetsIfAvailable()
        }
    }

    // MARK: - Cloud AI consent (App Store 5.1.2(i))
    /// The user's answer to "send my audio and text to Groq / Google Gemini?". `nil` = never asked.
    /// Until it is `true`, `groqApiKey` / `geminiApiKey` read as empty, so every cloud call in the app,
    /// the keyboard and the share extension falls back to the on-device or PC engine.
    public static var cloudAIConsent: Bool? {
        get {
            guard sharedDefaults.object(forKey: "kaona_cloud_ai_consent_v1") != nil else { return nil }
            return sharedDefaults.bool(forKey: "kaona_cloud_ai_consent_v1")
        }
        set {
            if let value = newValue {
                sharedDefaults.set(value, forKey: "kaona_cloud_ai_consent_v1")
            } else {
                sharedDefaults.removeObject(forKey: "kaona_cloud_ai_consent_v1")
            }
            postDarwinNotification(darwinSettingsChanged)
        }
    }

    /// True when a key is saved but the user has not answered the consent question yet.
    public static var needsCloudAIConsentPrompt: Bool {
        cloudAIConsent == nil && !(storedGroqApiKey.isEmpty && storedGeminiApiKey.isEmpty)
    }

    // MARK: - API Keys & Remote Engine Config (Keychain-backed)
    /// Key usable for a cloud call: empty unless the user agreed to send data to Google.
    public static var geminiApiKey: String {
        get { cloudAIConsent == true ? storedGeminiApiKey : "" }
        set { storedGeminiApiKey = newValue }
    }

    /// Key usable for a cloud call: empty unless the user agreed to send data to Groq.
    public static var groqApiKey: String {
        get { cloudAIConsent == true ? storedGroqApiKey : "" }
        set { storedGroqApiKey = newValue }
    }

    /// The key as saved, whatever the consent (only for the settings field).
    public static var storedGeminiApiKey: String {
        get {
            if let kc = getSharedKeychainString(forKey: "kaona_gemini_api_key"), !kc.isEmpty {
                return kc
            }
            return sharedDefaults.string(forKey: "kaona_gemini_api_key") ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            sharedDefaults.set(trimmed, forKey: "kaona_gemini_api_key")
            setSharedKeychainString(trimmed, forKey: "kaona_gemini_api_key")
        }
    }

    /// The key as saved, whatever the consent (only for the settings field).
    public static var storedGroqApiKey: String {
        get {
            if let kc = getSharedKeychainString(forKey: "kaona_groq_api_key"), !kc.isEmpty {
                return kc
            }
            return sharedDefaults.string(forKey: "kaona_groq_api_key") ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            sharedDefaults.set(trimmed, forKey: "kaona_groq_api_key")
            setSharedKeychainString(trimmed, forKey: "kaona_groq_api_key")
        }
    }

    /// Secret d'appairage de la passerelle PC (format v2). Il sert seulement à signer
    /// les requêtes (`KaonaGatewaySigner`) et n'est jamais envoyé sur le réseau. Il est rangé dans
    /// le trousseau partagé uniquement ; l'ancien jeton (clés v1) a circulé en clair et est effacé.
    public static var mobileEngineToken: String {
        get {
            getSharedKeychainString(forKey: "kaona_mobile_gateway_psk_v2") ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            sharedDefaults.removeObject(forKey: "kaona_mobile_engine_token")
            sharedDefaults.removeObject(forKey: "kaona_paired_mobile_token")
            setSharedKeychainString("", forKey: "kaona_mobile_engine_token")
            setSharedKeychainString(trimmed, forKey: "kaona_mobile_gateway_psk_v2")
        }
    }

    // MARK: Appairage v3 de la passerelle PC
    // TLS épinglé sur l'empreinte du certificat du PC, secret propre à cet appareil, réponses
    // signées. Les trois valeurs viennent de l'inscription (`KaonaGatewayPairingV3.enroll`) et
    // vivent uniquement dans le trousseau partagé (app, clavier, extension de partage). Le secret
    // ne circule jamais : il sert seulement à signer (`KaonaGatewaySigner`).

    /// Identifiant de l'appareil attribué par le PC (32 caractères hexadécimaux minuscules).
    public static var gatewayDeviceId: String {
        get { (getSharedKeychainString(forKey: "kaona_gateway_v3_device_id") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        set { setSharedKeychainString(newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), forKey: "kaona_gateway_v3_device_id") }
    }

    /// Secret propre à cet appareil, reçu à l'inscription.
    public static var gatewayDeviceSecret: String {
        get { (getSharedKeychainString(forKey: "kaona_gateway_v3_device_secret") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set { setSharedKeychainString(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "kaona_gateway_v3_device_secret") }
    }

    /// SHA-256 du certificat TLS (DER) du PC, 64 caractères hexadécimaux minuscules.
    public static var gatewayCertFingerprint: String {
        get { (getSharedKeychainString(forKey: "kaona_gateway_v3_cert_sha256") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        set { setSharedKeychainString(newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), forKey: "kaona_gateway_v3_cert_sha256") }
    }

    /// Vrai quand un appairage v3 complet et bien formé est enregistré.
    public static var hasV3Pairing: Bool {
        KaonaGatewayPairingV3.isValidDeviceId(gatewayDeviceId)
            && !gatewayDeviceSecret.isEmpty
            && KaonaGatewayPairingV3.isValidFingerprint(gatewayCertFingerprint)
    }

    /// Oublie l'appairage v3 (appareil révoqué sur le PC, nouvel appairage v2, etc.). Les adresses
    /// `https://` restent enregistrées : sans empreinte, elles ne passent plus l'épinglage ni la
    /// confiance système (certificat auto-signé), donc rien n'est envoyé au PC tant qu'il n'est pas
    /// réappairé, et le nom du PC reste affiché.
    public static func clearV3Pairing() {
        setSharedKeychainString(nil, forKey: "kaona_gateway_v3_device_id")
        setSharedKeychainString(nil, forKey: "kaona_gateway_v3_device_secret")
        setSharedKeychainString(nil, forKey: "kaona_gateway_v3_cert_sha256")
        postDarwinNotification(darwinSettingsChanged)
    }

    public static func saveV3Pairing(deviceId: String, secret: String, fingerprint: String) {
        gatewayDeviceId = deviceId
        gatewayDeviceSecret = secret
        gatewayCertFingerprint = fingerprint
    }

    public static var useHomePcWhenAvailable: Bool {
        get {
            if let kc = getSharedKeychainString(forKey: "use_home_pc_kc") {
                return kc == "1"
            }
            if sharedDefaults.object(forKey: "use_home_pc") == nil {
                return !engineBaseURL.isEmpty || !tailscaleEngineBaseURL.isEmpty
            }
            return sharedDefaults.bool(forKey: "use_home_pc")
        }
        set {
            sharedDefaults.set(newValue, forKey: "use_home_pc")
            setSharedKeychainString(newValue ? "1" : "0", forKey: "use_home_pc_kc")
        }
    }

    public static var engineBaseURL: String {
        get {
            let raw = (getSharedKeychainString(forKey: "engine_base_url_kc")
                ?? sharedDefaults.string(forKey: "engine_base_url")
                ?? sharedDefaults.string(forKey: "kaona_paired_pc_url")
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if raw == "http://localhost:18765" || raw == "http://127.0.0.1:18765" {
                return ""
            }
            return raw
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            sharedDefaults.set(clean, forKey: "engine_base_url")
            sharedDefaults.set(clean, forKey: "kaona_paired_pc_url")
            setSharedKeychainString(clean, forKey: "engine_base_url_kc")
        }
    }

    public static var tailscaleEngineBaseURL: String {
        get {
            (getSharedKeychainString(forKey: "tailscale_engine_url_kc")
                ?? sharedDefaults.string(forKey: "tailscale_engine_url")
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            sharedDefaults.set(clean, forKey: "tailscale_engine_url")
            setSharedKeychainString(clean, forKey: "tailscale_engine_url_kc")
        }
    }

    public static var pairedPcName: String {
        get {
            getSharedKeychainString(forKey: "kaona_paired_pc_name_kc")
                ?? sharedDefaults.string(forKey: "kaona_paired_pc_name")
                ?? ""
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            sharedDefaults.set(clean, forKey: "kaona_paired_pc_name")
            setSharedKeychainString(clean, forKey: "kaona_paired_pc_name_kc")
        }
    }

    public static func postAgentToastForKeyboard(_ message: String) {
        let ts = Date().timeIntervalSince1970
        sharedDefaults.set(message, forKey: "kaona_last_agent_toast_msg")
        sharedDefaults.set(ts, forKey: "kaona_last_agent_toast_ts")
        setSharedKeychainString("\(String(format: "%.2f", ts))|\(message)", forKey: "kaona_last_agent_toast_kc")
        postDarwinNotification(darwinStateChanged)
    }

    public static var activeAgentToastForKeyboard: String? {
        if let kc = getSharedKeychainString(forKey: "kaona_last_agent_toast_kc"),
           let pipeIdx = kc.firstIndex(of: "|") {
            let tsStr = String(kc[..<pipeIdx])
            let msg = String(kc[kc.index(after: pipeIdx)...])
            if let ts = Double(tsStr), Date().timeIntervalSince1970 - ts <= 5.0, !msg.isEmpty {
                return msg
            }
        }
        let ts = sharedDefaults.double(forKey: "kaona_last_agent_toast_ts")
        if Date().timeIntervalSince1970 - ts <= 5.0,
           let msg = sharedDefaults.string(forKey: "kaona_last_agent_toast_msg"), !msg.isEmpty {
            return msg
        }
        return nil
    }

    public static var dictationLanguage: String {
        get {
            getSharedKeychainString(forKey: "kaona_dictation_lang_kc")
                ?? sharedDefaults.string(forKey: "kaona_dictation_lang")
                ?? "fr+en"
        }
        set {
            sharedDefaults.set(newValue, forKey: "kaona_dictation_lang")
            setSharedKeychainString(newValue, forKey: "kaona_dictation_lang_kc")
        }
    }

    public static var recordingState: String {
        get {
            getSharedKeychainString(forKey: "recording_state")
                ?? sharedDefaults.string(forKey: "recording_state")
                ?? "idle"
        }
        set {
            let prev = getSharedKeychainString(forKey: "recording_state") ?? sharedDefaults.string(forKey: "recording_state")
            sharedDefaults.set(newValue, forKey: "recording_state")
            setSharedKeychainString(newValue, forKey: "recording_state")
            if prev != newValue && (newValue == "listening" || newValue == "idle") {
                reloadWidgetsIfAvailable()
            }
        }
    }

    public static var livePartialShared: String {
        get { sharedDefaults.string(forKey: "live_partial") ?? "" }
        set { sharedDefaults.set(newValue, forKey: "live_partial") }
    }

    public static var hasRecoverableAudio: Bool {
        get { sharedDefaults.bool(forKey: "has_recoverable_audio") }
        set { sharedDefaults.set(newValue, forKey: "has_recoverable_audio") }
    }

    public static var pendingHomeRtxUpgrades: [KaonaPendingRtxUpgradeItem] {
        get {
            guard let data = sharedDefaults.data(forKey: "kaona_pending_home_rtx_upgrades_v1"),
                  let list = try? JSONDecoder().decode([KaonaPendingRtxUpgradeItem].self, from: data) else {
                return []
            }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue.suffix(80))) {
                sharedDefaults.set(data, forKey: "kaona_pending_home_rtx_upgrades_v1")
            }
        }
    }

    public static var timeMachineBufferedSecShared: Int {
        get {
            if let kc = getSharedKeychainString(forKey: "kaona_time_machine_sec_kc"),
               let val = Int(kc) {
                return val
            }
            return sharedDefaults.integer(forKey: "kaona_time_machine_sec")
        }
        set {
            let prev = sharedDefaults.integer(forKey: "kaona_time_machine_sec")
            sharedDefaults.set(newValue, forKey: "kaona_time_machine_sec")
            if newValue == 0 || abs(newValue - prev) >= 5 {
                setSharedKeychainString(String(newValue), forKey: "kaona_time_machine_sec_kc")
            }
        }
    }

    public static var isFlowDaemonActive: Bool {
        let kcTs = Double(getSharedKeychainString(forKey: "daemon_heartbeat_kc") ?? "0") ?? 0
        let lastHb = max(kcTs, sharedDefaults.double(forKey: "daemon_heartbeat_ts"))
        return (Date().timeIntervalSince1970 - lastHb) < 12.0
    }

    public static var isStandbyMicWarmShared: Bool {
        get {
            if let kc = getSharedKeychainString(forKey: "daemon_mic_warm_kc") {
                return kc == "1"
            }
            return sharedDefaults.bool(forKey: "daemon_mic_warm")
        }
        set {
            sharedDefaults.set(newValue, forKey: "daemon_mic_warm")
            setSharedKeychainString(newValue ? "1" : "0", forKey: "daemon_mic_warm_kc")
        }
    }

    public static var isSilentKeepAliveShared: Bool {
        get {
            if let kc = getSharedKeychainString(forKey: "daemon_ipc_alive_kc") {
                return kc == "1"
            }
            return sharedDefaults.bool(forKey: "daemon_ipc_alive")
        }
        set {
            sharedDefaults.set(newValue, forKey: "daemon_ipc_alive")
            setSharedKeychainString(newValue ? "1" : "0", forKey: "daemon_ipc_alive_kc")
        }
    }

    /// True ONLY when `KaonaSpeechApp`'s `.playAndRecord` audio engine is actively warm in background (`isStandbyMicWarmShared`),
    /// because iOS 17–26 forbids upgrading a `.playback` session to `.playAndRecord` microphone capture from background.
    /// Checking `isStandbyMicWarmShared` avoids a failed HTTP `/start` round-trip and triggers the instant Cold-Start Boomerang in 0 ms!
    public static var isFlowDaemonReadyForBackgroundStart: Bool {
        let kcTs = Double(getSharedKeychainString(forKey: "daemon_heartbeat_kc") ?? "0") ?? 0
        let lastHb = max(kcTs, sharedDefaults.double(forKey: "daemon_heartbeat_ts"))
        return isStandbyMicWarmShared && (Date().timeIntervalSince1970 - lastHb) < 86_400.0
    }

    public static func touchDaemonHeartbeat(micWarm: Bool? = nil, ipcAlive: Bool? = nil) {
        let ts = Date().timeIntervalSince1970
        sharedDefaults.set(ts, forKey: "daemon_heartbeat_ts")
        setSharedKeychainString(String(format: "%.1f", ts), forKey: "daemon_heartbeat_kc")
        if let micWarm = micWarm {
            sharedDefaults.set(micWarm, forKey: "daemon_mic_warm")
            setSharedKeychainString(micWarm ? "1" : "0", forKey: "daemon_mic_warm_kc")
        }
        if let ipcAlive = ipcAlive {
            sharedDefaults.set(ipcAlive, forKey: "daemon_ipc_alive")
            setSharedKeychainString(ipcAlive ? "1" : "0", forKey: "daemon_ipc_alive_kc")
        }
    }

    public static var spectrumBars: [Double] {
        get {
            (sharedDefaults.array(forKey: "spectrum_bars") as? [Double]) ?? Array(repeating: 0.09, count: 16)
        }
        set {
            sharedDefaults.set(newValue, forKey: "spectrum_bars")
        }
    }

    public static var cursorBeforeText: String? {
        get {
            getSharedKeychainString(forKey: "cursor_before_text")
                ?? sharedDefaults.string(forKey: "cursor_before_text")
        }
        set {
            sharedDefaults.set(newValue, forKey: "cursor_before_text")
            if let v = newValue, !v.isEmpty {
                setSharedKeychainString(String(v.suffix(2000)), forKey: "cursor_before_text")
            } else {
                setSharedKeychainString(nil, forKey: "cursor_before_text")
            }
        }
    }

    public static var cursorAfterText: String? {
        get {
            getSharedKeychainString(forKey: "cursor_after_text")
                ?? sharedDefaults.string(forKey: "cursor_after_text")
        }
        set {
            sharedDefaults.set(newValue, forKey: "cursor_after_text")
            if let v = newValue, !v.isEmpty {
                setSharedKeychainString(String(v.prefix(1200)), forKey: "cursor_after_text")
            } else {
                setSharedKeychainString(nil, forKey: "cursor_after_text")
            }
        }
    }

    /// Parity with Android (`EditorInfo` password variations, `node.isPassword`) and
    /// the desktop (`IsPassword`, `AXSecureTextField`): a field is sensitive when it hides what is
    /// typed or when the host tags it as a password or a one-time code. Raw values of
    /// `UITextContentType` (.password, .newPassword, .oneTimeCode) so that this stays Foundation-only.
    public static func isSensitiveInputField(isSecureTextEntry: Bool?, textContentTypeRaw: String?) -> Bool {
        if isSecureTextEntry == true { return true }
        switch textContentTypeRaw ?? "" {
        case "password", "new-password", "one-time-code":
            return true
        default:
            return false
        }
    }

    /// Set by the keyboard right before a dictation starts, read by the app when the text comes
    /// back: dictations into a password or one-time-code field never reach the history, the memory,
    /// Kaona ID sync or the clipboard. Fails closed: an unreadable flag counts as sensitive only
    /// when it was written as such, an absent one counts as not sensitive.
    public static var dictationTargetIsSensitiveField: Bool {
        get {
            getSharedKeychainString(forKey: "dictation_target_sensitive") == "1"
                || sharedDefaults.bool(forKey: "dictation_target_sensitive")
        }
        set {
            sharedDefaults.set(newValue, forKey: "dictation_target_sensitive")
            setSharedKeychainString(newValue ? "1" : nil, forKey: "dictation_target_sensitive")
        }
    }

    /// Context of the field the keyboard dictates into. In a sensitive field, nothing of the
    /// field's text leaves the keyboard: the context is emptied and the flag above is raised.
    public static func persistCursorContextForCrossProcess(before: String?, after: String?, sensitive: Bool = false) {
        dictationTargetIsSensitiveField = sensitive
        cursorBeforeText = sensitive ? "" : before
        cursorAfterText = sensitive ? "" : after
    }

    // MARK: - Cold-Start Active Host App Tracking (Auto-Return Bridge)
    public static func recordForegroundHostApp(id: String) {
        let resolvedId = KaonaHostAppTarget.target(for: id)?.id
            ?? id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !resolvedId.isEmpty, resolvedId != "__none__" else { return }
        let ts = Date().timeIntervalSince1970
        setSharedKeychainString("\(resolvedId)|\(String(format: "%.1f", ts))", forKey: "kaona_recent_host_app_kc")
        sharedDefaults.set(resolvedId, forKey: "kaona_recent_host_app_id")
        sharedDefaults.set(ts, forKey: "kaona_recent_host_app_ts")
    }

    public static func clearTrackedForegroundHostApp() {
        setSharedKeychainString(nil, forKey: "kaona_recent_host_app_kc")
        sharedDefaults.removeObject(forKey: "kaona_recent_host_app_id")
        sharedDefaults.removeObject(forKey: "kaona_recent_host_app_ts")
        lastReturnedHostAppId = nil
    }

    public static func recentForegroundHostAppId(maxAgeSeconds: TimeInterval = 600.0) -> String? {
        if isPokemonGoHostActive {
            return "pokemongo"
        }
        if let raw = getSharedKeychainString(forKey: "kaona_recent_host_app_kc"),
           let pipeIdx = raw.firstIndex(of: "|") {
            let appId = String(raw[..<pipeIdx])
            let tsStr = String(raw[raw.index(after: pipeIdx)...])
            if let ts = Double(tsStr), (Date().timeIntervalSince1970 - ts) <= maxAgeSeconds, !appId.isEmpty, appId != "__none__" {
                return appId
            }
        }
        let defTs = sharedDefaults.double(forKey: "kaona_recent_host_app_ts")
        if defTs > 0,
           (Date().timeIntervalSince1970 - defTs) <= maxAgeSeconds,
           let defId = sharedDefaults.string(forKey: "kaona_recent_host_app_id"),
           !defId.isEmpty, defId != "__none__" {
            return defId
        }
        return nil
    }

    public static var lastReturnedHostAppId: String? {
        get {
            getSharedKeychainString(forKey: "kaona_last_returned_host_kc")
                ?? sharedDefaults.string(forKey: "kaona_last_returned_host_id")
        }
        set {
            let clean = newValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let clean = clean, !clean.isEmpty {
                setSharedKeychainString(clean, forKey: "kaona_last_returned_host_kc")
                sharedDefaults.set(clean, forKey: "kaona_last_returned_host_id")
            } else {
                setSharedKeychainString(nil, forKey: "kaona_last_returned_host_kc")
                sharedDefaults.removeObject(forKey: "kaona_last_returned_host_id")
            }
        }
    }

    public static var installedHostAppIds: [String] {
        get {
            if let raw = getSharedKeychainString(forKey: "kaona_installed_host_apps_kc"), !raw.isEmpty {
                return raw.split(separator: ",").map(String.init)
            }
            if let arr = sharedDefaults.stringArray(forKey: "kaona_installed_host_apps"), !arr.isEmpty {
                return arr
            }
            return ["discord", "messages", "whatsapp", "claude", "telegram", "messenger", "mail", "slack", "chrome", "chatgpt", "notes"]
        }
        set {
            let joined = newValue.joined(separator: ",")
            sharedDefaults.set(newValue, forKey: "kaona_installed_host_apps")
            setSharedKeychainString(joined, forKey: "kaona_installed_host_apps_kc")
        }
    }

    // MARK: - Idempotent Dictation Injection Delivery (Prevents lost or duplicate insertions)
    public static var pendingInjection: KaonaPendingInjection? {
        get {
            if let data = getSharedKeychainData(forKey: "pending_injection_v2"),
               let payload = try? JSONDecoder().decode(KaonaPendingInjection.self, from: data) {
                if Date().timeIntervalSince1970 - payload.timestamp <= 90.0 {
                    return payload
                }
            }
            if let data = sharedDefaults.data(forKey: "pending_injection_v2_ud"),
               let payload = try? JSONDecoder().decode(KaonaPendingInjection.self, from: data) {
                if Date().timeIntervalSince1970 - payload.timestamp <= 90.0 {
                    return payload
                }
            }
            return nil
        }
        set {
            if let payload = newValue, let data = try? JSONEncoder().encode(payload) {
                setSharedKeychainData(data, forKey: "pending_injection_v2")
                sharedDefaults.set(data, forKey: "pending_injection_v2_ud")
            } else {
                setSharedKeychainData(nil, forKey: "pending_injection_v2")
                sharedDefaults.removeObject(forKey: "pending_injection_v2_ud")
            }
            sharedDefaults.removeObject(forKey: "pending_injected_text")
            setSharedKeychainString(nil, forKey: "pending_injected_text")
        }
    }

    public static func acknowledgeInjection(id: String) {
        if let current = pendingInjection, current.id == id {
            pendingInjection = nil
        }
    }

    // MARK: - App-Context Style Hint & Direct Voice Editing Handshake
    public static var activeHostStyleHint: String {
        get {
            getSharedKeychainString(forKey: "active_host_style_hint")
                ?? sharedDefaults.string(forKey: "active_host_style_hint")
                ?? "personal"
        }
        set {
            sharedDefaults.set(newValue, forKey: "active_host_style_hint")
            setSharedKeychainString(newValue, forKey: "active_host_style_hint")
        }
    }

    public static func resolvedEffectiveStyleProfile() -> KaonaStyleProfile {
        let configured = keyboardSettings.defaultStyleProfile
        guard configured == .auto else { return configured }
        switch activeHostStyleHint {
        case "work_email":
            return .workEmail
        case "formal_vous":
            return .formalVous
        default:
            // Never auto-trigger destructive LLM prompt-rewriting (.aiPrompt) in .auto mode;
            // only apply .aiPrompt when the user explicitly selects it in Settings or Rewrite Studio.
            return .personal
        }
    }

    /// Resolves the active `Kaona ID` synced custom style profile if explicitly selected by the user,
    /// OR automatically matched via `appPatterns` against `activeHostStyleHint` when in `.auto` mode.
    public static func resolvedActiveCustomStyle() -> KaonaSyncedStyleProfile? {
        let styles = syncedStyleProfiles
        guard !styles.isEmpty else { return nil }
        let selectedId = keyboardSettings.selectedCustomStyleId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selectedId.isEmpty {
            return styles.first(where: { $0.id == selectedId })
        }
        guard keyboardSettings.defaultStyleProfile == .auto else { return nil }
        let hint = activeHostStyleHint.lowercased()
        let hintTokens: [String]
        switch hint {
        case "work_email":
            hintTokens = ["mail", "gmail", "outlook", "thunderbird", "spark", "proton"]
        case "ai_prompt":
            hintTokens = ["cursor", "code", "vscode", "claude", "antigravity", "windsurf", "terminal", "warp", "xcode"]
        case "personal":
            hintTokens = ["discord", "whatsapp", "telegram", "messages", "imessage", "messenger", "slack", "signal"]
        default:
            hintTokens = []
        }
        guard !hintTokens.isEmpty else { return nil }
        for style in styles where !style.isBuiltin {
            let pat = style.appPatterns.lowercased()
            guard !pat.isEmpty else { continue }
            if hintTokens.contains(where: { pat.contains($0) }) {
                return style
            }
        }
        return nil
    }

    /// Applies deterministic `0 ms` formatting directives from a custom `Kaona ID` style's `tonePrompt`
    /// (e.g. `sans point` / `no trailing period`, `tout en minuscules` / `all lowercase`, inline `1. ... 2. ...` list splitting).
    public static func applyDeterministicStyleDirectives(
        _ text: String,
        prompt: String,
        autoFormatLists: Bool = false
    ) -> String {
        let out = text
        guard !out.isEmpty else { return out }
        let p = prompt.lowercased()

        // Preserve leading/trailing whitespace envelope around core text
        let leadingCount = out.prefix(while: { $0 == " " }).count
        let trailingCount = out.reversed().prefix(while: { $0 == " " }).count
        let lead = String(repeating: " ", count: leadingCount)
        let trail = out.count > leadingCount ? String(repeating: " ", count: trailingCount) : ""
        var core = out.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return out }

        if autoFormatLists, !core.contains("\n") {
            if let rx = try? NSRegularExpression(pattern: "(?<=\\S)\\s+(?=(?:2|3|4|5)[.)]\\s+)", options: []) {
                let r = NSRange(core.startIndex..<core.endIndex, in: core)
                if rx.firstMatch(in: core, options: [], range: r) != nil && core.contains("1.") {
                    core = rx.stringByReplacingMatches(in: core, options: [], range: r, withTemplate: "\n")
                    if let firstRx = try? NSRegularExpression(pattern: "(?<=[:;.,])\\s+(?=1[.)]\\s+)", options: []) {
                        let r2 = NSRange(core.startIndex..<core.endIndex, in: core)
                        core = firstRx.stringByReplacingMatches(in: core, options: [], range: r2, withTemplate: "\n")
                    }
                }
            }
        }

        let wantsAllLowercase = p.contains("tout en minuscules")
            || p.contains("all lowercase")
            || p.contains("lowercase only")
            || p.contains("entièrement en minuscules")
        let wantsNoInitialCap = p.contains("sans majuscule")
            || p.contains("pas de majuscule")
            || p.contains("no capital")
        if wantsAllLowercase {
            core = core.lowercased()
        } else if wantsNoInitialCap, let first = core.first, first.isUppercase {
            core = first.lowercased() + core.dropFirst()
        }

        let wantsNoPeriod = p.contains("sans point")
            || p.contains("pas de point")
            || p.contains("no trailing period")
            || p.contains("no period")
            || p.contains("without period")
            || p.contains("aucun point")
        if wantsNoPeriod {
            while core.hasSuffix(".") && !core.hasSuffix("...") {
                core.removeLast()
            }
        }

        return "\(lead)\(core)\(trail)"
    }

    public static func armPendingVoiceEdit(targetText: String, conversationContext: String = "") {
        let trimmed = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearPendingVoiceEdit()
            return
        }
        let req = KaonaPendingVoiceEditRequest(
            targetText: String(trimmed.prefix(8000)),
            conversationContext: String(conversationContext.prefix(3000))
        )
        if let data = try? JSONEncoder().encode(req) {
            setSharedKeychainData(data, forKey: "pending_voice_edit_v1")
            sharedDefaults.set(data, forKey: "pending_voice_edit_v1")
        }
    }

    public static func consumePendingVoiceEdit(maxAgeSeconds: TimeInterval = 30.0) -> KaonaPendingVoiceEditRequest? {
        let rawData = getSharedKeychainData(forKey: "pending_voice_edit_v1")
            ?? sharedDefaults.data(forKey: "pending_voice_edit_v1")
        clearPendingVoiceEdit()
        guard let data = rawData,
              let req = try? JSONDecoder().decode(KaonaPendingVoiceEditRequest.self, from: data),
              Date().timeIntervalSince1970 - req.timestamp <= maxAgeSeconds,
              !req.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return req
    }

    public static func clearPendingVoiceEdit() {
        setSharedKeychainData(nil, forKey: "pending_voice_edit_v1")
        sharedDefaults.removeObject(forKey: "pending_voice_edit_v1")
    }

    // MARK: - Fast Leading/Trailing Silence Trimmer for 16kHz PCM (Cuts Upload & ASR Decode Latency by ~45%!)
    public static func trimLeadingAndTrailingSilence(_ samples: [Int16], sampleRate: Int = 16000) -> [Int16] {
        guard samples.count > sampleRate / 2 else { return samples }
        let window = 320 // 20ms @ 16kHz
        let threshold: Float = 210.0 // ~0.0064 normalized amplitude
        let padSamples = sampleRate / 6 // keep 165ms natural breathing pad at boundaries

        var firstVoice = 0
        var idx = 0
        while idx + window < samples.count {
            var sum: Float = 0
            for j in idx..<(idx + window) {
                sum += abs(Float(samples[j]))
            }
            if (sum / Float(window)) >= threshold {
                firstVoice = max(0, idx - padSamples)
                break
            }
            idx += window
        }

        var lastVoice = samples.count - 1
        var rIdx = samples.count - window
        while rIdx >= firstVoice {
            var sum: Float = 0
            for j in rIdx..<(rIdx + window) {
                sum += abs(Float(samples[j]))
            }
            if (sum / Float(window)) >= threshold {
                lastVoice = min(samples.count - 1, rIdx + window + padSamples)
                break
            }
            rIdx -= window
        }

        guard lastVoice > firstVoice + (sampleRate / 5) else { return samples }
        return Array(samples[firstVoice...lastVoice])
    }

    // MARK: - Hallucination & On-Device Text Cleanup Rules
    private static let subtitleHallucinationRegexes: [NSRegularExpression] = {
        let patterns = [
            "(?i)\\bClosed\\s+Caption(?:ing|s|ed)?(?:\\s*,?\\s*(?:Closed\\s+Caption(?:ing|s|ed)?|Inc\\.?|Ltd\\.?|Corp\\.?))*[.,!?\\s]*",
            "(?i)\\b(?:Subtitles?|Captions?|Captioned|Transcribed)\\s+(?:by|par)\\s+[^.!?\\n]{2,50}[.,!?\\s]*",
            "(?i)\\bSous-titr(?:es?|age)s?\\s+(?:réalisés?|de|par|fait\\s+par|Société|Canada|Radio-Canada|Société\\s+Radio-Canada|France\\s+Télévisions|TV5\\s*Monde|ARTE|M6|TF1|ST['’]?\\s*\\d+|Vision\\s+Globale|CNST|france\\.tv|français|FR)(?:\\s+(?:par\\s+)?(?:la\\s+)?(?:communauté\\s+d['’]Amara\\.org|Radio-Canada|Société\\s+Radio-Canada|Canada|France\\s+Télévisions|TV5\\s*Monde|ARTE|M6|TF1|les\\s+téléspectateurs))?[.,!?\\s]*",
            "(?i)(?:^|(?<=[.!?]\\s))(?:Société\\s+)?Radio-Canada\\s*[.,!?]*\\s*",
            "(?i)\\bMerci\\s+d['’]avoir\\s+regardé(?:\\s+cette\\s+vidéo)?[.,!?\\s]*",
            "(?i)\\bThank(?:s|\\s+you)\\s+for\\s+watching(?:\\s+this\\s+video)?[.,!?\\s]*",
            "(?i)\\bAmara\\.org[.,!?\\s]*"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    private static let explicitQuestionRegexes: [NSRegularExpression] = {
        let patterns = [
            "(?i)^(?:est-ce\\s+que|qu['’]est-ce|comment\\s+(?:est-ce|ça|ca|on|tu|vous|il|elle|ils|elles|faire|peut|se|vas?|allez)|pourquoi\\s+(?:est-ce|ça|ca|on|tu|vous|il|elle|ne|pas)|combien\\s+(?:de|d['’]|ça|ca|coûte|vaut|y)|où\\s+(?:est|sont|va|vas|allez|peut|se\\s+trouve)|quel(?:le)?s?\\s+(?:est|sont|heure|jour)|peux-tu|pourrais-tu|peut-on|veux-tu|voulez-vous|auriez-vous|as-tu|avez-vous|dois-je|faut-il)\\b",
            "(?i)^(?:what\\s+(?:is|are|do|does|did|should|can)|why\\s+(?:is|are|do|does|did)|how\\s+(?:do|does|did|can|could|much|many|is|are)|can\\s+you|could\\s+you|would\\s+you|should\\s+we|is\\s+there|are\\s+there)\\b",
            "(?i)(?:,\\s*non|n['’]est-ce\\s+pas|ou\\s+pas|ou\\s+quoi|tu\\s+penses|tu\\s+vois|right)\\s*[.!?]*$"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    public static func stripSubtitleHallucinations(_ text: String) -> String {
        var out = text
        for regex in subtitleHallucinationRegexes {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: " ")
        }
        if let multiSpace = try? NSRegularExpression(pattern: " {2,}", options: []) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = multiSpace.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: " ")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isSyntacticQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        for rx in explicitQuestionRegexes {
            if rx.firstMatch(in: trimmed, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }

    public static func applyLocalKaonaRules(
        rawText: String,
        beforeText: String? = nil,
        afterText: String? = nil
    ) -> String {
        var out = stripSubtitleHallucinations(rawText)
        if out.isEmpty { return "" }

        let loweredClean = out.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        for snip in customSnippets {
            let trig = snip.trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trig.isEmpty && !snip.expansion.isEmpty {
                if loweredClean == trig || loweredClean == "insère \(trig)" || loweredClean == "insérer \(trig)" || loweredClean == "colle \(trig)" {
                    return snip.expansion
                }
            }
        }

        let replacements: [(String, String)] = [
            ("(?i)(?:^|\\b)(?:e+u+h+|h+e+u+|h+u+m+|h+m+m+|u+h+|u+m+|e+r+m+|b+a+h+|b+e+n+)(?:\\b|(?=\\.))[,\\s.…]*", " "),
            ("(?i)^(?:bon bah|bon ben)[,\\s.…]+", ""),
            ("(?i),?\\s+\\bquoi(?=\\s*[.!?])", ""),
            ("\\.{2,}|…+", " "),
            ("(?i)\\b(dans|sur|vers|avec|pour|chez|sous|depuis)\\s+[^.,;!?\\n]{1,50}?[,\\s.…]+(?:non\\s+attends|attends\\s+non|enfin\\s+non|euh\\s+non|ah\\s+non|non\\s+pardon|euh\\s+pardon)(?:\\s+plutôt(?!\\s+qu(?:e\\b|['’])))?\\s+(?=(?:dans|sur|vers|avec|pour|chez|sous|depuis)\\b)", ""),
            ("(?i)\\bde\\s+du\\b", "du"),
            ("(?i)\\bde\\s+des\\b", "des"),
            ("(?i)\\ble\\s+la\\b", "la"),
            ("(?i)\\bla\\s+le\\b", "le"),
            ("(?i)\\bun\\s+une\\b", "une"),
            ("(?i)\\bune\\s+un\\b", "un"),
            ("(?i)\\bsi\\s+il\\b", "s'il"),
            ("(?i)\\bsi\\s+ils\\b", "s'ils"),
            ("(?i)\\btu\\s+peux\\s+tu\\s+peux\\b", "tu peux"),
            ("(?i)\\bil\\s+y\\s+a\\s+il\\s+y\\s+a\\b", "il y a"),
            ("(?i)\\bc['’]est\\s+c['’]est\\b", "c'est"),
            ("(?i)\\bje\\s+suis\\s+je\\s+suis\\b", "je suis"),
            ("(?i)\\b(\\w{2,})\\s+\\1\\b", "$1"),
            ("(?i)\\b((?:\\S+\\s+){2,11}\\S+)(?:[,\\s]+\\1)+\\b", "$1"),
            ("(?i)\\b(?:Kaonaya|Kaonaia|Kaonaïa|Kahonaya|Kahonaia|Konaya|Konaia|Caonaya|Caonaia|Kaonayah|(?:Kaona|Kona|Kahona|Chaona)[,\\s-]+(?:ya|ïa|ia|ja))\\b", "Kaonaya"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Speech|Speach|Spitch)\\b", "Kaona Speech"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Flow|Flot)\\b", "Kaona Flow"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Sample|Samples)\\b", "Kaona Sample"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Player)\\b", "Kaona Player"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Lens)\\b", "Kaona Lens"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Files)\\b", "Kaona Files"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Frame)\\b", "Kaona Frame"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Wheel)\\b", "Kaona Wheel"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Studio)\\b", "Kaona Studio"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Darkroom)\\b", "Kaona Darkroom"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Capture)\\b", "Kaona Capture"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Video|Vidéo)\\b", "Kaona Video"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:OS)\\b", "Kaona OS"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Trail)\\b", "Kaona Trail"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Sun)\\b", "Kaona Sun"),
            ("(?i)\\b(?:Kona|Carina|Kahona)\\b", "Kaona"),
            ("(?i)(?<![/\\._\\-\\w])(?:Upwind|Up\\s+Wind|Eupwind|Opwind|Appwind)\\s+Studio(?![.\\-_\\w])", "Uppwind Studio"),
            ("(?i)(?<![/\\._\\-\\w])(?:Upwind|Up\\s+Wind|Eupwind|Opwind|Appwind)\\s+Link(?![.\\-_\\w])", "Uppwind Link"),
            ("(?i)(?<![/\\._\\-\\w])(?:Upwind|Up\\s+Wind|Eupwind|Opwind|Appwind)\\s+OS(?![.\\-_\\w])", "Uppwind OS"),
            ("(?i)(?<![/\\._\\-\\w])(?:Upwind|Up\\s+Wind|Eupwind|Opwind|Appwind)(?![.\\-_\\w])", "Uppwind"),
            ("(?i)\\b(?:Cloud\\s+Code|Claude\\s+Code)\\b", "Claude Code"),
            ("(?i)\\b(?:Work\\s+tree|Worktree)\\b", "Worktree"),
            ("(?i)\\b(?:anti-gravité|anti-gravity|anti\\s+gravity)\\b", "Antigravity"),
            ("(?i)\\b(?:Dynamic\\s+Island|Dynamique\\s+Island)\\b", "Dynamic Island"),
            ("(?i)\\b(?:Pokemon|Pokémon)\\s+Go\\b", "Pokémon GO"),
            ("(?i)\\bPokemon\\b", "Pokémon"),
            ("(?i)\\b(?:Pogo\\s*Sphere|Pogosphère)\\b", "Pogosphere"),
            ("(?i)\\bV[-\\s]Jewels\\b", "/visuals"),
            ("(?i)\\b(?:x\\s*code|ex\\s*code)\\b", "Xcode"),
            ("\\s{2,}", " "),
            ("\\s+([,.])", "$1"),
        ]

        for (pattern, repl) in replacements {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: repl)
            }
        }

        let sortedDict = customDictionary.sorted { $0.word.count > $1.word.count }
        for item in sortedDict {
            let w = item.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let rep = item.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !w.isEmpty else { continue }
            let target = rep.isEmpty ? w : rep
            let escaped = NSRegularExpression.escapedPattern(for: w)
            let boundaryPattern = w.contains(".")
                ? "(?i)(?<![/\\\\_\\-\\w])\(escaped)(?![_\\-\\w])"
                : "(?i)(?<![/\\\\._\\-\\w])\(escaped)(?![.\\-_\\w])"
            if let regex = try? NSRegularExpression(pattern: boundaryPattern, options: []) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: target)
            }
        }

        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { return "" }

        let explicitQ = isSyntacticQuestion(out)
        if explicitQ && !out.hasSuffix("?") {
            while let last = out.last, ".!,:; ".contains(last) {
                out.removeLast()
            }
            out.append(" ?")
        }

        let firstTok = out.split(separator: " ").first.map(String.init) ?? ""
        let firstIsDomainOrUrl = firstTok.contains(".") || firstTok.lowercased().hasPrefix("http") || firstTok.hasPrefix("/")
        if !firstIsDomainOrUrl, let first = out.first, first.isLowercase {
            out = first.uppercased() + out.dropFirst()
        }

        // No full stop is added at the end of a dictation any more (29/11): in a search field, a message
        // or a list it was always one more character to delete. A period the speech engine or the user
        // dictated ("point") is kept; "sans point" removal below is unchanged.

        var leadSpace = ""
        if let b = beforeText, !b.isEmpty {
            let endsWithSpace = b.last?.isWhitespace == true
            let trimmedB = b.trimmingCharacters(in: .whitespaces)
            if let lastChar = trimmedB.last, !"\n\r([{'’\"/".contains(lastChar) {
                leadSpace = endsWithSpace ? "" : " "
                if ",;:".contains(lastChar) || lastChar.isLetter || lastChar.isNumber {
                    let firstWord = out.split(separator: " ").first.map(String.init) ?? ""
                    let cleanFirstWord = firstWord.trimmingCharacters(in: .punctuationCharacters).lowercased()
                    let properNouns: Set<String> = [
                        "kaona", "kaonaya", "uppwind", "antigravity", "claude",
                        "pokémon", "pokemon", "pogosphere",
                        "xcode", "iphone", "ipad", "airpods",
                        "macos", "windows", "worktree", "tailscale"
                    ]
                    let customProper = Set(
                        customDictionary.compactMap { entry -> String? in
                            let t = entry.replacement.isEmpty ? entry.word : entry.replacement
                            guard let f = t.first, f.isUppercase else { return nil }
                            return t.split(separator: " ").first.map { String($0).lowercased() }
                        }
                    )
                    if !firstIsDomainOrUrl && !properNouns.contains(cleanFirstWord) && !customProper.contains(cleanFirstWord),
                       let first = out.first, first.isUppercase {
                        out = first.lowercased() + out.dropFirst()
                    }
                }
            }
        }

        var trailSpace = ""
        if let a = afterText, let firstAfter = a.first {
            if !firstAfter.isWhitespace && !".!,?;:)]}".contains(firstAfter) {
                trailSpace = " "
            }
        }

        return "\(leadSpace)\(out)\(trailSpace)"
    }

    /// Ultra-fast formatter used during real-time live field dictation (`liveFieldStreamingDictation`):
    /// normalizes Kaona proper nouns and custom dictionary words,
    /// while intentionally NOT adding a premature trailing period `.` mid-sentence while the user is still speaking.
    public static func formatLiveStreamingPartial(
        rawText: String,
        shouldCapFirst: Bool
    ) -> String {
        var out = stripSubtitleHallucinations(rawText)
        if out.isEmpty { return "" }

        let fastLiveReplacements: [(String, String)] = [
            ("(?i)\\b(?:Kaonaya|Kaonaia|Kaonaïa|Kahonaya|Kahonaia|Konaya|Konaia|Caonaya|Caonaia|Kaonayah|(?:Kaona|Kona|Kahona|Chaona)[,\\s-]+(?:ya|ïa|ia|ja))\\b", "Kaonaya"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Speech|Speach|Spitch)\\b", "Kaona Speech"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:Flow|Flot)\\b", "Kaona Flow"),
            ("(?i)\\b(?:Kona|Carina|Kahona|Kaona)\\s+(?:OS)\\b", "Kaona OS"),
            ("(?i)\\b(?:Kona|Carina|Kahona)\\b", "Kaona"),
            ("(?i)(?<![/\\._\\-\\w])(?:Upwind|Up\\s+Wind|Eupwind|Opwind|Appwind)(?![.\\-_\\w])", "Uppwind"),
            ("(?i)\\b(?:Cloud\\s+Code|Claude\\s+Code)\\b", "Claude Code"),
            ("(?i)\\b(?:anti-gravité|anti-gravity|anti\\s+gravity)\\b", "Antigravity"),
            ("(?i)\\b(?:Pokemon|Pokémon)\\s+Go\\b", "Pokémon GO"),
            ("(?i)\\bPokemon\\b", "Pokémon"),
            ("(?i)\\b(?:Pogo\\s*Sphere|Pogosphère)\\b", "Pogosphere"),
            ("\\s{2,}", " ")
        ]

        for (pattern, repl) in fastLiveReplacements {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: repl)
            }
        }

        let sortedDict = customDictionary.sorted { $0.word.count > $1.word.count }
        for item in sortedDict {
            let w = item.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let rep = item.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !w.isEmpty else { continue }
            let target = rep.isEmpty ? w : rep
            let escaped = NSRegularExpression.escapedPattern(for: w)
            let boundaryPattern = w.contains(".")
                ? "(?i)(?<![/\\\\_\\-\\w])\(escaped)(?![_\\-\\w])"
                : "(?i)(?<![/\\\\._\\-\\w])\(escaped)(?![.\\-_\\w])"
            if let regex = try? NSRegularExpression(pattern: boundaryPattern, options: []) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: target)
            }
        }

        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { return "" }

        let firstTok = out.split(separator: " ").first.map(String.init) ?? ""
        let firstIsDomainOrUrl = firstTok.contains(".") || firstTok.lowercased().hasPrefix("http") || firstTok.hasPrefix("/")
        if shouldCapFirst {
            if !firstIsDomainOrUrl, let first = out.first, first.isLowercase {
                out = first.uppercased() + out.dropFirst()
            }
        } else {
            let cleanFirstWord = firstTok.trimmingCharacters(in: .punctuationCharacters).lowercased()
            let properNouns: Set<String> = [
                "kaona", "kaonaya", "uppwind", "antigravity", "claude",
                "pokémon", "pokemon", "pogosphere",
                "xcode", "iphone", "ipad", "airpods",
                "macos", "windows", "worktree", "tailscale"
            ]
            let customProper = Set(
                customDictionary.compactMap { entry -> String? in
                    let t = entry.replacement.isEmpty ? entry.word : entry.replacement
                    guard let f = t.first, f.isUppercase else { return nil }
                    return t.split(separator: " ").first.map { String($0).lowercased() }
                }
            )
            if !firstIsDomainOrUrl && !properNouns.contains(cleanFirstWord) && !customProper.contains(cleanFirstWord),
               let first = out.first, first.isUppercase {
                out = first.lowercased() + out.dropFirst()
            }
        }
        return out
    }

    // MARK: - Post-Dictation Auto-Learn Observer (Proper Nouns & URLs on iOS)
    private static func cleanDictToken(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n.,!?;:()[]{}\"'«»“”"))
        let low = t.lowercased()
        if low.hasPrefix("https://") {
            t = String(t.dropFirst(8))
        } else if low.hasPrefix("http://") {
            t = String(t.dropFirst(7))
        }
        if let slashIdx = t.firstIndex(of: "/"), t[..<slashIdx].contains(".") {
            t = String(t[..<slashIdx])
        }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
    }

    private static func levenshteinRatio(_ a: String, _ b: String) -> Double {
        let s1 = Array(a.lowercased())
        let s2 = Array(b.lowercased())
        if s1 == s2 { return 1.0 }
        let m = s1.count
        let n = s2.count
        if m == 0 || n == 0 { return 0.0 }
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = (s1[i - 1] == s2[j - 1]) ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        let maxLen = Double(max(m, n))
        return max(0.0, 1.0 - (Double(prev[n]) / maxLen))
    }

    private static func isOrdinaryFrenchInflection(_ orig: String, _ corr: String) -> Bool {
        // Only treat pure lowercase words without dots as potential French plural/verb inflections
        if orig.contains(".") || corr.contains(".") { return false }
        if orig.contains(where: { $0.isUppercase }) || corr.contains(where: { $0.isUppercase }) {
            return false
        }
        let a = orig.lowercased()
        let b = corr.lowercased()
        let pairs: [(String, String)] = [
            ("", "s"), ("", "x"), ("", "e"), ("", "es"), ("", "nt"),
            ("é", "er"), ("é", "ée"), ("é", "és"), ("é", "ées"), ("er", "ez")
        ]
        for (sa, sb) in pairs {
            if a + sb == b && sa.isEmpty { return true }
            if b + sb == a && sa.isEmpty { return true }
            if !sa.isEmpty {
                if a.hasSuffix(sa) && String(a.dropLast(sa.count)) + sb == b { return true }
                if b.hasSuffix(sa) && String(b.dropLast(sa.count)) + sb == a { return true }
            }
        }
        return false
    }

    public static func detectPostDictationCorrection(
        injectedText: String,
        currentText: String
    ) -> KaonaAutoLearnCandidate? {
        let origTokens = injectedText
            .split(whereSeparator: { $0.isWhitespace })
            .map { cleanDictToken(String($0)) }
            .filter { !$0.isEmpty }
        let currTokens = currentText
            .split(whereSeparator: { $0.isWhitespace })
            .map { cleanDictToken(String($0)) }
            .filter { !$0.isEmpty }

        guard !origTokens.isEmpty, !currTokens.isEmpty, origTokens != currTokens else {
            return nil
        }

        var p = 0
        while p < origTokens.count && p < currTokens.count && origTokens[p] == currTokens[p] {
            p += 1
        }
        var s = 0
        while s < (origTokens.count - p)
            && s < (currTokens.count - p)
            && origTokens[origTokens.count - 1 - s] == currTokens[currTokens.count - 1 - s] {
            s += 1
        }

        let origMid = Array(origTokens[p..<(origTokens.count - s)])
        let currMid = Array(currTokens[p..<(currTokens.count - s)])
        guard !origMid.isEmpty, !currMid.isEmpty, currMid.count <= 2 else {
            return nil
        }

        let corr = currMid.joined(separator: " ")
        let maxOrigWords = (corr.contains(".") && currMid.count == 1) ? 4 : 2
        guard origMid.count <= maxOrigWords else { return nil }
        let orig = origMid.joined(separator: " ")

        guard orig.count >= 3, corr.count >= 3, orig.count <= 64, corr.count <= 64, orig != corr else {
            return nil
        }

        // Prevent mid-backspacing intermediate fragments (e.g. `docs.exam` while editing `docs.exampel.fr`)
        if orig.lowercased().hasPrefix(corr.lowercased()) && corr.count < orig.count {
            return nil
        }
        if orig.contains(".") || corr.contains(".") {
            // Dotted domain candidate must have a complete >= 2-letter TLD (`.fr`, `.com`, `.io`, etc.)
            let parts = corr.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2,
                  let tld = parts.last,
                  tld.count >= 2,
                  tld.count <= 10,
                  tld.allSatisfy({ $0.isLetter }) else {
                return nil
            }
        }

        if isOrdinaryFrenchInflection(orig, corr) {
            return nil
        }

        let ratio = levenshteinRatio(orig.replacingOccurrences(of: " point ", with: "."), corr)
        guard ratio >= 0.48 else { return nil }

        // Skip if already present with identical replacement in customDictionary
        if customDictionary.contains(where: {
            $0.word.caseInsensitiveCompare(orig) == .orderedSame && $0.replacement == corr
        }) {
            return nil
        }

        return KaonaAutoLearnCandidate(original: orig, corrected: corr)
    }

    public static func addLearnedDictionaryEntry(original: String, corrected: String) {
        let w = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !r.isEmpty else { return }

        var list = customDictionary
        if let idx = list.firstIndex(where: { $0.word.caseInsensitiveCompare(w) == .orderedSame }) {
            list[idx].word = w
            list[idx].replacement = r
        } else {
            list.insert(KaonaDictEntry(word: w, replacement: r), at: 0)
        }
        customDictionary = list

        // Queue outgoing Kaona ID mutation in Shared Keychain (and mirror to UserDefaults) so App/Daemon pushes it to PC/Mac on sync
        let normalizedKey = w.lowercased()
        let itemId = Insecure.SHA1.hash(data: Data(normalizedKey.utf8)).map { String(format: "%02x", $0) }.joined()
        let payloadObj: [String: Any] = [
            "word": w,
            "replacement": r,
            "category": w.contains(".") || r.contains(".") ? "url" : "general",
            "source": "ios_auto_learn",
            "is_auto_learned": true,
            "is_active": 1
        ]
        let payloadJson = (try? JSONSerialization.data(withJSONObject: payloadObj)).flatMap { String(data: $0, encoding: .utf8) }
        struct LocalPendingMutation: Codable {
            var kind: String
            var itemId: String
            var jsonPayload: String?
            var deleted: Bool
            var atMs: Int64
        }
        var queue: [LocalPendingMutation] = []
        let existingData = getSharedKeychainData(forKey: "kaona_id_pending_mutations")
            ?? sharedDefaults.data(forKey: "kaona_id_pending_mutations")
        if let existingData = existingData,
           let decoded = try? JSONDecoder().decode([LocalPendingMutation].self, from: existingData) {
            queue = decoded.filter { !($0.kind == "dictionary" && $0.itemId == itemId) }
        }
        queue.append(
            LocalPendingMutation(
                kind: "dictionary",
                itemId: itemId,
                jsonPayload: payloadJson,
                deleted: false,
                atMs: Int64(Date().timeIntervalSince1970 * 1000.0)
            )
        )
        if let encodedQueue = try? JSONEncoder().encode(Array(queue.suffix(400))) {
            sharedDefaults.set(encodedQueue, forKey: "kaona_id_pending_mutations")
            setSharedKeychainData(encodedQueue, forKey: "kaona_id_pending_mutations")
        }
        postDarwinNotification(darwinSettingsChanged)
    }

    public static func postDarwinNotification(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    #if KAONA_MAIN_APP
    /// Configures `.playAndRecord` while preserving 100% Hi-Fi stereo Bluetooth `A2DP` output
    /// (preventing muffled `HFP / SCO` mono call audio on Twitch PiP, YouTube, Spotify, Music)
    /// unless the user explicitly opted into `useBluetoothMicHFP`.
    public static func configureHiFiPlayAndRecordSession(
        mode: AVAudioSession.Mode = .default,
        useBluetoothMicHFP: Bool = KaonaSharedConfig.keyboardSettings.useBluetoothMicHFP
    ) throws {
        let session = AVAudioSession.sharedInstance()
        var opts: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers]
        if useBluetoothMicHFP {
            opts.insert(.allowBluetoothHFP)
        }
        try session.setCategory(.playAndRecord, mode: mode, options: opts)
        try session.setActive(true)

        if !useBluetoothMicHFP {
            let hasWiredMic = session.availableInputs?.contains(where: {
                $0.portType == .headsetMic || $0.portType == .usbAudio
            }) ?? false
            if !hasWiredMic,
               let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
               session.preferredInput?.uid != builtInMic.uid {
                try? session.setPreferredInput(builtInMic)
            }
        } else if session.preferredInput != nil {
            try? session.setPreferredInput(nil)
        }
    }
    #endif
}

/// Signature HMAC-SHA256 des requêtes vers la passerelle mobile du PC.
/// Doit rester identique à `engine/mobile_signing.py` (mêmes vecteurs de test :
/// `engine/tests/vectors/gateway_v3.json`).
/// À appeler juste avant l'envoi, après avoir fixé `httpMethod` et `httpBody`,
/// avec le chemin littéral de la route (ex. "/api/mobile/agent") ; une fois par tentative.
/// Le nonce renvoyé sert ensuite à `verifyResponse` pour lier la réponse à cette requête.
///
/// - Appairage v3 (`KaonaSharedConfig.hasV3Pairing`) : KAONA-HMAC-V2 avec `X-Kaona-Device` et le
///   secret de l'appareil ; la passerelle est jointe en HTTPS épinglé (`KaonaNetworkGate`).
/// - Sinon, appairage v1 (psk) : KAONA-HMAC-V1, inchangé.
public enum KaonaGatewaySigner {
    public static let version = "KAONA-HMAC-V1"
    public static let versionV2 = "KAONA-HMAC-V2"
    public static let responseVersionV1 = "KAONA-HMAC-V1-RESP"
    public static let responseVersionV2 = "KAONA-HMAC-V2-RESP"
    public static let responseSignatureHeader = "X-Kaona-Response-Signature"

    private static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func hmacHex(secret: String, message: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(secret.utf8)))
        return hex(mac)
    }

    private static func sha256Hex(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    public static func signature(secret: String, method: String, path: String, timestamp: String, nonce: String, body: Data) -> String {
        let canonical = [version, method.uppercased(), path, timestamp, nonce, sha256Hex(body)].joined(separator: "\n")
        return hmacHex(secret: secret, message: canonical)
    }

    /// KAONA-HMAC-V2 (appairage v3) : comme la v1, avec l'identifiant de l'appareil en 2e ligne.
    public static func signatureV2(secret: String, deviceId: String, method: String, path: String, timestamp: String, nonce: String, body: Data) -> String {
        let canonical = [versionV2, deviceId, method.uppercased(), path, timestamp, nonce, sha256Hex(body)].joined(separator: "\n")
        return hmacHex(secret: secret, message: canonical)
    }

    /// Signature attendue d'une réponse : KAONA-HMAC-V2-RESP si `deviceId` est donné, sinon V1-RESP.
    public static func responseSignature(secret: String, deviceId: String?, nonce: String, status: Int, body: Data) -> String {
        var parts: [String] = []
        if let deviceId = deviceId, !deviceId.isEmpty {
            parts = [responseVersionV2, deviceId]
        } else {
            parts = [responseVersionV1]
        }
        parts += [nonce, String(status), sha256Hex(body)]
        return hmacHex(secret: secret, message: parts.joined(separator: "\n"))
    }

    /// Comparaison en temps constant de deux chaînes hexadécimales (après mise en minuscules).
    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.lowercased().utf8)
        let y = Array(b.lowercased().utf8)
        guard x.count == y.count, !x.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count {
            diff |= x[i] ^ y[i]
        }
        return diff == 0
    }

    /// Signe la requête et renvoie le nonce utilisé, ou nil si aucun secret n'est enregistré
    /// (requête envoyée sans signature, comme avant).
    @discardableResult
    public static func sign(_ request: inout URLRequest, path: String) -> String? {
        let timestamp = String(Int(Date().timeIntervalSince1970))
        var random = [UInt8](repeating: 0, count: 16)
        let method = (request.httpMethod ?? "GET").uppercased()
        let body = request.httpBody ?? Data()

        if KaonaSharedConfig.hasV3Pairing {
            let deviceId = KaonaSharedConfig.gatewayDeviceId
            let secret = KaonaSharedConfig.gatewayDeviceSecret
            guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { return nil }
            let nonce = hex(random)
            let sig = signatureV2(secret: secret, deviceId: deviceId, method: method, path: path, timestamp: timestamp, nonce: nonce, body: body)
            request.setValue(nil, forHTTPHeaderField: "X-Kaona-Mobile-Token")
            request.setValue(deviceId, forHTTPHeaderField: "X-Kaona-Device")
            request.setValue(timestamp, forHTTPHeaderField: "X-Kaona-Timestamp")
            request.setValue(nonce, forHTTPHeaderField: "X-Kaona-Nonce")
            request.setValue(sig, forHTTPHeaderField: "X-Kaona-Signature")
            return nonce
        }

        let secret = KaonaSharedConfig.mobileEngineToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { return nil }
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { return nil }
        let nonce = hex(random)
        let sig = signature(secret: secret, method: method, path: path, timestamp: timestamp, nonce: nonce, body: body)
        request.setValue(nil, forHTTPHeaderField: "X-Kaona-Mobile-Token")
        request.setValue(nil, forHTTPHeaderField: "X-Kaona-Device")
        request.setValue(timestamp, forHTTPHeaderField: "X-Kaona-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-Kaona-Nonce")
        request.setValue(sig, forHTTPHeaderField: "X-Kaona-Signature")
        return nonce
    }

    /// Vérifie `X-Kaona-Response-Signature` avant d'utiliser le contenu d'une réponse.
    /// - Réponse non 2xx : renvoie true (elle n'est pas signée ; ne la lire que pour le motif).
    /// - Appairage v3 : la signature est obligatoire ; absente, fausse ou sans nonce -> false.
    /// - Appairage v1 : vérifiée si l'en-tête est présent (fausse -> false) ; absente -> true
    ///   (PC ancien, HTTP non protégé de toute façon).
    public static func verifyResponse(_ response: URLResponse?, data: Data, nonce: String?) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        guard (200...299).contains(http.statusCode) else { return true }
        let got = (http.value(forHTTPHeaderField: responseSignatureHeader) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if KaonaSharedConfig.hasV3Pairing {
            guard let nonce = nonce, !nonce.isEmpty, !got.isEmpty else { return false }
            let expected = responseSignature(
                secret: KaonaSharedConfig.gatewayDeviceSecret,
                deviceId: KaonaSharedConfig.gatewayDeviceId,
                nonce: nonce,
                status: http.statusCode,
                body: data
            )
            return constantTimeEquals(expected, got)
        }

        if got.isEmpty { return true }
        let secret = KaonaSharedConfig.mobileEngineToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let nonce = nonce, !nonce.isEmpty, !secret.isEmpty else { return false }
        let expected = responseSignature(secret: secret, deviceId: nil, nonce: nonce, status: http.statusCode, body: data)
        return constantTimeEquals(expected, got)
    }

    /// 401 `unknown_device` (appareil révoqué sur le PC) ou `pairing_upgrade_required` reçu en HTTPS :
    /// oublie l'appairage v3 local et renvoie le texte `detail` du PC (« réappaire ce téléphone »).
    /// Ignoré en HTTP clair, où ce refus pourrait être forgé. Renvoie nil dans tous les autres cas.
    @discardableResult
    public static func handlePairingRejection(_ response: URLResponse?, data: Data) -> String? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 401,
              http.url?.scheme?.lowercased() == "https",
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reason = json["reason"] as? String,
              reason == "unknown_device" || reason == "pairing_upgrade_required" else {
            return nil
        }
        KaonaSharedConfig.clearV3Pairing()
        let detail = ((json["detail"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "Réappaire ce téléphone depuis le PC." : detail
    }
}

/// Appairage v3 : lien `kaonaspeech://pair?v=3&host=&port=&fp=&pc=` puis inscription
/// unique `POST https://host:port/api/mobile/v3/enroll` avec le code affiché sur le PC, en TLS
/// épinglé sur `fp`. Voir `engine/mobile_gateway.py` (enroll) et `engine/gateway_tls.py`.
public enum KaonaGatewayPairingV3 {
    public static let enrollPath = "/api/mobile/v3/enroll"
    // Pas de port par défaut : il vient toujours du lien (`port=`) puis de la réponse d'inscription.

    public struct Link: Identifiable, Equatable {
        public let id = UUID()
        public let host: String
        public let port: Int
        public let fingerprint: String
        public let pcName: String
    }

    public struct Enrollment {
        public let deviceId: String
        public let secret: String
        public let pcName: String
        public let fingerprint: String
        public let port: Int
        public let tailscaleHosts: [String]
    }

    /// Échec de l'inscription ; `message` est prêt à afficher (souvent le `detail` du PC).
    public struct EnrollError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func isValidFingerprint(_ s: String) -> Bool {
        s.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    public static func isValidDeviceId(_ s: String) -> Bool {
        s.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil
    }

    /// Nombre de groupes de 4 caractères de l'empreinte courte affichée par le PC.
    public static let fingerprintGroups = 4

    /// Groupe demandé à l'utilisateur, tiré au hasard une fois par feuille.
    public static func randomFingerprintGroup() -> Int {
        Int.random(in: 0..<fingerprintGroups)
    }

    /// Vrai si `typed` (4 caractères hexadécimaux ASCII, casse et espaces ignorés) est
    /// le groupe `group` (0 à 3) de l'empreinte courte de `fingerprint`, telle que le PC l'affiche.
    /// L'app n'a pas de lecteur de QR Code intégré : un lien v3 peut venir d'une autre app ou d'une
    /// page web. L'utilisateur recopie depuis l'écran du PC un morceau que la feuille n'affiche pas.
    public static func fingerprintGroupMatches(_ fingerprint: String, group: Int, typed: String) -> Bool {
        let fp = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidFingerprint(fp), (0..<fingerprintGroups).contains(group) else { return false }
        let clean = String(typed.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }).uppercased()
        guard clean.range(of: "^[0-9A-F]{4}$", options: .regularExpression) != nil else { return false }
        let chars = Array(fp.uppercased())
        let expected = String(chars[(group * 4)..<(group * 4 + 4)])
        return expected == clean
    }

    /// 16 premiers caractères en majuscules, groupés par 4 : `AB12 CD34 EF56 7890`.
    public static func shortFingerprint(_ fp: String) -> String {
        let head = Array(fp.uppercased().prefix(16))
        return stride(from: 0, to: head.count, by: 4)
            .map { String(head[$0..<min($0 + 4, head.count)]) }
            .joined(separator: " ")
    }

    /// Hôte fait seulement de lettres, chiffres, points et tirets (pas de `/`, `@`, `:`).
    public static func hasSafeHostCharacters(_ host: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return !host.isEmpty && host.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Réseau local privé ou VPN maillé (mêmes règles que le lien v2).
    public static func isPrivateOrTailscaleHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.isEmpty { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".ts.net") { return true }

        let parts = host.split(separator: ".")
        if parts.count == 4,
           let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]), let d = Int(parts[3]),
           (0...255).contains(a), (0...255).contains(b), (0...255).contains(c), (0...255).contains(d) {
            if a == 10 { return true } // 10.0.0.0/8
            if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12
            if a == 192 && b == 168 { return true } // 192.168.0.0/16
            if a == 127 { return true } // 127.0.0.0/8
            if a == 169 && b == 254 { return true } // 169.254.0.0/16
            if a == 100 && (64...127).contains(b) { return true } // CGNAT 100.64.0.0/10
            return false
        }
        return false
    }

    /// Lit les paramètres d'un lien v3 (`v=3` déjà vérifié par l'appelant). Clé dupliquée : la
    /// première valeur compte. Renvoie nil si un champ est absent ou invalide.
    public static func parseLink(_ q: [String: String]) -> Link? {
        guard q["v"] == "3",
              let host = q["host"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              hasSafeHostCharacters(host), isPrivateOrTailscaleHost(host),
              let portRaw = q["port"], let portNum = Int(portRaw), (1...65535).contains(portNum),
              let fpRaw = q["fp"] else {
            return nil
        }
        let fp = fpRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidFingerprint(fp) else { return nil }
        let pc = (q["pc"] ?? q["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Link(host: host, port: portNum, fingerprint: fp, pcName: pc.isEmpty ? "PC" : String(pc.prefix(80)))
    }

    public static func baseURL(host: String, port: Int) -> String {
        "https://\(host):\(port)"
    }

    /// Inscription : envoie le code (chiffres seulement) en TLS épinglé sur `link.fingerprint`.
    /// Ne modifie aucun réglage : l'appelant enregistre le résultat avec `apply`.
    public static func enroll(link: Link, code: String, deviceName: String, isFr: Bool) async throws -> Enrollment {
        let digits = code.filter { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else {
            throw EnrollError(message: isFr ? "Saisis le code affiché sur le PC." : "Enter the code shown on the PC.")
        }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = link.host
        comps.port = link.port
        comps.path = enrollPath
        guard let url = comps.url else {
            throw EnrollError(message: isFr ? "Adresse du PC invalide." : "Invalid PC address.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "code": digits,
            "device_name": String(deviceName.prefix(60)),
            "platform": "ios"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        let session = KaonaNetworkGate.makePinnedSession(fingerprint: link.fingerprint)
        defer { session.finishTasksAndInvalidate() }

        let result: (Data, URLResponse)
        do {
            result = try await KaonaNetworkGate.data(for: req, session: session)
        } catch let strict as KaonaStrictOfflineError {
            throw EnrollError(message: strict.errorDescription ?? "")
        } catch {
            let ns = error as NSError
            let pinned = ns.domain == NSURLErrorDomain && (ns.code == NSURLErrorCancelled
                || ns.code == NSURLErrorServerCertificateUntrusted
                || ns.code == NSURLErrorSecureConnectionFailed)
            if pinned {
                throw EnrollError(message: isFr
                    ? "Le certificat du PC ne correspond pas au QR Code (empreinte différente). Rescanne le QR Code affiché sur le PC."
                    : "The PC certificate does not match the QR code (different fingerprint). Scan the QR code shown on the PC again.")
            }
            throw EnrollError(message: isFr
                ? "PC injoignable (\(ns.code)). Vérifie que le téléphone est sur le même réseau que le PC."
                : "PC unreachable (\(ns.code)). Check that the phone is on the same network as the PC.")
        }
        let (data, resp) = result

        guard let http = resp as? HTTPURLResponse else {
            throw EnrollError(message: isFr ? "Réponse du PC illisible." : "Unreadable reply from the PC.")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard http.statusCode == 200 else {
            let detail = ((json["detail"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !detail.isEmpty {
                throw EnrollError(message: detail)
            }
            let reason = (json["reason"] as? String) ?? "http_\(http.statusCode)"
            throw EnrollError(message: isFr ? "Appairage refusé par le PC (\(reason))." : "Pairing refused by the PC (\(reason)).")
        }

        let deviceId = ((json["device_id"] as? String) ?? "").lowercased()
        let secret = (json["secret"] as? String) ?? ""
        let fp = ((json["fingerprint"] as? String) ?? "").lowercased()
        guard (json["ok"] as? Bool) == true,
              isValidDeviceId(deviceId),
              secret.count >= 32,
              fp == link.fingerprint else {
            throw EnrollError(message: isFr ? "Réponse d'appairage invalide." : "Invalid pairing reply.")
        }
        let port = (json["port"] as? Int).flatMap { (1...65535).contains($0) ? $0 : nil } ?? link.port
        let tsHosts = ((json["tailscale_hosts"] as? [Any]) ?? [])
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { hasSafeHostCharacters($0) && isPrivateOrTailscaleHost($0) }
        let pcName = ((json["pc"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Enrollment(
            deviceId: deviceId,
            secret: secret,
            pcName: pcName.isEmpty ? link.pcName : String(pcName.prefix(80)),
            fingerprint: fp,
            port: port,
            tailscaleHosts: tsHosts
        )
    }

    /// Enregistre l'inscription : secret et empreinte dans le trousseau partagé, base principale
    /// `https://host:port`, repli VPN, ancien secret v1 effacé, PC activé.
    public static func apply(_ enrollment: Enrollment, link: Link) {
        // Adresses HTTPS d'abord : à aucun moment l'appairage v3 n'existe avec une base `http://`.
        KaonaSharedConfig.engineBaseURL = baseURL(host: link.host, port: link.port)
        if let ts = enrollment.tailscaleHosts.first {
            KaonaSharedConfig.tailscaleEngineBaseURL = baseURL(host: ts, port: enrollment.port)
        } else {
            KaonaSharedConfig.tailscaleEngineBaseURL = ""
        }
        KaonaSharedConfig.saveV3Pairing(
            deviceId: enrollment.deviceId,
            secret: enrollment.secret,
            fingerprint: enrollment.fingerprint
        )
        KaonaSharedConfig.mobileEngineToken = ""
        KaonaSharedConfig.pairedPcName = enrollment.pcName
        KaonaSharedConfig.useHomePcWhenAvailable = true
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
    }
}

// MARK: - Kaona Clipboard v1 (relay): pairing key in the shared keychain, upload to the relay
//
// Same contract as the desktop (apps/desktop/electron/kaona-clipboard.cjs) and Android
// (KaonaClipboard.kt). The desktop's Kaona Clipboard shows a QR code for
// `<relay>/clip#key=<syncKey>` (relay: KaonaServices.relayBase); the phone pairs by sharing (or pasting) that
// link. What is then shared to Kaona Flow goes to `POST /api/kaona-clipboard/share` with the
// `X-Kaona-Sync-Key` header, and the desktop imports it from the relay. LAN sending is v2.
public enum KaonaClipboardRelay {
    /// The relay's share endpoint, or nil when the build has no relay (nothing is sent).
    public static var shareEndpoint: URL? {
        KaonaServices.relayBase.isEmpty ? nil : URL(string: KaonaServices.relayBase + "/api/kaona-clipboard/share")
    }
    /// Largest file sent: the relay refuses (413) a file over its MAX_UPLOAD_MB, 20 MB by default,
    /// counted once decoded, as the desktop's RELAY_MAX_FILE_BYTES. A bigger one is refused here.
    public static let maxItemBytes = 20 * 1024 * 1024
    public static let maxItems = 10
    private static let keychainKey = "kaona_clipboard_sync_key_v1"

    // A whole link on the relay's host on its own: one nested in another URL
    // (`…?u=https://<relay>/clip#key=`) must not pair the phone with someone else's vault.
    // Nil when the build has no relay: nothing pairs.
    private static var pairingPattern: String? {
        let host = KaonaServices.relayHost
        guard !host.isEmpty else { return nil }
        return #"(?:^|\s)https://"# + NSRegularExpression.escapedPattern(for: host)
            + #"/clip/?(?:\?[^#\s]*)?#key=([A-Za-z0-9%_.~-]+)(?=\s|$)"#
    }
    private static let keyPattern = #"^[A-Za-z0-9_-]{12,128}$"#

    public static func parsePairingKey(_ text: String?) -> String? {
        guard let text = text,
              let pattern = pairingPattern,
              let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text),
              let key = String(text[r]).removingPercentEncoding?.trimmingCharacters(in: .whitespaces),
              key.range(of: keyPattern, options: .regularExpression) != nil
        else { return nil }
        return key
    }

    public static var syncKey: String? {
        guard let k = KaonaSharedConfig.getSharedKeychainString(forKey: keychainKey),
              k.range(of: keyPattern, options: .regularExpression) != nil else { return nil }
        return k
    }

    public static var isPaired: Bool { syncKey != nil }

    @discardableResult
    public static func pair(withKey key: String) -> Bool {
        guard key.range(of: keyPattern, options: .regularExpression) != nil else { return false }
        KaonaSharedConfig.setSharedKeychainString(key, forKey: keychainKey)
        return syncKey == key
    }

    public static func unpair() {
        KaonaSharedConfig.setSharedKeychainString(nil, forKey: keychainKey)
    }

    public static func newSlug() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public enum Item {
        case text(String)
        case file(data: Data, fileName: String, mimeType: String)
    }

    public static func kind(forMime mime: String) -> String {
        let m = mime.lowercased()
        if m.hasPrefix("image/") { return "image" }
        if m.hasPrefix("video/") { return "video" }
        return "file"
    }

    public static func sanitizeFileName(_ raw: String, slug: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let forbidden = Set("<>:\"|?*".unicodeScalars)
        var cleaned = ""
        for s in last.unicodeScalars {
            cleaned.unicodeScalars.append((s.value < 0x20 || forbidden.contains(s)) ? "_" : s)
        }
        let capped = String(cleaned.trimmingCharacters(in: .whitespaces).prefix(120))
        return capped.isEmpty ? "ios-\(slug)" : capped
    }

    /// JSON body of `POST /api/kaona-clipboard/share`.
    public static func payload(for item: Item, slug: String, now: Date = Date()) -> [String: String] {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        var body: [String: String] = [
            "id": "kc_\(String(ms, radix: 36))_\(slug)",
            "slug": slug,
            "expiresIn": "7d",
            // A fixed label: the device's own name never leaves the phone.
            "deviceName": "iPhone",
        ]
        switch item {
        case .text(let raw):
            let text = String(raw.prefix(16000))
            let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines).first ?? ""
            body["kind"] = "text"
            body["title"] = first.isEmpty ? "Note iPhone" : String(first.prefix(64))
            body["text"] = text
            body["mimeType"] = "text/plain; charset=utf-8"
        case .file(let data, let fileName, let mimeType):
            let name = sanitizeFileName(fileName, slug: slug)
            body["kind"] = kind(forMime: mimeType)
            body["title"] = name
            body["fileName"] = name
            body["mimeType"] = mimeType.isEmpty ? "application/octet-stream" : mimeType
            body["dataBase64"] = data.base64EncodedString()
        }
        return body
    }

    /// Sends one item; nil on success, otherwise a short error.
    public static func upload(_ item: Item, syncKey: String) async -> String? {
        if case .file(let data, _, _) = item, data.count > maxItemBytes { return t("too_big") }
        // Slashes left as they are: escaped (the default), they add about 2 % to the base64 and a
        // file just under maxItemBytes would go over the relay's body limit.
        guard let body = try? JSONSerialization.data(
            withJSONObject: payload(for: item, slug: newSlug()), options: [.withoutEscapingSlashes]
        ) else {
            return "json"
        }
        guard let endpoint = shareEndpoint else { return "service not configured" }
        var req = URLRequest(url: endpoint, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(syncKey, forHTTPHeaderField: "X-Kaona-Sync-Key")
        req.httpBody = body
        do {
            let (_, resp) = try await KaonaNetworkGate.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<300).contains(code) ? nil : "HTTP \(code)"
        } catch {
            return (error as NSError).localizedDescription
        }
    }

    // MARK: 15 languages (same texts as Android)
    public static func t(_ key: String, _ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        strings[lang.rawValue]?[key] ?? strings["en"]?[key] ?? key
    }

    public static let stringKeys: [String] = [
        "desc", "paired", "not_paired", "paste_hint", "pair_btn", "unpair_btn", "pair_ok", "pair_invalid",
        "pair_confirm", "send_btn", "cancel", "sending", "sent", "failed", "need_pair", "too_big", "nothing",
    ]

    private static let strings: [String: [String: String]] = [
        "en": ["desc": "Send what you share from this iPhone to your computers. On the computer, open Kaona Clipboard, turn on the hub and scan the relay QR code with the Camera, then share the link to Kaona Flow (or paste it here).",
               "paired": "✓ Paired with your computers", "not_paired": "Not paired",
               "paste_hint": "Pairing link (…/clip#key=…)",
               "pair_btn": "Pair", "unpair_btn": "Unpair", "pair_ok": "Kaona Clipboard paired",
               "pair_invalid": "This is not a Kaona Clipboard pairing link",
               "pair_confirm": "Pair this iPhone with the computer that showed this link? What you send to Kaona Clipboard will then go to it.",
               "send_btn": "Send to Kaona Clipboard", "cancel": "Cancel", "sending": "Sending…",
               "sent": "Sent to Kaona Clipboard (%d)", "failed": "Sending failed: %@",
               "need_pair": "Pair Kaona Clipboard first: Kaona Flow › Settings › Kaona Clipboard.",
               "too_big": "Too large (max 20 MB)", "nothing": "Nothing to send."],
        "fr": ["desc": "Envoie vers tes ordinateurs ce que tu partages depuis cet iPhone. Sur l'ordinateur, ouvre Kaona Clipboard, allume le hub et scanne le QR code du relais avec l'Appareil photo, puis partage le lien vers Kaona Flow (ou colle-le ici).",
               "paired": "✓ Appairé avec tes ordinateurs", "not_paired": "Non appairé",
               "paste_hint": "Lien d'appairage (…/clip#key=…)",
               "pair_btn": "Appairer", "unpair_btn": "Désappairer", "pair_ok": "Kaona Clipboard appairé",
               "pair_invalid": "Ce n'est pas un lien d'appairage Kaona Clipboard",
               "pair_confirm": "Appairer cet iPhone avec l'ordinateur qui a affiché ce lien ? Ce que tu envoies à Kaona Clipboard ira ensuite vers lui.",
               "send_btn": "Envoyer à Kaona Clipboard", "cancel": "Annuler", "sending": "Envoi…",
               "sent": "Envoyé dans Kaona Clipboard (%d)", "failed": "Échec de l'envoi : %@",
               "need_pair": "Appaire d'abord Kaona Clipboard : Kaona Flow › Réglages › Kaona Clipboard.",
               "too_big": "Trop lourd (20 Mo max)", "nothing": "Rien à envoyer."],
        "es": ["desc": "Envía a tus ordenadores lo que compartes desde este iPhone. En el ordenador, abre Kaona Clipboard, activa el hub y escanea el código QR del relé con la Cámara; luego comparte el enlace con Kaona Flow (o pégalo aquí).",
               "paired": "✓ Vinculado con tus ordenadores", "not_paired": "Sin vincular",
               "paste_hint": "Enlace de vinculación (…/clip#key=…)",
               "pair_btn": "Vincular", "unpair_btn": "Desvincular", "pair_ok": "Kaona Clipboard vinculado",
               "pair_invalid": "No es un enlace de vinculación de Kaona Clipboard",
               "pair_confirm": "¿Vincular este iPhone con el ordenador que mostró este enlace? Lo que envíes a Kaona Clipboard irá a él.",
               "send_btn": "Enviar a Kaona Clipboard", "cancel": "Cancelar", "sending": "Enviando…",
               "sent": "Enviado a Kaona Clipboard (%d)", "failed": "Error al enviar: %@",
               "need_pair": "Vincula primero Kaona Clipboard: Kaona Flow › Ajustes › Kaona Clipboard.",
               "too_big": "Demasiado grande (máx. 20 MB)", "nothing": "Nada que enviar."],
        "de": ["desc": "Sende, was du von diesem iPhone teilst, an deine Computer. Öffne am Computer Kaona Clipboard, schalte den Hub ein und scanne den Relay-QR-Code mit der Kamera; teile den Link dann mit Kaona Flow (oder füge ihn hier ein).",
               "paired": "✓ Mit deinen Computern gekoppelt", "not_paired": "Nicht gekoppelt",
               "paste_hint": "Kopplungslink (…/clip#key=…)",
               "pair_btn": "Koppeln", "unpair_btn": "Entkoppeln", "pair_ok": "Kaona Clipboard gekoppelt",
               "pair_invalid": "Das ist kein Kaona-Clipboard-Kopplungslink",
               "pair_confirm": "Dieses iPhone mit dem Computer koppeln, der diesen Link angezeigt hat? Was du an Kaona Clipboard sendest, geht dann dorthin.",
               "send_btn": "An Kaona Clipboard senden", "cancel": "Abbrechen", "sending": "Wird gesendet…",
               "sent": "An Kaona Clipboard gesendet (%d)", "failed": "Senden fehlgeschlagen: %@",
               "need_pair": "Kopple zuerst Kaona Clipboard: Kaona Flow › Einstellungen › Kaona Clipboard.",
               "too_big": "Zu groß (max. 20 MB)", "nothing": "Nichts zu senden."],
        "it": ["desc": "Invia ai tuoi computer ciò che condividi da questo iPhone. Sul computer apri Kaona Clipboard, attiva l'hub e scansiona il codice QR del relay con la Fotocamera, poi condividi il link con Kaona Flow (o incollalo qui).",
               "paired": "✓ Associato ai tuoi computer", "not_paired": "Non associato",
               "paste_hint": "Link di associazione (…/clip#key=…)",
               "pair_btn": "Associa", "unpair_btn": "Dissocia", "pair_ok": "Kaona Clipboard associato",
               "pair_invalid": "Non è un link di associazione di Kaona Clipboard",
               "pair_confirm": "Associare questo iPhone al computer che ha mostrato questo link? Ciò che invii a Kaona Clipboard andrà lì.",
               "send_btn": "Invia a Kaona Clipboard", "cancel": "Annulla", "sending": "Invio…",
               "sent": "Inviato a Kaona Clipboard (%d)", "failed": "Invio non riuscito: %@",
               "need_pair": "Associa prima Kaona Clipboard: Kaona Flow › Impostazioni › Kaona Clipboard.",
               "too_big": "Troppo grande (max 20 MB)", "nothing": "Niente da inviare."],
        "pt": ["desc": "Envia para os teus computadores o que partilhas a partir deste iPhone. No computador, abre o Kaona Clipboard, liga o hub e lê o código QR do relé com a Câmara; depois partilha a ligação com o Kaona Flow (ou cola-a aqui).",
               "paired": "✓ Emparelhado com os teus computadores", "not_paired": "Não emparelhado",
               "paste_hint": "Ligação de emparelhamento (…/clip#key=…)",
               "pair_btn": "Emparelhar", "unpair_btn": "Desemparelhar", "pair_ok": "Kaona Clipboard emparelhado",
               "pair_invalid": "Não é uma ligação de emparelhamento do Kaona Clipboard",
               "pair_confirm": "Emparelhar este iPhone com o computador que mostrou esta ligação? O que enviares para o Kaona Clipboard irá para ele.",
               "send_btn": "Enviar para o Kaona Clipboard", "cancel": "Cancelar", "sending": "A enviar…",
               "sent": "Enviado para o Kaona Clipboard (%d)", "failed": "Falha no envio: %@",
               "need_pair": "Emparelha primeiro o Kaona Clipboard: Kaona Flow › Definições › Kaona Clipboard.",
               "too_big": "Demasiado grande (máx. 20 MB)", "nothing": "Nada para enviar."],
        "nl": ["desc": "Stuur wat je vanaf deze iPhone deelt naar je computers. Open op de computer Kaona Clipboard, zet de hub aan en scan de relay-QR-code met de Camera; deel de link daarna met Kaona Flow (of plak hem hier).",
               "paired": "✓ Gekoppeld met je computers", "not_paired": "Niet gekoppeld",
               "paste_hint": "Koppelingslink (…/clip#key=…)",
               "pair_btn": "Koppelen", "unpair_btn": "Ontkoppelen", "pair_ok": "Kaona Clipboard gekoppeld",
               "pair_invalid": "Dit is geen Kaona Clipboard-koppelingslink",
               "pair_confirm": "Deze iPhone koppelen met de computer die deze link toonde? Wat je naar Kaona Clipboard stuurt, gaat dan daarheen.",
               "send_btn": "Naar Kaona Clipboard sturen", "cancel": "Annuleren", "sending": "Versturen…",
               "sent": "Verstuurd naar Kaona Clipboard (%d)", "failed": "Versturen mislukt: %@",
               "need_pair": "Koppel eerst Kaona Clipboard: Kaona Flow › Instellingen › Kaona Clipboard.",
               "too_big": "Te groot (max. 20 MB)", "nothing": "Niets te versturen."],
        "pl": ["desc": "Wysyłaj na swoje komputery to, co udostępniasz z tego iPhone'a. Na komputerze otwórz Kaona Clipboard, włącz hub i zeskanuj Aparatem kod QR przekaźnika, a potem udostępnij link do Kaona Flow (lub wklej go tutaj).",
               "paired": "✓ Sparowano z twoimi komputerami", "not_paired": "Nie sparowano",
               "paste_hint": "Link parowania (…/clip#key=…)",
               "pair_btn": "Sparuj", "unpair_btn": "Rozłącz", "pair_ok": "Kaona Clipboard sparowany",
               "pair_invalid": "To nie jest link parowania Kaona Clipboard",
               "pair_confirm": "Sparować tego iPhone'a z komputerem, który pokazał ten link? To, co wyślesz do Kaona Clipboard, trafi do niego.",
               "send_btn": "Wyślij do Kaona Clipboard", "cancel": "Anuluj", "sending": "Wysyłanie…",
               "sent": "Wysłano do Kaona Clipboard (%d)", "failed": "Wysyłanie nie powiodło się: %@",
               "need_pair": "Najpierw sparuj Kaona Clipboard: Kaona Flow › Ustawienia › Kaona Clipboard.",
               "too_big": "Za duży (maks. 20 MB)", "nothing": "Nic do wysłania."],
        "tr": ["desc": "Bu iPhone'dan paylaştıklarını bilgisayarlarına gönder. Bilgisayarda Kaona Clipboard'u aç, hub'ı aç ve röle QR kodunu Kamera ile tara; ardından bağlantıyı Kaona Flow ile paylaş (ya da buraya yapıştır).",
               "paired": "✓ Bilgisayarlarınla eşlendi", "not_paired": "Eşlenmedi",
               "paste_hint": "Eşleme bağlantısı (…/clip#key=…)",
               "pair_btn": "Eşle", "unpair_btn": "Eşlemeyi kaldır", "pair_ok": "Kaona Clipboard eşlendi",
               "pair_invalid": "Bu bir Kaona Clipboard eşleme bağlantısı değil",
               "pair_confirm": "Bu iPhone, bu bağlantıyı gösteren bilgisayarla eşlensin mi? Kaona Clipboard'a gönderdiklerin oraya gider.",
               "send_btn": "Kaona Clipboard'a gönder", "cancel": "İptal", "sending": "Gönderiliyor…",
               "sent": "Kaona Clipboard'a gönderildi (%d)", "failed": "Gönderilemedi: %@",
               "need_pair": "Önce Kaona Clipboard'u eşle: Kaona Flow › Ayarlar › Kaona Clipboard.",
               "too_big": "Çok büyük (en fazla 20 MB)", "nothing": "Gönderilecek bir şey yok."],
        "ru": ["desc": "Отправляйте на свои компьютеры то, чем делитесь с этого iPhone. На компьютере откройте Kaona Clipboard, включите хаб и отсканируйте Камерой QR-код ретранслятора, затем поделитесь ссылкой с Kaona Flow (или вставьте её здесь).",
               "paired": "✓ Связано с вашими компьютерами", "not_paired": "Не связано",
               "paste_hint": "Ссылка для связывания (…/clip#key=…)",
               "pair_btn": "Связать", "unpair_btn": "Отвязать", "pair_ok": "Kaona Clipboard связан",
               "pair_invalid": "Это не ссылка для связывания Kaona Clipboard",
               "pair_confirm": "Связать этот iPhone с компьютером, показавшим эту ссылку? То, что вы отправите в Kaona Clipboard, попадёт туда.",
               "send_btn": "Отправить в Kaona Clipboard", "cancel": "Отмена", "sending": "Отправка…",
               "sent": "Отправлено в Kaona Clipboard (%d)", "failed": "Не удалось отправить: %@",
               "need_pair": "Сначала свяжите Kaona Clipboard: Kaona Flow › Настройки › Kaona Clipboard.",
               "too_big": "Слишком большой (макс. 20 МБ)", "nothing": "Нечего отправлять."],
        "ar": ["desc": "أرسل إلى حواسيبك ما تشاركه من هذا الـ iPhone. على الحاسوب، افتح Kaona Clipboard وشغّل المحور وامسح رمز QR الخاص بالمرحّل بالكاميرا، ثم شارك الرابط مع Kaona Flow (أو الصقه هنا).",
               "paired": "✓ مقترن بحواسيبك", "not_paired": "غير مقترن",
               "paste_hint": "رابط الاقتران (…/clip#key=…)",
               "pair_btn": "اقتران", "unpair_btn": "إلغاء الاقتران", "pair_ok": "تم اقتران Kaona Clipboard",
               "pair_invalid": "هذا ليس رابط اقتران Kaona Clipboard",
               "pair_confirm": "هل تريد اقتران هذا الـ iPhone بالحاسوب الذي عرض هذا الرابط؟ ما ترسله إلى Kaona Clipboard سيذهب إليه.",
               "send_btn": "إرسال إلى Kaona Clipboard", "cancel": "إلغاء", "sending": "جارٍ الإرسال…",
               "sent": "أُرسل إلى Kaona Clipboard (%d)", "failed": "فشل الإرسال: %@",
               "need_pair": "اقرن Kaona Clipboard أولًا: Kaona Flow › الإعدادات › Kaona Clipboard.",
               "too_big": "كبير جدًا (20 ميغابايت كحد أقصى)", "nothing": "لا شيء للإرسال."],
        "sv": ["desc": "Skicka det du delar från den här iPhonen till dina datorer. Öppna Kaona Clipboard på datorn, slå på hubben och skanna reläets QR-kod med Kameran; dela sedan länken till Kaona Flow (eller klistra in den här).",
               "paired": "✓ Kopplad till dina datorer", "not_paired": "Inte kopplad",
               "paste_hint": "Kopplingslänk (…/clip#key=…)",
               "pair_btn": "Koppla", "unpair_btn": "Koppla från", "pair_ok": "Kaona Clipboard kopplad",
               "pair_invalid": "Det här är ingen kopplingslänk för Kaona Clipboard",
               "pair_confirm": "Koppla den här iPhonen till datorn som visade länken? Det du skickar till Kaona Clipboard hamnar då där.",
               "send_btn": "Skicka till Kaona Clipboard", "cancel": "Avbryt", "sending": "Skickar…",
               "sent": "Skickat till Kaona Clipboard (%d)", "failed": "Det gick inte att skicka: %@",
               "need_pair": "Koppla Kaona Clipboard först: Kaona Flow › Inställningar › Kaona Clipboard.",
               "too_big": "För stor (max 20 MB)", "nothing": "Inget att skicka."],
        "ja": ["desc": "この iPhone から共有したものをパソコンに送ります。パソコンで Kaona Clipboard を開いてハブをオンにし、リレーの QR コードをカメラで読み取ってから、そのリンクを Kaona Flow に共有します（またはここに貼り付けます）。",
               "paired": "✓ パソコンとペアリング済み", "not_paired": "未ペアリング",
               "paste_hint": "ペアリングリンク (…/clip#key=…)",
               "pair_btn": "ペアリング", "unpair_btn": "ペアリング解除", "pair_ok": "Kaona Clipboard をペアリングしました",
               "pair_invalid": "Kaona Clipboard のペアリングリンクではありません",
               "pair_confirm": "このリンクを表示したパソコンとこの iPhone をペアリングしますか？Kaona Clipboard に送ったものはそのパソコンに届きます。",
               "send_btn": "Kaona Clipboard に送信", "cancel": "キャンセル", "sending": "送信中…",
               "sent": "Kaona Clipboard に送信しました (%d)", "failed": "送信に失敗しました: %@",
               "need_pair": "先に Kaona Clipboard をペアリングしてください: Kaona Flow › 設定 › Kaona Clipboard。",
               "too_big": "大きすぎます (最大 20 MB)", "nothing": "送信するものがありません。"],
        "ko": ["desc": "이 iPhone에서 공유한 항목을 컴퓨터로 보냅니다. 컴퓨터에서 Kaona Clipboard를 열고 허브를 켠 뒤 카메라로 릴레이 QR 코드를 스캔하고, 그 링크를 Kaona Flow로 공유하세요(또는 여기에 붙여넣기).",
               "paired": "✓ 컴퓨터와 페어링됨", "not_paired": "페어링되지 않음",
               "paste_hint": "페어링 링크 (…/clip#key=…)",
               "pair_btn": "페어링", "unpair_btn": "페어링 해제", "pair_ok": "Kaona Clipboard 페어링됨",
               "pair_invalid": "Kaona Clipboard 페어링 링크가 아닙니다",
               "pair_confirm": "이 링크를 표시한 컴퓨터와 이 iPhone을 페어링할까요? Kaona Clipboard로 보낸 항목은 그 컴퓨터로 전송됩니다.",
               "send_btn": "Kaona Clipboard로 보내기", "cancel": "취소", "sending": "보내는 중…",
               "sent": "Kaona Clipboard로 보냄 (%d)", "failed": "전송 실패: %@",
               "need_pair": "먼저 Kaona Clipboard를 페어링하세요: Kaona Flow › 설정 › Kaona Clipboard.",
               "too_big": "너무 큼 (최대 20MB)", "nothing": "보낼 항목이 없습니다."],
        "zh": ["desc": "把你从这部 iPhone 分享的内容发送到你的电脑。在电脑上打开 Kaona Clipboard，开启中心，用相机扫描中继二维码，然后把链接分享给 Kaona Flow（或粘贴到这里）。",
               "paired": "✓ 已与你的电脑配对", "not_paired": "未配对",
               "paste_hint": "配对链接 (…/clip#key=…)",
               "pair_btn": "配对", "unpair_btn": "取消配对", "pair_ok": "Kaona Clipboard 已配对",
               "pair_invalid": "这不是 Kaona Clipboard 配对链接",
               "pair_confirm": "要将这部 iPhone 与显示此链接的电脑配对吗？之后你发送到 Kaona Clipboard 的内容会进入那台电脑。",
               "send_btn": "发送到 Kaona Clipboard", "cancel": "取消", "sending": "正在发送…",
               "sent": "已发送到 Kaona Clipboard (%d)", "failed": "发送失败：%@",
               "need_pair": "请先配对 Kaona Clipboard：Kaona Flow › 设置 › Kaona Clipboard。",
               "too_big": "太大（最大 20 MB）", "nothing": "没有可发送的内容。"],
    ]

    /// True when every language carries every key (checked by the compile test on the Mac).
    public static var allLanguagesComplete: Bool {
        KaonaUILanguage.allCases.allSatisfy { lang in
            stringKeys.allSatisfy { strings[lang.rawValue]?[$0] != nil }
        }
    }
}

// MARK: - Un nouvel appairage nomme l'ancienne et la nouvelle clé
//
// Empreinte courte d'une clé : les 8 premiers caractères hexadécimaux de son SHA-256, « ABCD-1234 ».
// L'ordinateur (clipboard-hub.cjs, syncKeyFingerprint) et Android (KaonaClipboardPairingPrompt.kt)
// affichent la même, jamais la clé elle-même. Vecteur : "0123456789abcdef0123456789abcdef" → "3EB1-BD43".
extension KaonaClipboardRelay {
    public static func fingerprint(of key: String) -> String {
        let hex = SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02X", $0) }.joined()
        return "\(hex.prefix(4))-\(hex.suffix(4))"
    }

    /// Texte de confirmation avant d'enregistrer `newKey`, que le lien soit partagé ou collé.
    public static func pairingConfirmText(forNewKey newKey: String, _ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        let table = pairingStrings[lang.rawValue] ?? pairingStrings["en"] ?? [:]
        let newFp = fingerprint(of: newKey)
        if let oldKey = syncKey, oldKey != newKey {
            return (table["replace"] ?? "")
                .replacingOccurrences(of: "{old}", with: fingerprint(of: oldKey))
                .replacingOccurrences(of: "{new}", with: newFp)
        }
        return t("pair_confirm", lang) + "\n\n" + (table["key"] ?? "").replacingOccurrences(of: "{new}", with: newFp)
    }

    /// True when every language carries both keys (to check with `allLanguagesComplete` on the Mac).
    public static var pairingStringsComplete: Bool {
        KaonaUILanguage.allCases.allSatisfy { lang in
            ["replace", "key"].allSatisfy { pairingStrings[lang.rawValue]?[$0] != nil }
        }
    }

    private static let pairingStrings: [String: [String: String]] = [
        "en": ["replace": "Already paired with key {old}. Replace it with key {new}? The computer that showed the old key will no longer receive what you share.",
               "key": "Key {new} (check that the computer shows the same fingerprint)."],
        "fr": ["replace": "Déjà appairé avec la clé {old}. La remplacer par la clé {new} ? L'ordinateur de l'ancienne clé ne recevra plus ce que tu partages.",
               "key": "Clé {new} (vérifie que l'ordinateur affiche la même empreinte)."],
        "es": ["replace": "Ya vinculado con la clave {old}. ¿Sustituirla por la clave {new}? El ordenador de la clave anterior dejará de recibir lo que compartas.",
               "key": "Clave {new} (comprueba que el ordenador muestre la misma huella)."],
        "de": ["replace": "Bereits mit Schlüssel {old} gekoppelt. Durch Schlüssel {new} ersetzen? Der Computer mit dem alten Schlüssel erhält dann nicht mehr, was du teilst.",
               "key": "Schlüssel {new} (prüfe, ob der Computer denselben Fingerabdruck zeigt)."],
        "it": ["replace": "Già associato alla chiave {old}. Sostituirla con la chiave {new}? Il computer della vecchia chiave non riceverà più ciò che condividi.",
               "key": "Chiave {new} (verifica che il computer mostri la stessa impronta)."],
        "pt": ["replace": "Já emparelhado com a chave {old}. Substituí-la pela chave {new}? O computador da chave antiga deixará de receber o que partilhas.",
               "key": "Chave {new} (confirma que o computador mostra a mesma impressão digital)."],
        "nl": ["replace": "Al gekoppeld met sleutel {old}. Vervangen door sleutel {new}? De computer van de oude sleutel ontvangt dan niet meer wat je deelt.",
               "key": "Sleutel {new} (controleer of de computer dezelfde vingerafdruk toont)."],
        "pl": ["replace": "Już sparowano z kluczem {old}. Zastąpić go kluczem {new}? Komputer ze starym kluczem nie będzie już otrzymywał tego, co udostępniasz.",
               "key": "Klucz {new} (sprawdź, czy komputer pokazuje ten sam odcisk)."],
        "tr": ["replace": "Zaten {old} anahtarıyla eşlendi. {new} anahtarıyla değiştirilsin mi? Eski anahtarın bilgisayarı paylaştıklarını artık almaz.",
               "key": "Anahtar {new} (bilgisayarın aynı parmak izini gösterdiğini kontrol et)."],
        "ru": ["replace": "Уже связано с ключом {old}. Заменить его ключом {new}? Компьютер со старым ключом больше не будет получать то, чем вы делитесь.",
               "key": "Ключ {new} (проверьте, что компьютер показывает тот же отпечаток)."],
        "ar": ["replace": "مقترن بالفعل بالمفتاح {old}. هل تريد استبداله بالمفتاح {new}؟ لن يتلقى الحاسوب صاحب المفتاح القديم ما تشاركه بعد الآن.",
               "key": "المفتاح {new} (تحقّق من أن الحاسوب يعرض البصمة نفسها)."],
        "sv": ["replace": "Redan parkopplad med nyckeln {old}. Ersätta den med nyckeln {new}? Datorn med den gamla nyckeln får inte längre det du delar.",
               "key": "Nyckel {new} (kontrollera att datorn visar samma fingeravtryck)."],
        "ja": ["replace": "すでにキー {old} とペアリングされています。キー {new} に置き換えますか？古いキーのコンピューターは、共有したものを受け取らなくなります。",
               "key": "キー {new}（コンピューターに同じフィンガープリントが表示されているか確認してください）"],
        "ko": ["replace": "이미 키 {old}(으)로 페어링되어 있습니다. 키 {new}(으)로 바꿀까요? 이전 키의 컴퓨터는 더 이상 공유한 항목을 받지 않습니다.",
               "key": "키 {new} (컴퓨터에 같은 지문이 표시되는지 확인하세요)."],
        "zh": ["replace": "已与密钥 {old} 配对。要替换为密钥 {new} 吗？旧密钥对应的电脑将不再收到你分享的内容。",
               "key": "密钥 {new}（请确认电脑显示的指纹相同）。"],
    ]
}
