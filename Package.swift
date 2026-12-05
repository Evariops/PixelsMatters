// swift-tools-version: 6.2
import PackageDescription

/// Existentials spelled `any`, in every target.
let settings: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny")]

let package = Package(
    name: "PixelsMatters",
    platforms: [.macOS(.v26)], // Liquid Glass
    targets: [
        // The app: the menu bar panel and the settings window, around the modules below.
        .executableTarget(
            name: "PixelsMatters",
            dependencies: ["Design", "Monitors", "Switch"],
            swiftSettings: settings
        ),
        // Brightness, resolution, color and main display, per connected display.
        .target(
            name: "Monitors",
            dependencies: ["Design"],
            swiftSettings: settings
        ),
        // The window switcher: every window, most recently used first, with its thumbnail.
        .target(
            name: "Switch",
            dependencies: ["Design"],
            swiftSettings: settings
        ),
        // The look the modules share: palette, type and small components.
        .target(name: "Design", swiftSettings: settings),
        .testTarget(
            name: "MonitorsTests",
            dependencies: ["Monitors"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "SwitchTests",
            dependencies: ["Switch"],
            swiftSettings: settings
        ),
    ]
)
