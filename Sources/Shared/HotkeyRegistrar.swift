import Carbon.HIToolbox

/// Global shortcuts through Carbon's `RegisterEventHotKey`: stable and permission-free.
/// Main-thread only — Carbon dispatches hot-key events on the main run loop.
///
/// Each module keeps its own registrar. They share the application's event target, so a
/// registrar passes on the shortcuts it doesn't own, and IDs are unique across registrars.
@MainActor
package final class HotkeyRegistrar {
    /// How a shortcut was registered.
    package enum Registration: Sendable, Equatable {
        /// This app alone gets it.
        case exclusive
        /// Another app registered it too: both get it, or the other alone if it holds it
        /// exclusively.
        case shared
        case failed
    }

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    /// Process-wide: the IDs of two registrars must never meet in one handler's table.
    private static var nextID: UInt32 = 1
    nonisolated fileprivate static let signature: OSType = 0x5357_4348  // 'SWCH'

    package init() {}

    /// The Carbon handler holds this object unretained: it goes first.
    isolated deinit {
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    /// Exclusively when no other app has the combination, alongside it otherwise. A plain
    /// registration never fails for another app's sake: only the exclusive attempt tells.
    @discardableResult
    package func register(_ hotkey: Hotkey, handler: @escaping () -> Void) -> Registration {
        installHandlerIfNeeded()
        if register(hotkey, options: OptionBits(kEventHotKeyExclusive), handler) {
            return .exclusive
        }
        return register(hotkey, options: 0, handler) ? .shared : .failed
    }

    private func register(
        _ hotkey: Hotkey, options: OptionBits, _ handler: @escaping () -> Void
    ) -> Bool {
        let id = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(hotkey.keyCode), UInt32(truncatingIfNeeded: hotkey.modifiers.rawValue),
            EventHotKeyID(signature: Self.signature, id: id), GetEventDispatcherTarget(),
            options, &ref)
        guard status == noErr, let ref else { return false }
        handlers[id] = handler
        refs[id] = ref
        return true
    }

    package func unregisterAll() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        handlers.removeAll()
    }

    /// `false` when the shortcut belongs to another registrar.
    fileprivate func fire(id: UInt32) -> Bool {
        guard let handler = handlers[id] else { return false }
        handler()
        return true
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetEventDispatcherTarget(), hotkeyCallback, 1, &spec,
            Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }
}

/// Handlers on a target run newest first until one handles the event: answering "not
/// handled" hands it to the next registrar.
private func hotkeyCallback(
    _ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr, id.signature == HotkeyRegistrar.signature else {
        return OSStatus(eventNotHandledErr)
    }
    let registrar = Unmanaged<HotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
    let handled = MainActor.assumeIsolated { registrar.fire(id: id.id) }
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
