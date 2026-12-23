import Foundation

/// How "picked" each tile looks, from 0 (at rest) to 1 (selected). Values glide toward their
/// target with frame-rate-independent exponential smoothing, so a selection change — keyboard
/// or pointer — grows the new tile and settles the old one instead of snapping.
struct Emphasis: Sendable {
    /// Higher is snappier: 14/s reaches 95 % of the way in about 0.2 s.
    var rate: Float = 14
    /// Every window emphasised since the last snap. One back at rest stays listed at 0, so
    /// animating only rewrites values in place and never allocates.
    private var values: [WindowID: Float] = [:]

    init() {}

    func value(for id: WindowID) -> Float { values[id] ?? 0 }

    /// Sets the selected window fully emphasised and every other at rest, without animating
    /// (the switcher just opened).
    mutating func snap(to selected: WindowID?) {
        values.removeAll(keepingCapacity: true)
        if let selected { values[selected] = 1 }
    }

    /// Moves every value toward its target by `dt` seconds; `.infinity` goes all the way. Returns `true` when anything
    /// changed, so the render loop draws this step — and stops once all have arrived.
    mutating func advance(by dt: Float, toward selected: WindowID?) -> Bool {
        if let selected, values[selected] == nil { values[selected] = 0 }
        let step = 1 - exp(-rate * max(dt, 0))
        var changed = false
        // By index, writing through `values.values`: iterating `values` itself would hold a
        // second reference to its storage and make the first write copy the whole table.
        var index = values.startIndex
        while index != values.endIndex {
            let (id, value) = values[index]
            let target: Float = id == selected ? 1 : 0
            var next = value + (target - value) * step
            if abs(target - next) < 0.002 { next = target }
            if next != value {
                values.values[index] = next
                changed = true
            }
            values.formIndex(after: &index)
        }
        return changed
    }
}
