import Testing
@testable import PixelsMatters

/// A class, so that each test numbers its modes from 1: Swift Testing makes one instance per test.
final class ResolutionPlannerTests {
    // MARK: Real display

    @Test func lgUltraFine6KCoversRetinaToNative() throws {
        let modes = Fixtures.lgUltraFine6K
        let current = try #require(modes.first { $0.id == Fixtures.lgCurrentModeID })
        let plan = ResolutionPlanner.plan(modes: modes, current: current)

        #expect(plan.referenceWidth == 3072)
        #expect(plan.nativeWidth == 6144)
        #expect(plan.isNativeReported)

        let first = try #require(plan.steps.first)
        #expect(first.width == 3072 && first.height == 1728 && first.isHiDPI)
        #expect(plan.percent(of: first) == 100)

        // Retina up to the densest mode the GPU accepts (3840, 125 %), then 1x up to native (6144, 200 %).
        #expect(plan.steps.filter { $0.width <= 3840 }.allSatisfy { $0.isHiDPI })
        #expect(plan.steps.filter { $0.width > 3840 }.allSatisfy { !$0.isHiDPI })
        let last = try #require(plan.steps.last)
        #expect(last.width == 6144 && last.height == 3456 && !last.isHiDPI)
        #expect(plan.percent(of: last) == 200)

        // Evenly spaced: no notch that changes nothing visible.
        #expect(zip(plan.steps, plan.steps.dropFirst()).allSatisfy { $1.width - $0.width >= 15 })
        #expect(Set(plan.steps.map(\.width)).isSuperset(of: [3072, 3200, 3312, 3840]))

        // Linear in %: 4608 (150 %) sits halfway between 3072 (100 %) and 6144 (200 %),
        // and the end of the Retina range (125 %) a quarter of the way.
        let middle = try #require(plan.steps.firstIndex { $0.width == 4608 })
        #expect(plan.position(of: middle) == 0.5)
        #expect(plan.index(nearest: 0.5) == middle)
        let retinaEnd = try #require(plan.steps.firstIndex { $0.width == 3840 })
        #expect(plan.position(of: retinaEnd) == 0.25)

        let index = try #require(plan.currentIndex)
        #expect(plan.steps[index].width == 3312)
        #expect(plan.percent(of: plan.steps[index]) == 108)
        #expect(modes[plan.steps[index].modeIndex].id == Fixtures.lgCurrentModeID)
    }

    @Test func lgUltraFine6KPrefersCurrentRefreshRate() throws {
        let modes = Fixtures.lgUltraFine6K
        let current = try #require(modes.first { $0.id == Fixtures.lgCurrentModeID })
        let plan = ResolutionPlanner.plan(modes: modes, current: current)
        #expect(plan.steps.allSatisfy { modes[$0.modeIndex].refreshRate == 60 })
    }

    // MARK: Synthetic displays

    /// A 4K panel as macOS exposes it without any override: a handful of scaled modes.
    @Test func stock4KStartsAtRetinaAndEndsAtNative() {
        var modes: [ModeInfo] = []
        for (w, h) in [(1280, 720), (1600, 900), (1920, 1080), (2560, 1440), (3008, 1692), (3200, 1800), (3360, 1890)] {
            modes.append(mode(w, h, scale: 2, flags: w == 1920 ? 0x0200_0003 : 3))
        }
        for (w, h) in [(1280, 720), (1920, 1080), (2560, 1440)] {
            modes.append(mode(w, h, scale: 1))
        }
        modes.append(mode(3840, 2160, scale: 1, flags: 0x0200_0003))
        modes.append(mode(1024, 768, scale: 1)) // 4:3, never listed

        let plan = ResolutionPlanner.plan(modes: modes, current: modes[2])
        #expect(plan.referenceWidth == 1920)
        #expect(plan.steps.map(\.width) == [1920, 2560, 3008, 3200, 3360, 3840])
        #expect(plan.steps.dropLast().allSatisfy { $0.isHiDPI })
        #expect(plan.currentIndex == 0)
    }

    @Test func lowDensityDisplayUsesOneXModes() {
        let modes = [
            mode(1280, 720, scale: 1),
            mode(1600, 900, scale: 1),
            mode(1680, 1050, scale: 1), // 16:10
            mode(1920, 1080, scale: 1, flags: 0x0200_0003),
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: modes[3])
        #expect(plan.referenceWidth == 1920)
        #expect(plan.steps.map(\.width) == [1920])
        #expect(plan.currentIndex == 0)
    }

    @Test func currentModeOutsideRangeStillHasANotch() {
        var modes = [(1280, 720), (1920, 1080), (2560, 1440)].map { mode($0.0, $0.1, scale: 2) }
        modes.append(mode(3840, 2160, scale: 1, flags: 0x0200_0003))
        let plan = ResolutionPlanner.plan(modes: modes, current: modes[0])
        #expect(plan.steps.map(\.width) == [1280, 1920, 2560, 3840])
        #expect(plan.currentIndex == 0)
    }

    @Test func unusableModesAreIgnored() {
        var modes = [mode(1920, 1080, scale: 2), mode(2560, 1440, scale: 2)]
        modes[1].isUsable = false
        modes.append(mode(3840, 2160, scale: 1, flags: 0x0200_0003))
        let plan = ResolutionPlanner.plan(modes: modes, current: nil)
        #expect(plan.steps.map(\.width) == [1920, 3840])
        #expect(plan.currentIndex == nil)
    }

    @Test func retinaDisplayKeepsOneXModesOnlyBeyondTheRetinaRange() {
        let modes = [
            mode(1728, 1117, scale: 2, flags: 0x0200_0003),
            mode(1800, 1164, scale: 1), // within the Retina range: blurry duplicate, left out
            mode(2056, 1329, scale: 2),
            mode(2560, 1655, scale: 1), // beyond it: kept
            mode(3456, 2234, scale: 1, flags: 0x0200_0003), // native
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: modes[4])
        #expect(plan.steps.map(\.width) == [1728, 2056, 2560, 3456])
        #expect(plan.steps.map(\.isHiDPI) == [true, true, false, false])
        #expect(plan.currentIndex == 3)
    }

    /// Stock 4K modes are unevenly spaced: positions follow the widths, not the notch count.
    @Test func positionsAreLinearInPercent() {
        var modes = [1920, 2560, 3008, 3200, 3360].map { mode($0, $0 * 9 / 16, scale: 2) }
        modes.append(mode(3840, 2160, scale: 1, flags: 0x0200_0003))
        let plan = ResolutionPlanner.plan(modes: modes, current: nil)
        #expect(plan.steps.map(\.width) == [1920, 2560, 3008, 3200, 3360, 3840])
        #expect(plan.position(of: 0) == 0)
        #expect(abs(plan.position(of: 1) - 1.0 / 3.0) < 1e-9) // 2560 is a third of the way from 1920 to 3840
        #expect(plan.position(of: 5) == 1)
        #expect(plan.index(nearest: 0.30) == 1)
        #expect(plan.index(nearest: 0.95) == 5)
    }

    @Test func nearDuplicatesPreferApplePresetsThenTheCurrentMode() {
        var modes = [3072, 3192, 3200, 3216].map { mode($0, $0 * 9 / 16, scale: 2) }
        modes.append(mode(6144, 3456, scale: 1, flags: 0x0200_0003))
        #expect(ResolutionPlanner.plan(modes: modes, current: nil).steps.map(\.width) == [3072, 3200, 3216, 6144])
        #expect(ResolutionPlanner.plan(modes: modes, current: modes[1]).steps.map(\.width) == [3072, 3192, 3216, 6144])
    }

    @Test func nothingBelowOneHundredPercent() throws {
        let modes = Fixtures.lgUltraFine6K
        let plan = ResolutionPlanner.plan(modes: modes, current: modes.first { $0.id == Fixtures.lgCurrentModeID })
        #expect(plan.steps.allSatisfy { plan.percent(of: $0) >= 100 })
    }

    /// Built-in panel with BetterDisplay's overrides: the last Retina mode and the first 1x mode are 1 pt apart.
    @Test func retinaWinsOverAOneXTwinOnePointAway() {
        let modes = [
            mode(1728, 1117, scale: 2, flags: 0x0200_0003),
            mode(2557, 1653, scale: 2),
            mode(2558, 1654, scale: 1),
            mode(3456, 2234, scale: 1, flags: 0x0200_0003),
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: modes[0])
        #expect(plan.steps.map(\.width) == [1728, 2557, 3456])
        #expect(plan.steps[1].isHiDPI)
    }

    /// Overrides also declare twice the panel: when the GPU takes it, a Retina mode exists at the native size.
    @Test func nativeIsOneXEvenWithARetinaTwin() throws {
        let modes = [
            mode(1920, 1080, scale: 2),
            mode(2880, 1620, scale: 2),
            mode(3840, 2160, scale: 2), // 7680-pixel backing store
            mode(3840, 2160, scale: 1, flags: 0x0200_0003),
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: nil)
        let last = try #require(plan.steps.last)
        #expect(last.width == 3840 && !last.isHiDPI)
        #expect(plan.sharpness(of: last) == .sharp)
    }

    /// A Retina mode a few points below native must not take the native notch.
    @Test func nativeSurvivesARetinaModeJustBelowIt() {
        let modes = [
            mode(1920, 1080, scale: 2),
            mode(3836, 2158, scale: 2),
            mode(3840, 2160, scale: 1, flags: 0x0200_0003),
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: nil)
        #expect(plan.steps.map(\.width) == [1920, 3840])
        #expect(plan.steps.last?.isHiDPI == false)
    }

    /// Without a native flag, scaled Retina modes have backing stores larger than the panel (3600 here).
    @Test func nativeFallsBackToTheLargestOneXMode() {
        let modes = [
            mode(1512, 982, scale: 2),
            mode(1800, 1169, scale: 2),
            mode(3024, 1964, scale: 1),
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: nil)
        #expect(plan.nativeWidth == 3024)
        #expect(plan.referenceWidth == 1512)
        #expect(!plan.isNativeReported)
    }

    /// The current refresh rate is matched exactly: 60 Hz does not land on 59.94.
    @Test func keepsTheExactCurrentRefreshRate() throws {
        let modes = [
            mode(1920, 1080, scale: 2, refresh: 59.94),
            mode(1920, 1080, scale: 2, refresh: 60),
            mode(3840, 2160, scale: 1, refresh: 59.94, flags: 0x0200_0003),
            mode(3840, 2160, scale: 1, refresh: 60, flags: 0x0200_0003),
        ]
        let plan = ResolutionPlanner.plan(modes: modes, current: modes[1])
        #expect(plan.steps.allSatisfy { modes[$0.modeIndex].refreshRate == 60 })
    }

    @Test func noModesGiveAnEmptyPlan() {
        #expect(ResolutionPlanner.plan(modes: [], current: nil) == .empty)
    }

    /// A monitor that drops to 60 Hz for its dense modes: the notches keep aiming for the rate the user had.
    @Test func goesBackToTheRateTheUserHad() throws {
        let modes = [
            mode(2560, 1440, scale: 2, refresh: 120, flags: 0x0200_0003),
            mode(2560, 1440, scale: 2, refresh: 60, flags: 0x0200_0003),
            mode(3008, 1692, scale: 2, refresh: 60),
            mode(5120, 2880, scale: 1, refresh: 60, flags: 0x0200_0003),
        ]
        // At 3008 × 1692, which only runs at 60 Hz, after coming from 2560 × 1440 at 120 Hz.
        let plan = ResolutionPlanner.plan(modes: modes, current: modes[2], preferredRefresh: 120)
        let back = try #require(plan.steps.first { $0.width == 2560 })
        #expect(modes[back.modeIndex].refreshRate == 120)
        // Without a preference, the current rate wins, as before.
        let sticky = ResolutionPlanner.plan(modes: modes, current: modes[2])
        #expect(try modes[#require(sticky.steps.first { $0.width == 2560 }).modeIndex].refreshRate == 60)
    }

    private var lastID: Int32 = 0

    private func mode(_ width: Int, _ height: Int, scale: Int, refresh: Double = 60, flags: UInt32 = 3) -> ModeInfo {
        lastID += 1
        return ModeInfo(
            id: lastID, width: width, height: height, pixelWidth: width * scale, pixelHeight: height * scale,
            refreshRate: refresh, ioFlags: flags, isUsable: true
        )
    }
}
