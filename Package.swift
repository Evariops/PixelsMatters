// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PixelsMatters",
    platforms: [.macOS(.v26)], // Liquid Glass
    targets: [
        .executableTarget(
            name: "PixelsMatters",
            path: "Sources/PixelsMatters"
        ),
        .testTarget(
            name: "PixelsMattersTests",
            dependencies: ["PixelsMatters"],
            path: "Tests/PixelsMattersTests"
        ),
    ]
)
