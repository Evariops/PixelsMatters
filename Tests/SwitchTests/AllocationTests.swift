import Testing

@testable import Switch
@testable import SwitchLab

#if DEBUG
private let isDebugBuild = true
#else
private let isDebugBuild = false
#endif

/// What runs on every display frame, pointer move and key press while the switcher is open
/// allocates nothing; neither does a reopen, which refills the previous session's storage.
///
/// The counts hold for optimised code only — unoptimised generics and closures allocate — so
/// the suite runs in `make test-allocations` (release, `-DBENCH`), not in a debug `swift test`.
@Suite(
    "Allocations",
    .enabled(
        if: Allocations.isAvailable && !isDebugBuild,
        "zero-allocation counts hold in optimised builds: run `make test-allocations`"))
struct AllocationTests {
    /// Allocations over 100 runs of `body`, after enough runs to reach steady state.
    private func allocations(_ body: () -> Void) -> Int {
        for _ in 0..<200 { body() }
        return Allocations.count {
            for _ in 0..<100 { body() }
        }
    }

    private let windows = (1...40).map { window(WindowID($0), width: Float(600 + $0 * 37)) }

    @Test("the counter sees allocations")
    func counterWorks() {
        var storage: [Int] = []
        let count = Allocations.count { storage.append(contentsOf: 0..<100) }
        #expect(count > 0 && storage.count == 100)
        #expect(Allocations.count { storage[0] += 1 } == 0)
    }

    @Test("the selection gliding from tile to tile, and settled")
    func emphasis() {
        var emphasis = Emphasis()
        emphasis.snap(to: 1)
        var frame = 0
        #expect(
            allocations {
                frame += 1
                _ = emphasis.advance(by: 1.0 / 120, toward: WindowID(frame / 24 % 6 + 1))
            } == 0)
        #expect(allocations { _ = emphasis.advance(by: 1.0 / 120, toward: 1) } == 0)
    }

    @Test("keys, scrolling, hovering and the modifier poll of an open session")
    func input() {
        var session = SwitcherSession()
        session.open(snapshot(windows), viewport: screen)
        let tiles = session.layout.tiles
        var preview = PreviewSchedule()
        var index = 0
        #expect(
            allocations {
                index = (index + 7) % tiles.count
                _ = session.navigation(.tab)
                _ = session.navigation(.backTab)
                _ = session.navigation(.down)
                _ = session.navigation(.left)
                _ = session.scrollBy(25)
                session.hover(at: tiles[index].frame.center, displayed: tiles)
                _ = session.click(at: SIMD2(-10, -10))
                _ = session.modifiersChanged([])
                _ = preview.advance(by: 1.0 / 120, selected: session.selectedID)
            } == 0)
    }

    @Test("hit testing and arrow moves on a layout")
    func layoutQueries() {
        let layout = Layout(aspectRatios: windows.map(\.aspectRatio), viewport: screen)
        var index = 0
        #expect(
            allocations {
                index = (index + 5) % layout.tiles.count
                _ = layout.hitTest(layout.tiles[index].closeButton.center, front: 2)
                _ = layout.hitTest(SIMD2(1, 1))
                _ = layout.neighbor(of: index, .down)
                _ = layout.neighbor(of: index, .up)
            } == 0)
    }

    @Test("a relayout and a reopen reuse the storage they had")
    func reuse() {
        var layout = Layout.empty
        let ratios = windows.map(\.aspectRatio)
        #expect(
            allocations {
                layout.update(count: ratios.count, viewport: screen) { ratios[$0] }
            } == 0)

        var session = SwitcherSession()
        session.seedFocus(frontToBack: windows.map(\.id))
        let shown = snapshot(windows)
        #expect(
            allocations {
                session.open(shown, viewport: screen)
                session.close()
            } == 0)
    }

    @Test("an enumeration refills the previous snapshot")
    func enumeration() {
        let entries = (1...60).map { entry(WindowID($0), pid: ProcessID($0 % 9)) }
        let zOrder = entries.reversed().prefix(20).map(\.windowID)
        var ordered: [CGWindowInfo] = []
        var shown = WindowSnapshot(windows: [], allIDs: [], front: nil)
        let hidden: Set<ProcessID> = [3]
        #expect(
            allocations {
                WindowList.onScreenFirst(zOrder: zOrder, entries: entries, into: &ordered)
                WindowList.fill(
                    &shown, entries: ordered, hiddenPIDs: hidden, frontPID: 4,
                    filter: EnumerationFilter())
            } == 0)
        #expect(shown.windows.count == 60 && shown.front != nil)
    }
}
