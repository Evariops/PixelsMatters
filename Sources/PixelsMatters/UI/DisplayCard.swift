import SwiftUI

struct DisplayCard: View {
    let display: DisplayController
    let showsMainControl: Bool
    let makeMain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            VStack(alignment: .leading, spacing: 4) {
                BrightnessRow(display: display)
                ResolutionRow(display: display)
            }
            .padding(.horizontal, 6)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: display.isBuiltin ? "laptopcomputer" : "display")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(display.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 6)
            if showsMainControl {
                // Filled on the main display; on the others, a click makes it main.
                Button("Main") {
                    if !display.isMain { makeMain() }
                }
                .glassChip(isOn: display.isMain)
                .help(display.isMain ? "Main display" : "Make this the main display")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 28)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct BrightnessRow: View {
    let display: DisplayController

    var body: some View {
        ControlRow(icon: display.brightness < 0.5 ? "sun.min" : "sun.max", value: value) {
            // The slider spans what the display can do: from 30% in software, from (nearly) 0 in hardware.
            GlassSlider(
                value: Binding(
                    get: { (display.brightness - lowest) / (1 - lowest) },
                    set: { display.setBrightness(lowest + $0 * (1 - lowest)) }
                ),
                accessibilityTitle: "Brightness",
                accessibilityValue: value
            )
            .disabled(!display.isBrightnessAvailable)
        }
        .help(help)
    }

    private var lowest: Double { display.minimumBrightness }

    private var value: String {
        guard display.isBrightnessAvailable, display.isBrightnessKnown else { return "–" }
        return "\(Int((display.brightness * 100).rounded()))%"
    }

    private var help: String {
        switch display.brightnessControl {
        case .software: "This display has no brightness control: dimmed in software."
        case .unavailable: "This display offers no way to change its brightness."
        case .detecting, .displayServices, .ddc: ""
        }
    }
}

private struct ResolutionRow: View {
    let display: DisplayController
    /// Position while dragging; the mode is only applied on release.
    @State private var dragFraction: Double?

    private var plan: ResolutionPlan { display.resolution }
    private var settledIndex: Int { display.requestedResolutionIndex ?? plan.currentIndex ?? 0 }
    private var shownIndex: Int { dragFraction.map { plan.index(nearest: $0) } ?? settledIndex }

    var body: some View {
        if !plan.steps.isEmpty {
            ControlRow(icon: "arrow.up.left.and.arrow.down.right", value: percent(at: shownIndex)) {
                if plan.steps.count > 1 {
                    GlassSlider(
                        value: Binding(get: { dragFraction ?? plan.position(of: settledIndex) }, set: { dragFraction = $0 }),
                        accessibilityTitle: "Resolution",
                        accessibilityValue: "\(size(at: settledIndex)), \(percent(at: settledIndex))",
                        landmarks: plan.sharpPositions,
                        // One notch at a time, whatever the gap between notches.
                        adjust: { up in display.applyResolution(at: settledIndex + (up ? 1 : -1)) },
                        onEditingChanged: { editing in
                            guard !editing, dragFraction != nil else { return }
                            let index = shownIndex
                            dragFraction = nil
                            display.applyResolution(at: index)
                        }
                    ) {
                        SharpnessLabel(size: size(at: shownIndex), sharpness: plan.sharpness(of: step(at: shownIndex)))
                    }
                } else {
                    Text(size(at: 0))
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func step(at index: Int) -> ResolutionStep {
        plan.steps[min(max(0, index), plan.steps.count - 1)]
    }

    /// Shown in the bubble, while hovering or dragging.
    private func size(at index: Int) -> String {
        let step = step(at: index)
        return "\(step.width) × \(step.height)"
    }

    private func percent(at index: Int) -> String {
        let step = step(at: index)
        return plan.isNative(step) ? "native" : "\(plan.percent(of: step))%"
    }
}

/// "3312 × 1863 ● softened": the size, and how crisp it renders on this panel.
private struct SharpnessLabel: View {
    let size: String
    let sharpness: Sharpness

    var body: some View {
        HStack(spacing: 5) {
            Text(size)
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(sharpness.label)
                .foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        switch sharpness {
        case .sharp: .green
        case .softened: .yellow
        case .blurry: .orange
        }
    }
}
