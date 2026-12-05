import AppKit
import QuartzCore

/// One screen under the overlay: the screen frozen, the marks drawn on it, and the area being
/// selected. The frozen picture sits exactly where the screen was, pixel for pixel, so nothing
/// seems to change but the thin frame along the edges. Layers only, moved without animation.
@MainActor
final class CaptureView: NSView, NSTextFieldDelegate {
    let screen: FrozenScreen
    var tool: () -> Tool = { .select }
    var onChoose: (Selection) -> Void = { _ in }
    var onCancel: () -> Void = {}
    /// A mark was added: for the overlay's undo history.
    var onAnnotate: () -> Void = {}
    /// Escape, ⌘Z and the tools' letters; `true` when handled.
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// The toolbar's area, where the pointer is an arrow.
    var isOverToolbar: (CGPoint) -> Bool = { _ in false }

    private(set) var annotations: [Annotation] = []
    /// The whole screen blurred, made the first time the blur tool is used.
    private(set) var blurred: CGImage?

    private var marks: [AnnotationLayer] = []
    private var draft: AnnotationLayer?
    /// The tool the current drag started with: picking another meanwhile doesn't change it.
    private var dragTool: Tool?
    private var start: CGPoint?
    private var selection: Selection?
    private var editor: NSTextField?

    private let background = CALayer()
    private let markLayer = CALayer()
    /// Above, below, left and right of the selection.
    private let shades = (0..<4).map { _ in CALayer() }
    private let border = CALayer()
    private let edges = CALayer()
    private let readout = CATextLayer()
    private let readoutBackground = CALayer()
    private let flash = CALayer()

    private static let shade = CGColor(gray: 0, alpha: 0.35)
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
        for layer in [root, background, markLayer, border, edges, readout, readoutBackground, flash] + shades {
            layer.actions = AnnotationLayer.noAnimations
        }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isEditingText: Bool { editor != nil }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        // Unhandled keys are dropped, not beeped at.
        _ = onKey(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKey(event) || super.performKeyEquivalent(with: event)
    }

    // MARK: Cursor

    private var cursor: NSCursor { tool() == .text ? .iBeam : .crosshair }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: point(of: event)) }
    override func mouseMoved(with event: NSEvent) { updateCursor(at: point(of: event)) }

    private func updateCursor(at point: CGPoint) {
        if isOverToolbar(point) { NSCursor.arrow.set() } else { cursor.set() }
    }

    /// Another tool: its cursor, at once. Not from `cursorUpdate`, where invalidating the
    /// cursor rects asks AppKit for the very pass it is in.
    func toolChanged() {
        window?.invalidateCursorRects(for: self)
        guard let window else { return }
        updateCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        commitText()
        let point = point(of: event)
        let tool = tool()
        switch tool {
        case .text:
            beginText(at: point)
            return
        case .blur where blurred == nil:
            blurred = Blur.image(of: screen.image, radius: Markup.blurRadius * screen.scale)
        default:
            break
        }
        window?.makeFirstResponder(self)
        start = point
        dragTool = tool
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let dragTool else { return }
        let end = point(of: event)
        guard selection != nil || draft != nil || Selection.isDrag(from: start, to: end) else { return }
        let area = Selection(from: start, to: end, in: bounds.size, scale: screen.scale)
        switch dragTool {
        case .select:
            selection = area
            layoutSelection(pointer: end)
        case .arrow:
            setDraft(.arrow(from: start, to: end))
        case .blur:
            if let area { setDraft(.blur(area.rect)) }
        case .highlight:
            if let area { setDraft(.highlight(area.rect)) }
        case .text:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            start = nil
            dragTool = nil
        }
        if let draft {
            self.draft = nil
            marks.append(draft)
            annotations.append(draft.annotation)
            onAnnotate()
        }
        // A click selects nothing: the overlay waits for a drag.
        guard dragTool == .select, let selection else { return }
        self.selection = nil
        onChoose(selection)
    }

    override func rightMouseDown(with event: NSEvent) {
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
            let layer = AnnotationLayer(annotation: annotation, screen: screen, blurred: blurred)
            markLayer.addSublayer(layer)
            draft = layer
        }
    }

    private func add(_ annotation: Annotation) {
        let layer = AnnotationLayer(annotation: annotation, screen: screen, blurred: blurred)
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
        self.editor = nil
        let text = editor.stringValue.trimmingCharacters(in: .whitespaces)
        let origin = CGPoint(x: editor.frame.minX + Self.textInset, y: editor.frame.minY)
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        if !text.isEmpty { add(.text(text, origin: origin)) }
    }

    private func discardText() {
        editor?.removeFromSuperview()
        editor = nil
        window?.makeFirstResponder(self)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let editor else { return }
        let width = NSAttributedString(string: editor.stringValue, attributes: Markup.textAttributes).size().width
        editor.frame.size.width = max(24, ceil(width) + Self.textInset * 2 + 4)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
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

    /// The frozen screen and its marks alone: the selection is made.
    func clear() {
        for layer in shades + [border, edges, readoutBackground] { layer.isHidden = true }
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

    private func layoutSelection(pointer: CGPoint) {
        guard let selection else {
            for layer in shades + [border, readoutBackground] { layer.isHidden = true }
            return
        }
        let size = bounds.size
        let r = selection.rect
        shades[0].frame = CGRect(x: 0, y: 0, width: size.width, height: r.minY)
        shades[1].frame = CGRect(x: 0, y: r.maxY, width: size.width, height: size.height - r.maxY)
        shades[2].frame = CGRect(x: 0, y: r.minY, width: r.minX, height: r.height)
        shades[3].frame = CGRect(x: r.maxX, y: r.minY, width: size.width - r.maxX, height: r.height)
        // Just outside the area: every pixel inside it is captured as it is.
        border.frame = r.insetBy(dx: -1, dy: -1)
        for layer in shades + [border] { layer.isHidden = false }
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
    private let screenSize: CGSize
    private let blurred: CGImage?

    static var noAnimations: [String: any CAAction] {
        ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(), "contents": NSNull(),
         "opacity": NSNull()]
    }

    init(annotation: Annotation, screen: FrozenScreen, blurred: CGImage?) {
        self.annotation = annotation
        screenSize = screen.size
        self.blurred = blurred
        super.init()
        contentsScale = screen.scale
        actions = Self.noAnimations
        update()
    }

    override init(layer: Any) {
        let other = layer as? AnnotationLayer
        annotation = other?.annotation ?? .blur(.zero)
        screenSize = other?.screenSize ?? .zero
        blurred = other?.blurred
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
        Markup.draw(annotation, in: context, pixelScale: contentsScale, screen: screenSize, blurred: blurred)
    }
}
