import Darwin

/// One network interface's byte counters since it came up, as the kernel keeps them (`if_data64`).
public struct InterfaceCounters: Sendable, Equatable {
    public var name: String
    /// Received and sent bytes. 64-bit, so they don't wrap in practice (`getifaddrs`'s `if_data` is 32-bit and wraps
    /// every 4 GB).
    public var received: UInt64
    public var sent: UInt64

    public init(name: String, received: UInt64, sent: UInt64) {
        self.name = name
        self.received = received
        self.sent = sent
    }
}

/// Download and upload throughput, in bits per second (networking's unit, the one `networkQuality` reports). A
/// direction is nil when no interface had a counter to compare for it (none in both readings, or every one reset):
/// unknown, never a made-up 0.
public struct NetworkRate: Sendable, Equatable {
    public var download: Double?
    public var upload: Double?

    public init(download: Double?, upload: Double?) {
        self.download = download
        self.upload = upload
    }
}

/// The Mac's network throughput from its interfaces' byte counters (docs/STACK.md, "Metrics APIs"): one
/// `sysctl(IFMIB_IFDATA)` per interface, about 14 µs and 0.26 M instructions for all of them, so it's one of the cheap
/// reads that run on every tick, popover closed or not, and the Network charts open with their history
/// (docs/research/SKELETON.md, "Network").
///
/// Throughput is a difference between two readings, so the sensor keeps the last one. Counted interfaces
/// (`counts(type:flags:)`): Ethernet-type ones (Ethernet, Wi-Fi, AirDrop's AWDL) and cellular, up. Not loopback (the
/// Mac talking to itself), point-to-point tunnels (a VPN's `utun`: its traffic also crosses the interface it rides,
/// so it would count twice) or bridges (their members count it).
public struct ThroughputSensor: Sendable {
    /// The counters read, injectable for tests.
    public struct Calls: Sendable {
        /// The counted interfaces' counters, or nil when they can't be read.
        public var read: @Sendable () -> [InterfaceCounters]?

        public init(read: @escaping @Sendable () -> [InterfaceCounters]?) {
            self.read = read
        }

        public static let live = Calls(read: readInterfaces)
    }

    /// A difference over a longer span than this isn't a rate worth showing (it spans a pause, or the Mac slept): the
    /// sensor starts over instead. Longer than the slowest base interval (10 s, `SamplingPolicy`).
    public static let maxSpan: Duration = .seconds(30)

    private let calls: Calls
    private var last: (counters: [String: InterfaceCounters], time: ContinuousClock.Instant)?

    public init(calls: Calls = .live) {
        self.calls = calls
    }

    /// The throughput since the last call, or nil: on the first call (it only sets the baseline), when the counters
    /// can't be read, and after more than `maxSpan` (the baseline starts over).
    public mutating func sample(now: ContinuousClock.Instant = .now) -> NetworkRate? {
        guard let counters = calls.read() else {
            last = nil
            return nil
        }
        let current = Dictionary(counters.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        defer { last = (current, now) }
        guard let last, now > last.time, now - last.time <= Self.maxSpan else { return nil }
        return Self.rate(from: last.counters, to: current, over: now - last.time)
    }

    /// Forgets the baseline: the next call starts over.
    public mutating func reset() { last = nil }

    /// Bits per second between two readings `span` apart, summed over the interfaces in both. An interface that
    /// appeared or went away since adds nothing, and one whose counter went backwards (it went down and came back up)
    /// adds nothing for that direction: never a negative or made-up rate. A direction with no interface left to
    /// compare is nil (two sets of interfaces with none in common, or the only one reset), not 0. Nil when `span`
    /// isn't positive.
    public static func rate(
        from old: [String: InterfaceCounters], to new: [String: InterfaceCounters], over span: Duration
    ) -> NetworkRate? {
        let seconds = Double(span.components.seconds) + Double(span.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        var received: UInt64?
        var sent: UInt64?
        func add(_ total: inout UInt64?, _ now: UInt64, _ before: UInt64) {
            guard now >= before else { return }
            let (sum, overflow) = (total ?? 0).addingReportingOverflow(now - before)
            total = overflow ? .max : sum
        }
        for (name, now) in new {
            guard let before = old[name] else { continue }
            add(&received, now.received, before.received)
            add(&sent, now.sent, before.sent)
        }
        return NetworkRate(
            download: received.map { Double($0) * 8 / seconds }, upload: sent.map { Double($0) * 8 / seconds })
    }

    /// Whether an interface of this type (`ifi_type`) with these flags (`ifmd_flags`) is counted.
    public static func counts(type: UInt8, flags: Int32) -> Bool {
        let counted: Set<Int32> = [IFT_ETHER, IFT_CELLULAR]
        guard counted.contains(Int32(type)) else { return false }
        return flags & IFF_UP != 0 && flags & IFF_LOOPBACK == 0 && flags & IFF_POINTOPOINT == 0
    }

    /// Every counted interface's counters, one `sysctl(IFMIB_IFDATA)` per interface index (about a microsecond each).
    /// Not `NET_RT_IFLIST2`: on macOS 27 its `if_data64` counters come back cut to 32 bits (measured: 4.1 GB for an
    /// interface at 120 GB), so they wrap every 4 GB, and it costs about 200 times as much (1.5 M instructions, it
    /// builds every routing message). Nil when the interface count can't be read.
    private static func readInterfaces() -> [InterfaceCounters]? {
        var countMIB: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_SYSTEM, IFMIB_IFCOUNT]
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&countMIB, UInt32(countMIB.count), &count, &size, nil, 0) == 0, count >= 0 else { return nil }
        var interfaces: [InterfaceCounters] = []
        // The highest index in use: an index whose interface went away is skipped (`ENOENT`).
        for index in 0..<count {
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, index + 1, IFDATA_GENERAL]
            var data = ifmibdata()
            var length = MemoryLayout<ifmibdata>.size
            guard sysctl(&mib, UInt32(mib.count), &data, &length, nil, 0) == 0 else { continue }
            guard counts(type: data.ifmd_data.ifi_type, flags: Int32(truncatingIfNeeded: data.ifmd_flags)) else {
                continue
            }
            let name = withUnsafeBytes(of: data.ifmd_name) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            interfaces.append(
                InterfaceCounters(name: name, received: data.ifmd_data.ifi_ibytes, sent: data.ifmd_data.ifi_obytes))
        }
        return interfaces
    }
}
