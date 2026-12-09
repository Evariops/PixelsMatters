import AppKit
import ApplicationServices
import CoreGraphics

package enum Permission: String, Hashable, Sendable {
    /// Window titles and thumbnails for Switch, the pixels themselves for Capture.
    case screenRecording
    /// Window-precise activation, focus tracking and the ⌘-Tab override.
    case accessibility
}

package struct PermissionsState: Equatable, Sendable {
    package var screenRecording: Bool
    package var accessibility: Bool

    package init(screenRecording: Bool, accessibility: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
    }
}

/// TCC checks and prompts. A Screen Recording grant reaches a new process only: macOS offers to
/// quit and reopen the app once it is given.
package struct SystemPermissions {
    package init() {}

    package func currentState() -> PermissionsState {
        PermissionsState(
            screenRecording: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    /// The system prompt, which also lists the app in System Settings. macOS shows it once: a
    /// permission refused before can only be given in System Settings (`openSettings`).
    func prompt(_ permission: Permission) {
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

    /// The system prompt the first time, System Settings afterwards. One record for the whole
    /// app, whichever module asks: Screen Recording is one grant for Switch and Capture.
    @MainActor
    package func request(_ permission: Permission, defaults: UserDefaults = .standard) {
        if Self.requested.contains(permission) {
            openSettings(for: permission)
            return
        }
        Self.requested.insert(permission)
        // Prompts only if macOS never asked this app (a new signature is a new app).
        prompt(permission)
        // Asked in an earlier launch: macOS won't prompt again, System Settings is the way.
        var asked = Set(defaults.stringArray(forKey: Self.askedKey) ?? [])
        // Before Capture, Switch kept this record alone.
        asked.formUnion(defaults.stringArray(forKey: Self.legacyAskedKey) ?? [])
        if asked.contains(permission.rawValue) {
            openSettings(for: permission)
        } else {
            asked.insert(permission.rawValue)
            defaults.set(asked.sorted(), forKey: Self.askedKey)
        }
    }

    /// Asked for since the app opened: the user may have given it in System Settings already.
    @MainActor package static func wasRequested(_ permission: Permission) -> Bool {
        requested.contains(permission)
    }

    /// Quits and opens the app again, for a Screen Recording grant to reach it. The new process
    /// waits for this one to be gone: LaunchServices won't open an app still running, nor could
    /// it register the shortcuts this one holds.
    @MainActor package static func relaunch() {
        let app = Bundle.main.bundleURL
        // Under `swift run` there is no app to open again.
        guard app.pathExtension == "app" else { return }
        let reopen = Process()
        reopen.executableURL = URL(filePath: "/bin/sh")
        reopen.arguments = [
            "-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$0\"",
            app.path(percentEncoded: false),
        ]
        do {
            try reopen.run()
        } catch {
            return
        }
        NSApp.terminate(nil)
    }

    /// Permissions asked for in this process: macOS prompts once, System Settings comes next.
    @MainActor private static var requested: Set<Permission> = []
    private static let askedKey = "permissions.asked"
    private static let legacyAskedKey = "switch.askedPermissions"
}
