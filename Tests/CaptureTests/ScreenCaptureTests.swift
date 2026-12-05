import Foundation
import Shared
import Testing

@testable import Capture

/// Off in every test: an enabled capture would register its shortcut system-wide.
@MainActor
@Suite("Capture settings")
struct ScreenCaptureTests {
    let defaults: UserDefaults

    init() {
        let suite = "PixelsMattersTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "capture.enabled")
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
}
