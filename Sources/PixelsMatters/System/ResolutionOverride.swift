import CoreGraphics
import Foundation

struct PixelSize: Hashable, Sendable, Comparable {
    var width: Int
    var height: Int

    static func < (lhs: PixelSize, rhs: PixelSize) -> Bool {
        (lhs.width, lhs.height) < (rhs.width, rhs.height)
    }
}

/// The `scale-resolutions` display override macOS reads from /Library/Displays.
///
/// Each entry is a backing-store size, two big-endian UInt32. An entry W × H yields a 1x mode W × H
/// (if it fits the panel) and a Retina mode W/2 × H/2 (if the GPU accepts it). This was checked against
/// the modes produced by BetterDisplay's override on an LG UltraFine 6K: 8-byte entries are enough,
/// its 16-byte variants (flags 0x9, 0x200000) add no mode.
enum ResolutionOverride {
    static let root = "/Library/Displays/Contents/Resources/Overrides"
    static let key = "scale-resolutions"

    /// Gap between two notches, as a share of the 100% width.
    static let stepRatio = 0.015

    struct Target: Equatable, Sendable {
        var vendor: UInt32
        var product: UInt32
        /// Panel size in pixels.
        var native: PixelSize

        var folder: String { "\(ResolutionOverride.root)/DisplayVendorID-\(String(vendor, radix: 16))" }
        var path: String { "\(folder)/DisplayProductID-\(String(product, radix: 16))" }
    }

    /// "Looks like" sizes from 100% (Retina 1:1, half the panel) to native, about 1.5% apart,
    /// widths on multiples of 8, heights following the panel's aspect ratio.
    static func targetSizes(native: PixelSize) -> [PixelSize] {
        let reference = native.width / 2
        let step = max(8, Int((Double(reference) * stepRatio / 8).rounded()) * 8)
        var widths = Array(stride(from: reference, through: native.width, by: step))
        if widths.last != native.width { widths.append(native.width) }
        return widths.map { width in
            PixelSize(width: width, height: (width * native.height + native.width / 2) / native.width)
        }
    }

    /// Backing sizes to declare: each target at 1x (for the 1x mode) and at 2x (for its Retina version).
    static func entries(native: PixelSize) -> [PixelSize] {
        let sizes = targetSizes(native: native)
        let all = sizes + sizes.map { PixelSize(width: $0.width * 2, height: $0.height * 2) }
        return Array(Set(all)).sorted()
    }

    static func encode(_ size: PixelSize) -> Data {
        var bytes = Data(count: 8)
        withUnsafeBytes(of: UInt32(size.width).bigEndian) { bytes.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: UInt32(size.height).bigEndian) { bytes.replaceSubrange(4..<8, with: $0) }
        return bytes
    }

    static func decode(_ data: Data) -> PixelSize? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data.prefix(8))
        let width = bytes[0..<4].reduce(0) { $0 << 8 | Int($1) }
        let height = bytes[4..<8].reduce(0) { $0 << 8 | Int($1) }
        return PixelSize(width: width, height: height)
    }

    /// The override file: the existing one with its `scale-resolutions` replaced by ours, other keys kept.
    static func plist(for target: Target, existing: [String: Any]?) throws -> Data {
        var dictionary = existing ?? [:]
        dictionary["DisplayVendorID"] = Int(target.vendor)
        dictionary["DisplayProductID"] = Int(target.product)
        dictionary[key] = entries(native: target.native).map(encode)
        return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    }

    static func existingPlist(for target: Target) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: target.path) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func sizes(in plist: [String: Any]?) -> Set<PixelSize>? {
        (plist?[key] as? [Data]).map { Set($0.compactMap(decode)) }
    }

    /// The list WindowServer actually loaded when the display was attached.
    static func loadedSizes(of display: CGDirectDisplayID) -> Set<PixelSize>? {
        guard let info = PrivateAPI.createInfoDictionary?(display)?.takeRetainedValue() as? [String: Any] else { return nil }
        return sizes(in: info)
    }

    enum Status: Equatable, Sendable {
        /// No `scale-resolutions` on disk.
        case notInstalled
        /// Another app's list (BetterDisplay's, for instance): installing ours replaces it.
        case foreign
        /// Ours is on disk; macOS reads it when the display is attached again.
        case pendingActivation
        case active
    }

    static func status(of target: Target, display: CGDirectDisplayID) -> Status {
        status(installed: sizes(in: existingPlist(for: target)), loaded: loadedSizes(of: display), native: target.native)
    }

    static func status(installed: Set<PixelSize>?, loaded: Set<PixelSize>?, native: PixelSize) -> Status {
        guard let installed else { return .notInstalled }
        let ours = Set(entries(native: native))
        guard installed == ours else { return .foreign }
        return loaded == ours ? .active : .pendingActivation
    }
}

extension ResolutionOverride.Target {
    /// Only Retina-capable panels get one, and only when macOS reports their native size: their 100% is half
    /// the panel, which the override fills up to native. A guessed size would write wrong resolutions.
    init?(display: CGDirectDisplayID, plan: ResolutionPlan) {
        guard plan.isRetinaCapable, plan.isNativeReported, plan.nativeHeight > 0 else { return nil }
        self.init(
            vendor: CGDisplayVendorNumber(display),
            product: CGDisplayModelNumber(display),
            native: PixelSize(width: plan.nativeWidth, height: plan.nativeHeight)
        )
    }
}

enum OverrideInstallError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: "Installation cancelled."
        case let .failed(message): "Installation failed: \(message)"
        }
    }
}

/// Writes the override, after backing up the current file to ~/Library/Application Support/PixelsMatters/Backups.
///
/// The Overrides folders belong to root, but the files in them may belong to the user: BetterDisplay leaves
/// them that way, and WindowServer reads them all the same. When the file is already writable, there is no
/// prompt at all. Otherwise the system authorization dialog (Touch ID or password) creates the file once and
/// hands it over to the user, who then writes the content; later updates need no prompt either.
enum OverrideInstaller {
    static func install(_ target: ResolutionOverride.Target, displayName: String) async throws {
        let data = try ResolutionOverride.plist(for: target, existing: ResolutionOverride.existingPlist(for: target))
        try backUp(target)
        if try writeInPlace(data, to: target.path) { return }

        // Root only creates the file in its own folder and gives it away: it never copies content the user's
        // processes could swap for a link to a protected file while the dialog is up.
        let command = [
            "/bin/mkdir -p \(shellQuoted(target.folder))",
            "/usr/bin/touch \(shellQuoted(target.path))",
            "/usr/sbin/chown -h \(getuid()):\(getgid()) \(shellQuoted(target.path))",
            "/bin/chmod -h 644 \(shellQuoted(target.path))",
        ].joined(separator: " && ")
        let prompt = "PixelsMatters wants to install intermediate resolutions for “\(displayName)”."
        try await runOffThePool { try runPrivileged(command, prompt: prompt) }

        // AuthorizationExecuteWithPrivileges does not report the tool's exit status: check the result instead.
        guard try writeInPlace(data, to: target.path), FileManager.default.contents(atPath: target.path) == data else {
            throw OverrideInstallError.failed("the file was not written")
        }
    }

    /// The authorization dialog and the tool block their thread: keep them off Swift's cooperative pool.
    private static func runOffThePool(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    /// Rewrites a file the user can already write. Its folder belongs to root, so no atomic replace:
    /// truncate, then write. Returns false when the file is missing or not writable.
    static func writeInPlace(_ data: Data, to path: String) throws -> Bool {
        guard FileManager.default.isWritableFile(atPath: path) else { return false }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        return true
    }

    private static func backUp(_ target: ResolutionOverride.Target) throws {
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PixelsMatters/Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let name = "DisplayVendorID-\(String(target.vendor, radix: 16))_DisplayProductID-\(String(target.product, radix: 16))_\(stamp).plist"
        try FileManager.default.copyItem(atPath: target.path, toPath: folder.appendingPathComponent(name).path)
    }

    // MARK: Privileged copy

    private typealias ExecuteWithPrivilegesFn = @convention(c) (
        AuthorizationRef, UnsafePointer<CChar>, AuthorizationFlags,
        UnsafePointer<UnsafeMutablePointer<CChar>?>, UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?
    ) -> OSStatus

    /// Deprecated and hidden from Swift, but still exported; it shows the system authorization dialog,
    /// which offers Touch ID. AppleScript's `with administrator privileges` only takes a password.
    private static let executeWithPrivileges: ExecuteWithPrivilegesFn? = {
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(security, "AuthorizationExecuteWithPrivileges") else { return nil }
        return unsafeBitCast(symbol, to: ExecuteWithPrivilegesFn.self)
    }()

    private static func runPrivileged(_ command: String, prompt: String) throws {
        if let executeWithPrivileges {
            try runWithAuthorization(command, prompt: prompt, execute: executeWithPrivileges)
        } else {
            let script = "do shell script \(appleScriptQuoted(command)) with prompt \(appleScriptQuoted(prompt)) with administrator privileges"
            try runAppleScript(script)
        }
    }

    private static func runWithAuthorization(_ command: String, prompt: String, execute: ExecuteWithPrivilegesFn) throws {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let authorization = reference else {
            throw OverrideInstallError.failed("authorization unavailable")
        }
        defer { AuthorizationFree(authorization, [.destroyRights]) }

        let status = kAuthorizationRightExecute.withCString { rightName in
            kAuthorizationEnvironmentPrompt.withCString { promptName in
                prompt.withCString { promptText in
                    var right = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                    var promptItem = AuthorizationItem(
                        name: promptName, valueLength: strlen(promptText),
                        value: UnsafeMutableRawPointer(mutating: promptText), flags: 0
                    )
                    return withUnsafeMutablePointer(to: &right) { rightPointer in
                        withUnsafeMutablePointer(to: &promptItem) { promptPointer in
                            var rights = AuthorizationRights(count: 1, items: rightPointer)
                            var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                            return AuthorizationCopyRights(
                                authorization, &rights, &environment, [.interactionAllowed, .extendRights, .preAuthorize], nil
                            )
                        }
                    }
                }
            }
        }
        if status == errAuthorizationCanceled { throw OverrideInstallError.cancelled }
        guard status == errAuthorizationSuccess else { throw OverrideInstallError.failed("authorization denied (\(status))") }

        // One call per string: the macOS 26 SDK cannot infer a mapped literal here.
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("-c"), strdup(command), nil]
        defer { arguments.forEach { free($0) } }
        var pipe: UnsafeMutablePointer<FILE>?
        let result = arguments.withUnsafeBufferPointer { execute(authorization, "/bin/sh", [], $0.baseAddress!, &pipe) }
        guard result == errAuthorizationSuccess else { throw OverrideInstallError.failed("could not run the copy (\(result))") }

        // The tool runs asynchronously; its output closes when it exits.
        if let pipe {
            var buffer = [CChar](repeating: 0, count: 256)
            while fgets(&buffer, Int32(buffer.count), pipe) != nil {}
            fclose(pipe)
        }
        // Reap it, so that it does not linger as a zombie, and so that the file exists before we write to it.
        var exitStatus: Int32 = 0
        _ = waitpid(-1, &exitStatus, 0)
    }

    private static func runAppleScript(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        throw message.contains("-128") ? OverrideInstallError.cancelled : OverrideInstallError.failed(message)
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptQuoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
