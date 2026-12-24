import CoreGraphics
import Foundation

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
// Here: the window tracking, adapted to Full Disk Access.

/// Finds System Settings' main window in the window server's list, and whether anything covers it that the guide must
/// never sit over: one of Settings' own sheets or alerts, or a system prompt (Touch ID, the password dialog). The app
/// reads the list (`CGWindowListCopyWindowInfo`); this decides, so it's tested with fake lists.
public enum SettingsWindows {
    public static let bundleIdentifier = "com.apple.systempreferences"
    /// Settings' main window is at least this big; anything smaller is a sheet, a popover or a tooltip.
    public static let minimumMainSize = CGSize(width: 300, height: 200)
    /// Smaller windows than this never cover anything that matters (tooltips, cursors, drag images).
    public static let minimumCoverSize = CGSize(width: 100, height: 60)
    /// Window layers at or above this are the menu bar, the Dock and overlays, not windows in front of Settings.
    public static let overlayLayer = 24

    /// The processes that show system prompts over Settings: authentication (Touch ID, the password), the open and
    /// save panel, and alerts.
    static let promptOwners: Set<String> = [
        "SecurityAgent", "CoreServicesUIAgent", "LocalAuthenticationUIAgent", "UniversalAccessAuthWarn",
        "Open and Save Panel Service", "UserNotificationCenter",
    ]
    /// System chrome that's always on screen and never covers Settings in a way that matters.
    static let chromeOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "SystemUIServer", "Notification Center",
    ]

    /// One entry of the window list, front to back.
    public struct Entry: Sendable, Equatable {
        public var ownerPID: Int32
        public var ownerName: String
        public var layer: Int
        public var alpha: Double
        /// In the window server's coordinates: the origin is the primary screen's top-left corner, y grows down.
        public var bounds: CGRect

        public init(ownerPID: Int32, ownerName: String, layer: Int, alpha: Double = 1, bounds: CGRect) {
            self.ownerPID = ownerPID
            self.ownerName = ownerName
            self.layer = layer
            self.alpha = alpha
            self.bounds = bounds
        }

        /// From one dictionary of `CGWindowListCopyWindowInfo`; nil without bounds or an owner.
        public init?(_ info: [String: Any]) {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsInfo)
            else { return nil }
            self.ownerPID = pid
            self.ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            self.layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            self.alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            self.bounds = bounds
        }

        var isVisible: Bool { alpha > 0.01 }
    }

    public struct Analysis: Sendable, Equatable {
        /// Settings' main window on screen, in the window server's coordinates; nil when it has none on screen.
        public var settingsFrame: CGRect?
        /// A sheet, an alert or a system prompt is over Settings: the guide stays out of sight.
        public var isCovered: Bool

        public init(settingsFrame: CGRect?, isCovered: Bool) {
            self.settingsFrame = settingsFrame
            self.isCovered = isCovered
        }
    }

    /// Whether `entry` belongs to System Settings: by its process, or by name before its pid is known.
    static func isSettings(_ entry: Entry, settingsPID: Int32?) -> Bool {
        if let settingsPID { return entry.ownerPID == settingsPID }
        return entry.ownerName == "System Settings" || entry.ownerName == "System Preferences"
    }

    static func isMain(_ entry: Entry) -> Bool {
        entry.layer == 0 && entry.bounds.width >= minimumMainSize.width
            && entry.bounds.height >= minimumMainSize.height
    }

    /// Reads an on-screen window list, front to back.
    /// - Parameters:
    ///   - windows: `CGWindowListCopyWindowInfo(.optionOnScreenOnly, …)`, front to back.
    ///   - settingsPID: System Settings' process, if it's running.
    ///   - selfPID: Whole's own process: its windows (the guide, the flight) never count.
    ///   - modalLayer: The modal panel level's layer (`CGWindowLevelForKey(.modalPanelWindow)`).
    public static func analyze(_ windows: [Entry], settingsPID: Int32?, selfPID: Int32, modalLayer: Int) -> Analysis {
        // The biggest of Settings' normal windows is its main one.
        var main: (index: Int, frame: CGRect)?
        for (index, entry) in windows.enumerated()
        where isSettings(entry, settingsPID: settingsPID) && isMain(entry) && entry.isVisible {
            if let current = main,
                current.frame.width * current.frame.height >= entry.bounds.width * entry.bounds.height
            {
                continue
            }
            main = (index, entry.bounds)
        }

        var covered = false
        var settingsWindows = 0
        for (index, entry) in windows.enumerated() {
            guard entry.isVisible, entry.bounds.width >= minimumCoverSize.width,
                entry.bounds.height >= minimumCoverSize.height
            else { continue }
            if isSettings(entry, settingsPID: settingsPID) {
                guard entry.layer >= 0, entry.layer < overlayLayer else { continue }
                // A second window of Settings' own is a sheet or an alert; one above the normal level is a panel.
                settingsWindows += 1
                if entry.layer > 0 { covered = true }
                continue
            }
            if promptOwners.contains(entry.ownerName), entry.layer >= 0 {
                covered = true
                continue
            }
            guard let main, !chromeOwners.contains(entry.ownerName), entry.ownerPID != selfPID else { continue }
            // Another app's modal panel over Settings, or its normal window in front of Settings.
            if entry.bounds.intersects(main.frame),
                entry.layer == modalLayer || (entry.layer == 0 && index < main.index)
            {
                covered = true
            }
        }
        if settingsWindows > 1 { covered = true }
        return Analysis(settingsFrame: main?.frame, isCovered: covered)
    }

    /// Whether Settings still has a main window anywhere, on another space or minimized included, rather than having
    /// been closed. Reads `CGWindowListCopyWindowInfo(.optionAll, …)`.
    public static func hasMainWindow(_ windows: [Entry], settingsPID: Int32?) -> Bool {
        windows.contains { isSettings($0, settingsPID: settingsPID) && isMain($0) }
    }
}
