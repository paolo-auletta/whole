import Foundation

/// How the Network section shows its values, the same in the popover and `whole net`'s human output. Rates are in
/// bits per second with decimal units, as speed tests and `networkQuality` count them (`233 Mbps`). Not localized,
/// like `MonitorFormat`.
public enum NetworkFormat {
    /// A rate's number and unit apart, for a gauge that sets them in two sizes: `233` and `Mbps`. Kilobits below a
    /// megabit (`320 Kbps`, `<1 Kbps` for a trickle, `0 Kbps` for none), megabits with one decimal below 100
    /// (`27.6 Mbps`) and none from there (`233 Mbps`), gigabits with two decimals from 1,000 Mbps (`1.25 Gbps`). Nil
    /// for a value that isn't a rate.
    public static func rateParts(_ bitsPerSecond: Double?) -> (value: String, unit: String)? {
        guard let bitsPerSecond, bitsPerSecond.isFinite, bitsPerSecond >= 0 else { return nil }
        let megabits = bitsPerSecond / 1e6
        if megabits >= 999.5 { return (String(format: "%.2f", locale: nil, megabits / 1000), "Gbps") }
        if megabits >= 99.95 { return (String(format: "%.0f", locale: nil, megabits), "Mbps") }
        if megabits >= 1 { return (String(format: "%.1f", locale: nil, megabits), "Mbps") }
        let kilobits = bitsPerSecond / 1e3
        // 999.6 Kbps reads as 1.0 Mbps, never 1000 Kbps.
        if kilobits >= 999.5 { return ("1.0", "Mbps") }
        // Some traffic, under half a kilobit: never shown as none.
        if bitsPerSecond > 0, kilobits < 0.5 { return ("<1", "Kbps") }
        return (String(format: "%.0f", locale: nil, kilobits), "Kbps")
    }

    /// A rate with its unit: `233 Mbps`, or `—` when there's none.
    public static func rate(_ bitsPerSecond: Double?) -> String {
        rateParts(bitsPerSecond).map { "\($0.value) \($0.unit)" } ?? MonitorFormat.missing
    }

    /// Milliseconds, whole: `27 ms`.
    public static func milliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return MonitorFormat.missing }
        return "\(Int(value.rounded())) ms"
    }

    /// The speed test gauge's marks, in megabits per second, equally spaced along its arc as speedtest.net's are: a
    /// slow line still fills part of the ring, and a gigabit fills it.
    public static let gaugeStops: [Double] = [0, 5, 10, 50, 100, 250, 500, 750, 1000]

    /// Where a rate sits on the speed test's gauge, from 0 to 1: each step between two marks (`gaugeStops`) takes the
    /// same share of the arc, linear within it (75 Mbps is halfway between the 50 and 100 marks, at 0.4375), clamped
    /// at a gigabit. Any rate above zero lights at least one tick, so a slow line never reads as none. Nil for no rate.
    public static func gaugeShare(_ bitsPerSecond: Double?) -> Double? {
        guard let bitsPerSecond, bitsPerSecond.isFinite else { return nil }
        guard bitsPerSecond > 0 else { return 0 }
        let megabits = bitsPerSecond / 1e6
        let steps = Double(gaugeStops.count - 1)
        var share = 1.0
        if let upper = gaugeStops.firstIndex(where: { $0 >= megabits }), upper > 0 {
            let (low, high) = (gaugeStops[upper - 1], gaugeStops[upper])
            share = (Double(upper - 1) + (megabits - low) / (high - low)) / steps
        }
        return min(max(share, 1 / Double(MonitorGauge.ticks)), 1)
    }

    /// The top of a throughput chart's scale for its highest value: a round 1, 2 or 5 step at or above it, at least a
    /// megabit, so a quiet line stays near the bottom instead of filling the chart with noise.
    public static func chartCeiling(_ peak: Double?) -> Double {
        let floor = 1e6
        guard let peak, peak.isFinite, peak > floor else { return floor }
        let magnitude = pow(10, (log10(peak)).rounded(.down))
        for step in [1.0, 2, 5, 10] where step * magnitude >= peak { return step * magnitude }
        return 10 * magnitude
    }
}
