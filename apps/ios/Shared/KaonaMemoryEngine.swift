import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum KaonaMemoryFilterKind: String, CaseIterable, Identifiable, Codable {
    case all = "all"
    case history = "history"
    case note = "note"
    case conference = "conference"

    public var id: String { rawValue }

    public func title(for lang: KaonaUILanguage) -> String {
        switch self {
        case .all:
            return lang == .fr ? "Tout" : "All"
        case .history:
            return lang == .fr ? "💻 PC & Dictées" : "💻 PC & Dictations"
        case .note:
            return lang == .fr ? "📝 Notes" : "📝 Notes"
        case .conference:
            return lang == .fr ? "👥 Réunions" : "👥 Meetings"
        }
    }
}

public struct KaonaMemoryEntry: Codable, Identifiable, Equatable {
    public var id: String
    public var kind: String          // "history", "note", "conference"
    public var title: String
    public var content: String
    public var device: String        // "PC", "Mac", "iPhone"
    public var appName: String
    public var windowTitle: String
    public var createdAtISO: String
    public var timestampMs: Int64

    public init(
        id: String,
        kind: String,
        title: String,
        content: String,
        device: String,
        appName: String = "",
        windowTitle: String = "",
        createdAtISO: String,
        timestampMs: Int64
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.content = content
        self.device = device
        self.appName = appName
        self.windowTitle = windowTitle
        self.createdAtISO = createdAtISO
        self.timestampMs = timestampMs
    }

    public var sourceBadge: String {
        switch kind {
        case "conference":
            return "👥 Réunion"
        case "note":
            return "📝 Note"
        default:
            let lowerDev = device.lowercased()
            let icon = lowerDev.contains("iphone") || lowerDev.contains("ios")
                ? "📱"
                : (lowerDev.contains("mac") ? "🖥️" : "💻")
            if !appName.isEmpty && !device.contains(appName) {
                return "\(icon) \(device) • \(appName)"
            }
            return "\(icon) \(device)"
        }
    }

    public var formattedDateLabel: String {
        let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
        let cal = Calendar.current
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        if cal.isDateInToday(date) {
            return "Aujourd’hui \(tf.string(from: date))"
        } else if cal.isDateInYesterday(date) {
            return "Hier \(tf.string(from: date))"
        } else {
            let df = DateFormatter()
            df.locale = Locale(identifier: "fr_FR")
            df.dateFormat = "d MMM HH:mm"
            return df.string(from: date)
        }
    }
}

public struct KaonaMemoryAnswer: Codable, Equatable {
    public let question: String
    public let answerText: String
    public let sources: [KaonaMemoryEntry]
    public let engineUsed: String
    public let totalIndexedCount: Int

    public init(
        question: String,
        answerText: String,
        sources: [KaonaMemoryEntry],
        engineUsed: String,
        totalIndexedCount: Int
    ) {
        self.question = question
        self.answerText = answerText
        self.sources = sources
        self.engineUsed = engineUsed
        self.totalIndexedCount = totalIndexedCount
    }
}

@MainActor
public final class KaonaMemoryEngine: ObservableObject {
    public static let shared = KaonaMemoryEngine()

    @Published public private(set) var totalCount: Int = 0
    @Published public private(set) var recentPreviewEntries: [KaonaMemoryEntry] = []

    private var entries: [KaonaMemoryEntry] = []
    private var loadedFromDisk = false

    private static let maxDiskEntries = 2500
    private static let maxKeychainMirrorEntries = 140
    private static let keychainCompactKey = "kaona_memory_compact_v1"
    private static let keychainCountKey = "kaona_memory_total_count_v1"
    private static let ipcMemoryURL = URL(string: "http://127.0.0.1:28765/memory_ask")!
    private static let groqChatURL = URL(string: "https://api.groq.com/openai/v1/chat/completions")!

    private init() {
        loadIfNeeded()
    }

    private var diskCorpusURL: URL? {
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            return docs.appendingPathComponent("kaona_memory_corpus_v1.json")
        }
        return nil
    }

    public func loadIfNeeded() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true

        #if KAONA_MAIN_APP
        if let url = diskCorpusURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([KaonaMemoryEntry].self, from: data),
           !decoded.isEmpty {
            entries = decoded
        }
        #endif

        if entries.isEmpty,
           let kcData = KaonaSharedConfig.getSharedKeychainData(forKey: Self.keychainCompactKey),
           let decoded = try? JSONDecoder().decode([KaonaMemoryEntry].self, from: kcData),
           !decoded.isEmpty {
            entries = decoded
        }

        // Seed from existing savedHistory & savedNotes if corpus was empty on first launch
        if entries.isEmpty {
            seedFromSharedHistoryAndNotes()
        } else {
            refreshPublishedMetrics()
        }
    }

    public func reloadFromSharedMirror() {
        #if !KAONA_MAIN_APP
        if let kcData = KaonaSharedConfig.getSharedKeychainData(forKey: Self.keychainCompactKey),
           let decoded = try? JSONDecoder().decode([KaonaMemoryEntry].self, from: kcData),
           !decoded.isEmpty {
            entries = decoded
            refreshPublishedMetrics()
        }
        #endif
    }

    public func seedFromSharedHistoryAndNotes() {
        var batch: [KaonaMemoryEntry] = []
        for h in KaonaSharedConfig.savedHistory {
            let trimmed = h.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            batch.append(
                KaonaMemoryEntry(
                    id: "hist_\(h.id)",
                    kind: "history",
                    title: "",
                    content: trimmed,
                    device: h.device,
                    appName: "",
                    windowTitle: "",
                    createdAtISO: h.createdAtISO,
                    timestampMs: h.timestampMs
                )
            )
        }
        for n in KaonaSharedConfig.savedNotes {
            let trimmed = n.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty || !n.title.isEmpty else { continue }
            batch.append(
                KaonaMemoryEntry(
                    id: "note_\(n.id)",
                    kind: "note",
                    title: n.title,
                    content: trimmed,
                    device: "Kaona ID",
                    appName: "Notes",
                    windowTitle: n.title,
                    createdAtISO: n.createdAt,
                    timestampMs: n.timestampMs
                )
            )
        }
        if !batch.isEmpty {
            upsertBatch(batch, deletedIds: [])
        } else {
            refreshPublishedMetrics()
        }
    }

    public func upsertEntry(_ entry: KaonaMemoryEntry) {
        loadIfNeeded()
        upsertBatch([entry], deletedIds: [])
    }

    public func upsertBatch(_ incoming: [KaonaMemoryEntry], deletedIds: Set<String>) {
        loadIfNeeded()
        guard !incoming.isEmpty || !deletedIds.isEmpty else { return }

        var byId: [String: KaonaMemoryEntry] = [:]
        for existing in entries where !deletedIds.contains(existing.id) {
            byId[existing.id] = existing
        }
        for item in incoming where !deletedIds.contains(item.id) {
            let cleanContent = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanContent.isEmpty || !cleanTitle.isEmpty else { continue }
            byId[item.id] = item
        }

        var merged = Array(byId.values)
        merged.sort { $0.timestampMs > $1.timestampMs }
        if merged.count > Self.maxDiskEntries {
            merged = Array(merged.prefix(Self.maxDiskEntries))
        }
        entries = merged
        persistToDiskAndKeychain()
        refreshPublishedMetrics()
    }

    private func refreshPublishedMetrics() {
        #if KAONA_MAIN_APP
        totalCount = entries.count
        #else
        let kcCount = Int(KaonaSharedConfig.getSharedKeychainString(forKey: Self.keychainCountKey) ?? "0") ?? 0
        totalCount = max(kcCount, entries.count)
        #endif
        recentPreviewEntries = Array(entries.prefix(8))
    }

    private func persistToDiskAndKeychain() {
        #if KAONA_MAIN_APP
        if let url = diskCorpusURL,
           let encoded = try? JSONEncoder().encode(entries) {
            try? encoded.write(to: url, options: .atomic)
        }
        KaonaSharedConfig.setSharedKeychainString(String(entries.count), forKey: Self.keychainCountKey)
        #endif

        // Compact Keychain mirror so `KaonaSpeechKeyboard` has instant zero-app-switch fallback even when daemon is asleep
        let compactSlice: [KaonaMemoryEntry] = entries.prefix(Self.maxKeychainMirrorEntries).map { item in
            KaonaMemoryEntry(
                id: item.id,
                kind: item.kind,
                title: String(item.title.prefix(120)),
                content: String(item.content.prefix(380)),
                device: item.device,
                appName: String(item.appName.prefix(60)),
                windowTitle: String(item.windowTitle.prefix(90)),
                createdAtISO: item.createdAtISO,
                timestampMs: item.timestampMs
            )
        }
        if let kcEncoded = try? JSONEncoder().encode(compactSlice) {
            KaonaSharedConfig.setSharedKeychainData(kcEncoded, forKey: Self.keychainCompactKey)
        }
    }

    // MARK: - Hybrid Semantic + Lexical + Device/Temporal Retrieval
    private static let stopwords: Set<String> = [
        "le", "la", "les", "un", "une", "des", "du", "de", "d", "l", "et", "ou", "a", "au", "aux",
        "dans", "sur", "pour", "par", "avec", "sans", "ce", "cet", "cette", "ces", "mon", "ma", "mes",
        "ton", "ta", "tes", "son", "sa", "ses", "je", "j", "tu", "il", "elle", "on", "nous", "vous",
        "que", "qui", "quoi", "qu", "est", "ai", "as", "ete", "avoir", "etre", "fait", "faire",
        "dicte", "dictee", "dictees", "dit", "parle", "ecrit", "quand", "comment", "quel", "quelle",
        "quels", "quelles", "resume", "resumer", "trouve", "cherche", "montre", "rappelle", "moi",
        "the", "is", "are", "was", "were", "what", "when", "where", "did", "have", "from", "about",
        "my", "in", "on", "to", "for", "of", "and", "or", "with", "dictated", "said", "notes"
    ]

    private static func fold(_ raw: String) -> String {
        raw.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR")).lowercased()
    }

    private static func tokenize(_ raw: String) -> [String] {
        let folded = fold(raw)
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopwords.contains($0) }
    }

    public func searchRelevant(
        query: String,
        filterKind: KaonaMemoryFilterKind = .all,
        limit: Int = 14
    ) -> [KaonaMemoryEntry] {
        loadIfNeeded()
        reloadFromSharedMirror()
        if entries.isEmpty {
            seedFromSharedHistoryAndNotes()
        }

        let qFolded = Self.fold(query)
        let qTokens = Self.tokenize(query)

        let wantsPC = qFolded.contains("pc") || qFolded.contains("windows") || qFolded.contains("bureau") || qFolded.contains("ordi")
        let wantsIPhone = qFolded.contains("iphone") || qFolded.contains("ios") || qFolded.contains("telephone") || qFolded.contains("clavier")
        let wantsToday = qFolded.contains("aujourd") || qFolded.contains("today") || qFolded.contains("ce matin") || qFolded.contains("ce soir")
        let wantsYesterday = qFolded.contains("hier") || qFolded.contains("yesterday")
        let wantsMeeting = qFolded.contains("reunion") || qFolded.contains("meeting") || qFolded.contains("conference") || qFolded.contains("rdv")
        let wantsNote = qFolded.contains("note") || qFolded.contains("mémo") || qFolded.contains("memo")

        let cal = Calendar.current
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)

        let pool = entries.filter { item in
            switch filterKind {
            case .all: return true
            case .history: return item.kind == "history"
            case .note: return item.kind == "note"
            case .conference: return item.kind == "conference"
            }
        }
        guard !pool.isEmpty else { return [] }

        var scored: [(entry: KaonaMemoryEntry, score: Double)] = []
        scored.reserveCapacity(pool.count)

        for item in pool {
            var score: Double = 0.0
            let hay = Self.fold("\(item.title) \(item.content) \(item.device) \(item.appName) \(item.windowTitle)")
            let devFolded = Self.fold("\(item.device) \(item.appName)")

            for tok in qTokens {
                if hay.contains(tok) {
                    score += tok.count >= 5 ? 4.2 : 2.6
                    if Self.fold(item.title).contains(tok) || Self.fold(item.windowTitle).contains(tok) || Self.fold(item.appName).contains(tok) {
                        score += 2.2
                    }
                }
            }

            if qTokens.count >= 2 {
                let phrase = qTokens.prefix(3).joined(separator: " ")
                if !phrase.isEmpty && hay.contains(phrase) {
                    score += 6.0
                }
            }

            if wantsPC {
                if devFolded.contains("pc") || (!devFolded.contains("iphone") && !devFolded.contains("ios") && item.kind == "history") {
                    score += 3.5
                }
            }
            if wantsIPhone && (devFolded.contains("iphone") || devFolded.contains("ios")) {
                score += 3.5
            }
            if wantsMeeting && item.kind == "conference" {
                score += 4.5
            }
            if wantsNote && item.kind == "note" {
                score += 3.5
            }

            let entryDate = Date(timeIntervalSince1970: Double(item.timestampMs) / 1000.0)
            if wantsToday && cal.isDateInToday(entryDate) {
                score += 5.5
            } else if wantsYesterday && cal.isDateInYesterday(entryDate) {
                score += 5.5
            }

            // Gentle recency tie-breaker (0.0 .. 1.6) so recent relevant items surface cleanly
            let ageHours = max(0.0, Double(nowMs - item.timestampMs) / 3_600_000.0)
            let recencyBoost = 1.6 / (1.0 + ageHours / 36.0)
            score += recencyBoost

            scored.append((item, score))
        }

        scored.sort {
            if abs($0.score - $1.score) > 0.05 {
                return $0.score > $1.score
            }
            return $0.entry.timestampMs > $1.entry.timestampMs
        }

        return Array(scored.prefix(limit).map(\.entry))
    }

    // MARK: - Grounded Q&A Across PC, Mac & iPhone Memory
    public func ask(
        question: String,
        filterKind: KaonaMemoryFilterKind = .all,
        lang: KaonaUILanguage = KaonaL10n.current
    ) async -> KaonaMemoryAnswer {
        let trimmedQ = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQ.isEmpty else {
            return KaonaMemoryAnswer(
                question: "",
                answerText: lang == .fr ? "Pose une question sur tes dictées, notes ou réunions." : "Ask a question about your dictations, notes, or meetings.",
                sources: [],
                engineUsed: "Local",
                totalIndexedCount: totalCount
            )
        }

        #if !KAONA_MAIN_APP
        // Inside `KaonaSpeechKeyboard`: try fast loopback IPC to `KaonaSpeechApp` first so it searches ALL 2,500 disk entries!
        if let ipcAnswer = await askDaemonViaIPC(question: trimmedQ, filterKind: filterKind, lang: lang) {
            return ipcAnswer
        }
        #endif

        let matched = searchRelevant(query: trimmedQ, filterKind: filterKind, limit: 14)
        guard !matched.isEmpty else {
            let emptyMsg = lang == .fr
                ? "Aucun souvenir trouvé pour l’instant. Vérifie que la synchronisation Kaona ID est active dans Paramètres."
                : "No matching memories found yet. Make sure Kaona ID sync is active in Settings."
            return KaonaMemoryAnswer(
                question: trimmedQ,
                answerText: emptyMsg,
                sources: [],
                engineUsed: "Kaona Memory",
                totalIndexedCount: totalCount
            )
        }

        let contextBlocks: String = matched.enumerated().map { idx, item in
            let header = "[\(idx + 1)] \(item.formattedDateLabel) | \(item.sourceBadge)"
                + (item.windowTitle.isEmpty ? "" : " | Fenêtre: \(item.windowTitle)")
                + (item.title.isEmpty ? "" : " | Titre: \(item.title)")
            let snippet = String(item.content.prefix(900))
            return "\(header)\n\(snippet)"
        }.joined(separator: "\n\n")

        let sysPrompt = """
        You are Kaona Memory, the user's private cross-device memory assistant across their Windows PC, Mac, and iPhone (dictations, voice notes, and meeting transcripts).
        Answer the user's question accurately, concisely, and naturally in \(lang == .fr ? "French" : "the same language as the user's question"), grounded STRICTLY in the numbered memory excerpts below.
        - Cite concrete dates/times, devices (PC vs iPhone), apps, or meeting titles when helpful.
        - Use clean bullet points when summarizing multiple items.
        - Never invent facts that are not in the provided excerpts; if something wasn't found in the excerpts, say so honestly and summarize the closest matches.
        """

        let userPrompt = """
        QUESTION DE L'UTILISATEUR :
        \(trimmedQ)

        SOUVENIRS EXTRAITS (\(matched.count) plus pertinents sur \(max(totalCount, matched.count)) indexés) :
        \(contextBlocks)
        """

        // 1. Groq Llama 3.3 70B
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty,
           let groqText = await callGroq(apiKey: groqKey, systemPrompt: sysPrompt, userPrompt: userPrompt) {
            return KaonaMemoryAnswer(
                question: trimmedQ,
                answerText: groqText,
                sources: Array(matched.prefix(6)),
                engineUsed: "Groq Llama 3.3 70B",
                totalIndexedCount: max(totalCount, entries.count)
            )
        }

        // 2. Gemini Flash
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !geminiKey.isEmpty,
           let gemText = await callGemini(apiKey: geminiKey, systemPrompt: sysPrompt, userPrompt: userPrompt) {
            return KaonaMemoryAnswer(
                question: trimmedQ,
                answerText: gemText,
                sources: Array(matched.prefix(6)),
                engineUsed: "Gemini Flash",
                totalIndexedCount: max(totalCount, entries.count)
            )
        }

        // 3. On-Device Apple Intelligence (`FoundationModels`)
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if let localText = await callAppleFoundationModel(systemPrompt: sysPrompt, userPrompt: String(userPrompt.prefix(4500))) {
                return KaonaMemoryAnswer(
                    question: trimmedQ,
                    answerText: localText,
                    sources: Array(matched.prefix(6)),
                    engineUsed: "Apple Neural Engine",
                    totalIndexedCount: max(totalCount, entries.count)
                )
            }
        }
        #endif

        // 4. Deterministic 100% Offline Grounded Digest Fallback
        let topBullets = matched.prefix(4).map { item in
            let preview = String(item.content.prefix(160)).replacingOccurrences(of: "\n", with: " ")
            return "• \(item.formattedDateLabel) (\(item.sourceBadge)) : \(preview)"
        }.joined(separator: "\n")
        return KaonaMemoryAnswer(
            question: trimmedQ,
            answerText: topBullets,
            sources: Array(matched.prefix(6)),
            engineUsed: "Index Local Hors-Ligne",
            totalIndexedCount: max(totalCount, entries.count)
        )
    }

    #if !KAONA_MAIN_APP
    private func askDaemonViaIPC(
        question: String,
        filterKind: KaonaMemoryFilterKind,
        lang: KaonaUILanguage
    ) async -> KaonaMemoryAnswer? {
        var req = URLRequest(url: Self.ipcMemoryURL)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        req.httpMethod = "POST"
        req.timeoutInterval = 5.5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "question": question,
            "filter": filterKind.rawValue,
            "lang": lang.rawValue
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(KaonaMemoryAnswer.self, from: data) else {
            return nil
        }
        return decoded
    }
    #endif

    private func callGroq(apiKey: String, systemPrompt: String, userPrompt: String) async -> String? {
        var req = URLRequest(url: Self.groqChatURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 6.5
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "model": "llama-3.3-70b-versatile",
            "temperature": 0.2,
            "max_tokens": 520,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            return nil
        }
        let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func callGemini(apiKey: String, systemPrompt: String, userPrompt: String) async -> String? {
        for model in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-flash-lite-latest", "gemini-2.5-flash"] {
            guard var req = KaonaGeminiRequest.generateContent(model: model, apiKey: apiKey, timeout: 6.5) else { continue }
            var genCfg: [String: Any] = ["temperature": 0.2, "maxOutputTokens": 520]
            if model.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }
            let payload: [String: Any] = [
                "systemInstruction": ["parts": [["text": systemPrompt]]],
                "contents": [["role": "user", "parts": [["text": userPrompt]]]],
                "generationConfig": genCfg
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let text = parts.first?["text"] as? String else {
                continue
            }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func callAppleFoundationModel(systemPrompt: String, userPrompt: String) async -> String? {
        do {
            let session = LanguageModelSession(instructions: systemPrompt)
            let response = try await session.respond(to: userPrompt)
            let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }
    #endif
}
