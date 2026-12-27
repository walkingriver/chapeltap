// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChapelTap",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ChapelTap", targets: ["ChapelTap"]),
        .library(name: "ChapelTapCore", targets: ["ChapelTapCore"])
    ],
    targets: [
        .target(name: "ChapelTapCore"),
        .executableTarget(
            name: "ChapelTap",
            dependencies: ["ChapelTapCore"]
        ),
        .testTarget(
            name: "ChapelTapCoreTests",
            dependencies: ["ChapelTapCore"]
        )
    ]
)
