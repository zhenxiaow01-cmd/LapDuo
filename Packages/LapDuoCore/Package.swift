// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LapDuoCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LapDuoCore",
            targets: ["LapDuoCore"]
        )
    ],
    targets: [
        .target(
            name: "LapDuoCore",
            path: "Sources/LapDuoCore"
        ),
        .testTarget(
            name: "LapDuoCoreTests",
            dependencies: ["LapDuoCore"],
            path: "Tests/LapDuoCoreTests"
        )
    ]
)
