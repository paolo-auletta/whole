import Foundation

public enum PopoverSection: String, CaseIterable, Hashable, Sendable {
    case monitor, network, awake
}

/// Monitor is always present. Tab visibility never controls the lifetime of a test or a hold.
public struct PopoverSettings: Equatable, Sendable {
    public var network: Bool
    public var awake: Bool
    private static let networkKey = "WholePopoverNetwork"
    private static let awakeKey = "WholePopoverAwake"

    public init(defaults: UserDefaults = .standard) {
        network = defaults.object(forKey: Self.networkKey) == nil || defaults.bool(forKey: Self.networkKey)
        awake = defaults.object(forKey: Self.awakeKey) == nil || defaults.bool(forKey: Self.awakeKey)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(network, forKey: Self.networkKey)
        defaults.set(awake, forKey: Self.awakeKey)
    }

    public var sections: [PopoverSection] {
        [.monitor] + (network ? [.network] : []) + (awake ? [.awake] : [])
    }

    public func restored(_ section: PopoverSection) -> PopoverSection {
        sections.contains(section) ? section : .monitor
    }
}
