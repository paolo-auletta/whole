// Part A2/A3: scan time and memory per layout, and the cost of building a folder's sorted rows.

import Darwin
import Foundation

func scanArena(root: String, policy: FilePolicy, threads: Int, hook: (@Sendable (String) -> Void)? = nil)
    -> (Arena, Stats)
{
    let (device, inode) = deviceAndInode(root)
    let walk = Walk(
        items: [WorkItem(path: root, id: 0, fileID: inode)], firstID: 1, device: device, sink: .arena(policy),
        threads: threads, hook: hook)
    let outputs = walk.run()
    var stats = Stats()
    for o in outputs { stats.merge(o.stats) }
    let arena = Arena.build(
        root: root, rootFileID: inode, outputs: outputs, folderCount: walk.folderCount, policy: policy)
    return (arena, stats)
}

func runScan(root: String, variant: String, threads: Int, browse: Bool) {
    malloc_zone_pressure_relief(nil, 0)
    let before = footprint()
    let (device, inode) = deviceAndInode(root)
    let start = now()
    var fields: [(String, String)] = [("variant", "\"\(variant)\"")]
    func report(seconds: Double, stats: Stats, folders: Int, computed: Int, extra: [(String, String)]) {
        malloc_zone_pressure_relief(nil, 0)
        let after = footprint()
        let entries = folders + stats.files
        fields += [
            ("seconds", String(format: "%.2f", seconds)),
            ("folders", "\(folders)"), ("files", "\(stats.files)"), ("bytes", "\(stats.bytes)"),
            ("refused", "\(stats.refusedFolders)"), ("failed", "\(stats.failedReads)"),
            ("footprint_before_mb", mb(before.current)), ("footprint_after_mb", mb(after.current)),
            ("footprint_delta_mb", mb(Int(after.current) - Int(before.current))),
            ("peak_mb", mb(after.peak)),
            ("computed_mb", mb(computed)),
            ("computed_bytes_per_folder", String(format: "%.1f", Double(computed) / Double(folders))),
            ("computed_bytes_per_entry", String(format: "%.1f", Double(computed) / Double(entries))),
        ]
        fields += extra
        print("{" + fields.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}")
    }

    if variant == "folders" {
        var stats = Stats()
        var folderCount = 0
        var folders: [DiskFolder] = {
            let walk = Walk(
                items: [WorkItem(path: root, id: 0, fileID: inode)], firstID: 1, device: device, sink: .strings,
                threads: threads)
            let outputs = walk.run()
            for o in outputs { stats.merge(o.stats) }
            folderCount = walk.folderCount
            return summarizeStrings(root: root, outputs: outputs, folderCount: walk.folderCount)
        }()
        let seconds = now() - start
        let c = computedBytes(folders)
        report(
            seconds: seconds, stats: stats, folders: folderCount, computed: c.total,
            extra: [
                ("stride", "\(MemoryLayout<DiskFolder>.stride)"), ("array_mb", mb(c.array)),
                ("names_mb", mb(c.names)), ("children_mb", mb(c.children)),
            ])
        if browse { print(browseStrings(folders)) }
        printReleased { folders = [] }
        return
    }

    let policy: FilePolicy
    if variant == "arena" {
        policy = FilePolicy()
    } else if let p = FilePolicy(variant) {
        policy = p
    } else {
        fail("unknown variant \(variant)")
    }
    var (arena, stats) = scanArena(root: root, policy: policy, threads: threads)
    let seconds = now() - start
    let m = arena.memoryBytes
    report(
        seconds: seconds, stats: stats, folders: arena.count, computed: m.total,
        extra: [
            ("kept_files", "\(arena.fileAllocated.count)"), ("folder_arrays_mb", mb(m.folders)),
            ("names_mb", mb(m.names)), ("file_arrays_mb", mb(m.files)),
            ("kept_bytes", "\(arena.fileAllocated.reduce(0, +))"),
        ])
    if browse { print(browseArena(arena)) }
    printReleased { arena = Arena(root: "", policy: policy) }
}

/// The footprint given back when the tree alone is released: what it held, apart from the scan's freed temporaries
/// that malloc keeps.
func printReleased(_ release: () -> Void) {
    malloc_zone_pressure_relief(nil, 0)
    let held = footprint().current
    let heldHeap = heapInUse()
    release()
    malloc_zone_pressure_relief(nil, 0)
    let after = footprint().current
    let afterHeap = heapInUse()
    print(
        "{\"released_footprint_mb\": \(mb(Int(held) - Int(after))), \"footprint_after_release_mb\": \(mb(after)), \"tree_heap_mb\": \(mb(heldHeap - afterHeap)), \"heap_in_use_after_release_mb\": \(mb(afterHeap))}"
    )
}

/// Bytes malloc has handed out and not yet been given back, across all zones.
func heapInUse() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
}

// MARK: - A3: a folder's rows, sorted

let rowLimit = 100

/// What the browser does on each drill-down: the folder's subfolders and kept files, sorted by size, the first
/// `rowLimit` named.
@inline(never)
func rows(_ a: Arena, _ f: Int, _ buffer: inout [(UInt64, UInt32)]) -> [String] {
    buffer.removeAll(keepingCapacity: true)
    var c = a.firstChild[f]
    while c != noNode {
        buffer.append((a.allocated[Int(c)], c))
        c = a.nextSibling[Int(c)]
    }
    if !a.fileStart.isEmpty {
        let s = Int(a.fileStart[f])
        for j in s..<s + Int(a.fileCount[f]) { buffer.append((a.fileAllocated[j], UInt32(j) | 0x8000_0000)) }
    }
    buffer.sort { $0.0 > $1.0 }
    return buffer.prefix(rowLimit).map { row in
        row.1 & 0x8000_0000 != 0 ? a.fileName(Int(row.1 & 0x7FFF_FFFF)) : a.name(Int(row.1))
    }
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
}

func browseArena(_ a: Arena) -> String {
    var buffer: [(UInt64, UInt32)] = []
    var times: [Double] = []
    times.reserveCapacity(a.count)
    var biggest = 0
    var biggestRows = -1
    var sink = 0
    let total0 = now()
    for f in 0..<a.count {
        let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let r = rows(a, f, &buffer)
        times.append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1000)
        sink &+= r.count
        if buffer.count > biggestRows {
            biggestRows = buffer.count
            biggest = f
        }
    }
    let total = now() - total0
    times.sort()
    var reps: [Double] = []
    for _ in 0..<21 {
        let t = now()
        sink &+= rows(a, biggest, &buffer).count
        reps.append((now() - t) * 1e6)
    }
    reps.sort()
    var rootReps: [Double] = []
    for _ in 0..<21 {
        let t = now()
        sink &+= rows(a, 0, &buffer).count
        rootReps.append((now() - t) * 1e6)
    }
    rootReps.sort()
    // The "biggest files" view: the top 100 kept files of the whole tree.
    var topReps: [Double] = []
    for _ in 0..<5 {
        let t = now()
        var top: [(UInt64, Int)] = []
        var floor: UInt64 = 0
        for j in 0..<a.fileAllocated.count where a.fileAllocated[j] >= floor {
            top.append((a.fileAllocated[j], j))
            if top.count >= 400 {
                top.sort { $0.0 > $1.0 }
                top.removeLast(top.count - 100)
                floor = top.last!.0
            }
        }
        top.sort { $0.0 > $1.0 }
        sink &+= top.prefix(100).count
        topReps.append((now() - t) * 1e3)
    }
    topReps.sort()
    return String(
        format:
            "{\"browse\": \"arena\", \"all_folders_s\": %.3f, \"per_folder_us_p50\": %.2f, \"p99\": %.2f, \"max\": %.1f, \"biggest_folder_rows\": %d, \"biggest_folder_us_median\": %.1f, \"root_rows\": %d, \"root_us_median\": %.1f, \"top100_files_ms_median\": %.2f, \"sink\": %d}",
        total, percentile(times, 0.5), percentile(times, 0.99), times.last ?? 0, biggestRows, reps[10],
        a.childCount(0) + (a.fileStart.isEmpty ? 0 : Int(a.fileCount[0])), rootReps[10], topReps[2], sink)
}

func browseStrings(_ folders: [DiskFolder]) -> String {
    var times: [Double] = []
    var biggest = 0
    var sink = 0
    for f in folders.indices {
        let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let sorted = folders[f].children.sorted { folders[$0].allocatedBytes > folders[$1].allocatedBytes }
        sink &+= sorted.prefix(rowLimit).map { folders[$0].name }.count
        times.append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1000)
        if folders[f].children.count > folders[biggest].children.count { biggest = f }
    }
    times.sort()
    var reps: [Double] = []
    for _ in 0..<21 {
        let t = now()
        let sorted = folders[biggest].children.sorted { folders[$0].allocatedBytes > folders[$1].allocatedBytes }
        sink &+= sorted.prefix(rowLimit).map { folders[$0].name }.count
        reps.append((now() - t) * 1e6)
    }
    reps.sort()
    return String(
        format:
            "{\"browse\": \"strings\", \"per_folder_us_p50\": %.2f, \"p99\": %.2f, \"biggest_folder_rows\": %d, \"biggest_folder_us_median\": %.1f, \"sink\": %d}",
        percentile(times, 0.5), percentile(times, 0.99), folders[biggest].children.count, reps[10], sink)
}

extension Arena {
    func childCount(_ f: Int) -> Int {
        var n = 0
        var c = firstChild[f]
        while c != noNode {
            n += 1
            c = nextSibling[Int(c)]
        }
        return n
    }
}
