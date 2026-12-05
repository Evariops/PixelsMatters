import CoreMedia
import CoreVideo
import Foundation
import Metal
import ScreenCaptureKit

/// A window to capture, fitted into its tile's size in pixels.
struct ThumbnailRequest: Sendable {
    let id: WindowID
    let pixelWidth: Int
    let pixelHeight: Int
    /// The window's own width / height (the tile's may be clamped).
    let windowAspect: Float
}

struct Thumbnail {
    let texture: any MTLTexture
    /// `SwitcherSession.openCount` of the open it was captured for: older means stale.
    let session: Int
}

/// A window at its full size, as the selection's preview shows it.
struct WindowPreview {
    /// The capture's own memory, shown as is by a layer: no copy, no conversion.
    let surface: IOSurface
    /// Held with `surface`, so the capture's buffer is never reused while shown.
    let pixels: CVPixelBuffer
}

/// Where tile thumbnails come from — screenshots in the app, synthetic test cards in the lab.
@MainActor
protocol ThumbnailProviding: AnyObject {
    /// Bumped whenever a thumbnail lands, so the render loop redraws.
    var version: Int { get }
    func thumbnail(for id: WindowID) -> Thumbnail?
    func refresh(_ requests: [ThumbnailRequest], session: Int)
    func cancel()
    /// Drops every thumbnail but those of `ids`.
    func retain(_ ids: Set<WindowID>)
    /// The on-screen window `id` at its full size, or `nil` if it can't be captured.
    func preview(of id: WindowID) async -> WindowPreview?
}

extension ThumbnailProviding {
    func preview(of id: WindowID) async -> WindowPreview? { nil }
}

/// One-shot ScreenCaptureKit screenshots of the on-screen windows, taken in parallel at each
/// open; tiles show the previous one, or the app icon, until theirs lands. Windows that are
/// minimised or on another Space keep their last thumbnail: the window server doesn't render
/// them, so a capture would come back blank.
@MainActor
final class ScreenCaptureThumbnails: ThumbnailProviding {
    private let capturer: Capturer
    private var task: Task<Void, Never>?

    init(device: any MTLDevice) {
        capturer = Capturer(device: device)
    }

    var version: Int { capturer.store.version }

    func thumbnail(for id: WindowID) -> Thumbnail? { capturer.store[id] }

    func refresh(_ requests: [ThumbnailRequest], session: Int) {
        task?.cancel()
        let capturer = self.capturer
        task = Task.detached(priority: .userInitiated) {
            await capturer.capture(requests, session: session)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        capturer.forgetWindows()
    }

    func retain(_ ids: Set<WindowID>) { capturer.store.retain(ids) }

    func preview(of id: WindowID) async -> WindowPreview? {
        let capturer = self.capturer
        return await Task
            .detached(priority: .userInitiated) {
                await capturer.preview(of: id)
            }
            .value?
            .value
    }
}

/// The capture work, off the main thread. Immutable but for its lock-protected state.
private final class Capturer: @unchecked Sendable {
    let device: any MTLDevice
    let store = ThumbnailStore()
    private let lock = NSLock()
    /// The windows ScreenCaptureKit listed at this open, for the previews to reuse.
    private var windows: [WindowID: SCWindow] = [:]

    init(device: any MTLDevice) {
        self.device = device
    }

    func forgetWindows() {
        lock.withLock { windows.removeAll() }
    }

    func capture(_ requests: [ThumbnailRequest], session: Int) async {
        guard !requests.isEmpty else { return }
        let state = Log.signposter.beginInterval("captures")
        defer { Log.signposter.endInterval("captures", state) }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true)
        } catch {
            Log.capture.error("Shareable content: \(String(describing: error), privacy: .public)")
            return
        }
        var windows: [WindowID: SCWindow] = [:]
        for window in content.windows { windows[window.windowID] = window }
        lock.withLock { self.windows = windows }
        await withTaskGroup(of: Void.self) { group in
            for request in requests {
                guard let window = windows[request.id] else { continue }
                let box = UncheckedBox(window)
                group.addTask {
                    guard !Task.isCancelled,
                        let texture = await self.capture(box.value, fitting: request)
                    else { return }
                    self.store.set(Thumbnail(texture: texture, session: session), for: request.id)
                }
            }
        }
    }

    /// The window fitted into `request`. Asked for in sRGB, the image comes back in the
    /// shaders' format and is uploaded as is: no colour conversion, about six times less CPU.
    /// (`captureSampleBuffer` would hand over its IOSurface with no copy at all, but lands
    /// a batch about 100 ms later.)
    private func capture(
        _ window: SCWindow, fitting request: ThumbnailRequest
    ) async
        -> (any MTLTexture)?
    {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let content = filter.contentRect.isEmpty ? window.frame : filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        // The window's own aspect fitted into the tile, never above its native pixels.
        // Without an explicit size the output is 1920×1080 with the window letterboxed in it.
        let fit = min(
            CGFloat(request.pixelWidth) / content.width,
            CGFloat(request.pixelHeight) / content.height, scale)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((content.width * fit).rounded()))
        configuration.height = max(1, Int((content.height * fit).rounded()))
        // Single-window captures include the drop shadow by default, which shrinks the window
        // inside the image and shifts it up (the shadow is deeper below).
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration)
            return TextureFactory.texture(device: device, image: image)
        } catch {
            Log.capture.debug("Capture failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

extension Capturer {
    /// Window `id` at its full size in pixels. As an IOSurface, which a layer shows with no
    /// copy (about 0.1 ms of main-thread time, where a `CGImage` this size costs ~4 ms).
    func preview(of id: WindowID) async -> UncheckedBox<WindowPreview>? {
        guard let window = await shareableWindow(id) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let content = filter.contentRect.isEmpty ? window.frame : filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((content.width * scale).rounded()))
        configuration.height = max(1, Int((content.height * scale).rounded()))
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        do {
            let sample = try await SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: configuration)
            guard let pixels = CMSampleBufferGetImageBuffer(sample),
                let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue()
            else { return nil }
            return UncheckedBox(WindowPreview(surface: surface, pixels: pixels))
        } catch {
            Log.capture.debug("Preview failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The `SCWindow` of `id`: from this open's listing, or listed afresh when the
    /// thumbnails haven't fetched one yet.
    private func shareableWindow(_ id: WindowID) async -> SCWindow? {
        if let window = lock.withLock({ windows[id] }) { return window }
        let content = try? await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: true)
        return content?.windows.first { $0.windowID == id }
    }
}

/// Carries what isn't `Sendable` (an `SCWindow`, a `CVPixelBuffer`) into a child task or out of
/// a detached one. Sound: created on one side, read once by a single consumer on the other.
private struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Thumbnails by window, written by capture tasks and read by the render loop.
final class ThumbnailStore: @unchecked Sendable {
    private let lock = NSLock()
    private var thumbnails: [WindowID: Thumbnail] = [:]
    private var counter = 0

    var version: Int { lock.withLock { counter } }

    subscript(id: WindowID) -> Thumbnail? { lock.withLock { thumbnails[id] } }

    func set(_ thumbnail: Thumbnail, for id: WindowID) {
        lock.withLock {
            thumbnails[id] = thumbnail
            counter += 1
        }
    }

    func retain(_ ids: Set<WindowID>) {
        lock.withLock { thumbnails.dropKeys { !ids.contains($0) } }
    }
}
