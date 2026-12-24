import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct OwningToolTests {
    private let a = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    private let b = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    private let c = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!

    private func json(_ devices: [(UUID, Bool?)]) -> String {
        let values = devices.map { id, available in
            "{\"udid\":\"\(id.uuidString)\"" + (available.map { ",\"isAvailable\":\($0)" } ?? "") + "}"
        }
        return "{\"devices\":{\"runtime\":[" + values.joined(separator: ",") + "]}}"
    }

    private func tool(
        _ f: DeletionFixture, list: String, delete: String = "exit 0",
        timeout: Duration = .seconds(2), limit: Int = 65536, warning: Bool = false
    ) throws -> OwningToolConfiguration {
        let path = f.root + "/fake-tool"
        try f.file(f.root + "/list.json", list)
        try f.file(
            path,
            """
            #!/bin/sh
            test -z "${DEVELOPER_DIR+x}" || exit 91
            test -z "${TOOLCHAINS+x}" || exit 92
            test "$PATH" = /usr/bin:/bin || exit 93
            printf '%s\\n' "$*" >> '\(f.root)/calls'
            if [ "$1 $2 $3" = 'list devices -j' ]; then
              \(warning ? "printf 'warning\\n' >&2" : ":")
              /bin/cat '\(f.root)/list.json' || exit 1
              exit 0
            fi
            \(delete)
            """)
        #expect(chmod(path, 0o700) == 0)
        return OwningToolConfiguration(testPath: path, timeout: timeout, limit: limit, validate: { _ in true })
    }

    private func runner(_ f: DeletionFixture, tool: OwningToolConfiguration, live: Bool = true) -> DeletionChokepoint {
        DeletionChokepoint(testHome: f.home, live: live, logging: true, tool: tool)
    }

    @Test func deletesOnlyPlannedUUIDsAndLogsEachOutcome() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false), (b, false), (c, false)]))
        let run = await runner(f, tool: config).runOwningTool(
            .deleteSimulators(udids: [a, b, a], planID: "plan", rule: "simulators"))
        #expect(run.result.logError == nil)
        #expect(run.result.items.map(\.outcome) == [.deleted, .deleted])
        #expect(
            try f.text(f.root + "/calls").split(separator: "\n").map(String.init) == [
                "list devices -j", "delete \(a.uuidString)",
                "list devices -j", "delete \(b.uuidString)",
            ])
        let entries = try OperationsLogWriter(home: f.home).read()
        #expect(entries.map(\.kind) == ["start", "item", "item", "run"])
        #expect(
            entries.filter { $0.kind == "item" }.map(\.path) == [
                "simulator:\(a.uuidString)", "simulator:\(b.uuidString)",
            ])
        #expect(entries.filter { $0.kind == "item" }.allSatisfy { $0.rule == "simulators" && $0.planID == "plan" })
        #expect(entries.last?.totals?.counts == ["deleted": 2])
        try f.sentinelSurvives()
    }

    @Test func revalidatesImmediatelyBeforeEachDelete() async throws {
        let f = try DeletionFixture()
        // Deleting A changes B's availability. B was unavailable in both the plan and initial list.
        let config = try tool(
            f, list: json([(a, false), (b, false)]),
            delete: """
                printf '%s' '\(json([(b, true)]))' > '\(f.root)/list.json'
                exit 0
                """)
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a, b]))
        #expect(run.result.items.map(\.outcome) == [.deleted, .skipped("simulator became available")])
        #expect(!((try f.text(f.root + "/calls")).contains("delete \(b.uuidString)")))
    }

    @Test func absentAvailableAndUnknownDevicesSkip() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, true), (b, nil)]))
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a, b, c]))
        #expect(
            run.result.items.map(\.outcome) == [
                .skipped("simulator became available"), .skipped("simulator state unknown"), .skipped("already absent"),
            ])
        #expect(!((try f.text(f.root + "/calls")).contains("delete")))
    }

    @Test(arguments: ["not JSON", "{}", "{\"devices\":{\"runtime\":[{}]}}"])
    func invalidListSkips(_ list: String) async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: list)
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.items[0].outcome == .skipped("simulator list unavailable or invalid"))
        #expect(!((try f.text(f.root + "/calls")).contains("delete")))
    }

    // A crashed client (its own SIGSEGV) is an interruption; exit 139 is an ordinary failure status.
    @Test(arguments: [
        "exit 7", "exit 139", "kill -SEGV $$", "exec /bin/sleep 10", "while :; do printf '0123456789'; done",
    ])
    func toolFailureTimeoutAndOversizedOutput(_ script: String) async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false)]), delete: script, timeout: .seconds(2), limit: 1024)
        let start = ContinuousClock.now
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a]))
        let interrupted = !script.hasPrefix("exit")
        #expect(
            run.result.items[0].outcome
                == (interrupted
                    ? .conflict("simulator delete may still be in progress") : .failed("simulator delete failed")))
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(!config.slot.isHeld)  // A killed fake child has been reaped before return.
        #expect(
            try OperationsLogWriter(home: f.home).read().first { $0.kind == "item" }?.outcome
                == (interrupted ? "conflict" : "failed"))
    }

    @Test func dryDeleteSpawnsNothingAndReadOnlyListIsAllowed() async throws {
        let f = try DeletionFixture()
        let list = json([(a, false)])
        let config = try tool(f, list: list)
        let checker = runner(f, tool: config, live: false)
        let run = await checker.runOwningTool(.deleteSimulators(udids: [a], rule: "simulators"))
        #expect(run.result.items[0].outcome == .skipped("dry run"))
        #expect(!f.exists(f.root + "/calls") && !f.exists(f.staging))
        #expect(try OperationsLogWriter(home: f.home).read().first { $0.kind == "item" }?.reason == "dry run")
        let read = await checker.runOwningTool(.listSimulators)
        #expect(read.output == Data(list.utf8))
        #expect(read.result.items[0].outcome == .skipped("read only"))
        #expect(!f.exists(f.staging))
    }

    @Test func failedListIsReported() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([]))
        try f.file(try #require(config.path), "#!/bin/sh\nexit 1\n")
        let checker = runner(f, tool: config)
        #expect(
            await checker.runOwningTool(.listSimulators).result.items[0].outcome == .failed("simulator list failed"))
        #expect(
            await checker.runOwningTool(.deleteSimulators(udids: [a])).result.items[0].outcome
                == .skipped("simulator list unavailable or invalid"))
    }

    @Test func startSyncFailureSpawnsNothing() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false)]))
        let checker = DeletionChokepoint(
            testHome: f.home, logging: true, tool: config,
            logSync: { _ in throw POSIXError(.EIO) })
        let run = await checker.runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.logError == "operations log unavailable")
        #expect(run.result.items[0].outcome == .skipped("operations log unavailable"))
        #expect(!f.exists(f.root + "/calls") && !f.exists(f.staging))
    }

    @Test func outcomeSyncFailurePreservesDeleteAndSkipsRemaining() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false), (b, false)]))
        let itemSyncs = Mutex(0)
        let checker = DeletionChokepoint(
            testHome: f.home, logging: true, tool: config,
            logSync: { fd in
                var info = stat()
                #expect(fstat(fd, &info) == 0)
                if info.st_mode & S_IFMT == S_IFREG {
                    try itemSyncs.withLock { n in
                        n += 1; if n == 2 { throw POSIXError(.EIO) }
                    }
                }
                try DeletionFS.sync(fd)
            })
        let run = await checker.runOwningTool(.deleteSimulators(udids: [a, b]))
        #expect(run.result.logError == "operations log unavailable")
        #expect(run.result.items.map(\.outcome) == [.deleted, .skipped("operations log unavailable")])
        #expect(!((try f.text(f.root + "/calls")).contains("delete \(b.uuidString)")))
    }

    @Test func oversizedRuleIsRefusedBeforeAnySpawn() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false)]))
        let run = await runner(f, tool: config).runOwningTool(
            .deleteSimulators(udids: [a], rule: String(repeating: "r", count: 40000)))
        #expect(run.result.logError == "operations log unavailable")
        #expect(run.result.items[0].outcome == .skipped("operations log unavailable"))
        #expect(!f.exists(f.root + "/calls"))
    }

    @Test(arguments: [0, 1])
    func preflightRefusesProvenanceOneByteOverTheLimit(_ over: Int) async throws {
        var worst = DeletionResult(
            path: "simulator:" + a.uuidString, outcome: .conflict(String(repeating: "\"", count: 256)),
            deletedBytes: 0, trashedBytes: 0)
        worst.rule = ""
        let base =
            try WholeJSON.makeEncoder().encode(OperationsLogEntry.item(worst, runID: UUID().uuidString)).count + 1
        let rule = String(repeating: "r", count: OperationsLogWriter.entryLimit - base + over)
        let f = try DeletionFixture()
        let run = await runner(f, tool: try tool(f, list: json([(a, false)]))).runOwningTool(
            .deleteSimulators(udids: [a], rule: rule))
        #expect(run.result.items[0].outcome == (over == 0 ? .deleted : .skipped("operations log unavailable")))
        #expect(f.exists(f.root + "/calls") == (over == 0))
    }

    @Test func sharedStagingLockExcludesToolDisposalAndRecovery() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false)]))
        let worker = DeletionWorker(home: f.home, flavor: .release, gates: .init(safeDeletion: true, reviewTrash: true))
        let lock = try #require(try worker.owningToolLock())
        defer { withExtendedLifetime(lock) {} }
        let checker = runner(f, tool: config)
        let run = await checker.runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.items[0].outcome == .skipped("another clean is running"))
        #expect(!f.exists(f.root + "/calls"))
        #expect(await checker.recover().skippedReason == "another clean is running")
        try f.file(f.itemPath)
        let item = try await f.plan()
        #expect(await checker.run([item]).items[0].outcome == .skipped("another clean is running"))
    }

    @Test func releasedStagingLockIsFreeEvenWhileASpawnHoldsADescriptorCopy() async throws {
        let f = try DeletionFixture()
        let worker = DeletionWorker(home: f.home, flavor: .release, gates: .init(safeDeletion: true, reviewTrash: true))
        var lock = try #require(try worker.owningToolLock())
        // The transient copy a concurrent posix_spawn holds before close-on-exec.
        let copy = dup(lock.raw)
        #expect(copy >= 0)
        defer { close(copy) }
        lock = try DeletionFD(open("/", O_RDONLY | O_CLOEXEC))
        withExtendedLifetime(lock) {}
        // Throws "another clean is running" if closing alone had been relied on.
        #expect(try worker.owningToolLock() != nil)
    }

    @Test func logIsSyncedBeforeSpawningAndBetweenItems() async throws {
        let f = try DeletionFixture()
        let config = try tool(f, list: json([(a, false), (b, false)]))
        let syncs = Mutex(0)
        let checker = DeletionChokepoint(
            testHome: f.home, logging: true, tool: config,
            logSync: { fd in
                var info = stat()
                #expect(fstat(fd, &info) == 0)
                if info.st_mode & S_IFMT == S_IFREG {
                    let n = syncs.withLock { n in
                        n += 1; return n
                    }
                    let calls = (try? f.text(f.root + "/calls")) ?? ""
                    if n == 1 { #expect(calls.isEmpty) }
                    if n == 2 {
                        #expect(calls.contains("delete \(a.uuidString)"))
                        #expect(!calls.contains("delete \(b.uuidString)"))
                    }
                }
                try DeletionFS.sync(fd)
            })
        let run = await checker.runOwningTool(.deleteSimulators(udids: [a, b]))
        #expect(run.result.logError == nil)
        #expect(syncs.withLock { $0 } == 4)
    }
    @Test func defaultTestToolIsDisabled() async throws {
        let f = try DeletionFixture()
        let checker = DeletionChokepoint(testHome: f.home)
        #expect(
            await checker.runOwningTool(.listSimulators).result.items[0].outcome
                == .failed("owning tool unavailable"))
        #expect(
            await checker.runOwningTool(.deleteSimulators(udids: [a])).result.items[0].outcome
                == .skipped("owning tool unavailable"))
    }

    @Test func dryDeleteIsReportedAsDryEvenWithoutATool() async throws {
        let f = try DeletionFixture()
        let checker = DeletionChokepoint(testHome: f.home, live: false)
        #expect(
            await checker.runOwningTool(.deleteSimulators(udids: [a])).result.items[0].outcome == .skipped("dry run"))
    }

    @Test func failedValidationSpawnsNothing() async throws {
        let f = try DeletionFixture()
        let fake = try tool(f, list: json([(a, false)]))
        let config = OwningToolConfiguration(testPath: fake.path, validate: { _ in false })
        let checker = runner(f, tool: config)
        #expect(
            await checker.runOwningTool(.listSimulators).result.items[0].outcome
                == .failed("simulator tool unavailable"))
        #expect(
            await checker.runOwningTool(.deleteSimulators(udids: [a])).result.items[0].outcome
                == .skipped("simulator tool unavailable"))
        #expect(!f.exists(f.root + "/calls"))
        #expect(!OwningToolConfiguration.validatePath(f.root + "/missing"))
        #expect(!OwningToolConfiguration.validatePath(try #require(fake.path)))
    }

    @Test(arguments: ["not JSON", "{}", "{\"devices\":{\"runtime\":[{}]}}"])
    func planningListIsDecoded(_ text: String) async throws {
        let f = try DeletionFixture()
        let read = await runner(f, tool: try tool(f, list: text)).runOwningTool(.listSimulators)
        #expect(read.output == nil)
        #expect(read.result.items[0].outcome == .failed("simulator list invalid"))
    }

    @Test(arguments: ["exit 7", "exec /bin/sleep 10", "while :; do printf '0123456789'; done"])
    func failedDeleteReconcilesAbsentDevice(_ failure: String) async throws {
        let f = try DeletionFixture()
        let config = try tool(
            f, list: json([(a, false)]),
            delete: """
                printf '%s' '\(json([]))' > '\(f.root)/list.json'
                \(failure)
                """, timeout: .seconds(2), limit: 1024)
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.items[0].outcome == .deleted)
        #expect(
            try f.text(f.root + "/calls").split(separator: "\n").map(String.init)
                == ["list devices -j", "delete \(a.uuidString)", "list devices -j"])
    }

    @Test(arguments: [false, true], ["exit 7", "exec /bin/sleep 10", "while :; do printf '0123456789'; done"])
    func failedDeleteWithUnreadableReconciliationIsConflict(_ invalid: Bool, _ failure: String) async throws {
        let f = try DeletionFixture()
        let config = try tool(
            f, list: json([(a, false)]),
            delete: """
                \(invalid ? "printf 'invalid' > '\(f.root)/list.json'" : "/bin/rm '\(f.root)/list.json'")
                \(failure)
                """, timeout: .seconds(2), limit: 1024)
        // Missing JSON must fail the list command, rather than producing a successful empty response.
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.items[0].outcome == .conflict("simulator delete outcome unknown"))
    }

    @Test func deleteThatNeverStartsIsSkippedWithoutReconciliation() async throws {
        let f = try DeletionFixture()
        let base = try tool(f, list: json([(a, false)]))
        let path = try #require(base.path)
        let validations = Mutex(0)
        // Validation runs up front, before the list, then before the delete: the delete can't start, as when the
        // process is out of descriptors.
        let config = OwningToolConfiguration(
            testPath: path, timeout: .seconds(2), limit: 65536,
            validate: { path in
                let count = validations.withLock { count in
                    count += 1
                    return count
                }
                if count == 3 { _ = chmod(path, 0o600) }
                return true
            })
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.items[0].outcome == .skipped("simulator delete did not start"))
        #expect(try f.text(f.root + "/calls") == "list devices -j\n")
        #expect(validations.withLock { $0 } == 3)
    }

    @Test func validationRunsBeforeEverySpawn() async throws {
        let f = try DeletionFixture()
        let fake = try tool(f, list: json([(a, false)]))
        let calls = Mutex(0)
        let config = OwningToolConfiguration(
            testPath: fake.path,
            validate: { _ in
                calls.withLock { n in
                    n += 1
                    // Preflight and list validation pass; delete is refused.
                    return n <= 2
                }
            })
        let run = await runner(f, tool: config).runOwningTool(.deleteSimulators(udids: [a]))
        #expect(run.result.items[0].outcome == .skipped("simulator tool unavailable"))
        #expect(try f.text(f.root + "/calls") == "list devices -j\n")
        #expect(calls.withLock { $0 } == 3)
    }

    @Test func validatesEveryToolPathComponentWithoutFollowingLinks() {
        let path = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"
        #expect(OwningToolConfiguration().path == path)
        let components =
            ["/"]
            + path.split(separator: "/").indices.map { index in
                "/" + path.split(separator: "/").prefix(index + 1).joined(separator: "/")
            }
        func valid(_ component: String) -> stat {
            var info = stat()
            info.st_uid = 0
            info.st_mode = (component == path ? S_IFREG : S_IFDIR) | 0o755
            return info
        }
        #expect(OwningToolConfiguration.validatePath(path, inspect: { valid($0) }))
        // A spelling with empty components is refused, so the validated path is the spawned one.
        for spelling in [path + "/", path.replacingOccurrences(of: "/bin/", with: "//bin/"), "/"] {
            #expect(!OwningToolConfiguration.validatePath(spelling, inspect: { valid($0) }))
        }
        for component in components {
            #expect(!OwningToolConfiguration.validatePath(path, inspect: { $0 == component ? nil : valid($0) }))
            for mode in [mode_t(S_IFLNK | 0o755), mode_t(S_IFREG | 0o777), mode_t(S_IFDIR | 0o777)] {
                #expect(
                    !OwningToolConfiguration.validatePath(
                        path,
                        inspect: {
                            var info = valid($0)
                            if $0 == component { info.st_mode = mode }
                            return info
                        }))
            }
            #expect(
                !OwningToolConfiguration.validatePath(
                    path,
                    inspect: {
                        var info = valid($0)
                        if $0 == component { info.st_uid = 501 }
                        return info
                    }))
        }
    }

    @Test func simulatorListsCaptureOnlyStdout() async throws {
        let f = try DeletionFixture()
        let list = json([(a, false)])
        let config = try tool(f, list: list, delete: "exit 7", warning: true)
        let checker = runner(f, tool: config)
        let read = await checker.runOwningTool(.listSimulators)
        #expect(read.output == Data(list.utf8))
        let deletion = await checker.runOwningTool(.deleteSimulators(udids: [a]))
        #expect(deletion.result.items[0].outcome == .failed("simulator delete failed"))
        #expect(try f.text(f.root + "/calls").split(separator: "\n").count == 4)
    }

}
