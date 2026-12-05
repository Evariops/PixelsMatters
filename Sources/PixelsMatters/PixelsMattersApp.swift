import Monitors
import SwiftUI

@main
struct PixelsMattersApp: App {
    @State private var manager: DisplayManager

    init() {
        // Before the manager exists: creating it restores link modes and starts the key tap.
        if CommandLine.arguments.contains("--dump") {
            Diagnostics.dump()
            exit(0)
        }
        _manager = State(initialValue: DisplayManager())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(manager: manager)
        } label: {
            // Also tells that Keep or Revert waits in the menu, should it close during a color change.
            Image(systemName: manager.hasPendingColorChange ? "clock.arrow.circlepath" : "display")
                .accessibilityLabel("PixelsMatters")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(manager: manager)
        }
        .windowResizability(.contentSize)
    }
}
