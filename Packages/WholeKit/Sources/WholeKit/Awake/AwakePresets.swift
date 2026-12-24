import Foundation

/// The two independent grids in Keep Awake. Custom and infinity can move but always stay available.
public struct AwakePresets: Equatable, Sendable {
    public enum Choice: Hashable, Sendable {
        case preset(AwakeDuration)
        case custom

        /// A time entered in the editor. Ignore spaces between hours and minutes.
        public init?(input: String) {
            guard case .minutes(let minutes) = AwakeDuration(token: input.replacingOccurrences(of: " ", with: ""))
            else {
                return nil
            }
            self = .preset(.minutes(minutes))
        }

        public var title: String {
            switch self {
            case .custom: "Custom"
            case .preset(.indefinitely): "Until stopped"
            case .preset(.minutes(let minutes)):
                // Keep minutes visible even for durations over one day.
                if minutes >= 1440 && minutes % 60 != 0 {
                    "\(minutes / 60)h\(minutes % 60)m"
                } else {
                    AwakeFormat.compactSpan(minutes: minutes)
                }
            }
        }

        fileprivate var token: String {
            switch self {
            case .custom: "custom"
            case .preset(let duration): duration.token
            }
        }
    }

    public enum Group: String, CaseIterable, Sendable { case start, extend }
    private var start = AwakeDuration.presets.map(Choice.preset) + [.custom]
    private var extend = [15, 30, 60].map { Choice.preset(.minutes($0)) }

    public init(saved: [String: [String]] = [:]) {
        for group in Group.allCases {
            guard let tokens = saved[group.rawValue] else { continue }
            let choices = tokens.compactMap { token -> Choice? in
                if token == "custom" { return .custom }
                return AwakeDuration(token: token).map(Choice.preset)
            }
            guard choices.count == tokens.count else { continue }
            replace(group, with: choices)
        }
    }

    public var saved: [String: [String]] {
        [Group.start.rawValue: start.map(\.token), Group.extend.rawValue: extend.map(\.token)]
    }

    public subscript(group: Group) -> [Choice] { group == .start ? start : extend }

    /// Reject corrupted defaults, duplicate buttons and invalid changes as a unit for each grid.
    @discardableResult
    public mutating func replace(_ group: Group, with choices: [Choice]) -> Bool {
        guard choices.count == self[group].count, Set(choices).count == choices.count else { return false }
        let fixed: Set<Choice> = [.custom, .preset(.indefinitely)]
        guard Set(choices).intersection(fixed) == (group == .start ? fixed : []) else { return false }
        for case .preset(.minutes(let minutes)) in choices where !(1...AwakeDuration.maximum).contains(minutes) {
            return false
        }
        if group == .start { start = choices } else { extend = choices }
        return true
    }
}
