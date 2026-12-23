import Capture
import Design
import Monitors
import Shared
import Switch
import SwiftUI

struct MenuView: View {
    /// Between the panel's edges and its content.
    static let margin: CGFloat = 16

    let monitors: DisplayManager
    let switcher: WindowSwitcher
    let capture: ScreenCapture
    let updates: UpdateCheck
    /// The panel this view lives in: the settings window posts the same key notifications.
    @State private var panel: NSWindow?
    @State private var isOpen = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 0) {
                DisplayList(manager: monitors, isOpen: isOpen, margin: Self.margin)
                    // As tall as the displays need, up to what the screen leaves; the list scrolls beyond.
                    .frame(maxHeight: maxListHeight)
                    .fixedSize(horizontal: false, vertical: true)
                Footer(monitors: monitors, switcher: switcher, capture: capture, updates: updates, afterClosing: afterClosing)
            }
        }
        .frame(width: 340)
        .background(WindowReader { window in
            panel = window
            if window?.isKeyWindow == true { isOpen = true }
        })
        // The panel becomes key each time it opens, and resigns when it closes.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if isPanel(notification) { isOpen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if isPanel(notification) { isOpen = false }
        }
        .onChange(of: isOpen) { _, open in
            if open {
                switcher.refreshPermissions()
                capture.refresh()
                updates.checkIfDue()
            }
        }
    }

    /// The screen's height below the menu bar, less room for the footer.
    private var maxListHeight: CGFloat {
        ((panel?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) - 100
    }

    private func isPanel(_ notification: Notification) -> Bool {
        panel != nil && (notification.object as? NSWindow) === panel
    }

    /// Closes the panel, then runs `action` once it is off the screen: a capture must not catch it, nor the
    /// switcher open under it.
    private func afterClosing(_ action: @escaping () -> Void) {
        let window = panel
        dismiss()
        Task { @MainActor in
            // It fades out: up to half a second, then one more frame for the screen to show it gone.
            for _ in 0..<30 where window?.isVisible == true {
                try? await Task.sleep(for: .milliseconds(16))
            }
            try? await Task.sleep(for: .milliseconds(32))
            action()
        }
    }
}

private struct Footer: View {
    let monitors: DisplayManager
    let switcher: WindowSwitcher
    let capture: ScreenCapture
    let updates: UpdateCheck
    let afterClosing: (@escaping () -> Void) -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 4) {
            // Stops short of the corner: the round buttons have the space above them.
            Hairline()
                .padding(.leading, MenuView.margin)
                .padding(.trailing, FooterButtons.width + FooterButtons.inset * 2)
            if monitors.needsKeysPermission {
                Notice(
                    icon: "keyboard", text: String(localized: "Brightness keys for external displays"),
                    help: String(localized: "macOS needs Accessibility access so that F1/F2 adjust the display under the pointer.")
                ) { monitors.requestKeysPermission() }
            }
            // Until a capture goes right: one that wasn't saved must not pass for one that was.
            if let failure = capture.failure {
                Notice(
                    icon: "exclamationmark.triangle", text: failure.summary, help: failure.detail, button: String(localized: "Show")
                ) { capture.openSettings() }
            }
            if let newer = updates.newer, let page = GitHubReleases.page(of: newer) {
                Notice(
                    icon: "arrow.down.circle", text: String(localized: "PixelsMatters \(newer.description) is available"),
                    help: String(localized: "Opens the release's page on GitHub"), button: String(localized: "Show")
                ) { openURL(page) }
            }
            HStack(spacing: 6) {
                // A missing Screen Recording shows on the module's chip: a click opens its settings, where
                // it is granted, as the shortcut would.
                if switcher.isEnabled {
                    ModuleChip(
                        name: "Switch", shortcut: switcher.triggerLabel, needsSetup: switcher.needsScreenRecording,
                        help: "Every window, to bring one forward"
                    ) { afterClosing(switcher.open) }
                }
                if capture.isEnabled {
                    ModuleChip(
                        name: "Capture", shortcut: capture.shortcutLabel, needsSetup: capture.needsScreenRecording,
                        help: "An area of the screen, saved and copied"
                    ) { afterClosing(capture.start) }
                }
                Spacer(minLength: 0)
                FooterButtons()
            }
            .padding(.leading, MenuView.margin)
            .padding([.trailing, .bottom], FooterButtons.inset)
        }
        .font(.sans(12))
    }
}

/// Switch or Capture, which live behind a shortcut, as a flat chip that names it and teaches the shortcut.
/// A click runs it, as the shortcut would.
private struct ModuleChip: View {
    let name: String
    let shortcut: String
    /// Screen Recording is missing: an amber ring, and the click leads to the settings.
    let needsSetup: Bool
    let help: String
    let action: () -> Void

    init(
        name: LocalizedStringResource, shortcut: String, needsSetup: Bool, help: LocalizedStringResource,
        action: @escaping () -> Void
    ) {
        self.name = String(localized: name)
        self.shortcut = shortcut
        self.needsSetup = needsSetup
        self.help = String(localized: help)
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if needsSetup {
                    StatusDot(kind: .caution)
                }
                Text(name)
                Text(shortcut)
                    .font(.mono(11))
                    .foregroundStyle(Palette.muted)
            }
        }
        .buttonStyle(.flat)
        .fixedSize()
        .help(needsSetup ? String(localized: "\(name) needs Screen Recording access: click to allow it") : "\(help) (\(shortcut))")
        .accessibilityLabel(name)
        .accessibilityHint(needsSetup ? String(localized: "Needs Screen Recording access") : help)
    }
}

/// Something the app needs attended to, with the button that sees to it: a permission it is missing, a
/// capture that went wrong.
private struct Notice: View {
    let icon: String
    let text: String
    let help: String
    var button = String(localized: "Allow")
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(Palette.secondary)
            Text(text)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(button, action: action)
                .buttonStyle(.flat)
                .help(help)
        }
        .padding(.horizontal, MenuView.margin)
        .padding(.vertical, 4)
    }
}

/// Settings and Quit, as small round buttons in the panel's corner, with the hovered one's name to their left.
/// The corner one sits as far from the right edge as from the bottom one, so that it follows the curve.
private struct FooterButtons: View {
    static let diameter: CGFloat = 24
    static let spacing: CGFloat = 6
    static let width = diameter * 2 + spacing
    /// From the panel's right and bottom edges: the corner button is concentric with the panel's corner.
    static let inset: CGFloat = 8

    @Environment(\.openSettings) private var openSettings
    @State private var label = ""
    @State private var showsLabel = false

    var body: some View {
        HStack(spacing: Self.spacing) {
            RoundButton(name: String(localized: "Settings"), shortcut: ",", onHover: hover) {
                // An accessory app's windows open behind the frontmost app unless it is activated.
                NSApp.activate()
                openSettings()
            } symbol: {
                // Symmetric, so the symbol's bounds are centered on the gear.
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
            }
            RoundButton(name: String(localized: "Quit"), shortcut: "q", hoverTint: Palette.danger, onHover: hover) {
                NSApp.terminate(nil)
            } symbol: {
                PowerSymbol()
                    .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .frame(width: 12, height: 12)
            }
        }
        // Left of the buttons, over the footer's free space rather than in its layout: the chips keep their place.
        .overlay(alignment: .leading) {
            let spacing = Self.spacing
            Text(label)
                .foregroundStyle(Palette.muted)
                .fixedSize()
                .opacity(showsLabel ? 1 : 0)
                .alignmentGuide(.leading) { $0[.trailing] + spacing }
                .allowsHitTesting(false)
        }
    }

    private func hover(_ name: String, _ hovering: Bool) {
        withAnimation(.easeOut(duration: 0.15)) {
            if hovering {
                label = name
                showsLabel = true
            } else if label == name {
                showsLabel = false
            }
        }
    }
}

/// A translucent disc rather than glass: at this size, so close to the panel's corner, glass refracts the
/// panel's edge into its rim and the circle looks warped.
private struct RoundButton<Symbol: View>: View {
    let name: String
    let shortcut: KeyEquivalent
    /// The disc's color under the pointer, when not the neutral one.
    var hoverTint: Color?
    let onHover: (String, Bool) -> Void
    let action: () -> Void
    @ViewBuilder let symbol: () -> Symbol

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            symbol()
                .foregroundStyle(isHovered ? Palette.text : Palette.secondary)
                .frame(width: FooterButtons.diameter, height: FooterButtons.diameter)
                .background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(edge, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut)
        .accessibilityLabel(name)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering }
            onHover(name, hovering)
        }
    }

    private var fill: Color {
        guard isHovered else { return Palette.raised }
        return hoverTint?.opacity(0.25) ?? Color.primary.opacity(0.16)
    }

    private var edge: Color {
        guard isHovered else { return Palette.raisedEdge }
        return hoverTint?.opacity(0.45) ?? Color.primary.opacity(0.2)
    }
}

/// The power symbol, drawn rather than taken from SF Symbols: centering the symbol centers its bounds, bar
/// included, which leaves the ring below the button's center. Here the ring is concentric with its frame.
private struct PowerSymbol: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        // The ring, open over the top 80°.
        path.addArc(center: center, radius: radius, startAngle: .degrees(-50), endAngle: .degrees(230), clockwise: false)
        // The bar, from the top of the ring down to its center.
        path.move(to: CGPoint(x: center.x, y: center.y - radius - 0.5))
        path.addLine(to: CGPoint(x: center.x, y: center.y - radius * 0.15))
        return path
    }
}
