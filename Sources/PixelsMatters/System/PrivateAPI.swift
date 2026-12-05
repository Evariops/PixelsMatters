import CoreGraphics
import Foundation
import IOKit

/// Private macOS display APIs, resolved at runtime with dlsym so that a missing symbol on a future
/// macOS degrades the matching feature instead of preventing the app from launching.
///
/// Signatures were checked against the SkyLight disassembly of macOS 27 on Apple Silicon.
enum PrivateAPI {
    // MARK: Frameworks

    nonisolated(unsafe) private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    nonisolated(unsafe) private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    nonisolated(unsafe) private static let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
    nonisolated(unsafe) private static let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)

    private static func resolve<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as _: T.Type) -> T? {
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }

    // MARK: Version gate

    /// The macOS versions whose frameworks the signatures below were checked against.
    static let verifiedMajorVersions = 27...27
    static let isVerifiedSystem = verifiedMajorVersions.contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)

    /// For the link mode calls: they fill a buffer of undocumented records and take one in registers, so a changed
    /// signature corrupts memory instead of failing, and no other app is known to call them. They are only resolved
    /// on a verified macOS; elsewhere their feature is hidden, as if the symbol were missing.
    ///
    /// Some other calls below fill buffers too, at lower risk: DisplayServicesGetBrightness and IOAVServiceReadI2C,
    /// which MonitorControl and m1ddc also call (a change would be widely noticed), and SLSGetCurrentDisplayMode,
    /// which writes a single Int32. They stay on everywhere.
    ///
    /// Only the major version is checked: requiring each minor update to be verified would hide the color menu
    /// after every point release, for signatures that change, if ever, with a major one.
    private static func resolveVerified<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
        isVerifiedSystem ? resolve(handle, name, as: type) : nil
    }

    // MARK: DisplayServices (built-in and Apple-controlled displays)

    typealias CanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool
    typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    static let canChangeBrightness = resolve(displayServices, "DisplayServicesCanChangeBrightness", as: CanChangeBrightnessFn.self)
    static let getBrightness = resolve(displayServices, "DisplayServicesGetBrightness", as: GetBrightnessFn.self)
    static let setBrightness = resolve(displayServices, "DisplayServicesSetBrightness", as: SetBrightnessFn.self)

    // MARK: SkyLight (HDR and link "output modes": bit depth, range, EOTF, pixel encoding)

    typealias DisplayBoolFn = @convention(c) (CGDirectDisplayID) -> Bool
    typealias SetHDRFn = @convention(c) (CGDirectDisplayID, Bool) -> Int32
    typealias GetCurrentModeFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> Int32
    /// (display, modeNumber, descriptions[16 bytes each], inOutCount, outCurrentIndex)
    typealias GetLinkDescriptionsFn = @convention(c) (
        CGDirectDisplayID, Int32, UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>?
    ) -> Int32
    /// The 16-byte link description is passed by value, i.e. in two 64-bit registers on arm64.
    typealias SetOutputModeFn = @convention(c) (CGDirectDisplayID, UInt64, UInt64) -> Int32

    static let supportsHDR = resolve(skyLight, "SLSDisplaySupportsHDRMode", as: DisplayBoolFn.self)
    static let isHDREnabled = resolve(skyLight, "SLSDisplayIsHDRModeEnabled", as: DisplayBoolFn.self)
    static let setHDREnabled = resolve(skyLight, "SLSDisplaySetHDRModeEnabled", as: SetHDRFn.self)
    static let getCurrentDisplayMode = resolve(skyLight, "SLSGetCurrentDisplayMode", as: GetCurrentModeFn.self)
    static let getLinkDescriptions = resolveVerified(skyLight, "SLSGetDisplayOutputModeLinkDescriptions", as: GetLinkDescriptionsFn.self)
    static let setOutputMode = resolveVerified(skyLight, "SLSSetDisplayOutputMode", as: SetOutputModeFn.self)

    // MARK: SkyLight display presets (reference modes of XDR panels)

    typealias PresetIndexFn = @convention(c) (CGDirectDisplayID) -> Int32
    typealias CopyPresetFn = @convention(c) (CGDirectDisplayID, Int) -> Unmanaged<CFDictionary>?
    typealias PresetValidFn = @convention(c) (CGDirectDisplayID, Int) -> Bool
    typealias SetPresetFn = @convention(c) (CGDirectDisplayID, Int) -> Int32

    static let presetCount = resolve(skyLight, "SLSDisplayGetPresetCount", as: PresetIndexFn.self)
    static let activePresetIndex = resolve(skyLight, "SLSDisplayGetActivePresetIndex", as: PresetIndexFn.self)
    static let copyPreset = resolve(skyLight, "SLSDisplayCopyPreset", as: CopyPresetFn.self)
    static let isPresetValid = resolve(skyLight, "SLSDisplayIsPresetValid", as: PresetValidFn.self)
    static let setActivePresetIndex = resolve(skyLight, "SLSDisplaySetActivePresetIndex", as: SetPresetFn.self)

    // MARK: CoreDisplay

    typealias CreateInfoDictionaryFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    static let createInfoDictionary = resolve(coreDisplay, "CoreDisplay_DisplayCreateInfoDictionary", as: CreateInfoDictionaryFn.self)

    // MARK: IOKit AV service (DDC/CI over the Apple Silicon display coprocessor)

    typealias AVServiceCreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias AVServiceI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    static let avServiceCreate = resolve(ioKit, "IOAVServiceCreateWithService", as: AVServiceCreateFn.self)
    static let avServiceReadI2C = resolve(ioKit, "IOAVServiceReadI2C", as: AVServiceI2CFn.self)
    static let avServiceWriteI2C = resolve(ioKit, "IOAVServiceWriteI2C", as: AVServiceI2CFn.self)
}
