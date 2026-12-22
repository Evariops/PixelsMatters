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
            dependencies: ["Design", "Shared", "Monitors", "Switch", "SwitchLab", "Capture"],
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
            dependencies: ["Design", "Shared"],
            swiftSettings: settings
        ),
        // The switcher's lab (`make lab`) and bench (`make bench`): empty in the app that ships.
        .target(
            name: "SwitchLab",
            dependencies: ["Switch"],
            swiftSettings: settings
        ),
        // Screenshots: an area of the screen, saved to a folder and copied to the clipboard.
        .target(
            name: "Capture",
            dependencies: ["Design", "Shared"],
            swiftSettings: settings
        ),
        // The look the modules share: palette, type and small components.
        .target(name: "Design", swiftSettings: settings),
        // What the modules share beyond the look: global shortcuts, the permissions they need, and the update check.
        .target(
            name: "Shared",
            dependencies: ["Design"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "MonitorsTests",
            dependencies: ["Monitors"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "SwitchTests",
            dependencies: ["Switch", "SwitchLab", "Shared"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "CaptureTests",
            dependencies: ["Capture", "Shared"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "SharedTests",
            dependencies: ["Shared"],
            swiftSettings: settings
        ),
    ]
)
