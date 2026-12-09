import AppKit
import Carbon.HIToolbox

/// Display strings for shortcuts, in macOS order (`⌃⌥⇧⌘`). Character keys are named after
/// what they type on the current keyboard layout, so the same physical key reads `A` on
/// QWERTY and `Q` on AZERTY. The digit row reads as digits on every layout, as macOS shows
/// it, even where the digits need ⇧ (`⌘⇧2`, not `⌘⇧É`, on AZERTY).
@MainActor
package enum KeyLabel {
    package static func string(for hotkey: Hotkey) -> String {
        var result = ""
        if hotkey.modifiers.contains(.control) { result += "⌃" }
        if hotkey.modifiers.contains(.option) { result += "⌥" }
        if hotkey.modifiers.contains(.shift) { result += "⇧" }
        if hotkey.modifiers.contains(.command) { result += "⌘" }
        return result + key(hotkey.keyCode)
    }

    private static func key(_ code: UInt16) -> String {
        switch code {
        case KeyCode.tab: "⇥"
        case KeyCode.space: String(localized: "Space")
        case KeyCode.return: "↩"
        case KeyCode.escape: "⎋"
        case KeyCode.leftArrow: "←"
        case KeyCode.rightArrow: "→"
        case KeyCode.upArrow: "↑"
        case KeyCode.downArrow: "↓"
        case UInt16(kVK_Help): String(localized: "Help")
        default: named[Int(code)] ?? digit(code) ?? typed(by: code) ?? String(localized: "Key \(String(code))")
        }
    }

    /// Keys that type nothing a layout could name: function and editing keys.
    private static let named: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    private static let digitRow: Set<Int> = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7,
        kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0,
    ]

    /// The digit a key of the digit row types, with or without ⇧.
    private static func digit(_ code: UInt16) -> String? {
        guard digitRow.contains(Int(code)) else { return nil }
        for shift in [false, true] {
            if let typed = typed(by: code, shift: shift), typed.count == 1,
                typed.first?.isASCII == true, typed.first?.isNumber == true
            {
                return typed
            }
        }
        return nil
    }

    /// What `code` types, lowercased, on the Latin layout macOS falls back on for shortcuts when
    /// the one in use isn't Latin (Russian, Greek…): on the same physical key, the letter
    /// shortcuts expect.
    package static func latinCharacter(for code: UInt16) -> Character? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return typed(by: code, in: source)?.lowercased().first
    }

    private static func typed(by code: UInt16, shift: Bool = false) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return typed(by: code, shift: shift, in: source)
    }

    private static func typed(by code: UInt16, shift: Bool = false, in source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        // UCKeyTranslate takes the Carbon modifier bits shifted down by 8.
        let modifiers = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                base.assumingMemoryBound(to: UCKeyboardLayout.self), code,
                UInt16(kUCKeyActionDisplay), modifiers, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count,
                &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let typed = String(utf16CodeUnits: characters, count: length)
        return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : typed.uppercased()
    }
}
