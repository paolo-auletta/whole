import AppKit
import SwiftUI
import WholeKit

/// Quick Clean's line in the popover (docs/design/README.md, "Quick Clean"): one line right under
/// the disk's bar, whatever it's doing. What it's about is on the left, its one action on the right, at one height, so nothing
/// moves from one step to the next. The apps it would clear are listed under it, in the disk's drawer
/// (`QuickCleanList`); with the drawer closed, the largest are a stack of icons before the amount (`QuickCleanStack`).
struct QuickCleanLine: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let clean: CleanSummaryModel
    let flow: QuickCleanFlow
    /// Whether the apps are listed under the line: each has its icon there, so the stack goes.
    var expanded = false
    /// A disk scan is running, and the caches are checked again with it: the last amount is the old disk's, so it
    /// waits for the scan to end.
    var scanning = false
    /// Scans the disk again, where there's nothing to clean; nil in a picture of the panel.
    var rescan: (() -> Void)?

    var body: some View {
        let stack = rescanning ? [] : QuickCleanStack.icons(clean, flow)
        ZStack(alignment: .leading) {
            // Each step fades into the next in place. Only the fade animates: the height is the panel's to animate.
            step(lead: expanded ? 0 : QuickCleanStack.width(stack.count, typeScale))
                .id(stepID)
                .transition(reduceMotion ? .identity : .opacity.animation(WholeMotion.swap))
            QuickCleanStack(icons: stack, shown: !expanded)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Clean")
    }

    private var rescanning: Bool { scanning && flow.state == .closed }

    /// The amount stays as it is from rest to picking: only the action beside it changes.
    private var keepsAmount: Bool {
        switch flow.state {
        case .closed where rescanning: false
        case .closed, .loading: clean.presentation.kind == .ready && clean.presentation.readyBytes ?? 0 > 0
        case .ready: flow.choices != nil
        default: false
        }
    }

    private var stepID: Int {
        if keepsAmount { return 7 }
        return actionID
    }

    private var actionID: Int {
        switch flow.state {
        case .closed: rescanning ? 8 : 0
        case .loading: 1
        case .ready(_, let expired): expired ? 2 : 3
        case .running: 4
        case .finished: 5
        case .failed: 6
        }
    }

    private var cancel: some View {
        action("Cancel", close)
    }

    private func close() {
        clean.closePopoverFlow()
    }

    private func step(lead: CGFloat) -> some View {
        // The list's icon gap: a symbol's words start where the names under them do.
        HStack(spacing: typeScale.scaled(SizeRow.Density.compact.iconGap)) {
            switch flow.state {
            case _ where keepsAmount: amount(clean.presentation, lead)
            case .closed where rescanning: words("Checking caches…", 0, .secondary)  // The bar above is its progress.
            case .closed: rest(clean.presentation)
            case .loading:
                words("Checking caches…", lead, .secondary)
                cancel
            case .ready(_, expired: true):
                words("This list is out of date", 0, .secondary)
                action("Check Again", flow.again).disabled(scanning)
            case .ready(_, expired: false):
                words(flow.gaps.isEmpty ? "Nothing to clean" : "Nothing found in what could be checked", 0, .secondary)
                action("Done", close)
            case .running:
                if let waiting = flow.waitingText {
                    words(waiting, lead, .secondary)
                    action("Skip", flow.stopWaiting).accessibilityHint("Cleans without the apps still open")
                } else {
                    words(flow.isCleaning ? "Cleaning…" : "Checking each item…", lead, .secondary)
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            case .finished(_, let message, let warning, let cleared): result(message, warning, cleared)
            case .failed(let message):
                words(message, 0, WholeColors.errorText)
                action("Try Again", flow.again).disabled(scanning)
            }
        }
        .font(typeScale.body)
        .frame(minHeight: typeScale.scaled(InlineButtonStyle.circleSize))
    }

    // MARK: - At rest

    @ViewBuilder private func rest(_ presentation: CleanSummaryPresentation) -> some View {
        if presentation.isChecking {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            words("Checking caches…", 0, .secondary)
        } else {
            words(status(presentation), 0, presentation.kind == .failed ? WholeColors.errorText : .secondary)
            if !presentation.offersCheck, let rescan {
                // A rescan would drop the list Whole is asking about.
                RescanButton(action: rescan).disabled(clean.isAsking)
            } else if flow.isAvailable, presentation.offersCheck {
                action("Check", flow.open)
            }
        }
    }

    @ViewBuilder private func amount(_ presentation: CleanSummaryPresentation, _ lead: CGFloat) -> some View {
        amountFigure(presentation, lead)
        ZStack(alignment: .trailing) {
            Group {
                switch flow.state {
                case .loading:
                    HStack(spacing: WholeMetrics.boxGap) {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking caches")
                        cancel
                    }
                case .ready: cancel
                default: if flow.isAvailable { action("Quick Clean", flow.open) }
                }
            }
            .id(actionID)
            .transition(reduceMotion ? .identity : .opacity.animation(WholeMotion.swap))
        }
    }

    @ViewBuilder private func amountFigure(_ presentation: CleanSummaryPresentation, _ lead: CGFloat) -> some View {
        let amount = presentation.readyText
        let text = "\(amount.prefix(1).uppercased() + amount.dropFirst()) in caches"
        Text(text)
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(.numericText(value: Double(presentation.readyBytes ?? 0)))
            .liveAnimation(text)
            .wholeTip(presentation.skippedNotice ?? "", enabled: presentation.skippedNotice != nil)
            .accessibilityHint(presentation.skippedNotice ?? "")
            .modifier(Lead(lead: lead))
        Spacer(minLength: 0)
    }

    private func status(_ presentation: CleanSummaryPresentation) -> String {
        guard presentation.kind == .ready else { return presentation.status() }
        // An incomplete check never reads as "nothing to clean".
        return presentation.readyText == MonitorFormat.missing || presentation.safeHasUnknownSizes
            ? "Couldn’t measure the caches" : "Nothing to clean"
    }

    // MARK: - Parts

    @ViewBuilder private func result(_ message: String, _ warning: Bool, _ cleared: String?) -> some View {
        let rehearsed = flow.isCleaning && cleared != nil && !warning
        Image(systemName: warning ? "exclamationmark.circle" : "checkmark.circle.fill")
            .foregroundStyle(warning ? AnyShapeStyle(WholeColors.warning) : AnyShapeStyle(.primary))
            .frame(width: typeScale.scaled(IconTile.side))
            .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
            if let cleared {
                Text("\(cleared) \(flow.isCleaning ? "cleaned" : "would be cleared")").monospacedDigit()
            }
            // A skipped item or a run that couldn't be recorded is said in full.
            if !rehearsed {
                Text(
                    cleared == nil || warning
                        ? message.replacing("Safe dry run: ", with: "") : "Dry run. No files were removed."
                )
                .font(typeScale.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        Spacer(minLength: 0)
        action("Done", close)
    }

    @ViewBuilder private func words(_ text: String, _ lead: CGFloat, _ color: Color) -> some View {
        Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).modifier(Lead(lead: lead))
        Spacer(minLength: 0)
    }

    /// An inline button whose words end on the content edge, as the figures above and below it do.
    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run)
            .buttonStyle(.inline)
            .font(typeScale.label)
            .fixedSize()
            .padding(.trailing, -InlineButtonStyle.padding.width)
    }

    /// Room for the icon stack before the words: gone with it, so the words slide to the edge.
    private struct Lead: ViewModifier {
        let lead: CGFloat

        func body(content: Content) -> some View {
            content.offset(x: lead).wholeAnimation(WholeMotion.drawerLead, value: lead)
        }
    }
}

/// `PopoverView` binds ⌘D for the whole popover: this one only shows it.
private struct RescanButton: View {
    let action: () -> Void

    var body: some View {
        ShortcutButton(
            "Rescan Disk", shortcut: DiskAnalyzerModel.scanShortcut, bindsShortcut: false, action: action)
    }
}

/// The largest apps' icons in a stack before the amount: the largest in front, the next ones behind it showing their
/// edge on its right, each tile with a clear gap cut out of the ones behind it. As the apps are listed under the line,
/// the stack folds up behind its front icon and fades while the words slide into its place.
struct QuickCleanStack: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icons: [CleanContributor]
    let shown: Bool

    private static let count = 3
    private static let side = IconTile.side
    /// How much of each tile shows past the one before it.
    private static let peek: CGFloat = 11
    /// Each tile against the one before it.
    private static let shrink: CGFloat = 0.88
    /// Cut out of the tiles behind, around each one.
    private static let gap: CGFloat = 1.5
    private static let folded: CGFloat = 0.7

    /// The largest with an icon of their own. Tools share one symbol, so it shows once, and only without an app. None
    /// when the line isn't about them: with nothing to clear, or a result.
    static func icons(_ clean: CleanSummaryModel, _ flow: QuickCleanFlow) -> [CleanContributor] {
        let contributors: [CleanContributor]
        switch flow.state {
        case .closed, .loading:
            let presentation = clean.presentation
            guard presentation.kind == .ready, presentation.readyBytes ?? 0 > 0 else { return [] }
            contributors = presentation.contributors
        case .ready, .running: contributors = flow.rows ?? []
        case .finished, .failed: return []
        }
        let apps = contributors.lazy.filter { $0.bundleID.flatMap(AppPaths.path) != nil }.prefix(count)
        return apps.isEmpty ? Array(contributors.prefix(1)) : Array(apps)
    }

    /// The stack's width and the space after it.
    static func width(
        _ count: Int, _ typeScale: WholeType.Scale, gap: CGFloat = SizeRow.Density.compact.iconGap
    ) -> CGFloat {
        guard count > 0 else { return 0 }
        return typeScale.scaled(side + CGFloat(count - 1) * peek + gap)
    }

    var body: some View {
        let still = reduceMotion || WholeMotion.isReduced
        ZStack(alignment: .leading) {
            ForEach(Array(icons.enumerated()).reversed(), id: \.element.id) { index, icon in
                let side = typeScale.scaled(Self.side) * pow(Self.shrink, CGFloat(index))
                let leading = typeScale.scaled(Self.side + CGFloat(index) * Self.peek) - side
                IconTile(icon: icon.icon, side: side)
                    .background {
                        IconTile.shape(side).inset(by: -Self.gap).fill(.black).blendMode(.destinationOut)
                    }
                    .offset(x: shown || still ? leading : 0)
                    .zIndex(-Double(index))  // An icon that's going keeps its depth.
                    .transition(.opacity.animation(WholeMotion.swap))
            }
        }
        .frame(width: 0, height: typeScale.scaled(Self.side), alignment: .leading)
        // The gaps are cut out of the icons alone, never the panel.
        .compositingGroup()
        .scaleEffect(shown || still ? 1 : Self.folded, anchor: .leading)
        .wholeAnimation(WholeMotion.drawerLead, value: shown)
        .opacity(shown ? 1 : 0)
        .animation(WholeMotion.iconFade(in: shown), value: shown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The apps and tools Quick Clean would clear, right under its line, as the folders below them: what makes up the
/// amount while the disk is open, and after **Quick Clean** the same rows with a tick each, with what's ticked and the
/// run under them. There are never more than a fixed few: the last stands for the rest, ticked together, and opens them
/// all in the window.
struct QuickCleanList: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let flow: QuickCleanFlow
    let rows: [CleanContributor]
    let choosing: Bool
    /// Whether the drawer is open, or opening: the icons come and go with it.
    var shown = true
    let showAll: () -> Void

    /// The row under the pointer.
    @State private var pointed: CleanContributor.ID?

    /// The run's, where the footer's Open Whole has ⌘↩: Finder's for putting something in the Trash.
    static let run = KeyboardShortcut(.backspace, modifiers: .command)

    private var running: Bool { flow.isRunning }

    var body: some View {
        VStack(spacing: 0) {
            list
                .opacity(running ? WholeOpacity.dimmed : 1)
                .wholeAnimation(WholeMotion.dim, value: running)
                .disabled(running)
            if choosing { total.transition(.opacity) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App caches")
    }

    private var list: some View {
        let biggest = rows.lazy.map(\.bytes).max() ?? 0
        // The last one, for the rest, opens the window: a drag can end on it but a press there isn't one.
        let own = rows.filter { !$0.isRest }
        // The ticks stay as they were pressed while Whole asks about open apps.
        let sweeps = choosing && !running && !flow.isAsking
        return VStack(spacing: WholeMetrics.rowGap) {
            VStack(spacing: WholeMetrics.rowGap) { ForEach(own) { line($0, biggest) } }
                .modifier(
                    PickSweep(flow: flow, rows: rows, count: own.count, enabled: sweeps) { row, _ in
                        pointed = row.id
                    })
            ForEach(rows.filter(\.isRest)) { line($0, biggest) }
        }
        .padding(.horizontal, PanelGrid.surface)
        .wholeAnimation(WholeMotion.drawerContent, value: choosing)
    }

    private func line(_ row: CleanContributor, _ biggest: UInt64) -> some View {
        item(row, biggest: biggest)
            .overlay(alignment: .leading) {
                RowTile(
                    contributor: row, shown: shown, lit: isLit(row),
                    on: !choosing || flow.isPicked(row) || flow.isPartial(row))
            }
            .pointerOver { inside in
                if inside { pointed = row.id } else if pointed == row.id { pointed = nil }
            }
            .transition(.opacity)
    }

    /// A row that does something answers the pointer at both its ends, its icon's tile and its tick, with no fill across
    /// it: that would be wider than the line above it and the bar.
    private func isLit(_ row: CleanContributor) -> Bool {
        pointed == row.id && (choosing || row.isRest) && !running
    }

    /// Laid out as the scan line under it: what it's about, and its action with its shortcut.
    private var total: some View {
        let picked = flow.picked
        let amount = CleanContributor.total(picked)
        let text =
            picked.isEmpty ? "Nothing selected" : "\(amount.prefix(1).uppercased() + amount.dropFirst()) selected"
        return PanelFooter(bottom: PanelGrid.surface) {
            Text(text)
                .font(typeScale.label)
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(picked.reduce(0) { $0 &+ $1.bytes })))
                .liveAnimation(text)
        } action: {
            ShortcutButton(flow.actionTitle, shortcut: Self.run) {
                flow.run()
            }
            .disabled(!flow.canRun && !flow.isAsking)
            .accessibilityHint(flow.actionHint)
        }
    }

    @ViewBuilder private func item(_ row: CleanContributor, biggest: UInt64) -> some View {
        let picked = flow.isPicked(row)
        if row.isRest {
            sizeRow(row, biggest)
                .onTapGesture(perform: showAll)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Shows them all in Whole’s window")
                .accessibilityAction(.default, showAll)
                .accessibilityValue(choosing ? flow.selectionLabel(row) : "")
                .accessibilityActions {
                    if choosing, !flow.isAsking { Button(picked ? "Deselect" : "Select") { flow.togglePick(row) } }
                }
                .clickPointer()
        } else {
            Button {
                flow.togglePick(row)
            } label: {
                sizeRow(row, biggest)
            }
            .buttonStyle(.still)
            // The ticks stay as they were pressed while Whole asks about open apps, with nothing dimmed for it.
            .allowsHitTesting(choosing && !flow.isAsking)
            .accessibilityRespondsToUserInteraction(!flow.isAsking)
            .accessibilityRemoveTraits(choosing ? [] : .isButton)
            .accessibilityAddTraits(choosing ? .isToggle : .isStaticText)
            .accessibilityValue(choosing ? flow.selectionLabel(row) : "")
        }
    }

    private func sizeRow(_ row: CleanContributor, _ biggest: UInt64) -> some View {
        SizeRow(
            icon: .empty, name: row.name, note: row.isRest ? "See all" : choosing && row.isOpen ? "Open" : nil,
            noteLit: row.isRest && isLit(row),
            share: biggest == 0 ? 0 : Double(row.bytes) / Double(biggest), size: row.size,
            tint: WholeColors.toClean, density: .compact, showsShare: !choosing, iconSide: IconTile.side,
            slotAction: choosing ? AnyView(tick(row)) : nil, reservesSlot: choosing, hoverable: false
        )
        .opacity(!choosing || flow.isPicked(row) || flow.isPartial(row) ? 1 : WholeOpacity.unpicked)
        .wholeAnimation(WholeMotion.hover, value: flow.isPicked(row) || flow.isPartial(row))
    }

    @ViewBuilder private func tick(_ row: CleanContributor) -> some View {
        let mark = QuickCleanTick(picked: flow.isPicked(row), lit: isLit(row), partial: flow.isPartial(row))
        if row.isRest {
            // Its own button: the rest of the row opens the window.
            Button {
                flow.togglePick(row)
            } label: {
                mark
            }
            .buttonStyle(.inlineQuietCircle)
            .allowsHitTesting(!flow.isAsking)
            .accessibilityRespondsToUserInteraction(!flow.isAsking)
        } else {
            mark
        }
    }

    /// A row's icon, in the icon column: it comes as the stack goes, and goes as it comes back.
    private struct RowTile: View {
        @Environment(\.wholeTypeScale) private var typeScale
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let contributor: CleanContributor
        let shown: Bool
        let lit: Bool
        let on: Bool
        @State private var arrived = false

        private static let small: CGFloat = 0.8

        var body: some View {
            IconTile(icon: contributor.icon, side: typeScale.scaled(IconTile.side), lit: lit, on: on)
                .scaleEffect(arrived || reduceMotion || WholeMotion.isReduced ? 1 : Self.small)
                .wholeAnimation(WholeMotion.drawerLead, value: arrived)
                .opacity(arrived ? 1 : 0)
                .animation(WholeMotion.iconFade(in: arrived), value: arrived)
                .padding(.leading, PanelGrid.surfacePadding)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onChange(of: shown, initial: true) { arrived = shown }
        }
    }
}

/// Whether a row will be cleared, in the chevron's slot.
struct QuickCleanTick: View {
    let picked: Bool
    let lit: Bool
    var partial: Bool = false

    private static let litScale: CGFloat = 1.12

    var body: some View {
        Image(systemName: partial ? "minus.circle.fill" : (picked ? "checkmark.circle.fill" : "circle"))
            // An empty one fades with its row.
            .foregroundStyle(picked || partial || lit ? HierarchicalShapeStyle.primary : .secondary)
            .contentTransition(.symbolEffect(.replace))
            .scaleEffect(lit ? Self.litScale : 1)
            .wholeAnimation(WholeMotion.hover, value: lit)
    }
}

/// Incomplete checks stay visible even when there are no cache rows.
struct QuickCleanGap: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let presentation: CleanSummaryPresentation
    /// Nil where the page already offers it.
    var openPermissions: (() -> Void)?

    var body: some View {
        if presentation.safeAvailability == .incomplete, let partial = presentation.partialNotice {
            HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
                line(partial).foregroundStyle(WholeColors.warningText)
                if presentation.showsPermissionsLink, let openPermissions {
                    Spacer(minLength: 0)
                    Button("Permissions…", action: openPermissions).buttonStyle(.inline).font(typeScale.caption)
                        .padding(.trailing, -InlineButtonStyle.padding.width)
                        .accessibilityHint("Opens Whole’s Settings to manage Full Disk Access")
                }
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(typeScale.caption).fixedSize(horizontal: false, vertical: true)
    }
}

extension CleanContributor {
    /// A terminal for a command-line tool, and an empty tile for an app that's gone but left its cache.
    var icon: RowIcon {
        if let path = bundleID.flatMap(AppPaths.path) { return .file(URL(filePath: path)) }
        if isRest { return .symbol("ellipsis") }
        return .symbol(bundleID == nil ? "terminal" : "app.dashed")
    }
}

/// Where the reviewed apps are installed, asked of Launch Services once each.
private enum AppPaths {
    private static var known: [String: String?] = [:]

    static func path(_ bundleID: String) -> String? {
        if let path = known[bundleID] { return path }
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
        known[bundleID] = path
        return path
    }
}
