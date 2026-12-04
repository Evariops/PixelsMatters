import AppKit
import CoreGraphics
import Observation

/// Tracks connected displays and keeps one controller per display.
@MainActor
@Observable
final class DisplayManager {
    private(set) var displays: [DisplayController] = []
    /// An external display could use the brightness keys, but the Accessibility permission is missing.
    private(set) var needsKeysPermission = false

    /// A color change waits for Keep or Revert.
    var hasPendingColorChange: Bool {
        displays.contains { $0.pendingColorChange != nil }
    }

    /// Displays that went away during a color change. Their countdown still runs, and they are reused if the
    /// display comes back: a link mode it cannot show may drop it for a moment.
    @ObservationIgnored private var parked: [DisplayController] = []
    /// DDC channels by framebuffer registry path, from the last scan.
    @ObservationIgnored private var channels: [String: DDCChannel] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var lastFailureScan: ContinuousClock.Instant?
    @ObservationIgnored private var followUp: Task<Void, Never>?
    @ObservationIgnored private var keys: BrightnessKeys?
    @ObservationIgnored private var permissionPoll: Task<Void, Never>?

    init() {
        keys = BrightnessKeys { [weak self] up, fine in
            self?.handleBrightnessKey(up: up, fine: fine) ?? false
        }
        reload()
        // The manager lives as long as the app: its observers are never removed.
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        _ = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // Undo software dimming.
            CGDisplayRestoreColorSyncSettings()
        }
        // After a sleep, macOS may replace the DDC services and reset link modes without a reconfiguration.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            _ = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            }
        }
    }

    func reload() {
        let ids = Displays.activeIDs()
        let previousIDs = Set(displays.map(\.id))
        let known = displays + parked

        displays = ids.map { id in
            let channel = channel(for: id)
            if let existing = known.first(where: { $0.id == id }) {
                existing.attach(channel)
                existing.reload()
                return existing
            }
            return DisplayController(id: id, ddc: channel) { [weak self] in self?.channelFailed() }
        }
        // Left to right, as arranged in System Settings.
        .sorted { ($0.origin.x, $0.origin.y) < ($1.origin.x, $1.origin.y) }

        let gone = known.filter { !ids.contains($0.id) }
        gone.forEach { $0.retire() }
        parked = gone.filter { $0.pendingColorChange != nil }

        updateKeys()
        scanChannels()
        if Set(ids) != previousIDs { followUpSoon() }
    }

    /// Called when the menu opens: values may have changed from the keyboard or the monitor's buttons,
    /// and a sleep may have replaced the DDC services.
    func refresh() {
        for display in displays { display.refresh() }
        updateKeys()
        scanChannels()
    }

    /// While the menu is open, follows the brightness keys macOS handles itself (built-in panel, Apple displays).
    func followSystemBrightness() {
        for display in displays where display.usesDisplayServices {
            display.refreshBrightness(readingDDC: false)
        }
    }

    func makeMain(_ display: DisplayController) {
        Displays.makeMain(display.id)
        reload()
    }

    private func didWake() {
        for display in displays { display.didWake() }
        reload()
        followUpSoon()
    }

    /// A display just plugged in or woken up gets its DDC service a moment later: look again.
    private func followUpSoon() {
        followUp?.cancel()
        followUp = Task {
            for delay in [1.0, 3.0] {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
                reload()
            }
        }
    }

    // MARK: DDC channels

    private func channel(for id: CGDirectDisplayID) -> DDCChannel? {
        DDCDiscovery.framebufferPath(of: id).flatMap { channels[$0] }
    }

    /// Walks the I/O Registry for DDC services off the main thread (about 10 ms), then hands each display its
    /// channel. Channels whose service is still registered are reused.
    private func scanChannels() {
        guard displays.contains(where: { !$0.isBuiltin }) else { return }
        let reusable = displays.compactMap { $0.ddc }
        scanTask?.cancel()
        scanTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                DDCDiscovery.servicesByFramebuffer(reusing: reusable)
            }.value
            guard !Task.isCancelled else { return }
            channels = found
            for display in displays { display.attach(channel(for: display.id)) }
        }
    }

    /// DDC writes fail when macOS replaced the service without telling: look for the new one, at most every 2 s.
    private func channelFailed() {
        if let last = lastFailureScan, ContinuousClock.now - last < .seconds(2) { return }
        lastFailureScan = ContinuousClock.now
        scanChannels()
    }

    // MARK: Brightness keys

    /// The keys act on the display under the pointer; macOS keeps the ones it can dim itself.
    private func handleBrightnessKey(up: Bool, fine: Bool) -> Bool {
        guard let id = Displays.underPointer(),
              let display = displays.first(where: { $0.id == id }), display.handlesBrightnessKeys else { return false }
        let level = BrightnessKeys.nextLevel(
            from: display.brightness, up: up, fine: fine, minimum: display.minimumBrightness
        )
        display.setBrightness(level)
        BrightnessHUD.show(level: level, on: id)
        return true
    }

    /// Runs the key tap while an external display needs it and the permission allows it.
    private func updateKeys() {
        guard let keys else { return }
        let useful = displays.contains { $0.handlesBrightnessKeys }
        if useful, BrightnessKeys.isTrusted {
            keys.start()
        } else {
            // Also when the permission was withdrawn: the tap no longer sees the keys.
            keys.stop()
        }
        needsKeysPermission = useful && !keys.isRunning
    }

    func requestKeysPermission() {
        BrightnessKeys.requestPermission()
        // The grant happens in System Settings: check back for a couple of minutes.
        permissionPoll?.cancel()
        permissionPoll = Task {
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                updateKeys()
                if !needsKeysPermission { return }
            }
        }
    }
}
