import SwiftUI
import WholeKit

/// All of what a day's message has, as it's shared (`UsageReport`): one tick for each use. Gray while it stays on this Mac;
/// turned on, its rows light up one after another. The same card in the onboarding and in Settings.
struct UsageMessage: View {
    let report: UsageReport
    let title: String
    let sharing: Bool
    @State private var counted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 372
    private static let inset: CGFloat = 20
    private static let rowGap: CGFloat = 15
    private static let count: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowGap) {
            HStack(spacing: WholeMetrics.boxGap) {
                Text(title).font(WholeType.headline)
                Spacer(minLength: 0)
                place
            }
            Divider()
            row(0, "calendar", "Days active", report.activeDays, of: UsageLog.window)
            ForEach(Array(UsageFeature.allCases.enumerated()), id: \.element) { index, feature in
                row(index + 1, feature.symbol, feature.title, report.count(feature))
            }
            row(
                UsageFeature.allCases.count + 1, "terminal", "Agent commands", report.commandCount,
                note: report.commands.isEmpty ? "None yet" : report.commandNames.joined(separator: ", "))
            Divider()
            HStack {
                Text(mono: "\(report.day) · Whole \(report.version)", WholeType.Mono.label)
                Spacer(minLength: WholeMetrics.boxGap)
                Text(age).font(WholeType.label)
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
        .padding(Self.inset)
        .frame(width: Self.width)
        .onAppear { counted = true }
        .accessibilityElement(children: .contain)
    }

    private var age: String {
        switch report.weeks {
        case 0: "Started this week"
        case 1: "Sharing for 1 week"
        default: "Sharing for \(report.weeks) weeks"
        }
    }

    /// Where the numbers are, in one place, the old words gone before the new ones come.
    private var place: some View {
        ZStack(alignment: .trailing) {
            Label(
                sharing ? "Shared once a day" : "Stays on your Mac",
                systemImage: sharing ? "paperplane.fill" : "lock.fill"
            )
            .labelStyle(.titleAndIcon)
            .font(WholeType.strong)
            .foregroundStyle(sharing ? AnyShapeStyle(WholeColors.load) : AnyShapeStyle(.secondary))
            .id(sharing)
            .transition(reduceMotion ? .identity : WholeMotion.meltTransition)
        }
        .wholeAnimation(WholeMotion.melt, value: sharing)
    }

    private func row(
        _ index: Int, _ symbol: String, _ name: String, _ count: Int, of whole: Int = ShareSegments.count,
        note: String = ""
    ) -> some View {
        let shown = counted || reduceMotion ? count : 0
        let lit = min(shown, whole)
        return HStack(spacing: WholeMetrics.boxGap) {
            Image(systemName: symbol).font(WholeType.title).foregroundStyle(.secondary)
                .frame(width: WholeMetrics.boxSymbol).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(name).font(WholeType.title)
                if !note.isEmpty {
                    Text(note).font(WholeType.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            UsageTicks(lit: Double(lit), shared: sharing ? 1 : 0, whole: whole)
            Text(mono: "\(shown)", WholeType.Mono.body)
                .contentTransition(WholeMotion.stepTransition(value: Double(shown)))
                .frame(width: Self.count, alignment: .trailing)
        }
        .opacity(sharing ? 1 : WholeOpacity.resting)
        .wholeAnimation(WholeMotion.usageRow(index, arriving: true), value: shown)
        .wholeAnimation(WholeMotion.usageRow(index), value: sharing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.isEmpty ? name : "\(name): \(note)")
        .accessibilityValue(whole == UsageLog.window ? "\(count) of \(whole)" : "\(count)")
    }
}

/// One tick a use, lighting from the left as they're counted, and turning from gray to blue as they're shared.
private struct UsageTicks: View, Animatable {
    var lit: Double
    var shared: Double
    let whole: Int

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { .init(lit, shared) }
        set { (lit, shared) = (newValue.first, newValue.second) }
    }

    var body: some View {
        SegmentBar(
            colors: (0..<whole).map { index in
                let place = Double(index)
                let blue = min(max(shared * 2 - place / Double(whole), 0), 1)
                let ink = Color(nsColor: .secondaryLabelColor).mix(with: WholeColors.load, by: blue)
                return WholeColors.track.mix(with: ink, by: min(max(lit - place, 0), 1))
            }
        )
        .frame(
            width: CGFloat(whole) * (ShareSegments.size.width + SegmentBar.gap) - SegmentBar.gap,
            height: ShareSegments.size.height
        )
        .frame(width: ShareSegments.width(1), alignment: .leading)
    }
}

extension UsageFeature {
    var title: String {
        switch self {
        case .quickClean: "Quick Clean"
        case .diskScan: "Disk scans"
        case .quickCapture: "Quick Capture"
        case .keepAwake: "Keep Awake"
        case .speedTest: "Speed Test"
        }
    }

    var symbol: String {
        switch self {
        case .quickClean: "sparkles"
        case .diskScan: "internaldrive"
        case .quickCapture: QuickCapture.symbol
        case .keepAwake: PopoverSection.awake.symbol
        case .speedTest: "gauge.with.dots.needle.50percent"
        }
    }
}

/// The onboarding's picture: an example message on the desktop, which comes forward as sharing is turned on.
struct UsagePicture: View {
    let sharing: Bool
    private static let radius: CGFloat = 18

    var body: some View {
        UsageMessage(report: .example, title: "An example day", sharing: sharing)
            .modifier(CaptureStepSurface(shape: RoundedRectangle(cornerRadius: Self.radius, style: .continuous)))
            .scaleEffect(sharing || WholeMotion.isReduced ? 1 : WholeMotion.welcomeScale)
            .wholeAnimation(WholeMotion.dockLift, value: sharing)
    }
}

/// The switch, on the onboarding's page and in Settings.
struct UsageRow: View {
    @Bindable var model = UsageModel.shared
    /// Settings' button for all of it. The onboarding has the message beside the switch.
    var showsMessage = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingRow(symbol: "chart.bar", title: "Share anonymous usage") {
            ZStack(alignment: .leading) {
                Text(model.isSharing ? "A few counts, once a day" : "Off, so nothing is counted")
                    .foregroundStyle(.secondary)
                    .id(model.isSharing)
                    .transition(reduceMotion ? .identity : WholeMotion.handOver)
            }
            .wholeAnimation(WholeMotion.swap, value: model.isSharing)
        } action: {
            HStack(spacing: WholeMetrics.boxGap) {
                if showsMessage {
                    Button("See What’s Shared") { model.presented = true }.buttonStyle(.capsule(.secondary))
                }
                Toggle("Share anonymous usage", isOn: $model.isSharing)
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().clickPointer()
            }
            .fixedSize()
        }
    }
}

/// What's never in the message.
struct UsageNeverRow: View {
    var body: some View {
        SettingRow(symbol: "eye.slash", title: "Never shared") {
            Text("Files, app names, captured text, network details").foregroundStyle(.secondary)
        } action: {
            EmptyView()
        }
    }
}

/// What turning it off can't do, said before it's on.
struct UsageNote: View {
    var body: some View {
        Text("Nothing says who you are, so counts already shared can’t be found and deleted.")
            .font(WholeType.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// "See what's shared": today's real counts once sharing is on, or an example.
struct UsageSheet: View {
    @Bindable var model = UsageModel.shared

    var body: some View {
        let today = model.isSharing ? model.recorder.today : nil
        VStack(spacing: 0) {
            UsageMessage(
                report: today ?? .example, title: today == nil ? "An example day" : "Today so far",
                sharing: model.isSharing)
            VStack(alignment: .leading, spacing: WholeMetrics.inset) {
                UsageNote()
                HStack {
                    Toggle("Share anonymous usage", isOn: $model.isSharing)
                        .toggleStyle(.switch).controlSize(.small).font(WholeType.body).clickPointer()
                    Spacer(minLength: 0)
                    Button("Done") { model.presented = false }
                        .buttonStyle(.capsule(.primary)).keyboardShortcut(.defaultAction)
                }
            }
            .padding([.horizontal, .bottom], WholeMetrics.blockGap)
        }
        .frame(width: UsageMessage.width)
        .focusEffectDisabled()
        .observeWholeAppearance()
        #if DEBUG
            .overlay { DebugPointerShown(inSheet: true) }
        #endif
    }
}

/// The popover's one question, over its footer, for whoever set Whole up before the onboarding had it. Either answer folds
/// it for good; a yes says thanks first, in the same room.
struct UsageQuestion: View {
    let model: UsageModel
    /// Shows all of it, in the window.
    let see: () -> Void

    var body: some View {
        // Until it's folded, whichever way it was answered.
        let thanked = model.question != .open && model.isSharing
        VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: WholeMetrics.inset) {
                VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                    Text("Help improve Whole?").font(WholeType.title)
                    Text("Share a few anonymous counts a day. Never your files, app names or captured text.")
                        .font(WholeType.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: WholeMetrics.rowGap) {
                    Button("See what’s shared", action: see).buttonStyle(.inlineQuiet).font(WholeType.label)
                        .padding(.leading, -InlineButtonStyle.padding.width)
                    Spacer(minLength: 0)
                    Button("No Thanks") { model.answer(false) }.buttonStyle(.capsule(.quiet))
                    Button("Share") { model.answer(true) }.buttonStyle(.capsule(.primary))
                }
            }
            .opacity(thanked ? 0 : 1)
            .disabled(model.question != .open)
            .overlay { if thanked { thanks.transition(WholeMotion.meltTransition) } }
            .padding(PanelGrid.content)
            .wholeAnimation(WholeMotion.melt, value: thanked)
        }
        .frame(width: PanelGrid.width)
    }

    private var thanks: some View {
        VStack(spacing: WholeMetrics.lineGap) {
            HStack(spacing: WholeMetrics.edgeInset) {
                DrawnSymbol(name: "checkmark").foregroundStyle(WholeColors.granted)
                Text("Thank you")
            }
            .font(WholeType.title)
            Text("You can turn it off in Settings.").font(WholeType.caption).foregroundStyle(.secondary)
        }
    }
}
