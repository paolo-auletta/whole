import Darwin
import Foundation
import Testing

@testable import WholeKit

/// In-memory snapshots only: nothing here touches the file system.
struct NestedContentsDigestTests {
    typealias Digest = NestedContentsDigest

    static func entry(
        _ path: String, _ kind: Digest.Kind = .file, root: String = "/fake/Folder", device: Int32 = 1,
        inode: UInt64 = 2, size: UInt64 = 3, seconds: Int64 = 4, nanoseconds: Int64 = 5
    ) -> Digest.Entry {
        .init(
            snapshot: .init(
                path: root + "/" + path, device: device, inode: inode, modifiedSeconds: seconds,
                modifiedNanoseconds: nanoseconds),
            kind: kind, size: size)
    }

    static func digest(_ entries: [Digest.Entry]?, root: String = "/fake/Folder", limit: Int = 100) throws -> Digest {
        try Digest(root: root, entries: entries, limit: limit)
    }

    /// The expected value was computed outside Swift from the documented layout. If it changes, raise the version.
    @Test func encodingOfVersion1IsFixed() throws {
        let digest = try Self.digest([
            Self.entry("a/\u{e9}.txt", device: 16_777_220, inode: 11, size: 5, seconds: -3, nanoseconds: 999_999_999),
            Self.entry("a-b", .symlink, device: 16_777_220, inode: 12, size: 7, seconds: 1_700_000_001, nanoseconds: 0),
            Self.entry(
                "a", .directory, device: 16_777_220, inode: 10, size: 96, seconds: 1_700_000_000, nanoseconds: 1),
        ])
        #expect(digest.version == 1)
        #expect(digest.sha256 == "4e6a9ad8e720e7556021fd3fc2cd18345a180f6e0eef11c87246b04254777844")
        #expect(try JSONDecoder().decode(Digest.self, from: JSONEncoder().encode(digest)) == digest)
    }

    @Test func orderAndLocationDontMatter() throws {
        let names: [(String, Digest.Kind)] = [("d", .directory), ("d/x", .file), ("d!", .file), ("e", .symlink)]
        let expected = try Self.digest(names.map { Self.entry($0.0, $0.1) })
        #expect(try Self.digest(names.reversed().map { Self.entry($0.0, $0.1) }) == expected)
        let trash = "/fake/.Trash/Folder Whole"
        #expect(try Self.digest(names.map { Self.entry($0.0, $0.1, root: trash) }, root: trash) == expected)
    }

    @Test func everyFieldCounts() throws {
        let variants = [
            Self.entry("x"), Self.entry("y"), Self.entry("x", .directory), Self.entry("x", .symlink),
            Self.entry("x", device: 9), Self.entry("x", inode: 9), Self.entry("x", size: 9),
            Self.entry("x", seconds: 9), Self.entry("x", nanoseconds: 9),
        ]
        var digests = Set(try variants.map { try Self.digest([$0]).sha256 })
        digests.insert(try Self.digest([]).sha256)
        digests.insert(try Self.digest([Self.entry("x"), Self.entry("y")]).sha256)
        #expect(digests.count == variants.count + 2)
    }

    @Test func caseAndUnicodeSpellingsAreDifferentNames() throws {
        let names = ["caf\u{e9}", "cafe\u{301}", "CAF\u{c9}", "Caf\u{e9}"]
        #expect(Set(try names.map { try Self.digest([Self.entry($0)]).sha256 }).count == names.count)

        // Together they are separate entries, in an order that doesn't depend on the input.
        let entries = names.enumerated().map { Self.entry($1, inode: UInt64($0)) }
        #expect(try Self.digest(entries) == Self.digest(entries.reversed()))

        // A folder spelled differently isn't the entry's folder, nor the root.
        #expect(throws: Digest.Failure.incomplete) {
            try Self.digest([Self.entry("caf\u{e9}", .directory), Self.entry("cafe\u{301}/x")])
        }
        #expect(throws: Digest.Failure.malformed) {
            try Self.digest([Self.entry("x", root: "/fake/cafe\u{301}")], root: "/fake/caf\u{e9}")
        }
    }

    @Test func partialSnapshotsAreRejected() throws {
        #expect(throws: Digest.Failure.incomplete) { try Self.digest(nil) }
        #expect(throws: Digest.Failure.incomplete) { try Self.digest([Self.entry("missing/x")]) }
        #expect(throws: Digest.Failure.incomplete) { try Self.digest([Self.entry("d", .symlink), Self.entry("d/x")]) }
    }

    @Test func limitIsInclusive() throws {
        let entries = ["a", "b", "c"].map { Self.entry($0) }
        _ = try Self.digest(entries, limit: 3)
        #expect(throws: Digest.Failure.tooLarge) { try Self.digest(entries, limit: 2) }
    }

    @Test func defaultLimitIsThePlanners() throws {
        let cap = CleanPlanLimits().itemSnapshot
        let entries = (0...cap).map { Self.entry("\($0)") }
        _ = try Digest(root: "/fake/Folder", entries: Array(entries.dropLast()))
        #expect(throws: Digest.Failure.tooLarge) { try Digest(root: "/fake/Folder", entries: entries) }
    }

    @Test(arguments: ["", ".", "..", "/x", "x/", "d//x", "d/../x", "d/./x", "x\0y"])
    func unplainPathsAreRejected(_ path: String) {
        #expect(throws: Digest.Failure.malformed) {
            try Self.digest([Self.entry("d", .directory), Self.entry(path)])
        }
    }

    @Test func pathsOutsideOrTwiceAreRejected() {
        #expect(throws: Digest.Failure.malformed) { try Self.digest([Self.entry("x", root: "/fake/Folder2")]) }
        #expect(throws: Digest.Failure.malformed) { try Self.digest([Self.entry("x"), Self.entry("x", inode: 9)]) }
    }

    @Test func entryFromOneStat() throws {
        var info = stat()
        info.st_dev = 1
        info.st_ino = 2
        info.st_size = 3
        info.st_mtimespec = timespec(tv_sec: 4, tv_nsec: 5)
        for (mode, kind) in [(S_IFREG, Digest.Kind.file), (S_IFDIR, .directory), (S_IFLNK, .symlink)] {
            info.st_mode = mode | 0o600
            let entry = try #require(Digest.Entry(path: "/fake/Folder/x", info: info))
            #expect(try Self.digest([entry]) == Self.digest([Self.entry("x", kind)]))
        }
        info.st_mode = S_IFIFO | 0o600
        #expect(Digest.Entry(path: "/fake/Folder/x", info: info) == nil)
        info.st_mode = S_IFREG
        info.st_size = -1
        #expect(Digest.Entry(path: "/fake/Folder/x", info: info) == nil)
    }
}
