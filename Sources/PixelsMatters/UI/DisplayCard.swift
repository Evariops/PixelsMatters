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
                OverrideRow(display: display)
                OptionsRow(display: display)
                if let pending = display.pendingColorChange {
                    ColorConfirmation(display: display, pending: pending)
                }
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

/// Shown only until our resolutions are active.
private struct OverrideRow: View {
    let display: DisplayController

    var body: some View {
        switch display.overrideStatus {
        case .notInstalled?, .foreign?:
            ControlRow(icon: "plus.viewfinder", reservesValue: false) {
                HStack(spacing: 6) {
                    Text(caption)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(display.overrideError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        .lineLimit(1)
                        .help(display.overrideError ?? "")
                    Spacer(minLength: 0)
                    Button(display.isInstallingOverride ? "…" : replacesForeign ? "Replace" : "Install") {
                        display.installOverride()
                    }
                    .glassChip(isOn: false)
                    .disabled(display.isInstallingOverride)
                    .help(installHelp)
                }
            }
        case .pendingActivation?:
            ControlRow(icon: "arrow.clockwise", reservesValue: false) {
                Text(display.isBuiltin ? "Restart to activate the resolutions" : "Reconnect to activate the resolutions")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(display.isBuiltin
                        ? "macOS reads display overrides at startup."
                        : "macOS reads display overrides when a display connects: unplug it and plug it back in.")
            }
        case .active?, nil:
            EmptyView()
        }
    }

    private var replacesForeign: Bool { display.overrideStatus == .foreign }

    private var caption: String {
        if display.overrideError != nil { return "Installation failed" }
        return replacesForeign ? "Resolutions from another app" : "Intermediate resolutions"
    }

    private var installHelp: String {
        let action = replacesForeign
            ? "Replaces the resolutions another app installed for this display with PixelsMatters' own"
            : "Writes PixelsMatters' resolutions to /Library/Displays"
        return "\(action), after backing up the current file. macOS may ask for administrator approval, once."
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

/// Preset, color mode, HDR and refresh rate, as chips. Each one only when the display offers a choice.
private struct OptionsRow: View {
    let display: DisplayController

    var body: some View {
        if hasLeadingChips || hasTrailingChips {
            ControlRow(icon: "paintpalette", reservesValue: false) {
                // One line when it fits; a long color label pushes HDR and the refresh rate to a second one.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        leadingChips
                        trailingChips
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) { leadingChips }
                        HStack(spacing: 6) { trailingChips }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var hasLeadingChips: Bool { !display.presets.isEmpty || display.selectableColorModes.count > 1 }
    private var hasTrailingChips: Bool { display.hdrSupported || display.refreshRates.count > 1 }

    @ViewBuilder private var leadingChips: some View {
        if !display.presets.isEmpty {
            presetMenu
        }
        if display.selectableColorModes.count > 1, let current = display.currentColorMode {
            colorMenu(modes: display.selectableColorModes, current: current)
        }
    }

    @ViewBuilder private var trailingChips: some View {
        if display.hdrSupported {
            Button("HDR") { display.setHDR(!display.hdrEnabled) }
                .glassChip(isOn: display.hdrEnabled)
        }
        if display.refreshRates.count > 1, let current = display.currentRefreshRate {
            rateMenu(current: current)
        }
    }

    private var presetMenu: some View {
        Menu(display.activePreset?.shortName ?? "Preset") {
            ForEach(display.presets, id: \.self) { preset in
                Toggle(preset.name, isOn: Binding(
                    get: { preset.index == display.activePreset?.index },
                    set: { if $0 { display.selectPreset(preset) } }
                ))
            }
        }
        .menuStyle(.button)
        .glassChip(isOn: false)
        .fixedSize()
        .help(display.activePreset?.name ?? "")
    }

    private func colorMenu(modes: [ColorMode], current: ColorMode) -> some View {
        let warning = display.colorWarning
        return Menu {
            ForEach(modes, id: \.self) { mode in
                Toggle(mode == warning?.better ? "\(mode.label) (recommended)" : mode.label, isOn: Binding(
                    get: { mode == current },
                    set: { if $0 { display.selectColorMode(mode) } }
                ))
            }
        } label: {
            if warning != nil {
                Label(current.label, systemImage: "exclamationmark.triangle.fill")
            } else {
                Text(current.label)
            }
        }
        .menuStyle(.button)
        .glassChip(isOn: false)
        .tint(warning != nil ? .orange : nil)
        .fixedSize()
        .help(warning.map { "\($0.message). Recommended: \($0.better.label)." } ?? "")
    }

    private func rateMenu(current: Double) -> some View {
        Menu(RefreshRates.label(current)) {
            ForEach(display.refreshRates, id: \.self) { rate in
                Toggle(RefreshRates.label(rate), isOn: Binding(
                    get: { abs(rate - current) < 0.01 },
                    set: { if $0 { display.setRefreshRate(rate) } }
                ))
            }
        }
        .menuStyle(.button)
        .glassChip(isOn: false)
        .fixedSize()
    }
}

private struct ColorConfirmation: View {
    let display: DisplayController
    let pending: PendingColorChange

    var body: some View {
        ControlRow(icon: "clock.arrow.circlepath", reservesValue: false) {
            HStack(spacing: 6) {
                Text("Reverting in \(pending.secondsLeft) s")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                Spacer(minLength: 0)
                Button("Revert") { display.revertColorMode() }
                    .glassChip(isOn: false)
                Button("Keep") { display.keepColorMode() }
                    .glassChip(isOn: true)
            }
        }
    }
}
