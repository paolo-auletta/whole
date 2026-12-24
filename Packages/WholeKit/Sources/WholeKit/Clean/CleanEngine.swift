import Foundation
import Synchronization

/// Runs a plan: uses it up, checks each item again right before touching it, and reports what happened. The app has
/// one, shared by its window and IPC. It never starts by itself and never searches: what isn't in the plan stays.
///
/// Whatever it's asked, it's dry while `DeletionGates` are off: it then does every check and only writes its log.
public actor CleanEngine {
    private let chokepoint: DeletionChokepoint
    public nonisolated var allowsSafeDeletion: Bool { chokepoint.gates.safeDeletion }
    private var launchRecovery: Task<Void, Never>?
    private var runs: [UUID: (stop: Stop, task: Task<CleanRunResult, any Error>)] = [:]
    private var quitting = false

    /// Cheap: it reads nothing until it's used.
    public init(flavor: Flavor) { chokepoint = DeletionChokepoint(flavor: flavor) }

    #if DEBUG
        /// Internal and absent from Release. The chokepoint's fake home must be the plans' one.
        init(chokepoint: DeletionChokepoint) { self.chokepoint = chokepoint }
    #endif

    /// Restores what a crash left in staging, then looks after the stored receipts. Called once at launch, it returns
    /// at once and works off the main actor; live runs wait for it. While every gate is off, nothing is
    /// restored.
    public func startLaunchRecovery() {
        guard launchRecovery == nil, !quitting else { return }
        let chokepoint = chokepoint
        launchRecovery = Task {
            if chokepoint.gates.anyOpen { _ = await chokepoint.recover() }
            await chokepoint.maintainReceipts()
        }
    }

    /// Runs a live plan, or the part of it that's asked for. Throws only a refusal (with nothing run, and the plan
    /// still usable) or a cancellation from before the plan was used up. Cancelling later, as when a client goes
    /// away, finishes the current item and skips the rest.
    public func run(
        _ request: CleanRunRequest, of plans: CleanPlans, origin: CleanRunOrigin,
        progress: @escaping @Sendable (CleanRunProgress) -> Void = { _ in }
    ) async throws -> CleanRunResult {
        guard !quitting else { throw CancellationError() }
        let stop = Stop()
        let task = Task {
            let use = try await plans.use(
                request.planID, for: request.command, only: request.only, exclude: request.exclude)
            // Only a run that starts is in a session. From here a problem with it never stops the run itself.
            let sessions = plans.sessions
            let session = await sessions?.begin(use, origin: origin)
            var keeps: (@Sendable () async throws -> [CleanDismissal])?
            if let sessions, let session { keeps = { try await sessions.kept(in: session) } }
            var result = await self.execute(
                use, planner: plans.planner, keeps: keeps, keepGate: sessions?.keepGate, session: session,
                command: request.command, origin: origin,
                stop: stop, progress: progress)
            if let sessions, let session,
                await sessions.finish(session, result, measuredAt: use.frozen.plan.checkedAt)
            {
                result.sessionID = session
            }
            return result
        }
        let id = UUID()
        runs[id] = (stop, task)
        defer { runs[id] = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            stop.set(.clientDisconnected)
            task.cancel()  // Seen only by `use`: nothing after it looks.
        }
    }

    /// For quitting: refuses new runs, ends the current one after its item, and returns when its summary is logged.
    public func quit() async {
        quitting = true
        let running = Array(runs.values)
        for (stop, task) in running {
            stop.set(.appQuitting)
            task.cancel()
        }
        for (_, task) in running { _ = await task.result }
        _ = await launchRecovery?.value
    }

    /// The plan is used up: from here there's always a result, with one run in the log.
    private func execute(
        _ use: CleanPlanUse, planner: CleanPlanner, keeps: (@Sendable () async throws -> [CleanDismissal])?,
        keepGate: CleanKeepGate?, session: String?, command: CleanRunCommand, origin: CleanRunOrigin, stop: Stop,
        progress: @escaping @Sendable (CleanRunProgress) -> Void
    ) async -> CleanRunResult {
        let items = use.items
        // An empty selection has nothing to be live about: it says what its command would need.
        let closed = chokepoint.gates.closed(for: items.isEmpty ? [.permanently] : items.map(\.deletion.disposal))
        let recovered = Mutex<DeletionRun?>(nil)
        if closed.isEmpty, !items.isEmpty { _ = await launchRecovery?.value }

        let apps = Mutex<[Int: String]>([:])
        let totals = Mutex(CleanRunTotals())
        progress(.init(done: 0, total: items.count, estimatedDeletedBytes: 0, estimatedTrashedBytes: 0))
        let run = await chokepoint.run(
            DeletionRunRequest(
                items: items.map(\.deletion), planID: use.planID, origin: origin.rawValue,
                command: command, sessionID: session,
                check: { index in
                    let target = items[index].deletion
                    if target.kind == .directory && !target.isFrozen && target.cacheStamp == nil {
                        return .skip(CleanRunItem.Reason.guardUnknown.rawValue)
                    }
                    let (block, kept) = await planner.recheck(items[index], keeps: keeps)
                    guard let block else { return .proceed(kept: kept) }
                    apps.withLock { $0[index] = block.app }
                    return .skip(block.reason.rawValue)
                },
                activity: { index, staged in
                    let (block, kept) = await planner.liveCheck(items[index], keeps: keeps, staged: staged)
                    guard let block else { return .proceed(kept: kept) }
                    apps.withLock { $0[index] = block.app }
                    return .skip(block.reason.rawValue)
                },
                keepGate: keepGate,
                recovered: { run in
                    recovered.withLock { $0 = run }
                    if run.skippedReason != nil {
                        stop.set(.recoveryBusy)
                    } else if run.logError != nil || run.receiptError != nil {
                        stop.set(run.logError != nil ? .logUnavailable : .receiptUnavailable)
                    } else if run.recoveryFailed {
                        stop.set(.recoveryFailed)
                    }
                },
                stop: { stop.reason?.rawValue },
                progress: { index, result in
                    if result.blocksDisposal { stop.set(.recoveryFailed) }
                    let sofar = totals.withLock { totals in
                        totals.add(CleanRunItem(items[index], result, app: nil))
                        return totals
                    }
                    progress(
                        .init(
                            done: index + 1, total: items.count, estimatedDeletedBytes: sofar.deleted.bytes,
                            estimatedTrashedBytes: sofar.trashed.bytes))
                }))

        let previous = recovered.withLock { $0 }
        var recovery: CleanRunResult.Recovery?
        if let run = previous {
            let conflicts = run.items.count { if case .conflict = $0.outcome { true } else { false } }
            // Neither counts an item whose removal was only missing from the log.
            let restored = run.items.count { if case .skipped = $0.outcome { true } else { false } }
            if conflicts + restored > 0 {
                recovery = .init(runID: run.runID, restored: restored, conflicts: conflicts)
            }
        }
        let results = zip(items, run.items).enumerated().map { index, pair in
            CleanRunItem(pair.0, pair.1, app: apps.withLock { $0[index] })
        }
        return CleanRunResult(
            runID: run.runID, planID: use.planID, command: command, origin: origin,
            dryRun: items.isEmpty ? !closed.isEmpty : run.dryRun, closedGates: closed,
            // Set too late to leave anything out, it isn't why the run ended.
            stopped: stop.reason.flatMap { reason in results.contains { $0.reason == reason } ? reason : nil },
            items: results, totals: results.reduce(into: CleanRunTotals()) { $0.add($1) },
            freeSpaceChange: run.freeSpaceChange, logFailed: run.logError != nil, recovery: recovery,
            receiptID: run.receiptID, receiptError: previous?.receiptError?.code ?? run.receiptError?.code)
    }

    /// Why a run takes no more items. The first reason stands.
    private final class Stop: Sendable {
        private let value = Mutex<CleanRunItem.Reason?>(nil)
        var reason: CleanRunItem.Reason? { value.withLock { $0 } }
        func set(_ reason: CleanRunItem.Reason) { value.withLock { $0 = $0 ?? reason } }
    }
}
