import CoreGraphics
import Foundation
@testable import Monitors

/// A display as the brightness logic sees it.
@MainActor
final class FakeBrightnessHardware: BrightnessHardware {
    var displayServices: Double?
    var hasGammaTable = true
    private(set) var dimmedLevels: [Double] = []

    init(displayServices: Double? = nil) {
        self.displayServices = displayServices
    }

    func displayServicesLevel() -> Double? { displayServices }

    func setDisplayServicesLevel(_ level: Double) -> Bool {
        displayServices = level
        return true
    }

    func canDim() -> Bool { hasGammaTable }
    func dim(to level: Double) { dimmedLevels.append(level) }
}

/// A monitor on a DDC channel: answers reads from a script, the last answer over and over.
final class FakeDDC: DDCLink, @unchecked Sendable {
    let entryID: UInt64
    private let lock = NSLock()
    private var answers: [DDCReading]
    private var reads = 0
    private var writes: [UInt16] = []
    private var refusals = 0

    init(entryID: UInt64, answers: [DDCReading]) {
        self.entryID = entryID
        self.answers = answers
    }

    var readCount: Int { lock.withLock { reads } }
    /// What reached the monitor.
    var written: [UInt16] { lock.withLock { writes } }

    /// The next writes fail: the service is gone, or the monitor asleep.
    func refuse(writes count: Int) {
        lock.withLock { refusals = count }
    }

    func read(_ code: UInt8) async -> DDCReading {
        lock.withLock {
            reads += 1
            return answers.count > 1 ? answers.removeFirst() : answers.first ?? .noResponse
        }
    }

    func write(_ code: UInt8, value: UInt16, failed: @escaping @MainActor @Sendable () -> Void) {
        let isRefused = lock.withLock {
            guard refusals > 0 else {
                writes.append(value)
                return false
            }
            refusals -= 1
            return true
        }
        if isRefused { Task { @MainActor in failed() } }
    }
}

/// A Mac's displays, as macOS describes them: applying a mode makes it the current one.
@MainActor
final class FakeDisplays: DisplaySystem {
    @MainActor
    final class Display {
        var identity: String
        var facts = DisplayFacts(isBuiltin: false, vendorID: 7789, productID: 30689, serialNumber: 1, physicalSize: .zero)
        var origin = CGPoint.zero
        var isMain = false
        var isMirror = false
        var modes: [ModeInfo]
        var current: ModeInfo?
        /// False while the display is away or refuses every mode.
        var accepts = true
        var applied: [ModeInfo] = []
        var lastRequest = 0
        var framebuffer: String?
        let brightness = FakeBrightnessHardware()
        let link = FakeLinkHardware(modes: [], current: nil)

        init(identity: String, modes: [ModeInfo], current: Int) {
            self.identity = identity
            self.modes = modes
            self.current = modes[current]
        }
    }

    var displays: [CGDirectDisplayID: Display] = [:]
    /// By framebuffer.
    var services: [String: FakeDDC] = [:]
    private(set) var scans = 0
    private(set) var madeMain: [CGDirectDisplayID] = []
    var overrideStatus = ResolutionOverride.Status.notInstalled
    var overrideError: (any Error)?
    private(set) var installed: [(target: ResolutionOverride.Target, inUse: [PixelSize])] = []
    private(set) var removed: [ResolutionOverride.Target] = []

    func displayIDs() -> [CGDirectDisplayID] { displays.keys.sorted() }
    func identity(of display: CGDirectDisplayID) -> String { displays[display]?.identity ?? "" }
    func facts(of display: CGDirectDisplayID) -> DisplayFacts { displays[display]!.facts }

    func state(of display: CGDirectDisplayID) -> DisplayState {
        let shown = displays[display]!
        return DisplayState(
            name: shown.identity, isMain: shown.isMain, isMirror: shown.isMirror, origin: shown.origin, modes: shown.modes,
            current: shown.current
        )
    }

    func currentMode(of display: CGDirectDisplayID) -> ModeInfo? { displays[display]?.current }

    /// A later request replaces the ones that wait, as in `Displays`.
    func apply(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Task<Bool, Never> {
        let shown = displays[display]
        shown?.lastRequest += 1
        let request = shown?.lastRequest
        return Task {
            await Task.yield()
            guard shown?.lastRequest == request else { return true }
            return applyNow(mode, to: display, identity: identity)
        }
    }

    func applyNow(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Bool {
        guard let shown = displays[display], shown.identity == identity, shown.accepts, let index = mode.index(in: shown.modes) else {
            return false
        }
        shown.applied.append(shown.modes[index])
        shown.current = shown.modes[index]
        return true
    }

    func makeMain(_ display: CGDirectDisplayID) async -> Bool {
        madeMain.append(display)
        return true
    }

    func presets(of display: CGDirectDisplayID) -> [DisplayPreset] { [] }
    func activePreset(of display: CGDirectDisplayID) -> Int? { nil }
    func activate(_ preset: DisplayPreset, on display: CGDirectDisplayID) -> Bool { false }
    func brightness(of display: CGDirectDisplayID) -> any BrightnessHardware { displays[display]!.brightness }
    func linkModes(of display: CGDirectDisplayID, identity: String) -> any LinkModeHardware { displays[display]!.link }
    func framebuffer(of display: CGDirectDisplayID) -> String? { displays[display]?.framebuffer }

    func channels(reusing channels: [any DDCLink]) async -> [String: any DDCLink] {
        scans += 1
        return services
    }

    func overrideStatus(of target: ResolutionOverride.Target, modes: [ModeInfo]) -> ResolutionOverride.Status { overrideStatus }

    func installOverride(_ target: ResolutionOverride.Target, displayName: String, keeping inUse: [PixelSize]) async throws {
        if let overrideError { throw overrideError }
        installed.append((target, inUse))
        overrideStatus = .pendingActivation
    }

    func removeOverride(_ target: ResolutionOverride.Target, displayName: String) async throws {
        if let overrideError { throw overrideError }
        removed.append(target)
        overrideStatus = .notInstalled
    }
}

/// A display's link as SkyLight shows it: applying a mode makes it the current one.
@MainActor
final class FakeLinkHardware: LinkModeHardware {
    var modes: [ColorMode]
    var current: Int?
    /// False while the display is away or refuses every mode.
    var accepts = true
    var hdrSupported = false
    var hdrEnabled = false
    var acceptsHDR = true
    private(set) var applied: [ColorMode] = []

    init(modes: [ColorMode], current: Int?) {
        self.modes = modes
        self.current = current
    }

    func linkModes() -> (modes: [ColorMode], current: Int?) { (modes, current) }

    func apply(_ mode: ColorMode) -> Bool {
        guard accepts, let index = modes.firstIndex(of: mode) else { return false }
        applied.append(mode)
        current = index
        return true
    }

    func supportsHDR() -> Bool { hdrSupported }
    func isHDREnabled() -> Bool { hdrEnabled }

    func setHDR(_ enabled: Bool) -> Bool {
        guard acceptsHDR else { return false }
        hdrEnabled = enabled
        return true
    }
}

/// A clock that only moves when told, for countdowns.
final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var sleepers: [UUID: (deadline: Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    /// How many are thought to count on the clock: the most that slept at once, until they fail to come back.
    private var expectedSleepers = 1

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let isDue = lock.withLock {
                    guard deadline > current else { return true }
                    sleepers[id] = (deadline, continuation)
                    expectedSleepers = max(expectedSleepers, sleepers.count)
                    return false
                }
                if isDue { continuation.resume() }
            }
        } onCancel: {
            let sleeper = lock.withLock { sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock once whoever counts on it sleeps. Between two sleeps, a countdown is on another thread for a
    /// moment: a clock that moved then would not wake it, and the countdown would last longer than it should.
    @MainActor
    func pass(_ duration: Duration) async {
        await settle()
        // Not for long, and once: nobody may be counting any more.
        for _ in 0..<200 where isMissingSleepers() { try? await Task.sleep(for: .milliseconds(1)) }
        advance(by: duration)
        await settle()
    }

    /// `seconds`, one after the other.
    @MainActor
    func tick(_ seconds: Int) async {
        for _ in 0..<seconds { await pass(.seconds(1)) }
    }

    private func isMissingSleepers() -> Bool {
        lock.withLock { sleepers.count < expectedSleepers }
    }

    private func advance(by duration: Duration) {
        let due = lock.withLock {
            expectedSleepers = sleepers.count
            current = current.advanced(by: duration)
            let due = sleepers.filter { $0.value.deadline <= current }
            for id in due.keys { sleepers.removeValue(forKey: id) }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
}

/// Lets the tasks a test just woke up run, on the main actor and on the threads their sleeps go through.
@MainActor
func settle() async {
    for _ in 0..<20 {
        await Task.yield()
        await Task.detached {}.value
    }
}

/// Settings kept in memory: tests never write to the user's preferences.
final class MemoryStore: SettingsStore {
    private var values: [String: Any] = [:]

    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
