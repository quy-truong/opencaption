import Foundation

struct TranscriptEntry: Identifiable {
    let id: Int
    let elapsed: Duration
    let original: String
    var translation: String?

    var timestamp: String {
        let seconds = max(0, elapsed.components.seconds)
        if seconds >= 3600 {
            return String(format: "%02lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }
}

enum Transcript {
    static func text(_ entries: [TranscriptEntry]) -> String {
        entries.map { entry in
            [ "[\(entry.timestamp)]", entry.original, entry.translation ]
                .compactMap { $0 }
                .joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }
}
