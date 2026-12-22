import AppKit
import CoreGraphics
import Observation

/// How the manager pairs the displays macOS lists with the controllers it has.
enum DisplayMatching {
    struct Known: Equatable {
        var id: CGDirectDisplayID
        var identity: String
        var hasPendingChange: Bool
    }

    enum Decision: Equatable {
        /// The controller at this index goes on.
        case reuse(Int)
        /// A new controller takes over the color change the one at this index was waiting on.
        case adopt(Int)
        case create
    }

    /// The same display under the same ID keeps its controller. Under a new ID (Apple Silicon numbers displays as
    /// they connect), a new controller finishes the color change the old one waited on. Another display behind a
    /// reused ID gets a controller of its own: remembered settings follow the display, not its ID.
    static func match(id: CGDirectDisplayID, identity: String, known: [Known]) -> Decision {
        if let index = known.firstIndex(where: { $0.id == id && $0.identity == identity }) { return .reuse(index) }
        if let index = known.firstIndex(where: { $0.identity == identity && $0.hasPendingChange }) { return .adopt(index) }
        return .create
    }
}

/// Tracks connected displays and keeps one controller per display.
@MainActor
@Observable
package final class DisplayManager {
    package private(set) var displays: [DisplayController] = []
    /// An external display could use the brightness keys, but the Accessibility permission is missing.
    package private(set) var needsKeysPermission = false
    /// Displays that went away with a change on trial. Its countdown still runs, and it is finished if they come back:
    /// a mode a display cannot show may drop it for a moment.
    private var parked: [DisplayController] = []

    /// A change waits for Keep or Revert, or for its display to come back.
    package var hasPendingChange: Bool {
        (displays + parked).contains(where: \.hasPendingChange)
    }

    /// DDC channels by framebuffer registry path, from the last scan.
    @ObservationIgnored private var channels: [String: any DDCLink] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var lastFailureScan: ContinuousClock.Instant?
    @ObservationIgnored private var followUp: Task<Void, Never>?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var keys: BrightnessKeys?
    @ObservationIgnored private var serviceWatcher: AVServiceWatcher?
    @ObservationIgnored private var permissionPoll: Task<Void, Never>?
    @ObservationIgnored private let system: any DisplaySystem
    @ObservationIgnored private let defaults: any SettingsStore
    @ObservationIgnored private let clock: any Clock<Duration>

    /// Lists the displays, but follows neither macOS's notifications nor the brightness keys: for tests.
    init(system: any DisplaySystem, defaults: any SettingsStore, clock: any Clock<Duration>) {
        self.system = system
        self.defaults = defaults
        self.clock = clock
        reload()
    }

    package convenience init() {
        self.init(system: SystemDisplays(), defaults: UserDefaults.standard, clock: ContinuousClock())
        keys = BrightnessKeys { [weak self] up, fine in
            self?.handleBrightnessKey(up: up, fine: fine) ?? false
        }
        updateKeys()
        serviceWatcher = AVServiceWatcher { [weak self] in self?.scanChannels() }
        // The manager lives as long as the app: its observers are never removed.
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        _ = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareToQuit() }
        }
        // After a sleep, macOS may replace the DDC services and reset link modes without a reconfiguration.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            _ = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            }
        }
    }

    /// Reverts what waits for an answer nobody could give any more, and undims the displays dimmed in software.
    func prepareToQuit() {
        for display in displays + parked { display.prepareToQuit() }
    }

    func reload(afterWake: Bool = false) {
        let ids = system.displayIDs()
        let previousIDs = Set(displays.map(\.id))
        var candidates = displays + parked
        var next: [DisplayController] = []

        for id in ids {
            let identity = system.identity(of: id)
            let channel = channel(for: id)
            let known = candidates.map {
                DisplayMatching.Known(id: $0.id, identity: $0.identity, hasPendingChange: $0.isOnTrial)
            }
            switch DisplayMatching.match(id: id, identity: identity, known: known) {
            case let .reuse(index):
                let display = candidates.remove(at: index)
                display.brightness.attach(channel)
                display.reload(afterWake: afterWake)
                next.append(display)
            case let .adopt(index):
                let previous = candidates.remove(at: index)
                let inherited = previous.handOver()
                previous.retire()
                next.append(makeController(id: id, identity: identity, channel: channel, inheriting: inherited))
            case .create:
                next.append(makeController(id: id, identity: identity, channel: channel))
            }
        }
        // Left to right, as arranged in System Settings.
        displays = next.sorted { ($0.origin.x, $0.origin.y) < ($1.origin.x, $1.origin.y) }

        candidates.forEach { $0.retire() }
        parked = candidates.filter(\.isOnTrial)

        updateKeys()
        scanChannels()
        if Set(ids) != previousIDs { followUpSoon() }
    }

    /// Called when the menu opens: values may have changed from the keyboard or the monitor's buttons,
    /// and a sleep may have replaced the DDC services. The last action's error is the previous opening's.
    func refresh() {
        for display in displays {
            display.dismissError()
            display.refresh()
        }
        updateKeys()
        scanChannels()
    }

    /// While the menu is open, follows the brightness keys macOS handles itself (built-in panel, Apple displays).
    func followSystemBrightness() {
        for display in displays where display.brightness.usesDisplayServices {
            display.brightness.refresh(readingDDC: false)
        }
    }

    func makeMain(_ display: DisplayController) {
        display.dismissError()
        Task {
            if await !system.makeMain(display.id) { display.fail("Could not make this the main display") }
            reload()
        }
    }

    private func makeController(
        id: CGDirectDisplayID, identity: String, channel: (any DDCLink)?,
        inheriting inherited: DisplayController.Inheritance = .init()
    ) -> DisplayController {
        DisplayController(
            id: id, identity: identity, system: system, ddc: channel, inheriting: inherited, defaults: defaults, clock: clock
        ) { [weak self] in
            self?.channelFailed()
        }
    }

    /// macOS may fall back to its default link mode a moment after the displays wake up, and replace their DDC
    /// services: look again a few times, restoring the remembered link mode each time it differs.
    private func didWake() {
        wakeTask?.cancel()
        wakeTask = Task {
            var elapsed = 0
            for second in [0, 1, 3, 6, 10] {
                try? await Task.sleep(for: .seconds(second - elapsed))
                elapsed = second
                if Task.isCancelled { return }
                reload(afterWake: true)
            }
        }
    }

    /// A display just plugged in settles over a few seconds (modes, link mode): look again.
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

    private func channel(for id: CGDirectDisplayID) -> (any DDCLink)? {
        system.framebuffer(of: id).flatMap { channels[$0] }
    }

    /// Looks for the DDC services, then hands each display its channel.
    private func scanChannels() {
        guard displays.contains(where: { !$0.isBuiltin }) else { return }
        let reusable = displays.compactMap(\.brightness.channel)
        scanTask?.cancel()
        scanTask = Task {
            let found = await system.channels(reusing: reusable)
            guard !Task.isCancelled else { return }
            channels = found
            for display in displays { display.brightness.attach(channel(for: display.id)) }
        }
    }

    /// Waits for the scan in flight. For tests.
    func settle() async {
        await scanTask?.value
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
              let display = displays.first(where: { $0.id == id }), display.brightness.handlesKeys else { return false }
        let level = BrightnessKeys.nextLevel(
            from: display.brightness.level, up: up, fine: fine, minimum: display.brightness.minimum
        )
        display.brightness.set(level)
        BrightnessHUD.show(level: level, on: id)
        return true
    }

    /// Runs the key tap while an external display needs it and the permission allows it.
    private func updateKeys() {
        guard let keys else { return }
        let useful = displays.contains { $0.brightness.handlesKeys }
        if useful, BrightnessKeys.isTrusted {
            keys.start()
        } else {
            // Also when the permission was withdrawn: the tap no longer sees the keys.
            keys.stop()
        }
        needsKeysPermission = useful && !keys.isRunning
    }

    package func requestKeysPermission() {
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
