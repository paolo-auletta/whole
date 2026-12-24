import Darwin
import Foundation
import IOKit

/// When a process started, as the kernel records it (`proc_bsdinfo.pbi_start_tvsec`, `pbi_start_tvusec`). With the
/// pid, it names one process: a pid can be reused, a start time with it can't.
public struct ProcessStart: Sendable, Hashable {
    public var seconds: Int64
    public var microseconds: Int32

    public init(seconds: Int64, microseconds: Int32) {
        self.seconds = seconds
        self.microseconds = microseconds
    }

    public var date: Date {
        Date(timeIntervalSince1970: Double(seconds) + Double(microseconds) / 1_000_000)
    }
}

/// One process from the process table (`libproc`). The uid, name and path can be read for every process; the start
/// time, footprint and CPU time only for the user's own (the kernel refuses the rest without root), so they're nil
/// there, never zero.
public struct ProcessReading: Sendable, Equatable {
    public var pid: Int32
    public var uid: UInt32
    /// The kernel's short name (`p_comm`, at most 16 bytes): what `ps -c` shows.
    public var name: String
    /// The executable's path (`proc_pidpath`). Nil when it can't be read (the kernel, an exited process).
    public var path: String?
    public var start: ProcessStart?
    /// `phys_footprint` (`proc_pid_rusage`, `RUSAGE_INFO_V4`): what Activity Monitor's Memory column shows.
    public var footprintBytes: UInt64?
    /// User and system CPU time together, since the process started, in nanoseconds.
    public var cpuNanoseconds: UInt64?

    public init(
        pid: Int32, uid: UInt32, name: String, path: String?, start: ProcessStart?, footprintBytes: UInt64?,
        cpuNanoseconds: UInt64?
    ) {
        self.pid = pid
        self.uid = uid
        self.name = name
        self.path = path
        self.start = start
        self.footprintBytes = footprintBytes
        self.cpuNanoseconds = cpuNanoseconds
    }
}

/// One GPU client from the I/O Registry: an `AGXDeviceUserClient` under the `IOAccelerator`, the process that opened
/// it (`IOUserClientCreator`: `pid 403, WindowServer`) and its GPU time (`AppUsage[].accumulatedGPUTime`, summed over
/// its command queues). Undocumented driver properties, not API: what they say is approximate (docs/research/
/// FREE-RESOURCES.md).
public struct GPUClientReading: Sendable, Equatable {
    /// The client's registry entry id: stays the same for the client's life, and is never reused.
    public var entryID: UInt64
    public var pid: Int32
    /// The creator's name as the driver recorded it (truncated to 16 bytes).
    public var name: String
    public var gpuNanoseconds: UInt64

    public init(entryID: UInt64, pid: Int32, name: String, gpuNanoseconds: UInt64) {
        self.entryID = entryID
        self.pid = pid
        self.name = name
        self.gpuNanoseconds = gpuNanoseconds
    }
}

/// One running app's own `NSRunningApplication` instance, without AppKit: the app target wraps it. A quit is sent to
/// this instance, never to a pid looked up again, so an app that quit while its pid went to another process can't pass
/// the quit on to that process (AppKit addresses the instance's own launch, which is never reused).
///
/// Its calls are thread-safe (`NSRunningApplication`'s properties are), so they run on the quitter's queue.
public protocol RunningAppHandle: AnyObject, Sendable {
    /// The app as this instance sees it now, with this handle; nil once it has terminated.
    func describe() -> RunningApp?
    /// `NSRunningApplication.isTerminated`.
    var isTerminated: Bool { get }
    /// `NSRunningApplication.terminate()`, the normal quit (never `forceTerminate()`): true when the request went out.
    func terminate() -> Bool
}

/// A running app as AppKit sees it (`NSRunningApplication`), described without AppKit so WholeKit (and the CLI that
/// links it) stays free of it: the app target fills it in.
public struct RunningApp: Sendable, Equatable {
    /// `NSApplication.ActivationPolicy`: a Dock app, a menu bar app or agent, or a background-only process (a
    /// browser's helpers are these).
    public enum Policy: Sendable, Equatable { case regular, accessory, prohibited }

    public var pid: Int32
    public var bundleID: String?
    /// The bundle's path (`bundleURL`), standardized.
    public var bundlePath: String?
    public var name: String?
    public var policy: Policy
    /// The instance it was read from, the only thing a quit is sent to. Nil: it can't be quit.
    public var handle: (any RunningAppHandle)?

    public init(
        pid: Int32, bundleID: String?, bundlePath: String?, name: String?, policy: Policy,
        handle: (any RunningAppHandle)? = nil
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.name = name
        self.policy = policy
        self.handle = handle
    }

    public static func == (lhs: RunningApp, rhs: RunningApp) -> Bool {
        lhs.pid == rhs.pid && lhs.bundleID == rhs.bundleID && lhs.bundlePath == rhs.bundlePath
            && lhs.name == rhs.name && lhs.policy == rhs.policy && lhs.handle === rhs.handle
    }
}

/// The reads behind the consumers list and the quit flow, injectable for tests. `live(apps:ownBundleID:)` reads the
/// process table and the I/O Registry; the app passes in the running apps (with their `RunningAppHandle`s, the only way
/// to ask one to quit).
public struct ProcessTable: Sendable {
    /// Every pid now. Nil when the table can't be listed.
    public var pids: @Sendable () -> [Int32]?
    /// One process, or nil when it's gone (or never was).
    public var process: @Sendable (Int32) -> ProcessReading?
    /// Who one process is, measuring nothing: its uid, name, path and start time, with `footprintBytes` and
    /// `cpuNanoseconds` nil (no `proc_pid_rusage`). What a quit's checks read. Nil when it's gone (or never was).
    public var identity: @Sendable (Int32) -> ProcessReading?
    /// Every GPU client, or nil when the registry has none to read (a VM) or can't be read.
    public var gpuClients: @Sendable () -> [GPUClientReading]?
    /// The running apps (`NSWorkspace.runningApplications`).
    public var apps: @Sendable () -> [RunningApp]
    /// Whether a process with this pid exists: false only when the kernel says there's none (`ESRCH`), nil when it
    /// couldn't tell.
    public var exists: @Sendable (Int32) -> Bool?
    /// Monotonic nanoseconds (`CLOCK_UPTIME_RAW` keeps counting only while awake: a delta across sleep isn't load).
    public var now: @Sendable () -> UInt64
    /// The user running Whole.
    public var uid: UInt32
    /// Whole's own process, never offered for quitting.
    public var ownPID: Int32
    /// Whole's own bundle id (either build's), never offered for quitting.
    public var ownBundleID: String?

    public init(
        pids: @escaping @Sendable () -> [Int32]?, process: @escaping @Sendable (Int32) -> ProcessReading?,
        identity: @escaping @Sendable (Int32) -> ProcessReading?,
        gpuClients: @escaping @Sendable () -> [GPUClientReading]?, apps: @escaping @Sendable () -> [RunningApp],
        exists: @escaping @Sendable (Int32) -> Bool?, now: @escaping @Sendable () -> UInt64, uid: UInt32,
        ownPID: Int32, ownBundleID: String?
    ) {
        self.pids = pids
        self.process = process
        self.identity = identity
        self.gpuClients = gpuClients
        self.apps = apps
        self.exists = exists
        self.now = now
        self.uid = uid
        self.ownPID = ownPID
        self.ownBundleID = ownBundleID
    }

    /// The real tables, with the app's running apps.
    public static func live(apps: @escaping @Sendable () -> [RunningApp], ownBundleID: String?) -> ProcessTable {
        ProcessTable(
            pids: Live.pids, process: Live.process, identity: Live.identity, gpuClients: Live.gpuClients, apps: apps,
            exists: Live.exists,
            now: { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }, uid: getuid(), ownPID: getpid(),
            ownBundleID: ownBundleID)
    }

    /// The live reads. Each is a few system calls per process (about 2 ms for 900 processes on an M4) or one
    /// registry walk (a few ms): cheap, but never on the main actor or the sampling clock.
    enum Live {
        /// `rusage_info` times are in Mach absolute time units (41.67 ns on Apple silicon), not nanoseconds.
        static let timebase: (numer: UInt64, denom: UInt64) = {
            var info = mach_timebase_info_data_t()
            guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return (1, 1) }
            return (UInt64(info.numer), UInt64(info.denom))
        }()

        /// Mach absolute time units in nanoseconds, saturating instead of trapping.
        static func nanoseconds(_ ticks: UInt64) -> UInt64 {
            let product = ticks.multipliedFullWidth(by: timebase.numer)
            guard product.high < timebase.denom else { return .max }
            return timebase.denom.dividingFullWidth(product).quotient
        }

        static func pids() -> [Int32]? {
            // The table can grow between the two calls: room for more, and try again if it filled up.
            for _ in 0..<3 {
                let count = proc_listallpids(nil, 0)
                guard count > 0 else { return nil }
                var buffer = [Int32](repeating: 0, count: Int(count) + 64)
                let filled = buffer.withUnsafeMutableBytes {
                    proc_listallpids($0.baseAddress, Int32($0.count))
                }
                guard filled > 0 else { return nil }
                if Int(filled) < buffer.count { return Array(buffer.prefix(Int(filled))).filter { $0 > 0 } }
            }
            return nil
        }

        static func exists(_ pid: Int32) -> Bool? {
            var short = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            errno = 0
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, size) == size { return true }
            return errno == ESRCH ? false : nil
        }

        static func process(_ pid: Int32) -> ProcessReading? {
            guard var reading = identity(pid) else { return nil }
            var usage = rusage_info_v4()
            let read = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            if read == 0 {
                reading.footprintBytes = usage.ri_phys_footprint
                let ticks = usage.ri_user_time &+ usage.ri_system_time
                reading.cpuNanoseconds = nanoseconds(ticks)
            }
            return reading
        }

        /// The process's uid, name, start and path: `proc_pidinfo` and `proc_pidpath`, no `proc_pid_rusage`.
        static func identity(_ pid: Int32) -> ProcessReading? {
            var short = proc_bsdshortinfo()
            let shortSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSize) == shortSize else { return nil }
            let name = withUnsafeBytes(of: short.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }

            var start: ProcessStart?
            var info = proc_bsdinfo()
            let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize {
                start = ProcessStart(seconds: Int64(info.pbi_start_tvsec), microseconds: Int32(info.pbi_start_tvusec))
            }

            var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            let path =
                length > 0
                ? String(decoding: pathBuffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                : nil

            return ProcessReading(
                pid: pid, uid: short.pbsi_uid, name: name, path: path, start: start, footprintBytes: nil,
                cpuNanoseconds: nil)
        }

        static func gpuClients() -> [GPUClientReading]? {
            var iterator: io_iterator_t = 0
            guard
                IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
                    == KERN_SUCCESS
            else { return nil }
            defer { IOObjectRelease(iterator) }
            var entries: [GPUClientReading.RegistryEntry] = []
            var accelerators = 0
            while case let accelerator = IOIteratorNext(iterator), accelerator != 0 {
                defer { IOObjectRelease(accelerator) }
                accelerators += 1
                var children: io_iterator_t = 0
                guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS
                else { continue }
                defer { IOObjectRelease(children) }
                while case let child = IOIteratorNext(children), child != 0 {
                    defer { IOObjectRelease(child) }
                    entries.append(entry(child))
                }
            }
            return GPUClientReading.clients(accelerators: accelerators, entries: entries)
        }

        /// The two properties of an entry under the accelerator, as the registry has them.
        private static func entry(_ entry: io_registry_entry_t) -> GPUClientReading.RegistryEntry {
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            var entryID: UInt64 = 0
            let id = IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS ? entryID : nil
            return .init(entryID: id, creator: property("IOUserClientCreator"), usage: property("AppUsage"))
        }
    }
}

extension GPUClientReading {
    /// An entry under an `IOAccelerator` as the registry gives it: undocumented driver properties, of any type.
    struct RegistryEntry {
        var entryID: UInt64?
        var creator: Any?
        var usage: Any?
    }

    /// The GPU's clients from the entries under the accelerators. Nil when there's no accelerator (a VM), or when the
    /// driver exposes no usable counter on any of them: unavailable, never a list of made-up zeros.
    static func clients(accelerators: Int, entries: [RegistryEntry]) -> [GPUClientReading]? {
        guard accelerators > 0 else { return nil }
        let clients = entries.compactMap(client)
        return clients.isEmpty ? nil : clients
    }

    /// A user client with a creator and a GPU time; nil for anything else under the accelerator. Its time is the sum of
    /// its command queues' `accumulatedGPUTime`, and only of valid counters: a client with no queue, or with a queue
    /// whose counter is missing, isn't an integer or is negative, has no reading (nil), never a zero.
    static func client(_ entry: RegistryEntry) -> GPUClientReading? {
        guard let entryID = entry.entryID, let creator = entry.creator as? String,
            let (pid, name) = parseCreator(creator), let queues = entry.usage as? [Any], !queues.isEmpty
        else { return nil }
        var time: UInt64 = 0
        for queue in queues {
            guard let queue = queue as? [String: Any], let counter = counter(queue["accumulatedGPUTime"]) else {
                return nil
            }
            time = time.addingReportingOverflow(counter).overflow ? .max : time + counter
        }
        return GPUClientReading(entryID: entryID, pid: pid, name: name, gpuNanoseconds: time)
    }

    /// A counter: a non-negative integer `NSNumber` (not a boolean, not a fraction), else nil.
    static func counter(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
            !CFNumberIsFloatType(number)
        else { return nil }
        // An unsigned count above `Int64.max` would read as negative there: the sign comes from its text.
        return number.stringValue.hasPrefix("-") ? nil : number.uint64Value
    }

    /// Reads `pid 403, WindowServer`. Nil for anything else.
    static func parseCreator(_ text: String) -> (pid: Int32, name: String)? {
        guard text.hasPrefix("pid ") else { return nil }
        let rest = text.dropFirst(4)
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard let pid = Int32(digits), pid > 0 else { return nil }
        var name = rest.dropFirst(digits.count)
        if name.hasPrefix(",") { name = name.dropFirst() }
        return (pid, name.trimmingCharacters(in: .whitespaces))
    }
}
