import Dispatch
import Foundation
import Synchronization

/// The app publishes only its overview and running flag here. IPC never waits for the main actor or holds a tree.
public final class DiskStatusState: Sendable {
    struct Snapshot: Sendable {
        var scanning = false
        var overviewLoaded = false
        var overview: DiskScanOverview?
    }

    private let state = Mutex(Snapshot())

    public init() {}

    public func setScanning(_ scanning: Bool) { state.withLock { $0.scanning = scanning } }

    public func setOverview(_ overview: DiskScanOverview?) {
        state.withLock {
            $0.overview = overview
            $0.overviewLoaded = true
        }
    }

    func snapshot() -> Snapshot { state.withLock { $0 } }
}

/// The saved scan's public overview. Folder paths are revalidated before this value is built.
public struct DiskStatus: Codable, Sendable, Equatable {
    public var sampledAt: Date
    public var scanning: Bool
    /// `available`, `none`, or `legacy` (the saved format has no overview). Extensible.
    public var state: String
    public var last: Scan?

    public struct Scan: Codable, Sendable, Equatable {
        public var root: String
        public var scannedWholeDisk: Bool
        public var scannedAt: Date
        /// Derived from the saved start time and duration; no file timestamp or format migration needed.
        public var finishedAt: Date
        public var durationMs: Int
        public var categories: [String: UInt64]
        public var largest: [Folder]
        public var volume: Volume?
        public var summary: Summary

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(root, forKey: .root)
            try c.encode(scannedWholeDisk, forKey: .scannedWholeDisk)
            try c.encode(scannedAt, forKey: .scannedAt)
            try c.encode(finishedAt, forKey: .finishedAt)
            try c.encode(durationMs, forKey: .durationMs)
            try c.encode(categories, forKey: .categories)
            try c.encode(largest, forKey: .largest)
            try c.encode(volume, forKey: .volume)
            try c.encode(summary, forKey: .summary)
        }
    }

    public struct Folder: Codable, Sendable, Equatable {
        public var path: String
        public var allocatedBytes: UInt64
        public var complete: Bool
    }

    public struct Volume: Codable, Sendable, Equatable {
        public var totalBytes: UInt64
        public var availableBytes: UInt64
        public var purgeableBytes: UInt64?

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(totalBytes, forKey: .totalBytes)
            try c.encode(availableBytes, forKey: .availableBytes)
            try c.encode(purgeableBytes, forKey: .purgeableBytes)
        }
    }

    public struct Summary: Codable, Sendable, Equatable {
        public var refusedFolders: Int
        public var failedReads: Int
        public var iCloudOnlyFiles: Int
        public var iCloudOnlyBytes: UInt64
        public var iCloudOnlyFolders: Int
        public var hiddenBytes: UInt64?

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(refusedFolders, forKey: .refusedFolders)
            try c.encode(failedReads, forKey: .failedReads)
            try c.encode(iCloudOnlyFiles, forKey: .iCloudOnlyFiles)
            try c.encode(iCloudOnlyBytes, forKey: .iCloudOnlyBytes)
            try c.encode(iCloudOnlyFolders, forKey: .iCloudOnlyFolders)
            try c.encode(hiddenBytes, forKey: .hiddenBytes)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sampledAt, forKey: .sampledAt)
        try c.encode(scanning, forKey: .scanning)
        try c.encode(state, forKey: .state)
        try c.encode(last, forKey: .last)
    }
}

/// `disk.status` reads only an overview, on one bounded blocking reader. No scan, tree load, or idle work.
public struct DiskStatusService: IPCHandler {
    public static let method = "disk.status"
    public static let maxFolders = 20
    public static let maxPathBytes = 4096
    public static let maxReplyBytes = 128 * 1024

    private let reader: BlockingReader<Result<DiskStatus, WholeError>>

    public init(state: DiskStatusState, store: DiskScanStore?, home: String) {
        self.init(state: state, protectedRoots: .diskIPC(home: home), loadOverview: { try store?.loadOverview() })
    }

    /// Injected saved-file boundary; path validation uses the scanner's descriptor-based walk, including in tests.
    public init(
        state: DiskStatusState, protectedRoots: ProtectedRoots,
        loadOverview: @escaping @Sendable () throws -> DiskScanSaved?,
        now: @escaping @Sendable () -> Date = { Date() }, timeout: Duration = .seconds(2)
    ) {
        reader = BlockingReader(
            on: DispatchQueue(label: "dev.whole.disk-status", qos: .utility), timeout: timeout,
            stoppable: { stop in
                do {
                    var snapshot = state.snapshot()
                    var saved: DiskScanSaved?
                    if !snapshot.overviewLoaded {
                        saved = try loadOverview()
                        // A scan may have finished, or the app loaded/invalidated its overview during the read.
                        snapshot = state.snapshot()
                    }
                    let overview: DiskScanOverview?
                    if snapshot.overviewLoaded {
                        overview = snapshot.overview
                    } else if case .overview(let value) = saved {
                        overview = value
                    } else {
                        overview = nil
                    }
                    var status = DiskStatus(
                        sampledAt: now(), scanning: snapshot.scanning,
                        state: !snapshot.overviewLoaded && saved == .treeOnly ? "legacy" : "none", last: nil)
                    guard let overview else { return .success(status) }
                    let protected = protectedRoots.resolve(isCancelled: { stop.isSet })
                    // A largest-folder row may be a protected root itself, as an aggregate; never the saved root, whose
                    // categories would describe what's inside it.
                    func safe(_ path: String, allowingProtectedRoot: Bool = false) -> String? {
                        guard path.utf8.first == UInt8(ascii: "/"), path.utf8.count <= Self.maxPathBytes else {
                            return nil
                        }
                        guard
                            let checked = DiskScanner.overviewPath(
                                path, protected: protected, allowingProtectedRoot: allowingProtectedRoot,
                                isCancelled: { stop.isSet }),
                            checked.utf8.count <= Self.maxPathBytes
                        else { return nil }
                        return checked
                    }
                    // A nonstandard saved root may itself be private or no longer readable. Fail closed, without
                    // reflecting its path in an error. The app can still display its own saved scan.
                    guard let root = safe(overview.root) else {
                        return .failure(
                            WholeError(
                                .pathUnreadable, "The saved scan's root can't be shared.",
                                hint: "Open the app's Disk section, or run whole disk analyze for a fresh scan."))
                    }
                    var seen: Set<String> = []
                    let largest = overview.largest.prefix(Self.maxFolders).compactMap { row -> DiskStatus.Folder? in
                        guard !stop.isSet, let path = safe(row.path, allowingProtectedRoot: true),
                            seen.insert(ProtectedIdentities.key(path)).inserted
                        else { return nil }
                        return DiskStatus.Folder(
                            path: path, allocatedBytes: row.allocatedBytes,
                            complete: row.isReadable && !row.listingFailed)
                    }
                    let summary = overview.summary
                    let milliseconds = summary.duration / .milliseconds(1)
                    guard milliseconds.isFinite, milliseconds >= 0, milliseconds < Double(Int.max) else {
                        return .failure(WholeError(.internal, "The saved scan has an invalid duration."))
                    }
                    let finishedAt = summary.scannedAt.addingTimeInterval(summary.duration / .seconds(1))
                    let volume = overview.volume.map {
                        DiskStatus.Volume(
                            totalBytes: $0.totalBytes, availableBytes: $0.availableBytes,
                            purgeableBytes: $0.purgeableBytes)
                    }
                    status.state = "available"
                    status.last = DiskStatus.Scan(
                        root: root, scannedWholeDisk: overview.scannedWholeDisk, scannedAt: summary.scannedAt,
                        finishedAt: finishedAt, durationMs: Int(milliseconds),
                        categories: Dictionary(
                            uniqueKeysWithValues: overview.categories.largestFirst.map {
                                ($0.category.rawValue, $0.bytes)
                            }), largest: largest, volume: volume,
                        summary: .init(
                            refusedFolders: summary.refusedFolders, failedReads: summary.failedReads,
                            iCloudOnlyFiles: summary.iCloudOnlyFiles, iCloudOnlyBytes: summary.iCloudOnlyBytes,
                            iCloudOnlyFolders: summary.iCloudOnlyFolders, hiddenBytes: summary.hiddenBytes))
                    // Copy the current flag after disk reads; retain the completed overview throughout a rescan.
                    status.scanning = state.snapshot().scanning
                    return .success(status)
                } catch {
                    // Never reflect saved paths, names, or file errors across the IPC boundary.
                    return .failure(
                        WholeError(
                            .internal, "Couldn't read the saved disk overview.",
                            hint: "Open the app's Disk section, or run whole disk analyze for a fresh scan."))
                }
            })
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        guard let result = await reader.value() else {
            return .failure(WholeError(.timeout, "Reading the saved disk overview timed out."))
        }
        do {
            let status = try result.get()
            guard try WholeJSON.makeEncoder().encode(status).count <= Self.maxReplyBytes else {
                return .failure(WholeError(.replyTooLarge, "The saved disk overview is too large to send."))
            }
            return .data(try WholeJSON.value(of: status))
        } catch let error as WholeError {
            return .failure(error)
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the saved disk overview."))
        }
    }
}
