import CoreGraphics
import Testing

@testable import Capture

@MainActor
@Suite("Toolbar")
struct ToolbarTests {
    let size = CGSize(width: 208, height: 36)

    @Test("centered under the icon, just below the menu bar")
    func underIcon() {
        let screen = CGRect(x: 0, y: 0, width: 2376, height: 1536)
        // A menu bar 37 pt tall; the icon at x 1500…1530.
        let icon = CGRect(x: 1500, y: 1536 - 37, width: 30, height: 37)
        let origin = CaptureOverlay.toolbarOrigin(below: icon, in: screen, size: size)
        #expect(origin == CGPoint(x: 1411, y: 43))
    }

    @Test("kept inside the screen when the icon is near its edge")
    func clamped() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let icon = CGRect(x: 1700, y: 1117 - 24, width: 24, height: 24)
        let origin = CaptureOverlay.toolbarOrigin(below: icon, in: screen, size: size)
        #expect(origin.x == CGFloat(1728 - 208 - 8))
        #expect(origin.y == 30)
    }

    @Test("the pointer's place on the bar tells the tool, the gaps going to the nearest")
    func toolUnderPointer() {
        // 6 pt of padding, then five 36 pt buttons 4 pt apart.
        #expect(CaptureToolbar.tool(atX: 1, width: 208) == .select)
        #expect(CaptureToolbar.tool(atX: 24, width: 208) == .select)
        #expect(CaptureToolbar.tool(atX: 43, width: 208) == .select)
        #expect(CaptureToolbar.tool(atX: 45, width: 208) == .arrow)
        #expect(CaptureToolbar.tool(atX: 104, width: 208) == .blackout)
        #expect(CaptureToolbar.tool(atX: 207, width: 208) == .highlight)
        #expect(CaptureToolbar.buttonCenter(of: .select, width: 208) == 24)
        #expect(CaptureToolbar.buttonCenter(of: .blackout, width: 208) == 104)
    }

    @Test("the hint sits under the hovered button, above it when the toolbar is at the bottom")
    func hint() {
        let screen = CGSize(width: 1728, height: 1117)
        let hint = CGSize(width: 90, height: 24)
        let top = CGRect(x: 1000, y: 30, width: 208, height: 36)
        #expect(CaptureOverlay.hintOrigin(size: hint, under: .blackout, toolbar: top, in: screen) == CGPoint(x: 1059, y: 72))
        let bottom = CGRect(x: 760, y: 1117 - 36 - 28, width: 208, height: 36)
        #expect(CaptureOverlay.hintOrigin(size: hint, under: .select, toolbar: bottom, in: screen).y == CGFloat(1053 - 6 - 24))
        // Near the right edge, kept on the screen.
        let edge = CGRect(x: 1512, y: 30, width: 208, height: 36)
        #expect(CaptureOverlay.hintOrigin(size: hint, under: .highlight, toolbar: edge, in: screen).x == CGFloat(1728 - 90 - 8))
    }

    @Test("without the icon, centered near the bottom of the screen")
    func withoutIcon() {
        let origin = CaptureOverlay.toolbarOrigin(atBottomOf: CGSize(width: 1728, height: 1117), size: size)
        #expect(origin == CGPoint(x: 760, y: 1117 - 36 - 28))
    }

    @Test("on a screen away from the origin, from that screen's top-left corner")
    func secondScreen() {
        // Left of the main screen, and higher up.
        let screen = CGRect(x: -2560, y: 200, width: 2560, height: 1440)
        let icon = CGRect(x: -1000, y: 1640 - 24, width: 30, height: 24)
        let origin = CaptureOverlay.toolbarOrigin(below: icon, in: screen, size: size)
        #expect(origin == CGPoint(x: 1471, y: 30))
    }
}
