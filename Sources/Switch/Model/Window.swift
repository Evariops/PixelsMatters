/// `CGWindowID` and `pid_t`, kept as plain integers so this module needs no system framework.
typealias WindowID = UInt32
typealias ProcessID = Int32

/// A switchable window — the currency shared by enumeration, layout, rendering and
/// activation. Holds no live system handle, so it crosses threads freely.
struct WindowDescriptor: Identifiable, Equatable, Sendable {
    let id: WindowID
    let pid: ProcessID
    var appName: String
    var title: String
    /// Global frame in points, top-left origin (the CoreGraphics / Accessibility convention).
    var frame: Rect
    var isOnScreen: Bool
    /// The owning app is hidden (⌘H): its windows are off-screen but must stay reachable.
    var isHidden: Bool
    /// Shown on another Space than the current one.
    var isOnOtherSpace: Bool

    init(
        id: WindowID, pid: ProcessID, appName: String, title: String, frame: Rect,
        isOnScreen: Bool = true, isHidden: Bool = false, isOnOtherSpace: Bool = false
    ) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.isHidden = isHidden
        self.isOnOtherSpace = isOnOtherSpace
    }

    /// Width / height, with a 16:10 fallback for a degenerate frame.
    var aspectRatio: Float {
        let ratio = frame.aspectRatio
        return ratio > 0 ? ratio : 1.6
    }

    /// Whether the title says anything. An app may set a blank one on purpose (Ghostty's
    /// `title = " "`), and the window is still a user window.
    var hasReadableTitle: Bool { title.contains { !$0.isWhitespace } }

    /// What the tile header shows: the title, or the app name for an untitled or blank one.
    var label: String { hasReadableTitle ? title : appName }
}

/// One row of `CGWindowListCopyWindowInfo`, reduced to what the switcher reads.
struct CGWindowInfo: Equatable, Sendable {
    var windowID: WindowID
    var pid: ProcessID
    var layer: Int
    var bounds: Rect
    var isOnScreen: Bool
    var ownerName: String?
    var title: String?
    var alpha: Double
    /// Off screen but shown on another Space — which `CGWindowList` alone can't tell from a
    /// window its app ordered out.
    var isOnOtherSpace: Bool

    init(
        windowID: WindowID, pid: ProcessID, layer: Int = 0, bounds: Rect,
        isOnScreen: Bool = true, ownerName: String? = nil, title: String? = nil,
        alpha: Double = 1, isOnOtherSpace: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.isOnScreen = isOnScreen
        self.ownerName = ownerName
        self.title = title
        self.alpha = alpha
        self.isOnOtherSpace = isOnOtherSpace
    }
}

/// What one enumeration produced.
struct WindowSnapshot: Equatable, Sendable {
    /// Admitted windows: on-screen ones first, front to back, then the off-screen ones.
    var windows: [WindowDescriptor]
    /// Every window that exists, admitted or not — used to forget closed windows.
    var allIDs: Set<WindowID>
    /// The window the user is looking at: the front app's frontmost window, if any. It may
    /// be absent from `windows` (an untitled window is not admitted).
    var front: WindowID?
}

/// Which CoreGraphics windows are user windows. Applied to windows of regular (Dock) apps
/// only — the source drops background and accessory processes before this.
struct EnumerationFilter: Sendable {
    enum Rejection: String, Sendable {
        case layer, transparent, tooSmall, extremeAspect, untitled
    }

    /// Smallest accepted width and height, in points (tooltips, 1 px helper windows).
    var minimumSize: Float
    /// Widest accepted width/height ratio, either way (thin banners and strips).
    var maxAspectRatio: Float
    /// Untitled windows are mostly helpers (popovers, offscreen buffers). A blank title still
    /// counts: helpers have none at all, while a blank one was set on purpose (Ghostty's
    /// `title = " "`).
    var requireTitle: Bool

    init(minimumSize: Float = 60, maxAspectRatio: Float = 6, requireTitle: Bool = true) {
        self.minimumSize = minimumSize
        self.maxAspectRatio = maxAspectRatio
        self.requireTitle = requireTitle
    }

    /// Why `window` is not a user window, or `nil` when it is.
    func rejection(for window: CGWindowInfo, ignoringTitle: Bool = false) -> Rejection? {
        if window.layer != 0 { return .layer }
        if window.alpha <= 0.01 { return .transparent }
        let bounds = window.bounds
        if bounds.width < minimumSize || bounds.height < minimumSize { return .tooSmall }
        let ratio = bounds.aspectRatio
        if ratio > maxAspectRatio || ratio < 1 / maxAspectRatio { return .extremeAspect }
        if requireTitle, !ignoringTitle, (window.title ?? "").isEmpty { return .untitled }
        return nil
    }
}

enum WindowList {
    /// On-screen windows first, in `zOrder` (front to back), then everything else in its
    /// incoming order. `.optionOnScreenOnly` is the only `CGWindowList` query documented to be
    /// z-ordered; `.optionAll` interleaves off-screen windows arbitrarily. Stable on both sides.
    static func onScreenFirst(
        zOrder: [WindowID], entries: [CGWindowInfo]
    ) -> [CGWindowInfo] {
        var result: [CGWindowInfo] = []
        onScreenFirst(zOrder: zOrder, entries: entries, into: &result)
        return result
    }

    /// `onScreenFirst`, written into `result`'s storage. Plain scans rather than a rank
    /// table: the on-screen ids of every layer (menu bar and Dock included) are a hundred or
    /// so, and nothing is allocated.
    static func onScreenFirst(
        zOrder: [WindowID], entries: [CGWindowInfo], into result: inout [CGWindowInfo]
    ) {
        result.removeAll(keepingCapacity: true)
        for (position, id) in zOrder.enumerated() where !zOrder[..<position].contains(id) {
            for entry in entries where entry.windowID == id { result.append(entry) }
        }
        for entry in entries where !zOrder.contains(entry.windowID) { result.append(entry) }
    }

    /// Builds the snapshot from z-ordered `entries` (see `onScreenFirst`).
    static func snapshot(
        entries: [CGWindowInfo], hiddenPIDs: Set<ProcessID>, frontPID: ProcessID?,
        filter: EnumerationFilter
    ) -> WindowSnapshot {
        var snapshot = WindowSnapshot(windows: [], allIDs: [], front: nil)
        fill(
            &snapshot, entries: entries, hiddenPIDs: hiddenPIDs, frontPID: frontPID, filter: filter)
        return snapshot
    }

    /// `snapshot`, written into `snapshot`'s storage.
    static func fill(
        _ snapshot: inout WindowSnapshot, entries: [CGWindowInfo], hiddenPIDs: Set<ProcessID>,
        frontPID: ProcessID?, filter: EnumerationFilter
    ) {
        snapshot.windows.removeAll(keepingCapacity: true)
        snapshot.allIDs.removeAll(keepingCapacity: true)
        snapshot.allIDs.reserveCapacity(entries.count)
        for entry in entries {
            snapshot.allIDs.insert(entry.windowID)
            guard filter.rejection(for: entry) == nil else { continue }
            snapshot.windows.append(
                WindowDescriptor(
                    id: entry.windowID, pid: entry.pid, appName: entry.ownerName ?? "",
                    title: entry.title ?? "", frame: entry.bounds,
                    isOnScreen: entry.isOnScreen, isHidden: hiddenPIDs.contains(entry.pid),
                    isOnOtherSpace: entry.isOnOtherSpace))
        }
        snapshot.front = frontPID.flatMap { frontWindow(of: $0, in: entries, filter: filter) }
    }

    /// The frontmost on-screen window of `pid` in z-ordered `entries`. The title is not
    /// required: an untitled front window is still what the user is looking at.
    static func frontWindow(
        of pid: ProcessID, in entries: [CGWindowInfo], filter: EnumerationFilter
    ) -> WindowID? {
        frontEntry(of: pid, in: entries, filter: filter)?.windowID
    }

    /// `frontWindow`, with what was read of it.
    static func frontEntry(
        of pid: ProcessID, in entries: [CGWindowInfo], filter: EnumerationFilter
    ) -> CGWindowInfo? {
        entries.first {
            $0.pid == pid && $0.isOnScreen
                && filter.rejection(for: $0, ignoringTitle: true) == nil
        }
    }
}
