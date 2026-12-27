import AppKit
import SwiftUI
import WholeKit

/// The window's pages, in the bar's order (docs/design/README.md, "Window bar"). Monitor and Network live in the popovers,
/// never here (VISION "Menu bar first").
enum WindowSection: String, CaseIterable, Identifiable {
    case disk
    case agents
    case tools
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .disk: "Disk"
        case .agents: "Agents"
        case .tools: "Tools"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .disk: "internaldrive"
        case .agents: "terminal"
        case .tools: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }
}

/// Whole's one window: SwiftUI in an `NSWindow`, a page at a time over a floating bar (docs/design/README.md,
/// "Window"). The window is all content: a transparent title bar over an empty toolbar, and each page draws its own
/// header.
///
/// Built when it opens and released when it closes, like the menu bar panel. The Disk section's scan and result are the
/// app's (`DiskAnalyzerModel`, shared with the popover's drawer): they outlive the window, and only its own reads end
/// with it. It reads nothing on its own: opening it adds no sampling, and a scan runs only when the user starts one.
/// While it's open, `FullDiskAccessController` re-checks Full Disk Access when Whole becomes active, for the Disk
/// section's banner. The onboarding has its own small window (`OnboardingWindowController`).
final class MainWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let state: WindowState
    private let access: FullDiskAccessController
    /// Called once the window is on screen, for the Dock icon: the window notifications it also listens to can come
    /// seconds later.
    var onShow: () -> Void = {}
    /// Called as the window closes.
    var onClose: () -> Void = {}
    var onDiskVisibility: (Bool) -> Void = { _ in }

    private func reportDiskVisibility() {
        onDiskVisibility(window?.isKeyWindow == true && state.section == .disk)
    }

    private let cleanViewer = CleanSummaryViewer(.window)

    /// The Disk page's Clean summary refreshes only while it can be seen: not on another page, minimized, hidden or
    /// wholly covered. Coming back into view checks its age again.
    private func updateCleanVisibility() {
        state.windowVisible = window?.occlusionState.contains(.visible) == true
        state.diskVisible = state.section == .disk && window?.occlusionState.contains(.visible) == true
        state.disk.visibilityChanged(state.diskVisible)
        if state.diskVisible {
            state.clean.open(cleanViewer)
        } else {
            state.clean.close(cleanViewer)
        }
        // Quick Clean was asked for, so a window in front doesn't stop it. Leaving the page stops a check, and closing the
        // window also folds its list.
        if window == nil {
            state.clean.windowClosed()
        } else if state.section != .disk {
            state.clean.page.pause()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateCleanVisibility() }

    /// Puts the window back under the pointer when macOS 27 jumps it during a drag onto another display
    /// (`WindowDragAnchor`).
    private var dragAnchor = WindowDragAnchor()
    /// A press in the title bar takes the grab (`WindowDragAnchor.began`), any other press cancels it: a release isn't
    /// always followed by a move, and the first move may already be the jump.
    private var pressMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var pendingScreenFit = false

    private func correctDragJump(in window: NSWindow) {
        if let origin = dragAnchor.moved(
            frame: window.frame, pointer: NSEvent.mouseLocation, buttonDown: NSEvent.pressedMouseButtons & 1 != 0,
            // AppKit's animated move after the jump can outlast the button: it reports a live resize.
            animating: window.inLiveResize)
        {
            // Kept on the pointer's display as AppKit keeps a dragged window: below its menu bar. (`window.screen` can
            // still be the display the jump came from.) After the release, the pointer where the drag left it.
            let pointer = dragAnchor.reference ?? NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? window.screen
            let frame = window.constrainFrameRect(NSRect(origin: origin, size: window.frame.size), to: screen)
            // Held by the menu bar, it's already there: no move, and no re-entrant pass.
            if frame.origin != window.frame.origin { window.setFrameOrigin(frame.origin) }
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let window else { return }
        correctDragJump(in: window)
        if pendingScreenFit, NSEvent.pressedMouseButtons & 1 == 0, !window.inLiveResize {
            pendingScreenFit = false
            Self.fitToScreen(window, display: true)
        }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let window else { return }
        // AppKit sends `windowDidChangeScreen` before `windowDidMove`, so correct any jump before resizing changes the
        // frame size that `WindowDragAnchor` tracks.
        correctDragJump(in: window)
        if NSEvent.pressedMouseButtons & 1 != 0 || window.inLiveResize {
            pendingScreenFit = true
            Self.fitSizeDuringDrag(window)
        } else {
            pendingScreenFit = false
            Self.fitToScreen(window, display: true)
        }
    }

    /// AppKit's animation after a released drag is over: a later animated move (a script's, at the same size) is no
    /// longer the drag's, so the grab ends. Not while the button is down: a drag can report one mid-gesture.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        dragAnchor.cancel()
        if pendingScreenFit, let window {
            pendingScreenFit = false
            Self.fitToScreen(window, display: true)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        reportDiskVisibility()
        updateCleanVisibility()
    }
    func windowDidResignKey(_ notification: Notification) { reportDiskVisibility() }

    /// The window's one size: room for the disk's list with names that don't truncate and its detail column beside it.
    static let size = NSSize(width: 1140, height: 760)

    var isOpen: Bool { window != nil }

    init(
        access: FullDiskAccessController, disk: DiskAnalyzerModel, clean: CleanSummaryModel, capture: QuickCapture,
        network: NetworkModel, awake: AwakeModel, monitor: MonitorModel
    ) {
        self.access = access
        state = WindowState(
            disk: disk, clean: clean, capture: capture, network: network, awake: awake, monitor: monitor)
        super.init()
        state.access = access.state
        state.requestAccess = { [weak self] in self?.requestAccess() }
    }

    /// Opens the window on the page it was last on, or brings it forward as it is.
    func show() { show(state.section) }

    /// Opens the window on `section`, or brings it forward and switches to `section` if it's open.
    func show(_ section: WindowSection) {
        state.section = section
        #if DEBUG
            if StatusItemController.hidden, section == .disk { state.nav.leave() }
        #endif
        if section == .disk, let category = state.disk.requestedCategory {
            state.disk.requestedCategory = nil
            state.nav.close()
            state.nav.choose(.category(category))
        }
        let opening = self.window == nil
        let window = self.window ?? makeWindow()
        self.window = window
        if StatusItemController.hidden {
            // Behind the desktop picture, as the hidden panel: drawn and captured as usual, never seen.
            window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.orderFrontRegardless()
            #if DEBUG
                if opening { DebugPointer.shared.run(in: window) }
            #endif
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        Self.fitToScreen(window, display: true, onlyIfSizeChanged: !opening)
        measureTrafficLights(in: window)
        if !StatusItemController.hidden { Self.activate() }
        reportDiskVisibility()
        onShow()
        if opening { access.viewerOpened() }
    }

    // The window's menu items (`MainMenu`), through the responder chain: the window's delegate is in it only while the
    // window is key or main, so each works on this window alone and is disabled otherwise (`validateMenuItem`).

    /// View ▸ Disk, Agents, Tools, Settings (⌘1 to ⌘4): the bar's pages.
    @objc func showPage(_ sender: NSMenuItem) {
        guard let page = sender.representedObject as? String, let section = WindowSection(rawValue: page) else {
            return
        }
        state.section = section
    }

    /// View ▸ Show as Sunburst, or as List (⌘L): the Disk page's other view, as its header's switch.
    @objc func switchDiskView(_ sender: Any?) {
        guard WindowCommands.canSwitchDiskView(state) else { return }
        state.diskView = state.diskView.other
    }

    /// Whole ▸ Settings… (⌘,): the Settings page, in this window, brought to the front.
    @objc func showSettings(_ sender: Any?) {
        show(.settings)
    }

    /// File ▸ Rescan / Scan Macintosh HD (⌘D): the Disk section's scan, as its capsule.
    @objc func scanDisk(_ sender: Any?) {
        WindowCommands.scan(state)
    }

    /// File ▸ Stop Scan (⌘.; esc on the Stop capsule): as the Disk section's Stop.
    @objc func stopDiskScan(_ sender: Any?) {
        guard WindowCommands.canStop(state) else { return }
        state.disk.stop()
    }

    /// Go ▸ Enclosing Folder (⌘↑, and ⌘[ as the breadcrumbs' Back): the folder above the one shown.
    @objc func goToEnclosingFolder(_ sender: Any?) {
        guard WindowCommands.canGoUp(state) else { return }
        state.disk.up()
    }

    /// Go ▸ Open (⌘↓): opens the selected folder, as Return does.
    @objc func openSelectedFolder(_ sender: Any?) {
        guard WindowCommands.canOpenSelection(state), let selection = state.disk.browser?.selection else { return }
        state.disk.open(selection)
    }

    /// The traffic lights' line, which the page headers clear. Measured once the window is on screen and its title bar laid out; they don't move as it resizes.
    private func measureTrafficLights(in window: NSWindow) {
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let button = buttons.lazy.compactMap { window.standardWindowButton($0) }
            .first { $0.superview != nil && $0.window === window }
        guard let top = window.contentView?.frame.maxY, let mid = button.map({ $0.convert($0.bounds, to: nil).midY }),
            top > mid
        else { return }
        // From the content's top edge (window coordinates grow upwards).
        state.trafficLightsLine = top - mid
    }

    /// The Disk section's Allow: System Settings with the guide, the tile flying from the click when it was in this
    /// window.
    private func requestAccess() {
        access.requestAccess(flyingFrom: AppActivation.click(in: window))
    }

    /// Brings the app forward (`AppActivation.bringForward()`).
    private static func activate() { AppActivation.bringForward() }

    #if DEBUG
        /// `-WholeDebugWindowSize 1400x900`: the window's content size, for screenshots.
        private static var debugSize: NSSize? {
            guard let text = UserDefaults.standard.string(forKey: "WholeDebugWindowSize") else { return nil }
            let parts = text.split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return NSSize(width: parts[0], height: parts[1])
        }
    #endif

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: MainWindowView(state: state))
        // The window keeps its own size; SwiftUI's ideal size would shrink it to the content.
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty unified toolbar only makes the title bar taller (66 pt on macOS 27, 32 pt without it), so the traffic
        // lights sit inside the floating panel, below its top edge.
        window.toolbar = Self.toolbar()
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setContentSize(Self.size)
        window.delegate = self
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
            [weak self, weak window] event in
            if let window, event.window === window {
                if event.type == .leftMouseUp {
                    self?.dragAnchor.released()
                    if self?.pendingScreenFit == true, !window.inLiveResize {
                        self?.pendingScreenFit = false
                        Self.fitToScreen(window, display: true)
                    }
                } else if event.locationInWindow.y >= window.contentLayoutRect.maxY {
                    // Only the title bar drags the window: the strip above the content layout rect (title bar and
                    // toolbar).
                    self?.dragAnchor.began(
                        frame: window.frame, pointer: window.convertPoint(toScreen: event.locationInWindow))
                } else {
                    self?.dragAnchor.cancel()
                }
            }
            return event
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak window] _ in
            MainActor.assumeIsolated {
                if let window { Self.fitToScreen(window, display: true) }
            }
        }
        window.center()
        #if DEBUG
            // `-WholeDebugWindowSize 1400x900` sizes it for a screenshot and leaves the saved frame alone.
            if let size = Self.debugSize {
                window.setContentSize(size)
                window.center()
                return finish(window)
            }
        #endif
        // After centering: a saved frame from an earlier session wins.
        window.setFrameAutosaveName("dev.whole.window")
        Self.fitToScreen(window, display: false)
        return finish(window)
    }

    /// Keeps the window at `Self.size` when the display has room and caps it to the screen's `visibleFrame` otherwise,
    /// preserving the top-left corner when possible.
    private static func fitToScreen(_ window: NSWindow, display: Bool, onlyIfSizeChanged: Bool = false) {
        #if DEBUG
            if Self.debugSize != nil { return }
        #endif
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let preferred = window.frameRect(forContentRect: NSRect(origin: .zero, size: Self.size)).size
        let fitted = WindowGrid.fittedFrame(window.frame, preferred: preferred, visible: screen.visibleFrame)
        if onlyIfSizeChanged, fitted.size == window.frame.size { return }
        guard fitted != window.frame else { return }
        window.setFrame(fitted, display: display)
    }

    /// Adjusts only the window's size when a drag crosses onto a display that needs a different cap, keeping its top
    /// edge under the pointer without snapping horizontally mid-drag.
    private static func fitSizeDuringDrag(_ window: NSWindow) {
        #if DEBUG
            if Self.debugSize != nil { return }
        #endif
        guard let screen = window.screen else { return }
        let preferred = window.frameRect(forContentRect: NSRect(origin: .zero, size: Self.size)).size
        let fitted = WindowGrid.fittedFrame(window.frame, preferred: preferred, visible: screen.visibleFrame)
        guard fitted.size != window.frame.size else { return }
        let resized = NSRect(x: window.frame.minX, y: fitted.minY, width: fitted.width, height: fitted.height)
        window.setFrame(resized, display: true)
    }

    private func finish(_ window: NSWindow) -> NSWindow {
        // Hidden in the title bar, but named in the Window menu, Mission Control and ⌘Tab's window list.
        window.title = state.section.title
        state.onChange = { [weak self, weak window, weak state] in
            window?.title = state?.section.title ?? ""
            self?.reportDiskVisibility()
            self?.updateCleanVisibility()
        }
        return window
    }

    private static func toolbar() -> NSToolbar { NSToolbar(identifier: "dev.whole.window") }

    func windowWillClose(_ notification: Notification) {
        // Released on close: the next open builds it again. The window's own reads end; a running scan goes on and its
        // result stays, for the popover's drawer and the next open.
        state.disk.windowClosed()
        FileIcons.shared.cancelPreload()
        state.onChange = nil
        window?.delegate = nil
        window = nil
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
        pressMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        pendingScreenFit = false
        dragAnchor = WindowDragAnchor()
        reportDiskVisibility()
        updateCleanVisibility()
        access.viewerClosed()
        onClose()
    }
}

/// What the window shows, shared between the controller (which opens the window on a section)
/// and the view.
@Observable final class WindowState {
    var diskVisible = false
    /// Where the pointer is, for the agent's eyes.
    let gaze = AgentGaze()
    var windowVisible = false
    /// Whether what moves by itself on any page can be seen.
    var visible: Bool { windowVisible || showsDiskMotion }
    var showsDiskMotion: Bool {
        #if DEBUG
            if DebugPointer.script != nil { return true }
        #endif
        return diskVisible
    }
    var section: WindowSection = .disk {
        didSet {
            // Its own page again goes back to the page as it opens.
            if section != oldValue { nav.leave() } else { nav.home() }
            onChange?()
        }
    }
    /// Where each page is inside itself, in the layouts being compared.
    let nav = PageNav()
    /// How the Disk section shows a scan's folders: the list or the sunburst (the header's switch, View ▸ as List /
    /// as Sunburst): remembered across opens and launches.
    var diskView: DiskView {
        didSet { defaults.set(diskView.rawValue, forKey: Self.diskViewKey) }
    }
    /// How far below the content's top edge the traffic lights' centers are (`measureTrafficLights`). 26 pt on macOS 27, where the title bar with its empty
    /// toolbar is 66 pt tall, so its middle is lower than the lights.
    var trafficLightsLine: CGFloat = WholeMetrics.titleBarLine
    /// What the latest Full Disk Access check said, for the Disk section's banner.
    var access = FullDiskAccessState()
    /// The Disk section's scan and its result: the app's, shared with the popover's drawer, and kept after the window
    /// closes (`DiskAnalyzerModel`).
    let disk: DiskAnalyzerModel
    /// What can be cleaned, for the Disk page: the app's, shared with the popover's drawer. The window's controller opens
    /// and closes it as the page comes into view and leaves it.
    let clean: CleanSummaryModel
    /// The app pointed at while the user picks what to clean, in the list or the window's bar.
    let cleanFocus = CleanFocus()
    /// The Tools page's, each the app's one: what runs there runs in the popover too.
    let capture: QuickCapture
    let network: NetworkModel
    let awake: AwakeModel
    let monitor: MonitorModel
    /// The banner's Allow: System Settings with the guide.
    @ObservationIgnored var requestAccess: () -> Void = {}
    /// Keeps the window's title on the section.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    static let diskViewKey = "WholeDiskView"

    init(
        disk: DiskAnalyzerModel, clean: CleanSummaryModel, capture: QuickCapture, network: NetworkModel,
        awake: AwakeModel, monitor: MonitorModel = MonitorModel(), defaults: UserDefaults = .standard
    ) {
        self.disk = disk
        self.clean = clean
        self.capture = capture
        self.network = network
        self.monitor = monitor
        self.awake = awake
        self.defaults = defaults
        diskView = defaults.string(forKey: Self.diskViewKey).flatMap(DiskView.init(rawValue:)) ?? .list
    }
}

extension MainWindowController: NSMenuItemValidation {
    /// Each item by what the window shows: the page by a check, Rescan or Scan Macintosh HD by
    /// whether there's a scan to repeat, and the disk's items only on the Disk section, when they'd do something.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(showPage(_:)):
            menuItem.state = menuItem.representedObject as? String == state.section.rawValue ? .on : .off
            return true
        case #selector(scanDisk(_:)):
            menuItem.title = WindowCommands.scanTitle(state)
            return WindowCommands.canScan(state)
        case #selector(stopDiskScan(_:)): return WindowCommands.canStop(state)
        case #selector(switchDiskView(_:)):
            menuItem.title = state.diskView.other.action
            return WindowCommands.canSwitchDiskView(state)
        case #selector(goToEnclosingFolder(_:)): return WindowCommands.canGoUp(state)
        case #selector(openSelectedFolder(_:)): return WindowCommands.canOpenSelection(state)
        default: return true
        }
    }
}

/// When the window's menu items apply: on the Disk section only (the page they act on is the one shown), Rescan while
/// no scan runs, Stop while one does, and the Go items over a finished scan.
enum WindowCommands {
    static func scanTitle(_ state: WindowState) -> String {
        state.disk.hasScan ? "Rescan" : DiskScanRoot.action
    }

    static func scan(_ state: WindowState) {
        guard canScan(state) else { return }
        state.disk.start()
    }

    static func canScan(_ state: WindowState) -> Bool {
        state.section == .disk && !state.disk.isRunning && !state.clean.isRunning && !state.clean.isAsking
    }

    static func canStop(_ state: WindowState) -> Bool {
        state.section == .disk && state.disk.isRunning
    }

    static func canGoUp(_ state: WindowState) -> Bool {
        showsFolders(state) && !state.disk.blocksBrowsing && (state.disk.browser?.breadcrumbs.count ?? 0) > 1
    }

    static func canOpenSelection(_ state: WindowState) -> Bool {
        guard showsFolders(state), !state.disk.blocksBrowsing, let browser = state.disk.browser,
            let selection = browser.selection
        else { return false }
        return browser.canOpen(descendant: selection)
    }

    /// The Disk section's view switch, over a scan.
    static func canSwitchDiskView(_ state: WindowState) -> Bool {
        showsFolders(state) && state.disk.hasScan
    }

    /// Quick Clean's list takes the folders' place.
    private static func showsFolders(_ state: WindowState) -> Bool {
        state.section == .disk && state.clean.page.rows == nil && state.nav.diskFilter.text.isEmpty
    }
}

/// How the Disk section shows a scan's folders (docs/design/README.md, "Disk analyzer"): the list, or the sunburst.
enum DiskView: String {
    case list
    case sunburst

    /// The header's switch shows the other view: its symbol, and its name as the switch's label.
    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .sunburst: "chart.pie"
        }
    }

    /// What switching to it is called, in the header and the View menu.
    var action: String {
        switch self {
        case .list: "Show as List"
        case .sunburst: "Show as Sunburst"
        }
    }

    /// With ⌘: the other view.
    static let key = "l"

    var other: DiskView { self == .list ? .sunburst : .list }
}

/// The window's content: the page, and the bar over it (`WindowBar`).
struct MainWindowView: View {
    let state: WindowState

    var body: some View {
        @Bindable var state = state
        @Bindable var disk = state.disk
        @Bindable var updates = UpdateNotice.shared
        @Bindable var usage = UsageModel.shared
        // In a window the title bar is transparent and the content runs under it. In full screen macOS hides the title
        // bar strip and slides it over the content on demand, so nothing leaves room for it, and the line is the middle
        // of a header.
        GeometryReader { geometry in
            let column = WindowColumn(width: geometry.size.width)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(LayoutEnvironment(state: state))
                .overlay(alignment: .bottom) {
                    PageBar(state: state)
                }
                .toast($disk.toast, above: WholeMetrics.barClearance)
                // Tips stay inside the window.
                .tipBounds()
                // The column every page lays out in.
                .environment(\.windowColumn, column)
                .pointerMoves { phase in
                    if case .active(let point) = phase { state.gaze.pointer = point } else { state.gaze.pointer = nil }
                }
        }
        .sheet(isPresented: $updates.presented) {
            UpdateSheet(updates: updates)
                .interactiveDismissDisabled(updates.installing)
        }
        .sheet(isPresented: $usage.presented) { UsageSheet() }
        .environment(\.titleBarLine, state.trafficLightsLine)
        .ignoresSafeArea()
        // Whole draws its own neutral focus rings (`focusRing`, a row's, the disk bar's), never the accent's.
        .focusEffectDisabled().observeWholeAppearance()
        #if DEBUG
            .overlay(alignment: .topTrailing) { HeaderIdeaSwitch() }
            .ignoresSafeArea()
            .overlay { DebugPointerShown() }
        #endif
    }

    private var page: some View {
        VStack(spacing: 0) {
            switch state.section {
            case .agents where HeaderIdeas.shared.idea.isLayout: LayoutAgents(state: state)
            case .tools where HeaderIdeas.shared.idea.isLayout: LayoutTools(state: state)
            case .settings where HeaderIdeas.shared.idea.isLayout: LayoutSettings(state: state)
            case .disk: DiskWindowSection(state: state)
            case .agents: AgentsSection(state: state)
            case .tools: ToolsSection(state: state)
            case .settings: SettingsSection(state: state)
            }
        }
    }
}

extension EnvironmentValues {
    /// How far below the content's top the traffic lights' line is, which the page headers clear.
    @Entry var titleBarLine: CGFloat = WholeMetrics.titleBarLine
    /// The section's column: how far its content's text sits from the section's sides (`WindowColumn`).
    @Entry var windowColumn = WindowColumn(width: 0)
}

/// A window section's column (docs/design/README.md, "Window grid"): its header, content and footer share one leading
/// and trailing edge (`WindowGrid`).
struct WindowColumn: Equatable {
    /// The section's width.
    let width: CGFloat
    let grid: WindowGrid
    /// From the section's leading and trailing edges to its text.
    let side: CGFloat

    init(width: CGFloat) {
        self.width = width
        grid = WindowGrid(width: width)
        side = grid.side
    }

    /// From the section's edges to what draws its highlight in the edge inset around its text (a list's rows), so the
    /// rows' text stays on the column's edge.
    var edge: CGFloat { side - (WholeMetrics.inset - WholeMetrics.edgeInset) }
}

/// Bringing Whole forward, for its windows.
enum AppActivation {
    /// Brings the app forward. `activate()` is only a request, and from a key press in the menu bar panel (⌘↩), which
    /// doesn't activate the app, macOS ignores it while another app is frontmost and the window opened behind it. It
    /// rarely reports the app active by the next line, so the forcing calls run on most opens, a click included; they're
    /// harmless when the app is already coming forward. It brings the onboarding back in front of System Settings, too.
    static func bringForward() {
        NSApp.activate()
        guard !NSApp.isActive else { return }
        NSRunningApplication.current.activate(options: .activateAllWindows)
        legacyActivate(NSApp)
    }

    /// Where the user just clicked, in screen coordinates, if it was inside `window`: where the guide's tile flies from.
    static func click(in window: NSWindow?) -> NSPoint? {
        let click = NSEvent.mouseLocation
        guard let window, window.isVisible, window.frame.contains(click) else { return nil }
        return click
    }
}

/// `activate(ignoringOtherApps:)`, deprecated since macOS 14 but the only call that still brings an app forward from a
/// key press in a non-activating panel (macOS 26 and 27). Called through a protocol the app conforms to, so the build
/// stays free of deprecation warnings.
private protocol LegacyActivation {
    func activate(ignoringOtherApps flag: Bool)
}

extension NSApplication: LegacyActivation {}

private func legacyActivate(_ app: NSApplication) {
    (app as any LegacyActivation).activate(ignoringOtherApps: true)
}
