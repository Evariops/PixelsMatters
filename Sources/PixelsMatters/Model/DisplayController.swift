import CoreGraphics
import Foundation
import Observation
import os

enum BrightnessControl: Equatable {
    case detecting
    /// Built-in panel and Apple-controlled displays.
    case displayServices
    /// External display answering DDC/CI on the controller's channel. Some monitors take writes but never
    /// report their level (the LG UltraFine 6K): theirs is the last one we set.
    case ddc(maximum: UInt16, reportsLevel: Bool)
    /// Gamma dimming, for displays without hardware control.
    case software
    /// No hardware control and no gamma table to scale (virtual displays).
    case unavailable
}

struct PendingColorChange: Equatable {
    var previous: ColorMode
    var target: ColorMode
    var secondsLeft: Int

    enum Selection: Equatable {
        case nothing
        /// Back to the confirmed mode, as with Revert.
        case revert
        /// Try the mode, with a countdown back to the confirmed one.
        case tryMode(revertingTo: ColorMode)
    }

    /// During a countdown, the way back stays the last confirmed mode, never the one on trial.
    static func select(_ mode: ColorMode, current: ColorMode?, pending: PendingColorChange?) -> Selection {
        guard let current, mode != current else { return .nothing }
        let confirmed = pending?.previous ?? current
        return mode == confirmed ? .revert : .tryMode(revertingTo: confirmed)
    }
}

/// State and actions for one display.
@MainActor
@Observable
final class DisplayController: Identifiable {
    static let colorRevertDelay = 15

    let id: CGDirectDisplayID
    let isBuiltin: Bool
    /// From the display's EDID. The serial is often 0.
    let vendorID: UInt32
    let productID: UInt32
    let serialNumber: UInt32
    /// In millimeters; zero when the display does not report it.
    let physicalSize: CGSize
    private(set) var name: String
    private(set) var isMain = false
    private(set) var origin: CGPoint = .zero

    private(set) var brightness: Double = 1
    private(set) var brightnessControl: BrightnessControl = .detecting
    /// False when the monitor accepts DDC writes but never reported its level.
    private(set) var isBrightnessKnown = true

    private(set) var resolution: ResolutionPlan = .empty
    /// Notch just picked by the user, shown until macOS reports the new mode.
    private(set) var requestedResolutionIndex: Int?

    /// Our `scale-resolutions` override; nil when it does not apply (no Retina modes, or no reported native size).
    private(set) var overrideStatus: ResolutionOverride.Status?
    private(set) var isInstallingOverride = false
    private(set) var overrideError: String?

    private(set) var refreshRates: [Double] = []
    private(set) var currentRefreshRate: Double?

    /// Reference modes of XDR panels; empty elsewhere. The list is read once, the active one on each refresh.
    private(set) var presets: [DisplayPreset] = []
    private(set) var activePresetIndex: Int?
    @ObservationIgnored private var presetsLoaded = false

    private(set) var colorModes: [ColorMode] = []
    private(set) var currentColorIndex: Int?
    private(set) var hdrSupported = false
    private(set) var hdrEnabled = false
    private(set) var pendingColorChange: PendingColorChange?

    @ObservationIgnored private(set) var ddc: DDCChannel?
    /// Key of what is remembered for this display.
    private let identity: String
    /// Called when DDC writes fail: macOS may have replaced the service without a reconfiguration.
    private let onChannelFailure: () -> Void
    @ObservationIgnored private var modes: [CGDisplayMode] = []
    @ObservationIgnored private var modeInfos: [ModeInfo] = []
    @ObservationIgnored private var lastBrightnessChange: ContinuousClock.Instant?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var revertTask: Task<Void, Never>?
    /// What the remembered link mode depends on, as last seen: a change is a chance to restore it.
    @ObservationIgnored private var restoreContext: RestoreContext?
    @ObservationIgnored private var restoreAfterWakeUntil: ContinuousClock.Instant?

    private struct RestoreContext: Equatable {
        var offered: [ColorMode]
        var isHDR: Bool?
    }

    init(id: CGDirectDisplayID, ddc: DDCChannel?, onChannelFailure: @escaping () -> Void) {
        let isBuiltin = CGDisplayIsBuiltin(id) != 0
        self.id = id
        self.isBuiltin = isBuiltin
        self.vendorID = CGDisplayVendorNumber(id)
        self.productID = CGDisplayModelNumber(id)
        self.serialNumber = CGDisplaySerialNumber(id)
        self.physicalSize = CGDisplayScreenSize(id)
        self.name = Displays.name(of: id)
        self.identity = Displays.identity(of: id)
        self.ddc = isBuiltin ? nil : ddc
        self.onChannelFailure = onChannelFailure
        reload()
    }

    // MARK: Refresh

    /// Re-reads what a reconfiguration can change (modes, arrangement, override), then everything `refresh` reads.
    func reload() {
        name = Displays.name(of: id)
        isMain = CGDisplayIsMain(id) != 0
        origin = CGDisplayBounds(id).origin

        modes = Displays.modes(of: id)
        modeInfos = modes.map(ModeInfo.init)
        let current = CGDisplayCopyDisplayMode(id).map(ModeInfo.init)
        resolution = ResolutionPlanner.plan(modes: modeInfos, current: current)
        requestedResolutionIndex = nil
        refreshRates = current.map { RefreshRates.available(in: modeInfos, for: $0) } ?? []
        currentRefreshRate = current.map { RefreshRates.rounded($0.refreshRate) }

        if !presetsLoaded {
            presets = DisplayPresets.list(for: id)
            presetsLoaded = true
        }
        // Only changes on install and when the display is attached again, both of which reload.
        overrideStatus = ResolutionOverride.Target(display: id, plan: resolution)
            .map { ResolutionOverride.status(of: $0, modes: modeInfos) }

        // A reconfiguration restores the gamma tables.
        if brightnessControl == .software, brightness < 1 {
            SoftwareDimming.apply(brightness, to: id)
        }
        refresh()
        finishInterruptedRevert()
    }

    /// Re-reads what can change without a reconfiguration notification: link mode, HDR, preset, brightness.
    /// Called when the menu opens.
    func refresh() {
        activePresetIndex = presets.isEmpty ? nil : DisplayPresets.activeIndex(of: id)
        let colors = ColorModes.list(for: id)
        colorModes = colors.modes
        currentColorIndex = colors.current
        hdrSupported = ColorModes.supportsHDR(id)
        hdrEnabled = ColorModes.isHDREnabled(id)
        restoreColorModeIfNeeded()
        updateBrightnessControl()
        refreshBrightness()
    }

    /// The display went away. Its color countdown keeps running: a link mode the display cannot show may drop it
    /// for a moment, and the manager hands this controller back if it returns.
    func retire() {
        probeTask?.cancel()
        probeTask = nil
        reloadTask?.cancel()
        reloadTask = nil
        SoftwareDimming.forget(id)
    }

    /// After a sleep, macOS may fall back to its default link mode a moment after the display wakes up.
    func didWake() {
        restoreAfterWakeUntil = ContinuousClock.now + .seconds(6)
    }

    // MARK: Brightness

    var isBrightnessAvailable: Bool {
        switch brightnessControl {
        case .displayServices, .ddc, .software: true
        case .detecting, .unavailable: false
        }
    }

    /// External displays macOS cannot dim itself: the keyboard brightness keys are ours to handle.
    var handlesBrightnessKeys: Bool {
        guard !isBuiltin else { return false }
        switch brightnessControl {
        case .ddc, .software: return true
        case .displayServices, .detecting, .unavailable: return false
        }
    }

    var usesDisplayServices: Bool { brightnessControl == .displayServices }

    /// Lowest level the slider and the keys reach.
    var minimumBrightness: Double {
        switch brightnessControl {
        // Below it, gamma dimming leaves too little of the picture.
        case .software: SoftwareDimming.minimum
        // The lowest step of the brightness keys: at 0, a built-in panel may switch its backlight off.
        case .displayServices: 1.0 / 16
        // A monitor's lowest backlight setting is still well lit.
        case .ddc, .detecting, .unavailable: 0
        }
    }

    func setBrightness(_ value: Double) {
        let value = min(1, max(minimumBrightness, value))
        brightness = value
        isBrightnessKnown = true
        lastBrightnessChange = ContinuousClock.now
        switch brightnessControl {
        case .displayServices:
            if !DisplayServicesBrightness.set(value, on: id) {
                Log.display.error("DisplayServices refused a brightness change on display \(self.id)")
            }
        case let .ddc(maximum, reportsLevel):
            ddc?.write(DDCPacket.brightness, value: UInt16((value * Double(maximum)).rounded())) { [weak self] in
                self?.onChannelFailure()
            }
            // Only write-only monitors need it: the others report their level.
            if !reportsLevel { UserDefaults.standard.set(value, forKey: rememberedBrightnessKey) }
        case .software:
            SoftwareDimming.apply(value, to: id)
        case .detecting, .unavailable:
            break
        }
    }

    /// Brightness also moves with the keyboard keys or the monitor's own buttons. A DDC read takes tens of
    /// milliseconds: it runs in the background, and only when asked.
    func refreshBrightness(readingDDC: Bool = true) {
        guard !isAdjustingBrightness else { return }
        switch brightnessControl {
        case .displayServices:
            if let level = DisplayServicesBrightness.level(of: id), level != brightness { brightness = level }
        case .ddc(maximum: _, reportsLevel: true):
            guard readingDDC, let channel = ddc else { return }
            Task {
                guard case let .value(current, maximum) = await channel.read(DDCPacket.brightness),
                      channel === ddc, case .ddc = brightnessControl, !isAdjustingBrightness else { return }
                brightnessControl = .ddc(maximum: maximum, reportsLevel: true)
                brightness = DDCPacket.level(current, of: maximum)
                isBrightnessKnown = true
            }
        case .ddc, .detecting, .software, .unavailable:
            break
        }
    }

    private var isAdjustingBrightness: Bool {
        lastBrightnessChange.map { ContinuousClock.now - $0 < .seconds(2) } ?? false
    }

    /// Called on every reconfiguration and channel scan. When the display is plugged in again, or after a sleep,
    /// macOS registers its DDC service a moment after the display itself: a channel can show up late, or be replaced.
    func attach(_ channel: DDCChannel?) {
        guard !isBuiltin, let channel, channel.entryID != ddc?.entryID else { return }
        ddc = channel
        probeTask?.cancel()
        probeTask = nil
        if case .ddc = brightnessControl {
            // Same monitor, new service: read its level again.
            probeDDC()
        } else {
            updateBrightnessControl()
        }
    }

    /// Picks the best way to drive the brightness: DisplayServices, then DDC, then gamma. Runs on every refresh:
    /// DisplayServices can come and go with the presets of XDR panels, and a monitor may answer DDC only a few
    /// seconds after it is plugged in or wakes up. Gamma dimming stays in place until DDC answers.
    private func updateBrightnessControl() {
        if let level = DisplayServicesBrightness.level(of: id) {
            guard brightnessControl != .displayServices else { return }
            probeTask?.cancel()
            probeTask = nil
            leaveSoftwareDimming()
            brightnessControl = .displayServices
            brightness = level
            isBrightnessKnown = true
            return
        }
        switch brightnessControl {
        case .detecting, .displayServices:
            // First pass, or DisplayServices let go (a reference preset).
            brightnessControl = SoftwareDimming.canDim(id) ? .software : .unavailable
            brightness = 1
            isBrightnessKnown = true
            probeDDC()
        case .software, .unavailable:
            probeDDC()
        case .ddc:
            break
        }
    }

    /// Reads the monitor's level in the background, and switches to DDC if it answers.
    private func probeDDC() {
        guard let channel = ddc, probeTask == nil else { return }
        probeTask = Task {
            let reading = await channel.read(DDCPacket.brightness)
            guard !Task.isCancelled else { return }
            probeTask = nil
            guard channel === ddc, brightnessControl != .displayServices else { return }
            switch reading {
            case let .value(current, maximum):
                leaveSoftwareDimming()
                brightnessControl = .ddc(maximum: maximum, reportsLevel: true)
                brightness = DDCPacket.level(current, of: maximum)
                isBrightnessKnown = true
            case .noData:
                // Write-only DDC: start from the last level we set.
                leaveSoftwareDimming()
                brightnessControl = .ddc(maximum: 100, reportsLevel: false)
                let remembered = UserDefaults.standard.object(forKey: rememberedBrightnessKey) as? Double
                brightness = remembered ?? 0.5
                isBrightnessKnown = remembered != nil
            case .noResponse:
                // Gamma dimming for now; asked again on the next refresh.
                break
            }
        }
    }

    /// Puts the gamma back before hardware takes over.
    private func leaveSoftwareDimming() {
        if brightnessControl == .software, brightness < 1 {
            SoftwareDimming.apply(1, to: id)
        }
    }

    private var rememberedBrightnessKey: String { "brightness.\(identity)" }

    // MARK: Resolution

    func applyResolution(at index: Int) {
        guard resolution.steps.indices.contains(index) else { return }
        guard index != resolution.currentIndex else {
            requestedResolutionIndex = nil
            return
        }
        let step = resolution.steps[index]
        guard modes.indices.contains(step.modeIndex) else { return }
        let mode = modes[step.modeIndex]
        requestedResolutionIndex = index
        // Reconfiguring blocks for a moment: let the slider settle on its notch first.
        Task {
            if !Displays.apply(mode, to: id) { requestedResolutionIndex = nil }
        }
    }

    func setRefreshRate(_ rate: Double) {
        guard let current = CGDisplayCopyDisplayMode(id).map(ModeInfo.init),
              let index = RefreshRates.modeIndex(in: modeInfos, for: current, rate: rate),
              modes.indices.contains(index) else {
            Log.display.error("No \(rate) Hz mode at the current size of display \(self.id)")
            return
        }
        Displays.apply(modes[index], to: id)
    }

    // MARK: Presets

    var activePreset: DisplayPreset? {
        presets.first { $0.index == activePresetIndex }
    }

    func selectPreset(_ preset: DisplayPreset) {
        guard preset.index != activePresetIndex else { return }
        guard DisplayPresets.activate(preset, on: id) else {
            Log.display.error("Could not activate preset \(preset.name, privacy: .public) on display \(self.id)")
            return
        }
        activePresetIndex = preset.index
        reloadSoon()
    }

    // MARK: Resolution override

    func installOverride() {
        guard let target = ResolutionOverride.Target(display: id, plan: resolution), !isInstallingOverride else { return }
        isInstallingOverride = true
        overrideError = nil
        Task {
            do {
                try await OverrideInstaller.install(target, displayName: name)
            } catch OverrideInstallError.cancelled {
                // The user dismissed the authorization dialog.
            } catch {
                Log.display.error("Override install: \(error.localizedDescription, privacy: .public)")
                overrideError = error.localizedDescription
            }
            isInstallingOverride = false
            reload()
        }
    }

    // MARK: Color mode and HDR

    var currentColorMode: ColorMode? {
        currentColorIndex.flatMap { colorModes.indices.contains($0) ? colorModes[$0] : nil }
    }

    /// Set when the active link mode degrades the picture and a better one is available.
    var colorWarning: (message: String, better: ColorMode)? {
        guard let current = currentColorMode, let message = current.warning,
              let better = ColorMode.recommended(among: selectableColorModes), better != current else { return nil }
        return (message, better)
    }

    /// With an HDR switch available, the picker only lists modes of the current dynamic range.
    var selectableColorModes: [ColorMode] {
        guard hdrSupported else { return colorModes }
        let current = currentColorMode
        return colorModes.filter { $0.isHDR == hdrEnabled || $0 == current }
    }

    /// Switches the link mode, then reverts automatically unless the user keeps it:
    /// a mode the display cannot show would otherwise leave it black.
    func selectColorMode(_ mode: ColorMode) {
        switch PendingColorChange.select(mode, current: currentColorMode, pending: pendingColorChange) {
        case .nothing:
            break
        case .revert:
            revertColorMode()
        case let .tryMode(revertingTo: previous):
            guard ColorModes.apply(mode, to: id) else {
                Log.display.error("Could not switch display \(self.id) to \(mode.label, privacy: .public)")
                return
            }
            startRevertCountdown(previous: previous, target: mode)
            reloadSoon()
        }
    }

    /// The kept mode is remembered for this display and the modes it offers now, and restored when it comes back
    /// on the same link.
    func keepColorMode() {
        guard let pending = pendingColorChange else { return }
        endColorCountdown()
        let preference = ColorPreference(mode: pending.target, offered: colorModes)
        UserDefaults.standard.set(preference.storage, forKey: colorPreferenceKey(hdr: pending.target.isHDR))
    }

    func revertColorMode() {
        guard let pending = pendingColorChange else { return }
        revertTask?.cancel()
        revertTask = nil
        guard ColorModes.apply(pending.previous, to: id) else {
            // The display is away (a link it cannot show may drop it): revert when it comes back.
            pendingColorChange?.secondsLeft = 0
            Log.display.error("Could not revert display \(self.id) to \(pending.previous.label, privacy: .public)")
            return
        }
        pendingColorChange = nil
        reloadSoon()
    }

    func setHDR(_ enabled: Bool) {
        // The switch changes the link mode anyway: a mode on trial is dropped, not kept.
        endColorCountdown()
        guard ColorModes.setHDR(enabled, for: id) else {
            Log.display.error("Could not turn HDR \(enabled ? "on" : "off", privacy: .public) on display \(self.id)")
            return
        }
        hdrEnabled = enabled
        reloadSoon()
    }

    /// One preference per dynamic range.
    private func colorPreferenceKey(hdr: Bool) -> String {
        "colorMode.\(identity).\(hdr ? "hdr" : "sdr")"
    }

    /// Applies the remembered link mode once per context (the display is attached, switches dynamic range, or runs
    /// at another resolution) and once in the seconds after a wake. Never while a change waits for confirmation.
    private func restoreColorModeIfNeeded() {
        let context = RestoreContext(offered: colorModes, isHDR: currentColorMode?.isHDR)
        let isNewContext = context != restoreContext
        restoreContext = context
        let isAfterWake = restoreAfterWakeUntil.map { ContinuousClock.now < $0 } ?? false
        guard isNewContext || isAfterWake, pendingColorChange == nil, let current = currentColorMode,
              let preference = ColorPreference(storage: UserDefaults.standard.object(forKey: colorPreferenceKey(hdr: current.isHDR))),
              let mode = preference.restorable(current: current, offered: colorModes) else { return }
        restoreAfterWakeUntil = nil
        if ColorModes.apply(mode, to: id) {
            reloadSoon()
        } else {
            Log.display.error("Could not restore \(mode.label, privacy: .public) on display \(self.id)")
        }
    }

    /// A revert that could not reach the display while it was away.
    private func finishInterruptedRevert() {
        guard let pending = pendingColorChange, pending.secondsLeft == 0, revertTask == nil else { return }
        if colorModes.contains(pending.previous) {
            revertColorMode()
        } else {
            endColorCountdown()
        }
    }

    private func endColorCountdown() {
        revertTask?.cancel()
        revertTask = nil
        pendingColorChange = nil
    }

    private func startRevertCountdown(previous: ColorMode, target: ColorMode) {
        revertTask?.cancel()
        pendingColorChange = PendingColorChange(previous: previous, target: target, secondsLeft: Self.colorRevertDelay)
        revertTask = Task {
            while let pending = pendingColorChange, pending.secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                pendingColorChange?.secondsLeft -= 1
            }
            if !Task.isCancelled { revertColorMode() }
        }
    }

    /// Link mode changes settle asynchronously and do not always post a screen-parameters notification.
    private func reloadSoon() {
        reloadTask?.cancel()
        reloadTask = Task {
            for delay in [600, 1500] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                reload()
            }
        }
    }
}
