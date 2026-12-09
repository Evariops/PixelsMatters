import Metal
import QuartzCore
import simd

/// What one tile needs drawn.
struct RenderTile {
    var tile: Tile
    var thumbnail: (any MTLTexture)?
    /// Shown, centered, while there is no thumbnail.
    var icon: (any MTLTexture)?
    var label: (any MTLTexture)?
    /// 0 at rest, 1 selected: drives the enlargement, shadow, ring and close button colour.
    var emphasis: Float = 0
    /// The pointer is over the close button: show its "×".
    var closeHovered = false
}

struct RenderFrame {
    /// The area the Metal layer covers, in layout coordinates (points).
    var canvas: Rect
    var panel: Rect?
    var tiles: [RenderTile]
    var accent: SIMD3<Float>
    /// The card sits on the system blur; without it, a denser tint keeps the tiles legible.
    var frosted = true
    /// Lab only: outlines each tile frame (magenta) and the drawn thumbnail (green).
    var debugOverlay = false
    var quitAll: QuitAllButton?
}

/// The card's round "Quit All" button: a power glyph, red once armed (one more click
/// quits), with a caption at its left while hovered or armed.
struct QuitAllButton {
    var rect: Rect
    var glyph: (any MTLTexture)?
    var caption: (any MTLTexture)?
    var armed: Bool
    var hovered: Bool
}

enum RendererError: Error {
    case unavailable(String)
}

/// Draws the switcher: the tinted card, then per tile a shadow when lifted, a dark plate, the
/// thumbnail (or the app icon), a hairline, the header label and close button, and finally
/// the selection rings.
/// Geometry is all in points (`Tile`, `QuadUniform`); the shaders only shade.
///
/// Tiles at rest never overlap, so they are drawn layer by layer — every plate, then every
/// thumbnail, and so on — a handful of pipeline changes per frame rather than six per tile,
/// and one instanced draw for each layer of identical shapes (plates, hairlines, close
/// buttons). Lifted tiles overlap their neighbours: each is drawn whole afterwards, least
/// lifted first.
final class SwitcherRenderer {
    private let queue: any MTLCommandQueue
    private let shapePipeline: any MTLRenderPipelineState
    private let texturePipeline: any MTLRenderPipelineState
    private let closePipeline: any MTLRenderPipelineState
    private let shadowPipeline: any MTLRenderPipelineState
    private let sampler: any MTLSamplerState
    /// One pass descriptor for every frame; only its target changes.
    private let pass = MTLRenderPassDescriptor()
    /// The quads of the instanced draw being built, kept from frame to frame.
    private var instances: [QuadUniform] = []

    private enum Style {
        static let panelRadius: Float = 24
        static let tileRadius: Float = 8
        static let ringOutset: Float = 4
        static let ringWidth: Float = 3
        /// A light dark tint over the glass, just enough for the tiles to stand out.
        static let panel = ShapeStyle(fill: SIMD4(0.07, 0.07, 0.08, 1) * 0.1)
        static let panelWithoutBlur = ShapeStyle(fill: SIMD4(0.07, 0.07, 0.08, 1) * 0.6)
        static let plate = ShapeStyle(fill: SIMD4(0, 0, 0, 0.3))
        static let hairline = ShapeStyle(stroke: SIMD4(1, 1, 1, 1) * 0.3, width: 1)
        static let shadowBlur: Float = 18
        static let shadowDrop: Float = 6
        static let shadowOpacity: Float = 0.45
        // Traffic-light colours: red when the tile is the selection (an active window's
        // close button), neutral grey otherwise (an inactive window's).
        static let closeRed = SIMD4<Float>(1, 0.373, 0.341, 1)
        static let closeRedRim = SIMD4<Float>(0.886, 0.275, 0.247, 1)
        static let closeIdle = SIMD4<Float>(0.36, 0.36, 0.37, 1)
        static let closeIdleRim = SIMD4<Float>(0.28, 0.28, 0.29, 1)
        static let quitAll = ShapeStyle(
            fill: SIMD4(1, 1, 1, 1) * 0.08, stroke: SIMD4(1, 1, 1, 1) * 0.16, width: 1)
        static let quitAllHovered = ShapeStyle(
            fill: SIMD4(1, 1, 1, 1) * 0.16, stroke: SIMD4(1, 1, 1, 1) * 0.24, width: 1)
        static let quitAllArmed = ShapeStyle(fill: closeRed)
    }

    init(device: any MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else {
            throw RendererError.unavailable("command queue")
        }
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        shapePipeline = try Self.pipeline(device, library, fragment: "shape_fragment")
        texturePipeline = try Self.pipeline(device, library, fragment: "texture_fragment")
        closePipeline = try Self.pipeline(device, library, fragment: "close_fragment")
        shadowPipeline = try Self.pipeline(device, library, fragment: "shadow_fragment")
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        guard let sampler = device.makeSamplerState(descriptor: descriptor) else {
            throw RendererError.unavailable("sampler")
        }
        self.sampler = sampler
        let target = pass.colorAttachments[0]
        target?.loadAction = .clear
        target?.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        target?.storeAction = .store
    }

    /// `true` once the frame has a drawable: the layer's frames before the last are done.
    @discardableResult
    func render(_ frame: RenderFrame, in layer: CAMetalLayer) -> Bool {
        guard !frame.canvas.isEmpty, let drawable = layer.nextDrawable() else { return false }
        if let commands = encode(frame, into: drawable.texture) {
            commands.present(drawable)
            commands.commit()
        }
        return true
    }

    #if BENCH
    /// The bench draws into a texture: no drawable to wait for, just the encoding.
    func render(_ frame: RenderFrame, into target: any MTLTexture) {
        encode(frame, into: target)?.commit()
    }
    #endif

    private func encode(
        _ frame: RenderFrame, into target: any MTLTexture
    ) -> (any MTLCommandBuffer)? {
        pass.colorAttachments[0].texture = target
        defer { pass.colorAttachments[0].texture = nil }
        guard let commands = queue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        encoder.setFragmentSamplerState(sampler, index: 0)
        var painter = Painter(encoder: encoder, canvas: frame.canvas, renderer: self)

        if let panel = frame.panel {
            painter.shape(
                panel, radius: Style.panelRadius,
                frame.frosted ? Style.panel : Style.panelWithoutBlur)
        }
        // Before the tiles: a lifted tile's shadow falls over it.
        if let button = frame.quitAll { draw(button, &painter) }
        drawResting(frame.tiles, &painter, debug: frame.debugOverlay)
        // Least emphasised first: a tile growing over its neighbours is drawn above them,
        // its shadow falling on them.
        Self.forEachLifted(frame.tiles) { draw($0, &painter, debug: frame.debugOverlay) }
        // Rings fade with the emphasis, so a selection change cross-fades from tile to tile.
        let accent = ShapeStyle(stroke: SIMD4(frame.accent, 1), width: Style.ringWidth)
        Self.forEachLifted(frame.tiles) { item in
            guard item.emphasis > 0.01 else { return }
            let ring = item.tile.frame.insetBy(dx: -Style.ringOutset, dy: -Style.ringOutset)
            painter.shape(
                ring, radius: Style.tileRadius + Style.ringOutset, accent,
                opacity: item.emphasis)
        }
        encoder.endEncoding()
        return commands
    }

    /// Encodes quads; uniforms go inline (`setVertexBytes`), so nothing the GPU may still be
    /// reading is ever overwritten. Skips re-binding the pipeline, and a shape style, already
    /// bound.
    private struct Painter {
        let encoder: any MTLRenderCommandEncoder
        let canvas: Rect
        let renderer: SwitcherRenderer
        private var pipeline: Pipeline?
        /// The `ShapeStyle` at fragment buffer 1, `nil` once something else is bound there.
        private var boundStyle: ShapeStyle?

        init(encoder: any MTLRenderCommandEncoder, canvas: Rect, renderer: SwitcherRenderer) {
            self.encoder = encoder
            self.canvas = canvas
            self.renderer = renderer
        }

        mutating func shape(_ rect: Rect, radius: Float, _ style: ShapeStyle, opacity: Float = 1) {
            use(.shape)
            if boundStyle != style {
                var style = style
                encoder.setFragmentBytes(&style, length: MemoryLayout<ShapeStyle>.stride, index: 1)
                boundStyle = style
            }
            quad(rect, radius: radius, opacity: opacity)
        }

        /// A soft drop shadow: `rect` is the casting rect grown by `blur`.
        mutating func shadow(_ rect: Rect, radius: Float, blur: Float, opacity: Float) {
            var parameters = SIMD2(blur, opacity)
            use(.shadow)
            encoder.setFragmentBytes(
                &parameters, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            boundStyle = nil
            quad(rect, radius: radius)
        }

        mutating func texture(
            _ texture: any MTLTexture, _ rect: Rect, radius: Float, opacity: Float = 1
        ) {
            use(.texture)
            encoder.setFragmentTexture(texture, index: 0)
            quad(rect, radius: radius, opacity: opacity)
        }

        mutating func closeButton(_ rect: Rect, _ style: CloseStyle) {
            var style = style
            use(.close)
            encoder.setFragmentBytes(&style, length: MemoryLayout<CloseStyle>.stride, index: 1)
            boundStyle = nil
            quad(rect, radius: 0)
        }

        /// `shape` for each of `rects`, in instanced draws.
        mutating func shapes(_ rects: some Sequence<Rect>, radius: Float, _ style: ShapeStyle) {
            use(.shape)
            if boundStyle != style {
                var style = style
                encoder.setFragmentBytes(&style, length: MemoryLayout<ShapeStyle>.stride, index: 1)
                boundStyle = style
            }
            quads(rects, radius: radius)
        }

        /// `closeButton` for each of `rects`, all in `style`, in instanced draws.
        mutating func closeButtons(_ rects: some Sequence<Rect>, _ style: CloseStyle) {
            var style = style
            use(.close)
            encoder.setFragmentBytes(&style, length: MemoryLayout<CloseStyle>.stride, index: 1)
            boundStyle = nil
            quads(rects, radius: 0)
        }

        private mutating func use(_ next: Pipeline) {
            guard next != pipeline else { return }
            pipeline = next
            let state =
                switch next {
                case .shape: renderer.shapePipeline
                case .texture: renderer.texturePipeline
                case .close: renderer.closePipeline
                case .shadow: renderer.shadowPipeline
                }
            encoder.setRenderPipelineState(state)
        }

        private func quad(_ rect: Rect, radius: Float, opacity: Float = 1) {
            guard !rect.isEmpty else { return }
            var uniform = uniform(rect, radius: radius, opacity: opacity)
            encoder.setVertexBytes(&uniform, length: MemoryLayout<QuadUniform>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        /// One instance per rect, as many per draw as `setVertexBytes` takes (4 KB).
        private func quads(_ rects: some Sequence<Rect>, radius: Float) {
            let perDraw = 4096 / MemoryLayout<QuadUniform>.stride
            var batch: [QuadUniform] = []
            swap(&batch, &renderer.instances)
            defer { swap(&batch, &renderer.instances) }
            batch.removeAll(keepingCapacity: true)
            for rect in rects where !rect.isEmpty {
                batch.append(uniform(rect, radius: radius, opacity: 1))
                if batch.count == perDraw { draw(&batch) }
            }
            draw(&batch)
        }

        private func draw(_ batch: inout [QuadUniform]) {
            guard !batch.isEmpty else { return }
            batch.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                encoder.setVertexBytes(base, length: bytes.count, index: 0)
            }
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.count)
            batch.removeAll(keepingCapacity: true)
        }

        private func uniform(_ rect: Rect, radius: Float, opacity: Float) -> QuadUniform {
            let local = Rect(origin: rect.origin - canvas.origin, size: rect.size)
            return QuadUniform(
                rect: local, viewport: canvas.size, opacity: opacity, cornerRadius: radius)
        }
    }

    private static func pipeline(
        _ device: any MTLDevice, _ library: any MTLLibrary, fragment: String
    ) throws -> any MTLRenderPipelineState {
        guard let vertexFunction = library.makeFunction(name: "quad_vertex"),
            let fragmentFunction = library.makeFunction(name: fragment)
        else { throw RendererError.unavailable(fragment) }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        if let attachment = descriptor.colorAttachments[0] {
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = true
            // Premultiplied alpha throughout.
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// The renderer's pipelines, by fragment shader.
private enum Pipeline { case shape, texture, close, shadow }

/// Fill and inner stroke of a rounded rect, premultiplied RGBA. Matches `struct Shape`.
private struct ShapeStyle: Equatable {
    var fill: SIMD4<Float> = .zero
    var stroke: SIMD4<Float> = .zero
    var strokeWidth: Float = 0

    init(fill: SIMD4<Float> = .zero, stroke: SIMD4<Float> = .zero, width: Float = 0) {
        self.fill = fill
        self.stroke = stroke
        self.strokeWidth = width
    }
}

/// A traffic-light close button: opaque fill and rim, and the "×" glyph's visibility (0…1).
/// Matches `struct Close`.
private struct CloseStyle {
    var fill: SIMD4<Float>
    var rim: SIMD4<Float>
    var glyph: Float
}

// MARK: - Drawing

extension SwitcherRenderer {
    /// The tiles at rest, layer by layer: the same pixels as tile by tile, since they don't
    /// overlap, with one pipeline change per layer instead of per quad.
    private func drawResting(_ tiles: [RenderTile], _ painter: inout Painter, debug: Bool) {
        let resting = tiles.lazy.filter { $0.emphasis == 0 }
        painter.shapes(resting.map(\.tile.frame), radius: Style.tileRadius, Style.plate)
        for item in resting { picture(item, &painter) }
        painter.shapes(resting.map(\.tile.frame), radius: Style.tileRadius, Style.hairline)
        for item in resting { label(item, &painter) }
        let idle = CloseStyle(fill: Style.closeIdle, rim: Style.closeIdleRim, glyph: 0)
        painter.closeButtons(resting.filter { !$0.closeHovered }.map(\.tile.closeButton), idle)
        for item in resting where item.closeHovered { closeButton(item, &painter) }
        guard debug else { return }
        for item in resting { outline(item, &painter) }
    }

    private func draw(_ button: QuitAllButton, _ painter: inout Painter) {
        let rect = button.rect
        let style =
            button.armed
            ? Style.quitAllArmed : button.hovered ? Style.quitAllHovered : Style.quitAll
        painter.shape(rect, radius: rect.height / 2, style)
        if let glyph = button.glyph {
            let side = rect.height * 0.5
            painter.texture(
                glyph, Rect(origin: rect.center - side / 2, size: SIMD2(side, side)), radius: 0,
                opacity: button.armed || button.hovered ? 1 : 0.7)
        }
        guard let caption = button.caption else { return }
        let height: Float = 14
        let width = height * Float(caption.width) / Float(max(1, caption.height))
        painter.texture(
            caption,
            Rect(
                x: rect.minX - 10 - width, y: rect.center.y - height / 2, width: width,
                height: height),
            radius: 0)
    }

    /// One lifted tile, whole: shadow, plate, picture, hairline, label, close button.
    private func draw(_ item: RenderTile, _ painter: inout Painter, debug: Bool) {
        let tile = item.tile
        let casting = tile.frame.insetBy(dx: -Style.shadowBlur, dy: -Style.shadowBlur)
        painter.shadow(
            Rect(origin: casting.origin + SIMD2(0, Style.shadowDrop), size: casting.size),
            radius: Style.tileRadius, blur: Style.shadowBlur,
            opacity: Style.shadowOpacity * item.emphasis)
        painter.shape(tile.frame, radius: Style.tileRadius, Style.plate)
        picture(item, &painter)
        painter.shape(tile.frame, radius: Style.tileRadius, Style.hairline)
        label(item, &painter)
        closeButton(item, &painter)
        if debug { outline(item, &painter) }
    }

    /// The thumbnail at its own aspect — a window clamped by the layout is letterboxed, never
    /// stretched — or else the app icon.
    private func picture(_ item: RenderTile, _ painter: inout Painter) {
        if let thumbnail = item.thumbnail {
            painter.texture(
                thumbnail, Self.thumbnailRect(item, thumbnail), radius: Style.tileRadius)
        } else if let icon = item.icon {
            painter.texture(icon, item.tile.iconRect, radius: 0)
        }
    }

    private static func thumbnailRect(_ item: RenderTile, _ thumbnail: any MTLTexture) -> Rect {
        item.tile.frame.fitting(
            aspectRatio: Float(thumbnail.width) / Float(max(1, thumbnail.height)))
    }

    private func label(_ item: RenderTile, _ painter: inout Painter) {
        guard let label = item.label else { return }
        let aspect = Float(label.width) / Float(max(1, label.height))
        painter.texture(label, item.tile.labelRect(aspect: aspect), radius: 0)
    }

    private func closeButton(_ item: RenderTile, _ painter: inout Painter) {
        let mix = SIMD4<Float>(repeating: item.emphasis)
        painter.closeButton(
            item.tile.closeButton,
            CloseStyle(
                fill: simd_mix(Style.closeIdle, Style.closeRed, mix),
                rim: simd_mix(Style.closeIdleRim, Style.closeRedRim, mix),
                glyph: item.closeHovered ? 1 : 0))
    }

    /// Lab: the tile frame in magenta, the drawn picture in green.
    private func outline(_ item: RenderTile, _ painter: inout Painter) {
        let drawn =
            item.thumbnail.map { Self.thumbnailRect(item, $0) }
            ?? (item.icon == nil ? item.tile.frame : item.tile.iconRect)
        painter.shape(item.tile.frame, radius: 0, ShapeStyle(stroke: SIMD4(1, 0, 1, 1), width: 1))
        painter.shape(drawn, radius: 0, ShapeStyle(stroke: SIMD4(0, 1, 0, 1), width: 1))
    }

    /// Calls `body` with each lifted tile (emphasis above 0), least lifted first and in index
    /// order among equals — a stable sort, without the array: a frame has a few lifted tiles.
    private static func forEachLifted(_ tiles: [RenderTile], _ body: (RenderTile) -> Void) {
        var last: (emphasis: Float, index: Int) = (0, -1)
        while true {
            var next: Int?
            for index in tiles.indices {
                let emphasis = tiles[index].emphasis
                guard emphasis > 0, (emphasis, index) > last else { continue }
                if let best = next, (tiles[best].emphasis, best) < (emphasis, index) { continue }
                next = index
            }
            guard let next else { return }
            body(tiles[next])
            last = (tiles[next].emphasis, next)
        }
    }
}

extension SwitcherRenderer {
    fileprivate static let shaders = """
        #include <metal_stdlib>
        using namespace metal;

        struct Quad { float2 center; float2 halfSize; float2 halfPoints; float opacity;
                      float radius; };
        struct Shape { float4 fill; float4 stroke; float strokeWidth; };
        struct Close { float4 fill; float4 rim; float glyph; };
        struct VOut { float4 position [[position]]; float2 local; float2 uv;
                      float2 halfPoints; float opacity; float radius; };

        constant float2 kCorners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1),
                                        float2(1, 1) };

        // One quad per instance: a single draw covers a whole layer of identical shapes.
        vertex VOut quad_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                constant Quad* quads [[buffer(0)]]) {
            Quad q = quads[iid];
            float2 corner = kCorners[vid];
            VOut out;
            out.position = float4(q.center + corner * q.halfSize, 0, 1);
            out.local = corner;
            out.uv = float2(corner.x, -corner.y) * 0.5 + 0.5;  // texture row 0 at the top
            out.halfPoints = q.halfPoints;
            out.opacity = q.opacity;
            out.radius = q.radius;
            return out;
        }

        // Signed distance to a rounded rect, in points: round corners on any aspect.
        static float roundedRect(float2 local, float2 halfPoints, float radius) {
            float2 d = abs(local * halfPoints) - (halfPoints - radius);
            return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - radius;
        }

        fragment float4 shape_fragment(VOut in [[stage_in]], constant Shape& s [[buffer(1)]]) {
            float dist = roundedRect(in.local, in.halfPoints, in.radius);
            float aa = max(fwidth(dist), 1e-4);
            float inside = 1.0 - smoothstep(-aa, aa, dist);
            float band = inside * smoothstep(-s.strokeWidth - aa, -s.strokeWidth + aa, dist);
            float4 color = s.stroke * band + s.fill * inside * (1.0 - s.stroke.a * band);
            return color * in.opacity;
        }

        // Textures are premultiplied: scale the whole colour, never rgb alone.
        fragment float4 texture_fragment(VOut in [[stage_in]],
                                         texture2d<float> image [[texture(0)]],
                                         sampler smp [[sampler(0)]]) {
            float mask = 1.0;
            if (in.radius > 0) {
                float dist = roundedRect(in.local, in.halfPoints, in.radius);
                float aa = max(fwidth(dist), 1e-4);
                mask = 1.0 - smoothstep(-aa, aa, dist);
            }
            return image.sample(smp, in.uv) * (mask * in.opacity);
        }

        // A window's close button: a disc with a hairline rim; the dark "×" shows on hover.
        fragment float4 close_fragment(VOut in [[stage_in]], constant Close& c [[buffer(1)]]) {
            float2 p = in.local;
            float r = length(p);
            float aa = fwidth(r) + 1e-4;
            float disc = 1.0 - smoothstep(1.0 - aa, 1.0, r);
            float rim = smoothstep(0.86 - aa, 0.86 + aa, r);
            float4 color = mix(c.fill, c.rim, rim);
            float diagonal = min(abs(p.x - p.y), abs(p.x + p.y)) * 0.70710678;
            float arms = 1.0 - smoothstep(0.40 - aa, 0.40 + aa, max(abs(p.x), abs(p.y)));
            float caa = fwidth(diagonal) + 1e-4;
            float cross = (1.0 - smoothstep(0.08 - caa, 0.08 + caa, diagonal)) * arms * c.glyph;
            color = mix(color, float4(0.30, 0.0, 0.0, 1.0), cross * 0.85);
            return color * (disc * in.opacity);
        }

        // A soft shadow: the quad is the casting rect grown by the blur on every side.
        fragment float4 shadow_fragment(VOut in [[stage_in]],
                                        constant float2& params [[buffer(1)]]) {
            float blur = params.x;
            float2 p = in.local * in.halfPoints;
            float2 d = abs(p) - (in.halfPoints - blur - in.radius);
            float dist = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - in.radius;
            float a = params.y * (1.0 - smoothstep(-blur * 0.3, blur, dist)) * in.opacity;
            return float4(0.0, 0.0, 0.0, a);
        }
        """
}
