import Foundation

/// How long Keep awake holds the Mac awake: a number of minutes, or until it's stopped. The popover offers `presets`;
/// `whole awake start --for` takes any length from a minute to `maximum`.
public enum AwakeDuration: Hashable, Sendable {
    case minutes(Int)
    case indefinitely

    /// The popover's preset choices, in order: 15 min, 30 min, 1 h, 2 h and until stopped. Its sixth choice is a
    /// custom length, edited in the popover rather than represented here.
    public static let presets: [AwakeDuration] = [
        .minutes(15), .minutes(30), .minutes(60), .minutes(120), .indefinitely,
    ]

    /// The first choice when nothing was picked before: an hour.
    public static let standard = AwakeDuration.minutes(60)

    /// The longest timed length the CLI takes (a week); longer is `indefinitely`.
    public static let maximum = 7 * 24 * 60

    /// A step in either duration picker. Minutes carry across hours. Subtracting hours
    /// leaves the minute component intact, except that zero is never a valid duration.
    public enum Component: Sendable {
        case hours, minutes

        /// Direct choices preserve the other component. The current value stays visible even off the grid.
        public func quickChoices(for total: Int) -> [Int] {
            let hours = total / 60
            let minutes = total % 60
            let common =
                self == .hours
                ? [0, 1, 2, 3, 4, 5, 6, 8, 12, 24, 48, 72, maximum / 60]
                : Array(stride(from: 0, to: 60, by: 5))
            return Set(common + [self == .hours ? hours : minutes]).sorted().filter { number in
                let candidate = self == .hours ? number * 60 + minutes : hours * 60 + number
                return (1...maximum).contains(candidate)
            }
        }

        public func adjust(_ total: Int, by steps: Int) -> Int {
            let start = min(max(1, total), maximum)
            let delta = min(max(-maximum, steps), maximum)
            switch self {
            case .hours: return min(max(1, max(0, start / 60 + delta) * 60 + start % 60), maximum)
            case .minutes: return min(max(1, start + delta), maximum)
            }
        }
    }

    /// Its length, nil for `indefinitely`.
    public var length: Duration? {
        switch self {
        case .minutes(let minutes): .seconds(minutes * 60)
        case .indefinitely: nil
        }
    }

    /// Its name on a choice and in the CLI's output: `15 min`, `1 h`, `1 h 30 min`, `Until stopped`.
    public var title: String {
        switch self {
        case .minutes(let minutes): AwakeFormat.span(minutes: minutes)
        case .indefinitely: "Until stopped"
        }
    }

    /// For the defaults and `--for`: `15m`, `2h`, `indefinitely`.
    public var token: String {
        switch self {
        case .minutes(let minutes): minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
        case .indefinitely: "indefinitely"
        }
    }

    /// Reads a length: `indefinitely` (or `forever`), minutes as `45`, `45m` or `45min`, hours as `2h` or `1.5h`, or
    /// both as `1h30m`. Nil for anything else, for no time at all, or for more than `maximum` minutes.
    public init?(token: String) {
        let text = token.trimmingCharacters(in: .whitespaces).lowercased()
        if text == "indefinitely" || text == "forever" {
            self = .indefinitely
            return
        }
        guard let minutes = Self.minutes(in: text), minutes >= 1, minutes <= Self.maximum else { return nil }
        self = .minutes(minutes)
    }

    private static func minutes(in text: String) -> Int? {
        if let plain = Int(text) { return plain }
        var total = 0.0
        var number = ""
        var unitSeen = false
        var rest = Substring(text)
        while let character = rest.first {
            if character.isNumber || character == "." {
                number.append(character)
                rest = rest.dropFirst()
                continue
            }
            guard let value = Double(number) else { return nil }
            if rest.hasPrefix("min") {
                total += value
                rest = rest.dropFirst(3)
            } else if rest.hasPrefix("m") {
                total += value
                rest = rest.dropFirst()
            } else if rest.hasPrefix("h") {
                total += value * 60
                rest = rest.dropFirst()
            } else {
                return nil
            }
            number = ""
            unitSeen = true
        }
        guard unitSeen, number.isEmpty, total.isFinite, total < Double(Int.max / 2) else { return nil }
        let rounded = total.rounded()
        // A fraction of a minute doesn't make sense here: `1.25m` is refused, `1.5h` is 90 minutes.
        guard abs(rounded - total) < 0.001 else { return nil }
        return Int(rounded)
    }
}

/// Keep awake's time as text, the same in the popover and the CLI.
public enum AwakeFormat {
    /// A length in minutes: `15 min`, `1 h`, `1 h 30 min`, `2 d 3 h`.
    public static func span(minutes: Int) -> String {
        let minutes = max(minutes, 0)
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours >= 24 {
            let days = hours / 24
            let leftHours = hours % 24
            var parts = ["\(days) d"]
            if leftHours > 0 { parts.append("\(leftHours) h") }
            if rest > 0 { parts.append("\(rest) min") }
            return parts.joined(separator: " ")
        }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// A length short enough for a button of the popover's grid: `45 min`, `1 h`, `2h 15m`, `1d 3h` (minutes dropped
    /// past a day). Two units run together without their spaces so `2 h 15 min` doesn't truncate to `2 h 15…`.
    public static func compactSpan(minutes: Int) -> String {
        let minutes = max(minutes, 0)
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours >= 24 {
            let leftHours = hours % 24
            return leftHours == 0 ? "\(hours / 24) d" : "\(hours / 24)d \(leftHours)h"
        }
        return rest == 0 ? "\(hours) h" : "\(hours)h \(rest)m"
    }

    /// The time left as a gauge shows it: a number and its unit, rounded up so it never reads 0 while it runs.
    /// `1:24` `h` from an hour up, `42` `min` from a minute up, then `40` `s`.
    public static func remaining(_ seconds: TimeInterval) -> (value: String, unit: String) {
        let seconds = max(Int(seconds.rounded(.up)), 0)
        if seconds < 60 { return ("\(max(seconds, 1))", "s") }
        let minutes = (seconds + 59) / 60
        if minutes < 60 { return ("\(minutes)", "min") }
        let hours = minutes / 60
        let rest = minutes % 60
        return ("\(hours):\(rest < 10 ? "0" : "")\(rest)", "h")
    }

    /// The time left in words, for VoiceOver and the CLI: `1 h 24 min left`, `40 s left`.
    public static func remainingWords(_ seconds: TimeInterval) -> String {
        let seconds = max(Int(seconds.rounded(.up)), 0)
        if seconds < 60 { return "\(max(seconds, 1)) s left" }
        return "\(span(minutes: (seconds + 59) / 60)) left"
    }

    /// How often the time left changes as `remaining` shows it: every second in the last minute, otherwise when the
    /// next minute starts. For a schedule that wakes only when the text changes.
    public static func nextChange(after now: Date, endsAt: Date) -> Date {
        let left = endsAt.timeIntervalSince(now)
        guard left > 60 else {
            let frac = left - left.rounded(.down)
            return now.addingTimeInterval(frac > 0.05 ? frac : 1)
        }
        let intoMinute = left.truncatingRemainder(dividingBy: 60)
        // The text rounds up, so it changes just after a whole minute is left.
        return now.addingTimeInterval(intoMinute > 0.05 ? intoMinute : 60)
    }
}
