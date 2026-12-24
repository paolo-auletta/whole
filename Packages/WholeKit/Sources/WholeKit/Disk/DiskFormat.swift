import Foundation

/// Disk sizes, counts, durations and ages as text, the same in the popover, the window and `whole`'s human output: every
/// disk size goes through `bytes`, so a figure reads the same wherever it shows (memory keeps its binary
/// `MonitorFormat.memory`). Not localized, like `MonitorFormat`: the digits and units read the same everywhere.
public enum DiskFormat {
    /// Disk space in decimal units, as Finder and Disk Utility show it, with one decimal from a kilobyte up: `512 B`,
    /// `1.2 MB`, `412.3 GB`.
    public static func bytes(_ bytes: UInt64) -> String { scaled(bytes, base: 1000) }

    /// `bytes` in units of `base` (1000, or 1024 for memory), one decimal from the first unit up.
    package static func scaled(_ bytes: UInt64, base: Double) -> String {
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = Double(bytes)
        guard value >= base else { return "\(bytes) B" }
        var unit = -1
        while value >= base, unit < units.count - 1 {
            value /= base
            unit += 1
        }
        var tenths = Int((value * 10).rounded())
        // 999.95 KB rounds to the next unit: 1.0 MB, not 1000.0 KB.
        if tenths >= Int(base) * 10, unit < units.count - 1 {
            tenths = 10
            unit += 1
        }
        return "\(tenths / 10).\(tenths % 10) \(units[unit])"
    }

    /// A part in its whole's unit, so a figure that changes in place never changes shape: of 7.2 GB, 942 MB is `0.9 GB`
    /// and nothing is `0.0 GB`. One too small to show there is in the unit under it, whole: `23 MB`,
    /// unless it's only passing by on its way to nothing (`passing`).
    public static func steady(_ part: UInt64, of whole: UInt64, passing: Bool = false) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        let unit = String(bytes(max(part, whole)).split(separator: " ")[1])
        guard let index = units.firstIndex(of: unit), index > 0 else { return bytes(part) }
        let value = Double(part) / pow(1000, Double(index))
        let tenths = Int((value * 10).rounded())
        if tenths == 0, part > 0, !passing { return "\(Int((value * 1000).rounded())) \(units[index - 1])" }
        return "\(tenths / 10).\(tenths % 10) \(unit)"
    }

    /// What a part is a share of, for a part beside its whole (a disk bar part's tip): `of 401.2 GB used`, with
    /// `suffix` after the total. Nil when the part reads as the whole (`204.1 GB of 204.1 GB used` says nothing).
    public static func share(of total: UInt64, part: UInt64, suffix: String? = nil) -> String? {
        let whole = bytes(total)
        guard bytes(part) != whole else { return nil }
        return (["of", whole] + (suffix.map { [$0] } ?? [])).joined(separator: " ")
    }

    /// A count with its thousands grouped: `12,345`.
    public static func count(_ value: Int) -> String {
        let digits = String(value.magnitude)
        var grouped = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { grouped.append(",") }
            grouped.append(digit)
        }
        return (value < 0 ? "-" : "") + grouped
    }

    /// `count` and the noun, singular for one: `1 folder`, `541 folders`.
    public static func count(_ value: Int, _ singular: String, _ plural: String) -> String {
        "\(count(value)) \(value == 1 ? singular : plural)"
    }

    /// How long a scan took: tenths of a second under 10 s (`4.2 s`), then whole seconds (`42 s`), then minutes
    /// (`3 min 5 s`).
    public static func duration(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return self.duration(milliseconds: Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000))
    }

    package static func duration(milliseconds: Int) -> String {
        if milliseconds < 10_000 {
            let tenths = (milliseconds + 50) / 100
            return "\(tenths / 10).\(tenths % 10) s"
        }
        let seconds = (milliseconds + 500) / 1000
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    /// How long ago `date` was at `now`, for a line worked out once and never kept true by a timer (`Scanned 2 h ago`
    /// in the popover's disk drawer): `just now` under a minute, then whole minutes (`5 min ago`), hours (`2 h ago`)
    /// and days (`1 day ago`, `12 days ago`), rounded down, so it never says more time has passed than has. A date
    /// after `now` (the clock went back) is `just now`.
    public static func age(of date: Date, now: Date) -> String {
        age(seconds: now.timeIntervalSince(date))
    }

    package static func age(seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 60 else { return "just now" }
        // Clamped (about 30,000 years), so a wild date can't overflow the conversion.
        let minutes = Int(min(seconds, 1e12) / 60)
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        let days = hours / 24
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }
}
