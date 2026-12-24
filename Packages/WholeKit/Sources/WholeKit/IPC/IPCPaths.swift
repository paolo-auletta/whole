import Darwin
import Foundation

/// Where one flavor's socket and lock live: `~/Library/Application Support/<Whole|WholeDev|WholeAstraTools>/`.
///
/// Not `$TMPDIR` (`dirhelper` deletes old files there) and not `Caches` (cleaners purge it). The directory is 0700:
/// that, not the socket's own mode, keeps other users out.
public struct IPCPaths: Sendable, Equatable {
    public var directory: String
    /// `ipc.sock`, except in the Debug prototype's longer `WholeAstraTools` directory when that path alone would
    /// overflow `sun_path` and `s` (7 bytes shorter) fits. A path too long either way keeps `ipc.sock` and fails as
    /// usual. Every other flavor and every path that fits keeps `ipc.sock`.
    public var socket: String {
        let standard = directory + "/ipc.sock"
        let short = directory + "/s"
        guard directory.hasSuffix("/" + Self.prototypeDirectoryName),
            standard.utf8.count >= POSIXSocket.maxPathBytes, short.utf8.count < POSIXSocket.maxPathBytes
        else { return standard }
        return short
    }
    public var lock: String { directory + "/app.lock" }
    /// Persisted snapshot of the last finished disk scan (`DiskScanStore`).
    public var diskScan: String { directory + "/disk-scan.bin" }

    /// The prototype's `Flavor.supportDirectoryName`, 7 bytes longer than `WholeDev`.
    static let prototypeDirectoryName = "WholeAstraTools"

    public init(directory: String) {
        self.directory = directory
    }

    /// `<supportDirectory>/<Whole|WholeDev>`.
    public init(supportDirectory: String, flavor: Flavor) {
        self.init(directory: supportDirectory + "/" + flavor.supportDirectoryName)
    }

    /// `~/Library/Application Support`, with home from the password database. Nil if the lookup fails.
    public static func userSupportDirectory() -> String? {
        userHomeDirectory().map { $0 + "/Library/Application Support" }
    }

    /// What a client found at the socket path, before connecting.
    public enum ClientCheck: Equatable, Sendable {
        case ready
        /// The directory or socket doesn't exist: the app isn't running (yet).
        case missing
        /// `EPERM`/`EACCES`, typically an agent sandbox.
        case permissionDenied(String)
        /// Something is there but it isn't safe or isn't a socket. Never launch over it.
        case unsafe(String)
    }

    /// Client-side checks. Creates nothing.
    public func checkForClient(_ fs: IPCFileSystem) -> ClientCheck {
        switch fs.lstat(directory) {
        case .failure(let error): return Self.classify(error, path: directory)
        case .success(let status):
            guard status.kind == .directory else { return .unsafe("\(directory) is not a directory") }
            guard status.owner == fs.userID else { return .unsafe("\(directory) belongs to another user") }
            guard status.permissions & 0o077 == 0 else {
                return .unsafe(
                    "\(directory) is accessible to other users (mode \(String(status.permissions, radix: 8)))")
            }
        }
        switch fs.lstat(socket) {
        case .failure(let error): return Self.classify(error, path: socket)
        case .success(let status):
            // No mode check: `bind` creates the socket 0777 & ~umask, and the 0700 directory already protects it.
            guard status.kind == .socket else { return .unsafe("\(socket) is not a socket") }
            guard status.owner == fs.userID else { return .unsafe("\(socket) belongs to another user") }
        }
        return .ready
    }

    private static func classify(_ error: SystemCallError, path: String) -> ClientCheck {
        switch error.errno {
        case ENOENT: .missing
        case EPERM, EACCES: .permissionDenied("\(path): \(error)")
        default: .unsafe("\(path): \(error)")
        }
    }

    /// Server-side: creates the directory 0700 if missing and repairs a looser mode on a directory the user owns. A
    /// symlink, a non-directory or another owner is an error.
    public func prepareForServer(_ fs: IPCFileSystem) throws(IPCHost.StartFailure) {
        if case .failure(let error) = fs.lstat(directory), error.errno == ENOENT {
            let parent = (directory as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if mkdir(directory, 0o700) != 0, errno != EEXIST {
                let error = SystemCallError("mkdir")  // Before any interpolation can touch errno.
                throw .init("mkdir \(directory): \(error)")
            }
        }
        let status: FileStatus
        switch fs.lstat(directory) {
        case .failure(let error): throw .init("\(directory): \(error)")
        case .success(let value): status = value
        }
        guard status.kind == .directory else { throw .init("\(directory) is not a real directory") }
        guard status.owner == fs.userID else { throw .init("\(directory) belongs to another user") }
        guard status.permissions & 0o077 != 0 else { return }

        // Repair through an fd opened without following links, re-checked with fstat, so a swap between the lstat
        // and the chmod can't redirect it.
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let error = SystemCallError("open")
            throw .init("open \(directory): \(error)")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == fs.userID else {
            throw .init("\(directory) changed while being repaired")
        }
        guard fchmod(fd, 0o700) == 0 else {
            let error = SystemCallError("fchmod")
            throw .init("fchmod \(directory): \(error)")
        }
    }
}
