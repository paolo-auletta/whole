// Part B: FSEvents replay volume (B1), what it reports under protected folders (B3), and the correctness test (B2).

import CTreeShim
import CoreServices
import Darwin
import Foundation
import Synchronization

let evMustScan = UInt32(kFSEventStreamEventFlagMustScanSubDirs)
let evUserDropped = UInt32(kFSEventStreamEventFlagUserDropped)
let evKernelDropped = UInt32(kFSEventStreamEventFlagKernelDropped)
let evIdsWrapped = UInt32(kFSEventStreamEventFlagEventIdsWrapped)
let evHistoryDone = UInt32(kFSEventStreamEventFlagHistoryDone)
let evRootChanged = UInt32(kFSEventStreamEventFlagRootChanged)
let evMount = UInt32(kFSEventStreamEventFlagMount)
let evUnmount = UInt32(kFSEventStreamEventFlagUnmount)
let trackedFlags: [(String, UInt32)] = [
    ("MustScanSubDirs", evMustScan), ("UserDropped", evUserDropped), ("KernelDropped", evKernelDropped),
    ("EventIdsWrapped", evIdsWrapped), ("RootChanged", evRootChanged), ("Mount", evMount), ("Unmount", evUnmount),
]
/// Any of these means the stream can't be trusted: rescan everything.
let evFullRescan = evUserDropped | evKernelDropped | evIdsWrapped | evRootChanged

func normalize(_ path: String) -> String {
    var p = path
    if p.hasPrefix("/System/Volumes/Data/") { p.removeFirst("/System/Volumes/Data".count) }
    while p.utf8.count > 1 && p.hasSuffix("/") { p.removeLast() }
    return p
}

struct EventSummary {
    var events = 0
    /// Normalized directory path → its events' flags, OR'd.
    var dirs: [String: UInt32] = [:]
    var flagCounts: [UInt32: Int] = [:]
    var historyDone = false
    var sawMarker = false
    var seconds = 0.0
    var maxID: UInt64 = 0
    var timedOut = false

    var flagText: String {
        trackedFlags.map { "\($0.0)=\(flagCounts[$0.1] ?? 0)" }.joined(separator: " ")
    }
}

final class Collector: @unchecked Sendable {
    var summary = EventSummary()
    let semaphore = DispatchSemaphore(value: 0)
    let marker: String?
    let waitsForHistory: Bool
    let live: ((String, UInt32) -> Void)?
    var signalled = false
    /// Count events and flags only (no path strings): how fast fseventsd itself replays.
    var countOnly = false

    init(marker: String?, waitsForHistory: Bool, live: ((String, UInt32) -> Void)? = nil) {
        self.marker = marker
        self.waitsForHistory = waitsForHistory
        self.live = live
    }

    func handle(path: UnsafePointer<CChar>, flags: UInt32, id: UInt64) {
        if flags & evHistoryDone != 0 {
            summary.historyDone = true
            check()
            return
        }
        if countOnly {
            summary.events += 1
            for (_, bit) in trackedFlags where flags & bit != 0 { summary.flagCounts[bit, default: 0] += 1 }
            return
        }
        let p = normalize(String(cString: path))
        summary.events += 1
        summary.dirs[p, default: 0] |= flags
        for (_, bit) in trackedFlags where flags & bit != 0 { summary.flagCounts[bit, default: 0] += 1 }
        summary.maxID = max(summary.maxID, id)
        if let marker, p == marker { summary.sawMarker = true }
        live?(p, flags)
        check()
    }

    private func check() {
        guard !signalled, waitsForHistory else { return }
        if summary.historyDone && (marker == nil || summary.sawMarker) {
            signalled = true
            semaphore.signal()
        }
    }
}

let streamCallback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
    let collector = Unmanaged<Collector>.fromOpaque(info!).takeUnretainedValue()
    let p = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
    for i in 0..<count { collector.handle(path: p[i], flags: flags[i], id: ids[i]) }
}

final class EventStream {
    let stream: FSEventStreamRef
    let queue = DispatchQueue(label: "disktree.fsevents")
    let collector: Collector

    init(paths: [String], since: FSEventStreamEventId, latency: Double, flags: UInt32, collector: Collector) {
        self.collector = collector
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(collector).toOpaque(), retain: nil, release: nil,
            copyDescription: nil)
        guard
            let s = FSEventStreamCreate(
                kCFAllocatorDefault, streamCallback, &context, paths as CFArray, since, latency,
                FSEventStreamCreateFlags(flags))
        else { fail("FSEventStreamCreate failed") }
        stream = s
        FSEventStreamSetDispatchQueue(stream, queue)
    }

    func start() { guard FSEventStreamStart(stream) else { fail("FSEventStreamStart failed") } }

    func stop() -> EventSummary {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return queue.sync { collector.summary }
    }
}

/// Replays `paths` since `since` until HistoryDone (and the marker directory's event, when given).
func replay(
    paths: [String], since: UInt64, flags: UInt32, marker: String? = nil, timeout: Double = 900, latency: Double = 0,
    countOnly: Bool = false
) -> EventSummary {
    let collector = Collector(marker: marker, waitsForHistory: true)
    collector.countOnly = countOnly
    let stream = EventStream(paths: paths, since: since, latency: latency, flags: flags, collector: collector)
    let start = now()
    stream.start()
    let result = collector.semaphore.wait(timeout: .now() + timeout)
    let seconds = now() - start
    var summary = stream.stop()
    summary.seconds = seconds
    summary.timedOut = result == .timedOut
    return summary
}

func fnv(_ s: String) -> String {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in s.utf8 {
        h ^= UInt64(b)
        h = h &* 0x100_0000_01b3
    }
    return String(h, radix: 16)
}

func uuidHash(_ device: Int32) -> String {
    guard let uuid = FSEventsCopyUUIDForDevice(dev_t(device)) else { return "none" }
    return fnv(CFUUIDCreateString(nil, uuid) as String)
}

// MARK: - B1: event ids

let windows: [(String, Double)] = [("1h", 3600), ("24h", 86_400), ("7d", 604_800)]

func runFSEventIDs() {
    let home = NSHomeDirectory()
    let (device, _) = deviceAndInode(home)
    let current = FSEventsGetCurrentEventId()
    let nowAbs = CFAbsoluteTimeGetCurrent()
    print("current id: \(current)")
    for (label, s) in [("now", 0.0)] + windows + [("30d", 2_592_000.0)] {
        let id = FSEventsGetLastEventIdForDeviceBeforeTime(dev_t(device), nowAbs - s)
        print("last id before \(label): \(id)  (current - id = \(Int64(bitPattern: current &- id)))")
    }
    print("device UUID hash: \(uuidHash(device)) (stable across calls: \(uuidHash(device) == uuidHash(device)))")
    for (label, p) in [("/", "/"), ("/System/Volumes/Data", "/System/Volumes/Data"), ("~", home)] {
        let (d, _) = deviceAndInode(p)
        let ids = [0.0, 60, 3600, 86_400].map { FSEventsGetLastEventIdForDeviceBeforeTime(dev_t(d), nowAbs - $0) }
        print("device of \(label): \(d), last ids before now/1m/1h/24h: \(ids), uuid: \(uuidHash(d))")
    }
}

// MARK: - B1/B3: change volume against the real tree

/// Protected roots under the home (WholeKit `ProtectedRoots.homeFolders` and `homeContainers`).
let protectedHomeFolders = [
    "Desktop", "Documents", "Downloads", ".Trash",
    "Library/Mobile Documents", "Library/CloudStorage",
    "Library/Mail", "Library/Messages", "Library/Safari", "Library/Cookies", "Library/Calendars",
    "Library/Reminders", "Library/HomeKit", "Library/IdentityServices", "Library/Accounts", "Library/Sharing",
    "Library/Suggestions", "Library/PersonalizationPortrait", "Library/Metadata/CoreSpotlight", "Library/Biome",
    "Library/DuetExpertCenter", "Library/Assistant", "Library/Autosave Information", "Library/Trial",
    "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
    "Library/Application Support/CallHistoryTransactions", "Library/Application Support/com.apple.TCC",
    "Library/Application Support/MobileSync", "Library/Application Support/Knowledge",
    "Library/Application Support/FaceTime", "Library/Application Support/FileProvider",
]
let protectedHomeContainers = ["Library/Containers", "Library/Group Containers", "Library/Daemon Containers"]

/// The protected root a relative path is at or below: a home folder, or "<containers>/*" (one app's container),
/// with the root's own relative path. Nil when it isn't protected.
func protectedRoot(of rel: String) -> (label: String, root: String)? {
    let lower = rel.lowercased()
    for f in protectedHomeFolders {
        let l = f.lowercased()
        if lower == l || lower.hasPrefix(l + "/") { return (f, f) }
    }
    for c in protectedHomeContainers {
        let l = c.lowercased()
        if lower.hasPrefix(l + "/") {
            let rest = rel.dropFirst(c.count + 1)
            let first = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            return (c + "/*", c + "/" + first)
        }
    }
    return nil
}

func runFSEventVolume(root: String, outDir: String, threads: Int, windows: [(String, UInt64)]) {
    let (device, _) = deviceAndInode(root)
    try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let nowAbs = CFAbsoluteTimeGetCurrent()
    let current = FSEventsGetCurrentEventId()
    let apiIDs = [3600.0, 86_400, 604_800].map { FSEventsGetLastEventIdForDeviceBeforeTime(dev_t(device), nowAbs - $0) }
    print("current id \(current), FSEventsGetLastEventIdForDeviceBeforeTime(1 h, 24 h, 7 d): \(apiIDs)")
    let sinceIDs = windows.map { $0.1 }
    let t0 = now()
    let scanStartUnix = Date().timeIntervalSince1970
    let (arena, stats) = scanArena(root: root, policy: FilePolicy(), threads: threads)
    print(
        "full scan (classification tree): \(String(format: "%.1f", now() - t0)) s, \(arena.count) folders, \(stats.files) files, refused \(stats.refusedFolders)"
    )

    for (w, (label, _)) in windows.enumerated() {
        var variants: [(String, UInt32, Double)] = [("none", UInt32(kFSEventStreamCreateFlagNone), 0)]
        if w == 0 {
            variants.append(
                ("watchroot+nodefer", UInt32(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer), 0))
            variants.append(("none latency=1", UInt32(kFSEventStreamCreateFlagNone), 1))
        }
        var summary = EventSummary()
        for (name, flags, latency) in variants {
            let s = replay(paths: [root], since: sinceIDs[w], flags: flags, latency: latency)
            print(
                "[\(label) \(name)] events=\(s.events) dirs=\(s.dirs.count) replay_s=\(String(format: "%.2f", s.seconds)) historyDone=\(s.historyDone) timedOut=\(s.timedOut) \(s.flagText)"
            )
            if name == "none" { summary = s }
        }

        // Classify every changed directory against the tree.
        var outside = 0
        var notInTree = 0
        var existsButMissing = 0
        var existsButMissingListedParent = 0
        var bornAfterScan = 0
        var unreadable = 0
        var relist: [(String, UInt64, Bool)] = []
        var mustScan = 0
        var mustScanFolders = 0
        var protectedDirs: [String: Int] = [:]
        var protectedRoots: [String: Set<String>] = [:]
        var protectedInTree = 0
        var protectedUnlisted: Set<String> = []
        for (path, flags) in summary.dirs {
            let rel: String
            if path == root {
                rel = ""
            } else if path.hasPrefix(root + "/") {
                rel = String(path.dropFirst(root.count + 1))
            } else {
                outside += 1
                continue
            }
            if let p = protectedRoot(of: rel) {
                protectedDirs[p.label, default: 0] += 1
                protectedRoots[p.label, default: []].insert(p.root)
                if let r = arena.lookup(p.root), arena.flags[r] & folderListingFailed != 0 {
                    protectedUnlisted.insert(p.root)
                }
            }
            guard let node = arena.lookup(rel) else {
                notInTree += 1
                // Still there, outside the protected roots, born before the scan, with its parent listed: the
                // tree should have had it (a path-matching bug, or a folder the walk skips: other volume, iCloud).
                if protectedRoot(of: rel) == nil {
                    var st = stat()
                    if lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
                        let born = Double(st.st_birthtimespec.tv_sec)
                        if born < scanStartUnix {
                            existsButMissing += 1
                            let parentRel = (rel as NSString).deletingLastPathComponent
                            if let pn = arena.lookup(parentRel), arena.flags[pn] & folderUnreadable == 0 {
                                existsButMissingListedParent += 1
                            }
                        } else {
                            bornAfterScan += 1
                        }
                    }
                }
                continue
            }
            if protectedRoot(of: rel) != nil { protectedInTree += 1 }
            if arena.flags[node] & folderListingFailed != 0 {
                unreadable += 1
                continue
            }
            let recursive = flags & evMustScan != 0
            if recursive {
                mustScan += 1
                // Folders below it, which a recursive relist reads again.
                var stack = [node]
                while let n = stack.popLast() {
                    mustScanFolders += 1
                    var c = arena.firstChild[n]
                    while c != noNode {
                        stack.append(Int(c))
                        c = arena.nextSibling[Int(c)]
                    }
                }
            }
            relist.append((arena.path(node), arena.fileID[node], recursive))
        }
        print(
            "[\(label)] classified: relist=\(relist.count) (MustScanSubDirs \(mustScan), \(mustScanFolders) folders below them) notInTree=\(notInTree) (of which still on disk outside protected roots: born before the scan \(existsButMissing), with a listed parent \(existsButMissingListedParent); born after \(bornAfterScan)) unlistable=\(unreadable) outsideRoot=\(outside)"
        )
        let unlisted = protectedUnlisted.count
        print(
            "[\(label)] protected: dirs with events \(protectedDirs.values.reduce(0, +)) under \(protectedRoots.values.reduce(0) { $0 + $1.count }) roots; of those dirs in the tree \(protectedInTree); roots the scan couldn't list but with events: \(unlisted)"
        )
        for (k, v) in protectedDirs.sorted(by: { $0.value > $1.value }) {
            let roots = protectedRoots[k]!
            let blocked = roots.filter { protectedUnlisted.contains($0) }.count
            print("    \(k): \(v) dirs, \(roots.count) roots (\(blocked) unlistable by the scan)")
        }
        var text = "# device \(device)\n"
        for (path, fileID, recursive) in relist { text += "\(recursive ? 1 : 0)\t\(fileID)\t\(path)\n" }
        try! text.write(toFile: outDir + "/relist-\(label).tsv", atomically: true, encoding: .utf8)
    }
}

func runRelist(listFile: String, threads: Int) {
    let text = try! String(contentsOfFile: listFile, encoding: .utf8)
    var device: Int32 = 0
    var items: [WorkItem] = []
    for line in text.split(separator: "\n") {
        if line.hasPrefix("# device ") {
            device = Int32(line.dropFirst(9))!
            continue
        }
        let parts = line.split(separator: "\t", maxSplits: 2)
        items.append(WorkItem(path: String(parts[2]), id: 0, fileID: UInt64(parts[1]), recursive: parts[0] == "1"))
    }
    let recursive = items.filter { $0.recursive }.count
    let start = now()
    let walk = Walk(items: items, firstID: 1, device: device, sink: .count, threads: threads)
    let outputs = walk.run()
    let seconds = now() - start
    var stats = Stats()
    for o in outputs { stats.merge(o.stats) }
    print(
        "{\"relist\": \"\((listFile as NSString).lastPathComponent)\", \"items\": \(items.count), \"recursive\": \(recursive), \"seconds\": \(String(format: "%.2f", seconds)), \"entries\": \(stats.entries), \"subfolders_seen\": \(stats.folders), \"files\": \(stats.files), \"refused\": \(stats.refusedFolders), \"failed\": \(stats.failedReads)}"
    )
}

// MARK: - B2: correctness in a scratch folder

func runReplayChild(since: UInt64, path: String) {
    let (device, _) = deviceAndInode(path)
    let s = replay(paths: [path], since: since, flags: UInt32(kFSEventStreamCreateFlagNone), marker: path + "/marker")
    let rel = s.dirs.keys.map { $0 == path ? "." : String($0.dropFirst(path.count + 1)) }.sorted()
    print(
        "{\"events\": \(s.events), \"dirs\": \(rel.count), \"dirs_hash\": \"\(fnv(rel.joined(separator: "\n")))\", \"uuid_hash\": \"\(uuidHash(device))\", \"flags\": \"\(s.flagText)\", \"timed_out\": \(s.timedOut)}"
    )
}

func applyEvents(_ a: inout Arena, events: EventSummary, checkIdentity: Bool, threads: Int) -> ApplyStats {
    let start = now()
    var stats = ApplyStats()
    let root = a.root
    var dirs: [(String, UInt32)] = []
    var anyFull = false
    for (p, f) in events.dirs {
        if f & evFullRescan != 0 { anyFull = true }
        if p == root {
            dirs.append(("", f))
        } else if p.hasPrefix(root + "/") {
            dirs.append((String(p.dropFirst(root.count + 1)), f))
        }
    }
    let (device, _) = deviceAndInode(root)
    if anyFull || dirs.contains(where: { $0.0.isEmpty && $0.1 & evMustScan != 0 }) {
        a = scanArena(root: root, policy: a.policy, threads: threads).0
        stats.fullRescan = true
        stats.seconds = now() - start
        return stats
    }
    // Parents before children: a parent's relist drops or adds whole subfolders first.
    dirs.sort { ($0.0.split(separator: "/").count, $0.0) < ($1.0.split(separator: "/").count, $1.0) }
    for (rel, f) in dirs {
        guard let node = a.lookup(rel) else {
            stats.missing += 1
            continue
        }
        if f & evMustScan != 0 {
            a.rescanSubtree(node, threads: threads)
            stats.subtreesRescanned += 1
            continue
        }
        a.relist(node, device: device, checkIdentity: checkIdentity, threads: threads, stats: &stats)
    }
    stats.seconds = now() - start
    return stats
}

func runFSEventTest(threads: Int) {
    guard whole_scan_disable_materialization() else { fail("could not turn iCloud materialization off") }
    let home = NSHomeDirectory()
    let token = String(UInt64.random(in: 0..<UInt64.max), radix: 16)
    let base = home + "/.whole-tree-spike-" + token
    let shown = "~/.whole-tree-spike-" + token
    let fm = FileManager.default
    guard !fm.fileExists(atPath: base) else { fail("scratch exists") }
    let tree = base + "/tree"
    let outside = base + "/outside"
    func inScratch(_ p: String) -> String {
        precondition(p.hasPrefix(base + "/"), "outside the scratch folder")
        return p
    }
    func mkdir(_ p: String) { try! fm.createDirectory(atPath: inScratch(p), withIntermediateDirectories: true) }
    func write(_ p: String, _ size: Int) {
        guard fm.createFile(atPath: inScratch(p), contents: Data(repeating: 0x61, count: size)) else { fail("write") }
    }
    func append(_ p: String, _ size: Int) {
        let h = FileHandle(forWritingAtPath: inScratch(p))!
        h.seekToEndOfFile()
        h.write(Data(repeating: 0x62, count: size))
        h.closeFile()
    }
    func move(_ a: String, _ b: String) {
        guard rename(inScratch(a), inScratch(b)) == 0 else { fail("rename: \(String(cString: strerror(errno)))") }
    }
    func remove(_ p: String) { try! fm.removeItem(atPath: inScratch(p)) }
    print("scratch: \(shown)")
    defer {
        try? fm.removeItem(atPath: base)
        print("scratch removed: \(!fm.fileExists(atPath: base))")
    }

    // Setup.
    for d in ["a/a1", "a/a2", "b/sub", "c", "keep/out/deep", "swapA", "swapB", "during1", "trunc", "many"] {
        mkdir(tree + "/" + d)
    }
    mkdir(outside + "/o1/sub")
    mkdir(base + "/marker")
    mkdir(base + "/lat")
    write(tree + "/a/a1/f1", 10_000)
    for i in 1...5 { write(tree + "/a/a2/x\(i)", i * 20_000) }
    write(tree + "/b/f", 50_000)
    write(tree + "/b/sub/s1", 2_000_000)
    write(tree + "/c/c1", 1_000)
    write(tree + "/keep/out/o", 300_000)
    write(tree + "/keep/out/deep/d", 5_000)
    write(tree + "/swapA/big", 3_000_000)
    write(tree + "/swapB/small", 4_000)
    write(tree + "/swapB/s2", 9_000)
    write(tree + "/during1/f.bin", 10_000)
    write(tree + "/trunc/t", 5_000_000)
    for i in 0..<30 { write(tree + "/many/m\(i)", (i % 7) * 7_000 + 1) }
    write(outside + "/o1/f", 100_000)
    write(outside + "/o1/sub/g", 20_000)

    let (device, _) = deviceAndInode(base)
    let uuid0 = uuidHash(device)
    let policy = FilePolicy("top5+min1m")!

    // The id comes before the scan, so changes made during the scan are replayed too.
    let id0 = FSEventsGetCurrentEventId()
    let hookFired = Atomic<Bool>(false)
    let t0 = now()
    let (scanned, _) = scanArena(
        root: tree, policy: policy, threads: threads,
        hook: { path in
            // After during1 is listed (and so after the root): changes the scan can't see.
            guard path == tree + "/during1", !hookFired.exchange(true, ordering: .relaxed) else { return }
            append(tree + "/during1/f.bin", 200_000)
            write(tree + "/during1/late.bin", 30_000)
            mkdir(tree + "/during-new")
            write(tree + "/during-new/n", 40_000)
        })
    print("scan: \(scanned.count) folders in \(String(format: "%.3f", now() - t0)) s, mid-scan hook fired: \(hookFired.load(ordering: .relaxed))")

    // The changes.
    let opsStart = now()
    for i in 1...5 { write(tree + "/b/new\(i)", i * i * 200_000) }  // create
    append(tree + "/a/a1/f1", 1_000_000)  // append
    remove(tree + "/a/a2/x1")  // delete files
    remove(tree + "/a/a2/x2")
    move(tree + "/b/f", tree + "/b/f-renamed")  // rename a file
    move(tree + "/a/a2", tree + "/c/a2-moved")  // move a folder within
    move(tree + "/keep/out", outside + "/out")  // move a folder out
    move(outside + "/o1", tree + "/o1-in")  // move a folder in
    move(tree + "/swapA", tree + "/swap-tmp")  // swap two folders' names
    move(tree + "/swapB", tree + "/swapA")
    move(tree + "/swap-tmp", tree + "/swapB")
    var deep = tree + "/deep"
    for level in 0..<64 { deep += "/l\(level)" }
    mkdir(deep)  // deep nesting
    write(deep + "/bottom", 12_000)
    remove(tree + "/b/sub")  // delete a folder
    let t = open(tree + "/trunc/t", O_WRONLY | O_NOFOLLOW)  // truncate
    ftruncate(t, 1_000_000)
    close(t)
    mkdir(tree + "/burst")
    let burstStart = now()
    for i in 0..<10_000 { write(tree + "/burst/f\(i)", 100) }  // burst
    print("ops: \(String(format: "%.2f", now() - opsStart)) s (burst of 10k files \(String(format: "%.2f", now() - burstStart)) s)")
    write(base + "/marker/done", 1)

    // Replay since the id saved before the scan.
    let events = replay(paths: [base], since: id0, flags: UInt32(kFSEventStreamCreateFlagNone), marker: base + "/marker")
    let treeDirs = events.dirs.keys.filter { $0 == tree || $0.hasPrefix(tree + "/") }
    print(
        "replay: events=\(events.events) dirs=\(events.dirs.count) (under tree \(treeDirs.count)) \(String(format: "%.3f", events.seconds)) s timedOut=\(events.timedOut) \(events.flagText)"
    )

    print(
        "mid-scan changes replayed: during1 \(events.dirs[tree + "/during1"] != nil), the root (new folder) \(events.dirs[tree] != nil), during-new \(events.dirs[tree + "/during-new"] != nil); burst folder \(events.dirs[tree + "/burst"].map { "flags \($0)" } ?? "missing"), deepest folder \(events.dirs[deep] != nil)"
    )

    // Incremental update, then a fresh scan to compare with.
    var incremental = scanned
    let applied = applyEvents(&incremental, events: events, checkIdentity: true, threads: threads)
    var noIdentity = scanned
    let appliedNoIdentity = applyEvents(&noIdentity, events: events, checkIdentity: false, threads: threads)
    let freshStart = now()
    let (fresh, _) = scanArena(root: tree, policy: policy, threads: threads)
    let freshSeconds = now() - freshStart
    print(
        "apply: relisted=\(applied.relisted) dropped=\(applied.dropped) grafted=\(applied.grafted) rescannedSubtrees=\(applied.subtreesRescanned) missing=\(applied.missing) full=\(applied.fullRescan) \(String(format: "%.3f", applied.seconds)) s; fresh scan \(String(format: "%.3f", freshSeconds)) s"
    )
    print("totals: fresh alloc=\(fresh.allocated[0]) files=\(fresh.files[0]) folders=\(fresh.folderMap().count)")
    print("        incremental alloc=\(incremental.allocated[0]) files=\(incremental.files[0]) folders=\(incremental.folderMap().count)")
    print("        stale scan alloc=\(scanned.allocated[0]) files=\(scanned.files[0])")
    for (label, tree) in [("stale scan", scanned), ("incremental", incremental), ("incremental, no file-id check", noIdentity)] {
        let c = compareTrees(tree, fresh)
        print("compare \(label) vs fresh: mismatched=\(c.mismatched) onlyInIt=\(c.onlyInFirst) onlyInFresh=\(c.onlyInSecond)")
        for e in c.examples.prefix(3) { print("    \(e)") }
    }
    _ = appliedNoIdentity

    // The same replay from a new process, from the saved id.
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    child.arguments = ["replay", String(id0), base]
    let pipe = Pipe()
    child.standardOutput = pipe
    try! child.run()
    child.waitUntilExit()
    let childOut = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let rel = events.dirs.keys.map { $0 == base ? "." : String($0.dropFirst(base.count + 1)) }.sorted()
    print("new process replay: \(childOut.trimmingCharacters(in: .whitespacesAndNewlines))")
    print("this process: dirs=\(rel.count) dirs_hash=\(fnv(rel.joined(separator: "\n"))) uuid_hash=\(uuid0) (now \(uuidHash(device)))")

    // Latency of a live stream: a change to its event.
    func latency(_ label: String, latency: Double, flags: UInt32, trials: Int, gap: Double) {
        let lock = NSCondition()
        var seen = false
        let collector = Collector(marker: nil, waitsForHistory: false) { path, _ in
            if path == base + "/lat" {
                lock.lock()
                seen = true
                lock.signal()
                lock.unlock()
            }
        }
        let stream = EventStream(
            paths: [base + "/lat"], since: UInt64(kFSEventStreamEventIdSinceNow), latency: latency, flags: flags,
            collector: collector)
        stream.start()
        Thread.sleep(forTimeInterval: 0.5)
        var times: [Double] = []
        for i in 0..<trials {
            lock.lock()
            seen = false
            lock.unlock()
            let t = now()
            write(base + "/lat/\(label)-\(i)", 10)
            lock.lock()
            while !seen { if !lock.wait(until: Date().addingTimeInterval(5)) { break } }
            lock.unlock()
            times.append((now() - t) * 1000)
            Thread.sleep(forTimeInterval: gap)
        }
        _ = stream.stop()
        times.sort()
        print(
            "latency [\(label)]: median \(String(format: "%.1f", times[times.count / 2])) ms, min \(String(format: "%.1f", times.first!)) ms, max \(String(format: "%.1f", times.last!)) ms (\(trials) trials)"
        )
    }
    latency("latency=0 nodefer", latency: 0, flags: UInt32(kFSEventStreamCreateFlagNoDefer), trials: 20, gap: 0.1)
    latency("latency=0", latency: 0, flags: UInt32(kFSEventStreamCreateFlagNone), trials: 10, gap: 0.1)
    latency("latency=1 nodefer", latency: 1, flags: UInt32(kFSEventStreamCreateFlagNoDefer), trials: 5, gap: 1.5)
    latency("latency=1", latency: 1, flags: UInt32(kFSEventStreamCreateFlagNone), trials: 5, gap: 1.5)

    // WatchRoot: the watched root itself renamed away and back.
    let rootIDBefore = FSEventsGetCurrentEventId()
    let rootCollector = Collector(marker: nil, waitsForHistory: false)
    let rootStream = EventStream(
        paths: [tree], since: UInt64(kFSEventStreamEventIdSinceNow), latency: 0,
        flags: UInt32(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer), collector: rootCollector)
    rootStream.start()
    Thread.sleep(forTimeInterval: 0.5)
    move(tree, base + "/tree-moved")
    Thread.sleep(forTimeInterval: 1)
    move(base + "/tree-moved", tree)
    Thread.sleep(forTimeInterval: 1)
    let live = rootStream.stop()
    print("watchroot live: events=\(live.events) \(live.flagText)")
    let replayed = replay(
        paths: [tree], since: rootIDBefore,
        flags: UInt32(kFSEventStreamCreateFlagWatchRoot), timeout: 30)
    print("watchroot replay: events=\(replayed.events) \(replayed.flagText) timedOut=\(replayed.timedOut)")
    let plain = replay(paths: [base], since: rootIDBefore, flags: UInt32(kFSEventStreamCreateFlagNone), timeout: 30)
    let baseFlags = plain.dirs[base] ?? 0
    print("parent replay after the root's rename: events=\(plain.events), parent dir reported: \(plain.dirs[base] != nil) flags=\(baseFlags)")
}

/// How fast a replay is when the callback does nothing but count.
func runReplaySpeed(since: UInt64, root: String) {
    for countOnly in [true, false] {
        let s = replay(paths: [root], since: since, flags: UInt32(kFSEventStreamCreateFlagNone), countOnly: countOnly)
        print(
            "replay since \(since) countOnly=\(countOnly): events=\(s.events) dirs=\(s.dirs.count) \(String(format: "%.2f", s.seconds)) s (\(String(format: "%.0f", Double(s.events) / s.seconds)) events/s) \(s.flagText)"
        )
    }
}
