import Foundation
import Testing

@testable import WholeKit

/// The disk analyzer's sunburst (`DiskSunburst`): the arcs' spans and rings, folding thin arcs, the depth limit, the hit
/// test, and the browser's selection of an arc below the folder shown.
@Suite struct DiskSunburstTests {
    /// Builds a tree from `(name, own bytes, children)` nodes, parents before their children, each folder's size its
    /// own bytes and its subfolders'.
    private struct Node {
        var name: String
        var bytes: UInt64
        var children: [Node] = []
        var listingFailed = false
        var isProtected = false

        init(
            _ name: String, _ bytes: UInt64, _ children: [Node] = [], listingFailed: Bool = false,
            isProtected: Bool = false
        ) {
            self.name = name
            self.bytes = bytes
            self.children = children
            self.listingFailed = listingFailed
            self.isProtected = isProtected
        }

        var total: UInt64 { bytes + children.reduce(0) { $0 + $1.total } }

        func folders() -> [DiskFolder] {
            var folders: [DiskFolder] = []
            func add(_ node: Node, parent: Int?) {
                let index = folders.count
                folders.append(
                    DiskFolder(
                        name: node.name, parent: parent, allocatedBytes: node.total, files: 1,
                        isReadable: !node.listingFailed, isProtected: node.isProtected,
                        listingFailed: node.listingFailed))
                if let parent { folders[parent].children.append(index) }
                for child in node.children { add(child, parent: index) }
            }
            add(self, parent: nil)
            return folders
        }
    }

    private static func result(_ root: Node, path: String = "/Users/me") -> DiskScanResult {
        DiskScanResult(
            root: path, tree: DiskTree(folders: root.folders()), scannedAt: Date(timeIntervalSinceReferenceDate: 0),
            duration: .seconds(1))
    }

    private static func layout(
        _ result: DiskScanResult, center: Int = 0, depth: Int = DiskSunburst.defaultDepth,
        minSpan: Double = DiskSunburst.defaultMinSpan
    ) -> DiskSunburst {
        DiskSunburst(
            tree: result.tree, categories: DiskCategoryMap(result, home: "/Users/me"), center: center, depth: depth,
            minSpan: minSpan)
    }

    /// `/Users/me`, 1,000 bytes, 100 of its own files:
    /// - Library 500 (Developer 300 holding Xcode 200; Caches 150; 50 of its own)
    /// - Movies 300; Documents 50, protected; Locked, whose listing failed (0)
    /// - Small 50 holding 25 folders of 2 bytes each
    private static let home = result(
        Node(
            "/Users/me", 100,
            [
                Node(
                    "Library", 50,
                    [Node("Developer", 100, [Node("Xcode", 200)]), Node("Caches", 150)]),
                Node("Movies", 300),
                Node("Documents", 50, isProtected: true),
                Node("Locked", 0, listingFailed: true),
                Node("Small", 0, (0..<25).map { Node("f\($0)", 2) }),
            ]))

    private static func close(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-9 }
    }

    // MARK: Layout

    @Test func arcsAreSharesOfTheFolderShownLargestFirstInsideTheirParent() throws {
        let sunburst = Self.layout(Self.home, minSpan: 0.01)
        #expect(sunburst.total == 1_000)
        #expect(sunburst.rings == DiskSunburst.defaultDepth)

        let first = sunburst.ring(1)
        #expect(first.map(\.name) == ["Library", "Movies", "Documents", "Small"])
        // From the top, clockwise, each its share of the whole turn; the root's own files leave the rest empty.
        #expect(Self.close(first.map(\.start), [0, 0.5, 0.8, 0.85]))
        #expect(Self.close(first.map(\.end), [0.5, 0.8, 0.85, 0.9]))
        #expect(first.map(\.depth) == [1, 1, 1, 1])

        let second = sunburst.ring(2)
        // Library's subfolders, then Small's, folded.
        #expect(second.map(\.name) == ["Developer", "Caches", "25 smaller folders"])
        let developer = try #require(second.first)
        #expect(developer.start == 0 && developer.end == 0.3)
        let library = try #require(first.first)
        #expect(library.contains(developer) && !developer.contains(library))
        #expect(!(first[first.startIndex + 1]).contains(developer))

        #expect(sunburst.ring(3).map(\.name) == ["Xcode"])
        #expect(sunburst.ring(4).isEmpty && sunburst.ring(0).isEmpty && sunburst.ring(99).isEmpty)
        // Ids are indices in `arcs`, ring by ring.
        #expect(sunburst.arcs.map(\.id) == Array(sunburst.arcs.indices))
        #expect(sunburst.arc(of: 3)?.name == "Xcode")
    }

    @Test func colorsComeFromTheDominantCategoryAndUnreadableFoldersHaveNone() {
        let sunburst = Self.layout(Self.home, minSpan: 0.01)
        let byName = Dictionary(uniqueKeysWithValues: sunburst.arcs.map { ($0.name, $0) })
        // Library is System by its path, but most of it is Developer (Xcode) and Apps (Caches).
        #expect(byName["Library"]?.category == .developer)
        #expect(byName["Developer"]?.category == .developer)
        #expect(byName["Caches"]?.category == .apps)
        #expect(byName["Movies"]?.category == .media)
        // A protected folder is one aggregate size: the uncovered gray, and it doesn't open.
        #expect(byName["Documents"]?.category == nil && byName["Documents"]?.canOpen == false)
        #expect(byName["Library"]?.canOpen == true && byName["Movies"]?.canOpen == false)
    }

    @Test func thinArcsFoldIntoOneSmallerArcOrNothing() throws {
        // Small's 25 folders are 0.002 of the turn each: under the 0.01 minimum, 0.05 together.
        let folded = Self.layout(Self.home, minSpan: 0.01)
        let smaller = try #require(folded.ring(2).first { $0.folder == nil })
        #expect(smaller.kind == .smaller(parent: 8, count: 25))
        #expect(smaller.name == "25 smaller folders" && smaller.bytes == 50 && smaller.category == nil)
        #expect(Self.close([smaller.start, smaller.end], [0.85, 0.9]))
        #expect(!smaller.canOpen)

        // Together still under the minimum: nothing at all.
        let dropped = Self.layout(Self.home, minSpan: 0.06)
        #expect(!dropped.arcs.contains { $0.name.hasPrefix("f") })
        // Small itself is 0.05: folded into the root's own smaller arc with Documents (0.05), 0.1 together, and
        // nothing inside a folded folder is laid out.
        #expect(dropped.ring(1).map(\.name) == ["Library", "Movies", "2 smaller folders"])
        #expect(dropped.arcs.filter { $0.folder == nil }.map(\.depth) == [1])

        // No minimum: every folder with space has an arc, and a folder with none (Locked) never does.
        let all = Self.layout(Self.home, minSpan: 0)
        #expect(all.ring(2).count == 2 + 25)
        #expect(!all.arcs.contains { $0.name == "Locked" })
    }

    @Test func ringsStopAtTheDepth() {
        let deep = Self.result(Node("a", 0, [Node("b", 0, [Node("c", 0, [Node("d", 10)])])]))
        let two = Self.layout(deep, depth: 2)
        #expect(two.rings == 2)
        #expect(two.arcs.map(\.name) == ["b", "c"])
        #expect(Self.layout(deep).arcs.map(\.name) == ["b", "c", "d"])
        // Centered deeper, the rings start there.
        let fromB = Self.layout(deep, center: 1)
        #expect(fromB.center == 1 && fromB.arcs.map(\.name) == ["c", "d"])
        #expect(fromB.arcs.first?.end == 1)
    }

    @Test func anEmptyFolderHasNoArcs() {
        let empty = Self.result(Node("me", 0, [Node("a", 0)]))
        let sunburst = Self.layout(empty)
        #expect(sunburst.arcs.isEmpty && sunburst.total == 0)
        #expect(sunburst.arc(at: 0.5, depth: 1) == nil)
        // An index outside the tree shows the root.
        #expect(Self.layout(Self.home, center: 999).center == 0)
    }

    @Test func aStartupDiskSizedTreeStaysBounded() async {
        // 200,000 folders under 20 top folders, sizes falling off: the layout visits only the arcs wide enough.
        var folders = [DiskFolder(name: "/", parent: nil)]
        for top in 0..<20 {
            let index = folders.count
            folders.append(DiskFolder(name: "top\(top)", parent: 0))
            folders[0].children.append(index)
            for leaf in 0..<10_000 {
                let child = folders.count
                let bytes = UInt64(1 + (leaf % 97) * 1_000)
                folders.append(DiskFolder(name: "f\(leaf)", parent: index, allocatedBytes: bytes))
                folders[index].children.append(child)
                folders[index].allocatedBytes += bytes
            }
            folders[0].allocatedBytes += folders[index].allocatedBytes
        }
        let result = DiskScanResult(
            root: "/", tree: DiskTree(folders: folders), scannedAt: Date(timeIntervalSinceReferenceDate: 0),
            duration: .seconds(1))
        let browser = DiskBrowser(result: result)
        let clock = ContinuousClock()
        var sunburst: DiskSunburst?
        let elapsed = await clock.measure { sunburst = await DiskSunburst.make(browser) }
        let arcs = sunburst?.arcs ?? []
        // Each ring holds at most a turn's worth of `minSpan` arcs.
        #expect(arcs.count <= Int(Double(DiskSunburst.defaultDepth) / DiskSunburst.defaultMinSpan))
        #expect(arcs.filter { $0.depth == 1 }.count == 20)
        #expect(arcs.allSatisfy { $0.end - $0.start >= DiskSunburst.defaultMinSpan * (1 - 1e-9) })
        #expect(elapsed < .seconds(1))
    }

    // MARK: Hit test

    @Test func theHitTestFindsTheHoleAnArcOrAGap() throws {
        let sunburst = Self.layout(Self.home, minSpan: 0.01)
        let geometry = DiskSunburst.Geometry(radius: 100, rings: sunburst.rings)
        #expect(Self.close([geometry.hole, geometry.ringWidth], [34, 13.2]))
        #expect(Self.close([geometry.radii(1).inner, geometry.radii(1).outer], [34, 47.2]))
        #expect(Self.close([geometry.radii(5).inner, geometry.radii(5).outer], [86.8, 100]))
        #expect(geometry.depth(at: 33) == nil && geometry.depth(at: 34.5) == 1 && geometry.depth(at: 99.9) == 5)
        #expect(geometry.depth(at: 100) == nil)

        // The top is 0, clockwise, with y down: right is a quarter, bottom a half, left three quarters.
        #expect(DiskSunburst.Geometry.fraction(x: 0, y: -1) == 0)
        #expect(DiskSunburst.Geometry.fraction(x: 1, y: 0) == 0.25)
        #expect(DiskSunburst.Geometry.fraction(x: 0, y: 1) == 0.5)
        #expect(DiskSunburst.Geometry.fraction(x: -1, y: 0) == 0.75)
        let point = DiskSunburst.Geometry.point(fraction: 0.25, distance: 10)
        #expect(abs(point.x - 10) < 1e-9 && abs(point.y) < 1e-9)

        #expect(geometry.hit(x: 0, y: 0, in: sunburst) == .center)
        // Right, in the first ring: Library (0 to 0.5).
        let library = try #require(sunburst.ring(1).first)
        #expect(geometry.hit(x: 35, y: 0, in: sunburst) == .arc(library))
        // Left, in the first ring: 0.75 is Movies (0.5 to 0.8).
        #expect(geometry.hit(x: -35, y: 0, in: sunburst)?.arcName == "Movies")
        // Up and to the left: 0.95, the root's own files, a gap.
        let gap = DiskSunburst.Geometry.point(fraction: 0.95, distance: 35)
        #expect(geometry.hit(x: gap.x, y: gap.y, in: sunburst) == nil)
        // Second ring at 0.1: Developer; third at 0.1: Xcode; fourth: nothing.
        for (distance, name) in [(50.0, "Developer"), (65, "Xcode"), (80, nil)] as [(Double, String?)] {
            let at = DiskSunburst.Geometry.point(fraction: 0.1, distance: distance)
            #expect(geometry.hit(x: at.x, y: at.y, in: sunburst)?.arcName == name)
        }
        // Outside the circle.
        #expect(geometry.hit(x: 101, y: 0, in: sunburst) == nil)
        // Exactly on a boundary, the later arc: 0.5 is Movies' start.
        #expect(sunburst.arc(at: 0.5, depth: 1)?.name == "Movies")
        #expect(sunburst.arc(at: 0, depth: 1)?.name == "Library")
        #expect(sunburst.arc(at: .nan, depth: 1) == nil)
    }

    // MARK: Browsing from the sunburst

    @Test func theBrowserSelectsAndOpensFoldersBelowTheOneShown() {
        var browser = DiskBrowser(result: Self.home)
        // Xcode is three rings in: not a row, but the sunburst selects it.
        #expect(browser.isBelowCurrent(3) && !browser.isBelowCurrent(0) && !browser.isBelowCurrent(99))
        browser.select(descendant: 3)
        #expect(browser.selection == 3)
        #expect(browser.selectedRow?.path == "/Users/me/Library/Developer/Xcode")
        // Its share is of the folder it's in (Developer, 300).
        #expect(browser.selectedRow?.share == 200.0 / 300)
        #expect(browser.reclaimableRequested() == "/Users/me/Library/Developer/Xcode")

        // Opening a folder two rings in shows it, with the breadcrumbs through the folder between.
        #expect(browser.canOpen(descendant: 2) && !browser.canOpen(descendant: 3))
        browser.open(descendant: 3)  // No subfolders.
        #expect(browser.current == 0 && browser.selection == 3)
        browser.open(descendant: 2)
        #expect(browser.current == 2 && browser.selection == nil)
        #expect(browser.breadcrumbs.map(\.name) == ["me", "Library", "Developer"])

        // Above or beside the folder shown is ignored, for selecting and opening alike.
        browser.select(descendant: 1)
        browser.select(descendant: 5)
        #expect(browser.selection == nil)
        browser.open(descendant: 1)
        #expect(browser.current == 2)
        browser.select(descendant: 3)
        browser.select(descendant: nil)
        #expect(browser.selection == nil)
    }

    /// A zoom's window starts on the whole outer chart and ends on the wedge exactly, always holds the wedge, and changes
    /// the magnification most at the zoom's start and least at its end, the same in both directions, so the motion
    /// settles as the animation does instead of piling up at its end.
    @Test func zoomWindowZoomsMostAtTheStart() {
        for (start, end) in [(0.0, 0.62), (0.3, 0.4), (0.71, 0.7142), (0.0, 1.0)] {
            let wedge = end - start
            for inward in [true, false] {
                let outer = DiskSunburst.ZoomWindow(start: start, end: end, progress: 0, inward: inward)
                #expect(abs(outer.from) < 1e-12 && abs(outer.width - 1) < 1e-12)
                let inner = DiskSunburst.ZoomWindow(start: start, end: end, progress: 1, inward: inward)
                #expect(abs(inner.position(of: start)) < 1e-9 && abs(inner.position(of: end) - 1) < 1e-9)
                for step in 0...100 {
                    let window = DiskSunburst.ZoomWindow(
                        start: start, end: end, progress: Double(step) / 100, inward: inward)
                    // Never out of the circle, and where the window starts follows its width.
                    #expect(window.position(of: start) >= -1e-9 && window.position(of: end) <= 1 + 1e-9)
                    if wedge < 1 {
                        #expect(abs(window.from - start * (1 - window.width) / (1 - wedge)) < 1e-9)
                    }
                }
            }
            // Into the arc, the wedge's share of the circle is linear in the progress; out of it, the window's width.
            for step in 0...100 {
                let u = Double(step) / 100
                let into = DiskSunburst.ZoomWindow(start: start, end: end, progress: u, inward: true)
                #expect(abs(into.position(of: end) - into.position(of: start) - (wedge + (1 - wedge) * u)) < 1e-9)
                let out = DiskSunburst.ZoomWindow(start: start, end: end, progress: u, inward: false)
                #expect(abs(out.width - (1 - (1 - wedge) * u)) < 1e-9)
            }
            guard wedge < 1 else { continue }
            // In time (t from the zoom's start to its end), how far the magnification has gone, in its log, is the same
            // curve both ways, and it never goes faster than it did before: most of it at the start.
            let total = log(1 / wedge)
            func zoomed(_ t: Double, inward: Bool) -> Double {
                let window = DiskSunburst.ZoomWindow(
                    start: start, end: end, progress: inward ? t : 1 - t, inward: inward)
                let magnification = log(1 / window.width)
                return (inward ? magnification : total - magnification) / total
            }
            var lastStep = Double.infinity
            for step in 1...100 {
                let t = Double(step) / 100
                #expect(abs(zoomed(t, inward: true) - zoomed(t, inward: false)) < 1e-9)
                let delta = zoomed(t, inward: true) - zoomed(t - 0.01, inward: true)
                #expect(delta > 0 && delta <= lastStep + 1e-12)
                lastStep = delta
            }
        }
        // Out of range progress is clamped.
        #expect(
            DiskSunburst.ZoomWindow(start: 0.2, end: 0.3, progress: 2, inward: true)
                == DiskSunburst.ZoomWindow(start: 0.2, end: 0.3, progress: 1, inward: true))
    }

    @Test func zoomPairsOnlyWithinTheSameScanAndFirstRingAncestorWalksUp() throws {
        let firstScan = Date(timeIntervalSinceReferenceDate: 100)
        let secondScan = Date(timeIntervalSinceReferenceDate: 200)
        let categories = DiskCategoryMap(Self.home, home: "/Users/me")

        let rootA = DiskSunburst(
            tree: Self.home.tree, categories: categories, center: 0, minSpan: 0.01, scannedAt: firstScan)
        let libraryA = DiskSunburst(
            tree: Self.home.tree, categories: categories, center: 1, minSpan: 0.01, scannedAt: firstScan)
        let rootB = DiskSunburst(
            tree: Self.home.tree, categories: categories, center: 0, minSpan: 0.01, scannedAt: secondScan)

        let inward = try #require(DiskSunburst.zoom(from: rootA, to: libraryA))
        #expect(inward.inward && inward.arc.folder == 1)

        let outward = try #require(DiskSunburst.zoom(from: libraryA, to: rootA))
        #expect(!outward.inward && outward.arc.folder == 1)

        // A new scan's root never zooms from an earlier scan's subfolder even if indices match.
        #expect(DiskSunburst.zoom(from: libraryA, to: rootB) == nil)
        #expect(DiskSunburst.zoom(from: rootA, to: rootB) == nil)

        // Deep selection (Xcode, index 3) resolves its first-ring ancestor (Library, index 1).
        let browser = DiskBrowser(result: Self.home, home: "/Users/me")
        #expect(browser.firstRingAncestor(of: 3) == 1)
        #expect(browser.firstRingAncestor(of: 1) == 1)
        #expect(browser.firstRingAncestor(of: 0) == nil)
    }

    @Test func hitRejectsRenderedGapsAndClampsNonFiniteInputs() {
        let sunburst = Self.layout(Self.home, minSpan: .nan)
        #expect(!sunburst.arcs.isEmpty)

        let nanWindow = DiskSunburst.ZoomWindow(start: 0.2, end: 0.5, progress: .nan, inward: true)
        #expect(nanWindow.from.isFinite && nanWindow.width.isFinite)

        let nanGeometry = DiskSunburst.Geometry(radius: .nan, rings: 5)
        #expect(nanGeometry.radius == 0)

        let geometry = DiskSunburst.Geometry(radius: 100, rings: 5)
        let ring2 = geometry.radii(2)
        // Inside the 1.5 pt radial gap at ring 2's inner edge: hits without gap, returns nil with gap.
        let gapPoint = DiskSunburst.Geometry.point(fraction: 0.1, distance: ring2.inner + 0.3)
        #expect(geometry.hit(x: gapPoint.x, y: gapPoint.y, in: sunburst) != nil)
        #expect(geometry.hit(x: gapPoint.x, y: gapPoint.y, in: sunburst, gap: 1.5) == nil)
        // Middle of the ring hits with gap too.
        let midPoint = DiskSunburst.Geometry.point(fraction: 0.1, distance: (ring2.inner + ring2.outer) / 2)
        #expect(geometry.hit(x: midPoint.x, y: midPoint.y, in: sunburst, gap: 1.5)?.arcName == "Developer")
        #expect(geometry.hit(x: .nan, y: 0, in: sunburst, gap: 1.5) == nil)
    }
}

extension DiskSunburst.Geometry.Hit {
    fileprivate var arcName: String? {
        if case .arc(let arc) = self { return arc.name }
        return nil
    }
}
