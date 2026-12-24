import Foundation

/// What the Awake section says under the lid-closed switch, independent of a particular UI framework.
public enum AwakePresentation {
    /// Under the switch, which is disabled, in a build without the lid helper.
    public static let lidMissing = "Not in this version of Whole yet."

    public static func lidLine(lidClosed: Bool, snapshot: KeepAwakeCoordinator.Snapshot) -> String {
        guard lidClosed else { return "Closing the lid sleeps the Mac." }
        guard snapshot.isOn else { return "Closing the lid sleeps the Mac until started." }
        switch snapshot.lid {
        case .holding: return "Lid hold on. Display idle sleep blocked."
        case .lowBattery: return "Battery at or below \(PowerSource.lowBatteryPercent)%: lid sleeps Mac."
        case .unavailable: return "Whole’s helper couldn’t be reached."
        case .needsApproval: return "Allow Whole in Login Items."
        case .starting, .off: return "Starting…"
        }
    }
}
