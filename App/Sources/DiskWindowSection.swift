import AppKit
import SwiftUI
import WholeKit

/// The disk tool (docs/design/README.md, "Disk analyzer"): a scan of the startup disk and the folders it found, by
/// size. Background refreshes leave the last scan usable. While Whole knows it can't
/// read some protected folders, the header offers the onboarding’s permission guide.
///
/// - **Idle:** `No Scan Yet`, with `Scan Macintosh HD`.
/// - **Scanning:** as in the popover: the disk section is the progress (`DiskSection.Scan`: `38.4 GB analyzed`, the
///   bar lit for that share, the counts under it), and the header says `Scanning…` beside Stop (⌘. or esc), where Rescan
///   goes. A list from an earlier scan stays under it, dimmed, until the new one finishes. Nothing changes height.
/// - **Done:** the disk bar (`DiskSection`, as in the popover), the breadcrumbs, the folder's children by size with
///   the selection's detail beside them. The header says when the scan ran, and what it couldn't read.
///
/// Quick Clean is in the window's bar (`PageBar`). While the user picks, the disk's bar lights up what that would free
/// and the apps take the folders' place (`DiskCleanList`); the folders come back where they were.
///
/// The header and content share the same centered column as the other pages.
struct DiskWindowSection: View {
    @Environment(\.wholeTypeScale) private var typeScale
    let state: WindowState

    @Environment(\.windowColumn) private var column

    /// The apps while the user picks from them, and until the run ends.
    private var caches: [CleanContributor]? { state.clean.page.folded }

    @Environment(\.titleBarLine) private var titleBarLine
    private var idea: HeaderIdea { HeaderIdeas.shared.idea }

    /// The part of the bar under the pointer, read out in the header.
    @State private var part: DiskSection.Part?

    /// What the header says without a part to name (`partUsage`): the scan so far, what cleaning would leave, or the free space.
    private func words(_ disk: DiskAnalyzerModel) -> PageHead.Words {
        let volume = disk.displayVolume.map { $0.freeing(disk.volumeIsFixture ? state.clean.rehearsal.bytes : 0) }
        if disk.blocksBrowsing, let scan = disk.scanProgress {
            return .init(
                lead: scan.found.map(DiskFormat.bytes) ?? MonitorFormat.missing,
                rest: "analyzed \(scan.used ?? "")", number: Double(scan.found ?? 0))
        }
        guard let volume else { return .init(lead: MonitorFormat.missing, rest: "available", number: 0) }
        var rest = "available of \(DiskFormat.bytes(volume.totalBytes))"
        if idea.isLayout, caches != nil, !state.clean.isRunning {
            let picked = state.clean.page.picked.reduce(0) { $0 &+ $1.bytes }
            rest = "available, \(DiskFormat.bytes(volume.freeing(picked).availableBytes)) after cleaning"
        }
        return .init(
            lead: DiskFormat.bytes(volume.availableBytes), rest: rest, number: Double(volume.availableBytes),
            low: MonitorLevel(volume) == .warning)
    }

    /// The size after the header's chip: the part under the pointer, while cleaning too, or the category browsed.
    private func partUsage(_ disk: DiskAnalyzerModel) -> PageHead.Words? {
        if let part {
            return .init(
                lead: DiskFormat.bytes(part.bytes), rest: part.category == nil ? "" : "used",
                number: Double(part.bytes))
        }
        guard let category = state.nav.category else { return nil }
        let volume = disk.displayVolume.map { $0.freeing(disk.volumeIsFixture ? state.clean.rehearsal.bytes : 0) }
        guard
            let bytes = disk.breakdown(volume)?.parts.first(where: { $0.category == category })?.bytes
                ?? disk.categories?[category]
        else { return nil }
        return .init(lead: DiskFormat.bytes(bytes), rest: "used", number: Double(bytes))
    }

    /// Where this is: the page, or the caches it opened. The folders have their own line, over them.
    private func place(_ disk: DiskAnalyzerModel) -> [Place] {
        let top = WindowSection.disk.title
        guard caches != nil else { return [.init(top)] }
        return [.init(top) { if !state.clean.page.isRunning { state.clean.page.close() } }, .init("Clean app caches")]
    }

    private struct SearchRequest: Hashable {
        let filter: DiskFilter
        let generation: Int
        let loaded: Bool
    }

    var body: some View {
        let disk = state.disk
        let canSearch = idea.isLayout && disk.hasScan && !disk.blocksBrowsing && caches == nil
        let filter = state.nav.diskFilter
        let request = SearchRequest(filter: filter, generation: disk.resultGeneration, loaded: disk.browser != nil)
        VStack(spacing: 0) {
            if idea == .now {
                WindowSectionHeader(title: WindowSection.disk.title) {
                    status(disk)
                } actions: {
                    actions(disk)
                }
                .zIndex(1)  // Its tip opens over the page.
            } else {
                LayoutHead(
                    state: state, place: place(disk), words: words(disk),
                    searches: canSearch ? (disk.hasFileNames ? "Search files and folders" : "Search folders") : nil,
                    filters: canSearch ? (disk.categories?.barOrder ?? []).map { .category($0.category) } : [],
                    previewScope: part.map { part in part.category.map { .category($0) } ?? .part(part.name, part.color)
                    },
                    scopeValue: partUsage(disk),
                    besidePlace: AnyView(accessButton),
                    status: AnyView(scanInfo(disk))
                ) {
                    LayoutDiskControls(state: state, picking: caches != nil)
                }
                .padding(.bottom, 16).zIndex(1)
            }
            VStack(spacing: 0) {
                if idea == .now, state.access.status.needsAccess, !UserDefaults.standard.bool(forKey: "NoBanner") {
                    FullDiskAccessBanner(status: state.access.status) { state.requestAccess() }
                        .padding(.horizontal, column.side)
                        .padding(.bottom, typeScale.scaled(WholeMetrics.blockGap))
                }
                content(disk)
                    // Newly inserted folders inherit the moving bar’s position throughout a search close.
                    .geometryGroup()
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.top, idea == .now ? WholeMetrics.windowBodyTop : 0)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .environment(\.diskCategoryRanking, disk.categoryRanking)
        // Wherever the focus is on the page; the search field has its own.
        .onKeyPress(.escape) { state.nav.resultKeys?.close() == true ? .handled : .ignored }
        .task(id: request) { await disk.search(request.filter) }
        .onChange(of: canSearch) { if !canSearch { state.nav.close() } }
        .onDisappear { disk.clearSearch() }
        // The saved scan's tree, read when the section shows (tens of milliseconds; the header and the bar come from
        // its overview meanwhile, the list once it's there), and again if a scan turns up while it's
        // open.
        .task(id: [disk.hasScan, disk.isRunning]) {
            disk.loadTree()
            disk.loadVolume()
        }

    }

    @ViewBuilder private var accessButton: some View {
        if state.access.status.needsAccess, !UserDefaults.standard.bool(forKey: "NoBanner") {
            Button {
                state.requestAccess()
            } label: {
                Image(systemName: "exclamationmark.circle").foregroundStyle(WholeColors.warning)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.still)
            .headerTip("Limited access. Allow Full Disk Access to include Mail, Messages and Safari data.")
            .accessibilityLabel("Limited access. Allow Full Disk Access")
        }
    }

    @ViewBuilder private func scanInfo(_ disk: DiskAnalyzerModel) -> some View {
        if caches == nil, disk.isRunning, !disk.blocksBrowsing {
            Text("Rescanning disk…").font(typeScale.caption).foregroundStyle(.secondary)
        } else if caches == nil, !disk.isRunning, let summary = disk.summary {
            DiskScanStatus(summary: summary, stopped: disk.phase == .cancelled)
        }
    }

    /// The header's status line beside its action, what that action is about: `Scanning…` beside Stop, `Scanned at
    /// 14:32` (or `on 25 Nov`) beside Rescan, absolute so nothing ticks to keep it true (`DiskScanStatus`). Nothing before a first scan: the empty view says so.
    @ViewBuilder private func status(_ disk: DiskAnalyzerModel) -> some View {
        if disk.isRunning {
            Text("Scanning…")
        } else if disk.hasScan, let summary = disk.summary {
            DiskScanStatus(summary: summary, stopped: disk.phase == .cancelled)
        }
    }

    /// Folder view and scan controls.
    private func actions(_ disk: DiskAnalyzerModel) -> some View {
        let picking = state.clean.page.rows != nil
        return HStack(spacing: typeScale.scaled(WholeMetrics.boxGap)) {
            if disk.hasScan, !picking { viewSwitch.transition(WholeMotion.buttonSwap) }
            scanActions(disk)
        }
        .wholeAnimation(WholeMotion.bar, value: picking)
    }

    /// Rescan (⌘D), over a list: the startup disk again. Without a list, the empty view has Scan. While a scan runs,
    /// only Stop (⌘. via File ▸ Stop Scan, or esc via `.cancelAction` unless Quick Clean's bar has it), in Rescan's
    /// place: the disk section is the progress. Secondary capsules
    /// (`CapsuleButtonStyle`), the onboarding's buttons.
    @ViewBuilder private func scanActions(_ disk: DiskAnalyzerModel) -> some View {
        if disk.isRunning {
            Button("Stop") { disk.stop() }
                .buttonStyle(.capsule(.secondary))
                .keyboardShortcut(QuickCleanStep.ownsEscape(state) ? nil : .cancelAction)
                .fixedSize()
        } else if disk.hasScan {
            Button("Rescan") { WindowCommands.scan(state) }
                .buttonStyle(.capsule(.secondary))
                .keyboardShortcut(DiskAnalyzerModel.scanShortcut)
                .fixedSize()
                .disabled(state.clean.isRunning || state.clean.isAsking)
        }
    }

    /// The list ↔ sunburst switch (⌘L, and in the View menu), left of Rescan: an icon-only secondary capsule showing the
    /// other view's symbol, named by its system tooltip, as every icon-only button. The choice is remembered
    /// (`WindowState.diskView`).
    private var viewSwitch: some View {
        let other = state.diskView.other
        return Button {
            state.diskView = other
        } label: {
            Image(systemName: other.symbol)
        }
        .buttonStyle(.capsule(.secondary, iconOnly: true))
        .help("\(other.action) (⌘\(DiskView.key.uppercased()))")  // design-lint: allow (an icon-only button's label)
        .accessibilityLabel(other.action)
    }

    private func content(_ disk: DiskAnalyzerModel) -> some View {
        let running = disk.blocksBrowsing
        let showsScan = running || disk.hasScan
        let clean = state.clean
        let caches = caches
        let volume = disk.displayVolume.map { $0.freeing(disk.volumeIsFixture ? clean.rehearsal.bytes : 0) }
        return VStack(spacing: 0) {
            // Without an earlier scan the empty view says it.
            if showsScan, !running, case .failed(let error) = disk.phase {
                Banner(
                    kind: .error, message: "The last scan couldn’t finish.",
                    detail: DiskScanFailure.reason(error) + " Showing the previous scan."
                )
                .padding(.horizontal, column.side)
                .padding(.bottom, typeScale.scaled(WholeMetrics.blockGap))
            }
            VStack(alignment: .leading, spacing: typeScale.scaled(WholeMetrics.sectionGap)) {
                DiskPageBar(
                    volume: volume, scan: running ? disk.scanProgress : nil, breakdown: disk.breakdown(volume),
                    cleanable: caches == nil ? nil : clean.page.picked.reduce(0) { $0 &+ $1.bytes },
                    onPart: idea == .now ? nil : { part = $0 },
                    selected: state.nav.category,
                    choose: idea.isLayout && caches == nil && !running ? { state.nav.choose(.category($0)) } : nil
                )
                // A saved scan is a snapshot, not an in-progress read. Present its complete
                // distribution on the first frame and leave the sweep to the popover.
                .environment(\.fillsOnOpen, false)
                if !running {
                    QuickCleanGap(
                        presentation: clean.presentation,
                        // The page's own banner already offers Full Disk Access.
                        openPermissions: state.access.status.needsAccess ? nil : { state.section = .settings }
                    )
                    // The list says it beside what it's about. Its room stays, so nothing moves.
                    .opacity(caches == nil ? 1 : 0)
                    .animation(WholeMotion.handoff(in: caches == nil), value: caches == nil)
                    .allowsHitTesting(caches == nil)
                    .accessibilityHidden(caches != nil)
                }
            }
            .padding(.horizontal, column.side)
            .padding(.bottom, typeScale.scaled(WholeMetrics.blockGap))
            ZStack(alignment: .topTrailing) {
                folders(disk, showsScan: showsScan)
                    .opacity(caches == nil ? 1 : 0)
                    .animation(WholeMotion.handoff(in: caches == nil), value: caches == nil)
                    .disabled(caches != nil)
                    .accessibilityHidden(caches != nil)
                if let caches {
                    DiskCleanList(flow: clean.page, rows: caches, focus: state.cleanFocus)
                        .disabled(clean.page.isChecking)
                        .transition(WholeMotion.handoffTransition)
                }
            }
        }
        .onChange(of: caches == nil) { state.cleanFocus.reset() }
    }

    /// The folders found, or why there are none: kept as they are while the caches take their place.
    @ViewBuilder private func folders(_ disk: DiskAnalyzerModel, showsScan: Bool) -> some View {
        let running = disk.blocksBrowsing
        if !showsScan {
            DiskEmptyView(state: state)
        } else if let browser = disk.browser {
            // Nil for the moment a saved scan's tree takes to load. The last scan, until the new one finishes: dimmed, and
            // not to be browsed meanwhile.
            Group {
                if let results = disk.searchResults, !results.hits.isEmpty {
                    // Kept while the words change: what's open stays open as long as it still matches.
                    DiskMatches(state: state, results: results, generation: disk.resultGeneration)
                        .id(disk.resultGeneration)
                } else if disk.searchFailed || disk.searchResults != nil
                    || (disk.displayedFilter != nil && browser.rows.isEmpty && browser.filesHere == nil)
                {
                    ContentUnavailableView {
                        Label(disk.searchFailed ? "Search unavailable" : "No matches", systemImage: "magnifyingglass")
                    } description: {
                        if disk.searchFailed {
                            Text("Try a different search.")
                        } else if !disk.hasFileNames {
                            Text("This scan has folder names only. Rescan to search files too.")
                        } else {
                            Text(
                                state.nav.category == nil
                                    ? "Try another file or folder name." : "Try another name or search all categories.")
                        }
                    } actions: {
                        if state.nav.category != nil {
                            Button("Search All Categories") { state.nav.choose(nil) }.buttonStyle(.capsule(.secondary))
                        } else {
                            Button("Clear Search") { state.nav.close() }.buttonStyle(.capsule(.secondary))
                        }
                    }
                    // What was open before a rescan isn't in it: a later search doesn't open it.
                    .onAppear { state.nav.openTrail = nil }
                } else if disk.replacedSearch != nil {
                    // A moment, not the whole disk's folders: the same search, in the scan that just finished.
                    Color.clear
                } else {
                    DiskBrowserView(
                        disk: disk, browser: browser, treeID: disk.treeID, view: state.diskView, state: state
                    )
                    .id(disk.treeID)
                }
            }
            .overlay(alignment: .topTrailing) {
                if disk.searching { ProgressView().controlSize(.small).padding(.trailing, column.side) }
            }
            .opacity(running ? WholeOpacity.dimmed : 1)
            .wholeAnimation(WholeMotion.dim, value: running)
            .disabled(running || disk.searching)
            .accessibilityHidden(running)
        } else {
            Color.clear
        }
    }
}

/// The popover's disk section (free space, and the used / free bar, or a scan's progress), with as many segments as keep
/// its capsules narrow at the window's width. While the user picks what to clean, that's lit in it.
private struct DiskPageBar: View {
    let volume: DiskUsage?
    let scan: DiskSection.Scan?
    let breakdown: DiskUsedBreakdown?
    /// What's picked to clean; nil while the user isn't picking.
    let cleanable: UInt64?
    var onPart: ((DiskSection.Part?) -> Void)?
    var selected: DiskCategory?
    var choose: ((DiskCategory) -> Void)?

    @State private var segments = MonitorGauge.diskSegments

    var body: some View {
        if HeaderIdeas.shared.idea == .now {
            section(segments)
                .onGeometryChange(for: Int.self) {
                    SegmentBar.count(fitting: $0.size.width, pitch: WholeMetrics.barMeterPitch)
                } action: {
                    segments = $0
                }
        } else {
            // Resolve the count before OpenFill starts, even on the first frame of a new window.
            GeometryReader { proxy in
                section(SegmentBar.count(fitting: proxy.size.width, pitch: WholeMetrics.barMeterPitch))
            }
            .frame(height: WholeMetrics.diskMeter)
        }
    }

    private func section(_ count: Int) -> some View {
        DiskSection(
            disk: volume, segments: count, scan: scan, breakdown: breakdown, keyboardParts: true, compact: true,
            cleanable: cleanable,
            showsHeadline: HeaderIdeas.shared.idea == .now, onPart: onPart, selectedCategory: selected, choose: choose
        )
    }
}

/// No list to show: no scan yet, a scan that was stopped, or one that failed.
private struct DiskEmptyView: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.windowColumn) private var column
    let state: WindowState
    private var disk: DiskAnalyzerModel { state.disk }

    var body: some View {
        ContentUnavailableView {
            Label {
                // Primary: left to the system, the title is as gray as the sentence under it.
                Text(title).font(typeScale.headline).foregroundStyle(.primary)
            } icon: {
                Image(systemName: symbol).foregroundStyle(isFailure ? WholeColors.error : Color.secondary)
            }
        } description: {
            Text(description)
                .font(typeScale.body)
                .foregroundStyle(isFailure ? WholeColors.errorText : Color.secondary)
        } actions: {
            Button(DiskScanRoot.action) { WindowCommands.scan(state) }
                .disabled(!WindowCommands.canScan(state))
                .buttonStyle(.capsule(.primary))
                .keyboardShortcut(DiskAnalyzerModel.scanShortcut)
        }
        .padding(.horizontal, column.side)
        .padding(.bottom, WholeMetrics.barClearance)
        .frame(maxHeight: .infinity)
    }

    private var title: String {
        switch disk.phase {
        case .cancelled: "Scan stopped"
        case .failed: "Couldn’t Scan"
        default: "No Scan Yet"
        }
    }

    private var isFailure: Bool {
        if case .failed = disk.phase { return true }
        return false
    }

    /// Whole's error symbol for a failed scan (the banners' outlined circle, never the system's triangle).
    private var symbol: String {
        isFailure ? "exclamationmark.circle" : "internaldrive"
    }

    private var description: String {
        switch disk.phase {
        case .failed(let error): DiskScanFailure.reason(error)
        case .cancelled:
            "Start a new scan to see what’s using your disk."
        default:
            "See what takes the most space on \(DiskScanRoot.name), folder by folder. Nothing is deleted from here."
        }
    }
}

/// Why a scan failed, in a sentence.
enum DiskScanFailure {
    static func reason(_ error: DiskScanError) -> String {
        switch error {
        case .rootUnreadable(let code): "Whole couldn’t read the folder (\(String(cString: strerror(code))))."
        case .materializationNotOff: "Whole couldn’t keep iCloud from downloading files, so it stopped reading."
        }
    }
}

/// The search's results, and beside them what's in the one selected, as Finder's columns: a folder to browse, or the
/// Disk page's detail when there's nothing in it to show. Both sides are the Disk page's own rows, path and detail.
private struct DiskMatches: View {
    let state: WindowState
    let results: DiskSearchResults
    /// The scan they're from.
    let generation: Int
    /// The row picked, by its path. A click or an arrow moves it; a double click or Return opens it beside the list.
    @State private var selected: String?
    /// The folders from the result to the one asked for. `trail` and `contents` follow together once it's read, so the
    /// column never shows one folder's name over another's rows.
    @State private var requested: [DiskSearchResults.Hit] = []
    @State private var trail: [DiskSearchResults.Hit] = []
    @State private var contents: DiskSearchResults?
    /// The filter they were read with.
    @State private var shown: DiskFilter?
    /// The results' own.
    @State private var searched: DiskFilter?
    @State private var open = false
    /// The column comes back as it was, without sliding in.
    @State private var reopening = false
    @State private var id = UUID()
    @State private var scroller = RowScroller()
    @Environment(\.windowColumn) private var column
    @Environment(\.wholeTypeScale) private var scale

    /// The scroll bar's room after the rows, short of the line between the columns.
    fileprivate static let scrollRoom: CGFloat = 14
    /// The icons read before their rows are scrolled to.
    private static let readAhead = 300

    private struct Request: Equatable {
        /// All the way from the result: the same folder can be a result and inside another one.
        let trail: [String]
        let filter: DiskFilter?
    }

    private var request: Request { .init(trail: requested.map(\.path), filter: state.disk.displayedFilter) }

    var body: some View {
        GeometryReader { proxy in
            // The lists scroll in their rows' width and a little more, so the scroll bar is beside the rows.
            let width = max(proxy.size.width - Self.scrollRoom, 0)
            // The Disk page's two columns, the other way round: the results where its detail is, as wide, and what's
            // in the one picked as wide as its list.
            let results = WindowGrid.detailWidth + 2 * WholeMetrics.rowPadding
            let gap = WholeMetrics.detailGap
            let side = max(width - results - gap, 0)
            ZStack(alignment: .topLeading) {
                list
                    .frame(width: (open ? results : width) + Self.scrollRoom)
                    // Its rows' tips open in it, not under its edge.
                    .tipBounds()
                // As wide as it will be from the start, so it slides in with its rows already set.
                folder
                    .tipBounds()
                    .background(alignment: .leading) { ColumnRule().offset(x: -gap / 2) }
                    .frame(width: side + Self.scrollRoom)
                    .geometryGroup()
                    .offset(x: open ? width - side : width)
                    .opacity(open ? 1 : 0)
                    .disabled(!open)
                    .accessibilityHidden(!open)
            }
            .frame(width: proxy.size.width, alignment: .topLeading)
        }
        .clipped()
        .padding(.leading, column.edge)
        .padding(.trailing, column.edge - Self.scrollRoom)
        .task(id: request) { [request] in
            guard let folder = requested.last else { return }
            let listing =
                folder.opens ? try? await state.disk.contents(of: folder, category: request.filter?.category) : nil
            // The filter or the selection can change before this is cancelled: the next one reads it.
            guard !Task.isCancelled, self.request == request else { return }
            // Files with no names to list are a count, which the detail says better.
            contents = listing?.hits.isEmpty == true ? nil : listing
            if let contents { FileIcons.shared.preload(contents.hits.prefix(Self.readAhead).map(\.path)) }
            trail = requested
            shown = request.filter
            guard !open else { return }
            if reopening {
                reopening = false
                return open = true
            }
            // Drawn where it starts from first, or its new rows would appear where they end up.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, self.request == request else { return }
            withAnimation(WholeMotion.column) { open = true }
        }
        .onChange(of: state.disk.displayedFilter, initial: true) { old, new in
            FileIcons.shared.preload(results.hits.prefix(Self.readAhead).map(\.path))
            // Other words can keep the result open, where it was; another category changes what's in it.
            let at = requested.first.flatMap { first in results.hits.firstIndex { $0.path == first.path } }
            if let at {
                requested = [results.hits[at]] + (old?.category == new?.category ? requested.dropFirst() : [])
            } else if !requested.isEmpty {
                close()
            }
            searched = new
            let picked = selected.flatMap { path in results.hits.firstIndex { $0.path == path } }
            if picked == nil { selected = nil }
            scroller.show(picked ?? at ?? 0)
        }
        .task { await reopen() }
        .onDisappear {
            if state.nav.resultKeys?.owner == id { state.nav.resultKeys = nil }
            // A new scan takes the results away and searches it again.
            if state.disk.resultGeneration != generation, state.nav.query != nil,
                let filter = shown ?? searched
            {
                state.nav.openTrail = .init(selected: selected, paths: requested.map(\.path), filter: filter)
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
                Text("Results").font(scale.emphasis)
                Text(count).font(scale.label).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .diskColumnHead()
            ScrollView {
                RecycledRows(results.hits.count, scroller: scroller) { i in
                    let hit = results.hits[i]
                    DiskMatchRow(
                        state: state, hit: hit, biggest: results.largestBytes,
                        selected: selected == hit.path, showsPath: true, foldsShare: open
                    ) {
                        selected = hit.path
                    } open: {
                        show(hit)
                    }
                }
                .padding(.trailing, Self.scrollRoom)
                .background(OverlayScrollStyle())
            }
            .safeAreaPadding(.bottom, WholeMetrics.barClearance)
            .fadesUnderWindowBar()
        }
        .onAppear { takeKeys() }
        // Only its own: a list on its way out changes too, after the next one took them.
        .onChange(of: state.disk.displayedFilter) {
            if state.nav.resultKeys?.owner == id { takeKeys() }
        }
    }

    /// Opens what was open in the last scan's results, as deep as it still goes.
    private func reopen() async {
        guard let last = state.nav.openTrail else { return }
        state.nav.openTrail = nil
        if let path = last.selected, results.hits.contains(where: { $0.path == path }) { selected = path }
        guard let filter = state.disk.displayedFilter,
            let at = results.hits.firstIndex(where: { $0.path == last.paths.first })
        else { return }
        var trail = [results.hits[at]]
        for path in last.paths.dropFirst() where filter.category == last.filter.category {
            guard let inside = try? await state.disk.contents(of: trail[trail.count - 1], category: filter.category),
                let next = inside.hits.first(where: { $0.path == path })
            else { break }
            trail.append(next)
        }
        guard !Task.isCancelled, requested.isEmpty, state.disk.displayedFilter == filter else { return }
        reopening = true
        requested = trail
        scroller.show(at)
    }

    private func show(_ hit: DiskSearchResults.Hit) {
        selected = hit.path
        requested = [hit]
    }

    private func takeKeys() {
        state.nav.resultKeys = .init(
            owner: id,
            step: { step in
                // New words are being searched: these rows aren't theirs.
                guard isCurrent else { return }
                let at = results.hits.firstIndex { $0.path == selected }
                let next = at.map { $0 + step } ?? 0
                guard results.hits.indices.contains(next) else { return }
                selected = results.hits[next].path
                scroller.show(next)
            },
            open: {
                guard isCurrent, let hit = results.hits.first(where: { $0.path == selected }) else { return }
                show(hit)
            },
            close: { dismiss() })
    }

    private var isCurrent: Bool { !state.disk.searching && state.nav.diskFilter == state.disk.displayedFilter }

    /// Esc: closes the column, if there's one.
    private func dismiss() -> Bool {
        // One still being read is already on its way.
        guard open || !requested.isEmpty else { return false }
        close()
        return true
    }

    private var folder: some View {
        DiskMatchFolder(state: state, trail: trail, contents: contents, isFiltered: shown?.category != nil) {
            // Another category is being read: these rows are the last one's.
            guard shown?.category == state.disk.displayedFilter?.category else { return }
            requested = $0
        } close: {
            close()
        }
    }

    /// The row stays selected, and the folder's rows stay in the column until it's out of sight.
    private func close() {
        requested = []
        reopening = false
        withAnimation(WholeMotion.column) {
            open = false
        } completion: {
            guard requested.isEmpty else { return }
            trail = []
            contents = nil
        }
    }

    private var count: String {
        let total = DiskFormat.count(results.total)
        return results.total > results.hits.count ? "\(DiskFormat.count(results.hits.count)) of \(total)" : total
    }
}

/// The line between two columns, all the way down: it goes under the window's bar with the rows on both sides of it.
private struct ColumnRule: View {
    var body: some View {
        Rectangle().fill(WholeColors.hairline)
            .frame(width: WholeMetrics.hairlineWidth)
            .fadesUnderWindowBar()
            .accessibilityHidden(true)
    }
}

extension View {
    /// The line over a list of folders, as tall and as far from the rows as the Disk page's path.
    fileprivate func diskColumnHead() -> some View { modifier(DiskColumnHead()) }
}

private struct DiskColumnHead: ViewModifier {
    static let line: CGFloat = 22
    @Environment(\.wholeTypeScale) private var scale
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.line)
            .padding(.horizontal, WholeMetrics.rowPadding)
            .padding(.bottom, scale.scaled(WholeMetrics.chartGap) + 4)
    }
}

/// The right column: the path from the result, and the folder's rows, which a click selects and a double click opens in
/// their place, as in the results.
private struct DiskMatchFolder: View {
    let state: WindowState
    let trail: [DiskSearchResults.Hit]
    let contents: DiskSearchResults?
    /// The sizes are one category's.
    let isFiltered: Bool
    let navigate: ([DiskSearchResults.Hit]) -> Void
    let close: () -> Void
    @State private var picked: String?
    @State private var scroller = RowScroller()
    @Environment(\.wholeTypeScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if contents != nil || trail.count > 1 {
                HStack(spacing: scale.scaled(WholeMetrics.iconGap)) {
                    path
                    Spacer(minLength: 0)
                    // Over the rows' chevrons.
                    DiskColumnClose(close: close)
                }
                .diskColumnHead()
                .padding(.trailing, DiskMatches.scrollRoom)
            }
            if let contents, let folder = trail.last {
                rows(contents).id(folder.path)
            } else if let hit = trail.last {
                // On a short window, its button is under the bar until it's scrolled.
                ScrollView {
                    DiskMatchDetail(
                        state: state, hit: hit, isFiltered: isFiltered, close: trail.count > 1 ? nil : close
                    )
                    .padding(.horizontal, WholeMetrics.rowPadding)
                    .padding(.trailing, DiskMatches.scrollRoom)
                    .background(OverlayScrollStyle())
                }
                .scrollBounceBehavior(.basedOnSize)
                .safeAreaPadding(.bottom, WholeMetrics.barClearance)
                .fadesUnderWindowBar()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: trail.last?.path) { picked = nil }
    }

    private func rows(_ contents: DiskSearchResults) -> some View {
        ScrollView {
            VStack(spacing: WholeMetrics.rowGap) {
                RecycledRows(contents.hits.count, scroller: scroller) { i in
                    let hit = contents.hits[i]
                    DiskMatchRow(
                        state: state, hit: hit, biggest: contents.largestBytes, selected: picked == hit.path
                    ) {
                        picked = hit.path
                    } open: {
                        navigate(trail + [hit])
                    }
                }
                if contents.unnamedFiles > 0 || contents.unnamedBytes > 0 {
                    SizeRow(
                        icon: .symbol("doc.on.doc"),
                        // What's left when every file has its name is the folder's own.
                        name: contents.unnamedFiles > 0
                            ? DiskFormat.count(contents.unnamedFiles, "file here", "files here") : "The folder itself",
                        share: contents.largestBytes > 0
                            ? Double(contents.unnamedBytes) / Double(contents.largestBytes) : 0,
                        size: DiskFormat.bytes(contents.unnamedBytes), mix: contents.unnamedMix)
                }
                if contents.total > contents.hits.count {
                    Text(
                        "Showing \(DiskFormat.count(contents.hits.count)) of \(DiskFormat.count(contents.total)) items"
                    )
                    .font(scale.label).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(WholeMetrics.rowPadding)
                }
            }
            .padding(.trailing, DiskMatches.scrollRoom)
            .background(OverlayScrollStyle())
        }
        .safeAreaPadding(.bottom, WholeMetrics.barClearance)
        .fadesUnderWindowBar()
    }

    /// The Disk page's path, from the result down. The middle folds into an ellipsis only when it doesn't fit.
    private var path: some View {
        let place = trail.indices.map { i in
            Place(trail[i].name, path: trail[i].path) { navigate(Array(trail.prefix(i + 1))) }
        }
        return ViewThatFits(in: .horizontal) {
            PathLine(place: place, quiet: false, disk: state.disk)
            PathLine(place: Place.fold(place, keeping: 2), quiet: false, disk: state.disk)
            PathLine(place: Place.fold(place, keeping: 1), quiet: false, disk: state.disk)
        }
    }
}

/// The way out of the right column, at the end of its first line.
private struct DiskColumnClose: View {
    let close: () -> Void
    @Environment(\.wholeTypeScale) private var scale

    var body: some View {
        Button(action: close) { Image(systemName: "xmark").font(scale.chevron) }
            .buttonStyle(.inlineQuietCircle)
            .frame(width: scale.scaled(WholeMetrics.chevronSlot))
            .accessibilityLabel("Close")
            .help("Close (esc)")  // design-lint: allow (an icon-only button's label)
    }
}

/// A result with nothing to browse. What it is heads the column, where a folder has its path, so the name is said once
/// and there's no empty line over it; under it, what helps decide whether to keep it.
private struct DiskMatchDetail: View {
    let state: WindowState
    let hit: DiskSearchResults.Hit
    let isFiltered: Bool
    /// Nil under a path, whose line has it.
    let close: (() -> Void)?
    /// With its path, so one file's date is never shown for another.
    @State private var modified: (path: String, date: Date?)?
    @Environment(\.wholeTypeScale) private var scale

    private static let icon: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: scale.scaled(WholeMetrics.sectionGap)) {
            HStack(spacing: scale.scaled(WholeMetrics.iconGap)) {
                FileIcon(path: hit.path)
                    .frame(width: scale.scaled(Self.icon), height: scale.scaled(Self.icon))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                    Text(hit.name).font(scale.groupTitle).lineLimit(1).truncationMode(.middle)
                        .truncationTip(hit.name)
                    Text(mono: DiskAnalyzerModel.display(hit.parent), WholeType.Mono.caption)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .wholeTip(hit.path, mono: true)
                }
                Spacer(minLength: 0)
                if close != nil { Color.clear.frame(width: scale.scaled(WholeMetrics.chevronSlot), height: 0) }
            }
            .contentShape(Rectangle())
            .diskReference(hit.path, folder: hit.isFolder)
            .contextMenu { DiskItemMenu(disk: state.disk, path: hit.path, folder: hit.isFolder) }
            // On the columns' first line, where a folder's is.
            .overlay(alignment: .topTrailing) {
                if let close { DiskColumnClose(close: close).frame(height: DiskColumnHead.line) }
            }
            Divider()
            VStack(spacing: scale.scaled(WholeMetrics.statGap)) {
                RowHeader(title: "Kind", stats: [.init(DiskItemFacts.kind(name: hit.name, isFolder: hit.isFolder))])
                RowHeader(
                    title: !isFiltered || !hit.isFolder ? "Size" : "Matching size",
                    // A partial or already counted size says so, as its row does.
                    stats: [hit.note.map { .init($0, hit.sizeText) } ?? .init(hit.sizeText)])
                if let files = hit.files { RowHeader(title: "Files", stats: [.init(DiskFormat.count(files))]) }
                // A folder's date is only its list's, not its contents'.
                if !hit.isFolder {
                    RowHeader(
                        title: "Modified",
                        stats: [
                            .init(
                                (modified?.path == hit.path ? modified?.date : nil)?
                                    .formatted(.dateTime.day().month(.abbreviated).year()) ?? MonitorFormat.missing)
                        ])
                }
            }
            FolderActions(state: state, path: hit.path, asks: hit.isFolder)
                .padding(.top, WholeMetrics.lineGap)
        }
        .task(id: hit.path) {
            guard !hit.isFolder else { return }
            let date = await DiskItemFacts.modified(hit.path)
            if !Task.isCancelled { modified = (hit.path, date) }
        }
    }
}

extension DiskSearchResults.Hit {
    fileprivate var note: String? {
        if bytes == nil { return "not read" }
        if isProtected { return "protected" }
        if isExtraLink { return "hard link" }
        return isReadable ? nil : "partly read"
    }
    fileprivate var sizeText: String { bytes.map(DiskFormat.bytes) ?? MonitorFormat.missing }
}

/// A result, or an item of the folder beside the results, as the Disk page's row (`SizeRow`).
private struct DiskMatchRow: View {
    let state: WindowState
    let hit: DiskSearchResults.Hit
    let biggest: UInt64
    let selected: Bool
    var showsPath = false
    var foldsShare = false
    let select: () -> Void
    let open: () -> Void

    var body: some View {
        Button(action: select) {
            SizeRow(
                icon: .file(URL(filePath: hit.path)), name: hit.name,
                subtitle: showsPath ? DiskAnalyzerModel.display(hit.parent) : nil, note: hit.note,
                noteIsError: hit.bytes == nil,
                share: biggest > 0 ? Double(hit.bytes ?? 0) / Double(biggest) : 0, size: hit.sizeText, mix: hit.mix,
                opens: hit.opens, selected: selected, shareGap: showsPath ? WholeMetrics.inset : SizeRow.nameGap,
                foldsShare: foldsShare,
                snapsSelection: true,
                iconSide: showsPath ? SizeRow.resultIcon : nil)
        }
        .buttonStyle(.still)
        .diskReference(hit.path, folder: hit.isFolder)
        .simultaneousGesture(TapGesture(count: 2).onEnded(open))
        .accessibilityAction(named: "Open", open)
        .accessibilityAction(named: "Reveal in Finder") { state.disk.revealInFinder(hit.path) }
        .contextMenu {
            DiskItemMenu(
                disk: state.disk, path: hit.path, folder: hit.isFolder, open: hit.opens ? open : nil)
        }
    }
}

/// A finished scan: the breadcrumbs, the folder's children by size (the list, or the sunburst: `DiskView`), and the
/// detail of the selection (or of the folder shown) beside them, or under them when the window is narrow. Return or a
/// double-click opens a row, Back (⌘[) or ← goes up, ↑ and ↓ move the selection.
private struct DiskBrowserView: View {
    let disk: DiskAnalyzerModel
    let browser: DiskBrowser
    let treeID: DiskAnalyzerModel.TreeID
    let view: DiskView
    let state: WindowState

    @FocusState private var focused: Bool
    @State private var scroller = RowScroller()
    /// The row last picked with the pointer, which stays where it is under it.
    @State private var clicked: Int?
    @Environment(\.windowColumn) private var column
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.isLayout) private var isLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isLayout {
                PathLine(
                    place: crumbs.map { crumb in
                        .init(crumb.name, path: browser.result.tree.path(of: crumb.id)) { disk.go(to: crumb.id) }
                    }, quiet: false, disk: disk
                )
                .frame(height: 22)
                .padding(.horizontal, column.side)
                .padding(.bottom, typeScale.scaled(WholeMetrics.chartGap) + 4)
            } else {
                // Back's highlight aligns with the list rows' surface edge (`column.edge`), putting the chevron on the
                // text line.
                Breadcrumbs(crumbs: crumbs) { disk.go(to: $0) }
                    .padding(.horizontal, column.edge)
                    .padding(.bottom, typeScale.scaled(WholeMetrics.chartGap))
            }
            // In the new window, room between the folders and their detail, so the sunburst's outer ring doesn't
            // crowd the detail's figures.
            HStack(
                alignment: .top, spacing: isLayout ? WholeMetrics.detailGap : WindowGrid.gutter - WholeMetrics.edgeInset
            ) {
                Group {
                    switch view {
                    case .list: list
                    case .sunburst:
                        DiskSunburstView(
                            disk: disk, browser: browser, treeID: treeID, searching: state.nav.query != nil)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .geometryGroup()
                // A row's tip stays in the visible list (below the top row, above the bottom one), not clipped.
                .tipBounds()
                .clipped()
                ScrollView {
                    DiskDetail(disk: disk, browser: browser, state: state)
                        // The detail column grows with the window's grid (`WindowGrid.detailWidth`): wide enough for
                        // `Quick Clean` and a size, with the list beside it keeping a folder's name whole.
                        .frame(width: WindowGrid.detailWidth, alignment: .topLeading)
                        .padding(.trailing, column.side)
                        .background(OverlayScrollStyle())
                }
                .scrollBounceBehavior(.basedOnSize)
                .safeAreaPadding(.bottom, WholeMetrics.barClearance)
                .fadesUnderWindowBar()
                .tipBounds()
                .frame(width: WindowGrid.detailWidth + column.side)
                .zIndex(1)
            }
        }
        .clipped()
    }

    private var crumbs: [Breadcrumbs.Crumb] {
        browser.breadcrumbs.map { Breadcrumbs.Crumb(id: $0.id, name: $0.id == 0 ? disk.rootName : $0.name) }
    }

    private var list: some View {
        // Shares are against the biggest row, so the segments spread out whatever the folder's own size.
        // The folder's own files can outweigh every subfolder: they count too.
        let biggest = max(
            browser.rows.first { !$0.listingFailed }?.allocatedBytes ?? 0, browser.filesHere?.allocatedBytes ?? 0)
        return Group {
            ScrollView {
                VStack(spacing: WholeMetrics.rowGap) {
                    RecycledRows(browser.rows.count, scroller: scroller) { i in
                        let row = browser.rows[i]
                        DiskRow(
                            row: row, biggest: biggest, selected: row.id == browser.selection,
                            focused: focused && row.id == browser.selection,
                            select: {
                                clicked = row.id
                                disk.select(row.id)
                                focused = true
                            },
                            open: { disk.open(row.id) }
                        )
                        .contextMenu { menu(row) }
                    }
                    if let here = browser.filesHere {
                        SizeRow(
                            icon: .symbol("doc.on.doc"),
                            name: DiskFormat.count(here.files, "file in this folder", "files in this folder"),
                            share: biggest > 0 ? Double(here.allocatedBytes) / Double(biggest) : 0,
                            size: DiskFormat.bytes(here.allocatedBytes),
                            mix: DiskCategoryTotals(here.category, here.allocatedBytes))
                    }
                    if let smaller = browser.smallerItems {
                        SizeRow(
                            icon: .symbol("ellipsis.circle"),
                            name: DiskFormat.count(smaller.count, "smaller folder", "smaller folders"),
                            note: smaller.listingFailed > 0 || !smaller.isReadable ? "partly read" : nil,
                            share: biggest > 0 ? Double(smaller.allocatedBytes) / Double(biggest) : 0,
                            size: DiskFormat.bytes(smaller.allocatedBytes), mix: smaller.categories)
                    }
                }
                .background(OverlayScrollStyle())
                .padding(.leading, column.edge)
                .padding(.trailing, WholeMetrics.edgeInset)
            }
            .safeAreaPadding(.bottom, WholeMetrics.barClearance)
            .fadesUnderWindowBar()
            .focusable()
            .focused($focused)
            // Selection is the keyboard cue; no outline surrounds the list or the selected row.
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .up: disk.moveSelection(by: -1)
                case .down: disk.moveSelection(by: 1)
                case .left: disk.up()
                case .right: if let selection = browser.selection { disk.open(selection) }
                default: break
                }
            }
            .onKeyPress(.return) {
                guard let selection = browser.selection else { return .ignored }
                disk.open(selection)
                return .handled
            }
            .onExitCommand { disk.select(nil) }
            .onChange(of: browser.selection) { _, selection in
                defer { clicked = nil }
                if selection != clicked, let at = browser.rows.firstIndex(where: { $0.id == selection }) {
                    scroller.show(at)
                }
            }
            .onChange(of: browser.current, initial: true) { _, _ in
                // A row revealed from the popover's drawer is selected in the folder that opens: it's the one to see.
                scroller.show(browser.rows.firstIndex { $0.id == browser.selection } ?? 0)
                if state.nav.query == nil { focused = true }
            }
            // The rows' icons, read off the main thread ahead of the rows the list makes as it scrolls.
            .onChange(of: Folder(index: browser.current, scannedAt: browser.result.scannedAt), initial: true) {
                FileIcons.shared.preload(browser.rows.map(\.path))
            }
        }
    }

    /// The folder shown, in which scan: its rows' icons are read again when it changes.
    private struct Folder: Equatable {
        let index: Int
        let scannedAt: Date
    }

    private func menu(_ row: DiskBrowser.Row) -> some View {
        DiskItemMenu(disk: disk, path: row.path, open: row.canOpen ? { disk.open(row.id) } : nil)
    }
}

/// The folder shown as a sunburst (`Sunburst`), in the list's place: the same selection and folder as the list, so
/// switching views keeps the place. A click selects an arc's folder (the detail describes it, however deep), a double
/// click opens it, a click in the middle goes up; ← goes up, esc clears the selection, Return or → opens it, and ↑ ↓ move
/// it through the first ring (the list's rows). The layout is made off the main actor when the folder or the scan
/// changes (`DiskSunburst.make`), from the scan in memory: nothing is read from the disk, and the last layout stays
/// for the moment it takes, so the chart zooms from one to the next (`SunburstZoom`).
private struct DiskSunburstView: View {
    let disk: DiskAnalyzerModel
    let browser: DiskBrowser
    let treeID: DiskAnalyzerModel.TreeID
    private var current: Bool { treeID == disk.treeID }

    let searching: Bool
    @State private var layout: DiskSunburst?
    @FocusState private var focused: Bool
    @Environment(\.windowColumn) private var column
    @Environment(\.wholeTypeScale) private var typeScale

    var body: some View {
        ZStack {
            // The last layout stays for the moment the next one takes (same scan), so the chart zooms from it to the
            // next; a layout from an earlier scan is dropped at once so old folder indices are never queried against
            // the new browser.
            if current, let layout, layout.scannedAt == browser.result.scannedAt {
                Sunburst(
                    layout: layout, name: name(layout.center), selection: browser.selection,
                    canGoUp: layout.center != 0,
                    select: {
                        guard current else { return }
                        disk.select($0)
                        focused = true
                    },
                    open: { if current { disk.open($0) } }, up: { if current { disk.up() } },
                    path: { folder in
                        let tree = browser.result.tree
                        return current && tree.folders.indices.contains(folder) ? tree.path(of: folder) : nil
                    }
                ) { folder in
                    menu(folder)
                }
            }
        }
        .padding(.leading, column.side)
        // With the breadcrumbs' chartGap (6 pt), gives blockGap (20 pt) above the chart.
        .padding(.top, typeScale.scaled(WholeMetrics.groupGap))
        .padding(.bottom, WholeMetrics.barClearance + typeScale.scaled(WholeMetrics.blockGap))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focused($focused)
        // The selected arc's outline is the keyboard cue, as the list's selected row.
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard current else { return }
            switch direction {
            case .up: moveSelection(by: -1)
            case .down: moveSelection(by: 1)
            case .left: disk.up()
            case .right: if let selection = browser.selection { disk.open(selection) }
            default: break
            }
        }
        .onKeyPress(.return) {
            guard current, let selection = browser.selection else { return .ignored }
            disk.open(selection)
            return .handled
        }
        .onExitCommand { if current { disk.select(nil) } }
        .onChange(of: browser.current, initial: true) { if !searching { focused = true } }
        .task(id: Layout(center: browser.current, treeID: treeID)) {
            let made = await DiskSunburst.make(browser)
            guard current, !Task.isCancelled else { return }
            layout = made
        }
    }

    /// What the layout is made for: the folder shown, in which scan.
    private struct Layout: Equatable {
        let center: Int
        let treeID: DiskAnalyzerModel.TreeID
    }

    /// Steps through the sunburst's visible first-ring folder arcs rather than `browser.rows` (which is capped at 100
    /// and can include folded-out folders).
    private func moveSelection(by step: Int) {
        guard current, let layout, layout.scannedAt == browser.result.scannedAt else { return }
        disk.moveSelection(by: step, among: layout.ring(1).compactMap(\.folder))
    }

    /// The name of the folder in the hole: the scan's root as Finder names it (`Macintosh HD`).
    private func name(_ folder: Int) -> String {
        let folders = browser.result.tree.folders
        return folder == 0 || !folders.indices.contains(folder) ? disk.rootName : folders[folder].name
    }

    @ViewBuilder private func menu(_ folder: Int) -> some View {
        if current, browser.result.tree.folders.indices.contains(folder) {
            DiskItemMenu(
                disk: disk, path: browser.result.tree.path(of: folder),
                open: folder != browser.current && browser.canOpen(descendant: folder)
                    ? { if current { disk.open(folder) } } : nil)
        }
    }
}

/// What a right click on a folder or a file offers, the same wherever it's shown: the list, the sunburst, the search's
/// columns, a path, a detail and the popover's drawer. A file has nothing to ask about that its folder doesn't.
struct DiskItemMenu: View {
    let disk: DiskAnalyzerModel
    let path: String
    var folder = true
    /// Off in the popover, which has no toast.
    var inWindow = true
    var open: (() -> Void)?

    var body: some View {
        if let open { Button("Open", action: open) }
        if folder, path != "/" { Button("Ask your agent") { disk.askAgent(about: path, inWindow: inWindow) } }
        Divider()
        Button("Reveal in Finder") { disk.revealInFinder(path) }
        Button("Copy Path") { disk.copyPath(path, inWindow: inWindow) }
    }
}

/// One child of the folder shown, as a `SizeRow` in a `.still` button: a click selects it (with the row's press
/// state, as the drawer's rows), a double click or Return opens it (its chevron is only a hint). A folder that
/// couldn't be listed shows `—` and says so, never 0 B; a protected one is one size that doesn't open; one read only
/// in part says so after its name.
private struct DiskRow: View {
    let row: DiskBrowser.Row
    let biggest: UInt64
    let selected: Bool
    let focused: Bool
    let select: () -> Void
    let open: () -> Void

    var body: some View {
        Button(action: select) {
            SizeRow(
                icon: .file(URL(filePath: row.path)), name: row.name, note: row.note,
                noteIsError: row.listingFailed, share: row.share(of: biggest), size: row.sizeText,
                mix: row.categories, opens: row.canOpen, selected: selected, focused: focused)
        }
        .buttonStyle(.still)
        .diskReference(row.path, folder: true)
        .simultaneousGesture(TapGesture(count: 2).onEnded(open))
        .accessibilityAction(named: "Open") { if row.canOpen { open() } }
    }
}

/// A row of a scan as a `SizeRow` shows it, in the window and the popover's drawer.
extension DiskBrowser.Row {
    /// The quiet note after the name: why its size is unknown or only part of it.
    var note: String? {
        if listingFailed { return "couldn’t be read" }
        if isProtected { return "protected" }
        if !isReadable { return "partly read" }
        return nil
    }

    /// Its size, `—` when its listing failed (never 0 B).
    var sizeText: String {
        listingFailed ? MonitorFormat.missing : DiskFormat.bytes(allocatedBytes)
    }

    /// Its share of the biggest row in the list, for `ShareSegments`; none when its size is unknown.
    func share(of biggest: UInt64) -> Double {
        listingFailed || biggest == 0 ? 0 : Double(allocatedBytes) / Double(biggest)
    }
}

/// The detail beside the list or sunburst. The selected item and
/// the opened folder share a layout: Finder icon, name and path, size and files, a size tip when it couldn't be read
/// whole, and Reveal in Finder. Quick Clean uses measured caches within the folder.
/// At the scan's root the opened folder also shows the used space the scan didn't find, named as on the bar.
struct DiskDetail: View {
    @Environment(\.wholeTypeScale) private var typeScale
    @Environment(\.isLayout) private var isLayout
    let disk: DiskAnalyzerModel
    let browser: DiskBrowser
    let state: WindowState

    var body: some View {
        if let row = browser.selectedRow ?? browser.currentRow {
            column(row)
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func column(_ row: DiskBrowser.Row) -> some View {
        let caches = state.clean.quickCleanBytes(in: row.path, fixture: disk.volumeIsFixture)
        let uncovered = uncovered(row)
        let iconSize = typeScale.scaled(WholeMetrics.diskDetailIcon)
        return VStack(alignment: .leading, spacing: typeScale.scaled(WholeMetrics.sectionGap)) {
            FileIcon(path: row.path)
                .frame(width: iconSize, height: iconSize)
                .diskReference(row.path, folder: true)
                .contextMenu { DiskItemMenu(disk: disk, path: row.path) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WholeMetrics.lineGap) {
                Text(row.id == 0 ? disk.rootName : row.name)
                    .font(isLayout ? typeScale.groupTitle : typeScale.title)
                    .lineLimit(1).truncationMode(.middle)
                    // Not the path under it, whose text can be selected.
                    .diskReference(row.path, folder: true)
                path(row)
            }
            Divider()
            VStack(spacing: typeScale.scaled(WholeMetrics.statGap)) {
                RowHeader(title: disk.displayedFilter == nil ? "Size" : "Matching size", stats: [.init(row.sizeText)])
                    .wholeTip(note(row) ?? "", enabled: note(row) != nil)
                RowHeader(title: "Files", stats: [.init(files(row))])
                if disk.displayedFilter != nil {
                    EmptyView()
                } else if let uncovered {
                    RowHeader(title: uncovered.name, stats: [.init(uncovered.size)]).wholeTip(uncovered.tip)
                } else {
                    RowHeader(
                        title: "Quick Clean", stats: [.init(caches.map(DiskFormat.bytes) ?? MonitorFormat.missing)]
                    )
                    .wholeTip(
                        caches == nil
                            ? "No measured Quick Clean caches here."
                            : "Estimated caches in this folder and its subfolders. Some apps may need to quit first.")
                }
            }
            FolderActions(state: state, path: row.path, asks: row.id != 0)
                .padding(.top, typeScale.scaled(Self.actionGap))
        }
        .padding(.top, typeScale.scaled(WholeMetrics.statGap))
    }

    /// Extra room above the detail column's action.
    private static let actionGap: CGFloat = 4
    private func path(_ row: DiskBrowser.Row) -> some View {
        Text(mono: DiskAnalyzerModel.display(row.path), WholeType.Mono.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .wholeTip(row.path, mono: true)
    }

    private func files(_ row: DiskBrowser.Row) -> String {
        row.listingFailed ? MonitorFormat.missing : DiskFormat.count(row.files)
    }

    /// The used space the scan didn't find, at its root only: the disk bar's gray part (`DiskUsedBreakdown`), under its
    /// name there (`Hidden`, or `Not scanned` after a scan of one folder). It's why the root's total is less than the
    /// bar's used space, and it isn't in the list; the tip says what it is, never that the two add up exactly (the bar
    /// is the volume as the scan started).
    private func uncovered(_ folder: DiskBrowser.Row) -> (name: String, size: String, tip: String)? {
        guard folder.id == 0, let breakdown = disk.breakdown(disk.displayVolume), breakdown.uncoveredBytes > 0 else {
            return nil
        }
        let tip =
            switch breakdown.uncovered {
            case .hidden:
                "Used space the scan couldn’t see: snapshots, other volumes in the container, and what couldn’t be read. It’s on the disk bar, not in the list."
            case .notScanned: "Used space outside the scanned folder. It’s on the disk bar, not in the list."
            }
        return (breakdown.uncovered.name, DiskFormat.bytes(breakdown.uncoveredBytes), tip)
    }

    private func note(_ row: DiskBrowser.Row) -> String? {
        if row.listingFailed { return "Whole couldn’t read this folder, so its size is unknown." }
        if row.isProtected { return "A protected folder, counted as one size." }
        if !row.isReadable { return "Some folders couldn’t be read. Their sizes aren’t included." }
        return nil
    }
}

/// When the scan ran. Hovering it shows when exactly, how long it took and what it couldn't read, what's only in iCloud
/// or the space it didn't find (WholeKit's own sentences, the same as `whole`'s). VoiceOver reads it all as one element.
struct DiskScanStatus: View {
    @Environment(\.wholeTheme) private var theme
    let summary: DiskScanSummary
    /// A scan was stopped, and this is the one before it.
    let stopped: Bool

    /// Debug: `-WholeDebugFooterHover YES` starts with the detail open, for screenshots.
    @State private var pointing = false
    @State private var hovered = Self.debugHover
    /// The line's frame and the tip's size, in global coordinates, for `TipPlacement`.
    @State private var frame = CGRect.zero
    @State private var tipSize = CGSize.zero
    @Environment(\.tipBounds) private var tipBounds

    var body: some View {
        let time = DiskScanTime.short(summary.scannedAt)
        let scanned = stopped ? "Scan stopped" : "Scanned \(time)"
        let facts =
            (stopped ? ["Showing the last completed scan."] : []) + [DiskScanTime.detail(summary)] + summary.detailLines
        Label(scanned, systemImage: stopped ? "stop.circle" : "clock")
            .monospacedDigit()
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame = $0 }
            .pointerOver { pointing = $0 }
            .task(id: pointing) {
                guard pointing else { hovered = Self.debugHover; return }
                guard (try? await Task.sleep(for: WholeMotion.tipDelay)) != nil else { return }
                hovered = true
            }
            .overlay(alignment: .topLeading) {
                if hovered {
                    FactsTip(lines: facts)
                        .background(theme.shape(.card).fill(WholeSurface.panel))
                        .shadow(color: WholeColors.shadow, radius: WholeMetrics.edgeInset, y: WholeMetrics.rowGap)
                        .fixedSize()
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { tipSize = $0 }
                        // Placed once its size is known, so it never shows in a wrong place first.
                        .opacity(tipSize == .zero ? 0 : 1)
                        .offset(TipPlacement.offset(anchor: frame, pin: frame, size: tipSize, bounds: tipBounds))
                        .transition(.identity)
                        .allowsHitTesting(false)
                }
            }
            .preference(key: TipOpenKey.self, value: hovered)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(([scanned] + facts).joined(separator: ". "))
    }

    #if DEBUG
        private static var debugHover: Bool { UserDefaults.standard.bool(forKey: "WholeDebugFooterHover") }
    #else
        private static let debugHover = false
    #endif
}

/// When a scan ran, as the window's header says it: absolute, so no timer keeps it true.
enum DiskScanTime {
    /// `at 14:32` today, `on 25 Nov` before: short enough beside Rescan never to truncate.
    static func short(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? "at \(date.formatted(date: .omitted, time: .shortened))"
            : "on \(date.formatted(.dateTime.day().month(.abbreviated)))"
    }

    /// The header's tip: `Scanned at 14:32 in 41 s`, or `Scanned on 25 Nov 2026 at 14:32 in 41 s`.
    static func detail(_ summary: DiskScanSummary) -> String {
        let date = summary.scannedAt
        let time = date.formatted(date: .omitted, time: .shortened)
        let when =
            Calendar.current.isDateInToday(date)
            ? "at \(time)" : "on \(date.formatted(date: .abbreviated, time: .omitted)) at \(time)"
        return "Scanned \(when) in \(summary.durationText)"
    }
}
