import CoreGraphics
import CoreImage

/// One screen as it was frozen when the shortcut was pressed.
struct FrozenScreen: Sendable {
    let display: CGDirectDisplayID
    /// Every pixel of the screen, in its color space.
    let image: CGImage
    /// The screen's size in points.
    let size: CGSize
    var scale: CGFloat { size.width > 0 ? CGFloat(image.width) / size.width : 1 }
}

/// What the capture is made of: the frozen screen, the area chosen, and the marks on it.
struct Composition: Sendable {
    let screen: FrozenScreen
    let selection: Selection
    let annotations: [Annotation]
    /// The whole screen blurred, when a mark needs it.
    let blurred: CGImage?

    /// The area's pixels as they were, with the marks on top. Without marks, the frozen pixels
    /// themselves, untouched.
    func image() -> CGImage? {
        let scale = screen.scale
        let pixels = CGRect(
            x: (selection.rect.minX * scale).rounded(), y: (selection.rect.minY * scale).rounded(),
            width: CGFloat(selection.pixelWidth), height: CGFloat(selection.pixelHeight))
        let visible = annotations.filter { Markup.bounds(of: $0).intersects(selection.rect) }
        guard !visible.isEmpty else { return screen.image.cropping(to: pixels) }
        let colorSpace = screen.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: selection.pixelWidth, height: selection.pixelHeight, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Screen points from the top-left corner, y down, as the marks are kept.
        context.translateBy(x: 0, y: pixels.height)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -selection.rect.minX, y: -selection.rect.minY)
        Markup.drawUpright(screen.image, in: CGRect(origin: .zero, size: screen.size), context: context)
        for annotation in visible {
            Markup.draw(annotation, in: context, pixelScale: scale, screen: screen.size, blurred: blurred)
        }
        return context.makeImage()
    }
}

enum Blur {
    /// The whole image blurred, edges included: blurring it once lets every blur mark show a
    /// part of it, while it is drawn and in the capture alike.
    static func image(of image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(output, from: input.extent, format: .BGRA8, colorSpace: colorSpace)
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
}
