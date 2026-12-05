import Design
import SwiftUI

/// The menu's displays, one section each between hairlines, read again each time the menu opens.
package struct DisplayList: View {
    let manager: DisplayManager
    /// The menu is open: while it is, the sliders follow the brightness keys macOS handles itself (built-in panel,
    /// Apple displays).
    let isOpen: Bool
    /// Between the panel's edges and the sections.
    let margin: CGFloat

    package init(manager: DisplayManager, isOpen: Bool, margin: CGFloat) {
        self.manager = manager
        self.isOpen = isOpen
        self.margin = margin
    }

    package var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(manager.displays) { display in
                    if display !== manager.displays.first {
                        Hairline()
                            .padding(.horizontal, margin)
                    }
                    DisplayCard(display: display, showsMainControl: manager.displays.count > 1) {
                        manager.makeMain(display)
                    }
                    .padding(.horizontal, margin)
                    .padding(.vertical, 14)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .task(id: isOpen) {
            guard isOpen else { return }
            manager.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                manager.followSystemBrightness()
            }
        }
    }
}
