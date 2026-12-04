import CoreGraphics
import Testing
@testable import PixelsMatters

struct BrightnessKeyTests {
    @Test func decodesBrightnessKeysOnly() {
        #expect(BrightnessKeys.decode(data1: 2 << 16 | 0xA << 8)! == (up: true, isDown: true))
        #expect(BrightnessKeys.decode(data1: 3 << 16 | 0xA << 8 | 1)! == (up: false, isDown: true)) // auto-repeat
        #expect(BrightnessKeys.decode(data1: 3 << 16 | 0xB << 8)! == (up: false, isDown: false))
        #expect(BrightnessKeys.decode(data1: 0 << 16 | 0xA << 8) == nil) // volume up
    }

    @Test func stepsLikeMacOS() {
        #expect(BrightnessKeys.nextLevel(from: 0.5, up: true, fine: false, minimum: 0.3) == 0.5625)
        #expect(BrightnessKeys.nextLevel(from: 0.5, up: true, fine: true, minimum: 0.3) == 0.515625)
        #expect(BrightnessKeys.nextLevel(from: 0.32, up: false, fine: false, minimum: 0.3) == 0.3)
        #expect(BrightnessKeys.nextLevel(from: 0.98, up: true, fine: false, minimum: 0.3) == 1)
    }

    /// Below the minimum (set with the monitor's own buttons), a press down never brightens.
    @Test func neverBrightensOnAPressDown() {
        #expect(BrightnessKeys.nextLevel(from: 0.2, up: false, fine: false, minimum: 0.3) == 0.2)
        #expect(BrightnessKeys.nextLevel(from: 0.2, up: true, fine: false, minimum: 0.3) == 0.3)
        #expect(BrightnessKeys.nextLevel(from: 0.05, up: false, fine: false, minimum: 0) == 0)
    }
}

struct DDCLevelTests {
    @Test func staysWithinRange() {
        #expect(DDCPacket.level(49, of: 100) == 0.49)
        #expect(DDCPacket.level(120, of: 100) == 1)
        #expect(DDCPacket.level(0, of: 0) == 0)
    }
}
