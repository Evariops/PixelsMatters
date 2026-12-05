import Carbon.HIToolbox

/// The shortcuts macOS keeps for itself, from System Settings › Keyboard › Keyboard Shortcuts
/// (⌘⇧4 for its own screenshots, ⌃→ for Spaces…). macOS takes them before any app: one
/// registered here never fires while macOS's is on.
package enum SystemShortcuts {
    package static func contains(_ hotkey: Hotkey) -> Bool {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
            let entries = array?.takeRetainedValue() as? [[String: Any]]
        else { return false }
        return contains(hotkey, in: entries)
    }

    /// `entries` as `CopySymbolicHotKeys` lists them, with Carbon modifier bits.
    static func contains(_ hotkey: Hotkey, in entries: [[String: Any]]) -> Bool {
        entries.contains { entry in
            guard (entry[kHISymbolicHotKeyEnabled] as? Bool) == true,
                let code = entry[kHISymbolicHotKeyCode] as? Int,
                let modifiers = entry[kHISymbolicHotKeyModifiers] as? Int
            else { return false }
            return code == Int(hotkey.keyCode)
                && KeyModifiers(rawValue: modifiers).intersection(.all) == hotkey.modifiers
        }
    }
}
