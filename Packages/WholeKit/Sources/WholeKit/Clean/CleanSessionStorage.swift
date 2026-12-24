import Darwin
import Foundation
import Synchronization

/// Low-level POSIX storage for cleanup sessions under `Library/Application Support/<flavor>/CleanSessions`.
///
/// Every call runs on `CleanSessionStore`'s owned serial queue. Uses no-follow directory walks, `0700` directory and
/// `0600` regular-file verification, advisory `flock` locking, atomic `O_EXCL` temp + `fsync` + `renameat` + dir
/// `fsync` writes, bounded reads, and a per-flavor `0600` random key for path digests.
final class CleanSessionStorage: Sendable {
    struct StoredSession<Document: Sendable>: Sendable {
        let id: String
        let filename: String
        let byteSize: Int
        let document: Document
        /// The file this was read from. Replacing or pruning it requires the same, unchanged file.
        let identity: FileIdentity
    }

    typealias LoadedSession = StoredSession<CleanSessionDocument>

    /// What a scan keeps of each session, so it never holds more than one whole document at a time.
    struct ScannedDocument: Sendable {
        private let kept: CleanSessionSummary
        var createdAt: Date { kept.createdAt }
        var updatedAt: Date { kept.updatedAt }

        init(_ document: CleanSessionDocument) { kept = document.summary() }

        func summary() -> CleanSessionSummary { kept }
    }

    typealias ScannedSession = StoredSession<ScannedDocument>

    struct FileIdentity: Sendable, Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modified: [Int]
        let changed: [Int]

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }

        func sameObject(_ other: Self) -> Bool { device == other.device && inode == other.inode }
    }

    struct ScanResult: Sendable {
        let valid: [ScannedSession]
        let corruptIDs: [String]
    }

    static let maxDirectoryEntries = 4096
    static let sessionFilePrefix = "session-"
    static let sessionFileSuffix = ".json"
    static let keyFilename = "identity.key"
    static let lockFilename = "lock"
    static let tempPrefix = ".tmp-"
    static let downloadsLabel = "Old Downloads item"
    static let protectedLabel = "Protected item"

    private let home: String?
    let privacy: CleanPrivacy?
    let policy: CleanSessionRetentionPolicy
    private let parts: [String]
    private let sync: @Sendable (Int32) throws -> Void
    private let syncedDirectories = Mutex(false)
    private let lockTimeout: Duration

    init(
        home: String? = userHomeDirectory(),
        flavor: Flavor = .release,
        policy: CleanSessionRetentionPolicy = .init(),
        lockTimeout: Duration = .seconds(2),
        sync: @escaping @Sendable (Int32) throws -> Void = { try DeletionFS.sync($0) }
    ) {
        self.home = home
        privacy = home.map(CleanPrivacy.init)
        self.policy = policy
        parts = ["Library", "Application Support", flavor.supportDirectoryName, "CleanSessions"]
        self.lockTimeout = lockTimeout
        self.sync = sync
    }

    // MARK: - Session ID & filename validation

    static func generateSessionID() -> String {
        var bytes = [UInt8](repeating: 0, count: 6)
        arc4random_buf(&bytes, bytes.count)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func isValidSessionID(_ id: String) -> Bool {
        let utf8 = id.utf8
        guard utf8.count >= 8, utf8.count <= 16 else { return false }
        return utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func validateSessionID(_ id: String) throws(WholeError) {
        guard isValidSessionID(id) else {
            throw WholeError(.cleanSessionInvalidID, "Invalid cleaning session id.")
        }
    }

    static func filename(for id: String) -> String {
        sessionFilePrefix + id + sessionFileSuffix
    }

    static func parseSessionID(fromFilename name: String) -> String? {
        guard name.hasPrefix(sessionFilePrefix), name.hasSuffix(sessionFileSuffix) else { return nil }
        let start = name.index(name.startIndex, offsetBy: sessionFilePrefix.count)
        let end = name.index(name.endIndex, offsetBy: -sessionFileSuffix.count)
        guard start < end else { return nil }
        let id = String(name[start..<end])
        return isValidSessionID(id) ? id : nil
    }

    // MARK: - Directory & locking

    private func openDirectory(create: Bool) throws(WholeError) -> DeletionFD? {
        guard let home else {
            throw WholeError(.cleanSessionStorageUnavailable, "Home directory is unavailable.")
        }
        let needsChainSync = create && syncedDirectories.withLock { !$0 }
        let homeFD: DeletionFD
        do {
            homeFD = try DeletionFS.home(home)
        } catch {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't open the home directory safely.")
        }
        var current = homeFD
        var chain: [DeletionFD] = needsChainSync ? [current] : []
        for (index, name) in parts.enumerated() {
            var created = false
            if create {
                if mkdirat(current.raw, name, 0o700) == 0 {
                    created = true
                } else if errno != EEXIST {
                    throw WholeError(.cleanSessionStorageUnavailable, "Couldn't create the session storage folder.")
                }
            }
            let raw = openat(current.raw, name, DeletionFS.directoryFlags)
            if raw < 0 && errno == ENOENT && !create { return nil }
            guard raw >= 0 else {
                throw WholeError(.cleanSessionStorageUnavailable, "Couldn't open the session storage folder safely.")
            }
            let next: DeletionFD
            do {
                next = try DeletionFD(raw)
            } catch {
                throw WholeError(.cleanSessionStorageUnavailable, "Couldn't open the session storage folder safely.")
            }
            var info = stat()
            guard fstat(next.raw, &info) == 0,
                info.st_mode & S_IFMT == S_IFDIR,
                info.st_uid == getuid(),
                index != parts.count - 1 || info.st_mode & 0o777 == 0o700
            else {
                throw WholeError(.cleanSessionStorageUnavailable, "The session storage folder has unsafe permissions.")
            }
            if created && !needsChainSync {
                try performSync(current.raw)
            }
            current = next
            if needsChainSync { chain.append(next) }
        }
        if needsChainSync {
            for fd in chain { try performSync(fd.raw) }
            syncedDirectories.withLock { $0 = true }
        }
        return current
    }

    private func openSafeRegularFile(_ dirFD: Int32, _ name: String, create: Bool) throws(WholeError) -> DeletionFD? {
        let flags = O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var created = false
        var raw: Int32
        if create {
            raw = openat(dirFD, name, O_RDWR | O_CREAT | O_EXCL | flags, 0o600)
            if raw >= 0 {
                created = true
            } else if errno == EEXIST {
                raw = openat(dirFD, name, O_RDWR | flags)
            }
        } else {
            raw = openat(dirFD, name, O_RDONLY | flags)
        }
        if raw < 0 && errno == ENOENT && !create { return nil }
        guard raw >= 0 else {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't open a session storage file safely.")
        }
        let fd: DeletionFD
        do {
            fd = try DeletionFD(raw)
        } catch {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't open a session storage file safely.")
        }
        var info = stat()
        guard fstat(fd.raw, &info) == 0, isSafeRegularStat(info) else {
            throw WholeError(.cleanSessionStorageUnavailable, "A session storage file has unsafe type or permissions.")
        }
        if created { try performSync(dirFD) }
        return fd
    }

    /// Waits at most `lockTimeout`, shared or exclusive. Nil when nothing was ever stored and `create` is false.
    func locked<T>(exclusive: Bool, create: Bool, _ body: (DeletionFD) throws -> T) throws -> T? {
        let deadline = ContinuousClock.now + lockTimeout
        guard let directory = try openDirectory(create: create) else { return nil }
        while true {
            guard let lock = try openLock(directory.raw, create: create) else { return nil }
            try acquire(lock.raw, exclusive ? LOCK_EX : LOCK_SH, until: deadline)
            defer { flock(lock.raw, LOCK_UN) }
            // A lock file replaced while this waited would no longer exclude anyone.
            if isEntry(Self.lockFilename, in: directory.raw, theFileAt: lock.raw) { return try body(directory) }
            guard ContinuousClock.now < deadline else { throw Self.busyError }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private func openLock(_ dirFD: Int32, create: Bool) throws(WholeError) -> DeletionFD? {
        if let lock = try openSafeRegularFile(dirFD, Self.lockFilename, create: create) { return lock }
        // Sessions without their lock are never shown as "none". The lock may also have appeared just now.
        guard try boundedDirectoryNames(dirFD).contains(where: { Self.parseSessionID(fromFilename: $0) != nil })
        else { return nil }
        if let lock = try openSafeRegularFile(dirFD, Self.lockFilename, create: false) { return lock }
        throw WholeError(.cleanSessionStorageUnavailable, "The session storage lock is missing.")
    }

    private func acquire(_ fd: Int32, _ operation: Int32, until deadline: ContinuousClock.Instant) throws(WholeError) {
        while flock(fd, operation | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                throw WholeError(.cleanSessionStorageUnavailable, "Couldn't lock session storage.")
            }
            guard ContinuousClock.now < deadline else { throw Self.busyError }
            if code == EWOULDBLOCK { Thread.sleep(forTimeInterval: 0.01) }
        }
    }

    private static var busyError: WholeError { WholeError(.timeout, "Session storage is busy.") }

    // MARK: - Keyed identity management

    func loadOrCreateIdentityKey(in dirFD: Int32) throws(WholeError) -> Data {
        if let existing = try loadIdentityKeyIfPresent(in: dirFD) {
            return existing
        }
        let key = CleanSessionIdentityKey.generate()
        try writeAtomic(
            data: key, to: Self.keyFilename, in: dirFD, limit: CleanSessionIdentityKey.keyByteCount, replacing: nil)
        return key
    }

    func loadIdentityKeyIfPresent(in dirFD: Int32) throws(WholeError) -> Data? {
        guard let fd = try openSafeRegularFile(dirFD, Self.keyFilename, create: false) else { return nil }
        let data = try readBounded(fd.raw, limit: CleanSessionIdentityKey.keyByteCount)
        guard data.count == CleanSessionIdentityKey.keyByteCount else {
            throw WholeError(.cleanSessionStorageUnavailable, "The session identity key is corrupt.")
        }
        return data
    }

    /// A stored digest names the key that made it, so a lost and regenerated key is an error, never "not dismissed".
    static func storedDigest(path: String, key: Data) -> String {
        keyID(key) + ":" + CleanSessionIdentityKey.digest(foldedPath: DeletionPolicy.key(path), keyBytes: key)
    }

    /// The plain digest, or nil when another key made it.
    static func digest(fromStored stored: String, key: Data) -> String? {
        let prefix = keyID(key) + ":"
        return stored.hasPrefix(prefix) ? String(stored.dropFirst(prefix.count)) : nil
    }

    /// One-way, and never equal to a path's digest: paths start with a slash.
    private static func keyID(_ key: Data) -> String {
        String(CleanSessionIdentityKey.digest(foldedPath: "identity-key-id", keyBytes: key).prefix(16))
    }

    // MARK: - Redaction

    /// Applied on every write and read, whatever the caller or the file said: a private item keeps no path, only a
    /// fixed label, and no app name.
    func redacted(_ document: CleanSessionDocument) -> CleanSessionDocument {
        var document = document
        document.candidates = document.candidates.map { candidate in
            var candidate = candidate
            redact(&candidate.identity, &candidate.label)
            if candidate.identity.pathRedacted { candidate.reasonApp = nil }
            return candidate
        }
        document.dismissals = document.dismissals.map { dismissal in
            var dismissal = dismissal
            redact(&dismissal.identity, &dismissal.label)
            return dismissal
        }
        let candidates = Dictionary(
            document.candidates.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
        for index in document.skips.indices {
            let skip = document.skips[index]
            if let candidate = candidates[skip.itemID], candidate.rule == skip.rule {
                guard candidate.identity.pathRedacted else { continue }
                document.skips[index].label = candidate.label
            } else {
                // Only Review rules can match private items. Without its candidate, assume it was one.
                guard skip.tier != .safe else { continue }
                document.skips[index].label = Self.fixedLabel(skip.label)
            }
            document.skips[index].reasonApp = nil
        }
        return document
    }

    private func redact(_ identity: inout CleanSessionStoredIdentity, _ label: inout String) {
        if let path = identity.path {
            guard identity.pathRedacted || isPrivate(path) else { return }
            let downloads = home.map { DeletionPolicy.key($0 + "/Downloads/") }
            label =
                downloads.map(DeletionPolicy.key(path).hasPrefix) ?? false ? Self.downloadsLabel : Self.protectedLabel
        } else {
            label = Self.fixedLabel(label)
        }
        identity.path = nil
        identity.pathRedacted = true
    }

    /// Anything but a plain absolute path is private: `..` could lead below a protected root.
    private func isPrivate(_ path: String) -> Bool {
        guard (try? DeletionPolicy.components(path)) != nil else { return true }
        return privacy?.isPrivate(path) ?? true
    }

    private static func fixedLabel(_ label: String) -> String {
        label == downloadsLabel ? downloadsLabel : protectedLabel
    }

    // MARK: - Session file reads & writes

    func readSession(id: String, in dirFD: Int32) throws(WholeError) -> LoadedSession {
        try Self.validateSessionID(id)
        let name = Self.filename(for: id)
        let raw = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if raw < 0 {
            if errno == ENOENT {
                throw WholeError(.cleanSessionNotFound, "There's no cleaning session with id \(id).")
            }
            throw Self.corruptError(id: id)
        }
        let fd: DeletionFD
        do {
            fd = try DeletionFD(raw)
        } catch {
            throw Self.corruptError(id: id)
        }
        var info = stat()
        guard fstat(fd.raw, &info) == 0, isSafeRegularStat(info),
            info.st_size >= 0, info.st_size <= Int64(policy.maxSessionFileBytes)
        else {
            throw Self.corruptError(id: id)
        }
        let data: Data
        do {
            data = try readBounded(fd.raw, limit: policy.maxSessionFileBytes)
        } catch {
            throw Self.corruptError(id: id)
        }
        var after = stat()
        let identity = FileIdentity(info)
        guard fstat(fd.raw, &after) == 0, FileIdentity(after) == identity, data.count == Int(info.st_size) else {
            throw Self.corruptError(id: id)
        }
        let doc: CleanSessionDocument
        do {
            doc = try WholeJSON.makeDecoder().decode(CleanSessionDocument.self, from: data)
        } catch {
            throw Self.corruptError(id: id)
        }
        guard doc.schemaVersion == CleanSessionDocument.currentSchemaVersion, doc.id == id,
            Set(doc.candidates.map(\.itemID)).count == doc.candidates.count,
            Set(doc.dismissals.map(\.itemID)).count == doc.dismissals.count,
            doc.omitted?.isValid ?? true
        else {
            throw Self.corruptError(id: id)
        }
        return LoadedSession(
            id: id, filename: name, byteSize: data.count, document: redacted(doc), identity: identity)
    }

    /// An expired session that isn't pruned yet is already gone, for reads and changes alike.
    func readActiveSession(
        id: String, in dirFD: Int32, now: Date, liveSessionIDs: Set<String>
    ) throws(WholeError) -> LoadedSession {
        let session = try readSession(id: id, in: dirFD)
        guard liveSessionIDs.contains(id) || !isExpired(session, now: now) else {
            throw WholeError(.cleanSessionNotFound, "Cleaning session \(id) has expired.")
        }
        return session
    }

    func isExpired(_ session: LoadedSession, now: Date) -> Bool {
        isExpired(updatedAt: session.document.updatedAt, now: now)
    }

    func isExpired(_ session: ScannedSession, now: Date) -> Bool {
        isExpired(updatedAt: session.document.updatedAt, now: now)
    }

    private func isExpired(updatedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(updatedAt) >= policy.inactivityLifetime
    }

    /// An id no file uses, whatever that file is.
    func unusedSessionID(in dirFD: Int32) throws(WholeError) -> String {
        for _ in 0..<16 {
            let id = Self.generateSessionID()
            var info = stat()
            if fstatat(dirFD, Self.filename(for: id), &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT { return id }
        }
        throw WholeError(.cleanSessionStorageUnavailable, "Couldn't create a cleaning session id.")
    }

    /// Replaces exactly the file `replacing` was read from, or creates one where none exists.
    func writeSession(
        _ document: CleanSessionDocument, in dirFD: Int32, replacing: LoadedSession?
    ) throws(WholeError) {
        try Self.validateSessionID(document.id)
        let data: Data
        do {
            data = try WholeJSON.makeEncoder().encode(redacted(document))
        } catch {
            throw WholeError(.internal, "Couldn't encode cleaning session \(document.id).")
        }
        let name = Self.filename(for: document.id)
        try writeAtomic(
            data: data, to: name, in: dirFD, limit: policy.maxSessionFileBytes, replacing: replacing?.identity)
    }

    /// Every session, or an error: a partial inventory is never returned. Damaged files are listed by id.
    func scanSessions(in dirFD: Int32) throws(WholeError) -> ScanResult {
        let ids = try boundedDirectoryNames(dirFD).compactMap { Self.parseSessionID(fromFilename: $0) }
        try checkScanBudget(ids, in: dirFD)
        var valid: [ScannedSession] = []
        var corrupt: [String] = []
        for id in ids {
            // Decoding leaves autoreleased copies, which would otherwise pile up until the whole scan ends.
            let session = autoreleasepool { () -> ScannedSession? in
                guard let loaded = try? readSession(id: id, in: dirFD) else { return nil }
                return ScannedSession(
                    id: loaded.id, filename: loaded.filename, byteSize: loaded.byteSize,
                    document: ScannedDocument(loaded.document), identity: loaded.identity)
            }
            if let session {
                valid.append(session)
            } else {
                corrupt.append(id)
            }
        }
        corrupt.sort()
        return ScanResult(valid: valid, corruptIDs: corrupt)
    }

    /// The most bytes one scan reads: twice the retention cap, plus one file. A normal write can pass the cap by one
    /// file before its prune. Keeping items doesn't prune, and can at most about double what is stored.
    var maxScanBytes: Int { 2 * policy.maxTotalBytes + policy.maxSessionFileBytes }

    /// Refuses before anything is read. Files `readSession` rejects unread cost nothing.
    private func checkScanBudget(_ ids: [String], in dirFD: Int32) throws(WholeError) {
        var total: Int64 = 0
        for id in ids {
            var info = stat()
            guard fstatat(dirFD, Self.filename(for: id), &info, AT_SYMLINK_NOFOLLOW) == 0,
                isSafeRegularStat(info), info.st_size <= Int64(policy.maxSessionFileBytes)
            else { continue }
            total += info.st_size
            guard total <= Int64(maxScanBytes) else {
                throw WholeError(
                    .cleanSessionStorageUnavailable, "The stored cleaning sessions are too large to read together.",
                    hint: "Nothing was removed. A session can still be opened by its id.")
            }
        }
    }

    // MARK: - Retention & pruning

    /// `liveSessionIDs` is asked after the scan, and again right before each removal.
    func prune(
        in dirFD: Int32, now: Date, liveSessionIDs: () -> Set<String>
    ) throws(WholeError) -> CleanSessionPruneReport {
        let scan = try scanSessions(in: dirFD)
        try removeStaleTemporaryFiles(in: dirFD)
        let live = liveSessionIDs()
        var pinned: [ScannedSession] = []
        var evictable: [ScannedSession] = []
        for session in scan.valid {
            if live.contains(session.id) {
                pinned.append(session)
            } else {
                evictable.append(session)
            }
        }

        var toRemove: [ScannedSession] = []
        var remaining: [ScannedSession] = []
        for session in evictable {
            if isExpired(session, now: now) {
                toRemove.append(session)
            } else {
                remaining.append(session)
            }
        }

        // Least recently active first.
        remaining.sort {
            if $0.document.updatedAt != $1.document.updatedAt {
                return $0.document.updatedAt < $1.document.updatedAt
            }
            if $0.document.createdAt != $1.document.createdAt {
                return $0.document.createdAt < $1.document.createdAt
            }
            return $0.id < $1.id
        }

        var kept = remaining
        var totalBytes = pinned.reduce(0) { $0 + $1.byteSize } + kept.reduce(0) { $0 + $1.byteSize }
        while !kept.isEmpty && (pinned.count + kept.count > policy.maxSessions || totalBytes > policy.maxTotalBytes) {
            let evicted = kept.removeFirst()
            totalBytes -= evicted.byteSize
            toRemove.append(evicted)
        }

        var removedIDs: [String] = []
        for session in toRemove
        where !liveSessionIDs().contains(session.id) && removeUnchanged(session, in: dirFD) {
            removedIDs.append(session.id)
        }
        if !removedIDs.isEmpty {
            try performSync(dirFD)
        }
        return CleanSessionPruneReport(
            removedIDs: removedIDs.sorted(),
            pinnedLiveIDs: pinned.map(\.id).sorted())
    }

    /// Removes only the very file the retention decision was read from. A replaced or changed one stays.
    func removeUnchanged<Document>(_ session: StoredSession<Document>, in dirFD: Int32) -> Bool {
        var info = stat()
        guard fstatat(dirFD, session.filename, &info, AT_SYMLINK_NOFOLLOW) == 0,
            isSafeRegularStat(info), FileIdentity(info) == session.identity
        else { return false }
        return unlinkat(dirFD, session.filename, 0) == 0
    }

    /// Temporary files a crash left behind. Only called with the exclusive lock, so none is still being written.
    private func removeStaleTemporaryFiles(in dirFD: Int32) throws(WholeError) {
        for name in try boundedDirectoryNames(dirFD) where name.hasPrefix(Self.tempPrefix) {
            let suffix = String(name.dropFirst(Self.tempPrefix.count))
            var info = stat()
            guard UUID(uuidString: suffix)?.uuidString.lowercased() == suffix,
                fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0, isSafeRegularStat(info)
            else { continue }
            unlinkat(dirFD, name, 0)
        }
    }

    // MARK: - Low-level helpers

    private func writeAtomic(
        data: Data, to name: String, in dirFD: Int32, limit: Int, replacing: FileIdentity?
    ) throws(WholeError) {
        guard data.count <= limit else {
            throw WholeError(.replyTooLarge, "The cleaning session exceeds the maximum storage size.")
        }
        let tempName = Self.tempPrefix + UUID().uuidString.lowercased()
        let raw = openat(dirFD, tempName, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        let temp: DeletionFD
        do {
            temp = try DeletionFD(raw)
        } catch {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't create a temporary session file.")
        }
        var renamed = false
        defer {
            if !renamed, isEntry(tempName, in: dirFD, theFileAt: temp.raw) { unlinkat(dirFD, tempName, 0) }
        }
        try writeAll(data, to: temp.raw)
        try performSync(temp.raw)

        // Both names are checked after the slow part, right before the rename.
        guard isEntry(tempName, in: dirFD, theFileAt: temp.raw) else {
            throw WholeError(.cleanSessionStorageUnavailable, "The temporary session file changed.")
        }
        if let replacing {
            var info = stat()
            guard fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0, isSafeRegularStat(info),
                FileIdentity(info) == replacing
            else {
                throw WholeError(
                    .cleanSessionStorageUnavailable, "Refusing to overwrite a changed session storage file.")
            }
            renamed = renameat(dirFD, tempName, dirFD, name) == 0
        } else {
            renamed = renameatx_np(dirFD, tempName, dirFD, name, UInt32(RENAME_EXCL)) == 0
        }
        guard renamed, isEntry(name, in: dirFD, theFileAt: temp.raw) else {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't replace the session file atomically.")
        }
        do {
            try performSync(dirFD)
        } catch {
            // Reported as not made, so a new file must not stay. A replaced one can't be put back.
            if replacing == nil, isEntry(name, in: dirFD, theFileAt: temp.raw) { unlinkat(dirFD, name, 0) }
            throw error
        }
    }

    /// Whether `name` is still this open file, and a private regular one.
    private func isEntry(_ name: String, in dirFD: Int32, theFileAt fd: Int32) -> Bool {
        var opened = stat()
        var named = stat()
        return fstat(fd, &opened) == 0 && fstatat(dirFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0
            && isSafeRegularStat(named) && FileIdentity(opened).sameObject(FileIdentity(named))
    }

    private func writeAll(_ data: Data, to fd: Int32) throws(WholeError) {
        let succeeded = data.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard succeeded else {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't write session data.")
        }
    }

    private func readBounded(_ fd: Int32, limit: Int) throws(WholeError) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        guard lseek(fd, 0, SEEK_SET) == 0 else {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't seek session file.")
        }
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, result.count + count <= limit else {
                throw WholeError(.cleanSessionStorageUnavailable, "Session file is oversized or unreadable.")
            }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }

    /// Every name in the folder, or an error when there are more than `maxDirectoryEntries`.
    private func boundedDirectoryNames(_ dirFD: Int32) throws(WholeError) -> [String] {
        let scan = openat(dirFD, ".", DeletionFS.directoryFlags)
        guard scan >= 0 else {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't scan the session storage folder.")
        }
        let copy = dup(scan)
        close(scan)
        guard copy >= 0 else {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't scan the session storage folder.")
        }
        guard let stream = fdopendir(copy) else {
            close(copy)
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't scan the session storage folder.")
        }
        defer { closedir(stream) }
        var names: [String] = []
        var entries = 0
        while true {
            errno = 0
            guard let item = readdir(stream) else {
                guard errno == 0 else {
                    throw WholeError(.cleanSessionStorageUnavailable, "Couldn't read the session storage folder.")
                }
                return names
            }
            let validName = withUnsafeBytes(of: item.pointee.d_name) { bytes in
                String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8)
            }
            if validName == "." || validName == ".." { continue }
            entries += 1
            guard entries <= Self.maxDirectoryEntries else {
                throw WholeError(
                    .cleanSessionStorageUnavailable, "The session storage folder has too many files to read safely.")
            }
            // Whole only writes ASCII names, so any other is not a session.
            if let name = validName { names.append(name) }
        }
    }

    private func performSync(_ fd: Int32) throws(WholeError) {
        do {
            try sync(fd)
        } catch {
            throw WholeError(.cleanSessionStorageUnavailable, "Couldn't sync session storage to disk.")
        }
    }

    private func isSafeRegularStat(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG
            && info.st_uid == getuid()
            && info.st_nlink == 1
            && info.st_mode & 0o777 == 0o600
    }

    static func corruptError(id: String) -> WholeError {
        WholeError(
            .cleanSessionCorrupt, "Cleaning session \(id) is unreadable or corrupt.",
            hint: "Start a new session or remove the damaged session file.")
    }
}
