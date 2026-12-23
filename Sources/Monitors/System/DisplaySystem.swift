import CoreGraphics
import Foundation

/// What tells one display from another: it never changes while the display keeps its controller.
struct DisplayFacts: Equatable, Sendable {
    var isBuiltin: Bool
    /// From the display's EDID. The serial is often 0.
    var vendorID: UInt32
    var productID: UInt32
    var serialNumber: UInt32
    /// In millimeters; zero when the display does not report it.
    var physicalSize: CGSize
}

/// What a reconfiguration can change.
struct DisplayState: Equatable, Sendable {
    var name: String
    var isMain: Bool
    /// Shows another display's picture, in a mirror set.
    var isMirror: Bool
    var origin: CGPoint
    var modes: [ModeInfo]
    var current: ModeInfo?
}

/// What the displays' controllers and their manager need from macOS, so that tests can stand in for it.
@MainActor
protocol DisplaySystem {
    func displayIDs() -> [CGDirectDisplayID]
    func identity(of display: CGDirectDisplayID) -> String
    func facts(of display: CGDirectDisplayID) -> DisplayFacts
    func state(of display: CGDirectDisplayID) -> DisplayState
    func currentMode(of display: CGDirectDisplayID) -> ModeInfo?

    /// Both only reach the display `identity` names. The second returns once it has switched: for when the app quits.
    func apply(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Task<Bool, Never>
    func applyNow(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Bool
    func makeMain(_ display: CGDirectDisplayID) async -> Bool

    func presets(of display: CGDirectDisplayID) -> [DisplayPreset]
    func activePreset(of display: CGDirectDisplayID) -> Int?
    func activate(_ preset: DisplayPreset, on display: CGDirectDisplayID) -> Bool

    func brightness(of display: CGDirectDisplayID) -> any BrightnessHardware
    func linkModes(of display: CGDirectDisplayID, identity: String) -> any LinkModeHardware

    /// Registry path of the framebuffer behind a display, which the DDC channels go by.
    func framebuffer(of display: CGDirectDisplayID) -> String?
    /// The DDC channels there are now, by framebuffer. The ones whose service is still there are reused.
    func channels(reusing channels: [any DDCLink]) async -> [String: any DDCLink]

    func overrideStatus(of target: ResolutionOverride.Target, modes: [ModeInfo]) -> ResolutionOverride.Status
    func installOverride(_ target: ResolutionOverride.Target, displayName: String, keeping inUse: [PixelSize]) async throws
    func removeOverride(_ target: ResolutionOverride.Target, displayName: String) async throws
}

struct SystemDisplays: DisplaySystem {
    func displayIDs() -> [CGDirectDisplayID] { Displays.controllableIDs() }
    func identity(of display: CGDirectDisplayID) -> String { Displays.identity(of: display) }

    func facts(of display: CGDirectDisplayID) -> DisplayFacts {
        DisplayFacts(
            isBuiltin: CGDisplayIsBuiltin(display) != 0, vendorID: CGDisplayVendorNumber(display),
            productID: CGDisplayModelNumber(display), serialNumber: CGDisplaySerialNumber(display),
            physicalSize: CGDisplayScreenSize(display)
        )
    }

    func state(of display: CGDirectDisplayID) -> DisplayState {
        DisplayState(
            name: Displays.name(of: display), isMain: CGDisplayIsMain(display) != 0, isMirror: Displays.isMirroring(display),
            origin: CGDisplayBounds(display).origin, modes: Displays.modes(of: display).map(ModeInfo.init),
            current: currentMode(of: display)
        )
    }

    func currentMode(of display: CGDirectDisplayID) -> ModeInfo? { CGDisplayCopyDisplayMode(display).map(ModeInfo.init) }

    func apply(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Task<Bool, Never> {
        Displays.apply(mode, to: display, identity: identity)
    }

    func applyNow(_ mode: ModeInfo, to display: CGDirectDisplayID, identity: String) -> Bool {
        Displays.applyNow(mode, to: display, identity: identity)
    }

    func makeMain(_ display: CGDirectDisplayID) async -> Bool { await Displays.makeMain(display) }

    func presets(of display: CGDirectDisplayID) -> [DisplayPreset] { DisplayPresets.list(for: display) }
    func activePreset(of display: CGDirectDisplayID) -> Int? { DisplayPresets.activeIndex(of: display) }
    func activate(_ preset: DisplayPreset, on display: CGDirectDisplayID) -> Bool { DisplayPresets.activate(preset, on: display) }

    func brightness(of display: CGDirectDisplayID) -> any BrightnessHardware { SystemBrightness(display: display) }

    func linkModes(of display: CGDirectDisplayID, identity: String) -> any LinkModeHardware {
        SystemLinkModes(display: display, identity: identity)
    }

    func framebuffer(of display: CGDirectDisplayID) -> String? { DDCDiscovery.framebufferPath(of: display) }

    /// Walks the I/O Registry off the main thread, about 15 ms.
    func channels(reusing channels: [any DDCLink]) async -> [String: any DDCLink] {
        let reusable = channels.compactMap { $0 as? DDCChannel }
        return await Task.detached(priority: .userInitiated) {
            DDCDiscovery.servicesByFramebuffer(reusing: reusable)
        }.value
    }

    func overrideStatus(of target: ResolutionOverride.Target, modes: [ModeInfo]) -> ResolutionOverride.Status {
        ResolutionOverride.status(of: target, modes: modes)
    }

    func installOverride(_ target: ResolutionOverride.Target, displayName: String, keeping inUse: [PixelSize]) async throws {
        try await OverrideInstaller.install(target, displayName: displayName, keeping: inUse)
    }

    func removeOverride(_ target: ResolutionOverride.Target, displayName: String) async throws {
        try await OverrideInstaller.remove(target, displayName: displayName)
    }
}
