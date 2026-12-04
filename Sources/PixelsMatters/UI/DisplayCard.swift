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
