import AppKit
import Foundation
import Metal
import Shared
import Testing

@testable import Switch

@MainActor
private final class FakeSource: WindowSourceProviding {
    var windows: [WindowDescriptor]

    init(_ windows: [WindowDescriptor]) { self.windows = windows }

    func snapshot() -> WindowSnapshot {
        WindowSnapshot(windows: windows, allIDs: Set(windows.map(\.id)), front: windows.first?.id)
    }
}

@MainActor
private final class FakeThumbnails: ThumbnailProviding {
    private(set) var version = 0
    private(set) var requested: [[WindowID]] = []
    private(set) var retained: [Set<WindowID>] = []
    private(set) var cancels = 0

    func thumbnail(for id: WindowID) -> Thumbnail? { nil }
    func refresh(_ requests: [ThumbnailRequest], session: Int) { requested.append(requests.map(\.id)) }
    func cancel() { cancels += 1 }
    func retain(_ ids: Set<WindowID>) { retained.append(ids) }
}

@MainActor
private final class FakeHost: SwitcherHost {
    let size = CGSize(width: 1600, height: 1000)
    private(set) var isShown = false
    private(set) var opens = 0
    private(set) var opacity: CGFloat = 1

    var isPersistent: Bool { false }
    func targetSize() -> CGSize { size }
    func prepare() -> CGSize { size }
    func present() { isShown = true; opens += 1 }
    func dismiss() { isShown = false }
    func setOpacity(_ opacity: CGFloat) { self.opacity = opacity }
}

/// The controller with everything around it faked: the windows, their thumbnails, the panel, and
/// what activating, closing and quitting do.
@MainActor
@Suite("Switcher controller", .enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs Metal"))
struct SwitcherControllerTests {
    private let source: FakeSource
    private let thumbnails = FakeThumbnails()
    private let host = FakeHost()
    private let controller: SwitcherController

    init() throws {
        source = FakeSource([window(1), window(2), window(3, onScreen: false, hidden: true)])
        let device = try #require(MTLCreateSystemDefaultDevice())
        controller = try SwitcherController(device: device, source: source, thumbnails: thumbnails)
        controller.host = host
        controller.prewarms = false
        controller.previewsSelection = false
        controller.view.setFrameSize(host.size)
    }

    /// Until `condition` holds, or five seconds have passed: closes run in tasks of their own.
    private func settle(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func point(_ rect: Rect) -> CGPoint { CGPoint(x: CGFloat(rect.center.x), y: CGFloat(rect.center.y)) }

    @Test("releasing the trigger brings the selected window forward, once the switcher is gone")
    func commit() {
        var activated: [WindowID] = []
        controller.onActivate = { [host] window in
            activated.append(window.id)
            #expect(!host.isShown)
        }
        controller.trigger(with: .option)
        #expect(host.isShown && controller.session.isVisible)
        #expect(controller.session.selectedID == 2)
        // No key is held on the Mac that runs the tests: the first frame sees the release.
        controller.tick(1.0 / 60)
        #expect(activated == [2])
        #expect(!host.isShown && !controller.session.isVisible)
    }

    @Test("Escape, or a click outside, activates nothing")
    func cancelled() {
        controller.onActivate = { _ in Issue.record("activated") }
        controller.open()
        controller.key(.escape)
        #expect(!host.isShown)
        controller.open()
        controller.click(at: CGPoint(x: 1, y: 1))
        #expect(!host.isShown && host.opens == 2)
    }

    @Test("with nothing to switch to, or not allowed to open, nothing shows")
    func nothingToShow() {
        source.windows = []
        controller.open()
        #expect(host.opens == 0 && !controller.session.isVisible)
        source.windows = [window(1), window(2)]
        controller.canOpen = { false }
        controller.trigger(with: .option)
        #expect(host.opens == 0 && !controller.session.isVisible)
        // The refused trigger leaves nothing held: the next one opens.
        controller.canOpen = { true }
        controller.trigger(with: .option)
        #expect(host.opens == 1)
        controller.close()
    }

    @Test("the windows on screen alone are captured, and only while the switcher is open")
    func captures() {
        controller.open()
        #expect(thumbnails.requested == [[1, 2]] || thumbnails.requested == [[2, 1]])
        #expect(thumbnails.retained == [[1, 2, 3]])
        let before = thumbnails.cancels
        controller.close()
        #expect(thumbnails.cancels == before + 1)
    }

    @Test("a window's close button drops its tile once the window is gone, and asks only once")
    func closeWindow() async throws {
        var asked: [WindowID] = []
        var answers: [CheckedContinuation<Bool, Never>] = []
        controller.onCloseWindow = { window in
            asked.append(window.id)
            return await withCheckedContinuation { answers.append($0) }
        }
        controller.open()
        let index = try #require(controller.session.windows.firstIndex { $0.id == 1 })
        let button = point(controller.session.layout.tiles[index].closeButton)
        controller.click(at: button)
        controller.click(at: button)
        try await settle { answers.count == 1 }
        #expect(asked == [1])
        #expect(controller.session.windows.count == 3)
        answers.removeFirst().resume(returning: true)
        try await settle { controller.session.windows.count == 2 }
        #expect(!controller.session.windows.contains { $0.id == 1 })
        #expect(controller.session.isVisible)
        controller.close()
    }

    @Test("a window its app keeps open keeps its tile")
    func keptWindow() async throws {
        var answered = false
        controller.onCloseWindow = { _ in
            defer { answered = true }
            return false
        }
        controller.open()
        controller.click(at: point(controller.session.layout.tiles[0].closeButton))
        try await settle { answered }
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.session.windows.count == 3)
        controller.close()
    }

    @Test("closing the last window closes the switcher")
    func lastWindow() async throws {
        source.windows = [window(1)]
        controller.onCloseWindow = { _ in true }
        controller.open()
        controller.click(at: point(controller.session.layout.tiles[0].closeButton))
        try await settle { !host.isShown }
        #expect(!host.isShown && !controller.session.isVisible)
    }

    @Test("Quit All isn't there unless asked for")
    func noQuitAll() {
        controller.open()
        #expect(controller.session.layout.quitAllButton == nil)
        controller.close()
        controller.offersQuitAll = true
        controller.open()
        #expect(controller.session.layout.quitAllButton != nil)
        controller.close()
        controller.offersQuitAll = false
        controller.open()
        #expect(controller.session.layout.quitAllButton == nil)
        controller.close()
    }

    @Test("Quit All takes two clicks within three seconds, and gives every window shown")
    func quitAll() throws {
        var quit: [[WindowID]] = []
        controller.onQuitAll = { quit.append($0.map(\.id).sorted()) }
        controller.offersQuitAll = true
        controller.open()
        let button = point(try #require(controller.session.layout.quitAllButton))
        controller.click(at: button)
        #expect(controller.session.isQuitAllArmed)
        for _ in 0..<32 { controller.tick(0.1) }
        #expect(!controller.session.isQuitAllArmed)
        controller.click(at: button)
        #expect(quit.isEmpty)
        controller.tick(0.1)
        controller.click(at: button)
        #expect(quit == [[1, 2, 3]])
        #expect(!host.isShown)
    }

    @Test("the switcher fades in")
    func fade() {
        controller.open()
        #expect(host.opacity == 0)
        for _ in 0..<10 { controller.tick(1.0 / 60) }
        #expect(host.opacity == 1)
        controller.close()
    }
}

/// The windows on screen as the test says, and which exist or are on another Space.
@MainActor
private final class FakeFocusSource: FocusSourceProviding {
    let filter = EnumerationFilter()
    var onScreen: [CGWindowInfo] = []
    var allSpaces: Set<WindowID> = []

    func onScreenEntries(into entries: inout [CGWindowInfo]) { entries = onScreen }
    func existingWindowIDs() -> Set<WindowID> { Set(onScreen.map(\.windowID)) }
    func windowsOnAllSpaces() -> Set<WindowID> { allSpaces }
}

@MainActor
@Suite("Focus tracker")
struct FocusTrackerTests {
    /// The windows reported closed.
    private final class Closed {
        var ids: [WindowID] = []
    }

    private let source = FakeFocusSource()
    private let closed = Closed()

    private func tracker(
        isShown: Bool = true, isClosed: @escaping @Sendable (CGWindowInfo) -> Bool? = { _ in true }
    ) -> FocusTracker {
        FocusTracker(
            source: source, elements: WindowElements(),
            system: .init(isTrusted: { true }, isShown: { _ in isShown }, isClosed: { window, _ in isClosed(window) }),
            onFocus: { _ in }, onClosed: { [closed] in closed.ids.append($0) })
    }

    /// What the tracker reports after windows 1 and 2, then only 1, are on screen.
    private func reported(by tracker: FocusTracker, rebaseline: Bool = false) async throws -> [WindowID] {
        source.onScreen = [entry(1), entry(2)]
        tracker.sample(rebaseline: true)
        source.onScreen = [entry(1)]
        tracker.sample(rebaseline: rebaseline)
        for _ in 0..<40 where closed.ids.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        return closed.ids
    }

    @Test("a window that left the screen and that its app no longer lists was closed")
    func closedWindow() async throws {
        #expect(try await reported(by: tracker()) == [2])
    }

    @Test("a minimized window, or one whose app doesn't answer, wasn't")
    func minimized() async throws {
        #expect(try await reported(by: tracker(isClosed: { _ in false })).isEmpty)
        #expect(try await reported(by: tracker(isClosed: { _ in nil })).isEmpty)
    }

    @Test("a window on the Space just left, or of an app just hidden, wasn't closed")
    func otherSpace() async throws {
        source.allSpaces = [1, 2]
        #expect(try await reported(by: tracker()).isEmpty)
        source.allSpaces = []
        #expect(try await reported(by: tracker(isShown: false)).isEmpty)
    }

    @Test("a new baseline infers nothing")
    func rebaseline() async throws {
        #expect(try await reported(by: tracker(), rebaseline: true).isEmpty)
    }
}

@MainActor
@Suite("Window switcher settings")
struct WindowSwitcherTests {
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: "PixelsMattersTests-\(UUID().uuidString)")!
        // Off: no shortcut is registered on the Mac that runs the tests, and no window made.
        defaults.set(false, forKey: "switch.enabled")
    }

    @Test("by default the selection is previewed, ⌘-Tab stays the system's, and nothing quits apps")
    func byDefault() {
        let switcher = WindowSwitcher(defaults: defaults)
        #expect(switcher.previewsSelection && switcher.blursBackground)
        #expect(!switcher.replacesCommandTab && !switcher.offersQuitAll)
        #expect(!switcher.isEnabled && !switcher.needsScreenRecording)
    }

    @Test("each setting is kept")
    func kept() {
        let switcher = WindowSwitcher(defaults: defaults)
        switcher.offersQuitAll = true
        switcher.replacesCommandTab = true
        switcher.previewsSelection = false
        switcher.blursBackground = false
        let again = WindowSwitcher(defaults: defaults)
        #expect(again.offersQuitAll && again.replacesCommandTab)
        #expect(!again.previewsSelection && !again.blursBackground)
    }

    @Test("off, the menu opens nothing")
    func off() {
        let switcher = WindowSwitcher(defaults: defaults)
        switcher.onNeedsSetup = { Issue.record("asked for setup") }
        switcher.open()
    }
}
