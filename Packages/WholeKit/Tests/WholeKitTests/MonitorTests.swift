import Synchronization
import Testing

@testable import WholeKit

@Suite struct MonitorFormatTests {
    @Test func menuBarTitleIsCPUAndTemperature() {
        #expect(MonitorFormat.menuBarTitle(cpu: 0.123, temperature: 54.4) == "12% · 54°")
        #expect(MonitorFormat.menuBarTitle(cpu: 1, temperature: 99.5) == "100% · 100°")
        #expect(MonitorFormat.menuBarTitle(cpu: 0, temperature: 10.6) == "0% · 11°")
    }

    @Test func missingValuesShowAsDash() {
        #expect(MonitorFormat.menuBarTitle(cpu: 0.5, temperature: nil) == "50% · —")
        #expect(MonitorFormat.menuBarTitle(cpu: nil, temperature: 40) == "— · 40°")
        #expect(MonitorFormat.menuBarTitle(cpu: .nan, temperature: .infinity) == "— · —")
    }

    @Test func percentIsClamped() {
        #expect(MonitorFormat.percent(-0.2) == "0%")
        #expect(MonitorFormat.percent(1.7) == "100%")
        #expect(MonitorFormat.percent(0.005) == "1%")
        #expect(MonitorFormat.percent(nil) == "—")
    }

    @Test func widestTitleIsAtLeastAsLongAsAnyTitle() {
        let longest = MonitorFormat.menuBarTitle(cpu: 1, temperature: 150)
        #expect(longest.count <= MonitorFormat.widestMenuBarTitle.count)
    }

    @Test func temperatureHasTheUnit() {
        #expect(MonitorFormat.temperature(48.6) == "49°C")
        #expect(MonitorFormat.temperature(nil) == "—")
    }

    @Test func memoryIsBinary() {
        #expect(MonitorFormat.memory(16 * 1_073_741_824) == "16.0 GB")
        #expect(MonitorFormat.memory(128 * 1_073_741_824) == "128 GB")
    }

    @Test func levels() {
        #expect(MonitorLevel(MemoryPressure?.none) == .normal)
        #expect(MonitorLevel(MemoryPressure.normal) == .normal)
        #expect(MonitorLevel(MemoryPressure.warning) == .warning)
        #expect(MonitorLevel(MemoryPressure.critical) == .critical)
        #expect(MonitorLevel(DiskUsage?.none) == .normal)
        #expect(MonitorLevel(DiskUsage(totalBytes: 100, availableBytes: 9, purgeableBytes: 50)) == .warning)
        #expect(MonitorLevel(DiskUsage(totalBytes: 100, availableBytes: 10, purgeableBytes: nil)) == .normal)
        #expect(MonitorLevel(DiskUsage(totalBytes: 0, availableBytes: 0, purgeableBytes: nil)) == .normal)
    }
}

@Suite struct MonitorHistoryTests {
    @Test func keepsTheNewestValuesOldestFirst() {
        var history = MonitorHistory(capacity: 3)
        #expect(history.isEmpty)
        for value in 1...5 { history.append(Double(value)) }
        #expect(history.count == 3)
        #expect(history.values == [3, 4, 5])
        history.append(nil)
        #expect(history.values == [4, 5, nil])
    }

    @Test func gapsAreNotRepeatedOrLeading() {
        var history = MonitorHistory(capacity: 5)
        history.appendGap()
        #expect(history.isEmpty)
        history.append(1)
        history.appendGap()
        history.appendGap()
        #expect(history.values == [1, nil])
    }

    @Test func gapAfterTheBufferWrapsLooksAtTheNewestValue() {
        var history = MonitorHistory(capacity: 3)
        for value in [1.0, 2, 3, 4] { history.append(value) }
        history.appendGap()
        #expect(history.values == [3, 4, nil])
        history.appendGap()  // Already ends with a gap.
        #expect(history.values == [3, 4, nil])
    }

    @Test func equalityIgnoresWhereTheRingStarts() {
        let start = ContinuousClock.now
        var wrapped = MonitorHistory(capacity: 3)
        for (offset, value) in [1.0, 2, 3, 4].enumerated() { wrapped.append(value, at: start + .seconds(offset)) }
        var straight = MonitorHistory(capacity: 3)
        for (offset, value) in [2.0, 3, 4].enumerated() { straight.append(value, at: start + .seconds(offset + 1)) }
        #expect(wrapped == straight)
        // The same values at other times are another history.
        var later = MonitorHistory(capacity: 3)
        for (offset, value) in [2.0, 3, 4].enumerated() { later.append(value, at: start + .seconds(offset + 2)) }
        #expect(wrapped != later)
    }

    @Test func valuesOlderThanTheMaxAgeAreDropped() {
        let start = ContinuousClock.now
        var history = MonitorHistory(capacity: 10, maxAge: .seconds(6))
        for offset in [0, 3, 6] { history.append(Double(offset), at: start + .seconds(offset)) }
        #expect(history.values == [0, 3, 6])  // Exactly the max age is kept.
        history.append(7, at: start + .seconds(7))
        #expect(history.values == [3, 6, 7])
        history.appendGap(at: start + .seconds(8))
        history.append(30, at: start + .seconds(30))  // After a long stop, only the new value is left.
        #expect(history.values == [30])
        #expect(history.times == [start + .seconds(30)])
    }

    @Test func capacityStillBoundsAHistoryWithAMaxAge() {
        let start = ContinuousClock.now
        var history = MonitorHistory(capacity: 3, maxAge: .seconds(60))
        for offset in 0..<5 { history.append(Double(offset), at: start + .seconds(offset)) }
        #expect(history.values == [2, 3, 4])
        // Dropping by age after the ring has wrapped keeps the order.
        history.append(70, at: start + .seconds(63))
        #expect(history.values == [3, 4, 70])
        history.append(80, at: start + .seconds(80))
        #expect(history.values == [70, 80])
        #expect(history.summary?.mean == 75)
        #expect(history.range() == 70...80)
        #expect(history.firstTime == start + .seconds(63) && history.lastTime == start + .seconds(80))
    }

    @Test func nonFiniteValuesAreGaps() {
        var history = MonitorHistory()
        history.append(1)
        history.append(.nan)
        history.append(.infinity)
        #expect(history.values == [1, nil, nil])
        #expect(history.range() == 1...1)
    }

    @Test func removeAllStartsOver() {
        var history = MonitorHistory(capacity: 2)
        for value in 1...3 { history.append(Double(value)) }
        history.removeAll()
        #expect(history.isEmpty)
        history.append(7)
        history.append(8)
        history.append(9)
        #expect(history.values == [8, 9])
    }

    @Test func rangeIgnoresGapsAndWidensFlatLines() throws {
        var history = MonitorHistory(capacity: 4)
        #expect(history.range() == nil)
        history.append(50)
        history.append(nil)
        history.append(50)
        #expect(history.range(minimumSpan: 10) == 45...55)
        history.append(70)
        #expect(history.range(minimumSpan: 10) == 50...70)
    }

    /// A temperature chart's scale: at least 10 °C tall, rounded out to 5 °C.
    @Test func fittedRangeIsRoundedOutToTheStep() {
        var history = MonitorHistory()
        #expect(history.fittedRange(minimumSpan: 10, step: 5) == nil)
        for value in [52.0, nil, 54] { history.append(value) }
        #expect(history.fittedRange(minimumSpan: 10, step: 5) == 45...60)  // 48...58, rounded out.
        history.append(71)
        #expect(history.fittedRange(minimumSpan: 10, step: 5) == 50...75)
    }
}

@Suite struct MonitorSamplerTests {
    /// Counts reads, so tests can see what a request touched.
    final class Counts: Sendable {
        let temperatures = Atomic(0)
        let cores = Atomic(0)
        let gpu = Atomic(0)
        let memory = Atomic(0)
        let disk = Atomic(0)
        /// When the latest disk read started.
        let diskStarted = Mutex<ContinuousClock.Instant?>(nil)
    }

    struct FakeTemperatures: TemperatureSensing {
        let counts: Counts
        func sample() -> Temperatures? {
            counts.temperatures.add(1, ordering: .relaxed)
            return Temperatures(cpu: 50, gpu: 40, source: .smc)
        }
    }

    private func sampler(_ counts: Counts) -> MonitorSampler {
        MonitorSampler(
            sensors: .init(
                temperatures: FakeTemperatures(counts: counts),
                cores: CoreLoadSensor(
                    calls: .init(readCores: {
                        let n = UInt32(counts.cores.add(1, ordering: .relaxed).newValue)
                        return [CPUTicks(user: n * 10, system: 0, idle: n * 30, nice: 0)]
                    })),
                gpu: GPUSensor(
                    calls: .init(performanceStatistics: {
                        counts.gpu.add(1, ordering: .relaxed)
                        return [[GPUSensor.utilizationKey: 30]]
                    })),
                memory: MemorySensor(
                    calls: .init(
                        vmPageCounts: {
                            counts.memory.add(1, ordering: .relaxed)
                            return VMPageCounts(
                                pageSize: 1, anonymous: 4, purgeable: 0, wired: 2, compressed: 0, external: 0)
                        }, physicalMemory: { 10 }, pressureLevel: { 1 })),
                disk: DiskSensor(
                    calls: .init(capacities: { _ in
                        counts.diskStarted.withLock { $0 = .now }
                        counts.disk.add(1, ordering: .relaxed)
                        return VolumeCapacities(total: 100, available: 20, availableForImportantUsage: 50)
                    }))))
    }

    private func load(_ counter: borrowing Atomic<Int>) -> Int { counter.load(ordering: .relaxed) }

    /// A tick with the popover closed reads the temperatures, GPU load and memory (their trends are kept all the
    /// time), but not the per-core load or the disk.
    @Test func closedPopoverTicksReadTemperaturesGPUAndMemory() {
        let counts = Counts()
        var readings = sampler(counts).sample(MonitorRequest(detail: false))
        #expect(readings.measuredAt != nil)
        readings.measuredAt = nil
        let memory = MemoryUsage(
            totalBytes: 10, usedBytes: 6, appBytes: 4, wiredBytes: 2, compressedBytes: 0, cachedBytes: 0,
            pressure: .normal)
        let temperatures = Temperatures(cpu: 50, gpu: 40, source: .smc)
        #expect(readings == MonitorReadings(temperatures: temperatures, gpu: 0.3, memory: memory))
        #expect(load(counts.temperatures) == 1 && load(counts.gpu) == 1 && load(counts.memory) == 1)
        #expect(load(counts.cores) + load(counts.disk) == 0)
    }

    /// A read covers only the metrics it asks for: RAM's every-second tick reads memory alone, and the GPU's reads
    /// the temperature sensor (it gives both temperatures) and GPU load, but not memory.
    @Test func aReadTouchesOnlyItsMetricsSensors() {
        let counts = Counts()
        let sampler = sampler(counts)
        let memoryOnly = sampler.sample(MonitorRequest(metrics: [.memory], detail: false))
        #expect(memoryOnly.memory != nil && memoryOnly.temperatures == nil && memoryOnly.gpu == nil)
        #expect(load(counts.memory) == 1 && load(counts.temperatures) + load(counts.gpu) == 0)
        let gpuOnly = sampler.sample(MonitorRequest(metrics: [.gpu], detail: false))
        #expect(gpuOnly.gpu == 0.3 && gpuOnly.temperatures != nil && gpuOnly.memory == nil)
        #expect(load(counts.memory) == 1 && load(counts.temperatures) == 1 && load(counts.gpu) == 1)
        _ = sampler.sample(MonitorRequest(metrics: [.cpu], detail: false))
        #expect(load(counts.temperatures) == 2 && load(counts.gpu) == 1 && load(counts.memory) == 1)
    }

    @Test func detailReadsEverythingAndTheDiskLessOften() throws {
        let counts = Counts()
        let sampler = sampler(counts)
        let start = ContinuousClock.now

        let first = sampler.sample(MonitorRequest(detail: true, cores: true, restart: true), now: start)
        #expect(first.coresRead && first.diskRead)
        #expect(first.cores == nil)  // The per-core baseline.
        #expect(first.gpu == 0.3)
        #expect(first.memory?.usedBytes == 6)
        #expect(first.disk == DiskUsage(totalBytes: 100, availableBytes: 20, purgeableBytes: 30))
        // The charted values are stamped before the disk read, which can be slow.
        let measured = try #require(first.measuredAt)
        let diskStarted = try #require(counts.diskStarted.withLock { $0 })
        #expect(measured <= diskStarted)

        let second = sampler.sample(MonitorRequest(detail: true, cores: true), now: start + .seconds(1))
        #expect(second.cores == [0.25])
        #expect(!second.diskRead && second.disk == nil)

        let due = sampler.sample(MonitorRequest(detail: true, cores: true), now: start + MonitorSampler.diskInterval)
        #expect(due.diskRead)
        #expect(load(counts.disk) == 2)
    }

    /// The popover's overview (no trend open) reads the disk when it's due, but not the per-core load.
    @Test func overviewReadsTheDiskButNotTheCores() {
        let counts = Counts()
        let readings = sampler(counts).sample(MonitorRequest(detail: true, restart: true))
        #expect(readings.diskRead && !readings.coresRead && readings.cores == nil)
        #expect(load(counts.disk) == 1 && load(counts.cores) == 0)
    }

    @Test func closingThePopoverForgetsTheBaselines() {
        let counts = Counts()
        let sampler = sampler(counts)
        let start = ContinuousClock.now
        _ = sampler.sample(MonitorRequest(detail: true, cores: true), now: start)
        _ = sampler.sample(MonitorRequest(detail: false), now: start + .seconds(1))
        let reopened = sampler.sample(MonitorRequest(detail: true, cores: true), now: start + .seconds(2))
        #expect(reopened.cores == nil)  // A fresh baseline, not a delta across the closed time.
        #expect(reopened.diskRead)
    }

    /// With the popover still open, closing the trend drops the per-core baseline but keeps the disk's schedule.
    @Test func closingTheTrendForgetsOnlyTheCoresBaseline() {
        let counts = Counts()
        let sampler = sampler(counts)
        let start = ContinuousClock.now
        _ = sampler.sample(MonitorRequest(detail: true, cores: true), now: start)
        _ = sampler.sample(MonitorRequest(detail: true), now: start + .seconds(3))
        let reopened = sampler.sample(MonitorRequest(detail: true, cores: true), now: start + .seconds(4))
        #expect(reopened.coresRead && reopened.cores == nil)
        #expect(!reopened.diskRead)
        #expect(load(counts.disk) == 1)
    }

    @Test func restartForgetsTheBaselinesWhileOpen() {
        let counts = Counts()
        let sampler = sampler(counts)
        let start = ContinuousClock.now
        _ = sampler.sample(MonitorRequest(detail: true, cores: true), now: start)
        let resumed = sampler.sample(MonitorRequest(detail: true, cores: true, restart: true), now: start + .seconds(1))
        #expect(resumed.cores == nil)
        #expect(resumed.diskRead)
    }
}

@Suite struct MonitorStateTests {
    private let warm = Temperatures(cpu: 54.4, gpu: 41, source: .smc)
    private let memory = MemoryUsage(
        totalBytes: 100, usedBytes: 25, appBytes: 20, wiredBytes: 5, compressedBytes: 0, cachedBytes: 0,
        pressure: .normal)
    private let disk = DiskUsage(totalBytes: 100, availableBytes: 40, purgeableBytes: 10)

    private func detail(cores: [Double]? = [0.5], diskRead: Bool = true) -> MonitorReadings {
        MonitorReadings(
            temperatures: warm, gpu: 0.2, memory: memory, coresRead: true, cores: cores, diskRead: diskRead,
            disk: diskRead ? disk : nil)
    }

    /// What a tick reads with the popover closed.
    private func closed(gpu: Double? = 0.2) -> MonitorReadings {
        MonitorReadings(temperatures: warm, gpu: gpu, memory: memory)
    }

    @Test func titleComesFromCPUAndCPUTemperature() {
        var state = MonitorState()
        #expect(state.menuBarTitle == "— · —")
        state.record(cpu: 0.12, readings: MonitorReadings(temperatures: warm))
        #expect(state.menuBarTitle == "12% · 54°")
        state.record(cpu: 0.12, readings: MonitorReadings(temperatures: nil))
        #expect(state.menuBarTitle == "12% · —")
        #expect(state.cpuHistory.values == [0.12, 0.12])
        #expect(state.cpuTemperatureHistory.values == [54.4, nil])
    }

    @Test func detailIsKeptOnlyWhileShown() {
        var state = MonitorState()
        state.record(cpu: 0.1, readings: detail())
        #expect(state.cores == nil && state.disk == nil && state.diskHistory.isEmpty)

        state.beginDetail()
        state.record(detail())
        #expect(state.cores == nil)  // Only while a trend is open.
        #expect(state.disk == disk)
        state.beginTrend(.cpu)
        state.record(detail())
        #expect(state.cores == [0.5])

        state.endDetail()
        #expect(state.cores == nil && state.disk == nil && state.diskHistory.isEmpty)
        state.record(cpu: 0.1, readings: detail())  // A read that lands after the popover closed.
        #expect(state.cores == nil && state.disk == nil)
    }

    /// GPU load and memory are read every tick, like the temperatures: their trends fill while the popover is closed
    /// and survive closing it, so a trend opens with its line already drawn.
    @Test func gpuAndMemoryAreKeptAllTheTime() {
        var state = MonitorState()
        state.record(cpu: 0.1, readings: closed(gpu: 0.1))
        state.record(cpu: 0.1, readings: closed(gpu: 0.3))
        #expect(state.gpu == 0.3 && state.memory == memory && state.memoryShare == 0.25)
        #expect(state.gpuHistory.values == [0.1, 0.3])
        #expect(state.memoryHistory.values == [0.25, 0.25])

        state.beginDetail()
        state.record(cpu: 0.1, readings: detail())
        state.endDetail()
        #expect(state.gpu == 0.2 && state.memory == memory)
        #expect(state.gpuHistory.values == [0.1, 0.3, 0.2])
        #expect(state.memoryHistory.count == 3)
        #expect(state.menuBarTitle == "10% · 54°")  // The title is still the CPU and its temperature.
    }

    /// Through the read gate, as the app runs it: ticks with the popover closed add GPU and memory points.
    @Test func closedPopoverTicksFillTheGPUAndMemoryTrends() throws {
        var state = MonitorState()
        for load in [0.1, 0.2, 0.3] {
            let ticket = try required(state.beginTick(cpu: load))
            #expect(!ticket.request.detail)
            #expect(state.finish(ticket, readings: closed(gpu: load)) == nil)
        }
        #expect(state.gpuHistory.values == [0.1, 0.2, 0.3])
        #expect(state.memoryHistory.values == [0.25, 0.25, 0.25])
    }

    @Test func skippedReadsKeepWhatIsShown() {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.cpu)
        state.record(detail())
        state.record(cpu: 0.3, readings: detail(diskRead: false))
        #expect(state.disk == disk)
        state.record(cpu: 0.3, readings: closed())  // A read from before the popover opened.
        #expect(state.cores == [0.5] && state.disk == disk)
    }

    @Test func failedReadsShowAsMissing() {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.cpu)
        state.record(detail())
        state.record(cpu: nil, readings: MonitorReadings(temperatures: nil, coresRead: true, diskRead: true))
        #expect(state.cpu == nil && state.cores == nil && state.gpu == nil && state.memory == nil && state.disk == nil)
        #expect(state.memoryShare == nil)
        #expect(state.gpuHistory.values == [0.2, nil] && state.memoryHistory.values == [0.25, nil])
    }

    @Test func resumeBreaksTheLines() {
        var state = MonitorState()
        state.beginDetail()
        state.record(cpu: 0.1, readings: detail())
        state.resumed()
        state.record(cpu: 0.2, readings: detail())
        #expect(state.cpuHistory.values == [0.1, nil, 0.2])
        #expect(state.gpuHistory.values == [0.2, nil, 0.2])
        #expect(state.memoryHistory.values == [0.25, nil, 0.25])
    }
    /// `#require` can't wrap a mutating call.
    private func required(_ ticket: MonitorTicket?) throws -> MonitorTicket { try #require(ticket) }

    @Test func diskHistoryKeepsOneValuePerDiskRead() {
        var state = MonitorState()
        state.beginDetail()
        state.record(detail())
        state.record(detail(diskRead: false))  // Ticks that skip the disk leave its line alone.
        state.record(MonitorReadings(temperatures: warm, coresRead: true, diskRead: true))  // A failed disk read.
        #expect(state.diskHistory.values == [40, nil])
        state.endDetail()
        #expect(state.diskHistory.isEmpty)
    }

    @Test func oneReadRunsAtATimeAndAWaitingTickFollows() throws {
        var state = MonitorState()
        let first = try required(state.beginTick(cpu: 0.1))
        #expect(state.readInFlight)
        #expect(state.beginTick(cpu: 0.2) == nil)  // Waits for the first read.
        #expect(state.beginRead() == nil)
        let second = try required(state.finish(first, readings: MonitorReadings(temperatures: warm)))
        #expect(state.cpuHistory.values == [0.1])
        #expect(state.finish(second, readings: MonitorReadings(temperatures: warm)) == nil)
        #expect(state.cpuHistory.values == [0.1, 0.2])
        #expect(!state.readInFlight)
    }

    /// A read that finishes late (a slow disk read after the rest) places its charted values when they were read.
    @Test func chartedValuesKeepTheirReadTime() throws {
        var state = MonitorState()
        state.beginDetail()
        let read = ContinuousClock.now - .seconds(2)
        let ticket = try required(state.beginTick(cpu: 0.1, at: read))
        _ = state.finish(
            ticket,
            readings: MonitorReadings(
                temperatures: warm, gpu: 0.3, memory: nil, coresRead: true, diskRead: true, measuredAt: read))
        #expect(state.cpuTemperatureHistory.times == [read])
        #expect(state.gpuTemperatureHistory.times == [read])
        #expect(state.gpuHistory.times == [read])
        #expect(state.memoryHistory.times == [read])
    }

    /// A late read doesn't move its tick's CPU point: it's placed when the load was read, not when the read finished.
    @Test func cpuPointsKeepTheirTicksTime() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        state.record(cpu: 0.05, readings: MonitorReadings(temperatures: warm))
        let first = try required(state.beginTick(cpu: 0.1, at: start + .milliseconds(10)))
        #expect(state.beginTick(cpu: 0.2, at: start + .seconds(1)) == nil)
        #expect(state.beginTick(cpu: 0.3, at: start + .seconds(2)) == nil)  // 0.2 is recorded alone.
        let next = try required(state.finish(first, readings: MonitorReadings(temperatures: warm)))
        _ = state.finish(next, readings: MonitorReadings(temperatures: warm))
        #expect(state.cpuHistory.values == [0.05, 0.2, 0.3])
        #expect(state.cpuHistory.times.dropFirst() == [start + .seconds(1), start + .seconds(2)])
        // The skipped read's gaps sit at its tick too, not at the tick that displaced it.
        #expect(state.cpuTemperatureHistory.values == [54.4, nil, 54.4])
        #expect(state.cpuTemperatureHistory.times[1] == start + .seconds(1))
    }

    @Test func aStalledReadIsDroppedOnceALaterTickIsRecorded() throws {
        var state = MonitorState()
        state.record(cpu: 0.05, readings: MonitorReadings(temperatures: warm))
        let stalled = try required(state.beginTick(cpu: 0.1))
        #expect(state.beginTick(cpu: 0.2) == nil)
        #expect(state.beginTick(cpu: 0.3) == nil)  // 0.2 never got its read: it's recorded alone.
        #expect(state.menuBarTitle == "20% · 54°")
        let next = try required(state.finish(stalled, readings: MonitorReadings(temperatures: nil)))
        #expect(state.cpuHistory.values == [0.05, 0.2])  // The stalled read's older 0.1 isn't appended after 0.2.
        _ = state.finish(next, readings: MonitorReadings(temperatures: warm))
        #expect(state.cpuHistory.values == [0.05, 0.2, 0.3])
        #expect(state.cpuTemperatureHistory.values == [54.4, nil, 54.4])
    }

    /// GPU and memory lines break where a stalled read left a tick recorded alone, like the temperatures, and the
    /// stalled read's older values aren't applied after it.
    @Test func aStalledReadBreaksTheGPUAndMemoryLines() throws {
        var state = MonitorState()
        state.record(cpu: 0.05, readings: closed(gpu: 0.1))
        let stalled = try required(state.beginTick(cpu: 0.1))
        #expect(state.beginTick(cpu: 0.2) == nil)
        #expect(state.beginTick(cpu: 0.3) == nil)
        let next = try required(state.finish(stalled, readings: closed(gpu: 0.9)))
        #expect(state.gpu == 0.1)
        _ = state.finish(next, readings: closed(gpu: 0.3))
        #expect(state.gpuHistory.values == [0.1, nil, 0.3])
        #expect(state.memoryHistory.values == [0.25, nil, 0.25])
        #expect(state.gpu == 0.3)
    }

    /// A stalled read that a later tick superseded still delivers its disk reading: the disk is read only every
    /// `diskInterval`, so dropping it would leave the disk blank until the next one.
    @Test func aSupersededReadStillDeliversItsDisk() throws {
        var state = MonitorState()
        state.beginDetail()
        let opening = try required(state.beginRead())
        #expect(state.beginTick(cpu: 0.2) == nil)
        #expect(state.beginTick(cpu: 0.3) == nil)  // Supersedes the opening read.
        let next = try required(state.finish(opening, readings: detail()))
        #expect(state.disk == disk && state.diskHistory.values == [40])
        #expect(state.memory == nil && state.memoryHistory.values.allSatisfy { $0 == nil })
        _ = state.finish(next, readings: detail(diskRead: false))
        #expect(state.disk == disk && state.memory == memory)
    }

    /// After a night's sleep the trends start over; after a short pause they keep their lines, with a break.
    @Test func aLongPauseClearsTheTrends() throws {
        let start = ContinuousClock.now
        var state = MonitorState()
        let ticket = try required(state.beginTick(cpu: 0.2, at: start))
        _ = state.finish(
            ticket, readings: MonitorReadings(temperatures: warm, gpu: 0.4, memory: memory, measuredAt: start))
        state.paused(at: start + .seconds(1))
        state.resumed(at: start + .seconds(31))
        #expect(state.cpuHistory.values == [0.2, nil])
        #expect(state.cpuTemperatureHistory.values == [54.4, nil])
        #expect(state.gpuHistory.values == [0.4, nil] && state.memoryHistory.values == [0.25, nil])
        state.paused(at: start + .seconds(40))
        state.resumed(at: start + .seconds(221))  // Longer than `trendWindow`.
        #expect(state.cpuHistory.isEmpty)
        #expect(state.cpuTemperatureHistory.isEmpty && state.gpuTemperatureHistory.isEmpty)
        #expect(state.gpuHistory.isEmpty && state.memoryHistory.isEmpty)
    }

    /// The pause's length decides whether the trends start over, not the age of the values: a short lock after slow
    /// sampling (Low Power Mode) keeps the values still within `trendWindow`.
    @Test func aShortPauseKeepsOldValues() throws {
        let start = ContinuousClock.now
        var state = MonitorState()
        let ticket = try required(state.beginTick(cpu: 0.2, at: start - .seconds(170)))
        _ = state.finish(ticket, readings: MonitorReadings(temperatures: warm, measuredAt: start - .seconds(170)))
        state.paused(at: start)
        state.resumed(at: start + .seconds(10))
        #expect(state.cpuHistory.values == [0.2, nil])
    }

    /// Each trend keeps the last `trendWindow` (three minutes), whatever the spacing: 3 s apart, 1 s apart while its
    /// own trend is open, so opening a trend doesn't shrink its span as faster values push out slower ones.
    @Test func trendsKeepThreeMinutesWhateverTheSpacing() throws {
        #expect(MonitorState.trendWindow == .seconds(180))
        #expect(MonitorState.trendCapacity == 180)  // The window at a trend's 1 s.
        let start = ContinuousClock.now
        var state = MonitorState()
        var time = start
        func tick(_ load: Double) throws {
            let ticket = try required(state.beginTick(cpu: load, at: time))
            _ = state.finish(ticket, readings: MonitorReadings(temperatures: warm, measuredAt: time))
        }
        for _ in 0..<200 {  // Ten minutes at 3 s.
            try tick(0.1)
            time += .seconds(3)
        }
        #expect(state.cpuHistory.count == 61)  // 180 s at 3 s, both ends included.
        state.beginDetail()
        state.beginTrend(.cpu)
        for _ in 0..<120 {  // Two minutes at 1 s.
            try tick(0.5)
            time += .seconds(1)
        }
        let newest = time - .seconds(1)
        let domain = try #require(MonitorHistory.domain(of: [state.cpuHistory, state.cpuTemperatureHistory]))
        #expect(domain.upperBound == newest)
        #expect(domain.upperBound - domain.lowerBound <= MonitorState.trendWindow)
        #expect(domain.upperBound - domain.lowerBound > MonitorState.trendWindow - .seconds(3))
        #expect(state.cpuHistory.values.suffix(120).allSatisfy { $0 == 0.5 })
        #expect(state.cpuHistory.count == 120 + 20)  // Two minutes at 1 s, one before them at 3 s.
    }

    @Test func aReadStartedBeforeAPauseIsDropped() throws {
        var state = MonitorState()
        let duringPause = try required(state.beginTick(cpu: 0.1))
        state.paused()
        #expect(state.beginTick(cpu: 0.2) == nil)
        #expect(state.finish(duringPause, readings: MonitorReadings(temperatures: warm)) == nil)
        #expect(state.cpu == nil && state.temperatures == nil && state.cpuHistory.isEmpty)

        // The same, with the old read landing after the resume.
        state.resumed()
        let afterResume = try required(state.beginTick(cpu: 0.3))
        state.paused()
        state.resumed()
        #expect(state.beginTick(cpu: 0.4) == nil)  // Waits for the old read.
        let next = try required(state.finish(afterResume, readings: MonitorReadings(temperatures: warm)))
        #expect(state.cpuHistory.isEmpty)
        _ = state.finish(next, readings: MonitorReadings(temperatures: warm))
        #expect(state.cpuHistory.values == [0.4])
    }

    @Test func aReopenedPopoverIgnoresTheLastSessionsDetail() throws {
        var state = MonitorState()
        state.beginDetail()
        let old = try required(state.beginRead())
        state.endDetail()
        state.beginDetail()
        state.beginTrend(.cpu)
        let refill = try required(state.finish(old, readings: detail()))  // The new session reads for itself.
        #expect(state.temperatures == warm && state.memory == memory)  // Not detail: read every tick.
        #expect(state.cores == nil && state.disk == nil && state.diskHistory.isEmpty)
        #expect(state.finish(refill, readings: detail()) == nil)
        #expect(state.cores == [0.5] && state.disk == disk)
        #expect(state.memoryHistory.isEmpty)  // Both were the popover's reads: no points.
    }

    @Test func aPopoverOpenedDuringAReadGetsItsOwnReadAfter() throws {
        var state = MonitorState()
        let tick = try required(state.beginTick(cpu: 0.1))
        state.beginDetail()
        state.beginTrend(.cpu)
        #expect(state.beginRead() == nil)
        let refill = try required(state.finish(tick, readings: MonitorReadings(temperatures: warm)))
        _ = state.finish(refill, readings: detail())
        #expect(state.cores == [0.5] && state.disk == disk)
    }
    @Test func ticketsCarryTheRequestAndRestartAfterOpenAndResume() throws {
        var state = MonitorState()
        let launch = try required(state.beginTick(cpu: 0.1))
        #expect(launch.request == MonitorRequest(detail: false, restart: true))
        #expect(state.finish(launch, readings: MonitorReadings(temperatures: warm)) == nil)
        let tick = try required(state.beginTick(cpu: 0.1))
        #expect(tick.request == MonitorRequest(detail: false, restart: false))
        _ = state.finish(tick, readings: MonitorReadings(temperatures: warm))

        state.beginDetail()
        let opening = try required(state.beginRead())
        #expect(opening.request == MonitorRequest(detail: true, restart: true))
        _ = state.finish(opening, readings: detail())
        let next = try required(state.beginTick(cpu: 0.2))
        #expect(next.request == MonitorRequest(detail: true, restart: false))
        _ = state.finish(next, readings: detail())

        state.paused()
        state.resumed()
        let resumed = try required(state.beginTick(cpu: 0.3))
        #expect(resumed.request == MonitorRequest(detail: true, restart: true, restartNetwork: true))
    }

    /// The popover opens while a read runs: the restart waits for the read that's started for it.
    @Test func aPopoverOpenedDuringAReadRestartsItsOwnRead() throws {
        var state = MonitorState()
        let first = try required(state.beginTick(cpu: 0.1))
        _ = state.finish(first, readings: MonitorReadings(temperatures: warm))
        let running = try required(state.beginTick(cpu: 0.1))
        state.beginDetail()
        let refill = try required(state.finish(running, readings: MonitorReadings(temperatures: warm)))
        #expect(refill.request == MonitorRequest(detail: true, restart: true))
    }

    /// The popover's read has no CPU sample, so it doesn't add temperature, GPU or memory points: the lines stay in
    /// step. It still updates the values the gauges show.
    @Test func thePopoversReadAddsNoPoint() throws {
        var state = MonitorState()
        let tick = try required(state.beginTick(cpu: 0.1))
        _ = state.finish(tick, readings: closed(gpu: 0.1))
        state.beginDetail()
        let opening = try required(state.beginRead())
        let hot = Temperatures(cpu: 60, gpu: 50, source: .smc)
        _ = state.finish(
            opening, readings: MonitorReadings(temperatures: hot, gpu: 0.7, memory: memory, coresRead: true))
        #expect(state.temperatures?.cpu == 60 && state.gpu == 0.7)
        #expect(state.cpuHistory.count == 1 && state.cpuTemperatureHistory.count == 1)
        #expect(state.gpuHistory.values == [0.1] && state.memoryHistory.count == 1)
    }

    /// A tick with no CPU reading shows the CPU as missing; the popover's read leaves it alone.
    @Test func aFailedCPUReadingIsMissingButThePopoversReadKeepsIt() throws {
        var state = MonitorState()
        let ok = try required(state.beginTick(cpu: 0.4))
        _ = state.finish(ok, readings: MonitorReadings(temperatures: warm))
        state.beginDetail()
        let opening = try required(state.beginRead())
        _ = state.finish(opening, readings: detail())
        #expect(state.cpu == 0.4 && state.cpuHistory.values == [0.4])
        let failed = try required(state.beginTick(cpu: nil))
        _ = state.finish(failed, readings: detail())
        #expect(state.cpu == nil && state.cpuHistory.values == [0.4, nil])
    }

    @Test func aPopoverClosedDuringAReadGetsNoDetail() throws {
        var state = MonitorState()
        state.beginDetail()
        let read = try required(state.beginRead())
        state.endDetail()
        #expect(state.finish(read, readings: detail()) == nil)
        #expect(state.cores == nil && state.disk == nil && state.diskHistory.isEmpty)
        #expect(state.memory == memory)  // Not detail: read every tick.
    }

    @Test func aWaitingTickIsForgottenOnPause() throws {
        var state = MonitorState()
        let running = try required(state.beginTick(cpu: 0.1))
        #expect(state.beginTick(cpu: 0.2) == nil)
        state.paused()
        #expect(state.finish(running, readings: MonitorReadings(temperatures: warm)) == nil)
        #expect(state.cpuHistory.isEmpty)
    }

    /// A read from before a pause that lands while the popover is open and sampling is paused starts nothing.
    @Test func noReadStartsWhilePausedEvenWithThePopoverOpen() throws {
        var state = MonitorState()
        let running = try required(state.beginTick(cpu: 0.1))
        state.beginDetail()
        state.paused()
        #expect(state.finish(running, readings: detail()) == nil)
        #expect(!state.readInFlight)
    }

    /// A superseded read whose popover session has ended doesn't deliver its disk reading either.
    @Test func aSupersededReadFromAnOldSessionDropsItsDisk() throws {
        var state = MonitorState()
        state.beginDetail()
        let opening = try required(state.beginRead())
        #expect(state.beginTick(cpu: 0.2) == nil)
        #expect(state.beginTick(cpu: 0.3) == nil)
        state.endDetail()
        state.beginDetail()
        _ = state.finish(opening, readings: detail())
        #expect(state.disk == nil && state.diskHistory.isEmpty)
    }
}

extension MonitorStateTests {
    /// Per-core load is read and kept only while a trend is open; closing it drops the cores and the reads stop.
    @Test func coresAreReadOnlyWhileATrendIsOpen() throws {
        var state = MonitorState()
        state.beginDetail()
        let overview = try required(state.beginRead())
        #expect(overview.request == MonitorRequest(detail: true, cores: false, restart: true))
        _ = state.finish(overview, readings: detail(cores: nil))

        state.beginTrend(.cpu)
        let opening = try required(state.beginRead())
        #expect(opening.request == MonitorRequest(metrics: [.cpu], detail: true, cores: true))
        _ = state.finish(opening, readings: detail(cores: nil))  // The baseline.
        let tick = try required(state.beginTick(cpu: 0.2))
        #expect(tick.request.cores)
        _ = state.finish(tick, readings: detail())
        #expect(state.cores == [0.5])

        state.endTrend()
        #expect(state.cores == nil && !state.showsTrend)
        #expect(state.disk == disk)  // The overview's detail stays.
        let after = try required(state.beginTick(cpu: 0.2))
        #expect(!after.request.cores && after.request.detail)
    }

    /// A trend opened while a read runs gets its own read once that one finishes, so the chart and the cores don't
    /// wait for the next tick. A read started before the trend opened doesn't apply per-core load.
    @Test func aTrendOpenedDuringAReadGetsItsOwnReadAfter() throws {
        var state = MonitorState()
        state.beginDetail()
        let running = try required(state.beginTick(cpu: 0.1))
        state.beginTrend(.cpu)
        #expect(state.beginRead() == nil)
        let refill = try required(state.finish(running, readings: detail()))
        #expect(state.cores == nil)
        #expect(refill.request.cores && !refill.request.restart)
        _ = state.finish(refill, readings: detail())
        #expect(state.cores == [0.5])
    }

    /// A read that lands after its trend closed doesn't bring the cores back, and starts no extra read.
    @Test func aTrendClosedDuringAReadGetsNoCores() throws {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.cpu)
        let running = try required(state.beginTick(cpu: 0.1))
        state.endTrend()
        #expect(state.finish(running, readings: detail()) == nil)
        #expect(state.cores == nil && state.disk == disk)
    }

    /// Closing the popover closes its trend.
    @Test func closingThePopoverEndsItsTrend() {
        var state = MonitorState()
        state.beginDetail()
        state.beginTrend(.cpu)
        state.record(detail())
        state.endDetail()
        #expect(!state.showsTrend && state.cores == nil)
    }
}

/// A tick whose CPU load (read only if the CPU is due) is `cpu`, on the clock of an open trend: every second, the
/// others every 3 s. With no trend open every metric is due on every tick, whatever the times.
extension MonitorState {
    fileprivate mutating func beginTick(
        cpu: Double?, at time: ContinuousClock.Instant = .now,
        cadence: SamplingCadence = .init(focused: .seconds(1), base: .seconds(3))
    ) -> MonitorTicket? {
        beginTick(at: time, cadence: cadence) { cpu }
    }
}

/// Only the open trend's metric is read every tick; the others keep the base cadence, from the one clock.
@Suite struct MonitorCadenceTests {
    private let warm = Temperatures(cpu: 54.4, gpu: 41, source: .smc)
    private let memory = MemoryUsage(
        totalBytes: 100, usedBytes: 25, appBytes: 20, wiredBytes: 5, compressedBytes: 0, cachedBytes: 0,
        pressure: .normal)
    private let trend = SamplingCadence(focused: .seconds(1), base: .seconds(3))
    private let all = Set(MonitorMetric.allCases)

    /// What a read returns for `metrics`, as `MonitorSampler` does: unread values are nil.
    private func readings(
        _ metrics: Set<MonitorMetric>, cpuTemperature: Double = 54, gpu: Double = 0.2, coresRead: Bool = false,
        at time: ContinuousClock.Instant
    ) -> MonitorReadings {
        let hasTemperatures = metrics.contains(.cpu) || metrics.contains(.gpu)
        return MonitorReadings(
            temperatures: hasTemperatures ? Temperatures(cpu: cpuTemperature, gpu: 41, source: .smc) : nil,
            gpu: metrics.contains(.gpu) ? gpu : nil, memory: metrics.contains(.memory) ? memory : nil,
            coresRead: coresRead, cores: coresRead ? [0.5] : nil, measuredAt: time)
    }

    /// Runs one tick through the read gate at `time`: what it read, and whether it read the CPU load.
    private func tick(
        _ state: inout MonitorState, at time: ContinuousClock.Instant, cadence: SamplingCadence? = nil,
        cpu: Double = 0.3, cpuTemperature: Double = 54
    ) throws -> (metrics: Set<MonitorMetric>, readCPU: Bool) {
        var readCPU = false
        let started = state.beginTick(at: time, cadence: cadence ?? trend) {
            readCPU = true
            return cpu
        }
        let ticket = try #require(started)
        let metrics = ticket.request.metrics
        #expect(state.finish(ticket, readings: readings(metrics, cpuTemperature: cpuTemperature, at: time)) == nil)
        return (metrics, readCPU)
    }

    @Test func withNoTrendOpenEveryTickReadsEverything() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        let idle = SamplingCadence(focused: .seconds(3), base: .seconds(3))
        for second in [0, 3, 6] {
            let read = try tick(&state, at: start + .seconds(second), cadence: idle)
            #expect(read.metrics == all && read.readCPU)
        }
        // Even ticks closer together than the base: without a trend nothing is skipped.
        #expect(state.metricsDue(at: start + .seconds(7), cadence: idle) == all)
        #expect(state.cpuHistory.count == 3 && state.memoryHistory.count == 3 && state.gpuHistory.count == 3)
    }

    /// With the RAM trend open, memory gets a value and a point every second; the CPU (its load, its temperature and
    /// so the menu bar title) and the GPU every 3 s, never twice for one tick.
    @Test func theRAMTrendReadsMemoryEverySecondAndTheRestEveryThree() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        _ = try tick(&state, at: start, cpu: 0.1, cpuTemperature: 50)  // Before the trend: everything.
        state.beginDetail()
        state.beginTrend(.memory)
        var cpuReads: [Int] = []
        var titles: [String] = []
        for second in 1...9 {
            let read = try tick(&state, at: start + .seconds(second), cpu: Double(second) / 10, cpuTemperature: 60)
            #expect(read.metrics.contains(.memory))
            #expect(read.metrics.contains(.cpu) == read.readCPU)
            #expect(read.metrics.contains(.cpu) == read.metrics.contains(.gpu))
            if read.readCPU { cpuReads.append(second) }
            titles.append(state.menuBarTitle)
        }
        #expect(cpuReads == [3, 6, 9])
        #expect(titles[0] == "10% · 50°" && titles[1] == "10% · 50°" && titles[2] == "30% · 60°")
        #expect(state.memoryHistory.times == (0...9).map { start + .seconds($0) })
        let everyThree = [0, 3, 6, 9].map { start + .seconds($0) }
        #expect(state.cpuHistory.times == everyThree)
        #expect(state.cpuTemperatureHistory.times == everyThree)
        #expect(state.gpuHistory.times == everyThree && state.gpuTemperatureHistory.times == everyThree)
    }

    /// Closing the trend: the clock goes back to the base interval, and every tick reads everything again.
    @Test func closingTheTrendReadsEverythingAgain() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        state.beginDetail()
        state.beginTrend(.memory)
        _ = try tick(&state, at: start)
        _ = try tick(&state, at: start + .seconds(1))
        state.endTrend()
        let idle = SamplingCadence(focused: .seconds(3), base: .seconds(3))
        let first = try tick(&state, at: start + .seconds(4), cadence: idle)
        let second = try tick(&state, at: start + .seconds(7), cadence: idle)
        #expect(first.metrics == all && second.metrics == all)
    }

    /// After the trend closes, the clock's first tick is due when the CPU and GPU (on the base cadence) are, not a
    /// whole interval after the close, so their points stay 3 s apart.
    @Test func nextDueIsTheOldestBaseMetricPlusTheBase() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        #expect(state.nextDue(cadence: trend) == nil)
        _ = try tick(&state, at: start)
        #expect(state.nextDue(cadence: trend) == start + .seconds(3))
        state.beginDetail()
        state.beginTrend(.memory)
        _ = try tick(&state, at: start + .seconds(1))
        _ = try tick(&state, at: start + .seconds(2))
        #expect(state.nextDue(cadence: trend) == start + .seconds(3))  // Memory's own ticks don't move it.
        state.endTrend()
        #expect(state.nextDue(cadence: trend) == start + .seconds(3))  // The CPU's, older than memory's.
        let backedOff = SamplingCadence(focused: .seconds(6), base: .seconds(6))
        #expect(state.nextDue(cadence: backedOff) == start + .seconds(6))
    }

    /// With the CPU trend open, the CPU's load, temperature and per-core load are read every second; the GPU's
    /// temperature, read by the same sensor, is applied only with the GPU, every 3 s.
    @Test func theCPUTrendReadsTheCPUEverySecond() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        _ = try tick(&state, at: start)
        state.beginDetail()
        state.beginTrend(.cpu)
        let started = state.beginTick(at: start + .seconds(1), cadence: trend) { 0.4 }
        var ticket = try #require(started)
        #expect(ticket.request.metrics == [.cpu] && ticket.request.cores)
        _ = state.finish(
            ticket,
            readings: MonitorReadings(
                temperatures: Temperatures(cpu: 70, gpu: 99, source: .smc), coresRead: true, cores: [0.5],
                measuredAt: start + .seconds(1)))
        #expect(state.temperatures == Temperatures(cpu: 70, gpu: 41, source: .smc))  // GPU's not due.
        #expect(state.menuBarTitle == "40% · 70°" && state.cores == [0.5])
        #expect(state.gpuTemperatureHistory.count == 1 && state.cpuTemperatureHistory.count == 2)
        _ = try tick(&state, at: start + .seconds(2))
        let later = state.beginTick(at: start + .seconds(3), cadence: trend) { 0.4 }
        ticket = try #require(later)
        #expect(ticket.request.metrics == all && ticket.request.cores)
    }

    /// With the GPU trend open, the CPU's temperature (and so the title) keeps the 3 s cadence.
    @Test func theGPUTrendLeavesTheTitleAtThreeSeconds() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        _ = try tick(&state, at: start, cpu: 0.1, cpuTemperature: 50)
        state.beginDetail()
        state.beginTrend(.gpu)
        let read = try tick(&state, at: start + .seconds(1), cpu: 0.9, cpuTemperature: 80)
        #expect(read.metrics == [.gpu] && !read.readCPU)
        #expect(state.menuBarTitle == "10% · 50°" && state.temperatures?.gpu == 41)
        #expect(state.gpuHistory.count == 2 && state.cpuTemperatureHistory.count == 1)
        let ticket = state.beginTick(at: start + .seconds(2), cadence: trend) { 0.9 }
        #expect(ticket?.request.cores == false)  // Per-core load is the CPU trend's.
    }

    /// The others' cadence is measured in time, not ticks: a late or early tick (the timer's leeway) still reads
    /// them every 3 s or so, never at 2 s or 4 s, and never on two ticks in a row.
    @Test(arguments: [
        [0.9, 2.05, 2.95, 4.1, 5.0, 5.9, 7.05, 8.0, 9.1],
        [1.1, 1.95, 3.1, 3.9, 5.1, 6.05, 6.9, 8.1, 9.0],
    ])
    func theOthersCadenceAbsorbsTimerJitter(seconds: [Double]) throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        _ = try tick(&state, at: start)
        state.beginDetail()
        state.beginTrend(.memory)
        var cpuTimes = [start]
        for second in seconds {
            let time = start + .milliseconds(Int(second * 1000))
            if try tick(&state, at: time).readCPU { cpuTimes.append(time) }
        }
        let gaps = zip(cpuTimes, cpuTimes.dropFirst()).map { $1 - $0 }
        #expect(gaps.count == 3)
        #expect(gaps.allSatisfy { $0 >= .milliseconds(2500) && $0 <= .milliseconds(3500) })
    }

    /// Backed off, the open trend's metric follows the clock (2 s, or 5 s) and the others the base (6 s, or 10 s).
    @Test(arguments: [
        (SamplingCadence(focused: .seconds(2), base: .seconds(6)), [6, 12]),
        (SamplingCadence(focused: .seconds(5), base: .seconds(10)), [10, 20]),
    ])
    func backOffKeepsTheRatio(cadence: SamplingCadence, cpuAt: [Int]) throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        _ = try tick(&state, at: start, cadence: cadence)
        state.beginDetail()
        state.beginTrend(.memory)
        let step = Int(cadence.focused.components.seconds)
        var cpuSeconds: [Int] = []
        for second in stride(from: step, through: cpuAt.last ?? 0, by: step) {
            let read = try tick(&state, at: start + .seconds(second), cadence: cadence)
            #expect(read.metrics.contains(.memory))
            if read.readCPU { cpuSeconds.append(second) }
        }
        #expect(cpuSeconds == cpuAt)
    }

    /// Switching trends is a new trend session: the CPU's per-core load goes, the switch's read reads only the new
    /// metric, and a read started for the CPU's trend doesn't bring the cores back.
    @Test func switchingTrendsReadsTheNewMetricAlone() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        state.beginDetail()
        state.beginTrend(.cpu)
        let started = state.beginTick(at: start, cadence: trend) { 0.2 }
        let running = try #require(started)
        #expect(running.request.cores)
        state.beginTrend(.gpu)
        #expect(state.trend == .gpu && state.cores == nil)
        let refill = state.finish(running, readings: readings(all, coresRead: true, at: start))
        let switched = try #require(refill)
        #expect(state.cores == nil)
        #expect(switched.request.metrics == [.gpu] && !switched.request.cores)
        _ = state.finish(switched, readings: readings([.gpu], gpu: 0.8, at: start))
        #expect(state.gpu == 0.8 && state.gpuHistory.count == 1)  // The switch's read adds no point.
        state.beginTrend(.gpu)  // Not a switch: nothing changes.
        let again = state.beginRead()
        #expect(again?.request.metrics == [.gpu])
    }

    /// A tick recorded alone (its read never ran behind a stalled one) breaks only the lines of the metrics it took.
    @Test func aTickRecordedAloneBreaksOnlyItsOwnLines() throws {
        var state = MonitorState()
        let start = ContinuousClock.now
        _ = try tick(&state, at: start)
        state.beginDetail()
        state.beginTrend(.memory)
        let started = state.beginTick(at: start + .seconds(1), cadence: trend) { 0.5 }
        let stalled = try #require(started)
        let memoryOnly = state.beginTick(at: start + .seconds(2), cadence: trend) { 0.5 }
        let everything = state.beginTick(at: start + .seconds(3), cadence: trend) { 0.6 }  // Records the last alone.
        #expect(memoryOnly == nil && everything == nil)
        #expect(state.memoryHistory.values == [0.25, nil])
        #expect(state.cpuHistory.count == 1 && state.gpuHistory.count == 1)
        let waited = state.finish(stalled, readings: readings([.memory], at: start + .seconds(1)))
        let next = try #require(waited)
        #expect(next.request.metrics == all)
        _ = state.finish(next, readings: readings(all, at: start + .seconds(3)))
        #expect(state.memoryHistory.values == [0.25, nil, 0.25])
        #expect(state.cpuHistory.values == [0.3, 0.6] && state.gpuHistory.count == 2)
    }
}

@Suite struct MonitorGaugeTests {
    @Test func theSpaceToCleanIsAlwaysThereToSee() {
        #expect(MonitorGauge.cleanable(0, of: 100, used: 40, segments: 80) == 0)
        #expect(MonitorGauge.cleanable(1, of: 1000, used: 40, segments: 80) == 1)
        #expect(MonitorGauge.cleanable(10, of: 100, used: 40, segments: 80) == 8)
        #expect(MonitorGauge.cleanable(90, of: 100, used: 40, segments: 80) == 40)
    }

    @Test func sweepLightsTicksInOrderAndEndsWhole() {
        let ring = { (progress: Double) in (0..<40).map { MonitorGauge.sweep(tick: $0, lit: 30, progress: progress) } }
        #expect(ring(0).allSatisfy { $0 == 0 })
        #expect(ring(1) == Array(repeating: 1, count: 30) + Array(repeating: 0, count: 10))
        let half = ring(0.5)
        #expect(half == half.sorted(by: >))
        #expect(half.contains { $0 > 0 && $0 < 1 })
        #expect(ring(.nan) == ring(1))
        #expect(ring(2) == ring(1))
    }

    @Test func litTicksRoundAndClamp() {
        #expect(MonitorGauge.litTicks(nil) == 0)
        #expect(MonitorGauge.litTicks(.nan) == 0)
        #expect(MonitorGauge.litTicks(0) == 0)
        #expect(MonitorGauge.litTicks(0.5, of: 28) == 14)
        #expect(MonitorGauge.litTicks(0.24, of: 28) == 7)
        #expect(MonitorGauge.litTicks(1.4, of: 28) == 28)
        #expect(MonitorGauge.litTicks(-1, of: 28) == 0)
    }

    @Test func fillingLightsTicksInProportion() {
        #expect(MonitorGauge.filling(20, progress: 0) == 0)
        #expect(MonitorGauge.filling(20, progress: 0.5) == 10)
        #expect(MonitorGauge.filling(7, progress: 0.5) == 4)  // Rounded.
        #expect(MonitorGauge.filling(20, progress: 1) == 20)
        #expect(MonitorGauge.filling(20, progress: 1.2) == 20)  // A spring's overshoot never lights more.
        #expect(MonitorGauge.filling(20, progress: -0.1) == 0)
        #expect(MonitorGauge.filling(20, progress: .nan) == 20)
        #expect(MonitorGauge.filling(0, progress: 0.5) == 0)
    }

    @Test func diskFillLightsUsedThenPurgeable() {
        let split = MonitorGauge.DiskSplit(used: 40, purgeable: 6, free: 10)
        #expect(split.filling(progress: 0) == MonitorGauge.DiskSplit(used: 0, purgeable: 0, free: 56))
        #expect(split.filling(progress: 0.5) == MonitorGauge.DiskSplit(used: 23, purgeable: 0, free: 33))
        #expect(split.filling(progress: 0.95) == MonitorGauge.DiskSplit(used: 40, purgeable: 4, free: 12))
        #expect(split.filling(progress: 1) == split)
    }

    @Test func diskFillStartsHalfFull() {
        #expect(MonitorGauge.diskFillProgress(0) == 0.5)
        #expect(MonitorGauge.diskFillProgress(0.5) == 0.75)
        #expect(MonitorGauge.diskFillProgress(1) == 1)
        #expect(MonitorGauge.diskFillProgress(1.1) == 1)  // A spring's overshoot never lights more.
        #expect(MonitorGauge.diskFillProgress(.nan) == 1)
        let split = MonitorGauge.DiskSplit(used: 40, purgeable: 6, free: 10)
        #expect(split.filling(progress: MonitorGauge.diskFillProgress(0)).used == 23)
    }

    @Test func saturationStartsAtNinetyPercent() {
        #expect(!MonitorGauge.isSaturated(0.89))
        #expect(MonitorGauge.isSaturated(0.9))
        #expect(MonitorGauge.isSaturated(1))
        #expect(!MonitorGauge.isSaturated(.nan))
    }

    @Test func diskSplitAddsUpAndKeepsSmallParts() throws {
        let gb: UInt64 = 1_000_000_000
        let split = try #require(
            MonitorGauge.diskSplit(
                DiskUsage(totalBytes: 245 * gb, availableBytes: 40 * gb, purgeableBytes: 2 * gb), segments: 56))
        #expect(split.used + split.purgeable + split.free == 56)
        #expect(split == MonitorGauge.DiskSplit(used: 46, purgeable: 1, free: 9))

        // Almost full: the last few bytes of free space still get a segment.
        let full = try #require(
            MonitorGauge.diskSplit(
                DiskUsage(totalBytes: 1000 * gb, availableBytes: 1 * gb, purgeableBytes: nil), segments: 56))
        #expect(full == MonitorGauge.DiskSplit(used: 55, purgeable: 0, free: 1))
    }

    /// The used figure is what the bar's used segments show: without purgeable space, unless there's no estimate.
    @Test func usedBytesLeaveOutPurgeableSpace() {
        let gb: UInt64 = 1_000_000_000
        #expect(
            MonitorGauge.usedBytes(DiskUsage(totalBytes: 245 * gb, availableBytes: 40 * gb, purgeableBytes: 2 * gb))
                == 203 * gb)
        #expect(
            MonitorGauge.usedBytes(DiskUsage(totalBytes: 245 * gb, availableBytes: 40 * gb, purgeableBytes: nil)) == 205
                * gb)
        // An estimate larger than the occupied space can't make it negative.
        #expect(
            MonitorGauge.usedBytes(DiskUsage(totalBytes: 10 * gb, availableBytes: 8 * gb, purgeableBytes: 5 * gb)) == 0)
    }

    @Test func noDiskNoSplit() {
        #expect(MonitorGauge.diskSplit(nil) == nil)
        #expect(MonitorGauge.diskSplit(DiskUsage(totalBytes: 0, availableBytes: 0, purgeableBytes: nil)) == nil)
    }
}

@Suite struct MacModelTests {
    @Test func dropsTheYearAndPicksASymbol() {
        #expect(MacModel(productName: "Mac mini (2024)") == MacModel(name: "Mac mini", symbol: "macmini"))
        #expect(MacModel(productName: "MacBook Pro (14-inch, M4, 2024)").symbol == "laptopcomputer")
        #expect(MacModel(productName: "Mac Studio (2025)").symbol == "macstudio")
        #expect(MacModel(productName: "iMac (24-inch, 2024)") == MacModel(name: "iMac", symbol: "desktopcomputer"))
    }

    @Test func withoutAProductNameItsAMac() {
        #expect(MacModel(productName: nil).name == "Mac")
        #expect(MacModel(productName: "").name == "Mac")
    }

    @Test func theTitleIsTheComputersName() {
        let model = MacModel(productName: "MacBook Air (13-inch, M3, 2024)")
        #expect(model.title(computerName: "Alex’s MacBook Air (2)") == "Alex’s MacBook Air (2)")
        #expect(model.title(computerName: "  Studio\n") == "Studio")
    }

    @Test func withoutAComputerNameTheTitleIsTheModel() {
        let model = MacModel(productName: "MacBook Air (13-inch, M3, 2024)")
        #expect(model.title(computerName: nil) == "MacBook Air")
        #expect(model.title(computerName: "") == "MacBook Air")
        #expect(model.title(computerName: " \t") == "MacBook Air")
        #expect(MacModel(productName: nil).title(computerName: nil) == "Mac")
    }
}

@Suite struct MonitorTrendTests {
    @Test func historyKeepsWhenEachValueWasRecorded() {
        let start = ContinuousClock.now
        var history = MonitorHistory(capacity: 3)
        for (offset, value) in [1.0, 2, 3, 4].enumerated() {
            history.append(value, at: start + .seconds(offset))
        }
        history.appendGap(at: start + .seconds(9))
        #expect(history.values == [3, 4, nil])
        #expect(history.times == [start + .seconds(2), start + .seconds(3), start + .seconds(9)])
        history.removeAll()
        #expect(history.times.isEmpty)
    }

    @Test func pointerPositionIsATimeOnTheAxis() {
        let start = ContinuousClock.now
        let domain = start...(start + .seconds(10))
        #expect(MonitorHistory.time(at: 0.25, reach: 0.01, in: domain) == start + .milliseconds(2500))
        #expect(MonitorHistory.time(at: 1.4, reach: 0.01, in: domain) == start + .seconds(10))
    }

    /// With a single reading, drawn at the right edge, only a pointer within reach of that edge is over it.
    @Test func aSingleMomentIsOnlyAtTheRightEdge() {
        let start = ContinuousClock.now
        #expect(MonitorHistory.time(at: 0.99, reach: 0.02, in: start...start) == start)
        #expect(MonitorHistory.time(at: 0.5, reach: 0.02, in: start...start) == nil)
    }

    @Test func endsAreTheOldestAndNewestTimes() {
        let start = ContinuousClock.now
        var history = MonitorHistory(capacity: 3)
        #expect(history.firstTime == nil && history.lastTime == nil)
        for offset in 0..<2 { history.append(1, at: start + .seconds(offset)) }
        #expect(history.firstTime == start && history.lastTime == start + .seconds(1))
        for offset in 2..<5 { history.append(1, at: start + .seconds(offset)) }  // Wrapped round.
        #expect(history.firstTime == start + .seconds(2) && history.lastTime == start + .seconds(4))
    }

    /// The ends are readings: leading and trailing gaps don't stretch the axis, and all gaps give no axis at all.
    @Test func endsSkipGaps() {
        let start = ContinuousClock.now
        var history = MonitorHistory()
        for (offset, value) in [nil, 0.5, 0.6, nil].enumerated() { history.append(value, at: start + .seconds(offset)) }
        #expect(history.firstTime == start + .seconds(1) && history.lastTime == start + .seconds(2))
        var missing = MonitorHistory()
        for offset in 0..<3 { missing.append(nil, at: start + .seconds(offset)) }
        #expect(missing.firstTime == nil && missing.lastTime == nil)
        #expect(MonitorHistory.domain(of: [missing]) == nil)
        #expect(MonitorHistory.domain(of: [missing, history]) == (start + .seconds(1))...(start + .seconds(2)))
    }

    /// The crosshair snaps to the nearest reading in any of a trend's charts, within the part of the axis shown, never
    /// to a gap.
    @Test func crosshairSnapsToTheNearestReading() {
        let start = ContinuousClock.now
        var load = MonitorHistory()
        var temperature = MonitorHistory()
        for (offset, value) in [0.1, nil, 0.3].enumerated() { load.append(value, at: start + .seconds(offset * 2)) }
        // The other chart's values are recorded a little later in each tick, and it has a reading where load has a gap.
        for (offset, value) in [40.0, 41, nil].enumerated() {
            temperature.append(value, at: start + .seconds(offset * 2) + .milliseconds(5))
        }
        let all = (start - .seconds(10))...(start + .seconds(10))
        #expect(MonitorHistory.nearestReading(to: start + .milliseconds(900), in: [load], within: all) == start)
        // Load's gap doesn't count: past halfway to the reading after it, that one.
        #expect(
            MonitorHistory.nearestReading(to: start + .milliseconds(2100), in: [load], within: all) == start
                + .seconds(4))
        #expect(
            MonitorHistory.nearestReading(to: start + .milliseconds(2100), in: [load, temperature], within: all)
                == start + .milliseconds(2005))
        // Before the first reading (the empty start of a fixed axis), the first one; past the last, the last.
        #expect(MonitorHistory.nearestReading(to: start - .seconds(8), in: [load, temperature], within: all) == start)
        #expect(MonitorHistory.nearestReading(to: start + .seconds(9), in: [load], within: all) == start + .seconds(4))
        // Readings outside the window shown don't count.
        let shown = (start + .seconds(1))...(start + .seconds(10))
        #expect(MonitorHistory.nearestReading(to: start, in: [load], within: shown) == start + .seconds(4))
        #expect(MonitorHistory.nearestReading(to: start, in: [MonitorHistory()], within: all) == nil)
    }

    /// Each chart then shows its own reading from that tick, or nothing where it has a gap.
    @Test func readingNearASnappedTime() throws {
        let start = ContinuousClock.now
        var history = MonitorHistory(capacity: 3)
        for (offset, value) in [0.1, 0.2, nil, 0.4].enumerated() { history.append(value, at: start + .seconds(offset)) }
        let tolerance = Duration.milliseconds(500)
        let near = try #require(history.reading(near: start + .milliseconds(1005), tolerance: tolerance))
        #expect(near.value == 0.2 && near.time == start + .seconds(1))
        #expect(history.reading(near: start + .seconds(2), tolerance: tolerance) == nil)  // The gap.
        #expect(history.reading(near: start + .milliseconds(2900), tolerance: tolerance)?.value == 0.4)
        // Too far from any value (the first one was dropped), or before the history starts.
        #expect(history.reading(near: start + .milliseconds(400), tolerance: tolerance) == nil)
        #expect(history.reading(near: start + .seconds(5), tolerance: tolerance) == nil)
    }

    @Test func visibleMeanUsesBothEdgesAndSkipsGapsAfterWraparound() {
        let start = ContinuousClock.now
        var history = MonitorHistory(capacity: 5)
        for (index, value) in [99.0, 80, 0, nil, 12, 42].enumerated() {
            history.append(value, at: start + .seconds(index))
        }
        #expect(history.mean(in: (start + .seconds(2))...(start + .seconds(4))) == 6)
        #expect(history.mean(in: (start + .seconds(3))...(start + .seconds(3))) == nil)
        #expect(history.mean(in: (start + .seconds(6))...(start + .seconds(8))) == nil)
    }

    @Test func summaryIgnoresGaps() throws {
        var history = MonitorHistory()
        #expect(history.summary == nil)
        for value in [0.2, nil, 0.6, 0.4] { history.append(value) }
        let summary = try #require(history.summary)
        #expect(summary.low == 0.2 && summary.high == 0.6)
        #expect(abs(summary.mean - 0.4) < 1e-9)
    }

    @Test func agoIsShortAndRounded() {
        #expect(MonitorFormat.ago(.milliseconds(400)) == "now")
        #expect(MonitorFormat.ago(.seconds(45)) == "45 s ago")
        #expect(MonitorFormat.ago(.seconds(150)) == "2 min 30 s ago")
        #expect(MonitorFormat.ago(.seconds(120)) == "2 min ago")
        #expect(MonitorFormat.ago(.seconds(420)) == "7 min ago")
    }
}
