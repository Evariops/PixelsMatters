import CoreGraphics
import ScreenCaptureKit

/// Every pixel of each screen, as it is the moment the shortcut is pressed: the overlay shows
/// it frozen, marks are drawn on it, and the capture is cut from it.
enum Grabber {
    /// The screens of `displays` that could be read; at least one, or it throws.
    static func freeze(_ displays: [CGDirectDisplayID]) async throws -> [FrozenScreen] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let targets = content.displays.filter { displays.contains($0.displayID) }.map(Unchecked.init)
        let screens = await withTaskGroup(of: FrozenScreen?.self) { group in
            for target in targets {
                group.addTask { await freeze(target.value) }
            }
            var screens: [FrozenScreen] = []
            for await screen in group { if let screen { screens.append(screen) } }
            return screens
        }
        guard !screens.isEmpty else { throw GrabError.noImage }
        return screens
    }

    private static func freeze(_ display: SCDisplay) async -> FrozenScreen? {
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
            guard let image = output.sdrImage else { return nil }
            return FrozenScreen(
                display: display.displayID, image: image,
                size: CGSize(width: display.width, height: display.height))
        } catch {
            Log.screenshot.error("Display \(display.displayID) not frozen: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Carries an `SCDisplay` into its child task, read there alone.
    private struct Unchecked<Value>: @unchecked Sendable {
        let value: Value
    }
}

enum GrabError: Error, CustomStringConvertible {
    case noImage

    var description: String { "macOS returned no image." }
}
