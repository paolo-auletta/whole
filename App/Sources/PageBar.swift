import AppKit
import SwiftUI
import WholeKit

/// The window's bar with what its page can do (docs/design/README.md, "Window bar"): on the Disk page that's Quick
/// Clean, from its button to its result. The other pages have their actions beside what they act on.
struct PageBar: View {
    let state: WindowState

    var body: some View {
        @Bindable var state = state
        let clean = state.clean
        let step =
            state.section == .disk
            ? QuickCleanStep(clean, scanning: state.disk.rechecksCaches) : nil
        let updates = UpdateNotice.shared
        let settings = state.section == .settings
        let update = updates.version
        let quiet = updates.quiet && !settings
        WindowBar(
            section: $state.section, back: step.flatMap { back($0, clean.page) }
        ) { full in
            HStack(spacing: WholeMetrics.barGap) {
                if settings || (update != nil && !clean.reviewOpen && !(quiet && step?.fillsBar == true)) {
                    UpdateBarAction(version: update, compact: quiet) {
                        updates.present()
                        if update == nil { updates.check() }
                    }
                    .shimmer(active: !settings && !quiet && state.visible && !updates.presented, bar: true, once: true)
                    .transition(WholeMotion.barPiece)
                }
                if let step, update == nil || quiet || clean.reviewOpen {
                    QuickCleanPiece(
                        clean: clean, focus: state.cleanFocus, step: step,
                        width: step.fillsBar
                            ? full - WholeMetrics.barHeight - WholeMetrics.barGap : nil,
                        visible: state.showsDiskMotion
                    )
                    .transition(WholeMotion.barPiece)
                }
                if state.section != .settings {
                    AskAgentButton(
                        prompt: state.section == .disk ? .disk : .health, gaze: state.gaze,
                        mood: mood(step, clean.page),
                        visible: state.visible, compact: step != nil || (update != nil && !quiet)
                    ) {
                        state.disk.toast = .promptNotCopied
                    }
                }
            }
        }
    }

    /// The agent watches the caches go, and is glad when they're gone.
    private func mood(_ step: QuickCleanStep?, _ flow: QuickCleanFlow) -> AgentMood {
        if case .done = step { return .happy }
        return flow.isRunning && step != nil ? .watching : .awake
    }

    private func back(_ step: QuickCleanStep, _ flow: QuickCleanFlow) -> WindowBarBack? {
        guard step.fillsBar else { return nil }
        return WindowBarBack(
            label: step == .message && !flow.isRunning ? "Back to Disk" : "Cancel", enabled: !flow.isRunning,
            action: flow.close)
    }
}

/// Settings always offers a manual check, including when automatic notices are disabled.
struct UpdateBarAction: View {
    let version: String?
    /// Its icon alone, once the version was put off.
    var compact = false
    let action: () -> Void

    private struct Step: Hashable {
        let version: String?
        let compact: Bool
    }

    var body: some View {
        WindowBarPiece(step: Step(version: version, compact: compact), edge: .trailing) {
            Button(action: action) {
                HStack(spacing: WholeMetrics.boxGap) {
                    if let version {
                        DrawnSymbol(name: "arrow.down.circle.fill").font(WholeType.headline)
                        if !compact {
                            Text("Update")
                            Text(version).font(WholeType.body).foregroundStyle(.secondary).monospacedDigit()
                        }
                    } else {
                        Image(systemName: "arrow.clockwise").font(WholeType.title)
                        Text("Check for Updates")
                    }
                }
                .frame(width: compact ? WholeMetrics.barHeight : nil)
            }
            .buttonStyle(
                UpdateButtonStyle(
                    base: WindowBarItemStyle(
                        leads: true, fills: true, leading: compact ? .flush : .text, trailing: compact ? .flush : .text)
                )
            )
            .accessibilityLabel(version.map { "Update to Whole \($0)" } ?? "Check for Updates")
        }
        .wholeTip("Update to Whole " + (version ?? ""), enabled: compact)
    }
}

/// What the Disk page's piece of the bar holds. Nil is no piece: there's nothing to clean, or the disk is being scanned
/// and the last amount is the old disk's.
enum QuickCleanStep: Hashable {
    /// What can be cleaned, as a button, which also waits for the list it opens.
    case offer
    /// Why there's no amount, in words.
    case status
    /// What's picked and **Clean**, until the run ends.
    case picking
    /// What a run cleared, or that there was nothing to: in words, which are still there while the piece goes away. It goes
    /// back to rest by itself.
    case done(String)
    /// Something to read: it stays until the user answers it.
    case message

    /// Whether esc is the bar's on the Disk page: its back button, or its hidden Cancel while a check waits. Stop gives
    /// it up meanwhile and keeps ⌘. (File ▸ Stop Scan). While a clean runs the back button is off, so Stop keeps esc.
    static func ownsEscape(_ state: WindowState) -> Bool {
        guard state.section == .disk, !state.clean.page.isRunning,
            let step = Self(state.clean, scanning: state.disk.rechecksCaches)
        else {
            return false
        }
        return step.fillsBar || state.clean.page.isChecking
    }

    init?(_ clean: CleanSummaryModel, scanning: Bool) {
        let flow = clean.page
        switch flow.state {
        case .closed where scanning: return nil
        case .loading where flow.rows != nil: self = .picking
        case .loading:
            let hasOffer = clean.presentation.kind == .ready && (clean.presentation.readyBytes ?? 0) > 0
            self = hasOffer && !flow.isRetrying ? .offer : .message
        case .closed:
            let presentation = clean.presentation
            guard presentation.kind == .ready else { self = .status; return }
            if let bytes = presentation.readyBytes, !presentation.safeHasUnknownSizes || bytes > 0 {
                guard bytes > 0 else { return nil }
                self = .offer
            } else {
                self = .status
            }
        case .ready where flow.choices != nil: self = .picking
        case .ready(_, expired: false) where flow.gaps.isEmpty: self = .done("Nothing to clean")
        case .ready: self = .message
        case .running: self = flow.waitingText == nil ? .picking : .message
        case .finished(_, _, let warning, let cleared):
            if flow.isCleaning, let cleared, !warning {
                self = .done("\(cleared) cleaned")
            } else {
                self = .message
            }
        case .failed: self = .message
        }
    }

    var fillsBar: Bool {
        switch self {
        case .picking, .message: true
        case .offer, .status, .done: false
        }
    }
}

/// Quick Clean in the bar: its button grows into the whole task, and shrinks back when it's done. It stays the button
/// until the list is ready, so it grows once, into what it's going to say.
private struct QuickCleanPiece: View {
    let clean: CleanSummaryModel
    let focus: CleanFocus
    let step: QuickCleanStep
    let width: CGFloat?
    /// Whether the window can be seen: a result isn't taken away before it was.
    let visible: Bool

    private static let inset = (WholeMetrics.barHeight - WholeMetrics.barItem) / 2
    /// From the piece's edge to words that aren't in a button.
    private static let textInset: CGFloat = 18
    private static let space = "quickClean"
    private static let checkmark: CGFloat = 20

    @Environment(\.wholeTheme) private var theme
    @State private var partTip: CacheMeter.Tip?

    private var flow: QuickCleanFlow { clean.page }

    private struct Result: Equatable {
        let step: QuickCleanStep
        let visible: Bool
    }

    var body: some View {
        WindowBarPiece(step: step, edge: .trailing, width: width) { content }
            .coordinateSpace(.named(Self.space))
            .overlay(alignment: .topLeading) { tipOverBar }
            .pointerOver { focus.isOnBar = $0 }
            .wholeTip(skipped, enabled: step == .offer && !skipped.isEmpty)
            .task(id: Result(step: step, visible: visible)) {
                guard case .done(let words) = step, visible else { return }
                AccessibilityNotification.Announcement(words).post()
                guard (try? await Task.sleep(for: WholeMotion.barResult)) != nil else { return }
                flow.close()
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Quick Clean")
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .offer: offer
        case .status: status
        case .picking: picking
        case .done(let words): done(words)
        case .message: message
        }
    }

    // MARK: - At rest

    /// The whole piece is the button. Its icons are as far from the round end as from the top and the bottom, and the
    /// text's end makes up for the curve (`PillInsets`).
    private var offer: some View {
        let icons = QuickCleanStack.icons(clean, flow)
        let style = WindowBarItemStyle(
            leads: true, fills: true, leading: icons.isEmpty ? .text : .icon(IconTile.side))
        return Button {
            if !flow.isChecking { flow.open() }
        } label: {
            HStack(spacing: 0) {
                QuickCleanStack(icons: icons, shown: true)
                    .frame(
                        width: QuickCleanStack.width(
                            icons.count, .init(), gap: style.insets(theme).gap(beside: IconTile.side)),
                        alignment: .leading)
                Text("Quick Clean")
                Waiting(active: flow.isChecking) {
                    Text(clean.presentation.readyText)
                        .font(WholeType.body)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, WholeMetrics.boxGap)
            }
        }
        .buttonStyle(style)
        .disabled(!flow.isAvailable)
        .background { cancelsCheck }
        .accessibilityLabel(
            flow.isChecking ? "Quick Clean, checking caches" : "Quick Clean, \(clean.presentation.readyText)"
        )
        .accessibilityHint(skipped)
    }

    /// A spinner in what it waits for's place, at its width, once the wait is long enough to see.
    private struct Waiting<Content: View>: View {
        let active: Bool
        @ViewBuilder let content: Content
        @State private var shows = false

        var body: some View {
            content
                .opacity(shows ? 0 : 1)
                .overlay { if shows { ProgressView().controlSize(.small).transition(.opacity) } }
                .wholeAnimation(WholeMotion.swap, value: shows)
                .task(id: active) {
                    guard active else { return shows = false }
                    guard (try? await Task.sleep(for: WholeMotion.barWait)) != nil else { return }
                    shows = true
                }
        }
    }

    /// Esc, while the button waits: nothing on screen says Cancel for so short a time.
    @ViewBuilder private var cancelsCheck: some View {
        if flow.isChecking {
            Button("Cancel", action: flow.close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }

    /// The apps left out because they're open.
    private var skipped: String { clean.presentation.skippedNotice ?? "" }

    private var status: some View {
        let presentation = clean.presentation
        return HStack(spacing: WholeMetrics.boxGap) {
            if presentation.isChecking {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                words("Checking caches…")
            } else {
                words(
                    presentation.kind == .ready ? "Couldn’t measure the caches" : presentation.status(),
                    presentation.kind == .failed ? WholeColors.errorText : .secondary)
                if flow.isAvailable, presentation.offersCheck {
                    button("Check", .secondary, flow.open).padding(.trailing, Self.inset - Self.textInset)
                }
            }
        }
        .padding(.horizontal, Self.textInset)
    }

    // MARK: - The task

    private var picking: some View {
        let waits = flow.isRunning && !flow.isCleaning
        let busy = flow.isChecking ? "Checking…" : flow.isRunning && flow.isCleaning ? "Cleaning…" : nil
        let shape = theme.shape(.bar)
        let radius = max((shape.capsule ? WholeMetrics.barHeight / 2 : shape.radius) - Self.inset, 0)
        return HStack(spacing: WholeMetrics.barMeterGap) {
            CacheMeter(
                flow: flow, rows: flow.folded ?? [], focus: focus, space: Self.space, radius: radius, tip: $partTip)
            Button(action: flow.run) {
                HStack(spacing: ShortcutButton.keyGap) {
                    Text(flow.actionTitle)
                    Text(ShortcutButton.keys(QuickCleanList.run).joined())
                        .font(WholeType.unit)
                        .opacity(WholeOpacity.keysOnContrast)
                        .accessibilityHidden(true)
                }
                .opacity(waits || busy != nil ? 0 : 1)
                // In the same width, so the amount beside it stays where it is.
                .overlay {
                    if let busy { Text(busy).fixedSize().transition(.opacity) }
                    if waits { ProgressView().controlSize(.small) }
                }
                .wholeAnimation(WholeMotion.swap, value: busy)
            }
            .buttonStyle(CapsuleButtonStyle(kind: .primary, barItem: true))
            .keyboardShortcut(QuickCleanList.run)
            .fixedSize()
            .disabled(!flow.canRun && !flow.isAsking)
            .accessibilityHint(flow.actionHint)
        }
        .padding(.horizontal, Self.inset)
    }

    /// The name and size of the app under the pointer, over the piece and not cut by it.
    private var tipOverBar: some View {
        ZStack(alignment: .topLeading) {
            if let partTip, step == .picking {
                PartTip(
                    tip: partTip.tip, range: partTip.range, count: partTip.count, barWidth: partTip.frame.width,
                    barHeight: 0
                )
                .frame(width: partTip.frame.width, height: 0, alignment: .bottomLeading)
                .offset(x: partTip.frame.minX)
                .transition(.opacity)
            }
        }
        .wholeAnimation(WholeMotion.tip, value: partTip == nil)
        .allowsHitTesting(false)
    }

    private func done(_ words: String) -> some View {
        let insets = WindowBarItemStyle(fills: true).insets(theme)
        return HStack(spacing: insets.gap(beside: Self.checkmark)) {
            PillSymbol(name: "checkmark.circle.fill", side: Self.checkmark, lands: true)
            Text(words).monospacedDigit().lineLimit(1)
        }
        .font(WholeType.emphasis)
        .padding(.leading, insets.inset(.icon(Self.checkmark)))
        .padding(.trailing, insets.inset(.text))
    }

    // MARK: - To read

    private var message: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            switch flow.state {
            case .loading:
                words("Checking caches…")
                Spacer(minLength: 0)
                ProgressView().controlSize(.small).accessibilityHidden(true)
            case .running:
                ProgressView().controlSize(.small).accessibilityHidden(true)
                words(flow.waitingText ?? "Cleaning…")
                Spacer(minLength: 0)
                button("Skip", .secondary, flow.stopWaiting)
                    .accessibilityHint("Cleans without the apps still open")
            case .finished(_, let message, let warning, let cleared):
                // A dry run says so, and one that skipped something or wasn't recorded says that in full.
                let detail =
                    cleared == nil || warning
                    ? message.replacing("Safe dry run: ", with: "") : "Dry run. No files were removed."
                VStack(alignment: .leading, spacing: 0) {
                    if let cleared {
                        Text("\(cleared) \(flow.isCleaning ? "cleaned" : "would be cleared")").monospacedDigit()
                            .font(WholeType.emphasis)
                    }
                    Text(detail).font(cleared == nil ? WholeType.body : WholeType.caption)
                        .foregroundStyle(.secondary)
                        .truncationTip(detail)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                button("Done", .secondary, flow.close)
            case .failed(let message):
                words(message, WholeColors.errorText).truncationTip(message)
                Spacer(minLength: 0)
                button("Try Again", .primary, flow.again)
            case .ready(_, expired: true):
                words("This list is out of date")
                Spacer(minLength: 0)
                button("Check Again", .primary, flow.again)
            default:
                words("Nothing found in what could be checked")
                Spacer(minLength: 0)
                button("Done", .secondary, flow.close)
            }
        }
        .padding(.leading, Self.textInset)
        .padding(.trailing, Self.inset)
    }

    // MARK: - Parts

    private func words(_ text: String, _ color: Color = .secondary) -> some View {
        Text(text).font(WholeType.body).foregroundStyle(color).lineLimit(1)
    }

    private func button(
        _ title: String, _ kind: CapsuleButtonStyle.Kind, _ run: @escaping () -> Void
    ) -> some View {
        Button(title, action: run).buttonStyle(CapsuleButtonStyle(kind: kind, barItem: true)).fixedSize()
    }
}
