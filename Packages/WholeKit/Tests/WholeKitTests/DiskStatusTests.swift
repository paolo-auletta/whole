import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct DiskStatusTests {
    private let dir = TempDir()
    private let home: String
    private static let started = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let resolved = try #require(realpath(dir.path, nil))
        defer { free(resolved) }
        home = String(cString: resolved) + "/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    private var roots: ProtectedRoots { .standard(home: home, system: home + "/sys") }

    private func mkdir(_ relative: String) throws -> String {
        let path = home + "/" + relative
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    private func overview(_ paths: [String] = []) -> DiskScanOverview {
        DiskScanOverview(
            root: home, scannedWholeDisk: false, categories: .init(.apps, 12_345),
            largest: paths.enumerated().map { index, path in
                DiskBrowser.Row(
                    id: index, name: "secret-name-not-for-ipc", path: path,
                    allocatedBytes: 12_345, share: 1, files: 77, canOpen: true, isReadable: true,
                    listingFailed: false, isProtected: false, categories: .init(.apps, 12_345))
            },
            summary: DiskScanSummary(
                refusedFolders: 4, failedReads: 2, iCloudOnlyFiles: 7,
                iCloudOnlyBytes: 900, iCloudOnlyFolders: 3, hiddenBytes: 800, scannedAt: Self.started,
                duration: .seconds(120)),
            volume: DiskUsage(totalBytes: 50_000, availableBytes: 10_000, purgeableBytes: nil))
    }

    private func status(_ reply: IPCReply) throws -> DiskStatus {
        guard case .data(let data) = reply else {
            Issue.record("Expected data, got \(reply)")
            throw WholeError(.internal, "Expected data")
        }
        return try WholeJSON.decode(DiskStatus.self, from: data)
    }

    private func reply(_ overview: DiskScanOverview, scanning: Bool = false) async -> IPCReply {
        let state = DiskStatusState()
        state.setOverview(overview)
        state.setScanning(scanning)
        return await DiskStatusService(
            state: state, protectedRoots: roots,
            loadOverview: {
                Issue.record("An in-memory overview must not read the file")
                return nil
            }, now: { Self.started.addingTimeInterval(3600) }
        )
        .respond(to: DiskStatusService.method, params: .null)
    }

    @Test func inMemoryOverviewKeepsLastFinishedScanWhileScanning() async throws {
        let project = try mkdir("Projects")
        let result = try status(await reply(overview([project]), scanning: true))
        #expect(result.scanning && result.state == "available")
        let last = try #require(result.last)
        #expect(last.root == home && !last.scannedWholeDisk)
        #expect(last.scannedAt == Self.started)
        #expect(last.finishedAt == Self.started.addingTimeInterval(120))
        #expect(last.durationMs == 120_000)
        #expect(last.categories == ["apps": 12_345])
        #expect(last.largest == [.init(path: project, allocatedBytes: 12_345, complete: true)])
        #expect(last.summary.refusedFolders == 4 && last.summary.failedReads == 2)
        #expect(last.summary.iCloudOnlyFiles == 7 && last.summary.iCloudOnlyBytes == 900)
        #expect(last.summary.iCloudOnlyFolders == 3 && last.summary.hiddenBytes == 800)
        let json = try WholeJSON.value(of: result)
        #expect(json["last"]?["volume"]?["purgeableBytes"] == .null)
        #expect(!String(decoding: try WholeJSON.makeEncoder().encode(result), as: UTF8.self).contains("secret"))
    }

    /// Each configured root, container policy and suffix is tested independently, so the reply cap can't mask one.
    private static let protectedFolders: [String] = {
        let system = ProtectedRoots.systemFolders.map { "sys/" + $0 }
        let containers = ProtectedRoots.homeContainers.map { $0 + "/com.example.app" }
        let suffixes = ProtectedRoots.protectedNameSuffixes.map { "Pictures/Library" + $0.uppercased() }
        return ProtectedRoots.homeFolders + system + containers + suffixes
    }()

    /// A protected root crosses as its own aggregate (as `disk analyze` shows it); nothing below it does.
    @Test(arguments: Self.protectedFolders)
    func protectedRootsCrossOnlyAsAggregates(_ relative: String) async throws {
        let protected = try mkdir(relative + "/secret-folder/secret-inner")
        let root = home + "/" + relative
        let result = try status(await reply(overview([protected, protected + "/missing-secret", root])))
        #expect(result.last?.largest == [.init(path: root, allocatedBytes: 12_345, complete: true)])
        #expect(result.last?.categories == ["apps": 12_345])
        let encoded = String(decoding: try WholeJSON.makeEncoder().encode(result), as: UTF8.self)
        #expect(!encoded.contains("secret"))
    }

    @Test func caseFirmlinkDotAndSymlinkVariantsAreOpaque() async throws {
        let mail = try mkdir("Library/Mail/secret-inner")
        let aliases = try mkdir("Aliases")
        try FileManager.default.createSymbolicLink(
            atPath: aliases + "/mail", withDestinationPath: home + "/Library/Mail")
        try FileManager.default.createSymbolicLink(atPath: aliases + "/library", withDestinationPath: home + "/Library")
        let paths = [
            mail, home + "/library/MAIL/secret-inner", home + "/Library/Mail/../Mail/secret-inner",
            "/System/Volumes/Data" + mail, aliases + "/mail/secret-inner", aliases + "/library/Mail/secret-inner",
            aliases + "/mail",
        ]
        let result = try status(await reply(overview(paths)))
        #expect(result.last?.largest == [])
        // The root itself, by another case or the firmlinked spelling, crosses once, by its checked spelling.
        let root = home + "/Library/Mail"
        let spellings = [home + "/library/MAIL", "/System/Volumes/Data" + root, root]
        #expect(
            try status(await reply(overview(spellings))).last?.largest == [
                .init(path: root, allocatedBytes: 12_345, complete: true)
            ])
        // A protected root moved behind a symlink is protected at its target too, wherever that target lives.
        try FileManager.default.removeItem(atPath: home + "/Library/Mail")
        let moved = try mkdir("Moved/secret-inner")
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/Mail", withDestinationPath: home + "/Moved")
        #expect(try status(await reply(overview([moved]))).last?.largest == [])
    }

    @Test func aProtectedRootCannotLeakThroughTheSavedRootEither() async throws {
        let mail = try mkdir("Library/Mail/secret-inner")
        var saved = overview()
        saved.root = mail
        let result = await reply(saved)
        guard case .failure(let error) = result else { Issue.record("Expected refusal"); return }
        #expect(error.code == .pathUnreadable)
        #expect(!error.message.contains("secret") && !error.message.contains(home))
    }

    @Test func missingLegacyAndClearedOverviewHaveExplicitNulls() async throws {
        for saved: DiskScanSaved? in [nil, .treeOnly] {
            let state = DiskStatusState()
            state.setScanning(true)
            let service = DiskStatusService(state: state, protectedRoots: roots, loadOverview: { saved })
            let result = try status(await service.respond(to: DiskStatusService.method, params: .null))
            #expect(result.state == (saved == nil ? "none" : "legacy"))
            #expect(result.scanning && result.last == nil)
            #expect(try WholeJSON.value(of: result)["last"] == .null)
            state.setOverview(nil)
            let cleared = try status(await service.respond(to: DiskStatusService.method, params: .null))
            #expect(cleared.state == "none" && cleared.last == nil)
        }
    }

    @Test func fileFallbackRunsOffMainAndNewerMemoryWins() async throws {
        let state = DiskStatusState()
        var newer = overview()
        newer.categories = .init(.developer, 42)
        let value = newer
        let old = overview()
        let service = DiskStatusService(
            state: state, protectedRoots: roots,
            loadOverview: {
                #expect(!Thread.isMainThread)
                state.setOverview(value)
                state.setScanning(true)
                return .overview(old)
            })
        let result = try status(await service.respond(to: DiskStatusService.method, params: .null))
        #expect(result.last?.categories == ["developer": 42] && result.scanning)
    }

    @Test func fileFallbackReportsTheSavedOverviewWithoutATree() async throws {
        let saved = overview()
        let reads = Mutex(0)
        let service = DiskStatusService(
            state: DiskStatusState(), protectedRoots: roots,
            loadOverview: {
                #expect(!Thread.isMainThread)
                reads.withLock { $0 += 1 }
                return .overview(saved)
            })
        let result = try status(await service.respond(to: DiskStatusService.method, params: .null))
        #expect(reads.withLock { $0 } == 1)
        #expect(result.last?.categories == ["apps": 12_345])
        #expect(result.last?.summary.refusedFolders == 4)
    }

    @Test func invalidSavedFilesDoNotReflectTheirErrorsOrPaths() async {
        let service = DiskStatusService(
            state: DiskStatusState(), protectedRoots: roots,
            loadOverview: {
                throw WholeError(.internal, "secret contents at /Users/real/Library/Mail/secret")
            })
        let reply = await service.respond(to: DiskStatusService.method, params: .null)
        guard case .failure(let error) = reply else { Issue.record("Expected failure"); return }
        #expect(error.code == .internal && !error.message.contains("secret"))
        #expect(await service.respond(to: "other", params: .null) == .unsupported("other"))
    }

    @Test func stalledReadsHaveABoundedDeadlineAndNeverQueueAnotherRead() async {
        let reads = Mutex(0)
        let release = DispatchSemaphore(value: 0)
        let service = DiskStatusService(
            state: DiskStatusState(), protectedRoots: roots,
            loadOverview: {
                reads.withLock { $0 += 1 }
                release.wait()
                return nil
            }, timeout: .milliseconds(50))
        defer { release.signal() }
        let first = await service.respond(to: DiskStatusService.method, params: .null)
        let second = await service.respond(to: DiskStatusService.method, params: .null)
        for reply in [first, second] {
            guard case .failure(let error) = reply else { Issue.record("Expected timeout"); continue }
            #expect(error.code == .timeout)
        }
        #expect(reads.withLock { $0 } == 1)
    }

    @Test func repliesBoundCandidatesPathsAndEncodedSize() async throws {
        let paths = try (0..<(DiskStatusService.maxFolders + 5)).map { try mkdir("Project\($0)") }
        var saved = overview(paths)
        let capped = try status(await reply(saved))
        #expect(capped.last?.largest.map(\.path) == Array(paths.prefix(DiskStatusService.maxFolders)))
        #expect(try WholeJSON.makeEncoder().encode(capped).count <= DiskStatusService.maxReplyBytes)
        saved.largest[0].path = "/" + String(repeating: "secret", count: 10_000)
        let filtered = try status(await reply(saved))
        #expect(filtered.last?.largest.count == DiskStatusService.maxFolders - 1)
        #expect(!String(decoding: try WholeJSON.makeEncoder().encode(filtered), as: UTF8.self).contains("secret"))
        saved.largest = Array(repeating: overview([paths[0]]).largest[0], count: 10_000)
        #expect(try status(await reply(saved)).last?.largest.count == 1)
        // Unknown/removed folders are omitted rather than reflecting an unchecked saved path.
        let missing = try status(await reply(overview([home + "/missing-secret"])))
        #expect(missing.last?.largest == [])
    }
}
