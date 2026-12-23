import CoreGraphics
import Foundation
import Testing
@testable import Monitors

/// The LG UltraFine 6K, at 3312 × 1863 and 60 Hz.
@MainActor
private func lg(_ identity: String = "lg") -> FakeDisplays.Display {
    let modes = Fixtures.lgUltraFine6K
    let display = FakeDisplays.Display(identity: identity, modes: modes, current: modes.firstIndex { $0.id == Fixtures.lgCurrentModeID }!)
    display.isMain = true
    return display
}

@MainActor
struct DisplayControllerTests {
    private let system = FakeDisplays()
    private let store = MemoryStore()
    private let clock = ManualClock()
    private let screen = lg()

    init() {
        system.displays[1] = screen
    }

    private func make(inheriting inherited: DisplayController.Inheritance = .init()) -> DisplayController {
        DisplayController(
            id: 1, identity: screen.identity, system: system, ddc: nil, inheriting: inherited, defaults: store, clock: clock
        ) {}
    }

    private func tick(_ seconds: Int) async {
        await clock.tick(seconds)
    }

    private var original: ModeInfo { Fixtures.lgUltraFine6K.first { $0.id == Fixtures.lgCurrentModeID }! }

    @Test func readsTheDisplay() {
        let display = make()
        #expect(display.isMain)
        #expect(display.resolution.currentIndex.map { display.resolution.steps[$0].width } == 3312)
        #expect(display.currentRefreshRate == 60)
        #expect(display.refreshRates == [60, 30])
        #expect(!display.hasPendingChange)
    }

    @Test func aResolutionNobodyKeepsReverts() async throws {
        let display = make()
        let index = try #require(display.resolution.currentIndex)
        display.applyResolution(at: index + 1)
        #expect(display.requestedResolutionIndex == index + 1)
        await settle()
        #expect(screen.current != original)
        #expect(display.modeTrial.pending?.previous == original)
        #expect(display.hasPendingChange)

        await tick(TrialTiming.revertDelay)
        #expect(screen.current == original)
        #expect(!display.hasPendingChange)
        display.reload()
        #expect(display.resolution.currentIndex == index)
    }

    @Test func aKeptResolutionStays() async throws {
        let display = make()
        let index = try #require(display.resolution.currentIndex)
        display.applyResolution(at: index + 1)
        await settle()
        display.keepMode()
        let kept = screen.current
        await tick(TrialTiming.revertDelay + 1)
        #expect(screen.current == kept)
        // Nor does the next launch take it back.
        _ = make()
        await settle()
        #expect(screen.current == kept)
    }

    /// One notch after the other, or the arrow keys: the way back stays the resolution the user had.
    @Test func severalPicksGoBackToTheFirstResolution() async throws {
        let display = make()
        let index = try #require(display.resolution.currentIndex)
        display.applyResolution(at: index + 1)
        await settle()
        display.reload()
        await tick(10)
        display.applyResolution(at: index + 2)
        await settle()
        #expect(display.modeTrial.pending?.secondsLeft == TrialTiming.revertDelay)
        #expect(display.modeTrial.pending?.previous == original)
        display.revertMode()
        await settle()
        #expect(screen.current == original)
        #expect(screen.applied.count == 3)
    }

    @Test func pickingTheFirstResolutionAgainEndsTheTrial() async throws {
        let display = make()
        let index = try #require(display.resolution.currentIndex)
        display.applyResolution(at: index + 1)
        await settle()
        display.reload()
        display.applyResolution(at: index)
        await settle()
        #expect(screen.current == original)
        #expect(!display.hasPendingChange)

        // Before the display even switched, too.
        display.reload()
        display.applyResolution(at: index + 1)
        display.applyResolution(at: index)
        await settle()
        #expect(screen.current == original)
        #expect(!display.hasPendingChange)
    }

    @Test func aRefreshRateIsOnTrialToo() async {
        let display = make()
        display.setRefreshRate(30)
        await settle()
        #expect(screen.current?.refreshRate == 30)
        await tick(TrialTiming.revertDelay)
        #expect(screen.current == original)
        display.reload()
        #expect(display.currentRefreshRate == 60)
    }

    @Test func aRefusedResolutionIsReported() async throws {
        let display = make()
        screen.accepts = false
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()
        #expect(display.actionError != nil)
        #expect(display.requestedResolutionIndex == nil)
        #expect(!display.hasPendingChange)
    }

    /// Changed in System Settings during the countdown: that is the user's choice now.
    @Test func aModeChosenElsewhereIsLeftAlone() async throws {
        let display = make()
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()
        let elsewhere = try #require(screen.modes.first { $0.isUsable && $0.width == 1920 })
        screen.current = elsewhere
        await tick(TrialTiming.revertDelay)
        #expect(screen.current == elsewhere)
        #expect(!display.hasPendingChange)
    }

    @Test func quittingRevertsTheModeOnTrial() async throws {
        let display = make()
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()
        display.prepareToQuit()
        #expect(screen.current == original)
    }

    @Test func theNextLaunchRevertsTheModeACrashLeft() async throws {
        let display = make()
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()
        #expect(screen.current != original)

        _ = make()
        await settle()
        #expect(screen.current == original)
        #expect(store.object(forKey: "trial.mode.lg") == nil)
    }

    /// The user changed it in the meantime, or macOS did: nothing to take back.
    @Test func theNextLaunchLeavesAnotherModeAlone() async throws {
        let display = make()
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()
        let elsewhere = try #require(screen.modes.first { $0.isUsable && $0.width == 1920 })
        screen.current = elsewhere
        let next = make()
        await settle()
        #expect(screen.current == elsewhere)
        #expect(!next.hasPendingChange)
    }

    @Test func aMirrorKeepsItsModeAndLink() async {
        let rgb10 = ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 0)
        let rgb8 = ColorMode(bitDepth: 8, range: 1, eotf: 0, encoding: 0)
        screen.link.modes = [rgb10, rgb8]
        screen.link.current = 0
        let display = make()
        display.selectColorMode(rgb8)
        display.link.keep()
        screen.link.current = 0
        screen.isMirror = true
        _ = make()
        #expect(screen.link.applied == [rgb8])
        screen.isMirror = false
        _ = make()
        #expect(screen.link.applied == [rgb8, rgb8])
    }

    // MARK: Resolution override

    @Test func installsForEveryDisplayOfTheModel() async {
        let twin = lg("twin")
        twin.current = twin.modes.first { $0.isUsable && $0.width == 3072 && $0.isHiDPI }
        let other = lg("other")
        other.facts.productID = 1
        system.displays[2] = twin
        system.displays[3] = other
        let display = make()
        #expect(display.overrideStatus == .notInstalled)
        display.installOverride()
        #expect(display.isInstallingOverride)
        await settle()
        #expect(!display.isInstallingOverride)
        #expect(system.installed.first?.target.product == 30689)
        #expect(system.installed.first?.inUse == [PixelSize(width: 6624, height: 3726), PixelSize(width: 6144, height: 3456)])
        #expect(display.overrideStatus == .pendingActivation)
    }

    @Test func removesOnlyItsOwnResolutions() async {
        system.overrideStatus = .foreign
        let display = make()
        display.removeOverride()
        await settle()
        #expect(system.removed.isEmpty)

        system.overrideStatus = .active
        display.reload()
        display.removeOverride()
        await settle()
        #expect(system.removed.count == 1)
        #expect(display.overrideStatus == .notInstalled)
    }

    @Test func aDismissedDialogIsNotAnError() async {
        system.overrideError = OverrideInstallError.cancelled
        let display = make()
        display.installOverride()
        await settle()
        #expect(display.overrideError == nil)
        system.overrideError = OverrideInstallError.failed("unsafe folder")
        display.installOverride()
        await settle()
        #expect(display.overrideError != nil)
        #expect(!display.isInstallingOverride)
    }
}

@MainActor
struct DisplayManagerTests {
    private let system = FakeDisplays()
    private let store = MemoryStore()
    private let clock = ManualClock()

    private func make() -> DisplayManager {
        DisplayManager(system: system, defaults: store, clock: clock)
    }

    @Test func listsDisplaysFromLeftToRight() {
        let left = lg("left"), right = lg("right")
        right.origin = CGPoint(x: 3312, y: 0)
        system.displays = [1: right, 2: left]
        #expect(make().displays.map(\.identity) == ["left", "right"])
    }

    @Test func aDisplayKeepsItsControllerUntilAnotherTakesItsID() {
        system.displays = [1: lg("a")]
        let manager = make()
        let first = manager.displays[0]
        manager.reload()
        #expect(manager.displays[0] === first)
        system.displays = [1: lg("b")]
        manager.reload()
        #expect(manager.displays.map(\.identity) == ["b"])
        #expect(manager.displays[0] !== first)
    }

    @Test func aDisplayGetsItsDDCChannelAfterTheScan() async {
        let screen = lg()
        screen.framebuffer = "dispext0"
        system.displays = [1: screen]
        system.services = ["dispext0": FakeDDC(entryID: 7, answers: [.value(current: 40, maximum: 100)])]
        let manager = make()
        #expect(manager.displays[0].brightness.control == .software)
        await manager.settle()
        await manager.displays[0].brightness.settle()
        #expect(manager.displays[0].brightness.control == .ddc(maximum: 100, reportsLevel: true))
        #expect(manager.displays[0].brightness.level == 0.4)
    }

    /// The service was replaced without a word: the failed write leads to the new one, which gets the level.
    @Test func aFailedWriteLeadsToTheNewService() async {
        let screen = lg()
        screen.framebuffer = "dispext0"
        system.displays = [1: screen]
        let old = FakeDDC(entryID: 7, answers: [.value(current: 40, maximum: 100)])
        let new = FakeDDC(entryID: 8, answers: [.value(current: 40, maximum: 100)])
        system.services = ["dispext0": old]
        let manager = make()
        await manager.settle()
        let brightness = manager.displays[0].brightness
        await brightness.settle()

        old.refuse(writes: .max)
        system.services = ["dispext0": new]
        brightness.set(0.9)
        await settle()
        await manager.settle()
        await brightness.settle()
        #expect(new.written == [90])
        #expect(brightness.level == 0.9)
    }

    /// A mode the display cannot show drops it, and it comes back under another ID: the revert is finished there.
    @Test func aModeThatDropsTheDisplayIsRevertedWhenItReturns() async throws {
        let screen = lg()
        let original = screen.current
        system.displays = [1: screen]
        let manager = make()
        let display = manager.displays[0]
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()

        system.displays = [:]
        manager.reload()
        #expect(manager.displays.isEmpty)
        #expect(manager.hasPendingChange)

        system.displays = [4: screen]
        manager.reload()
        #expect(manager.displays[0] !== display)
        #expect(manager.displays[0].modeTrial.pending?.previous == original)
        manager.displays[0].revertMode()
        await settle()
        #expect(screen.current == original)
        #expect(!manager.hasPendingChange)
    }

    /// The display goes away before the mode is even applied to it.
    @Test func aDisplayLostWhileSwitchingIsNotForgotten() async throws {
        let screen = lg()
        let original = screen.current
        system.displays = [1: screen]
        let manager = make()
        let display = manager.displays[0]
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        system.displays = [:]
        manager.reload()

        // It comes back in the mode it can't show.
        screen.current = screen.modes[try #require(display.resolution.steps.first).modeIndex]
        system.displays = [4: screen]
        manager.reload()
        #expect(manager.displays[0].modeTrial.pending?.previous == original)
        await clock.tick(TrialTiming.revertDelay)
        #expect(!manager.hasPendingChange)
    }

    @Test func quittingLeavesTheDisplaysAsTheyWere() async throws {
        let rgb10 = ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 0)
        let rgb8 = ColorMode(bitDepth: 8, range: 1, eotf: 0, encoding: 0)
        let screen = lg(), away = lg("away"), untouched = lg("untouched")
        let original = screen.current
        for display in [screen, away] {
            display.link.modes = [rgb10, rgb8]
            display.link.current = 0
        }
        system.displays = [1: screen, 2: away, 3: untouched]
        let manager = make()
        manager.displays.first { $0.identity == "away" }?.selectColorMode(rgb8)
        let display = try #require(manager.displays.first { $0.identity == "lg" })
        display.brightness.set(0.5)
        display.applyResolution(at: try #require(display.resolution.currentIndex) + 1)
        await settle()
        system.displays[2] = nil
        manager.reload()

        manager.prepareToQuit()
        #expect(screen.current == original)
        #expect(screen.brightness.dimmedLevels.last == 1)
        #expect(away.link.applied == [rgb8, rgb10])
        // No gamma to restore, no mode to revert: left alone, with whatever another app does to it.
        #expect(untouched.brightness.dimmedLevels.isEmpty)
        #expect(untouched.applied.isEmpty)
    }

    @Test func makesADisplayMain() async {
        system.displays = [1: lg("a"), 2: lg("b")]
        let manager = make()
        manager.makeMain(manager.displays[1])
        await settle()
        #expect(system.madeMain == [manager.displays[1].id])
    }
}
