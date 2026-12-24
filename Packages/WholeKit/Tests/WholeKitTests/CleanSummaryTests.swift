import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct CleanSummaryTests {
    private let baseNow = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeTotals(
        eligibleSafe: UInt64 = 12_000_000_000,
        eligibleReview: UInt64 = 5_000_000_000,
        safeItems: Int = 4,
        reviewItems: Int = 3,
        eligibleUnknown: Int = 0,
        selectedSafe: UInt64? = nil,
        selectedReview: UInt64 = 0,
        blockedBytes: UInt64 = 9_000_000_000,
        reportOnlyBytes: UInt64 = 7_000_000_000,
        groups: [CleanTotals.Group]? = nil
    ) -> CleanTotals {
        let defaultGroups: [CleanTotals.Group] = [
            .init(
                id: "xcode", name: "Xcode build data", symbol: "hammer", tier: .safe,
                bytes: 7_000_000_000, items: 2, unknownSizeItems: 0),
            .init(
                id: "browsers", name: "Browser caches", symbol: "globe", tier: .safe,
                bytes: 3_000_000_000, items: 1, unknownSizeItems: 0),
            .init(
                id: "packages", name: "Package caches", symbol: "shippingbox", tier: .safe,
                bytes: 2_000_000_000, items: 1, unknownSizeItems: 0),
            .init(
                id: "downloads", name: "Old Downloads", symbol: "arrow.down.circle", tier: .review,
                bytes: eligibleReview, items: reviewItems, unknownSizeItems: 0),
        ]
        let chosenSafe = selectedSafe ?? eligibleSafe
        return CleanTotals(
            eligible: .init(
                safeBytes: eligibleSafe, reviewBytes: eligibleReview,
                safeItems: safeItems, reviewItems: reviewItems, unknownSizeItems: eligibleUnknown),
            selected: .init(
                safeBytes: chosenSafe, reviewBytes: selectedReview,
                estimatedDeletedBytes: chosenSafe, estimatedTrashedBytes: selectedReview,
                items: safeItems, unknownSizeItems: 0, groups: groups ?? defaultGroups),
            blocked: .init(bytes: blockedBytes, items: blockedBytes > 0 ? 2 : 0, unknownSizeItems: 0),
            reportOnly: .init(bytes: reportOnlyBytes, items: reportOnlyBytes > 0 ? 1 : 0, unknownSizeItems: 0))
    }

    // MARK: - Totals separation, Balanced Review, blocked/reportOnly exclusion, unknown sizes

    @Test func safeAndReviewStaySeparateAndBalancedShowsEligibleReview() {
        // Balanced ticks only Safe (selected.reviewBytes == 0), while eligible.reviewBytes is 5 GB.
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-120), complete: true, coverage: [],
            totals: makeTotals(
                eligibleSafe: 12_000_000_000, eligibleReview: 5_000_000_000,
                selectedSafe: 12_000_000_000, selectedReview: 0,
                blockedBytes: 9_000_000_000, reportOnlyBytes: 7_000_000_000))
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)

        #expect(view.kind == .ready)
        #expect(view.readyBytes == 12_000_000_000)
        #expect(view.reviewBytes == 5_000_000_000)
        #expect(view.readyText == DiskFormat.bytes(12_000_000_000))
        #expect(view.reviewText == DiskFormat.bytes(5_000_000_000))
        // Neither total includes blocked (9 GB), reportOnly (7 GB), or the other tier (17 GB).
        #expect(view.readyText != DiskFormat.bytes(17_000_000_000))
        #expect(view.readyText != DiskFormat.bytes(21_000_000_000))
        #expect(view.reviewText != DiskFormat.bytes(0))
        #expect(view.reviewText != DiskFormat.bytes(12_000_000_000))

        // The note names only Safe groups (never the Review group "Old Downloads"), and repeats no amount.
        #expect(view.note == "Xcode build data, Browser caches and 1 more")
    }

    @Test func unknownOnlyCachesStillOfferCheck() {
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow, complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 0, eligibleReview: 0, safeItems: 1, reviewItems: 0, eligibleUnknown: 1))
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)
        #expect(view.offersCheck && view.safeHasUnknownSizes)
    }

    @Test func unknownSizesReadAtLeast() {
        let safeGroups: [CleanTotals.Group] = [
            .init(
                id: "xcode", name: "Xcode build data", symbol: "hammer", tier: .safe,
                bytes: 10_000_000_000, items: 2, unknownSizeItems: 1)
        ]
        // 1 unknown in Safe (from safeGroups) + 1 unknown in Review (eligibleUnknown == 2).
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-60), complete: true, coverage: [],
            totals: makeTotals(
                eligibleSafe: 10_000_000_000, eligibleReview: 3_000_000_000,
                safeItems: 2, reviewItems: 2, eligibleUnknown: 2, groups: safeGroups))
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)

        #expect(view.safeHasUnknownSizes)
        #expect(view.reviewHasUnknownSizes)
        #expect(view.readyText == "at least \(DiskFormat.bytes(10_000_000_000))")
        #expect(view.reviewText == "at least \(DiskFormat.bytes(3_000_000_000))")
        #expect(view.note == "Xcode build data")
    }

    // MARK: - Distinct non-ready states (never shown as 0 or "nothing to clean")

    @Test func missingStalePartialNeedsPermissionAndFailedAreDistinctAndNeverZero() {
        let missing = CleanSummaryPresentation(
            preset: .balanced, summary: nil, isChecking: false, failure: nil, now: baseNow)
        #expect(missing.kind == .missing)
        #expect(missing.readyText == MonitorFormat.missing)
        #expect(missing.reviewText == MonitorFormat.missing)
        #expect(!missing.readyText.contains("0"))
        #expect(!(missing.note ?? "").lowercased().contains("nothing"))

        let checking = CleanSummaryPresentation(
            preset: .balanced, summary: nil, isChecking: true, failure: nil, now: baseNow)
        #expect(checking.kind == .checkingInitial)
        #expect(checking.readyText == MonitorFormat.missing)
        #expect(checking.reviewText == MonitorFormat.missing)
        #expect(checking.status() == "Checking…")

        let failed = CleanSummaryPresentation(
            preset: .balanced, summary: nil, isChecking: false, failure: .failed, now: baseNow)
        #expect(failed.kind == .failed)
        #expect(failed.readyText == MonitorFormat.missing)
        #expect(failed.reviewText == MonitorFormat.missing)
        #expect(failed.isError)
        #expect(!(failed.note ?? "").lowercased().contains("nothing"))

        // Stale summary (> 15 min old): stays distinct, keeps old amounts, marks out of date.
        let oldSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-20 * 60), complete: true, coverage: [],
            totals: makeTotals())
        let stale = CleanSummaryPresentation(
            preset: .balanced, summary: oldSummary, isChecking: false, failure: nil, now: baseNow)
        #expect(stale.kind == .ready)
        #expect(stale.isStale)
        #expect(stale.status() == "Checked 20 min ago · Out of date")
        #expect(stale.readyText == DiskFormat.bytes(12_000_000_000))
        // The window's own words for when: a clock time.
        #expect(stale.status(checked: "at 14:32") == "Checked at 14:32 · Out of date")

        let refreshing = CleanSummaryPresentation(
            preset: .balanced, summary: oldSummary, isChecking: true, failure: nil, now: baseNow)
        #expect(refreshing.status() == "Checked 20 min ago · Checking…")
        #expect(!refreshing.isError)
        let refreshFailed = CleanSummaryPresentation(
            preset: .balanced, summary: oldSummary, isChecking: false, failure: .timeout, now: baseNow)
        #expect(refreshFailed.status() == "Checked 20 min ago · Refresh failed")
        #expect(refreshFailed.isError)
        #expect(refreshFailed.readyText == DiskFormat.bytes(12_000_000_000))

        // Partial (overBudget) with 0 known bytes: MUST NOT show "0 B" or "nothing to clean".
        let zeroTotals = makeTotals(
            eligibleSafe: 0, eligibleReview: 0, safeItems: 0, reviewItems: 0,
            selectedSafe: 0, selectedReview: 0, blockedBytes: 0, reportOnlyBytes: 0, groups: [])
        let partialSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: false,
            coverage: [
                CleanCoverage(
                    rule: "xcode-derived", name: "Xcode DerivedData", status: .incomplete,
                    reason: .overBudget, omittedCount: 5)
            ],
            totals: zeroTotals)
        let partial = CleanSummaryPresentation(
            preset: .balanced, summary: partialSummary, isChecking: false, failure: nil, now: baseNow
        )
        #expect(partial.coverage == .partial(1))
        #expect(partial.readyText == MonitorFormat.missing)
        #expect(partial.reviewText == MonitorFormat.missing)
        #expect(partial.partialNotice != nil)
        #expect(!partial.showsPermissionsLink)
        #expect(!(partial.note ?? "").lowercased().contains("nothing"))

        // Needs permission with 0 known bytes: distinct from partial, never shown as 0.
        let permissionSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: false,
            coverage: [
                CleanCoverage(
                    rule: "old-downloads", name: "Old Downloads", status: .needsPermission,
                    reason: .readFailed, omittedCount: nil)
            ],
            totals: zeroTotals)
        let needsPermission = CleanSummaryPresentation(
            preset: .balanced, summary: permissionSummary, isChecking: false, failure: nil,
            now: baseNow)
        #expect(needsPermission.coverage == .needsPermission(1))
        #expect(needsPermission.readyText == MonitorFormat.missing)
        #expect(needsPermission.reviewText == MonitorFormat.missing)
        #expect(needsPermission.partialNotice?.contains("Full Disk Access") == true)
        #expect(needsPermission.showsPermissionsLink)
        #expect(!(needsPermission.note ?? "").lowercased().contains("nothing"))

        // Only a COMPLETE summary with verified Safe and Review coverage and 0 bytes says "Nothing to clean".
        let supportedCoverage = [
            CleanCoverage(
                rule: "xcode-derived", name: "Xcode DerivedData", status: .complete,
                reason: nil, omittedCount: 0, tier: .safe, disposal: .delete),
            CleanCoverage(
                rule: "old-downloads", name: "Old Downloads", status: .complete,
                reason: nil, omittedCount: 0, tier: .review, disposal: .trash),
        ]
        let completeEmpty = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: true,
            coverage: supportedCoverage, totals: zeroTotals)
        let empty = CleanSummaryPresentation(
            preset: .balanced, summary: completeEmpty, isChecking: false, failure: nil, now: baseNow)
        #expect(empty.coverage == .complete)
        #expect(empty.safeAvailability == .complete)
        #expect(empty.reviewAvailability == .complete)
        #expect(empty.showsReview)
        #expect(empty.readyText == "0 B")
        #expect(empty.reviewText == "0 B")
        #expect(empty.note == "Nothing to clean right now.")

        // A legacy or metadata-less summary with 0 bytes never claims "0 B" or "Nothing to clean".
        let legacyEmpty = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: true, coverage: [],
            totals: zeroTotals)
        let legacyEmptyView = CleanSummaryPresentation(
            preset: .balanced, summary: legacyEmpty, isChecking: false, failure: nil, now: baseNow)
        #expect(legacyEmptyView.safeAvailability == .unknown)
        #expect(legacyEmptyView.reviewAvailability == .unknown)
        #expect(legacyEmptyView.showsReview)
        #expect(legacyEmptyView.readyText == MonitorFormat.missing)
        #expect(legacyEmptyView.reviewText == MonitorFormat.missing)
        #expect(legacyEmptyView.note == nil)
    }

    // MARK: - General tier availability from actual catalog/rule coverage

    @Test func shippedCatalogHasNoReviewTrashRulesAndAvoidsMisleadingZero() async throws {
        let catalog = try ShippedCatalog.load()
        var template = Array((NSTemporaryDirectory() + "/whole-shipped-summary-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template), let resolved = realpath(made, nil) else { throw POSIXError(.EIO) }
        defer { free(resolved) }
        let home = String(cString: resolved)
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/.Trash", withIntermediateDirectories: true)

        let sources = CleanProcessCheck.Sources(
            apps: { .init([]) }, processes: { .init([]) }, resolve: { .path($0) },
            fileIdentity: { _ in .missing }, readlink: { _ in .absent }, probe: { _ in ESRCH },
            hostname: { nil }, protected: { _ in false })
        let store = CleanPlanSummaryStore(load: { _ in nil }, save: { _ in })

        let matcher = CleanRuleMatcher(
            testHome: home, sources: sources,
            simulators: { Data(#"{"devices":{}}"#.utf8) },
            runtimes: { .data(Data("{}".utf8)) },
            exists: { _ in false })

        // 1. Empty home with full access: Safe is real 0 B; Review is unavailable (not 0 B), note never claims
        //    "nothing to clean" or "nothing to review".
        let fullPlanner = CleanPlanner(
            testHome: home, catalog: catalog, matcher: matcher, canOpen: { _ in true })
        let fullPlans = CleanPlans(planner: fullPlanner, summaries: store)
        let emptySummary = try await fullPlans.refreshSummary(.balanced)
        #expect(emptySummary.complete)
        #expect(emptySummary.coverage.count == catalog.rules.count)
        #expect(emptySummary.coverage.allSatisfy { $0.tier != nil && $0.disposal != nil })

        let emptyView = CleanSummaryPresentation(
            preset: .balanced, summary: emptySummary, isChecking: false, failure: nil, now: emptySummary.checkedAt)
        #expect(emptyView.safeAvailability == .complete)
        #expect(emptyView.reviewAvailability == .unavailable)
        #expect(!emptyView.showsReview)
        #expect(emptyView.readyBytes == 0)
        #expect(emptyView.readyText == "0 B")
        #expect(emptyView.reviewBytes == nil)
        #expect(emptyView.reviewText == MonitorFormat.missing)
        #expect(emptyView.note == "Nothing ready to clean automatically.")
        #expect(!(emptyView.note ?? "").lowercased().contains("review"))

        // 2. Same shipped catalog without Full Disk Access: Trash (reportOnly) needs permission, while all Safe rules
        //    still complete. Review remains unavailable, partial notice shows, note stays nil.
        let restrictedPlanner = CleanPlanner(
            testHome: home, catalog: catalog, matcher: matcher, canOpen: { _ in false })
        let restrictedPlans = CleanPlans(planner: restrictedPlanner, summaries: store)
        let restrictedSummary = try await restrictedPlans.refreshSummary(.balanced)
        let restrictedView = CleanSummaryPresentation(
            preset: .balanced, summary: restrictedSummary, isChecking: false, failure: nil,
            now: restrictedSummary.checkedAt)
        #expect(restrictedView.coverage == .needsPermission(1))
        #expect(restrictedView.safeAvailability == .complete)
        #expect(restrictedView.reviewAvailability == .unavailable)
        #expect(!restrictedView.showsReview)
        #expect(restrictedView.readyText == "0 B")
        #expect(restrictedView.reviewBytes == nil)
        #expect(restrictedView.reviewText == MonitorFormat.missing)
        #expect(restrictedView.partialNotice?.contains("Full Disk Access") == true)
        #expect(restrictedView.note == nil)

        // 3. Populated Safe cache on shipped catalog: Safe shows bytes, Review stays unavailable.
        let cacheURL = URL(filePath: home + "/Library/Caches/com.microsoft.VSCode/data")
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: 2_500_000).write(to: cacheURL)

        let populatedSummary = try await fullPlans.refreshSummary(.balanced)
        let populatedView = CleanSummaryPresentation(
            preset: .balanced, summary: populatedSummary, isChecking: false, failure: nil,
            now: populatedSummary.checkedAt)
        #expect(populatedView.safeAvailability == .complete)
        #expect(populatedView.reviewAvailability == .unavailable)
        #expect(!populatedView.showsReview)
        #expect((populatedView.readyBytes ?? 0) > 0)
        #expect(populatedView.reviewBytes == nil)
        #expect(populatedView.reviewText == MonitorFormat.missing)
        #expect(populatedView.note == "Visual Studio Code")
        for folder in [
            "/", home, home + "/Library", home + "/Library/Caches", cacheURL.deletingLastPathComponent().path,
        ] {
            #expect(fullPlans.quickCleanBytes(in: folder, matching: populatedSummary) == populatedView.readyBytes)
        }
        #expect(fullPlans.quickCleanBytes(in: home + "/Library/Cache", matching: populatedSummary) == nil)
        #expect(fullPlans.quickCleanBytes(in: home, matching: emptySummary) == nil)
        fullPlans.invalidatePrepared()
        #expect(fullPlans.quickCleanBytes(in: home, matching: populatedSummary) == nil)
    }

    @Test func partialReviewCoverageNeverShowsZeroAndKeepsSafeAccurate() {
        let zeroTotals = makeTotals(
            eligibleSafe: 0, eligibleReview: 0, safeItems: 0, reviewItems: 0,
            selectedSafe: 0, selectedReview: 0, blockedBytes: 0, reportOnlyBytes: 0, groups: [])
        let coverage = [
            CleanCoverage(
                rule: "vscode-cache", name: "Visual Studio Code cache", status: .complete,
                reason: nil, omittedCount: 0, tier: .safe, disposal: .delete),
            CleanCoverage(
                rule: "old-downloads", name: "Old Downloads", status: .needsPermission,
                reason: .readFailed, omittedCount: nil, tier: .review, disposal: .trash),
        ]
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: false,
            coverage: coverage, totals: zeroTotals)
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)

        #expect(view.safeAvailability == .complete)
        #expect(view.reviewAvailability == .incomplete)
        #expect(view.showsReview)
        #expect(view.readyText == "0 B")
        #expect(view.reviewText == MonitorFormat.missing)
        #expect(view.note == nil)
        #expect(view.partialNotice?.contains("Full Disk Access") == true)
    }

    @Test func legacyCachedSummaryWithoutTierMetadataIsBackwardCompatibleAndHonest() throws {
        // JSON persisted before CleanCoverage recorded tier and disposal.
        let legacyJSON = """
            {
              "preset": "balanced",
              "checkedAt": "2027-01-15T07:58:00Z",
              "complete": true,
              "coverage": [
                {"rule": "vscode-cache", "name": "Visual Studio Code cache", "status": "complete", "omittedCount": 0},
                {"rule": "trash", "name": "Trash", "status": "complete", "omittedCount": 0}
              ],
              "totals": {
                "eligible": {"safeBytes": 12000000000, "reviewBytes": 0, "safeItems": 2, "reviewItems": 0, "unknownSizeItems": 0},
                "selected": {
                  "safeBytes": 12000000000, "reviewBytes": 0,
                  "estimatedDeletedBytes": 12000000000, "estimatedTrashedBytes": 0,
                  "items": 2, "unknownSizeItems": 0,
                  "groups": [
                    {"id": "user-caches", "name": "App and tool caches", "symbol": "shippingbox", "tier": "safe", "bytes": 12000000000, "items": 2, "unknownSizeItems": 0}
                  ]
                },
                "blocked": {"bytes": 0, "items": 0, "unknownSizeItems": 0},
                "reportOnly": {"bytes": 0, "items": 0, "unknownSizeItems": 0}
              }
            }
            """
        let decoded = try WholeJSON.makeDecoder().decode(CleanPlanSummary.self, from: Data(legacyJSON.utf8))
        #expect(decoded.coverage.count == 2)
        #expect(decoded.coverage.allSatisfy { $0.tier == nil && $0.disposal == nil && $0.eligibleSafeBytes == nil })

        let view = CleanSummaryPresentation(
            preset: .balanced, summary: decoded, isChecking: false, failure: nil, now: decoded.checkedAt)
        #expect(view.safeAvailability == .unknown)
        #expect(view.reviewAvailability == .unknown)
        #expect(view.showsReview)
        #expect(view.readyText == DiskFormat.bytes(12_000_000_000))
        // Legacy cached summary without eligibleSafeBytes falls back to Safe group names.
        #expect(view.note == "App and tool caches")
        // Legacy cached summary with reviewBytes == 0 must not show a misleading "0 B".
        #expect(view.reviewText == MonitorFormat.missing)

        // Unknown future tier/disposal values decode safely and stay .unknown rather than .unavailable.
        let futureJSON = legacyJSON.replacingOccurrences(
            of: #""omittedCount": 0}"#,
            with: #""omittedCount": 0, "tier": "futureTier", "disposal": "futureDisposal"}"#)
        let futureDecoded = try WholeJSON.makeDecoder().decode(CleanPlanSummary.self, from: Data(futureJSON.utf8))
        #expect(futureDecoded.coverage.allSatisfy { $0.tier == .unknown && $0.disposal == .unknown })
        let futureView = CleanSummaryPresentation(
            preset: .balanced, summary: futureDecoded, isChecking: false, failure: nil, now: futureDecoded.checkedAt)
        #expect(futureView.reviewAvailability == .unknown)
        #expect(futureView.showsReview)
        #expect(futureView.reviewText == MonitorFormat.missing)
    }

    @Test func fixtureSummaryDerivesSupportedReviewAvailability() async throws {
        let store = CleanPlanSummaryStore(load: { _ in nil }, save: { _ in })
        let plans = try CleanPlanFixture.make(summaries: store)
        let home = try #require(plans.planner.home)
        let summary = try await plans.refreshSummary(.balanced)
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: summary.checkedAt)

        #expect(summary.coverage.allSatisfy { $0.tier != nil && $0.disposal != nil })
        #expect(view.safeAvailability == .incomplete)
        #expect(view.reviewAvailability == .incomplete)
        #expect(view.showsReview)
        #expect((view.readyBytes ?? 0) > 0)
        #expect((view.reviewBytes ?? 0) > 0)
        #expect(view.reviewText == DiskFormat.bytes(summary.totals.eligible.reviewBytes))
        #expect(view.showsPermissionsLink)
        // An open app's caches are offered. One inside another folder isn't, nor are other blocked rules: those are
        // surfaced without duplicating the partial warning.
        #expect(
            view.skippedNotice
                == "1 cache group skipped because its app is open, plus 1 other rule.")
        // Note lists only offered Safe contributors sorted largest first, excluding skipped/Review rules.
        #expect(view.note == "Example tool, Example browser and 1 more")
        #expect(view.contributors.filter(\.isOpen).map(\.name) == ["Example browser"])
        #expect(view.readyBytes == summary.coverage.map(\.offeredSafeBytes).reduce(0, &+))
        let summedSafe = summary.coverage.compactMap(\.eligibleSafeBytes).reduce(0, &+)
        #expect(summedSafe == summary.totals.eligible.safeBytes)

        // Persisted summary JSON is strictly path-free and contains no private names, private labels, or reasonApp.
        let encoded = try String(decoding: WholeJSON.makeEncoder().encode(summary), as: UTF8.self)
        #expect(!encoded.contains(home))
        #expect(!encoded.contains("Library/Caches"))
        #expect(!encoded.contains("Invoice.pdf"))
        #expect(!encoded.contains("Old Downloads item"))
        #expect(!encoded.contains(CleanPlanFixture.runningApp))
        #expect(encoded.contains(#""reason":"appRunning""#))
    }

    // MARK: - Priority 1 skipped-family reporting (#119)

    @Test func runningBlockedFamiliesSuppressNothingToCleanAndShowSkippedNotice() {
        let zeroTotals = makeTotals(
            eligibleSafe: 0, eligibleReview: 0, safeItems: 0, reviewItems: 0,
            selectedSafe: 0, selectedReview: 0, blockedBytes: 2_100_000_000, reportOnlyBytes: 0, groups: [])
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
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: true,
            coverage: coverage, totals: zeroTotals)
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)

        #expect(view.safeAvailability == .complete)
        #expect(view.reviewAvailability == .unavailable)
        #expect(!view.showsReview)
        #expect(view.readyText == "0 B")
        #expect(view.note == nil)
        #expect(view.partialNotice == nil)
        #expect(!view.showsPermissionsLink)
        #expect(view.skippedNotice == "2 cache groups skipped because their apps are open.")
    }

    @Test func unknownBlockedReasonAvoidsFakeZeroAndExplainsUnverifiedRule() throws {
        let zeroTotals = makeTotals(
            eligibleSafe: 0, eligibleReview: 0, safeItems: 0, reviewItems: 0,
            selectedSafe: 0, selectedReview: 0, blockedBytes: 900_000_000, reportOnlyBytes: 0, groups: [])
        let coverage = [
            CleanCoverage(
                rule: "chrome-cache", name: "Google Chrome cache", status: .complete,
                reason: nil, omittedCount: 0, tier: .safe, disposal: .delete,
                blockedReasons: [.init(reason: .processUnknown, count: 1)]),
            CleanCoverage(
                rule: "user-logs", name: "User logs", status: .complete,
                reason: nil, omittedCount: 0, tier: .review, disposal: .reportOnly),
        ]
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: true,
            coverage: coverage, totals: zeroTotals)
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)

        #expect(view.readyText == MonitorFormat.missing)
        #expect(view.note == nil)
        #expect(view.partialNotice == nil)
        #expect(!view.showsPermissionsLink)
        #expect(view.skippedNotice == "Couldn’t verify: Google Chrome cache.")

        // Unknown future blocked reason decodes safely as .unknown and also avoids fake zero.
        let futureJSON = """
            {
              "preset": "balanced",
              "checkedAt": "2027-01-15T07:58:00Z",
              "complete": true,
              "coverage": [
                {
                  "rule": "chrome-cache",
                  "name": "Google Chrome cache",
                  "status": "complete",
                  "omittedCount": 0,
                  "tier": "safe",
                  "disposal": "delete",
                  "blockedReasons": [{"reason": "futureGuard", "count": 1}]
                }
              ],
              "totals": {
                "eligible": {"safeBytes": 0, "reviewBytes": 0, "safeItems": 0, "reviewItems": 0, "unknownSizeItems": 0},
                "selected": {
                  "safeBytes": 0, "reviewBytes": 0,
                  "estimatedDeletedBytes": 0, "estimatedTrashedBytes": 0,
                  "items": 0, "unknownSizeItems": 0, "groups": []
                },
                "blocked": {"bytes": 900000000, "items": 1, "unknownSizeItems": 0},
                "reportOnly": {"bytes": 0, "items": 0, "unknownSizeItems": 0}
              }
            }
            """
        let decoded = try WholeJSON.makeDecoder().decode(CleanPlanSummary.self, from: Data(futureJSON.utf8))
        #expect(decoded.coverage.first?.blockedReasons == [.init(reason: .unknown, count: 1)])
        let futureView = CleanSummaryPresentation(
            preset: .balanced, summary: decoded, isChecking: false, failure: nil, now: decoded.checkedAt)
        #expect(futureView.readyText == MonitorFormat.missing)
        #expect(futureView.note == nil)
        #expect(futureView.skippedNotice == "Couldn’t verify: Google Chrome cache.")
    }

    @Test func incompleteBlockedReasonDoesNotDuplicatePartialNoticeAndLegacyBlockedFallbackWorks() {
        let zeroTotals = makeTotals(
            eligibleSafe: 0, eligibleReview: 0, safeItems: 0, reviewItems: 0,
            selectedSafe: 0, selectedReview: 0, blockedBytes: 500_000_000, reportOnlyBytes: 0, groups: [])
        let partialCoverage = [
            CleanCoverage(
                rule: "chrome-cache", name: "Google Chrome cache", status: .incomplete,
                reason: .readFailed, omittedCount: nil, tier: .safe, disposal: .delete,
                blockedReasons: [.init(reason: .incomplete, count: 2)])
        ]
        let partialSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: false,
            coverage: partialCoverage, totals: zeroTotals)
        let partialView = CleanSummaryPresentation(
            preset: .balanced, summary: partialSummary, isChecking: false, failure: nil, now: baseNow)
        #expect(partialView.partialNotice != nil)
        #expect(!partialView.showsPermissionsLink)
        #expect(partialView.skippedNotice == nil)
        #expect(partialView.note == nil)

        // Legacy summary without blockedReasons, with blocked items and 0 eligible Safe bytes.
        let legacyBlockedSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: true,
            coverage: [
                CleanCoverage(
                    rule: "chrome-cache", name: "Google Chrome cache", status: .complete,
                    reason: nil, omittedCount: 0, tier: .safe, disposal: .delete)
            ],
            totals: zeroTotals)
        let legacyBlockedView = CleanSummaryPresentation(
            preset: .balanced, summary: legacyBlockedSummary, isChecking: false, failure: nil, now: baseNow)
        #expect(legacyBlockedView.note == nil)
        #expect(legacyBlockedView.skippedNotice == "2 items were skipped.")

        #if DEBUG
            let debugSkipped = CleanSummaryPresentation.debugSample(mode: "skipped", now: baseNow)
            #expect(debugSkipped.note == nil)
            #expect(debugSkipped.partialNotice == nil)
            #expect(!debugSkipped.showsPermissionsLink)
            #expect(!debugSkipped.showsReview)
            #expect(debugSkipped.skippedNotice == "2 cache groups skipped because their apps are open.")
        #endif
    }

    // MARK: - Per-rule eligible Safe contributors and concise note

    @Test func shippedCatalogNoteNamesActualSafeContributorsSortedLargestFirst() async throws {
        let catalog = try ShippedCatalog.load()
        var template = Array((NSTemporaryDirectory() + "/whole-contributors-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template), let resolved = realpath(made, nil) else { throw POSIXError(.EIO) }
        defer { free(resolved) }
        let home = String(cString: resolved)
        defer { try? FileManager.default.removeItem(atPath: home) }

        func write(_ rel: String, bytes: Int) throws {
            let url = URL(filePath: home + "/" + rel)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 3, count: bytes).write(to: url)
        }

        // pip (larger) and Visual Studio Code (smaller) share the "App and tool caches" group.
        // Chrome is larger than both and running: blocked in the plan, offered because Quick Clean asks it to quit.
        try write("Library/Caches/pip/wheels/pkg.whl", bytes: 4_000_000)
        try write("Library/Caches/com.microsoft.VSCode/data", bytes: 1_500_000)
        try write("Library/Caches/Google/Chrome/Default/Cache/data", bytes: 9_000_000)

        let runningChrome = RunningApp(
            pid: 42, bundleID: "com.google.Chrome", bundlePath: nil, name: "Google Chrome", policy: .regular)
        let sources = CleanProcessCheck.Sources(
            apps: { .init([runningChrome]) }, processes: { .init([]) }, resolve: { .path($0) },
            fileIdentity: { _ in .missing }, readlink: { _ in .absent }, probe: { _ in ESRCH },
            hostname: { nil }, protected: { _ in false })
        let matcher = CleanRuleMatcher(
            testHome: home, sources: sources,
            simulators: { Data(#"{"devices":{}}"#.utf8) },
            runtimes: { .data(Data("{}".utf8)) },
            exists: { _ in false })
        let store = CleanPlanSummaryStore(load: { _ in nil }, save: { _ in })
        let plans = CleanPlans(
            planner: CleanPlanner(testHome: home, catalog: catalog, matcher: matcher, canOpen: { _ in true }),
            summaries: store)

        let summary = try await plans.refreshSummary(.balanced)
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: summary.checkedAt)

        #expect(view.note == "Google Chrome, pip and 1 more")
        #expect(plans.quickCleanBytes(in: home, matching: summary) == view.readyBytes)
        #expect(view.skippedNotice == nil)
        #expect(view.contributors.first?.isOpen == true)

        let byRule = Dictionary(uniqueKeysWithValues: summary.coverage.map { ($0.rule, $0.eligibleSafeBytes) })
        #expect((byRule["pip-cache"] ?? nil) != nil)
        #expect((byRule["vscode-cache"] ?? nil) != nil)
        #expect((byRule["pip-cache"] ?? 0)! > (byRule["vscode-cache"] ?? 0)!)
        #expect((byRule["chrome-cache"] ?? nil) == nil)
        #expect((byRule["yarn-cache"] ?? nil) == nil)
        #expect(summary.coverage.compactMap(\.eligibleSafeBytes).reduce(0, &+) == summary.totals.eligible.safeBytes)

        // Add two more Safe contributors: note stays bounded to two names plus "and 2 more".
        try write("Library/Caches/Yarn/v6/pkg.tgz", bytes: 500_000)
        try write("Library/Caches/Firefox/Profiles/abcd1234.default-release/cache2/data", bytes: 250_000)
        let fourSummary = try await plans.refreshSummary(.balanced)
        let fourView = CleanSummaryPresentation(
            preset: .balanced, summary: fourSummary, isChecking: false, failure: nil, now: fourSummary.checkedAt)
        #expect(fourView.note == "Google Chrome, pip and 3 more")
        #expect(
            fourSummary.coverage.compactMap(\.eligibleSafeBytes).reduce(0, &+)
                == fourSummary.totals.eligible.safeBytes)

        // Encoded summary JSON includes eligibleSafeBytes and stays strictly path-free.
        let encoded = try String(decoding: WholeJSON.makeEncoder().encode(fourSummary), as: UTF8.self)
        #expect(encoded.contains(#""eligibleSafeBytes""#))
        #expect(!encoded.contains(home))
        #expect(!encoded.contains("Library/Caches"))
    }

    @Test func perRuleEligibleSafeBytesAvoidsDoubleCountingNestedAndHardLinkedItems() async throws {
        var template = Array((NSTemporaryDirectory() + "/whole-nodouble-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template), let resolved = realpath(made, nil) else { throw POSIXError(.EIO) }
        defer { free(resolved) }
        let home = String(cString: resolved)
        defer { try? FileManager.default.removeItem(atPath: home) }

        func write(_ rel: String, bytes: Int) throws -> String {
            let path = home + "/" + rel
            let url = URL(filePath: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 5, count: bytes).write(to: url)
            return path
        }

        // Nested Safe rules: outer contains inner; inner bytes must not be double counted.
        _ = try write("Library/Caches/outer/top.dat", bytes: 1_000_000)
        _ = try write("Library/Caches/outer/inner/sub.dat", bytes: 2_000_000)

        // Hard-linked file shared across two sibling Safe rules: shared inode must be counted once.
        let sharedSrc = try write("Library/Caches/alpha/shared.dat", bytes: 3_000_000)
        let betaDir = home + "/Library/Caches/beta"
        try FileManager.default.createDirectory(atPath: betaDir, withIntermediateDirectories: true)
        try FileManager.default.linkItem(atPath: sharedSrc, toPath: betaDir + "/shared.dat")
        _ = try write("Library/Caches/beta/only.dat", bytes: 500_000)

        let group = CleanRule.Group(id: "user-caches", name: "App and tool caches", symbol: "shippingbox")
        let rules = [
            CleanPlanFixture.rule("outer-rule", "Outer cache", ["~/Library/Caches/outer"], group: group),
            CleanPlanFixture.rule("inner-rule", "Inner cache", ["~/Library/Caches/outer/inner"], group: group),
            CleanPlanFixture.rule("alpha-rule", "Alpha cache", ["~/Library/Caches/alpha"], group: group),
            CleanPlanFixture.rule("beta-rule", "Beta cache", ["~/Library/Caches/beta"], group: group),
        ]
        let sources = CleanProcessCheck.Sources(
            apps: { .init([]) }, processes: { .init([]) }, resolve: { .path($0) },
            fileIdentity: { _ in .missing }, readlink: { _ in .absent }, probe: { _ in ESRCH },
            hostname: { nil }, protected: { _ in false })
        let catalog = CleanCatalog(version: CleanCatalog.supportedVersion, groups: [group], rules: rules)
        let planner = CleanPlanner(
            testHome: home, catalog: catalog, matcher: CleanRuleMatcher(testHome: home, sources: sources),
            canOpen: { _ in true })
        let plans = CleanPlans(planner: planner, summaries: CleanPlanSummaryStore(load: { _ in nil }, save: { _ in }))

        let summary = try await plans.refreshSummary(.balanced)
        let byRule = Dictionary(uniqueKeysWithValues: summary.coverage.map { ($0.rule, $0.eligibleSafeBytes) })

        // Inner is nested in outer, so inner contributes 0 (nil) and is not double-counted.
        #expect((byRule["outer-rule"] ?? nil) != nil)
        #expect((byRule["inner-rule"] ?? nil) == nil)
        // Alpha and Beta share a hard link: Alpha gets the shared file, Beta gets only its unique file.
        let alphaBytes = try #require(byRule["alpha-rule"] ?? nil)
        let betaBytes = try #require(byRule["beta-rule"] ?? nil)
        #expect(alphaBytes > betaBytes)
        // Exact conservation: per-rule sum equals totals.eligible.safeBytes with zero double counting.
        #expect(summary.coverage.compactMap(\.eligibleSafeBytes).reduce(0, &+) == summary.totals.eligible.safeBytes)

        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: summary.checkedAt)
        #expect(view.note == "Outer, Alpha and 1 more")
    }

    @Test func contributorNoteExcludesZeroSkippedAndNonSafeEntries() {
        let coverage = [
            CleanCoverage(
                rule: "zero-rule", name: "Zero cache", status: .complete, omittedCount: 0,
                tier: .safe, disposal: .delete, eligibleSafeBytes: 0),
            CleanCoverage(
                rule: "skipped-rule", name: "Skipped cache", status: .complete, omittedCount: 0,
                tier: .safe, disposal: .delete, blockedReasons: [.init(reason: .appRunning, count: 1)],
                eligibleSafeBytes: nil),
            CleanCoverage(
                rule: "review-rule", name: "Old Downloads", status: .complete, omittedCount: 0,
                tier: .review, disposal: .trash, eligibleSafeBytes: 9_000_000),
            CleanCoverage(
                rule: "empty-name", name: "   ", status: .complete, omittedCount: 0,
                tier: .safe, disposal: .delete, eligibleSafeBytes: 8_000_000),
            CleanCoverage(
                rule: "vscode-cache", name: "Visual Studio Code cache", status: .complete, omittedCount: 0,
                tier: .safe, disposal: .delete, eligibleSafeBytes: 2_000_000),
            CleanCoverage(
                rule: "pip-cache", name: "pip package cache", status: .complete, omittedCount: 0,
                tier: .safe, disposal: .delete, eligibleSafeBytes: 5_000_000),
        ]
        let summary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-30), complete: true,
            coverage: coverage, totals: makeTotals(eligibleSafe: 7_000_000))
        let view = CleanSummaryPresentation(
            preset: .balanced, summary: summary, isChecking: false, failure: nil, now: baseNow)

        #expect(view.note == "pip and Visual Studio Code")
    }

    // MARK: - Passive refresh lifecycle, cancellation, preset preservation

    @Test @MainActor func freshSummaryDoesNotScanAndRepeatedOpenCloseChangesNothing() async {
        let suiteName = "dev.whole.test.cleansummary.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        CleanPresetSetting(preset: .light).save(to: defaults)

        let freshSummary = CleanPlanSummary(
            preset: .light, checkedAt: baseNow.addingTimeInterval(-5 * 60), complete: true, coverage: [],
            totals: makeTotals())
        let refreshCalls = Atomic(0)
        let permissionCalls = Atomic(0)

        let controller = CleanSummaryController(
            readPreset: { CleanPresetSetting(defaults: defaults).preset },
            loadLast: { $0 == .light ? freshSummary : nil },
            refresh: { _ in
                refreshCalls.add(1, ordering: .relaxed)
                return freshSummary
            },
            now: { [baseNow] in baseNow })

        let viewer = CleanSummaryViewer(.popover)
        for _ in 0..<5 {
            controller.open(viewer)
            #expect(!controller.isChecking)
            #expect(controller.summary == freshSummary)
            #expect(controller.preset == .light)
            controller.close(viewer)
        }

        #expect(refreshCalls.load(ordering: .relaxed) == 0)
        #expect(permissionCalls.load(ordering: .relaxed) == 0)
        let done = Gate()
        controller.open(viewer, forceRefresh: true)
        controller.open(viewer, forceRefresh: true)
        #expect(controller.isChecking)
        controller.onChange = { done.open() }
        await done.wait()
        #expect(refreshCalls.load(ordering: .relaxed) == 1)
        #expect(!controller.isChecking)
        controller.close(viewer)
        // Preset setting was never modified.
        #expect(CleanPresetSetting(defaults: defaults).preset == .light)
    }

    @Test @MainActor func closingMidRefreshCancelsAndKeepsOldSummary() async {
        let oldSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-25 * 60), complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 8_000_000_000))
        let started = Gate()
        let cancelled = Gate()
        let newSummary = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow, complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 19_000_000_000))

        let controller = CleanSummaryController(
            readPreset: { .balanced },
            loadLast: { _ in oldSummary },
            refresh: { _ in
                started.open()
                do {
                    try await Task.sleep(for: .seconds(30))
                    return newSummary
                } catch {
                    cancelled.open()
                    throw error
                }
            },
            now: { [baseNow] in baseNow })

        let viewer = CleanSummaryViewer(.popover)
        controller.open(viewer)
        await started.wait()

        // While refreshing, old summary stays visible alongside Checking…
        let midRefresh = controller.presentation()
        #expect(midRefresh.kind == .ready)
        #expect(midRefresh.isChecking)
        #expect(midRefresh.readyBytes == 8_000_000_000)

        // Closing cancels refresh immediately and keeps the old summary intact.
        controller.close(viewer)
        await cancelled.wait()

        let afterClose = controller.presentation()
        #expect(!afterClose.isChecking)
        #expect(afterClose.summaryReadyBytesMatches(8_000_000_000))
    }

    /// After a review makes a plan, the summary above it follows, without a check of its own.
    @Test @MainActor func reloadShowsANewerSavedSummaryWithoutChecking() {
        let old = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-60), complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 8_000_000_000))
        var newer = old
        newer.checkedAt = baseNow
        newer.totals = makeTotals(eligibleSafe: 3_000_000_000)
        let saved = Mutex(old)
        let controller = CleanSummaryController(
            readPreset: { .balanced }, loadLast: { _ in saved.withLock { $0 } },
            refresh: { _ in
                Issue.record("Reloading must not check.")
                throw CancellationError()
            },
            now: { [baseNow] in baseNow })
        saved.withLock { $0 = newer }
        controller.reload()
        #expect(controller.summary == newer && !controller.isChecking)
        // An older one never replaces it.
        saved.withLock { $0 = old }
        controller.reload()
        #expect(controller.summary == newer)
    }

    // MARK: - The popover and the window at once

    /// A controller over a stale summary whose refresh runs until `finish` opens, or ends as `cancelled` is opened.
    @MainActor private func slowController(
        started: Gate, finish: Gate, cancelled: Gate, calls: RefreshCalls
    ) -> CleanSummaryController {
        let stale = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-25 * 60), complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 8_000_000_000))
        let fresh = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow, complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 19_000_000_000))
        return CleanSummaryController(
            readPreset: { .balanced }, loadLast: { _ in stale },
            refresh: { _ in
                calls.count.add(1, ordering: .relaxed)
                started.open()
                await withTaskCancellationHandler {
                    await finish.wait()
                } onCancel: {
                    cancelled.open()
                    finish.open()
                }
                try Task.checkCancellation()
                return fresh
            },
            now: { [baseNow] in baseNow })
    }

    /// A scan made the figures old and the check after it failed: Check's new plan brings them back, but the summary
    /// held before the scan never does.
    @Test(arguments: [true, false])
    @MainActor func aReloadAfterAFailedRescanCheckShowsOnlyANewerSummary(newer saves: Bool) async {
        struct Failure: Error {}
        let old = CleanPlanSummary(
            preset: .balanced, checkedAt: baseNow.addingTimeInterval(-60), complete: true, coverage: [],
            totals: makeTotals(eligibleSafe: 8_000_000_000))
        var newer = old
        newer.checkedAt = baseNow
        newer.totals = makeTotals(eligibleSafe: 3_000_000_000)
        let saved = Mutex(old)
        let controller = CleanSummaryController(
            readPreset: { .balanced }, loadLast: { _ in saved.withLock { $0 } },
            refresh: { _ in throw Failure() }, now: { [baseNow] in baseNow })
        controller.open(CleanSummaryViewer(.popover))
        #expect(controller.presentation().readyBytes == 8_000_000_000)

        let failed = Gate()
        controller.onChange = { if controller.lastFailure != nil { failed.open() } }
        controller.invalidateForScan()
        #expect(await failed.wait(timeout: .seconds(5)))
        controller.onChange = nil

        if saves { saved.withLock { $0 = newer } }
        controller.reload()
        let shown = controller.presentation()
        #expect(controller.lastFailure == nil && !shown.isChecking)
        if saves {
            #expect(shown.kind == .ready && shown.readyBytes == 3_000_000_000)
        } else {
            #expect(shown.readyBytes == nil && shown.kind != .ready)
        }
    }

    private final class RefreshCalls: Sendable { let count = Atomic(0) }

    @Test(arguments: [true, false])
    @MainActor func closingOneSurfaceKeepsTheOthersRefresh(popoverClosesFirst: Bool) async {
        let started = Gate()
        let finish = Gate()
        let cancelled = Gate()
        let calls = RefreshCalls()
        let controller = slowController(started: started, finish: finish, cancelled: cancelled, calls: calls)
        let popover = CleanSummaryViewer(.popover)
        let window = CleanSummaryViewer(.window)

        controller.open(popover)
        controller.open(window)
        await started.wait()
        if popoverClosesFirst { controller.close(.popover) } else { controller.close(window) }
        #expect(controller.isChecking)

        let done = Gate()
        controller.onChange = { done.open() }
        finish.open()
        await done.wait()
        #expect(controller.summary?.totals.eligible.safeBytes == 19_000_000_000)
        #expect(!controller.isChecking)
        // One refresh served both.
        #expect(calls.count.load(ordering: .relaxed) == 1)
    }

    @Test @MainActor func rescanReplacesAnInFlightRefresh() async {
        let (started, finish, cancelled) = (Gate(), Gate(), Gate())
        let calls = RefreshCalls()
        let controller = slowController(started: started, finish: finish, cancelled: cancelled, calls: calls)
        let viewer = CleanSummaryViewer(.popover)
        controller.open(viewer)
        #expect(await started.wait(timeout: .seconds(5)))
        controller.invalidateForScan()
        #expect(await cancelled.wait(timeout: .seconds(5)))
        while controller.isChecking { await Task.yield() }
        #expect(calls.count.load(ordering: .relaxed) == 2)
        controller.close(viewer)
    }

    @Test @MainActor func lastSurfaceToCloseCancels() async {
        let started = Gate()
        let cancelled = Gate()
        let controller = slowController(
            started: started, finish: Gate(), cancelled: cancelled, calls: RefreshCalls())
        let window = CleanSummaryViewer(.window)
        controller.open(CleanSummaryViewer(.popover))
        controller.open(window)
        await started.wait()
        controller.close(window)
        controller.close(.popover)
        await cancelled.wait()
        #expect(!controller.isChecking)
        #expect(controller.summary?.totals.eligible.safeBytes == 8_000_000_000)
    }

    /// The closed popover's view goes only after its fade: by then another may be open.
    @Test @MainActor func aLateCloseOfAnOldPopoverKeepsTheNewOnesRefresh() async {
        let started = Gate()
        let finish = Gate()
        let controller = slowController(
            started: started, finish: finish, cancelled: Gate(), calls: RefreshCalls())
        let old = CleanSummaryViewer(.popover)
        let new = CleanSummaryViewer(.popover)
        controller.open(old)
        controller.close(.popover)
        controller.open(new)
        controller.close(old)
        #expect(controller.isChecking)
        controller.close(new)
        #expect(!controller.isChecking)
    }

    @Test @MainActor func aFailedCheckIsRetriedOnlyWhenShownAnew() async {
        struct Failure: Error {}
        let calls = RefreshCalls()
        let controller = CleanSummaryController(
            readPreset: { .balanced }, loadLast: { _ in nil },
            refresh: { _ in
                calls.count.add(1, ordering: .relaxed)
                throw Failure()
            },
            now: { [baseNow] in baseNow })
        let window = CleanSummaryViewer(.window)
        controller.open(window)
        let failed = Gate()
        controller.onChange = { failed.open() }
        await failed.wait()
        #expect(controller.lastFailure == .failed)

        // The window coming forward again, already showing it.
        controller.open(window)
        #expect(!controller.isChecking)
        #expect(controller.lastFailure == .failed)

        controller.close(window)
        controller.open(window)
        #expect(controller.isChecking)
        controller.close(window)
    }

    // MARK: - Shared CleanPlanService: passive refresh never exhausts live plan capacity or writes OperationsLog

    @Test func passiveRefreshDoesNotExhaustLivePlanCapacityOrWriteOperationsLog() async throws {
        let fixture = try CleanPlanFixture.makeHome()
        let home = fixture.path
        defer { withExtendedLifetime(fixture) {} }
        let saved = Mutex<[CleanPreset: CleanPlanSummary]>([:])
        let store = CleanPlanSummaryStore(
            load: { preset in saved.withLock { $0[preset] } },
            save: { summary in saved.withLock { $0[summary.preset] = summary } })
        let built = Atomic(0)
        // Capacity = 1 live plan!
        let service = CleanPlanService(
            summaries: store, planTimeout: .seconds(60), progressInterval: .zero, loadTimeout: .seconds(60),
            make: {
                built.add(1, ordering: .relaxed)
                return CleanPlans(planner: CleanPlanFixture.planner(home: fixture), summaries: store, capacity: 1)
            })

        // Fill the single live plan slot via IPC clean.plan.
        let reply = await service.respond(
            to: CleanPlanService.planMethod, params: .object(["preset": .string("balanced")]))
        guard case .data(let planValue) = reply else {
            Issue.record("Expected live plan reply, got \(reply)")
            return
        }
        let livePlan = try WholeJSON.decode(CleanPlan.self, from: planValue)
        #expect(built.load(ordering: .relaxed) == 1)

        // A second IPC clean.plan would fail with cleanPlansBusy, proving capacity is full.
        let busyReply = await service.respond(
            to: CleanPlanService.planMethod, params: .object(["preset": .string("balanced")]))
        if case .failure(let error) = busyReply {
            #expect(error.code == .cleanPlansBusy)
        } else {
            Issue.record("Expected cleanPlansBusy when capacity is full")
        }

        // Passive refreshes still succeed repeatedly without exhausting capacity or touching the live plan!
        for _ in 0..<4 {
            let refreshed = try await service.refreshSummary(.balanced)
            #expect(refreshed.preset == .balanced)
            #expect(refreshed.totals.eligible.safeBytes > 0)
            #expect(refreshed.totals.eligible.reviewBytes > 0)
        }

        // Still only one CleanPlans instance was built (shared!).
        #expect(built.load(ordering: .relaxed) == 1)

        // The live plan is still alive and showable.
        let showReply = await service.respond(
            to: CleanPlanService.showMethod, params: .object(["planId": .string(livePlan.id)]))
        if case .data(let shownValue) = showReply {
            let shown = try WholeJSON.decode(CleanPlan.self, from: shownValue)
            #expect(shown.id == livePlan.id)
        } else {
            Issue.record("Live plan should still be intact after passive refreshes")
        }

        // The saved summary is readable via clean.plan.last without scanning.
        let lastSummary = service.lastSummary(.balanced)
        #expect(lastSummary != nil)
        #expect(lastSummary?.totals.eligible.reviewBytes ?? 0 > 0)

        // No OperationsLog directory or entries were created inside the fake home.
        let appSupport = home + "/Library/Application Support"
        #expect(!FileManager.default.fileExists(atPath: appSupport))
    }

    // MARK: - Single clock: no closed-popover disk read

    @Test func closedPopoverPerformsNoDiskReadAndCleanSummaryAddsNoTimer() {
        struct EmptyTemperatures: TemperatureSensing {
            func sample() -> Temperatures? { nil }
        }
        let diskReads = Atomic(0)
        let sampler = MonitorSampler(
            sensors: .init(
                temperatures: EmptyTemperatures(),
                cores: CoreLoadSensor(calls: .init(readCores: { nil })),
                gpu: GPUSensor(calls: .init(performanceStatistics: { [] })),
                memory: MemorySensor(
                    calls: .init(vmPageCounts: { nil }, physicalMemory: { 0 }, pressureLevel: { nil })),
                disk: DiskSensor(
                    calls: .init(capacities: { _ in
                        diskReads.add(1, ordering: .relaxed)
                        return VolumeCapacities(
                            total: 250_000_000_000, available: 80_000_000_000,
                            availableForImportantUsage: 80_000_000_000)
                    }))))

        var state = MonitorState()
        let cadence = SamplingCadence(focused: .seconds(3), base: .seconds(3))

        // Closed popover ticks never request a disk read.
        for _ in 0..<5 {
            if let ticket = state.beginTick(cadence: cadence, readCPU: { 0.25 }) {
                let readings = sampler.sample(ticket.request)
                _ = state.finish(ticket, readings: readings)
            }
        }
        #expect(diskReads.load(ordering: .relaxed) == 0)
        #expect(state.disk == nil)

        // Opening the popover enables detail reads, which read disk on the existing clock.
        state.beginDetail()
        if let ticket = state.beginRead() {
            let readings = sampler.sample(ticket.request)
            _ = state.finish(ticket, readings: readings)
        }
        #expect(diskReads.load(ordering: .relaxed) == 1)
        #expect(state.disk != nil)

        // Closing the popover stops disk reads immediately.
        state.endDetail()
        if let ticket = state.beginTick(cadence: cadence, readCPU: { 0.25 }) {
            let readings = sampler.sample(ticket.request)
            _ = state.finish(ticket, readings: readings)
        }
        #expect(diskReads.load(ordering: .relaxed) == 1)
    }
}

extension CleanSummaryPresentation {
    fileprivate func summaryReadyBytesMatches(_ expected: UInt64) -> Bool {
        kind == .ready && readyBytes == expected
    }
}
