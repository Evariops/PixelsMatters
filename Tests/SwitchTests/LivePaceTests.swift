import Testing

@testable import Switch

@Suite("Live pace")
struct LivePaceTests {
    @Test("a new stream probes, then a still window settles to 2 frames a second")
    func settles() {
        var pace = LivePace()
        #expect(pace.rate == .probe)
        #expect(pace.frame(changed: false, at: 0) == nil)
        #expect(pace.frame(changed: false, at: 0.1) == nil)
        #expect(pace.frame(changed: false, at: 0.2) == nil)
        #expect(pace.frame(changed: false, at: 0.3) == .idle)
        #expect(pace.frame(changed: false, at: 0.8) == nil)
        #expect(pace.rate == .idle)
    }

    @Test("a window that moves goes to 30 at once, from probing or from idle")
    func moves() {
        var pace = LivePace()
        _ = pace.frame(changed: false, at: 0)
        #expect(pace.frame(changed: true, at: 0.1) == .active)
        #expect(pace.frame(changed: true, at: 0.12) == nil)

        var still = LivePace()
        _ = still.frame(changed: false, at: 0)
        _ = still.frame(changed: false, at: 0.3)
        #expect(still.frame(changed: true, at: 0.8) == .active)
    }

    @Test("a video repeating frames stays at 30; one that stops settles after 0.25 s")
    func video() {
        var pace = LivePace()
        _ = pace.frame(changed: false, at: 0)
        _ = pace.frame(changed: true, at: 0.1)
        // 24 fps captured at 30: a picture repeated once every 5 frames.
        var now = 0.1
        for index in 1...60 {
            now += 1.0 / 30
            #expect(pace.frame(changed: index % 5 != 0, at: now) == nil)
        }
        #expect(pace.frame(changed: false, at: now + 0.1) == nil)
        #expect(pace.frame(changed: false, at: now + 0.26) == .idle)
    }

    // MARK: Frames

    private let gray = TestFrame()
    /// A small change, the title bar's: one sampled row.
    private var badge: TestFrame { gray.painting(x: 0..<60, y: 10..<20, level: 200) }

    @Test("a still window shows its first frame, then nothing a caret or a re-tint changes")
    func still() {
        var pace = LivePace()
        #expect(pace.frame(gray.signature, at: 0) == (true, nil))
        #expect(pace.frame(badge.signature, at: 0.125) == (false, nil))
        #expect(pace.frame(badge.signature, at: 0.25) == (false, .idle))
        let caret = badge.painting(x: 100..<102, y: 30..<42, level: 255)
        #expect(pace.frame(caret.signature, at: 0.75) == (false, nil))
        #expect(pace.frame(badge.signature, at: 2) == (false, nil))
        // The display re-tinting it by 2 levels.
        let retinted = TestFrame(level: 130).painting(x: 0..<60, y: 10..<20, level: 202)
        #expect(pace.frame(retinted.signature, at: 2.5) == (false, nil))
        #expect(!pace.isLive)
    }

    @Test("a window that moves goes live, then shows what changes, and at least once a second")
    func live() {
        var pace = LivePace()
        _ = pace.frame(gray.signature, at: 0)
        let black = TestFrame(level: 0)
        #expect(pace.frame(black.signature, at: 0.125) == (true, .active))
        #expect(pace.isLive)
        #expect(pace.frame(black.signature, at: 0.25) == (false, nil))
        #expect(pace.frame(black.signature, at: 0.5) == (false, .idle))
        #expect(pace.frame(black.signature, at: 1.125) == (true, nil))
        let caret = black.painting(x: 100..<102, y: 10..<22, level: 255)
        #expect(pace.frame(caret.signature, at: 1.25) == (true, nil))
    }

    @Test("once live, every change shows and keeps the pace, however small: a calm video doesn't judder")
    func calm() {
        var pace = LivePace()
        _ = pace.frame(gray.signature, at: 0)
        _ = pace.frame(TestFrame(level: 0).signature, at: 1.0 / 32)
        // One level a frame, under the tolerance of 4, for longer than `settle`.
        let steps = (1...12).map { step in
            pace.frame(TestFrame(level: UInt8(step)).signature, at: Double(1 + step) / 32)
        }
        #expect(steps.allSatisfy { $0.show })
        #expect(pace.rate == .active)
        #expect(pace.frame(TestFrame(level: 12).signature, at: 14.0 / 32) == (false, nil))
    }

    @Test("a frame of a new size shows if the window is live, and leaves the pace as it was")
    func resize() {
        var live = LivePace()
        _ = live.frame(gray.signature, at: 0)
        _ = live.frame(TestFrame(level: 0).signature, at: 0.125)
        #expect(live.rate == .active)
        let large = TestFrame(width: 1280, height: 1280, level: 0)
        #expect(live.frame(large.signature, at: 0.15625) == (true, nil))
        #expect(live.rate == .active)
        // Compared at its new size from then on: the same frame again is unchanged.
        #expect(live.frame(large.signature, at: 0.1875) == (false, nil))

        var still = LivePace()
        _ = still.frame(gray.signature, at: 0)
        #expect(still.frame(TestFrame(width: 1280, height: 1280).signature, at: 0.125) == (false, nil))
    }
}
