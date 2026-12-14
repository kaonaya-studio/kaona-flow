import AVFoundation
import Combine
import Foundation
import Speech
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Thread-Safe Continuation Gate & Task Box (Zero Swift 6 Sendable Warnings)
private final class ContinuationGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private let continuation: CheckedContinuation<T, Never>

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resumeOnce(_ value: T) {
        lock.lock()
        let shouldResume = !didResume
        didResume = true
        lock.unlock()
        if shouldResume {
            continuation.resume(returning: value)
        }
    }
}

private final class SpeechTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: SFSpeechRecognitionTask?

    func store(_ task: SFSpeechRecognitionTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let current = task
        task = nil
        lock.unlock()
        current?.cancel()
    }
}

// MARK: - Extracted Payload Model
private enum SharedInputPayload {
    case audioFile(url: URL, originalName: String)
    case text(content: String, sourceLabel: String)
}

private struct AudioUploadDescriptor {
    let data: Data
    let uploadFilename: String
    let mimeType: String
    let isOggOpus: Bool
    let speechCompatibleURL: URL?
}

private struct VoiceSummaryDigest {
    let title: String
    let summary: String
    let suggestedReply: String
}

// MARK: - Share Sheet Coordinator & Pipeline
@MainActor
final class KaonaShareViewModel: ObservableObject {
    enum Phase: Equatable {
        case analyzing
        case ready
        case failed(String)
        /// A Kaona Clipboard pairing link was shared: ask before pairing.
        case pairing
    }

    @Published var phase: Phase = .analyzing
    @Published var uiLanguage: KaonaUILanguage = KaonaL10n.current
    @Published var summary: String = ""
    @Published var suggestedReply: String = ""
    @Published var transcript: String = ""
    @Published var noteTitle: String = ""
    @Published var engineBadge: String = ""
    @Published var elapsedMs: Int = 0

    @Published var didSaveNote: Bool = false
    @Published var copiedSummary: Bool = false
    @Published var copiedReply: Bool = false
    @Published var copiedTranscript: Bool = false

    private var tempCleanupURLs: [URL] = []

    // Kaona Clipboard v1 (relay)
    @Published var clipboardStatus: String = ""
    @Published var clipboardBusy: Bool = false
    var pendingPairingKey: String?
    var lastExtensionItems: [NSExtensionItem] = []

    nonisolated private static let priorityTypeIdentifiers: [String] = [
        "org.xiph.ogg-audio",
        "public.audio",
        "public.mpeg-4-audio",
        "public.mp3",
        "com.apple.coreaudio-format",
        "public.file-url",
        "public.plain-text",
        "public.image",
        "public.url"
    ]

    nonisolated private static let knownAudioExtensions: Set<String> = [
        "opus", "ogg", "oga", "m4a", "mp3", "wav", "aac", "caf", "mp4", "flac", "webm"
    ]

    func cleanupTemporaryFiles() {
        let urls = tempCleanupURLs
        tempCleanupURLs.removeAll()
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func process(extensionItems: [NSExtensionItem]) {
        phase = .analyzing
        didSaveNote = false
        copiedSummary = false
        copiedReply = false
        copiedTranscript = false
        uiLanguage = KaonaL10n.current
        lastExtensionItems = extensionItems
        clipboardStatus = ""

        Task {
            let t0 = Date()
            // A shared Kaona Clipboard pairing link pairs (after a confirmation) instead of
            // being analyzed or sent anywhere.
            if let key = await Self.findClipboardPairingKey(in: extensionItems) {
                pendingPairingKey = key
                phase = .pairing
                return
            }
            guard let payload = await extractSharedPayload(from: extensionItems) else {
                phase = .failed(Self.localizedUnsupportedHint(uiLanguage))
                return
            }

            let lang = uiLanguage

            switch payload {
            case .audioFile(let fileURL, let originalName):
                tempCleanupURLs.append(fileURL)
                await processSharedAudio(at: fileURL, originalName: originalName, lang: lang, startedAt: t0)

            case .text(let rawSharedText, let sourceLabel):
                await processSharedText(rawSharedText, sourceLabel: sourceLabel, lang: lang, startedAt: t0)
            }
        }
    }

    // MARK: - Step 1: Extract Shared Attachment (Copying Temp Files Before Callback Returns)
    private func extractSharedPayload(from extensionItems: [NSExtensionItem]) async -> SharedInputPayload? {
        var providersWithCaptions: [(provider: NSItemProvider, caption: String)] = []
        for item in extensionItems {
            let caption = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            for provider in item.attachments ?? [] {
                providersWithCaptions.append((provider, caption))
            }
        }

        guard !providersWithCaptions.isEmpty else {
            for item in extensionItems {
                if let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    return .text(content: text, sourceLabel: "Shared Text")
                }
            }
            return nil
        }

        for typeId in Self.priorityTypeIdentifiers {
            for entry in providersWithCaptions where entry.provider.hasItemConformingToTypeIdentifier(typeId) {
                if typeId == "public.plain-text" {
                    if let extractedText = await Self.loadSharedText(from: entry.provider, typeIdentifier: typeId),
                       !extractedText.isEmpty {
                        return .text(content: extractedText, sourceLabel: "Shared Text")
                    }
                    continue
                }

                if typeId == "public.image" {
                    if let copied = await Self.loadCopiedTempFile(from: entry.provider, typeIdentifier: typeId),
                       let data = try? Data(contentsOf: copied.localURL),
                       let img = UIImage(data: data),
                       let cg = img.cgImage {
                        try? FileManager.default.removeItem(at: copied.localURL)
                        let ocrText = KaonaSharedConfig.extractConversationFromCGImage(cg)
                        if !ocrText.isEmpty {
                            return .text(content: ocrText, sourceLabel: "Screenshot OCR")
                        }
                    }
                    continue
                }

                if typeId == "public.url" {
                    if let outcome = await Self.loadSharedURLPayload(from: entry.provider, caption: entry.caption) {
                        return outcome
                    }
                    continue
                }

                // Audio or file-url attachment: copy into temporaryDirectory BEFORE NSItemProvider callback returns!
                if let copied = await Self.loadCopiedTempFile(from: entry.provider, typeIdentifier: typeId) {
                    let ext = Self.detectEffectiveExtension(for: copied.localURL, originalName: copied.originalName)
                    if Self.knownAudioExtensions.contains(ext) || typeId != "public.file-url" {
                        let finalURL = Self.ensureExtension(on: copied.localURL, desiredExtension: ext)
                        return .audioFile(url: finalURL, originalName: copied.originalName)
                    } else if let fileText = try? String(contentsOf: copied.localURL, encoding: .utf8),
                              !fileText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        try? FileManager.default.removeItem(at: copied.localURL)
                        return .text(
                            content: fileText.trimmingCharacters(in: .whitespacesAndNewlines),
                            sourceLabel: copied.originalName
                        )
                    } else {
                        try? FileManager.default.removeItem(at: copied.localURL)
                    }
                }
            }
        }

        return nil
    }

    private static func loadCopiedTempFile(
        from provider: NSItemProvider,
        typeIdentifier: String
    ) async -> (localURL: URL, originalName: String)? {
        let suggestedName = provider.suggestedName ?? ""

        // 1. Primary path: loadFileRepresentation (copies file synchronously before callback returns)
        let viaRepresentation: (URL, String)? = await withCheckedContinuation { continuation in
            let gate = ContinuationGate<(URL, String)?>(continuation)
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { ephemeralURL, _ in
                guard let srcURL = ephemeralURL,
                      let copied = Self.copyImmediatelyToTemporaryDirectory(sourceURL: srcURL, fallbackName: suggestedName) else {
                    gate.resumeOnce(nil)
                    return
                }
                let origName = srcURL.lastPathComponent.isEmpty ? suggestedName : srcURL.lastPathComponent
                gate.resumeOnce((copied, origName))
            }
        }
        if let result = viaRepresentation {
            return result
        }

        // 2. Fallback path: loadItem (handles URL, NSURL, Data, or NSData synchronously inside callback)
        let viaItem: (URL, String)? = await withCheckedContinuation { continuation in
            let gate = ContinuationGate<(URL, String)?>(continuation)
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let srcURL = item as? URL, srcURL.isFileURL,
                   let copied = Self.copyImmediatelyToTemporaryDirectory(sourceURL: srcURL, fallbackName: suggestedName) {
                    gate.resumeOnce((copied, srcURL.lastPathComponent))
                    return
                }
                if let nsURL = item as? NSURL, let srcURL = nsURL as URL?, srcURL.isFileURL,
                   let copied = Self.copyImmediatelyToTemporaryDirectory(sourceURL: srcURL, fallbackName: suggestedName) {
                    gate.resumeOnce((copied, srcURL.lastPathComponent))
                    return
                }
                if let data = item as? Data, !data.isEmpty,
                   let written = Self.writeDataImmediatelyToTemporaryDirectory(data: data, fallbackName: suggestedName) {
                    gate.resumeOnce((written, suggestedName.isEmpty ? written.lastPathComponent : suggestedName))
                    return
                }
                if let nsData = item as? NSData {
                    let data = Data(referencing: nsData)
                    if !data.isEmpty,
                       let written = Self.writeDataImmediatelyToTemporaryDirectory(data: data, fallbackName: suggestedName) {
                        gate.resumeOnce((written, suggestedName.isEmpty ? written.lastPathComponent : suggestedName))
                        return
                    }
                }
                gate.resumeOnce(nil)
            }
        }
        return viaItem
    }

    nonisolated private static func copyImmediatelyToTemporaryDirectory(sourceURL: URL, fallbackName: String) -> URL? {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let rawExt = sourceURL.pathExtension.isEmpty
            ? (fallbackName as NSString).pathExtension
            : sourceURL.pathExtension
        let safeExt = rawExt.lowercased().isEmpty ? "bin" : rawExt.lowercased()
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kaona_share_\(UUID().uuidString).\(safeExt)")

        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            return destURL
        } catch {
            if let data = try? Data(contentsOf: sourceURL), !data.isEmpty {
                try? data.write(to: destURL, options: .atomic)
                return destURL
            }
            return nil
        }
    }

    nonisolated private static func writeDataImmediatelyToTemporaryDirectory(data: Data, fallbackName: String) -> URL? {
        let fallbackExt = (fallbackName as NSString).pathExtension.lowercased()
        let ext = fallbackExt.isEmpty ? sniffAudioExtension(fromHeader: data) ?? "m4a" : fallbackExt
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kaona_share_\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: destURL, options: .atomic)
            return destURL
        } catch {
            return nil
        }
    }

    private static func loadSharedText(from provider: NSItemProvider, typeIdentifier: String) async -> String? {
        await withCheckedContinuation { continuation in
            let gate = ContinuationGate<String?>(continuation)
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let str = item as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    gate.resumeOnce(trimmed.isEmpty ? nil : trimmed)
                } else if let attr = item as? NSAttributedString {
                    let trimmed = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    gate.resumeOnce(trimmed.isEmpty ? nil : trimmed)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    gate.resumeOnce(trimmed.isEmpty ? nil : trimmed)
                } else if let url = item as? URL {
                    if url.isFileURL, let str = try? String(contentsOf: url, encoding: .utf8) {
                        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        gate.resumeOnce(trimmed.isEmpty ? nil : trimmed)
                    } else {
                        gate.resumeOnce(url.absoluteString)
                    }
                } else {
                    gate.resumeOnce(nil)
                }
            }
        }
    }

    private static func loadSharedURLPayload(
        from provider: NSItemProvider,
        caption: String
    ) async -> SharedInputPayload? {
        await withCheckedContinuation { continuation in
            let gate = ContinuationGate<SharedInputPayload?>(continuation)
            provider.loadItem(forTypeIdentifier: "public.url", options: nil) { item, _ in
                let resolvedURL: URL?
                if let u = item as? URL {
                    resolvedURL = u
                } else if let nsu = item as? NSURL {
                    resolvedURL = nsu as URL
                } else if let s = item as? String, let u = URL(string: s) {
                    resolvedURL = u
                } else {
                    resolvedURL = nil
                }

                guard let url = resolvedURL else {
                    gate.resumeOnce(nil)
                    return
                }

                if url.isFileURL {
                    if let copied = Self.copyImmediatelyToTemporaryDirectory(sourceURL: url, fallbackName: url.lastPathComponent) {
                        let ext = Self.detectEffectiveExtension(for: copied, originalName: url.lastPathComponent)
                        if Self.knownAudioExtensions.contains(ext) {
                            let finalURL = Self.ensureExtension(on: copied, desiredExtension: ext)
                            gate.resumeOnce(.audioFile(url: finalURL, originalName: url.lastPathComponent))
                            return
                        } else if let fileText = try? String(contentsOf: copied, encoding: .utf8),
                                  !fileText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            try? FileManager.default.removeItem(at: copied)
                            gate.resumeOnce(.text(content: fileText.trimmingCharacters(in: .whitespacesAndNewlines), sourceLabel: url.lastPathComponent))
                            return
                        }
                        try? FileManager.default.removeItem(at: copied)
                    }
                    gate.resumeOnce(nil)
                } else {
                    let combined = caption.isEmpty ? url.absoluteString : "\(caption)\n\(url.absoluteString)"
                    gate.resumeOnce(.text(content: combined, sourceLabel: url.host ?? "Web Link"))
                }
            }
        }
    }

    nonisolated private static func detectEffectiveExtension(for fileURL: URL, originalName: String) -> String {
        let ext = fileURL.pathExtension.lowercased()
        if knownAudioExtensions.contains(ext) {
            return ext
        }
        let origExt = (originalName as NSString).pathExtension.lowercased()
        if knownAudioExtensions.contains(origExt) {
            return origExt
        }
        if let handle = try? FileHandle(forReadingFrom: fileURL) {
            let header = (try? handle.read(upToCount: 16)) ?? Data()
            try? handle.close()
            if let sniffed = sniffAudioExtension(fromHeader: header) {
                return sniffed
            }
        }
        return ext.isEmpty ? "m4a" : ext
    }

    nonisolated private static func sniffAudioExtension(fromHeader header: Data) -> String? {
        let bytes = [UInt8](header)
        guard bytes.count >= 4 else { return nil }
        // "OggS" -> WhatsApp / Telegram Opus or Ogg Vorbis
        if bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53 {
            return "opus"
        }
        // "RIFF" -> WAV
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
            return "wav"
        }
        // "caff" -> Apple CoreAudio Format (.caf)
        if bytes[0] == 0x63 && bytes[1] == 0x61 && bytes[2] == 0x66 && bytes[3] == 0x66 {
            return "caf"
        }
        // "ID3" or MPEG frame sync -> MP3
        if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33)
            || (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
            return "mp3"
        }
        // "...ftyp" -> M4A / MP4
        if bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return "m4a"
        }
        return nil
    }

    nonisolated private static func ensureExtension(on url: URL, desiredExtension: String) -> URL {
        guard !desiredExtension.isEmpty, url.pathExtension.lowercased() != desiredExtension else {
            return url
        }
        let renamed = url.deletingPathExtension().appendingPathExtension(desiredExtension)
        if (try? FileManager.default.moveItem(at: url, to: renamed)) != nil {
            return renamed
        }
        return url
    }

    // MARK: - Step 2: Triple-Fallback Audio Transcription + Summary
    private func processSharedAudio(
        at fileURL: URL,
        originalName: String,
        lang: KaonaUILanguage,
        startedAt: Date
    ) async {
        guard let descriptor = prepareAudioUploadDescriptor(for: fileURL) else {
            phase = .failed(KaonaL10n.tr("err.no_voice", lang))
            return
        }

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        // Friendly localized hint when WhatsApp/Telegram .opus/.ogg is shared with zero cloud API keys configured
        if descriptor.isOggOpus && groqKey.isEmpty && geminiKey.isEmpty {
            phase = .failed(Self.localizedOpusApiKeyHint(lang))
            return
        }

        var rawTranscript: String? = nil
        var usedEngine = ""

        // Priority 1: Groq whisper-large-v3-turbo (.opus/.ogg/.oga sent as voice.ogg with Content-Type: audio/ogg!)
        if !groqKey.isEmpty {
            if let groqText = await Self.transcribeWithGroqWhisper(
                apiKey: groqKey,
                audioData: descriptor.data,
                uploadFilename: descriptor.uploadFilename,
                mimeType: descriptor.mimeType
            ) {
                rawTranscript = groqText
                usedEngine = "Groq Whisper v3 Turbo"
            }
        }

        // Priority 2: Gemini 2.5 Flash multimodal (thinkingBudget: 0)
        if rawTranscript == nil, !geminiKey.isEmpty, descriptor.data.count <= 18_000_000 {
            if let geminiText = await Self.transcribeWithGeminiFlash(
                apiKey: geminiKey,
                audioData: descriptor.data,
                mimeType: descriptor.mimeType
            ) {
                rawTranscript = geminiText
                usedEngine = "Gemini 2.5 Flash"
            }
        }

        // Priority 3: On-device SFSpeechURLRecognitionRequest for .m4a / .mp3 / .wav / .aac / .caf
        if rawTranscript == nil, !descriptor.isOggOpus, let speechURL = descriptor.speechCompatibleURL {
            if let localText = await Self.transcribeOnDeviceSpeech(url: speechURL, lang: lang) {
                rawTranscript = localText
                usedEngine = "Apple Neural Engine"
            }
        }

        guard let raw = rawTranscript, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if KaonaNetworkGate.isStrictMode {
                // Nothing was sent: say why instead of blaming the network or the audio.
                phase = .failed(KaonaL10n.tr(descriptor.isOggOpus ? "strict.blocked" : "strict.no_dictation", lang))
            } else if descriptor.isOggOpus {
                phase = .failed(Self.localizedCloudUnreachableHint(lang))
            } else {
                phase = .failed(KaonaL10n.tr("err.no_voice", lang))
            }
            return
        }

        let cleanedTranscript = Self.cleanSharedTextPreservingLinks(raw)
        let digest = await Self.summarizeAndDraftReply(
            cleanedText: cleanedTranscript,
            groqKey: groqKey,
            geminiKey: geminiKey,
            lang: lang,
            fallbackLabel: originalName
        )

        self.transcript = cleanedTranscript
        self.summary = digest.summary
        self.suggestedReply = digest.suggestedReply
        self.noteTitle = digest.title
        self.engineBadge = usedEngine
        self.elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000.0))
        self.phase = .ready
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func processSharedText(
        _ rawSharedText: String,
        sourceLabel: String,
        lang: KaonaUILanguage,
        startedAt: Date
    ) async {
        let cleaned = Self.cleanSharedTextPreservingLinks(rawSharedText)
        guard !cleaned.isEmpty else {
            phase = .failed(Self.localizedUnsupportedHint(lang))
            return
        }

        // Immediately prime the Kaona Keyboard AI Assistant with the shared message / screenshot OCR!
        KaonaSharedConfig.saveScreenConversationContext(cleaned)

        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let digest = await Self.summarizeAndDraftReply(
            cleanedText: cleaned,
            groqKey: groqKey,
            geminiKey: geminiKey,
            lang: lang,
            fallbackLabel: sourceLabel
        )

        self.transcript = cleaned
        self.summary = digest.summary
        self.suggestedReply = digest.suggestedReply
        self.noteTitle = digest.title
        self.engineBadge = KaonaNetworkGate.isStrictMode
            ? sourceLabel
            : (!groqKey.isEmpty ? "Groq Llama 3.3" : (!geminiKey.isEmpty ? "Gemini 2.5 Flash" : sourceLabel))
        self.elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000.0))
        self.phase = .ready
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func prepareAudioUploadDescriptor(for fileURL: URL) -> AudioUploadDescriptor? {
        let ext = fileURL.pathExtension.lowercased()

        switch ext {
        case "opus", "ogg", "oga":
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
            return AudioUploadDescriptor(
                data: data,
                uploadFilename: "voice.ogg",
                mimeType: "audio/ogg",
                isOggOpus: true,
                speechCompatibleURL: nil
            )

        case "m4a", "mp4":
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
            return AudioUploadDescriptor(
                data: data,
                uploadFilename: "voice.m4a",
                mimeType: "audio/mp4",
                isOggOpus: false,
                speechCompatibleURL: fileURL
            )

        case "mp3":
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
            return AudioUploadDescriptor(
                data: data,
                uploadFilename: "voice.mp3",
                mimeType: "audio/mpeg",
                isOggOpus: false,
                speechCompatibleURL: fileURL
            )

        case "wav":
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
            return AudioUploadDescriptor(
                data: data,
                uploadFilename: "voice.wav",
                mimeType: "audio/wav",
                isOggOpus: false,
                speechCompatibleURL: fileURL
            )

        case "caf", "aac", "flac":
            // Convert CoreAudio .caf / raw .aac into 16kHz PCM WAV so Groq & Gemini decode it cleanly
            if let convertedWavURL = Self.convertAudioFileTo16kMonoWav(sourceURL: fileURL),
               let wavData = try? Data(contentsOf: convertedWavURL), !wavData.isEmpty {
                tempCleanupURLs.append(convertedWavURL)
                return AudioUploadDescriptor(
                    data: wavData,
                    uploadFilename: "voice.wav",
                    mimeType: "audio/wav",
                    isOggOpus: false,
                    speechCompatibleURL: fileURL
                )
            }
            guard let rawData = try? Data(contentsOf: fileURL), !rawData.isEmpty else { return nil }
            return AudioUploadDescriptor(
                data: rawData,
                uploadFilename: ext == "aac" ? "voice.m4a" : "voice.wav",
                mimeType: ext == "aac" ? "audio/mp4" : "audio/wav",
                isOggOpus: false,
                speechCompatibleURL: fileURL
            )

        default:
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
            return AudioUploadDescriptor(
                data: data,
                uploadFilename: "voice.m4a",
                mimeType: "audio/mp4",
                isOggOpus: false,
                speechCompatibleURL: fileURL
            )
        }
    }

    nonisolated private static func convertAudioFileTo16kMonoWav(sourceURL: URL) -> URL? {
        guard let inputFile = try? AVAudioFile(forReading: sourceURL),
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: 16_000,
                  channels: 1,
                  interleaved: true
              ),
              let converter = AVAudioConverter(from: inputFile.processingFormat, to: targetFormat) else {
            return nil
        }

        let ratio = 16_000.0 / max(1.0, inputFile.processingFormat.sampleRate)
        let estimatedFrames = AVAudioFrameCount(Double(inputFile.length) * ratio) + 4096
        guard estimatedFrames > 0,
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else {
            return nil
        }

        var error: NSError?
        var reachedEOF = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if reachedEOF {
                outStatus.pointee = .endOfStream
                return nil
            }
            let chunkFrames: AVAudioFrameCount = 8192
            guard let readBuffer = AVAudioPCMBuffer(pcmFormat: inputFile.processingFormat, frameCapacity: chunkFrames) else {
                outStatus.pointee = .endOfStream
                reachedEOF = true
                return nil
            }
            do {
                try inputFile.read(into: readBuffer, frameCount: chunkFrames)
                if readBuffer.frameLength == 0 {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return readBuffer
            } catch {
                reachedEOF = true
                outStatus.pointee = .endOfStream
                return nil
            }
        }

        converter.convert(to: outputBuffer, error: &error, withInputFrom: inputBlock)
        guard error == nil,
              outputBuffer.frameLength > 0,
              let int16Ptr = outputBuffer.int16ChannelData?[0] else {
            return nil
        }

        let sampleCount = Int(outputBuffer.frameLength)
        let dataByteCount = sampleCount * 2
        var wavData = Data(capacity: 44 + dataByteCount)

        func appendUInt32LE(_ val: UInt32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { wavData.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ val: UInt16) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { wavData.append(contentsOf: $0) }
        }

        wavData.append("RIFF".data(using: .ascii)!)
        appendUInt32LE(UInt32(36 + dataByteCount))
        wavData.append("WAVEfmt ".data(using: .ascii)!)
        appendUInt32LE(16)
        appendUInt16LE(1) // PCM
        appendUInt16LE(1) // Mono
        appendUInt32LE(16_000)
        appendUInt32LE(32_000)
        appendUInt16LE(2)
        appendUInt16LE(16)
        wavData.append("data".data(using: .ascii)!)
        appendUInt32LE(UInt32(dataByteCount))
        wavData.append(Data(bytes: int16Ptr, count: dataByteCount))

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kaona_conv_\(UUID().uuidString).wav")
        guard (try? wavData.write(to: outURL, options: .atomic)) != nil else {
            return nil
        }
        return outURL
    }

    // MARK: - Cloud & On-Device ASR Engines
    nonisolated private static func transcribeWithGroqWhisper(
        apiKey: String,
        audioData: Data,
        uploadFilename: String,
        mimeType: String
    ) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return nil }
        let boundary = "KaonaShareBoundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30.0
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let vocabHint = KaonaSharedConfig.speechContextualVocabulary.prefix(32).joined(separator: ", ")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", "whisper-large-v3-turbo")
        appendField("response_format", "json")
        appendField("temperature", "0")
        appendField("prompt", vocabHint)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(uploadFilename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            return nil
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    nonisolated private static func transcribeWithGeminiFlash(
        apiKey: String,
        audioData: Data,
        mimeType: String
    ) async -> String? {
        let vocabHint = KaonaSharedConfig.speechContextualVocabulary.prefix(28).joined(separator: ", ")
        let sysInstruction = """
        You are Kaona Flow's high-accuracy multilingual voice transcription engine (custom vocabulary: \(vocabHint)).
        Transcribe the entire voice message faithfully in its exact spoken language(s) without translating or summarizing.
        Remove spoken fillers ('um', 'uh', 'euh', 'hum') and stutters. Return ONLY the clean verbatim transcript text.
        """
        let b64Audio = audioData.base64EncodedString()

        for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-2.5-flash"] {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 30.0) else { continue }

            var genCfg: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 4096
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": sysInstruction]]],
                "contents": [
                    [
                        "role": "user",
                        "parts": [
                            [
                                "inline_data": [
                                    "mime_type": mimeType,
                                    "data": b64Audio
                                ]
                            ],
                            ["text": "Transcribe this voice message accurately in its spoken language."]
                        ]
                    ]
                ],
                "generationConfig": genCfg
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else { continue }
            req.httpBody = body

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
                  let text = parts.first?["text"] as? String else {
                continue
            }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    nonisolated private static func transcribeOnDeviceSpeech(url: URL, lang: KaonaUILanguage) async -> String? {
        let authStatus = SFSpeechRecognizer.authorizationStatus()
        if authStatus == .notDetermined {
            let granted: Bool = await withCheckedContinuation { continuation in
                let gate = ContinuationGate<Bool>(continuation)
                SFSpeechRecognizer.requestAuthorization { status in
                    gate.resumeOnce(status == .authorized)
                }
            }
            guard granted else { return nil }
        } else if authStatus != .authorized {
            return nil
        }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang.primarySpeechLocale))
            ?? SFSpeechRecognizer()
        guard let recognizer = recognizer, recognizer.isAvailable else { return nil }

        let request = SFSpeechURLRecognitionRequest(url: url)
        // Strict no-network mode: on-device recognition only, or none.
        guard KaonaNetworkGate.applyRecognitionPolicy(to: request, recognizer: recognizer) else { return nil }
        request.shouldReportPartialResults = false
        request.contextualStrings = KaonaSharedConfig.speechContextualVocabulary

        return await withCheckedContinuation { continuation in
            let gate = ContinuationGate<String?>(continuation)
            let box = SpeechTaskBox()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result = result, result.isFinal {
                    let str = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    gate.resumeOnce(str.isEmpty ? nil : str)
                } else if error != nil {
                    let partial = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    gate.resumeOnce(partial.isEmpty ? nil : partial)
                }
            }
            box.store(task)
            DispatchQueue.global().asyncAfter(deadline: .now() + 25.0) {
                box.cancel()
                gate.resumeOnce(nil)
            }
        }
    }

    // MARK: - Step 3: Clean + Summarize + Draft Smart Reply (Cloud JSON + Deterministic Fallback)
    nonisolated private static func cleanSharedTextPreservingLinks(_ rawText: String) -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return trimmed
        }
        var cleaned = KaonaSharedConfig.applyLocalKaonaRules(rawText: trimmed)
        if cleaned.hasPrefix("Https://") {
            cleaned = "https://" + cleaned.dropFirst("Https://".count)
        } else if cleaned.hasPrefix("Http://") {
            cleaned = "http://" + cleaned.dropFirst("Http://".count)
        }
        return cleaned
    }

    nonisolated private static func summarizeAndDraftReply(
        cleanedText: String,
        groqKey: String,
        geminiKey: String,
        lang: KaonaUILanguage,
        fallbackLabel: String
    ) async -> VoiceSummaryDigest {
        let systemPrompt = """
        You are Kaona Flow's executive voice & message assistant.
        Analyze the user's message and respond in the EXACT SAME LANGUAGE as the message itself (if unclear or just a URL, use language code '\(lang.rawValue)').
        Return ONLY a valid JSON object with these 3 keys:
        {
          "title": "Concise 3 to 6 word title",
          "summary": ["Bullet point 1", "Bullet point 2", "Action item / date / deadline if mentioned"],
          "suggestedReply": "Natural, warm, ready-to-send 1 to 2 sentence reply."
        }
        Keep 'summary' to 2-4 crisp, high-signal points without filler.
        """

        if !groqKey.isEmpty {
            if let digest = await callGroqSummaryJSON(apiKey: groqKey, text: cleanedText, systemPrompt: systemPrompt) {
                return digest
            }
        }

        if !geminiKey.isEmpty {
            if let digest = await callGeminiSummaryJSON(apiKey: geminiKey, text: cleanedText, systemPrompt: systemPrompt) {
                return digest
            }
        }

        return deterministicOfflineDigest(for: cleanedText, lang: lang, fallbackLabel: fallbackLabel)
    }

    nonisolated private static func callGroqSummaryJSON(
        apiKey: String,
        text: String,
        systemPrompt: String
    ) async -> VoiceSummaryDigest? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "model": "llama-3.3-70b-versatile",
            "temperature": 0.2,
            "max_tokens": 768,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": String(text.prefix(12_000))]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return nil
        }
        return parseDigestJSON(content)
    }

    nonisolated private static func callGeminiSummaryJSON(
        apiKey: String,
        text: String,
        systemPrompt: String
    ) async -> VoiceSummaryDigest? {
        let clipped = String(text.prefix(12_000))
        for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-2.5-flash"] {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 12.0) else { continue }

            var genCfg: [String: Any] = [
                "temperature": 0.2,
                "maxOutputTokens": 768,
                "responseMimeType": "application/json"
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": systemPrompt]]],
                "contents": [
                    ["role": "user", "parts": [["text": clipped]]]
                ],
                "generationConfig": genCfg
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: bodyDict)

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
                  let rawJSON = parts.first?["text"] as? String,
                  let parsed = parseDigestJSON(rawJSON) else {
                continue
            }
            return parsed
        }
        return nil
    }

    nonisolated private static func parseDigestJSON(_ rawContent: String) -> VoiceSummaryDigest? {
        var stripped = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.hasPrefix("```") {
            stripped = stripped
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = stripped.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let bullets: [String]
        if let arr = obj["summary"] as? [String] {
            bullets = arr
        } else if let str = obj["summary"] as? String {
            bullets = str.components(separatedBy: "\n")
        } else {
            bullets = []
        }

        let formattedBullets = bullets
            .map { line -> String in
                let clean = line
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "•-*"))
                    .trimmingCharacters(in: .whitespaces)
                return clean.isEmpty ? "" : "• \(clean)"
            }
            .filter { !$0.isEmpty }

        let reply = ((obj["suggestedReply"] as? String) ?? (obj["reply"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = ((obj["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !formattedBullets.isEmpty, !reply.isEmpty else { return nil }
        return VoiceSummaryDigest(
            title: title.isEmpty ? "Kaona Voice Summary" : title,
            summary: formattedBullets.prefix(4).joined(separator: "\n"),
            suggestedReply: reply
        )
    }

    nonisolated private static func deterministicOfflineDigest(
        for text: String,
        lang: KaonaUILanguage,
        fallbackLabel: String
    ) -> VoiceSummaryDigest {
        let rawSentences = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }

        let selected: [String]
        if rawSentences.isEmpty {
            selected = [text]
        } else if rawSentences.count <= 4 {
            selected = rawSentences
        } else {
            // Prioritize first sentence, any sentence containing numbers/times/dates, and closing action sentence
            var picks: [String] = [rawSentences[0]]
            for candidate in rawSentences.dropFirst().dropLast() where picks.count < 3 {
                if candidate.rangeOfCharacter(from: .decimalDigits) != nil || KaonaSharedConfig.isSyntacticQuestion(candidate) {
                    picks.append(candidate)
                }
            }
            if picks.count == 1, rawSentences.count > 2 {
                picks.append(rawSentences[rawSentences.count / 2])
            }
            if let last = rawSentences.last, !picks.contains(last) {
                picks.append(last)
            }
            selected = Array(picks.prefix(4))
        }

        let summaryText = selected
            .map { s -> String in
                let clean = s.trimmingCharacters(in: CharacterSet(charactersIn: "•-* "))
                return "• \(clean)"
            }
            .joined(separator: "\n")

        let hasQuestion = text.contains("?") || KaonaSharedConfig.isSyntacticQuestion(text)
        let reply: String
        if hasQuestion {
            reply = KaonaL10n.tr("kb.ai.rep_soon", lang)
        } else {
            reply = KaonaL10n.tr("kb.ai.rep_yes", lang)
        }

        let words = text.split(whereSeparator: { $0.isWhitespace }).prefix(5).joined(separator: " ")
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        let computedTitle = words.isEmpty
            ? "\(fallbackLabel) • \(df.string(from: Date()))"
            : (words.count > 38 ? String(words.prefix(38)) + "…" : words)

        return VoiceSummaryDigest(
            title: computedTitle,
            summary: summaryText,
            suggestedReply: reply
        )
    }

    // MARK: - User Actions (Copy & Save to Kaona Notes)
    func copySummaryToClipboard() {
        guard !summary.isEmpty else { return }
        UIPasteboard.general.string = summary
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        copiedSummary = true
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            copiedSummary = false
        }
    }

    func copyReplyToClipboard() {
        guard !suggestedReply.isEmpty else { return }
        UIPasteboard.general.string = suggestedReply
        KaonaSharedConfig.pendingInjection = KaonaPendingInjection(text: suggestedReply)
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinTextReady)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copiedReply = true
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            copiedReply = false
        }
    }

    func copyTranscriptToClipboard() {
        guard !transcript.isEmpty else { return }
        UIPasteboard.general.string = transcript
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        copiedTranscript = true
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            copiedTranscript = false
        }
    }

    func saveToKaonaNotes() {
        guard !didSaveNote, !transcript.isEmpty else { return }
        let lang = uiLanguage
        let title = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? KaonaL10n.tr("share.title", lang)
            : noteTitle
        let formattedContent = """
        \(KaonaL10n.tr("share.summary", lang))
        \(summary)

        \(KaonaL10n.tr("share.transcript", lang))
        \(transcript)
        """
        let entry = KaonaNoteEntry(title: title, content: formattedContent)
        KaonaSharedConfig.appendNoteFromExtension(entry)
        didSaveNote = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - 15-Language Contextual Hints
    nonisolated private static func localizedOpusApiKeyHint(_ lang: KaonaUILanguage) -> String {
        switch lang {
        case .fr:
            return "Les messages vocaux WhatsApp / Telegram (.opus) utilisent Groq Whisper ou Gemini. Ajoute une clé API gratuite Groq ou Gemini dans Kaona Flow → Paramètres."
        case .es:
            return "Los audios de WhatsApp / Telegram (.opus) usan Groq o Gemini. Añade una clave API gratuita de Groq o Gemini en Kaona Flow → Ajustes."
        case .de:
            return "WhatsApp- / Telegram-Sprachnachrichten (.opus) nutzen Groq oder Gemini. Füge in Kaona Flow → Optionen einen kostenlosen Groq- oder Gemini-API-Schlüssel hinzu."
        case .it:
            return "I messaggi vocali WhatsApp / Telegram (.opus) usano Groq o Gemini. Aggiungi una chiave API gratuita in Kaona Flow → Impostazioni."
        case .pt:
            return "Áudios do WhatsApp / Telegram (.opus) usam Groq ou Gemini. Adicione uma chave de API gratuita em Kaona Flow → Ajustes."
        case .nl:
            return "WhatsApp- / Telegram-spraakberichten (.opus) gebruiken Groq of Gemini. Voeg een gratis API-sleutel toe in Kaona Flow → Instellingen."
        case .pl:
            return "Wiadomości głosowe WhatsApp / Telegram (.opus) wymagają darmowego klucza API Groq lub Gemini w Kaona Flow → Ustawienia."
        case .tr:
            return "WhatsApp / Telegram sesli mesajları (.opus) için Kaona Flow → Ayarlar bölümünden ücretsiz bir Groq veya Gemini API anahtarı ekleyin."
        case .ru:
            return "Голосовые сообщения WhatsApp / Telegram (.opus) используют Groq или Gemini. Добавьте бесплатный API-ключ в Kaona Flow → Настройки."
        case .ar:
            return "تستخدم الرسائل الصوتية (.opus) في واتساب وتيليجرام مفتاح Groq أو Gemini المجاني. أضفه في إعدادات Kaona Flow."
        case .sv:
            return "Röstmeddelanden från WhatsApp / Telegram (.opus) använder Groq eller Gemini. Lägg till en gratis API-nyckel i Kaona Flow → Inställningar."
        case .ja:
            return "WhatsApp / Telegram の音声メッセージ (.opus) を文字起こしするには、Kaona Flow の設定で無料の Groq または Gemini APIキーを追加してください。"
        case .ko:
            return "WhatsApp / Telegram 음성 메시지(.opus) 변환을 위해 Kaona Flow 설정에서 무료 Groq 또는 Gemini API 키를 추가해 주세요."
        case .zh:
            return "WhatsApp / Telegram 语音消息 (.opus) 使用 Groq 或 Gemini 进行转写，请在 Kaona Flow → 设置中添加免费的 Groq 或 Gemini API 密钥。"
        case .en:
            return "WhatsApp & Telegram (.opus) voice messages use Groq Whisper or Gemini. Add a free Groq or Gemini API key in Kaona Flow → Settings."
        }
    }

    nonisolated private static func localizedCloudUnreachableHint(_ lang: KaonaUILanguage) -> String {
        switch lang {
        case .fr:
            return "Impossible de joindre Groq ou Gemini. Vérifie ta connexion Internet ou ta clé API dans Kaona Flow → Paramètres."
        case .es:
            return "No se pudo conectar con Groq o Gemini. Comprueba tu conexión o clave API en Kaona Flow."
        case .de:
            return "Verbindung zu Groq oder Gemini fehlgeschlagen. Prüfe deine Internetverbindung oder deinen API-Schlüssel."
        default:
            return "Could not reach Groq or Gemini to decode this .opus voice message. Check your network connection or API key in Kaona Flow Settings."
        }
    }

    nonisolated private static func localizedUnsupportedHint(_ lang: KaonaUILanguage) -> String {
        switch lang {
        case .fr:
            return "Partage un message vocal (.opus, .m4a, .mp3, .wav) ou un texte vers Kaona Flow."
        default:
            return "Share a voice message (.opus, .m4a, .mp3, .wav) or text to summarize and transcribe it with Kaona Flow."
        }
    }
}

// MARK: - Kaona Clipboard v1: pair from a shared link, send the original attachments to the relay
extension KaonaShareViewModel {
    func confirmClipboardPairing() {
        guard let key = pendingPairingKey else { return }
        let ok = KaonaClipboardRelay.pair(withKey: key)
        pendingPairingKey = nil
        clipboardStatus = KaonaClipboardRelay.t(ok ? "pair_ok" : "pair_invalid", uiLanguage)
        UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
    }

    func sendToKaonaClipboard() {
        guard !clipboardBusy else { return }
        let lang = uiLanguage
        guard !KaonaNetworkGate.isStrictMode else {
            clipboardStatus = KaonaL10n.tr("strict.blocked", lang)
            return
        }
        guard let syncKey = KaonaClipboardRelay.syncKey else {
            clipboardStatus = KaonaClipboardRelay.t("need_pair", lang)
            return
        }
        clipboardBusy = true
        clipboardStatus = KaonaClipboardRelay.t("sending", lang)
        let items = lastExtensionItems
        Task {
            let collected = await Self.collectClipboardItems(from: items)
            var sent = 0
            var errors: [String] = []
            for item in collected.items {
                if let err = await KaonaClipboardRelay.upload(item, syncKey: syncKey) {
                    errors.append(err)
                } else {
                    sent += 1
                }
            }
            if collected.tooBig > 0 { errors.append(KaonaClipboardRelay.t("too_big", lang)) }
            if collected.items.isEmpty && errors.isEmpty {
                clipboardStatus = KaonaClipboardRelay.t("nothing", lang)
            } else if errors.isEmpty {
                clipboardStatus = String(format: KaonaClipboardRelay.t("sent", lang), sent)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                let joined = Array(Set(errors)).joined(separator: ", ")
                clipboardStatus = String(format: KaonaClipboardRelay.t("failed", lang), String(joined.prefix(160)))
            }
            clipboardBusy = false
        }
    }

    static func findClipboardPairingKey(in extensionItems: [NSExtensionItem]) async -> String? {
        for item in extensionItems {
            if let key = KaonaClipboardRelay.parsePairingKey(item.attributedContentText?.string) { return key }
            for provider in item.attachments ?? [] {
                for typeId in ["public.url", "public.plain-text"] where provider.hasItemConformingToTypeIdentifier(typeId) {
                    if let key = KaonaClipboardRelay.parsePairingKey(await loadSharedText(from: provider, typeIdentifier: typeId)) {
                        return key
                    }
                }
            }
        }
        return nil
    }

    /// The original attachments, as shared (a photo stays a photo, not its OCR text).
    static func collectClipboardItems(
        from extensionItems: [NSExtensionItem]
    ) async -> (items: [KaonaClipboardRelay.Item], tooBig: Int) {
        var items: [KaonaClipboardRelay.Item] = []
        var tooBig = 0
        for item in extensionItems {
            let attachments = item.attachments ?? []
            for provider in attachments {
                guard items.count + tooBig < KaonaClipboardRelay.maxItems else { break }
                let types = provider.registeredTypeIdentifiers
                let fileType: String? = types.contains("public.file-url") ? "public.file-url" : types.first { id in
                    guard let t = UTType(id) else { return false }
                    return t.conforms(to: .data) && !t.conforms(to: .text) && !t.conforms(to: .url)
                }
                if let fileType = fileType,
                   let copied = await loadCopiedTempFile(from: provider, typeIdentifier: fileType) {
                    defer { try? FileManager.default.removeItem(at: copied.localURL) }
                    let size = (try? copied.localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if size > KaonaClipboardRelay.maxItemBytes {
                        tooBig += 1
                        continue
                    }
                    guard let data = try? Data(contentsOf: copied.localURL), !data.isEmpty else { continue }
                    let ext = copied.localURL.pathExtension
                    let mime = UTType(filenameExtension: ext)?.preferredMIMEType
                        ?? UTType(fileType)?.preferredMIMEType
                        ?? "application/octet-stream"
                    var name = copied.originalName.isEmpty ? (provider.suggestedName ?? "") : copied.originalName
                    if !name.isEmpty, (name as NSString).pathExtension.isEmpty, !ext.isEmpty {
                        name += ".\(ext)"
                    }
                    items.append(.file(data: data, fileName: name, mimeType: mime))
                    continue
                }
                for typeId in ["public.url", "public.plain-text"] where provider.hasItemConformingToTypeIdentifier(typeId) {
                    if let text = await loadSharedText(from: provider, typeIdentifier: typeId), !text.isEmpty {
                        items.append(.text(text))
                        break
                    }
                }
            }
            if attachments.isEmpty,
               let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                items.append(.text(text))
            }
        }
        return (items, tooBig)
    }
}

// MARK: - SwiftUI Sleek Kaona OS Dark Share Sheet
private struct KaonaShareSheetView: View {
    @ObservedObject var viewModel: KaonaShareViewModel
    let onClose: () -> Void
    let onRetry: () -> Void

    @State private var orbPulse: Bool = false

    private var lang: KaonaUILanguage { viewModel.uiLanguage }
    private var kaonaMint: Color { Color(red: 0.56, green: 0.90, blue: 0.84) }

    var body: some View {
        ZStack {
            ambientBackground

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                if viewModel.phase != .pairing {
                    kaonaClipboardBar
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                }

                Divider()
                    .background(Color.white.opacity(0.09))

                switch viewModel.phase {
                case .analyzing:
                    analyzingView
                case .failed(let message):
                    errorStateView(message: message)
                case .ready:
                    readyContentView
                case .pairing:
                    clipboardPairingView
                }
            }
        }
        .preferredColorScheme(.dark)
        .environment(\.layoutDirection, lang.isRTL ? .rightToLeft : .leftToRight)
    }

    private var ambientBackground: some View {
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.07)
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    Color(red: 0.24, green: 0.62, blue: 0.58).opacity(0.22),
                    Color.clear
                ],
                center: .top,
                startRadius: 12,
                endRadius: 340
            )
            .ignoresSafeArea()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image("OrbSoft")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(KaonaL10n.tr("share.title", lang))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                if !viewModel.engineBadge.isEmpty {
                    Text("\(viewModel.engineBadge) • \(viewModel.elapsedMs) ms")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(kaonaMint.opacity(0.9))
                        .lineLimit(1)
                }
            }

            Spacer()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Color(white: 0.82))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.11)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(KaonaL10n.cancelButton(lang))
        }
    }

    // Kaona Clipboard v1: sends the original attachments to the paired computers.
    private var kaonaClipboardBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: { viewModel.sendToKaonaClipboard() }) {
                HStack(spacing: 8) {
                    if viewModel.clipboardBusy {
                        ProgressView().scaleEffect(0.75).tint(.black)
                    } else {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(KaonaClipboardRelay.t("send_btn", lang))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(Capsule().fill(kaonaMint))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.clipboardBusy)

            if !viewModel.clipboardStatus.isEmpty {
                Text(viewModel.clipboardStatus)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color(white: 0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var clipboardPairingView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 34, weight: .medium))
                .foregroundColor(kaonaMint)
            // La confirmation nomme la nouvelle clé (et l'ancienne qu'elle remplace).
            Text(viewModel.clipboardStatus.isEmpty
                 ? (viewModel.pendingPairingKey.map { KaonaClipboardRelay.pairingConfirmText(forNewKey: $0, lang) }
                    ?? KaonaClipboardRelay.t("pair_confirm", lang))
                 : viewModel.clipboardStatus)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)
            if viewModel.clipboardStatus.isEmpty {
                HStack(spacing: 12) {
                    Button(KaonaClipboardRelay.t("cancel", lang), action: onClose)
                        .buttonStyle(.bordered)
                    Button(KaonaClipboardRelay.t("pair_btn", lang)) { viewModel.confirmClipboardPairing() }
                        .buttonStyle(.borderedProminent)
                        .tint(kaonaMint)
                        .foregroundColor(.black)
                }
            } else {
                Button(action: onClose) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .padding(.horizontal, 22)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
    }

    private var analyzingView: some View {
        VStack(spacing: 18) {
            Spacer()

            ZStack {
                Circle()
                    .fill(kaonaMint.opacity(orbPulse ? 0.24 : 0.08))
                    .frame(width: 104, height: 104)
                    .scaleEffect(orbPulse ? 1.12 : 0.94)

                Image("OrbSoft")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 68, height: 68)
                    .scaleEffect(orbPulse ? 1.05 : 0.97)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                    orbPulse = true
                }
            }

            Text(KaonaL10n.tr("share.analyzing", lang))
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color(white: 0.86))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            ProgressView()
                .tint(kaonaMint)

            Spacer()
        }
    }

    private func errorStateView(message: String) -> some View {
        VStack(spacing: 18) {
            Spacer()

            VStack(spacing: 14) {
                Image(systemName: "waveform.badge.exclamationmark")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundColor(kaonaMint)

                Text(message)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button(action: onRetry) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                            Text("Retry")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(kaonaMint))
                    }
                    .buttonStyle(.plain)

                    Button(action: onClose) {
                        Text(KaonaL10n.finishButton(lang))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.13)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .padding(22)
            .background(Color.white.opacity(0.06))
            .cornerRadius(22)
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
            .padding(.horizontal, 20)

            Spacer()
        }
    }

    private var readyContentView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    // Card 1: KEY SUMMARY
                    summaryCard

                    // Card 2: SUGGESTED REPLY
                    suggestedReplyCard

                    // Card 3: FULL VERBATIM TRANSCRIPT
                    transcriptCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 18)
            }

            // Bottom Pinned CTA: Save to Kaona Notes
            VStack(spacing: 0) {
                Divider()
                    .background(Color.white.opacity(0.09))

                Button(action: {
                    viewModel.saveToKaonaNotes()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: viewModel.didSaveNote ? "checkmark.circle.fill" : "note.text.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                        Text(
                            viewModel.didSaveNote
                                ? KaonaL10n.tr("share.saved", lang)
                                : KaonaL10n.tr("share.save_note", lang)
                        )
                        .font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundColor(viewModel.didSaveNote ? kaonaMint : .black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(viewModel.didSaveNote ? kaonaMint.opacity(0.16) : kaonaMint)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(kaonaMint.opacity(viewModel.didSaveNote ? 0.45 : 0.0), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .background(Color(red: 0.04, green: 0.05, blue: 0.07).opacity(0.96))
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(kaonaMint)
                    Text(KaonaL10n.tr("share.summary", lang))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(kaonaMint)
                }

                Spacer()

                Button(action: {
                    viewModel.copySummaryToClipboard()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.copiedSummary ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(viewModel.copiedSummary ? "✓" : KaonaL10n.tr("share.copy_all", lang))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundColor(viewModel.copiedSummary ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(viewModel.copiedSummary ? kaonaMint : Color.white.opacity(0.12))
                    )
                }
                .buttonStyle(.plain)
            }

            Text(viewModel.summary)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .background(Color.white.opacity(0.065))
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(kaonaMint.opacity(0.24), lineWidth: 1)
        )
    }

    private var suggestedReplyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 0.68, green: 0.84, blue: 1.0))
                    Text(KaonaL10n.tr("share.reply", lang))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 0.68, green: 0.84, blue: 1.0))
                }

                Spacer()

                Button(action: {
                    viewModel.copyReplyToClipboard()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.copiedReply ? "checkmark" : "doc.on.doc.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(viewModel.copiedReply ? "✓" : KaonaL10n.tr("share.copy_reply", lang))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(
                            viewModel.copiedReply
                                ? kaonaMint
                                : Color(red: 0.72, green: 0.88, blue: 1.0)
                        )
                    )
                }
                .buttonStyle(.plain)
            }

            Text(viewModel.suggestedReply)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(Color(white: 0.95))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .background(Color.white.opacity(0.055))
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(white: 0.68))
                    Text(KaonaL10n.tr("share.transcript", lang))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(white: 0.68))
                }

                Spacer()

                Button(action: {
                    viewModel.copyTranscriptToClipboard()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.copiedTranscript ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(viewModel.copiedTranscript ? "✓" : KaonaL10n.tr("sandbox.copy", lang))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundColor(viewModel.copiedTranscript ? .black : Color(white: 0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(viewModel.copiedTranscript ? kaonaMint : Color.white.opacity(0.10))
                    )
                }
                .buttonStyle(.plain)
            }

            ScrollView(.vertical, showsIndicators: true) {
                Text(viewModel.transcript)
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(white: 0.88))
                    .lineSpacing(3.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 72, maxHeight: 190)
        }
        .padding(15)
        .background(Color.black.opacity(0.32))
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }
}

// MARK: - Share Extension Principal UIViewController
public final class ShareViewController: UIViewController {
    private let viewModel = KaonaShareViewModel()
    private var hostingController: UIHostingController<KaonaShareSheetView>?

    public override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1.0)

        let rootView = KaonaShareSheetView(
            viewModel: viewModel,
            onClose: { [weak self] in
                self?.closeExtension()
            },
            onRetry: { [weak self] in
                self?.startExtraction()
            }
        )

        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        self.hostingController = host

        startExtraction()
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        viewModel.cleanupTemporaryFiles()
    }

    private func startExtraction() {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        viewModel.process(extensionItems: items)
    }

    private func closeExtension() {
        viewModel.cleanupTemporaryFiles()
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
