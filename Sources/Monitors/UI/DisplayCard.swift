import Design
import SwiftUI

struct DisplayCard: View {
    let display: DisplayController
    let showsMainControl: Bool
    let makeMain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            VStack(alignment: .leading, spacing: 6) {
                BrightnessRow(display: display)
                // A mirror shows its primary's picture: only the brightness is its own.
                if !display.isMirror {
                    ResolutionRow(display: display)
                    if let pending = display.modeTrial.pending {
                        ConfirmationRow(pending: pending, revert: display.revertMode, keep: display.keepMode)
                    }
                    OverrideRow(display: display)
                    OptionsRow(display: display)
                    if let pending = display.link.pending {
                        ConfirmationRow(pending: pending, revert: display.link.revert, keep: display.link.keep)
                    }
                }
                if let error = display.actionError {
                    ErrorRow(message: error)
                }
            }
        }
    }

    /// The display's icon and name, with the size it looks like and how sharp that renders.
    private var header: some View {
        HStack(spacing: 12) {
            IconTile(systemName: display.isBuiltin ? "laptopcomputer" : "display")
            VStack(alignment: .leading, spacing: 4) {
                Text(display.name)
                    .font(.display(15))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if let step = currentStep {
                    SharpnessLabel(size: "\(step.width) × \(step.height)", sharpness: display.resolution.sharpness(of: step))
                        .font(.sans(12, weight: .medium))
                }
            }
            Spacer(minLength: 8)
            if showsMainControl, !display.isMirror {
                // On for the main display; on the others, a click makes it main.
                Button("Main") {
                    if !display.isMain { makeMain() }
                }
                .buttonStyle(.flat(isOn: display.isMain))
                .help(display.isMain ? "Main display" : "Make this the main display")
            }
        }
    }

    private var currentStep: ResolutionStep? {
        display.resolution.currentIndex.map { display.resolution.steps[$0] }
    }
}

private struct BrightnessRow: View {
    let display: DisplayController

    private var brightness: BrightnessController { display.brightness }

    var body: some View {
        ControlRow(icon: brightness.level < 0.5 ? "sun.min" : "sun.max", value: value) {
            // The slider spans what the display can do: from 30% in software, from (nearly) 0 in hardware.
            GlassSlider(
                value: Binding(
                    get: { (brightness.level - lowest) / (1 - lowest) },
                    set: { brightness.set(lowest + $0 * (1 - lowest)) }
                ),
                accessibilityTitle: String(localized: "Brightness"),
                accessibilityValue: value
            )
            .disabled(!brightness.isAvailable)
        }
        .help(help)
    }

    private var lowest: Double { brightness.minimum }

    private var value: String {
        guard brightness.isAvailable, brightness.isKnown else { return "–" }
        return "\(Int((brightness.level * 100).rounded()))%"
    }

    private var help: String {
        switch brightness.control {
        case .software: String(localized: "This display has no brightness control: dimmed in software.")
        case .unavailable:
            if let preset = display.activePreset {
                String(localized: "The “\(preset.name)” preset sets the brightness.")
            } else {
                String(localized: "This display offers no way to change its brightness.")
            }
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
                        accessibilityTitle: String(localized: "Resolution"),
                        accessibilityValue: "\(size(at: settledIndex)), \(percent(at: settledIndex))",
                        landmarks: plan.sharpPositions,
                        // One notch at a time, whatever the gap between notches.
                        adjust: { up in display.applyResolution(at: settledIndex + (up ? 1 : -1)) },
                        onEditingChanged: { editing in
                            guard !editing, dragFraction != nil else { return }
                            let index = shownIndex
                            dragFraction = nil
                            display.applyResolution(at: index)
                        },
                        bubble: {
                            SharpnessLabel(size: size(at: shownIndex), sharpness: plan.sharpness(of: step(at: shownIndex)))
                        }
                    )
                } else {
                    Text(size(at: 0))
                        .font(.sans(12, weight: .medium))
                        .foregroundStyle(Palette.text)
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
        return plan.isNative(step) ? String(localized: "native") : "\(plan.percent(of: step))%"
    }
}

/// Shown only until our resolutions are active.
private struct OverrideRow: View {
    let display: DisplayController

    var body: some View {
        switch display.overrideStatus {
        case .notInstalled?, .foreign?, .outdated?:
            ControlRow(icon: "plus.viewfinder", reservesValue: false) {
                HStack(spacing: 6) {
                    Text(caption)
                        .font(.sans(12))
                        .foregroundStyle(display.overrideError == nil ? Palette.secondary : Palette.amber)
                        .lineLimit(1)
                        .help(display.overrideError ?? "")
                    Spacer(minLength: 0)
                    Button(display.isInstallingOverride ? "…" : buttonTitle) {
                        display.installOverride()
                    }
                    .buttonStyle(.flat)
                    .disabled(display.isInstallingOverride)
                    .help(installHelp)
                }
            }
        case .pendingActivation?:
            ControlRow(icon: "arrow.clockwise", reservesValue: false) {
                Text(display.isBuiltin ? "Restart to activate the resolutions" : "Reconnect to activate the resolutions")
                    .font(.sans(12))
                    .foregroundStyle(Palette.secondary)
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

    private var buttonTitle: String {
        switch display.overrideStatus {
        case .foreign?: String(localized: "Replace")
        case .outdated?: String(localized: "Update")
        default: String(localized: "Install")
        }
    }

    private var caption: String {
        if display.overrideError != nil { return String(localized: "Resolutions unchanged") }
        switch display.overrideStatus {
        case .foreign?: return String(localized: "Resolutions from another app")
        case .outdated?: return String(localized: "Resolutions to update")
        default: return String(localized: "Intermediate resolutions")
        }
    }

    private var installHelp: String {
        let action = switch display.overrideStatus {
        case .foreign?: String(localized: "Replaces the resolutions another app installed for this display with PixelsMatters' own")
        case .outdated?: String(localized: "Rewrites PixelsMatters' resolutions for this display, with the ones macOS ships for it")
        default: String(localized: "Writes PixelsMatters' resolutions to /Library/Displays, with the ones macOS ships for this display")
        }
        return String(localized: "\(action), after backing up the current file. macOS asks for administrator approval.")
    }
}

/// "● 3312 × 1863 softened": the size, and how crisp it renders on this panel, green when sharp.
private struct SharpnessLabel: View {
    let size: String
    let sharpness: Sharpness

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(kind: dot)
            Text(size)
                .foregroundStyle(Palette.text)
            Text(sharpness.label)
                .foregroundStyle(Palette.muted)
        }
    }

    private var dot: StatusDot.Kind {
        switch sharpness {
        case .sharp: .live
        case .softened: .caution
        case .blurry: .problem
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

    private var link: LinkModeController { display.link }
    private var hasLeadingChips: Bool { !display.presets.isEmpty || link.selectableModes.count > 1 }
    private var hasTrailingChips: Bool { link.hdrSupported || display.refreshRates.count > 1 }

    @ViewBuilder private var leadingChips: some View {
        if !display.presets.isEmpty {
            presetMenu
        }
        if link.selectableModes.count > 1, let current = link.currentMode {
            colorMenu(modes: link.selectableModes, current: current)
        }
    }

    @ViewBuilder private var trailingChips: some View {
        if link.hdrSupported {
            Button { display.setHDR(!link.hdrEnabled) } label: { Text(verbatim: "HDR") }
                .buttonStyle(.field(isOn: link.hdrEnabled))
        }
        if display.refreshRates.count > 1, let current = display.currentRefreshRate {
            rateMenu(current: current)
        }
    }

    private var presetMenu: some View {
        ChipMenu(title: display.activePreset?.shortName ?? String(localized: "Preset")) {
            ForEach(display.presets, id: \.self) { preset in
                Toggle(preset.name, isOn: Binding(
                    get: { preset.index == display.activePreset?.index },
                    set: { if $0 { display.selectPreset(preset) } }
                ))
            }
        }
        .help(display.activePreset?.name ?? "")
    }

    private func colorMenu(modes: [ColorMode], current: ColorMode) -> some View {
        let warning = link.warning
        return ChipMenu(title: current.label, warns: warning != nil) {
            ForEach(modes, id: \.self) { mode in
                Toggle(mode == warning?.better ? String(localized: "\(mode.label) (recommended)") : mode.label, isOn: Binding(
                    get: { mode == current },
                    set: { if $0 { display.selectColorMode(mode) } }
                ))
            }
        }
        .help(warning.map { String(localized: "\($0.message). Recommended: \($0.better.label).") } ?? "")
    }

    private func rateMenu(current: Double) -> some View {
        ChipMenu(title: RefreshRates.label(current)) {
            ForEach(display.refreshRates, id: \.self) { rate in
                Toggle(RefreshRates.label(rate), isOn: Binding(
                    get: { abs(rate - current) < 0.01 },
                    set: { if $0 { display.setRefreshRate(rate) } }
                ))
            }
        }
    }
}

/// A resolution, refresh rate or color mode on trial: it goes back on its own, in case the display went black.
private struct ConfirmationRow<Mode: TrialMode>: View {
    let pending: PendingChange<Mode>
    let revert: () -> Void
    let keep: () -> Void

    var body: some View {
        ControlRow(icon: "clock.arrow.circlepath", reservesValue: false) {
            HStack(spacing: 6) {
                Text(pending.secondsLeft > 0 ? "Reverting in \(pending.secondsLeft) s" : "Reverting…")
                    .font(.sans(12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.text)
                Spacer(minLength: 0)
                Button("Revert", action: revert)
                    .buttonStyle(.flat)
                    .help("Back to \(pending.previous.label)")
                Button("Keep", action: keep)
                    .buttonStyle(.flat(isOn: true))
                    .disabled(pending.secondsLeft == 0)
                    .help(pending.target.label)
            }
        }
    }
}

/// What the last action could not do, until the next one or until the menu opens again.
private struct ErrorRow: View {
    let message: String

    var body: some View {
        ControlRow(icon: "exclamationmark.triangle", reservesValue: false) {
            Text(message)
                .font(.sans(12))
                .foregroundStyle(Palette.amber)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
