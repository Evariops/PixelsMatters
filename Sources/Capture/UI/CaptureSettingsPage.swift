import AppKit
import Design
import Shared
import SwiftUI

/// Capture in the settings window: on or off, its shortcut, the folder, and the permission it
/// needs.
package struct CaptureSettingsPage: View {
    @Bindable var capture: ScreenCapture
    @Environment(\.appearsActive) private var appearsActive
    /// The folder just chosen can't be written: kept out.
    @State private var refusedFolder: String?

    package init(capture: ScreenCapture) {
        self.capture = capture
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(
                icon: "camera.viewfinder", title: "Capture",
                subtitle: "An area of the screen, saved and copied", isOn: $capture.isEnabled)
            if capture.needsScreenRecording {
                if capture.askedScreenRecording {
                    BlockerNotice(
                        "Allowed in System Settings? macOS gives PixelsMatters the access once it reopens.",
                        button: "Reopen", action: SystemPermissions.relaunch)
                } else {
                    BlockerNotice(
                        "Capture can't see the screen until PixelsMatters has Screen Recording access.",
                        button: "Allow", action: capture.requestScreenRecording)
                }
            }
            if let failure = capture.failure {
                Label(failure.detail, systemImage: "exclamationmark.triangle")
                    .font(.sans(11.5))
                    .foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingGroup("Shortcut") {
                SettingRow("Capture an area", note: "The screen freezes: mark it up if you like, then drag over the area or click a window's edge") {
                    ShortcutRecorder(
                        shortcut: $capture.shortcut, isSuspended: $capture.isRecordingShortcut,
                        isShared: capture.shortcutShared, isUnavailable: capture.shortcutUnavailable)
                }
            }
            .disabled(!capture.isEnabled)
            SettingGroup("Saved to") {
                SettingRow(verbatim: capture.folder.lastPathComponent, note: capture.folder.abbreviatedPath) {
                    HStack(spacing: 6) {
                        Button("Show", action: capture.showFolder)
                            .buttonStyle(.flat)
                            .help("Open the folder in the Finder")
                        Button("Change…", action: chooseFolder)
                            .buttonStyle(.flat)
                    }
                }
                if let refusedFolder {
                    Text("PixelsMatters can't write in \(refusedFolder): choose another folder.")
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
            Text("Each capture is also copied to the clipboard, ready to paste. PixelsMatters never sends it anywhere.")
                .font(.sans(11.5))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { capture.refresh() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Captures are saved in this folder.")
        let folder = capture.folder
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
            ? folder : folder.deletingLastPathComponent()
        let capture = self.capture
        let refused = $refusedFolder
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                // Found out now rather than at the next capture.
                guard FileManager.default.isWritableFile(atPath: url.path(percentEncoded: false)) else {
                    refused.wrappedValue = url.lastPathComponent
                    return
                }
                refused.wrappedValue = nil
                capture.setFolder(url)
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
