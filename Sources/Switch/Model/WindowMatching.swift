import simd

/// Which Accessibility window a CoreGraphics window is. Public API maps neither to the other,
/// so a window is recognised by its place (frame center, within `tolerance` points) and its
/// title, and refused whenever that leaves a doubt: acting on the wrong window is worse than
/// not acting at all.
enum WindowMatching {
    /// What is read of one Accessibility window.
    struct Candidate: Equatable, Sendable {
        var title: String?
        var frame: Rect?

        init(title: String?, frame: Rect?) {
            self.title = title
            self.frame = frame
        }
    }

    static let tolerance: Float = 2

    /// Whether `frame` is where the window of frame `window` is.
    static func isAtPlace(_ frame: Rect?, of window: Rect) -> Bool {
        guard let frame else { return false }
        return simd_distance(frame.center, window.center) <= tolerance
    }

    /// The index of the candidate that is the window titled `title` at `frame`, or `nil` when
    /// none is, or when more than one could be.
    ///
    /// Strict, a candidate needs both the title and the place. Otherwise, with no such
    /// candidate, the only one with the title elsewhere counts (the window moved), or the only
    /// one at the place under another title (the title changed since it was read), as long as
    /// the two don't point at different windows. An untitled window is matched by place alone.
    static func index(
        title: String, frame: Rect, among candidates: [Candidate], strict: Bool
    ) -> Int? {
        var titled: Int?
        var titledCount = 0
        var placed: Int?
        var placedCount = 0
        var both: Int?
        var bothCount = 0
        for (index, candidate) in candidates.enumerated() {
            let hasTitle = !title.isEmpty && candidate.title == title
            let atPlace = isAtPlace(candidate.frame, of: frame)
            if hasTitle {
                titled = index
                titledCount += 1
            }
            if atPlace {
                placed = index
                placedCount += 1
            }
            if hasTitle, atPlace {
                both = index
                bothCount += 1
            }
        }
        if title.isEmpty { return placedCount == 1 ? placed : nil }
        if bothCount == 1 { return both }
        guard bothCount == 0, !strict else { return nil }
        // One with the title elsewhere and another at the place: no telling which.
        if titledCount == 1 { return placedCount == 1 ? nil : titled }
        if titledCount == 0, placedCount == 1 { return placed }
        return nil
    }
}
