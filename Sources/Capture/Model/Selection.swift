import CoreGraphics

/// The area a drag covers on one screen, as captured: in the screen's points from its top-left
/// corner, edges on the pixel grid, inside the screen.
struct Selection: Equatable, Sendable {
    let rect: CGRect
    /// Pixels per point on that screen.
    let scale: CGFloat

    /// How far the pointer must travel before a press becomes a drag, in points: less is a
    /// click, which selects nothing.
    static let dragThreshold: CGFloat = 3

    /// Below this on both sides, in points, a selection is taken for a slip of the pointer when
    /// marks are on the screen: capturing it would throw them away.
    static let slipSize: CGFloat = 8

    /// The rectangle between `start` and `end`, whichever way the drag went, clamped to a
    /// screen of `size` points and snapped outward to whole pixels. Nil when it is narrower
    /// than a pixel either way.
    init?(from start: CGPoint, to end: CGPoint, in size: CGSize, scale: CGFloat) {
        guard scale > 0 else { return nil }
        func pixels(_ value: CGFloat, limit: CGFloat, rounding rule: FloatingPointRoundingRule) -> CGFloat {
            min(max((value * scale).rounded(rule), 0), (limit * scale).rounded(.down))
        }
        let left = pixels(min(start.x, end.x), limit: size.width, rounding: .down)
        let right = pixels(max(start.x, end.x), limit: size.width, rounding: .up)
        let top = pixels(min(start.y, end.y), limit: size.height, rounding: .down)
        let bottom = pixels(max(start.y, end.y), limit: size.height, rounding: .up)
        guard right > left, bottom > top else { return nil }
        rect = CGRect(x: left / scale, y: top / scale, width: (right - left) / scale, height: (bottom - top) / scale)
        self.scale = scale
    }

    var pixelWidth: Int { Int((rect.width * scale).rounded()) }
    var pixelHeight: Int { Int((rect.height * scale).rounded()) }

    /// Too small to be meant, should marks be lost with it.
    var isSlip: Bool { max(rect.width, rect.height) < Self.slipSize }

    /// Whether the pointer went far enough from where it was pressed to start a selection.
    static func isDrag(from start: CGPoint, to end: CGPoint) -> Bool {
        max(abs(end.x - start.x), abs(end.y - start.y)) >= dragThreshold
    }
}
