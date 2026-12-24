import Foundation
import WholeKit

// MARK: - Human rendering for `whole clean safe` and `whole clean apply`

enum CleanRunText {
    static func progress(_ progress: CleanRunProgress) -> String {
        var line: String
        if progress.total > 0 {
            let unit = progress.total == 1 ? "item" : "items"
            line = "Cleaning… \(DiskFormat.count(progress.done))/\(DiskFormat.count(progress.total)) \(unit)"
        } else if progress.done > 0 {
            let unit = progress.done == 1 ? "item" : "items"
            line = "Cleaning… \(DiskFormat.count(progress.done)) \(unit)"
        } else {
            line = "Cleaning…"
        }

        var bytesParts: [String] = []
        if progress.estimatedDeletedBytes > 0 {
            bytesParts.append("\(DiskFormat.bytes(progress.estimatedDeletedBytes)) deleted")
        }
        if progress.estimatedTrashedBytes > 0 {
            bytesParts.append("\(DiskFormat.bytes(progress.estimatedTrashedBytes)) trashed")
        }
        if !bytesParts.isEmpty {
            line += "  (\(bytesParts.joined(separator: ", ")))"
        }
        return line
    }

    /// Why a run's receipt is missing or incomplete, from the reply's optional `receiptError`: text, or an error
    /// object. Any other value still says that something went wrong.
    static func receiptError(_ value: JSONValue?) -> String? {
        switch value {
        case nil, .null, .bool(false): return nil
        case .string(let text) where !text.isEmpty: return text
        case .object(let error):
            guard case .string(let message)? = error["message"], !message.isEmpty else { break }
            return message
        default: break
        }
        return "Unknown reason."
    }

    /// The ids and `receiptError` come from the reply, which has each only when it applies.
    static func render(
        _ result: CleanRunResult, sessionID: String? = nil, receiptID: String? = nil, receiptError: String? = nil
    ) -> String {
        let safe = CleanPlanText.safe
        var lines: [String] = [
            TextRow.row("Run", safe(result.runID)),
            TextRow.row("Plan", safe(result.planID)),
            TextRow.row("Command", commandLabel(result.command)),
            TextRow.row("Mode", result.dryRun ? "Dry run (nothing was deleted or moved to Trash)" : "Live"),
        ]
        if let sessionID { lines.append(TextRow.row("Session", safe(sessionID))) }
        if let receiptID { lines.append(TextRow.row("Receipt", safe(receiptID))) }
        if !result.closedGates.isEmpty {
            lines.append(TextRow.row("Closed gates", result.closedGates.map(gateLabel).joined(separator: ", ")))
        }
        if let stopped = result.stopped {
            lines.append(TextRow.row("Stopped", reasonText(stopped, reasonApp: nil)))
        }
        if let recovery = result.recovery {
            var detail = "Restored \(itemCount(recovery.restored))"
            if recovery.conflicts > 0 {
                detail +=
                    ", \(DiskFormat.count(recovery.conflicts)) \(recovery.conflicts == 1 ? "conflict" : "conflicts") (see whole clean log)"
            }
            detail += " [run \(safe(recovery.runID))]"
            lines.append(TextRow.row("Recovery", detail))
        }
        if result.logFailed {
            lines.append(
                TextRow.row("Warning", "Operations log write failed; log may be incomplete for this run."))
        }
        if let receiptError {
            // Recovery may have failed on an earlier receipt even when this run has a complete one.
            let warning = receiptID == nil ? "The receipt is missing" : "Receipt error during cleanup or recovery"
            lines.append(TextRow.row("Warning", "\(warning): \(safe(receiptError))"))
        }

        lines.append("")
        lines += totalsLines(result)

        lines.append("")
        if result.items.isEmpty {
            lines.append("No items selected to clean.")
        } else {
            lines.append("Items (\(DiskFormat.count(result.items.count))):")
            for item in result.items {
                lines += itemLines(item)
            }
        }

        if !result.succeeded {
            lines.append("")
            lines.append("No items were removed.")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Sections

    private static func totalsLines(_ result: CleanRunResult) -> [String] {
        let totals = result.totals
        var lines: [String] = []
        if result.dryRun {
            if totals.wouldDelete.items > 0 || totals.wouldTrash.items == 0 {
                lines.append(TextRow.row("Would delete", formatAmount(totals.wouldDelete)))
            }
            if totals.wouldTrash.items > 0 {
                lines.append(TextRow.row("Would Trash", formatAmount(totals.wouldTrash)))
            }
            if totals.deleted.items > 0 {
                lines.append(TextRow.row("Deleted", formatAmount(totals.deleted, suffix: "estimated")))
            }
            if totals.trashed.items > 0 {
                lines.append(TextRow.row("Trashed", formatAmount(totals.trashed)))
            }
        } else {
            if totals.deleted.items > 0 || totals.trashed.items == 0 {
                lines.append(TextRow.row("Deleted", formatAmount(totals.deleted, suffix: "estimated")))
            }
            if totals.trashed.items > 0 {
                lines.append(TextRow.row("Trashed", formatAmount(totals.trashed)))
            }
            if totals.wouldDelete.items > 0 {
                lines.append(TextRow.row("Would delete", formatAmount(totals.wouldDelete)))
            }
            if totals.wouldTrash.items > 0 {
                lines.append(TextRow.row("Would Trash", formatAmount(totals.wouldTrash)))
            }
            lines.append(TextRow.row("Free-space change", formatFreeSpaceChange(result.freeSpaceChange)))
        }
        if totals.skipped.items > 0 {
            lines.append(TextRow.row("Skipped", formatAmount(totals.skipped)))
        }
        if totals.failed.items > 0 {
            lines.append(TextRow.row("Failed", formatAmount(totals.failed)))
        }
        if totals.conflict.items > 0 {
            lines.append(TextRow.row("Conflict", formatAmount(totals.conflict)))
        }
        return lines
    }

    private static func itemLines(_ item: CleanRunItem) -> [String] {
        let safe = CleanPlanText.safe
        let sizeText = item.estimatedBytes.map(DiskFormat.bytes) ?? "unknown"
        var lines = [
            "  [\(outcomeTag(item.outcome))] \(sizeText)  \(safe(item.label))  [\(safe(item.id))]",
            "    Rule: \(safe(item.rule)) · \(tierLabel(item.tier)) · \(disposalLabel(item.disposal))",
        ]
        if let reason = item.reason {
            lines.append("    Reason: \(reasonText(reason, reasonApp: item.reasonApp))")
        }
        return lines
    }

    /// One line with the outcomes that happened, each with its own amount.
    static func outcomeSummary(_ totals: CleanRunTotals) -> String {
        [
            ("deleted", totals.deleted), ("trashed", totals.trashed), ("would delete", totals.wouldDelete),
            ("would Trash", totals.wouldTrash), ("skipped", totals.skipped), ("failed", totals.failed),
            ("conflict", totals.conflict),
        ]
        .filter { $0.1.items > 0 }.map { "\($0.0) \(formatAmount($0.1))" }.joined(separator: ", ")
    }

    // MARK: - Labels

    static func commandLabel(_ command: CleanRunCommand) -> String {
        switch command {
        case .safe: "Safe"
        case .apply: "Apply"
        }
    }

    private static func gateLabel(_ gate: CleanGate) -> String {
        switch gate {
        case .safeDeletion: "Safe deletion disabled"
        case .reviewTrash: "Review Trash disabled"
        case .unknown: "unrecognized gate"
        }
    }

    private static func outcomeTag(_ outcome: CleanRunItem.Outcome) -> String {
        switch outcome {
        case .deleted: "deleted"
        case .trashed: "trashed"
        case .wouldDelete: "would delete"
        case .wouldTrash: "would Trash"
        case .skipped: "skipped"
        case .failed: "failed"
        case .conflict: "conflict"
        case .unknown: "unknown"
        }
    }

    static func tierLabel(_ tier: CleanPlanItem.Tier) -> String {
        switch tier {
        case .safe: "Safe"
        case .review: "Review"
        case .unknown: "Unrecognized tier"
        }
    }

    static func disposalLabel(_ disposal: CleanPlanItem.Disposal) -> String {
        switch disposal {
        case .delete: "delete"
        case .trash: "Trash"
        case .reportOnly: "report only"
        case .unknown: "unrecognized disposal"
        }
    }

    static func reasonText(_ reason: CleanRunItem.Reason, reasonApp: String?) -> String {
        let safe = CleanPlanText.safe
        return switch reason {
        case .appRunning:
            if let app = reasonApp, !app.isEmpty {
                "app running (\(safe(app)))"
            } else {
                "app running inside item"
            }
        case .processUnknown:
            if let app = reasonApp, !app.isEmpty {
                "app running state unknown (\(safe(app)))"
            } else {
                "app running state unknown"
            }
        case .guardUnknown: "rule guard could not complete"
        case .tooRecent: "modified too recently"
        case .keptNewest: "kept as newest version"
        case .dismissed: "dismissed"
        case .containsKept: "contains kept or blocked item"
        case .trashUnavailable: "Trash unavailable on this volume"
        case .changed: "item changed or went missing since planning"
        case .tooLarge: "exceeds the folder scan limit"
        case .notRemovable: "locked or not writable"
        case .notDownloaded: "not downloaded"
        case .refused: "refused by safety policy"
        case .otherVolume: "on another volume"
        case .clientDisconnected: "client disconnected"
        case .appQuitting: "app is quitting"
        case .recoveryBusy: "recovery busy in another run"
        case .recoveryFailed: "recovery failed"
        case .anotherRun: "another clean is already running"
        case .stagingUnavailable: "staging directory unavailable"
        case .logUnavailable: "operations log unavailable"
        case .receiptUnavailable: "cleanup receipt unavailable"
        case .systemError: "system error (see whole clean log)"
        case .keptInStaging: "conflict: kept in staging (see whole clean log)"
        case .restoredBeside: "conflict: original name occupied, restored beside it (see whole clean log)"
        case .partlyRemoved: "conflict: disposal interrupted, partly removed (see whole clean log)"
        case .unknown: "unrecognized reason (update whole)"
        }
    }

    private static func formatAmount(_ amount: CleanRunTotals.Amount, suffix: String? = nil) -> String {
        var text = DiskFormat.bytes(amount.bytes)
        if let suffix, amount.bytes > 0 {
            text += " \(suffix)"
        }
        if amount.unknownSizeItems > 0 {
            text += " (+\(DiskFormat.count(amount.unknownSizeItems)) unknown size)"
        }
        return "\(text) (\(itemCount(amount.items)))"
    }

    static func formatFreeSpaceChange(_ change: Int64?) -> String {
        guard let change else { return "unknown" }
        let sign = change < 0 ? "-" : change > 0 ? "+" : ""
        return sign + DiskFormat.bytes(change.magnitude)
    }

    private static func itemCount(_ count: Int) -> String {
        "\(DiskFormat.count(count)) \(count == 1 ? "item" : "items")"
    }
}
