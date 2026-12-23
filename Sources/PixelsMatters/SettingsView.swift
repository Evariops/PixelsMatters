import Capture
import Design
import Monitors
import os
import ServiceManagement
import Shared
import Switch
import SwiftUI

/// A page of the settings window.
enum SettingsPage: Hashable {
    case general
    case switcher
    case capture
    /// A display, by identity: its ID may change when it is plugged in again.
    case display(String)
}

/// The settings window, in two panes: the pages on the left (General, Switch, Capture, then one per connected display),
/// the one picked on the right, in the menu's look.
struct SettingsView: View {
    let monitors: DisplayManager
    let switcher: WindowSwitcher
    let capture: ScreenCapture
    let updates: UpdateCheck
    @Binding var selection: SettingsPage?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 210)
            Rectangle()
                .fill(Palette.hairline)
                .frame(width: 1)
            ScrollView {
                page
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 440)
        }
        .frame(height: 600)
        .containerBackground(.thinMaterial, for: .window)
        .onAppear {
            if selection == nil { selection = .general }
        }
        // The display shown was unplugged.
        .onChange(of: monitors.displays.map(\.identity)) { _, identities in
            if case let .display(identity)? = selection, !identities.contains(identity) {
                selection = .general
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            SidebarRow(icon: "gearshape", title: "General")
                .tag(SettingsPage.general)
            SidebarRow(icon: "rectangle.on.rectangle.angled", title: "Switch", subtitle: switcher.isEnabled ? nil : "Off")
                .tag(SettingsPage.switcher)
            SidebarRow(icon: "camera.viewfinder", title: "Capture", subtitle: capture.isEnabled ? nil : "Off")
                .tag(SettingsPage.capture)
            Section("Monitors") {
                ForEach(monitors.displays) { display in
                    SidebarRow(
                        icon: display.isBuiltin ? "laptopcomputer" : "display",
                        title: Text(verbatim: display.name),
                        subtitle: subtitle(of: display)
                    )
                    .tag(SettingsPage.display(display.identity))
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    /// Not a nested ternary: the compiler leaves its inner strings out of the string catalog.
    private func subtitle(of display: DisplayController) -> LocalizedStringResource? {
        if display.isMain { return "Main" }
        if display.isMirror { return "Mirror" }
        return nil
    }

    @ViewBuilder private var page: some View {
        switch selection {
        case let .display(identity)?:
            if let display = monitors.displays.first(where: { $0.identity == identity }) {
                // A fresh page per display: its connection is read again.
                DisplayDetailsPage(display: display)
                    .id(identity)
            }
        case .switcher?:
            SwitchSettingsPage(switcher: switcher)
        case .capture?:
            CaptureSettingsPage(capture: capture)
        case .general?, nil:
            GeneralPage(updates: updates)
        }
    }
}

private struct SidebarRow: View {
    let icon: String
    let title: Text
    var subtitle: LocalizedStringResource?

    init(icon: String, title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil) {
        self.init(icon: icon, title: Text(title), subtitle: subtitle)
    }

    /// A row named after something of the user's, such as a display.
    init(icon: String, title: Text, subtitle: LocalizedStringResource? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(spacing: 10) {
            IconTile(systemName: icon, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .font(.sans(13))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.sans(11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// The app's own settings.
private struct GeneralPage: View {
    @Bindable var updates: UpdateCheck
    @Environment(\.appearsActive) private var appearsActive
    @State private var loginItem = SMAppService.mainApp.status

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "General")
            SettingRow(
                "Open at login",
                note: loginItem == .requiresApproval
                    ? "Waiting for approval in System Settings › General › Login Items & Extensions." : nil
            ) {
                // A closure, not the method itself: Swift 6.3 (Xcode 26) crashes on a method reference as a Binding setter.
                SettingSwitch("Open at login", isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
            }
            SettingRow("Check for updates", note: "Asks GitHub once a day whether a newer version is out. Nothing is downloaded.") {
                SettingSwitch("Check for updates", isOn: $updates.isEnabled)
            }
            if let version = AppVersion.label {
                HStack {
                    Text("Version")
                        .font(.sans(13))
                        .foregroundStyle(Palette.text)
                    Spacer()
                    if let newer = updates.newer, let page = GitHubReleases.page(of: newer) {
                        Link("\(newer.description) is available", destination: page)
                            .font(.sans(11.5))
                    }
                    Text(version)
                        .font(.mono(11.5))
                        .foregroundStyle(Palette.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The login item can change in System Settings while this window is in the background.
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { loginItem = SMAppService.mainApp.status }
        }
    }

    private static let log = Logger(subsystem: "com.evariops.pixelsmatters", category: "app")

    private var opensAtLogin: Bool { loginItem == .enabled || loginItem == .requiresApproval }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Self.log.error("Open at login: \(error.localizedDescription, privacy: .public)")
        }
        loginItem = SMAppService.mainApp.status
        // macOS may want the user to approve the login item first.
        if enabled, loginItem == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
