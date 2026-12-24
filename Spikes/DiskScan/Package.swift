// swift-tools-version: 6.2
import PackageDescription

// Throwaway spike for issue #6: benchmark a getattrlistbulk disk scanner against `du` and FileManager.
// Not part of the app, WholeKit or CI. See docs/research/DISK-SCAN.md. The `whole` mode runs WholeKit's production
// scanner (#31) through the same harness.
let package = Package(
    name: "DiskScan",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../../Packages/WholeKit")],
    targets: [
        .target(name: "CScanShim"),
        .executableTarget(
            name: "diskscan", dependencies: ["CScanShim", .product(name: "WholeKit", package: "WholeKit")]),
    ]
)
