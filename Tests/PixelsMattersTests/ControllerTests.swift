import CoreGraphics
import Foundation
import Testing
@testable import PixelsMatters

struct BrightnessControlTests {
    @Test func fallsBackToGammaOnlyWhereItDoesNoHarm() {
        #expect(BrightnessControl.fallback(isBuiltin: false, hasPresets: false, canDim: true) == .software)
        // A reference preset locks the brightness: its calibrated curve stays as it is.
        #expect(BrightnessControl.fallback(isBuiltin: true, hasPresets: true, canDim: true) == .unavailable)
        #expect(BrightnessControl.fallback(isBuiltin: false, hasPresets: true, canDim: true) == .unavailable)
        // Sidecar, AirPlay: no gamma table.
        #expect(BrightnessControl.fallback(isBuiltin: false, hasPresets: false, canDim: false) == .unavailable)
    }

    @Test func aNullMessageNeverDowngradesAMonitor() {
        let reporting = BrightnessControl.ddc(maximum: 100, reportsLevel: true)
        #expect(BrightnessControl.afterProbe(.noData, current: reporting, learnedMaximum: nil) == nil)
        #expect(BrightnessControl.afterProbe(.noData, current: .software, learnedMaximum: nil) == .ddc(maximum: 100, reportsLevel: false))
        #expect(BrightnessControl.afterProbe(.noData, current: .software, learnedMaximum: 50) == .ddc(maximum: 50, reportsLevel: false))
        #expect(BrightnessControl.afterProbe(.value(current: 3, maximum: 10), current: .software, learnedMaximum: nil)
            == .ddc(maximum: 10, reportsLevel: true))
        #expect(BrightnessControl.afterProbe(.unsupported, current: .software, learnedMaximum: nil) == nil)
        #expect(BrightnessControl.afterProbe(.noResponse, current: reporting, learnedMaximum: nil) == nil)
    }
}

@MainActor
final class BrightnessControllerTests {
    private let defaults = MemoryStore()

    private func controller(
        _ hardware: FakeBrightnessHardware, channel: FakeDDC?, isBuiltin: Bool = false, hasPresets: Bool = false
    ) -> BrightnessController {
        let controller = BrightnessController(
            isBuiltin: isBuiltin, hardware: hardware, channel: channel,
            memory: BrightnessMemory(defaults: defaults, identity: "7789.30689.1"), onChannelFailure: {}
        )
        controller.hasPresets = hasPresets
        return controller
    }

    /// The LG answers a read once in a while: a launch that classified it as reporting must still leave the
    /// next, write-only one the level the user set.
    @Test func theLastLevelOutlivesTheClassification() async {
        let first = controller(FakeBrightnessHardware(), channel: FakeDDC(entryID: 1, answers: [.value(current: 40, maximum: 100)]))
        first.update()
        await first.settle()
        #expect(first.control == .ddc(maximum: 100, reportsLevel: true))
        #expect(first.level == 0.4)
        first.set(0.7)

        let next = controller(FakeBrightnessHardware(), channel: FakeDDC(entryID: 2, answers: [.noData]))
        next.update()
        await next.settle()
        #expect(next.control == .ddc(maximum: 100, reportsLevel: false))
        #expect(next.level == 0.7)
        #expect(next.isKnown)
    }

    @Test func aWriteOnlyMonitorNeverSetIsAGuess() async {
        let brightness = controller(FakeBrightnessHardware(), channel: FakeDDC(entryID: 1, answers: [.noData]))
        brightness.update()
        await brightness.settle()
        #expect(brightness.control == .ddc(maximum: 100, reportsLevel: false))
        #expect(!brightness.isKnown)
    }

    @Test func aReportingMonitorStaysSoOnANewService() async {
        let brightness = controller(FakeBrightnessHardware(), channel: FakeDDC(entryID: 1, answers: [.value(current: 50, maximum: 100)]))
        brightness.update()
        await brightness.settle()
        brightness.attach(FakeDDC(entryID: 2, answers: [.noData]))
        await brightness.settle()
        #expect(brightness.control == .ddc(maximum: 100, reportsLevel: true))
        #expect(brightness.level == 0.5)
    }

    @Test func aMonitorWithoutTheFeatureIsAskedOnce() async {
        let ddc = FakeDDC(entryID: 1, answers: [.unsupported])
        let brightness = controller(FakeBrightnessHardware(), channel: ddc)
        brightness.update()
        await brightness.settle()
        brightness.update()
        await brightness.settle()
        #expect(brightness.control == .software)
        #expect(ddc.readCount == 1)
    }

    @Test func gammaGoesBackWhenDDCTakesOver() async {
        let hardware = FakeBrightnessHardware()
        let brightness = controller(hardware, channel: FakeDDC(entryID: 1, answers: [.noResponse]))
        brightness.update()
        await brightness.settle()
        #expect(brightness.control == .software)
        brightness.set(0.5)

        brightness.attach(FakeDDC(entryID: 2, answers: [.value(current: 80, maximum: 100)]))
        await brightness.settle()
        #expect(hardware.dimmedLevels == [0.5, 1])
        #expect(brightness.control == .ddc(maximum: 100, reportsLevel: true))
        #expect(brightness.level == 0.8)
    }

    @Test func aLockedReferencePresetIsNotDimmed() async {
        let hardware = FakeBrightnessHardware(displayServices: 0.6)
        let brightness = controller(hardware, channel: nil, isBuiltin: true, hasPresets: true)
        brightness.update()
        #expect(brightness.control == .displayServices)

        // A reference preset: DisplayServices lets go.
        hardware.displayServices = nil
        brightness.update()
        #expect(brightness.control == .unavailable)
        brightness.set(0.4)
        #expect(hardware.dimmedLevels.isEmpty)
    }

    @Test func theMaximumAMonitorReportedScalesItsWrites() async {
        let first = controller(FakeBrightnessHardware(), channel: FakeDDC(entryID: 1, answers: [.value(current: 30, maximum: 50)]))
        first.update()
        await first.settle()

        let ddc = FakeDDC(entryID: 2, answers: [.noData])
        let next = controller(FakeBrightnessHardware(), channel: ddc)
        next.update()
        await next.settle()
        #expect(next.control == .ddc(maximum: 50, reportsLevel: false))
        next.set(1)
        #expect(ddc.written == [50])
    }
}

@MainActor
final class LinkModeControllerTests {
    private let defaults = MemoryStore()
    private let rgb10 = ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 0)
    private let rgb8 = ColorMode(bitDepth: 8, range: 1, eotf: 0, encoding: 0)
    private let ycc444Limited = ColorMode(bitDepth: 8, range: 0, eotf: 0, encoding: 1)
    private let clock = ManualClock()

    private func make(_ hardware: FakeLinkHardware, inheriting pending: PendingColorChange? = nil) -> LinkModeController {
        let link = LinkModeController(hardware: hardware, defaults: defaults, identity: "7789.30689.1", clock: clock, inheriting: pending)
        link.read()
        return link
    }

    /// One second at a time, letting the countdown reach its next sleep before the clock moves.
    private func tick(_ seconds: Int) async {
        for _ in 0..<seconds {
            await settle()
            clock.advance(by: .seconds(1))
            await settle()
        }
    }

    /// rgb10 kept on this offer, then the display back on ycc444, as macOS leaves it after a reconnection.
    private func keptRGB10() -> FakeLinkHardware {
        let hardware = FakeLinkHardware(modes: [rgb10, rgb8, ycc444Limited], current: 2)
        let link = make(hardware)
        #expect(link.select(rgb10))
        link.keep()
        hardware.current = 2
        return hardware
    }

    @Test func countdownRevertsToTheConfirmedMode() async {
        let hardware = FakeLinkHardware(modes: [rgb10, rgb8], current: 0)
        let link = make(hardware)
        #expect(link.select(rgb8))
        #expect(link.pending?.secondsLeft == 15)
        await tick(14)
        #expect(link.pending?.secondsLeft == 1)
        await tick(1)
        #expect(link.pending == nil)
        #expect(hardware.applied == [rgb8, rgb10])
    }

    @Test func openingTheMenuNeverChangesTheLink() async {
        let hardware = keptRGB10()
        let before = hardware.applied.count
        let link = make(hardware)
        link.read()
        link.read()
        #expect(hardware.applied.count == before)

        // A reconfiguration does.
        link.reconcile(afterWake: false)
        #expect(hardware.applied.count == before + 1)
        #expect(hardware.applied.last == rgb10)
    }

    @Test func afterAWakeTheKeptModeIsRestoredEachTimeMacOSFallsBack() async {
        let hardware = keptRGB10()
        let link = make(hardware)
        link.reconcile(afterWake: false)
        let before = hardware.applied.count

        // macOS falls back again, on the same offer: no new context, but a wake.
        hardware.current = 2
        link.read()
        link.reconcile(afterWake: false)
        #expect(hardware.applied.count == before)
        link.reconcile(afterWake: true)
        #expect(hardware.applied.count == before + 1)
    }

    @Test func aFailedHDRSwitchKeepsTheTrial() async {
        let hardware = FakeLinkHardware(modes: [rgb10, rgb8], current: 0)
        hardware.hdrSupported = true
        hardware.acceptsHDR = false
        let link = make(hardware)
        #expect(link.select(rgb8))
        #expect(!link.setHDR(true))
        #expect(link.pending != nil)

        hardware.acceptsHDR = true
        #expect(link.setHDR(true))
        #expect(link.pending == nil)
        #expect(link.hdrEnabled)
    }

    @Test func aRevertTheDisplayMissedIsTriedAgain() async {
        let hardware = FakeLinkHardware(modes: [rgb10, rgb8], current: 0)
        let link = make(hardware)
        #expect(link.select(rgb8))
        hardware.accepts = false
        link.revert()
        #expect(link.pending?.secondsLeft == 0)

        await tick(2)
        #expect(link.pending != nil)
        hardware.accepts = true
        await tick(2)
        #expect(link.pending == nil)
        #expect(hardware.applied.last == rgb10)
    }

    @Test func aDisplayAwayForAMinuteIsLetGo() async {
        let hardware = FakeLinkHardware(modes: [rgb10, rgb8], current: 0)
        let link = make(hardware)
        #expect(link.select(rgb8))
        hardware.accepts = false
        link.revert()
        await tick(LinkModeController.retryInterval * LinkModeController.retryAttempts)
        #expect(link.pending == nil)
        #expect(hardware.applied == [rgb8])
    }

    /// The display came back under a new ID: its new controller finishes the revert.
    @Test func aHandedOverChangeIsFinished() async {
        let away = FakeLinkHardware(modes: [rgb10, rgb8], current: 0)
        let old = make(away)
        #expect(old.select(rgb8))
        away.accepts = false
        old.revert()
        let pending = old.handOver()
        #expect(old.pending == nil)

        let back = FakeLinkHardware(modes: [rgb10, rgb8], current: 1)
        let new = make(back, inheriting: pending)
        new.reconcile(afterWake: false)
        #expect(new.pending == nil)
        #expect(back.applied == [rgb10])

        // The old controller's countdown is over: nothing reaches the old display.
        away.accepts = true
        await tick(LinkModeController.revertDelay)
        #expect(away.applied == [rgb8])
    }

    @Test func aHandedOverCountdownGoesOn() async {
        let hardware = FakeLinkHardware(modes: [rgb10, rgb8], current: 1)
        let link = make(hardware, inheriting: PendingColorChange(previous: rgb10, target: rgb8, secondsLeft: 3))
        #expect(link.pending?.secondsLeft == 3)
        await tick(3)
        #expect(link.pending == nil)
        #expect(hardware.applied == [rgb10])
    }
}

struct DisplayMatchingTests {
    private typealias Known = DisplayMatching.Known

    @Test func theSameDisplayKeepsItsController() {
        let known = [Known(id: 1, identity: "a", hasPendingChange: false), Known(id: 2, identity: "b", hasPendingChange: false)]
        #expect(DisplayMatching.match(id: 2, identity: "b", known: known) == .reuse(1))
    }

    @Test func anotherDisplayBehindTheIDGetsItsOwn() {
        let known = [Known(id: 2, identity: "b", hasPendingChange: true)]
        #expect(DisplayMatching.match(id: 2, identity: "c", known: known) == .create)
    }

    @Test func aNewIDTakesOverTheChangeOfTheSameDisplay() {
        let known = [Known(id: 2, identity: "b", hasPendingChange: true)]
        #expect(DisplayMatching.match(id: 3, identity: "b", known: known) == .adopt(0))
        #expect(DisplayMatching.match(id: 3, identity: "b", known: [Known(id: 2, identity: "b", hasPendingChange: false)]) == .create)
    }

    @Test func anExactMatchWinsOverATakeOver() {
        let known = [Known(id: 2, identity: "b", hasPendingChange: true), Known(id: 3, identity: "b", hasPendingChange: false)]
        #expect(DisplayMatching.match(id: 3, identity: "b", known: known) == .reuse(1))
    }
}

@MainActor
struct SoftwareDimmingTests {
    private typealias Table = SoftwareDimming.GammaTable
    private let original = Table(red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 0.98])

    @Test func dimsFromTheTableBeforeDimming() {
        let dimmed = original.scaled(by: 0.5)
        // The display still shows our table: scale the original, never the dimmed one.
        #expect(SoftwareDimming.original(current: dimmed, kept: original, applied: dimmed) == original)
    }

    /// ColorSync put a table back (a reconfiguration, a new profile, another display behind the ID): start from it.
    @Test func followsATableColorSyncPutBack() {
        let newProfile = Table(red: [0, 0.45, 1], green: [0, 0.5, 1], blue: [0, 0.55, 1])
        #expect(SoftwareDimming.original(current: newProfile, kept: original, applied: original.scaled(by: 0.6)) == newProfile)
        #expect(SoftwareDimming.original(current: newProfile, kept: nil, applied: nil) == newProfile)
    }
}
