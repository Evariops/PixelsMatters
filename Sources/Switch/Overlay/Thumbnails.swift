import CoreMedia
import CoreVideo
import Foundation
import Metal
import MetalPerformanceShaders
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
    /// A live frame: newer than the open's screenshot.
    var isLive = false
    /// What owns the memory `texture` reads, held as long as it may be drawn — by the
    /// thumbnail, then by the frames that drew it until the GPU is done: the stream reuses the
    /// buffers released.
    var backing: AnyObject?
}

/// A capture as an IOSurface — the capture's own memory, shown by a layer or sampled by the
/// shaders as is: no copy, no conversion.
struct SurfaceCapture {
    let surface: IOSurface
    /// Held with `surface`, so the capture's buffer is never reused while shown.
    let pixels: CVPixelBuffer
}

/// Where tile thumbnails come from — screenshots and streams in the app, synthetic test cards
/// in the lab.
@MainActor
protocol ThumbnailProviding: AnyObject {
    /// Bumped whenever a thumbnail lands, so the render loop redraws.
    var version: Int { get }
    func thumbnail(for id: WindowID) -> Thumbnail?
    /// Captures these windows, then keeps their thumbnails live until `cancel`.
    func refresh(_ requests: [ThumbnailRequest], session: Int)
    /// Stops the captures and the live thumbnails, the preview's included.
    func cancel()
    /// Drops every thumbnail but those of `ids`.
    func retain(_ ids: Set<WindowID>)
    /// The on-screen window `id` at its full size, or `nil` if it can't be captured.
    func preview(of id: WindowID) async -> SurfaceCapture?
    /// A newer full-size capture of `request.id`: scaled into the tile, it becomes the
    /// thumbnail.
    func update(from capture: SurfaceCapture, fitting request: ThumbnailRequest, session: Int)
    /// The window the preview shows (`nil`: none): its live frames come at full size, to
    /// `onFrame`, instead of going to its tile.
    func setPreviewed(_ id: WindowID?, onFrame: (@MainActor (SurfaceCapture) -> Void)?)
}

extension ThumbnailProviding {
    func preview(of id: WindowID) async -> SurfaceCapture? { nil }
    func update(from capture: SurfaceCapture, fitting request: ThumbnailRequest, session: Int) {}
    func setPreviewed(_ id: WindowID?, onFrame: (@MainActor (SurfaceCapture) -> Void)?) {}
}

/// A ScreenCaptureKit stream per on-screen window from each open on (`WindowStreams`): its
/// first frame is the tile's thumbnail, and its next keep it live while the window moves.
/// Windows past the streams' cap get a one-shot screenshot instead. Tiles show the previous
/// thumbnail, or the app icon, until theirs lands. Windows that are minimised or on another
/// Space keep their last thumbnail: the window server doesn't render them, so a capture would
/// come back blank.
@MainActor
final class ScreenCaptureThumbnails: ThumbnailProviding {
    private let capturer: Capturer
    private var task: Task<Void, Never>?

    init(device: any MTLDevice) {
        capturer = Capturer(device: device)
    }

    var version: Int { capturer.store.version }

    #if BENCH
    /// Live frames received since launch, still or not.
    var frameCount: Int { capturer.streams.frameCount }

    /// Pace or size changes of the streams since launch.
    var reconfigurationCount: Int { capturer.streams.reconfigurationCount }

    var streamCensus: [(id: WindowID, frames: Int, changes: Int, rate: LivePace.Rate)] {
        capturer.streams.census()
    }

    /// Thumbnails set per window since launch.
    var updateCounts: [WindowID: Int] { capturer.store.updateCounts }

    /// When each window's first live thumbnail landed since `resetFirstLive`, in ms of uptime.
    var firstLiveTimes: [WindowID: Double] { capturer.store.firstLiveTimes }

    func resetFirstLive() { capturer.store.resetFirstLive() }
    #endif

    func thumbnail(for id: WindowID) -> Thumbnail? { capturer.store[id] }

    func refresh(_ requests: [ThumbnailRequest], session: Int) {
        task?.cancel()
        let capturer = self.capturer
        let token = capturer.streams.reserve()
        task = Task.detached(priority: .userInitiated) {
            await capturer.open(requests, session: session, token: token)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        capturer.forget()
    }

    func retain(_ ids: Set<WindowID>) { capturer.store.retain(ids) }

    func preview(of id: WindowID) async -> SurfaceCapture? {
        let capturer = self.capturer
        return await Task
            .detached(priority: .userInitiated) {
                await capturer.preview(of: id)
            }
            .value?
            .value
    }

    func update(from capture: SurfaceCapture, fitting request: ThumbnailRequest, session: Int) {
        capturer.thumbnail(from: capture, fitting: request, session: session)
    }

    /// Frames come on the streams' queue: each goes on to `onFrame` on the main thread.
    func setPreviewed(_ id: WindowID?, onFrame: (@MainActor (SurfaceCapture) -> Void)?) {
        guard let onFrame else {
            capturer.streams.setPreviewed(id, sink: nil)
            return
        }
        let handler = UncheckedBox(onFrame)
        capturer.streams.setPreviewed(id) { frame in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { handler.value(frame.value) }
            }
        }
    }
}

/// The capture work, off the main thread. Immutable but for its lock-protected state.
private final class Capturer: @unchecked Sendable {
    let device: any MTLDevice
    let store = ThumbnailStore()
    let streams: WindowStreams
    private let lock = NSLock()
    /// The windows ScreenCaptureKit listed at this open, for the streams and previews to reuse.
    private var windows: [WindowID: SCWindow] = [:]
    /// Scales the preview's captures into their tile (main thread only).
    private let scaling: (queue: any MTLCommandQueue, scaler: MPSImageLanczosScale)?
    /// The preview's captures as textures (main thread only).
    private let textures: CVMetalTextureCache?

    init(device: any MTLDevice) {
        self.device = device
        streams = WindowStreams(device: device, store: store)
        scaling =
            MPSSupportsMTLDevice(device)
            ? device.makeCommandQueue().map { ($0, MPSImageLanczosScale(device: device)) } : nil
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        textures = cache
    }

    /// The switcher closed: the streams stop, and this open's listing goes.
    func forget() {
        streams.stop()
        lock.withLock { windows.removeAll() }
        if let textures { CVMetalTextureCacheFlush(textures, 0) }
    }

    /// The open's thumbnails: a stream per window, started at once, the most recently used
    /// first — they start one after the other, about 50 ms apart — and a screenshot of each
    /// window past the streams' cap. Not a screenshot of every window first: the streams'
    /// first frames come about as soon, and screenshots taken while streams start come
    /// several times slower.
    func open(_ requests: [ThumbnailRequest], session: Int, token: Int) async {
        guard !requests.isEmpty else { return }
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
        let targets = requests.compactMap { request -> WindowStreams.Target? in
            guard let window = windows[request.id] else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            return WindowStreams.Target(
                id: request.id, filter: filter,
                tile: Self.size(of: window, filter, fitting: request),
                full: Self.size(of: window, filter, fitting: nil))
        }
        guard !Task.isCancelled else { return }
        streams.start(targets, session: session, token: token)
        let streamed = Set(targets.prefix(WindowStreams.maxStreams).map(\.id))
        let state = Log.signposter.beginInterval("captures")
        defer { Log.signposter.endInterval("captures", state) }
        await withTaskGroup(of: Void.self) { group in
            for request in requests where !streamed.contains(request.id) {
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
        let configuration = Self.configuration(Self.size(of: window, filter, fitting: request))
        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration)
            return TextureFactory.texture(device: device, image: image)
        } catch {
            Log.capture.debug("Capture failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The window's own aspect fitted into the tile (or at full size without a request),
    /// never above its native pixels. Without an explicit size the output is 1920×1080 with
    /// the window letterboxed in it.
    private static func size(
        of window: SCWindow, _ filter: SCContentFilter, fitting request: ThumbnailRequest?
    ) -> (width: Int, height: Int) {
        let content = filter.contentRect.isEmpty ? window.frame : filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        let fit =
            request.map {
                min(
                    CGFloat($0.pixelWidth) / content.width,
                    CGFloat($0.pixelHeight) / content.height, scale)
            } ?? scale
        return (
            max(1, Int((content.width * fit).rounded())),
            max(1, Int((content.height * fit).rounded()))
        )
    }

    private static func configuration(_ size: (width: Int, height: Int)) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        // Single-window captures include the drop shadow by default, which shrinks the window
        // inside the image and shifts it up (the shadow is deeper below).
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        // The shaders' colours: a live tile must match the screenshot it replaces.
        configuration.colorSpaceName = CGColorSpace.sRGB
        return configuration
    }
}

// MARK: - Preview

extension Capturer {
    /// Window `id` at its full size in pixels, at once, for the preview to show before its
    /// stream turns full size. As an IOSurface, which a layer shows with no copy (about 0.1 ms
    /// of main-thread time, where a `CGImage` this size costs ~4 ms).
    func preview(of id: WindowID) async -> UncheckedBox<SurfaceCapture>? {
        guard let window = await shareableWindow(id) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = Self.configuration(Self.size(of: window, filter, fitting: nil))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        do {
            let sample = try await SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: configuration)
            guard let pixels = CMSampleBufferGetImageBuffer(sample),
                let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue()
            else { return nil }
            return UncheckedBox(SurfaceCapture(surface: surface, pixels: pixels))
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

    /// `capture` (full size) scaled into `request` on the GPU, then stored as the thumbnail.
    /// Its IOSurface is read in place, never copied; Lanczos, as a tile is several times
    /// smaller than the window and plain sampling would make text shimmer. The capture is
    /// held until the GPU has read it.
    ///
    /// Each scale writes a texture of its own: one the switcher may still be drawing is never
    /// overwritten, which reusing one would need a wait across the two command queues for.
    func thumbnail(from capture: SurfaceCapture, fitting request: ThumbnailRequest, session: Int) {
        let surface = capture.surface
        let fit = min(
            Double(request.pixelWidth) / Double(surface.width),
            Double(request.pixelHeight) / Double(surface.height), 1)
        let target = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: max(1, Int((Double(surface.width) * fit).rounded())),
            height: max(1, Int((Double(surface.height) * fit).rounded())), mipmapped: false)
        target.usage = [.shaderRead, .shaderWrite]
        target.storageMode = .private
        guard let scaling, let textures, let commands = scaling.queue.makeCommandBuffer(),
            let input = cachedTexture(of: capture.pixels, in: textures),
            let output = device.makeTexture(descriptor: target)
        else { return }
        scaling.scaler.encode(
            commandBuffer: commands, sourceTexture: input.texture, destinationTexture: output)
        let store = self.store
        let done = UncheckedBox((capture, input.wrapper, output))
        commands.addCompletedHandler { buffer in
            let (_, _, texture) = done.value
            guard buffer.status == .completed else {
                Log.capture.debug(
                    "Tile scale failed: \(String(describing: buffer.error), privacy: .public)")
                return
            }
            store.set(
                Thumbnail(texture: texture, session: session, isLive: true), for: request.id)
        }
        commands.commit()
    }
}

/// `pixels` as a texture through `cache`: no copy, and no new texture object for a buffer
/// handed back again. Valid while `wrapper` and `pixels` live.
func cachedTexture(
    of pixels: CVPixelBuffer, in cache: CVMetalTextureCache
) -> (texture: any MTLTexture, wrapper: CVMetalTexture)? {
    var wrapper: CVMetalTexture?
    CVMetalTextureCacheCreateTextureFromImage(
        nil, cache, pixels, nil, .bgra8Unorm, CVPixelBufferGetWidth(pixels),
        CVPixelBufferGetHeight(pixels), 0, &wrapper)
    guard let wrapper, let texture = CVMetalTextureGetTexture(wrapper) else { return nil }
    return (texture, wrapper)
}

/// Carries what isn't `Sendable` (an `SCWindow`, a capture) into a child task, out of a
/// detached one, or across queues. Sound: created on one side, read once by a single consumer
/// on the other.
struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Thumbnails by window, written by capture tasks and streams, read by the render loop.
final class ThumbnailStore: @unchecked Sendable {
    private let lock = NSLock()
    private var thumbnails: [WindowID: Thumbnail] = [:]
    private var counter = 0
    #if BENCH
    private var updates: [WindowID: Int] = [:]
    private var firstLive: [WindowID: Double] = [:]
    #endif

    var version: Int { lock.withLock { counter } }

    subscript(id: WindowID) -> Thumbnail? { lock.withLock { thumbnails[id] } }

    func set(_ thumbnail: Thumbnail, for id: WindowID) {
        lock.withLock {
            // The open's screenshot, landing after a live frame of the same open, is older.
            if !thumbnail.isLive, let current = thumbnails[id], current.isLive,
                current.session == thumbnail.session
            {
                return
            }
            thumbnails[id] = thumbnail
            counter += 1
            #if BENCH
            updates[id, default: 0] += 1
            if thumbnail.isLive, firstLive[id] == nil {
                firstLive[id] = Double(DispatchTime.now().uptimeNanoseconds) / 1e6
            }
            #endif
        }
    }

    func retain(_ ids: Set<WindowID>) {
        lock.withLock { thumbnails.dropKeys { !ids.contains($0) } }
    }

    #if BENCH
    /// Thumbnails set per window since launch.
    var updateCounts: [WindowID: Int] { lock.withLock { updates } }

    var firstLiveTimes: [WindowID: Double] { lock.withLock { firstLive } }

    func resetFirstLive() { lock.withLock { firstLive.removeAll() } }
    #endif
}
