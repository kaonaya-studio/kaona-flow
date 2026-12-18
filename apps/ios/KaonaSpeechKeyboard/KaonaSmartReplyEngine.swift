import Foundation
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Keyboard AI Rewrite Actions

public enum KaonaKeyboardAIAction: String, CaseIterable, Identifiable {
    case fixSpelling = "fix"
    case rephrase = "rephrase"
    case concise = "concise"
    case friendly = "warm"
    case professional = "pro"
    case translateEN = "tr_en"
    case translateFR = "tr_fr"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .fixSpelling:
            return "checkmark.seal.fill"
        case .rephrase:
            return "wand.and.stars"
        case .concise:
            return "arrow.down.right.and.arrow.up.left"
        case .friendly:
            return "heart.fill"
        case .professional:
            return "briefcase.fill"
        case .translateEN:
            return "globe"
        case .translateFR:
            return "globe.europe.africa.fill"
        }
    }

    public func title(for lang: KaonaUILanguage) -> String {
        KaonaL10n.tr("kb.ai.\(rawValue)", lang)
    }

    fileprivate var systemInstruction: String {
        switch self {
        case .fixSpelling:
            return "Fix all spelling, grammar, apostrophes, accents, and punctuation while preserving the exact language, meaning, and tone. Output ONLY the corrected text with no quotes or commentary."
        case .rephrase:
            return "Turn this rough draft, shorthand, or phrasing into a smooth, natural, idiomatic, ready-to-send message in the exact same language while keeping its exact intent. Output ONLY the rewritten message with no quotes or commentary."
        case .concise:
            return "Make this message shorter, tighter, and more direct in the exact same language without losing key meaning. Output ONLY the shortened text with no quotes or commentary."
        case .friendly:
            return "Rewrite this message in a warm, natural, friendly tone in the exact same language. Output ONLY the rewritten text with no quotes or commentary."
        case .professional:
            return "Rewrite this message in a polished, clear, professional tone in the exact same language. Output ONLY the rewritten text with no quotes or commentary."
        case .translateEN:
            return "Translate this text into natural, idiomatic English. Output ONLY the English translation with no quotes or commentary."
        case .translateFR:
            return "Traduis ce texte dans un français naturel, idiomatique et fluide. Retourne UNIQUEMENT la traduction française sans guillemets ni commentaire."
        }
    }
}

// MARK: - Quick Reply Templates

public struct KaonaQuickReplyTemplate: Identifiable, Equatable {
    public let id: String
    public let labelKey: String

    public init(id: String, labelKey: String) {
        self.id = id
        self.labelKey = labelKey
    }

    public func text(for lang: KaonaUILanguage) -> String {
        KaonaL10n.tr(labelKey, lang)
    }
}

// MARK: - Smart Reply & Rewrite Engine

public enum KaonaSmartReplyEngine {
    public static let defaultTemplates: [KaonaQuickReplyTemplate] = [
        KaonaQuickReplyTemplate(id: "rep_yes", labelKey: "kb.ai.rep_yes"),
        KaonaQuickReplyTemplate(id: "rep_thanks", labelKey: "kb.ai.rep_thanks"),
        KaonaQuickReplyTemplate(id: "rep_schedule", labelKey: "kb.ai.rep_schedule"),
        KaonaQuickReplyTemplate(id: "rep_soon", labelKey: "kb.ai.rep_soon"),
        KaonaQuickReplyTemplate(id: "rep_decline", labelKey: "kb.ai.rep_decline")
    ]

    private static let ipcAssistURL = URL(string: "http://127.0.0.1:28765/ai_assist")!
    private static let groqChatURL = URL(string: "https://api.groq.com/openai/v1/chat/completions")!
    private static let geminiFallbackModels = [
        "gemini-3.8-flash",
        "gemini-flash-latest",
        "gemini-flash-lite-latest",
        "gemini-2.5-flash",
        "gemini-2.5-flash-lite"
    ]
    private static let geminiCooldownLock = NSLock()
    private static var geminiModelCooldownUntil: [String: Date] = [:]

    private static func orderedActiveGeminiModels() -> [String] {
        let now = Date()
        geminiCooldownLock.lock()
        let active = geminiFallbackModels.filter { (geminiModelCooldownUntil[$0] ?? .distantPast) <= now }
        geminiCooldownLock.unlock()
        return active.isEmpty ? Array(geminiFallbackModels.prefix(2)) : active
    }

    private static func markGeminiModelCooldown(_ model: String, seconds: TimeInterval) {
        geminiCooldownLock.lock()
        geminiModelCooldownUntil[model] = Date().addingTimeInterval(seconds)
        geminiCooldownLock.unlock()
    }

    private static let ephemeralSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    public static func rewriteText(
        _ text: String,
        conversationContext: String? = nil,
        action: KaonaKeyboardAIAction,
        lang: KaonaUILanguage
    ) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleanedCtx = (conversationContext ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCtx = !cleanedCtx.isEmpty && !KaonaPogoSearchCatalog.isLikelyPogoSearchString(cleanedCtx)

        let systemPrompt: String
        let userPrompt: String
        if hasCtx {
            systemPrompt = action.systemInstruction + "\nIMPORTANT: <CONVERSATION_CONTEXT> is provided ONLY so you match the topic, language, and register (tu/vous). Rewrite ONLY the user's draft inside <USER_DRAFT>. Never include XML tags, labels, or explanations."
            userPrompt = "<CONVERSATION_CONTEXT>\n\(String(cleanedCtx.suffix(1600)))\n</CONVERSATION_CONTEXT>\n\n<USER_DRAFT>\n\(trimmed)\n</USER_DRAFT>"
        } else {
            systemPrompt = action.systemInstruction
            userPrompt = trimmed
        }

        // 1. Fast loopback IPC to host app daemon (127.0.0.1:28765/ai_assist)
        if let ipcJson = await callLoopbackIPC(
            payload: [
                "mode": "rewrite",
                "action": action.rawValue,
                "text": userPrompt,
                "system_prompt": systemPrompt,
                "lang": lang.rawValue
            ],
            timeout: 5.5
        ),
           let ok = ipcJson["ok"] as? Bool, ok,
           let ipcResult = (ipcJson["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ipcResult.isEmpty {
            return sanitizeRewrittenOutput(ipcResult, original: trimmed)
        }

        // 2. Direct Groq llama-3.3-70b-versatile (if Full Access + Groq key configured)
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty {
            if let groqOut = await callGroqChat(
                apiKey: groqKey,
                systemPrompt: systemPrompt,
                userText: userPrompt,
                temperature: 0.15,
                maxTokens: 1800,
                timeout: 5.5
            ) {
                return sanitizeRewrittenOutput(groqOut, original: trimmed)
            }
        }

        // 3. Direct Gemini Flash multi-model fallback (handles AQ.* and AIza* keys + non-thought parts)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !geminiKey.isEmpty {
            if let geminiOut = await callGeminiFlash(
                apiKey: geminiKey,
                systemPrompt: systemPrompt,
                userText: userPrompt,
                temperature: 0.15,
                maxTokens: 1800,
                timeout: 5.5
            ) {
                return sanitizeRewrittenOutput(geminiOut, original: trimmed)
            }
        }

        // 4. On-Device Apple Intelligence (FoundationModels / A18 Pro Neural Engine — 100% offline & zero quota!)
        if let localLLMOut = await callOnDeviceFoundationModel(
            systemPrompt: systemPrompt,
            userText: userPrompt
        ) {
            return sanitizeRewrittenOutput(localLLMOut, original: trimmed)
        }

        // Never fake a rewrite by returning unchanged input text when all LLM engines failed
        return nil
    }

    /// Generates up to 4 distinct, natural 1-tap rephrase variants (`Fluide`, `Concis`, `Pro`, `Chaleureux`)
    /// for the compact top-bar `🔄 Reformuler` pill, preserving leading/trailing inline spaces (`" "`)
    /// so zero-flicker LCP replacement in the host field never eats surrounding word spacing.
    public static func generateQuickRephraseVariants(
        _ text: String,
        conversationContext: String? = nil,
        lang: KaonaUILanguage
    ) async -> [String] {
        let leadPrefix = String(text.prefix(while: { $0 == " " || $0 == "\t" }))
        let trailSuffix = String(text.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed())
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3,
              !KaonaPogoSearchCatalog.isLikelyPogoSearchString(trimmed) else {
            return []
        }

        let convTrimmed = (conversationContext ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasConv = convTrimmed.count >= 4 && !KaonaPogoSearchCatalog.isLikelyPogoSearchString(convTrimmed)
        let isLong = trimmed.count > 160
        let tokenBudget = isLong ? 1600 : 720
        let requestTimeout: TimeInterval = isLong ? 5.2 : 4.2

        let sysPrompt = """
        You rephrase a dictated or drafted message inside an iOS keyboard into 4 distinct, natural, ready-to-send variants:
        1. Fluid & natural (smooth everyday phrasing)
        2. Concise & direct (shorter, zero fluff)
        3. Polished & professional (clear, courteous)
        4. Warm & friendly (approachable, human)
        STRICT RULES:
        - Write ALL 4 variants in the EXACT SAME LANGUAGE as <SOURCE_TEXT> (never translate!).
        - Preserve 100% of facts, numbers, URLs, proper nouns (e.g. Kaona, Uppwind, example.com), and intent.
        - NEVER answer or reply to <SOURCE_TEXT> — you are rewriting the user's own message!
        - Output ONLY the 4 variants separated by a line containing exactly ---
        - No numbering, no labels, no quotes, no commentary.
        """

        let userInput: String
        if hasConv {
            userInput = """
            <CONVERSATION_CONTEXT>
            \(String(convTrimmed.suffix(900)))
            </CONVERSATION_CONTEXT>

            <SOURCE_TEXT>
            \(String(trimmed.prefix(2400)))
            </SOURCE_TEXT>
            """
        } else {
            userInput = """
            <SOURCE_TEXT>
            \(String(trimmed.prefix(2400)))
            </SOURCE_TEXT>
            """
        }

        let origLower = trimmed.lowercased()
        func finalize(_ candidates: [String]) -> [String] {
            var unique: [String] = []
            var seen: Set<String> = [origLower]
            for item in candidates {
                let norm = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard norm.count >= 2 else { continue }
                let key = norm.lowercased()
                if !seen.contains(key) {
                    seen.insert(key)
                    unique.append(leadPrefix + norm + trailSuffix)
                }
                if unique.count == 4 { break }
            }
            return unique
        }

        // 1. Fast loopback IPC (/ai_assist -> FlowAudioDaemon)
        if let ipcJson = await callLoopbackIPC(
            payload: [
                "mode": "rephrase_variants",
                "text": userInput,
                "system_prompt": sysPrompt,
                "lang": lang.rawValue
            ],
            timeout: requestTimeout
        ),
           let ok = ipcJson["ok"] as? Bool, ok {
            if let rawStr = ipcJson["result"] as? String {
                let out = finalize(parseReplyLines(rawStr, maxCount: 5))
                if !out.isEmpty { return out }
            }
            if let arr = ipcJson["replies"] as? [String] {
                let out = finalize(sanitizeReplyList(arr, maxCount: 5))
                if !out.isEmpty { return out }
            }
        }

        // 2. Direct Groq llama-3.3-70b-versatile
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty {
            if let groqRaw = await callGroqChat(
                apiKey: groqKey,
                systemPrompt: sysPrompt,
                userText: userInput,
                temperature: 0.35,
                maxTokens: tokenBudget,
                timeout: requestTimeout
            ) {
                let out = finalize(parseReplyLines(groqRaw, maxCount: 5))
                if !out.isEmpty { return out }
            }
        }

        // 3. Direct Gemini Flash multi-model fallback
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !geminiKey.isEmpty {
            if let geminiRaw = await callGeminiFlash(
                apiKey: geminiKey,
                systemPrompt: sysPrompt,
                userText: userInput,
                temperature: 0.35,
                maxTokens: tokenBudget,
                timeout: requestTimeout
            ) {
                let out = finalize(parseReplyLines(geminiRaw, maxCount: 5))
                if !out.isEmpty { return out }
            }
        }

        // 4. On-Device Apple Intelligence (FoundationModels — 100% offline & zero quota!)
        if let localRaw = await callOnDeviceFoundationModel(
            systemPrompt: sysPrompt,
            userText: userInput
        ) {
            let out = finalize(parseReplyLines(localRaw, maxCount: 5))
            if !out.isEmpty { return out }
        }

        return []
    }

    /// Generates 3 truly contextual suggestions tailored to:
    /// - Both `incomingContext` (chat message above) AND `draftText` (rough reply user started writing), OR
    /// - `draftText` alone (3 ways to phrase/complete the user's own draft — NEVER replying *to* the user's draft!), OR
    /// - `incomingContext` alone (3 concrete, non-boilerplate replies directly addressing the incoming message).
    /// Returns `[]` when no meaningful context or draft exists so the UI never shows generic "bateau" filler.
    public static func generateContextualSuggestions(
        draftText: String,
        incomingContext: String,
        lang: KaonaUILanguage
    ) async -> [String] {
        let rawDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawIncoming = incomingContext.trimmingCharacters(in: .whitespacesAndNewlines)

        let draft = KaonaPogoSearchCatalog.isLikelyPogoSearchString(rawDraft) ? "" : rawDraft
        let incoming = KaonaPogoSearchCatalog.isLikelyPogoSearchString(rawIncoming) ? "" : rawIncoming

        let hasDraft = draft.count >= 2
        let hasIncoming = incoming.count >= 3

        guard hasDraft || hasIncoming else {
            return []
        }

        let isLongContext = (draft.count > 120 || incoming.count > 180)
        let tokenBudget = isLongContext ? 1600 : 480
        let requestTimeout: TimeInterval = isLongContext ? 5.5 : 3.8

        let sysPrompt: String
        let userInput: String

        if hasDraft && hasIncoming {
            sysPrompt = """
            You help the user finish or polish their reply in a messaging app.
            <INCOMING_MESSAGE> is what the other person wrote. <USER_DRAFT> is the rough idea, keywords, or full paragraph draft reply the user started typing.
            Generate 3 distinct, complete, natural, ready-to-send versions of the USER'S OWN REPLY faithful to <USER_DRAFT> (preserving all important details if <USER_DRAFT> is a long paragraph!) and tailored to <INCOMING_MESSAGE>:
            1. Fluid, natural, well-structured version
            2. Warm, friendly version
            3. Concise, punchy version
            Use the exact language and register (tu vs vous, casual vs formal) of the conversation (fallback language: \(lang.rawValue)).
            Output ONLY the 3 options separated by a line containing exactly --- (with no numbering, bullets, XML tags, or quotes).
            """
            userInput = "<INCOMING_MESSAGE>\n\(String(incoming.suffix(2200)))\n</INCOMING_MESSAGE>\n\n<USER_DRAFT>\n\(String(draft.suffix(2200)))\n</USER_DRAFT>"
        } else if hasDraft {
            sysPrompt = """
            The user is typing their own message, notes, or full paragraph in a chat box (<USER_DRAFT>).
            CRITICAL: Do NOT reply to <USER_DRAFT> as if someone else sent it! Instead, propose 3 complete, natural, ready-to-send ways for the user to phrase, fix, or polish THEIR OWN message while preserving its full meaning, details, and language (fallback language: \(lang.rawValue)):
            1. Clean, natural, well-written version (preserving full paragraph depth)
            2. Concise, direct version
            3. Warm, friendly/polite version
            Output ONLY the 3 options separated by a line containing exactly --- (with no numbering, bullets, XML tags, or quotes).
            """
            userInput = "<USER_DRAFT>\n\(String(draft.suffix(2200)))\n</USER_DRAFT>"
        } else {
            let lengthGuidance = isLongContext
                ? "Because the incoming message is detailed, write complete, thoughtful, natural responses (1 to 4 sentences as needed to genuinely address the points raised) rather than tiny 3-word replies."
                : "Keep each reply natural, crisp, and human (1 to 2 sentences)."
            sysPrompt = """
            Generate 3 genuinely specific, natural, human replies to the incoming message(s) below.
            \(lengthGuidance)
            CRITICAL: Every reply MUST directly address the specific topic, questions, arguments, or details mentioned in the message — NEVER output generic filler like "Oui, c'est parfait !", "Bien reçu, merci !", or "Sounds good!".
            1. Direct helpful/affirmative response tailored to the exact message
            2. Thoughtful follow-up question or constructive suggestion related to the message
            3. Polite nuance, alternative angle, or thoughtful deferral tailored to the exact message
            Match the exact language and register (tu vs vous, casual vs formal) of the message (fallback language: \(lang.rawValue)).
            Output ONLY the 3 options separated by a line containing exactly --- (with no numbering, bullets, or quotes).
            """
            userInput = String(incoming.suffix(2200))
        }

        // 1. Fast loopback IPC (/ai_assist)
        if let ipcJson = await callLoopbackIPC(
            payload: [
                "mode": "replies",
                "text": userInput,
                "system_prompt": sysPrompt,
                "lang": lang.rawValue
            ],
            timeout: requestTimeout
        ),
           let ok = ipcJson["ok"] as? Bool, ok {
            if let rawStr = ipcJson["result"] as? String {
                let parsed = parseReplyLines(rawStr)
                if !parsed.isEmpty {
                    return parsed
                }
            }
            if let arr = ipcJson["replies"] as? [String] {
                let parsed = sanitizeReplyList(arr)
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        // 2. Direct Groq llama-3.3-70b-versatile
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty {
            if let groqRaw = await callGroqChat(
                apiKey: groqKey,
                systemPrompt: sysPrompt,
                userText: userInput,
                temperature: 0.35,
                maxTokens: tokenBudget,
                timeout: requestTimeout
            ) {
                let parsed = parseReplyLines(groqRaw)
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        // 3. Direct Gemini Flash multi-model fallback
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !geminiKey.isEmpty {
            if let geminiRaw = await callGeminiFlash(
                apiKey: geminiKey,
                systemPrompt: sysPrompt,
                userText: userInput,
                temperature: 0.35,
                maxTokens: tokenBudget,
                timeout: requestTimeout
            ) {
                let parsed = parseReplyLines(geminiRaw)
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        // 4. On-Device Apple Intelligence (FoundationModels — 100% local & instant)
        if let localRaw = await callOnDeviceFoundationModel(
            systemPrompt: sysPrompt,
            userText: userInput
        ) {
            let parsed = parseReplyLines(localRaw)
            if !parsed.isEmpty {
                return parsed
            }
        }

        return []
    }

    public static func generateSmartReplies(
        contextText: String,
        lang: KaonaUILanguage
    ) async -> [String] {
        let contextual = await generateContextualSuggestions(
            draftText: "",
            incomingContext: contextText,
            lang: lang
        )
        return contextual
    }

    // MARK: - Smart Clipboard 1-Tap Actions (Reply / Auto-Translate FR↔EN / Summarize / Clean Paste)

    public static func cleanClipboardTextLocally(_ raw: String) -> String {
        var out = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Strip common tracking query parameters on pasted URLs (utm_*, fbclid, gclid, igshid, si)
        if let rx = try? NSRegularExpression(pattern: "([?&])(?:utm_[a-zA-Z0-9_]+|fbclid|gclid|igshid|mc_cid|mc_eid)=[^&#\\s]*", options: [.caseInsensitive]) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = rx.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "$1")
            out = out.replacingOccurrences(of: "?&", with: "?")
            if out.hasSuffix("?") || out.hasSuffix("&") {
                out.removeLast()
            }
        }
        if let multiBlank = try? NSRegularExpression(pattern: "\\n{3,}", options: []) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = multiBlank.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "\n\n")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func transformClipboard(
        _ rawClipboard: String,
        mode: String,
        lang: KaonaUILanguage
    ) async -> String? {
        let cleaned = cleanClipboardTextLocally(rawClipboard)
        guard !cleaned.isEmpty else { return nil }

        switch mode {
        case "clean_paste":
            return cleaned
        case "reply":
            let replies = await generateSmartReplies(contextText: cleaned, lang: lang)
            return replies.first
        case "translate":
            let lower = " " + cleaned.lowercased() + " "
            let frenchMarkers = [" le ", " la ", " les ", " des ", " est ", " c'est ", " dans ", " pour ", " avec ", " je ", " nous ", " vous ", "é", "è", "ê", "à", "ç"]
            let looksFrench = frenchMarkers.filter { lower.contains($0) }.count >= 2
            let targetAction: KaonaKeyboardAIAction = looksFrench ? .translateEN : .translateFR
            return await rewriteText(String(cleaned.prefix(1200)), action: targetAction, lang: lang)
        case "summary":
            let bounded = String(cleaned.prefix(1600))
            let sumPrompt = lang == .fr
                ? "Résume ce texte en 1 ou 2 phrases très claires et directes en français. Retourne UNIQUEMENT le résumé sans guillemets ni préambule."
                : "Summarize this text in 1 or 2 crisp, clear sentences in \(lang.rawValue). Output ONLY the summary with no quotes or preamble."
            let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !groqKey.isEmpty,
               let out = await callGroqChat(apiKey: groqKey, systemPrompt: sumPrompt, userText: bounded, temperature: 0.2, maxTokens: 240, timeout: 3.5) {
                return stripWrappingQuotes(out, original: bounded)
            }
            let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !geminiKey.isEmpty,
               let out = await callGeminiFlash(apiKey: geminiKey, systemPrompt: sumPrompt, userText: bounded, temperature: 0.2, maxTokens: 240, timeout: 3.8) {
                return stripWrappingQuotes(out, original: bounded)
            }
            if let localOut = await callOnDeviceFoundationModel(systemPrompt: sumPrompt, userText: bounded) {
                return stripWrappingQuotes(localOut, original: bounded)
            }
            return await rewriteText(bounded, action: .concise, lang: lang)
        default:
            return cleaned
        }
    }

    // MARK: - Transport Helpers

    private static func callOnDeviceFoundationModel(
        systemPrompt: String,
        userText: String
    ) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                return nil
            }
            do {
                let session = LanguageModelSession(instructions: systemPrompt)
                let response = try await session.respond(to: userText)
                let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return cleaned.isEmpty ? nil : cleaned
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func callLoopbackIPC(
        payload: [String: String],
        timeout: TimeInterval
    ) async -> [String: Any]? {
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        var req = URLRequest(url: ipcAssistURL)
        KaonaSharedConfig.configureLocalIPCRequest(&req)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.httpBody = body

        do {
            let (data, resp) = try await KaonaNetworkGate.data(for: req, session: ephemeralSession)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return json
        } catch {
            return nil
        }
    }

    private static func callGroqChat(
        apiKey: String,
        systemPrompt: String,
        userText: String,
        temperature: Double,
        maxTokens: Int,
        timeout: TimeInterval
    ) async -> String? {
        var req = URLRequest(url: groqChatURL)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "model": "llama-3.3-70b-versatile",
            "temperature": temperature,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        req.httpBody = body

        do {
            let (data, resp) = try await KaonaNetworkGate.data(for: req, session: ephemeralSession)
            guard let http = resp as? HTTPURLResponse,
                  http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return nil
            }
            let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }

    private static func callGeminiFlash(
        apiKey: String,
        systemPrompt: String,
        userText: String,
        temperature: Double,
        maxTokens: Int,
        timeout: TimeInterval
    ) async -> String? {
        // Strict mode: stop here, so refused calls don't put every model in cooldown.
        guard !KaonaNetworkGate.isStrictMode else { return nil }
        for modelName in orderedActiveGeminiModels() {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: min(timeout, 3.2)) else { continue }

            var genCfg: [String: Any] = [
                "temperature": temperature,
                "maxOutputTokens": maxTokens
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": systemPrompt]]],
                "contents": [["role": "user", "parts": [["text": userText]]]],
                "generationConfig": genCfg
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else {
                continue
            }
            req.httpBody = body

            do {
                let (data, resp) = try await KaonaNetworkGate.data(for: req, session: ephemeralSession)
                guard let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode == 401 || http.statusCode == 402 || http.statusCode == 403 {
                    // Key invalid or billing/credits depleted for entire project — fail fast to on-device LLM
                    return nil
                }
                if http.statusCode == 429 {
                    markGeminiModelCooldown(modelName, seconds: 300)
                    continue
                }
                if http.statusCode == 404 {
                    markGeminiModelCooldown(modelName, seconds: 86400)
                    continue
                }
                guard http.statusCode == 200,
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let candidates = json["candidates"] as? [[String: Any]],
                      let content = candidates.first?["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else {
                    continue
                }
                let nonThoughtText = parts
                    .filter { ($0["thought"] as? Bool) != true }
                    .compactMap { $0["text"] as? String }
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !nonThoughtText.isEmpty {
                    return nonThoughtText
                }
            } catch {
                markGeminiModelCooldown(modelName, seconds: 120)
                continue
            }
        }
        return nil
    }

    private static func sanitizeRewrittenOutput(_ candidate: String, original: String) -> String? {
        var out = candidate
            .replacingOccurrences(of: "<USER_DRAFT>", with: "")
            .replacingOccurrences(of: "</USER_DRAFT>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        out = stripWrappingQuotes(out, original: original)
        return out.isEmpty ? nil : out
    }

    private static func stripWrappingQuotes(_ candidate: String, original: String) -> String {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return trimmed }
        let origTrim = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && !origTrim.hasPrefix("\"")) ||
           (trimmed.hasPrefix("«") && trimmed.hasSuffix("»") && !origTrim.hasPrefix("«")) {
            return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func parseReplyLines(_ raw: String, maxCount: Int = 3) -> [String] {
        let chunks: [String]
        if raw.contains("---") {
            let pattern = "(?:^|\\n)\\s*---+\\s*(?:\\n|$)"
            if let rx = try? NSRegularExpression(pattern: pattern, options: []) {
                let ns = raw as NSString
                let matches = rx.matches(in: raw, options: [], range: NSRange(location: 0, length: ns.length))
                var parts: [String] = []
                var lastLoc = 0
                for m in matches {
                    parts.append(ns.substring(with: NSRange(location: lastLoc, length: m.range.location - lastLoc)))
                    lastLoc = m.range.location + m.range.length
                }
                parts.append(ns.substring(from: lastLoc))
                chunks = parts
            } else {
                chunks = raw.components(separatedBy: "---")
            }
        } else {
            chunks = raw.components(separatedBy: .newlines)
        }
        return sanitizeReplyList(chunks, maxCount: maxCount)
    }

    private static func sanitizeReplyList(_ items: [String], maxCount: Int = 3) -> [String] {
        var results: [String] = []
        var seenLower: Set<String> = []
        let bulletPrefixRegex = try? NSRegularExpression(
            pattern: "^(?:(?:Option|Suggestion|Version|Variant|Line)\\s*\\d+\\s*[:.)\\-]\\s*|\\d+[.)]\\s+|[-•*]\\s+)",
            options: [.caseInsensitive]
        )

        for rawItem in items {
            var line = rawItem
                .replacingOccurrences(of: "<USER_DRAFT>", with: "")
                .replacingOccurrences(of: "</USER_DRAFT>", with: "")
                .replacingOccurrences(of: "<INCOMING_MESSAGE>", with: "")
                .replacingOccurrences(of: "</INCOMING_MESSAGE>", with: "")
                .replacingOccurrences(of: "<SOURCE_TEXT>", with: "")
                .replacingOccurrences(of: "</SOURCE_TEXT>", with: "")
                .replacingOccurrences(of: "<CONVERSATION_CONTEXT>", with: "")
                .replacingOccurrences(of: "</CONVERSATION_CONTEXT>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if line == "---" { continue }
            if let rx = bulletPrefixRegex {
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                line = rx.stringByReplacingMatches(in: line, options: [], range: range, withTemplate: "")
            }
            line = stripWrappingQuotes(line, original: "")
            guard line.count >= 2 && line.count <= 4500 else { continue }
            let key = line.lowercased()
            if !seenLower.contains(key) {
                seenLower.insert(key)
                results.append(line)
            }
            if results.count >= maxCount {
                break
            }
        }
        return results
    }
}

// MARK: - QuickPath Geometric Swipe-to-Type Decoder (< 4ms on A18 Pro)

public final class KaonaSwipeDecoder {
    public struct KeyCenter {
        public let char: String
        public let center: CGPoint

        public init(char: String, center: CGPoint) {
            self.char = char
            self.center = center
        }
    }

    private struct LexiconEntry {
        let surface: String
        let baseChars: [Character]
        let firstChar: Character
        let lastChar: Character
        let rankPrior: CGFloat
    }

    private static let resampleCount = 24
    private static let turnCosineThreshold: CGFloat = 0.7880107536 // cos(38°)

    @inline(__always)
    private static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    @inline(__always)
    private static func vecLen(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        (x * x + y * y).squareRoot()
    }

    private let textChecker = UITextChecker()

    public init() {}

    public func decode(
        points: [CGPoint],
        keys: [KeyCenter],
        lang: KaonaUILanguage,
        userWords: [String]
    ) -> [String] {
        guard points.count >= 5, !keys.isEmpty else { return [] }

        var totalPathLength: CGFloat = 0
        for i in 1..<points.count {
            totalPathLength += Self.dist(points[i], points[i - 1])
        }
        guard totalPathLength >= 48.0 else { return [] }

        // Build base-character -> CGPoint map
        var keyMap: [Character: CGPoint] = [:]
        keyMap.reserveCapacity(keys.count)
        var normalizedKeys: [(char: Character, center: CGPoint)] = []
        normalizedKeys.reserveCapacity(keys.count)

        for k in keys {
            let folded = Self.foldWordToBaseChars(k.char)
            guard let ch = folded.first else { continue }
            if keyMap[ch] == nil {
                keyMap[ch] = k.center
                normalizedKeys.append((ch, k.center))
            }
        }
        guard normalizedKeys.count >= 10,
              let firstPoint = points.first,
              let lastPoint = points.last,
              let startChar = Self.nearestKey(to: firstPoint, in: normalizedKeys)?.char,
              let endChar = Self.nearestKey(to: lastPoint, in: normalizedKeys)?.char else {
            return []
        }

        let keyPitch = Self.estimateKeyPitch(from: normalizedKeys)
        let resampledSwipe = Self.resamplePolyline(points, targetCount: Self.resampleCount)
        let turnChars = Self.extractTurnAndDwellKeys(
            points: points,
            keys: normalizedKeys,
            startChar: startChar,
            endChar: endChar
        )

        // Gather candidates matching (startChar, endChar)
        var candidatePool: [String: (entry: LexiconEntry, bonus: CGFloat)] = [:]

        func registerCandidate(_ word: String, priorBonus: CGFloat) {
            let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count >= 2 else { return }
            let base = Self.foldWordToBaseChars(cleaned)
            guard base.count >= 2,
                  let f = base.first, f == startChar,
                  let l = base.last, l == endChar else {
                return
            }
            for ch in base where keyMap[ch] == nil {
                return
            }
            let dedupKey = cleaned.lowercased()
            let entry = LexiconEntry(
                surface: cleaned,
                baseChars: base,
                firstChar: f,
                lastChar: l,
                rankPrior: priorBonus
            )
            if let existing = candidatePool[dedupKey] {
                if priorBonus < existing.bonus {
                    candidatePool[dedupKey] = (entry, priorBonus)
                }
            } else {
                candidatePool[dedupKey] = (entry, priorBonus)
            }
        }

        // (a) User dictionary / custom vocabulary words (highest priority bonus)
        for uw in userWords where !uw.contains(" ") {
            registerCandidate(uw, priorBonus: -0.16)
        }

        // (b) Built-in high-frequency French & English lexicons
        let primaryBuiltIn: [LexiconEntry]
        let secondaryBuiltIn: [LexiconEntry]
        switch lang {
        case .fr:
            primaryBuiltIn = Self.frenchLexiconEntries
            secondaryBuiltIn = Self.englishLexiconEntries
        case .en:
            primaryBuiltIn = Self.englishLexiconEntries
            secondaryBuiltIn = Self.frenchLexiconEntries
        default:
            primaryBuiltIn = Self.englishLexiconEntries
            secondaryBuiltIn = Self.frenchLexiconEntries
        }

        for item in primaryBuiltIn where item.firstChar == startChar && item.lastChar == endChar {
            var allPresent = true
            for ch in item.baseChars where keyMap[ch] == nil {
                allPresent = false
                break
            }
            if allPresent {
                let key = item.surface.lowercased()
                if candidatePool[key] == nil {
                    candidatePool[key] = (item, item.rankPrior)
                }
            }
        }

        if lang == .fr || lang == .en {
            for item in secondaryBuiltIn where item.firstChar == startChar && item.lastChar == endChar {
                var allPresent = true
                for ch in item.baseChars where keyMap[ch] == nil {
                    allPresent = false
                    break
                }
                if allPresent {
                    let key = item.surface.lowercased()
                    if candidatePool[key] == nil {
                        candidatePool[key] = (item, item.rankPrior + 0.14)
                    }
                }
            }
        }

        // (c) System UITextChecker completions seeded from [startChar] and [startChar + secondTurnChar]
        let checkerLocale = lang.textCheckerLocale
        var seeds: [String] = [String(startChar)]
        if let secondTurn = turnChars.first {
            seeds.append("\(startChar)\(secondTurn)")
        } else if resampledSwipe.count > 6,
                  let earlyKey = Self.nearestKey(to: resampledSwipe[6], in: normalizedKeys)?.char,
                  earlyKey != startChar {
            seeds.append("\(startChar)\(earlyKey)")
        }
        if lang == .fr {
            if startChar == "e" {
                seeds.append("é")
                seeds.append("ê")
            } else if startChar == "a" {
                seeds.append("à")
            } else if startChar == "c" {
                seeds.append("ç")
            }
        }

        for seed in seeds {
            let range = NSRange(location: 0, length: seed.utf16.count)
            if let completions = textChecker.completions(
                forPartialWordRange: range,
                in: seed,
                language: checkerLocale
            ) {
                for (idx, comp) in completions.prefix(72).enumerated() {
                    let rankCost = 0.04 + min(0.16, CGFloat(idx) * 0.0022)
                    registerCandidate(comp, priorBonus: rankCost)
                }
            }
        }

        guard !candidatePool.isEmpty else { return [] }

        // Score every candidate against the 24-point resampled swipe trajectory
        var scored: [(word: String, score: CGFloat)] = []
        scored.reserveCapacity(candidatePool.count)

        for (_, pair) in candidatePool {
            let entry = pair.entry
            let score = Self.scoreCandidate(
                entry: entry,
                priorBonus: pair.bonus,
                resampledSwipe: resampledSwipe,
                totalSwipeLength: totalPathLength,
                turnChars: turnChars,
                keyMap: keyMap,
                keyPitch: keyPitch
            )
            scored.append((entry.surface, score))
        }

        scored.sort { $0.score < $1.score }
        return Array(scored.prefix(3).map { $0.word })
    }

    // MARK: - Geometric Trajectory Math

    private static func scoreCandidate(
        entry: LexiconEntry,
        priorBonus: CGFloat,
        resampledSwipe: [CGPoint],
        totalSwipeLength: CGFloat,
        turnChars: [Character],
        keyMap: [Character: CGPoint],
        keyPitch: CGFloat
    ) -> CGFloat {
        // Build collapsed key-to-key polyline for candidate word
        var wordCenters: [CGPoint] = []
        wordCenters.reserveCapacity(entry.baseChars.count)
        var prevChar: Character? = nil
        for ch in entry.baseChars {
            if ch != prevChar, let pt = keyMap[ch] {
                wordCenters.append(pt)
                prevChar = ch
            }
        }
        guard !wordCenters.isEmpty else { return 999.0 }

        var idealLength: CGFloat = 0
        if wordCenters.count >= 2 {
            for i in 1..<wordCenters.count {
                idealLength += dist(wordCenters[i], wordCenters[i - 1])
            }
        }

        let idealResampled = resamplePolyline(wordCenters, targetCount: resampleCount)

        // 1. Windowed DTW distance (Sakoe-Chiba band w = 4) normalized by keyPitch
        let dtwNorm = windowedDTWDistance(resampledSwipe, idealResampled, band: 4) / keyPitch

        // 2. Average perpendicular distance from swipe samples to ideal key-to-key segments
        let perpNorm = averagePerpendicularDistance(points: resampledSwipe, polyline: wordCenters) / keyPitch

        // 3. Interior word-letter coverage: ensure every letter in the candidate was passed near by the swipe
        var maxLetterMiss: CGFloat = 0
        var sumLetterMiss: CGFloat = 0
        if wordCenters.count > 2 {
            for idx in 1..<(wordCenters.count - 1) {
                let targetPt = wordCenters[idx]
                var bestDist = CGFloat.greatestFiniteMagnitude
                for sp in resampledSwipe {
                    let d = dist(sp, targetPt)
                    if d < bestDist { bestDist = d }
                }
                let normMiss = bestDist / keyPitch
                sumLetterMiss += normMiss
                if normMiss > maxLetterMiss {
                    maxLetterMiss = normMiss
                }
            }
        }
        let avgLetterMiss = wordCenters.count > 2
            ? (sumLetterMiss / CGFloat(wordCenters.count - 2))
            : 0

        // 4. Inflection / turn alignment penalty: sharp corners in the user's swipe should match letters in the word
        var turnPenalty: CGFloat = 0
        if !turnChars.isEmpty {
            for tChar in turnChars {
                if entry.baseChars.contains(tChar) {
                    turnPenalty -= 0.045
                } else if let tPt = keyMap[tChar] {
                    var minKeyDist = CGFloat.greatestFiniteMagnitude
                    for wc in wordCenters {
                        let d = dist(wc, tPt)
                        if d < minKeyDist { minKeyDist = d }
                    }
                    if minKeyDist > keyPitch * 1.15 {
                        turnPenalty += 0.22
                    } else {
                        turnPenalty += 0.05
                    }
                }
            }
        }

        // 5. Path length ratio sanity penalty
        var lengthPenalty: CGFloat = 0
        if idealLength > 1.0 {
            let ratio = idealLength / max(1.0, totalSwipeLength)
            if ratio > 1.65 {
                lengthPenalty = (ratio - 1.65) * 0.75
            } else if ratio < 0.42 {
                lengthPenalty = (0.42 - ratio) * 0.65
            }
        } else {
            // Single-key double-letter word (e.g. "aa") shouldn't match a long swipe across the board
            lengthPenalty = (totalSwipeLength / keyPitch) * 0.45
        }

        let maxMissPenalty = max(0, maxLetterMiss - 0.85) * 0.42

        return (dtwNorm * 0.52)
            + (perpNorm * 0.28)
            + (avgLetterMiss * 0.20)
            + maxMissPenalty
            + turnPenalty
            + lengthPenalty
            + priorBonus
    }

    private static func windowedDTWDistance(_ a: [CGPoint], _ b: [CGPoint], band: Int) -> CGFloat {
        let n = a.count
        let m = b.count
        guard n > 0, m > 0 else { return 9999.0 }
        let inf = CGFloat.greatestFiniteMagnitude * 0.25
        let cols = m + 1
        var dp = Array(repeating: inf, count: (n + 1) * cols)
        dp[0] = 0

        for i in 1...n {
            let jMin = max(1, i - band)
            let jMax = min(m, i + band)
            let ai = a[i - 1]
            let rowOffset = i * cols
            let prevRowOffset = (i - 1) * cols
            for j in jMin...jMax {
                let bj = b[j - 1]
                let cost = dist(ai, bj)
                let prevBest = min(dp[prevRowOffset + (j - 1)], min(dp[prevRowOffset + j], dp[rowOffset + (j - 1)]))
                dp[rowOffset + j] = cost + prevBest
            }
        }
        return dp[n * cols + m] / CGFloat(n)
    }

    private static func averagePerpendicularDistance(points: [CGPoint], polyline: [CGPoint]) -> CGFloat {
        guard !points.isEmpty, !polyline.isEmpty else { return 0 }
        if polyline.count == 1 {
            let c = polyline[0]
            var sum: CGFloat = 0
            for p in points {
                sum += dist(p, c)
            }
            return sum / CGFloat(points.count)
        }

        var total: CGFloat = 0
        for p in points {
            var minDist = CGFloat.greatestFiniteMagnitude
            for i in 1..<polyline.count {
                let d = pointToSegmentDistance(point: p, segA: polyline[i - 1], segB: polyline[i])
                if d < minDist {
                    minDist = d
                }
            }
            total += minDist
        }
        return total / CGFloat(points.count)
    }

    private static func pointToSegmentDistance(point: CGPoint, segA: CGPoint, segB: CGPoint) -> CGFloat {
        let vx = segB.x - segA.x
        let vy = segB.y - segA.y
        let lenSq = vx * vx + vy * vy
        if lenSq < 0.0001 {
            return dist(point, segA)
        }
        let t = max(0, min(1, ((point.x - segA.x) * vx + (point.y - segA.y) * vy) / lenSq))
        let proj = CGPoint(x: segA.x + t * vx, y: segA.y + t * vy)
        return dist(point, proj)
    }

    private static func resamplePolyline(_ pts: [CGPoint], targetCount: Int) -> [CGPoint] {
        guard let first = pts.first else { return [] }
        if pts.count == 1 || targetCount <= 1 {
            return Array(repeating: first, count: max(1, targetCount))
        }

        var cumulative: [CGFloat] = [0]
        cumulative.reserveCapacity(pts.count)
        var total: CGFloat = 0
        for i in 1..<pts.count {
            total += dist(pts[i], pts[i - 1])
            cumulative.append(total)
        }

        if total < 0.001 {
            return Array(repeating: first, count: targetCount)
        }

        var out: [CGPoint] = []
        out.reserveCapacity(targetCount)
        let step = total / CGFloat(targetCount - 1)
        var segIndex = 1

        for k in 0..<targetCount {
            if k == targetCount - 1 {
                out.append(pts[pts.count - 1])
                break
            }
            let targetDist = CGFloat(k) * step
            while segIndex < pts.count - 1 && cumulative[segIndex] < targetDist {
                segIndex += 1
            }
            let prevDist = cumulative[segIndex - 1]
            let segLen = cumulative[segIndex] - prevDist
            if segLen < 0.0001 {
                out.append(pts[segIndex])
            } else {
                let alpha = (targetDist - prevDist) / segLen
                let a = pts[segIndex - 1]
                let b = pts[segIndex]
                out.append(CGPoint(x: a.x + (b.x - a.x) * alpha, y: a.y + (b.y - a.y) * alpha))
            }
        }
        return out
    }

    private static func extractTurnAndDwellKeys(
        points: [CGPoint],
        keys: [(char: Character, center: CGPoint)],
        startChar: Character,
        endChar: Character
    ) -> [Character] {
        // Filter micro-jitter (< 7pt) for stable turn-angle measurement
        var anchors: [CGPoint] = [points[0]]
        for pt in points.dropFirst() {
            let last = anchors[anchors.count - 1]
            if dist(pt, last) >= 7.0 {
                anchors.append(pt)
            }
        }
        if let finalPt = points.last, let lastAnchor = anchors.last,
           dist(finalPt, lastAnchor) >= 1.5 {
            anchors.append(finalPt)
        }

        var detected: [Character] = []

        // 1. Inflection / turn detection (> 38 degrees)
        if anchors.count >= 3 {
            for i in 1..<(anchors.count - 1) {
                let prev = anchors[i - 1]
                let curr = anchors[i]
                let next = anchors[i + 1]
                let v1x = curr.x - prev.x
                let v1y = curr.y - prev.y
                let v2x = next.x - curr.x
                let v2y = next.y - curr.y
                let n1 = vecLen(v1x, v1y)
                let n2 = vecLen(v2x, v2y)
                guard n1 > 0.5, n2 > 0.5 else { continue }
                let cosAngle = (v1x * v2x + v1y * v2y) / (n1 * n2)
                if cosAngle < turnCosineThreshold {
                    if let keyChar = nearestKey(to: curr, in: keys)?.char,
                       detected.last != keyChar {
                        detected.append(keyChar)
                    }
                }
            }
        }

        // 2. Dwell detection (3+ consecutive touch samples staying within <= 9.5pt)
        if points.count >= 6 {
            var idx = 2
            while idx + 2 < points.count - 1 {
                let p0 = points[idx]
                let p1 = points[idx + 1]
                let p2 = points[idx + 2]
                if dist(p1, p0) <= 4.8 && dist(p2, p0) <= 9.5 {
                    let mid = CGPoint(x: (p0.x + p1.x + p2.x) / 3.0, y: (p0.y + p1.y + p2.y) / 3.0)
                    if let dwellChar = nearestKey(to: mid, in: keys)?.char,
                       !detected.contains(dwellChar) {
                        detected.append(dwellChar)
                    }
                    idx += 3
                } else {
                    idx += 1
                }
            }
        }

        if detected.first == startChar {
            detected.removeFirst()
        }
        if detected.last == endChar {
            detected.removeLast()
        }
        return Array(detected.prefix(6))
    }

    private static func nearestKey(
        to point: CGPoint,
        in keys: [(char: Character, center: CGPoint)]
    ) -> (char: Character, dist: CGFloat)? {
        var bestChar: Character? = nil
        var bestDist = CGFloat.greatestFiniteMagnitude
        for k in keys {
            let d = dist(point, k.center)
            if d < bestDist {
                bestDist = d
                bestChar = k.char
            }
        }
        guard let ch = bestChar else { return nil }
        return (ch, bestDist)
    }

    private static func estimateKeyPitch(from keys: [(char: Character, center: CGPoint)]) -> CGFloat {
        guard keys.count >= 2 else { return 36.0 }
        var minNeighborSum: CGFloat = 0
        var count: Int = 0
        for i in 0..<min(keys.count, 12) {
            var nearest = CGFloat.greatestFiniteMagnitude
            for j in 0..<keys.count where i != j {
                let d = dist(keys[i].center, keys[j].center)
                if d > 8.0 && d < nearest {
                    nearest = d
                }
            }
            if nearest < 120.0 {
                minNeighborSum += nearest
                count += 1
            }
        }
        guard count > 0 else { return 36.0 }
        return max(26.0, min(52.0, minNeighborSum / CGFloat(count)))
    }

    // MARK: - Accent-Insensitive Base Character Folding

    private static func foldWordToBaseChars(_ word: String) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(word.count)
        for scalar in word.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x61...0x7A: // 'a'...'z'
                out.append(Character(scalar))
            case 0xE0...0xE5, 0x101, 0x103, 0x105: // à á â ã ä å ā ă ą
                out.append("a")
            case 0xE6: // æ
                out.append("a")
                out.append("e")
            case 0xE7, 0x107, 0x10D: // ç ć č
                out.append("c")
            case 0xE8...0xEB, 0x113, 0x117, 0x119: // è é ê ë ē ė ę
                out.append("e")
            case 0xEC...0xEF, 0x12B, 0x131: // ì í î ï ī ı
                out.append("i")
            case 0x142: // ł
                out.append("l")
            case 0xF1, 0x144: // ñ ń
                out.append("n")
            case 0xF2...0xF6, 0xF8, 0x14D, 0x151: // ò ó ô õ ö ø ō ő
                out.append("o")
            case 0x153: // œ
                out.append("o")
                out.append("e")
            case 0xDF: // ß
                out.append("s")
                out.append("s")
            case 0x15B, 0x15F, 0x161: // ś ş š
                out.append("s")
            case 0xF9...0xFC, 0x16B, 0x171: // ù ú û ü ū ű
                out.append("u")
            case 0xFD, 0xFF: // ý ÿ
                out.append("y")
            case 0x17A, 0x17C, 0x17E: // ź ż ž
                out.append("z")
            case 0x27, 0x2019, 0x2018, 0x2D: // ' ’ ‘ -
                continue
            default:
                continue
            }
        }
        return out
    }

    private static func buildLexiconEntries(_ words: [String]) -> [LexiconEntry] {
        var list: [LexiconEntry] = []
        list.reserveCapacity(words.count)
        let total = max(1, words.count)
        for (idx, word) in words.enumerated() {
            let base = foldWordToBaseChars(word)
            guard base.count >= 2, let f = base.first, let l = base.last else { continue }
            let rankPrior = -0.10 + (CGFloat(idx) / CGFloat(total)) * 0.14
            list.append(LexiconEntry(surface: word, baseChars: base, firstChar: f, lastChar: l, rankPrior: rankPrior))
        }
        return list
    }

    // MARK: - Built-in High-Frequency French (~365 words) & English (~315 words) Lexicons

    private static let frenchLexiconEntries: [LexiconEntry] = buildLexiconEntries([
        "bonjour", "merci", "oui", "non", "avec", "dans", "pour", "mais", "tout", "plus",
        "bien", "faire", "comme", "aussi", "être", "avoir", "c'est", "j'ai", "quand", "comment",
        "pourquoi", "vraiment", "toujours", "jamais", "demain", "aujourd'hui", "maintenant", "super", "parfait", "d'accord",
        "désolé", "salut", "soir", "matin", "après", "avant", "encore", "peut", "même", "très",
        "voilà", "bonsoir", "coucou", "beaucoup", "rien", "quelque", "chose", "temps", "jour", "nuit",
        "semaine", "mois", "année", "heure", "minute", "moment", "suite", "vite", "tard", "tôt",
        "ici", "là-bas", "chez", "sans", "sous", "vers", "entre", "contre", "depuis", "pendant",
        "alors", "donc", "puis", "ensuite", "enfin", "sinon", "parce", "pourtant", "cependant", "surtout",
        "peut-être", "bientôt", "déjà", "assez", "trop", "moins", "mieux", "mal", "vite", "ensemble",
        "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "moi",
        "toi", "lui", "leur", "leurs", "notre", "votre", "mon", "ton", "son", "mes",
        "tes", "ses", "nos", "vos", "ce", "cet", "cette", "ces", "celui", "celle",
        "qui", "que", "quoi", "dont", "lequel", "quel", "quelle", "quels", "quelles", "chaque",
        "autre", "autres", "tous", "toute", "toutes", "aucun", "aucune", "plusieurs", "certains", "seul",
        "suis", "es", "est", "sommes", "êtes", "sont", "étais", "était", "sera", "serait",
        "ai", "as", "avons", "avez", "ont", "avais", "avait", "aura", "aurait", "faut",
        "vais", "vas", "va", "allons", "allez", "vont", "aller", "allé", "venir", "viens",
        "vient", "venez", "venu", "voir", "vois", "voit", "voyez", "vu", "savoir", "sais",
        "sait", "savez", "vouloir", "veux", "veut", "voulez", "voudrais", "pouvoir", "peux", "peuvent",
        "pourrais", "devoir", "dois", "doit", "devez", "dire", "dis", "dit", "dites", "parler",
        "parle", "prendre", "prends", "prend", "pris", "mettre", "mets", "met", "mis", "donner",
        "donne", "passer", "passe", "trouver", "trouve", "penser", "pense", "croire", "crois", "aimer",
        "aime", "adorer", "adore", "attendre", "attends", "arriver", "arrive", "partir", "pars", "part",
        "rester", "reste", "rentrer", "rentre", "sortir", "sors", "appeler", "appelle", "envoyer", "envoie",
        "répondre", "réponds", "regarder", "regarde", "écouter", "écoute", "écrire", "écris", "lire", "lis",
        "travailler", "travaille", "travail", "finir", "finis", "commencer", "commence", "continuer", "essayer", "essaie",
        "chercher", "cherche", "comprendre", "comprends", "connaître", "connais", "demander", "demande", "aider", "aide",
        "changer", "change", "garder", "garde", "utiliser", "utilise", "acheter", "achète", "payer", "manger",
        "mange", "boire", "dormir", "jouer", "marcher", "marche", "ouvrir", "fermer", "montrer", "expliquer",
        "n'est", "c'était", "j'avais", "j'aime", "j'espère", "qu'il", "qu'elle", "qu'on", "s'il", "d'un",
        "d'une", "l'on", "jusqu'à", "quelqu'un", "n'importe", "rendez-vous", "week-end", "après-midi", "peux-tu", "vas-tu",
        "bon", "bonne", "bons", "bonnes", "grand", "grande", "petit", "petite", "nouveau", "nouvelle",
        "premier", "première", "dernier", "dernière", "prochain", "prochaine", "jeune", "vieux", "beau", "belle",
        "joli", "superbe", "génial", "excellent", "sympa", "cool", "content", "heureux", "désolée", "prêt",
        "prête", "sûr", "certain", "possible", "impossible", "facile", "difficile", "important", "normal", "rapide",
        "maison", "bureau", "école", "ville", "rue", "route", "voiture", "train", "place", "côté",
        "monde", "gens", "ami", "amie", "amis", "famille", "enfant", "enfants", "homme", "femme",
        "message", "mail", "appel", "téléphone", "photo", "vidéo", "musique", "projet", "idée", "question",
        "réponse", "problème", "solution", "besoin", "envie", "raison", "façon", "exemple", "accord", "bisous",
        "bises", "bravo", "pardon", "plaît", "volontiers", "exactement", "absolument", "carrément", "franchement", "justement",
        "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"
    ])

    private static let englishLexiconEntries: [LexiconEntry] = buildLexiconEntries([
        "the", "and", "that", "have", "for", "not", "with", "you", "this", "but",
        "his", "from", "they", "say", "her", "she", "will", "one", "all", "would",
        "there", "their", "what", "out", "about", "who", "get", "which", "when", "make",
        "can", "like", "time", "just", "him", "know", "take", "people", "into", "year",
        "your", "good", "some", "could", "them", "see", "other", "than", "then", "now",
        "look", "only", "come", "its", "over", "think", "also", "back", "after", "use",
        "two", "how", "our", "work", "first", "well", "way", "even", "new", "want",
        "because", "any", "these", "give", "day", "most", "hello", "thanks", "thank", "please",
        "yes", "yeah", "nope", "okay", "sure", "great", "awesome", "perfect", "sorry", "welcome",
        "morning", "tonight", "today", "tomorrow", "yesterday", "weekend", "later", "soon", "always", "never",
        "really", "very", "much", "more", "less", "many", "still", "already", "again", "almost",
        "maybe", "probably", "actually", "definitely", "exactly", "right", "wrong", "true", "ready", "free",
        "busy", "happy", "glad", "nice", "cool", "fine", "best", "better", "next", "last",
        "long", "little", "small", "large", "high", "early", "late", "hard", "easy", "fast",
        "quick", "important", "different", "same", "another", "every", "each", "both", "nothing", "something",
        "everything", "anything", "someone", "everyone", "anyone", "where", "why", "while", "before", "since",
        "until", "around", "through", "between", "under", "without", "within", "during", "against", "together",
        "don't", "can't", "won't", "didn't", "doesn't", "isn't", "aren't", "wasn't", "shouldn't", "couldn't",
        "wouldn't", "haven't", "hasn't", "it's", "that's", "there's", "what's", "let's", "i'm", "i've",
        "i'll", "you're", "you'll", "we're", "we'll", "they're", "he's", "she's", "need", "needs",
        "needed", "going", "doing", "making", "looking", "working", "coming", "getting", "trying", "waiting",
        "talking", "thinking", "asking", "sending", "calling", "meeting", "running", "starting", "leaving", "feeling",
        "find", "found", "tell", "told", "call", "called", "send", "sent", "keep", "kept",
        "let", "put", "mean", "meant", "help", "show", "hear", "heard", "play", "move",
        "live", "believe", "bring", "happen", "write", "wrote", "read", "check", "checked", "change",
        "open", "close", "stop", "start", "stay", "wait", "meet", "talk", "speak", "watch",
        "love", "hope", "wish", "care", "mind", "sound", "sounds", "seem", "seems", "feel",
        "home", "house", "office", "place", "room", "world", "city", "street", "car", "phone",
        "message", "email", "note", "call", "link", "file", "photo", "video", "music", "app",
        "team", "friend", "friends", "family", "question", "answer", "problem", "idea", "point", "thing",
        "things", "money", "water", "food", "coffee", "lunch", "dinner", "night", "week", "month",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"
    ])
}
