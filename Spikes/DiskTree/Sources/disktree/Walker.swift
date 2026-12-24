// The walker: WholeKit's DiskScanner rules (getattrlistbulk only, materialization off per thread and checked, iCloud-only
// entries skipped before any call on them, O_NOFOLLOW_ANY opens, an fstat check of volume and file id after each open,
// no other volumes, hard links once), on owned threads, with a pluggable sink for what it keeps.

import CTreeShim
import Darwin
import Foundation
import Synchronization

let directoryType: UInt32 = 2  // VDIR
let bufferSize = 256 * 1024
let noNode = UInt32.max

func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

func fail(_ message: String) -> Never {
    fputs("disktree: \(message)\n", stderr)
    exit(1)
}

// MARK: - File policy

/// Which files a tree keeps: the `topK` biggest of each folder (by allocated size), any file of at least `minBytes`,
/// or all of them.
struct FilePolicy: CustomStringConvertible {
    var topK = 0
    var minBytes = UInt64.max
    var all = false

    var none: Bool { !all && topK == 0 && minBytes == .max }

    @inline(__always) func keeps(rank: Int, size: UInt64) -> Bool { all || rank < topK || size >= minBytes }

    init(topK: Int = 0, minBytes: UInt64 = .max, all: Bool = false) {
        self.topK = topK
        self.minBytes = minBytes
        self.all = all
    }

    /// "none", "all", "top5", "min10m", "top5+min10m".
    init?(_ text: String) {
        if text == "none" { return }
        if text == "all" {
            all = true
            return
        }
        for part in text.split(separator: "+") {
            if part.hasPrefix("top"), let k = Int(part.dropFirst(3)) {
                topK = k
            } else if part.hasPrefix("min"), let b = parseBytes(part.dropFirst(3)) {
                minBytes = b
            } else {
                return nil
            }
        }
    }

    var description: String {
        if all { return "all" }
        if none { return "none" }
        var parts: [String] = []
        if topK > 0 { parts.append("top\(topK)") }
        if minBytes != .max { parts.append("min\(formatSizeShort(minBytes))") }
        return parts.joined(separator: "+")
    }
}

func parseBytes(_ s: Substring) -> UInt64? {
    guard let last = s.last else { return nil }
    let unit: UInt64
    switch last {
    case "k": unit = 1 << 10
    case "m": unit = 1 << 20
    case "g": unit = 1 << 30
    default: return UInt64(s)
    }
    return UInt64(s.dropLast()).map { $0 * unit }
}

func formatSizeShort(_ b: UInt64) -> String {
    if b >= 1 << 30, b % (1 << 30) == 0 { return "\(b >> 30)g" }
    if b >= 1 << 20, b % (1 << 20) == 0 { return "\(b >> 20)m" }
    if b >= 1 << 10, b % (1 << 10) == 0 { return "\(b >> 10)k" }
    return "\(b)"
}

// MARK: - Counters

struct Stats {
    var folders = 0
    var files = 0
    var bytes: UInt64 = 0
    var entries = 0
    var hardLinkDuplicates = 0
    var refusedFolders = 0
    var failedReads = 0
    var iCloudOnlyFiles = 0
    var iCloudOnlyFolders = 0
    var otherVolumes = 0

    mutating func folderError(_ code: Int32) {
        if code == EPERM || code == EACCES { refusedFolders += 1 } else { failedReads += 1 }
    }

    mutating func merge(_ o: Stats) {
        folders += o.folders
        files += o.files
        bytes += o.bytes
        entries += o.entries
        hardLinkDuplicates += o.hardLinkDuplicates
        refusedFolders += o.refusedFolders
        failedReads += o.failedReads
        iCloudOnlyFiles += o.iCloudOnlyFiles
        iCloudOnlyFolders += o.iCloudOnlyFolders
        otherVolumes += o.otherVolumes
    }
}

/// Hard-linked files seen so far (one volume, so the inode is enough).
final class LinkSet: @unchecked Sendable {
    private let set = Mutex<Set<UInt64>>([])
    func firstSeen(_ id: UInt64) -> Bool { set.withLock { $0.insert(id).inserted } }
}

// MARK: - Reading one folder

/// One worker's buffers. Reads one folder the way DiskScanner does.
struct Reader {
    let buffer: UnsafeMutableRawPointer
    let found: UnsafeMutablePointer<WholeScanEntry>

    init() {
        buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        found = UnsafeMutablePointer<WholeScanEntry>.allocate(capacity: whole_scan_max_entries(bufferSize))
    }

    func free() {
        buffer.deallocate()
        found.deallocate()
    }

    /// Lists `path`: calls `folder` for each subfolder to enter, `file` for each file counted (hard links once), and
    /// `batch` after each getattrlistbulk call. Returns whether the folder could be listed, and whether completely.
    @inline(__always)
    func read(
        path: String, expectedFileID: UInt64?, device: Int32, links: LinkSet, stats: inout Stats,
        folder: (UnsafePointer<CChar>, WholeScanEntry) -> Void, file: (WholeScanEntry) -> Void, batch: () -> Void
    ) -> (listed: Bool, readable: Bool) {
        // O_NOFOLLOW_ANY: no symlink in any component, as DiskScanner.Calls.live.
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            stats.folderError(errno)
            return (false, false)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, expectedFileID.map({ info.st_ino == $0 }) ?? true else {
            stats.failedReads += 1
            return (false, false)
        }
        var readable = true
        while true {
            let count = whole_scan_read(fd, buffer, bufferSize, found, 0)
            if count < 0 {
                stats.folderError(errno)
                return (false, false)
            }
            if count == 0 { break }
            for index in 0..<Int(count) {
                let entry = found[index]
                if entry.error != 0 || !entry.complete {
                    readable = false
                    stats.failedReads += 1
                    continue
                }
                if entry.devid != device {
                    stats.otherVolumes += 1
                    continue
                }
                // iCloud-only: skipped before any call on it.
                if entry.flags & UInt32(SF_DATALESS) != 0 {
                    if entry.objtype == directoryType {
                        stats.iCloudOnlyFolders += 1
                        readable = false
                    } else {
                        stats.iCloudOnlyFiles += 1
                    }
                    continue
                }
                if entry.objtype == directoryType {
                    if entry.mountstatus & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0 {
                        stats.otherVolumes += 1
                        continue
                    }
                    guard let name = entry.name else {
                        readable = false
                        stats.failedReads += 1
                        continue
                    }
                    stats.folders += 1
                    folder(name, entry)
                    continue
                }
                if entry.linkcount > 1 && !links.firstSeen(entry.fileid) {
                    stats.hardLinkDuplicates += 1
                    continue
                }
                stats.files += 1
                stats.bytes += entry.allocsize
                file(entry)
            }
            stats.entries += Int(count)
            batch()
        }
        return (true, readable)
    }
}

// MARK: - Work queue

struct WorkItem {
    var path: String
    var id: Int
    var fileID: UInt64?
    /// False: list this folder only (a relist), don't enter its subfolders.
    var recursive = true
}

/// LIFO of folders still to read, shared by the workers (as DiskScanner's).
final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var stack: [WorkItem]
    private var pending: Int
    private var finished = false

    init(_ items: [WorkItem]) {
        stack = items
        pending = items.count
        finished = items.isEmpty
    }

    func pop() -> WorkItem? {
        condition.lock()
        defer { condition.unlock() }
        while stack.isEmpty && !finished { condition.wait() }
        return stack.popLast()
    }

    func push(_ items: [WorkItem]) {
        condition.lock()
        pending += items.count
        stack.append(contentsOf: items)
        if items.count == 1 { condition.signal() } else { condition.broadcast() }
        condition.unlock()
    }

    func done() {
        condition.lock()
        pending -= 1
        if pending == 0 {
            finished = true
            condition.broadcast()
        }
        condition.unlock()
    }
}

/// Runs `body(i)` for i in 0..<n, each on its own Thread with materialization off (checked), and waits for all.
func runThreads(_ n: Int, _ body: @escaping @Sendable (Int) -> Void) {
    let group = DispatchGroup()
    for i in 0..<n {
        group.enter()
        let thread = Thread {
            guard whole_scan_disable_materialization() else { fail("could not turn iCloud materialization off") }
            body(i)
            group.leave()
        }
        thread.stackSize = 1 << 20
        thread.start()
    }
    group.wait()
}

// MARK: - Sinks and outputs

enum Sink {
    /// Count only (relists).
    case count
    /// Today's DiskFolder records: a Swift String per folder.
    case strings
    /// The compact arena, keeping files by the policy.
    case arena(FilePolicy)
    /// The file size distribution and policy coverage (keeps nothing).
    case dist
}

struct FolderRecord {
    var id: Int
    var parent: Int
    var name: String
}

struct ContentRecord {
    var id: Int
    var bytes: UInt64 = 0
    var files = 0
    var clonedFiles = 0
    var isReadable = true
    var listingFailed = false
}

struct ArenaFolderRecord {
    var id: UInt32
    var parent: UInt32
    var nameOffset: UInt32
    var nameLength: UInt16
    var fileID: UInt64
}

struct ArenaContentRecord {
    var id: UInt32
    var ownBytes: UInt64
    var ownFiles: UInt32
    var clonedFiles: UInt32
    var flags: UInt8
    var fileStart: UInt32
    var fileCount: UInt32
}

/// A file waiting for its folder to be complete, so the folder's top K can be picked.
struct PendingFile {
    var size: UInt64
    var nameOffset: UInt32
    var nameLength: UInt16
    var flags: UInt8
}

let fileFlagCloned: UInt8 = 1

final class WorkerOutput: @unchecked Sendable {
    var stats = Stats()
    var folderRecords: [FolderRecord] = []
    var contentRecords: [ContentRecord] = []
    var arenaFolders: [ArenaFolderRecord] = []
    var arenaContents: [ArenaContentRecord] = []
    var names: [UInt8] = []
    var fileAllocated: [UInt64] = []
    var fileNameOffset: [UInt32] = []
    var fileNameLength: [UInt16] = []
    var fileFlags: [UInt8] = []
    var dist = DistAccumulator()
}

let folderUnreadable: UInt8 = 1
let folderListingFailed: UInt8 = 2
let folderRemoved: UInt8 = 4

// MARK: - The walk

final class Walk: @unchecked Sendable {
    let sink: Sink
    let threads: Int
    let device: Int32
    let queue: WorkQueue
    let nextID: Atomic<Int>
    let links: LinkSet
    /// Called on the worker after each folder is read (the correctness test changes the tree mid-scan with it).
    let hook: (@Sendable (String) -> Void)?

    init(
        items: [WorkItem], firstID: Int, device: Int32, sink: Sink, threads: Int, links: LinkSet = LinkSet(),
        hook: (@Sendable (String) -> Void)? = nil
    ) {
        queue = WorkQueue(items)
        nextID = Atomic(firstID)
        self.device = device
        self.sink = sink
        self.threads = threads
        self.links = links
        self.hook = hook
    }

    var folderCount: Int { nextID.load(ordering: .relaxed) }

    func run() -> [WorkerOutput] {
        let outputs = (0..<threads).map { _ in WorkerOutput() }
        runThreads(threads) { i in self.work(outputs[i]) }
        return outputs
    }

    private func work(_ out: WorkerOutput) {
        let reader = Reader()
        defer { reader.free() }
        var pending: [PendingFile] = []
        var pendingNames: [UInt8] = []
        var distFiles: [(UInt64, UInt16)] = []
        let policy: FilePolicy
        if case .arena(let p) = sink { policy = p } else { policy = FilePolicy() }
        let direct = policy.all || (policy.topK == 0 && policy.minBytes != .max)
        let ranked = !policy.all && policy.topK > 0
        let isArena: Bool
        if case .arena = sink { isArena = true } else { isArena = false }
        let isStrings: Bool
        if case .strings = sink { isStrings = true } else { isStrings = false }
        let isDist: Bool
        if case .dist = sink { isDist = true } else { isDist = false }

        while let item = queue.pop() {
            defer { queue.done() }
            let prefix = item.path.utf8.last == UInt8(ascii: "/") ? item.path : item.path + "/"
            var ownBytes: UInt64 = 0
            var ownFiles = 0
            var cloned = 0
            var subfolders: [WorkItem] = []
            let fileStart = UInt32(out.fileAllocated.count)
            pending.removeAll(keepingCapacity: true)
            pendingNames.removeAll(keepingCapacity: true)
            distFiles.removeAll(keepingCapacity: true)

            let (listed, readable) = reader.read(
                path: item.path, expectedFileID: item.fileID, device: device, links: links, stats: &out.stats,
                folder: { cName, entry in
                    let id = nextID.add(1, ordering: .relaxed).oldValue
                    // Every mode builds the subfolder's path, as DiskScanner does for its work items.
                    let name = String(cString: cName)
                    if isStrings {
                        out.folderRecords.append(FolderRecord(id: id, parent: item.id, name: name))
                    } else if isArena {
                        let length = strlen(cName)
                        let offset = UInt32(out.names.count)
                        cName.withMemoryRebound(to: UInt8.self, capacity: length) {
                            out.names.append(contentsOf: UnsafeBufferPointer(start: $0, count: length))
                        }
                        out.arenaFolders.append(
                            ArenaFolderRecord(
                                id: UInt32(id), parent: UInt32(item.id), nameOffset: offset,
                                nameLength: UInt16(length), fileID: entry.fileid))
                    } else if isDist {
                        out.dist.folderNameBytes += name.utf8.count
                    }
                    if item.recursive {
                        subfolders.append(WorkItem(path: prefix + name, id: id, fileID: entry.fileid))
                    }
                },
                file: { entry in
                    ownBytes += entry.allocsize
                    ownFiles += 1
                    let flags: UInt8 = entry.extflags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 ? fileFlagCloned : 0
                    if flags != 0 { cloned += 1 }
                    if isArena {
                        if direct {
                            guard policy.all || entry.allocsize >= policy.minBytes, let cName = entry.name else { return }
                            let length = strlen(cName)
                            out.fileNameOffset.append(UInt32(out.names.count))
                            cName.withMemoryRebound(to: UInt8.self, capacity: length) {
                                out.names.append(contentsOf: UnsafeBufferPointer(start: $0, count: length))
                            }
                            out.fileNameLength.append(UInt16(length))
                            out.fileAllocated.append(entry.allocsize)
                            out.fileFlags.append(flags)
                        } else if ranked, let cName = entry.name {
                            let length = strlen(cName)
                            let offset = UInt32(pendingNames.count)
                            cName.withMemoryRebound(to: UInt8.self, capacity: length) {
                                pendingNames.append(contentsOf: UnsafeBufferPointer(start: $0, count: length))
                            }
                            pending.append(
                                PendingFile(
                                    size: entry.allocsize, nameOffset: offset, nameLength: UInt16(length), flags: flags))
                        }
                    } else if isDist {
                        distFiles.append((entry.allocsize, UInt16(entry.name.map { strlen($0) } ?? 0)))
                    }
                },
                batch: {
                    if !subfolders.isEmpty {
                        queue.push(subfolders)
                        subfolders.removeAll(keepingCapacity: true)
                    }
                })

            if ranked && !pending.isEmpty {
                // Keep the top K of the folder, and any file over the threshold.
                sortForRanking(&pending, names: pendingNames)
                for (rank, f) in pending.enumerated() where policy.keeps(rank: rank, size: f.size) {
                    out.fileNameOffset.append(UInt32(out.names.count))
                    out.names.append(contentsOf: pendingNames[Int(f.nameOffset)..<Int(f.nameOffset) + Int(f.nameLength)])
                    out.fileNameLength.append(f.nameLength)
                    out.fileAllocated.append(f.size)
                    out.fileFlags.append(f.flags)
                }
            }
            var folderFlags: UInt8 = 0
            if !readable { folderFlags |= folderUnreadable }
            if !listed { folderFlags |= folderListingFailed }
            if isStrings {
                out.contentRecords.append(
                    ContentRecord(
                        id: item.id, bytes: ownBytes, files: ownFiles, clonedFiles: cloned, isReadable: readable,
                        listingFailed: !listed))
            } else if isArena {
                out.arenaContents.append(
                    ArenaContentRecord(
                        id: UInt32(item.id), ownBytes: ownBytes, ownFiles: UInt32(ownFiles), clonedFiles: UInt32(cloned),
                        flags: folderFlags, fileStart: fileStart,
                        fileCount: UInt32(out.fileAllocated.count) - fileStart))
            } else if isDist {
                out.dist.addFolder(&distFiles)
            }
            hook?(item.path)
        }
    }
}

// MARK: - Helpers

func deviceAndInode(_ path: String) -> (Int32, UInt64) {
    var st = stat()
    guard lstat(path, &st) == 0 else { fail("cannot stat the root: \(String(cString: strerror(errno)))") }
    return (st.st_dev, st.st_ino)
}

func footprint() -> (current: UInt64, peak: UInt64) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return (0, 0) }
    return (info.phys_footprint, UInt64(max(info.ledger_phys_footprint_peak, 0)))
}

func mb(_ b: some BinaryInteger) -> String { String(format: "%.1f", Double(b) / 1_048_576) }
