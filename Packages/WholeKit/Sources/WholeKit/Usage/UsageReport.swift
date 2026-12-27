import Foundation

/// What Whole counts when the user shares usage: a feature they used on purpose. Never what it was used on.
public enum UsageFeature: String, CaseIterable, Codable, Sendable {
    case quickClean, diskScan, quickCapture, keepAwake, speedTest
}

/// As a dictionary's key it's its name in JSON; without this Swift writes the dictionary as a list.
extension UsageFeature: CodingKeyRepresentable {}

/// One day's message, whole: there's nothing in it the user can't see ("See what's shared"), and nothing that says who or
/// which Mac it's from.
public struct UsageReport: Codable, Equatable, Sendable {
    /// The day it counts, `2026-12-27`, in the user's own time.
    public var day: String
    public var version: String
    /// Whole weeks since sharing was turned on: coarse, so it can't single out a Mac.
    public var weeks: Int
    /// Days Whole was opened, of the last `UsageLog.window`.
    public var activeDays: Int
    public var features: [UsageFeature: Int]
    /// `whole` commands by the name of their request (`status`), never their arguments.
    public var commands: [String: Int]

    public init(
        day: String, version: String = Whole.version, weeks: Int, activeDays: Int, features: [UsageFeature: Int],
        commands: [String: Int]
    ) {
        self.day = day
        self.version = version
        self.weeks = weeks
        self.activeDays = activeDays
        self.features = features
        self.commands = commands
    }

    public func count(_ feature: UsageFeature) -> Int { features[feature] ?? 0 }
    public var commandCount: Int { commands.values.reduce(0, +) }

    /// The commands, most used first, then by name.
    public var commandNames: [String] {
        commands.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    /// Made up, for whoever hasn't turned sharing on.
    public static let example = UsageReport(
        day: "2026-12-27", weeks: 3, activeDays: 4,
        features: [.quickClean: 2, .diskScan: 1, .quickCapture: 6, .keepAwake: 3, .speedTest: 1],
        commands: ["status": 4, "disk.status": 1])
}

/// The daily totals on this Mac: counts and day numbers, no times. Pure; `UsageRecorder` keeps it.
public struct UsageLog: Codable, Equatable, Sendable {
    /// The days a report looks back over.
    public static let window = 7
    /// How many days a message waits for a connection.
    static let patience = 7

    struct Totals: Codable, Equatable, Sendable {
        var opened = false
        var features: [UsageFeature: Int] = [:]
        var commands: [String: Int] = [:]
    }

    /// The day sharing was turned on.
    let since: Int
    private(set) var days: [Int: Totals] = [:]
    /// The last day sent, or given up on.
    private var sent = 0

    public init(since day: Int) { since = day }

    /// Days are numbered from 1970 on the user's own clock, whatever calendar they use.
    static func day(of date: Date, in zone: TimeZone = .current) -> Int {
        Int(((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86400).rounded(.down))
    }

    /// `2026-12-27`.
    static func name(of day: Int) -> String {
        Date(timeIntervalSince1970: Double(day) * 86400).formatted(.iso8601.year().month().day())
    }

    /// Whole ran that day, used or not, so the day has a message.
    public mutating func ran(on day: Int) { edit(day) { _ in } }

    /// Finished days with a message still to send, oldest first.
    func pending(on today: Int) -> [Int] {
        days.keys.filter { $0 > sent && $0 < today && $0 >= today - Self.patience }.sorted()
    }

    mutating func sent(_ day: Int) { sent = max(sent, day) }

    public mutating func opened(on day: Int) { edit(day) { $0.opened = true } }
    public mutating func used(_ feature: UsageFeature, on day: Int) {
        edit(day) { $0.features[feature, default: 0] += 1 }
    }
    public mutating func ran(_ command: String, on day: Int) { edit(day) { $0.commands[command, default: 0] += 1 } }

    private mutating func edit(_ day: Int, _ change: (inout Totals) -> Void) {
        change(&days[day, default: .init()])
        days = days.filter { $0.key > day - Self.window - Self.patience }
    }

    public func report(on day: Int, version: String = Whole.version) -> UsageReport {
        let totals = days[day] ?? .init()
        return UsageReport(
            day: Self.name(of: day), version: version, weeks: max(0, day - since) / 7,
            activeDays: days.count { $0.key > day - Self.window && $0.key <= day && $0.value.opened },
            features: totals.features, commands: totals.commands)
    }
}
