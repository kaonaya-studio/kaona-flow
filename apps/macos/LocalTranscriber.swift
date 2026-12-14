import Foundation
import AVFoundation
import Speech

// On-device transcription for Kaona Speech on macOS: no server, no network.
// macOS 26+: SpeechAnalyzer + SpeechTranscriber (Apple's long-form on-device model).
// Older systems: SFSpeechRecognizer with requiresOnDeviceRecognition.

enum LocalTranscriberError: LocalizedError {
    case unsupportedLocale(String)
    case notAuthorized
    case noRecognizer

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let id): return "Langue non prise en charge sur ce Mac : \(id)"
        case .notAuthorized: return "Reconnaissance vocale refusée (Réglages Système › Confidentialité)"
        case .noRecognizer: return "Reconnaissance vocale indisponible sur ce Mac"
        }
    }
}

final class LocalTranscriber {
    /// BCP-47 identifier, e.g. "fr-FR" or "en-US".
    var localeIdentifier: String

    static let vocabulary = [
        "Kaona", "Kaona Speech", "Kaona Music", "Kaona Video", "Kaona Capture", "Kaona Connect",
        "Uppwind", "Tauri", "Claude",
    ]

    init(localeIdentifier: String) {
        self.localeIdentifier = localeIdentifier
    }

    /// Downloads the language model ahead of the first dictation, so the first one is not slow.
    func prepare() async {
        if #available(macOS 26.0, *) {
            _ = try? await modernTranscriber()
        } else {
            _ = await Self.authorize()
        }
    }

    func transcribe(fileURL: URL) async throws -> String {
        if #available(macOS 26.0, *) {
            return try await transcribeModern(fileURL: fileURL)
        }
        return try await transcribeLegacy(fileURL: fileURL)
    }

    // MARK: macOS 26+

    @available(macOS 26.0, *)
    private func modernTranscriber() async throws -> SpeechTranscriber {
        let wanted = Locale(identifier: localeIdentifier)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw LocalTranscriberError.unsupportedLocale(localeIdentifier)
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        return transcriber
    }

    @available(macOS 26.0, *)
    private func transcribeModern(fileURL: URL) async throws -> String {
        let transcriber = try await modernTranscriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // Names the model would not know, spelled as they should come out.
        let context = AnalysisContext()
        context.contextualStrings[.general] = Self.vocabulary
        try? await analyzer.setContext(context)
        let file = try AVAudioFile(forReading: fileURL)

        let collector = Task { () throws -> String in
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }

        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collector.value
    }

    // MARK: macOS 13–15

    private static func authorize() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    private func transcribeLegacy(fileURL: URL) async throws -> String {
        guard await Self.authorize() else { throw LocalTranscriberError.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.isAvailable else {
            throw LocalTranscriberError.noRecognizer
        }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false
        request.addsPunctuation = true

        return try await withCheckedThrowingContinuation { cont in
            var done = false
            recognizer.recognitionTask(with: request) { result, error in
                if done { return }
                if let error = error {
                    done = true
                    cont.resume(throwing: error)
                } else if let result = result, result.isFinal {
                    done = true
                    cont.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }
}

/// Light clean-up of a raw transcript: trims, collapses spaces, capitalises the first letter.
func tidyTranscript(_ raw: String) -> String {
    let collapsed = raw
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    guard let first = collapsed.first else { return "" }
    return first.uppercased() + collapsed.dropFirst()
}
