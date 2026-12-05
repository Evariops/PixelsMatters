import Testing

@testable import Switch

@Suite("Window matching")
struct WindowMatchingTests {
    private let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    private let elsewhere = Rect(x: 400, y: 300, width: 800, height: 600)

    private func candidate(_ title: String?, _ frame: Rect?) -> WindowMatching.Candidate {
        WindowMatching.Candidate(title: title, frame: frame)
    }

    private func match(
        _ title: String, among candidates: [WindowMatching.Candidate], strict: Bool
    ) -> Int? {
        WindowMatching.index(title: title, frame: frame, among: candidates, strict: strict)
    }

    @Test("the window with the title at the place, among others")
    func titleAndPlace() {
        let candidates = [
            candidate("Other", elsewhere), candidate("Doc", frame), candidate("Doc", elsewhere),
        ]
        #expect(match("Doc", among: candidates, strict: true) == 1)
        #expect(match("Doc", among: candidates, strict: false) == 1)
    }

    @Test("within the tolerance, a frame read a moment later still matches")
    func tolerance() {
        let nudged = Rect(x: 101, y: 101, width: 800, height: 600)
        #expect(match("Doc", among: [candidate("Doc", nudged)], strict: true) == 0)
        let moved = Rect(x: 103, y: 100, width: 800, height: 600)
        #expect(match("Doc", among: [candidate("Doc", moved)], strict: true) == nil)
    }

    @Test("the only window of its app, under another title and elsewhere, is not it")
    func loneStranger() {
        // The window is on another Space; the app's only window here is another one.
        let candidates = [candidate("Something else", elsewhere)]
        #expect(match("Doc", among: candidates, strict: false) == nil)
        #expect(match("Doc", among: candidates, strict: true) == nil)
    }

    @Test("two alike, same title and same place: no telling them apart")
    func twins() {
        let candidates = [candidate("zsh", frame), candidate("zsh", frame)]
        #expect(match("zsh", among: candidates, strict: false) == nil)
    }

    @Test("a title changed since the enumeration: found by place, unless strict")
    func retitled() {
        let candidates = [candidate("Other", elsewhere), candidate("Doc — edited", frame)]
        #expect(match("Doc", among: candidates, strict: false) == 1)
        #expect(match("Doc", among: candidates, strict: true) == nil)
    }

    @Test("a window that moved: found by its title, unless strict")
    func moved() {
        let candidates = [candidate("Doc", elsewhere)]
        #expect(match("Doc", among: candidates, strict: false) == 0)
        #expect(match("Doc", among: candidates, strict: true) == nil)
    }

    @Test("the title elsewhere and another window at the place: refused")
    func disagreement() {
        let candidates = [candidate("Doc", elsewhere), candidate("Other", frame)]
        #expect(match("Doc", among: candidates, strict: false) == nil)
    }

    @Test("the window closed, another of its app where it was: refused when strict")
    func closedThenAnother() {
        // A second click on a close button: the first window is gone.
        let candidates = [candidate("Other", frame)]
        #expect(match("Doc", among: candidates, strict: true) == nil)
    }

    @Test("an untitled window goes by its place alone")
    func untitled() {
        #expect(match("", among: [candidate("Any", elsewhere), candidate(nil, frame)], strict: true) == 1)
        #expect(match("", among: [candidate("Any", elsewhere)], strict: false) == nil)
        #expect(match("", among: [candidate(nil, frame), candidate("B", frame)], strict: true) == nil)
    }

    @Test("a frame that can't be read places nothing")
    func unreadableFrame() {
        #expect(match("Doc", among: [candidate("Doc", nil)], strict: true) == nil)
        #expect(!WindowMatching.isAtPlace(nil, of: frame))
    }
}
