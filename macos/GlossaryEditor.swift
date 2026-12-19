import AppKit
import SwiftUI

struct GlossaryEditor: View {
    @Binding var draft: NSAttributedString
    @Binding var name: String
    @Binding var preview: Bool
    let hasChanges: Bool
    let nameError: String?
    let save: () -> Void
    let clear: () -> Void
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("File name").font(.caption).foregroundStyle(.secondary)
                TextField("File name", text: $name)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                if let nameError {
                    Text(nameError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Picker("View", selection: $preview) {
                Text("Edit").tag(false)
                Text("Preview").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if preview {
                if draft.string.isEmpty {
                    Text("No glossary yet").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(12)
                } else if usesRichPreview {
                    RichGlossaryInput(value: $draft, editable: false)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(markdownBlocks.enumerated()), id: \.offset) { _, block in
                                switch block {
                                case .code(let text):
                                    Text(text.isEmpty ? " " : text)
                                        .font(.system(.body, design: .monospaced))
                                case .line(let text):
                                    markdownLine(text)
                                case .table(let table):
                                    markdownTable(table)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .textSelection(.enabled)
                    }
                }
            } else {
                RichGlossaryInput(value: $draft)
            }

            if draft.string.trimmingCharacters(in: .whitespacesAndNewlines).count > CaptionSession.glossaryContextLimit {
                Text("Apple Intelligence uses the first \(CaptionSession.glossaryContextLimit) characters. The full glossary is saved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                if draft.length > 0 {
                    Button("Clear", role: .destructive, action: clear)
                }
                Spacer()
                if hasChanges {
                    Button("Cancel", action: cancel)
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(nameError != nil)
                } else {
                    Button("Done", action: done)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .frame(height: 28)
        }
        .padding(20)
    }

    private var usesRichPreview: Bool {
        if markdownBlocks.contains(where: { if case .table = $0 { return true }; return false }) { return false }
        let raw = draft.string
        let markdownMarkers = #"(?m)^\s{0,3}(?:#{1,6} |[-+*] |[0-9]+[.)] |> |`{3}|~{3})|(?:\*\*|__|`)[^\n]+?(?:\*\*|__|`)|\[[^\]]+\]\("#
        if raw.range(of: markdownMarkers, options: .regularExpression) != nil { return false }

        var styled = false
        draft.enumerateAttributes(in: NSRange(location: 0, length: draft.length)) { attributes, _, stop in
            let font = attributes[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
            styled = traits.contains(.bold) || traits.contains(.italic) ||
                font.map { abs($0.pointSize - 14) > 0.5 } == true ||
                attributes[.link] != nil || attributes[.underlineStyle] != nil ||
                paragraph?.textLists.isEmpty == false || paragraph?.textBlocks.isEmpty == false
            if styled { stop.pointee = true }
        }
        return styled
    }

    private var markdownLines: [(text: String, code: Bool)] {
        var fence: Character?
        var rows: [(text: String, code: Bool)] = []
        for line in draft.string.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~",
               trimmed.prefix(while: { $0 == first }).count >= 3 {
                if fence == nil { fence = first; continue }
                if fence == first, trimmed.allSatisfy({ $0 == first }) { fence = nil; continue }
            }
            rows.append((line, fence != nil))
        }
        return rows
    }

    private enum MarkdownBlock {
        case code(String)
        case line(String)
        case table(GlossaryMarkdownTable)
    }

    private var markdownBlocks: [MarkdownBlock] {
        let lines = markdownLines
        var blocks: [MarkdownBlock] = []
        var index = 0
        while index < lines.count {
            if let result = GlossaryMarkdownTable.parse(lines, at: index) {
                blocks.append(.table(result.table))
                index = result.next
            } else {
                let line = lines[index]
                blocks.append(line.code ? .code(line.text) : .line(line.text))
                index += 1
            }
        }
        return blocks
    }

    private func markdownTable(_ table: GlossaryMarkdownTable) -> some View {
        let widths = table.rows[0].indices.map { column in
            let longest = table.rows.map { $0[column].count }.max() ?? 0
            return CGFloat(min(230, max(82, longest * 7)))
        }
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(table.rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 1) {
                        ForEach(widths.indices, id: \.self) { column in
                            inline(table.rows[row][column])
                                .fontWeight(row == 0 ? .semibold : .regular)
                                .padding(8)
                                .frame(width: widths[column], alignment: .topLeading)
                        }
                    }
                    .background(.white.opacity(row == 0 ? 0.12 : 0.05))
                }
            }
            .background(.white.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }

    private func markdownLine(_ line: String) -> Text {
        let hashes = line.prefix { $0 == "#" }.count
        if (1...6).contains(hashes), line.dropFirst(hashes).first == " " {
            return inline(String(line.dropFirst(hashes + 1))).font(hashes == 1 ? .title2 : .headline).bold()
        }
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return inline("•  " + String(line.dropFirst(2)))
        }
        if line.hasPrefix("> ") {
            return inline(String(line.dropFirst(2))).italic().foregroundColor(.secondary)
        }
        return inline(line.isEmpty ? " " : line)
    }

    private func inline(_ line: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: line, options: options)) ?? AttributedString(line))
    }
}

private struct RichGlossaryInput: NSViewRepresentable {
    @Binding var value: NSAttributedString
    var editable = true

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isEditable = editable
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.font = .systemFont(ofSize: 14)
        editor.textColor = .labelColor
        editor.typingAttributes = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor]
        if editable {
            editor.textStorage?.setAttributedString(value)
        } else {
            let readable = NSMutableAttributedString(attributedString: value)
            let range = NSRange(location: 0, length: readable.length)
            readable.removeAttribute(.backgroundColor, range: range)
            readable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            editor.textStorage?.setAttributedString(readable)
        }
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("Glossary text")
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.value = $value
        guard editable, let editor = scroll.documentView as? NSTextView,
              !editor.attributedString().isEqual(to: value) else { return }
        editor.textStorage?.setAttributedString(value)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var value: Binding<NSAttributedString>

        init(value: Binding<NSAttributedString>) { self.value = value }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            value.wrappedValue = NSAttributedString(attributedString: editor.attributedString())
        }
    }
}
