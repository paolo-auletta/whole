import Foundation

/// Sanitized failure kind for a passive Clean summary refresh. Never carries raw error strings or paths.
public enum CleanSummaryFailure: Sendable, Equatable {
    case timeout
    case unavailable
    case failed

    public init(error: any Error) {
        if let whole = error as? WholeError, whole.code == .timeout {
            self = .timeout
        } else {
            self = .failed
        }
    }
}

/// Coverage classification for a Clean summary, distinguishing complete, needs-permission, and partial results.
public enum CleanSummaryCoverage: Sendable, Equatable {
    case complete
    case needsPermission(Int)
    case partial(Int)

    public init(complete: Bool, coverage: [CleanCoverage]) {
        let incomplete = coverage.filter { $0.status != .complete }
        let permissionCount = incomplete.filter { $0.status == .needsPermission }.count
        if permissionCount > 0 {
            self = .needsPermission(permissionCount)
        } else if !complete || !incomplete.isEmpty {
            self = .partial(max(incomplete.count, 1))
        } else {
            self = .complete
        }
    }
}

/// Coverage and rule availability for one actionable tier (Safe `delete` or Review `trash`), derived from the
/// summary's per-rule coverage rather than hardcoded catalog counts.
public enum CleanTierAvailability: Sendable, Equatable {
    /// At least one actionable rule exists for this tier and every such rule completed.
    case complete
    /// At least one actionable rule exists for this tier, but at least one did not complete.
    case incomplete
    /// The catalog has no actionable rules for this tier.
    case unavailable
    /// Rule coverage metadata is absent or unrecognized (for example, a legacy cached summary).
    case unknown

    public static func classify(
        tier: CleanPlanItem.Tier,
        disposal: CleanPlanItem.Disposal,
        complete: Bool,
        coverage: [CleanCoverage]
    ) -> CleanTierAvailability {
        guard !coverage.isEmpty else { return .unknown }
        let hasCompleteMetadata = coverage.allSatisfy {
            guard let entryTier = $0.tier, let entryDisposal = $0.disposal else { return false }
            return entryTier != .unknown && entryDisposal != .unknown
        }
        let matching = coverage.filter { $0.tier == tier && $0.disposal == disposal }
        if matching.isEmpty {
            return hasCompleteMetadata ? .unavailable : .unknown
        }
        let unexplainedIncomplete = !complete && coverage.allSatisfy { $0.status == .complete }
        if matching.allSatisfy({ $0.status == .complete }) && !unexplainedIncomplete
            && (hasCompleteMetadata || complete)
        {
            return .complete
        }
        return .incomplete
    }
}

/// Pure, testable presentation model for the Clean summary inside Disk: the popover's disk drawer and the window's Disk
/// page (#44). The disk's own figures (available, purgeable, the bar) are the disk section's, never repeated here.
///
/// Enforces #44 invariants:
/// - Ready to clean (`eligible.safeBytes`) and Worth reviewing (`eligible.reviewBytes`) stay separate and are never added.
/// - Blocked and report-only items are excluded from both amounts, but for Safe caches only an open app blocks: Quick
///   Clean asks it to quit first, so they count as ready.
/// - Unknown sizes prefix the affected amount with `"at least"`.
/// - Missing, checking, stale, partial, needs-permission, and failed states are distinct and never shown as `0` or
///   `"nothing to clean"`.
/// - Only totals and group names appear here, never item names or paths.
public struct CleanSummaryPresentation: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case missing
        case checkingInitial
        case failed
        case ready
    }

    public var kind: Kind
    public var preset: CleanPreset
    public var checkedAt: Date?
    public var isChecking: Bool
    public var isStale: Bool
    public var coverage: CleanSummaryCoverage
    public var safeAvailability: CleanTierAvailability
    public var reviewAvailability: CleanTierAvailability
    /// False only when the catalog has no Review trash rules and no eligible Review items exist.
    public var showsReview: Bool
    public var failure: CleanSummaryFailure?
    /// Eligible Safe bytes, with the open apps', when a summary is present and Safe rules are available; nil when missing/checking/failed/unavailable.
    public var readyBytes: UInt64?
    /// Eligible Review bytes when a summary is present and Review rules are available; nil when missing/checking/failed/unavailable.
    public var reviewBytes: UInt64?
    public var offersCheck: Bool { kind != .ready || safeHasUnknownSizes }
    public var safeHasUnknownSizes: Bool
    public var reviewHasUnknownSizes: Bool
    public var readyText: String
    public var reviewText: String
    /// One line under the amounts: the largest contributing Safe caches/apps (or Safe groups for legacy summaries),
    /// or what the state means. Nil when there's nothing to add.
    public var note: String?
    public var partialNotice: String?
    /// Concise, path-free explanation of rules skipped due to guards (for example, an open app or unverified state).
    /// Nil when nothing was skipped, when `partialNotice` already explains it, or before a summary exists.
    public var skippedNotice: String?
    public var showsPermissionsLink: Bool
    /// The check failed, with or without an earlier summary to show.
    public var isError: Bool
    /// How old the summary was when the presentation was made (`2 min ago`); nil without one.
    public var age: String?
    /// Who the Safe amount belongs to, largest first. Empty without one, and for a summary saved before rules had sizes.
    public var contributors: [CleanContributor]

    /// Below this, cleaning isn't worth a line on the closed popover.
    public static let worthShowing: UInt64 = 250_000_000
    /// Whether the popover shows Quick Clean before the disk is opened.
    public var isWorthShowing: Bool { readyBytes ?? 0 >= Self.worthShowing }

    public init(
        preset: CleanPreset,
        summary: CleanPlanSummary?,
        isChecking: Bool,
        failure: CleanSummaryFailure?,
        now: Date,
        maxAge: TimeInterval = Double(CleanPlans.lifetime.components.seconds)
    ) {
        self.preset = preset
        self.isChecking = isChecking
        self.failure = failure

        guard let summary else {
            checkedAt = nil
            isStale = false
            coverage = .complete
            safeAvailability = .unknown
            reviewAvailability = .unknown
            showsReview = true
            readyBytes = nil
            reviewBytes = nil
            safeHasUnknownSizes = false
            reviewHasUnknownSizes = false
            readyText = MonitorFormat.missing
            reviewText = MonitorFormat.missing
            partialNotice = nil
            skippedNotice = nil
            showsPermissionsLink = false
            age = nil
            contributors = []

            if isChecking {
                kind = .checkingInitial
                note = "Looking for caches and build data."
                isError = false
            } else if let failure {
                kind = .failed
                switch failure {
                case .timeout: note = "Checking took too long."
                case .unavailable: note = "The cleaning summary isn’t available."
                case .failed: note = "Couldn’t check what can be cleaned."
                }
                isError = true
            } else {
                kind = .missing
                note = "Amounts appear after the first check."
                isError = false
            }
            return
        }

        kind = .ready
        contributors = CleanContributor.list(summary.coverage)
        checkedAt = summary.checkedAt
        let ageSeconds = now.timeIntervalSince(summary.checkedAt)
        let stale = ageSeconds >= maxAge
        isStale = stale
        let cov = CleanSummaryCoverage(complete: summary.complete, coverage: summary.coverage)
        coverage = cov
        let safeAvail = CleanTierAvailability.classify(
            tier: .safe, disposal: .delete, complete: summary.complete, coverage: summary.coverage)
        let reviewAvail = CleanTierAvailability.classify(
            tier: .review, disposal: .trash, complete: summary.complete, coverage: summary.coverage)
        safeAvailability = safeAvail
        reviewAvailability = reviewAvail

        let eligible = summary.totals.eligible
        let safeGroups = summary.totals.selected.groups.filter { $0.tier == .safe }
        let safeUnknownFromGroups = safeGroups.reduce(0) { $0 + $1.unknownSizeItems }

        let safeUnknown: Bool
        let reviewUnknown: Bool
        if eligible.unknownSizeItems == 0 {
            safeUnknown = false
            reviewUnknown = false
        } else if safeUnknownFromGroups > 0 {
            safeUnknown = true
            reviewUnknown = eligible.unknownSizeItems > safeUnknownFromGroups && eligible.reviewItems > 0
        } else if eligible.reviewItems == 0 {
            safeUnknown = true
            reviewUnknown = false
        } else if eligible.safeItems == 0 {
            safeUnknown = false
            reviewUnknown = true
        } else if safeGroups.isEmpty {
            // Synthetic or group-less summary with both Safe and Review items and unknown sizes: be conservative.
            safeUnknown = true
            reviewUnknown = true
        } else {
            // All presets tick every eligible Safe item, so none in Safe had unknown size; remaining are Review.
            safeUnknown = false
            reviewUnknown = true
        }

        safeHasUnknownSizes = safeUnknown
        reviewHasUnknownSizes = reviewUnknown
        let safeBytes = summary.coverage.reduce(eligible.safeBytes) { $0 &+ ($1.openAppSafeBytes ?? 0) }
        let hasSafeMatches = safeBytes > 0 || eligible.safeItems > 0 || safeUnknown
        let hasReviewMatches = eligible.reviewBytes > 0 || eligible.reviewItems > 0 || reviewUnknown
        showsReview = reviewAvail != .unavailable || hasReviewMatches
        readyBytes = (safeAvail == .unavailable && !hasSafeMatches) ? nil : safeBytes
        reviewBytes = (reviewAvail == .unavailable && !hasReviewMatches) ? nil : eligible.reviewBytes

        let safeHasUnknownBlock = Self.hasUnknownBlock(
            in: summary.coverage, tier: .safe, disposal: .delete, includeUntyped: true)
        let reviewHasUnknownBlock = Self.hasUnknownBlock(
            in: summary.coverage, tier: .review, disposal: .trash, includeUntyped: false)

        readyText = Self.formatAmount(
            bytes: safeBytes, hasUnknown: safeUnknown, availability: safeAvail,
            hasUnknownBlock: safeHasUnknownBlock)
        reviewText = Self.formatAmount(
            bytes: eligible.reviewBytes, hasUnknown: reviewUnknown, availability: reviewAvail,
            hasUnknownBlock: reviewHasUnknownBlock)

        switch cov {
        case .complete:
            partialNotice = nil
            showsPermissionsLink = false
        case .needsPermission:
            partialNotice = "Only part was checked — Full Disk Access is needed for protected folders."
            showsPermissionsLink = true
        case .partial:
            partialNotice = "Only part was checked — some rules couldn’t finish."
            showsPermissionsLink = false
        }

        let nothingSafe = safeBytes == 0 && !safeUnknown
        let skipped = Self.formatSkippedNotice(
            coverage: summary.coverage,
            blockedItems: summary.totals.blocked.items,
            nothingSafe: nothingSafe,
            hasPartialNotice: partialNotice != nil)
        skippedNotice = skipped

        note = Self.formatNote(
            nothingSafe: nothingSafe,
            nothingToReview: eligible.reviewBytes == 0 && !reviewUnknown,
            hasBlocked: summary.totals.blocked.items > 0 || skipped != nil,
            safeGroups: safeGroups,
            coverage: cov,
            ruleCoverage: summary.coverage,
            safeAvailability: safeAvail,
            reviewAvailability: reviewAvail)

        age = DiskFormat.age(of: summary.checkedAt, now: now)
        isError = failure != nil && !isChecking
    }

    /// When it was checked, or what it's doing. `checked` is when, in the surface's own words: the popover's is an age
    /// (the default), the window's a clock time, since it can stay open long after an age stops being true.
    public func status(checked: String? = nil) -> String {
        switch kind {
        case .missing: return "Not checked yet"
        case .checkingInitial: return "Checking…"
        case .failed:
            switch failure {
            case .timeout: return "Check timed out"
            case .unavailable: return "Unavailable"
            default: return "Check failed"
            }
        case .ready:
            let base = "Checked \(checked ?? age ?? MonitorFormat.missing)"
            if isChecking { return "\(base) · Checking…" }
            if failure != nil { return "\(base) · Refresh failed" }
            return isStale ? "\(base) · Out of date" : base
        }
    }

    /// Formats an eligible tier amount. Only complete supported coverage without unknown-state blocks may read as
    /// `0 B`; partial, unavailable, unverified, and legacy summaries without coverage metadata show `—` instead of a
    /// misleading zero.
    private static func formatAmount(
        bytes: UInt64, hasUnknown: Bool, availability: CleanTierAvailability, hasUnknownBlock: Bool
    ) -> String {
        if hasUnknown {
            return "at least \(DiskFormat.bytes(bytes))"
        }
        if bytes == 0 && (availability != .complete || hasUnknownBlock) {
            return MonitorFormat.missing
        }
        return DiskFormat.bytes(bytes)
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

    /// Concise, path-free explanation of rules skipped due to guards (open app, unverified state, or other guard).
    /// Uses only reviewed rule names from `coverage`, never paths, private labels, or arbitrary app names.
    private static func formatSkippedNotice(
        coverage: [CleanCoverage],
        blockedItems: Int,
        nothingSafe: Bool,
        hasPartialNotice: Bool
    ) -> String? {
        var running: [String] = []
        var unverified: [String] = []
        var other: [String] = []
        var seen = Set<String>()

        for entry in coverage {
            guard let reasons = entry.blockedReasons else { continue }
            let relevant = reasons.filter {
                $0.count > 0 && $0.reason.isBlocked && (!hasPartialNotice || $0.reason != .incomplete)
                    && ($0.reason != .appRunning || (entry.openAppSafeBytes ?? 0) == 0)  // Offered, not skipped.
            }
            guard !relevant.isEmpty else { continue }
            let label = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = label.isEmpty ? entry.rule : label
            guard !key.isEmpty, seen.insert(key).inserted else { continue }

            if relevant.contains(where: { $0.reason == .appRunning }) {
                running.append(key)
            } else if relevant.contains(where: { $0.reason.isUnknownBlock }) {
                unverified.append(key)
            } else {
                other.append(key)
            }
        }

        func formatList(_ names: [String]) -> String {
            switch names.count {
            case 0: return ""
            case 1: return names[0]
            case 2: return "\(names[0]) and \(names[1])"
            default: return "\(names[0]), \(names[1]) and \(DiskFormat.count(names.count - 2)) more"
            }
        }

        func plusOther(_ count: Int) -> String {
            switch count {
            case 0: return ""
            case 1: return ", plus 1 other rule"
            default: return ", plus \(DiskFormat.count(count)) other rules"
            }
        }

        if !running.isEmpty {
            let notice =
                running.count == 1
                ? "1 cache group skipped because its app is open"
                : "\(DiskFormat.count(running.count)) cache groups skipped because their apps are open"
            return notice + plusOther(unverified.count + other.count) + "."
        }
        if !unverified.isEmpty {
            return "Couldn’t verify: \(formatList(unverified))\(plusOther(other.count))."
        }
        if !other.isEmpty {
            return "Skipped: \(formatList(other))."
        }
        if blockedItems > 0, nothingSafe, !hasPartialNotice {
            return blockedItems == 1 ? "1 item was skipped." : "\(DiskFormat.count(blockedItems)) items were skipped."
        }
        return nil
    }

    /// The largest contributing Safe caches/apps by static catalog name (falling back to Safe groups for legacy
    /// summaries without per-rule bytes), never Review ones, skipped/zero rules, item names or paths. No amount: the
    /// row above has it.
    private static func formatNote(
        nothingSafe: Bool,
        nothingToReview: Bool,
        hasBlocked: Bool,
        safeGroups: [CleanTotals.Group],
        coverage: CleanSummaryCoverage,
        ruleCoverage: [CleanCoverage],
        safeAvailability: CleanTierAvailability,
        reviewAvailability: CleanTierAvailability
    ) -> String? {
        if nothingSafe {
            // An incomplete check, unverified Safe coverage, or blocked items never claims "nothing to clean".
            guard coverage == .complete, safeAvailability == .complete, !hasBlocked else { return nil }
            // Only claim nothing at all when Review rules also ran to completion and found nothing.
            if reviewAvailability == .complete && nothingToReview {
                return "Nothing to clean right now."
            }
            return "Nothing ready to clean automatically."
        }
        let contributors = Self.safeContributorNames(from: ruleCoverage)
        let names = contributors.isEmpty ? safeGroups.map(\.name).filter { !$0.isEmpty } : contributors
        switch names.count {
        case 0: return nil
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]), \(names[1]) and \(DiskFormat.count(names.count - 2)) more"
        }
    }

    /// Concise static catalog names of Safe rules with positive eligible bytes, sorted largest first.
    /// Excludes Review/report-only rules, skipped/zero contributors, and empty names; never uses paths or rule IDs.
    private static func safeContributorNames(from coverage: [CleanCoverage]) -> [String] {
        var totalsByName: [String: (bytes: UInt64, firstIndex: Int)] = [:]
        for (index, entry) in coverage.enumerated() {
            let bytes = entry.offeredSafeBytes
            guard bytes > 0 else { continue }
            if let tier = entry.tier, tier != .safe { continue }
            if let disposal = entry.disposal, disposal != .delete { continue }
            let name = Self.conciseRuleName(entry.name)
            guard !name.isEmpty else { continue }
            if var existing = totalsByName[name] {
                existing.bytes &+= bytes
                totalsByName[name] = existing
            } else {
                totalsByName[name] = (bytes: bytes, firstIndex: index)
            }
        }
        return
            totalsByName
            .sorted { lhs, rhs in
                if lhs.value.bytes != rhs.value.bytes { return lhs.value.bytes > rhs.value.bytes }
                return lhs.value.firstIndex < rhs.value.firstIndex
            }
            .map(\.key)
    }

    /// Concise display name derived solely from a static catalog rule name.
    static func conciseRuleName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        for suffix in [" package cache", " cache"] {
            if trimmed.count > suffix.count, trimmed.lowercased().hasSuffix(suffix) {
                let shortened = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !shortened.isEmpty { return shortened }
            }
        }
        return trimmed
    }

    #if DEBUG
        /// Synthetic Clean summary states for Gallery and `-WholeDebugClean` screenshots. Contains no real scan data.
        public static func debugSample(mode: String, now: Date = Date()) -> CleanSummaryPresentation {
            let groups: [CleanTotals.Group] = [
                .init(
                    id: "xcode", name: "Xcode build data", symbol: "hammer", tier: .safe,
                    bytes: 24_200_000_000, items: 4, unknownSizeItems: 0),
                .init(
                    id: "browsers", name: "Browser caches", symbol: "globe", tier: .safe,
                    bytes: 8_400_000_000, items: 3, unknownSizeItems: 0),
                .init(
                    id: "packages", name: "Package caches", symbol: "shippingbox", tier: .safe,
                    bytes: 3_100_000_000, items: 2, unknownSizeItems: 0),
                .init(
                    id: "logs", name: "Build caches", symbol: "wrench", tier: .safe,
                    bytes: 1_500_000_000, items: 2, unknownSizeItems: 0),
            ]
            let normalTotals = CleanTotals(
                eligible: .init(
                    safeBytes: 37_200_000_000, reviewBytes: 6_400_000_000,
                    safeItems: 11, reviewItems: 5, unknownSizeItems: 0),
                selected: .init(
                    safeBytes: 37_200_000_000, reviewBytes: 0,
                    estimatedDeletedBytes: 37_200_000_000, estimatedTrashedBytes: 0,
                    items: 11, unknownSizeItems: 0, groups: groups),
                blocked: .init(bytes: 2_100_000_000, items: 2, unknownSizeItems: 0),
                reportOnly: .init(bytes: 1_900_000_000, items: 1, unknownSizeItems: 0))
            let emptyTotals = CleanTotals(
                eligible: .init(safeBytes: 0, reviewBytes: 0, safeItems: 0, reviewItems: 0, unknownSizeItems: 0),
                selected: .init(
                    safeBytes: 0, reviewBytes: 0, estimatedDeletedBytes: 0, estimatedTrashedBytes: 0,
                    items: 0, unknownSizeItems: 0, groups: []),
                blocked: .init(bytes: 0, items: 0, unknownSizeItems: 0),
                reportOnly: .init(bytes: 0, items: 0, unknownSizeItems: 0))

            let sizes: [(rule: String, name: String, bytes: UInt64)] = [
                ("xcode-derived-data", "Xcode derived data", 24_200_000_000),
                ("chrome-cache", "Google Chrome cache", 8_400_000_000),
                ("npm-cache", "npm package cache", 3_100_000_000),
                ("go-build-cache", "Go build cache", 1_500_000_000),
            ]
            let completeCoverage =
                sizes.map {
                    CleanCoverage(
                        rule: $0.rule, name: $0.name, status: .complete, omittedCount: 0, tier: .safe,
                        disposal: .delete, eligibleSafeBytes: $0.bytes)
                } + [
                    CleanCoverage(
                        rule: "old-downloads", name: "Old Downloads", status: .complete,
                        reason: nil, omittedCount: 0, tier: .review, disposal: .trash)
                ]

            switch mode {
            case "missing":
                return CleanSummaryPresentation(
                    preset: .balanced, summary: nil, isChecking: false, failure: nil, now: now)
            case "checking":
                return CleanSummaryPresentation(
                    preset: .balanced, summary: nil, isChecking: true, failure: nil, now: now)
            case "failed":
                return CleanSummaryPresentation(
                    preset: .balanced, summary: nil, isChecking: false, failure: .failed, now: now)
            case "skipped":
                let coverage = [
                    CleanCoverage(
                        rule: "chrome-cache", name: "Google Chrome cache", status: .complete,
                        reason: nil, omittedCount: 0, tier: .safe, disposal: .delete,
                        blockedReasons: [.init(reason: .appRunning, count: 2)]),
                    CleanCoverage(
                        rule: "firefox-cache", name: "Firefox cache", status: .complete,
                        reason: nil, omittedCount: 0, tier: .safe, disposal: .delete,
                        blockedReasons: [.init(reason: .appRunning, count: 1)]),
                    CleanCoverage(
                        rule: "user-logs", name: "User logs", status: .complete,
                        reason: nil, omittedCount: 0, tier: .review, disposal: .reportOnly),
                ]
                let skippedTotals = CleanTotals(
                    eligible: .init(safeBytes: 0, reviewBytes: 0, safeItems: 0, reviewItems: 0, unknownSizeItems: 0),
                    selected: .init(
                        safeBytes: 0, reviewBytes: 0, estimatedDeletedBytes: 0, estimatedTrashedBytes: 0,
                        items: 0, unknownSizeItems: 0, groups: []),
                    blocked: .init(bytes: 2_100_000_000, items: 3, unknownSizeItems: 0),
                    reportOnly: .init(bytes: 0, items: 0, unknownSizeItems: 0))
                let summary = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-60),
                    complete: true, coverage: coverage, totals: skippedTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: summary, isChecking: false, failure: nil, now: now)
            case "stale":
                let old = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-24 * 60),
                    complete: true, coverage: completeCoverage, totals: normalTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: old, isChecking: true, failure: nil, now: now)
            case "unknown":
                var unknownGroups = groups
                unknownGroups[0].unknownSizeItems = 1
                let unknownTotals = CleanTotals(
                    eligible: .init(
                        safeBytes: 37_200_000_000, reviewBytes: 6_400_000_000,
                        safeItems: 12, reviewItems: 6, unknownSizeItems: 2),
                    selected: .init(
                        safeBytes: 37_200_000_000, reviewBytes: 0,
                        estimatedDeletedBytes: 37_200_000_000, estimatedTrashedBytes: 0,
                        items: 12, unknownSizeItems: 1, groups: unknownGroups),
                    blocked: .init(bytes: 0, items: 0, unknownSizeItems: 0),
                    reportOnly: .init(bytes: 0, items: 0, unknownSizeItems: 0))
                let summary = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-90),
                    complete: true, coverage: completeCoverage, totals: unknownTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: summary, isChecking: false, failure: nil, now: now)
            case "permission":
                let coverage = [
                    CleanCoverage(
                        rule: "xcode-derived", name: "Xcode DerivedData", status: .complete,
                        reason: nil, omittedCount: 0, tier: .safe, disposal: .delete),
                    CleanCoverage(
                        rule: "old-downloads", name: "Old Downloads", status: .needsPermission,
                        reason: .readFailed, omittedCount: nil, tier: .review, disposal: .trash),
                ]
                let summary = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-60),
                    complete: false, coverage: coverage, totals: normalTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: summary, isChecking: false, failure: nil, now: now)
            case "partial":
                let coverage = [
                    CleanCoverage(
                        rule: "xcode-derived", name: "Xcode DerivedData", status: .incomplete,
                        reason: .overBudget, omittedCount: 12, tier: .safe, disposal: .delete),
                    CleanCoverage(
                        rule: "old-downloads", name: "Old Downloads", status: .incomplete,
                        reason: .overBudget, omittedCount: 3, tier: .review, disposal: .trash),
                ]
                let summary = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-120),
                    complete: false, coverage: coverage, totals: emptyTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: summary, isChecking: false, failure: nil, now: now)
            case "empty":
                let summary = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-30),
                    complete: true,
                    coverage: [completeCoverage[0]].map { entry in
                        var entry = entry
                        entry.eligibleSafeBytes = nil
                        return entry
                    }, totals: emptyTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: summary, isChecking: false, failure: nil, now: now)
            default:
                let summary = CleanPlanSummary(
                    preset: .balanced, checkedAt: now.addingTimeInterval(-120),
                    complete: true, coverage: completeCoverage, totals: normalTotals)
                return CleanSummaryPresentation(
                    preset: .balanced, summary: summary, isChecking: false, failure: nil, now: now)
            }
        }
    #endif
}

/// One place showing the Clean summary. The popover and the window can show it at once, so each is counted on its own:
/// a refresh runs while any is open, and only the last one to close cancels it.
public struct CleanSummaryViewer: Hashable, Sendable {
    public enum Surface: Hashable, Sendable { case popover, window }

    public let surface: Surface
    /// Tells a popover that's fading out from one opened meanwhile: its late close never ends the new one's refresh.
    private let id = UUID()

    public init(_ surface: Surface) { self.surface = surface }
}

/// Passive lifecycle controller for the Clean summary inside Disk, in the popover and the window (#44).
///
/// - Shows the remembered preset's last summary immediately on `open(_:)`, without changing `CleanPresetSetting`.
/// - Refreshes in the background only when the summary is missing or older than `maxAge` (~15 minutes).
/// - Never scans while no viewer is open; the last `close` cancels any in-flight refresh and keeps the previous summary.
/// - Creates no session, adds no log entry, takes no live plan slot, starts no timer, and never prompts for permissions.
@MainActor
public final class CleanSummaryController {
    private let readPreset: () -> CleanPreset
    private let loadLast: (CleanPreset) -> CleanPlanSummary?
    private let refresh: @Sendable (CleanPreset) async throws -> CleanPlanSummary
    private let now: () -> Date
    private let maxAge: TimeInterval

    public private(set) var preset: CleanPreset
    public private(set) var summary: CleanPlanSummary?
    public private(set) var isChecking = false
    public private(set) var lastFailure: CleanSummaryFailure?
    public private(set) var lastOpenedAt: Date

    public var onChange: (() -> Void)?

    private var refreshTask: Task<Void, Never>?
    private var refreshToken: UInt64 = 0
    private var invalidatePrepared: () -> Void = {}
    private var needsScanRefresh = false
    /// The newest summary there was when a scan made them old: only one checked after it ends `needsScanRefresh`.
    private var invalidatedAt = Date.distantPast
    private var folderBytes: ((String, CleanPlanSummary) -> UInt64?)?

    public func quickCleanBytes(in folder: String) -> UInt64? {
        guard let summary, !isChecking, lastFailure == nil, !needsScanRefresh,
            now().timeIntervalSince(summary.checkedAt) < maxAge
        else { return nil }
        return folderBytes?(folder, summary)
    }

    public func invalidateForScan() {
        cancelRefresh()
        invalidatePrepared()
        needsScanRefresh = true
        invalidatedAt = max(
            invalidatedAt, summary?.checkedAt ?? .distantPast, loadLast(preset)?.checkedAt ?? .distantPast)
        isChecking = false
        lastFailure = nil
        if let viewer = viewers.first { open(viewer) }
    }

    /// An app a Safe rule guards opened or quit: the last measurement has the old open apps. It goes now, before any
    /// preview can reuse it, and a check still measuring keeps nothing for one. The summary's own check waits for
    /// `invalidateForScan`, which the caller may hold back while apps settle.
    public func applicationOpenedOrQuit() { invalidatePrepared() }

    private var viewers: Set<CleanSummaryViewer> = []

    public init(
        readPreset: @escaping () -> CleanPreset,
        loadLast: @escaping (CleanPreset) -> CleanPlanSummary?,
        refresh: @escaping @Sendable (CleanPreset) async throws -> CleanPlanSummary,
        now: @escaping () -> Date = { Date() },
        maxAge: TimeInterval = Double(CleanPlans.lifetime.components.seconds)
    ) {
        self.readPreset = readPreset
        self.loadLast = loadLast
        self.refresh = refresh
        self.now = now
        self.maxAge = maxAge
        let initialPreset = readPreset()
        preset = initialPreset
        summary = loadLast(initialPreset)
        lastOpenedAt = now()
    }

    public convenience init(
        service: CleanPlanService,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { Date() },
        maxAge: TimeInterval = Double(CleanPlans.lifetime.components.seconds)
    ) {
        self.init(
            readPreset: { CleanPresetSetting(defaults: defaults).preset },
            loadLast: { service.lastSummary($0) },
            refresh: { try await service.refreshSummary($0) },
            now: now,
            maxAge: maxAge)
        invalidatePrepared = service.invalidatePrepared
        folderBytes = service.quickCleanBytes
    }

    #if DEBUG
        /// Debug-only initializer that can target `CleanPlanFixture` for testing Review figures before #46/#47.
        public convenience init(
            service: CleanPlanService,
            fixture useFixture: Bool,
            defaults: UserDefaults = .standard,
            now: @escaping () -> Date = { Date() },
            maxAge: TimeInterval = Double(CleanPlans.lifetime.components.seconds)
        ) {
            self.init(
                readPreset: { CleanPresetSetting(defaults: defaults).preset },
                loadLast: { useFixture ? nil : service.lastSummary($0) },
                refresh: { try await service.refreshSummary($0, fixture: useFixture) },
                now: now,
                maxAge: maxAge)
            invalidatePrepared = service.invalidatePrepared
        }
    #endif

    /// Called when `viewer` shows the summary. Loads the remembered preset's last summary immediately, and refreshes
    /// passively only if it is missing or older than `maxAge`. Calling it again for an open viewer (the window coming
    /// forward) checks the age again, but doesn't retry a failed check: showing it anew does.
    public func open(_ viewer: CleanSummaryViewer, forceRefresh: Bool = false) {
        let isNew = viewers.insert(viewer).inserted
        if !forceRefresh, !isNew, lastFailure != nil { return }
        let currentPreset = readPreset()
        let current = now()
        lastOpenedAt = current

        if currentPreset != preset {
            cancelRefresh()
            preset = currentPreset
        }

        let cached = loadLast(currentPreset)
        if let cached {
            summary = cached
        } else if summary?.preset != currentPreset {
            summary = nil
        }

        let isFresh = summary.map { current.timeIntervalSince($0.checkedAt) < maxAge } ?? false
        // The persisted summary has totals only. Rebuild folder attribution once when Disk first needs it.
        let needsFolders =
            viewer.surface == .window && folderBytes != nil && lastFailure == nil
            && summary.map { summary in
                let positive =
                    summary.totals.eligible.safeBytes > 0
                    || summary.coverage.contains { ($0.openAppSafeBytes ?? 0) > 0 }
                return positive && folderBytes?("/", summary) == nil
            } == true
        if isFresh && !needsFolders && !needsScanRefresh && !forceRefresh && refreshTask == nil {
            lastFailure = nil
            isChecking = false
            onChange?()
            return
        }

        // Already refreshing for this preset: keep going.
        if refreshTask != nil {
            onChange?()
            return
        }

        lastFailure = nil
        isChecking = true
        refreshToken &+= 1
        let token = refreshToken
        let runRefresh = refresh
        onChange?()

        refreshTask = Task { [weak self] in
            do {
                let updated = try await runRefresh(currentPreset)
                guard !Task.isCancelled, let self, self.refreshToken == token else { return }
                self.needsScanRefresh = false
                self.summary = updated
                self.lastFailure = nil
                self.isChecking = false
                self.lastOpenedAt = self.now()
                self.refreshTask = nil
                self.onChange?()
            } catch is CancellationError {
                // Closing mid-refresh cancels the task and preserves the previous summary.
                guard let self, self.refreshToken == token else { return }
                self.isChecking = false
                self.refreshTask = nil
                self.onChange?()
            } catch {
                guard !Task.isCancelled, let self, self.refreshToken == token else { return }
                self.lastFailure = CleanSummaryFailure(error: error)
                self.isChecking = false
                self.lastOpenedAt = self.now()
                self.refreshTask = nil
                self.onChange?()
            }
        }
    }

    /// Shows the preset's saved summary if it's newer, after the review made a plan. It never starts a check.
    public func reload() {
        guard refreshTask == nil, let saved = loadLast(preset), saved.checkedAt >= summary?.checkedAt ?? .distantPast
        else { return }
        summary = saved
        if saved.checkedAt > invalidatedAt { needsScanRefresh = false }
        lastFailure = nil
        lastOpenedAt = now()
        onChange?()
    }

    /// Called when `viewer` stops showing the summary. The last one out cancels any in-flight refresh, keeping the
    /// previous summary intact. Closing a viewer that isn't open does nothing.
    public func close(_ viewer: CleanSummaryViewer) {
        guard viewers.remove(viewer) != nil else { return }
        stopIfUnseen()
    }

    /// Closes every viewer on `surface`, when the whole surface goes (the popover closing).
    public func close(_ surface: CleanSummaryViewer.Surface) {
        let open = viewers.filter { $0.surface == surface }
        guard !open.isEmpty else { return }
        viewers.subtract(open)
        stopIfUnseen()
    }

    private func stopIfUnseen() {
        guard viewers.isEmpty else { return }
        cancelRefresh()
        if isChecking {
            isChecking = false
            onChange?()
        }
    }

    public func presentation(now overrideNow: Date? = nil) -> CleanSummaryPresentation {
        CleanSummaryPresentation(
            preset: preset, summary: needsScanRefresh ? nil : summary, isChecking: isChecking, failure: lastFailure,
            now: overrideNow ?? lastOpenedAt, maxAge: maxAge)
    }

    private func cancelRefresh() {
        refreshToken &+= 1
        refreshTask?.cancel()
        refreshTask = nil
    }
}
