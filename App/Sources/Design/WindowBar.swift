import SwiftUI
import WholeKit

// The window's floating bar (docs/design/README.md, "Window bar"): two glass pieces at the bottom of every page. The
// left one is where you are, the right one is what you can do here. One thing at a time fills the bar: as a task grows
// the right piece, the left one folds to a way back.

/// The bar, over the page's column whatever the page: its outer edges are the disk bar's. `action` is the page's own
/// piece, given the width it has when it fills the bar.
struct WindowBar<Action: View>: View {
    @Environment(\.windowColumn) private var column
    @Binding var section: WindowSection
    /// Set while the page's task fills the bar: what the way back does.
    var back: WindowBarBack?
    @ViewBuilder let action: (CGFloat) -> Action

    var body: some View {
        // Each piece keeps to its own edge, so one can grow while the other folds.
        WholeGlassContainer {
            ZStack {
                WindowBarPiece(step: back != nil, edge: .leading) {
                    if let back { BackButton(back: back) } else { WindowBarPages(section: $section) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                action(column.grid.column - WholeMetrics.barHeight - WholeMetrics.barGap)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, column.side)
        .padding(.bottom, WholeMetrics.barBottom)
    }

    private struct BackButton: View {
        let back: WindowBarBack

        var body: some View {
            Button(action: back.action) {
                Image(systemName: "chevron.left").font(WholeType.strong)
                    .frame(width: WholeMetrics.barItem)
            }
            .buttonStyle(WindowBarItemStyle(leading: .flush, trailing: .flush))
            .keyboardShortcut(.cancelAction)
            .disabled(!back.enabled)
            .help("\(back.label) (esc)")  // design-lint: allow (an icon-only button's label)
            .accessibilityLabel(back.label)
            .padding(WindowBarPages.inset)
        }
    }
}

struct WindowBarBack {
    let label: String
    var enabled = true
    let action: () -> Void
}

/// The pages, the current one under a fill that slides between them.
private struct WindowBarPages: View {
    @Environment(\.wholeTheme) private var theme
    @Binding var section: WindowSection

    static let inset = (WholeMetrics.barHeight - WholeMetrics.barItem) / 2

    var body: some View {
        HStack(spacing: WholeMetrics.rowGap) {
            ForEach(WindowSection.allCases) { page in
                let selected = page == section
                let style = WindowBarItemStyle(selected: selected, leading: .icon(PillSymbol.side))
                Button {
                    section = page
                } label: {
                    HStack(spacing: style.insets(theme).gap(beside: PillSymbol.side)) {
                        PillSymbol(name: page.symbol)
                        Text(page.title)
                    }
                }
                .buttonStyle(style)
                .selectsOnPress { section = page }
                .selectionBounds(page)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .slidingSelection(section) { theme.shape(.control).fill(WholeFill.selected) }
        .padding(Self.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages")
    }
}

/// One glass piece of the bar, as wide as what it holds or as `width`. When `step` changes, the piece grows or shrinks
/// from its `edge` and what it held blurs into what's next. Nothing inside is squeezed meanwhile: the piece's other edge
/// uncovers it.
struct WindowBarPiece<Step: Hashable, Content: View>: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let step: Step
    let edge: HorizontalAlignment
    var width: CGFloat?
    @ViewBuilder let content: Content

    /// The content's own width, the last one measured.
    @State private var natural: CGFloat?

    private struct Change: Equatable {
        let step: Step
        let natural: CGFloat?
    }

    var body: some View {
        let shape = theme.shape(.bar)
        let alignment = Alignment(horizontal: edge, vertical: .center)
        ZStack(alignment: alignment) {
            content
                .frame(width: width)
                .fixedSize(horizontal: width == nil, vertical: false)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { if width == nil { natural = $0 } }
                .id(step)
                .transition(reduceMotion ? .identity : WholeMotion.barSwap)
        }
        .frame(width: width ?? natural, height: WholeMetrics.barHeight, alignment: alignment)
        .clipShape(shape)
        .contentShape(shape)
        .wholeSurface(.bar, in: shape)
        // Not on `width`: a resized window moves the piece with it.
        .wholeAnimation(WholeMotion.bar, value: Change(step: step, natural: natural))
    }
}

/// A navigation item brightens its label on hover. Standalone actions also show a hover fill.
/// What's at either end sets the padding (`PillInsets`).
struct WindowBarItemStyle: ButtonStyle {
    /// Nil for a standalone action. A group draws its own selection behind the buttons.
    var selected: Bool?
    /// What a page can do is primary ink from the start; a page only while it's the one shown.
    var leads = false
    /// The whole piece is the button.
    var fills = false
    var primary = false
    var leading = PillInsets.End.text
    var trailing = PillInsets.End.text

    private var padding: CGFloat { fills ? 14 : 12 }

    private var height: CGFloat { fills ? WholeMetrics.barHeight : WholeMetrics.barItem }

    private func shape(_ theme: WholeTheme) -> WholeShape { theme.shape(fills ? .bar : .control) }

    func insets(_ theme: WholeTheme) -> PillInsets {
        PillInsets(height: height, shape: shape(theme), padding: padding)
    }

    func makeBody(configuration: Configuration) -> some View {
        Item(style: self, configuration: configuration).clickPointer()
    }

    private struct Item: View {
        @Environment(\.wholeTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        let style: WindowBarItemStyle
        let configuration: Configuration
        @State private var hovered = false

        var body: some View {
            let shape = style.shape(theme)
            let insets = style.insets(theme)
            let lit = style.selected == true || style.leads || hovered || configuration.isPressed
            configuration.label
                .font(WholeType.emphasis)
                .lineLimit(1)
                .foregroundStyle(
                    style.primary && isEnabled
                        ? AnyShapeStyle(WholeColors.onContrast)
                        : AnyShapeStyle(isEnabled ? WholeInk.quiet(selected: lit) : HierarchicalShapeStyle.tertiary)
                )
                .wholeAnimation(WholeMotion.hover, value: hovered)
                .padding(.leading, insets.inset(style.leading))
                .padding(.trailing, insets.inset(style.trailing))
                .frame(height: style.height)
                .background(
                    HighlightFill(
                        shape,
                        fill: style.primary
                            ? WholeFill.contrast(
                                .init(hovered: hovered, pressed: configuration.isPressed, enabled: isEnabled))
                            : style.selected != nil
                                ? .clear
                                : WholeFill.clear(
                                    .init(hovered: hovered, pressed: configuration.isPressed, enabled: isEnabled)))
                )
                .focusRing(shape)
                .contentShape(shape)
                .pointerOver { hovered = $0 && isEnabled }
                .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
        }
    }
}

extension View {
    /// What a list, detail column or page scrolls past its end fades out as it gets to the bar, so nothing shows between its pieces. A chart ends above it instead.
    func fadesUnderWindowBar() -> some View {
        let end = 1 - (WholeMetrics.barBottom + WholeMetrics.barHeight) / WholeMetrics.barFade
        return mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(
                    stops: [.init(color: .black, location: 0), .init(color: .clear, location: end)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: WholeMetrics.barFade)
            }
        }
    }
}
