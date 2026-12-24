import SwiftUI
import WholeKit

/// Ticks Quick Clean's rows by pressing on one and dragging over more (`SweepSelection`): a press alone ticks one. It's
/// on the rows' stack, over their buttons, which the keyboard and VoiceOver still press.
struct PickSweep: ViewModifier {
    let flow: QuickCleanFlow
    /// Every row a drag can reach, the first `count` of them in this stack.
    let rows: [CleanContributor]
    let count: Int
    let enabled: Bool
    /// The row the drag is on, as it gets there, and the way it's going: -1, 0 or 1.
    var moved: (CleanContributor, Int) -> Void = { _, _ in }

    @State private var sweep: ItemSweep?
    @State private var last: Int?
    @State private var height: CGFloat = 0
    @GestureState private var pressed = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressed) { _, pressed, _ in pressed = true }
                    .onChanged { drag in
                        guard height > 0, count > 0 else { return }
                        // The rows are all one height.
                        let pitch = (height + WholeMetrics.rowGap) / CGFloat(count)
                        if sweep == nil {
                            let start = min(max(Int(drag.startLocation.y / pitch), 0), count - 1)
                            sweep = flow.sweep(rows, from: start)
                        }
                        let index = min(max(Int((drag.location.y / pitch).rounded(.down)), 0), rows.count - 1)
                        guard let sweep, index != last else { return }
                        flow.apply(sweep, to: index)
                        moved(rows[index], (index - (last ?? index)).signum())
                        last = index
                    },
                isEnabled: enabled
            )
            // However it ends, let go or taken away.
            .onChange(of: pressed) { if !pressed { (sweep, last) = (nil, nil) } }
    }
}
