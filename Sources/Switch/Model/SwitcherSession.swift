import Shared

/// The switcher's interaction core: which windows are shown, in what order, where, which one
/// is selected, and what every input means. A pure value — the host (overlay or lab) feeds it
/// snapshots and inputs and carries out the returned `Effect`s with the system.
///
/// Opening is synchronous: the host enumerates, calls `open`, and shows the result in the
/// same turn, so the gesture state and the visible switcher can never disagree.
struct SwitcherSession: Sendable {
    /// What the host must do with the system after an input.
    enum Effect: Sendable, Equatable {
        case none
        /// Enumerate and call `open(_:viewport:reverse:)`.
        case open(reverse: Bool)
        /// Activate `selectedWindow`, then close.
        case activate
        case close
        /// Close this window (its own close button), keeping the switcher open.
        case closeWindow(WindowID)
        /// Quit every app shown, then close: the armed "Quit All" button was clicked again.
        case quitAll
    }

    private(set) var isVisible = false
    /// The shown windows, in display order.
    private(set) var windows: [WindowDescriptor] = []
    /// One tile per entry of `windows`.
    private(set) var layout = Layout.empty
    /// Index into `windows`, or `-1` when there is nothing to select.
    private(set) var selection = -1
    private(set) var focus = FocusHistory()
    /// Bumped at every open, so asynchronous work can tell its session was superseded.
    private(set) var openCount = 0
    /// The "Quit All" button was clicked once: a second click quits. Any other input, or the
    /// host's timeout (`disarmQuitAll`), disarms it.
    private(set) var isQuitAllArmed = false

    /// Points of trackpad travel per selection step. A mouse wheel counts in lines: one line,
    /// one step.
    static let scrollStep: Float = 40

    private var machine = HoldToCycleMachine()
    private var scroll = ScrollAccumulator(stepDistance: scrollStep)
    private var viewport = Rect.zero
    private var config = LayoutConfig.default

    init() {}

    var isOpen: Bool { machine.isOpen }

    var selectedWindow: WindowDescriptor? {
        windows.indices.contains(selection) ? windows[selection] : nil
    }

    /// `selectedWindow?.id`, without copying the descriptor.
    var selectedID: WindowID? {
        windows.indices.contains(selection) ? windows[selection].id : nil
    }

    /// Whether an admitted window belongs in the switcher: anything on screen or on another
    /// Space, any window of a hidden app, and any window focused since launch — which covers
    /// minimized windows. Other off-screen windows are left out: their app ordered them out
    /// (helpers, or closed windows it keeps alive).
    func isMember(_ window: WindowDescriptor) -> Bool {
        Self.admitsUnfocused(window) || focus.contains(window.id)
    }

    private static func admitsUnfocused(_ window: WindowDescriptor) -> Bool {
        window.isOnScreen || window.isOnOtherSpace || window.isHidden
    }

    // MARK: Focus

    mutating func noteFocus(_ id: WindowID) { focus.note(id) }

    /// The window was closed: it no longer qualifies while off screen.
    mutating func noteClosed(_ id: WindowID) { focus.forget(id) }

    mutating func seedFocus(frontToBack ids: [WindowID]) { focus.seed(frontToBack: ids) }

    // MARK: Lifecycle

    /// Shows `snapshot`, most-recently-focused first. The selection starts on the previous
    /// window (the one before the window in front), or on the last one for a reverse open.
    /// Returns `false` when nothing qualifies, or when the viewport has no room for the tiles —
    /// the host then closes instead of showing.
    @discardableResult
    mutating func open(
        _ snapshot: WindowSnapshot, viewport: Rect, config: LayoutConfig = .default,
        reverse: Bool = false
    ) -> Bool {
        if !machine.isOpen { machine.forceOpen() }
        isQuitAllArmed = false
        if let front = snapshot.front { focus.note(front) }
        // An empty set means the enumeration failed: keep the history rather than wipe it.
        if !snapshot.allIDs.isEmpty { focus.prune(keeping: snapshot.allIDs) }
        self.viewport = viewport
        self.config = config
        focus.order(snapshot.windows, into: &windows, admitsUnfocused: Self.admitsUnfocused)
        scroll.reset()
        openCount += 1
        isVisible = true
        relayout()
        if windows.isEmpty {
            selection = -1
        } else if reverse {
            selection = windows.count - 1
        } else if windows[0].id == snapshot.front, windows.count > 1 {
            selection = 1
        } else {
            selection = 0
        }
        return !windows.isEmpty && layout.tiles.count == windows.count
    }

    mutating func close() {
        machine.reset()
        isQuitAllArmed = false
        isVisible = false
        // Emptied, not released: the next open refills the same storage.
        windows.removeAll(keepingCapacity: true)
        layout.clear()
        selection = -1
    }

    mutating func resize(viewport: Rect) {
        self.viewport = viewport
        relayout()
    }

    /// Drops a window whose close went through. Returns `false` when that emptied the switcher.
    mutating func removeWindow(id: WindowID) -> Bool {
        let selected = selectedID
        focus.forget(id)
        windows.removeAll { $0.id == id }
        relayout()
        restoreSelection(selected)
        return !windows.isEmpty
    }

    /// Folds a fresh enumeration in mid-session, keeping the selection on the same window.
    mutating func reconcile(_ snapshot: WindowSnapshot) {
        guard isVisible else { return }
        let selected = selectedID
        focus.order(snapshot.windows, into: &windows, admitsUnfocused: Self.admitsUnfocused)
        relayout()
        restoreSelection(selected)
    }

    // MARK: Inputs

    /// The trigger fired while `modifiers` were held (the configured hotkey, or `⌘` for the
    /// ⌘-Tab override). Opens when closed, cycles when open.
    mutating func trigger(with modifiers: KeyModifiers, reverse: Bool = false) -> Effect {
        isQuitAllArmed = false
        return apply(machine.trigger(with: modifiers, reverse: reverse))
    }

    mutating func navigation(_ key: NavigationKey) -> Effect {
        isQuitAllArmed = false
        return apply(machine.navigation(key))
    }

    mutating func disarmQuitAll() { isQuitAllArmed = false }

    mutating func modifiersChanged(_ current: KeyModifiers) -> Effect {
        apply(machine.modifiersChanged(current))
    }

    mutating func scrollBy(_ delta: Float) -> Effect {
        guard isVisible else { return .none }
        let steps = scroll.feed(delta)
        if steps != 0 {
            isQuitAllArmed = false
            cycle(by: steps)
        }
        return .none
    }

    /// A click in layout space: a close button closes that window, a tile (thumbnail or its
    /// header) activates it, "Quit All" arms then quits, the card between tiles does nothing,
    /// outside dismisses. `displayed` is the geometry as drawn (the selected tile enlarged),
    /// when it differs.
    mutating func click(at point: SIMD2<Float>, displayed: [Tile]? = nil) -> Effect {
        guard isVisible else { return .none }
        let armed = isQuitAllArmed
        isQuitAllArmed = false
        switch hit(point, displayed) {
        case .quitAllButton:
            if armed { return .quitAll }
            isQuitAllArmed = true
            return .none
        case .closeButton(let index): return .closeWindow(windows[index].id)
        case .tile(let index):
            selection = index
            return .activate
        case .panel: return .none
        case nil: return .close
        }
    }

    /// The pointer moved over the switcher: the tile under it becomes the selection, as if
    /// reached with the keyboard.
    mutating func hover(at point: SIMD2<Float>, displayed: [Tile]? = nil) {
        guard isVisible else { return }
        switch hit(point, displayed) {
        case .tile(let index), .closeButton(let index): selection = index
        case .quitAllButton, .panel, nil: break
        }
    }

    private func hit(_ point: SIMD2<Float>, _ displayed: [Tile]?) -> Layout.Hit? {
        let tiles = displayed.flatMap { $0.count == layout.tiles.count ? $0 : nil }
        return Layout.hitTest(
            point, tiles: tiles ?? layout.tiles, panel: layout.panel,
            button: layout.quitAllButton, front: selection)
    }

    // MARK: Private

    private mutating func apply(_ intent: HoldToCycleMachine.Intent) -> Effect {
        switch intent {
        case .none: return .none
        case .open(let reverse): return .open(reverse: reverse)
        case .selectNext: cycle(by: 1)
        case .selectPrevious: cycle(by: -1)
        case .move(let direction):
            if isVisible { selection = layout.neighbor(of: selection, direction) }
        case .activate: return .activate
        case .cancel: return .close
        }
        return .none
    }

    private mutating func cycle(by steps: Int) {
        guard isVisible, !windows.isEmpty else { return }
        let count = windows.count
        selection = ((selection + steps) % count + count) % count
    }

    private mutating func relayout() {
        guard isVisible else {
            layout.clear()
            return
        }
        let windows = self.windows
        layout.update(count: windows.count, viewport: viewport, config: config) {
            windows[$0].aspectRatio
        }
    }

    private mutating func restoreSelection(_ id: WindowID?) {
        if let id, let index = windows.firstIndex(where: { $0.id == id }) {
            selection = index
        } else {
            selection = windows.isEmpty ? -1 : min(max(selection, 0), windows.count - 1)
        }
    }
}
