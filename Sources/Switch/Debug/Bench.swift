#if BENCH
import AppKit
import Metal

/// `make bench`: the switcher's hot paths timed and their heap allocations counted, in a release build.
/// System scenarios read this Mac's real windows (and capture them, with Screen Recording);
/// the switcher scenarios drive the real controller with synthetic windows, off screen.
/// Times are main-thread CPU time (waits excluded) and allocations the main thread's; the
/// capture scenario reports the whole process's CPU, its work running on other threads.
@MainActor
package enum Bench {
    package static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("No Metal device")
            return
        }
        let system = SystemWindowSource()
        let snapshot = system.snapshot()
        let otherSpaces = snapshot.windows.filter(\.isOnOtherSpace).map(\.appName)
        print(
            "Switch bench — \(snapshot.windows.count) admitted / \(snapshot.allIDs.count) windows, "
                + "on other Spaces: \(otherSpaces)")
        print(header)

        measure("enumerate: snapshot", iterations: 200) { _ = system.snapshot() }
        let tracker = FocusTracker(
            source: system, elements: WindowElements(), onFocus: { _ in }, onClosed: { _ in })
        tracker.sample(rebaseline: true)
        measure("focus change: sample", iterations: 200) { tracker.sample(rebaseline: false) }

        for count in [12, 40] {
            session(count: count)
            controller(device: device, count: count)
        }
        textures(device: device)
        capture(device: device, system: system)
    }

    // MARK: Scenarios

    private static func session(count: Int) {
        let windows = synthetic(count)
        let snapshot = WindowSnapshot(
            windows: windows, allIDs: Set(windows.map(\.id)), front: windows.first?.id)
        var session = SwitcherSession()
        measure("session \(count): open + close", iterations: 2000) {
            session.open(snapshot, viewport: viewport)
            session.close()
        }
        let ratios = windows.map(\.aspectRatio)
        measure("session \(count): layout", iterations: 2000) {
            _ = Layout(aspectRatios: ratios, viewport: viewport)
        }
        session.open(snapshot, viewport: viewport)
        let centers = session.layout.tiles.map(\.frame.center)
        var index = 0
        measure("session \(count): hover", iterations: 20000) {
            index = (index + 7) % centers.count
            session.hover(at: centers[index], displayed: session.layout.tiles)
        }
        measure("session \(count): Tab", iterations: 20000) { _ = session.navigation(.tab) }
        measure("session \(count): arrow", iterations: 20000) { _ = session.navigation(.down) }
        var emphasis = Emphasis()
        emphasis.snap(to: windows[0].id)
        measure("emphasis \(count): settled", iterations: 20000) {
            _ = emphasis.advance(by: 1.0 / 120, toward: windows[0].id)
        }
        var step = 0
        measure("emphasis \(count): gliding", iterations: 20000) {
            step += 1
            _ = emphasis.advance(by: 1.0 / 120, toward: windows[(step / 24) % count].id)
        }
    }

    private static func controller(device: any MTLDevice, count: Int) {
        let source = BenchSource(windows: synthetic(count))
        guard
            let controller = try? SwitcherController(
                device: device, source: source, thumbnails: BenchThumbnails(device: device))
        else { return }
        controller.view.setFrameSize(
            NSSize(width: CGFloat(viewport.width), height: CGFloat(viewport.height)))
        controller.host = BenchHost(size: controller.view.frame.size)
        // Labels and icons rasterised once, as after a few opens.
        for _ in 0..<20 {
            controller.open()
            for _ in 0..<4 { controller.tick(1.0 / 120) }
            controller.close()
        }
        measure("controller \(count): open + close", iterations: 200) {
            controller.open()
            controller.close()
        }
        controller.open()
        for _ in 0..<60 { controller.tick(1.0 / 120) }
        measure("controller \(count): tick, idle", iterations: 20000) {
            controller.tick(1.0 / 120)
        }
        var frame = 0
        measure("controller \(count): tick, animating", iterations: 1200) {
            frame += 1
            if frame % 24 == 0 { controller.key(.tab) }
            controller.tick(1.0 / 120)
        }
        // The same frames drawn into a texture: the encoding alone, without the wait for a
        // drawable that makes the line above noisy.
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 2560, height: 1600, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        controller.benchTarget = device.makeTexture(descriptor: descriptor)
        measure("controller \(count): frame, encoding", iterations: 1200) {
            frame += 1
            if frame % 24 == 0 { controller.key(.tab) }
            controller.tick(1.0 / 120)
        }
        controller.benchTarget = nil
        let centers = controller.session.layout.tiles.map {
            CGPoint(x: CGFloat($0.frame.center.x), y: CGFloat($0.frame.center.y))
        }
        controller.benchActivatePointer()
        var index = 0
        measure("controller \(count): pointer move", iterations: 20000) {
            index = (index + 7) % centers.count
            controller.pointerMoved(to: centers[index])
        }
        controller.close()
    }

    private static func textures(device: any MTLDevice) {
        let labels = LabelTextures(device: device)
        var id: WindowID = 1_000_000
        let pid = ProcessInfo.processInfo.processIdentifier
        measure("label: rasterise", iterations: 200) {
            id += 1
            var budget = RasterBudget(1)
            let window = WindowDescriptor(
                id: id, pid: pid, appName: "Bench", title: "A window title of a usual length — 42",
                frame: Rect(x: 0, y: 0, width: 1440, height: 900))
            _ = labels.label(for: window, maxAspect: 9, budget: &budget)
        }
        // A capture as ScreenCaptureKit returns it when asked for sRGB.
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue),
            let image = context.makeImage()
        else { return }
        measure("thumbnail: sRGB capture → texture", iterations: 200) {
            _ = TextureFactory.texture(device: device, image: image)
        }
    }

    /// Real captures of this Mac's on-screen windows: wall time until the last one lands, and
    /// the process's CPU time (the work runs on background threads).
    private static func capture(device: any MTLDevice, system: SystemWindowSource) {
        if let filter, !"capture".contains(filter) { return }
        let windows = system.snapshot().windows.filter(\.isOnScreen)
        guard CGPreflightScreenCaptureAccess(), !windows.isEmpty else {
            print("capture: skipped (needs Screen Recording and on-screen windows)")
            return
        }
        let thumbnails = ScreenCaptureThumbnails(device: device)
        let requests = windows.map { window in
            let height: Float = 220
            return ThumbnailRequest(
                id: window.id, pixelWidth: Int(height * window.aspectRatio * 2),
                pixelHeight: Int(height * 2), windowAspect: window.aspectRatio)
        }
        var walls: [Double] = []
        var cpus: [Double] = []
        for round in 0..<(1 + 5 * repeats) {
            let start = thumbnails.version
            let cpu = processCPU()
            let wall = DispatchTime.now().uptimeNanoseconds
            thumbnails.refresh(requests, session: round)
            let deadline = Date().addingTimeInterval(5)
            while thumbnails.version - start < requests.count, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            }
            guard round > 0 else { continue }  // warm-up
            walls.append(Double(DispatchTime.now().uptimeNanoseconds - wall) / 1e6)
            cpus.append((processCPU() - cpu) * 1e3)
        }
        preview(thumbnails, of: windows)
        let landed = requests.filter { thumbnails.thumbnail(for: $0.id) != nil }.count
        print(
            row(
                "capture \(landed)/\(requests.count): wall", value: median(walls), unit: "ms",
                allocs: nil))
        print(row("capture: process CPU", value: median(cpus), unit: "ms", allocs: nil))
    }

    /// The selection's preview: the largest on-screen window captured at full size, wall
    /// time until it lands.
    private static func preview(
        _ thumbnails: ScreenCaptureThumbnails, of windows: [WindowDescriptor]
    ) {
        let area = { (window: WindowDescriptor) in window.frame.width * window.frame.height }
        guard let largest = windows.max(by: { area($0) < area($1) }) else { return }
        var walls: [Double] = []
        var size = "none"
        for _ in 0..<(1 + 5 * repeats) {
            let wall = DispatchTime.now().uptimeNanoseconds
            var done = false
            Task {
                if let preview = await thumbnails.preview(of: largest.id) {
                    let surface = preview.surface
                    size = "\(IOSurfaceGetWidth(surface))×\(IOSurfaceGetHeight(surface))"
                }
                done = true
            }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
            walls.append(Double(DispatchTime.now().uptimeNanoseconds - wall) / 1e6)
        }
        print(
            row(
                "preview \(size) px: wall", value: median(Array(walls.dropFirst())), unit: "ms",
                allocs: nil))
    }

    // MARK: Measuring

    private static let viewport = Rect(x: 0, y: 0, width: 1728, height: 1117)

    private static var header: String {
        "scenario".padding(toLength: 38, withPad: " ", startingAt: 0) + "       CPU/op   allocs/op"
    }

    /// `make bench FILTER=…` runs the scenarios whose name contains it; `REPEAT=n` multiplies
    /// iterations (for a profiler).
    private static let filter = CommandLine.arguments.drop { $0 != "--bench" }.dropFirst().first
    private static let repeats = Int(ProcessInfo.processInfo.environment["REPEAT"] ?? "") ?? 1

    private static func measure(_ name: String, iterations: Int, _ body: () -> Void) {
        if let filter, !name.contains(filter) { return }
        let iterations = iterations * repeats
        for _ in 0..<max(3, iterations / 10) { autoreleasepool { body() } }
        var samples: [Double] = []
        let batch = max(1, iterations / 10)
        for _ in 0..<10 {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            for _ in 0..<batch { autoreleasepool { body() } }
            let elapsed = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
            samples.append(Double(elapsed) / Double(batch))
        }
        let allocations = Allocations.count {
            for _ in 0..<iterations { autoreleasepool { body() } }
        }
        let nanoseconds = median(samples)
        let (value, unit) =
            nanoseconds >= 1e6
            ? (nanoseconds / 1e6, "ms")
            : nanoseconds >= 1e3 ? (nanoseconds / 1e3, "µs") : (nanoseconds, "ns")
        print(
            row(
                name, value: value, unit: unit,
                allocs: Double(allocations) / Double(iterations)))
    }

    private static func row(
        _ name: String, value: Double, unit: String, allocs: Double?
    )
        -> String
    {
        let time = String(format: "%9.2f %@", value, unit)
        let allocations = allocs.map { String(format: "%11.1f", $0) } ?? "          —"
        return name.padding(toLength: 38, withPad: " ", startingAt: 0) + time + " " + allocations
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static func processCPU() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return user + system
    }

    /// Windows of assorted shapes, owned by this process (so app icons resolve).
    private static func synthetic(_ count: Int) -> [WindowDescriptor] {
        let sizes: [SIMD2<Float>] = [
            [1440, 900], [540, 960], [2520, 1080], [800, 800], [1024, 768], [1600, 400],
        ]
        let pid = ProcessInfo.processInfo.processIdentifier
        return (0..<count)
            .map { index in
                WindowDescriptor(
                    id: WindowID(100 + index), pid: pid, appName: "App \(index % 7)",
                    title: "Window \(index) — a document with a fairly long name.txt",
                    frame: Rect(origin: .zero, size: sizes[index % sizes.count]),
                    isOnScreen: index % 5 != 4, isHidden: false)
            }
    }
}

@MainActor
private final class BenchSource: WindowSourceProviding {
    private let prepared: WindowSnapshot

    init(windows: [WindowDescriptor]) {
        prepared = WindowSnapshot(
            windows: windows, allIDs: Set(windows.map(\.id)), front: windows.first?.id)
    }

    func snapshot() -> WindowSnapshot { prepared }
}

/// One blank texture per window at its requested size, made on first request.
@MainActor
private final class BenchThumbnails: ThumbnailProviding {
    private let device: any MTLDevice
    private var store: [WindowID: Thumbnail] = [:]
    private(set) var version = 0

    init(device: any MTLDevice) {
        self.device = device
    }

    func thumbnail(for id: WindowID) -> Thumbnail? { store[id] }

    func refresh(_ requests: [ThumbnailRequest], session: Int) {
        for request in requests where store[request.id] == nil {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: request.pixelWidth,
                height: request.pixelHeight, mipmapped: false)
            guard let texture = device.makeTexture(descriptor: descriptor) else { continue }
            store[request.id] = Thumbnail(texture: texture, session: session)
            version += 1
        }
    }

    func cancel() {}
    func retain(_ ids: Set<WindowID>) {}
}

@MainActor
private final class BenchHost: SwitcherHost {
    private let size: CGSize

    init(size: CGSize) {
        self.size = size
    }

    var isPersistent: Bool { false }
    func targetSize() -> CGSize { size }
    func prepare() -> CGSize { size }
    func present() {}
    func dismiss() {}
    func setOpacity(_ opacity: CGFloat) {}
}
#endif
