enum ActivationOutcome: Sendable, Equatable {
    /// The window is focused.
    case activated
    /// The app came forward but window focus could not be confirmed (no Accessibility
    /// permission, or a window that couldn't be told from its app's others).
    case bestEffort
    case failed
    /// Superseded by another activation or an open: stopped where it was.
    case cancelled
}

/// The platform steps activation is made of, behind a seam so their order is testable.
/// `Target` is the resolved window handle (an `AXUIElement` in production): resolved once
/// per call and never stored.
protocol WindowActivating: Sendable {
    associatedtype Target
    /// Shows the app if it is hidden (⌘H).
    func unhideApp(_ pid: ProcessID)
    /// The window among its app's windows on the current Space(s), the only ones Accessibility
    /// lists (see `WindowMatching`). Strict, both its title and its place must match; otherwise
    /// a window that moved, or whose title changed since the enumeration, is still found.
    func resolve(_ window: WindowDescriptor, strict: Bool) -> Target?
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
    /// Whether the window still exists for its app (minimised counts; closed does not), or
    /// `nil` when the app doesn't answer.
    func isOpen(_ target: Target, pid: ProcessID) -> Bool?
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
    /// de-minimise animation. A cancelled task stops polling, and activates nothing more.
    func activate(_ window: WindowDescriptor) async -> ActivationOutcome {
        guard !Task.isCancelled else { return .cancelled }
        backend.unhideApp(window.pid)
        let resolved: Backend.Target?
        if window.isOnOtherSpace {
            // Accessibility lists only the current Space's windows: any window it lists here
            // is another one, however alike.
            if let recalled = backend.recall(window) {
                resolved = recalled
            } else {
                resolved = await reachSpace(of: window)
            }
        } else {
            resolved = backend.resolve(window, strict: false)
        }
        guard !Task.isCancelled else { return .cancelled }
        guard let target = resolved else {
            return backend.activateApp(window.pid) ? .bestEffort : .failed
        }
        if backend.isMinimized(target) { backend.unminimize(target) }
        let raised = backend.raise(target)
        let appActivated = backend.activateApp(window.pid)
        for attempt in 0..<attempts {
            if backend.isFocused(target, pid: window.pid) { return .activated }
            guard attempt < attempts - 1 else { break }
            guard !Task.isCancelled else { return .cancelled }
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
    /// Strictly: the system may land on another Space of the app, with other windows.
    private func reachSpace(of window: WindowDescriptor) async -> Backend.Target? {
        guard !Task.isCancelled, !backend.hasWindowsHere(window.pid),
            backend.activateLikeDock(window.pid)
        else { return nil }
        for _ in 0..<spaceAttempts {
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
            guard !Task.isCancelled else { return nil }
            if let target = backend.resolve(window, strict: true) { return target }
        }
        return nil
    }

    /// Presses the window's own close button and waits up to 500 ms for the window to go.
    /// `false` when it stays — the app asked to save first, or showed a confirmation — or
    /// when the window can't be told for certain from its app's others: closing one that
    /// merely sits where it was is not an option. A window on another Space is never listed
    /// here, so whatever matches it is another — a twin, same title, same place: refused.
    func close(_ window: WindowDescriptor) async -> Bool {
        guard !window.isOnOtherSpace, let target = backend.resolve(window, strict: true),
            backend.close(target)
        else { return false }
        for _ in 0..<20 {
            // No answer is not an answer: only a window seen gone is closed.
            if backend.isOpen(target, pid: window.pid) == false { return true }
            guard !Task.isCancelled else { return false }
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        }
        return false
    }
}
