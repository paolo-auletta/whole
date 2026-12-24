import Foundation

/// What the consumers list ranks by: a gauge's resource (docs/research/FREE-RESOURCES.md).
public enum ConsumerResource: String, Sendable, Codable, CaseIterable {
    /// `phys_footprint`, as Activity Monitor's Memory column.
    case memory
    /// Recent CPU time over wall time, one core fully busy being 100 %, as Activity Monitor's % CPU.
    case cpu
    /// Recent GPU time from the driver's per-client counters, of the whole GPU. Approximate: undocumented counters.
    case gpu

    public init?(_ metric: MonitorMetric) {
        switch metric {
        case .cpu: self = .cpu
        case .gpu: self = .gpu
        case .memory: self = .memory
        case .network: return nil
        }
    }

    /// The gauge metric this resource corresponds to.
    public var monitorMetric: MonitorMetric {
        switch self {
        case .cpu: .cpu
        case .gpu: .gpu
        case .memory: .memory
        }
    }

    /// Whether a value is a difference between two readings (CPU and GPU time), so a list needs two snapshots.
    public var needsWindow: Bool { self != .memory }

    /// A row's value as the popover shows it: memory in binary units as Activity Monitor (`1.2 GB`, `512.0 MB`),
    /// CPU and GPU as whole percentages (`34 %`, `180 %` for a CPU app on two cores).
    public func format(_ value: Double) -> String {
        switch self {
        case .memory:
            return DiskFormat.scaled(UInt64(max(value, 0).rounded()), base: 1024)
        case .cpu, .gpu:
            guard value.isFinite else { return MonitorFormat.missing }
            return "\(Int(max(value, 0).rounded())) %"
        }
    }
}

/// Every process at one moment, with the running apps and (when asked for) the GPU's clients.
public struct ProcessSnapshot: Sendable {
    /// Monotonic nanoseconds when the process table was read.
    public var takenAt: UInt64
    public var processes: [Int32: ProcessReading]
    public var apps: [RunningApp]
    /// The GPU's clients and when they were read; nil when not asked for or not readable.
    public var gpu: GPUClients?

    public struct GPUClients: Sendable {
        public var takenAt: UInt64
        public var clients: [GPUClientReading]

        public init(takenAt: UInt64, clients: [GPUClientReading]) {
            self.takenAt = takenAt
            self.clients = clients
        }
    }

    public init(takenAt: UInt64, processes: [Int32: ProcessReading], apps: [RunningApp], gpu: GPUClients? = nil) {
        self.takenAt = takenAt
        self.processes = processes
        self.apps = apps
        self.gpu = gpu
    }
}

/// The one running app a quit is asked of: its pid with its start time (a reused pid is another process), its bundle id
/// and its bundle's path, as they were when the row or the plan was made, and the app's own instance (`handle`), the
/// only thing the quit is sent to. Re-checked before anything is sent (`AppQuitter`).
public struct QuitTarget: Sendable, Hashable {
    public var pid: Int32
    public var start: ProcessStart
    public var bundleID: String
    public var bundlePath: String
    public var name: String
    /// The `NSRunningApplication` the row or the plan was made from, kept: a quit goes to it, never to the pid.
    public let handle: any RunningAppHandle

    public init(
        pid: Int32, start: ProcessStart, bundleID: String, bundlePath: String, name: String,
        handle: any RunningAppHandle
    ) {
        self.pid = pid
        self.start = start
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.name = name
        self.handle = handle
    }

    public static func == (lhs: QuitTarget, rhs: QuitTarget) -> Bool {
        lhs.pid == rhs.pid && lhs.start == rhs.start && lhs.bundleID == rhs.bundleID
            && lhs.bundlePath == rhs.bundlePath && lhs.name == rhs.name && lhs.handle === rhs.handle
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(start)
        hasher.combine(bundleID)
        hasher.combine(ObjectIdentifier(handle))
    }

    /// Which launch of the app it names.
    public var launch: QuitLaunch { QuitLaunch(pid: pid, start: start) }
}

/// One launch of an app: its pid with its process's start time. A relaunch, even at the same pid, is another one. What
/// the drawer binds a row's Quit and its outcome to (`ConsumerQuits`, `QuitHover`), since a row's id (its bundle) stays
/// the same across launches.
public struct QuitLaunch: Sendable, Hashable {
    public var pid: Int32
    public var start: ProcessStart

    public init(pid: Int32, start: ProcessStart) {
        self.pid = pid
        self.start = start
    }
}

/// A row of the consumers list: one app with its helpers, or one process that isn't part of an app.
public struct Consumer: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// An app bundle and the processes inside it (its helpers, its XPC services).
        case app
        /// A process outside any app bundle: a daemon, an agent, a command-line tool.
        case process
    }

    /// Stable across readings: the app bundle's path, or `pid:` and the process's pid and start.
    public var id: String
    public var name: String
    public var kind: Kind
    public var bundleID: String?
    /// The app bundle's path, for its icon. Never sent over IPC (AGENTS.md threat model).
    public var bundlePath: String?
    /// The app's own pid, or the process's.
    public var pid: Int32
    /// The processes the value adds up.
    public var processes: Int
    /// Bytes for memory, a percentage for CPU and GPU.
    public var value: Double
    /// The app to ask to quit; nil when the row isn't one Whole offers to quit (`QuitRules`), or when more than one
    /// copy of its app runs (`copies`).
    public var target: QuitTarget?
    /// How many running apps share the row's app's bundle id or bundle path (`QuitRules.copies`). Above 1, the row is
    /// read-only: a row adds them up, and a Quit couldn't say which one it means.
    public var copies: Int

    public var quittable: Bool { target != nil }

    /// The launch its Quit would go to; nil when it has none.
    public var launch: QuitLaunch? { target?.launch }

    public init(
        id: String, name: String, kind: Kind, bundleID: String?, bundlePath: String?, pid: Int32, processes: Int,
        value: Double, target: QuitTarget?, copies: Int = 1
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.pid = pid
        self.processes = processes
        self.value = value
        self.target = target
        self.copies = copies
    }
}

/// Which apps Whole offers to quit: a current-user app with a window or a menu bar item, in a bundle outside macOS's
/// own folders, and never Whole itself or the parts of the desktop (Finder, the Dock, the menu bar, Control Center, the
/// login window). Everything else (the kernel, WindowServer, launchd's services, other users' processes, helpers and
/// command-line tools) may be listed, never quit. An app with more than one copy running (`copies`) is listed with no
/// Quit, and a plan for it is refused, while they run: neither a row nor a plan could name just one. A plan already
/// made names one instance, and apply quits only that one, whatever copies start later.
public enum QuitRules {
    /// Bundle ids never offered, lowercased.
    public static let neverQuit: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.apple.loginwindow",
    ]
    /// Whole's bundle ids (Release and Debug) start with this.
    public static let wholePrefix = "dev.whole.app"

    /// A bundle id accepted by `whole sys quit plan` (1 to 255 ASCII bytes of letters, digits, `.`, `-`, `_`).
    public static func isValidBundleID(_ id: String) -> Bool {
        (1...255).contains(id.utf8.count)
            && id.utf8.allSatisfy { byte in
                (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5a)
                    || (byte >= 0x61 && byte <= 0x7a) || byte == 0x2e || byte == 0x2d || byte == 0x5f
            }
    }

    /// The app's quit target, or nil when Whole doesn't offer to quit it. `process` is the app's own process.
    public static func target(
        app: RunningApp, process: ProcessReading?, uid: UInt32, ownPID: Int32, ownBundleID: String?
    ) -> QuitTarget? {
        guard app.pid > 0, isOwner(app), app.pid != ownPID, let handle = app.handle,
            let bundleID = app.bundleID, isValidBundleID(bundleID),
            let bundlePath = app.bundlePath, let process, process.pid == app.pid, process.uid == uid,
            let start = process.start
        else { return nil }
        let lowered = bundleID.lowercased()
        guard !neverQuit.contains(lowered), !lowered.hasPrefix(wholePrefix), lowered != ownBundleID?.lowercased(),
            isUserAppPath(bundlePath),
            // The process runs from that bundle: what AppKit says is the app is what the kernel says runs.
            let executable = process.path, Paths.contains(bundlePath, executable)
        else { return nil }
        return QuitTarget(
            pid: app.pid, start: start, bundleID: bundleID, bundlePath: bundlePath,
            name: Consumers.displayName(app.name ?? Paths.bundleName(bundlePath)), handle: handle)
    }

    /// How many of `apps` share `app`'s bundle id (ignoring case) or its bundle path, `app` included, whatever their
    /// kind: a background copy counts too. Above 1, Whole offers no Quit for it, in a row or a plan.
    public static func copies(of app: RunningApp, among apps: [RunningApp]) -> Int {
        let id = app.bundleID?.lowercased()
        let path = app.bundlePath.map(Paths.key)
        let others = apps.filter { other in
            guard other.pid != app.pid else { return false }
            if let id, !id.isEmpty, other.bundleID?.lowercased() == id { return true }
            if let path, other.bundlePath.map(Paths.key) == path { return true }
            return false
        }
        return others.count + 1
    }

    /// Whether a running app is an app of its own, rather than a part of another: a Dock app (Instruments, inside
    /// Xcode, is one), or a menu bar app or agent that isn't inside another app's bundle (a browser's helper apps and
    /// its updater are, and count for the browser). Background-only processes never are.
    static func isOwner(_ app: RunningApp) -> Bool {
        switch app.policy {
        case .regular: true
        case .accessory: app.bundlePath.map { Paths.appBundles($0 + "/_").count <= 1 } ?? false
        case .prohibited: false
        }
    }

    /// Outside macOS's own folders: `/System` (but `/System/Applications`, where Mail and Notes live, and Safari's
    /// cryptex), `/Library/Apple`, `/usr`, `/bin`, `/sbin`. Canonicalizes via `Paths.key` first so `..` or `//`
    /// traversals and empty/relative paths cannot bypass the check.
    static func isUserAppPath(_ path: String) -> Bool {
        let key = Paths.key(path)
        guard key.hasPrefix("/"), key != "/" else { return false }
        let userSystemApps = ["/system/applications/", "/system/volumes/preboot/cryptexes/app/system/applications/"]
        if userSystemApps.contains(where: key.hasPrefix) { return true }
        let systemRoots = ["/system", "/library/apple", "/usr", "/bin", "/sbin"]
        return !systemRoots.contains { key == $0 || key.hasPrefix($0 + "/") }
    }
}

/// Ranks processes by a resource, grouped by app (docs/research/FREE-RESOURCES.md, "Grouping").
///
/// **Grouping.** A process belongs to the app bundle its executable is in, found from its path (`proc_pidpath`, public
/// and readable for every process): Chrome's helpers are inside `Google Chrome.app`, so they count for Chrome. Of the
/// `.app` folders on the path, the innermost one that's a running app with a window or a menu bar item wins (so an app
/// nested in another, as Instruments in Xcode, is its own row); if none is, the outermost one (helpers of an app that
/// isn't running). A process in no bundle is its own row. The responsible-process call that Activity Monitor could use
/// is private, so it isn't.
///
/// **Values.** Memory is the footprint now; CPU and GPU are the time used between two snapshots over the wall time
/// between them, counted only for a process (or GPU client) present in both, with the same start: a pid reused in
/// between, or a counter that went down, counts nothing rather than a guess. A value that can't be read (another
/// user's process, for memory and CPU) isn't listed, never listed as zero.
public enum Consumers {
    /// The rows the popover shows.
    public static let rowLimit = 6

    /// The top `limit` consumers of `resource`, largest first (by name when equal). Nil when it can't be measured:
    /// CPU and GPU without a previous snapshot, or GPU without its clients.
    public static func rank(
        _ resource: ConsumerResource, previous: ProcessSnapshot?, current: ProcessSnapshot, uid: UInt32,
        ownPID: Int32, ownBundleID: String?, limit: Int = rowLimit
    ) -> [Consumer]? {
        guard let values = values(resource, previous: previous, current: current) else { return nil }
        let index = AppIndex(current.apps)
        var groups: [String: Group] = [:]
        for (pid, value) in values {
            let process = current.processes[pid.pid]
            let key = groupKey(pid: pid.pid, process: process, fallbackName: pid.name, index: index)
            groups[key.id, default: Group(key: key)].add(value, pid: pid.pid)
        }
        var rows = groups.values.map { group -> Consumer in
            let key = group.key
            var target: QuitTarget?
            var copies = 1
            if let app = key.app {
                copies = QuitRules.copies(of: app, among: current.apps)
                if copies == 1 {
                    target = QuitRules.target(
                        app: app, process: current.processes[app.pid], uid: uid, ownPID: ownPID,
                        ownBundleID: ownBundleID)
                }
            }
            let value = resource == .gpu ? min(group.value, 100) : group.value
            return Consumer(
                id: key.id, name: key.name, kind: key.kind, bundleID: key.app?.bundleID, bundlePath: key.bundlePath,
                pid: key.pid, processes: group.count, value: value, target: target, copies: copies)
        }
        rows.sort {
            $0.value != $1.value ? $0.value > $1.value : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return Array(rows.prefix(max(limit, 0)))
    }

    /// The consumers' values per process (a pid, with the name to show when the process can't be read).
    static func values(
        _ resource: ConsumerResource, previous: ProcessSnapshot?, current: ProcessSnapshot
    ) -> [(pid: ProcessKey, value: Double)]? {
        switch resource {
        case .memory:
            return current.processes.values.compactMap { process in
                process.footprintBytes.map { (ProcessKey(pid: process.pid, name: process.name), Double($0)) }
            }
        case .cpu:
            guard let previous, current.takenAt > previous.takenAt else { return nil }
            let window = Double(current.takenAt - previous.takenAt)
            return current.processes.values.compactMap { process in
                guard let now = process.cpuNanoseconds, let start = process.start,
                    let before = previous.processes[process.pid], before.start == start,
                    let then = before.cpuNanoseconds, now >= then
                else { return nil }
                return (ProcessKey(pid: process.pid, name: process.name), Double(now - then) / window * 100)
            }
        case .gpu:
            guard let before = previous?.gpu, let now = current.gpu, now.takenAt > before.takenAt else { return nil }
            let window = Double(now.takenAt - before.takenAt)
            let earlier = Dictionary(before.clients.map { ($0.entryID, $0) }, uniquingKeysWith: { first, _ in first })
            // A client's queues are summed; clients of one process are summed when grouped.
            return now.clients.compactMap { client in
                guard let then = earlier[client.entryID], then.pid == client.pid,
                    client.gpuNanoseconds >= then.gpuNanoseconds
                else { return nil }
                let share = Double(client.gpuNanoseconds - then.gpuNanoseconds) / window * 100
                return (ProcessKey(pid: client.pid, name: client.name), min(share, 100))
            }
        }
    }

    struct ProcessKey: Hashable {
        var pid: Int32
        var name: String
    }

    struct GroupKey {
        var id: String
        var name: String
        var kind: Consumer.Kind
        var pid: Int32
        var bundlePath: String?
        /// The running app it groups under, if any.
        var app: RunningApp?
    }

    private struct Group {
        let key: GroupKey
        var value = 0.0
        var pids: Set<Int32> = []

        init(key: GroupKey) { self.key = key }

        var count: Int { pids.count }

        mutating func add(_ value: Double, pid: Int32) {
            self.value += value
            pids.insert(pid)
        }
    }

    /// The running apps that can own a group (with a window or a menu bar item), by bundle path, ignoring case.
    struct AppIndex {
        let byPath: [String: RunningApp]

        init(_ apps: [RunningApp]) {
            var byPath: [String: RunningApp] = [:]
            for app in apps where app.pid > 0 && QuitRules.isOwner(app) {
                guard let path = app.bundlePath else { continue }
                // Two instances of one bundle: one row adding up both, under the lower pid so the choice is stable.
                // The row is read-only (`QuitRules.copies`).
                let key = Paths.key(path)
                if let existing = byPath[key], existing.pid < app.pid { continue }
                byPath[key] = app
            }
            self.byPath = byPath
        }
    }

    static func groupKey(pid: Int32, process: ProcessReading?, fallbackName: String, index: AppIndex) -> GroupKey {
        let bundles = process?.path.map(Paths.appBundles) ?? []
        for bundle in bundles.reversed() {
            if let app = index.byPath[Paths.key(bundle)] {
                return GroupKey(
                    id: Paths.key(bundle), name: displayName(app.name ?? Paths.bundleName(bundle)), kind: .app,
                    pid: app.pid,
                    bundlePath: app.bundlePath ?? bundle, app: app)
            }
        }
        if let outermost = bundles.first {
            return GroupKey(
                id: Paths.key(outermost), name: displayName(Paths.bundleName(outermost)), kind: .app, pid: pid,
                bundlePath: outermost, app: nil)
        }
        let start = process?.start.map { "\($0.seconds).\($0.microseconds)" } ?? "?"
        return GroupKey(
            id: "pid:\(pid):\(start)", name: displayName(process.map(processName) ?? fallbackName), kind: .process,
            pid: pid,
            bundlePath: nil, app: nil)
    }
}

extension Consumers {
    /// Updates hovered rows' values and launches from the full ranking while keeping their positions fixed, and returns
    /// the top `limit` rows to adopt once the pointer leaves. Prevents a consumer that drops below `limit` while
    /// hovered from freezing on a stale reading.
    public static func refreshHovered(
        shown: [Consumer], ranked: [Consumer], limit: Int = rowLimit
    ) -> (shown: [Consumer], waiting: [Consumer]) {
        let latest = Dictionary(ranked.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let updated = shown.map { latest[$0.id] ?? $0 }
        return (shown: updated, waiting: Array(ranked.prefix(limit)))
    }

    /// Strips Unicode format and control scalars and surrounding whitespace (preventing bidi spoofing or terminal
    /// escape injection); nil when nothing remains.
    static func cleanText(_ text: String) -> String? {
        var scalars = String.UnicodeScalarView()
        scalars.append(
            contentsOf: text.unicodeScalars.filter {
                $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
            })
        let clean = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// A name as shown: without invisible format characters (an app's name may start with a left-to-right mark, and a
    /// bidi override could make one name read as another in a terminal) or surrounding spaces; `?` if nothing's left.
    static func displayName(_ name: String) -> String {
        cleanText(name) ?? "?"
    }

    /// The executable's name from its path (`VTDecoderXPCService`), or the kernel's short name, cut to 16 bytes, when
    /// the path can't be read.
    static func processName(_ process: ProcessReading) -> String {
        if let last = process.path?.split(separator: "/").last, !last.isEmpty { return String(last) }
        return process.name
    }
}

/// Path helpers for grouping.
enum Paths {
    /// The `.app` folders on `path`, outermost first: `/Applications/Xcode.app` then
    /// `/Applications/Xcode.app/Contents/Applications/Instruments.app`.
    static func appBundles(_ path: String) -> [String] {
        var bundles: [String] = []
        var prefix = ""
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        // The last component is the executable itself, never a bundle.
        for component in components.dropLast() {
            prefix += "/" + component
            if component.lowercased().hasSuffix(".app") { bundles.append(prefix) }
        }
        return bundles
    }

    /// `Google Chrome` for `/Applications/Google Chrome.app`.
    static func bundleName(_ path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.lowercased().hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    /// A path as a key, in one canonical form: standardized without touching the disk (empty and `.` components
    /// dropped, `..` taking off the one before it, so no repeated, trailing or `./` slash makes two spellings of one
    /// folder differ), Unicode-normalized and lowercased (APFS ignores both case and normalization by default).
    static func key(_ path: String) -> String {
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        let standardized = (path.hasPrefix("/") ? "/" : "") + components.joined(separator: "/")
        return standardized.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Whether `inner` is inside `folder`, ignoring case. Both must be absolute non-root paths.
    static func contains(_ folder: String, _ inner: String) -> Bool {
        let base = key(folder)
        guard base.hasPrefix("/"), base != "/" else { return false }
        return key(inner).hasPrefix(base + "/")
    }
}
