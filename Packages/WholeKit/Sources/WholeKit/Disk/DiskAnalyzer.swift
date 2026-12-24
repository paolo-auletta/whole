import Foundation

/// One scan in the window, as pure state: the app feeds it the scan's events, and draws it.
///
/// `result` is the last finished scan, and only a `finished` event replaces it: a new scan starts with the old result
/// still there, and one that's stopped or fails leaves it, so Stop during a rescan doesn't blank the list. Events
/// that come while no scan is running (after the end, before a start) are ignored.
public struct DiskAnalyzerSession: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// No scan yet.
        case idle
        case scanning
        /// The walk is done; the tree is being built.
        case summarizing
        case finished
        /// Stopped by the user. The last result, if any, stays.
        case cancelled
        case failed(DiskScanError)
    }

    /// The scanner's progress pace (`DiskScanner.Options.progressInterval`), so the counts in the window and the
    /// popover redraw a few times a second at most, however fast the scan goes.
    public static let progressInterval: Duration = .milliseconds(250)

    public private(set) var phase: Phase = .idle
    /// The latest counts (entries, bytes so far): updated by every progress event, and kept after the scan ends, so a
    /// stopped scan can say how far it got. Cleared by `start`.
    public private(set) var progress: DiskScanProgress?
    /// The last finished scan.
    public private(set) var result: DiskScanResult?
    /// True only while `result` came from a Debug fixture, never a live or persisted real scan.
    public private(set) var resultIsFixture = false
    /// True only while the currently running scan was started by `startFixture()`.
    public private(set) var scanIsFixture = false
    /// Incremented for every live `start()`.
    private var nextScanID: UInt64 = 0
    /// The live scan currently in flight, if any.
    private var activeLiveScanID: UInt64?
    /// The live scan that produced `result`, if `result` came from a live scan in this session.
    public private(set) var completedLiveScanID: UInt64?

    public init() {}

    public var isRunning: Bool { phase == .scanning || phase == .summarizing }
    /// Whether a real (non-fixture) scan is running, for IPC status.
    public var isLiveRunning: Bool { isRunning && !scanIsFixture }
    /// The last finished real scan, or nil when absent or while holding a Debug fixture.
    public var liveResult: DiskScanResult? { resultIsFixture ? nil : result }

    /// Replaces the last finished scan with itself after a cleanup (`DiskScanResult.afterCleaning`), also while a
    /// new scan runs: the update belongs to the snapshot it was made from, so it's refused once another one replaced
    /// it (a different `scannedAt`), and for a Debug fixture.
    @discardableResult
    public mutating func replaceAfterClean(_ updated: DiskScanResult) -> Bool {
        guard !resultIsFixture, result == nil || result?.scannedAt == updated.scannedAt else { return false }
        result = updated
        return true
    }

    /// Restores a previously persisted scan at launch: finished, with its result, or without one when the app read
    /// only the scan's overview (`DiskScanOverview`) and loads the tree when it's needed. Ignored if a scan has
    /// already started or finished, so a late background load can never replace a live scan.
    public mutating func restore(_ result: DiskScanResult? = nil) -> Bool {
        guard phase == .idle, self.result == nil else { return false }
        self.result = result
        resultIsFixture = false
        scanIsFixture = false
        activeLiveScanID = nil
        completedLiveScanID = nil
        phase = .finished
        return true
    }

    /// Lets go of a finished scan's tree once it's saved, as after `restore()` without one: still finished.
    public mutating func releaseResult() {
        guard phase == .finished, !resultIsFixture else { return }
        result = nil
    }

    /// A new live scan starts. The last result stays until the new one finishes. Returns its scan ID so late volume
    /// reads can verify whether this scan actually completed.
    @discardableResult
    public mutating func start() -> UInt64 {
        nextScanID &+= 1
        let id = nextScanID
        activeLiveScanID = id
        scanIsFixture = false
        phase = .scanning
        progress = nil
        return id
    }

    #if DEBUG
        /// Starts a Debug-only fixture scan (`-WholeDebugDiskScan scanning|rescanning`) that never publishes to IPC.
        public mutating func startFixture() {
            activeLiveScanID = nil
            scanIsFixture = true
            phase = .scanning
            progress = nil
        }

        /// Records a Debug-only finished fixture scan (`-WholeDebugDiskScan disk|home`) that never publishes or persists.
        public mutating func showFixture(_ result: DiskScanResult) {
            activeLiveScanID = nil
            completedLiveScanID = nil
            scanIsFixture = false
            resultIsFixture = true
            self.result = result
            progress = nil
            phase = .finished
        }
    #endif

    /// One event from the scan's stream.
    public mutating func apply(_ event: DiskScanEvent) {
        guard isRunning else { return }
        switch event {
        case .progress(let progress):
            self.progress = progress
            // The scanner never goes back to walking once it's summarizing.
            if progress.phase == .summarizing { phase = .summarizing }
        case .finished(let result):
            self.result = result
            resultIsFixture = scanIsFixture
            completedLiveScanID = scanIsFixture ? nil : activeLiveScanID
            activeLiveScanID = nil
            scanIsFixture = false
            phase = .finished
        case .cancelled:
            activeLiveScanID = nil
            scanIsFixture = false
            phase = .cancelled
        case .failed(let error):
            activeLiveScanID = nil
            scanIsFixture = false
            phase = .failed(error)
        }
    }

    /// Whether a late volume reading from live scan `scanID` still belongs to the active or just-completed live scan.
    public func acceptsVolume(for scanID: UInt64) -> Bool {
        activeLiveScanID == scanID || (!isRunning && !resultIsFixture && completedLiveScanID == scanID)
    }

    /// Whether a late volume reading from live scan `scanID` should re-persist the live scan that `scanID` produced.
    public func canPersistVolume(for scanID: UInt64) -> Bool {
        !isRunning && !resultIsFixture && result != nil && completedLiveScanID == scanID
    }
}

/// Browsing a finished scan: the folder shown, its children by size, the selection and its reclaimable size.
///
/// The rows are built when the folder changes, not each time they're read, and at most `rowLimit` of them: a folder
/// with thousands of subfolders shows its largest ones and one `smallerItems` total for the rest, so the list stays
/// short enough to draw (and to diff on each selection) whatever the folder holds. Building a browser walks the tree
/// once, to tell which folders were read completely.
public struct DiskBrowser: Sendable, Equatable {
    /// One row of the list: a child of the folder shown.
    public struct Row: Sendable, Equatable, Identifiable {
        /// The folder's index in the tree.
        public var id: Int
        public var name: String
        /// Absolute path (the app's own UI shows real paths).
        public var path: String
        /// What the scan counted. When `listingFailed`, it's unknown, not this (often 0): show "couldn't read".
        public var allocatedBytes: UInt64
        /// Share of the folder shown, 0...1.
        public var share: Double
        public var files: Int
        /// Has subfolders to open: its listing didn't fail, it isn't protected, and the scan found subfolders in it.
        public var canOpen: Bool
        /// False when it or a folder below it couldn't be listed (or not completely): its size covers only what was
        /// read. For a protected root, false only when the root itself couldn't be listed.
        public var isReadable: Bool
        /// The folder itself couldn't be opened: its size is unknown, never shown as 0 B.
        public var listingFailed: Bool
        /// A protected root: one aggregate size that can't be opened.
        public var isProtected: Bool
        /// What its space is made of (`DiskCategoryMap`), for its share's colors.
        public var categories: DiskCategoryTotals
    }

    public struct Crumb: Sendable, Equatable, Identifiable {
        public var id: Int
        public var name: String
    }

    /// The folder shown's children beyond `rowLimit`, as one total ("1,204 smaller items").
    public struct SmallerItems: Sendable, Equatable {
        /// Folders folded into this total.
        public var count: Int
        public var allocatedBytes: UInt64
        /// Share of the folder shown, 0...1.
        public var share: Double
        public var files: Int
        /// False when one of them, or a folder below one, couldn’t be read completely.
        public var isReadable: Bool
        /// How many of them couldn't be opened at all: their sizes are unknown, so `allocatedBytes` is a lower bound.
        public var listingFailed: Int
        /// What their space is made of, together.
        public var categories: DiskCategoryTotals
    }

    /// The files directly in the folder shown, outside its subfolders: what the rows leave out, so the list adds up to
    /// the folder's size.
    public struct FilesHere: Sendable, Equatable {
        public var allocatedBytes: UInt64
        public var files: Int
        /// Share of the folder shown, 0...1.
        public var share: Double
        /// They're in the folder's own category.
        public var category: DiskCategory
    }

    /// The reclaimable size of the selected item, read on demand.
    public enum Reclaimable: Sendable, Equatable {
        case none
        case loading(Int)
        /// nil when it couldn’t be read.
        case value(Int, UInt64?)
    }

    /// Rows shown at most when none is passed: enough to see what matters in a folder, few enough to draw at once.
    public static let defaultRowLimit = 100

    public let result: DiskScanResult
    /// Every folder's category and mix, computed once with the browser.
    public let categories: DiskCategoryMap
    /// Rows shown at most; the rest are folded into `smallerItems`.
    public let rowLimit: Int
    /// The folder shown.
    public private(set) var current: Int = 0
    public private(set) var selection: Int?
    public private(set) var reclaimable: Reclaimable = .none
    /// The folder shown's children, largest first (ties by name), at most `rowLimit`.
    public private(set) var rows: [Row] = []
    /// The children past `rowLimit`, nil when every child has a row.
    public private(set) var smallerItems: SmallerItems?
    /// The folder shown's own files, nil when it has none (or the folder couldn't be listed).
    public private(set) var filesHere: FilesHere?

    /// Whether each folder's subtree was read completely, by index.
    let complete: [Bool]
    /// The user's home folder, for the categories and `largestFolders`.
    let home: String?

    /// `home` is the user's home folder, for the categories' rules from `~` (`DiskCategoryRules`) and the popover's
    /// largest folders (`largestFolders`).
    public init(result: DiskScanResult, home: String? = nil) {
        self.init(result: result, rowLimit: Self.defaultRowLimit, home: home)
    }

    public init(result: DiskScanResult, rowLimit: Int, home: String? = nil) {
        self.result = result
        self.home = home
        categories = DiskCategoryMap(result, home: home)
        self.rowLimit = max(rowLimit, 1)
        complete = result.tree.completeSubtrees()
        buildRows()
    }

    /// From the root to the folder shown.
    public var breadcrumbs: [Crumb] {
        var crumbs: [Crumb] = []
        var index: Int? = current
        while let i = index {
            crumbs.append(Crumb(id: i, name: name(of: i)))
            index = result.tree.folders[i].parent
        }
        return crumbs.reversed()
    }

    /// The folder shown, as a row (for its size and path). Its share is 1, or 0 when it's empty.
    public var currentRow: Row? {
        row(current, of: result.tree.folders[current].allocatedBytes)
    }

    /// The selected row, nil without a selection: a row of the list, or a folder deeper below the folder shown that
    /// the sunburst selected (`select(descendant:)`), as a row of its own parent.
    public var selectedRow: Row? {
        selection.flatMap { selected in
            rows.first { $0.id == selected }
                ?? (isBelowCurrent(selected) ? row(selected, of: parentBytes(of: selected)) : nil)
        }
    }

    /// The child of `current` that equals `index` or holds it deeper below, nil when `index` isn't below `current`.
    /// Lets ↑/↓ step from the first-ring ancestor of a deep sunburst selection instead of jumping to an end.
    public func firstRingAncestor(of index: Int) -> Int? {
        let folders = result.tree.folders
        guard folders.indices.contains(index), index != current else { return nil }
        var node = index
        while let parent = folders[node].parent {
            if parent == current { return node }
            node = parent
        }
        return nil
    }

    /// Whether `index` is a folder below the folder shown, at any depth (not the folder shown itself).
    public func isBelowCurrent(_ index: Int) -> Bool {
        firstRingAncestor(of: index) != nil
    }

    /// Whether `index` is a folder below the folder shown that opens (`Row.canOpen`): what `open(descendant:)` opens.
    public func canOpen(descendant index: Int) -> Bool {
        isBelowCurrent(index) && canOpen(index)
    }

    /// Opens a child of the folder shown that has subfolders (`Row.canOpen`). Anything else is ignored.
    public mutating func open(_ index: Int) {
        let folders = result.tree.folders
        guard folders.indices.contains(index), folders[index].parent == current, canOpen(index) else { return }
        show(index)
    }

    /// Opens any folder below the folder shown that has subfolders to open (`canOpen(descendant:)`): an arc of the
    /// sunburst, which may be a few rings deep. The breadcrumbs then lead to it through the folders between. Anything
    /// else is ignored.
    public mutating func open(descendant index: Int) {
        guard canOpen(descendant: index) else { return }
        show(index)
    }

    /// Goes back to a folder on the breadcrumbs. Anything else, including the folder shown, is ignored.
    public mutating func go(to index: Int) {
        guard index != current, breadcrumbs.contains(where: { $0.id == index }) else { return }
        show(index)
    }

    /// Shows `index` from anywhere in the tree, for the popover's drawer, which opens the window on one of its rows:
    /// opens it when it has subfolders to open (`Row.canOpen`), otherwise shows the folder it's in with it selected,
    /// even when it's folded into `smallerItems` past `rowLimit` (`selectedRow` then describes it). The root shows
    /// itself. An index outside the tree is ignored.
    public mutating func reveal(_ index: Int) {
        let folders = result.tree.folders
        guard folders.indices.contains(index) else { return }
        guard let parent = folders[index].parent, !canOpen(index) else { return show(index) }
        show(parent)
        select(descendant: index)
    }

    /// The largest `limit` children of `folder` (largest first, ties by name) as rows of that folder, whatever folder
    /// is shown: the popover's drawer lists the root's. Empty for an index outside the tree.
    public func rows(of folder: Int, limit: Int) -> [Row] {
        guard result.tree.folders.indices.contains(folder), limit > 0 else { return [] }
        let total = result.tree.folders[folder].allocatedBytes
        return result.tree.childrenBySize(of: folder).prefix(limit).map { row($0, of: total) }
    }

    /// The popover's drawer: the largest `limit` folders at the top of the scan (largest first, ties by name), as rows
    /// of the root, whatever folder is shown. The folders on the way from the root to the home folder are only the
    /// path to it, so they're opened: each is replaced by its subfolders, down to the home folder's own. For a scan
    /// of `/`, `Users` gives way to `Shared` and the other users' folders, and the home folder to `Library`,
    /// `Documents` and the rest, so the list reads `Library`, `private`, `System`, `Applications`, `Documents`. When
    /// the scan didn't reach the home folder (another root, or the home folder couldn't be listed or is protected),
    /// it's the root's own largest subfolders. Every row is a folder of the tree, so `reveal` opens it.
    public func largestFolders(limit: Int) -> [Row] {
        guard limit > 0 else { return [] }
        let folders = result.tree.folders
        var candidates = Set(folders[0].children)
        if let path = pathToHome() {
            for index in path {
                candidates.remove(index)
                candidates.formUnion(folders[index].children)
            }
        }
        let total = folders[0].allocatedBytes
        return candidates.sorted(by: result.tree.isLarger).prefix(limit).map { row($0, of: total) }
    }

    /// The folders from the root's child down to the home folder, when the scan found the home folder below its root
    /// and the home folder can be opened (listed, not protected, with subfolders); nil otherwise. A folder is
    /// found by its path's names below the root, byte for byte (`DiskTree.index(of:)`).
    private func pathToHome() -> [Int]? {
        guard let home else { return nil }
        // Bytes, not `Character`s: one would join the slash to a combining mark that starts the next name.
        let root = Array(result.root.utf8.last == UInt8(ascii: "/") ? result.root.utf8 : (result.root + "/").utf8)
        guard home.utf8.starts(with: root),
            let index = result.tree.index(of: String(decoding: home.utf8.dropFirst(root.count), as: UTF8.self)),
            index != 0, canOpen(index)
        else { return nil }
        var path: [Int] = []
        var current: Int? = index
        while let i = current, i != 0 {
            path.append(i)
            current = result.tree.folders[i].parent
        }
        return path.reversed()
    }

    /// Selects a row of the list, or nothing. An index without a row is ignored. A new selection drops the previous
    /// one's reclaimable size.
    public mutating func select(_ index: Int?) {
        guard index != selection else { return }
        if let index, !rows.contains(where: { $0.id == index }) { return }
        selection = index
        reclaimable = .none
    }

    /// Selects any folder below the folder shown, or nothing: a row, or an arc of the sunburst a few rings deep
    /// (`selectedRow` then describes it). An index that isn't below the folder shown is ignored. A new selection drops
    /// the previous one's reclaimable size.
    public mutating func select(descendant index: Int?) {
        guard index != selection else { return }
        if let index, !isBelowCurrent(index) { return }
        selection = index
        reclaimable = .none
    }

    /// The app started reading the selected item's reclaimable size. Returns the path to read, or nil if there's
    /// nothing to read (no selection, a protected root, or a folder that couldn't be opened).
    public mutating func reclaimableRequested() -> String? {
        guard let row = selectedRow, !row.isProtected, !row.listingFailed else { return nil }
        reclaimable = .loading(row.id)
        return row.path
    }

    /// A read finished. Ignored unless `index` is still selected and its read still pending: a read for an earlier
    /// selection, or one that already landed, changes nothing.
    public mutating func reclaimableRead(_ bytes: UInt64?, for index: Int) {
        guard selection == index, reclaimable == .loading(index) else { return }
        reclaimable = .value(index, bytes)
    }

    // MARK: Building

    private mutating func show(_ index: Int) {
        current = index
        selection = nil
        reclaimable = .none
        buildRows()
    }

    private mutating func buildRows() {
        let folders = result.tree.folders
        let total = folders[current].allocatedBytes
        let sorted = result.tree.childrenBySize(of: current)
        rows = sorted.prefix(rowLimit).map { row($0, of: total) }
        let shown = folders[current]
        let (ownBytes, ownFiles) = result.tree.filesHere(at: current)
        filesHere =
            shown.listingFailed || (ownBytes == 0 && ownFiles == 0)
            ? nil
            : FilesHere(
                allocatedBytes: ownBytes, files: ownFiles, share: Self.share(ownBytes, of: total),
                category: categories.category(of: current))
        guard sorted.count > rowLimit else {
            smallerItems = nil
            return
        }
        var smaller = SmallerItems(
            count: 0, allocatedBytes: 0, share: 0, files: 0, isReadable: true, listingFailed: 0,
            categories: DiskCategoryTotals())
        for index in sorted[rowLimit...] {
            let folder = folders[index]
            smaller.count += 1
            smaller.allocatedBytes += folder.allocatedBytes
            smaller.files += folder.files
            smaller.isReadable = smaller.isReadable && complete[index]
            if folder.listingFailed { smaller.listingFailed += 1 }
            smaller.categories += categories.totals(of: index)
        }
        smaller.share = Self.share(smaller.allocatedBytes, of: total)
        smallerItems = smaller
    }

    private func row(_ index: Int, of total: UInt64) -> Row {
        let folder = result.tree.folders[index]
        return Row(
            id: index, name: name(of: index), path: result.tree.path(of: index), allocatedBytes: folder.allocatedBytes,
            share: Self.share(folder.allocatedBytes, of: total), files: folder.files, canOpen: canOpen(index),
            isReadable: complete[index], listingFailed: folder.listingFailed, isProtected: folder.isProtected,
            categories: categories.totals(of: index))
    }

    /// A folder whose listing didn't fail, that isn't protected, and holds subfolders. A folder read only in part
    /// (`isReadable` false, an iCloud-only folder or an unreadable entry in it) still opens: what was found in it is
    /// real.
    private func canOpen(_ index: Int) -> Bool {
        let folder = result.tree.folders[index]
        return !folder.listingFailed && !folder.isProtected && !folder.children.isEmpty
    }

    private func name(of index: Int) -> String {
        index == 0 ? result.rootName : result.tree.folders[index].name
    }

    /// The size of the folder `index` is in: what its row's share is of.
    private func parentBytes(of index: Int) -> UInt64 {
        result.tree.folders[index].parent.map { result.tree.folders[$0].allocatedBytes } ?? 0
    }

    private static func share(_ bytes: UInt64, of total: UInt64) -> Double {
        total == 0 ? 0 : min(Double(bytes) / Double(total), 1)
    }
}

/// What the app shows of the last finished scan without its tree (#66): the disk bar's categories, the popover
/// drawer's largest folders, the footer's facts and the volume as the scan read it. It's saved at the front of the
/// scan's file (`DiskScanStore`) and read alone at launch, so an app that never shows the scan's folders never loads
/// them (a startup disk's tree is tens of megabytes in memory); the tree is loaded when the window or a drawer row
/// needs it. Its rows' ids are folder indices in that scan's tree.
public struct DiskScanOverview: Sendable, Equatable {
    /// The scanned folder: `/` for the startup disk.
    public var root: String
    /// Whether the scan was of a whole volume (its root), so used space it didn't find is hidden, not unscanned.
    public var scannedWholeDisk: Bool
    /// The root's space by category, for the disk bar.
    public var categories: DiskCategoryTotals
    /// The popover drawer's rows (`DiskBrowser.largestFolders`).
    public var largest: [DiskBrowser.Row]
    public var summary: DiskScanSummary
    /// The volume as the scan started on it, for the window's bar.
    public var volume: DiskUsage?

    public init(
        root: String, scannedWholeDisk: Bool, categories: DiskCategoryTotals, largest: [DiskBrowser.Row],
        summary: DiskScanSummary, volume: DiskUsage?
    ) {
        self.root = root
        self.scannedWholeDisk = scannedWholeDisk
        self.categories = categories
        self.largest = largest
        self.summary = summary
        self.volume = volume
    }

    /// The overview of `browser`'s scan, with its `limit` largest folders.
    public init(_ browser: DiskBrowser, volume: DiskUsage?, largest limit: Int) {
        self.init(
            root: browser.result.root, scannedWholeDisk: browser.result.volume != nil,
            categories: browser.categories.rootTotals, largest: browser.largestFolders(limit: limit),
            summary: DiskScanSummary(browser.result), volume: volume)
    }
}

/// What the footer says about a finished scan.
public struct DiskScanSummary: Sendable, Equatable {
    /// Folders the scan wasn't allowed to list, and other reads that failed.
    public var refusedFolders: Int
    public var failedReads: Int
    public var iCloudOnlyFiles: Int
    public var iCloudOnlyBytes: UInt64
    /// iCloud-only folders, never listed: their size is unknown.
    public var iCloudOnlyFolders: Int
    /// Used on the volume but not found by the scan, 0 when the scan found more; nil without volume figures (the
    /// scan's root isn't a volume's mount point).
    public var hiddenBytes: UInt64?
    public var scannedAt: Date
    public var duration: Duration

    init(
        refusedFolders: Int, failedReads: Int, iCloudOnlyFiles: Int, iCloudOnlyBytes: UInt64, iCloudOnlyFolders: Int,
        hiddenBytes: UInt64?, scannedAt: Date, duration: Duration
    ) {
        self.refusedFolders = refusedFolders
        self.failedReads = failedReads
        self.iCloudOnlyFiles = iCloudOnlyFiles
        self.iCloudOnlyBytes = iCloudOnlyBytes
        self.iCloudOnlyFolders = iCloudOnlyFolders
        self.hiddenBytes = hiddenBytes
        self.scannedAt = scannedAt
        self.duration = duration
    }

    /// The hidden space measured against the volume's used space as the scan read it (purgeable in), as the CLI
    /// reports it. The window names the bar's figure instead (`matching`).
    public init(_ result: DiskScanResult) {
        refusedFolders = result.refusedFolders
        failedReads = result.failedReads
        iCloudOnlyFiles = result.iCloudOnlyFiles
        iCloudOnlyBytes = result.iCloudOnlyBytes
        iCloudOnlyFolders = result.iCloudOnlyFolders
        hiddenBytes = result.hiddenBytes
        scannedAt = result.scannedAt
        duration = result.duration
    }

    /// The summary with the hidden space a disk bar shows: its Hidden part (`breakdown`'s uncovered space, measured
    /// against the bar's used space, purgeable apart, and the volume's latest reading), so the footer and the bar name
    /// the same amount. Unchanged without a breakdown of a whole disk, or for a scan without volume figures.
    public func matching(_ breakdown: DiskUsedBreakdown?) -> Self {
        guard hiddenBytes != nil, let breakdown, breakdown.uncovered == .hidden else { return self }
        var summary = self
        summary.hiddenBytes = breakdown.uncoveredBytes
        return summary
    }

    /// `541 folders couldn’t be read`, nil when none was refused.
    public var refusedText: String? {
        refusedFolders > 0 ? "\(DiskFormat.count(refusedFolders, "folder", "folders")) couldn’t be read" : nil
    }

    /// `3 other items couldn’t be read`, for reads that failed for another reason than permissions; nil when none did.
    public var failedText: String? {
        failedReads > 0 ? "\(DiskFormat.count(failedReads, "other item", "other items")) couldn’t be read" : nil
    }

    /// `12.0 GB in iCloud only`, with the iCloud-only folders when there are some (`12.0 GB and 3 folders in iCloud
    /// only`); nil when nothing is iCloud-only.
    public var iCloudText: String? {
        var parts: [String] = []
        if iCloudOnlyFiles > 0 { parts.append(DiskFormat.bytes(iCloudOnlyBytes)) }
        if iCloudOnlyFolders > 0 { parts.append(DiskFormat.count(iCloudOnlyFolders, "folder", "folders")) }
        return parts.isEmpty ? nil : parts.joined(separator: " and ") + " in iCloud only"
    }

    /// `18.4 GB`, nil without volume figures.
    public var hiddenText: String? { hiddenBytes.map(DiskFormat.bytes) }

    /// How long the scan took: `4.2 s`, `3 min 5 s`.
    public var durationText: String { DiskFormat.duration(duration) }

    /// The footer's one short status, nil when the scan read everything and found all the space: what couldn't be
    /// read first, then what's only in iCloud, then hidden space. The details are `detailLines`.
    public var status: String? {
        if refusedFolders > 0 || failedReads > 0 { return "Some folders couldn’t be read" }
        if iCloudOnlyFiles > 0 || iCloudOnlyFolders > 0 { return "Some items are in iCloud only" }
        if let hiddenBytes, hiddenBytes > 0 { return "Some space is hidden from the scan" }
        return nil
    }

    /// Everything the status stands for, one fact a line (`541 folders couldn’t be read`, `12.3 GB in iCloud only`,
    /// `18.4 GB hidden: snapshots, other volumes, unreadable`), for the footer's hover detail. Empty with no status.
    public var detailLines: [String] {
        var lines = [refusedText, failedText, iCloudText].compactMap(\.self)
        if let hiddenBytes, hiddenBytes > 0 {
            lines.append("\(DiskFormat.bytes(hiddenBytes)) hidden: snapshots, other volumes, unreadable")
        }
        return lines
    }
}

extension DiskBrowser {
    /// Folder IDs are local to a scan. Keep the nearest surviving ancestor and the selection by path.
    public mutating func restoreLocation(from previous: DiskBrowser) {
        guard result.root == previous.result.root else { return }
        let old = previous.result.tree
        let rootLength = old.root.name.utf8.count
        /// The same folder in this scan, by its path below the root.
        func same(_ id: Int) -> Int? {
            result.tree.index(of: String(decoding: old.path(of: id).utf8.dropFirst(rootLength), as: UTF8.self))
        }
        var ancestor: Int? = previous.current
        while let id = ancestor, id != 0 {
            if let index = same(id), canOpen(descendant: index) {
                open(descendant: index)
                break
            }
            ancestor = old.folders[id].parent
        }
        if let id = previous.selection, let index = same(id) { select(descendant: index) }
    }
}
