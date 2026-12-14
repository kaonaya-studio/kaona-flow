// KaonaAudioTap.swift — Zero-Driver Native macOS 13+ System Audio Loopback (ScreenCaptureKit)
// Captures system audio (Zoom, Google Meet, Teams, Discord, Safari/Brave/Chrome) at 16 kHz mono float32le
// and streams raw PCM frames to stdout for Kaona Speech's Conference Mode.
// Excludes Kaona Speech's own process audio so UI sound cues never feed back into the transcript.

import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

@available(macOS 13.0, *)
final class AudioTapOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let stdoutHandle = FileHandle.standardOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .audio, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return }
        let asbd = asbdPtr.pointee
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        if numSamples <= 0 { return }

        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
        )
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let buf = audioBufferList.mBuffers
        guard let rawPtr = buf.mData, buf.mDataByteSize > 0 else { return }

        if (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32 {
            let floatCount = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            if channels == 1 {
                let data = Data(bytes: rawPtr, count: Int(buf.mDataByteSize))
                try? stdoutHandle.write(contentsOf: data)
            } else {
                let ptr = rawPtr.assumingMemoryBound(to: Float.self)
                let frames = floatCount / channels
                var mono = [Float](repeating: 0, count: frames)
                for f in 0..<frames {
                    var acc: Float = 0
                    for c in 0..<channels {
                        acc += ptr[f * channels + c]
                    }
                    mono[f] = acc / Float(channels)
                }
                mono.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress {
                        try? stdoutHandle.write(contentsOf: Data(bytes: base, count: bytes.count))
                    }
                }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fputs("[KaonaAudioTap] Stream stopped: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

@available(macOS 13.0, *)
func runTap() async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first else {
        fputs("[KaonaAudioTap] No display available for SCContentFilter\n", stderr)
        exit(2)
    }
    let excludedApps = content.applications.filter {
        let bid = $0.bundleIdentifier.lowercased()
        return bid.contains("kaonaspeech") || bid.contains("kaona.speech")
    }
    let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

    let config = SCStreamConfiguration()
    config.capturesAudio = true
    config.excludesCurrentProcessAudio = true
    config.sampleRate = 16000
    config.channelCount = 1
    // Minimize video overhead (1x1 @ 1 fps) since only audio output is added
    config.width = 2
    config.height = 2
    config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

    let output = AudioTapOutput()
    let stream = SCStream(filter: filter, configuration: config, delegate: output)
    let queue = DispatchQueue(label: "fr.lucasmoreau.kaonaspeech.audiotap", qos: .userInteractive)
    try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
    try await stream.startCapture()

    let stopSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    signal(SIGTERM, SIG_IGN)
    stopSignal.setEventHandler {
        Task {
            try? await stream.stopCapture()
            exit(0)
        }
    }
    stopSignal.resume()

    let intSignal = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    signal(SIGINT, SIG_IGN)
    intSignal.setEventHandler {
        Task {
            try? await stream.stopCapture()
            exit(0)
        }
    }
    intSignal.resume()

    // Keep running until parent closes stdin or sends SIGTERM
    DispatchQueue.global(qos: .utility).async {
        while getchar() != EOF {}
        Task {
            try? await stream.stopCapture()
            exit(0)
        }
    }

    while true {
        try await Task.sleep(nanoseconds: 3_600_000_000_000)
    }
}

if #available(macOS 13.0, *) {
    Task {
        do {
            try await runTap()
        } catch {
            fputs("[KaonaAudioTap] Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    RunLoop.main.run()
} else {
    fputs("[KaonaAudioTap] Requires macOS 13.0+\n", stderr)
    exit(3)
}
