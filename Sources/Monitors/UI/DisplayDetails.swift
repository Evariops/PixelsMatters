import CoreGraphics
import Design
import SwiftUI

/// What the settings window tells about a display, read-only: the facts of `--dump`, worded for people.
@MainActor
enum DisplayDetails {
    struct Row: Hashable {
        var label: String
        var value: String
        /// Where the value comes from, or what it means, under the pointer.
        var help: String?

        init(label: String.LocalizationValue, value: String, help: String? = nil) {
            self.label = String(localized: label)
            self.value = value
            self.help = help
        }
    }

    struct Group: Hashable {
        var title: String
        var rows: [Row]

        init(title: String.LocalizationValue, rows: [Row]) {
            self.title = String(localized: title)
            self.rows = rows
        }
    }

    /// The picture, the connection, how the app drives the display, its identity: related facts share a line, so
    /// that a display's page fits the window. `connection` is read apart, off the main thread.
    static func groups(of display: DisplayController, connection: Connection?) -> [Group] {
        let plan = display.resolution
        var picture: [Row] = []
        if plan.nativeWidth > 0 {
            let panel = [
                panel(width: plan.nativeWidth, height: plan.nativeHeight, isReported: plan.isNativeReported),
                size(pixelWidth: plan.nativeWidth, millimeters: display.physicalSize),
            ].compactMap { $0 }
            picture.append(Row(label: "Panel", value: panel.joined(separator: " · ")))
        }
        if let index = plan.currentIndex {
            let step = plan.steps[index]
            let scale = plan.isNative(step) ? String(localized: "native") : "\(plan.percent(of: step))%"
            picture.append(Row(label: "Looks like", value: "\(step.width) × \(step.height) · \(scale)"))
            picture.append(Row(label: "Rendered at", value: "\(step.pixelWidth) × \(step.pixelHeight) px · \(plan.sharpness(of: step).label)"))
        }
        if let rate = display.currentRefreshRate {
            let others = otherRates(current: rate, available: display.refreshRates)
            let value = others.map { String(localized: "\(RefreshRates.label(rate)) (also \($0))") } ?? RefreshRates.label(rate)
            picture.append(Row(label: "Refresh rate", value: value))
        }
        if let color = color(display.link) {
            picture.append(Row(label: "Color", value: color))
        }
        if !PrivateAPI.isVerifiedSystem {
            picture.append(Row(
                label: "Color modes", value: String(localized: "On macOS \(PrivateAPI.verifiedMajorVersions.lowerBound) only"),
                help: String(localized: "PixelsMatters reads and sets them through private macOS calls, checked on that version.")
            ))
        }
        if let preset = display.activePreset {
            picture.append(Row(label: "Preset", value: preset.name))
        }

        let link = connection.map { connectionRows($0, display: display) } ?? []

        var control = [Row(label: "Brightness", value: brightness(display.brightness.control))]
        if display.isMirror {
            control.append(Row(label: "Mirroring", value: String(localized: "Shows another display's picture")))
        } else {
            control.append(Row(label: "Override", value: override(display.overrideStatus, plan: plan, isBuiltin: display.isBuiltin)))
        }

        var identity: [Row] = []
        if let manufacturer = manufacturer(vendorID: display.vendorID) {
            identity.append(Row(
                label: "Manufacturer", value: manufacturer,
                help: String(localized: "The three-letter ID in the display's EDID, from the UEFI Forum's public registry.")
            ))
        }
        // In hexadecimal, as in the override's path. Product codes have no public registry: each manufacturer
        // numbers its own models.
        identity.append(Row(
            label: "IDs",
            value: String(
                localized: "vendor \(String(display.vendorID, radix: 16)) · product \(String(display.productID, radix: 16)) · display \(String(display.id))"),
            help: String(localized: "Vendor and product from the EDID; the display number macOS gives the display.")
        ))
        if display.serialNumber != 0 {
            identity.append(Row(label: "Serial", value: "\(display.serialNumber)"))
        }
        if let edid = connection?.edid, let made = manufactured(week: edid.week, year: edid.year) {
            identity.append(Row(label: "Made", value: made))
        }

        return [
            Group(title: "Picture", rows: picture),
            Group(title: "Connection", rows: link),
            Group(title: "Control", rows: control),
            Group(title: "Identity", rows: identity),
        ].filter { !$0.rows.isEmpty }
    }

    /// "10-bit · RGB (5 modes) · HDR off". HDR is told when the display has it and the mode does not say it.
    private static func color(_ link: LinkModeController) -> String? {
        guard let mode = link.currentMode else {
            return link.hdrSupported ? hdr(link.hdrEnabled) : nil
        }
        var value = link.modes.count > 1 ? String(localized: "\(mode.label) (\(link.modes.count) modes)") : mode.label
        if link.hdrSupported, !mode.isHDR { value += " · " + hdr(link.hdrEnabled) }
        return value
    }

    private static func hdr(_ enabled: Bool) -> String {
        enabled ? String(localized: "HDR on") : String(localized: "HDR off")
    }

    private static func connectionRows(_ connection: Connection, display: DisplayController) -> [Row] {
        var rows: [Row] = []
        if let transport = connection.transportName {
            let value = [transport, connection.thunderboltBandwidth.map(Connection.gigabits)].compactMap { $0 }
            rows.append(Row(
                label: "Connection", value: value.joined(separator: " · "),
                help: connection.thunderboltBandwidth == nil
                    ? nil : String(localized: "The Thunderbolt link's bandwidth, shared by everything on it.")
            ))
        }
        if let device = connection.thunderboltDevice {
            rows.append(Row(
                label: "Device", value: device,
                help: String(localized: "The Thunderbolt device: the display itself, or the dock it is connected to.")))
        }
        // Thunderbolt has no video of its own: the Mac's display engine sends DisplayPort, which Thunderbolt
        // carries in a tunnel to the display's controller.
        if let link = connection.displayPort {
            var value = "DisplayPort " + link.label(namingLanes: false)
            var help = String(
                localized: "The video travels as a DisplayPort signal inside the Thunderbolt link, from the Mac's display engine to the display's Thunderbolt controller: \(link.label).")
            if let need = uncompressedNeed(of: display), let carried = link.gigabitsPerSecond,
               Connection.usesCompression(pixelsPerSecond: need.pixels, bitsPerPixel: need.bits, link: carried) == true {
                let picture = need.pixels * need.bits / 1e9
                value += " · DSC"
                help += " " + String(
                    localized: "DSC, Display Stream Compression: the picture needs \(Connection.gigabits(picture)) uncompressed, the link carries \(Connection.gigabits(carried)).")
            }
            rows.append(Row(label: "Video tunnel", value: value, help: help))
        }
        if let edid = connection.edid {
            // The input the display declares is the one behind its own controller: over Thunderbolt, the tunnel's
            // DisplayPort, already said above.
            let input = connection.kind == .thunderbolt ? nil : edid.interface.map { String(localized: "\($0) input") }
            let value = [edid.version, input, edid.bitsPerColor.map { String(localized: "\($0)-bit color") }].compactMap { $0 }
            rows.append(Row(
                label: "EDID", value: value.joined(separator: " · "),
                help: String(localized: "The version of the display's EDID, and what it says the display accepts.")))
        }
        return rows
    }

    /// Pixels per second and bits per pixel of the signal, when the display is sent its panel's own timing: the
    /// scaled modes, which macOS renders and scales itself. Nil for the 1x modes below native.
    private static func uncompressedNeed(of display: DisplayController) -> (pixels: Double, bits: Double)? {
        let plan = display.resolution
        guard let index = plan.currentIndex, let rate = display.currentRefreshRate, let mode = display.link.currentMode else { return nil }
        let step = plan.steps[index]
        guard step.isHiDPI || plan.isNative(step) else { return nil }
        let components = switch mode.encoding {
        case .ycbcr422: 2.0
        case .ycbcr420: 1.5
        default: 3.0
        }
        return (Double(plan.nativeWidth * plan.nativeHeight) * rate, Double(mode.bitDepth) * components)
    }

    /// "6144 × 3456 px · 6K", with "guessed" when no mode is flagged native.
    nonisolated static func panel(width: Int, height: Int, isReported: Bool) -> String {
        var parts = ["\(width) × \(height) px"]
        if let name = ResolutionClass.name(width: width, height: height) { parts.append(name) }
        if !isReported { parts.append(String(localized: "guessed")) }
        return parts.joined(separator: " · ")
    }

    /// "31.5″ · 223 ppi", when the display reports its dimensions.
    nonisolated static func size(pixelWidth: Int, millimeters: CGSize) -> String? {
        let width = Double(millimeters.width), height = Double(millimeters.height)
        guard width > 0, height > 0, pixelWidth > 0 else { return nil }
        let diagonal = String(format: "%.1f″", hypot(width, height) / 25.4)
        return "\(diagonal) · \(Int((Double(pixelWidth) / (width / 25.4)).rounded())) ppi"
    }

    /// "LG Electronics · GSM", or the ID alone for a manufacturer the app does not name.
    nonisolated static func manufacturer(vendorID: UInt32) -> String? {
        guard let code = Manufacturers.code(vendorID: vendorID) else { return nil }
        return Manufacturers.name(vendorID: vendorID).map { "\($0) · \(code)" } ?? code
    }

    /// "Week 12, 2025". EDID week 255 marks a model year.
    nonisolated static func manufactured(week: Int, year: Int) -> String? {
        guard year > 1990 else { return nil }
        switch week {
        // As text: a localized integer takes a thousands separator.
        case 1...54: return String(localized: "Week \(week), \(String(year))")
        case 255: return String(localized: "Model year \(String(year))")
        default: return "\(year)"
        }
    }

    /// "60, 50, 48 Hz": the rates offered besides the current one, nil when there are none.
    nonisolated static func otherRates(current: Double, available: [Double]) -> String? {
        let others = available.filter { abs($0 - current) >= 0.01 }
        guard !others.isEmpty else { return nil }
        return others.map(RefreshRates.number).joined(separator: ", ") + " Hz"
    }

    nonisolated static func brightness(_ control: BrightnessControl) -> String {
        switch control {
        case .detecting: String(localized: "Detecting…")
        case .displayServices: String(localized: "Through macOS")
        case .ddc(maximum: _, reportsLevel: true): "DDC/CI"
        case .ddc: String(localized: "DDC/CI, write-only")
        case .software: String(localized: "Software dimming")
        case .unavailable: String(localized: "None")
        }
    }

    nonisolated static func override(_ status: ResolutionOverride.Status?, plan: ResolutionPlan, isBuiltin: Bool) -> String {
        switch status {
        case .active?: String(localized: "Installed, active")
        // Not ternaries: their strings would stay out of the string catalog.
        case .pendingActivation?:
            if isBuiltin { String(localized: "Installed, active after a restart") } else { String(localized: "Installed, active once reconnected") }
        case .outdated?: String(localized: "Installed, needs an update")
        case .foreign?: String(localized: "Another app's")
        case .notInstalled?: String(localized: "Not installed")
        case nil: if plan.isRetinaCapable { String(localized: "Unavailable: no native size") } else { String(localized: "Not needed") }
        }
    }
}

/// One display in the settings window: its icon and name, as in the menu, then its details in titled groups,
/// each label on the left and its value read out on the right.
package struct DisplayDetailsPage: View {
    let display: DisplayController
    @State private var connection: Connection?
    @State private var isConfirmingRemoval = false

    package init(display: DisplayController) {
        self.display = display
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                IconTile(systemName: display.isBuiltin ? "laptopcomputer" : "display", size: 36)
                Text(display.name)
                    .font(.display(15))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if display.isMain {
                    MainBadge()
                }
            }

            ForEach(DisplayDetails.groups(of: display, connection: connection), id: \.self) { group in
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(verbatim: group.title)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(group.rows, id: \.self) { row in
                            DetailRow(row: row)
                        }
                    }
                }
            }

            if display.overrideStatus?.isOurs == true {
                removal
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(Text("Remove the intermediate resolutions of “\(display.name)”?"), isPresented: $isConfirmingRemoval) {
            Button("Remove", role: .destructive) { display.removeOverride() }
        } message: {
            Text("The file that was there before comes back, or macOS's own. If this display runs one of these resolutions, macOS picks another one, and may arrange your displays again, the next time it connects.")
        }
        // The registry walk takes a few milliseconds: off the main thread, once per display shown.
        .task {
            let id = display.id
            connection = await Task.detached(priority: .utility) { Connections.read(display: id) }.value
        }
    }

    /// The way out of what Install wrote, which lies outside the app: deleting the app leaves it there.
    private var removal: some View {
        HStack(spacing: 12) {
            Text(display.overrideError ?? String(localized: "The intermediate resolutions stay installed without PixelsMatters."))
                .font(.sans(11.5))
                .foregroundStyle(display.overrideError == nil ? Palette.secondary : Palette.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(display.isInstallingOverride ? "…" : String(localized: "Remove…")) { isConfirmingRemoval = true }
                .buttonStyle(.flat)
                .disabled(display.isInstallingOverride)
                .fixedSize()
        }
    }
}

private struct DetailRow: View {
    let row: DisplayDetails.Row

    var body: some View {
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
        .help(row.help ?? "")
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
