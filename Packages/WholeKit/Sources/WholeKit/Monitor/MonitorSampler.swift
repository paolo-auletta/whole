import Synchronization

/// What one background read asks for.
public struct MonitorRequest: Sendable, Equatable {
    /// The metrics to read: the temperature sensor for the CPU or the GPU (it reads both), GPU load for the GPU,
    /// memory for RAM. The aggregate CPU load isn't here: the app reads it on the main thread.
    public var metrics: Set<MonitorMetric>
    /// Also read the popover's detail: the disk, when it's due. Only while the popover is open (docs/STACK.md,
    /// "Sampling").
    public var detail: Bool
    /// Also read the per-core load. Only while the CPU trend is open: the overview doesn't show it.
    public var cores: Bool
    /// Also read the apps using the network, when they're due (`NetworkAppsSensor.isDue`). Only while the Network
    /// section's drawer is open: each read starts `nettop`.
    public var apps: Bool
    /// The direction the apps are ranked by: the open chart's (`NetworkDirection`); both together when nil.
    public var appsRanking: NetworkDirection?
    /// Start over: forget the per-core baseline and when the disk was last read. Set on the first read after a pause
    /// and when the popover opens.
    public var restart: Bool
    /// Forget the throughput's baseline: the first read after a pause, so no rate spans it (the network's own delta
    /// sensor; it keeps its baseline when the popover opens, so the charts go on without a gap).
    public var restartNetwork: Bool
    /// Forget the apps' baseline: the first read of each Network section session, so no rate spans two.
    public var restartApps: Bool

    public init(
        metrics: Set<MonitorMetric> = Set(MonitorMetric.allCases), detail: Bool, cores: Bool = false,
        apps: Bool = false, appsRanking: NetworkDirection? = nil, restart: Bool = false, restartNetwork: Bool = false,
        restartApps: Bool = false
    ) {
        self.metrics = metrics
        self.detail = detail
        self.cores = cores
        self.apps = apps
        self.appsRanking = appsRanking
        self.restart = restart
        self.restartNetwork = restartNetwork
        self.restartApps = restartApps
    }
}

/// The result of one `MonitorSampler.sample(_:now:)`.
///
/// Temperatures, GPU load and memory are read when their metric is in the request (`MonitorRequest.metrics`), which
/// the caller knows: for those, nil means they couldn't be read. The detail fields are nil both when they weren't read
/// and when they couldn't be: `coresRead` and `diskRead` tell the two apart, so a skipped read never erases a shown
/// value.
public struct MonitorReadings: Sendable, Equatable {
    /// Nil when no sensor is readable (CI VMs have none).
    public var temperatures: Temperatures?
    /// GPU load from 0 to 1. Nil when no accelerator reports it (CI VMs have no GPU).
    public var gpu: Double?
    /// Nil when the VM counters can't be read.
    public var memory: MemoryUsage?
    /// Nil on the first read (it only sets the baseline) and when the interface counters can't be read.
    public var network: NetworkRate?
    /// The apps using the network, when they were read (nil when they weren't).
    public var apps: NetworkAppsReading?
    /// Whether `cores` was read.
    public var coresRead: Bool
    /// Nil on the first detail read (it only sets the baseline) and when the read fails.
    public var cores: [Double]?
    /// Whether `disk` was read. It's read less often than the rest.
    public var diskRead: Bool
    public var disk: DiskUsage?
    /// When the charted values (temperatures, GPU, memory) were read: before the per-core load and the disk, which
    /// can be slow, so a late disk read doesn't make them look newer than they are. Nil means when they're applied.
    public var measuredAt: ContinuousClock.Instant?

    public init(
        temperatures: Temperatures?, gpu: Double? = nil, memory: MemoryUsage? = nil, network: NetworkRate? = nil,
        coresRead: Bool = false, cores: [Double]? = nil, apps: NetworkAppsReading? = nil,
        diskRead: Bool = false, disk: DiskUsage? = nil, measuredAt: ContinuousClock.Instant? = nil
    ) {
        self.measuredAt = measuredAt
        self.temperatures = temperatures
        self.gpu = gpu
        self.memory = memory
        self.network = network
        self.apps = apps
        self.coresRead = coresRead
        self.cores = cores
        self.diskRead = diskRead
        self.disk = disk
    }
}

/// The Monitor's reads that are too slow or too heavy for the main thread, driven by the app's one sampling clock.
///
/// Each read covers the metrics the tick is due for (`MonitorRequest.metrics`): the temperatures for the CPU and the
/// GPU (about 10 ms, blocking; one sensor read gives both), GPU load (one I/O Registry property, about 30–50 µs) and
/// memory (`host_statistics64` plus two sysctls, a few µs), so their trends have a history when the popover opens,
/// like the CPU's. While the popover is open it also reads the disk every `diskInterval` (40–80 ms, blocking), and
/// while the CPU trend is open, per-core load. The aggregate CPU load stays on the main thread with the clock: it's
/// one syscall, and `whole status` reads it from there.
///
/// **Blocks**: call `sample(_:now:)` from a background queue, never the main thread. Calls are serialized, so a second
/// caller waits for the first.
public final class MonitorSampler: Sendable {
    /// How often the popover re-reads the disk: its free space changes slowly, and the read is the slowest one.
    public static let diskInterval: Duration = .seconds(10)

    /// The sensors, injectable for tests.
    public struct Sensors: Sendable {
        public var temperatures: any TemperatureSensing
        public var cores: CoreLoadSensor
        public var gpu: GPUSensor
        public var memory: MemorySensor
        public var disk: DiskSensor
        public var network: ThroughputSensor
        public var apps: NetworkAppsSensor

        public init(
            temperatures: any TemperatureSensing, cores: CoreLoadSensor = CoreLoadSensor(),
            gpu: GPUSensor = GPUSensor(),
            memory: MemorySensor = MemorySensor(), disk: DiskSensor = DiskSensor(),
            network: ThroughputSensor = ThroughputSensor(), apps: NetworkAppsSensor = NetworkAppsSensor()
        ) {
            self.temperatures = temperatures
            self.cores = cores
            self.gpu = gpu
            self.memory = memory
            self.disk = disk
            self.network = network
            self.apps = apps
        }

        /// This Mac's sensors. Nothing is opened until the first read.
        public static func live() -> Sensors { Sensors(temperatures: SystemTemperatureSensor()) }
    }

    private struct State {
        var sensors: Sensors
        var lastDiskRead: ContinuousClock.Instant?
    }

    private let state: Mutex<State>

    public init(sensors: Sensors = .live()) {
        state = Mutex(State(sensors: sensors))
    }

    public func sample(_ request: MonitorRequest, now: ContinuousClock.Instant = .now) -> MonitorReadings {
        state.withLock { state in
            // While no trend is open the per-core sensor isn't read, so its baseline would go stale: drop it, and the
            // next per-core read starts fresh. Likewise the disk's last read while the popover is closed.
            if request.restart || !request.cores { state.sensors.cores.reset() }
            if request.restart || !request.detail { state.lastDiskRead = nil }
            if request.restart || request.restartApps || !request.apps { state.sensors.apps.reset() }
            if request.restartNetwork { state.sensors.network.reset() }
            let metrics = request.metrics
            var readings = MonitorReadings(
                temperatures: metrics.contains(.cpu) || metrics.contains(.gpu)
                    ? state.sensors.temperatures.sample() : nil,
                gpu: metrics.contains(.gpu) ? state.sensors.gpu.sample() : nil,
                memory: metrics.contains(.memory) ? state.sensors.memory.sample() : nil,
                network: metrics.contains(.network) ? state.sensors.network.sample(now: now) : nil)
            readings.measuredAt = .now
            if request.cores {
                readings.coresRead = true
                readings.cores = state.sensors.cores.sample()
            }
            if request.apps, state.sensors.apps.isDue(at: now) {
                readings.apps = state.sensors.apps.sample(now: now, rankedBy: request.appsRanking)
            }
            guard request.detail else { return readings }
            if state.lastDiskRead.map({ now - $0 >= Self.diskInterval }) ?? true {
                readings.diskRead = true
                readings.disk = state.sensors.disk.sample()
                state.lastDiskRead = now
            }
            return readings
        }
    }
}
