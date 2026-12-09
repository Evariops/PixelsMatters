import CoreGraphics
import Foundation

/// The tools of the capture overlay. Selecting an area is the only one that captures: the
/// others mark up the frozen screen first.
enum Tool: CaseIterable, Identifiable, Sendable {
    case select, arrow, blur, text, highlight

    var id: Self { self }

    var name: String {
        switch self {
        case .select: String(localized: "Select and capture")
        case .arrow: String(localized: "Arrow")
        case .blur: String(localized: "Blur")
        case .text: String(localized: "Text")
        case .highlight: String(localized: "Highlight")
        }
    }

    var symbol: String {
        switch self {
        case .select: "viewfinder"
        case .arrow: "arrow.up.right"
        case .blur: "eye.slash"
        case .text: "textformat"
        case .highlight: "highlighter"
        }
    }

    /// The letter that picks it: as typed on a Latin layout, wherever the layout puts it (A is
    /// where Q is on QWERTY, on AZERTY); on another layout, the letter of its Latin fallback.
    var key: Character {
        switch self {
        case .select: "s"
        case .arrow: "a"
        case .blur: "b"
        case .text: "t"
        case .highlight: "h"
        }
    }

    init?(key: Character) {
        guard let tool = Self.allCases.first(where: { $0.key == Character(key.lowercased()) }) else { return nil }
        self = tool
    }
}

/// A mark on one screen, in its points from the top-left corner, like `Selection`.
enum Annotation: Equatable, Sendable {
    case arrow(from: CGPoint, to: CGPoint)
    case blur(CGRect)
    case highlight(CGRect)
    /// `origin`: the top-left corner of the text's first line.
    case text(String, origin: CGPoint)

    /// Draws nothing: a drag back to where it started, an area narrower than a pixel. Dropped
    /// rather than kept as a mark ⌘Z would seem to do nothing for.
    var isEmpty: Bool {
        switch self {
        case let .arrow(from, to): hypot(to.x - from.x, to.y - from.y) < Selection.dragThreshold
        case let .blur(rect), let .highlight(rect): rect.isEmpty
        case let .text(string, _): string.isEmpty
        }
    }
}
