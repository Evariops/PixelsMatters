import AppKit
import CoreGraphics
import os

/// Public CoreGraphics calls: enumeration, resolution and arrangement.
enum Displays {
    static func activeIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    static func name(of display: CGDirectDisplayID) -> String {
        if CGDisplayIsBuiltin(display) != 0 { return "Built-in Display" }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }
        return screen?.localizedName ?? "Display \(display)"
    }

    /// Key for what is remembered per display: vendor, model and serial number. Many monitors report serial 0;
    /// for those, the port they are on tells two identical ones apart.
    static func identity(of display: CGDirectDisplayID) -> String {
        let serial = CGDisplaySerialNumber(display)
        let key = "\(CGDisplayVendorNumber(display)).\(CGDisplayModelNumber(display)).\(serial)"
        guard serial == 0, let location = DDCDiscovery.framebufferPath(of: display) else { return key }
        return "\(key)@\(location)"
    }

    /// The display under the mouse pointer.
    static func underPointer() -> CGDirectDisplayID? {
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// All modes, including the HiDPI ones that macOS hides without this option.
    static func modes(of display: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
    }

    @discardableResult
    static func apply(_ mode: CGDisplayMode, to display: CGDirectDisplayID) -> Bool {
        configure("Mode \(mode.width)×\(mode.height) at \(mode.refreshRate) Hz on display \(display)") {
            CGConfigureDisplayWithDisplayMode($0, display, mode, nil)
        }
    }

    /// The main display is the one at the origin of the global coordinate space:
    /// shift every display so that the chosen one lands on (0, 0).
    @discardableResult
    static func makeMain(_ display: CGDirectDisplayID) -> Bool {
        let target = CGDisplayBounds(display).origin
        guard target != .zero else { return true }
        return configure("Main display \(display)") { config in
            for id in activeIDs() where CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay {
                let origin = CGDisplayBounds(id).origin
                let error = CGConfigureDisplayOrigin(config, id, Int32(origin.x - target.x), Int32(origin.y - target.y))
                guard error == .success else { return error }
            }
            return .success
        }
    }

    private static func configure(_ change: String, _ body: (CGDisplayConfigRef) -> CGError) -> Bool {
        var config: CGDisplayConfigRef?
        var error = CGBeginDisplayConfiguration(&config)
        if error == .success, let config {
            error = body(config)
            if error == .success {
                error = CGCompleteDisplayConfiguration(config, .permanently)
            } else {
                CGCancelDisplayConfiguration(config)
            }
        }
        if error != .success {
            Log.display.error("\(change, privacy: .public) failed: CGError \(error.rawValue)")
        }
        return error == .success
    }
}

extension ModeInfo {
    init(_ mode: CGDisplayMode) {
        self.init(
            id: mode.ioDisplayModeID,
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            ioFlags: mode.ioFlags,
            isUsable: mode.isUsableForDesktopGUI()
        )
    }
}

/// Hardware brightness through DisplayServices: the built-in panel and Apple displays.
enum DisplayServicesBrightness {
    /// Nil when DisplayServices cannot drive this display: other monitors, and some reference presets.
    static func level(of display: CGDirectDisplayID) -> Double? {
        guard PrivateAPI.canChangeBrightness?(display) == true, let get = PrivateAPI.getBrightness else { return nil }
        var value: Float = 0
        guard get(display, &value) == 0 else { return nil }
        return Double(value)
    }

    static func set(_ level: Double, on display: CGDirectDisplayID) -> Bool {
        PrivateAPI.setBrightness?(display, Float(level)) == 0
    }
}

/// Last-resort dimming for displays without hardware control: scales the current gamma table,
/// which keeps any calibration. macOS restores the tables when the app quits.
@MainActor
enum SoftwareDimming {
    /// Below this, scaling the gamma leaves too little of the picture: most panels look switched off.
    static let minimum = 0.3

    private typealias GammaTable = (red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue])
    private static var originalTables: [CGDirectDisplayID: GammaTable] = [:]

    /// False for displays without a gamma table, such as virtual ones (Sidecar, AirPlay).
    nonisolated static func canDim(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayGammaTableCapacity(display) > 0
    }

    static func apply(_ level: Double, to display: CGDirectDisplayID) {
        guard let table = originalTable(of: display) else { return }
        let factor = CGGammaValue(min(1, max(minimum, level)))
        let red = table.red.map { $0 * factor }
        let green = table.green.map { $0 * factor }
        let blue = table.blue.map { $0 * factor }
        let error = CGSetDisplayTransferByTable(display, UInt32(red.count), red, green, blue)
        if error != .success {
            Log.display.error("Gamma dimming refused on display \(display): CGError \(error.rawValue)")
        }
        // Back to full brightness: the next dimming starts from the table in place then, which follows a new
        // color profile, or another display behind the same ID.
        if factor == 1 { originalTables[display] = nil }
    }

    /// The display went away.
    static func forget(_ display: CGDirectDisplayID) {
        originalTables[display] = nil
    }

    /// Captured before any dimming, so that re-applying after a reconfiguration never compounds.
    private static func originalTable(of display: CGDirectDisplayID) -> GammaTable? {
        if let table = originalTables[display] { return table }
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 0 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success, count > 0 else { return nil }
        let table = (Array(red.prefix(Int(count))), Array(green.prefix(Int(count))), Array(blue.prefix(Int(count))))
        originalTables[display] = table
        return table
    }
}
