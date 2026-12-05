import Testing

@testable import Switch

@Suite("Layout")
struct LayoutTests {
    private func layout(_ ratios: [Float], viewport: Rect = screen) -> Layout {
        Layout(aspectRatios: ratios, viewport: viewport)
    }

    @Test("no windows, no tiles, no card")
    func empty() {
        #expect(layout([]) == .empty)
        #expect(layout([1.6], viewport: Rect(x: 0, y: 0, width: 50, height: 50)) == .empty)
    }

    @Test("each thumbnail has its window's aspect ratio, clamped to the allowed range")
    func aspect() {
        let ratios: [Float] = [1.6, 0.5625, 2.33, 1, 0.33, 4]
        let tiles = layout(ratios).tiles
        let expected: [Float] = [1.6, 0.5625, 2.33, 1, 0.5, 2.4]
        for (tile, ratio) in zip(tiles, expected) {
            #expect(near(tile.frame.width, tile.frame.height * ratio))
        }
    }

    @Test("all rows share one thumbnail height, capped for a few windows")
    func height() {
        let few = layout([1.6, 1.6])
        #expect(few.tiles.allSatisfy { $0.frame.height == LayoutConfig.default.maxThumbnailHeight })
        // A tall screen raises the cap with it.
        let tall = layout([1.6, 1.6], viewport: Rect(x: 0, y: 0, width: 3840, height: 2160))
        #expect(tall.tiles.allSatisfy { $0.frame.height == 432 })
        let many = layout(Array(repeating: 1.6, count: 30))
        let heights = Set(many.tiles.map(\.frame.height))
        #expect(heights.count == 1)
        #expect(many.rows.count > 1)
    }

    @Test("tiles stay inside the viewport margin and never overlap")
    func containment() {
        let result = layout((0..<25).map { Float($0 % 5) * 0.4 + 0.6 })
        let inset = LayoutConfig.default.minimumInset
        for tile in result.tiles {
            #expect(
                tile.bounds.minX >= inset - 0.5 && tile.bounds.maxX <= screen.maxX - inset + 0.5)
            #expect(
                tile.bounds.minY >= inset - 0.5 && tile.bounds.maxY <= screen.maxY - inset + 0.5)
        }
        for (i, a) in result.tiles.enumerated() {
            for b in result.tiles[(i + 1)...] {
                let overlapX = a.bounds.minX < b.bounds.maxX && b.bounds.minX < a.bounds.maxX
                let overlapY = a.bounds.minY < b.bounds.maxY && b.bounds.minY < a.bounds.maxY
                #expect(!(overlapX && overlapY))
            }
        }
    }

    @Test("rows are centered horizontally and the block vertically")
    func centering() throws {
        let result = layout([1.6, 1, 0.75, 2, 1.3, 1.6, 0.6])
        for row in result.rows {
            let left = result.tiles[row.first!].bounds.minX
            let right = result.tiles[row.last!].bounds.maxX
            #expect(near((left + right) / 2, screen.center.x))
        }
        let top = result.tiles.map(\.bounds.minY).min()!
        let bottom = result.tiles.map(\.bounds.maxY).max()!
        #expect(near((top + bottom) / 2, screen.center.y))
        let panel = try #require(result.panel)
        #expect(near(panel.center.x, screen.center.x) && near(panel.center.y, screen.center.y))
    }

    @Test("the header sits on the thumbnail, same width, with the close button at its left")
    func header() {
        let tile = layout([1.6]).tiles[0]
        #expect(tile.header.maxY == tile.frame.minY)
        #expect(tile.header.minX == tile.frame.minX && tile.header.width == tile.frame.width)
        #expect(
            tile.closeButton.minX >= tile.frame.minX && tile.closeButton.minX < tile.frame.minX + 4)
        #expect(tile.closeButton.width == tile.closeButton.height)
        let label = tile.labelRect(aspect: 8)
        #expect(label.minX > tile.closeButton.maxX && label.maxX <= tile.frame.maxX)
        #expect(label.minY >= tile.header.minY && label.maxY <= tile.header.maxY)
    }

    @Test("a scaled tile grows about its thumbnail's center and keeps its header on top")
    func scaled() {
        let tile = layout([1.6]).tiles[0]
        let grown = tile.scaled(by: 1.05)
        #expect(grown.frame.center == tile.frame.center)
        #expect(near(grown.frame.width, tile.frame.width * 1.05, 0.01))
        #expect(grown.header.maxY == grown.frame.minY)
        #expect(grown.header.height == tile.header.height)
        #expect(grown.header.width == grown.frame.width)
    }

    @Test("the close button's hit area is roomier than the button")
    func closeHitArea() {
        let tile = layout([1.6]).tiles[0]
        #expect(tile.closeHitArea.width > tile.closeButton.width)
        #expect(tile.closeHitArea.center == tile.closeButton.center)
    }

    @Test("the fallback icon is square in points and centered on the thumbnail")
    func icon() {
        let tile = layout([2.2]).tiles[0]
        #expect(tile.iconRect.width == tile.iconRect.height)
        #expect(tile.iconRect.center == tile.frame.center)
    }

    @Test("a click resolves to the close button, then the tile (header included), then the card")
    func hitTest() {
        let result = layout([1.6, 1.6, 1.6])
        let tile = result.tiles[1]
        #expect(result.hitTest(tile.closeButton.center) == .closeButton(1))
        #expect(result.hitTest(tile.frame.center) == .tile(1))
        #expect(result.hitTest(SIMD2(tile.header.maxX - 2, tile.header.center.y)) == .tile(1))
        let gap = SIMD2((result.tiles[0].frame.maxX + tile.frame.minX) / 2, tile.frame.center.y)
        #expect(result.hitTest(gap) == .panel)
        #expect(result.hitTest(SIMD2(1, 1)) == nil)
    }

    @Test("an enlarged front tile wins where it overlaps a neighbour")
    func frontTileWins() {
        var result = layout([1.6, 1.6])
        let left = result.tiles[0]
        result.tiles[0] = left.scaled(by: 1.3)  // now spills over tile 1
        let overlap = SIMD2(result.tiles[0].frame.maxX - 2, left.frame.center.y)
        #expect(result.tiles[1].bounds.contains(overlap))
        #expect(result.hitTest(overlap, front: 0) == .tile(0))
    }

    @Test("left and right flow across rows; up and down pick the nearest tile of the next row")
    func navigation() {
        let result = layout(Array(repeating: 1.6, count: 7))
        #expect(result.rows.count >= 2)
        let firstRow = result.rows[0]
        let last = firstRow.last!
        #expect(result.neighbor(of: last, .right) == last + 1)
        #expect(result.neighbor(of: last + 1, .left) == last)
        #expect(result.neighbor(of: 0, .left) == 0)
        #expect(result.neighbor(of: 6, .right) == 6)
        #expect(result.neighbor(of: 0, .up) == 0)
        let below = result.neighbor(of: firstRow.first!, .down)
        #expect(result.rows[1].contains(below))
        let x = result.tiles[firstRow.first!].frame.center.x
        let nearest = result.rows[1]
            .min {
                abs(result.tiles[$0].frame.center.x - x) < abs(result.tiles[$1].frame.center.x - x)
            }
        #expect(below == nearest)
        #expect(result.neighbor(of: below, .up) == firstRow.first!)
    }

    @Test("a footer puts the Quit All button in the card's corner, concentric, under the tiles")
    func footer() throws {
        let config = LayoutConfig(footerHeight: 26)
        let result = Layout(
            aspectRatios: [1.6, 0.6, 2.2, 1.0, 1.3], viewport: screen, config: config)
        let button = try #require(result.quitAllButton)
        let panel = try #require(result.panel)
        let block = result.tiles.dropFirst().reduce(result.tiles[0].bounds) { $0.union($1.bounds) }
        #expect(button.size == SIMD2(repeating: Layout.quitAllSide))
        #expect(button.center == SIMD2(panel.maxX, panel.maxY) - config.panelPadding)
        #expect(button.minY >= block.maxY + 8)
        #expect(panel.union(button) == panel && screen.union(panel) == screen)
        #expect(result.hitTest(button.center) == .quitAllButton)
        #expect(Layout(aspectRatios: [1.6], viewport: screen).quitAllButton == nil)
    }
}
