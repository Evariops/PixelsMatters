import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PNG {
    /// The image as a PNG, in its own color space (the display's), marked with the screen's
    /// density: 144 dpi on a Retina screen, so that apps show it at the size it had on screen.
    static func data(for image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        let dpi = 72 * scale
        let properties = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
