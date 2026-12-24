import SwiftUI
import WholeKit

/// The surface role of a chrome or control element (`wholeSurface(_:in:active:)`): in Liquid Glass every active role
/// draws regular glass; in Classic each draws its solid fill (`WholeSurface`) with a hairline border.
enum SurfaceRole {
    /// A floating panel, popover preview, tip or toast: opaque window background with a hairline.
    case panel
    /// The window's floating bar (`WindowBar`): slightly stepped from the window background, with a hairline.
    case bar
    /// A card or wheel sitting on a panel or window: quiet surface fill with a hairline.
    case card
    /// A capsule, pill, segment or segmented-control track: subtle control fill with a hairline.
    case control
    /// A shortcut keycap: subtle chip fill with a hairline.
    case keycap
    /// A micro tile (CPU cores, memory blocks): quiet chip fill with a hairline.
    case micro

    var classicFill: Color {
        switch self {
        case .panel: WholeSurface.panel
        case .bar: WholeSurface.bar
        case .card: WholeSurface.card
        case .control: WholeSurface.control
        case .keycap: WholeSurface.keycap
        case .micro: WholeSurface.micro
        }
    }
}

private struct WholeSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.wholeTheme) private var theme
    let role: SurfaceRole
    let shape: S
    let active: Bool

    func body(content: Content) -> some View {
        switch theme.surfaceStyle {
        case .glass:
            content.glassEffect(active ? .regular : .identity, in: shape)
        case .classic:
            content
                .background {
                    shape.fill(role.classicFill).opacity(active ? 1 : 0)
                }
                .overlay {
                    shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth)
                        .opacity(active ? 1 : 0)
                }
        }
    }
}

extension View {
    /// Draws `role`'s surface in `shape` for the current `WholeTheme.surfaceStyle`: Liquid Glass in `.glass`, solid
    /// fill plus hairline in `.classic`, and nothing when `active` is false (a quiet control at rest).
    func wholeSurface(_ role: SurfaceRole, in shape: some InsettableShape, active: Bool = true) -> some View {
        modifier(WholeSurfaceModifier(role: role, shape: shape, active: active))
    }
}

/// Groups neighbouring glass controls so their Liquid Glass merges; in Classic, a plain passthrough.
struct WholeGlassContainer<Content: View>: View {
    @Environment(\.wholeTheme) private var theme
    let spacing: CGFloat
    @ViewBuilder var content: Content

    init(spacing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        switch theme.surfaceStyle {
        case .glass:
            GlassEffectContainer(spacing: spacing) { content }
        case .classic:
            content
        }
    }
}
