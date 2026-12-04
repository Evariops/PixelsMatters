import AppKit
import CoreGraphics
import os

/// Public CoreGraphics calls: enumeration and arrangement.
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
