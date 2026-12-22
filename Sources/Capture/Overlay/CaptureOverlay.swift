import AppKit
import Design
import Observation
import Shared
import SwiftUI

/// The area chosen, the display it is on, and the window it is, when one was picked by its edge.
struct Choice: Sendable {
    let selection: Selection
    let display: CGDirectDisplayID
    var window: ScreenWindow?
}

/// The tool in hand, shared by the screens and the toolbar.
@MainActor
@Observable
final class ToolState {
    var tool: Tool = .select
}

/// What a key does over the overlay.
enum KeyAction: Equatable {
    case cancel
    case undo
    case tool(Tool)
    /// Kept from the app's menu: ⌘Q there would quit the whole app, ⌘W close nothing visible.
    case swallow
    /// Left to the text being typed, or dropped.
    case pass
}

/// The capture overlay: each screen frozen in a panel above everything, menu bar and Dock
/// included, and the toolbar under PixelsMatters' icon in the menu bar. The panels take the keyboard
/// without activating PixelsMatters, so the app below keeps its focus once the overlay goes.
/// Escape, a right click, the shortcut again or another app taking the keyboard cancels; a drag
/// with the selection tool chooses, or a click on a window's edge; ⌘Z takes back the last mark.
@MainActor
final class CaptureOverlay {
    var onChoose: (Choice) -> Void = { _ in }
    var onCancel: () -> Void = {}

    let tools = ToolState()
    private var screens: [(panel: Panel, view: CaptureView)] = []
    private var toolbar: NSView?
    /// The hovered tool's name and letter, under the toolbar.
    private var hint: HintHost?
    private var tracker: HoverTracker?
    private var hovered: Tool?
    /// Before the hint first shows: crossing the toolbar on the way elsewhere shows nothing.
    private var hintDelay: Task<Void, Never>?
    /// The screen of each mark, oldest first.
    private var history: [Int] = []
    private var observers: [any NSObjectProtocol] = []
    /// The selection is made: nothing more to do but flash.
    private var isCleared = false

    /// Keys come to the panel whatever holds the focus there (the screen, the toolbar, nothing),
    /// unless the text being typed takes them first.
    private final class Panel: NSPanel {
        var onKey: (NSEvent) -> Bool = { _ in false }

        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        var isEditingText: Bool { (firstResponder as? NSTextView)?.isFieldEditor == true }

        /// Unhandled keys are dropped, not beeped at.
        override func keyDown(with event: NSEvent) { _ = onKey(event) }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            onKey(event) || super.performKeyEquivalent(with: event)
        }
    }

    /// The container's subviews (the text being typed, the toolbar) share the screen's
    /// coordinates.
    private final class Container: NSView {
        override var isFlipped: Bool { true }
    }

    /// The first click on a screen without the keyboard picks the tool, rather than only
    /// giving that screen the keyboard.
    private final class ToolbarHost: NSHostingView<CaptureToolbar> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// Seen, never in the way: clicks and drags go through to the screen under it.
    private final class HintHost: NSHostingView<ToolHint> {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// The pointer over the toolbar. Tooltips wait for their app to be active, which
    /// PixelsMatters never is over the overlay; this follows the pointer whatever the active app.
    private final class HoverTracker: NSResponder {
        var onMove: (NSEvent) -> Void = { _ in }
        var onExit: () -> Void = {}

        override func mouseEntered(with event: NSEvent) { onMove(event) }
        override func mouseMoved(with event: NSEvent) { onMove(event) }
        override func mouseExited(with event: NSEvent) { onExit() }
    }

    init(frozen: [FrozenScreen]) {
        for screen in NSScreen.screens {
            guard let id = screen.displayID, let frozen = frozen.first(where: { $0.display == id }) else { continue }
            let panel = Panel(
                contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                defer: false)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let container = Container(frame: CGRect(origin: .zero, size: screen.frame.size))
            let view = CaptureView(screen: frozen)
            container.addSubview(view)
            panel.contentView = container
            panel.setFrame(screen.frame, display: false)
            screens.append((panel, view))
        }
        for (index, screen) in screens.enumerated() {
            let view = screen.view
            // The display alone, not the view: a view held by its own closure would keep its
            // frozen screen, megabytes of it, after the overlay goes.
            let display = view.screen.display
            view.tool = { [tools] in tools.tool }
            view.onChoose = { [weak self] selection, window in self?.choose(selection, window, on: display) }
            view.onCancel = { [weak self] in self?.onCancel() }
            view.onPress = { [weak self] in self?.commitText() }
            view.onAnnotate = { [weak self] in self?.history.append(index) }
            screen.panel.onKey = { [weak self, unowned panel = screen.panel] event in
                self?.handle(event, in: panel) ?? false
            }
        }
    }

    var isEmpty: Bool { screens.isEmpty }

    func show() {
        BackgroundCursor.allow(true)
        let mouse = NSEvent.mouseLocation
        let home = screens.first { $0.panel.frame.contains(mouse) } ?? screens.first
        for screen in screens { screen.panel.orderFrontRegardless() }
        addToolbar()
        if let home {
            home.panel.makeKey()
            home.panel.makeFirstResponder(home.view)
        }
        NSCursor.crosshair.set()
        // A pointer already on a window's edge outlines it before moving.
        home?.view.followPointer()
        listen()
    }

    /// What makes the frozen screens wrong to keep: a display change or sleep leaves panels where
    /// no screen is; another Space, another app with the keyboard (⌘-Tab, Spotlight) and the Mac
    /// moves on underneath, while the frozen screen, deaf to Escape, looks like a hung Mac.
    private func listen() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onCancel() }
        })
        for screen in screens {
            observers.append(center.addObserver(
                forName: NSWindow.didResignKeyNotification, object: screen.panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboardMayHaveLeft() }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onCancel() }
            })
        }
    }

    /// Checked a turn later: a click on another of the screens makes it key just after.
    private func keyboardMayHaveLeft() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !isCleared, !screens.isEmpty, !screens.contains(where: { $0.panel.isKeyWindow }) else { return }
            onCancel()
        }
    }

    /// Just below the app's icon in the menu bar, where the capture seems to come from. Without
    /// the icon (hidden, or behind the notch), at the bottom center of the screen under the
    /// pointer, where macOS shows its own screenshot toolbar.
    private func addToolbar() {
        let host = ToolbarHost(rootView: CaptureToolbar(tools: tools) { [weak self] tool in self?.select(tool) })
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let origin: CGPoint
        let screen: (panel: Panel, view: CaptureView)
        if let icon = StatusItem.frame,
            let below = screens.first(where: { $0.panel.frame.contains(CGPoint(x: icon.midX, y: icon.midY)) })
        {
            screen = below
            origin = Self.toolbarOrigin(below: icon, in: below.panel.frame, size: size)
        } else if let home = screens.first(where: { $0.panel.frame.contains(mouse) }) ?? screens.first {
            screen = home
            origin = Self.toolbarOrigin(atBottomOf: home.panel.frame.size, size: size)
        } else {
            return
        }
        host.frame = CGRect(origin: origin, size: size)
        screen.view.superview?.addSubview(host)
        toolbar = host
        screen.view.isOverToolbar = { [weak host] point in host?.frame.insetBy(dx: -4, dy: -4).contains(point) ?? false }
        addHint(to: host)
    }

    private func addHint(to host: ToolbarHost) {
        let hint = HintHost(rootView: ToolHint(tool: .select))
        hint.appearance = NSAppearance(named: .darkAqua)
        hint.wantsLayer = true
        hint.alphaValue = 0
        host.superview?.addSubview(hint)
        self.hint = hint
        let tracker = HoverTracker()
        tracker.onMove = { [weak self, weak host] event in
            guard let self, let host else { return }
            let x = host.convert(event.locationInWindow, from: nil).x
            hover(CaptureToolbar.tool(atX: x, width: host.bounds.width))
        }
        tracker.onExit = { [weak self] in self?.hover(nil) }
        host.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: tracker))
        // A tracking area doesn't keep its owner.
        self.tracker = tracker
    }

    /// After a moment over the toolbar, then at once from one tool to the next; gone as soon as
    /// the pointer leaves.
    private func hover(_ tool: Tool?) {
        guard !isCleared, tool != hovered else { return }
        hovered = tool
        guard let tool else {
            hintDelay?.cancel()
            hintDelay = nil
            fadeHint(in: false)
            return
        }
        if let hint, hint.alphaValue > 0 {
            placeHint(tool)
        } else if hintDelay == nil {
            hintDelay = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled else { return }
                hintDelay = nil
                guard let hovered else { return }
                placeHint(hovered)
                fadeHint(in: true)
            }
        }
    }

    private func placeHint(_ tool: Tool) {
        guard let hint, let toolbar, let screen = toolbar.superview?.bounds.size else { return }
        hint.rootView = ToolHint(tool: tool)
        let size = hint.fittingSize
        hint.frame = CGRect(origin: Self.hintOrigin(size: size, under: tool, toolbar: toolbar.frame, in: screen), size: size)
    }

    private func fadeHint(in shown: Bool) {
        guard let hint, (hint.alphaValue > 0) != shown else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            hint.animator().alphaValue = shown ? 1 : 0
        }
    }

    /// Centered under the tool's button, just below the toolbar, or above it when the toolbar is
    /// at the bottom of the screen; kept inside the screen. All from the screen's top-left corner.
    static func hintOrigin(size: CGSize, under tool: Tool, toolbar: CGRect, in screen: CGSize) -> CGPoint {
        let gap: CGFloat = 6, margin: CGFloat = 8
        let center = toolbar.minX + CaptureToolbar.buttonCenter(of: tool, width: toolbar.width)
        let x = min(max((center - size.width / 2).rounded(), margin), screen.width - size.width - margin)
        let below = toolbar.maxY + gap
        let y = below + size.height <= screen.height - margin ? below : toolbar.minY - gap - size.height
        return CGPoint(x: x, y: y.rounded())
    }

    /// Centered under `icon`, a few points below the menu bar, kept inside the screen. `icon` and
    /// `screen` in AppKit's global coordinates; the result from the screen's top-left corner.
    static func toolbarOrigin(below icon: CGRect, in screen: CGRect, size: CGSize) -> CGPoint {
        let margin: CGFloat = 8
        let x = (icon.midX - screen.minX - size.width / 2).rounded()
        return CGPoint(
            x: min(max(x, margin), screen.width - size.width - margin),
            y: (screen.maxY - icon.minY + 6).rounded())
    }

    /// Centered near the bottom of a screen of `screen` points, from its top-left corner.
    static func toolbarOrigin(atBottomOf screen: CGSize, size: CGSize) -> CGPoint {
        let margin: CGFloat = 28
        return CGPoint(x: ((screen.width - size.width) / 2).rounded(), y: (screen.height - size.height - margin).rounded())
    }

    func select(_ tool: Tool) {
        commitText()
        tools.tool = tool
        for screen in screens { screen.view.toolChanged() }
    }

    /// Text being typed, on any screen, becomes a mark.
    private func commitText() {
        for screen in screens { screen.view.commitText() }
    }

    private func undo() {
        guard let index = history.popLast() else { return }
        screens[index].view.removeLastAnnotation()
    }

    private func choose(_ selection: Selection, _ window: ScreenWindow?, on display: CGDirectDisplayID) {
        // A slip of the pointer would throw the marks away for a capture of a few pixels.
        if !history.isEmpty, selection.isSlip { return }
        onChoose(Choice(selection: selection, display: display, window: window))
    }

    // MARK: Keys

    private func handle(_ event: NSEvent, in panel: Panel) -> Bool {
        if isCleared { return true }
        switch Self.action(for: event, isEditingText: panel.isEditingText, latin: KeyLabel.latinCharacter(for:)) {
        case .cancel: onCancel()
        case .undo: undo()
        case let .tool(tool): select(tool)
        case .swallow: break
        case .pass: return false
        }
        return true
    }

    /// Escape, ⌘Z and the tools' letters; while text is typed, only the text field's own
    /// shortcuts. No other ⌘ shortcut reaches the app's menu. `latin`: what a key types on the
    /// Latin layout macOS keeps for shortcuts, for layouts that aren't Latin.
    static func action(
        for event: NSEvent, isEditingText: Bool, latin: (UInt16) -> Character?
    ) -> KeyAction {
        guard event.type == .keyDown else { return .pass }
        // The four that make shortcuts; anything else the event carries doesn't matter here.
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let letter = letter(of: event, latin: latin)
        if isEditingText {
            guard modifiers.contains(.command) else { return .pass }
            let isEditing = modifiers.subtracting(.shift) == .command && letter.map { "acvxz".contains($0) } == true
            return isEditing ? .pass : .swallow
        }
        if event.keyCode == KeyCode.escape, modifiers.isEmpty { return .cancel }
        if modifiers == .command, letter == "z" { return .undo }
        if modifiers.subtracting(.shift).isEmpty, let letter, let tool = Tool(key: letter) { return .tool(tool) }
        return modifiers.contains(.command) ? .swallow : .pass
    }

    /// The letter a key stands for, lowercased. As typed with the modifiers, when that is Latin:
    /// a layout such as Dvorak – QWERTY ⌘ changes letters under ⌘. Otherwise (⌥ made it an
    /// accent, or the layout is Cyrillic, Greek…), as typed without them, then on the Latin
    /// fallback.
    private static func letter(of event: NSEvent, latin: (UInt16) -> Character?) -> Character? {
        func latinLetter(_ character: Character?) -> Character? {
            guard let character, character.isASCII, character.isLetter else { return nil }
            return Character(character.lowercased())
        }
        guard let typed = event.characters?.first else { return nil }
        if typed.isASCII { return latinLetter(typed) }
        if let plain = event.charactersIgnoringModifiers?.first, plain.isASCII { return latinLetter(plain) }
        return latinLetter(latin(event.keyCode))
    }

    // MARK: Capture

    /// What the capture of `choice` is made of: the frozen screen, the area and its marks.
    func composition(for choice: Choice) -> Composition? {
        guard let view = screens.first(where: { $0.view.screen.display == choice.display })?.view else { return nil }
        return Composition(screen: view.screen, selection: choice.selection, annotations: view.annotations)
    }

    /// The selection is made: no more input, nothing but the frozen screens and their marks. The
    /// panels still take clicks, so that none reaches the apps hidden under them.
    func clear() {
        isCleared = true
        stopListening()
        toolbar?.isHidden = true
        hintDelay?.cancel()
        hintDelay = nil
        hint?.isHidden = true
        for screen in screens { screen.view.clear() }
    }

    /// The flash over the area captured, then the overlay goes; at once for someone who asked
    /// macOS for less motion (System Settings › Accessibility), whom a flash is hard on too.
    func flash(_ choice: Choice, completion: @escaping () -> Void) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            let view = screens.first(where: { $0.view.screen.display == choice.display })?.view
        else {
            completion()
            return
        }
        view.flash(choice.selection.rect, completion: completion)
    }

    func close() {
        stopListening()
        hintDelay?.cancel()
        hintDelay = nil
        for screen in screens { screen.panel.orderOut(nil) }
        screens.removeAll()
        // While it still may: the app below sets its own as soon as the pointer moves.
        NSCursor.arrow.set()
        BackgroundCursor.allow(false)
    }

    private func stopListening() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }
}

/// The tools, as flat chips in a small dark bar; the one in hand is lit.
struct CaptureToolbar: View {
    let tools: ToolState
    let select: (Tool) -> Void

    static let spacing: CGFloat = 4
    static let padding: CGFloat = 6

    /// The tool under `x`, from the left edge of a bar `width` wide: the nearest one, so that
    /// the gaps between buttons don't count as leaving them. The buttons are all as wide.
    static func tool(atX x: CGFloat, width: CGFloat) -> Tool {
        let tools = Tool.allCases
        let pitch = buttonWidth(in: width) + spacing
        let index = Int(((x - padding + spacing / 2) / pitch).rounded(.down))
        return tools[min(max(index, 0), tools.count - 1)]
    }

    /// The middle of `tool`'s button, from the left edge of a bar `width` wide.
    static func buttonCenter(of tool: Tool, width: CGFloat) -> CGFloat {
        let index = CGFloat(Tool.allCases.firstIndex(of: tool) ?? 0)
        let button = buttonWidth(in: width)
        return padding + (button + spacing) * index + button / 2
    }

    private static func buttonWidth(in width: CGFloat) -> CGFloat {
        let count = CGFloat(Tool.allCases.count)
        return (width - padding * 2 - spacing * (count - 1)) / count
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(Tool.allCases) { tool in
                Button {
                    select(tool)
                } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 13))
                        .frame(width: 18)
                }
                .buttonStyle(.flat(isOn: tools.tool == tool))
                .accessibilityLabel(tool.name)
            }
        }
        .padding(Self.padding)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.raisedEdge, lineWidth: 1))
        .fixedSize()
    }
}

/// The hovered tool: its name, and the letter that picks it in a small sunken key.
struct ToolHint: View {
    let tool: Tool

    var body: some View {
        let key = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let chip = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 7) {
            Text(tool.name)
                .font(.sans(11.5, weight: .medium))
                .foregroundStyle(Palette.text)
            Text(String(tool.key).uppercased())
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.secondary)
                .frame(minWidth: 16, minHeight: 16)
                .background(key.fill(Palette.well))
                .overlay(key.strokeBorder(Palette.wellEdge, lineWidth: 1))
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(chip.fill(.regularMaterial))
        .overlay(chip.strokeBorder(Palette.raisedEdge, lineWidth: 1))
        .fixedSize()
    }
}

/// PixelsMatters' icon in the menu bar: the window AppKit gives the status item, which
/// SwiftUI's `MenuBarExtra` keeps out of reach otherwise. Found by its class name, which
/// AppKit doesn't promise: without it, the toolbar goes to the bottom of the screen.
@MainActor
enum StatusItem {
    /// In AppKit's global coordinates; nil when the icon isn't shown.
    static var frame: CGRect? {
        NSApp.windows
            .first { String(describing: type(of: $0)) == "NSStatusBarWindow" && $0.isVisible && $0.frame.width > 0 }?
            .frame
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
