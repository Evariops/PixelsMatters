import AppKit

/// How annotations look, drawn the same way on screen and into the capture: one color, one
/// size each, nothing to set.
enum Markup {
    /// Arrows and text: the red of macOS's own markup.
    static let ink = CGColor(srgbRed: 1, green: 0.231, blue: 0.188, alpha: 1)
    /// A highlighter's yellow, see-through so the text under it stays readable, on light and
    /// dark screens alike.
    static let marker = CGColor(srgbRed: 1, green: 0.839, blue: 0.039, alpha: 0.4)
    /// What hides a secret: opaque, and the same whatever it covers. Not a blur or a mosaic, which
    /// only spread the pixels under them: a blurred code or card number, in a font anyone can
    /// have, is read back by blurring every candidate the same way and keeping the closest.
    static let blackout = CGColor(gray: 0, alpha: 1)
    static var font: NSFont { .systemFont(ofSize: 20, weight: .bold) }
    /// The arrow's shaft at its widest, in points.
    static let shaftWidth: CGFloat = 4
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
        case let .blackout(rect), let .highlight(rect):
            rect
        case let .text(string, origin):
            CGRect(origin: origin, size: NSAttributedString(string: string, attributes: textAttributes).size())
                .insetBy(dx: -shadowMargin, dy: -shadowMargin)
        }
    }

    /// Draws `annotation` in `context`, whose user space is the screen's points from its
    /// top-left corner, y down, at the screen's scale.
    static func draw(_ annotation: Annotation, in context: CGContext, scale: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        switch annotation {
        case let .arrow(from, to):
            shadow(context, scale)
            context.addPath(arrowPath(from: from, to: to))
            context.setFillColor(ink)
            context.fillPath()
        case let .highlight(rect):
            context.setFillColor(marker)
            context.fill(rect)
        case let .blackout(rect):
            // No half-covered pixel along the edges, where what is under would show through.
            context.setShouldAntialias(false)
            context.setFillColor(blackout)
            context.fill(rect)
        case let .text(string, origin):
            shadow(context, scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            NSAttributedString(string: string, attributes: textAttributes).draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
        }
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
