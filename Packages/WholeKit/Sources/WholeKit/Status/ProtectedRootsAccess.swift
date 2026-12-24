import Darwin
import Dispatch
import Synchronization

/// Whether Whole can read one protected root, found without reading its contents. Extensible: readers treat an unknown
/// value as `unknown`.
public enum RootAccess: String, Sendable, Equatable, Codable {
    case readable
    case denied
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One protected root and Whole's access to it. `name` and `path` are fixed locations, never contents, so they may
/// cross IPC.
public struct ProtectedRootAccess: Sendable, Equatable, Codable {
    /// A short display name, as System Settings would show it ("Mail", "Messages", "Safari").
    public var name: String
    public var path: String
    public var access: RootAccess

    public init(name: String, path: String, access: RootAccess) {
        self.name = name
        self.path = path
        self.access = access
    }
}

/// The result of one Full Disk Access check: the overall answer and each root's.
public struct FullDiskAccessReport: Sendable, Equatable {
    public var fullDiskAccess: FullDiskAccess
    public var roots: [ProtectedRootAccess]

    public init(fullDiskAccess: FullDiskAccess, roots: [ProtectedRootAccess]) {
        self.fullDiskAccess = fullDiskAccess
        self.roots = roots
    }

    /// The overall answer for `roots`: every decisive root (`readable` or `denied`) readable is `granted`, every one
    /// denied is `denied`, a mix is `partial`, and none decisive is `unknown`.
    public init(roots: [ProtectedRootAccess]) {
        let readable = roots.contains { $0.access == .readable }
        let denied = roots.contains { $0.access == .denied }
        let overall: FullDiskAccess =
            switch (readable, denied) {
            case (true, true): .partial
            case (true, false): .granted
            case (false, true): .denied
            case (false, false): .unknown
            }
        self.init(fullDiskAccess: overall, roots: roots)
    }
}

/// Infers Full Disk Access, root by root, by opening protected folders: nothing inside is read and no names below a
/// root are returned.
///
/// For each root, `open` without following a link in any component (`O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK`), `fstat` the fd for a
/// folder, close: a folder is `readable`, `EPERM` (TCC's denial) is `denied`, anything else is `unknown`, except
/// `ENOENT`: a root that doesn't exist has nothing to read and is left out of the report. Never lists a folder.
///
/// **Only roots that Full Disk Access alone gates, silently** (`standardRoots`). Opening a Files and Folders root
/// (Desktop, Documents, Downloads), iCloud Drive or another file provider (`Library/Mobile Documents`,
/// `Library/CloudStorage`, `Library/Application Support/FileProvider`), another app's container (`Library/Containers`,
/// `Group Containers`), a Photos library, a removable or network volume, or the Contacts, Calendars, Reminders and Home
/// data (`Application Support/AddressBook`, `Library/Calendars`, `Library/Reminders`, `Library/HomeKit`) can make macOS
/// ask the user ("Whole would like to access…") instead of failing, so the probe never opens them, and they aren't
/// listed. A root that may stay denied even with Full Disk Access (system data stores such as `Library/Biome` or
/// `Library/Trial`, which may be data vaults; SIP-protected `com.apple.TCC`), or that's readable without it
/// (`Library/Assistant` on macOS 27.2), would make a full grant or a denial look `partial`, so those aren't probed
/// either (STACK §4, "Full Disk Access probe"). A root on a network or removable volume (a network home folder, a
/// home on an external drive) is never opened either: the mount table (`getfsstat` with `MNT_NOWAIT`, which touches no
/// volume) is checked first, by path compared as `ProtectedRoots` compares them (ignoring case and the data volume's
/// `/System/Volumes/Data` spelling), and a table that can't be read probes nothing. The home folder is taken as the
/// system gives it, never resolved: with `O_NOFOLLOW_ANY` a symlink in it fails the open without being followed.
///
/// Runs on its own serial queue, off the main actor and the cooperative pool. One probe at a time: concurrent callers
/// share the in-flight result. A handful of `open` calls, cheap enough for every `didBecomeActive`.
public final class ProtectedRootsAccessProbe: Sendable {
    /// A root to probe: its display name and absolute path.
    public struct Root: Sendable, Equatable {
        public var name: String
        public var path: String

        public init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    /// The system calls, injectable for tests.
    public struct Calls: Sendable {
        /// Returns an fd, or `-errno`.
        public var open: @Sendable (_ path: String, _ flags: Int32) -> Int32
        /// Returns `st_mode`, or nil if `fstat` fails.
        public var fstatMode: @Sendable (_ fd: Int32) -> mode_t?
        public var close: @Sendable (_ fd: Int32) -> Void
        /// The mount table, read without touching any volume. Empty when it can't be read: then nothing is probed.
        public var mounts: @Sendable () -> [Mount]

        public init(
            open: @escaping @Sendable (String, Int32) -> Int32,
            fstatMode: @escaping @Sendable (Int32) -> mode_t?,
            close: @escaping @Sendable (Int32) -> Void,
            mounts: @escaping @Sendable () -> [Mount] = { [Mount(path: "/", isProtected: false)] }
        ) {
            self.open = open
            self.fstatMode = fstatMode
            self.close = close
            self.mounts = mounts
        }

        public static let live = Calls(
            open: { path, flags in
                let fd = Darwin.open(path, flags)
                return fd >= 0 ? fd : -errno
            },
            fstatMode: { fd in
                var st = stat()
                return fstat(fd, &st) == 0 ? st.st_mode : nil
            },
            close: { _ = Darwin.close($0) },
            mounts: { Mount.table() }
        )
    }

    /// One mounted volume: where it's mounted, and whether macOS protects it as a whole (Files and Folders' network
    /// and removable volumes), as the disk scanner judges it: not local, removable, or under `/Volumes`.
    public struct Mount: Sendable, Equatable {
        public var path: String
        public var isProtected: Bool

        public init(path: String, isProtected: Bool) {
            self.path = path
            self.isProtected = isProtected
        }

        /// `getfsstat` with `MNT_NOWAIT`: the kernel's cached table, without asking any volume (a network one may
        /// hang or prompt).
        /// A volume mounted between counting and reading can't be dropped: the buffer has room to spare, and a read
        /// that fills it is retried bigger; still full after a few tries, the table counts as unreadable (empty).
        static func table() -> [Mount] {
            let empty = statfs()
            var capacity = Int(getfsstat(nil, 0, MNT_NOWAIT)) + 8
            for _ in 0..<4 {
                guard capacity > 8 else { return [] }
                var buffer = Array(repeating: empty, count: capacity)
                let filled = buffer.withUnsafeMutableBufferPointer { raw in
                    getfsstat(raw.baseAddress, Int32(raw.count * MemoryLayout.stride(ofValue: empty)), MNT_NOWAIT)
                }
                guard filled > 0 else { return [] }
                if Int(filled) < capacity { return mounts(buffer.prefix(Int(filled))) }
                capacity *= 2
            }
            return []
        }

        private static func mounts(_ infos: ArraySlice<statfs>) -> [Mount] {
            infos.map { info in
                let path = withUnsafeBytes(of: info.f_mntonname) { raw in
                    String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                let flags = info.f_flags
                let isProtected =
                    flags & UInt32(MNT_LOCAL) == 0 || flags & UInt32(MNT_REMOVABLE) != 0
                    || ProtectedRootsAccessProbe.components(path).first == "Volumes"
                return Mount(path: path, isProtected: isProtected)
            }
        }

        /// Whether `path` may be on a protected volume: at or below any protected mount, both compared as
        /// `ProtectedRoots` compares paths (ignoring case and the `/System/Volumes/Data` spelling), so neither
        /// another spelling nor a local volume mounted inside a protected one lets an open through.
        /// `path` is expected `normalized`; a mount's path is the kernel's, already normal.
        /// Compared by whole components split on the slash byte (a combining mark after a slash would make
        /// `Character`-based prefixes miss), each component as a `String`, so case and Unicode equivalence still match.
        static func isProtected(_ path: String, in mounts: [Mount]) -> Bool {
            let key = ProtectedRootsAccessProbe.components(ProtectedIdentities.key(path))
            return mounts.contains { mount in
                guard mount.isProtected else { return false }
                let base = ProtectedRootsAccessProbe.components(ProtectedIdentities.key(mount.path))
                return key.starts(with: base)
            }
        }
    }

    /// The roots probed, relative to the home folder, with their names. Each is one of `ProtectedRoots.homeFolders`.
    /// On macOS 27.2 without Full Disk Access every one of them fails with `EPERM`, silently.
    public static let standardRootFolders: [(name: String, folder: String)] = [
        ("Mail", "Library/Mail"),
        ("Messages", "Library/Messages"),
        ("Safari", "Library/Safari"),
        ("Call History", "Library/Application Support/CallHistoryDB"),
        ("Device Backups", "Library/Application Support/MobileSync"),
        ("Trash", ".Trash"),
    ]

    /// `standardRootFolders` under `home`.
    public static func standardRoots(home: String) -> [Root] {
        let base = home.utf8.last == UInt8(ascii: "/") ? home : home + "/"
        return standardRootFolders.map { Root(name: $0.name, path: base + $0.folder) }
    }

    /// Fixed roots, or the standard ones under a home folder, built at each probe, on the probe's queue.
    private enum Source: Sendable {
        case roots([Root])
        case home(String)
    }

    private let source: Source
    private let calls: Calls
    private let queue = DispatchQueue(label: "dev.whole.fda-probe")
    private let waiters = Mutex<[CheckedContinuation<FullDiskAccessReport, Never>]?>(nil)

    public init(roots: [Root], calls: Calls = .live) {
        source = .roots(roots)
        self.calls = calls
    }

    /// Probes `standardRoots(home:)` under `home`, never resolved: a symlink anywhere in a root's path fails its open
    /// (`unknown`). A home on a network or removable volume isn't probed at all.
    public init(home: String, calls: Calls) {
        source = .home(home)
        self.calls = calls
    }

    public convenience init(home: String) {
        self.init(home: home, calls: .live)
    }

    /// `path` absolute, with repeated slashes and `.` components removed, so the mount check and the open see the same
    /// spelling. Nil for a relative path or one with a `..` component, which is never opened.
    static func normalized(_ path: String) -> String? {
        guard path.utf8.first == UInt8(ascii: "/") else { return nil }
        let parts = components(path).filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        return "/" + parts.joined(separator: "/")
    }

    /// The path's non-empty components, split on the slash byte, not on `Character`s: a combining mark right after a
    /// slash joins it into one `Character`, which a `Character` split would miss.
    static func components(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true).map {
            String(decoding: $0, as: UTF8.self)
        }
    }

    /// Callers waiting on the probe in flight. For tests.
    var waiterCount: Int { waiters.withLock { $0?.count ?? 0 } }

    public func check() async -> FullDiskAccessReport {
        await withCheckedContinuation { continuation in
            let startsProbe = waiters.withLock { waiters in
                if waiters == nil {
                    waiters = [continuation]
                    return true
                }
                waiters!.append(continuation)
                return false
            }
            guard startsProbe else { return }
            queue.async { [self] in
                let result = FullDiskAccessReport(roots: probe())
                let finished = waiters.withLock { waiters in
                    defer { waiters = nil }
                    return waiters ?? []
                }
                for waiter in finished { waiter.resume(returning: result) }
            }
        }
    }

    private func probe() -> [ProtectedRootAccess] {
        // No mount table, no way to tell a network volume: probe nothing (`unknown`).
        let mounts = calls.mounts()
        guard !mounts.isEmpty else { return [] }
        let roots: [Root]
        switch source {
        case .roots(let fixed): roots = fixed
        case .home(let home):
            guard let home = Self.normalized(home), !Mount.isProtected(home, in: mounts) else { return [] }
            roots = Self.standardRoots(home: home)
        }
        return roots.compactMap { root in
            // Never a root on a network or removable volume: opening it can make macOS ask the user. The path is
            // matched and opened in one spelling, the normal one; a path with `..` isn't opened at all.
            guard let path = Self.normalized(root.path), !Mount.isProtected(path, in: mounts) else { return nil }
            let root = Root(name: root.name, path: path)
            let access: RootAccess
            // O_NOFOLLOW_ANY: a symlink in any component (a redirected Library or Application Support included) fails
            // with ELOOP, so the probe never opens a folder outside its list, where macOS might ask the user.
            let fd = calls.open(root.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_DIRECTORY)
            if fd < 0 {
                switch -fd {
                case ENOENT: return nil  // Nothing there to read.
                case EPERM: access = .denied
                default: access = .unknown  // EACCES, ELOOP, ENOTDIR, …: not TCC's answer.
                }
            } else {
                let mode = calls.fstatMode(fd)
                calls.close(fd)
                access = mode.map { $0 & S_IFMT == S_IFDIR } == true ? .readable : .unknown
            }
            return ProtectedRootAccess(name: root.name, path: root.path, access: access)
        }
    }
}
