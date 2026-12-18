import AVFoundation
import ScreenCaptureKit
import Speech

final class PlaybackCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let receive: (AVAudioPCMBuffer) -> Void
    private let failed: (Error) -> Void
    private let queue = DispatchQueue(label: "org.opencaption.playback")
    private var stream: SCStream?

    init(receive: @escaping (AVAudioPCMBuffer) -> Void, failed: @escaping (Error) -> Void) {
        self.receive = receive
        self.failed = failed
    }

    func start(bundleID: String) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let filter: SCContentFilter
        if bundleID == "all" {
            filter = SCContentFilter(display: display, excludingWindows: [])
        } else {
            let apps = content.applications.filter { $0.bundleIdentifier == bundleID }
            guard !apps.isEmpty else { throw CaptureError.noApp }
            filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        }

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.channelCount = 1
        configuration.sampleRate = 16_000
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        guard let description = sampleBuffer.formatDescription,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: basic),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleBuffer.numSamples))
        else { return }
        pcm.frameLength = pcm.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(pcm.frameLength), into: pcm.mutableAudioBufferList
        ) == noErr else { return }
        receive(pcm)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        failed(error)
    }
}

enum CaptureError: LocalizedError {
    case noDisplay, noApp, speechUnavailable

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No display is available for playback capture."
        case .noApp: return "The selected app is unavailable. Open it and try again."
        case .speechUnavailable: return "Offline recognition is unavailable for this language."
        }
    }
}

/// Owned by the serial playback callback queue.
final class PlaybackConverter {
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(format: AVAudioFormat) { self.format = format }

    func convert(_ pcm: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if pcm.format == format { return pcm }
        if converter?.inputFormat != pcm.format {
            converter = AVAudioConverter(from: pcm.format, to: format)
        }
        let capacity = AVAudioFrameCount(ceil(Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate)) + 32
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var pending = true
        let status = converter.convert(to: output, error: nil) { _, state in
            defer { pending = false }
            state.pointee = pending ? .haveData : .noDataNow
            return pending ? pcm : nil
        }
        return status != .error && output.frameLength > 0 ? output : nil
    }
}
