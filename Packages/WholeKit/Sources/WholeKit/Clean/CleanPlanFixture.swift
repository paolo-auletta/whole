#if DEBUG
    import Darwin
    import Foundation
    import Synchronization

    /// A made-up home folder with one of everything a plan can show, for trying the commands and the review before the
    /// Review rules exist (#46, #47). Absent from Release.
    ///
    /// Each fixture owns a new private temporary home for the lifetime of its planner. Its chokepoint is always dry.
    public enum CleanPlanFixture {
        public static let runningApp = "Example Browser"
        /// A line separator and a check mark, to look like a second, safe row in a terminal.
        static let disguisedName = "Invoice.pdf\u{2028}✓ Safe item"

        public static func make(summaries: CleanPlanSummaryStore) throws -> CleanPlans {
            let home = try makeHome()
            return CleanPlans(
                planner: planner(home: home), summaries: summaries, sessions: CleanSessions(testHome: home.path))
        }

        /// Runs the plans `make` gives, always dry and with its log and receipts in their made-up home.
        public static func engine(for plans: CleanPlans) -> CleanEngine {
            let home = plans.planner.home
            return CleanEngine(
                chokepoint: DeletionChokepoint(
                    testHome: home, live: false, logging: true, receipts: DeletionReceipts(home: home)))
        }

        final class Home: Sendable {
            let path: String
            private let id = UUID()

            fileprivate init(path: String, root: DeletionFD, unreadable: DeletionFD) {
                self.path = path
                Self.active.withLock { $0[id] = Contents(path: path, root: root, unreadable: unreadable) }
            }

            deinit {
                Self.active.withLock { homes in
                    if let contents = homes.removeValue(forKey: id) { contents.remove() }
                }
            }

            private struct Contents: Sendable {
                let path: String
                let root: DeletionFD
                let unreadable: DeletionFD

                func remove() {
                    // Restore access through the original descriptor even if the name now points elsewhere.
                    fchmod(unreadable.raw, 0o700)
                    Home.remove(path, root: root)
                }
            }

            private static let active = Mutex<[UUID: Contents]>([:])
            // AppKit can exit with its plan service still alive.
            fileprivate static let exitCleanup = atexit {
                Home.active.withLock { homes in
                    for contents in homes.values { contents.remove() }
                    homes.removeAll()
                }
            }

            fileprivate static func remove(_ path: String, root: DeletionFD) {
                var info = stat()
                guard lstat(path, &info) == 0, let original = try? DeletionFS.identity(root.raw),
                    DeletionIdentity(info).sameObject(original)
                else { return }
                try? FileManager.default.removeItem(atPath: path)
            }
        }

        private static let unreadableProfile = ["Library", "Caches", "example-profiles", "Profile 1"]

        static func makeHome(populate: (String) throws -> Void = CleanPlanFixture.populate) throws -> Home {
            guard Home.exitCleanup == 0 else { throw POSIXError(.EIO) }
            guard let temporary = realpath(NSTemporaryDirectory(), nil) else { throw POSIXError(.EIO) }
            defer { free(temporary) }
            var template = Array((String(cString: temporary) + "/whole-clean-fixture-XXXXXX").utf8CString)
            guard let made = mkdtemp(&template) else { throw POSIXError(.EIO) }
            let path = String(cString: made)
            let root: DeletionFD
            do {
                root = try DeletionFD(open(path, DeletionFS.directoryFlags))
            } catch {
                rmdir(path)  // Still empty.
                throw error
            }

            do {
                try populate(path)
                let unreadable = try DeletionFS.walk(root.raw, unreadableProfile)
                // Never readable, so its rule can't be complete.
                guard fchmod(unreadable.raw, 0) == 0 else { throw POSIXError(.EIO) }
                return Home(path: path, root: root, unreadable: unreadable)
            } catch {
                Home.remove(path, root: root)
                throw error
            }
        }

        private static func populate(_ home: String) throws {
            func file(_ path: String, _ bytes: Int) throws {
                let url = URL(filePath: home + "/" + path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 7, count: bytes).write(to: url)
            }
            try FileManager.default.createDirectory(atPath: home + "/.Trash", withIntermediateDirectories: true)
            try file("Library/Caches/example-tool/packages/data", 3_000_000)
            try file("Library/Caches/example-browser/Cache/data", 2_000_000)
            try file("Library/Caches/example-kit/index", 400_000)
            try file("Library/Caches/example-kit/models/data", 600_000)
            try file("Library/Caches/example-suite/index", 500_000)
            try file("Library/Caches/example-suite/live/data", 700_000)
            try file("Library/Caches/example-profiles/Default/Cache/data", 800_000)
            try file(unreadableProfile.joined(separator: "/") + "/Cache/data", 100_000)
            try file("Library/Logs/Example/example.log", 50_000)
            try file("Downloads/Old project/notes.txt", 900_000)
            try file("Downloads/" + disguisedName, 300_000)
        }

        static func planner(home: Home) -> CleanPlanner {
            let sources = CleanProcessCheck.Sources(
                apps: {
                    .init([RunningApp(pid: 1, bundleID: "running", bundlePath: nil, name: nil, policy: .regular)])
                },
                processes: { .init([]) }, resolve: { .path($0) }, fileIdentity: { _ in .missing },
                readlink: { _ in .absent }, probe: { _ in ESRCH }, hostname: { nil }, protected: { _ in false })
            let closed = "fixture-needs-permission"
            return CleanPlanner(
                testHome: home.path,
                catalog: CleanCatalog(version: CleanCatalog.supportedVersion, groups: [group], rules: rules(closed)),
                matcher: CleanRuleMatcher(testHome: home.path, sources: sources),
                canOpen: { rule in withExtendedLifetime(home) { rule?.id != closed } })
        }

        private static let group = CleanRule.Group(id: "fixture", name: "Fixture", symbol: "shippingbox")

        private static func rules(_ closed: String) -> [CleanRule] {
            let running = CleanRule.ProcessGuard(
                app: runningApp, bundleID: "running", executable: nil, family: [], singletonLock: nil)
            let caches = "~/Library/Caches/"
            return [
                rule("fixture-safe", "Example tool cache", [caches + "example-tool"]),
                rule("fixture-running", "Example browser cache", [caches + "example-browser"], processes: [running]),
                // A Safe folder with a Review one in it: Review, whatever the preset.
                rule("fixture-outer", "Example kit cache", [caches + "example-kit"]),
                rule("fixture-inner", "Example kit models", [caches + "example-kit/models"], tier: .review),
                // A Safe folder with a blocked one in it: blocked.
                rule("fixture-suite", "Example suite cache", [caches + "example-suite"]),
                rule("fixture-live", "Example suite live", [caches + "example-suite/live"], processes: [running]),
                rule("fixture-partial", "Example profiles", [caches + "example-profiles/{chromiumProfile}/Cache"]),
                rule(
                    "fixture-downloads", "Old Downloads", ["~/Downloads/Old project", "~/Downloads/" + disguisedName],
                    tier: .review, privateNames: true),
                rule(
                    closed, "Example container", ["~/Library/Containers/example/cache"], tier: .review,
                    privateNames: true),
                rule("fixture-logs", "Example logs", ["~/Library/Logs"], tier: .review, disposal: .reportOnly),
            ]
        }

        /// Skips the catalog's checks, which refuse overlapping rules: a plan has to be safe even if two do.
        static func rule(
            _ id: String, _ name: String, _ templates: [String], tier: CleanRule.Tier = .safe,
            disposal: CleanRule.Disposal? = nil, privateNames: Bool = false, regenerates: Bool? = nil,
            processes: [CleanRule.ProcessGuard] = [], minimumAgeDays: Int? = nil, keepNewest: Int? = nil,
            group: CleanRule.Group = CleanPlanFixture.group
        ) -> CleanRule {
            let disposal = disposal ?? (tier == .safe ? .delete : .trash)
            return CleanRule(
                id: id, name: name, group: group, tier: tier, disposal: disposal,
                regenerates: regenerates ?? (tier == .safe), source: disposal == .reportOnly ? .folderTotal : .paths,
                templates: templates, privateNames: privateNames,
                guards: .init(
                    processes: processes, nothingRunningInside: false, minimumAgeDays: minimumAgeDays,
                    keepNewest: keepNewest),
                explanation: .init(
                    why: "Made up by the fixture.", afterRemoval: "Nothing, it isn't real.",
                    unknown: "Nothing.", whyNotActing: disposal == .reportOnly ? "The fixture only reports it." : nil,
                    guidance: disposal == .reportOnly ? "Nothing to do, it isn't real." : nil),
                paths: templates.compactMap(CleanTemplate.init))
        }
    }
#endif
