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

extension AnyTransition {
    /// The onboarding's page change, for a move in `direction` (+1 forward, -1 back): the old page fades out, then the
    /// new one fades in, a few points into place from that side. The two are never readable at once.
    static func onboardingPage(direction: Int, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion, !WholeMotion.isReduced else { return .opacity }
        let shift = direction >= 0 ? WholeMotion.pageShift : -WholeMotion.pageShift
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: shift)).animation(WholeMotion.pageIn),
            removal: .opacity.animation(WholeMotion.pageOut))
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

    /// Hint and action answer the same grant event together, the old words gone before the new ones come, with no
    /// layout spring or delayed callback.
    private var grantTransition: AnyTransition { reduceMotion ? .identity : WholeMotion.handOver }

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
    @Environment(\.inOnboardingCard) private var onboarding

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
            if inCard || onboarding {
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

extension EnvironmentValues {
    /// In a card of the onboarding (`OnboardingCards`), whose headline already says what a permission is for: a
    /// `SettingRow` drops its box and keeps its symbol, and its hint is a few words.
    @Entry var inOnboardingCard = false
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
    /// What to do with it in Settings' list.
    var hint = Hint.drag

    enum Hint {
        case drag, turnOn
        /// It's already there.
        case none
    }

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
            switch hint {
            case .drag:
                Image(systemName: "hand.draw")
                    .font(WholeType.body)
                    .foregroundStyle(.tertiary)
            case .turnOn: SwitchHint()
            case .none: EmptyView()
            }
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

/// A switch that keeps turning on by itself: what to look for in Settings' list, and what to do there.
/// Drawn, not a `Toggle`: the guide's panel is never key, and macOS draws a switch in such a window gray.
private struct SwitchHint: View {
    @State private var on = false

    private static let size = CGSize(width: 32, height: 18)
    private static let edge: CGFloat = 2

    var body: some View {
        Capsule().fill(on ? WholeColors.choiceRing : WholeColors.track)
            .overlay(alignment: on ? .trailing : .leading) {
                Capsule().fill(.white).frame(width: Self.size.width * 0.6).padding(Self.edge)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .task {
                if WholeMotion.isReduced { return on = true }
                while (try? await Task.sleep(for: on ? WholeMotion.switchHintOn : WholeMotion.switchHintOff)) != nil {
                    withAnimation(WholeMotion.page) { on.toggle() }
                }
            }
    }
}

/// Around a switch in System Settings (`SettingsSwitchRing`): a ring that lands on it, and another that keeps leaving
/// it. Still under Reduce Motion.
struct SwitchRing: View {
    @State private var landed = false
    @State private var pulsing = false

    /// Room around the switch for the ring and its pulse.
    static let margin: CGFloat = 34
    private static let gap: CGFloat = 7
    private static let width: CGFloat = 3
    private static let reach: CGFloat = 16

    var body: some View {
        ZStack {
            Capsule().strokeBorder(WholeColors.choiceRing, lineWidth: Self.width)
                .padding(Self.margin - Self.gap - Self.width - (pulsing ? Self.reach : 0))
                .opacity(pulsing || WholeMotion.isReduced ? 0 : 0.7)
            Capsule().strokeBorder(WholeColors.choiceRing, lineWidth: Self.width)
                .padding(Self.margin - Self.gap - Self.width - (landed ? 0 : Self.reach))
                .opacity(landed ? 1 : 0)
        }
        .onAppear {
            withAnimation(WholeMotion.isReduced ? nil : WholeMotion.ringLand) { landed = true }
            if !WholeMotion.isReduced { withAnimation(WholeMotion.ringPulse) { pulsing = true } }
        }
        .accessibilityHidden(true)
    }
}

/// The card the System Settings guide shows over Settings: an arrow to the list and what to do, a close button,
/// and the tile to drag (`tile`, the guide's `DragTileView`; an `AppTile` in the Gallery). The tile sits
/// `WholeMetrics.edgeInset` from the card's sides, so its corners are concentric with the card's; its icon lines up
/// with the text above.
struct GuideCard<Tile: View>: View {
    let instruction: String
    /// A second, quieter line: what comes next.
    var detail: String?
    let close: () -> Void
    @ViewBuilder let tile: Tile

    static var width: CGFloat { 480 }
    /// The narrowest it gets over a small Settings window; narrower, it goes outside the window.
    static var minimumWidth: CGFloat { 340 }
    static var radius: CGFloat { WholeMetrics.panelRadius }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up").foregroundStyle(.secondary).accessibilityHidden(
                    true)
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
            if let detail {
                Text(detail).font(WholeType.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, WholeMetrics.inset - WholeMetrics.edgeInset)
                    .padding(.bottom, 4)
            }
            tile.frame(height: AppTile.height)
        }
        .padding(.top, WholeMetrics.headerPadding)
        .padding([.horizontal, .bottom], WholeMetrics.edgeInset)
    }
}
