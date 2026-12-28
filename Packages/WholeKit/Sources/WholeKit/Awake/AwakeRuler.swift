/// The popover edits elapsed time, including durations longer than a day.
public enum AwakeRuler {
    public static let minutesPerTick = 5
    public static let visibleIntervals = 22

    public static func label(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = "\(minutes / 60) h"
        return minutes % 60 == 0 ? hours : "\(hours) \(minutes % 60) min"
    }

    /// Keep clock-style shorthand local to this field. Bare numbers are minutes.
    public static func parse(_ input: String) -> Int? {
        let text = input.lowercased().filter { !$0.isWhitespace }
        let parts = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "h" })
        if parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) {
            guard let hours = Int(parts[0]), (0...(AwakeDuration.maximum / 60)).contains(hours),
                parts[1].count <= 2, let minutes = Int(parts[1]), minutes < 60
            else { return nil }
            let total = hours * 60 + minutes
            return (1...AwakeDuration.maximum).contains(total) ? total : nil
        }
        guard case .minutes(let minutes) = AwakeDuration(token: text) else { return nil }
        return minutes
    }

    public static func dragged(from start: Int, by ticks: Double) -> Int {
        let limit = Double(AwakeDuration.maximum)
        let steps = Int(min(limit, max(-limit, ticks.rounded())))
        return AwakeDuration.Component.minutes.adjust(start, by: steps * minutesPerTick)
    }
}
