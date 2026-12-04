import CoreGraphics
import Foundation
import IOKit

/// Private macOS display APIs, resolved at runtime with dlsym so that a missing symbol on a future
/// macOS degrades the matching feature instead of preventing the app from launching.
///
/// Signatures were checked against macOS 27 on Apple Silicon.
enum PrivateAPI {
    // MARK: Frameworks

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

    // MARK: DisplayServices (built-in and Apple-controlled displays)

    typealias CanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool
    typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    static let canChangeBrightness = resolve(displayServices, "DisplayServicesCanChangeBrightness", as: CanChangeBrightnessFn.self)
    static let getBrightness = resolve(displayServices, "DisplayServicesGetBrightness", as: GetBrightnessFn.self)
    static let setBrightness = resolve(displayServices, "DisplayServicesSetBrightness", as: SetBrightnessFn.self)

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
