import CoreGraphics
import SwiftUI

/// What the settings window tells about a display, read-only: the facts of `--dump`, worded for people.
@MainActor
enum DisplayDetails {
    struct Row: Hashable {
        var label: String
        var value: String
    }

    /// Rows in small groups: the picture, the signal, how the app drives the display, its identity.
    static func groups(of display: DisplayController) -> [[Row]] {
        let plan = display.resolution
        var picture: [Row] = []
        if plan.nativeWidth > 0 {
            picture.append(Row(label: "Panel", value: panel(
                width: plan.nativeWidth, height: plan.nativeHeight,
                millimeters: display.physicalSize, isReported: plan.isNativeReported
            )))
        }
        if let index = plan.currentIndex {
            let step = plan.steps[index]
            let scale = plan.isNative(step) ? "native" : "\(plan.percent(of: step))%"
            picture.append(Row(label: "Looks like", value: "\(step.width) × \(step.height) · \(scale)"))
            picture.append(Row(label: "Rendered at", value: "\(step.pixelWidth) × \(step.pixelHeight) px · \(plan.sharpness(of: step).label)"))
        }

        var signal: [Row] = []
        if let rate = display.currentRefreshRate {
            signal.append(Row(label: "Refresh rate", value: RefreshRates.label(rate)))
            if let others = otherRates(current: rate, available: display.refreshRates) {
                signal.append(Row(label: "Also offers", value: others))
            }
        }
        if let mode = display.link.currentMode {
            let count = display.link.modes.count
            signal.append(Row(label: "Color", value: count > 1 ? "\(mode.label) (\(count) modes)" : mode.label))
        }
        signal.append(Row(label: "HDR", value: display.link.hdrSupported ? (display.link.hdrEnabled ? "On" : "Off") : "Not supported"))
        if let preset = display.activePreset {
            signal.append(Row(label: "Preset", value: preset.name))
        }

        var control = [Row(label: "Brightness", value: brightness(display.brightness.control))]
        if display.isMirror {
            control.append(Row(label: "Mirroring", value: "Shows another display's picture"))
        } else {
            control.append(Row(label: "Override", value: override(display.overrideStatus, plan: plan, isBuiltin: display.isBuiltin)))
        }
        // Vendor and product in hexadecimal, as in the override's path.
        var identity = [
            Row(label: "Vendor", value: String(display.vendorID, radix: 16)),
            Row(label: "Product", value: String(display.productID, radix: 16)),
        ]
        if display.serialNumber != 0 {
            identity.append(Row(label: "Serial", value: "\(display.serialNumber)"))
        }
        identity.append(Row(label: "Display ID", value: "\(display.id)"))
        return [picture, signal, control, identity].filter { !$0.isEmpty }
    }

    /// "6144 × 3456 px · 31.6″ · 218 ppi"; the diagonal and density only when the display reports its dimensions.
    nonisolated static func panel(width: Int, height: Int, millimeters: CGSize, isReported: Bool) -> String {
        var parts = ["\(width) × \(height) px"]
        let widthMM = Double(millimeters.width), heightMM = Double(millimeters.height)
        if widthMM > 0, heightMM > 0 {
            parts.append(String(format: "%.1f″", hypot(widthMM, heightMM) / 25.4))
            parts.append("\(Int((Double(width) / (widthMM / 25.4)).rounded())) ppi")
        }
        if !isReported { parts.append("guessed") }
        return parts.joined(separator: " · ")
    }

    /// "60, 50, 48 Hz": the rates offered besides the current one, nil when there are none.
    nonisolated static func otherRates(current: Double, available: [Double]) -> String? {
        let others = available.filter { abs($0 - current) >= 0.01 }
        guard !others.isEmpty else { return nil }
        return others.map(RefreshRates.number).joined(separator: ", ") + " Hz"
    }

    nonisolated static func brightness(_ control: BrightnessControl) -> String {
        switch control {
        case .detecting: "Detecting…"
        case .displayServices: "Through macOS"
        case .ddc(maximum: _, reportsLevel: true): "DDC/CI"
        case .ddc: "DDC/CI, write-only"
        case .software: "Software dimming"
        case .unavailable: "None"
        }
    }

    nonisolated static func override(_ status: ResolutionOverride.Status?, plan: ResolutionPlan, isBuiltin: Bool) -> String {
        switch status {
        case .active?: "Installed, active"
        case .pendingActivation?: isBuiltin ? "Installed, active after a restart" : "Installed, active once reconnected"
        case .outdated?: "Installed, needs an update"
        case .foreign?: "Another app's"
        case .notInstalled?: "Not installed"
        case nil: plan.isRetinaCapable ? "Unavailable: no native size" : "Not needed"
        }
    }
}

/// One display in the settings window: its icon and name, as in the menu, then its details in groups, each
/// label on the left and its value read out on the right.
struct DisplayDetailsSection: View {
    let display: DisplayController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconTile(systemName: display.isBuiltin ? "laptopcomputer" : "display", size: 32)
                Text(display.name)
                    .font(.display(15))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if display.isMain {
                    MainBadge()
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(DisplayDetails.groups(of: display), id: \.self) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(group, id: \.self) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                Text(row.label)
                                    .font(.sans(12.5))
                                    .foregroundStyle(Palette.text)
                                    .fixedSize()
                                // Wraps rather than truncates, should a value not fit.
                                Text(row.value)
                                    .font(.mono(11.5))
                                    .foregroundStyle(Palette.secondary)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// "MAIN", in a thin frame: a state, not a button.
private struct MainBadge: View {
    var body: some View {
        Text("MAIN")
            .font(.mono(9.5))
            .tracking(0.8)
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.raisedEdge, lineWidth: 1))
    }
}
