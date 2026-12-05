import Carbon.HIToolbox
import Foundation
import Shared

/// What "Copy Diagnostics" reports. Nothing leaves the Mac unless the user pastes it, and no
/// window title is included.
@MainActor
final class Diagnostics {
    var hotkeyRegistration = "none"
    var lastActivation = "—"
    var activationFailures = 0

    func report(
        version: String, permissions: PermissionsState, hotkey: String, windows: [String]
    ) -> String {
        """
        PixelsMatters \(version), Switch
        Screen Recording: \(permissions.screenRecording ? "granted" : "missing")
        Accessibility: \(permissions.accessibility ? "granted" : "missing")
        Trigger: \(hotkey)  registration: \(hotkeyRegistration)
        Secure input active: \(IsSecureEventInputEnabled())
        Last activation: \(lastActivation)
        Activation failures: \(activationFailures)

        Windows of regular apps (front to back), and whether the switcher shows them:
        \(windows.joined(separator: "\n"))
        """
    }

    /// One line per window with the reason it is shown or not.
    static func describe(
        _ entries: [CGWindowInfo], filter: EnumerationFilter,
        isMember: (CGWindowInfo) -> Bool
    ) -> [String] {
        entries.map { entry in
            let verdict =
                if let rejection = filter.rejection(for: entry) {
                    "hidden: \(rejection.rawValue)"
                } else if isMember(entry) {
                    "shown"
                } else {
                    "hidden: ordered out by its app, not focused since launch"
                }
            let size = "\(Int(entry.bounds.width))×\(Int(entry.bounds.height))"
            let titled = (entry.title ?? "").isEmpty ? "untitled" : "titled"
            let place =
                entry.isOnScreen ? "on-screen" : entry.isOnOtherSpace ? "other-Space" : "off-screen"
            return "#\(entry.windowID) \(entry.ownerName ?? "?") (pid \(entry.pid)) layer "
                + "\(entry.layer) \(size) \(place) alpha \(entry.alpha) \(titled) → \(verdict)"
        }
    }
}
