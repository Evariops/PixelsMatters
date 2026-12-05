import Testing

@testable import Switch

@Suite("Focus history")
struct FocusHistoryTests {
    @Test("an empty history keeps the incoming z-order")
    func empty() {
        #expect(FocusHistory().ordered([window(3), window(1), window(2)]).map(\.id) == [3, 1, 2])
    }

    @Test("focused windows lead, most recent first; the others keep their order after")
    func ordering() {
        var history = FocusHistory()
        history.note(2)
        history.note(4)
        let ordered = history.ordered([window(5), window(1), window(2), window(3), window(4)])
        #expect(ordered.map(\.id) == [4, 2, 5, 1, 3])
    }

    @Test("seeding from the z-order makes the front window the most recent")
    func seed() {
        var history = FocusHistory()
        history.seed(frontToBack: [3, 1, 2])
        #expect(history.ordered([window(1), window(2), window(3)]).map(\.id) == [3, 1, 2])
    }

    @Test("forgetting a window drops it from the order")
    func forget() {
        var history = FocusHistory()
        history.note(1)
        history.note(2)
        history.forget(2)
        #expect(!history.contains(2))
        #expect(history.ordered([window(2), window(1)]).map(\.id) == [1, 2])
    }

    @Test("pruning forgets dead windows, so a recycled id ranks as never focused")
    func prune() {
        var history = FocusHistory()
        history.note(9)
        history.note(1)
        history.prune(keeping: [1, 2])
        #expect(!history.contains(9))
        #expect(history.ordered([window(9), window(2), window(1)]).map(\.id) == [1, 9, 2])
    }
}
