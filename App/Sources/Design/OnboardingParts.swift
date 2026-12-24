import AppKit
import SwiftUI

// The design system's onboarding parts: the app icon's tile, the page dots, the page transition, a permission's row, the app's tile the user drags into System Settings, and the guide card that holds it
// over Settings (docs/design/README.md, "Onboarding"). Built on Apple's controls with a
// little more character: our palette and type, filled pills, and motion that blurs as it moves.

/// The app icon on a page, in a rounded tile with a hairline and a soft shadow: a quiet
/// stage that makes the icon an object rather than a picture.
struct AppIconTile: View {
    @Environment(\.wholeTheme) private var theme
    let icon: NSImage

    static let size: CGFloat = 92
    static let iconSize: CGFloat = 68
    static let radius: CGFloat = 24

    var body: some View {
        let shape = theme.shape(.iconTile)
        Image(nsImage: icon)
            .resizable()
            .frame(width: Self.iconSize, height: Self.iconSize)
            .frame(width: Self.size, height: Self.size)
            .background(shape.fill(WholeFill.surface))
            .overlay(shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
            .shadow(color: WholeColors.shadow, radius: WholeMetrics.raisedShadowRadius, y: WholeMetrics.raisedShadowY)
            .accessibilityHidden(true)
    }
}

/// Where the user is in a few pages: a pill for the current page, a dot for each other, centered. The pill's width and
/// place move with the page (`WholeMotion.page`; they just switch under Reduce Motion).
struct PageDots: View {
    let count: Int
    let current: Int

    static let dot: CGFloat = 6
    static let currentWidth: CGFloat = 16
    static let gap: CGFloat = 6

    var body: some View {
        HStack(spacing: Self.gap) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? AnyShapeStyle(.primary) : AnyShapeStyle(WholeColors.track))
                    .frame(width: index == current ? Self.currentWidth : Self.dot, height: Self.dot)
            }
        }
        .wholeAnimation(WholeMotion.page, value: current)
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

/// How an onboarding page comes and goes: the old page fades out, blurring and shrinking a little,
/// while the new one comes in over it from the side the user is going to, sharpening as it settles, so the two overlap
/// for a moment. `WholeMotion.page` drives it; under Reduce Motion it's a plain cross-fade. The outgoing page doesn't
/// move sideways: SwiftUI keeps the transition it had when it was last drawn, which doesn't know the new direction.
struct PageTransition: ViewModifier {
    /// 0 for the page in place, 1 for one fully in or out.
    let amount: CGFloat
    /// +1 when coming in going forward, -1 going back, 0 for the outgoing page.
    let offset: CGFloat

    static let blur: CGFloat = 8
    static let scale: CGFloat = 0.97
    static let shift: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .opacity(1 - amount)
            .blur(radius: Self.blur * amount)
            .scaleEffect(1 - (1 - Self.scale) * amount)
            .offset(x: Self.shift * offset * amount)
    }
}

extension AnyTransition {
    /// The onboarding's page transition, for a move in `direction` (+1 forward, -1 back).
    static func onboardingPage(direction: Int, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let sign = CGFloat(direction >= 0 ? 1 : -1)
        return .asymmetric(
            insertion: .modifier(
                active: PageTransition(amount: 1, offset: sign), identity: PageTransition(amount: 0, offset: sign)),
            removal: .modifier(
                active: PageTransition(amount: 1, offset: 0), identity: PageTransition(amount: 0, offset: 0)))
    }
}

/// A permission Whole asks for, as System Settings lists one: a `SettingRow` (a quiet box, its symbol in the box's
/// symbol column, centered on the text, its name in the title style, a hint under it in caption), with on the right
/// Allow… (a secondary capsule, the banner's action), or a green "✓ Allowed" once it's on. The hint is the
/// warning's text step while there's something to do, secondary otherwise.
struct PermissionRow: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    enum Hint: Equatable {
        /// Something to do: in the warning's text step.
        case action(String)
        /// A plain line, secondary.
        case note(String)
        /// A failed read or action: the error text step.
        case error(String)
        /// Still finding out (`Checking…`): secondary, as every transient state.
        case pending(String)
    }

    let symbol: String
    let title: String
    let hint: Hint
    let granted: Bool
    let allow: () -> Void

    var body: some View {
        SettingRow(symbol: symbol, title: title) {
            ZStack(alignment: .leading) {
                hintText
                    .id(granted)
                    .transition(grantTransition)
            }
        } action: {
            ZStack(alignment: .trailing) {
                if granted {
                    Label("Allowed", systemImage: "checkmark")
                        .font(typeScale.strong)
                        .foregroundStyle(WholeColors.granted)
                        .transition(grantTransition)
                } else {
                    Button("Allow…", action: allow).buttonStyle(.capsule(.secondary))
                        .transition(grantTransition)
                }
            }
        }
    }

    /// Hint and action answer the same grant event, with one fade and no layout spring or delayed callback.
    private var grantTransition: AnyTransition {
        .opacity.animation(ReduceMotion.animation(WholeMotion.swap, reduceMotion))
    }

    @ViewBuilder private var hintText: some View {
        switch hint {
        case .action(let text): Text(text).foregroundStyle(WholeColors.warningText)
        case .error(let text): Text(text).foregroundStyle(WholeColors.errorText)
        case .note(let text), .pending(let text): Text(text).foregroundStyle(.secondary)
        }
    }
}

/// A setting, or a permission (`PermissionRow`), in a quiet box (`quietBox()`), laid out as a `Banner`: its symbol,
/// secondary, in the headline size in the box's symbol column, centered on the text; its name in the title style over
/// a caption line (`detail`, which sets its own ink: secondary, or the warning's text step for something to do); and
/// its action on the right, only when there's one to take. Used by the onboarding and the window's Settings page.
struct SettingRow<Detail: View, Action: View>: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let symbol: String
    let title: String
    @ViewBuilder var detail: Detail
    @ViewBuilder var action: Action

    @Environment(\.inSettingsCard) private var inCard
    @Environment(\.inPlainRows) private var plain

    var body: some View {
        let row = HStack(spacing: 0) {
            HStack(spacing: WholeMetrics.boxGap) {
                // In a Settings card the group's title already says what the rows are about: text only, as
                // System Settings sets its own.
                if !inCard {
                    Image(systemName: symbol)
                        .font(typeScale.headline)
                        .foregroundStyle(.secondary)
                        .frame(width: WholeMetrics.boxSymbol)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                    Text(title).font(typeScale.title)
                    detail.font(typeScale.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: WholeMetrics.boxGap)
            action
        }
        Group {
            if plain {
                row.padding(.vertical, SettingsGrid.plainRowVertical)
            } else if inCard {
                row
                    .padding(.horizontal, typeScale.scaled(WholeMetrics.windowCardInset))
                    .padding(.vertical, typeScale.scaled(SettingsGrid.rowVertical))
            } else {
                row.quietBox()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Settings' card (docs/design/README.md, "Settings"): its rows in one quiet box, split by hairlines inset to the
/// rows' text, as System Settings groups its own. The rows (`SettingRow`) drop their own box and symbol
/// inside it.
struct SettingsCard<Content: View>: View {
    @Environment(\.isLayout) private var isLayout
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var typeScale
    @ViewBuilder var content: Content

    var body: some View {
        let shape = theme.shape(.card)
        Group(subviews: content) { rows in
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(WholeColors.hairline)
                            .frame(height: WholeMetrics.hairlineWidth)
                            .padding(.horizontal, typeScale.scaled(WholeMetrics.windowCardInset))
                    }
                    row
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.inSettingsCard, true)
        .background {
            shape.fill(WholeFill.surface)
                .overlay(
                    shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth)
                        .opacity(isLayout ? 0 : 1))
        }
    }
}

/// The onboarding's rows (`SettingRow`): on the page itself, split by hairlines, each with its symbol and no box.
struct PlainRows<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Group(subviews: content) { rows in
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(WholeColors.hairline).frame(height: WholeMetrics.hairlineWidth)
                    }
                    row
                }
            }
        }
        .environment(\.inPlainRows, true)
    }
}

extension EnvironmentValues {
    /// Inside `PlainRows`: a `SettingRow` drops its box.
    @Entry var inPlainRows = false
    /// Inside a `SettingsCard`: a `SettingRow` drops its box and symbol.
    @Entry var inSettingsCard = false
}

/// The app as System Settings will list it, as something to pick up: its icon and its name on an opaque tile
/// (`WholeColors.tile`) with a hairline, the open hand's job made visible. Drawn the same in the guide, in flight and as
/// the drag image, so the three read as one object. Draws no state of its own: the guide's `DragTileView` handles the
/// pointer.
struct AppTile: View {
    @Environment(\.wholeTheme) private var theme
    let icon: NSImage
    let name: String

    static let height: CGFloat = 48
    static let iconSize: CGFloat = 32

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: Self.iconSize, height: Self.iconSize)
            Text(name).font(WholeType.title).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "hand.draw")
                .font(WholeType.body)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, WholeMetrics.rowPadding)
        .frame(height: Self.height)
        .background {
            let shape = theme.shape(.card)
            shape.fill(WholeColors.tile)
                .overlay(shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }
}

/// The card the System Settings guide shows over Settings: an arrow up to the list and what to do, a close button,
/// and the tile to drag (`tile`, the guide's `DragTileView`; an `AppTile` in the Gallery). The tile sits
/// `WholeMetrics.edgeInset` from the card's sides, so its corners are concentric with the card's; its icon lines up
/// with the text above.
struct GuideCard<Tile: View>: View {
    let instruction: String
    let close: () -> Void
    @ViewBuilder let tile: Tile

    static var width: CGFloat { 480 }
    /// The narrowest it gets over a small Settings window; narrower, it goes outside the window.
    static var minimumWidth: CGFloat { 340 }
    static var radius: CGFloat { WholeMetrics.panelRadius }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(instruction).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button(action: close) {
                    Image(systemName: "xmark").font(WholeType.strong)
                }
                .buttonStyle(.capsule(.quiet, iconOnly: true))
                .accessibilityLabel("Close")
                .help("Close")  // design-lint: allow (an icon-only button's label)
            }
            .font(WholeType.title)
            .padding(.horizontal, WholeMetrics.inset - WholeMetrics.edgeInset)
            tile.frame(height: AppTile.height)
        }
        .padding(.top, WholeMetrics.headerPadding)
        .padding([.horizontal, .bottom], WholeMetrics.edgeInset)
    }
}
