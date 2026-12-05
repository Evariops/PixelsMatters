import Testing

@testable import Switch

@Suite("Preview schedule")
struct PreviewScheduleTests {
    /// A frame length exact in binary, so thresholds fall on known frames.
    private let frame = 1.0 / 64

    /// The non-empty steps over `frames` frames of `selected`, with the frame they came on.
    private func run(
        _ schedule: inout PreviewSchedule, _ frames: Int, selected: WindowID?
    ) -> [(Int, PreviewSchedule.Step)] {
        (1...frames)
            .compactMap { index in
                let step = schedule.advance(by: frame, selected: selected)
                return step == .none ? nil : (index, step)
            }
    }

    @Test("a quick switch shows and captures nothing")
    func quickSwitch() {
        var schedule = PreviewSchedule()
        #expect(run(&schedule, 6, selected: 3).isEmpty)
        #expect(!schedule.isShowing)
    }

    @Test("held, the selection is captured first, then shown, ready")
    func held() {
        var schedule = PreviewSchedule()
        let steps = run(&schedule, 30, selected: 3)
        #expect(steps.map(\.1) == [.capture(3), .show(3)])
        #expect(steps[0].0 == 7 && steps[1].0 == 10)  // 0.11 s, then 0.16 s
        #expect(schedule.isShowing)
    }

    @Test("once showing, a new selection shows at once and is captured after a rest")
    func moving() {
        var schedule = PreviewSchedule()
        _ = run(&schedule, 30, selected: 3)
        #expect(schedule.advance(by: frame, selected: 4) == .show(4))
        let steps = run(&schedule, 10, selected: 4)
        #expect(steps.map(\.1) == [.capture(4)])
        #expect(steps[0].0 == 3)  // rested 3 frames: 0.047 s
    }

    @Test("a held Tab running through windows shows each and captures none")
    func runThrough() {
        var schedule = PreviewSchedule()
        _ = run(&schedule, 30, selected: 1)
        for id: WindowID in 2...8 {
            #expect(schedule.advance(by: frame, selected: id) == .show(id))
            #expect(schedule.advance(by: frame, selected: id) == .none)
        }
        #expect(schedule.advance(by: frame, selected: nil) == .show(nil))
    }

    @Test("a reset waits again before showing")
    func reset() {
        var schedule = PreviewSchedule()
        _ = run(&schedule, 30, selected: 5)
        schedule.reset()
        #expect(!schedule.isShowing)
        #expect(run(&schedule, 6, selected: 5).isEmpty)
    }
}
