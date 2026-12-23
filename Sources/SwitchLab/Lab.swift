#if DEBUG
import AppKit
import Metal
import SwiftUI
@testable import Switch

/// A bench for the switcher in an ordinary, resizable window — breakpoints, the view
/// debugger and screenshots all work. The session stays open: committing or dismissing only
/// re-enumerates, and activations and closes are logged instead of performed.
///
/// Synthetic windows of awkward shapes come with test-card thumbnails (border, center cross,
/// declared size) so letterboxing and centering read at a glance; the inspector lists each
/// tile's order, focus stamp, tile size and thumbnail origin and size. "This Mac" runs the
/// real enumeration and captures instead (Screen Recording is then asked for the process
/// that launched Switch).
@MainActor
package final class Lab: NSObject, NSWindowDelegate {
    private static var shown: Lab?

    private let window: NSWindow
    private let controller: SwitcherController
    private let model = LabModel()
    private let fake = FakeWindows()

    /// `make lab`: opens it, once the app has launched.
    package static func open() {
        if shown == nil, let device = MTLCreateSystemDefaultDevice() {
            shown = try? Lab(device: device, systemSource: SystemWindowSource())
        }
        shown?.show()
    }

    private init(device: any MTLDevice, systemSource: SystemWindowSource) throws {
        let model = self.model
        let fake = self.fake
        let source = LabSource(model: model, fake: fake, system: systemSource)
        let thumbnails = LabThumbnails(
            model: model, fake: FakeThumbnails(device: device),
            real: ScreenCaptureThumbnails(device: device))
        controller = try SwitcherController(device: device, source: source, thumbnails: thumbnails)
        controller.host = LabHost(view: controller.view)
        controller.offersQuitAll = true
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
            defer: false)
        super.init()

        controller.onActivate = { model.log("Activate #\($0.id) — \($0.label)") }
        controller.onQuitAll = { windows in
            model.log("Quit All — \(Set(windows.map(\.pid)).count) apps, \(windows.count) windows")
        }
        controller.onCloseWindow = { window in
            model.log("Close #\(window.id) — \(window.label)")
            guard model.useFake else { return false }  // never close real windows from here
            fake.remove(window.id)
            return true
        }
        controller.onChange = { [weak self] in self?.refreshInspector() }

        // Switcher on the left, filling; inspector on the right, fixed width, full height.
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1500, height: 900))
        let inspectorWidth: CGFloat = 520
        controller.view.frame = NSRect(
            x: 0, y: 0, width: content.bounds.width - inspectorWidth,
            height: content.bounds.height)
        controller.view.autoresizingMask = [.width, .height]
        let inspector = NSHostingView(rootView: LabInspector(model: model))
        inspector.frame = NSRect(
            x: content.bounds.width - inspectorWidth, y: 0, width: inspectorWidth,
            height: content.bounds.height)
        inspector.autoresizingMask = [.minXMargin, .height]
        content.addSubview(controller.view)
        content.addSubview(inspector)
        window.contentView = content
        window.title = "Switch Lab"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()

        controller.debugOverlay = model.debugOverlay
        model.reopen = { [weak self] in self?.reopen() }
        model.outlinesChanged = { [weak self] value in self?.controller.debugOverlay = value }
    }

    private func show() {
        NSApp.setActivationPolicy(.regular)  // in the Dock and ⌘-Tab while debugging
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        reopen()
    }

    package func windowWillClose(_ notification: Notification) {
        controller.close()
        NSApp.setActivationPolicy(.accessory)
    }

    private func reopen() {
        controller.close()
        fake.count = model.fakeCount
        if model.useFake { controller.noteFocus(fake.focusedEarlierID) }
        controller.open()
    }

    /// Called at every frame drawn: the table is only touched when a row changed.
    private func refreshInspector() {
        let session = controller.session
        // One row per tile: none when the window is too small to lay any out.
        let rows = session.layout.tiles.indices.map { index in
            let window = session.windows[index]
            let tile = session.layout.tiles[index].frame
            let thumbnail = controller.thumbnails.thumbnail(for: window.id)
            let origin: String
            if let thumbnail {
                let texture = thumbnail.texture
                let fresh = thumbnail.session == session.openCount ? "fresh" : "stale"
                let ratio = Float(texture.width) / Float(max(1, texture.height))
                origin = "\(fresh) \(texture.width)×\(texture.height) px · \(Self.ratio(ratio))"
            } else {
                origin = "app icon"
            }
            let state =
                window.isOnScreen
                ? "on screen"
                : window.isOnOtherSpace
                    ? "other Space" : window.isHidden ? "app hidden" : "off screen"
            return LabRow(
                id: window.id, position: index, selected: index == session.selection,
                app: window.appName, title: window.title, state: state,
                focus: session.focus.stamp(of: window.id).map { "\($0)" } ?? "—",
                tile: "\(Int(tile.width))×\(Int(tile.height)) pt · \(Self.ratio(tile.aspectRatio))"
                    + " (window \(Self.ratio(window.aspectRatio)))",
                thumbnail: origin)
        }
        if rows != model.rows { model.rows = rows }
    }

    private static func ratio(_ value: Float) -> String {
        String(format: "%.2f", value)
    }
}

/// The lab's host: an ordinary window that never closes the switcher.
@MainActor
private final class LabHost: SwitcherHost {
    private weak var view: SwitcherView?

    init(view: SwitcherView) {
        self.view = view
    }

    var isPersistent: Bool { true }
    func targetSize() -> CGSize { view?.bounds.size ?? .zero }
    func prepare() -> CGSize { targetSize() }
    func present() { view?.window?.makeFirstResponder(view) }
    func dismiss() {}
    func setOpacity(_ opacity: CGFloat) {}
}

// MARK: - Inspector

struct LabRow: Identifiable, Equatable {
    let id: WindowID
    let position: Int
    let selected: Bool
    let app: String
    let title: String
    let state: String
    let focus: String
    let tile: String
    let thumbnail: String
}

@MainActor
@Observable
final class LabModel {
    var useFake = true {
        didSet { reopen() }
    }
    var fakeCount = 12 {
        didSet { reopen() }
    }
    var debugOverlay = true {
        didSet { outlinesChanged(debugOverlay) }
    }
    var rows: [LabRow] = []
    var events: [String] = []
    @ObservationIgnored var reopen: () -> Void = {}
    @ObservationIgnored var outlinesChanged: (Bool) -> Void = { _ in }

    func log(_ event: String) {
        events.insert(event, at: 0)
        if events.count > 30 { events.removeLast() }
    }
}

private struct LabInspector: View {
    @Bindable var model: LabModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Windows", selection: $model.useFake) {
                Text("Synthetic").tag(true)
                Text("This Mac").tag(false)
            }
            .pickerStyle(.segmented)
            HStack {
                Stepper("Count: \(model.fakeCount)", value: $model.fakeCount, in: 1...40)
                    .disabled(!model.useFake)
                Spacer()
                Toggle("Outlines", isOn: $model.debugOverlay)
                Button("Re-enumerate") { model.reopen() }
            }
            Text("Tab / arrows / click select · Return or click commits · Escape re-opens")
                .font(.caption).foregroundStyle(.secondary)
            Table(model.rows) {
                TableColumn("#") { row in
                    Text(row.selected ? "▶ \(row.position)" : "\(row.position)")
                }
                .width(36)
                TableColumn("Window") { row in
                    VStack(alignment: .leading) {
                        Text(row.app).font(.caption.bold())
                        Text(row.title).font(.caption).lineLimit(1)
                    }
                }
                TableColumn("State") { row in Text(row.state).font(.caption) }.width(70)
                TableColumn("Focus") { row in Text(row.focus).font(.caption) }.width(40)
                TableColumn("Tile / thumbnail") { row in
                    VStack(alignment: .leading) {
                        Text(row.tile).font(.caption.monospacedDigit())
                        Text(row.thumbnail).font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            GroupBox("Events") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.events.enumerated()), id: \.offset) { _, event in
                            Text(event).font(.caption.monospaced())
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 110)
            }
        }
        .padding(12)
    }
}

// MARK: - Sources

@MainActor
private final class LabSource: WindowSourceProviding {
    private let model: LabModel
    private let fake: FakeWindows
    private let system: SystemWindowSource

    init(model: LabModel, fake: FakeWindows, system: SystemWindowSource) {
        self.model = model
        self.fake = fake
        self.system = system
    }

    func snapshot() -> WindowSnapshot {
        model.useFake ? fake.snapshot() : system.snapshot()
    }
}

/// Windows of awkward shapes and states, cycled up to `count`.
@MainActor
private final class FakeWindows {
    private enum State { case onScreen, focusedEarlier, appHidden, otherSpace, neverFocused }

    private struct Spec {
        let app: String
        let title: String
        let size: SIMD2<Float>
        let state: State

        init(_ app: String, _ title: String, _ width: Float, _ height: Float, _ state: State) {
            self.app = app
            self.title = title
            self.size = SIMD2(width, height)
            self.state = state
        }
    }

    private static let specs: [Spec] = [
        Spec("Safari", "16:10 landscape", 1440, 900, .onScreen),
        Spec("Terminal", "9:16 portrait", 540, 960, .onScreen),
        Spec("Xcode", "21:9 ultra-wide", 2520, 1080, .onScreen),
        Spec("Notes", "1:1 square", 800, 800, .onScreen),
        Spec("Mail", "4:3 classic", 1024, 768, .onScreen),
        Spec("Preview", "1:3 tall, clamped to 1:2", 400, 1200, .onScreen),
        Spec("Music", "4:1 banner, clamped to 2.4:1", 1600, 400, .onScreen),
        Spec("Finder", "small 420×300", 420, 300, .onScreen),
        Spec("Calendar", "off screen, focused earlier", 1200, 800, .focusedEarlier),
        Spec("Messages", "app hidden (⌘H)", 900, 700, .appHidden),
        Spec("Slack", "ordered out, never focused: not shown", 1200, 800, .neverFocused),
        Spec("Maps", "on another Space, never focused", 1100, 760, .otherSpace),
    ]

    var count = 12
    private var removed = Set<WindowID>()
    private let pid = ProcessInfo.processInfo.processIdentifier

    var focusedEarlierID: WindowID { Self.id(8) }

    func snapshot() -> WindowSnapshot {
        let all = (0..<count)
            .map { index -> WindowDescriptor in
                let spec = Self.specs[index % Self.specs.count]
                let round = index / Self.specs.count
                return WindowDescriptor(
                    id: Self.id(index), pid: pid, appName: spec.app,
                    title: round == 0 ? spec.title : "\(spec.title) · \(round + 1)",
                    frame: Rect(origin: .zero, size: spec.size),
                    isOnScreen: spec.state == .onScreen, isHidden: spec.state == .appHidden,
                    isOnOtherSpace: spec.state == .otherSpace)
            }
            .filter { !removed.contains($0.id) }
        let ordered = all.filter(\.isOnScreen) + all.filter { !$0.isOnScreen }
        return WindowSnapshot(
            windows: ordered, allIDs: Set(ordered.map(\.id)), front: ordered.first?.id)
    }

    func remove(_ id: WindowID) { removed.insert(id) }

    private static func id(_ index: Int) -> WindowID { WindowID(1000 + index) }
}

// MARK: - Thumbnails

@MainActor
private final class LabThumbnails: ThumbnailProviding {
    private let model: LabModel
    private let fake: FakeThumbnails
    private let real: ScreenCaptureThumbnails

    init(model: LabModel, fake: FakeThumbnails, real: ScreenCaptureThumbnails) {
        self.model = model
        self.fake = fake
        self.real = real
    }

    private var current: any ThumbnailProviding { model.useFake ? fake : real }

    var version: Int { current.version }
    func thumbnail(for id: WindowID) -> Thumbnail? { current.thumbnail(for: id) }
    func refresh(_ requests: [ThumbnailRequest], session: Int) {
        current.refresh(requests, session: session)
    }
    func cancel() { current.cancel() }
    func retain(_ ids: Set<WindowID>) { current.retain(ids) }
}

/// Test cards drawn at exactly the size a capture would have: the window's aspect fitted in
/// the tile's pixels.
@MainActor
private final class FakeThumbnails: ThumbnailProviding {
    private let device: any MTLDevice
    private var thumbnails: [WindowID: Thumbnail] = [:]
    private(set) var version = 0

    init(device: any MTLDevice) {
        self.device = device
    }

    func thumbnail(for id: WindowID) -> Thumbnail? { thumbnails[id] }

    func refresh(_ requests: [ThumbnailRequest], session: Int) {
        for request in requests {
            let box = Float(request.pixelWidth) / Float(max(1, request.pixelHeight))
            let width =
                request.windowAspect > box
                ? Float(request.pixelWidth) : Float(request.pixelHeight) * request.windowAspect
            let height = width / request.windowAspect
            guard let texture = card(Int(width), Int(height), id: request.id) else { continue }
            thumbnails[request.id] = Thumbnail(texture: texture, session: session)
        }
        version += 1
    }

    func cancel() {}

    func retain(_ ids: Set<WindowID>) {
        thumbnails = thumbnails.filter { ids.contains($0.key) }
    }

    private func card(_ width: Int, _ height: Int, id: WindowID) -> (any MTLTexture)? {
        let hue = CGFloat(id % 7) / 7
        return TextureFactory.appKitTexture(device: device, width: width, height: height) {
            let bounds = NSRect(x: 0, y: 0, width: width, height: height)
            NSColor(hue: hue, saturation: 0.45, brightness: 0.55, alpha: 1).setFill()
            bounds.fill()
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            border.lineWidth = 4
            border.stroke()
            let cross = NSBezierPath()
            cross.move(to: NSPoint(x: bounds.midX, y: 0))
            cross.line(to: NSPoint(x: bounds.midX, y: bounds.maxY))
            cross.move(to: NSPoint(x: 0, y: bounds.midY))
            cross.line(to: NSPoint(x: bounds.maxX, y: bounds.midY))
            cross.lineWidth = 2
            cross.stroke()
            let text =
                "#\(id)\n\(width)×\(height) px\nratio "
                + String(
                    format: "%.2f", Float(width) / Float(max(1, height)))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(
                    ofSize: max(10, CGFloat(height) / 12), weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            (text as NSString).draw(at: NSPoint(x: 10, y: 10), withAttributes: attributes)
        }
    }
}
#endif
