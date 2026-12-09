import AppKit

/// The selection's preview: the selected window drawn where it is, as if brought to the
/// front. No window moves — public API can raise a window but not put
/// it back at its place in the z-order — so whatever is picked, the real order is untouched.
///
/// One transparent, click-through panel per screen, just below the switcher's: a window on
/// another display is previewed on that display, and one across two shows on both. On the
/// switcher's screen the panel is behind the card, whose glass blurs it like any window.
@MainActor
final class SelectionPreview {
    private struct Screen {
        /// AppKit coordinates (origin at the bottom left of the main screen).
        let frame: CGRect
        let panel: NSPanel
        let window: NSView
    }

    private var screens: [Screen] = []
    /// The panels are on screen (transparent but for the preview).
    private var isPresented = false
    /// A window's corner radius, which windows don't report: the shadow can only approximate
    /// it, and the corners vary with the window's style (toolbar or not).
    private static let windowCornerRadius: CGFloat = 16

    /// Draws `contents` (an IOSurface) over `frame`, a window frame in CoreGraphics
    /// coordinates.
    func show(_ contents: IOSurface, over frame: Rect) {
        present()
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        for screen in screens {
            // The screen's top-left corner, in CoreGraphics coordinates.
            let origin = SIMD2(
                Float(screen.frame.minX), Float(mainHeight - screen.frame.maxY))
            let local = Rect(origin: frame.origin - origin, size: frame.size)
            let bounds = Rect(
                x: 0, y: 0, width: Float(screen.frame.width), height: Float(screen.frame.height))
            guard local.intersects(bounds) else {
                clear(screen.window)
                continue
            }
            screen.window.frame = NSRect(
                x: CGFloat(local.minX), y: CGFloat(local.minY), width: CGFloat(local.width),
                height: CGFloat(local.height))
            screen.window.layer?.contents = contents
            // A window's own rounded corners are in the capture; the shadow follows them.
            screen.window.layer?.shadowPath = CGPath(
                roundedRect: screen.window.bounds, cornerWidth: Self.windowCornerRadius,
                cornerHeight: Self.windowCornerRadius, transform: nil)
            screen.window.isHidden = false
        }
    }

    /// A newer capture of the window shown: same place, new pixels.
    func update(_ contents: IOSurface) {
        for screen in screens where !screen.window.isHidden {
            screen.window.layer?.contents = contents
        }
    }

    /// No window shown: the selection can't be previewed.
    func showNothing() {
        for screen in screens { clear(screen.window) }
    }

    private func present() {
        guard !isPresented else { return }
        isPresented = true
        syncScreens()
        for screen in screens {
            screen.panel.alphaValue = 0
            screen.panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            for screen in screens { screen.panel.animator().alphaValue = 1 }
        }
    }

    /// Takes everything down: the switcher closed.
    func close() {
        guard isPresented else { return }
        isPresented = false
        for screen in screens {
            clear(screen.window)
            screen.panel.orderOut(nil)
        }
    }

    private func clear(_ window: NSView) {
        window.isHidden = true
        window.layer?.contents = nil
    }

    /// One panel per screen, rebuilt only when the displays changed.
    private func syncScreens() {
        let frames = NSScreen.screens.map(\.frame)
        guard frames != screens.map(\.frame) else { return }
        for screen in screens { screen.panel.orderOut(nil) }
        screens = frames.map(Self.makeScreen)
    }

    private static func makeScreen(_ frame: CGRect) -> Screen {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        // Just below the switcher's panel (`.popUpMenu`), above everything else.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        // Not opaque, the panel leaves the window under it visible to the window server: its
        // app keeps drawing, so the live preview plays. Opaque, it would make the window
        // occluded, and browsers stop drawing occluded windows.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setFrame(frame, display: false)

        let content = FlippedView(frame: NSRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        let window = NSView()
        window.wantsLayer = true
        window.isHidden = true
        if let layer = window.layer {
            layer.contentsGravity = .resize
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.5
            layer.shadowRadius = 24
            layer.shadowOffset = CGSize(width: 0, height: -8)
        }
        content.addSubview(window)
        panel.contentView = content
        return Screen(frame: frame, panel: panel, window: window)
    }
}

/// Top-left origin, as window frames are.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
