import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct CleanReviewListTests {
    private func list(_ items: [CleanPlanItem]) -> [CleanContributor] {
        CleanReview(.debugSample(items, gaps: [])).contributors
    }

    @Test func onlySelectedSafeItemsReachQuickClean() {
        let trash = CleanPlanItem.Disposal.trash
        var strange = CleanPlanItem.debugSample(5, "Strange", "/h/e", bytes: 5)
        strange.target = .unknown
        var source = CleanPlanItem.debugSample(6, "Source", "/h/f", bytes: 6)
        source.source = .unknown
        let list = list([
            .debugSample(1, "Safe", "/h/a", bytes: 1),
            .debugSample(2, "Review", "/h/b", bytes: 2, tier: .review, disposal: trash, reason: .notTicked),
            .debugSample(3, "Busy", "/h/c", bytes: 3, reason: .appRunning, app: "Example"),
            .debugSample(4, "Report", nil, bytes: 4, tier: .review, disposal: .reportOnly, reason: .reportOnly),
            // The same rule as the safe one: its row must not run it.
            .debugSample(7, "Safe", "/h/g", bytes: 7, reason: .tooRecent, rule: "sample-1"),
            strange, source,
        ])
        #expect(list.map(\.name) == ["Safe"])
        #expect(list.map(\.itemIDs) == [["sample-1"]])
    }

    @Test func sizesAreOrderedAndUnknownOnesAreNeverZero() {
        let list = list([
            .debugSample(1, "Unknown", "/h/a", bytes: nil), .debugSample(2, "Small", "/h/b", bytes: 1_000_000),
            .debugSample(3, "Large", "/h/c", bytes: 5_000_000),
        ])
        #expect(list.map(\.name) == ["Large", "Small", "Unknown"])
        #expect(list[2].size == MonitorFormat.missing)
        #expect(CleanContributor.total(list) == "at least 6.0 MB")
    }

    @Test func partialAndEmptyPlansSaySo() {
        let partial = CleanReview(
            .debugSample(
                [],
                gaps: [
                    .init(rule: "a", name: "A\u{202E}", status: .needsPermission, omittedCount: nil),
                    .init(rule: "b", name: "B", status: .incomplete, reason: .overBudget, omittedCount: 1),
                ]))
        #expect(partial.contributors.isEmpty)
        #expect(partial.gaps.map(\.name) == ["A\\u{202E}", "B"])
        #expect(partial.gaps.map(\.reason) == ["Needs Full Disk Access", "1 smaller item isn’t listed"])
        #expect(list([]).isEmpty)
        #expect(list([.debugSample(1, "Busy", "/h/c", bytes: 1, reason: .tooRecent)]).isEmpty)
    }
}

@Suite @MainActor struct CleanReviewControllerTests {
    private final class Calls: Sendable {
        let sessions = Mutex<[CleanPlanSession]>([])
        var count: Int { sessions.withLock { $0.count } }
    }

    nonisolated private static func plan(session: String? = "s1") -> CleanPlan {
        var plan = CleanPlan.debugSample([.debugSample(1, "Safe", "/h/a", bytes: 1)], gaps: [])
        plan.sessionID = session
        return plan
    }

    /// Waits for `controller` to reach a state `matches` accepts.
    private func wait(_ controller: CleanReviewController, until matches: @escaping (CleanReviewState) -> Bool) async {
        guard !matches(controller.state) else { return }
        let reached = Gate()
        controller.onChange = { if matches(controller.state) { reached.open() } }
        await reached.wait()
        controller.onChange = nil
    }

    nonisolated private func isReady(_ state: CleanReviewState) -> Bool {
        if case .ready(_, expired: false) = state { return true }
        return false
    }

    nonisolated private func isExpired(_ state: CleanReviewState) -> Bool {
        if case .ready(_, expired: true) = state { return true }
        return false
    }

    nonisolated private func isFailed(_ state: CleanReviewState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    @Test func onlyOpeningMakesAPlanAndReopeningShowsTheSameOne() async {
        let calls = Calls()
        let controller = CleanReviewController(readPreset: { .balanced }) { _, session, _ in
            calls.sessions.withLock { $0.append(session) }
            return Self.plan()
        }
        controller.leave()
        controller.close()
        controller.again()
        #expect(calls.count == 0 && controller.state == .closed)

        controller.open()
        await wait(controller, until: isReady)
        // Leaving the page keeps it; asking again does nothing while it's live.
        controller.leave()
        controller.again()
        #expect(isReady(controller.state))
        controller.close()
        #expect(controller.state == .closed)
        controller.open()
        #expect(isReady(controller.state))
        #expect(calls.sessions.withLock { $0 } == [.new])
    }

    @Test func safeDryRunUsesTheInspectedFixturePlanOnce() async throws {
        let summaries = CleanPlanSummaryStore(load: { _ in nil }, save: { _ in })
        let fixture = try CleanPlanFixture.make(summaries: summaries)
        let service = CleanPlanService(summaries: summaries, fixture: { fixture }) {
            throw WholeError(.internal, "This test only uses the fixture.")
        }
        let controller = CleanReviewController(fixtureOf: service, engine: CleanPlanFixture.engine(for: fixture))
        var reports: [[CleanTarget.File]] = []
        controller.onDeleted = { reports.append($0) }
        controller.open()
        await wait(controller) { isReady($0) || isFailed($0) }
        try #require(controller.canRunSafe)
        controller.runSafe()
        controller.runSafe()
        #expect(!controller.canRunSafe)
        #expect(controller.awaitsDeletions)
        await wait(controller) { state in
            if case .finished = state { return true }
            return false
        }
        // A dry run reports too, once, deleting nothing: a disk scan held for it is saved.
        #expect(!controller.awaitsDeletions && reports == [[]])
        guard case .finished(_, let message, _, let cleared) = controller.state else { return }
        #expect(cleared != nil)
        #expect(message.hasPrefix("Safe dry run: "))
        #expect(message.contains("No files removed."))
        let home = try #require(fixture.planner.home)
        #expect(FileManager.default.fileExists(atPath: home + "/Library/Caches/example-tool/packages/data"))

        controller.again()
        await wait(controller) { isReady($0) || isFailed($0) }
        #expect(controller.canRunSafe)

        // Only the ticked apps' items run, and ids that aren't the plan's count for nothing.
        guard case .ready(let review, _) = controller.state else { return }
        let first = try #require(review.contributors.first)
        #expect(review.contributors.count > 1)
        controller.runSafe(only: ["not-in-the-plan"])
        #expect(controller.canRunSafe)
        controller.runSafe(only: first.itemIDs)
        await wait(controller) { state in
            if case .finished = state { return true }
            return false
        }
        guard case .finished(_, let narrowed, _, _) = controller.state else { return }
        #expect(narrowed.hasPrefix("Safe dry run: \(first.itemIDs.count) passed, 0 skipped."))
    }

    private func press(
        _ controller: CleanReviewController, _ place: CleanPlaces.Place, _ places: CleanPlaces,
        unticked: Set<String> = []
    ) -> CleanPress? {
        controller.press(in: place, places: places, unticked: unticked)
    }

    private func applies(
        _ controller: CleanReviewController, _ press: CleanPress, _ places: CleanPlaces, unticked: Set<String> = []
    ) -> Bool {
        controller.stillApplies(press, places: places, unticked: unticked)
    }

    /// The open apps are found before the alert: a press counts only for its place, and for the showing of the preview
    /// it was made for, when that's done.
    @Test func aPressCountsOnlyForItsPlaceAndShowing() async throws {
        let controller = CleanReviewController(readPreset: { .balanced }) { _, _, _ in Self.plan() }
        #expect(press(controller, .popover, CleanPlaces([.popover])) == nil)
        controller.open()
        await wait(controller, until: isReady)
        var places = CleanPlaces([.popover, .page])
        let popover = try #require(press(controller, .popover, places))
        let page = try #require(press(controller, .page, places))

        // The popover closes while the apps are found; the Disk page keeps the list.
        let found = Gate()
        let discovery = Task { await found.wait() }
        let listEnds = places.close(.popover, controller.state)
        #expect(!listEnds)
        found.open()
        await discovery.value
        #expect(!applies(controller, popover, places))
        #expect(applies(controller, page, places))

        // Collapsed and opened again: the same plan, shown again, so an earlier press is someone else's.
        controller.close()
        controller.open()
        #expect(isReady(controller.state) && !applies(controller, page, places))
        let again = try #require(press(controller, .page, places))
        #expect(applies(controller, again, places))
        controller.discard()
        #expect(!applies(controller, again, places) && press(controller, .page, places) == nil)

        // Replaced by a new plan.
        controller.open()
        await wait(controller, until: isReady)
        let old = try #require(press(controller, .page, places))
        controller.discard()
        controller.open()
        await wait(controller, until: isReady)
        #expect(!applies(controller, old, places))
    }

    /// While the apps are found the place shows something else (another window page, another popover tab) or closes
    /// and opens again while the other keeps the plan, or the ticks differ: the press is over, the list stays.
    @Test(arguments: [CleanPlaces.Place.page, .popover])
    func aPressEndsWhenItsPlaceLeavesViewOrComesBack(place: CleanPlaces.Place) async throws {
        let controller = CleanReviewController(readPreset: { .balanced }) { _, _, _ in Self.plan() }
        controller.open()
        await wait(controller, until: isReady)
        let other: CleanPlaces.Place = place == .page ? .popover : .page
        var places = CleanPlaces([.popover, .page])

        let switched = try #require(press(controller, place, places))
        let found = Gate()
        let discovery = Task { await found.wait() }
        places.leftView(place)
        found.open()
        await discovery.value
        #expect(!applies(controller, switched, places))
        #expect(places.open == [.popover, .page] && isReady(controller.state))
        // Back on it: a new press counts; leaving the other place's view changes nothing for it.
        let back = try #require(press(controller, place, places))
        places.leftView(other)
        #expect(applies(controller, back, places))

        // Closed and opened again while the other keeps the plan.
        let listEnds = places.close(place, controller.state)
        let need = places.open(place, controller.state)
        #expect(!listEnds && need == .nothing)
        #expect(isReady(controller.state) && !applies(controller, back, places))

        // A selection that changed anyway never runs.
        let picked = try #require(press(controller, place, places, unticked: ["sample-1"]))
        #expect(applies(controller, picked, places, unticked: ["sample-1"]))
        #expect(!applies(controller, picked, places))
    }

    @Test func aPressEndsWithItsPreviewsExpiry() async throws {
        let controller = CleanReviewController(readPreset: { .balanced }, lifetime: .milliseconds(300)) { _, _, _ in
            Self.plan()
        }
        controller.open()
        await wait(controller, until: isReady)
        let pressed = try #require(press(controller, .page, CleanPlaces([.page])))
        await wait(controller, until: isExpired)
        #expect(!applies(controller, pressed, CleanPlaces([.page])))
        #expect(press(controller, .page, CleanPlaces([.page])) == nil)
    }

    /// Every picked cache's app stayed open (or was skipped): nothing is left to clean, so no new plan is made, the
    /// inspected one is let go, the result says what was kept, and the run still reports.
    @Test func aRunWhoseAppsAllStayMakesNoNewPlan() async throws {
        let calls = Calls()
        let revoked = Mutex<[String]>([])
        let prepared = Mutex(0)
        let controller = CleanReviewController(readPreset: { .balanced }) { _, session, _ in
            calls.sessions.withLock { $0.append(session) }
            var item = CleanPlanItem.debugSample(1, "Firefox cache", "/h/a", bytes: 1, reason: .appRunning)
            item.unblockedByQuitting = ["org.mozilla.firefoxdeveloperedition"]
            return CleanPlan.debugSample([item], gaps: [])
        }
        controller.execute = { _, _, _ in throw WholeError(.internal, "Nothing should run.") }
        controller.revoke = { id in revoked.withLock { $0.append(id) } }
        controller.invalidatePrepared = { prepared.withLock { $0 += 1 } }
        var reports: [[CleanTarget.File]] = []
        controller.onDeleted = { reports.append($0) }
        controller.open()
        await wait(controller, until: isReady)
        try #require(controller.canRunSafe)

        controller.runSafe(only: ["sample-1"]) {
            [(bundleID: "org.mozilla.firefoxdeveloperedition", name: "Firefox Developer Edition")]
        }
        await wait(controller) { state in
            if case .finished = state { return true }
            return false
        }
        guard case .finished(_, let message, let warning, _) = controller.state else { return }
        #expect(message == "Kept the caches for Firefox Developer Edition." && warning)
        #expect(calls.count == 1 && revoked.withLock { $0 } == ["sample"])
        #expect(prepared.withLock { $0 } == 1)
        #expect(reports == [[]] && !controller.awaitsDeletions)
    }

    /// Moved only by the test: the review's waits never see it.
    private final class FakeClock: Sendable {
        private let base = ContinuousClock.now
        private let elapsed = Mutex(Duration.zero)
        var now: @Sendable () -> ContinuousClock.Instant { { self.base + self.elapsed.withLock { $0 } } }
        func advance(_ duration: Duration) { elapsed.withLock { $0 += duration } }
    }

    private final class Counts: Sendable {
        let quits = Mutex(0)
        let runs = Mutex(0)
    }

    /// Past its store's deadline the preview is over at once, before its own wait ends: no press, answer or run counts,
    /// nothing is asked to quit and no other plan is made.
    private func expectOver(
        _ controller: CleanReviewController, pressed: CleanPress, ids: Set<String>, counts: Counts
    ) async {
        #expect(!controller.canRunSafe)
        #expect(isReady(controller.state))
        controller.runSafe(only: ids) {
            counts.quits.withLock { $0 += 1 }
            return []
        }
        controller.runSafe(only: ids)
        for _ in 0..<20 { await Task.yield() }
        // Refused before anything started.
        #expect(isReady(controller.state) && !controller.awaitsDeletions)
        #expect(!applies(controller, pressed, CleanPlaces([.page])))
        #expect(isExpired(controller.state))
        #expect(press(controller, .page, CleanPlaces([.page])) == nil)
        #expect(counts.quits.withLock { $0 } == 0 && counts.runs.withLock { $0 } == 0)
    }

    @Test func aPreviewEndsAtItsStoresDeadlineWhateverTheWallClockSays() async throws {
        let clock = FakeClock()
        let counts = Counts()
        let calls = Calls()
        let controller = CleanReviewController(
            readPreset: { .balanced },
            preview: { _, session, _ in
                calls.sessions.withLock { $0.append(session) }
                var item = CleanPlanItem.debugSample(1, "Firefox cache", "/h/a", bytes: 1, reason: .appRunning)
                item.unblockedByQuitting = ["org.mozilla.firefox"]
                var plan = CleanPlan.debugSample([item, .debugSample(2, "Safe", "/h/b", bytes: 2)], gaps: [])
                // The wall clock was set back: by it, the plan has an hour left.
                plan.expiresAt = Date().addingTimeInterval(3600)
                return (plan, clock.now() + .seconds(60))
            })
        controller.clock = clock.now
        controller.execute = { _, _, _ in
            counts.runs.withLock { $0 += 1 }
            throw WholeError(.internal, "Nothing should run.")
        }
        controller.open()
        await wait(controller, until: isReady)
        #expect(controller.canRunSafe)
        let pressed = try #require(press(controller, .page, CleanPlaces([.page])))

        clock.advance(.seconds(60))
        await expectOver(controller, pressed: pressed, ids: ["sample-1", "sample-2"], counts: counts)
        #expect(calls.count == 1)
    }

    /// The preview reuses the last measurement, so it ends when that one would, though the wall clock says otherwise.
    @Test func aPreparedPreviewEndsWithItsMeasurement() async throws {
        let clock = FakeClock()
        let counts = Counts()
        let summaries = CleanPlanSummaryStore(load: { _ in nil }, save: { _ in })
        let home = try CleanPlanFixture.makeHome()
        let sessions = CleanSessions(testHome: home.path)
        // Wall-clock time ahead of the Mac's: by it, the plan never runs out.
        let wall = Date().addingTimeInterval(24 * 3600)
        let plans = CleanPlans(
            planner: CleanPlanFixture.planner(home: home), summaries: summaries, capacity: 4, sessions: sessions,
            clock: clock.now, now: { wall })
        let service = CleanPlanService(summaries: summaries, sessions: sessions) { plans }
        _ = try await service.refreshSummary(.balanced)
        clock.advance(.seconds(10 * 60))

        let controller = CleanReviewController(service: service)
        controller.clock = clock.now
        controller.execute = { _, _, _ in
            counts.runs.withLock { $0 += 1 }
            throw WholeError(.internal, "Nothing should run.")
        }
        var made = 0
        controller.onPlan = { made += 1 }
        controller.open()
        await wait(controller) { isReady($0) || isFailed($0) }
        guard case .ready(let review, expired: false) = controller.state else {
            Issue.record("No preview: \(controller.state)")
            return
        }
        #expect(controller.canRunSafe)
        let pressed = try #require(press(controller, .page, CleanPlaces([.page])))
        let ids = review.contributors.reduce(into: Set<String>()) { $0.formUnion($1.itemIDs) }
        try #require(!ids.isEmpty)

        clock.advance(.seconds(5 * 60))
        await expectOver(controller, pressed: pressed, ids: ids, counts: counts)
        #expect(made == 1)
        withExtendedLifetime(home) {}
    }

    @Test func discardingMakesANewPlanNextTime() async {
        let calls = Calls()
        let controller = CleanReviewController(readPreset: { .balanced }) { _, session, _ in
            calls.sessions.withLock { $0.append(session) }
            return Self.plan()
        }
        controller.open()
        await wait(controller, until: isReady)
        controller.discard()
        #expect(controller.state == .closed)
        controller.open()
        await wait(controller, until: isReady)
        #expect(calls.sessions.withLock { $0 } == [.new, .existing("s1")])
    }

    @Test func anExpiredPlanWaitsForTheUserAndStaysInItsSession() async {
        let calls = Calls()
        let controller = CleanReviewController(readPreset: { .balanced }, lifetime: .milliseconds(20)) {
            _, session, _ in
            calls.sessions.withLock { $0.append(session) }
            return Self.plan()
        }
        controller.open()
        await wait(controller, until: isExpired)
        #expect(calls.count == 1)
        controller.again()
        #expect(controller.state == .loading(nil))
        await wait(controller, until: isExpired)
        #expect(calls.sessions.withLock { $0 } == [.new, .existing("s1")])
    }

    @Test(arguments: [true, false]) func leavingOrCollapsingCancelsAPlanBeingMade(collapses: Bool) async {
        let started = Gate()
        let cancelled = Gate()
        let finish = Gate()
        let controller = CleanReviewController(readPreset: { .balanced }) { _, _, _ in
            started.open()
            await withTaskCancellationHandler {
                await finish.wait()
            } onCancel: {
                cancelled.open()
                finish.open()
            }
            // Finished anyway: it must not reopen the review.
            return Self.plan()
        }
        controller.open()
        await started.wait()
        if collapses { controller.close() } else { controller.leave() }
        #expect(controller.state == .closed)
        await cancelled.wait()
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.state == .closed)
    }

    @Test func aLostSessionIsSaidAndOnlyTryingAgainStartsAnother() async {
        let calls = Calls()
        let controller = CleanReviewController(readPreset: { .balanced }, lifetime: .milliseconds(20)) {
            _, session, _ in
            calls.sessions.withLock { $0.append(session) }
            if case .existing = session { throw WholeError(.cleanSessionCorrupt, "/private/path") }
            return Self.plan()
        }
        controller.open()
        await wait(controller, until: isExpired)
        controller.again()
        await wait(controller, until: isFailed)
        if case .failed(let message) = controller.state {
            #expect(message.contains("session") && !message.contains("/private"))
        }
        #expect(calls.count == 2)
        controller.again()
        await wait(controller, until: isExpired)
        #expect(calls.sessions.withLock { $0 } == [.new, .existing("s1"), .new])
    }
}
