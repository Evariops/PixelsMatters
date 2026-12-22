import CoreGraphics
import Foundation

/// A window on a screen as it froze.
struct ScreenWindow: Equatable, Sendable {
    let id: CGWindowID
    /// The process it belongs to.
    let owner: pid_t
    /// In the screen's points from its top-left corner. Whole, not cut to the screen: a window's
    /// top may be on the display above.
    let frame: CGRect
}

/// The windows on one screen as it froze, to pick one by its edges: a click there captures the
/// window, marks included, as a drag around it would.
struct ScreenWindows: Equatable, Sendable {
    /// Front to back.
    let windows: [ScreenWindow]

    /// How far down from a window's top edge the pointer picks it, in points: a title bar, or
    /// the tab strip or toolbar that takes its place.
    static let titleBand: CGFloat = 32

    /// How far in from a window's other edges the pointer picks it, in points.
    static let edgeBand: CGFloat = 16

    /// Narrower or shorter than this, in points, a window is left out: a sliver, not a window
    /// anyone means to capture.
    static let minimumSize: CGFloat = 40

    static let none = ScreenWindows(windows: [])

    init(windows: [ScreenWindow]) {
        self.windows = windows
    }

    /// The ordinary windows (layer 0, seen, not slivers) among `rows`, the rows of
    /// `CGWindowListCopyWindowInfo` front to back, that reach the display at `display`, in
    /// global coordinates from the top-left corner of the main display.
    init(rows: [[String: Any]], display: CGRect) {
        windows = rows.compactMap { row in
            guard (row[kCGWindowLayer as String] as? Int) == 0,
                (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let id = row[kCGWindowNumber as String] as? Int,
                let owner = row[kCGWindowOwnerPID as String] as? Int,
                let bounds = row[kCGWindowBounds as String].flatMap(Self.rect(from:)),
                bounds.width >= Self.minimumSize, bounds.height >= Self.minimumSize,
                bounds.intersects(display)
            else { return nil }
            return ScreenWindow(
                id: CGWindowID(truncatingIfNeeded: id), owner: pid_t(truncatingIfNeeded: owner),
                frame: bounds.offsetBy(dx: -display.minX, dy: -display.minY))
        }
    }

    /// The window whose edge is under `point`, in the screen's points: the frontmost window
    /// there, when `point` is in its title bar or near another of its edges. An edge hidden under
    /// another window picks nothing; so does the middle of a window, left to drags, and a window
    /// that another covers.
    func window(byEdgeAt point: CGPoint) -> ScreenWindow? {
        guard let index = windows.firstIndex(where: { $0.frame.contains(point) }) else { return nil }
        let frame = windows[index].frame
        let isOnEdge =
            point.y - frame.minY < Self.titleBand || frame.maxY - point.y < Self.edgeBand
            || point.x - frame.minX < Self.edgeBand || frame.maxX - point.x < Self.edgeBand
        return isOnEdge && !isCovered(at: index) ? windows[index] : nil
    }

    /// Whether another window hides a part of this one. The capture is cut from the frozen
    /// screen: it would show that window too, in a picture meant to be of this one alone. A sheet
    /// or a dialog of the same app, inside the window, is a part of it.
    private func isCovered(at index: Int) -> Bool {
        let window = windows[index]
        return windows[..<index].contains { front in
            // Side by side, or a point over each other as tiled windows can be.
            let shared = front.frame.intersection(window.frame)
            guard !shared.isNull, shared.width > 1, shared.height > 1 else { return false }
            return front.owner != window.owner || !window.frame.contains(front.frame)
        }
    }

    private static func rect(from value: Any) -> CGRect? {
        (value as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
    }
}
