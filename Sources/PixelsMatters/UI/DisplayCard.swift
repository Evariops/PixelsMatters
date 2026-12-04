import SwiftUI

struct DisplayCard: View {
    let display: DisplayController
    let showsMainControl: Bool
    let makeMain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: display.isBuiltin ? "laptopcomputer" : "display")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(display.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 6)
            if showsMainControl {
                // Filled on the main display; on the others, a click makes it main.
                Button("Main") {
                    if !display.isMain { makeMain() }
                }
                .glassChip(isOn: display.isMain)
                .help(display.isMain ? "Main display" : "Make this the main display")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 28)
        .glassEffect(.regular, in: .capsule)
    }
}
