import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct OperationsLogTests {
    private func plan(_ f: DeletionFixture, path: String? = nil, trash: Bool = false, id: String = "plan-a")
        async throws
        -> DeletionItem
    {
        let item = try await f.plan(path, trash: trash)
        return DeletionItem(
            path: item.path, device: item.device, inode: item.inode,
            modifiedSeconds: item.modifiedSeconds, modifiedNanoseconds: item.modifiedNanoseconds,
            kind: item.kind, regenerates: item.regenerates, estimatedBytes: item.estimatedBytes,
            disposal: item.disposal, contents: item.contents, planID: id, rule: "test-cache")
    }

    @Test(arguments: ["deleted", "trashed", "skipped", "failed", "conflict"])
    func everyOutcomeIsPersistedBeforeReturn(_ expected: String) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let item = try await plan(f, trash: expected == "trashed")
        var hooks = DeletionWorker.Hooks()
        if expected == "conflict" { hooks.afterStaging = { throw DeletionFailure.interrupted } }
        if expected == "failed" { hooks.afterValidation = { throw POSIXError(.EIO) } }
        let result = await DeletionChokepoint(
            testHome: f.home, live: expected != "skipped", hooks: hooks, logging: true
        ).run([item])
        let entries = try OperationsLogWriter(home: f.home).read()
        #expect(entries.count == 3)
        #expect(entries.first?.kind == "start" && entries.first?.itemCount == 1)
        let entry = try #require(entries.first(where: { $0.kind == "item" }))
        #expect(entry.outcome == expected)
        #expect(entry.planID == "plan-a" && entry.rule == "test-cache")
        #expect(entry.path == item.path && entry.estimatedBytes == 123)
        let totals = try #require(entries.last?.totals)
        #expect(totals.counts == [expected: 1])
        #expect(totals.deletedBytes == (expected == "deleted" ? 123 : 0))
        #expect(totals.trashedBytes == (expected == "trashed" ? 123 : 0))
        #expect(totals.skippedBytes == (expected == "skipped" ? 123 : 0))
        #expect(totals.failedBytes == (expected == "failed" ? 123 : 0))
        #expect(totals.conflictBytes == (expected == "conflict" ? 123 : 0))
        #expect(totals.freeSpaceChange == result.freeSpaceChange)
        try f.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func postDisposalSyncFailureLogsConflictAndBlocksDisposal(_ trash: Bool) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let hooks = DeletionWorker.Hooks(afterDisposal: { throw POSIXError(.EIO) })
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([
            try await plan(f, trash: trash)
        ])
        #expect(run.logError == nil && run.items[0].outcome == .conflict("disposal sync incomplete"))
        #expect(run.items[0].blocksDisposal)
        let entry = try #require(OperationsLogWriter(home: f.home).read().first(where: { $0.kind == "item" }))
        #expect(entry.outcome == "conflict" && entry.reason == "disposal sync incomplete")
        #expect(try f.children(f.staging + "/Records").count == 1)
        try f.sentinelSurvives()
    }

    @Test func interruptedRestoreBesideLogsThePersistedCandidateLocation() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        _ = await DeletionChokepoint(
            testHome: f.home, hooks: .init(afterStaging: { throw DeletionFailure.interrupted })
        )
        .run([try await plan(f)])
        try f.file(f.itemPath, "occupant")
        let hooks = DeletionWorker.Hooks(afterRestoreBeside: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).recover()
        let location = try #require(run.items.first?.location)
        #expect(f.exists(location) && location.contains(" (restored by Whole) "))
        let entry = try #require(OperationsLogWriter(home: f.home).read().first(where: { $0.kind == "item" }))
        #expect(entry.location == location)
        let repeated = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(repeated.items.first?.location == location)
        #expect(try f.text(f.itemPath) == "occupant")
        try f.sentinelSurvives()
    }

    @Test func eachItemIsSyncedBeforeNextDisposalStarts() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let writer = OperationsLogWriter(home: f.home)
        let count = Mutex(0)
        var hooks = DeletionWorker.Hooks()
        hooks.afterValidation = {
            let index = count.withLock { value in
                value += 1; return value
            }
            if index == 1 {
                let start = try #require(writer.read().first)
                #expect(start.kind == "start" && start.itemCount == 2)
            }
            if index == 2 {
                let persisted = try writer.read().filter { $0.kind == "item" }
                #expect(persisted.count == 1)
            }
        }
        _ = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([
            try await plan(f), try await plan(f, path: f.itemPath + "2"),
        ])
        #expect(count.withLock { $0 } == 2)
        try f.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func recoveryConflictsKeepMetadataAndLocation(_ occupied: Bool) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let item = try await plan(f)
        var hooks = DeletionWorker.Hooks()
        hooks.afterStaging = { throw DeletionFailure.interrupted }
        _ = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([item])
        if occupied {
            try f.file(f.itemPath, "occupant")
        } else {
            try f.fm.removeItem(atPath: (f.itemPath as NSString).deletingLastPathComponent)
        }
        let recovered = await DeletionChokepoint(testHome: f.home, logging: true).recover().items
        let entry = try #require(OperationsLogWriter(home: f.home).read().last(where: { $0.kind == "item" }))
        #expect(entry.outcome == "conflict" && entry.planID == "plan-a" && entry.rule == "test-cache")
        let location = try #require(entry.location)
        #expect(f.exists(location))
        #expect(entry.location == recovered.first?.location)
        if occupied {
            #expect(location.contains(" (restored by Whole) "))
            #expect(try f.text(f.itemPath) == "occupant")
            // Retained recovery records continue to report the restored name on a later startup.
            _ = await DeletionChokepoint(testHome: f.home, logging: true).recover().items
            #expect(
                try OperationsLogWriter(home: f.home).read().last(where: { $0.kind == "item" })?.location == location)
            let moved = f.home + "/Library/Caches/test/moved-after-recovery"
            try f.fm.moveItem(atPath: location, toPath: moved)
            _ = await DeletionChokepoint(testHome: f.home, logging: true).recover().items
            #expect(try OperationsLogWriter(home: f.home).read().last(where: { $0.kind == "item" })?.location == nil)
            #expect(f.exists(moved))
        } else {
            #expect(location.hasPrefix(f.staging + "/Objects/"))
        }
        try f.sentinelSurvives()
    }

    @Test func tornTailIsIgnoredAndNextAppendPreservesEarlierEntries() throws {
        let f = try DeletionFixture()
        let writer = OperationsLogWriter(home: f.home)
        let result = DeletionResult(path: f.itemPath, outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0)
        try writer.append(.item(result, runID: "first"))
        let path = f.home + "/Library/Application Support/Whole/OperationsLog/current.jsonl"
        let fd = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW)
        defer { close(fd) }
        #expect(fd >= 0)
        let tail = Array("{\"runID\":\"crashed".utf8)
        #expect(tail.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == tail.count)
        #expect(fsync(fd) == 0)
        #expect(try writer.read().map(\.runID) == ["first"])
        try writer.append(.item(result, runID: "second"))
        #expect(try writer.read().map(\.runID) == ["first", "second"])
        try f.sentinelSurvives()
    }

    @Test func rotationKeepsTwoBoundedChronologicalSegments() throws {
        let f = try DeletionFixture()
        let writer = OperationsLogWriter(home: f.home, limit: 900)
        let result = DeletionResult(path: f.itemPath, outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0)
        for i in 0..<20 { try writer.append(.item(result, runID: String(i))) }
        let entries = try writer.read()
        #expect(!entries.isEmpty && entries.count < 20)
        #expect(entries.map { Int($0.runID)! } == entries.map { Int($0.runID)! }.sorted())
        #expect(entries.last?.runID == "19")
        for name in ["current.jsonl", "previous.jsonl"] {
            let bytes = try Data(
                contentsOf: URL(fileURLWithPath: f.home + "/Library/Application Support/Whole/OperationsLog/" + name))
            #expect(bytes.count <= 900)
        }
        try f.sentinelSurvives()
    }

    @Test func logFailureThrowsAndStopsBeforeNextItem() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let logPath = f.home + "/Library/Application Support/Whole/OperationsLog"
        try f.directory(logPath)
        #expect(chmod(logPath, 0o700) == 0)
        try f.fm.createSymbolicLink(atPath: logPath + "/current.jsonl", withDestinationPath: f.sentinel)
        let first = try await plan(f)
        let second = try await plan(f, path: f.itemPath + "2")
        let run = await DeletionChokepoint(testHome: f.home, logging: true).run([first, second])
        #expect(run.logError == "operations log unavailable")
        #expect(run.items.count == 2 && run.items.allSatisfy { $0.outcome == .skipped("operations log unavailable") })
        #expect(f.exists(first.path) && f.exists(second.path))
        #expect(!f.exists(f.staging))
        try f.sentinelSurvives()
    }

    @Test func syncFailureReturnsCompletedResultsAndSkipsRemainingItems() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let calls = Mutex(0)
        let sync: @Sendable (Int32) throws -> Void = { fd in
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
            if info.st_mode & S_IFMT == S_IFREG {
                let count = calls.withLock {
                    $0 += 1; return $0
                }
                if count == 2 { throw POSIXError(.EIO) }
            }
            try DeletionFS.sync(fd)
        }
        let run = await DeletionChokepoint(testHome: f.home, logging: true, logSync: sync)
            .run([try await plan(f), try await plan(f, path: f.itemPath + "2")])
        #expect(run.logError == "operations log unavailable")
        #expect(run.items.map(\.outcome) == [.deleted, .skipped("operations log unavailable")])
        #expect(run.items[0].deletedBytes == 123)
        #expect(!f.exists(f.itemPath) && f.exists(f.itemPath + "2"))
        #expect(calls.withLock { $0 } == 2)
        try f.sentinelSurvives()
    }

    @Test func startSyncFailureSkipsEveryItemBeforeStaging() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let run = await DeletionChokepoint(testHome: f.home, logging: true, logSync: { _ in throw POSIXError(.EIO) })
            .run([try await plan(f)])
        #expect(run.logError != nil && run.items[0].outcome == .skipped("operations log unavailable"))
        #expect(f.exists(f.itemPath) && !f.exists(f.staging))
        try f.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func recoveryLoggingFailureRetainsCompletedOutcomesAndStops(_ failStart: Bool) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let hooks = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: f.home, hooks: hooks).run([
            try await plan(f), try await plan(f, path: f.itemPath + "2"),
        ])
        let calls = Mutex(0)
        let sync: @Sendable (Int32) throws -> Void = { fd in
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
            if info.st_mode & S_IFMT == S_IFREG {
                let count = calls.withLock {
                    $0 += 1; return $0
                }
                if count == (failStart ? 1 : 2) { throw POSIXError(.EIO) }
            }
            try DeletionFS.sync(fd)
        }
        let run = await DeletionChokepoint(testHome: f.home, logging: true, logSync: sync).recover()
        #expect(run.logError != nil)
        #expect(run.items.count == (failStart ? 0 : 1))
        #expect(try f.children(f.staging + "/Objects").count == (failStart ? 2 : 1))
        if !failStart { #expect(run.items[0].outcome == .skipped("restored")) }
        try f.sentinelSurvives()
    }

    @Test func malformedCompletedLinesAreCountedAndGoodEntriesSurvive() async throws {
        let f = try DeletionFixture()
        let writer = OperationsLogWriter(home: f.home)
        let item = OperationsLogEntry.item(
            .init(path: f.itemPath, outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0), runID: "first")
        try writer.append(item)
        let path = f.home + "/Library/Application Support/Whole/OperationsLog/current.jsonl"
        let fd = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW)
        defer { close(fd) }
        let bytes = Array("invalid\n\n".utf8)
        #expect(bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count)
        try writer.append(item)
        let snapshot = try await OperationsLog(testHome: f.home).snapshot()
        #expect(snapshot.entries.count == 2 && snapshot.skippedLines == 2)
        try f.sentinelSurvives()
    }

    @Test func ipcFiltersExactPlansAndRejectsBadParameters() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let chokepoint = DeletionChokepoint(testHome: f.home, live: false, logging: true)
        _ = await chokepoint.run([try await plan(f, id: "plan-a")])
        _ = await chokepoint.run([try await plan(f, id: "plan-b")])
        let service = CleanLogService(log: OperationsLog(testHome: f.home))
        let router = IPCRouter([(CleanLogService.method, service)])
        let reply = await router.respond(to: "clean.log", params: .object(["plan": .string("plan-a")]))
        guard case .data(let data) = reply else { Issue.record("Expected log data"); return }
        let snapshot = try WholeJSON.decode(OperationsLogSnapshot.self, from: data)
        #expect(snapshot.entries.count == 3 && snapshot.entries.allSatisfy { $0.planID == "plan-a" })
        #expect(try await OperationsLog(testHome: f.home).snapshot(planID: "absent").entries.isEmpty)
        for params: JSONValue in [.null, .object(["plan": .int(3)]), .object(["plan": .string("")])] {
            guard case .failure(let error) = await service.respond(to: "clean.log", params: params) else {
                Issue.record("Expected invalid parameters"); continue
            }
            #expect(error.code == .usage)
        }
        #expect(await service.respond(to: "other", params: .object([:])) == .unsupported("other"))
        try f.sentinelSurvives()
    }

    @Test func ipcDeadlineStillAppliesWhileWriterHoldsLock() async throws {
        let f = try DeletionFixture()
        let writer = OperationsLogWriter(home: f.home)
        try writer.append(
            .item(
                .init(path: f.itemPath, outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0), runID: "first")
        )
        let fd = open(f.home + "/Library/Application Support/Whole/OperationsLog/lock", O_RDWR | O_NOFOLLOW)
        #expect(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        let service = CleanLogService(log: OperationsLog(testHome: f.home))
        guard case .failure(let error) = await service.respond(to: "clean.log", params: .object([:])) else {
            Issue.record("Expected timeout behind the held writer lock"); return
        }
        #expect(error.code == .timeout)
        try f.sentinelSurvives()
    }

    @Test func freshReadCreatesNothingAndInternalRecoveryNamesAreNotPublished() async throws {
        let f = try DeletionFixture()
        #expect(try await OperationsLog(testHome: f.home).snapshot().entries.isEmpty)
        #expect(!f.exists(f.home + "/Library/Application Support/Whole/OperationsLog"))
        var value = DeletionResult(
            path: "internal-token", outcome: .conflict("unreadable recovery record"), deletedBytes: 0, trashedBytes: 0)
        value.ruleProduced = false
        let entry = OperationsLogEntry.item(value, runID: "recovery")
        #expect(entry.path == nil && entry.location == nil)
        try f.sentinelSurvives()
    }
}

extension OperationsLogTests {
    @Test(arguments: ["plan", "rule"])
    func oversizedRecoveryMetadataSkipsBeforeStaging(_ field: String) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let base = try await f.plan()
        let oversized = String(repeating: "x", count: DeletionWorker.recordLimit)
        let item = DeletionItem(
            path: base.path, device: base.device, inode: base.inode,
            modifiedSeconds: base.modifiedSeconds, modifiedNanoseconds: base.modifiedNanoseconds,
            kind: base.kind, regenerates: base.regenerates, estimatedBytes: base.estimatedBytes,
            disposal: base.disposal, planID: field == "plan" ? oversized : "plan-a",
            rule: field == "rule" ? oversized : "test-cache")
        let run = await DeletionChokepoint(testHome: f.home).run([item])
        #expect(run.items[0].outcome == .skipped("path too long for a recovery record"))
        #expect(try f.text(f.itemPath) == "original")
        #expect(try f.children(f.staging + "/Objects").isEmpty)
        #expect(try f.children(f.staging + "/Records").isEmpty)
        try f.sentinelSurvives()
    }

    @Test(arguments: [Flavor.release, .debug])
    func logsAndRecoveryLocationsUseTheRunningFlavor(_ flavor: Flavor) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let hooks = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: f.home, flavor: flavor, hooks: hooks, logging: true)
            .run([try await plan(f)])
        let prefix = f.home + "/Library/Application Support/" + flavor.supportDirectoryName
        #expect(run.items[0].location?.hasPrefix(prefix + "/DeletionStaging/Objects/") == true)
        let snapshot = try await OperationsLog(testHome: f.home, flavor: flavor).snapshot()
        #expect(snapshot.entries.first(where: { $0.kind == "item" })?.location == run.items[0].location)
        let other: Flavor = flavor == .debug ? .release : .debug
        #expect(try await OperationsLog(testHome: f.home, flavor: other).snapshot().entries.isEmpty)
        #expect(!f.exists(f.home + "/Library/Application Support/" + other.supportDirectoryName + "/OperationsLog"))
        try f.sentinelSurvives()
    }

    @Test func unavailableHomeNeverFallsBackForReadingOrWriting() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let run = await DeletionChokepoint(testHome: nil, logging: true).run([try await plan(f)])
        #expect(run.logError == "operations log unavailable")
        #expect(run.items[0].outcome == .skipped("operations log unavailable"))
        #expect(!f.exists(f.staging) && f.exists(f.itemPath))
        do {
            _ = try await OperationsLog(testHome: nil).snapshot()
            Issue.record("Expected unavailable log")
        } catch { #expect(error.code == .internal) }
        try f.sentinelSurvives()
    }

    @Test(arguments: ["before-staging", "disposed", "partial", "partial-beside", "partial-rollback"])
    func newRecoveryStatesRetainMetadataAndLocations(_ state: String) async throws {
        let f = try DeletionFixture()
        let partial = state.hasPrefix("partial")
        try f.file(f.itemPath + (partial ? "/a" : ""))
        let item = try await plan(f)
        var hooks = DeletionWorker.Hooks()
        if state == "before-staging" { hooks.afterValidation = { throw DeletionFailure.interrupted } }
        if state == "disposed" { hooks.afterDisposal = { throw DeletionFailure.interrupted } }
        if partial {
            let path = f.itemPath
            hooks.beforeUnlink = { current in
                if current == path {
                    if state == "partial-rollback" { throw DeletionFailure.system("injected unlink", EIO) }
                    throw DeletionFailure.interrupted
                }
            }
        }
        let initial = await DeletionChokepoint(
            testHome: f.home, hooks: hooks, logging: state != "disposed"
        ).run([item])
        if state == "partial-beside" { try f.file(f.itemPath, "occupant") }
        let recovered = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        let value = try #require(state == "partial-rollback" ? initial.items.first : recovered.items.first)
        #expect(value.planID == "plan-a" && value.rule == "test-cache" && value.estimatedBytes == 123)
        if state == "disposed" {
            #expect(value.outcome == .conflict("disposed before its record was cleared"))
            #expect(value.location == nil)
        } else {
            let location = try #require(value.location)
            #expect(f.exists(location))
            if state == "partial-beside" {
                #expect(location.contains(" (restored by Whole) "))
                #expect(try f.text(f.itemPath) == "occupant")
            } else {
                #expect(location == f.itemPath)
            }
        }
        let entries = try OperationsLogWriter(home: f.home).read()
        let entry = try #require(entries.last(where: { $0.kind == "item" }))
        #expect(
            entry.planID == value.planID && entry.rule == value.rule && entry.estimatedBytes == value.estimatedBytes)
        #expect(entry.location == value.location)
        try f.sentinelSurvives()
    }

    @Test(arguments: ["unreadable", "orphan", "unavailable"])
    func recoveryInternalPathsNeverCrossIPC(_ state: String) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        _ = await DeletionChokepoint(testHome: f.home).run([try await plan(f)])
        if state == "unreadable" {
            try f.file(f.staging + "/Records/" + UUID().uuidString, "{")
        } else if state == "orphan" {
            try f.file(f.staging + "/Objects/" + UUID().uuidString)
        } else {
            #expect(chmod(f.staging, 0o755) == 0)
        }
        let run = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(run.items.count == 1 && run.items[0].ruleProduced == false)
        let service = CleanLogService(log: OperationsLog(testHome: f.home))
        guard case .data(let data) = await service.respond(to: "clean.log", params: .object([:])) else {
            Issue.record("Expected log reply"); return
        }
        let snapshot = try WholeJSON.decode(OperationsLogSnapshot.self, from: data)
        let entry = try #require(snapshot.entries.first(where: { $0.kind == "item" }))
        #expect(entry.path == nil && entry.location == nil)
        #expect(
            entry.reason
                == (state == "unreadable"
                    ? "unreadable recovery record"
                    : state == "orphan" ? "unrecorded staged object" : "recovery unavailable"))
        try f.sentinelSurvives()
    }

    @Test(arguments: ["abandoned-update", "half-created"])
    func emptyRecoveryStatesLogNoInventedItemOutcome(_ state: String) async throws {
        let f = try DeletionFixture()
        try f.directory(f.staging)
        #expect(chmod(f.staging, 0o700) == 0)
        try f.directory(f.staging + "/Objects")
        #expect(chmod(f.staging + "/Objects", 0o700) == 0)
        if state == "abandoned-update" {
            try f.directory(f.staging + "/Records")
            #expect(chmod(f.staging + "/Records", 0o700) == 0)
            try f.file(f.staging + "/Records/" + UUID().uuidString + ".update-" + UUID().uuidString, "{")
        }
        let run = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(run.items.isEmpty && run.logError == nil && run.skippedReason == nil)
        let entries = try OperationsLogWriter(home: f.home).read()
        #expect(entries.map(\.kind) == (state == "abandoned-update" ? ["start", "run"] : []))
        #expect(try f.children(f.staging + "/Objects").isEmpty)
        if state == "abandoned-update" {
            #expect(try f.children(f.staging + "/Records").isEmpty)
        } else {
            #expect(!f.exists(f.staging + "/Records"))
        }
        try f.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func disposalLogsBeforeForgettingRecoveryRecord(_ trash: Bool) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let hooks = DeletionWorker.Hooks(beforeForget: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([
            try await plan(f, trash: trash)
        ])
        #expect(run.logError == nil && run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(run.items[0].blocksDisposal)
        let entries = try OperationsLogWriter(home: f.home).read()
        let items = entries.filter { $0.kind == "item" }
        #expect(items.count == 1 && items[0].outcome == (trash ? "trashed" : "deleted"))
        #expect(try f.children(f.staging + "/Records").count == 1)
        try f.sentinelSurvives()
    }

    @Test func failedDisposalLogKeepsRecoveryRecordForRecovery() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let calls = Mutex(0)
        let sync: @Sendable (Int32) throws -> Void = { fd in
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
            if info.st_mode & S_IFMT == S_IFREG {
                let count = calls.withLock {
                    $0 += 1; return $0
                }
                if count == 2 { throw POSIXError(.EIO) }
            }
            try DeletionFS.sync(fd)
        }
        let run = await DeletionChokepoint(testHome: f.home, logging: true, logSync: sync).run([try await plan(f)])
        #expect(run.logError == "operations log unavailable" && run.items[0].outcome == .deleted)
        #expect(try f.children(f.staging + "/Records").count == 1)
        let recovered = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(recovered.items.map(\.outcome) == [.conflict("disposed before its record was cleared")])
        try f.sentinelSurvives()
    }

    @Test(arguments: ["in-place-restore", "verified-at-original"])
    func recoveryLogsBeforeForgettingAndReportsVerifiedOutcomeOnForgetFailure(_ mode: String) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let crash =
            mode == "in-place-restore"
            ? DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
            : DeletionWorker.Hooks(afterValidation: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: f.home, hooks: crash).run([try await plan(f)])
        let hooks = DeletionWorker.Hooks(beforeForget: { throw POSIXError(.EIO) })
        let recovered = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).recover()
        #expect(recovered.logError == nil && recovered.items.count == 1)
        #expect(recovered.recoveryFailed && recovered.items[0].blocksDisposal)
        let expected = mode == "in-place-restore" ? "restored" : "at original path"
        #expect(recovered.items[0].outcome == .skipped(expected))
        #expect(recovered.items[0].ruleProduced == true && recovered.items[0].rule == "test-cache")
        let entries = try OperationsLogWriter(home: f.home).read().filter { $0.kind == "item" }
        #expect(entries.count == 1 && entries[0].reason == expected && entries[0].path == f.itemPath)
        #expect(try f.children(f.staging + "/Records").count == 1)
        try f.sentinelSurvives()
    }

    @Test func neverPathAndLegacyRecordWithoutRuleOmitPathsInLog() async throws {
        let f = try DeletionFixture()
        let secret = f.home + "/Documents/secret"
        try f.file(secret)
        let neverItem = try await f.plan(secret)
        #expect(neverItem.rule == nil)
        let run = await DeletionChokepoint(testHome: f.home, logging: true).run([neverItem])
        #expect(run.items[0].outcome == .skipped("Never path"))
        let neverEntry = try #require(OperationsLogWriter(home: f.home).read().first(where: { $0.kind == "item" }))
        #expect(neverEntry.rule == nil && neverEntry.path == nil && neverEntry.location == nil)

        try f.file(f.itemPath)
        let unruled = try await f.plan(f.itemPath)
        #expect(unruled.rule == nil)
        let crash = DeletionWorker.Hooks(afterStaging: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: f.home, hooks: crash).run([unruled])
        _ = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        let recoveredEntry = try #require(OperationsLogWriter(home: f.home).read().last(where: { $0.kind == "item" }))
        #expect(recoveredEntry.rule == nil && recoveredEntry.path == nil && recoveredEntry.location == nil)
        try f.sentinelSurvives()
    }

    @Test func heldLogLockBoundsWriterInsteadOfHanging() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let writer = OperationsLogWriter(home: f.home)
        try writer.append(
            .item(
                .init(path: f.itemPath, outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0), runID: "init"))
        let fd = open(f.home + "/Library/Application Support/Whole/OperationsLog/lock", O_RDWR | O_NOFOLLOW)
        #expect(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        let run = await DeletionChokepoint(testHome: f.home, logging: true).run([try await plan(f)])
        #expect(run.logError == "operations log unavailable")
        #expect(run.items.map(\.outcome) == [.skipped("operations log unavailable")])
        #expect(f.exists(f.itemPath) && !f.exists(f.staging))
        try f.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func dryOrFreshRecoveryCreatesNoLogDirectory(_ live: Bool) async throws {
        let f = try DeletionFixture()
        let run = await DeletionChokepoint(testHome: f.home, live: live, logging: true).recover()
        #expect(run.items.isEmpty && run.logError == nil && run.skippedReason == nil)
        #expect(!f.exists(f.home + "/Library/Application Support/Whole/OperationsLog"))
        try f.sentinelSurvives()
    }

    @Test func busyRecoverySetsSkippedReasonWithoutLogErrorOrEntries() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let crash = DeletionWorker.Hooks(afterValidation: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: f.home, hooks: crash).run([try await plan(f)])
        let lock = try DeletionFD(open(f.staging, DeletionFS.directoryFlags))
        #expect(flock(lock.raw, LOCK_EX | LOCK_NB) == 0)
        defer { flock(lock.raw, LOCK_UN) }
        let run = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(run.items.isEmpty && run.logError == nil && run.skippedReason == "another clean is running")
        #expect(!f.exists(f.home + "/Library/Application Support/Whole/OperationsLog"))
        try f.sentinelSurvives()
    }

    @Test func firstAppendSyncsDirectoryChainOnceEvenWhenPreexisting() throws {
        let f = try DeletionFixture()
        let logDir = f.home + "/Library/Application Support/Whole/OperationsLog"
        try f.directory(logDir)
        #expect(chmod(logDir, 0o700) == 0)
        let expectedDirs = [
            f.home,
            f.home + "/Library",
            f.home + "/Library/Application Support",
            f.home + "/Library/Application Support/Whole",
            logDir,
        ]
        var expectedIDs: Set<UInt64> = []
        for path in expectedDirs {
            var info = stat()
            #expect(lstat(path, &info) == 0)
            expectedIDs.insert(info.st_ino)
        }
        let syncedDirs = Mutex<[UInt64]>([])
        let writer = OperationsLogWriter(
            home: f.home,
            sync: { fd in
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
                if info.st_mode & S_IFMT == S_IFDIR {
                    syncedDirs.withLock { $0.append(info.st_ino) }
                }
                try DeletionFS.sync(fd)
            })
        let result = DeletionResult(
            path: f.itemPath, outcome: .skipped("dry run"), deletedBytes: 0, trashedBytes: 0, rule: "test-cache")
        try writer.append(.item(result, runID: "first"))
        let firstSyncs = Set(syncedDirs.withLock { $0 })
        #expect(expectedIDs.isSubset(of: firstSyncs))
        syncedDirs.withLock { $0.removeAll() }
        try writer.append(.item(result, runID: "second"))
        #expect(syncedDirs.withLock { $0 }.isEmpty)
        try f.sentinelSurvives()
    }

    @Test func planFilterAndAttributionMatchExactUTF8Bytes() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let nfc = "plan-caf\u{E9}"
        let nfd = "plan-cafe\u{301}"
        #expect(nfc == nfd && Array(nfc.utf8) != Array(nfd.utf8))
        let chokepoint = DeletionChokepoint(testHome: f.home, live: false, logging: true)
        _ = await chokepoint.run([try await plan(f, id: nfc), try await plan(f, path: f.itemPath + "2", id: nfd)])
        let mixed = try OperationsLogWriter(home: f.home).read()
        #expect(mixed.first?.kind == "start" && mixed.first?.planID == nil)
        #expect(mixed.last?.kind == "run" && mixed.last?.planID == nil)
        _ = await chokepoint.run([try await plan(f, id: nfc)])
        _ = await chokepoint.run([try await plan(f, id: nfd)])
        let log = OperationsLog(testHome: f.home)
        let nfcEntries = try await log.snapshot(planID: nfc).entries
        let nfdEntries = try await log.snapshot(planID: nfd).entries
        #expect(nfcEntries.count == 4 && nfcEntries.allSatisfy { $0.planID.map { Array($0.utf8) } == Array(nfc.utf8) })
        #expect(nfdEntries.count == 4 && nfdEntries.allSatisfy { $0.planID.map { Array($0.utf8) } == Array(nfd.utf8) })
        try f.sentinelSurvives()
    }

    @Test func failedAppendSyncRollsBackEntryAndLaterAppendDoesNotResurrectIt() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let calls = Mutex(0)
        let sync: @Sendable (Int32) throws -> Void = { fd in
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
            if info.st_mode & S_IFMT == S_IFREG {
                let count = calls.withLock {
                    $0 += 1; return $0
                }
                if count == 2 { throw POSIXError(.EIO) }
            }
            try DeletionFS.sync(fd)
        }
        let failed = await DeletionChokepoint(testHome: f.home, live: false, logging: true, logSync: sync)
            .run([try await plan(f, id: "plan-rejected")])
        #expect(failed.logError == "operations log unavailable")
        let afterFailure = try OperationsLogWriter(home: f.home).read()
        #expect(afterFailure.count == 1 && afterFailure[0].kind == "start")
        let succeeded = await DeletionChokepoint(testHome: f.home, live: false, logging: true)
            .run([try await plan(f, path: f.itemPath + "2", id: "plan-ok")])
        #expect(succeeded.logError == nil)
        let afterNext = try OperationsLogWriter(home: f.home).read()
        let items = afterNext.filter { $0.kind == "item" }
        #expect(items.count == 1 && items[0].planID == "plan-ok")
        try f.sentinelSurvives()
    }

    @Test(arguments: [false, true])
    func recoveryDeduplicatesLoggedDisposalAndClearsConflictRecordOnce(_ trash: Bool) async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let hooks = DeletionWorker.Hooks(beforeForget: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([
            try await plan(f, trash: trash)
        ])
        #expect(run.logError == nil && run.items[0].outcome == (trash ? .trashed : .deleted))
        #expect(run.items[0].blocksDisposal)
        #expect(try f.children(f.staging + "/Records").count == 1)
        let beforeItems = try OperationsLogWriter(home: f.home).read().filter { $0.kind == "item" }
        #expect(beforeItems.count == 1 && beforeItems[0].operationID != nil)

        let deduped = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(deduped.items.isEmpty && deduped.logError == nil)
        #expect(try f.children(f.staging + "/Records").isEmpty)
        let afterItems = try OperationsLogWriter(home: f.home).read().filter { $0.kind == "item" }
        #expect(afterItems.count == 1 && afterItems[0].outcome == (trash ? "trashed" : "deleted"))

        let f2 = try DeletionFixture()
        try f2.file(f2.itemPath)
        let crash = DeletionWorker.Hooks(afterDisposal: { throw DeletionFailure.interrupted })
        _ = await DeletionChokepoint(testHome: f2.home, hooks: crash, logging: false).run([
            try await plan(f2, trash: trash)
        ])
        // Unconfirmed completion stays a retained conflict, reported by each recovery like other retained records.
        let first = await DeletionChokepoint(testHome: f2.home, logging: true).recover()
        #expect(first.items.map(\.outcome) == [.conflict("disposed before its record was cleared")])
        #expect(first.logError == nil)
        #expect(try f2.children(f2.staging + "/Records").count == 1)
        let second = await DeletionChokepoint(testHome: f2.home, logging: true).recover()
        #expect(second.items.map(\.outcome) == [.conflict("disposed before its record was cleared")])
        let conflictItems = try OperationsLogWriter(home: f2.home).read().filter { $0.kind == "item" }
        #expect(conflictItems.count == 2 && conflictItems.allSatisfy { $0.outcome == "conflict" })
        try f.sentinelSurvives()
        try f2.sentinelSurvives()
    }

    @Test func deepQuotedBasenamePassesPreflightAndLogsPartialRestoreConflict() async throws {
        let f = try DeletionFixture()
        let base = f.home + "/Library/Caches/test"
        var current = open(base, DeletionFS.directoryFlags)
        #expect(current >= 0)
        var parentPath = base
        var names: [String] = []
        for index in 0..<55 {
            let name = String(repeating: "d", count: 240) + "\(index)"
            names.append(name)
            #expect(mkdirat(current, name, 0o700) == 0)
            let next = openat(current, name, DeletionFS.directoryFlags)
            close(current)
            current = next
            parentPath += "/" + name
        }
        let quotedName = String(repeating: "\"", count: 120)
        #expect(mkdirat(current, quotedName, 0o700) == 0)
        let targetFD = openat(current, quotedName, DeletionFS.directoryFlags)
        #expect(targetFD >= 0)
        let childFD = openat(targetFD, "a", O_CREAT | O_WRONLY | O_EXCL, 0o600)
        #expect(childFD >= 0)
        var targetInfo = stat()
        var childInfo = stat()
        #expect(fstat(targetFD, &targetInfo) == 0)
        #expect(fstat(childFD, &childInfo) == 0)
        close(childFD)
        close(targetFD)
        defer {
            let reopen = openat(current, quotedName, DeletionFS.directoryFlags)
            if reopen >= 0 {
                _ = unlinkat(reopen, "a", 0)
                close(reopen)
            }
            _ = unlinkat(current, quotedName, AT_REMOVEDIR)
            close(current)
            for depth in stride(from: names.count - 1, through: 0, by: -1) {
                var fd = open(base, DeletionFS.directoryFlags)
                for name in names[..<depth] {
                    let next = openat(fd, name, DeletionFS.directoryFlags)
                    close(fd)
                    fd = next
                }
                _ = unlinkat(fd, names[depth], AT_REMOVEDIR)
                close(fd)
            }
        }
        let targetPath = parentPath + "/" + quotedName
        let childEntry = DeletionItem.ContentsEntry(
            path: targetPath + "/a", device: childInfo.st_dev, inode: childInfo.st_ino,
            modifiedSeconds: Int64(childInfo.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(childInfo.st_mtimespec.tv_nsec))
        let item = DeletionItem(
            path: targetPath, device: targetInfo.st_dev, inode: targetInfo.st_ino,
            modifiedSeconds: Int64(targetInfo.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(targetInfo.st_mtimespec.tv_nsec),
            kind: .directory, regenerates: false, estimatedBytes: 1, disposal: .permanently,
            contents: [childEntry], planID: "plan-quoted", rule: "test-cache")
        let hooks = DeletionWorker.Hooks(beforeUnlink: { currentPath in
            if currentPath == targetPath { throw DeletionFailure.system("injected unlink", EIO) }
        })
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([item])
        #expect(run.logError == nil)
        guard case .conflict = run.items[0].outcome else {
            Issue.record("Expected partial disposal conflict, got \(run.items[0].outcome)")
            return
        }
        let entry = try #require(OperationsLogWriter(home: f.home).read().first(where: { $0.kind == "item" }))
        #expect(entry.outcome == "conflict" && entry.path == targetPath && entry.location == targetPath)
        #expect((entry.reason?.utf8.count ?? 0) <= 256)

        let overlong = String(repeating: "a", count: 255) + "\u{00E9}"
        let capped = OperationsLogEntry.item(
            .init(path: f.itemPath, outcome: .conflict(overlong), deletedBytes: 0, trashedBytes: 0, rule: "test-cache"),
            runID: "cap")
        #expect(capped.reason == String(repeating: "a", count: 255))
        try f.sentinelSurvives()
    }

    @Test func rejectedStagingRenameKeepsRecordWhenLoggingFailsAndRecoveryFindsOriginal() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let hooks = DeletionWorker.Hooks(afterValidation: { throw POSIXError(.EIO) })
        let calls = Mutex(0)
        let sync: @Sendable (Int32) throws -> Void = { fd in
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
            if info.st_mode & S_IFMT == S_IFREG {
                let count = calls.withLock {
                    $0 += 1; return $0
                }
                if count == 2 { throw POSIXError(.EIO) }
            }
            try DeletionFS.sync(fd)
        }
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true, logSync: sync)
            .run([try await plan(f)])
        #expect(run.logError == "operations log unavailable")
        guard case .failed = run.items[0].outcome else {
            Issue.record("Expected failed outcome, got \(run.items[0].outcome)")
            return
        }
        #expect(f.exists(f.itemPath))
        #expect(try f.children(f.staging + "/Records").count == 1)

        let recovered = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(recovered.logError == nil)
        #expect(recovered.items.map(\.outcome) == [.skipped("at original path")])
        #expect(try f.children(f.staging + "/Records").isEmpty)
        try f.sentinelSurvives()
    }

    @Test func maxUInt64EstimateSaturatesAtInt64MaxAcrossIPC() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        try f.file(f.itemPath + "2")
        let base1 = try await plan(f)
        let base2 = try await plan(f, path: f.itemPath + "2")
        let huge1 = DeletionItem(
            path: base1.path, device: base1.device, inode: base1.inode,
            modifiedSeconds: base1.modifiedSeconds, modifiedNanoseconds: base1.modifiedNanoseconds,
            kind: base1.kind, regenerates: base1.regenerates, estimatedBytes: UInt64.max,
            disposal: base1.disposal, planID: base1.planID, rule: base1.rule)
        let huge2 = DeletionItem(
            path: base2.path, device: base2.device, inode: base2.inode,
            modifiedSeconds: base2.modifiedSeconds, modifiedNanoseconds: base2.modifiedNanoseconds,
            kind: base2.kind, regenerates: base2.regenerates, estimatedBytes: UInt64.max,
            disposal: base2.disposal, planID: base2.planID, rule: base2.rule)
        _ = await DeletionChokepoint(testHome: f.home, live: false, logging: true).run([huge1, huge2])
        let service = CleanLogService(log: OperationsLog(testHome: f.home))
        guard case .data(let data) = await service.respond(to: "clean.log", params: .object([:])) else {
            Issue.record("Expected log reply"); return
        }
        guard case .object(let root) = data, case .array(let rawEntries) = root["entries"] else {
            Issue.record("Expected entries array"); return
        }
        let rawItem = try #require(
            rawEntries.first {
                if case .object(let o) = $0, o["kind"] == .string("item") { return true }
                return false
            })
        let rawRun = try #require(
            rawEntries.first {
                if case .object(let o) = $0, o["kind"] == .string("run") { return true }
                return false
            })
        if case .object(let o) = rawItem {
            #expect(o["estimatedBytes"] == .int(Int64.max))
        }
        if case .object(let o) = rawRun, case .object(let totals) = o["totals"] {
            #expect(totals["skippedBytes"] == .int(Int64.max))
        }
        let snapshot = try WholeJSON.decode(OperationsLogSnapshot.self, from: data)
        #expect(snapshot.entries.first(where: { $0.kind == "item" })?.estimatedBytes == UInt64(Int64.max))
        #expect(snapshot.entries.first(where: { $0.kind == "run" })?.totals?.skippedBytes == UInt64(Int64.max))
        try f.sentinelSurvives()
    }

    @Test func intactRollbackWithLogFailureIsNotReportedAsPartial() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath + "/a")
        let item = try await plan(f)
        let failLog = Mutex(false)
        let sync: @Sendable (Int32) throws -> Void = { fd in
            if failLog.withLock({ $0 }) { throw POSIXError(.EIO) }
            try DeletionFS.sync(fd)
        }
        var hooks = DeletionWorker.Hooks()
        hooks.beforeUnlink = { _ in
            failLog.withLock { $0 = true }
            throw DeletionFailure.system("injected unlink", EIO)
        }
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true, logSync: sync).run([item])
        #expect(run.logError == "operations log unavailable")
        #expect(f.exists(f.itemPath + "/a"))
        #expect(try f.children(f.staging + "/Records").count == 1)
        let recovered = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(recovered.items.map(\.outcome) == [.skipped("at original path")])
        #expect(try f.children(f.staging + "/Records").isEmpty)
        try f.sentinelSurvives()
    }

    @Test func unverifiableRestoredAlternateKeepsItsConflictRecord() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath + "/a")
        let item = try await plan(f)
        let path = f.itemPath
        var hooks = DeletionWorker.Hooks()
        hooks.beforeUnlink = { current in if current == path { throw DeletionFailure.interrupted } }
        _ = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([item])
        try f.file(f.itemPath, "occupant")
        let first = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        let location = try #require(first.items.first?.location)
        #expect(location.contains(" (restored by Whole) "))
        let parent = f.home + "/Library/Caches/test"
        #expect(chmod(parent, 0) == 0)
        let hidden = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(chmod(parent, 0o700) == 0)
        #expect(hidden.items.count == 1)
        #expect(try f.children(f.staging + "/Records").count == 1)
        let again = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(again.items.first?.location == location)
        #expect(f.exists(location))
        try f.sentinelSurvives()
    }

    @Test func loggedDisposalIsFoundEvenWhenRecoveryStartRotatesItAway() async throws {
        let f = try DeletionFixture()
        try f.file(f.itemPath)
        let hooks = DeletionWorker.Hooks(beforeForget: { throw DeletionFailure.interrupted })
        let run = await DeletionChokepoint(testHome: f.home, hooks: hooks, logging: true).run([try await plan(f)])
        #expect(run.items.map(\.outcome) == [.deleted])
        let dir = f.home + "/Library/Application Support/Whole/OperationsLog"
        #expect(rename(dir + "/current.jsonl", dir + "/previous.jsonl") == 0)
        // A nearly full current segment: recovery's own start entry must rotate the logged disposal away.
        let text = try String(contentsOfFile: dir + "/previous.jsonl", encoding: .utf8)
        let line = String(try #require(text.split(separator: "\n").first)) + "\n"
        var filler = ""
        while filler.utf8.count + line.utf8.count <= OperationsLogWriter.fileLimit - 64 { filler += line }
        // Pad with malformed (skipped) lines so even the shortest start entry no longer fits.
        while filler.utf8.count + 3 <= OperationsLogWriter.fileLimit - 40 { filler += "{}\n" }
        let fd = open(dir + "/current.jsonl", O_WRONLY | O_CREAT | O_EXCL, 0o600)
        #expect(fd >= 0)
        let written = filler.withCString { Darwin.write(fd, $0, strlen($0)) }
        close(fd)
        #expect(written == filler.utf8.count)

        let recovered = await DeletionChokepoint(testHome: f.home, logging: true).recover()
        #expect(recovered.items.isEmpty && recovered.logError == nil)
        #expect(try f.children(f.staging + "/Records").isEmpty)
        let entries = try OperationsLogWriter(home: f.home).read()
        #expect(!entries.contains { $0.outcome == "deleted" })
        #expect(!entries.contains { $0.outcome == "conflict" })
        try f.sentinelSurvives()
    }
}
