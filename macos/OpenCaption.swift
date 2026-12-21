import AppKit
import Speech
import SwiftUI
import Translation
import UniformTypeIdentifiers

@main
struct OpenCaption: App {
    var body: some Scene {
        Window("OpenCaption", id: "caption") {
            CaptionView().preferredColorScheme(.dark)
        }
        .defaultSize(width: 1040, height: 620)
        .windowResizability(.contentMinSize)
    }
}

struct CaptionView: View {
    @StateObject private var session = CaptionSession()
    @AppStorage("sourceLanguage") private var source = "ja-JP"
    @AppStorage("targetLanguage") private var target = "en"
    @AppStorage("audioSource") private var audioSource = "com.microsoft.teams2"
    @AppStorage("whisperSource") private var whisperSource = "ja"
    @AppStorage("whisperTarget") private var whisperTarget = "en"
    @AppStorage("nllbTarget") private var nllbTarget = "eng_Latn"
    @AppStorage("recognition") private var recognition = ""
    private static let intelligencePreset = "Apple Native + Apple Intelligence"
    @AppStorage("bilingual") private var bilingual = true
    @AppStorage("pinned") private var pinned = false
    @AppStorage("fontSize") private var fontSize = 34.0
    @AppStorage("backgroundOpacity") private var opacity = 0.8
    @State private var configuration: TranslationSession.Configuration?
    @State private var file: URL?
    @State private var working = false
    @State private var startTask: Task<Void, Never>?
    @State private var intelligenceSetupMessage = ""
    @State private var showingIntelligenceSetup = false
    @StateObject private var glossaries = GlossaryLibrary()
    @State private var showingGlossary = false
    @State private var settings = false
    @State private var importing = false
    @State private var window: NSWindow?
    @State private var historyExpanded = true
    @State private var followsHistoryEnd = true
    @State private var historyPosition = ScrollPosition(edge: .bottom)
    @State private var exportError: String?

    private static let m2m100Preset = "Whisper + M2M100"
    private static let nllbPreset = "Whisper + NLLB-200"
    private static let reazonPreset = "ReazonSpeech + M2M100"
    private var usesReazon: Bool { recognition == Self.reazonPreset }
    private var usesNllb: Bool { recognition == Self.nllbPreset }
    private var usesWhisper: Bool { usesReazon || usesNllb || recognition == Self.m2m100Preset || recognition == "Whisper Local" }
    private var selectedSource: String { usesReazon ? "ja" : usesWhisper ? whisperSource : source }
    private var selectedTarget: String { usesNllb ? nllbTarget : usesWhisper ? whisperTarget : target }

    private var applications: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil &&
            $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    private var captionHeight: CGFloat { ceil(fontSize * 4.3) + 28 }

    private var compactContentHeight: CGFloat {
        captionHeight + 130
            + (file == nil ? 0 : 30)
            + (session.downloadProgress == nil ? 0 : 40)
            + (session.needsPermission ? 50 : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if historyExpanded {
                    Text("Conversation history").font(.headline)
                }
                Spacer()
                Button(action: toggleHistory) {
                    toolbarIcon(historyExpanded ? "chevron.down" : "chevron.up")
                }
                .help(historyExpanded ? "Collapse history" : "Expand history")
                .accessibilityLabel(historyExpanded ? "Collapse history" : "Expand history")
                Button(action: saveTranscript) {
                    toolbarIcon("square.and.arrow.down")
                }
                .help("Save transcript as text")
                .accessibilityLabel("Save transcript as text")
                .disabled(session.history.isEmpty)
                Toggle(isOn: $pinned) { toolbarIcon("pin") }
                    .toggleStyle(.button).help("Always on top")
                if recognition != "Apple Native" {
                    Button { showingGlossary = true } label: { toolbarIcon("book.closed") }
                        .help("Glossary")
                        .accessibilityLabel("Glossary")
                }
                Button { settings.toggle() } label: { toolbarIcon("gearshape") }
                    .help("Settings")
                    .popover(isPresented: $settings) {
                        VStack(alignment: .leading) {
                            settingsSlider("Caption size", value: $fontSize, range: 18...56)
                            settingsSlider("Background opacity", value: $opacity, range: 0.55...1)
                            Button("Reset appearance") { fontSize = 34; opacity = 0.8; pinned = false }
                            Button("Open recorded audio…") { importing = true; settings = false }
                                .disabled(session.active || working)
                        }.padding().frame(width: 290).background(Color(white: 0.14))
                    }
            }
            .fixedSize(horizontal: false, vertical: true)
            if historyExpanded {
                historyList
                Divider()
            } else {
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                let visibleOriginal = session.translated.isEmpty ? session.original : session.translatedOriginal
                if bilingual, !visibleOriginal.isEmpty {
                    Text(visibleOriginal).font(.system(size: fontSize * 0.66)).foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(session.translated.isEmpty
                     ? (session.original.isEmpty ? "OpenCaption is ready when you are." : "Waiting for translation…")
                     : session.translated)
                    .font(.system(size: fontSize, weight: .semibold))
                    .lineLimit(2)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: captionHeight)
            .clipped()
            Divider()
            if let download = session.downloadProgress {
                ProgressView(value: download.fraction, total: 1) {
                    Text(download.description)
                }
            }
            if session.needsPermission {
                HStack {
                    Text("Allow screen and system audio recording for OpenCaption. If it’s already enabled, quit and reopen the app.")
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            HStack(alignment: .center, spacing: 14) {
                Group {
                    labeled(file == nil ? "Audio source" : "Recorded audio") {
                        Picker("Audio source", selection: $audioSource) {
                            Text("Microsoft Teams").tag("com.microsoft.teams2")
                            Text("All system audio").tag("all")
                            ForEach(applications, id: \.processIdentifier) { app in
                                if let identifier = app.bundleIdentifier, identifier != "com.microsoft.teams2" {
                                    Text(app.localizedName ?? identifier).tag(identifier)
                                }
                            }
                        }.labelsHidden()
                    }
                    labeled("Recognition") {
                        Picker("Recognition", selection: $recognition) {
                            Text("Apple Native").tag("Apple Native")
                            Text("Apple Intelligence").tag(Self.intelligencePreset)
                            Text(Self.m2m100Preset).tag(Self.m2m100Preset)
                                Text(Self.reazonPreset).tag(Self.reazonPreset)
                        }.labelsHidden()
                    }
                    labeled("Language") {
                        HStack(spacing: 5) {
                            languagePicker("Source", selection: usesReazon ? .constant("ja") : usesWhisper ? $whisperSource : $source, options: usesReazon ? ["ja"] : session.languages)
                                    .disabled(usesReazon)
                            Image(systemName: "arrow.right")
                            languagePicker("Target", selection: usesNllb ? $nllbTarget : usesWhisper ? $whisperTarget : $target, options: session.targets)
                        }
                    }
                }.disabled(session.active || working || session.busy)
                labeled("Bilingual") {
                    Toggle("Bilingual", isOn: $bilingual)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Bilingual")
                }
                Spacer(minLength: 0)
                sessionControls
            }
            .fixedSize(horizontal: false, vertical: true)
            if let file {
                HStack {
                    Text(file.lastPathComponent)
                    Button("Use playback instead") { self.file = nil }.disabled(session.active || working)
                }.font(.caption)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: compactContentHeight + (historyExpanded ? 54 : 0), alignment: .topLeading)
        .background(Color(white: 0.10).opacity(opacity))
        .background(WindowAccess { window in
            self.window = window
            window.level = pinned ? .floating : .normal
            window.isOpaque = false
            window.backgroundColor = .clear
        })
        .onAppear {
            if recognition == "Whisper Local" || usesNllb { recognition = Self.m2m100Preset }
        }
        .onChange(of: pinned) { _, on in window?.level = on ? .floating : .normal }
        .onChange(of: audioSource) { _, _ in session.clearPlaybackPermissionWarning() }
        .task {
            guard recognition.isEmpty else { return }
            if session.intelligenceAvailable {
                recognition = Self.intelligencePreset
            } else if OfflineTranslation.recognitionHelperAvailable {
                recognition = Self.reazonPreset
            } else if await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: source)) != nil {
                recognition = "Apple Native"
            } else {
                recognition = Self.m2m100Preset
            }
        }
        .task(id: [recognition, selectedSource]) { await session.discover(source: selectedSource, whisper: usesWhisper, nllb: usesNllb) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) {
            if case let .success(url) = $0 { file = url }
        }
        .sheet(isPresented: $showingGlossary) {
            GlossaryFilesView(library: glossaries)
        }
        .onChange(of: glossaries.activeText) { _, text in
            session.updateGlossary(text)
        }
        .alert("Apple Intelligence is unavailable", isPresented: $showingIntelligenceSetup) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(intelligenceSetupMessage)
        }
        .alert("Could not save transcript", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .translationTask(configuration) { translator in
            let ready = await session.prepare(translator)
            if ready { await startSession() }
            configuration = nil
            working = false
        }
    }

    private var sessionControls: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(session.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(session.status)
            HStack(spacing: 12) {
                if session.active {
                    Button(session.paused ? "Resume" : "Pause") { session.pauseOrResume() }
                        .disabled(session.busy)
                        .fixedSize()
                    Button("Stop") { Task { await session.stop() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(session.busy)
                        .fixedSize()
                } else if usesWhisper && working {
                    Button("Stop") { startTask?.cancel() }.fixedSize()
                } else {
                    Button("Start") { begin() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || session.busy || !session.languages.contains(selectedSource) || !session.targets.contains(selectedTarget))
                        .fixedSize()
                }
            }
            .frame(height: 26)
        }
        .frame(width: 196, alignment: .trailing)
    }

    private func toolbarIcon(_ name: String) -> some View {
        Image(systemName: name).frame(width: 20, height: 18)
    }

    private var historyList: some View {
        let entries = session.pastCaptions
        return ScrollView {
            if entries.isEmpty {
                Text("No completed captions in this session yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(entries) { entry in
                        HStack(alignment: .top, spacing: 14) {
                            Text(entry.timestamp).monospacedDigit().foregroundStyle(.secondary)
                                .frame(minWidth: 48, alignment: .leading)
                            VStack(alignment: .leading, spacing: 4) {
                                if bilingual, entry.translation != entry.original {
                                    Text(entry.original).foregroundStyle(.secondary)
                                }
                                if let translation = entry.translation {
                                    Text(translation).fontWeight(.medium)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        }
                        .padding(10)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                .padding(.trailing, 8)
            }
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($historyPosition)
        .onScrollGeometryChange(for: HistoryViewport.self) { geometry in
            HistoryViewport(
                height: geometry.contentSize.height,
                nearEnd: geometry.contentSize.height - geometry.visibleRect.maxY <= 12
            )
        } action: { old, new in
            if old.height != new.height {
                if followsHistoryEnd { historyPosition.scrollTo(edge: .bottom) }
            } else {
                followsHistoryEnd = new.nearEnd
            }
        }
        .onChange(of: entries.count) { previous, count in
            if count < previous { followsHistoryEnd = true }
            if followsHistoryEnd { historyPosition.scrollTo(edge: .bottom) }
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .clipped()
    }

    private struct HistoryViewport: Equatable {
        let height: CGFloat
        let nearEnd: Bool
    }

    private func toggleHistory() {
        guard let window else { return }
        var frame = window.frame
        let available = max(0, (window.screen?.visibleFrame.height ?? frame.height + 300) - frame.height)
        let delta: CGFloat
        if historyExpanded {
            let contentSize = NSSize(width: window.contentLayoutRect.width, height: compactContentHeight)
            let compactFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
            delta = compactFrame.height - frame.height
            // SwiftUI still has the expanded minimum until it lays out the next frame.
            let minSize = window.contentMinSize
            window.contentMinSize = NSSize(width: minSize.width, height: compactContentHeight)
        } else {
            delta = min(300, available)
        }
        frame.origin.y -= delta
        frame.size.height += delta
        if let screen = window.screen, frame.minY < screen.visibleFrame.minY {
            frame.origin.y = screen.visibleFrame.minY
        }
        if !historyExpanded {
            followsHistoryEnd = true
            historyPosition.scrollTo(edge: .bottom)
        }
        historyExpanded.toggle()
        window.setFrame(frame, display: true, animate: false)
    }

    private func saveTranscript() {
        guard let window, !session.history.isEmpty else { return }
        let contents = Transcript.text(session.history)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "OpenCaption-Transcript.txt"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try contents.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func settingsSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            SettingsSlider(value: value, range: range, label: label)
                .frame(height: 22)
        }
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            content().frame(height: 26, alignment: .leading)
        }
    }

    private func languagePicker(_ label: String, selection: Binding<String>, options: [String]) -> some View {
        Picker(label, selection: selection) {
            if !options.contains(selection.wrappedValue) {
                Text("Choose \(label.lowercased())").tag(selection.wrappedValue)
            }
            ForEach(options, id: \.self) { id in Text(CaptionSession.name(id)).tag(id) }
        }.labelsHidden()
    }

    private func begin() {
        if recognition == Self.intelligencePreset,
           let message = session.intelligenceSetupMessage {
            intelligenceSetupMessage = message
            showingIntelligenceSetup = true
            return
        }
        session.clearPlaybackPermissionWarning()
        working = true
        startTask = Task {
            if !usesWhisper, selectedSource != selectedTarget {
                let spoken = Locale.Language(identifier: selectedSource)
                let output = Locale.Language(identifier: selectedTarget)
                if await LanguageAvailability().status(from: spoken, to: output) == .supported {
                    configuration = .init(source: spoken, target: output)
                    return
                }
            }
            await startSession()
            working = false
        }
    }

    private func startSession() async {
        await session.start(source: selectedSource, target: selectedTarget, bundleID: audioSource,
                            intelligence: recognition == Self.intelligencePreset, whisper: usesWhisper, nllb: usesNllb, reazon: usesReazon, file: file, glossary: glossaries.activeText)
    }
}

private struct WindowAccess: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let window = view.window { configure(window) } }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct SettingsSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider()
        let cell = VisibleThumbCell()
        cell.minValue = range.lowerBound
        cell.maxValue = range.upperBound
        slider.cell = cell
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.update(_:))
        slider.isContinuous = true
        slider.setAccessibilityLabel(label)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        slider.doubleValue = value
    }

    final class Coordinator: NSObject {
        var value: Binding<Double>
        init(value: Binding<Double>) { self.value = value }
        @objc func update(_ slider: NSSlider) { value.wrappedValue = slider.doubleValue }
    }

    final class VisibleThumbCell: NSSliderCell {
        override func drawKnob(_ knobRect: NSRect) {
            let thumb = NSBezierPath(roundedRect: knobRect.insetBy(dx: 1, dy: 2), xRadius: 6, yRadius: 6)
            NSColor.white.setFill()
            thumb.fill()
            NSColor(white: 0.2, alpha: 1).setStroke()
            thumb.stroke()
        }
    }
}
