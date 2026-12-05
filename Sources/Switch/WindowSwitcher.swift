import AppKit
import Metal
import Observation

/// The window switcher as the app sees it: its settings and permissions, and what runs it — the
/// trigger, the ⌘-Tab override, focus tracking, system events, and what activating or closing a
/// window means. The switcher itself is `SwitcherController`.
@MainActor
@Observable
package final class WindowSwitcher {
    /// Off, nothing runs: no trigger, no event tap, no focus tracking.
    package var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.enabled)
            apply()
        }
    }
    var trigger: Hotkey {
        didSet {
            defaults.set(Int(trigger.keyCode), forKey: Keys.triggerKeyCode)
            defaults.set(trigger.modifiers.rawValue, forKey: Keys.triggerModifiers)
            applyInputs()
        }
    }
    /// Opt-in: ⌘-Tab opens the switcher instead of the app switcher. Needs Accessibility.
    var replacesCommandTab: Bool {
        didSet {
            defaults.set(replacesCommandTab, forKey: Keys.replacesCommandTab)
            applyInputs()
        }
    }
    /// The selected window shown where it is, as if in front, while choosing.
    var previewsSelection: Bool {
        didSet {
            defaults.set(previewsSelection, forKey: Keys.previewsSelection)
            controller?.previewsSelection = previewsSelection
        }
    }
    /// Frosted glass behind the card; off shows the desktop sharply.
    var blursBackground: Bool {
        didSet {
            defaults.set(blursBackground, forKey: Keys.blursBackground)
            controller?.view.blurEnabled = blursBackground
        }
    }
    /// The recorder listens: the trigger must not fire meanwhile.
    var isRecordingTrigger = false {
        didSet { applyInputs() }
    }
    /// Another app holds the trigger.
    private(set) var triggerUnavailable = false
    private(set) var permissions = SystemPermissions().currentState()

    /// On, but without Screen Recording the switcher has nothing to show.
    package var needsScreenRecording: Bool { isEnabled && !permissions.screenRecording }

    /// The switcher could not open for want of Screen Recording: show its settings.
    @ObservationIgnored package var onNeedsSetup: () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let source = SystemWindowSource()
    @ObservationIgnored private let hotkeys = HotkeyRegistrar()
    @ObservationIgnored private let commandTab = CommandTabEventTap()
    @ObservationIgnored private let windowElements: WindowElements
    @ObservationIgnored private let activation: ActivationService<AXActivationBackend>
    @ObservationIgnored private let diagnostics = Diagnostics()
    @ObservationIgnored private var controller: SwitcherController?
    @ObservationIgnored private var focusTracker: FocusTracker?
    @ObservationIgnored private var registeredTrigger: Hotkey?
    /// Permissions asked for in this process: macOS prompts once, System Settings comes next.
    @ObservationIgnored private var requested: Set<Permission> = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var memoryPressure: (any DispatchSourceMemoryPressure)?
    #if DEBUG
    @ObservationIgnored private var lab: Lab?
    #endif

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // `object(forKey:)`, not `integer(forKey:)`: key code 0 is the A key, not "unset".
        if let keyCode = defaults.object(forKey: Keys.triggerKeyCode) as? Int,
            let modifiers = defaults.object(forKey: Keys.triggerModifiers) as? Int,
            case let stored = Hotkey(
                keyCode: UInt16(clamping: keyCode), modifiers: KeyModifiers(rawValue: modifiers)),
            stored.isValidTrigger
        {
            trigger = stored
        } else {
            trigger = .defaultTrigger
        }
        replacesCommandTab = defaults.bool(forKey: Keys.replacesCommandTab)
        previewsSelection = defaults.object(forKey: Keys.previewsSelection) as? Bool ?? true
        blursBackground = defaults.object(forKey: Keys.blursBackground) as? Bool ?? true
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        let elements = WindowElements()
        windowElements = elements
        activation = ActivationService(backend: AXActivationBackend(elements: elements))
        // Once the app has finished launching: the switcher makes windows.
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    // MARK: Permissions

    /// Grants happen in System Settings: read again when the user may be back from there.
    package func refreshPermissions() {
        let current = SystemPermissions().currentState()
        guard current != permissions else { return }
        permissions = current
        // Accessibility just given: the ⌘-Tab override can start.
        applyInputs()
    }

    /// The system prompt the first time, System Settings afterwards.
    func request(_ permission: Permission) {
        let system = SystemPermissions()
        if requested.contains(permission) {
            system.openSettings(for: permission)
        } else {
            requested.insert(permission)
            system.request(permission)
        }
        refreshPermissions()
    }

    package func requestScreenRecording() { request(.screenRecording) }

    // MARK: Lifecycle

    /// Starts or stops everything with `isEnabled`.
    private func apply() {
        if isEnabled {
            if controller == nil { controller = makeController() }
            if let controller, let focusTracker {
                // A fresh history after a pause: the on-screen order is the best guess.
                controller.seedFocus(frontToBack: source.onScreenFrontToBack())
                focusTracker.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1)) {
                    [weak controller] in controller?.prewarm()
                }
            }
        } else {
            if controller?.session.isVisible == true { controller?.close() }
            focusTracker?.stop()
        }
        applyInputs()
    }

    /// `nil` without Metal: no switcher, no trigger — never a full-screen panel that can't draw.
    private func makeController() -> SwitcherController? {
        let controller: SwitcherController
        do {
            guard let device = MTLCreateSystemDefaultDevice() else {
                throw RendererError.unavailable("Metal device")
            }
            controller = try SwitcherController(
                device: device, source: source, thumbnails: ScreenCaptureThumbnails(device: device))
        } catch {
            Log.lifecycle.fault(
                "Switcher unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
        controller.host = OverlayHost(view: controller.view)
        controller.previewsSelection = previewsSelection
        controller.view.blurEnabled = blursBackground
        controller.canOpen = { [weak self] in self?.canOpen() ?? false }
        controller.onActivate = { [weak self] window in self?.activate(window) }
        controller.onQuitAll = { [weak self] windows in self?.quitAll(windows) }
        let activation = self.activation
        controller.onCloseWindow = { window in
            await Task.detached { await activation.close(window) }.value
        }
        focusTracker = FocusTracker(
            source: source, elements: windowElements,
            onFocus: { [weak controller] id in controller?.noteFocus(id) },
            onClosed: { [weak controller] id in controller?.noteClosed(id) })
        observeSystem()
        return controller
    }

    // MARK: Input

    private func applyInputs() {
        let running = isEnabled && controller != nil && !isRecordingTrigger
        let wanted = running ? trigger : nil
        if wanted != registeredTrigger {
            hotkeys.unregisterAll()
            registeredTrigger = wanted
            if let wanted { registerTrigger(wanted) }
        }
        if running, replacesCommandTab {
            let started = commandTab.start { [weak self] reverse in
                self?.controller?.trigger(with: .command, reverse: reverse)
            }
            if !started { Log.input.error("⌘-Tab override needs Accessibility") }
        } else {
            commandTab.stop()
        }
    }

    /// The trigger and its ⇧ variant (reverse). Both open with the trigger's own modifiers,
    /// so releasing them commits.
    private func registerTrigger(_ hotkey: Hotkey) {
        let registered = hotkeys.register(hotkey) { [weak self] in
            self?.controller?.trigger(with: hotkey.modifiers)
        }
        if registered {
            let reverse = Hotkey(keyCode: hotkey.keyCode, modifiers: hotkey.modifiers.union(.shift))
            hotkeys.register(reverse) { [weak self] in
                self?.controller?.trigger(with: hotkey.modifiers, reverse: true)
            }
        } else {
            Log.input.error("The trigger is taken by another app")
        }
        diagnostics.hotkeyRegistered = registered
        triggerUnavailable = !registered
    }

    // MARK: System events

    private func observeSystem() {
        // Sleep, lock, user switch or a display change while the switcher is open must
        // cancel it, never commit: a held trigger would otherwise activate an unchosen
        // window on wake, or strand the panel off-screen with the keyboard captured.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            observers.append(
                workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss() }
                })
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        // Under memory pressure keep only what is on screen.
        let pressure = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let controller = self?.controller else { return }
                Log.lifecycle.notice("Memory pressure: dropping thumbnails")
                controller.thumbnails.retain(Set(controller.session.windows.map(\.id)))
            }
        }
        pressure.resume()
        memoryPressure = pressure
    }

    private func dismiss() {
        guard let controller, controller.session.isVisible else { return }
        controller.close()
    }

    // MARK: Actions

    private func canOpen() -> Bool {
        refreshPermissions()
        guard permissions.screenRecording else {
            Log.lifecycle.notice("Switcher needs Screen Recording; showing its settings")
            onNeedsSetup()
            return false
        }
        return true
    }

    private func activate(_ window: WindowDescriptor) {
        let activation = self.activation
        Task {
            let outcome =
                await Task.detached(priority: .userInitiated) {
                    await activation.activate(window)
                }
                .value
            diagnostics.lastActivation = String(describing: outcome)
            Log.activation.info("Activation: \(String(describing: outcome), privacy: .public)")
            switch outcome {
            case .activated, .bestEffort:
                controller?.noteFocus(window.id)
            case .failed:
                diagnostics.activationFailures += 1
                Log.activation.error("Activation failed")
            }
        }
    }

    /// "Quit All": every app shown quits as with ⌘Q, so one with unsaved work asks first.
    /// The Finder can't quit: its windows are closed instead.
    private func quitAll(_ windows: [WindowDescriptor]) {
        var pids: [ProcessID] = []
        for window in windows where !pids.contains(window.pid) { pids.append(window.pid) }
        Log.lifecycle.notice("Quit All: \(pids.count) apps")
        let activation = self.activation
        for pid in pids where pid != ProcessInfo.processInfo.processIdentifier {
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            if app.bundleIdentifier == "com.apple.finder" {
                for window in windows where window.pid == pid {
                    Task.detached { _ = await activation.close(window) }
                }
            } else {
                app.terminate()
            }
        }
    }

    /// Permissions, trigger, last activation, and why each window is shown or not.
    func copyDiagnostics() {
        let (entries, hidden) = source.diagnosticEntries()
        let session = controller?.session ?? SwitcherSession()
        let windows = Diagnostics.describe(entries, filter: source.filter) { entry in
            session.isMember(
                WindowDescriptor(
                    id: entry.windowID, pid: entry.pid, appName: "", title: "",
                    frame: entry.bounds, isOnScreen: entry.isOnScreen,
                    isHidden: hidden.contains(entry.pid), isOnOtherSpace: entry.isOnOtherSpace))
        }
        let report = diagnostics.report(
            version: Self.version, permissions: permissions,
            hotkey: KeyLabel.string(for: trigger), windows: windows)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    #if DEBUG
    /// The switcher in an ordinary window, with synthetic windows and an inspector (`make lab`).
    package func showLab() {
        if lab == nil, let device = MTLCreateSystemDefaultDevice() {
            lab = try? Lab(device: device, systemSource: source)
        }
        lab?.show()
    }
    #endif

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    private enum Keys {
        static let enabled = "switch.enabled"
        static let triggerKeyCode = "switch.trigger.keyCode"
        static let triggerModifiers = "switch.trigger.modifiers"
        static let replacesCommandTab = "switch.replacesCommandTab"
        static let previewsSelection = "switch.previewsSelection"
        static let blursBackground = "switch.blursBackground"
    }
}
