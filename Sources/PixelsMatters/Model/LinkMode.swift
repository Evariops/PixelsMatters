import CoreGraphics
import Foundation
import Observation
import os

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
    static let revertDelay = 15
    /// After a revert that could not reach the display, how often and how many times to try again.
    static let retryInterval = 2
    static let retryAttempts = 30

    private(set) var modes: [ColorMode] = []
    private(set) var currentIndex: Int?
    private(set) var hdrSupported = false
    private(set) var hdrEnabled = false
    private(set) var pending: PendingColorChange?

    /// Asks the display to read itself again: a link change settles asynchronously.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let hardware: any LinkModeHardware
    @ObservationIgnored private let defaults: any SettingsStore
    @ObservationIgnored private let identity: String
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var timer: Task<Void, Never>?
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
        self.clock = clock
        if let pending {
            if pending.secondsLeft > 0 {
                startCountdown(previous: pending.previous, target: pending.target, seconds: pending.secondsLeft)
            } else {
                // Its revert could not reach the display: `reconcile` finishes it.
                self.pending = pending
            }
        }
    }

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
        finishInterruptedRevert()
    }

    /// Switches the mode, then reverts unless the user keeps it. Returns false when the display refused the mode.
    func select(_ mode: ColorMode) -> Bool {
        switch PendingColorChange.select(mode, current: currentMode, pending: pending) {
        case .nothing:
            return true
        case .revert:
            revert()
            return true
        case let .tryMode(revertingTo: previous):
            guard hardware.apply(mode) else {
                Log.display.error("Could not switch display \(self.identity, privacy: .public) to \(mode.label, privacy: .public)")
                return false
            }
            startCountdown(previous: previous, target: mode)
            onChange()
            return true
        }
    }

    /// The kept mode is remembered for this display and the modes it offers now.
    func keep() {
        guard let pending else { return }
        endCountdown()
        let preference = ColorPreference(mode: pending.target, offered: modes)
        defaults.set(preference.storage, forKey: preferenceKey(hdr: pending.target.isHDR))
    }

    func revert() {
        guard let pending else { return }
        timer?.cancel()
        timer = nil
        if hardware.apply(pending.previous) {
            self.pending = nil
            onChange()
            return
        }
        // The display is away (a link it cannot show may drop it): try again while it comes back.
        Log.display.error("Could not revert display \(self.identity, privacy: .public) to \(pending.previous.label, privacy: .public)")
        self.pending?.secondsLeft = 0
        timer = Task { [clock] in
            for _ in 0..<Self.retryAttempts {
                do { try await clock.sleep(for: .seconds(Self.retryInterval)) } catch { return }
                guard !Task.isCancelled, let pending = self.pending else { return }
                if hardware.apply(pending.previous) {
                    self.pending = nil
                    onChange()
                    return
                }
            }
            // Away for a minute: unplugged rather than dropped. There is nothing left to revert.
            self.pending = nil
        }
    }

    /// Returns false when the display refused; a mode on trial then stays on trial.
    func setHDR(_ enabled: Bool) -> Bool {
        guard hardware.setHDR(enabled) else {
            Log.display.error("Could not turn HDR \(enabled ? "on" : "off", privacy: .public) on display \(self.identity, privacy: .public)")
            return false
        }
        // The switch changes the link mode anyway: a mode on trial is dropped, not kept.
        endCountdown()
        hdrEnabled = enabled
        onChange()
        return true
    }

    /// Stops the countdown and hands over the change it was waiting on, to the controller of the same display
    /// under a new ID.
    func handOver() -> PendingColorChange? {
        let handed = pending
        endCountdown()
        return handed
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
            Log.display.error("Could not restore \(mode.label, privacy: .public) on display \(self.identity, privacy: .public)")
        }
    }

    private func finishInterruptedRevert() {
        guard let pending, pending.secondsLeft == 0 else { return }
        if modes.contains(pending.previous) {
            revert()
        } else {
            // Back on another link, which does not offer the way back: whatever macOS chose is better than nothing.
            endCountdown()
        }
    }

    private func endCountdown() {
        timer?.cancel()
        timer = nil
        pending = nil
    }

    private func startCountdown(previous: ColorMode, target: ColorMode, seconds: Int = revertDelay) {
        timer?.cancel()
        pending = PendingColorChange(previous: previous, target: target, secondsLeft: seconds)
        timer = Task { [clock] in
            while let pending = self.pending, pending.secondsLeft > 0 {
                do { try await clock.sleep(for: .seconds(1)) } catch { return }
                if Task.isCancelled { return }
                self.pending?.secondsLeft -= 1
            }
            if !Task.isCancelled { revert() }
        }
    }

    /// One preference per dynamic range.
    private func preferenceKey(hdr: Bool) -> String {
        "colorMode.\(identity).\(hdr ? "hdr" : "sdr")"
    }
}
