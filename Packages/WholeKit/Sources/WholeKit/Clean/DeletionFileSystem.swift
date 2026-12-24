import Darwin
import Foundation
import Synchronization

/// Descriptor operations run on the chokepoint's queue. A child reaper may retain its staging lock
/// until reap, then unlock and close it by releasing this owner.
final class DeletionFD: Sendable {
    let raw: Int32
    private let locked = Mutex(false)
    init(_ raw: Int32) throws {
        guard raw >= 0 else { throw DeletionFailure.system("open", errno) }
        self.raw = raw
    }
    /// An exclusive nonblocking `flock`: nil once held, else its errno, read at the failure. Release unlocks
    /// explicitly before closing: a concurrent spawn's transient copy of this descriptor would otherwise keep the
    /// lock held after close.
    func lockExclusive() -> Int32? {
        locked.withLock { locked in
            if locked { return nil }
            guard flock(raw, LOCK_EX | LOCK_NB) == 0 else { return errno }
            locked = true
            return nil
        }
    }
    deinit {
        if locked.withLock({ $0 }) { flock(raw, LOCK_UN) }
        close(raw)
    }
}

struct DeletionIdentity: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let seconds: Int64
    let nanoseconds: Int64
    let mode: UInt16

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        seconds = Int64(info.st_mtimespec.tv_sec)
        nanoseconds = Int64(info.st_mtimespec.tv_nsec)
        mode = info.st_mode
    }
    func sameObject(_ other: Self) -> Bool { device == other.device && inode == other.inode }
    func matches(_ item: DeletionItem) -> Bool {
        device == item.device && inode == item.inode
            && (item.kind == .directory ? isDirectory : isFile)
            && (item.kind == .directory && !item.isFrozen
                || seconds == item.modifiedSeconds && nanoseconds == item.modifiedNanoseconds)
    }
    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    var isFile: Bool { mode & S_IFMT == S_IFREG }
}

enum DeletionFS {
    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK

    static func identity(_ fd: Int32) throws -> DeletionIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw DeletionFailure.system("fstat", errno) }
        return DeletionIdentity(info)
    }

    static func entry(_ fd: Int32, _ name: String) throws -> DeletionIdentity { DeletionIdentity(try info(fd, name)) }

    static func info(_ fd: Int32, _ name: String) throws -> stat {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw DeletionFailure.system("fstatat", errno)
        }
        return info
    }

    static func walk(
        _ root: Int32, _ parts: [String], device: Int32? = nil, basePath: String = "",
        deviceForPath: ((String, Int32) -> Int32)? = nil
    ) throws -> DeletionFD {
        var path = basePath
        var current = try DeletionFD(dup(root))
        for part in parts {
            guard try info(current.raw, part).st_flags & UInt32(SF_DATALESS) == 0 else {
                throw DeletionFailure.skip("not downloaded")
            }
            let opened = openat(current.raw, part, directoryFlags)
            if opened < 0 && (errno == ELOOP || errno == ENOTDIR) {
                throw DeletionFailure.skip("symlink or non-directory ancestor")
            }
            let next = try DeletionFD(opened)
            path += "/" + part
            let actualDevice = try identity(next.raw).device
            let mappedDevice = deviceForPath?(path, actualDevice) ?? actualDevice
            if let device, actualDevice != device || mappedDevice != device {
                throw DeletionFailure.skip("second volume or mount point")
            }
            current = next
        }
        return current
    }

    static func home(_ path: String) throws -> DeletionFD {
        let root = try DeletionFD(open("/", directoryFlags))
        return try walk(root.raw, DeletionPolicy.components(path))
    }

    static func names(_ fd: Int32, limit: Int = .max) throws -> [String] {
        // openat(".") gets an independent directory offset. dup alone shares the scan offset with fd.
        let scan = openat(fd, ".", directoryFlags)
        guard scan >= 0 else { throw DeletionFailure.system("open scan", errno) }
        let copy = dup(scan)
        close(scan)
        guard copy >= 0 else { throw DeletionFailure.system("dup", errno) }
        guard let stream = fdopendir(copy) else {
            close(copy)
            throw DeletionFailure.system("fdopendir", errno)
        }
        defer { closedir(stream) }
        var result: [String] = []
        while true {
            errno = 0
            guard let item = readdir(stream) else {
                guard errno == 0 else { throw DeletionFailure.system("readdir", errno) }
                return result
            }
            let name = withUnsafeBytes(of: item.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard name != ".", name != ".." else { continue }
            // Reject invalid UTF-8 rather than looking up a replacement-character spelling.
            let valid = withUnsafeBytes(of: item.pointee.d_name) { bytes in
                String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8) != nil
            }
            guard valid else { throw DeletionFailure.skip("unrepresentable name") }
            guard result.count < limit else { throw DeletionFailure.skip("tooLarge") }
            result.append(name)
        }
    }

    static func sync(_ fd: Int32) throws {
        guard fsync(fd) == 0 else { throw DeletionFailure.system("fsync", errno) }
    }

    static func rename(_ source: Int32, _ name: String, _ destination: Int32, _ target: String) throws {
        guard renameatx_np(source, name, destination, target, UInt32(RENAME_EXCL)) == 0 else {
            throw DeletionFailure.system("exclusive rename", errno)
        }
    }

    static func available(_ fd: Int32) -> Int64? {
        var info = statfs()
        guard fstatfs(fd, &info) == 0 else { return nil }
        let (bytes, overflow) = UInt64(info.f_bavail).multipliedReportingOverflow(by: UInt64(info.f_bsize))
        return overflow ? nil : Int64(exactly: bytes)
    }
}
