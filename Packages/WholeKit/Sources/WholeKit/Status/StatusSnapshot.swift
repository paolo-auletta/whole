import Foundation

/// `whole status` data (docs/CLI.md, "`whole status`"). Shared by the app, which encodes it, and the CLI, which decodes
/// it only for human output; `--json` passes the app's data through untouched.
public struct StatusSnapshot: Sendable, Equatable, Codable {
    public var app: App
    public var cpu: CPU
    public var permissions: Permissions
    /// Added in #7. Nil only when decoding a reply from an app that predates it.
    public var sampling: Sampling?
    /// Added in #11, read during the request. Nil only when decoding a reply from an app that predates them.
    public var memory: Memory?
    public var temperatures: Temperatures?
    public var disk: Disk?
    /// Added with quick capture. Nil only when decoding a reply from an app that predates it.
    public var quickCapture: QuickCapture?
    /// Ordered findings. Nil only when decoding an older app reply; new apps always encode an array.
    public var findings: [StatusFinding]?

    public init(
        app: App, cpu: CPU, permissions: Permissions, sampling: Sampling? = nil, headline: Headline? = nil,
        quickCapture: QuickCapture? = nil, findings: [StatusFinding] = []
    ) {
        self.app = app
        self.cpu = cpu
        self.permissions = permissions
        self.sampling = sampling
        memory = headline?.memory
        temperatures = headline?.temperatures
        disk = headline?.disk
        self.quickCapture = quickCapture
        self.findings = findings
    }

    enum CodingKeys: String, CodingKey {
        case app, cpu, permissions, sampling, memory, temperatures, disk, quickCapture, findings
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(app, forKey: .app)
        try container.encode(cpu, forKey: .cpu)
        try container.encode(permissions, forKey: .permissions)
        try container.encodeIfPresent(sampling, forKey: .sampling)
        try container.encodeIfPresent(memory, forKey: .memory)
        try container.encodeIfPresent(temperatures, forKey: .temperatures)
        try container.encodeIfPresent(disk, forKey: .disk)
        try container.encodeIfPresent(quickCapture, forKey: .quickCapture)
        try container.encode(findings ?? [], forKey: .findings)
    }

    /// Quick capture (copy text from the screen): whether it's on, its shortcut and whether that shortcut is
    /// registered. The capture itself is interactive (a drag on the screen), so no command starts one.
    public struct QuickCapture: Sendable, Equatable, Codable {
        public var enabled: Bool
        /// As macOS prints it, modifiers in the order ⌃⌥⇧⌘, then the key in the current keyboard layout: `⌃⇧⌘O`.
        public var shortcut: String
        /// The shortcut is registered and listening: false while it's off, or when registering it failed.
        public var active: Bool

        public init(enabled: Bool, shortcut: String, active: Bool) {
            self.enabled = enabled
            self.shortcut = shortcut
            self.active = active
        }
    }

    /// The Monitor values `status` shows beside the clock's CPU sample (`whole sys stats` has the full set). Not
    /// encoded as a group: its parts are top-level fields.
    public struct Headline: Sendable, Equatable {
        public var memory: Memory
        public var temperatures: Temperatures
        public var disk: Disk

        public init(memory: Memory, temperatures: Temperatures, disk: Disk) {
            self.memory = memory
            self.temperatures = temperatures
            self.disk = disk
        }
    }

    public struct Memory: Sendable, Equatable, Codable {
        /// `null` when the kernel's level can't be read. Extensible.
        public var pressure: SystemStats.Memory.Pressure?

        public init(pressure: SystemStats.Memory.Pressure?) {
            self.pressure = pressure
        }

        enum CodingKeys: String, CodingKey { case pressure }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(pressure, forKey: .pressure)
        }
    }

    public struct Temperatures: Sendable, Equatable, Codable {
        /// The hotter of the CPU and GPU averages (`SystemStats.Temperature.hottestCelsius`). `null` without sensors.
        public var hottestCelsius: Double?

        public init(hottestCelsius: Double?) {
            self.hottestCelsius = hottestCelsius
        }

        enum CodingKeys: String, CodingKey { case hottestCelsius }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(hottestCelsius, forKey: .hottestCelsius)
        }
    }

    public struct Disk: Sendable, Equatable, Codable {
        /// Certainly free on the boot volume, without purgeable space (`DiskUsage.availableBytes`).
        public var availableBytes: UInt64?

        /// Boot volume size from the same statfs-only read. Null when unreadable; absent in older replies.
        public var totalBytes: UInt64?

        public init(availableBytes: UInt64?, totalBytes: UInt64? = nil) {
            self.availableBytes = availableBytes
            self.totalBytes = totalBytes
        }

        enum CodingKeys: String, CodingKey { case availableBytes, totalBytes }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(availableBytes, forKey: .availableBytes)
            try container.encode(totalBytes, forKey: .totalBytes)
        }
    }

    /// The shared clock's schedule. `reasons` are raw strings, so a CLI can decode reasons from a newer app.
    public struct Sampling: Sendable, Equatable, Codable {
        public var state: State
        /// Seconds between the shared clock's ticks; `null` while paused. With a trend open in the Monitor popover, only
        /// that trend's metric is read every tick (docs/CLI.md).
        public var intervalSeconds: Double?
        /// Why sampling is paused or slowed (`SamplingReason` raw values), pause reasons first. Empty while running.
        public var reasons: [String]
        /// CPU samples taken since the app launched.
        public var samples: Int

        public init(state: State, intervalSeconds: Double?, reasons: [String], samples: Int) {
            self.state = state
            self.intervalSeconds = intervalSeconds
            self.reasons = reasons
            self.samples = samples
        }

        /// Extensible: readers treat an unknown value as `unknown`.
        public enum State: String, Sendable, Equatable, Codable {
            case running
            case slowed
            case paused
            case unknown

            public init(from decoder: any Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
            }
        }

        enum CodingKeys: String, CodingKey { case state, intervalSeconds, reasons, samples }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(state, forKey: .state)
            try container.encode(intervalSeconds, forKey: .intervalSeconds)
            try container.encode(reasons, forKey: .reasons)
            try container.encode(samples, forKey: .samples)
        }
    }

    public struct App: Sendable, Equatable, Codable {
        public var flavor: Flavor
        public var version: String
        public var availableUpdate: String?
        /// Added in #12. An app that predates it omits the field, which decodes as `unknown`.
        public var launchAtLogin: LaunchAtLoginState
        /// Added with menu-bar activity preferences; absent only in older app replies.
        public var menuBarActivity: MenuBarActivitySettings?

        public init(
            flavor: Flavor, version: String, launchAtLogin: LaunchAtLoginState = .unknown,
            menuBarActivity: MenuBarActivitySettings? = nil
        ) {
            self.flavor = flavor
            self.version = version
            self.launchAtLogin = launchAtLogin
            self.menuBarActivity = menuBarActivity
        }

        enum CodingKeys: String, CodingKey { case flavor, version, availableUpdate, launchAtLogin, menuBarActivity }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            flavor = try container.decode(Flavor.self, forKey: .flavor)
            version = try container.decode(String.self, forKey: .version)
            availableUpdate = try container.decodeIfPresent(String.self, forKey: .availableUpdate)
            launchAtLogin = try container.decodeIfPresent(LaunchAtLoginState.self, forKey: .launchAtLogin) ?? .unknown
            // A value added by a newer app leaves the object out rather than failing the whole reply.
            menuBarActivity =
                (try? container.decodeIfPresent(MenuBarActivitySettings.self, forKey: .menuBarActivity)) ?? nil
        }
    }

    /// Both fields are `null` until the sampling clock's first tick.
    public struct CPU: Sendable, Equatable, Codable {
        public var sampledAt: Date?
        /// 0–100, one decimal.
        public var usagePercent: Double?

        public init(sampledAt: Date?, usagePercent: Double?) {
            self.sampledAt = sampledAt
            self.usagePercent = usagePercent
        }

        public init(_ sample: CPUSample?) {
            self.init(
                sampledAt: sample?.sampledAt,
                usagePercent: sample.map { ($0.load * 1000).rounded() / 10 })
        }

        enum CodingKeys: String, CodingKey { case sampledAt, usagePercent }

        public func encode(to encoder: any Encoder) throws {
            // `encode`, not `encodeIfPresent`: documented fields are `null` when empty, never omitted.
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sampledAt, forKey: .sampledAt)
            try container.encode(usagePercent, forKey: .usagePercent)
        }
    }

    public struct Permissions: Sendable, Equatable, Codable {
        public var fullDiskAccess: FullDiskAccess
        /// Added in #34: each protected root the probe checked (`ProtectedRootsAccessProbe`), by name and path, never
        /// anything below it. Nil only when decoding a reply from an app that predates it.
        public var protectedRoots: [ProtectedRootAccess]?
        /// Added with quick capture: whether Whole may read the screen's pixels, checked without asking. Nil only when
        /// decoding a reply from an app that predates it.
        public var screenRecording: ScreenRecordingAccess?

        public init(
            fullDiskAccess: FullDiskAccess, protectedRoots: [ProtectedRootAccess]? = nil,
            screenRecording: ScreenRecordingAccess? = nil
        ) {
            self.fullDiskAccess = fullDiskAccess
            self.protectedRoots = protectedRoots
            self.screenRecording = screenRecording
        }
    }
}

/// An inference from observed access, not an oracle. Extensible: readers treat an unknown value as `unknown`.
public enum FullDiskAccess: String, Sendable, Equatable, Codable {
    case granted
    case denied
    /// Some protected roots are readable and others aren't (macOS 27.3 can grant Full Disk Access per folder).
    case partial
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One reading of the app's sampling clock.
public struct CPUSample: Sendable, Equatable {
    public var sampledAt: Date
    /// 0–1.
    public var load: Double

    public init(sampledAt: Date, load: Double) {
        self.sampledAt = sampledAt
        self.load = load
    }
}
