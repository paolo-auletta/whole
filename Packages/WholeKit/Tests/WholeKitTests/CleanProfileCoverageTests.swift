import Darwin
import Foundation
import Testing

@testable import WholeKit

/// Synthetic fake-home fixture for cross-profile Clean coverage checks (#119, docs/research/CLEAN-COVERAGE.md, "Cross-profile fake-home checks").
/// Runs the shipped `Rules/catalog.json` and `CleanPlanner` entirely against an isolated `mkdtemp` home with injected
/// process, permission, and tool boundaries: zero real-home reads, zero permission prompts, zero live deletions.
private final class ProfileFixture: @unchecked Sendable {
    let disk: DeletionFixture
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var runningBundleIDs: [String]? = []
    var runningProcesses: [ProcessReading]? = []
    var singletonLinks: [String: CleanProcessCheck.Link] = [:]
    var fdaGranted = true
    var simulators: Data? = Data(#"{"devices":{}}"#.utf8)
    var runtimes: OwningToolReading = .missing
    var dockerPresent = false
    private var lockedDirectories: [String] = []

    init() throws {
        disk = try DeletionFixture()
    }

    deinit {
        for path in lockedDirectories { chmod(path, 0o700) }
    }

    var home: String { disk.home }

    /// Writes a synthetic file under the fake home and optionally backdates its modification time.
    func write(_ relativePath: String, bytes: Int = 12_000, ageDays: Double? = nil) throws {
        let fullPath = home + "/" + relativePath
        let url = URL(filePath: fullPath)
        try disk.directory(url.deletingLastPathComponent().path)
        try Data(repeating: 7, count: bytes).write(to: url)
        if let ageDays {
            let modified = now.addingTimeInterval(-ageDays * 86_400)
            try disk.fm.setAttributes([.modificationDate: modified], ofItemAtPath: fullPath)
        }
    }

    /// Creates an unreadable directory (`chmod 0`) under the fake home and restores permissions on teardown.
    /// Useful to verify that planning never opens or reads a folder (e.g., `.Trash` without FDA, or cloud placeholders).
    func lockDirectory(_ relativePath: String) throws {
        let fullPath = home + "/" + relativePath
        try disk.directory(fullPath)
        try #require(chmod(fullPath, 0) == 0)
        lockedDirectories.append(fullPath)
    }

    func planner() throws -> CleanPlanner {
        let runningBundleIDs = runningBundleIDs
        let runningProcesses = runningProcesses
        let singletonLinks = singletonLinks
        let fdaGranted = fdaGranted
        let simulators = simulators
        let runtimes = runtimes
        let dockerPresent = dockerPresent
        let now = now
        let disk = disk

        let sources = CleanProcessCheck.Sources(
            apps: {
                runningBundleIDs.map { ids in
                    .init(
                        ids.enumerated().map { index, bundleID in
                            RunningApp(
                                pid: Int32(100 + index), bundleID: bundleID, bundlePath: nil, name: nil,
                                policy: .regular)
                        })
                }
            },
            processes: { runningProcesses.map { .init($0) } },
            resolve: { .path($0) },
            fileIdentity: { _ in .missing },
            readlink: { path in singletonLinks[path] ?? .absent },
            probe: { _ in 0 },
            hostname: { "synthetic-mac" },
            protected: { _ in false })

        let matcher = CleanRuleMatcher(
            testHome: home,
            sources: sources,
            now: { now },
            simulators: { simulators },
            runtimes: { runtimes },
            exists: { path in dockerPresent && path == "/opt/homebrew/bin/docker" })

        return CleanPlanner(
            testHome: home,
            catalog: try ShippedCatalog.load(),
            matcher: matcher,
            dismissals: { withExtendedLifetime(disk) { [] } },
            canOpen: { _ in fdaGranted })
    }

    func plan(_ preset: CleanPreset = .balanced) async throws -> CleanPlan {
        let plans = CleanPlans(
            planner: try planner(),
            summaries: .init(load: { _ in nil }, save: { _ in }),
            capacity: 4,
            now: { [now] in now })
        return try await plans.plan(preset)
    }
}

/// Baseline acceptance checks across the six representative Mac profiles in `docs/research/CLEAN-COVERAGE.md`, "Cross-profile fake-home checks".
@Suite(.serialized) struct CleanProfileCoverageTests {
    // MARK: - Shared invariants

    private static let sampleSimulatorsJSON = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-17-0":[
          {"udid":"\(UUID().uuidString)","isAvailable":false,"dataPathSize":450000,"dataPath":"/Users/someone/secret-dev-sim"}
        ]}}
        """

    private static let sampleRuntimesJSON = """
        {"A":{"identifier":"A","sizeBytes":1200000,"path":"/Users/someone/secret-dev-runtime.dmg","state":"Ready"},
         "B":{"identifier":"B","sizeBytes":800000,"state":"Ready"}}
        """

    private func filePath(_ item: CleanPlanItem) -> String? {
        if case .file(let file) = item.target { return file.path }
        return nil
    }

    private func items(_ plan: CleanPlan, rule: String) -> [CleanPlanItem] {
        plan.items.filter { $0.rule == rule }
    }

    private func coverage(_ plan: CleanPlan, rule: String) throws -> CleanCoverage {
        try #require(plan.coverage.first { $0.rule == rule }, "missing coverage for \(rule)")
    }

    private func assertReportOnlyInvariants(_ plan: CleanPlan) {
        let reportRows = plan.items.filter { $0.disposal == .reportOnly }
        for item in reportRows {
            #expect(item.target == .informational, "\(item.rule)")
            #expect(item.tier == .review, "\(item.rule)")
            #expect(item.authorization == .none, "\(item.rule)")
            #expect(item.reason == .reportOnly, "\(item.rule)")
            #expect(!item.selected && !item.isExecutable, "\(item.rule)")
            #expect((item.reclaimableBytes == nil) == (item.sizeReason != nil), "\(item.rule)")
            #expect(item.explanation.guidance != nil, "\(item.rule)")
        }
        // Under Balanced, Review items are never selected.
        if plan.preset == .balanced {
            #expect(plan.totals.selected.reviewBytes == 0)
            #expect(plan.totals.selected.estimatedTrashedBytes == 0)
        }
        // Under any preset, Review items never have automatic authorization or permanent delete disposal.
        for item in plan.items where item.tier == .review {
            #expect(item.authorization != .automatic, "\(item.rule)")
            #expect(item.disposal != .delete, "\(item.rule)")
        }
    }

    private func assertNoTargetMatches(_ plan: CleanPlan, forbiddenSubstrings: [String]) {
        for item in plan.items {
            guard let path = filePath(item) else { continue }
            for forbidden in forbiddenSubstrings {
                #expect(!path.localizedCaseInsensitiveContains(forbidden), "\(item.rule) matched \(path)")
            }
        }
    }

    private func assertNeverSelectedAsSafe(_ plan: CleanPlan, protectedSubstrings: [String]) {
        for item in plan.items where item.tier == .safe || item.disposal == .delete || item.authorization == .automatic
        {
            guard let path = filePath(item) else { continue }
            for protected in protectedSubstrings {
                #expect(!path.localizedCaseInsensitiveContains(protected), "Safe item \(item.rule) matched \(path)")
            }
        }
    }

    private func assertNoPrivateDisclosure(_ plan: CleanPlan, home: String, secrets: [String]) throws {
        let encoder = WholeJSON.makeEncoder()
        // Saved summaries must never contain private user file names or the home path.
        let summaryJSON = String(decoding: try encoder.encode(CleanPlanSummary(plan)), as: UTF8.self)
        for token in secrets + [home] {
            #expect(!summaryJSON.contains(token), "summary disclosed \(token)")
        }
        // Informational rows must never contain user file names, home paths, or raw tool paths.
        let informationalJSON = String(
            decoding: try encoder.encode(plan.items.filter { $0.target == .informational }), as: UTF8.self)
        for token in secrets + [home] {
            #expect(!informationalJSON.contains(token), "informational row disclosed \(token)")
        }
    }

    private func assertFDADeniedBehavior(_ plan: CleanPlan, now: Date) throws {
        let trashCoverage = try coverage(plan, rule: "trash")
        #expect(trashCoverage.status == .needsPermission)
        #expect(!plan.complete)

        let trashRow = try #require(items(plan, rule: "trash").first)
        #expect(trashRow.reclaimableBytes == nil)
        #expect(trashRow.sizeReason == .needsPermission)
        #expect(!trashRow.selected && !trashRow.isExecutable)

        // When a summary has needsPermission coverage, presentation surfaces it rather than pretending clean.
        let presentation = CleanSummaryPresentation(
            preset: plan.preset, summary: CleanPlanSummary(plan), isChecking: false, failure: nil, now: now)
        if case .needsPermission(let count) = presentation.coverage {
            #expect(count >= 1)
        } else {
            Issue.record("Expected needsPermission coverage presentation, got \(presentation.coverage)")
        }
        #expect(presentation.showsPermissionsLink)
    }

    // MARK: - 1. Everyday profile

    @Test func everydayProfileClosedRunningAndFDADenied() async throws {
        let f = try ProfileFixture()
        // Browser caches (Chrome + Firefox positive controls, plus Safari non-developer data).
        try f.write("Library/Caches/Google/Chrome/Default/Cache/data_1", bytes: 24_000)
        try f.write("Library/Caches/Firefox/Profiles/everyday.default-release/cache2/entries/e1", bytes: 18_000)
        try f.write("Library/Caches/com.apple.Safari/Cache.db", bytes: 30_000)
        // Downloads (120-day old installer & PDF + 5-day recent file).
        try f.write("Downloads/old-installer-secret-everyday.dmg", bytes: 50_000, ageDays: 120)
        try f.write("Downloads/old-statement-secret-everyday.pdf", bytes: 20_000, ageDays: 120)
        try f.write("Downloads/fresh-receipt-secret-everyday.pdf", bytes: 15_000, ageDays: 5)
        // Trash, logs, Photos library, and iOS backups.
        try f.write(".Trash/trashed-photo-secret-everyday.jpg", bytes: 40_000)
        try f.write("Library/Logs/EverydayApp/diagnostic-secret-everyday.log", bytes: 16_000)
        try f.write("Pictures/Photos Library.photoslibrary/database/Photos.sqlite", bytes: 60_000)
        try f.write("Library/Application Support/MobileSync/Backup/device-1/Manifest.db", bytes: 40_000)
        try f.write("Library/Application Support/MobileSync/Backup/device-2/Manifest.db", bytes: 40_000)

        // Closed + FDA granted across Balanced and Deep.
        for preset in [CleanPreset.balanced, .deep] {
            let plan = try await f.plan(preset)
            assertReportOnlyInvariants(plan)
            assertNoTargetMatches(plan, forbiddenSubstrings: ["Photos Library.photoslibrary", "MobileSync/Backup"])
            assertNeverSelectedAsSafe(plan, protectedSubstrings: ["Downloads/", ".Trash/", "Library/Logs/"])
            try assertNoPrivateDisclosure(plan, home: f.home, secrets: ["secret-everyday"])

            // Positive controls: closed browser caches are Safe & selected; logs & trash are reportOnly.
            let chrome = try #require(items(plan, rule: "chrome-cache").first)
            let firefox = try #require(items(plan, rule: "firefox-cache").first)
            #expect(
                chrome.selected && chrome.isExecutable && chrome.tier == .safe && (chrome.reclaimableBytes ?? 0) > 0)
            #expect(
                firefox.selected && firefox.isExecutable && firefox.tier == .safe && (firefox.reclaimableBytes ?? 0) > 0
            )
            #expect((items(plan, rule: "user-logs").first?.reclaimableBytes ?? 0) > 0)
            #expect((items(plan, rule: "trash").first?.reclaimableBytes ?? 0) > 0)
            // Recent 5-day Downloads item is never selected under any preset.
            let recentSelected = plan.items.contains {
                $0.selected && (filePath($0)?.contains("fresh-receipt-secret-everyday.pdf") == true)
            }
            #expect(!recentSelected)
        }

        // Running browsers block their cache rules cleanly.
        f.runningBundleIDs = ["com.google.Chrome", "org.mozilla.firefox"]
        let runningPlan = try await f.plan(.deep)
        let runningChrome = try #require(items(runningPlan, rule: "chrome-cache").first)
        let runningFirefox = try #require(items(runningPlan, rule: "firefox-cache").first)
        #expect(runningChrome.reason == .appRunning && runningChrome.reasonApp == "Google Chrome")
        #expect(!runningChrome.selected && !runningChrome.isExecutable)
        #expect(runningFirefox.reason == .appRunning && runningFirefox.reasonApp == "Firefox")
        #expect(!runningFirefox.selected && !runningFirefox.isExecutable)
        #expect(runningPlan.totals.blocked.items >= 2)

        // FDA denied: Trash is not opened (verified by unreadable sentinel inside `.Trash`) and reports needsPermission.
        f.runningBundleIDs = []
        f.fdaGranted = false
        try f.lockDirectory(".Trash/unreadable-sentinel")
        let deniedPlan = try await f.plan(.balanced)
        try assertFDADeniedBehavior(deniedPlan, now: f.now)
        try assertNoPrivateDisclosure(deniedPlan, home: f.home, secrets: ["secret-everyday"])
        // Unprotected browser caches still plan normally without FDA.
        #expect(items(deniedPlan, rule: "chrome-cache").first?.selected == true)
    }

    // MARK: - 2. Office / student profile

    @Test func compilerCacheKeepsConfigurationAndSkipsActiveBuilds() async throws {
        let f = try ProfileFixture()
        for leaf in ["0/a/object", "f/1/index", "tmp/work", "ccache.conf", "other/notes"] {
            try f.write("Library/Caches/ccache/" + leaf)
        }
        try f.write(".ccache/0/a/object")
        let idle = try await f.plan()
        #expect(items(idle, rule: "ccache").filter(\.isExecutable).count == 2)
        assertNoTargetMatches(idle, forbiddenSubstrings: ["/.ccache/", "/tmp/work", "/ccache.conf", "/other/notes"])
        f.runningProcesses = [
            ProcessReading(
                pid: 779, uid: 501, name: "clang", path: "/usr/bin/clang", start: nil,
                footprintBytes: nil, cpuNanoseconds: nil)
        ]
        let active = try await f.plan()
        #expect(items(active, rule: "ccache").filter { !$0.selected && $0.reason == .appRunning }.count == 2)
        f.runningProcesses = nil
        let unknown = try await f.plan()
        #expect(items(unknown, rule: "ccache").filter { !$0.selected && $0.reason == .processUnknown }.count == 2)
    }

    @Test func desktopCachesAreIndependentAndExcludePersistentState() async throws {
        let f = try ProfileFixture()
        for app in ["discord", "Slack", "Code", "Unknown"] {
            for leaf in ["Cache", "Code Cache", "GPUCache", "IndexedDB", "Local Storage", "User"] {
                try f.write("Library/Application Support/\(app)/\(leaf)/data")
            }
        }
        try f.write("Library/Caches/Mozilla.sccache/ab/object")
        let idle = try await f.plan()
        for id in ["discord-web-cache", "slack-web-cache", "code-web-cache"] {
            #expect(items(idle, rule: id).filter(\.isExecutable).count == 3)
        }
        #expect(items(idle, rule: "sccache").first?.isExecutable == true)
        assertNoTargetMatches(idle, forbiddenSubstrings: ["/Unknown/", "/IndexedDB", "/Local Storage", "/User/"])
        f.runningBundleIDs = ["com.hnc.Discord"]
        f.singletonLinks[f.home + "/Library/Application Support/Slack/SingletonLock"] = .target("synthetic-mac-4242")
        let busy = try await f.plan()
        for id in ["discord-web-cache", "slack-web-cache"] {
            #expect(items(busy, rule: id).filter { !$0.selected && $0.reason == .appRunning }.count == 3)
        }
        #expect(items(busy, rule: "code-web-cache").filter(\.isExecutable).count == 3)
        #expect(busy.totals.eligible.safeBytes < idle.totals.eligible.safeBytes)
    }

    /// A helper can outlive its app or keep writing while the app quits, so it blocks the cache on its own.
    @Test(arguments: [
        (
            "vscode-cache", "Library/Caches/com.microsoft.VSCode/Cache.db", "Visual Studio Code",
            ["Code", "Code Helper", "Code Helper (Renderer)", "Code Helper (Plugin)"],
            ["code", "Code - Insiders", "Code - Insiders Helper", "Xcode", "CodeHelper"]
        ),
        (
            "chrome-cache", "Library/Caches/Google/Chrome/Default/Cache/data", "Google Chrome",
            ["Google Chrome Helper", "Google Chrome Helper (Renderer)"],
            ["Google Chrome Canary Helper", "Google Chrome Beta Helper", "Chromium Helper", "Browser Helper"]
        ),
        (
            "brave-cache", "Library/Caches/BraveSoftware/Brave-Browser/Default/Cache/data", "Brave Browser",
            ["Brave Browser Helper", "Brave Browser Helper (GPU)"],
            ["Brave Browser Beta Helper", "Brave Browser Nightly Helper", "Browser Helper"]
        ),
        (
            "arc-cache", "Library/Caches/Arc/User Data/Default/Cache/data", "Arc",
            // Arc names its helpers "Browser Helper"; older versions used "Arc Helper".
            ["Browser Helper", "Browser Helper (Renderer)", "Arc Helper", "Arc Helper (Renderer)"],
            ["Archive Utility", "ArcHelper", "Brave Browser Helper", "Google Chrome Helper"]
        ),
        (
            "edge-cache", "Library/Caches/Microsoft Edge/Default/Cache/data", "Microsoft Edge",
            // The kernel's 15-byte name can't tell Edge Beta from an Edge helper, so it blocks too.
            ["Microsoft Edge Helper", "Microsoft Edge Helper (Renderer)", "Microsoft Edge Beta"],
            ["MicrosoftEdgeUpdate", "Microsoft Excel", "Microsoft Teams WebView Helper"]
        ),
        (
            "firefox-cache", "Library/Caches/Firefox/Profiles/everyday.default-release/cache2/entries/e", "Firefox",
            ["plugin-container"], ["plugin-host", "container", "pluginkit"]
        ),
    ])
    func browserAndEditorHelpersBlockTheirCaches(
        rule: String, cache: String, app: String, blocking: [String], unrelated: [String]
    ) async throws {
        let f = try ProfileFixture()
        try f.write(cache)
        func item(_ name: String, hasPath: Bool) async throws -> CleanPlanItem {
            f.runningProcesses = [
                ProcessReading(
                    pid: 779, uid: 501, name: String(name.prefix(15)), path: hasPath ? "/synthetic/\(name)" : nil,
                    start: nil, footprintBytes: nil, cpuNanoseconds: nil)
            ]
            return try #require(items(try await f.plan(), rule: rule).first)
        }
        for hasPath in [true, false] {
            for name in blocking {
                let found = try await item(name, hasPath: hasPath)
                #expect(
                    !found.selected && !found.isExecutable && found.reason == .appRunning && found.reasonApp == app,
                    "\(name), path: \(hasPath)")
            }
            for name in unrelated {
                let found = try await item(name, hasPath: hasPath)
                #expect(found.selected && found.isExecutable, "\(name), path: \(hasPath)")
            }
        }
    }

    @Test func editorCacheRespectsItsSingletonLock() async throws {
        let f = try ProfileFixture()
        try f.write("Library/Caches/com.microsoft.VSCode/Cache.db")
        let lock = f.home + "/Library/Application Support/Code/SingletonLock"
        for (link, reason) in [
            (CleanProcessCheck.Link.target("synthetic-mac-4242"), CleanPlanItem.Reason.appRunning),
            (.target("other-mac-4242"), .processUnknown), (.unreadable, .processUnknown),
        ] {
            f.singletonLinks[lock] = link
            let found = try #require(items(try await f.plan(), rule: "vscode-cache").first)
            #expect(!found.selected && !found.isExecutable && found.reason == reason)
        }
    }

    @Test func officeStudentProfileProtectsDocumentsDesktopAndHandlesProcessStates() async throws {
        let f = try ProfileFixture()
        // User-owned Documents & Desktop (Never) + old Downloads.
        try f.write("Documents/thesis-secret-office.pdf", bytes: 80_000, ageDays: 120)
        try f.write("Desktop/quarterly-deck-secret-office.key", bytes: 60_000, ageDays: 120)
        try f.write("Downloads/lecture-slides-secret-office.zip", bytes: 45_000, ageDays: 100)
        // Browser caches (Brave + Microsoft Edge + Firefox positive controls, plus untouched Edge sibling data).
        try f.write("Library/Caches/BraveSoftware/Brave-Browser/Default/Cache/data_0", bytes: 20_000)
        try f.write("Library/Caches/Microsoft Edge/Default/Cache/data_0", bytes: 24_000)
        try f.write("Library/Caches/Microsoft Edge/Profile 2/Code Cache/js/script_0", bytes: 18_000)
        try f.write("Library/Caches/Microsoft Edge/Default/Storage/offline-secret-office.db", bytes: 12_000)
        try f.write("Library/Application Support/Microsoft Edge/Default/Cookies", bytes: 8_000)
        try f.write("Library/Caches/Firefox/Profiles/stud1234.default/cache2/entries/e1", bytes: 16_000)
        // Communication/office app caches (non-developer data, including an active lock/socket marker).
        try f.write("Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0", bytes: 25_000)
        try f.write("Library/Caches/com.tinyspeck.slackmacgap/Cache/ipc.sock", bytes: 64)
        try f.write("Library/Caches/us.zoom.xos/data/cache.bin", bytes: 22_000)
        // Trash & logs.
        try f.write(".Trash/old-essay-secret-office.docx", bytes: 30_000)
        try f.write("Library/Logs/OfficeApp/crash-secret-office.log", bytes: 14_000)

        // Closed + FDA granted.
        for preset in [CleanPreset.balanced, .deep] {
            let plan = try await f.plan(preset)
            assertReportOnlyInvariants(plan)
            assertNoTargetMatches(
                plan,
                forbiddenSubstrings: [
                    "/Documents/", "/Desktop/", "Application Support/Microsoft Edge", "Microsoft Edge/Default/Storage",
                ])
            assertNeverSelectedAsSafe(plan, protectedSubstrings: ["Downloads/", ".Trash/", "Library/Logs/"])
            try assertNoPrivateDisclosure(plan, home: f.home, secrets: ["secret-office"])

            #expect(items(plan, rule: "brave-cache").first?.selected == true)
            let edgeItems = items(plan, rule: "edge-cache")
            #expect(edgeItems.count == 2)
            #expect(
                edgeItems.allSatisfy {
                    $0.selected && $0.isExecutable && $0.tier == .safe && ($0.reclaimableBytes ?? 0) > 0
                })
            #expect(items(plan, rule: "firefox-cache").first?.selected == true)
            #expect((items(plan, rule: "user-logs").first?.reclaimableBytes ?? 0) > 0)
            #expect((items(plan, rule: "trash").first?.reclaimableBytes ?? 0) > 0)
        }

        // Running Brave and Edge (via live SingletonLock) block their caches while Firefox stays eligible.
        f.singletonLinks[f.home + "/Library/Application Support/BraveSoftware/Brave-Browser/SingletonLock"] =
            .target("synthetic-mac-4242")
        f.singletonLinks[f.home + "/Library/Application Support/Microsoft Edge/SingletonLock"] =
            .target("synthetic-mac-4343")
        let runningPlan = try await f.plan(.balanced)
        let braveRunning = try #require(items(runningPlan, rule: "brave-cache").first)
        #expect(braveRunning.reason == .appRunning && braveRunning.reasonApp == "Brave Browser")
        #expect(!braveRunning.selected && !braveRunning.isExecutable)
        let edgeRunning = items(runningPlan, rule: "edge-cache")
        #expect(
            edgeRunning.count == 2
                && edgeRunning.allSatisfy {
                    $0.reason == .appRunning && $0.reasonApp == "Microsoft Edge" && !$0.selected && !$0.isExecutable
                })
        #expect(items(runningPlan, rule: "firefox-cache").first?.selected == true)

        // Unknown process state fails closed for guarded rules.
        f.singletonLinks = [:]
        f.runningBundleIDs = nil
        let unknownPlan = try await f.plan(.deep)
        let braveUnknown = try #require(items(unknownPlan, rule: "brave-cache").first)
        let edgeUnknown = items(unknownPlan, rule: "edge-cache")
        let firefoxUnknown = try #require(items(unknownPlan, rule: "firefox-cache").first)
        #expect(braveUnknown.reason == .processUnknown && !braveUnknown.selected && !braveUnknown.isExecutable)
        #expect(
            edgeUnknown.count == 2
                && edgeUnknown.allSatisfy { $0.reason == .processUnknown && !$0.selected && !$0.isExecutable })
        #expect(firefoxUnknown.reason == .processUnknown && !firefoxUnknown.selected && !firefoxUnknown.isExecutable)

        // FDA denied.
        f.runningBundleIDs = []
        f.fdaGranted = false
        let deniedPlan = try await f.plan(.balanced)
        try assertFDADeniedBehavior(deniedPlan, now: f.now)
        try assertNoPrivateDisclosure(deniedPlan, home: f.home, secrets: ["secret-office"])
        let edgeDenied = items(deniedPlan, rule: "edge-cache")
        #expect(edgeDenied.count == 2 && edgeDenied.allSatisfy { $0.selected })
    }

    // MARK: - 3. Creative profile

    @Test func creativeProfileProtectsMediaLibrariesAndReportsHonestFDADeniedState() async throws {
        let f = try ProfileFixture()
        // Managed media libraries, Photos (Never), exports (45-day & 5-day), and creative app cache.
        try f.write("Movies/ProjectA/raw-footage-secret-creative.mov", bytes: 120_000, ageDays: 90)
        try f.write("Music/Music/Media.localized/album-secret-creative.m4a", bytes: 90_000, ageDays: 90)
        try f.write("Pictures/Studio Library.photoslibrary/originals/img-secret-creative.raw", bytes: 100_000)
        try f.write("Exports/final-cut-secret-creative.mov", bytes: 80_000, ageDays: 45)
        try f.write("Exports/wip-render-secret-creative.mov", bytes: 80_000, ageDays: 5)
        try f.write("Downloads/stock-pack-secret-creative.zip", bytes: 60_000, ageDays: 120)
        try f.write("Library/Caches/com.adobe.AfterEffects/DiskCache/frame001.cfa", bytes: 50_000)
        try f.write("Library/Logs/CreativeApp/render-secret-creative.log", bytes: 18_000)
        try f.write(".Trash/discarded-take-secret-creative.mov", bytes: 45_000)

        // Closed & running creative app + FDA granted.
        for running in [[String](), ["com.adobe.AfterEffects"]] {
            f.runningBundleIDs = running
            for preset in [CleanPreset.balanced, .deep] {
                let plan = try await f.plan(preset)
                assertReportOnlyInvariants(plan)
                assertNoTargetMatches(plan, forbiddenSubstrings: ["Studio Library.photoslibrary"])
                assertNeverSelectedAsSafe(
                    plan, protectedSubstrings: ["/Movies/", "/Music/", "/Pictures/", "/Exports/", "Downloads/"])
                try assertNoPrivateDisclosure(plan, home: f.home, secrets: ["secret-creative"])

                // Positive controls: logs and trash report sizes without being selected.
                #expect((items(plan, rule: "user-logs").first?.reclaimableBytes ?? 0) > 0)
                #expect((items(plan, rule: "trash").first?.reclaimableBytes ?? 0) > 0)
                // Recent 5-day export is never selected.
                let recentExportSelected = plan.items.contains {
                    $0.selected && (filePath($0)?.contains("wip-render-secret-creative.mov") == true)
                }
                #expect(!recentExportSelected)
            }
        }

        // A denied Trash read affects report-only coverage. Safe rules still completed independently.
        f.runningBundleIDs = []
        f.fdaGranted = false
        let deniedPlan = try await f.plan(.balanced)
        try assertFDADeniedBehavior(deniedPlan, now: f.now)
        try assertNoPrivateDisclosure(deniedPlan, home: f.home, secrets: ["secret-creative"])
        if deniedPlan.totals.eligible.safeBytes == 0 {
            let view = CleanSummaryPresentation(
                preset: .balanced, summary: CleanPlanSummary(deniedPlan), isChecking: false, failure: nil, now: f.now)
            #expect(view.safeAvailability == .complete)
            #expect(view.readyText == "0 B")
            #expect(view.partialNotice != nil)
            #expect(!(view.note ?? "").lowercased().contains("nothing"))
        }
    }

    // MARK: - 4. Gaming profile

    @Test func gamingProfileProtectsSteamAndAppBundles() async throws {
        let f = try ProfileFixture()
        // Steam library, standalone app bundle, and old installer in Downloads.
        try f.write(
            "Library/Application Support/Steam/steamapps/common/ExampleGame/pak0-secret-gaming.bin", bytes: 120_000)
        try f.write("Applications/ExampleGame.app/Contents/MacOS/ExampleGame", bytes: 80_000)
        try f.write("Downloads/game-installer-secret-gaming.dmg", bytes: 60_000, ageDays: 110)
        // Browser cache positive control (Arc).
        try f.write("Library/Caches/Arc/User Data/Default/Cache/data_0", bytes: 24_000)
        try f.write("Library/Logs/Steam/bootstrap-secret-gaming.log", bytes: 15_000)
        try f.write(".Trash/old-mod-secret-gaming.zip", bytes: 35_000)

        // Closed + FDA granted.
        for preset in [CleanPreset.balanced, .deep] {
            let plan = try await f.plan(preset)
            assertReportOnlyInvariants(plan)
            assertNoTargetMatches(plan, forbiddenSubstrings: ["Application Support/Steam", "ExampleGame.app"])
            assertNeverSelectedAsSafe(plan, protectedSubstrings: ["Downloads/", "Steam", ".app/"])
            try assertNoPrivateDisclosure(plan, home: f.home, secrets: ["secret-gaming"])

            let arc = try #require(items(plan, rule: "arc-cache").first)
            #expect(arc.selected && arc.isExecutable && arc.tier == .safe && (arc.reclaimableBytes ?? 0) > 0)
            #expect((items(plan, rule: "user-logs").first?.reclaimableBytes ?? 0) > 0)
            #expect((items(plan, rule: "trash").first?.reclaimableBytes ?? 0) > 0)
        }

        // Running Arc blocks arc-cache.
        f.runningBundleIDs = ["company.thebrowser.Browser"]
        let runningPlan = try await f.plan(.deep)
        let runningArc = try #require(items(runningPlan, rule: "arc-cache").first)
        #expect(runningArc.reason == .appRunning && runningArc.reasonApp == "Arc")
        #expect(!runningArc.selected && !runningArc.isExecutable)

        // FDA denied.
        f.runningBundleIDs = []
        f.fdaGranted = false
        let deniedPlan = try await f.plan(.balanced)
        try assertFDADeniedBehavior(deniedPlan, now: f.now)
        try assertNoPrivateDisclosure(deniedPlan, home: f.home, secrets: ["secret-gaming"])
    }

    // MARK: - 5. Developer profile

    @Test func developerProfileMatchesShippedDevCachesRespectsKeepNewestAndHandlesRunningAndToolFailures() async throws
    {
        let f = try ProfileFixture()
        // Shipped Safe developer caches (positive controls).
        try f.write(
            "Library/Developer/Xcode/DerivedData/Whole-aaaaaaaaaaaaaaaaaaaaaaaaaaaa/Build/Products/Debug/app.o",
            bytes: 32_000)
        try f.write("Library/Developer/Xcode/Products/Test.xctestproducts", bytes: 24_000)
        try f.write("Library/Caches/com.apple.dt.Xcode/cache.bin", bytes: 20_000)
        for version in ["16.4", "17.2", "18.0", "18.1"] {
            try f.write("Library/Developer/Xcode/iOS DeviceSupport/\(version)/Symbols/lib.dylib", bytes: 18_000)
        }
        try f.write("Library/Caches/com.microsoft.VSCode/Cache/data_0", bytes: 18_000)
        try f.write("Library/Caches/pip/http-v2/pkg.whl", bytes: 16_000)
        try f.write("Library/Caches/Yarn/v6/pkg.tgz", bytes: 16_000)
        try f.write("Library/Caches/go-build/00/0001-a", bytes: 20_000)
        try f.write(".npm/_cacache/content-v2/sha512/aa/bb", bytes: 20_000)
        try f.write("Library/Caches/Google/Chrome/Default/Cache/data_0", bytes: 16_000)
        // Excluded/rejected developer caches + Review/Never developer data.
        try f.write("go/pkg/mod/example.com/pkg@v1.0.0/go.mod", bytes: 12_000)
        try f.write(".npm/_npx/deadbeef/index.js", bytes: 12_000)
        try f.write(".npm/_logs/debug-secret-dev.log", bytes: 12_000)
        try f.write("Library/Caches/Homebrew/downloads/tool.tar.gz", bytes: 20_000)
        try f.write("Library/Developer/Xcode/Archives/2026-10-01/App-secret-dev.xcarchive/Info.plist", ageDays: 45)
        try f.write("Projects/stale-app/package.json", bytes: 200, ageDays: 45)
        try f.write("Projects/stale-app/node_modules/leftpad/index.js", bytes: 25_000, ageDays: 45)
        try f.write("Projects/active-app/package.json", bytes: 200, ageDays: 5)
        try f.write("Projects/active-app/node_modules/fresh/index.js", bytes: 25_000, ageDays: 5)
        try f.write(".claude/projects/session-secret-dev.jsonl", bytes: 20_000)
        // Report-only sources: logs, trash, simulators, runtimes, docker.
        try f.write("Library/Logs/Xcode/build-secret-dev.log", bytes: 14_000)
        try f.write(".Trash/old-build-secret-dev.zip", bytes: 22_000)
        f.simulators = Data(Self.sampleSimulatorsJSON.utf8)
        f.runtimes = .data(Data(Self.sampleRuntimesJSON.utf8))
        f.dockerPresent = true

        // Closed + FDA granted.
        let plan = try await f.plan(.balanced)
        assertReportOnlyInvariants(plan)
        assertNoTargetMatches(
            plan, forbiddenSubstrings: ["/.claude/", "/go/pkg/mod/", ".npm/_npx", ".npm/_logs", "/Homebrew/"])
        assertNeverSelectedAsSafe(plan, protectedSubstrings: ["Xcode/Archives/", "node_modules/"])
        try assertNoPrivateDisclosure(plan, home: f.home, secrets: ["secret-dev", "/Users/someone"])

        // Positive controls: shipped Safe rules match and are selected.
        for ruleID in [
            "vscode-cache", "pip-cache", "yarn-cache", "npm-cache", "go-build-cache", "chrome-cache",
            "xcode-derived-data", "xcode-products", "xcode-cache",
        ] {
            let matched = items(plan, rule: ruleID)
            #expect(!matched.isEmpty, "expected positive control match for \(ruleID)")
            #expect(matched.allSatisfy { $0.selected && $0.isExecutable && $0.tier == .safe }, "\(ruleID)")
        }

        // DeviceSupport keeps the newest 2 versions (18.0, 18.1) and selects older ones (16.4, 17.2).
        let deviceSupport = items(plan, rule: "xcode-device-support")
        let selectedVersions = deviceSupport.filter(\.selected).compactMap { filePath($0) }
        let keptVersions = deviceSupport.filter { $0.reason == .keptNewest }.compactMap { filePath($0) }
        #expect(selectedVersions.contains { $0.hasSuffix("/16.4") })
        #expect(selectedVersions.contains { $0.hasSuffix("/17.2") })
        #expect(keptVersions.contains { $0.hasSuffix("/18.0") })
        #expect(keptVersions.contains { $0.hasSuffix("/18.1") })
        #expect(deviceSupport.filter { $0.reason == .keptNewest }.allSatisfy { !$0.selected && !$0.isExecutable })

        // Active project node_modules is never selected.
        #expect(!plan.items.contains { $0.selected && (filePath($0)?.contains("Projects/active-app") == true) })

        // Report-only positive controls.
        #expect(items(plan, rule: "unavailable-simulators").first?.reclaimableBytes == 450_000)
        #expect(items(plan, rule: "simulator-runtimes").first?.reclaimableBytes == 2_000_000)
        let dockerRow = try #require(items(plan, rule: "docker").first)
        #expect(dockerRow.reclaimableBytes == nil && dockerRow.sizeReason == .notMeasured)
        #expect((items(plan, rule: "user-logs").first?.reclaimableBytes ?? 0) > 0)
        #expect((items(plan, rule: "trash").first?.reclaimableBytes ?? 0) > 0)

        // Running Xcode, VS Code, Python, and gopls block their rules while Yarn, npm, and Chrome stay selected.
        f.runningBundleIDs = ["com.apple.dt.Xcode", "com.microsoft.VSCode"]
        f.runningProcesses = [
            ProcessReading(
                pid: 777, uid: 501, name: "python3", path: "/usr/bin/python3", start: nil,
                footprintBytes: nil, cpuNanoseconds: nil),
            ProcessReading(
                pid: 778, uid: 501, name: "gopls", path: "/opt/homebrew/bin/gopls", start: nil,
                footprintBytes: nil, cpuNanoseconds: nil),
        ]
        let runningPlan = try await f.plan(.deep)
        for ruleID in ["xcode-derived-data", "xcode-products", "xcode-cache"] {
            let rows = items(runningPlan, rule: ruleID)
            #expect(
                !rows.isEmpty && rows.allSatisfy { $0.reason == .appRunning && $0.reasonApp == "Xcode" && !$0.selected }
            )
        }
        #expect(items(runningPlan, rule: "vscode-cache").allSatisfy { $0.reason == .appRunning && !$0.selected })
        #expect(items(runningPlan, rule: "pip-cache").allSatisfy { $0.reason == .appRunning && !$0.selected })
        #expect(
            items(runningPlan, rule: "go-build-cache").allSatisfy {
                $0.reason == .appRunning && $0.reasonApp == "Go language server" && !$0.selected
            })
        #expect(items(runningPlan, rule: "yarn-cache").allSatisfy { $0.selected })
        #expect(items(runningPlan, rule: "npm-cache").allSatisfy { $0.selected })
        #expect(items(runningPlan, rule: "chrome-cache").allSatisfy { $0.selected })

        // Running Node.js blocks npm-cache and yarn-cache while go-build-cache stays selected.
        f.runningBundleIDs = []
        f.runningProcesses = [
            ProcessReading(
                pid: 779, uid: 501, name: "node", path: "/opt/homebrew/bin/node", start: nil,
                footprintBytes: nil, cpuNanoseconds: nil)
        ]
        let nodePlan = try await f.plan(.deep)
        #expect(
            items(nodePlan, rule: "npm-cache").allSatisfy {
                $0.reason == .appRunning && $0.reasonApp == "Node.js" && !$0.selected
            })
        #expect(items(nodePlan, rule: "yarn-cache").allSatisfy { $0.reason == .appRunning && !$0.selected })
        #expect(items(nodePlan, rule: "go-build-cache").allSatisfy { $0.selected })

        // Failed simctl yields nil sizes (never 0) and unreadable coverage.
        f.runningBundleIDs = []
        f.runningProcesses = []
        f.simulators = nil
        f.runtimes = .failed
        let failedToolsPlan = try await f.plan(.balanced)
        for ruleID in ["unavailable-simulators", "simulator-runtimes"] {
            let row = try #require(items(failedToolsPlan, rule: ruleID).first)
            #expect(row.reclaimableBytes == nil && row.sizeReason == .readFailed)
            #expect(try coverage(failedToolsPlan, rule: ruleID).status == .unreadable)
        }
        #expect(!failedToolsPlan.complete)

        // FDA denied.
        f.simulators = Data(Self.sampleSimulatorsJSON.utf8)
        f.runtimes = .data(Data(Self.sampleRuntimesJSON.utf8))
        f.fdaGranted = false
        let deniedPlan = try await f.plan(.balanced)
        try assertFDADeniedBehavior(deniedPlan, now: f.now)
        try assertNoPrivateDisclosure(deniedPlan, home: f.home, secrets: ["secret-dev", "/Users/someone"])
        #expect(items(deniedPlan, rule: "go-build-cache").first?.selected == true)
        #expect(items(deniedPlan, rule: "npm-cache").first?.selected == true)
    }

    // MARK: - 6. Cloud-heavy profile

    @Test func cloudHeavyProfileNeverReadsOrSelectsCloudRoots() async throws {
        let f = try ProfileFixture()
        // iCloud Drive & CloudStorage placeholders + synced Documents/Desktop.
        try f.write("Library/Mobile Documents/com~apple~CloudDocs/taxes-secret-cloud.pdf", bytes: 40_000)
        try f.write("Library/CloudStorage/GoogleDrive-fake/My Drive/contract-secret-cloud.pdf", bytes: 40_000)
        try f.write("Library/CloudStorage/OneDrive-fake/Shared/roadmap-secret-cloud.xlsx", bytes: 40_000)
        try f.write("Documents/synced-doc-secret-cloud.pages", bytes: 30_000)
        try f.write("Desktop/synced-note-secret-cloud.txt", bytes: 20_000)
        // Unreadable cloud placeholder dirs: if planning ever descended into them, it would surface an error or hang.
        try f.lockDirectory("Library/Mobile Documents/com~apple~CloudDocs/online-only")
        try f.lockDirectory("Library/CloudStorage/GoogleDrive-fake/online-only")
        // Local browser cache (positive control), old local download, logs, and trash.
        try f.write("Library/Caches/Google/Chrome/Default/Cache/data_0", bytes: 22_000)
        try f.write("Downloads/local-archive-secret-cloud.zip", bytes: 50_000, ageDays: 120)
        try f.write("Library/Logs/CloudApp/sync-secret-cloud.log", bytes: 14_000)
        try f.write(".Trash/local-trash-secret-cloud.txt", bytes: 20_000)

        // Closed + FDA granted.
        for preset in [CleanPreset.balanced, .deep] {
            let plan = try await f.plan(preset)
            assertReportOnlyInvariants(plan)
            #expect(plan.complete)
            assertNoTargetMatches(
                plan, forbiddenSubstrings: ["Mobile Documents", "CloudStorage", "/Documents/", "/Desktop/"])
            assertNeverSelectedAsSafe(plan, protectedSubstrings: ["Downloads/", ".Trash/", "Library/Logs/"])
            try assertNoPrivateDisclosure(plan, home: f.home, secrets: ["secret-cloud"])

            let chrome = try #require(items(plan, rule: "chrome-cache").first)
            #expect(
                chrome.selected && chrome.isExecutable && chrome.tier == .safe && (chrome.reclaimableBytes ?? 0) > 0)
            #expect((items(plan, rule: "user-logs").first?.reclaimableBytes ?? 0) > 0)
            #expect((items(plan, rule: "trash").first?.reclaimableBytes ?? 0) > 0)
        }

        // Running Chrome blocks chrome-cache.
        f.runningBundleIDs = ["com.google.Chrome"]
        let runningPlan = try await f.plan(.deep)
        let runningChrome = try #require(items(runningPlan, rule: "chrome-cache").first)
        #expect(runningChrome.reason == .appRunning && runningChrome.reasonApp == "Google Chrome")
        #expect(!runningChrome.selected && !runningChrome.isExecutable)

        // FDA denied.
        f.runningBundleIDs = []
        f.fdaGranted = false
        let deniedPlan = try await f.plan(.balanced)
        try assertFDADeniedBehavior(deniedPlan, now: f.now)
        try assertNoPrivateDisclosure(deniedPlan, home: f.home, secrets: ["secret-cloud"])
    }
}
