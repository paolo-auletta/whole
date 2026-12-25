import Dispatch
import Foundation
import Synchronization

/// A rule-produced item, with the identity and reclaimable-byte estimate captured by its plan.
public struct DeletionItem: Sendable {
    public enum Kind: String, Sendable, Codable { case file, directory }
    public enum Disposal: Sendable { case permanently, trash }
    /// A complete recursive snapshot is required for a non-regenerating directory.
    /// Paths compare as exact UTF-8 bytes, as in `NestedContentsDigest`: `String` would treat different Unicode
    /// spellings as one name.
    public struct ContentsEntry: Sendable, Hashable {
        public let path: String
        public let device: Int32
        public let inode: UInt64
        public let modifiedSeconds: Int64
        public let modifiedNanoseconds: Int64
        public init(path: String, device: Int32, inode: UInt64, modifiedSeconds: Int64, modifiedNanoseconds: Int64) {
            self.path = path
            self.device = device
            self.inode = inode
            self.modifiedSeconds = modifiedSeconds
            self.modifiedNanoseconds = modifiedNanoseconds
        }

        public static func == (left: Self, right: Self) -> Bool {
            left.device == right.device && left.inode == right.inode
                && left.modifiedSeconds == right.modifiedSeconds
                && left.modifiedNanoseconds == right.modifiedNanoseconds
                && left.path.utf8.elementsEqual(right.path.utf8)
        }

        public func hash(into hasher: inout Hasher) {
            var path = path
            path.withUTF8 {
                hasher.combine($0.count)
                hasher.combine(bytes: UnsafeRawBufferPointer($0))
            }
            hasher.combine(device)
            hasher.combine(inode)
            hasher.combine(modifiedSeconds)
            hasher.combine(modifiedNanoseconds)
        }

        /// The order for comparing two snapshots.
        static func pathPrecedes(_ left: Self, _ right: Self) -> Bool {
            left.path.utf8.lexicographicallyPrecedes(right.path.utf8)
        }
    }
    public let planID: String?
    public let rule: String?
    public let contents: [ContentsEntry]?
    var entryLimit = CleanPlanLimits().itemEntries
    var cacheStamp: DeletionExamination.CacheStamp?
    public let path: String
    public let device: Int32
    public let inode: UInt64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int64
    public let kind: Kind
    public let regenerates: Bool
    /// Nil when the size is unknown.
    public let estimatedBytes: UInt64?
    public let disposal: Disposal
    /// The plan's id for it, which results and logs use instead of its name.
    public let itemID: String?
    /// Set when the path is a private name: the fixed text logged in its place.
    public let privateLabel: String?

    public init(
        path: String, device: Int32, inode: UInt64, modifiedSeconds: Int64,
        modifiedNanoseconds: Int64, kind: Kind, regenerates: Bool, estimatedBytes: UInt64?,
        disposal: Disposal, contents: [ContentsEntry]? = nil, planID: String? = nil, rule: String? = nil,
        itemID: String? = nil, privateLabel: String? = nil
    ) {
        self.itemID = itemID
        self.privateLabel = privateLabel
        self.planID = planID
        self.rule = rule
        self.contents = contents
        self.path = path
        self.device = device
        self.inode = inode
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.kind = kind
        self.regenerates = regenerates
        self.estimatedBytes = estimatedBytes
        self.disposal = disposal
    }

    /// Frozen folders require a full snapshot. Safe cache plans use an in-memory change detector.
    var isFrozen: Bool { disposal == .trash || !regenerates }
}

public struct DeletionResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case deleted, trashed
        case skipped(String), failed(String), conflict(String)
    }
    public let path: String
    public let outcome: Outcome
    public let deletedBytes: UInt64
    public let trashedBytes: UInt64
    /// Original or alternate restored path, or the staging object. Nil when its location is unknown.
    public var location: String? = nil
    public var planID: String? = nil
    public var rule: String? = nil
    /// Nil when unknown.
    public var estimatedBytes: UInt64?
    var itemID: String? = nil
    var privateLabel: String? = nil
    /// False for malformed recovery records and orphan staging objects; never expose internal listings over IPC.
    var ruleProduced = true
    var blocksDisposal = false
    var operationID: String? = nil
    var disposal = DeletionItem.Disposal.permanently
    /// Of a trashed item, for its receipt only: it holds the raw names.
    var restore: CleanReceiptRestore? = nil
    var unavailableReason: CleanReceiptRestoreState.Reason? = nil
}

public struct DeletionRun: Sendable {
    public let items: [DeletionResult]
    /// Available bytes after minus before, including unrelated activity and snapshots. Nil if unreadable.
    public let freeSpaceChange: Int64?
    public var logError: String? = nil
    public var skippedReason: String? = nil
    /// The one in the log.
    var runID = ""
    /// Nothing could be touched, whatever the outcomes.
    var dryRun = false
    /// Recovery couldn't look at the staging folder, so what's in it is unknown.
    var recoveryFailed = false
    /// The run's receipt, once it exists.
    var receiptID: String? = nil
    /// The receipt couldn't be started, so nothing was touched, or lacks part of this run. In recovery, that of an
    /// earlier run couldn't be completed.
    var receiptError: WholeError? = nil
}

/// What a run may really do. Each is turned on by its own reviewed gate, in this source only: no setting, environment
/// variable, command or request reaches them.
struct DeletionGates: Sendable, Equatable {
    /// Permanent deletion of Safe items (#43).
    var safeDeletion: Bool
    /// Moving approved Review items to the Trash (#118).
    var reviewTrash: Bool

    static let shipped = DeletionGates(safeDeletion: true, reviewTrash: false)
    static let dryRun = DeletionGates(safeDeletion: false, reviewTrash: false)

    static func localBuild(_ flavor: Flavor) -> Self {
        #if DEBUG && !WHOLE_LOCAL_SAFE_CLEAN
            if flavor == .debug { return .dryRun }
        #endif
        return .shipped
    }

    var anyOpen: Bool { safeDeletion || reviewTrash }

    /// The gates these items need that are off. A run is live only when there are none.
    func closed(for disposals: some Sequence<DeletionItem.Disposal>) -> [CleanGate] {
        let needed = Set(disposals)
        return (needed.contains(.permanently) && !safeDeletion ? [.safeDeletion] : [])
            + (needed.contains(.trash) && !reviewTrash ? [.reviewTrash] : [])
    }
}

/// The answer of the last check before one item is touched.
enum DeletionCheck: Sendable, Equatable {
    /// `kept` is what the user chose to keep: finding any of it in the item skips it.
    case proceed(kept: CleanKept = .init())
    case skip(String)
}

/// One whole run: what it's logged as, and what is asked between its items.
struct DeletionRunRequest: Sendable {
    var items: [DeletionItem]
    var runID = UUID().uuidString
    var planID: String?
    var origin: String?
    var command: CleanRunCommand?
    /// The session it's recorded in, for its receipt.
    var sessionID: String?
    /// Every guard of the item at this index, asked after the previous item is finished and right before this one.
    /// Nil, only in tests of the chokepoint's own checks, asks nothing. In Release nil skips every item.
    var check: (@Sendable (Int) async -> DeletionCheck)?
    /// Repeat activity checks after recursive preflight, outside the preview cache.
    var activity: (@Sendable (Int, String?) async -> DeletionCheck)?
    var keepGate: CleanKeepGate?
    var recovered: (@Sendable (DeletionRun) -> Void)?
    /// Once there's a reason, no other item starts.
    var stop: @Sendable () -> String? = { nil }
    /// After each item, on the chokepoint's queue.
    var progress: @Sendable (Int, DeletionResult) -> Void = { _, _ in }
    /// Past it the item's guards are unknown, so it's skipped.
    var checkTimeout = Duration.seconds(60)

    /// Waits for `check` on the chokepoint's own queue, which nothing else can use in between: an answer is never
    /// older than the item before it.
    func waitForCheck(_ index: Int, activityOnly: Bool = false, staged: String? = nil) -> DeletionCheck {
        let check: (@Sendable (Int) async -> DeletionCheck)?
        if activityOnly, let activity {
            check = { await activity($0, staged) }
        } else {
            check = self.check
        }
        let answer = Answer()
        guard let check else {
            #if DEBUG
                return .proceed()
            #else
                return answer.value.withLock { $0 }
            #endif
        }
        let done = DispatchSemaphore(value: 0)
        let work = Task {
            let value = await check(index)
            answer.value.withLock { $0 = value }
            done.signal()
        }
        let deadline = ContinuousClock.now + checkTimeout
        while done.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            let stopped = staged != nil ? nil : stop()
            guard stopped != nil || ContinuousClock.now >= deadline else { continue }
            work.cancel()
            return .skip(stopped ?? CleanRunItem.Reason.guardUnknown.rawValue)
        }
        // Once staged, finish this item even on quit. Activity checks and their deadline still apply.
        if staged != nil { return answer.value.withLock { $0 } }
        return stop().map(DeletionCheck.skip) ?? answer.value.withLock { $0 }
    }

    private final class Answer: Sendable {
        let value = Mutex(DeletionCheck.skip(CleanRunItem.Reason.guardUnknown.rawValue))
    }
}

/// The clean engine's only disposal entry point. Release permits only Safe deletion.
/// All blocking filesystem work, including recovery, runs on this actor's owned serial queue.
public actor DeletionChokepoint {
    /// What it may really do.
    nonisolated let gates: DeletionGates
    private let worker: DeletionWorker
    private let tool: OwningToolConfiguration
    private let queue = DispatchQueue(label: "dev.whole.deletion", qos: .utility)

    public init(flavor: Flavor) {
        tool = .init()
        let home = userHomeDirectory()
        worker = DeletionWorker(
            home: home, flavor: flavor, gates: .localBuild(flavor),
            log: OperationsLogWriter(home: home, flavor: flavor),
            receipts: DeletionReceipts(home: home, flavor: flavor))
        gates = worker.gates
    }

    #if DEBUG
        /// Internal and absent from Release. Tests own all paths beneath this temporary fake home.
        init(
            testHome: String?, flavor: Flavor = .release, live: Bool = true, gates: DeletionGates? = nil,
            hooks: DeletionWorker.Hooks = .init(), logging: Bool = false,
            tool: OwningToolConfiguration = .init(testPath: nil),
            logSync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) },
            receipts: DeletionReceipts? = nil
        ) {
            self.tool = tool
            worker = DeletionWorker(
                home: testHome, flavor: flavor, gates: gates ?? .init(safeDeletion: live, reviewTrash: live),
                hooks: hooks, log: logging ? OperationsLogWriter(home: testHome, flavor: flavor, sync: logSync) : nil,
                receipts: receipts)
            self.gates = worker.gates
        }

        /// Without any guard, so only for tests of the chokepoint's own checks.
        func run(_ items: [DeletionItem]) async -> DeletionRun {
            await run(DeletionRunRequest(items: items, origin: CleanRunOrigin.app.rawValue))
        }
    #endif

    /// Lists are read-only and allowed in dry mode. Deletes always use the disposal gate and staging lock.
    public func runOwningTool(_ command: OwningToolCommand) async -> OwningToolRun {
        let worker = worker
        let tool = tool
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: worker.runOwningTool(command, tool: tool)) }
        }
    }

    /// `simctl list devices -j` for planning. Writes no log entry.
    func simulatorList() async -> Data? {
        let worker = worker
        let tool = tool
        return await queue.stoppable { _ in worker.simulatorList(tool: tool) }
    }

    /// `simctl runtime list -j` for planning. Writes no log entry.
    func simulatorRuntimes() async -> OwningToolReading {
        let worker = worker
        let tool = tool
        return await queue.stoppable { $0.isSet ? .failed : worker.planningList(.runtimes, tool: tool) }
    }

    /// Disposal's own checks on one item, read-only, with its size and (for Review) its contents. Never stages,
    /// recovers, locks or logs.
    func examine(_ request: DeletionExamination.Request) async -> Result<
        DeletionExamination, DeletionExamination.Failure
    > {
        let worker = worker
        return await queue.stoppable { worker.examine(request, stop: $0) }
    }

    /// `examine` for a few items at once, answered in their order. They share one turn on the serial queue, so a run
    /// never overlaps them, just as with one item.
    func examine(_ requests: [DeletionExamination.Request]) async -> [Result<
        DeletionExamination, DeletionExamination.Failure
    >] {
        let worker = worker
        return await queue.stoppable { stop in
            let results = Mutex(
                [Result<DeletionExamination, DeletionExamination.Failure>?](
                    repeating: nil, count: requests.count))
            DispatchQueue.concurrentPerform(iterations: requests.count) { index in
                let result = worker.examine(requests[index], stop: stop)
                results.withLock { $0[index] = result }
            }
            return results.withLock { $0.map { $0 ?? .failure(.incomplete) } }
        }
    }

    /// Whether `~/.Trash` opens as a real folder on the home volume. It can need Full Disk Access.
    func trashIsAvailable() async -> Bool {
        let worker = worker
        return await queue.stoppable { _ in worker.trashIsAvailable() }
    }

    /// One run over these items, in order, with one log run id. Cancelling the task doesn't interrupt it: an item is
    /// never left halfway, and `stop` ends the run between items. Live only if every item's gate is on.
    func run(_ request: DeletionRunRequest) async -> DeletionRun {
        let worker = worker
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: worker.run(request)) }
        }
    }

    /// Read-only plan snapshot using the same policy and no-follow walk as disposal validation.
    /// Symlinks are leaves. Refused or unreadable directories return nil.
    /// The listing must never cross IPC; only item paths produced by reviewed rules may (see STACK threat model).
    public func contentsSnapshot(of path: String) async -> [DeletionItem.ContentsEntry]? {
        let worker = worker
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: worker.contentsSnapshot(of: path)) }
        }
    }

    /// Recovery only restores. It never resumes a disposal from an earlier run.
    /// A logging failure stops recovery, retaining completed outcomes and setting logError.
    /// Does nothing while every gate is off. `CleanEngine` decides when.
    func recover() async -> DeletionRun {
        let worker = worker
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: worker.loggedRecovery()) }
        }
    }

    /// Looks after stored receipts: drops the expired, and forgets the names of items no longer in the Trash. It puts
    /// nothing back and never asks for access, so it runs whatever the gates are.
    @discardableResult func maintainReceipts() async -> WholeError? {
        let worker = worker
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: worker.maintainReceipts()) }
        }
    }
}
