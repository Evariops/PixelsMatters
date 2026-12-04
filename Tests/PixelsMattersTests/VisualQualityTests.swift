import CoreGraphics
import Testing
@testable import PixelsMatters

struct DDCLevelTests {
    @Test func staysWithinRange() {
        #expect(DDCPacket.level(49, of: 100) == 0.49)
        #expect(DDCPacket.level(120, of: 100) == 1)
        #expect(DDCPacket.level(0, of: 0) == 0)
    }
}
