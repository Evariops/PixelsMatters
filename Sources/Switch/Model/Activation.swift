enum ActivationOutcome: Sendable, Equatable {
    /// The window is focused.
    case activated
    /// The app came forward but window focus could not be confirmed (no Accessibility
    /// permission, or a window on another Space that Accessibility does not list).
    case bestEffort
    case failed
}

/// The platform steps activation is made of, behind a seam so their order is testable.
/// `Target` is the resolved window handle (an `AXUIElement` in production): resolved once
/// per call and never stored.
protocol WindowActivating: Sendable {
    associatedtype Target
    /// Shows the app if it is hidden (⌘H).
    func unhideApp(_ pid: ProcessID)
    func resolve(_ window: WindowDescriptor) -> Target?
    func isMinimized(_ target: Target) -> Bool
    func unminimize(_ target: Target)
    /// Makes this window its app's main window and raises it above its siblings.
    func raise(_ target: Target) -> Bool
    func activateApp(_ pid: ProcessID) -> Bool
    /// The window's handle kept from when it was on screen, if any — what reaches a window
    /// on another Space: raising it moves there.
    func recall(_ window: WindowDescriptor) -> Target?
    /// Activates the app the way a click on its Dock icon does, which moves to a Space
    /// showing its windows. `false` if it can't be asked.
    func activateLikeDock(_ pid: ProcessID) -> Bool
    /// Whether the app has a window on the current Space(s) — the only ones Accessibility lists.
    func hasWindowsHere(_ pid: ProcessID) -> Bool
    func isFocused(_ target: Target, pid: ProcessID) -> Bool
    func close(_ target: Target) -> Bool
    /// Whether the window still exists for its app (minimised counts; closed does not).
    func isOpen(_ target: Target, pid: ProcessID) -> Bool
}

/// Brings one specific window forward — what sets a window switcher apart from `⌘-Tab`.
struct ActivationService<Backend: WindowActivating>: Sendable {
    private let backend: Backend
    private let attempts: Int
    private let spaceAttempts: Int
    private let retryDelay: Duration

    /// The default budget (10 × 25 ms) covers an app activation, which commonly takes
    /// 50–200 ms; a shorter one would report most successes as best-effort. Reaching another
    /// Space gets up to 40 × 25 ms: its animation takes a few hundred.
    init(
        backend: Backend, attempts: Int = 10, spaceAttempts: Int = 40,
        retryDelay: Duration = .milliseconds(25)
    ) {
        self.backend = backend
        self.attempts = max(1, attempts)
        self.spaceAttempts = max(1, spaceAttempts)
        self.retryDelay = retryDelay
    }

    /// Show the app if hidden, de-minimise, raise this window, then activate its app. Raising
    /// before activating keeps the app's other windows where they are; a hidden app must be
    /// shown first, or the activation is silently ignored. Focus is then confirmed, raising
    /// and activating again between polls, since the first raise can land during the
    /// de-minimise animation.
    func activate(_ window: WindowDescriptor) async -> ActivationOutcome {
        backend.unhideApp(window.pid)
        var resolved = backend.resolve(window)
        if resolved == nil, window.isOnOtherSpace {
            resolved = backend.recall(window)
        }
        if resolved == nil, window.isOnOtherSpace {
            resolved = await reachSpace(of: window)
        }
        guard let target = resolved else {
            return backend.activateApp(window.pid) ? .bestEffort : .failed
        }
        if backend.isMinimized(target) { backend.unminimize(target) }
        let raised = backend.raise(target)
        let appActivated = backend.activateApp(window.pid)
        for attempt in 0..<attempts {
            if backend.isFocused(target, pid: window.pid) { return .activated }
            guard attempt < attempts - 1 else { break }
            _ = backend.raise(target)
            _ = backend.activateApp(window.pid)
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        }
        return raised || appActivated ? .bestEffort : .failed
    }

    /// Accessibility lists only the current Space's windows. A window never handled before
    /// (nothing to `recall`) whose app has none here: activating the app as the Dock does
    /// moves to a Space showing its windows, where the window can then be resolved — once the
    /// switch lets it. With windows here or on another display, the system would stay put.
    private func reachSpace(of window: WindowDescriptor) async -> Backend.Target? {
        guard !backend.hasWindowsHere(window.pid), backend.activateLikeDock(window.pid) else {
            return nil
        }
        for _ in 0..<spaceAttempts {
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
            if let target = backend.resolve(window) { return target }
        }
        return nil
    }

    /// Presses the window's own close button and waits up to 500 ms for the window to go.
    /// `false` when it stays — the app asked to save first, or showed a confirmation.
    func close(_ window: WindowDescriptor) async -> Bool {
        guard let target = backend.resolve(window), backend.close(target) else { return false }
        for _ in 0..<20 {
            if !backend.isOpen(target, pid: window.pid) { return true }
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        }
        return false
    }
}
