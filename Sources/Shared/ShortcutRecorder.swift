import AppKit
import Design
import SwiftUI

/// Records a global shortcut: click, then press the combination (Escape cancels). The owner
/// suspends the current shortcut while `isSuspended` is on, so it can be recorded again — until
/// the window loses the focus, since the recorder hears keys only in this app. A combination
/// without ⌘, ⌥ or ⌃ is refused: it would swallow plain typing in every app.
package struct ShortcutRecorder: View {
    @Binding var shortcut: Hotkey
    @Binding var isSuspended: Bool
    /// Another app registered the shortcut too.
    let isShared: Bool
    /// It couldn't be registered at all: another shortcut of this app holds it.
    let isUnavailable: Bool

    @Environment(\.appearsActive) private var appearsActive
    @State private var monitor: Any?
    @State private var hint: String?

    package init(shortcut: Binding<Hotkey>, isSuspended: Binding<Bool>, isShared: Bool, isUnavailable: Bool = false) {
        _shortcut = shortcut
        _isSuspended = isSuspended
        self.isShared = isShared
        self.isUnavailable = isUnavailable
    }

    package var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Button(isRecording ? String(localized: "Press keys…") : KeyLabel.string(for: shortcut), action: toggle)
                .buttonStyle(.field(isOn: isRecording))
            if let note {
                Text(note)
                    .font(.sans(11))
                    .foregroundStyle(Palette.amber)
            }
        }
        .onDisappear(perform: stop)
        .onChange(of: appearsActive) { _, active in
            if !active, isRecording { stop() }
        }
    }

    private var note: String? {
        if let hint { return hint }
        if isRecording { return nil }
        // macOS's own shortcut wins: this one would never fire.
        if SystemShortcuts.contains(shortcut) { return String(localized: "Used by macOS") }
        if isUnavailable { return String(localized: "Already used in PixelsMatters") }
        return isShared ? String(localized: "Used by another app") : nil
    }

    private var isRecording: Bool { monitor != nil }

    private func toggle() {
        if isRecording { stop() } else { start() }
    }

    private func start() {
        isSuspended = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            capture(event)
            return nil
        }
    }

    private func capture(_ event: NSEvent) {
        if event.keyCode == KeyCode.escape {
            stop()
            return
        }
        let hotkey = Hotkey(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags))
        guard hotkey.isValidTrigger else {
            hint = String(localized: "Add ⌘, ⌥ or ⌃")
            return
        }
        shortcut = hotkey
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hint = nil
        isSuspended = false
    }
}
