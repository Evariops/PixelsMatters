/// Modifier flags. `rawValue` matches Carbon's `cmdKey` / `shiftKey` / `optionKey` /
/// `controlKey` bits, so `RegisterEventHotKey` takes it as is.
struct KeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int
    init(rawValue: Int) { self.rawValue = rawValue }

    static let command = KeyModifiers(rawValue: 1 << 8)
    static let shift = KeyModifiers(rawValue: 1 << 9)
    static let option = KeyModifiers(rawValue: 1 << 11)
    static let control = KeyModifiers(rawValue: 1 << 12)

    /// A global shortcut needs one of these: Shift alone would swallow plain typing.
    static let chord: KeyModifiers = [.command, .option, .control]

    /// Every flag a shortcut can hold: anything else read back from the preferences is noise.
    static let all: KeyModifiers = [.command, .shift, .option, .control]
}

/// A global shortcut: a virtual key code plus required modifiers.
struct Hotkey: Equatable, Sendable {
    var keyCode: UInt16
    var modifiers: KeyModifiers

    init(keyCode: UInt16, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    static let defaultTrigger = Hotkey(keyCode: KeyCode.tab, modifiers: .option)

    /// Whether this combination can be a global trigger.
    var isValidTrigger: Bool { !modifiers.isDisjoint(with: .chord) }
}

/// Virtual key codes (`kVK_*`) the switcher reads.
enum KeyCode {
    static let tab: UInt16 = 0x30
    static let space: UInt16 = 0x31
    static let `return`: UInt16 = 0x24
    static let escape: UInt16 = 0x35
    static let leftArrow: UInt16 = 0x7B
    static let rightArrow: UInt16 = 0x7C
    static let downArrow: UInt16 = 0x7D
    static let upArrow: UInt16 = 0x7E
}

/// Keys the open switcher reacts to.
enum NavigationKey: Sendable, Equatable {
    case tab, backTab, left, right, up, down, escape, `return`

    init?(keyCode: UInt16, shift: Bool) {
        switch keyCode {
        case KeyCode.tab: self = shift ? .backTab : .tab
        case KeyCode.leftArrow: self = .left
        case KeyCode.rightArrow: self = .right
        case KeyCode.upArrow: self = .up
        case KeyCode.downArrow: self = .down
        case KeyCode.escape: self = .escape
        case KeyCode.return: self = .return
        default: return nil
        }
    }
}

/// The "hold the modifier" gesture: the trigger opens, repeated triggers and Tab cycle,
/// releasing the modifier that opened the session commits.
struct HoldToCycleMachine: Sendable {
    enum Intent: Sendable, Equatable {
        case none
        case open(reverse: Bool)
        case selectNext
        case selectPrevious
        case move(Direction)
        case activate
        case cancel
    }

    private(set) var isOpen = false
    /// The modifiers held when the session opened (`⌘` for the ⌘-Tab override, the
    /// configured trigger otherwise). Releasing them commits; empty means never.
    private(set) var activeTrigger: KeyModifiers = []

    init() {}

    /// The trigger fired while `modifiers` were held: opens, or cycles once open.
    mutating func trigger(with modifiers: KeyModifiers, reverse: Bool = false) -> Intent {
        if isOpen { return reverse ? .selectPrevious : .selectNext }
        isOpen = true
        activeTrigger = modifiers
        return .open(reverse: reverse)
    }

    mutating func navigation(_ key: NavigationKey) -> Intent {
        guard isOpen else { return .none }
        switch key {
        case .tab: return .selectNext
        case .backTab: return .selectPrevious
        case .left: return .move(.left)
        case .right: return .move(.right)
        case .up: return .move(.up)
        case .down: return .move(.down)
        case .escape:
            isOpen = false
            return .cancel
        case .return:
            isOpen = false
            return .activate
        }
    }

    mutating func modifiersChanged(_ current: KeyModifiers) -> Intent {
        guard isOpen, !activeTrigger.isEmpty, !current.contains(activeTrigger) else {
            return .none
        }
        isOpen = false
        return .activate
    }

    /// Opens without a held trigger (menu, lab): navigation works, releasing keys does not
    /// commit; the session lasts until Escape, Return or a click.
    mutating func forceOpen() {
        isOpen = true
        activeTrigger = []
    }

    mutating func reset() {
        isOpen = false
        activeTrigger = []
    }
}

/// Turns continuous trackpad or wheel deltas into discrete steps: deltas accumulate until
/// they cross `stepDistance`, one step per crossing, remainder kept.
struct ScrollAccumulator: Sendable {
    let stepDistance: Float
    private var accumulated: Float = 0

    init(stepDistance: Float = 50) {
        precondition(stepDistance > 0, "step distance must be positive")
        self.stepDistance = stepDistance
    }

    /// Net steps to advance: positive forward, negative backward.
    mutating func feed(_ delta: Float) -> Int {
        accumulated += delta
        let steps = Int(accumulated / stepDistance)
        accumulated -= Float(steps) * stepDistance
        return steps
    }

    mutating func reset() { accumulated = 0 }
}
