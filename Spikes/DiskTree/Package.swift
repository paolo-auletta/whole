// swift-tools-version: 6.2
import PackageDescription

// Throwaway spike: files in the disk tree (which to keep, how to store them) and FSEvents-driven rescans.
// Not part of the app, WholeKit or CI. See docs/research/DISK-TREE.md. The C shim is a copy of WholeKit's.
let package = Package(
    name: "DiskTree",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "CTreeShim"),
        .executableTarget(
            name: "disktree", dependencies: ["CTreeShim"],
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
