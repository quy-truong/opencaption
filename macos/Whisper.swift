import AppKit
import AVFoundation

enum Whisper {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    static var executable: URL? {
        let paths = ["/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return paths.map { URL(fileURLWithPath: $0).appendingPathComponent("whisper-cli") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var model: URL {
        URL.applicationSupportDirectory.appending(path: "OpenCaption/ggml-base.bin")
    }

    @MainActor
    static func prepare(report: @escaping @MainActor (DownloadProgress) -> Void) async throws -> URL? {
        guard let executable else {
            throw Failure(message: "Whisper needs whisper-cli. Install it with: brew install whisper.cpp")
        }
        if !FileManager.default.fileExists(atPath: model.path) {
            let alert = NSAlert()
            alert.messageText = "Download the Whisper model?"
            alert.informativeText = "The multilingual Base model uses approximately 142 MiB. Transcription runs locally after installation."
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            let url = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin")!
            report(DownloadProgress(fraction: nil))
            let observer = WhisperDownloadObserver(report: report)
            let (file, response) = try await URLSession.shared.download(from: url, delegate: observer)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure(message: "The Whisper model download failed.")
            }
            try FileManager.default.createDirectory(at: model.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: model)
        }
        return executable
    }

    static func read(_ file: URL, into input: AsyncStream<Data>.Continuation) throws {
        let audio = try AVAudioFile(forReading: file)
        let converter = PlaybackConverter(format: format)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.processingFormat.sampleRate / 10)) else {
            throw Failure(message: "Unable to allocate an audio buffer.")
        }
        while !Task.isCancelled, audio.framePosition < audio.length {
            try audio.read(into: pcm)
            guard pcm.frameLength > 0 else { break }
            if let converted = converter.convert(pcm) { input.yield(samples(converted)) }
        }
    }

    static func samples(_ pcm: AVAudioPCMBuffer) -> Data {
        guard let samples = pcm.int16ChannelData?.pointee else { return Data() }
        return Data(bytes: samples, count: Int(pcm.frameLength) * 2)
    }

    static func containsSpeech(_ pcm: Data) -> Bool {
        pcm.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count & ~1, by: 2).contains {
                abs(Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)))) > 150
            }
        }
    }

    static func sentences(_ text: String) -> [String] {
        let separated = text.replacingOccurrences(of: #"([。！？!?]+|\.(?=\s|$))(?=[^。！？!?])"#,
                                                   with: "$1\n", options: .regularExpression)
        return separated.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func transcribe(_ pcm: Data, executable: URL, model: URL = model, language: String) async throws -> String {
        let task = Task.detached {
            let process = Process()
            let stdin = Pipe()
            let stdout = Pipe()
            process.executableURL = executable
            process.arguments = ["-m", model.path, "-f", "-", "-l", language, "-nt", "-np", "-otxt", "-of", "-"]
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            try process.run()
            do {
                try stdin.fileHandleForWriting.write(contentsOf: wave(pcm))
                try stdin.fileHandleForWriting.close()
            } catch {
                try? stdin.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
                throw error
            }
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw Failure(message: "Whisper could not transcribe the audio. Check the model and whisper-cli installation.")
            }
            return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func wave(_ pcm: Data) -> Data {
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ number: T) {
            var littleEndian = number.littleEndian
            withUnsafeBytes(of: &littleEndian) { wave.append(contentsOf: $0) }
        }
        append(UInt32(36 + pcm.count))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(16_000))
        append(UInt32(32_000))
        append(UInt16(2))
        append(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        append(UInt32(pcm.count))
        wave.append(pcm)
        return wave
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

private final class WhisperDownloadObserver: NSObject, URLSessionDownloadDelegate {
    let report: @MainActor (DownloadProgress) -> Void

    init(report: @escaping @MainActor (DownloadProgress) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let progress = DownloadProgress(
            fraction: total.map { Double(totalBytesWritten) / Double($0) },
            received: totalBytesWritten, total: total
        )
        Task { @MainActor [report] in report(progress) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}
