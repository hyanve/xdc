// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "XDCCore",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "XDCCore",
            targets: ["XDCCore"]
        )
    ],
    targets: [
        .target(
            name: "XDCCore",
            path: "Sources/XDCCore"
        ),
        .testTarget(
            name: "XDCCoreTests",
            dependencies: ["XDCCore"],
            path: "Tests/XDCCoreTests"
        )
    ]
)
