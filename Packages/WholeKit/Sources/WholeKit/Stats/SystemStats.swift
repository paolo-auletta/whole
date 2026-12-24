import Foundation

/// `whole sys stats` data (docs/CLI.md, "`whole sys stats`"): everything the Monitor popover shows, read on demand.
///
/// Units are bytes, percentages (0–100, one decimal) and °C (one decimal). A reading that can't be taken is `null`,
/// never omitted and never a fake zero. Shared by the app, which encodes it, and the CLI, which decodes it only for
/// human output; `--json` passes the app's data through untouched. Decoding is lenient (missing fields decode as nil,
/// unknown enum values as `unknown`), so a CLI can read a newer app's reply.
public struct SystemStats: Sendable, Equatable, Codable {
    /// When the snapshot was complete: after every read returned or timed out. The CPU window ended at or before it
    /// (`cpu.windowMs` long); the other values are instantaneous readings taken during the request.
    public var sampledAt: Date
    public var cpu: CPU
    public var gpu: GPU
    public var memory: Memory
    public var temperatures: Temperature
    public var disk: Disk

    public init(sampledAt: Date, cpu: CPU, gpu: GPU, memory: Memory, temperatures: Temperature, disk: Disk) {
        self.sampledAt = sampledAt
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.temperatures = temperatures
        self.disk = disk
    }

    /// CPU load measured over `windowMs`, total and per core, from the same two readings.
    public struct CPU: Sendable, Equatable, Codable {
        public var usagePercent: Double?
        /// In the kernel's core order. Nil (not empty) when the per-core load couldn't be measured.
        public var cores: [Core]?
        /// How long the load was measured over, in milliseconds.
        public var windowMs: Int?

        public init(usagePercent: Double?, cores: [Core]?, windowMs: Int?) {
            self.usagePercent = usagePercent
            self.cores = cores
            self.windowMs = windowMs
        }

        /// Loads from 0 to 1, as `CPUTicks` reports them.
        public init(load: Double?, coreLoads: [Double?]?, window: Duration) {
            self.init(
                usagePercent: load.map(percent), cores: coreLoads?.map { Core(usagePercent: $0.map(percent)) },
                windowMs: Int(window.components.seconds * 1000 + window.components.attoseconds / 1_000_000_000_000_000))
        }

        enum CodingKeys: String, CodingKey { case usagePercent, cores, windowMs }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(usagePercent, forKey: .usagePercent)
            try container.encode(cores, forKey: .cores)
            try container.encode(windowMs, forKey: .windowMs)
        }
    }

    /// One core. An object, not a bare number, so per-core fields can be added within `whole/v1`.
    public struct Core: Sendable, Equatable, Codable {
        public var usagePercent: Double?

        public init(usagePercent: Double?) {
            self.usagePercent = usagePercent
        }

        enum CodingKeys: String, CodingKey { case usagePercent }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(usagePercent, forKey: .usagePercent)
        }
    }

    public struct GPU: Sendable, Equatable, Codable {
        /// The busiest accelerator's utilization. Null when no accelerator reports it (VMs).
        public var usagePercent: Double?

        public init(usagePercent: Double?) {
            self.usagePercent = usagePercent
        }

        enum CodingKeys: String, CodingKey { case usagePercent }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(usagePercent, forKey: .usagePercent)
        }
    }

    /// Bytes as `MemoryUsage` defines them ("used" is Activity Monitor's "Memory Used").
    public struct Memory: Sendable, Equatable, Codable {
        public var totalBytes: UInt64?
        public var usedBytes: UInt64?
        public var appBytes: UInt64?
        public var wiredBytes: UInt64?
        public var compressedBytes: UInt64?
        public var cachedBytes: UInt64?
        public var pressure: Pressure?

        public init(
            totalBytes: UInt64?, usedBytes: UInt64?, appBytes: UInt64?, wiredBytes: UInt64?, compressedBytes: UInt64?,
            cachedBytes: UInt64?, pressure: Pressure?
        ) {
            self.totalBytes = totalBytes
            self.usedBytes = usedBytes
            self.appBytes = appBytes
            self.wiredBytes = wiredBytes
            self.compressedBytes = compressedBytes
            self.cachedBytes = cachedBytes
            self.pressure = pressure
        }

        public init(_ usage: MemoryUsage?) {
            self.init(usage, pressure: usage?.pressure)
        }

        /// With the pressure read on its own, so a failed VM counter read doesn't hide it.
        public init(_ usage: MemoryUsage?, pressure: MemoryPressure?) {
            self.init(
                totalBytes: usage?.totalBytes, usedBytes: usage?.usedBytes, appBytes: usage?.appBytes,
                wiredBytes: usage?.wiredBytes, compressedBytes: usage?.compressedBytes, cachedBytes: usage?.cachedBytes,
                pressure: pressure.map(Pressure.init))
        }

        /// The kernel's memory pressure level. Extensible: readers treat an unknown value as `unknown`.
        public enum Pressure: String, Sendable, Equatable, Codable {
            case normal
            case warning
            case critical
            case unknown

            public init(_ pressure: MemoryPressure) {
                switch pressure {
                case .normal: self = .normal
                case .warning: self = .warning
                case .critical: self = .critical
                }
            }

            public init(from decoder: any Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
            }
        }

        enum CodingKeys: String, CodingKey {
            case totalBytes, usedBytes, appBytes, wiredBytes, compressedBytes, cachedBytes, pressure
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(totalBytes, forKey: .totalBytes)
            try container.encode(usedBytes, forKey: .usedBytes)
            try container.encode(appBytes, forKey: .appBytes)
            try container.encode(wiredBytes, forKey: .wiredBytes)
            try container.encode(compressedBytes, forKey: .compressedBytes)
            try container.encode(cachedBytes, forKey: .cachedBytes)
            try container.encode(pressure, forKey: .pressure)
        }
    }

    /// Averages of each group's sensors (see `Temperatures`), and the hotter of the two.
    public struct Temperature: Sendable, Equatable, Codable {
        public var cpuCelsius: Double?
        public var gpuCelsius: Double?
        /// The higher of `cpuCelsius` and `gpuCelsius`: the hotter group's average, not the hottest single sensor.
        public var hottestCelsius: Double?

        public init(cpuCelsius: Double?, gpuCelsius: Double?, hottestCelsius: Double?) {
            self.cpuCelsius = cpuCelsius
            self.gpuCelsius = gpuCelsius
            self.hottestCelsius = hottestCelsius
        }

        public init(_ temperatures: Temperatures?) {
            let cpu = temperatures?.cpu.map(celsius)
            let gpu = temperatures?.gpu.map(celsius)
            self.init(cpuCelsius: cpu, gpuCelsius: gpu, hottestCelsius: SystemStats.hottest(cpu, gpu))
        }

        enum CodingKeys: String, CodingKey { case cpuCelsius, gpuCelsius, hottestCelsius }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(cpuCelsius, forKey: .cpuCelsius)
            try container.encode(gpuCelsius, forKey: .gpuCelsius)
            try container.encode(hottestCelsius, forKey: .hottestCelsius)
        }
    }

    /// The boot volume, as `DiskUsage` defines it: `availableBytes` is certainly free, `purgeableBytes` an estimate.
    public struct Disk: Sendable, Equatable, Codable {
        public var totalBytes: UInt64?
        public var availableBytes: UInt64?
        public var purgeableBytes: UInt64?

        public init(totalBytes: UInt64?, availableBytes: UInt64?, purgeableBytes: UInt64?) {
            self.totalBytes = totalBytes
            self.availableBytes = availableBytes
            self.purgeableBytes = purgeableBytes
        }

        public init(_ usage: DiskUsage?) {
            self.init(
                totalBytes: usage?.totalBytes, availableBytes: usage?.availableBytes,
                purgeableBytes: usage?.purgeableBytes)
        }

        enum CodingKeys: String, CodingKey { case totalBytes, availableBytes, purgeableBytes }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(totalBytes, forKey: .totalBytes)
            try container.encode(availableBytes, forKey: .availableBytes)
            try container.encode(purgeableBytes, forKey: .purgeableBytes)
        }
    }

    /// The higher of two readings, or whichever exists.
    static func hottest(_ a: Double?, _ b: Double?) -> Double? {
        switch (a, b) {
        case (let a?, let b?): max(a, b)
        case (let value?, nil), (nil, let value?): value
        case (nil, nil): nil
        }
    }
}

/// A 0–1 share as a percentage with one decimal.
func percent(_ share: Double) -> Double { (share * 1000).rounded() / 10 }

/// Degrees with one decimal.
func celsius(_ value: Double) -> Double { (value * 10).rounded() / 10 }
