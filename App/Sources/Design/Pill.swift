import SwiftUI
import WholeKit

// What Whole's round-ended buttons are laid out with, so an icon, text or both look evenly inset in any of them
// (`PillInsets`; docs/design/README.md, "Pill insets").

extension PillInsets {
    init(height: CGFloat, shape: WholeShape, padding: CGFloat) {
        self.init(height: height, radius: shape.capsule ? height / 2 : shape.radius, padding: padding)
    }
}

/// A symbol beside a button's text, a step larger than it so the two weigh the same. Every symbol is drawn at one size, at
/// which they're balanced with each other, and takes its own width, so its gap to the text is the same for all.
struct PillSymbol: View {
    let name: String
    /// How tall it counts for its button's insets.
    var side: CGFloat = PillSymbol.side
    /// Gives a small bounce as it appears, for a result.
    var lands = false
    @State private var landed = false

    static let side: CGFloat = 18
    private static let size: CGFloat = 0.83

    var body: some View {
        Image(systemName: name)
            .font(.system(size: side * Self.size, weight: .medium))
            .symbolEffect(.bounce.up, value: landed)
            .frame(height: side)
            .accessibilityHidden(true)
            .onAppear { if lands, !WholeMotion.isReduced, !ReduceMotion.isOn { landed = true } }
    }
}

/// A symbol that's drawn stroke by stroke as it appears (a check), or just there with Reduce Motion.
struct DrawnSymbol: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    @State private var drawn = false

    var body: some View {
        Image(systemName: name)
            .symbolEffect(.drawOn, isActive: !drawn && !reduceMotion && !WholeMotion.isReduced)
            .onAppear { drawn = true }
    }
}
