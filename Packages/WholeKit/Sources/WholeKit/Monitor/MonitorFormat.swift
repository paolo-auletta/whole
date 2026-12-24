import Foundation

/// How the Monitor shows its values, in the menu bar and the popover. Locale-independent, so the menu bar title has
/// the same shape everywhere and only changes when a shown number does.
public enum MonitorFormat {
    /// Shown for a value that can't be read: never a fake zero.
    public static let missing = "—"

    /// A live menu bar title, `CPU% · temp`: `12% · 54°`. A missing value shows as `—`. Not shown today (the item is
    /// an icon); kept for live values as an option.
    public static func menuBarTitle(cpu: Double?, temperature: Double?) -> String {
        "\(percent(cpu)) · \(temperature.flatMap(wholeDegrees).map { "\($0)°" } ?? missing)"
    }

    /// The widest such title, for sizing the item once so neighbouring items never shift. Digits are
    /// monospaced, so any three-digit values give the same width.
    public static let widestMenuBarTitle = "100% · 100°"

    /// A share from 0 to 1 as a whole percentage, clamped: `12%`.
    public static func percent(_ share: Double?) -> String {
        share.flatMap(wholePercent).map { "\($0)%" } ?? missing
    }

    /// Nil for a value that isn't a number.
    public static func wholePercent(_ share: Double) -> Int? {
        guard share.isFinite else { return nil }
        return Int((min(max(share, 0), 1) * 100).rounded())
    }

    /// Whole degrees Celsius with the unit, as the popover shows it: `54°C`.
    public static func temperature(_ celsius: Double?) -> String {
        celsius.flatMap(wholeDegrees).map { "\($0)°C" } ?? missing
    }

    /// Rounded to whole degrees. Readings are already bounded (`Temperatures.isPlausible`), so this doesn't clamp.
    /// Nil for a value that isn't a number.
    public static func wholeDegrees(_ celsius: Double) -> Int? {
        guard celsius.isFinite else { return nil }
        return Int(celsius.rounded())
    }

    /// How long ago, for a trend's time axis: `now` under a second, `45 s ago` under a minute, then whole minutes,
    /// with seconds below five minutes (`2 min 30 s ago`).
    public static func ago(_ duration: Duration) -> String {
        let seconds = Int(duration.components.seconds)
        guard seconds >= 1 else { return "now" }
        guard seconds >= 60 else { return "\(seconds) s ago" }
        let minutes = seconds / 60
        let rest = seconds % 60
        return minutes < 5 && rest > 0 ? "\(minutes) min \(rest) s ago" : "\(minutes) min ago"
    }

    /// Memory in binary gigabytes, the way Activity Monitor and About This Mac count it: 16 GiB shows as `16.0 GB`.
    /// Disk space is `DiskFormat.bytes` (decimal, like Finder), everywhere a disk size shows.
    public static func memory(_ bytes: UInt64) -> String {
        gigabytes(Double(bytes) / 1_073_741_824)
    }

    /// One decimal below 100 GB, none above; terabytes from 1,000 GB.
    private static func gigabytes(_ value: Double) -> String {
        if value >= 1000 { return String(format: "%.2f TB", locale: nil, value / 1000) }
        if value >= 100 { return String(format: "%.0f GB", locale: nil, value) }
        return String(format: "%.1f GB", locale: nil, value)
    }
}

/// When a Monitor value deserves a warning color. Values are otherwise shown without color (VISION, "What the menu
/// bar items show").
public enum MonitorLevel: Sendable, Equatable {
    case normal, warning, critical

    /// Free disk space below this share of the volume is a warning, like the Clean item's dot.
    public static let lowDiskShare = 0.10

    /// The kernel's memory pressure. Unknown pressure is normal: no warning without a reading.
    public init(_ pressure: MemoryPressure?) {
        switch pressure {
        case .warning: self = .warning
        case .critical: self = .critical
        case .normal, nil: self = .normal
        }
    }

    /// Low when the certainly-free space is under `lowDiskShare` of the volume. Purgeable space doesn't count: macOS
    /// may not give it back (`DiskUsage`).
    public init(_ disk: DiskUsage?) {
        guard let disk, disk.totalBytes > 0 else {
            self = .normal
            return
        }
        self = Double(disk.availableBytes) / Double(disk.totalBytes) < Self.lowDiskShare ? .warning : .normal
    }
}
