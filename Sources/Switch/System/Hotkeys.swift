import Carbon.HIToolbox

/// Global shortcuts through Carbon's `RegisterEventHotKey`: stable and permission-free.
/// Main-thread only — Carbon dispatches hot-key events on the main run loop.
@MainActor
final class HotkeyRegistrar {
    /// How a shortcut was registered.
    enum Registration: Sendable, Equatable {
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
    private var nextID: UInt32 = 1
    private static let signature: OSType = 0x5357_4348  // 'SWCH'

    /// The Carbon handler holds this object unretained: it goes first.
    isolated deinit {
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    /// Exclusively when no other app has the combination, alongside it otherwise. A plain
    /// registration never fails for another app's sake: only the exclusive attempt tells.
    @discardableResult
    func register(_ hotkey: Hotkey, handler: @escaping () -> Void) -> Registration {
        installHandlerIfNeeded()
        if register(hotkey, options: OptionBits(kEventHotKeyExclusive), handler) {
            return .exclusive
        }
        return register(hotkey, options: 0, handler) ? .shared : .failed
    }

    private func register(
        _ hotkey: Hotkey, options: OptionBits, _ handler: @escaping () -> Void
    ) -> Bool {
        let id = nextID
        nextID += 1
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

    func unregisterAll() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        handlers.removeAll()
    }

    fileprivate func fire(id: UInt32) {
        handlers[id]?()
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

private func hotkeyCallback(
    _ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr else { return status }
    let registrar = Unmanaged<HotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
    MainActor.assumeIsolated { registrar.fire(id: id.id) }
    return noErr
}
