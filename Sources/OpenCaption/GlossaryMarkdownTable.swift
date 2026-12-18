import Foundation

struct GlossaryMarkdownTable {
    let rows: [[String]]

    static func parse(_ lines: [(text: String, code: Bool)], at index: Int) -> (table: Self, next: Int)? {
        guard index + 1 < lines.count, !lines[index].code, !lines[index + 1].code,
              let header = cells(lines[index].text),
              let separator = cells(lines[index + 1].text), separator.count == header.count,
              separator.allSatisfy({
                  let dashes = $0.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
                  return !dashes.isEmpty && dashes.allSatisfy { $0 == "-" }
              }) else { return nil }

        var rows = [header]
        var next = index + 2
        while next < lines.count, !lines[next].code, let row = cells(lines[next].text) {
            rows.append((0..<header.count).map { $0 < row.count ? row[$0] : "" })
            next += 1
        }
        return (Self(rows: rows), next)
    }

    private static func cells(_ source: String) -> [String]? {
        var line = source.trimmingCharacters(in: .whitespaces)
        // Accept copied Markdown with an escaped opening pipe or a hard break.
        if line.hasPrefix("\\|") { line.removeFirst() }
        if line.hasSuffix("|\\") { line.removeLast() }

        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in line {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        guard !cells.isEmpty else { return nil }
        if escaped { cell.append("\\") }
        if !line.hasSuffix("|") || !cell.isEmpty {
            cells.append(cell.trimmingCharacters(in: .whitespaces))
        }
        if line.hasPrefix("|") { cells.removeFirst() }
        return cells.isEmpty ? nil : cells
    }
}
