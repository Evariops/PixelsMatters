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

    init(entryID: UInt64, answers: [DDCReading]) {
        self.entryID = entryID
        self.answers = answers
    }

    var readCount: Int { lock.withLock { reads } }
    var written: [UInt16] { lock.withLock { writes } }

    func read(_ code: UInt8) async -> DDCReading {
        lock.withLock {
            reads += 1
            return answers.count > 1 ? answers.removeFirst() : answers.first ?? .noResponse
        }
    }

    func write(_ code: UInt8, value: UInt16, failed: @escaping @MainActor @Sendable () -> Void) {
        lock.withLock { writes.append(value) }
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
                    return false
                }
                if isDue { continuation.resume() }
            }
        } onCancel: {
            let sleeper = lock.withLock { sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = lock.withLock {
            current = current.advanced(by: duration)
            let due = sleepers.filter { $0.value.deadline <= current }
            for id in due.keys { sleepers.removeValue(forKey: id) }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
}

/// Lets the main actor run the tasks a test just woke up.
@MainActor
func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

/// Settings kept in memory: tests never write to the user's preferences.
final class MemoryStore: SettingsStore {
    private var values: [String: Any] = [:]

    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
