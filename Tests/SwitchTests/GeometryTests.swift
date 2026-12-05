import Testing

@testable import Switch

@Suite("Geometry")
struct GeometryTests {
    @Test("containment is half-open")
    func contains() {
        let rect = Rect(x: 10, y: 20, width: 100, height: 50)
        #expect(rect.contains(SIMD2(10, 20)))
        #expect(rect.contains(SIMD2(109.9, 69.9)))
        #expect(!rect.contains(SIMD2(110, 20)))
        #expect(!rect.contains(SIMD2(10, 70)))
    }

    @Test("fitting letterboxes a wider ratio by width and a taller one by height, centered")
    func fitting() {
        let box = Rect(x: 0, y: 0, width: 200, height: 100)
        let wide = box.fitting(aspectRatio: 4)
        #expect(wide == Rect(x: 0, y: 25, width: 200, height: 50))
        let tall = box.fitting(aspectRatio: 1)
        #expect(tall == Rect(x: 50, y: 0, width: 100, height: 100))
        #expect(box.fitting(aspectRatio: 0).isEmpty)
    }

    @Test("union and inset")
    func unionAndInset() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        let b = Rect(x: 20, y: 5, width: 10, height: 20)
        #expect(a.union(b) == Rect(x: 0, y: 0, width: 30, height: 25))
        #expect(a.insetBy(dx: -2, dy: 1) == Rect(x: -2, y: 1, width: 14, height: 8))
    }

    @Test("projection maps the viewport to NDC with y up, in points for radii")
    func projection() {
        let viewport = SIMD2<Float>(1600, 1000)
        let full = QuadUniform(rect: screen, viewport: viewport)
        #expect(full.center == SIMD2(0, 0))
        #expect(full.halfSize == SIMD2(1, 1))
        #expect(full.halfPoints == SIMD2(800, 500))
        let topLeft = QuadUniform(
            rect: Rect(x: 0, y: 0, width: 160, height: 100), viewport: viewport)
        #expect(topLeft.center.x < 0 && topLeft.center.y > 0)
        let degenerate = QuadUniform(rect: screen, viewport: .zero)
        #expect(degenerate.center.x.isFinite && degenerate.halfSize.y.isFinite)
    }

    @Test("rects intersect over an area, not along an edge")
    func intersects() {
        let rect = Rect(x: 0, y: 0, width: 100, height: 100)
        #expect(rect.intersects(Rect(x: 90, y: -50, width: 100, height: 100)))
        #expect(rect.intersects(Rect(x: 10, y: 10, width: 10, height: 10)))
        #expect(!rect.intersects(Rect(x: 100, y: 0, width: 50, height: 50)))
        #expect(!rect.intersects(Rect(x: -60, y: 200, width: 50, height: 50)))
    }

    @Test("the uniform matches the shader's 32-byte layout")
    func uniformLayout() {
        #expect(MemoryLayout<QuadUniform>.stride == 32)
    }
}
