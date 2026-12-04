import AppKit
import CoreGraphics
import Observation

/// Tracks connected displays and keeps one controller per display.
@MainActor
@Observable
final class DisplayManager {
    private(set) var displays: [DisplayController] = []

    init() {
        reload()
        // The manager lives as long as the app: its observers are never removed.
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        let ids = Displays.activeIDs()
        let known = displays

        displays = ids.map { id in
            if let existing = known.first(where: { $0.id == id }) {
                existing.reload()
                return existing
            }
            return DisplayController(id: id)
        }
        // Left to right, as arranged in System Settings.
        .sorted { ($0.origin.x, $0.origin.y) < ($1.origin.x, $1.origin.y) }
    }

    func makeMain(_ display: DisplayController) {
        Displays.makeMain(display.id)
        reload()
    }
}
