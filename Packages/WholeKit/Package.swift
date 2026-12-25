// swift-tools-version: 6.2
import PackageDescription

// Release is built for size, like the app (Config/Base.xcconfig).
let releaseSize: [SwiftSetting] = [.unsafeFlags(["-Osize"], .when(configuration: .release))]

// WholeKit holds all of Whole's logic. It is shared by the app and the `whole` CLI and is
// tested on its own with `swift test`. Swift 6 language mode; nonisolated by default.
let package = Package(
    name: "WholeKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "WholeKit", targets: ["WholeKit"]),
        .library(name: "WholeCLICore", targets: ["WholeCLICore"]),
        .library(name: "WholeAwakeHelperCore", targets: ["WholeAwakeHelperCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2")
    ],
    targets: [
        .target(name: "WholeKit", dependencies: ["CWholeShims", "WholeAwakeHelperCore"], swiftSettings: releaseSize),
        // What the root lid helper runs, apart from WholeKit so that process links nothing else.
        .target(
            name: "WholeAwakeHelperCore",
            swiftSettings: releaseSize,
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Security")]
        ),
        // C shims for system interfaces Swift can't call directly (SMC, HID event system). Not a product.
        .target(
            name: "CWholeShims",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .target(
            name: "WholeCLICore",
            dependencies: [
                "WholeKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: releaseSize
        ),
        // Shared test helpers (short temp dirs, in-process hosts, raw sockets). Not a product.
        .target(name: "WholeTestSupport", dependencies: ["WholeKit"], path: "Tests/WholeTestSupport"),
        .testTarget(
            name: "WholeKitTests", dependencies: ["WholeKit", "CWholeShims", "WholeTestSupport"],
            resources: [.copy("Fixtures")]),
        .testTarget(name: "WholeCLICoreTests", dependencies: ["WholeCLICore", "WholeKit", "WholeTestSupport"]),
    ]
)
