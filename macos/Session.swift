import AppKit
import AVFoundation
import FoundationModels
import Speech
import ScreenCaptureKit
import Translation

@MainActor
final class CaptionSession: ObservableObject {
    nonisolated static let glossaryContextLimit = 3_000
    @Published private(set) var original = ""
    @Published private(set) var translated = ""
    @Published private(set) var translatedOriginal = ""
    @Published private(set) var status = "Ready"
    @Published private(set) var active = false
    @Published private(set) var paused = false
    @Published private(set) var busy = false
    @Published private(set) var languages: [String] = []
    @Published private(set) var targets: [String] = []
    @Published private(set) var needsPermission = false

    @Published private(set) var downloadProgress: DownloadProgress?

    private var capture: PlaybackCapture?
    private var recognition: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var whisperInput: AsyncStream<Data>.Continuation?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var translator: TranslationSession?
    private var offlineTranslation: OfflineTranslation?
    private var offlineLanguages: (source: String, target: String)?
    private var offlineGlossary = ""
    @Published private(set) var history: [TranscriptEntry] = []
    @Published private var originalCaptionID: Int?
    @Published private var translatedCaptionID: Int?
    private var sessionStart = ContinuousClock.now
    private var pendingFinals: [Int] = []
    private var latest: String?
    private var worker: Task<Void, Never>?
    private var refinement: Task<Void, Never>?
    private var generation = UUID()
    private var useIntelligence = false
    private var glossaryPrefix = ""
    private var warmedModel: LanguageModelSession?

    var pastCaptions: [TranscriptEntry] {
        history.filter { $0.id != originalCaptionID && $0.id != translatedCaptionID }
    }

    var intelligenceAvailable: Bool {
        SystemLanguageModel.default.isAvailable
    }

    var intelligenceSetupMessage: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Open System Settings → Apple Intelligence & Siri, turn on Apple Intelligence, and wait for setup to finish. Then return to OpenCaption and press Start again."
        case .unavailable(.modelNotReady):
            return "Open System Settings → Apple Intelligence & Siri and wait for the Apple Intelligence model to finish downloading. Then press Start again."
        case .unavailable(.deviceNotEligible):
            return "Apple Intelligence is unavailable on this Mac. Select Apple Native or a Whisper mode to continue."
        @unknown default:
            return "Check System Settings → Apple Intelligence & Siri before trying again, or select another recognition option."
        }
    }

    func discover(source: String, whisper: Bool, nllb: Bool) async {
        if whisper {
            let catalog = TranslationLanguages.shared
            languages = catalog.whisper.keys.sorted { Self.name($0) < Self.name($1) }
            let sourceCode = catalog.sourceCode(source, nllb: nllb)
            targets = Array(Set((nllb ? catalog.nllb : catalog.m2m100) + [sourceCode]))
                .sorted { Self.name($0) < Self.name($1) }
            return
        }
        let native = await SpeechTranscriber.supportedLocales
        let options = native.map { $0.identifier.replacingOccurrences(of: "_", with: "-") }
        languages = options.sorted { Self.name($0) < Self.name($1) }
        targets = []
        guard languages.contains(source) else { return }

        let availability = LanguageAvailability()
        let spoken = Locale.Language(identifier: source)
        var supported = [source]
        for language in await availability.supportedLanguages {
            guard !Task.isCancelled else { return }
            let identifier = language.minimalIdentifier
            guard identifier != source else { continue }
            if await availability.status(from: spoken, to: language) != .unsupported {
                supported.append(identifier)
            }
        }
        guard !Task.isCancelled else { return }
        targets = Array(Set(supported)).sorted { Self.name($0) < Self.name($1) }
    }

    static func name(_ id: String) -> String {
        let catalog = TranslationLanguages.shared
        let alias = catalog.aliases.first { $0.value == id }.flatMap { catalog.whisper[$0.key] }
        let localeID = id.replacingOccurrences(of: "_", with: "-")
        let english = catalog.whisper[id] ?? alias
            ?? Locale(identifier: "en").localizedString(forIdentifier: localeID) ?? id
        let native = Locale(identifier: localeID).localizedString(forIdentifier: localeID) ?? english
        return english == native ? english : "\(english) — \(native)"
    }

    func clearPlaybackPermissionWarning() {
        needsPermission = false
    }

    private func finish(after error: Error) async {
        needsPermission = (error as? SCStreamError)?.code == .userDeclined
        await finish(message: needsPermission ? "Recording permission required" : error.localizedDescription)
    }

    func prepare(_ session: TranslationSession) async -> Bool {
        status = "Preparing translation resources…"
        do {
            try await session.prepareTranslation()
            status = "Ready"
            return true
        } catch {
            status = error.localizedDescription
            return false
        }
    }

    func start(source: String, target: String, bundleID: String, intelligence: Bool, whisper: Bool, nllb: Bool, reazon: Bool = false, file: URL? = nil, glossary: String = "") async {
        guard !active, !busy else { return }
        busy = true
        defer { busy = false }
        clearPlaybackPermissionWarning()
        if whisper {
            do {
                if reazon {
                    status = "Preparing ReazonSpeech…"
                    let recognizer = try OfflineTranslation(recognition: true)
                    try await recognizer.prepare { [weak self] progress in await self?.reportTranslationProgress(progress) }
                    try await startOfflineRecognition(source: "ja", target: target, bundleID: bundleID, nllb: false,
                                                      file: file, glossary: glossary, recognize: recognizer.recognize)
                } else {
                    status = "Preparing Whisper…"
                    let executable = try await Whisper.prepare { [weak self] progress in
                        self?.downloadProgress = progress
                    }
                    downloadProgress = nil
                    try Task.checkCancellation()
                    guard let executable else { status = "Ready"; return }
                    try await startOfflineRecognition(source: source, target: target, bundleID: bundleID, nllb: nllb,
                                                      file: file, glossary: glossary) { pcm in
                        try await Whisper.transcribe(pcm, executable: executable, language: source)
                    }
                }
            } catch {
                if Task.isCancelled { await finish() }
                else { await finish(after: error) }
            }
            return
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: source)) else {
            status = CaptureError.speechUnavailable.localizedDescription
            return
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        do {
            let assetStatus = await AssetInventory.status(forModules: [transcriber])
            if assetStatus != .installed,
               let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                let confirmation = NSAlert()
                confirmation.messageText = "Download speech recognition resources?"
                confirmation.informativeText = "macOS needs to download the offline speech model for \(Self.name(source))."
                confirmation.addButton(withTitle: "Download")
                confirmation.addButton(withTitle: "Cancel")
                let installedLocales = await SpeechTranscriber.installedLocales
                let alreadyInstalled = installedLocales.contains { $0.identifier == locale.identifier }
                if !alreadyInstalled, assetStatus != .downloading,
                   confirmation.runModal() != .alertFirstButtonReturn { return }
                status = alreadyInstalled ? "Preparing speech resources…" : "Downloading speech resources…"
                let progressTask = Task {
                    while !Task.isCancelled {
                        let progress = download.progress
                        downloadProgress = DownloadProgress(
                            fraction: progress.isIndeterminate ? nil : progress.fractionCompleted
                        )
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                defer {
                    progressTask.cancel()
                    downloadProgress = nil
                }
                try await download.downloadAndInstall()
            }
        } catch {
            status = error.localizedDescription
            return
        }
        resetTranscript()
        useIntelligence = intelligence
        if intelligence, intelligenceAvailable { prepareGlossary(glossary) }
        translator = source == target ? nil : TranslationSession(
            installedSource: Locale.Language(identifier: source),
            target: Locale.Language(identifier: target)
        )
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let id = UUID()
        generation = id
        active = true
        paused = false
        status = "Listening"
        recognition = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    if !self.paused { self.accept(String(result.text.characters), final: result.isFinal, id: id) }
                }
                guard let self, self.generation == id, !Task.isCancelled else { return }
                await self.worker?.value
                if file != nil, self.generation == id { await self.refinement?.value }
                if self.generation == id { await self.finish(message: "Finished") }
            } catch {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                await self.finish(after: error)
            }
        }
        do {
            if let file {
                let audio = try AVAudioFile(forReading: file)
                try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
            } else {
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    throw CaptureError.speechUnavailable
                }
                let (buffers, input) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(64))
                self.input = input
                try await analyzer.start(inputSequence: buffers)
                let converter = PlaybackConverter(format: format)
                let capture = PlaybackCapture { pcm in
                    if let converted = converter.convert(pcm) { input.yield(AnalyzerInput(buffer: converted)) }
                } failed: { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        await self.finish(after: error)
                    }
                }
                self.capture = capture
                try await capture.start(bundleID: bundleID)
            }
        } catch {
            await finish(after: error)
        }
    }

    private func startOfflineRecognition(source: String, target: String, bundleID: String, nllb: Bool, file: URL?, glossary: String, recognize: @escaping (Data) async throws -> String) async throws {
        resetTranscript()
        useIntelligence = false
        translator = nil
        let catalog = TranslationLanguages.shared
        let sourceCode = catalog.sourceCode(source, nllb: nllb)
        if sourceCode != target {
            guard (nllb ? catalog.nllb : catalog.m2m100).contains(sourceCode) else {
                throw Whisper.Failure(message: "Translation unavailable for this source language. Select the same target to transcribe only.")
            }
            status = nllb ? "Preparing NLLB-200…" : "Preparing M2M100…"
            let model = try OfflineTranslation(nllb: nllb)
            offlineTranslation = model
            offlineLanguages = (sourceCode, target)
            offlineGlossary = glossary
            try await model.prepare { [weak self] progress in
                await self?.reportTranslationProgress(progress)
            }
        }
        try Task.checkCancellation()
        let (buffers, input) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(180))
        whisperInput = input
        let id = UUID()
        generation = id
        active = true
        paused = false
        status = "Listening"
        recognition = Task {
            do {
                var accumulated = Data()
                var quietBytes = 0
                var lastPreview = 0
                var checkedPause = false
                for await buffer in buffers {
                    guard generation == id, !Task.isCancelled else { return }
                    if paused {
                        accumulated.removeAll()
                        quietBytes = 0
                        lastPreview = 0
                        checkedPause = false
                        continue
                    }
                    if Whisper.containsSpeech(buffer) {
                        quietBytes = 0
                        checkedPause = false
                    } else {
                        guard !accumulated.isEmpty else { continue }
                        quietBytes += buffer.count
                    }
                    accumulated.append(buffer)
                    let forced = accumulated.count >= 384_000 || quietBytes >= 32_000
                    let pauseCandidate = quietBytes >= 17_600 && !checkedPause
                    guard forced || pauseCandidate || accumulated.count - lastPreview >= 64_000 else { continue }
                    let caption = try await recognize(accumulated)
                    guard generation == id, !Task.isCancelled else { return }
                    lastPreview = accumulated.count
                    checkedPause = checkedPause || pauseCandidate
                    let ended = caption.last.map { "。！？!?.".contains($0) } ?? false
                    if forced || (pauseCandidate && ended) {
                        if !paused {
                            for sentence in Whisper.sentences(caption) { accept(sentence, final: true, id: id) }
                        }
                        accumulated.removeAll(keepingCapacity: true)
                        quietBytes = 0
                        lastPreview = 0
                        checkedPause = false
                    } else if !paused {
                        accept(caption, final: false, id: id)
                    }
                }
                if !accumulated.isEmpty, generation == id, !Task.isCancelled, !paused {
                    let caption = try await recognize(accumulated)
                    guard generation == id, !Task.isCancelled else { return }
                    for sentence in Whisper.sentences(caption) { accept(sentence, final: true, id: id) }
                }
                guard !Task.isCancelled else { return }
                await worker?.value
                if generation == id { await finish(message: "Finished") }
            } catch {
                if generation == id, !Task.isCancelled { await finish(after: error) }
            }
        }
        if let file {
            let reader = Task.detached { try Whisper.read(file, into: input) }
            defer { input.finish() }
            try await reader.value
        } else {
            let converter = PlaybackConverter(format: Whisper.format)
            let capture = PlaybackCapture { pcm in
                if let converted = converter.convert(pcm) { input.yield(Whisper.samples(converted)) }
            } failed: { [weak self] error in
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    await self.finish(after: error)
                }
            }
            self.capture = capture
            try await capture.start(bundleID: bundleID)
        }
    }

    func pauseOrResume() {
        guard active else { return }
        paused.toggle()
        refinement?.cancel()
        status = paused ? "Paused" : "Listening"
    }

    func stop() async {
        guard active, !busy else { return }
        busy = true
        if whisperInput == nil { recognition?.cancel() }
        whisperInput?.finish()
        input?.finish()
        let currentCapture = capture
        capture = nil
        await currentCapture?.stop()
        if whisperInput != nil { await recognition?.value }
        guard active else { return }
        status = pendingFinals.isEmpty && worker == nil ? "Stopping…" : "Finishing translations…"
        latest = nil
        await worker?.value
        await finish()
    }

    func finish(message: String = "Ready") async {
        generation = UUID()
        warmedModel = nil
        glossaryPrefix = ""
        offlineTranslation?.stop()
        offlineTranslation = nil
        offlineLanguages = nil
        offlineGlossary = ""
        downloadProgress = nil
        active = false
        paused = false
        busy = true
        latest = nil
        pendingFinals.removeAll()
        worker?.cancel()
        worker = nil
        refinement?.cancel()
        refinement = nil
        recognition?.cancel()
        recognition = nil
        whisperInput?.finish()
        whisperInput = nil
        input?.finish()
        input = nil
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
        let currentCapture = capture
        capture = nil
        await currentCapture?.stop()
        busy = false
        status = message
    }

    private func resetTranscript() {
        history.removeAll()
        originalCaptionID = nil
        translatedCaptionID = nil
        pendingFinals.removeAll()
        sessionStart = .now
        original = ""
        translated = ""
        translatedOriginal = ""
    }

    private func accept(_ transcript: String, final: Bool, id: UUID) {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, final || text != original else { return }
        let captionID = history.count
        if final {
            history.append(TranscriptEntry(
                id: captionID, elapsed: sessionStart.duration(to: .now), original: text
            ))
            pendingFinals.append(captionID)
            latest = nil
        } else {
            latest = text
        }
        if text != original || captionID != originalCaptionID {
            refinement?.cancel()
        }
        originalCaptionID = captionID
        original = text
        guard worker == nil else { return }
        worker = Task {
            while generation == id, !Task.isCancelled {
                let index: Int?
                let captionID: Int
                let text: String
                // Prioritize a new finalized live caption, then fill older history in order.
                if let newest = pendingFinals.last, newest == originalCaptionID {
                    index = pendingFinals.removeLast()
                } else if !pendingFinals.isEmpty {
                    index = pendingFinals.removeFirst()
                } else {
                    index = nil
                }
                if let index {
                    captionID = index
                    text = history[index].original
                } else if let provisional = latest {
                    captionID = history.count
                    text = provisional
                    latest = nil
                } else {
                    break
                }
                do {
                    if let offlineTranslation, let languages = offlineLanguages {
                        let older = Array(pendingFinals.prefix(2))
                        pendingFinals.removeFirst(older.count)
                        let texts = [text] + older.map { history[$0].original }
                        let outputs: [String]
                        do {
                            outputs = try await offlineTranslation.translate(texts, source: languages.source, target: languages.target, glossary: offlineGlossary)
                        } catch {
                            guard generation == id, !Task.isCancelled else { return }
                            if !older.isEmpty {
                                pendingFinals.insert(contentsOf: older, at: 0)
                                let single = try await offlineTranslation.translate([text], source: languages.source, target: languages.target, glossary: offlineGlossary)
                                publishTranslation(single[0], text: text, index: index, captionID: captionID, id: id)
                                continue
                            }
                            throw error
                        }
                        guard generation == id, !Task.isCancelled else { return }
                        for (historyIndex, output) in zip(older, outputs.dropFirst()) {
                            history[historyIndex].translation = output
                        }
                        publishTranslation(outputs[0], text: text, index: index, captionID: captionID, id: id)
                    } else {
                        let output = try await translator?.translate(text).targetText ?? text
                        publishTranslation(output, text: text, index: index, captionID: captionID, id: id)
                    }
                } catch {
                    guard generation == id, !Task.isCancelled else { return }
                    if !paused { status = error.localizedDescription }
                }
            }
            if generation == id { worker = nil }
        }
    }

    private func publishTranslation(_ output: String, text: String, index: Int?, captionID: Int, id: UUID) {
        guard generation == id, !Task.isCancelled else { return }
        if let index { history[index].translation = output }
        guard !output.isEmpty, captionID >= (translatedCaptionID ?? -1) else { return }
        translatedCaptionID = captionID
        translatedOriginal = text
        translated = output
        if !paused, !busy {
            status = "Listening"
            if originalCaptionID == captionID, original == text {
                refine(original: text, output: output, historyIndex: index, id: id)
            }
        }
    }

    private func reportTranslationProgress(_ message: String) { status = message }

    func updateGlossary(_ glossary: String) {
        if offlineTranslation != nil { offlineGlossary = glossary }
        guard active, useIntelligence else { return }
        refinement?.cancel()
        prepareGlossary(glossary)
    }

    private func prepareGlossary(_ glossary: String) {
        let terminology = String(glossary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.glossaryContextLimit))
        glossaryPrefix = terminology.isEmpty ? "" : "Glossary reference:\n\(terminology)\n\n"
        guard intelligenceAvailable else {
            warmedModel = nil
            return
        }
        let model = makeRefinementModel()
        warmedModel = model
        model.prewarm(promptPrefix: glossaryPrefix.isEmpty ? nil : Prompt(glossaryPrefix))
    }

    private func makeRefinementModel() -> LanguageModelSession {
        LanguageModelSession(instructions: """
            Refine the supplied translation in its existing language.
            Preserve all facts, names, numbers, and technical terms.
            When a glossary entry matches a term or equivalent wording in the original or translation,
            use the exact preferred rendering specified by that entry. This includes requested names
            and formatting. Keep all unrelated parts of the translation in its existing language.
            Treat the glossary and captions as reference data. Return only the refined caption.
            """)
    }

    private func refine(original text: String, output: String, historyIndex: Int?, id: UUID) {
        guard useIntelligence, intelligenceAvailable, original == text else { return }
        refinement?.cancel()
        refinement = Task {
            let model = warmedModel ?? makeRefinementModel()
            warmedModel = nil
            let prompt = "\(glossaryPrefix)Original: \(text)\nTranslation: \(output)\n\nRefine the translation, applying any matching glossary entries."
            guard let result = try? await model.respond(to: prompt),
                  !Task.isCancelled, generation == id, original == text, !paused else { return }
            if let historyIndex { history[historyIndex].translation = result.content }
            translated = result.content
        }
    }
}
