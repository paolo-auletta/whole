import Dispatch
import Foundation

/// What `whole net` reports (docs/CLI.md): the throughput now, and the speed test's state and last result.
public struct NetworkStatus: Codable, Sendable, Equatable {
    /// When the throughput's window ended.
    public var sampledAt: Date
    public var throughput: Throughput
    public var speedTest: SpeedTest

    public init(sampledAt: Date, throughput: Throughput, speedTest: SpeedTest) {
        self.sampledAt = sampledAt
        self.throughput = throughput
        self.speedTest = speedTest
    }

    public struct Throughput: Codable, Sendable, Equatable {
        /// Bits per second over `windowMs`, all counted interfaces together; null when the counters can't be read,
        /// or no interface was there for both readings with a counter that didn't reset.
        public var downloadBitsPerSecond: Int64?
        public var uploadBitsPerSecond: Int64?
        /// Milliseconds the rates cover, measured (about 500); null with them.
        public var windowMs: Int?

        public init(downloadBitsPerSecond: Int64?, uploadBitsPerSecond: Int64?, windowMs: Int?) {
            self.downloadBitsPerSecond = downloadBitsPerSecond
            self.uploadBitsPerSecond = uploadBitsPerSecond
            self.windowMs = windowMs
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(downloadBitsPerSecond, forKey: .downloadBitsPerSecond)
            try container.encode(uploadBitsPerSecond, forKey: .uploadBitsPerSecond)
            try container.encode(windowMs, forKey: .windowMs)
        }
    }

    public struct SpeedTest: Codable, Sendable, Equatable {
        /// `idle`, `running`, `stopping` (a stopped test's process is still exiting) or `finishing` (the last test
        /// timed out and its process, which outlived SIGKILL, is still exiting). In both of the last two the previous
        /// test's process holds the slot: a request that would start a test is `busy` until it's gone. Extensible.
        public var state: String
        /// The last test that finished, from this launch or an earlier one; null before the first.
        public var last: SpeedTestResult?
        /// Only while one runs: its figures so far.
        public var progress: SpeedTestProgress?

        public init(state: String, last: SpeedTestResult?, progress: SpeedTestProgress?) {
            self.state = state
            self.last = last
            self.progress = progress
        }

        public init(_ snapshot: SpeedTestCoordinator.Snapshot) {
            let state =
                snapshot.isRunning
                ? "running" : snapshot.stopping ? "stopping" : snapshot.finishing ? "finishing" : "idle"
            self.init(state: state, last: snapshot.last, progress: snapshot.progress)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(state, forKey: .state)
            try container.encode(last, forKey: .last)
            try container.encodeIfPresent(progress, forKey: .progress)
        }
    }
}

/// Reads the throughput on demand for `whole net`, the way `SystemStatsSampler` reads CPU load: the interface counters,
/// a window (`window`, 500 ms) without blocking a thread, then the counters again. Independent of the sampling clock:
/// no timer, no state between requests. The counters' read goes through a `BlockingReader` on its own queue.
public final class NetworkStatsSampler: Sendable {
    public struct Calls: Sendable {
        public var counters: @Sendable () -> [InterfaceCounters]?
        /// Waits out the window. Must not block a thread.
        public var sleep: @Sendable (Duration) async -> Void

        public init(
            counters: @escaping @Sendable () -> [InterfaceCounters]?,
            sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        ) {
            self.counters = counters
            self.sleep = sleep
        }

        public static let live = Calls(counters: ThroughputSensor.Calls.live.read)
    }

    public static let defaultWindow: Duration = .milliseconds(500)

    private let calls: Calls
    private let window: Duration
    private let counters: BlockingReader<[InterfaceCounters]>

    public init(calls: Calls = .live, window: Duration = defaultWindow, readTimeout: Duration = .seconds(1)) {
        self.calls = calls
        self.window = window
        counters = BlockingReader(
            on: DispatchQueue(label: "dev.whole.stats.network"), timeout: readTimeout, calls.counters)
    }

    /// The throughput over a window measured now.
    public func sample() async -> NetworkStatus.Throughput {
        let unknown = NetworkStatus.Throughput(downloadBitsPerSecond: nil, uploadBitsPerSecond: nil, windowMs: nil)
        let clock = ContinuousClock()
        guard let first = await counters.value() else { return unknown }
        let start = clock.now
        await calls.sleep(window)
        guard !Task.isCancelled, let second = await counters.value() else { return unknown }
        let span = start.duration(to: clock.now)
        func byName(_ list: [InterfaceCounters]) -> [String: InterfaceCounters] {
            Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        }
        guard let rate = ThroughputSensor.rate(from: byName(first), to: byName(second), over: span) else {
            return unknown
        }
        func bits(_ value: Double?) -> Int64? { value.flatMap { Int64(exactly: $0.rounded()) } }
        let download = bits(rate.download)
        let upload = bits(rate.upload)
        return NetworkStatus.Throughput(
            downloadBitsPerSecond: download, uploadBitsPerSecond: upload,
            windowMs: download == nil && upload == nil ? nil : Int(span / .milliseconds(1)))
    }
}

/// Answers `net.status` (`whole net`) and `net.speedtest` (`whole net speedtest`) over IPC. Read-only: no paths, no
/// process names. A speed test is a long request: it reports `progress` frames and asks the CLI for no deadline; it
/// ends with the test (which has its own, `NetworkQualityTool.deadline`), or when its client goes away, which stops a
/// test that client started (`SpeedTestCoordinator`). Requests are bounded: `speed-test-busy` past
/// `SpeedTestCoordinator.maxWaiters` waiting, `speed-test-cooldown` within `SpeedTestCoordinator.cooldown` of the last
/// test a request started.
public struct NetworkService: IPCHandler {
    public static let statusMethod = "net.status"
    public static let speedTestMethod = "net.speedtest"

    private let sampler: NetworkStatsSampler
    private let speedTest: SpeedTestCoordinator

    public init(sampler: NetworkStatsSampler, speedTest: SpeedTestCoordinator) {
        self.sampler = sampler
        self.speedTest = speedTest
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        await respond(to: method, params: params, progress: .ignored)
    }

    public func respond(to method: String, params: JSONValue, progress: IPCProgress) async -> IPCReply {
        switch method {
        case Self.statusMethod:
            let throughput = await sampler.sample()
            let status = NetworkStatus(
                sampledAt: Date(), throughput: throughput, speedTest: .init(await speedTest.current))
            return Self.reply(status)
        case Self.speedTestMethod:
            do throws(SpeedTestFailure) {
                let result = try await speedTest.run { update in
                    if let data = try? WholeJSON.value(of: update) { progress.report(data) }
                }
                return Self.reply(result)
            } catch {
                return .failure(Self.error(for: error))
            }
        default:
            return .unsupported(method)
        }
    }

    private static func reply(_ value: some Encodable) -> IPCReply {
        do {
            return .data(try WholeJSON.value(of: value))
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the network status: \(error)"))
        }
    }

    static func error(for failure: SpeedTestFailure) -> WholeError {
        switch failure {
        case .stopped:
            return WholeError(.speedTestFailed, "The speed test was stopped.", hint: "Run it again.")
        case .failed(let reason):
            // A fixed message per reason: nothing the child printed (a path, a host) ever crosses IPC.
            return WholeError(
                .speedTestFailed, "The speed test couldn’t finish: \(reason.message)",
                hint: "Check that the Mac is online, then run it again.")
        case .busy:
            return WholeError(
                .speedTestBusy, "Too many requests are waiting on the speed test, or the last one is still stopping.",
                hint: "Wait for the running test, or check `whole net` for its result.")
        case .coolingDown(let seconds):
            return WholeError(
                .speedTestCooldown, "A speed test ran less than a minute ago.",
                hint: "Try again in \(seconds) s, or read its result with `whole net`.")
        }
    }
}
