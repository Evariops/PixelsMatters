import Design
import Shared
import SwiftUI

/// The switcher in the settings window: on or off, its trigger, its look, and the permissions it
/// needs, each with its state.
package struct SwitchSettingsPage: View {
    @Bindable var switcher: WindowSwitcher
    @Environment(\.appearsActive) private var appearsActive
    @State private var copied = false

    package init(switcher: WindowSwitcher) {
        self.switcher = switcher
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(
                icon: "rectangle.on.rectangle.angled", title: "Switch",
                subtitle: "Every window, most recently used first", isOn: $switcher.isEnabled)
            if switcher.needsScreenRecording {
                if switcher.askedScreenRecording {
                    BlockerNotice(
                        "Allowed in System Settings? macOS gives PixelsMatters the access once it reopens.",
                        button: "Reopen", action: SystemPermissions.relaunch)
                } else {
                    BlockerNotice(
                        "Switch can't show the windows until PixelsMatters has Screen Recording access.",
                        button: "Allow", action: { switcher.request(.screenRecording) })
                }
            }
            SettingGroup("Shortcut") {
                SettingRow("Open the switcher", note: "Hold it, press Tab to move on, release to switch") {
                    ShortcutRecorder(
                        shortcut: $switcher.trigger, isSuspended: $switcher.isRecordingTrigger,
                        isShared: switcher.triggerShared)
                }
                SettingRow("Replace ⌘-Tab", note: "Needs Accessibility") {
                    SettingSwitch("Replace ⌘-Tab", isOn: $switcher.replacesCommandTab)
                }
            }
            .disabled(!switcher.isEnabled)
            SettingGroup("Look") {
                SettingRow("Preview the selected window", note: "Where it is, behind the switcher") {
                    SettingSwitch("Preview the selected window", isOn: $switcher.previewsSelection)
                }
                SettingRow("Blur behind the switcher") {
                    SettingSwitch("Blur behind the switcher", isOn: $switcher.blursBackground)
                }
                SettingRow("Quit All button", note: "In the card's corner: two clicks quit every app shown") {
                    SettingSwitch("Quit All button", isOn: $switcher.offersQuitAll)
                }
            }
            .disabled(!switcher.isEnabled)
            SettingGroup("Permissions") {
                PermissionRow(
                    name: "Screen Recording", purpose: "Window titles and thumbnails",
                    isGranted: switcher.permissions.screenRecording
                ) { switcher.request(.screenRecording) }
                PermissionRow(
                    name: "Accessibility", purpose: "Brings the exact window forward",
                    isGranted: switcher.permissions.accessibility
                ) { switcher.request(.accessibility) }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button(copied ? "Copied" : "Copy Diagnostics", action: copyDiagnostics)
                        .buttonStyle(.flat)
                        .help("Permissions, shortcut, and why each window is shown or not: app names, no window title.")
                }
                Text("Nothing leaves your Mac. Up to \(WindowStreams.maxStreams) windows are captured live, only while the switcher is open.")
                    .font(.sans(11.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { switcher.refreshPermissions() }
        }
    }

    private func copyDiagnostics() {
        switcher.copyDiagnostics()
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
