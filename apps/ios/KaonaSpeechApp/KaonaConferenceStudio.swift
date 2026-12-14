import AVFoundation
import Foundation
import Speech
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Data Models (100% Parity with Kaona Flow Windows Conference Engine)

public struct KaonaConferenceSegment: Codable, Identifiable, Equatable {
    public var id: String
    public var startSec: Double
    public var endSec: Double
    public var clockTime: String
    public var speaker: String
    public var speakerClusterId: Int
    public var speakerConfirmed: Bool
    public var text: String
    public var translatedText: String?
    public var translatedLang: String?
    public var pitchHz: Double
    public var detectedLang: String

    public init(
        id: String = UUID().uuidString,
        startSec: Double,
        endSec: Double,
        clockTime: String,
        speaker: String,
        speakerClusterId: Int = 0,
        speakerConfirmed: Bool = false,
        text: String,
        translatedText: String? = nil,
        translatedLang: String? = nil,
        pitchHz: Double = 0.0,
        detectedLang: String = "fr"
    ) {
        self.id = id
        self.startSec = startSec
        self.endSec = max(startSec, endSec)
        self.clockTime = clockTime
        self.speaker = speaker
        self.speakerClusterId = speakerClusterId
        self.speakerConfirmed = speakerConfirmed
        self.text = text
        self.translatedText = translatedText
        self.translatedLang = translatedLang
        self.pitchHz = pitchHz
        self.detectedLang = detectedLang
    }

    public var mmssBadge: String {
        let s = max(0, Int(startSec))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    public var fullTimestampBadge: String {
        clockTime.isEmpty ? "[\(mmssBadge)]" : "[\(mmssBadge) • \(clockTime)]"
    }
}

public struct KaonaConferenceBookmark: Codable, Identifiable, Equatable {
    public var id: String
    public var timestampSec: Double
    public var clockTime: String
    public var label: String
    public var excerpt: String

    public init(
        id: String = UUID().uuidString,
        timestampSec: Double,
        clockTime: String,
        label: String = "Temps fort",
        excerpt: String = ""
    ) {
        self.id = id
        self.timestampSec = timestampSec
        self.clockTime = clockTime
        self.label = label
        self.excerpt = excerpt
    }

    public var mmss: String {
        let s = max(0, Int(timestampSec))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

public struct KaonaSpeakerStat: Codable, Identifiable, Equatable {
    public var id: String { speaker }
    public var speaker: String
    public var turns: Int
    public var words: Int
    public var sharePercent: Int
}

public struct KaonaSpeakerClueSuggestion: Codable, Identifiable, Equatable {
    public var id: String
    public var suggestedName: String
    public var targetSpeaker: String
    public var clusterId: Int
    public var evidenceQuote: String

    public init(
        id: String = UUID().uuidString,
        suggestedName: String,
        targetSpeaker: String,
        clusterId: Int,
        evidenceQuote: String
    ) {
        self.id = id
        self.suggestedName = suggestedName
        self.targetSpeaker = targetSpeaker
        self.clusterId = clusterId
        self.evidenceQuote = evidenceQuote
    }
}

public struct KaonaVoiceprintProfile: Codable, Identifiable, Equatable {
    public var id: String { speakerName.lowercased() }
    public var speakerName: String
    public var medianPitchHz: Double
    public var sampleCount: Int
    public var updatedAt: String
}

public struct KaonaCompactedTurn: Codable, Identifiable, Equatable {
    public var id: String
    public var timestampSec: Double
    public var clockTime: String
    public var speaker: String
    public var text: String

    public init(
        id: String = UUID().uuidString,
        timestampSec: Double,
        clockTime: String,
        speaker: String,
        text: String
    ) {
        self.id = id
        self.timestampSec = timestampSec
        self.clockTime = clockTime
        self.speaker = speaker
        self.text = text
    }

    public var badge: String {
        let s = max(0, Int(timestampSec))
        let mmss = String(format: "%02d:%02d", s / 60, s % 60)
        return clockTime.isEmpty ? "[\(mmss)]" : "[\(mmss) • \(clockTime)]"
    }
}

public struct KaonaConferenceCompactedData: Codable, Equatable {
    public var autoTitle: String
    public var contextOverview: String
    public var compactedNarrative: String
    public var keyPoints: [String]
    public var bySpeaker: [String: [String]]
    public var speakerStats: [KaonaSpeakerStat]
    public var compactedTurns: [KaonaCompactedTurn]
    public var actionItems: [String]
    public var topics: [String]

    public static let empty = KaonaConferenceCompactedData(
        autoTitle: "Nouvelle conférence",
        contextOverview: "",
        compactedNarrative: "",
        keyPoints: [],
        bySpeaker: [:],
        speakerStats: [],
        compactedTurns: [],
        actionItems: [],
        topics: []
    )
}

public struct KaonaConferenceQAItem: Codable, Identifiable, Equatable {
    public var id: String
    public var question: String
    public var answer: String
    public var createdAt: String

    public init(id: String = UUID().uuidString, question: String, answer: String) {
        self.id = id
        self.question = question
        self.answer = answer
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        self.createdAt = df.string(from: Date())
    }
}

/// Default speakers of a new meeting: the person holding the iPhone, then the other one.
/// Stored with the record, so the label stays in the language chosen when the meeting began.
public enum KaonaConferenceDefaults {
    public static var selfName: String { KaonaL10n.current == .fr ? "Moi" : "Me" }
    public static var participants: [String] { [selfName, "Interlocuteur 2"] }
}

public struct KaonaConferenceRecord: Codable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var createdAt: String
    public var durationSec: Double
    public var participants: [String]
    public var segments: [KaonaConferenceSegment]
    public var bookmarks: [KaonaConferenceBookmark]
    public var humanNotes: String
    // Hybrid notes. Property name kept on purpose: it is the JSON key of the conferences already
    // saved on the iPhone (synthesized Codable), renaming it would drop them at decoding.
    public var granolaEnrichedNotes: String
    public var aiExecutiveDigest: String
    public var compacted: KaonaConferenceCompactedData
    public var speakerSuggestions: [KaonaSpeakerClueSuggestion]
    public var dismissedSuggestionNames: [String]
    public var qaHistory: [KaonaConferenceQAItem]

    public init(
        id: String = UUID().uuidString,
        title: String = "",
        createdAt: String = ISO8601DateFormatter().string(from: Date()),
        durationSec: Double = 0,
        participants: [String] = KaonaConferenceDefaults.participants,
        segments: [KaonaConferenceSegment] = [],
        bookmarks: [KaonaConferenceBookmark] = [],
        humanNotes: String = "",
        granolaEnrichedNotes: String = "",
        aiExecutiveDigest: String = "",
        compacted: KaonaConferenceCompactedData = .empty,
        speakerSuggestions: [KaonaSpeakerClueSuggestion] = [],
        dismissedSuggestionNames: [String] = [],
        qaHistory: [KaonaConferenceQAItem] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.durationSec = durationSec
        self.participants = participants
        self.segments = segments
        self.bookmarks = bookmarks
        self.humanNotes = humanNotes
        self.granolaEnrichedNotes = granolaEnrichedNotes
        self.aiExecutiveDigest = aiExecutiveDigest
        self.compacted = compacted
        self.speakerSuggestions = speakerSuggestions
        self.dismissedSuggestionNames = dismissedSuggestionNames
        self.qaHistory = qaHistory
    }

    public var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty && !t.lowercased().hasPrefix("nouvelle conférence") {
            return t
        }
        if !compacted.autoTitle.isEmpty {
            return compacted.autoTitle
        }
        return "Conférence Kaona Flow"
    }

    public var wordCount: Int {
        segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }
}

public enum KaonaConferenceExportFormat: String, CaseIterable, Identifiable {
    case mdComplete = "md_complete"
    case mdCompacted = "md_compacted"
    case txtFull = "txt_full"
    case txtCompacted = "txt_compacted"
    case srt = "srt"
    case csv = "csv"
    case html = "html"
    case json = "json"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .mdComplete: return "📄 Markdown Complet (.md)"
        case .mdCompacted: return "✨ Markdown Compacté (.md)"
        case .txtFull: return "📜 Texte Intégral (.txt)"
        case .txtCompacted: return "📋 Texte Synthèse (.txt)"
        case .srt: return "🎬 Sous-titres (.srt)"
        case .csv: return "📊 Tableur Excel (.csv)"
        case .html: return "🌐 Rapport Exécutif (.html)"
        case .json: return "🔧 Données Structurées (.json)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .mdComplete, .mdCompacted: return "md"
        case .txtFull, .txtCompacted: return "txt"
        case .srt: return "srt"
        case .csv: return "csv"
        case .html: return "html"
        case .json: return "json"
        }
    }
}

// MARK: - Acoustic F0 Diarizer, Conversational Name Detector & Compaction Engine

enum KaonaConferenceDSP {
    /// Computes median fundamental frequency F0 (`75..320 Hz`) via frame autocorrelation on 16 kHz mono PCM16 samples.
    static func analyzeVoicePitchHz(samples16k: [Int16]) -> Double {
        guard samples16k.count >= 3200 else { return 0.0 }
        let sr = 16000
        let frameLen = 640 // 40 ms
        let hop = 320      // 20 ms
        let minLag = Int(Double(sr) / 320.0) // ~50
        let maxLag = Int(Double(sr) / 75.0)  // ~213
        let maxCount = min(samples16k.count, sr * 6)

        var floats = [Float](repeating: 0, count: maxCount)
        var sumSqGlobal: Float = 0
        for i in 0..<maxCount {
            let v = Float(samples16k[i]) / 32768.0
            floats[i] = v
            sumSqGlobal += v * v
        }
        let rmsGlobal = sqrt(sumSqGlobal / Float(maxCount))
        guard rmsGlobal >= 0.003 else { return 0.0 }

        var f0List: [Double] = []
        var start = 0
        while start + frameLen <= maxCount {
            defer { start += hop }
            var mean: Float = 0
            var sq: Float = 0
            for j in 0..<frameLen {
                let s = floats[start + j]
                mean += s
                sq += s * s
            }
            let rms = sqrt(sq / Float(frameLen))
            if rms < rmsGlobal * 0.45 { continue }
            mean /= Float(frameLen)

            var r0: Float = 0
            for j in 0..<frameLen {
                let d = floats[start + j] - mean
                r0 += d * d
            }
            if r0 <= 1e-8 { continue }

            var bestLag = minLag
            var bestCorr: Float = -1
            for lag in minLag...min(maxLag, frameLen - 2) {
                var acc: Float = 0
                let limit = frameLen - lag
                for j in 0..<limit {
                    acc += (floats[start + j] - mean) * (floats[start + j + lag] - mean)
                }
                if acc > bestCorr {
                    bestCorr = acc
                    bestLag = lag
                }
            }
            if (bestCorr / r0) >= 0.32 {
                let f0 = Double(sr) / Double(bestLag)
                if f0 >= 75.0 && f0 <= 320.0 {
                    f0List.append(f0)
                }
            }
        }
        guard !f0List.isEmpty else { return 0.0 }
        f0List.sort()
        return f0List[f0List.count / 2]
    }

    static func makeWavData16k(samples: [Int16]) -> Data {
        let sampleRate: UInt32 = 16000
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)
        let riffSize = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { data.append(contentsOf: $0) }
        data.append("WAVEfmt ".data(using: .ascii)!)
        let fmtChunkSize: UInt32 = 16
        let audioFormat: UInt16 = 1
        withUnsafeBytes(of: fmtChunkSize.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: audioFormat.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: numChannels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                data.append(UnsafeBufferPointer(
                    start: UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self),
                    count: Int(dataSize)
                ))
            }
        }
        return data
    }

    /// Detects self-introductions ("Moi c'est Marc", "Je m'appelle Sarah") and direct addresses ("Salut Marc", "Merci Camille").
    static func detectSpeakerNameClues(
        segments: [KaonaConferenceSegment],
        dismissed: Set<String>
    ) -> [KaonaSpeakerClueSuggestion] {
        var out: [KaonaSpeakerClueSuggestion] = []
        let stopNames: Set<String> = [
            "Bonjour", "Salut", "Merci", "Oui", "Non", "Alors", "Donc", "Bien", "Tout", "Tous",
            "Madame", "Monsieur", "Docteur", "Vraiment", "Super", "Ok", "Okay", "Kaona"
        ]

        let selfIntroRx = try? NSRegularExpression(
            pattern: #"(?:\bmoi\s+c['’]est|\bje\s+m['’]appelle|\bmy\s+name\s+is|\bi\s+am)\s+([A-ZÀ-ÖØ-Ý][a-zà-öø-ÿ\-]{2,18})\b"#
        )
        let directAddrRx = try? NSRegularExpression(
            pattern: #"(?:\bsalut|\bbonjour|\bmerci|\bdis-moi|\bécoute|\bhey|\bhi|\bthanks)\s+([A-ZÀ-ÖØ-Ý][a-zà-öø-ÿ\-]{2,18})\b"#
        )

        for (idx, seg) in segments.enumerated() {
            let nsRange = NSRange(seg.text.startIndex..<seg.text.endIndex, in: seg.text)
            if seg.speaker.lowercased().hasPrefix("interlocuteur"),
               let m = selfIntroRx?.firstMatch(in: seg.text, options: [], range: nsRange),
               let r1 = Range(m.range(at: 1), in: seg.text) {
                let candidate = String(seg.text[r1])
                if !stopNames.contains(candidate) && !dismissed.contains(candidate.lowercased()) {
                    if !out.contains(where: { $0.suggestedName.caseInsensitiveCompare(candidate) == .orderedSame }) {
                        out.append(KaonaSpeakerClueSuggestion(
                            suggestedName: candidate,
                            targetSpeaker: seg.speaker,
                            clusterId: seg.speakerClusterId,
                            evidenceQuote: String(seg.text.prefix(80))
                        ))
                    }
                }
            }

            if idx + 1 < segments.count,
               segments[idx + 1].speaker != seg.speaker,
               segments[idx + 1].speaker.lowercased().hasPrefix("interlocuteur"),
               let m = directAddrRx?.firstMatch(in: seg.text, options: [], range: nsRange),
               let r1 = Range(m.range(at: 1), in: seg.text) {
                let candidate = String(seg.text[r1])
                if !stopNames.contains(candidate) && !dismissed.contains(candidate.lowercased()) {
                    let nextSeg = segments[idx + 1]
                    if !out.contains(where: { $0.suggestedName.caseInsensitiveCompare(candidate) == .orderedSame }) {
                        out.append(KaonaSpeakerClueSuggestion(
                            suggestedName: candidate,
                            targetSpeaker: nextSeg.speaker,
                            clusterId: nextSeg.speakerClusterId,
                            evidenceQuote: "« \(String(seg.text.prefix(65))) »"
                        ))
                    }
                }
            }
        }
        return out
    }

    static func buildCompactedSummary(record: KaonaConferenceRecord) -> KaonaConferenceCompactedData {
        let segs = record.segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !segs.isEmpty else {
            return KaonaConferenceCompactedData(
                autoTitle: record.title.isEmpty ? "Nouvelle conférence" : record.title,
                contextOverview: "Aucune prise de parole enregistrée dans cette réunion pour le moment.",
                compactedNarrative: "",
                keyPoints: [],
                bySpeaker: [:],
                speakerStats: [],
                compactedTurns: [],
                actionItems: [],
                topics: []
            )
        }

        var activeSpeakers: [String] = []
        var speakerWordMap: [String: Int] = [:]
        var speakerTurnMap: [String: Int] = [:]
        var totalWords = 0

        for s in segs {
            if !activeSpeakers.contains(s.speaker) {
                activeSpeakers.append(s.speaker)
            }
            let wc = s.text.split(whereSeparator: \.isWhitespace).count
            totalWords += wc
            speakerWordMap[s.speaker, default: 0] += wc
            speakerTurnMap[s.speaker, default: 0] += 1
        }

        let stats: [KaonaSpeakerStat] = activeSpeakers.map { spk in
            let w = speakerWordMap[spk] ?? 0
            let pct = totalWords > 0 ? Int(round(Double(w) * 100.0 / Double(totalWords))) : 0
            return KaonaSpeakerStat(speaker: spk, turns: speakerTurnMap[spk] ?? 0, words: w, sharePercent: pct)
        }

        // Extract salient capitalized / domain topics
        let allText = segs.map(\.text).joined(separator: " ")
        let stopWords: Set<String> = [
            "alors", "donc", "mais", "avec", "dans", "pour", "plus", "tout", "cette", "nous", "vous",
            "comme", "faire", "fait", "être", "avoir", "bien", "très", "aussi", "même", "quand",
            "bonjour", "salut", "merci", "ouais", "voilà", "vraiment", "juste", "encore", "après"
        ]
        var freq: [String: Int] = [:]
        let speakerLower = Set(activeSpeakers.map { $0.lowercased() })
        for rawTok in allText.components(separatedBy: CharacterSet.alphanumerics.inverted) where rawTok.count >= 5 {
            let low = rawTok.lowercased()
            if stopWords.contains(low) || speakerLower.contains(low) { continue }
            freq[rawTok.prefix(1).uppercased() + rawTok.dropFirst().lowercased(), default: 0] += 1
        }
        let topics = freq.sorted { $0.value > $1.value }.prefix(6).map(\.key)

        let autoTitle: String
        let rawT = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawT.isEmpty && !rawT.lowercased().hasPrefix("nouvelle conférence") && !rawT.lowercased().hasPrefix("réunion du") {
            autoTitle = rawT
        } else if !topics.isEmpty {
            autoTitle = "Réunion — \(topics.prefix(3).joined(separator: ", "))"
        } else {
            let firstWords = segs[0].text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
            autoTitle = "Réunion — \(firstWords)…"
        }

        let durStr = record.durationSec >= 60
            ? "\(max(1, Int(round(record.durationSec / 60.0)))) min"
            : "\(max(1, Int(record.durationSec))) s"
        let topicsStr = topics.isEmpty ? "Mise au point & suivi" : topics.joined(separator: ", ")
        let contextOverview = "Échange entre \(activeSpeakers.joined(separator: ", ")) (\(durStr), \(totalWords) mots). Sujets abordés : \(topicsStr)."

        // Merge consecutive turns by same speaker into compacted turns
        var mergedTurns: [KaonaCompactedTurn] = []
        for s in segs {
            let cleaned = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let lastIdx = mergedTurns.indices.last,
               mergedTurns[lastIdx].speaker == s.speaker,
               mergedTurns[lastIdx].text.count + cleaned.count < 280 {
                mergedTurns[lastIdx].text += " " + cleaned
            } else {
                mergedTurns.append(KaonaCompactedTurn(
                    timestampSec: s.startSec,
                    clockTime: s.clockTime,
                    speaker: s.speaker,
                    text: cleaned
                ))
            }
        }

        // Key points & Action items detection
        var keyPoints: [String] = []
        var actionItems: [String] = []
        var bySpeaker: [String: [String]] = [:]

        let actionKeywords = [
            "il faut", "on doit", "je vais", "tu vas", "on va", "penser à", "envoyer", "préparer",
            "valider", "planifier", "d'ici", "demain", "semaine prochaine", "deadline", "action",
            "we need to", "i will", "let's", "follow up", "send"
        ]
        let decisionKeywords = [
            "décidé", "validé", "important", "objectif", "priorité", "problème", "solution",
            "budget", "planning", "on part sur", "conclusion", "agreed", "goal"
        ]

        for turn in mergedTurns {
            let low = turn.text.lowercased()
            let snippet = turn.text.count > 165 ? String(turn.text.prefix(162)) + "…" : turn.text
            if bySpeaker[turn.speaker, default: []].count < 4 {
                bySpeaker[turn.speaker, default: []].append("\(turn.badge) \(snippet)")
            }
            if actionKeywords.contains(where: { low.contains($0) }) && actionItems.count < 8 {
                actionItems.append("\(turn.badge) **\(turn.speaker)** : \(snippet)")
            }
            if (decisionKeywords.contains(where: { low.contains($0) }) || turn.text.count >= 65) && keyPoints.count < 8 {
                keyPoints.append("\(turn.badge) **\(turn.speaker)** — \(snippet)")
            }
        }
        if keyPoints.isEmpty {
            keyPoints = mergedTurns.prefix(5).map { "\($0.badge) **\($0.speaker)** — \($0.text)" }
        }

        let narrative = mergedTurns.prefix(6).map { "\($0.speaker) (\($0.badge)) : \($0.text)" }.joined(separator: " ")

        return KaonaConferenceCompactedData(
            autoTitle: autoTitle,
            contextOverview: contextOverview,
            compactedNarrative: narrative,
            keyPoints: keyPoints,
            bySpeaker: bySpeaker,
            speakerStats: stats,
            compactedTurns: mergedTurns,
            actionItems: actionItems,
            topics: topics
        )
    }

    static func formatExport(
        record: KaonaConferenceRecord,
        format: KaonaConferenceExportFormat,
        includeTimestamps: Bool = true
    ) -> (filename: String, content: Data) {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let datePrefix = df.string(from: Date())
        let slug = record.displayTitle
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .prefix(5)
            .joined(separator: "_")
        let safeSlug = slug.isEmpty ? "reunion" : slug
        let baseName = "\(datePrefix)_\(safeSlug)"
        let comp = record.compacted

        switch format {
        case .mdComplete, .mdCompacted:
            var lines: [String] = [
                "# \(record.displayTitle)",
                "",
                "- **Date** : \(record.createdAt)",
                "- **Participants** : \(record.participants.joined(separator: ", "))",
                "- **Mots** : \(record.wordCount)",
                "",
                "## Contexte & Vue d’ensemble",
                comp.contextOverview,
                ""
            ]
            if !record.aiExecutiveDigest.isEmpty {
                lines.append("## 🧠 Synthèse IA Approfondie")
                lines.append(record.aiExecutiveDigest)
                lines.append("")
            }
            if !record.granolaEnrichedNotes.isEmpty {
                lines.append("## 📝 Notes hybrides")
                lines.append(record.granolaEnrichedNotes)
                lines.append("")
            }
            if !record.bookmarks.isEmpty {
                lines.append("## ⭐ Temps forts")
                for bm in record.bookmarks {
                    lines.append("- **[\(bm.mmss)]** \(bm.label)\(bm.excerpt.isEmpty ? "" : " — « \(bm.excerpt) »")")
                }
                lines.append("")
            }
            if !comp.keyPoints.isEmpty {
                lines.append("## Grandes lignes & Points clés")
                comp.keyPoints.forEach { lines.append("- \($0)") }
                lines.append("")
            }
            if !comp.actionItems.isEmpty {
                lines.append("## Décisions & Actions à suivre")
                comp.actionItems.forEach { lines.append("- [ ] \($0)") }
                lines.append("")
            }
            if format == .mdComplete {
                lines.append("## Transcription Intégrale")
                for seg in record.segments {
                    let ts = includeTimestamps ? "\(seg.fullTimestampBadge) " : ""
                    lines.append("**\(ts)\(seg.speaker)** : \(seg.text)")
                    if let tr = seg.translatedText, !tr.isEmpty {
                        lines.append("> 🌐 *\(tr)*")
                    }
                    lines.append("")
                }
            } else {
                lines.append("## Fil Compacté Horodaté")
                for ct in comp.compactedTurns {
                    let ts = includeTimestamps ? "\(ct.badge) " : ""
                    lines.append("- **\(ts)\(ct.speaker)** : \(ct.text)")
                }
            }
            let suffix = format == .mdComplete ? "complet.md" : "compacte.md"
            return ("\(baseName)_\(suffix)", (lines.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data())

        case .txtFull:
            let lines = record.segments.map { seg in
                let ts = includeTimestamps ? "\(seg.fullTimestampBadge) " : ""
                return "\(ts)\(seg.speaker) : \(seg.text)"
            }
            return ("\(baseName)_integral.txt", (lines.joined(separator: "\n\n") + "\n").data(using: .utf8) ?? Data())

        case .txtCompacted:
            var lines: [String] = [
                record.displayTitle.uppercased(),
                String(repeating: "=", count: min(60, record.displayTitle.count)),
                "",
                "[CONTEXTE]",
                comp.contextOverview,
                ""
            ]
            if !comp.keyPoints.isEmpty {
                lines.append("[POINTS CLÉS]")
                comp.keyPoints.forEach { lines.append("- \($0.replacingOccurrences(of: "**", with: ""))") }
                lines.append("")
            }
            if !comp.actionItems.isEmpty {
                lines.append("[ACTIONS À SUIVRE]")
                comp.actionItems.forEach { lines.append("- [ ] \($0.replacingOccurrences(of: "**", with: ""))") }
                lines.append("")
            }
            lines.append("[FIL COMPACTÉ]")
            comp.compactedTurns.forEach { lines.append("- \($0.badge) \($0.speaker) : \($0.text)") }
            return ("\(baseName)_compacte.txt", (lines.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data())

        case .srt:
            func srtTime(_ sec: Double) -> String {
                let totalMs = max(0, Int(sec * 1000.0))
                let h = totalMs / 3_600_000
                let m = (totalMs % 3_600_000) / 60_000
                let s = (totalMs % 60_000) / 1000
                let ms = totalMs % 1000
                return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
            }
            var blocks: [String] = []
            for (idx, seg) in record.segments.enumerated() {
                let end = max(seg.startSec + 1.8, seg.endSec)
                blocks.append("\(idx + 1)\n\(srtTime(seg.startSec)) --> \(srtTime(end))\n[\(seg.speaker)] \(seg.text)")
            }
            return ("\(baseName).srt", (blocks.joined(separator: "\n\n") + "\n").data(using: .utf8) ?? Data())

        case .csv:
            func esc(_ s: String) -> String {
                "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\""
            }
            var rows = ["Index;Timestamp;Heure;Interlocuteur;PitchHz;Texte;Traduction"]
            for (i, seg) in record.segments.enumerated() {
                rows.append([
                    "\(i + 1)",
                    esc(seg.mmssBadge),
                    esc(seg.clockTime),
                    esc(seg.speaker),
                    String(format: "%.1f", seg.pitchHz),
                    esc(seg.text),
                    esc(seg.translatedText ?? "")
                ].joined(separator: ";"))
            }
            var bomData = Data([0xEF, 0xBB, 0xBF])
            bomData.append((rows.joined(separator: "\r\n") + "\r\n").data(using: .utf8) ?? Data())
            return ("\(baseName).csv", bomData)

        case .html:
            let segHtml = record.segments.map { seg in
                "<div class='turn'><span class='ts'>\(seg.fullTimestampBadge)</span> <strong>\(seg.speaker)</strong> : \(seg.text)</div>"
            }.joined(separator: "\n")
            let kpHtml = comp.keyPoints.map { "<li>\($0)</li>" }.joined()
            let html = """
            <!doctype html><html lang="fr"><head><meta charset="utf-8"><title>\(record.displayTitle)</title>
            <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;background:#0c0d10;color:#f3f4f6;max-width:840px;margin:28px auto;padding:24px;line-height:1.55}
            h1,h2{color:#8fe6d6}.card{background:#171920;border:1px solid rgba(255,255,255,.1);border-radius:16px;padding:18px;margin-bottom:18px}
            .turn{padding:8px 0;border-bottom:1px solid rgba(255,255,255,.06)}.ts{color:#9ca3af;font-family:monospace;font-size:12px}</style></head>
            <body><h1>\(record.displayTitle)</h1>
            <div class="card"><h2>Contexte</h2><p>\(comp.contextOverview)</p><h2>Points clés</h2><ul>\(kpHtml)</ul></div>
            <div class="card"><h2>Transcription</h2>\(segHtml)</div></body></html>
            """
            return ("\(baseName).html", html.data(using: .utf8) ?? Data())

        case .json:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = (try? enc.encode(record)) ?? Data()
            return ("\(baseName).json", data)
        }
    }
}

// MARK: - Lock-Protected Audio Tap & Multi-Voice Round Table Synth Helpers

private final class ConferenceTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var _active: Bool = false
    private var _request: SFSpeechAudioBufferRecognitionRequest?

    func configure(active: Bool, request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        _active = active
        _request = request
        lock.unlock()
    }

    func updateRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        _request = request
        lock.unlock()
    }

    func snapshot() -> (active: Bool, request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        defer { lock.unlock() }
        return (_active, _request)
    }
}

private final class ConferenceRoundTableDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onUtteranceDone: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onUtteranceDone?() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onUtteranceDone?() }
    }
}

// MARK: - KaonaConferenceManager (Live Recording, Diarization, AI Enrichment & Export)

@MainActor
public final class KaonaConferenceManager: ObservableObject {
    public static let shared = KaonaConferenceManager()

    @Published public var conferences: [KaonaConferenceRecord] = []
    @Published public var selectedConferenceId: String? = nil
    @Published public var voiceprints: [KaonaVoiceprintProfile] = []

    // Live Recording Studio State
    @Published public var isRecording: Bool = false
    @Published public var isPaused: Bool = false
    @Published public var elapsedSec: Double = 0.0
    @Published public var liveSpeakerMode: String = "__auto__" // "__auto__" or explicit participant name
    @Published public var liveDetectedSpeaker: String = KaonaConferenceDefaults.selfName
    @Published public var livePartialText: String = ""
    @Published public var liveRmsLevel: Double = 0.0
    @Published public var activeSessionRecord: KaonaConferenceRecord? = nil

    // Processing / Playback Flags
    @Published public var isBusyAI: Bool = false
    @Published public var statusBanner: String = ""
    @Published public var playingSegmentId: String? = nil
    @Published public var isPlayingRoundTable: Bool = false

    private let tapBridge = ConferenceTapBridge()
    private var audioEngine: AVAudioEngine?
    private var speechRecognizer: SFSpeechRecognizer?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speechTask: SFSpeechRecognitionTask?
    private var liveSpeechGeneration: Int = 0
    private var turnLockedPrefix: String = ""
    private var turnPeakRaw: String = ""
    private var tickTimer: Timer?

    private var fullSessionSamples16k: [Int16] = []
    private var currentTurnSamples16k: [Int16] = []
    private var currentTurnStartSec: Double = 0.0
    private var lastVoiceActivityTime: TimeInterval = 0.0
    private var clusterPitchCentroids: [Int: Double] = [:]
    private var clusterSpeakerNames: [Int: String] = [:]
    private var isFlushingTurn: Bool = false

    private var sliceAudioPlayer: AVAudioPlayer?
    private var sliceStopTimer: Timer?
    private let roundTableSynth = AVSpeechSynthesizer()
    private let roundTableDelegate = ConferenceRoundTableDelegate()
    private var roundTableQueue: [(speaker: String, text: String, index: Int)] = []

    private var conferencesDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Conferences", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var dbFileURL: URL { conferencesDir.appendingPathComponent("conferences_v1.json") }
    private var voiceprintsFileURL: URL { conferencesDir.appendingPathComponent("voiceprints_v1.json") }

    public func wavFileURL(for confId: String) -> URL {
        conferencesDir.appendingPathComponent("\(confId).wav")
    }

    private init() {
        loadFromDisk()
        roundTableSynth.delegate = roundTableDelegate
        roundTableDelegate.onUtteranceDone = { [weak self] in
            self?.speakNextRoundTableTurn()
        }
    }

    public var currentConference: KaonaConferenceRecord? {
        if isRecording, let active = activeSessionRecord {
            return active
        }
        if let sel = selectedConferenceId, let found = conferences.first(where: { $0.id == sel }) {
            return found
        }
        return conferences.first
    }

    private func loadFromDisk() {
        if let data = try? Data(contentsOf: dbFileURL),
           let decoded = try? JSONDecoder().decode([KaonaConferenceRecord].self, from: data) {
            self.conferences = decoded
            self.selectedConferenceId = decoded.first?.id
        }
        if let vpData = try? Data(contentsOf: voiceprintsFileURL),
           let vpDecoded = try? JSONDecoder().decode([KaonaVoiceprintProfile].self, from: vpData) {
            self.voiceprints = vpDecoded
        }
    }

    private func saveToDisk() {
        if let data = try? JSONEncoder().encode(conferences) {
            try? data.write(to: dbFileURL, options: .atomic)
        }
        if let vpData = try? JSONEncoder().encode(voiceprints) {
            try? vpData.write(to: voiceprintsFileURL, options: .atomic)
        }
        syncLocalConferencesIntoMemory()
    }

    private func syncLocalConferencesIntoMemory() {
        let iso = ISO8601DateFormatter()
        var batch: [KaonaMemoryEntry] = []
        for conf in conferences.prefix(60) {
            var parts: [String] = []
            if !conf.granolaEnrichedNotes.isEmpty { parts.append(conf.granolaEnrichedNotes) }
            if !conf.aiExecutiveDigest.isEmpty { parts.append(conf.aiExecutiveDigest) }
            if !conf.compacted.compactedNarrative.isEmpty { parts.append(conf.compacted.compactedNarrative) }
            if !conf.humanNotes.isEmpty { parts.append("Notes: \(conf.humanNotes)") }
            let segPreview = conf.segments.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
            if !segPreview.isEmpty { parts.append(String(segPreview.prefix(2400))) }
            let combined = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !combined.isEmpty else { continue }
            let parsedDate = iso.date(from: conf.createdAt) ?? Date()
            let tsMs = Int64(parsedDate.timeIntervalSince1970 * 1000.0)
            batch.append(
                KaonaMemoryEntry(
                    id: "conf_\(conf.id)",
                    kind: "conference",
                    title: conf.displayTitle,
                    content: combined,
                    device: "iPhone",
                    appName: "Réunion",
                    windowTitle: conf.displayTitle,
                    createdAtISO: conf.createdAt,
                    timestampMs: tsMs
                )
            )
        }
        if !batch.isEmpty {
            KaonaMemoryEngine.shared.upsertBatch(batch, deletedIds: [])
        }
    }

    private func mutateConference(id: String, _ block: (inout KaonaConferenceRecord) -> Void) {
        if isRecording, var active = activeSessionRecord, active.id == id {
            block(&active)
            active.compacted = KaonaConferenceDSP.buildCompactedSummary(record: active)
            activeSessionRecord = active
        }
        if let idx = conferences.firstIndex(where: { $0.id == id }) {
            block(&conferences[idx])
            conferences[idx].compacted = KaonaConferenceDSP.buildCompactedSummary(record: conferences[idx])
            let updated = conferences[idx]
            saveToDisk()
            enqueueConferenceCloudSync(updated, deleted: false)
        }
    }

    // MARK: - Bidirectional Kaona ID Conference & Voiceprint Sync (iPhone ↔ PC / Mac)

    nonisolated public static func decodeCloudConferencePayload(
        _ d: [String: Any],
        fallbackId: String,
        fallbackCreatedIso: String,
        fallbackDurationSec: Double
    ) -> KaonaConferenceRecord? {
        let title = ((d["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let humanNotes = ((d["human_notes"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hybridNotes = ((d["granola_summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let compactedSummary = ((d["compacted_summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fullTranscript = ((d["full_transcript"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var participants: [String] = []
        if let pStr = d["participants_json"] as? String,
           let pData = pStr.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: pData) as? [Any] {
            participants = arr.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } else if let arr = d["participants_json"] as? [String] {
            participants = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        var segments: [KaonaConferenceSegment] = []
        if let sStr = d["segments_json"] as? String,
           let sData = sStr.data(using: .utf8) {
            if let decodedNative = try? JSONDecoder().decode([KaonaConferenceSegment].self, from: sData),
               !decodedNative.isEmpty {
                segments = decodedNative
            } else if let rawArr = try? JSONSerialization.jsonObject(with: sData) as? [[String: Any]] {
                for (idx, obj) in rawArr.enumerated() {
                    let txt = ((obj["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !txt.isEmpty else { continue }
                    let spk = ((obj["speaker"] as? String) ?? (participants.first ?? "Interlocuteur 1")).trimmingCharacters(in: .whitespacesAndNewlines)
                    let startSec = (obj["start_sec"] as? Double)
                        ?? (obj["startSec"] as? Double)
                        ?? Double((obj["start_sec"] as? Int) ?? (idx * 4))
                    let endSec = (obj["end_sec"] as? Double)
                        ?? (obj["endSec"] as? Double)
                        ?? max(startSec + 1.5, startSec + Double(txt.split(whereSeparator: \.isWhitespace).count) * 0.42)
                    let clk = (obj["clock_time"] as? String) ?? (obj["clockTime"] as? String) ?? ""
                    let pitch = (obj["pitch_hz"] as? Double) ?? (obj["pitchHz"] as? Double) ?? 0.0
                    let cid = (obj["speaker_cluster_id"] as? Int) ?? (obj["speakerClusterId"] as? Int) ?? 0
                    let confirmed = (obj["speaker_confirmed"] as? Bool) ?? (obj["speakerConfirmed"] as? Bool) ?? false
                    let trText = (obj["translated_text"] as? String) ?? (obj["translatedText"] as? String)
                    let trLang = (obj["translated_lang"] as? String) ?? (obj["translatedLang"] as? String)
                    let detLang = (obj["detected_lang"] as? String) ?? (obj["detectedLang"] as? String) ?? "fr"
                    let segId = (obj["id"] as? String) ?? "\(fallbackId)_seg_\(idx)"
                    segments.append(
                        KaonaConferenceSegment(
                            id: segId,
                            startSec: startSec,
                            endSec: endSec,
                            clockTime: clk,
                            speaker: spk.isEmpty ? "Interlocuteur 1" : spk,
                            speakerClusterId: cid,
                            speakerConfirmed: confirmed,
                            text: txt,
                            translatedText: trText,
                            translatedLang: trLang,
                            pitchHz: pitch,
                            detectedLang: detLang
                        )
                    )
                    if !spk.isEmpty && !participants.contains(spk) {
                        participants.append(spk)
                    }
                }
            }
        }

        if segments.isEmpty && !fullTranscript.isEmpty {
            let speakerPrefixRx = try? NSRegularExpression(pattern: #"^(?:\[[^\]]+\]\s*)?([A-Za-zÀ-ÖØ-öø-ÿ0-9 _\-]{2,24})\s*:\s*(.+)$"#)
            var tSec = 0.0
            let lines = fullTranscript.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for (idx, line) in lines.enumerated() {
                var spk = participants.first ?? (idx % 2 == 0 ? KaonaConferenceDefaults.selfName : "Interlocuteur 2")
                var body = line
                let ns = NSRange(line.startIndex..<line.endIndex, in: line)
                if let m = speakerPrefixRx?.firstMatch(in: line, options: [], range: ns),
                   let r1 = Range(m.range(at: 1), in: line),
                   let r2 = Range(m.range(at: 2), in: line) {
                    spk = String(line[r1]).trimmingCharacters(in: .whitespaces)
                    body = String(line[r2]).trimmingCharacters(in: .whitespaces)
                }
                if !participants.contains(spk) { participants.append(spk) }
                let estDur = max(2.2, Double(body.split(whereSeparator: \.isWhitespace).count) * 0.42)
                segments.append(
                    KaonaConferenceSegment(
                        id: "\(fallbackId)_line_\(idx)",
                        startSec: tSec,
                        endSec: tSec + estDur,
                        clockTime: "",
                        speaker: spk,
                        speakerClusterId: participants.firstIndex(of: spk) ?? 0,
                        speakerConfirmed: true,
                        text: body
                    )
                )
                tSec += estDur
            }
        }

        guard !segments.isEmpty || !hybridNotes.isEmpty || !compactedSummary.isEmpty || !humanNotes.isEmpty else {
            return nil
        }

        if participants.isEmpty {
            participants = KaonaConferenceDefaults.participants
        }

        var record = KaonaConferenceRecord(
            id: fallbackId,
            title: title,
            createdAt: fallbackCreatedIso,
            durationSec: max(fallbackDurationSec, segments.last?.endSec ?? 0.0),
            participants: participants,
            segments: segments,
            bookmarks: [],
            humanNotes: humanNotes,
            granolaEnrichedNotes: hybridNotes,
            aiExecutiveDigest: compactedSummary
        )
        if let compJsonStr = d["compacted_data_json"] as? String,
           let compData = compJsonStr.data(using: .utf8),
           let decodedComp = try? JSONDecoder().decode(KaonaConferenceCompactedData.self, from: compData),
           !decodedComp.contextOverview.isEmpty {
            record.compacted = decodedComp
        } else {
            record.compacted = KaonaConferenceDSP.buildCompactedSummary(record: record)
        }
        return record
    }

    public func ingestSyncedConferencesFromCloud(
        _ pulled: [KaonaConferenceRecord],
        deletedIdsOrKeyIds: Set<String>,
        voiceprintsBatch: [(name: String, pitchHz: Double, samples: Int)] = []
    ) {
        var changed = false
        if !deletedIdsOrKeyIds.isEmpty {
            let beforeCount = conferences.count
            conferences.removeAll { rec in
                deletedIdsOrKeyIds.contains(rec.id) || deletedIdsOrKeyIds.contains(KaonaIdClient.keyId(rec.id))
            }
            if conferences.count != beforeCount {
                changed = true
                if let sel = selectedConferenceId, !conferences.contains(where: { $0.id == sel }) {
                    selectedConferenceId = conferences.first?.id
                }
            }
        }

        for incoming in pulled {
            if isRecording, activeSessionRecord?.id == incoming.id {
                continue
            }
            if let idx = conferences.firstIndex(where: { $0.id == incoming.id }) {
                var merged = incoming
                // Preserve local bookmarks & Q&A history recorded on iPhone
                merged.bookmarks = conferences[idx].bookmarks
                merged.qaHistory = conferences[idx].qaHistory
                if merged.aiExecutiveDigest.isEmpty && !conferences[idx].aiExecutiveDigest.isEmpty {
                    merged.aiExecutiveDigest = conferences[idx].aiExecutiveDigest
                }
                if conferences[idx] != merged {
                    conferences[idx] = merged
                    changed = true
                }
            } else {
                conferences.append(incoming)
                changed = true
            }
        }

        for vp in voiceprintsBatch {
            let nowIso = ISO8601DateFormatter().string(from: Date())
            if let idx = voiceprints.firstIndex(where: { $0.speakerName.caseInsensitiveCompare(vp.name) == .orderedSame }) {
                if abs(voiceprints[idx].medianPitchHz - vp.pitchHz) > 0.5 {
                    voiceprints[idx] = KaonaVoiceprintProfile(
                        speakerName: vp.name,
                        medianPitchHz: vp.pitchHz,
                        sampleCount: max(voiceprints[idx].sampleCount, vp.samples),
                        updatedAt: nowIso
                    )
                    changed = true
                }
            } else {
                voiceprints.append(
                    KaonaVoiceprintProfile(
                        speakerName: vp.name,
                        medianPitchHz: vp.pitchHz,
                        sampleCount: vp.samples,
                        updatedAt: nowIso
                    )
                )
                changed = true
            }
        }

        if changed {
            conferences.sort { $0.createdAt > $1.createdAt }
            if selectedConferenceId == nil {
                selectedConferenceId = conferences.first?.id
            }
            saveToDisk()
        }
    }

    private func enqueueConferenceCloudSync(_ record: KaonaConferenceRecord, deleted: Bool) {
        if deleted {
            KaonaIdClient.shared.enqueueMutation(kind: "conference", naturalKey: record.id, dataDict: nil, deleted: true)
            if KaonaIdClient.shared.isAuthenticated {
                Task { await FlowAudioDaemon.shared.syncWithKaonaId() }
            }
            return
        }

        let nowIso = ISO8601DateFormatter().string(from: Date())
        let parsedCreated = ISO8601DateFormatter().date(from: record.createdAt) ?? Date()
        let tsMs = Int64(parsedCreated.timeIntervalSince1970 * 1000.0)
        let participantsJson = (try? JSONSerialization.data(withJSONObject: record.participants))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"

        // Cap serialized segments & transcript cleanly under kaona-api's 256 KB item ceiling
        var maxSegs = min(record.segments.count, 450)
        var segmentsJson = "[]"
        while maxSegs > 0 {
            let slice = Array(record.segments.prefix(maxSegs)).map { seg -> [String: Any] in
                var obj: [String: Any] = [
                    "id": seg.id,
                    "start_sec": seg.startSec,
                    "end_sec": seg.endSec,
                    "clock_time": seg.clockTime,
                    "speaker": seg.speaker,
                    "speaker_cluster_id": seg.speakerClusterId,
                    "speaker_confirmed": seg.speakerConfirmed,
                    "text": seg.text,
                    "pitch_hz": seg.pitchHz,
                    "detected_lang": seg.detectedLang
                ]
                if let tr = seg.translatedText, !tr.isEmpty {
                    obj["translated_text"] = tr
                }
                if let trL = seg.translatedLang, !trL.isEmpty {
                    obj["translated_lang"] = trL
                }
                return obj
            }
            if let data = try? JSONSerialization.data(withJSONObject: slice),
               data.count <= 130_000,
               let str = String(data: data, encoding: .utf8) {
                segmentsJson = str
                break
            }
            maxSegs /= 2
        }

        let rawFullTranscript = record.segments.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        let boundedTranscript = String(rawFullTranscript.prefix(65_000))
        let compactedJson = (try? JSONEncoder().encode(record.compacted))
            .flatMap { $0.count <= 24_000 ? String(data: $0, encoding: .utf8) : nil } ?? "{}"
        let summaryText = !record.aiExecutiveDigest.isEmpty
            ? String(record.aiExecutiveDigest.prefix(12_000))
            : String(record.compacted.compactedNarrative.prefix(12_000))

        let payload: [String: Any] = [
            "id": record.id,
            "title": record.displayTitle,
            "participants_json": participantsJson,
            "segments_json": segmentsJson,
            "full_transcript": boundedTranscript,
            "compacted_summary": summaryText,
            "compacted_data_json": compactedJson,
            "human_notes": String(record.humanNotes.prefix(10_000)),
            "granola_summary": String(record.granolaEnrichedNotes.prefix(12_000)),
            "duration_sec": record.durationSec,
            "word_count": record.wordCount,
            "status": "completed",
            "created_at": record.createdAt,
            "updated_at": nowIso,
            "timestamp_ms": tsMs
        ]
        KaonaIdClient.shared.enqueueMutation(kind: "conference", naturalKey: record.id, dataDict: payload, deleted: false)
        if KaonaIdClient.shared.isAuthenticated {
            Task { await FlowAudioDaemon.shared.syncWithKaonaId() }
        }
    }

    // MARK: - Live Multi-Speaker Recording & Diarization

    public func startConference(customTitle: String = "", initialParticipants: [String] = KaonaConferenceDefaults.participants) {
        guard !isRecording else { return }
        stopRoundTableAudio()
        stopSlicePlayback()
        FlowAudioDaemon.shared.stopSpeaking()
        FlowAudioDaemon.shared.cutMicrophoneStandby()

        let df = DateFormatter()
        df.dateFormat = "dd/MM HH:mm"
        let defaultTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Réunion du \(df.string(from: Date()))"
            : customTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanParts = initialParticipants.isEmpty ? KaonaConferenceDefaults.participants : initialParticipants
        var rec = KaonaConferenceRecord(
            title: defaultTitle,
            participants: cleanParts
        )
        rec.compacted = KaonaConferenceDSP.buildCompactedSummary(record: rec)

        activeSessionRecord = rec
        selectedConferenceId = rec.id
        fullSessionSamples16k.removeAll(keepingCapacity: false)
        currentTurnSamples16k.removeAll(keepingCapacity: false)
        clusterPitchCentroids = [:]
        clusterSpeakerNames = [0: cleanParts.first ?? KaonaConferenceDefaults.selfName]
        elapsedSec = 0
        currentTurnStartSec = 0
        livePartialText = ""
        liveSpeakerMode = "__auto__"
        liveDetectedSpeaker = cleanParts.first ?? KaonaConferenceDefaults.selfName
        isPaused = false
        lastVoiceActivityTime = CACurrentMediaTime()

        AVAudioApplication.requestRecordPermission { [weak self] granted in
            SFSpeechRecognizer.requestAuthorization { _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    guard granted else {
                        self.statusBanner = "Autorise le Microphone dans Réglages iOS → Kaona Flow"
                        return
                    }
                    self.launchLiveAudioPipeline()
                }
            }
        }
    }

    private func launchLiveAudioPipeline() {
        do {
            try KaonaSharedConfig.configureHiFiPlayAndRecordSession(mode: .measurement)

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let bridge = self.tapBridge

            startNewLiveSpeechTask()
            bridge.configure(active: true, request: speechRequest)

            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                let snap = bridge.snapshot()
                guard snap.active, let ch = buffer.floatChannelData?[0] else { return }
                let n = Int(buffer.frameLength)
                guard n > 0 else { return }

                snap.request?.append(buffer)

                var sumSq: Float = 0
                for i in 0..<n { sumSq += ch[i] * ch[i] }
                let rms = sqrt(sumSq / Float(n))

                let hwRate = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : 48000.0
                let step = max(1.0, hwRate / 16000.0)
                var chunk16k: [Int16] = []
                chunk16k.reserveCapacity(Int(Double(n) / step) + 2)
                var idx = 0.0
                while Int(idx) < n {
                    let s = max(-1.0, min(1.0, ch[Int(idx)]))
                    chunk16k.append(Int16(s * 32767.0))
                    idx += step
                }

                Task { @MainActor [weak self] in
                    self?.ingestLiveAudioChunk(chunk16k: chunk16k, rms: Double(rms))
                }
            }

            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            self.isRecording = true

            tickTimer?.invalidate()
            tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.onRecordingTick()
                }
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            statusBanner = "Erreur audio réunion : \(error.localizedDescription)"
        }
    }

    private func startNewLiveSpeechTask(keepLockedPrefix: Bool = false) {
        speechRequest?.endAudio()
        speechTask?.cancel()

        if !keepLockedPrefix {
            turnLockedPrefix = ""
        }
        turnPeakRaw = ""
        liveSpeechGeneration &+= 1
        let gen = liveSpeechGeneration

        let localeId = FlowAudioDaemon.shared.uiLanguage.primarySpeechLocale
        let rec = SFSpeechRecognizer(locale: Locale(identifier: localeId)) ?? SFSpeechRecognizer()
        self.speechRecognizer = rec

        let req = SFSpeechAudioBufferRecognitionRequest()
        // Strict no-network mode: Apple's recognition stays on the iPhone, or doesn't run.
        guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: rec) else {
            self.speechRequest = nil
            tapBridge.updateRequest(nil)
            statusBanner = KaonaL10n.tr("strict.no_dictation", FlowAudioDaemon.shared.uiLanguage)
            return
        }
        req.shouldReportPartialResults = true
        if #available(iOS 16.0, *) {
            req.addsPunctuation = true
        }
        self.speechRequest = req
        tapBridge.updateRequest(req)

        speechTask = rec?.recognitionTask(with: req) { [weak self] result, error in
            let segText = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.liveSpeechGeneration == gen,
                      self.isRecording,
                      !self.isPaused else { return }
                if !segText.isEmpty {
                    let prevPeak = self.turnPeakRaw
                    let prevWords = prevPeak.split(whereSeparator: \.isWhitespace)
                    let newWords = segText.split(whereSeparator: \.isWhitespace)
                    if prevWords.count >= 2 && newWords.count < prevWords.count && newWords.count <= 2 {
                        if !prevPeak.lowercased().hasPrefix(segText.lowercased()) {
                            self.turnLockedPrefix = self.turnLockedPrefix.isEmpty
                                ? prevPeak
                                : "\(self.turnLockedPrefix) \(prevPeak)"
                            self.turnPeakRaw = segText
                        }
                    } else {
                        self.turnPeakRaw = segText
                    }
                    let activeSeg = self.turnPeakRaw.isEmpty ? segText : self.turnPeakRaw
                    self.livePartialText = self.turnLockedPrefix.isEmpty
                        ? activeSeg
                        : "\(self.turnLockedPrefix) \(activeSeg)"
                }
                if (isFinal || hasError) && self.isRecording && !self.isPaused && !self.isFlushingTurn {
                    if !self.turnPeakRaw.isEmpty {
                        self.turnLockedPrefix = self.turnLockedPrefix.isEmpty
                            ? self.turnPeakRaw
                            : "\(self.turnLockedPrefix) \(self.turnPeakRaw)"
                        self.turnPeakRaw = ""
                    }
                    self.startNewLiveSpeechTask(keepLockedPrefix: true)
                }
            }
        }
    }

    private func ingestLiveAudioChunk(chunk16k: [Int16], rms: Double) {
        guard isRecording, !isPaused else { return }
        liveRmsLevel = min(1.0, rms * 14.0)
        fullSessionSamples16k.append(contentsOf: chunk16k)
        currentTurnSamples16k.append(contentsOf: chunk16k)
        elapsedSec = Double(fullSessionSamples16k.count) / 16000.0

        let now = CACurrentMediaTime()
        if rms >= 0.011 {
            lastVoiceActivityTime = now
        }
    }

    private func onRecordingTick() {
        guard isRecording, !isPaused, !isFlushingTurn else { return }
        let silenceSec = CACurrentMediaTime() - lastVoiceActivityTime
        let turnDuration = Double(currentTurnSamples16k.count) / 16000.0
        let hasWords = !livePartialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if (hasWords && silenceSec >= 1.35 && turnDuration >= 1.6) || turnDuration >= 18.0 {
            Task { await flushCurrentTurnSegment() }
        }
    }

    public func selectLiveSpeaker(_ modeOrName: String) {
        let prev = liveSpeakerMode
        liveSpeakerMode = modeOrName
        if modeOrName != "__auto__" {
            liveDetectedSpeaker = modeOrName
        }
        if isRecording && prev != modeOrName && !currentTurnSamples16k.isEmpty {
            Task { await flushCurrentTurnSegment(overrideSpeaker: prev == "__auto__" ? nil : prev) }
        }
    }

    public func addParticipant(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if var active = activeSessionRecord {
            if !active.participants.contains(name) {
                active.participants.append(name)
                activeSessionRecord = active
            }
        } else if let cur = currentConference {
            mutateConference(id: cur.id) { rec in
                if !rec.participants.contains(name) {
                    rec.participants.append(name)
                }
            }
        }
    }

    public func pauseOrResumeConference() {
        guard isRecording else { return }
        if !isPaused {
            Task {
                await flushCurrentTurnSegment()
                self.isPaused = true
                self.tapBridge.configure(active: false, request: nil)
            }
        } else {
            isPaused = false
            currentTurnStartSec = elapsedSec
            lastVoiceActivityTime = CACurrentMediaTime()
            startNewLiveSpeechTask()
            tapBridge.configure(active: true, request: speechRequest)
        }
    }

    public func addBookmark(label: String = "Temps fort") {
        guard isRecording, var active = activeSessionRecord else { return }
        let clkFmt = DateFormatter()
        clkFmt.dateFormat = "HH:mm:ss"
        let excerpt = livePartialText.isEmpty ? (active.segments.last?.text ?? "") : livePartialText
        let bm = KaonaConferenceBookmark(
            timestampSec: elapsedSec,
            clockTime: clkFmt.string(from: Date()),
            label: label,
            excerpt: String(excerpt.prefix(90))
        )
        active.bookmarks.append(bm)
        activeSessionRecord = active
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func flushCurrentTurnSegment(overrideSpeaker: String? = nil) async {
        guard !isFlushingTurn else { return }
        let turnSamples = currentTurnSamples16k
        let startSec = currentTurnStartSec
        let endSec = elapsedSec
        let hint = livePartialText.trimmingCharacters(in: .whitespacesAndNewlines)

        currentTurnSamples16k.removeAll(keepingCapacity: true)
        currentTurnStartSec = elapsedSec
        livePartialText = ""
        if isRecording && !isPaused {
            startNewLiveSpeechTask()
        }

        let trimmed = KaonaSharedConfig.trimLeadingAndTrailingSilence(turnSamples, sampleRate: 16000)
        guard trimmed.count >= 4000 || !hint.isEmpty else { return }

        isFlushingTurn = true
        defer { isFlushingTurn = false }

        let pitchHz = KaonaConferenceDSP.analyzeVoicePitchHz(samples16k: trimmed)
        let (resolvedSpeaker, clusterId) = resolveSpeakerForTurn(pitchHz: pitchHz, explicitOverride: overrideSpeaker)
        liveDetectedSpeaker = resolvedSpeaker

        var textOut = hint
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty && trimmed.count >= 4800 {
            let wav = KaonaConferenceDSP.makeWavData16k(samples: trimmed)
            if let groqText = await transcribeWavViaGroqWhisper(apiKey: groqKey, wavData: wav), !groqText.isEmpty {
                textOut = groqText
            }
        }
        textOut = KaonaSharedConfig.applyLocalKaonaRules(rawText: textOut)
        guard !textOut.isEmpty else { return }

        let clkFmt = DateFormatter()
        clkFmt.dateFormat = "HH:mm:ss"
        let seg = KaonaConferenceSegment(
            startSec: startSec,
            endSec: max(startSec + 0.8, endSec),
            clockTime: clkFmt.string(from: Date()),
            speaker: resolvedSpeaker,
            speakerClusterId: clusterId,
            speakerConfirmed: liveSpeakerMode != "__auto__",
            text: textOut,
            pitchHz: pitchHz,
            detectedLang: FlowAudioDaemon.shared.uiLanguage.rawValue
        )

        guard var active = activeSessionRecord else { return }
        active.segments.append(seg)
        active.durationSec = max(active.durationSec, endSec)
        if !active.participants.contains(resolvedSpeaker) {
            active.participants.append(resolvedSpeaker)
        }
        active.speakerSuggestions = KaonaConferenceDSP.detectSpeakerNameClues(
            segments: active.segments,
            dismissed: Set(active.dismissedSuggestionNames.map { $0.lowercased() })
        )
        active.compacted = KaonaConferenceDSP.buildCompactedSummary(record: active)
        activeSessionRecord = active
    }

    private func resolveSpeakerForTurn(pitchHz: Double, explicitOverride: String?) -> (String, Int) {
        if let exp = explicitOverride, !exp.isEmpty {
            return (exp, 0)
        }
        if liveSpeakerMode != "__auto__" {
            return (liveSpeakerMode, 0)
        }
        let participants = activeSessionRecord?.participants ?? KaonaConferenceDefaults.participants
        guard pitchHz >= 75.0 else {
            return (liveDetectedSpeaker, 0)
        }

        // 1. Match saved inter-conference voiceprints first (±13 Hz tolerance)
        if let matchedVP = voiceprints.min(by: { abs($0.medianPitchHz - pitchHz) < abs($1.medianPitchHz - pitchHz) }),
           abs(matchedVP.medianPitchHz - pitchHz) <= 13.5 {
            return (matchedVP.speakerName, abs(matchedVP.speakerName.hashValue % 100) + 10)
        }

        // 2. Match existing session acoustic clusters (±20 Hz = ~2.6 semitones)
        var bestCluster: Int? = nil
        var bestDiff = Double.greatestFiniteMagnitude
        for (cid, centroid) in clusterPitchCentroids {
            let diff = abs(centroid - pitchHz)
            if diff < bestDiff {
                bestDiff = diff
                bestCluster = cid
            }
        }

        if let cid = bestCluster, bestDiff <= 21.0 {
            let old = clusterPitchCentroids[cid] ?? pitchHz
            clusterPitchCentroids[cid] = old * 0.72 + pitchHz * 0.28
            let name = clusterSpeakerNames[cid] ?? participants[min(cid, participants.count - 1)]
            return (name, cid)
        }

        // New acoustic speaker cluster!
        let newCid = clusterPitchCentroids.count
        clusterPitchCentroids[newCid] = pitchHz
        let assignedName: String
        if newCid < participants.count {
            assignedName = participants[newCid]
        } else {
            assignedName = "Interlocuteur \(newCid + 1)"
        }
        clusterSpeakerNames[newCid] = assignedName
        return (assignedName, newCid)
    }

    public func stopAndFinalizeConference() async {
        guard isRecording else { return }
        tickTimer?.invalidate()
        tickTimer = nil
        tapBridge.configure(active: false, request: nil)

        await flushCurrentTurnSegment()

        speechRequest?.endAudio()
        speechRequest = nil
        speechTask?.cancel()
        speechTask = nil
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        isRecording = false
        isPaused = false

        if var finalized = activeSessionRecord {
            finalized.durationSec = max(finalized.durationSec, Double(fullSessionSamples16k.count) / 16000.0)
            finalized.compacted = KaonaConferenceDSP.buildCompactedSummary(record: finalized)

            if !fullSessionSamples16k.isEmpty {
                let wav = KaonaConferenceDSP.makeWavData16k(samples: fullSessionSamples16k)
                try? wav.write(to: wavFileURL(for: finalized.id), options: .atomic)
            }
            fullSessionSamples16k.removeAll(keepingCapacity: false)

            conferences.insert(finalized, at: 0)
            selectedConferenceId = finalized.id
            activeSessionRecord = nil
            saveToDisk()
            enqueueConferenceCloudSync(finalized, deleted: false)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }

        _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()
    }

    public func deleteConference(id: String) {
        let removed = conferences.first(where: { $0.id == id }) ?? KaonaConferenceRecord(id: id)
        conferences.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: wavFileURL(for: id))
        if selectedConferenceId == id {
            selectedConferenceId = conferences.first?.id
        }
        saveToDisk()
        enqueueConferenceCloudSync(removed, deleted: true)
    }

    // MARK: - Speaker Confirmation, Voiceprint Memory & Audio Slice Playback

    public func confirmSpeakerSuggestion(_ suggestion: KaonaSpeakerClueSuggestion, in confId: String) {
        var pitches: [Double] = []
        mutateConference(id: confId) { rec in
            for i in rec.segments.indices {
                if rec.segments[i].speaker == suggestion.targetSpeaker || rec.segments[i].speakerClusterId == suggestion.clusterId {
                    rec.segments[i].speaker = suggestion.suggestedName
                    rec.segments[i].speakerConfirmed = true
                    if rec.segments[i].pitchHz >= 75 {
                        pitches.append(rec.segments[i].pitchHz)
                    }
                }
            }
            if let pIdx = rec.participants.firstIndex(of: suggestion.targetSpeaker) {
                rec.participants[pIdx] = suggestion.suggestedName
            } else if !rec.participants.contains(suggestion.suggestedName) {
                rec.participants.append(suggestion.suggestedName)
            }
            rec.speakerSuggestions.removeAll { $0.id == suggestion.id }
        }

        if !pitches.isEmpty {
            pitches.sort()
            let med = pitches[pitches.count / 2]
            saveOrUpdateVoiceprint(name: suggestion.suggestedName, pitchHz: med)
        }
    }

    public func dismissSpeakerSuggestion(_ suggestion: KaonaSpeakerClueSuggestion, in confId: String) {
        mutateConference(id: confId) { rec in
            rec.dismissedSuggestionNames.append(suggestion.suggestedName)
            rec.speakerSuggestions.removeAll { $0.id == suggestion.id }
        }
    }

    public func renameSpeaker(in confId: String, segmentId: String, newName: String, applyToCluster: Bool) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var pitches: [Double] = []

        mutateConference(id: confId) { rec in
            guard let targetIdx = rec.segments.firstIndex(where: { $0.id == segmentId }) else { return }
            let oldSpeaker = rec.segments[targetIdx].speaker
            let cid = rec.segments[targetIdx].speakerClusterId

            if applyToCluster {
                for i in rec.segments.indices where rec.segments[i].speaker == oldSpeaker || rec.segments[i].speakerClusterId == cid {
                    rec.segments[i].speaker = trimmed
                    rec.segments[i].speakerConfirmed = true
                    if rec.segments[i].pitchHz >= 75 { pitches.append(rec.segments[i].pitchHz) }
                }
                if let pIdx = rec.participants.firstIndex(of: oldSpeaker) {
                    rec.participants[pIdx] = trimmed
                } else if !rec.participants.contains(trimmed) {
                    rec.participants.append(trimmed)
                }
            } else {
                rec.segments[targetIdx].speaker = trimmed
                rec.segments[targetIdx].speakerConfirmed = true
                if rec.segments[targetIdx].pitchHz >= 75 { pitches.append(rec.segments[targetIdx].pitchHz) }
                if !rec.participants.contains(trimmed) {
                    rec.participants.append(trimmed)
                }
            }
        }

        if !pitches.isEmpty {
            pitches.sort()
            saveOrUpdateVoiceprint(name: trimmed, pitchHz: pitches[pitches.count / 2])
        }
    }

    private func saveOrUpdateVoiceprint(name: String, pitchHz: Double) {
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let finalSamples: Int
        let finalPitch: Double
        if let idx = voiceprints.firstIndex(where: { $0.speakerName.caseInsensitiveCompare(name) == .orderedSame }) {
            let old = voiceprints[idx]
            let blended = (old.medianPitchHz * Double(old.sampleCount) + pitchHz) / Double(old.sampleCount + 1)
            finalSamples = old.sampleCount + 1
            finalPitch = blended
            voiceprints[idx] = KaonaVoiceprintProfile(
                speakerName: name,
                medianPitchHz: blended,
                sampleCount: finalSamples,
                updatedAt: nowIso
            )
        } else {
            finalSamples = 1
            finalPitch = pitchHz
            voiceprints.append(KaonaVoiceprintProfile(
                speakerName: name,
                medianPitchHz: pitchHz,
                sampleCount: 1,
                updatedAt: nowIso
            ))
        }
        saveToDisk()
        KaonaIdClient.shared.enqueueMutation(
            kind: "voiceprint",
            naturalKey: name,
            dataDict: [
                "speaker_name": name,
                "f0_hz": finalPitch,
                "centroid_hz": 1400.0,
                "low_ratio": 0.55,
                "embedding_json": "[]",
                "model_kind": "acoustic",
                "sample_count": finalSamples
            ],
            deleted: false
        )
    }

    public func playSegmentAudio(confId: String, segment: KaonaConferenceSegment) {
        if playingSegmentId == segment.id {
            stopSlicePlayback()
            return
        }
        stopSlicePlayback()
        let url = wavFileURL(for: confId)
        guard FileManager.default.fileExists(atPath: url.path),
              let player = try? AVAudioPlayer(contentsOf: url) else {
            FlowAudioDaemon.shared.toggleSpeak(text: "\(segment.speaker) : \(segment.text)", itemId: segment.id)
            return
        }
        player.currentTime = max(0, segment.startSec - 0.15)
        player.play()
        sliceAudioPlayer = player
        playingSegmentId = segment.id

        let dur = max(1.5, (segment.endSec - segment.startSec) + 0.4)
        sliceStopTimer = Timer.scheduledTimer(withTimeInterval: dur, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stopSlicePlayback() }
        }
    }

    public func stopSlicePlayback() {
        sliceStopTimer?.invalidate()
        sliceStopTimer = nil
        sliceAudioPlayer?.stop()
        sliceAudioPlayer = nil
        playingSegmentId = nil
    }

    // MARK: - 🎧 Multi-Voice Round Table Audio Readback ("Table Ronde Audio")

    public func toggleRoundTableAudio(for record: KaonaConferenceRecord) {
        if isPlayingRoundTable {
            stopRoundTableAudio()
            return
        }
        stopSlicePlayback()
        FlowAudioDaemon.shared.stopSpeaking()

        var speakersSeen: [String] = []
        let turns: [(speaker: String, text: String, index: Int)] = record.compacted.compactedTurns.map { ct in
            if !speakersSeen.contains(ct.speaker) {
                speakersSeen.append(ct.speaker)
            }
            let idx = speakersSeen.firstIndex(of: ct.speaker) ?? 0
            return (ct.speaker, ct.text, idx)
        }
        guard !turns.isEmpty else { return }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)

        roundTableQueue = turns
        isPlayingRoundTable = true
        speakNextRoundTableTurn()
    }

    public func stopRoundTableAudio() {
        roundTableQueue.removeAll()
        if roundTableSynth.isSpeaking {
            roundTableSynth.stopSpeaking(at: .immediate)
        }
        isPlayingRoundTable = false
    }

    private func speakNextRoundTableTurn() {
        guard isPlayingRoundTable, !roundTableQueue.isEmpty else {
            isPlayingRoundTable = false
            return
        }
        let next = roundTableQueue.removeFirst()
        let utterance = AVSpeechUtterance(string: "\(next.speaker) : \(next.text)")
        let langPrefix = String(FlowAudioDaemon.shared.uiLanguage.primarySpeechLocale.prefix(2))
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.lowercased().hasPrefix(langPrefix) }
        let males = voices.filter { $0.gender == .male }
        let females = voices.filter { $0.gender == .female }

        if next.index % 2 == 0, let m = males.first ?? voices.first {
            utterance.voice = m
            utterance.pitchMultiplier = 0.96
        } else if let f = females.first ?? voices.last {
            utterance.voice = f
            utterance.pitchMultiplier = 1.07
        }
        utterance.rate = 0.51
        roundTableSynth.speak(utterance)
    }

    // MARK: - 🧠 Executive AI Digest, 📝 Hybrid Notes, 💬 Q&A & 🌐 Translation

    public func enrichExecutiveDigest(confId: String) async {
        guard let rec = conferences.first(where: { $0.id == confId }), !rec.segments.isEmpty else { return }
        isBusyAI = true
        defer { isBusyAI = false }

        let transcript = rec.segments.prefix(90).map { "\($0.fullTimestampBadge) \($0.speaker) : \($0.text)" }.joined(separator: "\n")
        let sys = """
        Tu es l'assistant exécutif Kaona Flow. Rédige une synthèse approfondie claire et structurée en Markdown (sans inventer aucun fait) :
        1. 🎯 Objectif & Décisions majeures (avec citations [MM:SS])
        2. 💡 Points clés par interlocuteur
        3. ✅ Plan d'action concret (Qui / Quoi / Quand)
        4. ⚠️ Points ouverts ou risques éventuels
        """
        if let llmOut = await callConferenceLLM(sys: sys, user: transcript, maxTokens: 1100) {
            mutateConference(id: confId) { $0.aiExecutiveDigest = llmOut }
        } else {
            let fallback = """
            ### 🎯 Vue d’ensemble
            \(rec.compacted.contextOverview)

            ### 💡 Points clés retenus
            \(rec.compacted.keyPoints.map { "- \($0)" }.joined(separator: "\n"))

            ### ✅ Décisions & Actions
            \(rec.compacted.actionItems.isEmpty ? "- Aucune action explicite détectée." : rec.compacted.actionItems.map { "- [ ] \($0)" }.joined(separator: "\n"))
            """
            mutateConference(id: confId) { $0.aiExecutiveDigest = fallback }
        }
    }

    public func saveHumanNotes(confId: String, notes: String) {
        mutateConference(id: confId) { $0.humanNotes = notes }
    }

    public func enrichHybridNotes(confId: String, humanDraft: String) async {
        saveHumanNotes(confId: confId, notes: humanDraft)
        guard let rec = conferences.first(where: { $0.id == confId }) else { return }
        isBusyAI = true
        defer { isBusyAI = false }

        let transcript = rec.segments.prefix(90).map { "[\($0.mmssBadge)] \($0.speaker) : \($0.text)" }.joined(separator: "\n")
        let sys = """
        Notes hybrides Kaona Flow : l'utilisateur a pris des notes rapides pendant la réunion.
        Enrichis chaque point de ses notes avec les faits précis, chiffres, décisions et citations horodatées [MM:SS] issus de la transcription, en gardant la structure de ses notes.
        """
        let prompt = "MES NOTES HUMAINES :\n\(humanDraft.isEmpty ? "(Notes vides : génère des notes de réunion structurées)" : humanDraft)\n\nTRANSCRIPTION :\n\(transcript)"
        if let out = await callConferenceLLM(sys: sys, user: prompt, maxTokens: 1000) {
            mutateConference(id: confId) { $0.granolaEnrichedNotes = out }
        } else {
            let bullets = humanDraft.split(separator: "\n").map { "• \($0)" }.joined(separator: "\n")
            let fallback = "\(bullets)\n\n**Contexte transcription :**\n" + rec.compacted.keyPoints.map { "- \($0)" }.joined(separator: "\n")
            mutateConference(id: confId) { $0.granolaEnrichedNotes = fallback }
        }
    }

    public func askQuestion(confId: String, question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let rec = conferences.first(where: { $0.id == confId }) else { return }
        isBusyAI = true
        defer { isBusyAI = false }

        let transcript = rec.segments.prefix(100).map { "[\($0.mmssBadge)] \($0.speaker) : \($0.text)" }.joined(separator: "\n")
        let sys = "Réponds précisément à la question sur cette réunion en citant systématiquement les horodatages [MM:SS] et le nom des interlocuteurs."
        let answer: String
        if let out = await callConferenceLLM(sys: sys, user: "QUESTION : \(q)\n\nTRANSCRIPTION :\n\(transcript)", maxTokens: 700) {
            answer = out
        } else {
            let keywords = q.lowercased().split(whereSeparator: \.isWhitespace).filter { $0.count >= 4 }
            let hits = rec.segments.filter { seg in
                keywords.isEmpty || keywords.contains(where: { seg.text.lowercased().contains($0) })
            }.prefix(4)
            answer = hits.isEmpty
                ? rec.compacted.contextOverview
                : hits.map { "• [\($0.mmssBadge)] \($0.speaker) : \($0.text)" }.joined(separator: "\n")
        }
        mutateConference(id: confId) { $0.qaHistory.insert(KaonaConferenceQAItem(question: q, answer: answer), at: 0) }
    }

    public func translateConference(confId: String, targetLang: KaonaUILanguage) async {
        guard let rec = conferences.first(where: { $0.id == confId }), !rec.segments.isEmpty else { return }
        isBusyAI = true
        defer { isBusyAI = false }

        let numbered = rec.segments.enumerated().map { "\($0.offset + 1)| \($0.element.text)" }.joined(separator: "\n")
        let sys = "Translate each numbered line into \(targetLang.nativeLabel). Keep the exact prefix 'N| ' on every line and output ONLY the translated lines."
        if let out = await callConferenceLLM(sys: sys, user: numbered, maxTokens: 1600) {
            var map: [Int: String] = [:]
            for line in out.components(separatedBy: .newlines) {
                let parts = line.split(separator: "|", maxSplits: 1)
                if parts.count == 2, let n = Int(parts[0].trimmingCharacters(in: .whitespaces)) {
                    map[n - 1] = String(parts[1]).trimmingCharacters(in: .whitespaces)
                }
            }
            mutateConference(id: confId) { r in
                for i in r.segments.indices {
                    if let tr = map[i], !tr.isEmpty {
                        r.segments[i].translatedText = tr
                        r.segments[i].translatedLang = targetLang.rawValue
                    }
                }
            }
        }
    }

    // MARK: - 📥 Import (Raw Text / Audio File) & 📤 Export / Sync

    public func importFromRawText(title: String, rawTranscript: String) {
        let lines = rawTranscript
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }

        var segs: [KaonaConferenceSegment] = []
        var participants: [String] = []
        var tSec = 0.0
        let speakerPrefixRx = try? NSRegularExpression(pattern: #"^(?:\[[^\]]+\]\s*)?([A-Za-zÀ-ÖØ-öø-ÿ0-9 _\-]{2,24})\s*:\s*(.+)$"#)

        for (idx, line) in lines.enumerated() {
            var spk = idx % 2 == 0 ? KaonaConferenceDefaults.selfName : "Interlocuteur 2"
            var body = line
            let ns = NSRange(line.startIndex..<line.endIndex, in: line)
            if let m = speakerPrefixRx?.firstMatch(in: line, options: [], range: ns),
               let r1 = Range(m.range(at: 1), in: line),
               let r2 = Range(m.range(at: 2), in: line) {
                spk = String(line[r1]).trimmingCharacters(in: .whitespaces)
                body = String(line[r2]).trimmingCharacters(in: .whitespaces)
            }
            if !participants.contains(spk) { participants.append(spk) }
            let estDur = max(2.5, Double(body.split(whereSeparator: \.isWhitespace).count) * 0.42)
            segs.append(KaonaConferenceSegment(
                startSec: tSec,
                endSec: tSec + estDur,
                clockTime: "",
                speaker: spk,
                speakerClusterId: participants.firstIndex(of: spk) ?? 0,
                speakerConfirmed: true,
                text: body
            ))
            tSec += estDur
        }

        var rec = KaonaConferenceRecord(
            title: title.isEmpty ? "Réunion importée" : title,
            durationSec: tSec,
            participants: participants,
            segments: segs
        )
        rec.compacted = KaonaConferenceDSP.buildCompactedSummary(record: rec)
        conferences.insert(rec, at: 0)
        selectedConferenceId = rec.id
        saveToDisk()
        enqueueConferenceCloudSync(rec, deleted: false)
    }

    public func importFromAudioFile(url: URL) async {
        isBusyAI = true
        defer { isBusyAI = false }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let localCopy = FileManager.default.temporaryDirectory.appendingPathComponent("conf_import_\(UUID().uuidString).\(url.pathExtension.isEmpty ? "m4a" : url.pathExtension)")
        try? FileManager.default.copyItem(at: url, to: localCopy)
        defer { try? FileManager.default.removeItem(at: localCopy) }

        var rawText = ""
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty, let audioData = try? Data(contentsOf: localCopy), audioData.count < 24_000_000 {
            rawText = await transcribeWavViaGroqWhisper(apiKey: groqKey, wavData: audioData, filename: localCopy.lastPathComponent) ?? ""
        }
        if rawText.isEmpty {
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: FlowAudioDaemon.shared.uiLanguage.primarySpeechLocale)) ?? SFSpeechRecognizer()
            rawText = await withCheckedContinuation { cont in
                let req = SFSpeechURLRecognitionRequest(url: localCopy)
                // Strict no-network mode: the file is transcribed on the iPhone or not at all.
                guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: recognizer) else {
                    cont.resume(returning: "")
                    return
                }
                var resumed = false
                recognizer?.recognitionTask(with: req) { res, err in
                    if let res = res, res.isFinal, !resumed {
                        resumed = true
                        cont.resume(returning: res.bestTranscription.formattedString)
                    } else if err != nil, !resumed {
                        resumed = true
                        cont.resume(returning: res?.bestTranscription.formattedString ?? "")
                    }
                }
            }
        }

        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusBanner = KaonaNetworkGate.isStrictMode
                ? KaonaL10n.tr("strict.no_dictation", FlowAudioDaemon.shared.uiLanguage)
                : "Aucune parole détectée dans le fichier audio importé."
            return
        }
        let sentences = rawText
            .replacingOccurrences(of: ". ", with: ".\n")
            .replacingOccurrences(of: "? ", with: "?\n")
            .replacingOccurrences(of: "! ", with: "!\n")
        importFromRawText(title: url.deletingPathExtension().lastPathComponent, rawTranscript: sentences)
    }

    public func prepareExportFileURL(record: KaonaConferenceRecord, format: KaonaConferenceExportFormat) -> URL {
        let exported = KaonaConferenceDSP.formatExport(record: record, format: format)
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(exported.filename)
        try? exported.content.write(to: outURL, options: .atomic)
        return outURL
    }

    public func saveConferenceToKaonaNotes(_ record: KaonaConferenceRecord) {
        let md = KaonaConferenceDSP.formatExport(record: record, format: .mdCompacted)
        let body = String(data: md.content, encoding: .utf8) ?? record.compacted.contextOverview
        FlowAudioDaemon.shared.saveVoiceNote(content: body, customTitle: "👥 \(record.displayTitle)")
        statusBanner = "📌 Réunion enregistrée dans Notes Kaona ID !"
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    public func sendConferenceToPC(_ record: KaonaConferenceRecord) async {
        guard !KaonaNetworkGate.isStrictMode else {
            statusBanner = KaonaL10n.tr("strict.blocked", FlowAudioDaemon.shared.uiLanguage)
            return
        }
        let base = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let url = URL(string: "\(base)/api/conferences/from-text") else {
            statusBanner = "Configure d’abord l’adresse de ton PC dans Paramètres."
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 6.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let rawLines = record.segments.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        let payload: [String: Any] = [
            "title": record.displayTitle,
            "participants": record.participants,
            "raw_transcript": rawLines
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        if let (_, resp) = try? await KaonaNetworkGate.data(for: req),
           let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            statusBanner = "💻 Réunion synchronisée avec Kaona Flow PC !"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            statusBanner = "PC hors-ligne — sauvegarde-la dans Notes Kaona ID en attendant."
        }
    }

    // MARK: - Cloud Whisper & LLM Helpers

    private func transcribeWavViaGroqWhisper(apiKey: String, wavData: Data, filename: String = "turn.wav") async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return nil }
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 6.5
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func addField(_ name: String, _ val: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(val)\r\n".data(using: .utf8)!)
        }
        addField("model", "whisper-large-v3-turbo")
        addField("response_format", "json")
        addField("temperature", "0")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else { return nil }
        return KaonaSharedConfig.stripSubtitleHallucinations(text)
    }

    private func callConferenceLLM(sys: String, user: String, maxTokens: Int = 900) async -> String? {
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty, let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 8.0
            req.setValue("Bearer \(groqKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "model": "llama-3.3-70b-versatile",
                "temperature": 0.2,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": sys],
                    ["role": "user", "content": user]
                ]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            if let (data, resp) = try? await KaonaNetworkGate.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any],
               let content = msg["content"] as? String, !content.isEmpty {
                return content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let gemKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !gemKey.isEmpty, (gemKey.hasPrefix("AIza") || gemKey.hasPrefix("AQ.")) {
            for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-2.5-flash"] {
                guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: gemKey, timeout: 8.5) else { continue }
                var genCfg: [String: Any] = [
                    "temperature": 0.2,
                    "maxOutputTokens": maxTokens
                ]
                if modelName.hasPrefix("gemini-3") {
                    genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
                }
                let payload: [String: Any] = [
                    "system_instruction": ["parts": [["text": sys]]],
                    "contents": [["role": "user", "parts": [["text": user]]]],
                    "generationConfig": genCfg
                ]
                req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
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
                   let text = parts.first?["text"] as? String, !text.isEmpty {
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }
}

// MARK: - SwiftUI Conference Studio View (`KaonaConferenceTabView`)

public struct KaonaConferenceTabView: View {
    @ObservedObject private var manager = KaonaConferenceManager.shared
    @EnvironmentObject var daemon: FlowAudioDaemon

    @State private var detailSubTab: Int = 0 // 0=Compacté, 1=Entier, 2=Notes hybrides, 3=Q&A IA
    @State private var newConfTitle: String = ""
    @State private var newParticipantName: String = ""
    @State private var showAddParticipantAlert: Bool = false

    @State private var humanNotesDraft: String = ""
    @State private var qaQuestionInput: String = ""
    @State private var translateTargetLang: KaonaUILanguage = .en

    // Modals: Import, Export, Speaker Rename, History Picker
    @State private var showImportSheet: Bool = false
    @State private var importTitle: String = ""
    @State private var importRawText: String = ""
    @State private var showAudioFileImporter: Bool = false

    @State private var showExportSheet: Bool = false
    @State private var selectedExportFormat: KaonaConferenceExportFormat = .mdComplete
    @State private var preparedShareURL: URL? = nil

    @State private var renamingSegment: KaonaConferenceSegment? = nil
    @State private var renameInput: String = ""
    @State private var renameClusterWide: Bool = true

    public init() {}

    private var lang: KaonaUILanguage { daemon.uiLanguage }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.045, green: 0.045, blue: 0.052).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        if !manager.statusBanner.isEmpty {
                            statusBannerView
                        }

                        liveStudioHeaderCard

                        if !manager.conferences.isEmpty && !manager.isRecording {
                            savedConferencesStrip
                        }

                        if let conf = manager.currentConference {
                            conferenceDetailPanel(conf)
                        } else {
                            emptyConferenceStateCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
            }
            .navigationTitle(KaonaL10n.tr("tab.conference", lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: { showImportSheet = true }) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(lang == .fr ? "Importer" : "Import")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let conf = manager.currentConference, !conf.segments.isEmpty {
                        Button(action: {
                            preparedShareURL = manager.prepareExportFileURL(record: conf, format: selectedExportFormat)
                            showExportSheet = true
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text(lang == .fr ? "Exporter" : "Export")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .alert(lang == .fr ? "Ajouter un participant" : "Add Participant", isPresented: $showAddParticipantAlert) {
                TextField(lang == .fr ? "Prénom (ex : Sarah)" : "Name", text: $newParticipantName)
                Button(lang == .fr ? "Ajouter" : "Add") {
                    manager.addParticipant(newParticipantName)
                    newParticipantName = ""
                }
                Button(KaonaL10n.cancelButton(lang), role: .cancel) { newParticipantName = "" }
            }
            .sheet(isPresented: $showImportSheet) {
                importConferenceSheet
                    .presentationDetents([.medium, .large])
                    .preferredColorScheme(.dark)
            }
            .sheet(isPresented: $showExportSheet) {
                if let conf = manager.currentConference {
                    exportConferenceSheet(conf)
                        .presentationDetents([.medium, .large])
                        .preferredColorScheme(.dark)
                }
            }
            .sheet(item: $renamingSegment) { seg in
                if let conf = manager.currentConference {
                    renameSpeakerSheet(conf: conf, segment: seg)
                        .presentationDetents([.height(290)])
                        .preferredColorScheme(.dark)
                }
            }
            .fileImporter(
                isPresented: $showAudioFileImporter,
                allowedContentTypes: [.audio, .mpeg4Audio, .wav, .mp3],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    showImportSheet = false
                    Task { await manager.importFromAudioFile(url: first) }
                }
            }
            .onChange(of: manager.selectedConferenceId) { _, newId in
                if let id = newId, let found = manager.conferences.first(where: { $0.id == id }) {
                    humanNotesDraft = found.humanNotes
                }
            }
            .onAppear {
                if let cur = manager.currentConference {
                    humanNotesDraft = cur.humanNotes
                }
            }
        }
    }

    private var statusBannerView: some View {
        HStack(spacing: 8) {
            Text(manager.statusBanner)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
            Spacer()
            Button(action: { manager.statusBanner = "" }) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(Color(white: 0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(11)
        .background(Color(red: 0.16, green: 0.28, blue: 0.25))
        .cornerRadius(14)
    }

    // MARK: - Live Recording Control & Participant Diarization Bar

    private var liveStudioHeaderCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Circle()
                    .fill(manager.isRecording ? (manager.isPaused ? Color.orange : Color.red) : Color(red: 0.56, green: 0.90, blue: 0.84))
                    .frame(width: 9, height: 9)

                if manager.isRecording {
                    Text(String(format: "%02d:%02d", Int(manager.elapsedSec) / 60, Int(manager.elapsedSec) % 60))
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                    Text("• \(manager.liveDetectedSpeaker)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                } else {
                    Text(lang == .fr ? "STUDIO RÉUNION & DIARISATION IA" : "MEETING STUDIO & AI DIARIZATION")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.66))
                }

                Spacer()

                if manager.isRecording {
                    Button(action: { manager.addBookmark() }) {
                        Label(lang == .fr ? "Temps fort" : "Bookmark", systemImage: "star.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.yellow)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.yellow.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }
            }

            if !manager.isRecording {
                TextField(
                    lang == .fr ? "Titre de la réunion (optionnel — généré auto par l’IA)" : "Meeting title (optional — auto-generated)",
                    text: $newConfTitle
                )
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.black.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(12)
            } else {
                // Live speaker switcher pills ("✨ Auto IA" + Participants + "+")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        speakerModePill(id: "__auto__", title: "✨ Auto IA")
                        ForEach(manager.activeSessionRecord?.participants ?? KaonaConferenceDefaults.participants, id: \.self) { spk in
                            speakerModePill(id: spk, title: "🗣️ \(spk)")
                        }
                        Button(action: { showAddParticipantAlert = true }) {
                            Image(systemName: "plus")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !manager.livePartialText.isEmpty {
                    Text("« \(manager.livePartialText) »")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(white: 0.85))
                        .lineLimit(2)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.32))
                        .cornerRadius(11)
                }
            }

            HStack(spacing: 9) {
                if !manager.isRecording {
                    Button(action: {
                        manager.startConference(customTitle: newConfTitle)
                        newConfTitle = ""
                    }) {
                        HStack {
                            Spacer()
                            Image(systemName: "record.circle.fill")
                            Text(lang == .fr ? "Démarrer la réunion" : "Start Meeting")
                                .font(.system(size: 13.5, weight: .bold))
                            Spacer()
                        }
                        .foregroundColor(.black)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: { manager.pauseOrResumeConference() }) {
                        HStack(spacing: 5) {
                            Image(systemName: manager.isPaused ? "play.fill" : "pause.fill")
                            Text(manager.isPaused ? (lang == .fr ? "Reprendre" : "Resume") : "Pause")
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        Task { await manager.stopAndFinalizeConference() }
                    }) {
                        HStack {
                            Spacer()
                            Image(systemName: "stop.fill")
                            Text(lang == .fr ? "Terminer & Synthétiser" : "Finish & Summarize")
                                .font(.system(size: 13, weight: .bold))
                            Spacer()
                        }
                        .foregroundColor(.white)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color(red: 0.88, green: 0.22, blue: 0.18)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.12), lineWidth: 1))
    }

    private func speakerModePill(id: String, title: String) -> some View {
        let selected = manager.liveSpeakerMode == id
        return Button(action: { manager.selectLiveSpeaker(id) }) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(selected ? .black : .white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(selected ? Color(red: 0.56, green: 0.90, blue: 0.84) : Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Saved Conferences Strip & Detail Panel

    private var savedConferencesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(manager.conferences) { item in
                    let active = (manager.currentConference?.id == item.id)
                    HStack(spacing: 6) {
                        Button(action: { manager.selectedConferenceId = item.id }) {
                            Text(item.displayTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .foregroundColor(active ? .black : .white)
                        }
                        .buttonStyle(.plain)

                        if active && manager.conferences.count > 0 {
                            Button(action: { manager.deleteConference(id: item.id) }) {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(active ? .black.opacity(0.75) : Color(white: 0.6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(active ? Color(red: 0.56, green: 0.90, blue: 0.84) : Color.white.opacity(0.09)))
                }
            }
        }
    }

    private func conferenceDetailPanel(_ conf: KaonaConferenceRecord) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            // Smart Speaker Clue Suggestions Banner ("Salut Marc" -> ✓ Confirmer)
            ForEach(conf.speakerSuggestions) { sug in
                HStack(spacing: 8) {
                    Image(systemName: "person.wave.2.fill")
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang == .fr ? "Est-ce que \(sug.targetSpeaker) s’appelle **\(sug.suggestedName)** ?" : "Is \(sug.targetSpeaker) named **\(sug.suggestedName)**?")
                            .font(.system(size: 12))
                            .foregroundColor(.white)
                        Text(sug.evidenceQuote)
                            .font(.system(size: 10.5))
                            .foregroundColor(Color(white: 0.62))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(lang == .fr ? "✓ Confirmer" : "✓ Confirm") {
                        manager.confirmSpeakerSuggestion(sug, in: conf.id)
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                    .buttonStyle(.plain)

                    Button(action: { manager.dismissSpeakerSuggestion(sug, in: conf.id) }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11))
                            .foregroundColor(Color(white: 0.65))
                    }
                    .buttonStyle(.plain)
                }
                .padding(11)
                .background(.ultraThinMaterial)
                .cornerRadius(16)
            }

            // 4 Sub-Tabs: Compacté | Entier | Notes hybrides | Q&A IA
            Picker("", selection: $detailSubTab) {
                Text(lang == .fr ? "✨ Compacté" : "✨ Compact").tag(0)
                Text(lang == .fr ? "📜 Entier" : "📜 Full").tag(1)
                Text(lang == .fr ? "📝 Hybrides" : "📝 Hybrid").tag(2)
                Text("💬 Q&A IA").tag(3)
            }
            .pickerStyle(.segmented)

            switch detailSubTab {
            case 0:
                compactedModeView(conf)
            case 1:
                fullTranscriptModeView(conf)
            case 2:
                hybridNotesView(conf)
            default:
                qaConferenceView(conf)
            }
        }
    }

    private func compactedModeView(_ conf: KaonaConferenceRecord) -> some View {
        let comp = conf.compacted
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                Text(conf.displayTitle)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)

                Text(comp.contextOverview)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(white: 0.80))

                if !comp.topics.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(comp.topics, id: \.self) { t in
                                Text("#\(t)")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.white.opacity(0.08)))
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button(action: {
                        Task { await manager.enrichExecutiveDigest(confId: conf.id) }
                    }) {
                        HStack(spacing: 5) {
                            if manager.isBusyAI {
                                ProgressView().scaleEffect(0.65)
                            } else {
                                Image(systemName: "brain.head.profile")
                            }
                            Text(lang == .fr ? "Synthèse IA Approfondie" : "Deep AI Digest")
                        }
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                    }
                    .buttonStyle(.plain)

                    Button(action: { manager.toggleRoundTableAudio(for: conf) }) {
                        HStack(spacing: 5) {
                            Image(systemName: manager.isPlayingRoundTable ? "stop.fill" : "headphones")
                            Text(manager.isPlayingRoundTable ? "Stop" : (lang == .fr ? "Table Ronde Audio" : "Round Table"))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.13)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .cornerRadius(20)

            if !conf.aiExecutiveDigest.isEmpty {
                sectionCard(title: lang == .fr ? "🧠 SYNTHÈSE EXÉCUTIVE IA" : "🧠 AI EXECUTIVE SUMMARY") {
                    Text(conf.aiExecutiveDigest)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !conf.bookmarks.isEmpty {
                sectionCard(title: lang == .fr ? "⭐ TEMPS FORTS MARQUÉS" : "⭐ BOOKMARKS") {
                    ForEach(conf.bookmarks) { bm in
                        Text("[\(bm.mmss)] ⭐ \(bm.label)\(bm.excerpt.isEmpty ? "" : " — « \(bm.excerpt) »")")
                            .font(.system(size: 12))
                            .foregroundColor(.yellow)
                    }
                }
            }

            if !comp.speakerStats.isEmpty {
                sectionCard(title: lang == .fr ? "👥 TEMPS DE PAROLE PAR INTERLOCUTEUR" : "👥 SPEAKER SHARE") {
                    ForEach(comp.speakerStats) { st in
                        HStack {
                            Text(st.speaker)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                            Spacer()
                            Text("\(st.turns) tours • \(st.words) mots (\(st.sharePercent)%)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                        }
                    }
                }
            }

            if !comp.keyPoints.isEmpty {
                sectionCard(title: lang == .fr ? "📌 GRANDES LIGNES & POINTS CLÉS" : "📌 KEY POINTS") {
                    ForEach(comp.keyPoints, id: \.self) { kp in
                        Text("• \(kp.replacingOccurrences(of: "**", with: ""))")
                            .font(.system(size: 12.5))
                            .foregroundColor(.white)
                    }
                }
            }

            if !comp.actionItems.isEmpty {
                sectionCard(title: lang == .fr ? "✅ DÉCISIONS & ACTIONS À SUIVRE" : "✅ ACTION ITEMS") {
                    ForEach(comp.actionItems, id: \.self) { ai in
                        let cleanAction = ai.replacingOccurrences(of: "**", with: "")
                        VStack(alignment: .leading, spacing: 6) {
                            Text("☐ \(cleanAction)")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color(red: 0.66, green: 0.95, blue: 0.88))
                            KaonaQuickScheduleStripView(sourceText: cleanAction, lang: lang, alwaysShowCompactTrigger: true)
                        }
                    }
                }
            }
        }
    }

    private func fullTranscriptModeView(_ conf: KaonaConferenceRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: $translateTargetLang) {
                    ForEach(KaonaUILanguage.allCases) { l in
                        Text(l.nativeLabel).tag(l)
                    }
                }
                .tint(.white)

                Spacer()

                Button(action: {
                    Task { await manager.translateConference(confId: conf.id, targetLang: translateTargetLang) }
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                        Text(lang == .fr ? "Traduire tout" : "Translate All")
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .cornerRadius(14)

            ForEach(conf.segments) { seg in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Button(action: {
                            renameInput = seg.speaker
                            renameClusterWide = true
                            renamingSegment = seg
                        }) {
                            HStack(spacing: 4) {
                                Text(seg.speaker)
                                    .font(.system(size: 11.5, weight: .bold))
                                Image(systemName: "pencil")
                                    .font(.system(size: 9.5))
                            }
                            .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.09)))
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            manager.playSegmentAudio(confId: conf.id, segment: seg)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: manager.playingSegmentId == seg.id ? "stop.fill" : "play.fill")
                                    .font(.system(size: 9.5))
                                Text(seg.fullTimestampBadge)
                                    .font(.system(size: 10.5, design: .monospaced))
                            }
                            .foregroundColor(manager.playingSegmentId == seg.id ? Color(red: 0.56, green: 0.90, blue: 0.84) : Color(white: 0.62))
                        }
                        .buttonStyle(.plain)

                        Spacer()
                    }

                    Text(seg.text)
                        .font(.system(size: 13.5))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    if let tr = seg.translatedText, !tr.isEmpty {
                        Text("🌐 \(tr)")
                            .font(.system(size: 12.5))
                            .foregroundColor(Color(red: 0.72, green: 0.88, blue: 0.98))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .background(.ultraThinMaterial)
                .cornerRadius(16)
            }
        }
    }

    private func hybridNotesView(_ conf: KaonaConferenceRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionCard(title: lang == .fr ? "📝 MES NOTES RAPIDES" : "📝 MY QUICK NOTES") {
                TextEditor(text: $humanNotesDraft)
                    .frame(height: 115)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.black.opacity(0.35))
                    .foregroundColor(.white)
                    .cornerRadius(12)
                    .onChange(of: humanNotesDraft) { _, newVal in
                        manager.saveHumanNotes(confId: conf.id, notes: newVal)
                    }

                Button(action: {
                    Task { await manager.enrichHybridNotes(confId: conf.id, humanDraft: humanNotesDraft) }
                }) {
                    HStack {
                        Spacer()
                        if manager.isBusyAI {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: "sparkles")
                            Text(lang == .fr ? "Enrichir mes notes avec la transcription" : "Enrich Notes with Transcript")
                                .font(.system(size: 12.5, weight: .bold))
                        }
                        Spacer()
                    }
                    .foregroundColor(.black)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)
            }

            if !conf.granolaEnrichedNotes.isEmpty {
                sectionCard(title: lang == .fr ? "✨ NOTES HYBRIDES ENRICHIES" : "✨ ENRICHED HYBRID NOTES") {
                    Text(conf.granolaEnrichedNotes)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func qaConferenceView(_ conf: KaonaConferenceRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach([
                        lang == .fr ? "Quelles sont les actions à suivre ?" : "What are the action items?",
                        lang == .fr ? "Rédige un récap court pour WhatsApp" : "Short WhatsApp recap",
                        lang == .fr ? "Quelles décisions ont été prises ?" : "Key decisions made?"
                    ], id: \.self) { preset in
                        Button(preset) {
                            Task { await manager.askQuestion(confId: conf.id, question: preset) }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.11)))
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(lang == .fr ? "Pose une question sur la réunion…" : "Ask about this meeting…", text: $qaQuestionInput)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.35))
                    .foregroundColor(.white)
                    .cornerRadius(12)

                Button(action: {
                    let q = qaQuestionInput
                    qaQuestionInput = ""
                    Task { await manager.askQuestion(confId: conf.id, question: q) }
                }) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 26))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                }
                .buttonStyle(.plain)
            }

            ForEach(conf.qaHistory) { qa in
                sectionCard(title: "❓ \(qa.question)") {
                    Text(qa.answer)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white)
                }
            }
        }
    }

    private var emptyConferenceStateCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "person.3.sequence.fill")
                .font(.system(size: 28))
                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
            Text(lang == .fr ? "Mode Réunion Kaona Flow" : "Kaona Flow Meeting Mode")
                .font(.system(size: 14.5, weight: .bold))
                .foregroundColor(.white)
            Text(
                lang == .fr
                    ? "Diarisation vocale F0 multi-interlocuteurs, Mode Compacté & Entier, Notes hybrides, Table Ronde Audio et export en 8 formats."
                    : "Multi-speaker F0 diarization, Compact & Full transcripts, Hybrid Notes, Round-Table Audio, and 8-format export."
            )
            .font(.system(size: 12))
            .foregroundColor(Color(white: 0.65))
            .multilineTextAlignment(.center)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .cornerRadius(22)
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(white: 0.65))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
        .cornerRadius(18)
    }

    // MARK: - Sheets: Import, 8-Format Export & Rename Speaker

    private var importConferenceSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: { showAudioFileImporter = true }) {
                    HStack {
                        Image(systemName: "waveform.badge.plus")
                        Text(lang == .fr ? "Importer un fichier audio (.m4a, .wav, .mp3)" : "Import Audio File (.m4a, .wav, .mp3)")
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                    }
                    .foregroundColor(.black)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)

                Text(lang == .fr ? "OU COLLER UNE TRANSCRIPTION TEXTE :" : "OR PASTE RAW TRANSCRIPT:")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.65))

                TextField(lang == .fr ? "Titre de la réunion" : "Meeting title", text: $importTitle)
                    .padding(10)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(12)
                    .foregroundColor(.white)

                TextEditor(text: $importRawText)
                    .frame(height: 150)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(12)
                    .foregroundColor(.white)

                Button(action: {
                    manager.importFromRawText(title: importTitle, rawTranscript: importRawText)
                    importTitle = ""
                    importRawText = ""
                    showImportSheet = false
                }) {
                    HStack {
                        Spacer()
                        Text(lang == .fr ? "Créer & Structurer la réunion" : "Create & Structure Meeting")
                            .font(.system(size: 13.5, weight: .bold))
                        Spacer()
                    }
                    .foregroundColor(.white)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(18)
            .background(Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea())
            .navigationTitle(lang == .fr ? "Importer une réunion" : "Import Meeting")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func exportConferenceSheet(_ conf: KaonaConferenceRecord) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 13) {
                Picker("Format", selection: $selectedExportFormat) {
                    ForEach(KaonaConferenceExportFormat.allCases) { fmt in
                        Text(fmt.label).tag(fmt)
                    }
                }
                .pickerStyle(.wheel)
                .frame(height: 135)
                .onChange(of: selectedExportFormat) { _, newFmt in
                    preparedShareURL = manager.prepareExportFileURL(record: conf, format: newFmt)
                }

                if let url = preparedShareURL {
                    ShareLink(item: url) {
                        HStack {
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                            Text(lang == .fr ? "Partager / Enregistrer (\(selectedExportFormat.fileExtension.uppercased()))" : "Share (\(selectedExportFormat.fileExtension.uppercased()))")
                                .font(.system(size: 13.5, weight: .bold))
                            Spacer()
                        }
                        .foregroundColor(.black)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    manager.saveConferenceToKaonaNotes(conf)
                    showExportSheet = false
                }) {
                    Label(lang == .fr ? "📌 Sauver dans Notes Kaona ID" : "📌 Save to Kaona ID Notes", systemImage: "note.text.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)

                Button(action: {
                    Task {
                        await manager.sendConferenceToPC(conf)
                        showExportSheet = false
                    }
                }) {
                    Label(lang == .fr ? "💻 Envoyer vers Kaona Flow PC" : "💻 Send to Kaona Flow PC", systemImage: "desktopcomputer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .padding(18)
            .background(Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea())
            .navigationTitle(lang == .fr ? "Exporter (8 formats)" : "Export (8 Formats)")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func renameSpeakerSheet(conf: KaonaConferenceRecord, segment: KaonaConferenceSegment) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextField(lang == .fr ? "Nom de l’interlocuteur" : "Speaker name", text: $renameInput)
                    .padding(11)
                    .background(Color.white.opacity(0.10))
                    .cornerRadius(12)
                    .foregroundColor(.white)

                Toggle(
                    lang == .fr ? "Appliquer à toutes ses prises de parole (+ mémoriser sa voix)" : "Apply to all turns (+ save voiceprint)",
                    isOn: $renameClusterWide
                )
                .font(.system(size: 12.5))
                .foregroundColor(.white)

                Button(action: {
                    manager.renameSpeaker(
                        in: conf.id,
                        segmentId: segment.id,
                        newName: renameInput,
                        applyToCluster: renameClusterWide
                    )
                    renamingSegment = nil
                }) {
                    Text(KaonaL10n.tr("settings.save", lang))
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(18)
            .background(Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea())
            .navigationTitle(lang == .fr ? "Identifier l’interlocuteur" : "Identify Speaker")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
