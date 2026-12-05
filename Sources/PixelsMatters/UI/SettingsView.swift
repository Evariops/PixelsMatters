import os
import ServiceManagement
import SwiftUI

/// The app's settings and what it knows of each display, in the menu's look: sections between hairlines on a
/// translucent window.
struct SettingsView: View {
    let manager: DisplayManager

    @Environment(\.appearsActive) private var appearsActive
    @State private var loginItem = SMAppService.mainApp.status

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: "General")
                loginRow
                if loginItem == .requiresApproval {
                    Text("Waiting for approval in System Settings › General › Login Items.")
                        .font(.sans(11.5))
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            ForEach(manager.displays) { display in
                Hairline()
                    .padding(.horizontal, 20)
                DisplayDetailsSection(display: display)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }
        }
        .frame(width: 400)
        .containerBackground(.thinMaterial, for: .window)
        // The login item can change in System Settings while this window is in the background.
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { loginItem = SMAppService.mainApp.status }
        }
    }

    private var loginRow: some View {
        HStack(spacing: 8) {
            Text("Open at login")
                .font(.sans(13))
                .foregroundStyle(Palette.text)
            Spacer(minLength: 6)
            // A closure, not the method itself: Swift 6.3 (Xcode 26) crashes on a method reference as a Binding setter.
            Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }

    private var opensAtLogin: Bool { loginItem == .enabled || loginItem == .requiresApproval }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.app.error("Open at login: \(error.localizedDescription, privacy: .public)")
        }
        loginItem = SMAppService.mainApp.status
        // macOS may want the user to approve the login item first.
        if enabled, loginItem == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
