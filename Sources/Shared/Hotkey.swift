import AppKit

/// Modifier flags. `rawValue` matches Carbon's `cmdKey` / `shiftKey` / `optionKey` /
/// `controlKey` bits, so `RegisterEventHotKey` takes it as is.
package struct KeyModifiers: OptionSet, Hashable, Sendable {
    package let rawValue: Int
    package init(rawValue: Int) { self.rawValue = rawValue }

    package static let command = KeyModifiers(rawValue: 1 << 8)
    package static let shift = KeyModifiers(rawValue: 1 << 9)
    package static let option = KeyModifiers(rawValue: 1 << 11)
    package static let control = KeyModifiers(rawValue: 1 << 12)

    /// A global shortcut needs one of these: Shift alone would swallow plain typing.
    package static let chord: KeyModifiers = [.command, .option, .control]

    /// Every flag a shortcut can hold: anything else read back from the preferences is noise.
    package static let all: KeyModifiers = [.command, .shift, .option, .control]

    package init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

/// A global shortcut: a virtual key code plus required modifiers.
package struct Hotkey: Equatable, Sendable {
    package var keyCode: UInt16
    package var modifiers: KeyModifiers

    package init(keyCode: UInt16, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Whether this combination can be a global trigger.
    package var isValidTrigger: Bool { !modifiers.isDisjoint(with: .chord) }

    /// The shortcut stored under `keyCodeKey` and `modifiersKey`, if it is still a valid trigger.
    package init?(defaults: UserDefaults, keyCodeKey: String, modifiersKey: String) {
        // `object(forKey:)`, not `integer(forKey:)`: key code 0 is the A key, not "unset".
        guard let keyCode = defaults.object(forKey: keyCodeKey) as? Int,
            let modifiers = defaults.object(forKey: modifiersKey) as? Int
        else { return nil }
        self.init(
            keyCode: UInt16(clamping: keyCode),
            modifiers: KeyModifiers(rawValue: modifiers).intersection(.all))
        guard isValidTrigger else { return nil }
    }

    package func save(to defaults: UserDefaults, keyCodeKey: String, modifiersKey: String) {
        defaults.set(Int(keyCode), forKey: keyCodeKey)
        defaults.set(modifiers.rawValue, forKey: modifiersKey)
    }
}

/// Virtual key codes (`kVK_*`) the modules read.
package enum KeyCode {
    package static let tab: UInt16 = 0x30
    package static let space: UInt16 = 0x31
    package static let `return`: UInt16 = 0x24
    package static let escape: UInt16 = 0x35
    package static let leftArrow: UInt16 = 0x7B
    package static let rightArrow: UInt16 = 0x7C
    package static let downArrow: UInt16 = 0x7D
    package static let upArrow: UInt16 = 0x7E
    /// The digit row, `kVK_ANSI_2` and `kVK_ANSI_4`: the same keys on every layout, typing
    /// digits only with ⇧ on AZERTY.
    package static let two: UInt16 = 0x13
    package static let four: UInt16 = 0x15
}
