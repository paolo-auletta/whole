import Foundation
import Testing

@testable import WholeKit

/// The window's disk analyzer state (`DiskAnalyzerSession`, `DiskBrowser`, `DiskScanSummary`), on hand-made scans.
@Suite struct DiskAnalyzerTests {
    // MARK: Fixtures

    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func result(
        _ folders: [DiskFolder], root: String = "/Users/me", volume: DiskVolumeSpace? = nil, refused: Int = 0,
        failed: Int = 0, iCloudFiles: Int = 0, iCloudBytes: UInt64 = 0, iCloudFolders: Int = 0
    ) -> DiskScanResult {
        DiskScanResult(
            root: root, tree: DiskTree(folders: folders), reclaimableBytes: nil, folders: folders.count,
            hardLinkDuplicates: 0, refusedFolders: refused, failedReads: failed, iCloudOnlyFiles: iCloudFiles,
            iCloudOnlyBytes: iCloudBytes, iCloudOnlyFolders: iCloudFolders, otherVolumes: 0, volume: volume,
            scannedAt: start, duration: .milliseconds(4_200))
    }

    /// `/Users/me`, 1,500 bytes:
    /// - Library 500 (Caches 400, Logs 50 couldn’t be read completely)
    /// - Documents 300, a protected root; Movies 300 (a tie, so by name)
    /// - Partial 100, read in part, holding Kept 60
    /// - Locked, whose listing failed; Empty, with no subfolders
    private static let home = result([
        DiskFolder(name: "/Users/me", parent: nil, children: [1, 2, 3, 4, 5, 6], allocatedBytes: 1_500, files: 40),
        DiskFolder(name: "Library", parent: 0, children: [7, 8], allocatedBytes: 500, files: 20),
        DiskFolder(name: "Movies", parent: 0, allocatedBytes: 300, files: 3),
        DiskFolder(name: "Documents", parent: 0, allocatedBytes: 300, files: 5, isProtected: true),
        DiskFolder(name: "Locked", parent: 0, isReadable: false, listingFailed: true),
        DiskFolder(name: "Empty", parent: 0, allocatedBytes: 10, files: 1),
        DiskFolder(name: "Partial", parent: 0, children: [9], allocatedBytes: 100, files: 4, isReadable: false),
        DiskFolder(name: "Caches", parent: 1, allocatedBytes: 400, files: 12),
        DiskFolder(name: "Logs", parent: 1, allocatedBytes: 50, files: 2, isReadable: false),
        DiskFolder(name: "Kept", parent: 6, allocatedBytes: 60, files: 2),
    ])

    private static func progress(
        _ path: String?, entries: Int = 1, phase: DiskScanProgress.Phase = .scanning
    ) -> DiskScanEvent {
        .progress(DiskScanProgress(phase: phase, entries: entries, allocatedBytes: 100, currentFolder: path))
    }

    // MARK: Session

    @Test func backgroundRefreshTracksPathsAcrossRenumberingAndRemoval() {
        var old = DiskBrowser(result: Self.home)
        old.open(1)
        old.select(7)
        var new = DiskBrowser(
            result: Self.result([
                DiskFolder(name: "/Users/me", parent: nil, children: [1, 2]),
                DiskFolder(name: "Movies", parent: 0),
                DiskFolder(name: "Library", parent: 0, children: [3]),
                DiskFolder(name: "Caches", parent: 2),
            ]))
        new.restoreLocation(from: old)
        #expect(new.current == 2)
        #expect(new.selection == 3)
        var empty = DiskBrowser(result: Self.result([DiskFolder(name: "/Users/me", parent: nil)]))
        empty.restoreLocation(from: old)
        #expect(empty.current == 0)
        #expect(empty.selection == nil)
    }

    @Test func releasedTreeStaysFinishedAndIsNeverPersistedAgain() {
        var session = DiskAnalyzerSession()
        let id = session.start()
        session.releaseResult()
        #expect(session.isRunning)
        session.apply(.finished(Self.home))
        #expect(session.canPersistVolume(for: id))
        session.releaseResult()
        #expect(session.phase == .finished)
        #expect(session.liveResult == nil)
        #expect(!session.canPersistVolume(for: id))
    }

    @Test func sessionGoesThroughItsPhases() {
        var session = DiskAnalyzerSession()
        #expect(session.phase == .idle && !session.isRunning)

        session.start()
        #expect(session.phase == .scanning && session.isRunning)
        session.apply(Self.progress("/Users/me/a", entries: 10))
        #expect(session.progress?.entries == 10)

        // Progress updates the counts every time.
        session.apply(Self.progress("/Users/me/b", entries: 20))
        #expect(session.progress?.entries == 20)

        session.apply(Self.progress(nil, entries: 30, phase: .summarizing))
        #expect(session.phase == .summarizing && session.isRunning)
        #expect(session.progress?.entries == 30)
        // Summarizing never goes back to scanning.
        session.apply(Self.progress("/Users/me/c", entries: 31))
        #expect(session.phase == .summarizing)

        session.apply(.finished(Self.home))
        #expect(session.phase == .finished && !session.isRunning)
        #expect(session.result == Self.home)

        // Nothing after the end changes it.
        session.apply(Self.progress("/Users/me/late"))
        session.apply(.failed(.materializationNotOff))
        #expect(session.phase == .finished)
    }

    @Test func eventsBeforeAStartAreIgnored() {
        var session = DiskAnalyzerSession()
        session.apply(Self.progress("/x"))
        session.apply(.finished(Self.home))
        #expect(session == DiskAnalyzerSession())
    }

    @Test func aFailureEndsTheScan() {
        var session = DiskAnalyzerSession()
        session.start()
        session.apply(Self.progress("/Users/me/a"))
        session.apply(.failed(.rootUnreadable(EACCES)))
        #expect(session.phase == .failed(.rootUnreadable(EACCES)))
        #expect(!session.isRunning && session.result == nil)
    }

    @Test func cancelKeepsThePreviousResult() {
        var session = DiskAnalyzerSession()
        session.start()
        session.apply(.finished(Self.home))

        // A rescan keeps the old result while it runs, and after it's stopped.
        session.start()
        #expect(session.result == Self.home)
        session.apply(Self.progress("/Users/me/a", entries: 7))
        session.apply(.cancelled)
        #expect(session.phase == .cancelled && !session.isRunning)
        #expect(session.result == Self.home)
        // The counts say how far the stopped scan got.
        #expect(session.progress?.entries == 7)

        // A failed rescan keeps it too; a finished one replaces it.
        session.start()
        session.apply(.failed(.rootUnreadable(ENOENT)))
        #expect(session.result == Self.home)
        let other = Self.result([DiskFolder(name: "/Users/me", parent: nil, allocatedBytes: 1)])
        session.start()
        session.apply(.finished(other))
        #expect(session.result == other)
    }

    /// A cleanup during a rescan updates the snapshot it was made from, which a stopped rescan leaves shown; once a
    /// rescan's result replaces it, an update of the old snapshot is refused.
    @Test func cleanupUpdatesTheSnapshotItWasMadeFrom() {
        var session = DiskAnalyzerSession()
        session.start()
        session.apply(.finished(Self.home))
        let cleaned = Self.result([DiskFolder(name: "/Users/me", parent: nil, allocatedBytes: 1_000)])
        session.start()
        let replaced = session.replaceAfterClean(cleaned)
        #expect(replaced)
        session.apply(.cancelled)
        #expect(session.result == cleaned)

        session.start()
        var newer = Self.result([DiskFolder(name: "/Users/me", parent: nil, allocatedBytes: 900)])
        newer.scannedAt = Self.start.addingTimeInterval(60)
        session.apply(.finished(newer))
        let stale = session.replaceAfterClean(cleaned)
        #expect(!stale)
        #expect(session.result == newer)
    }

    @Test func cancelWithoutAPreviousResultLeavesNone() {
        var session = DiskAnalyzerSession()
        session.start()
        session.apply(.cancelled)
        #expect(session.phase == .cancelled && session.result == nil)
    }

    @Test func fixtureScansStayOutOfLivePublicationAndCancelledLateVolumeReads() {
        var session = DiskAnalyzerSession()
        session.showFixture(Self.home)
        #expect(session.phase == .finished && session.result == Self.home)
        #expect(session.resultIsFixture && session.liveResult == nil && !session.isLiveRunning)

        // A fake progress scan never reports as a live scan.
        session.startFixture()
        session.apply(Self.progress("/Users/me/Library", entries: 4))
        #expect(session.isRunning && !session.isLiveRunning && session.resultIsFixture && session.liveResult == nil)
        session.apply(.cancelled)
        #expect(!session.isRunning && session.resultIsFixture && session.liveResult == nil)

        // Cancelling a real rescan over a fixture keeps the fixture off persistence and rejects its late volume read.
        let cancelledID = session.start()
        #expect(session.isLiveRunning && session.acceptsVolume(for: cancelledID))
        #expect(!session.canPersistVolume(for: cancelledID))
        session.apply(.cancelled)
        #expect(session.result == Self.home && session.resultIsFixture && session.liveResult == nil)
        #expect(!session.acceptsVolume(for: cancelledID) && !session.canPersistVolume(for: cancelledID))

        // Only a live scan that actually finishes clears fixture provenance and accepts its late volume read.
        let liveID = session.start()
        let real = Self.result([DiskFolder(name: "/Users/me", parent: nil, allocatedBytes: 42)])
        session.apply(.finished(real))
        #expect(!session.resultIsFixture && session.liveResult == real)
        #expect(session.acceptsVolume(for: liveID) && session.canPersistVolume(for: liveID))
        #expect(!session.acceptsVolume(for: cancelledID) && !session.canPersistVolume(for: cancelledID))

        // A later cancelled rescan over a real scan also cannot persist its late volume read onto the earlier scan.
        let secondCancelled = session.start()
        session.apply(.cancelled)
        #expect(!session.acceptsVolume(for: secondCancelled) && !session.canPersistVolume(for: secondCancelled))
    }

    // MARK: Browser

    @Test func rowsAreLargestFirstWithTiesByName() {
        let browser = DiskBrowser(result: Self.home)
        #expect(browser.rows.map(\.name) == ["Library", "Documents", "Movies", "Partial", "Empty", "Locked"])
        #expect(browser.smallerItems == nil)

        // Equal sizes and names sort the same way every time, by name byte for byte (uppercase first).
        let ties = Self.result([
            DiskFolder(name: "/r", parent: nil, children: [1, 2, 3, 4], allocatedBytes: 4),
            DiskFolder(name: "b", parent: 0, allocatedBytes: 1), DiskFolder(name: "a", parent: 0, allocatedBytes: 1),
            DiskFolder(name: "B", parent: 0, allocatedBytes: 1), DiskFolder(name: "a", parent: 0, allocatedBytes: 1),
        ])
        #expect(DiskBrowser(result: ties).rows.map(\.id) == [3, 2, 4, 1])
    }

    @Test func rowsCarryPathsSharesAndFlags() throws {
        let browser = DiskBrowser(result: Self.home)
        let rows = Dictionary(uniqueKeysWithValues: browser.rows.map { ($0.name, $0) })

        let library = try #require(rows["Library"])
        #expect(library.path == "/Users/me/Library")
        #expect(library.share == 500.0 / 1_500)
        #expect(library.files == 20 && library.allocatedBytes == 500)
        #expect(library.canOpen && !library.isProtected && !library.listingFailed)
        // Logs below it couldn’t be read completely, so Library's size is a lower bound.
        #expect(!library.isReadable)

        let documents = try #require(rows["Documents"])
        #expect(documents.isProtected && !documents.canOpen && documents.isReadable)
        #expect(documents.allocatedBytes == 300)

        let locked = try #require(rows["Locked"])
        #expect(locked.listingFailed && !locked.isReadable && !locked.canOpen)

        let partial = try #require(rows["Partial"])
        #expect(!partial.isReadable && !partial.listingFailed && partial.canOpen)

        let movies = try #require(rows["Movies"])
        #expect(movies.isReadable && !movies.canOpen)
        #expect(!(try #require(rows["Empty"])).canOpen)

        let current = try #require(browser.currentRow)
        #expect(current.id == 0 && current.name == "me" && current.path == "/Users/me" && current.share == 1)
        #expect(browser.breadcrumbs == [DiskBrowser.Crumb(id: 0, name: "me")])
    }

    @Test func sharesAreZeroInAnEmptyFolder() throws {
        let empty = Self.result(
            [
                DiskFolder(name: "/", parent: nil, children: [1]),
                DiskFolder(name: "a", parent: 0, children: [2]), DiskFolder(name: "b", parent: 1),
            ], root: "/")
        let browser = DiskBrowser(result: empty)
        #expect(browser.rows.map(\.share) == [0])
        #expect(browser.currentRow?.share == 0)
        // The volume root's name is "/", and its children's paths take no second slash.
        #expect(browser.breadcrumbs.map(\.name) == ["/"])
        #expect(browser.rows.first?.path == "/a")
    }

    @Test func shareNeverPassesOne() {
        // A child larger than its parent (a hard link counted where it was found first) is clamped.
        let odd = Self.result([
            DiskFolder(name: "/r", parent: nil, children: [1], allocatedBytes: 10),
            DiskFolder(name: "a", parent: 0, allocatedBytes: 20),
        ])
        #expect(DiskBrowser(result: odd).rows.map(\.share) == [1])
    }

    @Test func openAndGoFollowTheRules() {
        var browser = DiskBrowser(result: Self.home)
        // Not openable: protected, listing failed, no subfolders, not a child of the folder shown, out of range.
        for index in [3, 4, 2, 5, 7, -1, 99] {
            browser.open(index)
            #expect(browser.current == 0)
        }

        browser.open(1)
        #expect(browser.current == 1)
        #expect(browser.rows.map(\.name) == ["Caches", "Logs"])
        #expect(browser.rows.first?.path == "/Users/me/Library/Caches")
        #expect(browser.rows.first?.share == 400.0 / 500)
        #expect(browser.currentRow?.path == "/Users/me/Library")
        #expect(browser.breadcrumbs.map(\.name) == ["me", "Library"])

        // Only an ancestor on the breadcrumbs: not a sibling, a child, or the folder shown.
        for index in [6, 7, 1, 99] {
            browser.go(to: index)
            #expect(browser.current == 1)
        }
        browser.go(to: 0)
        #expect(browser.current == 0)
        #expect(browser.rows.first?.name == "Library")

        // A folder read only in part still opens.
        browser.open(6)
        #expect(browser.rows.map(\.name) == ["Kept"])
        #expect(browser.breadcrumbs.map(\.id) == [0, 6])
    }

    @Test func revealOpensAFolderOrSelectsItInItsParent() {
        var browser = DiskBrowser(result: Self.home)
        browser.select(2)
        _ = browser.reclaimableRequested()

        // Has subfolders: opened, nothing selected, and the last selection's read dropped.
        browser.reveal(1)
        #expect(browser.current == 1 && browser.selection == nil && browser.reclaimable == .none)

        // No subfolders, from another folder: its parent, with it selected.
        browser.reveal(2)
        #expect(browser.current == 0 && browser.selection == 2)
        browser.reveal(8)
        #expect(browser.current == 1 && browser.selection == 8)
        browser.reveal(9)
        #expect(browser.current == 6 && browser.selection == 9)
        #expect(browser.breadcrumbs.map(\.id) == [0, 6])

        // Protected or unreadable: selected, never opened.
        browser.reveal(3)
        #expect(browser.current == 0 && browser.selection == 3)
        browser.reveal(4)
        #expect(browser.current == 0 && browser.selection == 4)

        // The root shows itself; outside the tree, nothing changes.
        browser.reveal(1)
        browser.reveal(0)
        #expect(browser.current == 0 && browser.selection == nil)
        browser.select(2)
        for index in [-1, 99] {
            browser.reveal(index)
            #expect(browser.current == 0 && browser.selection == 2)
        }
    }

    @Test func rowsOfAFolderWhateverIsShown() {
        var browser = DiskBrowser(result: Self.home)
        browser.open(1)
        let top = browser.rows(of: 0, limit: 3)
        #expect(top.map(\.name) == ["Library", "Documents", "Movies"])
        let shares: [Double] = [500.0 / 1_500, 300.0 / 1_500, 300.0 / 1_500]
        #expect(top.map(\.share) == shares)
        #expect(top[0].canOpen && top[1].isProtected && !top[2].canOpen)
        #expect(browser.rows(of: 0, limit: 99).count == 6)
        #expect(browser.rows(of: 0, limit: 0).isEmpty)
        #expect(browser.rows(of: 99, limit: 5).isEmpty)
        #expect(browser.rows(of: 2, limit: 5).isEmpty)
        // Listing them doesn't move the browser.
        #expect(browser.current == 1 && browser.rows.map(\.name) == ["Caches", "Logs"])
    }

    /// A scan of the startup disk, `/`, 1,600 bytes:
    /// - Users 690: me 600 (Library 300 (Caches 200), Documents 150, Music 20, 130 of its own files), Shared 40,
    ///   guest 50 that couldn't be listed
    /// - private 260, System 250, Applications 220, opt 30, empty 0
    private static func startupDisk(home: (protected: Bool, failed: Bool) = (false, false)) -> DiskScanResult {
        result(
            [
                DiskFolder(name: "/", parent: nil, children: [1, 2, 3, 4, 5, 6], allocatedBytes: 1_600),
                DiskFolder(name: "Users", parent: 0, children: [7, 8, 9], allocatedBytes: 690),
                DiskFolder(name: "private", parent: 0, allocatedBytes: 260),
                DiskFolder(name: "System", parent: 0, allocatedBytes: 250),
                DiskFolder(name: "Applications", parent: 0, allocatedBytes: 220),
                DiskFolder(name: "opt", parent: 0, allocatedBytes: 30),
                DiskFolder(name: "empty", parent: 0),
                DiskFolder(
                    name: "me", parent: 1, children: home.protected || home.failed ? [] : [10, 11, 12],
                    allocatedBytes: 600, isReadable: !home.failed, isProtected: home.protected,
                    listingFailed: home.failed),
                DiskFolder(name: "Shared", parent: 1, allocatedBytes: 40),
                DiskFolder(name: "guest", parent: 1, allocatedBytes: 50, isReadable: false, listingFailed: true),
                DiskFolder(name: "Library", parent: 7, children: [13], allocatedBytes: 300),
                DiskFolder(name: "Documents", parent: 7, allocatedBytes: 150),
                DiskFolder(name: "Music", parent: 7, allocatedBytes: 20),
                DiskFolder(name: "Caches", parent: 10, allocatedBytes: 200),
            ], root: "/", volume: DiskVolumeSpace(totalBytes: 10_000, usedBytes: 2_000))
    }

    /// The popover's drawer lists the largest folders at the top of a disk scan with the path to the home folder
    /// opened: `Users` and the home folder give way to their subfolders, so the home folder's own folders sit beside
    /// the disk's.
    @Test func largestFoldersOpenThePathToTheHomeFolder() throws {
        let browser = DiskBrowser(result: Self.startupDisk(), home: "/Users/me")
        let top = browser.largestFolders(limit: 5)
        #expect(top.map(\.name) == ["Library", "private", "System", "Applications", "Documents"])
        #expect(
            top.map(\.path) == ["/Users/me/Library", "/private", "/System", "/Applications", "/Users/me/Documents"])
        // Shares are of the whole scan, and the rows are the tree's folders, with their flags.
        #expect(top.first?.share == 300.0 / 1_600)
        #expect(top.first?.canOpen == true && top[1].canOpen == false)
        // Past five: the other users' folders and Shared are there too (even one that couldn't be listed); never the
        // folders on the way.
        let all = browser.largestFolders(limit: 99).map(\.name)
        #expect(
            all == [
                "Library", "private", "System", "Applications", "Documents", "guest", "Shared", "opt", "Music", "empty",
            ])
        #expect(!all.contains("Users") && !all.contains("me"))
        #expect(browser.largestFolders(limit: 0).isEmpty)
        // It doesn't move the browser.
        #expect(browser.current == 0 && browser.rows.map(\.name).first == "Users")
    }

    /// A scan of the home folder itself, of another root, or one that didn't reach the home folder lists the root's
    /// own largest subfolders.
    @Test func largestFoldersAreTheRootsWhenTheHomeFolderIsntBelowIt() {
        let disk = ["Users", "private", "System", "Applications", "opt"]
        #expect(DiskBrowser(result: Self.startupDisk()).largestFolders(limit: 5).map(\.name) == disk)
        #expect(
            DiskBrowser(result: Self.startupDisk(), home: "/Users/nobody").largestFolders(limit: 5).map(\.name) == disk)
        #expect(
            DiskBrowser(result: Self.startupDisk(), home: "/Volumes/X/me").largestFolders(limit: 5).map(\.name) == disk)
        // The home folder couldn't be listed, or is protected: there's nothing to open, so the path stays.
        for home in [(true, false), (false, true)] {
            let browser = DiskBrowser(result: Self.startupDisk(home: home), home: "/Users/me")
            #expect(browser.largestFolders(limit: 5).map(\.name) == disk)
        }
        // A scan of the home folder: its own subfolders.
        let home = DiskBrowser(result: Self.home, home: "/Users/me")
        #expect(home.largestFolders(limit: 3).map(\.name) == ["Library", "Documents", "Movies"])
        // A root that ends in a slash, or doesn't: the same.
        let library = Self.result(
            [
                DiskFolder(name: "/Users/me/Library", parent: nil, children: [1], allocatedBytes: 10),
                DiskFolder(name: "Caches", parent: 0, allocatedBytes: 10),
            ], root: "/Users/me/Library")
        #expect(DiskBrowser(result: library, home: "/Users/me").largestFolders(limit: 5).map(\.name) == ["Caches"])
    }

    /// A row of the drawer two levels below the root opens the window there, with the breadcrumbs from the root.
    @Test func revealShowsAFolderDeepInTheTreeWithItsBreadcrumbs() throws {
        var browser = DiskBrowser(result: Self.startupDisk(), home: "/Users/me")
        let top = browser.largestFolders(limit: 5)
        let library = try #require(top.first)
        browser.reveal(library.id)
        #expect(browser.current == library.id && browser.selection == nil)
        #expect(browser.breadcrumbs.map(\.name) == ["/", "Users", "me", "Library"])
        #expect(browser.rows.map(\.name) == ["Caches"])
        // One without subfolders: its folder, with it selected.
        let documents = try #require(top.last)
        browser.reveal(documents.id)
        #expect(browser.breadcrumbs.map(\.name) == ["/", "Users", "me"])
        #expect(browser.selectedRow?.path == "/Users/me/Documents")
        // Back goes up the breadcrumbs as usual.
        browser.go(to: 1)
        #expect(browser.rows.map(\.name) == ["me", "guest", "Shared"])
    }

    @Test func selectionIsARowAndClearsWhenTheFolderChanges() {
        var browser = DiskBrowser(result: Self.home)
        browser.select(7)  // Not a row of the folder shown.
        #expect(browser.selection == nil && browser.selectedRow == nil)

        browser.select(2)
        #expect(browser.selection == 2 && browser.selectedRow?.name == "Movies")
        _ = browser.reclaimableRequested()

        browser.open(1)
        #expect(browser.selection == nil && browser.reclaimable == .none)

        browser.select(8)
        browser.go(to: 0)
        #expect(browser.selection == nil)

        // A folder that doesn't open keeps the selection.
        browser.select(2)
        browser.open(3)
        #expect(browser.selection == 2)
        browser.select(nil)
        #expect(browser.selection == nil)
    }

    @Test func reclaimableIsReadOnDemandAndIgnoresStaleReads() {
        var browser = DiskBrowser(result: Self.home)
        #expect(browser.reclaimableRequested() == nil)  // No selection.
        #expect(browser.reclaimable == .none)

        browser.select(1)
        #expect(browser.reclaimableRequested() == "/Users/me/Library")
        #expect(browser.reclaimable == .loading(1))

        // The selection moved before the read landed: the read is dropped.
        browser.select(2)
        #expect(browser.reclaimable == .none)
        browser.reclaimableRead(123, for: 1)
        #expect(browser.reclaimable == .none)

        // A read for another index than the pending one is dropped too.
        #expect(browser.reclaimableRequested() == "/Users/me/Movies")
        browser.reclaimableRead(999, for: 1)
        #expect(browser.reclaimable == .loading(2))
        browser.reclaimableRead(250, for: 2)
        #expect(browser.reclaimable == .value(2, 250))
        // A second read for a value already in isn't pending any more.
        browser.reclaimableRead(1, for: 2)
        #expect(browser.reclaimable == .value(2, 250))

        // A read that couldn't measure.
        browser.select(6)
        _ = browser.reclaimableRequested()
        browser.reclaimableRead(nil, for: 6)
        #expect(browser.reclaimable == .value(6, nil))

        // Selecting the same row again keeps what was read.
        browser.select(6)
        #expect(browser.reclaimable == .value(6, nil))

        // Going back to a row selected earlier: a read from before doesn't land.
        browser.select(1)
        _ = browser.reclaimableRequested()
        browser.select(2)
        browser.select(1)
        browser.reclaimableRead(5, for: 1)
        #expect(browser.reclaimable == .none)
    }

    @Test func nothingToReadForProtectedOrFailedRows() {
        var browser = DiskBrowser(result: Self.home)
        for index in [3, 4] {
            browser.select(index)
            #expect(browser.selection == index)
            #expect(browser.reclaimableRequested() == nil)
            #expect(browser.reclaimable == .none)
        }
    }

    @Test func aLongTailFoldsIntoSmallerItems() throws {
        // 250 children, sizes 250 down to 1; the last ten couldn't be listed (and are 0 B).
        let count = 250
        var folders = [DiskFolder(name: "/big", parent: nil, children: Array(1...count))]
        for index in 1...count {
            let failed = index > count - 10
            folders.append(
                DiskFolder(
                    name: String(format: "f%03d", index), parent: 0,
                    allocatedBytes: failed ? 0 : UInt64(count - index + 1),
                    files: 1, isReadable: !failed, listingFailed: failed))
        }
        folders[0].allocatedBytes = folders.dropFirst().reduce(0) { $0 + $1.allocatedBytes }
        folders[0].files = count
        let result = Self.result(folders, root: "/big")

        let browser = DiskBrowser(result: result)
        #expect(browser.rowLimit == DiskBrowser.defaultRowLimit)
        #expect(browser.rows.count == DiskBrowser.defaultRowLimit)
        #expect(browser.rows.first?.name == "f001" && browser.rows.last?.name == "f100")

        let smaller = try #require(browser.smallerItems)
        #expect(smaller.count == count - DiskBrowser.defaultRowLimit)
        // f101 to f240 hold 150 down to 11 bytes.
        let bytes = UInt64((11...150).reduce(0, +))
        #expect(smaller.allocatedBytes == bytes)
        #expect(smaller.share == Double(bytes) / Double(folders[0].allocatedBytes))
        #expect(smaller.files == count - DiskBrowser.defaultRowLimit)
        #expect(smaller.listingFailed == 10 && !smaller.isReadable)

        // A folded folder has no row, so it can't be selected.
        var selecting = browser
        selecting.select(200)
        #expect(selecting.selection == nil)

        // Revealed (a search hit, the popover's drawer), it's selected all the same, with its details.
        var revealed = browser
        revealed.open(1)
        revealed.reveal(200)
        #expect(revealed.current == 0 && revealed.selection == 200)
        #expect(!revealed.rows.contains { $0.id == 200 } && revealed.rows.count == DiskBrowser.defaultRowLimit)
        let folded = try #require(revealed.selectedRow)
        #expect(folded.id == 200 && folded.name == "f200" && folded.path == "/big/f200")
        #expect(folded.allocatedBytes == 51 && folded.share == 51.0 / Double(folders[0].allocatedBytes))
        #expect(revealed.reclaimableRequested() == "/big/f200" && revealed.reclaimable == .loading(200))
        // A row or nothing still selects as before; an index without a row is still ignored.
        revealed.select(5)
        #expect(revealed.selection == 5 && revealed.reclaimable == .none)
        revealed.select(201)
        #expect(revealed.selection == 5)
        revealed.select(nil)
        #expect(revealed.selection == nil)
        // One that couldn't be listed is selected, with nothing to read.
        revealed.reveal(count)
        #expect(revealed.selection == count && revealed.selectedRow?.listingFailed == true)
        #expect(revealed.reclaimableRequested() == nil)

        // A limit as large as the folder shows every row.
        let all = DiskBrowser(result: result, rowLimit: count)
        #expect(all.rows.count == count && all.smallerItems == nil)
        let tight = DiskBrowser(result: result, rowLimit: 0)
        #expect(tight.rowLimit == 1 && tight.rows.count == 1 && tight.smallerItems?.count == count - 1)
    }

    // MARK: Summary

    @Test func summaryCountsWhatWasntRead() {
        let summary = DiskScanSummary(
            Self.result(
                Self.home.tree.folders, refused: 541, failed: 1, iCloudFiles: 12, iCloudBytes: 12_000_000_000,
                iCloudFolders: 3))
        #expect(summary.refusedFolders == 541 && summary.failedReads == 1)
        #expect(summary.refusedText == "541 folders couldn’t be read")
        #expect(summary.failedText == "1 other item couldn’t be read")
        #expect(summary.iCloudText == "12.0 GB and 3 folders in iCloud only")
        #expect(summary.hiddenBytes == nil && summary.hiddenText == nil)
        #expect(summary.scannedAt == Self.start)
        #expect(summary.durationText == "4.2 s")

        let clean = DiskScanSummary(Self.home)
        #expect(clean.refusedText == nil && clean.failedText == nil && clean.iCloudText == nil)

        let one = DiskScanSummary(Self.result(Self.home.tree.folders, refused: 1, failed: 1_234, iCloudFolders: 1))
        #expect(one.refusedText == "1 folder couldn’t be read")
        #expect(one.failedText == "1,234 other items couldn’t be read")
        #expect(one.iCloudText == "1 folder in iCloud only")
        #expect(
            DiskScanSummary(Self.result(Self.home.tree.folders, iCloudFiles: 2, iCloudBytes: 1_500)).iCloudText
                == "1.5 KB in iCloud only")
    }

    @Test func aPartKeepsItsWholesUnit() {
        let whole: UInt64 = 7_200_000_000
        #expect(DiskFormat.steady(whole, of: whole) == "7.2 GB")
        #expect(DiskFormat.steady(942_000_000, of: whole) == "0.9 GB")
        #expect(DiskFormat.steady(0, of: whole) == "0.0 GB")
        #expect(DiskFormat.steady(23_000_000, of: whole) == "23 MB")
        #expect(DiskFormat.steady(23_000_000, of: whole, passing: true) == "0.0 GB")
        #expect(DiskFormat.steady(999_950_000, of: 999_950_000) == "1.0 GB")
        #expect(DiskFormat.steady(12, of: 900) == "12 B")
    }

    @Test func hiddenSpaceIsUsedMinusFoundClampedAtZero() {
        let folders = Self.home.tree.folders  // 1,500 bytes found.
        let hidden = DiskScanSummary(
            Self.result(folders, root: "/", volume: DiskVolumeSpace(totalBytes: 10_000, usedBytes: 18_401_500)))
        #expect(hidden.hiddenBytes == 18_400_000)
        #expect(hidden.hiddenText == "18.4 MB")
        let none = DiskScanSummary(
            Self.result(folders, root: "/", volume: DiskVolumeSpace(totalBytes: 10_000, usedBytes: 1_000)))
        #expect(none.hiddenBytes == 0)
        // The same figure as `whole disk analyze`.
        let result = Self.result(folders, root: "/", volume: DiskVolumeSpace(totalBytes: 10_000, usedBytes: 9_000))
        #expect(DiskScanSummary(result).hiddenBytes == DiskAnalysis(result, depth: 1).volume?.hiddenBytes)
    }

    /// In the window, against the bar's used space (purgeable apart): the bar's Hidden part, whatever the volume's
    /// used space with purgeable in says.
    @Test func theWindowsHiddenSpaceIsTheBarsHiddenPart() {
        let folders = Self.home.tree.folders  // 1,500 bytes found.
        let result = Self.result(folders, root: "/", volume: DiskVolumeSpace(totalBytes: 100_000, usedBytes: 50_000))
        let totals = DiskBrowser(result: result).categories.rootTotals
        let bar = { (used: UInt64) in DiskUsedBreakdown(totals, usedBytes: used, wholeDisk: true) }
        // 40,000 of the 50,000 used are purgeable: the bar's used space is 10,000.
        #expect(DiskScanSummary(result).hiddenBytes == 48_500)
        #expect(DiskScanSummary(result).matching(bar(10_000)).hiddenBytes == 8_500)
        #expect(DiskScanSummary(result).matching(bar(1_000)).hiddenBytes == 0)
        #expect(DiskScanSummary(result).matching(nil).hiddenBytes == 48_500)
        // The rest of a folder's scan wasn't scanned, not hidden; and it has no volume figures.
        let folder = DiskUsedBreakdown(totals, usedBytes: 10_000, wholeDisk: false)
        #expect(DiskScanSummary(result).matching(folder).hiddenBytes == 48_500)
        #expect(DiskScanSummary(Self.result(folders)).matching(bar(10_000)).hiddenBytes == nil)
    }

    @Test func formatsBytesCountsAndDurations() {
        #expect(DiskFormat.bytes(0) == "0 B")
        #expect(DiskFormat.bytes(999) == "999 B")
        #expect(DiskFormat.bytes(1_000) == "1.0 KB")
        #expect(DiskFormat.bytes(412_345_678_901) == "412.3 GB")
        #expect(DiskFormat.bytes(2_500_000_000_000) == "2.5 TB")
        // Rounding up to a thousand moves to the next unit.
        #expect(DiskFormat.bytes(999_949) == "999.9 KB")
        #expect(DiskFormat.bytes(999_950) == "1.0 MB")
        #expect(DiskFormat.bytes(999_950_000_000) == "1.0 TB")
        #expect(DiskFormat.share(of: 401_200_000_000, part: 85_900_000_000, suffix: "used") == "of 401.2 GB used")
        #expect(DiskFormat.share(of: 494_000_000_000, part: 87_300_000_000) == "of 494.0 GB")
        // A part that reads as its whole drops the denominator.
        #expect(DiskFormat.share(of: 204_120_000_000, part: 204_080_000_000, suffix: "used") == nil)
        #expect(DiskFormat.count(1_234_567) == "1,234,567")
        #expect(DiskFormat.count(-1_000) == "-1,000")
        #expect(DiskFormat.count(1, "folder", "folders") == "1 folder")
        #expect(DiskFormat.count(0, "folder", "folders") == "0 folders")
        #expect(DiskFormat.duration(.milliseconds(4_249)) == "4.2 s")
        #expect(DiskFormat.duration(.milliseconds(42_400)) == "42 s")
        #expect(DiskFormat.duration(.seconds(185)) == "3 min 5 s")
    }

    private static let ages: [(TimeInterval, String)] = [
        (0, "just now"), (59.9, "just now"), (60, "1 min ago"), (119, "1 min ago"), (3_599, "59 min ago"),
        (3_600, "1 h ago"), (10_799, "2 h ago"), (86_399, "23 h ago"), (86_400, "1 day ago"),
        (172_799, "1 day ago"), (172_800, "2 days ago"), (3_456_000, "40 days ago"), (1e300, "11574074 days ago"),
        // The clock went back, or no time at all.
        (-3_600, "just now"), (TimeInterval.nan, "just now"), (-TimeInterval.infinity, "just now"),
    ]

    @Test(arguments: ages)
    func formatsAgesRoundedDown(seconds: TimeInterval, text: String) {
        #expect(DiskFormat.age(seconds: seconds) == text)
    }

    @Test func formatsAnAgeBetweenTwoDates() {
        #expect(DiskFormat.age(of: Self.start, now: Self.start.addingTimeInterval(2 * 3_600 + 90)) == "2 h ago")
        #expect(DiskFormat.age(of: Self.start.addingTimeInterval(30), now: Self.start) == "just now")
    }

    /// The folder's own files, outside its subfolders, so the list adds up to the folder's size.
    @Test func filesHereFillTheGap() throws {
        var browser = DiskBrowser(result: Self.home)
        let here = try #require(browser.filesHere)
        #expect(here.allocatedBytes == 290)  // 1,500 − (500 + 300 + 300 + 0 + 10 + 100)
        #expect(here.files == 7)  // 40 − 33
        #expect(abs(here.share - 290.0 / 1_500) < 1e-9)
        browser.open(1)  // Library: 500 − (400 + 50)
        #expect(browser.filesHere == DiskBrowser.FilesHere(allocatedBytes: 50, files: 6, share: 0.1, category: .other))
    }

    /// A result can be built by hand, with the folder count taken from the tree.
    @Test func buildsAResultByHand() {
        let tree = DiskTree(folders: [DiskFolder(name: "/x", parent: nil, allocatedBytes: 5)])
        let result = DiskScanResult(root: "/x", tree: tree, scannedAt: Self.start, duration: .seconds(1))
        #expect(result.folders == 1 && result.allocatedBytes == 5 && result.volume == nil)
    }

    @Test func theFootersStatusIsOneShortLineWithItsDetails() {
        let clean = DiskScanSummary(Self.home)
        #expect(clean.status == nil && clean.detailLines.isEmpty)
        let refused = DiskScanSummary(
            Self.result(Self.home.tree.folders, refused: 541, failed: 3, iCloudFiles: 2, iCloudBytes: 1_500))
        #expect(refused.status == "Some folders couldn’t be read")
        #expect(
            refused.detailLines == [
                "541 folders couldn’t be read", "3 other items couldn’t be read", "1.5 KB in iCloud only",
            ])
        let iCloud = DiskScanSummary(Self.result(Self.home.tree.folders, iCloudFolders: 2))
        #expect(iCloud.status == "Some items are in iCloud only")
        let hidden = DiskScanSummary(
            Self.result(Self.home.tree.folders, volume: DiskVolumeSpace(totalBytes: 10_000, usedBytes: 3_500)))
        #expect(hidden.status == "Some space is hidden from the scan")
        #expect(hidden.detailLines == ["2.0 KB hidden: snapshots, other volumes, unreadable"])
        // A disk scan that found all of it says nothing.
        let found = DiskScanSummary(
            Self.result(Self.home.tree.folders, volume: DiskVolumeSpace(totalBytes: 10_000, usedBytes: 1_000)))
        #expect(found.status == nil)
    }
}
