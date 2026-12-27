import Foundation
import Synchronization

/// Whether the user shares usage. Off until they turn it on.
public enum UsageChoice: String, Sendable {
    /// Not asked, or not answered.
    case undecided
    case sharing, declined
}

/// The user's choice and the totals, in `UserDefaults`. It counts only while they share: turning it off deletes what was
/// counted. Safe from any thread, as commands arrive off the main one.
public final class UsageRecorder: Sendable {
    public static let choiceKey = "UsageSharing"
    public static let logKey = "UsageLog"

    private struct State {
        var choice: UsageChoice
        var log: UsageLog?
    }

    private let state: Mutex<State>
    // UserDefaults is documented as thread-safe.
    private nonisolated(unsafe) let defaults: UserDefaults
    private let now: @Sendable () -> Date

    public init(defaults: UserDefaults, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        let choice = defaults.string(forKey: Self.choiceKey).flatMap(UsageChoice.init(rawValue:)) ?? .undecided
        let log = defaults.data(forKey: Self.logKey).flatMap { try? JSONDecoder().decode(UsageLog.self, from: $0) }
        state = Mutex(State(choice: choice, log: choice == .sharing ? log : nil))
    }

    public var choice: UsageChoice { state.withLock { $0.choice } }

    public func choose(_ choice: UsageChoice) {
        let today = UsageLog.day(of: now())
        state.withLock { state in
            guard choice != state.choice else { return }
            state = State(choice: choice, log: choice == .sharing ? UsageLog(since: today) : nil)
            defaults.set(choice.rawValue, forKey: Self.choiceKey)
            save(state.log)
        }
    }

    /// Whole is running today.
    public func ran() { edit { $0.ran(on: $1) } }
    public func opened() { edit { $0.opened(on: $1) } }
    public func used(_ feature: UsageFeature) { edit { $0.used(feature, on: $1) } }
    public func ran(_ command: String) { edit { $0.ran(command, on: $1) } }

    /// Today's totals so far, or nil while nothing is shared.
    public var today: UsageReport? {
        let day = UsageLog.day(of: now())
        return state.withLock { $0.choice == .sharing ? ($0.log ?? UsageLog(since: day)).report(on: day) : nil }
    }

    /// The finished days still to send, oldest first.
    var pending: [UsageReport] {
        let today = UsageLog.day(of: now())
        return state.withLock { state in
            guard state.choice == .sharing, let log = state.log else { return [] }
            return log.pending(on: today).map { log.report(on: $0) }
        }
    }

    /// `report` arrived. Its day is found by name, as the counts may have been deleted and started over meanwhile.
    func sent(_ report: UsageReport) {
        edit { log, today in
            if let day = log.pending(on: today).first(where: { UsageLog.name(of: $0) == report.day }) { log.sent(day) }
        }
    }

    private func edit(_ change: (inout UsageLog, Int) -> Void) {
        let day = UsageLog.day(of: now())
        state.withLock { state in
            guard state.choice == .sharing else { return }
            var log = state.log ?? UsageLog(since: day)
            let before = log
            change(&log, day)
            guard log != before else { return }
            state.log = log
            save(log)
        }
    }

    private func save(_ log: UsageLog?) {
        guard let log, let data = try? JSONEncoder().encode(log) else {
            return defaults.removeObject(forKey: Self.logKey)
        }
        defaults.set(data, forKey: Self.logKey)
    }
}
