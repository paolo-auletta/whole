import AppKit
import SwiftUI
import WholeKit

// Cards open individual tools and settings. The sentence becomes the search field.
// Folders have their own path above the list.

/// Where each page is inside itself. A change of page starts over.
@Observable final class PageNav {
    var tool: ToolPage?
    /// Nil is all of them.
    var settings: SettingsPage?
    /// What the pointer is on, which the sentence describes.
    var pointedTool: ToolPage?
    var pointedSettings: SettingsPage?
    /// Nil while not searching.
    var query: String?
    var scope: SearchScope?
    var toolsOn: Bool? { if case .enabled(let value) = scope { value } else { nil } }
    var settingsFilter: SettingsPage? { if case .settings(let page) = scope { page } else { nil } }
    var category: DiskCategory? { if case .category(let category) = scope { category } else { nil } }
    /// What the search field's ↑, ↓, Return and esc do to the results under it, while there are any.
    struct ResultKeys {
        /// The list that set them: the next one can be up before the last one leaves.
        let owner: UUID
        let step: (Int) -> Void
        let open: () -> Void
        /// Whether there was something to close before the search itself.
        let close: () -> Bool
    }
    @ObservationIgnored var resultKeys: ResultKeys?
    /// The result selected and the folders open beside them when a new scan replaced them, for the same ones in it.
    struct OpenTrail {
        let selected: String?
        let paths: [String]
        let filter: DiskFilter
    }
    @ObservationIgnored var openTrail: OpenTrail?
    var diskFilter: DiskFilter { .init(category: category, text: query ?? "") }

    /// Takes a filter, or lets go of the one it has, all in one frame: the list changes with it, and a fade showed two
    /// names over each other. An open search stays open.
    func choose(_ next: SearchScope?) {
        scope = next == scope ? nil : next
    }

    #if DEBUG
        /// `-WholeDebugNav awake|permissions|find:text` opens there, for screenshots.
        init() { openDebugPlace() }

        private func openDebugPlace() {
            let name = UserDefaults.standard.string(forKey: "WholeDebugNav") ?? ""
            tool = ToolPage(rawValue: name)
            settings = SettingsPage(rawValue: name)
            if name.hasPrefix("find") { query = String(name.dropFirst(5)) }
        }
    #endif

    func leave() {
        home()
        #if DEBUG
            if StatusItemController.hidden { openDebugPlace() }
        #endif
    }

    /// The page as it opens.
    func home() {
        open(Optional<ToolPage>.none)
        settings = nil
    }

    func open(_ tool: ToolPage?) {
        self.tool = tool
        close()
    }

    func open(_ page: SettingsPage?) {
        settings = page
        close()
    }

    /// Opens the search, or closes it.
    func toggleSearch() {
        withAnimation(WholeMotion.search) {
            if query == nil { query = "" } else { close() }
        }
    }

    func close() {
        query = nil
        scope = nil
        pointedTool = nil
        pointedSettings = nil
        openTrail = nil
    }
}

enum ToolPage: String, CaseIterable, Identifiable {
    case capture, speed, awake
    var id: Self { self }

    var title: String {
        switch self {
        case .capture: "Quick Capture"
        case .speed: "Speed Test"
        case .awake: "Keep Awake"
        }
    }

    var symbol: String {
        switch self {
        case .capture: QuickCapture.symbol
        case .speed: "gauge.with.dots.needle.50percent"
        case .awake: "cup.and.heat.waves"
        }
    }

    var keywords: String {
        switch self {
        case .capture: "markdown format plain text shortcut screen recording"
        case .speed: "download upload network menu bar"
        case .awake: "time timer minutes lid closed menu bar default presets add extend"
        }
    }

    /// After its name, as one sentence.
    var does: String {
        switch self {
        case .capture: "copies any text on screen"
        case .speed: "measures your internet"
        case .awake: "stops your Mac from sleeping"
        }
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case appearance, menuBar, permissions
    var id: Self { self }
    var title: String { self == .menuBar ? "Menu Bar" : rawValue.capitalized }

    var symbol: String {
        switch self {
        case .appearance: "paintpalette"
        case .menuBar: "menubar.rectangle"
        case .permissions: "hand.raised"
        }
    }

    var words: String {
        switch self {
        case .appearance:
            "general color scheme light dark system corners squircle geometric surface liquid glass classic reduce motion"
        case .menuBar:
            "icon activity style show position tabs popover tools monitor network keep awake speed test quick capture"
        case .permissions:
            "full disk access allow screen recording quick capture agent supervised full access open at login start login items privacy share anonymous usage"
        }
    }

    func matches(_ query: String) -> Bool {
        SearchTerms(query).matches("\(title) \(words)")
    }
}

/// A step of the line over the sentence. The last one is where you are.
struct Place {
    let name: String
    var go: (() -> Void)?
    /// The folder it stands for, for its own context menu.
    var path: String?
    /// The steps an ellipsis stands for, in its menu.
    var folded: [Place] = []

    init(_ name: String, path: String? = nil, go: (() -> Void)? = nil) {
        self.name = name
        self.path = path
        self.go = go
    }

    /// `place` with its middle in one ellipsis, keeping the last `tail` steps.
    static func fold(_ place: [Place], keeping tail: Int) -> [Place] {
        guard place.count > tail + 1 else { return place }
        var ellipsis = Place("…")
        ellipsis.folded = Array(place[1..<(place.count - tail)])
        // Going up from the step after it.
        ellipsis.go = ellipsis.folded.last?.go
        return [place[0], ellipsis] + place.suffix(tail)
    }
}

extension EnvironmentValues {
    /// In one of the layouts being compared: figures in the header's face, cards without an outline.
    @Entry var isLayout = false

}

struct LayoutEnvironment: ViewModifier {
    let state: WindowState

    func body(content: Content) -> some View {
        let on = HeaderIdeas.shared.idea.isLayout
        content
            .environment(\.isLayout, on)
            // The rest of the page comes up to the header.
            .environment(\.wholeTypeScale, WholeType.Scale(factor: on ? 1.1 : 1))
    }
}

// MARK: - The header

/// The line that names the page, the sentence about it, and the page's controls on the sentence's line.
struct LayoutHead<Controls: View>: View {
    let state: WindowState
    let place: [Place]
    let words: PageHead.Words
    /// What a search looks through, nil where there's nothing to search.
    var searches: String?
    var filters: [SearchScope] = []
    /// What's under the pointer, named by the same chip whether or not the page searches.
    var previewScope: SearchScope?
    var scopeValue: PageHead.Words?
    var besidePlace: AnyView?
    var status: AnyView?
    @Environment(\.wholeTypeScale) private var typeScale
    @ViewBuilder var controls: Controls
    @State private var controlTipOpen = false

    @Environment(\.titleBarLine) private var titleBarLine
    @Environment(\.windowColumn) private var column
    private var nav: PageNav { state.nav }

    private static var lineHeight: CGFloat { 36 }
    private static var placeHeight: CGFloat { 22 }
    /// Between the page's name and the sentence: as far as the folders' line is from the first folder.
    private static var placeGap: CGFloat { 8 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 2 * titleBarLine - 4)
            HStack(alignment: .firstTextBaseline, spacing: WholeMetrics.boxGap) {
                PathLine(place: place)
                besidePlace
                Spacer(minLength: 0)
                status?.font(typeScale.caption).foregroundStyle(.secondary)
                    .opacity(controlTipOpen ? 0 : 1)
                    .wholeAnimation(WholeMotion.tip, value: controlTipOpen)
            }
            .frame(height: Self.placeHeight).padding(.bottom, Self.placeGap).raisesOpenTip()
            line.frame(height: Self.lineHeight).raisesOpenTip()
                .onPreferenceChange(TipOpenKey.self) { controlTipOpen = $0 }
            if nav.query != nil, !filters.isEmpty {
                // Kept while a filter is on, folded, so its choices are all there again when it goes.
                let folded = nav.scope != nil
                HeadFilters(nav: nav, items: filters)
                    .padding(.top, 12)
                    .frame(height: folded ? 0 : CapsuleButtonStyle.height + 12, alignment: .bottom)
                    .clipped()
                    // Clipping alone leaves the scroll view over the chip and Close Search.
                    .allowsHitTesting(!folded)
                    .disabled(folded)
                    .accessibilityHidden(folded)
                    // Clear the choices before the disk bar passes through their old position.
                    .transition(
                        .asymmetric(insertion: .opacity, removal: .opacity.animation(WholeMotion.iconFade(in: false))))
            }
        }
        .padding(.horizontal, column.side)
    }

    private var line: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            sentence.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: WholeMetrics.boxGap) {
                if searches != nil { HeadSearchButton(nav: nav) }
                controls
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var sentence: some View {
        if nav.query != nil, searches != nil {
            HeadSearchField(nav: nav, prompt: searches ?? "Search").transition(WholeMotion.handOver)
        } else if let scope = previewScope ?? (searches == nil ? nil : nav.scope), let scopeValue {
            HStack(spacing: WholeMetrics.boxGap) {
                SearchPrefix(scope: scope) { nav.choose(nil) }
                    .allowsHitTesting(scope == nav.scope)
                    .accessibilityHidden(scope != nav.scope)
                PageHead.Sentence(words: scopeValue)
            }
            .font(PageHead.font)
            .transition(WholeMotion.handOver)
        } else {
            PageHead.Sentence(words: words)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .transition(WholeMotion.handOver)
        }
    }
}

/// The one breadcrumb: `Disk › Clean app caches` over the sentence, `Macintosh HD › Users` over the folders. Every step
/// but the last goes there, and ⌘[ goes up one. A step's highlight is its own padding, all of which takes the click; the
/// steps overlap by it, so the gaps between the words stay even on both sides of each ›.
struct PathLine: View {
    let place: [Place]
    var quiet = true
    /// Gives each folder in it a context menu.
    var disk: DiskAnalyzerModel?
    @Environment(\.wholeTypeScale) private var typeScale

    private static let gap: CGFloat = 7
    private static var padding: CGSize { InlineButtonStyle.padding }

    var body: some View {
        HStack(spacing: Self.gap - Self.padding.width) {
            ForEach(place.indices, id: \.self) { index in
                let last = index == place.count - 1
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Group {
                    if !place[index].folded.isEmpty {
                        Menu {
                            ForEach(place[index].folded.indices, id: \.self) { i in
                                Button(place[index].folded[i].name) { place[index].folded[i].go?() }
                            }
                        } label: {
                            Text(place[index].name)
                        }
                        .menuStyle(.button).buttonStyle(StepStyle()).menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Enclosing folders")
                    } else if !last, let go = place[index].go {
                        Button(place[index].name, action: go).buttonStyle(StepStyle())
                    } else {
                        Text(place[index].name)
                            .foregroundStyle(place.count == 1 && quiet ? .secondary : .primary)
                            .padding(.horizontal, Self.padding.width)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .contextMenu {
                    if let disk, let path = place[index].path { DiskItemMenu(disk: disk, path: path) }
                }
                .layoutPriority(last || index == 0 ? 1 : 0)
            }
        }
        .font(typeScale.emphasis)
        // The first word on the column's edge, its highlight out in the margin.
        .padding(.horizontal, -Self.padding.width)
        .background { back }
    }

    /// ⌘[ without a button to see: the line's steps already go back.
    @ViewBuilder private var back: some View {
        if place.count > 1, let up = place[place.count - 2].go {
            Button("Back", action: up)
                .keyboardShortcut("[", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    /// Words in a highlight as big as what takes the click.
    private struct StepStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Step(configuration: configuration).clickPointer()
        }

        private struct Step: View {
            let configuration: Configuration
            @State private var hovered = false
            @Environment(\.wholeTheme) private var theme
            @Environment(\.isEnabled) private var isEnabled

            var body: some View {
                let shape = theme.shape(.row)
                let lit = (hovered || configuration.isPressed) && isEnabled
                configuration.label
                    .foregroundStyle(lit ? .primary : .secondary)
                    // Offset the trailing side bearing without moving the next separator.
                    .padding(.leading, PathLine.padding.width)
                    .padding(.trailing, PathLine.padding.width - 1)
                    .padding(.vertical, PathLine.padding.height)
                    .background { HighlightFill(shape, fill: lit ? WholeFill.hover : .clear) }
                    .contentShape(shape)
                    .pointerOver { hovered = $0 }
                    .padding(.trailing, 1)
            }
        }
    }
}

enum SearchScope: Hashable {
    case enabled(Bool), settings(SettingsPage), category(DiskCategory)
    /// A part of the disk bar that's no category (`Free`, `To clean`): only previewed, never a filter.
    case part(String, Color)
    var title: String {
        switch self {
        case .enabled(let on): on ? "On" : "Off"
        case .settings(let page): page.title
        case .category(let category): category.name
        case .part(let name, _): name
        }
    }
}

/// The available filters before a choice moves into the search field.
private struct ScopeChip: View {
    @Environment(\.diskCategoryRanking) private var ranking
    @Environment(\.wholeTheme) private var theme
    let scope: SearchScope
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let title = scope.title
        let shape = theme.shape(.control)
        let insets = PillInsets(height: CapsuleButtonStyle.height, shape: shape, padding: WholeMetrics.sectionGap)
        let leading: PillInsets.End = if case .category = scope { .icon(7) } else { .text }
        Button(action: action) {
            HStack(spacing: WholeMetrics.edgeInset) {
                if case .category(let category) = scope {
                    Circle().fill(WholeColors.category(category, ranking)).frame(width: 7, height: 7)
                }
                Text(title).offset(y: -0.5)
            }
            .font(WholeType.emphasis)
            .foregroundStyle(WholeInk.quiet(selected: hovered))
            .padding(.leading, insets.inset(leading))
            .padding(.trailing, insets.inset(.text))
            .frame(height: CapsuleButtonStyle.height)
            .background { shape.fill(hovered ? WholeFill.selected : WholeFill.surface) }
            .focusRing(shape).contentShape(shape)
        }
        .buttonStyle(.still)
        .fixedSize()
        .pointerOver { hovered = $0 }
        .accessibilityLabel(title)
    }
}

private struct HeadFilters: View {
    let nav: PageNav
    let items: [SearchScope]
    @State private var shown = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: WholeMetrics.edgeInset) {
                ForEach(items.indices, id: \.self) { index in
                    let scope = items[index]
                    ScopeChip(scope: scope) { nav.choose(scope) }
                        .opacity(shown ? 1 : 0)
                        .offset(y: shown || WholeMotion.isReduced ? 0 : -4)
                        .wholeAnimation(WholeMotion.filterIn(index), value: shown)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollIndicators(.hidden)
        .frame(height: CapsuleButtonStyle.height)
        .onAppear { shown = true }
    }
}

/// One fill whether the bar's part is pointed at, clicked or searched in. The marker doubles as the remove action, so
/// typing and hovering never shift the query.
private struct SearchPrefix: View {
    @Environment(\.wholeTheme) private var theme
    @Environment(\.wholeTypeScale) private var scale
    @Environment(\.diskCategoryRanking) private var ranking
    let scope: SearchScope
    let clear: () -> Void
    @State private var hovered = false

    @ViewBuilder private var marker: some View {
        switch scope {
        case .category(let category):
            Circle().fill(WholeColors.category(category, ranking))
                .frame(width: WholeMetrics.boxGap, height: WholeMetrics.boxGap)
        case .part(_, let color):
            Circle().fill(color).frame(width: WholeMetrics.boxGap, height: WholeMetrics.boxGap)
        case .settings(let page):
            Image(systemName: page.symbol)
        case .enabled(let enabled):
            Image(systemName: enabled ? "checkmark.circle" : "minus.circle")
        }
    }

    var body: some View {
        let shape = theme.shape(.row)
        Button(action: clear) {
            HStack(spacing: WholeMetrics.edgeInset) {
                ZStack {
                    marker.opacity(hovered ? 0 : 1)
                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
                        .opacity(hovered ? 1 : 0)
                }
                .font(scale.emphasis).foregroundStyle(.secondary)
                .transaction { $0.animation = nil }
                Text(scope.title).lineLimit(1).offset(y: -1)
            }
            .padding(.leading, WholeMetrics.sectionGap)
            .padding(.trailing, WholeMetrics.inset)
            .frame(height: HeadButton.side + WholeMetrics.edgeInset)
            .background { shape.fill(hovered ? WholeFill.selected : WholeFill.surface) }
            .contentShape(Rectangle())
            .focusRing(shape)
        }
        .buttonStyle(.still)
        .pointerOver { hovered = $0 }
        .accessibilityLabel("Remove \(scope.title) filter")
        .wholeAnimation(WholeMotion.tip, value: hovered)
        .fixedSize()
    }
}

/// The sentence, as something to type in.
private struct HeadSearchField: View {
    let nav: PageNav
    let prompt: String
    @FocusState private var focused: Bool
    @State private var selection: TextSelection?
    /// Where the insertion point last was, in characters: it stays there when a filter comes or goes.
    @State private var caret: Int?

    var body: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            if let scope = nav.scope {
                SearchPrefix(scope: scope) { nav.choose(nil) }
                    .transition(.identity)
            }
            TextField(
                "", text: Binding(get: { nav.query ?? "" }, set: { if nav.query != nil { nav.query = $0 } }),
                selection: $selection
            )
            .textFieldStyle(.plain)
            // AppKit caches a field's initial placeholder. Keep the dynamic value separate from the editor.
            .background(alignment: .leading) {
                if nav.query == "" {
                    Text(nav.scope == nil ? prompt : "Search…")
                        .foregroundStyle(.tertiary).lineLimit(1).allowsHitTesting(false)
                }
            }
            .accessibilityLabel(prompt)
            .focused($focused)
            // Delete the preceding chip only on a fresh press at an insertion point. A selection,
            // a held key and command-delete belong to the editor.
            .onKeyPress(.backspace, phases: [.down]) { press in
                guard nav.scope != nil, !press.modifiers.contains(.command), let query = nav.query else {
                    return .ignored
                }
                if !query.isEmpty {
                    guard case .selection(let range) = selection?.indices,
                        range.isEmpty, range.lowerBound == query.startIndex
                    else { return .ignored }
                }
                caret = 0
                nav.choose(nil)
                return .handled
            }
            .onKeyPress(.return) {
                nav.resultKeys?.open()
                return .handled
            }
            .onKeyPress(.escape) { nav.resultKeys?.close() == true ? .handled : .ignored }
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                // With a modifier they move in the words or select them.
                guard press.modifiers.isDisjoint(with: [.shift, .command, .option, .control]),
                    let keys = nav.resultKeys
                else { return .ignored }
                keys.step(press.key == .downArrow ? 1 : -1)
                return .handled
            }
        }
        // The native field and the label share one type style and line box.
        .font(PageHead.font)
        .onAppear { focused = true }
        .onChange(of: focused) {
            // AppKit selects the entire restored query when the editor first takes focus.
            if focused { restoreCaret() }
        }
        .onChange(of: nav.scope) {
            focused = true
            // Changing the filter must not select the query and replace it on the next keystroke.
            restoreCaret()
        }
        .onChange(of: selection) {
            guard focused, let query = nav.query, case .selection(let range) = selection?.indices, range.isEmpty,
                range.lowerBound <= query.endIndex
            else { return }
            caret = query.distance(from: query.startIndex, to: range.lowerBound)
        }
        .onExitCommand { nav.toggleSearch() }
    }

    private func restoreCaret() {
        guard let query = nav.query else { return }
        let at = caret.flatMap { query.index(query.startIndex, offsetBy: $0, limitedBy: query.endIndex) }
        selection = TextSelection(insertionPoint: at ?? query.endIndex)
    }
}

private struct HeadSearchButton: View {
    let nav: PageNav

    var body: some View {
        let searching = nav.query != nil
        HeadButton(
            symbol: searching ? "xmark" : "magnifyingglass", label: searching ? "Close Search" : "Search",
            shortcut: searching ? [] : ["⌘", "F"],
            action: nav.toggleSearch
        )
        .keyboardShortcut("f", modifiers: .command)
    }
}

/// A round control on the sentence's line: the window bar's piece, a size smaller.
struct HeadButton: View {
    @Environment(\.wholeTheme) private var theme
    let symbol: String
    let label: String
    var shortcut: [String] = []
    let action: () -> Void

    static let side: CGFloat = 34

    var body: some View {
        Button(action: action) {
            // One symbol for another at once, crossing in place: no bounce, nothing that waits.
            ZStack {
                Image(systemName: symbol)
                    .id(symbol)
                    .transition(.opacity.combined(with: .scale(WholeMotion.isReduced ? 1 : 0.7)))
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .frame(width: Self.side)
            .animation(WholeMotion.swap, value: symbol)
        }
        .buttonStyle(WindowBarItemStyle(leads: true, leading: .flush, trailing: .flush))
        .wholeSurface(.bar, in: theme.shape(.control))
        .headerTip(label, keys: shortcut, enabled: !shortcut.isEmpty)
        .accessibilityLabel(label)
    }
}

/// Disk's controls: how the folders show, and Rescan, in one piece of the bar each.
struct LayoutDiskControls: View {
    @Environment(\.wholeTheme) private var theme
    let state: WindowState
    let picking: Bool

    var body: some View {
        let disk = state.disk
        if disk.blocksBrowsing {
            HStack(spacing: WholeMetrics.boxGap) {
                Button("Stop") { disk.stop() }
                    .buttonStyle(CapsuleButtonStyle(kind: .secondary, barItem: true))
                    .keyboardShortcut(QuickCleanStep.ownsEscape(state) ? nil : .cancelAction)
            }
        } else if disk.hasScan {
            // Picking hides the view switch only: Rescan drops the list.
            if !picking, state.nav.diskFilter.text.isEmpty {
                HStack(spacing: 0) {
                    ForEach([DiskView.list, .sunburst], id: \.self) { view in
                        Button {
                            state.diskView = view
                        } label: {
                            Image(systemName: view.symbol)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .frame(width: 38)
                        }
                        .buttonStyle(
                            WindowBarItemStyle(selected: state.diskView == view, leading: .flush, trailing: .flush)
                        )
                        .selectsOnPress { state.diskView = view }
                        .selectionBounds(view)
                        .headerTip(view.action, keys: ["⌘", "L"], enabled: state.diskView != view)
                        .accessibilityLabel(view.action)
                    }
                }
                .slidingSelection(state.diskView) { theme.shape(.control).fill(WholeFill.selected).padding(3) }
                .wholeSurface(.bar, in: theme.shape(.control))
            }
            if disk.isRunning {
                // A background refresh: the folders stay usable, and it can be stopped (⌘. in the File menu).
                HeadButton(symbol: "stop.fill", label: "Stop Update", shortcut: ["⌘", "."]) { disk.stop() }
            } else {
                HeadButton(
                    symbol: "arrow.clockwise",
                    label: "Rescan Disk", shortcut: ["⌘", "D"]
                ) {
                    WindowCommands.scan(state)
                }
                .keyboardShortcut(DiskAnalyzerModel.scanShortcut)
                .disabled(state.clean.isRunning || state.clean.isAsking)
            }
        }
    }
}

// MARK: - Pages

/// A page under a header that stays: what's scrolled fades out under it.
private struct LayoutPage<Head: View, Content: View>: View {
    @ViewBuilder let head: Head
    @ViewBuilder let content: Content
    @Environment(\.windowColumn) private var column

    private static var gap: CGFloat { 20 }

    var body: some View {
        VStack(spacing: 0) {
            head
            ScrollView {
                VStack(alignment: .leading, spacing: 30) { content }
                    .frame(width: column.grid.column, alignment: .leading)
                    .padding(.top, Self.gap)
                    .padding(.bottom, WholeMetrics.barClearance + WholeMetrics.pageBottom)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.gap * 0.7)
                    Color.black
                }
            }
            .fadesUnderWindowBar()
        }
    }
}

/// A group in the header's voice, smaller: its name, and what it's about.
private struct LayoutGroup<Content: View>: View {
    let words: PageHead.Words
    @ViewBuilder let content: Content

    init(_ lead: String, _ rest: String = "", @ViewBuilder content: () -> Content) {
        words = .init(lead: lead, rest: rest)
        self.content = content()
    }

    init(_ words: PageHead.Words, @ViewBuilder content: () -> Content) {
        self.words = words
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHead.Sentence(words: words, font: LayoutType.group, gap: LayoutType.groupGap)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

struct LayoutAgents: View {
    let state: WindowState
    @State private var agents: [AgentSkills] = []

    var body: some View {
        LayoutPage {
            LayoutHead(state: state, place: [.init("Agents")], words: AgentsSection.words(agents)) { EmptyView() }
        } content: {
            LayoutGroup("Ask", "by pasting one of these") {
                AgentPromptCards(state: state)
            }
            if !agents.isEmpty {
                LayoutGroup("On this Mac", "and what they know") {
                    SettingsCard {
                        ForEach(agents) { agent in
                            SettingRow(symbol: WindowSection.agents.symbol, title: agent.agent.name) {
                                Text(AgentsSection.skills(agent)).foregroundStyle(.secondary)
                            } action: {
                                if agent.isComplete {
                                    Label("Ready", systemImage: "checkmark").font(WholeType.strong)
                                        .foregroundStyle(WholeColors.granted)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task {
            agents = await Task.detached {
                userHomeDirectory().map { AgentSkills.installed(home: URL(filePath: $0)) } ?? []
            }.value
        }
    }
}

/// Settings cards open one section. Typing searches all sections.
struct LayoutSettings: View {
    let state: WindowState
    private var nav: PageNav { state.nav }

    var body: some View {
        let query = nav.query ?? ""
        let scope = nav.settings ?? nav.settingsFilter
        let shown = SettingsPage.allCases.filter { $0.matches(query) && (scope == nil || scope == $0) }
        LayoutPage {
            LayoutHead(
                state: state, place: place, words: words, searches: nav.settings == nil ? "Search settings" : nil,
                filters: SettingsPage.allCases.map(SearchScope.settings)
            ) {
                EmptyView()
            }
        } content: {
            if scope == nil, query.isEmpty {
                cards
                Text(SettingsSection.version).font(WholeType.caption).foregroundStyle(.secondary)
            } else if shown.isEmpty {
                NothingFound(query: query)
            } else if shown.count == 1, query.isEmpty {
                section(shown[0]).id(shown[0]).transition(.opacity)
            } else {
                ForEach(shown) { page in LayoutGroup(title(page)) { section(page) } }
            }
        }
    }

    private var cards: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: AppearanceGrid.gap), count: 3),
            spacing: AppearanceGrid.gap
        ) {
            ForEach(SettingsPage.allCases) { page in
                LayoutCard(
                    symbol: page.symbol, title: page.title, detail: detail(page), height: 136
                ) {
                    nav.open(page)
                } pointed: { over in
                    if over {
                        nav.pointedSettings = page
                    } else if nav.pointedSettings == page {
                        nav.pointedSettings = nil
                    }
                } action: {
                    EmptyView()
                }
            }
        }
    }

    private var place: [Place] {
        let top = WindowSection.settings.title
        guard let page = nav.settings else { return [.init(top)] }
        return [.init(top) { nav.open(Optional<SettingsPage>.none) }, .init(page.title)]
    }

    private var words: PageHead.Words {
        if let page = nav.settings { return words(page) }
        if let page = nav.pointedSettings { return title(page) }
        return .init(lead: "Make \(AppIdentity.name)", rest: "yours")
    }

    /// The page opened, whose name is already over the sentence or beside it.
    private func words(_ page: SettingsPage) -> PageHead.Words {
        switch page {
        case .appearance:
            switch WholeAppearance.shared.mode {
            case .system: .init(lead: "Same look", rest: "as your Mac")
            case .light: .init(lead: "Always light", rest: "day and night")
            case .dark: .init(lead: "Always dark", rest: "day and night")
            }
        case .menuBar: .init(lead: "Choose what appears", rest: "in the menu bar")
        case .permissions: .init(lead: "Access", rest: "and privacy")
        }
    }

    /// Its name and how it is, as one sentence.
    private func title(_ page: SettingsPage) -> PageHead.Words {
        switch page {
        case .appearance:
            switch WholeAppearance.shared.mode {
            case .system: .init(lead: page.title, rest: "matches your Mac")
            case .light: .init(lead: page.title, rest: "is always light")
            case .dark: .init(lead: page.title, rest: "is always dark")
            }
        case .menuBar: .init(lead: page.title, rest: "shows activity and tools")
        case .permissions: .init(lead: page.title, rest: "control access, login and privacy")
        }
    }

    private func detail(_ page: SettingsPage) -> String {
        switch page {
        case .appearance:
            switch WholeAppearance.shared.mode {
            case .system: "Matches your Mac"
            case .light: "Always light"
            case .dark: "Always dark"
            }
        case .menuBar: "Activity and tools"
        case .permissions: "Access, login and privacy"
        }
    }

    @ViewBuilder private func section(_ page: SettingsPage) -> some View {
        switch page {
        case .appearance:
            VStack(spacing: AppearanceGrid.gap) {
                AppearanceCard("Color Scheme") { AppearanceModePicker() }
                HStack(alignment: .top, spacing: AppearanceGrid.gap) {
                    AppearanceCard("Corners") { CornerAppearancePicker() }
                    AppearanceCard("Surface") { SurfaceAppearancePicker() }
                }
                .fixedSize(horizontal: false, vertical: true)
                SettingsCard { ReduceMotionRow() }
            }
        case .menuBar: MenuBarSettingsCard(preferences: .shared, capture: state.capture)
        case .permissions: AccessSettingsCard(state: state)
        }
    }
}

private struct NothingFound: View {
    let query: String
    var body: some View {
        PageHead.Sentence(
            words: .init(lead: "Nothing", rest: "called “\(query)”"),
            font: LayoutType.group, gap: LayoutType.groupGap)
    }
}

/// Settings and guides for the tools. Running tasks can also be stopped here.
struct LayoutTools: View {
    let state: WindowState
    private var nav: PageNav { state.nav }

    var body: some View {
        LayoutPage {
            LayoutHead(
                state: state, place: place, words: words, searches: nav.tool == nil ? "Search tools" : nil,
                filters: [.enabled(true), .enabled(false)]
            ) {
                if let tool = nav.tool { action(tool) }
            }
        } content: {
            if let tool = nav.tool { page(tool) } else { grid }
        }
    }

    private var place: [Place] {
        let top = WindowSection.tools.title
        guard let tool = nav.tool else { return [.init(top)] }
        return [.init(top) { nav.open(Optional<ToolPage>.none) }, .init(tool.title)]
    }

    private var words: PageHead.Words {
        if let tool = nav.tool { return Self.words(tool, state) }
        if let tool = nav.pointedTool { return .init(lead: tool.title, rest: tool.does) }
        return .init(lead: "\(ToolPage.allCases.count) tools", rest: "for your Mac")
    }

    private func isOn(_ tool: ToolPage) -> Bool {
        switch tool {
        case .capture: state.capture.settings.enabled
        case .speed: MenuBarSettingsModel.shared.popover.network
        case .awake: MenuBarSettingsModel.shared.popover.awake
        }
    }

    static func words(_ tool: ToolPage, _ state: WindowState) -> PageHead.Words {
        switch tool {
        case .capture:
            guard state.capture.settings.enabled else { return .init(lead: "Quick Capture", rest: "is off") }
            if case .failed = state.capture.registration { return .init(lead: "Choose", rest: "another shortcut") }
            return .init(lead: "Press", rest: "to copy text", keys: state.capture.shortcutKeys)
        case .speed:
            let test = state.network.speedTest
            if test.isRunning || test.stopping {
                return .init(lead: test.words(now: .now), rest: "it takes a few seconds")
            }
            if !MenuBarSettingsModel.shared.popover.network {
                return .init(lead: "Speed Test", rest: "is hidden from the menu bar")
            }
            if test.failure != nil {
                return .init(lead: test.words(now: .now), rest: test.last == nil ? "" : "showing the last test")
            }
            guard let last = test.last, let down = last.downloadBitsPerSecond else {
                return .init(lead: "Not tested", rest: "yet")
            }
            return .init(
                lead: NetworkFormat.rate(Double(down)),
                rest: "down" + (last.uploadBitsPerSecond.map { ", \(NetworkFormat.rate(Double($0))) up" } ?? ""),
                number: Double(down))
        case .awake:
            if state.awake.snapshot.failed { return .init(lead: "Couldn’t start", rest: "Keep Awake") }
            if let session = state.awake.snapshot.session {
                let span = session.span
                return .init(lead: "Awake", rest: span.prefix(1).lowercased() + span.dropFirst())
            }
            if !MenuBarSettingsModel.shared.popover.awake {
                return .init(lead: "Keep Awake", rest: "is hidden from the menu bar")
            }
            return .init(lead: "Your Mac", rest: "sleeps as usual")
        }
    }

    // MARK: All

    private var grid: some View {
        let query = nav.query ?? ""
        let terms = SearchTerms(query)
        let shown = ToolPage.allCases.filter {
            terms.matches("\($0.title) \($0.does) \($0.keywords)")
                && (nav.toolsOn == nil || nav.toolsOn == isOn($0))
        }
        return Group {
            if shown.isEmpty {
                if let query = nav.query, !query.isEmpty {
                    NothingFound(query: query)
                } else {
                    PageHead.Sentence(
                        words: .init(lead: "Nothing", rest: nav.toolsOn == true ? "is on" : "is off"),
                        font: LayoutType.group, gap: LayoutType.groupGap)
                }
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: AppearanceGrid.gap), count: 3),
                    spacing: AppearanceGrid.gap
                ) {
                    ForEach(shown) { tool in
                        LayoutCard(
                            symbol: tool.symbol, title: tool.title, detail: detail(tool), keys: keys(tool), height: 188
                        ) {
                            nav.open(tool)
                        } pointed: { over in
                            if over { nav.pointedTool = tool } else if nav.pointedTool == tool { nav.pointedTool = nil }
                        } action: {
                            action(tool)
                        }
                    }
                }
            }
        }
    }

    private func keys(_ tool: ToolPage) -> [String] {
        tool == .capture && state.capture.settings.enabled ? state.capture.shortcutKeys : []
    }

    private func detail(_ tool: ToolPage) -> String {
        if !isOn(tool) { return tool == .capture ? "Off" : "Hidden from menu bar" }
        return switch tool {
        case .capture: "On"
        case .speed:
            state.network.speedTest.last?.downloadBitsPerSecond.map { "\(NetworkFormat.rate(Double($0))) down" }
                ?? "Not tested"
        case .awake: state.awake.snapshot.session?.span ?? "Sleeps as usual"
        }
    }

    @ViewBuilder private func action(_ tool: ToolPage) -> some View {
        let kind = CapsuleButtonStyle.Kind.secondary
        Group {
            switch tool {
            case .capture:
                if state.capture.settings.enabled { Button("Try") { state.capture.start() } }
            case .speed:
                if state.network.speedTest.isRunning || state.network.speedTest.stopping {
                    Button("Stop") { state.network.stop() }.disabled(state.network.speedTest.stopping)
                }
            case .awake:
                if state.awake.isOn {
                    Button("Stop") { state.awake.stop() }
                }
            }
        }
        .buttonStyle(CapsuleButtonStyle(kind: kind, barItem: nav.tool != nil))
        .fixedSize()
    }

    // MARK: One

    @ViewBuilder private func page(_ tool: ToolPage) -> some View {
        switch tool {
        case .capture:
            VStack(spacing: AppearanceGrid.gap) {
                QuickCaptureSteps(capture: state.capture)
                QuickCaptureSettingsGroup(capture: state.capture)
            }
        case .speed, .awake:
            VStack(spacing: AppearanceGrid.gap) {
                ToolGuide(network: tool == .speed, extensionChoice: state.awake.presets[.extend][0])
                SettingsCard {
                    PopoverTabRow(preferences: .shared, network: tool == .speed)
                    AgentPromptRow(state: state, prompt: tool == .speed ? .network : .awake)
                }
                if tool == .awake { AwakePresetEditor(awake: state.awake) }
            }
        }
    }
}

enum LayoutType {
    /// A group's title: the header's voice, smaller.
    static let group = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let groupGap: CGFloat = 5
}

/// Something to open: what it is, how it's doing and its one action. The sentence above describes it while it's
/// pointed at.
private struct LayoutCard<Action: View>: View {
    @Environment(\.wholeTheme) private var theme
    let symbol: String
    let title: String
    let detail: String
    var keys: [String] = []
    let height: CGFloat
    let open: () -> Void
    let pointed: (Bool) -> Void
    @ViewBuilder let action: Action
    @State private var hovered = false

    var body: some View {
        let shape = theme.shape(.card)
        VStack(alignment: .leading, spacing: 0) {
            Group {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(WholeFill.selected))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .padding(.top, 16)
                Text(detail).font(WholeType.body).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    .padding(.top, 1)
            }
            .allowsHitTesting(false)
            Spacer(minLength: 0)
            if Action.self != EmptyView.self {
                HStack {
                    if !keys.isEmpty { CardShortcut(keys: keys).allowsHitTesting(false) }
                    Spacer(minLength: 0)
                    action
                }
                .frame(height: 31)
                .padding(.top, 18)
            }
        }
        .padding(16)
        .frame(height: height)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The whole card opens it, under its own action.
        .background {
            Button(action: open) {
                shape.fill(WholeFill.surface)
                    .background(HighlightFill(shape, fill: hovered ? WholeFill.hover : .clear))
                    .contentShape(shape)
            }
            .buttonStyle(.still)
            .accessibilityLabel("\(title), \(detail)")
        }
        .pointerOver {
            hovered = $0
            pointed($0)
        }
        .clickPointer()
        .accessibilityElement(children: .contain)
    }
}

// MARK: - The folder's actions

/// What the folder in the detail can be handed to: Finder, the whole width, and beside it the agent's head, which says
/// its name under the pointer. Only this button copies a question containing the selected path.
/// It isn't at the disk's root, where the bar's head asks the same.
struct FolderActions: View {
    let state: WindowState
    let path: String
    let asks: Bool
    @Environment(\.wholeTypeScale) private var typeScale

    static let finder = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")

    var body: some View {
        HStack(spacing: WholeMetrics.boxGap) {
            Button {
                state.disk.revealInFinder(path)
            } label: {
                HStack(spacing: 6) {
                    FinderIcon(side: 18)
                    Text("Reveal in Finder")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.capsule(.secondary))
            if asks {
                AskAgentButton(
                    prompt: .disk, folder: path, gaze: state.gaze, visible: state.visible, compact: true,
                    side: typeScale.scaled(CapsuleButtonStyle.height), bubbleTrailing: true
                ) {
                    state.disk.toast = .promptNotCopied
                }
            }
        }
    }
}

/// Finder's own icon, for what opens there.
private struct FinderIcon: View {
    let side: CGFloat
    var body: some View {
        Image(nsImage: FolderActions.finder).resizable().interpolation(.high)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}
