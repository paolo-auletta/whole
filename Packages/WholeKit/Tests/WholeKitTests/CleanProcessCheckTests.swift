import Darwin
import Foundation
import Synchronization
import Testing

@testable import WholeKit

@Suite struct CleanProcessCheckTests {
    typealias Check = CleanProcessCheck

    private func sources(link: Check.Link = .absent, probe: Int32 = 0) -> Check.Sources {
        Check.Sources(
            apps: { .init([]) }, processes: { .init([]) }, resolve: { _ in .missing }, fileIdentity: { _ in .missing },
            readlink: { _ in link },
            probe: { _ in probe }, hostname: { "test-host" }, protected: { $0.hasPrefix("/protected/") })
    }

    @Test func previewSharesShortLivedEvidenceButRechecksStayLive() async {
        let calls = Mutex(0)
        let now = Mutex(ContinuousClock.now)
        var live = sources()
        live.clock = { now.withLock { $0 } }
        live.processes = {
            let count = calls.withLock {
                $0 += 1; return $0
            }
            if count == 1 { return nil }
            if count == 2 { return .init([]) }
            return .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "test", path: "/bin/test", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        let preview = live.forPlanning()
        let target = Check.Target(executable: "test")
        #expect(calls.withLock { $0 } == 0)
        for _ in 0..<2 {
            guard case .unknown = await Check(target: target, sources: preview).check() else {
                Issue.record("Missing evidence must block every candidate")
                return
            }
        }
        #expect(calls.withLock { $0 } == 1)
        now.withLock { $0 += .seconds(2) }
        for _ in 0..<2 {
            #expect(await Check(target: target, sources: preview).check() == .notRunning)
        }
        #expect(calls.withLock { $0 } == 2)
        #expect(await Check(target: target, sources: live).check() == .running)
        #expect(await Check(target: target, sources: live.forPlanning()).check() == .running)
        #expect(calls.withLock { $0 } == 4)
    }

    @Test func emptyAndConclusiveEvidence() async {
        #expect(await Check(target: .init(), sources: sources()).check() == .unknown("incomplete process evidence"))
        #expect(await Check(target: .init(bundleID: "test"), sources: sources()).check() == .notRunning)
        #expect(await Check(target: .init(executable: "/bin/test"), sources: sources()).check() == .notRunning)
    }

    @Test(arguments: ["test", "/bin/test"])
    func executableMatches(_ executable: String) async {
        var source = sources()
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "test", path: "/bin/test", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        source.apps = { nil }
        #expect(
            await Check(target: .init(bundleID: "missing", executable: executable), sources: source).check() == .running
        )
    }

    @Test func stagedFolderUsesBothProcessSpellings() async {
        var source = sources()
        source.resolve = { $0 == "/stage" ? .path("/real/stage") : .missing }
        var target = Check.Target(within: "/stage")
        target.originalWithin = "/build"
        #expect(await Check(target: target, sources: source).check() == .notRunning)
        for path in ["/build/tool", "/stage/tool", "/real/stage/tool"] {
            source.processes = {
                .init([
                    ProcessReading(
                        pid: 42, uid: 0, name: "test", path: path, start: nil, footprintBytes: nil, cpuNanoseconds: nil)
                ])
            }
            #expect(await Check(target: target, sources: source).check() == .running)
        }
    }

    @Test func aFolderMatchesItsResolvedPathOrIsUnknown() async {
        var source = sources()
        let unknown = Check.Answer.unknown("incomplete process evidence")
        for folder in ["/build", "relative", "/protected/build"] {
            #expect(await Check(target: .init(within: folder), sources: source).check() == unknown)
        }
        source.resolve = { .path("/real" + $0) }
        #expect(await Check(target: .init(within: "/build"), sources: source).check() == .notRunning)
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "test", path: "/real/build/test", start: nil, footprintBytes: nil,
                    cpuNanoseconds: nil)
            ])
        }
        #expect(await Check(target: .init(within: "/build"), sources: source).check() == .running)
    }

    @Test(arguments: [false, true])
    func partialOrFailedEnumeration(_ partial: Bool) async {
        var source = sources()
        source.apps = { partial ? .init([], complete: false) : nil }
        #expect(
            await Check(target: .init(bundleID: "test"), sources: source).check()
                == .unknown("incomplete process evidence"))
        source.processes = { partial ? .init([], complete: false) : nil }
        #expect(
            await Check(target: .init(executable: "test"), sources: source).check()
                == .unknown("incomplete process evidence"))
    }

    @Test func positiveMatchWinsOverPartialEnumeration() async {
        var source = sources()
        source.apps = {
            .init(
                [RunningApp(pid: 42, bundleID: "test", bundlePath: nil, name: nil, policy: .regular)], complete: false)
        }
        #expect(await Check(target: .init(bundleID: "test"), sources: source).check() == .running)
    }

    @Test(arguments: [Int32(0), EPERM, ESRCH, EIO])
    func singletonPID(_ status: Int32) async {
        let check = Check(
            target: .init(singletonLock: "/fake/SingletonLock"),
            sources: sources(link: .target("test-host-42"), probe: status))
        #expect(
            await check.check() == (status == 0 || status == EPERM ? .running : .unknown("incomplete process evidence"))
        )
    }

    @Test(arguments: ["foreign-42", "nonsense", "test-host-0", "test-host--1", "test-host-999999999999"])
    func invalidLocks(_ text: String) async {
        #expect(
            await Check(target: .init(singletonLock: "/fake/SingletonLock"), sources: sources(link: .target(text)))
                .check()
                == .unknown("invalid or foreign SingletonLock"))
    }

    @Test func absentAndUnreadableLocks() async {
        #expect(
            await Check(target: .init(singletonLock: "/fake/SingletonLock"), sources: sources()).check() == .notRunning)
        #expect(
            await Check(target: .init(singletonLock: "/fake/SingletonLock"), sources: sources(link: .unreadable))
                .check()
                == .unknown("incomplete process evidence"))
    }

    @Test func noFollowReadlinkDoesNotOpenTarget() throws {
        let f = try DeletionFixture()
        let path = f.home + "/SingletonLock"
        if case .absent = Check.Sources.liveReadlink(path) {} else { Issue.record("expected absent") }
        try f.file(path)
        if case .unreadable = Check.Sources.liveReadlink(path) {} else { Issue.record("regular file accepted") }
        try f.fm.removeItem(atPath: path)
        #expect(symlink("test-host-42", path) == 0)
        if case .target("test-host-42") = Check.Sources.liveReadlink(path) {
        } else {
            Issue.record("expected link target")
        }
        #expect(!f.exists(f.home + "/test-host-42"))
    }

    @Test func lookupTimesOutAndLaterChecksStayBounded() async {
        var source = sources()
        source.apps = {
            Thread.sleep(forTimeInterval: 0.1); return .init([])
        }
        let check = Check(target: .init(bundleID: "test"), sources: source, timeout: .milliseconds(5))
        #expect(await check.check() == .unknown("lookup timed out or cancelled"))
        #expect(await check.check() == .unknown("lookup timed out or cancelled"))
    }

    @Test func injectedClockRejectsLateEvidence() async {
        let start = ContinuousClock.now
        let calls = Mutex(0)
        var source = sources()
        source.clock = {
            calls.withLock { n in
                n += 1; return start + .seconds(n == 1 ? 0 : 10)
            }
        }
        #expect(await Check(target: .init(bundleID: "test"), sources: source).check() == .unknown("lookup timed out"))
    }

    @Test func appsWithoutBundleIDsDoNotMakeEveryBundleCheckUnknown() async {
        var source = sources()
        source.apps = {
            .init([
                RunningApp(pid: 7, bundleID: nil, bundlePath: nil, name: "universalaccessd", policy: .prohibited),
                RunningApp(pid: 8, bundleID: "other", bundlePath: nil, name: nil, policy: .regular),
            ])
        }
        #expect(await Check(target: .init(bundleID: "test"), sources: source).check() == .notRunning)
        source.apps = { .init([RunningApp(pid: 9, bundleID: "test", bundlePath: nil, name: nil, policy: .regular)]) }
        #expect(await Check(target: .init(bundleID: "test"), sources: source).check() == .running)
    }
    @Test func executableAliasResolvesOncePerLookup() async {
        let calls = Mutex(0)
        var source = sources()
        source.resolve = { path in
            #expect(path == "/tmp/x")
            calls.withLock { $0 += 1 }
            return .path("/private/tmp/x")
        }
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "x", path: "/private/tmp/x", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        let checker = Check(target: .init(executable: "/tmp/x"), sources: source)
        #expect(await checker.check() == .running)
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func resolutionFailuresAndRawMatches() async {
        var source = sources()
        source.resolve = { _ in .unreadable }
        #expect(
            await Check(target: .init(executable: "/tmp/x"), sources: source).check()
                == .unknown("incomplete process evidence"))
        source.resolve = { _ in .missing }
        #expect(await Check(target: .init(executable: "/tmp/x"), sources: source).check() == .notRunning)
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "x", path: "/tmp/x", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(await Check(target: .init(executable: "/tmp/x"), sources: source).check() == .running)
        source.resolve = { _ in .unreadable }
        #expect(await Check(target: .init(executable: "/tmp/x"), sources: source).check() == .running)
        source.resolve = { _ in .path("/private/tmp/x") }
        #expect(await Check(target: .init(executable: "/tmp/x"), sources: source).check() == .running)
    }

    @Test(arguments: [Check.MissingProcess.exited, .zombie, .unknown])
    func missingIdentityClassification(_ classification: Check.MissingProcess) async {
        var source = sources()
        source.processes = {
            Check.Sources.enumerateProcesses(pids: { [42] }, identity: { _ in nil }, classify: { _ in classification })
        }
        let expected: Check.Answer
        if case .unknown = classification {
            expected = .unknown("incomplete process evidence")
        } else {
            expected = .notRunning
        }
        #expect(await Check(target: .init(executable: "x"), sources: source).check() == expected)
    }

    @Test func realpathDistinguishesMissingFromOtherFailures() throws {
        let f = try DeletionFixture()
        let path = f.home + "/alias"
        if case .missing = Check.Sources.liveRealpath(path) {} else { Issue.record("expected missing") }
        #expect(symlink("alias", path) == 0)
        if case .unreadable = Check.Sources.liveRealpath(path) {} else { Issue.record("expected ELOOP failure") }
        try f.fm.removeItem(atPath: path)
        try f.file(f.home + "/target")
        #expect(symlink("target", path) == 0)
        if case .path(let resolved) = Check.Sources.liveRealpath(path) {
            #expect(resolved == f.home + "/target")
        } else {
            Issue.record("expected resolved path")
        }
    }

    @Test(arguments: [false, true])
    func executableFileAliasesMatch(_ symbolic: Bool) async throws {
        let f = try DeletionFixture()
        let target = f.home + "/target"
        let alias = f.home + "/alias"
        try f.file(target)
        #expect((symbolic ? symlink(target, alias) : link(target, alias)) == 0)
        var source = sources()
        source.resolve = Check.Sources.liveRealpath
        source.fileIdentity = Check.Sources.liveFileIdentity
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "alias", path: alias, start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(await Check(target: .init(executable: target), sources: source).check() == .running)
    }

    @Test(arguments: ["name", "path", "neither"])
    func missingExecutableUsesBasename(_ match: String) async {
        var source = sources()
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: match == "name" ? "target" : "other",
                    path: match == "path" ? "/other/target" : "/other/binary", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/missing/target"), sources: source).check()
                == (match == "neither" ? .notRunning : .running))
    }

    @Test(arguments: [false, true])
    func unreadableExecutableStillChecksLiveLock(_ statFailure: Bool) async {
        var source = sources(link: .target("test-host-42"))
        source.resolve = { _ in statFailure ? .path("/fake/target") : .unreadable }
        source.fileIdentity = { _ in statFailure ? .unreadable : .missing }
        #expect(
            await Check(
                target: .init(executable: "/fake/target", singletonLock: "/fake/SingletonLock"),
                sources: source
            ).check() == .running)
    }

    @Test func targetStatFailureIsUnknownButProcessStatFailureIsIgnored() async {
        var source = sources()
        source.resolve = { _ in .path("/fake/target") }
        source.fileIdentity = { _ in .unreadable }
        #expect(
            await Check(target: .init(executable: "/fake/target"), sources: source).check()
                == .unknown("incomplete process evidence"))
        source.fileIdentity = { path in
            path == "/fake/target" ? .identity(.init(device: 1, inode: 2)) : .unreadable
        }
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "other", path: "/gone", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(await Check(target: .init(executable: "/fake/target"), sources: source).check() == .notRunning)
        source.fileIdentity = { _ in .identity(.init(device: 1, inode: 2)) }
        #expect(await Check(target: .init(executable: "/fake/target"), sources: source).check() == .running)
    }

    @Test func eachProcessPathIsIdentifiedOnce() async {
        var source = sources()
        source.resolve = { _ in .path("/fake/target") }
        let calls = Mutex(0)
        // A transient failure for the alias, then its real identity: one reading decides.
        source.fileIdentity = { path in
            if path == "/fake/target" { return .identity(.init(device: 1, inode: 2)) }
            return calls.withLock { calls in
                calls += 1
                return calls == 1 ? .unreadable : .identity(.init(device: 1, inode: 2))
            }
        }
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "target", path: "/link/target", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/fake/target"), sources: source).check()
                == .unknown("incomplete process evidence"))
        #expect(calls.withLock { $0 } == 1)
    }

    @Test(arguments: [false, true])
    func ownProcessWithUnreadablePathIsUnknownUnderAnyName(_ missing: Bool) async {
        var source = sources()
        source.resolve = { _ in .path("/fake/target") }
        source.fileIdentity = { path in
            path == "/fake/target" ? .identity(.init(device: 1, inode: 2)) : missing ? .missing : .unreadable
        }
        // A differently named hard link to the target whose folder lost search permission after launch.
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: getuid(), name: "alias", path: "/locked/alias", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        // A deleted binary under another name is ignored; an unreadable one of the user's own is not.
        #expect(
            await Check(target: .init(executable: "/fake/target"), sources: source).check()
                == (missing ? .notRunning : .unknown("incomplete process evidence")))
    }

    @Test(arguments: [true, false])
    func ownSameNamedOtherVersionIsUnknown(_ own: Bool) async {
        var source = sources()
        source.resolve = { _ in .path("/opt/tool/2.0/target") }
        source.fileIdentity = { path in
            .identity(.init(device: 1, inode: path == "/opt/tool/1.0/target" ? 3 : 2))
        }
        // An upgrade repointed the target's symlink; the old version keeps running.
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: own ? getuid() : getuid() &+ 1, name: "target", path: "/opt/tool/1.0/target",
                    start: nil, footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/fake/target"), sources: source).check()
                == (own ? .unknown("incomplete process evidence") : .notRunning))
    }

    // `proc_pidinfo` reports 15 bytes of a long name, `p_comm` 16.
    @Test(arguments: ["target", "a-very-long-tar", "a-very-long-targ", "a-very-long-target-name", "other"])
    func processWithoutAPathIsUnknownOnlyUnderTheTargetsName(_ name: String) async {
        var source = sources()
        source.resolve = { _ in .path("/fake/a-very-long-target-name") }
        source.fileIdentity = { _ in .identity(.init(device: 1, inode: 2)) }
        // A deleted binary: proc_pidpath fails, only the kernel's 16-byte short name remains.
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: getuid(), name: name, path: nil, start: nil, footprintBytes: nil,
                    cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/fake/a-very-long-target-name"), sources: source).check()
                == (name.hasPrefix("a-very-long-tar") ? .unknown("incomplete process evidence") : .notRunning))
    }

    @Test(arguments: [
        ("/u/.local/share/tool/versions/2.1.336", true, true), ("/u/.local/share/tool/versions/2.1.336", false, false),
        ("/u/elsewhere/2.1.336", true, false), (nil, true, true), (nil, false, false),
    ])
    func renamedAliasRepointedByAnUpdateIsUnknown(_ path: String?, _ own: Bool, _ unknown: Bool) async {
        var source = sources()
        // `bin/tool` now points at 2.1.337; the old version keeps running under its own version name.
        source.resolve = { _ in .path("/u/.local/share/tool/versions/2.1.337") }
        source.fileIdentity = { path in .identity(.init(device: 1, inode: path.hasSuffix("2.1.336") ? 3 : 2)) }
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: own ? getuid() : getuid() &+ 1, name: "2.1.336", path: path, start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/u/.local/bin/tool"), sources: source).check()
                == (unknown ? .unknown("incomplete process evidence") : .notRunning))
    }

    @Test func oldVersionUnderTheResolvedNameIsUnknown() async {
        var source = sources()
        // `bin/python3` moved from the 3.15.1 keg's `python3.15` to 3.15.2's; the old one keeps running.
        source.resolve = { _ in .path("/opt/Cellar/python/3.15.2/bin/python3.15") }
        source.fileIdentity = { path in .identity(.init(device: 1, inode: path.contains("3.15.1") ? 3 : 2)) }
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: getuid(), name: "python3.15", path: "/opt/Cellar/python/3.15.1/bin/python3.15",
                    start: nil, footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/opt/bin/python3"), sources: source).check()
                == .unknown("incomplete process evidence"))
    }

    @Test(arguments: [
        ("python3.14", "/opt/Cellar/python@3.14/3.14.9/bin/python3.14", true),
        (
            "Python", "/opt/Cellar/python@3.14/Frameworks/Python.framework/Resources/Python.app/Contents/MacOS/Python",
            true
        ),
        ("a-very-long-fam", nil, true),
        ("python2", "/usr/bin/python2", false),
    ])
    func familyPrefixesMatchAnyVersionAndLauncher(_ name: String, _ path: String?, _ running: Bool) async {
        var source = sources()
        let enumerations = Mutex(0)
        source.processes = {
            enumerations.withLock { $0 += 1 }
            return .init([
                ProcessReading(
                    pid: 42, uid: getuid(), name: name, path: path, start: nil, footprintBytes: nil,
                    cpuNanoseconds: nil)
            ])
        }
        // `bin/python3` now resolves to 3.15; a 3.14 interpreter or its framework launcher is still the family.
        source.resolve = { _ in .path("/opt/Cellar/python@3.15/3.15.2/bin/python3.15") }
        source.fileIdentity = { path in
            .identity(.init(device: 1, inode: path.contains("3.15") || path == "/opt/bin/python3" ? 2 : 3))
        }
        let target = Check.Target(
            executable: "/opt/bin/python3", family: ["python3", "Python", "a-very-long-family-name"])
        #expect(await Check(target: target, sources: source).check() == (running ? .running : .notRunning))
        #expect(enumerations.withLock { $0 } == 1)
        #expect(
            await Check(target: .init(family: [""]), sources: source).check()
                == .unknown("incomplete process evidence"))
    }

    @Test func relativePathWithASlashIsUnknown() async {
        var source = sources()
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: getuid(), name: "tool", path: "/opt/bin/tool", start: nil, footprintBytes: nil,
                    cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "bin/other"), sources: source).check()
                == .unknown("incomplete process evidence"))
    }

    @Test func liveProtectedCoversUserFoldersAndOtherVolumes() throws {
        let home = try #require(userHomeDirectory())
        for path in [
            "/Volumes/Disk/tool", home + "/Documents/dev/server", home + "/Library/Mobile Documents/x",
            home + "/documents/dev/server", "/volumes/disk/tool",
        ] {
            #expect(Check.Sources.liveProtected(path))
        }
        for path in ["/opt/homebrew/bin/tool", home + "/Library/Caches/tool", home + "/DocumentsOld/tool"] {
            #expect(!Check.Sources.liveProtected(path))
        }
    }

    @Test(arguments: ["server", "target"])
    func protectedPathsAreNeverTouched(_ name: String) async {
        var source = sources()
        let touched = Mutex<[String]>([])
        source.resolve = { path in
            touched.withLock { $0.append(path) }
            return .path(path)
        }
        source.fileIdentity = { path in
            touched.withLock { $0.append(path) }
            return .identity(.init(device: 1, inode: 2))
        }
        // A development server running from a protected folder, under another name or the target's.
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: getuid(), name: name, path: "/protected/Documents/\(name)", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/fake/target"), sources: source).check()
                == (name == "target" ? .unknown("incomplete process evidence") : .notRunning))
        #expect(
            await Check(target: .init(executable: "/protected/Documents/tool"), sources: source).check()
                == .unknown("incomplete process evidence"))
        #expect(touched.withLock { $0 }.allSatisfy { !$0.hasPrefix("/protected/") })
    }

    @Test(arguments: [Check.FileIdentityResult.unreadable, .missing])
    func sameNamedProcessWithUnidentifiablePathIsUnknown(_ failure: Check.FileIdentityResult) async {
        var source = sources()
        source.resolve = { _ in .path("/fake/target") }
        source.fileIdentity = { path in path == "/fake/target" ? .identity(.init(device: 1, inode: 2)) : failure }
        // A hard link to the target whose folder lost search permission after launch.
        source.processes = {
            .init([
                ProcessReading(
                    pid: 42, uid: 0, name: "target", path: "/locked/target", start: nil,
                    footprintBytes: nil, cpuNanoseconds: nil)
            ])
        }
        #expect(
            await Check(target: .init(executable: "/fake/target"), sources: source).check()
                == .unknown("incomplete process evidence"))
    }

}
