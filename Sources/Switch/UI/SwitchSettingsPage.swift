import AppKit
import Design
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
            header
            group("Shortcut") {
                SettingRow("Open the switcher", note: "Hold it, press Tab to move on, release to switch") {
                    TriggerRecorder(switcher: switcher)
                }
                SettingRow("Replace ⌘-Tab", note: "Needs Accessibility") {
                    SettingSwitch("Replace ⌘-Tab", isOn: $switcher.replacesCommandTab)
                }
            }
            .disabled(!switcher.isEnabled)
            group("Look") {
                SettingRow("Preview the selected window", note: "Where it is, behind the switcher") {
                    SettingSwitch("Preview the selected window", isOn: $switcher.previewsSelection)
                }
                SettingRow("Blur behind the switcher") {
                    SettingSwitch("Blur behind the switcher", isOn: $switcher.blursBackground)
                }
            }
            .disabled(!switcher.isEnabled)
            group("Permissions") {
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
                    #if DEBUG
                    Button("Open Lab") { switcher.showLab() }
                        .buttonStyle(.flat)
                    #endif
                }
                Text("Nothing leaves your Mac. Windows are captured only while the switcher is open.")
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

    private var header: some View {
        HStack(spacing: 12) {
            IconTile(systemName: "rectangle.on.rectangle.angled", size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Switch")
                    .font(.display(15))
                    .foregroundStyle(Palette.text)
                Text("Every window, most recently used first")
                    .font(.sans(12))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 6)
            SettingSwitch("Switch", isOn: $switcher.isEnabled)
        }
    }

    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: title)
            rows()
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

private struct PermissionRow: View {
    let name: String
    let purpose: String
    let isGranted: Bool
    let request: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(kind: isGranted ? .live : .caution)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.sans(13))
                    .foregroundStyle(Palette.text)
                Text(purpose)
                    .font(.sans(11.5))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 6)
            if isGranted {
                Text("Allowed")
                    .font(.mono(11.5))
                    .foregroundStyle(Palette.secondary)
            } else {
                Button("Allow", action: request)
                    .buttonStyle(.flat)
            }
        }
    }
}

/// Records the trigger: click, then press the combination (Escape cancels). The current trigger
/// is suspended meanwhile, so it can be recorded again — until the window loses the focus, since
/// the recorder hears keys only in this app. A combination without ⌘, ⌥ or ⌃ is refused: it
/// would swallow plain typing in every app.
private struct TriggerRecorder: View {
    let switcher: WindowSwitcher
    @Environment(\.appearsActive) private var appearsActive
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Button(isRecording ? "Press keys…" : KeyLabel.string(for: switcher.trigger), action: toggle)
                .buttonStyle(.field(isOn: isRecording))
            if let note = hint ?? (switcher.triggerShared ? "Used by another app" : nil) {
                Text(note)
                    .font(.sans(11))
                    .foregroundStyle(Palette.amber)
            }
        }
        .onDisappear(perform: stop)
        .onChange(of: appearsActive) { _, active in
            if !active, isRecording { stop() }
        }
    }

    private var isRecording: Bool { monitor != nil }

    private func toggle() {
        if isRecording { stop() } else { start() }
    }

    private func start() {
        switcher.isRecordingTrigger = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            capture(event)
            return nil
        }
    }

    private func capture(_ event: NSEvent) {
        if event.keyCode == KeyCode.escape {
            stop()
            return
        }
        let hotkey = Hotkey(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags))
        guard hotkey.isValidTrigger else {
            hint = "Add ⌘, ⌥ or ⌃"
            return
        }
        switcher.trigger = hotkey
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hint = nil
        switcher.isRecordingTrigger = false
    }
}
