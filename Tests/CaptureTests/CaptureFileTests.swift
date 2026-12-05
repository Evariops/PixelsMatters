import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Capture

@Suite("Saving")
struct CaptureFileTests {
    let paris = TimeZone(identifier: "Europe/Paris")!
    /// 2026-12-05 21:52:03 in Paris.
    let date = Date(timeIntervalSince1970: 1_796_503_923)

    @Test("named after the local date and time, as macOS names its screenshots")
    func name() {
        #expect(CaptureFile.name(for: date, timeZone: paris) == "Capture 2026-12-05 at 21.52.03.png")
        #expect(CaptureFile.name(for: date, attempt: 3, timeZone: paris) == "Capture 2026-12-05 at 21.52.03 (3).png")
    }

    @Test("creates the folder, and never overwrites a capture of the same second")
    func save() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "PixelsMattersTests-\(UUID().uuidString)/Nested/Captures", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }

        let first = try CaptureFile.save(Data([1]), in: folder, date: date, timeZone: paris)
        let second = try CaptureFile.save(Data([2]), in: folder, date: date, timeZone: paris)

        #expect(first.lastPathComponent == "Capture 2026-12-05 at 21.52.03.png")
        #expect(second.lastPathComponent == "Capture 2026-12-05 at 21.52.03 (2).png")
        #expect(try Data(contentsOf: first) == Data([1]))
        #expect(try Data(contentsOf: second) == Data([2]))
        // Nothing written aside is left in the folder, hidden or not.
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names.sorted() == [first.lastPathComponent, second.lastPathComponent].sorted())
    }

    @Test("a folder that can't be written throws")
    func unwritable() {
        let folder = URL(filePath: "/System/PixelsMattersTests", directoryHint: .isDirectory)
        #expect(throws: (any Error).self) { try CaptureFile.save(Data([1]), in: folder, date: date) }
    }

    @Test("the PNG keeps the pixels and says the screen's density")
    func png() throws {
        let context = try #require(CGContext(
            data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let image = try #require(context.makeImage())

        let data = try #require(PNG.data(for: image, scale: 2))

        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 6)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 4)
        #expect(properties[kCGImagePropertyDPIWidth] as? Double == 144)
        #expect(properties[kCGImagePropertyProfileName] as? String == "Display P3")
    }
}
