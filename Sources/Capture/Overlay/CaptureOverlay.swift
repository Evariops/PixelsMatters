import AppKit
import Design
import Observation
import SwiftUI

/// The area chosen, and the display it is on.
struct Choice: Sendable {
    let selection: Selection
    let display: CGDirectDisplayID
}

/// The tool in hand, shared by the screens and the toolbar.
@MainActor
@Observable
final class ToolState {
    var tool: Tool = .select
}

/// The capture overlay: each screen frozen in a panel above everything, menu bar and Dock
/// included, and the toolbar under PixelsMatters' icon in the menu bar. The panels take the keyboard
/// without activating PixelsMatters, so the app below keeps its focus once the overlay goes.
/// Escape, a right click or the shortcut again cancels; a drag with the selection tool
/// chooses; ⌘Z takes back the last mark.
@MainActor
final class CaptureOverlay {
    var onChoose: (Choice) -> Void = { _ in }
    var onCancel: () -> Void = {}

    let tools = ToolState()
    private var screens: [(panel: NSPanel, view: CaptureView)] = []
    private var toolbar: NSView?
    /// The screen of each mark, oldest first.
    private var history: [Int] = []
    private var observers: [any NSObjectProtocol] = []

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    /// The container's subviews (the text being typed, the toolbar) share the screen's
    /// coordinates.
    private final class Container: NSView {
        override var isFlipped: Bool { true }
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
            view.onChoose = { [weak self] selection in
                self?.onChoose(Choice(selection: selection, display: display))
            }
            view.onCancel = { [weak self] in self?.onCancel() }
            view.onAnnotate = { [weak self] in self?.history.append(index) }
            view.onKey = { [weak self] event in self?.handle(event) ?? false }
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
        // A display change or sleep leaves panels where no screen is: give up rather than strand them.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onCancel() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onCancel() }
            })
        }
    }

    /// Just below the app's icon in the menu bar, where the capture seems to come from. Without
    /// the icon (hidden, or behind the notch), at the bottom center of the screen under the
    /// pointer, where macOS shows its own screenshot toolbar.
    private func addToolbar() {
        let host = NSHostingView(rootView: CaptureToolbar(tools: tools) { [weak self] tool in self?.select(tool) })
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let origin: CGPoint
        let screen: (panel: NSPanel, view: CaptureView)
        if let icon = StatusItem.frame,
            let below = screens.first(where: { $0.panel.frame.contains(CGPoint(x: icon.midX, y: icon.midY)) })
        {
            screen = below
            origin = Self.toolbarOrigin(below: icon, in: below.panel.frame, size: size)
        } else if let home = screens.first(where: { $0.panel.frame.contains(mouse) }) ?? screens.first {
            screen = home
            let frame = home.panel.frame
            origin = CGPoint(x: ((frame.width - size.width) / 2).rounded(), y: frame.height - size.height - 28)
        } else {
            return
        }
        host.frame = CGRect(origin: origin, size: size)
        screen.view.superview?.addSubview(host)
        toolbar = host
        screen.view.isOverToolbar = { [weak host] point in host?.frame.insetBy(dx: -4, dy: -4).contains(point) ?? false }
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

    func select(_ tool: Tool) {
        for screen in screens { screen.view.commitText() }
        tools.tool = tool
        for screen in screens { screen.view.toolChanged() }
    }

    private func undo() {
        guard let index = history.popLast() else { return }
        screens[index].view.removeLastAnnotation()
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !screens.contains(where: { $0.view.isEditingText }) else { return false }
        // The four that make shortcuts; anything else the event carries doesn't matter here.
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 0x35, modifiers.isEmpty {  // Escape
            onCancel()
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            undo()
            return true
        }
        if modifiers.subtracting(.shift).isEmpty, let character = event.characters?.first, let tool = Tool(key: character) {
            select(tool)
            return true
        }
        return false
    }

    // MARK: Capture

    /// What the capture of `choice` is made of: the frozen screen, the area and its marks.
    func composition(for choice: Choice) -> Composition? {
        guard let view = screens.first(where: { $0.view.screen.display == choice.display })?.view else { return nil }
        return Composition(
            screen: view.screen, selection: choice.selection, annotations: view.annotations, blurred: view.blurred)
    }

    /// The selection is made: no more input, nothing but the frozen screens and their marks.
    func clear() {
        stopListening()
        toolbar?.isHidden = true
        for screen in screens {
            screen.view.clear()
            screen.panel.ignoresMouseEvents = true
        }
    }

    /// The flash over the area captured, then the overlay goes.
    func flash(_ choice: Choice, completion: @escaping () -> Void) {
        guard let view = screens.first(where: { $0.view.screen.display == choice.display })?.view else {
            completion()
            return
        }
        view.flash(choice.selection.rect, completion: completion)
    }

    func close() {
        stopListening()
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
private struct CaptureToolbar: View {
    let tools: ToolState
    let select: (Tool) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases) { tool in
                Button {
                    select(tool)
                } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 13))
                        .frame(width: 18)
                }
                .buttonStyle(.flat(isOn: tools.tool == tool))
                .help("\(tool.name)   \(String(tool.key).uppercased())")
                .accessibilityLabel(tool.name)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.raisedEdge, lineWidth: 1))
        .fixedSize()
    }
}

/// PixelsMatters' icon in the menu bar: the window AppKit gives the status item, which
/// SwiftUI's `MenuBarExtra` keeps out of reach otherwise.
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
