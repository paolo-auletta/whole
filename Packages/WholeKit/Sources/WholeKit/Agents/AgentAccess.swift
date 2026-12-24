import Foundation

/// How far the user's agent goes when they ask it to clean the disk. It only chooses the prompt Whole copies: Whole's own
/// rules, plans and gates are the same in both.
public enum AgentAccess: String, CaseIterable, Sendable, Identifiable {
    /// It shows what it would delete and waits for the user's OK.
    case supervised
    /// It deletes what it finds and asks only when it's unsure.
    case full

    public var id: Self { self }
    public var title: String {
        switch self {
        case .supervised: "Supervised"
        case .full: "Full access"
        }
    }
}

/// The access the user set, and whether full access still explains its risks first.
public struct AgentAccessSettings: Hashable, Sendable {
    public var access: AgentAccess
    /// "Don't show this again", ticked as full access was given.
    public var skipsWarning: Bool

    public static let accessKey = "WholeAgentAccess"
    public static let skipsWarningKey = "WholeAgentAccessSkipsWarning"

    public init(access: AgentAccess = .supervised, skipsWarning: Bool = false) {
        self.access = access
        self.skipsWarning = skipsWarning
    }

    /// Anything unreadable is supervised.
    public init(defaults: UserDefaults) {
        access = defaults.string(forKey: Self.accessKey).flatMap(AgentAccess.init(rawValue:)) ?? .supervised
        skipsWarning = defaults.bool(forKey: Self.skipsWarningKey)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(access.rawValue, forKey: Self.accessKey)
        defaults.set(skipsWarning, forKey: Self.skipsWarningKey)
    }

    /// Whether choosing `next` has to be confirmed before it counts.
    public func mustConfirm(_ next: AgentAccess) -> Bool {
        next == .full && access != .full && !skipsWarning
    }
}
