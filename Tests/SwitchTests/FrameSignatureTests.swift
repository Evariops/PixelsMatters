import Testing

@testable import Switch

/// 640 × 640 frames: the signature reads rows 5, 15, 25… and sums stretches of 40 pixels.
@Suite("Frame signature")
struct FrameSignatureTests {
    private let gray = TestFrame()

    @Test("the display re-tinting a frame by up to the tolerance changes no row")
    func retint() {
        let before = gray.signature
        #expect(TestFrame(level: 130).signature.changedRows(since: before) == 0)
        #expect(TestFrame(level: 132).signature.changedRows(since: before) == 0)
        #expect(TestFrame(level: 133).signature.changedRows(since: before) == FrameSignature.rows)
    }

    @Test("a change counts the sampled rows it crosses: a caret one, a block three")
    func rows() {
        let before = gray.signature
        let caret = gray.painting(x: 100..<102, y: 10..<22, level: 255)
        #expect(caret.signature.changedRows(since: before) == 1)
        let block = gray.painting(x: 0..<40, y: 0..<30, level: 255)
        #expect(block.signature.changedRows(since: before) == 3)
    }

    @Test("a change between two sampled rows goes unseen")
    func between() {
        let line = gray.painting(x: 0..<640, y: 6..<15, level: 255)
        #expect(line.signature.changedRows(since: gray.signature) == 0)
    }

    @Test("signatures of two sizes don't compare")
    func sizes() {
        #expect(gray.signature.isComparable(to: TestFrame(level: 0).signature))
        #expect(!gray.signature.isComparable(to: TestFrame(width: 320).signature))
        #expect(!gray.signature.isComparable(to: TestFrame(height: 320).signature))
    }
}
