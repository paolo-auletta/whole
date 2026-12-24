import Foundation
import Synchronization
import Testing

@testable import WholeKit

// Everything here runs against a fake process table: no real process is read, and nothing is ever asked to quit.

private let me: UInt32 = 501
private let wholePID: Int32 = 90
private let start = ProcessStart(seconds: 1_800_000_000, microseconds: 5)

private func process(
    _ pid: Int32, _ name: String, path: String?, uid: UInt32 = me, start: ProcessStart? = start,
    memory: UInt64? = 0, cpu: UInt64? = 0
) -> ProcessReading {
    ProcessReading(
        pid: pid, uid: uid, name: name, path: path, start: start, footprintBytes: memory, cpuNanoseconds: cpu)
}

/// An app instance for the pure tests: it describes nothing and sends nothing. `FakeTable` gives its apps live ones.
private final class Inert: RunningAppHandle {
    func describe() -> RunningApp? { nil }
    var isTerminated: Bool { true }
    func terminate() -> Bool { false }
}

private func app(
    _ pid: Int32, _ bundleID: String?, _ path: String?, name: String? = nil, policy: RunningApp.Policy = .regular,
    handle: (any RunningAppHandle)? = Inert()
) -> RunningApp {
    RunningApp(pid: pid, bundleID: bundleID, bundlePath: path, name: name, policy: policy, handle: handle)
}

private let chromePath = "/Applications/Google Chrome.app"
private let chromeApp = app(100, "com.google.Chrome", chromePath, name: "Google Chrome")
private let chrome = process(100, "Google Chrome", path: "\(chromePath)/Contents/MacOS/Google Chrome")
private func chromeHelper(_ pid: Int32, memory: UInt64 = 0, cpu: UInt64 = 0) -> ProcessReading {
    process(
        pid, "Google Chrome He",
        path:
            "\(chromePath)/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
        memory: memory, cpu: cpu)
}

private func snapshot(
    at time: UInt64, _ processes: [ProcessReading], apps: [RunningApp] = [chromeApp],
    gpu: [GPUClientReading]? = nil
) -> ProcessSnapshot {
    ProcessSnapshot(
        takenAt: time, processes: Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) }), apps: apps,
        gpu: gpu.map { .init(takenAt: time, clients: $0) })
}

private func rank(
    _ resource: ConsumerResource, previous: ProcessSnapshot? = nil, _ current: ProcessSnapshot, limit: Int = 10
) -> [Consumer]? {
    Consumers.rank(
        resource, previous: previous, current: current, uid: me, ownPID: wholePID, ownBundleID: "dev.whole.app.debug",
        limit: limit)
}

@Suite struct ConsumerGroupingTests {
    @Test func helpersCountForTheirApp() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(100, "Google Chrome", path: chrome.path, memory: 300),
                        chromeHelper(101, memory: 200), chromeHelper(102, memory: 100),
                        process(200, "node", path: "/opt/homebrew/bin/node", memory: 250),
                    ])))
        #expect(rows.map(\.name) == ["Google Chrome", "node"])
        #expect(rows[0].value == 600)
        #expect(rows[0].processes == 3)
        #expect(rows[0].kind == .app)
        #expect(rows[0].pid == 100)
        #expect(rows[0].bundleID == "com.google.Chrome")
        #expect(rows[0].bundlePath == chromePath)
        #expect(rows[0].quittable)
        #expect(rows[1].kind == .process)
        #expect(!rows[1].quittable)
        #expect(rows[1].bundleID == nil)
    }

    @Test func anAppNestedInAnotherIsItsOwnRowWhenItRuns() throws {
        let xcode = "/Applications/Xcode.app"
        let instruments = "\(xcode)/Contents/Applications/Instruments.app"
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(10, "Xcode", path: "\(xcode)/Contents/MacOS/Xcode", memory: 5),
                        process(11, "Instruments", path: "\(instruments)/Contents/MacOS/Instruments", memory: 7),
                    ],
                    apps: [
                        app(10, "com.apple.dt.Xcode", xcode, name: "Xcode"),
                        app(11, "com.apple.dt.Instruments", instruments, name: "Instruments"),
                    ])))
        #expect(rows.map(\.name) == ["Instruments", "Xcode"])
        #expect(rows.allSatisfy { $0.quittable })
    }

    @Test func helpersOfAnAppThatIsntRunningAreListedNotQuittable() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(
                            5, "com.docker.backend", path: "/Applications/Docker.app/Contents/MacOS/com.docker.backend",
                            memory: 9)
                    ],
                    apps: [])))
        #expect(rows.count == 1)
        #expect(rows[0].name == "Docker")
        #expect(rows[0].kind == .app)
        #expect(!rows[0].quittable)
        #expect(rows[0].bundleID == nil)
    }

    @Test func aBackgroundOnlyAppDoesntOwnAGroup() throws {
        // A browser's helper apps are running apps too, background-only: they count for the browser.
        let helper = chromeHelper(101, memory: 4)
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1, [chrome, helper],
                    apps: [
                        chromeApp,
                        app(101, "com.google.Chrome.helper.renderer", "x", policy: .prohibited),
                    ])))
        #expect(rows.map(\.name) == ["Google Chrome"])
        #expect(rows[0].processes == 2)
    }

    @Test func twoCopiesOfOneBundleAreOneReadOnlyRow() throws {
        let second = app(105, "com.google.Chrome", chromePath, name: "Google Chrome")
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(100, "Google Chrome", path: chrome.path, memory: 300),
                        process(105, "Google Chrome", path: chrome.path, memory: 200),
                    ],
                    apps: [chromeApp, second])))
        #expect(rows.count == 1)
        #expect(rows[0].value == 500)
        #expect(rows[0].processes == 2)
        #expect(rows[0].copies == 2)
        // A Quit couldn't say which copy it means.
        #expect(rows[0].target == nil)
        #expect(!rows[0].quittable)
    }

    @Test func oneBundleIDInTwoPlacesIsReadOnlyInBothRows() throws {
        let copy = "/Users/me/Applications/Google Chrome.app"
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(100, "Google Chrome", path: chrome.path, memory: 300),
                        process(105, "Google Chrome", path: "\(copy)/Contents/MacOS/Google Chrome", memory: 200),
                    ],
                    apps: [chromeApp, app(105, "com.google.Chrome", copy, name: "Google Chrome")])))
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { !$0.quittable && $0.copies == 2 })
    }

    @Test func aBackgroundCopyMakesItAmbiguousToo() {
        let background = app(105, "COM.google.chrome", "/tmp/Other.app", policy: .prohibited)
        #expect(QuitRules.copies(of: chromeApp, among: [chromeApp, background]) == 2)
        #expect(QuitRules.copies(of: chromeApp, among: [chromeApp]) == 1)
        #expect(QuitRules.copies(of: chromeApp, among: [chromeApp, app(7, "com.other", "/Applications/O.app")]) == 1)
    }

    @Test func oneBundlePathUnderTwoBundleIDsIsReadOnly() throws {
        // The same bundle, spelled another way, under another bundle id: two copies of one app.
        let fork = app(105, "com.example.ChromeFork", "/Applications/./google chrome.APP//", name: "Fork")
        #expect(QuitRules.copies(of: chromeApp, among: [chromeApp, fork]) == 2)
        #expect(QuitRules.copies(of: fork, among: [chromeApp, fork]) == 2)
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(100, "Google Chrome", path: chrome.path, memory: 300),
                        process(105, "Google Chrome", path: chrome.path, memory: 200),
                    ],
                    apps: [chromeApp, fork])))
        #expect(rows.count == 1)
        #expect(rows[0].copies == 2)
        #expect(!rows[0].quittable)
    }

    @Test func pathKeysAreCanonical() {
        let key = Paths.key("/Applications/Google Chrome.app")
        for spelling in [
            "/applications/google chrome.app/", "//Applications///Google Chrome.app",
            "/Applications/./Google Chrome.app",
            "/Applications/Other.app/../Google Chrome.app", "/APPLICATIONS/GOOGLE CHROME.APP/.",
        ] {
            #expect(Paths.key(spelling) == key, "\(spelling)")
        }
        // Precomposed and decomposed é name one folder on APFS.
        #expect(Paths.key("/Applications/Caf\u{E9}.app") == Paths.key("/Applications/Cafe\u{301}.app"))
        #expect(Paths.key("/Applications/Chrome.app") != key)
        #expect(Paths.contains("/Applications/Google Chrome.app", "/applications/./google chrome.app/Contents/MacOS/x"))
        #expect(!Paths.contains("/Applications/Google Chrome.app", "/Applications/Google Chrome.app/../Evil/x"))
        for badBase in ["", ".", "/", "Applications/X.app"] {
            #expect(!Paths.contains(badBase, "/Applications/X.app/Contents/MacOS/X"), "\(badBase)")
        }
    }

    @Test func nonPositiveAppPidsAreIgnoredByAppIndex() throws {
        let ghost = app(-1, "com.example.Ghost", "/Applications/Ghost.app", name: "Ghost")
        let zero = app(0, "com.example.Zero", "/Applications/Zero.app", name: "Zero")
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [process(50, "Ghost", path: "/Applications/Ghost.app/Contents/MacOS/Ghost", memory: 10)],
                    apps: [ghost, zero])))
        #expect(rows.count == 1)
        #expect(rows[0].pid == 50)
        #expect(!rows[0].quittable)
        #expect(rows[0].bundleID == nil)
    }

    @Test func refreshHoveredUpdatesRowEvenWhenItDropsOutOfTopSix() {
        func row(_ id: String, value: Double) -> Consumer {
            Consumer(
                id: id, name: id, kind: .app, bundleID: "com.example.\(id)", bundlePath: "/Applications/\(id).app",
                pid: 100, processes: 1, value: value, target: nil)
        }
        let initial = (1...6).map { row("app\($0)", value: Double(200 - $0 * 10)) }
        // app1 drops from 190% to 1%, overtaken by six busier apps (app2..app7), so it is now #7.
        let newRanked = [
            row("app2", value: 180), row("app3", value: 170), row("app4", value: 160),
            row("app5", value: 150), row("app6", value: 140), row("app7", value: 130),
            row("app1", value: 1),
        ]
        let (shown, waiting) = Consumers.refreshHovered(shown: initial, ranked: newRanked, limit: 6)
        #expect(shown.map(\.id) == initial.map(\.id))
        #expect(shown[0].id == "app1")
        #expect(shown[0].value == 1)
        #expect(waiting.map(\.id) == ["app2", "app3", "app4", "app5", "app6", "app7"])
    }

    @Test func aNestedMenuBarHelperCountsForItsAppAndIsntQuittable() throws {
        let helperPath =
            "\(chromePath)/Contents/Frameworks/F.framework/Helpers/Google Chrome Helper (Alerts).app"
        let helperApp = app(150, "com.google.Chrome.helper.alerts", helperPath, policy: .accessory)
        let helper = process(150, "Alerts", path: "\(helperPath)/Contents/MacOS/Alerts", memory: 7)
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1, [process(100, "Google Chrome", path: chrome.path, memory: 1), helper],
                    apps: [chromeApp, helperApp])))
        #expect(rows.map(\.name) == ["Google Chrome"])
        #expect(rows[0].processes == 2)
        #expect(
            QuitRules.target(app: helperApp, process: helper, uid: me, ownPID: wholePID, ownBundleID: nil) == nil)
        // A menu bar app of its own is.
        let menuBar = app(160, "com.example.bar", "/Applications/Bar.app", policy: .accessory)
        #expect(
            QuitRules.target(
                app: menuBar, process: process(160, "Bar", path: "/Applications/Bar.app/Contents/MacOS/Bar"), uid: me,
                ownPID: wholePID, ownBundleID: nil) != nil)
    }

    @Test func namesLoseInvisibleCharacters() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [process(300, "WhatsApp", path: "/Applications/WhatsApp.app/Contents/MacOS/WhatsApp", memory: 1)],
                    apps: [app(300, "net.whatsapp.WhatsApp", "/Applications/WhatsApp.app", name: "\u{200E}WhatsApp")])))
        #expect(rows.first?.name == "WhatsApp")
        #expect(rows.first?.target?.name == "WhatsApp")
        #expect(Consumers.displayName("\u{202E}gpj.exe ") == "gpj.exe")
        #expect(Consumers.displayName("\u{200E}") == "?")
    }

    @Test func pathsAreMatchedIgnoringCase() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [process(100, "Google Chrome", path: "/APPLICATIONS/google chrome.app/Contents/MacOS/x", memory: 1)]
                )))
        #expect(rows.map(\.name) == ["Google Chrome"])
    }

    @Test func aProcessIsNamedByItsExecutable() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(
                            1, "VTDecoderXPCSer",
                            path:
                                "/System/Library/Frameworks/VideoToolbox.framework/Versions/A/XPCServices/VTDecoderXPCService.xpc/Contents/MacOS/VTDecoderXPCService",
                            memory: 2),
                        process(2, "kernel_task", path: nil, memory: 1),
                    ])))
        #expect(rows.map(\.name) == ["VTDecoderXPCService", "kernel_task"])
    }

    @Test func orderIsLargestFirstThenByNameAndLimited() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(1, "b", path: "/usr/bin/b", memory: 5), process(2, "a", path: "/usr/bin/a", memory: 5),
                        process(3, "c", path: "/usr/bin/c", memory: 9),
                    ]), limit: 2))
        #expect(rows.map(\.name) == ["c", "a"])
    }

    @Test func anUnreadableValueIsNotListedNotZero() throws {
        let rows = try #require(
            rank(
                .memory,
                snapshot(
                    at: 1,
                    [
                        process(1, "WindowServer", path: "/System/x", uid: 88, start: nil, memory: nil, cpu: nil),
                        process(2, "mine", path: "/usr/bin/mine", memory: 1),
                    ])))
        #expect(rows.map(\.name) == ["mine"])
    }

    @Test func appBundlesOnAPath() {
        #expect(
            Paths.appBundles("/Applications/Xcode.app/Contents/Applications/Instruments.app/Contents/MacOS/Instruments")
                == ["/Applications/Xcode.app", "/Applications/Xcode.app/Contents/Applications/Instruments.app"])
        #expect(Paths.appBundles("/usr/bin/swift") == [])
        // The executable itself is never a bundle.
        #expect(Paths.appBundles("/tmp/odd.app") == [])
        #expect(Paths.bundleName("/Applications/Google Chrome.app") == "Google Chrome")
    }
}

@Suite struct ConsumerDeltaTests {
    @Test func cpuIsTimeUsedOverWallTimeOneCoreBeing100() throws {
        let before = snapshot(
            at: 1_000_000_000, [process(100, "Google Chrome", path: chrome.path, cpu: 0), chromeHelper(101, cpu: 0)])
        let after = snapshot(
            at: 2_000_000_000,
            [process(100, "Google Chrome", path: chrome.path, cpu: 500_000_000), chromeHelper(101, cpu: 1_300_000_000)])
        let rows = try #require(rank(.cpu, previous: before, after))
        #expect(rows.count == 1)
        #expect(abs(rows[0].value - 180) < 0.001)
    }

    @Test func cpuNeedsAPreviousSnapshot() {
        #expect(rank(.cpu, snapshot(at: 1, [chrome])) == nil)
        #expect(rank(.cpu, previous: snapshot(at: 5, [chrome]), snapshot(at: 5, [chrome])) == nil)
    }

    @Test func aReusedPidALowerCounterOrANewProcessCountsNothing() throws {
        let other = ProcessStart(seconds: 1_800_000_100, microseconds: 0)
        let before = snapshot(
            at: 0,
            [
                process(1, "reused", path: "/usr/bin/a", cpu: 0), process(2, "lower", path: "/usr/bin/b", cpu: 900),
                process(3, "steady", path: "/usr/bin/c", cpu: 0),
            ])
        let after = snapshot(
            at: 1_000_000_000,
            [
                process(1, "reused", path: "/usr/bin/a", start: other, cpu: 800_000_000),
                process(2, "lower", path: "/usr/bin/b", cpu: 100),
                process(3, "steady", path: "/usr/bin/c", cpu: 100_000_000),
                process(4, "new", path: "/usr/bin/d", cpu: 900_000_000),
            ])
        let rows = try #require(rank(.cpu, previous: before, after))
        #expect(rows.map(\.name) == ["c"])
        #expect(abs(rows[0].value - 10) < 0.001)
    }

    @Test func gpuIsPerClientTimeOverTheWindowSummedPerApp() throws {
        let before = snapshot(
            at: 0, [chrome, chromeHelper(101)],
            gpu: [
                GPUClientReading(entryID: 1, pid: 101, name: "Google Chrome He", gpuNanoseconds: 1_000),
                GPUClientReading(entryID: 2, pid: 101, name: "Google Chrome He", gpuNanoseconds: 0),
                GPUClientReading(entryID: 3, pid: 403, name: "WindowServer", gpuNanoseconds: 0),
            ])
        let after = snapshot(
            at: 1_000_000_000, [chrome, chromeHelper(101)],
            gpu: [
                GPUClientReading(entryID: 1, pid: 101, name: "Google Chrome He", gpuNanoseconds: 100_001_000),
                GPUClientReading(entryID: 2, pid: 101, name: "Google Chrome He", gpuNanoseconds: 50_000_000),
                // WindowServer isn't readable as a process: listed by the driver's name, not quittable.
                GPUClientReading(entryID: 3, pid: 403, name: "WindowServer", gpuNanoseconds: 200_000_000),
                // A client that wasn't there before counts nothing.
                GPUClientReading(entryID: 4, pid: 101, name: "Google Chrome He", gpuNanoseconds: 900_000_000),
            ])
        let rows = try #require(rank(.gpu, previous: before, after))
        #expect(rows.map(\.name) == ["WindowServer", "Google Chrome"])
        #expect(abs(rows[0].value - 20) < 0.001)
        #expect(!rows[0].quittable)
        #expect(abs(rows[1].value - 15) < 0.001)
        #expect(rows[1].quittable)
        #expect(rows[1].processes == 1)
    }

    @Test func gpuAttributionThatIsntClearCountsNothing() throws {
        let before = snapshot(
            at: 0, [], gpu: [GPUClientReading(entryID: 1, pid: 7, name: "a", gpuNanoseconds: 500)])
        let after = snapshot(
            at: 1_000_000_000, [],
            gpu: [
                // Same entry, another pid: not the same client.
                GPUClientReading(entryID: 1, pid: 8, name: "b", gpuNanoseconds: 900_000_000)
            ])
        #expect(try #require(rank(.gpu, previous: before, after)).isEmpty)
        // No GPU clients readable: no list, not an empty one.
        #expect(rank(.gpu, previous: snapshot(at: 0, []), snapshot(at: 1, [])) == nil)
    }

    @Test func gpuIsClampedTo100() throws {
        let before = snapshot(at: 0, [], gpu: [GPUClientReading(entryID: 1, pid: 7, name: "a", gpuNanoseconds: 0)])
        let after = snapshot(
            at: 1_000_000_000, [], gpu: [GPUClientReading(entryID: 1, pid: 7, name: "a", gpuNanoseconds: 3_000_000_000)]
        )
        #expect(try #require(rank(.gpu, previous: before, after)).first?.value == 100)
    }

    @Test func parsesTheCreator() {
        #expect(GPUClientReading.parseCreator("pid 403, WindowServer")! == (403, "WindowServer"))
        #expect(GPUClientReading.parseCreator("pid 12,x")! == (12, "x"))
        #expect(GPUClientReading.parseCreator("pid , x") == nil)
        #expect(GPUClientReading.parseCreator("WindowServer") == nil)
        #expect(GPUClientReading.parseCreator("pid 0, kernel") == nil)
    }

    @Test func formats() {
        #expect(ConsumerResource.memory.format(1_288_490_189) == "1.2 GB")
        #expect(ConsumerResource.memory.format(512 * 1_048_576) == "512.0 MB")
        #expect(ConsumerResource.cpu.format(179.6) == "180 %")
        #expect(ConsumerResource.gpu.format(.nan) == MonitorFormat.missing)
    }
}

@Suite struct QuitRulesTests {
    private func target(
        _ app: RunningApp, process: ProcessReading?, ownBundleID: String? = "dev.whole.app.debug"
    ) -> QuitTarget? {
        QuitRules.target(app: app, process: process, uid: me, ownPID: wholePID, ownBundleID: ownBundleID)
    }

    private func textEdit(policy: RunningApp.Policy = .regular, path: String = "/System/Applications/TextEdit.app")
        -> RunningApp
    {
        app(300, "com.apple.TextEdit", path, name: "TextEdit", policy: policy)
    }

    private func textEditProcess(
        path: String = "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", uid: UInt32 = me,
        start: ProcessStart? = start
    ) -> ProcessReading {
        process(300, "TextEdit", path: path, uid: uid, start: start)
    }

    @Test func aUserAppWithAWindowOrAMenuBarItem() throws {
        let handle = Inert()
        var edit = textEdit()
        edit.handle = handle
        let regular = try #require(target(edit, process: textEditProcess()))
        #expect(
            regular
                == QuitTarget(
                    pid: 300, start: start, bundleID: "com.apple.TextEdit",
                    bundlePath: "/System/Applications/TextEdit.app", name: "TextEdit", handle: handle))
        // The target keeps that instance, the only thing a quit is sent to.
        #expect(regular.handle === handle)
        // Another instance is another target.
        #expect(
            regular
                != QuitTarget(
                    pid: 300, start: start, bundleID: "com.apple.TextEdit",
                    bundlePath: "/System/Applications/TextEdit.app", name: "TextEdit", handle: Inert()))
        #expect(target(textEdit(policy: .accessory), process: textEditProcess()) != nil)
        #expect(
            target(
                app(5, "com.apple.Safari", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"),
                process: process(
                    5, "Safari",
                    path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"))
                != nil)
    }

    @Test func neverABackgroundOnlyProcessAnotherUsersOrOneWithoutAStart() {
        #expect(target(textEdit(policy: .prohibited), process: textEditProcess()) == nil)
        #expect(target(textEdit(), process: textEditProcess(uid: 0)) == nil)
        #expect(target(textEdit(), process: textEditProcess(start: nil)) == nil)
        #expect(target(textEdit(), process: nil) == nil)
        // No instance to send it to.
        var noHandle = textEdit()
        noHandle.handle = nil
        #expect(target(noHandle, process: textEditProcess()) == nil)
        // AppKit and the kernel disagree on what runs there.
        #expect(target(textEdit(), process: textEditProcess(path: "/tmp/TextEdit")) == nil)
        #expect(target(textEdit(), process: process(301, "TextEdit", path: textEditProcess().path)) == nil)
    }

    @Test(arguments: [
        "com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.apple.loginwindow", "COM.APPLE.FINDER", "dev.whole.app", "dev.whole.app.debug",
    ])
    func neverTheDesktopOrWhole(_ bundleID: String) {
        let path = "/Applications/X.app"
        #expect(target(app(7, bundleID, path), process: process(7, "x", path: "\(path)/Contents/MacOS/x")) == nil)
    }

    @Test func neverWholesOwnProcessOrBundle() {
        let path = "/Applications/Other.app"
        let other = process(wholePID, "x", path: "\(path)/Contents/MacOS/x")
        #expect(target(app(wholePID, "com.example.other", path), process: other) == nil)
        #expect(
            target(
                app(8, "com.example.renamed", path), process: process(8, "x", path: "\(path)/Contents/MacOS/x"),
                ownBundleID: "com.example.renamed") == nil)
    }

    @Test(arguments: [
        "/System/Library/CoreServices/Spotlight.app", "/Library/Apple/System/Library/X.app", "/usr/libexec/X.app",
        "/System/Applications/../Library/CoreServices/Spotlight.app", "//System/Library/CoreServices/Spotlight.app",
        "/System", "/", "", ".", "Applications/Relative.app",
    ])
    func neverMacOSsOwnFolders(_ path: String) {
        #expect(target(app(9, "com.apple.x", path), process: process(9, "x", path: "\(path)/Contents/MacOS/x")) == nil)
    }

    @Test func neverNonPositivePidOrMalformedBundleID() {
        let path = "/Applications/Odd.app"
        for badPID: Int32 in [-1, 0] {
            #expect(
                target(
                    app(badPID, "com.example.Odd", path),
                    process: process(badPID, "Odd", path: "\(path)/Contents/MacOS/Odd"))
                    == nil)
        }
        for badID in [
            "", "com.example.has space", "com.example.\u{202E}evil", "com.example/slash", "com.example\nnewline",
        ] {
            #expect(
                target(app(12, badID, path), process: process(12, "Odd", path: "\(path)/Contents/MacOS/Odd")) == nil,
                "\(badID)")
        }
    }
}

@Suite struct GPURegistryParsingTests {
    private typealias Entry = GPUClientReading.RegistryEntry

    private func entry(
        _ id: UInt64? = 1, creator: Any? = "pid 403, WindowServer", usage: Any? = [["accumulatedGPUTime": 5]]
    ) -> Entry {
        Entry(entryID: id, creator: creator, usage: usage)
    }

    @Test func aClientSumsItsQueuesValidCounters() throws {
        let client = try #require(
            GPUClientReading.client(
                entry(usage: [["accumulatedGPUTime": NSNumber(value: 5)], ["accumulatedGPUTime": UInt64(7)]])))
        #expect(client == GPUClientReading(entryID: 1, pid: 403, name: "WindowServer", gpuNanoseconds: 12))
        // A counter at zero is a measured zero.
        #expect(GPUClientReading.client(entry(usage: [["accumulatedGPUTime": 0]]))?.gpuNanoseconds == 0)
        #expect(
            GPUClientReading.client(entry(usage: [["accumulatedGPUTime": NSNumber(value: UInt64.max)]]))?
                .gpuNanoseconds == .max)
        // Saturates rather than wrapping.
        #expect(
            GPUClientReading.client(
                entry(usage: [
                    ["accumulatedGPUTime": NSNumber(value: UInt64.max)], ["accumulatedGPUTime": 1],
                ]))?.gpuNanoseconds == .max)
    }

    @Test func noUsableCounterIsNoReadingNotZero() {
        let malformed: [Any] = [
            // No queue, or the queues aren't a list.
            [Any](), "AppUsage", 3,
            // A queue without a counter, or with one that isn't a non-negative integer.
            [["other": 1]], [["accumulatedGPUTime": "5"]], [["accumulatedGPUTime": -1]],
            [["accumulatedGPUTime": 1.5]], [["accumulatedGPUTime": true]], [["accumulatedGPUTime": NSNull()]],
            // One good queue doesn't make up for a malformed one.
            [["accumulatedGPUTime": 5], ["accumulatedGPUTime": "x"]], ["not a queue"],
        ]
        for usage in malformed {
            #expect(GPUClientReading.client(entry(usage: usage)) == nil, "\(usage)")
        }
    }

    @Test func aClientNeedsAnIDAndACreator() {
        #expect(GPUClientReading.client(entry(nil)) == nil)
        #expect(GPUClientReading.client(entry(creator: nil)) == nil)
        #expect(GPUClientReading.client(entry(creator: 403)) == nil)
        #expect(GPUClientReading.client(entry(creator: "WindowServer")) == nil)
        #expect(GPUClientReading.client(entry(usage: nil)) == nil)
    }

    @Test func clientsAreUnavailableWithoutAUsableCounter() {
        // No accelerator (a VM).
        #expect(GPUClientReading.clients(accelerators: 0, entries: [entry()]) == nil)
        // An accelerator, and nothing under it with usable counters: unavailable, not an empty list.
        #expect(GPUClientReading.clients(accelerators: 1, entries: []) == nil)
        #expect(
            GPUClientReading.clients(
                accelerators: 1, entries: [entry(usage: []), entry(2, creator: nil), entry(3, usage: "x")]) == nil)
        // The malformed ones are left out, the others kept.
        #expect(
            GPUClientReading.clients(accelerators: 1, entries: [entry(usage: []), entry(2)])?.map(\.entryID) == [2])
    }
}

/// A process table whose processes, apps and quit behavior the test sets. Each app gets its own `FakeApp` instance,
/// as AppKit's `NSRunningApplication`: a quit reaches only that instance's app, and does nothing once it's gone.
/// Thread-safe: the quitter reads it on its queue.
private final class FakeTable: Sendable {
    struct State {
        var processes: [Int32: ProcessReading] = [:]
        var apps: [RunningApp] = []
        /// The process table can't be listed; these pids aren't in it; these can't be read (and the kernel can't say
        /// whether they exist).
        var pidsFail = false
        var unlisted: Set<Int32> = []
        var unreadable: Set<Int32> = []
        var gpu: [GPUClientReading]? = []
        var now: UInt64 = 0
        /// Whether AppKit sends the request.
        var terminateResult = true
        /// Whether the app goes when asked.
        var quitsWhenAsked = true
        /// Every `terminate()` call, sent or not.
        var terminateCalls = 0
        /// The pids a request was sent to.
        var terminated: [Int32] = []
        /// Runs once, when the quitter checks its instance right before the request (after its validation): a race.
        var beforeTerminate: (@Sendable (inout State) -> Void)?
        /// Runs once the request went out.
        var afterTerminate: (@Sendable (inout State) -> Void)?
        /// A process read fails; whether the kernel then says the pid exists (nil: it can't tell).
        var processReadFails = false
        var exists: Bool?
        /// Process table and GPU reads, so a test can see nothing was measured.
        var listings = 0
        var gpuReads = 0
        /// Reads of one process with its footprint and CPU time (`proc_pid_rusage`): measurements.
        var metricReads = 0
        /// Reads of who one process is, measuring nothing.
        var identityReads = 0
        /// Every read and request in order: `pids`, `identity`, `process`, `apps`, `terminate`.
        var log: [String] = []
    }

    let state: Mutex<State>
    /// Run in turn, one per read of who a process is (`identity`), outside the state's lock: a test holds one read
    /// with it (nil lets a read through).
    let identityGates = Mutex<[(@Sendable () -> Void)?]>([])

    /// Holds the quitter's last read before the request until the gate opens: its second read of the target's
    /// process, after the instance's `isTerminated` (`theTargetsOwnProcessIsTheLastReadAndNothingElseIsRead`).
    func holdLastRead(_ gate: Gate) {
        identityGates.withLock { $0 = [nil, gate.hold] }
    }

    init(_ processes: [ProcessReading], apps: [RunningApp]) {
        var state = State()
        state.processes = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) })
        self.state = Mutex(state)
        let adopted = apps.map(adopt)
        self.state.withLock { $0.apps = adopted }
    }

    /// `app` with an instance of its own in this table.
    func adopt(_ app: RunningApp) -> RunningApp {
        var app = app
        app.handle = FakeApp(self)
        return app
    }

    var table: ProcessTable {
        ProcessTable(
            pids: {
                self.state.withLock { state in
                    state.listings += 1
                    state.log.append("pids")
                    guard !state.pidsFail else { return nil }
                    return state.processes.keys.filter { !state.unlisted.contains($0) }.sorted()
                }
            },
            process: { pid in
                self.state.withLock {
                    $0.metricReads += 1
                    $0.log.append("process")
                    return $0.processReadFails ? nil : $0.processes[pid]
                }
            },
            identity: { pid in
                let gate = self.identityGates.withLock { $0.isEmpty ? nil : $0.removeFirst() }
                gate?()
                return self.state.withLock {
                    $0.identityReads += 1
                    $0.log.append("identity")
                    guard !$0.processReadFails, !$0.unreadable.contains(pid), var process = $0.processes[pid] else {
                        return nil
                    }
                    process.footprintBytes = nil
                    process.cpuNanoseconds = nil
                    return process
                }
            },
            gpuClients: {
                self.state.withLock {
                    $0.gpuReads += 1
                    return $0.gpu
                }
            },
            apps: {
                self.state.withLock {
                    $0.log.append("apps")
                    return $0.apps
                }
            },
            exists: { pid in
                self.state.withLock {
                    $0.processReadFails || $0.unreadable.contains(pid) ? $0.exists : $0.processes[pid] != nil
                }
            },
            now: {
                self.state.withLock {
                    $0.now += 1_000_000_000
                    return $0.now
                }
            },
            uid: me, ownPID: wholePID, ownBundleID: "dev.whole.app.debug")
    }

    /// The app at `pid` as a row or a plan would name it.
    func target(_ pid: Int32 = 300) -> QuitTarget {
        state.withLock { state in
            let app = state.apps.first { $0.pid == pid }!
            return QuitRules.target(
                app: app, process: state.processes[pid], uid: me, ownPID: wholePID, ownBundleID: "dev.whole.app.debug")!
        }
    }

    var terminated: [Int32] { state.withLock { $0.terminated } }
    var terminateCalls: Int { state.withLock { $0.terminateCalls } }
}

/// One app's own instance in a `FakeTable`, as `NSRunningApplication`.
private final class FakeApp: RunningAppHandle, @unchecked Sendable {
    // The table outlives its apps in every test.
    unowned let fake: FakeTable

    init(_ fake: FakeTable) {
        self.fake = fake
    }

    func describe() -> RunningApp? {
        fake.state.withLock { $0.apps.first { $0.handle === self } }
    }

    var isTerminated: Bool {
        fake.state.withLock { state in
            if let race = state.beforeTerminate {
                state.beforeTerminate = nil
                race(&state)
            }
            return !state.apps.contains { $0.handle === self }
        }
    }

    func terminate() -> Bool {
        fake.state.withLock { state in
            state.terminateCalls += 1
            state.log.append("terminate")
            // A terminated instance reaches nothing, whatever runs at its pid now.
            guard let app = state.apps.first(where: { $0.handle === self }), state.terminateResult else { return false }
            state.terminated.append(app.pid)
            if state.quitsWhenAsked {
                state.processes[app.pid] = nil
                state.apps.removeAll { $0.handle === self }
            }
            if let after = state.afterTerminate {
                state.afterTerminate = nil
                after(&state)
            }
            return true
        }
    }
}

private let textEditPath = "/System/Applications/TextEdit.app"
private let textEditApp = app(300, "com.apple.TextEdit", textEditPath, name: "TextEdit")
private let textEditProcess = process(
    300, "TextEdit", path: "\(textEditPath)/Contents/MacOS/TextEdit", memory: 50_000_000, cpu: 0)
private let textEditTarget = QuitTarget(
    pid: 300, start: start, bundleID: "com.apple.TextEdit", bundlePath: textEditPath, name: "TextEdit",
    handle: Inert())
private let laterStart = ProcessStart(seconds: 1_900_000_000, microseconds: 0)

private func quitter(
    _ fake: FakeTable, clock: TestClock = TestClock(), queue: DispatchQueue? = nil
) -> AppQuitter {
    AppQuitter(
        table: fake.table, wait: .milliseconds(30), poll: .milliseconds(5), clock: clock.now,
        sleep: { clock.advance($0) }, queue: queue ?? DispatchQueue(label: "test.quit"))
}

/// A monotonic clock the test moves, and a wall clock it can set anywhere, back included.
private final class TestClock: Sendable {
    private let base = ContinuousClock.now
    private let elapsed = Mutex(Duration.zero)
    private let wall = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var now: @Sendable () -> ContinuousClock.Instant { { self.base + self.elapsed.withLock { $0 } } }
    var date: @Sendable () -> Date { { self.wall.withLock { $0 } } }

    func advance(_ duration: Duration) { elapsed.withLock { $0 += duration } }
    func setWall(by seconds: TimeInterval) { wall.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// Holds one read on the quitter's queue until `open()`: `hold` blocks that queue's thread (never the test's).
private final class Gate: Sendable {
    private let entered = Mutex(false)
    private let release = DispatchSemaphore(value: 0)

    var hold: @Sendable () -> Void {
        { [self] in
            entered.withLock { $0 = true }
            release.wait()
        }
    }

    /// Waits for the read to be held; after 5 s without it, records an issue (the read never came) and goes on.
    func waitUntilHeld() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !entered.withLock({ $0 }) {
            guard ContinuousClock.now < deadline else {
                Issue.record("the held read never came")
                return
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func open() { release.signal() }
}

/// Another copy of TextEdit, launched after the row or the plan was made, with its process: the same bundle id
/// elsewhere, the same bundle (spelled differently) under another bundle id, or the same executable again.
private let lateCopies: [(app: RunningApp, process: ProcessReading)] = [
    (
        app(301, "com.apple.TextEdit", "/Users/me/Applications/TextEdit.app", name: "TextEdit"),
        process(301, "TextEdit", path: "/Users/me/Applications/TextEdit.app/Contents/MacOS/TextEdit")
    ),
    (
        app(301, "com.example.Fork", "/System/Applications/./textedit.app/", name: "Fork"),
        process(301, "TextEdit", path: "/System/Applications/./textedit.app/Contents/MacOS/TextEdit")
    ),
    (
        app(301, "com.apple.TextEdit", textEditPath, name: "TextEdit"),
        process(301, "TextEdit", path: "\(textEditPath)/Contents/MacOS/TextEdit")
    ),
]

@Suite struct AppQuitterTests {
    @Test func asksTheSameAppToQuitAndSeesItGo() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        #expect(await quitter(fake).quit(fake.target(), source: "test") == .terminated)
        #expect(fake.terminated == [300])
    }

    @Test func stillRunningWhenItStays() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock { $0.quitsWhenAsked = false }
        #expect(await quitter(fake).quit(fake.target(), source: "test") == .stillRunning)
        #expect(fake.terminated == [300])
    }

    @Test func refusedWhenAppKitDoesntSendIt() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock { $0.terminateResult = false }
        #expect(await quitter(fake).quit(fake.target(), source: "test") == .refused)
        #expect(fake.terminated.isEmpty)
    }

    @Test func targetChangedWhenTheAppWentBeforeTheCheck() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let target = fake.target()
        fake.state.withLock {
            $0.apps = []
            $0.processes = [:]
        }
        #expect(await quitter(fake).quit(target, source: "test") == .targetChanged)
        #expect(fake.terminateCalls == 0)
    }

    @Test func targetChangedWhenThePidIsAnotherProcess() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let target = fake.target()
        fake.state.withLock { $0.processes[300]?.start = laterStart }
        #expect(await quitter(fake).quit(target, source: "test") == .targetChanged)
        #expect(fake.terminateCalls == 0)
    }

    @Test func targetChangedWhenThePidIsAnotherApp() async {
        // Another instance at the pid, even with the same bundle and process start: not the app the target named.
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let target = fake.target()
        let replacement = fake.adopt(textEditApp)
        fake.state.withLock { $0.apps = [replacement] }
        #expect(await quitter(fake).quit(target, source: "test") == .targetChanged)
        #expect(fake.terminateCalls == 0)
        #expect(replacement.handle?.isTerminated == false)
    }

    @Test func targetChangedWhenTheInstanceMovedOrIsntOneWholeQuits() async {
        let changes: [@Sendable (inout RunningApp) -> Void] = [
            { $0.policy = .prohibited }, { $0.bundleID = "com.example.Other" },
            { $0.bundlePath = "/Applications/TextEdit.app" },
        ]
        for change in changes {
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            let target = fake.target()
            fake.state.withLock { change(&$0.apps[0]) }
            #expect(await quitter(fake).quit(target, source: "test") == .targetChanged)
            #expect(fake.terminateCalls == 0)
        }
    }

    @Test func anAppReplacedAfterTheCheckGetsNothing() async {
        // The app quits and another takes its pid between the validation and the request: the request goes to the
        // instance that was checked, which is gone, so nothing is sent, to either.
        for replacementStart in [laterStart, start] {
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            let target = fake.target()
            let replacement = fake.adopt(textEditApp)
            fake.state.withLock {
                $0.beforeTerminate = { state in
                    state.apps = [replacement]
                    state.processes[300]?.start = replacementStart
                }
            }
            #expect(await quitter(fake).quit(target, source: "test") == .targetChanged)
            #expect(fake.state.withLock { $0.beforeTerminate == nil }, "the race ran after the validation")
            #expect(fake.terminateCalls == 0)
            #expect(fake.terminated.isEmpty)
            #expect(replacement.handle?.isTerminated == false)
        }
    }

    @Test func aCopyLaunchedAfterTheRowLeavesItsQuitAlone() async {
        // The row was made while TextEdit ran alone; then another copy launched. The Quit goes to the row's own
        // instance, as the user asked, and the copy gets nothing.
        for copy in lateCopies {
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            let target = fake.target()
            let late = fake.adopt(copy.app)
            fake.state.withLock {
                $0.apps.append(late)
                $0.processes[301] = copy.process
            }
            #expect(await quitter(fake).quit(target, source: "test") == .terminated)
            #expect(fake.terminateCalls == 1)
            #expect(fake.terminated == [300])
            #expect(late.handle?.isTerminated == false)
        }
    }

    @Test func theTargetsOwnProcessIsTheLastReadAndNothingElseIsRead() async throws {
        // Other processes run, an app among them: none is listed, read or measured for the quit.
        let other = app(7, "com.example.Tool", "/Applications/Tool.app", name: "Tool")
        let fake = FakeTable(
            [textEditProcess, process(7, "Tool", path: "/Applications/Tool.app/Contents/MacOS/Tool")],
            apps: [textEditApp, other])
        #expect(await quitter(fake).quit(fake.target(), source: "test") == .terminated)
        let log = fake.state.withLock { $0.log }
        let request = try #require(log.firstIndex(of: "terminate"))
        #expect(Array(log[...request]) == ["identity", "identity", "terminate"])
        #expect(fake.state.withLock { $0.metricReads == 0 && $0.gpuReads == 0 && $0.listings == 0 })
    }

    @Test func aCallerThatWentAwayDuringTheLastReadSendsNothing() async throws {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let gate = Gate()
        let target = fake.target()
        fake.holdLastRead(gate)
        let task = Task { await quitter(fake).quit(target, source: "test") }
        try await gate.waitUntilHeld()
        task.cancel()
        gate.open()
        #expect(await task.value == .cancelled)
        #expect(fake.terminateCalls == 0)
    }

    @Test func aPlanThatExpiredDuringTheLastReadSendsNothing() async throws {
        let clock = TestClock()
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let gate = Gate()
        let target = fake.target()
        let deadline = clock.now() + .seconds(300)
        fake.holdLastRead(gate)
        let held = quitter(fake, clock: clock)
        let task = Task { await held.quit(target, source: "test", deadline: deadline) }
        try await gate.waitUntilHeld()
        clock.advance(.seconds(301))
        gate.open()
        #expect(await task.value == .expired)
        #expect(fake.terminateCalls == 0)
    }

    @Test func requestSentWhenTheWaitIsCut() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock { $0.quitsWhenAsked = false }
        let slow = AppQuitter(table: fake.table, wait: .seconds(30), poll: .milliseconds(5))
        let target = fake.target()
        let task = Task { await slow.quit(target, source: "test") }
        while fake.terminated.isEmpty { await Task.yield() }
        task.cancel()
        #expect(await task.value == .requestSent)
    }

    @Test func requestSentWhenTheAppCantBeReadWhileItRuns() async {
        // The instance is still there, and the process can't be read or has no start: not taken for gone.
        let unreadables: [@Sendable (inout FakeTable.State) -> Void] = [
            { $0.processReadFails = true }, { $0.processes[300]?.start = nil },
        ]
        for unreadable in unreadables {
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            fake.state.withLock {
                $0.quitsWhenAsked = false
                $0.afterTerminate = unreadable
            }
            #expect(await quitter(fake).quit(fake.target(), source: "test") == .requestSent)
            #expect(fake.terminated == [300])
        }
    }

    @Test func terminatedWhenTheKernelSaysItsGone() async {
        // The process can't be read, and the kernel says there's no such pid.
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock {
            $0.quitsWhenAsked = false
            $0.afterTerminate = { state in
                state.processReadFails = true
                state.exists = false
            }
        }
        #expect(await quitter(fake).quit(fake.target(), source: "test") == .terminated)
    }

    @Test func aCallerThatWentAwayWhileQueuedSendsNothing() async throws {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let queue = DispatchQueue(label: "test.quit.held")
        queue.suspend()
        let held = quitter(fake, queue: queue)
        let target = fake.target()
        let task = Task { await held.quit(target, source: "test") }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        queue.resume()
        #expect(await task.value == .cancelled)
        #expect(fake.terminateCalls == 0)
    }

    @Test func aPlanThatExpiredWhileQueuedSendsNothing() async throws {
        let clock = TestClock()
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let queue = DispatchQueue(label: "test.quit.held")
        queue.suspend()
        let held = quitter(fake, clock: clock, queue: queue)
        let target = fake.target()
        let deadline = clock.now() + .seconds(300)
        let task = Task { await held.quit(target, source: "test", deadline: deadline) }
        try await Task.sleep(for: .milliseconds(20))
        clock.advance(.seconds(301))
        queue.resume()
        #expect(await task.value == .expired)
        #expect(fake.terminateCalls == 0)
    }
}

private let firstLaunch = QuitLaunch(pid: 300, start: start)
private let relaunch = QuitLaunch(pid: 300, start: laterStart)

/// TextEdit's row in the drawer, naming `launch` (nil: no launch, as a row with two copies).
private func textEditRow(_ launch: QuitLaunch?) -> Consumer {
    Consumer(
        id: "/system/applications/textedit.app", name: "TextEdit", kind: .app, bundleID: "com.apple.TextEdit",
        bundlePath: textEditPath, pid: launch?.pid ?? 300, processes: 1, value: 1,
        target: launch.map {
            QuitTarget(
                pid: $0.pid, start: $0.start, bundleID: "com.apple.TextEdit", bundlePath: textEditPath,
                name: "TextEdit", handle: Inert())
        })
}

@Suite struct ConsumerQuitsTests {
    @Test func aLateResultForTheLastLaunchDoesntAttachToTheRelaunchedRow() {
        var quits = ConsumerQuits()
        let row = textEditRow(firstLaunch)
        let began = quits.begin(row, launch: firstLaunch)
        #expect(began?.launch == firstLaunch)
        #expect(quits.state(of: row) == .quitting)
        #expect(!quits.offersQuit(row))

        // TextEdit quit and opened again: the same row id, another launch.
        let relaunched = textEditRow(relaunch)
        quits.keep([relaunched])
        #expect(quits.state(of: relaunched) == nil)
        #expect(quits.offersQuit(relaunched))
        // The first launch's result comes late: it shows nowhere and hides nothing.
        let late = quits.finish(row.id, launch: firstLaunch, outcome: .terminated)
        #expect(!late)
        #expect(quits.state(of: relaunched) == nil)
        #expect(quits.offersQuit(relaunched))

        // Nor does it overwrite a quit of the new launch.
        let again = quits.begin(relaunched, launch: relaunch)
        #expect(again != nil)
        let later = quits.finish(row.id, launch: firstLaunch, outcome: .refused)
        #expect(!later)
        #expect(quits.state(of: relaunched) == .quitting)
        let own = quits.finish(row.id, launch: relaunch, outcome: .stillRunning)
        #expect(own)
        #expect(quits.state(of: relaunched) == .stillRunning)
    }

    @Test func onlyAnOutcomeItsRowStillShowsIsAnnounced() {
        // A reading showed TextEdit relaunched while the first launch's quit was under way: its result is dropped, and
        // VoiceOver says nothing over the relaunched row.
        var quits = ConsumerQuits()
        _ = quits.begin(textEditRow(firstLaunch), launch: firstLaunch)
        quits.keep([textEditRow(relaunch)])
        let stale = quits.finish(
            textEditRow(firstLaunch).id, launch: firstLaunch, outcome: .terminated, shown: [textEditRow(relaunch)])
        #expect(stale == nil)

        // Kept, but its row names no launch now (another copy runs) or isn't shown: nothing announced either.
        for shown in [[textEditRow(nil)], []] {
            var quits = ConsumerQuits()
            _ = quits.begin(textEditRow(firstLaunch), launch: firstLaunch)
            let quiet = quits.finish(
                textEditRow(firstLaunch).id, launch: firstLaunch, outcome: .stillRunning, shown: shown)
            #expect(quiet == nil)
        }

        // The row still names the launch the quit was asked of: announced, with the app's name.
        var current = ConsumerQuits()
        _ = current.begin(textEditRow(firstLaunch), launch: firstLaunch)
        let said = current.finish(
            textEditRow(firstLaunch).id, launch: firstLaunch, outcome: .terminated, shown: [textEditRow(firstLaunch)])
        #expect(said == "TextEdit: quit")
        #expect(current.state(of: textEditRow(firstLaunch)) == .quit)
    }

    @Test func aResultForTheLastLaunchDoesntShowOnTheRowBeforeItsRead() {
        // The relaunch is seen by the row before the drawer prunes: the old launch's outcome isn't shown on it.
        var quits = ConsumerQuits()
        _ = quits.begin(textEditRow(firstLaunch), launch: firstLaunch)
        quits.finish(textEditRow(firstLaunch).id, launch: firstLaunch, outcome: .terminated)
        #expect(quits.state(of: textEditRow(firstLaunch)) == .quit)
        #expect(quits.state(of: textEditRow(relaunch)) == nil)
        #expect(quits.offersQuit(textEditRow(relaunch)))
    }

    @Test func aQuitStartsOnlyForTheLaunchItWasShownFor() {
        var quits = ConsumerQuits()
        let other = quits.begin(textEditRow(relaunch), launch: firstLaunch)
        #expect(other == nil)
        #expect(quits.state(of: textEditRow(relaunch)) == nil)
        let none = quits.begin(textEditRow(nil), launch: firstLaunch)
        #expect(none == nil)
    }

    @Test func anOutcomeStaysWhileItsRowNamesItsLaunch() {
        var quits = ConsumerQuits()
        let row = textEditRow(firstLaunch)
        _ = quits.begin(row, launch: firstLaunch)
        quits.finish(row.id, launch: firstLaunch, outcome: .stillRunning)
        // No launch for a moment (its process couldn't be read): kept, not shown.
        quits.keep([textEditRow(nil)])
        #expect(quits.state(of: textEditRow(nil)) == nil)
        quits.keep([row])
        #expect(quits.state(of: row) == .stillRunning)
        // The row is gone: so is its outcome.
        quits.keep([])
        #expect(quits.state(of: row) == nil)
    }

    @Test func anOutcomeWholeCouldntReadSaysItAsked() {
        #expect(ConsumerQuitState(.requestSent) == .asked)
        #expect(ConsumerQuitState(.unknown) == .asked)
        #expect(ConsumerQuitState(.requestSent).note == "asked to quit")
        #expect(ConsumerQuitState(.stillRunning).note == "still running")
        #expect(ConsumerQuitState(.terminated) == .quit)
        for outcome in [QuitOutcome.targetChanged, .expired, .cancelled] {
            #expect(ConsumerQuitState(outcome) == .notQuit)
        }
        #expect(!ConsumerQuitState.asked.isFinal)
    }

    @Test func quitHidesWhenTheLaunchChangesUnderThePointer() {
        var hover = QuitHover()
        #expect(!hover.shows(firstLaunch))
        hover.pointer(inside: true, launch: firstLaunch)
        #expect(hover.shows(firstLaunch))
        #expect(hover.armed == firstLaunch)
        // A reading comes with the relaunched app while the pointer stays.
        #expect(!hover.shows(relaunch))
        // Back to the launch it arrived on (a read that missed it, then found it): it shows again.
        #expect(hover.shows(firstLaunch))
        // Only a fresh hover shows it for the new launch.
        hover.pointer(inside: false, launch: relaunch)
        #expect(!hover.shows(relaunch))
        hover.pointer(inside: true, launch: relaunch)
        #expect(hover.shows(relaunch))
        // A row with no launch never shows Quit.
        hover.pointer(inside: true, launch: nil)
        #expect(!hover.shows(nil))
    }
}

@Suite struct QuitPlansTests {
    private let observed = QuitPlans.Observed(memoryBytes: 1, cpuPercent: 2, gpuPercent: nil, observedAt: .distantPast)

    @Test func aPlanIsUsedOnce() {
        let plans = QuitPlans()
        let plan = plans.add(textEditTarget, observed: observed)
        #expect(plan.id.hasPrefix("quit-"))
        #expect(plan.expiresAt.timeIntervalSince(plan.createdAt) == 300)
        #expect(plan.deadline > ContinuousClock.now + .seconds(299))
        #expect(plans.take(plan.id) == .found(plan))
        #expect(plans.take(plan.id) == .unknown)
        #expect(plans.take("quit-0000000000000000") == .unknown)
    }

    @Test func idsDiffer() {
        let plans = QuitPlans()
        #expect(plans.add(textEditTarget, observed: observed).id != plans.add(textEditTarget, observed: observed).id)
    }

    @Test func anOldPlanIsExpiredThenForgotten() {
        let clock = TestClock()
        let plans = QuitPlans(clock: clock.now)
        let plan = plans.add(textEditTarget, observed: observed)
        clock.advance(.seconds(301))
        #expect(plans.take(plan.id) == .expired(plan))
        #expect(plans.take(plan.id) == .unknown)

        let old = plans.add(textEditTarget, observed: observed)
        clock.advance(.seconds(300) + QuitPlans.expiredKept + .seconds(1))
        _ = plans.add(textEditTarget, observed: observed)
        #expect(plans.count == 1)
        #expect(plans.take(old.id) == .unknown)
    }

    @Test func theWallClockGoingBackDoesntExtendAPlan() {
        // Five minutes pass on the monotonic clock while the Mac's clock is set back an hour.
        let clock = TestClock()
        let plans = QuitPlans(now: clock.date, clock: clock.now)
        let plan = plans.add(textEditTarget, observed: observed)
        clock.advance(.seconds(300))
        clock.setWall(by: -3600)
        #expect(plans.take(plan.id) == .expired(plan))
    }

    @Test func atMostLimitPlansTheOldestGoes() {
        #expect(QuitPlans.limit == 16)
        let clock = TestClock()
        let plans = QuitPlans(now: clock.date, clock: clock.now)
        let added = (0..<QuitPlans.limit).map { _ in
            clock.advance(.seconds(1))
            // The wall clock going back doesn't make a later plan look older, or expire sooner.
            clock.setWall(by: -100)
            return plans.add(textEditTarget, observed: observed)
        }
        #expect(plans.count == QuitPlans.limit)
        let newest = plans.add(textEditTarget, observed: observed)
        #expect(plans.count == QuitPlans.limit)
        #expect(plans.take(added[0].id) == .unknown)
        #expect(plans.take(added[1].id) == .found(added[1]))
        #expect(plans.take(newest.id) == .found(newest))

        for _ in 0..<100 { _ = plans.add(textEditTarget, observed: observed) }
        #expect(plans.count == QuitPlans.limit)
    }
}

private func services(
    _ fake: FakeTable, plans: QuitPlans = QuitPlans(), whileMeasuring: (@Sendable () -> Void)? = nil,
    quitQueue: DispatchQueue? = nil, applies: QuitAdmission = QuitAdmission()
) -> (ConsumersService, QuitService) {
    let sampler = ConsumerSampler(table: fake.table, sleep: { _ in whileMeasuring?() })
    return (
        ConsumersService(sampler: sampler),
        QuitService(
            sampler: sampler, quitter: quitter(fake, queue: quitQueue), plans: plans, applies: applies,
            now: { Date(timeIntervalSince1970: 1_800_000_000) })
    )
}

private func object(_ reply: IPCReply) throws -> [String: Any] {
    guard case .data(let value) = reply else {
        Issue.record("expected data, got \(reply)")
        return [:]
    }
    let data = try WholeJSON.makeEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func failure(_ reply: IPCReply) -> WholeError? {
    if case .failure(let error) = reply { return error }
    return nil
}

@Suite struct ConsumersServiceTests {
    @Test func memoryHasNoPathsAndOneValuePerRow() async throws {
        let fake = FakeTable(
            [textEditProcess, process(7, "node", path: "/Users/me/Downloads/node", memory: 9)], apps: [textEditApp])
        let (consumers, _) = services(fake)
        let raw = await consumers.respond(to: "sys.consumers", params: .object(["resource": .string("memory")]))
        let reply = try object(raw)
        #expect(Set(reply.keys) == ["resource", "sampledAt", "approximate", "consumers"])
        #expect(reply["resource"] as? String == "memory")
        #expect(reply["approximate"] as? Bool == false)
        let rows = try #require(reply["consumers"] as? [[String: Any]])
        #expect(rows.count == 2)
        #expect(Set(rows[0].keys) == ["name", "kind", "bundleId", "pid", "processes", "memoryBytes", "quittable"])
        #expect(rows[0]["name"] as? String == "TextEdit")
        #expect(rows[0]["memoryBytes"] as? Int == 50_000_000)
        #expect(rows[0]["quittable"] as? Bool == true)
        #expect(Set(rows[1].keys) == ["name", "kind", "pid", "processes", "memoryBytes", "quittable"])
        #expect(rows[1]["kind"] as? String == "process")
        guard case .data(let value) = raw else { return }
        let text = String(decoding: try WholeJSON.makeEncoder().encode(value), as: UTF8.self)
        #expect(!text.contains("/Users/me"))
        #expect(!text.contains("/System/Applications"))
    }

    @Test func twoCopiesAreNotQuittable() async throws {
        let fake = FakeTable(
            [textEditProcess, process(301, "TextEdit", path: textEditProcess.path, memory: 1)],
            apps: [textEditApp, app(301, "com.apple.TextEdit", textEditPath, name: "TextEdit")])
        let (consumers, _) = services(fake)
        let rows = try #require(
            try object(await consumers.respond(to: "sys.consumers", params: .object(["resource": .string("memory")])))[
                "consumers"] as? [[String: Any]])
        #expect(rows.count == 1)
        #expect(rows[0]["processes"] as? Int == 2)
        #expect(rows[0]["quittable"] as? Bool == false)
    }

    @Test func cpuAndGpuHaveTheirWindow() async throws {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock { $0.gpu = [GPUClientReading(entryID: 1, pid: 300, name: "TextEdit", gpuNanoseconds: 0)] }
        let (consumers, _) = services(fake)
        let cpu = try object(
            await consumers.respond(to: "sys.consumers", params: .object(["resource": .string("cpu")])))
        #expect(cpu["windowMs"] as? Int == 1000)
        #expect(try #require(cpu["consumers"] as? [[String: Any]]).first?["cpuPercent"] as? Double == 0)
        let gpu = try object(
            await consumers.respond(to: "sys.consumers", params: .object(["resource": .string("gpu")])))
        #expect(gpu["approximate"] as? Bool == true)
        #expect(try #require(gpu["consumers"] as? [[String: Any]]).first?["gpuPercent"] as? Double == 0)
    }

    @Test func noGPUClientsIsAFailureNotAnEmptyList() async {
        // What the registry parsing gives when the driver exposes no usable counter (GPURegistryParsingTests).
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock { $0.gpu = GPUClientReading.clients(accelerators: 1, entries: []) }
        let (consumers, _) = services(fake)
        #expect(
            failure(await consumers.respond(to: "sys.consumers", params: .object(["resource": .string("gpu")])))?.code
                == .internal)
    }

    @Test(arguments: [JSONValue.object([:]), .object(["resource": .string("disk")]), .object(["resource": .int(1)])])
    func anUnknownResourceIsAUsageError(_ params: JSONValue) async {
        let (consumers, _) = services(FakeTable([], apps: []))
        #expect(failure(await consumers.respond(to: "sys.consumers", params: params))?.code == .usage)
    }
}

@Suite struct QuitServiceTests {
    private func plan(_ service: QuitService, _ bundleID: String) async -> IPCReply {
        await service.respond(to: "sys.quit.plan", params: .object(["bundleId": .string(bundleID)]))
    }

    private func apply(_ service: QuitService, _ id: String) async -> IPCReply {
        await service.respond(to: "sys.quit.apply", params: .object(["planId": .string(id)]))
    }

    @Test func aPlanNamesOneAppAndSendsNothing() async throws {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let (_, quit) = services(fake)
        let reply = try object(await plan(quit, "com.apple.TextEdit"))
        #expect(Set(reply.keys) == ["planId", "app", "observed", "expiresAt"])
        let app = try #require(reply["app"] as? [String: Any])
        #expect(Set(app.keys) == ["name", "bundleId", "pid", "startedAt"])
        #expect(app["pid"] as? Int == 300)
        let observed = try #require(reply["observed"] as? [String: Any])
        #expect(observed["memoryBytes"] as? Int == 50_000_000)
        #expect(observed["cpuPercent"] as? Double == 0)
        #expect(observed["gpuPercent"] is NSNull)
        #expect(fake.terminateCalls == 0)
    }

    @Test func applyQuitsThePlannedAppOnce() async throws {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let (_, quit) = services(fake)
        let id = try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String)
        let reply = try object(await apply(quit, id))
        #expect(reply["outcome"] as? String == "terminated")
        #expect(fake.terminated == [300])
        #expect(failure(await apply(quit, id))?.code == .planNotFound)
        #expect(fake.terminated == [300])
    }

    @Test func applyReportsEachOutcome() async throws {
        func outcome(_ setUp: @Sendable (FakeTable, inout FakeTable.State) -> Void) async throws -> String? {
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            let (_, quit) = services(fake)
            let id = try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String)
            fake.state.withLock { setUp(fake, &$0) }
            return try object(await apply(quit, id))["outcome"] as? String
        }
        #expect(try await outcome { $1.quitsWhenAsked = false } == "stillRunning")
        #expect(try await outcome { $1.terminateResult = false } == "refused")
        #expect(try await outcome { $1.processes[300]?.start = laterStart } == "targetChanged")
        #expect(try await outcome { $1.apps = [app(300, "com.example.Other", textEditPath)] } == "targetChanged")
        // The same app relaunched at the same pid is another instance: not the one the plan named.
        #expect(try await outcome { fake, state in state.apps = [fake.adopt(textEditApp)] } == "targetChanged")
        #expect(
            try await outcome {
                $1.processes = [:]
                $1.apps = []
            } == "targetChanged")
    }

    @Test func applyAfterThePlansTimeIsExpiredAndSendsNothing() async throws {
        let clock = TestClock()
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let (_, quit) = services(fake, plans: QuitPlans(clock: clock.now))
        let id = try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String)
        clock.advance(.seconds(301))
        #expect(try object(await apply(quit, id))["outcome"] as? String == "expired")
        #expect(fake.terminateCalls == 0)
    }

    @Test func settingTheClockBackNeverExtendsAPlan() async throws {
        // The Mac's clock is set back an hour while five minutes pass: when the plan is taken, and during the
        // quitter's last read (the plan was taken in time). Both are expired, and nothing is sent.
        for duringTheLastRead in [false, true] {
            let clock = TestClock()
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            let sampler = ConsumerSampler(table: fake.table, sleep: { _ in })
            let quit = QuitService(
                sampler: sampler, quitter: quitter(fake, clock: clock),
                plans: QuitPlans(now: clock.date, clock: clock.now), now: clock.date)
            let id = try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String)
            let gate = Gate()
            if duringTheLastRead {
                fake.holdLastRead(gate)
            } else {
                clock.advance(.seconds(300))
                clock.setWall(by: -3600)
            }
            let task = Task { try object(await apply(quit, id))["outcome"] as? String }
            if duringTheLastRead {
                try await gate.waitUntilHeld()
                clock.advance(.seconds(300))
                clock.setWall(by: -3600)
                gate.open()
            }
            #expect(try await task.value == "expired")
            #expect(fake.terminateCalls == 0)
        }
    }

    @Test func aPlanOnlyNamesAQuittableRunningApp() async {
        let finderPath = "/System/Library/CoreServices/Finder.app"
        let fake = FakeTable(
            [
                process(400, "Finder", path: "\(finderPath)/Contents/MacOS/Finder"),
                process(500, "a", path: "/Applications/Two.app/Contents/MacOS/a"),
                process(501, "b", path: "/Applications/Two.app/Contents/MacOS/b"),
            ],
            apps: [
                app(400, "com.apple.finder", finderPath), app(500, "com.example.two", "/Applications/Two.app"),
                app(501, "com.example.two", "/Applications/Two.app"),
            ])
        let (_, quit) = services(fake)
        #expect(failure(await plan(quit, "com.apple.TextEdit"))?.code == .appNotRunning)
        #expect(failure(await plan(quit, "com.apple.finder"))?.code == .appNotQuittable)
        #expect(failure(await plan(quit, "dev.whole.app"))?.code == .appNotRunning)
        // Two copies: a plan can't name just one.
        #expect(failure(await plan(quit, "com.example.two"))?.code == .appNotQuittable)
        // None of them measured anything; only Finder, the one candidate, had its process read (who it is).
        #expect(fake.state.withLock { $0.listings == 0 && $0.gpuReads == 0 && $0.metricReads == 0 })
        #expect(fake.state.withLock { $0.identityReads } == 1)
        #expect(fake.terminateCalls == 0)
    }

    @Test func aRefusedPlanReadsNoProcessOfAnyRunningApp() async {
        // Many running apps, and a bundle id none of them has: refused from the list of apps alone.
        let apps = (0..<20).map { app(1000 + $0, "com.example.app\($0)", "/Applications/App\($0).app") }
        let processes = (0..<20).map { process(1000 + $0, "a", path: "/Applications/App\($0).app/Contents/MacOS/a") }
        let fake = FakeTable(processes, apps: apps)
        let (_, quit) = services(fake)
        #expect(failure(await plan(quit, "com.example.missing"))?.code == .appNotRunning)
        #expect(fake.state.withLock { $0.metricReads == 0 && $0.identityReads == 0 })
        #expect(fake.state.withLock { $0.listings == 0 && $0.gpuReads == 0 })
    }

    @Test func aCopyLaunchedAfterThePlanDoesntStopItsQuit() async throws {
        // The plan named the one TextEdit running; another copy launched before the apply. The apply quits the planned
        // instance, the one the user agreed to, and only it: the copy gets no request.
        for copy in lateCopies {
            let fake = FakeTable([textEditProcess], apps: [textEditApp])
            let (_, quit) = services(fake)
            let id = try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String)
            let late = fake.adopt(copy.app)
            fake.state.withLock {
                $0.apps.append(late)
                $0.processes[301] = copy.process
            }
            // A plan made now would be refused: with two copies, the app's row is ambiguous. That's settled when a
            // plan is made, and the plan made before the copy launched named one instance.
            #expect(failure(await plan(quit, "com.apple.TextEdit"))?.code == .appNotQuittable)
            #expect(try object(await apply(quit, id))["outcome"] as? String == "terminated")
            #expect(fake.terminateCalls == 1)
            #expect(fake.terminated == [300])
            #expect(late.handle?.isTerminated == false)
        }
    }

    @Test func appliesAtWorkAreCappedUntilTheQuitterIsDone() async throws {
        let limit = QuitAdmission.defaultLimit
        #expect(limit == 4)
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let queue = DispatchQueue(label: "test.quit.held")
        let applies = QuitAdmission()
        let (_, quit) = services(fake, quitQueue: queue, applies: applies)
        var ids: [String] = []
        for _ in 0...limit {
            ids.append(try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String))
        }

        // The quitter stalls: `limit` applies wait on its queue.
        queue.suspend()
        let held = ids.prefix(limit).map { id in
            Task { await quit.respond(to: "sys.quit.apply", params: .object(["planId": .string(id)])) }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while applies.outstanding < limit, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(applies.outstanding == limit)
        // Their callers go away; their work is still queued, so it still counts.
        for task in held { task.cancel() }
        try await Task.sleep(for: .milliseconds(20))
        // One more is refused at once; admitted, it would wait on the held queue, so it's given 2 s to answer.
        let answer = Mutex<IPCReply?>(nil)
        let extraID = ids[limit]
        let extra = Task {
            let reply = await quit.respond(to: "sys.quit.apply", params: .object(["planId": .string(extraID)]))
            answer.withLock { $0 = reply }
        }
        let answerBy = ContinuousClock.now + .seconds(2)
        while answer.withLock({ $0 }) == nil, ContinuousClock.now < answerBy {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(answer.withLock { $0 }.flatMap(failure)?.code == .quitBusy)
        #expect(applies.outstanding == limit)
        guard answer.withLock({ $0 }) != nil else {
            queue.resume()
            _ = await extra.value
            return
        }

        // Once the queue drains, the slots free, and the refused apply's plan is still there to apply.
        queue.resume()
        for task in held { _ = await task.value }
        #expect(applies.outstanding == 0)
        #expect(fake.terminateCalls == 0, "the withdrawn applies sent nothing")
        #expect(try object(await apply(quit, ids[limit]))["outcome"] as? String == "terminated")
        #expect(fake.terminated == [300])
        #expect(applies.outstanding == 0)
    }

    @Test func aBundleIDWithOneEligibleCopyIsStillAmbiguous() async {
        // One copy Whole would quit, and one it wouldn't (background-only): the bundle id names two apps.
        let fake = FakeTable(
            [
                process(500, "a", path: "/Applications/Two.app/Contents/MacOS/a"),
                process(501, "b", path: "/Users/me/Two.app/Contents/MacOS/b"),
            ],
            apps: [
                app(500, "com.example.two", "/Applications/Two.app"),
                app(501, "com.example.two", "/Users/me/Two.app", policy: .prohibited),
            ])
        let (_, quit) = services(fake)
        let error = failure(await plan(quit, "com.example.two"))
        #expect(error?.code == .appNotQuittable)
        #expect(error?.message.contains("More than one copy") == true)
        #expect(fake.state.withLock { $0.listings == 0 && $0.metricReads == 0 && $0.identityReads == 0 })
    }

    @Test func oneBundleUnderTwoBundleIDsIsAmbiguous() async {
        // Two bundle ids, one bundle (spelled two ways): neither id names just one app.
        let fake = FakeTable(
            [
                process(500, "a", path: "/Applications/Two.app/Contents/MacOS/a"),
                process(501, "a", path: "/Applications/Two.app/Contents/MacOS/a"),
            ],
            apps: [
                app(500, "com.example.two", "/Applications/Two.app"),
                app(501, "com.example.other", "/Applications//./two.app/"),
            ])
        let (_, quit) = services(fake)
        #expect(failure(await plan(quit, "com.example.two"))?.code == .appNotQuittable)
        #expect(failure(await plan(quit, "com.example.other"))?.code == .appNotQuittable)
        #expect(fake.state.withLock { $0.metricReads == 0 && $0.identityReads == 0 })
    }

    @Test func aPlanIsRefusedWhenTheAppChangesWhileItsMeasured() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let (_, quit) = services(
            fake, whileMeasuring: { fake.state.withLock { $0.processes[300]?.start = laterStart } })
        #expect(failure(await plan(quit, "com.apple.TextEdit"))?.code == .appNotRunning)
        let (_, again) = services(
            fake,
            whileMeasuring: {
                let copy = fake.adopt(app(301, "com.apple.TextEdit", textEditPath))
                fake.state.withLock {
                    $0.processes[300]?.start = start
                    $0.apps.append(copy)
                }
            })
        #expect(failure(await plan(again, "com.apple.TextEdit"))?.code == .appNotQuittable)
        #expect(fake.terminateCalls == 0)
    }

    @Test(arguments: [
        JSONValue.object([:]), .object(["bundleId": .string("")]), .object(["bundleId": .string("com.x/../y")]),
        .object(["bundleId": .int(300)]), .object(["pid": .int(300)]),
    ])
    func planTakesOnlyABundleID(_ params: JSONValue) async {
        let (_, quit) = services(FakeTable([textEditProcess], apps: [textEditApp]))
        #expect(failure(await quit.respond(to: "sys.quit.plan", params: params))?.code == .usage)
    }

    @Test(arguments: [JSONValue.object([:]), .object(["planId": .string("../x")]), .object(["planId": .int(1)])])
    func applyTakesOnlyAPlanID(_ params: JSONValue) async {
        let (_, quit) = services(FakeTable([textEditProcess], apps: [textEditApp]))
        #expect(failure(await quit.respond(to: "sys.quit.apply", params: params))?.code == .usage)
    }

    @Test func otherMethodsAreUnsupported() async {
        let (_, quit) = services(FakeTable([], apps: []))
        #expect(failure(await quit.respond(to: "sys.quit.force", params: .object([:])))?.code == .unsupportedMethod)
    }

    @Test func planDistinguishesExitedAndUnreadableFromNotQuittable() async {
        // Process exited between apps() and identity(): appNotRunning, not appNotQuittable.
        let gone = FakeTable([], apps: [textEditApp])
        let (_, goneQuit) = services(gone)
        #expect(failure(await plan(goneQuit, "com.apple.TextEdit"))?.code == .appNotRunning)

        // Process still exists, but identity read fails: internal unreadable error, not appNotQuittable.
        let unreadable = FakeTable([textEditProcess], apps: [textEditApp])
        unreadable.state.withLock {
            $0.unreadable.insert(300)
            $0.exists = true
        }
        let (_, unreadableQuit) = services(unreadable)
        #expect(failure(await plan(unreadableQuit, "com.apple.TextEdit"))?.code == .internal)
    }

    @Test func quitBusyReportsConfiguredAdmissionLimit() async throws {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let queue = DispatchQueue(label: "test.quit.customLimit")
        let applies = QuitAdmission(limit: 2)
        let (_, quit) = services(fake, quitQueue: queue, applies: applies)
        var ids: [String] = []
        for _ in 0..<3 {
            ids.append(try #require(try object(await plan(quit, "com.apple.TextEdit"))["planId"] as? String))
        }
        queue.suspend()
        let held = ids.prefix(2).map { id in
            Task { await quit.respond(to: "sys.quit.apply", params: .object(["planId": .string(id)])) }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while applies.outstanding < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        let busy = failure(await apply(quit, ids[2]))
        #expect(busy?.code == .quitBusy)
        #expect(busy?.message.contains("2 quit requests") == true)
        for task in held { task.cancel() }
        queue.resume()
        for task in held { _ = await task.value }
    }

    @Test func consumersReportSanitizesBundleID() {
        let consumer = Consumer(
            id: "/applications/odd.app", name: "Odd", kind: .app, bundleID: "\u{202E}com.example.odd\u{001B}",
            bundlePath: "/Applications/Odd.app", pid: 12, processes: 1, value: 100, target: nil)
        let entry = ConsumersReport.Entry(consumer, resource: .memory)
        #expect(entry.bundleId == "com.example.odd")
    }
}

@Suite struct CleanAppQuitsTests {
    private func quits(_ fake: FakeTable) -> CleanAppQuits {
        CleanAppQuits(
            sampler: ConsumerSampler(table: fake.table, sleep: { _ in }), quitter: quitter(fake),
            wait: .milliseconds(30))
    }

    @Test func onlyThePickedRunningAppIsATarget() async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let found = await quits(fake).discover(["com.apple.TextEdit": "TextEdit", "org.example.closed": "Closed"])
        #expect(found.targets.map(\.name) == ["TextEdit"] && found.unasked.isEmpty)
        #expect(await quits(fake).discover(["org.example.closed": "Closed"]) == .init())
        #expect(fake.terminateCalls == 0)
    }

    /// Two copies at discovery, both gone before the fresh plan: neither was asked, so their caches stay.
    @Test func twoCopiesAreNeverAskedAndKeepTheirCachesAfterBothQuit() async {
        var copy = textEditApp
        copy.pid = 301
        var process = textEditProcess
        process.pid = 301
        let fake = FakeTable([textEditProcess, process], apps: [textEditApp, copy])
        let quits = quits(fake)
        let found = await quits.discover(["com.apple.TextEdit": "TextEdit"])
        #expect(found.targets.isEmpty && found.unasked == ["com.apple.TextEdit": "TextEdit"])
        fake.state.withLock { ($0.apps, $0.processes) = ([], [:]) }
        let stayed = await quits.quit(found.targets) { _ in true }
        let kept = found.kept(stayed)
        #expect(kept.map(\.bundleID) == ["com.apple.TextEdit"] && kept.map(\.name) == ["TextEdit"])
        #expect(fake.terminateCalls == 0)
    }

    /// Only an app the list was read without, or whose process the kernel says is gone, counts as gone. One that
    /// can't be read, or that Whole doesn't quit, is kept.
    @Test func anAppWholeCantAskIsKeptUnlessItIsKnownToBeGone() async {
        let names = ["com.apple.TextEdit": "TextEdit"]
        let unreadable = FakeTable([textEditProcess], apps: [textEditApp])
        unreadable.state.withLock { $0.unreadable = [300] }
        #expect(await quits(unreadable).discover(names) == .init(unasked: names))

        let otherUser = FakeTable(
            [process(300, "TextEdit", path: "\(textEditPath)/Contents/MacOS/TextEdit", uid: 502)], apps: [textEditApp])
        #expect(await quits(otherUser).discover(names) == .init(unasked: names))

        let exited = FakeTable([], apps: [textEditApp])
        #expect(await quits(exited).discover(names) == .init())

        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let unlisted = CleanAppQuits(
            sampler: ConsumerSampler(table: fake.table, readTimeout: .zero, sleep: { _ in }), quitter: quitter(fake),
            wait: .milliseconds(30))
        #expect(await unlisted.discover(names) == .init(unasked: names))
        #expect([unreadable, otherUser, exited, fake].allSatisfy { $0.terminateCalls == 0 })
    }

    /// A target that changed before the request is gone only when a look says so: one that quit on its own is, one
    /// that can't be read or is still running (no longer one Whole quits) stays, and none of them is asked.
    @Test(arguments: ["quit", "unreadable", "ineligible"]) func aChangedTargetIsGoneOnlyWhenSeenGone(
        change: String
    ) async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let found = await quits(fake).discover(["com.apple.TextEdit": "TextEdit"])
        #expect(found.targets.map(\.name) == ["TextEdit"])
        fake.state.withLock { state in
            switch change {
            case "quit": state.beforeTerminate = { ($0.apps, $0.processes) = ([], [:]) }
            // The last read before the request fails, and the kernel can't say whether the process exists.
            case "unreadable": state.beforeTerminate = { ($0.unreadable, $0.exists) = ([300], nil) }
            default: state.processes[300]?.path = "/Users/me/Downloads/TextEdit"
            }
        }
        let gone = Mutex<[String]>([])
        let stayed = await quits(fake).quit(found.targets) { target in
            gone.withLock { $0.append(target.name) }
            return true
        }
        #expect(stayed.map(\.name) == (change == "quit" ? [] : ["TextEdit"]))
        #expect(gone.withLock { $0 } == (change == "quit" ? ["TextEdit"] : []))
        #expect(found.kept(stayed).map(\.bundleID) == (change == "quit" ? [] : ["com.apple.TextEdit"]))
        #expect(fake.terminateCalls == 0)
    }

    @Test(arguments: [true, false]) func itAsksOnceAndSaysWhoStayed(leaves: Bool) async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        fake.state.withLock { $0.quitsWhenAsked = leaves }
        let gone = Mutex<[String]>([])
        let stayed = await quits(fake).quit([fake.target()]) { target in
            gone.withLock { $0.append(target.name) }
            return true
        }
        #expect(stayed.map(\.name) == (leaves ? [] : ["TextEdit"]))
        #expect(gone.withLock { $0 } == (leaves ? ["TextEdit"] : []))
        #expect(fake.terminateCalls == 1)
    }

    /// Skip comes as the app goes: right before the request (it had already quit, `targetChanged`) or right after it
    /// (`terminated`). Either way it was still being waited for, so it stays skipped.
    @Test(arguments: [false, true]) func anAppThatGoesAsSkipIsHitStaysSkipped(afterRequest: Bool) async {
        let fake = FakeTable([textEditProcess], apps: [textEditApp])
        let queue = DispatchQueue(label: "test.quit")
        queue.suspend()
        let wait = Mutex<Task<[QuitTarget], Never>?>(nil)
        let skip: @Sendable (inout FakeTable.State) -> Void = { state in
            (state.apps, state.processes) = ([], [:])
            wait.withLock { $0?.cancel() }
        }
        fake.state.withLock { if afterRequest { $0.afterTerminate = skip } else { $0.beforeTerminate = skip } }
        let quits = CleanAppQuits(
            sampler: ConsumerSampler(table: fake.table, sleep: { _ in }), quitter: quitter(fake, queue: queue),
            wait: .milliseconds(30))
        let target = fake.target()
        let gone = Mutex<[String]>([])
        let task = Task {
            await quits.quit([target]) { target in
                gone.withLock { $0.append(target.name) }
                return true
            }
        }
        wait.withLock { $0 = task }
        queue.resume()
        #expect(await task.value.map(\.name) == ["TextEdit"])
        #expect(gone.withLock { $0 }.isEmpty)
        #expect(fake.terminateCalls == (afterRequest ? 1 : 0))
    }

    /// Skip while Chrome's helpers are still closing, after TextEdit was seen to go: TextEdit stays gone, and Chrome
    /// stays skipped even though it quit.
    @Test func skipDuringTheHelperWaitKeepsWhatHadAlreadyGone() async {
        let fake = FakeTable([textEditProcess, chrome, chromeHelper(101)], apps: [textEditApp, chromeApp])
        let queue = DispatchQueue(label: "test.quit")
        queue.suspend()
        let wait = Mutex<Task<[QuitTarget], Never>?>(nil)
        let gone = Mutex<[String]>([])
        let sampler = ConsumerSampler(table: fake.table) { _ in
            let deadline = ContinuousClock.now + .seconds(5)
            while gone.withLock({ $0.isEmpty }), ContinuousClock.now < deadline { await Task.yield() }
            wait.withLock { $0?.cancel() }
        }
        let quits = CleanAppQuits(sampler: sampler, quitter: quitter(fake, queue: queue), wait: .milliseconds(30))
        let targets = [fake.target(100), fake.target(300)]
        let task = Task {
            await quits.quit(targets) { target in
                gone.withLock { $0.append(target.name) }
                return true
            }
        }
        wait.withLock { $0 = task }
        queue.resume()
        #expect(await task.value.map(\.name) == ["Google Chrome"])
        #expect(gone.withLock { $0 } == ["TextEdit"])
        #expect(Set(fake.terminated) == [100, 300])
    }
}
