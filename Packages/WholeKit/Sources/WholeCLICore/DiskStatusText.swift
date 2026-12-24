import Foundation
import WholeKit

/// Text for the saved overview, with terminal-safe paths and an explicit age.
enum DiskStatusText {
    static func render(_ status: DiskStatus, appName: String = "Whole") -> String {
        var lines: [String] = []
        if status.scanning { lines.append("A disk scan is running in \(appName).") }
        guard let scan = status.last else {
            lines.append("No saved disk overview. Open \(appName)'s Disk section or run whole disk analyze.")
            return lines.joined(separator: "\n") + "\n"
        }
        let root = DiskAnalyzeText.printable(scan.root)
        lines.append(
            "Last finished scan: \(age(status.sampledAt.timeIntervalSince(scan.finishedAt))), of "
                + (scan.scannedWholeDisk ? "the whole disk (\(root))." : "\(root)."))
        let categories = DiskAnalyzeText.categories(scan.categories)
        lines.append(categories.isEmpty ? "No allocated bytes found by the saved scan." : "By category: \(categories).")
        if !scan.largest.isEmpty {
            // Sizes right-aligned in one column, as `whole disk analyze` prints them; `?` is an unknown size.
            let rows = scan.largest.map { folder in
                (
                    size: !folder.complete && folder.allocatedBytes == 0
                        ? "?" : TextRow.diskBytes(folder.allocatedBytes),
                    label: DiskAnalyzeText.printable(folder.path) + (folder.complete ? "" : "  (incomplete)")
                )
            }
            let width = rows.map(\.size.count).max() ?? 0
            lines.append("Largest folders (protected ones as totals only):")
            lines += rows.map { String(repeating: " ", count: width - $0.size.count) + $0.size + "  " + $0.label }
        }
        if let volume = scan.volume {
            var text =
                "Volume at scan: \(TextRow.diskBytes(volume.availableBytes)) free of \(TextRow.diskBytes(volume.totalBytes))"
            text +=
                volume.purgeableBytes.map { ", \(TextRow.diskBytes($0)) purgeable (estimate)." }
                ?? ", purgeable unknown."
            lines.append(text)
        }
        let summary = scan.summary
        let count = DiskAnalyzeText.count
        lines.append(
            "\(count(summary.refusedFolders)) folders refused; \(count(summary.failedReads)) other reads failed.")
        lines.append(
            "iCloud-only, not counted: \(count(summary.iCloudOnlyFiles)) files "
                + "(\(TextRow.diskBytes(summary.iCloudOnlyBytes))) and \(count(summary.iCloudOnlyFolders)) folders."
        )
        if let hidden = summary.hiddenBytes {
            lines.append(
                "Hidden space: \(TextRow.diskBytes(hidden)), including snapshots, other volumes and unreadable space.")
        }
        lines.append("For fresh numbers: whole disk analyze [path]. A home scan can take minutes.")
        return lines.joined(separator: "\n") + "\n"
    }

    /// `less than a minute ago`, `1 minute ago`, `5 hours ago`, `3 days ago`.
    static func age(_ seconds: TimeInterval) -> String {
        let seconds = max(0, seconds)
        func ago(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s") ago" }
        if seconds < 60 { return "less than a minute ago" }
        if seconds < 3600 { return ago(Int(seconds / 60), "minute") }
        if seconds < 86400 { return ago(Int(seconds / 3600), "hour") }
        return ago(Int(seconds / 86400), "day")
    }
}
