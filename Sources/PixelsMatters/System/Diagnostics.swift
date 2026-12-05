import CoreGraphics
import Foundation

/// `PixelsMatters --dump`: prints what the app sees for each display, without changing anything.
enum Diagnostics {
    static func dump() {
        if !PrivateAPI.isVerifiedSystem {
            let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            print("macOS \(version): link mode calls were only checked on macOS \(PrivateAPI.verifiedMajorVersions), color modes and the brightness HUD are off.\n")
        }
        let channels = DDCDiscovery.servicesByFramebuffer()
        for id in Displays.activeIDs() {
            let main = CGDisplayIsMain(id) != 0 ? " · main" : ""
            print("\(Displays.name(of: id)) (id \(id))\(main)")

            let fallback = SoftwareDimming.canDim(id) ? "software dimming" : "no control"
            if let level = DisplayServicesBrightness.level(of: id) {
                print("  Brightness  DisplayServices, \(percent(level))")
            } else if let channel = DDCDiscovery.framebufferPath(of: id).flatMap({ channels[$0] }) {
                switch channel.readBlocking(DDCPacket.brightness) {
                case let .value(current, maximum):
                    print("  Brightness  DDC, \(current)/\(maximum)")
                case .noData:
                    print("  Brightness  DDC, write-only (the display does not report its level)")
                case .noResponse:
                    print("  Brightness  no DDC answer: \(fallback)")
                }
            } else {
                print("  Brightness  \(fallback)")
            }

            let modes = Displays.modes(of: id).map(ModeInfo.init)
            let currentMode = CGDisplayCopyDisplayMode(id).map(ModeInfo.init)
            let plan = ResolutionPlanner.plan(modes: modes, current: currentMode)
            let describe = { (step: ResolutionStep) in
                "\(step.width)×\(step.height)\(step.isHiDPI ? "" : " 1x") \(plan.percent(of: step))%"
            }
            let current = plan.currentIndex.map { describe(plan.steps[$0]) } ?? "?"
            let sharpness = plan.currentIndex.map { plan.sharpness(of: plan.steps[$0]).label } ?? "?"
            print("  Resolution  \(current) (\(sharpness)) · \(plan.steps.count) steps out of \(modes.count) modes, 100% = \(plan.referenceWidth) pt")
            if let currentMode {
                let rates = RefreshRates.available(in: modes, for: currentMode).map(RefreshRates.label)
                print("  Refresh     \(RefreshRates.label(currentMode.refreshRate)) (available: \(rates.joined(separator: ", ")))")
            }
            let presets = DisplayPresets.list(for: id)
            if !presets.isEmpty {
                let active = DisplayPresets.activeIndex(of: id)
                print("  Preset      " + presets.map { $0.index == active ? "[\($0.name)]" : $0.name }.joined(separator: ", "))
            }
            print("              " + plan.steps.map(describe).joined(separator: ", "))

            if let target = ResolutionOverride.Target(display: id, plan: plan) {
                let installed = ResolutionOverride.sizes(in: ResolutionOverride.readPlist(at: target.path))
                let state = switch ResolutionOverride.status(of: target, modes: modes) {
                case .active: "PixelsMatters, active"
                case .pendingActivation: "PixelsMatters, installed, active at next connection"
                case .outdated: "PixelsMatters, needs an update"
                case .foreign: "another app's (\(installed?.count ?? 0) entries)"
                case .notInstalled: "none"
                }
                print("  Override    \(state) — \(target.path)")
            } else if plan.isRetinaCapable {
                print("  Override    unavailable: no mode is flagged native, the panel size is a guess")
            }

            let colors = ColorModes.list(for: id)
            let labels = colors.modes.enumerated().map { $0.offset == colors.current ? "[\($0.element.label)]" : $0.element.label }
            print("  Color       " + labels.joined(separator: ", "))
            if let current = colors.current.map({ colors.modes[$0] }), let warning = current.warning {
                print("  ⚠︎           \(warning) — recommended: \(ColorMode.recommended(among: colors.modes)?.label ?? "none")")
            }
            print("  HDR         \(ColorModes.supportsHDR(id) ? (ColorModes.isHDREnabled(id) ? "on" : "off") : "not supported")")
        }
    }

    private static func percent(_ level: Double) -> String {
        "\(Int((level * 100).rounded()))%"
    }
}
