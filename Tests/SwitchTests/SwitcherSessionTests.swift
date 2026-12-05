import Testing

@testable import Switch

@Suite("Switcher session")
struct SwitcherSessionTests {
    private func opened(_ windows: [WindowDescriptor], front: WindowID? = nil) -> SwitcherSession {
        var session = SwitcherSession()
        session.open(snapshot(windows, front: front), viewport: screen)
        return session
    }

    @Test("opening selects the window before the one in front")
    func openSelectsPrevious() {
        let session = opened([window(1), window(2), window(3)])
        #expect(session.isOpen && session.isVisible)
        #expect(session.windows.map(\.id) == [1, 2, 3])
        #expect(session.selection == 1)
        #expect(session.layout.tiles.count == 3)
    }

    @Test("when the front window isn't listed, the first tile is already the previous one")
    func untitledFront() {
        // Window 9 is in front but untitled, so not admitted.
        let session = opened([window(1), window(2)], front: 9)
        #expect(session.selection == 0)
    }

    @Test("a reverse open starts from the last window")
    func reverseOpen() {
        var session = SwitcherSession()
        #expect(session.trigger(with: .option, reverse: true) == .open(reverse: true))
        session.open(snapshot([window(1), window(2), window(3)]), viewport: screen, reverse: true)
        #expect(session.selection == 2)
    }

    @Test("nothing to show: open reports it")
    func emptyOpen() {
        var session = SwitcherSession()
        let shown = session.open(snapshot([]), viewport: screen)
        #expect(!shown)
        #expect(session.selectedWindow == nil)
    }

    @Test("no room for the tiles: open reports it, so the host closes rather than shows nothing")
    func noRoom() {
        var session = SwitcherSession()
        let shown = session.open(
            snapshot([window(1), window(2)]), viewport: Rect(x: 0, y: 0, width: 80, height: 80))
        #expect(!shown)
        #expect(session.layout.tiles.isEmpty)
    }

    @Test("off-screen windows show on another Space, when focused before, or with their app hidden")
    func membership() {
        var session = SwitcherSession()
        session.noteFocus(3)
        session.open(
            snapshot([
                window(1), window(2, onScreen: false), window(3, onScreen: false),
                window(4, onScreen: false, hidden: true),
                window(5, onScreen: false, otherSpace: true),
            ]),
            viewport: screen)
        // 2 was ordered out by its app and never focused.
        #expect(Set(session.windows.map(\.id)) == [1, 3, 4, 5])
    }

    @Test("focus changes made outside the switcher reorder it (most recent first)")
    func focusFromOutside() {
        var session = SwitcherSession()
        let all = [window(1), window(2), window(3), window(4), window(5)]
        // Activated through the switcher, long ago…
        for id: WindowID in [1, 2, 3] { session.noteFocus(id) }
        // …then the user clicked window 4, then window 5 (seen by the focus tracker).
        session.noteFocus(4)
        session.noteFocus(5)
        session.open(snapshot(all, front: 5), viewport: screen)
        #expect(session.windows.map(\.id) == [5, 4, 3, 2, 1])
        #expect(session.selectedWindow?.id == 4)
    }

    @Test("a failed enumeration keeps the history")
    func emptyEnumerationKeepsHistory() {
        var session = SwitcherSession()
        session.noteFocus(7)
        session.open(WindowSnapshot(windows: [], allIDs: [], front: nil), viewport: screen)
        #expect(session.focus.contains(7))
    }

    @Test("the trigger cycles while open; releasing it commits")
    func holdToCycle() {
        var session = SwitcherSession()
        #expect(session.trigger(with: .option) == .open(reverse: false))
        session.open(snapshot([window(1), window(2), window(3)]), viewport: screen)
        #expect(session.trigger(with: .option) == .none)
        #expect(session.selection == 2)
        #expect(session.trigger(with: .option) == .none)
        #expect(session.selection == 0)  // wraps
        #expect(session.modifiersChanged(.option) == .none)
        #expect(session.modifiersChanged([]) == .activate)
    }

    @Test("a menu open is persistent: releasing modifiers doesn't commit")
    func menuOpen() {
        var session = opened([window(1), window(2)])
        #expect(session.modifiersChanged([]) == .none)
        #expect(session.navigation(.escape) == .close)
    }

    @Test("arrows follow the rendered rows")
    func arrows() {
        var session = opened((1...7).map { window(WindowID($0)) })
        let rows = session.layout.rows
        #expect(rows.count >= 2)
        _ = session.navigation(.up)  // first row: stays
        #expect(rows[0].contains(session.selection))
        let before = session.selection
        _ = session.navigation(.down)
        #expect(rows[1].contains(session.selection))
        _ = session.navigation(.up)
        #expect(session.selection == before)
        _ = session.navigation(.right)
        #expect(session.selection == before + 1)
    }

    @Test("clicks: tile or header activates it, close button closes, card does nothing")
    func clicks() {
        var session = opened([window(1), window(2), window(3)])
        let tiles = session.layout.tiles
        #expect(session.click(at: tiles[2].closeButton.center) == .closeWindow(3))
        #expect(
            session.click(at: SIMD2(tiles[0].header.maxX - 2, tiles[0].header.center.y))
                == .activate)
        #expect(session.selection == 0)
        let gap = SIMD2((tiles[0].frame.maxX + tiles[1].frame.minX) / 2, tiles[0].frame.center.y)
        #expect(session.click(at: gap) == .none)
        #expect(session.click(at: SIMD2(1, 1)) == .close)
    }

    @Test("hovering a tile selects it; the card and the outside leave the selection alone")
    func hover() {
        var session = opened([window(1), window(2), window(3)])
        let tiles = session.layout.tiles
        session.hover(at: tiles[2].frame.center)
        #expect(session.selection == 2)
        session.hover(at: tiles[0].closeButton.center)
        #expect(session.selection == 0)
        let gap = SIMD2((tiles[0].frame.maxX + tiles[1].frame.minX) / 2, tiles[0].frame.center.y)
        session.hover(at: gap)
        session.hover(at: SIMD2(1, 1))
        #expect(session.selection == 0)
    }

    @Test("clicks hit the tiles as drawn")
    func clickDisplayedGeometry() {
        var session = opened([window(1), window(2)])
        var displayed = session.layout.tiles
        displayed[1] = displayed[1].scaled(by: 1.3)
        let close = displayed[1].closeButton.center
        #expect(session.click(at: close, displayed: displayed) == .closeWindow(2))
    }

    @Test("removing and reconciling keep the selection on the same window")
    func removeAndReconcile() {
        var session = opened([window(1), window(2), window(3)])
        #expect(session.selectedWindow?.id == 2)
        var remains = session.removeWindow(id: 3)
        #expect(remains && session.selectedWindow?.id == 2)
        session.reconcile(snapshot([window(1), window(2), window(3)]))
        #expect(session.windows.count == 3)
        #expect(session.selectedWindow?.id == 2)
        remains = session.removeWindow(id: 2)
        #expect(remains && session.selectedWindow != nil)
        remains = session.removeWindow(id: 1)
        #expect(remains)
        remains = session.removeWindow(id: 3)
        #expect(!remains)
    }

    @Test("a closed window is forgotten: off screen, it no longer shows")
    func closedWindowsAreForgotten() {
        var session = SwitcherSession()
        session.noteFocus(2)
        session.noteFocus(3)
        session.noteClosed(2)
        session.open(
            snapshot([window(1), window(2, onScreen: false), window(3, onScreen: false)]),
            viewport: screen)
        #expect(session.windows.map(\.id) == [1, 3])  // 1 is in front, 2 was closed
        let remains = session.removeWindow(id: 3)
        #expect(remains && !session.focus.contains(3))
    }

    @Test("close resets everything and the next trigger opens again")
    func close() {
        var session = opened([window(1), window(2)])
        session.close()
        #expect(!session.isOpen && !session.isVisible)
        #expect(session.windows.isEmpty && session.selection == -1)
        #expect(session.trigger(with: .option) == .open(reverse: false))
    }

    @Test("each open bumps the open count")
    func openCount() {
        var session = opened([window(1)])
        let first = session.openCount
        session.close()
        session.open(snapshot([window(1)]), viewport: screen)
        #expect(session.openCount == first + 1)
    }

    @Test("Quit All takes two clicks; anything else in between disarms it")
    func quitAll() {
        var session = SwitcherSession()
        session.open(
            snapshot([window(1), window(2), window(3)]), viewport: screen,
            config: LayoutConfig(footerHeight: 26))
        guard let button = session.layout.quitAllButton?.center else {
            Issue.record("no Quit All button")
            return
        }
        #expect(session.click(at: button) == .none)
        #expect(session.isQuitAllArmed)
        #expect(session.click(at: button) == .quitAll)
        #expect(!session.isQuitAllArmed)

        _ = session.click(at: button)
        _ = session.navigation(.tab)
        #expect(!session.isQuitAllArmed)
        _ = session.click(at: button)
        session.hover(at: button)
        #expect(session.isQuitAllArmed && session.selection == 2)  // hovering the button: no move
        session.disarmQuitAll()
        #expect(session.click(at: button) == .none)
    }
}
