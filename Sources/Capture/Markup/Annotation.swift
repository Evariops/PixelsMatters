import CoreGraphics

/// The tools of the capture overlay. Selecting an area is the only one that captures: the
/// others mark up the frozen screen first.
enum Tool: CaseIterable, Identifiable, Sendable {
    case select, arrow, blur, text, highlight

    var id: Self { self }

    var name: String {
        switch self {
        case .select: "Select and capture"
        case .arrow: "Arrow"
        case .blur: "Blur"
        case .text: "Text"
        case .highlight: "Highlight"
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

    /// The letter that picks it, whatever the keyboard layout.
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
}
