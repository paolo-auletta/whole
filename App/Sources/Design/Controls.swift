import SwiftUI
import WholeKit

// The design system's controls: keycaps, a button that shows its shortcut, the window's capsule buttons, the popover's
// pill button, the inline button and the still style. The capsule family (capsules, pills, keycaps) is built from
// Liquid Glass (`ControlGlass`), so it reads as native next to the glass panels, on glass or on a window's background
// alike (glass on glass is allowed for controls); the inline button and `.still` draw only the text color's fills.
//
// Which to use (docs/design/README.md, "Design system"):
// - In a window, every action is a `.capsule`: `.primary` leads on, `.secondary` is any other action, `.quiet` is the
//   one you can skip (Skip for Now) or a symbol alone (a close ×).
// - In the popover, an action is a `ShortcutButton` (a footer's, with its keycaps) or a `.pill` (a card's small action).
// - Inside a line of text (the breadcrumbs), a link or a symbol is `.inline`: no capsule, the row's corners.
// - What opens a drawer or a row in place (a gauge card, the disk section, a list row) is `.still`.
//
// One state ladder for all of them (`WholeFill.clear`, and `contrast` for a primary capsule): rest, hover (held looks
// the same: a click never darkens anything), selected, and one disabled look: the label in `WholeInk.disabled`
// (secondary, still readable) on the ladder's disabled fill (none: a capsule's glass alone), with no hover. On glass,
// the ladder's fill draws over the glass, never glass's own interactive response, so nothing scales under Reduce
// Motion. Every style sets the pointing hand (`clickPointer()`).

/// The keyboard focus ring Whole draws on a control (docs/design/README.md, "Design system"): `WholeColors.focus` (neutral
/// and quiet, never the accent color), `WholeMetrics.focusRingWidth` wide, `focusRingGap` outside the control's shape,
/// as around the disk bar, only while the control has the keyboard's focus (Tab, with Keyboard navigation on). The
/// system's own ring (the accent color) is turned off at each window's root (`focusEffectDisabled()`), so this is the
/// only one. It reads the nearest focusable ancestor's focus: the button the style draws.
private struct FocusRing<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                shape.inset(by: -WholeMetrics.focusRingGap)
                    .strokeBorder(WholeColors.focus, lineWidth: WholeMetrics.focusRingWidth)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// Draws Whole's keyboard focus ring around `shape` while this control has the keyboard's focus (`FocusRing`).
    func focusRing(_ shape: some InsettableShape) -> some View {
        modifier(FocusRing(shape: shape))
    }
}

/// A key on a keyboard shortcut hint: `⌘`, `Q`.
struct Keycap: View {
    @Environment(\.wholeTheme) private var theme
    let keys: [String]
    init(_ key: String) { self.init([key]) }
    init(_ keys: [String]) { self.keys = keys }
    static let size: CGFloat = 20
    static let innerGap: CGFloat = 2.5
    static let horizontalPadding: CGFloat = 6
    var body: some View {
        let single = keys.count == 1 && (keys.first?.count ?? 0) <= 1
        HStack(spacing: Self.innerGap) {
            ForEach(Array(keys.enumerated()), id: \.offset) { Text($0.element) }
        }
        .font(WholeType.unit)
        .padding(.horizontal, single ? 0 : Self.horizontalPadding)
        .frame(minWidth: single ? Self.size : nil, minHeight: Self.size)
        .controlGlass(theme.shape(.keycap), role: .keycap, fill: .clear)
    }
}

/// The recorder's label, also shown at the same size in the Quick Capture card.
struct ShortcutKeys: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: WholeMetrics.lineGap * 2) {
            ForEach(Array(keys.enumerated()), id: \.offset) { Text($0.element).font(WholeType.unit) }
        }
        .fixedSize()
    }
}

/// A read-only shortcut. The card remains the only target behind it.
struct CardShortcut: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var scale
    let keys: [String]

    var body: some View {
        let shape = theme.shape(.control)
        let height = scale.scaled(CapsuleButtonStyle.height)
        let insets = PillInsets(height: height, shape: shape, padding: scale.scaled(CapsuleButtonStyle.padding))
        ShortcutKeys(keys: keys)
            .padding(.horizontal, insets.inset(.text))
            .frame(height: height)
            .controlGlass(shape, fill: .clear)
    }
}

/// The surface a capsule-family control is built from (`controlGlass`): Liquid Glass or Classic fill+hairline in the
/// control's shape (`wholeSurface`), or clear for a quiet control at rest, with the state ladder's fill drawn over it
/// through `HighlightFill`. Coming and going fades with `WholeMotion.hover` (not under Reduce Motion).
private struct ControlGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let role: SurfaceRole
    let glass: Bool
    let fill: Color

    func body(content: Content) -> some View {
        content
            .background(HighlightFill(shape, fill: fill))
            .wholeSurface(role, in: shape, active: glass)
            .wholeAnimation(WholeMotion.hover, value: glass)
    }
}

extension View {
    /// Builds this control on its surface in `shape` (`ControlGlass`), with the ladder's `fill` over it; `glass`
    /// false leaves it clear (a quiet control at rest).
    fileprivate func controlGlass(
        _ shape: some InsettableShape, role: SurfaceRole = .control, glass: Bool = true, fill: Color
    ) -> some View {
        modifier(ControlGlass(shape: shape, role: role, glass: glass, fill: fill))
    }
}

/// An action with its shortcut shown as keycaps after its name, in the label style: `Open Whole ⌘ ↩`, highlighted with
/// a rounded fill on hover. A popover footer's primary action is one of these; in a window, actions are capsules
/// (`CapsuleButtonStyle`, docs/design/README.md, "Design system"). The Network section's test line is set as a footer
/// and has one too (**Test speed ⌘ R**). VoiceOver reads only the name; the shortcut is announced on its own.
/// `shortcutEnabled` false disables the shortcut and hides its keycaps (for example while a stopped speed test's
/// process is exiting): the name alone stays.
struct ShortcutButton: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let title: String
    let shortcut: KeyboardShortcut
    var shortcutEnabled = true
    /// Set false when an ancestor (such as `PopoverView`) binds the shortcut globally so the keycaps still show without
    /// registering a duplicate shortcut handler.
    var bindsShortcut = true
    let action: () -> Void

    init(
        _ title: String, shortcut: KeyboardShortcut, shortcutEnabled: Bool = true, bindsShortcut: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.shortcut = shortcut
        self.shortcutEnabled = shortcutEnabled
        self.bindsShortcut = bindsShortcut
        self.action = action
    }

    /// In a picture of the panel the keycaps show and the keys do nothing.
    @Environment(\.isPanelPicture) private var isPicture

    /// Between the name and its keycaps, and between two keycaps.
    static let keyGap: CGFloat = 6

    var body: some View {
        Button(action: action) {
            HStack(spacing: Self.keyGap) {
                Text(title)
                if shortcutEnabled {
                    Keycap(Self.keys(shortcut))
                }
            }
            .font(typeScale.label)
        }
        .buttonStyle(ShortcutButtonStyle())
        .keyboardShortcut(shortcutEnabled && bindsShortcut && !isPicture ? shortcut : nil)
        .accessibilityLabel(title)
    }

    /// The keycaps for a shortcut, modifiers first in the order macOS prints them: `⌃ ⌥ ⇧ ⌘`, then the key.
    static func keys(_ shortcut: KeyboardShortcut) -> [String] {
        let modifiers: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let key: String =
            switch shortcut.key {
            case .escape: "esc"
            case .return: "↩"
            case .delete, .backspace: "⌫"
            case .tab: "⇥"
            case .space: "Space"
            default: String(shortcut.key.character).uppercased()
            }
        return modifiers.filter { shortcut.modifiers.contains($0.0) }.map(\.1) + [key]
    }
}

extension EnvironmentValues {
    /// Inside a picture of the menu bar panel (the onboarding's), which takes no keys.
    @Entry var isPanelPicture = false
}

extension KeyEquivalent {
    /// The ⌫ key as it really types. `.delete` is another character, and a button with it never fires.
    static let backspace = KeyEquivalent("\u{7F}")
}

/// A shortcut button's highlight: a rounded fill around it on the clear ladder (`WholeFill.clear`), drawn into the
/// padding around the label (`WholeMetrics.shortcutPadding`) so the button takes no more room than its text and
/// keycaps. Its corners are concentric with the panel's when it sits `WholeMetrics.edgeInset` from the panel's corner,
/// as the footer puts it, and the last keycap sits evenly inside it, with corners concentric with its own.
private struct ShortcutButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Highlighted(configuration: configuration).clickPointer()
    }

    private struct Highlighted: View {
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.wholeTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = theme.shape(.control)
            let padding = WholeMetrics.shortcutPadding
            let state = WholeFill.State(hovered: hovered, pressed: configuration.isPressed, enabled: isEnabled)
            configuration.label
                .foregroundStyle(WholeInk.label(enabled: isEnabled))
                .padding(padding)
                .background(HighlightFill(shape, fill: WholeFill.clear(state)))
                .focusRing(shape)
                .contentShape(shape)
                // Over the highlight, not only the label.
                .pointerOver { hovered = $0 }
                .padding(
                    EdgeInsets(
                        top: -padding.top, leading: -padding.leading, bottom: -padding.bottom,
                        trailing: -padding.trailing)
                )
        }
    }
}

/// Whole's action buttons in a window, the onboarding's and the main window's alike (docs/design/README.md, "Design
/// system"): 28 pt capsules in the emphasis style (the body size, medium), so every action lines up at one height.
/// They're all Liquid Glass capsules (`controlGlass`). `primary` is the glass filled in the text color, with its
/// label in the window's (`WholeFill.contrast`, `WholeColors.onContrast`), and leads on with a trailing arrow when
/// `leadsOn` (Get Started, Continue; Scan Macintosh HD has none, it acts in place); `secondary` is the glass alone
/// (Back, Allow…, Stop, Rescan, Reveal in Finder); `quiet` is clear until the pointer is over it, then glass (Skip for Now, a close ×);
/// `destructive` is red words on a red wash, for what a dialog can't take back (Give Access). Hover and press
/// are the clear ladder's fills over the glass, drawn through `HighlightFill`. Disabled, every kind is the same: the
/// glass alone and `WholeInk.disabled`, never a faded pill. A label may be a symbol alone (a menu's chevron, a close
/// ×): `iconOnly` makes it a circle the capsule's height. Adjacent capsules that make one control sit in a
/// `GlassEffectContainer`, so their glass merges. The popover keeps its keycap `ShortcutButton`s and `.pill`.
struct CapsuleButtonStyle: ButtonStyle {
    enum Kind {
        case primary, secondary, quiet
        /// What can't be taken back, in a dialog: red words on a red wash, as macOS's alerts.
        case destructive
    }

    let kind: Kind
    var leadsOn = false
    /// A symbol alone: a circle `height` wide instead of a padded capsule.
    var iconOnly = false
    /// In the window's bar, its items' height, at its own size whatever the page's scale.
    var barItem = false

    static let height: CGFloat = 28
    static let padding: CGFloat = 12
    /// The trailing arrow's box.
    static let arrow: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        Pill(kind: kind, leadsOn: leadsOn, iconOnly: iconOnly, barItem: barItem, configuration: configuration)
            .clickPointer()
    }

    private struct Pill: View {
        let kind: Kind
        let leadsOn: Bool
        let iconOnly: Bool
        let barItem: Bool
        let configuration: Configuration

        @State private var hovered = false
        @Environment(\.wholeTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        /// The window grid's scale: a page's capsules grow with its text (1 outside the window).
        @Environment(\.wholeTypeScale) private var pageScale
        private var typeScale: WholeType.Scale { barItem ? .init() : pageScale }

        var body: some View {
            let height = barItem ? WholeMetrics.barItem : typeScale.scaled(CapsuleButtonStyle.height)
            let arrow = typeScale.scaled(CapsuleButtonStyle.arrow)
            let insets = PillInsets(
                height: height, shape: theme.shape(.control), padding: typeScale.scaled(CapsuleButtonStyle.padding))
            HStack(spacing: insets.gap(beside: arrow)) {
                configuration.label
                if leadsOn { PillSymbol(name: "arrow.right", side: arrow) }
            }
            .font(typeScale.emphasis)
            .lineLimit(1)
            .foregroundStyle(ink)
            .padding(.leading, iconOnly ? 0 : insets.inset(.text))
            .padding(.trailing, iconOnly ? 0 : insets.inset(leadsOn ? .icon(arrow) : .text))
            .frame(minWidth: iconOnly ? height : nil)
            .frame(height: height)
            .controlGlass(theme.shape(.control), glass: glass, fill: fill)
            .focusRing(theme.shape(.control))
            .contentShape(theme.shape(.control))
            .pointerOver { hovered = $0 && isEnabled }
            // A disabled control may never get its hover end: drop the hover as it turns disabled.
            .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
        }

        private var state: WholeFill.State {
            WholeFill.State(hovered: hovered, pressed: configuration.isPressed, enabled: isEnabled)
        }

        private var ink: AnyShapeStyle {
            guard isEnabled else { return AnyShapeStyle(WholeInk.disabled) }
            return switch kind {
            case .primary: AnyShapeStyle(WholeColors.onContrast)
            case .destructive: AnyShapeStyle(WholeColors.criticalText)
            case .secondary, .quiet: AnyShapeStyle(.primary)
            }
        }

        /// A quiet capsule shows its glass only under the pointer, held, or disabled (a control that's off).
        private var glass: Bool {
            kind != .quiet || !isEnabled || hovered || configuration.isPressed
        }

        /// The ladder's fill over the glass: the contrast fill for an enabled primary, the clear ladder's hover and
        /// press for the others, and none when disabled (the glass alone).
        private var fill: Color {
            switch kind {
            case .primary: WholeFill.contrast(state)
            case .destructive: WholeFill.destructive(state)
            case .secondary, .quiet: WholeFill.clear(state)
            }
        }
    }
}

extension View {
    /// A glint of light that now and then runs round a button, just outside it, for the one action a page wants noticed.
    /// Off in reduced motion, and nothing redraws between laps. `active`: false while it can't be seen.
    func shimmer(active: Bool, bar: Bool = false, once: Bool = false) -> some View {
        modifier(Shimmer(active: active, bar: bar, once: once))
    }
}

private struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false
    let active: Bool
    let bar: Bool
    let once: Bool

    func body(content: Content) -> some View {
        content.pointerOver { hovered = $0 }
            .overlay {
                if active && !reduced && !WholeMotion.isReduced {
                    Glint(hovered: once ? false : hovered, bar: bar, once: once)
                        .padding(-WholeMetrics.shimmerGap)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private struct Glint: View {
        @Environment(\.wholeTheme) private var theme
        let hovered: Bool
        let bar: Bool
        let once: Bool
        /// When the lap under way began, nil between laps.
        @State private var start: Date?
        @State private var first = true

        var body: some View {
            Color.clear.overlay {
                if let start {
                    TimelineView(.animation) { tick in
                        Canvas { context, size in
                            draw(
                                tick.date.timeIntervalSince(start) / WholeMotion.shimmerLap,
                                along: theme.shape(bar ? .bar : .control).inset(by: WholeMetrics.shimmerWidth)
                                    .path(in: CGRect(origin: .zero, size: size)), in: &context)
                        }
                    }
                }
            }
            .task(id: hovered) {
                do {
                    while !Task.isCancelled {
                        if start == nil && !hovered {
                            try await Task.sleep(for: first ? WholeMotion.shimmerDelay : WholeMotion.shimmerRest)
                        }
                        first = false
                        let lap = start ?? Date()
                        start = lap
                        try await Task.sleep(for: .seconds(max(0, WholeMotion.shimmerLap + lap.timeIntervalSinceNow)))
                        start = nil
                        if once { return }
                    }
                } catch { return }
            }
        }

        /// `lap` 0 to 1: the head's place on `path`, its tail behind it. It comes and goes softly at both ends of a lap.
        private func draw(_ lap: Double, along path: Path, in context: inout GraphicsContext) {
            let head = min(max(lap, 0), 1)
            let strength = min(1, head / WholeMetrics.shimmerTail, (1 - head) / WholeMetrics.shimmerTail)
            // Shorter and shorter tails over each other, so no joint shows between two steps.
            let steps = 24
            var below = 0.0
            for step in 1...steps {
                let share = Double(step) / Double(steps)
                let opacity = strength * share * share
                guard below < 1 else { return }
                context.opacity = (opacity - below) / (1 - below)
                below = opacity
                context.stroke(
                    path.trimmedPath(from: max(0, head - WholeMetrics.shimmerTail * (1 - share) - 0.004), to: head),
                    with: .color(.primary), style: StrokeStyle(lineWidth: WholeMetrics.shimmerWidth, lineCap: .round))
            }
        }
    }
}

extension ButtonStyle where Self == CapsuleButtonStyle {
    /// A window's action (`CapsuleButtonStyle`).
    static func capsule(
        _ kind: CapsuleButtonStyle.Kind, leadsOn: Bool = false, iconOnly: Bool = false
    ) -> CapsuleButtonStyle {
        CapsuleButtonStyle(kind: kind, leadsOn: leadsOn, iconOnly: iconOnly)
    }
}

/// A popover's small action in a small glass capsule, in the label style, where a window's 28 pt capsule is too heavy:
/// the gauges' `Free CPU`. Liquid Glass (`controlGlass`) with the clear ladder's hover and press over it; disabled,
/// the glass alone and `WholeInk.disabled`, as every capsule.
struct PillButtonStyle: ButtonStyle {
    static let padding = CGSize(width: 8, height: 3)

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration).clickPointer()
    }

    private struct Pill: View {
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.wholeTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(WholeType.label)
                .lineLimit(1)
                .foregroundStyle(WholeInk.label(enabled: isEnabled))
                .padding(.horizontal, PillButtonStyle.padding.width)
                .padding(.vertical, PillButtonStyle.padding.height)
                .controlGlass(
                    theme.shape(.compactControl),
                    fill: WholeFill.clear(
                        WholeFill.State(hovered: hovered, pressed: configuration.isPressed, enabled: isEnabled))
                )
                .focusRing(theme.shape(.compactControl))
                .contentShape(theme.shape(.compactControl))
                .pointerOver { hovered = $0 && isEnabled }
                .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    /// A popover's small action (`PillButtonStyle`).
    static var pill: PillButtonStyle { PillButtonStyle() }
}

/// A text or symbol button inside a line of text, with no capsule: the breadcrumbs' Back and their folders. The clear
/// ladder (`WholeFill.clear`) in a row's corners, `padding` around the label. Its label is primary, or, `quiet`,
/// secondary until the pointer is over it (a crumb: the path is quieter than where it leads); disabled, it's
/// `WholeInk.disabled` with no fill (only Back, at the root: a quiet link is never disabled, it's text instead).
struct InlineButtonStyle: ButtonStyle {
    var quiet = false
    /// Drawn as under the pointer (the onboarding points out Quick Capture's button).
    var lit = false
    /// Draws a circular pill (`circleSize` × `circleSize`) instead of a padded row-cornered rect, for compact
    /// icon-only inline actions.
    var circular = false

    /// Around the label, inside its highlight.
    static let padding = CGSize(width: 6, height: 3)
    /// Diameter of a circular inline pill.
    static let circleSize: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        Inline(quiet: quiet, lit: lit, circular: circular, configuration: configuration).clickPointer()
    }

    private struct Inline: View {
        let quiet: Bool
        let lit: Bool
        let circular: Bool
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.wholeTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let state = WholeFill.State(hovered: hovered || lit, pressed: configuration.isPressed, enabled: isEnabled)
            if circular {
                let shape = theme.shape(.compactControl)
                configuration.label
                    .foregroundStyle(ink(state))
                    .frame(width: InlineButtonStyle.circleSize, height: InlineButtonStyle.circleSize)
                    .background(HighlightFill(shape, fill: WholeFill.clear(state)))
                    .focusRing(shape)
                    .contentShape(shape)
                    .pointerOver { hovered = $0 && isEnabled }
                    .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
            } else {
                let shape = theme.shape(.row)
                configuration.label
                    .foregroundStyle(ink(state))
                    .padding(.horizontal, InlineButtonStyle.padding.width)
                    .padding(.vertical, InlineButtonStyle.padding.height)
                    .background(HighlightFill(shape, fill: WholeFill.clear(state)))
                    .focusRing(shape)
                    .contentShape(shape)
                    .pointerOver { hovered = $0 && isEnabled }
                    .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
            }
        }

        private func ink(_ state: WholeFill.State) -> HierarchicalShapeStyle {
            guard state.enabled else { return WholeInk.disabled }
            return quiet && !state.hovered && !state.pressed ? .secondary : .primary
        }
    }
}

extension ButtonStyle where Self == InlineButtonStyle {
    /// A link or symbol inside a line of text (`InlineButtonStyle`).
    static var inline: InlineButtonStyle { InlineButtonStyle() }
    /// A quieter link inside a line of text: secondary until hovered (`InlineButtonStyle`).
    static var inlineQuiet: InlineButtonStyle { InlineButtonStyle(quiet: true) }
    /// A quieter circular pill inside a line of text (`InlineButtonStyle`, `circleSize` × `circleSize`).
    static var inlineQuietCircle: InlineButtonStyle { InlineButtonStyle(quiet: true, circular: true) }
}

/// A button that draws its label as it is, pressed or not, and tells the label whether it's pressed
/// (`EnvironmentValues.controlPressed`), so the label draws its own highlight (`WholeFill.highlight(..., pressed:)`): the
/// popover's gauge cards and disk section, which open a drawer in place, a list row. `.plain` dims the
/// whole label while the mouse is down, which flashed the disk section's big numbers grey on every click and read as
/// the panel jolting.
struct StillButtonStyle: ButtonStyle {
    /// False while a click does nothing: no press and no pointing hand, and the label keeps its own hover.
    var acts = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.controlPressed, acts && configuration.isPressed)
            .modifier(ClickPointer(acts: acts))
    }
}

extension ButtonStyle where Self == StillButtonStyle {
    /// What opens a drawer or a row in place, drawing its own highlight (`StillButtonStyle`).
    static var still: StillButtonStyle { StillButtonStyle() }

    /// `.still`, inert while `acts` is false, without rebuilding its label as that changes.
    static func still(acts: Bool) -> StillButtonStyle { StillButtonStyle(acts: acts) }
}

/// The pointing hand over what can be clicked (docs/design/README.md, "Design system"): every Whole button style sets
/// it, and so does anything clicked through a gesture (the sunburst's arcs). Not while disabled.
private struct ClickPointer: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    var acts = true
    func body(content: Content) -> some View { content.pointerStyle(isEnabled && acts ? .link : nil) }
}

extension View {
    /// The pointing hand over this while it's enabled (`ClickPointer`).
    func clickPointer() -> some View { modifier(ClickPointer()) }
}

extension EnvironmentValues {
    /// Whether the `.still` button around this view is held down, for the view's own highlight.
    @Entry var controlPressed = false
}

/// The fill that marks a card's, a row's or a button's state (`WholeFill`), with the one motion every highlight uses:
/// any change of the fill, hover, selection or press, fades over `WholeMotion.hover`, and just switches under Reduce
/// Motion. Every hover highlight in the popover and the window draws through this, so they all move alike. The one
/// exception is the menu bar item, which keeps AppKit's own highlight while its panel is open, as every status item does.
struct HighlightFill<S: Shape>: View {
    let shape: S
    let fill: Color
    let selected: Bool
    /// Selects and lets go in one frame.
    let snaps: Bool

    init(_ shape: S, fill: Color, selected: Bool = false, snaps: Bool = false) {
        self.snaps = snaps
        self.shape = shape
        self.fill = fill
        self.selected = selected
    }

    var body: some View {
        let reduced = WholeMotion.isReduced
        shape.fill(fill)
            .transaction(value: selected) { if reduced || snaps { $0.animation = nil } }
            .wholeAnimation(WholeMotion.hover, value: fill)
    }
}

/// The popover's tabs keep a single capsule behind the selected label. Hover brightens the other labels.
/// A tab selects as the pointer goes down (`selectsOnPress`); ⌘1, ⌘2, … select them in order. VoiceOver reads each
/// as a button, the selected one as selected.
struct SectionSwitcher<Section: Hashable>: View {
    struct Item {
        let section: Section
        let title: String
        let symbol: String
    }

    let items: [Item]
    @Binding var selection: Section
    @Environment(\.wholeTheme) private var theme

    /// Symmetric padding inside each tab.
    static var padding: CGSize { CGSize(width: PanelGrid.surfacePadding, height: 4) }
    /// Between two segments.
    static var gap: CGFloat { WholeMetrics.rowGap }
    /// Between a segment's symbol and its name.
    static var symbolGap: CGFloat { 5 }

    var body: some View {
        HStack(spacing: Self.gap) {
            ForEach(Array(items.enumerated()), id: \.element.section) { index, item in
                let selected = item.section == selection
                Button {
                    selection = item.section
                } label: {
                    HStack(spacing: Self.symbolGap) {
                        Image(systemName: item.symbol).accessibilityHidden(true)
                        Text(item.title)
                    }
                }
                .buttonStyle(SegmentButtonStyle(selected: selected, selectionBehind: true))
                .selectsOnPress { selection = item.section }
                .selectionBounds(item.section)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .slidingSelection(selection) {
            // One glass capsule, alone: no container, since nothing else in the switcher is glass to merge with.
            Color.clear.controlGlass(theme.shape(.control), fill: WholeFill.selected)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}

/// One segment of a choice (`SectionSwitcher`, `ChoiceGrid`): a glass capsule with the selected fill and primary ink when
/// selected; otherwise clear and secondary until the pointer is over it or it's held, when its glass shows with the
/// ladder's hover or pressed fill, as a quiet capsule's does. With `selectionBehind` (`SectionSwitcher`) the control
/// draws the selection and hover changes only the label. `SectionSwitcher.padding` around its label, in the label
/// style. `fills` stretches it to the width it's given (a grid's cell), its label centered, and gives it a quiet surface
/// at rest (`WholeFill.surface`), so a grid of choices reads as one control and not as loose words.
struct SegmentButtonStyle: ButtonStyle {
    let selected: Bool
    var fills = false
    var selectionBehind = false

    /// Fixed label height for equal-width grid cells so symbol-only pills (`∞`) match text pills (`2 h`, `Custom`).
    static let gridLabelHeight: CGFloat = 16
    /// Total height of one row in a `ChoiceGrid`.
    static let gridRowHeight: CGFloat = gridLabelHeight + 2 * SectionSwitcher<Int>.padding.height

    func makeBody(configuration: Configuration) -> some View {
        Segment(selected: selected, fills: fills, selectionBehind: selectionBehind, configuration: configuration)
            .clickPointer()
    }

    private struct Segment: View {
        let selected: Bool
        let fills: Bool
        let selectionBehind: Bool
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.wholeTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        private var ink: AnyShapeStyle {
            guard isEnabled else { return AnyShapeStyle(WholeInk.disabled) }
            if fills && selected { return AnyShapeStyle(WholeColors.onContrast) }
            return AnyShapeStyle(
                fills || selected || hovered || configuration.isPressed ? HierarchicalShapeStyle.primary : .secondary)
        }
        /// Tighter horizontal padding for equal-width grid cells so labels like `+15 min` never truncate.
        private static let gridHorizontalPadding: CGFloat = 6

        var body: some View {
            let lit = selected || hovered || configuration.isPressed
            let label = configuration.label
                .font(WholeType.label)
                .lineLimit(1)
                .foregroundStyle(ink)
                .frame(height: SegmentButtonStyle.gridLabelHeight)
                .padding(.horizontal, fills ? Self.gridHorizontalPadding : SectionSwitcher<Int>.padding.width)
                .padding(.vertical, SectionSwitcher<Int>.padding.height)
                .frame(maxWidth: .infinity)
            Group {
                if selectionBehind {
                    // Hover changes the ink. Only the sliding selection paints a background.
                    label.wholeAnimation(WholeMotion.hover, value: hovered)
                } else {
                    let state = WholeFill.State(
                        hovered: hovered, pressed: configuration.isPressed, selected: selected, enabled: isEnabled)
                    label.controlGlass(
                        theme.shape(.control), glass: fills || lit || !isEnabled,
                        fill: fills && selected ? WholeFill.contrast(state) : WholeFill.clear(state))
                }
            }
            .focusRing(theme.shape(.control))
            .contentShape(theme.shape(.control))
            .pointerOver { hovered = $0 && isEnabled }
            .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
        }
    }
}

/// A choice among a few values laid out as a grid of segments (`SegmentButtonStyle`), `columns` to a row, each cell the
/// same width: the Awake section's lengths. The selected one is a glass capsule; the others are quiet until the pointer
/// is over them. All in one `GlassEffectContainer`, so neighbouring glass merges as the selection moves. A value is its
/// title or a symbol (with the title for VoiceOver). VoiceOver reads each as a button, the selected one as selected.
struct ChoiceGrid<Value: Hashable>: View {
    struct Item {
        let value: Value
        let title: String
        var symbol: String?
    }

    let items: [Item]
    let columns: Int
    let selection: Value?
    let label: String
    let onSelect: (Value) -> Void
    var onDoubleSelect: ((Value) -> Void)? = nil
    @Environment(\.isEnabled) private var isEnabled

    /// Between two cells, across and down.
    static var gap: CGFloat { 4 }

    var body: some View {
        WholeGlassContainer(spacing: Self.gap) {
            Grid(horizontalSpacing: Self.gap, verticalSpacing: Self.gap) {
                ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { start in
                    GridRow {
                        ForEach(start..<min(start + columns, items.count), id: \.self) { index in
                            cell(items[index])
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func cell(_ item: Item) -> some View {
        let selected = item.value == selection
        return Button {
            onSelect(item.value)
        } label: {
            if let symbol = item.symbol {
                Image(systemName: symbol).font(WholeType.strong)
            } else {
                Text(item.title).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .buttonStyle(SegmentButtonStyle(selected: selected, fills: true))
        .simultaneousGesture(TapGesture(count: 2).onEnded { if isEnabled { onDoubleSelect?(item.value) } })
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Sizes a single background to the selected option. Moving this view keeps one surface alive throughout the slide.
private struct SlidingSelection<Indicator: View>: View {
    let frame: CGRect
    @ViewBuilder var indicator: Indicator

    var body: some View {
        indicator
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct SegmentBounds<Value: Hashable>: PreferenceKey {
    static var defaultValue: [Value: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Value: Anchor<CGRect>], nextValue: () -> [Value: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    /// Picks a segment as the pointer goes down, as AppKit's segmented controls and tabs do, rather than on release:
    /// the selection and what it shows move with the press. The button's own action stays for the keyboard and
    /// VoiceOver.
    func selectsOnPress(_ select: @escaping () -> Void) -> some View {
        modifier(SelectsOnPress(select: select))
    }

    func selectionBounds<Value: Hashable>(_ value: Value) -> some View {
        anchorPreference(key: SegmentBounds<Value>.self, value: .bounds) { [value: $0] }
    }

    func slidingSelection<Value: Hashable, Indicator: View>(
        _ selection: Value, @ViewBuilder indicator: @escaping () -> Indicator
    ) -> some View {
        backgroundPreferenceValue(SegmentBounds<Value>.self) { bounds in
            GeometryReader { geometry in
                if let anchor = bounds[selection] {
                    SlidingSelection(frame: geometry[anchor], indicator: indicator)
                        .wholeAnimation(WholeMotion.selection, value: selection)
                }
            }
        }
    }
}

/// A segmented control's track: the control surface for the chosen style (`wholeSurface`), Liquid Glass or Classic's
/// fill and hairline, like the header's tabs.
private struct QuietSegmentTrack: View {
    @Environment(\.wholeTheme) private var theme

    var body: some View { Color.clear.wholeSurface(.control, in: theme.shape(.control)) }
}

/// The selected option's capsule, in the track's inner shape: the selected fill, and in Classic over the control
/// surface with its hairline, as the header tab's. In Liquid Glass it's the fill alone on the glass track: glass on
/// glass, moving, cost frames and muddied the track.
private struct QuietSegmentSelection: View {
    @Environment(\.wholeTheme) private var theme

    var body: some View {
        Color.clear.controlGlass(
            theme.shape(.segmentInner), glass: theme.surfaceStyle == .classic, fill: WholeFill.selected)
    }
}

/// `selectsOnPress`: a simultaneous gesture isn't covered by `disabled(_:)` as the button's action is, so it checks
/// `isEnabled` itself (as `ChoiceGrid`'s double click does): a disabled control (Show while Position is Hidden) keeps
/// its selection.
private struct SelectsOnPress: ViewModifier {
    let select: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            LongPressGesture(minimumDuration: 0).onEnded { _ in if isEnabled { select() } },
            including: isEnabled ? .all : .subviews)
    }
}

/// A quiet choice whose options stay visible, each option as tall as a header tab (`SegmentButtonStyle.gridRowHeight`,
/// in the tab's label type) so the control sits 28 pt tall, the height of a capsule button, and grows with its page as
/// they do. Symbols, insets and the gap between a symbol and its text follow the window bar's (`PillSymbol`,
/// `PillInsets`). With `equalWidths`, the segments share the width the control is given equally, for controls stacked in
/// a column that should line up (Settings' menu bar card).
struct SegmentedControl<Value: Hashable>: View {
    struct Item {
        let value: Value
        let title: String
        var symbol: String? = nil
    }
    let items: [Item]
    @Binding var selection: Value
    var label: String = "Options"
    var equalWidths = false
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var typeScale

    /// An item's symbol, a step larger than its text, as the window bar's.
    private var symbolSide: CGFloat { typeScale.scaled(QuietSegmentStyle.symbol) }
    private var insets: PillInsets { QuietSegmentStyle.insets(theme, typeScale) }

    var body: some View {
        HStack(spacing: WholeMetrics.rowGap) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                let selected = selection == item.value
                Button {
                    selection = item.value
                } label: {
                    HStack(spacing: insets.gap(beside: symbolSide)) {
                        if let symbol = item.symbol { PillSymbol(name: symbol, side: symbolSide) }
                        Text(item.title)
                    }
                }
                .buttonStyle(
                    QuietSegmentStyle(
                        selected: selected, size: .regular, equalWidths: equalWidths, showsFocusRing: true,
                        leading: item.symbol == nil ? .text : .icon(symbolSide))
                )
                .selectsOnPress { selection = item.value }
                .selectionBounds(item.value)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(theme.corners.segmentInset)
        .slidingSelection(selection) { QuietSegmentSelection() }
        .background { QuietSegmentTrack() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A compact, quiet segmented control that rests as its selected option alone, and opens toward its leading side
/// under the pointer (or with the keyboard's focus) to show the others. The popover's Trend | Apps (`DetailHeader`).
///
/// - **Quiet, like the header's tabs:** the track is the control surface (Liquid Glass, or Classic's fill and hairline),
///   the selected option the tab's capsule (that surface with the selected fill) with primary ink, the others
///   secondary until the pointer is over them. Never the contrast fill: on a detail's line it pulled the eye from the
///   values.
/// - **The options keep their order** (Trend, then Apps). Closed, the selected one rests on the trailing edge, on the
///   content edge (`PanelGrid`), whichever it is: the whole control slides so it ends there, the others outside its track. Open, it
///   slides back to its full width, ending on that same edge, so the others appear on either side in their own places
///   (Trend selected: it moves left and Apps appears on its right; Apps selected: Trend appears on its left). While it's
///   open a pick only slides the selection, so it stays open under the pointer; when the pointer leaves it closes onto
///   the selected option. Everything is clipped to the track as it's drawn, so an option is uncovered and covered by
///   the track's edge, never fading in on its own outside it.
/// - **Nothing resizes:** every option is always laid out, so the control's size never changes. The options' places
///   come from their measured widths (`frame(of:)`), so the labels, the selection and the track all move on one value.
///   Nothing animates until it has been measured once, so it appears in place.
/// - The pointer counts only over the track as drawn, so the empty room left of a closed control does nothing.
///   VoiceOver reaches every option, shown or not. Under Reduce Motion it opens and closes at once.
struct ExpandingSegmentedControl<Value: Hashable>: View {
    let items: [SegmentedControl<Value>.Item]
    @Binding var selection: Value
    var label: String = "Options"

    @State private var hovered = false
    @FocusState private var focused: Value?
    /// Each option's own size, measured; its place is worked out from the sizes (`frame(of:)`), never measured, so it
    /// can't pick up the slide it's being moved by.
    @State private var sizes: [Value: CGSize] = [:]
    /// Whether every option has been measured once: until then nothing animates, so the control appears in place
    /// instead of growing out of its corner.
    @State private var ready = false
    @Environment(\.wholeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var gap: CGFloat { WholeMetrics.rowGap }

    /// An option's frame in the open control, inside its inset: the options side by side in their order.
    private func frame(of value: Value) -> CGRect {
        let inset = theme.corners.segmentInset
        var x = inset
        for item in items {
            let size = sizes[item.value] ?? .zero
            if item.value == value { return CGRect(x: x, y: inset, width: size.width, height: size.height) }
            x += size.width + Self.gap
        }
        return .zero
    }

    var body: some View {
        let open = hovered || focused != nil
        let chosen = frame(of: selection)
        let all = items.map { frame(of: $0.value) }.reduce(chosen) { $0.union($1) }
        // Closed, the control slides toward the trailing edge until the selected option ends on it.
        let shift = open ? 0 : all.maxX - chosen.maxX
        let inset = theme.corners.segmentInset
        let track = (open ? all : chosen).insetBy(dx: -inset, dy: -inset)
        let trackShape = theme.shape(.control)
        let animation = reduceMotion || !ready ? nil : WholeMotion.expansion(hovered: hovered, focused: focused != nil)
        HStack(spacing: Self.gap) {
            ForEach(items, id: \.value) { item in
                let selected = item.value == selection
                let shown = open || selected
                Button {
                    selection = item.value
                } label: {
                    Text(item.title)
                }
                .buttonStyle(QuietSegmentStyle(selected: selected))
                .selectsOnPress { selection = item.value }
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                    sizes[item.value] = size
                    if !ready, sizes.count == items.count {
                        // The next update, once these first frames are drawn without animation.
                        DispatchQueue.main.async { ready = true }
                    }
                }
                .focused($focused, equals: item.value)
                // Its own hover and press resolve inside it: its place is the control's alone, so it slides on the
                // control's animation with the track and the selection, never on its hover's.
                .geometryGroup()
                .offset(x: shift)
                .allowsHitTesting(shown)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(inset)
        .background(alignment: .topLeading) {
            SlidingSelection(frame: chosen.offsetBy(dx: shift, dy: 0)) { QuietSegmentSelection() }
        }
        .background(alignment: .topLeading) {
            QuietSegmentTrack()
                .frame(width: max(track.width, 0), height: max(track.height, 0))
                .offset(x: track.minX + shift, y: track.minY)
        }
        // Everything inside is clipped to the track as it's drawn: an option shows only where the track has reached,
        // uncovered and covered by its edge, never on its own.
        .mask(alignment: .topLeading) {
            trackShape
                .frame(width: max(track.width, 0), height: max(track.height, 0))
                .offset(x: track.minX + shift, y: track.minY)
        }
        // The keyboard focus ring around the focused option (`FocusRing`'s look), drawn over the track's clip so it
        // isn't cut off: it says which option Space picks, whatever the pointer is over.
        // One ring per option, always there and shown only on the focused one, so it moves with its option on the
        // control's animation rather than appearing at the option's final place while it slides.
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(items, id: \.value) { item in
                    let ring = frame(of: item.value)
                    theme.shape(.segmentInner).inset(by: -WholeMetrics.focusRingGap)
                        .strokeBorder(WholeColors.focus, lineWidth: WholeMetrics.focusRingWidth)
                        .frame(width: ring.width, height: ring.height)
                        .offset(x: ring.minX + shift, y: ring.minY)
                        .opacity(focused == item.value ? 1 : 0)
                }
            }
            .allowsHitTesting(false)
        }
        .opacity(ready ? 1 : 0)
        .animation(animation, value: open)
        .animation(WholeMotion.isReduced ? nil : animation, value: selection)
        .animation(WholeMotion.isReduced ? nil : animation, value: sizes)
        .contentShape(TrackShape(rect: track.offsetBy(dx: shift, dy: 0), shape: trackShape))
        .pointerOver { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    /// The pointer's region: the track as it's drawn now.
    nonisolated private struct TrackShape: Shape {
        let rect: CGRect
        let shape: WholeShape
        func path(in _: CGRect) -> Path { shape.path(in: rect) }
    }
}

/// A quiet segment: its label only (the control draws the selection under it), secondary,
/// primary when selected or under the pointer. The track owns the only moving fill.
private struct QuietSegmentStyle: ButtonStyle {
    /// `compact` sits on a detail header's line (`PanelGrid.detailControlHeight`, the unit type); `regular` is a header
    /// tab's height and type, for a control that stands on its own (`SegmentedControl`).
    enum Size {
        case compact, regular

        var height: CGFloat {
            self == .compact ? PanelGrid.detailControlHeight : SegmentButtonStyle.gridRowHeight
        }
        var font: Font { self == .compact ? WholeType.unit : WholeType.label }
    }

    let selected: Bool
    var size = Size.compact
    var equalWidths = false
    var showsFocusRing = false
    /// What a `regular` option starts with.
    var leading = PillInsets.End.text

    /// The box of a `regular` option's symbol, and its text's padding, in the window bar's proportions.
    static let symbol: CGFloat = 15
    private static let padding: CGFloat = 9

    /// A `regular` option's insets, by the window bar's rule (`PillInsets`).
    static func insets(_ theme: WholeTheme, _ scale: WholeType.Scale) -> PillInsets {
        PillInsets(
            height: scale.scaled(Size.regular.height), shape: theme.shape(.segmentInner), padding: scale.scaled(padding)
        )
    }

    func makeBody(configuration: Configuration) -> some View {
        Segment(
            selected: selected, size: size, equalWidths: equalWidths, showsFocusRing: showsFocusRing, leading: leading,
            configuration: configuration
        ).clickPointer()
    }

    private struct Segment: View {
        let selected: Bool
        let size: Size
        let equalWidths: Bool
        let showsFocusRing: Bool
        let leading: PillInsets.End
        let configuration: Configuration
        @Environment(\.wholeTheme) private var theme
        @Environment(\.wholeTypeScale) private var typeScale
        @Environment(\.isEnabled) private var enabled
        /// Focused, an option is also marked as under the pointer; the control draws its ring, over the track's clip
        /// (a ring drawn here would be cut off by it).
        @Environment(\.isFocused) private var focused
        @State private var hovered = false

        var body: some View {
            // A compact one stays in its panel's size, whatever the page's.
            let regular = size == .regular
            let insets = QuietSegmentStyle.insets(theme, typeScale)
            let label = configuration.label
                .font(regular ? typeScale.label : size.font)
                .lineLimit(1)
                .foregroundStyle(ink)
                .padding(.leading, regular ? insets.inset(leading) : PanelGrid.detailControlPadding)
                .padding(.trailing, regular ? insets.inset(.text) : PanelGrid.detailControlPadding)
                .frame(maxWidth: equalWidths ? .infinity : nil)
                .frame(height: regular ? typeScale.scaled(size.height) : size.height)
                .wholeAnimation(WholeMotion.hover, value: hovered)
                .contentShape(theme.shape(.segmentInner))
                .pointerOver { hovered = $0 && enabled }
                .onChange(of: enabled) { _, enabled in if !enabled { hovered = false } }
            if showsFocusRing {
                label.focusRing(theme.shape(.segmentInner))
            } else {
                label
            }
        }

        private var ink: HierarchicalShapeStyle {
            guard enabled else { return WholeInk.disabled }
            return selected || hovered || focused ? .primary : .secondary
        }
    }
}
