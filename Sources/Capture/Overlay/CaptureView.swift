import AppKit
import QuartzCore

/// One screen under the overlay: the screen frozen, the marks drawn on it, and the area being
/// selected. The frozen picture sits exactly where the screen was, pixel for pixel, so nothing
/// seems to change but the thin frame along the edges. Layers only, moved without animation.
/// Keys are the panel's, whatever holds the focus.
@MainActor
final class CaptureView: NSView, NSTextFieldDelegate {
    let screen: FrozenScreen
    var tool: () -> Tool = { .select }
    /// The area, and the window it is when one was picked by its edge.
    var onChoose: (Selection, ScreenWindow?) -> Void = { _, _ in }
    var onCancel: () -> Void = {}
    /// A press, before anything else: text being typed on any screen becomes a mark.
    var onPress: () -> Void = {}
    /// A mark was added: for the overlay's undo history.
    var onAnnotate: () -> Void = {}
    /// The toolbar's area, where the pointer is an arrow.
    var isOverToolbar: (CGPoint) -> Bool = { _ in false }

    private(set) var annotations: [Annotation] = []

    private var marks: [AnnotationLayer] = []
    private var draft: AnnotationLayer?
    /// The tool the current drag started with: picking another meanwhile doesn't change it.
    private var dragTool: Tool?
    private var start: CGPoint?
    private var selection: Selection?
    /// The window whose edge the pointer is on: outlined, and captured on a click.
    private var hoveredWindow: ScreenWindow?
    /// The window outlined when the press began: captured if it ends without a drag.
    private var pressedWindow: ScreenWindow?
    private var editor: NSTextField?
    /// Off once the selection is made: clicks during the flash land nowhere, rather than in
    /// the apps hidden under the frozen screen.
    private var isInteractive = true

    private let background = CALayer()
    private let markLayer = CALayer()
    /// Above, below, left and right of the selection.
    private let shades = (0..<4).map { _ in CALayer() }
    private let border = CALayer()
    /// Around a window picked by its edge, in place of `border`.
    private let windowBorder = CALayer()
    private let edges = CALayer()
    private let readout = CATextLayer()
    private let readoutBackground = CALayer()
    private let flash = CALayer()

    private static let shade = CGColor(gray: 0, alpha: 0.35)
    /// A night blue, light enough to show on the shade and on a dark window.
    private static let night = CGColor(srgbRed: 0.13, green: 0.25, blue: 0.55, alpha: 1)
    private static let windowBorderWidth: CGFloat = 3
    /// About a window's own corners: the outline hugs them from outside.
    private static let windowCornerRadius: CGFloat = 12
    private static let readoutFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    /// Between a text field's edge and its text.
    private static let textInset: CGFloat = 2

    init(screen: FrozenScreen) {
        self.screen = screen
        super.init(frame: CGRect(origin: .zero, size: screen.size))
        // Layer-hosting: the view owns its layer tree, flipped to the view's own coordinates.
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        background.contents = screen.image
        background.contentsGravity = .resize
        background.frame = bounds
        root.addSublayer(background)
        root.addSublayer(markLayer)
        for shade in shades {
            shade.backgroundColor = Self.shade
            shade.isHidden = true
            root.addSublayer(shade)
        }
        border.borderColor = CGColor(gray: 1, alpha: 0.85)
        border.borderWidth = 1
        border.isHidden = true
        root.addSublayer(border)
        windowBorder.borderColor = Self.night
        windowBorder.borderWidth = Self.windowBorderWidth
        windowBorder.cornerRadius = Self.windowCornerRadius + Self.windowBorderWidth
        windowBorder.cornerCurve = .continuous
        // A soft glow of the same blue, rather than a bare line.
        windowBorder.shadowColor = Self.night
        windowBorder.shadowOpacity = 0.8
        windowBorder.shadowRadius = 6
        windowBorder.shadowOffset = .zero
        windowBorder.isHidden = true
        root.addSublayer(windowBorder)
        // The only sign that the screen is frozen, besides the toolbar.
        edges.frame = bounds
        edges.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        edges.borderWidth = 2
        root.addSublayer(edges)
        readoutBackground.backgroundColor = CGColor(gray: 0, alpha: 0.7)
        readoutBackground.cornerRadius = 5
        readoutBackground.cornerCurve = .continuous
        // The hairline of the app's chips: the readout stays apart from a dark screen.
        readoutBackground.borderColor = CGColor(gray: 1, alpha: 0.18)
        readoutBackground.borderWidth = 1
        readoutBackground.isHidden = true
        root.addSublayer(readoutBackground)
        readout.contentsScale = screen.scale
        readout.alignmentMode = .center
        readoutBackground.addSublayer(readout)
        flash.backgroundColor = CGColor(gray: 1, alpha: 1)
        flash.opacity = 0
        root.addSublayer(flash)
        for layer in [root, background, markLayer, border, windowBorder, edges, readout, readoutBackground, flash] + shades {
            layer.actions = AnnotationLayer.noAnimations
        }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Cursor

    private var cursor: NSCursor { tool() == .text ? .iBeam : .crosshair }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: point(of: event)) }

    override func mouseMoved(with event: NSEvent) {
        let point = point(of: event)
        updateCursor(at: point)
        hover(at: point)
    }

    /// Onto another screen: no window stays outlined on this one.
    override func mouseExited(with event: NSEvent) { hover(at: nil) }

    private func updateCursor(at point: CGPoint) {
        if isOverToolbar(point) { NSCursor.arrow.set() } else { cursor.set() }
    }

    /// Another tool: its cursor, at once, from the screen under the pointer alone. Not from
    /// `cursorUpdate`, where invalidating the cursor rects asks AppKit for the very pass it is in.
    func toolChanged() {
        window?.invalidateCursorRects(for: self)
        followPointer()
    }

    /// The cursor and the outlined window for where the pointer is, without waiting for it to
    /// move: when the overlay shows, or the tool changes.
    func followPointer() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else {
            hover(at: nil)
            return
        }
        updateCursor(at: point)
        hover(at: point)
    }

    /// The window whose edge is under `point` outlined, the rest of the screen shaded. With the
    /// selection tool only, between presses, off the toolbar.
    private func hover(at point: CGPoint?) {
        var window: ScreenWindow?
        if let point, isInteractive, start == nil, tool() == .select, !isOverToolbar(point) {
            window = screen.windows.window(byEdgeAt: point)
        }
        guard window != nil || hoveredWindow != nil else { return }
        hoveredWindow = window
        // Each move, not each new window: the size follows the pointer.
        layout(window.flatMap(selection(around:)), pointer: point ?? .zero, isWindow: true)
    }

    /// The whole of `window` on this screen, as captured.
    private func selection(around window: ScreenWindow) -> Selection? {
        let frame = window.frame
        return Selection(
            from: frame.origin, to: CGPoint(x: frame.maxX, y: frame.maxY), in: bounds.size, scale: screen.scale)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        window?.makeKey()
        onPress()
        let point = point(of: event)
        let tool = tool()
        if tool == .text {
            beginText(at: point)
            return
        }
        window?.makeFirstResponder(self)
        start = point
        dragTool = tool
        selection = nil
        pressedWindow = tool == .select ? hoveredWindow : nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive, let start, let dragTool else { return }
        let end = point(of: event)
        guard selection != nil || draft != nil || Selection.isDrag(from: start, to: end) else { return }
        // A drag from a window's edge is a drag like any other.
        pressedWindow = nil
        hoveredWindow = nil
        let area = Selection(from: start, to: end, in: bounds.size, scale: screen.scale)
        switch dragTool {
        case .select:
            selection = area
            layout(area, pointer: end)
        case .arrow:
            setDraft(.arrow(from: start, to: end))
        case .blackout:
            setDraft(.blackout(area?.rect ?? .zero))
        case .highlight:
            setDraft(.highlight(area?.rect ?? .zero))
        case .text:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isInteractive else { return }
        let pressed = pressedWindow
        defer {
            start = nil
            dragTool = nil
            pressedWindow = nil
        }
        if let draft {
            self.draft = nil
            if draft.annotation.isEmpty {
                draft.removeFromSuperlayer()
            } else {
                marks.append(draft)
                annotations.append(draft.annotation)
                onAnnotate()
            }
        }
        guard dragTool == .select else { return }
        // A click selects the window whose edge it is on, and elsewhere nothing: the
        // overlay waits for a drag.
        let dragged = selection
        guard let area = dragged ?? pressed.flatMap(selection(around:)) else { return }
        // Gone whether the overlay takes it or not: a slip is simply forgotten.
        self.selection = nil
        hoveredWindow = nil
        layout(nil, pointer: .zero)
        onChoose(area, dragged == nil ? pressed : nil)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        onCancel()
    }

    /// In the view's points, top-left origin, kept on this screen: a drag doesn't cross displays.
    private func point(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    // MARK: Marks

    private func setDraft(_ annotation: Annotation) {
        if let draft {
            draft.annotation = annotation
        } else {
            let layer = AnnotationLayer(annotation: annotation, scale: screen.scale)
            markLayer.addSublayer(layer)
            draft = layer
        }
    }

    private func add(_ annotation: Annotation) {
        let layer = AnnotationLayer(annotation: annotation, scale: screen.scale)
        markLayer.addSublayer(layer)
        marks.append(layer)
        annotations.append(annotation)
        onAnnotate()
    }

    func removeLastAnnotation() {
        guard !marks.isEmpty else { return }
        marks.removeLast().removeFromSuperlayer()
        annotations.removeLast()
    }

    // MARK: Text

    private func beginText(at point: CGPoint) {
        let field = NSTextField(string: "")
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Markup.font
        field.textColor = NSColor(cgColor: Markup.ink)
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = CGSize(width: 0, height: -1)
        field.shadow = shadow
        let lineHeight = ceil(NSAttributedString(string: "X", attributes: Markup.textAttributes).size().height)
        // The click is where the line starts, halfway up.
        field.frame = CGRect(x: point.x - Self.textInset, y: point.y - lineHeight / 2, width: 24, height: lineHeight)
        superview?.addSubview(field)
        window?.makeKey()
        window?.makeFirstResponder(field)
        editor = field
    }

    /// The text typed becomes a mark; an empty one goes away.
    func commitText() {
        guard let editor else { return }
        // First: taking the field away ends its editing, which calls here again.
        self.editor = nil
        let text = editor.stringValue.trimmingCharacters(in: .whitespaces)
        let origin = CGPoint(x: editor.frame.minX + Self.textInset, y: editor.frame.minY)
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        if !text.isEmpty { add(.text(text, origin: origin)) }
    }

    private func discardText() {
        guard let editor else { return }
        self.editor = nil
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let editor else { return }
        let width = NSAttributedString(string: editor.stringValue, attributes: Markup.textAttributes).size().width
        editor.frame.size.width = max(24, ceil(width) + Self.textInset * 2 + 4)
    }

    /// However the editing ends (Tab, the focus taken elsewhere), the text is kept as a mark:
    /// no field is left behind, taking the keys.
    func controlTextDidEndEditing(_ notification: Notification) {
        commitText()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
            #selector(NSResponder.insertBacktab(_:)):
            commitText()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Escape drops the text, not the capture.
            discardText()
            return true
        default:
            return false
        }
    }

    // MARK: Selection

    /// The frozen screen and its marks alone: the selection is made, input is over.
    func clear() {
        isInteractive = false
        hoveredWindow = nil
        for layer in shades + [border, windowBorder, edges, readoutBackground] { layer.isHidden = true }
    }

    /// A white flash over the area just captured, fading out.
    func flash(_ rect: CGRect, completion: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        flash.frame = rect
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55
        fade.toValue = 0
        fade.duration = 0.3
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        flash.add(fade, forKey: "flash")
        CATransaction.commit()
    }

    /// `selection` shown, the rest of the screen shaded, its size in pixels by the pointer; or
    /// nothing shown. A window's outline, rounded like it, or a drag's thin frame.
    private func layout(_ selection: Selection?, pointer: CGPoint, isWindow: Bool = false) {
        guard let selection else {
            for layer in shades + [border, windowBorder, readoutBackground] { layer.isHidden = true }
            return
        }
        let size = bounds.size
        let r = selection.rect
        shades[0].frame = CGRect(x: 0, y: 0, width: size.width, height: r.minY)
        shades[1].frame = CGRect(x: 0, y: r.maxY, width: size.width, height: size.height - r.maxY)
        shades[2].frame = CGRect(x: 0, y: r.minY, width: r.minX, height: r.height)
        shades[3].frame = CGRect(x: r.maxX, y: r.minY, width: size.width - r.maxX, height: r.height)
        // Just outside the area: every pixel inside it is captured as it is. A window that fills
        // the screen has its outline drawn just inside, where it can still be seen.
        if isWindow {
            windowBorder.frame = r.insetBy(dx: -Self.windowBorderWidth, dy: -Self.windowBorderWidth).intersection(bounds)
        } else {
            border.frame = r.insetBy(dx: -1, dy: -1)
        }
        border.isHidden = isWindow
        windowBorder.isHidden = !isWindow
        for layer in shades { layer.isHidden = false }
        placeReadout("\(selection.pixelWidth) × \(selection.pixelHeight)", near: pointer)
    }

    /// Below and to the right of the pointer, or on the other side near an edge.
    private func placeReadout(_ text: String, near pointer: CGPoint) {
        let string = NSAttributedString(string: text, attributes: [
            .font: Self.readoutFont, .foregroundColor: NSColor.white,
        ])
        let textSize = string.size()
        let size = CGSize(width: ceil(textSize.width) + 12, height: ceil(textSize.height) + 6)
        let offset: CGFloat = 14
        var origin = CGPoint(x: pointer.x + offset, y: pointer.y + offset)
        if origin.x + size.width > bounds.width { origin.x = pointer.x - offset - size.width }
        if origin.y + size.height > bounds.height { origin.y = pointer.y - offset - size.height }
        readoutBackground.frame = CGRect(origin: origin, size: size)
        readout.string = string
        readout.frame = CGRect(x: 0, y: 3, width: size.width, height: ceil(textSize.height))
        readoutBackground.isHidden = false
    }
}

/// One mark, in a layer just its size: drawing one redraws nothing else.
final class AnnotationLayer: CALayer {
    var annotation: Annotation {
        didSet { update() }
    }

    static var noAnimations: [String: any CAAction] {
        ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(), "contents": NSNull(),
         "opacity": NSNull()]
    }

    /// `scale`: the pixels per point of the screen the mark is on.
    init(annotation: Annotation, scale: CGFloat) {
        self.annotation = annotation
        super.init()
        contentsScale = scale
        actions = Self.noAnimations
        update()
    }

    override init(layer: Any) {
        let other = layer as? AnnotationLayer
        annotation = other?.annotation ?? .blackout(.zero)
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { nil }

    private func update() {
        frame = Markup.bounds(of: annotation).integral
        setNeedsDisplay()
    }

    override func draw(in context: CGContext) {
        // Screen points from the top-left corner, y down, as `Markup` draws.
        if !contentsAreFlipped() {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.translateBy(x: -frame.minX, y: -frame.minY)
        Markup.draw(annotation, in: context, scale: contentsScale)
    }
}
