import AppKit
import ScreenCaptureKit
import SwiftUI
import WholeKit

/// A ring around Whole's switch in System Settings, while the guide is over it. Only with Screen Recording, which the
/// onboarding asks for first: it looks at Settings' window alone, on this Mac, reads the names in it (`SettingsRows`) and
/// keeps nothing. The ring goes as soon as the list moves and lands again where the switch stops. It's an ordinary window
/// right above Settings', so whatever covers Settings covers it too. Clicks go through it.
final class SettingsSwitchRing {
    private let name: String
    private let panel: NSPanel
    private var watch: Task<Void, Never>?
    /// Settings' window, in the window server's coordinates, and its number there.
    private var settings = CGRect.zero
    private var settingsWindow: Int?
    /// The switch, from that window's top-left corner.
    private var target: CGRect?

    private static let interval = Duration.milliseconds(100)
    private static let scale: CGFloat = 2

    init(name: String) {
        self.name = name
        let size = SettingsRows.switchSize
        let margin = SwitchRing.margin
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: size.width + 2 * margin, height: size.height + 2 * margin),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .normal
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
    }

    /// Settings is in front with its window at `frame`: looks for the switch, or keeps the ring on it.
    func follow(_ frame: CGRect) {
        guard ScreenGrab.access == .granted else { return }
        let resized = frame.size != settings.size
        settings = frame
        if resized { hide() }
        if target != nil { place() }
        guard watch == nil else { return }
        watch = Task { [weak self] in
            await self?.look()
            // Cancelled, `hide()` has let go of it already, and another may be looking.
            if !Task.isCancelled { self?.watch = nil }
        }
    }

    /// Out of sight, and no longer looking.
    func hide() {
        watch?.cancel()
        watch = nil
        lift()
    }

    func close() {
        hide()
        panel.contentView = nil
    }

    private func look() async {
        guard let window = await Self.window(), !Task.isCancelled else { return }
        settingsWindow = Int(window.windowID)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let size = settings.size
        configuration.width = Int(size.width * Self.scale)
        configuration.height = Int(size.height * Self.scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        var last: Data?
        var hasRead = false
        while !Task.isCancelled {
            guard
                let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: filter, configuration: configuration), !Task.isCancelled
            else { return }
            let names = await Self.names(image)
            guard !Task.isCancelled else { return }
            if names != last {
                last = names
                hasRead = false
                lift()
            } else if !hasRead {
                // Still since the last look: read it once.
                hasRead = true
                let pieces = (try? await TextRecognizer.pieces(in: image)) ?? []
                guard !Task.isCancelled else { return }
                target = SettingsRows.switchFrame(of: name, in: pieces, size: size)
                if target != nil { land() }
            }
            guard (try? await Task.sleep(for: Self.interval)) != nil else { return }
        }
    }

    private static func window() async -> SCWindow? {
        let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content?.windows
            .filter { $0.owningApplication?.bundleIdentifier == SettingsWindows.bundleIdentifier }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// The pixels of the list's names, to tell when it moves: not the switches, which change under the pointer.
    @concurrent nonisolated private static func names(_ image: CGImage) async -> Data? {
        let width = CGFloat(image.width)
        let strip = CGRect(x: width * 0.4, y: 0, width: width * 0.2, height: CGFloat(image.height))
        guard let cropped = image.cropping(to: strip),
            let context = CGContext(
                data: nil, width: cropped.width / 4, height: cropped.height / 2, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let pixels = context.data else { return nil }
        return Data(bytes: pixels, count: context.bytesPerRow * context.height)
    }

    // MARK: The panel

    private func land() {
        panel.contentView = NSHostingView(rootView: SwitchRing().observeWholeAppearance())
        place()
    }

    private func lift() {
        target = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func place() {
        guard let target, let settingsWindow else { return }
        let frame = GuidePlacement.appKitRect(
            fromWindowServer: target.offsetBy(dx: settings.minX, dy: settings.minY),
            primaryScreenHeight: NSScreen.screens.first?.frame.height ?? 0)
        panel.setFrameOrigin(NSPoint(x: frame.minX - SwitchRing.margin, y: frame.minY - SwitchRing.margin))
        // Again on each look, as a click on Settings puts it back in front.
        panel.order(.above, relativeTo: settingsWindow)
    }
}
