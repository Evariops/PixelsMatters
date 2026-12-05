// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PixelsMatters",
    platforms: [.macOS(.v26)], // Liquid Glass
    targets: [
        // The app: the menu bar panel and the settings window, around the modules below.
        .executableTarget(
            name: "PixelsMatters",
            dependencies: ["Design", "Monitors"]
        ),
        // Brightness, resolution, color and main display, per connected display.
        .target(
            name: "Monitors",
            dependencies: ["Design"]
        ),
        // The look the modules share: palette, type and small components.
        .target(name: "Design"),
        .testTarget(
            name: "MonitorsTests",
            dependencies: ["Monitors"]
        ),
    ]
)
