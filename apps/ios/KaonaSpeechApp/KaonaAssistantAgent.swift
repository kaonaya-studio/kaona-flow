import AVFoundation
import Combine
import EventKit
import Foundation
import Speech
import SwiftUI
import UIKit

public enum KaonaAgentToolKind: String, Codable {
    case calendarEvent = "calendar_event"
    case googleCalendar = "google_calendar"
    case iosReminder = "ios_reminder"
    case kaonaNote = "kaona_note"
    case translate = "translate"
    case pcAgent = "pc_agent"
    case answer = "answer"

    public var iconName: String {
        switch self {
        case .calendarEvent: return "calendar.badge.plus"
        case .googleCalendar: return "globe.europe.africa.fill"
        case .iosReminder: return "checklist.checked"
        case .kaonaNote: return "note.text.badge.plus"
        case .translate: return "globe"
        case .pcAgent: return "desktopcomputer"
        case .answer: return "sparkles"
        }
    }

    public func badgeLabel(_ lang: KaonaUILanguage) -> String {
        if lang == .fr {
            switch self {
            case .calendarEvent: return "Calendrier"
            case .googleCalendar: return "Google Calendar"
            case .iosReminder: return "Rappel iOS"
            case .kaonaNote: return "Note Kaona"
            case .translate: return "Traduction"
            case .pcAgent: return "Agent PC"
            case .answer: return "Réponse IA"
            }
        }
        switch self {
        case .calendarEvent: return "Calendar"
        case .googleCalendar: return "Google Calendar"
        case .iosReminder: return "Reminder"
        case .kaonaNote: return "Kaona Note"
        case .translate: return "Translation"
        case .pcAgent: return "PC Agent"
        case .answer: return "AI Reply"
        }
    }
}

public struct KaonaAgentExecutionLog: Codable, Identifiable, Equatable {
    public var id: String
    public var prompt: String
    public var tool: KaonaAgentToolKind
    public var summary: String
    public var createdAt: String
    public var succeeded: Bool

    public init(
        id: String = UUID().uuidString,
        prompt: String,
        tool: KaonaAgentToolKind,
        summary: String,
        createdAt: String? = nil,
        succeeded: Bool = true
    ) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        self.id = id
        self.prompt = prompt
        self.tool = tool
        self.summary = summary
        self.createdAt = createdAt ?? df.string(from: Date())
        self.succeeded = succeeded
    }
}

public struct KaonaPendingPcTask: Codable, Identifiable, Equatable {
    public var id: String
    public var instruction: String
    public var createdAtISO: String
    public var status: String // "queued" | "dispatched"

    public init(
        id: String = UUID().uuidString,
        instruction: String,
        createdAtISO: String = ISO8601DateFormatter().string(from: Date()),
        status: String = "queued"
    ) {
        self.id = id
        self.instruction = instruction
        self.createdAtISO = createdAtISO
        self.status = status
    }
}

@MainActor
public final class KaonaAssistantAgent: ObservableObject {
    public static let shared = KaonaAssistantAgent()

    @Published public var isProcessing: Bool = false
    @Published public var isListeningCommand: Bool = false
    @Published public var liveCommandTranscript: String = ""
    @Published public var logs: [KaonaAgentExecutionLog] = []
    @Published public var pendingPcTasks: [KaonaPendingPcTask] = []

    private let eventStore = EKEventStore()
    private let logsKey = "kaona_assistant_logs_v1"
    private let pcQueueKey = "kaona_pending_pc_tasks_v1"

    // Dedicated direct voice capture when user taps "Parler à Kaona" button
    private var cmdRecognizerTask: SFSpeechRecognitionTask?
    private var cmdRequest: SFSpeechAudioBufferRecognitionRequest?
    private var cmdAudioEngine: AVAudioEngine?
    private var cmdAutoStopWork: DispatchWorkItem?

    private init() {
        if let data = KaonaSharedConfig.sharedDefaults.data(forKey: logsKey),
           let decoded = try? JSONDecoder().decode([KaonaAgentExecutionLog].self, from: data) {
            self.logs = decoded
        }
        if let qData = KaonaSharedConfig.sharedDefaults.data(forKey: pcQueueKey),
           let qDecoded = try? JSONDecoder().decode([KaonaPendingPcTask].self, from: qData) {
            self.pendingPcTasks = qDecoded
        }
    }

    private func persistLogs() {
        let trimmed = Array(logs.prefix(25))
        logs = trimmed
        if let data = try? JSONEncoder().encode(trimmed) {
            KaonaSharedConfig.sharedDefaults.set(data, forKey: logsKey)
        }
    }

    private func persistPcQueue() {
        let trimmed = Array(pendingPcTasks.prefix(30))
        pendingPcTasks = trimmed
        if let data = try? JSONEncoder().encode(trimmed) {
            KaonaSharedConfig.sharedDefaults.set(data, forKey: pcQueueKey)
        }
    }

    // MARK: - Wake Word Detection ("Dis Kaona" / "Hey Kaona" / "Ok Kaona")

    public static func extractWakeCommand(from rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return nil }

        let wakePatterns = [
            #"^(?:euh\s+|hum\s+|alors\s+)?(?:dis(?:\s*-\s*moi)?|dit|di|dire|dites|hey|hé|eh|ok|okay|salut|bonjour|allô|allo|yo)\b[\s,.:!\?\-،]*(?:kaona|kahona|carona|caona|kawna|kawona|kona|corona|cahona|kaouna)(?:\s+(?:speech|flow))?\b[\s,.:!\?\-،]*(.+)$"#,
            #"^(?:kaona|kahona|carona|kona)(?:\s+(?:speech|flow))?\b[\s,.:!\?\-،]+((?:ajoute|rappelle|crée|prends|note|traduis|envoie|lance|exécute|fais|ouvre|ouvrir|cherche|verrouille|monte|baisse|coupe|mets|add|remind|create|translate|send|run|open|launch|lock)\b.+)$"#
        ]

        for pat in wakePatterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                if let match = rx.firstMatch(in: trimmed, options: [], range: nsRange),
                   match.numberOfRanges >= 2,
                   let r1 = Range(match.range(at: 1), in: trimmed) {
                    let extracted = String(trimmed[r1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if extracted.count >= 3 {
                        return extracted
                    }
                }
            }
        }
        return nil
    }

    public static func containsWakeTriggerPrefix(_ rawText: String) -> Bool {
        let low = rawText.lowercased()
        let triggers = [
            "dis kaona", "dit kaona", "dis, kaona", "dit, kaona", "hey kaona", "ok kaona", "salut kaona",
            "dis kahona", "hey kahona", "dis carona", "hey carona", "dis kona", "dis corona"
        ]
        return triggers.contains { low.contains($0) }
    }

    // MARK: - 1-Tap Dedicated Voice Prompt ("Parler à Kaona")

    public func toggleVoicePrompt() {
        if isListeningCommand {
            finishVoicePromptAndExecute()
        } else {
            startVoicePrompt()
        }
    }

    public func startVoicePrompt() {
        guard !isListeningCommand && !isProcessing else { return }
        let daemon = FlowAudioDaemon.shared
        daemon.stopSpeaking()
        if daemon.state == "listening" {
            daemon.cancelRecording()
        }
        daemon.cutMicrophoneStandby()

        do {
            try KaonaSharedConfig.configureHiFiPlayAndRecordSession(mode: .default)
        } catch {
            return
        }

        let localeId = daemon.uiLanguage.primarySpeechLocale
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        // Strict no-network mode: Apple's recognition stays on the iPhone, or doesn't run.
        guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: recognizer) else {
            daemon.statusMessage = KaonaL10n.tr("strict.no_dictation", daemon.uiLanguage)
            return
        }
        let engine = AVAudioEngine()
        req.shouldReportPartialResults = true
        req.contextualStrings = KaonaSharedConfig.speechContextualVocabulary + ["Kaona", "Dis Kaona", "Hey Kaona"]
        if #available(iOS 16.0, *) {
            req.addsPunctuation = true
        }

        let inputNode = engine.inputNode
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            req.append(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            return
        }

        self.cmdAudioEngine = engine
        self.cmdRequest = req
        self.liveCommandTranscript = ""
        self.isListeningCommand = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        self.cmdRecognizerTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            let txt = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isFinal = result?.isFinal ?? false
            let hasErr = (error != nil)
            Task { @MainActor in
                if !txt.isEmpty {
                    self.liveCommandTranscript = txt
                    self.scheduleAutoSilenceStop()
                }
                if (isFinal || hasErr) && self.isListeningCommand {
                    self.finishVoicePromptAndExecute()
                }
            }
        }
    }

    private func scheduleAutoSilenceStop() {
        cmdAutoStopWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self = self, self.isListeningCommand else { return }
                if !self.liveCommandTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.finishVoicePromptAndExecute()
                }
            }
        }
        cmdAutoStopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.45, execute: work)
    }

    public func finishVoicePromptAndExecute() {
        cmdAutoStopWork?.cancel()
        cmdAutoStopWork = nil
        cmdRequest?.endAudio()
        cmdRequest = nil
        cmdRecognizerTask?.cancel()
        cmdRecognizerTask = nil
        if let eng = cmdAudioEngine {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
        cmdAudioEngine = nil
        isListeningCommand = false

        let raw = liveCommandTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        liveCommandTranscript = ""
        _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()

        guard !raw.isEmpty else { return }
        let cleanedCmd = Self.extractWakeCommand(from: raw) ?? raw
        Task {
            await executeCommand(cleanedCmd, speakResponse: true)
        }
    }

    // MARK: - Structured Tool-Use Agent Planner & Executor

    public func executeCommand(_ rawCommand: String, speakResponse: Bool = true) async {
        let cmd = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty, !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        let lang = FlowAudioDaemon.shared.uiLanguage
        let planned = await planAgentAction(command: cmd, lang: lang)

        var summaryOut = ""
        var ok = true
        let toolKind = KaonaAgentToolKind(rawValue: planned.tool) ?? .answer

        switch toolKind {
        case .calendarEvent:
            let calRes = await createNativeCalendarEvent(
                title: planned.title.isEmpty ? cmd : planned.title,
                startISO: planned.startISO,
                durationMinutes: planned.durationMinutes > 0 ? planned.durationMinutes : 60,
                notes: planned.notes,
                lang: lang
            )
            ok = calRes.ok
            summaryOut = calRes.message

        case .googleCalendar:
            let isoFmt = ISO8601DateFormatter()
            let startDate = isoFmt.date(from: planned.startISO)
                ?? KaonaSmartScheduleExtractor.extract(from: cmd)?.startDate
                ?? Date().addingTimeInterval(3600)
            let durSec = TimeInterval(max(15, planned.durationMinutes > 0 ? planned.durationMinutes : 60) * 60)
            let gItem = KaonaDetectedScheduleItem(
                title: planned.title.isEmpty ? (KaonaSmartScheduleExtractor.extract(from: cmd)?.title ?? cmd) : planned.title,
                startDate: startDate,
                endDate: startDate.addingTimeInterval(durSec),
                notes: planned.notes.isEmpty ? cmd : planned.notes
            )
            let gRes = KaonaCalendarRemindersBridge.shared.openInGoogleCalendar(item: gItem, lang: lang)
            ok = gRes.ok
            summaryOut = gRes.message

        case .iosReminder:
            let remRes = await createNativeReminder(
                title: planned.title.isEmpty ? cmd : planned.title,
                dueISO: planned.startISO,
                notes: planned.notes,
                lang: lang
            )
            ok = remRes.ok
            summaryOut = remRes.message

        case .kaonaNote:
            let noteBody = planned.notes.isEmpty ? (planned.title.isEmpty ? cmd : planned.title) : planned.notes
            let noteTitle = planned.title.isEmpty ? nil : planned.title
            FlowAudioDaemon.shared.saveVoiceNote(content: noteBody, customTitle: noteTitle)
            summaryOut = lang == .fr
                ? "📝 Note enregistrée et synchronisée via Kaona ID : « \(String(noteBody.prefix(70))) »"
                : "📝 Saved to Kaona Notes: “\(String(noteBody.prefix(70)))”"

        case .translate:
            let targetCode = planned.targetLang.lowercased()
            let targetLang = KaonaUILanguage(rawValue: targetCode) ?? (lang == .fr ? .en : .fr)
            let translated = planned.translatedText.isEmpty ? planned.spokenReply : planned.translatedText
            let sourcePhrase = planned.title.isEmpty ? cmd : planned.title
            KaonaTranslateManager.shared.presentQuickTranslation(
                original: sourcePhrase,
                translated: translated,
                sourceLang: lang,
                targetLang: targetLang,
                speakAloud: speakResponse
            )
            NotificationCenter.default.post(
                name: Notification.Name("fr.lucasmoreau.kaonaspeech.selectDashboardTab"),
                object: 1
            )
            summaryOut = "\(targetLang.nativeLabel) : \(translated)"
            let logEntry = KaonaAgentExecutionLog(prompt: cmd, tool: .translate, summary: summaryOut, succeeded: true)
            logs.insert(logEntry, at: 0)
            persistLogs()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return

        case .pcAgent:
            let pcRes = await dispatchHeadlessPcAgentTask(instruction: planned.pcInstruction.isEmpty ? cmd : planned.pcInstruction, lang: lang)
            ok = pcRes.ok
            summaryOut = pcRes.message

        case .answer:
            summaryOut = planned.spokenReply.isEmpty
                ? (lang == .fr ? "C’est fait." : "Done.")
                : planned.spokenReply
        }

        let logEntry = KaonaAgentExecutionLog(
            prompt: cmd,
            tool: toolKind,
            summary: summaryOut,
            succeeded: ok
        )
        logs.insert(logEntry, at: 0)
        persistLogs()

        UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .warning)
        if speakResponse && !summaryOut.isEmpty {
            let cleanSpoken = summaryOut
                .replacingOccurrences(of: "📝 ", with: "")
                .replacingOccurrences(of: "📅 ", with: "")
                .replacingOccurrences(of: "⏰ ", with: "")
                .replacingOccurrences(of: "💻 ", with: "")
            FlowAudioDaemon.shared.toggleSpeak(text: cleanSpoken, itemId: "assistant_\(logEntry.id)")
        }
    }

    // MARK: - LLM JSON Tool Router + Offline Deterministic Fallback

    private struct PlannedAgentCall {
        var tool: String = "answer"
        var title: String = ""
        var startISO: String = ""
        var durationMinutes: Int = 60
        var notes: String = ""
        var targetLang: String = "en"
        var translatedText: String = ""
        var pcInstruction: String = ""
        var spokenReply: String = ""
    }

    private func planAgentAction(command: String, lang: KaonaUILanguage) async -> PlannedAgentCall {
        let now = Date()
        let isoFmt = ISO8601DateFormatter()
        isoFmt.timeZone = .current
        isoFmt.formatOptions = [.withInternetDateTime]
        let nowISO = isoFmt.string(from: now)

        let dfHuman = DateFormatter()
        dfHuman.locale = Locale(identifier: lang == .fr ? "fr_FR" : "en_US")
        dfHuman.dateFormat = "EEEE d MMMM yyyy HH:mm"
        let nowHuman = dfHuman.string(from: now)

        let sysPrompt = """
        You are "Kaona", the intelligent voice assistant inside Kaona Flow on iOS.
        Current local date/time: \(nowHuman) (\(nowISO)).
        Choose the single best tool for the user's request and output ONLY valid JSON matching this exact schema (no markdown fences):
        {
          "tool": "calendar_event" | "google_calendar" | "ios_reminder" | "kaona_note" | "translate" | "pc_agent" | "answer",
          "title": "short title or source text",
          "start_iso": "ISO8601 local timestamp with timezone offset if date/time mentioned, else empty string",
          "duration_minutes": 60,
          "notes": "extra details or full note content",
          "target_lang": "2-letter code among en,fr,es,de,it,pt,nl,pl,tr,ru,ar,sv,ja,ko,zh",
          "translated_text": "exact translation if tool == translate",
          "pc_instruction": "exact command if user asks to do something on their PC / computer / Windows / Docker / NAS",
          "spoken_reply": "concise natural 1-2 sentence answer in the user's language (\(lang.rawValue))"
        }
        Rules:
        - If the user explicitly mentions "Google Calendar" or "Google Agenda" -> "google_calendar".
        - Appointments, meetings, dentist, lunch, events with a time -> "calendar_event".
        - Reminders, to-dos, tasks ("rappelle-moi de...", "remind me to...", "ajoute une tâche") -> "ios_reminder".
        - Saving a note/idea ("prends une note", "note que...") -> "kaona_note".
        - Translating a phrase ("traduis en japonais...", "comment dit-on...") -> "translate".
        - Controlling or running an action on PC / Windows / Desktop / NAS / Server -> "pc_agent".
        - General questions or conversation -> "answer".
        """

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        var rawJson: String? = nil
        if !groqKey.isEmpty {
            rawJson = await callGroqJSON(apiKey: groqKey, sys: sysPrompt, user: command)
        }
        if rawJson == nil && !geminiKey.isEmpty && geminiKey.hasPrefix("AIza") {
            rawJson = await callGeminiJSON(apiKey: geminiKey, sys: sysPrompt, user: command)
        }

        if let rawJson = rawJson, let parsed = parsePlannedJSON(rawJson) {
            return parsed
        }
        return offlineHeuristicPlan(command: command, lang: lang, now: now)
    }

    private func parsePlannedJSON(_ text: String) -> PlannedAgentCall? {
        guard let startIdx = text.firstIndex(of: "{"),
              let endIdx = text.lastIndex(of: "}") else { return nil }
        let slice = String(text[startIdx...endIdx])
        guard let data = slice.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var out = PlannedAgentCall()
        out.tool = (dict["tool"] as? String) ?? "answer"
        out.title = (dict["title"] as? String) ?? ""
        out.startISO = (dict["start_iso"] as? String) ?? ""
        out.durationMinutes = (dict["duration_minutes"] as? Int) ?? 60
        out.notes = (dict["notes"] as? String) ?? ""
        out.targetLang = (dict["target_lang"] as? String) ?? "en"
        out.translatedText = (dict["translated_text"] as? String) ?? ""
        out.pcInstruction = (dict["pc_instruction"] as? String) ?? ""
        out.spokenReply = (dict["spoken_reply"] as? String) ?? ""
        return out
    }

    private func offlineHeuristicPlan(command: String, lang: KaonaUILanguage, now: Date) -> PlannedAgentCall {
        let low = command.lowercased()
        var call = PlannedAgentCall()

        if low.contains("sur mon pc") || low.contains("sur l'ordi") || low.contains("sur mon ordinateur") || low.contains("on my pc") || low.contains("on my computer") {
            call.tool = "pc_agent"
            call.pcInstruction = command
            return call
        }
        if low.contains("rappelle") || low.contains("rappel ") || low.contains("tâche") || low.contains("remind") || low.contains("todo") {
            call.tool = "ios_reminder"
            call.title = command
                .replacingOccurrences(of: #"(?i)^(?:rappelle-moi\s+de\s+|rappelle-moi\s+d'|ajoute\s+un\s+rappel\s*:?\s*|remind\s+me\s+to\s+)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let dt = Self.parseRelativeDateOffline(from: low, now: now) {
                let fmt = ISO8601DateFormatter()
                fmt.timeZone = .current
                call.startISO = fmt.string(from: dt)
            }
            return call
        }
        if low.contains("google calendar") || low.contains("google agenda") || low.contains("gcal") {
            call.tool = "google_calendar"
            let extracted = KaonaSmartScheduleExtractor.extract(from: command, now: now, alwaysFallback: true)
            call.title = extracted?.title ?? command
            if let dt = extracted?.startDate {
                let fmt = ISO8601DateFormatter()
                fmt.timeZone = .current
                call.startISO = fmt.string(from: dt)
            }
            return call
        }
        if low.contains("calendrier") || low.contains("rendez-vous") || low.contains("rdv") || low.contains("agenda") || low.contains("calendar") || low.contains("appointment") {
            call.tool = "calendar_event"
            call.title = command
                .replacingOccurrences(of: #"(?i)^(?:ajoute\s+(?:un\s+)?(?:rendez-vous|rdv|événement)\s*:?\s*|mets\s+dans\s+mon\s+calendrier\s*:?\s*)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let dt = Self.parseRelativeDateOffline(from: low, now: now) ?? now.addingTimeInterval(3600)
            let fmt = ISO8601DateFormatter()
            fmt.timeZone = .current
            call.startISO = fmt.string(from: dt)
            return call
        }
        if low.contains("prends une note") || low.contains("note que") || low.contains("nouvelle note") || low.contains("take a note") {
            call.tool = "kaona_note"
            call.notes = command
                .replacingOccurrences(of: #"(?i)^(?:prends\s+une\s+note\s*:?\s*|note\s+que\s+|take\s+a\s+note\s*:?\s*)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return call
        }
        call.tool = "kaona_note"
        call.notes = command
        call.spokenReply = lang == .fr
            ? "Note enregistrée dans Kaona Flow : \(command)"
            : "Saved in Kaona Flow: \(command)"
        return call
    }

    private static func parseRelativeDateOffline(from low: String, now: Date) -> Date? {
        var cal = Calendar.current
        cal.timeZone = .current
        var baseDate = now
        if low.contains("après-demain") || low.contains("apres-demain") {
            baseDate = cal.date(byAdding: .day, value: 2, to: now) ?? now
        } else if low.contains("demain") || low.contains("tomorrow") {
            baseDate = cal.date(byAdding: .day, value: 1, to: now) ?? now
        }

        var hour: Int? = nil
        var minute: Int = 0
        if let rx = try? NSRegularExpression(pattern: #"\b(\d{1,2})\s*(?:h|heures?|:)\s*(\d{0,2})\b"#, options: [.caseInsensitive]) {
            let range = NSRange(low.startIndex..<low.endIndex, in: low)
            if let m = rx.firstMatch(in: low, options: [], range: range),
               let rH = Range(m.range(at: 1), in: low),
               let hVal = Int(low[rH]), (0...23).contains(hVal) {
                hour = hVal
                if m.numberOfRanges >= 3, let rM = Range(m.range(at: 2), in: low), let mVal = Int(low[rM]), (0...59).contains(mVal) {
                    minute = mVal
                }
            }
        }
        if let h = hour {
            var comps = cal.dateComponents([.year, .month, .day], from: baseDate)
            comps.hour = h
            comps.minute = minute
            if let built = cal.date(from: comps) {
                return built
            }
        }
        if baseDate != now {
            var comps = cal.dateComponents([.year, .month, .day], from: baseDate)
            comps.hour = 9
            comps.minute = 0
            return cal.date(from: comps)
        }
        return nil
    }

    // MARK: - Native EventKit Calendar & Reminders Execution

    private func createNativeCalendarEvent(
        title: String,
        startISO: String,
        durationMinutes: Int,
        notes: String,
        lang: KaonaUILanguage
    ) async -> (ok: Bool, message: String) {
        let granted: Bool
        do {
            if #available(iOS 17.0, *) {
                granted = try await eventStore.requestWriteOnlyAccessToEvents()
            } else {
                granted = try await eventStore.requestAccess(to: .event)
            }
        } catch {
            granted = false
        }

        guard granted else {
            return (
                false,
                lang == .fr
                    ? "Autorise l’accès Calendrier dans Réglages iOS → Kaona Flow."
                    : "Please allow Calendar access in iOS Settings → Kaona Flow."
            )
        }

        let isoFmt = ISO8601DateFormatter()
        let startDate = isoFmt.date(from: startISO)
            ?? Self.parseRelativeDateOffline(from: title.lowercased(), now: Date())
            ?? Date().addingTimeInterval(3600)
        let endDate = startDate.addingTimeInterval(TimeInterval(max(15, durationMinutes) * 60))

        let event = EKEvent(eventStore: eventStore)
        event.title = title
        event.startDate = startDate
        event.endDate = endDate
        if !notes.isEmpty {
            event.notes = notes
        }
        event.calendar = eventStore.defaultCalendarForNewEvents ?? eventStore.calendars(for: .event).first
        event.addAlarm(EKAlarm(relativeOffset: -900)) // 15 min before

        do {
            try eventStore.save(event, span: .thisEvent)
            let df = DateFormatter()
            df.locale = Locale(identifier: lang == .fr ? "fr_FR" : "en_US")
            df.dateStyle = .medium
            df.timeStyle = .short
            let formatted = df.string(from: startDate)
            return (
                true,
                lang == .fr
                    ? "📅 Ajouté au calendrier : « \(title) » le \(formatted)."
                    : "📅 Added to Calendar: “\(title)” on \(formatted)."
            )
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func createNativeReminder(
        title: String,
        dueISO: String,
        notes: String,
        lang: KaonaUILanguage
    ) async -> (ok: Bool, message: String) {
        let granted: Bool
        do {
            if #available(iOS 17.0, *) {
                granted = try await eventStore.requestFullAccessToReminders()
            } else {
                granted = try await eventStore.requestAccess(to: .reminder)
            }
        } catch {
            granted = false
        }

        guard granted else {
            return (
                false,
                lang == .fr
                    ? "Autorise l’accès Rappels dans Réglages iOS → Kaona Flow."
                    : "Please allow Reminders access in iOS Settings → Kaona Flow."
            )
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = title
        if !notes.isEmpty {
            reminder.notes = notes
        }
        reminder.calendar = eventStore.defaultCalendarForNewReminders() ?? eventStore.calendars(for: .reminder).first

        let isoFmt = ISO8601DateFormatter()
        if let dueDate = isoFmt.date(from: dueISO) ?? Self.parseRelativeDateOffline(from: title.lowercased(), now: Date()) {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: dueDate)
            reminder.addAlarm(EKAlarm(absoluteDate: dueDate))
        }

        do {
            try eventStore.save(reminder, commit: true)
            return (
                true,
                lang == .fr
                    ? "⏰ Rappel créé : « \(title) »."
                    : "⏰ Reminder created: “\(title)”."
            )
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Zero-Trust PC Agent Bridge (LAN + Tailscale Failover + Kaona ID Auto-Pairing)

    private func dispatchHeadlessPcAgentTask(
        instruction: String,
        lang: KaonaUILanguage
    ) async -> (ok: Bool, message: String) {
        // Strict no-network mode: the PC at home is another machine. Nothing is sent or queued.
        if KaonaNetworkGate.isStrictMode {
            return (false, KaonaL10n.tr("strict.blocked", lang))
        }
        var primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        // Zero-click auto-discovery: if not paired yet, pull pairing metadata from Kaona ID first!
        if primaryBase.isEmpty && tsBase.isEmpty && KaonaIdClient.shared.currentStatus.connected {
            await FlowAudioDaemon.shared.syncAll()
            primaryBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            tsBase = KaonaSharedConfig.tailscaleEngineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var endpoints: [(base: String, timeout: TimeInterval)] = []
        if !primaryBase.isEmpty {
            endpoints.append((primaryBase, 2.4))
        }
        if !tsBase.isEmpty && tsBase != primaryBase {
            endpoints.append((tsBase, 3.8))
        }

        if endpoints.isEmpty {
            return (
                false,
                lang == .fr
                    ? "📱 Ton iPhone n’est pas encore jumelé à ton PC : connecte-toi à Kaona ID ou scanne le QR Mobile dans Kaona Flow sur Windows."
                    : "📱 Your iPhone is not paired with your PC yet: sign into Kaona ID or scan the Mobile QR in Kaona Flow on Windows."
            )
        }

        let body: [String: Any] = [
            "instruction": instruction,
            "source": "Kaona Speech iOS (Hey Kaona)",
            "language": lang.rawValue,
            "prefer_headless_mcp": true
        ]
        let bodyData = try? JSONSerialization.data(withJSONObject: body)
        var sawUnauthorized = false

        for candidate in endpoints {
            guard let url = URL(string: "\(candidate.base)/api/mobile/agent") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = candidate.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/agent")

            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 {
                    // Appareil révoqué ou ancien appairage (v3) : oublie l'appairage local.
                    if let rejection = KaonaGatewaySigner.handlePairingRejection(resp, data: data) {
                        return (false, rejection)
                    }
                    sawUnauthorized = true
                    continue
                }
                // Réponse 2xx sans signature valide : ignorée, comme un échec réseau.
                if (200...299).contains(http.statusCode),
                   KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce) {
                    let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                    let okVal = (json["ok"] as? Bool) ?? true
                    let replyText: String
                    if let msg = json["message"] as? String, !msg.isEmpty {
                        replyText = msg
                    } else {
                        replyText = lang == .fr
                            ? "💻 Action exécutée sur ton PC : « \(instruction) »."
                            : "💻 Executed on your PC: “\(instruction)”."
                    }
                    var item = KaonaPendingPcTask(instruction: instruction, status: okVal ? "dispatched" : "failed")
                    item.status = okVal ? "dispatched" : "failed"
                    pendingPcTasks.insert(item, at: 0)
                    persistPcQueue()
                    return (okVal, replyText)
                }
            }
        }

        if sawUnauthorized {
            return (
                false,
                lang == .fr
                    ? "🔒 Jeton PC expiré ou invalide — synchronise Kaona ID ou rescanne le QR Mobile sur ton PC."
                    : "🔒 PC pairing token expired — sync Kaona ID or rescan the Mobile QR on your PC."
            )
        }

        // PC unreachable right now (e.g. powered off / asleep): queue + save note transparently
        let queued = KaonaPendingPcTask(instruction: instruction, status: "queued")
        pendingPcTasks.insert(queued, at: 0)
        persistPcQueue()
        FlowAudioDaemon.shared.saveVoiceNote(
            content: "💻 [Action Agent PC en attente — PC hors ligne]\nCommande : \(instruction)",
            customTitle: "🤖 Agent PC — \(String(instruction.prefix(34)))"
        )
        let pcLabel = KaonaSharedConfig.pairedPcName.isEmpty ? "ton PC" : KaonaSharedConfig.pairedPcName
        return (
            false,
            lang == .fr
                ? "📡 \(pcLabel) est hors de portée Wi-Fi / Tailscale (éteint ou en veille) — commande mise en attente : « \(instruction) »."
                : "📡 \(pcLabel) is unreachable over Wi-Fi / Tailscale — queued: “\(instruction)”."
        )
    }

    // MARK: - Cloud LLM Helpers

    private func callGroqJSON(apiKey: String, sys: String, user: String) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.5
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "model": "llama-3.3-70b-versatile",
            "temperature": 0.1,
            "max_tokens": 520,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": sys],
                ["role": "user", "content": user]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let out = msg["content"] as? String else { return nil }
        return out
    }

    private func callGeminiJSON(apiKey: String, sys: String, user: String) async -> String? {
        for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-2.5-flash"] {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 4.5) else { continue }
            var genCfg: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 520,
                "responseMimeType": "application/json"
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }
            let body: [String: Any] = [
                "system_instruction": ["parts": [["text": sys]]],
                "contents": [["role": "user", "parts": [["text": user]]]],
                "generationConfig": genCfg
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                continue
            }
            if http.statusCode == 401 || http.statusCode == 402 || http.statusCode == 403 {
                return nil
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let out = parts.first?["text"] as? String,
                  !out.isEmpty else {
                continue
            }
            return out
        }
        return nil
    }
}

// MARK: - SwiftUI "Dis Kaona / Hey Kaona" Agent Card

public struct KaonaAssistantCardView: View {
    @ObservedObject private var agent = KaonaAssistantAgent.shared
    @EnvironmentObject var daemon: FlowAudioDaemon
    @State private var manualCommandText: String = ""

    public init() {}

    private var lang: KaonaUILanguage { daemon.uiLanguage }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    Text(KaonaL10n.tr("assistant.title", lang))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.68))
                        .lineLimit(1)
                }
                Spacer()
                Button(action: {
                    agent.toggleVoicePrompt()
                }) {
                    HStack(spacing: 5) {
                        if agent.isProcessing {
                            ProgressView()
                                .scaleEffect(0.65)
                                .tint(.black)
                        } else {
                            Image(systemName: agent.isListeningCommand ? "stop.fill" : "mic.fill")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        Text(
                            agent.isListeningCommand
                                ? KaonaL10n.finishButton(lang)
                                : KaonaL10n.tr("assistant.ask_btn", lang)
                        )
                        .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundColor(agent.isListeningCommand ? .white : .black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(
                            agent.isListeningCommand
                                ? Color(red: 0.88, green: 0.22, blue: 0.16)
                                : Color(red: 0.56, green: 0.90, blue: 0.84)
                        )
                    )
                }
                .buttonStyle(.plain)
            }

            Text(KaonaL10n.tr("assistant.desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.72))

            if agent.isListeningCommand {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                    Text(
                        agent.liveCommandTranscript.isEmpty
                            ? (lang == .fr ? "Je t’écoute… (ex : « Ajoute RDV demain à 14h »)" : "Listening…")
                            : agent.liveCommandTranscript
                    )
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(red: 0.62, green: 0.94, blue: 0.86))
                    .lineLimit(2)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.35))
                .cornerRadius(12)
            }

            HStack(spacing: 8) {
                TextField(KaonaL10n.tr("assistant.placeholder", lang), text: $manualCommandText)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.35))
                    .foregroundColor(.white)
                    .cornerRadius(12)
                    .onSubmit {
                        submitManual()
                    }

                if !manualCommandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: submitManual) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle(
                isOn: Binding(
                    get: { daemon.keyboardSettings.heyKaonaEnabled },
                    set: { v in
                        var next = daemon.keyboardSettings
                        next.heyKaonaEnabled = v
                        daemon.updateKeyboardSettings(next)
                    }
                )
            ) {
                Text(KaonaL10n.tr("assistant.toggle_cmd", lang))
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.88))
            }

            if let latest = agent.logs.first {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: latest.tool.iconName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        Text(latest.tool.badgeLabel(lang))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        Text("• \(latest.createdAt)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Color(white: 0.55))
                        Spacer()
                        Button(action: {
                            daemon.toggleSpeak(text: latest.summary, itemId: "assistant_\(latest.id)")
                        }) {
                            Image(systemName: daemon.speakingItemId == "assistant_\(latest.id)" ? "stop.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(latest.summary)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(Color.black.opacity(0.32))
                .cornerRadius(14)
            }
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.26), lineWidth: 1)
        )
    }

    private func submitManual() {
        let txt = manualCommandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty else { return }
        manualCommandText = ""
        let cleaned = KaonaAssistantAgent.extractWakeCommand(from: txt) ?? txt
        Task {
            await agent.executeCommand(cleaned, speakResponse: true)
        }
    }
}
