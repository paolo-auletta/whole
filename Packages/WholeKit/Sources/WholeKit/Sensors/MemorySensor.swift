import Darwin

/// The kernel's memory pressure level, from `kern.memorystatus_vm_pressure_level`. The same three states as the
/// colors of Activity Monitor's "Memory Pressure" graph.
public enum MemoryPressure: String, Sendable, Equatable, Codable {
    case normal, warning, critical

    /// Maps the sysctl's value, which uses the exported dispatch memory-pressure values
    /// (`DISPATCH_MEMORYPRESSURE_NORMAL` 1, `_WARN` 2, `_CRITICAL` 4; XNU reports its internal "urgent" level as
    /// warning). Not XNU's internal `kVMPressure*` enum, whose numbers differ. Nil for any other value, rather than
    /// guessing.
    public init?(level: Int32) {
        switch level {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: return nil
        }
    }
}

/// The page counts from `host_statistics64(HOST_VM_INFO64)` that `MemoryUsage` needs.
public struct VMPageCounts: Sendable, Equatable {
    /// Bytes per page (16 KiB on Apple Silicon).
    public var pageSize: UInt64
    /// Anonymous pages: memory apps allocated themselves (`internal_page_count`). Includes `purgeable`.
    public var anonymous: UInt64
    /// Pages apps marked as volatile, which the kernel may drop without asking (`purgeable_count`).
    public var purgeable: UInt64
    /// Pages locked in RAM, mostly the kernel's (`wire_count`).
    public var wired: UInt64
    /// Pages the compressor occupies: the compressed size, not what it holds (`compressor_page_count`).
    public var compressed: UInt64
    /// File-backed pages: cached file contents the kernel can drop or reload (`external_page_count`).
    public var external: UInt64

    public init(
        pageSize: UInt64, anonymous: UInt64, purgeable: UInt64, wired: UInt64, compressed: UInt64, external: UInt64
    ) {
        self.pageSize = pageSize
        self.anonymous = anonymous
        self.purgeable = purgeable
        self.wired = wired
        self.compressed = compressed
        self.external = external
    }
}

/// Memory use in bytes, and the pressure level.
///
/// **"Used" is Activity Monitor's "Memory Used":** app memory + wired + compressed, where app memory is anonymous pages
/// minus purgeable ones. It leaves out cached files and purgeable pages, which the kernel hands back as soon as
/// something needs them, so a Mac that has been up for a while doesn't look full just because it caches files. That's
/// also why "used" alone says little about whether the Mac is short of memory: `pressure` answers that.
public struct MemoryUsage: Sendable, Equatable {
    /// Physical memory (`hw.memsize`).
    public var totalBytes: UInt64
    /// App memory + wired + compressed. Never more than `totalBytes`.
    public var usedBytes: UInt64
    /// Anonymous pages minus purgeable ones (Activity Monitor's "App Memory").
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    /// What the compressor occupies in RAM (Activity Monitor's "Compressed").
    public var compressedBytes: UInt64
    /// File-backed and purgeable pages (Activity Monitor's "Cached Files").
    public var cachedBytes: UInt64
    /// Nil if the sysctl can't be read or reports an unknown level.
    public var pressure: MemoryPressure?

    public init(
        totalBytes: UInt64, usedBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64,
        cachedBytes: UInt64, pressure: MemoryPressure?
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.pressure = pressure
    }

    /// Builds the usage from raw counts. The kernel doesn't take the counters atomically, so the arithmetic saturates
    /// instead of trapping, and "used" is capped at the physical size.
    public init(totalBytes: UInt64, pages: VMPageCounts, pressure: MemoryPressure?) {
        func bytes(_ count: UInt64) -> UInt64 {
            let (product, overflow) = count.multipliedReportingOverflow(by: pages.pageSize)
            return overflow ? .max : product
        }
        let app = bytes(pages.anonymous > pages.purgeable ? pages.anonymous - pages.purgeable : 0)
        let wired = bytes(pages.wired)
        let compressed = bytes(pages.compressed)
        let used = app.addingSaturating(wired).addingSaturating(compressed)
        self.init(
            totalBytes: totalBytes, usedBytes: min(used, totalBytes), appBytes: app, wiredBytes: wired,
            compressedBytes: compressed, cachedBytes: bytes(pages.external).addingSaturating(bytes(pages.purgeable)),
            pressure: pressure)
    }
}

/// Memory from `host_statistics64(HOST_VM_INFO64)`, `hw.memsize` and `kern.memorystatus_vm_pressure_level`
/// (docs/STACK.md, "Metrics APIs"). No baseline: every sample stands alone.
public struct MemorySensor: Sendable {
    /// The system calls, injectable for tests. Each returns nil when it fails.
    public struct Calls: Sendable {
        public var vmPageCounts: @Sendable () -> VMPageCounts?
        public var physicalMemory: @Sendable () -> UInt64?
        public var pressureLevel: @Sendable () -> Int32?

        public init(
            vmPageCounts: @escaping @Sendable () -> VMPageCounts?,
            physicalMemory: @escaping @Sendable () -> UInt64?,
            pressureLevel: @escaping @Sendable () -> Int32?
        ) {
            self.vmPageCounts = vmPageCounts
            self.physicalMemory = physicalMemory
            self.pressureLevel = pressureLevel
        }

        public static let live = Calls(
            vmPageCounts: readVMPageCounts,
            physicalMemory: { sysctlValue("hw.memsize", as: UInt64.self) },
            pressureLevel: { sysctlValue("kern.memorystatus_vm_pressure_level", as: Int32.self) }
        )
    }

    private let calls: Calls

    public init(calls: Calls = .live) {
        self.calls = calls
    }

    /// Nil when the VM counters or the physical size can't be read. A missing pressure level alone only leaves
    /// `pressure` nil.
    public func sample() -> MemoryUsage? {
        guard let pages = calls.vmPageCounts(), pages.pageSize > 0, let total = calls.physicalMemory(), total > 0 else {
            return nil
        }
        return MemoryUsage(
            totalBytes: total, pages: pages, pressure: calls.pressureLevel().flatMap(MemoryPressure.init))
    }

    /// Fetched once: every `mach_host_self()` call adds a reference to the host port.
    private static let host = mach_host_self()
    /// The kernel's page size, which the host counters are in. Not `hw.pagesize`: that's the calling process's page
    /// size, 4 KiB under Rosetta against the kernel's 16 KiB, which would under-report memory 4×. Doesn't change
    /// while the system runs.
    private static let pageSize: UInt64? = {
        var size: vm_size_t = 0
        guard host_page_size(host, &size) == KERN_SUCCESS, size > 0 else { return nil }
        return UInt64(size)
    }()

    private static func readVMPageCounts() -> VMPageCounts? {
        guard let pageSize, pageSize > 0 else { return nil }
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return VMPageCounts(
            pageSize: pageSize, anonymous: UInt64(info.internal_page_count), purgeable: UInt64(info.purgeable_count),
            wired: UInt64(info.wire_count), compressed: UInt64(info.compressor_page_count),
            external: UInt64(info.external_page_count))
    }
}

/// A fixed-size integer sysctl by name, or nil if it doesn't exist or has another size.
func sysctlValue<T: FixedWidthInteger>(_ name: String, as type: T.Type) -> T? {
    var value: T = 0
    var size = MemoryLayout<T>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
    return value
}

extension UInt64 {
    fileprivate func addingSaturating(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}
