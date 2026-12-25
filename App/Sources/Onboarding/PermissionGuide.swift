import AppKit
import CoreImage
import SwiftUI
import WholeKit

// Portions of this file are used under the MIT License. The notice is also shipped in the app at
// Contents/Resources/Licenses/PermissionGuide-LICENSE.txt:
//
// MIT License
//
// Copyright (c) 2026 Kit Langton
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//
// Here: the window tracking, the drag tile and the flight, for Full Disk Access. The pure parts are in WholeKit
// (`SettingsWindows`, `GuidePlacement`, `GuideFlight`).

/// Who Whole is in System Settings' list: the running bundle, its icon, and its name as Finder shows it, which is what
/// Settings lists (the bundle's file name, "Whole", in Debug too).
enum AppIdentity {
    static var bundleURL: URL { Bundle.main.bundleURL.standardizedFileURL }

    static var name: String {
        let name = FileManager.default.displayName(atPath: bundleURL.path)
        let bare = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        return bare.isEmpty ? "Whole" : bare
    }

    static var icon: NSImage { NSWorkspace.shared.icon(forFile: bundleURL.path) }
}

/// Opens System Settings on Privacy & Security › Full Disk Access, with a card over its window (`GuideCard`) that holds
/// Whole's tile to drag into the list. The card follows Settings' window, hides while Settings isn't the frontmost app
/// or a sheet or a system prompt (Touch ID, the password) covers it, keeps the place the user moved it to over Settings,
/// waits while Settings is on another space or minimized, and gives up when Settings closes. When it opens from a
/// click in Whole's window, a copy of the tile flies from the click to its place in the card, so the eye follows it to
/// Settings (not under Reduce Motion).
///
/// It reads the window server's list (`CGWindowListCopyWindowInfo`, no permission needed for owners, layers and
/// bounds) while it's open: every 0.12 s while Settings is in front, every frame while Settings' window moves, and once
/// a second while it's behind another app. Closing it stops everything. Its panels are `NSPanel`s, so they never count
/// as a real window for the Dock icon (`DockIconPolicy`).
final class PermissionGuide: NSObject, NSWindowDelegate {
    /// The Settings pane the guide opens, and what it says to do there.
    enum Pane {
        /// Privacy & Security › Full Disk Access: drag Whole into the list. `Privacy_AllFiles` is the pane's reveal
        /// key for `kTCCServiceSystemPolicyAllFiles` in Settings' own list (SecurityPrivacyExtension's
        /// TCCServiceList.plist, macOS 27.2).
        case fullDiskAccess
        /// Privacy & Security › Screen & System Audio Recording: drag Whole into the list. Asking doesn't reliably list
        /// it there, and a drop adds it, turned on.
        case screenRecording
        /// General › Login Items & Extensions, its list Open at Login.
        case openAtLogin
        /// The same page, further down: Background App Activity, where the lid helper is Whole's switch. Being in Open
        /// at Login doesn't allow it.
        case lidHelper

        var url: URL {
            switch self {
            case .fullDiskAccess:
                URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
            case .screenRecording:
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            case .openAtLogin:
                URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
            case .lidHelper:
                // An extension point it doesn't know scrolls the page to its extensions, right after Background App
                // Activity's last rows, where Whole is (macOS 27.2). Without that the page just opens at its top.
                URL(
                    string:
                        "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?extensionPointIdentifier=dev.whole.app"
                )!
            }
        }

        var instruction: String {
            switch self {
            case .fullDiskAccess: "Drag \(AppIdentity.name) into the Full Disk Access list above"
            case .screenRecording: "Drag \(AppIdentity.name) into the Screen Recording list above"
            case .openAtLogin: "Add or remove \(AppIdentity.name) in Open at Login above"
            case .lidHelper: "Turn on \(AppIdentity.name) in the list above"
            }
        }

        var detail: String? {
            guard self == .lidHelper else { return nil }
            return
                "Then confirm with Touch ID or your password. If you don’t see \(AppIdentity.name), scroll up a little."
        }

        /// Opening the lid helper's page again would scroll it past Whole.
        var opensOnce: Bool { self == .lidHelper }

        /// What the tile shows. Login Items has Whole already: registering lists it there.
        var hint: AppTile.Hint {
            switch self {
            case .fullDiskAccess, .screenRecording: .drag
            case .openAtLogin: .none
            case .lidHelper: .turnOn
            }
        }

        /// macOS applies the grant only to a new process, so Settings asks to quit Whole.
        var needsReopen: Bool { self == .fullDiskAccess || self == .screenRecording }
    }

    /// The one guide open for a pane other than Full Disk Access (`FullDiskAccessController` keeps that one).
    private static var current: PermissionGuide?

    /// Opens Settings on `pane` with the guide over it, closing one already open.
    static func show(
        _ pane: Pane, flyingFrom click: NSPoint? = AppActivation.click(in: NSApp.keyWindow),
        onClose: @escaping () -> Void = {}
    ) {
        current?.close()
        let guide = PermissionGuide(pane: pane)
        guide.onClose = { [weak guide] in
            if current === guide { current = nil }
            onClose()
        }
        current = guide
        guide.open(flyingFrom: click)
    }

    /// Closes the guide `show(_:)` opened, if it's still open.
    static func closeCurrent() {
        current?.close()
    }

    /// The user went to Settings for a permission that needs Whole to reopen, since this launch (`PermissionReopen`).
    private(set) static var askedForReopening = false

    let pane: Pane

    init(pane: Pane = .fullDiskAccess) {
        self.pane = pane
    }

    /// Called once, when the guide closes: by its close button, after Settings closed, or by `close()`.
    var onClose: () -> Void = {}

    private var panel: GuidePanel?
    private weak var tile: DragTileView?
    private var flight: TileFlight?
    /// Around Whole's switch, on the lid helper's page.
    private var ring: SettingsSwitchRing?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private let opened = Date()
    /// Settings wasn't running when the guide opened: it drops the pane in the URL while it restores the last one, so
    /// the URL goes again once its window is up.
    private var coldLaunch = false
    private var sawSettings = false
    private var lastSettingsFrame: CGRect?
    private var userMoved = false
    private var placing = false
    private var isClosed = false

    /// How often it reads the window list while Settings is in front, and while it's behind another app.
    private static let frontInterval: TimeInterval = 0.12
    private static let behindInterval: TimeInterval = 1
    /// While Settings' window moves, every frame, so the card keeps up.
    private static let movingInterval: TimeInterval = 1 / 60
    /// A Settings window that hasn't shown by then never will: the guide gives up.
    private static let patience: TimeInterval = 20

    /// Opens Settings and starts following it. `click` is where the user clicked Allow, in screen coordinates, when
    /// that was in Whole's window: the tile flies from there.
    func open(flyingFrom click: NSPoint?) {
        coldLaunch =
            NSRunningApplication.runningApplications(withBundleIdentifier: SettingsWindows.bundleIdentifier)
            .isEmpty
        if pane.needsReopen { Self.askedForReopening = true }
        NSWorkspace.shared.open(pane.url)

        let panel = GuidePanel()
        panel.delegate = self
        let hint = pane.hint
        let card = GuideCard(instruction: pane.instruction, detail: pane.detail) { [weak self] in
            self?.close()
        } tile: {
            DragTile(hint: hint) { [weak self] view in self?.tile = view }
        }
        panel.setContent(card)
        self.panel = panel
        if pane == .lidHelper { ring = SettingsSwitchRing(name: AppIdentity.name) }

        if let click, !ReduceMotion.isOn {
            panel.alphaValue = 0
            let width = GuideCard<EmptyView>.width - 2 * WholeMetrics.edgeInset
            flight = TileFlight(from: click, size: CGSize(width: width, height: AppTile.height), hint: hint)
            flight?.onFrame = { [weak self] guideOpacity in self?.flightMoved(guideOpacity: guideOpacity) }
            flight?.target = { [weak self] in self?.tileCenter() }
            flight?.start()
        }

        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            // Settings coming forward or going behind: follow at once rather than on the next read.
            workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.track() }
            },
            workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let quit = app?.bundleIdentifier == SettingsWindows.bundleIdentifier
                MainActor.assumeIsolated { if quit { self?.close() } }
            },
        ]
        track()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        timer?.invalidate()
        timer = nil
        flight?.end()
        flight = nil
        ring?.close()
        ring = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        onClose()
    }

    // MARK: Tracking

    private func track() {
        guard !isClosed, let panel else { return }
        timer?.invalidate()
        let settingsPID = NSRunningApplication.runningApplications(
            withBundleIdentifier: SettingsWindows.bundleIdentifier
        ).first?.processIdentifier
        let analysis = SettingsWindows.analyze(
            Self.windows(.optionOnScreenOnly), settingsPID: settingsPID, selfPID: getpid(),
            modalLayer: Int(CGWindowLevelForKey(.modalPanelWindow)))
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SettingsWindows.bundleIdentifier

        guard let frame = analysis.settingsFrame else {
            hide()
            if !sawSettings {
                // Still opening.
                if Date().timeIntervalSince(opened) > Self.patience { return close() }
            } else if !SettingsWindows.hasMainWindow(Self.windows(.optionAll), settingsPID: settingsPID) {
                // Closed: give up rather than point at nothing.
                return close()
            }
            // On another space or minimized: wait for it, out of sight.
            return schedule(after: frontmost ? Self.frontInterval : Self.behindInterval)
        }
        if !sawSettings {
            sawSettings = true
            if coldLaunch, !pane.opensOnce { reopenPane() }
        }
        let moving = lastSettingsFrame != nil && lastSettingsFrame != frame
        if userMoved, let last = lastSettingsFrame, last.origin != frame.origin {
            // Where the user put it, relative to Settings. The window server's y grows downward.
            placing = true
            panel.setFrameOrigin(
                NSPoint(x: panel.frame.minX + frame.minX - last.minX, y: panel.frame.minY - frame.minY + last.minY))
            placing = false
        }
        lastSettingsFrame = frame

        guard frontmost, !analysis.isCovered else {
            // Another app in front, or a sheet or a system prompt over Settings: out of sight, so the card never sits
            // over a confirmation button, and back once it clears.
            // A flight ends only for a cover over Settings in front; while Whole is still in front (Settings opening
            // behind another app), the flight waits for it, or its patience.
            if frontmost, analysis.isCovered { flight?.end() }
            hide()
            return schedule(after: frontmost ? Self.frontInterval : Self.behindInterval)
        }
        if !userMoved { place(panel, settings: frame) }
        if !panel.isVisible {
            placing = true
            panel.orderFrontRegardless()
            placing = false
        }
        flight?.launch()
        ring?.follow(frame)
        schedule(after: moving ? Self.movingInterval : Self.frontInterval)
    }

    private func schedule(after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func hide() {
        ring?.hide()
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
    }

    private func place(_ panel: GuidePanel, settings windowServerFrame: CGRect) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let settings = GuidePlacement.appKitRect(
            fromWindowServer: windowServerFrame, primaryScreenHeight: primaryHeight)
        let screen =
            NSScreen.screens.max {
                $0.frame.intersection(settings).width * $0.frame.intersection(settings).height
                    < $1.frame.intersection(settings).width * $1.frame.intersection(settings).height
            } ?? NSScreen.main
        let size = CGSize(width: GuideCard<EmptyView>.width, height: panel.contentHeight)
        let frame = GuidePlacement.frame(
            size: size, minimumWidth: GuideCard<EmptyView>.minimumWidth, settings: settings,
            visible: screen?.visibleFrame ?? settings)
        guard frame != panel.frame else { return }
        placing = true
        panel.setFrame(frame, display: true)
        placing = false
    }

    /// Settings opened cold restores the pane it showed last and drops the one in the URL: the URL goes again once its
    /// window is up, and once more after it settles.
    private func reopenPane() {
        for delay in [0.35, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.isClosed else { return }
                NSWorkspace.shared.open(self.pane.url)
            }
        }
    }

    private static func windows(_ option: CGWindowListOption) -> [SettingsWindows.Entry] {
        let list = CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return (list ?? []).compactMap(SettingsWindows.Entry.init)
    }

    // MARK: Flight

    /// The tile's place in the card, in screen coordinates, once the card is on screen.
    private func tileCenter() -> CGPoint? {
        guard let panel, panel.isVisible, let tile, let window = tile.window else { return nil }
        let frame = window.convertToScreen(tile.convert(tile.bounds, to: nil))
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Each frame of the flight: the card fades in over its second half, and the real tile shows when it lands.
    private func flightMoved(guideOpacity: CGFloat?) {
        guard let guideOpacity else {
            // Landed, or given up.
            flight = nil
            tile?.alphaValue = 1
            panel?.alphaValue = 1
            return
        }
        tile?.alphaValue = 0
        panel?.alphaValue = guideOpacity
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        if !placing { userMoved = true }
    }
}

/// The guide's window: a borderless, non-activating glass panel at the floating level, so it sits over Settings without
/// taking the focus from it or activating Whole. It never becomes key; its controls take the first click.
private final class GuidePanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: GuideCard<EmptyView>.width, height: 100),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func setContent(_ card: some View) {
        let hosting = FirstMouseHostingView(
            rootView: card.frame(maxWidth: .infinity).focusEffectDisabled().observeWholeAppearance())
        let height = ceil(hosting.fittingSize.height)
        setContentSize(NSSize(width: GuideCard<EmptyView>.width, height: height))
        contentView = MenuBarPanel.clippedGlass(
            content: hosting, size: frame.size, cornerRadius: WholeAppearance.shared.corners.panel)
    }

    var contentHeight: CGFloat { frame.height }
}

/// Takes the first click in a window that isn't key, so the close button and the tile respond at once.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The tile in the card, as AppKit's drag source: it shows an `AppTile` and drags the app's bundle URL, as a Finder
/// drag of the app would, so Settings' list takes it.
private struct DragTile: NSViewRepresentable {
    let hint: AppTile.Hint
    let onView: (DragTileView) -> Void

    func makeNSView(context: Context) -> DragTileView {
        let view = DragTileView(hint: hint)
        onView(view)
        return view
    }

    func updateNSView(_ view: DragTileView, context: Context) {}
}

/// Picks up the app: a press and a 3 pt move start a drag of `AppIdentity.bundleURL` with the tile as its image, and
/// the open hand shows over it. Every mouse event inside it is its own, not the tile drawing's.
final class DragTileView: NSView, NSDraggingSource {
    private var mouseDown: NSEvent?
    /// False where the list already has Whole: the tile only shows what to look for.
    private let drags: Bool

    init(hint: AppTile.Hint = .drag) {
        drags = hint == .drag
        super.init(frame: NSRect(x: 0, y: 0, width: GuideCard<EmptyView>.width, height: AppTile.height))
        // Its own hosting view: the theme doesn't cross into it, so it observes the app's (the tile's corners).
        let drawing = NSHostingView(
            rootView: AppTile(icon: AppIdentity.icon, name: AppIdentity.name, hint: hint).observeWholeAppearance())
        drawing.frame = bounds
        drawing.autoresizingMask = [.width, .height]
        addSubview(drawing)
        if drags {
            setAccessibilityRole(.button)
            setAccessibilityLabel("Drag \(AppIdentity.name) into the list")
        } else {
            setAccessibilityElement(false)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        if drags { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if drags { mouseDown = event }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDown else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard hypot(dx, dy) >= 3 else { return }
        mouseDown = nil
        let item = NSDraggingItem(pasteboardWriter: AppIdentity.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: TileImage.render(size: bounds.size, appearance: effectiveAppearance))
        let session = beginDraggingSession(with: [item], event: start, source: self)
        // A cancelled drag flies the tile back, except under Reduce Motion, where it just goes.
        session.animatesToStartingPositionsOnCancelOrFail = !ReduceMotion.isOn
        session.draggingFormation = .none
    }

    override func mouseUp(with event: NSEvent) {
        mouseDown = nil
    }

    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }
}

/// The tile as an image, for the drag and the flight: the same `AppTile`, in the given appearance.
enum TileImage {
    static func render(size: CGSize, appearance: NSAppearance, hint: AppTile.Hint = .drag) -> NSImage {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let renderer = ImageRenderer(
            content: AppTile(icon: AppIdentity.icon, name: AppIdentity.name, hint: hint)
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, dark ? .dark : .light)
                .wholeTheme(WholeAppearance.shared.theme))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        // Named colors resolve against the current drawing appearance.
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance { image = renderer.nsImage }
        return image ?? NSImage(size: size)
    }
}

/// A copy of the tile flying on its own, above everything, in a small borderless panel that moves with it: it rises
/// out of the row at the click while Settings opens (`launch()` starts the arc once the card is on screen), then arcs
/// to the card's tile (`target`), blurred mid-air, and lands. A display link moves it, only while it flies. Given up
/// (faded out) if Settings doesn't show within `GuideFlight.patience`.
private final class TileFlight {
    /// Each frame, the card's opacity (0 to 1); nil once the flight has ended.
    var onFrame: (CGFloat?) -> Void = { _ in }
    /// The tile's place in the card now, in screen coordinates; nil while the card isn't on screen.
    var target: () -> CGPoint? = { nil }

    private let origin: CGPoint
    private let panel: NSPanel
    private let layer = CALayer()
    private var link: CADisplayLink?
    private let shownAt = CACurrentMediaTime()
    private var launchedAt: CFTimeInterval?
    /// Room around the tile for its shadow, blur and scale.
    private static let padding: CGFloat = 40

    init(from origin: CGPoint, size: CGSize, hint: AppTile.Hint) {
        self.origin = origin
        let frame = NSRect(
            x: 0, y: 0, width: size.width + 2 * Self.padding, height: size.height + 2 * Self.padding)
        panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let host = NSView(frame: frame)
        host.wantsLayer = true
        host.layerUsesCoreImageFilters = true
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        layer.contents = TileImage.render(size: size, appearance: NSApp.effectiveAppearance, hint: hint)
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer.shadowOpacity = Float(WholeMetrics.raisedShadowOpacity)
        layer.shadowRadius = WholeMetrics.raisedShadowRadius
        layer.shadowOffset = CGSize(width: 0, height: -WholeMetrics.raisedShadowY)
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.name = "blur"
            blur.setValue(0, forKey: kCIInputRadiusKey)
            layer.filters = [blur]
        }
        host.layer?.addSublayer(layer)
        panel.contentView = host
    }

    func start() {
        apply(GuideFlight.lifting(from: origin, elapsed: 0))
        panel.orderFrontRegardless()
        let link = panel.contentView?.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Starts the arc, once: the card is on screen.
    func launch() {
        guard link != nil, launchedAt == nil, target() != nil else { return }
        launchedAt = CACurrentMediaTime()
    }

    func end() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        panel.orderOut(nil)
        onFrame(nil)
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard let launchedAt else {
            if now - shownAt > GuideFlight.patience { return end() }
            apply(GuideFlight.lifting(from: origin, elapsed: now - shownAt))
            return
        }
        // The card went out of sight mid-flight (Settings lost the front): land at once.
        guard let target = target() else { return end() }
        let elapsed = now - launchedAt
        let frame = GuideFlight.flying(from: origin, to: target, elapsed: elapsed)
        apply(frame)
        onFrame(frame.guideOpacity)
        if GuideFlight.isFinished(flyingFor: elapsed) { end() }
    }

    private func apply(_ frame: GuideFlight.Frame) {
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.center.x - size.width / 2, y: frame.center.y - size.height / 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeScale(frame.scale, frame.scale, 1)
        layer.opacity = Float(frame.opacity)
        layer.setValue(frame.blur, forKeyPath: "filters.blur.inputRadius")
        CATransaction.commit()
    }
}
