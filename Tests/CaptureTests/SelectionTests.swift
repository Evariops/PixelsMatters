import CoreGraphics
import Testing

@testable import Capture

@Suite("Selection")
struct SelectionTests {
    let screen = CGSize(width: 1728, height: 1117)

    @Test("a drag snaps outward to whole pixels on a Retina screen")
    func retinaSnapping() throws {
        let selection = try #require(
            Selection(from: CGPoint(x: 10.3, y: 20.8), to: CGPoint(x: 110.1, y: 70.2), in: screen, scale: 2))
        // 20.6 → 20 px, 41.6 → 41 px, 220.2 → 221 px, 140.4 → 141 px.
        #expect(selection.rect == CGRect(x: 10, y: 20.5, width: 100.5, height: 50))
        #expect(selection.pixelWidth == 201)
        #expect(selection.pixelHeight == 100)
    }

    @Test("on a 1x screen, edges land on whole points")
    func standardSnapping() throws {
        let selection = try #require(
            Selection(from: CGPoint(x: 10.5, y: 10.5), to: CGPoint(x: 20.5, y: 30.5), in: screen, scale: 1))
        #expect(selection.rect == CGRect(x: 10, y: 10, width: 11, height: 21))
        #expect(selection.pixelWidth == 11)
    }

    @Test("a drag up and to the left gives the same area as down and to the right")
    func direction() {
        let a = Selection(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 40, y: 10), in: screen, scale: 2)
        let b = Selection(from: CGPoint(x: 40, y: 10), to: CGPoint(x: 100, y: 100), in: screen, scale: 2)
        #expect(a != nil)
        #expect(a == b)
    }

    @Test("the area stays inside the screen")
    func clamped() throws {
        let selection = try #require(
            Selection(from: CGPoint(x: -20, y: -5), to: CGPoint(x: 2000, y: 1200), in: screen, scale: 2))
        #expect(selection.rect == CGRect(origin: .zero, size: screen))
        #expect(selection.pixelWidth == 3456)
        #expect(selection.pixelHeight == 2234)
    }

    @Test("an area narrower than a pixel selects nothing")
    func empty() {
        #expect(Selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10, y: 50), in: screen, scale: 2) == nil)
        #expect(Selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10.2, y: 10.2), in: screen, scale: 2) != nil)
        #expect(Selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50), in: screen, scale: 0) == nil)
    }

    @Test("a selection tiny both ways is a slip; a thin strip is not")
    func slip() throws {
        let tiny = try #require(Selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 15, y: 14), in: screen, scale: 2))
        #expect(tiny.isSlip)
        let strip = try #require(Selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 300, y: 14), in: screen, scale: 2))
        #expect(!strip.isSlip)
    }

    @Test("a press becomes a drag past the threshold, either way")
    func dragThreshold() {
        let start = CGPoint(x: 100, y: 100)
        #expect(!Selection.isDrag(from: start, to: CGPoint(x: 102, y: 98)))
        #expect(Selection.isDrag(from: start, to: CGPoint(x: 103, y: 100)))
        #expect(Selection.isDrag(from: start, to: CGPoint(x: 100, y: 96)))
    }
}
