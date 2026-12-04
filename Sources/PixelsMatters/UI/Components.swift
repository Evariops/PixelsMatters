import SwiftUI

/// Layout of every control line: the control, then a short value and a small icon on the right.
/// Fixed trailing columns keep the sliders of all displays aligned.
struct ControlRow<Control: View>: View {
    let icon: String
    var value: String?
    /// False for rows without a value (chips, messages), which may use its column too.
    var reservesValue = true
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 6) {
            control()
            if reservesValue {
                Text(value ?? "")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: 38, alignment: .trailing)
            }
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
        }
        .frame(minHeight: 20)
    }
}

/// Thin Tahoe-style slider. The white knob turns into a Liquid Glass lens while it is dragged,
/// like the system sliders on macOS 26. An optional bubble floats above the knob,
/// only while the slider is hovered or dragged.
struct GlassSlider<Bubble: View>: View {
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false
    @State private var isHovered = false
    @State private var bubbleWidth: CGFloat = 60

    private let trackHeight: CGFloat = 4
    private let knob = CGSize(width: 22, height: 14)

    init(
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

    var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.width - knob.width)
            let center = knob.width / 2 + travel * min(1, max(0, value))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: trackHeight)
                Capsule()
                    .fill(colorScheme == .dark ? Color.white : Color.accentColor)
                    .frame(width: center, height: trackHeight)
                ForEach(landmarks, id: \.self) { landmark in
                    Circle()
                        .fill(Color.gray)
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
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottom)))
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
            .font(.system(size: 11, weight: .semibold))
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
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        } else {
            Capsule()
                .fill(Color.white)
                .frame(width: knob.width, height: knob.height)
                .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.5)
                .transition(.scale(scale: 1.3).combined(with: .opacity))
        }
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
    init(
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
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { ReportingView(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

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

extension View {
    /// `.glassProminent` when on, `.glass` otherwise, as a small capsule.
    @ViewBuilder
    func glassChip(isOn: Bool) -> some View {
        Group {
            if isOn {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.mini)
    }
}
