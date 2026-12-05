import SwiftUI

struct MenuView: View {
    /// Between the panel's edges and its content.
    static let margin: CGFloat = 16

    let manager: DisplayManager
    /// The panel this view lives in: the settings window posts the same key notifications.
    @State private var panel: NSWindow?
    @State private var isOpen = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 0) {
                ScrollView {
                    // One section per display, between hairlines.
                    VStack(spacing: 0) {
                        ForEach(manager.displays) { display in
                            if display !== manager.displays.first {
                                Hairline()
                                    .padding(.horizontal, Self.margin)
                            }
                            DisplayCard(display: display, showsMainControl: manager.displays.count > 1) {
                                manager.makeMain(display)
                            }
                            .padding(.horizontal, Self.margin)
                            .padding(.vertical, 14)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // As tall as the displays need, up to what the screen leaves; the list scrolls beyond.
                .frame(maxHeight: maxListHeight)
                .fixedSize(horizontal: false, vertical: true)
                Footer(manager: manager)
            }
        }
        .frame(width: 340)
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

    /// The screen's height below the menu bar, less room for the footer.
    private var maxListHeight: CGFloat {
        ((panel?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) - 100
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
            Hairline()
                .padding(.leading, MenuView.margin)
                .padding(.trailing, FooterButtons.width + FooterButtons.inset * 2)
            if manager.needsKeysPermission {
                HStack(spacing: 8) {
                    Image(systemName: "keyboard")
                        .foregroundStyle(Palette.secondary)
                    Text("Brightness keys for external displays")
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Allow") { manager.requestKeysPermission() }
                        .buttonStyle(.flat)
                        .help("macOS needs Accessibility access so that F1/F2 adjust the display under the pointer.")
                }
                .padding(.horizontal, MenuView.margin)
                .padding(.vertical, 4)
            }
            HStack(spacing: 0) {
                Spacer()
                FooterButtons()
            }
            .padding([.trailing, .bottom], FooterButtons.inset)
        }
        .font(.sans(12))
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
            Text(label)
                .foregroundStyle(Palette.muted)
                .opacity(showsLabel ? 1 : 0)
            RoundButton(name: "Settings", shortcut: ",", onHover: hover) {
                // An accessory app's windows open behind the frontmost app unless it is activated.
                NSApp.activate()
                openSettings()
            } symbol: {
                // Symmetric, so the symbol's bounds are centered on the gear.
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
            }
            RoundButton(name: "Quit", shortcut: "q", hoverTint: Palette.danger, onHover: hover) {
                NSApp.terminate(nil)
            } symbol: {
                PowerSymbol()
                    .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .frame(width: 12, height: 12)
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
