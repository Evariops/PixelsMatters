import ApplicationServices
import CoreGraphics

enum Permission {
    /// Window titles and thumbnails. Without it the switcher has nothing to show.
    case screenRecording
    /// Window-precise activation, focus tracking and the ⌘-Tab override.
    case accessibility
}

struct PermissionsState: Equatable {
    var screenRecording: Bool
    var accessibility: Bool

    var needsSetup: Bool { !screenRecording }
}

/// TCC checks and prompts. Screen Recording is only re-read by a new process, hence the
/// menu's "Relaunch" after granting it.
struct SystemPermissions {
    func currentState() -> PermissionsState {
        PermissionsState(
            screenRecording: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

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
}
