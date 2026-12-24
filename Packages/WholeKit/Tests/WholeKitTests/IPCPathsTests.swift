import Darwin
import Foundation
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct IPCPathsTests {
    @Test func prototypeAppAndEmbeddedToolShareAnIdentity() {
        #expect(Flavor.isPrototype("dev.whole.app.debug.astratools"))
        #expect(Flavor.isPrototype("dev.whole.cli.debug.astratools"))
        #expect(!Flavor.isPrototype("dev.whole.app.debug"))
        #expect(!Flavor.isPrototype("dev.whole.cli.debug"))
        #expect(!Flavor.isPrototype("dev.whole.cli"))
        #expect(!Flavor.isPrototype(nil))
    }

    @Test func flavorsMapToTheirOwnDirectories() {
        #expect(IPCPaths(supportDirectory: "/s", flavor: .debug).socket == "/s/WholeDev/ipc.sock")
        #expect(IPCPaths(supportDirectory: "/s", flavor: .release).lock == "/s/Whole/app.lock")
        #expect(Flavor(cliBundleIdentifier: "dev.whole.cli.debug") == .debug)
        #expect(Flavor(appBundleIdentifier: "dev.whole.app") == .release)
        #expect(Flavor(cliBundleIdentifier: "dev.whole.app") == nil)
        #expect(Flavor(cliBundleIdentifier: nil) == nil)
    }

    /// `<home>/Library/Application Support/<name>`: the socket path is the home's UTF-8 bytes plus 53 for the prototype
    /// and 46 for `WholeDev`, against Darwin's 103 usable bytes.
    private func support(home: String, _ name: String = IPCPaths.prototypeDirectoryName) -> IPCPaths {
        IPCPaths(directory: home + "/Library/Application Support/" + name)
    }

    /// A home of exactly `bytes` UTF-8 bytes: `/Users/`, then as many copies of `unit` as fit, then ASCII padding.
    private func fakeHome(bytes: Int, unit: String = "a") -> String {
        let count = (bytes - 7) / unit.utf8.count
        let home = "/Users/" + String(repeating: unit, count: count)
        return home + String(repeating: "a", count: bytes - home.utf8.count)
    }

    @Test func prototypeUsesTheShortSocketOnlyWhereIPCSockOverflows() {
        #expect(POSIXSocket.maxPathBytes == 104)
        for unit in ["a", "\u{E9}", "\u{20AC}", "\u{1F600}"] {
            for bytes in [8, 20, 50] {
                let paths = support(home: fakeHome(bytes: bytes, unit: unit))
                #expect(paths.socket == paths.directory + "/ipc.sock", "\(unit) \(bytes)")
                #expect(POSIXSocket.address(for: paths.socket) != nil, "\(unit) \(bytes)")
            }
            for bytes in 51...57 {
                let paths = support(home: fakeHome(bytes: bytes, unit: unit))
                #expect(paths.socket == paths.directory + "/s", "\(unit) \(bytes)")
                #expect(paths.socket.utf8.count == bytes + 46, "\(unit) \(bytes)")
                #expect(POSIXSocket.address(for: paths.socket) != nil, "\(unit) \(bytes)")
            }
            for bytes in [58, 59, 80] {
                let paths = support(home: fakeHome(bytes: bytes, unit: unit))
                #expect(paths.socket == paths.directory + "/ipc.sock", "\(unit) \(bytes)")
                #expect(POSIXSocket.address(for: paths.socket) == nil, "\(unit) \(bytes)")
            }
        }
        // The home is counted in bytes, not characters: 29 characters but 51 bytes.
        let multibyte = fakeHome(bytes: 51, unit: "\u{E9}")
        #expect(multibyte.count == 29 && multibyte.utf8.count == 51)
        #expect(support(home: multibyte).socket.hasSuffix("/WholeAstraTools/s"))
    }

    @Test func onlyThePrototypeSocketMovesAndNothingElseDoes() {
        for bytes in [50, 51, 57, 58] {
            let home = fakeHome(bytes: bytes, unit: "\u{E9}")
            let prototype = support(home: home)
            #expect(prototype.directory == home + "/Library/Application Support/WholeAstraTools")
            #expect(prototype.lock == prototype.directory + "/app.lock")
            #expect(prototype.diskScan == prototype.directory + "/disk-scan.bin")
            for name in ["WholeDev", "Whole", "WholeAstraToolsX", "XWholeAstraTools"] {
                let other = support(home: home, name)
                #expect(other.socket == other.directory + "/ipc.sock", "\(name) \(bytes)")
            }
        }
        // WholeDev keeps ipc.sock at its own boundary: 57 bytes fit, 58 fail as before.
        #expect(POSIXSocket.address(for: support(home: fakeHome(bytes: 57), "WholeDev").socket) != nil)
        #expect(POSIXSocket.address(for: support(home: fakeHome(bytes: 58), "WholeDev").socket) == nil)
        #expect(IPCPaths(supportDirectory: "/s", flavor: .debug).socket == "/s/WholeDev/ipc.sock")
    }

    @Test func prototypeServesAtBothEdgesOfTheShortSocket() async throws {
        let temp = TempDir()  // `/tmp/wk.XXXXXX`, 14 bytes.
        for (bytes, unit, name) in [(50, "a", "ipc.sock"), (51, "\u{E9}", "s"), (57, "\u{1F600}", "s")] {
            let base = temp.path + "/" + String(bytes)
            let unitCount = (bytes - base.utf8.count) / unit.utf8.count
            let home = base + String(repeating: unit, count: unitCount)
            let paths = support(home: home + String(repeating: "a", count: bytes - home.utf8.count))
            #expect(paths.socket.utf8.count == (name == "s" ? bytes + 46 : 103))
            #expect(paths.socket.hasSuffix("/" + name))
            let host = try startHost(paths)
            defer { host.stop() }
            let result = await IPCClient(paths: paths, flavor: .debug).connect(until: .now + .seconds(2))
            guard case .success = result else {
                Issue.record("\(bytes)-byte home: \(result)")
                continue
            }
        }
    }

    @Test func prototypeTooLongEvenForTheShortSocketFailsClearly() throws {
        let temp = TempDir()
        let home = temp.path + "/" + String(repeating: "\u{E9}", count: 21) + "a"  // 58 bytes.
        let paths = support(home: home)
        #expect(paths.socket == paths.directory + "/ipc.sock")
        guard case .acquired(let host) = IPCHost.acquire(paths: paths) else {
            Issue.record("couldn't acquire")
            return
        }
        defer { host.stop() }
        #expect {
            try host.start(handler: fakeStatusService(), configuration: testConfiguration())
        } throws: { error in
            (error as? IPCHost.StartFailure)?.description.contains("longer than 103 bytes") == true
        }
    }

    @Test func clientSeesMissingDirectoryAndSocketAsNotRunning() throws {
        let temp = TempDir()
        #expect(temp.paths.checkForClient(.live) == .missing)
        try FileManager.default.createDirectory(
            atPath: temp.paths.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #expect(temp.paths.checkForClient(.live) == .missing)
    }

    @Test func clientRejectsALooseDirectoryAndANonSocket() throws {
        let temp = TempDir()
        let paths = temp.paths
        try FileManager.default.createDirectory(
            atPath: paths.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        guard case .unsafe = paths.checkForClient(.live) else { Issue.record("0755 directory accepted"); return }
        chmod(paths.directory, 0o700)
        FileManager.default.createFile(atPath: paths.socket, contents: Data())
        guard case .unsafe = paths.checkForClient(.live) else { Issue.record("regular file accepted"); return }
    }

    @Test func clientMapsEPERMToPermissionDenied() {
        let fs = IPCFileSystem(lstat: { _ in .failure(SystemCallError("lstat", errno: EPERM)) }, userID: getuid())
        guard case .permissionDenied = IPCPaths(directory: "/x").checkForClient(fs) else {
            Issue.record("EPERM not mapped")
            return
        }
        let eacces = IPCFileSystem(lstat: { _ in .failure(SystemCallError("lstat", errno: EACCES)) }, userID: getuid())
        guard case .permissionDenied = IPCPaths(directory: "/x").checkForClient(eacces) else {
            Issue.record("EACCES not mapped")
            return
        }
    }

    @Test func clientRejectsAnotherOwner() {
        let fs = IPCFileSystem(
            lstat: { _ in .success(FileStatus(kind: .directory, owner: 0, permissions: 0o700)) }, userID: 501)
        guard case .unsafe = IPCPaths(directory: "/x").checkForClient(fs) else {
            Issue.record("root-owned directory accepted")
            return
        }
    }

    @Test func serverCreatesTheDirectory0700() throws {
        let temp = TempDir()
        try temp.paths.prepareForServer(.live)
        let mode = try FileManager.default.attributesOfItem(atPath: temp.paths.directory)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func serverRepairsALooseDirectoryItOwns() throws {
        let temp = TempDir()
        try FileManager.default.createDirectory(
            atPath: temp.paths.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        try temp.paths.prepareForServer(.live)
        let mode = try FileManager.default.attributesOfItem(atPath: temp.paths.directory)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func serverRefusesASymlinkedDirectory() throws {
        let temp = TempDir()
        let target = temp.path + "/elsewhere"
        try FileManager.default.createDirectory(
            atPath: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(atPath: temp.paths.directory, withDestinationPath: target)
        #expect(throws: IPCHost.StartFailure.self) { try temp.paths.prepareForServer(.live) }
        guard case .failed = IPCHost.acquire(paths: temp.paths) else {
            Issue.record("host acquired a symlinked directory")
            return
        }
    }

    @Test func serverRefusesAnotherOwner() {
        let fs = IPCFileSystem(
            lstat: { _ in .success(FileStatus(kind: .directory, owner: 0, permissions: 0o700)) }, userID: 501)
        #expect(throws: IPCHost.StartFailure.self) { try IPCPaths(directory: "/x").prepareForServer(fs) }
    }

    @Test func tooLongSocketPathFailsClearly() throws {
        let temp = TempDir()
        let deep = temp.path + "/" + String(repeating: "d", count: 100)
        let paths = IPCPaths(directory: deep)
        guard case .acquired(let host) = IPCHost.acquire(paths: paths) else {
            Issue.record("couldn't acquire")
            return
        }
        defer { host.stop() }
        #expect {
            try host.start(handler: fakeStatusService(), configuration: testConfiguration())
        } throws: { error in
            (error as? IPCHost.StartFailure)?.description.contains("longer than") == true
        }
    }
}
