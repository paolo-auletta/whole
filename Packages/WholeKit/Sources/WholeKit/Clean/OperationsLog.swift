import Darwin
import Dispatch
import Foundation
import Synchronization

/// One durable item outcome or run summary. Optional item fields do not apply to a summary.
public struct OperationsLogEntry: Codable, Sendable, Equatable {
    public var recordedAt: Date
    public var runID: String
    public var itemCount: Int?
    public var kind: String
    public var planID: String?
    public var rule: String?
    /// The plan's id for the item.
    public var itemID: String?
    /// Fixed text in place of a private name, which is never logged. `path` and `location` are then omitted.
    public var label: String?
    public var operationID: String?
    public var path: String?
    public var estimatedBytes: UInt64?
    public var outcome: String?
    public var reason: String?
    public var location: String?
    public var totals: Totals?
    /// On a start and a run: whether it could touch anything, and who asked (`app` or `cli`).
    public var dryRun: Bool?
    public var origin: String?

    public struct Totals: Codable, Sendable, Equatable {
        public var counts: [String: Int]
        public var deletedBytes: UInt64
        public var trashedBytes: UInt64
        public var skippedBytes: UInt64
        public var failedBytes: UInt64
        public var conflictBytes: UInt64
        public var freeSpaceChange: Int64?
        /// Items in `counts` whose size isn't in any sum.
        public var unknownSizeItems: Int?

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(counts, forKey: .counts)
            try c.encode(deletedBytes, forKey: .deletedBytes)
            try c.encode(trashedBytes, forKey: .trashedBytes)
            try c.encode(skippedBytes, forKey: .skippedBytes)
            try c.encode(failedBytes, forKey: .failedBytes)
            try c.encode(conflictBytes, forKey: .conflictBytes)
            try c.encode(freeSpaceChange, forKey: .freeSpaceChange)
            try c.encodeIfPresent(unknownSizeItems, forKey: .unknownSizeItems)
        }
    }

    private static func singlePlanID(_ planIDs: [String?]) -> String? {
        guard let first = planIDs.first.flatMap({ $0 }) else { return nil }
        let bytes = Array(first.utf8)
        return planIDs.allSatisfy { $0.map { Array($0.utf8) == bytes } ?? false } ? first : nil
    }

    static func start(_ request: DeletionRunRequest, dryRun: Bool) -> Self {
        Self(
            recordedAt: Date(), runID: request.runID, itemCount: request.items.count, kind: "start",
            planID: request.planID ?? singlePlanID(request.items.map(\.planID)), dryRun: dryRun,
            origin: request.origin)
    }

    static let maxBytes = UInt64(Int64.max)

    private static func cappedReason(_ value: String, limit: Int = 256) -> String {
        guard value.utf8.count > limit else { return value }
        var result = ""
        var bytes = 0
        for character in value {
            let count = character.utf8.count
            if bytes + count > limit { break }
            result.append(character)
            bytes += count
        }
        return result
    }

    private static func label(_ outcome: DeletionResult.Outcome) -> String {
        switch outcome {
        case .deleted: "deleted"
        case .trashed: "trashed"
        case .skipped: "skipped"
        case .failed: "failed"
        case .conflict: "conflict"
        }
    }

    static func item(_ result: DeletionResult, runID: String) -> Self {
        let outcome = label(result.outcome)
        let reason: String?
        switch result.outcome {
        case .deleted, .trashed: reason = nil
        case .skipped(let value), .failed(let value), .conflict(let value): reason = cappedReason(value)
        }
        let publishPaths = result.ruleProduced && result.rule != nil && result.privateLabel == nil
        return Self(
            recordedAt: Date(), runID: runID, kind: "item", planID: result.planID, rule: result.rule,
            itemID: result.itemID, label: result.privateLabel, operationID: result.operationID,
            path: publishPaths ? result.path : nil,
            estimatedBytes: result.estimatedBytes.map { min($0, maxBytes) },
            outcome: outcome, reason: reason, location: publishPaths ? result.location : nil)
    }

    static func summary(
        _ run: DeletionRun, runID: String, planID: String? = nil, origin: String? = nil, dryRun: Bool? = nil
    ) -> Self {
        var totals = Totals(
            counts: [:], deletedBytes: 0, trashedBytes: 0, skippedBytes: 0,
            failedBytes: 0, conflictBytes: 0, freeSpaceChange: run.freeSpaceChange,
            unknownSizeItems: run.items.count { $0.estimatedBytes == nil })
        // Saturate byte sums at Int64.max so IPC JSONValue keeps exact integer precision.
        func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let clamped = min(b, maxBytes)
            return a >= maxBytes - clamped ? maxBytes : a + clamped
        }
        for value in run.items {
            totals.counts[label(value.outcome), default: 0] += 1
            totals.deletedBytes = add(totals.deletedBytes, value.deletedBytes)
            totals.trashedBytes = add(totals.trashedBytes, value.trashedBytes)
            switch value.outcome {
            case .skipped: totals.skippedBytes = add(totals.skippedBytes, value.estimatedBytes ?? 0)
            case .failed: totals.failedBytes = add(totals.failedBytes, value.estimatedBytes ?? 0)
            case .conflict: totals.conflictBytes = add(totals.conflictBytes, value.estimatedBytes ?? 0)
            default: break
            }
        }
        return Self(
            recordedAt: Date(), runID: runID, kind: "run",
            planID: planID ?? singlePlanID(run.items.map(\.planID)),
            totals: totals, dryRun: dryRun, origin: origin)
    }

    /// Without a path or location that names something of the user's own, whatever wrote it.
    func redacted(by privacy: CleanPrivacy?) -> Self {
        guard [path, location].contains(where: { $0.map { privacy?.isPrivate($0) ?? true } ?? false }) else {
            return self
        }
        var entry = self
        entry.path = nil
        entry.location = nil
        entry.label = label ?? "Protected item"
        return entry
    }
}

public struct OperationsLogSnapshot: Codable, Sendable, Equatable {
    public var entries: [OperationsLogEntry]
    public var skippedLines: Int = 0

    public init(entries: [OperationsLogEntry], skippedLines: Int = 0) {
        self.entries = entries
        self.skippedLines = skippedLines
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode([OperationsLogEntry].self, forKey: .entries)
        skippedLines = try c.decodeIfPresent(Int.self, forKey: .skippedLines) ?? 0
    }
}

/// The log actor exposes bounded, on-demand reads. Its writer is shared with the chokepoint's filesystem queue.
public actor OperationsLog {
    private let reader: BlockingReader<Result<OperationsLogSnapshot, WholeError>>

    public init(flavor: Flavor) {
        self.init(writer: OperationsLogWriter(home: userHomeDirectory(), flavor: flavor))
    }

    #if DEBUG
        init(testHome: String?, flavor: Flavor = .release, limit: Int = OperationsLogWriter.fileLimit) {
            self.init(writer: OperationsLogWriter(home: testHome, flavor: flavor, limit: limit))
        }
    #endif

    private init(writer: OperationsLogWriter) {
        reader = BlockingReader(
            on: DispatchQueue(label: "dev.whole.operations-log", qos: .utility), timeout: .seconds(2)
        ) {
            do { return .success(try writer.readSnapshot()) } catch {
                return .failure(WholeError(.internal, "Couldn't read the operations log."))
            }
        }
    }

    public func snapshot(planID: String? = nil) async throws(WholeError) -> OperationsLogSnapshot {
        guard let result = await reader.value() else {
            throw WholeError(.timeout, "Reading the operations log timed out.")
        }
        var snapshot = try result.get()
        if let planID {
            let expected = Array(planID.utf8)
            snapshot.entries = snapshot.entries.filter { $0.planID.map { Array($0.utf8) == expected } ?? false }
        }
        return snapshot
    }
}

/// All calls run on owned blocking queues. A fixed advisory lock also serializes distinct reader/writer instances.
/// Only our fixed log files are truncated/rotated. No caller path or environment override is accepted.
final class OperationsLogWriter: Sendable {
    static let fileLimit = 512 * 1024
    static let entryLimit = 32 * 1024
    private let home: String?
    private let privacy: CleanPrivacy?
    private let limit: Int
    private let sync: @Sendable (Int32) throws -> Void
    private let parts: [String]
    private let syncedDirectories = Mutex(false)
    private let lockTimeout: Duration = .seconds(2)

    init(
        home: String? = userHomeDirectory(), flavor: Flavor = .release, limit: Int = fileLimit,
        sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
    ) {
        self.sync = sync
        self.home = home
        privacy = home.map(CleanPrivacy.init)
        parts = ["Library", "Application Support", flavor.supportDirectoryName, "OperationsLog"]
        self.limit = limit
    }

    private func directory(create: Bool) throws -> DeletionFD? {
        guard let home else { throw DeletionFailure.skip("home unavailable") }
        let needsChainSync = create && syncedDirectories.withLock { !$0 }
        var current = try DeletionFS.home(home)
        var chain: [DeletionFD] = needsChainSync ? [current] : []
        for (index, name) in parts.enumerated() {
            var created = false
            if create {
                if mkdirat(current.raw, name, 0o700) == 0 {
                    created = true
                } else if errno != EEXIST {
                    throw DeletionFailure.system("create log directory", errno)
                }
            }
            let raw = openat(current.raw, name, DeletionFS.directoryFlags)
            if raw < 0 && errno == ENOENT && !create { return nil }
            let next = try DeletionFD(raw)
            var info = stat()
            guard fstat(next.raw, &info) == 0, info.st_uid == getuid(),
                index != parts.count - 1 || info.st_mode & 0o777 == 0o700
            else {
                throw DeletionFailure.skip("unsafe log directory")
            }
            if created && !needsChainSync { try sync(current.raw) }
            current = next
            if needsChainSync { chain.append(next) }
        }
        if needsChainSync {
            for fd in chain { try sync(fd.raw) }
            syncedDirectories.withLock { $0 = true }
        }
        return current
    }

    private func file(_ directory: Int32, _ name: String, create: Bool = false) throws -> DeletionFD? {
        let flags = O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var created = false
        var raw: Int32
        if create {
            raw = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | flags, 0o600)
            if raw >= 0 { created = true } else if errno == EEXIST { raw = openat(directory, name, O_RDWR | flags) }
        } else {
            raw = openat(directory, name, O_RDONLY | flags)
        }
        if raw < 0 && errno == ENOENT && !create { return nil }
        let fd = try DeletionFD(raw)
        var info = stat()
        guard fstat(fd.raw, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o777 == 0o600
        else {
            throw DeletionFailure.skip("unsafe log file")
        }
        if created { try sync(directory) }
        return fd
    }

    private func locked<T>(create: Bool, _ body: (DeletionFD) throws -> T) throws -> T? {
        guard let directory = try directory(create: create) else { return nil }
        // Reads never create a file. A missing lock means no writer has initialized the log yet.
        guard let lock = try file(directory.raw, "lock", create: create) else { return nil }
        // Waiting happens only on owned filesystem queues. The actor's bounded reader still enforces
        // each IPC deadline, even when a writer is stalled in fsync or another process holds this lock.
        if create {
            let deadline = ContinuousClock.now + lockTimeout
            while flock(lock.raw, LOCK_EX | LOCK_NB) != 0 {
                if errno == EINTR { continue }
                guard errno == EWOULDBLOCK else { throw DeletionFailure.system("lock operations log", errno) }
                guard ContinuousClock.now < deadline else {
                    throw DeletionFailure.skip("operations log lock timed out")
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
        } else {
            while flock(lock.raw, LOCK_SH) != 0 {
                if errno == EINTR { continue }
                throw DeletionFailure.system("lock operations log", errno)
            }
        }
        defer { flock(lock.raw, LOCK_UN) }
        return try body(directory)
    }

    private func data(_ fd: Int32) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw DeletionFailure.system("seek log", errno) }
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, result.count + count <= limit else {
                throw DeletionFailure.skip("oversized or unreadable log")
            }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }

    func append(_ entry: OperationsLogEntry) throws {
        var line = try WholeJSON.makeEncoder().encode(entry.redacted(by: privacy))
        line.append(10)
        guard line.count <= min(limit, Self.entryLimit) else {
            throw DeletionFailure.skip("operations log entry too large")
        }
        _ = try locked(create: true) { directory in
            var fd = try file(directory.raw, "current.jsonl", create: true)!
            var end = try repairTail(fd.raw)
            if end + line.count > limit {
                // Rotation atomically replaces only our previous segment. Validate a pre-existing destination.
                _ = try file(directory.raw, "previous.jsonl")
                try sync(fd.raw)
                guard renameat(directory.raw, "current.jsonl", directory.raw, "previous.jsonl") == 0 else {
                    throw DeletionFailure.system("rotate log", errno)
                }
                try sync(directory.raw)
                fd = try file(directory.raw, "current.jsonl", create: true)!
                end = try repairTail(fd.raw)
            }
            guard lseek(fd.raw, 0, SEEK_END) >= 0 else { throw DeletionFailure.system("seek log", errno) }
            do {
                try line.withUnsafeBytes { bytes in
                    var offset = 0
                    while offset < bytes.count {
                        let count = Darwin.write(fd.raw, bytes.baseAddress! + offset, bytes.count - offset)
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw DeletionFailure.system("write log", errno) }
                        offset += count
                    }
                }
                try sync(fd.raw)
            } catch {
                _ = ftruncate(fd.raw, off_t(end))
                throw error
            }
        }
    }

    /// Inspect at most the last entry, rather than reading a segment for each append.
    private func repairTail(_ fd: Int32) throws -> Int {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= 0, info.st_size <= limit else {
            throw DeletionFailure.skip("oversized or unreadable log")
        }
        let size = Int(info.st_size)
        guard size > 0 else { return 0 }
        func tail(_ count: Int) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: count)
            var offset = 0
            while offset < count {
                let readCount = bytes.withUnsafeMutableBytes {
                    pread(fd, $0.baseAddress! + offset, count - offset, off_t(size - count + offset))
                }
                if readCount < 0 && errno == EINTR { continue }
                guard readCount > 0 else { throw DeletionFailure.skip("unreadable log tail") }
                offset += readCount
            }
            return bytes
        }
        if try tail(1)[0] == 10 { return size }
        let bytes = try tail(min(size, Self.entryLimit))
        let end: Int
        if let newline = bytes.lastIndex(of: 10) {
            end = size - bytes.count + newline + 1
        } else if size == bytes.count {
            end = 0
        } else {
            throw DeletionFailure.skip("log tail exceeds entry limit")
        }
        guard ftruncate(fd, off_t(end)) == 0 else { throw DeletionFailure.system("repair log tail", errno) }
        return end
    }

    func read() throws -> [OperationsLogEntry] { try readSnapshot().entries }

    func readSnapshot() throws -> OperationsLogSnapshot {
        try locked(create: false) { directory in
            var snapshot = OperationsLogSnapshot(entries: [])
            let decoder = WholeJSON.makeDecoder()
            for name in ["previous.jsonl", "current.jsonl"] {
                guard let fd = try file(directory.raw, name) else { continue }
                let bytes = try data(fd.raw)
                guard let end = bytes.lastIndex(of: 10) else { continue }
                for line in bytes.prefix(through: end).split(separator: 10, omittingEmptySubsequences: false).dropLast()
                {
                    if let entry = try? decoder.decode(OperationsLogEntry.self, from: Data(line)) {
                        snapshot.entries.append(entry.redacted(by: privacy))
                    } else {
                        snapshot.skippedLines += 1
                    }
                }
            }
            return snapshot
        } ?? OperationsLogSnapshot(entries: [])
    }
}
