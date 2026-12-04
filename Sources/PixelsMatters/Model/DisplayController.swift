import CoreGraphics
import Foundation
import Observation
import os

/// State and actions for one display.
@MainActor
@Observable
final class DisplayController: Identifiable {
    let id: CGDirectDisplayID
    let isBuiltin: Bool
    private(set) var name: String
    private(set) var isMain = false
    private(set) var origin: CGPoint = .zero

    init(id: CGDirectDisplayID) {
        let isBuiltin = CGDisplayIsBuiltin(id) != 0
        self.id = id
        self.isBuiltin = isBuiltin
        self.name = Displays.name(of: id)
        reload()
    }

    // MARK: Refresh

    /// Re-reads what a reconfiguration can change: the name and the arrangement.
    func reload() {
        name = Displays.name(of: id)
        isMain = CGDisplayIsMain(id) != 0
        origin = CGDisplayBounds(id).origin
    }
}
