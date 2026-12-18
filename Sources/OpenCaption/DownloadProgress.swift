import Foundation

struct DownloadProgress: Sendable {
    let fraction: Double?
    var received: Int64? = nil
    var total: Int64? = nil

    var description: String {
        var parts = [fraction.map { (min(max($0, 0), 1)).formatted(.percent.precision(.fractionLength(0))) } ?? "Downloading…"]
        if let received {
            let size = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            let totalSize = total.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            parts.append(totalSize.map { "\(size) / \($0)" } ?? "\(size) downloaded")
        }
        return parts.joined(separator: " · ")
    }
}
