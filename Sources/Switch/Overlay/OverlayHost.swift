import AppKit

/// Where a `SwitcherController` shows its view.
@MainActor
protocol SwitcherHost: AnyObject {
    /// The size the next open will have, in points, without touching anything.
    func targetSize() -> CGSize
    /// Readies the view for an open and returns its size in points.
    func prepare() -> CGSize
    func present()
    func dismiss()
    func setOpacity(_ opacity: CGFloat)
    /// A persistent host (the lab) keeps the switcher open: committing or dismissing only
    /// reopens it.
    var isPersistent: Bool { get }
    /// The switcher covers the screen: the selected window can be previewed where it is.
    var previewsWindows: Bool { get }
}

extension SwitcherHost {
    var previewsWindows: Bool { false }
}

/// The production host: a borderless, transparent, non-activating panel above everything,
/// on the screen under the cursor. It becomes key — so Tab, arrows and Escape reach the view
/// — without activating PixelsMatters over the user's app.
@MainActor
final class OverlayHost: SwitcherHost {
    private let panel: Panel
    private let view: SwitcherView

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    init(view: SwitcherView) {
        self.view = view
        panel = Panel(
            contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // A transparent window lets clicks through its empty areas; this one must catch them
        // all, so a click anywhere outside the card dismisses instead of reaching the app below.
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
    }

    var isPersistent: Bool { false }
    var previewsWindows: Bool { true }

    func targetSize() -> CGSize { targetFrame().size }

    func prepare() -> CGSize {
        let frame = targetFrame()
        panel.setFrame(frame, display: false)
        return frame.size
    }

    private func targetFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        return screen?.frame ?? .zero
    }

    func present() {
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    func dismiss() {
        panel.orderOut(nil)
    }

    func setOpacity(_ opacity: CGFloat) {
        panel.alphaValue = opacity
    }
}
