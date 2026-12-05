import Foundation
import Testing

@testable import Switch

/// Records the steps in order; focus "takes" after a chosen number of checks.
private final class FakeBackend: WindowActivating, @unchecked Sendable {
    enum Step: Equatable {
        case unhide, resolve, resolveStrict, recall, unminimize, raise, activate, dock, check,
            close
    }

    private let lock = NSLock()
    private var recorded: [Step] = []
    private var checks = 0
    private var resolveCalls = 0
    let resolves: Bool
    /// How many resolves fail first (the Space switch under way).
    let resolvesAfter: Int
    let windowsHere: Bool
    /// An element is kept for the window (it was focused before).
    let recalls: Bool
    let minimized: Bool
    let focusedAfterChecks: Int
    let appActivates: Bool
    let raises: Bool
    /// The app keeps the window when asked to close it (unsaved changes).
    let vetoesClose: Bool
    /// The app answers whether the window is still open (a hung one doesn't).
    let answers: Bool
    private var closed = false

    init(
        resolves: Bool = true, resolvesAfter: Int = 0, windowsHere: Bool = false,
        recalls: Bool = false, minimized: Bool = false, focusedAfterChecks: Int = 0,
        appActivates: Bool = true, raises: Bool = true, vetoesClose: Bool = false,
        answers: Bool = true
    ) {
        self.resolves = resolves
        self.resolvesAfter = resolvesAfter
        self.windowsHere = windowsHere
        self.recalls = recalls
        self.minimized = minimized
        self.focusedAfterChecks = focusedAfterChecks
        self.appActivates = appActivates
        self.raises = raises
        self.vetoesClose = vetoesClose
        self.answers = answers
    }

    var steps: [Step] { lock.withLock { recorded } }
    private func record(_ step: Step) { lock.withLock { recorded.append(step) } }

    func unhideApp(_ pid: ProcessID) { record(.unhide) }
    func resolve(_ window: WindowDescriptor, strict: Bool) -> Int? {
        record(strict ? .resolveStrict : .resolve)
        let call = lock.withLock {
            resolveCalls += 1
            return resolveCalls
        }
        return resolves && call > resolvesAfter ? Int(window.id) : nil
    }
    func isMinimized(_ target: Int) -> Bool { minimized }
    func unminimize(_ target: Int) { record(.unminimize) }
    func raise(_ target: Int) -> Bool {
        record(.raise)
        return raises
    }
    func activateApp(_ pid: ProcessID) -> Bool {
        record(.activate)
        return appActivates
    }
    func recall(_ window: WindowDescriptor) -> Int? {
        record(.recall)
        return recalls ? Int(window.id) : nil
    }
    func activateLikeDock(_ pid: ProcessID) -> Bool {
        record(.dock)
        return true
    }
    func hasWindowsHere(_ pid: ProcessID) -> Bool { windowsHere }
    func isFocused(_ target: Int, pid: ProcessID) -> Bool {
        record(.check)
        return lock.withLock {
            checks += 1
            return checks > focusedAfterChecks
        }
    }
    func close(_ target: Int) -> Bool {
        record(.close)
        lock.withLock { closed = !vetoesClose }
        return true
    }
    func isOpen(_ target: Int, pid: ProcessID) -> Bool? {
        answers ? lock.withLock { !closed } : nil
    }
}

/// Runs `body` in a task cancelled before it starts.
private func cancelled<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T {
    await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await body()
    }
    .value
}

@Suite("Activation")
struct ActivationTests {
    private func service(
        _ backend: FakeBackend, attempts: Int = 3
    ) -> ActivationService<FakeBackend> {
        ActivationService(backend: backend, attempts: attempts, retryDelay: .zero)
    }

    @Test("show the app, resolve once, raise the window, then activate the app")
    func sequence() async {
        let backend = FakeBackend()
        #expect(await service(backend).activate(window(1)) == .activated)
        #expect(backend.steps == [.unhide, .resolve, .raise, .activate, .check])
    }

    @Test("a minimized window is restored first")
    func unminimize() async {
        let backend = FakeBackend(minimized: true)
        _ = await service(backend).activate(window(1))
        #expect(backend.steps.prefix(4) == [.unhide, .resolve, .unminimize, .raise])
    }

    @Test("focus is polled, re-raising in between, until confirmed")
    func retries() async {
        let backend = FakeBackend(focusedAfterChecks: 2)
        #expect(await service(backend).activate(window(1)) == .activated)
        #expect(backend.steps.filter { $0 == .check }.count == 3)
        #expect(backend.steps.filter { $0 == .raise }.count == 3)
        #expect(backend.steps.filter { $0 == .resolve }.count == 1)
    }

    @Test("unconfirmed focus is best-effort; nothing working is a failure")
    func degraded() async {
        let unconfirmed = FakeBackend(focusedAfterChecks: .max)
        #expect(await service(unconfirmed).activate(window(1)) == .bestEffort)
        let broken = FakeBackend(focusedAfterChecks: .max, appActivates: false, raises: false)
        #expect(await service(broken).activate(window(1)) == .failed)
    }

    @Test("a window that can't be told from its app's others falls back to its app")
    func unresolvable() async {
        let backend = FakeBackend(resolves: false)
        #expect(await service(backend).activate(window(1)) == .bestEffort)
        #expect(backend.steps == [.unhide, .resolve, .activate])
        let dead = FakeBackend(resolves: false, appActivates: false)
        #expect(await service(dead).activate(window(1)) == .failed)
    }

    @Test(
        "a window on another Space focused before: its kept element is raised, never one listed here"
    )
    func otherSpace() async {
        let backend = FakeBackend(windowsHere: true, recalls: true)
        let away = window(1, onScreen: false, otherSpace: true)
        #expect(await service(backend).activate(away) == .activated)
        #expect(backend.steps == [.unhide, .recall, .raise, .activate, .check])
    }

    @Test(
        "a window on another Space never focused: its app, with no window here, goes as the Dock does"
    )
    func otherSpaceThroughDock() async {
        let backend = FakeBackend(resolvesAfter: 2)
        let away = window(1, onScreen: false, otherSpace: true)
        #expect(await service(backend).activate(away) == .activated)
        #expect(
            backend.steps == [
                .unhide, .recall, .dock, .resolveStrict, .resolveStrict, .resolveStrict, .raise,
                .activate, .check,
            ])
    }

    @Test("another Space out of reach: the app alone is activated, no window guessed")
    func otherSpaceFallback() async {
        let away = window(1, onScreen: false, otherSpace: true)
        // The app has windows here: Accessibility lists them, but none can be this one.
        let here = FakeBackend(windowsHere: true)
        #expect(await service(here).activate(away) == .bestEffort)
        #expect(here.steps == [.unhide, .recall, .activate])
        let stuck = FakeBackend(resolves: false)
        #expect(await service(stuck).activate(away) == .bestEffort)
        #expect(stuck.steps.filter { $0 == .resolveStrict }.count == 40)
        #expect(!stuck.steps.contains(.resolve))
        #expect(stuck.steps.last == .activate)
    }

    @Test("a superseded activation stops polling, and activates nothing more")
    func cancellation() async {
        let polling = FakeBackend(focusedAfterChecks: .max)
        let service = self.service(polling, attempts: 10)
        #expect(await cancelled { await service.activate(window(1)) } == .cancelled)
        #expect(polling.steps.isEmpty)

        let stuck = FakeBackend(resolves: false)
        let reaching = self.service(stuck)
        let away = window(1, onScreen: false, otherSpace: true)
        #expect(await cancelled { await reaching.activate(away) } == .cancelled)
        #expect(!stuck.steps.contains(.dock) && !stuck.steps.contains(.activate))
    }

    @Test("close reports the window gone, kept by its app, or unresolvable")
    func close() async {
        let backend = FakeBackend()
        #expect(await service(backend).close(window(1)))
        #expect(backend.steps == [.resolveStrict, .close])
        #expect(await !service(FakeBackend(vetoesClose: true)).close(window(1)))
        #expect(await !service(FakeBackend(resolves: false)).close(window(1)))
    }

    @Test("an app that doesn't answer has closed nothing")
    func closeWithoutAnswer() async {
        #expect(await !service(FakeBackend(answers: false)).close(window(1)))
    }

    @Test("a window on another Space isn't closed: what matches it here is another")
    func closeOnOtherSpace() async {
        // A twin here — same title, same place — would resolve.
        let backend = FakeBackend()
        let away = window(1, onScreen: false, otherSpace: true)
        #expect(await !service(backend).close(away))
        #expect(backend.steps.isEmpty)
    }
}
