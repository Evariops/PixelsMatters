/// How a window's stream runs while the switcher is open, from what its frames show: which
/// frames to show, and how fast to ask for them — 30 a second while the window moves, a
/// video's pace and plenty for a tile, and 2 while it is still, enough to catch it as it
/// starts moving. A new stream probes at 30 a second for its first `settle` seconds, so a
/// video already playing goes live with the stream's second frame, 33 ms after its first.
///
/// A stream costs the window server by its rate, whether or not anything changed: at 30 a
/// second, seven moving windows add about 13 points of its CPU; at 60, about 41 (and 60 gives
/// 70 frames a second on a 120 Hz screen).
///
/// Frames come whether or not anything moved, the dirty rects covering the whole window
/// either way: what moved is told by comparing each frame with the one before.
///
/// The first frame is the tile's thumbnail. The next show only once the window has moved
/// (`isLive`): enough rows changed past the tolerance, which a caret blinking or the display
/// re-tinting don't reach — showing those would redraw the switcher for nothing. Once live,
/// every change counts, however small, to show a frame and to keep the pace: a calm video
/// judders when the frames that changed least are skipped, or when its stream goes idle for
/// them.
struct LivePace: Sendable {
    enum Rate: Sendable, Equatable {
        case probe, idle, active

        /// The stream's minimum frame interval, in seconds.
        var interval: Double {
            switch self {
            case .probe: 1.0 / 30
            case .idle: 1.0 / 2
            case .active: 1.0 / 30
            }
        }

        /// The interval of the previewed window's stream: 60 a second while it moves. A video
        /// seen full size, caught at 30 a second, judders: a 24 fps one has every fifth
        /// capture repeat the one before, and its frames show 33 then 67 ms apart. One stream
        /// at 60 costs the window server little; it's seven that cost 41 points.
        var previewInterval: Double { self == .active ? 1.0 / 60 : interval }
    }

    /// Unchanged this long, a window counts as still. Longer than a video's repeated frames
    /// (a 24 fps one shows each for 42 ms), short enough not to waste much once it stops.
    static let settle: Double = 0.25
    /// Changed rows (of `FrameSignature.rows`) for a window to count as moving. A blinking
    /// caret or a spinner touch a row or two: counted as moving, a caret would flip its window
    /// to 30 frames a second at each blink and back, each switch costing the window server. A
    /// video, a scroll, text streaming in touch many more.
    static let movingRows = 3
    /// A live window's frame is shown at least this often, changed or not: a change between
    /// the signature's rows shows this late at most. Each frame shown redraws the switcher.
    static let refresh: Double = 1

    private(set) var rate = Rate.probe
    /// The window has moved since its stream started: its frames show.
    private(set) var isLive = false
    /// When the last change came, or the first frame.
    private var since: Double?
    /// The frame before.
    private var previous: FrameSignature?
    /// When the last frame shown landed.
    private var shownAt: Double?

    /// A frame with `signature` landed at `now`: whether to show it, and the rate to switch to
    /// (`nil`: keep this one).
    mutating func frame(_ signature: FrameSignature, at now: Double) -> (show: Bool, rate: Rate?) {
        let before = previous
        previous = signature
        guard let before else {
            shownAt = now
            return (true, frame(changed: false, at: now))
        }
        // A new size — the window previewed, or no longer: it tells nothing of what moves.
        guard signature.isComparable(to: before) else {
            if isLive { shownAt = now }
            return (isLive, nil)
        }
        let wasLive = isLive
        let changed = signature.changedRows(
            since: before, tolerance: isLive ? 0 : FrameSignature.tolerance)
        let moving = changed >= Self.movingRows
        if moving { isLive = true }
        let rate = frame(changed: moving, at: now)
        guard isLive else { return (false, rate) }
        let show = !wasLive || changed > 0 || now - (shownAt ?? -.infinity) >= Self.refresh
        if show { shownAt = now }
        return (show, rate)
    }

    /// A frame landed at `now`, `changed` from the previous one (`false` for the first): the
    /// rate to switch to, or `nil` to keep this one.
    mutating func frame(changed: Bool, at now: Double) -> Rate? {
        if changed || since == nil { since = now }
        if changed, rate != .active {
            rate = .active
            return .active
        }
        if !changed, rate != .idle, let since, now - since >= Self.settle {
            rate = .idle
            return .idle
        }
        return nil
    }
}
