import AppKit
import SwiftUI
import WholeKit

/// The menu bar item (Whole's ring, `MenuBarIcon`) and the panel it opens (`PopoverView`: the Monitor and Network
/// sections, switched from its header; it opens on the section shown last).
///
/// Every click on the item toggles the panel. On macOS 27 a click begins an expanded-interface session, for which macOS
/// draws and holds its own highlight; a click while it lasts reaches only the global monitor, which ends it. The item
/// then draws none, except for a panel opened without a click (`open()`), which has no session: the item draws that
/// one's selection itself. macOS draws a session's highlight outside the item's image, and widens it in place, over the
/// neighboring items, before it moves a wider item: so before the item's width changes, the item ends the session and
/// draws the open panel's selection itself (`takeOverSelection()`). On macOS 26 the button's target/action toggles the
/// panel and the item draws the highlight (docs/STACK.md, "Popovers").
///
/// This class closes the panel on a click on the item, Escape, a click elsewhere (in another app or in Whole's window),
/// an app switch, hiding the app (⌘H), and when the item moves (Command-drag). Opening and closing raise `onOpen` and
/// `onClose`, and a trend opening, switching and closing in the panel `onTrend` (with its metric, or nil; the Network
/// section counts as the network's trend while it shows), which drive the sampling clock. Closing the panel with a trend open raises `onTrend(nil)` first, so the two always pair up. The
/// panel is built on open and released on close.
final class StatusItemController: NSObject {
    var onOpen: () -> Void = {}
    var onClose: () -> Void = {}
    var onTrend: (MonitorMetric?) -> Void = { _ in }
    /// The panel asked for the window (a footer link or a row of the disk's drawer): the panel has closed, and the window
    /// should open on that section.
    var onOpenWindow: (WindowSection) -> Void = { _ in }
    /// The footer's Quick Capture: the panel has closed, so it's never in the way or in the picture.
    var onCapture: () -> Void = {}
    /// Quick Capture, for the footer's tip.
    var capture: QuickCapture?
    /// A Network chart opened (its direction) or closed (nil): the apps using the network are read while one is open.
    var onApps: (Bool) -> Void = { _ in }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let model: MonitorModel
    /// The app's disk analyzer, for the disk's drawer.
    private let disk: DiskAnalyzerModel
    /// The speed test, for the Network section.
    private let network: NetworkModel
    /// Keep awake, for the Awake section and its activity chip.
    private let awake: AwakeModel
    /// Clean summary, for the disk's drawer (shares the app's single `CleanPlanService`).
    private let clean: CleanSummaryModel
    private var activity = MenuBarActivity()
    private var activityAnimation: MenuBarActivityAnimation?
    private var activityParts: [MenuBarActivityContent.Part] = []
    private var ringInset: CGFloat = 0
    private var observedItemFrame: NSRect?
    private let preferences: MenuBarSettingsModel
    private var requestedPosition = MenuBarActivitySettings.Position.right
    private var requestedStyle = MenuBarActivitySettings.Show.iconAndValue
    private var renderedPosition = MenuBarActivitySettings.Position.right
    private var chips: [MenuBarActivity.Chip] = []
    /// The main window reports its key Disk section, including section switches and close.
    var diskVisible = false {
        didSet { updateActivityVisibility() }
    }
    /// The section the panel shows, and opens on next time, for the app's life.
    private var section = PopoverSection.monitor
    /// Whether the open panel shows the Network's apps.
    private var appsOpen = false
    private var panel: MenuBarPanel?
    /// The app that was active as the panel opened.
    private var appBehind: NSRunningApplication?
    /// An alert on the panel made Whole the active app since.
    private var returnsFocus = false
    /// Whether the item draws the selection of a panel without a session (`open()`, or one taken over, macOS 27).
    private var selectsWithoutSession = false
    private var selectionAnimation: MenuBarActivityAnimation?
    private var selectionAmount: CGFloat = 0
    private let restingWidth = MenuBarIcon.size.width + 2 * MenuBarMetrics.highlightInset
    private var labelOpacity: CGFloat = 1
    private var ringOpacity: CGFloat = 1
    /// Detaches the closing panel's readings from the live model before its detail session ends.
    private var freezeReadings: (() -> Void)?
    /// A drawer the next panel opens with (Debug: `-WholeDebugPanelDrawer`).
    private var initialDrawer: PanelDrawer?
    /// Whether the next panel opens the Network's apps (Debug: `-WholeDebugNetworkApps`).
    private var initialApps = false
    /// Event monitors and notification observers that close the panel; added on open, removed on close.
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    /// The open panel's trend, if any.
    private var trend: MonitorMetric?

    init(
        model: MonitorModel, disk: DiskAnalyzerModel, network: NetworkModel, awake: AwakeModel,
        clean: CleanSummaryModel, preferences: MenuBarSettingsModel = .shared
    ) {
        self.model = model
        self.disk = disk
        self.network = network
        self.awake = awake
        self.clean = clean
        self.preferences = preferences
        super.init()
        // A hidden run never touches where the user put the item.
        if !Self.hidden { item.autosaveName = "dev.whole.cpu" }
        preferences.onChange = { [weak self] in self?.renderActivities() }
        item.button?.image = MenuBarIcon.image
        item.button?.imagePosition = .imageOnly
        // A live value can gain digits while the system is still laying out the status bar.
        item.button?.clipsToBounds = true
        item.button?.imageScaling = .scaleNone
        applyActivityParts([])
        disk.onActivityChange = { [weak self] in self?.diskChanged() }
        network.onActivityChange = { [weak self] in self?.speedChanged() }
        awake.onActivityChange = { [weak self] in self?.awakeChanged() }
        diskChanged()
        speedChanged()
        awakeChanged()
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "WholeDebugStatusSequence") {
                Task { await playSamples() }
            }
        #endif
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.sendAction(on: [.leftMouseDown])  // React on press, like system menus.
        if #available(macOS 27.0, *), !Self.hidden { item.expandedInterfaceDelegate = self }
    }

    #if DEBUG
        private var motionSample: (String, MenuBarActivitySettings)?
        private func playSamples() async {
            for position in [MenuBarActivitySettings.Position.left, .right] {
                for (name, style) in [
                    ("awake", MenuBarActivitySettings.Show.iconAndValue), ("idle", .iconAndValue),
                    ("starting", MenuBarActivitySettings.Show.iconAndValue),
                    ("download", .iconAndValue), ("speed", .iconAndValue), ("all", .iconAndValue),
                    ("all", .iconOnly), ("all", .valueOnly), ("awake", .iconAndValue), ("idle", .iconAndValue),
                    ("mixed", .iconAndValue), ("pair", .iconAndValue), ("done", .iconAndValue),
                    ("done", .iconOnly), ("done", .valueOnly), ("idle", .iconAndValue),
                ] {
                    try? await Task.sleep(for: .milliseconds(950))
                    motionSample = (name, .init(position: position, show: style))
                    renderActivities()
                }
            }
            motionSample = nil
            renderActivities()
        }
    #endif

    // MARK: Activities

    private var activityTime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func diskChanged() {
        activity.updateDisk(
            phase: disk.phase, fraction: disk.scanProgress?.share, background: disk.automaticScan, now: activityTime)
        renderActivities()
    }

    private func speedChanged() {
        activity.updateSpeed(network.speedTest, now: activityTime)
        renderActivities()
    }

    private func awakeChanged() {
        activity.updateAwake(awake.snapshot, at: .now, now: activityTime)
        renderActivities()
    }

    /// The app's existing clock, with no status-item writes at idle or for unchanged minute/rate text.
    func tick() {
        guard awake.isOn || network.speedTest.isRunning else { return }
        activity.tick(now: activityTime)
        if awake.isOn { awakeChanged() } else { renderActivities() }
    }

    private func updateActivityVisibility() {
        activity.setVisibility(popoverOpen: panel != nil, diskVisible: diskVisible)
        renderActivities()
    }

    private func renderActivities() {
        var next = activity.chips
        #if DEBUG
            if let state = UserDefaults.standard.string(forKey: "WholeDebugMenuBarActivity") {
                next = MenuBarActivityDebug.chips(state)
            }
        #endif
        var settings = preferences.settings
        #if DEBUG
            if let motionSample {
                next = MenuBarActivityDebug.chips(motionSample.0)
                settings = motionSample.1
            }
        #endif
        next = MenuBarActivity.style(next, settings: settings)
        let side = settings.position == .hidden ? renderedPosition : settings.position
        guard next != chips || side != requestedPosition, let button = item.button else { return }
        let positionChanged = side != requestedPosition
        requestedPosition = side
        let styleChanged = requestedStyle != settings.show
        requestedStyle = settings.show
        let membershipChanged = next.map(\.kind) != chips.map(\.kind)
        let visualsChanged = !MenuBarActivity.looksSame(next, chips)
        chips = next
        button.setAccessibilityLabel((["Whole"] + next.map(\.accessibilityText)).joined(separator: ", "))
        guard visualsChanged || (positionChanged && !next.isEmpty) else { return }
        // A running resize owns the item until the system has seated it. Coalesce samples
        // and preference changes rather than starting a second resize mid-flight.
        guard activityAnimation == nil else { return }
        presentActivities(replace: membershipChanged || positionChanged || styleChanged)
    }

    private func presentActivities(replace: Bool) {
        let side = requestedPosition
        let previous = activityParts
        let targets = MenuBarActivityContent.statusParts(chips)
        let oldWidth = MenuBarActivityContent.ringOffset(previous, position: .left)
        let newWidth = MenuBarActivityContent.ringOffset(targets, position: .left)
        let growth = max(0, newWidth - oldWidth)
        // The session's highlight fades out at the old width first; then the item's own follows the new one.
        if newWidth != oldWidth, takeOverSelection() { return holdForSelection(replace: replace) }
        // On the right, removing a trailing Done leaves the ring and live readings in place.
        if side == .right, renderedPosition == side, newWidth < oldWidth,
            previous.last?.chip.completed.isEmpty == false,
            MenuBarActivity.looksSame(previous.dropLast().map(\.chip), chips)
        {
            applyActivityParts(targets)
            return
        }
        // Keep the trailing Done in view as another reading folds into it. Shrinking needs no extra space.
        // Judge by the visible row: an unchanged Done's members can be stale (`renderActivities()`).
        if side == renderedPosition, newWidth <= oldWidth, targets.count < previous.count,
            previous.last?.chip.completed.isEmpty == false, targets.last?.chip.completed.isEmpty == false
        {
            applyActivityParts(targets)
            return
        }
        let reduced = ReduceMotion.isOn || WholeMotion.isReduced
        guard replace || growth > MenuBarMetrics.ringGap || oldWidth - newWidth > MenuBarMetrics.font.pointSize else {
            renderedPosition = side
            applyActivityParts(targets)
            return
        }

        // macOS initially places a wider image at the OLD leading edge. Keep its trailing
        // content out of the neighboring item's space until the system has made room.
        let fade = reduced ? 0.0 : (panel == nil ? WholeMotion.activityFade : WholeMotion.activityPill)
        // Labels already faded out (`holdForSelection` after an interrupted exit) don't fade out again.
        let exit = previous.isEmpty || labelOpacity == 0 ? 0 : fade
        let retreats = renderedPosition == .left && oldWidth > newWidth
        let movingSides = renderedPosition != side && oldWidth == newWidth && newWidth > 0
        let travel =
            growth > 0 || retreats
            ? WholeMotion.activityTravel : movingSides && !reduced ? WholeMotion.activitySlide : 0
        let duration = exit + travel + (targets.isEmpty ? 0 : fade)
        guard duration > 0 else {
            renderedPosition = side
            applyActivityParts(targets)
            return
        }
        let animation = MenuBarActivityAnimation(duration: duration) { [weak self] progress in
            guard let self else { return }
            let time = Double(progress) * duration
            // A session that began during the exit: its highlight fades at the old width too, before the first wider
            // or narrower frame. The labels stay faded out, and the latest request resumes after the hold.
            if time >= exit, self.item.length != self.restingWidth + newWidth, self.takeOverSelection() {
                self.activityAnimation?.stop()
                if exit > 0 { self.applyActivityParts(previous, alpha: 0, ringAlpha: retreats ? 0 : 1) }
                return self.holdForSelection(replace: true)
            }
            if progress >= 1 {
                self.activityAnimation = nil
                self.renderedPosition = side
                self.applyActivityParts(targets)
                if self.requestedPosition != side || !MenuBarActivity.looksSame(self.chips, targets.map(\.chip)) {
                    self.presentActivities(
                        replace: self.requestedPosition != side
                            || self.chips.map(\.kind) != targets.map { $0.chip.kind })
                }
                return
            }
            if time < exit {
                let alpha = 1 - time / exit
                self.applyActivityParts(previous, alpha: alpha, ringAlpha: retreats ? alpha : 1)
                return
            }
            self.renderedPosition = movingSides ? .left : side
            let elapsed = time - exit
            let fraction = travel > 0 ? min(1, elapsed / WholeMotion.activitySlide) : 1
            let eased = fraction * fraction * (3 - 2 * fraction)
            let inset: CGFloat
            if movingSides {
                inset = newWidth * (side == .left ? 1 - eased : eased)
            } else {
                inset = side == .left ? growth * (1 - eased) : 0
            }
            let alpha = elapsed < travel ? 0 : fade > 0 ? min(1, (elapsed - travel) / fade) : 1
            let ringAlpha =
                reduced && travel > 0 ? 0 : retreats ? min(1, max(0, (elapsed - fade) / WholeMotion.activitySlide)) : 1
            self.applyActivityParts(targets, alpha: alpha, inset: inset.rounded(), ringAlpha: ringAlpha)
        }
        activityAnimation = animation
        animation.start()
    }

    /// Keeps the item's width while the highlight of a session just ended (`takeOverSelection()`) fades out, then
    /// presents the latest request; samples meanwhile only update it (`renderActivities()`).
    private func holdForSelection(replace: Bool) {
        let hold = MenuBarActivityAnimation(duration: WholeMotion.activityPill) { [weak self] progress in
            guard progress >= 1, let self else { return }
            self.activityAnimation = nil
            self.presentActivities(
                replace: replace || self.requestedPosition != self.renderedPosition
                    || self.chips.map(\.kind) != self.activityParts.map(\.chip.kind))
        }
        activityAnimation = hold
        hold.start()
    }

    private func applyActivityParts(
        _ parts: [MenuBarActivityContent.Part], alpha: CGFloat = 1, inset: CGFloat = 0, ringAlpha: CGFloat = 1
    ) {
        guard let button = item.button else { return }
        let width = restingWidth + MenuBarActivityContent.ringOffset(parts, position: .left)
        // Any other width change (a session that began mid-animation) still never widens the session's highlight.
        if item.length != width { takeOverSelection() }
        activityParts = parts
        ringInset = inset
        labelOpacity = alpha
        ringOpacity = ringAlpha
        // An in-flight resize can retain the old parts after the popover acknowledges Done.
        let showDone = chips.contains { !$0.completed.isEmpty }
        let image = MenuBarActivityContent.image(
            parts.map { part in
                var frame = part
                frame.opacity = part.chip.completed.isEmpty || showDone ? alpha : 0
                return frame
            }, position: renderedPosition, ringInset: inset, ringAlpha: ringAlpha, selection: selectionAmount)
        assert(image.isTemplate, "The status button must tint the entire item")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            if item.length != width { item.length = width }
            button.image = image
            button.layoutSubtreeIfNeeded()
        }
        if let panel, let window = button.window {
            panel.setFrameOrigin(origin(for: panel.frame.size, below: window, keeping: panel.frame.minX))
        }
    }

    // MARK: Panel

    /// Opens the panel, as a click on the item does: the onboarding's last Continue.
    func open() {
        guard panel == nil else { return }
        // macOS highlights the item only for its sessions, and this panel has none.
        selectsWithoutSession = systemHighlights && !hasSession
        openPanel()
        if panel == nil { selectsWithoutSession = false }
    }

    @objc private func togglePanel() {
        if panel != nil { closePanel() } else { openPanel() }
    }

    private func openPanel() {
        guard panel == nil, let button = item.button, let itemWindow = button.window else { return }
        // ⌘H in the panel (the main menu has Hide) hides the whole app, and a hidden app's windows don't show: with no
        // window open there'd be no Dock icon to bring it back, and the panel could never open again.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        section = preferences.popover.restored(section)
        // Before the panel measures itself, so it opens with its question in place.
        UsageModel.shared.popoverOpened()
        let view = PopoverView(
            model: model, network: network, awake: awake, clean: clean, disk: disk, section: section,
            preferences: preferences,
            initialDrawer: initialDrawer, initialApps: initialApps,
            onResize: { [weak self] size in self?.resizePanel(to: size) },
            onTrend: { [weak self] metric in self?.trendChanged(to: metric) },
            onOpenWindow: { [weak self] section in
                if !Self.hidden { self?.closePanel() }  // Hidden, the two are tried side by side.
                self?.onOpenWindow(section)
            },
            capture: capture,
            onCapture: { [weak self] in
                self?.closePanel()
                self?.onCapture()
            },
            onApps: { [weak self] open in self?.appsChanged(open) },
            onSection: { [weak self] section in self?.section = section })
        let hosting = FirstClickHostingView(rootView: view.focusEffectDisabled().observeWholeAppearance())
        freezeReadings = { [weak hosting, weak model] in
            guard let hosting, let model else { return }
            var frozenView = view
            frozenView.frozenState = model.state
            hosting.rootView = frozenView.focusEffectDisabled().observeWholeAppearance()
        }
        let panel = MenuBarPanel(content: hosting)
        // Lock the panel's frame to explicit `resizePanel(to:)` updates so SwiftUI's hosting view can never widen the
        // panel past `PanelGrid.width` when a drawer opens or a shortcut button updates. Must stay after
        // `MenuBarPanel(content:)` reads the initial `content.fittingSize`.
        hosting.sizingOptions = []
        panel.onCancel = { [weak self] in self?.closePanel() }
        panel.setFrameOrigin(origin(for: panel.frame.size, below: itemWindow))
        self.panel = panel
        updateActivityVisibility()
        if Self.hidden {
            // Behind the desktop picture: drawn and captured as usual, never seen, and nothing closes it.
            panel.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            panel.orderFrontRegardless()
            #if DEBUG
                DebugPointer.shared.run(in: panel)
            #endif
            return onOpen()
        }
        refreshSelection()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        // Fades in, ease out; at once under Reduce Motion.
        ReduceMotion.run(WholeMotion.panelFadeIn, timing: .easeOut) { panel.animator().alphaValue = 1 }

        // Opened again as it faded, Whole can still be the active one: then it's the app before.
        let front = NSWorkspace.shared.frontmostApplication
        if front != .current { (appBehind, returnsFocus) = (front, false) }
        observedItemFrame = itemWindow.frame
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] _ in
                // A click on the item (up to the screen's top edge) is its action's job, not a click elsewhere, unless
                // a session holds the item: then nothing else hears it.
                guard let self,
                    self.hasSession || !self.isOverItem(NSEvent.mouseLocation, itemWindow: itemWindow)
                else { return }
                self.closePanel()
            },
            // A click in Whole's own window: it stays in the app, so the global monitor never sees it and no app
            // activates. The click still goes on to its target; the panel and the item handle their own.
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                guard let self, let panel = self.panel, let window = event.window, window !== itemWindow,
                    window !== panel, window.parent !== panel, window.sheetParent !== panel
                else { return event }
                // After the click is handled: closing removes this monitor, which is still running.
                DispatchQueue.main.async { [weak self] in
                    if self?.panel === panel { self?.closePanel() }
                }
                return event
            },
        ].compactMap { $0 }
        observers = [
            // Command-drag moves the item's window; the panel would stay behind.
            NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification, object: itemWindow, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel else { return }
                    // AppKit posts the same move notification when a status item's width changes.
                    // Command-drag is the only one that should dismiss an open panel.
                    let frame = itemWindow.frame
                    let previous = self.observedItemFrame
                    self.observedItemFrame = frame
                    guard previous != frame else { return }
                    if previous?.size == frame.size, self.activityAnimation?.isAnimating != true,
                        NSEvent.modifierFlags.contains(.command), NSEvent.pressedMouseButtons & 1 != 0
                    {
                        self.closePanel()
                    } else {
                        panel.setFrameOrigin(
                            self.origin(for: panel.frame.size, below: itemWindow, keeping: panel.frame.minX))
                    }
                }
            },
            // ⌘H (the main menu's Hide) hides the panel with the app: closed, so the sampling it asked for stops and
            // the next click on the item opens it.
            NotificationCenter.default.addObserver(
                forName: NSApplication.willHideNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.closePanel() } },
            // Command-Tab or a click that activates another app. Not Whole itself, which macOS activates to show an alert
            // on the panel (Quick Clean's, about open apps): closing would answer it with Cancel.
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let isWhole = app == .current
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if isWhole, self.panel?.attachedSheet != nil { return self.returnsFocus = true }
                    self.closePanel()
                }
            },
        ]
        onOpen()
        // The Network section is the network's trend while it shows (`PopoverView` reports only switches). Its charts
        // open on the trend: the apps are read once Apps is chosen (`onApps`).
        if section == .network {
            trendChanged(to: .network)
            // A chart opened as the panel was built (Debug) reported it before there was a panel to read for.
            if initialApps { appsChanged(true) }
        }
    }

    /// Whether the icon is in the menu bar: not while the onboarding is open (`AppDelegate`).
    var isShown: Bool {
        get { item.isVisible }
        set {
            if !newValue { closePanel() }
            item.isVisible = newValue
        }
    }

    func closePanel() {
        guard let panel else { return }
        self.panel = nil
        if #available(macOS 27.0, *) { item.expandedInterfaceSession?.cancel() }
        selectsWithoutSession = false
        // Its answer is Cancel: whoever asked is still waiting.
        if let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .cancel) }
        refreshSelection()
        updateActivityVisibility()
        freezeReadings?()
        freezeReadings = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        // Fades out, then goes and is released. Everything else ends now: the item, the monitors, the sampling it asked
        // for, and clicks on the fading panel, which go through to what's under it. A click on the item meanwhile
        // opens a new panel. The closing view keeps its last readings until the whole panel has faded.
        panel.ignoresMouseEvents = true
        ReduceMotion.run(WholeMotion.panelFadeOut, timing: .easeOut) {
            panel.animator().alphaValue = 0
        } completion: {
            panel.orderOut(nil)
            panel.contentView = nil
            self.returnFocus()
        }
        appsChanged(false)
        trendChanged(to: nil)
        onClose()
    }

    /// The app the panel opened over is active again once the panel has gone, if an alert on it made Whole the active
    /// one. Not when another window of Whole's has the keyboard by then, or the user moved on to another app.
    private func returnFocus() {
        guard panel == nil else { return }
        let (app, returns) = (appBehind, returnsFocus)
        (appBehind, returnsFocus) = (nil, false)
        guard returns, let app, !app.isTerminated, NSApp.keyWindow == nil,
            NSWorkspace.shared.frontmostApplication == .current
        else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    /// Raises `onApps` when the Network's apps show or hide, and starts the apps' reads only while the panel is open.
    private func appsChanged(_ open: Bool) {
        guard open != appsOpen, !open || panel != nil else { return }
        appsOpen = open
        onApps(open)
    }

    /// Whether a session holds the item selected.
    private var hasSession: Bool {
        if #available(macOS 27.0, *) { return item.expandedInterfaceSession != nil }
        return false
    }

    /// Whether macOS draws the item's selected highlight (macOS 27, for its sessions).
    private var systemHighlights: Bool {
        if #available(macOS 27.0, *) { return item.expandedInterfaceDelegate != nil }
        return false
    }

    /// Ends the open panel's session before the item's width changes, keeping the panel, and draws its selection in the
    /// image instead, for the rest of the panel's life. macOS widens a session's highlight at the item's old place, over
    /// its neighbors, before it moves the item; the image's selection follows the item's width. Returns whether it ended
    /// a session.
    @discardableResult private func takeOverSelection() -> Bool {
        guard #available(macOS 27.0, *), panel != nil, !selectsWithoutSession,
            let session = item.expandedInterfaceSession
        else { return false }
        selectsWithoutSession = true  // First: the session's end then leaves the panel open.
        session.cancel()
        refreshSelection()
        return true
    }

    /// Keep the selection tied to the ring while the system status item resizes. Where macOS draws the highlight, the
    /// item draws none for its sessions (two would stack at different widths), only for a panel without one.
    private func refreshSelection() {
        selectionAnimation?.stop()
        let start = selectionAmount
        let end: CGFloat = panel == nil || (systemHighlights && !selectsWithoutSession) ? 0 : 1
        guard start != end else { return }
        let draw: @MainActor (CGFloat) -> Void = { [weak self] progress in
            guard let self else { return }
            self.selectionAmount = start + (end - start) * progress
            self.applyActivityParts(
                self.activityParts, alpha: self.labelOpacity, inset: self.ringInset, ringAlpha: self.ringOpacity)
        }
        guard !WholeMotion.isReduced, !ReduceMotion.isOn else { return draw(1) }
        selectionAnimation = MenuBarActivityAnimation(duration: WholeMotion.activityFade, onFrame: draw)
        selectionAnimation?.start()
    }

    /// Removes the item's own selection at once, fading or not: a session's highlight is macOS's alone.
    private func clearSelectionNow() {
        selectionAnimation?.stop()
        selectionAnimation = nil
        guard selectionAmount != 0 else { return }
        selectionAmount = 0
        applyActivityParts(activityParts, alpha: labelOpacity, inset: ringInset, ringAlpha: ringOpacity)
    }

    /// Raises `onTrend` when the trend changes, and opens one only while the panel is open.
    private func trendChanged(to metric: MonitorMetric?) {
        guard metric != trend, metric == nil || panel != nil else { return }
        trend = metric
        onTrend(metric)
    }

    /// Dropped down like the system's menu bar extras, just below the menu bar and kept on screen, with its content's
    /// edge (the section inset) on the ring's, as Wi-Fi's menu lines its content up with its icon (`PanelPlacement`). An
    /// open panel passes its left edge to keep it: it never slides sideways while open.
    private func origin(for size: NSSize, below itemWindow: NSWindow, keeping current: CGFloat? = nil) -> NSPoint {
        var ring = itemWindow.frame
        if let button = item.button, let cell = button.cell {
            let image = button.convert(cell.imageRect(forBounds: button.bounds), to: nil)
            ring.origin.x +=
                image.minX + MenuBarMetrics.highlightInset
                + MenuBarActivityContent.ringOffset(activityParts, position: renderedPosition) - ringInset
                + (MenuBarIcon.size.width - MenuBarIcon.outer.width) / 2
            ring.size.width = MenuBarIcon.outer.width
        }
        let screen = itemWindow.screen ?? NSScreen.main
        return PanelPlacement.origin(
            for: size, item: ring, screen: screen?.frame ?? ring, visible: screen?.visibleFrame ?? ring,
            overhang: WholeMetrics.inset, keeping: current)
    }

    /// Follows the content's size (a trend opening or closing): the top edge stays under the menu bar and the bottom edge
    /// moves. This frame animation is the only one: the content fills the panel and lays itself out at each step
    /// (`StatusPanelView`). Under Reduce Motion the frame just switches.
    private func resizePanel(to size: CGSize) {
        guard let panel, let itemWindow = item.button?.window else { return }
        let size = NSSize(width: ceil(size.width), height: ceil(size.height))
        guard size != panel.frame.size else { return }
        let frame = NSRect(origin: origin(for: size, below: itemWindow, keeping: panel.frame.minX), size: size)
        ReduceMotion.run(WholeMotion.drawer, timing: .easeInEaseOut) { panel.animator().setFrame(frame, display: true) }
    }

    #if DEBUG
        /// `-WholeDebugHidden YES` (with `-WholeDebugPanel`): the panel opens behind the desktop picture, without taking
        /// the keyboard or closing on a click elsewhere, so it can be captured while the Mac is in use. It runs next to
        /// another copy, without the lock, the socket, the stores, cleaning or the shortcut.
        static let hidden = UserDefaults.standard.bool(forKey: "WholeDebugHidden")

        /// For screenshots: `-WholeDebugPanel light|dark` opens the panel at launch in that appearance,
        /// `-WholeDebugPanelSection monitor|network|awake` on that section, `-WholeDebugPanelDrawer cpu|ram|gpu|disk` with a
        /// drawer open (with `-WholeDebugDiskScan` for the disk's), `-WholeDebugNetworkApps YES` with the Network's
        /// apps shown,
        /// and `-WholeDebugPanelFrameFile <path>` writes its frame there (top-left origin, in points) for
        /// `screencapture -R`. Debug builds only.
        func openForDebugging() {
            let defaults = UserDefaults.standard
            guard let mode = defaults.string(forKey: "WholeDebugPanel") else { return }
            NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.initialDrawer = defaults.string(forKey: "WholeDebugPanelDrawer").flatMap(PanelDrawer.init(name:))
                if let section = defaults.string(forKey: "WholeDebugPanelSection").flatMap(PopoverSection.init) {
                    self.section = section
                }
                self.initialApps = defaults.bool(forKey: "WholeDebugNetworkApps")
                self.openPanel()
                self.initialDrawer = nil
                self.initialApps = false
                guard let path = defaults.string(forKey: "WholeDebugPanelFrameFile") else { return }
                Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let panel = self?.panel, let screen = panel.screen ?? NSScreen.main else { return }
                        let frame = panel.frame
                        let top = screen.frame.maxY - frame.maxY
                        let text = "\(Int(frame.minX)),\(Int(top)),\(Int(frame.width)),\(Int(frame.height))\n"
                        try? text.write(toFile: path, atomically: true, encoding: .utf8)
                    }
                }
            }
        }
    #else
        static let hidden = false
    #endif

    private func isOverItem(_ point: NSPoint, itemWindow: NSWindow) -> Bool {
        let item = itemWindow.frame
        return point.x >= item.minX && point.x <= item.maxX && point.y >= item.minY
    }
}

@available(macOS 27.0, *)
extension StatusItemController: NSStatusItemExpandedInterfaceDelegate {
    func statusItem(
        _ statusItem: NSStatusItem, didBegin expandedInterfaceSession: NSStatusItemExpandedInterfaceSession
    ) {
        // The item's own selection (`open()`'s panel, open or fading out) never overlaps the system's.
        clearSelectionNow()
        // Already open without a session (`open()`): this click closes it, which cancels the session.
        if panel != nil { return closePanel() }
        openPanel()
        // Nothing opened: don't leave the item highlighted.
        if panel == nil { expandedInterfaceSession.cancel() }
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        // A session the item took over (`takeOverSelection()`) ends with its panel still open.
        guard !selectsWithoutSession else { return }
        closePanel()
    }
}

/// Takes the first click even when the panel isn't key, so a gauge responds to the click that lands on it instead of
/// that click only making the panel key, as menu bar panels do.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
