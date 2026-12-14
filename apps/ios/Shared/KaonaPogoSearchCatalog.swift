import Foundation

// Search-suggestion catalog of the keyboard's game search mode.
//
// This public version carries no catalog data and does not sync anything: every lookup returns
// an empty result, so the mode shows no suggestions. A build that has its own catalog keeps it in
// `apps/ios/Private/` (ignored by git); `generate_xcodeproj.py` compiles that file in place of this one.

public enum KaonaPogoCategory: String, CaseIterable, Identifiable {
    case myProfile = "my_profile"
    case presets = "presets"
    case qualities = "qualities"
    case stats = "stats"
    case friends = "friends"
    case operators = "operators"

    public var id: String { rawValue }

    public func title(for lang: KaonaUILanguage) -> String {
        switch self {
        case .myProfile: return lang == .fr ? "Profil" : "Profile"
        case .presets: return lang == .fr ? "Préréglages" : "Presets"
        case .qualities: return lang == .fr ? "Qualités" : "Qualities"
        case .stats: return lang == .fr ? "Statistiques" : "Stats"
        case .friends: return lang == .fr ? "Amis" : "Friends"
        case .operators: return lang == .fr ? "Opérateurs" : "Operators"
        }
    }
}

public struct KaonaPogoChip: Identifiable, Equatable {
    public let id: String
    public let category: KaonaPogoCategory
    public let label: String
    public let insertString: String
    public let subtitle: String
    public let isPresetFullQuery: Bool
    public let aliases: [String]
    public let iconKind: KaonaPogoIconKind?

    public init(
        id: String,
        category: KaonaPogoCategory,
        label: String,
        insertString: String,
        subtitle: String,
        isPresetFullQuery: Bool = false,
        aliases: [String] = [],
        iconKind: KaonaPogoIconKind? = nil
    ) {
        self.id = id
        self.category = category
        self.label = label
        self.insertString = insertString
        self.subtitle = subtitle
        self.isPresetFullQuery = isPresetFullQuery
        self.aliases = aliases
        self.iconKind = iconKind
    }
}

public struct KaonaPogoRemoteKeywordDTO: Codable, Equatable {
    public let id: String
    public let name: [String: String]?
    public let desc: [String: String]?
    public let string: [String: String]?
    public let hidden: Bool?
}

public struct KaonaPogoProfileSyncSnapshot: Codable, Equatable {
    public let username: String
    public let missingByAttr: [String: [Int]]
    public let syncedAt: TimeInterval
}

public enum KaonaPogoSearchCatalog {
    /// Profile name chosen in Settings (empty = none).
    public static var profileUsername: String { KaonaSharedConfig.pogoProfileUsername }

    /// No public profile page in this version.
    public static var profilePageURL: URL? { nil }

    public static func cachedPogoProfileSnapshot() -> KaonaPogoProfileSyncSnapshot? { nil }

    @discardableResult
    public static func syncProfileFromPogoSphere() async -> Bool { false }

    public static func syncPogoProfileIfStale(maxAgeSeconds: TimeInterval = 45.0) async -> Bool { false }

    public static func cachedRemoteKeywords() -> [KaonaPogoRemoteKeywordDTO] { [] }

    public static func syncLiveFromPogoSphereAPI() async {}

    public enum UIKeyboardTypeFallback {
        case defaultKeyboard
        case nonDefault
    }

    public static func evaluateContext(
        beforeText: String,
        keyboardType: UIKeyboardTypeFallback,
        isAutocorrectDisabledByHost: Bool,
        isSearchOrDoneReturnKey: Bool,
        isSecureField: Bool,
        hasContentType: Bool,
        shortcutHostFlagActive: Bool
    ) -> (isGameOrSearchField: Bool, hasExplicitPogoSyntax: Bool) {
        (false, false)
    }

    /// No search syntax is recognised without a catalog, so nothing is held back from Smart Reply or the clipboard preview.
    public static func isLikelyPogoSearchString(_ raw: String) -> Bool { false }

    public static func containsExplicitPogoSyntax(_ rawBefore: String) -> Bool { false }

    /// The word being typed before the cursor, up to the previous separator.
    public static func activeSubtokenBeforeCursor(_ beforeText: String) -> String {
        guard !beforeText.isEmpty else { return "" }
        if let last = beforeText.last, ",&;:!+".contains(last) {
            return ""
        }
        var chars: [Character] = []
        for ch in beforeText.reversed() {
            if ",&;:!+\n".contains(ch) {
                break
            }
            chars.append(ch)
        }
        return String(chars.reversed()).trimmingCharacters(in: .whitespaces)
    }

    public static func topSuggestions(for beforeText: String, lang: KaonaUILanguage) -> [KaonaPogoChip] { [] }

    public static func catalog(for lang: KaonaUILanguage) -> [KaonaPogoChip] { [] }
}
