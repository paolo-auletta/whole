import Darwin
import Foundation
import Synchronization

/// Runs a system tool Whole reads from (`/usr/bin/networkQuality`, `/usr/bin/nettop`): `posix_spawn` with its standard
/// input on `/dev/null` and every descriptor but the ones given closed in the child (`POSIX_SPAWN_CLOEXEC_DEFAULT`), so
/// it never inherits the IPC socket or the lock. Every call here blocks: run it on a thread or queue of its own, never
/// the main actor or the cooperative pool.
///
/// Every child has a deadline that covers its exit and its reaping, not only its output: a child that closes its
/// output and lingers is killed at the deadline like a silent one. It's signalled and reaped through `Child`, under
/// one lock, so a signal never reaches a pid the system gave to another process after the reap.
enum ChildProcess {
    /// How long a child killed with SIGKILL may take to be reaped before the caller's deadline gives up on it: `output`
    /// then hands it to a thread of its own (`Child.reapInBackground`) and keeps its `Slot` until it's gone, the speed
    /// test answers its callers and keeps its slot until it's gone.
    static let killGrace: Duration = .seconds(1)

    /// One child of a tool at a time (`nettop`): `output` takes it before it starts the child and gives it back once
    /// the child is gone (exited and reaped), which, for one that outlived SIGKILL, is when its reaper says so, however
    /// long after the call returned. A call while it's held starts nothing and fails at once. So a tool that keeps
    /// stalling has one child and one reaper at most, never one more per retry.
    final class Slot: Sendable {
        private let held = Mutex(false)

        init() {}

        /// Whether a child holds it.
        var isHeld: Bool { held.withLock { $0 } }

        /// Takes it: false when a child holds it already.
        func take() -> Bool {
            held.withLock { held in
                guard !held else { return false }
                held = true
                return true
            }
        }

        func release() {
            held.withLock { $0 = false }
        }
    }

    /// Starts `path` with `arguments`, its standard output and error on `output`. The pid, or nil when it couldn't
    /// start.
    static func spawn(
        _ path: String, _ arguments: [String], output: Int32, environment: [String]? = nil, discardStderr: Bool = false
    ) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output, 1)
        if discardStderr {
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        } else {
            posix_spawn_file_actions_adddup2(&actions, output, 2)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Default signal handling and an empty mask in the child, whatever this process set (the CLI's SIGINT
        // handler), and no descriptor of ours but the three above.
        var everything = sigset_t()
        sigfillset(&everything)
        var nothing = sigset_t()
        sigemptyset(&nothing)
        posix_spawnattr_setsigdefault(&attributes, &everything)
        posix_spawnattr_setsigmask(&attributes, &nothing)
        posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var pid: pid_t = 0
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let env = environment.map { $0.map { strdup($0) } + [nil] }
        defer { env?.forEach { free($0) } }
        let status: Int32
        if let env {
            status = env.withUnsafeBufferPointer {
                posix_spawn(&pid, path, &actions, &attributes, argv, $0.baseAddress!)
            }
        } else {
            status = posix_spawn(&pid, path, &actions, &attributes, argv, environ)
        }
        return status == 0 ? pid : nil
    }

    /// The system calls a `Child` makes, injectable for tests: a fake child that outlives SIGKILL, or one whose
    /// signals are counted.
    struct Calls: Sendable {
        /// `kill(pid, signal)`.
        var kill: @Sendable (pid_t, Int32) -> Void
        /// `waitpid(pid, WNOHANG)`, retried on EINTR: the pid and its raw status once it has exited, 0 while it runs,
        /// -1 when it can't be waited for.
        var wait: @Sendable (pid_t) -> (reaped: pid_t, raw: Int32)

        static let live = Calls(
            kill: { pid, number in _ = Darwin.kill(pid, number) },
            wait: { pid in
                var raw: Int32 = 0
                var reaped: pid_t
                repeat { reaped = waitpid(pid, &raw, WNOHANG) } while reaped == -1 && errno == EINTR
                return (reaped, raw)
            })
    }

    /// A child Whole started. Signals and the reap go through one lock: once it's reaped, its pid is never signalled
    /// again (the system may have given it to another process).
    final class Child: Sendable {
        let pid: pid_t
        private let calls: Calls
        /// The exit status once reaped (or 128 plus the signal that ended it, -1 when it couldn't be read).
        private let status = Mutex<Int32?>(nil)
        /// Whether it was reaped after a normal exit, not a signal or an unreadable wait.
        private let exitedNormally = Mutex(false)
        /// Whether it has been handed to a reaper: one at most.
        private let handedOff = Mutex(false)

        init(pid: pid_t, calls: Calls = .live) {
            self.pid = pid
            self.calls = calls
        }

        /// Sends `number` unless it has been reaped.
        func signal(_ number: Int32) {
            status.withLock { status in
                if status == nil { calls.kill(pid, number) }
            }
        }

        /// Reaps it if it has exited: its status, or nil while it runs. Never blocks.
        func reapIfExited() -> Int32? {
            status.withLock { status in
                if let status { return status }
                let (reaped, raw) = calls.wait(pid)
                if reaped == pid {
                    let signal = raw & 0x7f
                    status = signal == 0 ? (raw >> 8) & 0xff : 128 + signal
                    if signal == 0 { exitedNormally.withLock { $0 = true } }
                } else if reaped == -1 {
                    status = -1  // Not ours to wait for any more: never signal it.
                }
                return status
            }
        }

        /// True once it has been reaped after a normal exit; false for a signal, an unreadable wait, or while it runs.
        var exitedNormallyAfterReap: Bool { exitedNormally.withLock { $0 } }

        /// Waits for it to exit until `deadline`, then kills it (SIGKILL) and waits `killGrace` more. Returns its
        /// status, and whether it had to be killed. Blocks until then: the deadline is the caller's, exit and reap
        /// included. A nil status means it's still there (stuck in the kernel, SIGKILL pending): it's still the
        /// caller's, who either waits on (`waitUntilGone()`) or hands it to `reapInBackground(then:)`, never drops it.
        func reap(
            by deadline: ContinuousClock.Instant, killGrace: Duration = ChildProcess.killGrace
        ) -> (status: Int32?, killed: Bool) {
            if let status = waitForExit(until: deadline) { return (status, false) }
            signal(SIGKILL)
            return (waitForExit(until: .now + killGrace), true)
        }

        /// Blocks until it's gone (exited and reaped), however long that takes, polling every 100 ms. For a child
        /// already killed that outlived `reap(by:)`.
        @discardableResult
        func waitUntilGone() -> Int32 {
            while true {
                if let status = reapIfExited() { return status }
                usleep(100_000)
            }
        }

        /// Hands it to a thread of its own that reaps it whenever it goes (`waitUntilGone()`), then calls `then` and
        /// ends: nothing polls once it's gone. For a caller whose deadline can't wait on a child that outlived
        /// `reap(by:)`. Once per child: a second call starts nothing, never calls its `then`, and returns false.
        @discardableResult
        func reapInBackground(then: @escaping @Sendable (Int32) -> Void = { _ in }) -> Bool {
            let first = handedOff.withLock { handedOff in
                guard !handedOff else { return false }
                handedOff = true
                return true
            }
            guard first else { return false }
            let thread = Thread { [self] in then(waitUntilGone()) }
            thread.name = "dev.whole.reaper"
            thread.start()
            return true
        }

        /// Polls for its exit until `deadline`, a millisecond at first, then up to 20 ms apart.
        func waitForExit(until deadline: ContinuousClock.Instant) -> Int32? {
            var pause: Duration = .milliseconds(1)
            while true {
                if let status = reapIfExited() { return status }
                let left = ContinuousClock.now.duration(to: deadline)
                guard left > .zero else { return nil }
                ChildProcess.sleep(min(pause, left))
                pause = min(pause * 2, .milliseconds(20))
            }
        }
    }

    static func sleep(_ duration: Duration) {
        let microseconds = max(duration / .microseconds(1), 0)
        usleep(useconds_t(min(microseconds, 1_000_000).rounded(.up)))
    }

    /// Runs `path` to its end and returns what it printed, or nil when it couldn't start, failed, printed more than
    /// `limit` bytes, or wasn't gone (exited and reaped) within `timeout`: it's killed then. Blocks for at most
    /// `timeout` plus `killGrace`. With a `slot`, nil at once, starting nothing, while another child holds it (one
    /// that outlived SIGKILL holds it until its reaper has reaped it). `calls` are the child's signals and waits, for
    /// tests.
    static func output(
        _ path: String, _ arguments: [String], timeout: Duration, limit: Int, slot: Slot? = nil,
        calls: Calls = .live, killGrace: Duration = ChildProcess.killGrace,
        environment: [String]? = nil, retaining lifetime: (any Sendable)? = nil, discardStderr: Bool = false
    ) -> Data? {
        guard
            case .exited(0, let data)? = outputResult(
                path, arguments, timeout: timeout, limit: limit, slot: slot, calls: calls, killGrace: killGrace,
                environment: environment, retaining: lifetime, discardStderr: discardStderr)
        else { return nil }
        return data
    }

    enum OutputResult {
        case exited(Int32, Data), interrupted
    }

    /// Preserves non-zero exit status and distinguishes a client interrupted by a bound or read failure.
    static func outputResult(
        _ path: String, _ arguments: [String], timeout: Duration, limit: Int, slot: Slot? = nil,
        calls: Calls = .live, killGrace: Duration = ChildProcess.killGrace,
        environment: [String]? = nil, retaining lifetime: (any Sendable)? = nil, discardStderr: Bool = false
    ) -> OutputResult? {
        if let slot, !slot.take() { return nil }
        // Given back on every path but a child handed to its reaper, which gives it back once the child is gone.
        var reaping = false
        defer { if !reaping { slot?.release() } }
        var pipeEnds: [Int32] = [0, 0]
        guard pipe(&pipeEnds) == 0 else { return nil }
        let (reading, writing) = (pipeEnds[0], pipeEnds[1])
        // Mark both ends close-on-exec before spawning so concurrent child spawns can't inherit them; `posix_spawn`'s
        // `adddup2` clears `FD_CLOEXEC` on the child's stdout.
        _ = fcntl(reading, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writing, F_SETFD, FD_CLOEXEC)
        guard let pid = spawn(path, arguments, output: writing, environment: environment, discardStderr: discardStderr)
        else {
            close(reading)
            close(writing)
            return nil
        }
        close(writing)
        let child = Child(pid: pid, calls: calls)
        let deadline = ContinuousClock.now + timeout
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var failed = false
        reading: while true {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else {
                failed = true
                break
            }
            var descriptor = pollfd(fd: reading, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(min(left / .milliseconds(1), 60_000).rounded(.up))
            let ready = poll(&descriptor, 1, max(milliseconds, 1))
            if ready < 0 {
                if errno == EINTR { continue }
                failed = true
                break
            }
            if ready == 0 { continue }
            let count = buffer.withUnsafeMutableBytes { read(reading, $0.baseAddress, $0.count) }
            switch count {
            case 1...:
                guard data.count + count <= limit else {
                    failed = true
                    break reading
                }
                data.append(contentsOf: buffer[0..<count])
            case 0:
                break reading  // End of output; the child may still be running, the deadline covers its exit.
            default:
                if errno == EINTR { continue }
                failed = true
                break reading
            }
        }
        close(reading)
        if failed { child.signal(SIGKILL) }
        let (status, killed) = child.reap(by: deadline, killGrace: killGrace)
        // Still there after SIGKILL: a thread of its own reaps it, so this call keeps its deadline, and the slot stays
        // its until then.
        if status == nil {
            reaping = true
            child.reapInBackground { _ in
                withExtendedLifetime(lifetime) { slot?.release() }
            }
        }
        // A signal (a crash included) or an unreadable wait status is an interruption, not an exit status.
        if failed || killed || status == nil || !child.exitedNormallyAfterReap { return .interrupted }
        return .exited(status!, data)
    }
}

/// A folder of Whole's own for one file a child writes (the speed test's report): made with `mkdtemp` (mode 0700) in
/// the app's temporary folder and held open, so its file is read and removed only through the folder's descriptor,
/// never by a path someone could swap. Its one file has a fixed name (`file`), given when it's made: nothing else in
/// it is read or removed. It's the app's scratch, not the user's files: `remove()` takes no path, unlinks only `file`
/// (never a folder, never through a link), then the folder only if it's empty and still the one made, so a file the
/// child left under another name (an interrupted atomic write's temporary) keeps it, in the app's own temporary
/// folder, which macOS empties. It assumes what the threat model does: a process of the same user can swap folders
/// in the app's temporary folder between two calls, and could as well delete there itself (AGENTS.md, "One deletion
/// chokepoint").
final class ScratchFolder {
    /// The folder's path, to hand to the child.
    let path: String
    /// The one file's name in it.
    let file: String
    private let parent: Int32
    private let folder: Int32
    private let name: String
    private var removed = false

    private init(path: String, file: String, parent: Int32, folder: Int32, name: String) {
        self.path = path
        self.file = file
        self.parent = parent
        self.folder = folder
        self.name = name
    }

    deinit { remove() }

    /// The path of its file, to hand to the child.
    var filePath: String { path + "/" + file }

    /// Makes a folder named `prefix` and six random characters in `directory`, for a file named `file`. Nil when it
    /// can't, when `file` isn't a plain name (empty, `.`, `..` or with a `/`), or when what it opened isn't a folder
    /// of this user's that only this user can use.
    static func make(in directory: String = NSTemporaryDirectory(), prefix: String, file: String) -> ScratchFolder? {
        guard !file.isEmpty, file != ".", file != "..", !file.contains("/"), !file.utf8.contains(0) else { return nil }
        let parent = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { return nil }
        var template = Array((directory + "/" + prefix + ".XXXXXX").utf8CString)
        guard let made = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress) }) else {
            close(parent)
            return nil
        }
        let path = String(cString: made)
        let name = String(path.split(separator: "/").last ?? "")
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard folder >= 0, fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            if folder >= 0 { close(folder) }
            close(parent)
            return nil
        }
        return ScratchFolder(path: path, file: file, parent: parent, folder: folder, name: name)
    }

    /// Its file, read through the folder's descriptor: nil unless it's a regular file (not a link, a pipe or a
    /// device) of at most `limit` bytes.
    func read(limit: Int) -> Data? {
        guard !removed else { return nil }
        let descriptor = openat(folder, file, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return data }
            guard data.count + count <= limit else { return nil }  // It grew since `fstat`.
            data.append(contentsOf: buffer[0..<count])
        }
    }

    /// Removes its file, then the folder, through descriptors: `file` unlinked by name unless it's a folder (a link
    /// itself, never what it points to), then the folder, only if it's still the one made (same device and inode) and
    /// empty (`rmdir` removes nothing else). Nothing else in it is touched. Closes the descriptors. Safe to call more
    /// than once.
    func remove() {
        guard !removed else { return }
        removed = true
        defer {
            close(folder)
            close(parent)
        }
        var info = stat()
        if fstatat(folder, file, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT != S_IFDIR {
            unlinkat(folder, file, 0)
        }
        var opened = stat()
        var named = stat()
        guard fstat(folder, &opened) == 0, fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
            opened.st_dev == named.st_dev, opened.st_ino == named.st_ino
        else { return }
        unlinkat(parent, name, AT_REMOVEDIR)
    }
}
