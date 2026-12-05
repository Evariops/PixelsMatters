import AppKit

/// How annotations look, drawn the same way on screen and into the capture: one color, one
/// size each, nothing to set.
enum Markup {
    /// Arrows and text: the red of macOS's own markup.
    static let ink = CGColor(srgbRed: 1, green: 0.231, blue: 0.188, alpha: 1)
    /// A highlighter's yellow, see-through so the text under it stays readable, on light and
    /// dark screens alike.
    static let marker = CGColor(srgbRed: 1, green: 0.839, blue: 0.039, alpha: 0.4)
    /// Where a blur couldn't be made: opaque, so that what it covers stays hidden.
    static let blurFallback = CGColor(gray: 0.5, alpha: 1)
    static var font: NSFont { .systemFont(ofSize: 20, weight: .bold) }
    /// The arrow's shaft at its widest, in points.
    static let shaftWidth: CGFloat = 4
    /// The least a blur mark blurs, in points; larger marks blur more (`Blur.radius`).
    static let blurRadius: CGFloat = 10
    /// Room around a mark for its shadow, in points.
    static let shadowMargin: CGFloat = 4

    static var textAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor(cgColor: ink) ?? .systemRed]
    }

    /// From the tail, thin, to the head's tip at `to`. The head keeps its size on long arrows
    /// and shrinks on short ones.
    static func arrowPath(from start: CGPoint, to end: CGPoint) -> CGPath {
        let length = hypot(end.x - start.x, end.y - start.y)
        let headLength = min(shaftWidth * 4.5, length * 0.6)
        let headHalf = headLength * 0.48
        let half = min(shaftWidth / 2, headHalf * 0.5)
        let neck = length - headLength
        let transform = CGAffineTransform(translationX: start.x, y: start.y)
            .rotated(by: atan2(end.y - start.y, end.x - start.x))
        let path = CGMutablePath()
        path.addLines(
            between: [
                CGPoint(x: 0, y: -half * 0.4), CGPoint(x: neck, y: -half), CGPoint(x: neck, y: -headHalf),
                CGPoint(x: length, y: 0), CGPoint(x: neck, y: headHalf), CGPoint(x: neck, y: half),
                CGPoint(x: 0, y: half * 0.4),
            ], transform: transform)
        path.closeSubpath()
        return path
    }

    /// Where a mark draws, in screen points, shadow included.
    static func bounds(of annotation: Annotation) -> CGRect {
        switch annotation {
        case let .arrow(from, to):
            arrowPath(from: from, to: to).boundingBoxOfPath.insetBy(dx: -shadowMargin, dy: -shadowMargin)
        case let .blur(rect), let .highlight(rect):
            rect
        case let .text(string, origin):
            CGRect(origin: origin, size: NSAttributedString(string: string, attributes: textAttributes).size())
                .insetBy(dx: -shadowMargin, dy: -shadowMargin)
        }
    }

    /// Draws `annotation` in `context`, whose user space is the screen's points from its
    /// top-left corner, y down, at the screen's scale.
    static func draw(_ annotation: Annotation, in context: CGContext, screen: FrozenScreen) {
        context.saveGState()
        defer { context.restoreGState() }
        switch annotation {
        case let .arrow(from, to):
            shadow(context, screen.scale)
            context.addPath(arrowPath(from: from, to: to))
            context.setFillColor(ink)
            context.fillPath()
        case let .highlight(rect):
            context.setFillColor(marker)
            context.fill(rect)
        case let .blur(rect):
            drawBlur(Blur.patch(of: screen, in: rect), in: rect, context: context)
        case let .text(string, origin):
            shadow(context, screen.scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            NSAttributedString(string: string, attributes: textAttributes).draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// The blurred pixels of a blur mark, or, without them, an opaque gray: what the mark covers
    /// is hidden either way.
    static func drawBlur(_ patch: CGImage?, in rect: CGRect, context: CGContext) {
        guard let patch else {
            context.setFillColor(blurFallback)
            context.fill(rect)
            return
        }
        drawUpright(patch, in: rect, context: context)
    }

    /// An image the right way up in a context whose y axis points down.
    static func drawUpright(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    /// A soft shadow under red marks, so they stand out of any screen. Shadows ignore the
    /// transform: their size is given in pixels.
    private static func shadow(_ context: CGContext, _ pixelScale: CGFloat) {
        context.setShadow(
            offset: CGSize(width: 0, height: -pixelScale), blur: 3 * pixelScale, color: CGColor(gray: 0, alpha: 0.45))
    }
}
