import Darwin
import Foundation

/// When an object was created. With the inode it tells a replacement from the object that was kept.
struct CleanCreation: Sendable, Equatable {
    var seconds: Int64
    var nanoseconds: Int64

    init(seconds: Int64, nanoseconds: Int64) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    init(_ info: stat) {
        self.init(seconds: Int64(info.st_birthtimespec.tv_sec), nanoseconds: Int64(info.st_birthtimespec.tv_nsec))
    }
}

/// What was seen of one object now, to compare with what was kept.
struct CleanKeptProbe: Sendable {
    var path: String
    var device: Int32
    var inode: UInt64
    var kind: DeletionItem.Kind?
    var created: CleanCreation?

    init(path: String, _ info: stat) {
        self.path = path
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & S_IFMT == S_IFDIR ? .directory : info.st_mode & S_IFMT == S_IFREG ? .file : nil
        created = CleanCreation(info)
    }

    init(_ candidate: CleanCandidate) {
        path = candidate.path
        device = candidate.device
        inode = candidate.inode
        kind = candidate.kind
        created = candidate.created
    }
}

extension CleanDismissal {
    /// A private path's keyed digest, as a session keeps it: it can confirm a path but never give it.
    struct Digest: Sendable, Equatable {
        let rule: String
        let identity: CleanSessionObjectIdentity
        let matcher: CleanSessionDismissalMatcher

        func matches(_ path: String) -> Bool {
            matcher.matches(
                .init(
                    rule: rule, path: path, device: identity.device, inode: identity.inode, kind: identity.kind,
                    createdSeconds: identity.createdSeconds, createdNanoseconds: identity.createdNanoseconds))
        }

        static func == (a: Self, b: Self) -> Bool { a.rule == b.rule && a.identity == b.identity }
    }

    /// The same object, whatever its path. What wasn't recorded or can't be read never frees it. The device only counts
    /// without a creation time: a volume's number can change at each start of the Mac.
    private func isObject(_ probe: CleanKeptProbe) -> Bool {
        guard inode == probe.inode else { return false }
        if let kind, let other = probe.kind, kind != other { return false }
        guard let created, let other = probe.created else { return device == probe.device }
        return created == other
    }

    /// Whether the kept object is this one, at the path it was kept at: what replaced or moved it is shown again.
    func isItem(_ probe: CleanKeptProbe) -> Bool {
        guard isObject(probe) else { return false }
        if let path { return DeletionPolicy.key(path) == DeletionPolicy.key(probe.path) }
        return digest?.matches(probe.path) ?? true
    }

    /// Whether the kept object is this one, found inside something else. Its path doesn't matter: removing what
    /// contains it would remove it, wherever it was moved to.
    func isInside(_ probe: CleanKeptProbe) -> Bool { isObject(probe) }
}

/// What the user chose to keep, for the chokepoint's walks. It never depends on which rule matched the object.
struct CleanKept: Sendable, Equatable {
    private var byInode: [UInt64: [CleanDismissal]]

    init(_ dismissals: [CleanDismissal] = []) { byInode = Dictionary(grouping: dismissals, by: \.inode) }

    var isEmpty: Bool { byInode.isEmpty }

    func isItem(_ probe: CleanKeptProbe) -> Bool { byInode[probe.inode]?.contains { $0.isItem(probe) } ?? false }

    /// Another name of a kept file, through a hard link, is kept too.
    func isItem(_ info: stat, _ path: String) -> Bool {
        let probe = CleanKeptProbe(path: path, info)
        return isItem(probe) || (probe.kind == .file && info.st_nlink > 1 && isInside(info, path))
    }

    func isInside(_ info: stat, _ path: String) -> Bool {
        guard let found = byInode[info.st_ino] else { return false }
        let probe = CleanKeptProbe(path: path, info)
        return found.contains { $0.isInside(probe) }
    }
}
