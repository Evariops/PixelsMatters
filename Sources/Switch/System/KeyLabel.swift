import AppKit
import Carbon.HIToolbox

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

/// Display strings for shortcuts, in macOS order (`⌃⌥⇧⌘`). Character keys are named after
/// what they type on the current keyboard layout, so the same physical key reads `A` on
/// QWERTY and `Q` on AZERTY.
@MainActor
enum KeyLabel {
    static func string(for hotkey: Hotkey) -> String {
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
        case KeyCode.space: "Space"
        case KeyCode.return: "↩"
        case KeyCode.escape: "⎋"
        case KeyCode.leftArrow: "←"
        case KeyCode.rightArrow: "→"
        case KeyCode.upArrow: "↑"
        case KeyCode.downArrow: "↓"
        default: typed(by: code) ?? "Key \(code)"
        }
    }

    private static func typed(by code: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                base.assumingMemoryBound(to: UCKeyboardLayout.self), code,
                UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count,
                &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let typed = String(utf16CodeUnits: characters, count: length)
        return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : typed.uppercased()
    }
}
