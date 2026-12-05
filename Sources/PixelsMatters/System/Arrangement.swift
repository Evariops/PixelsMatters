import CoreGraphics

/// Keeps the arrangement of System Settings › Displays when a display changes size.
///
/// CoreGraphics keeps a resized display's top-left corner where it was, so the display grows or shrinks by its
/// right and bottom edges, then macOS moves it just enough to touch its neighbor again. Resize a few times and the
/// edge the pointer crosses can shrink to a few points. Here, the edge a display shares with its neighbor stays in
/// place, and so does its center along that edge: resizing back and forth lands where it started, give or take
/// the point a center on a half point rounds to.
enum Arrangement {
    /// The shortest shared edge left after a resize, as a share of the shorter of the two sides: below it, the
    /// display slides along its neighbor until they share that much.
    static let minimumContact = 0.25

    enum Side: Equatable {
        case left, right, above, below
    }

    /// New origins, in global coordinates, for the displays that move when `display` takes `size`: the display
    /// itself, or the ones attached to it when it is the main display, which stays at (0, 0).
    static func origins(
        after display: CGDirectDisplayID, takes size: CGSize, in bounds: [CGDirectDisplayID: CGRect], main: CGDirectDisplayID
    ) -> [CGDirectDisplayID: CGPoint] {
        guard let old = bounds[display], old.size != size else { return [:] }

        if display == main {
            let resized = CGRect(origin: old.origin, size: size)
            var origins: [CGDirectDisplayID: CGPoint] = [:]
            for (id, other) in bounds where id != display {
                guard let side = side(of: other, against: old) else { continue }
                // The neighbor follows the main display's edge, and its center the main display's center.
                let shift = CGPoint(x: (size.width - old.width) / 2, y: (size.height - old.height) / 2)
                let moved = attached(other, on: side, to: resized, keeping: CGPoint(x: other.midX + shift.x, y: other.midY + shift.y))
                if moved.origin != other.origin { origins[id] = moved.origin }
            }
            return origins
        }

        // The neighbor the display shares the longest edge with, the main display on a tie.
        let neighbors = bounds.compactMap { id, other -> (id: CGDirectDisplayID, frame: CGRect, side: Side, contact: Double)? in
            guard id != display, let side = side(of: old, against: other) else { return nil }
            return (id, other, side, contact(old, other, on: side))
        }
        guard let anchor = neighbors.max(by: { ($0.contact, $0.id == main ? 1 : 0) < ($1.contact, $1.id == main ? 1 : 0) }) else {
            return [:]
        }
        let resized = attached(
            CGRect(origin: old.origin, size: size), on: anchor.side, to: anchor.frame, keeping: CGPoint(x: old.midX, y: old.midY)
        )
        return resized.origin == old.origin ? [:] : [display: resized.origin]
    }

    /// Where `frame` lies against `neighbor`, when they touch.
    static func side(of frame: CGRect, against neighbor: CGRect) -> Side? {
        let touchesVertically = frame.minY < neighbor.maxY && frame.maxY > neighbor.minY
        let touchesHorizontally = frame.minX < neighbor.maxX && frame.maxX > neighbor.minX
        if abs(frame.minX - neighbor.maxX) < 1, touchesVertically { return .right }
        if abs(frame.maxX - neighbor.minX) < 1, touchesVertically { return .left }
        // Global coordinates grow downward.
        if abs(frame.minY - neighbor.maxY) < 1, touchesHorizontally { return .below }
        if abs(frame.maxY - neighbor.minY) < 1, touchesHorizontally { return .above }
        return nil
    }

    /// Length of the shared edge.
    private static func contact(_ frame: CGRect, _ neighbor: CGRect, on side: Side) -> Double {
        switch side {
        case .left, .right: min(frame.maxY, neighbor.maxY) - max(frame.minY, neighbor.minY)
        case .above, .below: min(frame.maxX, neighbor.maxX) - max(frame.minX, neighbor.minX)
        }
    }

    /// `frame` against `neighbor` on `side`, centered on `center` along the shared edge, then slid along it until
    /// they share at least the minimum contact.
    private static func attached(_ frame: CGRect, on side: Side, to neighbor: CGRect, keeping center: CGPoint) -> CGRect {
        var result = frame
        switch side {
        case .right, .left:
            result.origin.x = side == .right ? neighbor.maxX : neighbor.minX - frame.width
            result.origin.y = slide(center.y - frame.height / 2, length: frame.height, along: neighbor.minY, neighbor.maxY)
        case .below, .above:
            result.origin.y = side == .below ? neighbor.maxY : neighbor.minY - frame.height
            result.origin.x = slide(center.x - frame.width / 2, length: frame.width, along: neighbor.minX, neighbor.maxX)
        }
        return CGRect(origin: CGPoint(x: result.origin.x.rounded(), y: result.origin.y.rounded()), size: frame.size)
    }

    /// The start of a segment of `length` from `start`, moved the least so that it overlaps `low...high` by the
    /// minimum contact.
    private static func slide(_ start: Double, length: Double, along low: Double, _ high: Double) -> Double {
        let needed = min(length, high - low) * minimumContact
        // Overlap = min(start + length, high) - max(start, low) must reach `needed`.
        let earliest = low + needed - length
        let latest = high - needed
        return min(max(start, earliest), latest)
    }
}
