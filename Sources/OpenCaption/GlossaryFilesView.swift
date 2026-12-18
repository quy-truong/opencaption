import AppKit
import SwiftUI

struct GlossaryFilesView: View {
    @ObservedObject var library: GlossaryLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selected: GlossaryFile?
    @State private var name = ""
    @State private var draft = NSAttributedString()
    @State private var preview = false
    @State private var deleting: GlossaryFile?
    @State private var pendingSelection: GlossaryFile?
    @State private var showingUnsaved = false
    @State private var error: String?

    private var hasChanges: Bool {
        guard let selected else { return false }
        return !library.files.contains(where: { $0.id == selected.id }) ||
            name != selected.name || !draft.isEqual(to: selected.document)
    }

    private var nameError: String? {
        selected.flatMap { library.validateName(name, for: $0.id)?.errorDescription }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Glossary files").font(.headline)
                    Spacer()
                    Button { select(newFile()) } label: { Image(systemName: "plus") }
                        .help("New glossary")
                        .accessibilityLabel("New glossary")
                        .disabled(library.loadError != nil)
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(library.files) { file in
                            fileRow(file, saved: true)
                        }
                        if let selected, !library.files.contains(where: { $0.id == selected.id }) {
                            fileRow(selected, saved: false)
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 225)
            .background(.white.opacity(0.025))
            Divider()
            if let error = library.loadError {
                VStack(spacing: 12) {
                    Text("Could not load glossaries").font(.headline)
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { library.reload(); selectInitialFile() }
                    Button("Close") { dismiss() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selected {
                GlossaryEditor(draft: $draft, name: $name, preview: $preview,
                               hasChanges: hasChanges, nameError: nameError, save: {
                    _ = save()
                }, clear: {
                    draft = NSAttributedString()
                    preview = false
                }, cancel: {
                    discardEdits()
                }, done: {
                    requestClose()
                })
                .id(selected.id)
            } else {
                VStack(spacing: 10) {
                    Text("No glossary files").font(.headline)
                    Button("New glossary") { open(newFile()) }
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 900, height: 500)
        .interactiveDismissDisabled(hasChanges)
        .onExitCommand(perform: requestClose)
        .onAppear(perform: selectInitialFile)
        .alert("Delete glossary?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { file in
            Button("Delete", role: .destructive) { remove(file) }
            Button("Cancel", role: .cancel) {}
        } message: { file in
            Text("Delete “\(file.name)”?")
        }
        .alert("Save changes?", isPresented: $showingUnsaved) {
            Button("Save") {
                if save() { completePendingNavigation() }
            }
            .disabled(nameError != nil)
            Button("Discard Changes", role: .destructive) { completePendingNavigation() }
            Button("Keep Editing", role: .cancel) { pendingSelection = nil }
        } message: {
            Text(pendingSelection == nil
                 ? "Save the current glossary before closing?"
                 : "Save the current glossary before opening another file?")
        }
        .alert("Glossary", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func fileRow(_ file: GlossaryFile, saved: Bool) -> some View {
        HStack(spacing: 9) {
            Button { select(file) } label: {
                Label(file.name, systemImage: "doc")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(file.name)

            Button { deleting = file } label: { Image(systemName: "trash") }
                .help("Delete \(file.name)")
                .accessibilityLabel("Delete \(file.name)")
                .disabled(!saved)

            Button { library.toggleActive(file) } label: {
                Image(systemName: library.activeID == file.id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(library.activeID == file.id ? Color.accentColor : Color.secondary)
            }
            .help(library.activeID == file.id ? "Stop using \(file.name)" : "Use \(file.name) for translation")
            .accessibilityLabel(library.activeID == file.id ? "Stop using \(file.name)" : "Use \(file.name) for translation")
            .disabled(!saved)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(selected?.id == file.id ? .white.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
    }

    private func selectInitialFile() {
        guard selected == nil, library.loadError == nil else { return }
        if let file = library.files.first(where: { $0.id == library.activeID }) ?? library.files.first {
            open(file)
        }
    }

    private func newFile() -> GlossaryFile {
        GlossaryFile(id: UUID(), name: library.availableName("New Glossary"), rtf: Data())
    }

    private func select(_ file: GlossaryFile) {
        guard selected?.id != file.id else { return }
        if hasChanges {
            pendingSelection = file
            showingUnsaved = true
        } else {
            open(file)
        }
    }

    private func requestClose() {
        if hasChanges {
            pendingSelection = nil
            showingUnsaved = true
        } else {
            dismiss()
        }
    }

    private func completePendingNavigation() {
        if let pendingSelection {
            open(pendingSelection)
        } else {
            dismiss()
        }
        pendingSelection = nil
    }

    private func discardEdits() {
        guard let selected else { return }
        if let saved = library.files.first(where: { $0.id == selected.id }) {
            open(saved)
        } else {
            self.selected = nil
            selectInitialFile()
        }
    }

    private func open(_ file: GlossaryFile) {
        selected = file
        name = file.name
        draft = file.document
        preview = !draft.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() -> Bool {
        guard let selected else { return false }
        do {
            open(try library.save(id: selected.id, name: name, document: draft))
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func remove(_ file: GlossaryFile) {
        do {
            try library.remove(file)
            if selected?.id == file.id {
                selected = nil
                selectInitialFile()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
