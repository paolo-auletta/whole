import Foundation

public enum CornerStyle: String, CaseIterable, Sendable, Equatable, Identifiable {
    case squircle, geometric
    public var id: Self { self }
    public var title: String { self == .squircle ? "Squircle" : "Geometric" }
    public var subtitle: String {
        self == .squircle
            ? "Rounded Apple-style panels and pill controls" : "Crisp rounded rectangles across panels and controls"
    }
}

/// Light or dark for every window and panel Whole draws: macOS's own setting (`system`), or always one of them. Set
/// in Settings › Appearance.
public enum AppearanceMode: String, CaseIterable, Sendable, Equatable, Identifiable {
    case system, light, dark
    public var id: Self { self }
    public var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

public enum SurfaceStyle: String, CaseIterable, Sendable, Equatable, Identifiable {
    case glass, classic
    public var id: Self { self }
    public var title: String { self == .glass ? "Liquid Glass" : "Classic" }
}

public struct CornerMetrics: Sendable, Equatable {
    public let style: CornerStyle
    public init(_ style: CornerStyle = .squircle) { self.style = style }
    public static func concentric(outer: CGFloat, inset: CGFloat, minimum: CGFloat = 4) -> CGFloat {
        max(minimum, outer - inset)
    }
    public let edgeInset: CGFloat = 6
    public let barPadding: CGFloat = 5
    public let shortcutPaddingTrailing: CGFloat = 4
    public let segmentInset: CGFloat = 2
    public var isCapsuleControls: Bool { style == .squircle }
    public var panel: CGFloat { isCapsuleControls ? 18 : 12 }
    public var card: CGFloat { Self.concentric(outer: panel, inset: edgeInset) }
    public var control: CGFloat { card }
    public var compactControl: CGFloat { isCapsuleControls ? 10 : 4 }
    public var segmentInner: CGFloat { Self.concentric(outer: control, inset: segmentInset) }
    public var row: CGFloat { isCapsuleControls ? 8 : 4 }
    public var compactRow: CGFloat { card }
    public var bar: CGFloat { control + barPadding }
    public var keycap: CGFloat { Self.concentric(outer: control, inset: shortcutPaddingTrailing) }
    public var micro: CGFloat { isCapsuleControls ? 6 : 3 }
    public var iconTile: CGFloat { isCapsuleControls ? 24 : 14 }
}
