import Foundation
import Testing

@testable import Switch

/// Records the steps in order; focus "takes" after a chosen number of checks.
private final class FakeBackend: WindowActivating, @unchecked Sendable {
    enum Step: Equatable {
        case unhide, resolve, recall, unminimize, raise, activate, dock, check, close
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
    private var closed = false

    init(
        resolves: Bool = true, resolvesAfter: Int = 0, windowsHere: Bool = false,
        recalls: Bool = false, minimized: Bool = false, focusedAfterChecks: Int = 0,
        appActivates: Bool = true, raises: Bool = true, vetoesClose: Bool = false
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
    }

    var steps: [Step] { lock.withLock { recorded } }
    private func record(_ step: Step) { lock.withLock { recorded.append(step) } }

    func unhideApp(_ pid: ProcessID) { record(.unhide) }
    func resolve(_ window: WindowDescriptor) -> Int? {
        record(.resolve)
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
    func isOpen(_ target: Int, pid: ProcessID) -> Bool { lock.withLock { !closed } }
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

    @Test("an unresolvable window (another Space) falls back to its app")
    func unresolvable() async {
        let backend = FakeBackend(resolves: false)
        #expect(await service(backend).activate(window(1)) == .bestEffort)
        #expect(backend.steps == [.unhide, .resolve, .activate])
        let dead = FakeBackend(resolves: false, appActivates: false)
        #expect(await service(dead).activate(window(1)) == .failed)
    }

    @Test("a window on another Space focused before: its kept element is raised, which moves there")
    func otherSpace() async {
        let backend = FakeBackend(resolves: false, windowsHere: true, recalls: true)
        let away = window(1, onScreen: false, otherSpace: true)
        #expect(await service(backend).activate(away) == .activated)
        #expect(backend.steps == [.unhide, .resolve, .recall, .raise, .activate, .check])
    }

    @Test(
        "a window on another Space never focused: its app, with no window here, goes as the Dock does"
    )
    func otherSpaceThroughDock() async {
        let backend = FakeBackend(resolvesAfter: 3)
        let away = window(1, onScreen: false, otherSpace: true)
        #expect(await service(backend).activate(away) == .activated)
        #expect(
            backend.steps == [
                .unhide, .resolve, .recall, .dock, .resolve, .resolve, .resolve, .raise, .activate,
                .check,
            ])
    }

    @Test("another Space out of reach: the app alone is activated")
    func otherSpaceFallback() async {
        let away = window(1, onScreen: false, otherSpace: true)
        let here = FakeBackend(resolves: false, windowsHere: true)
        #expect(await service(here).activate(away) == .bestEffort)
        #expect(here.steps == [.unhide, .resolve, .recall, .activate])
        let stuck = FakeBackend(resolves: false)
        #expect(await service(stuck).activate(away) == .bestEffort)
        #expect(stuck.steps.filter { $0 == .resolve }.count == 1 + 40)
        #expect(stuck.steps.last == .activate)
    }

    @Test("close reports the window gone, kept by its app, or unresolvable")
    func close() async {
        #expect(await service(FakeBackend()).close(window(1)))
        #expect(await !service(FakeBackend(vetoesClose: true)).close(window(1)))
        #expect(await !service(FakeBackend(resolves: false)).close(window(1)))
    }
}
