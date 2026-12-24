import Darwin

/// Cumulative CPU ticks for one core or for all cores together, as the kernel counts them.
///
/// The counters are 32-bit and wrap, so only the difference between two readings means anything.
public struct CPUTicks: Sendable, Equatable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    /// Busy share of the ticks between two readings, from 0 to 1. Nil when no ticks elapsed.
    public static func load(from old: CPUTicks, to new: CPUTicks) -> Double? {
        // Wrapping subtraction gives the right delta across a counter wrap.
        let busy = UInt64(new.user &- old.user) + UInt64(new.system &- old.system) + UInt64(new.nice &- old.nice)
        let total = busy + UInt64(new.idle &- old.idle)
        guard total > 0 else { return nil }
        return Double(busy) / Double(total)
    }
}

/// Aggregate CPU load from `HOST_CPU_LOAD_INFO`: one syscall per sample, no allocation.
public struct CPULoadSensor: Sendable {
    private var previous: CPUTicks?

    public init() {}

    /// Load since the previous call, from 0 to 1. Nil on the first call or when the read fails.
    public mutating func sample() -> Double? {
        guard let ticks = Self.read() else { return nil }
        defer { previous = ticks }
        return previous.flatMap { CPUTicks.load(from: $0, to: ticks) }
    }

    /// Forgets the previous reading, so the next `sample()` only sets a new baseline. Call it when sampling resumes
    /// after a pause, or the first value would average the whole pause.
    public mutating func reset() { previous = nil }

    /// Fetched once: every `mach_host_self()` call adds a reference to the host port.
    private static let host = mach_host_self()

    private static func read() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks  // Indexed by CPU_STATE_USER, SYSTEM, IDLE, NICE.
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }
}
