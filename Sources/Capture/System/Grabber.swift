import AppKit
import ScreenCaptureKit

/// Every pixel of each screen, as it is the moment the shortcut is pressed: the overlay shows
/// it frozen, marks are drawn on it, and the capture is cut from it.
///
/// The displays ScreenCaptureKit lists are kept from one capture to the next: listing them
/// also lists every window, a round trip a press can do without. A display change forgets them.
@MainActor
final class Grabber {
    /// Each read only in the child task that freezes it.
    private var displays: [Unchecked<SCDisplay>]?
    private var observer: (any NSObjectProtocol)?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displays = nil }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// The screens of `ids` that could be read, each with its windows; at least one, or it throws.
    func freeze(_ ids: [CGDirectDisplayID]) async throws -> [FrozenScreen] {
        let start = ContinuousClock.now
        // Read with the pixels, so that a window's outline fits the frozen picture. A
        // millisecond or so, and no Screen Recording needed for the frames alone.
        let rows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let wasKept = displays != nil
        var screens = await Self.freeze(ids, among: try await known())
        // Kept from before, and no longer what macOS has: listed again, once.
        if screens.count < ids.count, wasKept {
            displays = nil
            screens = await Self.freeze(ids, among: try await known())
        }
        guard !screens.isEmpty else { throw GrabError.noImage }
        for index in screens.indices {
            screens[index].windows = ScreenWindows(rows: rows, display: CGDisplayBounds(screens[index].display))
        }
        let elapsed = Int((start.duration(to: .now) / .milliseconds(1)).rounded())
        Log.capture.info("Froze \(screens.count) of \(ids.count) displays in \(elapsed) ms")
        return screens
    }

    private func known() async throws -> [Unchecked<SCDisplay>] {
        if let displays { return displays }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let known = content.displays.map(Unchecked.init)
        displays = known
        return known
    }

    private nonisolated static func freeze(
        _ ids: [CGDirectDisplayID], among displays: [Unchecked<SCDisplay>]
    ) async -> [FrozenScreen] {
        let targets = displays.filter { ids.contains($0.value.displayID) }
        return await withTaskGroup(of: FrozenScreen?.self) { group in
            for target in targets {
                group.addTask { await freeze(target.value) }
            }
            var screens: [FrozenScreen] = []
            for await screen in group { if let screen { screens.append(screen) } }
            return screens
        }
    }

    private nonisolated static func freeze(_ display: SCDisplay) async -> FrozenScreen? {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCScreenshotConfiguration()
        configuration.width = Int((CGFloat(display.width) * scale).rounded())
        configuration.height = Int((CGFloat(display.height) * scale).rounded())
        configuration.showsCursor = false
        // Tone-mapped like the screen shows it: in the display's color space, as macOS's own.
        configuration.dynamicRange = .sdr
        do {
            let output = try await SCScreenshotManager.captureScreenshot(
                contentFilter: filter, configuration: configuration)
            guard let image = output.sdrImage else {
                Log.capture.error("Display \(display.displayID) not frozen: no image")
                return nil
            }
            return FrozenScreen(
                display: display.displayID, image: image,
                size: CGSize(width: display.width, height: display.height))
        } catch {
            Log.capture.error("Display \(display.displayID) not frozen: \(Log.describe(error), privacy: .public)")
            return nil
        }
    }

    /// The shape of `window`, from a picture of it alone; nil when macOS doesn't give one in time,
    /// or the window is no longer as it froze. A moment after the freeze: only the shape of its
    /// corners is used, which moves with the window.
    nonisolated static func corners(of window: ScreenWindow, scale: CGFloat) async -> WindowCorners? {
        await Deadline.value(within: .seconds(1)) {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let target = content.windows.first(where: { $0.windowID == window.id }),
                    target.frame.size == window.frame.size
                else { return nil }
                let configuration = SCStreamConfiguration()
                configuration.width = Int((window.frame.width * scale).rounded())
                configuration.height = Int((window.frame.height * scale).rounded())
                configuration.ignoreShadowsSingleWindow = true
                configuration.includeChildWindows = false
                configuration.showsCursor = false
                let picture = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration)
                return WindowCorners(picture: picture)
            } catch {
                Log.capture.notice("Window corners left as they were: \(Log.describe(error), privacy: .public)")
                return nil
            }
        }
    }

    /// Carries an `SCDisplay` into the child task that reads it. Kept between captures, never
    /// read anywhere else.
    private struct Unchecked<Value>: @unchecked Sendable {
        let value: Value
    }
}

enum GrabError: Error, CustomStringConvertible {
    case noImage

    var description: String { String(localized: "macOS returned no image.") }
}
