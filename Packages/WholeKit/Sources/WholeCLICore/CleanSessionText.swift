import Foundation
import WholeKit

// MARK: - Human rendering for `whole clean session`

enum CleanSessionText {
    static func render(_ list: CleanSessionList) -> String {
        var lines: [String] = []
        if list.sessions.isEmpty {
            lines.append(
                list.corruptSessionIDs.isEmpty && list.omittedCount == 0
                    ? "No cleanup sessions. Run `whole clean plan --session new` to start one."
                    : "No cleanup sessions to show.")
        } else {
            lines.append("Cleanup sessions (\(DiskFormat.count(list.sessions.count))):")
            for session in list.sessions {
                lines.append("  \(safe(session.id))  active \(time(session.updatedAt))")
                lines.append(
                    "    Started \(time(session.createdAt)) · last from "
                        + source(session.lastOrigin, session.lastUnverifiedClientName))
                lines.append(
                    "    " + count(session.planCount, "plan") + " · " + count(session.runCount, "run") + " · "
                        + count(session.candidateCount, "candidate") + " · " + count(session.skipCount, "skip")
                        + " · " + DiskFormat.count(session.dismissalCount) + " kept")
                if let totals = session.latestTotals {
                    var latest = "    Latest plan"
                    if let preset = session.latestPreset { latest += " (\(CleanPlanText.presetLabel(preset)))" }
                    latest += ": \(eligible(totals))"
                    if let measured = session.latestMeasuredAt { latest += ", measured \(time(measured))" }
                    lines.append(latest)
                }
            }
        }
        if list.omittedCount > 0 {
            lines.append("\(count(list.omittedCount, "more session")) left out of this reply.")
        }
        if !list.corruptSessionIDs.isEmpty {
            lines.append("Warning: couldn't read " + list.corruptSessionIDs.map(safe).joined(separator: ", ") + ".")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func render(_ session: CleanSessionDetail) -> String {
        var lines = [
            TextRow.row("Session", safe(session.id)),
            TextRow.row("Started", time(session.createdAt)),
            TextRow.row("Last active", time(session.updatedAt)),
        ]
        func section(_ title: String, _ count: Int, _ rows: [String]) {
            guard count > 0 else { return }
            lines += ["", "\(title) (\(DiskFormat.count(count))):"] + rows
        }

        section(
            "Plans", session.plans.count,
            session.plans.flatMap { plan in
                [
                    "  \(safe(plan.planID))  \(CleanPlanText.presetLabel(plan.preset))"
                        + (plan.complete ? "" : ", partial") + " · " + from(plan.provenance),
                    "    \(eligible(plan.totals)), measured \(time(plan.measuredAt))",
                ]
            })
        section(
            "Runs", session.runs.count,
            session.runs.flatMap { run in
                var rows = [
                    "  \(safe(run.runID))  \(CleanRunText.commandLabel(run.command)), "
                        + (run.dryRun ? "dry run" : "live") + " · \(from(run.provenance))",
                    "    Plan \(safe(run.planID)), measured \(time(run.measuredAt))",
                ]
                let totals = CleanRunText.outcomeSummary(run.totals)
                if !totals.isEmpty { rows.append("    " + totals) }
                if let stopped = run.stopped {
                    rows.append("    Stopped: " + CleanRunText.reasonText(stopped, reasonApp: nil))
                }
                if run.logFailed { rows.append("    Warning: the operations log may be incomplete for this run.") }
                return rows
            })
        section(
            "Approval requests", session.approvalRequests.count,
            session.approvalRequests.map { request in
                "  \(safe(request.requestID))  \(CleanPlanText.itemCount(request.itemCount)), "
                    + "\(size(request.estimatedBytes)) measured \(time(request.measuredAt)) · "
                    + "plan \(safe(request.planID)) · \(from(request.provenance))"
            })
        section(
            "Candidates", session.candidates.count,
            session.candidates.flatMap { item in
                var rows = [
                    "  [\(item.dismissed ? "kept" : "remembered")] \(size(item.reclaimableBytes))  "
                        + "\(safe(item.label))  [\(safe(item.itemID))]"
                ]
                rows.append(pathLine(item.identity))
                rows.append(
                    "    Rule: \(safe(item.rule)) · \(CleanRunText.tierLabel(item.tier)) · "
                        + "\(CleanRunText.disposalLabel(item.disposal)) · measured \(time(item.measuredAt))")
                if let reason = item.reason {
                    rows.append("    Reason: " + CleanPlanText.reasonText(reason, reasonApp: item.reasonApp))
                }
                return rows
            })
        section(
            "Skipped", session.skips.count,
            session.skips.map { skip in
                var row =
                    "  \(size(skip.estimatedBytes))  \(safe(skip.label))  [\(safe(skip.itemID))]  "
                    + "run \(safe(skip.runID)), measured \(time(skip.measuredAt))"
                if let reason = skip.reason {
                    row += ": " + CleanRunText.reasonText(reason, reasonApp: skip.reasonApp)
                }
                return row
            })
        lines += keptLines(session)
        if session.omittedCount > 0 {
            lines += [
                "",
                "\(count(session.omittedCount, "older entry", "older entries")) left out due to storage or reply limits.",
            ]
        }
        lines += [
            "",
            "A session gives no permission to remove anything. Run `whole clean plan --session \(safe(session.id))` "
                + "for a live plan.",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// After `dismiss` and `restore-dismissed`: what the session keeps now.
    static func renderKept(_ session: CleanSessionDetail) -> String {
        var lines = [TextRow.row("Session", safe(session.id))]
        lines += session.dismissals.isEmpty ? ["", "No items are kept in this session."] : keptLines(session)
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Parts

    private static func keptLines(_ session: CleanSessionDetail) -> [String] {
        guard !session.dismissals.isEmpty else { return [] }
        return ["", "Kept (\(DiskFormat.count(session.dismissals.count))):"]
            + session.dismissals.flatMap { item in
                [
                    "  \(safe(item.label))  [\(safe(item.itemID))]",
                    pathLine(item.identity),
                    "    Rule: \(safe(item.rule)) · kept \(time(item.dismissedAt)) · \(from(item.provenance))",
                ]
            }
    }

    /// The redaction flag wins over a path that shouldn't be there.
    private static func pathLine(_ identity: CleanSessionObjectIdentity) -> String {
        guard !identity.pathRedacted, let path = identity.path else { return "    Path: not shown (private)" }
        return "    Path: " + safe(path)
    }

    private static func eligible(_ totals: CleanTotals) -> String {
        "Safe \(DiskFormat.bytes(totals.eligible.safeBytes)) potential, "
            + "Review \(DiskFormat.bytes(totals.eligible.reviewBytes)) worth reviewing"
            + (totals.eligible.unknownSizeItems > 0
                ? " (+\(DiskFormat.count(totals.eligible.unknownSizeItems)) unknown size)" : "")
    }

    private static func from(_ provenance: CleanSessionProvenance) -> String {
        "from " + source(provenance.origin, provenance.unverifiedClientName)
    }

    private static func source(_ origin: CleanRunOrigin, _ client: String?) -> String {
        let name =
            switch origin {
            case .app: "the app"
            case .cli: "the CLI"
            }
        return client.map { "\(name), client \"\(safe($0))\" (unverified)" } ?? name
    }

    private static func safe(_ text: String) -> String { CleanPlanText.safe(text) }
    private static func time(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private static func size(_ bytes: UInt64?) -> String { bytes.map(DiskFormat.bytes) ?? "unknown size" }
    private static func count(_ value: Int, _ one: String, _ many: String? = nil) -> String {
        "\(DiskFormat.count(value)) \(value == 1 ? one : many ?? one + "s")"
    }
}
