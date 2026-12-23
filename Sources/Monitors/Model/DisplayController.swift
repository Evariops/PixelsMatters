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
    /// The resolution or refresh rate waiting for Keep or Revert.
    let modeTrial: Trial<ModeInfo>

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
    /// The file is being written, or taken away.
    private(set) var isInstallingOverride = false
    private(set) var overrideError: String?

    private(set) var refreshRates: [Double] = []
    private(set) var currentRefreshRate: Double?

    /// Reference modes of XDR panels; empty elsewhere. The list is read once, the active one on each refresh.
    private(set) var presets: [DisplayPreset] = []
    private(set) var activePresetIndex: Int?

    /// What the last action could not do, until the next one or until the menu opens again.
    private(set) var actionError: String?

    @ObservationIgnored private let system: any DisplaySystem
    @ObservationIgnored private var presetsLoaded = false
    @ObservationIgnored private var modes: [ModeInfo] = []
    /// The rate the resolution notches aim for: the user's, kept when a dense mode only runs at a lower one.
    @ObservationIgnored private var preferredRefreshRate: Double?
    /// The mode the slider applied last: while the display runs it, its lower rate is not the user's choice.
    @ObservationIgnored private var sliderModeID: Int32?
    /// The two above, before the mode on trial.
    @ObservationIgnored private var beforeTrial: (sliderModeID: Int32?, preferredRefreshRate: Double?)?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    /// Changes the controller of the same display was waiting on, under another display ID.
    struct Inheritance {
        var color: PendingColorChange?
        var mode: PendingChange<ModeInfo>?
    }

    init(
        id: CGDirectDisplayID, identity: String, system: any DisplaySystem, ddc: (any DDCLink)?,
        inheriting inherited: Inheritance = Inheritance(), defaults: any SettingsStore = UserDefaults.standard,
        clock: any Clock<Duration> = ContinuousClock(), onChannelFailure: @escaping () -> Void
    ) {
        let facts = system.facts(of: id)
        self.id = id
        self.identity = identity
        self.system = system
        self.isBuiltin = facts.isBuiltin
        self.vendorID = facts.vendorID
        self.productID = facts.productID
        self.serialNumber = facts.serialNumber
        self.physicalSize = facts.physicalSize
        self.name = system.state(of: id).name
        self.brightness = BrightnessController(
            isBuiltin: facts.isBuiltin, hardware: system.brightness(of: id), channel: ddc,
            memory: BrightnessMemory(defaults: defaults, identity: identity), clock: clock, onChannelFailure: onChannelFailure
        )
        self.link = LinkModeController(
            hardware: system.linkModes(of: id, identity: identity), defaults: defaults, identity: identity, clock: clock,
            inheriting: inherited.color
        )
        self.modeTrial = Trial(
            kind: "mode", identity: identity, store: defaults, clock: clock, inheriting: inherited.mode,
            apply: { mode, completion in
                let switching = system.apply(mode, to: id, identity: identity)
                Task { completion(await switching.value) }
            },
            applyNow: { system.applyNow($0, to: id, identity: identity) },
            // Nil when the display is away: the mode it left in is the one it comes back in.
            isShowing: { mode in system.currentMode(of: id).map { $0.isSame(as: mode) } ?? true }
        )
        link.onChange = { [weak self] in self?.reloadSoon() }
        modeTrial.onChange = { [weak self] in self?.modeTrialMoved() }
        reload()
    }

    /// A change waits for Keep or Revert, or for the display to come back.
    package var hasPendingChange: Bool { link.pending != nil || modeTrial.pending != nil }

    /// Also while a mode is being applied, which is when a display that can't show it goes away.
    var isOnTrial: Bool { link.pending != nil || modeTrial.isActive }

    // MARK: Refresh

    /// Re-reads what a reconfiguration can change (modes, arrangement, override), then everything `refresh` reads,
    /// and puts the link mode back where it belongs. After a wake, the remembered link mode is applied again each
    /// time macOS fell back to another one.
    func reload(afterWake: Bool = false) {
        let state = system.state(of: id)
        name = state.name
        isMain = state.isMain
        isMirror = state.isMirror
        origin = state.origin

        modes = state.modes
        let current = state.current
        if let current, current.id != sliderModeID {
            preferredRefreshRate = current.refreshRate
        }
        resolution = ResolutionPlanner.plan(modes: modes, current: current, preferredRefresh: preferredRefreshRate)
        requestedResolutionIndex = nil
        refreshRates = current.map { RefreshRates.available(in: modes, for: $0) } ?? []
        currentRefreshRate = current.map { RefreshRates.rounded($0.refreshRate) }

        if !presetsLoaded {
            presets = system.presets(of: id)
            presetsLoaded = true
            brightness.hasPresets = !presets.isEmpty
        }
        overrideStatus = overrideTarget.map { system.overrideStatus(of: $0, modes: modes) }

        brightness.reapplyDimming()
        refresh()
        // A mirror's mode and link follow its primary's.
        guard !isMirror else { return }
        // Still in the mode on trial, with the way back on offer: anything else was chosen since, by the user or macOS.
        modeTrial.finish { pending in
            current?.isSame(as: pending.target) == true && pending.previous.index(in: modes) != nil
        }
        link.reconcile(afterWake: afterWake)
    }

    /// Re-reads what can change without a reconfiguration notification: link mode, HDR, preset, brightness.
    /// Called when the menu opens; never changes the link mode.
    func refresh() {
        activePresetIndex = presets.isEmpty ? nil : system.activePreset(of: id)
        link.read()
        brightness.update()
        brightness.refresh()
    }

    /// The display went away. Its countdowns keep running: a mode the display cannot show may drop it for a moment,
    /// and the manager hands the change on when it returns.
    func retire() {
        reloadTask?.cancel()
        reloadTask = nil
        brightness.retire()
    }

    /// The changes it was waiting on, for the controller of the same display under a new ID.
    func handOver() -> Inheritance {
        Inheritance(color: link.handOver(), mode: modeTrial.handOver())
    }

    /// Leaves the display as it was: nothing would revert a mode on trial once the app is gone, nor undim its picture.
    func prepareToQuit() {
        // The link modes depend on the resolution: in the reverse order of `reload`.
        link.revertBeforeQuitting()
        modeTrial.revertBeforeQuitting()
        brightness.restorePicture()
    }

    func dismissError() {
        actionError = nil
    }

    func fail(_ message: String.LocalizationValue) {
        actionError = String(localized: message)
    }

    // MARK: Resolution

    /// Tries the notch: it reverts on its own unless the user keeps it.
    func applyResolution(at index: Int) {
        guard resolution.steps.indices.contains(index), index != requestedResolutionIndex ?? resolution.currentIndex else { return }
        let step = resolution.steps[index]
        guard modes.indices.contains(step.modeIndex) else { return }
        let mode = modes[step.modeIndex]
        requestedResolutionIndex = index
        tryMode(mode, sliderModeID: mode.id) { [weak self] in
            self?.requestedResolutionIndex = nil
            self?.fail("Could not switch to \(String(step.width)) × \(String(step.height))")
        }
    }

    func setRefreshRate(_ rate: Double) {
        actionError = nil
        guard let current = system.currentMode(of: id),
              let index = RefreshRates.modeIndex(in: modes, for: current, rate: rate) else {
            Log.display.error("No \(rate) Hz mode at the current size of display \(self.id)")
            fail("No \(RefreshRates.label(rate)) mode at this resolution")
            return
        }
        // A rate picked by hand is the one the resolution notches aim for from now on.
        tryMode(modes[index], sliderModeID: nil) { [weak self] in
            self?.fail("Could not switch to \(RefreshRates.label(rate))")
        }
    }

    func keepMode() {
        modeTrial.keep()
        beforeTrial = nil
    }

    func revertMode() {
        actionError = nil
        modeTrial.revert()
    }

    private func tryMode(_ mode: ModeInfo, sliderModeID: Int32?, failed: @escaping () -> Void) {
        actionError = nil
        if !modeTrial.isActive { beforeTrial = (self.sliderModeID, preferredRefreshRate) }
        let previousID = self.sliderModeID
        self.sliderModeID = sliderModeID
        // As the list describes it, to compare with what the user picks from the list.
        let current = system.currentMode(of: id).map { current in current.index(in: modes).map { modes[$0] } ?? current }
        modeTrial.select(mode, current: current) { [weak self] applied in
            guard !applied else { return }
            self?.sliderModeID = previousID
            failed()
        }
    }

    /// The display switched to the mode on trial, or went back to the one before, which was the user's: so are the
    /// rate the notches aim for and the notch it came from.
    private func modeTrialMoved() {
        if modeTrial.pending == nil, let beforeTrial {
            sliderModeID = beforeTrial.sliderModeID
            preferredRefreshRate = beforeTrial.preferredRefreshRate
            self.beforeTrial = nil
        }
        reloadSoon()
    }

    // MARK: Presets

    var activePreset: DisplayPreset? {
        presets.first { $0.index == activePresetIndex }
    }

    func selectPreset(_ preset: DisplayPreset) {
        guard preset.index != activePresetIndex else { return }
        actionError = nil
        guard system.activate(preset, on: id) else {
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
        link.select(mode) { [weak self] applied in
            if !applied { self?.fail("Could not switch to \(mode.label)") }
        }
    }

    func setHDR(_ enabled: Bool) {
        actionError = nil
        if !link.setHDR(enabled) { fail(enabled ? "Could not turn HDR on" : "Could not turn HDR off") }
    }

    // MARK: Resolution override

    private var overrideTarget: ResolutionOverride.Target? {
        ResolutionOverride.Target(vendor: vendorID, product: productID, plan: resolution)
    }

    func installOverride() {
        // Every display of this model reads the same file: the sizes they run now stay in it.
        let inUse = system.displayIDs()
            .filter { id in
                let facts = system.facts(of: id)
                return facts.vendorID == vendorID && facts.productID == productID
            }
            .compactMap { system.currentMode(of: $0).map { PixelSize(width: $0.pixelWidth, height: $0.pixelHeight) } }
        changeOverride { [system, name] target in
            try await system.installOverride(target, displayName: name, keeping: inUse)
        }
    }

    /// Only ours: another app's list is its own to remove.
    func removeOverride() {
        guard overrideStatus?.isOurs == true else { return }
        changeOverride { [system, name] target in
            try await system.removeOverride(target, displayName: name)
        }
    }

    private func changeOverride(_ change: @escaping (ResolutionOverride.Target) async throws -> Void) {
        guard let target = overrideTarget, !isInstallingOverride else { return }
        isInstallingOverride = true
        overrideError = nil
        Task {
            do {
                try await change(target)
            } catch OverrideInstallError.cancelled {
                // The user dismissed the authorization dialog.
            } catch {
                Log.display.error("Resolution override: \(error.localizedDescription, privacy: .public)")
                overrideError = error.localizedDescription
            }
            isInstallingOverride = false
            reload()
        }
    }

    /// Mode, link mode and preset changes settle asynchronously and do not always post a screen-parameters
    /// notification.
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
