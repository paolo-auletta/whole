import Darwin

extension CPUTicks {
    /// Busy share of each core between two readings, from 0 to 1, in the kernel's core order.
    ///
    /// Nil when the core count changed between the readings, or when any core counted no ticks (two reads within one
    /// tick). Then there is nothing honest to report, and a fake zero would read as an idle core.
    public static func loads(from old: [CPUTicks], to new: [CPUTicks]) -> [Double]? {
        guard !new.isEmpty, old.count == new.count else { return nil }
        var loads: [Double] = []
        loads.reserveCapacity(new.count)
        for (before, after) in zip(old, new) {
            guard let load = load(from: before, to: after) else { return nil }
            loads.append(load)
        }
        return loads
    }

    /// Each core's load between two per-core readings, from 0 to 1, with nil for a core that counted no ticks in the
    /// window: one quiet core doesn't hide the others. Nil only when the core count changed or there are no cores.
    public static func coreLoads(from old: [CPUTicks], to new: [CPUTicks]) -> [Double?]? {
        guard !new.isEmpty, old.count == new.count else { return nil }
        return zip(old, new).map { load(from: $0, to: $1) }
    }

    /// Busy share of all cores together between two per-core readings, from 0 to 1: the same figure
    /// `HOST_CPU_LOAD_INFO` gives (the kernel's aggregate is the sum of the per-core counters), from the same two
    /// readings as `loads(from:to:)`. Each core's delta is taken on its own, so one core's counter wrapping is harmless.
    ///
    /// Nil when the core count changed between the readings or no core counted any ticks.
    public static func totalLoad(from old: [CPUTicks], to new: [CPUTicks]) -> Double? {
        guard !new.isEmpty, old.count == new.count else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for (before, after) in zip(old, new) {
            let coreBusy =
                UInt64(after.user &- before.user) + UInt64(after.system &- before.system)
                + UInt64(after.nice &- before.nice)
            busy += coreBusy
            total += coreBusy + UInt64(after.idle &- before.idle)
        }
        guard total > 0 else { return nil }
        return Double(busy) / Double(total)
    }
}

/// Load per core from `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`. Meant for the popover (docs/STACK.md, "Metrics
/// APIs"): the menu bar uses the aggregate `CPULoadSensor`, which doesn't allocate.
public struct CoreLoadSensor: Sendable {
    /// The system call, injectable for tests.
    public struct Calls: Sendable {
        /// Cumulative ticks per core, or nil if the read fails.
        public var readCores: @Sendable () -> [CPUTicks]?

        public init(readCores: @escaping @Sendable () -> [CPUTicks]?) {
            self.readCores = readCores
        }

        public static let live = Calls(readCores: readProcessorTicks)
    }

    private let calls: Calls
    private var previous: [CPUTicks]?

    public init(calls: Calls = .live) {
        self.calls = calls
    }

    /// Load of each core since the previous call, from 0 to 1. Nil on the first call, when the read fails, or when
    /// `CPUTicks.loads(from:to:)` has nothing to report (for example the core count changed: the next call works again).
    public mutating func sample() -> [Double]? {
        guard let ticks = calls.readCores() else { return nil }
        defer { previous = ticks }
        return previous.flatMap { CPUTicks.loads(from: $0, to: ticks) }
    }

    /// Forgets the previous reading, so the next `sample()` only sets a new baseline. Call it when sampling resumes
    /// after a pause.
    public mutating func reset() { previous = nil }

    /// Fetched once: every `mach_host_self()` call adds a reference to the host port.
    private static let host = mach_host_self()

    private static func readProcessorTicks() -> [CPUTicks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard result == KERN_SUCCESS, let info else { return nil }
        // The kernel allocated the array in our address space; give it back whatever happens below.
        defer {
            let size = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), size)
        }
        let stride = Int(CPU_STATE_MAX)
        guard cpuCount > 0, Int(infoCount) >= Int(cpuCount) * stride else { return nil }
        return (0..<Int(cpuCount)).map { cpu in
            // Each core has CPU_STATE_MAX counters, indexed by CPU_STATE_USER, SYSTEM, IDLE, NICE.
            func tick(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[cpu * stride + Int(state)]) }
            return CPUTicks(
                user: tick(CPU_STATE_USER), system: tick(CPU_STATE_SYSTEM), idle: tick(CPU_STATE_IDLE),
                nice: tick(CPU_STATE_NICE))
        }
    }
}
