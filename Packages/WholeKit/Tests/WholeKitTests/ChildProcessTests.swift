import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeAwakeHelperCore
@testable import WholeKit

/// The child processes Whole runs, with fake children (`/bin/sh` scripts, `/bin/sleep`, `/usr/bin/yes`): never the
/// network. Timing bounds are loose (seconds where the work takes milliseconds) and only ever upper bounds on a child
/// that would otherwise run for 30 s, so a loaded machine can't fail them.
@Suite struct ChildProcessOutputTests {
    @Test func outputResultPreservesExitStatusAndStderrDefaults() throws {
        let f = try DeletionFixture()
        let path = f.root + "/fake-tool"
        try f.file(path, "#!/bin/sh\nprintf out\nprintf warning >&2\nexit 7\n")
        #expect(chmod(path, 0o700) == 0)
        for discard in [false, true] {
            guard
                case .exited(let status, let data)? = ChildProcess.outputResult(
                    path, [], timeout: .seconds(2), limit: 1024, discardStderr: discard)
            else { Issue.record("expected exit status"); continue }
            #expect(status == 7)
            #expect(String(decoding: data, as: UTF8.self) == (discard ? "out" : "outwarning"))
        }
        #expect(ChildProcess.output(path, [], timeout: .seconds(2), limit: 1024) == nil)
        try f.file(path, "#!/bin/sh\nprintf out\nprintf warning >&2\n")
        #expect(ChildProcess.output(path, [], timeout: .seconds(2), limit: 1024) == Data("outwarning".utf8))
    }

    @Test func aChildEndedBySignalIsInterruptedNotAnExitStatus() throws {
        let f = try DeletionFixture()
        let path = f.root + "/fake-tool"
        // The fake child signals only itself.
        try f.file(path, "#!/bin/sh\nprintf out\nkill -SEGV $$\n")
        #expect(chmod(path, 0o700) == 0)
        guard case .interrupted? = ChildProcess.outputResult(path, [], timeout: .seconds(2), limit: 1024)
        else { Issue.record("expected an interruption"); return }
        try f.file(path, "#!/bin/sh\nexit 139\n")
        guard case .exited(139, _)? = ChildProcess.outputResult(path, [], timeout: .seconds(2), limit: 1024)
        else { Issue.record("expected exit status 139"); return }
    }

    @Test func readsWhatAChildPrints() {
        let data = ChildProcess.output("/bin/echo", ["hi"], timeout: .seconds(10), limit: 1024)
        #expect(data == Data("hi\n".utf8))
        #expect(ChildProcess.output("/usr/bin/false", [], timeout: .seconds(10), limit: 1024) == nil)
        #expect(ChildProcess.output("/nonexistent/tool", [], timeout: .seconds(10), limit: 1024) == nil)
    }

    @Test func aSilentChildIsKilledAtTheDeadline() {
        let started = ContinuousClock.now
        #expect(ChildProcess.output("/bin/sleep", ["30"], timeout: .milliseconds(200), limit: 1024) == nil)
        #expect(started.duration(to: .now) < .seconds(10))
    }

    @Test func aChildThatClosesItsOutputBeforeExitingIsKilledAtTheDeadline() {
        // End of output at once, then a process that stays: the deadline covers its exit and reap too.
        let started = ContinuousClock.now
        let data = ChildProcess.output(
            "/bin/sh", ["-c", "exec >&- 2>&-; exec /bin/sleep 30"], timeout: .milliseconds(200), limit: 1024)
        #expect(data == nil)
        #expect(started.duration(to: .now) < .seconds(10))
    }

    @Test func oversizedOutputIsRefused() {
        let started = ContinuousClock.now
        #expect(ChildProcess.output("/usr/bin/yes", [], timeout: .seconds(20), limit: 64 * 1024) == nil)
        #expect(started.duration(to: .now) < .seconds(10))
    }

    @Test func aReapedChildIsNeverSignalledAgain() {
        let fake = FakeChild()
        let child = ChildProcess.Child(pid: FakeChild.pid, calls: fake.calls)
        child.signal(SIGTERM)  // Still running: it goes.
        #expect(fake.signals.withLock { $0 } == [SIGTERM])
        fake.exited.withLock { $0 = true }
        #expect(child.waitForExit(until: .now + .seconds(10)) == 0)
        // Reaped: a signal now is dropped, whoever has the pid since.
        child.signal(SIGKILL)
        child.signal(SIGTERM)
        #expect(fake.signals.withLock { $0 } == [SIGTERM])
        #expect(child.reapIfExited() == 0)
        #expect(fake.waits.withLock { $0 } == 1)  // Reaped once; its status is kept, the pid never waited on again.
    }

    @Test func aChildThatOutlivesSIGKILLIsHandedToAReaperNotDropped() async {
        // Stuck in the kernel: SIGKILL doesn't end it within the grace.
        let fake = FakeChild()
        let child = ChildProcess.Child(pid: FakeChild.pid, calls: fake.calls)
        let (status, killed) = child.reap(by: .now, killGrace: .milliseconds(50))
        #expect(status == nil && killed)
        #expect(fake.signals.withLock { $0 } == [SIGKILL])
        let reaped = Mutex<Int32?>(nil)
        child.reapInBackground { status in reaped.withLock { $0 = status } }
        // Its reaper waits for it as long as it takes, and only then says it's gone.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(reaped.withLock { $0 } == nil)
        fake.exited.withLock { $0 = true }
        #expect(await eventually { reaped.withLock { $0 } == 0 })
        child.signal(SIGKILL)
        #expect(fake.signals.withLock { $0 } == [SIGKILL])
    }

    @Test func aChildGoesToOneReaperAtMostAndNothingPollsOnceItsGone() async {
        let fake = FakeChild()
        let child = ChildProcess.Child(pid: FakeChild.pid, calls: fake.calls)
        let reaped = Mutex(0)
        #expect(child.reapInBackground { _ in reaped.withLock { $0 += 1 } })
        // A second hand-off starts no second thread polling the same child.
        #expect(!child.reapInBackground { _ in reaped.withLock { $0 += 1 } })
        try? await Task.sleep(for: .milliseconds(150))
        fake.exited.withLock { $0 = true }
        #expect(await eventually { reaped.withLock { $0 } == 1 })
        let polls = fake.polls.withLock { $0 }
        try? await Task.sleep(for: .milliseconds(400))
        #expect(fake.polls.withLock { $0 } == polls)  // Its reaper has ended: no thread waits on it any more.
        #expect(reaped.withLock { $0 } == 1)
    }

    /// The owning tool's case: what a stalled child retains (its staging lock) lives until its reaper has reaped it.
    @Test func aStalledChildRetainsItsLockUntilReaped() async throws {
        let f = try DeletionFixture()
        let worker = DeletionWorker(home: f.home, flavor: .release, gates: .init(safeDeletion: true, reviewTrash: true))
        let signals = UnkillableSignals()
        var lock = try #require(try worker.owningToolLock())
        let result = ChildProcess.outputResult(
            "/bin/sleep", ["30"], timeout: .milliseconds(300), limit: 1024, slot: ChildProcess.Slot(),
            calls: signals.calls, killGrace: .milliseconds(100), retaining: lock)
        guard case .interrupted? = result else { Issue.record("expected an interruption"); return }
        lock = try DeletionFD(open("/", O_RDONLY | O_CLOEXEC))
        withExtendedLifetime(lock) {}
        // Still held for the unreaped child: another clean is refused.
        #expect(throws: DeletionFailure.self) { _ = try worker.owningToolLock() }
        signals.release()
        #expect(await eventually { (try? worker.owningToolLock()) != nil })
    }

    /// `nettop`'s case: a child that outlives SIGKILL keeps the tool's slot until its reaper has reaped it. A retry
    /// meanwhile starts nothing (no second child, no second reaper) and fails at once.
    @Test func aStalledChildKeepsItsSlotUntilItsReaperHasReapedIt() async throws {
        let temp = TempDir()
        let signals = UnkillableSignals()
        let slot = ChildProcess.Slot()
        let script = "touch \"$1\"; exec /bin/sleep 30"
        func stalled(_ marker: String) -> Data? {
            ChildProcess.output(
                "/bin/sh", ["-c", script, "fake", temp.path + "/" + marker], timeout: .milliseconds(300),
                limit: 1024, slot: slot, calls: signals.calls, killGrace: .milliseconds(100))
        }
        #expect(stalled("first") == nil)
        // One child, its SIGKILLs held (on the deadline and by the reap).
        #expect(Set(signals.held).count == 1)
        #expect(slot.isHeld)
        let started = ContinuousClock.now
        #expect(stalled("second") == nil)
        #expect(started.duration(to: .now) < .milliseconds(250))  // Nothing started: no deadline waited out.
        #expect(!FileManager.default.fileExists(atPath: temp.path + "/second"))
        #expect(Set(signals.held).count == 1)
        // Gone: the reaper gives the slot back, and the next read runs.
        signals.release()
        #expect(await eventually { !slot.isHeld })
        let next = ChildProcess.output(
            "/bin/echo", ["hi"], timeout: .seconds(10), limit: 1024, slot: slot, calls: signals.calls)
        #expect(next == Data("hi\n".utf8))
        #expect(!slot.isHeld)
    }

    @Test func pmsetRetriesStartNothingWhileItsKilledChildRemainsAlive() async {
        let signals = UnkillableSignals()
        defer { signals.release() }
        let result = ChildProcess.output(
            "/bin/sleep", ["30"], timeout: .milliseconds(300), limit: 1024,
            slot: Pmset.slot, calls: signals.calls, killGrace: .milliseconds(100))
        #expect(result == nil)
        #expect(Pmset.slot.isHeld)
        for _ in 0..<3 {
            #expect(!Pmset.run(["-g"]))
        }
        #expect(Set(signals.held).count == 1)
        signals.release()
        #expect(await eventually { !Pmset.slot.isHeld })
    }

    @Test func aSlotIsGivenBackWhenTheChildEndsOrCantStart() {
        let slot = ChildProcess.Slot()
        #expect(ChildProcess.output("/usr/bin/false", [], timeout: .seconds(10), limit: 1024, slot: slot) == nil)
        #expect(!slot.isHeld)
        #expect(ChildProcess.output("/nonexistent/tool", [], timeout: .seconds(10), limit: 1024, slot: slot) == nil)
        #expect(!slot.isHeld)
        #expect(ChildProcess.output("/bin/sleep", ["30"], timeout: .milliseconds(200), limit: 1024, slot: slot) == nil)
        #expect(!slot.isHeld)  // Killed and reaped within its deadline: nothing left to wait for.
    }
}

/// A fake child for `ChildProcess.Child`: running until `exited`, its signals recorded and never sent.
private final class FakeChild: Sendable {
    /// A pid no process has (above `kern.maxproc`'s range): a call that reached the system would fail.
    static let pid: pid_t = 999_999
    let exited = Mutex(false)
    let signals = Mutex<[Int32]>([])
    /// Waits that found it exited.
    let waits = Mutex(0)
    /// Every wait, running or not.
    let polls = Mutex(0)

    var calls: ChildProcess.Calls {
        ChildProcess.Calls(
            kill: { _, number in self.signals.withLock { $0.append(number) } },
            wait: { pid in
                self.polls.withLock { $0 += 1 }
                guard self.exited.withLock({ $0 }) else { return (0, 0) }
                self.waits.withLock { $0 += 1 }
                return (pid, 0)
            })
    }
}

/// Waits (a bounded number of short sleeps) until `condition` holds.
private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

/// A fake `networkQuality`: `/bin/sh` running `script`, with the report's path as `$1` and `marker`'s as `$2`.
private func fakeTool(
    _ script: String, folder: TempDir, marker: String = "", deadline: Duration = .seconds(30),
    stopGrace: Duration = .seconds(5), killGrace: Duration = ChildProcess.killGrace,
    childCalls: ChildProcess.Calls = .live
) -> NetworkQualityTool {
    NetworkQualityTool.process(
        path: "/bin/sh", deadline: deadline, stopGrace: stopGrace, killGrace: killGrace, childCalls: childCalls,
        temporaryDirectory: folder.path
    ) { report in ["-c", script, "fake", report, marker] }
}

/// The real system calls, but SIGKILL held back until `release()`: a child that outlives it, as one stuck in the
/// kernel would. Until then no wait reaps it either (it reports "running"), so a held pid stays the child's own.
private final class UnkillableSignals: Sendable {
    /// The pids whose SIGKILL is held (each SIGKILL sent to one, in order), and whether SIGKILL goes through. Waits
    /// run under the same lock, so `release()` sends the held SIGKILLs before any wait can reap the child and free
    /// its pid.
    private let state = Mutex<(held: [pid_t], released: Bool)>(([], false))

    var held: [pid_t] { state.withLock { $0.held } }

    var calls: ChildProcess.Calls {
        ChildProcess.Calls(
            kill: { pid, number in
                let send = self.state.withLock { state in
                    guard number == SIGKILL, !state.released else { return true }
                    state.held.append(pid)
                    return false
                }
                if send { _ = Darwin.kill(pid, number) }
            },
            wait: { pid in
                self.state.withLock { state in
                    state.released ? ChildProcess.Calls.live.wait(pid) : (0, 0)
                }
            })
    }

    /// Lets SIGKILL through and sends each held one once, while no wait can run: the child is unreaped, so its pid
    /// is still its own. Safe to call again: the held set is drained.
    func release() {
        state.withLock { state in
            state.released = true
            for pid in Set(state.held) { _ = Darwin.kill(pid, SIGKILL) }
            state.held.removeAll()
        }
    }
}

/// What's left in `folder`: the scratch folders are removed once their test is over.
private func leftovers(_ folder: TempDir) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["unreadable"]
}

/// A fake child's "ready" line: live figures, so it comes through `Run.progress`.
private let ready = "Downlink: 0.001 Mbps, 0 RPM - Uplink: 0.000 Mbps, 0 RPM"

/// Waits for the fake child's `ready` line: it has set up its signal handling.
private func waitUntilReady(_ run: NetworkQualityTool.Run) async {
    for await _ in run.progress { return }
}

private let fakeReport = #"{"dl_throughput": 1000000, "ul_throughput": 2000000, "interface_name": "en0"}"#

@Suite struct NetworkQualityProcessTests {
    @Test func liveFiguresThenTheReportThenTheFolderIsGone() async throws {
        let temp = TempDir()
        let tool = fakeTool(
            """
            printf '\\033[2K\\rDownlink: 0.000 Mbps, 0 RPM - Uplink: 0.000 Mbps, 0 RPM'
            printf '\\033[2K\\rDownlink: 10.000 Mbps, 0 RPM - Uplink: 2.000 Mbps, 120 RPM\\n'
            printf '%s' '\(fakeReport)' > "$1"
            """, folder: temp)
        let run = tool.start()
        var seen: [SpeedTestProgress] = []
        for await figures in run.progress { seen.append(figures) }
        let outcome = await run.outcome()
        #expect(try outcome.get() == Data(fakeReport.utf8))
        // Coalesced: at least the last figures arrive.
        #expect(seen.last?.downloadBitsPerSecond == 10_000_000)
        #expect(leftovers(temp).isEmpty)
    }

    @Test func aFailureNamesAKnownErrorNeverTheToolsLine() async {
        let temp = TempDir()
        let offline = fakeTool("echo 'Error: The Internet connection appears to be offline.'; exit 1", folder: temp)
        #expect(await offline.start().outcome() == .failure(.failed(.offline)))
        let unknown = fakeTool("echo \"Error: something at $1\"; exit 3", folder: temp)
        #expect(await unknown.start().outcome() == .failure(.failed(.exited(status: 3))))
        #expect(leftovers(temp).isEmpty)
    }

    /// On macOS 27.2, `networkQuality` prints its report's full path when it can't write it. That line never crosses
    /// IPC: the request's error is fixed text, and nothing in the reply names the path.
    @Test func aReportWriteErrorNeverSendsItsPathOverIPC() async {
        let temp = TempDir()
        let tool = fakeTool(
            "echo \"Error writing to $1: You don't have permission to save the file in the folder $(dirname \"$1\").\"; "
                + "exit 1", folder: temp)
        let service = NetworkService(
            sampler: NetworkStatsSampler(calls: .init(counters: { [] }, sleep: { _ in })),
            speedTest: SpeedTestCoordinator(tool: tool))
        let reply = await service.respond(to: NetworkService.speedTestMethod, params: .object([:]))
        guard case .failure(let error) = reply else {
            Issue.record("expected a failure")
            return
        }
        #expect(error.code == .speedTestFailed)
        // The specific reason, not a fallback to the exit status.
        #expect(error.message == "The speed test couldn’t finish: networkQuality couldn’t write its report.")
        // What crosses IPC besides the code: `{code, message, hint}`.
        let sent = error.message + "\n" + (error.hint ?? "")
        #expect(!sent.contains(temp.path))
        #expect(!sent.contains("whole-speedtest"))
        #expect(!sent.contains("report.json"))
        #expect(!sent.contains("permission"))
        #expect(leftovers(temp).isEmpty)
    }

    @Test func aSilentChildIsStoppedAtItsDeadline() async {
        let temp = TempDir()
        let started = ContinuousClock.now
        let run = fakeTool(
            "exec /bin/sleep 30", folder: temp, deadline: .milliseconds(200), stopGrace: .milliseconds(200)
        ).start()
        guard case .failure(.failed(.timedOut)) = await run.outcome() else {
            Issue.record("expected a deadline failure")
            return
        }
        #expect(started.duration(to: .now) < .seconds(10))
        #expect(leftovers(temp).isEmpty)
    }

    @Test func aChildThatClosesItsTerminalBeforeExitingIsStoppedAtItsDeadline() async {
        let temp = TempDir()
        let started = ContinuousClock.now
        let run = fakeTool(
            "exec >&- 2>&-; exec /bin/sleep 30", folder: temp, deadline: .milliseconds(200),
            stopGrace: .milliseconds(200)
        ).start()
        guard case .failure(.failed) = await run.outcome() else {
            Issue.record("expected a deadline failure")
            return
        }
        #expect(started.duration(to: .now) < .seconds(10))
        #expect(leftovers(temp).isEmpty)
    }

    @Test func stopReturnsOnlyOnceASlowChildHasExited() async throws {
        let temp = TempDir()
        let marker = temp.path + "/exited"
        // On SIGTERM it takes its time, then leaves a mark as it exits.
        let run = fakeTool(
            """
            trap '/bin/sleep 0.3; : > "$2"; exit 0' TERM
            echo '\(ready)'
            while :; do /bin/sleep 0.05; done
            """, folder: temp, marker: marker
        ).start()
        await waitUntilReady(run)
        run.stop()
        #expect(await run.outcome() == .failure(.stopped))
        #expect(FileManager.default.fileExists(atPath: marker))
        #expect(leftovers(temp) == ["exited"])
    }

    @Test func aChildThatIgnoresStopIsKilledAfterTheGrace() async {
        let temp = TempDir()
        let run = fakeTool(
            "trap '' TERM; echo '\(ready)'; exec /bin/sleep 30", folder: temp, stopGrace: .milliseconds(200)
        ).start()
        await waitUntilReady(run)
        let stopped = ContinuousClock.now
        run.stop()
        #expect(await run.outcome() == .failure(.stopped))
        let took = stopped.duration(to: .now)
        #expect(took >= .milliseconds(200))  // It outlived SIGTERM: killed after the grace,
        #expect(took < .seconds(10))  // not left to run.
        #expect(leftovers(temp).isEmpty)
    }

    @Test func aLastLineWithoutALineEndIsStillProgress() async {
        let temp = TempDir()
        let tool = fakeTool(
            """
            printf '%s' '\(fakeReport)' > "$1"
            printf 'Downlink: 10.000 Mbps, 0 RPM - Uplink: 2.000 Mbps, 120 RPM'
            """, folder: temp)
        let run = tool.start()
        var seen: [SpeedTestProgress] = []
        for await figures in run.progress { seen.append(figures) }
        #expect(seen.last?.downloadBitsPerSecond == 10_000_000)
        #expect(await run.outcome() == .success(Data(fakeReport.utf8)))
    }

    @Test func aChildThatOutlivesSIGKILLKeepsItsFolderAndExitUntilItsGone() async {
        let temp = TempDir()
        let signals = UnkillableSignals()
        let run = fakeTool(
            "trap '' TERM; echo '\(ready)'; exec /bin/sleep 30", folder: temp, stopGrace: .milliseconds(100),
            killGrace: .milliseconds(100), childCalls: signals.calls
        ).start()
        await waitUntilReady(run)
        let exited = Mutex(false)
        let exit = Task {
            await run.exit()
            exited.withLock { $0 = true }
        }
        run.stop()
        // Its callers get their answer once it's been given up on...
        #expect(await run.outcome() == .failure(.stopped))
        #expect(signals.held.count == 1)
        // ...but the process is still the test's: its folder stays, and `exit` (the slot) waits for it.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!run.hasExited())
        #expect(!exited.withLock { $0 })
        #expect(leftovers(temp).count == 1)
        signals.release()
        await exit.value
        #expect(run.hasExited())
        #expect(leftovers(temp).isEmpty)
    }

    @Test func anOversizedReportIsRefused() async {
        let temp = TempDir()
        let size = NetworkQualityTool.reportLimit + 1
        let run = fakeTool("/usr/bin/head -c \(size) /dev/zero > \"$1\"", folder: temp).start()
        guard case .failure(.failed) = await run.outcome() else {
            Issue.record("expected no result")
            return
        }
        #expect(leftovers(temp).isEmpty)
    }

    @Test func aReportThatIsALinkIsNeitherReadNorFollowedOnRemoval() async throws {
        let temp = TempDir()
        let target = TempDir()
        let secret = target.path + "/secret.json"
        try Data(fakeReport.utf8).write(to: URL(filePath: secret))
        let run = fakeTool("ln -s '\(secret)' \"$1\"", folder: temp).start()
        guard case .failure(.failed) = await run.outcome() else {
            Issue.record("a link was read as the report")
            return
        }
        // The link went with the folder; what it pointed to stayed.
        #expect(leftovers(temp).isEmpty)
        #expect(FileManager.default.contents(atPath: secret) == Data(fakeReport.utf8))
    }

    @Test func aChildThatPrintsWithoutEndIsBounded() async {
        let temp = TempDir()
        // An endless line, never a newline: dropped, the test stops at its deadline.
        let run = fakeTool(
            "exec /usr/bin/tr '\\n' x < /dev/zero", folder: temp, deadline: .milliseconds(300),
            stopGrace: .milliseconds(200)
        ).start()
        guard case .failure(.failed) = await run.outcome() else {
            Issue.record("expected a deadline failure")
            return
        }
        #expect(leftovers(temp).isEmpty)
    }
}

@Suite struct ScratchFolderTests {
    @Test func readsOnlyItsFileAndOnlyARegularOneWithinTheLimit() throws {
        let temp = TempDir()
        let folder = try #require(ScratchFolder.make(in: temp.path, prefix: "t", file: "report.json"))
        #expect(folder.filePath == folder.path + "/report.json")
        try Data("abc".utf8).write(to: URL(filePath: folder.filePath))
        try Data("other".utf8).write(to: URL(filePath: folder.path + "/other"))
        #expect(folder.read(limit: 3) == Data("abc".utf8))
        #expect(folder.read(limit: 2) == nil)
        #expect(unlink(folder.filePath) == 0)
        #expect(symlink(folder.path + "/other", folder.filePath) == 0)
        #expect(folder.read(limit: 10) == nil)
        #expect(unlink(folder.filePath) == 0)
        #expect(mkfifo(folder.filePath, 0o600) == 0)
        #expect(folder.read(limit: 10) == nil)  // Never blocks on a pipe.
        #expect(unlink(folder.filePath) == 0)
        #expect(mkdir(folder.filePath, 0o700) == 0)
        #expect(folder.read(limit: 10) == nil)
        folder.remove()
        // Neither a folder in its file's place (never recursive) nor a file of another name is removed, so neither is
        // the folder.
        #expect(leftovers(temp).count == 1)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(left) == ["report.json", "other"])
    }

    @Test func removesItsFileThenTheEmptyFolderNeverALinksTarget() throws {
        let temp = TempDir()
        let outside = TempDir()
        let secret = outside.path + "/secret"
        try Data("keep".utf8).write(to: URL(filePath: secret))
        let folder = try #require(ScratchFolder.make(in: temp.path, prefix: "t", file: "report.json"))
        #expect(symlink(secret, folder.filePath) == 0)
        folder.remove()
        #expect(leftovers(temp).isEmpty)
        #expect(FileManager.default.contents(atPath: secret) == Data("keep".utf8))
    }

    @Test func itsFileIsAPlainNameNeverAPathOut() throws {
        let temp = TempDir()
        // A real file where `../escape` would lead from a folder made in `inner`.
        let escape = temp.path + "/escape"
        try Data("keep".utf8).write(to: URL(filePath: escape))
        let inner = temp.path + "/inner"
        #expect(mkdir(inner, 0o700) == 0)
        for name in ["../escape", "", ".", "..", "a/b", "/escape"] {
            #expect(ScratchFolder.make(in: inner, prefix: "t", file: name) == nil, "\(name)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: inner).isEmpty)  // Nothing made either.
        #expect(FileManager.default.contents(atPath: escape) == Data("keep".utf8))
    }

    @Test func removesOnlyTheFolderItMade() throws {
        let temp = TempDir()
        let folder = try #require(ScratchFolder.make(in: temp.path, prefix: "t", file: "report.json"))
        let name = URL(filePath: folder.path).lastPathComponent
        // Something else put in its place: left alone, as is the original wherever it went.
        #expect(rename(folder.path, temp.path + "/moved") == 0)
        #expect(mkdir(folder.path, 0o700) == 0)
        folder.remove()
        #expect(Set(leftovers(temp)) == [name, "moved"])
        folder.remove()  // Twice is fine.
    }

    @Test func isPrivateToTheUser() throws {
        let temp = TempDir()
        let folder = try #require(ScratchFolder.make(in: temp.path, prefix: "t", file: "report.json"))
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
        folder.remove()
        #expect(leftovers(temp).isEmpty)
    }
}
