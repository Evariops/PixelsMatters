import CoreGraphics
import CoreImage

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
            Markup.draw(annotation, in: context, screen: screen)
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

enum Blur {
    /// How strongly a mark blurs, in points: in proportion to its smaller side, so that text as
    /// tall as the mark can't be read, however big. Bounded, to stay quick while it is dragged.
    static func radius(for rect: CGRect) -> CGFloat {
        min(max(min(rect.width, rect.height) * 0.4, Markup.blurRadius), maxRadius)
    }

    static let maxRadius: CGFloat = 40

    /// The screen's pixels under `rect`, in its points, blurred, the screen's edges included;
    /// nil if Core Image fails. Blurring only what the mark covers keeps it to a few
    /// milliseconds, while it is dragged and in the capture alike.
    static func patch(of screen: FrozenScreen, in rect: CGRect) -> CGImage? {
        let scale = screen.scale
        let left = (rect.minX * scale).rounded(), top = (rect.minY * scale).rounded()
        let width = (rect.maxX * scale).rounded() - left, height = (rect.maxY * scale).rounded() - top
        guard width > 0, height > 0 else { return nil }
        let input = CIImage(cgImage: screen.image)
        // Core Image counts from the bottom.
        let area = CGRect(x: left, y: input.extent.height - top - height, width: width, height: height)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius(for: rect) * scale)
        let image = context.createCGImage(output, from: area, format: .BGRA8, colorSpace: screen.drawingSpace)
        if image == nil { Log.capture.error("Blur failed: the area is grayed out instead") }
        return image
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
}
