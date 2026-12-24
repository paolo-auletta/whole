import SwiftUI
import WholeKit

/// Settings' appearance choices (docs/design/README.md, "Settings"), as System Settings shows its own: a row of
/// tiles sharing the card's width, one height everywhere, each a small picture of that choice centered on a blue
/// wallpaper (`AppearanceWallpaper`) with its name under it; the chosen one ringed.
struct AppearanceTiles<Choice: Identifiable & Hashable, Preview: View>: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let choices: [Choice]
    let selection: Choice
    let title: (Choice) -> String
    let select: (Choice) -> Void
    @ViewBuilder var preview: (Choice) -> Preview

    var body: some View {
        HStack(alignment: .top, spacing: typeScale.scaled(AppearanceGrid.gap)) {
            ForEach(choices) { choice in
                AppearanceTile(title: title(choice), selected: choice == selection, select: { select(choice) }) {
                    preview(choice)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// One choice: its tile (the picture on its wallpaper, in the card's corners, no border) over its name. The chosen tile has the
/// system's choice ring around it, a gap out from its edge, concentric with it (`WholeColors.choiceRing`), and its
/// name in the primary ink and a heavier weight, as System Settings marks its appearance choices; the others' names
/// are secondary, and under the pointer a tile has a hairline ring. A click doesn't darken it. A button, so it takes
/// the keyboard's focus (its own ring) and Space.
private struct AppearanceTile<Preview: View>: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var typeScale
    @State private var hovered = false
    let title: String
    let selected: Bool
    let select: () -> Void
    @ViewBuilder var preview: Preview

    var body: some View {
        let shape = theme.shape(.card)
        let ring = shape.inset(by: -AppearanceGrid.ringGap - AppearanceGrid.ring)
        Button(action: select) {
            VStack(spacing: typeScale.scaled(AppearanceGrid.labelGap)) {
                // The wallpaper fills the tile's width; the picture on it keeps its size, centered.
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: typeScale.scaled(AppearanceGrid.tileHeight))
                    .clipShape(shape)
                    .overlay {
                        if selected {
                            ring.strokeBorder(WholeColors.choiceRing, lineWidth: AppearanceGrid.ring)
                        } else if hovered {
                            ring.strokeBorder(WholeColors.hairline, lineWidth: AppearanceGrid.ring)
                        }
                    }
                    .focusRing(shape)
                Text(title)
                    .font(selected ? typeScale.strong : AppearanceGrid.tileLabel(typeScale))
                    .foregroundStyle(WholeInk.quiet(selected: selected))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.still)
        .pointerOver { hovered = $0 }
        .wholeAnimation(WholeMotion.hover, value: hovered)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A card of picture tiles (docs/design/README.md, "Settings", "Add-ons"): an optional title inside, in the label
/// style, over its tiles, both on one line inside the card. The card is a quiet box (surface fill, hairline, card
/// corners), as `SettingsCard`, with the same room inside (`windowCardInset`), which leaves an appearance tile's ring
/// clear of its edges.
struct AppearanceCard<Content: View>: View {
    @Environment(\.isLayout) private var isLayout
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var typeScale
    let title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let shape = theme.shape(.card)
        VStack(alignment: .leading, spacing: typeScale.scaled(AppearanceGrid.titleGap)) {
            if let title {
                Text(title).font(typeScale.label).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(.horizontal, typeScale.scaled(WholeMetrics.windowCardInset))
        .padding(.top, typeScale.scaled(AppearanceGrid.cardTop))
        .padding(.bottom, typeScale.scaled(AppearanceGrid.cardBottom))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            shape.fill(WholeFill.surface)
                .overlay(
                    shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth)
                        .opacity(isLayout ? 0 : 1))
        }
    }
}

/// The three appearance choices, a card each with its title inside: what changes the whole window across the column,
/// then what changes the components' look, side by side. Settings and the onboarding share it.
struct AppearanceCards: View {
    var body: some View {
        VStack(spacing: AppearanceGrid.gap) {
            AppearanceCard("Color Scheme") { AppearanceModePicker() }
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: AppearanceGrid.gap) {
                AppearanceCard("Corners") { CornerAppearancePicker() }
                AppearanceCard("Surface") { SurfaceAppearancePicker() }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Light, dark or the system's (`AppearanceMode`): a small window on the wallpaper, System's split on the diagonal.
struct AppearanceModePicker: View {
    var body: some View {
        AppearanceTiles(
            choices: AppearanceMode.allCases, selection: WholeAppearance.shared.mode, title: \.title,
            select: { WholeAppearance.shared.mode = $0 }
        ) { mode in
            ZStack {
                AppearanceWallpaper()
                switch mode {
                case .light: MiniWindow().environment(\.colorScheme, .light)
                case .dark: MiniWindow().environment(\.colorScheme, .dark)
                case .system:
                    MiniWindow().environment(\.colorScheme, .light)
                        .overlay {
                            MiniWindow().environment(\.colorScheme, .dark).mask {
                                DiagonalHalf(lean: AppearanceGrid.diagonalLean)
                            }
                        }
                }
            }
        }
    }
}

/// The corner styles (`CornerStyle`): a small card with a button on the wallpaper, in that style's corners.
struct CornerAppearancePicker: View {
    var body: some View {
        AppearanceTiles(
            choices: CornerStyle.allCases, selection: WholeAppearance.shared.cornerStyle, title: \.title,
            select: { WholeAppearance.shared.cornerStyle = $0 }
        ) { style in
            ZStack {
                AppearanceWallpaper()
                MiniCard().wholeTheme(WholeTheme(cornerStyle: style))
            }
        }
    }
}

/// The surface styles (`SurfaceStyle`): one disc on the wallpaper, drawn by the app's own surface in that style
/// (`wholeSurface(.panel, in:)`): real Liquid Glass bending the wallpaper behind it, or Classic's solid fill.
struct SurfaceAppearancePicker: View {
    var body: some View {
        AppearanceTiles(
            choices: SurfaceStyle.allCases, selection: WholeAppearance.shared.surfaceStyle, title: \.title,
            select: { WholeAppearance.shared.surfaceStyle = $0 }
        ) { style in
            ZStack {
                AppearanceWallpaper()
                Color.clear
                    .frame(width: AppearanceGrid.disc, height: AppearanceGrid.disc)
                    .wholeSurface(.panel, in: Circle())
                    .wholeTheme(WholeTheme(surfaceStyle: style))
            }
        }
    }
}

/// The tiles' wallpaper: a blue in the manner of macOS's own, as System Settings pictures its appearance
/// choices: a royal blue, top to bottom, with broad curved bands of sky, deep and pale blue sweeping up from the bottom
/// left; a step deeper in dark.
struct AppearanceWallpaper: View {
    @Environment(\.colorScheme) private var scheme

    private typealias Grid = AppearanceGrid

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: Grid.wallpaper(scheme), startPoint: .top, endPoint: .bottom)
                // Curved bands: discs centered off the corners, each edge one band's curve.
                ForEach(Grid.bands.indices, id: \.self) { index in
                    let band = Grid.bands[index]
                    Circle()
                        .fill(band.color.opacity(band.opacity))
                        .frame(width: size.width * band.diameter, height: size.width * band.diameter)
                        .position(x: size.width * band.center.x, y: size.height * band.center.y)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        // Clip the interaction region too. Disabling hit testing here can leave a hole
        // in the parent button where macOS resolves the window underneath instead.
        .contentShape(Rectangle())
    }
}

/// A window in miniature: the traffic lights over a wide panel and two below, in the
/// environment's color scheme.
private struct MiniWindow: View {
    @Environment(\.colorScheme) private var scheme

    private typealias Grid = AppearanceGrid

    var body: some View {
        let dark = scheme == .dark
        let panel = RoundedRectangle(cornerRadius: Grid.panelRadius, style: .continuous)
        VStack(alignment: .leading, spacing: Grid.windowGap) {
            HStack(spacing: Grid.lightGap) {
                ForEach(Grid.lights.indices, id: \.self) { index in
                    Circle().fill(Grid.lights[index]).frame(width: Grid.light, height: Grid.light)
                }
            }
            panel.fill(Grid.panelFill(dark: dark))
                .overlay(panel.strokeBorder(Grid.panelStroke(dark: dark), lineWidth: WholeMetrics.hairlineWidth))
            HStack(spacing: Grid.windowGap) {
                ForEach(0..<2, id: \.self) { _ in
                    panel.fill(Grid.panelFill(dark: dark))
                        .overlay(
                            panel.strokeBorder(Grid.panelStroke(dark: dark), lineWidth: WholeMetrics.hairlineWidth))
                }
            }
        }
        .padding(Grid.windowPadding)
        .frame(width: Grid.window.width, height: Grid.window.height)
        .background {
            RoundedRectangle(cornerRadius: Grid.windowRadius, style: .continuous)
                .fill(Grid.windowFill(dark: dark))
                .overlay(
                    RoundedRectangle(cornerRadius: Grid.windowRadius, style: .continuous)
                        .strokeBorder(Grid.panelStroke(dark: dark), lineWidth: WholeMetrics.hairlineWidth)
                )
                .shadow(color: .black.opacity(Grid.shadow), radius: Grid.shadowRadius, y: 1)
        }
    }
}

/// The lower right half of a rectangle, cut on the diagonal from its top right to its bottom left: System's dark half.
nonisolated private struct DiagonalHalf: Shape {
    /// How far the diagonal leans from upright, as a share of the width at each end.
    let lean: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX + rect.width * lean, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX - rect.width * lean, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// A small card with a title, a line and a button, in the theme's corners: the card in the panel's, the button in a
/// control's (a capsule in Squircle).
private struct MiniCard: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    private typealias Grid = AppearanceGrid

    private func shape(_ role: WholeCornerRole) -> WholeShape {
        let real = theme.shape(role)
        return WholeShape(radius: real.radius * Grid.cornerScale(theme.cornerStyle), capsule: real.capsule)
    }

    var body: some View {
        let dark = scheme == .dark
        let ink: Color = dark ? .white : .black
        VStack(alignment: .leading, spacing: Grid.cardLineGap) {
            Capsule().fill(ink.opacity(Grid.titleInk)).frame(width: Grid.cardTitle, height: Grid.cardLine)
            Capsule().fill(ink.opacity(Grid.lineInk)).frame(width: Grid.cardText, height: Grid.cardLine)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                shape(.control).fill(ink.opacity(Grid.buttonInk))
                    .frame(width: Grid.cardButton.width, height: Grid.cardButton.height)
            }
        }
        .padding(Grid.cardPadding)
        .frame(width: Grid.window.width, height: Grid.window.height)
        .background {
            shape(.panel).fill(Grid.windowFill(dark: dark))
                .overlay(
                    shape(.panel).strokeBorder(Grid.panelStroke(dark: dark), lineWidth: WholeMetrics.hairlineWidth)
                )
                .shadow(color: .black.opacity(Grid.shadow), radius: Grid.shadowRadius, y: 1)
        }
    }
}

/// The app-wide motion preference as one switch: on is `MotionStyle.reduced`. Also in the Gallery.
struct ReduceMotionRow: View {
    var body: some View {
        SettingRow(symbol: "figure.walk.motion", title: "Reduce Motion") {
            Text(
                "Shorter animations, and readings update without animating. Whole also follows Reduce Motion in macOS."
            )
            .foregroundStyle(.secondary)
        } action: {
            Toggle(
                "Reduce Motion",
                isOn: Binding(
                    get: { WholeAppearance.shared.motionStyle == .reduced },
                    set: { WholeAppearance.shared.motionStyle = $0 ? .reduced : .full }
                )
            )
            .toggleStyle(.switch)
            .clickPointer()
            .controlSize(.small)
            .labelsHidden()
            .focusRing(Capsule())
        }
    }
}
