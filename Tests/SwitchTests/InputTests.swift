import Shared
import Testing

@testable import Switch

@Suite("Input")
struct InputTests {
    @Test("the trigger opens, then cycles; the reverse trigger opens reversed")
    func trigger() {
        var machine = HoldToCycleMachine()
        #expect(machine.trigger(with: .option) == .open(reverse: false))
        #expect(machine.trigger(with: .option) == .selectNext)
        #expect(machine.trigger(with: .option, reverse: true) == .selectPrevious)
        machine.reset()
        #expect(machine.trigger(with: .option, reverse: true) == .open(reverse: true))
    }

    @Test("releasing the modifiers that opened the session commits")
    func release() {
        var machine = HoldToCycleMachine()
        _ = machine.trigger(with: .command)  // ⌘-Tab override, whatever the configured key
        #expect(machine.modifiersChanged(.command) == .none)
        #expect(machine.modifiersChanged([.command, .shift]) == .none)
        #expect(machine.modifiersChanged([]) == .activate)
        #expect(!machine.isOpen)
    }

    @Test("a forced open (menu, lab) ignores modifier releases")
    func forceOpen() {
        var machine = HoldToCycleMachine()
        machine.forceOpen()
        #expect(machine.navigation(.tab) == .selectNext)
        #expect(machine.modifiersChanged([]) == .none)
        #expect(machine.navigation(.escape) == .cancel)
        #expect(!machine.isOpen)
    }

    @Test("navigation keys map to intents, and only while open")
    func navigation() {
        var machine = HoldToCycleMachine()
        #expect(machine.navigation(.tab) == .none)
        machine.forceOpen()
        #expect(machine.navigation(.backTab) == .selectPrevious)
        #expect(machine.navigation(.up) == .move(.up))
        #expect(machine.navigation(.return) == .activate)
        #expect(!machine.isOpen)
    }

    @Test("key codes map to navigation keys")
    func keyCodes() {
        #expect(NavigationKey(keyCode: KeyCode.tab, shift: true) == .backTab)
        #expect(NavigationKey(keyCode: KeyCode.leftArrow, shift: false) == .left)
        #expect(NavigationKey(keyCode: KeyCode.space, shift: false) == nil)
    }

    @Test("a trigger needs ⌘, ⌥ or ⌃")
    func validTrigger() {
        #expect(Hotkey.defaultTrigger.isValidTrigger)
        #expect(!Hotkey(keyCode: KeyCode.tab, modifiers: []).isValidTrigger)
        #expect(!Hotkey(keyCode: KeyCode.tab, modifiers: .shift).isValidTrigger)
        #expect(Hotkey(keyCode: 0, modifiers: [.control, .shift]).isValidTrigger)
    }

    @Test("scrolling emits one step per threshold crossing and keeps the remainder")
    func scroll() {
        var scroll = ScrollAccumulator(stepDistance: 50)
        #expect(scroll.feed(30) == 0)
        #expect(scroll.feed(30) == 1)
        #expect(scroll.feed(130) == 2)  // 10 left over + 130 = 140
        #expect(scroll.feed(-200) == -3)  // 40 - 200 = -160
        scroll.reset()
        #expect(scroll.feed(-49) == 0)
    }
}
