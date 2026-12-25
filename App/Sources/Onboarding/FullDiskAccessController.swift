import AppKit
import Observation
import WholeKit

/// The latest Full Disk Access report, for the views that show it (the onboarding's row, the Disk section's banner).
@Observable final class FullDiskAccessState {
    fileprivate(set) var report: FullDiskAccessReport?
    var status: FullDiskAccessStatus { FullDiskAccessStatus(report) }
}

/// Knows whether Whole has Full Disk Access while someone can see it, and asks for it. One for the app, shared by the
/// onboarding window and the main window.
///
/// It checks (`ProtectedRootsAccessProbe.check()`, the probe `whole status` uses) when a window that shows access
/// opens, each time Whole becomes active while one is open or the System Settings guide is, and every `pollInterval`
/// while the guide is open, so a grant made while Settings is in front is noticed without a restart. Nothing runs
/// otherwise: no observer and no timer while those windows and the guide are all closed, and it never touches the
/// sampling clock.
///
/// When access becomes granted after a check said it wasn't, it closes the guide and calls `onGranted`, which brings
/// the window the user came from back in front of Settings.
final class FullDiskAccessController {
    let state = FullDiskAccessState()
    /// Access went from missing to granted.
    var onGranted: () -> Void = {}

    var report: FullDiskAccessReport? { state.report }

    private let probe: ProtectedRootsAccessProbe
    /// The open windows that show access.
    private var viewers = 0
    private var reportHandlers: [ObjectIdentifier: (FullDiskAccessReport) -> Void] = [:]
    private var guide: PermissionGuide?
    private var activation: NSObjectProtocol?
    private var poll: Timer?
    private var checking = false
    private var checkAgain = false

    /// While the guide is open: cheap (one `open` per protected root), and only for as long as the user is in
    /// Settings.
    static let pollInterval: TimeInterval = 2

    init(probe: ProtectedRootsAccessProbe) {
        self.probe = probe
        #if DEBUG
            scheduleDebugGrant()
        #endif
    }

    #if DEBUG
        /// `-WholeDebugAccess granted|denied|partial|unknown` pins the report, for screenshots and the Gallery, and
        /// `-WholeDebugGrantIn 3` turns it to granted that many seconds after launch, to see the grant's beat.
        private var pinned: FullDiskAccessReport? = {
            guard let value = UserDefaults.standard.string(forKey: "WholeDebugAccess"),
                let access = FullDiskAccess(rawValue: value)
            else { return nil }
            let roots: [ProtectedRootAccess] =
                access == .partial
                ? [
                    .init(name: "Mail", path: "~/Library/Mail", access: .denied),
                    .init(name: "Messages", path: "~/Library/Messages", access: .readable),
                    .init(name: "Safari", path: "~/Library/Safari", access: .denied),
                ] : []
            return FullDiskAccessReport(fullDiskAccess: access, roots: roots)
        }()

        private func scheduleDebugGrant() {
            let delay = UserDefaults.standard.double(forKey: "WholeDebugGrantIn")
            guard pinned != nil, delay > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.pinned = FullDiskAccessReport(fullDiskAccess: .granted, roots: [])
                self?.check()
            }
        }
    #endif

    /// A window that shows access opened: check now, and on each activation while it's open.
    func viewerOpened() {
        viewers += 1
        watch()
        check()
    }

    /// The last window that shows access closed: the guide goes with it, so nothing is left watching Settings.
    func viewerClosed() {
        viewers = max(viewers - 1, 0)
        if viewers == 0 { dismissGuide() }
        watch()
    }

    /// Closes the guide, if it's open (its `onClose` stops the poll).
    func dismissGuide() {
        guide?.close()
    }

    /// Calls `handler` with each new report until `removeReportHandler(for:)`.
    func addReportHandler(for owner: AnyObject, _ handler: @escaping (FullDiskAccessReport) -> Void) {
        reportHandlers[ObjectIdentifier(owner)] = handler
    }

    func removeReportHandler(for owner: AnyObject) {
        reportHandlers[ObjectIdentifier(owner)] = nil
    }

    /// Opens System Settings on Full Disk Access with the guide over it. `click` is where the user clicked Allow, when
    /// that was in Whole's window: the guide's tile flies from there.
    func requestAccess(flyingFrom click: NSPoint?) {
        guide?.close()
        PermissionGuide.closeCurrent()
        let guide = PermissionGuide()
        guide.onClose = { [weak self, weak guide] in
            guard let self, self.guide === guide else { return }
            self.guide = nil
            self.watch()
        }
        self.guide = guide
        guide.open(flyingFrom: click)
        watch()
        check()
    }

    /// Checks now, or right after the check that's running.
    func check() {
        #if DEBUG
            if let pinned { return apply(pinned) }
        #endif
        guard !checking else {
            checkAgain = true
            return
        }
        checking = true
        let probe = probe
        Task { [weak self] in
            let report = await probe.check()
            guard let self else { return }
            self.checking = false
            self.apply(report)
            // A check queued meanwhile runs only if someone still watches: nothing runs once both are closed.
            if self.checkAgain {
                self.checkAgain = false
                if self.viewers > 0 || self.guide != nil { self.check() }
            }
        }
    }

    private func apply(_ report: FullDiskAccessReport) {
        let before = state.report
        state.report = report
        for handler in reportHandlers.values { handler(report) }
        guard report.fullDiskAccess == .granted, let before, before.fullDiskAccess != .granted else { return }
        guide?.close()
        onGranted()
    }

    /// Observes activation while the window or the guide is open, and polls while the guide is.
    private func watch() {
        let active = viewers > 0 || guide != nil
        if active, activation == nil {
            activation = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        } else if !active, let activation {
            NotificationCenter.default.removeObserver(activation)
            self.activation = nil
        }
        if !active { checkAgain = false }
        if guide != nil, poll == nil {
            let poll = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            poll.tolerance = Self.pollInterval / 4
            RunLoop.main.add(poll, forMode: .common)
            self.poll = poll
        } else if guide == nil, let poll {
            poll.invalidate()
            self.poll = nil
        }
    }
}
