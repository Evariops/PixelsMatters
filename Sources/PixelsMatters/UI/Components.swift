import SwiftUI

extension View {
    /// `.glassProminent` when on, `.glass` otherwise, as a small capsule.
    @ViewBuilder
    func glassChip(isOn: Bool) -> some View {
        Group {
            if isOn {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.mini)
    }
}
