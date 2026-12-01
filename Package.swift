// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NinebotFighterHUD",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "NavHUDCore", targets: ["NavHUDCore"])
    ],
    targets: [
        .target(
            name: "CKCP",
            path: "Sources/CKCP",
            publicHeadersPath: "include"
        ),
        .target(
            name: "NavHUDCore",
            dependencies: ["CKCP"],
            path: "Sources/NavHUDCore"
        ),
        .testTarget(
            name: "NavHUDCoreTests",
            dependencies: ["NavHUDCore"],
            path: "Tests/NavHUDCoreTests"
        )
    ]
)
