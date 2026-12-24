import Darwin
import Foundation

/// A direction of traffic: what the Network section's charts show, one each, and what its apps list ranks apps by.
public enum NetworkDirection: String, Sendable, Equatable, Hashable, CaseIterable {
    case download, upload
}

/// An app (or a tool) using the network, for the Network section's apps list: its processes' traffic added up.
public struct NetworkAppUsage: Sendable, Equatable, Identifiable {
    /// The app's bundle (`/Applications/Safari.app`), or the executable of a process outside any app (`/usr/bin/ssh`).
    /// Its Finder icon is the row's.
    public var path: String
    /// The bundle's name without `.app`, or the executable's name.
    public var name: String
    /// Bits per second over the last read's window.
    public var download: Double
    public var upload: Double

    public var id: String { path }
    public var total: Double { download + upload }

    /// Its rate in one direction, or both together (nil).
    public func rate(_ direction: NetworkDirection?) -> Double {
        switch direction {
        case .download?: download
        case .upload?: upload
        case nil: total
        }
    }

    public init(path: String, name: String, download: Double, upload: Double) {
        self.path = path
        self.name = name
        self.download = download
        self.upload = upload
    }
}

/// What a read of the apps using the network gave.
public enum NetworkAppsReading: Sendable, Equatable {
    /// The first read since the list showed (or since a failed one): only a baseline, no rates yet.
    case baseline
    /// `nettop` couldn't run, or printed something that isn't its snapshot.
    case unavailable
    /// The busiest apps, busiest first; empty when none moved data.
    case apps([NetworkAppUsage])
}

/// Which apps use the network most, for the Network section's apps list, read only while it shows (never on the
/// closed popover's ticks): `nettop`'s per-process byte counters (`nettop -P -L 1 -x -t external`, about 0.1 s and
/// 90–100 M instructions a read, most of it starting the process), two reads apart, the difference over the time
/// between them. There's no public API for per-process traffic: `proc_pid_rusage` has none, and NetworkStatistics is
/// private. `-t external` leaves out loopback, and is what makes a read return at once (without it, `nettop` waits
/// 5 s).
///
/// The counters are each process's open sockets', so traffic of a socket that closed between two reads isn't counted:
/// a lower bound, never a made-up rate. Processes are grouped by the app they belong to (the outermost `.app` in their
/// executable's path), so a browser's helpers add up to the browser.
public struct NetworkAppsSensor: Sendable {
    /// The reads, injectable for tests.
    public struct Calls: Sendable {
        /// `nettop`'s CSV output, or nil when it couldn't run.
        public var snapshot: @Sendable () -> String?
        /// A process's executable path (`proc_pidpath`), or nil once it's gone.
        public var executablePath: @Sendable (pid_t) -> String?

        public init(
            snapshot: @escaping @Sendable () -> String?, executablePath: @escaping @Sendable (pid_t) -> String?
        ) {
            self.snapshot = snapshot
            self.executablePath = executablePath
        }

        public static let live = Calls(
            snapshot: {
                ChildProcess.output(
                    "/usr/bin/nettop", ["-P", "-L", "1", "-x", "-t", "external", "-J", "bytes_in,bytes_out"],
                    timeout: NetworkAppsSensor.timeout, limit: NetworkAppsSensor.outputLimit,
                    slot: NetworkAppsSensor.nettop
                ).map { String(decoding: $0, as: UTF8.self) }
            },
            executablePath: { pid in
                var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
                let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
                guard length > 0 else { return nil }
                return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            })
    }

    /// The one `nettop` running at a time, for the whole app: a read while it's held (a `nettop` that outlived SIGKILL
    /// and is still being reaped) starts nothing and is `unavailable`, so a `nettop` that keeps stalling never piles up
    /// processes or reaper threads.
    static let nettop = ChildProcess.Slot()

    /// How often it reads while the apps list stays open, once it has a value: each read starts a process, so not on
    /// every 1 s tick.
    public static let interval: Duration = .seconds(3)
    /// How soon after the first read (the baseline) the second one may come, so the list fills a second after the
    /// apps list opens.
    public static let firstInterval: Duration = .seconds(1)
    /// The most apps it returns, busiest first.
    public static let limit = 5
    /// How long `nettop` has to print its snapshot, exit and be reaped (it takes about 0.1 s); it's killed then. It runs
    /// on the monitor's queue, so this bounds how long it can hold the next tick.
    public static let timeout: Duration = .seconds(2)
    /// The most output read from `nettop` (a snapshot is a line of about 30 bytes per process with sockets open).
    public static let outputLimit = 1 << 20
    /// The most processes a snapshot may list; more is a malformed snapshot.
    public static let rowLimit = 20_000

    private let calls: Calls
    private var last: (counters: [pid_t: Counters], time: ContinuousClock.Instant)?
    private var hasValue = false
    /// When the last read failed, while no read has worked since: the next try waits `interval` from it, whatever the
    /// baseline (gone with the failure), so a `nettop` that keeps failing or timing out runs every 3 s at most, never
    /// on every 1 s tick.
    private var failedAt: ContinuousClock.Instant?

    public init(calls: Calls = .live) {
        self.calls = calls
    }

    /// Bytes a process has moved so far.
    public struct Counters: Sendable, Equatable {
        public var received: UInt64
        public var sent: UInt64

        public init(received: UInt64, sent: UInt64) {
            self.received = received
            self.sent = sent
        }
    }

    /// Whether a read is due at `now`: the first one at once, the second `firstInterval` after it, then every
    /// `interval`; after a failed read, `interval` after it.
    public func isDue(at now: ContinuousClock.Instant) -> Bool {
        let slack = Duration.milliseconds(100)
        if let failedAt { return now - failedAt >= Self.interval - slack }
        guard let last else { return true }
        return now - last.time >= (hasValue ? Self.interval : Self.firstInterval) - slack
    }

    /// The busiest apps since the last read, in `direction` (both together when nil): `baseline` on the first read,
    /// `unavailable` when `nettop` can't run or its output isn't the snapshot expected (the baseline starts over
    /// then, and the next try waits `interval`). Apps with no traffic in that direction are left out, so an empty list
    /// means nothing moved data that way.
    public mutating func sample(
        now: ContinuousClock.Instant = .now, rankedBy direction: NetworkDirection? = nil
    ) -> NetworkAppsReading {
        guard let output = calls.snapshot(), let current = Self.parse(output) else {
            last = nil
            hasValue = false
            failedAt = now
            return .unavailable
        }
        failedAt = nil
        defer { last = (current, now) }
        guard let last, now > last.time else { return .baseline }
        hasValue = true
        return .apps(
            Self.usage(
                from: last.counters, to: current, over: now - last.time, rankedBy: direction,
                path: calls.executablePath))
    }

    /// Forgets the baseline, and a failure: the apps list closed, or a new session starts (the first read is due at once).
    public mutating func reset() {
        last = nil
        hasValue = false
        failedAt = nil
    }

    /// The header `nettop -J bytes_in,bytes_out` prints first.
    static let header = ",bytes_in,bytes_out,"

    /// Per-process counters from `nettop -P -x -J bytes_in,bytes_out`: the header line, then `name.pid,in,out,` per
    /// process (the name cut to 15 characters, so the pid after the last dot is what identifies it). Nil when the
    /// output isn't that: no header, a row that doesn't read, more than `rowLimit` rows, or counters that add up past
    /// 64 bits (a pid listed twice is added up, checked).
    public static func parse(_ output: String) -> [pid_t: Counters]? {
        var lines = output.split(whereSeparator: \.isNewline).makeIterator()
        guard lines.next() == Substring(header) else { return nil }
        var counters: [pid_t: Counters] = [:]
        var rows = 0
        while let line = lines.next() {
            rows += 1
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            // Parse from the right: the last three comma-separated fields are `bytes_in`, `bytes_out`, and the trailing
            // empty field, so a comma inside a process name never breaks the whole snapshot.
            guard rows <= rowLimit, fields.count >= 4, fields[fields.count - 1].isEmpty,
                let received = UInt64(fields[fields.count - 3]), let sent = UInt64(fields[fields.count - 2])
            else { return nil }
            let nameTail = fields[fields.count - 4]
            guard let dot = nameTail.lastIndex(of: "."),
                let pid = pid_t(nameTail[nameTail.index(after: dot)...]), pid >= 0
            else { return nil }
            // `nettop` lists `kernel_task.0` when the kernel has open sockets; it has no user executable, so skip it
            // rather than failing the whole snapshot.
            if pid == 0 { continue }
            let existing = counters[pid] ?? Counters(received: 0, sent: 0)
            let (totalReceived, receivedOverflow) = existing.received.addingReportingOverflow(received)
            let (totalSent, sentOverflow) = existing.sent.addingReportingOverflow(sent)
            guard !receivedOverflow, !sentOverflow else { return nil }
            counters[pid] = Counters(received: totalReceived, sent: totalSent)
        }
        return counters
    }

    /// The apps' rates between two reads `span` apart, busiest first in `direction` (both together when nil; by name on
    /// a tie), at most `limit`, leaving out those with nothing in that direction. A process in only one read, or whose
    /// counters went backwards (a socket closed), adds nothing for that direction.
    public static func usage(
        from old: [pid_t: Counters], to new: [pid_t: Counters], over span: Duration,
        rankedBy direction: NetworkDirection? = nil, path: (pid_t) -> String?
    ) -> [NetworkAppUsage] {
        let seconds = Double(span.components.seconds) + Double(span.components.attoseconds) / 1e18
        guard seconds > 0 else { return [] }
        var apps: [String: NetworkAppUsage] = [:]
        for (pid, now) in new {
            guard let before = old[pid] else { continue }
            let received = now.received >= before.received ? now.received - before.received : 0
            let sent = now.sent >= before.sent ? now.sent - before.sent : 0
            guard received > 0 || sent > 0, let executable = path(pid) else { continue }
            let owner = Self.owner(of: executable)
            var app = apps[owner.path] ?? NetworkAppUsage(path: owner.path, name: owner.name, download: 0, upload: 0)
            app.download += Double(received) * 8 / seconds
            app.upload += Double(sent) * 8 / seconds
            apps[owner.path] = app
        }
        return apps.values.filter { $0.rate(direction) > 0 }
            .sorted { a, b in
                a.rate(direction) != b.rate(direction) ? a.rate(direction) > b.rate(direction) : a.name < b.name
            }
            .prefix(limit).map(\.self)
    }

    /// The app an executable belongs to: the outermost `.app` bundle on its path (a helper deep inside a browser's
    /// bundle is the browser), or the executable itself outside any. A tool installed under its version
    /// (`~/.local/share/claude/versions/2.1.332`) is named by the nearest folder with a name: `claude`.
    public static func owner(of executable: String) -> (path: String, name: String) {
        let components = executable.split(separator: "/", omittingEmptySubsequences: false)
        if let index = components.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) {
            let bundle = components[...index].joined(separator: "/")
            return (bundle, String(components[index].dropLast(4)))
        }
        let containers: Set<Substring> = ["versions", "version", "bin", "sbin", "libexec", "lib", "current"]
        let named = components.last { component in
            component.contains { $0.isLetter } && !containers.contains(component)
        }
        let name = components.last.flatMap { $0.contains { $0.isLetter } ? $0 : named } ?? named
        return (executable, name.map(String.init) ?? executable)
    }
}
