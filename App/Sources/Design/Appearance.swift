import AppKit
import SwiftUI
import WholeKit

struct WholeTheme: Equatable, Sendable {
    var cornerStyle: CornerStyle = .squircle
    var surfaceStyle: SurfaceStyle = .glass
    var corners: CornerMetrics { CornerMetrics(cornerStyle) }
    func shape(_ role: WholeCornerRole) -> WholeShape {
        let radius: CGFloat =
            switch role {
            case .panel: corners.panel
            case .card: corners.card
            case .control: corners.control
            case .compactControl: corners.compactControl
            case .segmentInner: corners.segmentInner
            case .row: corners.row
            case .compactRow: corners.compactRow
            case .bar: corners.bar
            case .keycap: corners.keycap
            case .micro: corners.micro
            case .iconTile: corners.iconTile
            }
        let capsule =
            corners.isCapsuleControls && [.control, .compactControl, .segmentInner, .keycap, .bar].contains(role)
        return WholeShape(radius: radius, capsule: capsule, circular: cornerStyle == .geometric)
    }
}

enum WholeCornerRole {
    case panel, card, control, compactControl, segmentInner, row, compactRow, bar, keycap, micro, iconTile
}

nonisolated struct WholeShape: InsettableShape, Equatable {
    let radius: CGFloat
    let capsule: Bool
    let circular: Bool
    private var insetAmount: CGFloat = 0
    init(radius: CGFloat, capsule: Bool, circular: Bool = false) {
        self.radius = radius
        self.capsule = capsule
        self.circular = circular
    }
    func path(in rect: CGRect) -> Path {
        if capsule {
            // Inset the bounds before resolving the end caps. Stroking a maximal continuous
            // radius otherwise leaves short vertical lines at the two ends of nested pills.
            let bounds = rect.insetBy(dx: insetAmount, dy: insetAmount)
            return Path(roundedRect: bounds, cornerRadius: min(bounds.width, bounds.height) / 2, style: .circular)
        }
        // Concentric circular arcs have a constant gap. Independently scaled continuous curves do not.
        if circular {
            return Path(
                roundedRect: rect.insetBy(dx: insetAmount, dy: insetAmount),
                cornerRadius: max(0, radius - insetAmount), style: .circular)
        }
        let resolved = min(radius, min(rect.width, rect.height) / 2)
        return RoundedRectangle(cornerRadius: resolved, style: .continuous).inset(by: insetAmount).path(in: rect)
    }
    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

@Observable final class WholeAppearance {
    static let shared = WholeAppearance()

    private func persist(_ value: String, forKey key: String) {
        // Hidden UI exercises must not change the running prototype's preferences.
        guard !StatusItemController.hidden else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    var motionStyle: MotionStyle {
        didSet { persist(motionStyle.rawValue, forKey: "WholeMotionStyle") }
    }
    var cornerStyle: CornerStyle {
        didSet { persist(cornerStyle.rawValue, forKey: "WholeCornerStyle") }
    }
    var surfaceStyle: SurfaceStyle {
        didSet {
            persist(surfaceStyle.rawValue, forKey: "WholeSurfaceStyle")
            // For AppKit views that draw the surface themselves (`PanelSurfaceView`): a notification they're removed
            // from as they go, where an observation registered per view would outlive it until the next change.
            NotificationCenter.default.post(name: Self.surfaceStyleDidChange, object: self)
        }
    }
    /// Posted after `surfaceStyle` changes.
    nonisolated static let surfaceStyleDidChange = Notification.Name("WholeSurfaceStyleDidChange")
    /// Light or dark (`AppearanceMode`), applied to the whole app at once (`apply()`).
    var mode: AppearanceMode {
        didSet {
            persist(mode.rawValue, forKey: "WholeAppearanceMode")
            apply()
        }
    }
    init() {
        motionStyle = MotionStyle(rawValue: UserDefaults.standard.string(forKey: "WholeMotionStyle") ?? "") ?? .full
        mode = AppearanceMode(rawValue: UserDefaults.standard.string(forKey: "WholeAppearanceMode") ?? "") ?? .system
        cornerStyle = CornerStyle(rawValue: UserDefaults.standard.string(forKey: "WholeCornerStyle") ?? "") ?? .squircle
        surfaceStyle = SurfaceStyle(rawValue: UserDefaults.standard.string(forKey: "WholeSurfaceStyle") ?? "") ?? .glass
    }
    /// Sets the app's appearance from `mode`: nil follows macOS. Called at launch and on each change.
    func apply() {
        NSApp.appearance =
            switch mode {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
    }
    var theme: WholeTheme { WholeTheme(cornerStyle: cornerStyle, surfaceStyle: surfaceStyle) }
    var corners: CornerMetrics { theme.corners }
}

extension EnvironmentValues {
    @Entry var wholeTheme = WholeTheme()
    /// The window grid's type scale (`WholeType.Scale`): 1 everywhere but in the window, which sets its grid's.
    @Entry var wholeTypeScale = WholeType.Scale()
}
private struct ObserveWholeAppearance: ViewModifier {
    func body(content: Content) -> some View {
        content.environment(\.wholeTheme, WholeAppearance.shared.theme)
    }
}
extension View {
    func observeWholeAppearance() -> some View { modifier(ObserveWholeAppearance()) }
    func wholeTheme(_ theme: WholeTheme) -> some View { environment(\.wholeTheme, theme) }
}
