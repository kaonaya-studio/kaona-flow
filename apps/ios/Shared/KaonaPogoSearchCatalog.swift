import Foundation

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
        case .myProfile:
            let user = KaonaSharedConfig.pogoProfileUsername
            if user.isEmpty { return lang == .fr ? "👤 Profil" : "👤 Profile" }
            return lang == .fr ? "👤 Profil \(user)" : "👤 \(user) Profile"
        case .presets:
            return "PogoSphere"
        case .qualities:
            switch lang {
            case .fr: return "Qualités & Méga"
            case .es: return "Cualidades"
            case .de: return "Eigenschaften"
            case .it: return "Qualità"
            case .pt: return "Qualidades"
            case .ja: return "特徴・メガ"
            case .ko: return "특징"
            case .zh: return "特性"
            default: return "Qualities & Mega"
            }
        case .stats:
            switch lang {
            case .fr: return "IV, Âge & Attaques"
            case .es: return "IV y Rangos"
            case .de: return "IV & Werte"
            default: return "IV, Age & Moves"
            }
        case .friends:
            switch lang {
            case .fr: return "Liste d’Amis"
            case .es: return "Amigos"
            case .de: return "Freunde"
            case .ja: return "フレンド"
            default: return "Friends List"
            }
        case .operators:
            switch lang {
            case .fr: return "Opérateurs"
            case .es: return "Operadores"
            case .de: return "Operatoren"
            default: return "Operators"
            }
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

private struct KaonaPogoRemoteResponseDTO: Codable {
    let keywords: [KaonaPogoRemoteKeywordDTO]?
}

public struct KaonaPogoProfileSyncSnapshot: Codable, Equatable {
    public let username: String
    public let missingByAttr: [String: [Int]]
    public let syncedAt: TimeInterval
}

private struct PogoSphereMissingKeywordsResponseDTO: Codable {
    let checklist: [String: [String: Bool]]?
}

/// Official PogoSphere (`https://pogosphere.com/search-keywords` + live sync of the profile chosen in Settings)
/// Active only when a PogoSphere username is set (`KaonaSharedConfig.pogoProfileUsername`), never in App Store builds.
public enum KaonaPogoSearchCatalog {
    private static let remoteCacheKey = "kaona_pogosphere_remote_kw_v1"
    private static let profileCacheKey = "kaona_pogo_profile_v2"

    /// PogoSphere username chosen by the user (empty = no profile).
    public static var profileUsername: String { KaonaSharedConfig.pogoProfileUsername }

    private static var profileUsernameQueryValue: String? {
        let user = profileUsername
        guard !user.isEmpty else { return nil }
        return user.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
    }

    /// Public page of the chosen profile, or nil when no profile is set.
    public static var profilePageURL: URL? {
        guard let user = profileUsername.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              !user.isEmpty else { return nil }
        return URL(string: "https://pogosphere.com/u/\(user)")
    }
    public static let pogoSpherePageURL = URL(string: "https://pogosphere.com/search-keywords")!
    public static let pogoSphereAPIEndpoint = URL(string: "https://pogosphere.com/api/search-keywords")!

    // Exact 1:1 Eligibility Sets from PogoSphere (National Dex 1...1025)
    private static let pogoExcludedBaseIds: Set<Int> = [151, 251, 385, 386, 489, 490, 491, 492, 493, 494, 647, 648, 649, 718, 719, 720, 721, 746, 771, 772, 773, 774, 801, 802, 803, 804, 807, 833, 834, 868, 869, 871, 875, 878, 879, 880, 881, 882, 883, 893, 896, 897, 898, 902, 946, 947, 951, 952, 953, 954, 963, 964, 967, 976, 981, 984, 985, 986, 987, 988, 989, 990, 991, 992, 993, 994, 995, 1001, 1002, 1003, 1004, 1005, 1006, 1007, 1008, 1009, 1010, 1014, 1015, 1016, 1017, 1018, 1020, 1021, 1022, 1023, 1024, 1025]
    private static let pogoExcludedShinyExtraIds: Set<Int> = [764, 778, 789, 790, 824, 825, 826, 829, 830, 835, 836, 837, 838, 839, 843, 844, 845, 846, 847, 852, 853, 874, 885, 886, 887, 890, 891, 892, 905, 917, 918, 931, 932, 933, 934, 940, 941, 950, 955, 956, 969, 970, 971, 972, 978, 1012, 1013]
    private static let pogoExcludedSizeExtraIds: Set<Int> = [890]
    private static let pogoShadowPurifiedEligibleIds: [Int] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 27, 28, 29, 30, 31, 32, 33, 34, 37, 38, 41, 42, 43, 44, 45, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 109, 110, 111, 112, 114, 115, 116, 117, 120, 121, 122, 123, 125, 126, 127, 129, 130, 131, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149, 150, 152, 153, 154, 155, 156, 157, 158, 159, 160, 163, 164, 165, 166, 169, 177, 178, 179, 180, 181, 182, 185, 186, 187, 188, 189, 190, 194, 195, 198, 199, 200, 202, 203, 204, 205, 207, 208, 209, 210, 211, 212, 213, 214, 215, 216, 217, 220, 221, 225, 227, 228, 229, 230, 231, 232, 233, 234, 237, 243, 244, 245, 246, 247, 248, 249, 250, 252, 253, 254, 255, 256, 257, 258, 259, 260, 261, 262, 263, 264, 273, 274, 275, 276, 277, 280, 281, 282, 287, 288, 289, 293, 294, 295, 296, 297, 299, 302, 303, 304, 305, 306, 309, 310, 318, 319, 320, 321, 322, 323, 325, 326, 328, 329, 330, 331, 332, 333, 334, 339, 340, 341, 342, 343, 344, 345, 346, 347, 348, 349, 350, 353, 354, 355, 356, 359, 361, 362, 363, 364, 365, 371, 372, 373, 374, 375, 376, 377, 378, 379, 380, 381, 382, 383, 387, 388, 389, 390, 391, 392, 393, 394, 395, 396, 397, 398, 399, 400, 403, 404, 405, 408, 409, 410, 411, 424, 425, 426, 429, 430, 431, 432, 434, 435, 443, 444, 445, 449, 450, 451, 452, 453, 454, 459, 460, 461, 462, 464, 465, 466, 467, 472, 473, 474, 475, 476, 477, 478, 483, 484, 485, 486, 487, 488, 495, 496, 497, 498, 499, 500, 501, 502, 503, 504, 505, 509, 510, 519, 520, 521, 522, 523, 524, 525, 526, 529, 530, 532, 533, 534, 538, 539, 543, 544, 545, 554, 555, 557, 558, 562, 563, 564, 565, 566, 567, 568, 569, 574, 575, 576, 577, 578, 579, 580, 581, 588, 589, 590, 591, 594, 595, 596, 597, 598, 607, 608, 609, 610, 611, 612, 616, 617, 618, 622, 623, 633, 634, 635, 641, 642, 643, 644, 645, 650, 651, 652, 653, 654, 655, 656, 657, 658, 659, 660, 661, 662, 663, 674, 675, 686, 687, 694, 695, 696, 697, 698, 699, 708, 709, 714, 715, 731, 732, 733, 736, 737, 738, 751, 752, 753, 754, 755, 756, 759, 760, 767, 768, 769, 770, 821, 822, 823, 862, 901, 903, 979]

    // MARK: - Live Sync of the User's Profile (`https://pogosphere.com/u/<username>`)
    public static func cachedPogoProfileSnapshot() -> KaonaPogoProfileSyncSnapshot? {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return nil }
        let user = profileUsername
        if let data = KaonaSharedConfig.getSharedKeychainData(forKey: profileCacheKey),
           let snap = try? JSONDecoder().decode(KaonaPogoProfileSyncSnapshot.self, from: data),
           snap.username == user,
           !snap.missingByAttr.isEmpty {
            return snap
        }
        if let data = KaonaSharedConfig.sharedDefaults.data(forKey: profileCacheKey),
           let snap = try? JSONDecoder().decode(KaonaPogoProfileSyncSnapshot.self, from: data),
           snap.username == user,
           !snap.missingByAttr.isEmpty {
            return snap
        }
        return nil
    }

    @discardableResult
    public static func syncProfileFromPogoSphere() async -> Bool {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return false }
        let cacheBust = Int(Date().timeIntervalSince1970 * 1000)
        guard let userQuery = profileUsernameQueryValue,
              let url = URL(string: "https://pogosphere.com/api/pokemon/missing-keywords?username=\(userQuery)&_t=\(cacheBust)") else {
            return false
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6.5
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let parsed = try? JSONDecoder().decode(PogoSphereMissingKeywordsResponseDTO.self, from: data),
              let checklist = parsed.checklist, !checklist.isEmpty else {
            return false
        }

        let computed = computeMissingIdsFromChecklist(checklist)
        let snapshot = KaonaPogoProfileSyncSnapshot(
            username: profileUsername,
            missingByAttr: computed,
            syncedAt: Date().timeIntervalSince1970
        )
        if let encoded = try? JSONEncoder().encode(snapshot) {
            KaonaSharedConfig.sharedDefaults.set(encoded, forKey: profileCacheKey)
            KaonaSharedConfig.setSharedKeychainData(encoded, forKey: profileCacheKey)
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
            return true
        }
        return false
    }

    public static func syncPogoProfileIfStale(maxAgeSeconds: TimeInterval = 45.0) async -> Bool {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return false }
        if let snap = cachedPogoProfileSnapshot(),
           Date().timeIntervalSince1970 - snap.syncedAt < maxAgeSeconds {
            return false
        }
        return await syncProfileFromPogoSphere()
    }

    private static func computeMissingIdsFromChecklist(_ checklist: [String: [String: Bool]]) -> [String: [Int]] {
        // Pre-index form entries (`"19_01"`, `"25_c_6446"`, etc.) by base Dex ID in O(N)
        var formEntriesByDex: [Int: [[String: Bool]]] = [:]
        for (key, attrDict) in checklist {
            if let underIdx = key.firstIndex(of: "_"),
               let baseId = Int(key[..<underIdx]) {
                formEntriesByDex[baseId, default: []].append(attrDict)
            }
        }

        func hasAttr(_ dexId: Int, _ attr: String) -> Bool {
            if checklist[String(dexId)]?[attr] == true {
                return true
            }
            if let forms = formEntriesByDex[dexId] {
                for f in forms where f[attr] == true {
                    return true
                }
            }
            return false
        }

        // Only emit attributes that are actively tracked on the user's PogoSphere checklist
        var trackedAttrs = Set<String>()
        for attrDict in checklist.values {
            for (k, v) in attrDict where v {
                trackedAttrs.insert(k)
            }
        }

        let allAttrs = ["shiny", "lucky", "xxl", "xxs", "shadow", "purified", "hundo"]
        var result: [String: [Int]] = [:]

        for attr in allAttrs where trackedAttrs.contains(attr) {
            let eligible: [Int]
            switch attr {
            case "shadow", "purified":
                eligible = pogoShadowPurifiedEligibleIds
            case "shiny":
                eligible = (1...1025).filter { !pogoExcludedBaseIds.contains($0) && !pogoExcludedShinyExtraIds.contains($0) }
            case "xxl", "xxs":
                eligible = (1...1025).filter { !pogoExcludedBaseIds.contains($0) && !pogoExcludedSizeExtraIds.contains($0) }
            default: // "lucky", "hundo"
                eligible = (1...1025).filter { !pogoExcludedBaseIds.contains($0) }
            }
            result[attr] = eligible.filter { !hasAttr($0, attr) }
        }
        return result
    }

    // MARK: - Live Background Sync with `https://pogosphere.com/api/search-keywords` + `/u/<username>`
    public static func cachedRemoteKeywords() -> [KaonaPogoRemoteKeywordDTO] {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return [] }
        if let data = KaonaSharedConfig.getSharedKeychainData(forKey: remoteCacheKey),
           let items = try? JSONDecoder().decode([KaonaPogoRemoteKeywordDTO].self, from: data),
           !items.isEmpty {
            return items
        }
        if let data = KaonaSharedConfig.sharedDefaults.data(forKey: remoteCacheKey),
           let items = try? JSONDecoder().decode([KaonaPogoRemoteKeywordDTO].self, from: data),
           !items.isEmpty {
            return items
        }
        return []
    }

    public static func syncLiveFromPogoSphereAPI() async {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return }
        async let profileSync: Bool = syncProfileFromPogoSphere()
        async let globalSync: Void = syncGlobalKeywordsEndpoint()
        _ = await (profileSync, globalSync)
    }

    private static func syncGlobalKeywordsEndpoint() async {
        var req = URLRequest(url: pogoSphereAPIEndpoint)
        req.timeoutInterval = 6.0
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let parsed = try? JSONDecoder().decode(KaonaPogoRemoteResponseDTO.self, from: data),
              let list = parsed.keywords?.filter({ $0.hidden != true }),
              !list.isEmpty else {
            return
        }
        if let encoded = try? JSONEncoder().encode(Array(list.prefix(40))) {
            KaonaSharedConfig.sharedDefaults.set(encoded, forKey: remoteCacheKey)
            KaonaSharedConfig.setSharedKeychainData(encoded, forKey: remoteCacheKey)
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        }
    }

    // MARK: - Context & Field Auto-Detection (only when a PogoSphere profile is chosen)
    public static func evaluateContext(
        beforeText: String,
        keyboardType: UIKeyboardTypeFallback,
        isAutocorrectDisabledByHost: Bool,
        isSearchOrDoneReturnKey: Bool,
        isSecureField: Bool,
        hasContentType: Bool,
        shortcutHostFlagActive: Bool
    ) -> (isGameOrSearchField: Bool, hasExplicitPogoSyntax: Bool) {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser, !isSecureField else {
            return (false, false)
        }
        let syntaxMatch = containsExplicitPogoSyntax(beforeText)
        if shortcutHostFlagActive {
            return (true, true)
        }
        let gameOrSearch = (keyboardType == .defaultKeyboard)
            && !hasContentType
            && (isAutocorrectDisabledByHost || isSearchOrDoneReturnKey)
        return (gameOrSearch, syntaxMatch)
    }

    public enum UIKeyboardTypeFallback {
        case defaultKeyboard
        case nonDefault
    }

    /// Used by Smart Reply / Clipboard engine so copied Pokémon GO search strings are never mistaken for chat messages.
    public static func isLikelyPogoSearchString(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if containsExplicitPogoSyntax(trimmed) { return true }
        // Long comma-separated dex number chains (`!échangé&21,22,45,...`)
        if trimmed.contains("&") && trimmed.contains(",") && !trimmed.contains(" ") {
            return true
        }
        return false
    }

    public static func containsExplicitPogoSyntax(_ rawBefore: String) -> Bool {
        let trimmed = rawBefore.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.contains("http://") || lower.contains("https://") || lower.contains("www.") || lower.contains(".com") || lower.contains(".fr") {
            return false
        }
        let exactTokens: Set<String> = [
            "0*", "1*", "2*", "3*", "4*", "!#", "!#&4*", "!#&!favori", "!#&!favorite",
            "chromatique", "shiny", "variocolor", "schillernd", "cromatico", "brilhante",
            "obscur", "shadow", "purifié", "purifie", "purified",
            "légendaire", "legendaire", "legendary", "fabuleux", "mythical",
            "dynamax", "gigamax", "gigantamax", "méga0", "mega0", "méga1-3", "mega1-3",
            "chanceux", "échangé", "echange", "traded", "éclos", "hatched",
            "remotetrade", "interactable", "interaction", "giftable", "cadeau",
            "niveauamitié1", "niveauamitié2", "niveauamitié3", "niveauamitié4", "niveauamitié5", "niveauamitié2-3",
            "friendlevel1", "friendlevel2", "friendlevel3", "friendlevel4", "friendlevel5", "friendlevel2-3",
            "@spécial", "@special", "@1spécial", "@1special", "@2spécial", "@2special",
            "0attaque", "3attaque", "4attaque", "0attack", "3attack", "4attack",
            "0défense", "4défense", "0pv", "4pv", "distance100-", "âge0", "age0", "âge0-5", "âge0-30"
        ]
        let parts = lower.split(whereSeparator: { ",&;:".contains($0) }).map { segment -> String in
            var s = String(segment)
            while s.first == "!" || s.first == "+" {
                s.removeFirst()
            }
            return s
        }
        if parts.contains(where: { exactTokens.contains($0) }) {
            return true
        }
        if !lower.contains(" ") {
            if lower.hasPrefix("!#") || lower.hasSuffix("&") || lower.hasPrefix("@1") || lower.hasPrefix("@2") {
                return true
            }
            if (lower.contains("&") || lower.hasPrefix("!")) && lower.count >= 2 {
                return true
            }
        }
        return false
    }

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

    // MARK: - Instant Ranked Suggestions for the Keyboard Top Bar
    public static func topSuggestions(for beforeText: String, lang: KaonaUILanguage) -> [KaonaPogoChip] {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return [] }
        let all = catalog(for: lang).filter { $0.category != .operators }
        let rawSub = activeSubtokenBeforeCursor(beforeText)
        let query = Self.foldDiacritics(rawSub.lowercased())

        let trimmed = beforeText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLower = Self.foldDiacritics(trimmed.lowercased())
        let flagshipIds = [
            "pogo_interact_gift",
            "pogo_remotetrade",
            "pogo_shiny", "pogo_lucky", "pogo_xxl", "pogo_xxs", "pogo_shadow", "pogo_purified", "pogo_hundo"
        ]
        let isFullPokedexProfileQuery = trimmed.count > 24 && trimmed.contains(",") && trimmed.last?.isNumber == true
        let isStandingShortcutQuery = [
            "interaction&cadeau", "interactable&giftable", "remotetrade",
            "interaction", "interactable", "cadeau", "giftable"
        ].contains(trimmedLower)

        if query.isEmpty || isFullPokedexProfileQuery || isStandingShortcutQuery {
            if trimmed.isEmpty || isFullPokedexProfileQuery || isStandingShortcutQuery {
                // Lead with single combined `interaction&cadeau` FIRST right before the 7 live-synced PogoSphere profile search keywords + `RemoteTrade`!
                var ordered: [KaonaPogoChip] = []
                for pid in flagshipIds {
                    if let hit = all.first(where: { $0.id == pid }) {
                        ordered.append(hit)
                    }
                }
                return ordered
            } else {
                let chainIds = [
                    "pogo_interact_gift", "pogo_remotetrade",
                    "qual_shiny", "qual_shadow", "qual_traded", "qual_fav",
                    "tag_3star", "stat_dist100",
                    "qual_legendary", "qual_mythical", "qual_lucky", "qual_dynamax",
                    "qual_gigamax", "qual_xxl", "qual_xxs", "move_special"
                ]
                var ordered: [KaonaPogoChip] = []
                for cid in chainIds {
                    if let hit = all.first(where: { $0.id == cid }) {
                        ordered.append(hit)
                    }
                }
                return ordered
            }
        }

        var exactPrefixHits: [KaonaPogoChip] = []
        var aliasOrSubstringHits: [KaonaPogoChip] = []

        for chip in all {
            let insFolded = Self.foldDiacritics(chip.insertString.lowercased())
            let lblFolded = Self.foldDiacritics(chip.label.lowercased())
            if insFolded.hasPrefix(query) || lblFolded.hasPrefix(query) {
                exactPrefixHits.append(chip)
            } else if chip.aliases.contains(where: { Self.foldDiacritics($0.lowercased()).hasPrefix(query) })
                        || insFolded.contains(query)
                        || lblFolded.contains(query) {
                aliasOrSubstringHits.append(chip)
            }
        }
        return Array((exactPrefixHits + aliasOrSubstringHits).prefix(14))
    }

    private static func foldDiacritics(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR"))
    }

    // MARK: - Complete Localized Catalog (only when a PogoSphere profile is chosen)
    public static func catalog(for lang: KaonaUILanguage) -> [KaonaPogoChip] {
        guard KaonaSharedConfig.isPokemonGoAuthorizedUser else { return [] }
        let code = pogoLangKey(for: lang)
        let isFr = (code == "fr")

        // 0. Live-Synced Profile Search Keywords for the chosen PogoSphere username
        let myProfileChips = buildPogoProfileChips(code: code, isFr: isFr)

        // 1. Operators (`&`, `,`, `!`, `!#`, `-`, `+`, `@`, `*`)
        let operators: [KaonaPogoChip] = [
            KaonaPogoChip(id: "op_and", category: .operators, label: "&", insertString: "&", subtitle: isFr ? "ET (les 2 conditions)" : "AND (both)"),
            KaonaPogoChip(id: "op_or", category: .operators, label: ",", insertString: ",", subtitle: isFr ? "OU (l’une ou l’autre)" : "OR (either)"),
            KaonaPogoChip(id: "op_not", category: .operators, label: "!", insertString: "!", subtitle: isFr ? "NON (exclure)" : "NOT (exclude)"),
            KaonaPogoChip(id: "op_untagged", category: .operators, label: "!#", insertString: "!#", subtitle: isFr ? "Non tagués" : "Untagged"),
            KaonaPogoChip(id: "op_range", category: .operators, label: "-", insertString: "-", subtitle: isFr ? "Plage (ex: âge0-7)" : "Range (e.g. age0-7)"),
            KaonaPogoChip(id: "op_family", category: .operators, label: "+", insertString: "+", subtitle: isFr ? "Famille d’évolution" : "Evolution family"),
            KaonaPogoChip(id: "op_move", category: .operators, label: "@", insertString: "@", subtitle: isFr ? "Attaque (@spécial)" : "Move (@special)"),
            KaonaPogoChip(id: "op_star", category: .operators, label: "*", insertString: "*", subtitle: isFr ? "Étoiles IV (0*..4*)" : "IV Stars (0*..4*)")
        ]

        // 2. PogoSphere Presets
        let presets = buildPogoSpherePresets(code: code, isFr: isFr)

        // 3. Qualities, Mega & Max
        let shinyTok = localizedToken(code, fr: "chromatique", en: "shiny", es: "variocolor", pt: "brilhante", it: "cromatico", de: "schillernd", ja: "色違い", zh: "異色", ko: "색이 다른", ru: "сияющие")
        let shadowTok = localizedToken(code, fr: "obscur", en: "shadow", es: "oscuro", pt: "sombroso", it: "ombra", de: "crypto", ja: "しゃどう", zh: "暗影", ko: "그림자", ru: "теневые")
        let purifiedTok = localizedToken(code, fr: "purifié", en: "purified", es: "purificado", pt: "purificado", it: "purificato", de: "erlöst", ja: "らいと", zh: "淨化", ko: "정화", ru: "очищенные")
        let luckyTok = localizedToken(code, fr: "chanceux", en: "lucky", es: "suerte", pt: "sortudo", it: "fortunato", de: "glücks", ja: "キラ", zh: "キラ", ko: "반짝반짝", ru: "удачливые")
        let legTok = localizedToken(code, fr: "légendaire", en: "legendary", es: "legendario", pt: "lendário", it: "leggendario", de: "legendär", ja: "伝説のポケモン", zh: "傳說的寶可夢", ko: "전설의 포켓몬", ru: "легендарные")
        let mythTok = localizedToken(code, fr: "fabuleux", en: "mythical", es: "singular", pt: "mítico", it: "misterioso", de: "mysteriös", ja: "まぼろし", zh: "幻", ko: "환상", ru: "мифические")
        let ubTok = localizedToken(code, fr: "ultra-chimère", en: "ultra beast", es: "ultraente", pt: "ultracriatura", it: "ultracreatura", de: "ultrabestie", ja: "ウルトラビースト", zh: "究極異獸", ko: "울트라비스트", ru: "ультрачудовища")
        let costumeTok = localizedToken(code, fr: "costume", en: "costume", es: "disfraz", pt: "traje", it: "costume", de: "kostümiert", ja: "とくべつ", zh: "特殊", ko: "특별", ru: "костюм")
        let favTok = localizedToken(code, fr: "favori", en: "favorite", es: "favorito", pt: "favorito", it: "preferiti", de: "favorit", ja: "お気に入り", zh: "我的最愛", ko: "즐겨찾기", ru: "избранные")
        let tradedTok = localizedToken(code, fr: "échangé", en: "traded", es: "intercambiados", pt: "trocado", it: "scambiato", de: "getauscht", ja: "こうかん", zh: "交換", ko: "교환", ru: "обменянные")
        let evolveTok = localizedToken(code, fr: "évoluer", en: "evolve", es: "evolucionar", pt: "evoluir", it: "evolvi", de: "entwickeln", ja: "進化", zh: "進化", ko: "진화", ru: "эволюция")
        let gigaTok = localizedToken(code, fr: "gigamax", en: "gigantamax", es: "gigamax", pt: "gigamax", it: "gigamax", de: "gigadynamax", ja: "キョダイマックス", zh: "超極巨化", ko: "거다이맥스", ru: "гигантамакс")
        let megaTok = isFr ? "mégaévoluer" : "megaevolve"
        let bgTok = isFr ? "fond" : "background"

        let qualities: [KaonaPogoChip] = [
            KaonaPogoChip(id: "tag_3star", category: .qualities, label: "3*", insertString: "3*", subtitle: isFr ? "Évaluation 3 étoiles" : "3-star appraisal", aliases: ["3*"]),
            KaonaPogoChip(id: "tag_0star", category: .qualities, label: "0*", insertString: "0*", subtitle: isFr ? "Évaluation 0 étoile" : "0-star appraisal", aliases: ["0*"]),
            KaonaPogoChip(id: "qual_shiny", category: .qualities, label: shinyTok, insertString: shinyTok, subtitle: isFr ? "Pokémon chromatique" : "Shiny Pokémon", aliases: ["shiny", "chromatique", "chroma"], iconKind: .shiny),
            KaonaPogoChip(id: "qual_shadow", category: .qualities, label: shadowTok, insertString: shadowTok, subtitle: isFr ? "Pokémon Obscur" : "Shadow Pokémon", aliases: ["shadow", "obscur", "crypto"], iconKind: .shadow),
            KaonaPogoChip(id: "qual_purified", category: .qualities, label: purifiedTok, insertString: purifiedTok, subtitle: isFr ? "Pokémon Purifié" : "Purified Pokémon", aliases: ["purified", "purifie", "purifié"], iconKind: .purified),
            KaonaPogoChip(id: "qual_lucky", category: .qualities, label: luckyTok, insertString: luckyTok, subtitle: isFr ? "Pokémon Chanceux" : "Lucky Pokémon", aliases: ["lucky", "chanceux"], iconKind: .lucky),
            KaonaPogoChip(id: "qual_legendary", category: .qualities, label: legTok, insertString: legTok, subtitle: isFr ? "Pokémon Légendaire" : "Legendary Pokémon", aliases: ["legendary", "legendaire"]),
            KaonaPogoChip(id: "qual_mythical", category: .qualities, label: mythTok, insertString: mythTok, subtitle: isFr ? "Pokémon Fabuleux" : "Mythical Pokémon", aliases: ["mythical", "fabuleux"]),
            KaonaPogoChip(id: "qual_ub", category: .qualities, label: ubTok, insertString: ubTok, subtitle: isFr ? "Ultra-Chimère" : "Ultra Beast", aliases: ["ultra", "chimere", "beast"]),
            KaonaPogoChip(id: "qual_dynamax", category: .qualities, label: "dynamax", insertString: "dynamax", subtitle: "Dynamax", aliases: ["dynamax", "dmax", "max"], iconKind: .dynamax),
            KaonaPogoChip(id: "qual_gigamax", category: .qualities, label: gigaTok, insertString: gigaTok, subtitle: "Gigamax / Gigantamax", aliases: ["gigamax", "gigantamax", "gmax"], iconKind: .dynamax),
            KaonaPogoChip(id: "qual_mega", category: .qualities, label: megaTok, insertString: megaTok, subtitle: isFr ? "Peut Méga-Évoluer" : "Can Mega Evolve", aliases: ["mega", "méga"], iconKind: .mega),
            KaonaPogoChip(id: "qual_evolve", category: .qualities, label: evolveTok, insertString: evolveTok, subtitle: isFr ? "Prêt à évoluer" : "Can evolve", aliases: ["evolve", "evoluer"]),
            KaonaPogoChip(id: "qual_costume", category: .qualities, label: costumeTok, insertString: costumeTok, subtitle: isFr ? "Pokémon costumé" : "Costumed Pokémon", aliases: ["costume"]),
            KaonaPogoChip(id: "qual_bg", category: .qualities, label: bgTok, insertString: bgTok, subtitle: isFr ? "Fond spécial / lieu" : "Special / Location background", aliases: ["fond", "background"]),
            KaonaPogoChip(id: "qual_xxl", category: .qualities, label: "XXL", insertString: "xxl", subtitle: isFr ? "Très grand (XXL)" : "Extra Large (XXL)", aliases: ["xxl"], iconKind: .xxl),
            KaonaPogoChip(id: "qual_xxs", category: .qualities, label: "XXS", insertString: "xxs", subtitle: isFr ? "Très petit (XXS)" : "Extra Small (XXS)", aliases: ["xxs"], iconKind: .xxs),
            KaonaPogoChip(id: "qual_fav", category: .qualities, label: favTok, insertString: favTok, subtitle: isFr ? "Marqué en favori" : "Marked as favorite", aliases: ["favori", "favorite", "fav"], iconKind: .favorite),
            KaonaPogoChip(id: "qual_traded", category: .qualities, label: tradedTok, insertString: tradedTok, subtitle: isFr ? "Obtenu par échange" : "Received via trade", aliases: ["traded", "echange", "échangé"], iconKind: .traded)
        ]

        // 4. Stats, How Obtained & Moves
        let agePrefix = localizedToken(code, fr: "âge", en: "age", es: "edad", pt: "idade", it: "età", de: "alter", ja: "日数", zh: "日數", ko: "일수", ru: "возраст")
        let distPrefix = localizedToken(code, fr: "distance", en: "distance", es: "distancia", pt: "distância", it: "distanza", de: "entfernung", ja: "きょり", zh: "距離", ko: "거리", ru: "нарасстоянии")
        let yearPrefix = localizedToken(code, fr: "année", en: "year", es: "año", pt: "ano", it: "anno", de: "jahr", ja: "年", zh: "年", ko: "연도", ru: "год")
        let cpPrefix = localizedToken(code, fr: "pc", en: "cp", es: "pc", pt: "pc", it: "pl", de: "wp", ja: "cp", zh: "cp", ko: "cp", ru: "бс")
        let hatchedTok = localizedToken(code, fr: "éclos", en: "hatched", es: "eclosionado", pt: "chocado", it: "dauovo", de: "ausgebrütet", ja: "ふか", zh: "孵化", ko: "부화", ru: "вылупились")
        let researchTok = localizedToken(code, fr: "étude", en: "research", es: "investigación", pt: "pesquisa", it: "ricerca", de: "forschung", ja: "リサーチ", zh: "調查", ko: "리서치", ru: "квест")
        let raidTok = localizedToken(code, fr: "raid", en: "raid", es: "incursión", pt: "reide", it: "raid", de: "raid", ja: "レイド", zh: "團體戰", ko: "레이드", ru: "рейд")
        let specTok = localizedToken(code, fr: "@spécial", en: "@special", es: "@especial", pt: "@especial", it: "@speciale", de: "@spezial", ja: "@わざ", zh: "@特別", ko: "@기술", ru: "@особые")
        let spec1Tok = localizedToken(code, fr: "@1spécial", en: "@1special", es: "@1especial", pt: "@1especial", it: "@1speciale", de: "@1spezial", ja: "@1わざ", zh: "@1特別", ko: "@1기술", ru: "@1особые")
        let spec2Tok = localizedToken(code, fr: "@2spécial", en: "@2special", es: "@2especial", pt: "@2especial", it: "@2speciale", de: "@2spezial", ja: "@2わざ", zh: "@2特別", ko: "@2기술", ru: "@2особые")
        let atk4 = isFr ? "4attaque" : "4attack"
        let def4 = isFr ? "4défense" : "4defense"
        let hp4 = isFr ? "4pv" : "4hp"

        let stats: [KaonaPogoChip] = [
            KaonaPogoChip(id: "stat_age0_7", category: .stats, label: "\(agePrefix)0-7", insertString: "\(agePrefix)0-7", subtitle: isFr ? "Capturés cette semaine" : "Caught last 7 days", aliases: ["age", "âge"]),
            KaonaPogoChip(id: "stat_age0_30", category: .stats, label: "\(agePrefix)0-30", insertString: "\(agePrefix)0-30", subtitle: isFr ? "Capturés ce mois-ci" : "Caught last 30 days", aliases: ["age0-30", "âge0-30"]),
            KaonaPogoChip(id: "stat_dist100", category: .stats, label: "\(distPrefix)100-", insertString: "\(distPrefix)100-", subtitle: isFr ? "Distance ≥ 100 km (Bonbon XL garanti)" : "Caught ≥ 100 km away (XL trade)", aliases: ["distance", "xl", "100km"]),
            KaonaPogoChip(id: "stat_cp1500", category: .stats, label: "\(cpPrefix)-1500", insertString: "\(cpPrefix)-1500", subtitle: isFr ? "Ligue Super (≤ 1500 PC)" : "Great League (≤ 1500 CP)", aliases: ["pc", "cp", "1500", "super"], iconKind: .pvp),
            KaonaPogoChip(id: "stat_cp2500", category: .stats, label: "\(cpPrefix)-2500", insertString: "\(cpPrefix)-2500", subtitle: isFr ? "Ligue Hyper (≤ 2500 PC)" : "Ultra League (≤ 2500 CP)", aliases: ["pc2500", "cp2500", "2500", "hyper"], iconKind: .pvp),
            KaonaPogoChip(id: "stat_4atk", category: .stats, label: atk4, insertString: atk4, subtitle: isFr ? "Attaque 15/15" : "15/15 Attack", aliases: ["4attaque", "4attack", "attaque", "attack"]),
            KaonaPogoChip(id: "stat_4def", category: .stats, label: def4, insertString: def4, subtitle: isFr ? "Défense 15/15" : "15/15 Defense", aliases: ["4defense", "defense", "défense"]),
            KaonaPogoChip(id: "stat_4hp", category: .stats, label: hp4, insertString: hp4, subtitle: isFr ? "PV 15/15" : "15/15 HP", aliases: ["4pv", "4hp", "pv", "hp"]),
            KaonaPogoChip(id: "stat_year_lucky", category: .stats, label: "\(yearPrefix)2016-2019", insertString: "\(yearPrefix)2016-2019", subtitle: isFr ? "Anciens Pokémon (Chanceux garanti)" : "Guaranteed Lucky years", aliases: ["annee", "year", "2016", "2019"], iconKind: .lucky),
            KaonaPogoChip(id: "obt_raid", category: .stats, label: raidTok, insertString: raidTok, subtitle: isFr ? "Obtenu en Raid" : "Caught in Raid", aliases: ["raid"]),
            KaonaPogoChip(id: "obt_hatched", category: .stats, label: hatchedTok, insertString: hatchedTok, subtitle: isFr ? "Éclos d’un Œuf" : "Hatched from Egg", aliases: ["eclos", "hatched", "oeuf", "egg"]),
            KaonaPogoChip(id: "obt_research", category: .stats, label: researchTok, insertString: researchTok, subtitle: isFr ? "Obtenu via Étude" : "From Research", aliases: ["etude", "research"]),
            KaonaPogoChip(id: "obt_rocket", category: .stats, label: "rocket", insertString: "rocket", subtitle: "Team GO Rocket", aliases: ["rocket"], iconKind: .shadow),
            KaonaPogoChip(id: "move_special", category: .stats, label: specTok, insertString: specTok, subtitle: isFr ? "Toutes attaques Élite (CT Élite)" : "All Elite TM moves", aliases: ["@special", "@spécial", "elite", "legacy"]),
            KaonaPogoChip(id: "move_special1", category: .stats, label: spec1Tok, insertString: spec1Tok, subtitle: isFr ? "Attaque immédiate Élite" : "Elite Fast Move", aliases: ["@1", "@1special"]),
            KaonaPogoChip(id: "move_special2", category: .stats, label: spec2Tok, insertString: spec2Tok, subtitle: isFr ? "Attaque chargée Élite" : "Elite Charged Move", aliases: ["@2", "@2special"])
        ]

        // 5. Friends List Keywords
        let interactTok = localizedToken(code, fr: "interaction", en: "interactable", es: "interacción", pt: "interagir", it: "interagisci", de: "interaktionsfähig", ja: "インタラクト", zh: "互動", ko: "상호작용", ru: "общающиеся")
        let giftTok = localizedToken(code, fr: "cadeau", en: "giftable", es: "regalo", pt: "presenteável", it: "regala", de: "schenkbar", ja: "ギフト", zh: "禮物", ko: "선물", ru: "подарок")
        let friendLvl = localizedToken(code, fr: "niveauamitié", en: "friendlevel", es: "nivelamistad", pt: "níveldeamizade", it: "livelloamicizia", de: "Freundeslevel", ja: "仲良し度", zh: "友誼等級", ko: "우정레벨", ru: "уровеньдружбы")

        let friends: [KaonaPogoChip] = [
            KaonaPogoChip(id: "friend_interact", category: .friends, label: isFr ? "Interaction" : "Interactable", insertString: interactTok, subtitle: isFr ? "Amis sans interaction aujourd’hui" : "No interaction yet today", aliases: ["interaction", "interactable", "ami"], iconKind: .interaction),
            KaonaPogoChip(id: "friend_gift", category: .friends, label: isFr ? "Cadeau" : "Giftable", insertString: giftTok, subtitle: isFr ? "Amis pouvant recevoir un cadeau" : "Can receive a gift", aliases: ["cadeau", "gift", "giftable"], iconKind: .gift),
            KaonaPogoChip(id: "friend_lucky", category: .friends, label: isFr ? "Amis Chanceux" : "Lucky Friends", insertString: luckyTok, subtitle: isFr ? "Amis Chanceux" : "Lucky Friends", aliases: ["chanceux", "lucky"], iconKind: .lucky),
            KaonaPogoChip(id: "friend_remote", category: .friends, label: "remotetrade", insertString: "remotetrade", subtitle: isFr ? "Éligibles échange à distance" : "Remote-trade eligible", aliases: ["remotetrade", "remote", "distance"], iconKind: .remoteTrade),
            KaonaPogoChip(id: "friend_lvl5", category: .friends, label: "\(friendLvl)5", insertString: "\(friendLvl)5", subtitle: isFr ? "Amis pour Toujours (Niveau 5)" : "Forever Friends (Level 5)", aliases: ["niveauamitie5", "friendlevel5", "forever"], iconKind: .friendLevel),
            KaonaPogoChip(id: "friend_lvl4", category: .friends, label: "\(friendLvl)4", insertString: "\(friendLvl)4", subtitle: isFr ? "Meilleurs Amis (Niveau 4)" : "Best Friends (Level 4)", aliases: ["niveauamitie4", "friendlevel4", "best"], iconKind: .friendLevel),
            KaonaPogoChip(id: "friend_lvl3", category: .friends, label: "\(friendLvl)3", insertString: "\(friendLvl)3", subtitle: isFr ? "Super Amis (Niveau 3)" : "Ultra Friends (Level 3)", aliases: ["niveauamitie3", "friendlevel3"], iconKind: .friendLevel),
            KaonaPogoChip(id: "friend_lvl2_3", category: .friends, label: "\(friendLvl)2-3", insertString: "\(friendLvl)2-3", subtitle: isFr ? "Plage Niveau 2 à 3" : "Level 2–3 range", aliases: ["niveauamitie2-3", "friendlevel2-3"], iconKind: .friendLevel),
            KaonaPogoChip(id: "friend_lvl1", category: .friends, label: "\(friendLvl)1", insertString: "\(friendLvl)1", subtitle: isFr ? "Bons Amis (Niveau 1)" : "Good Friends (Level 1)", aliases: ["niveauamitie1", "friendlevel1"], iconKind: .friendLevel)
        ]

        return operators + myProfileChips + presets + qualities + stats + friends
    }

    // Exact 1:1 `missingKeyword(attr, ids, lang)` implementation from PogoSphere profile pages + daily `Interaction` & `Cadeau` placed FIRST!
    private static func buildPogoProfileChips(code: String, isFr: Bool) -> [KaonaPogoChip] {
        let missingMap = cachedPogoProfileSnapshot()?.missingByAttr ?? [:]

        let interactTok = localizedToken(code, fr: "interaction", en: "interactable", es: "interacción", pt: "interagir", it: "interagisci", de: "interaktionsfähig", ja: "インタラクト", zh: "互動", ko: "상호작용", ru: "общающиеся")
        let giftTok = localizedToken(code, fr: "cadeau", en: "giftable", es: "regalo", pt: "presenteável", it: "regala", de: "schenkbar", ja: "ギフト", zh: "禮物", ko: "선물", ru: "подарок")

        // Exact PogoSphere `SEARCH_KEYWORDS` tokens (preserving case where PogoSphere uses uppercase `XXL`, `XXS`, `Schillernd`, `Crypto`, `Brilhante`, `Trocado`)
        let tradedWord = localizedToken(code, fr: "échangé", en: "traded", es: "intercambiados", pt: "Trocado", it: "scambiato", de: "getauscht", ja: "こうかん", zh: "交換", ko: "교환", ru: "обменянные")
        let shinyWord = localizedToken(code, fr: "chromatique", en: "shiny", es: "variocolor", pt: "Brilhante", it: "cromatico", de: "Schillernd", ja: "色違い", zh: "異色", ko: "색이 다른", ru: "сияющие")
        let purifiedWord = localizedToken(code, fr: "purifié", en: "purified", es: "purificado", pt: "purificado", it: "purificato", de: "erlöst", ja: "らいと", zh: "淨化", ko: "정화", ru: "очищенные")
        let shadowWord = localizedToken(code, fr: "obscur", en: "shadow", es: "oscuro", pt: "Sombroso", it: "ombra", de: "Crypto", ja: "しゃどう", zh: "暗影", ko: "그림자", ru: "теневые")

        let notTradedPrefix = "!\(tradedWord)&"

        // 1. Place single combined `interaction&cadeau` FIRST right before `Shiny`!
        let combinedInteractGift = "\(interactTok)&\(giftTok)"
        var chips: [KaonaPogoChip] = [
            KaonaPogoChip(
                id: "pogo_interact_gift",
                category: .myProfile,
                label: combinedInteractGift,
                insertString: combinedInteractGift,
                subtitle: isFr ? "Amis sans interaction pouvant recevoir un cadeau" : "Interactable & giftable friends",
                isPresetFullQuery: false,
                aliases: ["interaction&cadeau", "interactable&giftable", "interaction", "cadeau", "interactable", "giftable"],
                iconKind: .interactionGift
            ),
            KaonaPogoChip(
                id: "pogo_remotetrade",
                category: .myProfile,
                label: "remotetrade",
                insertString: "remotetrade",
                subtitle: isFr ? "Tag raccourci / Échange à distance" : "remotetrade tag / filter",
                isPresetFullQuery: false,
                aliases: ["remotetrade", "remote", "trade", "distance", "echange"],
                iconKind: .remoteTrade
            )
        ]

        struct Spec {
            let attr: String
            let chipId: String
            let titleFr: String
            let titleEn: String
            let prefix: String
            let aliases: [String]
            let iconKind: KaonaPogoIconKind
        }

        let specs: [Spec] = [
            Spec(attr: "shiny", chipId: "pogo_shiny", titleFr: "Shiny", titleEn: "Shiny", prefix: "\(shinyWord)&\(notTradedPrefix)", aliases: ["shiny", "chromatique"], iconKind: .shiny),
            Spec(attr: "lucky", chipId: "pogo_lucky", titleFr: "Chanceux", titleEn: "Lucky", prefix: notTradedPrefix, aliases: ["chanceux", "lucky"], iconKind: .lucky),
            Spec(attr: "xxl", chipId: "pogo_xxl", titleFr: "XXL", titleEn: "XXL", prefix: "XXL&\(notTradedPrefix)", aliases: ["xxl"], iconKind: .xxl),
            Spec(attr: "xxs", chipId: "pogo_xxs", titleFr: "XXS", titleEn: "XXS", prefix: "XXS&\(notTradedPrefix)", aliases: ["xxs"], iconKind: .xxs),
            Spec(attr: "shadow", chipId: "pogo_shadow", titleFr: "Obscur", titleEn: "Shadow", prefix: "\(shadowWord)&", aliases: ["obscur", "shadow"], iconKind: .shadow),
            Spec(attr: "purified", chipId: "pogo_purified", titleFr: "Purifié", titleEn: "Purified", prefix: "\(purifiedWord)&\(notTradedPrefix)", aliases: ["purifie", "purifié", "purified"], iconKind: .purified),
            Spec(attr: "hundo", chipId: "pogo_hundo", titleFr: "100%", titleEn: "100%", prefix: "4*&\(notTradedPrefix)", aliases: ["100%", "100", "hundo", "4*"], iconKind: .hundo)
        ]

        for s in specs {
            guard let ids = missingMap[s.attr], !ids.isEmpty else { continue }
            let joinedIds = ids.map(String.init).joined(separator: ",")
            let fullQuery = s.prefix + joinedIds
            let baseTitle = isFr ? s.titleFr : s.titleEn
            let sub = isFr
                ? "Profil \(profileUsername) · \(ids.count) manquants"
                : "\(profileUsername) profile · \(ids.count) missing"
            chips.append(
                KaonaPogoChip(
                    id: s.chipId,
                    category: .myProfile,
                    label: "\(baseTitle) (\(ids.count))",
                    insertString: fullQuery,
                    subtitle: sub,
                    isPresetFullQuery: true,
                    aliases: s.aliases,
                    iconKind: s.iconKind
                )
            )
        }
        return chips
    }

    private static func buildPogoSpherePresets(code: String, isFr: Bool) -> [KaonaPogoChip] {
        // Exclude `hundo`, `unsorted`, and `trash` so ONLY the user's PogoSphere profile `100%` (`pogo_hundo`) is kept without clutter!
        let excludedPresetIds: Set<String> = ["hundo", "unsorted", "trash"]
        let remote = cachedRemoteKeywords().filter { !($0.id.hasPrefix("friends-")) && !excludedPresetIds.contains($0.id) }
        if !remote.isEmpty {
            var dynamicPresets: [KaonaPogoChip] = remote.compactMap { item in
                let name = item.name?[code] ?? item.name?["en"] ?? item.name?["fr"] ?? item.id
                let str = item.string?[code] ?? item.string?["en"] ?? item.string?["fr"] ?? ""
                let desc = item.desc?[code] ?? item.desc?["en"] ?? item.desc?["fr"] ?? ""
                guard !str.isEmpty else { return nil }
                let icon: KaonaPogoIconKind? = {
                    switch item.id {
                    case "purify1000": return .purified
                    case "evo12": return .candy
                    case "near-perfect", "sub-perfect": return .hundo
                    default: return nil
                    }
                }()
                return KaonaPogoChip(
                    id: "preset_\(item.id.replacingOccurrences(of: "-", with: "_"))",
                    category: .presets,
                    label: name,
                    insertString: str,
                    subtitle: desc,
                    isPresetFullQuery: true,
                    aliases: [item.id, name],
                    iconKind: icon
                )
            }
            let pvpStr = isFr ? "0-1attaque&3-4défense&3-4pv" : "0-1attack&3-4defense&3-4hp"
            dynamicPresets.append(
                KaonaPogoChip(
                    id: "preset_pvp",
                    category: .presets,
                    label: isFr ? "IV PvP (Ligue Super/Hyper)" : "PvP IVs (GL/UL)",
                    insertString: pvpStr,
                    subtitle: isFr ? "Faible attaque + haute défense & PV" : "Low attack + high defense & HP",
                    isPresetFullQuery: true,
                    aliases: ["pvp", "ligue", "gbl"],
                    iconKind: .pvp
                )
            )
            return dynamicPresets
        }

        let nearPerfectFr = "!#&!#,3attaque&!#,4défense&!#,4pv&!#,4attaque&!#,4attaque,3attaque&!#,4attaque,4défense&!#,4attaque,4pv&!#,3défense&!#,3défense,3attaque&!#,3défense,4défense&!#,3défense,4pv&!#,4pv&!#,4pv,3attaque&!#,4pv,4défense&!#,4pv&4attaque,!#&4attaque,!#,3attaque&4attaque,!#,4défense&4attaque,!#,4pv&4attaque,!#&4attaque,3attaque&4attaque,4défense&4attaque,4pv&4attaque,3défense,!#&4attaque,3défense,3attaque&4attaque,3défense,4défense&4attaque,3défense,4pv&4attaque,4pv,!#&4attaque,4pv,3attaque&4attaque,4pv,4défense&4attaque,4pv&4défense,!#&4défense,!#,3attaque&4défense,!#&4défense,!#,4pv&4défense,4attaque,!#&4défense,4attaque,3attaque&4défense,4attaque&4défense,4attaque,4pv&4défense,3défense,!#&4défense,3défense,3attaque&4défense,3défense&4défense,3défense,4pv&4défense,4pv,!#&4défense,4pv,3attaque&4défense,4pv&4défense,4pv&3pv,!#&3pv,!#,3attaque&3pv,!#,4défense&3pv,!#,4pv&3pv,4attaque,!#&3pv,4attaque,3attaque&3pv,4attaque,4défense&3pv,4attaque,4pv&3pv,3défense,!#&3pv,3défense,3attaque&3pv,3défense,4défense&3pv,3défense,4pv&3pv,4pv,!#&3pv,4pv,3attaque&3pv,4pv,4défense&3pv,4pv"
        let nearPerfectEn = "!#&!#,3attack&!#,4defense&!#,4hp&!#,4attack&!#,4attack,3attack&!#,4attack,4defense&!#,4attack,4hp&!#,3defense&!#,3defense,3attack&!#,3defense,4defense&!#,3defense,4hp&!#,4hp&!#,4hp,3attack&!#,4hp,4defense&!#,4hp&4attack,!#&4attack,!#,3attack&4attack,!#,4defense&4attack,!#,4hp&4attack,!#&4attack,3attack&4attack,4defense&4attack,4hp&4attack,3defense,!#&4attack,3defense,3attack&4attack,3defense,4defense&4attack,3defense,4hp&4attack,4hp,!#&4attack,4hp,3attack&4attack,4hp,4defense&4attack,4hp&4defense,!#&4defense,!#,3attack&4defense,!#&4defense,!#,4hp&4defense,4attack,!#&4defense,4attack,3attack&4defense,4attack&4defense,4attack,4hp&4defense,3defense,!#&4defense,3defense,3attack&4defense,3defense&4defense,3defense,4hp&4defense,4hp,!#&4defense,4hp,3attack&4defense,4hp&4defense,4hp&3hp,!#&3hp,!#,3attack&3hp,!#,4defense&3hp,!#,4hp&3hp,4attack,!#&3hp,4attack,3attack&3hp,4attack,4defense&3hp,4attack,4hp&3hp,3defense,!#&3hp,3defense,3attack&3hp,3defense,4defense&3hp,3defense,4hp&3hp,4hp,!#&3hp,4hp,3attack&3hp,4hp,4defense&3hp,4hp"

        let bottleCapFr = "!#&!#,3attaque&!#,3défense&!#,4pv&!#,4attaque&!#,4attaque,3attaque&!#,4attaque,3défense&!#,4attaque,4pv&!#,3défense&!#,3défense,3attaque&!#,3défense&!#,3défense,4pv&!#,3pv&!#,3pv,3attaque&!#,3pv,3défense&!#,3pv,4pv&3attaque,!#&3attaque,!#&3attaque,!#,3défense&3attaque,!#,4pv&3attaque,4attaque,!#&3attaque,4attaque&3attaque,4attaque,3défense&3attaque,4attaque,4pv&3attaque,3défense,!#&3attaque,3défense&3attaque,3défense&3attaque,3défense,4pv&3attaque,3pv,!#&3attaque,3pv&3attaque,3pv,3défense&3attaque,3pv,4pv&4défense,!#&4défense,!#,3attaque&4défense,!#,3défense&4défense,!#,4pv&4défense,4attaque,!#&4défense,4attaque,3attaque&4défense,4attaque,3défense&4défense,4attaque,4pv&4défense,3défense,!#&4défense,3défense,3attaque&4défense,3défense&4défense,3défense,4pv&4défense,3pv,!#&4défense,3pv,3attaque&4défense,3pv,3défense&4défense,3pv,4pv&3pv,!#&3pv,!#,3attaque&3pv,!#,3défense&3pv,!#,4pv&3pv,4attaque,!#&3pv,4attaque,3attaque&3pv,4attaque,3défense&3pv,4attaque,4pv&3pv,3défense,!#&3pv,3défense,3attaque&3pv,3défense&3pv,3défense,4pv&3pv,!#&3pv,3attaque&3pv,3défense&3pv,4pv"
        let bottleCapEn = "!#&!#,3attack&!#,3defense&!#,4HP&!#,4attack&!#,4attack,3attack&!#,4attack,3defense&!#,4attack,4HP&!#,3defense&!#,3defense,3attack&!#,3defense&!#,3defense,4HP&!#,3HP&!#,3HP,3attack&!#,3HP,3defense&!#,3HP,4HP&3attack,!#&3attack,!#&3attack,!#,3defense&3attack,!#,4HP&3attack,4attack,!#&3attack,4attack&3attack,4attack,3defense&3attack,4attack,4HP&3attack,3defense,!#&3attack,3defense&3attack,3defense&3attack,3defense,4HP&3attack,3HP,!#&3attack,3HP&3attack,3HP,3defense&3attack,3HP,4HP&4defense,!#&4defense,!#,3attack&4defense,!#,3defense&4defense,!#,4HP&4defense,4attack,!#&4defense,4attack,3attack&4defense,4attack,3defense&4defense,4attack,4HP&4defense,3defense,!#&4defense,3defense,3attack&4defense,3defense&4defense,3defense,4HP&4defense,3HP,!#&4defense,3HP,3attack&4defense,3HP,3defense&4defense,3HP,4HP&3HP,!#&3HP,!#,3attack&3HP,!#,3defense&3HP,!#,4HP&3HP,4attack,!#&3HP,4attack,3attack&3HP,4attack,3defense&3HP,4attack,4HP&3HP,3defense,!#&3HP,3defense,3attack&3HP,3defense&3HP,3defense,4HP&3HP,!#&3HP,3attack&3HP,3defense&3HP,4HP"

        return [
            KaonaPogoChip(
                id: "preset_zero",
                category: .presets,
                label: "0% (Nundo)",
                insertString: isFr ? "!#&0attaque&0défense&0pv" : "!#&0attack&0defense&0hp",
                subtitle: isFr ? "Pokémon 0/0/0 non tagués" : "Untagged 0/0/0 nundos",
                isPresetFullQuery: true,
                aliases: ["nundo", "0%", "zero"]
            ),
            KaonaPogoChip(
                id: "preset_near_perfect",
                category: .presets,
                label: isFr ? "Presque parfait" : "Near-Perfect",
                insertString: isFr ? nearPerfectFr : nearPerfectEn,
                subtitle: isFr ? "Au moins une stat 15 et les autres 13–15" : "At least one 15 stat & others 13–15",
                isPresetFullQuery: true,
                aliases: ["presque", "near", "98", "96"],
                iconKind: .hundo
            ),
            KaonaPogoChip(
                id: "preset_sub_perfect",
                category: .presets,
                label: isFr ? "Candidats Capsule" : "Bottle Cap",
                insertString: isFr ? bottleCapFr : bottleCapEn,
                subtitle: isFr ? "Deux stats parfaites (candidats Capsule)" : "Two perfect stats (Bottle Cap candidates)",
                isPresetFullQuery: true,
                aliases: ["capsule", "bottle"],
                iconKind: .hundo
            ),
            KaonaPogoChip(
                id: "preset_pvp",
                category: .presets,
                label: isFr ? "IV PvP" : "PvP IVs",
                insertString: isFr ? "0-1attaque&3-4défense&3-4pv" : "0-1attack&3-4defense&3-4hp",
                subtitle: isFr ? "Profil PvP Ligue Super / Hyper" : "Great / Ultra League PvP IV profile",
                isPresetFullQuery: true,
                aliases: ["pvp", "ligue", "gbl"],
                iconKind: .pvp
            ),
            KaonaPogoChip(
                id: "preset_evo12",
                category: .presets,
                label: isFr ? "Évo 12 bonbons" : "12-Candy Evo",
                insertString: "10,13,16,265,293,519",
                subtitle: isFr ? "Évolutions à 12 bonbons (XP masse)" : "12-candy mass evolution XP",
                isPresetFullQuery: true,
                aliases: ["12", "evo12", "xp"],
                iconKind: .candy
            ),
            KaonaPogoChip(
                id: "preset_purify1000",
                category: .presets,
                label: isFr ? "Purif. 1000" : "1000-Dust Purify",
                insertString: isFr
                    ? "obscur&@fru&13-15,19-20,41-42,129-130,169,261-262,293-295,304-306,320-321,396-400,504-505,509-510,580-581"
                    : "shadow&@fru&13-15,19-20,41-42,129-130,169,261-262,293-295,304-306,320-321,396-400,504-505,509-510,580-581",
                subtitle: isFr ? "Obscurs à 1000 poussières à purifier" : "1000-stardust Shadow purifications",
                isPresetFullQuery: true,
                aliases: ["1000", "purif", "poussiere"],
                iconKind: .purified
            )
        ]
    }

    private static func pogoLangKey(for lang: KaonaUILanguage) -> String {
        switch lang {
        case .fr: return "fr"
        case .es: return "es"
        case .pt: return "pt"
        case .it: return "it"
        case .de: return "de"
        case .ja: return "ja"
        case .zh: return "zh"
        case .ko: return "ko"
        case .ru: return "ru"
        default: return "en"
        }
    }

    private static func localizedToken(
        _ code: String,
        fr: String,
        en: String,
        es: String,
        pt: String,
        it: String,
        de: String,
        ja: String,
        zh: String,
        ko: String,
        ru: String
    ) -> String {
        switch code {
        case "fr": return fr
        case "es": return es
        case "pt": return pt
        case "it": return it
        case "de": return de
        case "ja": return ja
        case "zh": return zh
        case "ko": return ko
        case "ru": return ru
        default: return en
        }
    }
}
