import AppKit
import ApplicationServices

/// Feeds the focus history with every focus change, whoever caused it: a click, the native
/// ⌘-Tab, the Dock, Mission Control or a Space switch. Public API only — when focus moves,
/// the focused window is the front window of the active app, read from the z-order.
///
/// App activations and Space changes come from `NSWorkspace`. Window changes inside the
/// active app (⌘`, a click on another of its windows) come from one `AXObserver` per app,
/// created when the app is first activated; without Accessibility only app-level changes
/// are seen.
///
/// It also reports closed windows: apps may keep a closed window alive off screen. A focused
/// window is watched for destruction (Accessibility) once its element is certainly its own;
/// and at each focus change, a window that left the screen, that no Space shows, whose app
/// isn't hidden and no longer lists it, was closed — minimised windows stay listed. The Space
/// check matters: the notifications of a Space switch come in no set order, and
/// Accessibility lists only the current Space's windows. Accessibility is asked off the main
/// thread, where a hung app can't stall the switcher.
@MainActor
final class FocusTracker {
    /// What it asks of the system besides the windows, replaced in tests.
    struct System {
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        /// Whether the app runs and isn't hidden: its windows leave the screen without closing.
        var isShown: (ProcessID) -> Bool = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            return !app.isHidden && !app.isTerminated
        }
        /// Whether a window that left the screen was closed; `nil` when its app doesn't say.
        var isClosed: @Sendable (CGWindowInfo, AXUIElement?) -> Bool? = {
            AXAccess.isClosed($0, element: $1)
        }
    }

    private let source: any FocusSourceProviding
    private let system: System
    /// Elements of the windows seen, some watched for destruction; activation reuses them.
    private let elements: WindowElements
    private let onFocus: (WindowID) -> Void
    private let onClosed: (WindowID) -> Void
    private var observers: [ProcessID: AXObserver] = [:]
    private var tokens: [any NSObjectProtocol] = []
    /// The windows watched for destruction, with their app. Elements learnt from the screen
    /// are kept but not watched, until their window is focused.
    private var watched: [WindowID: ProcessID] = [:]
    /// The user windows on screen at the previous sample.
    private var onScreen: [WindowID: CGWindowInfo] = [:]
    /// The next sample's storage, swapped with `onScreen` once taken.
    private var sampled: [WindowID: CGWindowInfo] = [:]
    private var entries: [CGWindowInfo] = []

    init(
        source: any FocusSourceProviding, elements: WindowElements, system: System = System(),
        onFocus: @escaping (WindowID) -> Void, onClosed: @escaping (WindowID) -> Void
    ) {
        self.source = source
        self.system = system
        self.elements = elements
        self.onFocus = onFocus
        self.onClosed = onClosed
    }

    /// The Accessibility callbacks hold this object unretained: they go first.
    isolated deinit {
        stop()
    }

    func start() {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.didActivateApplicationNotification) { tracker, pid in
            tracker.observe(pid)
            tracker.focusMoved(in: pid)
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { tracker, pid in
            tracker.removeObserver(pid)
            tracker.elements.removeAll(pid: pid)
            tracker.watched = tracker.watched.filter { $0.value != pid }
        }
        // Windows leave the screen without being closed: take a new baseline, infer nothing.
        for name in [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ] {
            tokens.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.focusMoved(in: nil, rebaseline: true) }
                })
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            observe(pid)
        }
        sample(rebaseline: true)
        learnElements()
    }

    /// Stops listening, until `start` again: the switcher was turned off.
    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
        tokens.removeAll()
        for pid in Array(observers.keys) { removeObserver(pid) }
        // Their destruction is no longer watched: a restart learns them again.
        watched.removeAll()
        elements.removeAll()
        onScreen.removeAll()
    }

    /// Keeps the elements of the windows on screen, so they stay reachable from other
    /// Spaces — in the background: one Accessibility call per app and window not known yet.
    private func learnElements() {
        guard system.isTrusted() else { return }
        let windows = Array(onScreen.values)
        let elements = self.elements
        Task.detached(executorPreference: AccessibilityExecutor.shared, priority: .utility) {
            elements.learn(windows)
        }
    }

    /// Forgets the elements of windows that no longer exist: ids are recycled, and the table
    /// would only grow.
    private func forgetGoneWindows() {
        let alive = source.existingWindowIDs()
        // An empty listing more likely failed than found no window at all.
        guard !alive.isEmpty else { return }
        elements.retain(alive)
        watched.dropKeys { !alive.contains($0) }
    }

    fileprivate func windowFocusChanged(in pid: ProcessID, element: AXUIElement) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        focusMoved(in: pid, element: ElementBox(element))
    }

    fileprivate func elementDestroyed(_ element: AXUIElement) {
        guard let id = elements.remove(element) else { return }
        watched[id] = nil
        onClosed(id)
    }

    /// Read shortly after the event: the window server may still be reordering. `element` is
    /// the focused window as the notification gave it; without one, it is read afterwards.
    private func focusMoved(
        in pid: ProcessID?, element: ElementBox? = nil, rebaseline: Bool = false
    ) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            let entries = self.sample(rebaseline: rebaseline)
            if rebaseline {
                self.forgetGoneWindows()
                self.learnElements()
            }
            let front = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard let front,
                let window = WindowList.frontEntry(of: front, in: entries, filter: self.source.filter)
            else { return }
            self.onFocus(window.windowID)
            self.pair(window, pid: front, element: element)
        }
    }

    /// Keeps the focused window's element and watches it for destruction — once it is
    /// certainly this window's (same title, same place): the focus may have moved on since the
    /// notification, and a wrong pair would report the wrong window closed. Read off the main
    /// thread.
    private func pair(_ window: CGWindowInfo, pid: ProcessID, element: ElementBox?) {
        guard observers[pid] != nil, watched[window.windowID] == nil else { return }
        Task.detached(executorPreference: AccessibilityExecutor.shared, priority: .utility) { [weak self] in
            guard
                let focused = element?.element
                    ?? AXAccess.element(AXAccess.application(pid), kAXFocusedWindowAttribute),
                WindowMatching.index(
                    title: window.title ?? "", frame: window.bounds,
                    among: [AXAccess.candidate(focused)], strict: true) == 0
            else { return }
            await self?.watch(ElementBox(focused), as: window.windowID, pid: pid)
        }
    }

    private func watch(_ box: ElementBox, as id: WindowID, pid: ProcessID) {
        guard let observer = observers[pid], watched[id] == nil else { return }
        let status = AXObserverAddNotification(
            observer, box.element, kAXUIElementDestroyedNotification as CFString,
            Unmanaged.passUnretained(self).toOpaque())
        guard status == .success || status == .notificationAlreadyRegistered else { return }
        elements.insert(box.element, for: id, pid: pid)
        watched[id] = pid
    }

    /// Reads the on-screen windows, front to back, and has those that left the screen checked
    /// for closure. Every focus change runs it, switcher closed: it reuses its storage.
    @discardableResult
    func sample(rebaseline: Bool) -> [CGWindowInfo] {
        source.onScreenEntries(into: &entries)
        sampled.removeAll(keepingCapacity: true)
        for entry in entries
        where sampled[entry.windowID] == nil && source.filter.rejection(for: entry) == nil {
            sampled[entry.windowID] = entry
        }
        defer { swap(&onScreen, &sampled) }
        guard !rebaseline, system.isTrusted() else { return entries }
        var vanished: [CGWindowInfo] = []
        var onAllSpaces: Set<WindowID>?
        for (id, window) in onScreen where sampled[id] == nil {
            if onAllSpaces == nil { onAllSpaces = source.windowsOnAllSpaces() }
            if onAllSpaces?.contains(id) == true { continue }  // on the Space just left
            guard system.isShown(window.pid) else { continue }
            vanished.append(window)
        }
        if !vanished.isEmpty { reportClosed(among: vanished) }
        return entries
    }

    /// Asks each app, off the main thread, whether the windows that left the screen are still
    /// its; those it no longer lists were closed. An app that doesn't answer closes nothing.
    private func reportClosed(among windows: [CGWindowInfo]) {
        let elements = self.elements
        let isClosed = system.isClosed
        Task.detached(executorPreference: AccessibilityExecutor.shared, priority: .utility) { [weak self] in
            for window in windows
            where isClosed(window, elements.element(for: window.windowID)) == true {
                await self?.closed(window.windowID)
            }
        }
    }

    private func closed(_ id: WindowID) { onClosed(id) }

    private func observe(
        _ name: Notification.Name,
        _ action: @escaping @MainActor @Sendable (FocusTracker, ProcessID) -> Void
    ) {
        tokens.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                let app =
                    note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let pid = app?.processIdentifier else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self, pid)
                }
            })
    }

    private func observe(_ pid: ProcessID) {
        guard observers[pid] == nil, pid != ProcessInfo.processInfo.processIdentifier,
            system.isTrusted()
        else { return }
        var created: AXObserver?
        guard AXObserverCreate(pid, focusCallback, &created) == .success, let observer = created
        else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let status = AXObserverAddNotification(
            observer, AXAccess.application(pid),
            kAXFocusedWindowChangedNotification as CFString, refcon)
        guard status == .success else { return }
        CFRunLoopAddSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    private func removeObserver(_ pid: ProcessID) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}

/// `AXObserver` callback, delivered on the main run loop the source was added to.
private func focusCallback(
    _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let tracker = Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue()
    let box = ElementBox(element)
    if CFEqual(notification, kAXUIElementDestroyedNotification as CFString) {
        MainActor.assumeIsolated { tracker.elementDestroyed(box.element) }
        return
    }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return }
    MainActor.assumeIsolated { tracker.windowFocusChanged(in: pid, element: box.element) }
}
