import CoreGraphics

/// The corners of a captured window. The capture is a rectangle cut from the frozen screen, and
/// the window's corners are rounded: what shows past them is whatever was behind the window. They
/// are made see-through, as macOS's own window captures have them.
///
/// The shape is the window's own, from a picture of it alone: its corners aren't the same from one
/// window to the next, and nothing says what they are. Of that picture, only the shape is used:
/// the capture keeps the pixels that were on screen.
struct WindowCorners: Sendable {
    /// How much of each pixel of the window is the window, rows from the top.
    private let coverage: [UInt8]
    let width: Int
    let height: Int

    /// The side of the square looked at in each corner, in points: past the largest radius macOS
    /// gives a window.
    static let side: CGFloat = 40

    init?(coverage: [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, coverage.count == width * height else { return nil }
        self.coverage = coverage
        self.width = width
        self.height = height
    }

    /// The shape of the window in `picture`, taken without its shadow.
    init?(picture: CGImage) {
        let width = picture.width, height = picture.height
        var coverage = [UInt8](repeating: 0, count: width * height)
        let isDrawn = coverage.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        self.init(coverage: coverage, width: width, height: height)
    }

    /// `image`, the capture of `window` through `selection`, with its corners cut; as it was when
    /// this shape isn't that window's.
    func cut(_ image: CGImage, around window: ScreenWindow, selected selection: Selection) -> CGImage {
        let scale = selection.scale
        func pixels(_ value: CGFloat) -> Int { Int((value * scale).rounded()) }
        guard width == pixels(window.frame.width), height == pixels(window.frame.height) else { return image }
        let origin = (x: pixels(window.frame.minX - selection.rect.minX), y: pixels(window.frame.minY - selection.rect.minY))
        return cut(image, origin: origin, scale: scale) ?? image
    }

    /// `image`, the capture of the window, with what lies past the window's corners see-through.
    /// `origin`: where the window's top-left corner is in it, in pixels: negative for a window
    /// that starts above or left of the screen, whose hidden corners the capture doesn't have.
    /// Nil if it can't be drawn.
    func cut(_ image: CGImage, origin: (x: Int, y: Int), scale: CGFloat) -> CGImage? {
        guard let space = image.colorSpace,
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            let data = context.data
        else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let side = min(Int((Self.side * scale).rounded()), width / 2, height / 2)
        guard side > 0 else { return context.makeImage() }
        for (left, top) in [(true, true), (false, true), (true, false), (false, false)] {
            // A see-through window (a terminal's) isn't whole even in its middle: what counts is
            // how much less of it there is in the corner.
            let whole = coverage(x: left ? side - 1 : width - side, y: top ? side - 1 : height - side)
            guard whole > 0 else { continue }
            for row in 0..<side {
                for column in 0..<side {
                    let x = left ? column : width - 1 - column, y = top ? row : height - 1 - row
                    let kept = min(255, Int(coverage(x: x, y: y)) * 255 / Int(whole))
                    let imageX = x + origin.x, imageY = y + origin.y
                    guard kept < 255, (0..<image.width).contains(imageX), (0..<image.height).contains(imageY)
                    else { continue }
                    let pixel = imageY * context.bytesPerRow + imageX * 4
                    for channel in 0..<4 {
                        bytes[pixel + channel] = UInt8(Int(bytes[pixel + channel]) * kept / 255)
                    }
                }
            }
        }
        return context.makeImage()
    }

    private func coverage(x: Int, y: Int) -> UInt8 { coverage[y * width + x] }
}
