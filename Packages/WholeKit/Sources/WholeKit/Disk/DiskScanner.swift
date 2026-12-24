internal import CWholeShims
import Darwin
import Foundation
import Synchronization

/// Walks a folder and adds up what's allocated on disk, per folder (docs/STACK.md, "Disk scanner"; the benchmark and
/// its decisions are in docs/research/DISK-SCAN.md).
///
/// - **Fast:** one `getattrlistbulk` call returns a buffer of entries; `Options.workers` owned threads share a stack
///   of folders. Blocking calls (`open`, `getattrlistbulk`, `close`) run only on those threads, never on the Swift
///   cooperative pool or the main actor. Only building the tree at the end runs on the pool (`@concurrent`).
/// - **Never downloads from iCloud:** each worker turns dataless materialization off for its thread and checks it
///   before reading anything. iCloud-only files and folders are skipped before any call on them, and counted.
/// - **Stays put:** the path to the root is resolved once (`/tmp` is `/private/tmp`), and the result names that
///   resolved path. Below it, no symlink is ever followed, in any component (`O_NOFOLLOW_ANY`, `FSOPT_NOFOLLOW_ANY`),
///   and other volumes are never entered (`ATTR_CMN_DEVID`, `DIR_MNTSTATUS_MNTPOINT` and `_TRIGGER`, and each opened
///   folder's volume and file id checked against its parent's listing). Firmlinks (`/Users`, `/Library`, ... on the
///   system volume) are followed, so a scan of `/` covers the user's data, under its usual paths; the data volume's
///   own mount point (`/System/Volumes/Data`) is skipped, so nothing counts twice. Hard links are counted once, by
///   volume and file id.
/// - **Cancellable:** `DiskScan.cancel()`, or a consumer that stops reading the events (its task was cancelled, an
///   IPC client went away), stops the workers before their next call.
/// - **Keeps protected roots opaque** when `Options.protectedRoots` is set (every scan whose result crosses IPC): a
///   protected root is one folder in the tree, with the size of everything below it and no children, and progress
///   inside it names the root. A root path at or below a protected root scans that protected root instead, and the
///   walk to it stops there, so nothing below it is looked up.
public struct DiskScanner: Sendable {
    /// Revalidates a saved overview path with the scanner's protected-root walk. Blocking; IPC uses its owned queue.
    /// Unknown paths and symlinks in the last component are omitted too. Return the checked spelling, never a saved
    /// row's name or unchecked alias. Nothing below a protected root is looked up. With `allowingProtectedRoot`, a
    /// path that is exactly a protected root (not below it, nor reached through a symlink) comes back as that root,
    /// for its aggregate size, as `disk analyze` shows one.
    static func overviewPath(
        _ path: String, protected: ProtectedIdentities, allowingProtectedRoot: Bool = false, isCancelled: () -> Bool
    ) -> String? {
        guard case .success(let resolved) = ScanRun.resolve(path, protected: protected, isCancelled: isCancelled),
            !isCancelled()
        else { return nil }
        if resolved.isProtected {
            // The walk stopped at the root, so nothing below it was looked up; it is the row only if the saved path
            // names that root itself.
            guard allowingProtectedRoot, ProtectedIdentities.key(resolved.path) == ProtectedIdentities.key(path)
            else { return nil }
            return resolved.path
        }
        var info = stat()
        guard lstat(resolved.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return resolved.path
    }

    public struct Options: Sendable {
        public var background = false
        /// Only for interactive search of the app's local scan. Never enabled for protected scans.
        public var indexFileNames = false
        /// Worker threads, 1 to 16.
        public var workers: Int { didSet { workers = Self.clamp(workers) } }
        /// Also read the private size of every file (`DiskScanResult.reclaimableBytes`). About 40% slower; for the
        /// items on screen or in a plan, not for the main pass.
        public var reclaimable: Bool
        /// The least time between two progress events. Zero (or less) sends one per batch of entries read and per
        /// folder; more than an hour counts as an hour.
        public var progressInterval: Duration
        /// Folders whose contents the scan adds up without recording (`ProtectedRoots`). Set for every scan whose
        /// result or progress crosses IPC; nil only for the app's own UI.
        public var protectedRoots: ProtectedRoots?

        public init(
            workers: Int = DiskScanner.defaultWorkers, reclaimable: Bool = false,
            progressInterval: Duration = .milliseconds(100), protectedRoots: ProtectedRoots? = nil
        ) {
            self.workers = Self.clamp(workers)
            self.reclaimable = reclaimable
            self.progressInterval = progressInterval
            self.protectedRoots = protectedRoots
        }

        static func clamp(_ workers: Int) -> Int { min(max(workers, 1), 16) }
        /// Longer intervals are taken as this one.
        static let longestProgressInterval: Duration = .seconds(3_600)
    }

    /// The calls a test may replace. Everything else is the real file system.
    public struct Calls: Sendable {
        /// Opens a folder for listing without following a symlink in any component of `path`. A descriptor, or
        /// `-errno`.
        public var openDirectory: @Sendable (_ path: String) -> Int32
        /// Turns iCloud materialization off for the calling thread. True only when it's then off.
        public var disableMaterialization: @Sendable () -> Bool

        public init(
            openDirectory: @escaping @Sendable (String) -> Int32,
            disableMaterialization: @escaping @Sendable () -> Bool
        ) {
            self.openDirectory = openDirectory
            self.disableMaterialization = disableMaterialization
        }

        public static let live = Calls(
            openDirectory: { path in
                // O_NOFOLLOW_ANY: a symlink in any component of the path, the last one included, fails the open
                // (ELOOP). Combined with O_NOFOLLOW it's EINVAL.
                let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                return fd >= 0 ? fd : -errno
            },
            disableMaterialization: { whole_scan_disable_materialization() })
    }

    /// One worker per performance core (`hw.perflevel0.physicalcpu`), at most 6: more threads mostly buy kernel time
    /// (DISK-SCAN.md). Without that sysctl, the active core count, at most 4.
    public static let defaultWorkers: Int = {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0, cores > 0 {
            return min(Int(cores), 6)
        }
        return min(max(ProcessInfo.processInfo.activeProcessorCount, 1), 4)
    }()

    public var options: Options
    private let calls: Calls

    public init(options: Options = Options(), calls: Calls = .live) {
        self.options = options
        self.calls = calls
    }

    /// Starts scanning `root` (a folder; a file or symlink is counted as one item, even written with a trailing `/` or
    /// `/.`) and returns at once. Read the outcome from `events`. Symlinks on the path to `root` are resolved once, so
    /// the scan covers exactly the folder `DiskScanResult.root` names. With `Options.protectedRoots`, a `root` at or
    /// below a protected root scans the protected root (`DiskScanResult.root` names it, and its tree is that one
    /// folder).
    public func start(root: String) -> DiskScan {
        DiskScan(root: root, options: options, calls: calls)
    }

    /// Scans `root` and returns the result. Throws `CancellationError` when the task is cancelled, or a
    /// `DiskScanError`. Returns or throws only once the scan's worker threads have stopped, cancelled or not, so a
    /// caller that runs one scan after another never has two walking at once (a worker blocked in a file system call
    /// stops after it).
    public func scan(root: String) async throws -> DiskScanResult {
        let scan = start(root: root)
        // The stream ending early means this task was cancelled.
        var outcome: Result<DiskScanResult, any Error> = .failure(CancellationError())
        events: for await event in scan.events {
            switch event {
            case .progress: continue
            case .finished(let result):
                outcome = .success(result)
                break events
            case .cancelled: break events
            case .failed(let error):
                outcome = .failure(error)
                break events
            }
        }
        scan.cancel()  // No-op once the scan is over.
        await scan.ended()
        return try outcome.get()
    }

    /// What deleting `path` would free, about: its files' private size (`DiskScanResult.reclaimableBytes`), read on
    /// demand for the item on screen or in a plan. Walks `path` once with the private size on, whatever
    /// `options.reclaimable` says. Nil when part of `path` couldn't be read or the file system doesn't report it.
    /// Each call starts `options.workers` threads: callers asking about many items run a few at a time.
    public func reclaimableBytes(of path: String) async throws -> UInt64? {
        var options = options
        options.reclaimable = true
        return try await DiskScanner(options: options, calls: calls).scan(root: path).reclaimableBytes
    }
}

/// A running scan. Its workers stop when it's cancelled, or when `events` terminates: the task iterating it is
/// cancelled, or the stream and this handle are both released. A consumer that stops iterating early but keeps the
/// handle must call `cancel()`.
public final class DiskScan: Sendable {
    /// Progress, then one of `finished`, `cancelled` or `failed`. Read it once.
    public let events: AsyncStream<DiskScanEvent>
    private let run: ScanRun

    init(root: String, options: DiskScanner.Options, calls: DiskScanner.Calls) {
        // Progress is coalesced: a slow reader drops old progress, never the last event.
        let (events, continuation) = AsyncStream.makeStream(
            of: DiskScanEvent.self, bufferingPolicy: .bufferingNewest(8))
        self.events = events
        run = ScanRun(root: root, options: options, calls: calls, continuation: continuation)
        continuation.onTermination = { [run] _ in run.cancel() }
        run.start()
    }

    /// Stops the workers before their next call. The events end with `cancelled`, unless the scan was already over.
    public func cancel() { run.cancel() }

    /// Returns once the scan has ended: every worker thread has returned, so no call of it is still running on the file
    /// system, and the tree is built or abandoned. A cancelled worker returns after the call it's in, which a stalled
    /// file system can hold up; building the tree stops at its next check.
    public func ended() async { await run.ended() }
}

// MARK: - The walk

/// A folder waiting to be read.
private struct WorkItem {
    var path: String
    /// The tree folder its contents count toward: its own, or for a folder inside a protected root, the root's.
    var id: Int
    /// The folder's file id from its parent's listing. The folder opened later must still be this one. Nil for a
    /// firmlink, whose listing gives the system volume's id for it while opening it leads to the data volume's folder.
    var fileID: UInt64?
    /// The folder's own allocation, from its parent's listing (0 on APFS).
    var ownBytes: UInt64
    /// The path of the protected root this folder is (or is inside of): its subfolders get no tree folder of their
    /// own, and progress names this path.
    var protectedRoot: String? = nil
    /// A folder below a protected root, not the root itself: what couldn't be read in it isn't reported.
    var isInsideProtectedRoot = false
    /// The scan's root as given, before the walk to it: read with `readRoot`.
    var isUnresolvedRoot = false
}

/// A folder found in its parent's listing.
private struct FolderRecord {
    var id: Int
    var parent: Int
    var name: String
    var isProtected = false
}

/// What reading one folder found directly inside it.
private struct ContentRecord {
    var id: Int
    var bytes: UInt64 = 0
    var files = 0
    var clonedFiles = 0
    var isReadable = true
    /// The folder itself couldn't be opened or listed (`DiskFolder.listingFailed`).
    var listingFailed = false
}

/// One worker's findings, merged once at the end.
private struct WorkerOutput {
    var names = DiskFileNames()
    var folders: [FolderRecord] = []
    var contents: [ContentRecord] = []
    var hardLinkDuplicates = 0
    var refusedFolders = 0
    var failedReads = 0
    var iCloudOnlyFiles = 0
    var iCloudOnlyBytes: UInt64 = 0
    var iCloudOnlyFolders = 0
    var otherVolumes = 0
    /// Private size of files with one link; hard-linked files are settled at the end.
    var privateBytes: UInt64 = 0
    var privateSizeMissing = false

    mutating func folderError(_ code: Int32) {
        if code == EPERM || code == EACCES { refusedFolders += 1 } else { failedReads += 1 }
    }
}

private struct LinkKey: Hashable {
    var device: Int32
    var file: UInt64
}

/// A hard-linked file: counted at its first link; reclaimable only once all its links were seen.
private struct LinkInfo {
    var seen: UInt32
    var linkCount: UInt32
    var privateBytes: UInt64?
}

/// The stack of folders still to read, shared by the workers. `pending` counts folders queued or being read; when it
/// drops to zero the walk is over and every waiting worker wakes up and returns.
private final class WorkQueue: @unchecked Sendable {
    // Guards everything below.
    private let condition = NSCondition()
    private var stack: [WorkItem]
    private var pending = 1
    private var over = false

    init(root: WorkItem) { stack = [root] }

    /// The next folder, or nil once the walk is over or cancelled.
    func pop() -> WorkItem? {
        condition.lock()
        defer { condition.unlock() }
        while stack.isEmpty && !over { condition.wait() }
        return over ? nil : stack.popLast()
    }

    func push(_ items: [WorkItem]) {
        condition.lock()
        defer { condition.unlock() }
        guard !over else { return }  // Cancelled: queue nothing more.
        pending += items.count
        stack.append(contentsOf: items)
        if items.count == 1 { condition.signal() } else { condition.broadcast() }
    }

    /// Called once for every folder `pop` returned, after it's read.
    func done() {
        condition.lock()
        pending -= 1
        if pending == 0 {
            over = true
            condition.broadcast()
        }
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        over = true
        stack.removeAll()
        condition.broadcast()
        condition.unlock()
    }
}

private let bufferSize = 256 * 1024
/// `VDIR` in `enum vtype` (sys/vnode.h).
private let directoryType: UInt32 = 2

private final class ScanRun: Sendable {
    /// The path as given. The workers scan `resolvedRoot`.
    let root: String
    /// The root with the path to it resolved, set by the worker that reads the root before it queues anything else.
    private let resolvedRoot = Mutex<String?>(nil)
    let options: DiskScanner.Options
    let calls: DiskScanner.Calls
    let continuation: AsyncStream<DiskScanEvent>.Continuation
    private let queue: WorkQueue
    private let scanFlags: UInt32
    private let progressNanos: UInt64
    private let startedAt = ContinuousClock.now
    private let scannedAt = Date()

    /// Set by `cancel()` or a failure: the workers stop.
    private let cancelled = Atomic(false)
    /// Set by `cancel()` only: decides that the scan ends with `cancelled`.
    private let cancelRequested = Atomic(false)
    private let failure = Mutex<DiskScanError?>(nil)
    /// The root's volume, set by the worker that reads the root before it queues anything else.
    private let rootDevice = Atomic<Int64>(.min)
    /// `options.protectedRoots` resolved, by the worker that reads the root before it queues anything else.
    private let protectedIdentities = Mutex<ProtectedIdentities?>(nil)
    /// The volume's space when the root is its mount point, read with the root.
    private let volume = Mutex<DiskVolumeSpace?>(nil)
    /// The root is a protected root, set with the root.
    private let rootIsProtected = Atomic(false)
    /// Set when the scan has ended (`DiskScan.ended()`); the continuations waiting for it.
    private let stopped = Mutex<(done: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))
    /// The next folder id. The root is 0, and a folder's id is always above its parent's.
    private let nextFolderID = Atomic(1)
    private let links = Mutex<[LinkKey: LinkInfo]>([:])
    private let entries = Atomic(0)
    private let allocatedBytes = Atomic<UInt64>(0)
    /// When progress was last sent. Its lock also orders the snapshots, so totals never go backward.
    private let lastProgress = Mutex<UInt64>(0)
    private let outputs = Mutex<[WorkerOutput]>([])
    private let workers: Int
    private let workersLeft: Atomic<Int>

    init(
        root: String, options: DiskScanner.Options, calls: DiskScanner.Calls,
        continuation: AsyncStream<DiskScanEvent>.Continuation
    ) {
        self.root = root
        self.options = options
        self.calls = calls
        self.continuation = continuation
        queue = WorkQueue(root: WorkItem(path: root, id: 0, fileID: 0, ownBytes: 0, isUnresolvedRoot: true))
        scanFlags = options.reclaimable ? WHOLE_SCAN_PRIVATE_SIZE : 0
        // Clamped before `components`, which traps on a duration too long for Int64 seconds.
        let interval = min(max(options.progressInterval, .zero), DiskScanner.Options.longestProgressInterval)
        let (seconds, attoseconds) = interval.components
        progressNanos = UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
        workers = DiskScanner.Options.clamp(options.workers)
        workersLeft = Atomic(workers)
    }

    // `cancel()` sets `cancelRequested` before releasing `cancelled`, and a worker that acquires `cancelled` passes
    // what it saw on through `workersLeft`, so the last worker out sees the request whichever worker noticed it.
    private var isCancelled: Bool { cancelled.load(ordering: .acquiring) }

    func start() {
        for index in 0..<workers {
            let thread = Thread { [self] in work() }
            thread.name = "dev.whole.disk-scan.\(index)"
            if options.background { thread.qualityOfService = .utility }
            thread.stackSize = 512 * 1024
            thread.start()
        }
    }

    /// Asked by the caller (or the stream's end): the scan ends with `cancelled`, even if a read failed meanwhile.
    func cancel() {
        cancelRequested.store(true, ordering: .releasing)
        stop()
    }

    private func stop() {
        cancelled.store(true, ordering: .releasing)
        queue.cancel()
    }

    private func fail(_ error: DiskScanError) {
        failure.withLock { $0 = $0 ?? error }
        stop()
    }

    // MARK: Worker

    private func work() {
        var output = WorkerOutput()
        defer { finishWorker(output) }
        // Nothing this thread does may download an iCloud file or folder.
        guard calls.disableMaterialization() else { return fail(.materializationNotOff) }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        let capacity = whole_scan_max_entries(bufferSize)
        let found = UnsafeMutablePointer<WholeScanEntry>.allocate(capacity: capacity)
        defer {
            buffer.deallocate()
            found.deallocate()
        }

        while let item = queue.pop() {
            defer { queue.done() }
            guard !isCancelled else { continue }
            if item.isUnresolvedRoot {
                readRoot(buffer: buffer, found: found, into: &output)
            } else {
                read(item, buffer: buffer, found: found, into: &output)
            }
        }
    }

    private func readRoot(
        buffer: UnsafeMutableRawPointer, found: UnsafeMutablePointer<WholeScanEntry>, into output: inout WorkerOutput
    ) {
        // Each blocking call may outlast a cancel: check it before acting on the call's result, so a cancelled scan
        // ends with `cancelled`, never with an error that came after.
        let identities = options.protectedRoots?.resolve(isCancelled: { isCancelled })
        guard !isCancelled else { return }
        protectedIdentities.withLock { $0 = identities }
        let resolved = Self.resolve(root, protected: identities, isCancelled: { isCancelled })
        guard !isCancelled else { return }
        guard case .success(let walked) = resolved else {
            if case .failure(let error) = resolved { fail(error) }
            return
        }
        let root = walked.path
        resolvedRoot.withLock { $0 = root }
        rootIsProtected.store(walked.isProtected, ordering: .relaxed)
        var entry = WholeScanEntry()
        let status = whole_scan_stat(root, buffer, bufferSize, &entry, scanFlags)
        let statError = errno
        guard !isCancelled else { return }
        guard status == 0 else { return fail(.rootUnreadable(statError)) }
        guard entry.complete else { return fail(.rootUnreadable(EIO)) }
        // The item described must be the one the walk checked, not one swapped in since.
        guard entry.devid == walked.identity.device, entry.fileid == walked.identity.file else {
            return fail(.rootUnreadable(ESTALE))
        }
        rootDevice.store(Int64(entry.devid), ordering: .releasing)
        if !walked.isProtected { volume.withLock { $0 = Self.volumeSpace(mountedAt: root) } }
        var record = ContentRecord(id: 0)
        if entry.flags & UInt32(SF_DATALESS) != 0 {
            countICloudOnly(entry, into: &output)
            // An iCloud-only folder isn't listed: its tree is unknown, not empty.
            record.isReadable = entry.objtype != directoryType
        } else if entry.objtype == directoryType {
            // `read` checks that the folder it opens is still the one the walk checked.
            return read(
                WorkItem(
                    path: root, id: 0, fileID: walked.identity.file, ownBytes: entry.allocsize,
                    protectedRoot: walked.isProtected ? root : nil),
                buffer: buffer, found: found, into: &output)
        } else {
            // A file or a symlink (described, not followed): the scan is that one item.
            countFile(entry, in: &record, into: &output)
        }
        output.contents.append(record)
        entries.add(1, ordering: .relaxed)
        allocatedBytes.add(record.bytes, ordering: .relaxed)
    }

    /// The scan's root, as `resolve` found it.
    struct ResolvedRoot: Equatable {
        /// The path with every folder leading to it resolved.
        var path: String
        /// The walk entered a protected root and stopped there: `path` is that root, whatever followed it.
        var isProtected: Bool
        /// The item at `path` when the walk looked it up.
        var identity: FileIdentity
    }

    /// `path` with the folders leading to it resolved, and its last component kept as is, so a symlink root is
    /// described, not followed. A trailing `/` or `/.` is dropped first: either would make the lookup follow the last
    /// component. A relative path starts at the current directory.
    ///
    /// Walks one name at a time from `/`, each looked up in the folder before it (`fstatat`, then `openat` with
    /// `O_NOFOLLOW` and search access only, so a folder the user may pass through but not list still works), so no
    /// lookup crosses a symlink or a folder the walk didn't check, even one swapped in meanwhile. A symlink before the
    /// last name is followed by splicing its target into the names left. `..` opens the real parent: when it's the
    /// folder the walk came from (the usual case) the walk goes back to it, and when it isn't (a firmlink:
    /// `/System/Volumes/Data/Users/..` is `/`) the walk starts again from the parent's real path. With `protected`,
    /// the walk stops as soon as a name leads into a protected root and answers that root: nothing below it is looked
    /// up, so the answer is the same whether the rest of the path exists or not. `isCancelled` is checked before each
    /// name.
    ///
    /// Works on the path's bytes: a name may start with a combining mark, which Swift's `Character`s would join to the
    /// slash before it. Fails with `rootUnreadable(errno)` when the path is empty or contains a NUL (the system calls
    /// would stop there and scan something else), or a name on the way can't be looked up.
    static func resolve(
        _ path: String, protected: ProtectedIdentities? = nil, isCancelled: () -> Bool = { false }
    ) -> Result<ResolvedRoot, DiskScanError> {
        let slash = UInt8(ascii: "/")
        var bytes = Array(path.utf8)
        guard !bytes.isEmpty else { return .failure(.rootUnreadable(ENOENT)) }
        guard !bytes.contains(0) else { return .failure(.rootUnreadable(EINVAL)) }
        while true {
            if bytes.count > 1, bytes.last == slash {
                bytes.removeLast()
            } else if bytes.count > 2, bytes.suffix(2).elementsEqual("/.".utf8) {
                bytes.removeLast(2)
            } else {
                break
            }
        }
        if bytes.first != slash {
            guard let cwd = getcwd(nil, 0) else { return .failure(.rootUnreadable(errno)) }
            defer { free(cwd) }
            bytes = Array(String(cString: cwd).utf8) + [slash] + bytes
        }

        /// The folders walked into, from `/` down. Each holds its descriptor until it's left.
        var folders: [(name: [UInt8], fd: Int32, identity: FileIdentity)] = []
        defer { for folder in folders { close(folder.fd) } }
        let rootFD = open("/", O_SEARCH | O_CLOEXEC)
        guard rootFD >= 0 else { return .failure(.rootUnreadable(errno)) }
        var info = stat()
        guard fstat(rootFD, &info) == 0 else {
            let error = errno
            close(rootFD)
            return .failure(.rootUnreadable(error))
        }
        folders.append(([], rootFD, FileIdentity(info)))

        func currentPath(_ last: [UInt8]? = nil) -> String {
            let names = folders.dropFirst().map(\.name) + (last.map { [$0] } ?? [])
            guard !names.isEmpty else { return "/" }
            return String(decoding: names.flatMap { [slash] + $0 }, as: UTF8.self)
        }
        if let protected, protected.isRoot(folders[0].identity, path: "/", name: "/", parent: nil) {
            return .success(ResolvedRoot(path: "/", isProtected: true, identity: folders[0].identity))
        }

        // The names left, last first.
        var names = bytes.split(separator: slash).map(Array.init).reversed() as [[UInt8]]
        // Symlinks followed and restarts after a `..`, together: a loop of either ends with ELOOP.
        var detours = 0
        // Following a symlink that is itself a protected root: what it leads to is answered as that root.
        var viaProtectedLink = false
        while let name = names.popLast() {
            guard !isCancelled() else { return .failure(.rootUnreadable(ECANCELED)) }
            if name == [UInt8(ascii: ".")] { continue }
            if name == [UInt8(ascii: "."), UInt8(ascii: ".")] {
                guard folders.count > 1 else { continue }  // `/..` is `/`.
                let up = openat(folders[folders.count - 1].fd, "..", O_SEARCH | O_CLOEXEC)
                guard up >= 0 else { return .failure(.rootUnreadable(errno)) }
                defer { close(up) }
                guard fstat(up, &info) == 0 else { return .failure(.rootUnreadable(errno)) }
                if FileIdentity(info) == folders[folders.count - 2].identity {
                    close(folders.removeLast().fd)
                    continue
                }
                // Not the folder the walk came from: start again from the real parent's path.
                var real = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                guard fcntl(up, F_GETPATH, &real) != -1 else { return .failure(.rootUnreadable(errno)) }
                detours += 1
                guard detours <= MAXSYMLINKS else { return .failure(.rootUnreadable(ELOOP)) }
                while folders.count > 1 { close(folders.removeLast().fd) }
                let realBytes = real.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                names.append(contentsOf: realBytes.split(separator: slash).map(Array.init).reversed())
                continue
            }
            let parent = folders[folders.count - 1]
            let cName = name.map { CChar(bitPattern: $0) } + [0]
            guard fstatat(parent.fd, cName, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                return .failure(.rootUnreadable(errno))
            }
            let isLast = names.isEmpty
            let kind = info.st_mode & S_IFMT
            let identity = FileIdentity(info)
            // The name as the file system stores it, so every spelling of a path (`library/MAIL` on a
            // case-insensitive volume) names the root the same way.
            let name = storedName(in: parent.fd, cName) ?? name
            let isProtectedRoot =
                protected?.isRoot(
                    identity, path: currentPath(name), name: String(decoding: name, as: UTF8.self),
                    parent: parent.identity) == true
            if kind == S_IFLNK, !isLast || isProtectedRoot || viaProtectedLink {
                detours += 1
                guard detours <= MAXSYMLINKS else { return .failure(.rootUnreadable(ELOOP)) }
                var target = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                let length = readlinkat(parent.fd, cName, &target, Int(PATH_MAX))
                guard length >= 0 else { return .failure(.rootUnreadable(errno)) }
                guard length > 0 else { return .failure(.rootUnreadable(ENOENT)) }
                let targetBytes = target[..<length].map { UInt8(bitPattern: $0) }
                if targetBytes.first == slash {
                    while folders.count > 1 { close(folders.removeLast().fd) }
                }
                if isProtectedRoot {
                    // A protected root moved behind a link (`MobileSync` on another disk): the link and every path
                    // below it are answered with its target, as the root. What followed the link is never looked up.
                    viaProtectedLink = true
                    names.removeAll()
                }
                names.append(contentsOf: targetBytes.split(separator: slash).map(Array.init).reversed())
                continue
            }
            if kind == S_IFDIR, isProtectedRoot {
                return .success(ResolvedRoot(path: currentPath(name), isProtected: true, identity: identity))
            }
            // A folder on another volume is a mount point: opened (search only, never listed) to check the volume.
            let isMountPoint = kind == S_IFDIR && identity.device != parent.identity.device
            var fd: Int32 = -1
            if kind == S_IFDIR, !isLast || (protected != nil && isMountPoint) {
                fd = openat(parent.fd, cName, O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { return .failure(.rootUnreadable(errno)) }
                // The folder opened must be the one checked above, not one swapped in since.
                guard fstat(fd, &info) == 0, FileIdentity(info) == identity else {
                    close(fd)
                    return .failure(.rootUnreadable(ESTALE))
                }
                if protected != nil, isMountPoint, isProtectedVolume(fd) {
                    close(fd)
                    return .success(ResolvedRoot(path: currentPath(name), isProtected: true, identity: identity))
                }
            }
            if isLast {
                if fd >= 0 { close(fd) }
                return .success(
                    ResolvedRoot(path: currentPath(name), isProtected: viaProtectedLink, identity: identity))
            }
            guard kind == S_IFDIR else { return .failure(.rootUnreadable(ENOTDIR)) }
            folders.append((name, fd, identity))
        }
        // The path ended in a folder already walked into ("/", "..", or a symlink's target that ended in one).
        let last = folders[folders.count - 1]
        return .success(ResolvedRoot(path: currentPath(), isProtected: viaProtectedLink, identity: last.identity))
    }

    /// Whether the volume `folder` is on is one macOS protects as a whole (Files and Folders: network and removable
    /// volumes): not local, removable, or mounted under `/Volumes` (external drives and disk images, and any other
    /// volume there; protecting one too many is safe).
    private static func isProtectedVolume(_ folder: Int32) -> Bool {
        var info = statfs()
        guard fstatfs(folder, &info) == 0 else { return true }  // Unknown: assume protected.
        let mountPoint = withUnsafeBytes(of: info.f_mntonname) { raw in
            Array(raw.prefix(while: { $0 != 0 }))
        }
        return info.f_flags & UInt32(MNT_LOCAL) == 0 || info.f_flags & UInt32(MNT_REMOVABLE) != 0
            || mountPoint.starts(with: "/Volumes/".utf8)
    }

    /// The entry's name as its folder stores it (`ATTR_CMN_NAME`), without following a symlink. Nil if it can't be read.
    private static func storedName(in folder: Int32, _ name: [CChar]) -> [UInt8]? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_NAME)
        // Length, then the name's reference, then the name (NAME_MAX UTF-8 characters, up to 3 bytes each).
        var buffer = [UInt8](repeating: 0, count: 4 + 8 + 3 * Int(NAME_MAX) + 1)
        let status = buffer.withUnsafeMutableBytes { raw in
            getattrlistat(folder, name, &request, raw.baseAddress!, raw.count, UInt(FSOPT_NOFOLLOW))
        }
        guard status == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> [UInt8]? in
            let reference = raw.loadUnaligned(fromByteOffset: 4, as: attrreference_t.self)
            let start = 4 + Int(reference.attr_dataoffset)
            let length = Int(reference.attr_length)  // Includes the NUL.
            guard length > 1, start >= 4, start + length <= raw.count else { return nil }
            return Array(raw[start..<(start + length - 1)])
        }
    }

    /// The volume's space when `path` is its mount point, else nil.
    static func volumeSpace(mountedAt path: String) -> DiskVolumeSpace? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let mountPoint = withUnsafeBytes(of: info.f_mntonname) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard mountPoint == path else { return nil }
        let blockSize = UInt64(info.f_bsize)
        return DiskVolumeSpace(
            totalBytes: info.f_blocks * blockSize,
            usedBytes: (info.f_blocks - min(info.f_bfree, info.f_blocks)) * blockSize)
    }

    private func read(
        _ item: WorkItem, buffer: UnsafeMutableRawPointer, found: UnsafeMutablePointer<WholeScanEntry>,
        into output: inout WorkerOutput
    ) {
        var record = ContentRecord(id: item.id, bytes: item.ownBytes)
        allocatedBytes.add(item.ownBytes, ordering: .relaxed)
        // Progress inside a protected root names the root, never a folder below it.
        let shownPath = item.protectedRoot ?? item.path
        defer {
            output.contents.append(record)
            reportProgress(folder: shownPath)
        }
        // Whether this folder itself could be opened and listed.
        var listed = true
        defer {
            // A protected root is readable when it could be listed, whatever is inside it: what couldn't be read below
            // it would tell its contents. Its own access is what `whole status` reports as Full Disk Access.
            if item.protectedRoot != nil { record.isReadable = listed || item.isInsideProtectedRoot }
            // A folder inside a protected root shares the root's record: its failure is the root's contents.
            record.listingFailed = !listed && !item.isInsideProtectedRoot
        }
        guard !isCancelled else { return }
        let fd = calls.openDirectory(item.path)
        guard fd >= 0 else {
            record.isReadable = false
            listed = false
            return output.folderError(-fd)
        }
        defer { close(fd) }
        guard !isCancelled else { return }

        // The path is looked up again here, so check it still leads to the folder the listing found: an ancestor
        // swapped for a symlink, or a volume mounted on it since, leads somewhere else, which isn't read.
        let device = Int32(truncatingIfNeeded: rootDevice.load(ordering: .acquiring))
        var info = stat()
        // A firmlink is checked by volume only: it's on the sealed, read-only system volume, so nothing can swap it.
        guard fstat(fd, &info) == 0, info.st_dev == device, item.fileID.map({ info.st_ino == $0 }) ?? true else {
            record.isReadable = false
            listed = false
            output.failedReads += 1
            return
        }
        let prefix = item.path.utf8.last == UInt8(ascii: "/") ? item.path : item.path + "/"
        let protected = item.protectedRoot == nil ? protectedIdentities.withLock { $0 } : nil
        let folderIdentity = FileIdentity(info)
        while !isCancelled {
            let count = whole_scan_read(fd, buffer, bufferSize, found, scanFlags)
            if count < 0 {
                record.isReadable = false
                listed = false
                output.folderError(errno)
                break
            }
            if count == 0 { break }

            let bytesBefore = record.bytes
            var subfolders: [WorkItem] = []
            for index in 0..<Int(count) {
                let entry = found[index]
                if entry.error != 0 || !entry.complete {
                    // This entry's attributes couldn't be read, so the folder's size is incomplete.
                    record.isReadable = false
                    output.failedReads += 1
                    continue
                }
                if entry.devid != device {
                    output.otherVolumes += 1
                    continue
                }
                if entry.flags & UInt32(SF_DATALESS) != 0 {
                    countICloudOnly(entry, into: &output)
                    // What's below an iCloud-only folder is unknown, so this folder's size is incomplete.
                    if entry.objtype == directoryType { record.isReadable = false }
                    continue
                }
                if entry.objtype == directoryType {
                    // Another volume: a mount point, or an automount trigger (opening it would mount it, maybe over
                    // the network).
                    if entry.mountstatus & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0 {
                        output.otherVolumes += 1
                        continue
                    }
                    guard let cName = entry.name else {
                        record.isReadable = false
                        output.failedReads += 1
                        continue
                    }
                    let name = String(cString: cName)
                    let fileID = entry.flags & UInt32(SF_FIRMLINK) != 0 ? nil : entry.fileid
                    if let protectedRoot = item.protectedRoot {
                        // Inside a protected root: counted toward the root, never a folder of the tree.
                        subfolders.append(
                            WorkItem(
                                path: prefix + name, id: item.id, fileID: fileID, ownBytes: entry.allocsize,
                                protectedRoot: protectedRoot, isInsideProtectedRoot: true))
                        continue
                    }
                    let isProtected =
                        protected?.isRoot(
                            FileIdentity(device: entry.devid, file: entry.fileid), path: prefix + name, name: name,
                            parent: folderIdentity) == true
                    let id = nextFolderID.add(1, ordering: .relaxed).oldValue
                    output.folders.append(FolderRecord(id: id, parent: item.id, name: name, isProtected: isProtected))
                    subfolders.append(
                        WorkItem(
                            path: prefix + name, id: id, fileID: fileID, ownBytes: entry.allocsize,
                            protectedRoot: isProtected ? prefix + name : nil))
                    continue
                }
                let counted = countFile(entry, in: &record, into: &output)
                if options.indexFileNames, options.protectedRoots == nil, item.protectedRoot == nil,
                    let name = entry.name
                {
                    output.names.append(
                        parent: item.id, bytes: counted ? entry.allocsize : DiskFileNames.countedElsewhere, name: name)
                }
            }
            entries.add(Int(count), ordering: .relaxed)
            allocatedBytes.add(record.bytes - bytesBefore, ordering: .relaxed)
            if !subfolders.isEmpty { queue.push(subfolders) }
            reportProgress(folder: shownPath)  // A large folder reports while it's read, not only at the end.
        }
    }

    /// Files, symlinks and everything else that isn't a folder. False for another link to a file already counted.
    private func countFile(_ entry: WholeScanEntry, in record: inout ContentRecord, into output: inout WorkerOutput)
        -> Bool
    {
        if entry.linkcount > 1 {
            let key = LinkKey(device: entry.devid, file: entry.fileid)
            let privateBytes = entry.has_privatesize ? entry.privatesize : nil
            let first = links.withLock { links in
                if links[key] != nil {
                    links[key]!.seen += 1
                    return false
                }
                links[key] = LinkInfo(seen: 1, linkCount: entry.linkcount, privateBytes: privateBytes)
                return true
            }
            guard first else {
                output.hardLinkDuplicates += 1
                return false
            }
        } else if options.reclaimable {
            if entry.has_privatesize {
                output.privateBytes += entry.privatesize
            } else {
                output.privateSizeMissing = true
            }
        }
        record.files += 1
        record.bytes += entry.allocsize
        if entry.extflags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 { record.clonedFiles += 1 }
        return true
    }

    private func countICloudOnly(_ entry: WholeScanEntry, into output: inout WorkerOutput) {
        if entry.objtype == directoryType {
            output.iCloudOnlyFolders += 1
        } else {
            output.iCloudOnlyFiles += 1
            output.iCloudOnlyBytes += entry.datalength
        }
    }

    private func reportProgress(folder: String) {
        guard !isCancelled else { return }
        lastProgress.withLock { last in
            // Read the clock under the lock too, so `last` only moves forward.
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            guard last == 0 || now &- last >= progressNanos else { return }
            last = now
            // Snapshot and send under the lock: a later event always carries totals at least as high.
            continuation.yield(
                .progress(
                    DiskScanProgress(
                        phase: .scanning, entries: entries.load(ordering: .relaxed),
                        allocatedBytes: allocatedBytes.load(ordering: .relaxed), currentFolder: folder)))
        }
    }

    // MARK: End

    func ended() async {
        await withCheckedContinuation { continuation in
            let done = stopped.withLock { state in
                if !state.done { state.waiting.append(continuation) }
                return state.done
            }
            if done { continuation.resume() }
        }
    }

    private func finishWorker(_ output: WorkerOutput) {
        outputs.withLock { $0.append(output) }
        guard workersLeft.subtract(1, ordering: .acquiringAndReleasing).newValue == 0 else { return }
        // The last worker out: every output is in, and nothing else touches the file system.
        // A cancel wins over a failure that came while it was in flight.
        guard !cancelRequested.load(ordering: .acquiring) else {
            continuation.yield(.cancelled)
            continuation.finish()
            return markEnded()
        }
        if let error = failure.withLock({ $0 }) {
            continuation.yield(.failed(error))
            continuation.finish()
            return markEnded()
        }
        continuation.yield(
            .progress(
                DiskScanProgress(
                    phase: .summarizing, entries: entries.load(ordering: .relaxed),
                    allocatedBytes: allocatedBytes.load(ordering: .relaxed), currentFolder: nil)))
        let outputs = outputs.withLock { $0 }
        let links = links.withLock { $0 }
        let folderCount = nextFolderID.load(ordering: .relaxed)
        let duration = ContinuousClock.now - startedAt
        Task.detached { [self] in
            let summary = await Self.summarize(
                root: resolvedRoot.withLock { $0 } ?? root, outputs: outputs, links: links, folderCount: folderCount,
                rootIsProtected: rootIsProtected.load(ordering: .relaxed), reclaimable: options.reclaimable,
                scannedAt: scannedAt, duration: duration, isCancelled: { [self] in isCancelled })
            if var result = summary, !isCancelled {
                if options.indexFileNames, options.protectedRoots == nil {
                    result.fileNames = outputs.map(\.names)
                }
                result.volume = volume.withLock { $0 }
                continuation.yield(.finished(result))
            } else {
                continuation.yield(.cancelled)
            }
            continuation.finish()
            markEnded()
        }
    }

    private func markEnded() {
        for waiting in stopped.withLock({ state in
            state.done = true
            defer { state.waiting = [] }
            return state.waiting
        }) {
            waiting.resume()
        }
    }

    /// Builds the tree from the workers' records: in memory only, so it may run on the cooperative pool.
    @concurrent
    private static func summarize(
        root: String, outputs: [WorkerOutput], links: [LinkKey: LinkInfo], folderCount: Int, rootIsProtected: Bool,
        reclaimable: Bool, scannedAt: Date, duration: Duration, isCancelled: @Sendable () -> Bool
    ) async -> DiskScanResult? {
        // Checked every so many steps, so a cancelled scan of millions of folders stops building its tree soon.
        func stop(_ step: Int) -> Bool { step & 0xFFFF == 0 && isCancelled() }
        var folders = [DiskFolder](repeating: DiskFolder(name: "", parent: nil), count: folderCount)
        folders[0].name = root
        folders[0].isProtected = rootIsProtected
        for output in outputs {
            guard !isCancelled() else { return nil }
            for record in output.folders {
                folders[record.id].name = record.name
                folders[record.id].parent = record.parent
                folders[record.id].isProtected = record.isProtected
            }
            for record in output.contents {
                folders[record.id].allocatedBytes += record.bytes
                folders[record.id].files += record.files
                folders[record.id].clonedFiles += record.clonedFiles
                folders[record.id].isReadable = folders[record.id].isReadable && record.isReadable
                folders[record.id].listingFailed = folders[record.id].listingFailed || record.listingFailed
            }
        }
        // Ids run in the order folders were found, and a child is found after its parent, so one pass up adds every
        // subtree into its parent after the subtree itself is complete.
        for id in 1..<max(folderCount, 1) {
            if stop(id) { return nil }
            folders[folders[id].parent!].children.append(id)
        }
        for id in stride(from: folderCount - 1, through: 1, by: -1) {
            if stop(id) { return nil }
            let child = folders[id]
            let parent = child.parent!
            folders[parent].allocatedBytes += child.allocatedBytes
            folders[parent].files += child.files
            folders[parent].clonedFiles += child.clonedFiles
        }

        var result = DiskScanResult(
            root: root, tree: DiskTree(folders: folders), reclaimableBytes: nil, folders: folderCount,
            hardLinkDuplicates: 0, refusedFolders: 0, failedReads: 0, iCloudOnlyFiles: 0, iCloudOnlyBytes: 0,
            iCloudOnlyFolders: 0, otherVolumes: 0, volume: nil, scannedAt: scannedAt, duration: duration)
        var privateBytes: UInt64 = 0
        var privateSizeMissing = false
        for output in outputs {
            result.hardLinkDuplicates += output.hardLinkDuplicates
            result.refusedFolders += output.refusedFolders
            result.failedReads += output.failedReads
            result.iCloudOnlyFiles += output.iCloudOnlyFiles
            result.iCloudOnlyBytes += output.iCloudOnlyBytes
            result.iCloudOnlyFolders += output.iCloudOnlyFolders
            result.otherVolumes += output.otherVolumes
            privateBytes += output.privateBytes
            privateSizeMissing = privateSizeMissing || output.privateSizeMissing
        }
        if reclaimable {
            // A hard-linked file frees space only when every link to it goes.
            for info in links.values where info.seen >= info.linkCount {
                guard let bytes = info.privateBytes else {
                    privateSizeMissing = true
                    continue
                }
                privateBytes += bytes
            }
            // A walk that missed part of the tree can't say what deleting it would free. That includes iCloud-only
            // folders: never listed, so it's unknown what's on disk below them.
            let incomplete = result.refusedFolders > 0 || result.failedReads > 0 || result.iCloudOnlyFolders > 0
            result.reclaimableBytes = privateSizeMissing || incomplete ? nil : privateBytes
        }
        return result
    }
}
