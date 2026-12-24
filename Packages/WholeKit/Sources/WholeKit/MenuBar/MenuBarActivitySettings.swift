import Foundation
import Synchronization

/// How explicit activities appear beside Whole's ring. Hiding them does not hide the ring or stop any activity.
public struct MenuBarActivitySettings: Hashable, Sendable, Codable {
    public enum Position: String, CaseIterable, Sendable, Codable, Identifiable {
        case right, left, hidden
        public var id: Self { self }
        public var title: String {
            switch self {
            case .right: "Right"
            case .left: "Left"
            case .hidden: "Hidden"
            }
        }
    }

    public enum Show: String, CaseIterable, Sendable, Codable, Identifiable {
        case iconAndValue, iconOnly, valueOnly
        public var id: Self { self }
        public var title: String {
            switch self {
            case .iconAndValue: "Both"
            case .iconOnly: "Icon"
            case .valueOnly: "Value"
            }
        }
    }

    public var position: Position
    public var show: Show
    public static let positionKey = "WholeMenuBarActivityPosition"
    public static let showKey = "WholeMenuBarActivityShow"

    public init(position: Position = .right, show: Show = .iconAndValue) {
        self.position = position
        self.show = show
    }

    public init(defaults: UserDefaults) {
        position = defaults.string(forKey: Self.positionKey).flatMap(Position.init(rawValue:)) ?? .right
        show = defaults.string(forKey: Self.showKey).flatMap(Show.init(rawValue:)) ?? .iconAndValue
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(position.rawValue, forKey: Self.positionKey)
        defaults.set(show.rawValue, forKey: Self.showKey)
    }
}

/// The app writes settings on deliberate edits. IPC reads one consistent value without touching MainActor.
public final class MenuBarActivitySettingsBox: Sendable {
    private let value: Mutex<MenuBarActivitySettings>
    public init(_ settings: MenuBarActivitySettings = .init()) { value = Mutex(settings) }
    public var current: MenuBarActivitySettings { value.withLock { $0 } }
    public func update(_ settings: MenuBarActivitySettings) { value.withLock { $0 = settings } }
}
