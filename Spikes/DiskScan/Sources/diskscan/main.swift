// Throwaway spike for issue #6. Usage:
//
//   diskscan bulk <root> [--threads N] [--no-extended | --no-privatesize | --no-ext-flags]
//                                                         getattrlistbulk scanner on N owned threads
//   diskscan fm <root>                                    FileManager enumerator, same accounting
//   diskscan whole <root> [--threads N]                   WholeKit's production DiskScanner (#31)
//   diskscan exec -- <command> [args...]                  turn dataless materialization off, then exec
//   diskscan policy                                       print the materialization policy (process, thread)
//
// Every mode is read-only. Byte accounting is allocated size; hard links are counted once (by inode, since
// the scan never leaves the root's volume); symlinks are not followed; other volumes are not entered;
// dataless (iCloud "evicted") items are skipped and never materialized.

import CScanShim
import Darwin
import Foundation
import Synchronization
import WholeKit

// MARK: - Results

struct Stats: Sendable {
    var bytes: UInt64 = 0  // allocated bytes, hard links once
    var privateBytes: UInt64 = 0  // ATTR_CMNEXT_PRIVATESIZE sum ("reclaimable" if deleted)
    var files: UInt64 = 0
    var dirs: UInt64 = 0
    var hardLinkDuplicates: UInt64 = 0
    var mayShareBlocks: UInt64 = 0  // EF_MAY_SHARE_BLOCKS (APFS clones)
    var purgeable: UInt64 = 0  // EF_IS_PURGEABLE
    var datalessSkipped: UInt64 = 0
    var crossVolumeSkipped: UInt64 = 0
    var permissionDenied: UInt64 = 0
    var otherErrors: UInt64 = 0
    var errnos: [Int32: UInt64] = [:]

    mutating func error(_ code: Int32) {
        if code == EPERM || code == EACCES { permissionDenied += 1 } else { otherErrors += 1 }
        errnos[code, default: 0] += 1
    }

    mutating func merge(_ o: Stats) {
        bytes += o.bytes
        privateBytes += o.privateBytes
        files += o.files
        dirs += o.dirs
        hardLinkDuplicates += o.hardLinkDuplicates
        mayShareBlocks += o.mayShareBlocks
        purgeable += o.purgeable
        datalessSkipped += o.datalessSkipped
        crossVolumeSkipped += o.crossVolumeSkipped
        permissionDenied += o.permissionDenied
        otherErrors += o.otherErrors
        for (k, v) in o.errnos { errnos[k, default: 0] += v }
    }

    func report(tool: String, seconds: Double, extra: [String: String] = [:]) {
        var fields: [(String, String)] = [
            ("tool", "\"\(tool)\""),
            ("seconds", String(format: "%.3f", seconds)),
            ("bytes", "\(bytes)"),
            ("private_bytes", "\(privateBytes)"),
            ("files", "\(files)"),
            ("dirs", "\(dirs)"),
            ("hardlink_duplicates", "\(hardLinkDuplicates)"),
            ("may_share_blocks", "\(mayShareBlocks)"),
            ("purgeable", "\(purgeable)"),
            ("dataless_skipped", "\(datalessSkipped)"),
            ("cross_volume_skipped", "\(crossVolumeSkipped)"),
            ("permission_denied", "\(permissionDenied)"),
            ("other_errors", "\(otherErrors)"),
            (
                "errnos",
                "{"
                    + errnos.sorted { $0.key < $1.key }.map { "\"\(String(cString: strerror($0.key)))\": \($0.value)" }
                    .joined(separator: ", ") + "}"
            ),
        ]
        fields += extra.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        print("{" + fields.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}")
    }
}

func now() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}

func lstatOrDie(_ path: String) -> stat {
    var st = stat()
    guard lstat(path, &st) == 0 else {
        fputs("diskscan: cannot stat \(path): \(String(cString: strerror(errno)))\n", stderr)
        exit(1)
    }
    return st
}

// MARK: - getattrlistbulk scanner

/// LIFO of directories still to read, shared by the workers. `pending` counts directories queued or being
/// read; when it drops to zero the scan is over and every waiting worker wakes up and exits.
final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var stack: [String]
    private var pending: Int
    private var finished = false

    init(root: String) {
        stack = [root]
        pending = 1
    }

    func pop() -> String? {
        condition.lock()
        defer { condition.unlock() }
        while stack.isEmpty && !finished { condition.wait() }
        return stack.popLast()
    }

    func push(_ dirs: [String]) {
        condition.lock()
        pending += dirs.count
        stack.append(contentsOf: dirs)
        if dirs.count == 1 { condition.signal() } else { condition.broadcast() }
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

/// A Mutex in a class, so threads can share it.
final class Locked<Value: Sendable>: Sendable {
    let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    func withLock<R>(_ body: (inout Value) -> R) -> R { mutex.withLock { body(&$0) } }
}

let vdirType: UInt32 = 2  // enum vtype in sys/vnode.h
let bufferSize = 256 * 1024
let maxEntries = bufferSize / 24  // smallest possible packed entry is well above 24 bytes

func scanWorker(queue: WorkQueue, rootDev: Int32, extended: Int32, hardLinks: Locked<Set<UInt64>>) -> Stats {
    // Per-thread: nothing this thread does may download an evicted iCloud file or directory.
    guard scan_disable_materialization(1) == 0, scan_materialization_policy(1) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF
    else {
        fputs("diskscan: could not turn off dataless materialization: \(String(cString: strerror(errno)))\n", stderr)
        exit(1)
    }
    var stats = Stats()
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
    let entries = UnsafeMutablePointer<scan_entry>.allocate(capacity: maxEntries)
    defer {
        buffer.deallocate()
        entries.deallocate()
    }

    while let path = queue.pop() {
        defer { queue.done() }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            stats.error(errno)
            continue
        }
        defer { close(fd) }

        while true {
            let n = Int(scan_bulk_read(fd, buffer, bufferSize, entries, Int32(maxEntries), extended))
            if n < 0 {
                stats.error(errno)
                break
            }
            if n == 0 { break }
            var subdirs: [String] = []
            for i in 0..<n {
                let e = entries[i]
                if e.error != 0 {
                    stats.error(Int32(bitPattern: e.error))
                    continue
                }
                if e.devid != rootDev {
                    stats.crossVolumeSkipped += 1
                    continue
                }
                if e.flags & UInt32(SF_DATALESS) != 0 {
                    stats.datalessSkipped += 1
                    continue
                }
                if e.objtype == vdirType {
                    if e.mountstatus & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0 {
                        stats.crossVolumeSkipped += 1
                        continue
                    }
                    stats.dirs += 1
                    stats.bytes += e.allocsize
                    subdirs.append(path + "/" + String(cString: e.name))
                    continue
                }
                // Regular files, symlinks (not followed) and everything else that isn't a directory.
                stats.files += 1
                if e.linkcount > 1 {
                    let first = hardLinks.withLock { $0.insert(e.fileid).inserted }
                    if !first {
                        stats.hardLinkDuplicates += 1
                        continue
                    }
                }
                stats.bytes += e.allocsize
                stats.privateBytes += e.has_privatesize != 0 ? e.privatesize : e.allocsize
                if e.extflags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 { stats.mayShareBlocks += 1 }
                if e.extflags & UInt64(EF_IS_PURGEABLE) != 0 { stats.purgeable += 1 }
            }
            if !subdirs.isEmpty { queue.push(subdirs) }
        }
    }
    return stats
}

func runBulk(root: String, threads: Int, extended: Int32) {
    let rootStat = lstatOrDie(root)
    let start = now()
    let queue = WorkQueue(root: root)
    let hardLinks = Locked<Set<UInt64>>([])
    let total = Locked(Stats())
    let finished = DispatchSemaphore(value: 0)
    // A bounded pool of owned threads: getattrlistbulk and open block, so they stay off the Swift
    // cooperative pool. Results are merged once per thread at the end.
    for _ in 0..<threads {
        let thread = Thread {
            let stats = scanWorker(queue: queue, rootDev: rootStat.st_dev, extended: extended, hardLinks: hardLinks)
            total.withLock { $0.merge(stats) }
            finished.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
    }
    for _ in 0..<threads { finished.wait() }
    var stats = total.withLock { $0 }
    stats.dirs += 1  // the root itself; its own allocation is negligible (0 on APFS)
    stats.report(
        tool: "bulk", seconds: now() - start,
        extra: ["threads": "\(threads)", "extended": "\(extended)"])
}

// MARK: - FileManager enumerator

func runFileManager(root: String) {
    guard scan_disable_materialization(0) == 0 else {
        fputs("diskscan: could not turn off dataless materialization\n", stderr)
        exit(1)
    }
    let start = now()
    var stats = Stats()
    var hardLinks = Set<UInt64>()
    let keys: [URLResourceKey] = [
        .isDirectoryKey, .isVolumeKey, .totalFileAllocatedSizeKey, .linkCountKey, .fileIdentifierKey,
    ]
    var errors: [Int32] = []
    let rootURL = URL(fileURLWithPath: root, isDirectory: true)
    guard
        let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: keys, options: [],
            errorHandler: { _, error in
                let ns = error as NSError
                if let posix = ns.userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain {
                    errors.append(Int32(posix.code))
                } else if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError {
                    errors.append(EPERM)
                } else {
                    errors.append(-Int32(ns.code))
                }
                return true
            })
    else {
        fputs("diskscan: no enumerator for \(root)\n", stderr)
        exit(1)
    }
    let keySet = Set(keys)
    for case let url as URL in enumerator {
        guard let values = try? url.resourceValues(forKeys: keySet) else {
            stats.otherErrors += 1
            continue
        }
        if values.isDirectory == true {
            if values.isVolume == true {
                enumerator.skipDescendants()
                stats.crossVolumeSkipped += 1
                continue
            }
            stats.dirs += 1
            continue
        }
        stats.files += 1
        if let links = values.linkCount, links > 1, let id = values.fileIdentifier {
            if !hardLinks.insert(id).inserted {
                stats.hardLinkDuplicates += 1
                continue
            }
        }
        stats.bytes += UInt64(values.totalFileAllocatedSize ?? 0)
    }
    for code in errors { stats.error(code) }
    stats.dirs += 1
    stats.report(tool: "filemanager", seconds: now() - start)
}

// MARK: - WholeKit's production scanner

func runWhole(root: String, threads: Int?) async {
    let start = now()
    var options = DiskScanner.Options()
    if let threads { options.workers = threads }
    do {
        let result = try await DiskScanner(options: options).scan(root: root)
        print(
            "{\"tool\": \"whole\", \"seconds\": \(String(format: "%.3f", now() - start)), \"bytes\": \(result.allocatedBytes), "
                + "\"files\": \(result.files), \"dirs\": \(result.folders), "
                + "\"hardlink_duplicates\": \(result.hardLinkDuplicates), \"may_share_blocks\": \(result.tree.root.clonedFiles), "
                + "\"dataless_skipped\": \(result.iCloudOnlyFiles + result.iCloudOnlyFolders), "
                + "\"icloud_only_bytes\": \(result.iCloudOnlyBytes), \"cross_volume_skipped\": \(result.otherVolumes), "
                + "\"permission_denied\": \(result.refusedFolders), \"other_errors\": \(result.failedReads), "
                + "\"threads\": \(options.workers)}")
    } catch {
        fputs("diskscan: \(error)\n", stderr)
        exit(1)
    }
}

// MARK: - Entry point

var args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first else {
    fputs(
        "usage: diskscan bulk <root> [--threads N] [--no-extended|--no-privatesize|--no-ext-flags] | fm <root>"
            + " | whole <root> [--threads N] | exec -- cmd... | policy\n",
        stderr)
    exit(2)
}
args.removeFirst()

switch mode {
case "bulk":
    var threads = 8
    if let i = args.firstIndex(of: "--threads"), i + 1 < args.count, let n = Int(args[i + 1]) {
        threads = n
        args.removeSubrange(i...(i + 1))
    }
    var extended = SCAN_EXT_PRIVATESIZE | SCAN_EXT_FLAGS
    if let i = args.firstIndex(of: "--no-extended") {
        extended = 0
        args.remove(at: i)
    }
    if let i = args.firstIndex(of: "--no-privatesize") {
        extended &= ~SCAN_EXT_PRIVATESIZE
        args.remove(at: i)
    }
    if let i = args.firstIndex(of: "--no-ext-flags") {
        extended &= ~SCAN_EXT_FLAGS
        args.remove(at: i)
    }
    runBulk(root: args.first ?? NSHomeDirectory(), threads: max(1, threads), extended: extended)
case "fm":
    runFileManager(root: args.first ?? NSHomeDirectory())
case "whole":
    var threads: Int?
    if let i = args.firstIndex(of: "--threads"), i + 1 < args.count, let n = Int(args[i + 1]) {
        threads = n
        args.removeSubrange(i...(i + 1))
    }
    await runWhole(root: args.first ?? NSHomeDirectory(), threads: threads)
case "exec":
    if args.first == "--" { args.removeFirst() }
    guard !args.isEmpty else { exit(2) }
    // Process scope survives execve, so `du` (or anything else) inherits "never materialize".
    guard scan_disable_materialization(0) == 0 else {
        perror("setiopolicy_np")
        exit(1)
    }
    var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
    argv.append(nil)
    execvp(args[0], argv)
    perror("execvp")
    exit(127)
case "policy":
    print("process=\(scan_materialization_policy(0)) thread=\(scan_materialization_policy(1)) (0 default, 1 off, 2 on)")
default:
    fputs("unknown mode \(mode)\n", stderr)
    exit(2)
}
