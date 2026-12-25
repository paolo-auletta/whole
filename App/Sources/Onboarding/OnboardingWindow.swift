import AppKit
import SwiftUI
import WholeKit

/// The onboarding's own window: small for the welcome (`WholeMetrics.onboardingWelcome`), then wide
/// (`onboardingWindow`), with the traffic lights over a transparent title bar and the window movable by its background. It's a real window for the Dock icon,
/// like the main one (`DockIconController`). Built when it opens and released when it closes.
///
/// It opens on its own at the first launch, and at each launch until it's completed, on the page it reached (System
/// Settings' "Quit & Reopen" after a grant; `OnboardingRecord`). While it's open it re-checks Full Disk Access with the
/// shared `FullDiskAccessController`. When a permission is granted on its page, "Allowed" shows for a beat
/// (`WholeMotion.grantBeat`) and it moves on. The last page's button completes the onboarding, closes the window and
/// opens the menu bar panel (`onFinish`). Closing the window completes it too.
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    /// Called once the window is on screen, for the Dock icon.
    var onShow: () -> Void = {}
    /// Called as the window closes.
    var onClose: () -> Void = {}
    /// The last page's Continue, after the window has closed: open the menu bar panel.
    var onFinish: () -> Void = {}

    private let access: FullDiskAccessController
    private let capture: QuickCapture
    private let awake: AwakeModel
    private let record: OnboardingRecord
    private var window: NSWindow?
    private var model: OnboardingModel?
    private var beat: Task<Void, Never>?
    /// The window is changing size between the welcome and the other pages.
    private var crossing: Task<Void, Never>?
    /// Set as the app quits (Settings' "Quit & Reopen"): a window closed by quitting doesn't complete the onboarding.
    private var terminating = false
    private var terminationObserver: NSObjectProtocol?
    /// Coming back to Whole by hand on Keep Awake's page: the switch may be on by now.
    private var activationObserver: NSObjectProtocol?
    private var lidCheck: Task<Void, Never>?

    var isOpen: Bool { window != nil }

    init(access: FullDiskAccessController, capture: QuickCapture, awake: AwakeModel, record: OnboardingRecord) {
        self.access = access
        self.capture = capture
        self.awake = awake
        self.record = record
        super.init()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.terminating = true } }
    }

    /// Brings the window forward, or opens it on the page it reached while the onboarding isn't completed. Returns
    /// whether it's showing.
    @discardableResult func showIfDue() -> Bool {
        guard let step = isOpen ? .welcome : record.dueStep else { return false }
        show(at: step)
        return true
    }

    /// Opens the window on `step`, or brings it forward if it's open.
    func show(at step: OnboardingStep = .welcome) {
        if window == nil {
            capture.refreshPermission()
            let canHoldLid = awake.hasLidHelper && PowerSource.hasLid()
            var flow = OnboardingFlow(
                startingAt: step, holdsLid: canHoldLid && MenuBarSettingsModel.shared.popover.awake,
                capturesText: capture.settings.enabled, screenRecording: capture.screenRecording)
            flow.update(access.report)
            let model = OnboardingModel(flow: flow, capture: capture, canHoldLid: canHoldLid)
            model.primary = { [weak self] in self?.primary() }
            model.back = { [weak self] in self?.back() }
            model.skip = { [weak self] in self?.skip() }
            model.allow = { [weak self] in self?.allow() }
            model.recording = { [weak self] access in self?.reported(access) }
            model.allowLid = { [weak self] in self?.allowLid() }
            self.model = model
            window = makeWindow(model)
            record.markShown(on: flow.step)
            access.addReportHandler(for: self) { [weak self] report in self?.reported(report) }
            access.viewerOpened()
            if canHoldLid { checkLid() }
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { if self?.model?.flow.step == .keepAwake { self?.checkLid() } }
            }
            // Reopened after the grant: Screen Recording is known at once, so nothing else would report it. Full Disk
            // Access comes with the first report.
            if step == .quickCapture, capture.screenRecording == .granted { granted(on: .quickCapture) }
        }
        if StatusItemController.hidden, let window {
            // Behind the desktop picture, as the hidden main window.
            window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.orderFrontRegardless()
            #if DEBUG
                DebugPointer.shared.run(in: window)
            #endif
        } else {
            window?.makeKeyAndOrderFront(nil)
            AppActivation.bringForward()
        }
        onShow()
    }

    /// Access went from missing to granted (the guide has closed): back in front of System Settings.
    func accessGranted() {
        guard isOpen else { return }
        show()
    }

    private func makeWindow(_ model: OnboardingModel) -> NSWindow {
        let hosting = NSHostingController(
            rootView: OnboardingView(model: model).focusEffectDisabled().observeWholeAppearance())
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone]
        window.setContentSize(Self.size(model.flow.step))
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        // Named in the Window menu, Mission Control and ⌘Tab's window list.
        window.title = "Welcome to Whole"
        window.delegate = self
        window.center()
        return window
    }

    // MARK: Pages

    private func reported(_ report: FullDiskAccessReport) {
        guard let model else { return }
        if model.flow.update(report) { granted(on: .fullDiskAccess) }
    }

    private func reported(_ access: ScreenRecordingAccess) {
        guard let model else { return }
        if model.flow.update(access) { granted(on: .quickCapture) }
    }

    /// Reads whether the lid can be held. `asking` (Allow…) registers the helper, then leads to its switch.
    private func checkLid(asking: Bool = false) {
        guard asking || lidCheck == nil else { return }
        lidCheck?.cancel()
        lidCheck = Task { [weak self] in
            guard let access = await self?.awake.lidAccess(asking: asking), !Task.isCancelled, let self else { return }
            self.lidCheck = nil
            guard let model = self.model else { return }
            if model.flow.update(access) { self.granted(on: .keepAwake) }
            if asking, access == .needsApproval, model.flow.step == .keepAwake { self.awake.openLoginItems() }
        }
    }

    private func allowLid() { checkLid(asking: true) }

    /// The user allowed the lid helper (the guide has closed): back in front of System Settings.
    func lidAllowed() {
        guard isOpen else { return }
        show()
        checkLid(asking: true)
    }

    /// A permission was granted: on its page, "Allowed" for a beat, then on to the next one.
    private func granted(on page: OnboardingStep) {
        guard model?.flow.step == page else { return }
        beat?.cancel()
        beat = Task { [weak self] in
            guard (try? await Task.sleep(for: WholeMotion.grantBeat)) != nil, let self, let model = self.model else {
                return
            }
            if model.flow.advanceAfterGrant(on: page) { self.moved() }
        }
    }

    private func primary() {
        guard let model, crossing == nil else { return }
        if model.flow.step == .welcome { return cross { _ = $0.advance() } }
        if model.flow.advance() { return finish() }
        moved()
    }

    private func back() {
        guard let model, crossing == nil else { return }
        if model.flow.index == 1 { return cross { $0.back() } }
        model.flow.back()
        moved()
    }

    /// Between the welcome and the wide pages, one thing at a time: the page fades out, the empty window changes size,
    /// and the next page fades in as it settles.
    private func cross(_ change: @escaping (inout OnboardingFlow) -> Void) {
        guard let model else { return }
        guard animates else {
            change(&model.flow)
            return moved()
        }
        model.contentShown = false
        crossing = Task { [weak self] in
            guard (try? await Task.sleep(for: WholeMotion.windowGrowDelay)) != nil, let self else { return }
            change(&model.flow)
            self.moved()
            guard (try? await Task.sleep(for: WholeMotion.windowContentDelay)) != nil else { return }
            model.contentShown = true
            self.crossing = nil
        }
    }

    private var animates: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !WholeMotion.isReduced
    }

    /// Skip for Now: on without the permission.
    private func skip() {
        model?.flow.skip()
        moved()
    }

    private func allow() {
        access.requestAccess(flyingFrom: AppActivation.click(in: window))
    }

    /// On another page: a relaunch comes back to it, and the guide over System Settings goes with its own.
    private func moved() {
        guard let step = model?.flow.step else { return }
        record.markReached(step)
        if step != .fullDiskAccess { access.dismissGuide() }
        PermissionGuide.closeCurrent()
        resize(for: step)
    }

    private static func size(_ step: OnboardingStep) -> CGSize {
        step == .welcome ? WholeMetrics.onboardingWelcome : WholeMetrics.onboardingWindow
    }

    /// Grows after the welcome, and shrinks back to it, around the window's center and inside its screen.
    private func resize(for step: OnboardingStep) {
        guard let window else { return }
        let size = window.frameRect(forContentRect: CGRect(origin: .zero, size: Self.size(step))).size
        guard size != window.frame.size else { return }
        var frame = CGRect(
            x: (window.frame.midX - size.width / 2).rounded(), y: (window.frame.midY - size.height / 2).rounded(),
            width: size.width, height: size.height)
        if let screen = window.screen?.visibleFrame {
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - size.width))
            frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - size.height))
        }
        guard animates else {
            window.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = WholeMotion.windowGrow
            let curve = WholeMotion.windowGrowCurve
            context.timingFunction = CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
            window.animator().setFrame(frame, display: true)
        }
    }

    /// The last page's Continue: complete, close, and open the menu bar panel once the app has stepped back. Closing
    /// the last real window turns Whole back into a menu bar app (`DockIconController`), and macOS then activates
    /// another app, which would close a panel opened before it: the panel waits for that, or `finishWait` at most.
    private func finish() {
        record.markCompleted()
        window?.close()
        AfterAnotherAppActivates(within: Self.finishWait) { [weak self] in self?.onFinish() }.start()
    }

    /// The longest the menu bar panel waits for another app to come forward after the window closes.
    static let finishWait: TimeInterval = 0.6

    #if DEBUG
        /// `-WholeDebugGuide YES`: presses Allow as the window opens, flying from its center. On Keep Awake's page, a
        /// moment later, for its grant.
        func pressAllowForDebugging() {
            if model?.flow.step == .keepAwake {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.allowLid() }
                return
            }
            access.requestAccess(flyingFrom: window.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) })
        }

        /// `-WholeDebugOnboardingAdvance N`: presses the primary button every N seconds, to see the transitions.
        func pressPrimaryForDebugging() {
            primary()
        }
    #endif

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        // Closing it is a way to finish; quitting isn't (it may be Settings' "Quit & Reopen").
        if !terminating { record.markCompleted() }
        beat?.cancel()
        beat = nil
        crossing?.cancel()
        crossing = nil
        lidCheck?.cancel()
        lidCheck = nil
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        access.removeReportHandler(for: self)
        access.viewerClosed()
        window?.delegate = nil
        window = nil
        model = nil
        onClose()
    }
}

/// Runs `action` once, on the main thread, right after another app comes forward, or after `within` if none does.
private final class AfterAnotherAppActivates {
    private let within: TimeInterval
    private let action: () -> Void
    private var observer: NSObjectProtocol?
    private var done = false

    init(within: TimeInterval, action: @escaping () -> Void) {
        self.within = within
        self.action = action
    }

    /// Keeps itself alive until it has run.
    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { DispatchQueue.main.async { self.run() } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + within) { self.run() }
    }

    private func run() {
        guard !done else { return }
        done = true
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        action()
    }
}
