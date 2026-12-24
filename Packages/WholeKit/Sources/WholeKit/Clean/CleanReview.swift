import Foundation

/// A live plan as Quick Clean lists it, in the popover and on the Disk page: its selected Safe items by app, and the
/// ones it could have if their open app quit.
///
/// Read only. It ticks, approves and runs nothing, and holds no plan id. Names come from the reviewed catalog, never from
/// a path.
public struct CleanReview: Sendable, Equatable {
    /// A rule that wasn't checked in full.
    public struct Gap: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var reason: String
        public var appliesToSafe: Bool
    }

    public var gaps: [Gap]
    /// The app or tool the items belong to, largest first.
    public var contributors: [CleanContributor]

    /// Use the same selection and hard-link accounting as the engine. An informational item, or one blocked by more than
    /// its open app, must never enter the list, even when it shares a rule with selected ones.
    public init(_ plan: CleanPlan) {
        gaps = plan.coverage.filter { $0.status != .complete }.map(Gap.init)
        contributors = CleanContributor.list(
            plan.coverage,
            items: plan.items.filter { $0.tier == .safe && $0.regenerates && ($0.isExecutable || $0.waitsForQuit) })
    }

    // MARK: - Text

    /// Escapes backslashes, control characters, Unicode format and bidi controls and line and paragraph separators, so a
    /// hostile file name can't rewrite, hide or forge a line, in the app's window or in a terminal.
    package static func escaped(_ text: String) -> String {
        text.unicodeScalars.map { scalar in
            if scalar == "\\" { return "\\\\" }
            let category = scalar.properties.generalCategory
            let unsafe =
                CharacterSet.controlCharacters.contains(scalar) || category == .format || category == .lineSeparator
                || category == .paragraphSeparator
            return unsafe ? "\\u{\(String(scalar.value, radix: 16, uppercase: true))}" : String(scalar)
        }.joined()
    }
}

extension CleanReview.Gap {
    fileprivate init(_ coverage: CleanCoverage) {
        id = coverage.rule
        name = CleanReview.escaped(coverage.name.isEmpty ? coverage.rule : coverage.name)
        appliesToSafe = coverage.tier == nil || coverage.tier == .safe
        reason =
            switch (coverage.status, coverage.reason) {
            case (.needsPermission, _): "Needs Full Disk Access"
            case (_, .overBudget):
                coverage.omittedCount.map {
                    "\(DiskFormat.count($0, "smaller item isn’t", "smaller items aren’t")) listed"
                } ?? "Some smaller items aren’t listed"
            case (_, .searchLimit): "There was too much to search"
            case (_, .itemUnreadable): "An item couldn’t be read in full"
            case (.unreadable, _), (_, .readFailed): "A folder couldn’t be read"
            default: "It couldn’t be checked in full"
            }
    }
}

// MARK: - Opening one

/// What the review area shows.
public enum CleanReviewState: Sendable, Equatable {
    case closed
    /// Nil until the first report.
    case loading(CleanPlanProgress?)
    case ready(CleanReview, expired: Bool)
    case running(CleanReview)
    /// `cleared` is what the run would clear, nil when nothing passed or the run couldn't be fully recorded.
    case finished(CleanReview, message: String, warning: Bool, cleared: String?)
    /// Why, in a sentence without paths.
    case failed(String)
}

/// Opens, keeps and closes the Disk page's review (#45), over the app's one `CleanPlanService`.
///
/// - Only `open()` and `again()` make a plan, and only a click calls them: never showing the page, coming back to it or
///   an expiry. A live plan takes one of the store's few places, so reopening the review shows the one it has.
/// - Its plans are in one session, started by the first. If that session is gone or damaged, it says so, and only
///   trying again starts another.
/// - An explicit Safe run uses the inspected plan once. When the user has open apps quit first, that plan can't have
///   their caches: a new one is made once they've gone, and only what the user picked in the first, the same objects of
///   the same rules, runs from it.
@MainActor public final class CleanReviewController {
    public typealias Make =
        @Sendable (CleanPreset, CleanPlanSession, @escaping @Sendable (CleanPlanProgress) -> Void) async throws ->
        CleanPlan
    /// A plan, with its store's deadline when the store is known.
    typealias Preview =
        @Sendable (CleanPreset, CleanPlanSession, @escaping @Sendable (CleanPlanProgress) -> Void) async throws -> (
            plan: CleanPlan, expires: ContinuousClock.Instant?
        )
    typealias Run =
        @Sendable (String, Set<String>, @escaping @Sendable (CleanRunProgress) -> Void) async throws -> CleanRunResult

    public private(set) var state = CleanReviewState.closed
    public var onChange: (() -> Void)?
    /// A plan was made, so the preset's saved summary is newer.
    public var onProgress: ((CleanRunProgress) -> Void)?
    /// Once for every run, as it returns: what it deleted, empty when it deleted nothing, was a dry run or failed.
    public var onDeleted: (([CleanTarget.File]) -> Void)?
    /// A run is on that hasn't reported what it deleted (`onDeleted`) yet.
    public private(set) var awaitsDeletions = false
    public var onClean: ((Bool) async -> Void)?
    public var onPlan: (() -> Void)?

    private let readPreset: () -> CleanPreset
    private let lifetime: Duration
    private let make: Preview
    /// Counts during sleep, and the user can't set it. Internal so tests can move it.
    var clock: @Sendable () -> ContinuousClock.Instant = { .now }
    // Internal, not private, so tests can stand in for the service.
    var revoke: (@Sendable (String) async -> Void)?
    private var revocation: Task<Void, Never>?
    var execute: Run?
    var invalidatePrepared: @Sendable () -> Void = {}
    /// The live plan's review, dropped when it expires.
    private var live: Live?

    private struct Live: Sendable {
        var id: String
        var items: Items
        var review: CleanReview
        var preset: CleanPreset
        var expires: ContinuousClock.Instant
    }

    /// What a run needs of a plan's Safe items, by id.
    private struct Items: Sendable {
        /// The same object of the same rule in another plan, whose ids are its own.
        struct Key: Hashable {
            var rule: String
            var path: String
            var device: Int32
            var inode: UInt64
        }

        var safeIDs: Set<String> = []
        /// Blocked only by their open app.
        var openApps: [String: [String]] = [:]
        var keys: [String: Key] = [:]
        var targets: [String: CleanTarget.File] = [:]

        init(_ plan: CleanPlan) {
            for item in plan.items where item.tier == .safe {
                guard case .file(let file) = item.target else { continue }
                if item.isExecutable {
                    safeIDs.insert(item.id)
                    if !file.pathRedacted { targets[item.id] = file }
                } else if item.waitsForQuit {
                    openApps[item.id] = item.unblockedByQuitting
                } else {
                    continue
                }
                keys[item.id] = .init(rule: item.rule, path: file.path, device: file.device, inode: file.inode)
            }
        }
    }

    /// What a run is about to take, and what it leaves.
    private struct Selection {
        var planID: String
        var ids: Set<String>
        var targets: [String: CleanTarget.File]
        /// Picked, but not in the plan made after the quits.
        var left = 0
        /// Said first, when an open app kept something.
        var open: String?
    }
    private var session: CleanPlanSession = .new
    private var task: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    /// Tells the current plan being made from one that was cancelled.
    private var token: UInt64 = 0
    /// Each time a preview becomes ready to run it's another showing of it, nil while none is (`CleanPress`).
    private var showing: UInt64?
    private var showings: UInt64 = 0

    public convenience init(
        readPreset: @escaping () -> CleanPreset, lifetime: Duration = CleanPlans.lifetime, make: @escaping Make
    ) {
        self.init(readPreset: readPreset, lifetime: lifetime) { (try await make($0, $1, $2), nil) }
    }

    init(
        readPreset: @escaping () -> CleanPreset, lifetime: Duration = CleanPlans.lifetime, preview: @escaping Preview
    ) {
        self.readPreset = readPreset
        self.lifetime = lifetime
        make = preview
    }

    public convenience init(service: CleanPlanService, engine: CleanEngine? = nil, defaults: UserDefaults = .standard) {
        self.init(readPreset: { CleanPresetSetting(defaults: defaults).preset }) {
            let preview = try await service.preview($0, in: $1, progress: $2)
            return (preview.plan, preview.expires)
        }
        revoke = { await service.discardPreview($0) }
        invalidatePrepared = { service.invalidatePrepared() }
        deletesPermanently = engine?.allowsSafeDeletion == true
        configureRun(service, engine)
    }

    #if DEBUG
        /// Over `CleanPlanFixture`'s made-up home.
        public convenience init(
            fixtureOf service: CleanPlanService, engine: CleanEngine? = nil, defaults: UserDefaults = .standard
        ) {
            self.init(readPreset: { CleanPresetSetting(defaults: defaults).preset }) {
                let preview = try await service.preview($0, in: $1, fixture: true, progress: $2)
                return (preview.plan, preview.expires)
            }
            revoke = { await service.discardPreview($0, fixture: true) }
            invalidatePrepared = { service.invalidatePrepared() }
            configureRun(service, engine)
        }
    #endif

    private func configureRun(_ service: CleanPlanService, _ engine: CleanEngine?) {
        guard let engine else { return }
        execute = { try await service.runSafe($0, only: $1, engine: engine, progress: $2) }
    }

    /// Drops the plan along with the list, so opening it again reads the disk again: after a rescan. A run goes on.
    public func discard() {
        if case .running = state { return }
        expiry?.cancel()
        if let id = live?.id, let revoke {
            revocation = Task { await revoke(id) }
        }
        live = nil
        close()
    }

    /// The user expanded the review.
    public func open() {
        guard state == .closed else { return }
        if let live, live.preset == readPreset(), clock() < live.expires {
            set(.ready(live.review, expired: false))
        } else {
            start()
        }
    }

    /// The user asked for another plan, after one expired or failed.
    public func again() {
        switch state {
        case .failed, .ready(_, expired: true), .finished: start()
        case .closed, .loading, .ready, .running: return
        }
    }

    public private(set) var deletesPermanently = false

    public var canRunSafe: Bool {
        guard execute != nil, case .ready(_, expired: false) = state, let live, clock() < live.expires else {
            return false
        }
        return !live.items.safeIDs.isEmpty || !live.items.openApps.isEmpty
    }

    /// Runs the inspected plan, or only `ids` of its Safe items. `open` names the apps whose picked caches a dry run
    /// leaves out: it never asks them to quit.
    public func runSafe(only ids: Set<String>? = nil, leavingOpen open: [String] = []) {
        guard canRunSafe, let live else { return }
        let selected = ids.map(live.items.safeIDs.intersection) ?? live.items.safeIDs
        guard !selected.isEmpty || !open.isEmpty else { return }
        let notice = open.isEmpty ? nil : Self.wouldQuit(open)
        run(live) { _ in
            .init(planID: live.id, ids: selected, targets: live.items.targets, open: notice)
        }
    }

    public typealias SkippedApp = (bundleID: String, name: String)

    /// Waits for `quit`, which asks the picked items' open apps and returns those that stayed open, then
    /// makes a new plan and runs only what the user picked in this one.
    public func runSafe(only ids: Set<String>, afterQuitting quit: @escaping @Sendable () async -> [SkippedApp]) {
        guard canRunSafe, let live else { return }
        let picked = live.items.safeIDs.union(live.items.openApps.keys).intersection(ids)
        guard !picked.isEmpty else { return }
        run(live) { controller in
            let open = await quit()
            // Skip remains binding even if an app finishes quitting during the fresh measurement.
            let skipped = Set(open.map(\.bundleID))
            let keys = Set(
                picked.compactMap { id -> Items.Key? in
                    guard skipped.isDisjoint(with: live.items.openApps[id] ?? []) else { return nil }
                    return live.items.keys[id]
                })
            // The last measurement still has the apps open.
            controller.invalidatePrepared()
            let kept = open.isEmpty ? nil : Self.keptCaches(open.map(\.name))
            // Nothing left to clean: no new plan, and the inspected one is let go as the run ends.
            if keys.isEmpty { return .init(planID: live.id, ids: [], targets: [:], open: kept) }
            await controller.revoke?(live.id)
            let plan = try await controller.make(live.preset, controller.session) { _ in }.plan
            if let id = plan.sessionID { controller.session = .existing(id) }
            controller.onPlan?()
            let items = await Self.items(of: plan)
            let found = items.safeIDs.filter { items.keys[$0].map(keys.contains) == true }
            return .init(
                planID: plan.id, ids: found, targets: items.targets, left: keys.count - found.count, open: kept)
        }
    }

    private func run(
        _ live: Live, _ select: @escaping @MainActor (CleanReviewController) async throws -> Selection
    ) {
        guard let execute, isLive(live) else { return }
        expiry?.cancel()
        self.live = nil
        let token = self.token
        awaitsDeletions = true
        set(.running(live.review))
        task = Task { [weak self] in
            var outcome: (message: String, warning: Bool)
            var cleared: String?
            do {
                guard let controller = self else { return }
                let selection = try await select(controller)
                if selection.ids.isEmpty {
                    await controller.revoke?(selection.planID)
                    outcome = (selection.open ?? "Those caches are still in use, so nothing was cleaned.", true)
                } else {
                    let (updates, feed) = AsyncStream.makeStream(
                        of: CleanRunProgress.self, bufferingPolicy: .bufferingNewest(1))
                    let showing = Task { [weak self] in
                        for await update in updates {
                            guard let self, self.token == token else { return }
                            self.onProgress?(update)
                        }
                    }
                    defer { feed.finish(); showing.cancel() }
                    let result = try await execute(selection.planID, selection.ids) { feed.yield($0) }
                    feed.finish()
                    await showing.value
                    outcome = Self.runOutcome(result, left: selection.left)
                    if let open = selection.open {
                        outcome = (outcome.warning || result.dryRun ? "\(open) \(outcome.message)" : open, true)
                    }
                    cleared = Self.cleared(result)
                    if !result.dryRun {
                        let removed = result.items.compactMap {
                            $0.outcome == .deleted ? selection.targets[$0.id] : nil
                        }
                        self?.reportDeleted(removed)
                        await self?.onClean?(!outcome.warning)
                    }
                }
            } catch {
                let code = (error as? WholeError)?.code
                let message =
                    switch code {
                    case .cleanPlanExpired: "This preview expired before cleaning."
                    case .cleanPlanUsed: "This preview was already used."
                    case .cleanPlanNotFound: "This preview is no longer available."
                    default: "Whole couldn’t start Quick Clean."
                    }
                outcome = (message, true)
            }
            // Every way out reports, so nothing waits on a run that ended.
            self?.reportDeleted([])
            guard let self, self.token == token else { return }
            self.task = nil
            self.set(
                .finished(live.review, message: outcome.message, warning: outcome.warning, cleared: cleared))
        }
    }

    private func reportDeleted(_ removed: [CleanTarget.File]) {
        guard awaitsDeletions else { return }
        awaitsDeletions = false
        onDeleted?(removed)
    }

    /// Neutral about why: the app may have stayed open, or the user skipped waiting for it or its helpers.
    public static func keptCaches(_ apps: [String]) -> String {
        "Kept the caches for \(CleanContributor.names(CleanContributor.once(apps)))."
    }

    static func wouldQuit(_ apps: [String]) -> String {
        let apps = CleanContributor.once(apps)
        return "\(CleanContributor.names(apps)) \(apps.count == 1 ? "is" : "are") open. Cleaning would ask "
            + "\(apps.count == 1 ? "it" : "them") to quit first."
    }

    static func cleared(_ result: CleanRunResult) -> String? {
        let passed = result.dryRun ? result.totals.wouldDelete : result.totals.deleted
        guard !result.logFailed, result.receiptError == nil, result.stopped == nil, passed.items > 0
        else { return nil }
        guard passed.unknownSizeItems > 0 else { return DiskFormat.bytes(passed.bytes) }
        return passed.bytes == 0 ? nil : "At least \(DiskFormat.bytes(passed.bytes))"
    }

    /// `left` were picked but never got to the run.
    static func runOutcome(_ result: CleanRunResult, left: Int = 0) -> (String, Bool) {
        if !result.dryRun {
            let deleted = result.totals.deleted
            let skipped = result.totals.skipped.items
            let other = result.items.count - deleted.items - skipped
            var message = "\(deleted.items) deleted, \(skipped + left) skipped."
            if deleted.items > 0, deleted.unknownSizeItems == 0 {
                message += " Estimated size removed: \(DiskFormat.bytes(deleted.bytes))."
            }
            if other > 0 { message += " \(other) unresolved." }
            if result.logFailed || result.receiptError != nil { message += " Whole couldn’t fully record the run." }
            if result.stopped != nil { message += " The run ended early." }
            return (
                message,
                deleted.items != result.items.count || left > 0 || result.logFailed || result.receiptError != nil
                    || result.stopped != nil
            )
        }
        let passed = result.totals.wouldDelete.items
        let skipped = result.totals.skipped.items
        let other = result.items.count - passed - skipped
        let counts = "\(passed) passed, \(skipped) skipped" + (other > 0 ? ", \(other) unresolved" : "")
        let summary = "Safe dry run: \(counts). No files removed."
        if result.logFailed || result.receiptError != nil {
            return (summary + " Whole couldn’t fully record the run.", true)
        }
        if result.stopped != nil { return (summary + " The run ended early.", true) }
        return (summary, skipped > 0 || other > 0)
    }

    /// Collapses it. An in-flight check is cancelled; an unused preview stays until it expires.
    public func close() {
        guard state != .closed else { return }
        token &+= 1
        task?.cancel()
        task = nil
        set(.closed)
    }

    /// The page went away: nothing is read for a page nobody sees, and coming back starts nothing.
    public func leave() {
        if case .loading = state { close() }
    }

    private func start() {
        expiry?.cancel()
        live = nil
        self.token &+= 1
        let token = self.token
        let preset = readPreset()
        let session = self.session
        set(.loading(nil))
        task = Task { [weak self, make, revoke, revocation] in
            await revocation?.value
            guard !Task.isCancelled else { return }
            // Measuring reports every item: only the newest is shown, a few times a second.
            let (updates, feed) = AsyncStream.makeStream(
                of: CleanPlanProgress.self, bufferingPolicy: .bufferingNewest(1))
            let showing = Task { [weak self] in
                for await update in updates {
                    self?.show(update, token)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            defer {
                feed.finish()
                showing.cancel()
            }
            do {
                let (plan, deadline) = try await make(preset, session) { feed.yield($0) }
                let review = await Self.review(of: plan)
                guard self?.token == token else { await revoke?(plan.id); return }
                self?.finish(plan, deadline, review, preset, token)
            } catch {
                self?.fail(error, token)
            }
        }
    }

    /// Off the main actor: a plan can have thousands of items.
    @concurrent private nonisolated static func review(of plan: CleanPlan) async -> CleanReview { CleanReview(plan) }

    private func show(_ progress: CleanPlanProgress, _ token: UInt64) {
        guard token == self.token, case .loading = state else { return }
        set(.loading(progress))
    }

    @concurrent private nonisolated static func items(of plan: CleanPlan) async -> Items { Items(plan) }

    /// `deadline` is the store's, when known. Only without one does the plan's wall-clock `expiresAt` count.
    private func finish(
        _ plan: CleanPlan, _ deadline: ContinuousClock.Instant?, _ review: CleanReview, _ preset: CleanPreset,
        _ token: UInt64
    ) {
        guard token == self.token else { return }
        task = nil
        if let id = plan.sessionID { session = .existing(id) }
        let now = clock()
        let expires = min(
            now + lifetime, deadline ?? now + .seconds(max(0, plan.expiresAt.timeIntervalSinceNow)))
        live = Live(id: plan.id, items: Items(plan), review: review, preset: preset, expires: expires)
        // One wait, not a timer: it ends with the plan, shown or not, so its names don't stay in memory.
        expiry = Task { [weak self] in
            guard (try? await Task.sleep(until: expires, clock: .continuous)) != nil else { return }
            self?.expire(expires)
        }
        onPlan?()
        set(.ready(review, expired: false))
    }

    private func expire(_ expires: ContinuousClock.Instant) {
        guard live?.expires == expires else { return }
        live = nil
        if case .ready(let review, _) = state { set(.ready(review, expired: true)) }
    }

    /// Checked whenever the preview is acted on, so a wait that hasn't ended yet never lets an expired one through.
    private func isLive(_ live: Live) -> Bool {
        guard clock() < live.expires else {
            expire(live.expires)
            return false
        }
        return true
    }

    /// The preview being shown is still live.
    private var showsLive: Bool {
        guard showing != nil, let live else { return false }
        return isLive(live)
    }

    private func fail(_ error: any Error, _ token: UInt64) {
        guard token == self.token else { return }
        task = nil
        if error is CancellationError { return set(.closed) }
        let code = (error as? WholeError)?.code
        if code == .cleanSessionNotFound || code == .cleanSessionCorrupt { session = .new }
        set(.failed(Self.message(code)))
    }

    /// In the window's own words: the error's could name a path.
    private static func message(_ code: WholeError.Code?) -> String {
        switch code ?? .internal {
        case .timeout: "Checking took too long."
        case .cleanPlansBusy:
            "Whole is already holding as many cleaning plans as it can. One expires within 15 minutes."
        case .replyTooLarge: "There’s too much to list at once."
        case .cleanSessionNotFound: "This cleanup’s session has expired. Trying again starts a new one."
        case .cleanSessionCorrupt:
            "This cleanup’s session couldn’t be read, so what you kept in it isn’t known. Trying again starts a new one."
        case .cleanSessionStorageUnavailable: "Whole couldn’t read or save its cleanup sessions."
        default: "Whole couldn’t check what can be cleaned."
        }
    }

    private func set(_ state: CleanReviewState) {
        self.state = state
        if case .ready(_, expired: false) = state {
            showings &+= 1
            showing = showings
        } else {
            showing = nil
        }
        onChange?()
    }

    /// **Clean** pressed in `place` for the preview ready now, with the items left out of it (`unticked`); nil when
    /// none is ready.
    public func press(in place: CleanPlaces.Place, places: CleanPlaces, unticked: Set<String>) -> CleanPress? {
        guard showsLive, let showing else { return nil }
        return CleanPress(place: place, visit: places.visit(place), showing: showing, unticked: unticked)
    }

    /// Whether `press` still counts, after something that took a while (the open apps found, the user's answer):
    /// only while its place is in the same visit (open and in view throughout, `places`), the list is the showing it
    /// was pressed for, not one closed, discarded, expired, running or made since, and the same items are left out.
    /// A preview past its deadline ends here, even before its wait does.
    public func stillApplies(_ press: CleanPress, places: CleanPlaces, unticked: Set<String>) -> Bool {
        showsLive && places.open.contains(press.place) && places.visit(press.place) == press.visit
            && showing == press.showing && unticked == press.unticked
    }
}

/// A press of **Clean**, kept until the run it asks for starts (`CleanReviewController.stillApplies`).
public struct CleanPress: Sendable, Equatable {
    public let place: CleanPlaces.Place
    fileprivate let visit: UInt64
    fileprivate let showing: UInt64
    fileprivate let unticked: Set<String>
}

#if DEBUG
    extension CleanReviewState {
        public static let debugModes = [
            "ready", "partial", "empty", "expired", "running", "finished", "loading", "failed",
        ]

        /// Made-up states for the Gallery and `-WholeDebugQuickClean`. Nothing is read from the Mac.
        public static func debugSample(_ mode: String) -> CleanReviewState {
            switch mode {
            case "loading": .loading(.init(phase: .measuring, done: 42, total: 118))
            case "failed": .failed("Checking took too long.")
            case "running": .running(.init(.debugSample(CleanPlanItem.debugSamples, gaps: [])))
            case "finished":
                .finished(
                    .init(.debugSample(CleanPlanItem.debugSamples, gaps: [])),
                    message: "Safe dry run: 8 passed, 1 skipped. No files removed.", warning: true, cleared: "25.9 GB")
            case "empty": .ready(.init(.debugSample([], gaps: [])), expired: false)
            case "partial":
                .ready(
                    .init(
                        .debugSample(
                            [.debugSample(1, "Visual Studio Code cache", "~/Library/Caches/Example", bytes: 3_000_000)],
                            gaps: [
                                .init(
                                    rule: "derived", name: "Xcode derived data", status: .incomplete,
                                    reason: .overBudget, omittedCount: 12),
                                .init(
                                    rule: "trash", name: "Trash", status: .needsPermission, omittedCount: nil,
                                    tier: .review),
                            ])), expired: false)
            default: .ready(.init(.debugSample(CleanPlanItem.debugSamples, gaps: [])), expired: mode == "expired")
            }
        }
    }

    extension CleanReview {
        /// A made-up plan with these apps.
        public static func debugSample(_ contributors: [CleanContributor]) -> CleanReview {
            var review = CleanReview(.debugSample([], gaps: []))
            review.contributors = contributors
            return review
        }
    }

    extension CleanPlan {
        static func debugSample(_ items: [CleanPlanItem], gaps: [CleanCoverage]) -> CleanPlan {
            let safe = items.filter { $0.tier == .safe && $0.isExecutable && $0.regenerates }
            let bytes = safe.reduce(0) { $0 + ($1.reclaimableBytes ?? 0) }
            let unknown = safe.count { $0.reclaimableBytes == nil }
            let groups = Dictionary(grouping: safe) { $0.group.id }.values.map { members in
                let group = members[0].group
                return CleanTotals.Group(
                    id: group.id, name: group.name, symbol: group.symbol, tier: .safe,
                    bytes: members.reduce(0) { $0 + ($1.reclaimableBytes ?? 0) }, items: members.count,
                    unknownSizeItems: members.count { $0.reclaimableBytes == nil })
            }.sorted { $0.bytes > $1.bytes }
            let empty = CleanTotals.Other(bytes: 0, items: 0, unknownSizeItems: 0)
            return CleanPlan(
                id: "sample", preset: .balanced, checkedAt: Date(timeIntervalSince1970: 1_800_000_000),
                expiresAt: Date(timeIntervalSince1970: 1_800_000_900), sessionID: nil, complete: gaps.isEmpty,
                coverage: gaps
                    + Dictionary(grouping: safe, by: \.rule).values.map { members in
                        CleanCoverage(
                            rule: members[0].rule, name: members[0].description, status: .complete, omittedCount: 0,
                            tier: .safe, disposal: .delete,
                            eligibleSafeBytes: members.compactMap(\.reclaimableBytes).reduce(0, +))
                    }.sorted { $0.rule < $1.rule }, items: items,
                totals: .init(
                    eligible: .init(
                        safeBytes: bytes, reviewBytes: 0, safeItems: safe.count,
                        reviewItems: 0, unknownSizeItems: unknown),
                    selected: .init(
                        safeBytes: bytes, reviewBytes: 0, estimatedDeletedBytes: bytes,
                        estimatedTrashedBytes: 0, items: safe.count, unknownSizeItems: unknown,
                        groups: groups),
                    blocked: empty, reportOnly: empty))
        }
    }

    extension CleanPlanItem {
        fileprivate static var debugSamples: [CleanPlanItem] {
            let xcode = CleanRule.Group(id: "xcode", name: "Xcode build data", symbol: "hammer")
            let browsers = CleanRule.Group(id: "browsers", name: "Browser caches", symbol: "globe")
            let derived = (1...8).map {
                debugSample(
                    $0, "Xcode derived data", "~/Library/Developer/Xcode/DerivedData/Example-\($0)",
                    bytes: 9_400_000_000 / UInt64($0), group: xcode, rule: "xcode-derived-data")
            }
            return derived + [
                debugSample(
                    9, "Firefox cache", "~/Library/Caches/Firefox", bytes: 812_000_000, group: browsers,
                    rule: "firefox-cache"),
                debugSample(10, "npm package cache", "~/.npm/_cacache", bytes: 310_000_000, rule: "npm-cache"),
            ]
        }

        static func debugSample(
            _ number: Int, _ name: String, _ path: String?, bytes: UInt64?, tier: CleanRule.Tier = .safe,
            disposal: Disposal = .delete, reason: Reason? = nil, app: String? = nil,
            group: CleanRule.Group = .init(id: "caches", name: "App and tool caches", symbol: "shippingbox"),
            rule: String? = nil
        ) -> CleanPlanItem {
            let eligible = reason == nil || reason == .notTicked
            var item = CleanPlanItem(
                rule: CleanPlanFixture.rule(rule ?? "sample-\(number)", name, [], tier: tier, group: group),
                target: path.map {
                    CleanTarget.file(
                        .init(
                            path: $0, pathRedacted: false, device: 1, inode: UInt64(number), kind: "directory",
                            modifiedSeconds: 0, modifiedNanoseconds: 0))
                } ?? .informational,
                tier: tier, disposal: disposal, bytes: nil,
                authorization: !eligible ? .none : tier == .safe ? .automatic : .approval, reason: reason)
            item.id = "sample-\(number)"
            item.reclaimableBytes = bytes
            item.reasonApp = app
            return item
        }
    }
#endif
