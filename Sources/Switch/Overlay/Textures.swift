import AppKit
import Metal

/// Bitmaps drawn on the CPU and uploaded as BGRA8 textures with premultiplied alpha — the
/// one format the shaders assume. Thread-safe as long as AppKit drawing stays on the main
/// thread (`appKitTexture`).
enum TextureFactory {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

    /// A texture `draw` paints straight into: the bitmap is the texture's own memory (unified
    /// on Apple silicon), so there is nothing to copy.
    static func texture(
        device: any MTLDevice, width: Int, height: Int, draw: (CGContext) -> Void
    ) -> (any MTLTexture)? {
        let alignment = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
        let bytesPerRow = (width * 4 + alignment - 1) / alignment * alignment
        guard width > 0, height > 0, let space = sRGB,
            let buffer = device.makeBuffer(
                length: bytesPerRow * height, options: .storageModeShared),
            let context = CGContext(
                data: buffer.contents(), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo)
        else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return buffer.makeTexture(
            descriptor: descriptor(width: width, height: height), offset: 0,
            bytesPerRow: bytesPerRow)
    }

    /// An `image` of `side` × `side` pixels in sRGB, drawn once: blitting it is then a plain
    /// copy, where drawing an app's `NSImage` picks a representation, scales it and converts
    /// its colours every time.
    @MainActor
    static func bitmap(_ image: NSImage, side: Int) -> CGImage? {
        guard let space = sRGB,
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: bitmapInfo)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// `image` as a texture: its own bytes when it is already in the shaders' format — as a
    /// capture asked for in sRGB is — or else redrawn into it, colour-converted.
    static func texture(device: any MTLDevice, image: CGImage) -> (any MTLTexture)? {
        if image.bitsPerComponent == 8, image.bitsPerPixel == 32,
            image.bitmapInfo.rawValue == bitmapInfo, image.colorSpace?.name == CGColorSpace.sRGB,
            let data = image.dataProvider?.data,
            CFDataGetLength(data) >= image.bytesPerRow * image.height,
            let bytes = CFDataGetBytePtr(data)
        {
            return upload(
                device: device, width: image.width, height: image.height, bytes: bytes,
                bytesPerRow: image.bytesPerRow)
        }
        return texture(device: device, width: image.width, height: image.height) { context in
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// BGRA, premultiplied: `.bgra8Unorm` as the shaders read it.
    private static let bitmapInfo =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// `bytes` copied into a texture. A linear texture over a buffer takes a plain copy, about
    /// a quarter cheaper than `replace` into the GPU's compressed layout; rows must be
    /// aligned for it.
    private static func upload(
        device: any MTLDevice, width: Int, height: Int, bytes: UnsafeRawPointer, bytesPerRow: Int
    ) -> (any MTLTexture)? {
        let descriptor = descriptor(width: width, height: height)
        if bytesPerRow % device.minimumLinearTextureAlignment(for: .bgra8Unorm) == 0,
            let buffer = device.makeBuffer(
                bytes: bytes, length: bytesPerRow * height, options: .storageModeShared)
        {
            return buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: bytesPerRow)
        }
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes,
            bytesPerRow: bytesPerRow)
        return texture
    }

    private static func descriptor(width: Int, height: Int) -> MTLTextureDescriptor {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        return descriptor
    }

    /// AppKit drawing (text, `NSImage`) into a texture, y up.
    @MainActor
    static func appKitTexture(
        device: any MTLDevice, width: Int, height: Int, draw: () -> Void
    ) -> (any MTLTexture)? {
        texture(device: device, width: width, height: height) { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            draw()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// How many labels and icons one frame may still rasterise (≈ 10 ms each): a cold open
/// drawing them all at once would delay the first frame by hundreds of milliseconds.
struct RasterBudget {
    private var remaining: Int
    private(set) var exhausted = false

    init(_ count: Int) {
        remaining = count
    }

    mutating func take() -> Bool {
        guard remaining > 0 else {
            exhausted = true
            return false
        }
        remaining -= 1
        return true
    }
}

/// App icons, shown in place of a thumbnail not captured yet.
@MainActor
final class IconTextures {
    private let device: any MTLDevice
    private var cache: [ProcessID: (any MTLTexture)?] = [:]
    /// Pixels per point of the screen shown on: a new scale redraws the icons at its size.
    var scale: CGFloat = 2 {
        didSet { if scale != oldValue { cache.removeAll() } }
    }
    /// Shown at up to ≈ 120 pt.
    private var side: Int { Int((128 * scale).rounded()) }

    init(device: any MTLDevice) {
        self.device = device
    }

    /// The cached icon, or a new one while `budget` lasts.
    func icon(for pid: ProcessID, budget: inout RasterBudget) -> (any MTLTexture)? {
        if let cached = cache[pid] { return cached }
        guard budget.take() else { return nil }
        let image = NSRunningApplication(processIdentifier: pid)?.icon
        let side = self.side
        let texture = image.flatMap { image in
            TextureFactory.appKitTexture(device: device, width: side, height: side) {
                image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            }
        }
        cache[pid] = texture
        return texture
    }

    /// Drops the icons of apps that own none of `windows`.
    func retain(appsOf windows: [WindowDescriptor]) {
        cache.dropKeys { pid in !windows.contains { $0.pid == pid } }
    }
}

/// Fixed captions and glyphs (the "Quit All" button's), rasterised once each.
@MainActor
final class CaptionTextures {
    private let device: any MTLDevice
    private var cache: [String: any MTLTexture] = [:]
    /// Pixels per point of the screen shown on: drawn at the size shown (13 pt captions), so
    /// they stay sharp at 1× too. A new scale redraws them.
    var scale: CGFloat = 2 {
        didSet { if scale != oldValue { cache.removeAll() } }
    }

    init(device: any MTLDevice) {
        self.device = device
    }

    /// `text` in `color`, cached by text alone: each caption has one colour.
    func caption(_ text: String, color: NSColor = .white) -> (any MTLTexture)? {
        if let cached = cache[text] { return cached }
        let font = NSFont.systemFont(ofSize: 13 * scale, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let lineHeight = font.ascender - font.descender
        let width = Int((text as NSString).size(withAttributes: attributes).width.rounded(.up))
        let height = Int(lineHeight.rounded(.up))
        let texture = TextureFactory.appKitTexture(device: device, width: width, height: height) {
            (text as NSString)
                .draw(at: NSPoint(x: 0, y: -font.descender), withAttributes: attributes)
        }
        cache[text] = texture
        return texture
    }

    /// The SF Symbol `name` in white, `points` square at this scale.
    func symbol(_ name: String, points: CGFloat = 14) -> (any MTLTexture)? {
        if let cached = cache[name] { return cached }
        let side = Int((points * scale).rounded())
        let configuration =
            NSImage.SymbolConfiguration(
                pointSize: CGFloat(side) * 0.8, weight: .semibold
            )
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return nil }
        let texture = TextureFactory.appKitTexture(device: device, width: side, height: side) {
            let scale = min(CGFloat(side) / image.size.width, CGFloat(side) / image.size.height)
            let drawn = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(
                in: NSRect(
                    x: (CGFloat(side) - drawn.width) / 2, y: (CGFloat(side) - drawn.height) / 2,
                    width: drawn.width, height: drawn.height))
        }
        cache[name] = texture
        return texture
    }
}

/// The header label of each tile — app icon then title, one line, truncated with "…" to the
/// tile width — rasterised once per window and redrawn only when its title or width changes.
@MainActor
final class LabelTextures {
    private struct Entry {
        let text: String
        let maxWidth: Int
        /// `nil` when nothing could be drawn (a tile too narrow): not tried again each frame.
        let texture: (any MTLTexture)?
    }

    /// Pixel metrics of a label ≈ 24 pt high, at one scale.
    private struct Metrics {
        let height: Int
        let iconSide: Int
        let gap: Int
        /// Below this width the title is noise: the icon stays alone.
        let minimumTextWidth: Int
        let font: NSFont
        let attributes: [NSAttributedString.Key: Any]

        init(scale: CGFloat) {
            height = Int((24 * scale).rounded())
            iconSide = Int((22 * scale).rounded())
            gap = Int((5 * scale).rounded())
            minimumTextWidth = Int((30 * scale).rounded())
            font = NSFont.systemFont(ofSize: 13 * scale, weight: .medium)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            attributes = [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
        }
    }

    private let device: any MTLDevice
    private var cache: [WindowID: Entry] = [:]
    /// Each app's icon at `iconSide` pixels, `nil` for an app without one.
    private var appIcons: [ProcessID: CGImage?] = [:]
    /// Pixels per point of the screen shown on: labels are drawn at the size they show, so a
    /// 1× screen gets no 2× bitmap scaled down into aliasing. A new scale redraws them all.
    var scale: CGFloat = 2 {
        didSet {
            guard scale != oldValue else { return }
            metrics = Metrics(scale: scale)
            cache.removeAll()
            appIcons.removeAll()
        }
    }
    private var metrics = Metrics(scale: 2)

    init(device: any MTLDevice) {
        self.device = device
    }

    /// The label at most `maxAspect` (width / height) wide. Past `budget`, the previous label
    /// of this window (or none) stands in until a later frame.
    func label(
        for window: WindowDescriptor, maxAspect: Float, budget: inout RasterBudget
    ) -> (any MTLTexture)? {
        let text = window.label
        let maxWidth = Int(maxAspect * Float(metrics.height))
        let entry = cache[window.id]
        if let entry, entry.text == text, entry.maxWidth == maxWidth { return entry.texture }
        guard budget.take() else { return entry?.texture }
        let texture = render(text, pid: window.pid, maxWidth: maxWidth)
        cache[window.id] = Entry(text: text, maxWidth: maxWidth, texture: texture)
        return texture
    }

    /// Drops the labels of windows not in `ids`, and the icons of apps owning none of
    /// `windows`.
    func retain(_ ids: Set<WindowID>, appsOf windows: [WindowDescriptor]) {
        cache.dropKeys { !ids.contains($0) }
        appIcons.dropKeys { pid in !windows.contains { $0.pid == pid } }
    }

    private func render(_ text: String, pid: ProcessID, maxWidth: Int) -> (any MTLTexture)? {
        let (height, iconSide, attributes) = (metrics.height, metrics.iconSide, metrics.attributes)
        let icon = maxWidth >= iconSide ? appIcon(pid) : nil
        let textX = icon == nil ? 0 : iconSide + metrics.gap
        let measured = Int((text as NSString).size(withAttributes: attributes).width.rounded(.up))
        let room = maxWidth - textX
        let textWidth = room >= metrics.minimumTextWidth ? min(measured, room) : 0
        let width = textWidth > 0 ? textX + textWidth : (icon == nil ? 0 : iconSide)
        let lineHeight = metrics.font.ascender - metrics.font.descender
        return TextureFactory.appKitTexture(device: device, width: width, height: height) {
            if let icon {
                NSGraphicsContext.current?.cgContext
                    .draw(
                        icon,
                        in: CGRect(
                            x: 0, y: (height - iconSide) / 2, width: iconSide, height: iconSide))
            }
            (text as NSString)
                .draw(
                    in: NSRect(
                        x: CGFloat(textX), y: (CGFloat(height) - lineHeight) / 2,
                        width: CGFloat(textWidth), height: lineHeight + 2),
                    withAttributes: attributes)
        }
    }

    private func appIcon(_ pid: ProcessID) -> CGImage? {
        if let icon = appIcons[pid] { return icon }
        let side = metrics.iconSide
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
            .flatMap { TextureFactory.bitmap($0, side: side) }
        appIcons[pid] = .some(icon)
        return icon
    }
}

extension Dictionary {
    /// Removes the entries whose key matches, allocating only when there is one.
    mutating func dropKeys(where shouldDrop: (Key) -> Bool) {
        guard keys.contains(where: shouldDrop) else { return }
        self = filter { !shouldDrop($0.key) }
    }
}
