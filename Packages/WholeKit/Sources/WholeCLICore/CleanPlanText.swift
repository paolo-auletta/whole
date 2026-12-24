import Foundation
import WholeKit

/// Wire reply for `clean.plan.last`: `{preset, summary}` where `summary` is the actual `CleanPlanSummary` or `null`.
struct CleanPlanLastReply: Decodable, Sendable {
    var preset: CleanPreset
    var summary: CleanPlanSummary?
}

// MARK: - Human rendering

enum CleanPlanText {
    /// Escapes backslashes, control characters, Unicode format/bidi controls and line/paragraph separators so hostile
    /// file names or wire strings cannot rewrite or forge terminal output, and literal escape sequences remain
    /// distinguishable from actual control characters.
    static func safe(_ text: String) -> String { CleanReview.escaped(text) }

    static func progress(_ progress: CleanPlanProgress) -> String {
        let (label, singular, plural): (String, String?, String?) =
            switch progress.phase {
            case .finding: ("Finding…", "rule", "rules")
            case .measuring: ("Measuring…", "item", "items")
            case .unknown: ("Planning…", nil, nil)
            }
        if progress.total > 0 {
            let suffix = plural.map { " \($0)" } ?? ""
            return "\(label) \(DiskFormat.count(progress.done))/\(DiskFormat.count(progress.total))\(suffix)"
        }
        if progress.done > 0 {
            let unit = progress.done == 1 ? singular : plural
            let suffix = unit.map { " \($0)" } ?? ""
            return "\(label) \(DiskFormat.count(progress.done))\(suffix)"
        }
        return label
    }

    static func render(plan: CleanPlan) -> String {
        let date = ISO8601DateFormatter()
        var lines: [String] = [
            TextRow.row("Plan", safe(plan.id)),
            TextRow.row("Preset", presetLabel(plan.preset)),
            TextRow.row("Checked", date.string(from: plan.checkedAt)),
            TextRow.row("Expires", date.string(from: plan.expiresAt)),
        ]
        if let sessionID = plan.sessionID {
            lines.append(TextRow.row("Session", safe(sessionID)))
        }
        lines.append(TextRow.row("Coverage", plan.complete ? "Complete" : "Partial (incomplete)"))

        lines += coverageWarningLines(complete: plan.complete, coverage: plan.coverage)
        lines.append("")
        lines += totalsLines(plan.totals, complete: plan.complete, coverage: plan.coverage)

        lines.append("")
        if plan.items.isEmpty {
            let safeAvail = CleanTierAvailability.classify(
                tier: .safe, disposal: .delete, complete: plan.complete, coverage: plan.coverage)
            let reviewAvail = CleanTierAvailability.classify(
                tier: .review, disposal: .trash, complete: plan.complete, coverage: plan.coverage)
            if !plan.complete || safeAvail == .incomplete {
                lines.append("No items listed (plan is incomplete; not a complete scan of this Mac).")
            } else if reviewAvail == .unavailable {
                lines.append("No automatic cleanable items found (no actionable Review rules in this catalog).")
            } else {
                lines.append("No cleanable items found.")
            }
        } else {
            lines.append("Items (\(DiskFormat.count(plan.items.count))):")
            for item in plan.items {
                lines += itemLines(item)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func render(last: CleanPlanLastReply) -> String {
        guard let summary = last.summary else {
            return
                "No saved clean summary for the \(presetLabel(last.preset).lowercased()) preset. Run `whole clean plan --preset \(last.preset.rawValue)` to scan.\n"
        }
        let date = ISO8601DateFormatter()
        var lines: [String] = [
            TextRow.row("Saved summary", presetLabel(summary.preset)),
            TextRow.row("Checked", date.string(from: summary.checkedAt)),
            TextRow.row("Coverage", summary.complete ? "Complete" : "Partial (incomplete)"),
        ]
        lines += coverageWarningLines(complete: summary.complete, coverage: summary.coverage)
        lines.append("")
        lines += totalsLines(summary.totals, complete: summary.complete, coverage: summary.coverage)
        lines.append("")
        lines.append(
            "Saved summary only (no items or paths). Run `whole clean plan --preset \(summary.preset.rawValue)` for a live plan."
        )
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Sections

    private static func coverageWarningLines(complete: Bool, coverage: [CleanCoverage]) -> [String] {
        let incomplete = coverage.filter { $0.status != .complete }
        guard !complete || !incomplete.isEmpty else { return [] }
        var lines = ["", "Warning: Partial plan — some rules did not complete."]
        for rule in incomplete {
            let label = rule.name.isEmpty ? safe(rule.rule) : "\(safe(rule.name)) [\(safe(rule.rule))]"
            var detail = coverageStatusLabel(rule.status)
            var extras: [String] = []
            if let reason = rule.reason { extras.append(coverageReasonLabel(reason)) }
            if let omitted = rule.omittedCount {
                extras.append("\(DiskFormat.count(omitted)) omitted")
            } else if rule.status == .incomplete, rule.reason != nil {
                extras.append("unknown count omitted")
            }
            if !extras.isEmpty { detail += " (\(extras.joined(separator: ", ")))" }
            lines.append("  \(label): \(detail)")
        }
        return lines
    }

    private static func totalsLines(_ totals: CleanTotals, complete: Bool, coverage: [CleanCoverage]) -> [String] {
        var lines: [String] = []
        let safeAvail = CleanTierAvailability.classify(
            tier: .safe, disposal: .delete, complete: complete, coverage: coverage)
        let reviewAvail = CleanTierAvailability.classify(
            tier: .review, disposal: .trash, complete: complete, coverage: coverage)
        let safeHasUnknownBlock = hasUnknownBlock(
            in: coverage, tier: .safe, disposal: .delete, includeUntyped: true)
        let reviewHasUnknownBlock = hasUnknownBlock(
            in: coverage, tier: .review, disposal: .trash, includeUntyped: false)

        let safeEligibleText: String =
            if totals.eligible.safeBytes == 0 && totals.eligible.safeItems == 0 && safeAvail == .unavailable {
                "Safe: unavailable (no Safe rules)"
            } else if totals.eligible.safeBytes == 0 && totals.eligible.safeItems == 0 && safeHasUnknownBlock {
                "Safe: unknown (some rules couldn't be verified)"
            } else {
                "Safe: \(DiskFormat.bytes(totals.eligible.safeBytes)) potential (\(itemCount(totals.eligible.safeItems)))"
            }

        let reviewEligibleText: String =
            if totals.eligible.reviewBytes == 0 && totals.eligible.reviewItems == 0 && reviewAvail == .unavailable {
                "Review: unavailable (no actionable Review rules)"
            } else if totals.eligible.reviewBytes == 0 && totals.eligible.reviewItems == 0 && reviewHasUnknownBlock {
                "Review: unknown (some rules couldn't be verified)"
            } else {
                "Review: \(DiskFormat.bytes(totals.eligible.reviewBytes)) worth reviewing (\(itemCount(totals.eligible.reviewItems)))"
            }

        var eligibleText = "\(safeEligibleText); \(reviewEligibleText)"
        if totals.eligible.unknownSizeItems > 0 {
            eligibleText += "; +\(DiskFormat.count(totals.eligible.unknownSizeItems)) unknown size"
        }
        lines.append(TextRow.row("Eligible", eligibleText))

        let reviewSelectedText =
            (reviewAvail == .unavailable && totals.selected.reviewBytes == 0 && totals.eligible.reviewItems == 0)
            ? "Review: unavailable"
            : "Review: \(DiskFormat.bytes(totals.selected.reviewBytes)) to Trash (needs approval)"
        var selectedText = "Safe: \(DiskFormat.bytes(totals.selected.safeBytes)) to delete; \(reviewSelectedText)"
        if totals.selected.unknownSizeItems > 0 {
            selectedText += " (+\(DiskFormat.count(totals.selected.unknownSizeItems)) unknown size)"
        }
        lines.append(TextRow.row("Selected", selectedText))
        lines.append(
            TextRow.row(
                "Disposal",
                "\(DiskFormat.bytes(totals.selected.estimatedDeletedBytes)) estimated to delete; "
                    + "\(DiskFormat.bytes(totals.selected.estimatedTrashedBytes)) estimated to Trash"))

        let blockedDetails = blockedFamilyLines(coverage: coverage)
        if totals.blocked.bytes > 0 || totals.blocked.items > 0 || totals.blocked.unknownSizeItems > 0 {
            lines.append(
                TextRow.row(
                    "Blocked",
                    "\(sizeWithUnknown(totals.blocked.bytes, unknownCount: totals.blocked.unknownSizeItems)) (\(itemCount(totals.blocked.items)), not selectable)"
                ))
            lines += blockedDetails
        } else if !blockedDetails.isEmpty {
            lines.append(TextRow.row("Blocked", "Some rules were skipped"))
            lines += blockedDetails
        }
        if totals.reportOnly.bytes > 0 || totals.reportOnly.items > 0 || totals.reportOnly.unknownSizeItems > 0 {
            lines.append(
                TextRow.row(
                    "Information only",
                    "\(sizeWithUnknown(totals.reportOnly.bytes, unknownCount: totals.reportOnly.unknownSizeItems)) (\(itemCount(totals.reportOnly.items)), never removed)"
                ))
        }
        let totalUnknown =
            totals.eligible.unknownSizeItems + totals.blocked.unknownSizeItems + totals.reportOnly.unknownSizeItems
        if totalUnknown > 0 {
            lines.append(
                TextRow.row(
                    "Unknown sizes",
                    "\(DiskFormat.count(totalUnknown)) \(totalUnknown == 1 ? "item" : "items") excluded from byte sums")
            )
        }
        if !totals.selected.groups.isEmpty {
            let groupParts = totals.selected.groups.map { group -> String in
                var summary = "\(tierLabel(group.tier)) \(DiskFormat.bytes(group.bytes))"
                if group.unknownSizeItems > 0 {
                    summary += ", +\(DiskFormat.count(group.unknownSizeItems)) unknown"
                }
                return "\(safe(group.name)) (\(summary))"
            }
            lines.append(TextRow.row("Selected groups", groupParts.joined(separator: "; ")))
        }
        return lines
    }

    private static func hasUnknownBlock(
        in coverage: [CleanCoverage], tier: CleanPlanItem.Tier, disposal: CleanPlanItem.Disposal, includeUntyped: Bool
    ) -> Bool {
        coverage.contains { entry in
            let matchesTier: Bool =
                if let entryTier = entry.tier, let entryDisposal = entry.disposal {
                    entryTier == tier && entryDisposal == disposal
                } else {
                    includeUntyped
                }
            guard matchesTier, let reasons = entry.blockedReasons else { return false }
            return reasons.contains { $0.count > 0 && $0.reason.isUnknownBlock }
        }
    }

    private static func blockedFamilyLines(coverage: [CleanCoverage]) -> [String] {
        var lines: [String] = []
        for rule in coverage {
            guard let reasons = rule.blockedReasons else { continue }
            let alreadyIncomplete = rule.status != .complete
            let relevant = reasons.filter {
                $0.count > 0 && $0.reason.isBlocked && (!alreadyIncomplete || $0.reason != .incomplete)
            }
            guard !relevant.isEmpty else { continue }
            let label = rule.name.isEmpty ? safe(rule.rule) : "\(safe(rule.name)) [\(safe(rule.rule))]"
            let detail = relevant.map { "\(blockedReasonLabel($0.reason)) (\(itemCount($0.count)))" }
                .joined(separator: ", ")
            lines.append("  \(label): \(detail)")
        }
        return lines
    }

    private static func blockedReasonLabel(_ reason: CleanPlanItem.Reason) -> String {
        switch reason {
        case .appRunning: "app running"
        case .processUnknown: "app running state unknown"
        case .ownerUnknown: "owner app unknown"
        case .tooRecent: "modified too recently"
        case .keptNewest: "kept as newest version"
        case .guardUnknown: "rule guard could not complete"
        case .otherVolume: "on another volume"
        case .dismissed: "dismissed"
        case .containsKept: "contains kept or blocked item"
        case .refused: "refused by safety policy"
        case .incomplete: "incomplete scan"
        case .tooLarge: "exceeds snapshot limit"
        case .trashUnavailable: "Trash unavailable on this volume"
        case .notTicked, .reportOnly, .unknown: "unrecognized reason"
        }
    }

    private static func itemLines(_ item: CleanPlanItem) -> [String] {
        let classification = classify(item)
        let statusTag = itemStatusTag(classification)
        let sizeText =
            item.reclaimableBytes.map(DiskFormat.bytes) ?? (item.sizeReason == .notFound ? "none found" : "unknown")
        var header = "  [\(statusTag)] \(sizeText)  \(safe(item.description))  [\(safe(item.id))]"
        if let apparent = item.apparentBytes, let reclaimable = item.reclaimableBytes, apparent != reclaimable {
            header += "  (apparent \(DiskFormat.bytes(apparent)))"
        }
        var lines = [header]

        switch item.target {
        case .file(let file):
            var pathLine = "    Path: " + (file.path.isEmpty ? "(missing path)" : safe(file.path))
            if file.pathRedacted { pathLine += " (redacted)" }
            lines.append(pathLine)
        case .informational:
            var infoLine = "    Target: informational"
            if let count = item.count {
                infoLine += " (\(itemCount(count)))"
            }
            lines.append(infoLine)
            if item.reclaimableBytes == nil, let reason = item.sizeReason {
                lines.append("    Size: \(sizeReasonText(reason))")
            }
        case .unknown:
            lines.append("    Target: unrecognized (not executable — update whole)")
        }

        lines.append("    Rule: \(safe(item.rule)) · Group: \(safe(item.group.name)) · \(classificationText(item))")

        switch classification {
        case .unrecognized:
            lines.append("    Notice: unrecognized plan fields — treated as not executable; update whole.")
        case .inconsistent:
            lines.append("    Notice: inconsistent plan fields — treated as not executable.")
        case .selected, .unticked, .blocked, .informational:
            break
        }

        if let reason = item.reason {
            lines.append("    Reason: \(reasonText(reason, reasonApp: item.reasonApp))")
        } else if !item.selected && classification != .informational {
            lines.append("    Reason: not selected")
        }

        if classification == .informational {
            if let guidance = item.explanation.guidance { lines.append("    By hand: \(safe(guidance))") }
            for command in item.explanation.commands ?? [] { lines.append("      \(safe(command))") }
        }

        if !item.nested.isEmpty {
            let summary = item.nested.map { child in
                let childSize = child.reclaimableBytes.map(DiskFormat.bytes) ?? "unknown"
                return "\(safe(child.id)) (\(safe(child.rule)), \(childSize))"
            }.joined(separator: ", ")
            lines.append("    Nested (\(DiskFormat.count(item.nested.count))): \(summary)")
        }

        return lines
    }

    // MARK: - Classification and labels

    enum ItemClassification: Equatable, Sendable {
        case selected
        case unticked
        case blocked
        case informational
        case unrecognized
        case inconsistent
    }

    private static func isBlockedReason(_ reason: CleanPlanItem.Reason) -> Bool {
        switch reason {
        case .appRunning, .processUnknown, .ownerUnknown, .tooRecent, .keptNewest,
            .guardUnknown, .otherVolume, .dismissed, .containsKept, .refused,
            .incomplete, .tooLarge, .trashUnavailable:
            true
        case .notTicked, .reportOnly, .unknown:
            false
        }
    }

    static func classify(_ item: CleanPlanItem) -> ItemClassification {
        let targetIsUnknown: Bool =
            if case .unknown = item.target { true } else { false }
        let hasUnrecognizedField =
            targetIsUnknown
            || item.tier == .unknown
            || item.disposal == .unknown
            || item.authorization == .unknown
            || item.source == .unknown
            || item.reason == .unknown
        if hasUnrecognizedField {
            return .unrecognized
        }

        let hasFileTarget: Bool =
            if case .file(let file) = item.target, !file.path.isEmpty { true } else { false }

        if item.disposal == .reportOnly {
            let validTarget: Bool =
                if case .informational = item.target { true } else { hasFileTarget }
            let validReason = item.reason == nil || item.reason == .reportOnly
            if validTarget && item.tier == .review && !item.selected && !item.isExecutable
                && item.authorization == .none && validReason
            {
                return .informational
            }
            return .inconsistent
        }

        guard hasFileTarget else { return .inconsistent }

        let validSafeRule = item.tier == .safe && item.disposal == .delete && item.regenerates
        let validReviewRule = item.tier == .review && item.disposal == .trash
        guard validSafeRule || validReviewRule else { return .inconsistent }

        let validExecutableAuth =
            (validSafeRule && item.authorization == .automatic)
            || (validReviewRule && item.authorization == .approval)

        if item.selected {
            return (item.isExecutable && validExecutableAuth && item.reason == nil) ? .selected : .inconsistent
        }

        if item.reason == .notTicked {
            return (!item.isExecutable && validExecutableAuth) ? .unticked : .inconsistent
        }

        if let reason = item.reason, isBlockedReason(reason) {
            return (!item.isExecutable && item.authorization == .none) ? .blocked : .inconsistent
        }

        return .inconsistent
    }

    static func isExecutable(_ item: CleanPlanItem) -> Bool {
        item.isExecutable && classify(item) == .selected
    }

    private static func itemStatusTag(_ classification: ItemClassification) -> String {
        switch classification {
        case .selected: "selected"
        case .unticked: "unticked"
        case .blocked: "blocked"
        case .informational: "info"
        case .unrecognized, .inconsistent: "not executable"
        }
    }

    private static func classificationText(_ item: CleanPlanItem) -> String {
        let tierText =
            switch item.tier {
            case .safe: "Safe"
            case .review: "Review"
            case .unknown: "Unrecognized tier"
            }
        let disposalText =
            switch item.disposal {
            case .delete: "delete"
            case .trash: "Trash"
            case .reportOnly: "report only"
            case .unknown: "unrecognized disposal"
            }
        let authText =
            switch item.authorization {
            case .automatic: "automatic"
            case .approval: "approval required"
            case .none: "no action"
            case .unknown: "unrecognized authorization"
            }
        return "\(tierText) · \(disposalText) · \(authText)"
    }

    static func reasonText(_ reason: CleanPlanItem.Reason, reasonApp: String?) -> String {
        switch reason {
        case .notTicked: "not ticked by preset (eligible)"
        case .reportOnly: "information only (Whole never removes it)"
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
        case .ownerUnknown: "owner app unknown"
        case .tooRecent: "modified too recently"
        case .keptNewest: "kept as newest version"
        case .guardUnknown: "rule guard could not complete"
        case .otherVolume: "on another volume"
        case .dismissed: "dismissed"
        case .containsKept: "contains kept or blocked item"
        case .refused: "refused by safety policy"
        case .incomplete: "incomplete scan"
        case .tooLarge: "exceeds snapshot limit"
        case .trashUnavailable: "Trash unavailable on this volume"
        case .unknown: "unrecognized reason (not executable)"
        }
    }

    private static func sizeReasonText(_ reason: CleanPlanItem.SizeReason) -> String {
        switch reason {
        case .notFound: "nothing found where Whole looks"
        case .notMeasured: "Whole doesn't measure this"
        case .notReported: "the tool didn't report every size"
        case .toolMissing: "Xcode's simulator tool isn't installed"
        case .needsPermission: "needs Full Disk Access"
        case .readFailed: "couldn't be read"
        case .unknown: "unrecognized reason"
        }
    }

    static func presetLabel(_ preset: CleanPreset) -> String {
        switch preset {
        case .light: "Light"
        case .balanced: "Balanced"
        case .deep: "Deep"
        }
    }

    private static func tierLabel(_ tier: CleanPlanItem.Tier) -> String {
        switch tier {
        case .safe: "Safe"
        case .review: "Review"
        case .unknown: "Unknown"
        }
    }

    private static func coverageStatusLabel(_ status: CleanCoverage.Status) -> String {
        switch status {
        case .complete: "complete"
        case .unreadable: "unreadable"
        case .needsPermission: "needs permission"
        case .incomplete: "incomplete"
        case .unknown: "unknown"
        }
    }

    private static func coverageReasonLabel(_ reason: CleanCoverage.Reason) -> String {
        switch reason {
        case .readFailed: "read failed"
        case .searchLimit: "search limit"
        case .overBudget: "over budget"
        case .itemUnreadable: "item unreadable"
        case .unknown: "unknown reason"
        }
    }

    static func itemCount(_ count: Int) -> String {
        "\(DiskFormat.count(count)) \(count == 1 ? "item" : "items")"
    }

    private static func sizeWithUnknown(_ bytes: UInt64, unknownCount: Int) -> String {
        guard unknownCount > 0 else { return DiskFormat.bytes(bytes) }
        return "\(DiskFormat.bytes(bytes)) (+\(DiskFormat.count(unknownCount)) unknown size)"
    }
}
