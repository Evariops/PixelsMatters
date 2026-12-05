import AppKit
import Shared
import Testing

@testable import Capture

/// A key press as AppKit would deliver it.
private func key(
    _ characters: String, ignoringModifiers: String? = nil, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [],
    type: NSEvent.EventType = .keyDown
) -> NSEvent {
    NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters, isARepeat: false,
        keyCode: code)!
}

/// `kVK_ANSI_*` codes used below.
private enum Code {
    static let a: UInt16 = 0x00, s: UInt16 = 0x01, z: UInt16 = 0x06, v: UInt16 = 0x09, q: UInt16 = 0x0C
    static let w: UInt16 = 0x0D, one: UInt16 = 0x12, slash: UInt16 = 0x2C
}

@MainActor
@Suite("Overlay keys")
struct KeyActionTests {
    /// A Latin layout: no fallback ever needed.
    let noFallback: (UInt16) -> Character? = { _ in nil }

    func action(_ event: NSEvent, editing: Bool = false, latin: ((UInt16) -> Character?)? = nil) -> KeyAction {
        CaptureOverlay.action(for: event, isEditingText: editing, latin: latin ?? noFallback)
    }

    @Test("Escape cancels; ⌘Z takes a mark back; letters pick tools, with or without ⇧")
    func basics() {
        #expect(action(key("\u{1B}", code: KeyCode.escape)) == .cancel)
        #expect(action(key("z", code: Code.z, .command)) == .undo)
        #expect(action(key("a", code: Code.a)) == .tool(.arrow))
        #expect(action(key("A", ignoringModifiers: "a", code: Code.a, .shift)) == .tool(.arrow))
        #expect(action(key("s", code: Code.s)) == .tool(.select))
        #expect(action(key("x", code: 0x07)) == .pass)
        #expect(action(key("a", code: Code.a, type: .keyUp)) == .pass)
    }

    @Test("no other ⌘ shortcut reaches the app's menu: ⌘Q would quit the whole app")
    func appShortcutsKept() {
        #expect(action(key("q", code: Code.q, .command)) == .swallow)
        #expect(action(key("w", code: Code.w, .command)) == .swallow)
        #expect(action(key(",", code: 0x2B, .command)) == .swallow)
        #expect(action(key("\u{1B}", code: KeyCode.escape, .command)) == .swallow)
        // ⌃ and ⌥ alone mean nothing here: dropped.
        #expect(action(key("a", code: Code.a, .control)) == .pass)
    }

    @Test("while text is typed, keys are the text field's, ⌘Q still isn't")
    func editing() {
        #expect(action(key("a", code: Code.a), editing: true) == .pass)
        #expect(action(key("\u{1B}", code: KeyCode.escape), editing: true) == .pass)
        #expect(action(key("v", code: Code.v, .command), editing: true) == .pass)
        #expect(action(key("z", code: Code.z, .command), editing: true) == .pass)
        #expect(action(key("Z", ignoringModifiers: "z", code: Code.z, [.command, .shift]), editing: true) == .pass)
        #expect(action(key("q", code: Code.q, .command), editing: true) == .swallow)
    }

    @Test("on AZERTY, the letters are the ones typed, not the QWERTY places")
    func azerty() {
        // AZERTY types A on QWERTY's Q key, and Z on QWERTY's W key.
        #expect(action(key("a", code: Code.q)) == .tool(.arrow))
        #expect(action(key("z", code: Code.w, .command)) == .undo)
        // A digit-row key typing a symbol picks nothing, whatever the fallback says.
        #expect(action(key("&", code: Code.one), latin: { _ in "a" }) == .pass)
    }

    @Test("on a layout that isn't Latin, the letters of the Latin fallback")
    func cyrillic() {
        let us: (UInt16) -> Character? = { code in [Code.a: "a", Code.z: "z", Code.s: "s"][code] }
        #expect(action(key("ф", code: Code.a), latin: us) == .tool(.arrow))
        #expect(action(key("ы", code: Code.s), latin: us) == .tool(.select))
        #expect(action(key("я", code: Code.z, .command), latin: us) == .undo)
    }

    @Test("Dvorak – QWERTY ⌘: under ⌘, the QWERTY letter")
    func dvorakQwertyCommand() {
        // Dvorak's ; sits where QWERTY's Z is: with ⌘ held, the layout types z.
        #expect(action(key("z", ignoringModifiers: ";", code: Code.z, .command)) == .undo)
        // Dvorak's z sits where QWERTY's / is: with ⌘ held, it is ⌘/, not ⌘Z.
        #expect(action(key("/", ignoringModifiers: "z", code: Code.slash, .command)) == .swallow)
    }

    @Test("⌥ turns letters into accents: no tool, and the shortcut keeps its letter")
    func option() {
        #expect(action(key("å", ignoringModifiers: "a", code: Code.a, .option)) == .pass)
        #expect(action(key("Ω", ignoringModifiers: "z", code: Code.z, [.command, .option])) == .swallow)
    }
}
