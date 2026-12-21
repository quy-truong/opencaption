import Foundation

struct TranslationLanguages: Decodable {
    let whisper: [String: String]
    let m2m100: [String]
    let nllb: [String]
    let aliases: [String: String]

    static let shared: Self = {
        let url = Bundle.main.resourceURL?.appending(path: "Translation/translation-languages.json")
        guard let url, let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self(whisper: [:], m2m100: [], nllb: [], aliases: [:])
        }
        return catalog
    }()

    func sourceCode(_ source: String, nllb: Bool) -> String {
        if nllb { return aliases[source] ?? source }
        return source == "jw" ? "jv" : source
    }
}

final class OfflineTranslation: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    // One caption worker sends requests serially.
    private var pending = Data()

    private struct Request: Encodable {
        let text: String
        let texts: [String]
        let source: String
        let target: String
        let targetName: String
        let glossary: String
    }

    private struct Reply: Decodable {
        let kind: String
        let text: String
        let outputs: [String]?
    }

    static var recognitionHelperAvailable: Bool {
        let bundled = Bundle.main.resourceURL?.appending(path: "Recognition/OpenCaption.Recognition")
        let override = ProcessInfo.processInfo.environment["OPENCAPTION_RECOGNITION_HELPER"]
            .map { URL(fileURLWithPath: $0) }
        guard let executable = override ?? bundled else { return false }
        return FileManager.default.isExecutableFile(atPath: executable.path)
    }

    init(nllb: Bool = false, recognition: Bool = false) throws {
        let bundled = Bundle.main.resourceURL?
            .appending(path: recognition ? "Recognition/OpenCaption.Recognition" : "Translation/OpenCaption.Translation")
        let override = ProcessInfo.processInfo.environment[recognition ? "OPENCAPTION_RECOGNITION_HELPER" : "OPENCAPTION_TRANSLATION_HELPER"].map { URL(fileURLWithPath: $0) }
        guard let executable = override ?? bundled, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Whisper.Failure(message: "Offline speech or translation helper is missing. Rebuild OpenCaption with scripts/package-macos.sh.")
        }
        process.executableURL = executable
        var arguments = [Whisper.model.deletingLastPathComponent().path]
        if !recognition { arguments.append(nllb ? "nllb" : "m2m100") }
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func prepare(report: @escaping @Sendable (String) async -> Void) async throws {
        try await run {
            while true {
                let reply = try self.readReply()
                if reply.kind == "ready" { return }
                if reply.kind == "progress" { await report(reply.text) }
            }
        }
    }

    func translate(_ texts: [String], source: String, target: String, glossary: String) async throws -> [String] {
        let language = TranslationLanguages.shared.aliases.first { $0.value == target }?.key ?? target
        let targetName = Locale(identifier: "en").localizedString(forLanguageCode: language) ?? language
        return try await run {
            var request = try JSONEncoder().encode(Request(text: "", texts: texts, source: source, target: target,
                                                           targetName: targetName, glossary: glossary))
            request.append(10)
            try self.input.fileHandleForWriting.write(contentsOf: request)
            let reply = try self.readReply()
            guard reply.kind == "batch", let outputs = reply.outputs, outputs.count == texts.count else {
                throw Whisper.Failure(message: "Unexpected offline translation response.")
            }
            return zip(outputs, texts).map { $0.isEmpty ? $1 : $0 }
        }
    }

    func recognize(_ pcm: Data) async throws -> String {
        try await run {
            try self.input.fileHandleForWriting.write(contentsOf: Data((pcm.base64EncodedString() + "\n").utf8))
            let reply = try self.readReply()
            guard reply.kind == "transcript" else { throw Whisper.Failure(message: "Unexpected recognition response.") }
            return reply.text
        }
    }

    private func run<T: Sendable>(_ action: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached { try await action() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { self.stop() }
    }

    private func readReply() throws -> Reply {
        while !pending.contains(10) {
            let bytes = output.fileHandleForReading.availableData
            guard !bytes.isEmpty else { throw Whisper.Failure(message: "Offline translation stopped unexpectedly.") }
            pending.append(bytes)
        }
        let end = pending.firstIndex(of: 10)!
        let reply = try JSONDecoder().decode(Reply.self, from: Data(pending[..<end]))
        pending.removeSubrange(...end)
        if reply.kind == "error" { throw Whisper.Failure(message: reply.text) }
        return reply
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    deinit { stop() }
}
