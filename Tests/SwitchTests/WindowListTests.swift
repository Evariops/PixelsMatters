import Testing

@testable import Switch

@Suite("Window list")
struct WindowListTests {
    @Test("on-screen windows lead in z-order, the rest keep their fetch order")
    func onScreenFirst() {
        let merged = WindowList.onScreenFirst(
            zOrder: [5, 3],
            entries: [entry(1, onScreen: false), entry(3), entry(9, onScreen: false), entry(5)])
        #expect(merged.map(\.windowID) == [5, 3, 1, 9])
        #expect(
            WindowList.onScreenFirst(zOrder: [], entries: [entry(2), entry(1)])
                .map(\.windowID) == [2, 1])
    }

    @Test("the filter names its reason")
    func rejections() {
        let filter = EnumerationFilter()
        #expect(filter.rejection(for: entry(1)) == nil)
        #expect(filter.rejection(for: entry(1, layer: 25)) == .layer)
        #expect(filter.rejection(for: entry(1, alpha: 0)) == .transparent)
        #expect(filter.rejection(for: entry(1, width: 40)) == .tooSmall)
        #expect(filter.rejection(for: entry(1, width: 2000, height: 100)) == .extremeAspect)
        #expect(filter.rejection(for: entry(1, title: "")) == .untitled)
        #expect(filter.rejection(for: entry(1, title: nil)) == .untitled)
        #expect(filter.rejection(for: entry(1, title: nil), ignoringTitle: true) == nil)
    }

    @Test("a blank title is set on purpose: the window is shown, under its app's name")
    func blankTitle() {
        let result = WindowList.snapshot(
            entries: [entry(1, title: " ")], hiddenPIDs: [], frontPID: nil,
            filter: EnumerationFilter())
        #expect(result.windows.map(\.id) == [1])
        #expect(result.windows[0].label == "Owner")
    }

    @Test("a snapshot keeps admitted windows, every id, and flags hidden apps")
    func snapshot() {
        let result = WindowList.snapshot(
            entries: [
                entry(1, pid: 10), entry(2, pid: 20, layer: 3), entry(3, pid: 30, onScreen: false),
                entry(4, pid: 40, onScreen: false, otherSpace: true),
            ],
            hiddenPIDs: [30], frontPID: 10, filter: EnumerationFilter())
        #expect(result.windows.map(\.id) == [1, 3, 4])
        #expect(result.allIDs == [1, 2, 3, 4])
        #expect(result.windows[1].isHidden)
        #expect(result.windows[2].isOnOtherSpace && !result.windows[1].isOnOtherSpace)
        #expect(result.front == 1)
    }

    @Test("the front window is the front app's first on-screen window, titled or not")
    func frontWindow() {
        let entries = [entry(7, pid: 1), entry(8, pid: 2, title: nil), entry(9, pid: 2)]
        let result = WindowList.snapshot(
            entries: entries, hiddenPIDs: [], frontPID: 2, filter: EnumerationFilter())
        // Window 8 is untitled, so not shown, but it is what the user is looking at.
        #expect(result.front == 8)
        #expect(!result.windows.map(\.id).contains(8))
    }
}
