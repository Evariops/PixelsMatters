import AppKit
import ApplicationServices
import CoreGraphics

enum Permission: String, Hashable {
    /// Window titles and thumbnails. Without it the switcher has nothing to show.
    case screenRecording
    /// Window-precise activation, focus tracking and the ⌘-Tab override.
    case accessibility
}

struct PermissionsState: Equatable {
    var screenRecording: Bool
    var accessibility: Bool
}

/// TCC checks and prompts. A Screen Recording grant reaches a new process only: macOS offers to
/// quit and reopen the app once it is given.
struct SystemPermissions {
    func currentState() -> PermissionsState {
        PermissionsState(
            screenRecording: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    /// The system prompt, which also lists the app in System Settings. macOS shows it once: a
    /// permission refused before can only be given in System Settings (`openSettings`).
    func request(_ permission: Permission) {
        switch permission {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            // `kAXTrustedCheckOptionPrompt` is a mutable C global, unusable under strict
            // concurrency; this is its value.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    /// System Settings › Privacy & Security, at the permission's list.
    func openSettings(for permission: Permission) {
        let anchor =
            switch permission {
            case .screenRecording: "Privacy_ScreenCapture"
            case .accessibility: "Privacy_Accessibility"
            }
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
