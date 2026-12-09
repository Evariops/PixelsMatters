import Metal
import Testing

@testable import Switch

@Suite("Thumbnail store", .enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct ThumbnailStoreTests {
    private func texture() throws -> any MTLTexture {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 4, height: 4, mipmapped: false)
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    @Test("the open's screenshot, landing after a live frame of the same open, is dropped")
    func lateScreenshot() throws {
        let store = ThumbnailStore()
        let live = try texture()
        store.set(Thumbnail(texture: live, session: 2, isLive: true), for: 1)
        let version = store.version
        store.set(Thumbnail(texture: try texture(), session: 2), for: 1)
        #expect(store[1]?.texture === live)
        #expect(store.version == version)
    }

    @Test("a live frame replaces the screenshot, and a later open's screenshot the live frame")
    func replacing() throws {
        let store = ThumbnailStore()
        store.set(Thumbnail(texture: try texture(), session: 2), for: 1)
        let live = try texture()
        store.set(Thumbnail(texture: live, session: 2, isLive: true), for: 1)
        #expect(store[1]?.texture === live)
        let next = try texture()
        store.set(Thumbnail(texture: next, session: 3), for: 1)
        #expect(store[1]?.texture === next)
    }
}

@Suite("Stream start gate")
struct StartGateTests {
    @Test("the open's streams start with its token")
    func admits() {
        var gate = StartGate()
        let token = gate.reserve()
        #expect(gate.admits(token))
    }

    @Test("a close, or a reopen, before the streams of an open start revokes them")
    func revokes() {
        var gate = StartGate()
        let closed = gate.reserve()
        gate.void()
        #expect(!gate.admits(closed))

        let first = gate.reserve()
        let second = gate.reserve()
        #expect(!gate.admits(first))
        #expect(gate.admits(second))
    }
}
