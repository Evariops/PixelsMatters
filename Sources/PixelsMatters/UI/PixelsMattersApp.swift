import SwiftUI

@main
struct PixelsMattersApp: App {
    @State private var manager = DisplayManager()

    var body: some Scene {
        MenuBarExtra {
            MenuView(manager: manager)
        } label: {
            Image(systemName: "display")
                .accessibilityLabel("PixelsMatters")
        }
        .menuBarExtraStyle(.window)
    }
}
