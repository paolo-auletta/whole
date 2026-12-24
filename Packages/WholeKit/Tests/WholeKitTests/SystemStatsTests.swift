import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

/// Two per-core readings: core 0 is 25 % busy, core 1 75 %, so all cores together are 50 %.
private let before = [
    CPUTicks(user: 0, system: 0, idle: 0, nice: 0), CPUTicks(user: 0, system: 0, idle: 0, nice: 0),
]
private let after = [
    CPUTicks(user: 20, system: 5, idle: 75, nice: 0), CPUTicks(user: 50, system: 20, idle: 25, nice: 5),
]

private let memory = MemoryUsage(
    totalBytes: 17_179_869_184, usedBytes: 9_000_000_000, appBytes: 5_000_000_000, wiredBytes: 2_500_000_000,
    compressedBytes: 1_500_000_000, cachedBytes: 6_000_000_000, pressure: .warning)
private let disk = DiskUsage(
    totalBytes: 494_384_795_648, availableBytes: 120_000_000_000, purgeableBytes: 12_000_000_000)

private func encoded(_ value: some Encodable) throws -> [String: Any] {
    try #require(jsonObject(String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self)))
}

@Suite struct SystemStatsShapeTests {
    @Test func everyValuePinned() async throws {
        let sampler = fakeStatsSampler(
            cores: [before, after], gpu: 0.034, memory: memory,
            temperatures: Temperatures(cpu: 48.24, gpu: 41.06, source: .smc), disk: disk)
        let object = try encoded(await sampler.sample())
        #expect(Set(object.keys) == ["sampledAt", "cpu", "gpu", "memory", "temperatures", "disk"])
        #expect(object["sampledAt"] is String)

        let cpu = try #require(object["cpu"] as? [String: Any])
        #expect(Set(cpu.keys) == ["usagePercent", "cores", "windowMs"])
        #expect(cpu["usagePercent"] as? Double == 50)
        let cores = try #require(cpu["cores"] as? [[String: Any]])
        #expect(cores.map { Set($0.keys) } == [["usagePercent"], ["usagePercent"]])
        #expect(cores.map { $0["usagePercent"] as? Double } == [25, 75])
        #expect(cpu["windowMs"] is Int)

        #expect(try #require(object["gpu"] as? [String: Any]).mapValues { $0 as? Double } == ["usagePercent": 3.4])

        let memoryObject = try #require(object["memory"] as? [String: Any])
        #expect(
            Set(memoryObject.keys)
                == [
                    "totalBytes", "usedBytes", "appBytes", "wiredBytes", "compressedBytes", "cachedBytes", "pressure",
                ])
        #expect(memoryObject["totalBytes"] as? Int == 17_179_869_184)
        #expect(memoryObject["usedBytes"] as? Int == 9_000_000_000)
        #expect(memoryObject["pressure"] as? String == "warning")

        let temperatures = try #require(object["temperatures"] as? [String: Any])
        #expect(Set(temperatures.keys) == ["cpuCelsius", "gpuCelsius", "hottestCelsius"])
        #expect(temperatures["cpuCelsius"] as? Double == 48.2)
        #expect(temperatures["gpuCelsius"] as? Double == 41.1)
        #expect(temperatures["hottestCelsius"] as? Double == 48.2)

        let diskObject = try #require(object["disk"] as? [String: Any])
        #expect(Set(diskObject.keys) == ["totalBytes", "availableBytes", "purgeableBytes"])
        #expect(diskObject["availableBytes"] as? Int == 120_000_000_000)
        #expect(diskObject["purgeableBytes"] as? Int == 12_000_000_000)
    }

    /// A Mac (or VM) where nothing can be read: every documented field is present and `null`, never omitted or zero.
    @Test func unreadableValuesAreNull() async throws {
        let object = try encoded(await fakeStatsSampler().sample())
        let cpu = try #require(object["cpu"] as? [String: Any])
        #expect(Set(cpu.keys) == ["usagePercent", "cores", "windowMs"])
        #expect(cpu.values.allSatisfy { $0 is NSNull })
        for (group, keys) in [
            ("gpu", ["usagePercent"]),
            (
                "memory",
                ["totalBytes", "usedBytes", "appBytes", "wiredBytes", "compressedBytes", "cachedBytes", "pressure"]
            ),
            ("temperatures", ["cpuCelsius", "gpuCelsius", "hottestCelsius"]),
            ("disk", ["totalBytes", "availableBytes", "purgeableBytes"]),
        ] {
            let values = try #require(object[group] as? [String: Any])
            #expect(Set(values.keys) == Set(keys), "\(group)")
            #expect(values.values.allSatisfy { $0 is NSNull }, "\(group)")
        }
    }

    @Test func partialReadingsKeepTheirNulls() async throws {
        let sampler = fakeStatsSampler(
            memory: MemoryUsage(
                totalBytes: 8, usedBytes: 4, appBytes: 1, wiredBytes: 1, compressedBytes: 2, cachedBytes: 0,
                pressure: nil),
            temperatures: Temperatures(cpu: nil, gpu: 52.04, source: .hid),
            disk: DiskUsage(totalBytes: 1000, availableBytes: 400, purgeableBytes: nil))
        let object = try encoded(await sampler.sample())
        let temperatures = try #require(object["temperatures"] as? [String: Any])
        #expect(temperatures["cpuCelsius"] is NSNull)
        #expect(temperatures["hottestCelsius"] as? Double == 52)
        #expect((object["disk"] as? [String: Any])?["purgeableBytes"] is NSNull)
        #expect((object["memory"] as? [String: Any])?["pressure"] is NSNull)
        #expect((object["memory"] as? [String: Any])?["usedBytes"] as? Int == 4)
    }

    @Test func decodingIsLenient() throws {
        let json = """
            {"sampledAt":"2026-11-25T10:00:00Z","cpu":{"usagePercent":12},"gpu":{},
             "memory":{"pressure":"dire","usedBytes":5},"temperatures":{"hottestCelsius":40},
             "disk":{"availableBytes":7},"addedLater":{"x":1}}
            """
        let stats = try WholeJSON.makeDecoder().decode(SystemStats.self, from: Data(json.utf8))
        #expect(stats.cpu.usagePercent == 12)
        #expect(stats.cpu.cores == nil)
        #expect(stats.memory.pressure == .unknown)
        #expect(stats.memory.totalBytes == nil)
        #expect(stats.temperatures.hottestCelsius == 40)
        #expect(stats.disk.availableBytes == 7)
    }

    @Test func hottestIsTheHigherGroup() {
        #expect(SystemStats.hottest(40, 50) == 50)
        #expect(SystemStats.hottest(nil, 50) == 50)
        #expect(SystemStats.hottest(40, nil) == 40)
        #expect(SystemStats.hottest(nil, nil) == nil)
    }
}

@Suite struct SystemStatsSamplerTests {
    @Test func totalLoadIsTheSumOfTheCores() {
        #expect(CPUTicks.totalLoad(from: before, to: after) == 0.5)
        #expect(CPUTicks.loads(from: before, to: after) == [0.25, 0.75])
    }

    @Test func totalLoadNeedsTheSameCoresAndSomeTicks() {
        #expect(CPUTicks.totalLoad(from: before, to: Array(after.prefix(1))) == nil)
        #expect(CPUTicks.totalLoad(from: before, to: before) == nil)
        #expect(CPUTicks.totalLoad(from: [], to: []) == nil)
    }

    /// A core with no ticks in the window is `null` on its own: the other cores and the total keep their values.
    @Test func aCoreWithNoTicksIsNullOnItsOwn() async {
        let stalled = [after[0], before[1]]
        let stats = await fakeStatsSampler(cores: [before, stalled]).sample()
        #expect(stats.cpu.usagePercent == 25)
        #expect(stats.cpu.cores == [.init(usagePercent: 25), .init(usagePercent: nil)])
        #expect(CPUTicks.loads(from: before, to: stalled) == nil)  // The Monitor's per-core sensor is unchanged.
    }

    @Test func aChangedCoreCountIsNull() async {
        let stats = await fakeStatsSampler(cores: [before, Array(after.prefix(1))]).sample()
        #expect(stats.cpu.usagePercent == nil)
        #expect(stats.cpu.cores == nil)
        #expect(stats.cpu.windowMs != nil)
    }

    @Test func countersWrapAcrossTheWindow() {
        let old = [CPUTicks(user: .max - 9, system: 0, idle: .max - 9, nice: 0)]
        let new = [CPUTicks(user: 10, system: 0, idle: 10, nice: 0)]
        #expect(CPUTicks.totalLoad(from: old, to: new) == 0.5)
    }

    @Test func waitsTheCPUWindowBetweenTwoReadings() async {
        let slept = Mutex<[Duration]>([])
        let reads = Mutex(0)
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: {
                    reads.withLock { $0 += 1 }
                    return before
                },
                gpu: { nil }, memory: { nil }, temperatures: { nil }, disk: { nil }, memoryPressure: { nil },
                diskCapacity: { nil }, sleep: { duration in slept.withLock { $0.append(duration) } }))
        _ = await sampler.sample()
        #expect(slept.withLock { $0 } == [SystemStatsSampler.defaultCPUWindow])
        #expect(reads.withLock { $0 } == 2)
        #expect(SystemStatsSampler.defaultCPUWindow == .milliseconds(500))
    }

    @Test func noWaitWhenTheFirstReadingFails() async {
        let slept = Mutex(0)
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: { nil }, gpu: { nil }, memory: { nil }, temperatures: { nil }, disk: { nil },
                memoryPressure: { nil }, diskCapacity: { nil }, sleep: { _ in slept.withLock { $0 += 1 } }))
        let stats = await sampler.sample()
        #expect(slept.withLock { $0 } == 0)
        #expect(stats.cpu.windowMs == nil)
    }

    /// The window and the blocking reads overlap: four reads of 300 ms each and a 300 ms window take about 300 ms,
    /// not 1.5 s.
    @Test func readsRunSideBySide() async throws {
        // A rendezvous, not a stopwatch: each read waits (up to 5 s) until all four have started, which happens only if
        // they run side by side. Read one after another, the first would wait out its 5 s alone. A wall-clock bound
        // failed on a loaded machine.
        let started = Mutex(0)
        let met = Mutex(0)
        let rendezvous: @Sendable () -> Void = {
            started.withLock { $0 += 1 }
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if started.withLock({ $0 }) == 4 {
                    met.withLock { $0 += 1 }
                    return
                }
                usleep(1000)
            }
        }
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: { before },
                gpu: {
                    rendezvous()
                    return 0.1
                },
                memory: {
                    rendezvous()
                    return memory
                },
                temperatures: {
                    rendezvous()
                    return Temperatures(cpu: 40, gpu: nil, source: .smc)
                },
                disk: {
                    rendezvous()
                    return disk
                }, memoryPressure: { nil }, diskCapacity: { nil }),
            cpuWindow: .milliseconds(300), readTimeout: .seconds(30))
        let stats = await sampler.sample()
        #expect(met.withLock { $0 } == 4)
        #expect(stats.gpu.usagePercent == 10)
        #expect(stats.disk.availableBytes == disk.availableBytes)
        #expect(try #require(stats.cpu.windowMs) >= 300)
    }

    /// A stalled read times out without holding up the rest of the reply. A stalled disk read (the purge estimate)
    /// keeps total and free space from the capacity read, with purgeable `null`.
    @Test func aStalledReadTimesOut() async {
        let released = Mutex(false)
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: { nil }, gpu: { 0.5 }, memory: { memory }, temperatures: { nil },
                disk: {
                    stall(until: released)
                    return disk
                }, memoryPressure: { .warning },
                diskCapacity: { VolumeCapacities(total: 100, available: 40, availableForImportantUsage: nil) },
                sleep: { _ in }),
            readTimeout: .milliseconds(100))
        let started = ContinuousClock.now
        let stats = await sampler.sample()
        released.withLock { $0 = true }
        #expect(ContinuousClock.now - started < .seconds(2))
        // The purge estimate stalled: total and free space still come from the capacity read.
        #expect(stats.disk == SystemStats.Disk(DiskUsage(totalBytes: 100, availableBytes: 40, purgeableBytes: nil)))
        #expect(stats.gpu.usagePercent == 50)
        #expect(stats.memory.pressure == .warning)
    }

    /// `sys stats` reads the pressure on its own too: a failed VM counter read nulls the byte counts, not the pressure.
    @Test func pressureSurvivesFailedVMCounters() async throws {
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: { nil }, gpu: { nil }, memory: { nil }, temperatures: { nil }, disk: { nil },
                memoryPressure: { .critical }, diskCapacity: { nil }, sleep: { _ in }))
        let stats = await sampler.sample()
        #expect(stats.memory.usedBytes == nil)
        #expect(stats.memory.pressure == .critical)
        let object = try encoded(stats.memory)
        #expect(object["pressure"] as? String == "critical")
        #expect(object["usedBytes"] is NSNull)
    }

    @Test func headlineHasNoCPUWindow() async {
        let slept = Mutex(0)
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: { before }, gpu: { nil }, memory: { memory },
                temperatures: { Temperatures(cpu: 61.04, gpu: 70.26, source: .smc) }, disk: { disk },
                memoryPressure: { .warning },
                diskCapacity: {
                    VolumeCapacities(
                        total: 494_384_795_648, available: 120_000_000_000, availableForImportantUsage: nil)
                },
                sleep: { _ in slept.withLock { $0 += 1 } }))
        let headline = await sampler.headline()
        #expect(slept.withLock { $0 } == 0)
        #expect(headline.memory.pressure == .warning)
        #expect(headline.temperatures.hottestCelsius == 70.3)
        #expect(headline.disk.availableBytes == 120_000_000_000)
        #expect(headline.disk.totalBytes == disk.totalBytes)
    }

    /// The headline reads pressure and free space on their own queues, so they survive the detail reads stalling (the
    /// purge estimate, the VM counters) while a `sys stats` request holds them open.
    @Test func headlineSurvivesStalledDetailReads() async {
        let released = Mutex(false)
        let detailStarted = Mutex(0)
        let stall: @Sendable () -> Void = {
            detailStarted.withLock { $0 += 1 }
            stall(until: released)
        }
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: { nil }, gpu: { nil },
                memory: {
                    stall()
                    return memory
                }, temperatures: { nil },
                disk: {
                    stall()
                    return disk
                }, memoryPressure: { .critical },
                diskCapacity: { VolumeCapacities(total: 100, available: 7, availableForImportantUsage: nil) },
                sleep: { _ in }),
            readTimeout: .seconds(2))
        defer { released.withLock { $0 = true } }
        async let stats = sampler.sample()
        // Both detail reads must be running (and stalled) before the headline is asked for.
        let bothStarted = await eventually(timeout: .seconds(1)) { detailStarted.withLock { $0 } >= 2 }
        let started = ContinuousClock.now
        let headline = await sampler.headline()
        let headlineTook = ContinuousClock.now - started
        released.withLock { $0 = true }
        _ = await stats
        #expect(bothStarted, "the stalled detail reads didn't start")
        #expect(headlineTook < .seconds(1), "the headline waited for the stalled detail reads")
        #expect(headline.memory.pressure == .critical)
        #expect(headline.disk.availableBytes == 7)
        #expect(headline.disk.totalBytes == 100)
    }

    /// A cancelled request skips the second CPU reading instead of taking it over a window too short to mean anything.
    @Test func aCancelledRequestTakesNoSecondCPUReading() async {
        let reads = Mutex(0)
        let sampler = SystemStatsSampler(
            calls: .init(
                readCores: {
                    reads.withLock { $0 += 1 }
                    return before
                }, gpu: { nil }, memory: { nil }, temperatures: { nil }, disk: { nil }, memoryPressure: { nil },
                diskCapacity: { nil }, sleep: { _ in withUnsafeCurrentTask { $0?.cancel() } }))
        // In its own task: the fake sleep cancels the task that samples, which mustn't be the test's.
        let stats = await Task { await sampler.sample() }.value
        #expect(reads.withLock { $0 } == 1)
        #expect(stats.cpu.usagePercent == nil && stats.cpu.windowMs == nil)
    }
}

@Suite struct StatusHeadlineTests {
    @Test func statusEncodesTheHeadlineWithNulls() async throws {
        let service = fakeStatusService(stats: fakeStatsSampler())
        guard case .data(let data) = await service.respond(to: StatusService.method, params: .null) else {
            Issue.record("expected data")
            return
        }
        let object = try encoded(data)
        #expect((object["memory"] as? [String: Any]).map { Set($0.keys) } == ["pressure"])
        #expect((object["memory"] as? [String: Any])?["pressure"] is NSNull)
        #expect((object["temperatures"] as? [String: Any]).map { Set($0.keys) } == ["hottestCelsius"])
        #expect((object["temperatures"] as? [String: Any])?["hottestCelsius"] is NSNull)
        #expect((object["disk"] as? [String: Any]).map { Set($0.keys) } == ["availableBytes", "totalBytes"])
        #expect((object["disk"] as? [String: Any])?["availableBytes"] is NSNull)
        #expect((object["disk"] as? [String: Any])?["totalBytes"] is NSNull)
    }

    @Test func statusEncodesTheHeadlineValues() async throws {
        let stats = fakeStatsSampler(
            memory: memory, temperatures: Temperatures(cpu: 48.2, gpu: 55.55, source: .smc), disk: disk)
        let snapshot = await fakeStatusService(stats: stats).snapshot()
        let object = try encoded(snapshot)
        #expect((object["memory"] as? [String: Any])?["pressure"] as? String == "warning")
        #expect((object["temperatures"] as? [String: Any])?["hottestCelsius"] as? Double == 55.6)
        #expect((object["disk"] as? [String: Any])?["availableBytes"] as? Int == 120_000_000_000)
    }

    /// A reply from an app that predates #11 still decodes, with no headline.
    @Test func anOlderAppsStatusStillDecodes() throws {
        let json = """
            {"app":{"flavor":"release","version":"0.1.0"},"cpu":{"sampledAt":null,"usagePercent":null},
             "permissions":{"fullDiskAccess":"granted"}}
            """
        let status = try WholeJSON.makeDecoder().decode(StatusSnapshot.self, from: Data(json.utf8))
        #expect(status.memory == nil)
        #expect(status.temperatures == nil)
        #expect(status.disk == nil)
    }

    @Test func unknownPressureDecodesAsUnknown() throws {
        let value = try WholeJSON.makeDecoder().decode(
            StatusSnapshot.Memory.self, from: Data(#"{"pressure":"x"}"#.utf8))
        #expect(value.pressure == .unknown)
    }
}

@Suite struct IPCRouterTests {
    private let router = IPCRouter([
        (StatusService.method, fakeStatusService()),
        (SystemStatsService.method, SystemStatsService(sampler: fakeStatsSampler())),
    ])

    @Test func routesBothMethods() async throws {
        #expect(router.methods == ["status", "sys.stats"])
        guard case .data(let status) = await router.respond(to: "status", params: .null),
            case .data(let stats) = await router.respond(to: "sys.stats", params: .null)
        else {
            Issue.record("expected data")
            return
        }
        #expect(try encoded(status)["permissions"] != nil)
        #expect(try encoded(stats)["temperatures"] != nil)
    }

    @Test func unknownMethodsAreUnsupported() async {
        guard case .failure(let error) = await router.respond(to: "clean", params: .null) else {
            Issue.record("expected an error")
            return
        }
        #expect(error.code == .unsupportedMethod)
    }

    @Test func statsServiceChecksItsMethod() async {
        let service = SystemStatsService(sampler: fakeStatsSampler())
        guard case .failure(let error) = await service.respond(to: "status", params: .null) else {
            Issue.record("expected an error")
            return
        }
        #expect(error.code == .unsupportedMethod)
    }

    /// Over a real socket, through the router the app registers.
    @Test func sysStatsRoundTrip() async throws {
        let temp = TempDir()
        let host = try startHost(temp.paths, handler: router)
        defer { host.stop() }
        let client = IPCClient(paths: temp.paths, flavor: .debug)
        guard case .success(let session) = await client.connect(until: .now + .seconds(2)),
            case .success(let data) = await session.request(
                SystemStatsService.method, params: .object([:]), until: .now + .seconds(2))
        else {
            Issue.record("no result")
            return
        }
        #expect(Set(try encoded(data).keys) == ["sampledAt", "cpu", "gpu", "memory", "temperatures", "disk"])
    }
}
