import CoreGraphics
import Foundation

/// The windows on one screen as it froze, to pick one by its edges: a click there captures the
/// window, marks included, as a drag around it would.
struct ScreenWindows: Equatable, Sendable {
    /// Front to back, in the screen's points from its top-left corner. Whole, not cut to the
    /// screen: a window's top may be on the display above.
    let frames: [CGRect]

    /// How far down from a window's top edge the pointer picks it, in points: a title bar, or
    /// the tab strip or toolbar that takes its place.
    static let titleBand: CGFloat = 32

    /// How far in from a window's other edges the pointer picks it, in points.
    static let edgeBand: CGFloat = 16

    /// Narrower or shorter than this, in points, a window is left out: a sliver, not a window
    /// anyone means to capture.
    static let minimumSize: CGFloat = 40

    static let none = ScreenWindows(frames: [])

    init(frames: [CGRect]) {
        self.frames = frames
    }

    /// The ordinary windows (layer 0, seen, not slivers) among `rows`, the rows of
    /// `CGWindowListCopyWindowInfo` front to back, that reach the display at `display`, in
    /// global coordinates from the top-left corner of the main display.
    init(rows: [[String: Any]], display: CGRect) {
        frames = rows.compactMap { row in
            guard (row[kCGWindowLayer as String] as? Int) == 0,
                (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let bounds = row[kCGWindowBounds as String].flatMap(Self.rect(from:)),
                bounds.width >= Self.minimumSize, bounds.height >= Self.minimumSize,
                bounds.intersects(display)
            else { return nil }
            return bounds.offsetBy(dx: -display.minX, dy: -display.minY)
        }
    }

    /// The window whose edge is under `point`, in the screen's points: the frontmost window
    /// there, when `point` is in its title bar or near another of its edges. An edge hidden under
    /// another window picks nothing; so does the middle of a window, left to drags.
    func window(byEdgeAt point: CGPoint) -> CGRect? {
        guard let front = frames.first(where: { $0.contains(point) }) else { return nil }
        let isOnEdge =
            point.y - front.minY < Self.titleBand || front.maxY - point.y < Self.edgeBand
            || point.x - front.minX < Self.edgeBand || front.maxX - point.x < Self.edgeBand
        return isOnEdge ? front : nil
    }

    private static func rect(from value: Any) -> CGRect? {
        (value as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
    }
}
