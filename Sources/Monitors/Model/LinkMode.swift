import CoreGraphics
import Foundation
import Observation
import os

typealias PendingColorChange = PendingChange<ColorMode>

extension ColorMode: TrialMode {}

/// What the link mode logic needs from the system for one display, so that tests can stand in for it.
@MainActor
protocol LinkModeHardware {
    func linkModes() -> (modes: [ColorMode], current: Int?)
    func apply(_ mode: ColorMode) -> Bool
    func supportsHDR() -> Bool
    func isHDREnabled() -> Bool
    func setHDR(_ enabled: Bool) -> Bool
}

/// SkyLight, for one display. Changes only reach the display the controller was made for: once a display is gone,
/// macOS may hand its ID to another one, while the countdown of the first goes on.
struct SystemLinkModes: LinkModeHardware {
    let display: CGDirectDisplayID
    let identity: String

    private var isSameDisplay: Bool { Displays.identity(of: display) == identity }

    func linkModes() -> (modes: [ColorMode], current: Int?) { ColorModes.list(for: display) }
    func apply(_ mode: ColorMode) -> Bool { isSameDisplay && ColorModes.apply(mode, to: display) }
    func supportsHDR() -> Bool { ColorModes.supportsHDR(display) }
    func isHDREnabled() -> Bool { ColorModes.isHDREnabled(display) }
    func setHDR(_ enabled: Bool) -> Bool { isSameDisplay && ColorModes.setHDR(enabled, for: display) }
}

/// The link mode and HDR of one display. A new mode reverts on its own unless the user keeps it: a mode the
/// display cannot show would otherwise leave it black. A kept mode is restored when the display comes back on
/// the same link.
@MainActor
@Observable
final class LinkModeController {
    private(set) var modes: [ColorMode] = []
    private(set) var currentIndex: Int?
    private(set) var hdrSupported = false
    private(set) var hdrEnabled = false

    @ObservationIgnored private let hardware: any LinkModeHardware
    @ObservationIgnored private let defaults: any SettingsStore
    @ObservationIgnored private let identity: String
    @ObservationIgnored private let trial: Trial<ColorMode>
    /// What the remembered mode depends on, as last seen: a change is a chance to restore it.
    @ObservationIgnored private var lastContext: RestoreContext?

    private struct RestoreContext: Equatable {
        var offered: Set<ColorMode>
        var isHDR: Bool?
    }

    /// `pending` is a change the controller of the same display was waiting on, under another display ID.
    init(
        hardware: any LinkModeHardware, defaults: any SettingsStore, identity: String,
        clock: any Clock<Duration> = ContinuousClock(), inheriting pending: PendingColorChange? = nil
    ) {
        self.hardware = hardware
        self.defaults = defaults
        self.identity = identity
        self.trial = Trial(
            kind: "color", identity: identity, store: defaults, clock: clock, inheriting: pending,
            apply: { mode, completion in completion(hardware.apply(mode)) },
            applyNow: { hardware.apply($0) }
        )
    }

    /// Asks the display to read itself again: a link change settles asynchronously.
    var onChange: () -> Void {
        get { trial.onChange }
        set { trial.onChange = newValue }
    }

    /// The change waiting for Keep or Revert.
    var pending: PendingColorChange? { trial.pending }

    var currentMode: ColorMode? {
        currentIndex.flatMap { modes.indices.contains($0) ? modes[$0] : nil }
    }

    /// With an HDR switch available, the picker only lists modes of the current dynamic range.
    var selectableModes: [ColorMode] {
        guard hdrSupported else { return modes }
        let current = currentMode
        return modes.filter { $0.isHDR == hdrEnabled || $0 == current }
    }

    /// Set when the active mode degrades the picture and a better one is available.
    var warning: (message: String, better: ColorMode)? {
        guard let current = currentMode, let message = current.warning,
              let better = ColorMode.recommended(among: selectableModes), better != current else { return nil }
        return (message, better)
    }

    /// Reads the link again. Never changes it: the menu calls this each time it opens.
    func read() {
        let link = hardware.linkModes()
        modes = link.modes
        currentIndex = link.current
        hdrSupported = hardware.supportsHDR()
        hdrEnabled = hardware.isHDREnabled()
    }

    /// After a reconfiguration or a wake: restores the remembered mode, and finishes a revert the display was
    /// away for.
    func reconcile(afterWake: Bool) {
        restoreIfNeeded(afterWake: afterWake)
        // Back on another link, which does not offer the way back, whatever macOS chose is better than nothing.
        trial.finish { modes.contains($0.previous) }
    }

    /// Switches the mode, then reverts unless the user keeps it. `completion` tells whether the display took it.
    func select(_ mode: ColorMode, completion: @escaping (Bool) -> Void = { _ in }) {
        trial.select(mode, current: currentMode, completion: completion)
    }

    /// The kept mode is remembered for this display and the modes it offers now.
    func keep() {
        guard let kept = trial.keep() else { return }
        let preference = ColorPreference(mode: kept, offered: modes)
        defaults.set(preference.storage, forKey: preferenceKey(hdr: kept.isHDR))
    }

    func revert() {
        trial.revert()
    }

    func revertBeforeQuitting() {
        trial.revertBeforeQuitting()
    }

    /// Returns false when the display refused; a mode on trial then stays on trial.
    func setHDR(_ enabled: Bool) -> Bool {
        guard hardware.setHDR(enabled) else {
            Log.display.error(
                "Could not turn HDR \(enabled ? "on" : "off", privacy: .public) on display \(self.identity, privacy: .private(mask: .hash))")
            return false
        }
        // The switch changes the link mode anyway: a mode on trial is dropped, not kept.
        trial.end()
        hdrEnabled = enabled
        onChange()
        return true
    }

    /// Stops the countdown and hands over the change it was waiting on, to the controller of the same display
    /// under a new ID.
    func handOver() -> PendingColorChange? {
        trial.handOver()
    }

    /// Applies the remembered mode once per context (the display is attached, switches dynamic range, or runs at
    /// another resolution) and on each look after a wake, as long as macOS keeps falling back. Never while a change
    /// waits for confirmation.
    private func restoreIfNeeded(afterWake: Bool) {
        let context = RestoreContext(offered: Set(modes), isHDR: currentMode?.isHDR)
        let isNewContext = context != lastContext
        lastContext = context
        guard isNewContext || afterWake, pending == nil, let current = currentMode,
              let preference = ColorPreference(storage: defaults.object(forKey: preferenceKey(hdr: current.isHDR))),
              let mode = preference.restorable(current: current, offered: modes) else { return }
        if hardware.apply(mode) {
            onChange()
        } else {
            Log.display.error(
                "Could not restore \(mode.label, privacy: .public) on display \(self.identity, privacy: .private(mask: .hash))")
        }
    }

    /// One preference per dynamic range.
    private func preferenceKey(hdr: Bool) -> String {
        "colorMode.\(identity).\(hdr ? "hdr" : "sdr")"
    }
}
