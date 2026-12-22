import Capture
import Monitors
import Shared
import Switch
import SwiftUI
#if DEBUG || BENCH
import SwitchLab
#endif

@main
struct PixelsMattersApp: App {
    @State private var monitors: DisplayManager
    @State private var switcher: WindowSwitcher
    @State private var capture: ScreenCapture
    @State private var updates: UpdateCheck
    @State private var settingsPage: SettingsPage? = .general

    init() {
        // Before the manager exists: creating it restores link modes and starts the key tap.
        if CommandLine.arguments.contains("--dump") {
            Diagnostics.dump()
            exit(0)
        }
        #if BENCH
        if CommandLine.arguments.contains("--bench") {
            Bench.run()
            exit(0)
        }
        #endif
        _monitors = State(initialValue: DisplayManager())
        let switcher = WindowSwitcher()
        _switcher = State(initialValue: switcher)
        _capture = State(initialValue: ScreenCapture())
        let updates = UpdateCheck(current: AppVersion.release.flatMap(Version.init))
        updates.checkIfDue()
        _updates = State(initialValue: updates)
        #if DEBUG
        if CommandLine.arguments.contains("--lab") {
            // Once the app has launched: the lab is a window.
            DispatchQueue.main.async { Lab.open() }
        }
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(monitors: monitors, switcher: switcher, capture: capture, updates: updates)
        } label: {
            MenuBarIcon(monitors: monitors, switcher: switcher, capture: capture, settingsPage: $settingsPage)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(monitors: monitors, switcher: switcher, capture: capture, updates: updates, selection: $settingsPage)
        }
        .windowResizability(.contentSize)
    }
}

/// Written into the bundle by `make app`: the latest tag, then the number of commits, which tells apart two builds of
/// the same release. Nil under `swift run`, without a bundle.
enum AppVersion {
    static let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    /// "0.1.0 (57)"
    static var label: String? {
        release.map { release in build.map { "\(release) (\($0))" } ?? release }
    }
}

/// The icon in the menu bar. Always on screen, it also lends the modules a way to open their settings page.
private struct MenuBarIcon: View {
    let monitors: DisplayManager
    let switcher: WindowSwitcher
    let capture: ScreenCapture
    @Binding var settingsPage: SettingsPage?

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel(Text(verbatim: "PixelsMatters"))
            .onAppear {
                let open = openSettings
                let page = $settingsPage
                let show = { (target: SettingsPage) in
                    page.wrappedValue = target
                    // An accessory app's windows open behind the frontmost app unless it is activated.
                    NSApp.activate()
                    open()
                }
                switcher.onNeedsSetup = { show(.switcher) }
                capture.openSettings = { show(.capture) }
            }
    }

    /// Also tells that Keep or Revert waits in the menu, should it close with a change on trial, and that a
    /// capture went wrong, which a muted Mac wouldn't beep about.
    private var symbol: String {
        if monitors.hasPendingChange { return "clock.arrow.circlepath" }
        if capture.failure != nil { return "exclamationmark.triangle" }
        return "rectangle.on.rectangle.angled"
    }
}
