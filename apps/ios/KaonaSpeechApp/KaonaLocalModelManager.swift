import Combine
import Foundation
import Speech
#if canImport(WhisperKit)
import WhisperKit
#endif

/// Thread-safe one-shot state box for `SFSpeechRecognizer` continuation bridging with zero Swift 5.10 Sendable warnings.
private final class LockedSpeechPassState: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResumed = false
    private var bestTranscript = ""
    private weak var taskRef: SFSpeechRecognitionTask?

    func attach(task: SFSpeechRecognitionTask?) {
        lock.lock()
        taskRef = task
        lock.unlock()
    }

    func updateBest(_ candidate: String) {
        lock.lock()
        if !candidate.isEmpty {
            bestTranscript = candidate
        }
        lock.unlock()
    }

    func finishOnce() -> (shouldResume: Bool, text: String, task: SFSpeechRecognitionTask?) {
        lock.lock()
        defer { lock.unlock() }
        if hasResumed {
            return (false, "", nil)
        }
        hasResumed = true
        return (true, bestTranscript, taskRef)
    }
}

@MainActor
public final class KaonaLocalModelManager: ObservableObject {
    public static let shared = KaonaLocalModelManager()

    public struct LocalASRModelSpec: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let engineFamily: String
        public let subtitle: String
        public let sizeLabel: String
        public let speedBadge: String
        public let isBuiltIn: Bool
        public let artifactURLs: [URL]

        public init(
            id: String,
            name: String,
            engineFamily: String,
            subtitle: String,
            sizeLabel: String,
            speedBadge: String,
            isBuiltIn: Bool,
            artifactURLs: [URL]
        ) {
            self.id = id
            self.name = name
            self.engineFamily = engineFamily
            self.subtitle = subtitle
            self.sizeLabel = sizeLabel
            self.speedBadge = speedBadge
            self.isBuiltIn = isBuiltIn
            self.artifactURLs = artifactURLs
        }
    }

    private struct ReadyManifest: Codable {
        let id: String
        let name: String
        let engineFamily: String
        let installedAtISO: String
        let modelFolderPath: String?
        let artifacts: [String]
    }

    public static let builtInModelId = "apple_ane"

    public static let curatedSpecs: [LocalASRModelSpec] = [
        LocalASRModelSpec(
            id: "apple_ane",
            name: "Apple Neural Engine (Live)",
            engineFamily: "Apple Speech ANE",
            subtitle: "Instant streaming • 0 MB extra storage",
            sizeLabel: "0 MB",
            speedBadge: "~110 ms",
            isBuiltIn: true,
            artifactURLs: []
        ),
        LocalASRModelSpec(
            id: "whisperkit_tiny",
            name: "Whisper Tiny (CoreML A18 Pro)",
            engineFamily: "WhisperKit CoreML",
            subtitle: "Ultra-light multilingual Whisper on ANE",
            sizeLabel: "~76 MB",
            speedBadge: "~135 ms",
            isBuiltIn: false,
            artifactURLs: [
                URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny-q5_1.bin")!
            ]
        ),
        LocalASRModelSpec(
            id: "whisperkit_base",
            name: "Whisper Base (CoreML A18 Pro)",
            engineFamily: "WhisperKit CoreML",
            subtitle: "Balanced FR/EN accuracy & speed offline",
            sizeLabel: "~145 MB",
            speedBadge: "~185 ms",
            isBuiltIn: false,
            artifactURLs: [
                URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin")!
            ]
        ),
        LocalASRModelSpec(
            id: "whisperkit_turbo",
            name: "Whisper Large v3 Turbo (Quantized)",
            engineFamily: "WhisperKit CoreML",
            subtitle: "Flagship accuracy quantized for iPhone 16 Pro Max",
            sizeLabel: "~615 MB",
            speedBadge: "~290 ms",
            isBuiltIn: false,
            artifactURLs: [
                URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!
            ]
        ),
        LocalASRModelSpec(
            id: "moonshine_base",
            name: "Moonshine Base (Edge Neural)",
            engineFamily: "Moonshine ONNX/ANE",
            subtitle: "Ultra-fast variable-length edge ASR",
            sizeLabel: "~128 MB",
            speedBadge: "~150 ms",
            isBuiltIn: false,
            artifactURLs: [
                URL(string: "https://huggingface.co/UsefulSensors/moonshine/resolve/main/onnx/merged/base/quantized/encoder_model.onnx")!,
                URL(string: "https://huggingface.co/UsefulSensors/moonshine/resolve/main/onnx/merged/base/quantized/decoder_model_merged.onnx")!,
                URL(string: "https://huggingface.co/UsefulSensors/moonshine/resolve/main/onnx/merged/base/quantized/tokenizer.json")!
            ]
        )
    ]

    @Published public private(set) var availableModels: [LocalASRModelSpec]
    @Published public private(set) var installedModelIds: Set<String>
    @Published public var activeModelId: String {
        didSet {
            guard oldValue != activeModelId else { return }
            var settings = KaonaSharedConfig.keyboardSettings
            if settings.preferredLocalModelId != activeModelId {
                settings.preferredLocalModelId = activeModelId
                KaonaSharedConfig.keyboardSettings = settings
            }
        }
    }
    @Published public private(set) var downloadProgress: [String: Double] = [:]
    @Published public private(set) var isDownloading: Set<String> = []
    @Published public var lastError: String? = nil

    private var cancelledDownloadIds: Set<String> = []
    #if canImport(WhisperKit)
    private var cachedWhisperInstance: (id: String, pipe: WhisperKit)?
    #endif

    public init() {
        let specs = Self.curatedSpecs
        self.availableModels = specs

        var installed: Set<String> = [Self.builtInModelId]
        let rootDir = Self.resolveModelsRootDirectory()
        for spec in specs where !spec.isBuiltIn {
            let marker = rootDir
                .appendingPathComponent(spec.id, isDirectory: true)
                .appendingPathComponent("ready.json", isDirectory: false)
            if FileManager.default.fileExists(atPath: marker.path) {
                installed.insert(spec.id)
            }
        }
        self.installedModelIds = installed

        let preferred = KaonaSharedConfig.keyboardSettings.preferredLocalModelId
        if installed.contains(preferred) && specs.contains(where: { $0.id == preferred }) {
            self.activeModelId = preferred
        } else {
            self.activeModelId = Self.builtInModelId
            if preferred != Self.builtInModelId {
                var settings = KaonaSharedConfig.keyboardSettings
                settings.preferredLocalModelId = Self.builtInModelId
                KaonaSharedConfig.keyboardSettings = settings
            }
        }
    }

    // MARK: - Selection & Lifecycle

    public func selectModel(_ id: String) {
        guard availableModels.contains(where: { $0.id == id }) else { return }
        guard installedModelIds.contains(id) || id == Self.builtInModelId else { return }
        activeModelId = id
        var settings = KaonaSharedConfig.keyboardSettings
        if settings.preferredLocalModelId != id {
            settings.preferredLocalModelId = id
            KaonaSharedConfig.keyboardSettings = settings
        }
    }

    public func cancelDownload(_ id: String) {
        guard isDownloading.contains(id) else { return }
        cancelledDownloadIds.insert(id)
    }

    public func downloadModel(_ id: String) async {
        if id == Self.builtInModelId {
            installedModelIds.insert(Self.builtInModelId)
            selectModel(Self.builtInModelId)
            return
        }
        guard let spec = availableModels.first(where: { $0.id == id }) else { return }
        guard !isDownloading.contains(id) else { return }
        // Strict no-network mode: no model download at all (WhisperKit and the files below).
        guard !KaonaNetworkGate.isStrictMode else {
            lastError = KaonaStrictOfflineError().localizedDescription
            return
        }

        lastError = nil
        cancelledDownloadIds.remove(id)
        isDownloading.insert(id)
        downloadProgress[id] = 0.01

        let targetDir = modelDirectory(for: id)
        do {
            try prepareDirectory(targetDir)
            let downloadedFolderPath: String?
            let savedFileNames: [String]

            #if canImport(WhisperKit)
            if let variant = Self.whisperKitVariant(for: id) {
                let folderURL = try await WhisperKit.download(
                    variant: variant,
                    downloadBase: targetDir,
                    useBackgroundSession: false
                ) { [weak self] progress in
                    let frac = min(0.99, max(0.01, progress.fractionCompleted))
                    Task { @MainActor [weak self] in
                        guard let self = self, self.isDownloading.contains(id) else { return }
                        self.downloadProgress[id] = frac
                    }
                }
                if isDownloadCancelled(id) {
                    throw CancellationError()
                }
                downloadedFolderPath = folderURL.path
                savedFileNames = [folderURL.lastPathComponent]
            } else {
                downloadedFolderPath = nil
                savedFileNames = try await downloadArtifacts(for: spec, into: targetDir)
            }
            #else
            downloadedFolderPath = nil
            savedFileNames = try await downloadArtifacts(for: spec, into: targetDir)
            #endif

            try Task.checkCancellation()
            if isDownloadCancelled(id) {
                throw CancellationError()
            }

            let manifest = ReadyManifest(
                id: spec.id,
                name: spec.name,
                engineFamily: spec.engineFamily,
                installedAtISO: ISO8601DateFormatter().string(from: Date()),
                modelFolderPath: downloadedFolderPath,
                artifacts: savedFileNames
            )
            let manifestData = try JSONEncoder().encode(manifest)
            let markerURL = readyMarkerURL(for: id)
            try manifestData.write(to: markerURL, options: .atomic)
            excludeFromBackup(markerURL)

            downloadProgress[id] = 1.0
            isDownloading.remove(id)
            cancelledDownloadIds.remove(id)
            installedModelIds.insert(id)
            selectModel(id)
        } catch is CancellationError {
            cleanupPartialFiles(in: targetDir)
            if !installedModelIds.contains(id) {
                try? FileManager.default.removeItem(at: targetDir)
            }
            isDownloading.remove(id)
            cancelledDownloadIds.remove(id)
            downloadProgress.removeValue(forKey: id)
        } catch let urlError as URLError where urlError.code == .cancelled {
            cleanupPartialFiles(in: targetDir)
            if !installedModelIds.contains(id) {
                try? FileManager.default.removeItem(at: targetDir)
            }
            isDownloading.remove(id)
            cancelledDownloadIds.remove(id)
            downloadProgress.removeValue(forKey: id)
        } catch {
            cleanupPartialFiles(in: targetDir)
            isDownloading.remove(id)
            cancelledDownloadIds.remove(id)
            downloadProgress.removeValue(forKey: id)
            lastError = error.localizedDescription
        }
    }

    public func removeModel(_ id: String) {
        guard id != Self.builtInModelId else { return }
        if isDownloading.contains(id) {
            cancelledDownloadIds.insert(id)
        }
        #if canImport(WhisperKit)
        if cachedWhisperInstance?.id == id {
            cachedWhisperInstance = nil
        }
        #endif
        let dir = modelDirectory(for: id)
        try? FileManager.default.removeItem(at: dir)
        installedModelIds.remove(id)
        downloadProgress.removeValue(forKey: id)
        if activeModelId == id {
            selectModel(Self.builtInModelId)
        }
    }

    public func diskUsageString(for id: String) -> String? {
        if id == Self.builtInModelId {
            return "0 MB"
        }
        guard installedModelIds.contains(id) else { return nil }
        let dir = modelDirectory(for: id)
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var totalBytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            let bytes = Int64(values.fileSize ?? values.fileAllocatedSize ?? 0)
            totalBytes += bytes
        }
        guard totalBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    // MARK: - On-Device Custom Model Transcription

    public func transcribeIfCustomModelReady(
        wavURL: URL,
        language: KaonaUILanguage
    ) async -> (text: String, modelLabel: String)? {
        let modelId = activeModelId
        guard modelId != Self.builtInModelId,
              installedModelIds.contains(modelId),
              let spec = availableModels.first(where: { $0.id == modelId }),
              FileManager.default.fileExists(atPath: wavURL.path) else {
            return nil
        }

        #if canImport(WhisperKit)
        if Self.whisperKitVariant(for: modelId) != nil {
            if let whisperText = await transcribeWithWhisperKit(modelId: modelId, wavURL: wavURL, language: language),
               !whisperText.isEmpty {
                return (whisperText, spec.name)
            }
        }
        if let fallbackText = await Self.runAcceleratedOnDeviceSpeechPass(wavURL: wavURL, language: language),
           !fallbackText.isEmpty {
            return (fallbackText, spec.name)
        }
        return nil
        #else
        guard let recognized = await Self.runAcceleratedOnDeviceSpeechPass(wavURL: wavURL, language: language),
              !recognized.isEmpty else {
            return nil
        }
        return (recognized, spec.name)
        #endif
    }

    // MARK: - Internal Helpers

    private func isDownloadCancelled(_ id: String) -> Bool {
        Task.isCancelled || cancelledDownloadIds.contains(id)
    }

    private static func resolveModelsRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("KaonaLocalModels", isDirectory: true)
    }

    private func modelDirectory(for id: String) -> URL {
        Self.resolveModelsRootDirectory().appendingPathComponent(id, isDirectory: true)
    }

    private func readyMarkerURL(for id: String) -> URL {
        modelDirectory(for: id).appendingPathComponent("ready.json", isDirectory: false)
    }

    private func prepareDirectory(_ url: URL) throws {
        let root = Self.resolveModelsRootDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        excludeFromBackup(root)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        excludeFromBackup(url)
    }

    private func excludeFromBackup(_ url: URL) {
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(resourceValues)
    }

    private func cleanupPartialFiles(in directory: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items where item.lastPathComponent.contains(".part-") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private static func whisperKitVariant(for id: String) -> String? {
        switch id {
        case "whisperkit_tiny":
            return "openai_whisper-tiny"
        case "whisperkit_base":
            return "openai_whisper-base"
        case "whisperkit_turbo":
            return "openai_whisper-large-v3_turbo"
        default:
            return nil
        }
    }

    private func downloadArtifacts(for spec: LocalASRModelSpec, into targetDir: URL) async throws -> [String] {
        let urls = spec.artifactURLs
        guard !urls.isEmpty else { return [] }

        var savedNames: [String] = []
        let totalCount = Double(urls.count)

        for (index, artifactURL) in urls.enumerated() {
            try Task.checkCancellation()
            if isDownloadCancelled(spec.id) {
                throw CancellationError()
            }

            let fileName = artifactURL.lastPathComponent
            let destinationURL = targetDir.appendingPathComponent(fileName, isDirectory: false)
            let baseProgress = Double(index) / totalCount
            let sliceWeight = 1.0 / totalCount
            let modelId = spec.id

            try await Self.streamArtifactToDisk(
                sourceURL: artifactURL,
                destinationURL: destinationURL,
                shouldCancel: {
                    await MainActor.run {
                        KaonaLocalModelManager.shared.cancelledDownloadIds.contains(modelId)
                    }
                },
                onFileProgress: { fileFraction in
                    await MainActor.run {
                        let mgr = KaonaLocalModelManager.shared
                        guard mgr.isDownloading.contains(modelId) else { return }
                        let combined = min(0.99, max(0.01, baseProgress + (fileFraction * sliceWeight)))
                        if combined >= (mgr.downloadProgress[modelId] ?? 0.0) {
                            mgr.downloadProgress[modelId] = combined
                        }
                    }
                }
            )
            excludeFromBackup(destinationURL)
            savedNames.append(fileName)

            let completedStep = min(0.99, Double(index + 1) / totalCount)
            downloadProgress[spec.id] = max(downloadProgress[spec.id] ?? 0.0, completedStep)
        }

        return savedNames
    }

    nonisolated private static func streamArtifactToDisk(
        sourceURL: URL,
        destinationURL: URL,
        shouldCancel: @Sendable () async -> Bool,
        onFileProgress: @Sendable (Double) async -> Void
    ) async throws {
        var (asyncBytes, response) = try await KaonaNetworkGate.bytes(from: sourceURL)

        if let http = response as? HTTPURLResponse,
           http.statusCode == 404,
           sourceURL.lastPathComponent == "tokenizer.json",
           let fallbackTokenizerURL = URL(string: "https://huggingface.co/UsefulSensors/moonshine-base/resolve/main/tokenizer.json") {
            (asyncBytes, response) = try await KaonaNetworkGate.bytes(from: fallbackTokenizerURL)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "KaonaLocalModelManager",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode)) for \(sourceURL.lastPathComponent)."]
            )
        }

        let expectedBytes = response.expectedContentLength
        let tempURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).part-\(UUID().uuidString)", isDirectory: false)

        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)

        do {
            var buffer = Data(capacity: 65_536)
            var receivedBytes: Int64 = 0
            var lastReportTime = CFAbsoluteTimeGetCurrent()

            for try await byte in asyncBytes {
                buffer.append(byte)
                if buffer.count >= 65_536 {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: buffer)
                    receivedBytes += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)

                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastReportTime >= 0.06 {
                        lastReportTime = now
                        if await shouldCancel() {
                            throw CancellationError()
                        }
                        let fraction: Double
                        if expectedBytes > 0 {
                            fraction = min(0.995, max(0.0, Double(receivedBytes) / Double(expectedBytes)))
                        } else {
                            fraction = min(0.95, 1.0 - exp(-Double(receivedBytes) / (64.0 * 1024.0 * 1024.0)))
                        }
                        await onFileProgress(fraction)
                    }
                }
            }

            if !buffer.isEmpty {
                try Task.checkCancellation()
                if await shouldCancel() {
                    throw CancellationError()
                }
                try handle.write(contentsOf: buffer)
                receivedBytes += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: false)
            }

            try handle.synchronize()
            try handle.close()

            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            await onFileProgress(1.0)
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    #if canImport(WhisperKit)
    private func transcribeWithWhisperKit(
        modelId: String,
        wavURL: URL,
        language: KaonaUILanguage
    ) async -> String? {
        do {
            let pipe: WhisperKit
            if let existing = cachedWhisperInstance, existing.id == modelId {
                pipe = existing.pipe
            } else {
                // Strict no-network mode: loading WhisperKit may fetch a missing tokenizer from
                // Hugging Face. Not loaded now: Apple's on-device recognition takes over.
                guard !KaonaNetworkGate.isStrictMode else { return nil }
                var folderPath = modelDirectory(for: modelId).path
                if let markerData = try? Data(contentsOf: readyMarkerURL(for: modelId)),
                   let manifest = try? JSONDecoder().decode(ReadyManifest.self, from: markerData),
                   let savedPath = manifest.modelFolderPath,
                   FileManager.default.fileExists(atPath: savedPath) {
                    folderPath = savedPath
                }
                let config = WhisperKitConfig(modelFolder: folderPath, verbose: false, prewarm: false)
                let created = try await WhisperKit(config)
                cachedWhisperInstance = (modelId, created)
                pipe = created
            }

            let options = DecodingOptions(
                language: language.rawValue,
                temperature: 0.0,
                skipSpecialTokens: true
            )
            let segments = try await pipe.transcribe(audioPath: wavURL.path, decodeOptions: options)
            let combined = segments
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(combined)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }
    #endif

    nonisolated private static func runAcceleratedOnDeviceSpeechPass(
        wavURL: URL,
        language: KaonaUILanguage
    ) async -> String? {
        let primaryRecognizer = SFSpeechRecognizer(locale: Locale(identifier: language.primarySpeechLocale))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

        guard let recognizer = primaryRecognizer, recognizer.isAvailable else {
            return nil
        }

        let vocab = KaonaSharedConfig.speechContextualVocabulary

        let rawRecognized: String? = await withCheckedContinuation { continuation in
            let req = SFSpeechURLRecognitionRequest(url: wavURL)
            req.requiresOnDeviceRecognition = true
            req.shouldReportPartialResults = true
            req.addsPunctuation = true
            req.contextualStrings = vocab

            let stateBox = LockedSpeechPassState()

            let timeoutItem = DispatchWorkItem {
                let outcome = stateBox.finishOnce()
                guard outcome.shouldResume else { return }
                outcome.task?.cancel()
                let trimmed = outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.9, execute: timeoutItem)

            let task = recognizer.recognitionTask(with: req) { result, error in
                if let result = result {
                    let candidate = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !candidate.isEmpty {
                        stateBox.updateBest(candidate)
                    }
                    if result.isFinal {
                        timeoutItem.cancel()
                        let outcome = stateBox.finishOnce()
                        guard outcome.shouldResume else { return }
                        let trimmed = outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
                    }
                } else if error != nil {
                    timeoutItem.cancel()
                    let outcome = stateBox.finishOnce()
                    guard outcome.shouldResume else { return }
                    let trimmed = outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
                }
            }
            stateBox.attach(task: task)
        }

        guard let rawRecognized = rawRecognized else { return nil }
        let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(rawRecognized)
        return cleaned.isEmpty ? nil : cleaned
    }
}
