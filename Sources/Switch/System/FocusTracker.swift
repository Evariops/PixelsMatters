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
/// It also reports closed windows: apps may keep a closed window alive off screen. Every
/// focused window is watched for destruction (Accessibility); and at each focus change, a
/// window that left the screen, that no Space shows, whose app isn't hidden and no longer
/// lists it, was closed — minimised windows stay listed. The Space check matters: the
/// notifications of a Space switch come in no set order, and Accessibility lists only the
/// current Space's windows.
@MainActor
final class FocusTracker {
    private let source: SystemWindowSource
    /// Focused windows, watched for destruction; activation reuses their elements.
    private let elements: WindowElements
    private let onFocus: (WindowID) -> Void
    private let onClosed: (WindowID) -> Void
    private var observers: [ProcessID: AXObserver] = [:]
    private var tokens: [any NSObjectProtocol] = []
    /// The user windows on screen at the previous sample.
    private var onScreen: [WindowID: CGWindowInfo] = [:]
    /// The next sample's storage, swapped with `onScreen` once taken.
    private var sampled: [WindowID: CGWindowInfo] = [:]
    private var entries: [CGWindowInfo] = []
    init(
        source: SystemWindowSource, elements: WindowElements,
        onFocus: @escaping (WindowID) -> Void, onClosed: @escaping (WindowID) -> Void
    ) {
        self.source = source
        self.elements = elements
        self.onFocus = onFocus
        self.onClosed = onClosed
    }

    func start() {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.didActivateApplicationNotification) { tracker, pid in
            tracker.observe(pid)
            let focused = AXAccess.element(AXAccess.application(pid), kAXFocusedWindowAttribute)
            tracker.focusMoved(in: pid, element: focused)
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { tracker, pid in
            tracker.removeObserver(pid)
            tracker.elements.removeAll(pid: pid)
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
        elements.removeAll()
        onScreen.removeAll()
    }

    /// Keeps the elements of the windows on screen, so they stay reachable from other
    /// Spaces — in the background: one Accessibility call per app and window not known yet.
    private func learnElements() {
        guard AXIsProcessTrusted() else { return }
        let windows = Array(onScreen.values)
        let elements = self.elements
        Task.detached(priority: .utility) { elements.learn(windows) }
    }

    fileprivate func windowFocusChanged(in pid: ProcessID, element: AXUIElement) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        focusMoved(in: pid, element: element)
    }

    fileprivate func elementDestroyed(_ element: AXUIElement) {
        guard let id = elements.remove(element) else { return }
        onClosed(id)
    }

    /// Read shortly after the event: the window server may still be reordering.
    private func focusMoved(
        in pid: ProcessID?, element: AXUIElement? = nil, rebaseline: Bool = false
    ) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            let entries = self.sample(rebaseline: rebaseline)
            if rebaseline { self.learnElements() }
            let front = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard let front,
                let id = WindowList.frontWindow(of: front, in: entries, filter: self.source.filter)
            else { return }
            self.onFocus(id)
            if let element { self.watch(element, as: id, pid: front) }
        }
    }

    private func watch(_ element: AXUIElement, as id: WindowID, pid: ProcessID) {
        guard let observer = observers[pid], !elements.contains(id) else { return }
        let status = AXObserverAddNotification(
            observer, element, kAXUIElementDestroyedNotification as CFString,
            Unmanaged.passUnretained(self).toOpaque())
        if status == .success { elements.insert(element, for: id, pid: pid) }
    }

    /// Reads the on-screen windows, front to back, and reports those that left the screen
    /// closed. Every focus change runs it, switcher closed: it reuses its storage.
    @discardableResult
    func sample(rebaseline: Bool) -> [CGWindowInfo] {
        source.onScreenEntries(into: &entries)
        sampled.removeAll(keepingCapacity: true)
        for entry in entries
        where sampled[entry.windowID] == nil && source.filter.rejection(for: entry) == nil {
            sampled[entry.windowID] = entry
        }
        defer { swap(&onScreen, &sampled) }
        guard !rebaseline, AXIsProcessTrusted() else { return entries }
        var onAllSpaces: Set<WindowID>?
        for (id, window) in onScreen where sampled[id] == nil {
            if onAllSpaces == nil { onAllSpaces = source.windowsOnAllSpaces() }
            if onAllSpaces?.contains(id) == true { continue }  // on the Space just left
            let app = NSRunningApplication(processIdentifier: window.pid)
            guard let app, !app.isHidden, !app.isTerminated,
                !AXAccess.hasWindow(pid: window.pid, titled: window.title ?? "")
            else { continue }
            onClosed(id)
        }
        return entries
    }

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
            AXIsProcessTrusted()
        else { return }
        var created: AXObserver?
        guard AXObserverCreate(pid, focusCallback, &created) == .success, let observer = created
        else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let status = AXObserverAddNotification(
            observer, AXUIElementCreateApplication(pid),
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
    let box = MainThreadElement(element: element)
    if CFEqual(notification, kAXUIElementDestroyedNotification as CFString) {
        MainActor.assumeIsolated { tracker.elementDestroyed(box.element) }
        return
    }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return }
    MainActor.assumeIsolated { tracker.windowFocusChanged(in: pid, element: box.element) }
}

/// An element received on the main run loop and used there only.
private struct MainThreadElement: @unchecked Sendable {
    let element: AXUIElement
}
