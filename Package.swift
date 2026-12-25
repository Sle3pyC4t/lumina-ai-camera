// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LuminaCamera",
    platforms: [
        .macOS(.v14),
        .iOS("18.0")
    ],
    products: [
        .library(
            name: "LuminaCore",
            targets: ["LuminaCore"]
        ),
        .executable(
            name: "LuminaTestRunner",
            targets: ["LuminaTestRunner"]
        )
    ],
    targets: [
        .target(
            name: "LuminaCore",
            path: "Sources/LuminaCore"
        ),
        .executableTarget(
            name: "LuminaTestRunner",
            dependencies: ["LuminaCore"],
            path: "Sources/LuminaTestRunner"
        ),
        .testTarget(
            name: "LuminaCoreTests",
            dependencies: ["LuminaCore"],
            path: "Tests/LuminaCoreTests"
        )
    ]
)
