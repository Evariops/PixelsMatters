import CoreGraphics
import Foundation
import Shared

/// The opt-in ⌘-Tab override: a session event tap that swallows ⌘-Tab and ⌘⇧-Tab and opens
/// the switcher instead. Needs Accessibility. The tap runs on its own thread, so a busy main
/// thread never delays the user's keystrokes system-wide; only the switcher work happens on
/// the main thread.
@MainActor
final class CommandTabEventTap {
    private var context: TapContext?

    /// `false` when the tap can't be created (Accessibility not granted).
    func start(onTrigger: @escaping @MainActor @Sendable (_ reverse: Bool) -> Void) -> Bool {
        guard context == nil else { return true }
        let context = TapContext(onTrigger: onTrigger)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                callback: tapCallback, userInfo: Unmanaged.passUnretained(context).toOpaque())
        else { return false }
        context.port = port
        // The thread's closure keeps the context alive for as long as callbacks can fire.
        let thread = Thread {
            guard let port = context.port else {
                context.ready.signal()
                return
            }
            let runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(
                runLoop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            context.runLoop = runLoop
            context.ready.signal()
            CFRunLoopRun()
        }
        thread.name = "PixelsMatters.CommandTabTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        context.ready.wait()
        self.context = context
        return true
    }

    func stop() {
        guard let context else { return }
        self.context = nil
        if let port = context.port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoop = context.runLoop { CFRunLoopStop(runLoop) }
    }
}

/// State shared with the tap thread. `port` is set before the thread starts and `runLoop`
/// before `ready` is signalled; both are only read afterwards.
private final class TapContext: @unchecked Sendable {
    let onTrigger: @MainActor @Sendable (Bool) -> Void
    let ready = DispatchSemaphore(value: 0)
    var port: CFMachPort?
    var runLoop: CFRunLoop?

    init(onTrigger: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.onTrigger = onTrigger
    }
}

private func tapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    guard let userInfo else { return pass }
    let context = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()
    // The system disables a slow or flooded tap: turn it back on.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let port = context.port { CGEvent.tapEnable(tap: port, enable: true) }
        return pass
    }
    let flags = event.flags
    // Exactly ⌘(⇧)-Tab: ⌘⌥-Tab and ⌘⌃-Tab belong to other apps.
    guard type == .keyDown,
        event.getIntegerValueField(.keyboardEventKeycode) == Int64(KeyCode.tab),
        flags.contains(.maskCommand), !flags.contains(.maskAlternate),
        !flags.contains(.maskControl)
    else { return pass }
    let reverse = flags.contains(.maskShift)
    let onTrigger = context.onTrigger
    Task { @MainActor in onTrigger(reverse) }
    return nil
}
