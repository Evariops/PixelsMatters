import CoreGraphics
import Foundation
import Observation
import os

/// State and actions for one display. Brightness and the link mode have controllers of their own.
@MainActor
@Observable
package final class DisplayController: Identifiable {
    package let id: CGDirectDisplayID
    /// Key of what is remembered for this display; also tells it from another display macOS gives the same ID.
    package let identity: String
    package let isBuiltin: Bool
    /// From the display's EDID. The serial is often 0.
    let vendorID: UInt32
    let productID: UInt32
    let serialNumber: UInt32
    /// In millimeters; zero when the display does not report it.
    let physicalSize: CGSize
    let brightness: BrightnessController
    let link: LinkModeController

    package private(set) var name: String
    package private(set) var isMain = false
    /// Shows another display's picture, in a mirror set: only its brightness is its own.
    package private(set) var isMirror = false
    private(set) var origin: CGPoint = .zero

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

    /// What the last action could not do, until the next one or until the menu opens again.
    private(set) var actionError: String?

    @ObservationIgnored private var presetsLoaded = false
    @ObservationIgnored private var modes: [CGDisplayMode] = []
    @ObservationIgnored private var modeInfos: [ModeInfo] = []
    /// The rate the resolution notches aim for: the user's, kept when a dense mode only runs at a lower one.
    @ObservationIgnored private var preferredRefreshRate: Double?
    /// The mode the slider applied last: while the display runs it, its lower rate is not the user's choice.
    @ObservationIgnored private var sliderModeID: Int32?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    init(
        id: CGDirectDisplayID, identity: String, ddc: (any DDCLink)?, inheriting pending: PendingColorChange? = nil,
        defaults: any SettingsStore = UserDefaults.standard, onChannelFailure: @escaping () -> Void
    ) {
        let isBuiltin = CGDisplayIsBuiltin(id) != 0
        self.id = id
        self.identity = identity
        self.isBuiltin = isBuiltin
        self.vendorID = CGDisplayVendorNumber(id)
        self.productID = CGDisplayModelNumber(id)
        self.serialNumber = CGDisplaySerialNumber(id)
        self.physicalSize = CGDisplayScreenSize(id)
        self.name = Displays.name(of: id)
        self.brightness = BrightnessController(
            isBuiltin: isBuiltin, hardware: SystemBrightness(display: id), channel: ddc,
            memory: BrightnessMemory(defaults: defaults, identity: identity), onChannelFailure: onChannelFailure
        )
        self.link = LinkModeController(
            hardware: SystemLinkModes(display: id, identity: identity), defaults: defaults, identity: identity, inheriting: pending
        )
        link.onChange = { [weak self] in self?.reloadSoon() }
        reload()
    }

    // MARK: Refresh

    /// Re-reads what a reconfiguration can change (modes, arrangement, override), then everything `refresh` reads,
    /// and puts the link mode back where it belongs. After a wake, the remembered link mode is applied again each
    /// time macOS fell back to another one.
    func reload(afterWake: Bool = false) {
        name = Displays.name(of: id)
        isMain = CGDisplayIsMain(id) != 0
        isMirror = Displays.isMirroring(id)
        origin = CGDisplayBounds(id).origin

        modes = Displays.modes(of: id)
        modeInfos = modes.map(ModeInfo.init)
        let current = CGDisplayCopyDisplayMode(id).map(ModeInfo.init)
        if let current, current.id != sliderModeID {
            preferredRefreshRate = current.refreshRate
        }
        resolution = ResolutionPlanner.plan(modes: modeInfos, current: current, preferredRefresh: preferredRefreshRate)
        requestedResolutionIndex = nil
        refreshRates = current.map { RefreshRates.available(in: modeInfos, for: $0) } ?? []
        currentRefreshRate = current.map { RefreshRates.rounded($0.refreshRate) }

        if !presetsLoaded {
            presets = DisplayPresets.list(for: id)
            presetsLoaded = true
            brightness.hasPresets = !presets.isEmpty
        }
        overrideStatus = ResolutionOverride.Target(display: id, plan: resolution)
            .map { ResolutionOverride.status(of: $0, modes: modeInfos) }

        brightness.reapplyDimming()
        refresh()
        // A mirror's link follows its primary's.
        if !isMirror { link.reconcile(afterWake: afterWake) }
    }

    /// Re-reads what can change without a reconfiguration notification: link mode, HDR, preset, brightness.
    /// Called when the menu opens; never changes the link mode.
    func refresh() {
        activePresetIndex = presets.isEmpty ? nil : DisplayPresets.activeIndex(of: id)
        link.read()
        brightness.update()
        brightness.refresh()
    }

    /// The display went away. Its color countdown keeps running: a link mode the display cannot show may drop it
    /// for a moment, and the manager hands the change on when it returns.
    func retire() {
        reloadTask?.cancel()
        reloadTask = nil
        brightness.retire()
    }

    func dismissError() {
        actionError = nil
    }

    func fail(_ message: String.LocalizationValue) {
        actionError = String(localized: message)
    }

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
        actionError = nil
        requestedResolutionIndex = index
        sliderModeID = modeInfos[step.modeIndex].id
        Task {
            guard await Displays.apply(mode, to: id) else {
                requestedResolutionIndex = nil
                fail("Could not switch to \(String(step.width)) × \(String(step.height))")
                return
            }
        }
    }

    func setRefreshRate(_ rate: Double) {
        actionError = nil
        guard let current = CGDisplayCopyDisplayMode(id).map(ModeInfo.init),
              let index = RefreshRates.modeIndex(in: modeInfos, for: current, rate: rate),
              modes.indices.contains(index) else {
            Log.display.error("No \(rate) Hz mode at the current size of display \(self.id)")
            fail("No \(RefreshRates.label(rate)) mode at this resolution")
            return
        }
        // A rate picked by hand is the one the resolution notches aim for from now on.
        sliderModeID = nil
        let mode = modes[index]
        Task {
            if await !Displays.apply(mode, to: id) { fail("Could not switch to \(RefreshRates.label(rate))") }
        }
    }

    // MARK: Presets

    var activePreset: DisplayPreset? {
        presets.first { $0.index == activePresetIndex }
    }

    func selectPreset(_ preset: DisplayPreset) {
        guard preset.index != activePresetIndex else { return }
        actionError = nil
        guard DisplayPresets.activate(preset, on: id) else {
            Log.display.error("Could not activate preset \(preset.name, privacy: .public) on display \(self.id)")
            fail("Could not switch to “\(preset.name)”")
            return
        }
        activePresetIndex = preset.index
        reloadSoon()
    }

    // MARK: Color mode and HDR

    func selectColorMode(_ mode: ColorMode) {
        actionError = nil
        if !link.select(mode) { fail("Could not switch to \(mode.label)") }
    }

    func setHDR(_ enabled: Bool) {
        actionError = nil
        if !link.setHDR(enabled) { fail(enabled ? "Could not turn HDR on" : "Could not turn HDR off") }
    }

    // MARK: Resolution override

    func installOverride() {
        guard let target = ResolutionOverride.Target(display: id, plan: resolution), !isInstallingOverride else { return }
        isInstallingOverride = true
        overrideError = nil
        // Every display of this model reads the same file: the sizes they run now stay in it.
        let inUse = Displays.controllableIDs()
            .filter { CGDisplayVendorNumber($0) == target.vendor && CGDisplayModelNumber($0) == target.product }
            .compactMap { CGDisplayCopyDisplayMode($0).map { PixelSize(width: $0.pixelWidth, height: $0.pixelHeight) } }
        Task {
            do {
                try await OverrideInstaller.install(target, displayName: name, keeping: inUse)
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

    /// Link mode and preset changes settle asynchronously and do not always post a screen-parameters notification.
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
