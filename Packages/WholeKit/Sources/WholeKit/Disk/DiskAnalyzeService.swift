import Darwin
import Foundation

/// Answers `disk.analyze` over IPC (`whole disk analyze`, docs/CLI.md). Read-only.
///
/// Every scan runs with `ProtectedRoots`, so neither the reply nor a progress frame lists anything below a protected
/// root, whatever path or depth is asked for (AGENTS.md threat model). A path at or below a protected root is answered
/// with that root alone, the same way whether the rest of the path exists or not, and an error never names a path.
/// One analysis runs at a time; the next waits for it. A scan can take minutes, so the request has no deadline: it
/// ends with the scan, or when the client goes away (its task is cancelled, which stops the scan).
public struct DiskAnalyzeService: IPCHandler {
    public static let reuseMethod = "disk.analyze.reuse"
    public static let method = "disk.analyze"
    /// The deepest `depth` a request may ask for.
    public static let maxDepth = 32
    public static let defaultDepth = 1
    public static let topRange = 1...100

    private static let invalidTop = WholeError(
        .usage, "The top count must be a whole number from \(topRange.lowerBound) to \(topRange.upperBound).")

    public struct Parameters: Sendable, Equatable {
        /// An absolute path.
        public var path: String
        public var depth: Int
        public var reclaimable: Bool
        public var keep = false
        public var scanID: String?
        public var top: Int?

        public init(
            path: String, depth: Int = DiskAnalyzeService.defaultDepth, reclaimable: Bool = false, top: Int? = nil
        ) {
            self.path = path
            self.depth = depth
            self.reclaimable = reclaimable
            self.top = top
        }

        public var json: JSONValue {
            var fields: [String: JSONValue] = [
                "path": .string(path), "depth": .int(Int64(depth)), "reclaimable": .bool(reclaimable),
            ]
            if keep { fields["keep"] = .bool(true) }
            if let scanID { fields["scanID"] = .string(scanID) }
            if let top { fields["top"] = .int(Int64(top)) }
            return .object(fields)
        }

        /// Reads `{path, depth?, reclaimable?, top?}`, or a `usage` error.
        public init(_ params: JSONValue) throws(WholeError) {
            guard case .string(let path)? = params["path"], path.utf8.first == UInt8(ascii: "/"),
                !path.utf8.contains(0)
            else {
                throw WholeError(.usage, "disk.analyze needs an absolute path.")
            }
            var depth = DiskAnalyzeService.defaultDepth
            switch params["depth"] {
            case nil, .null?: break
            case .int(let value)? where (0...Int64(DiskAnalyzeService.maxDepth)).contains(value): depth = Int(value)
            default:
                throw WholeError(.usage, "The depth must be a whole number from 0 to \(DiskAnalyzeService.maxDepth).")
            }
            var reclaimable = false
            switch params["reclaimable"] {
            case nil, .null?: break
            case .bool(let value)?: reclaimable = value
            default: throw WholeError(.usage, "reclaimable must be true or false.")
            }
            var top: Int?
            switch params["top"] {
            case nil, .null?: break
            case .int(let value)? where DiskAnalyzeService.topRange.contains(Int(value)): top = Int(value)
            default: throw DiskAnalyzeService.invalidTop
            }
            self.init(path: path, depth: depth, reclaimable: reclaimable, top: top)
            if let value = params["keep"] {
                guard case .bool(let flag) = value else { throw WholeError(.usage, "Invalid keep flag.") }
                keep = flag
            }
            if let value = params["scanID"] {
                guard case .string(let id) = value, UUID(uuidString: id) != nil else {
                    throw WholeError(.usage, "Invalid scan ID.")
                }
                scanID = id
            }
        }
    }

    private let protectedRoots: ProtectedRoots
    private let calls: DiskScanner.Calls
    private let workers: Int
    private let progressInterval: Duration
    private let maxReplyBytes: Int
    /// The app's build, for its name in messages (`Whole` or `Whole Dev`).
    private let flavor: Flavor
    /// The user's home folder, for the categories' rules from `~` (`DiskCategoryRules`).
    private let home: String?
    private let retained = RetainedDiskScan()
    private let turns = ScanTurns()

    /// `home` is the user's home folder, for `ProtectedRoots.diskIPC(home:)`.
    public init(
        home: String, calls: DiskScanner.Calls = .live, workers: Int = DiskScanner.defaultWorkers,
        progressInterval: Duration = .milliseconds(250), maxReplyBytes: Int = FrameCodec.maxPayloadBytes - 4096,
        flavor: Flavor = .release
    ) {
        self.init(
            protectedRoots: .diskIPC(home: home), calls: calls, workers: workers, progressInterval: progressInterval,
            maxReplyBytes: maxReplyBytes, flavor: flavor, home: home)
    }

    public init(
        protectedRoots: ProtectedRoots, calls: DiskScanner.Calls = .live, workers: Int = DiskScanner.defaultWorkers,
        progressInterval: Duration = .milliseconds(250), maxReplyBytes: Int = FrameCodec.maxPayloadBytes - 4096,
        flavor: Flavor = .release, home: String? = nil
    ) {
        self.protectedRoots = protectedRoots
        self.home = home
        self.calls = calls
        self.workers = workers
        self.progressInterval = progressInterval
        self.maxReplyBytes = maxReplyBytes
        self.flavor = flavor
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        await respond(to: method, params: params, progress: .ignored)
    }

    public func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        guard method == Self.method || method == Self.reuseMethod else { return .unsupported(method) }
        do {
            let request = try Parameters(params)
            guard (method == Self.reuseMethod) == (request.scanID != nil) else {
                throw WholeError(.usage, "Unexpected or missing scan ID.")
            }
            let analysis = try await analyze(request, progress: progress)
            try checkSize(analysis)  // Again: the reclaimable values add to it.
            return .data(try WholeJSON.value(of: analysis))
        } catch let error as WholeError {
            return .failure(error)
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the analysis: \(error)"))
        }
    }

    /// Scans `parameters.path`, then reads each listed item's reclaimable bytes if asked. Waits for any analysis
    /// already running, and keeps its turn until this one's scanner threads have returned, so a client that goes away
    /// never leaves a scan running beside the next one.
    public func analyze(_ parameters: Parameters, progress: IPCProgress = .ignored) async throws(WholeError)
        -> DiskAnalysis
    {
        if let top = parameters.top, !Self.topRange.contains(top) { throw Self.invalidTop }
        guard await turns.acquire(onWait: { progress.send(DiskAnalyzeProgress(phase: .waiting)) }) else {
            throw Self.cancelled
        }
        let outcome: Result<DiskAnalysis, WholeError>
        do {
            outcome = .success(try await analyzeInTurn(parameters, progress: progress))
        } catch {
            outcome = .failure(error)
        }
        await turns.release()
        return try outcome.get()
    }

    private func analyzeInTurn(_ parameters: Parameters, progress: IPCProgress) async throws(WholeError)
        -> DiskAnalysis
    {
        if let id = parameters.scanID {
            guard !parameters.keep && !parameters.reclaimable else {
                throw WholeError(.usage, "A retained scan cannot be kept again or remeasured.")
            }
            guard let prepared = await retained.read(id) else {
                throw WholeError("scan-unavailable", "This scan expired or was replaced.")
            }
            let result = prepared.result
            let prefix = result.root == "/" ? "/" : result.root + "/"
            let path = parameters.path.utf8
            let focus: Int
            if path.elementsEqual(result.root.utf8) {
                focus = 0
            } else if path.starts(with: prefix.utf8),
                let index = result.tree.index(of: String(decoding: path.dropFirst(prefix.utf8.count), as: UTF8.self))
            {
                focus = index
            } else {
                throw WholeError("scan-path-unavailable", "That folder is not listed in this scan.")
            }
            var view = DiskAnalysis(prepared, depth: parameters.depth, top: parameters.top, focus: focus)
            view.scanID = id
            view.scanRoot = result.root
            view.reused = true
            return view
        }
        if parameters.keep && parameters.reclaimable { throw WholeError(.usage, "Keep only supports allocated sizes.") }
        var options = DiskScanner.Options(
            workers: workers, progressInterval: progressInterval, protectedRoots: protectedRoots)
        let result = try await scan(parameters.path, options: options) { scanProgress in
            progress.send(
                DiskAnalyzeProgress(
                    phase: scanProgress.phase == .summarizing ? .summarizing : .scanning,
                    entries: scanProgress.entries, allocatedBytes: scanProgress.allocatedBytes,
                    currentPath: scanProgress.currentFolder))
        }
        let prepared = DiskAnalysis.Prepared(result, home: home)
        var analysis = DiskAnalysis(prepared, depth: parameters.depth, top: parameters.top, focus: 0)
        if parameters.keep {
            if result.tree.folders.count <= 250_000,
                result.tree.folders.reduce(0, { $0 + $1.name.utf8.count }) <= 16 * 1024 * 1024
            {
                analysis.scanID = UUID().uuidString
                analysis.scanRoot = result.root
                analysis.reused = false
                try checkSize(analysis)
                if let id = analysis.scanID, !Task.isCancelled { await retained.save(prepared, id: id) }
            }
        }
        guard parameters.reclaimable else { return analysis }
        // Before walking every listed item again for a reply that can't be sent, with the field it will add at its
        // smallest (`"reclaimableBytes":0` on every item).
        try checkSize(analysis.withSmallestReclaimable())

        // After the main pass, and only for the items in the reply (DATA-NEEDS): each is walked again with the private
        // size on. Still through `ProtectedRoots`, so progress stays aggregate inside a protected root.
        options.reclaimable = true
        var values: [String: UInt64?] = [:]
        for path in analysis.listedPaths {
            let measured: DiskScanResult
            do {
                measured = try await scan(path, options: options) { scanProgress in
                    progress.send(
                        DiskAnalyzeProgress(
                            phase: .reclaimable, entries: scanProgress.entries,
                            allocatedBytes: scanProgress.allocatedBytes, currentPath: scanProgress.currentFolder))
                }
            } catch  where error == Self.cancelled {
                throw error
            } catch {
                values[path] = .some(nil)  // Gone or unreadable since the main pass: unknown.
                continue
            }
            // A path that led somewhere else since (swapped for a link into a protected root) measures nothing here.
            values[path] = measured.root == path ? measured.reclaimableBytes : nil
        }
        analysis.setReclaimable(values)
        return analysis
    }

    /// Throws `reply-too-large` when the analysis wouldn't fit in a frame.
    private func checkSize(_ analysis: DiskAnalysis) throws(WholeError) {
        let size: Int
        do {
            size = try WholeJSON.makeEncoder().encode(analysis).count
        } catch {
            throw WholeError(.internal, "Couldn't encode the analysis: \(error)")
        }
        guard size <= maxReplyBytes else {
            throw WholeError(
                .replyTooLarge, "The analysis is too large to send at this depth.",
                hint: "Use a smaller --depth, or analyze a subfolder.")
        }
    }

    /// Runs one scan to its end, and returns only once its worker threads have.
    private func scan(
        _ path: String, options: DiskScanner.Options, onProgress: (DiskScanProgress) -> Void
    ) async throws(WholeError) -> DiskScanResult {
        let scan = DiskScanner(options: options, calls: calls).start(root: path)
        // The stream ending early means this task was cancelled (the client went away).
        var outcome: Result<DiskScanResult, WholeError> = .failure(Self.cancelled)
        events: for await event in scan.events {
            switch event {
            case .progress(let scanProgress): onProgress(scanProgress)
            case .finished(let result):
                outcome = .success(result)
                break events
            case .cancelled: break events
            case .failed(let error):
                outcome = .failure(Self.error(for: error, flavor: flavor))
                break events
            }
        }
        scan.cancel()  // No-op once the scan is over.
        await scan.ended()
        return try outcome.get()
    }

    /// Never names the path: the request's path may lead below a protected root, and its spelling is the caller's.
    static func error(for error: DiskScanError, flavor: Flavor) -> WholeError {
        switch error {
        case .rootUnreadable(let code) where code == ENOENT || code == ENOTDIR:
            return WholeError(
                .pathNotFound, "Nothing to analyze at that path.", hint: "Check the path, or analyze its parent.")
        case .rootUnreadable(let code) where code == EPERM || code == EACCES:
            return WholeError(
                .pathUnreadable, "\(flavor.displayName) isn't allowed to read that path.",
                hint:
                    "Grant Full Disk Access to \(flavor.displayName) in System Settings › Privacy & Security, or analyze its parent."
            )
        case .rootUnreadable(let code):
            return WholeError(
                .pathUnreadable, "Couldn't read that path: \(String(cString: strerror(code))).",
                hint: "Check the path, or analyze its parent.")
        case .materializationNotOff:
            return WholeError(
                .internal, "Couldn't turn iCloud downloads off for the scan, so it didn't run.",
                hint: "Quit \(flavor.displayName) and reopen it.")
        }
    }

    static let cancelled = WholeError(.internal, "The analysis was cancelled.")
}

extension IPCProgress {
    fileprivate func send(_ progress: DiskAnalyzeProgress) {
        guard let data = try? WholeJSON.value(of: progress) else { return }
        report(data)
    }
}

/// One analysis at a time: the rest wait their turn, in order. A waiter whose task is cancelled leaves the line.
actor ScanTurns {
    private var busy = false
    private var waiting: [(id: Int, turn: CheckedContinuation<Bool, Never>)] = []
    private var nextID = 0

    /// True once it's this task's turn; false if the task was cancelled first. After true, call `release()`. `onWait`
    /// runs first when another task has the turn.
    func acquire(onWait: () -> Void = {}) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard busy else {
            busy = true
            return true
        }
        onWait()
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { turn in
                // Checked here, on the actor: a cancel that came before this point finds nothing to remove.
                if Task.isCancelled { return turn.resume(returning: false) }
                waiting.append((id, turn))
            }
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().turn.resume(returning: true)
        }
    }

    private func leave(_ id: Int) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: false)
    }
}

/// Keep only a protected CLI tree, never the window's unrestricted tree.
actor RetainedDiskScan {
    private var entry: (id: String, result: DiskAnalysis.Prepared, deadline: ContinuousClock.Instant)?
    private var expiry: Task<Void, Never>?

    func save(_ result: DiskAnalysis.Prepared, id: String, lifetime: Duration = .seconds(300)) {
        expiry?.cancel()
        let deadline = ContinuousClock.now.advanced(by: lifetime)
        entry = (id, result, deadline)
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            await self?.remove(id)
        }
    }

    private func remove(_ id: String) {
        if entry?.id == id { entry = nil }
    }

    func read(_ id: String) -> DiskAnalysis.Prepared? {
        guard let entry, entry.id == id, ContinuousClock.now < entry.deadline else { return nil }
        return entry.result
    }
}
