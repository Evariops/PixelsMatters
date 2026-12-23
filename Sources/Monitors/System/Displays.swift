import AppKit
import CoreGraphics
import os

/// Public CoreGraphics calls: enumeration, resolution and arrangement.
enum Displays {
    /// Displays the app can act on: the active ones, plus the secondaries of a hardware mirror set, which
    /// `CGGetActiveDisplayList` leaves out although their brightness can still be set.
    static func controllableIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { id in
            CGDisplayIsActive(id) != 0 || (CGDisplayIsInMirrorSet(id) != 0 && CGDisplayIsAsleep(id) == 0)
        }
    }

    static func activeIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// True for a display that shows another one's picture: only its brightness is its own.
    static func isMirroring(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayMirrorsDisplay(display) != kCGNullDirectDisplay
    }

    static func name(of display: CGDirectDisplayID) -> String {
        if CGDisplayIsBuiltin(display) != 0 { return String(localized: "Built-in Display") }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }
        // A mirror's secondary has no screen of its own: its EDID name, as CoreDisplay localizes it.
        return screen?.localizedName ?? productName(of: display) ?? String(localized: "Display \(String(display))")
    }

    private static func productName(of display: CGDirectDisplayID) -> String? {
        guard let info = PrivateAPI.createInfoDictionary?(display)?.takeRetainedValue() as? [String: Any],
              let names = info["DisplayProductName"] as? [String: String] else { return nil }
        return names["en_US"] ?? names.values.sorted().first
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

    /// Reconfigurations block until the displays settle, a second or more: they run off the main thread, which
    /// also serves the brightness keys' event tap, and one at a time, each from the arrangement the previous one
    /// left. A mode asked for while another waits replaces it.
    private static let queue = DispatchQueue(label: "PixelsMatters.configuration", qos: .userInitiated)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastRequests: [CGDirectDisplayID: Int] = [:]

    /// Applies the mode, keeping the arrangement: the display's shared edge and its center along it stay in place.
    /// Only on the display the mode was picked for: macOS may have handed its ID to another one.
    /// Returns true when the mode was applied, or replaced by a later one before its turn.
    @MainActor
    static func apply(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Task<Bool, Never> {
        // Before the task: nothing says that two of them start in the order they were made.
        let request = newRequest(for: display)
        return Task {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: apply(mode, to: display, identity: identity, request: request)) }
            }
        }
    }

    /// The same, for when the app quits: returns once the displays have settled.
    @MainActor
    static func applyNow(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Bool {
        let request = newRequest(for: display)
        return queue.sync { apply(mode, to: display, identity: identity, request: request) }
    }

    private static func newRequest(for display: CGDirectDisplayID) -> Int {
        lock.withLock {
            let request = lastRequests[display, default: 0] + 1
            lastRequests[display] = request
            return request
        }
    }

    private static func apply(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String, request: Int) -> Bool {
        guard lock.withLock({ lastRequests[display] == request }) else { return true }
        let modes = modes(of: display)
        guard self.identity(of: display) == identity, let index = mode.index(in: modes.map(ModeInfo.init)) else {
            Log.display.error("\(mode.label, privacy: .public) is gone from display \(display)")
            return false
        }
        return switchMode(of: display, to: modes[index])
    }

    private static func switchMode(of display: CGDirectDisplayID, to mode: CGDisplayMode) -> Bool {
        let ids = activeIDs().filter { !isMirroring($0) }
        let bounds = Dictionary(uniqueKeysWithValues: ids.map { ($0, CGDisplayBounds($0)) })
        let size = CGSize(width: mode.width, height: mode.height)
        let origins = Arrangement.origins(after: display, takes: size, in: bounds, main: CGMainDisplayID())
        return configure("Mode \(mode.width)×\(mode.height) at \(mode.refreshRate) Hz on display \(display)") { config in
            let error = CGConfigureDisplayWithDisplayMode(config, display, mode, nil)
            guard error == .success else { return error }
            for (id, origin) in origins {
                let error = CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
                guard error == .success else { return error }
            }
            return .success
        }
    }

    /// The main display is the one at the origin of the global coordinate space:
    /// shift every display so that the chosen one lands on (0, 0).
    static func makeMain(_ display: CGDirectDisplayID) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let target = CGDisplayBounds(display).origin
                guard target != .zero else {
                    continuation.resume(returning: true)
                    return
                }
                continuation.resume(returning: configure("Main display \(display)") { config in
                    for id in activeIDs() where !isMirroring(id) {
                        let origin = CGDisplayBounds(id).origin
                        let error = CGConfigureDisplayOrigin(config, id, Int32(origin.x - target.x), Int32(origin.y - target.y))
                        guard error == .success else { return error }
                    }
                    return .success
                })
            }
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

/// Last-resort dimming for displays without hardware control: scales the gamma table in place before dimming,
/// which keeps any calibration.
@MainActor
enum SoftwareDimming {
    /// Below this, scaling the gamma leaves too little of the picture: most panels look switched off.
    static let minimum = 0.3

    struct GammaTable: Equatable {
        var red: [CGGammaValue]
        var green: [CGGammaValue]
        var blue: [CGGammaValue]

        func scaled(by factor: CGGammaValue) -> GammaTable {
            GammaTable(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
        }

        /// Equal up to the rounding a round trip through the display may add. A table dimmed by more than 1%
        /// differs by more than this from the one it came from.
        func isClose(to other: GammaTable) -> Bool {
            func close(_ a: [CGGammaValue], _ b: [CGGammaValue]) -> Bool {
                a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 0.005 }
            }
            return close(red, other.red) && close(green, other.green) && close(blue, other.blue)
        }
    }

    /// The table to scale: the one kept from before dimming while the display still shows ours, else the one in
    /// place, which ColorSync put back (a reconfiguration, another profile, another display behind the same ID).
    nonisolated static func original(current: GammaTable, kept: GammaTable?, applied: GammaTable?) -> GammaTable {
        guard let kept, let applied, current.isClose(to: applied) else { return current }
        return kept
    }

    private static var originals: [CGDirectDisplayID: GammaTable] = [:]
    private static var applied: [CGDirectDisplayID: GammaTable] = [:]

    /// False for displays without a gamma table, such as virtual ones (Sidecar, AirPlay).
    nonisolated static func canDim(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayGammaTableCapacity(display) > 0
    }

    static func apply(_ level: Double, to display: CGDirectDisplayID) {
        guard let current = table(of: display) else { return }
        let original = original(current: current, kept: originals[display], applied: applied[display])
        let factor = CGGammaValue(min(1, max(minimum, level)))
        let dimmed = original.scaled(by: factor)
        let error = CGSetDisplayTransferByTable(display, UInt32(dimmed.red.count), dimmed.red, dimmed.green, dimmed.blue)
        if error != .success {
            Log.display.error("Gamma dimming refused on display \(display): CGError \(error.rawValue)")
        }
        // Back to full brightness, the original is in place again: nothing to remember.
        originals[display] = factor < 1 ? original : nil
        applied[display] = factor < 1 ? dimmed : nil
    }

    private static func table(of display: CGDirectDisplayID) -> GammaTable? {
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 0 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success, count > 0 else { return nil }
        return GammaTable(red: Array(red.prefix(Int(count))), green: Array(green.prefix(Int(count))), blue: Array(blue.prefix(Int(count))))
    }
}
