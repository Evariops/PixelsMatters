import AppKit
import Carbon.HIToolbox
import Foundation
import ImageIO
import Shared
import Testing

@testable import Capture

/// `width` × `height` pixels of noise, slow to encode when large.
private func noise(_ width: Int, _ height: Int, seed: UInt64 = 1) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    var state = seed
    for i in stride(from: 0, to: bytes.count, by: 4) {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[i] = UInt8(truncatingIfNeeded: state >> 33)
        bytes[i + 1] = UInt8(truncatingIfNeeded: state >> 41)
        bytes[i + 2] = UInt8(truncatingIfNeeded: state >> 49)
    }
    let context = CGContext(
        data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    return context.makeImage()!
}

private func pixelWidth(of png: Data?) -> Int? {
    guard let png, let source = CGImageSourceCreateWithData(png as CFData, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    else { return nil }
    return properties[kCGImagePropertyPixelWidth] as? Int
}

/// ⌃⌥⇧⌘ with F17, F18 or F19: nobody's shortcuts, safe to register for a moment. One per test, as tests run
/// side by side.
private func unusedShortcut(_ key: Int) -> Hotkey {
    Hotkey(keyCode: UInt16(key), modifiers: [.control, .option, .shift, .command])
}

/// Until `condition` holds, or `limit` has passed. Not a fixed sleep: on a busy CI runner, other suites hold the
/// main actor long enough for a 50 ms timeout to fire hundreds of milliseconds late.
@MainActor
private func waitUntil(_ limit: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Off in every test unless said otherwise: an enabled capture registers its shortcut system-wide.
@MainActor
@Suite("Capture settings")
struct ScreenCaptureTests {
    let defaults: UserDefaults
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("PixelsMattersTests-\(UUID().uuidString)"))
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "PixelsMattersTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// Alerts heard, instead of beeps.
    final class Alerts {
        var count = 0
    }

    /// Whether the fake freeze hangs.
    final class Switch {
        var isOn = true
    }

    init() {
        let suite = "PixelsMattersTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "capture.enabled")
    }

    func makeCapture(
        alerts: Alerts = Alerts(), timeout: Duration = .seconds(4),
        freeze: @escaping @MainActor ([CGDirectDisplayID]) async throws -> [FrozenScreen] = { _ in throw GrabError.noImage }
    ) -> ScreenCapture {
        ScreenCapture(
            defaults: defaults,
            dependencies: .init(
                hasScreenRecording: { true }, freeze: freeze, pasteboard: pasteboard, freezeTimeout: timeout,
                alert: { alerts.count += 1 }))
    }

    func cleanUp() {
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    @Test("⌘⇧2 and ~/Pictures/Captures by default")
    func defaults_() {
        let capture = ScreenCapture(defaults: defaults)
        #expect(capture.shortcut == Hotkey(keyCode: KeyCode.two, modifiers: [.command, .shift]))
        #expect(capture.folder.path(percentEncoded: false).hasSuffix("/Pictures/Captures/"))
        #expect(!capture.isEnabled)
    }

    @Test("the shortcut and the folder are kept")
    func persisted() {
        let capture = ScreenCapture(defaults: defaults)
        capture.shortcut = Hotkey(keyCode: 0x01, modifiers: [.control, .option])
        capture.setFolder(URL(filePath: "/Users/Shared/Shots", directoryHint: .isDirectory))

        let again = ScreenCapture(defaults: defaults)
        #expect(again.shortcut == Hotkey(keyCode: 0x01, modifiers: [.control, .option]))
        #expect(again.folder.path(percentEncoded: false) == "/Users/Shared/Shots/")
    }

    @Test("a stored shortcut that can't be global falls back to the default")
    func invalidShortcut() {
        defaults.set(0x01, forKey: "capture.shortcut.keyCode")
        defaults.set(KeyModifiers.shift.rawValue, forKey: "capture.shortcut.modifiers")
        #expect(ScreenCapture(defaults: defaults).shortcut == ScreenCapture.defaultShortcut)
    }

    // MARK: Freezing

    @Test("a freeze that never ends is given up: the failure shows, and the shortcut works again")
    func freezeTimeout() async throws {
        let alerts = Alerts()
        let hangs = Switch()
        let capture = makeCapture(alerts: alerts, timeout: .milliseconds(50)) { _ in
            if hangs.isOn { try await Task.sleep(for: .seconds(60)) }
            throw GrabError.noImage
        }
        capture.shortcutPressed()
        #expect(!capture.isIdle)
        try await waitUntil { alerts.count == 1 }
        #expect(capture.isIdle)
        #expect(capture.failure?.detail == "The screen took too long to be captured. Try again.")
        #expect(alerts.count == 1)

        hangs.isOn = false
        capture.shortcutPressed()
        try await waitUntil { alerts.count == 2 }
        #expect(capture.isIdle)
        #expect(capture.failure?.detail == "The screen couldn't be captured: macOS returned no image.")
        #expect(alerts.count == 2)
    }

    @Test("a screen frozen but matching no display fails out loud")
    func noMatchingDisplay() async throws {
        let alerts = Alerts()
        let stranger = FrozenScreen(display: 0xFFFF_FFF0, image: noise(4, 4), size: CGSize(width: 4, height: 4))
        let capture = makeCapture(alerts: alerts) { _ in [stranger] }
        capture.shortcut = unusedShortcut(kVK_F18)
        capture.isEnabled = true
        defer { capture.isEnabled = false }
        capture.shortcutPressed()
        try await waitUntil { alerts.count == 1 }
        #expect(capture.isIdle)
        #expect(capture.failure?.summary == "Capture failed")
        #expect(alerts.count == 1)
    }

    @Test("without Screen Recording, the shortcut shows the settings and freezes nothing")
    func needsPermission() {
        let frozen = Switch(), shown = Switch()
        frozen.isOn = false
        shown.isOn = false
        let capture = ScreenCapture(
            defaults: defaults,
            dependencies: .init(
                hasScreenRecording: { false }, freeze: { _ in frozen.isOn = true; return [] }, pasteboard: pasteboard,
                alert: {}))
        capture.openSettings = { shown.isOn = true }
        capture.shortcutPressed()
        #expect(shown.isOn && !frozen.isOn && capture.isIdle)
    }

    // MARK: Shortcut

    @Test("a shortcut already held in the app is told, and tried again on refresh")
    func shortcutUnavailable() {
        let other = HotkeyRegistrar()
        #expect(other.register(unusedShortcut(kVK_F19)) {} == .exclusive)
        let capture = makeCapture()
        capture.shortcut = unusedShortcut(kVK_F19)
        capture.isEnabled = true
        defer { capture.isEnabled = false }
        #expect(capture.shortcutUnavailable)

        other.unregisterAll()
        capture.refresh()
        #expect(!capture.shortcutUnavailable)
    }

    // MARK: Delivery

    @Test("the capture lands on the clipboard and in the folder, and clears the last failure")
    func delivered() async throws {
        defer { cleanUp() }
        let alerts = Alerts()
        let capture = makeCapture(alerts: alerts)
        await capture.deliver(scale: 2, date: .now, to: folder) { nil }.value
        #expect(capture.failure?.detail == "The capture couldn't be made.")

        let image = noise(30, 20)
        await capture.deliver(scale: 2, date: .now, to: folder) { image }.value
        #expect(capture.failure == nil)
        #expect(pixelWidth(of: pasteboard.data(forType: .png)) == 30)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(files.count == 1 && files[0].hasPrefix("Capture "))
        #expect(alerts.count == 1)
    }

    @Test("a folder that can't be written still leaves the capture to paste, and says so")
    func notSaved() async {
        defer { cleanUp() }
        let alerts = Alerts()
        let capture = makeCapture(alerts: alerts)
        let image = noise(30, 20)
        let locked = URL(filePath: "/System/PixelsMattersTests", directoryHint: .isDirectory)
        await capture.deliver(scale: 2, date: .now, to: locked) { image }.value
        #expect(capture.failure?.summary == "Capture not saved")
        #expect(capture.failure?.detail.hasPrefix("Copied to the clipboard, but not saved in PixelsMattersTests") == true)
        #expect(pixelWidth(of: pasteboard.data(forType: .png)) == 30)
        #expect(alerts.count == 1)
    }

    @Test("captures land in the order they were taken, however long each takes to encode")
    func ordered() async throws {
        defer { cleanUp() }
        let capture = makeCapture()
        let big = noise(2400, 1600), small = noise(10, 10, seed: 2)
        let date = Date.now
        let first = capture.deliver(scale: 2, date: date, to: folder) { big }
        let second = capture.deliver(scale: 2, date: date, to: folder) { small }
        await first.value
        await second.value
        // The last one taken is the one left to paste.
        #expect(pixelWidth(of: pasteboard.data(forType: .png)) == 10)
        let name = CaptureFile.name(for: date)
        let plain = try Data(contentsOf: folder.appending(path: name))
        #expect(pixelWidth(of: plain) == 2400)
    }

    // MARK: Folder

    @Test("a folder renamed in the Finder is followed, not made again where it was")
    func followsRename() throws {
        defer { cleanUp() }
        let before = folder.appending(path: "Shots", directoryHint: .isDirectory)
        let after = folder.appending(path: "Screenshots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: before, withIntermediateDirectories: true)
        let capture = makeCapture()
        capture.setFolder(before)
        try FileManager.default.moveItem(at: before, to: after)

        capture.refresh()
        #expect(capture.folder.lastPathComponent == "Screenshots")
        #expect(!FileManager.default.fileExists(atPath: before.path(percentEncoded: false)))
        #expect(ScreenCapture(defaults: defaults, dependencies: .init(freeze: { _ in [] })).folder.lastPathComponent == "Screenshots")
    }
}
