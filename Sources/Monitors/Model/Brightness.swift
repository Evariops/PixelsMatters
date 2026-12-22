import CoreGraphics
import Foundation
import Observation
import os

enum BrightnessControl: Equatable {
    case detecting
    /// Built-in panel and Apple-controlled displays.
    case displayServices
    /// External display answering DDC/CI on the controller's channel. Some monitors take writes but never
    /// report their level (the LG UltraFine 6K, most of the time): theirs is the last one we set.
    case ddc(maximum: UInt16, reportsLevel: Bool)
    /// Gamma dimming, for displays without hardware control.
    case software
    /// No hardware control, and gamma dimming would do harm or is impossible.
    case unavailable

    /// Without DisplayServices nor DDC. On the built-in panel and on displays with reference presets, DisplayServices
    /// lets go when a preset locks the brightness: dimming the gamma would bend a calibrated curve. Virtual displays
    /// have no gamma table.
    static func fallback(isBuiltin: Bool, hasPresets: Bool, canDim: Bool) -> BrightnessControl {
        isBuiltin || hasPresets || !canDim ? .unavailable : .software
    }

    /// The control after a DDC probe, nil to keep the current one. A monitor that answered with its level is not
    /// taken for write-only on a later null message: a busy monitor answers with one.
    static func afterProbe(_ reading: DDCReading, current: BrightnessControl, learnedMaximum: UInt16?) -> BrightnessControl? {
        switch reading {
        case let .value(_, maximum):
            .ddc(maximum: maximum, reportsLevel: true)
        case .noData:
            if case .ddc = current { nil } else { .ddc(maximum: learnedMaximum ?? 100, reportsLevel: false) }
        case .noResponse, .unsupported:
            nil
        }
    }
}

/// What the brightness logic needs from the system for one display, so that tests can stand in for it.
@MainActor
protocol BrightnessHardware {
    /// Nil when DisplayServices cannot drive the display.
    func displayServicesLevel() -> Double?
    func setDisplayServicesLevel(_ level: Double) -> Bool
    func canDim() -> Bool
    func dim(to level: Double)
}

struct SystemBrightness: BrightnessHardware {
    let display: CGDirectDisplayID

    func displayServicesLevel() -> Double? { DisplayServicesBrightness.level(of: display) }
    func setDisplayServicesLevel(_ level: Double) -> Bool { DisplayServicesBrightness.set(level, on: display) }
    func canDim() -> Bool { SoftwareDimming.canDim(display) }
    func dim(to level: Double) { SoftwareDimming.apply(level, to: display) }
}

/// Where per-display settings live: UserDefaults, or a dictionary in tests.
protocol SettingsStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: SettingsStore {}

/// What is remembered of a DDC monitor between launches: the last level and the maximum it reported.
struct BrightnessMemory {
    let defaults: any SettingsStore
    let identity: String

    var level: Double? {
        get { defaults.object(forKey: "brightness.\(identity)") as? Double }
        nonmutating set { defaults.set(newValue, forKey: "brightness.\(identity)") }
    }

    var maximum: UInt16? {
        get { (defaults.object(forKey: "brightness.\(identity).maximum") as? Int).flatMap { UInt16(exactly: $0) } }
        nonmutating set { defaults.set(newValue.map { Int($0) }, forKey: "brightness.\(identity).maximum") }
    }
}

/// Brightness of one display: picks the way to drive it, follows changes made elsewhere, remembers what DDC
/// monitors do not report.
@MainActor
@Observable
final class BrightnessController {
    /// How often and how many times to send again a level that didn't reach the monitor.
    static let retryInterval = 2
    static let retryAttempts = 5

    private(set) var level: Double = 1
    private(set) var control: BrightnessControl = .detecting
    /// False when the level shown is a guess: a write-only monitor the app never set.
    private(set) var isKnown = true

    @ObservationIgnored private(set) var channel: (any DDCLink)?
    /// Displays with reference presets lock their brightness in some of them.
    @ObservationIgnored var hasPresets = false
    @ObservationIgnored private let isBuiltin: Bool
    @ObservationIgnored private let hardware: any BrightnessHardware
    @ObservationIgnored private let memory: BrightnessMemory
    /// Called when DDC writes fail: macOS may have replaced the service without a reconfiguration.
    @ObservationIgnored private let onChannelFailure: () -> Void
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var lastChange: ContinuousClock.Instant?
    @ObservationIgnored private let clock: any Clock<Duration>
    /// The monitor refused the last level sent, or its service was gone: `level` is yet to reach it.
    @ObservationIgnored private var isUndelivered = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retries = 0
    /// A channel whose monitor answered that it has no brightness control: not asked again.
    @ObservationIgnored private var unsupportedChannel: UInt64?

    init(
        isBuiltin: Bool, hardware: any BrightnessHardware, channel: (any DDCLink)?, memory: BrightnessMemory,
        clock: any Clock<Duration> = ContinuousClock(), onChannelFailure: @escaping () -> Void
    ) {
        self.isBuiltin = isBuiltin
        self.hardware = hardware
        self.channel = isBuiltin ? nil : channel
        self.memory = memory
        self.clock = clock
        self.onChannelFailure = onChannelFailure
    }

    var isAvailable: Bool {
        switch control {
        case .displayServices, .ddc, .software: true
        case .detecting, .unavailable: false
        }
    }

    /// External displays macOS cannot dim itself: the keyboard brightness keys are ours to handle.
    var handlesKeys: Bool {
        guard !isBuiltin else { return false }
        switch control {
        case .ddc, .software: return true
        case .displayServices, .detecting, .unavailable: return false
        }
    }

    var usesDisplayServices: Bool { control == .displayServices }

    /// Lowest level the slider and the keys reach.
    var minimum: Double {
        switch control {
        // Below it, gamma dimming leaves too little of the picture.
        case .software: SoftwareDimming.minimum
        // The lowest step of the brightness keys: at 0, a built-in panel may switch its backlight off.
        case .displayServices: 1.0 / 16
        // A monitor's lowest backlight setting is still well lit.
        case .ddc, .detecting, .unavailable: 0
        }
    }

    func set(_ value: Double) {
        let value = min(1, max(minimum, value))
        level = value
        isKnown = true
        lastChange = ContinuousClock.now
        switch control {
        case .displayServices:
            if !hardware.setDisplayServicesLevel(value) {
                Log.display.error(
                    "DisplayServices refused a brightness change on display \(self.memory.identity, privacy: .private(mask: .hash))")
            }
        case .ddc:
            cancelRetries()
            send()
            // For every DDC monitor: one that reports its level now may only answer null messages at the next launch.
            memory.level = value
        case .software:
            hardware.dim(to: value)
        case .detecting, .unavailable:
            break
        }
    }

    /// Sends the level to the monitor. When it doesn't get through, asks for the monitor's new service and tries again:
    /// macOS may have replaced the service, or the monitor may be asleep.
    private func send() {
        guard let channel, case let .ddc(maximum, _) = control else { return }
        isUndelivered = false
        channel.write(DDCPacket.brightness, value: UInt16((level * Double(maximum)).rounded())) { [weak self] in
            self?.sendFailed(on: channel)
        }
    }

    private func sendFailed(on failed: any DDCLink) {
        guard case .ddc = control else { return }
        // The monitor got a new service in the meantime: it has not seen the level yet.
        guard failed === channel else {
            send()
            return
        }
        isUndelivered = true
        onChannelFailure()
        guard retryTask == nil, retries < Self.retryAttempts else { return }
        retries += 1
        retryTask = Task { [clock] in
            do { try await clock.sleep(for: .seconds(Self.retryInterval)) } catch { return }
            guard !Task.isCancelled else { return }
            retryTask = nil
            if isUndelivered { send() }
        }
    }

    private func cancelRetries() {
        retryTask?.cancel()
        retryTask = nil
        retries = 0
    }

    /// Brightness also moves with the keyboard keys or the monitor's own buttons. A DDC read takes tens of
    /// milliseconds: it runs in the background, and only when asked.
    func refresh(readingDDC: Bool = true) {
        guard !isAdjusting else { return }
        guard !isUndelivered else {
            // Out of attempts: the menu opening, or the Mac waking up, is a chance for another one.
            if readingDDC, retryTask == nil { send() }
            return
        }
        switch control {
        case .displayServices:
            if let current = hardware.displayServicesLevel(), current != level { level = current }
        case .ddc(maximum: _, reportsLevel: true):
            guard readingDDC, let channel, readTask == nil else { return }
            readTask = Task {
                let reading = await channel.read(DDCPacket.brightness)
                guard !Task.isCancelled else { return }
                readTask = nil
                guard channel === self.channel, case .ddc = control, !isAdjusting, !isUndelivered,
                      case let .value(current, maximum) = reading else { return }
                learn(current: current, maximum: maximum)
            }
        case .ddc, .detecting, .software, .unavailable:
            break
        }
    }

    /// Picks the best way to drive the brightness: DisplayServices, then DDC, then gamma. Runs on every refresh:
    /// DisplayServices can come and go with the presets of XDR panels, and a monitor may answer DDC only a few
    /// seconds after it is plugged in or wakes up. Gamma dimming stays in place until DDC answers.
    func update() {
        if let current = hardware.displayServicesLevel() {
            guard control != .displayServices else { return }
            cancelDDC()
            isUndelivered = false
            leaveSoftwareDimming()
            control = .displayServices
            level = current
            isKnown = true
            return
        }
        switch control {
        case .detecting, .displayServices:
            // First pass, or DisplayServices let go (a reference preset).
            control = .fallback(isBuiltin: isBuiltin, hasPresets: hasPresets, canDim: hardware.canDim())
            level = 1
            isKnown = true
            probeDDC()
        case .software, .unavailable:
            probeDDC()
        case .ddc:
            break
        }
    }

    /// Called on every reconfiguration and channel scan. When the display is plugged in again, or after a sleep,
    /// macOS registers its DDC service a moment after the display itself: a channel can show up late, or be replaced.
    func attach(_ newChannel: (any DDCLink)?) {
        guard !isBuiltin, let newChannel, newChannel.entryID != channel?.entryID else { return }
        channel = newChannel
        cancelDDC()
        cancelRetries()
        if case .ddc = control {
            // Same monitor, new service: send it the level the old one lost, or read its own again.
            if isUndelivered { send() } else { probeDDC() }
        } else {
            update()
        }
    }

    /// The app quits: the picture goes back to full brightness, since nothing would undim it any more. Other
    /// displays' gamma is left alone: it may be another app's.
    func restorePicture() {
        leaveSoftwareDimming()
    }

    /// A reconfiguration restores the gamma tables.
    func reapplyDimming() {
        if control == .software, level < 1 { hardware.dim(to: level) }
    }

    func retire() {
        cancelDDC()
        cancelRetries()
    }

    /// Waits for the DDC probe and read in flight. For tests.
    func settle() async {
        await probeTask?.value
        await readTask?.value
    }

    /// Reads the monitor's level in the background, and switches to DDC if it answers.
    private func probeDDC() {
        guard let channel, probeTask == nil, channel.entryID != unsupportedChannel else { return }
        probeTask = Task {
            let reading = await channel.read(DDCPacket.brightness)
            guard !Task.isCancelled else { return }
            probeTask = nil
            guard channel === self.channel, control != .displayServices else { return }
            if reading == .unsupported {
                unsupportedChannel = channel.entryID
                Log.ddc.info("Display \(self.memory.identity, privacy: .private(mask: .hash)) has no DDC brightness control")
            }
            guard let next = BrightnessControl.afterProbe(reading, current: control, learnedMaximum: memory.maximum) else { return }
            leaveSoftwareDimming()
            // Already driven over DDC, on another service: a level just set, or yet to be delivered, is newer than the
            // one the monitor reports.
            let isSetHere = if case .ddc = control { isAdjusting || isUndelivered } else { false }
            control = next
            if case let .value(current, maximum) = reading {
                if isSetHere {
                    memory.maximum = maximum
                } else {
                    learn(current: current, maximum: maximum)
                }
            } else {
                // Write-only: start from the last level set, in this session or an earlier one.
                let remembered = memory.level
                level = remembered ?? 0.5
                isKnown = remembered != nil
            }
        }
    }

    private func learn(current: UInt16, maximum: UInt16) {
        control = .ddc(maximum: maximum, reportsLevel: true)
        level = DDCPacket.level(current, of: maximum)
        isKnown = true
        memory.level = level
        memory.maximum = maximum
    }

    private func cancelDDC() {
        probeTask?.cancel()
        probeTask = nil
        readTask?.cancel()
        readTask = nil
    }

    /// Puts the gamma back before hardware takes over.
    private func leaveSoftwareDimming() {
        if control == .software, level < 1 { hardware.dim(to: 1) }
    }

    private var isAdjusting: Bool {
        lastChange.map { ContinuousClock.now - $0 < .seconds(2) } ?? false
    }
}
