import Dispatch
import Foundation

/// Reads `SystemStats` on demand for IPC requests, so `whole sys stats` is never stale while the popover is closed and
/// the sampling clock only measures the menu bar's aggregate CPU. Independent of the clock: it adds no timer and keeps
/// no state between requests, so an idle app pays nothing for it.
///
/// **How a sample is taken.** The per-core CPU ticks are read once, then GPU, memory, temperatures and disk are read
/// side by side, each on its own serial queue (blocking calls stay off the main actor and the cooperative pool; see
/// `BlockingReader`), while the request waits `cpuWindow` without blocking a thread. Then the ticks are read again: CPU
/// total and per-core loads both come from those two readings. A request takes about
/// `max(cpuWindow, slowest read)` (the disk's purge estimate: 40–80 ms on an M4), never the sum. A read that takes
/// longer than `readTimeout` is `null` in the reply.
///
/// **Why a fresh window per request** rather than the clock's previous reading: CPU load is a delta, and the clock's
/// baseline can be seconds old (or from before a pause), which would average whatever happened since. A short window
/// measured now is what "never stale" means. 500 ms gives each core about 50 scheduler ticks (2 % resolution) at a
/// cost agents barely notice.
public final class SystemStatsSampler: Sendable {
    /// The reads, injectable for tests. Each returns nil when it can't read anything.
    public struct Calls: Sendable {
        /// Cumulative ticks per core (`CoreLoadSensor.Calls.readCores`).
        public var readCores: @Sendable () -> [CPUTicks]?
        /// GPU utilization from 0 to 1.
        public var gpu: @Sendable () -> Double?
        public var memory: @Sendable () -> MemoryUsage?
        /// Blocks about 10 ms.
        public var temperatures: @Sendable () -> Temperatures?
        /// Blocks 40–80 ms.
        public var disk: @Sendable () -> DiskUsage?
        /// Memory pressure alone, for `status`: readable even when the VM counters behind `memory` aren't.
        public var memoryPressure: @Sendable () -> MemoryPressure?
        /// Total and free space without the purge estimate (`DiskSensor.capacity`), so it doesn't block: `status`'s
        /// free space, and `sys stats`'s disk when the full read times out.
        public var diskCapacity: @Sendable () -> VolumeCapacities?
        /// Waits out the CPU window. Must not block a thread.
        public var sleep: @Sendable (Duration) async -> Void

        public init(
            readCores: @escaping @Sendable () -> [CPUTicks]?,
            gpu: @escaping @Sendable () -> Double?,
            memory: @escaping @Sendable () -> MemoryUsage?,
            temperatures: @escaping @Sendable () -> Temperatures?,
            disk: @escaping @Sendable () -> DiskUsage?,
            memoryPressure: @escaping @Sendable () -> MemoryPressure?,
            diskCapacity: @escaping @Sendable () -> VolumeCapacities?,
            sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        ) {
            self.readCores = readCores
            self.gpu = gpu
            self.memory = memory
            self.temperatures = temperatures
            self.disk = disk
            self.memoryPressure = memoryPressure
            self.diskCapacity = diskCapacity
            self.sleep = sleep
        }

        /// The real sensors. Opens its own temperature sensor (SMC and HID handles), lazily on the first read.
        public static func live() -> Calls {
            let gpu = GPUSensor()
            let memory = MemorySensor()
            let temperatures = SystemTemperatureSensor()
            let disk = DiskSensor()
            return Calls(
                readCores: CoreLoadSensor.Calls.live.readCores,
                gpu: { gpu.sample() },
                memory: { memory.sample() },
                temperatures: { temperatures.sample() },
                disk: { disk.sample() },
                memoryPressure: { MemorySensor.Calls.live.pressureLevel().flatMap(MemoryPressure.init) },
                diskCapacity: { DiskSensor.capacity() })
        }
    }

    public static let defaultCPUWindow: Duration = .milliseconds(500)
    public static let defaultReadTimeout: Duration = .seconds(1)

    private let calls: Calls
    private let cpuWindow: Duration
    private let gpu: BlockingReader<Double>
    private let memory: BlockingReader<MemoryUsage>
    private let temperatures: BlockingReader<Temperatures>
    private let disk: BlockingReader<DiskUsage>
    private let memoryPressure: BlockingReader<MemoryPressure>
    private let diskCapacity: BlockingReader<VolumeCapacities>

    public init(
        calls: Calls, cpuWindow: Duration = defaultCPUWindow, readTimeout: Duration = defaultReadTimeout
    ) {
        self.calls = calls
        self.cpuWindow = cpuWindow
        // One serial queue per read. The headline's reads get their own, so a stalled detail read (the purge
        // estimate, the VM counters) can't hold them up.
        func queue(_ name: String) -> DispatchQueue { DispatchQueue(label: "dev.whole.stats.\(name)") }
        gpu = BlockingReader(on: queue("gpu"), timeout: readTimeout, calls.gpu)
        memory = BlockingReader(on: queue("memory"), timeout: readTimeout, calls.memory)
        temperatures = BlockingReader(on: queue("temperatures"), timeout: readTimeout, calls.temperatures)
        disk = BlockingReader(on: queue("disk"), timeout: readTimeout, calls.disk)
        memoryPressure = BlockingReader(on: queue("memory-pressure"), timeout: readTimeout, calls.memoryPressure)
        diskCapacity = BlockingReader(on: queue("disk-capacity"), timeout: readTimeout, calls.diskCapacity)
    }

    /// Everything `whole sys stats` reports, read now.
    public func sample() async -> SystemStats {
        async let gpu = self.gpu.value()
        async let memory = self.memory.value()
        async let temperatures = self.temperatures.value()
        async let disk = self.disk.value()
        // Pressure and capacity are read on their own too, as for `status`: they survive the VM counters or the purge
        // estimate failing or stalling. A disk read that fails keeps total and free space, with purgeable `null`.
        async let pressure = memoryPressure.value()
        async let capacity = diskCapacity.value()
        let cpu = await measureCPU()
        let (gpuValue, memoryValue, temperatureValue, fullDisk) = await (gpu, memory, temperatures, disk)
        let (pressureValue, capacityValue) = await (pressure, capacity)
        let diskValue = fullDisk ?? capacityValue.flatMap(DiskUsage.init)
        // When the snapshot is complete: after every read has returned or timed out.
        return SystemStats(
            sampledAt: Date(), cpu: cpu, gpu: .init(usagePercent: gpuValue.map(percent)),
            memory: .init(memoryValue, pressure: pressureValue), temperatures: .init(temperatureValue),
            disk: .init(diskValue))
    }

    /// The values `whole status` shows beside the clock's CPU sample, read now: no CPU window, and only the reads
    /// each value needs (pressure alone, free space without the slow purge estimate), so a failing detail read can't
    /// take a headline value with it.
    public func headline() async -> StatusSnapshot.Headline {
        async let pressure = memoryPressure.value()
        async let temperatures = self.temperatures.value()
        async let capacity = diskCapacity.value()
        let volume = await capacity
        return StatusSnapshot.Headline(
            memory: .init(pressure: await pressure.map(SystemStats.Memory.Pressure.init)),
            temperatures: .init(hottestCelsius: SystemStats.Temperature(await temperatures).hottestCelsius),
            disk: .init(
                availableBytes: volume?.available.flatMap { $0 >= 0 ? UInt64($0) : nil },
                totalBytes: volume?.total.flatMap { $0 > 0 ? UInt64($0) : nil }))
    }

    /// Two per-core readings `cpuWindow` apart. The core counters are a cheap Mach call (no I/O), read in place.
    private func measureCPU() async -> SystemStats.CPU {
        let clock = ContinuousClock()
        guard let first = calls.readCores() else { return .init(usagePercent: nil, cores: nil, windowMs: nil) }
        let start = clock.now
        await calls.sleep(cpuWindow)
        // A cancelled request (its client went away) would otherwise take the second reading right away, over a
        // window too short to mean anything. Nobody reads the reply, so there's nothing to measure.
        guard !Task.isCancelled else { return .init(usagePercent: nil, cores: nil, windowMs: nil) }
        guard let second = calls.readCores() else { return .init(usagePercent: nil, cores: nil, windowMs: nil) }
        let window = start.duration(to: clock.now)
        return .init(
            load: CPUTicks.totalLoad(from: first, to: second), coreLoads: CPUTicks.coreLoads(from: first, to: second),
            window: window)
    }
}
