/// When to preview the selected window — drawn where it really is, as if brought to the
/// front, though no window moves.
///
/// Nothing shows for the first `showAfter` seconds, so a quick ⌥-Tab commits without a
/// preview flashing; from then on every selection change is shown as soon as its full-size
/// capture is there. That capture is requested once the selection has rested `dwell`
/// seconds — which skips the windows a held Tab runs through — but not before `captureAfter`,
/// so a quick switch captures nothing, and early enough to be ready when the preview shows.
struct PreviewSchedule: Sendable {
    enum Step: Sendable, Equatable {
        case none
        /// The selection moved to this window (`nil`: none): show it if it can be.
        case show(WindowID?)
        /// Capture this window at full size.
        case capture(WindowID)
    }

    var showAfter: Double = 0.15
    var captureAfter: Double = 0.1
    var dwell: Double = 0.04
    /// Previews are showing (`showAfter` has passed).
    private(set) var isShowing = false
    private var elapsed: Double = 0
    private var target: WindowID?
    private var rested: Double = 0
    private var captured = false

    init() {}

    /// The switcher opened: wait again before showing anything.
    mutating func reset() {
        isShowing = false
        elapsed = 0
        target = nil
        rested = 0
        captured = false
    }

    /// One display frame, `dt` seconds long, with `selected` the selection.
    mutating func advance(by dt: Double, selected: WindowID?) -> Step {
        elapsed += dt
        if selected != target {
            target = selected
            rested = 0
            captured = false
            if isShowing { return .show(selected) }
        } else {
            rested += dt
        }
        if !isShowing, elapsed >= showAfter {
            isShowing = true
            return .show(target)
        }
        if let target, !captured, rested >= dwell, elapsed >= captureAfter {
            captured = true
            return .capture(target)
        }
        return .none
    }
}
