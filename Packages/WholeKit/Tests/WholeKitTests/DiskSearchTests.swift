import Foundation
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct DiskSearchTests {
    @Test func fuzzy() {
        #expect(SearchTerms("xocde").matches("Xcode.app"))
        #expect(SearchTerms("drvd").matches("DerivedData"))
        #expect(SearchTerms("cafe  test").matches("Test Café"))
        #expect(!SearchTerms("aa").matches("Activity Bar"))
        #expect(!SearchTerms("disk folders").matches("Disk only"))
    }

    @Test func filterKeepsMixedAncestorsAndSunburstInSync() async throws {
        let folders: [DiskFolder] = [
            .init(name: "/", parent: nil, children: [1, 2], allocatedBytes: 120, files: 3),
            .init(name: "Users", parent: 0, children: [3], allocatedBytes: 100, files: 2),
            .init(name: "Applications", parent: 0, allocatedBytes: 20, files: 1),
            .init(name: "a", parent: 1, children: [4, 5], allocatedBytes: 100, files: 2),
            .init(name: "Documents", parent: 3, allocatedBytes: 40, files: 1),
            .init(name: "Music", parent: 3, allocatedBytes: 60, files: 1),
        ]
        let scan = DiskScanResult(root: "/", tree: .init(folders: folders), scannedAt: .now, duration: .zero)
        let browser = DiskBrowser(result: scan, rowLimit: 1, home: "/Users/a")
        let docs = try await browser.filtered(by: .documents)
        #expect(docs.result.allocatedBytes == 40)
        #expect(docs.result.files == 1)
        #expect(docs.categories.rootTotals[.documents] == 40)
        #expect(docs.rows.map(\.name) == ["Documents"])
        #expect(docs.rows.first?.path == "/Users/a/Documents")
        let chart = await DiskSunburst.make(docs)
        #expect(chart.ring(1).map(\.bytes) == [40])
        let empty = try await browser.results(for: .init(category: .media, text: "documents"))
        #expect(empty.hits.isEmpty)
        let apps = try await browser.filtered(by: .apps)
        #expect(apps.result.allocatedBytes == 20)
        #expect(browser.result == scan)
    }

    @Test func revealSelectsAMatchFoldedPastACategorysRows() async throws {
        // `/Users/a/Documents` holds 520 leaf folders, 520 down to 1 bytes: a category shows 500 rows.
        let count = 520
        var folders: [DiskFolder] = [
            .init(name: "/", parent: nil, children: [1], files: 0),
            .init(name: "Users", parent: 0, children: [2]),
            .init(name: "a", parent: 1, children: [3]),
            .init(name: "Documents", parent: 2, children: Array(4..<(4 + count))),
        ]
        for n in 1...count {
            folders.append(
                .init(name: String(format: "d%03d", n), parent: 3, allocatedBytes: UInt64(count - n + 1), files: 1))
        }
        let bytes = UInt64((1...count).reduce(0, +))
        for i in 0...3 {
            folders[i].allocatedBytes = bytes
            folders[i].files = count
        }
        let scan = DiskScanResult(root: "/", tree: .init(folders: folders), scannedAt: .now, duration: .zero)
        var docs = try await DiskBrowser(result: scan, home: "/Users/a").filtered(by: .documents)
        let tree = docs.result.tree
        let documents = try #require(tree.index(of: "Users/a/Documents"))
        let small = try #require(tree.index(of: "Users/a/Documents/d510"))
        #expect(docs.current == documents && docs.rows.count == 500 && docs.smallerItems?.count == count - 500)
        #expect(!docs.rows.contains { $0.id == small })

        docs.reveal(small)
        #expect(docs.current == documents && docs.selection == small)
        #expect(docs.selectedRow?.path == "/Users/a/Documents/d510" && docs.selectedRow?.allocatedBytes == 11)
    }

    @Test func fileMatchesStayInMemory() async throws {
        let dir = TempDir()
        let folder = URL(filePath: dir.path).appending(path: "Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8192).write(to: folder.appending(path: "Résumé.pdf"))
        try Data(repeating: 2, count: 8192).write(to: folder.appending(path: "other.txt"))
        var options = DiskScanner.Options(workers: 1)
        options.indexFileNames = true
        let scan = try await DiskScanner(options: options).scan(root: dir.path)
        let browser = DiskBrowser(result: scan, home: scan.root)
        let matches = try await browser.results(for: .init(category: .documents, text: "resume"))
        #expect(matches.hits.map(\.name) == ["Résumé.pdf"])
        #expect(matches.hits.first?.parent == scan.root + "/Documents")
        #expect(matches.hits.first?.isFolder == false)
        #expect(scan.files == 2)
        let saved = try DiskScanStore.encodeTreeOnly(.init(result: scan, volume: nil))
        #expect(try !DiskScanStore.decode(saved).result.hasFileNames)
    }

    @Test func hardLinksKeepBothSearchNamesButCountOnce() async throws {
        let dir = TempDir()
        let file = URL(filePath: dir.path).appending(path: "alias-a")
        try Data(repeating: 1, count: 8192).write(to: file)
        try FileManager.default.linkItem(at: file, to: URL(filePath: dir.path).appending(path: "alias-b"))
        var options = DiskScanner.Options(workers: 2)
        options.indexFileNames = true
        let scan = try await DiskScanner(options: options).scan(root: dir.path)
        let browser = DiskBrowser(result: scan, home: scan.root)
        let matches = try await browser.results(for: .init(category: nil, text: "alias"))
        // The one read first has the bytes, and either can be.
        #expect(Set(matches.hits.map(\.name)) == ["alias-a", "alias-b"])
        #expect(scan.files == 1)
        #expect(scan.hardLinkDuplicates == 1)
        // Together they take what their folder does.
        #expect(matches.hits.compactMap(\.bytes).reduce(0, +) == scan.allocatedBytes)
        #expect(matches.hits.filter(\.isExtraLink).map(\.bytes) == [0])
    }

    @Test func aFolderOfLinksCountedElsewhereOpens() async throws {
        let dir = TempDir()
        let root = URL(filePath: dir.path)
        for name in ["store", "links"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        try Data(repeating: 1, count: 8192).write(to: root.appending(path: "store/a"))
        try FileManager.default.linkItem(at: root.appending(path: "store/a"), to: root.appending(path: "links/a"))
        var options = DiskScanner.Options(workers: 1)
        options.indexFileNames = true
        let browser = DiskBrowser(result: try await DiskScanner(options: options).scan(root: dir.path), home: "/")
        for name in ["store", "links"] {
            let hit = try #require(try await browser.results(for: .init(category: nil, text: name)).hits.first)
            #expect(hit.opens)
            let inside = try #require(try await browser.contents(of: hit, category: nil))
            #expect(inside.hits.map(\.name) == ["a"])
            #expect(inside.hits.first?.bytes == hit.bytes)
        }
    }

    @Test func whatNoNameAccountsForStaysInTheFolder() async throws {
        let tree = DiskTree(folders: [
            .init(name: "/", parent: nil, children: [1], allocatedBytes: 100, files: 3),
            .init(name: "hit", parent: 0, allocatedBytes: 100, files: 3),
        ])
        var names = DiskFileNames()
        names.append(parent: 1, bytes: 60, name: "a")
        names.append(parent: 1, bytes: 30, name: "b")
        names.append(parent: 1, bytes: DiskFileNames.countedElsewhere, name: "link")
        var scan = DiskScanResult(root: "/", tree: tree, scannedAt: .now, duration: .zero)
        scan.fileNames = [names]
        let browser = DiskBrowser(result: scan, home: "/Users/a")
        let hit = try #require(try await browser.results(for: .init(category: nil, text: "hit")).hits.first)
        let inside = try #require(try await browser.contents(of: hit, category: nil))
        #expect(inside.hits.map(\.name) == ["a", "b", "link"])
        #expect(inside.unnamedBytes == 10)
        #expect(inside.unnamedFiles == 1)
    }

    @Test func aFolderOverAnUnreadableOneIsPartlyRead() async throws {
        let tree = DiskTree(folders: [
            .init(name: "/", parent: nil, children: [1]),
            .init(name: "hit", parent: 0, children: [2], allocatedBytes: 20, files: 1),
            .init(name: "hit-locked", parent: 1, isReadable: false, listingFailed: true),
        ])
        let scan = DiskScanResult(root: "/", tree: tree, scannedAt: .now, duration: .zero)
        let hits = try await DiskBrowser(result: scan, home: "/Users/a")
            .results(for: .init(category: nil, text: "hit")).hits
        #expect(hits.map(\.isReadable) == [false, false])
        #expect(hits.map(\.files) == [1, nil])
    }

    @Test func flatResultsIncludeOnlyMatchingNames() async throws {
        let dir = TempDir()
        let folder = URL(filePath: dir.path).appending(path: "Images")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8192).write(to: folder.appending(path: "image.jpg"))
        try Data(repeating: 1, count: 4096).write(to: folder.appending(path: "photo.jpg"))
        var options = DiskScanner.Options(workers: 2)
        options.indexFileNames = true
        let scan = try await DiskScanner(options: options).scan(root: dir.path)
        let browser = DiskBrowser(result: scan, home: scan.root)
        let filtered = try await browser.results(for: .init(category: nil, text: "image"))
        #expect(filtered.total == 2)
        #expect(filtered.hits.map(\.name) == ["Images", "image.jpg"])
        #expect(filtered.hits.map(\.isFolder) == [true, false])
        #expect(filtered.hits.map(\.opens) == [true, false])  // A folder of files whose names are known.
        #expect(filtered.hits.map(\.files) == [2, nil])
        #expect(filtered.hits.last?.path == scan.root + "/Images/image.jpg")
        let contents = try await browser.contents(of: filtered.hits[0], category: nil)
        #expect(contents?.hits.map(\.name).sorted() == ["image.jpg", "photo.jpg"])
        #expect(contents?.hits.allSatisfy { $0.mix.total == $0.bytes } == true)
        #expect(try await browser.contents(of: filtered.hits[1], category: nil) == nil)
    }

    @Test func mixedParentMatchesWithCategoryAndOnlyCountsItsShare() async throws {
        let tree = DiskTree(folders: [
            .init(name: "/", parent: nil, children: [1], allocatedBytes: 120),
            .init(name: "Users", parent: 0, children: [2], allocatedBytes: 120),
            .init(name: "paolo", parent: 1, children: [3, 4], allocatedBytes: 120),
            .init(name: "Developer", parent: 2, children: [5], allocatedBytes: 80),
            .init(name: "Music", parent: 2, allocatedBytes: 40),
            .init(name: "a", parent: 3, allocatedBytes: 20),
        ])
        let scan = DiskScanResult(root: "/", tree: tree, scannedAt: .now, duration: .zero)
        let browser = DiskBrowser(result: scan, home: "/Users/paolo")
        let home = try await browser.results(for: .init(category: .developer, text: "paol"))
        #expect(home.hits.map(\.path) == ["/Users/paolo"])
        #expect(home.hits.first?.bytes == 80)
        #expect(home.hits.first?.mix.total == 80)
        let all = try await browser.results(for: .init(category: nil, text: "paol"))
        #expect(all.hits.first?.mix[.developer] == 80)
        #expect(all.hits.first?.mix.total == 120)
        let contents = try await browser.contents(of: home.hits[0], category: .developer)
        #expect(contents?.hits.map(\.name) == ["Developer"])
        #expect(home.hits.first?.opens == true)
        // Music has nothing to browse, and without file names neither has "a".
        #expect(all.hits.first?.opens == true)
        let children = try await browser.contents(of: all.hits[0], category: nil)
        #expect(children?.hits.map(\.opens) == [true, false])
        #expect(try await browser.results(for: .init(category: .media, text: "Developer")).hits.isEmpty)
        let developer = try #require(contents?.hits.first)
        let nested = try await browser.contents(of: developer, category: nil)
        #expect(nested?.hits.map(\.name) == ["a"])
        #expect(nested?.unnamedBytes == 60)
        #expect(nested?.unnamedMix[.developer] == 60)
        #expect(nested?.hits.map(\.opens) == [false])
        let one = try await browser.results(for: .init(category: .developer, text: "a"), limit: 1)
        #expect(one.total == 2)
        #expect(one.hits.first?.name == "a")
    }

    @Test func unreadableFoldersDoNotBreakSizeTies() async throws {
        let tree = DiskTree(folders: [
            .init(name: "/", parent: nil, children: [1, 2, 3]),
            .init(name: "hit-z", parent: 0),
            .init(name: "hit-b", parent: 0, isReadable: false, listingFailed: true),
            .init(name: "hit-a", parent: 0),
        ])
        let scan = DiskScanResult(root: "/", tree: tree, scannedAt: .now, duration: .zero)
        let browser = DiskBrowser(result: scan, home: "/Users/a")
        let matches = try await browser.results(for: .init(category: nil, text: "hit"))
        #expect(matches.hits.map(\.name) == ["hit-a", "hit-b", "hit-z"])
        #expect(matches.hits.map(\.bytes) == [0, nil, 0])
    }

    @Test func contentsDistinguishUnavailableFromEmptyAndLimitLargeFolders() async throws {
        let tree = DiskTree(folders: [
            .init(name: "/", parent: nil, children: [1, 2, 3, 6]),
            .init(name: "hit-locked", parent: 0, isProtected: true),
            .init(name: "hit-empty", parent: 0),
            .init(name: "hit-parent", parent: 0, children: [4, 5], allocatedBytes: 120),
            .init(name: "small", parent: 3, allocatedBytes: 20),
            .init(name: "big", parent: 3, allocatedBytes: 100),
            .init(name: "hit-unread", parent: 0, isReadable: false, listingFailed: true),
        ])
        let scan = DiskScanResult(root: "/", tree: tree, scannedAt: .now, duration: .zero)
        let browser = DiskBrowser(result: scan, home: "/Users/a")
        let matches = try await browser.results(for: .init(category: nil, text: "hit"))
        let locked = try #require(matches.hits.first { $0.name == "hit-locked" })
        let empty = try #require(matches.hits.first { $0.name == "hit-empty" })
        let parent = try #require(matches.hits.first { $0.name == "hit-parent" })
        #expect(matches.hits.filter(\.opens).map(\.name) == ["hit-parent"])
        #expect(locked.isProtected)
        #expect(try await browser.contents(of: locked, category: nil) == nil)
        #expect(try await browser.contents(of: empty, category: nil)?.total == 0)
        let unread = try #require(matches.hits.first { $0.name == "hit-unread" })
        #expect(try await browser.contents(of: unread, category: nil) == nil)
        // A result of another scan, where its index is another folder's.
        let other = DiskTree(
            folders: [.init(name: "/", parent: nil, children: [1, 2, 3])]
                + ["a", "b", "c"].map { .init(name: $0, parent: 0) })
        let next = DiskBrowser(
            result: .init(root: "/", tree: other, scannedAt: .now, duration: .zero), home: "/Users/a")
        #expect(try await next.contents(of: parent, category: nil) == nil)
        let column = try await browser.contents(of: parent, category: nil, limit: 1)
        #expect(column?.total == 2)
        #expect(column?.hits.map(\.name) == ["big"])
        #expect(column?.largestBytes == 100)
    }

    @Test func compressedBlocksAndTail() throws {
        var index = DiskFileNames()
        for i in 0..<12000 {
            "leaf-\(i).txt".withCString { index.append(parent: i, bytes: UInt64(i), name: $0) }
        }
        var count = 0
        try index.visit { parent, bytes, name in
            if count == 0 || count == 11999 {
                #expect(parent == count)
                #expect(bytes == UInt64(count))
                #expect(String(decoding: name, as: UTF8.self) == "leaf-\(count).txt")
            }
            count += 1
        }
        #expect(count == 12000)
        for id in [0, 11999, 12000] {
            var parents: [Int] = []
            try index.visit(in: id) { parent, _, _ in parents.append(parent) }
            #expect(parents == (id < 12000 ? [id] : []))
        }
    }
}
