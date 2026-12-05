import AppKit
import ApplicationServices

/// Listens to the keyboard brightness keys. macOS only applies them to displays it can dim itself
/// (the built-in panel, Apple displays); for the others, the handler adjusts the display and the key
/// press is swallowed. Needs the Accessibility permission, like any event tap that changes events.
@MainActor
final class BrightnessKeys {
    /// Returns true when the key press was handled, so that macOS does not see it.
    typealias Handler = (_ up: Bool, _ fine: Bool) -> Bool

    private let handler: Handler
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Key-up events follow their key-down: swallowed if the key-down was.
    private var lastPressWasHandled = false

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt leading to System Settings › Privacy & Security › Accessibility.
    static func requestPermission() {
        // The value of kAXTrustedCheckOptionPrompt, a C global that strict concurrency rejects.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    var isRunning: Bool { tap != nil }

    /// Starts the event tap once the permission is granted; returns whether it runs.
    @discardableResult
    func start() -> Bool {
        guard tap == nil, Self.isTrusted else { return tap != nil }
        let mask = CGEventMask(1) << Self.systemDefinedEventType
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: Self.callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    /// When no display needs the keys any more, or the permission was withdrawn.
    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
    }

    // MARK: Event decoding

    /// NX_SYSDEFINED
    nonisolated static let systemDefinedEventType: UInt64 = 14

    /// Media key events (NX_SUBTYPE_AUX_CONTROL_BUTTONS) pack the key in `data1`:
    /// key code in the high 16 bits, key state (0xA down, 0xB up) in bits 8–15.
    nonisolated static func decode(data1: Int) -> (up: Bool, isDown: Bool)? {
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let state = (data1 & 0xFF00) >> 8
        guard keyCode == 2 || keyCode == 3 else { return nil } // NX_KEYTYPE_BRIGHTNESS_UP / _DOWN
        return (keyCode == 2, state == 0xA)
    }

    /// One press moves by 1/16, like macOS; with Option and Shift, by 1/64. A press down never brightens,
    /// even from below the minimum (a level set with the monitor's own buttons).
    nonisolated static func nextLevel(from level: Double, up: Bool, fine: Bool, minimum: Double) -> Double {
        let step = fine ? 1.0 / 64 : 1.0 / 16
        if up { return min(1, max(minimum, level + step)) }
        return min(level, max(minimum, level - step))
    }

    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        let pass = Unmanaged.passUnretained(event)
        guard let userInfo else { return pass }
        let keys = Unmanaged<BrightnessKeys>.fromOpaque(userInfo).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated { if let tap = keys.tap { CGEvent.tapEnable(tap: tap, enable: true) } }
            return pass
        }
        guard type.rawValue == UInt32(systemDefinedEventType),
              let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8,
              let key = decode(data1: nsEvent.data1) else { return pass }

        let flags = nsEvent.modifierFlags
        let fine = flags.isSuperset(of: [.option, .shift])
        // Option alone opens System Settings › Displays: that one is macOS's.
        let opensSettings = flags.contains(.option) && !flags.contains(.shift)
        let handled = MainActor.assumeIsolated { () -> Bool in
            if opensSettings { return false }
            return key.isDown ? keys.handler(key.up, fine) : keys.lastPressWasHandled
        }
        if key.isDown { MainActor.assumeIsolated { keys.lastPressWasHandled = handled } }
        return handled ? nil : pass
    }
}

/// The system brightness HUD, drawn on a given display (private OSD.framework, as MonitorControl does).
enum BrightnessHUD {
    nonisolated(unsafe) private static let framework = dlopen("/System/Library/PrivateFrameworks/OSD.framework/OSD", RTLD_LAZY)

    @MainActor
    static func show(level: Double, on display: CGDirectDisplayID) {
        // The method is called through a hand-typed C pointer: only where its signature was checked.
        guard PrivateAPI.isVerifiedSystem, framework != nil, let managerClass = NSClassFromString("OSDManager") as? NSObject.Type else { return }
        let sharedManager = NSSelectorFromString("sharedManager")
        let showImage = NSSelectorFromString("showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:")
        guard managerClass.responds(to: sharedManager),
              let manager = managerClass.perform(sharedManager)?.takeUnretainedValue() as? NSObject,
              manager.responds(to: showImage) else { return }
        typealias ShowImage = @convention(c) (AnyObject, Selector, Int64, UInt32, UInt32, UInt32, UInt32, UInt32, Bool) -> Void
        let show = unsafeBitCast(manager.method(for: showImage), to: ShowImage.self)
        // Image 1 is the brightness sun; 16 chiclets like the native HUD.
        show(manager, showImage, 1, display, 0x1F4, 1000, UInt32((level * 16).rounded()), 16, false)
    }
}
