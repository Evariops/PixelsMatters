import CoreGraphics
import Foundation
import Testing

@testable import Capture

/// A row as `CGWindowListCopyWindowInfo` gives one, reduced to what the capture reads.
private func row(_ bounds: CGRect, id: Int = 1, owner: Int = 100, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
    [
        kCGWindowNumber as String: id,
        kCGWindowOwnerPID as String: owner,
        kCGWindowLayer as String: layer,
        kCGWindowAlpha as String: alpha,
        kCGWindowBounds as String: bounds.dictionaryRepresentation as NSDictionary,
    ]
}

/// Windows at `frames`, front to back, each of an app of its own.
private func windows(_ frames: CGRect...) -> ScreenWindows {
    ScreenWindows(windows: frames.enumerated().map { index, frame in
        ScreenWindow(id: CGWindowID(index + 1), owner: pid_t(100 + index), frame: frame)
    })
}

extension ScreenWindows {
    fileprivate var frames: [CGRect] { windows.map(\.frame) }

    fileprivate func frame(byEdgeAt x: CGFloat, _ y: CGFloat) -> CGRect? {
        window(byEdgeAt: CGPoint(x: x, y: y))?.frame
    }
}

@Suite("Screen windows")
struct ScreenWindowsTests {
    let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    @Test("ordinary windows are kept front to back; menus, panels, unseen windows and slivers are not")
    func rows() {
        let front = CGRect(x: 100, y: 100, width: 800, height: 600)
        let back = CGRect(x: 300, y: 200, width: 900, height: 700)
        let screen = ScreenWindows(rows: [
            row(CGRect(x: 0, y: 0, width: 1728, height: 37), layer: 24),
            row(front),
            row(CGRect(x: 50, y: 50, width: 400, height: 300), alpha: 0),
            row(CGRect(x: 10, y: 10, width: 30, height: 600)),
            row(back),
        ], display: display)
        #expect(screen.frames == [front, back])
    }

    @Test("each window keeps its number and its process; a row without them is left out")
    func identity() {
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        var unknown = row(frame)
        unknown[kCGWindowNumber as String] = nil
        let screen = ScreenWindows(rows: [unknown, row(frame, id: 42, owner: 7)], display: display)
        #expect(screen.windows == [ScreenWindow(id: 42, owner: 7, frame: frame)])
    }

    @Test("frames are in the screen's points; windows on another display are left out")
    func otherDisplay() {
        // A second display to the right of the main one, a little lower.
        let right = CGRect(x: 1728, y: 200, width: 2560, height: 1440)
        let screen = ScreenWindows(rows: [
            row(CGRect(x: 1828, y: 300, width: 800, height: 600)),
            row(CGRect(x: 100, y: 100, width: 800, height: 600)),
        ], display: right)
        #expect(screen.frames == [CGRect(x: 100, y: 100, width: 800, height: 600)])
    }

    @Test("a point along any edge of a window picks it, the title bar wider; the middle, nothing")
    func edges() {
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        let screen = windows(window)
        let title = ScreenWindows.titleBand, edge = ScreenWindows.edgeBand
        // The title bar.
        #expect(screen.frame(byEdgeAt: 400, 100) == window)
        #expect(screen.frame(byEdgeAt: 400, 100 + title - 1) == window)
        #expect(screen.frame(byEdgeAt: 400, 100 + title) == nil)
        // The left, right and bottom edges.
        #expect(screen.frame(byEdgeAt: 100 + edge - 1, 400) == window)
        #expect(screen.frame(byEdgeAt: 100 + edge, 400) == nil)
        #expect(screen.frame(byEdgeAt: 900 - 1, 400) == window)
        #expect(screen.frame(byEdgeAt: 900 - edge, 400) == nil)
        #expect(screen.frame(byEdgeAt: 400, 700 - 1) == window)
        #expect(screen.frame(byEdgeAt: 400, 700 - edge) == nil)
        // Outside.
        #expect(screen.frame(byEdgeAt: 400, 99) == nil)
        #expect(screen.frame(byEdgeAt: 950, 110) == nil)
    }

    @Test("a window behind another counts where it shows, once nothing covers it")
    func besideAnother() {
        let front = CGRect(x: 100, y: 100, width: 400, height: 400)
        let back = CGRect(x: 500, y: 50, width: 600, height: 400)
        let screen = windows(front, back)
        #expect(screen.frame(byEdgeAt: 700, 60) == back)
        #expect(screen.frame(byEdgeAt: 1095, 300) == back)
        #expect(screen.frame(byEdgeAt: 400, 110) == front)
    }

    /// The capture is cut from the frozen screen: the other window would be in the picture.
    @Test("a window another one covers isn't offered, wherever it is pointed at; the one in front is")
    func covered() {
        let front = CGRect(x: 100, y: 100, width: 400, height: 400)
        let back = CGRect(x: 300, y: 50, width: 600, height: 400)
        let screen = windows(front, back)
        // The back window's bar, beside the front one, and above it; its right edge.
        #expect(screen.frame(byEdgeAt: 700, 60) == nil)
        #expect(screen.frame(byEdgeAt: 400, 60) == nil)
        #expect(screen.frame(byEdgeAt: 895, 300) == nil)
        // Where the front window covers the back one's band: the front one's bar.
        #expect(screen.frame(byEdgeAt: 400, 110) == front)
        // The front window's middle, over the back one's bar or left edge, picks nothing.
        #expect(screen.frame(byEdgeAt: 400, 140) == nil)
        #expect(screen.frame(byEdgeAt: 305, 300) == nil)
    }

    @Test("a window's own sheet is a part of it; another app's window over it, or its app's beside, isn't")
    func sheet() {
        let window = ScreenWindow(id: 1, owner: 100, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        func picked(under front: ScreenWindow) -> CGWindowID? {
            ScreenWindows(windows: [front, window]).window(byEdgeAt: CGPoint(x: 105, y: 400))?.id
        }
        let inside = CGRect(x: 300, y: 140, width: 400, height: 300)
        #expect(picked(under: ScreenWindow(id: 2, owner: 100, frame: inside)) == 1)
        #expect(picked(under: ScreenWindow(id: 2, owner: 200, frame: inside)) == nil)
        #expect(picked(under: ScreenWindow(id: 2, owner: 100, frame: inside.offsetBy(dx: 300, dy: 0))) == nil)
        // Tiled windows can lie a point over each other.
        #expect(picked(under: ScreenWindow(id: 2, owner: 200, frame: CGRect(x: 899, y: 100, width: 800, height: 600))) == 1)
    }

    @Test("a window whose top is on the display above is picked by its sides only")
    func topOffScreen() {
        let window = CGRect(x: 100, y: -200, width: 800, height: 600)
        let screen = windows(window)
        #expect(screen.frame(byEdgeAt: 400, 5) == nil)
        #expect(screen.frame(byEdgeAt: 105, 5) == window)
    }
}
