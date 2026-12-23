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
    /// The shortcut couldn't be registered: another of PixelsMatters' own holds it. Tried again
    /// each time the menu or the settings open.
    private(set) var shortcutUnavailable = false
    /// Where captures are saved. Created when the first one lands.
    private(set) var folder: URL
    private(set) var hasScreenRecording: Bool
    /// Asked for since the app opened, by Capture or Switch: given in System Settings, it still
    /// waits for the app to reopen.
    private(set) var askedScreenRecording = false
    /// Why the last capture went wrong, until one goes right.
    package private(set) var failure: Failure?

    package struct Failure: Equatable, Sendable {
        /// A few words, for the menu.
        package let summary: String
        /// What happened, for the settings.
        package let detail: String
    }

    /// On, but without Screen Recording there is nothing to capture.
    package var needsScreenRecording: Bool { isEnabled && !hasScreenRecording }

    /// Shows Capture's page in the settings; set by the app.
    @ObservationIgnored package var openSettings: () -> Void = {}

    /// What a capture reaches outside itself, replaced in tests.
    struct Dependencies {
        var hasScreenRecording: @MainActor () -> Bool = { SystemPermissions().currentState().screenRecording }
        var freeze: @MainActor ([CGDirectDisplayID]) async throws -> [FrozenScreen]
        /// The shape of a window, at so many pixels per point, to cut its corners.
        var corners: @Sendable (ScreenWindow, CGFloat) async -> WindowCorners? = { _, _ in nil }
        var pasteboard = NSPasteboard.general
        /// Past it, the freeze is given up and the shortcut works again: ScreenCaptureKit may
        /// never answer.
        var freezeTimeout = Duration.seconds(4)
        var alert: @MainActor () -> Void = { NSSound.beep() }

        @MainActor static func live() -> Dependencies {
            let grabber = Grabber()
            return Dependencies(
                freeze: { try await grabber.freeze($0) },
                corners: { await Grabber.corners(of: $0, scale: $1) })
        }
    }

    /// Where the capture under way is.
    private enum Phase: Equatable {
        case idle
        /// The screens are read; `attempt` tells a late answer from the awaited one.
        case freezing(attempt: Int)
        /// The overlay waits for a selection.
        case selecting
        /// The selection is made: the overlay flashes and goes.
        case flashing
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private let hotkeys = HotkeyRegistrar()
    @ObservationIgnored private var registered: Hotkey?
    @ObservationIgnored private var phase = Phase.idle
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var freezing: Task<Void, Never>?
    @ObservationIgnored private var overlay: CaptureOverlay?
    /// The last capture on its way to the clipboard and the folder: the next one waits for it.
    @ObservationIgnored private var delivery: Task<Void, Never>?

    static let defaultShortcut = Hotkey(keyCode: KeyCode.two, modifiers: [.command, .shift])

    /// `~/Pictures/Captures`: beside the Photos library, and outside the folders macOS asks
    /// before letting an app write in (Desktop, Documents, Downloads).
    static var defaultFolder: URL {
        URL.picturesDirectory.appending(path: "Captures", directoryHint: .isDirectory)
    }

    package convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, dependencies: .live())
    }

    init(defaults: UserDefaults, dependencies: Dependencies) {
        self.defaults = defaults
        self.dependencies = dependencies
        shortcut =
            Hotkey(defaults: defaults, keyCodeKey: Keys.shortcutKeyCode, modifiersKey: Keys.shortcutModifiers)
            ?? Self.defaultShortcut
        folder = defaults.string(forKey: Keys.folder).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? Self.defaultFolder
        hasScreenRecording = dependencies.hasScreenRecording()
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        // Once the app has finished launching.
        DispatchQueue.main.async { [weak self] in self?.applyShortcut() }
    }

    /// Nothing under way: no freeze, no overlay, no flash.
    var isIdle: Bool { phase == .idle }

    // MARK: Settings

    func setFolder(_ url: URL) {
        folder = url
        defaults.set(url.path(percentEncoded: false), forKey: Keys.folder)
        defaults.removeObject(forKey: Keys.folderBookmark)
        rememberFolder()
        failure = nil
    }

    /// In the Finder, created first if no capture has landed yet.
    func showFolder() {
        followFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    /// The folder where the user left it: renamed or moved in the Finder, it is followed there
    /// rather than made again, empty, at its old place. Not into the Trash, though.
    func followFolder() {
        guard let bookmark = defaults.data(forKey: Keys.folderBookmark) else { return }
        var isStale = false
        guard
            let found = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                bookmarkDataIsStale: &isStale)
        else { return }
        let path = found.standardizedFileURL.path(percentEncoded: false)
        if let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first,
            path.hasPrefix(trash.standardizedFileURL.path(percentEncoded: false))
        {
            return
        }
        guard path != folder.standardizedFileURL.path(percentEncoded: false) else {
            if isStale {
                defaults.removeObject(forKey: Keys.folderBookmark)
                rememberFolder()
            }
            return
        }
        Log.capture.notice("The capture folder moved; following it")
        setFolder(URL(filePath: path, directoryHint: .isDirectory))
    }

    /// Once it exists: a bookmark finds a folder however it was renamed or moved since.
    private func rememberFolder() {
        guard defaults.data(forKey: Keys.folderBookmark) == nil,
            let bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return }
        defaults.set(bookmark, forKey: Keys.folderBookmark)
    }

    // MARK: Refresh

    /// What may have changed while the app wasn't looking: the permission, granted in System
    /// Settings; a shortcut another app held, or another of this app's; the folder, renamed in
    /// the Finder.
    package func refresh() {
        hasScreenRecording = dependencies.hasScreenRecording()
        let asked = SystemPermissions.wasRequested(.screenRecording)
        if asked != askedScreenRecording { askedScreenRecording = asked }
        if shortcutShared || shortcutUnavailable {
            registered = nil
            applyShortcut()
        }
        followFolder()
    }

    package func requestScreenRecording() {
        SystemPermissions().request(.screenRecording, defaults: defaults)
        refresh()
    }

    // MARK: Shortcut

    private func applyShortcut() {
        let wanted = isEnabled && !isRecordingShortcut ? shortcut : nil
        guard wanted != registered else { return }
        hotkeys.unregisterAll()
        registered = nil
        shortcutShared = false
        shortcutUnavailable = false
        guard let wanted else { return }
        switch hotkeys.register(wanted, handler: { [weak self] in self?.shortcutPressed() }) {
        case .exclusive:
            registered = wanted
        case .shared:
            registered = wanted
            shortcutShared = true
            Log.capture.notice("Another app registered the capture shortcut too")
        case .failed:
            // Left unset: `refresh` tries again.
            shortcutUnavailable = true
            Log.capture.error("The capture shortcut could not be registered")
        }
    }

    /// The shortcut as macOS writes shortcuts, for the menu.
    package var shortcutLabel: String { KeyLabel.string(for: shortcut) }

    /// A capture started from the menu, as the shortcut would: never one that cancels.
    package func start() {
        guard isEnabled, isIdle else { return }
        shortcutPressed()
    }

    /// Freezes the screens and shows the overlay, or cancels the one shown.
    func shortcutPressed() {
        switch phase {
        case .selecting:
            cancel()
            return
        case .freezing, .flashing:
            return
        case .idle:
            break
        }
        hasScreenRecording = dependencies.hasScreenRecording()
        guard hasScreenRecording else {
            Log.capture.notice("Capture needs Screen Recording; showing its settings")
            openSettings()
            return
        }
        attempts += 1
        let attempt = attempts
        phase = .freezing(attempt: attempt)
        let displays = NSScreen.screens.compactMap(\.displayID)
        let freeze = dependencies.freeze
        freezing = Task {
            let frozen: [FrozenScreen]?
            let failure: (any Error)?
            do {
                frozen = try await freeze(displays)
                failure = nil
            } catch {
                frozen = nil
                failure = error
            }
            // Given up meanwhile: the late answer is dropped.
            guard phase == .freezing(attempt: attempt) else { return }
            phase = .idle
            freezing = nil
            if let frozen {
                // Turned off meanwhile.
                if isEnabled { present(frozen) }
            } else if let failure {
                Log.capture.error("Freeze failed: \(Log.describe(failure), privacy: .public)")
                fail("Capture failed", "The screen couldn't be captured: \(Self.describe(failure))")
            }
        }
        let timeout = dependencies.freezeTimeout
        Task {
            try? await Task.sleep(for: timeout)
            guard phase == .freezing(attempt: attempt) else { return }
            phase = .idle
            freezing?.cancel()
            freezing = nil
            Log.capture.error("The screens took too long to freeze")
            fail("Capture failed", "The screen took too long to be captured. Try again.")
        }
    }

    private func present(_ frozen: [FrozenScreen]) {
        let overlay = CaptureOverlay(frozen: frozen)
        guard !overlay.isEmpty else {
            Log.capture.error("No frozen screen matches a connected one")
            fail("Capture failed", "The screen couldn't be captured: its display was not found.")
            return
        }
        overlay.onCancel = { [weak self] in self?.cancel() }
        overlay.onChoose = { [weak self] choice in self?.capture(choice) }
        self.overlay = overlay
        phase = .selecting
        overlay.show()
    }

    private func cancel() {
        guard phase == .selecting, let overlay else { return }
        overlay.close()
        self.overlay = nil
        phase = .idle
    }

    // MARK: Capture

    /// The area, cut from the frozen screen with its marks, while the overlay flashes and goes.
    private func capture(_ choice: Choice) {
        guard phase == .selecting, let overlay, let composition = overlay.composition(for: choice) else { return }
        phase = .flashing
        overlay.clear()
        Shutter.play()
        overlay.flash(choice) { [weak self] in
            overlay.close()
            self?.overlay = nil
            self?.phase = .idle
        }
        followFolder()
        let scale = choice.selection.scale
        let corners = dependencies.corners
        // Asked for now, while the window is as it was a moment ago.
        let shape = choice.window.map { window in Task { await corners(window, scale) } }
        deliver(scale: scale, date: Date(), to: folder) {
            guard let image = composition.image() else { return nil }
            guard let window = choice.window, let shape = await shape?.value else { return image }
            return shape.cut(image, around: window, selected: choice.selection)
        }
    }

    /// The image made, then copied to the clipboard and saved, in the order the captures were
    /// taken: the last one taken is the one left to paste. To the clipboard first: a folder that
    /// can't be written still leaves the image ready to paste.
    @discardableResult
    func deliver(
        scale: CGFloat, date: Date, to folder: URL, image: @escaping @Sendable () async -> CGImage?
    ) -> Task<Void, Never> {
        let previous = delivery
        let pasteboard = dependencies.pasteboard
        let task = Task {
            let made = await Task.detached(priority: .userInitiated) { () -> Made in
                guard let image = await image() else { return .noImage }
                guard let png = PNG.data(for: image, scale: scale) else { return .noPNG }
                return .png(png)
            }.value
            await previous?.value
            let png: Data
            switch made {
            case .noImage:
                Log.capture.error("Composition failed")
                fail("Capture failed", "The capture couldn't be made.")
                return
            case .noPNG:
                Log.capture.error("PNG encoding failed")
                fail("Capture failed", "The capture couldn't be encoded.")
                return
            case let .png(data):
                png = data
            }
            // On this Mac alone: Universal Clipboard would offer every capture to the user's other
            // devices, without a word.
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            pasteboard.setData(png, forType: .png)
            do {
                let url = try await Task.detached(priority: .utility) {
                    try CaptureFile.save(png, in: folder, date: date)
                }.value
                failure = nil
                if folder == self.folder { rememberFolder() }
                Log.capture.info("Saved \(url.lastPathComponent, privacy: .public)")
            } catch {
                Log.capture.error("Saving failed: \(Log.describe(error), privacy: .public)")
                fail(
                    "Capture not saved",
                    "Copied to the clipboard, but not saved in \(folder.lastPathComponent): \(Self.describe(error))")
            }
        }
        delivery = task
        return task
    }

    private enum Made: Sendable {
        case png(Data)
        case noImage
        case noPNG
    }

    private func fail(_ summary: String.LocalizationValue, _ detail: String.LocalizationValue) {
        failure = Failure(summary: String(localized: summary), detail: String(localized: detail))
        dependencies.alert()
    }

    private static func describe(_ error: any Error) -> String {
        (error as? GrabError)?.description ?? error.localizedDescription
    }

    private enum Keys {
        static let enabled = "capture.enabled"
        static let shortcutKeyCode = "capture.shortcut.keyCode"
        static let shortcutModifiers = "capture.shortcut.modifiers"
        static let folder = "capture.folder"
        static let folderBookmark = "capture.folderBookmark"
    }
}
