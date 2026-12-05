/// The order in which windows were last focused, fed continuously by the focus tracker
/// (every app activation, every in-app window focus change, every Space change), by each
/// switcher open (the window in front) and by each activation the switcher commits.
///
/// The switcher lists windows most-recently-focused first. Windows never focused since
/// launch keep their incoming z-order after the focused ones. A logical clock keeps the
/// ordering deterministic; nothing is persisted, since `WindowID`s do not survive a reboot.
struct FocusHistory: Equatable, Sendable {
    private var stamps: [WindowID: UInt64] = [:]
    private var clock: UInt64 = 0

    init() {}

    mutating func note(_ id: WindowID) {
        clock += 1
        stamps[id] = clock
    }

    /// Seeds the history from the on-screen z-order at launch, so the very first open is
    /// already ordered. Front-to-back input; the front window ends up most recent.
    mutating func seed(frontToBack ids: [WindowID]) {
        for id in ids.reversed() { note(id) }
    }

    /// Drops a window that was closed. Apps may keep a closed window alive off screen, where
    /// it looks exactly like a window on another Space: forgetting it keeps it out of the
    /// switcher.
    mutating func forget(_ id: WindowID) {
        stamps[id] = nil
    }

    func contains(_ id: WindowID) -> Bool { stamps[id] != nil }

    /// The logical time `id` was last focused (diagnostics).
    func stamp(of id: WindowID) -> UInt64? { stamps[id] }

    /// Most-recently-focused first; windows never focused keep their incoming order after.
    func ordered(_ windows: [WindowDescriptor]) -> [WindowDescriptor] {
        var result: [WindowDescriptor] = []
        order(windows, into: &result) { _ in true }
        return result
    }

    /// Replaces `result` with `windows` in switcher order — most-recently-focused first, then
    /// the never-focused ones that pass `admitsUnfocused`, in their incoming order — reusing
    /// `result`'s storage.
    func order(
        _ windows: [WindowDescriptor], into result: inout [WindowDescriptor],
        admitsUnfocused: (WindowDescriptor) -> Bool
    ) {
        result.removeAll(keepingCapacity: true)
        for window in windows where stamps[window.id] != nil { result.append(window) }
        // Every stamp is distinct: no tie to break, so stability doesn't matter.
        result.sort { stamps[$0.id, default: 0] > stamps[$1.id, default: 0] }
        for window in windows where stamps[window.id] == nil && admitsUnfocused(window) {
            result.append(window)
        }
    }

    /// Forgets windows that no longer exist. Ids are recycled by the window server, so this
    /// also keeps a new window from inheriting a dead one's rank.
    mutating func prune(keeping alive: Set<WindowID>) {
        guard stamps.keys.contains(where: { !alive.contains($0) }) else { return }
        stamps = stamps.filter { alive.contains($0.key) }
    }
}
