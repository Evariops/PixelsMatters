import CoreGraphics

/// One screen as it was frozen when the shortcut was pressed.
struct FrozenScreen: Sendable {
    let display: CGDirectDisplayID
    /// Every pixel of the screen, in its color space.
    let image: CGImage
    /// The screen's size in points.
    let size: CGSize
    /// Its windows at that moment, read with the pixels.
    var windows = ScreenWindows.none
    var scale: CGFloat { size.width > 0 ? CGFloat(image.width) / size.width : 1 }

    /// The screen's color space when a bitmap can be drawn in it, Display P3 otherwise (an
    /// extended range, a profile Quartz can't draw into).
    var drawingSpace: CGColorSpace {
        if let space = image.colorSpace, Composition.bitmap(width: 1, height: 1, space: space) != nil { return space }
        return CGColorSpace(name: CGColorSpace.displayP3)!
    }
}

/// What the capture is made of: the frozen screen, the area chosen, and the marks on it.
struct Composition: Sendable {
    let screen: FrozenScreen
    let selection: Selection
    let annotations: [Annotation]

    /// The area's pixels as they were, with the marks on top. Without marks, the frozen pixels
    /// themselves, untouched.
    func image() -> CGImage? {
        let scale = screen.scale
        let pixels = CGRect(
            x: (selection.rect.minX * scale).rounded(), y: (selection.rect.minY * scale).rounded(),
            width: CGFloat(selection.pixelWidth), height: CGFloat(selection.pixelHeight))
        let visible = annotations.filter { Markup.bounds(of: $0).intersects(selection.rect) }
        guard !visible.isEmpty else { return screen.image.cropping(to: pixels) }
        guard let context = Self.bitmap(width: selection.pixelWidth, height: selection.pixelHeight, space: screen.drawingSpace)
        else { return nil }
        // Screen points from the top-left corner, y down, as the marks are kept.
        context.translateBy(x: 0, y: pixels.height)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -selection.rect.minX, y: -selection.rect.minY)
        Markup.drawUpright(screen.image, in: CGRect(origin: .zero, size: screen.size), context: context)
        for annotation in visible {
            Markup.draw(annotation, in: context, scale: scale)
        }
        return context.makeImage()
    }

    /// Opaque, as the screen is: no alpha channel for the PNG to carry.
    static func bitmap(width: Int, height: Int, space: CGColorSpace) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }
}
