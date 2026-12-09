import AppKit
import QuartzCore
import simd

/// The switcher's content: a glass card (the system blurs what is behind the window) under
/// a Metal layer. Flipped, so view coordinates are layout coordinates (points, top-left
/// origin). Shown full-screen by the overlay panel, or in an ordinary window by the lab.
/// Forwards input and the display-refresh tick to its controller.
final class SwitcherView: NSView {
    weak var controller: SwitcherController?
    private(set) var metalLayer: CAMetalLayer
    private let device: any MTLDevice
    private let metalView = NSView()
    private let backdrop = SwitcherView.makeBackdrop(cornerRadius: 24)
    private var link: CADisplayLink?
    /// When the previous frame was shown: each tick gets the time really elapsed.
    private var lastFrame: CFTimeInterval?

    var blurEnabled = true {
        didSet { if !blurEnabled { backdrop.isHidden = true } }
    }

    /// Pixels per point of the screen the switcher opens on, when the host knows it: a panel
    /// moved there while ordered out may still report its former screen's.
    var screenScale: CGFloat? {
        didSet { if screenScale != oldValue { updateDrawableSize() } }
    }

    init(device: any MTLDevice) {
        self.device = device
        metalLayer = Self.makeLayer(device: device)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        backdrop.isHidden = true
        addSubview(backdrop)
        metalView.wantsLayer = true
        metalView.layer = metalLayer
        // Siblings, not nested: the thumbnails must not inherit the backdrop's alpha.
        addSubview(metalView)
        // VoiceOver sees one element; the controller announces each selection.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Window switcher"))
    }

    private static func makeLayer(device: any MTLDevice) -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = true
        // Frames are drawn only on change: two drawables are plenty.
        layer.maximumDrawableCount = 2
        return layer
    }

    /// Where the Metal layer currently sits, in layout coordinates.
    private(set) var canvas = Rect.zero

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    // The panel never activates the app: take the first click anyway.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Places the glass card behind the tiles and fits the Metal layer around it (`nil` hides
    /// both). The layer covers the card, not the screen: a full-screen Retina drawable weighs
    /// ~60 MB, and the layer keeps its drawables between opens. Its size is rounded up to
    /// 128 pt steps so consecutive opens usually reuse the same drawables.
    func place(panel rect: Rect?) {
        guard let rect else {
            backdrop.isHidden = true
            canvas = .zero
            return
        }
        backdrop.frame = Self.nsRect(rect)
        backdrop.isHidden = !blurEnabled

        // Room around the card for the selected tile's lift, ring and shadow.
        let margin: Float = 40
        let step: Float = 128
        let limit = SIMD2(Float(bounds.width), Float(bounds.height))
        let size = simd_min(((rect.size + margin * 2) / step).rounded(.up) * step, limit)
        let origin = simd_max(simd_min(rect.origin - margin, limit - size), .zero)
        let placed = Rect(origin: origin, size: size)
        guard placed != canvas else { return }
        canvas = placed
        metalView.frame = Self.nsRect(placed)
        updateDrawableSize()
    }

    /// Swaps in a fresh layer while the switcher is closed: the old one takes its drawables
    /// (tens of MB each) with it. A layer keeps them for its whole life otherwise.
    func releaseCanvas() {
        place(panel: nil)
        canvas = .zero
        metalLayer = Self.makeLayer(device: device)
        metalView.layer = metalLayer
        metalView.frame = .zero
    }

    private static func nsRect(_ rect: Rect) -> NSRect {
        NSRect(
            x: CGFloat(rect.minX), y: CGFloat(rect.minY), width: CGFloat(rect.width),
            height: CGFloat(rect.height))
    }

    /// Creates the display link ahead of the first open: creating one costs ~90 ms the first
    /// time. It then lives with the view, paused while the switcher is closed.
    func prepareTicking() {
        guard link == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func startTicking() {
        prepareTicking()
        lastFrame = nil
        link?.isPaused = false
    }

    func stopTicking() {
        link?.isPaused = true
    }

    var backingScale: CGFloat {
        screenScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
        controller?.viewDidResize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    override func keyDown(with event: NSEvent) {
        _ = handleNavigation(event)
    }

    /// With ⌘ held — the ⌘-Tab override, or a ⌘ trigger — AppKit offers the key as a key
    /// equivalent first and turns ⌘⎋ into `cancelOperation`, so `keyDown` never sees it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleNavigation(event) || super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        controller?.key(.escape)
    }

    private func handleNavigation(_ event: NSEvent) -> Bool {
        let shift = event.modifierFlags.contains(.shift)
        guard let controller, controller.session.isOpen,
            let key = NavigationKey(keyCode: event.keyCode, shift: shift)
        else { return false }
        controller.key(key)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        controller?.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        controller?.click(at: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        // Inertia keeps scrolling long after the fingers lift: ignore it.
        guard event.momentumPhase.isEmpty else { return }
        // A trackpad reports points; a mouse wheel reports lines, one step each.
        let unit = event.hasPreciseScrollingDeltas ? 1 : SwitcherSession.scrollStep
        let dx = Float(event.scrollingDeltaX) * unit
        let dy = Float(event.scrollingDeltaY) * unit
        controller?.scroll(abs(dx) > abs(dy) ? dx : -dy)
    }

    @objc private func tick(_ link: CADisplayLink) {
        // A frame that ran long, or was skipped, counts in full: fades and timeouts keep time.
        let elapsed = lastFrame.map { link.timestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
        lastFrame = link.timestamp
        controller?.tick(max(0, elapsed))
    }

    private func updateDrawableSize() {
        let scale = backingScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(
            width: max(1, metalView.bounds.width * scale),
            height: max(1, metalView.bounds.height * scale))
    }

    /// Liquid Glass: lighter and more see-through than a material.
    private static func makeBackdrop(cornerRadius radius: CGFloat) -> NSView {
        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = radius
        return glass
    }
}
