import CoreGraphics
import Foundation

/// A reference mode of an XDR panel ("Apple XDR Display (P3-1600 nits)", "Photography (P3-D65)"…),
/// the list System Settings shows under Displays › Presets.
struct DisplayPreset: Hashable, Sendable {
    var index: Int
    var name: String

    /// Short form for a chip: "P3-1600 nits" for Apple's own presets, "Photography" for the others.
    var shortName: String {
        guard let open = name.firstIndex(of: "("), let close = name.lastIndex(of: ")"), open < close else { return name }
        if name.hasPrefix("Apple") {
            return String(name[name.index(after: open)..<close])
        }
        return name[..<open].trimmingCharacters(in: .whitespaces)
    }
}

enum DisplayPresets {
    /// Valid presets, in System Settings order. Empty for displays without presets.
    static func list(for display: CGDirectDisplayID) -> [DisplayPreset] {
        guard let count = PrivateAPI.presetCount?(display), count > 0, count < 256,
              let copy = PrivateAPI.copyPreset, let isValid = PrivateAPI.isPresetValid else { return [] }
        return (0..<Int(count)).compactMap { index in
            guard isValid(display, index),
                  let info = copy(display, index)?.takeRetainedValue() as? [String: Any],
                  let name = info["PresetName"] as? String else { return nil }
            return DisplayPreset(index: index, name: name)
        }
    }

    static func activeIndex(of display: CGDirectDisplayID) -> Int? {
        guard let index = PrivateAPI.activePresetIndex?(display), index >= 0 else { return nil }
        return Int(index)
    }

    @discardableResult
    static func activate(_ preset: DisplayPreset, on display: CGDirectDisplayID) -> Bool {
        PrivateAPI.setActivePresetIndex?(display, preset.index) == 0
    }
}
