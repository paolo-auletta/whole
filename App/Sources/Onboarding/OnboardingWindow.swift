import AppKit
import SwiftUI
import WholeKit

/// The onboarding's own window: small and fixed (`WholeMetrics.onboardingWindow`), with the traffic
/// lights over a transparent title bar and the window movable by its background. It's a real window for the Dock icon,
/// like the main one (`DockIconController`). Built when it opens and released when it closes.
///
/// It opens on its own at the first launch, and again at launch to pick the onboarding up after System Settings'
/// "Quit & Reopen" (`OnboardingRecord`). While it's open it re-checks Full Disk Access with the shared
/// `FullDiskAccessController`. When access is granted on the Full Disk Access page, "Allowed" shows for a beat
/// (`WholeMotion.grantBeat`) and it moves on to "You're set", whose live preview of the popover asks for the popover's
/// own reads (`onPreview`) only while it's shown. That page's Continue completes the onboarding, closes the window and
/// opens the menu bar panel (`onFinish`). Skip for Now and closing the window complete it too.
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    /// Called once the window is on screen, for the Dock icon.
    var onShow: () -> Void = {}
    /// Called as the window closes.
    var onClose: () -> Void = {}
    /// "You're set" is shown (true) or gone (false): the popover's on-open reads, counted with the popover's own.
    var onPreview: (Bool) -> Void = { _ in }
    /// The last page's Continue, after the window has closed: open the menu bar panel.
    var onFinish: () -> Void = {}

    private let access: FullDiskAccessController
    private let monitor: MonitorModel
    private let record: OnboardingRecord
    private var window: NSWindow?
    private var model: OnboardingModel?
    private var previewing = false
    /// The window is visible (not minimized, on another Space or covered). The preview asks for reads only while
    /// "You're set" is the page (the flow's step, not the page view's appear and disappear, which overlap in a
    /// transition) and the window is visible.
    private var windowVisible = true
    private var beat: Task<Void, Never>?
    /// Set as the app quits (Settings' "Quit & Reopen"): a window closed by quitting doesn't complete the onboarding.
    private var terminating = false
    private var terminationObserver: NSObjectProtocol?

    var isOpen: Bool { window != nil }

    init(access: FullDiskAccessController, monitor: MonitorModel, record: OnboardingRecord) {
        self.access = access
        self.monitor = monitor
        self.record = record
        super.init()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.terminating = true } }
    }

    /// Opens the window on `step`, or brings it forward if it's open.
    func show(at step: OnboardingStep = .welcome) {
        if window == nil {
            var flow = OnboardingFlow(startingAt: step)
            flow.update(access.report)
            let model = OnboardingModel(flow: flow, monitor: monitor)
            model.primary = { [weak self] in self?.primary() }
            model.back = { [weak self] in self?.back() }
            model.skip = { [weak self] in self?.skip() }
            model.allow = { [weak self] in self?.allow() }
            self.model = model
            window = makeWindow(model)
            record.markShown()
            // Opened straight on "You're set" (a resume after "Quit & Reopen"): arriving there is fresh activity.
            if flow.step == .done { reached(.done) }
            access.addReportHandler(for: self) { [weak self] report in self?.reported(report) }
            access.viewerOpened()
        }
        window?.makeKeyAndOrderFront(nil)
        AppActivation.bringForward()
        if let window { windowVisible = window.occlusionState.contains(.visible) }
        updatePreview()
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
        window.setContentSize(WholeMetrics.onboardingWindow)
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
        guard model.flow.update(report), model.flow.step == .fullDiskAccess else { return }
        // "Allowed" for a beat, then on to "You're set".
        beat?.cancel()
        beat = Task { [weak self] in
            guard (try? await Task.sleep(for: WholeMotion.grantBeat)) != nil, let self, let model = self.model else {
                return
            }
            if model.flow.advanceAfterGrant() { self.reached(model.flow.step) }
            self.updatePreview()
        }
    }

    private func primary() {
        guard let model else { return }
        let leaving = model.flow.step
        if model.flow.advance() { return finish() }
        // Past Full Disk Access without a grant (Continue when access is unknown): the guide goes too.
        if leaving == .fullDiskAccess { access.dismissGuide() }
        reached(model.flow.step)
        updatePreview()
    }

    private func back() {
        model?.flow.back()
        updatePreview()
    }

    /// Skip for Now: the onboarding is complete, without access, and still shows "You're set".
    private func skip() {
        record.markCompleted()
        access.dismissGuide()
        model?.flow.skip()
        updatePreview()
    }

    private func allow() {
        record.markAllowRequested()
        access.requestAccess(flyingFrom: AppActivation.click(in: window))
    }

    private func reached(_ step: OnboardingStep) {
        guard !record.isCompleted else { return }
        record.markReached(step)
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

    private func updatePreview() {
        setPreview(model?.flow.step == .done && windowVisible)
    }

    private func setPreview(_ shown: Bool) {
        guard shown != previewing else { return }
        previewing = shown
        onPreview(shown)
    }

    #if DEBUG
        /// `-WholeDebugGuide YES`: presses Allow as the window opens, flying from its center.
        func pressAllowForDebugging() {
            record.markAllowRequested()
            access.requestAccess(flyingFrom: window.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) })
        }

        /// `-WholeDebugOnboardingAdvance N`: presses the primary button every N seconds, to see the transitions.
        func pressPrimaryForDebugging() {
            primary()
        }
    #endif

    // MARK: NSWindowDelegate

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        windowVisible = window.occlusionState.contains(.visible)
        updatePreview()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing it is a way to finish; quitting isn't (it may be Settings' "Quit & Reopen").
        if !terminating { record.markCompleted() }
        beat?.cancel()
        beat = nil
        windowVisible = true
        setPreview(false)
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
