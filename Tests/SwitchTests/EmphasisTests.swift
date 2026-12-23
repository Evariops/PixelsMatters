import Testing

@testable import Switch

@Suite("Emphasis")
struct EmphasisTests {
    @Test("snapping puts the selection at full emphasis and the rest at rest")
    func snap() {
        var emphasis = Emphasis()
        emphasis.snap(to: 3)
        #expect(emphasis.value(for: 3) == 1)
        #expect(emphasis.value(for: 4) == 0)
    }

    @Test("a new selection grows smoothly while the old one settles, then everything stops")
    func glide() {
        var emphasis = Emphasis()
        emphasis.snap(to: 1)
        var moving = emphasis.advance(by: 1.0 / 120, toward: 2)
        #expect(moving)
        #expect(emphasis.value(for: 2) > 0 && emphasis.value(for: 2) < 0.2)
        #expect(emphasis.value(for: 1) < 1 && emphasis.value(for: 1) > 0.8)
        for _ in 0..<120 { moving = emphasis.advance(by: 1.0 / 120, toward: 2) }
        #expect(!moving)
        #expect(emphasis.value(for: 2) == 1)
        #expect(emphasis.value(for: 1) == 0)
    }

    @Test("with less motion asked for, a new selection is there at once")
    func noGlide() {
        var emphasis = Emphasis()
        emphasis.snap(to: 1)
        let moved = emphasis.advance(by: .infinity, toward: 2)
        #expect(moved)
        #expect(emphasis.value(for: 2) == 1)
        #expect(emphasis.value(for: 1) == 0)
        let movedAgain = emphasis.advance(by: .infinity, toward: 2)
        #expect(!movedAgain)
    }

    @Test("the motion does not depend on the frame rate")
    func frameRateIndependent() {
        var fast = Emphasis()
        var slow = Emphasis()
        for _ in 0..<12 { _ = fast.advance(by: 1.0 / 120, toward: 5) }
        for _ in 0..<6 { _ = slow.advance(by: 1.0 / 60, toward: 5) }
        #expect(abs(fast.value(for: 5) - slow.value(for: 5)) < 0.001)
    }
}
