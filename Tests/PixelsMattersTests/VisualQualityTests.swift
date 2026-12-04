import CoreGraphics
import Testing
@testable import PixelsMatters

struct SharpnessTests {
    @Test func classifiesHowEachStepRendersOnTheLG() throws {
        let modes = Fixtures.lgUltraFine6K
        let plan = ResolutionPlanner.plan(modes: modes, current: modes.first { $0.id == Fixtures.lgCurrentModeID })
        func sharpness(_ width: Int) throws -> Sharpness {
            plan.sharpness(of: try #require(plan.steps.first { $0.width == width }))
        }
        #expect(try sharpness(3072) == .sharp)     // 100 %: 6144 backing pixels on a 6144 panel
        #expect(try sharpness(3312) == .softened)  // rendered at 6624, scaled down
        #expect(try sharpness(3888) == .blurry)    // 1x, scaled up
        #expect(try sharpness(6144) == .sharp)     // native 1x
        #expect(plan.sharpPositions == [0, 1])
    }
}

struct RefreshRateTests {
    private func mode(_ width: Int, _ refresh: Double, id: Int32) -> ModeInfo {
        ModeInfo(id: id, width: width, height: width * 2234 / 3456, pixelWidth: width * 2, pixelHeight: width * 2234 / 3456 * 2,
                 refreshRate: refresh, ioFlags: 3, isUsable: true)
    }

    @Test func listsTheRatesOfTheCurrentSize() {
        let modes = [mode(2350, 120, id: 1), mode(2350, 60, id: 2), mode(2350, 50, id: 3), mode(2350, 47.952, id: 4), mode(1728, 60, id: 5)]
        #expect(RefreshRates.available(in: modes, for: modes[0]) == [120, 60, 50, 47.95])
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 60) == 1)
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 30) == nil)
    }

    @Test func keepsNTSCRatesApart() {
        let modes = [mode(2350, 59.94, id: 1), mode(2350, 60, id: 2), mode(2350, 119.88, id: 3), mode(2350, 120, id: 4)]
        #expect(RefreshRates.available(in: modes, for: modes[0]) == [120, 119.88, 60, 59.94])
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 60) == 1)
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 59.94) == 0)
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 120) == 3)
    }

    @Test func labels() {
        #expect(RefreshRates.label(60) == "60 Hz")
        #expect(RefreshRates.label(59.94) == "59.94 Hz")
    }
}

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
