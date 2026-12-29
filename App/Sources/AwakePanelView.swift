import AppKit
import SwiftUI
import WholeKit

/// The popover's Awake section (docs/design/README.md, "Keep awake"), under `PopoverView`'s header: Keep awake's gauge
/// in the gauges' row, its lengths and its action beside it, and under the shared divider, whether it also keeps the
/// Mac awake with the lid closed. The header, the divider under the first row and the footer are `PopoverView`'s.
///
/// - **The gauge** (`AwakeGauge`) is the time left: its ring empties as the time runs out, the number in the middle
///   is the time left, rounded up. Until stopped, the ring is full with `∞`; off, it's unlit with a resting cup. A
///   display while running; clickable to start while off.
/// - **The lengths** (`ChoiceGrid`): 15 min, 30 min, 1 h, 2 h, until stopped and a custom length. While Keep awake
///   runs, three pills add 15 minutes, 30 minutes or an hour without restarting its assertions or its lid hold.
/// - **The action line:** on the left, when it ends (`Until 15:45`), since when it runs until stopped, or that the
///   Mac sleeps as usual; on the right **Start ↩** or **Stop ⌘ .**, a footer's shortcut button (no capsule).
/// - **The lid row** (`SwitchRow`): the switch is remembered, and while Keep awake runs it holds or lets go at once.
///   Its line says what it does now, and when the helper needs allowing, opens System Settings.
///
/// It reads nothing on its own and adds nothing to the sampling clock: the time left redraws only when its text or a
/// tick changes (`AwakeSchedule`), and only while the section shows.
struct AwakePanelView: View {
    let awake: AwakeModel
    var onResize: (CGSize) -> Void = { _ in }
    /// The first row's height, where `PopoverView` draws the divider under it.
    var onFirstRow: (CGFloat) -> Void = { _ in }

    static let start = KeyboardShortcut(.return, modifiers: [])
    static let stop = KeyboardShortcut(".", modifiers: .command)

    @State private var customEditing = false
    @State private var draft: String?
    @State private var ruler = AwakeRulerScroll()
    private var invalidDraft: Bool { draft != nil && draft.flatMap(AwakeRuler.parse) == nil }

    private func startSession() {
        if let draft {
            guard let minutes = AwakeRuler.parse(draft) else { return }
            awake.select(.minutes(minutes))
            self.draft = nil
        } else if customEditing {
            ruler.commit()
        }
        awake.start()
    }

    var body: some View {
        let snapshot = awake.snapshot
        VStack(spacing: 0) {
            hero(snapshot)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { onFirstRow($0) }
            // `PopoverView` draws this divider for every section, so it stays through a switch: it keeps its place.
            Divider().hidden()
            lidRow(snapshot)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: PanelGrid.width)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            onResize(CGSize(width: PanelGrid.width, height: height))
        }
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        // Back from System Settings with the helper allowed: the lid is held without another click.
        .onAppear { awake.retryLid() }
    }

    // MARK: The first row

    /// The gauge in the CPU gauge's place and size, the lengths and the action in the room the other two cards take.
    /// The right column fills exactly the gauge card's height: its choices lead, and the action sits at its bottom,
    /// aligned as Network's test line is. Switching between two rows, one row or the custom editor never resizes it.
    private func hero(_ snapshot: KeepAwakeCoordinator.Snapshot) -> some View {
        HStack(spacing: PanelGrid.cardGap) {
            AwakeGauge(session: snapshot.session, start: snapshot.isOn || invalidDraft ? nil : { startSession() })
                .frame(width: PanelGrid.cardWidth)
            VStack(alignment: .leading, spacing: 0) {
                choices(snapshot)
                Spacer(minLength: PanelGrid.actionGap)
                actionLine(snapshot)
            }
            // The lengths, the custom picker and the Start/Stop keycaps between the content edges (`PanelGrid`), as the
            // Network's figures and the footer are.
            .padding(.horizontal, PanelGrid.surfacePadding)
            .padding(.top, GaugeView.topPadding)
            // Aligns the action line's text baseline with the gauge's Off/On label below the ring.
            .padding(.bottom, GaugeView.bottomPadding - WholeMetrics.lineGap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(PanelGrid.surface)
    }

    @ViewBuilder private func choices(_ snapshot: KeepAwakeCoordinator.Snapshot) -> some View {
        ZStack(alignment: .topLeading) {
            if customEditing, !snapshot.isOn, case .minutes(let minutes) = awake.duration {
                AwakeCustomDuration(minutes: minutes, draft: $draft, ruler: ruler) {
                    awake.select(.minutes($0))
                } cancel: {
                    customEditing = false
                }
                .transition(.opacity)
            } else if snapshot.isOn {
                runningChoices(snapshot)
                    .transition(.opacity)
            } else {
                ChoiceGrid(
                    items: presetItems, columns: 3,
                    selection: presetSelection, label: "Keep awake for",
                    onSelect: { choice in
                        switch choice {
                        case .preset(let duration): awake.select(duration)
                        case .custom:
                            customEditing = true
                            // The editor's initial values are already the chosen length, even without a scroll or click.
                            awake.select(Self.customInitial(from: awake.duration))
                        }
                    },
                    onDoubleSelect: { choice in
                        if case .preset(let duration) = choice {
                            awake.select(duration)
                            awake.start()
                        }
                    }
                )
                .transition(.opacity)
            }
        }
        .wholeAnimation(WholeMotion.swap, value: customEditing)
        .wholeAnimation(WholeMotion.swap, value: snapshot.isOn)
        .onChange(of: snapshot.isOn) { _, isOn in if isOn { customEditing = false; draft = nil } }
    }

    /// While Keep awake runs: timed sessions offer a titled row of add-time pills centered in the two-row slot;
    /// indefinite sessions show a calm status note instead of disabled pills over empty space.
    @ViewBuilder private func runningChoices(_ snapshot: KeepAwakeCoordinator.Snapshot) -> some View {
        if snapshot.session?.endsAt != nil {
            VStack(alignment: .leading, spacing: WholeMetrics.chartGap) {
                Text("Add time")
                    .font(WholeType.label)
                    .foregroundStyle(.secondary)
                ChoiceGrid(
                    items: awake.presets[.extend].compactMap { choice -> ChoiceGrid<Int>.Item? in
                        guard case .preset(.minutes(let minutes)) = choice else { return nil }
                        return .init(value: minutes, title: "+\(choice.title)")
                    },
                    columns: 3, selection: nil, label: "Add time", onSelect: { awake.extend(by: $0) }
                )
            }

        } else {
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text("Awake until stopped")
                    .font(WholeType.label)
                    .foregroundStyle(.primary)
                Text(
                    awake.activeLidClosed && snapshot.lid == .holding
                        ? "Lid hold on. Display idle sleep blocked." : "Mac stays awake with no timer."
                )
                .font(WholeType.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var presetSelection: AwakePresets.Choice {
        let choice = AwakePresets.Choice.preset(awake.duration)
        return awake.presets[.start].contains(choice) ? choice : .custom
    }

    private var presetItems: [ChoiceGrid<AwakePresets.Choice>.Item] {
        awake.presets[.start].map { choice in
            let label: AwakePresets.Choice =
                choice == .custom && presetSelection == .custom
                ? .preset(awake.duration) : choice
            return .init(value: choice, title: label.title, symbol: choice == .preset(.indefinitely) ? "infinity" : nil)
        }
    }

    private static func customInitial(from duration: AwakeDuration) -> AwakeDuration {
        guard case .minutes(let minutes) = duration else { return .minutes(60) }
        return .minutes(min(max(minutes, 1), AwakeDuration.maximum))
    }

    /// When it ends or since when it runs, or that the Mac sleeps as usual, Rounded and secondary; then Start or Stop.
    private func actionLine(_ snapshot: KeepAwakeCoordinator.Snapshot) -> some View {
        HStack(spacing: WholeMetrics.boxGap) {
            Text(actionStatus(snapshot))
                .font(WholeType.label)
                .monospacedDigit()
                .foregroundStyle(snapshot.failed ? AnyShapeStyle(WholeColors.errorText) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .contentTransition(.opacity)
                .wholeAnimation(WholeMotion.swap, value: actionStatus(snapshot))
            Spacer(minLength: 0)
            Group {
                if snapshot.isOn {
                    ShortcutButton("Stop", shortcut: Self.stop) { awake.stop() }
                } else {
                    ShortcutButton("Start", shortcut: Self.start, bindsShortcut: draft == nil) { startSession() }
                        .disabled(invalidDraft)
                }
            }
            .fixedSize()
        }
        // The keycaps' height, whichever button shows, so the row doesn't move between them.
        .frame(minHeight: Keycap.size)
    }

    private func actionStatus(_ snapshot: KeepAwakeCoordinator.Snapshot) -> String {
        if snapshot.failed { return "Couldn’t start" }
        guard snapshot.isOn else { return "Sleeps as usual" }
        if awake.activeLidClosed && snapshot.lid == .holding { return "Lid stay-awake on" }
        return snapshot.session?.endsAt == nil ? "No timer" : "Keeping awake"
    }

    // MARK: The lid

    private func lidRow(_ snapshot: KeepAwakeCoordinator.Snapshot) -> some View {
        SwitchRow(
            symbol: "laptopcomputer", title: "Stay awake with the lid closed",
            isOn: Binding(get: { awake.activeLidClosed }, set: { awake.setLidClosed($0) })
        ) {
            lidDetail(snapshot)
        }
        .disabled(!awake.hasLidHelper)
    }

    @ViewBuilder private func lidDetail(_ snapshot: KeepAwakeCoordinator.Snapshot) -> some View {
        let lidClosed = awake.activeLidClosed
        if !awake.hasLidHelper {
            Text(AwakePresentation.lidMissing)
        } else if lidClosed && snapshot.isOn && snapshot.lid == .needsApproval {
            // The sentence, then its action on a line of its own, lined up with it (the inline button's padding drawn
            // outside the text's edge), so neither wraps around the other.
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text("Allow \(AppIdentity.name) in Login Items.")
                    .foregroundStyle(WholeColors.warningText)
                Button("Open Settings…") { awake.openLoginItems() }
                    .buttonStyle(.inline)
                    .padding(.horizontal, -InlineButtonStyle.padding.width)
                    .padding(.vertical, -InlineButtonStyle.padding.height)
            }
        } else {
            Text(AwakePresentation.lidLine(lidClosed: lidClosed, snapshot: snapshot))
                .foregroundStyle(Self.lidInk(snapshot))
                .lineLimit(1)
                .contentTransition(.opacity)
                .wholeAnimation(WholeMotion.swap, value: Self.lidLine(lidClosed: lidClosed, snapshot: snapshot))
        }
    }

    private static func lidInk(_ snapshot: KeepAwakeCoordinator.Snapshot) -> AnyShapeStyle {
        switch snapshot.lid {
        case .unavailable: AnyShapeStyle(WholeColors.errorText)
        case .lowBattery: AnyShapeStyle(WholeColors.warningText)
        default: AnyShapeStyle(.secondary)
        }
    }

    /// What the lid does now, in one short sentence (`AwakePresentation`, tested in WholeKit).
    static func lidLine(lidClosed: Bool, snapshot: KeepAwakeCoordinator.Snapshot) -> String {
        guard lidClosed else { return "Closing the lid sleeps the Mac." }
        guard snapshot.isOn else { return "Closing the lid sleeps the Mac until started." }
        switch snapshot.lid {
        case .holding: return "Lid hold on. Display idle sleep blocked."
        case .lowBattery: return "Battery at or below \(PowerSource.lowBatteryPercent)%: lid sleeps Mac."
        case .unavailable: return "\(AppIdentity.name)’s helper couldn’t be reached."
        case .needsApproval: return "Allow \(AppIdentity.name) in Login Items."
        case .starting, .off: return "Starting…"
        }
    }
}

/// Keep awake's gauge: the CPU gauge's ring (`GaugeTicks`), sizes and paddings, in the awake ramp (one gold,
/// brightening along the arc: `WholeColors.awake(at:)`). Timed, it's lit to the share of the length left and
/// empties as it runs out; inside, the time left in the value style (`1:24`, `42`, `40`: rounded up, never 0) with its
/// unit (`h`, `min`, `s`) in the arc's open bottom, where the CPU's temperature goes, and under the ring `On`. Until
/// stopped, every tick is lit, `∞` inside and `On` under it. Off, the ring is unlit with a resting cup, `Off` under
/// it. A display while running; clickable to start while off.
///
/// Starting, the ring sweeps on in gold behind a soft edge while the cup blurs into the time; stopping or ending, it
/// winds back and the cup returns (`SweepTicks`, `WholeMotion.melt`).
///
/// It redraws only when what it shows changes (`AwakeSchedule`): when the number's text or the lit count would, so once
/// a minute or less, then every second in the last minute. Nothing while it's off or until stopped.
struct AwakeGauge: View {
    let session: KeepAwakeCoordinator.Session?
    var start: (() -> Void)? = nil
    @Environment(\.wholeTheme) private var theme
    @State private var hovered = false

    var body: some View {
        // One button and one timeline, running or not, so a start and a stop move what's there instead of replacing it.
        TimelineView(AwakeSchedule(startedAt: session?.startedAt, endsAt: session?.endsAt)) { context in
            let now = session.map { max($0.startedAt, context.date) } ?? context.date
            let reading = AwakeReading(session: session, now: now)
            Button {
                start?()
            } label: {
                gauge(reading)
                    .modifier(ChartGaugeHighlight(hovered: canStart))
                    .contentShape(theme.shape(.card)).focusRing(theme.shape(.card))
            }
            .buttonStyle(.still)
            .disabled(start == nil)
            .pointerOver { hovered = $0 }
            .accessibilityRemoveTraits(start == nil ? .isButton : [])
            .accessibilityLabel(start == nil ? "Keep awake" : "Start Keep Awake")
            .accessibilityValue(reading.spoken)
        }
    }

    /// Under the pointer while a click would start it.
    private var canStart: Bool { hovered && start != nil }

    private func gauge(_ reading: AwakeReading) -> some View {
        return VStack(spacing: GaugeView.titleGap) {
            dial(reading)
            let subtitle =
                session?.span ?? reading.title
            Text(subtitle)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                .font(WholeType.label)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .wholeAnimation(WholeMotion.swap, value: subtitle)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, GaugeView.topPadding)
        .padding(.bottom, GaugeView.bottomPadding)
    }

    /// Also used by the guide with a fixed reading, without starting a timeline.
    func dial(_ reading: AwakeReading) -> some View {
        ZStack {
            SweepTicks(share: reading.share, ramp: .awake)
            ZStack {
                center(reading)
                if let unit = reading.unit {
                    Text(mono: unit, WholeType.Mono.caption)
                        .foregroundStyle(.secondary)
                        .offset(y: GaugeView.size * 0.37)
                        .transition(.opacity)
                }
            }
            .wholeAnimation(WholeMotion.melt, value: reading.center.kind)
        }
        .frame(width: GaugeView.size, height: GaugeView.size)
    }

    @ViewBuilder private func center(_ reading: AwakeReading) -> some View {
        switch reading.center {
        case .off:
            ZStack {
                if canStart {
                    Text("Start").font(WholeType.title).transition(.opacity)
                } else {
                    Image(systemName: "cup.and.saucer").font(WholeType.value).foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            .wholeAnimation(WholeMotion.swap, value: canStart)
            .transition(WholeMotion.meltTransition)
        case .forever:
            Image(systemName: "infinity")
                .font(WholeType.value)
                .transition(WholeMotion.meltTransition)
        case .left(let value):
            Text(value)
                .font(WholeType.value)
                .monospacedDigit()
                .gaugeCenterFit()
                .contentTransition(.numericText(countsDown: true))
                .liveAnimation(value)
                .transition(WholeMotion.meltTransition)
        }
    }
}

private struct ChartGaugeHighlight: ViewModifier {
    let hovered: Bool
    @Environment(\.wholeTheme) private var theme
    @Environment(\.controlPressed) private var pressed
    func body(content: Content) -> some View {
        content.background(
            HighlightFill(
                theme.shape(.card), fill: WholeFill.highlight(selected: false, hovered: hovered, pressed: pressed)))
    }
}

/// The duration ruler's motion (`AwakeRulerMotion`), driven by the trackpad, a drag and the display's own clock. Only the
/// ruler and its number redraw while it moves: the length is saved (`onRest`) once it stops.
@Observable final class AwakeRulerScroll {
    private(set) var motion = AwakeRulerMotion(minutes: 60)
    @ObservationIgnored var onRest: (Int) -> Void = { _ in }
    /// Touching the ruler takes over from a typed draft.
    @ObservationIgnored var onTouch: () -> Void = {}
    /// Points between two marks.
    @ObservationIgnored var pitch: CGFloat = 8
    @ObservationIgnored fileprivate weak var view: NSView?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last = 0.0
    @ObservationIgnored private var ticked = 60 / AwakeRuler.minutesPerTick

    /// Follows a length set elsewhere, without moving there.
    func show(_ minutes: Int) {
        guard motion.minutes != minutes || motion.isMoving else { return }
        update { $0 = AwakeRulerMotion(minutes: minutes) }
    }

    /// Stops and saves the length shown, or the one it's on its way to when that was asked for (typed, a key), for
    /// Start and Back.
    func commit() {
        guard motion.isMoving else { return }
        let minutes = motion.destination
        update { $0 = AwakeRulerMotion(minutes: minutes) }
        onRest(minutes)
    }

    func go(to minutes: Int) { change { $0.go(to: minutes) } }
    func step(by minutes: Int) { change { $0.go(to: $0.destination + minutes) } }
    func step(marks: Int) { change { $0.go(to: $0.mark(after: marks)) } }
    func grab() { change { $0.grab() } }
    func drag(to points: CGFloat) { change { $0.drag(to: points, pitch: pitch) } }
    func release(velocity: CGFloat) { change { $0.release(velocity: velocity, pitch: pitch) } }

    func touch(at time: Double) { change { $0.touch(at: time) } }
    func scroll(by points: CGFloat, at time: Double, momentum: Bool) {
        change { $0.scroll(by: points, pitch: pitch, at: time, momentum: momentum) }
    }
    func endScroll(momentum: Bool) { change { $0.endScroll(momentum: momentum) } }

    private func change(_ move: (inout AwakeRulerMotion) -> Void) {
        onTouch()
        let clocked = link != nil
        update {
            $0.reduced = ReduceMotion.isOn || WholeMotion.isReduced
            move(&$0)
        }
        // The clock picks up from this event, so the frame it starts in doesn't move twice.
        if !clocked { last = CACurrentMediaTime() }
    }

    private func update(_ move: (inout AwakeRulerMotion) -> Void) {
        let was = motion.isMoving
        var next = motion
        move(&next)
        if next != motion { motion = next }
        tap()
        if motion.needsFrames {
            if link == nil, let view {
                link = view.displayLink(target: self, selector: #selector(frame))
                link?.add(to: .main, forMode: .common)
            }
        } else {
            stop()
        }
        if was, !motion.isMoving { onRest(motion.minutes) }
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = max(link.targetTimestamp, last)
        let interval = now - last
        last = now
        update { $0.advance(by: interval) }
    }

    fileprivate func stop() {
        link?.invalidate()
        link = nil
    }

    /// A detent under the fingers: every mark while it's slow enough to feel each one, only the hours when fast.
    private func tap() {
        let mark = Int((motion.position / AwakeRulerMotion.step).rounded())
        defer { ticked = mark }
        guard mark != ticked, motion.phase == .held else { return }
        let hour = 60 / AwakeRuler.minutesPerTick
        let slow = abs(motion.velocity) < 15 * AwakeRulerMotion.step
        guard slow || mark / hour != ticked / hour else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted)
    }
}

/// The preset grid's two rows, with Back centered over the Return keycap.
struct AwakeCustomDuration: View {
    let minutes: Int
    @Binding var draft: String?
    let ruler: AwakeRulerScroll
    let change: (Int) -> Void
    let cancel: () -> Void
    @FocusState private var typing: Bool
    @State private var hovering = false
    @GestureState private var dragging = false

    private var invalid: Bool { draft != nil && draft.flatMap(AwakeRuler.parse) == nil }

    var body: some View {
        HStack(alignment: .bottom, spacing: WholeMetrics.edgeInset) {
            VStack(spacing: 0) {
                entry.frame(height: SegmentButtonStyle.gridRowHeight)
                scale
            }
            .background(RulerScrollCatcher(ruler: ruler))
            Button(action: back) {
                Image(systemName: "chevron.left").font(WholeType.chevron)
                    .frame(width: Keycap.size, height: Keycap.size)
                    .background(Circle().fill(hovering ? WholeFill.surface : .clear))
                    .frame(height: SegmentButtonStyle.gridRowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.still).clickPointer()
            .pointerOver { hovering = $0 }
            // The ticks sit at the second row's center before the inter-row gap.
            .padding(.bottom, ChoiceGrid<AwakeDuration>.gap)
            .accessibilityLabel("Back to presets")
            .keyboardShortcut(typing ? nil : .cancelAction)
        }
        .frame(height: AwakeTimePicker.height)
        .onAppear {
            ruler.show(minutes)
            ruler.onRest = change
            ruler.onTouch = { if draft != nil { finish() } }
        }
        .onDisappear {
            ruler.commit()
            ruler.onTouch = {}
        }
        .onChange(of: minutes) { _, minutes in if !ruler.motion.isMoving { ruler.show(minutes) } }
        // A drag the system takes away ends without a release.
        .onChange(of: dragging) { _, dragging in
            if !dragging, ruler.motion.phase == .held { ruler.release(velocity: 0) }
        }
    }

    private var entry: some View {
        Group {
            if draft != nil {
                TextField("Duration", text: Binding(get: { draft ?? "" }, set: { draft = $0 }))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .frame(height: SegmentButtonStyle.gridRowHeight)
                    .focused($typing)
                    .onAppear { typing = true }
                    .onSubmit { if !invalid { finish() } }
                    .onExitCommand { draft = nil }
                    .onChange(of: typing) { _, active in if !active { finish() } }
                    .foregroundStyle(invalid ? AnyShapeStyle(WholeColors.errorText) : AnyShapeStyle(.primary))
                    .accessibilityHint("Enter minutes or hours and minutes, up to 168 hours")
            } else {
                Button {
                    ruler.commit()
                    draft = AwakeRuler.label(ruler.motion.minutes)
                } label: {
                    Text(AwakeRuler.label(ruler.motion.minutes)).lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.still).clickPointer()
                .accessibilityHint("Edit duration")
            }
        }
        .font(WholeType.headline).monospacedDigit()
    }

    private func finish() {
        let next = draft.flatMap(AwakeRuler.parse)
        draft = nil
        if let next { ruler.go(to: next) }
    }

    private func back() {
        if let next = draft.flatMap(AwakeRuler.parse) { change(next) }
        draft = nil
        ruler.commit()
        cancel()
    }

    private var scale: some View {
        GeometryReader { proxy in
            let pitch = max(WholeMetrics.hairlineWidth, proxy.size.width / CGFloat(AwakeRuler.visibleIntervals))
            ticks(center: ruler.motion.position, speed: abs(ruler.motion.velocity), pitch: pitch)
                .frame(width: proxy.size.width, height: proxy.size.height + WholeMetrics.edgeInset)
                .contentShape(Rectangle())
                .gesture(
                    // From the press itself, so it catches a moving ruler.
                    DragGesture(minimumDistance: 0)
                        .updating($dragging) { _, dragging, _ in dragging = true }
                        .onChanged { drag in
                            if drag.translation == .zero {
                                ruler.grab()
                            } else {
                                ruler.drag(to: -drag.translation.width)
                            }
                        }
                        .onEnded { ruler.release(velocity: -$0.velocity.width) }
                )
                .onChange(of: pitch, initial: true) { _, pitch in ruler.pitch = pitch }
        }
        .focusable()
        .onKeyPress(.leftArrow) {
            ruler.step(marks: -1); return .handled
        }
        .onKeyPress(.rightArrow) {
            ruler.step(marks: 1); return .handled
        }
        .onKeyPress(.upArrow) {
            ruler.step(by: 1); return .handled
        }
        .onKeyPress(.downArrow) {
            ruler.step(by: -1); return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Duration")
        .accessibilityValue(AwakeRuler.label(ruler.motion.minutes))
        .accessibilityAdjustableAction { ruler.step(by: $0 == .increment ? 1 : -1) }
    }

    /// The short marks fade at speed: a mark that crosses half the gap in a frame seems to stand still or run backward.
    private func ticks(center: CGFloat, speed: CGFloat, pitch: CGFloat) -> some View {
        let blur = min(max((speed / AwakeRulerMotion.step - 15) / 45, 0), 1)
        return Canvas { context, size in
            let middle = size.width / 2
            let axis = SegmentButtonStyle.gridRowHeight / 2
            let unit = CGFloat(AwakeRuler.minutesPerTick)
            let radius = AwakeRuler.visibleIntervals / 2 + 1
            let nearest = Int((center / unit).rounded())
            for index in (nearest - radius)...(nearest + radius) {
                let minute = index * AwakeRuler.minutesPerTick
                guard (0...AwakeDuration.maximum).contains(minute) else { continue }
                let x = middle + (CGFloat(index) - center / unit) * pitch
                if abs(x - middle) > pitch / 3 {
                    let major = minute.isMultiple(of: 30)
                    let quarter = minute.isMultiple(of: 15)
                    let height = major ? WholeMetrics.iconGap : quarter ? WholeMetrics.statGap : WholeMetrics.edgeInset
                    let width = WholeMetrics.lineGap
                    let rect = CGRect(x: x - width / 2, y: axis - height / 2, width: width, height: height)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: width / 2),
                        with: .color(.primary.opacity(major ? 0.55 : (quarter ? 0.35 : 0.24) * (1 - 0.7 * blur))))
                }
                if minute > 0 && (minute.isMultiple(of: 60) || minute == 30) {
                    let label = Text(minute == 30 ? "30 min" : "\(minute / 60)h").font(WholeType.caption)
                        .foregroundStyle(.secondary)
                    // Fade the whole label before an edge would cut through its text.
                    let resolved = context.resolve(label)
                    let clearance = min(x, size.width - x) - resolved.measure(in: size).width / 2
                    guard clearance > 0 else { continue }
                    var text = context
                    text.opacity = min(1, clearance / pitch)
                    text.draw(resolved, at: CGPoint(x: x, y: size.height - WholeMetrics.edgeInset), anchor: .center)
                }
            }
            let width = WholeMetrics.lineGap + WholeMetrics.hairlineWidth
            let rect = CGRect(
                x: middle - width / 2, y: axis - WholeMetrics.inset / 2, width: width, height: WholeMetrics.inset)
            context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(WholeColors.awake(at: 0.25)))
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                    .init(color: .black, location: 0.86), .init(color: .clear, location: 1),
                ], startPoint: .leading, endPoint: .trailing))
    }
}

/// The separate hours and minutes steppers used in Settings.
struct AwakeTimePicker: View {
    @Environment(\.wholeTheme) private var theme
    let minutes: Int
    let change: (Int) -> Void

    static let height = 2 * SegmentButtonStyle.gridRowHeight + ChoiceGrid<AwakeDuration>.gap

    var body: some View {
        let shape = theme.shape(.card)
        HStack(spacing: WholeMetrics.edgeInset) {
            part(.hours)
            Rectangle().fill(WholeColors.hairline)
                .frame(width: WholeMetrics.hairlineWidth, height: SegmentButtonStyle.gridRowHeight)
            part(.minutes)
        }
        .padding(.horizontal, WholeMetrics.edgeInset)
        .frame(height: Self.height)
        .background(shape.fill(WholeFill.surface))
        .overlay(
            shape.strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth).allowsHitTesting(false))
    }

    private func part(_ component: AwakeDuration.Component) -> some View {
        DurationPart(component: component, minutes: minutes) { delta in
            let next = component.adjust(minutes, by: delta)
            if minutes != next { change(next) }
        }
    }
}

private struct DurationPart: View {
    @Environment(\.wholeTheme) private var theme
    let component: AwakeDuration.Component
    let minutes: Int
    let onStep: (Int) -> Void
    @State private var hoveredStep: Int?
    private var hours: Bool { component == .hours }
    private var value: Int { hours ? minutes / 60 : minutes % 60 }
    private var label: String { hours ? "Hours" : "Minutes" }
    private var unit: String { hours ? "h" : "min" }

    var body: some View {
        let shape = theme.shape(.row)
        let jumps = component.quickChoices(for: minutes)
        HStack(spacing: 0) {
            Menu {
                ForEach(jumps, id: \.self) { number in
                    Button {
                        onStep(number - value)
                    } label: {
                        if number == value {
                            Label("\(number) \(unit)", systemImage: "checkmark")
                        } else {
                            Text("\(number) \(unit)")
                        }
                    }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.lineGap) {
                    Text(hours ? String(value) : String(format: "%02d", value))
                        .font(WholeType.value).monospacedDigit()
                        .contentTransition(WholeMotion.stepTransition(value: Double(value)))
                        .wholeAnimation(WholeMotion.step, value: value)
                    Text(unit).font(WholeType.unit).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.still).menuIndicator(.hidden)
            .disabled(jumps.count < 2)
            .clickPointer()
            VStack(spacing: 0) {
                stepButton(1)
                stepButton(-1)
            }
        }
        .frame(maxWidth: .infinity)
        .focusable()
        .onKeyPress(.upArrow) {
            onStep(1); return .handled
        }
        .onKeyPress(.downArrow) {
            onStep(-1); return .handled
        }
        .focusRing(shape)
        .contentShape(shape)
        .background(ScrollWheelCatcher(onStep: onStep))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(value) \(unit)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onStep(1)
            case .decrement: onStep(-1)
            @unknown default: break
            }
        }
    }

    private func stepButton(_ delta: Int) -> some View {
        Button {
            onStep(delta)
        } label: {
            Image(systemName: delta > 0 ? "chevron.up" : "chevron.down")
                .font(WholeType.chevron)
                .imageScale(.small)
                .foregroundStyle(hoveredStep == delta ? .primary : .secondary)
                .frame(
                    width: WholeMetrics.chevronSlot,
                    height: SegmentButtonStyle.gridRowHeight
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.still)
        .pointerOver { over in if over { hoveredStep = delta } else if hoveredStep == delta { hoveredStep = nil } }
        .buttonRepeatBehavior(.enabled)
        .focusable(false)
        .disabled(component.adjust(minutes, by: delta) == minutes)
        .accessibilityLabel(delta > 0 ? "Increase \(label)" : "Decrease \(label)")
    }
}

/// Captures vertical scroll-wheel and trackpad scroll gestures over its bounds without blocking clicks.
private struct ScrollWheelCatcher: NSViewRepresentable {
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> ScrollWheelView {
        ScrollWheelView(onStep: onStep)
    }

    func updateNSView(_ view: ScrollWheelView, context: Context) {
        view.onStep = onStep
    }

    static func dismantleNSView(_ view: ScrollWheelView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class ScrollWheelView: NSView {
        var onStep: (Int) -> Void
        private var monitor: Any?
        private var accumulator: CGFloat = 0
        /// Trackpad scroll travel (in points) required for one numeric step.
        private static let preciseStep: CGFloat = 12

        init(onStep: @escaping (Int) -> Void) {
            self.onStep = onStep
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.handle(event) else { return event }
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            accumulator = 0
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else { return false }
            // Ignore inertia tail so a quick flick doesn't overshoot hours or minutes.
            guard event.momentumPhase.isEmpty else { return true }

            if event.hasPreciseScrollingDeltas {
                if event.phase == .ended || event.phase == .cancelled {
                    accumulator = 0
                    return true
                }
                accumulator += event.scrollingDeltaY
                let steps = Int(accumulator / Self.preciseStep)
                if steps != 0 {
                    accumulator -= CGFloat(steps) * Self.preciseStep
                    onStep(steps)
                }
            } else if event.scrollingDeltaY != 0 {
                onStep(event.scrollingDeltaY > 0 ? 1 : -1)
            }
            return true
        }
    }
}

/// Hands the trackpad's and the wheel's events over the editor to its ruler, sideways and up or down. A swipe that starts
/// here stays here until its momentum ends, wherever the pointer goes, and keeps the direction it started in.
private struct RulerScrollCatcher: NSViewRepresentable {
    let ruler: AwakeRulerScroll

    func makeNSView(context: Context) -> Catcher { Catcher(ruler: ruler) }
    func updateNSView(_ view: Catcher, context: Context) {}
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stopMonitoring() }

    final class Catcher: NSView {
        private let ruler: AwakeRulerScroll
        private var monitor: Any?
        /// The swipe under way started here.
        private var latched = false
        private var sideways: Bool?

        init(ruler: AwakeRulerScroll) {
            self.ruler = ruler
            super.init(frame: .zero)
            ruler.view = self
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return stopMonitoring() }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let inside = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                return self.handle(event, inside: inside) ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            latched = false
            ruler.stop()
        }

        func handle(_ event: NSEvent, inside: Bool) -> Bool {
            if event.phase.isEmpty, event.momentumPhase.isEmpty { return inside && notch(event) }
            if event.phase.contains(.mayBegin) || event.phase.contains(.began) {
                // Fingers resting come before the swipe: the same touch, already begun.
                if event.phase.contains(.mayBegin) || !latched || ruler.motion.phase != .held {
                    latched = inside
                    if latched { ruler.touch(at: event.timestamp) }
                }
                sideways = nil
            }
            guard latched else { return false }
            if !event.phase.isDisjoint(with: [.ended, .cancelled]) {
                ruler.endScroll(momentum: false)
            } else if event.momentumPhase.contains(.ended) {
                ruler.endScroll(momentum: true)
                latched = false
            } else if let points = travel(event) {
                ruler.scroll(by: points, at: event.timestamp, momentum: !event.momentumPhase.isEmpty)
            }
            return true
        }

        /// The swipe's points toward more time: the ruler goes with the fingers sideways, as when it's dragged, and up
        /// or down as the hours and minutes in Settings do. Its first clear movement picks which.
        private func travel(_ event: NSEvent) -> CGFloat? {
            let (x, y) = (event.scrollingDeltaX, event.scrollingDeltaY)
            guard x != 0 || y != 0 else { return nil }
            if sideways == nil { sideways = abs(x) > abs(y) }
            return sideways == true ? -x : y
        }

        /// A wheel without momentum: a mark for each notch, more when it's spun fast (the system's own acceleration).
        private func notch(_ event: NSEvent) -> Bool {
            let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : -event.scrollingDeltaX
            guard delta != 0 else { return true }
            let points = event.hasPreciseScrollingDeltas ? delta / ruler.pitch : delta
            let marks = max(1, Int(abs(points).rounded()))
            ruler.step(marks: delta > 0 ? marks : -marks)
            return true
        }
    }
}

#if DEBUG
    extension RulerScrollCatcher.Catcher: DebugSwipeTarget {
        func debugSwipe(_ event: NSEvent) { _ = handle(event, inside: true) }
        var debugPosition: Double { ruler.motion.position }
    }
#endif

/// What `AwakeGauge` shows at a moment: pure, so the Gallery and the schedule agree with it.
struct AwakeReading: Equatable {
    enum Center: Equatable {
        case off, forever
        case left(String)

        /// What stands there, whatever time it says: a change of it is a start or a stop.
        enum Kind { case off, forever, left }
        var kind: Kind {
            switch self {
            case .off: .off
            case .forever: .forever
            case .left: .left
            }
        }
    }

    let share: Double?
    let center: Center
    let unit: String?
    let title: String
    let spoken: String

    init(session: KeepAwakeCoordinator.Session?, now: Date) {
        guard let session else {
            (share, center, unit, title, spoken) = (nil, .off, nil, "Off", "Off")
            return
        }
        guard let endsAt = session.endsAt else {
            (share, center, unit, title, spoken) = (1, .forever, nil, "On", "On until stopped")
            return
        }
        let total = max(endsAt.timeIntervalSince(session.startedAt), 1)
        let left = max(endsAt.timeIntervalSince(now), 0)
        let parts = AwakeFormat.remaining(left)
        share = left / total
        center = .left(parts.value)
        unit = parts.unit
        title = "On"
        spoken = AwakeFormat.remainingWords(left)
    }
}

/// When the gauge's time left needs drawing again: the next change of its text (`AwakeFormat.nextChange`) or of its
/// lit ticks (each `length / ticks`), whichever comes first, until the end. A `TimelineView` wakes only at these.
struct AwakeSchedule: TimelineSchedule {
    let startedAt: Date?
    /// Nil while it's off or until stopped: nothing to count down, so it never wakes.
    let endsAt: Date?

    func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
        guard let startedAt, let endsAt else { return AnySequence([startDate]) }
        let total = max(endsAt.timeIntervalSince(startedAt), 1)
        let step = total / Double(MonitorGauge.ticks)
        return AnySequence(
            sequence(first: startDate) { date in
                guard date < endsAt else { return nil }
                let left = endsAt.timeIntervalSince(date)
                // The next moment the left time crosses a tick's boundary (a half tick, as `litTicks` rounds).
                let boundary = ((left / step - 0.5).rounded(.down) + 0.5) * step
                let tick = date.addingTimeInterval(max(left - boundary, 0.05))
                return min(AwakeFormat.nextChange(after: date, endsAt: endsAt), tick, endsAt)
            })
    }
}
