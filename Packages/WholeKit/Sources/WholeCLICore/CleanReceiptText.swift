import Foundation
import WholeKit

// MARK: - Human rendering for `whole clean receipt`

/// Never adds figures together, and never calls trashed or potential bytes freed.
enum CleanReceiptText {
    static func render(_ list: CleanReceiptList) -> String {
        var lines: [String] = []
        if list.receipts.isEmpty {
            lines.append(
                list.corruptIDs.isEmpty && list.omittedReceipts == 0
                    ? "No cleanup receipts." : "No cleanup receipts to show.")
        } else {
            lines.append("Cleanup receipts (\(DiskFormat.count(list.receipts.count))):")
            for receipt in list.receipts {
                lines.append("  \(safe(receipt.id))  \(time(receipt.startedAt))  \(title(receipt))")
                lines.append("    " + figures(receipt).map { "\($0.name): \($0.value)" }.joined(separator: " · "))
                if receipt.endedAt == nil { lines.append("    " + unfinished) }
                if receipt.restorableItems > 0 {
                    lines.append(
                        "    Restorable: \(CleanPlanText.itemCount(receipt.restorableItems)) when last checked")
                }
            }
        }
        if list.omittedReceipts > 0 {
            let noun = list.omittedReceipts == 1 ? "receipt" : "receipts"
            lines.append("\(DiskFormat.count(list.omittedReceipts)) older \(noun) left out.")
        }
        if !list.corruptIDs.isEmpty {
            lines.append("Warning: couldn't read " + list.corruptIDs.map(safe).joined(separator: ", ") + ".")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func render(_ value: CleanReceipt) -> String {
        let receipt = value.receipt
        var lines = [
            TextRow.row("Receipt", safe(receipt.id)),
            TextRow.row("Type", title(receipt)),
            TextRow.row("Run", safe(receipt.runID)),
        ]
        for (label, id) in [
            ("Plan", receipt.planID), ("Session", receipt.sessionID), ("Approval", receipt.approvalID),
            ("Undoes receipt", receipt.undoes),
        ] {
            if let id { lines.append(TextRow.row(label, safe(id))) }
        }
        lines.append(TextRow.row("Started", time(receipt.startedAt)))
        lines.append(TextRow.row("Ended", receipt.endedAt.map(time) ?? unfinished))

        lines.append("")
        lines += figures(receipt).map { TextRow.row($0.name, $0.value + ($0.note.map { "; \($0)" } ?? "")) }
        if receipt.restorableItems > 0 {
            lines.append(
                TextRow.row("Restorable", "\(CleanPlanText.itemCount(receipt.restorableItems)) when last checked"))
        }

        lines.append("")
        if value.items.isEmpty, value.omittedItems == 0 {
            lines.append("No items in this run.")
        } else {
            lines.append("Items (\(DiskFormat.count(value.items.count))):")
            lines += value.items.flatMap(itemLines)
        }
        if value.omittedItems > 0 {
            lines.append(
                "\(CleanPlanText.itemCount(value.omittedItems)) left out of this reply. The figures above count them.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Figures

    private struct Figure {
        var name: String
        var value: String
        var note: String?
    }

    private static func figures(_ receipt: CleanReceipt.Summary) -> [Figure] {
        let totals = receipt.totals
        func count(_ outcomes: CleanReceipt.Item.Outcome...) -> Int {
            outcomes.reduce(0) { $0 + (totals.counts[$1.rawValue] ?? 0) }
        }
        /// A sum of nothing but unknown sizes is unknown, not 0.
        func amount(_ bytes: UInt64, _ items: Int) -> String {
            let size = bytes == 0 && items > 0 && totals.unknownSizeItems > 0 ? "unknown size" : estimate(bytes)
            return "\(size) (\(CleanPlanText.itemCount(items)))"
        }

        var figures: [Figure] = []
        if receipt.kind != .undo {
            figures.append(.init(name: "Deleted", value: amount(totals.deletedBytes, count(.deleted))))
            figures.append(
                .init(
                    name: "Moved to Trash", value: amount(totals.trashedBytes, count(.trashed)),
                    note: "at the time, not freed"))
            let left = count(.pending, .wouldDelete, .wouldTrash, .skipped, .failed, .conflict)
            let isUnknown = totals.potentialBytes == 0 && left > 0 && totals.unknownSizeItems > 0
            figures.append(
                .init(
                    name: "Potential", value: isUnknown ? "unknown size" : estimate(totals.potentialBytes),
                    note: "not removed, not freed"))
        }
        if receipt.kind != .clean {
            figures.append(.init(name: "Put back", value: amount(totals.restoredBytes, count(.restored))))
        }
        if totals.unknownSizeItems > 0 {
            figures.append(
                .init(
                    name: "Unknown size", value: CleanPlanText.itemCount(totals.unknownSizeItems),
                    note: "in none of these figures"))
        }
        figures.append(
            .init(
                name: "Free-space change",
                value: receipt.dryRun && totals.freeSpaceChange == nil
                    ? "not measured" : CleanRunText.formatFreeSpaceChange(totals.freeSpaceChange),
                note: totals.freeSpaceChange == nil ? nil : "measured, includes other activity"))
        let outcomes = totals.counts.filter { $0.value > 0 }.sorted { $0.key < $1.key }
        if !outcomes.isEmpty {
            figures.append(
                .init(
                    name: "Outcomes",
                    value: outcomes.map {
                        "\(outcomeLabel(.init(rawValue: $0.key) ?? .unknown)) \(DiskFormat.count($0.value))"
                    }.joined(separator: ", ")))
        }
        return figures
    }

    private static func estimate(_ bytes: UInt64) -> String {
        DiskFormat.bytes(bytes) + (bytes > 0 ? " estimated" : "")
    }

    // MARK: - Items

    private static func itemLines(_ item: CleanReceipt.Item) -> [String] {
        // The label stands in for a private name, so it wins over a path that shouldn't be there.
        let name = item.label ?? item.path ?? "Unnamed item"
        var lines = [
            "  [\(outcomeLabel(item.outcome))] \(item.estimatedBytes.map(DiskFormat.bytes) ?? "unknown size")  "
                + "\(safe(name))  [\(safe(item.id))]",
            "    Rule: \(safe(item.rule)) · \(kindLabel(item.kind)) · \(CleanRunText.disposalLabel(item.disposal))",
        ]
        if let reason = item.reason { lines.append("    Reason: \(reasonText(reason))") }
        if item.recovered == true { lines.append("    Recovered after an interruption") }
        if item.label == nil, let location = item.location { lines.append("    Left at: \(safe(location))") }
        if let restore = item.restore { lines.append("    Restore: \(restoreText(restore))") }
        return lines
    }

    private static func restoreText(_ restore: CleanReceiptRestoreState) -> String {
        let checked = "checked \(time(restore.checkedAt))"
        switch restore.status {
        case .available: return "available when \(checked)"
        case .restored: return "already put back, \(checked)"
        case .notRestorable: return "not possible (permanently deleted)"
        case .unknown: return "unrecognized state (update whole), \(checked)"
        case .unavailable:
            let reason =
                switch restore.reason {
                case .notInTrash: "no longer in the Trash"
                case .replaced: "something else has its name in the Trash"
                case .detailsMissing: "not enough is known to find it again"
                case .unknown, nil: "unknown reason"
                }
            return "unavailable (\(reason)), \(checked)"
        }
    }

    // MARK: - Labels

    private static let unfinished = "Not finished (still running, or interrupted)"

    private static func title(_ receipt: CleanReceipt.Summary) -> String {
        let kind =
            switch receipt.kind {
            case .clean: receipt.command.map(CleanRunText.commandLabel) ?? "Clean"
            case .undo: "Undo"
            case .unknown: "Unrecognized run"
            }
        let origin =
            switch receipt.origin {
            case .app: "the app"
            case .cli: "the CLI"
            }
        return "\(kind), \(receipt.dryRun ? "dry run (nothing was removed)" : "live"), from \(origin)"
    }

    private static func outcomeLabel(_ outcome: CleanReceipt.Item.Outcome) -> String {
        switch outcome {
        case .pending: "no outcome recorded"
        case .deleted: "deleted"
        case .trashed: "moved to Trash"
        case .restored: "put back"
        case .wouldDelete: "would delete"
        case .wouldTrash: "would Trash"
        case .skipped: "skipped"
        case .failed: "failed"
        case .conflict: "conflict"
        case .unknown: "unrecognized outcome"
        }
    }

    private static func kindLabel(_ kind: CleanSessionObjectKind) -> String {
        switch kind {
        case .file: "file"
        case .directory: "folder"
        case .unknown: "unrecognized kind"
        }
    }

    /// A receipt doesn't record which app.
    private static func reasonText(_ reason: CleanRunItem.Reason) -> String {
        reason == .appRunning ? "app running" : CleanRunText.reasonText(reason, reasonApp: nil)
    }

    private static func safe(_ text: String) -> String { CleanPlanText.safe(text) }
    private static func time(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
