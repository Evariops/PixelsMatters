import simd

/// An axis-aligned rectangle in points with a top-left origin (y grows downward), the
/// convention shared by CoreGraphics window bounds, Accessibility frames and the layout.
/// Stored as `SIMD2<Float>` so it feeds Metal without conversion.
struct Rect: Equatable, Hashable, Sendable {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>

    init(origin: SIMD2<Float>, size: SIMD2<Float>) {
        self.origin = origin
        self.size = size
    }

    init(x: Float, y: Float, width: Float, height: Float) {
        self.init(origin: SIMD2(x, y), size: SIMD2(width, height))
    }

    static let zero = Rect(origin: .zero, size: .zero)

    var minX: Float { origin.x }
    var minY: Float { origin.y }
    var maxX: Float { origin.x + size.x }
    var maxY: Float { origin.y + size.y }
    var width: Float { size.x }
    var height: Float { size.y }
    var center: SIMD2<Float> { origin + size * 0.5 }
    var isEmpty: Bool { size.x <= 0 || size.y <= 0 }

    /// Width / height, or `0` for a zero-height rect.
    var aspectRatio: Float { size.y == 0 ? 0 : size.x / size.y }

    /// Half-open containment: `[minX, maxX) × [minY, maxY)`.
    func contains(_ point: SIMD2<Float>) -> Bool {
        point.x >= minX && point.x < maxX && point.y >= minY && point.y < maxY
    }

    /// Insets every edge by `(dx, dy)`; negative values outset.
    func insetBy(dx: Float, dy: Float) -> Rect {
        let delta = SIMD2(dx, dy)
        return Rect(origin: origin + delta, size: size - delta * 2)
    }

    /// Whether the two overlap over a non-empty area.
    func intersects(_ other: Rect) -> Bool {
        minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
    }

    func union(_ other: Rect) -> Rect {
        let lower = simd_min(origin, other.origin)
        let upper = simd_max(origin + size, other.origin + other.size)
        return Rect(origin: lower, size: upper - lower)
    }

    /// The largest rect of `aspectRatio` (width / height) inside `self`, centered — how a
    /// texture is letterboxed into its tile without distortion.
    func fitting(aspectRatio ratio: Float) -> Rect {
        guard ratio > 0, !isEmpty else { return Rect(origin: center, size: .zero) }
        let fitted =
            ratio > aspectRatio
            ? SIMD2(size.x, size.x / ratio)
            : SIMD2(size.y * ratio, size.y)
        return Rect(origin: center - fitted * 0.5, size: fitted)
    }
}

extension Comparable {
    func clamped(_ lower: Self, _ upper: Self) -> Self {
        min(max(self, lower), upper)
    }
}
