import AppKit
import SwiftUI

// The look of Cadreur, the other Evariops menu bar app, restated for SwiftUI: its type roles, set in the system
// fonts, and its panel colors.

extension Font {
    /// For the names of displays.
    package static func display(_ size: CGFloat, weight: Weight = .medium) -> Font {
        .system(size: size, weight: weight)
    }

    /// For the words of the interface.
    package static func sans(_ size: CGFloat, weight: Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// For values and section labels.
    package static func mono(_ size: CGFloat, weight: Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Cadreur's panel colors in dark mode, with light counterparts. Surfaces are translucent, over the panel's glass.
package enum Palette {
    package static let text = Color(light: 0x1D222B, dark: 0xE8EDF4)
    package static let secondary = Color(light: 0x444D5C, dark: 0xB4BDCB)
    package static let muted = Color(light: 0x5F6979, dark: 0x9AA4B4)

    package static let hairline = Color.primary.opacity(0.1)
    /// Buttons and tiles, a little lighter than the panel.
    package static let raised = Color.primary.opacity(0.08)
    package static let raisedEdge = Color.primary.opacity(0.12)
    /// Choices, a little darker than the panel.
    package static let well = Color(light: 0x000000, dark: 0x000000, lightOpacity: 0.05, darkOpacity: 0.16)
    package static let wellEdge = Color.primary.opacity(0.14)

    package static let accent = Color(light: 0x0A6FDE, dark: 0x0A84FF)
    package static let live = Color(light: 0x1E9E46, dark: 0x30D158)
    package static let amber = Color(light: 0xB7791F, dark: 0xFFC23D)
    package static let danger = Color(light: 0xD93848, dark: 0xFF4D5E)
}

private extension Color {
    init(light: UInt32, dark: UInt32, lightOpacity: Double = 1, darkOpacity: Double = 1) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (rgb, alpha) = isDark ? (dark, darkOpacity) : (light, lightOpacity)
            return NSColor(
                srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255,
                green: CGFloat(rgb >> 8 & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}
