import AppKit
import Design
import Shared
import SwiftUI

/// Capture in the settings window: on or off, its shortcut, the folder, and the permission it
/// needs.
package struct CaptureSettingsPage: View {
    @Bindable var capture: ScreenCapture
    @Environment(\.appearsActive) private var appearsActive

    package init(capture: ScreenCapture) {
        self.capture = capture
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(
                icon: "camera.viewfinder", title: "Capture",
                subtitle: "An area of the screen, saved and copied", isOn: $capture.isEnabled)
            SettingGroup("Shortcut") {
                SettingRow("Capture an area", note: "The screen freezes: mark it up if you like, then drag over the area") {
                    ShortcutRecorder(
                        shortcut: $capture.shortcut, isSuspended: $capture.isRecordingShortcut,
                        isShared: capture.shortcutShared)
                }
            }
            .disabled(!capture.isEnabled)
            SettingGroup("Saved to") {
                SettingRow(capture.folder.lastPathComponent, note: capture.folder.abbreviatedPath) {
                    HStack(spacing: 6) {
                        Button("Show", action: capture.showFolder)
                            .buttonStyle(.flat)
                            .help("Open the folder in the Finder")
                        Button("Change…", action: chooseFolder)
                            .buttonStyle(.flat)
                    }
                }
                if let failure = capture.failure {
                    Text(failure)
                        .font(.sans(11.5))
                        .foregroundStyle(Palette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SettingGroup("Permissions") {
                PermissionRow(
                    name: "Screen Recording", purpose: "Freezes the screen for the capture",
                    isGranted: capture.hasScreenRecording
                ) { capture.requestScreenRecording() }
            }
            Text("Each capture is also copied to the clipboard, ready to paste. Nothing leaves your Mac.")
                .font(.sans(11.5))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { capture.refreshPermissions() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Captures are saved in this folder."
        let folder = capture.folder
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
            ? folder : folder.deletingLastPathComponent()
        let capture = self.capture
        panel.begin { response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel.url { capture.setFolder(url) }
            }
        }
    }
}

extension URL {
    /// `~/Pictures/Captures` rather than `/Users/…/Pictures/Captures`.
    var abbreviatedPath: String {
        (path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
}
