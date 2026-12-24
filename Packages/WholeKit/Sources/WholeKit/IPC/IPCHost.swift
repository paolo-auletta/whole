import Darwin
import Foundation

/// The app's side of the socket, from single-instance lock to shutdown (docs/STACK.md, "CLI ↔ app IPC").
///
/// Two phases. `acquire` takes an exclusive `flock` on `app.lock`; only an acquired host exists, so only the lock
/// holder can unlink a stale socket or bind. `start` then binds and serves. The lock fd lives as long as the host and
/// the lock file is never unlinked (unlinking it would let a second instance lock a fresh file).
public final class IPCHost: @unchecked Sendable {
    public enum Acquisition {
        case acquired(IPCHost)
        case heldByAnotherInstance
        case failed(StartFailure)
    }

    public struct StartFailure: Error, Equatable, Sendable, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    public let paths: IPCPaths
    private let fileSystem: IPCFileSystem
    private let lock = NSLock()
    private var lockFD: Int32
    private var server: IPCServer?
    /// The socket we bound, so `stop` never unlinks one a newer instance created.
    private var boundSocket: (device: dev_t, inode: ino_t)?

    private init(paths: IPCPaths, fileSystem: IPCFileSystem, lockFD: Int32) {
        self.paths = paths
        self.fileSystem = fileSystem
        self.lockFD = lockFD
    }

    deinit { stop() }

    public static func acquire(paths: IPCPaths, fileSystem: IPCFileSystem = .live) -> Acquisition {
        do {
            try paths.prepareForServer(fileSystem)
        } catch {
            ipcLog.error("IPC start failed: \(error.description, privacy: .public)")
            return .failed(error)
        }
        let fd = open(paths.lock, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let error = SystemCallError("open")  // Before any interpolation can touch errno.
            return failed("open \(paths.lock): \(error)")
        }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == fileSystem.userID else {
            close(fd)
            return failed("\(paths.lock) is not a regular file owned by this user")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = SystemCallError("flock")
            close(fd)
            // The caller decides what to do (the app logs it and exits).
            if error.errno == EWOULDBLOCK { return .heldByAnotherInstance }
            return failed("flock \(paths.lock): \(error)")
        }
        return .acquired(IPCHost(paths: paths, fileSystem: fileSystem, lockFD: fd))
    }

    private static func failed(_ reason: String) -> Acquisition {
        ipcLog.error("IPC start failed: \(reason, privacy: .public)")
        return .failed(StartFailure(reason))
    }

    /// Unlinks a stale socket (only if it is one), binds, listens and starts serving.
    public func start(handler: any IPCHandler, configuration: IPCServerConfiguration) throws(StartFailure) {
        lock.lock()
        defer { lock.unlock() }
        do {
            try bindAndServe(handler: handler, configuration: configuration)
        } catch {
            ipcLog.error("IPC start failed: \(error.description, privacy: .public)")
            throw error
        }
    }

    private func bindAndServe(handler: any IPCHandler, configuration: IPCServerConfiguration) throws(StartFailure) {
        guard lockFD >= 0 else { throw StartFailure("the host was stopped") }
        guard server == nil else { throw StartFailure("already started") }
        guard let address = POSIXSocket.address(for: paths.socket) else {
            throw StartFailure("socket path is longer than \(POSIXSocket.maxPathBytes - 1) bytes: \(paths.socket)")
        }
        switch fileSystem.lstat(paths.socket) {
        case .success(let status) where status.kind == .socket:
            guard unlink(paths.socket) == 0 || errno == ENOENT else {
                let error = SystemCallError("unlink")
                throw StartFailure("unlink stale \(paths.socket): \(error)")
            }
        case .success:
            throw StartFailure("\(paths.socket) exists and is not a socket")
        case .failure(let error) where error.errno == ENOENT:
            break
        case .failure(let error):
            throw StartFailure("\(paths.socket): \(error)")
        }

        let fd: Int32
        do { fd = try POSIXSocket.makeSocket() } catch { throw StartFailure(error.description) }
        let bound = POSIXSocket.withSockaddr(address) { bind(fd, $0, $1) }
        guard bound == 0 else {
            let error = SystemCallError("bind")
            close(fd)
            throw StartFailure("bind \(paths.socket): \(error)")
        }
        guard listen(fd, SOMAXCONN) == 0 else {
            let error = SystemCallError("listen")
            close(fd)
            throw StartFailure("listen: \(error)")
        }
        // From lstat on the path: fstat on a socket fd doesn't give the vnode's inode.
        if case .success(let status) = fileSystem.lstat(paths.socket) {
            boundSocket = (status.device, status.inode)
        }
        let server = IPCServer(listenFD: fd, handler: handler, configuration: configuration)
        server.start()
        self.server = server
    }

    /// Stops serving, unlinks our socket if it's still ours, then releases the lock. Bounded, so a stuck handler
    /// can't hang Quit. Safe to call more than once.
    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        server?.stop()
        server = nil
        if let bound = boundSocket, case .success(let status) = fileSystem.lstat(paths.socket),
            status.kind == .socket, status.device == bound.device, status.inode == bound.inode
        {
            unlink(paths.socket)
        }
        boundSocket = nil
        if lockFD >= 0 {
            close(lockFD)
            lockFD = -1
        }
    }
}
