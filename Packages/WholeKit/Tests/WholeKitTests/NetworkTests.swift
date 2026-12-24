import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

/// Interface counters handed out in order, one list per read.
private final class CounterScript: Sendable {
    private let reads: Mutex<[[InterfaceCounters]?]>

    init(_ reads: [[InterfaceCounters]?]) { self.reads = Mutex(reads) }

    var calls: ThroughputSensor.Calls {
        ThroughputSensor.Calls { self.reads.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
    }
}

private func en0(_ received: UInt64, _ sent: UInt64) -> InterfaceCounters {
    InterfaceCounters(name: "en0", received: received, sent: sent)
}

@Suite struct ThroughputSensorTests {
    @Test func theFirstReadIsTheBaselineThenARateInBitsPerSecond() {
        let script = CounterScript([[en0(1000, 500)], [en0(3000, 1500)]])
        var sensor = ThroughputSensor(calls: script.calls)
        let start = ContinuousClock.now
        #expect(sensor.sample(now: start) == nil)
        // 2,000 bytes in and 1,000 out over 2 s: 8,000 and 4,000 bits per second.
        #expect(sensor.sample(now: start + .seconds(2)) == NetworkRate(download: 8000, upload: 4000))
    }

    @Test func interfacesAddUpAndOnlyThoseInBothReadsCount() {
        let old = ["en0": en0(100, 100), "en1": InterfaceCounters(name: "en1", received: 0, sent: 0)]
        let new = [
            "en0": en0(200, 300), "en1": InterfaceCounters(name: "en1", received: 50, sent: 0),
            "en5": InterfaceCounters(name: "en5", received: 1_000_000, sent: 1_000_000),
        ]
        let rate = ThroughputSensor.rate(from: old, to: new, over: .seconds(1))
        #expect(rate == NetworkRate(download: 150 * 8, upload: 200 * 8))
    }

    @Test func aCounterThatWentBackwardsAddsNothing() {
        let rate = ThroughputSensor.rate(from: ["en0": en0(5000, 100)], to: ["en0": en0(10, 300)], over: .seconds(1))
        // The only download counter reset: nothing to compare, so unknown, not 0.
        #expect(rate == NetworkRate(download: nil, upload: 1600))
        // Another interface still counts for that direction.
        let both = ThroughputSensor.rate(
            from: ["en0": en0(5000, 100), "en1": InterfaceCounters(name: "en1", received: 0, sent: 0)],
            to: ["en0": en0(10, 300), "en1": InterfaceCounters(name: "en1", received: 0, sent: 0)], over: .seconds(1))
        #expect(both == NetworkRate(download: 0, upload: 1600))
    }

    @Test func interfaceSetsWithNothingInCommonAreUnknownNotZero() {
        let rate = ThroughputSensor.rate(
            from: ["en0": en0(100, 100)], to: ["en7": InterfaceCounters(name: "en7", received: 900, sent: 900)],
            over: .seconds(1))
        #expect(rate == NetworkRate(download: nil, upload: nil))
        #expect(ThroughputSensor.rate(from: [:], to: [:], over: .seconds(1)) == NetworkRate(download: nil, upload: nil))
        // Two interfaces whose sum passes 64 bits saturate instead of trapping.
        let huge = ThroughputSensor.rate(
            from: [
                "a": InterfaceCounters(name: "a", received: 0, sent: 0),
                "b": InterfaceCounters(name: "b", received: 0, sent: 0),
            ],
            to: [
                "a": InterfaceCounters(name: "a", received: .max, sent: 0),
                "b": InterfaceCounters(name: "b", received: .max, sent: 0),
            ], over: .seconds(1))
        #expect(huge?.download == Double(UInt64.max) * 8)
    }

    @Test func aLongSpanStartsOverAndAFailedReadDropsTheBaseline() {
        let script = CounterScript([[en0(0, 0)], [en0(10, 10)], nil, [en0(20, 20)], [en0(30, 30)]])
        var sensor = ThroughputSensor(calls: script.calls)
        let start = ContinuousClock.now
        #expect(sensor.sample(now: start) == nil)
        // Past `maxSpan` (a pause, sleep): no rate averaged over it.
        #expect(sensor.sample(now: start + ThroughputSensor.maxSpan + .seconds(1)) == nil)
        #expect(sensor.sample(now: start + .seconds(40)) == nil)  // Unreadable.
        #expect(sensor.sample(now: start + .seconds(41)) == nil)  // A new baseline.
        #expect(sensor.sample(now: start + .seconds(42)) == NetworkRate(download: 80, upload: 80))
    }

    @Test func countsPhysicalInterfacesOnly() {
        let up = IFF_UP
        #expect(ThroughputSensor.counts(type: UInt8(IFT_ETHER), flags: up))
        #expect(ThroughputSensor.counts(type: UInt8(IFT_CELLULAR), flags: up))
        #expect(!ThroughputSensor.counts(type: UInt8(IFT_ETHER), flags: 0))  // Down.
        #expect(!ThroughputSensor.counts(type: UInt8(IFT_LOOP), flags: up | IFF_LOOPBACK))
        #expect(!ThroughputSensor.counts(type: UInt8(IFT_ETHER), flags: up | IFF_POINTOPOINT))
        #expect(!ThroughputSensor.counts(type: UInt8(IFT_BRIDGE), flags: up))
        #expect(!ThroughputSensor.counts(type: UInt8(IFT_OTHER), flags: up | IFF_POINTOPOINT))  // utun.
    }

    @Test func theLiveReadNeverListsLoopback() {
        let interfaces = ThroughputSensor.Calls.live.read() ?? []
        #expect(!interfaces.contains { $0.name.hasPrefix("lo") })
        #expect(!interfaces.contains { $0.name.hasPrefix("utun") })
    }
}

@Suite struct NetworkFormatTests {
    @Test func ratesInDecimalBits() {
        #expect(NetworkFormat.rate(0) == "0 Kbps")
        #expect(NetworkFormat.rate(320_400) == "320 Kbps")
        #expect(NetworkFormat.rate(120) == "<1 Kbps")
        #expect(NetworkFormat.rate(999_600) == "1.0 Mbps")
        #expect(NetworkFormat.rate(27_639_000) == "27.6 Mbps")
        #expect(NetworkFormat.rate(99_960_000) == "100 Mbps")
        #expect(NetworkFormat.rate(233_261_504) == "233 Mbps")
        #expect(NetworkFormat.rate(1_254_000_000) == "1.25 Gbps")
        #expect(NetworkFormat.rate(nil) == "—")
        #expect(NetworkFormat.rate(-1) == "—")
        #expect(NetworkFormat.rate(.nan) == "—")
        #expect(NetworkFormat.rateParts(233_261_504)! == ("233", "Mbps"))
    }

    @Test func latency() {
        #expect(NetworkFormat.milliseconds(26.635) == "27 ms")
        #expect(NetworkFormat.milliseconds(nil) == "—")
    }

    @Test func theGaugesMarksAreEquallySpaced() {
        #expect(NetworkFormat.gaugeShare(nil) == nil)
        #expect(NetworkFormat.gaugeShare(.nan) == nil)
        #expect(NetworkFormat.gaugeShare(0) == 0)
        // Each mark (0, 5, 10, 50, 100, 250, 500, 750, 1000 Mbps) is the next eighth of the arc.
        for (index, mark) in NetworkFormat.gaugeStops.enumerated() where mark > 0 {
            #expect(NetworkFormat.gaugeShare(mark * 1e6) == Double(index) / 8, "\(mark)")
        }
        // Linear within a step: 75 Mbps is halfway from 50 to 100.
        #expect(NetworkFormat.gaugeShare(75e6) == 3.5 / 8)
        #expect(NetworkFormat.gaugeShare(2.5e6) == 0.5 / 8)
        #expect(NetworkFormat.gaugeShare(375e6) == 5.5 / 8)
        // Clamped at a gigabit.
        #expect(NetworkFormat.gaugeShare(5e9) == 1)
        #expect(NetworkFormat.gaugeShare(.infinity) == nil)
        // A slow line still lights a tick.
        #expect(MonitorGauge.litTicks(NetworkFormat.gaugeShare(1e3)) == 1)
        // Faster is never lower.
        let rates = stride(from: 0.0, through: 2e9, by: 1e6).compactMap { NetworkFormat.gaugeShare($0) }
        #expect(zip(rates, rates.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func chartCeilingsAreRoundSteps() {
        #expect(NetworkFormat.chartCeiling(nil) == 1e6)
        #expect(NetworkFormat.chartCeiling(20_000) == 1e6)
        #expect(NetworkFormat.chartCeiling(1.3e6) == 2e6)
        #expect(NetworkFormat.chartCeiling(3e6) == 5e6)
        #expect(NetworkFormat.chartCeiling(5e6) == 5e6)
        #expect(NetworkFormat.chartCeiling(7.2e7) == 1e8)
        #expect(NetworkFormat.chartCeiling(.infinity) == 1e6)
    }
}

/// `networkQuality -c`'s report, trimmed from a real run on macOS 27.2.
private let report = Data(
    """
    {
      "base_rtt" : 28.621000289916992,
      "dl_flows" : 5,
      "dl_throughput" : 233261504,
      "il_h2_req_resp" : [21.0, 20.5],
      "interface_name" : "en0",
      "other" : {"interface-type" : {"wifi" : 185}},
      "responsiveness" : null,
      "start_date" : "2026-11-27 20:09:15.780",
      "ul_throughput" : 330833760
    }
    """.utf8)

@Suite struct SpeedTestParsingTests {
    @Test func readsTheReport() throws {
        let testedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let result = try #require(SpeedTestResult(report: report, testedAt: testedAt, duration: .milliseconds(12_276)))
        #expect(
            result
                == SpeedTestResult(
                    testedAt: testedAt, durationMs: 12_276, downloadBitsPerSecond: 233_261_504,
                    uploadBitsPerSecond: 330_833_760, idleLatencyMs: 28.6, interface: "en0"))
    }

    @Test func aReportWithoutThroughputIsNoResult() {
        let empty = Data(#"{"base_rtt": 20, "error_code": -1009}"#.utf8)
        #expect(SpeedTestResult(report: empty, testedAt: Date(), duration: .seconds(1)) == nil)
        #expect(SpeedTestResult(report: Data("not json".utf8), testedAt: Date(), duration: .seconds(1)) == nil)
    }

    @Test func encodesEveryFieldWithNulls() throws {
        let result = SpeedTestResult(
            testedAt: Date(timeIntervalSince1970: 1_800_000_000), durationMs: 1, downloadBitsPerSecond: 5,
            uploadBitsPerSecond: nil, idleLatencyMs: nil, interface: nil)
        let json = String(decoding: try WholeJSON.makeEncoder().encode(result), as: UTF8.self)
        #expect(
            json
                == #"{"downloadBitsPerSecond":5,"durationMs":1,"idleLatencyMs":null,"interface":null,"#
                + #""testedAt":"2027-01-15T08:00:00Z","uploadBitsPerSecond":null}"#)
        #expect(try WholeJSON.makeDecoder().decode(SpeedTestResult.self, from: Data(json.utf8)) == result)
    }

    @Test func readsTheLiveLine() {
        // `networkQuality -s` on macOS 27.2: the download first, the uplink at 0 meanwhile.
        let downloading = "\u{1B}[2K\rDownlink: 88.582 Mbps, 333 RPM - Uplink: 0.000 Mbps, 0 RPM"
        #expect(
            SpeedTestProgress(line: downloading)
                == SpeedTestProgress(phase: .download, downloadBitsPerSecond: 88_582_000, uploadBitsPerSecond: nil))
        // Then the downlink keeps its figure and the uplink climbs.
        #expect(
            SpeedTestProgress(line: "Downlink: 88.582 Mbps, 333 RPM - Uplink: 79.374 Mbps, 0 RPM")
                == SpeedTestProgress(
                    phase: .upload, downloadBitsPerSecond: 88_582_000, uploadBitsPerSecond: 79_374_000))
        #expect(
            SpeedTestProgress(line: "Downlink: 1.2 Gbps, 0 RPM - Uplink: 900 Kbps, 0 RPM")
                == SpeedTestProgress(
                    phase: .upload, downloadBitsPerSecond: 1_200_000_000, uploadBitsPerSecond: 900_000))
        #expect(SpeedTestProgress(line: downloading)?.currentBitsPerSecond == 88_582_000)
        #expect(SpeedTestProgress.starting.currentBitsPerSecond == nil)
    }

    @Test func phasesOnlyMoveOn() {
        let downloading = SpeedTestProgress(phase: .download, downloadBitsPerSecond: 50_000_000)
        let uploading = SpeedTestProgress(
            phase: .upload, downloadBitsPerSecond: 88_000_000, uploadBitsPerSecond: 10_000_000)
        #expect(downloading.following(nil) == downloading)
        #expect(downloading.following(.starting) == downloading)
        // The upload phase starts when the uplink moves, the download's figure kept.
        #expect(uploading.following(downloading) == uploading)
        // A line that reads the uplink at 0 again is still the upload, with the figures it had.
        let idleLine = SpeedTestProgress(phase: .download, downloadBitsPerSecond: 88_000_000)
        #expect(idleLine.following(uploading) == uploading)
        #expect(SpeedTestProgress.starting.following(uploading) == uploading)
        // A line without a download figure keeps the last one.
        let noDownload = SpeedTestProgress(phase: .upload, uploadBitsPerSecond: 20_000_000)
        #expect(
            noDownload.following(uploading)
                == SpeedTestProgress(phase: .upload, downloadBitsPerSecond: 88_000_000, uploadBitsPerSecond: 20_000_000)
        )
        #expect(SpeedTestProgress.Phase.starting < .download && SpeedTestProgress.Phase.download < .upload)
    }

    @Test func nothingMovedYetIsStarting() {
        #expect(SpeedTestProgress(line: "Downlink: 0.000 Mbps, 0 RPM - Uplink: 0.000 Mbps, 0 RPM") == .starting)
    }

    @Test func otherLinesAreNotProgress() {
        for line in [
            "==== SUMMARY ====", "Uplink capacity: 60.071 Mbps", "Downlink: fast, 1 RPM - Uplink: 1 Mbps, 1 RPM",
            "Downlink: 1 Tbps, 1 RPM - Uplink: 1 Mbps, 1 RPM", "", "Downlink: 1 Mbps, 1 RPM",
        ] {
            #expect(SpeedTestProgress(line: line) == nil, "\(line)")
        }
    }

    @Test func progressEncodesItsNulls() throws {
        let json = String(decoding: try WholeJSON.makeEncoder().encode(SpeedTestProgress.starting), as: UTF8.self)
        #expect(
            json
                == #"{"downloadBitsPerSecond":null,"phase":"starting","uploadBitsPerSecond":null}"#
        )
    }

    @Test func escapesAndControlsAreRemoved() {
        #expect(SpeedTestProgress.withoutEscapes("\u{1B}[2K\u{1B}[1;31mred\u{1B}[0m\u{7}") == "red")
    }
}

/// A fake `networkQuality`: each test it starts sends `progress`, then reports, fails, or runs until it's stopped. A
/// stopped test's process exits at once, or (`exitsOnStop: false`) only when the test calls `exit(_:with:)`, as a
/// slow child would: until then it counts as running (`alive`). `reply(_:with:)` answers without the process going,
/// as one that outlived SIGKILL; `release(_:)` then lets it go.
private final class FakeTool: Sendable {
    enum Ending: Sendable {
        case report(Data)
        case failure(SpeedTestFailure)
        /// Doesn't end on its own, until `hangBound` has passed: a test that loses track of it fails rather than
        /// hangs.
        case hang
    }

    /// How long a hanging test runs at most: far longer than any test waits on one.
    static let hangBound: Duration = .seconds(30)

    struct Process: Sendable {
        let progress: AsyncStream<SpeedTestProgress>.Continuation
        let outcome: OneShot<Result<Data, SpeedTestFailure>>
        let gone: OneShot<Bool>
    }

    let progress: [SpeedTestProgress]
    let ending: Ending
    let exitsOnStop: Bool
    let starts = Mutex(0)
    let stops = Mutex(0)
    /// Processes started and not exited, and the most at once.
    let alive = Mutex((now: 0, most: 0))
    /// Each test's process, in start order, while it runs.
    let running = Mutex<[Int: Process]>([:])

    init(progress: [SpeedTestProgress] = [], ending: Ending, exitsOnStop: Bool = true) {
        self.progress = progress
        self.ending = ending
        self.exitsOnStop = exitsOnStop
    }

    var isAnyRunning: Bool { alive.withLock { $0.now > 0 } }

    /// Ends test `index`'s process (0 for the first started) with `outcome`: gone, then the answer, as the real one.
    func exit(_ index: Int, with outcome: Result<Data, SpeedTestFailure>) {
        guard let process = running.withLock({ $0[index] }) else { return }
        process.progress.finish()
        release(index)
        process.outcome.set(outcome)
    }

    /// Answers test `index` with `outcome` while its process stays (`release(_:)` ends it).
    func reply(_ index: Int, with outcome: Result<Data, SpeedTestFailure>) {
        guard let process = running.withLock({ $0[index] }) else { return }
        process.progress.finish()
        process.outcome.set(outcome)
    }

    /// Test `index`'s process is gone.
    func release(_ index: Int) {
        guard let process = running.withLock({ $0.removeValue(forKey: index) }) else { return }
        alive.withLock { $0.now -= 1 }
        process.gone.set(true)
    }

    var tool: NetworkQualityTool {
        NetworkQualityTool {
            let index = self.starts.withLock { count in
                defer { count += 1 }
                return count
            }
            self.alive.withLock { alive in
                alive.now += 1
                alive.most = max(alive.most, alive.now)
            }
            let (stream, continuation) = AsyncStream.makeStream(
                of: SpeedTestProgress.self, bufferingPolicy: .bufferingNewest(1))
            let outcome = OneShot<Result<Data, SpeedTestFailure>>()
            let gone = OneShot<Bool>()
            self.running.withLock { $0[index] = Process(progress: continuation, outcome: outcome, gone: gone) }
            for figures in self.progress { continuation.yield(figures) }
            switch self.ending {
            case .report(let data): self.exit(index, with: .success(data))
            case .failure(let failure): self.exit(index, with: .failure(failure))
            case .hang:
                Task.detached {
                    try? await Task.sleep(for: FakeTool.hangBound)
                    self.exit(index, with: .failure(.failed(.exited(status: -1))))
                }
            }
            return NetworkQualityTool.Run(
                progress: stream, outcome: { await outcome.value() }, exit: { _ = await gone.value() },
                hasExited: { gone.isSet },
                stop: {
                    self.stops.withLock { $0 += 1 }
                    if self.exitsOnStop { self.exit(index, with: .failure(.stopped)) }
                })
        }
    }
}

private final class SavedResults: Sendable {
    let saved = Mutex<[SpeedTestResult]>([])
    let initial: SpeedTestResult?

    init(initial: SpeedTestResult? = nil) { self.initial = initial }

    var store: SpeedTestCoordinator.Store {
        .init(load: { self.initial }, save: { result in self.saved.withLock { $0.append(result) } })
    }
}

/// Waits (a bounded number of yields) until `condition` holds.
private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return false
}

@Suite struct SpeedTestCoordinatorTests {
    @Test func runsATestAndKeepsItsResult() async throws {
        let fake = FakeTool(
            progress: [SpeedTestProgress(line: "Downlink: 10.000 Mbps, 0 RPM - Uplink: 2.000 Mbps, 120 RPM")!],
            ending: .report(report))
        let saved = SavedResults()
        let coordinator = SpeedTestCoordinator(tool: fake.tool, store: saved.store)
        let seen = Mutex<[SpeedTestProgress]>([])
        let result = try await coordinator.run { progress in seen.withLock { $0.append(progress) } }
        #expect(result.downloadBitsPerSecond == 233_261_504)
        let snapshot = await coordinator.current
        #expect(snapshot == .init(progress: nil, last: result, failure: nil))
        #expect(saved.saved.withLock { $0 } == [result])
        #expect(seen.withLock { $0 }.contains { $0.phase == .upload && $0.uploadBitsPerSecond == 2_000_000 })
    }

    @Test func theLastResultComesFromTheStore() async {
        let last = SpeedTestResult(
            testedAt: Date(timeIntervalSince1970: 1), durationMs: 1, downloadBitsPerSecond: 1, uploadBitsPerSecond: 1,
            idleLatencyMs: 1, interface: "en0")
        let coordinator = SpeedTestCoordinator(
            tool: FakeTool(ending: .hang).tool, store: SavedResults(initial: last).store)
        #expect(await coordinator.current.last == last)
    }

    @Test func aFailureKeepsTheLastResult() async throws {
        let coordinator = SpeedTestCoordinator(tool: FakeTool(ending: .failure(.failed(.offline))).tool)
        await #expect(throws: SpeedTestFailure.failed(.offline)) { try await coordinator.run() }
        #expect(await coordinator.current == .init(progress: nil, last: nil, failure: .failed(.offline)))
        // A report with no throughput is a failure too.
        let empty = SpeedTestCoordinator(tool: FakeTool(ending: .report(Data("{}".utf8))).tool)
        await #expect(throws: SpeedTestFailure.self) { try await empty.run() }
    }

    @Test func oneTestAtATimeASecondCallJoinsIt() async throws {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        #expect(await coordinator.current.isRunning)
        // A joiner hears the test's progress so far as it joins, in the step that makes it a waiter: once it has, the
        // test can end without it starting another.
        let heard = Mutex(false)
        async let joined = coordinator.run { _ in heard.withLock { $0 = true } }
        #expect(await eventually { heard.withLock { $0 } })
        await coordinator.start()  // Already running: nothing new.
        fake.exit(0, with: .success(report))
        let result = try await joined
        #expect(result.uploadBitsPerSecond == 330_833_760)
        #expect(fake.starts.withLock { $0 } == 1)
        #expect(await coordinator.current.isRunning == false)
    }

    @Test func stopEndsTheTestForEveryoneWaiting() async {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        let waiting = Task { try await coordinator.run() }
        #expect(await eventually { fake.isAnyRunning })
        await coordinator.stop()
        await #expect(throws: SpeedTestFailure.stopped) { try await waiting.value }
        #expect(await eventually { fake.stops.withLock { $0 } == 1 })
        #expect(await coordinator.current.failure == .stopped)
        #expect(await coordinator.current.isRunning == false)
    }

    @Test func aStarterThatGoesAwayStopsItsTest() async {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        let client = Task { try await coordinator.run() }
        #expect(await eventually { fake.isAnyRunning })
        client.cancel()
        await #expect(throws: SpeedTestFailure.stopped) { try await client.value }
        #expect(await eventually { fake.stops.withLock { $0 } == 1 })
        #expect(await eventually { await coordinator.current.isRunning == false })
    }

    @Test func aJoinerThatGoesAwayLeavesTheTestRunning() async throws {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()  // The popover's.
        let client = Task { try await coordinator.run() }
        #expect(await eventually { fake.isAnyRunning })
        client.cancel()
        // Whether it was waiting yet or not, it only stops waiting: its caller left (the test would have stopped by
        // then, had it been the starter).
        await #expect(throws: SpeedTestFailure.stopped) { try await client.value }
        #expect(await coordinator.current.isRunning)
        #expect(fake.stops.withLock { $0 } == 0)
        await coordinator.stop()
    }

    @Test func updatesStartWithTheCurrentSnapshot() async {
        let coordinator = SpeedTestCoordinator(tool: FakeTool(ending: .report(report)).tool)
        var updates = await coordinator.updates().makeAsyncIterator()
        #expect(await updates.next() == .init())
        await coordinator.start()
        let next = await updates.next()
        #expect(next?.isRunning == true || next?.last != nil)
    }
}

@Suite struct NetworkAppsTests {
    private let snapshot = """
        ,bytes_in,bytes_out,
        launchd.1,0,0,
        Helium Helper (.24637,169333,389305,
        codex.40410,3259987,528617,
        2.1.332.43452,1663719,753853,
        """

    @Test func parsesPerProcessCounters() throws {
        let counters = try #require(NetworkAppsSensor.parse(snapshot))
        #expect(counters[24637] == .init(received: 169_333, sent: 389_305))
        #expect(counters[43452] == .init(received: 1_663_719, sent: 753_853))  // A name with dots: the last one counts.
        #expect(counters.count == 4)
    }

    @Test func groupsHelpersByTheirAppBusiestFirst() {
        let old: [pid_t: NetworkAppsSensor.Counters] = [
            1: .init(received: 0, sent: 0), 2: .init(received: 100, sent: 0), 3: .init(received: 0, sent: 0),
            4: .init(received: 500, sent: 500),
        ]
        let new: [pid_t: NetworkAppsSensor.Counters] = [
            1: .init(received: 1000, sent: 0), 2: .init(received: 600, sent: 0), 3: .init(received: 0, sent: 250),
            4: .init(received: 10, sent: 500), 5: .init(received: 9_999_999, sent: 0),
        ]
        let paths: [pid_t: String] = [
            1: "/Applications/Helium.app/Contents/Frameworks/Helium Helper.app/Contents/MacOS/Helium Helper",
            2: "/Applications/Helium.app/Contents/MacOS/Helium", 3: "/usr/bin/ssh", 4: "/usr/bin/curl",
            5: "/usr/bin/new",
        ]
        let apps = NetworkAppsSensor.usage(from: old, to: new, over: .seconds(2)) { paths[$0] }
        #expect(
            apps == [
                NetworkAppUsage(path: "/Applications/Helium.app", name: "Helium", download: 1500 * 8 / 2, upload: 0),
                NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 0, upload: 250 * 8 / 2),
            ])
    }

    @Test func keepsTheBusiestFew() {
        let old = Dictionary(
            uniqueKeysWithValues: (1...9).map { (pid_t($0), NetworkAppsSensor.Counters(received: 0, sent: 0)) })
        let new = Dictionary(
            uniqueKeysWithValues: (1...9).map { (pid_t($0), NetworkAppsSensor.Counters(received: UInt64($0), sent: 0)) }
        )
        let apps = NetworkAppsSensor.usage(from: old, to: new, over: .seconds(1)) { "/bin/tool\($0)" }
        #expect(apps.map(\.name) == ["tool9", "tool8", "tool7", "tool6", "tool5"])
    }

    @Test func ranksByTheDirectionAsked() {
        let old: [pid_t: NetworkAppsSensor.Counters] = [
            1: .init(received: 0, sent: 0), 2: .init(received: 0, sent: 0), 3: .init(received: 0, sent: 0),
        ]
        let new: [pid_t: NetworkAppsSensor.Counters] = [
            1: .init(received: 900, sent: 10), 2: .init(received: 100, sent: 500), 3: .init(received: 0, sent: 50),
        ]
        let path: (pid_t) -> String? = { "/bin/tool\($0)" }
        let down = NetworkAppsSensor.usage(from: old, to: new, over: .seconds(1), rankedBy: .download, path: path)
        #expect(down.map(\.name) == ["tool1", "tool2"])  // tool3 downloaded nothing.
        let up = NetworkAppsSensor.usage(from: old, to: new, over: .seconds(1), rankedBy: .upload, path: path)
        #expect(up.map(\.name) == ["tool2", "tool3", "tool1"])
        #expect(up.first?.rate(.upload) == 4000)
        let both = NetworkAppsSensor.usage(from: old, to: new, over: .seconds(1), path: path)
        #expect(both.map(\.name) == ["tool1", "tool2", "tool3"])
    }

    @Test func ownerIsTheOutermostApp() {
        #expect(
            NetworkAppsSensor.owner(of: "/Applications/Xcode.app/Contents/Developer/usr/bin/git") == (
                "/Applications/Xcode.app", "Xcode"
            ))
        #expect(NetworkAppsSensor.owner(of: "/opt/homebrew/bin/node") == ("/opt/homebrew/bin/node", "node"))
        #expect(NetworkAppsSensor.owner(of: "/Users/me/.app/tool") == ("/Users/me/.app/tool", "tool"))
        let claude = "/Users/me/.local/share/claude/versions/2.1.332"
        #expect(NetworkAppsSensor.owner(of: claude) == (claude, "claude"))
        #expect(NetworkAppsSensor.owner(of: "/opt/x/1.0/bin/2.0") == ("/opt/x/1.0/bin/2.0", "x"))
    }

    @Test func readsAreDueAtOnceThenSoonThenEveryInterval() {
        let outputs = Mutex([",bytes_in,bytes_out,\nlaunchd.1,0,0,", ",bytes_in,bytes_out,\nlaunchd.1,10,0,"])
        var sensor = NetworkAppsSensor(
            calls: .init(snapshot: { outputs.withLock { $0.removeFirst() } }, executablePath: { _ in "/sbin/launchd" }))
        let start = ContinuousClock.now
        #expect(sensor.isDue(at: start))
        #expect(sensor.sample(now: start) == .baseline)
        #expect(!sensor.isDue(at: start + .milliseconds(500)))
        #expect(sensor.isDue(at: start + NetworkAppsSensor.firstInterval))
        guard case .apps(let first) = sensor.sample(now: start + .seconds(1)) else {
            Issue.record("expected apps")
            return
        }
        #expect(first.first?.download == 80)
        #expect(!sensor.isDue(at: start + .seconds(2)))
        #expect(sensor.isDue(at: start + .seconds(4)))
        sensor.reset()
        #expect(sensor.isDue(at: start + .seconds(2)))
    }

    @Test func aFailedReadIsTriedAgainOnlyAnIntervalLater() {
        // `nettop` timing out each time: without its own limit it would run on every 1 s tick, the baseline gone.
        let tries = Mutex(0)
        var sensor = NetworkAppsSensor(
            calls: .init(
                snapshot: {
                    tries.withLock { $0 += 1 }
                    return nil
                }, executablePath: { _ in nil }))
        let start = ContinuousClock.now
        #expect(sensor.sample(now: start) == .unavailable)
        #expect(!sensor.isDue(at: start + .seconds(1)))
        #expect(!sensor.isDue(at: start + .seconds(2)))
        #expect(sensor.isDue(at: start + NetworkAppsSensor.interval))
        #expect(sensor.sample(now: start + .seconds(3)) == .unavailable)
        #expect(!sensor.isDue(at: start + .seconds(4)))
        // A new session tries at once.
        sensor.reset()
        #expect(sensor.isDue(at: start + .seconds(4)))
        #expect(tries.withLock { $0 } == 2)
    }

    @Test func theSamplerRateLimitsAFailingNettop() {
        let tries = Mutex(0)
        let sampler = MonitorSampler(
            sensors: .init(
                temperatures: NoTemperatures(),
                apps: NetworkAppsSensor(
                    calls: .init(
                        snapshot: {
                            tries.withLock { $0 += 1 }
                            return nil
                        }, executablePath: { _ in nil }))))
        let start = ContinuousClock.now
        let request = MonitorRequest(metrics: [.network], detail: true, apps: true)
        for second in 0..<6 {
            let read = sampler.sample(request, now: start + .seconds(second))
            #expect(read.apps == (second % 3 == 0 ? .unavailable : nil), "\(second)")
        }
        #expect(tries.withLock { $0 } == 2)
    }
}

@Suite struct MonitorNetworkTests {
    private let idle = SamplingCadence(focused: .seconds(3), base: .seconds(3))
    private let focused = SamplingCadence(focused: .seconds(1), base: .seconds(3))

    @Test func throughputIsReadOnEveryTickWithItsHistory() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        let ticket = try #require(state.beginTick(at: start, cadence: idle) { 0.1 })
        #expect(ticket.request.metrics.contains(.network))
        #expect(!ticket.request.apps)
        let rate = NetworkRate(download: 8000, upload: 800)
        _ = state.finish(ticket, readings: MonitorReadings(temperatures: nil, network: rate, measuredAt: start))
        #expect(state.network == rate)
        #expect(state.downloadHistory.values == [8000])
        #expect(state.uploadHistory.values == [800])
    }

    @Test func theNetworkSectionFocusesTheNetwork() throws {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.network)
        let start = ContinuousClock.now
        let first = try #require(state.beginTick(at: start, cadence: focused) { 0.1 })
        #expect(first.request.metrics == Set(MonitorMetric.allCases))
        _ = state.finish(first, readings: MonitorReadings(temperatures: nil))
        let second = try #require(state.beginTick(at: start + .seconds(1), cadence: focused) { 0.1 })
        #expect(second.request.metrics == [.network])
    }

    @Test func appsAreReadOnlyWhileTheDrawerIsOpenAndGoToItsSession() throws {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.network)
        state.beginApps()
        let start = ContinuousClock.now
        let ticket = try #require(state.beginTick(at: start, cadence: focused) { 0.1 })
        #expect(ticket.request.apps)
        #expect(ticket.request.restartApps)  // A fresh baseline for the session.
        #expect(state.apps == .baseline)
        let apps = NetworkAppsReading.apps([NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 1, upload: 2)])
        _ = state.finish(ticket, readings: MonitorReadings(temperatures: nil, apps: apps))
        #expect(state.apps == apps)
        // A baseline read keeps the list.
        let next = try #require(state.beginTick(at: start + .seconds(1), cadence: focused) { 0.1 })
        #expect(!next.request.restartApps)
        _ = state.finish(next, readings: MonitorReadings(temperatures: nil, apps: .baseline))
        #expect(state.apps == apps)
        // A failed read replaces the ranking: an old one would pass for current.
        let failed = try #require(state.beginTick(at: start + .seconds(1.5), cadence: focused) { 0.1 })
        _ = state.finish(failed, readings: MonitorReadings(temperatures: nil, apps: .unavailable))
        #expect(state.apps == .unavailable)
        // And so does an empty one: no app moved data.
        let empty = try #require(state.beginTick(at: start + .seconds(1.8), cadence: focused) { 0.1 })
        _ = state.finish(empty, readings: MonitorReadings(temperatures: nil, apps: .apps([])))
        #expect(state.apps == .apps([]))
        let full = try #require(state.beginTick(at: start + .seconds(1.9), cadence: focused) { 0.1 })
        _ = state.finish(full, readings: MonitorReadings(temperatures: nil, apps: apps))

        // A read started before the drawer closed and opened again doesn't land in the new session.
        let stale = try #require(state.beginTick(at: start + .seconds(2), cadence: focused) { 0.1 })
        state.endApps()
        #expect(state.apps == nil)
        state.beginApps()
        let reread = state.finish(stale, readings: MonitorReadings(temperatures: nil, apps: apps))
        #expect(state.apps == .baseline)
        #expect(reread?.request.apps == true)  // The new session's own read starts,
        #expect(reread?.request.restartApps == true)  // from a baseline of its own.

        // Each chart's drawer ranks by its direction, a session of its own.
        if let reread { _ = state.finish(reread, readings: MonitorReadings(temperatures: nil)) }
        state.endApps()
        state.beginApps(.upload)
        let upload = try #require(state.beginTick(at: start + .seconds(3), cadence: focused) { 0.1 })
        #expect(upload.request.appsRanking == .upload)
        #expect(upload.request.restartApps)
        _ = state.finish(upload, readings: MonitorReadings(temperatures: nil, apps: apps))
        state.beginApps(.download)
        #expect(state.apps == .baseline)
        let download = try #require(state.beginTick(at: start + .seconds(4), cadence: focused) { 0.1 })
        #expect(download.request.appsRanking == .download)
        #expect(download.request.restartApps)
        _ = state.finish(download, readings: MonitorReadings(temperatures: nil))
        state.endApps()
        #expect(state.appsRanking == nil)

        // Leaving the Network section closes its drawer.
        state.beginTrend(.cpu)
        #expect(!state.showsApps)
        state.beginApps()
        state.endDetail()
        #expect(!state.showsApps)
    }

    @Test func aFailedAppsReadLandsEvenWhenTicksSupersededItsSamples() throws {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.network)
        state.beginApps(.download)
        let start = ContinuousClock.now
        let apps = NetworkAppsReading.apps([NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 1, upload: 2)])
        let first = try #require(state.beginTick(at: start, cadence: focused) { 0.1 })
        _ = state.finish(first, readings: MonitorReadings(temperatures: nil, apps: apps))
        #expect(state.apps == apps)
        // `nettop` stalls to its 2 s deadline: two 1 s ticks come meanwhile, so its chart samples are out of date.
        let stalled = try #require(state.beginTick(at: start + .seconds(1), cadence: focused) { 0.1 })
        #expect(state.beginTick(at: start + .seconds(2), cadence: focused) { 0.1 } == nil)
        #expect(state.beginTick(at: start + .seconds(3), cadence: focused) { 0.1 } == nil)
        let next = state.finish(stalled, readings: MonitorReadings(temperatures: nil, apps: .unavailable))
        // The failure still replaces the ranking: the old one would stay up as if current.
        #expect(state.apps == .unavailable)
        #expect(next != nil)  // The waiting tick's read starts.
        // A read that's out of date for another session still lands nowhere.
        let late = try #require(next)
        state.beginApps(.upload)
        #expect(state.beginTick(at: start + .seconds(4), cadence: focused) { 0.1 } == nil)
        #expect(state.beginTick(at: start + .seconds(5), cadence: focused) { 0.1 } == nil)
        _ = state.finish(late, readings: MonitorReadings(temperatures: nil, apps: apps))
        #expect(state.apps == .baseline)
    }

    @Test func resumingClearsTheRankingFromBeforeThePause() throws {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.network)
        state.beginApps(.download)
        let start = ContinuousClock.now
        let apps = NetworkAppsReading.apps([NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 1, upload: 2)])
        let first = try #require(state.beginTick(at: start, cadence: focused) { 0.1 })
        _ = state.finish(first, readings: MonitorReadings(temperatures: nil, apps: apps))
        #expect(state.apps == apps)
        state.paused(at: start + .seconds(1))
        state.resumed(at: start + .seconds(10))
        #expect(state.apps == .baseline)  // Finding them again, not the old ranking as if current.
        let resumed = try #require(state.beginTick(at: start + .seconds(10), cadence: focused) { 0.1 })
        #expect(resumed.request.apps && resumed.request.restartApps)
    }

    @Test func aStalledReadLeavesGapsInTheNetworkLines() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        let running = try #require(state.beginTick(at: start, cadence: idle) { 0.1 })
        _ = state.finish(running, readings: MonitorReadings(temperatures: nil, network: .init(download: 1, upload: 1)))
        let slow = try #require(state.beginTick(at: start + .seconds(3), cadence: idle) { 0.1 })
        #expect(state.beginTick(at: start + .seconds(6), cadence: idle) { 0.1 } == nil)
        // The 6 s tick is recorded alone.
        #expect(state.beginTick(at: start + .seconds(9), cadence: idle) { 0.1 } == nil)
        #expect(state.downloadHistory.values == [1, nil])
        _ = slow
    }

    @Test func aLongPauseStartsTheNetworkLinesOver() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        let ticket = try #require(state.beginTick(at: start, cadence: idle) { 0.1 })
        _ = state.finish(ticket, readings: MonitorReadings(temperatures: nil, network: .init(download: 1, upload: 1)))
        state.paused(at: start + .seconds(1))
        state.resumed(at: start + .seconds(2))
        #expect(state.uploadHistory.values == [1, nil])
        state.paused(at: start + .seconds(3))
        state.resumed(at: start + .seconds(400))
        #expect(state.uploadHistory.isEmpty)
    }

    @Test func theSamplerReadsTheNetworkAndAppsWhenAsked() {
        let script = CounterScript([[en0(0, 0)], [en0(1000, 0)]])
        let outputs = Mutex([",bytes_in,bytes_out,\nssh.7,0,0,", ",bytes_in,bytes_out,\nssh.7,100,0,"])
        let sampler = MonitorSampler(
            sensors: .init(
                temperatures: NoTemperatures(), network: ThroughputSensor(calls: script.calls),
                apps: NetworkAppsSensor(
                    calls: .init(
                        snapshot: { outputs.withLock { $0.isEmpty ? nil : $0.removeFirst() } },
                        executablePath: { _ in "/usr/bin/ssh" }))))
        let start = ContinuousClock.now
        let first = sampler.sample(MonitorRequest(metrics: [.network], detail: true, apps: true), now: start)
        #expect(first.network == nil)
        #expect(first.apps == .baseline)
        let second = sampler.sample(
            MonitorRequest(metrics: [.network], detail: true, apps: true), now: start + .seconds(1))
        #expect(second.network == NetworkRate(download: 8000, upload: 0))
        #expect(second.apps == .apps([NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 800, upload: 0)]))
        // Not due again a second later; and a request without apps forgets the baseline.
        let third = sampler.sample(MonitorRequest(metrics: [.cpu], detail: true, apps: true), now: start + .seconds(2))
        #expect(third.apps == nil)
        #expect(third.network == nil)
    }
}

private struct NoTemperatures: TemperatureSensing {
    func sample() -> Temperatures? { nil }
}

@Suite struct NetworkServiceTests {
    private func sampler(_ reads: [[InterfaceCounters]?]) -> NetworkStatsSampler {
        let script = CounterScript(reads)
        return NetworkStatsSampler(calls: .init(counters: script.calls.read, sleep: { _ in }))
    }

    @Test func statusMeasuresAWindowAndReportsTheLastTest() async throws {
        let coordinator = SpeedTestCoordinator(tool: FakeTool(ending: .report(report)).tool)
        _ = try await coordinator.run()
        let service = NetworkService(sampler: sampler([[en0(0, 0)], [en0(1_000_000, 0)]]), speedTest: coordinator)
        guard case .data(let data) = await service.respond(to: NetworkService.statusMethod, params: .object([:]))
        else {
            Issue.record("expected data")
            return
        }
        let status = try WholeJSON.decode(NetworkStatus.self, from: data)
        #expect(status.throughput.downloadBitsPerSecond ?? 0 > 0)
        #expect(status.throughput.uploadBitsPerSecond == 0)
        #expect(status.speedTest.state == "idle")
        #expect(status.speedTest.last?.downloadBitsPerSecond == 233_261_504)
        #expect(data["speedTest"]?["progress"] == nil)
    }

    @Test func unreadableCountersAreNulls() async throws {
        let service = NetworkService(
            sampler: sampler([nil]), speedTest: SpeedTestCoordinator(tool: FakeTool(ending: .hang).tool))
        guard case .data(let data) = await service.respond(to: NetworkService.statusMethod, params: .object([:]))
        else {
            Issue.record("expected data")
            return
        }
        #expect(data["throughput"]?["downloadBitsPerSecond"] == .null)
        #expect(data["throughput"]?["windowMs"] == .null)
        #expect(data["speedTest"]?["last"] == .null)
    }

    @Test func aSpeedTestReportsProgressThenItsResult() async throws {
        let fake = FakeTool(
            progress: [SpeedTestProgress(line: "Downlink: 5.000 Mbps, 0 RPM - Uplink: 1.000 Mbps, 0 RPM")!],
            ending: .report(report))
        let service = NetworkService(sampler: sampler([]), speedTest: SpeedTestCoordinator(tool: fake.tool))
        let frames = Mutex<[JSONValue]>([])
        let reply = await service.respond(
            to: NetworkService.speedTestMethod, params: .object([:]),
            progress: IPCProgress { frame in frames.withLock { $0.append(frame) } })
        guard case .data(let data) = reply else {
            Issue.record("expected data, got \(reply)")
            return
        }
        #expect(data["downloadBitsPerSecond"] == .int(233_261_504))
        #expect(frames.withLock { $0 }.contains { $0["downloadBitsPerSecond"] == .int(5_000_000) })
    }

    @Test func aFailedTestIsSpeedTestFailed() async {
        let service = NetworkService(
            sampler: sampler([]),
            speedTest: SpeedTestCoordinator(tool: FakeTool(ending: .failure(.failed(.offline))).tool))
        let reply = await service.respond(to: NetworkService.speedTestMethod, params: .object([:]))
        guard case .failure(let error) = reply else {
            Issue.record("expected a failure")
            return
        }
        #expect(error.code == .speedTestFailed)
        #expect(error.message == "The speed test couldn’t finish: The Mac isn’t connected to the internet.")
        #expect(NetworkService.error(for: .stopped).code == .speedTestFailed)
    }

    @Test func otherMethodsAreUnsupported() async {
        let service = NetworkService(
            sampler: sampler([]), speedTest: SpeedTestCoordinator(tool: FakeTool(ending: .hang).tool))
        #expect(await service.respond(to: "net.nope", params: .object([:])) == .unsupported("net.nope"))
    }
}

/// A clock tests move by hand.
private final class FakeClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(_ duration: Duration) { instant.withLock { $0 += duration } }
}

@Suite struct SpeedTestSlotTests {
    @Test func stopThenStartWaitsForASlowChildToExit() async throws {
        let measuring = SpeedTestProgress(phase: .download, downloadBitsPerSecond: 1)
        let fake = FakeTool(progress: [measuring], ending: .hang, exitsOnStop: false)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        #expect(await eventually { fake.isAnyRunning })
        await coordinator.stop()
        // Stopped for its callers, but its process hasn't exited: the slot stays taken.
        #expect(await coordinator.current == .init(progress: nil, last: nil, failure: .stopped, stopping: true))
        await coordinator.start()  // Right away, as a double click on Stop then Start would.
        #expect(await coordinator.current.progress == .starting)
        #expect(fake.starts.withLock { $0 } == 1)
        // A request can't start one meanwhile either, but joins the one asked for.
        let heard = Mutex(false)
        let joined = Task { try await coordinator.run { _ in heard.withLock { $0 = true } } }
        fake.exit(0, with: .failure(.stopped))
        // Gone: the new test starts, never alongside the old one.
        #expect(await eventually { fake.starts.withLock { $0 } == 2 })
        #expect(fake.alive.withLock { $0.most } == 1)
        // The request waits on it (it hears its figures), whether it joined before or after it started.
        #expect(await eventually { heard.withLock { $0 } })
        fake.exit(1, with: .success(report))
        #expect(try await joined.value.downloadBitsPerSecond == 233_261_504)
        #expect(await coordinator.current.stopping == false)
    }

    @Test func aRequestWhileATestStopsIsBusy() async throws {
        let fake = FakeTool(ending: .hang, exitsOnStop: false)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        await coordinator.stop()
        await #expect(throws: SpeedTestFailure.busy) { try await coordinator.run() }
        #expect(NetworkService.error(for: .busy).code == .speedTestBusy)
        fake.exit(0, with: .failure(.stopped))
        #expect(await eventually { await coordinator.current.stopping == false })
        #expect(fake.starts.withLock { $0 } == 1)
    }

    @Test func stoppingAPendingStartCancelsIt() async throws {
        let fake = FakeTool(ending: .hang, exitsOnStop: false)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        await coordinator.stop()
        await coordinator.start()
        await coordinator.stop()
        #expect(await coordinator.current.progress == nil)
        fake.exit(0, with: .failure(.stopped))
        #expect(await eventually { await coordinator.current.stopping == false })
        #expect(fake.starts.withLock { $0 } == 1)
    }

    @Test func aTestAnsweredBeforeItsProcessIsGoneKeepsTheSlotUntilItIs() async throws {
        // Its process outlived SIGKILL: its callers have their answer, but nothing starts until it's gone.
        let measuring = SpeedTestProgress(phase: .download, downloadBitsPerSecond: 1)
        let fake = FakeTool(progress: [measuring], ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        let client = Task { try await coordinator.run() }
        #expect(await eventually { fake.isAnyRunning })
        let timedOut = SpeedTestFailure.failed(.timedOut(seconds: 45))
        fake.reply(0, with: .failure(timedOut))
        await #expect(throws: timedOut) { try await client.value }
        // It says the process still holds the slot: not idle, as `whole net` would otherwise report.
        #expect(await coordinator.current == .init(progress: nil, last: nil, failure: timedOut, finishing: true))
        #expect(NetworkStatus.SpeedTest(await coordinator.current).state == "finishing")
        // A request now is turned down (no Start to join), and the popover's Start waits for the process.
        await #expect(throws: SpeedTestFailure.busy) { try await coordinator.run() }
        await coordinator.start()
        #expect(await coordinator.current.progress == .starting)
        let heard = Mutex(false)
        let joined = Task { try await coordinator.run { _ in heard.withLock { $0 = true } } }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fake.starts.withLock { $0 } == 1)
        fake.release(0)
        #expect(await eventually { fake.starts.withLock { $0 } == 2 })
        #expect(fake.alive.withLock { $0.most } == 1)
        #expect(await eventually { heard.withLock { $0 } })
        fake.exit(1, with: .success(report))
        #expect(try await joined.value.downloadBitsPerSecond == 233_261_504)
    }

    @Test func shutdownWaitsForAProcessThatOutlivedItsAnswer() async throws {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        #expect(await eventually { fake.isAnyRunning })
        fake.reply(0, with: .failure(.failed(.timedOut(seconds: 45))))
        #expect(await eventually { await coordinator.current.isRunning == false })
        let done = Mutex(false)
        let shutdown = Task {
            await coordinator.shutdown()
            done.withLock { $0 = true }
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!done.withLock { $0 })
        fake.release(0)
        await shutdown.value
        #expect(!fake.isAnyRunning)
    }

    @Test func shutdownStopsTheTestAndReturnsOnceItsProcessIsGone() async throws {
        let fake = FakeTool(ending: .hang, exitsOnStop: false)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        let done = Mutex(false)
        let shutdown = Task {
            await coordinator.shutdown()
            done.withLock { $0 = true }
        }
        #expect(await eventually { fake.stops.withLock { $0 } == 1 })
        #expect(!done.withLock { $0 })
        fake.exit(0, with: .failure(.stopped))
        await shutdown.value
        #expect(!fake.isAnyRunning)
        // Nothing starts after it.
        await coordinator.start()
        #expect(fake.starts.withLock { $0 } == 1)
        await #expect(throws: SpeedTestFailure.stopped) { try await coordinator.run() }
    }

    @Test func shutdownReturnsAtItsTimeoutWhenAProcessHangs() async {
        let fake = FakeTool(ending: .hang, exitsOnStop: false)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        #expect(await eventually { fake.isAnyRunning })
        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            await coordinator.shutdown(timeout: .milliseconds(80))
        }
        #expect(fake.stops.withLock { $0 } == 1)
        #expect(elapsed < .seconds(2))
        // Clean up the hanging fake run after shutdown returned on timeout.
        fake.exit(0, with: .failure(.stopped))
    }

    @Test func atMostMaxWaitersWaitOnATest() async throws {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool, maxWaiters: 2)
        await coordinator.start()
        let joined = Mutex(0)
        let first = Task { try await coordinator.run { _ in joined.withLock { $0 += 1 } } }
        let second = Task { try await coordinator.run { _ in joined.withLock { $0 += 1 } } }
        // Each joiner gets the current progress as it registers.
        #expect(await eventually { joined.withLock { $0 } == 2 })
        await #expect(throws: SpeedTestFailure.busy) { try await coordinator.run() }
        fake.exit(0, with: .success(report))
        _ = try await first.value
        _ = try await second.value
    }

    @Test func requestsWaitACooldownBetweenTheTestsTheyStart() async throws {
        let clock = FakeClock()
        let fake = FakeTool(ending: .report(report))
        let coordinator = SpeedTestCoordinator(tool: fake.tool, now: { clock.now })
        _ = try await coordinator.run()
        clock.advance(.seconds(15))
        await #expect(throws: SpeedTestFailure.coolingDown(seconds: 45)) { try await coordinator.run() }
        let error = NetworkService.error(for: .coolingDown(seconds: 45))
        #expect(error.code == .speedTestCooldown)
        #expect(error.hint?.contains("45 s") == true)
        // The popover's Start isn't limited, and doesn't move the cooldown: it counts from the last test a request
        // started, to the second.
        await coordinator.start()
        #expect(await eventually { await coordinator.current.isRunning == false })
        #expect(fake.starts.withLock { $0 } == 2)
        clock.advance(.seconds(44))
        await #expect(throws: SpeedTestFailure.coolingDown(seconds: 1)) { try await coordinator.run() }
        clock.advance(.seconds(1))  // 60 s exactly.
        _ = try await coordinator.run()
        #expect(fake.starts.withLock { $0 } == 3)
        // A stopped request-started test counts too.
        clock.advance(SpeedTestCoordinator.cooldown)
        let hanging = FakeTool(ending: .hang)
        let other = SpeedTestCoordinator(tool: hanging.tool, now: { clock.now })
        let client = Task { try await other.run() }
        #expect(await eventually { hanging.isAnyRunning })
        client.cancel()
        _ = try? await client.value
        // The slot is free once the stopped test's process is gone (`stopping` clears with it), not when the fake's
        // child is: waiting only for that raced the coordinator's own release and saw `busy`.
        #expect(
            await eventually {
                let snapshot = await other.current
                return !snapshot.isRunning && !snapshot.stopping
            })
        #expect(!hanging.isAnyRunning)
        await #expect(throws: SpeedTestFailure.coolingDown(seconds: 60)) { try await other.run() }
    }

    @Test func aMalformedReportIsAFailureNotACrash() async {
        for body in [
            #"{"dl_throughput": 1e300, "ul_throughput": -5}"#, #"{"dl_throughput": "fast"}"#, "[]",
            String(repeating: "{", count: 10_000),
        ] {
            let coordinator = SpeedTestCoordinator(tool: FakeTool(ending: .report(Data(body.utf8))).tool)
            await #expect(throws: SpeedTestFailure.failed(.noResult)) {
                try await coordinator.run()
            }
        }
    }
}

@Suite struct MalformedOutputTests {
    @Test func outOfRangeReportFiguresAreNullNeverATrap() throws {
        let body = #"""
            {"dl_throughput": 233261504, "ul_throughput": 1e300, "responsiveness": 1e300, "base_rtt": 1e300,
             "interface_name": ""}
            """#
        let result = try #require(
            SpeedTestResult(report: Data(body.utf8), testedAt: Date(), duration: .seconds(1)))
        #expect(result.downloadBitsPerSecond == 233_261_504)
        #expect(result.uploadBitsPerSecond == nil)
        #expect(result.idleLatencyMs == nil)
        #expect(result.interface == nil)
        let negative = Data(#"{"dl_throughput": 1, "responsiveness": -3, "base_rtt": -1}"#.utf8)
        let other = try #require(SpeedTestResult(report: negative, testedAt: Date(), duration: .seconds(1)))
        #expect(other.idleLatencyMs == nil)
        #expect(SpeedTestResult.rate(9.3e18) == nil)
    }

    @Test func outOfRangeLiveFiguresAreNotProgress() {
        for line in [
            "Downlink: 1e30 Mbps, 1 RPM - Uplink: 1 Mbps, 1 RPM",
            "Downlink: 1 Mbps, 99999999999999999999 RPM - Uplink: 1 Mbps, 1 RPM",
            "Downlink: 1 Mbps, 1000000000 RPM - Uplink: 1 Mbps, 1 RPM",
            "Downlink: nan Mbps, 1 RPM - Uplink: 1 Mbps, 1 RPM", "Downlink: -1 Mbps, 1 RPM - Uplink: 1 Mbps, 1 RPM",
        ] {
            #expect(SpeedTestProgress(line: line) == nil, "\(line)")
        }
    }

    @Test func terminalLinesAreBoundedAndSplitAtRedraws() {
        var lines = TerminalLines(limit: 64)
        var seen: [String] = []
        let progress = "Downlink: 1.000 Mbps, 0 RPM - Uplink: 1.000 Mbps, 0 RPM"
        // A line longer than the limit, with no end in sight, is dropped whole; what follows still reads.
        lines.feed(Array(repeating: UInt8(ascii: "x"), count: 100_000)) { seen.append($0) }
        lines.feed(Array("\r\u{1B}[2K\(progress)\rerror: offline\n  \n".utf8)) { seen.append($0) }
        lines.feed(Array("tail".utf8)) { seen.append($0) }
        lines.finish { seen.append($0) }
        #expect(seen == [progress, "error: offline", "tail"])
    }

    @Test func nettopOutputMustBeItsSnapshot() {
        let header = NetworkAppsSensor.header
        #expect(NetworkAppsSensor.parse("") == nil)
        #expect(NetworkAppsSensor.parse("launchd.1,0,0,") == nil)  // No header.
        #expect(NetworkAppsSensor.parse("\(header)\nlaunchd.1,0,0,\ngarbage line") == nil)
        #expect(NetworkAppsSensor.parse("\(header)\nlaunchd.1,-4,0,") == nil)
        #expect(NetworkAppsSensor.parse("\(header)\nlaunchd.1,0,0,extra,") == nil)
        #expect(NetworkAppsSensor.parse("\(header)\nlaunchd,0,0,") == nil)  // No pid.
        #expect(NetworkAppsSensor.parse("\(header)\n") == [:])  // Nothing with sockets open.
        let tooMany = (0...NetworkAppsSensor.rowLimit).map { "p.\($0 + 1),1,1," }.joined(separator: "\n")
        #expect(NetworkAppsSensor.parse("\(header)\n\(tooMany)") == nil)
        // `kernel_task.0` is skipped rather than failing the snapshot; negative pids still fail.
        #expect(
            NetworkAppsSensor.parse("\(header)\nkernel_task.0,100,200,\nlaunchd.1,5,6,")
                == [1: NetworkAppsSensor.Counters(received: 5, sent: 6)])
        #expect(NetworkAppsSensor.parse("\(header)\nbad.-1,1,2,") == nil)
        // Process names containing commas parse from the right without failing the snapshot.
        #expect(
            NetworkAppsSensor.parse("\(header)\nFoo, Inc.123,10,20,\nBar.baz,qux.42,1,2,\nEnd,.7,3,4,")
                == [
                    123: NetworkAppsSensor.Counters(received: 10, sent: 20),
                    42: NetworkAppsSensor.Counters(received: 1, sent: 2),
                    7: NetworkAppsSensor.Counters(received: 3, sent: 4),
                ])
    }

    @Test func duplicateNettopRowsAddUpCheckedNeverOverflow() {
        let header = NetworkAppsSensor.header
        #expect(
            NetworkAppsSensor.parse("\(header)\na.7,10,1,\na.7,5,2,")
                == [7: NetworkAppsSensor.Counters(received: 15, sent: 3)])
        let max = UInt64.max
        #expect(NetworkAppsSensor.parse("\(header)\na.7,\(max),0,\na.7,1,0,") == nil)
        #expect(NetworkAppsSensor.parse("\(header)\na.7,0,\(max),\na.7,0,\(max),") == nil)
    }

    @Test func aFailedOrMalformedReadIsUnavailableAndStartsOver() {
        let outputs = Mutex<[String?]>([
            "\(NetworkAppsSensor.header)\nssh.7,0,0,", nil, "\(NetworkAppsSensor.header)\nssh.7,100,0,",
            "not nettop", "\(NetworkAppsSensor.header)\nssh.7,200,0,", "\(NetworkAppsSensor.header)\nssh.7,300,0,",
        ])
        var sensor = NetworkAppsSensor(
            calls: .init(
                snapshot: { outputs.withLock { $0.removeFirst() } }, executablePath: { _ in "/usr/bin/ssh" }))
        let start = ContinuousClock.now
        #expect(sensor.sample(now: start) == .baseline)
        #expect(sensor.sample(now: start + .seconds(1)) == .unavailable)
        #expect(sensor.sample(now: start + .seconds(2)) == .baseline)  // Starts over.
        #expect(sensor.sample(now: start + .seconds(3)) == .unavailable)
        #expect(sensor.sample(now: start + .seconds(4)) == .baseline)
        #expect(
            sensor.sample(now: start + .seconds(5))
                == .apps([NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 800, upload: 0)]))
    }
}

@Suite struct NetworkResumeTests {
    @Test func resumingForgetsTheThroughputBaselineOnce() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        let idle = SamplingCadence(focused: .seconds(3), base: .seconds(3))
        let first = try #require(state.beginTick(at: start, cadence: idle) { 0.1 })
        #expect(!first.request.restartNetwork)
        _ = state.finish(first, readings: MonitorReadings(temperatures: nil))
        state.paused(at: start + .seconds(1))
        state.resumed(at: start + .seconds(5))
        let resumed = try #require(state.beginTick(at: start + .seconds(5), cadence: idle) { 0.1 })
        #expect(resumed.request.restartNetwork)
        _ = state.finish(resumed, readings: MonitorReadings(temperatures: nil))
        let next = try #require(state.beginTick(at: start + .seconds(8), cadence: idle) { 0.1 })
        #expect(!next.request.restartNetwork)
        // The popover opening keeps it: the charts go on without a gap.
        _ = state.finish(next, readings: MonitorReadings(temperatures: nil))
        state.beginDetail()
        let read = state.beginRead()
        let opening = try #require(read)
        #expect(opening.request.restart && !opening.request.restartNetwork)
    }

    @Test func theSamplerAfterAShortPauseGivesNoRateSpanningIt() {
        // 10 s paused with traffic meanwhile: without the restart the next read would average it over the pause.
        let script = CounterScript([[en0(0, 0)], [en0(1000, 0)], [en0(9_000_000, 0)], [en0(9_001_000, 0)]])
        let sampler = MonitorSampler(
            sensors: .init(temperatures: NoTemperatures(), network: ThroughputSensor(calls: script.calls)))
        let start = ContinuousClock.now
        _ = sampler.sample(MonitorRequest(metrics: [.network], detail: false), now: start)
        let before = sampler.sample(MonitorRequest(metrics: [.network], detail: false), now: start + .seconds(1))
        #expect(before.network == NetworkRate(download: 8000, upload: 0))
        let resumed = sampler.sample(
            MonitorRequest(metrics: [.network], detail: false, restartNetwork: true), now: start + .seconds(11))
        #expect(resumed.network == nil)  // A new baseline: the chart's gap, then no average across it.
        let after = sampler.sample(MonitorRequest(metrics: [.network], detail: false), now: start + .seconds(12))
        #expect(after.network == NetworkRate(download: 8000, upload: 0))
    }

    @Test func aNewNetworkSessionStartsTheAppsBaselineOver() {
        let outputs = Mutex([
            "\(NetworkAppsSensor.header)\nssh.7,0,0,", "\(NetworkAppsSensor.header)\nssh.7,5000000,0,",
            "\(NetworkAppsSensor.header)\nssh.7,5000100,0,",
        ])
        let sampler = MonitorSampler(
            sensors: .init(
                temperatures: NoTemperatures(),
                apps: NetworkAppsSensor(
                    calls: .init(
                        snapshot: { outputs.withLock { $0.removeFirst() } }, executablePath: { _ in "/usr/bin/ssh" }))))
        let start = ContinuousClock.now
        #expect(sampler.sample(MonitorRequest(metrics: [], detail: true, apps: true), now: start).apps == .baseline)
        // The section closed and showed again between two reads: its first read is a baseline again.
        let reopened = sampler.sample(
            MonitorRequest(metrics: [], detail: true, apps: true, restartApps: true), now: start + .seconds(5))
        #expect(reopened.apps == .baseline)
        let next = sampler.sample(MonitorRequest(metrics: [], detail: true, apps: true), now: start + .seconds(6))
        #expect(next.apps == .apps([NetworkAppUsage(path: "/usr/bin/ssh", name: "ssh", download: 800, upload: 0)]))
    }

    @Test func netStatusSaysNullWhenNothingCompares() async throws {
        let script = CounterScript([[en0(0, 0)], [InterfaceCounters(name: "en7", received: 10, sent: 10)]])
        let service = NetworkService(
            sampler: NetworkStatsSampler(calls: .init(counters: script.calls.read, sleep: { _ in })),
            speedTest: SpeedTestCoordinator(tool: FakeTool(ending: .hang).tool))
        guard case .data(let data) = await service.respond(to: NetworkService.statusMethod, params: .object([:]))
        else {
            Issue.record("expected data")
            return
        }
        #expect(data["throughput"]?["downloadBitsPerSecond"] == .null)
        #expect(data["throughput"]?["uploadBitsPerSecond"] == .null)
        #expect(data["throughput"]?["windowMs"] == .null)
    }

    @Test func aTimedOutTestWhoseProcessLingersIsFinishingUntilItsGoneThenIdle() async throws {
        // An earlier test finished: its figures stay `last` through the timed-out one, which has none.
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        #expect(await eventually { fake.isAnyRunning })
        fake.exit(0, with: .success(report))
        #expect(await eventually { await coordinator.current.last != nil && !fake.isAnyRunning })
        let earlier = await coordinator.current.last
        #expect(await coordinator.current.finishing == false)
        await coordinator.start()
        #expect(await eventually { fake.starts.withLock { $0 } == 2 })
        let timedOut = SpeedTestFailure.failed(.timedOut(seconds: 45))
        fake.reply(1, with: .failure(timedOut))
        #expect(await eventually { await coordinator.current.failure == timedOut })
        var snapshot = await coordinator.current
        #expect(snapshot.finishing && !snapshot.stopping && snapshot.isSlotHeld)
        #expect(snapshot.last == earlier)
        #expect(NetworkStatus.SpeedTest(snapshot).state == "finishing")
        await #expect(throws: SpeedTestFailure.busy) { try await coordinator.run() }
        fake.release(1)
        #expect(await eventually { await coordinator.current.finishing == false })
        snapshot = await coordinator.current
        #expect(!snapshot.isSlotHeld && snapshot.failure == timedOut && snapshot.last == earlier)
        #expect(NetworkStatus.SpeedTest(snapshot).state == "idle")
    }

    @Test func aTestThatEndsNormallyIsNeverFinishing() async throws {
        let fake = FakeTool(ending: .hang)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        let updates = await coordinator.updates()
        let seen = Task {
            var finishing = false
            for await snapshot in updates {
                finishing = finishing || snapshot.finishing
                if snapshot.last != nil { break }
            }
            return finishing
        }
        await coordinator.start()
        #expect(await eventually { fake.isAnyRunning })
        fake.exit(0, with: .success(report))
        #expect(await seen.value == false)
    }

    @Test func netStatusReportsAStoppingTest() async throws {
        let fake = FakeTool(ending: .hang, exitsOnStop: false)
        let coordinator = SpeedTestCoordinator(tool: fake.tool)
        await coordinator.start()
        await coordinator.stop()
        #expect(NetworkStatus.SpeedTest(await coordinator.current).state == "stopping")
        fake.exit(0, with: .failure(.stopped))
    }
}
