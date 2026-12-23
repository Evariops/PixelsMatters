import AppKit
import Metal
import os
import Shared

/// Runs one switcher: it owns the session and the view, renders, and carries out each input's
/// effect. The host decides where the view lives — the overlay panel in the app, an ordinary
/// window in the lab — and the owner decides what activating or closing a window means.
@MainActor
final class SwitcherController {
    private(set) var session = SwitcherSession()
    let view: SwitcherView
    var host: (any SwitcherHost)?
    let thumbnails: any ThumbnailProviding

    private var layoutConfig = LayoutConfig()
    /// A footer on the card, with the "Quit All" button in it. From the next open on.
    var offersQuitAll = false {
        didSet { layoutConfig.footerHeight = offersQuitAll ? 26 : 0 }
    }
    var debugOverlay = false {
        didSet { needsRender = true }
    }
    /// Show the selected window where it really is, as if in front.
    var previewsSelection = true
    /// Draw the next open's labels and icons ahead, once closed. Off with the switcher.
    var prewarms = true

    /// Asked before every open; `false` cancels it (e.g. Screen Recording missing).
    var canOpen: () -> Bool = { true }
    /// Whether the user asked macOS for less motion (System Settings › Accessibility), read at
    /// each open.
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// The switcher closed on a commit: bring this window forward.
    var onActivate: (WindowDescriptor) -> Void = { _ in }
    /// Close this window; `true` once it is gone, `false` if its app kept it.
    var onCloseWindow: (WindowDescriptor) async -> Bool = { _ in false }
    /// "Quit All" was confirmed: quit the apps of these windows (the switcher closed).
    var onQuitAll: ([WindowDescriptor]) -> Void = { _ in }
    /// Something visible changed (lab inspector).
    var onChange: () -> Void = {}

    private let renderer: SwitcherRenderer
    private var firstFrameSignpost: OSSignpostIntervalState?
    private let source: any WindowSourceProviding
    private let icons: IconTextures
    private let labels: LabelTextures
    private let captions: CaptionTextures
    private var fade: Float = 1
    /// How lifted each tile looks; the selection glides to 1, or goes there at once.
    private var emphasis = Emphasis()
    private var glides = true
    /// Hover counts only once the pointer has moved since the open.
    private var pointerAtOpen = CGPoint.zero
    private var pointerActive = false
    private var hoveredClose: WindowID?
    /// The selection ring's colour, read at each open.
    private var accent = SIMD3<Float>(1, 1, 1)
    private var quitAllHovered = false
    /// How long "Quit All" has been armed: it disarms after `quitAllTimeout`.
    private var quitAllArmedFor: Double = 0
    private static let quitAllTimeout: Double = 3
    /// How much the selected tile grows.
    private static let lift: Float = 0.05
    /// Storage reused from frame to frame — the tiles as drawn, and what the renderer gets —
    /// so that drawing, and every pointer move, allocates nothing.
    private var displayed: [Tile] = []
    private var frameTiles: [RenderTile] = []
    /// What the live thumbnails drawn by the last frames read, a slot per frame, held until
    /// the GPU is done with it: a stream reuses the buffers released. The layer has two
    /// drawables, so once a frame has one, the frame two before it is done: between frames,
    /// only the last two are held. No more: a video's tile draws each of its frames, and a
    /// stream has four buffers — holding them all, it stalls.
    private var drawnBackings: [[AnyObject]] = Array(repeating: [], count: 3)
    private var drawnFrame = 0
    private let selectionPreview = SelectionPreview()
    private var previewSchedule = PreviewSchedule()
    private var previewTasks: [WindowID: Task<Void, Never>] = [:]
    /// Full-size captures: the selection's and the next window's (each weighs tens of MB).
    private var previewCaptures: [WindowID: SurfaceCapture] = [:]
    /// The capture on screen, and its window, held while its layer shows it: SCK reuses
    /// released buffers.
    private var shownPreview: (id: WindowID, capture: SurfaceCapture)?
    /// The capture the shown one replaced, held until the next lands: the screen may still be
    /// drawing it.
    private var replacedPreview: SurfaceCapture?
    /// The window whose preview is kept live (see `keepLive`).
    private var liveID: WindowID?
    /// Windows whose close is under way: a second click on the button waits for the first.
    private var closing: Set<WindowID> = []
    /// Bumped by each prewarm, so that an older one still running stops.
    private var warmGeneration = 0
    /// VoiceOver was on at the open: each selection is announced.
    private var announces = false
    private var announced: WindowID?
    private var needsRender = false
    private var renderedVersion = -1
    private static let fadeDuration: Float = 0.12

    init(
        device: any MTLDevice, source: any WindowSourceProviding,
        thumbnails: any ThumbnailProviding
    ) throws {
        renderer = try SwitcherRenderer(device: device)
        view = SwitcherView(device: device)
        icons = IconTextures(device: device)
        labels = LabelTextures(device: device)
        captions = CaptionTextures(device: device)
        self.source = source
        self.thumbnails = thumbnails
        view.controller = self
    }

    // MARK: Entry points

    /// The trigger hotkey (or the ⌘-Tab override) fired while `modifiers` were held.
    func trigger(with modifiers: KeyModifiers, reverse: Bool = false) {
        handle(session.trigger(with: modifiers, reverse: reverse))
    }

    func noteFocus(_ id: WindowID) { session.noteFocus(id) }

    func seedFocus(frontToBack ids: [WindowID]) { session.seedFocus(frontToBack: ids) }

    /// Opens without a held trigger (menu, lab): stays open until Escape, Return or a click.
    func open(reverse: Bool = false) {
        guard let host else { return }
        guard canOpen() else {
            session.close()
            return
        }
        let signpost = Log.signposter.beginInterval("open")
        defer { Log.signposter.endInterval("open", signpost) }

        let size = host.prepare()
        view.screenScale = host.targetScale()
        let scale = view.backingScale
        setTextureScale(scale)
        let snapshot = source.snapshot()
        let viewport = Rect(x: 0, y: 0, width: Float(size.width), height: Float(size.height))
        guard session.open(snapshot, viewport: viewport, config: layoutConfig, reverse: reverse)
        else {
            Log.enumeration.notice("Nothing to switch to")
            session.close()
            return
        }
        let ids = snapshot.allIDs
        thumbnails.retain(ids)
        labels.retain(ids, appsOf: session.windows)
        icons.retain(appsOf: session.windows)
        thumbnails.refresh(thumbnailRequests(scale: scale), session: session.openCount)

        emphasis.snap(to: session.selectedID)
        glides = !reducesMotion()
        accent = Self.systemAccent()
        previewSchedule.reset()
        pointerAtOpen = NSEvent.mouseLocation
        pointerActive = false
        hoveredClose = nil
        quitAllHovered = false
        announces = NSWorkspace.shared.isVoiceOverEnabled
        announced = nil
        fade = host.isPersistent ? 1 : 0
        host.setOpacity(CGFloat(fade))
        host.present()
        // The first frame waits for the display link: drawing synchronously here would block
        // in `nextDrawable` until the just-shown panel's layer reaches the screen (~100 ms on
        // the first open). The panel starts transparent anyway, for the fade.
        firstFrameSignpost = Log.signposter.beginInterval("first frame")
        needsRender = true
        view.startTicking()
        onChange()
    }

    func close() {
        view.stopTicking()
        if let state = firstFrameSignpost {
            Log.signposter.endInterval("first frame", state)
            firstFrameSignpost = nil
        }
        for task in previewTasks.values { task.cancel() }
        previewTasks.removeAll()
        // `cancel` below stops the preview's stream with the others.
        liveID = nil
        previewCaptures.removeAll()
        shownPreview = nil
        replacedPreview = nil
        selectionPreview.close()
        view.releaseCanvas()
        thumbnails.cancel()
        session.close()
        // The textures go with the switcher; the storage stays for the next open.
        frameTiles.removeAll(keepingCapacity: true)
        for index in drawnBackings.indices { drawnBackings[index].removeAll(keepingCapacity: true) }
        host?.dismiss()
        onChange()
        if host?.isPersistent == false, prewarms {
            // Titles change and windows come and go: get the next open's textures ready.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                self?.prewarm()
            }
        }
    }

    /// Rasterises the labels and icons the next open will show, a few per run-loop turn, on a
    /// copy of the session — so the first open after launch, or after new windows appear,
    /// doesn't pay for them.
    func prewarm() {
        guard prewarms, !session.isVisible, let host else { return }
        view.prepareTicking()
        let size = host.targetSize()
        setTextureScale(host.targetScale() ?? view.backingScale)
        var next = session
        let viewport = Rect(x: 0, y: 0, width: Float(size.width), height: Float(size.height))
        guard next.open(source.snapshot(), viewport: viewport, config: layoutConfig) else {
            return
        }
        warmGeneration += 1
        warm(
            Array(zip(next.windows, next.layout.tiles.map(\.labelMaxAspect)))[...],
            generation: warmGeneration)
    }

    private func warm(_ items: ArraySlice<(WindowDescriptor, Float)>, generation: Int) {
        guard generation == warmGeneration, prewarms, !session.isVisible else { return }
        var budget = RasterBudget(3)
        var index = items.startIndex
        while index < items.endIndex {
            let (window, maxAspect) = items[index]
            _ = labels.label(for: window, maxAspect: maxAspect, budget: &budget)
            _ = icons.icon(for: window.pid, budget: &budget)
            if budget.exhausted { break }
            index += 1
        }
        guard index < items.endIndex else { return }
        DispatchQueue.main.async { [weak self] in
            self?.warm(items[index...], generation: generation)
        }
    }

    /// Under memory pressure: keeps only what is on screen — nothing, once closed.
    func trimMemory() {
        let ids = Set(session.windows.lazy.map(\.id))
        thumbnails.retain(ids)
        labels.retain(ids, appsOf: session.windows)
        icons.retain(appsOf: session.windows)
        previewCaptures = previewCaptures.filter { $0.key == shownPreview?.id }
    }

    /// Labels, captions and icons are drawn at the size they show on this screen.
    private func setTextureScale(_ scale: CGFloat) {
        labels.scale = scale
        captions.scale = scale
        icons.scale = scale
    }

    // MARK: View input

    func key(_ key: NavigationKey) { handle(session.navigation(key)) }

    func click(at point: CGPoint) {
        updateDisplayed()
        handle(session.click(at: SIMD2(Float(point.x), Float(point.y)), displayed: displayed))
    }

    /// The tile under the pointer becomes the selection — once the pointer has really moved,
    /// so a quick switch never picks whatever happened to be under it when the switcher opened.
    func pointerMoved(to point: CGPoint) {
        guard session.isVisible else { return }
        if !pointerActive {
            let now = NSEvent.mouseLocation
            guard hypot(now.x - pointerAtOpen.x, now.y - pointerAtOpen.y) > 3 else { return }
            pointerActive = true
        }
        let location = SIMD2(Float(point.x), Float(point.y))
        updateDisplayed()
        let selected = session.selection
        session.hover(at: location, displayed: displayed)
        let close = displayed.firstIndex { $0.closeHitArea.contains(location) }
            .map { session.windows[$0].id }
        let quitAll = session.layout.quitAllButton?.contains(location) == true
        guard selected != session.selection || close != hoveredClose || quitAll != quitAllHovered
        else { return }
        hoveredClose = close
        quitAllHovered = quitAll
        needsRender = true
        onChange()
    }

    func scroll(_ delta: Float) { handle(session.scrollBy(delta)) }

    #if BENCH
    /// The bench's pointer never really moves: count it as moved.
    func benchActivatePointer() { pointerActive = true }
    /// Set, frames are drawn into this texture instead of the view's layer.
    var benchTarget: (any MTLTexture)?
    #endif

    func viewDidResize() {
        guard session.isVisible else { return }
        session.resize(
            viewport: Rect(
                x: 0, y: 0, width: Float(view.bounds.width), height: Float(view.bounds.height)))
        needsRender = true
        onChange()
    }

    /// Display refresh while open: catches the modifier release, fades in, redraws on change.
    func tick(_ dt: Double) {
        guard session.isVisible else { return }
        // Polled rather than event-driven: a release between the hotkey and the panel
        // becoming key would never reach the view.
        let release = session.modifiersChanged(KeyModifiers(NSEvent.modifierFlags))
        if release != .none {
            handle(release)
            return
        }
        if fade < 1 {
            fade = min(1, fade + Float(dt) / Self.fadeDuration)
            let eased = 1 - pow(1 - fade, 3)
            host?.setOpacity(CGFloat(eased))
        }
        // The fade above stays: nothing moves in it.
        if emphasis.advance(by: glides ? Float(dt) : .infinity, toward: session.selectedID) {
            needsRender = true
        }
        if previewsSelection { updatePreview(dt) }
        if announces { announceSelection() }
        if session.isQuitAllArmed {
            quitAllArmedFor += dt
            if quitAllArmedFor > Self.quitAllTimeout {
                session.disarmQuitAll()
                needsRender = true
            }
        } else {
            quitAllArmedFor = 0
        }
        if needsRender || renderedVersion != thumbnails.version {
            render()
            onChange()
        }
    }

    // MARK: Effects

    private func handle(_ effect: SwitcherSession.Effect) {
        switch effect {
        case .none:
            needsRender = true
            onChange()
        case .open(let reverse):
            open(reverse: reverse)
        case .activate:
            let window = session.selectedWindow
            close()
            if let window { onActivate(window) }
            if host?.isPersistent == true { open() }
        case .close:
            close()
            if host?.isPersistent == true { open() }
        case .quitAll:
            let windows = session.windows
            close()
            onQuitAll(windows)
            if host?.isPersistent == true { open() }
        case .closeWindow(let id):
            closeWindow(id)
        }
    }

    /// Closes the window and drops its tile once it is really gone. An app that keeps it —
    /// unsaved changes, a confirmation sheet — leaves the tile in place instead of making it
    /// blink out and back. A second click while the first close is under way does nothing:
    /// the window it would look for may already be gone.
    private func closeWindow(_ id: WindowID) {
        guard let window = session.windows.first(where: { $0.id == id }),
            closing.insert(id).inserted
        else { return }
        let openCount = session.openCount
        Task {
            defer { closing.remove(id) }
            guard await onCloseWindow(window) else {
                Log.activation.notice("Window kept open by its app")
                return
            }
            session.noteClosed(id)
            forgetPreview(of: id)
            guard session.isVisible, session.openCount == openCount else { return }
            if session.removeWindow(id: id) {
                needsRender = true
                onChange()
            } else {
                handle(.close)
            }
        }
    }

    /// A window closed outside the switcher.
    func noteClosed(_ id: WindowID) { session.noteClosed(id) }

    /// VoiceOver reads nothing of a Metal layer: each new selection is announced instead.
    private func announceSelection() {
        guard let window = session.selectedWindow, window.id != announced else { return }
        announced = window.id
        let text =
            !window.hasReadableTitle || window.title == window.appName
            ? window.appName : "\(window.appName), \(window.title)"
        NSAccessibility.post(
            element: view, notification: .announcementRequested,
            userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}

// MARK: - Rendering

extension SwitcherController {
    private func render() {
        needsRender = false
        defer {
            if let state = firstFrameSignpost {
                Log.signposter.endInterval("first frame", state)
                firstFrameSignpost = nil
            }
        }
        renderedVersion = thumbnails.version
        // Missing labels and icons are drawn a few per frame; the rest follow next frames.
        var budget = RasterBudget(4)
        let windows = session.windows
        let layout = session.layout
        view.place(panel: layout.panel)
        updateDisplayed()
        frameTiles.removeAll(keepingCapacity: true)
        drawnFrame = (drawnFrame + 1) % drawnBackings.count
        drawnBackings[drawnFrame].removeAll(keepingCapacity: true)
        // One per tile laid out: none when the viewport has no room for them.
        for index in displayed.indices {
            let window = windows[index]
            let captured = thumbnails.thumbnail(for: window.id)
            if let backing = captured?.backing { drawnBackings[drawnFrame].append(backing) }
            let thumbnail = captured?.texture
            // Rasterised for the tile at rest: the lift only moves it, never redraws it.
            let label = labels.label(
                for: window, maxAspect: layout.tiles[index].labelMaxAspect, budget: &budget)
            frameTiles.append(
                RenderTile(
                    tile: displayed[index], thumbnail: thumbnail,
                    icon: thumbnail == nil ? icons.icon(for: window.pid, budget: &budget) : nil,
                    label: label, emphasis: emphasis.value(for: window.id),
                    closeHovered: hoveredClose == window.id))
        }
        if budget.exhausted { needsRender = true }
        let frame = RenderFrame(
            canvas: view.canvas, panel: layout.panel, tiles: frameTiles, accent: accent,
            frosted: view.blurEnabled, debugOverlay: debugOverlay,
            quitAll: layout.quitAllButton.map(quitAllButton))
        #if BENCH
        if let benchTarget {
            renderer.render(frame, into: benchTarget)
            return
        }
        #endif
        if renderer.render(frame, in: view.metalLayer) {
            // This frame got its drawable: the one two before it is done.
            drawnBackings[(drawnFrame + 1) % drawnBackings.count].removeAll(keepingCapacity: true)
        }
    }

    private func quitAllButton(_ rect: Rect) -> QuitAllButton {
        let armed = session.isQuitAllArmed
        let caption =
            armed
            ? captions.caption(Self.armedCaption, color: Self.alarm)
            : quitAllHovered ? captions.caption(Self.quitAllCaption) : nil
        return QuitAllButton(
            rect: rect, glyph: captions.symbol("power"), caption: caption, armed: armed,
            hovered: quitAllHovered)
    }

    /// Looked up once: the captions are drawn every frame.
    private static let quitAllCaption = String(localized: "Quit all apps")
    private static let armedCaption = String(localized: "Click again to quit all")

    /// The armed caption's red: the close buttons' own.
    private static let alarm = NSColor(srgbRed: 1, green: 0.373, blue: 0.341, alpha: 1)

    /// `displayed` ← the tiles as drawn: each grown by its emphasis, eased in and out.
    private func updateDisplayed() {
        let windows = session.windows
        let tiles = session.layout.tiles
        displayed.removeAll(keepingCapacity: true)
        for (window, tile) in zip(windows, tiles) {
            let value = emphasis.value(for: window.id)
            displayed.append(
                value > 0 ? tile.scaled(by: 1 + Self.lift * value * value * (3 - 2 * value)) : tile)
        }
    }

    /// The user's accent colour (System Settings › Appearance), for the selection ring.
    private static func systemAccent() -> SIMD3<Float> {
        let color = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .white
        return SIMD3(
            Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent))
    }

    /// On-screen windows only: the window server renders nothing for the others. Sized in
    /// pixels of the screen the switcher opens on.
    private func thumbnailRequests(scale: CGFloat) -> [ThumbnailRequest] {
        zip(session.windows, session.layout.tiles)
            .compactMap { window, tile in
                window.isOnScreen ? Self.request(window, tile, scale: scale) : nil
            }
    }

    /// The thumbnail of window `id`'s tile, as captured at the open.
    private func thumbnailRequest(for id: WindowID) -> ThumbnailRequest? {
        guard let index = session.windows.firstIndex(where: { $0.id == id }),
            index < session.layout.tiles.count
        else { return nil }
        return Self.request(
            session.windows[index], session.layout.tiles[index], scale: view.backingScale)
    }

    private static func request(
        _ window: WindowDescriptor, _ tile: Tile, scale: CGFloat
    ) -> ThumbnailRequest {
        let scale = Float(scale)
        return ThumbnailRequest(
            id: window.id, pixelWidth: Int(tile.frame.width * scale),
            pixelHeight: Int(tile.frame.height * scale), windowAspect: window.aspectRatio)
    }
}

// MARK: - Preview

extension SwitcherController {
    /// Shows each selection, captured at full size, where its window is (see
    /// `PreviewSchedule`), then keeps it live. Nothing is moved: the preview is drawn below the
    /// switcher, and the real windows keep their order whatever is picked.
    private func updatePreview(_ dt: Double) {
        guard host?.previewsWindows == true else { return }
        switch previewSchedule.advance(by: dt, selected: session.selectedID) {
        case .none: return
        case .show(let id): showPreview(of: id)
        case .capture(let id): capturePreview(of: id)
        }
    }

    /// The selection's capture, at once if it is there (the next window's is captured ahead).
    /// Until it lands, the previous preview stays: a thumbnail scaled up would show blurred
    /// and a few pixels off. A selection that can't be previewed takes it down.
    private func showPreview(of id: WindowID?) {
        guard let id, let window = previewable(id) else {
            stopLive()
            shownPreview = nil
            selectionPreview.showNothing()
            return
        }
        guard let capture = previewCaptures[id] else { return }
        show(capture, of: window)
    }

    /// Captures window `id` at full size, unless it is already, or being. On landing, it is
    /// kept only if it is still the selection or the window after it — a sweep across the
    /// tiles would otherwise pile up captures of tens of MB each — and shown if it is the
    /// selection.
    private func capturePreview(of id: WindowID) {
        guard previewCaptures[id] == nil, previewTasks[id] == nil, previewable(id) != nil else {
            return
        }
        let openCount = session.openCount
        previewTasks[id] = Task { [weak self] in
            let captured = await self?.thumbnails.preview(of: id)
            guard let self, !Task.isCancelled, session.isVisible, session.openCount == openCount
            else { return }
            previewTasks[id] = nil
            let selected = previewSchedule.isShowing && session.selectedID == id
            guard let captured else {
                if selected { showPreview(of: nil) }
                return
            }
            guard id == session.selectedID || id == windowAfter(session.selectedID) else { return }
            previewCaptures[id] = captured
            if selected, let window = previewable(id) { show(captured, of: window) }
        }
    }

    private func show(_ capture: SurfaceCapture, of window: WindowDescriptor) {
        replacedPreview = shownPreview?.capture
        shownPreview = (window.id, capture)
        selectionPreview.show(capture.surface, over: window.frame)
        refreshTile(window.id, from: capture)
        keepLive(window.id)
        // Tab goes to the next window: capture it ahead, and keep only these two.
        guard let next = windowAfter(window.id) else { return }
        previewCaptures = previewCaptures.filter { $0.key == window.id || $0.key == next }
        capturePreview(of: next)
    }

    /// The shown window's stream turns full size and feeds the preview — and, scaled down on
    /// the GPU, its tile — with each frame that changed: a video plays in both at its own
    /// rate, a still window costs 2 frames a second (see `WindowStreams`). Until the stream
    /// runs, the preview keeps its one-shot capture.
    private func keepLive(_ id: WindowID) {
        guard liveID != id else { return }
        liveID = id
        thumbnails.setPreviewed(id) { [weak self] capture in self?.liveFrame(capture, of: id) }
    }

    private func liveFrame(_ capture: SurfaceCapture, of id: WindowID) {
        guard session.isVisible, session.selectedID == id, shownPreview?.id == id,
            liveID == id
        else { return }
        replacedPreview = shownPreview?.capture
        shownPreview = (id, capture)
        previewCaptures[id] = capture
        selectionPreview.update(capture.surface)
        refreshTile(id, from: capture)
    }

    /// The selection's tile follows its preview: the same capture, scaled down on the GPU,
    /// rather than a capture of its own.
    private func refreshTile(_ id: WindowID, from capture: SurfaceCapture) {
        guard let request = thumbnailRequest(for: id) else { return }
        thumbnails.update(from: capture, fitting: request, session: session.openCount)
    }

    private func stopLive() {
        liveID = nil
        thumbnails.setPreviewed(nil, onFrame: nil)
    }

    /// The window is gone: its capture neither stays on screen nor is kept.
    private func forgetPreview(of id: WindowID) {
        previewCaptures[id] = nil
        previewTasks.removeValue(forKey: id)?.cancel()
        guard shownPreview?.id == id else { return }
        stopLive()
        shownPreview = nil
        selectionPreview.showNothing()
    }

    /// The window Tab moves to from `id`.
    private func windowAfter(_ id: WindowID?) -> WindowID? {
        guard let id, let index = session.windows.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        return session.windows[(index + 1) % session.windows.count].id
    }

    /// Only windows the window server draws can be captured.
    private func previewable(_ id: WindowID) -> WindowDescriptor? {
        session.windows.first { $0.id == id && $0.isOnScreen }
    }
}
