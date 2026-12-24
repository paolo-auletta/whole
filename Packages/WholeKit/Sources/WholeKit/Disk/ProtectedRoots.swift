internal import CWholeShims
import Darwin

/// The folders macOS protects with TCC, whose contents never cross IPC (AGENTS.md threat model, STACK "Threat model").
///
/// Every IPC reply that describes the disk uses this one list. Inside a protected root a reply has one aggregate size,
/// never children, whatever path or depth the caller asked for and whether or not Whole has Full Disk Access. Only the
/// app's own UI shows what's inside.
///
/// A configured root is matched three ways, and any one makes a folder protected: by identity (volume and file id), so
/// another path to it (a different case, a firmlink like `/System/Volumes/Data/Users/…`, a symlink, `..`) leads to
/// the same root; by its parent's identity and its own name; and by its path (ignoring case and the
/// `/System/Volumes/Data` firmlink prefix). The last two protect a folder put in its place after the scan started (a
/// restore, a migration), even when its parent was replaced too. Some roots are recognized by name wherever they are:
/// Photos libraries, which can live in any folder, and Time Machine backups. The scanner's root walk adds network and
/// removable volumes (`ScanRun.isProtectedVolume`) and answers a protected root moved behind a symlink as its target.
public struct ProtectedRoots: Sendable, Equatable {
    /// Absolute paths of protected folders. A root that doesn't exist is skipped.
    public var folders: [String]
    /// Absolute paths of folders each of whose subfolders is a protected root: other apps' containers. The folder
    /// itself isn't protected, so a reply can list the containers, each as one aggregate.
    public var containersOf: [String]
    /// Folder name suffixes that make a folder protected anywhere, compared ignoring case (`.photoslibrary`).
    public var nameSuffixes: [String]

    public init(folders: [String], containersOf: [String] = [], nameSuffixes: [String] = []) {
        self.folders = folders
        self.containersOf = containersOf
        self.nameSuffixes = nameSuffixes
    }

    /// The protected roots of the user whose home folder is `home`. `system` is the volume root the system-wide roots
    /// are under: `/`, or a fake one in tests.
    public static func standard(home: String, system: String = "/") -> ProtectedRoots {
        func under(_ base: String) -> (String) -> String {
            let base = base.utf8.last == UInt8(ascii: "/") ? base : base + "/"
            return { base + $0 }
        }
        return ProtectedRoots(
            folders: homeFolders.map(under(home)) + systemFolders.map(under(system)),
            containersOf: homeContainers.map(under(home)), nameSuffixes: protectedNameSuffixes)
    }

    /// Disk replies aggregate project names without changing the app's local tree or Safe rule eligibility.
    static func diskIPC(home: String, system: String = "/") -> ProtectedRoots {
        var roots = standard(home: home, system: system)
        roots.folders.append(home + "/Library/Developer/Xcode/DerivedData")
        return roots
    }

    /// Below the home folder: Files and Folders (Desktop, Documents, Downloads), iCloud Drive and file providers, the
    /// Trash, and the app data that needs Full Disk Access (Mail, Messages, Safari, Contacts, Calendars, call history,
    /// iOS backups, ...).
    public static let homeFolders = [
        "Desktop", "Documents", "Downloads", ".Trash",
        "Library/Mobile Documents", "Library/CloudStorage",
        "Library/Mail", "Library/Messages", "Library/Safari", "Library/Cookies", "Library/Calendars",
        "Library/Reminders", "Library/HomeKit", "Library/IdentityServices", "Library/Accounts", "Library/Sharing",
        "Library/Suggestions", "Library/PersonalizationPortrait", "Library/Metadata/CoreSpotlight", "Library/Biome",
        "Library/DuetExpertCenter", "Library/Assistant", "Library/Autosave Information", "Library/Trial",
        "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CallHistoryTransactions", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/MobileSync", "Library/Application Support/Knowledge",
        "Library/Application Support/FaceTime", "Library/Application Support/FileProvider",
    ]

    /// Below the home folder; each subfolder is another app's container.
    public static let homeContainers = [
        "Library/Containers", "Library/Group Containers", "Library/Daemon Containers",
    ]

    /// Below the volume root: the system's privacy database and Time Machine's local backups.
    public static let systemFolders = [
        "Library/Application Support/com.apple.TCC", "Volumes/.timemachine", "System/Volumes/Data/.timemachine",
    ]

    /// Wherever they are: Photos libraries (the System Photo Library can be in any folder) and Time Machine backups
    /// (`Backups.backupdb` on HFS+, `<date>.backup` and `.previous` on APFS).
    public static let protectedNameSuffixes = [".photoslibrary", ".backupdb", ".backup", ".previous"]

    /// The roots resolved for one scan, read now with `lstat` (and `stat` too for a root that's a symlink, so its
    /// target is protected as well). Blocking: call it off the cooperative pool and the main actor.
    func resolve(isCancelled: () -> Bool = { false }) -> ProtectedIdentities {
        var resolved = ProtectedIdentities(
            paths: Set(folders.map(ProtectedIdentities.key)),
            containerPaths: Set(containersOf.map(ProtectedIdentities.key)),
            suffixes: nameSuffixes.map { $0.lowercased() })
        for path in folders {
            if isCancelled() { break }  // The scan stops before reading anything else.
            var info = stat()
            if lstat(path, &info) == 0 {
                resolved.folders.insert(FileIdentity(info))
                if info.st_mode & S_IFMT == S_IFLNK, !isCancelled(), stat(path, &info) == 0 {
                    resolved.folders.insert(FileIdentity(info))
                }
            }
            // The place, too: the parent folder and the name, whatever is there now or later.
            let bytes = Array(path.utf8)
            guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")), slash + 1 < bytes.count else { continue }
            let parent = slash == 0 ? "/" : String(decoding: bytes[..<slash], as: UTF8.self)
            // `stat`: a scan meets the folder a linked parent leads to, never the link.
            guard !isCancelled(), stat(parent, &info) == 0 else { continue }
            resolved.places.insert(
                ProtectedIdentities.Place(
                    parent: FileIdentity(info), name: String(decoding: bytes[(slash + 1)...], as: UTF8.self)))
        }
        for path in containersOf {
            if isCancelled() { break }
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            resolved.containersOf.insert(FileIdentity(info))
            if info.st_mode & S_IFMT == S_IFLNK, !isCancelled(), stat(path, &info) == 0 {
                resolved.containersOf.insert(FileIdentity(info))
            }
            // A container moved elsewhere behind a link: its target is protected wherever a scan meets it.
            guard !isCancelled() else { break }
            resolved.folders.formUnion(Self.linkedTargets(in: path, isCancelled: isCancelled))
        }
        return resolved
    }

    /// The identities of what the symlinks directly in `folder` point to. Lists the folder (its names only, with the
    /// scanner's shim: nothing is downloaded from iCloud) and looks up each link's target.
    private static func linkedTargets(in folder: String, isCancelled: () -> Bool) -> [FileIdentity] {
        let fd = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        let size = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        let entries = UnsafeMutablePointer<WholeScanEntry>.allocate(capacity: whole_scan_max_entries(size))
        defer {
            buffer.deallocate()
            entries.deallocate()
        }
        var targets: [FileIdentity] = []
        // Cancellation is checked before every call: each may block on a stalled volume.
        while !isCancelled(), case let count = whole_scan_read(fd, buffer, size, entries, 0), count > 0 {
            for index in 0..<Int(count) {
                if isCancelled() { return targets }
                // VLNK in `enum vtype` (sys/vnode.h).
                guard entries[index].objtype == 5, let name = entries[index].name else { continue }
                var info = stat()
                if fstatat(fd, name, &info, 0) == 0, info.st_mode & S_IFMT == S_IFDIR {
                    targets.append(FileIdentity(info))
                }
            }
        }
        return targets
    }
}

/// A file's volume and file id: the same however the path to it is spelled.
struct FileIdentity: Hashable, Sendable {
    var device: Int32
    var file: UInt64

    init(device: Int32, file: UInt64) {
        self.device = device
        self.file = file
    }

    init(_ info: stat) {
        self.init(device: info.st_dev, file: info.st_ino)
    }
}

/// `ProtectedRoots` resolved, for one scan.
struct ProtectedIdentities: Sendable {
    /// A configured root's place: its parent folder and its name, compared ignoring case and Unicode normalization,
    /// as APFS and HFS+ volumes usually do.
    struct Place: Hashable, Sendable {
        var parent: FileIdentity
        var name: String

        init(parent: FileIdentity, name: String) {
            self.parent = parent
            self.name = name.lowercased()
        }
    }

    var folders: Set<FileIdentity> = []
    var places: Set<Place> = []
    var containersOf: Set<FileIdentity> = []
    /// The configured paths, as `key`s.
    var paths: Set<String> = []
    var containerPaths: Set<String> = []
    var suffixes: [String] = []

    /// A path compared ignoring case and Unicode normalization (`String` equality), and with the data volume's
    /// firmlinked spelling (`/System/Volumes/Data/Users/…`) taken as the usual one (`/Users/…`).
    static func key(_ path: String) -> String {
        var key = path.lowercased()
        let data = "/system/volumes/data"
        if key.hasPrefix(data + "/") { key.removeFirst(data.count) }
        while key.count > 1, key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// Whether the folder `identity` at `path`, named `name` in the folder `parent`, is a protected root.
    func isRoot(_ identity: FileIdentity, path: String, name: String, parent: FileIdentity?) -> Bool {
        if folders.contains(identity) { return true }
        if !suffixes.isEmpty {
            let lowered = name.lowercased()
            if suffixes.contains(where: { lowered.hasSuffix($0) }) { return true }
        }
        let key = Self.key(path)
        if paths.contains(key) { return true }
        if key.utf8.count > 1, let slash = key.utf8.lastIndex(of: UInt8(ascii: "/")),
            containerPaths.contains(slash == key.utf8.startIndex ? "/" : String(key[..<slash]))
        {
            return true
        }
        guard let parent else { return false }
        return containersOf.contains(parent) || places.contains(Place(parent: parent, name: name))
    }
}
