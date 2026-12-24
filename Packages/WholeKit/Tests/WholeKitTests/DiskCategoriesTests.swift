import Foundation
import Testing

@testable import WholeKit

/// Disk space by category: the path rules (`DiskCategoryRules`), each folder's mix (`DiskCategoryMap`), the bar's
/// breakdown (`DiskUsedBreakdown`), and where they show (`DiskBrowser`, `DiskAnalysis`).
@Suite struct DiskCategoriesTests {
    private static let rules = DiskCategoryRules(home: "/Users/me")

    // MARK: Rules

    @Test(arguments: [
        ("/Users/me", DiskCategory.other),
        ("/Users/me/Library", .system),
        ("/Users/me/Library/Application Support/Foo", .apps),
        ("/Users/me/Library/Preferences", .system),
        ("/Users/me/Library/Developer", .developer),
        ("/Users/me/Library/Developer/Xcode/DerivedData", .developer),
        ("/Users/me/Library/Caches/Homebrew", .developer),
        ("/Users/me/Library/Caches/com.apple.Safari", .apps),
        ("/Users/me/Library/Mobile Documents", .documents),
        ("/Users/me/Library/CloudStorage/Dropbox", .documents),
        ("/Users/me/Library/Containers/com.docker.docker", .developer),
        ("/Users/me/Library/Containers/com.apple.mail", .apps),
        ("/Users/me/Documents/Projects", .documents),
        ("/Users/me/Desktop", .documents),
        ("/Users/me/Downloads", .documents),
        ("/Users/me/Pictures/Photos Library.photoslibrary", .media),
        ("/Users/me/Movies", .media),
        ("/Users/me/Music", .media),
        ("/Users/me/.npm", .developer),
        ("/Users/me/.cargo/registry", .developer),
        ("/Users/me/.Trash", .other),
        ("/Users/me/Developer/whole", .developer),
        ("/Users/me/Applications/Chrome Apps.localized", .apps),
        ("/Users/me/Projects", .other),
        ("/Applications", .apps),
        ("/Applications/Xcode.app", .apps),
        ("/System/Library", .system),
        ("/Library/Developer/CommandLineTools", .developer),
        ("/Library/Caches", .apps),
        ("/Library/Preferences", .system),
        ("/opt/homebrew", .developer),
        ("/usr/local/bin", .developer),
        ("/usr/bin", .system),
        ("/private/var", .system),
        ("/private/var/db", .system),
        ("/Users/Shared", .other),
        ("/Users/someone/Documents", .other),
        ("/", .other),
    ])
    func aPathTakesTheMostSpecificRule(path: String, expected: DiskCategory) {
        #expect(Self.rules.category(of: path) == expected)
    }

    @Test(arguments: [
        ("/Users/me/Downloads/Tool.app", DiskCategory.apps),
        ("/Users/me/Downloads/Tool.APP/Contents", .apps),
        ("/Users/me/Projects/Thing.app", .apps),
        // Built by Xcode, kept by the system or a library: they stay where they are.
        ("/Users/me/Library/Developer/Xcode/DerivedData/W/Build/Products/Debug/W.app", .developer),
        ("/Users/me/Library/Application Support/Foo/Helper.app", .apps),
        ("/Users/me/Library/Preferences/Helper.app", .system),
        ("/Users/me/Pictures/Slides.app", .media),
        ("/Users/me/Downloads/.app", .documents),
    ])
    func anAppBundleIsAppsOnlyWhereNothingMoreSpecificSaysOtherwise(path: String, expected: DiskCategory) {
        #expect(Self.rules.category(of: path) == expected)
    }

    @Test func namesAreComparedIgnoringCaseAndTheDataVolumeSpelling() {
        #expect(Self.rules.category(of: "/users/ME/library/DEVELOPER") == .developer)
        #expect(Self.rules.category(of: "/System/Volumes/Data/Users/me/Documents") == .documents)
        #expect(Self.rules.category(of: "/Users/me/Library/") == .system)
    }

    /// Most of `~/Library` and part of `/Library` and `/private` is the apps' data, not macOS's: their support files,
    /// containers, caches, saved state and web data, their mail and messages, and their per-user caches and temporary
    /// files. iPhone and iPad backups are documents; temporary files are Other.
    @Test(arguments: [
        ("/Users/me/Library/Application Support", DiskCategory.apps),
        ("/Users/me/Library/Application Support/Code/User", .apps),
        ("/Users/me/Library/Containers", .apps),
        ("/Users/me/Library/Group Containers/group.com.apple.notes", .apps),
        ("/Users/me/Library/Caches", .apps),
        ("/Users/me/Library/Saved Application State/com.apple.Terminal.savedState", .apps),
        ("/Users/me/Library/WebKit/com.apple.Safari", .apps),
        ("/Users/me/Library/HTTPStorages/com.apple.Safari", .apps),
        ("/Users/me/Library/Mail/V10", .apps),
        ("/Users/me/Library/Messages/Attachments", .apps),
        ("/Library/Application Support/Apple", .apps),
        ("/Library/Caches/com.apple.iconservices.store", .apps),
        ("/private/var/folders/xy/abc123/C", .apps),
        ("/Users/me/Library/Application Support/MobileSync", .documents),
        ("/Users/me/Library/Application Support/MobileSync/Backup/00008110", .documents),
        ("/private/tmp", .other),
        ("/private/tmp/swift-build", .other),
        ("/private/var/tmp", .other),
        ("/private/var/log", .system),
        ("/Users/me/Library", .system),
        ("/Users/me/Library/Logs", .system),
        ("/Library", .system),
        ("/System/Library/Caches", .system),
    ])
    func appDataIsAppsNotSystem(path: String, expected: DiskCategory) {
        #expect(Self.rules.category(of: path) == expected)
    }

    /// The Developer rules inside the apps' folders are more specific, so they still win.
    @Test(arguments: [
        "/Users/me/Library/Caches/Homebrew",
        "/Users/me/Library/Caches/com.apple.dt.Xcode",
        "/Users/me/Library/Caches/org.swift.swiftpm/repositories",
        "/Users/me/Library/Containers/com.docker.docker/Data",
        "/Users/me/Library/Group Containers/group.com.docker",
        "/Users/me/Library/Application Support/JetBrains/IntelliJIdea",
        "/Users/me/Library/pnpm/store",
        "/Users/me/Library/Developer/CoreSimulator",
        "/Library/Developer/CommandLineTools",
    ])
    func developerRulesStillWinInsideTheAppsFolders(path: String) {
        #expect(Self.rules.category(of: path) == .developer)
    }

    /// A startup-disk scan's `/System/Volumes/Data` spelling reaches the same rules, and so does `/tmp`'s and `/var`'s
    /// (links into `/private`) when a path is given that way.
    @Test func theNewRulesTakeTheDataVolumeAndLinkSpellings() {
        #expect(Self.rules.category(of: "/System/Volumes/Data/private/var/folders/xy") == .apps)
        #expect(Self.rules.category(of: "/System/Volumes/Data/private/tmp") == .other)
        #expect(Self.rules.category(of: "/System/Volumes/Data/Library/Caches") == .apps)
        #expect(Self.rules.category(of: "/System/Volumes/Data/Users/me/Library/Application Support/Foo") == .apps)
        #expect(Self.rules.category(of: "/System/Volumes/Data/Users/me/Library/Caches/Homebrew") == .developer)
        #expect(
            Self.rules.category(of: "/System/Volumes/Data/Users/me/Library/Application Support/MobileSync")
                == .documents)
        #expect(Self.rules.category(of: "/var/folders/xy") == .apps)
        #expect(Self.rules.category(of: "/tmp") == .other)
        #expect(Self.rules.category(of: "/var/tmp") == .other)
        #expect(Self.rules.category(of: "/var/db") == .system)
    }

    @Test func withoutAHomeOnlyTheRulesFromTheRootApply() {
        let rules = DiskCategoryRules(home: nil)
        #expect(rules.category(of: "/Users/me/Documents") == .other)
        #expect(rules.category(of: "/Applications") == .apps)
        #expect(rules.category(of: "/System") == .system)
    }

    @Test func rulesCanBeGivenByHand() {
        let rules = DiskCategoryRules(home: "/h", rules: [.init("~/Work", .developer), .init("/data", .media)])
        #expect(rules.category(of: "/h/Work/x") == .developer)
        #expect(rules.category(of: "/data") == .media)
        #expect(rules.category(of: "/h/Library") == .other)
        // A rule for the root is where every path starts.
        let root = DiskCategoryRules(home: "/h", rules: [.init("/", .system), .init("/data", .media)])
        #expect(root.category(of: "/x") == .system && root.category(of: "/data/y") == .media)
        let tree = DiskTree(folders: [DiskFolder(name: "/", parent: nil, allocatedBytes: 5)])
        #expect(DiskCategoryMap(tree: tree, root: "/", rules: root).category(of: 0) == .system)
    }

    // MARK: A tree's mix

    /// `/Users/me`, by its folders' own bytes (a folder's size adds its subfolders'):
    /// - Library 100 (Developer 400 (Xcode 300), Caches 50 (Homebrew 200))
    /// - Documents 150 (Tool.app 30)
    /// - .npm 70; Projects 25
    private static func homeTree() -> DiskTree {
        func folder(_ name: String, _ parent: Int?, _ children: [Int], _ bytes: UInt64) -> DiskFolder {
            DiskFolder(name: name, parent: parent, children: children, allocatedBytes: bytes)
        }
        return DiskTree(folders: [
            folder("/Users/me", nil, [1, 2, 3, 4], 1_325),
            folder("Library", 0, [5, 6], 1_050),
            folder("Documents", 0, [9], 180),
            folder(".npm", 0, [], 70),
            folder("Projects", 0, [], 25),
            folder("Developer", 1, [7], 700),
            folder("Caches", 1, [8], 250),
            folder("Xcode", 5, [], 300),
            folder("Homebrew", 6, [], 200),
            folder("Tool.app", 2, [], 30),
        ])
    }

    @Test func eachFolderHasItsCategory() {
        let map = DiskCategoryMap(tree: Self.homeTree(), root: "/Users/me", rules: Self.rules)
        let expected: [DiskCategory] = [
            .other, .system, .documents, .developer, .other, .developer, .apps, .developer, .developer, .apps,
        ]
        #expect((0..<10).map(map.category(of:)) == expected)
    }

    @Test func aFolderMixesItsOwnBytesWithItsSubfolders() {
        let map = DiskCategoryMap(tree: Self.homeTree(), root: "/Users/me", rules: Self.rules)
        // Library: its own 100 is System and Caches' own 50 Apps; Developer and Homebrew are Developer.
        let library = map.totals(of: 1)
        #expect(library[.system] == 100 && library[.apps] == 50 && library[.developer] == 900)
        #expect(library.total == 1_050)
        #expect(library.largestFirst == [.init(.developer, 900), .init(.system, 100), .init(.apps, 50)])
        // A folder all of one category is just its size.
        #expect(map.totals(of: 5) == DiskCategoryTotals(.developer, 700))
        #expect(map.totals(of: 3) == DiskCategoryTotals(.developer, 70))
        let documents = map.totals(of: 2)
        #expect(documents[.documents] == 150 && documents[.apps] == 30)
        // The root adds up to its size, every category accounted for.
        let root = map.rootTotals
        #expect(root.total == 1_325)
        #expect(root[.developer] == 970 && root[.system] == 100 && root[.documents] == 150)
        #expect(root[.apps] == 80 && root[.other] == 25)
    }

    @Test func aScanRootInsideARuleStartsInItsCategory() {
        let tree = DiskTree(folders: [
            DiskFolder(name: "/Users/me/Library", parent: nil, children: [1, 2], allocatedBytes: 60),
            DiskFolder(name: "Developer", parent: 0, allocatedBytes: 40),
            DiskFolder(name: "Logs", parent: 0, allocatedBytes: 15),
        ])
        let map = DiskCategoryMap(tree: tree, root: "/Users/me/Library", rules: Self.rules)
        #expect(map.category(of: 0) == .system && map.category(of: 1) == .developer && map.category(of: 2) == .system)
        #expect(map.rootTotals[.system] == 20 && map.rootTotals[.developer] == 40)
    }

    @Test func aDiskScanFindsTheHomeFolderWhereItIs() {
        let tree = DiskTree(folders: [
            DiskFolder(name: "/", parent: nil, children: [1, 3], allocatedBytes: 110),
            DiskFolder(name: "Users", parent: 0, children: [2], allocatedBytes: 10),
            DiskFolder(name: "me", parent: 1, children: [4], allocatedBytes: 10),
            DiskFolder(name: "Applications", parent: 0, allocatedBytes: 100),
            DiskFolder(name: "Music", parent: 2, allocatedBytes: 10),
        ])
        let map = DiskCategoryMap(tree: tree, root: "/", rules: Self.rules)
        #expect(map.category(of: 4) == .media && map.category(of: 3) == .apps)
        #expect(map.rootTotals[.apps] == 100 && map.rootTotals[.media] == 10)
    }

    /// Split on the `/` byte: `Character`s would join the slash to a combining mark that starts a name.
    @Test func aNameStartingWithACombiningMarkHasTheSameCategoryHoweverItsReached() {
        let name = "\u{301}Tool"
        let tree = DiskTree(folders: [
            DiskFolder(name: "/", parent: nil, children: [1], allocatedBytes: 10),
            DiskFolder(name: "Applications", parent: 0, children: [2], allocatedBytes: 10),
            DiskFolder(name: name, parent: 1, allocatedBytes: 10),
        ])
        #expect(DiskCategoryMap(tree: tree, root: "/", rules: Self.rules).category(of: 2) == .apps)
        let direct = DiskTree(folders: [DiskFolder(name: "/Applications/\(name)", parent: nil, allocatedBytes: 10)])
        #expect(
            DiskCategoryMap(tree: direct, root: "/Applications/\(name)", rules: Self.rules).category(of: 0) == .apps)
        #expect(Self.rules.category(of: "/Applications/\(name)") == .apps)
        // And a dot folder (`~/.*`, Developer) whose name goes on with one.
        #expect(Self.rules.category(of: "/Users/me/.\u{301}config") == .developer)
    }

    @Test func anEmptyFolderInAnotherCategoryDoesntMakeAMix() {
        let tree = DiskTree(folders: [
            DiskFolder(name: "/Users/me", parent: nil, children: [1], allocatedBytes: 5),
            DiskFolder(name: "Movies", parent: 0, allocatedBytes: 0),
        ])
        let map = DiskCategoryMap(tree: tree, root: "/Users/me", rules: Self.rules)
        #expect(map.rootTotals == DiskCategoryTotals(.other, 5))
    }

    @Test func largestFirstBreaksTiesInTheCategoriesOrder() {
        var totals = DiskCategoryTotals()
        totals[.other] = 5
        totals[.apps] = 5
        totals[.media] = 9
        #expect(totals.largestFirst.map(\.category) == [.media, .apps, .other])
        #expect((totals + DiskCategoryTotals(.apps, 1))[.apps] == 6)
    }

    // MARK: The bar

    @Test func usedSpaceTheScanDidntCoverIsItsOwnPart() {
        var totals = DiskCategoryTotals()
        totals[.developer] = 60
        totals[.system] = 30
        let home = DiskUsedBreakdown(totals, usedBytes: 200, wholeDisk: false)
        #expect(home.parts == [.init(.developer, 60), .init(.system, 30)])
        #expect(home.uncoveredBytes == 110 && home.uncovered == .notScanned)
        #expect(home.uncovered.name == "Not scanned")
        #expect(home.bytes == [60, 30, 110])
        #expect(DiskUsedBreakdown(totals, usedBytes: 100, wholeDisk: true).uncovered.name == "Hidden")
    }

    @Test func moreFoundThanUsedIsScaledDownWithNothingUncovered() {
        var totals = DiskCategoryTotals()
        totals[.developer] = 300
        totals[.system] = 100
        totals[.other] = 1
        let breakdown = DiskUsedBreakdown(totals, usedBytes: 200, wholeDisk: true)
        // Other's half a byte rounds away.
        #expect(breakdown.parts == [.init(.developer, 149), .init(.system, 49)])
        #expect(breakdown.uncoveredBytes == 0)
    }

    @Test func theUsedSegmentsAreSharedAmongTheParts() {
        var totals = DiskCategoryTotals()
        totals[.developer] = 600
        totals[.media] = 3
        let breakdown = DiskUsedBreakdown(totals, usedBytes: 1_000, wholeDisk: false)
        // Developer 600, Media 3, not scanned 397: Media keeps one segment.
        let segments = breakdown.segments(20)
        #expect(segments.reduce(0, +) == 20)
        #expect(segments == [11, 1, 8])
        #expect(breakdown.segments(0) == [0, 0, 0])
    }

    @Test func partsAddUpWithOrWithoutAtLeastOne() {
        #expect(MonitorGauge.parts([97, 2, 1], segments: 10, atLeastOne: false) == [10, 0, 0])
        #expect(MonitorGauge.parts([97, 2, 1], segments: 10, atLeastOne: true) == [8, 1, 1])
        #expect(MonitorGauge.parts([1, 1], segments: 3, atLeastOne: false) == [2, 1])
        #expect(MonitorGauge.parts([0, 0], segments: 5, atLeastOne: true) == [0, 0])
        #expect(MonitorGauge.parts([5, 5, 5], segments: 2, atLeastOne: true).reduce(0, +) == 2)
    }

    // MARK: Where they show

    private static func result(_ tree: DiskTree, root: String = "/Users/me") -> DiskScanResult {
        DiskScanResult(root: root, tree: tree, scannedAt: Date(timeIntervalSinceReferenceDate: 0), duration: .zero)
    }

    @Test func browserRowsCarryTheirMix() throws {
        let browser = DiskBrowser(result: Self.result(Self.homeTree()), rowLimit: 2, home: "/Users/me")
        let library = try #require(browser.rows.first)
        #expect(library.name == "Library" && library.categories[.developer] == 900)
        // Documents and Library have rows; .npm and Projects are folded in, with their mix.
        let smaller = try #require(browser.smallerItems)
        #expect(smaller.categories[.developer] == 70 && smaller.categories[.other] == 25)
        #expect(browser.categories.rootTotals.total == 1_325)
    }

    @Test func theFilesInAFolderAreItsCategory() throws {
        var browser = DiskBrowser(result: Self.result(Self.homeTree()), home: "/Users/me")
        browser.open(1)
        #expect(try #require(browser.filesHere).category == .system)
    }

    @Test func theAnalysisListsEachItemsMixButNotAProtectedOnes() throws {
        var folders = Self.homeTree().folders
        folders[2].isProtected = true
        folders[2].children = []
        folders.removeLast()
        let analysis = DiskAnalysis(Self.result(DiskTree(folders: folders)), depth: 1, home: "/Users/me")
        #expect(analysis.root.categories?["developer"] == 970)
        #expect(analysis.root.categories?["documents"] == 180)
        #expect(analysis.root.categories?["media"] == nil)
        let documents = try #require(analysis.root.children?.first { $0.name == "Documents" })
        #expect(documents.isProtected && documents.categories == nil)
        let text = String(decoding: try WholeJSON.makeEncoder().encode(analysis), as: UTF8.self)
        #expect(text.contains(#""categories":{"apps":50,"developer":900,"system":100}"#))
    }

    // MARK: Colors by size

    @Test func theLargestCategoryTakesTheFirstStepAndSystemNone() {
        var totals = DiskCategoryTotals()
        totals[.developer] = 50
        totals[.system] = 90
        totals[.apps] = 30
        totals[.media] = 30
        let ranking = DiskCategoryRanking(totals)
        // By size, ties in DiskCategory's order, then the empty ones; System is never ranked.
        #expect(ranking.order == [.developer, .apps, .media, .documents, .other])
        #expect(ranking.step(.developer) == 0)
        #expect(ranking.step(.other) == DiskCategoryRanking.steps - 1)
        #expect(ranking.step(.system) == nil)
        // A bar draws System last, so the colored parts run unbroken from the largest.
        #expect(totals.barOrder.map(\.category) == [.developer, .apps, .media, .system])
        let breakdown = DiskUsedBreakdown(totals, usedBytes: 200, wholeDisk: true)
        #expect(breakdown.parts.map(\.category) == [.developer, .apps, .media, .system])
    }

    @Test func withoutAScanTheStepsFollowTheCategoriesOrder() {
        #expect(DiskCategoryRanking.standard.order == [.apps, .documents, .media, .developer, .other])
        #expect(DiskCategoryRanking.steps == 5)
    }

    // MARK: Hover

    @Test func aPointFindsItsSegment() {
        // Ten segments 2 apart across 98: each 8 wide, a pitch of 10.
        #expect(MonitorGauge.segment(at: 0, width: 98, count: 10, gap: 2) == 0)
        #expect(MonitorGauge.segment(at: 9, width: 98, count: 10, gap: 2) == 0)  // In the gap after the first.
        #expect(MonitorGauge.segment(at: 10, width: 98, count: 10, gap: 2) == 1)
        #expect(MonitorGauge.segment(at: 97.5, width: 98, count: 10, gap: 2) == 9)
        #expect(MonitorGauge.segment(at: -3, width: 98, count: 10, gap: 2) == 0)
        #expect(MonitorGauge.segment(at: 400, width: 98, count: 10, gap: 2) == 9)
        #expect(MonitorGauge.segment(at: 5, width: 0, count: 10, gap: 2) == nil)
        #expect(MonitorGauge.segment(at: 5, width: 98, count: 0, gap: 2) == nil)
    }

    @Test func partsTakeConsecutiveRanges() {
        #expect(MonitorGauge.ranges([3, 0, 2, 5]) == [0..<3, 3..<3, 3..<5, 5..<10])
        #expect(MonitorGauge.ranges([]) == [])
    }
}
