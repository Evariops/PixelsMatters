import SwiftUI

struct MenuView: View {
    let manager: DisplayManager
    /// The panel this view lives in: the settings window posts the same key notifications.
    @State private var panel: NSWindow?
    @State private var isOpen = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 10) {
                ForEach(manager.displays) { display in
                    DisplayCard(display: display, showsMainControl: manager.displays.count > 1) {
                        manager.makeMain(display)
                    }
                }
                Footer(manager: manager)
            }
        }
        .padding(8)
        .frame(width: 320)
        .background(WindowReader { window in
            panel = window
            if window?.isKeyWindow == true { didOpen() }
        })
        // The panel becomes key each time it opens, and resigns when it closes.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if isPanel(notification) { didOpen() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if isPanel(notification) { isOpen = false }
        }
        // While open, the sliders follow the brightness keys macOS handles itself (built-in panel, Apple displays).
        .task(id: isOpen) {
            guard isOpen else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                manager.followSystemBrightness()
            }
        }
    }

    private func isPanel(_ notification: Notification) -> Bool {
        panel != nil && (notification.object as? NSWindow) === panel
    }

    private func didOpen() {
        manager.refresh()
        isOpen = true
    }
}

private struct Footer: View {
    let manager: DisplayManager

    var body: some View {
        VStack(spacing: 4) {
            // Stops short of the corner: the round buttons have the space above them.
            Divider()
                .padding(.leading, 8)
                .padding(.trailing, FooterButtons.width + 8)
            if manager.needsKeysPermission {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard")
                        .foregroundStyle(.secondary)
                    Text("Brightness keys for external displays")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Allow") { manager.requestKeysPermission() }
                        .glassChip(isOn: false)
                        .help("macOS needs Accessibility access so that F1/F2 adjust the display under the pointer.")
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
            }
            HStack(spacing: 0) {
                Spacer()
                FooterButtons()
            }
        }
        .font(.system(size: 11, weight: .medium))
    }
}

/// Settings and Quit, as small round buttons in the panel's corner, with the hovered one's name to their left.
/// The corner one sits as far from the right edge as from the bottom one, so that it follows the curve.
private struct FooterButtons: View {
    static let diameter: CGFloat = 22
    static let spacing: CGFloat = 6
    static let width = diameter * 2 + spacing

    @Environment(\.openSettings) private var openSettings
    @State private var label = ""
    @State private var showsLabel = false

    var body: some View {
        HStack(spacing: Self.spacing) {
            Text(label)
                .foregroundStyle(.secondary)
                .opacity(showsLabel ? 1 : 0)
            RoundButton(name: "Settings", shortcut: ",", onHover: hover) {
                // An accessory app's windows open behind the frontmost app unless it is activated.
                NSApp.activate()
                openSettings()
            } symbol: {
                // Symmetric, so the symbol's bounds are centered on the gear.
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
            }
            RoundButton(name: "Quit", shortcut: "q", onHover: hover) {
                NSApp.terminate(nil)
            } symbol: {
                PowerSymbol()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(width: 11, height: 11)
            }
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
    let onHover: (String, Bool) -> Void
    let action: () -> Void
    @ViewBuilder let symbol: () -> Symbol

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            symbol()
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: FooterButtons.diameter, height: FooterButtons.diameter)
                .background(Circle().fill(Color.primary.opacity(isHovered ? 0.16 : 0.1)))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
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
