import Darwin

/// A failed system call and its `errno`.
public struct SystemCallError: Error, Equatable, Sendable, CustomStringConvertible {
    public var call: String
    public var errno: Int32

    public init(_ call: String, errno: Int32 = Darwin.errno) {
        self.call = call
        self.errno = errno
    }

    public var description: String { "\(call): \(String(cString: strerror(errno)))" }
}

/// The parts of `lstat` the IPC path checks need.
public struct FileStatus: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case directory, socket, regular, symlink, other }

    public var kind: Kind
    public var owner: uid_t
    /// Permission bits only (`st_mode & 0o7777`).
    public var permissions: mode_t
    public var device: dev_t
    public var inode: ino_t

    public init(kind: Kind, owner: uid_t, permissions: mode_t, device: dev_t = 0, inode: ino_t = 0) {
        self.kind = kind
        self.owner = owner
        self.permissions = permissions
        self.device = device
        self.inode = inode
    }

    init(_ st: stat) {
        let kind: Kind =
            switch st.st_mode & S_IFMT {
            case S_IFDIR: .directory
            case S_IFSOCK: .socket
            case S_IFREG: .regular
            case S_IFLNK: .symlink
            default: .other
            }
        self.init(kind: kind, owner: st.st_uid, permissions: st.st_mode & 0o7777, device: st.st_dev, inode: st.st_ino)
    }
}

/// File system calls the IPC code makes, injectable so tests can fake ownership, symlinks and `EPERM`.
public struct IPCFileSystem: Sendable {
    public var lstat: @Sendable (String) -> Result<FileStatus, SystemCallError>
    /// The user the socket directory and socket must belong to.
    public var userID: uid_t

    public init(lstat: @escaping @Sendable (String) -> Result<FileStatus, SystemCallError>, userID: uid_t) {
        self.lstat = lstat
        self.userID = userID
    }

    public static let live = IPCFileSystem(
        lstat: { path in
            var st = stat()
            return Darwin.lstat(path, &st) == 0 ? .success(FileStatus(st)) : .failure(SystemCallError("lstat"))
        },
        userID: getuid()
    )
}

/// Small socket helpers shared by the server and the client.
enum POSIXSocket {
    /// `sun_path` holds 104 bytes on Darwin, including the terminating NUL.
    static let maxPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    static func address(for path: String) -> sockaddr_un? {
        let bytes = Array(path.utf8)
        guard bytes.count < maxPathBytes else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    /// A new nonblocking, close-on-exec, no-SIGPIPE stream socket.
    static func makeSocket() throws(SystemCallError) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SystemCallError("socket") }
        do {
            try configure(fd)
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// Close-on-exec so a launched child can't inherit the fd; no SIGPIPE so a vanished peer is an `EPIPE`, not a
    /// crash; nonblocking for dispatch sources and `poll`.
    static func configure(_ fd: Int32) throws(SystemCallError) {
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw SystemCallError("fcntl(FD_CLOEXEC)") }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw SystemCallError("fcntl(O_NONBLOCK)")
        }
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw SystemCallError("setsockopt(SO_NOSIGPIPE)")
        }
    }

    static func withSockaddr<T>(_ address: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

/// The user's home directory from the password database, never `$HOME` (which any caller can set).
public func userHomeDirectory() -> String? {
    var entry = passwd()
    var result: UnsafeMutablePointer<passwd>?
    var size = sysconf(_SC_GETPW_R_SIZE_MAX)
    if size <= 0 { size = 16 << 10 }
    var buffer = [CChar](repeating: 0, count: size)
    // `pw_dir` points into `buffer`, so it is copied while the buffer pointer is still valid.
    return buffer.withUnsafeMutableBufferPointer { storage -> String? in
        guard getpwuid_r(getuid(), &entry, storage.baseAddress, storage.count, &result) == 0, result != nil,
            let dir = entry.pw_dir
        else { return nil }
        return String(cString: dir)
    }
}
