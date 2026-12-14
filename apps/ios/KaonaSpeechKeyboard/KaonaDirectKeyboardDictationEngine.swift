import AVFoundation
import Foundation
import os
import Speech
import UIKit
import WebKit

/// Direct in-keyboard voice dictation (`KaonaSpeechKeyboard.appex`): records and transcribes without
/// `KaonaSpeechApp` running at all, so the Dictate key never has to switch apps.
///
/// iOS refuses `AVAudioSession` recording inside a keyboard extension (the extension has no entitlement
/// to record audio), so the microphone is opened through `getUserMedia` in a hidden `WKWebView`: WebKit's
/// media process does the capture under Kaona Flow's own microphone permission (iOS 26+, Full Access).
/// The page streams 16-bit PCM back to native code, which keeps a bounded 16 kHz copy for Whisper and
/// feeds Apple Speech for live partials when it is already authorized.
/// The capture web view and its page script are adapted from Hex's iPhone keyboard
/// (github.com/anomalyco/hex, `ios/HEXKeyboard/KeyboardLocalDictation.swift`), used under the MIT License:
///
///   Copyright (c) 2026 Christopher Langton
///
///   Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
///   associated documentation files (the "Software"), to deal in the Software without restriction,
///   including without limitation the rights to use, copy, modify, merge, publish, distribute,
///   sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
///   furnished to do so, subject to the following conditions:
///
///   The above copyright notice and this permission notice shall be included in all copies or
///   substantial portions of the Software.
///
///   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
///   NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
///   NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
///   DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
///   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
///
/// Starting is asynchronous: `start` only says whether a capture could be requested. Audio is flowing
/// once `onCaptureStarted` fires; `onStartFailed` fires instead when it never does, with the reason, so
/// the coordinator can fall back to opening the app.
@MainActor
public final class KaonaDirectKeyboardDictationEngine {
    public enum StartResult {
        /// The capture was requested: `onCaptureStarted` or `onStartFailed` follows.
        case starting
        /// Nothing was started; the reason says why (old iOS, no Full Access, microphone denied, memory).
        case unavailable(String)
    }

    private enum Phase {
        case idle
        case starting
        case recording
    }

    public var onSpectrumBars: (([Double]) -> Void)?
    public var onLivePartial: ((String) -> Void)?
    /// The microphone is open and audio is arriving.
    public var onCaptureStarted: (() -> Void)?
    /// The capture never started (WebKit refused the microphone, timeout, web process ended).
    public var onStartFailed: ((String) -> Void)?
    /// The capture ended by itself mid-recording (web process ended, went silent, or hit the length cap):
    /// the coordinator should finalize with what was heard.
    public var onCaptureEndedUnexpectedly: ((String) -> Void)?

    /// Memory left below the keyboard's jetsam limit that a first dictation needs (web view + page +
    /// WebKit's first use), and what later ones need once the web view exists.
    private static let firstStartHeadroomBytes = 18 * 1_048_576
    private static let restartHeadroomBytes = 12 * 1_048_576
    private static let startTimeoutSeconds: TimeInterval = 5.0
    private static let silenceTimeoutSeconds: TimeInterval = 4.0
    private static let maxSamples16k: Int = 16_000 * 120 // 120 s hard cap (~3.7 MB RAM)

    private var phase: Phase = .idle
    private var capture: KaonaKeyboardWebCapture?
    private var generation: Int = 0
    private var startWatchdog: Task<Void, Never>?
    private var silenceWatchdog: Task<Void, Never>?

    private var captureSampleRate: Double = 48_000
    private var captureFormat: AVAudioFormat?
    private var converter16k: AVAudioConverter?
    private var format16k: AVAudioFormat?
    private var pcmSamples16k: [Int16] = []
    private var peakObservedLevel: Double = 0
    private var lastAudioAt: CFTimeInterval = 0
    private var lastSpectrumEmitTime: CFTimeInterval = 0

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestPartialText: String = ""
    private var pendingLanguage: KaonaUILanguage = .fr
    private var didReportUnexpectedEnd = false
    /// What the last `stopAndFinalize` did, step by step: the reason behind an empty result.
    public private(set) var lastFinalizeReport: String = ""
    /// The microphone the page opened and its sample rate, for diagnostics.
    public private(set) var lastCaptureDescription: String = ""

    public init() {}

    public var isRunning: Bool {
        if case .idle = phase { return false }
        return true
    }

    /// In-keyboard capture needs WebKit's getUserMedia inside a keyboard extension: iOS 26 or later.
    public static var isSupportedOnThisOS: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    public func start(
        in hostView: UIView?,
        hasFullAccess: Bool,
        language: KaonaUILanguage,
        useBluetoothHFP: Bool
    ) -> StartResult {
        guard Self.isSupportedOnThisOS else { return .unavailable("ios_below_26") }
        // Strict no-network mode: no in-keyboard capture web view at all; the app dictates on the
        // device instead (the coordinator opens it).
        guard !KaonaNetworkGate.isStrictMode else { return .unavailable("strict_offline_mode") }
        guard hasFullAccess else { return .unavailable("no_full_access") }
        guard let hostView = hostView else { return .unavailable("no_host_view") }
        if AVAudioApplication.shared.recordPermission == .denied {
            return .unavailable("mic_permission_denied")
        }
        guard !isRunning else { return .starting }

        let headroom = os_proc_available_memory()
        let needed = capture == nil ? Self.firstStartHeadroomBytes : Self.restartHeadroomBytes
        if headroom != 0 && headroom < needed {
            return .unavailable("low_memory_\(headroom / 1_048_576)MB")
        }

        generation += 1
        let gen = generation
        resetBuffers()
        pendingLanguage = language
        phase = .starting

        let web = capture ?? KaonaKeyboardWebCapture(host: hostView)
        capture = web
        web.onEvent = { [weak self] event in
            self?.handle(event, generation: gen)
        }
        if !useBluetoothHFP {
            Self.preferBuiltInMicrophoneRoute()
        }
        web.start(preferBuiltIn: !useBluetoothHFP)

        startWatchdog?.cancel()
        startWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.startTimeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self = self, self.generation == gen else { return }
            if case .starting = self.phase {
                self.failStart("timeout: microphone not opened after \(Int(Self.startTimeoutSeconds)) s")
            }
        }
        return .starting
    }

    /// Route hint only (the session is never activated here, which iOS would refuse): keeps a car or
    /// headset from switching to call audio when the page asks for the iPhone's own microphone.
    private static func preferBuiltInMicrophoneRoute() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker]
        )
        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }
    }

    private func handle(_ event: KaonaKeyboardWebCapture.Event, generation gen: Int) {
        if case .processTerminated = event {
            // Whatever it was doing, this web view is gone: the next start makes a new one.
            let ended = capture
            capture = nil
            Task { @MainActor in ended?.tearDown() }
            guard gen == generation else { return }
            if case .starting = phase {
                failStart("web process ended")
            } else if case .recording = phase {
                reportUnexpectedEnd("web process ended")
            }
            return
        }
        guard gen == generation else {
            // A superseded start that got its microphone anyway: close it.
            if case .started = event { capture?.stop() }
            return
        }
        switch event {
        case .loaded:
            break
        case .started(let sampleRate, let device):
            guard case .starting = phase else {
                capture?.stop()
                return
            }
            lastCaptureDescription = "\(Int(sampleRate))Hz \(device)"
            startWatchdog?.cancel()
            startWatchdog = nil
            beginRecording(sampleRate: sampleRate, generation: gen)
        case .samples(let data, let peak):
            guard case .recording = phase else { return }
            ingest(data, peak: peak)
        case .stopped:
            break
        case .failed(let message):
            if case .starting = phase {
                failStart("web: \(message)")
            } else if case .recording = phase {
                reportUnexpectedEnd("web: \(message)")
            }
        case .processTerminated:
            break
        }
    }

    /// Told once per recording: audio keeps arriving until the coordinator's finalize runs.
    private func reportUnexpectedEnd(_ reason: String) {
        guard !didReportUnexpectedEnd else { return }
        didReportUnexpectedEnd = true
        onCaptureEndedUnexpectedly?(reason)
    }

    private func failStart(_ reason: String) {
        startWatchdog?.cancel()
        startWatchdog = nil
        capture?.stop()
        teardownSpeech()
        phase = .idle
        generation += 1
        onStartFailed?(reason)
    }

    private func beginRecording(sampleRate: Double, generation gen: Int) {
        let rate = sampleRate >= 8_000 ? sampleRate : 48_000
        captureSampleRate = rate
        captureFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        format16k = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        if let from = captureFormat, let to = format16k {
            converter16k = AVAudioConverter(from: from, to: to)
        }
        lastAudioAt = CACurrentMediaTime()
        phase = .recording
        prepareSpeechIfAuthorized(language: pendingLanguage)
        onCaptureStarted?()

        // A capture that goes quiet (WebKit stops delivering buffers) finishes with what it heard.
        silenceWatchdog?.cancel()
        silenceWatchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self = self, self.generation == gen else { return }
                guard case .recording = self.phase else { return }
                if CACurrentMediaTime() - self.lastAudioAt > Self.silenceTimeoutSeconds {
                    self.reportUnexpectedEnd("no audio buffers for \(Int(Self.silenceTimeoutSeconds)) s")
                    return
                }
            }
        }
    }

    /// Live partials come from Apple Speech only when the app already has the authorization: a keyboard
    /// can't show the prompt. Without it the dictation still works, transcribed by Whisper at the end.
    private func prepareSpeechIfAuthorized(language: KaonaUILanguage) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        let localeId = (language == .fr) ? "fr-FR" : language.textCheckerLocale.replacingOccurrences(of: "_", with: "-")
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: localeId)) ?? SFSpeechRecognizer(locale: Locale(identifier: "fr-FR")),
              rec.isAvailable else { return }

        let req = SFSpeechAudioBufferRecognitionRequest()
        // Strict no-network mode: on-device only, or no live partials (start() already refuses in
        // strict mode; this covers a switch made while the keyboard is open).
        guard KaonaNetworkGate.applyRecognitionPolicy(to: req, recognizer: rec) else { return }
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        var vocab = KaonaSharedConfig.builtInContextualVocabulary
        for entry in KaonaSharedConfig.customDictionary.prefix(120) {
            let target = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty && !vocab.contains(target) {
                vocab.append(target)
            }
        }
        req.contextualStrings = vocab

        speechRecognizer = rec
        recognitionRequest = req
        let gen = generation
        recognitionTask = rec.recognitionTask(with: req) { [weak self] result, _ in
            guard let result = result else { return }
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self = self, self.generation == gen else { return }
                guard case .recording = self.phase else { return }
                self.latestPartialText = text
                self.onLivePartial?(text)
            }
        }
    }

    private func ingest(_ data: Data, peak: Double) {
        let frameCount = data.count / 2
        guard frameCount > 0, let fmt = captureFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frameCount)),
              let floats = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        var sumSq: Double = 0
        data.withUnsafeBytes { raw in
            for i in 0..<frameCount {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                let f = Float(sample) / 32_768.0
                floats[i] = f
                sumSq += Double(f) * Double(f)
            }
        }
        let rms = sqrt(sumSq / Double(frameCount))
        lastAudioAt = CACurrentMediaTime()
        if peak > peakObservedLevel { peakObservedLevel = peak }
        if rms > peakObservedLevel { peakObservedLevel = rms }

        recognitionRequest?.append(buffer)
        appendDownsampled(buffer, frameCount: frameCount)

        if lastAudioAt - lastSpectrumEmitTime >= 0.055 {
            lastSpectrumEmitTime = lastAudioAt
            let norm = min(1.0, max(0.08, rms * 11.5))
            var bars = [Double](repeating: 0.09, count: 16)
            for b in 0..<16 {
                let wave = sin(Double(b) * 0.55 + lastAudioAt * 7.5) * 0.25 + 0.75
                bars[b] = min(1.0, max(0.08, norm * wave))
            }
            onSpectrumBars?(bars)
        }
    }

    private func appendDownsampled(_ buffer: AVAudioPCMBuffer, frameCount: Int) {
        guard pcmSamples16k.count < Self.maxSamples16k else {
            reportUnexpectedEnd("max dictation length reached")
            return
        }
        guard let conv = converter16k, let fmt16 = format16k else { return }
        let ratio = 16_000.0 / captureSampleRate
        let outCap = AVAudioFrameCount(max(64, Int(Double(frameCount) * ratio) + 32))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: fmt16, frameCapacity: outCap) else { return }
        var consumed = false
        var err: NSError?
        conv.convert(to: outBuf, error: &err) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        let nOut = Int(outBuf.frameLength)
        guard nOut > 0, let int16Ptr = outBuf.int16ChannelData?[0] else { return }
        let remaining = Self.maxSamples16k - pcmSamples16k.count
        pcmSamples16k.append(contentsOf: UnsafeBufferPointer(start: int16Ptr, count: min(nOut, remaining)))
    }

    public func stopAndFinalize(
        beforeText: String,
        afterText: String?,
        insertRawOnly: Bool,
        language: KaonaUILanguage
    ) async -> String {
        guard case .recording = phase else {
            // Stopped before the microphone opened: nothing was heard.
            stopInternal()
            lastFinalizeReport = "stopped before the microphone opened"
            return ""
        }
        let partialSnapshot = latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pcmSnapshot = pcmSamples16k
        let peak = peakObservedLevel
        stopInternal()

        let speechStatus: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speechStatus = "authorized"
        case .denied: speechStatus = "denied"
        case .restricted: speechStatus = "restricted"
        case .notDetermined: speechStatus = "notDetermined"
        @unknown default: speechStatus = "unknown"
        }
        var report: [String] = [
            String(format: "audio=%.1fs", Double(pcmSnapshot.count) / 16_000.0),
            String(format: "peak=%.3f", peak),
            "speech=\(speechStatus)",
            "partial=\(partialSnapshot.count)c"
        ]
        defer { lastFinalizeReport = report.joined(separator: " ") }

        func formatted(_ raw: String) -> String {
            KaonaSharedConfig.applyLocalKaonaRules(rawText: raw, beforeText: beforeText, afterText: afterText)
        }

        // "Insert raw": the instant escape hatch, what Apple Speech already heard.
        if insertRawOnly, !partialSnapshot.isEmpty {
            report.append("used=apple_partial_raw")
            return formatted(partialSnapshot)
        }

        // Same order as the app's own pipeline for the engines a keyboard can reach: verbatim Whisper
        // first (Groq, then the PC engine), Apple Speech's text last.
        if pcmSnapshot.count >= 4_800, peak >= 0.004 {
            let trimmed = KaonaSharedConfig.trimLeadingAndTrailingSilence(pcmSnapshot, sampleRate: 16_000)
            let samples = trimmed.count >= 2_400 ? trimmed : pcmSnapshot
            let wavData = Self.encodeWAV16kMono(samples: samples)

            let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if groqKey.isEmpty {
                report.append("groq=no_key")
            } else {
                let (transcript, status) = await Self.transcribeWithGroqWhisper(wavData: wavData, apiKey: groqKey, lang: language)
                report.append("groq=\(status)")
                if let transcript = transcript {
                    let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(transcript)
                    if !cleaned.isEmpty {
                        report.append("used=groq")
                        return formatted(cleaned)
                    }
                }
            }

            let engineBase = KaonaSharedConfig.engineBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if engineBase.isEmpty {
                report.append("pc=not_paired")
            } else if let url = URL(string: "\(engineBase)/api/mobile/transcribe") {
                let (transcript, status) = await Self.transcribeWithPCEngine(wavData: wavData, url: url, lang: language)
                report.append("pc=\(status)")
                if let transcript = transcript {
                    let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(transcript)
                    if !cleaned.isEmpty {
                        report.append("used=pc")
                        return formatted(cleaned)
                    }
                }
            }
        } else {
            report.append("whisper=skipped_too_short_or_silent")
        }

        if !partialSnapshot.isEmpty {
            report.append("used=apple_partial")
            return formatted(partialSnapshot)
        }
        report.append("used=none")
        return ""
    }

    public func cancel() {
        stopInternal()
    }

    /// Drops the idle web view (memory warning): the next dictation makes a new one.
    public func releaseIdleResources() {
        guard !isRunning, let idle = capture else { return }
        capture = nil
        idle.tearDown()
    }

    private func stopInternal() {
        generation += 1
        startWatchdog?.cancel()
        startWatchdog = nil
        silenceWatchdog?.cancel()
        silenceWatchdog = nil
        if isRunning {
            capture?.stop()
        }
        phase = .idle
        teardownSpeech()
        resetBuffers()
    }

    private func teardownSpeech() {
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        speechRecognizer = nil
    }

    private func resetBuffers() {
        pcmSamples16k.removeAll(keepingCapacity: false)
        peakObservedLevel = 0
        latestPartialText = ""
        lastSpectrumEmitTime = 0
        converter16k = nil
        didReportUnexpectedEnd = false
    }

    private static func encodeWAV16kMono(samples: [Int16]) -> Data {
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = UInt32(36 + dataSize)
        var wav = Data(capacity: 44 + Int(dataSize))
        wav.append("RIFF".data(using: .ascii)!)
        var cs = chunkSize.littleEndian
        wav.append(Data(bytes: &cs, count: 4))
        wav.append("WAVEfmt ".data(using: .ascii)!)
        var sub1: UInt32 = UInt32(16).littleEndian
        wav.append(Data(bytes: &sub1, count: 4))
        var audioFmt: UInt16 = UInt16(1).littleEndian
        wav.append(Data(bytes: &audioFmt, count: 2))
        var numCh: UInt16 = UInt16(1).littleEndian
        wav.append(Data(bytes: &numCh, count: 2))
        var sr: UInt32 = UInt32(16_000).littleEndian
        wav.append(Data(bytes: &sr, count: 4))
        var byteRate: UInt32 = UInt32(32_000).littleEndian
        wav.append(Data(bytes: &byteRate, count: 4))
        var blockAlign: UInt16 = UInt16(2).littleEndian
        wav.append(Data(bytes: &blockAlign, count: 2))
        var bitsPerSample: UInt16 = UInt16(16).littleEndian
        wav.append(Data(bytes: &bitsPerSample, count: 2))
        wav.append("data".data(using: .ascii)!)
        var ds = dataSize.littleEndian
        wav.append(Data(bytes: &ds, count: 4))
        samples.withUnsafeBytes { rawBuf in
            wav.append(rawBuf.bindMemory(to: UInt8.self))
        }
        return wav
    }

    private static func transcribeWithGroqWhisper(
        wavData: Data,
        apiKey: String,
        lang: KaonaUILanguage
    ) async -> (String?, String) {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return (nil, "bad_url") }
        let boundary = "KaonaKB-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", "whisper-large-v3-turbo")
        appendField("response_format", "json")
        if lang == .fr {
            appendField("language", "fr")
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, resp) = try await KaonaNetworkGate.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return (nil, "no_http_response") }
            guard (200...299).contains(http.statusCode) else { return (nil, "http_\(http.statusCode)") }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["text"] as? String else {
                return (nil, "bad_json")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed, trimmed.isEmpty ? "ok_empty" : "ok")
        } catch {
            return (nil, "error_\((error as NSError).code)")
        }
    }

    private static func transcribeWithPCEngine(
        wavData: Data,
        url: URL,
        lang: KaonaUILanguage
    ) async -> (String?, String) {
        let b64 = wavData.base64EncodedString()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 6.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Same fields as the app's own calls to the PC engine (`engine/main.py`, mobile transcribe).
        let payload: [String: Any] = [
            "audio_wav_base64": b64,
            "raw_text": "",
            "app_name": "Kaona Keyboard (iPhone)",
            "language": lang == .fr ? "fr" : "auto"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        let nonce = KaonaGatewaySigner.sign(&req, path: "/api/mobile/transcribe")

        do {
            let (data, resp) = try await KaonaNetworkGate.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return (nil, "no_http_response") }
            // Appareil révoqué sur le PC ou ancien appairage (v3) : appairage local oublié.
            if KaonaGatewaySigner.handlePairingRejection(resp, data: data) != nil {
                return (nil, "pairing_revoked")
            }
            guard (200...299).contains(http.statusCode) else { return (nil, "http_\(http.statusCode)") }
            // Réponse non authentifiée : aucun texte inséré.
            guard KaonaGatewaySigner.verifyResponse(resp, data: data, nonce: nonce) else {
                return (nil, "bad_response_signature")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (nil, "bad_json")
            }
            // Verbatim first, as the app does for dictations: the PC's polish never rewrites the message.
            for key in ["raw_text", "polished_text", "final_text"] {
                if let value = (json[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    return (value, "ok")
                }
            }
            return (nil, "ok_empty")
        } catch {
            return (nil, "error_\((error as NSError).code)")
        }
    }
}

/// The hidden web view whose page opens the microphone with `getUserMedia` and posts 16-bit mono PCM
/// back through a script message handler. It must sit in the keyboard's view hierarchy to capture.
@MainActor
private final class KaonaKeyboardWebCapture: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    enum Event {
        case loaded
        case started(sampleRate: Double, device: String)
        case samples(Data, peak: Double)
        case stopped
        case failed(String)
        case processTerminated
    }

    var onEvent: ((Event) -> Void)?
    private let webView: WKWebView
    private var isLoaded = false
    private var startWhenLoaded = false
    private var preferBuiltIn = true
    private static let handlerName = "kaona"

    init(host: UIView) {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        super.init()
        configuration.userContentController.add(KaonaWeakScriptMessageHandler(self), name: Self.handlerName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.alpha = 0.02
        host.addSubview(webView)
        // Strict no-network mode: the page is never loaded (the engine's start() refuses first; this
        // is the second lock). Without a loaded page the start times out and the app takes over.
        guard !KaonaNetworkGate.isStrictMode else { return }
        // getUserMedia needs a secure origin: an https base URL gives the inline page one.
        webView.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard.kaonaspeech.local/"))
    }

    func start(preferBuiltIn: Bool) {
        self.preferBuiltIn = preferBuiltIn
        guard isLoaded else {
            startWhenLoaded = true
            return
        }
        webView.evaluateJavaScript("kaonaStart(\(preferBuiltIn ? "true" : "false"))", completionHandler: nil)
    }

    func stop() {
        startWhenLoaded = false
        guard isLoaded else { return }
        webView.evaluateJavaScript("kaonaStop()", completionHandler: nil)
    }

    func tearDown() {
        onEvent = nil
        startWhenLoaded = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        webView.removeFromSuperview()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        onEvent?(.loaded)
        if startWhenLoaded {
            startWhenLoaded = false
            start(preferBuiltIn: preferBuiltIn)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onEvent?(.failed("page load: \(error.localizedDescription)"))
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoaded = false
        onEvent?(.processTerminated)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "started":
            onEvent?(.started(
                sampleRate: (body["rate"] as? Double) ?? 48_000,
                device: (body["device"] as? String) ?? "unknown"
            ))
        case "pcm":
            guard let encoded = body["data"] as? String, let data = Data(base64Encoded: encoded) else { return }
            onEvent?(.samples(data, peak: (body["peak"] as? Double) ?? 0))
        case "stopped":
            onEvent?(.stopped)
        case "error":
            onEvent?(.failed((body["message"] as? String) ?? "unknown"))
        default:
            break
        }
    }

    /// Each start takes a generation number: a stop while it still waits for the microphone makes it
    /// stale, and a stale start releases what it opened instead of leaving the microphone on.
    private static let page = """
    <!doctype html><meta charset="utf-8"><script>
    let ctx = null, stream = null, source = null, node = null, running = false, generation = 0;
    const post = (m) => window.webkit.messageHandlers.kaona.postMessage(m);
    function release(s, c) {
      try { if (s) s.getTracks().forEach((t) => t.stop()); } catch (e) {}
      try { if (c) c.close(); } catch (e) {}
    }
    const constraints = { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false };
    async function kaonaStart(preferBuiltIn) {
      if (running) return;
      running = true;
      const mine = ++generation;
      let s = null, c = null;
      try {
        s = await navigator.mediaDevices.getUserMedia({ audio: constraints });
        if (mine !== generation) { release(s, null); return; }
        if (preferBuiltIn) {
          // Device labels are only readable once the microphone is allowed.
          const inputs = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === "audioinput");
          if (mine !== generation) { release(s, null); return; }
          const builtIn = inputs.find((d) => /iphone|ipad|built-in/i.test(d.label));
          const current = s.getAudioTracks()[0].getSettings().deviceId;
          if (builtIn && builtIn.deviceId && builtIn.deviceId !== current) {
            release(s, null);
            s = await navigator.mediaDevices.getUserMedia({ audio: Object.assign({ deviceId: { exact: builtIn.deviceId } }, constraints) });
            if (mine !== generation) { release(s, null); return; }
          }
        }
        c = new (window.AudioContext || window.webkitAudioContext)();
        await c.resume();
        if (mine !== generation) { release(s, c); return; }
        stream = s;
        ctx = c;
        source = ctx.createMediaStreamSource(stream);
        node = ctx.createScriptProcessor(4096, 1, 1);
        node.onaudioprocess = (event) => {
          if (!running) return;
          const input = event.inputBuffer.getChannelData(0);
          const pcm = new Int16Array(input.length);
          let peak = 0;
          for (let i = 0; i < input.length; i++) {
            const v = Math.max(-1, Math.min(1, input[i]));
            const a = Math.abs(v);
            if (a > peak) peak = a;
            pcm[i] = v < 0 ? v * 0x8000 : v * 0x7fff;
          }
          const bytes = new Uint8Array(pcm.buffer);
          let binary = "";
          for (let i = 0; i < bytes.length; i += 0x2000) {
            binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x2000));
          }
          post({ type: "pcm", data: btoa(binary), peak: peak });
        };
        source.connect(node);
        node.connect(ctx.destination);
        post({ type: "started", rate: ctx.sampleRate, device: stream.getAudioTracks()[0].label || "" });
      } catch (error) {
        if (mine !== generation) { release(s, c); return; }
        running = false;
        if (s !== stream) release(s, c);
        post({ type: "error", message: (error && (error.name + ": " + error.message)) || String(error) });
      }
    }
    async function kaonaStop() {
      generation++;
      const wasRunning = running;
      running = false;
      try { if (node) node.disconnect(); if (source) source.disconnect(); } catch (e) {}
      release(stream, ctx);
      ctx = stream = source = node = null;
      if (wasRunning) post({ type: "stopped" });
    }
    </script>
    """
}

/// `WKUserContentController` retains its handlers: this keeps the capture from being retained forever.
private final class KaonaWeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
