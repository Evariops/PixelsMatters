import Carbon.HIToolbox
import Foundation
import Testing

@testable import Shared

@Suite("Hotkeys")
struct HotkeyTests {
    let defaults: UserDefaults

    init() {
        let suite = "PixelsMattersTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("a shortcut survives a round trip through the preferences")
    func roundTrip() {
        let hotkey = Hotkey(keyCode: 0, modifiers: [.control, .shift])  // key code 0 is A, not "unset"
        hotkey.save(to: defaults, keyCodeKey: "k", modifiersKey: "m")
        #expect(Hotkey(defaults: defaults, keyCodeKey: "k", modifiersKey: "m") == hotkey)
    }

    @Test("nothing stored, or nothing a global shortcut can be, reads as nil")
    func invalid() {
        #expect(Hotkey(defaults: defaults, keyCodeKey: "k", modifiersKey: "m") == nil)
        defaults.set(0x30, forKey: "k")
        defaults.set(KeyModifiers.shift.rawValue, forKey: "m")
        #expect(Hotkey(defaults: defaults, keyCodeKey: "k", modifiersKey: "m") == nil)
    }

    @Test("stray modifier bits read back from the preferences are dropped")
    func sanitized() {
        defaults.set(0x30, forKey: "k")
        defaults.set(KeyModifiers.option.rawValue | 1 << 16, forKey: "m")
        #expect(Hotkey(defaults: defaults, keyCodeKey: "k", modifiersKey: "m")?.modifiers == .option)
    }

    @Test("a shortcut macOS keeps for itself is found, only while it is on")
    func systemShortcuts() {
        let entries: [[String: Any]] = [
            // ⌘⇧4, on: macOS's area screenshot.
            [kHISymbolicHotKeyCode: Int(KeyCode.four), kHISymbolicHotKeyModifiers: cmdKey | shiftKey,
             kHISymbolicHotKeyEnabled: true],
            // ⌃2, off.
            [kHISymbolicHotKeyCode: Int(KeyCode.two), kHISymbolicHotKeyModifiers: controlKey,
             kHISymbolicHotKeyEnabled: false],
        ]
        #expect(SystemShortcuts.contains(Hotkey(keyCode: KeyCode.four, modifiers: [.command, .shift]), in: entries))
        #expect(!SystemShortcuts.contains(Hotkey(keyCode: KeyCode.four, modifiers: .command), in: entries))
        #expect(!SystemShortcuts.contains(Hotkey(keyCode: KeyCode.two, modifiers: .control), in: entries))
        #expect(!SystemShortcuts.contains(Hotkey(keyCode: KeyCode.two, modifiers: [.command, .shift]), in: entries))
    }
}
