import simd

/// Layout tunables, in points.
struct LayoutConfig: Equatable, Sendable {
    /// Smallest margin between the screen edge and the tile block. The layout uses 6 % of
    /// the short side when larger. Kept above `panelPadding` so the card floats on the desktop.
    var minimumInset: Float
    var spacing: Float
    /// Cap on the thumbnail height, so a handful of windows doesn't fill the screen: this
    /// many points, or `maxThumbnailFraction` of the viewport height on a larger screen.
    var maxThumbnailHeight: Float
    var maxThumbnailFraction: Float = 0.2
    /// Window aspect ratios are clamped into this range; the texture is letterboxed inside.
    var aspectRange: ClosedRange<Float>
    /// Margin between the tile block and the edge of the card drawn behind it.
    var panelPadding: Float
    /// Room added at the bottom of the card for its footer, the "Quit All" button in its
    /// bottom-right corner; 0 for no footer.
    var footerHeight: Float

    init(
        minimumInset: Float = 48, spacing: Float = 16, maxThumbnailHeight: Float = 240,
        aspectRange: ClosedRange<Float> = 0.5...2.4, panelPadding: Float = 24,
        footerHeight: Float = 0
    ) {
        self.minimumInset = minimumInset
        self.spacing = spacing
        self.maxThumbnailHeight = maxThumbnailHeight
        self.aspectRange = aspectRange
        self.panelPadding = panelPadding
        self.footerHeight = footerHeight
    }

    static let `default` = LayoutConfig()
}

/// One window's place on screen: the thumbnail and the header strip above it.
struct Tile: Equatable, Sendable {
    /// The thumbnail area, at the window's (clamped) aspect ratio.
    var frame: Rect
    /// The strip above the thumbnail: close button, then the app icon and title.
    var header: Rect

    init(frame: Rect, header: Rect) {
        self.frame = frame
        self.header = header
    }

    /// Thumbnail and header together — the clickable area.
    var bounds: Rect { frame.union(header) }

    /// The close button at the header's left edge, sized like a window's traffic light.
    var closeButton: Rect {
        let side: Float = 13
        return Rect(
            x: header.minX + 2, y: header.minY + (header.height - side) * 0.5,
            width: side, height: side)
    }

    /// Where a click counts as hitting the close button: roomier than the button itself.
    var closeHitArea: Rect { closeButton.insetBy(dx: -5, dy: -5) }

    /// The tile grown by `scale` about the thumbnail's center, its header still on top — how
    /// the selected tile is drawn.
    func scaled(by scale: Float) -> Tile {
        let size = frame.size * scale
        let scaledFrame = Rect(origin: frame.center - size * 0.5, size: size)
        return Tile(
            frame: scaledFrame,
            header: Rect(
                x: scaledFrame.minX, y: scaledFrame.minY - header.height,
                width: scaledFrame.width, height: header.height))
    }

    /// The header right of the close button, where the icon and title go.
    var labelArea: Rect {
        let left = closeButton.maxX + 7
        return Rect(
            x: left, y: header.minY, width: max(0, header.maxX - left), height: header.height)
    }

    /// The widest label (width / height) that fits at full height: wider labels must be
    /// truncated, not shrunk.
    var labelMaxAspect: Float { labelArea.width / (header.height * Self.labelScale) }

    /// Where the icon + title texture of aspect `aspect` goes, vertically centered.
    func labelRect(aspect: Float) -> Rect {
        let area = labelArea
        guard area.width > 0, aspect > 0 else { return .zero }
        var height = area.height * Self.labelScale
        var width = height * aspect
        if width > area.width {
            height *= area.width / width
            width = area.width
        }
        return Rect(
            x: area.minX, y: area.minY + (area.height - height) * 0.5, width: width,
            height: height)
    }

    private static let labelScale: Float = 0.8

    /// The app icon shown when no thumbnail exists yet: a centered square, in points.
    var iconRect: Rect {
        let side = min(frame.width, frame.height) * 0.45
        return Rect(
            x: frame.center.x - side * 0.5, y: frame.center.y - side * 0.5, width: side,
            height: side)
    }
}

enum Direction: Sendable, Equatable {
    case up, down, left, right
}

/// Justified rows: every thumbnail has the same height and the width of its window's aspect
/// ratio, so it is never letterboxed. Rows are packed greedily, each centered, and the block
/// is centered in the viewport; the row height is the largest that fits.
struct Layout: Equatable, Sendable {
    enum Hit: Equatable, Sendable {
        case closeButton(Int)
        case tile(Int)
        case quitAllButton
        /// Inside the card, between tiles.
        case panel
    }

    var tiles: [Tile]
    /// Index ranges into `tiles`, top to bottom.
    var rows: [Range<Int>]
    /// The card drawn behind the tiles, or `nil` when there are none.
    var panel: Rect?
    /// The footer's round "Quit All" button, in the card's bottom-right corner; `nil` without
    /// a footer.
    var quitAllButton: Rect?

    static let empty = Layout(tiles: [], rows: [], panel: nil)

    /// The "Quit All" button's diameter, in points.
    static let quitAllSide: Float = 28

    init(tiles: [Tile], rows: [Range<Int>], panel: Rect?, quitAllButton: Rect? = nil) {
        self.tiles = tiles
        self.rows = rows
        self.panel = panel
        self.quitAllButton = quitAllButton
    }

    init(aspectRatios: [Float], viewport: Rect, config: LayoutConfig = .default) {
        self = .empty
        update(count: aspectRatios.count, viewport: viewport, config: config) { aspectRatios[$0] }
    }

    /// Lays out `count` tiles again, tile `i` at aspect ratio `aspectRatio(i)`, in this
    /// layout's storage: once it has held as many tiles, a relayout allocates nothing.
    mutating func update(
        count: Int, viewport: Rect, config: LayoutConfig = .default,
        aspectRatio: (Int) -> Float
    ) {
        clear()
        let inset = max(config.minimumInset, min(viewport.width, viewport.height) * 0.06)
        var area = viewport.insetBy(dx: inset, dy: inset)
        // The footer goes under the tiles: the block is laid out above it.
        area.size.y -= config.footerHeight
        guard count > 0, !area.isEmpty else { return }
        let range = config.aspectRange
        func ratio(_ index: Int) -> Float {
            aspectRatio(index).clamped(range.lowerBound, range.upperBound)
        }
        let spacing = config.spacing
        let room = RowRoom(width: area.width, spacing: spacing)
        var widest: Float = 0
        for index in 0..<count { widest = max(widest, ratio(index)) }

        // The fitting height is monotonic in the row height: bisect it.
        var low: Float = 1
        let cap = max(config.maxThumbnailHeight, viewport.height * config.maxThumbnailFraction)
        var high = max(low, min(cap, area.width / widest))
        if Self.packedHeight(count, ratio, height: high, room: room) <= area.height {
            low = high
        }
        for _ in 0..<24 where high - low > 0.25 {
            let mid = (low + high) * 0.5
            let fits = Self.packedHeight(count, ratio, height: mid, room: room) <= area.height
            if fits { low = mid } else { high = mid }
        }
        let height = low.rounded(.down)
        Self.pack(count, ratio, height: height, room: room) { rows.append($0) }
        place(count, ratio, height: height, in: area, spacing: spacing)
        let block = tiles.dropFirst().reduce(tiles[0].bounds) { $0.union($1.bounds) }
        let card = block.insetBy(dx: -config.panelPadding, dy: -config.panelPadding)
        let footer = config.footerHeight
        panel = Rect(origin: card.origin, size: card.size + SIMD2(0, footer))
        guard footer > 0, let panel else { return }
        // Concentric with the card's rounded corner, whose radius is the padding: an even
        // margin all around it.
        let center = SIMD2(panel.maxX, panel.maxY) - config.panelPadding
        quitAllButton = Rect(
            origin: center - Self.quitAllSide / 2,
            size: SIMD2(repeating: Self.quitAllSide))
    }

    /// No tiles and no card, keeping the storage for the next layout.
    mutating func clear() {
        tiles.removeAll(keepingCapacity: true)
        rows.removeAll(keepingCapacity: true)
        panel = nil
        quitAllButton = nil
    }

    /// Appends the tiles of `rows`, each row centered, and the block of rows, in `area`.
    /// `ratio(i)` is tile `i`'s clamped aspect ratio (as in `pack`).
    private mutating func place(
        _ count: Int, _ ratio: (Int) -> Float, height: Float, in area: Rect, spacing: Float
    ) {
        let header = Self.headerHeight(forThumbnail: height)
        let blockHeight =
            Float(rows.count) * (height + header) + Float(rows.count - 1) * spacing
        var y = (area.minY + (area.height - blockHeight) * 0.5).rounded()
        tiles.reserveCapacity(count)
        for row in rows {
            var widths: Float = 0
            for index in row { widths += (ratio(index) * height).rounded() }
            let rowWidth = widths + Float(row.count - 1) * spacing
            var x = (area.minX + (area.width - rowWidth) * 0.5).rounded()
            for index in row {
                let width = (ratio(index) * height).rounded()
                tiles.append(
                    Tile(
                        frame: Rect(x: x, y: y + header, width: width, height: height),
                        header: Rect(x: x, y: y, width: width, height: header)))
                x += width + spacing
            }
            y += height + header + spacing
        }
    }

    /// The header strip grows with the thumbnails, within readable bounds.
    static func headerHeight(forThumbnail height: Float) -> Float {
        (height * 0.16).clamped(18, 28).rounded()
    }

    /// What `point` lands on. The close button wins over its own tile.
    /// `front` (the enlarged, selected tile) is tested first: it overlaps its neighbours.
    func hitTest(_ point: SIMD2<Float>, front: Int? = nil) -> Hit? {
        Self.hitTest(point, tiles: tiles, panel: panel, button: quitAllButton, front: front)
    }

    /// `hitTest` over `tiles` as drawn (the selected one enlarged), with this layout's card
    /// and footer button.
    static func hitTest(
        _ point: SIMD2<Float>, tiles: [Tile], panel: Rect?, button: Rect?, front: Int?
    ) -> Hit? {
        if let front, tiles.indices.contains(front), let hit = hit(point, tiles[front], front) {
            return hit
        }
        for index in tiles.indices where index != front {
            if let hit = hit(point, tiles[index], index) { return hit }
        }
        if button?.contains(point) == true { return .quitAllButton }
        return panel?.contains(point) == true ? .panel : nil
    }

    private static func hit(_ point: SIMD2<Float>, _ tile: Tile, _ index: Int) -> Hit? {
        if tile.closeHitArea.contains(point) { return .closeButton(index) }
        if tile.bounds.contains(point) { return .tile(index) }
        return nil
    }

    /// The tile an arrow key moves to from `index`. Left/right flow across rows like text;
    /// up/down pick the tile of the adjacent row whose center is horizontally nearest.
    func neighbor(of index: Int, _ direction: Direction) -> Int {
        guard tiles.indices.contains(index) else { return index }
        switch direction {
        case .left: return max(index - 1, 0)
        case .right: return min(index + 1, tiles.count - 1)
        case .up, .down:
            guard let row = rows.firstIndex(where: { $0.contains(index) }) else { return index }
            let target = direction == .up ? row - 1 : row + 1
            guard rows.indices.contains(target) else { return index }
            let x = tiles[index].frame.center.x
            return rows[target]
                .min {
                    abs(tiles[$0].frame.center.x - x) < abs(tiles[$1].frame.center.x - x)
                } ?? index
        }
    }

    /// The width rows are packed into, and the gap between tiles.
    private struct RowRoom {
        let width: Float
        let spacing: Float
    }

    /// Greedy rows over `count` tiles, tile `i` of aspect `ratio(i)`: hands each row's index
    /// range to `row`, top to bottom. Closures rather than arrays: nothing to allocate.
    private static func pack(
        _ count: Int, _ ratio: (Int) -> Float, height: Float, room: RowRoom,
        _ row: (Range<Int>) -> Void
    ) {
        let (width, spacing) = (room.width, room.spacing)
        var start = 0
        var rowWidth: Float = 0
        for index in 0..<count {
            let tileWidth = ratio(index) * height
            if index > start, rowWidth + spacing + tileWidth > width {
                row(start..<index)
                start = index
                rowWidth = tileWidth
            } else {
                rowWidth += (index > start ? spacing : 0) + tileWidth
            }
        }
        row(start..<count)
    }

    /// The block's height at thumbnail height `height`: rows are only counted.
    private static func packedHeight(
        _ count: Int, _ ratio: (Int) -> Float, height: Float, room: RowRoom
    ) -> Float {
        var rows = 0
        pack(count, ratio, height: height, room: room) { _ in rows += 1 }
        let count = Float(rows)
        return count * (height + headerHeight(forThumbnail: height)) + (count - 1) * room.spacing
    }
}

/// One quad as the shaders read it — the field order and sizes match `struct Quad` in the
/// renderer's MSL source (32 bytes).
struct QuadUniform: Equatable, Sendable {
    /// Center in normalized device coordinates (−1…1, y up).
    var center: SIMD2<Float>
    /// Half extent in normalized device coordinates.
    var halfSize: SIMD2<Float>
    /// Half extent in points, so corner radii and stroke widths are in real units.
    var halfPoints: SIMD2<Float>
    var opacity: Float
    var cornerRadius: Float

    /// Projects `rect` (points, top-left origin) into a viewport of `viewport` points.
    init(rect: Rect, viewport: SIMD2<Float>, opacity: Float = 1, cornerRadius: Float = 0) {
        let size = simd_max(viewport, SIMD2(1, 1))
        let center = rect.center
        self.center = SIMD2(center.x / size.x * 2 - 1, 1 - center.y / size.y * 2)
        self.halfSize = rect.size / size
        self.halfPoints = rect.size * 0.5
        self.opacity = opacity
        self.cornerRadius = cornerRadius
    }
}
