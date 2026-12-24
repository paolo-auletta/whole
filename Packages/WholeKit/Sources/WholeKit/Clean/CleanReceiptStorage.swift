import Darwin
import Foundation
import Synchronization

/// Files of cleanup receipts under `Library/Application Support/<flavor>/CleanReceipts`, with the rules of
/// `CleanSessionStorage`: no-follow opens, a private 0700 folder, 0600 regular files, an advisory lock, synced writes.
///
/// Every call blocks, so only owned queues make them: the chokepoint's, or `CleanReceiptStore`'s. Only fixed names in
/// this folder are written or removed. Errors carry no path.
final class CleanReceiptStorage: Sendable {
    typealias FileIdentity = CleanSessionStorage.FileIdentity

    struct Loaded {
        var document: CleanReceiptDocument
        var identity: FileIdentity
        /// After the last complete line. A crash can leave part of another behind it.
        var end: Int
    }

    /// What retention needs of a receipt, so a scan never holds more than one whole document.
    struct Stored {
        let id: String
        var identity: FileIdentity
        let startedAt: Date
        var hasAvailable: Bool
        let mayHaveIntent: Bool
        var isCorrupt = false
        var summary: CleanReceipt.Summary?
        /// Capped, so a sum over a full folder can't overflow whatever sizes it claims.
        var bytes: Int { Int(min(max(0, identity.size), 1 << 40)) }
    }

    static let prefix = "receipt-"
    static let suffix = ".json"
    static let tempPrefix = ".tmp-"
    static let maxDirectoryEntries = 4096

    let home: String?
    let policy: CleanReceiptRetentionPolicy
    private let parts: [String]
    private let lockTimeout: Duration
    private let sync: @Sendable (Int32) throws -> Void
    private let syncedDirectories = Mutex(false)

    init(
        home: String?, flavor: Flavor, policy: CleanReceiptRetentionPolicy = .init(),
        lockTimeout: Duration = .seconds(2),
        sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
    ) {
        self.home = home
        self.policy = policy
        self.lockTimeout = lockTimeout
        self.sync = sync
        parts = ["Library", "Application Support", flavor.supportDirectoryName, "CleanReceipts"]
    }

    static var unavailable: WholeError {
        WholeError(.cleanReceiptStorageUnavailable, "Receipt storage is unavailable.")
    }
    static func corrupt(_ id: String) -> WholeError {
        WholeError(.cleanReceiptCorrupt, "Receipt \(id) is unreadable or corrupt.")
    }
    static func notFound(_ id: String) -> WholeError {
        WholeError(.cleanReceiptNotFound, "There's no receipt with id \(id).")
    }

    static func validate(_ id: String) throws {
        guard CleanSessionStorage.isValidSessionID(id) else {
            throw WholeError(.cleanReceiptInvalidID, "Invalid receipt id.")
        }
    }

    func privacy() throws -> CleanPrivacy {
        guard let home else { throw Self.unavailable }
        return CleanPrivacy(home: home)
    }

    // MARK: - Folder and lock

    /// Runs `body` with the folder locked, and with no error but a `WholeError`. Nil when nothing was ever stored and
    /// `create` is false.
    func locked<T>(exclusive: Bool, create: Bool = false, _ body: (Int32) throws -> T) throws(WholeError) -> T? {
        do {
            guard let directory = try directory(create: create) else { return nil }
            let deadline = ContinuousClock.now + lockTimeout
            while flock(directory.raw, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EINTR else { throw Self.unavailable }
                guard ContinuousClock.now < deadline else { throw WholeError(.timeout, "Receipt storage is busy.") }
                Thread.sleep(forTimeInterval: 0.01)
            }
            defer { flock(directory.raw, LOCK_UN) }
            return try body(directory.raw)
        } catch let error as WholeError { throw error } catch { throw Self.unavailable }
    }

    private func directory(create: Bool) throws -> DeletionFD? {
        guard let home else { throw Self.unavailable }
        let syncing = create && syncedDirectories.withLock { !$0 }
        var chain = [try DeletionFS.home(home)]
        for name in parts {
            let parent = chain.last!
            if create, mkdirat(parent.raw, name, 0o700) == 0 {
                if !syncing { try sync(parent.raw) }
            } else if create, errno != EEXIST {
                throw Self.unavailable
            }
            let raw = openat(parent.raw, name, DeletionFS.directoryFlags)
            if raw < 0, errno == ENOENT, !create { return nil }
            let next = try DeletionFD(raw)
            var info = stat()
            guard fstat(next.raw, &info) == 0, info.st_uid == getuid() else { throw Self.unavailable }
            chain.append(next)
        }
        guard try DeletionFS.identity(chain.last!.raw).mode & 0o777 == 0o700 else { throw Self.unavailable }
        if syncing {
            for directory in chain { try sync(directory.raw) }
            syncedDirectories.withLock { $0 = true }
        }
        return chain.last
    }

    // MARK: - One receipt

    static func name(_ id: String) -> String { prefix + id + suffix }

    private static func id(_ name: String) -> String? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.utf8.count > prefix.count + suffix.count else {
            return nil
        }
        let id = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return CleanSessionStorage.isValidSessionID(id) ? id : nil
    }

    private static func isPrivateFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid() && info.st_nlink == 1
            && info.st_mode & 0o777 == 0o600
    }

    /// Whether `name` is still this open file, and a private regular one.
    private static func isEntry(_ name: String, in directory: Int32, theFileAt file: Int32) -> Bool {
        var opened = stat()
        var named = stat()
        return fstat(file, &opened) == 0 && fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0
            && isPrivateFile(named) && FileIdentity(opened).sameObject(FileIdentity(named))
    }

    private func open(_ id: String, in directory: Int32, writing: Bool) throws -> (file: DeletionFD, info: stat) {
        let flags = (writing ? O_RDWR : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let raw = openat(directory, Self.name(id), flags)
        if raw < 0, errno == ENOENT { throw Self.notFound(id) }
        guard let file = try? DeletionFD(raw) else { throw Self.corrupt(id) }
        var info = stat()
        guard fstat(file.raw, &info) == 0, Self.isPrivateFile(info), info.st_size <= policy.maxReceiptBytes else {
            throw Self.corrupt(id)
        }
        return (file, info)
    }

    func read(_ id: String, in directory: Int32) throws -> Loaded {
        let (file, info) = try open(id, in: directory, writing: false)
        return try read(id, file, info)
    }

    private func read(_ id: String, _ file: DeletionFD, _ info: stat) throws -> Loaded {
        let privacy = try privacy()
        var data = Data(count: Int(info.st_size))
        let isComplete = data.withUnsafeMutableBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = pread(file.raw, bytes.baseAddress! + offset, bytes.count - offset, off_t(offset))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        var after = stat()
        guard isComplete, fstat(file.raw, &after) == 0, FileIdentity(after) == FileIdentity(info),
            let end = data.lastIndex(of: 10)
        else { throw Self.corrupt(id) }
        do {
            let decoder = WholeJSON.makeDecoder()
            let lines = data[...end].split(separator: 10)
            guard let first = lines.first else { throw Self.corrupt(id) }
            var document = try decoder.decode(CleanReceiptDocument.self, from: first)
            guard document.isValid, document.id == id else { throw Self.corrupt(id) }
            for line in lines.dropFirst() {
                _ = try document.apply(decoder.decode(CleanReceiptDocument.Change.self, from: line))
            }
            document.redact(by: privacy)
            return Loaded(document: document, identity: FileIdentity(info), end: end + 1)
        } catch { throw Self.corrupt(id) }
    }

    /// Adds one change to the file, or nothing when it already holds it. Synced either way: the change may be there
    /// only because an earlier attempt failed at the sync. `known` is what the caller last read or wrote, and is nil
    /// after a failure, so the next call reads the file again.
    func append(
        _ change: CleanReceiptDocument.Change, to id: String, known: inout Loaded?, in directory: Int32
    ) throws -> Bool {
        let (file, info) = try open(id, in: directory, writing: true)
        var loaded: Loaded
        if let known, known.identity == FileIdentity(info) {
            loaded = known
        } else {
            loaded = try read(id, file, info)
        }
        known = nil
        let change = loaded.document.redacted(change, by: try privacy())
        let isNew = try loaded.document.apply(change)
        if isNew {
            let line = try WholeJSON.makeEncoder().encode(change) + [10]
            if loaded.end + line.count > policy.maxReceiptBytes {
                try rewrite(&loaded, in: directory)
                known = loaded
                return true
            }
            guard ftruncate(file.raw, off_t(loaded.end)) == 0 else { throw Self.unavailable }
            do {
                try Self.write(line, to: file.raw, at: loaded.end)
                try sync(file.raw)
            } catch {
                _ = ftruncate(file.raw, off_t(loaded.end))
                throw error
            }
            loaded.end += line.count
        } else {
            try sync(file.raw)
            try sync(directory)
        }
        // An outcome written to a file that is no longer the receipt isn't recorded.
        var after = stat()
        guard Self.isEntry(Self.name(id), in: directory, theFileAt: file.raw), fstat(file.raw, &after) == 0
        else { throw Self.unavailable }
        loaded.identity = FileIdentity(after)
        known = loaded
        return isNew
    }

    func create(_ document: CleanReceiptDocument, in directory: Int32) throws -> Loaded {
        try write(document, replacing: nil, in: directory)
    }

    /// Replaces exactly the file it was read from, folding in its changes. What they no longer say is then gone.
    func rewrite(_ loaded: inout Loaded, in directory: Int32) throws {
        loaded = try write(loaded.document, replacing: loaded.identity, in: directory)
    }

    private func write(_ document: CleanReceiptDocument, replacing: FileIdentity?, in directory: Int32) throws -> Loaded
    {
        var document = document
        document.redact(by: try privacy())
        let data = try WholeJSON.makeEncoder().encode(document) + [10]
        guard data.count <= policy.maxReceiptBytes else { throw Self.unavailable }
        let name = Self.name(document.id)
        let temp = Self.tempPrefix + UUID().uuidString.lowercased()
        let file = try DeletionFD(openat(directory, temp, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600))
        var published = false
        do {
            try Self.write(data, to: file.raw, at: 0)
            try sync(file.raw)
            // Both names are checked after the slow part, right before the rename.
            guard Self.isEntry(temp, in: directory, theFileAt: file.raw) else { throw Self.unavailable }
            if let replacing {
                var info = stat()
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, Self.isPrivateFile(info),
                    FileIdentity(info) == replacing, renameat(directory, temp, directory, name) == 0
                else { throw Self.unavailable }
            } else {
                try DeletionFS.rename(directory, temp, directory, name)
            }
            published = true
            try sync(directory)
            var info = stat()
            guard Self.isEntry(name, in: directory, theFileAt: file.raw), fstat(file.raw, &info) == 0
            else { throw Self.unavailable }
            return Loaded(document: document, identity: FileIdentity(info), end: data.count)
        } catch {
            // A run whose receipt failed never starts, so it leaves none. Whatever else took the name stays.
            let leftover = !published ? temp : replacing == nil ? name : nil
            if let leftover, Self.isEntry(leftover, in: directory, theFileAt: file.raw) {
                unlinkat(directory, leftover, 0)
            }
            throw error
        }
    }

    private static func write(_ data: Data, to file: Int32, at start: Int) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = pwrite(file, bytes.baseAddress! + offset, bytes.count - offset, off_t(start + offset))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw unavailable }
                offset += count
            }
        }
    }

    // MARK: - All receipts

    /// The most bytes one scan reads: twice the retention cap, plus one file. `begin` counts what a new receipt will
    /// grow to, but not what others still being written will.
    var maxScanBytes: Int { 2 * policy.maxTotalBytes + policy.maxReceiptBytes }

    /// Every receipt, oldest first, or an error: never a part of them. A damaged one is dated by its file.
    func scan(in directory: Int32) throws -> [Stored] {
        let files = try names(in: directory).compactMap(Self.id).map {
            (id: $0, info: try DeletionFS.info(directory, Self.name($0)))
        }
        // Refused before anything is read. Files that `open` rejects unread cost nothing.
        var total = 0
        for (_, info) in files where Self.isPrivateFile(info) && info.st_size <= policy.maxReceiptBytes {
            total += Int(info.st_size)
            guard total <= maxScanBytes else {
                throw WholeError(
                    .cleanReceiptStorageUnavailable, "The stored receipts are too large to read together.",
                    hint: "Nothing was removed. A receipt can still be opened by its id.")
            }
        }
        var found: [Stored] = []
        for (id, info) in files {
            // Decoding leaves autoreleased copies, which would otherwise pile up until the scan ends.
            try autoreleasepool {
                if let (file, opened) = try? open(id, in: directory, writing: false) {
                    // Only the bytes counted above are read.
                    guard FileIdentity(opened) == FileIdentity(info) else { throw Self.unavailable }
                    if let loaded = try? read(id, file, opened) {
                        found.append(Stored(loaded))
                        return
                    }
                }
                found.append(
                    Stored(
                        id: id, identity: FileIdentity(info),
                        startedAt: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)),
                        hasAvailable: false, mayHaveIntent: true, isCorrupt: true))
            }
        }
        return found.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    /// Every name in the folder. Stops with an error at the first one past `maxDirectoryEntries`.
    private func names(in directory: Int32) throws -> [String] {
        // Its own directory offset, unlike a `dup`.
        let scan = openat(directory, ".", DeletionFS.directoryFlags)
        guard scan >= 0 else { throw Self.unavailable }
        guard let stream = fdopendir(scan) else {
            close(scan)
            throw Self.unavailable
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let item = readdir(stream) else {
                guard errno == 0 else { throw Self.unavailable }
                return names
            }
            let name = withUnsafeBytes(of: item.pointee.d_name) { bytes in
                String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8)
            }
            if name == "." || name == ".." { continue }
            guard let name, names.count < Self.maxDirectoryEntries else { throw Self.unavailable }
            names.append(name)
        }
    }

    /// Removes only the very file that was looked at, and only a private regular one.
    func remove(_ stored: Stored, in directory: Int32) -> Bool {
        var info = stat()
        guard fstatat(directory, Self.name(stored.id), &info, AT_SYMLINK_NOFOLLOW) == 0, Self.isPrivateFile(info),
            FileIdentity(info) == stored.identity
        else { return false }
        return unlinkat(directory, Self.name(stored.id), 0) == 0
    }

    /// What a crash left of a write. Only with the exclusive lock, so none is still being written.
    func removeTemporaryFiles(in directory: Int32) throws {
        for name in try names(in: directory) where name.hasPrefix(Self.tempPrefix) {
            let id = String(name.dropFirst(Self.tempPrefix.count))
            var info = stat()
            guard UUID(uuidString: id)?.uuidString.lowercased() == id,
                fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, Self.isPrivateFile(info)
            else { continue }
            unlinkat(directory, name, 0)
        }
    }

    func syncFolder(_ directory: Int32) throws { try sync(directory) }

    func isExpired(_ startedAt: Date, now: Date) -> Bool { now.timeIntervalSince(startedAt) >= policy.lifetime }
}

extension CleanReceiptStorage.Stored {
    init(_ loaded: CleanReceiptStorage.Loaded) {
        self.init(
            id: loaded.document.id, identity: loaded.identity, startedAt: loaded.document.startedAt,
            hasAvailable: loaded.document.hasAvailable, mayHaveIntent: loaded.document.mayHaveIntent,
            summary: loaded.document.summary)
    }
}
