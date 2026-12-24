import Darwin
import Synchronization
import Testing
import WholeKit

@Suite struct CoreLoadTests {
    private func ticks(user: UInt32, idle: UInt32) -> CPUTicks {
        CPUTicks(user: user, system: 0, idle: idle, nice: 0)
    }

    @Test func loadsAreBusySharePerCore() {
        let old = [ticks(user: 0, idle: 0), ticks(user: 10, idle: 10), CPUTicks(user: 0, system: 0, idle: 0, nice: 0)]
        let new = [
            ticks(user: 0, idle: 100), ticks(user: 85, idle: 35), CPUTicks(user: 10, system: 20, idle: 10, nice: 10),
        ]
        #expect(CPUTicks.loads(from: old, to: new) == [0, 0.75, 0.8])
    }

    @Test func loadsSurviveCounterWrap() {
        let old = [ticks(user: .max - 4, idle: .max - 14)]
        let new = [ticks(user: 5, idle: 5)]
        #expect(CPUTicks.loads(from: old, to: new) == [10.0 / 30.0])
    }

    @Test func loadsAreNilWhenTheCoreCountChanges() {
        let one = [ticks(user: 0, idle: 0)]
        let two = [ticks(user: 1, idle: 1), ticks(user: 1, idle: 1)]
        #expect(CPUTicks.loads(from: one, to: two) == nil)
        #expect(CPUTicks.loads(from: two, to: one) == nil)
        #expect(CPUTicks.loads(from: [], to: []) == nil)
    }

    @Test func loadsAreNilWhenACoreCountedNoTicks() {
        let old = [ticks(user: 0, idle: 0), ticks(user: 5, idle: 5)]
        let new = [ticks(user: 10, idle: 10), ticks(user: 5, idle: 5)]
        #expect(CPUTicks.loads(from: old, to: new) == nil)
    }

    @Test func sensorPrimesThenReportsAndResets() {
        let readings = Mutex([
            [ticks(user: 0, idle: 0), ticks(user: 0, idle: 0)],
            [ticks(user: 50, idle: 50), ticks(user: 0, idle: 100)],
            [ticks(user: 60, idle: 140), ticks(user: 100, idle: 100)],
        ])
        var sensor = CoreLoadSensor(
            calls: .init(readCores: { readings.withLock { $0.isEmpty ? nil : $0.removeFirst() } }))
        #expect(sensor.sample() == nil)  // Baseline.
        #expect(sensor.sample() == [0.5, 0])
        sensor.reset()
        #expect(sensor.sample() == nil)  // Baseline again after reset.
        #expect(sensor.sample() == nil)  // Read fails.
    }

    @Test func failedReadKeepsTheBaseline() {
        let readings = Mutex<[[CPUTicks]?]>([[ticks(user: 0, idle: 0)], nil, [ticks(user: 1, idle: 3)]])
        var sensor = CoreLoadSensor(calls: .init(readCores: { readings.withLock { $0.removeFirst() } }))
        #expect(sensor.sample() == nil)
        #expect(sensor.sample() == nil)
        #expect(sensor.sample() == [0.25])
    }

    @Test func sensorReadsTheHost() throws {
        var sensor = CoreLoadSensor()
        #expect(sensor.sample() == nil)
        usleep(50_000)  // Several 10 ms scheduler ticks, so every core has counted some (idle ones included).
        let sample = sensor.sample()
        let loads = try #require(sample)
        #expect(!loads.isEmpty)
        #expect(loads.allSatisfy { (0...1).contains($0) })
    }
}

@Suite struct GPUSensorTests {
    @Test func utilizationIsTheBusiestAcceleratorsShare() {
        let stats: [[String: Int64]] = [
            ["Device Utilization %": 12, "Renderer Utilization %": 40],
            ["Device Utilization %": 37],
        ]
        #expect(GPUSensor.utilization(from: stats) == 0.37)
    }

    @Test func utilizationIsClamped() {
        #expect(GPUSensor.utilization(from: [["Device Utilization %": 140]]) == 1)
        #expect(GPUSensor.utilization(from: [["Device Utilization %": -3]]) == 0)
    }

    @Test func utilizationIsNilWithoutTheKey() {
        #expect(GPUSensor.utilization(from: []) == nil)
        #expect(GPUSensor.utilization(from: [["Renderer Utilization %": 40]]) == nil)
    }

    @Test func sensorUsesTheRegistryRead() {
        #expect(GPUSensor(calls: .init(performanceStatistics: { [["Device Utilization %": 50]] })).sample() == 0.5)
        #expect(GPUSensor(calls: .init(performanceStatistics: { [] })).sample() == nil)  // No accelerator (a VM).
        #expect(GPUSensor(calls: .init(performanceStatistics: { nil })).sample() == nil)  // Registry read failed.
    }

    @Test func sensorReadsTheRegistry() {
        // CI VMs may have no accelerator: then nil, never a fake zero.
        if let utilization = GPUSensor().sample() {
            #expect((0...1).contains(utilization))
        }
    }
}

@Suite struct MemorySensorTests {
    private let pages = VMPageCounts(
        pageSize: 16_384, anonymous: 400, purgeable: 100, wired: 200, compressed: 50, external: 150)

    @Test func usedIsAppPlusWiredPlusCompressed() {
        let usage = MemoryUsage(totalBytes: 16_384 * 2_000, pages: pages, pressure: .normal)
        #expect(usage.appBytes == 16_384 * 300)
        #expect(usage.wiredBytes == 16_384 * 200)
        #expect(usage.compressedBytes == 16_384 * 50)
        #expect(usage.usedBytes == 16_384 * 550)
        #expect(usage.cachedBytes == 16_384 * 250)  // File-backed + purgeable.
        #expect(usage.pressure == .normal)
    }

    @Test func usedSaturatesOnInconsistentCounters() {
        // Counters aren't read atomically: purgeable above anonymous gives zero app memory, not a trap.
        var odd = pages
        odd.purgeable = 500
        #expect(MemoryUsage(totalBytes: 1 << 30, pages: odd, pressure: nil).appBytes == 0)
        // Used never exceeds physical memory.
        #expect(MemoryUsage(totalBytes: 16_384 * 100, pages: pages, pressure: nil).usedBytes == 16_384 * 100)
        // Huge counts don't overflow.
        let huge = VMPageCounts(pageSize: .max, anonymous: 2, purgeable: 0, wired: .max, compressed: 1, external: 1)
        #expect(MemoryUsage(totalBytes: 1 << 34, pages: huge, pressure: nil).usedBytes == 1 << 34)
    }

    @Test func pressureLevels() {
        #expect(MemoryPressure(level: 1) == .normal)
        #expect(MemoryPressure(level: 2) == .warning)
        #expect(MemoryPressure(level: 4) == .critical)
        #expect(MemoryPressure(level: 0) == nil)
        #expect(MemoryPressure(level: 3) == nil)
    }

    private func sensor(pages: VMPageCounts?, total: UInt64?, level: Int32?) -> MemorySensor {
        MemorySensor(calls: .init(vmPageCounts: { pages }, physicalMemory: { total }, pressureLevel: { level }))
    }

    @Test func sensorCombinesTheCalls() {
        let usage = sensor(pages: pages, total: 1 << 34, level: 2).sample()
        #expect(usage?.usedBytes == 16_384 * 550)
        #expect(usage?.totalBytes == 1 << 34)
        #expect(usage?.pressure == .warning)
    }

    @Test func zeroPageSizeIsNilNotZero() {
        var zero = pages
        zero.pageSize = 0
        #expect(sensor(pages: zero, total: 1 << 34, level: 1).sample() == nil)
    }

    @Test func missingPressureOnlyLeavesPressureNil() {
        let usage = sensor(pages: pages, total: 1 << 34, level: nil).sample()
        #expect(usage != nil)
        #expect(usage?.pressure == nil)
        #expect(sensor(pages: pages, total: 1 << 34, level: 7).sample()?.pressure == nil)
    }

    @Test func sensorIsNilWithoutCountersOrTotal() {
        #expect(sensor(pages: nil, total: 1 << 34, level: 1).sample() == nil)
        #expect(sensor(pages: pages, total: nil, level: 1).sample() == nil)
        #expect(sensor(pages: pages, total: 0, level: 1).sample() == nil)
    }

    @Test func sensorReadsTheHost() throws {
        let usage = try #require(MemorySensor().sample())
        #expect(usage.totalBytes > 0)
        #expect(usage.usedBytes > 0)
        #expect(usage.usedBytes <= usage.totalBytes)
        #expect(usage.pressure != nil)
    }
}

@Suite struct DiskSensorTests {
    @Test func purgeableIsFindersFigureMinusFreeSpace() {
        let usage = DiskUsage(VolumeCapacities(total: 1_000, available: 300, availableForImportantUsage: 420))
        #expect(usage == DiskUsage(totalBytes: 1_000, availableBytes: 300, purgeableBytes: 120))
    }

    @Test func purgeableIsClampedAtZero() {
        let usage = DiskUsage(VolumeCapacities(total: 1_000, available: 300, availableForImportantUsage: 280))
        #expect(usage?.purgeableBytes == 0)
    }

    @Test func unusableEstimateIsNilNotZero() {
        // Foundation reports 0 for volumes it can't estimate; with free space, that isn't "nothing purgeable".
        let zero = DiskUsage(VolumeCapacities(total: 1_000, available: 300, availableForImportantUsage: 0))
        #expect(zero == DiskUsage(totalBytes: 1_000, availableBytes: 300, purgeableBytes: nil))
        let negative = DiskUsage(VolumeCapacities(total: 1_000, available: 300, availableForImportantUsage: .min))
        #expect(negative == DiskUsage(totalBytes: 1_000, availableBytes: 300, purgeableBytes: nil))
        // A full disk with nothing to purge really is zero.
        let full = DiskUsage(VolumeCapacities(total: 1_000, available: 0, availableForImportantUsage: 0))
        #expect(full?.purgeableBytes == 0)
    }

    @Test func purgeableIsNilWithoutFindersFigure() {
        let usage = DiskUsage(VolumeCapacities(total: 1_000, available: 300, availableForImportantUsage: nil))
        #expect(usage == DiskUsage(totalBytes: 1_000, availableBytes: 300, purgeableBytes: nil))
    }

    @Test func availableAndEstimateAreCappedAtTotal() {
        let full = DiskUsage(VolumeCapacities(total: 1_000, available: 1_200, availableForImportantUsage: 1_300))
        #expect(full == DiskUsage(totalBytes: 1_000, availableBytes: 1_000, purgeableBytes: 0))
        let over = DiskUsage(VolumeCapacities(total: 1_000, available: 800, availableForImportantUsage: 1_200))
        #expect(over == DiskUsage(totalBytes: 1_000, availableBytes: 800, purgeableBytes: 200))
    }

    @Test func usageIsNilWithoutTotalOrAvailable() {
        #expect(DiskUsage(VolumeCapacities(total: nil, available: 1, availableForImportantUsage: 1)) == nil)
        #expect(DiskUsage(VolumeCapacities(total: 0, available: 0, availableForImportantUsage: 0)) == nil)
        #expect(DiskUsage(VolumeCapacities(total: 10, available: nil, availableForImportantUsage: 1)) == nil)
        #expect(DiskUsage(VolumeCapacities(total: 10, available: -1, availableForImportantUsage: 1)) == nil)
    }

    @Test func sensorReadsTheGivenPath() {
        let paths = Mutex<[String]>([])
        let sensor = DiskSensor(
            path: "/Volumes/X",
            calls: .init(capacities: { path in
                paths.withLock { $0.append(path) }
                return VolumeCapacities(total: 10, available: 4, availableForImportantUsage: 6)
            }))
        #expect(sensor.sample() == DiskUsage(totalBytes: 10, availableBytes: 4, purgeableBytes: 2))
        #expect(paths.withLock { $0 } == ["/Volumes/X"])
        #expect(DiskSensor(calls: .init(capacities: { _ in nil })).sample() == nil)
    }

    @Test func sensorReadsTheBootVolume() throws {
        let usage = try #require(DiskSensor().sample())
        #expect(usage.totalBytes > 0)
        #expect(usage.availableBytes <= usage.totalBytes)
    }
}
