import AppKit
import SwiftUI
import WholeKit
import os

/// What the Disk section scans: the whole startup disk, the one scan Whole offers (docs/design/README.md, "Disk
/// analyzer"). Only a scan of the volume's root accounts for all its used space: by category, and as the space it
/// didn't find (hidden: snapshots, other volumes in the container, what couldn't be read). A scan of the home folder
/// was offered too, and left most of the bar as "Not scanned".
enum DiskScanRoot {
    static let path = "/"

    /// The volume's name as Finder shows it, `Macintosh HD`: read once, not in a view's `body` (it asks the file
    /// system).
    static let name = FileManager.default.displayName(atPath: path)

    /// The action that starts it: `Scan Macintosh HD`.
    static var action: String { "Scan \(name)" }
}

/// The disk analyzer's scan and what it found: one for the whole app, owned by the app delegate and shared by the
/// window's Disk section and the popover's disk drawer, so a scan started in either shows in both.
///
/// It lives as long as the app. A scan the user started runs to its end (or to Stop) whatever opens or closes, and its
/// result stays in memory after the window closes (the tree of folders, hundreds of thousands for a startup disk), so
/// the drawer and the next window show it without scanning again. At launch only the saved scan's overview is read
/// (`DiskScanOverview`: the bar's categories, the drawer's rows, the footer's facts); its tree, tens of megabytes in
/// memory, is loaded when the window's Disk section or a drawer row needs it (`loadTree()`, tens of milliseconds), so
/// an app that never shows the scan's folders never holds them (#66). Closing the window clears the selection and toast.
///
/// Capacity checks use the app's single clock. The scan is the app's own (`DiskScanner` without `protectedRoots`: only the app's UI may show paths
/// inside protected folders). Its events are consumed by one task on the main actor and fed to `DiskAnalyzerSession`,
/// which throttles them; the scanner sends progress at that pace (`progressInterval`, a few times a second). What the
/// views read is copied out of the session only when it changed, so a redraw follows a change of what's shown.
@Observable final class DiskAnalyzerModel {
    /// Scan and Rescan, in the window and the popover's drawer.
    static let scanShortcut = KeyboardShortcut("d", modifiers: .command)
    /// Rows in the popover's drawer: the largest folders at the top of the disk (`DiskBrowser.largestFolders`).
    static let drawerRows = 5

    @ObservationIgnored weak var quickClean: CleanSummaryModel?
    @ObservationIgnored var onActivityChange: () -> Void = {}

    private(set) var phase: DiskAnalyzerSession.Phase = .idle
    /// The counts so far, kept after the scan ends.
    private(set) var progress: DiskScanProgress?
    /// Browsing the last finished scan. Kept through a rescan, a stop or a failure, until a new scan finishes. Nil
    /// while a saved scan's tree isn't loaded yet (`loadTree()`): `hasScan` says whether there's a scan.
    private var original: DiskBrowser? {
        didSet {
            if oldValue?.result.scannedAt != original?.result.scannedAt { clearSearch() }
        }
    }
    private var projection: DiskBrowser?
    /// The category's browser a background refresh replaced, for its open folder.
    @ObservationIgnored private var replacedProjection: DiskBrowser?
    private(set) var browser: DiskBrowser? {
        get { projection ?? original }
        set {
            if projection != nil { projection = newValue } else { original = newValue }
        }
    }
    var requestedCategory: DiskCategory?
    var hasFileNames: Bool { original?.result.hasFileNames == true }
    // A cleanup or category projection can renumber folders without changing the scan date.
    struct TreeID: Hashable {
        let generation: Int
        let filter: DiskFilter?
    }
    var treeID: TreeID { .init(generation: resultGeneration, filter: displayedFilter) }

    private(set) var displayedFilter: DiskFilter?
    private(set) var searchResults: DiskSearchResults?
    /// What was searched in the scan a new one replaced, until it's searched again.
    private(set) var replacedSearch: DiskFilter?
    private(set) var searching = false
    private(set) var searchFailed = false

    func clearSearch() {
        projection = nil
        searchResults = nil
        displayedFilter = nil
        replacedSearch = nil
        searching = false
        searchFailed = false
    }

    func search(_ filter: DiskFilter) async {
        guard filter.active, let original else {
            replacedProjection = nil
            return clearSearch()
        }
        guard filter != displayedFilter else { searching = false; searchFailed = false; return }
        let generation = resultGeneration
        searching = true
        searchFailed = false
        do {
            // Once the typing pauses. After a new scan the words are the same, and their results are missing.
            if !filter.text.isEmpty, filter != replacedSearch { try await Task.sleep(for: .milliseconds(130)) }
            // Keep the category browser at its current folder while typing and when clearing the text.
            var tree = projection
            if filter.category != displayedFilter?.category {
                if let category = filter.category {
                    tree = try await original.filtered(by: category)
                    if let replaced = replacedProjection { tree?.restoreLocation(from: replaced) }
                } else {
                    tree = nil
                }
            }
            let matches = filter.text.isEmpty ? nil : try await original.results(for: filter)
            guard !Task.isCancelled, resultGeneration == generation else { return }
            projection = tree
            replacedProjection = nil
            searchResults = matches
            displayedFilter = filter
            replacedSearch = nil
        } catch {
            guard !Task.isCancelled, resultGeneration == generation else { return }
            clearSearch()
            searchFailed = true
        }
        searching = false
    }
    /// What the footer says about the last finished scan, its hidden space the window bar's Hidden part (the last
    /// scan's categories against the volume's latest reading), so the two always name the same amount.
    var summary: DiskScanSummary? {
        scanSummary?.matching(breakdown(displayVolume))
    }
    private var scanSummary: DiskScanSummary?
    /// Whether a scan has finished (in this run or a saved one), with or without its tree loaded: what the drawer's
    /// rows, the bar's categories and the footer need. The window's list needs `browser` too.
    var hasScan: Bool { scanSummary != nil }
    /// The largest folders at the top of the last finished scan (`drawerRows` of them), for the popover's drawer: the
    /// root's subfolders with the path to the home folder opened (`DiskBrowser.largestFolders`: `Library`, `private`,
    /// `System`, …, not `Users`). Built once when the scan finishes, whatever folder the window shows.
    private(set) var largest: [DiskBrowser.Row] = []
    /// The volume the last scan started on (free, purgeable, used), read once as it starts: the bar above the list.
    private(set) var volume: DiskUsage?
    /// Live capacity is independent of the saved scan. Never advance the snapshot date or
    /// overwrite the scan's baseline just because the user opened the window.
    private var latest: DiskUsage?
    var displayVolume: DiskUsage? { volumeIsFixture ? volume : latest ?? volume }
    var blocksBrowsing: Bool { isRunning && (!automaticScan || !hasScan) }
    @ObservationIgnored private var refreshPolicy = DiskRefreshPolicy()
    @ObservationIgnored private var nextSample = ContinuousClock.now
    @ObservationIgnored private var sampling = false
    @ObservationIgnored private var queued = false

    func receiveVolume(_ usage: DiskUsage) {
        guard !volumeIsFixture else { return }
        if latest != usage { latest = usage }
    }

    private var canRefresh: Bool {
        !isRunning && !reconciling && !hold.isHeld && quickClean?.reviewOpen != true
            && quickClean?.isRunning != true && quickClean?.isAsking != true
    }

    func requestRescan() -> DiskRescanService.State {
        guard !session.resultIsFixture, !session.scanIsFixture, store != nil else { return .unavailable }
        guard canRefresh else {
            queued = true
            return .queued
        }
        start(automatic: true)
        return .started
    }

    func tick(allowAutomatic: Bool) {
        guard store != nil, !volumeIsFixture, !session.resultIsFixture, !session.scanIsFixture else { return }
        if queued && canRefresh { start(automatic: true) }
        guard hasScan || visible, !sampling, ContinuousClock.now >= nextSample else { return }
        nextSample = ContinuousClock.now.advanced(by: .seconds(visible ? 10 : 30))
        sampling = true
        // statfs only. The popover supplies the more expensive purge estimate when open.
        storeQueue.async { [weak self] in
            let capacity = DiskSensor.capacity()
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampling = false
                guard !self.volumeIsFixture, let capacity, var usage = DiskUsage(capacity) else { return }
                usage.purgeableBytes = self.displayVolume?.purgeableBytes.map {
                    min($0, usage.totalBytes - usage.availableBytes)
                }
                self.receiveVolume(usage)
                guard self.hasScan, self.scannedWholeDisk, !self.isRunning,
                    self.refreshPolicy.due(available: usage.availableBytes, watched: self.visible), allowAutomatic,
                    self.canRefresh
                else { return }
                self.startUnasked()
            }
        }
    }

    /// Whether Whole has Full Disk Access (`ProtectedRootsAccessProbe`, which never prompts).
    @ObservationIgnored var hasFullAccess: () async -> Bool = { false }

    /// A scan nobody asked for: only with Full Disk Access. Without it macOS would ask about Downloads, Documents and
    /// the rest, one prompt after another, over whatever the user is doing.
    private func startUnasked() {
        Task { [weak self] in
            guard let self, await self.hasFullAccess(), self.canRefresh else { return }
            self.start(automatic: true)
        }
    }

    /// True only while `volume` came from a Debug fixture (`showForDebugging` / `scanForDebugging`), never a live read.
    private(set) var volumeIsFixture = false
    /// Real volume reading only; nil while `volume` holds a Debug fixture so fixture capacity is never published or saved.
    private var realVolume: DiskUsage? { volumeIsFixture ? nil : volume }
    /// The last finished scan's space by category (its root's mix), for the disk bar.
    private(set) var categories: DiskCategoryTotals?
    /// Which color each category takes, by its size in the last finished scan (`WholeColors.category`).
    var categoryRanking: DiskCategoryRanking { categories.map(DiskCategoryRanking.init) ?? .standard }
    /// Whether the last finished scan was of the whole disk (its volume's root), so the used space it didn't find is
    /// hidden, not unscanned.
    private(set) var scannedWholeDisk = false
    /// The scanned folder's name as Finder shows it, for the first breadcrumb: `paolo`, `Macintosh HD`.
    private(set) var rootName = ""
    /// A moment's confirmation (`Path copied`).
    var toast: Toast?

    @ObservationIgnored let status = DiskStatusState()

    @ObservationIgnored private var session = DiskAnalyzerSession()
    @ObservationIgnored private let store: DiskScanStore?
    /// Serial utility queue for persisting and loading the saved scan off the main actor and cooperative pool.
    @ObservationIgnored private let storeQueue = DispatchQueue(label: "dev.whole.disk-scan-store", qos: .utility)
    @ObservationIgnored private var saveGeneration = 0
    @ObservationIgnored private var scan: DiskScan?
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var volumeRead: Task<Void, Never>?
    /// A saved scan's tree is being read (`loadTree()`).
    @ObservationIgnored private var treeLoading = false
    /// Counts the results shown, so a tree read for an older one is dropped.
    private(set) var resultGeneration = 0
    /// A drawer row clicked before the tree was loaded: revealed when it is.
    @ObservationIgnored private var pendingReveal: Int?

    private static let log = Logger(subsystem: "dev.whole", category: "disk-store")

    init(store: DiskScanStore? = nil) {
        self.store = store
    }

    var storeForStatus: DiskScanStore? { store }

    var isRunning: Bool { phase == .scanning || phase == .summarizing }

    /// A scan that checks Quick Clean's caches again (`rescanned()`), so their last figures wait for it: any but an
    /// automatic one, which leaves them as they are. The disk bar shows every scan's progress.
    var rechecksCaches: Bool { isRunning && !automaticScan }

    /// Used space on the scan's volume as the disk bar counts it (neither free nor purgeable), so the progress and the
    /// finished bar say the same.
    private var usedOnVolume: UInt64? { volume.map(MonitorGauge.usedBytes) }

    /// A running scan as the disk section shows it (in the popover and the window), nil when none runs: what it has
    /// found so far (`38.4 GB analyzed`), that against the space used on its volume (so the bar fills as the scan of
    /// the startup disk goes), and the rest of the counts under the bar
    /// (`of 200.1 GB used · 1,398,667 items`, or only the items without the volume's figures).
    var scanProgress: DiskSection.Scan? {
        guard isRunning else { return nil }
        let found = progress?.allocatedBytes
        let used = usedOnVolume
        let share = used.flatMap { used in found.map { used > 0 ? Double($0) / Double(used) : 0 } }
        let items = progress.map { DiskFormat.count($0.entries, "item", "items") }
        // In `DiskFormat.bytes`, as every disk size.
        let detail = items.map { items in used.map { "of \(DiskFormat.bytes($0)) used · \(items)" } ?? items }
        return DiskSection.Scan(
            found: found, share: share, detail: detail, used: used.map { "of \(DiskFormat.bytes($0)) used" })
    }

    /// The used space of `usage` (the bar's) by the last scan's categories, nil without a finished scan or a reading.
    /// The window passes the volume as the scan started, the popover its live reading.
    func breakdown(_ usage: DiskUsage?) -> DiskUsedBreakdown? {
        guard let categories, let usage else { return nil }
        return DiskUsedBreakdown(categories, usedBytes: MonitorGauge.usedBytes(usage), wholeDisk: scannedWholeDisk)
    }

    /// A path with the home folder as `~`.
    static func display(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: The scan

    /// Starts a scan of the startup disk (`DiskScanRoot`), unless one is running: Scan and Rescan, in the window and
    /// the popover. The last result stays on screen until the new one finishes.
    private(set) var automaticScan = false
    private var visible = false
    /// The window has shown Disk since it opened, so its open folder is to be kept.
    @ObservationIgnored private var windowOpen = false
    private var attempted = false
    func visibilityChanged(_ showing: Bool) {
        visible = showing
        if !showing { attempted = false; return }
        windowOpen = true
        nextSample = .now
        tick(allowAutomatic: false)
        guard !attempted, canRefresh, !session.resultIsFixture, let date = scanSummary?.scannedAt,
            Date().timeIntervalSince(date) >= 86400, quickClean?.reviewOpen != true
        else { return }
        startUnasked()
    }

    func start(automatic: Bool = false) {
        guard !session.isRunning, quickClean?.isRunning != true, quickClean?.isAsking != true else { return }
        // Removals the shown snapshot doesn't reflect yet stay queued for it: a stopped or failed scan leaves it.
        queued = false
        overlappingDeletes = []
        automaticScan = automatic
        attempted = true
        if !automatic {
            quickClean?.rescanned()
            UsageModel.shared.recorder.used(.diskScan)
        }
        // Never carry a Debug fixture's volume capacity into a live scan or its persisted snapshot.
        if volumeIsFixture {
            volume = nil
            volumeIsFixture = false
        }
        let scanID = session.start()
        // A row the drawer asked for belongs to the last scan: the new one supersedes it.
        pendingReveal = nil
        publish()
        let path = DiskScanRoot.path
        var options = DiskScanner.Options(progressInterval: DiskAnalyzerSession.progressInterval)
        // Search finds files too. The compressed index stays in memory only, so not for a refresh no window shows.
        options.indexFileNames = !automatic || windowOpen
        if automatic { options.background = true; options.workers = 2 }
        let scan = DiskScanner(options: options).start(root: path)
        self.scan = scan
        volumeRead?.cancel()
        // The last reading stays until a new one comes (always the startup disk): the kept result's bar and footer
        // don't blink while it's read, and keep their figures if it can't be.
        volumeRead = Task { [weak self] in
            guard let usage = await Self.readVolume(path), !Task.isCancelled else { return }
            guard let self, self.session.acceptsVolume(for: scanID) else { return }
            self.volume = usage
            self.volumeIsFixture = false
            self.receiveVolume(usage)
            self.onActivityChange()
            // Only update the persisted snapshot if this live scan itself finished before the volume read returned
            // (one still being reconciled with a cleanup is saved when it is).
            if self.session.canPersistVolume(for: scanID) { self.persistCurrent() }
        }
        events = Task { [weak self] in
            for await event in scan.events { self?.apply(event) }
        }
    }

    /// Removals Quick Clean confirmed that the shown snapshot doesn't reflect yet, applied one batch at a time.
    @ObservationIgnored private var pendingDeletes: [CleanTarget.File] = []
    /// Removals confirmed while the running live scan walked: it may have seen each before or after, so they're
    /// reconciled with its result (`afterCleaning` checks each path again) before that result is saved.
    @ObservationIgnored private var overlappingDeletes: [CleanTarget.File] = []
    /// Whether the shown result, from a scan that overlapped a cleanup, may be saved yet: not until it's reconciled
    /// with the deletions it may have missed, those of a run still on as it finished included.
    @ObservationIgnored private let hold = DiskSaveHold()
    @ObservationIgnored private var updatingTree = false
    /// Deletions are being applied to the shown snapshot, or wait for its tree to be read.
    private var reconciling: Bool { updatingTree || (treeLoading && !pendingDeletes.isEmpty) }

    /// A cleanup run reported, once for each, with what it deleted (empty when nothing): a scan held for it is saved
    /// once those deletions are reconciled with it, or now when there are none.
    func cleanRunEnded(_ removed: [CleanTarget.File]) {
        updateAfterClean(removed)
        if hold.runEnded() { persistCurrent() }
    }

    /// For a normal quit, once the cleanup engine has let go: waits for a run still on to report, then for its
    /// deletions to be reconciled with the shown scan and that save queued (`flushPendingSaves()` waits for it).
    func settle(timeout: Duration) async {
        await hold.settled(runActive: quickClean?.awaitsDeletions == true, timeout: timeout)
    }

    /// Applies confirmed removals to the snapshot they were made against, the one shown, also while a scan runs (it
    /// stays shown if that scan stops or fails), and keeps those made during a live scan for its result.
    func updateAfterClean(_ files: [CleanTarget.File]) {
        defer { hold.reconciling(reconciling) }
        if session.isLiveRunning { overlappingDeletes += files }
        guard hasScan, !session.resultIsFixture else { return }
        pendingDeletes += files
        guard !updatingTree, !pendingDeletes.isEmpty else { return }
        guard let original = self.original?.result else { loadTree(); return }
        let changes = pendingDeletes
        pendingDeletes = []
        updatingTree = true
        let generation = resultGeneration
        Task { [weak self] in
            let updated = await original.afterCleaning(changes)
            // The volume as the cleanup left it, so the bar and the saved overview match the tree (a hard-linked
            // file with a surviving link elsewhere shows as hidden). A running scan keeps its own reading.
            let usage = await Self.readVolume(DiskScanRoot.path)
            guard let self else { return }
            updatingTree = false
            // Last, once its save is queued and any later batch started.
            defer { hold.reconciling(reconciling) }
            // Later batches, or the reconciliation of a scan that finished meanwhile, are never left waiting.
            defer { if !pendingDeletes.isEmpty { updateAfterClean([]) } }
            guard generation == resultGeneration, let old = self.original, session.replaceAfterClean(updated)
            else { return }
            if let usage, !session.isRunning {
                volume = usage
                volumeIsFixture = false
                receiveVolume(usage)
            }
            _ = hold.reconciled()
            var next = DiskBrowser(result: updated, home: Self.home)
            next.restoreLocation(from: old)
            show(next, persist: true)
        }
    }

    /// The bar above the list before there's a scan to take its figures from.
    func loadVolume(refresh: Bool = false) {
        guard refresh || volume == nil, !session.isRunning else { return }
        volumeRead?.cancel()
        volumeRead = Task { [weak self] in
            guard let usage = await Self.readVolume(DiskScanRoot.path), !Task.isCancelled, let self else { return }
            if refresh || self.volume == nil {
                self.volume = usage
                self.volumeIsFixture = false
                self.receiveVolume(usage)
            }
        }
    }

    /// Reads the last persisted scan's overview on a background utility queue at launch, not its tree (`loadTree()`
    /// reads that when it's needed). Ignored if a live scan started first or if no valid saved scan exists. A file in
    /// the first format, which has no overview, is loaded whole once and saved again with one.
    func loadSaved() {
        guard let store else { return }
        let log = Self.log
        let home = Self.home
        storeQueue.async { [weak self] in
            let saved: DiskScanSaved?
            var legacy: (browser: DiskBrowser, volume: DiskUsage?)?
            do {
                saved = try store.loadOverview()
                if saved == .treeOnly, let snapshot = try store.load() {
                    legacy = (DiskBrowser(result: snapshot.result, home: home), snapshot.volume)
                }
            } catch {
                log.error("Couldn't load saved disk scan: \(String(describing: error), privacy: .public)")
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    defer { if self.visible { self.visibilityChanged(true) } }
                    if case .overview(let overview) = saved {
                        guard self.session.restore() else { return }
                        self.publish()
                        self.show(overview)
                        self.refreshPolicy.reset(available: overview.volume?.availableBytes, afterScan: false)
                    } else if let legacy {
                        guard self.session.restore(legacy.browser.result) else { return }
                        // The volume first: it's saved with the overview, and the bar needs it.
                        if self.volume == nil {
                            self.volume = legacy.volume
                            self.volumeIsFixture = false
                        }
                        self.publish()
                        // Saved again, with its overview, so the next launch reads only that.
                        self.show(legacy.browser, persist: true)
                        self.refreshPolicy.reset(available: legacy.volume?.availableBytes, afterScan: false)
                    }
                }
            }
        }
    }

    /// Loads the saved scan's tree for browsing, once, off the main actor: when the window's Disk section shows, or a
    /// drawer row is clicked (`reveal`). Does nothing when the tree is there, being read, or there's no saved scan.
    /// A tree that comes after a newer result is dropped; one that can't be read leaves no scan (the file is gone or
    /// broken), and one from another scan than the overview's (the file changed under the app) replaces it.
    func loadTree() {
        guard browser == nil, !treeLoading, hasScan, let store else { return }
        treeLoading = true
        let generation = resultGeneration
        let scannedAt = scanSummary?.scannedAt
        let home = Self.home
        let log = Self.log
        storeQueue.async { [weak self] in
            var loaded: (browser: DiskBrowser, volume: DiskUsage?)?
            do {
                loaded = try store.load().map { (DiskBrowser(result: $0.result, home: home), $0.volume) }
            } catch {
                log.error("Couldn't load saved disk tree: \(String(describing: error), privacy: .public)")
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.treeLoading = false
                    defer { self.hold.reconciling(self.reconciling) }
                    guard generation == self.resultGeneration, self.browser == nil else { return }
                    defer { if !self.pendingDeletes.isEmpty, self.browser != nil { self.updateAfterClean([]) } }
                    guard let loaded else { return self.forgetScan() }
                    if loaded.browser.result.scannedAt != scannedAt {
                        // Another scan than the overview's: its own volume reading goes with it (a running scan's
                        // own reading stays).
                        if !self.session.isRunning {
                            self.volume = loaded.volume
                            self.volumeIsFixture = false
                        }
                        self.show(loaded.browser, persist: false)
                    } else {
                        self.browser = loaded.browser
                    }
                    if let index = self.pendingReveal {
                        self.pendingReveal = nil
                        self.reveal(index)
                    }
                }
            }
        }
    }

    /// The saved scan couldn't be read after all: nothing to show, as before a first scan.
    private func forgetScan() {
        status.setOverview(nil)
        resultGeneration += 1
        pendingReveal = nil
        clearSearch()
        original = nil
        scanSummary = nil
        categories = nil
        largest = []
        scannedWholeDisk = false
        rootName = ""
        // A running scan has read its own.
        if !session.isRunning {
            volume = nil
            volumeIsFixture = false
        }
    }

    /// The user's home folder, for the categories and the drawer's rows.
    private static var home: String { userHomeDirectory() ?? NSHomeDirectory() }

    /// Waits for any in-flight save to finish before normal app exit (`applicationWillTerminate`).
    func flushPendingSaves() {
        storeQueue.sync {}
    }

    /// Stop: the scan ends with `cancelled`, and the last result, if any, stays.
    func stop() {
        queued = false
        if let scan {
            scan.cancel()
        } else if session.isRunning {
            apply(.cancelled)  // A debug scan has no scanner.
        }
    }

    /// Drop the selection and toast, keeping the scan and current folder.
    func windowClosed() {
        windowOpen = false
        pendingReveal = nil
        clearSearch()
        browser?.select(nil)
        toast = nil
    }

    private func apply(_ event: DiskScanEvent) {
        let wasRunning = session.isRunning
        session.apply(event)
        publish()
        if case .finished = event, session.phase == .finished, let result = session.result {
            // Removals from before the scan started are in its result; those made while it walked may not be, nor those
            // of a run still on, which reports only as it returns (`cleanRunEnded`).
            pendingDeletes = overlappingDeletes
            let live = !session.resultIsFixture
            hold.scanFinished(
                overlapping: live && !pendingDeletes.isEmpty, runActive: live && quickClean?.awaitsDeletions == true)
            show(result, persist: live)
        }
        if wasRunning, !session.isRunning {
            overlappingDeletes = []
            // A stop acknowledges the current delta. Do not immediately restart the same walk.
            let baseline = session.phase == .finished ? volume : displayVolume
            refreshPolicy.reset(available: baseline?.availableBytes, afterScan: true)
            nextSample = .now
        }
        if !session.isRunning, !pendingDeletes.isEmpty {
            updateAfterClean([])
            loadVolume(refresh: true)
        }
    }

    /// Copies what the views show out of the session, each value only when it changed.
    private func publish() {
        status.setScanning(session.isLiveRunning)
        if phase != session.phase { phase = session.phase }
        if progress != session.progress { progress = session.progress }
        if !session.isRunning { scan = nil }
        onActivityChange()
    }

    /// A scan finished and replaces the last one.
    private func show(_ result: DiskScanResult, persist: Bool) {
        var next = DiskBrowser(result: result, home: Self.home)
        if automaticScan, let old = original, old.result.root == result.root {
            next.restoreLocation(from: old)
        }
        let replaced = automaticScan ? projection : nil
        show(next, persist: persist)
        replacedProjection = replaced
    }

    /// A scan's browser replaces the last one: a scan that finished, or a saved one loaded whole.
    private func show(_ browser: DiskBrowser, persist: Bool) {
        let searched = displayedFilter
        clearSearch()
        self.original = browser
        // After the new scan, which clears the search too.
        replacedSearch = searched
        show(DiskScanOverview(browser, volume: nil, largest: Self.drawerRows), publishStatus: !session.resultIsFixture)
        if persist, !session.resultIsFixture { persistCurrent() }
    }

    /// A scan's overview replaces the last one: alone at launch (the tree loads when it's needed), or a browser's.
    private func show(_ overview: DiskScanOverview, publishStatus: Bool = true) {
        resultGeneration += 1
        pendingReveal = nil
        if browser?.result.scannedAt != overview.summary.scannedAt { browser = nil }
        rootName = FileManager.default.displayName(atPath: overview.root)
        categories = overview.categories
        scannedWholeDisk = overview.scannedWholeDisk
        largest = overview.largest
        // The drawer's icons, ready when it opens.
        FileIcons.shared.preload(largest.map(\.path))
        scanSummary = overview.summary
        if volume == nil {
            volume = overview.volume
            volumeIsFixture = false
        }
        if publishStatus {
            var snapshot = overview
            snapshot.volume = overview.volume ?? realVolume
            status.setOverview(snapshot)
        }
    }

    /// Atomically persists the current finished scan, with its overview, off the main thread so quits and hard closes
    /// keep it.
    private func persistCurrent() {
        guard !hold.isHeld, let result = session.liveResult, let summary = scanSummary, let categories else { return }
        saveGeneration += 1
        let generation = saveGeneration
        let persistedVolume = realVolume
        let snapshot = DiskScanSnapshot(result: result, volume: persistedVolume)
        let overview = DiskScanOverview(
            root: result.root, scannedWholeDisk: scannedWholeDisk, categories: categories, largest: largest,
            summary: summary, volume: persistedVolume)
        status.setOverview(overview)
        guard let store else { return }
        let log = Self.log
        storeQueue.async { [weak self] in
            do {
                try store.save(snapshot, overview: overview)
            } catch {
                log.error(
                    "Couldn't save disk scan (gen \(generation, privacy: .public)): \(String(describing: error), privacy: .public)"
                )
                return
            }
            DispatchQueue.main.async { self?.releaseTree(saved: generation) }
        }
    }

    /// After a refresh nobody asked for and no window shows, only the overview stays, as at launch: the tree is saved,
    /// and `loadTree()` reads it when it's needed.
    private func releaseTree(saved generation: Int) {
        guard automaticScan, !windowOpen, generation == saveGeneration, session.phase == .finished, !hold.isHeld,
            !reconciling, pendingDeletes.isEmpty, pendingReveal == nil
        else { return }
        session.releaseResult()
        clearSearch()
        original = nil
        browser = nil
    }

    /// The volume's figures, read once off the main actor on a utility queue (a blocking call, never the cooperative
    /// pool).
    nonisolated private static func readVolume(_ path: String) async -> DiskUsage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: DiskSensor(path: path).sample())
            }
        }
    }

    // MARK: Browsing

    /// Selects a row or arc without walking the selected subtree again.
    func select(_ index: Int?) {
        guard var browser, index != browser.selection else { return }
        browser.select(descendant: index)
        guard browser.selection == index else { return }  // Not below the folder shown.
        self.browser = browser
    }

    /// Shows a folder of the last scan in the window, from the popover's drawer: opened when it has subfolders,
    /// otherwise selected in the folder it's in (`DiskBrowser.reveal`). Called just before the window opens.
    func reveal(_ index: Int) {
        clearSearch()
        guard browser != nil else {
            // The saved scan's tree isn't loaded yet: revealed when it is.
            guard hasScan else { return }
            pendingReveal = index
            return loadTree()
        }
        browser?.reveal(index)
    }

    func contents(of hit: DiskSearchResults.Hit, category: DiskCategory?) async throws -> DiskSearchResults? {
        try await original?.contents(of: hit, category: category)
    }

    /// Opens a row that has subfolders, or a folder deeper below the folder shown (an arc of the sunburst).
    func open(_ index: Int) {
        guard browser?.canOpen(descendant: index) == true else { return }
        browser?.open(descendant: index)
    }

    /// Goes back to a folder on the breadcrumbs.
    func go(to index: Int) {
        browser?.go(to: index)
    }

    /// Back: the folder above the one shown.
    func up() {
        guard let crumbs = browser?.breadcrumbs, crumbs.count > 1 else { return }
        go(to: crumbs[crumbs.count - 2].id)
    }

    /// Moves the selection up or down the list, from the top when nothing is selected.
    func moveSelection(by step: Int) {
        guard let rows = browser?.rows else { return }
        moveSelection(by: step, among: rows.map(\.id))
    }

    /// Steps the selection through `ids` (the list's rows, or the sunburst's visible first-ring folder arcs), starting
    /// from the selection's first-ring ancestor when a deeper sunburst arc is selected. A selection folded past them
    /// (`DiskBrowser.reveal` of a small folder) is smaller than all of them: ↑ goes to the last, ↓ stays.
    func moveSelection(by step: Int, among ids: [Int]) {
        guard let browser, !ids.isEmpty else { return }
        guard
            let current = browser.selection,
            let at = ids.firstIndex(of: current)
                ?? browser.firstRingAncestor(of: current).flatMap({ ids.firstIndex(of: $0) })
        else {
            if let current = browser.selection, browser.isBelowCurrent(current), step > 0 { return }
            return select(ids[step > 0 ? 0 : ids.count - 1])
        }
        select(ids[min(max(at + step, 0), ids.count - 1)])
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    /// Copies the question about this folder (`AgentPrompt.investigation`), to paste into an agent.
    func askAgent(about folder: String, inWindow: Bool = true) {
        guard let prompt = AgentPrompt.investigation(folder: folder) else {
            if inWindow { toast = .promptNotCopied }
            return
        }
        copy(prompt, confirming: inWindow ? "Prompt copied. Paste it into your agent" : nil)
    }

    func copyPath(_ path: String, inWindow: Bool = true) {
        copy(path, confirming: inWindow ? "Path copied" : nil)
    }

    /// Nil outside the window, whose toast would wait for it to open.
    func copy(_ text: String, confirming message: String?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let message { toast = Toast(symbol: "checkmark.circle", message: message) }
    }

    // MARK: Debug

    #if DEBUG
        /// Shows a finished scan made by hand (`-WholeDebugDiskScan`), with no scanner and without overwriting the
        /// user's saved scan.
        func showForDebugging(_ result: DiskScanResult, volume: DiskUsage) {
            self.volume = volume
            self.volumeIsFixture = true
            session.showFixture(result)
            publish()
            show(result, persist: false)
        }

        /// Shows a scan in progress that never moves (`-WholeDebugDiskScan scanning`); Stop ends it.
        func scanForDebugging(_ progress: DiskScanProgress, volume: DiskUsage, automatic: Bool = false) {
            automaticScan = automatic
            self.volume = volume
            self.volumeIsFixture = true
            session.startFixture()
            apply(.progress(progress))
        }
    #endif
}
