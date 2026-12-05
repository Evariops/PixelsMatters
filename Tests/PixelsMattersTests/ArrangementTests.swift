import CoreGraphics
import Testing
@testable import PixelsMatters

struct ArrangementTests {
    private let builtIn: CGDirectDisplayID = 1
    private let lg: CGDirectDisplayID = 2
    private let laptop = CGRect(x: 0, y: 0, width: 2385, height: 1541)

    /// Applies resizes one after the other, as the slider does.
    private func resize(_ start: [CGDirectDisplayID: CGRect], _ display: CGDirectDisplayID, to sizes: [CGSize]) -> [CGDirectDisplayID: CGRect] {
        var bounds = start
        for size in sizes {
            let origins = Arrangement.origins(after: display, takes: size, in: bounds, main: builtIn)
            bounds[display]!.size = size
            for (id, origin) in origins { bounds[id]!.origin = origin }
        }
        return bounds
    }

    private func contact(_ a: CGRect, _ b: CGRect) -> Double {
        min(a.maxY, b.maxY) - max(a.minY, b.minY)
    }

    @Test func aResizedDisplayKeepsItsEdgeAndItsCenter() throws {
        let start = [builtIn: laptop, lg: CGRect(x: 2385, y: -300, width: 3840, height: 2160)]
        let after = resize(start, lg, to: [CGSize(width: 3984, height: 2241)])
        let frame = try #require(after[lg])
        #expect(frame.minX == 2385)
        #expect(abs(frame.midY - start[lg]!.midY) <= 1)
    }

    /// The bug: back and forth on the slider, the shared edge used to shrink to 81 points.
    @Test func resizingBackAndForthLandsWhereItStarted() {
        let start = [builtIn: laptop, lg: CGRect(x: 2385, y: -300, width: 3840, height: 2160)]
        let sizes = [(3072, 1728), (3984, 2241), (3312, 1863), (4608, 2592), (3840, 2160)].map { CGSize(width: $0.0, height: $0.1) }
        var bounds = start
        for size in sizes {
            bounds = resize(bounds, lg, to: [size])
            #expect(contact(bounds[lg]!, laptop) >= 1541 * Arrangement.minimumContact - 1)
        }
        // Origins are whole points: a center on a half point rounds, a point at most per odd change in height.
        #expect(bounds[lg]?.minX == start[lg]?.minX)
        #expect(abs(bounds[lg]!.minY - start[lg]!.minY) <= 2)
    }

    /// The arrangement the bug left: 81 points of contact. The next resize gives back a quarter of the edge.
    @Test func aThinContactGrowsBackOnTheNextResize() throws {
        let start = [builtIn: laptop, lg: CGRect(x: 2385, y: -2160, width: 3984, height: 2241)]
        #expect(contact(start[lg]!, laptop) == 81)
        let after = resize(start, lg, to: [CGSize(width: 3840, height: 2160)])
        let frame = try #require(after[lg])
        #expect(frame.minX == 2385)
        #expect(contact(frame, laptop) >= 385)
    }

    @Test func theNeighborsOfAResizedMainDisplayFollowIt() throws {
        let start = [builtIn: laptop, lg: CGRect(x: 2385, y: -300, width: 3840, height: 2160)]
        let after = resize(start, builtIn, to: [CGSize(width: 1728, height: 1117)])
        let frame = try #require(after[lg])
        #expect(frame.minX == 1728)
        // Its center moves with the main display's: half the change in height.
        #expect(abs(frame.midY - (start[lg]!.midY + (1117 - 1541) / 2.0)) <= 1)
        #expect(after[builtIn]!.origin == .zero)
    }

    @Test func aDisplayOnTheLeftKeepsItsRightEdge() throws {
        let start = [builtIn: laptop, lg: CGRect(x: -3840, y: -300, width: 3840, height: 2160)]
        let frame = try #require(resize(start, lg, to: [CGSize(width: 3072, height: 1728)])[lg])
        #expect(frame.maxX == 0)
    }

    @Test func aDisplayAboveKeepsItsBottomEdge() throws {
        let start = [builtIn: laptop, lg: CGRect(x: -700, y: -2160, width: 3840, height: 2160)]
        let frame = try #require(resize(start, lg, to: [CGSize(width: 4608, height: 2592)])[lg])
        #expect(frame.maxY == 0)
        #expect(abs(frame.midX - start[lg]!.midX) <= 1)
    }

    /// The reported bug: the LG above the laptop, centered, taken to 3984 × 2241. With its top-left corner kept, it
    /// overlapped the laptop by 81 points and macOS pushed it to the right. Its bottom edge now stays on the laptop.
    @Test func aDisplayAboveThatGrowsStaysAbove() throws {
        let start = [builtIn: laptop, lg: CGRect(x: -728, y: -2160, width: 3840, height: 2160)]
        let frame = try #require(resize(start, lg, to: [CGSize(width: 3984, height: 2241)])[lg])
        #expect(frame.maxY == 0)
        #expect(!frame.intersects(laptop))
        #expect(abs(frame.midX - start[lg]!.midX) <= 1)
        // And back.
        let back = try #require(resize([builtIn: laptop, lg: frame], lg, to: [CGSize(width: 3840, height: 2160)])[lg])
        #expect(abs(back.minX - -728) <= 1)
        #expect(back.minY == -2160)
    }

    @Test func aRefreshRateChangeMovesNothing() {
        let start = [builtIn: laptop, lg: CGRect(x: 2385, y: -300, width: 3840, height: 2160)]
        #expect(Arrangement.origins(after: lg, takes: CGSize(width: 3840, height: 2160), in: start, main: builtIn).isEmpty)
    }

    @Test func tellsTheSides() {
        #expect(Arrangement.side(of: CGRect(x: 2385, y: 0, width: 10, height: 10), against: laptop) == .right)
        #expect(Arrangement.side(of: CGRect(x: -10, y: 0, width: 10, height: 10), against: laptop) == .left)
        #expect(Arrangement.side(of: CGRect(x: 0, y: -10, width: 10, height: 10), against: laptop) == .above)
        #expect(Arrangement.side(of: CGRect(x: 0, y: 1541, width: 10, height: 10), against: laptop) == .below)
        // Corner to corner: no shared edge.
        #expect(Arrangement.side(of: CGRect(x: 2385, y: -10, width: 10, height: 10), against: laptop) == nil)
    }
}
