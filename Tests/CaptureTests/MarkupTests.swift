import CoreGraphics
import Testing

@testable import Capture

/// A 100 × 50 pt screen at 2x: the left half white, the right half a black and white checker.
private func frozenScreen() -> FrozenScreen {
    let context = CGContext(
        data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    for x in 100..<200 {
        for y in 0..<100 where (x + y).isMultiple(of: 2) {
            context.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return FrozenScreen(display: 1, image: context.makeImage()!, size: CGSize(width: 100, height: 50))
}

/// RGBA bytes of `image`, rows from the top.
private func pixels(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
}

private func pixel(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
    let i = (y * width + x) * 4
    return (bytes[i], bytes[i + 1], bytes[i + 2])
}

@Suite("Markup")
struct MarkupTests {
    let screen = frozenScreen()
    let whole = Selection(from: .zero, to: CGPoint(x: 100, y: 50), in: CGSize(width: 100, height: 50), scale: 2)!

    @Test("each tool has its letter, in either case")
    func keys() {
        #expect(Tool(key: "a") == .arrow)
        #expect(Tool(key: "B") == .blur)
        #expect(Tool(key: "s") == .select)
        #expect(Tool(key: "x") == nil)
        #expect(Set(Tool.allCases.map(\.key)).count == Tool.allCases.count)
    }

    @Test("an arrow ends at its tip, and a short one keeps its head inside its length")
    func arrow() {
        let long = Markup.arrowPath(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 10)).boundingBoxOfPath
        #expect(abs(long.maxX - 110) < 0.01)
        #expect(abs(long.minX - 10) < 0.01)
        let short = Markup.arrowPath(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 15, y: 10)).boundingBoxOfPath
        #expect(short.width <= 5.01)
        #expect(short.height < long.height)
    }

    @Test("without marks, the capture is the frozen pixels themselves")
    func plainCrop() throws {
        let selection = try #require(
            Selection(from: CGPoint(x: 40, y: 10), to: CGPoint(x: 70, y: 30), in: screen.size, scale: 2))
        let image = try #require(Composition(screen: screen, selection: selection, annotations: [], blurred: nil).image())
        #expect(image.width == 60)
        #expect(image.height == 40)
        let expected = try #require(screen.image.cropping(to: CGRect(x: 80, y: 20, width: 60, height: 40)))
        #expect(pixels(image) == pixels(expected))
    }

    @Test("a mark outside the area leaves the capture untouched")
    func markOutside() throws {
        let selection = try #require(
            Selection(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 20, y: 20), in: screen.size, scale: 2))
        let marked = Composition(
            screen: screen, selection: selection, annotations: [.highlight(CGRect(x: 60, y: 30, width: 10, height: 10))],
            blurred: nil)
        let plain = Composition(screen: screen, selection: selection, annotations: [], blurred: nil)
        #expect(pixels(try #require(marked.image())) == pixels(try #require(plain.image())))
    }

    @Test("a highlight tints its area yellow, and only its area")
    func highlight() throws {
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.highlight(CGRect(x: 10, y: 10, width: 20, height: 10))],
            blurred: nil
        ).image())
        let bytes = pixels(image)
        let inside = pixel(bytes, width: 200, x: 40, y: 30)
        #expect(inside.r > 240 && inside.g > 200 && inside.b < 200)
        let outside = pixel(bytes, width: 200, x: 10, y: 80)
        #expect(outside == (255, 255, 255))
    }

    @Test("an arrow is drawn in red along its shaft, the right way up")
    func arrowDrawn() throws {
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.arrow(from: CGPoint(x: 5, y: 10), to: CGPoint(x: 45, y: 10))],
            blurred: nil
        ).image())
        let bytes = pixels(image)
        let shaft = pixel(bytes, width: 200, x: 50, y: 20)
        #expect(shaft.r > 200 && shaft.g < 120 && shaft.b < 120)
        // Mirrored, it would be at y = 40 pt.
        let mirror = pixel(bytes, width: 200, x: 50, y: 80)
        #expect(mirror == (255, 255, 255))
    }

    @Test("a blur evens out its area and leaves the rest sharp")
    func blur() throws {
        let blurred = try #require(Blur.image(of: screen.image, radius: Markup.blurRadius * screen.scale))
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.blur(CGRect(x: 70, y: 10, width: 20, height: 30))],
            blurred: blurred
        ).image())
        let bytes = pixels(image)
        // The checker averages to gray inside (blurred in linear light, so lighter than 128):
        // neighbors no longer alternate black and white.
        let a = pixel(bytes, width: 200, x: 160, y: 50), b = pixel(bytes, width: 200, x: 161, y: 50)
        #expect(abs(Int(a.r) - Int(b.r)) < 30)
        #expect(a.r > 60 && a.r < 230)
        // Outside, the checker is intact.
        let c = pixel(bytes, width: 200, x: 120, y: 90), d = pixel(bytes, width: 200, x: 121, y: 90)
        #expect(abs(Int(c.r) - Int(d.r)) > 200)
    }

    @Test("text is drawn from its origin, in red")
    func text() throws {
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.text("WW", origin: CGPoint(x: 4, y: 2))], blurred: nil
        ).image())
        let bytes = pixels(image)
        var red = 0
        for y in 0..<100 {
            for x in 0..<100 {
                let p = pixel(bytes, width: 200, x: x, y: y)
                if p.r > 200, p.g < 120 { red += 1 }
            }
        }
        #expect(red > 100)
        // Nothing far below the line.
        let below = pixel(bytes, width: 200, x: 20, y: 90)
        #expect(below == (255, 255, 255))
    }
}
