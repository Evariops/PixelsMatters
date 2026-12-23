import SwiftUI

/// Layout of every control line: the control, then a short value and a small icon on the right.
/// Fixed trailing columns keep the sliders of all displays aligned.
package struct ControlRow<Control: View>: View {
    let icon: String
    var value: String?
    /// False for rows without a value (chips, messages), which may use its column too.
    var reservesValue = true
    @ViewBuilder let control: () -> Control

    package init(icon: String, value: String? = nil, reservesValue: Bool = true, @ViewBuilder control: @escaping () -> Control) {
        self.icon = icon
        self.value = value
        self.reservesValue = reservesValue
        self.control = control
    }

    package var body: some View {
        HStack(spacing: 8) {
            control()
            if reservesValue {
                Text(value ?? "")
                    .font(.mono(12))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .frame(width: 46, alignment: .trailing)
            }
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondary)
                .frame(width: 16)
        }
        .frame(minHeight: 22)
    }
}

/// Thin Tahoe-style slider, filled with the accent color. The white knob turns into a Liquid Glass lens
/// while it is dragged, like the system sliders on macOS 26. An optional bubble floats above the knob,
/// only while the slider is hovered or dragged.
package struct GlassSlider<Bubble: View>: View {
    @Binding var value: Double
    let accessibilityTitle: String
    let accessibilityValue: String
    /// Slider positions (0...1) marked with a dot.
    let landmarks: [Double]
    /// One step up or down, for VoiceOver and the arrow keys. By default, 5% of the track.
    let adjust: ((_ up: Bool) -> Void)?
    let onEditingChanged: (Bool) -> Void
    private let bubble: (() -> Bubble)?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var isDragging = false
    @State private var isHovered = false
    @State private var bubbleWidth: CGFloat = 60

    private let trackHeight: CGFloat = 4
    /// Smaller than the system's: in this panel of hairlines and small type, its size dominated.
    private let knob = CGSize(width: 14, height: 9)

    package init(
        value: Binding<Double>, accessibilityTitle: String, accessibilityValue: String, landmarks: [Double] = [],
        adjust: ((_ up: Bool) -> Void)? = nil, onEditingChanged: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder bubble: @escaping () -> Bubble
    ) {
        self.init(
            value: value, accessibilityTitle: accessibilityTitle, accessibilityValue: accessibilityValue,
            landmarks: landmarks, adjust: adjust, onEditingChanged: onEditingChanged, optionalBubble: bubble
        )
    }

    fileprivate init(
        value: Binding<Double>, accessibilityTitle: String, accessibilityValue: String, landmarks: [Double],
        adjust: ((_ up: Bool) -> Void)?, onEditingChanged: @escaping (Bool) -> Void, optionalBubble: (() -> Bubble)?
    ) {
        _value = value
        self.accessibilityTitle = accessibilityTitle
        self.accessibilityValue = accessibilityValue
        self.landmarks = landmarks
        self.adjust = adjust
        self.onEditingChanged = onEditingChanged
        bubble = optionalBubble
    }

    package var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.width - knob.width)
            let center = knob.width / 2 + travel * min(1, max(0, value))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.2))
                    .frame(height: trackHeight)
                Capsule()
                    .fill(Palette.accent)
                    .frame(width: center, height: trackHeight)
                ForEach(landmarks, id: \.self) { landmark in
                    Circle()
                        .fill(Palette.muted)
                        .frame(width: 4, height: 4)
                        .position(x: knob.width / 2 + travel * landmark, y: proxy.size.height / 2)
                }
                knobView
                    .position(x: center, y: proxy.size.height / 2)
                if let bubble, isHovered || isDragging {
                    bubbleView(bubble)
                        .position(
                            x: min(max(center, bubbleWidth / 2), proxy.size.width - bubbleWidth / 2),
                            y: proxy.size.height / 2 - knob.height / 2 - 14
                        )
                        .transition(scaling(0.85, anchor: .bottom))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering }
            }
            .gesture(drag(travel: travel))
        }
        .frame(height: 20)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { step(up: $0 == .increment) }
        // Arrow keys, once keyboard navigation reaches every control (no focus ring otherwise).
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .downArrow, .upArrow]) { press in
            step(up: press.key == .rightArrow || press.key == .upArrow)
            return .handled
        }
    }

    private func step(up: Bool) {
        guard isEnabled else { return }
        if let adjust {
            adjust(up)
        } else {
            onEditingChanged(true)
            value = min(1, max(0, value + (up ? 0.05 : -0.05)))
            onEditingChanged(false)
        }
    }

    private func bubbleView(_ content: () -> Bubble) -> some View {
        content()
            .font(.sans(12, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 22)
            .glassEffect(.regular, in: .capsule)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bubbleWidth = $0 }
            .allowsHitTesting(false)
    }

    @ViewBuilder private var knobView: some View {
        if isDragging {
            Capsule()
                .fill(Color.white.opacity(0.06))
                .frame(width: knob.width * 1.45, height: knob.height * 1.45)
                .glassEffect(.clear.interactive(), in: .capsule)
                .transition(scaling(0.7))
        } else {
            Capsule()
                .fill(Color.white)
                .frame(width: knob.width, height: knob.height)
                .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.5)
                .transition(scaling(1.3))
        }
    }

    /// Fades in and out while growing or shrinking; only fades with Reduce Motion.
    private func scaling(_ scale: CGFloat, anchor: UnitPoint = .center) -> AnyTransition {
        reducesMotion ? .opacity : .scale(scale: scale, anchor: anchor).combined(with: .opacity)
    }

    private func drag(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                if !isDragging {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) { isDragging = true }
                    onEditingChanged(true)
                }
                value = min(1, max(0, (gesture.location.x - knob.width / 2) / travel))
            }
            .onEnded { _ in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { isDragging = false }
                onEditingChanged(false)
            }
    }
}

extension GlassSlider where Bubble == EmptyView {
    package init(
        value: Binding<Double>, accessibilityTitle: String, accessibilityValue: String, landmarks: [Double] = [],
        adjust: ((_ up: Bool) -> Void)? = nil, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.init(
            value: value, accessibilityTitle: accessibilityTitle, accessibilityValue: accessibilityValue,
            landmarks: landmarks, adjust: adjust, onEditingChanged: onEditingChanged, optionalBubble: nil
        )
    }
}

/// Hands over the window hosting the view, so that window notifications can be told apart.
package struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    package init(onWindow: @escaping (NSWindow?) -> Void) {
        self.onWindow = onWindow
    }

    package func makeNSView(context: Context) -> NSView { ReportingView(onWindow: onWindow) }
    package func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReportingView: NSView {
        let onWindow: (NSWindow?) -> Void

        init(onWindow: @escaping (NSWindow?) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Outside SwiftUI's update pass, which may be the one adding the view.
            let window = window
            Task { @MainActor in onWindow(window) }
        }
    }
}

/// The thin line between the sections of the menu and of the settings.
package struct Hairline: View {
    package init() {}

    package var body: some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(height: 1)
    }
}

/// A display's icon in a small raised tile, beside its name.
package struct IconTile: View {
    let systemName: String
    var size: CGFloat = 36

    package init(systemName: String, size: CGFloat = 36) {
        self.systemName = systemName
        self.size = size
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Image(systemName: systemName)
            .font(.system(size: size * 0.45, weight: .light))
            .foregroundStyle(Palette.text)
            .frame(width: size, height: size)
            .background(shape.fill(Palette.raised))
            .overlay(shape.strokeBorder(Palette.raisedEdge, lineWidth: 1))
    }
}

/// A small flat button. A raised one acts; a sunken one, a field, holds a choice. Either turns blue when on.
package struct FlatButtonStyle: ButtonStyle {
    package enum Kind {
        case raised, field
    }

    var kind = Kind.raised
    var isOn = false

    package func makeBody(configuration: Configuration) -> some View {
        FlatButton(label: configuration.label, kind: kind, isOn: isOn, isPressed: configuration.isPressed)
    }

    private struct FlatButton<Label: View>: View {
        let label: Label
        let kind: Kind
        let isOn: Bool
        let isPressed: Bool

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            label
                .font(.sans(12, weight: isOn ? .semibold : .medium))
                .foregroundStyle(isOn || isHovered ? Palette.text : Palette.secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(edge, lineWidth: 1))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if isOn { return Palette.accent.opacity(isPressed ? 0.45 : 0.3) }
            if isPressed { return Color.primary.opacity(0.16) }
            if isHovered { return Color.primary.opacity(0.11) }
            return kind == .raised ? Palette.raised : Palette.well
        }

        private var edge: Color {
            if isOn { return Palette.accent.opacity(0.85) }
            if isHovered { return Color.primary.opacity(0.2) }
            return kind == .raised ? Palette.raisedEdge : Palette.wellEdge
        }
    }
}

extension ButtonStyle where Self == FlatButtonStyle {
    package static var flat: FlatButtonStyle { FlatButtonStyle() }
    package static func flat(isOn: Bool) -> FlatButtonStyle { FlatButtonStyle(isOn: isOn) }
    package static func field(isOn: Bool = false) -> FlatButtonStyle { FlatButtonStyle(kind: .field, isOn: isOn) }
}

/// A small round mark of state: filled for a live signal or a problem, a ring for a caution, gray when idle.
package struct StatusDot: View {
    package enum Kind {
        case idle, live, caution, problem
    }

    let kind: Kind

    package init(kind: Kind) {
        self.kind = kind
    }

    package var body: some View {
        Circle()
            .strokeBorder(color, lineWidth: 1.5)
            .background(Circle().fill(kind == .live || kind == .problem ? color : .clear))
            .frame(width: 8, height: 8)
    }

    private var color: Color {
        switch kind {
        case .idle: Palette.muted
        case .live: Palette.live
        case .caution, .problem: Palette.amber
        }
    }
}

/// A choice among a few values, as a field that opens the list.
package struct ChipMenu<Content: View>: View {
    let title: String
    /// Marks the current value with a warning sign.
    var warns = false
    @ViewBuilder let content: () -> Content

    package init(title: String, warns: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.warns = warns
        self.content = content
    }

    package var body: some View {
        Menu(content: content) {
            HStack(spacing: 4) {
                if warns {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.amber)
                }
                Text(title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Palette.muted)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.field())
        .fixedSize()
    }
}

/// A section's name, in small spaced capitals.
package struct SectionLabel: View {
    let title: Text

    package init(title: LocalizedStringResource) {
        self.title = Text(title)
    }

    /// A title already in the user's language.
    package init(verbatim title: String) {
        self.title = Text(verbatim: title)
    }

    package var body: some View {
        title
            .textCase(.uppercase)
            .font(.mono(10.5))
            .tracking(1.3)
            .foregroundStyle(Palette.muted)
    }
}

/// A line of the settings: the setting's name, a note under it if needed, and its control on the right.
package struct SettingRow<Control: View>: View {
    let title: Text
    var note: Text?
    @ViewBuilder let control: () -> Control

    package init(
        _ title: LocalizedStringResource, note: LocalizedStringResource? = nil, @ViewBuilder control: @escaping () -> Control
    ) {
        self.title = Text(title)
        self.note = note.map { Text($0) }
        self.control = control
    }

    /// A row named after something of the user's, such as a folder.
    package init(verbatim title: String, note: String? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.title = Text(verbatim: title)
        self.note = note.map { Text(verbatim: $0) }
        self.control = control
    }

    package var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.sans(13))
                    .foregroundStyle(Palette.text)
                if let note {
                    note
                        .font(.sans(11.5))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            control()
        }
    }
}

/// An on/off setting: the system switch, at the size of the settings' type.
package struct SettingSwitch: View {
    let title: LocalizedStringResource
    @Binding var isOn: Bool

    package init(_ title: LocalizedStringResource, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    package var body: some View {
        Toggle(isOn: $isOn) { Text(title) }
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
    }
}

/// A permission the app needs: its state, what it is for, and the button that asks for it.
package struct PermissionRow: View {
    let name: LocalizedStringResource
    let purpose: LocalizedStringResource
    let isGranted: Bool
    let request: () -> Void

    package init(
        name: LocalizedStringResource, purpose: LocalizedStringResource, isGranted: Bool, request: @escaping () -> Void
    ) {
        self.name = name
        self.purpose = purpose
        self.isGranted = isGranted
        self.request = request
    }

    package var body: some View {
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

/// What keeps a module from working, said at the top of its settings page, where its shortcut
/// leads while it can't run: without it, the page reads as if the shortcut merely opened the app.
package struct BlockerNotice: View {
    let message: LocalizedStringResource
    let button: LocalizedStringResource
    let action: () -> Void

    package init(_ message: LocalizedStringResource, button: LocalizedStringResource, action: @escaping () -> Void) {
        self.message = message
        self.button = button
        self.action = action
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13))
                .foregroundStyle(Palette.amber)
            Text(message)
                .font(.sans(12))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(action: action) { Text(button) }
                .buttonStyle(.flat)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(shape.fill(Palette.amber.opacity(0.1)))
        .overlay(shape.strokeBorder(Palette.amber.opacity(0.45), lineWidth: 1))
    }
}

/// The top of a module's settings page: its icon, name and one line on what it does, and the
/// switch that turns it on or off.
package struct PageHeader: View {
    let icon: String
    let title: LocalizedStringResource
    let subtitle: LocalizedStringResource
    @Binding var isOn: Bool

    package init(icon: String, title: LocalizedStringResource, subtitle: LocalizedStringResource, isOn: Binding<Bool>) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        _isOn = isOn
    }

    package var body: some View {
        HStack(spacing: 12) {
            IconTile(systemName: icon, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.display(15))
                    .foregroundStyle(Palette.text)
                Text(subtitle)
                    .font(.sans(12))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 6)
            SettingSwitch(title, isOn: $isOn)
        }
    }
}

/// A group of settings under its section label.
package struct SettingGroup<Rows: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let rows: () -> Rows

    package init(_ title: LocalizedStringResource, @ViewBuilder rows: @escaping () -> Rows) {
        self.title = title
        self.rows = rows
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: title)
            rows()
        }
    }
}
