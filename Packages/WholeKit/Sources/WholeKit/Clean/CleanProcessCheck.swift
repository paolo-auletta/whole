import Darwin
import Dispatch
import Foundation
import Synchronization

/// Only notRunning permits cleaning. Construct once per target and use again immediately before each item.
public final class CleanProcessCheck: Sendable {
    public enum Answer: Sendable, Equatable {
        case running, notRunning, unknown(String)
    }

    public struct Target: Sendable {
        public let bundleID: String?
        public let executable: String?
        public let singletonLock: String?
        /// Process-name prefixes of an executable family whose versions a stable alias can't name, such as
        /// `python3` and `Python` for every interpreter version and its framework launcher. Any match is running.
        public let family: [String]
        /// An absolute folder no process may run from, such as build products. The user's own processes without a
        /// readable path make the answer unknown.
        public let within: String?
        var originalWithin: String?

        /// Executable is an absolute path or an exact process name; SingletonLock is its full profile path.
        public init(
            bundleID: String? = nil, executable: String? = nil, singletonLock: String? = nil, family: [String] = [],
            within: String? = nil
        ) {
            self.bundleID = bundleID
            self.executable = executable
            self.singletonLock = singletonLock
            self.family = family
            self.within = within
        }
    }

    public enum Link: Sendable {
        case absent, target(String), unreadable
    }

    public struct Enumeration<Element: Sendable>: Sendable {
        public let entries: [Element]
        public let complete: Bool
        public init(_ entries: [Element], complete: Bool = true) {
            self.entries = entries
            self.complete = complete
        }
    }

    public enum ResolvedPath: Sendable {
        case path(String), missing, unreadable
    }

    public struct FileIdentity: Sendable, Equatable {
        public let device: dev_t
        public let inode: ino_t

        public init(device: dev_t, inode: ino_t) {
            self.device = device
            self.inode = inode
        }
    }

    public enum FileIdentityResult: Sendable {
        case identity(FileIdentity), missing, unreadable
    }

    public enum MissingProcess: Sendable {
        case exited, zombie, unknown
    }

    public struct Sources: Sendable {
        /// nil means failed enumeration. A partial list must have complete set to false.
        public var apps: @Sendable () -> Enumeration<RunningApp>?
        public var processes: @Sendable () -> Enumeration<ProcessReading>?
        public var resolve: @Sendable (String) -> ResolvedPath
        public var fileIdentity: @Sendable (String) -> FileIdentityResult
        public var readlink: @Sendable (String) -> Link
        /// 0 or EPERM means alive. Other errors, including ESRCH, are inconclusive for a present lock.
        public var probe: @Sendable (Int32) -> Int32
        public var hostname: @Sendable () -> String?
        public var clock: @Sendable () -> ContinuousClock.Instant
        /// Paths under folders macOS may guard with a Files and Folders prompt: never resolved or stat'ed.
        public var protected: @Sendable (String) -> Bool

        /// One short-lived view per draft or individual live guard pass. Locks, executable identities and PID probes always stay live.
        /// Execution creates a new view for each pass on each item.
        func forPlanning() -> Self {
            var copy = self
            copy.apps = snapshot(apps)
            copy.processes = snapshot(processes)
            return copy
        }

        private func snapshot<T: Sendable>(_ read: @escaping @Sendable () -> T?) -> @Sendable () -> T? {
            let cached = Mutex<(loading: Bool, expires: ContinuousClock.Instant?, value: T?)>((false, nil, nil))
            let clock = clock
            return {
                let start = clock()
                // A timed-out reader may still be blocked. Never queue another read behind it.
                let prior: (reuse: Bool, value: T?) = cached.withLock { state in
                    if state.loading { return (reuse: true, value: T?.none) }
                    if let expires = state.expires, start < expires { return (true, state.value) }
                    state.loading = true
                    return (false, nil)
                }
                if prior.reuse { return prior.value }
                let value = read()
                cached.withLock { $0 = (false, start + .seconds(2), value) }
                return value
            }
        }

        public init(
            apps: @escaping @Sendable () -> Enumeration<RunningApp>?,
            processes: @escaping @Sendable () -> Enumeration<ProcessReading>? = Sources.liveProcesses,
            resolve: @escaping @Sendable (String) -> ResolvedPath = Sources.liveRealpath,
            fileIdentity: @escaping @Sendable (String) -> FileIdentityResult = Sources.liveFileIdentity,
            readlink: @escaping @Sendable (String) -> Link = Sources.liveReadlink,
            probe: @escaping @Sendable (Int32) -> Int32 = { Darwin.kill($0, 0) == 0 ? 0 : errno },
            hostname: @escaping @Sendable () -> String? = Sources.liveHostname,
            clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
            protected: @escaping @Sendable (String) -> Bool = Sources.liveProtected
        ) {
            self.apps = apps
            self.processes = processes
            self.resolve = resolve
            self.fileIdentity = fileIdentity
            self.readlink = readlink
            self.probe = probe
            self.hostname = hostname
            self.clock = clock
            self.protected = protected
        }

        /// Desktop, Documents, Downloads, iCloud Drive, File Provider storage, and other volumes.
        public static func liveProtected(_ path: String) -> Bool {
            let home = userHomeDirectory()
            let roots =
                ["/Volumes"]
                + (home.map { home in
                    ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"].map {
                        home + "/" + $0
                    }
                } ?? [])
            // The clean policy's NFC and full case folding: APFS is usually case-insensitive and keeps either form.
            let folded = DeletionPolicy.key(path)
            return roots.contains { root in
                let root = DeletionPolicy.key(root)
                return folded == root || folded.hasPrefix(root + "/")
            }
        }

        public static func liveProcesses() -> Enumeration<ProcessReading>? {
            enumerateProcesses(
                pids: ProcessTable.Live.pids, identity: ProcessTable.Live.identity,
                classify: liveMissingProcess)
        }

        static func enumerateProcesses(
            pids: () -> [Int32]?, identity: (Int32) -> ProcessReading?, classify: (Int32) -> MissingProcess
        ) -> Enumeration<ProcessReading>? {
            guard let pids = pids() else { return nil }
            var results: [ProcessReading] = []
            var complete = true
            for pid in pids {
                if let reading = identity(pid) {
                    results.append(reading)
                } else if case .unknown = classify(pid) {
                    complete = false
                }
            }
            return Enumeration(results, complete: complete)
        }

        static func liveMissingProcess(_ pid: Int32) -> MissingProcess {
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return .unknown }
            if size == 0 { return .exited }
            guard size == MemoryLayout<kinfo_proc>.size else { return .unknown }
            return info.kp_proc.p_stat == SZOMB ? .zombie : .unknown
        }

        public static func liveRealpath(_ path: String) -> ResolvedPath {
            guard !path.utf8.contains(0) else { return .unreadable }
            guard let resolved = Darwin.realpath(path, nil) else {
                return errno == ENOENT ? .missing : .unreadable
            }
            defer { free(resolved) }
            return .path(String(cString: resolved))
        }

        public static func liveFileIdentity(_ path: String) -> FileIdentityResult {
            guard !path.utf8.contains(0) else { return .unreadable }
            var info = stat()
            guard stat(path, &info) == 0 else { return errno == ENOENT ? .missing : .unreadable }
            return .identity(FileIdentity(device: info.st_dev, inode: info.st_ino))
        }

        public static func liveHostname() -> String? {
            var buffer = [CChar](repeating: 0, count: 256)
            guard gethostname(&buffer, buffer.count) == 0, buffer.contains(0) else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }

        public static func liveReadlink(_ path: String) -> Link {
            guard !path.utf8.contains(0) else { return .unreadable }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.readlink(path, &buffer, buffer.count)
            if count < 0 { return errno == ENOENT ? .absent : .unreadable }
            guard count < buffer.count, let target = String(bytes: buffer.prefix(count), encoding: .utf8) else {
                return .unreadable
            }
            return .target(target)
        }
    }

    private let reader: BlockingReader<Answer>

    public init(target: Target, sources: Sources, timeout: Duration = .seconds(2)) {
        reader = BlockingReader(on: DispatchQueue(label: "dev.whole.clean.process", qos: .utility), timeout: timeout) {
            let deadline = sources.clock() + timeout
            let answer = Self.lookup(target, sources)
            return sources.clock() < deadline ? answer : .unknown("lookup timed out")
        }
    }

    public func check() async -> Answer {
        await reader.value() ?? .unknown("lookup timed out or cancelled")
    }

    /// Case and normalization folded, without the data volume's firmlink prefix.
    private static func folderKey(_ path: String) -> String {
        let key = DeletionPolicy.key(path)
        let data = "/system/volumes/data"
        return key.hasPrefix(data + "/") ? String(key.dropFirst(data.count)) : key
    }

    private static func lookup(_ target: Target, _ sources: Sources) -> Answer {
        var unknown = false
        var evidence = false
        // One process enumeration serves executable and family evidence.
        var enumerated: Enumeration<ProcessReading>??
        func processes() -> Enumeration<ProcessReading>? {
            if enumerated == nil { enumerated = .some(sources.processes()) }
            return enumerated!
        }
        if let bundle = target.bundleID {
            evidence = true
            if bundle.isEmpty { unknown = true }
            if let apps = sources.apps() {
                if !apps.complete { unknown = true }
                if apps.entries.contains(where: { $0.bundleID == bundle }) { return .running }
                // Agents and daemons without a bundle ID can't be the bundle being matched; executable evidence covers them.
            } else {
                unknown = true
            }
        }
        if let executable = target.executable {
            evidence = true
            // A relative path with a slash can be neither matched by identity nor compared as a name.
            if executable.isEmpty || (executable.contains("/") && !executable.hasPrefix("/")) { unknown = true }
            var resolved: String?
            var identity: FileIdentity?
            var missing = false
            if executable.hasPrefix("/") && sources.protected(executable) {
                unknown = true
            } else if executable.hasPrefix("/") {
                switch sources.resolve(executable) {
                case .path(let path): resolved = path
                case .missing: missing = true
                case .unreadable: unknown = true
                }
                switch sources.fileIdentity(executable) {
                case .identity(let value): identity = value
                case .missing: missing = true
                case .unreadable: unknown = true
                }
            }
            if let processes = processes() {
                if !processes.complete { unknown = true }
                let name = (executable as NSString).lastPathComponent
                // The target's names include its resolved file's (`python3` -> `python3.15`), each also as the
                // kernel's short name: `p_comm` keeps MAXCOMLEN (16) bytes, `proc_pidinfo`'s `pbsi_comm` 15.
                let fileNames = Set([name] + (resolved.map { [($0 as NSString).lastPathComponent] } ?? []))
                let names = fileNames.union(
                    fileNames.flatMap { fileName in
                        [Int(MAXCOMLEN) - 1, Int(MAXCOMLEN)].map {
                            String(decoding: fileName.utf8.prefix($0), as: UTF8.self)
                        }
                    })
                // A renamed alias (`bin/tool` -> `versions/1.2.3`) can be repointed by an update while the old
                // version runs under its own name: the user's processes beside the resolved file, or without a path,
                // may be that old version.
                let aliasDirectory = resolved.flatMap { resolved in
                    (resolved as NSString).lastPathComponent == name
                        ? nil : (resolved as NSString).deletingLastPathComponent
                }
                for entry in processes.entries {
                    if entry.path == executable || (resolved != nil && entry.path == resolved) { return .running }
                    let sameName =
                        names.contains(entry.name)
                        || entry.path.map { fileNames.contains(($0 as NSString).lastPathComponent) } == true
                    if (!executable.contains("/") || missing) && sameName { return .running }
                    // Each process path is read once. Unknown: a same-named process without a path, or whose path is
                    // missing, unreadable, or (the user's own) another file, as an old version left running by an
                    // upgrade is; and any of the user's own whose path is unreadable. Other users' private paths and
                    // deleted or unreadable binaries under other names are ignored, so they don't make every check
                    // unknown.
                    let own = entry.uid == getuid()
                    guard let path = entry.path else {
                        if sameName || (own && aliasDirectory != nil) { unknown = true }
                        continue
                    }
                    guard let identity else { continue }
                    let sibling = own && (path as NSString).deletingLastPathComponent == aliasDirectory
                    // A protected path is never touched: only its name or place can make it evidence.
                    if sources.protected(path) {
                        if sameName || sibling { unknown = true }
                        continue
                    }
                    switch sources.fileIdentity(path) {
                    case .identity(let processIdentity):
                        if identity == processIdentity { return .running }
                        if own && (sameName || sibling) { unknown = true }
                    case .missing: if sameName || sibling { unknown = true }
                    case .unreadable: if sameName || own { unknown = true }
                    }
                }
                if processes.entries.contains(where: { $0.name.isEmpty }) { unknown = true }
            } else {
                unknown = true
            }
        }
        if !target.family.isEmpty {
            evidence = true
            if target.family.contains(where: \.isEmpty) { unknown = true }
            if let processes = processes() {
                if !processes.complete { unknown = true }
                let shortLength = Int(MAXCOMLEN) - 1
                if processes.entries.contains(where: { entry in
                    target.family.contains { prefix in
                        guard !prefix.isEmpty else { return false }
                        // A short name of at least 15 bytes may be a truncated longer name.
                        return entry.name.hasPrefix(prefix)
                            || (entry.name.utf8.count >= shortLength && prefix.hasPrefix(entry.name))
                            || entry.path.map { ($0 as NSString).lastPathComponent.hasPrefix(prefix) } == true
                    }
                }) {
                    return .running
                }
                // A pathless process still has its short name, which the prefixes match.
                if processes.entries.contains(where: { $0.name.isEmpty }) { unknown = true }
            } else {
                unknown = true
            }
        }
        if let folder = target.within {
            evidence = true
            // proc_pidpath reports real paths, so the resolved spelling counts too. A protected folder isn't touched.
            var roots = [folderKey(folder)]
            if let original = target.originalWithin { roots.append(folderKey(original)) }
            if !folder.hasPrefix("/") || sources.protected(folder) {
                unknown = true
            } else {
                switch sources.resolve(folder) {
                case .path(let path): roots.append(folderKey(path))
                case .missing, .unreadable: unknown = true
                }
            }
            if let processes = processes() {
                if !processes.complete { unknown = true }
                for entry in processes.entries {
                    if let path = entry.path {
                        let path = folderKey(path)
                        if roots.contains(where: { path.hasPrefix($0 + "/") }) { return .running }
                    } else if entry.uid == getuid() {
                        unknown = true
                    }
                }
            } else {
                unknown = true
            }
        }
        if let path = target.singletonLock {
            evidence = true
            switch sources.readlink(path) {
            case .absent: break
            case .unreadable: unknown = true
            case .target(let link):
                guard let dash = link.lastIndex(of: "-"),
                    link[link.index(after: dash)...].utf8.allSatisfy({ (48...57).contains($0) }),
                    let pid = Int32(link[link.index(after: dash)...]), pid > 0,
                    let host = sources.hostname(), !host.isEmpty, String(link[..<dash]) == host
                else { return .unknown("invalid or foreign SingletonLock") }
                let status = sources.probe(pid)
                if status == 0 || status == EPERM { return .running }
                unknown = true
            }
        }
        return unknown || !evidence ? .unknown("incomplete process evidence") : .notRunning
    }
}
