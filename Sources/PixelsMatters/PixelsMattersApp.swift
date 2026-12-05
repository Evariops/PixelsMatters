import Monitors
import Switch
import SwiftUI

@main
struct PixelsMattersApp: App {
    @State private var monitors: DisplayManager
    @State private var switcher: WindowSwitcher
    @State private var settingsPage: SettingsPage? = .general

    init() {
        // Before the manager exists: creating it restores link modes and starts the key tap.
        if CommandLine.arguments.contains("--dump") {
            Diagnostics.dump()
            exit(0)
        }
        _monitors = State(initialValue: DisplayManager())
        _switcher = State(initialValue: WindowSwitcher())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(monitors: monitors, switcher: switcher)
        } label: {
            MenuBarIcon(monitors: monitors, switcher: switcher, settingsPage: $settingsPage)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(monitors: monitors, switcher: switcher, selection: $settingsPage)
        }
        .windowResizability(.contentSize)
    }
}

/// The icon in the menu bar. Always on screen, it also lends the switcher a way to open its settings page.
private struct MenuBarIcon: View {
    let monitors: DisplayManager
    let switcher: WindowSwitcher
    @Binding var settingsPage: SettingsPage?

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Also tells that Keep or Revert waits in the menu, should it close during a color change.
        Image(systemName: monitors.hasPendingColorChange ? "clock.arrow.circlepath" : "display")
            .accessibilityLabel("PixelsMatters")
            .onAppear {
                let open = openSettings
                let page = $settingsPage
                switcher.onNeedsSetup = {
                    page.wrappedValue = .switcher
                    // An accessory app's windows open behind the frontmost app unless it is activated.
                    NSApp.activate()
                    open()
                }
            }
    }
}
