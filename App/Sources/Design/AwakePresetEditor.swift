import SwiftUI
import WholeKit

/// The two grids follow the menu's reading order, including its row break.
struct AwakePresetEditor: View {
    let awake: AwakeModel

    var body: some View {
        SettingsCard {
            PresetRow(awake: awake, group: .start)
            PresetRow(awake: awake, group: .extend)
        }
    }
}

private struct PresetRow: View {
    typealias Choice = AwakePresets.Choice
    let awake: AwakeModel
    let group: AwakePresets.Group
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var scale
    @State private var editing: Choice?
    @GestureState private var drag: Drag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settle: Animation? { reduceMotion || WholeMotion.isReduced ? nil : WholeMotion.presetSettle }
    @State private var hovered: Choice?
    private var choices: [Choice] { awake.presets[group] }
    private var defaults: [Choice] { AwakePresets()[group] }
    private var title: String { group == .start ? "Default Times" : "Add Time" }
    private let gap = WholeMetrics.edgeInset
    private let columns = 3

    private struct Drag {
        let index: Int
        let target: Int
        let translation: CGSize
    }

    var body: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(title).font(scale.title)
                Text(group == .start ? "Click a time to edit. Drag to reorder." : "Extend a running timer.")
                    .font(scale.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if choices != defaults {
                Button {
                    apply(defaults)
                } label: {
                    Image(systemName: "arrow.counterclockwise").font(scale.strong)
                }
                .buttonStyle(.inlineQuietCircle)
                .accessibilityLabel("Reset \(title)")
                .wholeTip("Reset \(title)")
                .raisesOpenTip()
            }
            grid.frame(width: scale.scaled(324))
        }
        .padding(.horizontal, scale.scaled(WholeMetrics.windowCardInset))
        .padding(.vertical, scale.scaled(SettingsGrid.rowVertical))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var grid: some View {
        let height = scale.scaled(28)
        let rows = choices.count / columns
        return GeometryReader { proxy in
            let stride = CGSize(width: (proxy.size.width + gap) / CGFloat(columns), height: height + gap)
            ZStack(alignment: .topLeading) {
                // Keep the wells fixed. The opaque pills cover them as they settle, even on a quick reversal.
                ForEach(choices.indices, id: \.self) { slot in
                    let shape = theme.shape(.control)
                    shape.fill(WholeFill.selected)
                        .overlay {
                            shape.strokeBorder(WholeColors.shadow, lineWidth: WholeMetrics.lineGap)
                                .blur(radius: WholeMetrics.lineGap).offset(y: 1).clipShape(shape)
                        }
                        .padding(WholeMetrics.hairlineWidth)
                        .frame(width: max(0, stride.width - gap), height: height)
                        .offset(slotOffset(slot, stride: stride))
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                ForEach(choices, id: \.self) { choice in
                    let index = choices.firstIndex(of: choice) ?? 0
                    let moving = drag?.index == index
                    cell(choice, index: index)
                        .frame(width: max(0, stride.width - gap), height: height)
                        .highPriorityGesture(reorder(index, stride: stride))
                        .scaleEffect(moving && settle != nil ? 1.055 : 1)
                        .offset(position(index, stride: stride))
                        .animation(moving ? nil : settle, value: slot(index))
                        .animation(settle, value: moving)
                        .zIndex(moving ? 2 : 0)
                }
            }
        }
        .frame(height: CGFloat(rows) * (height + gap) - gap)
    }

    private func cell(_ choice: Choice, index: Int) -> some View {
        let shape = theme.shape(.control)
        let lit = drag?.index == index || hovered == choice || editing == choice
        return Button {
            editing = choice
        } label: {
            Group {
                if choice == .preset(.indefinitely) {
                    Image(systemName: "infinity")
                } else {
                    Text((group == .extend ? "+" : "") + choice.title).monospacedDigit()
                }
            }
            .font(scale.emphasis).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                let lifted = drag?.index == index
                shape.fill(WholeColors.tile)
                    .overlay(shape.fill(lit ? WholeFill.hover : Color.clear))
                    .shadow(color: lifted ? WholeColors.shadow : .clear, radius: WholeMetrics.edgeInset, y: 4)
            }
            .focusRing(shape).contentShape(shape)
        }
        .buttonStyle(.still).clickPointer()
        .pointerOver { over in if over { hovered = choice } else if hovered == choice { hovered = nil } }
        .accessibilityLabel(choice.title)
        .accessibilityActions { moves(index) }
        .contextMenu { moves(index) }
        .popover(isPresented: Binding(get: { editing == choice }, set: { if !$0 { editing = nil } })) {
            if case .preset(.minutes(let minutes)) = choice {
                PresetDetails(original: minutes, choices: choices, extending: group == .extend) { replacement in
                    var edited = choices
                    edited[index] = replacement
                    apply(edited)
                } cancel: {
                    editing = nil
                }
            } else {
                VStack(alignment: .leading, spacing: WholeMetrics.boxGap) {
                    Text(choice.title).font(WholeType.title)
                    Text(
                        choice == .custom ? "Choose a duration when you start." : "Stay awake until you stop the timer."
                    )
                    .font(WholeType.label).foregroundStyle(.secondary)
                    HStack { moves(index) }.buttonStyle(.capsule(.secondary))
                }.padding(WholeMetrics.windowCardInset)
            }
        }
    }

    @ViewBuilder private func moves(_ index: Int) -> some View {
        if index > 0 { Button("Move earlier") { move(index, to: index - 1) } }
        if index + 1 < choices.count { Button("Move later") { move(index, to: index + 1) } }
    }

    private func reorder(_ index: Int, stride: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
                state = dragPosition(index, stride: stride, translation: value.translation)
            }
            .onEnded { value in
                move(index, to: dragPosition(index, stride: stride, translation: value.translation).target)
            }
    }

    private func dragPosition(_ index: Int, stride: CGSize, translation: CGSize) -> Drag {
        let x = min(max(CGFloat(index % columns) + translation.width / stride.width, 0), CGFloat(columns - 1))
        let y = min(
            max(CGFloat(index / columns) + translation.height / stride.height, 0), CGFloat(choices.count / columns - 1))
        return Drag(index: index, target: Int(y.rounded()) * columns + Int(x.rounded()), translation: translation)
    }

    /// The lifted tile follows the pointer directly. Its siblings make space at the
    /// nearest destination, leaving exactly one empty well.
    private func position(_ index: Int, stride: CGSize) -> CGSize {
        if let drag, index == drag.index {
            let origin = slotOffset(index, stride: stride)
            return CGSize(
                width: min(max(-gap, origin.width + drag.translation.width), CGFloat(columns - 1) * stride.width + gap),
                height: min(
                    max(-stride.height, origin.height + drag.translation.height),
                    CGFloat(choices.count / columns) * stride.height) - (settle == nil ? 0 : gap))
        }
        return slotOffset(slot(index), stride: stride)
    }

    private func slot(_ index: Int) -> Int {
        guard let drag else { return index }
        if drag.index < index && index <= drag.target { return index - 1 }
        if drag.target <= index && index < drag.index { return index + 1 }
        return index
    }

    private func slotOffset(_ slot: Int, stride: CGSize) -> CGSize {
        return CGSize(width: CGFloat(slot % columns) * stride.width, height: CGFloat(slot / columns) * stride.height)
    }

    private func move(_ index: Int, to target: Int) {
        guard index != target else { return }
        var reordered = choices
        reordered.insert(reordered.remove(at: index), at: target)
        apply(reordered)
    }

    private func apply(_ updated: [Choice]) {
        editing = nil
        awake.update(group, choices: updated)
    }
}

/// Suggestions and steppers share a draft. Only Save changes the preset.
private struct PresetDetails: View {
    typealias Choice = AwakePresets.Choice
    let original: Int
    let choices: [Choice]
    let extending: Bool
    let save: (Choice) -> Void
    let cancel: () -> Void
    @State private var draft: Int?

    var body: some View {
        let minutes = draft ?? original
        let candidate = Choice.preset(.minutes(minutes))
        let duplicate = minutes != original && choices.contains(candidate)
        VStack(alignment: .leading, spacing: WholeMetrics.inset) {
            Text(extending ? "Add Time" : "Default Time").font(WholeType.title)
            AwakeTimePicker(minutes: minutes) { draft = $0 }
            let suggestions = [5, 10, 15, 30, 45, 60, 90, 120, 180].filter { !choices.contains(.preset(.minutes($0))) }
            HStack(spacing: WholeMetrics.edgeInset) {
                ForEach(suggestions.prefix(4), id: \.self) { value in
                    Button {
                        draft = value
                    } label: {
                        Text(Choice.preset(.minutes(value)).title).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .buttonStyle(SegmentButtonStyle(selected: minutes == value, fills: true))
                }
            }
            HStack {
                if duplicate {
                    Text("Already in use").font(WholeType.caption).foregroundStyle(WholeColors.warningText)
                }
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).buttonStyle(.inline).keyboardShortcut(.cancelAction)
                Button("Save") { save(candidate) }
                    .buttonStyle(.capsule(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(duplicate || minutes == original)
            }
        }
        .padding(WholeMetrics.windowCardInset).frame(width: 292)
    }
}
