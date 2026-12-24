import AppKit
import Foundation
import Observation
import WholeKit

/// Quick Clean in one place, from its button to its result: the popover's, or the Disk page's. What it lists, ticks and runs
/// is `QuickCleanRun`'s, which both share: with both open they're the same thing seen twice.
@MainActor final class QuickCleanFlow {
    private let place: CleanPlaces.Place
    private let shared: QuickCleanRun

    init(_ place: CleanPlaces.Place, _ shared: QuickCleanRun) {
        self.place = place
        self.shared = shared
    }

    /// `.closed` at rest, `.ready` while the user picks.
    var state: CleanReviewState { shared.places.open.contains(place) ? shared.state : .closed }
    /// A check the user asked for again, from what the last one said: its place stays as it is meanwhile.
    var isRetrying: Bool { shared.isRetrying }
    var isRehearsing: Bool { shared.rehearsal.isOn }
    var isCleaning: Bool { isRehearsing || shared.deletesPermanently }
    var progress: Double { shared.progress }
    /// Who's being waited for before a run, nil when nobody is.
    var waitingText: String? {
        let apps = shared.waiting
        guard isRunning, let first = apps.first else { return nil }
        return "Waiting for \(apps.count == 1 ? first : "\(apps.count) apps") to quit…"
    }
    /// Cleans without the apps still open.
    func stopWaiting() { shared.stopWaiting() }
    var actionTitle: String {
        if isRehearsing { return "Clean" }
        return shared.deletesPermanently ? "Clean" : "Dry Run"
    }
    var actionHint: String {
        if isRehearsing { return "Clears what’s selected." }
        return shared.deletesPermanently
            ? "Rechecks and permanently deletes eligible selected caches. This cannot be undone. Asks before quitting open apps."
            : "Checks every item again and reports what would be removed."
    }
    var isAvailable: Bool { shared.isAvailable }

    // MARK: - The list

    /// What the user can pick from, nil unless they're picking.
    var choices: [CleanContributor]? {
        guard case .ready(let review, expired: false) = state else { return nil }
        let choices = shared.rehearsal.left(review.contributors)
        return choices.isEmpty ? nil : choices
    }

    /// The rows the list keeps while the user picks and until the run ends.
    var rows: [CleanContributor]? {
        if place == .page, isChecking, !isRetrying, !shared.preview.isEmpty { return shared.preview }
        guard case .running(let review) = state else { return choices }
        return shared.rehearsal.left(review.contributors)
    }

    /// The window's rows: every app but the small ones, which share one.
    var folded: [CleanContributor]? { rows.map(CleanContributor.foldingSmall) }

    var isChecking: Bool {
        if case .loading = state { true } else { false }
    }

    var isRunning: Bool {
        if case .running = state { true } else { false }
    }

    /// What wasn't checked in full, so a short list never reads as a whole one.
    var gaps: [CleanReview.Gap] {
        switch state {
        case .ready(let review, _), .running(let review): review.gaps.filter(\.appliesToSafe)
        default: []
        }
    }

    /// The ticked ones.
    var picked: [CleanContributor] { (rows ?? []).filter(isPicked) }

    func isPicked(_ row: CleanContributor) -> Bool { shared.unticked.isDisjoint(with: row.itemIDs) }

    func isPartial(_ row: CleanContributor) -> Bool {
        !isPicked(row) && !row.itemIDs.isSubset(of: shared.unticked)
    }

    func selectionLabel(_ row: CleanContributor) -> String {
        isPartial(row) ? "Partially selected" : (isPicked(row) ? "Selected" : "Not selected")
    }

    func togglePick(_ row: CleanContributor) { pick([row], [!isPicked(row)]) }

    func sweep(_ rows: [CleanContributor], from start: Int) -> ItemSweep? {
        ItemSweep(rows.map(\.itemIDs), excluded: shared.unticked, from: start)
    }

    func apply(_ sweep: ItemSweep, to index: Int) {
        shared.unticked = sweep.excluded(to: index)
    }

    /// Apply explicit row toggles.
    func pick(_ rows: [CleanContributor], _ picked: [Bool]) {
        var unticked = shared.unticked
        for (row, picked) in zip(rows, picked) {
            if picked { unticked.subtract(row.itemIDs) } else { unticked.formUnion(row.itemIDs) }
        }
        if unticked != shared.unticked { shared.unticked = unticked }
    }

    // MARK: - Steps

    func open() { shared.open(place) }

    func again() { shared.again() }

    var canRun: Bool { choices != nil && !picked.isEmpty && shared.canRun }

    /// The alert about open apps is up: the action stays as it was pressed, behind it.
    var isAsking: Bool { shared.isAsking }

    func run() {
        if canRun { shared.run(picked, in: place) }
    }

    func close() { shared.close(place) }

    /// The place went away. A check nobody waits for ends and a list collapses; a run goes on, and its result shows the
    /// next time.
    func leave() { close() }

    /// The place is only out of sight: what's listed stays, and a check stops.
    func pause() {
        leftView()
        if isChecking { close() }
    }

    /// Another page or tab shows instead: what's listed stays, and a press of **Clean** here ends.
    func leftView() { shared.leftView(place) }
}

/// The one Quick Clean there is at a time. It makes a plan only when the user asks, and clears only what they left
/// ticked.
@Observable @MainActor final class QuickCleanRun {
    var readPreview: () -> [CleanContributor] = { [] }
    private(set) var preview: [CleanContributor] = []
    private(set) var progress = 0.0
    var onDeleted: (([CleanTarget.File]) -> Void)?
    var afterClean: (() -> Void)?
    private(set) var state = CleanReviewState.closed
    /// Where it's open.
    private(set) var places = CleanPlaces()
    private(set) var isRetrying = false
    /// The plan's items the user left out. Fixed while Whole asks about open apps (`isAsking`), whoever changes it in
    /// whichever place: what was pressed is what runs.
    var unticked: Set<String> {
        get { leftOut }
        set { if !isAsking { leftOut = newValue } }
    }
    private var leftOut: Set<String> = []
    /// The apps asked to quit that haven't yet, by name.
    private(set) var waiting: [String] = []
    @ObservationIgnored private var cancelWait: (() -> Void)?
    /// The alert about open apps is up, or about to be.
    private(set) var isAsking = false
    /// That alert, and the place it was asked from.
    @ObservationIgnored private var asked: (place: CleanPlaces.Place, sheet: NSWindow)?
    @ObservationIgnored private let quits: CleanAppQuits?
    /// What the last run was asked to clear.
    @ObservationIgnored private var chosen: [CleanContributor] = []
    /// When the list to pick from last appeared: a double click on **Quick Clean** never also runs it.
    @ObservationIgnored private var offered = Date.distantPast
    /// An app the caches' rules guard opened or quit while the list was open: its plan goes as it closes.
    @ObservationIgnored private var outdated = false
    @ObservationIgnored private let controller: CleanReviewController?
    let rehearsal: CleanRehearsal

    #if DEBUG
        /// Debug only: steps through made-up states, nothing is read. With `demo`, over these apps.
        @ObservationIgnored private let pinned: Bool
        @ObservationIgnored private let demo: [CleanContributor]?
        @ObservationIgnored private var demoStep: Task<Void, Never>?

        init(
            pinned state: CleanReviewState, waiting: [String] = [], demo: [CleanContributor]? = nil,
            rehearsal: CleanRehearsal
        ) {
            controller = nil
            quits = nil
            self.rehearsal = rehearsal
            pinned = true
            self.demo = demo
            self.state = state
            self.waiting = waiting
            places = CleanPlaces(state == .closed ? [] : [.popover, .page])
        }
    #endif

    /// `onPlan`: a plan was made, so the saved summary is newer. Without a controller there are no cleaning plans.
    init(
        _ controller: CleanReviewController?, quits: CleanAppQuits? = nil, rehearsal: CleanRehearsal,
        onPlan: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.quits = quits
        self.rehearsal = rehearsal
        #if DEBUG
            pinned = false
            demo = nil
        #endif
        controller?.onChange = { [weak self] in self?.changed() }
        controller?.onPlan = onPlan
        controller?.onDeleted = { [weak self] in self?.onDeleted?($0) }
        controller?.onProgress = { [weak self] update in
            guard let self, deletesPermanently, update.total > 0 else { return }
            let bytes = chosen.reduce(UInt64.zero) { $0 &+ $1.bytes }
            guard bytes > 0 else { return }
            progress = min(1, Double(update.estimatedDeletedBytes) / Double(bytes))
        }
        controller?.onClean = { [weak self] success in
            guard let self else { return }
            afterClean?()
            guard success, isRunning else { return }
            progress = 1
            if WholeMotion.cleaning != nil, places.open.contains(.page) {
                try? await Task.sleep(for: WholeMotion.cleanFinish)
            }
        }
    }

    private func changed() {
        guard let controller else { return }
        show(controller.state)
    }

    private func show(_ state: CleanReviewState) {
        switch state {
        case .closed: places.ended()
        case .ready(_, expired: false): offered = .now
        default: break
        }
        if case .loading = state {} else { preview = [] }
        self.state = state
    }

    var isAvailable: Bool {
        #if DEBUG
            if pinned { return true }
        #endif
        return controller != nil
    }

    var isRunning: Bool {
        if case .running = state { true } else { false }
    }

    func open(_ place: CleanPlaces.Place) {
        guard !places.open.contains(place) else { return }
        switch places.open(place, state) {
        case .nothing: offered = .now
        case .start:
            (leftOut, isRetrying) = ([], false)
            if pin("ready") { return }
            guard let controller else { return places.ended() }
            if outdated { discard() }
            preview = readPreview()
            controller.open()
        case .again:
            (leftOut, isRetrying, outdated) = ([], false, false)
            if pin("ready") { return }
            controller?.again()
        }
    }

    func again() {
        (leftOut, isRetrying, outdated) = ([], true, false)
        if pin("ready") { return }
        controller?.again()
    }

    var deletesPermanently: Bool { controller?.deletesPermanently == true }
    var awaitsDeletions: Bool { controller?.awaitsDeletions == true }

    var canRun: Bool {
        #if DEBUG
            if pinned { return !isAsking }
        #endif
        return !isAsking && controller?.canRunSafe == true
    }

    /// `place`: where **Clean** was pressed. An alert about open apps goes on the window it was pressed in, and only
    /// while that place still shows the preview it was pressed for.
    func run(_ picked: [CleanContributor], in place: CleanPlaces.Place) {
        guard Date.now.timeIntervalSince(offered) > NSEvent.doubleClickInterval else { return }
        progress = 0
        chosen = picked
        let ids = picked.reduce(into: Set<String>()) { $0.formUnion($1.itemIDs) }
        let open = picked.reduce(into: Set<String>()) { $0.formUnion($1.openItemIDs) }
        guard !open.isEmpty else {
            if pin("finished") { return }
            controller?.runSafe(only: ids)
            return
        }
        let window = OpenAppsAlert.pressedWindow()
        #if DEBUG
            if pinned { return rehearse(picked, in: window) }
        #endif
        // A dry run removes nothing, so it never quits anything either.
        guard deletesPermanently, let quits else {
            let names = CleanContributor.openNames(picked.filter { !$0.openItemIDs.isEmpty })
            controller?.runSafe(only: ids.subtracting(open), leavingOpen: names)
            return
        }
        guard let press = controller?.press(in: place, places: places, unticked: unticked) else { return }
        isAsking = true
        Task {
            defer { (isAsking, asked) = (false, nil) }
            let found = await quits.discover(CleanContributor.openAppNames(picked))
            // Closed, or no longer this preview, while the apps were found: nothing is asked, in any other window.
            guard stillPressed(press, in: window) else { return }
            // None to ask: they've quit since, or Whole can't ask them, and those keep their caches.
            let answer =
                found.targets.isEmpty
                ? .quit
                : await OpenAppsAlert.ask(
                    found.targets.map(\.name), canSkip: !ids.subtracting(open).isEmpty, in: window
                ) { [weak self] in self?.asked = (place, $0) }
            // An answer only ever applies to the preview it was asked about.
            guard stillPressed(press, in: window) else { return }
            switch answer {
            case .cancel: return
            case .skip: controller?.runSafe(only: ids.subtracting(open))
            case .quit:
                controller?.runSafe(only: ids) {
                    await self.quit(found, with: quits)
                }
            }
        }
    }

    /// The place **Clean** was pressed in still shows the preview it was pressed for, in the same visit and with the
    /// same ticks, and its window is up. With the popover gone, or on another tab, it's abandoned even if the Disk page
    /// still shows that preview.
    private func stillPressed(_ press: CleanPress, in window: NSWindow?) -> Bool {
        controller?.stillApplies(press, places: places, unticked: unticked) == true && window?.isVisible == true
    }

    /// `place` shows something else now. A press there ends, and the alert it brought up ends as Cancel, as closing
    /// the popover ends it.
    func leftView(_ place: CleanPlaces.Place) {
        places.leftView(place)
        endAsking(place)
    }

    private func endAsking(_ place: CleanPlaces.Place) {
        guard let asked, asked.place == place else { return }
        self.asked = nil
        asked.sheet.sheetParent?.endSheet(asked.sheet, returnCode: .cancel)
    }

    /// Keep the identities of skipped apps, and of those Whole couldn't ask, for the fresh plan.
    private func quit(
        _ found: CleanAppQuits.Discovery, with quits: CleanAppQuits
    ) async -> [CleanReviewController.SkippedApp] {
        let targets = found.targets
        guard !targets.isEmpty else { return found.kept([]) }
        waiting = targets.map(\.name)
        let task = Task {
            await quits.quit(targets) { target in
                // Skip runs here too, so an app still listed as waiting when it was hit stays skipped.
                await MainActor.run { () -> Bool in
                    guard !Task.isCancelled else { return false }
                    // Two apps can share a name: drop only this one's entry.
                    if let index = self.waiting.firstIndex(of: target.name) { self.waiting.remove(at: index) }
                    return true
                }
            }
        }
        cancelWait = { task.cancel() }
        let stayed = await task.value
        (cancelWait, waiting) = (nil, [])
        return found.kept(stayed)
    }

    func stopWaiting() {
        cancelWait?()
    }

    func close(_ place: CleanPlaces.Place) {
        endAsking(place)
        guard places.close(place, state) else { return }
        if pin("closed") { return }
        if outdated { return discard() }
        controller?.close()
    }

    /// The disk is being scanned again: the list and its plan are the old disk's.
    func discard() {
        if isRunning { return }
        outdated = false
        if pin("closed") { return }
        controller?.discard()
    }

    /// An app the caches' rules guard opened or quit, so a plan has the old open apps. One kept out of sight goes now. One
    /// open, being made or running stays as the user sees it, with its ticks, alert and result, and goes as it closes.
    func appsChanged() {
        outdated = true
        if places.open.isEmpty { discard() }
    }

    #if DEBUG
        /// The demo's open apps: the same alert, and quits that only look like ones. The first app has something to save.
        private func rehearse(_ picked: [CleanContributor], in window: NSWindow?) {
            let open = picked.filter { !$0.openItemIDs.isEmpty }
            let others = picked.filter(\.openItemIDs.isEmpty)
            isAsking = true
            demoStep?.cancel()
            demoStep = Task {
                let answer = await OpenAppsAlert.ask(open.map(\.name), canSkip: !others.isEmpty, in: window)
                isAsking = false
                guard case .ready(let review, expired: false) = state else { return }
                switch answer {
                case .cancel: return
                case .skip: chosen = others
                case .quit:
                    waiting = open.map(\.name)
                    show(.running(review))
                    let stays = Task { () -> [String] in
                        for app in open.dropFirst() {
                            guard (try? await Task.sleep(for: .seconds(0.9))) != nil else { return waiting }
                            waiting.removeAll { $0 == app.name }
                        }
                        guard !Task.isCancelled else { return waiting }
                        return await OpenAppsAlert.pretendUnsaved(open[0].name, in: window) ? [] : [open[0].name]
                    }
                    cancelWait = { stays.cancel() }
                    let stayed = await stays.value
                    (cancelWait, waiting) = (nil, [])
                    chosen = picked.filter { !stayed.contains($0.name) }
                    if !stayed.isEmpty {
                        return finishRehearsal(review, message: CleanReviewController.keptCaches(stayed))
                    }
                }
                finishRehearsal(review)
            }
        }

        private func finishRehearsal(_ review: CleanReview, message: String? = nil) {
            if !isRunning { show(.running(review)) }
            let cleared = chosen.isEmpty ? nil : CleanContributor.total(chosen)
            demoStep = Task {
                guard (try? await Task.sleep(for: .seconds(chosen.isEmpty ? 0.3 : 1.4))) != nil else { return }
                rehearsal.clear(chosen)
                show(.finished(review, message: message ?? "", warning: message != nil, cleared: cleared))
            }
        }
    #endif

    /// Moves a pinned flow to `step`; false in the real one.
    private func pin(_ step: String) -> Bool {
        #if DEBUG
            guard pinned else { return false }
            demoStep?.cancel()
            guard let demo else {
                show(step == "closed" ? .closed : .debugSample(step))
                return true
            }
            let review = CleanReview.debugSample(demo)
            let next: CleanReviewState
            switch step {
            case "ready":
                show(.loading(nil))
                next = .ready(review, expired: false)
            case "finished":
                show(.running(review))
                next = .finished(review, message: "", warning: false, cleared: CleanContributor.total(chosen))
            default:
                show(.closed)
                return true
            }
            demoStep = Task {
                guard (try? await Task.sleep(for: .seconds(step == "ready" ? 0.6 : 1.4))) != nil else { return }
                if step == "finished" { rehearsal.clear(chosen) }
                show(next)
            }
            return true
        #else
            return false
        #endif
    }
}

/// Only an explicit Debug demo can simulate changes to disk figures and rows.
@Observable @MainActor final class CleanRehearsal {
    let isOn: Bool

    init(demo: Bool = false) {
        #if DEBUG
            isOn = demo
        #else
            isOn = false
        #endif
    }

    /// Since the last scan.
    private var cleared: [CleanContributor] = []

    /// What it "freed", for the disk's figure and bar.
    var bytes: UInt64 { cleared.reduce(0) { $0 &+ $1.bytes } }

    func clear(_ chosen: [CleanContributor]) {
        if isOn { cleared += chosen }
    }

    func reset() {
        if !cleared.isEmpty { cleared = [] }
    }

    func left(_ contributors: [CleanContributor]) -> [CleanContributor] {
        guard !cleared.isEmpty else { return contributors }
        let gone = Set(cleared.map(\.id))
        return contributors.filter { !gone.contains($0.id) }
    }

    /// `presentation` without what was cleared.
    func left(_ presentation: CleanSummaryPresentation) -> CleanSummaryPresentation {
        guard !cleared.isEmpty, presentation.readyBytes != nil else { return presentation }
        var left = presentation
        left.contributors = self.left(presentation.contributors)
        left.readyBytes = left.contributors.reduce(0) { $0 &+ $1.bytes }
        left.readyText = CleanContributor.total(left.contributors)
        return left
    }
}
