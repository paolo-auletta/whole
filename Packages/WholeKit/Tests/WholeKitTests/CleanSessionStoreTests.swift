import Darwin
import Foundation
import Synchronization
import Testing
import WholeTestSupport

@testable import WholeKit

@Suite struct CleanSessionStoreTests {
    // MARK: - Fixtures

    private final class Fixture {
        let temp: TempDir
        let root: URL
        let home: String
        let sentinel: URL

        init() throws {
            temp = TempDir()
            guard let resolved = realpath(temp.path, nil) else { throw POSIXError(.EIO) }
            defer { free(resolved) }
            home = String(cString: resolved)
            root = URL(fileURLWithPath: home)
            sentinel = root.appendingPathComponent("sentinel.txt")
            try Data("keep-me".utf8).write(to: sentinel)
        }

        func sessionsDir(flavor: Flavor = .release) -> URL {
            root.appendingPathComponent("Library/Application Support/\(flavor.supportDirectoryName)/CleanSessions")
        }

        func sessionFile(_ id: String, flavor: Flavor = .release) -> URL {
            sessionsDir(flavor: flavor).appendingPathComponent("session-\(id).json")
        }

        func keyFile(flavor: Flavor = .release) -> URL {
            sessionsDir(flavor: flavor).appendingPathComponent("identity.key")
        }

        func sentinelSurvives() throws {
            #expect(try String(contentsOf: sentinel, encoding: .utf8) == "keep-me")
        }
    }

    private func sampleTotals(safeBytes: UInt64 = 1024, reviewBytes: UInt64 = 2048) -> CleanTotals {
        CleanTotals(
            eligible: .init(
                safeBytes: safeBytes, reviewBytes: reviewBytes, safeItems: 1, reviewItems: 1, unknownSizeItems: 0),
            selected: .init(
                safeBytes: safeBytes, reviewBytes: 0, estimatedDeletedBytes: safeBytes, estimatedTrashedBytes: 0,
                items: 1, unknownSizeItems: 0, groups: []),
            blocked: .init(bytes: 0, items: 0, unknownSizeItems: 0),
            reportOnly: .init(bytes: 0, items: 0, unknownSizeItems: 0))
    }

    private func samplePlan(id: String = "plan-1", preset: CleanPreset = .balanced, checkedAt: Date) -> CleanPlan {
        CleanPlan(
            id: id,
            preset: preset,
            checkedAt: checkedAt,
            expiresAt: checkedAt.addingTimeInterval(900),
            sessionID: nil,
            complete: true,
            coverage: [
                CleanCoverage(
                    rule: "test-cache", name: "Test Cache", status: .complete, reason: nil, omittedCount: 0,
                    tier: .safe, disposal: .delete)
            ],
            items: [],
            totals: sampleTotals())
    }

    private func sampleCandidate(
        home: String,
        itemID: String = "item-1",
        rule: String = "test-cache",
        label: String = "Test Cache",
        relativePath: String = "Library/Caches/com.example.cache",
        privateNames: Bool = false,
        tier: CleanPlanItem.Tier = .safe,
        disposal: CleanPlanItem.Disposal = .delete,
        device: Int32 = 16_777_234,
        inode: UInt64 = 42_001,
        kind: CleanSessionObjectKind = .directory,
        createdSeconds: Int64? = 1_700_000_000,
        createdNanoseconds: Int64? = 123_456,
        measuredAt: Date = Date(timeIntervalSince1970: 1_700_001_000)
    ) -> CleanSessionCandidateInput {
        CleanSessionCandidateInput(
            itemID: itemID,
            rule: rule,
            label: label,
            tier: tier,
            disposal: disposal,
            path: home + "/" + relativePath,
            privateNames: privateNames,
            device: device,
            inode: inode,
            kind: kind,
            createdSeconds: createdSeconds,
            createdNanoseconds: createdNanoseconds,
            modifiedAt: measuredAt.addingTimeInterval(-3600),
            reclaimableBytes: 4096,
            apparentBytes: 4096,
            measuredAt: measuredAt,
            reason: nil)
    }

    private func sampleRun(
        runID: String = "run-1",
        planID: String = "plan-1",
        origin: CleanRunOrigin = .cli,
        skippedItemID: String? = "item-1"
    ) -> CleanRunResult {
        var items: [CleanRunItem] = []
        var totals = CleanRunTotals()
        if let skippedItemID {
            let item = CleanRunItem(
                id: skippedItemID,
                rule: "test-cache",
                label: "Test Cache",
                tier: .safe,
                disposal: .delete,
                outcome: .skipped,
                reason: .appRunning,
                reasonApp: "ExampleApp",
                estimatedBytes: 4096)
            items.append(item)
            totals.add(item)
        }
        return CleanRunResult(
            runID: runID,
            planID: planID,
            command: .safe,
            origin: origin,
            dryRun: true,
            closedGates: [.safeDeletion],
            stopped: nil,
            items: items,
            totals: totals,
            freeSpaceChange: nil,
            logFailed: false,
            recovery: nil)
    }

    // MARK: - Lifecycle, reload, and no authority stored

    @Test func createJoinAndReloadAcrossRestart() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_100_000)
        let clock = Mutex(t0)
        let store1 = CleanSessionStore(testHome: f.home, now: { clock.withLock { $0 } })

        let created = try await store1.create(origin: .cli, unverifiedClientName: "  claude-code\u{0007}  ")
        #expect(CleanSessionStorage.isValidSessionID(created.id))
        #expect(created.createdAt == t0)
        #expect(created.updatedAt == t0)
        #expect(created.plans.isEmpty && created.runs.isEmpty && created.dismissals.isEmpty)

        clock.withLock { $0 = t0.addingTimeInterval(60) }
        let plan = samplePlan(id: "plan-a", preset: .deep, checkedAt: t0.addingTimeInterval(55))
        let candidate = sampleCandidate(home: f.home, itemID: "plan-a-1", measuredAt: t0.addingTimeInterval(55))
        _ = try await store1.recordPlan(
            sessionID: created.id, plan: plan, candidates: [candidate], origin: .app, unverifiedClientName: nil)

        clock.withLock { $0 = t0.addingTimeInterval(120) }
        let run = sampleRun(runID: "run-a", planID: "plan-a", origin: .cli, skippedItemID: "plan-a-1")
        _ = try await store1.recordRun(
            sessionID: created.id, result: run, measuredAt: t0.addingTimeInterval(55),
            unverifiedClientName: "agent-cli")

        clock.withLock { $0 = t0.addingTimeInterval(180) }
        _ = try await store1.recordApprovalRequest(
            sessionID: created.id, requestID: "req-1", planID: "plan-a", itemCount: 1, estimatedBytes: 4096,
            measuredAt: t0.addingTimeInterval(55), origin: .app)

        // Simulate restart with a brand new store instance.
        let store2 = CleanSessionStore(testHome: f.home, now: { clock.withLock { $0 } })
        let list = try await store2.list()
        #expect(list.corruptSessionIDs.isEmpty)
        #expect(list.omittedCount == 0)
        #expect(list.sessions.count == 1)
        let summary = try #require(list.sessions.first)
        #expect(summary.id == created.id)
        #expect(summary.planCount == 1)
        #expect(summary.runCount == 1)
        #expect(summary.candidateCount == 1)
        #expect(summary.skipCount == 1)
        #expect(summary.dismissalCount == 0)
        #expect(summary.latestPreset == .deep)
        #expect(summary.latestMeasuredAt == t0.addingTimeInterval(55))

        let detail = try await store2.detail(created.id)
        #expect(detail.plans.count == 1)
        #expect(detail.plans[0].provenance == .init(origin: .app, unverifiedClientName: nil))
        #expect(detail.plans[0].measuredAt == t0.addingTimeInterval(55))
        #expect(detail.runs.count == 1)
        #expect(detail.runs[0].dryRun)
        #expect(detail.runs[0].provenance == .init(origin: .cli, unverifiedClientName: "agent-cli"))
        #expect(detail.skips.count == 1)
        #expect(detail.skips[0].reason == .appRunning)
        #expect(detail.skips[0].reasonApp == "ExampleApp")
        #expect(detail.approvalRequests.count == 1)
        #expect(detail.approvalRequests[0].requestID == "req-1")

        // Verify persisted JSON stores no executable authority fields.
        let rawJSON = try String(contentsOf: f.sessionFile(created.id), encoding: .utf8)
        #expect(!rawJSON.contains("\"authorization\""))
        #expect(!rawJSON.contains("\"isExecutable\""))
        #expect(!rawJSON.contains("\"approvalToken\""))
        #expect(!rawJSON.contains("\"grant\""))
        try f.sentinelSurvives()
    }

    // MARK: - Path privacy and keyed identity

    @Test func downloadsPrivateNamesNeverHitDiskOrRepliesAndKeyedIdentityMatchesOnlyOriginal() async throws {
        let f = try Fixture()
        let now = Date(timeIntervalSince1970: 1_700_200_000)
        let store = CleanSessionStore(testHome: f.home, now: { now })
        let session = try await store.create(origin: .cli)

        let secretFilename = "tax-return-2026-secret.pdf"
        let implicitSecret = "medical-record-private.txt"
        let downloadsCandidate = sampleCandidate(
            home: f.home,
            itemID: "dl-1",
            rule: "old-downloads",
            label: "Old Downloads item",
            relativePath: "Downloads/\(secretFilename)",
            privateNames: true,
            tier: .review,
            disposal: .trash,
            device: 99,
            inode: 777_001,
            kind: .file,
            createdSeconds: 1_699_000_000,
            createdNanoseconds: 500,
            measuredAt: now)
        // Even if a caller omits `privateNames: true`, CleanPrivacy independently catches ~/Downloads.
        let defenseInDepthCandidate = sampleCandidate(
            home: f.home,
            itemID: "dl-2",
            rule: "old-downloads",
            label: "Old Downloads item",
            relativePath: "Downloads/\(implicitSecret)",
            privateNames: false,
            tier: .review,
            disposal: .trash,
            device: 99,
            inode: 777_002,
            kind: .file,
            createdSeconds: 1_699_000_001,
            createdNanoseconds: 600,
            measuredAt: now)
        let cacheCandidate = sampleCandidate(
            home: f.home,
            itemID: "cache-1",
            rule: "test-cache",
            label: "Test Cache",
            relativePath: "Library/Caches/com.example.safe",
            privateNames: false,
            device: 99,
            inode: 777_003,
            kind: .directory,
            createdSeconds: 1_699_000_002,
            createdNanoseconds: 700,
            measuredAt: now)

        _ = try await store.recordPlan(
            sessionID: session.id,
            plan: samplePlan(checkedAt: now),
            candidates: [downloadsCandidate, defenseInDepthCandidate, cacheCandidate],
            origin: .cli)
        let dismissed = try await store.dismiss(
            sessionID: session.id, itemIDs: ["dl-1", "dl-2", "cache-1"], origin: .cli)

        // Check raw file on disk contains neither private name nor any Downloads path.
        let diskText = try String(contentsOf: f.sessionFile(session.id), encoding: .utf8)
        #expect(!diskText.contains(secretFilename))
        #expect(!diskText.contains(implicitSecret))
        #expect(!diskText.contains("/Downloads"))
        #expect(diskText.contains("Old Downloads item"))

        // Check replies (detail and list) contain neither private name nor raw pathDigest.
        let detailJSON = String(decoding: try WholeJSON.makeEncoder().encode(dismissed), as: UTF8.self)
        #expect(!detailJSON.contains(secretFilename))
        #expect(!detailJSON.contains(implicitSecret))
        #expect(!detailJSON.contains("/Downloads"))
        #expect(!detailJSON.contains("pathDigest"))

        let dlCandidate = try #require(dismissed.candidates.first { $0.itemID == "dl-1" })
        #expect(dlCandidate.identity.path == nil)
        #expect(dlCandidate.identity.pathRedacted)
        #expect(dlCandidate.label == "Old Downloads item")
        #expect(dlCandidate.dismissed)

        let safeCandidate = try #require(dismissed.candidates.first { $0.itemID == "cache-1" })
        #expect(safeCandidate.identity.path == f.home + "/Library/Caches/com.example.safe")
        #expect(!safeCandidate.identity.pathRedacted)

        // Verify keyed identity matcher requires exact rule + device + inode + kind + birthtime + keyed path digest.
        let matcher = try await store.dismissalMatcher(for: session.id)
        let exactProbe = CleanSessionIdentityProbe(
            rule: "old-downloads",
            path: f.home + "/Downloads/\(secretFilename)",
            device: 99,
            inode: 777_001,
            kind: .file,
            createdSeconds: 1_699_000_000,
            createdNanoseconds: 500)
        #expect(matcher.matches(exactProbe))
        // Case-insensitive / NFC folding matches the same path.
        var foldedProbe = exactProbe
        foldedProbe.path = f.home + "/Downloads/TAX-RETURN-2026-SECRET.PDF"
        #expect(matcher.matches(foldedProbe))

        // Any identity change causes the replaced object to be shown again (no match).
        var changedRule = exactProbe
        changedRule.rule = "other-rule"
        #expect(!matcher.matches(changedRule))

        var changedInode = exactProbe
        changedInode.inode = 777_999
        #expect(!matcher.matches(changedInode))

        var changedDevice = exactProbe
        changedDevice.device = 100
        #expect(!matcher.matches(changedDevice))

        var changedKind = exactProbe
        changedKind.kind = .directory
        #expect(!matcher.matches(changedKind))

        var changedCreated = exactProbe
        changedCreated.createdSeconds = 1_699_000_999
        #expect(!matcher.matches(changedCreated))

        var changedPath = exactProbe
        changedPath.path = f.home + "/Downloads/other-name.pdf"
        #expect(!matcher.matches(changedPath))

        // CleanDismissal projection preserves nil path for private items and real path for non-private items.
        let cleanDismissals = matcher.cleanDismissals
        #expect(cleanDismissals.count == 3)
        #expect(cleanDismissals.first { $0.inode == 777_001 }?.path == nil)
        #expect(cleanDismissals.first { $0.inode == 777_003 }?.path == f.home + "/Library/Caches/com.example.safe")

        // Separate fake home generates an independent random identity key, so digests cannot be guessed offline.
        let f2 = try Fixture()
        let storeOther = CleanSessionStore(testHome: f2.home, now: { now })
        let otherSession = try await storeOther.create(origin: .cli)
        _ = try await storeOther.recordPlan(
            sessionID: otherSession.id,
            plan: samplePlan(checkedAt: now),
            candidates: [
                sampleCandidate(
                    home: f2.home, itemID: "dl-1", rule: "old-downloads", label: "Old Downloads item",
                    relativePath: "Downloads/\(secretFilename)", privateNames: true, tier: .review, disposal: .trash,
                    device: 99, inode: 777_001, kind: .file, createdSeconds: 1_699_000_000, createdNanoseconds: 500,
                    measuredAt: now)
            ],
            origin: .cli)
        let key1 = try Data(contentsOf: f.keyFile())
        let key2 = try Data(contentsOf: f2.keyFile())
        #expect(key1.count == 32 && key2.count == 32)
        #expect(key1 != key2)
        try f.sentinelSurvives()
    }

    // MARK: - Transactional dismissals & restore-dismissed

    @Test func dismissAndRestoreAreTransactionalAndSurviveRestart() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_300_000)
        let clock = Mutex(t0)
        let store1 = CleanSessionStore(testHome: f.home, now: { clock.withLock { $0 } })
        let session = try await store1.create(origin: .app)
        _ = try await store1.recordPlan(
            sessionID: session.id,
            plan: samplePlan(checkedAt: t0),
            candidates: [
                sampleCandidate(home: f.home, itemID: "a-1", inode: 101, measuredAt: t0),
                sampleCandidate(home: f.home, itemID: "a-2", inode: 102, measuredAt: t0),
            ],
            origin: .app)

        // Unknown item in batch fails transactionally and changes nothing.
        clock.withLock { $0 = t0.addingTimeInterval(30) }
        await #expect {
            _ = try await store1.dismiss(sessionID: session.id, itemIDs: ["a-1", "missing-id"], origin: .cli)
        } throws: { error in
            (error as? WholeError)?.code == .cleanSessionItemNotFound
        }
        let afterFailedDismiss = try await store1.detail(session.id)
        #expect(afterFailedDismiss.dismissals.isEmpty)
        #expect(afterFailedDismiss.updatedAt == t0)

        // Empty list fails with usage and changes nothing.
        await #expect {
            _ = try await store1.dismiss(sessionID: session.id, itemIDs: [], origin: .cli)
        } throws: { error in
            (error as? WholeError)?.code == .usage
        }

        // Dismiss after restart (plan is gone, no scan needed).
        let store2 = CleanSessionStore(testHome: f.home, now: { clock.withLock { $0 } })
        let dismissed = try await store2.dismiss(sessionID: session.id, itemIDs: ["a-1", "a-1"], origin: .cli)
        #expect(dismissed.dismissals.count == 1)
        #expect(dismissed.dismissals[0].itemID == "a-1")
        #expect(dismissed.candidates.first { $0.itemID == "a-1" }?.dismissed == true)
        #expect(dismissed.candidates.first { $0.itemID == "a-1" }?.reason == .dismissed)

        // Restore with one dismissed + one not-dismissed fails transactionally and keeps a-1 dismissed.
        clock.withLock { $0 = t0.addingTimeInterval(60) }
        await #expect {
            _ = try await store2.restoreDismissed(sessionID: session.id, itemIDs: ["a-1", "a-2"], origin: .cli)
        } throws: { error in
            (error as? WholeError)?.code == .cleanSessionItemNotFound
        }
        #expect(try await store2.detail(session.id).dismissals.map(\.itemID) == ["a-1"])

        // Valid restore removes dismissal cleanly.
        let restored = try await store2.restoreDismissed(sessionID: session.id, itemIDs: ["a-1"], origin: .cli)
        #expect(restored.dismissals.isEmpty)
        #expect(restored.candidates.first { $0.itemID == "a-1" }?.dismissed == false)
        try f.sentinelSurvives()
    }

    // MARK: - Storage security, permissions, atomic sync, corruption

    @Test func storageEnforcesPrivateModesAtomicSyncAndRejectsUnsafeFiles() async throws {
        let f = try Fixture()
        let syncCount = Mutex(0)
        let store = CleanSessionStore(
            testHome: f.home,
            sync: { fd in
                syncCount.withLock { $0 += 1 }
                try DeletionFS.sync(fd)
            })

        // Read-only list on empty fake home creates nothing.
        let empty = try await store.list()
        #expect(empty.sessions.isEmpty && empty.corruptSessionIDs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.sessionsDir().path))

        let created = try await store.create(origin: .app)
        #expect(syncCount.withLock { $0 } >= 2)

        // Verify directory is 0700 and files are 0600 with nlink == 1, no temp files left behind.
        var dirInfo = stat()
        #expect(lstat(f.sessionsDir().path, &dirInfo) == 0)
        #expect(dirInfo.st_mode & 0o777 == 0o700)

        for fileURL in [f.sessionFile(created.id), f.keyFile()] {
            var fileInfo = stat()
            #expect(lstat(fileURL.path, &fileInfo) == 0)
            #expect(fileInfo.st_mode & S_IFMT == S_IFREG)
            #expect(fileInfo.st_mode & 0o777 == 0o600)
            #expect(fileInfo.st_nlink == 1)
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: f.sessionsDir().path)
        #expect(!entries.contains { $0.hasPrefix(".tmp-") })

        // Unsafe file mode (0644) -> corrupt error naming session id.
        let badModeID = "deadbeef0001"
        let badModeURL = f.sessionFile(badModeID)
        try Data("{}".utf8).write(to: badModeURL)
        #expect(chmod(badModeURL.path, 0o644) == 0)
        await #expect {
            _ = try await store.detail(badModeID)
        } throws: { error in
            guard let err = error as? WholeError else { return false }
            return err.code == .cleanSessionCorrupt && err.message.contains(badModeID)
        }

        // Symlink session file -> corrupt error naming session id, never followed.
        let symlinkID = "deadbeef0002"
        let symlinkURL = f.sessionFile(symlinkID)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: f.sentinel)
        await #expect {
            _ = try await store.detail(symlinkID)
        } throws: { error in
            guard let err = error as? WholeError else { return false }
            return err.code == .cleanSessionCorrupt && err.message.contains(symlinkID)
        }

        // Hardlinked session file (nlink == 2) -> corrupt error naming session id.
        let hardlinkID = "deadbeef0003"
        let hardlinkURL = f.sessionFile(hardlinkID)
        let hardlinkOther = f.root.appendingPathComponent("hardlink-other.json")
        try FileManager.default.copyItem(at: f.sessionFile(created.id), to: hardlinkOther)
        #expect(chmod(hardlinkOther.path, 0o600) == 0)
        #expect(link(hardlinkOther.path, hardlinkURL.path) == 0)
        await #expect {
            _ = try await store.detail(hardlinkID)
        } throws: { error in
            guard let err = error as? WholeError else { return false }
            return err.code == .cleanSessionCorrupt && err.message.contains(hardlinkID)
        }

        // Corrupt JSON never blocks creating or reading other valid sessions, and list names corrupt ids.
        let corruptID = "deadbeef0004"
        let corruptURL = f.sessionFile(corruptID)
        try Data("{truncated".utf8).write(to: corruptURL)
        #expect(chmod(corruptURL.path, 0o600) == 0)

        let listed = try await store.list()
        #expect(listed.sessions.map(\.id) == [created.id])
        #expect(listed.corruptSessionIDs == [badModeID, symlinkID, hardlinkID, corruptID])

        let another = try await store.create(origin: .cli)
        #expect(try await store.detail(another.id).id == another.id)

        // Unsafe directory permissions (0755) fails closed.
        #expect(chmod(f.sessionsDir().path, 0o755) == 0)
        await #expect {
            _ = try await store.list()
        } throws: { error in
            (error as? WholeError)?.code == .cleanSessionStorageUnavailable
        }
        #expect(chmod(f.sessionsDir().path, 0o700) == 0)
        try f.sentinelSurvives()
    }

    @Test func unavailableHomeFailsClosedAndOversizedFileIsRejected() async throws {
        let noHomeStore = CleanSessionStore(testHome: nil)
        await #expect {
            _ = try await noHomeStore.create(origin: .cli)
        } throws: { error in
            (error as? WholeError)?.code == .cleanSessionStorageUnavailable
        }

        let f = try Fixture()
        let tightPolicy = CleanSessionRetentionPolicy(maxSessionFileBytes: 1024)
        let store = CleanSessionStore(testHome: f.home, policy: tightPolicy)
        _ = try await store.create(origin: .cli)

        let bigID = "cafebabe0001"
        let bigURL = f.sessionFile(bigID)
        try Data(repeating: 0x20, count: 2048).write(to: bigURL)
        #expect(chmod(bigURL.path, 0o600) == 0)
        await #expect {
            _ = try await store.detail(bigID)
        } throws: { error in
            guard let err = error as? WholeError else { return false }
            return err.code == .cleanSessionCorrupt && err.message.contains(bigID)
        }
        try f.sentinelSurvives()
    }

    // MARK: - Retention, expiry, caps, and live-plan pinning

    @Test func retentionPrunesExpiredAndOverCapLRUButNeverPinnedLiveSession() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_400_000)
        let clock = Mutex(t0)
        let pinned = Mutex(Set<String>())
        let policy = CleanSessionRetentionPolicy(
            inactivityLifetime: 30 * 24 * 60 * 60,
            maxSessions: 2,
            maxTotalBytes: 16 << 20,
            maxSessionFileBytes: 2 << 20)
        let store = CleanSessionStore(
            testHome: f.home,
            policy: policy,
            now: { clock.withLock { $0 } },
            liveSessionIDs: { pinned.withLock { $0 } })

        let s1 = try await store.create(origin: .cli)
        pinned.withLock { _ = $0.insert(s1.id) }  // s1 has a live plan.

        clock.withLock { $0 = t0.addingTimeInterval(60) }
        let s2 = try await store.create(origin: .cli)

        clock.withLock { $0 = t0.addingTimeInterval(120) }
        let s3 = try await store.create(origin: .cli)

        // Cap is 2: s1 is pinned live, s2 is oldest evictable -> s2 is pruned, s1 & s3 remain.
        let afterCap = try await store.list()
        #expect(Set(afterCap.sessions.map(\.id)) == [s1.id, s3.id])
        #expect(!FileManager.default.fileExists(atPath: f.sessionFile(s2.id).path))
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(s1.id).path))

        // Advance 31 days: s3 expires and is pruned, s1 stays because it is pinned live.
        clock.withLock { $0 = t0.addingTimeInterval(31 * 24 * 60 * 60) }
        let report = try await store.prune()
        #expect(report.removedIDs == [s3.id])
        #expect(report.pinnedLiveIDs == [s1.id])
        #expect(try await store.list().sessions.map(\.id) == [s1.id])
        #expect(try await store.detail(s1.id).id == s1.id)

        // Once s1's live plan ends, it expires and prunes cleanly.
        pinned.withLock { $0.removeAll() }
        let report2 = try await store.prune()
        #expect(report2.removedIDs == [s1.id])
        #expect(try await store.list().sessions.isEmpty)
        try f.sentinelSurvives()
    }

    @Test func retentionEnforcesTotalByteCapEvictingLeastRecentlyActive() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_500_000)
        let clock = Mutex(t0)
        let storeLarge = CleanSessionStore(
            testHome: f.home,
            policy: CleanSessionRetentionPolicy(maxSessions: 10, maxTotalBytes: 16 << 20),
            now: { clock.withLock { $0 } })
        let s1 = try await storeLarge.create(origin: .cli)
        clock.withLock { $0 = t0.addingTimeInterval(10) }
        let s2 = try await storeLarge.create(origin: .cli)
        clock.withLock { $0 = t0.addingTimeInterval(20) }
        let s3 = try await storeLarge.create(origin: .cli)

        let sizeOne = try Data(contentsOf: f.sessionFile(s3.id)).count
        // Budget allows roughly 1.5 sessions -> oldest two (s1, s2) must be evicted, newest (s3) kept.
        let storeTight = CleanSessionStore(
            testHome: f.home,
            policy: CleanSessionRetentionPolicy(maxSessions: 10, maxTotalBytes: sizeOne + 32),
            now: { clock.withLock { $0 } })
        let report = try await storeTight.prune()
        #expect(Set(report.removedIDs) == [s1.id, s2.id])
        #expect(try await storeTight.list().sessions.map(\.id) == [s3.id])
        try f.sentinelSurvives()
    }

    // MARK: - Complete, bounded inventory

    /// Rewrites a session's file at exactly `bytes`, still valid JSON.
    private func pad(_ url: URL, to bytes: Int) throws {
        var data = try Data(contentsOf: url)
        try #require(data.count <= bytes)
        data.append(Data(repeating: 0x20, count: bytes - data.count))
        try replace(url, with: data)
    }

    @Test func tooManyFilesFailTheScanAndPruneNothing() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_550_000)
        let clock = Mutex(t0)
        let store = CleanSessionStore(testHome: f.home, now: { clock.withLock { $0 } })
        let expired = try await store.create(origin: .cli).id
        clock.withLock { $0 = t0.addingTimeInterval(31 * 86_400) }
        let directory = f.sessionsDir()
        let stale = directory.appendingPathComponent(".tmp-\(UUID().uuidString.lowercased())")
        try Data("x".utf8).write(to: stale)
        #expect(chmod(stale.path, 0o600) == 0)
        let present = try FileManager.default.contentsOfDirectory(atPath: directory.path).count
        for index in present...CleanSessionStorage.maxDirectoryEntries {
            let fd = open(directory.appendingPathComponent("filler-\(index)").path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            try #require(fd >= 0)
            close(fd)
        }

        // One entry over the limit.
        await expect(.cleanSessionStorageUnavailable) { _ = try await store.list() }
        await expect(.cleanSessionStorageUnavailable) { _ = try await store.prune() }
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(expired).path))
        #expect(FileManager.default.fileExists(atPath: stale.path))
        // Direct access needs no scan, and a stored write isn't reported as failed.
        let created = try await store.create(origin: .cli).id
        #expect(try await store.detail(created).id == created)
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(expired).path))

        // Exactly at the limit, the scan is complete and works again.
        for index in [present, present + 1] {
            try FileManager.default.removeItem(at: directory.appendingPathComponent("filler-\(index)"))
        }
        #expect(try await store.list().sessions.map(\.id) == [created])
        #expect(try await store.prune().removedIDs == [expired])
        try f.sentinelSurvives()
    }

    @Test func overBudgetScanIsRefusedWholeAndPrunesNothing() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_560_000)
        let clock = Mutex(t0)
        // A scan may read 2 * 8192 + 4096 bytes: five full files.
        let store = CleanSessionStore(
            testHome: f.home, policy: CleanSessionRetentionPolicy(maxTotalBytes: 8192, maxSessionFileBytes: 4096),
            now: { clock.withLock { $0 } })
        var ids: [String] = []
        for index in 0..<6 {
            clock.withLock { $0 = t0.addingTimeInterval(Double(index)) }
            ids.append(try await store.create(origin: .cli).id)
        }
        for id in ids { try pad(f.sessionFile(id), to: 4096) }
        // Damaged files count too when they have to be read.
        try replace(f.sessionFile(ids[5]), with: Data(repeating: 0x20, count: 4096))
        let before = try ids.map { try Data(contentsOf: f.sessionFile($0)) }

        await expect(.cleanSessionStorageUnavailable) { _ = try await store.list() }
        await expect(.cleanSessionStorageUnavailable) { _ = try await store.prune() }
        #expect(try ids.map { try Data(contentsOf: f.sessionFile($0)) } == before)
        #expect(try await store.detail(ids[0]).id == ids[0])
        await expect(.cleanSessionCorrupt) { _ = try await store.detail(ids[5]) }

        // Exactly at the budget, everything is listed, the damaged file by id, and pruning works again.
        try FileManager.default.removeItem(at: f.sessionFile(ids[0]))
        // Too large to be a session, so it is reported without being read.
        let oversized = "cafebabe0002"
        try Data(repeating: 0x20, count: 64 << 10).write(to: f.sessionFile(oversized))
        #expect(chmod(f.sessionFile(oversized).path, 0o600) == 0)
        let list = try await store.list()
        #expect(list.sessions.map(\.id) == ids[1...4].reversed())
        #expect(list.corruptSessionIDs == [ids[5], oversized].sorted())
        #expect(try await store.prune().removedIDs == ids[1...2].sorted())
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(ids[5]).path))
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(oversized).path))
        try f.sentinelSurvives()
    }

    @Test func oneWriteOverTheCapIsScannedAndPruned() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_570_000)
        let clock = Mutex(t0)
        let store = CleanSessionStore(
            testHome: f.home, policy: CleanSessionRetentionPolicy(maxTotalBytes: 8192, maxSessionFileBytes: 4096),
            now: { clock.withLock { $0 } })
        let first = try await store.create(origin: .cli).id
        clock.withLock { $0 = t0.addingTimeInterval(1) }
        let second = try await store.create(origin: .cli).id
        for id in [first, second] { try pad(f.sessionFile(id), to: 4096) }
        clock.withLock { $0 = t0.addingTimeInterval(2) }
        let third = try await store.create(origin: .cli).id
        #expect(try await store.list().sessions.map(\.id) == [third, second])
        #expect(!FileManager.default.fileExists(atPath: f.sessionFile(first).path))
        try f.sentinelSurvives()
    }

    // MARK: - Compaction and first plans

    private static let smallFile = 24 << 10

    /// Plan `number` with ids like the planner's. Object `n` is the same one in every plan.
    private func numbered(_ number: Int, objects: [Int], _ home: String, at date: Date) -> (
        plan: CleanPlan, candidates: [CleanSessionCandidateInput]
    ) {
        let id = String(format: "%08x", number) + "-0000-4000-8000-000000000000"
        let candidates = objects.enumerated().map { index, object in
            sampleCandidate(
                home: home, itemID: "\(id.prefix(8))-\(index + 1)", relativePath: "Library/Caches/object-\(object)",
                inode: UInt64(1000 + object), measuredAt: date)
        }
        return (samplePlan(id: id, checkedAt: date), candidates)
    }

    private func entries(_ detail: CleanSessionDetail) -> Int {
        detail.plans.count + detail.runs.count + detail.approvalRequests.count + detail.candidates.count
            + detail.skips.count
    }

    @Test func aLongSessionStaysBoundedWithoutLosingWhatCanBeKept() async throws {
        let f = try Fixture()
        let date = Date(timeIntervalSince1970: 1_700_580_000)
        let live = Mutex(Set<String>())
        let store = CleanSessionStore(
            testHome: f.home, policy: CleanSessionRetentionPolicy(maxSessionFileBytes: Self.smallFile),
            now: { date }, livePlanIDs: { live.withLock { $0 } })
        // Object 9 is only in the first plan.
        let first = numbered(1, objects: [0, 1, 2, 9], f.home, at: date)
        let id = try await store.create(with: first.plan, candidates: first.candidates, origin: .cli) { _ in }
        _ = try await store.dismiss(sessionID: id, itemIDs: ["00000001-1"], origin: .app)
        live.withLock { $0 = ["00000002-0000-4000-8000-000000000000"] }

        var recorded = entries(try await store.detail(id))
        for number in 2...40 {
            let next = numbered(number, objects: [0, 1, 2], f.home, at: date)
            _ = try await store.recordPlan(
                sessionID: id, plan: next.plan, candidates: next.candidates, origin: .cli)
            _ = try await store.recordRun(
                sessionID: id,
                result: sampleRun(
                    runID: "run-\(number)", planID: next.plan.id, skippedItemID: next.candidates[1].itemID),
                measuredAt: date)
            recorded += 1 + 3 + 1 + 1
            #expect(try Data(contentsOf: f.sessionFile(id)).count <= Self.smallFile)
            let detail = try await store.detail(id)
            #expect(entries(detail) + detail.omittedCount == recorded)
        }

        let detail = try await store.detail(id)
        #expect(detail.omittedCount > 0)
        #expect(detail.plans.last?.planID.hasPrefix("00000028") == true && detail.runs.last?.runID == "run-40")
        #expect(detail.skips.last?.runID == "run-40")
        #expect(detail.dismissals.map(\.itemID) == ["00000001-1"])
        let summary = try #require(try await store.list().sessions.first)
        #expect(summary.planCount == 40 && summary.runCount == 39 && summary.skipCount == 39)
        #expect(summary.candidateCount == 4 + 39 * 3)

        // The only id of an object, the live plan's and the last plan's all still work.
        let ids = Set(detail.candidates.map(\.itemID))
        let needed = ["00000001-4"] + (1...3).flatMap { ["00000002-\($0)", "00000028-\($0)"] }
        #expect(ids.isSuperset(of: needed) && !ids.contains("00000001-2"))
        await expect(.cleanSessionItemNotFound) {
            _ = try await store.dismiss(sessionID: id, itemIDs: ["00000001-2"], origin: .cli)
        }
        let kept = try await store.dismiss(sessionID: id, itemIDs: ids.sorted(), origin: .cli)
        #expect(Set(kept.dismissals.map(\.itemID)) == ids.union(["00000001-1"]))
        #expect(try await CleanSessionStore(testHome: f.home, now: { date }).detail(id).dismissals == kept.dismissals)
    }

    @Test func aPlanThatWouldCostAKeepIsRefusedAndChangesNothing() async throws {
        let f = try Fixture()
        let date = Date(timeIntervalSince1970: 1_700_590_000)
        let store = CleanSessionStore(
            testHome: f.home, policy: CleanSessionRetentionPolicy(maxSessionFileBytes: Self.smallFile), now: { date })
        let first = numbered(1, objects: [0, 1], f.home, at: date)
        let id = try await store.create(with: first.plan, candidates: first.candidates, origin: .cli) { _ in }
        var number = 1
        var refusal: WholeError?
        var before = Data()
        while refusal == nil, number < 100 {
            number += 1
            before = try Data(contentsOf: f.sessionFile(id))
            let next = numbered(number, objects: [number * 2, number * 2 + 1], f.home, at: date)
            do {
                _ = try await store.recordPlan(
                    sessionID: id, plan: next.plan, candidates: next.candidates, origin: .cli)
            } catch { refusal = error }
        }
        #expect(refusal?.code == .replyTooLarge)
        #expect(try Data(contentsOf: f.sessionFile(id)) == before)

        // A full session still records a run, then keeps every object it lists.
        let last = numbered(number - 1, objects: [], f.home, at: date).plan.id
        _ = try await store.recordRun(
            sessionID: id, result: sampleRun(planID: last, skippedItemID: nil), measuredAt: date)
        let detail = try await store.detail(id)
        #expect(detail.candidates.count == (number - 1) * 2 && detail.runs.count == 1)
        let kept = try await store.dismiss(
            sessionID: id, itemIDs: detail.candidates.map(\.itemID), origin: .app)
        #expect(kept.dismissals.count == detail.candidates.count)
    }

    @Test func aFirstPlanIsStoredWithItsSessionOrNotAtAll() async throws {
        let date = Date(timeIntervalSince1970: 1_700_595_000)
        var failures = 0
        for failing in 1...64 {
            let f = try Fixture()
            let syncs = Mutex(0)
            let store = CleanSessionStore(
                testHome: f.home, now: { date },
                sync: { fd in
                    if syncs.withLock({
                        $0 += 1; return $0
                    }) == failing {
                        throw POSIXError(.EIO)
                    }
                    try DeletionFS.sync(fd)
                })
            let stored = Mutex<[String]>([])
            let first = numbered(1, objects: [0], f.home, at: date)
            var made: String?
            do {
                made = try await store.create(with: first.plan, candidates: first.candidates, origin: .cli) { id in
                    stored.withLock { $0.append(id) }
                }
            } catch { failures += 1 }
            #expect(stored.withLock { $0 } == (made.map { [$0] } ?? []))
            #expect(try await store.list().sessions.map(\.id) == (made.map { [$0] } ?? []))
            guard let made else { continue }
            #expect(try await store.detail(made).plans.map(\.planID) == [first.plan.id])
            break
        }
        #expect((3..<64).contains(failures))  // Every sync failed once, the last ones after the rename.

        let f = try Fixture()
        let tight = CleanSessionStore(
            testHome: f.home, policy: CleanSessionRetentionPolicy(maxSessionFileBytes: 2048), now: { date })
        let big = numbered(1, objects: Array(0..<9), f.home, at: date)
        await expect(.replyTooLarge) {
            _ = try await tight.create(with: big.plan, candidates: big.candidates, origin: .cli) { _ in }
        }
        #expect(try await tight.list().sessions.isEmpty)
    }

    @Test func aSessionPinnedWhileAPruneWaitsIsNotRemoved() async throws {
        let f = try Fixture()
        let clock = Mutex(Date(timeIntervalSince1970: 1_700_597_000))
        let live = Mutex(Set<String>())
        let store = CleanSessionStore(
            testHome: f.home, now: { clock.withLock { $0 } }, liveSessionIDs: { live.withLock { $0 } },
            lockTimeout: .seconds(30))
        let id = try await store.create(origin: .cli).id
        clock.withLock { $0 += 31 * 86_400 }
        let lock = open(f.sessionsDir().appendingPathComponent("lock").path, O_RDWR)
        try #require(lock >= 0)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX) == 0)
        let prune = Task { try await store.prune() }
        try await Task.sleep(for: .milliseconds(100))
        live.withLock { $0 = [id] }
        flock(lock, LOCK_UN)
        let report = try await prune.value
        #expect(report.removedIDs.isEmpty && report.pinnedLiveIDs == [id])
        #expect(try await store.detail(id).id == id)
    }

    @Test func impossibleOmittedCountsAreCorrupt() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let id = try await store.create(origin: .cli).id
        var json = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: f.sessionFile(id))) as? [String: Any])
        json["omitted"] = ["plans": -1, "runs": 0, "approvalRequests": 0, "candidates": 0, "skips": Int.max]
        try replace(f.sessionFile(id), with: JSONSerialization.data(withJSONObject: json))
        await expect(.cleanSessionCorrupt) { _ = try await store.detail(id) }
    }

    // MARK: - Bounded replies under IPC frame limit

    @Test func listAndDetailTrimToFitFrameAndReportOmittedCount() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_600_000)
        let clock = Mutex(t0)
        let writer = CleanSessionStore(testHome: f.home, now: { clock.withLock { $0 } })

        var ids: [String] = []
        for idx in 0..<8 {
            clock.withLock { $0 = t0.addingTimeInterval(Double(idx * 10)) }
            let created = try await writer.create(origin: .cli, unverifiedClientName: "client-\(idx)")
            ids.append(created.id)
        }

        // Tight frame budget (above worst-case escaped request-id overhead) forces list() to omit older sessions.
        let smallListLimit = 2400
        let boundedReader = CleanSessionStore(
            testHome: f.home, maxReplyBytes: smallListLimit, now: { clock.withLock { $0 } })
        let list = try await boundedReader.list()
        #expect(list.omittedCount > 0)
        #expect(list.sessions.count + list.omittedCount == 8)
        #expect(list.sessions.first?.id == ids.last)
        let encodedList = try FrameCodec.encode(
            .result(.init(id: "req", data: try WholeJSON.value(of: list))), maxPayloadBytes: smallListLimit)
        #expect(encodedList.count <= smallListLimit + 4)

        // Populate one session with many skips and verify detail() trims to fit with exact omittedCount.
        let targetID = try #require(ids.last)
        for idx in 0..<12 {
            let run = sampleRun(runID: "run-\(idx)", planID: "plan-\(idx)", origin: .cli, skippedItemID: "item-\(idx)")
            _ = try await writer.recordRun(sessionID: targetID, result: run, measuredAt: t0)
        }
        let smallDetailLimit = 3500
        let boundedDetailReader = CleanSessionStore(
            testHome: f.home, maxReplyBytes: smallDetailLimit, now: { clock.withLock { $0 } })
        let detail = try await boundedDetailReader.detail(targetID)
        #expect(detail.omittedCount > 0)
        let encodedDetail = try FrameCodec.encode(
            .result(.init(id: "req", data: try WholeJSON.value(of: detail))), maxPayloadBytes: smallDetailLimit)
        #expect(encodedDetail.count <= smallDetailLimit + 4)
        try f.sentinelSurvives()
    }

    // MARK: - Concurrent app + CLI updates & flavor isolation

    @Test func concurrentAppAndCLIUpdatesLoseNoActions() async throws {
        let f = try Fixture()
        let now = Date(timeIntervalSince1970: 1_700_700_000)
        let appStore = CleanSessionStore(testHome: f.home, now: { now })
        let cliStore = CleanSessionStore(testHome: f.home, now: { now })

        let session = try await appStore.create(origin: .app)
        let home = f.home
        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<6 {
                group.addTask {
                    let plan = self.samplePlan(id: "app-plan-\(idx)", checkedAt: now)
                    let cand = self.sampleCandidate(
                        home: home, itemID: "app-item-\(idx)", inode: UInt64(1000 + idx), measuredAt: now)
                    _ = try await appStore.recordPlan(
                        sessionID: session.id, plan: plan, candidates: [cand], origin: .app)
                }
                group.addTask {
                    let run = self.sampleRun(
                        runID: "cli-run-\(idx)", planID: "cli-plan-\(idx)", origin: .cli, skippedItemID: nil)
                    _ = try await cliStore.recordRun(sessionID: session.id, result: run, measuredAt: now)
                }
            }
            try await group.waitForAll()
        }

        let detail = try await appStore.detail(session.id)
        #expect(detail.plans.count == 6)
        #expect(detail.runs.count == 6)
        #expect(detail.candidates.count == 6)
        try f.sentinelSurvives()
    }

    @Test func flavorsAreIsolatedInSeparateSupportFolders() async throws {
        let f = try Fixture()
        let releaseStore = CleanSessionStore(testHome: f.home, flavor: .release)
        let debugStore = CleanSessionStore(testHome: f.home, flavor: .debug)

        let relSession = try await releaseStore.create(origin: .app)
        let dbgSession = try await debugStore.create(origin: .cli)

        #expect(try await releaseStore.list().sessions.map(\.id) == [relSession.id])
        #expect(try await debugStore.list().sessions.map(\.id) == [dbgSession.id])
        #expect(try Data(contentsOf: f.keyFile(flavor: .release)) != Data(contentsOf: f.keyFile(flavor: .debug)))
        try f.sentinelSurvives()
    }

    // MARK: - Adversarial storage

    private func replace(_ url: URL, with data: Data) throws {
        let other = url.deletingLastPathComponent().appendingPathComponent("replacement")
        try data.write(to: other)
        #expect(chmod(other.path, 0o600) == 0)
        #expect(rename(other.path, url.path) == 0)
    }

    private func expect(
        _ code: WholeError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void
    ) async {
        await #expect(sourceLocation: sourceLocation) {
            try await body()
        } throws: {
            ($0 as? WholeError)?.code == code
        }
    }

    @Test(arguments: [LOCK_EX, LOCK_SH]) func everyLockWaitIsBounded(held: Int32) async throws {
        let f = try Fixture()
        let session = try await CleanSessionStore(testHome: f.home).create(origin: .cli)
        let store = CleanSessionStore(testHome: f.home, lockTimeout: .milliseconds(100))
        let fd = open(f.sessionsDir().appendingPathComponent("lock").path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        #expect(flock(fd, held) == 0)

        let start = ContinuousClock.now
        await expect(.timeout) { _ = try await store.create(origin: .cli) }
        await expect(.timeout) { _ = try await store.prune() }
        if held == LOCK_EX {
            await expect(.timeout) { _ = try await store.list() }
            await expect(.timeout) { _ = try await store.detail(session.id) }
            await expect(.timeout) { _ = try await store.dismissalMatcher(for: session.id) }
        } else {
            #expect(try await store.detail(session.id).id == session.id)
        }
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(flock(fd, LOCK_UN) == 0)
        #expect(try await store.list().sessions.map(\.id) == [session.id])
    }

    @Test func missingLockIsAnErrorNotAnEmptyList() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let session = try await store.create(origin: .cli)
        try FileManager.default.removeItem(at: f.sessionsDir().appendingPathComponent("lock"))
        await expect(.cleanSessionStorageUnavailable) { _ = try await store.list() }
        await expect(.cleanSessionStorageUnavailable) { _ = try await store.detail(session.id) }
        _ = try await store.create(origin: .cli)
        #expect(try await store.list().sessions.count == 2)
    }

    @Test func pruneRemovesOnlyTheFileItRead() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let replaced = try await store.create(origin: .cli).id
        let rewritten = try await store.create(origin: .cli).id
        let linked = try await store.create(origin: .cli).id
        let same = try await store.create(origin: .cli).id
        let storage = CleanSessionStorage(home: f.home)
        try storage.locked(exclusive: true, create: false) { directory in
            let sessions = try [replaced, rewritten, linked, same].map {
                try storage.readSession(id: $0, in: directory.raw)
            }
            // Same bytes in another file, then other bytes of the same length in the same file, then a link.
            try replace(f.sessionFile(replaced), with: Data(contentsOf: f.sessionFile(replaced)))
            let handle = try FileHandle(forWritingTo: f.sessionFile(rewritten))
            try handle.write(contentsOf: Data(" ".utf8))
            try handle.close()
            try FileManager.default.removeItem(at: f.sessionFile(linked))
            try FileManager.default.createSymbolicLink(at: f.sessionFile(linked), withDestinationURL: f.sentinel)
            #expect(sessions.map { storage.removeUnchanged($0, in: directory.raw) } == [false, false, false, true])
        }
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(replaced).path))
        #expect(FileManager.default.fileExists(atPath: f.sessionFile(rewritten).path))
        #expect(!FileManager.default.fileExists(atPath: f.sessionFile(same).path))
        try f.sentinelSurvives()
    }

    @Test(arguments: ["destination", "destination-link", "temp"]) func writeNeverReplacesASwappedFile(
        _ target: String
    ) async throws {
        let f = try Fixture()
        let attack = Mutex<(@Sendable () throws -> Void)?>(nil)
        let store = CleanSessionStore(
            testHome: f.home,
            sync: { fd in
                let run = attack.withLock { value in
                    defer { value = nil }
                    return value
                }
                try run?()
                try DeletionFS.sync(fd)
            })
        let id = try await store.create(origin: .cli).id
        let file = f.sessionFile(id)
        let before = try Data(contentsOf: file)
        let directory = f.sessionsDir()
        let sentinel = f.sentinel
        // Runs inside the write, at the sync of its temporary file.
        attack.withLock {
            $0 = {
                let manager = FileManager.default
                let temp = try #require(
                    manager.contentsOfDirectory(atPath: directory.path).first { $0.hasPrefix(".tmp-") })
                let victim = target == "temp" ? directory.appendingPathComponent(temp) : file
                try manager.removeItem(at: victim)
                if target == "destination-link" {
                    try manager.createSymbolicLink(at: victim, withDestinationURL: sentinel)
                } else {
                    try Data("intruder".utf8).write(to: victim)
                    chmod(victim.path, 0o600)
                }
            }
        }
        await expect(.cleanSessionStorageUnavailable) {
            _ = try await store.recordRun(sessionID: id, result: sampleRun(), measuredAt: Date())
        }
        let temps = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0.hasPrefix(".tmp-")
        }
        if target == "temp" {
            #expect(try Data(contentsOf: file) == before)
            #expect(temps.count == 1)  // Not this write's file, so not its to remove.
        } else {
            #expect(try Data(contentsOf: file) == Data((target == "destination" ? "intruder" : "keep-me").utf8))
            #expect(temps.isEmpty)
        }
        try f.sentinelSurvives()
    }

    @Test func pruneRemovesOnlyItsOwnStaleTemporaryFiles() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        _ = try await store.create(origin: .cli)
        let stale = ".tmp-\(UUID().uuidString.lowercased())"
        let link = ".tmp-\(UUID().uuidString.lowercased())"
        for name in [stale, ".tmp-notes", "other.json"] {
            let url = f.sessionsDir().appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            #expect(chmod(url.path, 0o600) == 0)
        }
        try FileManager.default.createSymbolicLink(
            at: f.sessionsDir().appendingPathComponent(link), withDestinationURL: f.sentinel)
        #expect(try await store.prune().removedIDs.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: f.sessionsDir().path)
        #expect(!left.contains(stale))
        #expect(Set(left).isSuperset(of: [link, ".tmp-notes", "other.json"]))
        try f.sentinelSurvives()
    }

    @Test func failedPruneDoesNotReportAStoredActionAsFailed() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_800_000)
        let clock = Mutex(t0)
        let left = Mutex<Int?>(nil)
        let store = CleanSessionStore(
            testHome: f.home, now: { clock.withLock { $0 } },
            sync: { fd in
                let fail = left.withLock { value in
                    guard let count = value else { return false }
                    value = count - 1
                    return count <= 0
                }
                if fail { throw POSIXError(.EIO) }
                try DeletionFS.sync(fd)
            })
        let old = try await store.create(origin: .cli).id
        clock.withLock { $0 = t0.addingTimeInterval(20 * 86_400) }
        let id = try await store.create(origin: .cli).id
        clock.withLock { $0 = t0.addingTimeInterval(31 * 86_400) }
        left.withLock { $0 = 2 }  // The write's two syncs pass, the prune's fails.
        let detail = try await store.recordRun(sessionID: id, result: sampleRun(), measuredAt: t0)
        #expect(detail.runs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.sessionFile(old).path))
    }

    @Test func duplicateItemIDsOnDiskAreCorruptNotACrash() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let id = try await store.create(origin: .cli).id
        _ = try await store.recordPlan(
            sessionID: id, plan: samplePlan(checkedAt: Date()), candidates: [sampleCandidate(home: f.home)],
            origin: .cli)
        var object = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: f.sessionFile(id))) as? [String: Any])
        let candidates = try #require(object["candidates"] as? [Any])
        object["candidates"] = candidates + candidates
        try replace(f.sessionFile(id), with: JSONSerialization.data(withJSONObject: object))
        await expect(.cleanSessionCorrupt) {
            _ = try await store.dismiss(sessionID: id, itemIDs: ["item-1"], origin: .cli)
        }
    }

    // MARK: - Fixed private labels

    @Test func privateItemsKeepOnlyFixedLabelsWhateverTheCallerSays() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let id = try await store.create(origin: .cli).id
        let secret = "hidden-name"
        let cases: [(id: String, path: String, flagged: Bool, label: String)] = [
            ("forgot", "Downloads/\(secret)", false, "Old Downloads item"),
            ("case", "downloads/\(secret)", false, "Old Downloads item"),
            ("flagged", "Downloads/\(secret)", true, "Old Downloads item"),
            ("documents", "Documents/\(secret)", false, "Protected item"),
            ("only-flag", "Library/Caches/\(secret)", true, "Protected item"),
            ("dots", "Library/Caches/../../Documents/\(secret)", false, "Protected item"),
        ]
        var inputs = cases.map {
            sampleCandidate(
                home: f.home, itemID: $0.id, rule: "private-rule", label: secret, relativePath: $0.path,
                privateNames: $0.flagged, tier: .review, disposal: .trash)
        }
        var relative = inputs[0]
        relative.itemID = "relative"
        relative.path = "Downloads/\(secret)"
        inputs.append(relative)
        for index in inputs.indices { inputs[index].reasonApp = secret }
        let planned = try await store.recordPlan(
            sessionID: id, plan: samplePlan(checkedAt: Date()), candidates: inputs, origin: .cli)
        for value in cases {
            let candidate = try #require(planned.candidates.first { $0.itemID == value.id })
            #expect(candidate.label == value.label, "\(value.id)")
            #expect(candidate.identity.path == nil && candidate.identity.pathRedacted, "\(value.id)")
        }

        var run = sampleRun(skippedItemID: nil)
        run.items = ["forgot", "never-recorded"].map {
            CleanRunItem(
                id: $0, rule: "private-rule", label: secret, tier: .review, disposal: .trash, outcome: .skipped,
                reason: .appRunning, reasonApp: secret, estimatedBytes: 1)
        }
        let ran = try await store.recordRun(sessionID: id, result: run, measuredAt: Date())
        #expect(ran.skips.map(\.label) == ["Old Downloads item", "Protected item"])
        let dismissed = try await store.dismiss(sessionID: id, itemIDs: inputs.map(\.itemID), origin: .cli)
        #expect(Set(dismissed.dismissals.map(\.label)) == ["Old Downloads item", "Protected item"])

        let disk = try String(contentsOf: f.sessionFile(id), encoding: .utf8)
        let reply = String(decoding: try WholeJSON.makeEncoder().encode(dismissed), as: UTF8.self)
        #expect(!disk.contains(secret))
        #expect(!reply.contains(secret))
    }

    @Test func privateNamesAlreadyInAFileAreRedactedOnReadAndOnTheNextWrite() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let id = try await store.create(origin: .cli).id
        _ = try await store.recordPlan(
            sessionID: id, plan: samplePlan(checkedAt: Date()),
            candidates: [sampleCandidate(home: f.home, label: "Test Cache", relativePath: "Library/Caches/marker")],
            origin: .cli)
        // `JSONEncoder` may escape slashes, so match without them.
        let text = try String(contentsOf: f.sessionFile(id), encoding: .utf8)
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "Library/Caches/marker", with: "Downloads/hidden-name")
            .replacingOccurrences(of: "\"label\":\"Test Cache\"", with: "\"label\":\"hidden-name\"")
        try #require(text.components(separatedBy: "hidden-name").count == 3)
        try replace(f.sessionFile(id), with: Data(text.utf8))

        let candidate = try #require(try await store.detail(id).candidates.first)
        #expect(candidate.label == "Old Downloads item")
        #expect(candidate.identity.path == nil && candidate.identity.pathRedacted)
        _ = try await store.recordRun(sessionID: id, result: sampleRun(skippedItemID: nil), measuredAt: Date())
        #expect(try !String(contentsOf: f.sessionFile(id), encoding: .utf8).contains("hidden-name"))
    }

    // MARK: - Key loss and expiry

    @Test func lostKeyFailsClosedForOldKeepsButNeverBlocksNewSessions() async throws {
        let f = try Fixture()
        let store = CleanSessionStore(testHome: f.home)
        let id = try await store.create(origin: .cli).id
        let plan = samplePlan(checkedAt: Date())
        let candidates = [
            sampleCandidate(home: f.home, itemID: "kept"), sampleCandidate(home: f.home, itemID: "other", inode: 2),
        ]
        _ = try await store.recordPlan(sessionID: id, plan: plan, candidates: candidates, origin: .cli)
        _ = try await store.dismiss(sessionID: id, itemIDs: ["kept"], origin: .cli)
        try FileManager.default.removeItem(at: f.keyFile())

        func oldKeepsFail() async {
            await expect(.cleanSessionCorrupt) { _ = try await store.dismissalMatcher(for: id) }
            await expect(.cleanSessionCorrupt) {
                _ = try await store.recordPlan(sessionID: id, plan: plan, candidates: candidates, origin: .cli)
            }
            await expect(.cleanSessionCorrupt) {
                _ = try await store.dismiss(sessionID: id, itemIDs: ["other"], origin: .cli)
            }
        }
        await oldKeepsFail()
        #expect(!FileManager.default.fileExists(atPath: f.keyFile().path))
        // Another session makes a new key. The old keeps must not turn into "not dismissed".
        _ = try await store.create(origin: .cli)
        #expect(FileManager.default.fileExists(atPath: f.keyFile().path))
        await oldKeepsFail()

        // The session is still readable, and usable again once the user lets the old keep go.
        #expect(try await store.detail(id).dismissals.count == 1)
        _ = try await store.restoreDismissed(sessionID: id, itemIDs: ["kept"], origin: .cli)
        _ = try await store.recordPlan(sessionID: id, plan: plan, candidates: candidates, origin: .cli)
        _ = try await store.dismiss(sessionID: id, itemIDs: ["kept"], origin: .cli)
        let probe = CleanSessionIdentityProbe(
            rule: "test-cache", path: candidates[0].path, device: candidates[0].device, inode: candidates[0].inode,
            kind: .directory, createdSeconds: candidates[0].createdSeconds,
            createdNanoseconds: candidates[0].createdNanoseconds)
        #expect(try await store.dismissalMatcher(for: id).matches(probe))
    }

    @Test func expiredSessionsCannotBeRevivedAndUnknownOnesCreateNothing() async throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_700_900_000)
        let clock = Mutex(t0)
        let live = Mutex(Set<String>())
        let store = CleanSessionStore(
            testHome: f.home, now: { clock.withLock { $0 } }, liveSessionIDs: { live.withLock { $0 } })
        await expect(.cleanSessionNotFound) {
            _ = try await store.recordRun(sessionID: "abcdef123456", result: sampleRun(), measuredAt: t0)
        }
        await expect(.cleanSessionNotFound) {
            _ = try await store.recordPlan(
                sessionID: "abcdef123456", plan: samplePlan(checkedAt: t0), candidates: [], origin: .cli)
        }
        #expect(!FileManager.default.fileExists(atPath: f.sessionsDir().path))

        let id = try await store.create(origin: .cli).id
        _ = try await store.recordPlan(
            sessionID: id, plan: samplePlan(checkedAt: t0), candidates: [sampleCandidate(home: f.home)], origin: .cli)
        clock.withLock { $0 = t0.addingTimeInterval(30 * 86_400) }
        await expect(.cleanSessionNotFound) {
            _ = try await store.recordRun(sessionID: id, result: sampleRun(), measuredAt: t0)
        }
        await expect(.cleanSessionNotFound) {
            _ = try await store.dismiss(sessionID: id, itemIDs: ["item-1"], origin: .cli)
        }
        live.withLock { _ = $0.insert(id) }
        #expect(
            try await store.dismiss(sessionID: id, itemIDs: ["item-1"], origin: .cli).dismissals.count == 1)
    }
}
