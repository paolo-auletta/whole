import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct ProtectedRootsAccessProbeTests {
    private static let home = "/h"
    private static let roots = ProtectedRootsAccessProbe.standardRoots(home: home)
    private static let mail = home + "/Library/Mail"
    private static let messages = home + "/Library/Messages"
    private static let safari = home + "/Library/Safari"

    /// Fake `open`: a result per path (`-ENOENT` for any other), an fd ≥ 3 for success, with a mode for `fstat`.
    /// Records every path opened, and checks every open is the probe's: no listing, no following a link.
    private final class FakeCalls: Sendable {
        let opened = Mutex<[String]>([])
        let closed = Mutex<[Int32]>([])
        let results: [String: (open: Int32, mode: mode_t?)]

        init(_ results: [String: (open: Int32, mode: mode_t?)]) { self.results = results }

        var calls: ProtectedRootsAccessProbe.Calls {
            .init(
                open: { [self] path, flags in
                    #expect(flags & O_NOFOLLOW_ANY != 0 && flags & O_NONBLOCK != 0 && flags & O_DIRECTORY != 0)
                    #expect(flags & O_ACCMODE == O_RDONLY)
                    opened.withLock { $0.append(path) }
                    return results[path]?.open ?? -ENOENT
                },
                fstatMode: { [self] fd in results.values.first { $0.open == fd }?.mode },
                close: { [self] fd in closed.withLock { $0.append(fd) } })
        }
    }

    /// Every standard root answers `open`: a `-errno`, or a folder (each its own fd from 3).
    private static func all(_ open: Int32) -> [String: (open: Int32, mode: mode_t?)] {
        let results = roots.enumerated().map { ($1.path, (open < 0 ? open : 3 + Int32($0), S_IFDIR)) }
        return Dictionary(uniqueKeysWithValues: results)
    }

    private func check(_ results: [String: (open: Int32, mode: mode_t?)]) async -> FullDiskAccessReport {
        await ProtectedRootsAccessProbe(roots: Self.roots, calls: FakeCalls(results).calls).check()
    }

    @Test func everyRootReadableIsGranted() async {
        let report = await check(Self.all(3))
        #expect(report.fullDiskAccess == .granted)
        #expect(report.roots.count == Self.roots.count)
        #expect(report.roots.allSatisfy { $0.access == .readable })
        #expect(report.roots.map(\.name) == Self.roots.map(\.name))
        #expect(report.roots.map(\.path) == Self.roots.map(\.path))
    }

    @Test func everyRootRefusedIsDenied() async {
        let report = await check(Self.all(-EPERM))
        #expect(report.fullDiskAccess == .denied)
        #expect(report.roots.allSatisfy { $0.access == .denied })
    }

    @Test func aMixIsPartial() async {
        var results = Self.all(3)
        results[Self.mail] = (-EPERM, nil)
        results[Self.messages] = (-EPERM, nil)
        let report = await check(results)
        #expect(report.fullDiskAccess == .partial)
        #expect(report.roots.filter { $0.access == .denied }.map(\.name) == ["Mail", "Messages"])
        #expect(report.roots.filter { $0.access == .readable }.count == Self.roots.count - 2)
    }

    @Test func nothingDecisiveIsUnknown() async {
        #expect(await check(Self.all(-EACCES)).fullDiskAccess == .unknown)
        let none = await check([:])  // Nothing exists.
        #expect(none == FullDiskAccessReport(fullDiskAccess: .unknown, roots: []))
        let empty = await ProtectedRootsAccessProbe(roots: [], calls: FakeCalls([:]).calls).check()
        #expect(empty == FullDiskAccessReport(fullDiskAccess: .unknown, roots: []))
    }

    /// A root that doesn't exist is left out; one that answers anything but a folder or `EPERM` is listed as unknown.
    /// Neither counts toward the overall answer.
    @Test func undecidedRootsDontCount() async {
        let report = await check([
            Self.mail: (-EPERM, nil), Self.messages: (-ELOOP, nil), Self.safari: (4, S_IFREG),
            Self.home + "/.Trash": (-EACCES, nil), Self.home + "/Library/Application Support/MobileSync": (5, nil),
        ])
        #expect(report.fullDiskAccess == .denied)
        #expect(report.roots.map(\.name) == ["Mail", "Messages", "Safari", "Device Backups", "Trash"])
        #expect(report.roots.map(\.access) == [.denied, .unknown, .unknown, .unknown, .unknown])
        var granted = Self.all(3)
        granted[Self.mail] = (-ENOENT, nil)
        granted[Self.messages] = (-ENOTDIR, nil)
        let withoutMail = await check(granted)
        #expect(withoutMail.fullDiskAccess == .granted)
        #expect(!withoutMail.roots.contains { $0.name == "Mail" })
        #expect(withoutMail.roots.first { $0.name == "Messages" }?.access == .unknown)
    }

    /// A symlink anywhere in a root's path fails its open (`O_NOFOLLOW_ANY`): a redirected `Library` or
    /// `Application Support` never sends the probe outside its list, and never counts as readable. Real folders in a
    /// temporary home, with the live calls.
    @Test func neverFollowsASymlinkedParent() async throws {
        let temp = TempDir()
        let home = Self.realPath(temp.path)  // `/tmp` is itself a symlink.
        let fm = FileManager.default
        let elsewhere = home + "/elsewhere"
        try fm.createDirectory(atPath: elsewhere + "/MobileSync", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/Mail", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/Library/Application Support", withDestinationPath: elsewhere)

        let report = await ProtectedRootsAccessProbe(home: home).check()
        let byName = Dictionary(uniqueKeysWithValues: report.roots.map { ($0.name, $0.access) })
        #expect(byName["Mail"] == .readable)
        #expect(byName["Device Backups"] == .unknown)  // ELOOP: not opened, doesn't count.
        #expect(report.fullDiskAccess == .granted)
    }

    private typealias Mount = ProtectedRootsAccessProbe.Mount

    /// A home folder on a network or removable volume is neither resolved nor opened: nothing is probed.
    @Test func neverTouchesAHomeOnAProtectedVolume() async {
        for home in ["/Network/Servers/nas/Users/u", "/Volumes/External/Users/u", "/Users/u"] {
            let opened = Mutex<[String]>([])
            let calls = ProtectedRootsAccessProbe.Calls(
                open: { path, _ in
                    opened.withLock { $0.append(path) }
                    return -EPERM
                },
                fstatMode: { _ in nil }, close: { _ in },
                mounts: {
                    [
                        Mount(path: "/", isProtected: false),
                        Mount(path: "/Network/Servers/nas", isProtected: true),  // SMB
                        Mount(path: "/Volumes/External", isProtected: true),
                        Mount(path: "/Users/u", isProtected: true),  // A network home mounted in place.
                    ]
                })
            let report = await ProtectedRootsAccessProbe(home: home, calls: calls).check()
            #expect(report.roots.isEmpty, "\(home)")
            #expect(report.fullDiskAccess == .unknown)
            #expect(opened.withLock { $0 }.isEmpty)
        }
    }

    /// A root that's itself on a protected volume (one mounted below the home) is skipped; the others are probed.
    @Test func skipsARootOnAProtectedVolume() async {
        let opened = Mutex<[String]>([])
        let calls = ProtectedRootsAccessProbe.Calls(
            open: { path, _ in
                opened.withLock { $0.append(path) }
                return -EPERM
            },
            fstatMode: { _ in nil }, close: { _ in },
            mounts: { [Mount(path: "/", isProtected: false), Mount(path: "/h/Library/Mail", isProtected: true)] })
        let report = await ProtectedRootsAccessProbe(home: "/h", calls: calls).check()
        #expect(!opened.withLock { $0 }.contains("/h/Library/Mail"))
        #expect(!report.roots.contains { $0.name == "Mail" })
        #expect(report.fullDiskAccess == .denied)
    }

    /// A path at or below any protected mount is protected, by whole folder names, compared ignoring case and the
    /// data volume's `/System/Volumes/Data` spelling, whichever spelling the mount or the path uses.
    @Test func matchesAProtectedMountInAnySpelling() {
        let mounts = [
            Mount(path: "/", isProtected: false), Mount(path: "/Volumes/X", isProtected: true),
            Mount(path: "/System/Volumes/Data", isProtected: false),
            Mount(path: "/Users/u/Library/mail", isProtected: true),
            Mount(path: "/System/Volumes/Data/Users/u/Library/Messages", isProtected: true),
            Mount(path: "/Volumes/X/local", isProtected: false),  // Local, inside a protected one: still protected.
        ]
        #expect(Mount.isProtected("/Volumes/X/Users/u", in: mounts))
        #expect(Mount.isProtected("/volumes/x", in: mounts))
        #expect(Mount.isProtected("/Volumes/X/local/u", in: mounts))
        #expect(!Mount.isProtected("/Volumes/XY/u", in: mounts))
        #expect(Mount.isProtected("/Users/u/Library/Mail", in: mounts))
        #expect(Mount.isProtected("/System/Volumes/Data/Users/u/Library/Mail", in: mounts))
        #expect(Mount.isProtected("/Users/u/Library/Messages", in: mounts))
        #expect(!Mount.isProtected("/Users/u/Library/Safari", in: mounts))
        #expect(!Mount.isProtected("/System/Volumes/Data/Users/u", in: mounts))
    }

    /// The probe skips the open for a root on a protected mount spelled another way.
    @Test func skipsARootOnAProtectedMountSpelledAnotherWay() async {
        let opened = Mutex<[String]>([])
        let calls = ProtectedRootsAccessProbe.Calls(
            open: { path, _ in
                opened.withLock { $0.append(path) }
                return -EPERM
            },
            fstatMode: { _ in nil }, close: { _ in },
            mounts: {
                [
                    Mount(path: "/", isProtected: false),
                    Mount(path: "/System/Volumes/Data/h/library/MAIL", isProtected: true),
                ]
            })
        let report = await ProtectedRootsAccessProbe(home: "/h", calls: calls).check()
        #expect(!opened.withLock { $0 }.contains("/h/Library/Mail"))
        #expect(report.roots.count == ProtectedRootsAccessProbe.standardRootFolders.count - 1)
    }

    /// A home in another spelling (repeated slashes, `.`) is matched and opened in its normal one; a `..` is never
    /// opened.
    @Test func normalizesTheHomeBeforeMatchingAndOpening() async {
        let opened = Mutex<[String]>([])
        let calls = ProtectedRootsAccessProbe.Calls(
            open: { path, _ in
                opened.withLock { $0.append(path) }
                return -EPERM
            },
            fstatMode: { _ in nil }, close: { _ in },
            mounts: { [Mount(path: "/", isProtected: false), Mount(path: "/Volumes/TeamDrive", isProtected: true)] })
        for home in [
            "/Volumes//TeamDrive/Users/alex", "/Volumes/./TeamDrive/Users/alex", "/Users/../Volumes/TeamDrive/u",
        ] {
            let report = await ProtectedRootsAccessProbe(home: home, calls: calls).check()
            #expect(report.roots.isEmpty, "\(home)")
        }
        #expect(opened.withLock { $0 }.isEmpty)

        _ = await ProtectedRootsAccessProbe(home: "/Users//u/./", calls: calls).check()
        #expect(opened.withLock { $0 }.allSatisfy { $0.hasPrefix("/Users/u/") && !$0.contains("//") })
        #expect(ProtectedRootsAccessProbe.normalized("relative/path") == nil)

        // A component starting with a combining mark: the slash before it and the mark are one `Character`.
        let mark = "\u{0301}TeamDrive"
        let marked = ProtectedRootsAccessProbe.Calls(
            open: { path, _ in
                opened.withLock { $0.append(path) }
                return -EPERM
            },
            fstatMode: { _ in nil }, close: { _ in },
            mounts: { [Mount(path: "/", isProtected: false), Mount(path: "/Volumes/" + mark, isProtected: true)] })
        opened.withLock { $0 = [] }
        let report = await ProtectedRootsAccessProbe(home: "/Volumes//" + mark + "/alex", calls: marked).check()
        #expect(report.roots.isEmpty)
        #expect(opened.withLock { $0 }.isEmpty)
        #expect(ProtectedRootsAccessProbe.normalized("/Volumes//" + mark + "/a") == "/Volumes/" + mark + "/a")
        #expect(ProtectedRootsAccessProbe.normalized("/") == "/")
    }

    /// No mount table, no way to tell a network volume: nothing is opened and the answer is `unknown`.
    @Test func probesNothingWithoutAMountTable() async {
        let opened = Mutex<[String]>([])
        let calls = ProtectedRootsAccessProbe.Calls(
            open: { path, _ in
                opened.withLock { $0.append(path) }
                return -EPERM
            },
            fstatMode: { _ in nil }, close: { _ in }, mounts: { [] })
        for probe in [
            ProtectedRootsAccessProbe(home: "/h", calls: calls),
            ProtectedRootsAccessProbe(roots: ProtectedRootsAccessProbe.standardRoots(home: "/h"), calls: calls),
        ] {
            let report = await probe.check()
            #expect(report.fullDiskAccess == .unknown)
            #expect(report.roots.isEmpty)
        }
        #expect(opened.withLock { $0 }.isEmpty)
    }

    /// The live mount table has the root volume, local, and the boot home isn't on a protected volume.
    @Test func liveMountTableHasALocalRoot() {
        let table = Mount.table()
        #expect(table.contains { $0.path == "/" && !$0.isProtected })
    }

    /// The home is never resolved: a home reached through a symlink (`/tmp` is `/private/tmp`; a home linked to a
    /// network share) fails every open without the link being followed, so nothing counts.
    @Test func neverResolvesASymlinkedHome() async throws {
        let temp = TempDir()
        try FileManager.default.createDirectory(atPath: temp.path + "/Library/Mail", withIntermediateDirectories: true)
        let report = await ProtectedRootsAccessProbe(home: temp.path).check()
        #expect(report.roots.first { $0.name == "Mail" }?.access == .unknown)
        #expect(report.fullDiskAccess == .unknown)
    }

    static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Every fd the probe opens is closed, and nothing is read from it.
    @Test func everyOpenIsClosed() async {
        let fake = FakeCalls(Self.all(3))
        _ = await ProtectedRootsAccessProbe(roots: Self.roots, calls: fake.calls).check()
        #expect(fake.closed.withLock { $0 }.sorted() == (0..<Int32(Self.roots.count)).map { $0 + 3 })
    }

    /// The probe opens the standard roots and nothing else: never a folder that makes macOS ask the user, never one
    /// that stays denied even with Full Disk Access, never anything below a root.
    @Test func neverOpensAFolderThatPrompts() async {
        let fake = FakeCalls(Self.all(-EPERM))
        _ = await ProtectedRootsAccessProbe(roots: Self.roots, calls: fake.calls).check()
        let opened = fake.opened.withLock { $0 }
        #expect(opened == Self.roots.map(\.path))
        let prompting = [
            "Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage",
            "Library/Containers", "Library/Group Containers", "Library/Daemon Containers",
            "Library/Application Support/FileProvider", "Library/Application Support/AddressBook",
            "Library/Calendars", "Library/Reminders", "Library/HomeKit", "Pictures",
        ]
        let notDecisive = [
            "Library/Biome", "Library/Trial", "Library/Assistant", "Library/Application Support/com.apple.TCC",
        ]
        for folder in prompting + notDecisive {
            let path = Self.home + "/" + folder
            #expect(!opened.contains { $0 == path || $0.hasPrefix(path + "/") }, "\(folder)")
        }
        #expect(!opened.contains { $0.lowercased().contains(".photoslibrary") || $0.hasPrefix("/Volumes") })
    }

    @Test func standardRootsAreProtectedRoots() {
        for root in ProtectedRootsAccessProbe.standardRootFolders {
            #expect(ProtectedRoots.homeFolders.contains(root.folder), "\(root.folder)")
        }
        #expect(Set(ProtectedRootsAccessProbe.standardRootFolders.map(\.name)).count == Self.roots.count)
        #expect(ProtectedRootsAccessProbe.standardRoots(home: "/h/").map(\.path) == Self.roots.map(\.path))
    }

    @Test func concurrentChecksShareOneProbe() async {
        let opens = Mutex(0)
        // A sticky gate: once released it stays open, so a late caller that starts a second probe can't hang.
        let released = Mutex(false)
        let probe = ProtectedRootsAccessProbe(
            roots: [.init(name: "Mail", path: "/x")],
            calls: .init(
                open: { _, _ in
                    opens.withLock { $0 += 1 }
                    while !released.withLock({ $0 }) { usleep(1000) }  // Hold until every caller has queued.
                    return -EPERM
                },
                fstatMode: { _ in nil }, close: { _ in }))
        async let first = probe.check()
        async let second = probe.check()
        async let third = probe.check()
        // Release only once all three callers are waiting on the probe in flight.
        let joined = ContinuousClock.now + .seconds(5)
        while probe.waiterCount < 3, ContinuousClock.now < joined { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(probe.waiterCount == 3)
        released.withLock { $0 = true }
        let results = await [first, second, third].map(\.fullDiskAccess)
        #expect(results == [.denied, .denied, .denied])
        #expect(opens.withLock { $0 } == 1)
        // The next check probes again: a new grant shows without a restart.
        _ = await probe.check()
        #expect(opens.withLock { $0 } == 2)
    }

    @Test func unknownAccessValueDecodesAsUnknown() throws {
        let value = try WholeJSON.makeDecoder().decode([RootAccess].self, from: Data(#"["denied","sometimes"]"#.utf8))
        #expect(value == [.denied, .unknown])
    }
}

@Suite struct StatusServiceTests {
    @Test func cpuIsNullBeforeTheFirstSample() async throws {
        let reply = await fakeStatusService().respond(to: "status", params: .null)
        guard case .data(let data) = reply else {
            Issue.record("expected data")
            return
        }
        let text = String(decoding: try WholeJSON.makeEncoder().encode(data), as: UTF8.self)
        let cpu = try #require(jsonObject(text)?["cpu"] as? [String: Any])
        #expect(Set(cpu.keys) == ["usagePercent", "sampledAt"])
        #expect(cpu["usagePercent"] is NSNull)
        #expect(cpu["sampledAt"] is NSNull)
        let app = try #require(jsonObject(text)?["app"] as? [String: Any])
        #expect(app["launchAtLogin"] as? String == "disabled")
        #expect(app["menuBarActivity"] as? [String: String] == ["position": "right", "show": "iconAndValue"])
        let old = try WholeJSON.makeDecoder().decode(
            StatusSnapshot.App.self,
            from: Data(#"{"flavor":"debug","version":"0.1.0","launchAtLogin":"disabled"}"#.utf8))
        #expect(old.menuBarActivity == nil)
        #expect(old.availableUpdate == nil)
        var updated = old
        updated.availableUpdate = "0.2.0"
        let roundTrip = try JSONDecoder().decode(StatusSnapshot.App.self, from: JSONEncoder().encode(updated))
        #expect(roundTrip.availableUpdate == "0.2.0")
        let newer = try WholeJSON.makeDecoder().decode(
            StatusSnapshot.App.self,
            from: Data(
                #"{"flavor":"release","version":"9.0.0","menuBarActivity":{"position":"center","show":"iconOnly"}}"#
                    .utf8))
        #expect(newer.version == "9.0.0")
        #expect(newer.menuBarActivity == nil)
        let sampling = try #require(jsonObject(text)?["sampling"] as? [String: Any])
        #expect(Set(sampling.keys) == ["state", "intervalSeconds", "reasons", "samples"])
        #expect(sampling["state"] as? String == "running")
        #expect(sampling["intervalSeconds"] as? Double == 3)
        #expect(sampling["samples"] as? Int == 0)
        // The fake probe's one root, refused: its name, path and access, nothing below it.
        let permissions = try #require(jsonObject(text)?["permissions"] as? [String: Any])
        #expect(permissions["fullDiskAccess"] as? String == "denied")
        let roots = try #require(permissions["protectedRoots"] as? [[String: Any]])
        #expect(roots.count == 1)
        #expect(roots.first?["name"] as? String == "Mail")
        #expect(roots.first?["path"] as? String == "/nonexistent/Library/Mail")
        #expect(roots.first?["access"] as? String == "denied")
        #expect(roots.first.map { Set($0.keys) } == ["name", "path", "access"])
    }

    @Test func aPartialGrantIsReportedWithEachRoot() async throws {
        let probe = ProtectedRootsAccessProbe(
            roots: [.init(name: "Mail", path: "/h/Library/Mail"), .init(name: "Safari", path: "/h/Library/Safari")],
            calls: .init(
                open: { path, _ in path.hasSuffix("Mail") ? -EPERM : 3 }, fstatMode: { _ in S_IFDIR },
                close: { _ in }))
        let service = StatusService(
            flavor: .debug, cpu: CPUSampleBox(), stats: fakeStatsSampler(), probe: probe,
            loginItem: FakeLoginItem(state: .disabled))
        let snapshot = await service.snapshot()
        #expect(snapshot.permissions.fullDiskAccess == .partial)
        #expect(
            snapshot.permissions.protectedRoots == [
                .init(name: "Mail", path: "/h/Library/Mail", access: .denied),
                .init(name: "Safari", path: "/h/Library/Safari", access: .readable),
            ])
        // An app that predates the roots omits them.
        let old = try WholeJSON.makeDecoder().decode(
            StatusSnapshot.Permissions.self, from: Data(#"{"fullDiskAccess":"denied"}"#.utf8))
        #expect(old.protectedRoots == nil && old.fullDiskAccess == .denied)
    }

    @Test func usageIsRoundedToOneDecimal() {
        let cpu = StatusSnapshot.CPU(CPUSample(sampledAt: Date(), load: 0.12349))
        #expect(cpu.usagePercent == 12.3)
    }

    @Test func unknownFullDiskAccessValueDecodesAsUnknown() throws {
        let value = try WholeJSON.makeDecoder().decode(
            [FullDiskAccess].self, from: Data(#"["granted","partial","sometimes"]"#.utf8))
        #expect(value == [.granted, .partial, .unknown])
    }

    @Test func otherMethodsAreUnsupported() async {
        guard case .failure(let error) = await fakeStatusService().respond(to: "clean", params: .null) else {
            Issue.record("expected an error")
            return
        }
        #expect(error.code == .unsupportedMethod)
    }
}
