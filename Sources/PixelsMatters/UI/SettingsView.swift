import os
import ServiceManagement
import SwiftUI

/// The app's settings and what it knows of each display, in the menu's look: glass capsules on a translucent window.
struct SettingsView: View {
    let manager: DisplayManager

    @Environment(\.appearsActive) private var appearsActive
    @State private var loginItem = SMAppService.mainApp.status

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    loginRow
                    if loginItem == .requiresApproval {
                        Text("Waiting for approval in System Settings › General › Login Items.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                    }
                }
                ForEach(manager.displays) { display in
                    DisplayDetailsSection(display: display)
                }
            }
        }
        .padding(16)
        .frame(width: 400)
        .containerBackground(.thinMaterial, for: .window)
        // The login item can change in System Settings while this window is in the background.
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { loginItem = SMAppService.mainApp.status }
        }
    }

    private var loginRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "power.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text("Open at login")
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 6)
            // A closure, not the method itself: Swift 6.3 (Xcode 26) crashes on a method reference as a Binding setter.
            Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: 28)
        .glassEffect(.regular, in: .capsule)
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
