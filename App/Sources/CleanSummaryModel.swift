import Foundation
import Observation
import WholeKit

/// App-side observable wrapper around `CleanSummaryController`, sharing the app's single `CleanPlanService`.
///
/// Never owns a planner, timer, or disposal path: passive refreshes run only while the popover's Monitor or
/// the window's Disk page shows the summary, and end with the last of them. It also has Quick Clean, one for both places
/// (`QuickCleanRun`), which makes a plan only when the user asks.
@Observable @MainActor final class CleanSummaryModel {
    /// Incremented whenever the underlying controller state changes so SwiftUI re-reads `presentation`.
    private(set) var revision: UInt64 = 0

    let popover: QuickCleanFlow
    let page: QuickCleanFlow
    private let run: QuickCleanRun
    let rehearsal: CleanRehearsal
    var onClean: (() -> Void)?
    var onDeleted: (([CleanTarget.File]) -> Void)?
    private var quitRefresh: Task<Void, Never>?

    /// An app the caches' rules guard opened or quit: the next preview measures again. What one could reuse goes at once,
    /// the measurement and a plan kept out of sight; one on screen stays as it is until it closes. Only the summary's
    /// own check waits for apps to settle.
    func applicationOpenedOrQuit() {
        controller?.applicationOpenedOrQuit()
        run.appsChanged()
        quitRefresh?.cancel()
        quitRefresh = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil, let self, !isRunning else { return }
            controller?.invalidateForScan()
        }
    }

    @ObservationIgnored private let controller: CleanSummaryController?
    @ObservationIgnored private let pinned: CleanSummaryPresentation?
    @ObservationIgnored private let unavailablePreset: CleanPreset
    #if DEBUG
        @ObservationIgnored private var isDemo = false
        /// The demo's caches stay gone while the window that cleared them is open.
        @ObservationIgnored private var pageIsOpen = false
    #endif

    init(
        service: CleanPlanService?, engine: CleanEngine? = nil, quits: CleanAppQuits? = nil,
        defaults: UserDefaults = .standard
    ) {
        let controller = service.map { CleanSummaryController(service: $0, defaults: defaults) }
        let rehearsal = CleanRehearsal()
        run = QuickCleanRun(
            service.map { CleanReviewController(service: $0, engine: engine, defaults: defaults) }, quits: quits,
            rehearsal: rehearsal, onPlan: { controller?.reload() })

        self.controller = controller
        self.rehearsal = rehearsal
        (popover, page) = (QuickCleanFlow(.popover, run), QuickCleanFlow(.page, run))
        pinned = nil
        unavailablePreset = controller?.preset ?? CleanPresetSetting(defaults: defaults).preset
        run.readPreview = { [weak self] in self?.presentation.contributors ?? [] }
        run.onDeleted = { [weak self] in self?.onDeleted?($0) }
        run.afterClean = { [weak self] in
            controller?.invalidateForScan()
            self?.onClean?()
        }
        observe()
    }

    private func observe() {
        controller?.onChange = { [weak self] in self?.revision &+= 1 }
    }

    #if DEBUG
        /// Over the planner's made-up home.
        private init(fixtureOf service: CleanPlanService, engine: CleanEngine?) {
            let controller = CleanSummaryController(service: service, fixture: true)
            let rehearsal = CleanRehearsal()
            run = QuickCleanRun(
                CleanReviewController(fixtureOf: service, engine: engine), rehearsal: rehearsal,
                onPlan: { controller.reload() })
            self.controller = controller
            self.rehearsal = rehearsal
            (popover, page) = (QuickCleanFlow(.popover, run), QuickCleanFlow(.page, run))
            pinned = nil
            unavailablePreset = controller.preset
            // Its runs report too, so a scan held for one is saved.
            run.onDeleted = { [weak self] in self?.onDeleted?($0) }
            observe()
        }

        private init(
            pinned: CleanSummaryPresentation, step: CleanReviewState = .closed, waiting: [String] = [],
            demo: [CleanContributor]? = nil
        ) {
            let rehearsal = CleanRehearsal(demo: demo != nil)
            controller = nil
            self.rehearsal = rehearsal
            run = QuickCleanRun(pinned: step, waiting: waiting, demo: demo, rehearsal: rehearsal)
            (popover, page) = (QuickCleanFlow(.popover, run), QuickCleanFlow(.page, run))
            isDemo = demo != nil
            self.pinned = pinned
            unavailablePreset = pinned.preset
        }

        static let debugStates = [
            "fresh", "skipped", "unknown", "stale", "checking", "missing", "permission", "partial", "failed", "empty",
        ]

        /// `-WholeDebugClean fresh|skipped|unknown|stale|checking|missing|partial|permission|failed|empty|fixture`
        /// pins the Clean summary for screenshots or (with `fixture`) exercises `CleanPlanFixture`.
        static func debug(
            _ mode: String, service: CleanPlanService? = nil, engine: CleanEngine? = nil
        ) -> CleanSummaryModel {
            if mode == "fixture", let service { return CleanSummaryModel(fixtureOf: service, engine: engine) }
            return CleanSummaryModel(pinned: .debugSample(mode: mode))
        }

        /// Quick Clean pinned to a `CleanReviewState.debugModes` step in both places, over a fresh summary; or `demo`,
        /// which plays every step over made-up apps (`demo2`, `demo6`: that many).
        static func debugQuickClean(_ step: String) -> CleanSummaryModel {
            var summary = CleanSummaryPresentation.debugSample(mode: "fresh")
            if step == "waiting" {
                return CleanSummaryModel(pinned: summary, step: .debugSample("running"), waiting: ["Figma"])
            }
            guard step.hasPrefix("demo") else {
                return CleanSummaryModel(pinned: summary, step: step == "closed" ? .closed : .debugSample(step))
            }
            let demo = CleanContributor.debugSamples(Int(step.dropFirst(4)) ?? .max)
            summary.contributors = demo
            summary.readyBytes = demo.reduce(0) { $0 + $1.bytes }
            summary.readyText = CleanContributor.total(demo)
            return CleanSummaryModel(pinned: summary, demo: demo)
        }
    #endif

    func open(_ viewer: CleanSummaryViewer, forceRefresh: Bool = false) {
        #if DEBUG
            if viewer.surface == .window { pageIsOpen = true }
        #endif
        controller?.open(viewer, forceRefresh: forceRefresh)
    }

    func close(_ viewer: CleanSummaryViewer) { controller?.close(viewer) }

    func close(_ surface: CleanSummaryViewer.Surface) { controller?.close(surface) }

    /// Only a live measurement can identify caches below a folder. A saved total has no paths.
    func quickCleanBytes(in folder: String, fixture: Bool) -> UInt64? {
        _ = revision
        guard !isRunning else { return nil }
        #if DEBUG
            // Pair only the synthetic tree with the demo contributors. Never assign them to a live scan.
            if isDemo, fixture {
                let path = DiskAnalyzerModel.display(folder)
                let bytes = presentation.contributors.reduce(UInt64(0)) { sum, item in
                    let location =
                        item.bundleID == "com.apple.dt.Xcode" ? "~/Library/Developer/Xcode" : "~/Library/Caches"
                    return path == "/Users" || location == path || location.hasPrefix(path + "/")
                        ? sum + item.bytes : sum
                }
                return bytes > 0 ? bytes : nil
            }
        #endif
        return controller?.quickCleanBytes(in: folder)
    }

    var presentation: CleanSummaryPresentation {
        _ = revision
        if let pinned { return rehearsal.left(pinned) }
        if let controller { return rehearsal.left(controller.presentation()) }
        return CleanSummaryPresentation(
            preset: unavailablePreset, summary: nil, isChecking: false, failure: .unavailable, now: Date())
    }

    /// In either place.
    var isRunning: Bool { run.isRunning }
    /// A run is on that hasn't reported what it deleted (`onDeleted`, once for every run) yet.
    var awaitsDeletions: Bool { run.awaitsDeletions }
    /// Whole is asking about the open apps of a press of Clean: a rescan would drop the list it's about.
    var isAsking: Bool { run.isAsking }
    var reviewOpen: Bool { !run.places.open.isEmpty || isRunning }

    /// The disk is being scanned again: the list, and what was rehearsed, are the old disk's.
    func rescanned() {
        controller?.invalidateForScan()
        rehearsal.reset()
        run.discard()
    }

    /// The popover's **Done**, **Cancel** and whatever else folds its list.
    func closePopoverFlow() {
        popover.close()
    }

    func popoverClosed() {
        close(.popover)
        popover.leave()
        if popover.isRunning { return }
        #if DEBUG
            if isDemo, !pageIsOpen { rehearsal.reset() }
        #endif
    }

    func windowClosed() {
        page.leave()
        #if DEBUG
            pageIsOpen = false
            if isDemo, !isRunning { rehearsal.reset() }
        #endif
    }
}
