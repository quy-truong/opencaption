import AppKit

struct GlossaryFile: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var rtf: Data

    var document: NSAttributedString {
        (try? NSAttributedString(
            data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        )) ?? NSAttributedString()
    }
}

@MainActor
final class GlossaryLibrary: ObservableObject {
    @Published private(set) var files: [GlossaryFile] = []
    @Published private(set) var activeID: UUID?
    @Published private(set) var activeText = ""
    @Published private(set) var loadError: String?
    private let directory: URL
    private let defaults: UserDefaults
    private let activeKey = "activeGlossaryID"
    private let legacyKey = "glossaryRTF"

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "OpenCaption/Glossaries"),
         defaults: UserDefaults = .standard) {
        self.directory = directory
        self.defaults = defaults
        reload()
    }

    func reload() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            files = try urls.filter { $0.pathExtension == "json" }.map {
                try JSONDecoder().decode(GlossaryFile.self, from: Data(contentsOf: $0))
            }
            sortFiles()
            let savedID = defaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
            setActive(files.first { $0.id == savedID }?.id)

            if let data = defaults.data(forKey: legacyKey), !data.isEmpty {
                // A stable ID keeps migration idempotent if the app closes after writing the file.
                let id = UUID(uuidString: "C73AF3EE-22B8-46BC-AAFC-B6F3CFC39658")!
                if !files.contains(where: { $0.id == id }) {
                    let migrated = try save(id: id, name: availableName("Default Glossary"),
                                            document: GlossaryFile(id: id, name: "", rtf: data).document)
                    if activeID == nil { setActive(migrated.id) }
                } else if activeID == nil {
                    setActive(id)
                }
                defaults.removeObject(forKey: legacyKey)
            }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    func availableName(_ base: String) -> String {
        var name = "\(base).md"
        var suffix = 2
        while files.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(base) \(suffix).md"
            suffix += 1
        }
        return name
    }

    func validateName(_ name: String, for id: UUID) -> ValidationError? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .emptyName }
        if files.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return .duplicateName
        }
        return nil
    }

    @discardableResult
    func save(id: UUID, name: String, document: NSAttributedString) throws -> GlossaryFile {
        if let validation = validateName(name, for: id) { throw validation }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rtf = try document.data(from: NSRange(location: 0, length: document.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let file = GlossaryFile(id: id, name: name, rtf: rtf)
        try JSONEncoder().encode(file).write(to: url(for: id), options: .atomic)
        if let index = files.firstIndex(where: { $0.id == id }) {
            files[index] = file
        } else {
            files.append(file)
        }
        sortFiles()
        if activeID == file.id { activeText = document.string }
        return file
    }

    func remove(_ file: GlossaryFile) throws {
        try FileManager.default.removeItem(at: url(for: file.id))
        files.removeAll { $0.id == file.id }
        if activeID == file.id { setActive(nil) }
    }

    func toggleActive(_ file: GlossaryFile) {
        setActive(activeID == file.id ? nil : file.id)
    }

    private func setActive(_ id: UUID?) {
        activeID = id
        activeText = files.first { $0.id == id }?.document.string ?? ""
        defaults.set(id?.uuidString, forKey: activeKey)
    }

    private func sortFiles() {
        files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func url(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }

    enum ValidationError: LocalizedError {
        case emptyName, duplicateName
        var errorDescription: String? {
            switch self {
            case .emptyName: return "Enter a file name."
            case .duplicateName: return "A glossary with this file name already exists."
            }
        }
    }
}
