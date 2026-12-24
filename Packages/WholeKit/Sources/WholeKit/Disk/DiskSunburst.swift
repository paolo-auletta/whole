import Foundation

/// The disk analyzer's second view of a finished scan (docs/design/README.md, "Disk analyzer"): rings of folders around
/// the folder shown, its total in the middle, each ring one level deeper, each arc its folder's share of the folder
/// shown. Pure layout, built from the scan already in memory (no disk reads), once per folder shown.
///
/// Angles are fractions of a turn, from 0 at the top, clockwise. A folder's subfolders sit inside its arc, largest first
/// from its start; what's left of its arc is its own files, which the tree doesn't break down, so it stays empty. An arc
/// thinner than `minSpan` is folded: a folder's thin subfolders become one `smaller` arc after its others when they
/// make `minSpan` together, and nothing otherwise. At most `depth` rings, so a startup disk's tree of millions of
/// folders lays out in a bounded number of arcs (`minSpan` and `depth` bound the folders visited; each one's subfolders
/// are read once).
public struct DiskSunburst: Sendable, Equatable {
    public struct Arc: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            /// A folder of the tree, by index.
            case folder(Int)
            /// A folder's subfolders too thin to draw on their own, together: `count` of them.
            case smaller(parent: Int, count: Int)
        }

        /// Its index in `arcs`.
        public var id: Int
        public var kind: Kind
        /// Its ring: 1 for the folder shown's subfolders, 2 for theirs, and so on.
        public var depth: Int
        /// Fractions of a turn, from the top, clockwise: `start < end`, within its parent's.
        public var start: Double
        public var end: Double
        public var bytes: UInt64
        /// The folder's name, or `312 smaller folders`.
        public var name: String
        /// What most of its space is (`DiskCategoryMap`), for its color; nil when it's a protected folder or one that
        /// couldn't be listed (its size is one aggregate, or unknown), or a `smaller` arc.
        public var category: DiskCategory?
        /// It's a folder that opens: listed, not protected, with subfolders.
        public var canOpen: Bool

        /// The folder's index, nil for a `smaller` arc.
        public var folder: Int? {
            if case .folder(let index) = kind { return index }
            return nil
        }

        /// The middle of its span, for a tip.
        public var middle: Double { (start + end) / 2 }

        /// Whether `other` is this arc or inside it: in a deeper ring, within its span.
        public func contains(_ other: Arc) -> Bool {
            other.id == id || (other.depth > depth && other.start >= start && other.end <= end)
        }
    }

    /// Rings at most, by default: enough to see a folder's weight a few levels down, few enough to stay calm.
    public static let defaultDepth = 5
    /// The thinnest arc drawn on its own, by default, as a fraction of a turn: about 1.4°.
    public static let defaultMinSpan = 0.004

    /// The folder shown, by index.
    public let center: Int
    /// Which scan this layout's folder indices belong to (`DiskScanResult.scannedAt`), so two layouts from different
    /// scans never pair for a zoom and a stale layout is never queried against a newer `DiskBrowser`.
    public let scannedAt: Date?
    /// Its size: what a whole turn stands for.
    public let total: UInt64
    /// The rings the layout may use (`depth` asked for), so a ring keeps its width whatever folder is shown.
    public let rings: Int
    /// Ring by ring from the inside, each ring from the top, clockwise.
    public let arcs: [Arc]
    /// Where each ring starts in `arcs`, by depth − 1, and `arcs.count` last.
    private let ringStarts: [Int]

    /// Lays out `center`'s subtree. `minSpan` is the thinnest arc drawn alone (a fraction of a turn); `depth` the rings
    /// at most.
    public init(
        tree: DiskTree, categories: DiskCategoryMap, center: Int, depth: Int = defaultDepth,
        minSpan: Double = defaultMinSpan, scannedAt: Date? = nil
    ) {
        let folders = tree.folders
        let center = folders.indices.contains(center) ? center : 0
        self.center = center
        self.scannedAt = scannedAt
        let total = folders[center].allocatedBytes
        self.total = total
        let rings = max(depth, 1)
        self.rings = rings
        let minSpan = minSpan.isFinite ? max(minSpan, 0) : 0

        var arcs: [Arc] = []
        var ringStarts = [0]
        guard total > 0 else {
            self.arcs = []
            self.ringStarts = Array(repeating: 0, count: rings + 1)
            return
        }
        let turn = Double(total)
        /// The folders laid out on the ring before, with their spans: their subfolders make the next ring.
        var parents: [(folder: Int, start: Double, end: Double)] = [(center, 0, 1)]
        for ring in 1...rings {
            var next: [(folder: Int, start: Double, end: Double)] = []
            for parent in parents {
                // One pass over the subfolders: the wide ones kept, the thin ones summed.
                var wide: [Int] = []
                var thin = 0
                var thinBytes: UInt64 = 0
                for child in folders[parent.folder].children {
                    let bytes = folders[child].allocatedBytes
                    guard bytes > 0 else { continue }
                    if Double(bytes) / turn >= minSpan {
                        wide.append(child)
                    } else {
                        thin += 1
                        thinBytes += bytes
                    }
                }
                wide.sort(by: tree.isLarger)
                var at = parent.start
                for child in wide {
                    let folder = folders[child]
                    let end = min(at + Double(folder.allocatedBytes) / turn, parent.end)
                    guard end > at else { break }
                    let unreadable = folder.listingFailed || folder.isProtected
                    let opens = !unreadable && !folder.children.isEmpty
                    arcs.append(
                        Arc(
                            id: arcs.count, kind: .folder(child), depth: ring, start: at, end: end,
                            bytes: folder.allocatedBytes, name: folder.name,
                            category: unreadable ? nil : categories.dominantCategory(of: child), canOpen: opens))
                    if opens { next.append((child, at, end)) }
                    at = end
                }
                let thinEnd = min(at + Double(thinBytes) / turn, parent.end)
                if thin > 0, thinEnd - at >= minSpan {
                    arcs.append(
                        Arc(
                            id: arcs.count, kind: .smaller(parent: parent.folder, count: thin), depth: ring, start: at,
                            end: thinEnd, bytes: thinBytes,
                            name: DiskFormat.count(thin, "smaller folder", "smaller folders"), category: nil,
                            canOpen: false))
                }
            }
            ringStarts.append(arcs.count)
            parents = next
        }
        self.arcs = arcs
        self.ringStarts = ringStarts
    }

    /// Lays out the folder `browser` shows, off the caller's actor: on the cooperative pool, as it's computation alone
    /// (no disk reads), bounded by `depth` and `minSpan`.
    @concurrent
    public static func make(
        _ browser: DiskBrowser, depth: Int = defaultDepth, minSpan: Double = defaultMinSpan
    ) async -> DiskSunburst {
        DiskSunburst(
            tree: browser.result.tree, categories: browser.categories, center: browser.current, depth: depth,
            minSpan: minSpan, scannedAt: browser.result.scannedAt)
    }

    /// Two layouts from the same scan paired for a zoom: one holds the other's center folder as an arc.
    public struct ZoomPair: Sendable, Equatable {
        public let outer: DiskSunburst
        public let inner: DiskSunburst
        /// The inner folder's arc in the outer layout.
        public let arc: Arc
        /// Into the inner folder (`new` is `inner`), or out of it (`new` is `outer`).
        public let inward: Bool
    }

    /// Pairs `old` and `new` for a zoom when they belong to the same scan (`scannedAt` matches) and one draws the
    /// other's center folder; nil for a new scan (which sweeps instead) or an unreachable folder.
    public static func zoom(from old: DiskSunburst, to new: DiskSunburst) -> ZoomPair? {
        guard old.scannedAt == new.scannedAt, old.center != new.center else { return nil }
        if let arc = old.arc(of: new.center) {
            return ZoomPair(outer: old, inner: new, arc: arc, inward: true)
        }
        if let arc = new.arc(of: old.center) {
            return ZoomPair(outer: new, inner: old, arc: arc, inward: false)
        }
        return nil
    }

    /// The arcs of one ring (1 for the innermost), from the top, clockwise; none outside the layout's rings.
    public func ring(_ depth: Int) -> ArraySlice<Arc> {
        guard depth >= 1, depth < ringStarts.count else { return [] }
        return arcs[ringStarts[depth - 1]..<ringStarts[depth]]
    }

    /// The arc of ring `depth` at `fraction` of a turn (from the top, clockwise), nil over a gap (a folder's own files)
    /// or outside the rings: a binary search of the ring.
    public func arc(at fraction: Double, depth: Int) -> Arc? {
        let ring = ring(depth)
        guard !ring.isEmpty, fraction.isFinite else { return nil }
        var low = ring.startIndex
        var high = ring.endIndex
        // The first arc that starts after `fraction`.
        while low < high {
            let mid = (low + high) / 2
            if arcs[mid].start <= fraction { low = mid + 1 } else { high = mid }
        }
        guard low > ring.startIndex else { return nil }
        let arc = arcs[low - 1]
        return fraction < arc.end ? arc : nil
    }

    /// The arc of `folder`, nil when it isn't drawn (folded, too deep, or not below the folder shown).
    public func arc(of folder: Int) -> Arc? {
        arcs.first { $0.folder == folder }
    }

    /// The part of a turn of the outer layout a zoom shows as the whole circle, at `progress` of a zoom into an arc of
    /// it from `start` to `end` (0 the outer chart whole, 1 the arc's wedge as the circle): into the arc when `inward`,
    /// progress running from 0 to 1, or out of it, from 1 to 0.
    ///
    /// The magnification (1 / `width`) changes most at the zoom's start and least at its end, in both directions, as
    /// the animation does, so the motion settles with it: into the arc, the wedge's share of the circle grows linearly
    /// with the progress; out of it, the window's width does. Both are the same curve in time (in the magnification's
    /// log: see the tests). Narrowing the window linearly into the arc (the first version) left most of the zoom to the
    /// last tenth of the progress, where a spring settles: the motion sped up as it ended, the largest jumps in the
    /// last frames; the wedge growing linearly out of it did the same to the folders coming back around it.
    public struct ZoomWindow: Sendable, Equatable {
        /// Where the window starts, as a fraction of the outer layout's turn.
        public let from: Double
        /// The window's share of the outer layout's turn: 1 on the outer chart, the wedge's own on the inner one.
        public let width: Double

        public init(start: Double, end: Double, progress: Double, inward: Bool) {
            let rawWedge = end.isFinite && start.isFinite ? end - start : 1
            let wedge = min(max(rawWedge, .ulpOfOne), 1)
            let u = progress.isFinite ? min(max(progress, 0), 1) : (inward ? 0 : 1)
            if inward {
                // The wedge's share of the circle on screen is linear.
                let shown = wedge + (1 - wedge) * u
                width = wedge / shown
                from = start * u / shown
            } else {
                width = 1 - (1 - wedge) * u
                from = start * u
            }
            // Either way the window moves from the turn's start to the wedge's in step with its width: it always holds
            // the wedge (from = start × (1 − width) / (1 − wedge)).
        }

        /// Where `fraction` of the outer layout's turn is, as a fraction of the circle on screen; outside 0...1 when it's
        /// out of the window.
        public func position(of fraction: Double) -> Double {
            (fraction - from) / width
        }
    }

    /// The rings drawn in a circle `radius` wide (in points): the hole in the middle holds the folder's total, and the
    /// rings share the rest evenly, `layout.rings` of them, so a ring keeps its width whatever folder is shown.
    public struct Geometry: Sendable, Equatable {
        /// The hole's share of the radius.
        public static let holeShare = 0.34

        public enum Hit: Sendable, Equatable {
            /// The hole: the folder shown.
            case center
            case arc(Arc)
        }

        public var radius: Double
        public var rings: Int

        public init(radius: Double, rings: Int) {
            self.radius = radius.isFinite ? max(radius, 0) : 0
            self.rings = max(rings, 1)
        }

        /// The hole's radius.
        public var hole: Double { radius * Self.holeShare }
        public var ringWidth: Double { (radius - hole) / Double(rings) }

        /// Ring `depth`'s inner and outer radius.
        public func radii(_ depth: Int) -> (inner: Double, outer: Double) {
            let inner = hole + Double(depth - 1) * ringWidth
            return (inner, inner + ringWidth)
        }

        /// The ring at `distance` from the middle, nil in the hole or outside the circle.
        public func depth(at distance: Double) -> Int? {
            guard ringWidth > 0, distance >= hole, distance < radius else { return nil }
            return min(Int((distance - hole) / ringWidth) + 1, rings)
        }

        /// The fraction of a turn at offset (`x`, `y`) from the middle, with `y` pointing down (a view's): 0 at the
        /// top, clockwise, in 0..<1.
        public static func fraction(x: Double, y: Double) -> Double {
            var turn = (atan2(y, x) + .pi / 2) / (2 * .pi)
            if turn < 0 { turn += 1 }
            return turn >= 1 ? turn - 1 : turn
        }

        /// The offset from the middle of the point at `fraction` of a turn and `distance` from the middle, `y` down.
        public static func point(fraction: Double, distance: Double) -> (x: Double, y: Double) {
            let angle = fraction * 2 * .pi - .pi / 2
            return (cos(angle) * distance, sin(angle) * distance)
        }

        /// What's at offset (`x`, `y`) from the middle (`y` down) in `layout`: the hole, an arc, or nil (a gap, or
        /// outside the rings). When `gap > 0` (`WholeMetrics.arcGap`), points in the rendered radial or angular gap
        /// between arcs and rings return nil, matching the drawn sectors.
        public func hit(x: Double, y: Double, in layout: DiskSunburst, gap: Double = 0) -> Hit? {
            guard x.isFinite, y.isFinite else { return nil }
            let distance = (x * x + y * y).squareRoot()
            if distance < hole { return .center }
            guard let depth = depth(at: distance) else { return nil }
            let fraction = Self.fraction(x: x, y: y)
            guard let arc = layout.arc(at: fraction, depth: depth) else { return nil }
            if gap.isFinite, gap > 0 {
                let half = gap / 2
                let r = radii(depth)
                guard distance >= r.inner + half, distance <= r.outer - half else { return nil }
                let span = (arc.end - arc.start) * 2 * .pi
                let inset = min(half / distance, span / 3) / (2 * .pi)
                guard fraction >= arc.start + inset, fraction <= arc.end - inset else { return nil }
            }
            return .arc(arc)
        }
    }
}
