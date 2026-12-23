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

/// A 120 × 80 pt screen at 2x, as ScreenCaptureKit gives one (BGRA, no alpha, Display P3), every
/// pixel unlike its neighbors and its mirror: a flipped or shifted picture can't pass for it.
private func noisyScreen() -> FrozenScreen {
    let width = 240, height = 160
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    var seed: UInt64 = 99
    for i in stride(from: 0, to: bytes.count, by: 4) {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[i] = UInt8(truncatingIfNeeded: seed >> 33)
        bytes[i + 1] = UInt8(truncatingIfNeeded: seed >> 41)
        bytes[i + 2] = UInt8(truncatingIfNeeded: seed >> 49)
    }
    let context = CGContext(
        data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    return FrozenScreen(display: 1, image: context.makeImage()!, size: CGSize(width: 120, height: 80))
}

/// RGBA bytes of `image`, rows from the top, in its own color space: nothing converted.
private func pixels(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .none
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
        #expect(Tool(key: "B") == .blackout)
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

    @Test("a mark that draws nothing is empty")
    func emptyMarks() {
        let point = CGPoint(x: 30, y: 30)
        #expect(Annotation.arrow(from: point, to: CGPoint(x: 31, y: 31)).isEmpty)
        #expect(!Annotation.arrow(from: point, to: CGPoint(x: 40, y: 30)).isEmpty)
        #expect(Annotation.blackout(.zero).isEmpty)
        #expect(Annotation.highlight(CGRect(x: 1, y: 1, width: 0, height: 10)).isEmpty)
        #expect(!Annotation.highlight(CGRect(x: 1, y: 1, width: 0.5, height: 0.5)).isEmpty)
        #expect(Annotation.text("", origin: point).isEmpty)
    }

    @Test("without marks, the capture is the frozen pixels of the area, the right way up")
    func plainCrop() throws {
        let noisy = noisyScreen()
        let selection = try #require(
            Selection(from: CGPoint(x: 40, y: 10), to: CGPoint(x: 70, y: 30), in: noisy.size, scale: 2))
        let image = try #require(Composition(screen: noisy, selection: selection, annotations: []).image())
        #expect(image.width == 60)
        #expect(image.height == 40)
        let source = pixels(noisy.image), crop = pixels(image)
        for (x, y) in [(0, 0), (59, 0), (0, 39), (59, 39), (31, 17)] {
            #expect(pixel(crop, width: 60, x: x, y: y) == pixel(source, width: 240, x: 80 + x, y: 20 + y))
        }
    }

    @Test("with a mark, every pixel away from it is still the frozen one")
    func markedBackgroundIsExact() throws {
        let noisy = noisyScreen()
        // A half-point origin, off-center: any shift or flip would show.
        let selection = try #require(
            Selection(from: CGPoint(x: 10.5, y: 7), to: CGPoint(x: 97, y: 61.5), in: noisy.size, scale: 2))
        let plain = try #require(Composition(screen: noisy, selection: selection, annotations: []).image())
        let marked = try #require(Composition(
            screen: noisy, selection: selection, annotations: [.highlight(CGRect(x: 12, y: 8, width: 4, height: 4))]
        ).image())
        #expect(plain.width == marked.width && plain.height == marked.height)
        let a = pixels(plain), b = pixels(marked)
        // The mark, in the capture's pixels: x from (12 - 10.5) × 2, y from (8 - 7) × 2, 8 wide.
        var outside = 0, inside = 0
        for y in 0..<plain.height {
            for x in 0..<plain.width where pixel(a, width: plain.width, x: x, y: y) != pixel(b, width: plain.width, x: x, y: y) {
                if (3..<11).contains(x) && (2..<10).contains(y) { inside += 1 } else { outside += 1 }
            }
        }
        #expect(outside == 0)
        #expect(inside == 64)
    }

    @Test("a capture with marks is opaque, like the screen: no alpha in the PNG")
    func opaque() throws {
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.highlight(CGRect(x: 1, y: 1, width: 4, height: 4))]
        ).image())
        #expect(image.alphaInfo == .noneSkipFirst)
    }

    @Test("a screen in a color space Quartz can't draw into still takes marks")
    func deepScreen() throws {
        let context = try #require(CGContext(
            data: nil, width: 240, height: 160, bitsPerComponent: 16, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                | CGBitmapInfo.floatComponents.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        let deep = FrozenScreen(display: 1, image: try #require(context.makeImage()), size: CGSize(width: 120, height: 80))
        let selection = try #require(Selection(from: .zero, to: CGPoint(x: 120, y: 80), in: deep.size, scale: 2))
        let image = Composition(
            screen: deep, selection: selection,
            annotations: [.highlight(CGRect(x: 1, y: 1, width: 4, height: 4)), .blackout(CGRect(x: 20, y: 20, width: 40, height: 20))]
        ).image()
        #expect(image?.width == 240)
    }

    @Test("a mark outside the area leaves the capture untouched")
    func markOutside() throws {
        let selection = try #require(
            Selection(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 20, y: 20), in: screen.size, scale: 2))
        let marked = Composition(
            screen: screen, selection: selection, annotations: [.highlight(CGRect(x: 60, y: 30, width: 10, height: 10))])
        let plain = Composition(screen: screen, selection: selection, annotations: [])
        #expect(pixels(try #require(marked.image())) == pixels(try #require(plain.image())))
    }

    @Test("a highlight tints its area yellow, and only its area")
    func highlight() throws {
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.highlight(CGRect(x: 10, y: 10, width: 20, height: 10))]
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
            screen: screen, selection: whole, annotations: [.arrow(from: CGPoint(x: 5, y: 10), to: CGPoint(x: 45, y: 10))]
        ).image())
        let bytes = pixels(image)
        let shaft = pixel(bytes, width: 200, x: 50, y: 20)
        #expect(shaft.r > 200 && shaft.g < 120 && shaft.b < 120)
        // Mirrored, it would be at y = 40 pt.
        let mirror = pixel(bytes, width: 200, x: 50, y: 80)
        #expect(mirror == (255, 255, 255))
    }

    @Test("a blackout covers every pixel of its area, and only its area")
    func blackout() throws {
        let noisy = noisyScreen()
        let selection = try #require(Selection(from: .zero, to: CGPoint(x: 120, y: 80), in: noisy.size, scale: 2))
        let image = try #require(Composition(
            screen: noisy, selection: selection, annotations: [.blackout(CGRect(x: 20.5, y: 20, width: 40, height: 20))]
        ).image())
        let source = pixels(noisy.image), bytes = pixels(image)
        var uncovered = 0, changed = 0
        for y in 0..<160 {
            for x in 0..<240 {
                let p = pixel(bytes, width: 240, x: x, y: y)
                if (41..<121).contains(x), (40..<80).contains(y) {
                    if p != (0, 0, 0) { uncovered += 1 }
                } else if p != pixel(source, width: 240, x: x, y: y) {
                    changed += 1
                }
            }
        }
        #expect(uncovered == 0)
        #expect(changed == 0)
    }

    /// The point of the mark: two secrets under it give the same capture, so no capture tells
    /// which was there. A blur, however strong, fails this.
    @Test("what a blackout covers leaves no trace in the capture")
    func blackoutKeepsNothing() throws {
        let mark = CGRect(x: 10, y: 10, width: 60, height: 20)
        func capture(of secret: String) throws -> [UInt8] {
            let context = try #require(Composition.bitmap(
                width: 160, height: 80, space: CGColorSpace(name: CGColorSpace.displayP3)!))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 80))
            context.translateBy(x: 0, y: 80)
            context.scaleBy(x: 2, y: -2)
            Markup.draw(.text(secret, origin: CGPoint(x: 14, y: 8)), in: context, scale: 2)
            let screen = FrozenScreen(
                display: 1, image: try #require(context.makeImage()), size: CGSize(width: 80, height: 40))
            #expect(Set(pixels(screen.image)).count > 2)
            let selection = try #require(Selection(from: mark.origin, to: CGPoint(x: mark.maxX, y: mark.maxY), in: screen.size, scale: 2))
            return pixels(try #require(Composition(screen: screen, selection: selection, annotations: [.blackout(mark)]).image()))
        }
        #expect(try capture(of: "1234") == capture(of: "9876"))
    }

    /// On an edge between two pixels, a drawn rectangle would be see-through there.
    @Test("a blackout off the pixel grid lets nothing show through its edges")
    func blackoutOffGrid() throws {
        let context = try #require(Composition.bitmap(width: 40, height: 40, space: CGColorSpace(name: CGColorSpace.sRGB)!))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        Markup.draw(.blackout(CGRect(x: 10.3, y: 10.3, width: 10.4, height: 10.4)), in: context, scale: 1)
        let bytes = pixels(try #require(context.makeImage()))
        let shades = Set((0..<1600).map { bytes[$0 * 4] })
        #expect(shades == [0, 255])
    }

    @Test("text is drawn from its origin, in red")
    func text() throws {
        let image = try #require(Composition(
            screen: screen, selection: whole, annotations: [.text("WW", origin: CGPoint(x: 4, y: 2))]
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
