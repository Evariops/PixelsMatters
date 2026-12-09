import CoreMedia
import CoreVideo
import Foundation
import Metal
import ScreenCaptureKit

/// While the switcher is open, a ScreenCaptureKit stream per on-screen window — up to
/// `maxStreams`, the most recently used — each at the pace of what it shows (`LivePace`): a
/// video plays in its tile at its own rate (up to 30 frames a second), a still window costs 2
/// and its tile keeps the stream's first frame.
/// The window server renders each frame on the GPU into an IOSurface the tile samples as is:
/// nothing is copied, and a stream's frame costs the system about a tenth of a one-shot
/// capture's. Streams light the screen-sharing pill in the menu bar while they run.
///
/// The previewed window's stream runs at full size and hands its frames to the preview, which
/// scales its tile from them.
///
/// Confined to `queue`: frames land there, and every call hops there.
final class WindowStreams: @unchecked Sendable {
    /// A window to stream, with its tile's size and its full size in pixels. Built once, then
    /// only read: its filter is safe to hand to the queue.
    struct Target: @unchecked Sendable {
        let id: WindowID
        let filter: SCContentFilter
        let tile: (width: Int, height: Int)
        let full: (width: Int, height: Int)
    }

    typealias PreviewSink = @Sendable (UncheckedBox<SurfaceCapture>) -> Void

    private let queue = DispatchQueue(label: "com.evariops.pixelsmatters.streams", qos: .userInteractive)
    private let store: ThumbnailStore
    private let textures: CVMetalTextureCache?
    private var streams: [WindowID: Stream] = [:]
    /// The windows past `maxStreams`, kept to start one if it gets previewed.
    private var standby: [WindowID: Target] = [:]
    private var session = 0
    private var previewed: (id: WindowID, sink: PreviewSink)?
    private let lock = NSLock()
    /// Under `lock`: taken on the main thread, checked on `queue`.
    private var gate = StartGate()
    #if BENCH
    /// Under `lock`.
    private var frames = 0
    private var reconfigurations = 0
    #endif
    /// Frames buffered per stream: the one shown, the one it replaced (held while the
    /// switcher's frame in flight may still draw it), the one being handled, and room for the
    /// next.
    private static let queueDepth = 4
    /// Streams at most this many windows: the others keep the open's screenshot, unless
    /// previewed. Streams starting together cost the window server by their number, and up to
    /// 15 were measured.
    static let maxStreams = 16

    init(device: any MTLDevice, store: ThumbnailStore) {
        self.store = store
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        textures = cache
    }

    #if BENCH
    /// Frames received since launch.
    var frameCount: Int { lock.withLock { frames } }

    /// Pace or size changes since launch.
    var reconfigurationCount: Int { lock.withLock { reconfigurations } }

    /// Each stream's frames and pace changes so far, and its pace now.
    func census() -> [(id: WindowID, frames: Int, changes: Int, rate: LivePace.Rate)] {
        queue.sync { streams.values.map { ($0.target.id, $0.frames, $0.changes, $0.pace.rate) } }
    }
    #endif

    /// Stops the streams running and returns the token a later `start` needs.
    func reserve() -> Int {
        let token = lock.withLock { gate.reserve() }
        queue.async { self.stopAll() }
        return token
    }

    /// Streams `targets`, the most recently used first, until `stop` — unless a `reserve` or
    /// `stop` came after `token`'s.
    func start(_ targets: [Target], session: Int, token: Int) {
        queue.async { [self] in
            guard lock.withLock({ gate.admits(token) }) else { return }
            stopAll()
            self.session = session
            for target in targets.prefix(Self.maxStreams) { begin(target) }
            for target in targets.dropFirst(Self.maxStreams) { standby[target.id] = target }
            if let id = previewed?.id { wake(id) }
        }
    }

    func stop() {
        lock.withLock { gate.void() }
        queue.async { [self] in
            stopAll()
            previewed = nil
        }
    }

    /// The previewed window (`nil`: none) gets its frames at full size, handed to `sink` rather
    /// than to its tile.
    func setPreviewed(_ id: WindowID?, sink: PreviewSink?) {
        queue.async { [self] in
            let old = previewed?.id
            previewed = id.flatMap { id in sink.map { (id, $0) } }
            guard old != id else { return }
            if let old, let stream = streams[old] { reconfigure(stream) }
            guard let id else { return }
            if let stream = streams[id] { reconfigure(stream) } else { wake(id) }
        }
    }

    // MARK: Streams

    private func begin(_ target: Target) {
        let stream = Stream(target: target, owner: self)
        let capture = SCStream(
            filter: target.filter, configuration: configuration(for: stream), delegate: stream)
        do {
            try capture.addStreamOutput(stream, type: .screen, sampleHandlerQueue: queue)
        } catch {
            Log.capture.debug("Stream output: \(String(describing: error), privacy: .public)")
            return
        }
        stream.capture = capture
        streams[target.id] = stream
        capture.startCapture { [weak self] error in
            guard let error, let self else { return }
            Log.capture.debug("Stream start: \(String(describing: error), privacy: .public)")
            queue.async { self.end(stream) }
        }
    }

    /// A window left past `maxStreams` streams once previewed.
    private func wake(_ id: WindowID) {
        guard streams[id] == nil, let target = standby.removeValue(forKey: id) else { return }
        begin(target)
    }

    private func configuration(for stream: Stream) -> SCStreamConfiguration {
        let size = isPreviewed(stream) ? stream.target.full : stream.target.tile
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(
            seconds: interval(of: stream, at: stream.pace.rate), preferredTimescale: 6000)
        configuration.queueDepth = Self.queueDepth
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // The shaders' colours: a live tile must match the screenshot it replaces.
        configuration.colorSpaceName = CGColorSpace.sRGB
        return configuration
    }

    private func isPreviewed(_ stream: Stream) -> Bool { previewed?.id == stream.target.id }

    private func interval(of stream: Stream, at rate: LivePace.Rate) -> Double {
        isPreviewed(stream) ? rate.previewInterval : rate.interval
    }

    /// A new pace or size, applied to the running stream: no restart, effective at once.
    private func reconfigure(_ stream: Stream) {
        #if BENCH
        lock.withLock { reconfigurations += 1 }
        #endif
        stream.capture?.updateConfiguration(configuration(for: stream)) { error in
            guard let error else { return }
            Log.capture.debug("Stream update: \(String(describing: error), privacy: .public)")
        }
    }

    /// The stream is over (stopped by the system, or it failed to start): its tile keeps its
    /// last frame.
    fileprivate func end(_ stream: Stream) {
        guard streams[stream.target.id] === stream else { return }
        streams[stream.target.id] = nil
        stream.capture = nil
    }

    private func stopAll() {
        for stream in streams.values {
            guard let capture = stream.capture else { continue }
            try? capture.removeStreamOutput(stream, type: .screen)
            capture.stopCapture { _ in }
            stream.capture = nil
        }
        streams.removeAll()
        standby.removeAll()
        if let textures { CVMetalTextureCacheFlush(textures, 0) }
    }

    // MARK: Frames

    /// A frame of `stream`, on `queue`: shown once the window has moved, if it differs from the
    /// last one shown — the stream sends frames whether or not anything changed — and setting
    /// the pace (see `LivePace`).
    fileprivate func frame(_ sample: CMSampleBuffer, of stream: Stream) {
        guard streams[stream.target.id] === stream, Self.isComplete(sample),
            let pixels = CMSampleBufferGetImageBuffer(sample),
            let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue()
        else { return }
        #if BENCH
        lock.withLock { frames += 1 }
        stream.frames += 1
        #endif
        let sink = previewed?.id == stream.target.id ? previewed?.sink : nil
        // Only frames of the size asked for: around a size change, one of the other size can
        // still come.
        let size = sink == nil ? stream.target.tile : stream.target.full
        guard CVPixelBufferGetWidth(pixels) == size.width else { return }
        let before = stream.pace.rate
        let (show, rate) = stream.pace.frame(FrameSignature(surface), at: Self.now())
        // Probing and moving run at the same rate but for the preview's: no update between them.
        if let rate, interval(of: stream, at: rate) != interval(of: stream, at: before) {
            #if BENCH
            stream.changes += 1
            #endif
            reconfigure(stream)
        }
        guard show else { return }
        if let sink {
            sink(UncheckedBox(SurfaceCapture(surface: surface, pixels: pixels)))
        } else if let textures, let texture = cachedTexture(of: pixels, in: textures) {
            store.set(
                Thumbnail(
                    texture: texture.texture, session: session, isLive: true,
                    backing: FrameMemory(wrapper: texture.wrapper, pixels: pixels)),
                for: stream.target.id)
        }
    }

    private static func isComplete(_ sample: CMSampleBuffer) -> Bool {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let raw = attachments.first?[.status] as? Int
        else { return false }
        return SCFrameStatus(rawValue: raw) == .complete
    }

    private static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    }
}

/// Which `start` may still run: each `reserve` hands out a token, which a later `reserve` or a
/// `void` revokes — the switcher reopened, or closed, before the streams of an open started.
struct StartGate {
    private var generation = 0

    mutating func reserve() -> Int {
        generation += 1
        return generation
    }

    mutating func void() { generation += 1 }

    func admits(_ token: Int) -> Bool { token == generation }
}

extension FrameSignature {
    /// What `surface`, a BGRA frame, shows, read in place.
    init(_ surface: IOSurface) {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        self.init(
            bgra: UnsafeRawPointer(surface.baseAddress), width: surface.width,
            height: surface.height, rowBytes: surface.bytesPerRow)
    }
}

/// What a texture made from a frame reads: valid while both live — the cache's wrapper, which
/// the texture belongs to, and the frame's buffer, which the stream reuses once released.
private final class FrameMemory {
    let wrapper: CVMetalTexture
    let pixels: CVPixelBuffer

    init(wrapper: CVMetalTexture, pixels: CVPixelBuffer) {
        self.wrapper = wrapper
        self.pixels = pixels
    }
}

/// One window's stream and what its frames have told so far. Touched on the owner's queue only.
private final class Stream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let target: WindowStreams.Target
    weak var owner: WindowStreams?
    var capture: SCStream?
    var pace = LivePace()
    #if BENCH
    var frames = 0
    var changes = 0
    #endif

    init(target: WindowStreams.Target, owner: WindowStreams) {
        self.target = target
        self.owner = owner
    }

    func stream(
        _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .screen else { return }
        owner?.frame(sample, of: self)
    }

    /// Stopped by the system — the window closed, or Screen Recording was revoked.
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Log.capture.debug("Stream stopped: \(String(describing: error), privacy: .public)")
        owner?.stopped(self)
    }
}

extension WindowStreams {
    /// From the stream's delegate queue, whichever it is, to `queue`.
    fileprivate func stopped(_ stream: Stream) {
        queue.async { self.end(stream) }
    }
}
