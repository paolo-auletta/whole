import Darwin
import Foundation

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
