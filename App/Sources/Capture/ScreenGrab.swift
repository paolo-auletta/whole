import AppKit
import CoreGraphics
import ScreenCaptureKit
import WholeKit

/// Reads the pixels of a selection with ScreenCaptureKit: one screenshot of the selection's display, cropped to it
/// (`sourceRect`), at the display's own resolution or twice the points on a non-Retina display (Vision reads small text
/// better with more pixels), leaving out the windows given (the capture overlays) and the pointer.
enum ScreenGrab {
    enum Failure: Error {
        /// No display of ScreenCaptureKit's matches the selection's screen (it went away meanwhile).
        case noDisplay
    }

    /// Captures `selection` (global AppKit coordinates) on `screen`, without the windows numbered `excluding`.
    static func image(of selection: CGRect, on screen: NSScreen, excluding windowNumbers: [Int]) async throws
        -> CGImage
    {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = screen.displayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw Failure.noDisplay
        }
        let excluded = Set(windowNumbers.map(CGWindowID.init))
        let windows = content.windows.filter { excluded.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: windows)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CaptureGeometry.sourceRect(of: selection, on: screen.frame)
        let scale = max(screen.backingScaleFactor, 2)
        let pixels = CaptureGeometry.pixelSize(of: selection, scale: scale)
        configuration.width = pixels.width
        configuration.height = pixels.height
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.ignoreShadowsDisplay = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// Whether Whole may read the screen, without asking.
    static var access: ScreenRecordingAccess {
        #if DEBUG
            // `-WholeDebugScreenRecording granted|denied` pins it, for screenshots.
            if let pinned = UserDefaults.standard.string(forKey: "WholeDebugScreenRecording")
                .flatMap(ScreenRecordingAccess.init(rawValue:))
            {
                return pinned
            }
        #endif
        return CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    /// Asks for Screen Recording: the first time, macOS shows its prompt and lists Whole in System Settings; after
    /// that it only answers. Only ever called for something the user did (a capture, Settings' Allow…).
    @discardableResult static func requestAccess() -> Bool { CGRequestScreenCaptureAccess() }

    /// System Settings › Privacy & Security › Screen & System Audio Recording.
    static func openSettings() {
        guard
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }
}

extension NSScreen {
    /// The display this screen shows (`NSScreenNumber`), as ScreenCaptureKit and Core Graphics name it.
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
