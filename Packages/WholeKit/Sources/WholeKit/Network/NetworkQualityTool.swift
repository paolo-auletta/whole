import Darwin
import Foundation
import Synchronization

/// Runs `networkQuality`, Apple's speed test (`/usr/bin/networkQuality`, docs/STACK.md, "Network"), for
/// `SpeedTestCoordinator`. Injectable for tests.
public struct NetworkQualityTool: Sendable {
    /// One test, from its start to the end of its process.
    public struct Run: Sendable {
        /// Its live figures. Coalesced: a reader that falls behind gets the newest, never a queue. Ends when the test
        /// does, before `outcome` returns.
        public var progress: AsyncStream<SpeedTestProgress>
        /// The `networkQuality -c` report (JSON), or why there's none: the test's reply. It comes once the process
        /// has exited and been reaped, or, for one still there `ChildProcess.killGrace` after SIGKILL (stuck in the
        /// kernel), once it's been given up on: its callers aren't kept waiting, but the process is still the test's
        /// (`exit`).
        public var outcome: @Sendable () async -> Result<Data, SpeedTestFailure>
        /// Returns once the process has exited, been reaped and its report's folder removed: by the time `outcome`
        /// comes, or later, however long it takes, for a process SIGKILL hasn't ended yet. What holds the test's slot,
        /// so a test never overlaps the next one.
        public var exit: @Sendable () async -> Void
        /// Whether `exit` has come, without waiting: true from before `outcome` comes, unless the process outlived
        /// SIGKILL. So the usual reply and the slot's release are one step.
        public var hasExited: @Sendable () -> Bool
        /// Asks the test to stop: SIGTERM, then SIGKILL `stopGrace` later if it's still there. `outcome` still comes
        /// only once the process is gone or given up on, and `exit` once it's gone.
        public var stop: @Sendable () -> Void

        /// `exit` and `hasExited` default to a run whose `outcome` comes only once its process is gone.
        public init(
            progress: AsyncStream<SpeedTestProgress>,
            outcome: @escaping @Sendable () async -> Result<Data, SpeedTestFailure>,
            exit: @escaping @Sendable () async -> Void = {}, hasExited: @escaping @Sendable () -> Bool = { true },
            stop: @escaping @Sendable () -> Void
        ) {
            self.progress = progress
            self.outcome = outcome
            self.exit = exit
            self.hasExited = hasExited
            self.stop = stop
        }
    }

    /// Starts one test. Returns at once: the process starts on a thread of its own.
    public var start: @Sendable () -> Run

    public init(start: @escaping @Sendable () -> Run) {
        self.start = start
    }

    public static let path = "/usr/bin/networkQuality"
    /// The runtime `networkQuality` is asked to keep to (`-M`, seconds): the download, then the upload (`-s`). A test
    /// takes about 15 to 16 s (measured on macOS 27.2).
    public static let maxRuntime = 15
    /// When a test that's still running is stopped (SIGTERM, then SIGKILL `stopGrace` later), whatever it's doing: the
    /// tool's own limit with room to write its report.
    public static let deadline: Duration = .seconds(25)
    /// How long a stopped test has to exit before it's killed.
    public static let stopGrace: Duration = .seconds(3)
    /// The largest report read (one is about 3 KB).
    public static let reportLimit = 256 * 1024
    /// The longest terminal line kept (a live line is about 60 characters); a longer one is dropped.
    public static let lineLimit = 1024

    /// The real tool, on a pseudo-terminal: `networkQuality` prints its live figures only to a terminal (to a pipe it
    /// prints nothing until the end), and with `-c` and no file it prints its report there instead of them (measured on
    /// macOS 27.2). So its report goes to a file in a `ScratchFolder` made for this test alone, read through the
    /// folder's descriptor and removed once the process is gone: the tool writes it atomically (a temporary file, then
    /// a rename), so neither a pipe nor `/dev/fd` can take it. It runs in sequence (`-s`): the download, then the
    /// upload, each on its own (`SpeedTestProgress.Phase`).
    public static let live = process(path: path) { report in ["-s", "-c" + report, "-M", "\(maxRuntime)"] }

    /// The report's name in its `ScratchFolder`: the one file Whole reads or removes there.
    static let reportName = "report.json"

    /// Runs `path` with the arguments `arguments` gives for the report's path, as `live` runs `networkQuality`. For
    /// tests, with a fake child (and `childCalls`, fake signals).
    static func process(
        path: String, deadline: Duration = deadline, stopGrace: Duration = stopGrace,
        killGrace: Duration = ChildProcess.killGrace, childCalls: ChildProcess.Calls = .live,
        temporaryDirectory: String = NSTemporaryDirectory(),
        arguments: @escaping @Sendable (_ report: String) -> [String]
    ) -> NetworkQualityTool {
        NetworkQualityTool {
            let (progress, continuation) = AsyncStream.makeStream(
                of: SpeedTestProgress.self, bufferingPolicy: .bufferingNewest(1))
            let outcome = OneShot<Result<Data, SpeedTestFailure>>()
            let exited = OneShot<Bool>()
            let run = LiveRun(stopGrace: stopGrace, killGrace: killGrace, childCalls: childCalls)
            // The test's thread owns its process and its folder to the end: it answers, then, for a process SIGKILL
            // hasn't ended yet, waits for it before it removes the folder and lets the slot go.
            let thread = Thread {
                let folder = ScratchFolder.make(in: temporaryDirectory, prefix: "whole-speedtest", file: reportName)
                let ending = run.run(
                    path: path, arguments: arguments, folder: folder, deadline: .now + deadline,
                    progress: continuation)
                continuation.finish()
                if let lingering = ending.lingering {
                    outcome.set(ending.result)
                    lingering.waitUntilGone()
                    folder?.remove()
                    exited.set(true)
                } else {
                    // Gone already: the slot's release comes with the reply, so nobody sees it held in between.
                    folder?.remove()
                    exited.set(true)
                    outcome.set(ending.result)
                }
            }
            thread.name = "dev.whole.speedtest"
            thread.qualityOfService = .utility
            thread.start()
            return Run(
                progress: progress, outcome: { await outcome.value() }, exit: { _ = await exited.value() },
                hasExited: { exited.isSet }, stop: { run.stop() })
        }
    }

    /// One test's process, its pseudo-terminal and its report's folder, all on the test's thread but `stop()`.
    private final class LiveRun: Sendable {
        private let stopGrace: Duration
        private let killGrace: Duration
        private let childCalls: ChildProcess.Calls
        /// When `stop()` was asked.
        private let stopAsked = Mutex<ContinuousClock.Instant?>(nil)
        /// The process, once started.
        private let child = Mutex<ChildProcess.Child?>(nil)

        init(stopGrace: Duration, killGrace: Duration, childCalls: ChildProcess.Calls) {
            self.stopGrace = stopGrace
            self.killGrace = killGrace
            self.childCalls = childCalls
        }

        func stop() {
            let first = stopAsked.withLock { asked in
                guard asked == nil else { return false }
                asked = .now
                return true
            }
            if first { child.withLock { $0 }?.signal(SIGTERM) }
        }

        /// Runs the test to its reply: the result, and the process when it's still there after SIGKILL (`lingering`),
        /// for the caller to wait on before it removes `folder`.
        func run(
            path: String, arguments: (String) -> [String], folder: ScratchFolder?,
            deadline: ContinuousClock.Instant, progress: AsyncStream<SpeedTestProgress>.Continuation
        ) -> (result: Result<Data, SpeedTestFailure>, lingering: ChildProcess.Child?) {
            let couldntStart = SpeedTestFailure.failed(.couldntStart)
            guard let folder else { return (.failure(couldntStart), nil) }
            var primary: Int32 = 0
            var secondary: Int32 = 0
            // Wide enough that a line is never wrapped.
            var size = winsize(ws_row: 24, ws_col: 400, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&primary, &secondary, nil, nil, &size) == 0 else { return (.failure(couldntStart), nil) }
            // Mark both ends close-on-exec before spawning so concurrent child spawns can't inherit them; `posix_spawn`'s
            // `adddup2` clears `FD_CLOEXEC` on the child's stdout. Ours stays open until the end: macOS drops a
            // terminal's unread output when its last secondary descriptor closes (measured on 27.2), so a child that
            // prints and exits at once would lose its last lines. The process's exit, not EOF, ends the reading.
            _ = fcntl(primary, F_SETFD, FD_CLOEXEC)
            _ = fcntl(secondary, F_SETFD, FD_CLOEXEC)
            guard let pid = ChildProcess.spawn(path, arguments(folder.filePath), output: secondary) else {
                close(primary)
                close(secondary)
                return (.failure(couldntStart), nil)
            }
            let process = ChildProcess.Child(pid: pid, calls: childCalls)
            child.withLock { $0 = process }
            // A stop asked before the process was there.
            if stopAsked.withLock({ $0 }) != nil { process.signal(SIGTERM) }

            var lines = TerminalLines(limit: NetworkQualityTool.lineLimit)
            // What the last line that names a known error said: only its reason, never the line (it can hold a path).
            var reported: SpeedTestFailure.Reason?
            // Every line, the last one too when it has no line end, goes through here.
            func take(_ line: String) {
                if let figures = SpeedTestProgress(line: line) {
                    progress.yield(figures)
                } else if let reason = SpeedTestFailure.Reason(line: line) {
                    reported = reason
                }
            }
            let ending = watch(process, terminal: primary, deadline: deadline) { bytes in lines.feed(bytes, take) }
            lines.finish(take)
            close(primary)
            close(secondary)
            let lingering = ending.gone ? nil : process

            if stopAsked.withLock({ $0 }) != nil { return (.failure(.stopped), lingering) }
            if ending.timedOut {
                let seconds = Int(NetworkQualityTool.deadline / .seconds(1))
                return (.failure(.failed(.timedOut(seconds: seconds))), lingering)
            }
            // A process still there has no report to give: it was killed.
            if lingering == nil, let report = folder.read(limit: NetworkQualityTool.reportLimit), !report.isEmpty {
                return (.success(report), nil)
            }
            return (.failure(.failed(reported ?? .exited(status: ending.status ?? -1))), lingering)
        }

        /// Reads the terminal until the process is gone: exited and reaped, or killed (SIGTERM at `deadline` or on
        /// `stop()`, SIGKILL `stopGrace` after that, then at most `killGrace`). Never waits for the terminal's end of
        /// file once the process has exited: something it started could hold the terminal open. `gone` is false for a
        /// process still there after SIGKILL: it isn't reaped, so it's still the caller's.
        private func watch(
            _ process: ChildProcess.Child, terminal: Int32, deadline: ContinuousClock.Instant,
            output: (ArraySlice<UInt8>) -> Void
        ) -> (status: Int32?, timedOut: Bool, gone: Bool) {
            var buffer = [UInt8](repeating: 0, count: 4096)
            var terminalOpen = true
            var terminatedAt: ContinuousClock.Instant?
            var timedOut = false
            /// Reads what's there, without waiting. False at end of file or on an error.
            func readAvailable() -> Bool {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(terminal, $0.baseAddress, $0.count) }
                if count > 0 {
                    output(buffer[0..<count])
                    return true
                }
                return count < 0 && (errno == EINTR || errno == EAGAIN)
            }
            func pollTerminal(_ milliseconds: Int32) -> Bool {
                var descriptor = pollfd(fd: terminal, events: Int16(POLLIN), revents: 0)
                return poll(&descriptor, 1, milliseconds) > 0
            }
            while true {
                let now = ContinuousClock.now
                if terminatedAt == nil {
                    if let asked = stopAsked.withLock({ $0 }) {
                        terminatedAt = asked
                    } else if now >= deadline {
                        timedOut = true
                        process.signal(SIGTERM)
                        terminatedAt = now
                    }
                }
                if let terminatedAt, now >= terminatedAt + stopGrace {
                    let (status, _) = process.reap(by: now, killGrace: killGrace)  // SIGKILL, then at most that.
                    return (status, timedOut, status != nil)
                }
                if let status = process.reapIfExited() {
                    // What it printed before it exited, without waiting for more.
                    var drained = 0
                    while terminalOpen, drained < 64, pollTerminal(0), readAvailable() { drained += 1 }
                    return (status, timedOut, true)
                }
                if terminalOpen {
                    if pollTerminal(50) { terminalOpen = readAvailable() }
                } else {
                    ChildProcess.sleep(.milliseconds(10))
                }
            }
        }
    }
}

/// Splits a terminal's output into lines at the carriage returns that redraw `networkQuality`'s live figures and at
/// newlines, each without its escape sequences and trimmed. A line longer than `limit` bytes is dropped whole, so what
/// it keeps is bounded whatever the child prints.
struct TerminalLines {
    let limit: Int
    private var pending: [UInt8] = []
    private var overlong = false

    init(limit: Int) { self.limit = limit }

    mutating func feed(_ bytes: some Sequence<UInt8>, _ emit: (String) -> Void) {
        for byte in bytes {
            if byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n") {
                flush(emit)
            } else if overlong {
                continue
            } else if pending.count >= limit {
                overlong = true
                pending.removeAll()
            } else {
                pending.append(byte)
            }
        }
    }

    mutating func finish(_ emit: (String) -> Void) { flush(emit) }

    private mutating func flush(_ emit: (String) -> Void) {
        defer {
            pending.removeAll(keepingCapacity: true)
            overlong = false
        }
        guard !overlong, !pending.isEmpty else { return }
        let line = SpeedTestProgress.withoutEscapes(String(decoding: pending, as: UTF8.self))
            .trimmingCharacters(in: .whitespaces)
        if !line.isEmpty { emit(line) }
    }
}

/// A value set once, that any number of callers wait for.
final class OneShot<Value: Sendable>: Sendable {
    private let state = Mutex<(value: Value?, waiting: [CheckedContinuation<Value, Never>])>((nil, []))

    func set(_ value: Value) {
        let waiting = state.withLock { state -> [CheckedContinuation<Value, Never>] in
            guard state.value == nil else { return [] }
            state.value = value
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiting { waiter.resume(returning: value) }
    }

    /// Whether it's set, without waiting.
    var isSet: Bool { state.withLock { $0.value != nil } }

    func value() async -> Value {
        await withCheckedContinuation { waiter in
            let ready = state.withLock { state -> Value? in
                if let value = state.value { return value }
                state.waiting.append(waiter)
                return nil
            }
            if let ready { waiter.resume(returning: ready) }
        }
    }
}

/// Why a speed test didn't give a result, or a request for one was turned down.
public enum SpeedTestFailure: Error, Sendable, Equatable {
    /// Stopped: from the popover, or its client went away.
    case stopped
    /// It couldn't run or finish.
    case failed(Reason)
    /// Turned down: as many requests as `SpeedTestCoordinator.maxWaiters` already wait on the test, or the last one is
    /// still stopping.
    case busy
    /// Turned down: a test a request started ended less than `SpeedTestCoordinator.cooldown` ago. The seconds left.
    case coolingDown(seconds: Int)

    /// Why a test couldn't run or finish, as one of a fixed set: never the child's own words. `networkQuality` prints
    /// paths and whatever its errors' descriptions hold (on macOS 27.2, `Error writing to <the report's path>: …` when
    /// its report can't be written), and a failure crosses IPC (`speed-test-failed`), so what it printed is only
    /// sorted into one of these (`init(line:)`), never kept or forwarded.
    public enum Reason: Sendable, Equatable {
        /// The process, its terminal or its report's folder couldn't be made.
        case couldntStart
        /// It said the Mac is offline.
        case offline
        /// It couldn't write its report.
        case reportNotWritten
        /// It printed another error, or ended without a report: its exit status (128 plus the signal that ended it,
        /// -1 when it couldn't be read).
        case exited(status: Int32)
        /// It was still running at its deadline (`NetworkQualityTool.deadline`), in seconds.
        case timedOut(seconds: Int)
        /// It wrote a report that isn't one.
        case noResult

        /// What it says, fixed text: no path, no output of the child's.
        public var message: String {
            switch self {
            case .couldntStart: "Couldn’t start networkQuality."
            case .offline: "The Mac isn’t connected to the internet."
            case .reportNotWritten: "networkQuality couldn’t write its report."
            case .exited(let status): "networkQuality ended with status \(status)."
            case .timedOut(let seconds): "networkQuality didn’t finish within \(seconds) s."
            case .noResult: "networkQuality gave no result."
            }
        }

        /// The known error a line the child printed (one that wasn't progress) names, or nil. The line is only
        /// matched, never kept: anything else it printed ends as `exited(status:)`.
        init?(line: String) {
            let line = line.lowercased()
            if line.hasPrefix("error writing to") {
                self = .reportNotWritten
            } else if line.hasPrefix("error"),
                line.contains("offline") || line.contains("not connected") || line.contains("no network")
            {
                self = .offline
            } else {
                return nil
            }
        }
    }
}
