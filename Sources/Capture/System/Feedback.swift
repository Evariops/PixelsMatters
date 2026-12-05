import AppKit

/// The crosshair over other apps. The overlay never activates PixelsMatters, so that the app
/// being captured keeps its active look; and macOS ignores the cursor set by an app in the
/// background, unless the app's window server connection says it may. That switch is private
/// (SkyLight), resolved at runtime: without it, the pointer stays an arrow and capture works.
@MainActor
enum BackgroundCursor {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias SetPropertyFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    nonisolated(unsafe) private static let skyLight = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let mainConnection = resolve("SLSMainConnectionID", as: MainConnectionFn.self)
    private static let setProperty = resolve("SLSSetConnectionProperty", as: SetPropertyFn.self)

    private static func resolve<T>(_ name: String, as _: T.Type) -> T? {
        guard let skyLight, let symbol = dlsym(skyLight, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }

    static func allow(_ allowed: Bool) {
        guard let mainConnection, let setProperty else { return }
        let connection = mainConnection()
        let status = setProperty(
            connection, connection, "SetsCursorInBackground" as CFString,
            (allowed ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
        if status != 0 { Log.screenshot.debug("Background cursor: \(status)") }
    }
}

/// The shutter sound of macOS's own screenshots, when the user keeps interface sound effects on
/// (System Settings › Sound). The flash on the area says it silently either way.
@MainActor
enum Shutter {
    private static let sound = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        byReference: true)

    static func play() {
        guard UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool ?? true else { return }
        sound?.stop()
        sound?.play()
    }
}
