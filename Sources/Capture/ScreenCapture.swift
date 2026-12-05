import AppKit
import Observation
import Shared

/// Screenshots as the app sees them: a shortcut, a drag over an area, and the image saved to a
/// folder and copied to the clipboard. Holds the settings, the shortcut and the capture under
/// way.
@MainActor
@Observable
package final class ScreenCapture {
    /// Off, the shortcut is let go.
    package var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.enabled)
            if !isEnabled { cancel() }
            applyShortcut()
        }
    }
    var shortcut: Hotkey {
        didSet {
            shortcut.save(to: defaults, keyCodeKey: Keys.shortcutKeyCode, modifiersKey: Keys.shortcutModifiers)
            applyShortcut()
        }
    }
    /// The recorder listens: the shortcut must not fire meanwhile.
    var isRecordingShortcut = false {
        didSet { applyShortcut() }
    }
    /// Another app registered the shortcut too: it may get the key instead, or both react.
    private(set) var shortcutShared = false
    /// Where captures are saved. Created when the first one lands.
    private(set) var folder: URL
    private(set) var hasScreenRecording = SystemPermissions().currentState().screenRecording
    /// Why the last capture went wrong, until one goes right.
    private(set) var failure: String?

    /// On, but without Screen Recording there is nothing to capture.
    package var needsScreenRecording: Bool { isEnabled && !hasScreenRecording }

    /// The shortcut was pressed without Screen Recording: show the settings.
    @ObservationIgnored package var onNeedsSetup: () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let hotkeys = HotkeyRegistrar()
    @ObservationIgnored private var registered: Hotkey?
    @ObservationIgnored private var overlay: CaptureOverlay?
    /// While the screens freeze, then from the mouse up to the flash: the shortcut neither
    /// starts nor cancels anything.
    @ObservationIgnored private var isBusy = false

    static let defaultShortcut = Hotkey(keyCode: KeyCode.two, modifiers: [.command, .shift])

    /// `~/Pictures/Captures`: beside the Photos library, and outside the folders macOS asks
    /// before letting an app write in (Desktop, Documents, Downloads).
    static var defaultFolder: URL {
        URL.picturesDirectory.appending(path: "Captures", directoryHint: .isDirectory)
    }

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcut =
            Hotkey(defaults: defaults, keyCodeKey: Keys.shortcutKeyCode, modifiersKey: Keys.shortcutModifiers)
            ?? Self.defaultShortcut
        folder = defaults.string(forKey: Keys.folder).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? Self.defaultFolder
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        // Once the app has finished launching.
        DispatchQueue.main.async { [weak self] in self?.applyShortcut() }
    }

    // MARK: Settings

    func setFolder(_ url: URL) {
        folder = url
        defaults.set(url.path(percentEncoded: false), forKey: Keys.folder)
        failure = nil
    }

    /// In the Finder, created first if no capture has landed yet.
    func showFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    // MARK: Permissions

    /// Grants happen in System Settings: read again when the user may be back from there. A
    /// shortcut shared with another app is tried for alone again: the other may have let go.
    package func refreshPermissions() {
        hasScreenRecording = SystemPermissions().currentState().screenRecording
        if shortcutShared {
            registered = nil
            applyShortcut()
        }
    }

    package func requestScreenRecording() {
        SystemPermissions().request(.screenRecording, defaults: defaults)
        refreshPermissions()
    }

    // MARK: Shortcut

    private func applyShortcut() {
        let wanted = isEnabled && !isRecordingShortcut ? shortcut : nil
        guard wanted != registered else { return }
        hotkeys.unregisterAll()
        registered = nil
        shortcutShared = false
        guard let wanted else { return }
        switch hotkeys.register(wanted, handler: { [weak self] in self?.shortcutPressed() }) {
        case .exclusive:
            registered = wanted
        case .shared:
            registered = wanted
            shortcutShared = true
            Log.screenshot.notice("Another app registered the capture shortcut too")
        case .failed:
            // Left unset: the next call tries again.
            Log.screenshot.error("The capture shortcut could not be registered")
        }
    }

    /// Freezes the screens and shows the overlay, or cancels the one shown.
    private func shortcutPressed() {
        guard !isBusy else { return }
        if overlay != nil {
            cancel()
            return
        }
        hasScreenRecording = SystemPermissions().currentState().screenRecording
        guard hasScreenRecording else {
            Log.screenshot.notice("Capture needs Screen Recording; showing its settings")
            onNeedsSetup()
            return
        }
        isBusy = true
        let displays = NSScreen.screens.compactMap(\.displayID)
        Task {
            defer { isBusy = false }
            let frozen: [FrozenScreen]
            do {
                frozen = try await Grabber.freeze(displays)
            } catch {
                Log.screenshot.error("Freeze failed: \(String(describing: error), privacy: .public)")
                fail("The screen couldn't be captured: \(Self.describe(error))")
                return
            }
            // Turned off meanwhile.
            if isEnabled { present(frozen) }
        }
    }

    private func present(_ frozen: [FrozenScreen]) {
        let overlay = CaptureOverlay(frozen: frozen)
        guard !overlay.isEmpty else { return }
        overlay.onCancel = { [weak self] in self?.cancel() }
        overlay.onChoose = { [weak self] choice in self?.capture(choice) }
        self.overlay = overlay
        overlay.show()
    }

    private func cancel() {
        guard !isBusy, let overlay else { return }
        overlay.close()
        self.overlay = nil
    }

    // MARK: Capture

    /// The area, cut from the frozen screen with its marks, while the overlay flashes and goes.
    private func capture(_ choice: Choice) {
        guard let overlay, !isBusy, let composition = overlay.composition(for: choice) else { return }
        isBusy = true
        overlay.clear()
        let date = Date()
        let folder = self.folder
        Shutter.play()
        overlay.flash(choice) { [weak self] in
            overlay.close()
            self?.overlay = nil
            self?.isBusy = false
        }
        Task {
            guard let image = await Task.detached(priority: .userInitiated, operation: { composition.image() }).value else {
                Log.screenshot.error("Composition failed")
                fail("The capture couldn't be made.")
                return
            }
            await deliver(image, scale: choice.selection.scale, date: date, to: folder)
        }
    }

    /// To the clipboard first, then to the folder: a folder that can't be written still leaves
    /// the image ready to paste.
    private func deliver(_ image: CGImage, scale: CGFloat, date: Date, to folder: URL) async {
        let png = await Task.detached(priority: .userInitiated) { PNG.data(for: image, scale: scale) }.value
        guard let png else {
            Log.screenshot.error("PNG encoding failed")
            fail("The capture couldn't be encoded.")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        do {
            let url = try await Task.detached(priority: .utility) {
                try CaptureFile.save(png, in: folder, date: date)
            }.value
            failure = nil
            Log.screenshot.info("Saved \(url.lastPathComponent, privacy: .public)")
        } catch {
            Log.screenshot.error("Saving failed: \(String(describing: error), privacy: .public)")
            fail("Copied, but not saved: \(Self.describe(error))")
        }
    }

    private func fail(_ message: String) {
        failure = message
        NSSound.beep()
    }

    private static func describe(_ error: any Error) -> String {
        (error as? GrabError)?.description ?? error.localizedDescription
    }

    private enum Keys {
        static let enabled = "capture.enabled"
        static let shortcutKeyCode = "capture.shortcut.keyCode"
        static let shortcutModifiers = "capture.shortcut.modifiers"
        static let folder = "capture.folder"
    }
}
