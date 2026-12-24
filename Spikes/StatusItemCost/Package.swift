// swift-tools-version: 6.2
import PackageDescription

// Throwaway spike for issue #20: what a menu bar status item costs while idle, and how to measure it.
// Not part of the app, WholeKit or CI. See docs/research/IDLE-COST.md.
let package = Package(
    name: "StatusItemCost",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "statuscost", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "rusage"),
    ]
)
