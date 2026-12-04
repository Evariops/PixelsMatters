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

/// State and actions for one display.
@MainActor
@Observable
final class DisplayController: Identifiable {
    let id: CGDirectDisplayID
    let isBuiltin: Bool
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

    @ObservationIgnored private(set) var ddc: DDCChannel?
    /// Key of what is remembered for this display.
    private let identity: String
    /// Called when DDC writes fail: macOS may have replaced the service without a reconfiguration.
    private let onChannelFailure: () -> Void
    @ObservationIgnored private var modes: [CGDisplayMode] = []
    @ObservationIgnored private var modeInfos: [ModeInfo] = []
    @ObservationIgnored private var lastBrightnessChange: ContinuousClock.Instant?
    @ObservationIgnored private var probeTask: Task<Void, Never>?

    init(id: CGDirectDisplayID, ddc: DDCChannel?, onChannelFailure: @escaping () -> Void) {
        let isBuiltin = CGDisplayIsBuiltin(id) != 0
        self.id = id
        self.isBuiltin = isBuiltin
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

        // Only changes on install and when the display is attached again, both of which reload.
        overrideStatus = ResolutionOverride.Target(display: id, plan: resolution)
            .map { ResolutionOverride.status(of: $0, display: id) }

        // A reconfiguration restores the gamma tables.
        if brightnessControl == .software, brightness < 1 {
            SoftwareDimming.apply(brightness, to: id)
        }
        refresh()
    }

    /// Re-reads what can change without a reconfiguration notification: the brightness.
    /// Called when the menu opens.
    func refresh() {
        updateBrightnessControl()
        refreshBrightness()
    }

    /// The display went away.
    func retire() {
        probeTask?.cancel()
        probeTask = nil
        SoftwareDimming.forget(id)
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
}
