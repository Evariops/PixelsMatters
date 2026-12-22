import Foundation

/// A display mode reduced to what the resolution slider needs. Pure data, so the planning logic is testable.
struct ModeInfo: Equatable, Sendable {
    /// ioDisplayModeID, unique per mode of a display.
    var id: Int32
    /// Size in points ("looks like").
    var width: Int
    var height: Int
    /// Size of the backing store in pixels.
    var pixelWidth: Int
    var pixelHeight: Int
    var refreshRate: Double
    var ioFlags: UInt32
    var isUsable: Bool

    var isHiDPI: Bool { pixelWidth > width }
    /// kDisplayModeNativeFlag
    var isNative: Bool { ioFlags & 0x0200_0000 != 0 }

    /// The same picture on the same signal, whatever number the mode has: macOS numbers a display's modes again when
    /// it comes back.
    func isSame(as other: ModeInfo) -> Bool {
        width == other.width && height == other.height && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
            && abs(refreshRate - other.refreshRate) < 0.01
    }

    /// Where the mode is in a display's list, read again since: under its own number, else the usable one like it.
    func index(in modes: [ModeInfo]) -> Int? {
        modes.firstIndex { $0.id == id && $0.isSame(as: self) }
            ?? modes.firstIndex { $0.isUsable && $0.isSame(as: self) }
    }
}

extension ModeInfo: TrialMode {
    var label: String { "\(width) × \(height) · \(RefreshRates.label(refreshRate))" }

    /// The refresh rate in millihertz: 59.94 and 60 Hz are distinct modes.
    var storage: [Int] {
        [Int(id), width, height, pixelWidth, pixelHeight, Int((refreshRate * 1000).rounded()), Int(ioFlags), isUsable ? 1 : 0]
    }

    init?(storage: [Int]) {
        guard storage.count == 8, let id = Int32(exactly: storage[0]), let flags = UInt32(exactly: storage[6]),
              storage[1...5].allSatisfy({ $0 >= 0 }) else { return nil }
        self.init(
            id: id, width: storage[1], height: storage[2], pixelWidth: storage[3], pixelHeight: storage[4],
            refreshRate: Double(storage[5]) / 1000, ioFlags: flags, isUsable: storage[7] == 1
        )
    }
}

/// One notch of the resolution slider.
struct ResolutionStep: Equatable, Sendable {
    var width: Int
    var height: Int
    var isHiDPI: Bool
    /// Size of the backing store the desktop is rendered into.
    var pixelWidth: Int
    var pixelHeight: Int
    /// Index of the mode to apply in the list given to the planner.
    var modeIndex: Int

    func matches(_ mode: ModeInfo) -> Bool {
        width == mode.width && height == mode.height && isHiDPI == mode.isHiDPI
    }
}

struct ResolutionPlan: Equatable, Sendable {
    var steps: [ResolutionStep]
    var currentIndex: Int?
    /// Width that reads as 100%: half the panel width on a Retina-capable display, the panel width otherwise.
    var referenceWidth: Int
    /// Panel size in pixels.
    var nativeWidth: Int
    var nativeHeight: Int
    /// False when no mode carries the native flag: the panel size is then the largest 1x mode, a guess.
    var isNativeReported: Bool

    static let empty = ResolutionPlan(
        steps: [], currentIndex: nil, referenceWidth: 0, nativeWidth: 0, nativeHeight: 0, isNativeReported: false
    )

    /// True when the display has Retina modes, so a 1x step is worth pointing out.
    var isRetinaCapable: Bool { referenceWidth < nativeWidth }

    /// The panel's own resolution, at 1x: shown as "native" rather than a percentage.
    func isNative(_ step: ResolutionStep) -> Bool {
        !step.isHiDPI && step.width == nativeWidth
    }

    func percent(of step: ResolutionStep) -> Int {
        guard referenceWidth > 0 else { return 100 }
        return Int((Double(step.width) / Double(referenceWidth) * 100).rounded())
    }

    /// Where a notch sits on the slider (0...1), proportional to its width: the slider is linear in %,
    /// even when the gaps between modes are uneven.
    func position(of index: Int) -> Double {
        guard steps.indices.contains(index), let first = steps.first, let last = steps.last, last.width > first.width else { return 0 }
        return Double(steps[index].width - first.width) / Double(last.width - first.width)
    }

    /// How crisp a step looks: the desktop is rendered into a backing store, then scaled to the panel.
    func sharpness(of step: ResolutionStep) -> Sharpness {
        if step.pixelWidth == nativeWidth { return .sharp }
        return step.pixelWidth > nativeWidth ? .softened : .blurry
    }

    /// Slider positions of the pixel-perfect steps, drawn as landmarks.
    var sharpPositions: [Double] {
        steps.indices.filter { sharpness(of: steps[$0]) == .sharp }.map(position(of:))
    }

    /// The notch closest to a slider position.
    func index(nearest position: Double) -> Int {
        steps.indices.min { abs(self.position(of: $0) - position) < abs(self.position(of: $1) - position) } ?? 0
    }
}

enum Sharpness: Sendable {
    /// One backing pixel per panel pixel: 100% Retina, or native 1x.
    case sharp
    /// Rendered larger, then scaled down to the panel: very slightly soft, more GPU work.
    case softened
    /// Rendered smaller, then scaled up to the panel.
    case blurry

    var label: String {
        switch self {
        case .sharp: String(localized: "sharp")
        case .softened: String(localized: "softened")
        case .blurry: String(localized: "blurry")
        }
    }
}

/// Turns the few hundred modes macOS exposes into a short, ordered list that only covers the useful range:
/// from 100% (Retina 1:1) up to the panel's native resolution. Retina modes up to the densest one the GPU
/// accepts, then 1x modes up to native. BetterDisplay spends half of its slider below 100%; here nothing
/// below 100% is listed.
enum ResolutionPlanner {
    /// `preferredRefresh` is the rate each notch aims for, the current one by default. A display that drops to
    /// 60 Hz for a dense mode only offers 60 Hz there; the caller keeps asking for 120 Hz, so that the next
    /// notch goes back up.
    static func plan(modes: [ModeInfo], current: ModeInfo?, preferredRefresh: Double? = nil) -> ResolutionPlan {
        let usable = modes.enumerated().filter { $0.element.isUsable && $0.element.width > 0 && $0.element.height > 0 }
        guard !usable.isEmpty else { return .empty }

        // Native panel size: the mode flagged native, else the largest 1x mode. Scaled Retina modes cannot tell:
        // their backing store is larger than the panel.
        let flagged = usable.filter { $0.element.isNative }
        let oneXModes = usable.filter { !$0.element.isHiDPI }
        let nativePool = !flagged.isEmpty ? flagged : !oneXModes.isEmpty ? oneXModes : usable
        let native = nativePool.max { $0.element.pixelWidth < $1.element.pixelWidth }!.element
        let nativeWidth = native.pixelWidth
        let nativeHeight = native.pixelHeight
        let aspect = Double(nativeWidth) / Double(nativeHeight)

        // Only keep modes with the panel's aspect ratio (no letterboxing, no below-the-notch variants).
        let sameAspect = usable.filter {
            abs(Double($0.element.width) / Double($0.element.height) - aspect) / aspect < 0.01
        }

        let hasHiDPI = sameAspect.contains { $0.element.isHiDPI }
        let referenceWidth = hasHiDPI ? nativeWidth / 2 : nativeWidth
        let maxHiDPIWidth = sameAspect.filter { $0.element.isHiDPI }.map(\.element.width).max() ?? 0
        let preferredRefresh = preferredRefresh ?? current?.refreshRate

        struct SizeKey: Hashable { let width: Int; let height: Int }
        let groups = Dictionary(grouping: sameAspect) { SizeKey(width: $0.element.width, height: $0.element.height) }

        var steps: [ResolutionStep] = []
        for (size, candidates) in groups where size.width >= referenceWidth {
            let hiDPI = candidates.filter { $0.element.isHiDPI }
            let oneX = candidates.filter { !$0.element.isHiDPI }
            let pool: [(offset: Int, element: ModeInfo)]
            if size.width == nativeWidth, !oneX.isEmpty {
                // Native 1x maps each pixel to a panel pixel; a Retina twin would render four times as many to look the same.
                pool = oneX
            } else if !hiDPI.isEmpty {
                pool = hiDPI
            } else {
                // On a Retina-capable display, a 1x mode is a blurry duplicate within the Retina range,
                // but beyond the densest Retina mode it is the only way up to native.
                guard !hasHiDPI || size.width > maxHiDPIWidth else { continue }
                pool = candidates
            }
            guard let best = bestRefresh(in: pool, preferred: preferredRefresh) else { continue }
            steps.append(ResolutionStep(
                width: size.width, height: size.height, isHiDPI: best.element.isHiDPI,
                pixelWidth: best.element.pixelWidth, pixelHeight: best.element.pixelHeight, modeIndex: best.offset
            ))
        }

        // The current mode always has a notch, even when it sits outside the useful range.
        if let current, !steps.contains(where: { $0.matches(current) }),
           let modeIndex = modes.firstIndex(where: { $0.id == current.id }) {
            steps.append(ResolutionStep(
                width: current.width, height: current.height, isHiDPI: current.isHiDPI,
                pixelWidth: current.pixelWidth, pixelHeight: current.pixelHeight, modeIndex: modeIndex
            ))
        }

        steps.sort { ($0.width, $0.height, $0.isHiDPI ? 1 : 0) < ($1.width, $1.height, $1.isHiDPI ? 1 : 0) }
        steps = mergeNearDuplicates(steps, minimumGap: max(4, referenceWidth / 200), current: current, nativeWidth: nativeWidth)
        let currentIndex = current.flatMap { mode in steps.firstIndex { $0.matches(mode) } }
        return ResolutionPlan(
            steps: steps, currentIndex: currentIndex, referenceWidth: referenceWidth,
            nativeWidth: nativeWidth, nativeHeight: nativeHeight, isNativeReported: !flagged.isEmpty
        )
    }

    /// Overrides often add sizes 1 to 8 points apart (2040 and 2048, 1348 × 871 and 1348 × 872,
    /// 2557 Retina and 2558 1x): one notch per visible change keeps the slider even. Within a cluster,
    /// the current mode wins, then native 1x, then Retina over 1x, then a width that is a multiple of 16
    /// (Apple's presets are).
    static func mergeNearDuplicates(
        _ steps: [ResolutionStep], minimumGap: Int, current: ModeInfo?, nativeWidth: Int
    ) -> [ResolutionStep] {
        func isNative(_ step: ResolutionStep) -> Bool { !step.isHiDPI && step.width == nativeWidth }
        var merged: [ResolutionStep] = []
        for step in steps {
            guard let last = merged.last, step.width - last.width < minimumGap else {
                merged.append(step)
                continue
            }
            let keepStep: Bool
            if current.map(step.matches) ?? false {
                keepStep = true
            } else if current.map(last.matches) ?? false {
                keepStep = false
            } else if isNative(last) != isNative(step) {
                keepStep = isNative(step)
            } else if last.isHiDPI != step.isHiDPI {
                keepStep = step.isHiDPI
            } else {
                keepStep = step.width % 16 == 0 && last.width % 16 != 0
            }
            if keepStep {
                merged[merged.count - 1] = step
            }
        }
        return merged
    }

    /// The mode at the preferred refresh rate (the closest one, so that 60 Hz does not land on 59.94), else the fastest.
    private static func bestRefresh(
        in pool: [(offset: Int, element: ModeInfo)], preferred: Double?
    ) -> (offset: Int, element: ModeInfo)? {
        if let preferred,
           let closest = pool.min(by: { abs($0.element.refreshRate - preferred) < abs($1.element.refreshRate - preferred) }),
           abs(closest.element.refreshRate - preferred) < 0.5 {
            return closest
        }
        return pool.max { $0.element.refreshRate < $1.element.refreshRate }
    }
}

enum RefreshRates {
    /// Rates as listed and compared, to the hundredth: 59.94 and 60 Hz are distinct modes.
    static func rounded(_ rate: Double) -> Double {
        (rate * 100).rounded() / 100
    }

    /// Refresh rates offered for the current size, highest first (e.g. 120, 60, 50, 48 Hz on a MacBook Pro).
    static func available(in modes: [ModeInfo], for current: ModeInfo) -> [Double] {
        let rates = modes.filter { $0.isUsable && hasSameSize($0, as: current) }.map { rounded($0.refreshRate) }
        return Array(Set(rates)).sorted(by: >)
    }

    /// The mode to apply for a refresh rate at the current size: the closest one.
    static func modeIndex(in modes: [ModeInfo], for current: ModeInfo, rate: Double) -> Int? {
        let distance = { (index: Int) in abs(modes[index].refreshRate - rate) }
        return modes.indices
            .filter { modes[$0].isUsable && hasSameSize(modes[$0], as: current) && distance($0) < 0.5 }
            .min { distance($0) < distance($1) }
    }

    private static func hasSameSize(_ mode: ModeInfo, as current: ModeInfo) -> Bool {
        mode.width == current.width && mode.height == current.height
            && mode.pixelWidth == current.pixelWidth && mode.pixelHeight == current.pixelHeight
    }

    static func label(_ rate: Double) -> String {
        "\(number(rate)) Hz"
    }

    /// "60", "59.94".
    static func number(_ rate: Double) -> String {
        rate == rate.rounded() ? "\(Int(rate))" : String(format: "%.2f", rate)
    }
}
