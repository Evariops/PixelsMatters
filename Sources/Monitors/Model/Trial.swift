import Foundation
import Observation
import os

/// A mode that can be tried on a display, and written down while it is: a color mode, or a resolution and its
/// refresh rate.
protocol TrialMode: Equatable, Sendable {
    /// For the log, and for what Revert goes back to.
    var label: String { get }
    /// For UserDefaults.
    var storage: [Int] { get }
    init?(storage: [Int])
}

struct PendingChange<Mode: TrialMode>: Equatable {
    var previous: Mode
    var target: Mode
    /// 0 once the change is being reverted.
    var secondsLeft: Int

    enum Selection: Equatable {
        case nothing
        /// Back to the confirmed mode, as with Revert.
        case revert
        /// Try the mode, with a countdown back to the confirmed one.
        case tryMode(revertingTo: Mode)
    }

    /// During a countdown, the way back stays the last confirmed mode, never the one on trial.
    static func select(_ mode: Mode, current: Mode?, pending: PendingChange?) -> Selection {
        guard let current, mode != current else { return .nothing }
        let confirmed = pending?.previous ?? current
        return mode == confirmed ? .revert : .tryMode(revertingTo: confirmed)
    }

    var storage: [String: Any] { ["previous": previous.storage, "target": target.storage] }

    /// A change the app did not see through: there is nothing left to wait for, only to revert.
    init?(storage: Any?) {
        guard let dictionary = storage as? [String: Any],
              let previous = (dictionary["previous"] as? [Int]).flatMap(Mode.init(storage:)),
              let target = (dictionary["target"] as? [Int]).flatMap(Mode.init(storage:)) else { return nil }
        self.init(previous: previous, target: target, secondsLeft: 0)
    }

    init(previous: Mode, target: Mode, secondsLeft: Int) {
        self.previous = previous
        self.target = target
        self.secondsLeft = secondsLeft
    }
}

enum TrialTiming {
    /// Seconds to keep a mode before it reverts.
    static let revertDelay = 15
    /// After a revert that could not reach the display, how often and how many times to try again.
    static let retryInterval = 2
    static let retryAttempts = 30
}

/// Changes one display may not survive: a mode it cannot show would leave it black, with no way to undo it. Each one
/// reverts on its own unless the user keeps it, when the app quits too. It is written down before it is applied: if
/// the app or the Mac goes down in the middle, the next launch reverts it.
@MainActor
@Observable
final class Trial<Mode: TrialMode> {
    /// Switches the display, then tells whether it did: at once, or when the display has settled.
    typealias Apply = (Mode, @escaping (Bool) -> Void) -> Void

    private(set) var pending: PendingChange<Mode>?

    /// The display switched, or switched back.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let apply: Apply
    @ObservationIgnored private let applyNow: (Mode) -> Bool
    @ObservationIgnored private let isShowing: (Mode) -> Bool
    @ObservationIgnored private let store: any SettingsStore
    @ObservationIgnored private let identity: String
    @ObservationIgnored private let key: String
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The change being applied; only the answer to the last one counts.
    @ObservationIgnored private var request: PendingChange<Mode>?
    @ObservationIgnored private var lastRequest = 0
    @ObservationIgnored private var isReverting = false

    /// `applyNow` returns once the display has switched, for when the app quits. `isShowing` tells whether the
    /// display still runs a mode: one changed elsewhere since is not reverted when its time runs out.
    /// `inherited` is a change the controller of the same display was waiting on, under another display ID.
    init(
        kind: String, identity: String, store: any SettingsStore, clock: any Clock<Duration>,
        inheriting inherited: PendingChange<Mode>? = nil,
        apply: @escaping Apply, applyNow: @escaping (Mode) -> Bool,
        isShowing: @escaping (Mode) -> Bool = { _ in true }
    ) {
        self.identity = identity
        self.store = store
        self.key = "trial.\(kind).\(identity)"
        self.clock = clock
        self.apply = apply
        self.applyNow = applyNow
        self.isShowing = isShowing
        if let inherited, inherited.secondsLeft > 0 {
            startCountdown(previous: inherited.previous, target: inherited.target, seconds: inherited.secondsLeft)
        } else {
            // A revert that could not reach the display, or that the app did not live to do: `finish` does it.
            pending = inherited ?? PendingChange(storage: store.object(forKey: key))
            save()
        }
    }

    /// A change is on trial, or about to be.
    var isActive: Bool { pending != nil || request != nil }

    /// Tries a mode, or goes back when it is the confirmed one. `completion` tells whether the display took it; it is
    /// not called when a later pick replaced this one.
    func select(_ mode: Mode, current: Mode?, completion: @escaping (Bool) -> Void) {
        switch PendingChange.select(mode, current: request?.target ?? current, pending: request ?? pending) {
        case .nothing:
            completion(true)
        case .revert:
            revert()
            completion(true)
        case let .tryMode(revertingTo: previous):
            begin(mode, previous: previous, completion: completion)
        }
    }

    private func begin(_ mode: Mode, previous: Mode, completion: @escaping (Bool) -> Void) {
        let id = newRequest(PendingChange(previous: previous, target: mode, secondsLeft: TrialTiming.revertDelay))
        save()
        apply(mode) { [self] applied in
            guard id == lastRequest, let request else { return }
            self.request = nil
            if applied {
                startCountdown(previous: request.previous, target: request.target)
                onChange()
            } else {
                Log.display.error(
                    "Could not switch display \(self.identity, privacy: .private(mask: .hash)) to \(mode.label, privacy: .public)")
                save()
            }
            completion(applied)
        }
    }

    /// The mode the user keeps, nil when none was on trial.
    @discardableResult
    func keep() -> Mode? {
        guard let kept = pending?.target, !isReverting else { return nil }
        // A mode picked meanwhile goes back to this one.
        request?.previous = kept
        timer?.cancel()
        timer = nil
        pending = nil
        save()
        return kept
    }

    func revert() {
        guard let change = pending ?? request else { return }
        timer?.cancel()
        timer = nil
        pending = PendingChange(previous: change.previous, target: change.target, secondsLeft: 0)
        let id = newRequest(nil)
        isReverting = true
        apply(change.previous) { [self] applied in
            guard id == lastRequest else { return }
            isReverting = false
            if applied {
                end()
                onChange()
                return
            }
            // The display is away (a mode it cannot show may drop it): try again while it comes back.
            Log.display.error(
                "Could not revert display \(self.identity, privacy: .private(mask: .hash)) to \(change.previous.label, privacy: .public)")
            timer = Task { await retry(change.previous) }
        }
    }

    private func retry(_ previous: Mode) async {
        for _ in 0..<TrialTiming.retryAttempts {
            do { try await clock.sleep(for: .seconds(TrialTiming.retryInterval)) } catch { return }
            guard !Task.isCancelled, pending != nil else { return }
            let applied = await withCheckedContinuation { continuation in
                apply(previous) { continuation.resume(returning: $0) }
            }
            guard !Task.isCancelled else { return }
            if applied {
                end()
                onChange()
                return
            }
        }
        // Away for a minute: unplugged rather than dropped. There is nothing left to revert.
        end()
    }

    /// After a reconfiguration: finishes a revert the display was away for, or that a crash prevented. `isPossible`
    /// tells whether there is still something to revert, and a way back.
    func finish(if isPossible: (PendingChange<Mode>) -> Bool) {
        guard let pending, pending.secondsLeft == 0, !isReverting else { return }
        if isPossible(pending) {
            revert()
        } else {
            end()
        }
    }

    /// The app quits, and with it the countdown. When the display can't be reached, what is written down stays for
    /// the next launch.
    func revertBeforeQuitting() {
        guard let change = pending ?? request else { return }
        timer?.cancel()
        timer = nil
        _ = newRequest(nil)
        if applyNow(change.previous) { end() }
    }

    /// Stops without reverting: another change made this one moot.
    func end() {
        timer?.cancel()
        timer = nil
        request = nil
        isReverting = false
        pending = nil
        save()
    }

    /// Stops the countdown and hands over the change it was waiting on, to the controller of the same display under a
    /// new ID.
    func handOver() -> PendingChange<Mode>? {
        let handed = pending ?? request
        _ = newRequest(nil)
        end()
        return handed
    }

    private func newRequest(_ change: PendingChange<Mode>?) -> Int {
        lastRequest += 1
        request = change
        return lastRequest
    }

    private func startCountdown(previous: Mode, target: Mode, seconds: Int = TrialTiming.revertDelay) {
        timer?.cancel()
        isReverting = false
        pending = PendingChange(previous: previous, target: target, secondsLeft: seconds)
        save()
        timer = Task { [clock] in
            while let pending = self.pending, pending.secondsLeft > 0 {
                do { try await clock.sleep(for: .seconds(1)) } catch { return }
                if Task.isCancelled { return }
                self.pending?.secondsLeft -= 1
            }
            guard !Task.isCancelled, let target = pending?.target else { return }
            if isShowing(target) {
                revert()
            } else {
                end()
            }
        }
    }

    /// The change that would need reverting if the app stopped now.
    private func save() {
        store.set((request ?? pending)?.storage, forKey: key)
    }
}
