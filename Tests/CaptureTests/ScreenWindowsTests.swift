import CoreGraphics
import Foundation
import Testing

@testable import Capture

/// A row as `CGWindowListCopyWindowInfo` gives one, reduced to what the capture reads.
private func row(_ bounds: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
    [
        kCGWindowLayer as String: layer,
        kCGWindowAlpha as String: alpha,
        kCGWindowBounds as String: bounds.dictionaryRepresentation as NSDictionary,
    ]
}

@Suite("Screen windows")
struct ScreenWindowsTests {
    let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    @Test("ordinary windows are kept front to back; menus, panels, unseen windows and slivers are not")
    func rows() {
        let front = CGRect(x: 100, y: 100, width: 800, height: 600)
        let back = CGRect(x: 300, y: 200, width: 900, height: 700)
        let windows = ScreenWindows(rows: [
            row(CGRect(x: 0, y: 0, width: 1728, height: 37), layer: 24),
            row(front),
            row(CGRect(x: 50, y: 50, width: 400, height: 300), alpha: 0),
            row(CGRect(x: 10, y: 10, width: 30, height: 600)),
            row(back),
        ], display: display)
        #expect(windows.frames == [front, back])
    }

    @Test("frames are in the screen's points; windows on another display are left out")
    func otherDisplay() {
        // A second display to the right of the main one, a little lower.
        let right = CGRect(x: 1728, y: 200, width: 2560, height: 1440)
        let windows = ScreenWindows(rows: [
            row(CGRect(x: 1828, y: 300, width: 800, height: 600)),
            row(CGRect(x: 100, y: 100, width: 800, height: 600)),
        ], display: right)
        #expect(windows.frames == [CGRect(x: 100, y: 100, width: 800, height: 600)])
    }

    @Test("a point along any edge of a window picks it, the title bar wider; the middle, nothing")
    func edges() {
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        let windows = ScreenWindows(frames: [window])
        let title = ScreenWindows.titleBand, edge = ScreenWindows.edgeBand
        // The title bar.
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 100)) == window)
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 100 + title - 1)) == window)
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 100 + title)) == nil)
        // The left, right and bottom edges.
        #expect(windows.window(byEdgeAt: CGPoint(x: 100 + edge - 1, y: 400)) == window)
        #expect(windows.window(byEdgeAt: CGPoint(x: 100 + edge, y: 400)) == nil)
        #expect(windows.window(byEdgeAt: CGPoint(x: 900 - 1, y: 400)) == window)
        #expect(windows.window(byEdgeAt: CGPoint(x: 900 - edge, y: 400)) == nil)
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 700 - 1)) == window)
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 700 - edge)) == nil)
        // Outside.
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 99)) == nil)
        #expect(windows.window(byEdgeAt: CGPoint(x: 950, y: 110)) == nil)
    }

    @Test("the edges of a window behind count where they show, and only there")
    func covered() {
        let front = CGRect(x: 100, y: 100, width: 400, height: 400)
        let back = CGRect(x: 300, y: 50, width: 600, height: 400)
        let windows = ScreenWindows(frames: [front, back])
        // The back window's bar, beside the front one, and above it.
        #expect(windows.window(byEdgeAt: CGPoint(x: 700, y: 60)) == back)
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 60)) == back)
        // Its right edge, in plain view.
        #expect(windows.window(byEdgeAt: CGPoint(x: 895, y: 300)) == back)
        // Where the front window covers the back one's band: the front one's bar.
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 110)) == front)
        // The front window's middle, over the back one's bar or left edge, picks nothing.
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 140)) == nil)
        #expect(windows.window(byEdgeAt: CGPoint(x: 305, y: 300)) == nil)
    }

    @Test("a window whose top is on the display above is picked by its sides only")
    func topOffScreen() {
        let window = CGRect(x: 100, y: -200, width: 800, height: 600)
        let windows = ScreenWindows(frames: [window])
        #expect(windows.window(byEdgeAt: CGPoint(x: 400, y: 5)) == nil)
        #expect(windows.window(byEdgeAt: CGPoint(x: 105, y: 5)) == window)
    }
}
