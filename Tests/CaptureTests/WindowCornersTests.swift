import CoreGraphics
import Dispatch
import Testing

@testable import Capture

/// A gray capture, opaque as the frozen screen is.
private func capture(_ width: Int, _ height: Int) -> CGImage {
    let context = Composition.bitmap(width: width, height: height, space: CGColorSpace(name: CGColorSpace.sRGB)!)!
    context.setFillColor(CGColor(gray: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

/// A window alone, its corners rounded, as ScreenCaptureKit pictures one: see-through past them.
private func picture(_ width: Int, _ height: Int, radius: CGFloat, alpha: CGFloat = 1) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha))
    context.addPath(CGPath(
        roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerWidth: radius, cornerHeight: radius,
        transform: nil))
    context.fillPath()
    return context.makeImage()!
}

/// RGBA bytes of `image`, rows from the top.
private func bytes(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
}

private func alpha(_ bytes: [UInt8], width: Int, _ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }

@Suite("Window corners")
struct WindowCornersTests {
    let screen = CGSize(width: 1000, height: 800)

    private func window(_ frame: CGRect) -> ScreenWindow { ScreenWindow(id: 1, owner: 1, frame: frame) }

    private func selection(_ rect: CGRect, scale: CGFloat = 1) throws -> Selection {
        try #require(Selection(from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), in: screen, scale: scale))
    }

    @Test("past the window's corners the capture is see-through; everywhere else it keeps the screen's pixels")
    func cut() throws {
        let frame = CGRect(x: 100, y: 100, width: 200, height: 120)
        let corners = try #require(WindowCorners(picture: picture(200, 120, radius: 20)))
        let image = corners.cut(capture(200, 120), around: window(frame), selected: try selection(frame))
        let result = bytes(image)
        for (x, y) in [(0, 0), (199, 0), (0, 119), (199, 119), (2, 2)] {
            #expect(alpha(result, width: 200, x, y) == 0)
        }
        for (x, y) in [(100, 0), (0, 60), (30, 30), (199, 60), (100, 119)] {
            #expect(alpha(result, width: 200, x, y) == 255)
        }
        // The capture's gray, not the picture's red.
        let middle = Array(result[((60 * 200 + 100) * 4)...].prefix(3))
        #expect(middle[0] == middle[1] && middle[1] == middle[2] && middle[0] > 100)
    }

    @Test("a see-through window loses its corners alone")
    func translucent() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 120)
        let corners = try #require(WindowCorners(picture: picture(200, 120, radius: 20, alpha: 0.6)))
        let result = bytes(corners.cut(capture(200, 120), around: window(frame), selected: try selection(frame)))
        #expect(alpha(result, width: 200, 0, 0) == 0)
        #expect(alpha(result, width: 200, 25, 25) == 255)
        #expect(alpha(result, width: 200, 100, 60) == 255)
    }

    @Test("a window partly off the screen loses the corners that are on it")
    func offScreen() throws {
        // Its left 50 points are past the screen's edge.
        let frame = CGRect(x: -50, y: 100, width: 200, height: 120)
        let corners = try #require(WindowCorners(picture: picture(200, 120, radius: 20)))
        let result = bytes(corners.cut(capture(150, 120), around: window(frame), selected: try selection(frame)))
        #expect(alpha(result, width: 150, 0, 0) == 255)
        #expect(alpha(result, width: 150, 0, 119) == 255)
        #expect(alpha(result, width: 150, 149, 0) == 0)
        #expect(alpha(result, width: 150, 149, 119) == 0)
    }

    @Test("a picture of another size than the window's leaves the capture as it was")
    func mismatch() throws {
        let frame = CGRect(x: 100, y: 100, width: 200, height: 120)
        let corners = try #require(WindowCorners(picture: picture(180, 120, radius: 20)))
        let result = bytes(corners.cut(capture(200, 120), around: window(frame), selected: try selection(frame)))
        #expect(alpha(result, width: 200, 0, 0) == 255)
    }
}

@Suite("Deadline")
struct DeadlineTests {
    @Test("an answer in time is given; one that never comes is not waited for")
    func deadline() async {
        #expect(await Deadline.value(within: .seconds(30)) { 7 } == 7)
        let start = ContinuousClock.now
        let late: Int? = await Deadline.value(within: .milliseconds(20)) {
            // Deaf to cancellation, as ScreenCaptureKit can be.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 20) { continuation.resume(returning: 7) }
            }
        }
        #expect(late == nil)
        #expect(start.duration(to: .now) < .seconds(15))
    }
}
