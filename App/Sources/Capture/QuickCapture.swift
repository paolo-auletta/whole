import AppKit
import Observation
import WholeKit
import os

/// Quick capture: copy text from the screen (docs/design/README.md, "Quick capture"). Its shortcut (⌃⇧⌘O by default)
/// covers every screen with the capture overlay; the rectangle dragged there is captured with ScreenCaptureKit, read
/// with Vision (`CaptureRecognizer`, off the main actor), and copied to the clipboard, and a toast at the top of that
/// screen shows its first words with Copy as Markdown when a formatted version is available.
///
/// One for the app, owned by `AppDelegate`, and set from its page (Add-ons ▸ Quick Capture): on or off, and the
/// shortcut (`QuickCaptureSettings`, in the defaults). While it's on, the registered hotkey is the only part that's always there, and it costs nothing
/// until it's pressed: the overlay, the capture and the toast are built for each capture and released after it. It
/// never touches the sampling clock.
///
/// Screen Recording is checked without asking (`CGPreflightScreenCaptureAccess`) when its page shows it and when a
/// capture starts; it's asked for only when the user starts a capture without it (or presses Allow… on its page),
/// never at launch.
@Observable final class QuickCapture {
    static let symbol = "text.viewfinder"

    /// Whether the shortcut is listening.
    enum Registration: Equatable {
        case off
        case active
        /// Paused while its page records a new shortcut.
        case recording
        /// Registering failed: another app holds it, or the system refused.
        case failed(HotKey.Failure)
    }

    private(set) var settings: QuickCaptureSettings
    private(set) var registration: Registration = .off
    private(set) var screenRecording: ScreenRecordingAccess = .unknown
    /// While Settings records a shortcut: the modifiers held so far, and why the last combination was refused.
    private(set) var recordingHeld: CaptureShortcut.Modifiers = []
    private(set) var recordingProblem: CaptureShortcut.Problem?
    var isRecording: Bool { registration == .recording }

    /// For `whole status`.
    @ObservationIgnored let status: QuickCaptureStatusBox

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var recorderMonitor: Any?
    @ObservationIgnored private var recorderResign: NSObjectProtocol?
    @ObservationIgnored private let overlay = CaptureOverlay()
    @ObservationIgnored private let toast = CaptureToastController()
    /// The capture being read, from the mouse's release to the toast. The shortcut does nothing meanwhile.
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var result: CaptureResult?
    /// The capture was started from the menu bar's popover: its toast says the shortcut does it from anywhere.
    @ObservationIgnored private var fromMenu = false

    private static let log = Logger(subsystem: "dev.whole", category: "capture")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let settings = QuickCaptureSettings(defaults: defaults)
        self.settings = settings
        status = QuickCaptureStatusBox(settings: settings) {
            CGPreflightScreenCaptureAccess() ? .granted : .denied
        }
    }

    /// Registers the shortcut if quick capture is on. Called once the app has launched.
    func activate() {
        register()
    }

    /// Tears down monitors, hotkey, active overlay/OCR, and toast on app termination.
    func shutdown() {
        stopRecordingMonitor()
        hotKey?.unregister()
        hotKey = nil
        overlay.cancel()
        reading?.cancel()
        reading = nil
        toast.close(animated: false)
        result = nil
    }

    func offerFormatSwitch(_ allowed: Bool) {
        settings.offersFormatSwitch = allowed
        settings.save(to: defaults)
        if !allowed, result?.canToggle == true {
            toast.close(animated: false)
            result = nil
        }
    }

    func preferMarkdown(_ preferred: Bool) {
        settings.prefersMarkdown = preferred
        settings.save(to: defaults)
    }

    var shortcutKeys: [String] { settings.shortcut.localKeys }
    /// The shortcut, while pressing it starts a capture.
    var activeKeys: [String]? { registration == .active ? shortcutKeys : nil }
    var shortcutDisplay: String { settings.shortcut.localDisplay }

    // MARK: Settings

    func setEnabled(_ enabled: Bool) {
        guard enabled != settings.enabled else { return }
        if isRecording { stopRecordingMonitor() }
        settings.enabled = enabled
        settings.save(to: defaults)
        register()
        if enabled { refreshPermission() }
    }

    /// Checks Screen Recording again, without asking: when Settings shows it and when Whole becomes active meanwhile.
    func refreshPermission() {
        screenRecording = ScreenGrab.access
    }

    /// Settings' Allow…: opens the Screen Recording pane with the guide, whose tile adds Whole to the list. macOS's own
    /// prompt would only cover it and lead to the same place.
    func requestPermission() {
        refreshPermission()
        if screenRecording != .granted { ScreenGrab.openSettings() }
    }

    private func register() {
        hotKey?.unregister()
        hotKey = nil
        defer { publishStatus() }
        guard settings.enabled else {
            registration = .off
            return
        }
        do {
            hotKey = try HotKey(settings.shortcut) { [weak self] in self?.shortcutPressed() }
            registration = .active
        } catch {
            registration = .failed(error)
            Self.log.error(
                "Couldn't register the quick capture shortcut \(self.shortcutDisplay, privacy: .public): \(String(describing: error), privacy: .public)"
            )
        }
    }

    private func publishStatus() {
        status.update(settings: settings, shortcut: shortcutDisplay, active: registration == .active)
    }

    // MARK: Recording a shortcut

    /// The recorder's click: starts recording, or cancels it.
    func toggleRecording() {
        isRecording ? endRecording() : beginRecording()
    }

    /// Unregisters the shortcut (so pressing it records it rather than capturing) and listens to the keyboard in
    /// Whole's own window until a combination is accepted, esc, or the window loses the keyboard.
    private func beginRecording() {
        guard !isRecording else { return }
        hotKey?.unregister()
        hotKey = nil
        registration = .recording
        publishStatus()
        recordingHeld = []
        recordingProblem = nil
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.record(event)
            return nil
        }
        recorderResign = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: NSApp.keyWindow, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.endRecording() }
        }
    }

    private func record(_ event: NSEvent) {
        let modifiers = CaptureShortcut.Modifiers(cocoaFlags: event.modifierFlags.rawValue)
        guard event.type == .keyDown else {
            recordingHeld = modifiers
            return
        }
        switch ShortcutRecording.outcome(
            keyCode: event.keyCode, modifiers: modifiers, systemShortcuts: SystemShortcuts.enabled())
        {
        case .cancel:
            endRecording()
        case .reset:
            settings.shortcut = .default
            settings.save(to: defaults)
            endRecording()
        case .accept(let shortcut):
            settings.shortcut = shortcut
            settings.save(to: defaults)
            endRecording()
        case .reject(let problem):
            recordingProblem = problem
            NSSound.beep()
        }
    }

    private func stopRecordingMonitor() {
        if let recorderMonitor { NSEvent.removeMonitor(recorderMonitor) }
        if let recorderResign { NotificationCenter.default.removeObserver(recorderResign) }
        recorderMonitor = nil
        recorderResign = nil
        recordingHeld = []
        recordingProblem = nil
        if registration == .recording { registration = .off }
    }

    /// Stops recording and registers the shortcut, new or not.
    func endRecording() {
        guard isRecording else { return }
        stopRecordingMonitor()
        register()
    }

    // MARK: Capturing

    /// The shortcut: capture mode, or out of it when it's on already. Nothing while a capture is being read.
    private func shortcutPressed() {
        if overlay.isShowing { return overlay.cancel() }
        start()
    }

    /// Starts capture mode on every screen, or, without Screen Recording, asks for it and says where to allow it.
    func start(fromMenu: Bool = false) {
        guard settings.enabled, reading == nil, !overlay.isShowing else { return }
        self.fromMenu = fromMenu
        refreshPermission()
        guard screenRecording == .granted else {
            ScreenGrab.requestAccess()
            showToast(.needsPermission, on: NSScreen.screenUnderPointer)
            return
        }
        toast.close(animated: false)
        overlay.show { [weak self] selection in
            guard let self, let selection else { return }
            self.read(selection)
        }
    }

    /// Captures the selection, reads its text and copies it, then shows the toast on its screen.
    private func read(_ selection: CaptureOverlay.Selection) {
        result = nil
        let excluded = selection.excludedWindowNumbers
        reading = Task { [weak self] in
            let content: CaptureToastContent
            var captured: CaptureResult?
            var slow: Task<Void, Never>?
            defer { slow?.cancel() }
            do {
                let image = try await ScreenGrab.image(of: selection.rect, on: selection.screen, excluding: excluded)
                try Task.checkCancellation()
                // Only show progress after the screenshot exists, so it can never capture its own toast.
                slow = Task { [weak self] in
                    try? await Task.sleep(for: WholeMotion.captureReadingDelay)
                    guard !Task.isCancelled, let self, self.reading != nil else { return }
                    self.showToast(.reading, on: selection.screen)
                }
                let recognized = try await CaptureRecognizer(image: image).recognize()
                guard let self else { return }
                let result = self.settings.formatted(recognized)
                try Task.checkCancellation()
                if result.copied.isEmpty {
                    content = .noText
                } else {
                    captured = result
                    Self.copy(result)
                    content = .copied(result)
                    UsageModel.shared.recorder.used(.quickCapture)
                }
            } catch is CancellationError {
                if Task.isCancelled { return }  // Shut down or replaced: nothing to show.
                content = .failed
            } catch {
                Self.log.error("Quick capture failed: \(String(describing: error), privacy: .public)")
                content = .failed
            }
            slow?.cancel()
            guard !Task.isCancelled, let self else { return }
            self.reading = nil
            // Replacement closes the progress toast and runs its result-clearing callback first.
            self.showToast(content, on: selection.screen)
            self.result = captured
        }
    }

    private func showToast(_ content: CaptureToastContent, on screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main else { return }
        toast.show(
            content, on: screen, hint: fromMenu ? activeKeys : nil,
            toggleFormat: { [weak self] in self?.toggleFormat() },
            openSettings: { ScreenGrab.openSettings() },
            onClose: { [weak self] in self?.result = nil })
    }

    /// Copies the other representation and flips the button, keeping the toast in place.
    private func toggleFormat() {
        guard var result, result.canToggle else { return }
        result.toggle()
        Self.copy(result)
        self.result = result
        toast.update(.copied(result))
    }

    private static func copy(_ result: CaptureResult) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(result.copied, forType: .string)
        if let html = result.copiedHTML { pasteboard.setString(html, forType: .html) }
    }

    #if DEBUG
        /// `-WholeDebugCaptureToast "structured"` (with `-WholeDebugCaptureToastMarkdown YES` for Markdown): the
        /// toast as after a capture of that text, without capturing; `notext`, `permission`, `failed` and `reading` show those.
        func showToastForDebugging(_ text: String, markdown: Bool, fromMenu: Bool = false) {
            self.fromMenu = fromMenu
            let content: CaptureToastContent
            switch text {
            case "notext": content = .noText
            case "permission": content = .needsPermission
            case "failed": content = .failed
            case "reading": content = .reading
            default:
                var result =
                    text == "structured"
                    ? CaptureResult(
                        document: CaptureDocument(blocks: [
                            .heading(level: 1, text: "Quick capture"),
                            .paragraph("Select text to copy paragraphs, lists and tables."),
                            .list(.init(ordered: false, items: [.init(text: "Copy as Markdown", marker: "•")])),
                        ]))
                    : CaptureResult(
                        document: CaptureDocument(
                            blocks: text.replacingOccurrences(of: "\\n", with: "\n")
                                .components(separatedBy: "\n\n").map { .paragraph(CapturedText.joiningLines($0)) }))
                result = settings.formatted(result)
                if markdown && !result.isMarkdown { result.toggle() }
                self.result = result
                content = .copied(result)
            }
            let captured = result
            showToast(content, on: NSScreen.main)
            result = captured
        }
    #endif
}

extension NSScreen {
    /// The screen the pointer is on.
    static var screenUnderPointer: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main
    }
}
