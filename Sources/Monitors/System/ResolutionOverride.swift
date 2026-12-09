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
///
/// A file in /Library replaces Apple's own in /System as a whole, it does not add to it: ours starts from
/// Apple's, keeps its entries and keys, and adds our sizes.
enum ResolutionOverride {
    static let root = "/Library/Displays/Contents/Resources/Overrides"
    static let systemRoot = "/System/Library/Displays/Contents/Resources/Overrides"
    static let key = "scale-resolutions"
    /// Marks the file as ours. Files written before it hold exactly the list `entries(native:)` builds.
    static let markerKey = "com.evariops.pixelsmatters.version"
    static let listVersion = 1

    /// Gap between two notches, as a share of the 100% width.
    static let stepRatio = 0.015

    struct Target: Equatable, Sendable {
        var vendor: UInt32
        var product: UInt32
        /// Panel size in pixels.
        var native: PixelSize

        private var relativeFolder: String { "DisplayVendorID-\(String(vendor, radix: 16))" }
        private var fileName: String { "DisplayProductID-\(String(product, radix: 16))" }
        var folder: String { "\(ResolutionOverride.root)/\(relativeFolder)" }
        var path: String { "\(folder)/\(fileName)" }
        /// Apple's override for the display, if macOS ships one.
        var systemPath: String { "\(ResolutionOverride.systemRoot)/\(relativeFolder)/\(fileName)" }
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

    /// What the file declares: Apple's entries as they are (some carry flags), then ours, then the backing sizes of
    /// the modes in use. WindowServer restores each display's mode and place at startup from what it saved for the
    /// displays connected; when one of those modes is gone, it resets them all, resolution and arrangement. A size
    /// from an earlier list, BetterDisplay's or ours, stays as long as a display uses it.
    static func allEntries(native: PixelSize, system: [String: Any]?, keeping inUse: [PixelSize] = []) -> [Data] {
        var entries = (system?[key] as? [Data]) ?? []
        var known = Set(entries)
        for entry in self.entries(native: native).map(encode) + inUse.map(encode) where known.insert(entry).inserted {
            entries.append(entry)
        }
        return entries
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

    /// The override file: Apple's keys, overlaid with those of the file in place, then our list and marker.
    static func plist(for target: Target, existing: [String: Any]?, system: [String: Any]?, keeping inUse: [PixelSize] = []) throws -> Data {
        var dictionary = system ?? [:]
        for (key, value) in existing ?? [:] { dictionary[key] = value }
        dictionary["DisplayVendorID"] = Int(target.vendor)
        dictionary["DisplayProductID"] = Int(target.product)
        dictionary[key] = allEntries(native: target.native, system: system, keeping: inUse)
        dictionary[markerKey] = listVersion
        return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    }

    static func readPlist(at path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func sizes(in plist: [String: Any]?) -> Set<PixelSize>? {
        (plist?[key] as? [Data]).map { Set($0.compactMap(decode)) }
    }

    enum Status: Equatable, Sendable {
        /// No `scale-resolutions` in /Library.
        case notInstalled
        /// Another app's list (BetterDisplay's, for instance): installing ours replaces it.
        case foreign
        /// Ours, written by an earlier version or without Apple's entries: installing again brings it up to date.
        case outdated
        /// Ours is on disk; macOS reads it when the display is attached again.
        case pendingActivation
        case active
    }

    static func status(of target: Target, modes: [ModeInfo]) -> Status {
        status(installed: readPlist(at: target.path), system: readPlist(at: target.systemPath), native: target.native, modes: modes)
    }

    /// Whether the list is active is read from the modes macOS offers: CoreDisplay's info dictionary reports the
    /// file on disk, not the list WindowServer loaded when the display was attached.
    static func status(installed: [String: Any]?, system: [String: Any]?, native: PixelSize, modes: [ModeInfo]) -> Status {
        guard let list = installed?[key] as? [Data] else { return .notInstalled }
        let installedEntries = Set(list)
        let isOurs = installed?[markerKey] != nil || installedEntries == Set(entries(native: native).map(encode))
        guard isOurs else { return .foreign }
        // Sizes kept for the modes in use come on top.
        guard Set(allEntries(native: native, system: system)).isSubset(of: installedEntries) else { return .outdated }
        return isLoaded(native: native, modes: modes) ? .active : .pendingActivation
    }

    /// Each target size yields at least a 1x mode once the list is loaded. A few may be missing (a size the GPU
    /// or the panel turns down), none of the ones from another list are expected to match.
    static func isLoaded(native: PixelSize, modes: [ModeInfo]) -> Bool {
        let offered = Set(modes.filter(\.isUsable).map { PixelSize(width: $0.width, height: $0.height) })
        let targets = targetSizes(native: native)
        return targets.filter(offered.contains).count * 10 >= targets.count * 9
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
        case .cancelled: String(localized: "Installation cancelled.")
        case let .failed(message): String(localized: "Installation failed: \(message)")
        }
    }
}

/// Writes the override as root, after backing up the current file to ~/Library/Application Support/PixelsMatters/Backups.
///
/// The file stays root's, like the folder it lives in, which WindowServer reads for every user: each install asks
/// for approval (Touch ID or password). The content travels inside the command, never through a file another
/// process could swap while the dialog is up.
enum OverrideInstaller {
    /// Backups kept per display: the first one, which holds what was there before PixelsMatters, and the latest.
    static let keptBackups = 5

    /// `inUse`: the backing sizes of the modes the target's displays run, kept in the list.
    static func install(_ target: ResolutionOverride.Target, displayName: String, keeping inUse: [PixelSize]) async throws {
        let data = try ResolutionOverride.plist(
            for: target,
            existing: ResolutionOverride.readPlist(at: target.path),
            system: ResolutionOverride.readPlist(at: target.systemPath),
            keeping: inUse
        )
        if FileManager.default.contents(atPath: target.path) == data { return }
        try backUp(target)

        let script = installScript(data: data, folder: target.folder, file: target.path, checkedFolders: checkedFolders(for: target))
        let prompt = String(localized: "PixelsMatters wants to install intermediate resolutions for “\(displayName)”.")
        try await runOffThePool { try runPrivileged(script, prompt: prompt) }

        guard FileManager.default.contents(atPath: target.path) == data else {
            throw OverrideInstallError.failed(String(localized: "the file was not written"))
        }
    }

    /// Every folder from /Library/Displays down to the display's: whoever can write one of them could redirect root.
    private static func checkedFolders(for target: ResolutionOverride.Target) -> [String] {
        var folders: [String] = []
        var path = "/Library/Displays"
        folders.append(path)
        for component in target.folder.dropFirst(path.count).split(separator: "/") {
            path += "/\(component)"
            folders.append(path)
        }
        return folders
    }

    /// The command root runs. It creates the folders, refuses any of them that is a link, does not belong to
    /// `owner` or is writable by others, writes the content to a fresh file beside the target, then renames it over
    /// the target: a link planted there is replaced, never followed. The first line of output is the shell's PID,
    /// so that the caller reaps that process and no other.
    static func installScript(data: Data, folder: String, file: String, checkedFolders: [String], owner: uid_t = 0) -> String {
        let folders = checkedFolders.map(shellQuoted).joined(separator: " ")
        return """
        exec 2>&1
        echo $$
        set -e
        umask 022
        /bin/mkdir -p \(shellQuoted(folder))
        for d in \(folders); do
          if [ -L "$d" ] || [ "$(/usr/bin/stat -f %u "$d")" != \(owner) ] || [ $(( 0$(/usr/bin/stat -f %Lp "$d") & 022 )) -ne 0 ]; then
            echo "unsafe folder: $d"; exit 3
          fi
        done
        tmp=$(/usr/bin/mktemp \(shellQuoted(folder + "/.pixelsmatters.XXXXXX")))
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/printf '%s' '\(data.base64EncodedString())' | /usr/bin/base64 --decode > "$tmp"
        /bin/chmod 644 "$tmp"
        /bin/mv -f "$tmp" \(shellQuoted(file))
        trap - EXIT
        """
    }

    /// The authorization dialog and the tool block their thread: keep them off Swift's cooperative pool.
    private static func runOffThePool(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    private static func backUp(_ target: ResolutionOverride.Target) throws {
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        let manager = FileManager.default
        let folder = manager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PixelsMatters/Backups", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let prefix = "DisplayVendorID-\(String(target.vendor, radix: 16))_DisplayProductID-\(String(target.product, radix: 16))_"
        try manager.copyItem(atPath: target.path, toPath: folder.appendingPathComponent(prefix + stamp + ".plist").path)

        // Time stamps sort as they read.
        let names = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(prefix) }.sorted()
        for name in prunedBackups(names) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The backups to delete, oldest first: all but the first and the most recent.
    static func prunedBackups(_ sortedNames: [String]) -> [String] {
        guard sortedNames.count > keptBackups else { return [] }
        return Array(sortedNames.dropFirst().dropLast(keptBackups - 1))
    }

    // MARK: Privileged run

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

    private static func runPrivileged(_ script: String, prompt: String) throws {
        if let executeWithPrivileges {
            try runWithAuthorization(script, prompt: prompt, execute: executeWithPrivileges)
        } else {
            let appleScript = "do shell script \(appleScriptQuoted(script)) with prompt \(appleScriptQuoted(prompt)) with administrator privileges"
            try runAppleScript(appleScript)
        }
    }

    private static func runWithAuthorization(_ script: String, prompt: String, execute: ExecuteWithPrivilegesFn) throws {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let authorization = reference else {
            throw OverrideInstallError.failed(String(localized: "authorization unavailable"))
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
        guard status == errAuthorizationSuccess else { throw OverrideInstallError.failed(String(localized: "authorization denied (\(String(status)))")) }

        // One call per string: the macOS 26 SDK cannot infer a mapped literal here.
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("-c"), strdup(script), nil]
        defer { arguments.forEach { free($0) } }
        var pipe: UnsafeMutablePointer<FILE>?
        let result = arguments.withUnsafeBufferPointer { execute(authorization, "/bin/sh", [], $0.baseAddress!, &pipe) }
        guard result == errAuthorizationSuccess else { throw OverrideInstallError.failed(String(localized: "could not run the installer (\(String(result)))")) }

        // The tool runs asynchronously; its output closes when it exits.
        var lines: [String] = []
        if let pipe {
            var buffer = [CChar](repeating: 0, count: 512)
            while fgets(&buffer, Int32(buffer.count), pipe) != nil {
                let line = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                lines.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            fclose(pipe)
        }
        // AuthorizationExecuteWithPrivileges does not tell the tool's PID: the script prints it. The trampoline
        // execs the shell, so that PID is our child's.
        guard let pid = lines.first.flatMap({ pid_t($0) }) else { return }
        var exitStatus: Int32 = 0
        guard waitpid(pid, &exitStatus, 0) == pid else { return }
        let exited = exitStatus & 0x7F == 0
        let code = (exitStatus >> 8) & 0xFF
        if !exited || code != 0 {
            let message = lines.dropFirst().joined(separator: " ")
            throw OverrideInstallError.failed(message.isEmpty ? String(localized: "the installer stopped (\(String(exitStatus)))") : message)
        }
    }

    private static func runAppleScript(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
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
