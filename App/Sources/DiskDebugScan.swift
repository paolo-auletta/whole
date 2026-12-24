#if DEBUG
    import Foundation
    import WholeKit

    /// Scans made by hand for the disk analyzer (the window's Disk section and the popover's drawer), Debug only, so it
    /// can be looked at and screenshotted without scanning: `-WholeDebugDiskScan disk` (a finished scan of the startup
    /// disk, two hours old, with hidden space), `home` (of the home folder alone, as an older build scanned it, with
    /// the rest of the disk not scanned; `YES` too), `many` (the disk's with hundreds of folders, for scrolling), `scanning` (a scan that never moves; Stop ends it) or
    /// `rescanning` (one that never moves over the disk scan) or `refreshing` (the same in the background), with `-WholeDebugWindow dark` or, in the full app,
    /// `-WholeDebugPanel dark -WholeDebugPanelDrawer disk`. `live` starts a real scan of the startup disk at launch
    /// instead (for measuring).
    /// The folders have their usual names, so their categories (`DiskCategoryRules`) are the real rules' and the bar,
    /// the rows and the bar's hover show them.
    enum DiskDebugScan {
        static var mode: String? { UserDefaults.standard.string(forKey: "WholeDebugDiskScan") }

        static func start(in disk: DiskAnalyzerModel, mode: String) {
            if mode == "live" { return disk.start() }
            show(in: disk, mode: mode)
        }

        private static func show(in disk: DiskAnalyzerModel, mode: String) {
            let volume = DiskUsage(
                totalBytes: 494_384_795_648, availableBytes: 87_300_000_000, purgeableBytes: 6_100_000_000)
            let home = userHomeDirectory() ?? NSHomeDirectory()
            if mode == "rescanning" || mode == "refreshing" { show(in: disk, mode: "disk") }
            if mode == "scanning" || mode == "rescanning" || mode == "refreshing" {
                let progress = DiskScanProgress(
                    phase: .scanning, entries: 412_880, allocatedBytes: 148_200_000_000,
                    currentFolder: home
                        + "/Library/Developer/Xcode/DerivedData/Whole-abcdefghij/Build/Intermediates.noindex")
                return disk.scanForDebugging(progress, volume: volume, automatic: mode == "refreshing")
            }
            disk.showForDebugging(result(mode), volume: volume)
        }

        /// The finished scan made by hand for `mode` (`disk`, or the home folder's otherwise), also for the Gallery's
        /// sunburst.
        static func result(_ mode: String) -> DiskScanResult {
            let home = userHomeDirectory() ?? NSHomeDirectory()
            let totalBytes: UInt64 = 494_384_795_648
            let startupDisk = mode == "disk" || mode == "many"
            var root = startupDisk ? Self.disk(home: home) : Self.home(name: home)
            if mode == "many" {
                root.children += (1...4_000).map { i in
                    Node(
                        "many \(i) with a long folder name that has to be cut", UInt64(4_001 - i) * 900_000,
                        i == 1
                            ? (1...400).map { Node("Inside \($0)", UInt64(401 - $0) * 3_000_000) }
                            : [Node("Inside", 5_000_000)])
                }
            }
            let tree = DiskTree(folders: root.flattened())
            var result = DiskScanResult(
                root: startupDisk ? "/" : home, tree: tree, refusedFolders: 541, failedReads: 3,
                iCloudOnlyFiles: 1_204, iCloudOnlyBytes: 12_300_000_000, iCloudOnlyFolders: 2,
                volume: startupDisk ? DiskVolumeSpace(totalBytes: totalBytes, usedBytes: 401_000_000_000) : nil,
                scannedAt: Date(timeIntervalSinceNow: -7_260), duration: .milliseconds(41_300))
            // `-WholeDebugDiskNames NO`: folder names only, as a scan read back from disk.
            if UserDefaults.standard.string(forKey: "WholeDebugDiskNames") == "NO" { return result }
            result.setExampleFiles([
                ("Documents", "Budget.xlsx", 65_000_000),
                ("Scans", "Receipt.pdf", 18_000_000),
                ("DerivedData", "Build.log", 32_000_000),
                ("Movies", "Sunset.mov", 981_000_000),
            ])
            return result
        }

        private static func home(name: String) -> Node {
            Node(
                name, 0,
                [
                    Node(
                        "Library", 2_100_000_000,
                        [
                            Node(
                                "Developer", 0,
                                [
                                    Node("Xcode", 18_400_000_000, [Node("DerivedData", 14_900_000_000)]),
                                    Node("CoreSimulator", 19_800_000_000, [Node("Devices", 6_000_000_000)]),
                                ]),
                            Node("Containers", 18_700_000_000, [Node("com.apple.Safari", 1_400_000_000)]),
                            Node("Application Support", 12_400_000_000, [Node("Code", 3_100_000_000)]),
                            Node("Caches", 9_100_000_000, [Node("Homebrew", 2_200_000_000)]),
                            Node("Group Containers", 6_300_000_000, [Node("group.com.apple.notes", 800_000_000)]),
                            Node("Mail", 0, listingFailed: true),
                            Node("Messages", 0, listingFailed: true),
                        ], readable: false),
                    Node("Pictures", 200_000_000, [Node("Photos Library.photoslibrary", 37_900_000_000)]),
                    Node(
                        "Documents", 4_300_000_000,
                        [
                            Node("Projects", 12_100_000_000, [Node("whole", 2_400_000_000)]),
                            Node("Scans", 5_300_000_000),
                        ]),
                    Node(
                        "Developer", 1_000_000_000,
                        [Node("whole", 6_200_000_000, [Node(".build", 4_800_000_000)]), Node("site", 3_900_000_000)]),
                    Node("Movies", 9_800_000_000, [Node("Final Cut", 7_200_000_000)]),
                    Node("Music", 4_100_000_000, [Node("Music", 3_900_000_000)]),
                    Node("Downloads", 3_200_000_000, [Node("Installers", 1_100_000_000)]),
                    Node(".Trash", 1_200_000_000),
                    Node(".npm", 2_600_000_000, [Node("_cacache", 2_500_000_000)]),
                    Node(".cargo", 1_900_000_000, [Node("registry", 1_700_000_000)]),
                    Node("Desktop", 1_100_000_000, [Node("Screenshots", 400_000_000)]),
                    Node("Applications", 600_000_000, [Node("Chrome Apps.localized", 2_000_000)]),
                    Node("Public", 24_000, [Node("Drop Box", 0)]),
                ])
        }

        private static func disk(home: String) -> Node {
            let user = Self.home(name: (home as NSString).lastPathComponent)
            return Node(
                "/", 0,
                [
                    Node("Users", 0, [user, Node("Shared", 1_300_000_000)]),
                    Node("Applications", 0, [Node("Xcode.app", 12_900_000_000), Node("Safari.app", 100_000_000)]),
                    Node("Library", 2_000_000_000, [Node("Developer", 9_400_000_000), Node("Caches", 1_200_000_000)]),
                    Node("System", 0, [Node("Library", 13_600_000_000)]),
                    Node("private", 0, [Node("var", 6_800_000_000)], readable: false),
                    Node("opt", 0, [Node("homebrew", 4_100_000_000)]),
                ])
        }

        /// A folder with the bytes directly in it and its subfolders; its size is computed from them.
        struct Node {
            var name: String
            var bytes: UInt64
            var children: [Node]
            var listingFailed: Bool
            var readable: Bool

            init(
                _ name: String, _ bytes: UInt64, _ children: [Node] = [], listingFailed: Bool = false,
                readable: Bool = true
            ) {
                self.name = name
                self.bytes = bytes
                self.children = children
                self.listingFailed = listingFailed
                self.readable = readable && !listingFailed
            }

            var total: UInt64 { bytes + children.reduce(0) { $0 + $1.total } }
            var files: Int { Int(bytes / 3_000_000) + children.reduce(0) { $0 + $1.files } }

            /// Parents before their children, as a tree wants.
            func flattened() -> [DiskFolder] {
                var folders: [DiskFolder] = []
                func add(_ node: Node, parent: Int?) {
                    let index = folders.count
                    folders.append(
                        DiskFolder(
                            name: node.name, parent: parent, allocatedBytes: node.total, files: node.files,
                            isReadable: node.readable, listingFailed: node.listingFailed))
                    if let parent { folders[parent].children.append(index) }
                    for child in node.children { add(child, parent: index) }
                }
                add(self, parent: nil)
                return folders
            }
        }
    }
#endif
