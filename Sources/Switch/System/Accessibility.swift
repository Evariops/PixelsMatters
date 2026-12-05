import AppKit
import ApplicationServices
import simd

/// Typed reads and writes over the Accessibility API.
enum AXAccess {
    /// A hung app would otherwise block each call for the global ~6 s default.
    static let messagingTimeout: Float = 0.5

    /// Set on the system-wide element, the timeout holds for every element of the process; set
    /// on one element, it would hold for that reference only. Done once, before the first use.
    private static let processTimeout: Void = {
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
    }()

    static func application(_ pid: ProcessID) -> AXUIElement {
        _ = processTimeout
        return AXUIElementCreateApplication(pid)
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        value(element, attribute) as? Bool
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func frame(_ element: AXUIElement) -> Rect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = axValue(element, kAXPositionAttribute),
            AXValueGetValue(position, .cgPoint, &origin),
            let extent = axValue(element, kAXSizeAttribute),
            AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return Rect(
            x: Float(origin.x), y: Float(origin.y), width: Float(size.width),
            height: Float(size.height))
    }

    /// The app's windows on the current Space(s), minimised ones included; `nil` when it
    /// doesn't answer — which is not the same as having none.
    static func windows(of pid: ProcessID) -> [AXUIElement]? {
        value(application(pid), kAXWindowsAttribute) as? [AXUIElement]
    }

    /// What `windows(of:)` reads of each window to tell it from the others.
    static func candidate(_ element: AXUIElement) -> WindowMatching.Candidate {
        WindowMatching.Candidate(title: string(element, kAXTitleAttribute), frame: frame(element))
    }

    /// Whether `element` is gone: a destroyed window's element is no longer valid — also when
    /// closing it quit its app.
    static func isInvalid(_ element: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            == .invalidUIElement
    }

    /// Whether `window`, which left the screen, was closed: its app no longer lists it, where a
    /// minimised window stays listed. Compared by `element` when one is kept for it; otherwise
    /// a window listed with its title, or at its place (its title may have changed since), is
    /// taken for it. `nil` when the app doesn't answer. Blocking IPC: call it off the main
    /// thread.
    static func isClosed(_ window: CGWindowInfo, element: AXUIElement?) -> Bool? {
        guard let listed = windows(of: window.pid) else { return nil }
        if let element { return !listed.contains { CFEqual($0, element) } }
        let title = window.title ?? ""
        return !listed.contains { candidate in
            (!title.isEmpty && string(candidate, kAXTitleAttribute) == title)
                || WindowMatching.isAtPlace(frame(candidate), of: window.bounds)
        }
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success
    }

    static func perform(_ element: AXUIElement, _ action: String) -> Bool {
        AXUIElementPerformAction(element, action as CFString) == .success
    }

    private static func axValue(_ element: AXUIElement, _ attribute: String) -> AXValue? {
        guard let raw = value(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        return unsafeDowncast(raw, to: AXValue.self)
    }
}

/// An Accessibility element handed from one thread to another. `AXUIElement` is an immutable
/// reference whose calls are safe from any thread; it just isn't marked `Sendable`.
struct ElementBox: @unchecked Sendable {
    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }
}

/// The Accessibility elements of the windows seen since launch, by window id, kept from when
/// each was on screen. Accessibility lists only the current Space's windows, but an element
/// it handed out keeps working from another Space: raising it moves there. Filled by the
/// focus tracker (each focus, and every window on screen at launch and after a Space
/// change), emptied on destruction, app exit and when a window no longer exists, read by
/// activations.
final class WindowElements: @unchecked Sendable {
    private struct Entry {
        let element: AXUIElement
        let pid: ProcessID
    }

    private let lock = NSLock()
    private var entries: [WindowID: Entry] = [:]

    func contains(_ id: WindowID) -> Bool { lock.withLock { entries[id] != nil } }

    func element(for id: WindowID) -> AXUIElement? { lock.withLock { entries[id]?.element } }

    func insert(_ element: AXUIElement, for id: WindowID, pid: ProcessID) {
        lock.withLock { entries[id] = Entry(element: element, pid: pid) }
    }

    /// Forgets the window `element` belongs to, and returns its id.
    func remove(_ element: AXUIElement) -> WindowID? {
        lock.withLock {
            guard let id = entries.first(where: { CFEqual($0.value.element, element) })?.key
            else { return nil }
            entries[id] = nil
            return id
        }
    }

    /// Finds the elements of `windows` (on screen) not known yet: same title, same place —
    /// Accessibility has no window ids. A window that could be either of two elements, or an
    /// element that could be either of two windows, is left out. Blocking IPC: call it off
    /// the main thread.
    func learn(_ windows: [CGWindowInfo]) {
        let unknown = windows.filter { !contains($0.windowID) }
        for pid in Set(unknown.map(\.pid)) {
            guard let listed = AXAccess.windows(of: pid), !listed.isEmpty else { continue }
            let candidates = listed.map(AXAccess.candidate)
            var claims: [Int: [WindowID]] = [:]
            for window in unknown where window.pid == pid {
                guard
                    let index = WindowMatching.index(
                        title: window.title ?? "", frame: window.bounds, among: candidates,
                        strict: true)
                else { continue }
                claims[index, default: []].append(window.windowID)
            }
            for (index, ids) in claims where ids.count == 1 {
                insert(listed[index], for: ids[0], pid: pid)
            }
        }
    }

    /// Forgets the windows not in `alive`: ids are recycled, and the table would only grow.
    func retain(_ alive: Set<WindowID>) {
        lock.withLock { entries.dropKeys { !alive.contains($0) } }
    }

    func removeAll(pid: ProcessID) {
        lock.withLock { entries = entries.filter { $0.value.pid != pid } }
    }

    func removeAll() {
        lock.withLock { entries.removeAll() }
    }
}

/// Activation over the Accessibility API. The descriptor is matched to its `AXUIElement` by
/// title and frame (`WindowMatching`) — public API has no window-id mapping. A doubtful match
/// is refused rather than guessed: activating, let alone closing, the wrong window is worse
/// than a best-effort app switch.
struct AXActivationBackend: WindowActivating {
    let elements: WindowElements

    func resolve(_ window: WindowDescriptor, strict: Bool) -> AXUIElement? {
        guard let windows = AXAccess.windows(of: window.pid), !windows.isEmpty else {
            // Debug only: polled while a Space switch is under way.
            Log.activation.debug("No Accessibility windows for pid \(window.pid)")
            return nil
        }
        guard
            let index = WindowMatching.index(
                title: window.title, frame: window.frame, among: windows.map(AXAccess.candidate),
                strict: strict)
        else {
            Log.activation.notice(
                "No certain window for pid \(window.pid) among \(windows.count)")
            return nil
        }
        return windows[index]
    }

    func isMinimized(_ target: AXUIElement) -> Bool {
        AXAccess.bool(target, kAXMinimizedAttribute) ?? false
    }

    func unminimize(_ target: AXUIElement) {
        AXAccess.set(target, kAXMinimizedAttribute, kCFBooleanFalse)
    }

    func raise(_ target: AXUIElement) -> Bool {
        AXAccess.set(target, kAXMainAttribute, kCFBooleanTrue)
        return AXAccess.perform(target, kAXRaiseAction)
    }

    func unhideApp(_ pid: ProcessID) {
        guard let app = NSRunningApplication(processIdentifier: pid), app.isHidden else { return }
        app.unhide()
    }

    /// Accessibility first: since macOS 14 activation is cooperative, and an inactive agent
    /// like PixelsMatters sees `NSRunningApplication.activate()` ignored.
    func activateApp(_ pid: ProcessID) -> Bool {
        if AXAccess.set(AXAccess.application(pid), kAXFrontmostAttribute, kCFBooleanTrue) {
            return true
        }
        return NSRunningApplication(processIdentifier: pid)?.activate() ?? false
    }

    /// The element kept since the window was focused — if it is still that window: alive,
    /// and titled alike.
    func recall(_ window: WindowDescriptor) -> AXUIElement? {
        guard let element = elements.element(for: window.id),
            let title = AXAccess.string(element, kAXTitleAttribute),
            window.title.isEmpty || title == window.title
        else { return nil }
        return element
    }

    /// Like a click on the app's Dock icon: the system moves to a Space showing its windows
    /// (System Settings › Desktop & Dock: "switch to a Space with open windows", on by default).
    func activateLikeDock(_ pid: ProcessID) -> Bool {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        return true
    }

    func hasWindowsHere(_ pid: ProcessID) -> Bool {
        !(AXAccess.windows(of: pid)?.isEmpty ?? true)
    }

    func isFocused(_ target: AXUIElement, pid: ProcessID) -> Bool {
        let app = AXAccess.application(pid)
        guard AXAccess.bool(app, kAXFrontmostAttribute) == true,
            let focused = AXAccess.element(app, kAXFocusedWindowAttribute)
        else { return false }
        return CFEqual(focused, target)
    }

    func isOpen(_ target: AXUIElement, pid: ProcessID) -> Bool? {
        if AXAccess.isInvalid(target) { return false }
        guard let windows = AXAccess.windows(of: pid) else {
            // No answer from an app that quit with its last window: closed all the same.
            return NSRunningApplication(processIdentifier: pid) == nil ? false : nil
        }
        return windows.contains { CFEqual($0, target) }
    }

    /// Presses the window's own close button, like a click on its red traffic light.
    func close(_ target: AXUIElement) -> Bool {
        guard let button = AXAccess.element(target, kAXCloseButtonAttribute) else { return false }
        return AXAccess.perform(button, kAXPressAction)
    }
}
