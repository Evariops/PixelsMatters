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

        /// The file is ours to remove.
        var isOurs: Bool {
            switch self {
            case .outdated, .pendingActivation, .active: true
            case .notInstalled, .foreign: false
            }
        }
    }

    static func status(of target: Target, modes: [ModeInfo]) -> Status {
        status(installed: readPlist(at: target.path), system: readPlist(at: target.systemPath), native: target.native, modes: modes)
    }

    /// Whether the list is active is read from the modes macOS offers: CoreDisplay's info dictionary reports the
    /// file on disk, not the list WindowServer loaded when the display was attached.
    static func status(installed: [String: Any]?, system: [String: Any]?, native: PixelSize, modes: [ModeInfo]) -> Status {
        guard let list = installed?[key] as? [Data] else { return .notInstalled }
        guard isOurs(installed, native: native) else { return .foreign }
        let installedEntries = Set(list)
        // Sizes kept for the modes in use come on top.
        guard Set(allEntries(native: native, system: system)).isSubset(of: installedEntries) else { return .outdated }
        return isLoaded(native: native, modes: modes) ? .active : .pendingActivation
    }

    /// Whether PixelsMatters wrote the file, rather than another app or Apple.
    static func isOurs(_ plist: [String: Any]?, native: PixelSize) -> Bool {
        guard let list = plist?[key] as? [Data] else { return false }
        return plist?[markerKey] != nil || Set(list) == Set(entries(native: native).map(encode))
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
    init?(vendor: UInt32, product: UInt32, plan: ResolutionPlan) {
        guard plan.isRetinaCapable, plan.isNativeReported, plan.nativeHeight > 0 else { return nil }
        self.init(vendor: vendor, product: product, native: PixelSize(width: plan.nativeWidth, height: plan.nativeHeight))
    }
}

enum OverrideInstallError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: String(localized: "Installation cancelled.")
        case let .failed(message): String(localized: "Resolutions unchanged: \(message)")
        }
    }
}

/// Writes the override as root, after backing up the current file to ~/Library/Application Support/PixelsMatters/Backups,
/// and takes it away again.
///
/// The file stays root's, like the folder it lives in, which WindowServer reads for every user: each change asks
/// for an administrator's password. The content travels inside the command, never through a file another process
/// could swap while the dialog is up.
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

        let prompt = String(localized: "PixelsMatters wants to install intermediate resolutions for “\(displayName)”.")
        try await write(data, to: target, prompt: prompt)
    }

    /// Puts back what was there before PixelsMatters: another app's list, from the backups, or nothing, and macOS
    /// goes by its own file again.
    static func remove(_ target: ResolutionOverride.Target, displayName: String) async throws {
        guard ResolutionOverride.isOurs(ResolutionOverride.readPlist(at: target.path), native: target.native) else { return }
        let prompt = String(localized: "PixelsMatters wants to remove the intermediate resolutions of “\(displayName)”.")
        if let previous = previousOverride(of: target, in: backupsFolder) {
            try await write(previous, to: target, prompt: prompt)
            return
        }
        let script = removeScript(folder: target.folder, file: target.path, checkedFolders: checkedFolders(for: target))
        try await runOffThePool { try runPrivileged(script, prompt: prompt) }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw OverrideInstallError.failed(String(localized: "the file is still there"))
        }
    }

    private static func write(_ data: Data, to target: ResolutionOverride.Target, prompt: String) async throws {
        let script = installScript(data: data, folder: target.folder, file: target.path, checkedFolders: checkedFolders(for: target))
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

    /// The command root runs. It creates the folders, checks them, writes the content to a fresh file beside the
    /// target, then renames it over the target: a link planted there is replaced, never followed.
    static func installScript(data: Data, folder: String, file: String, checkedFolders: [String], owner: uid_t = 0) -> String {
        """
        set -e
        umask 022
        /bin/mkdir -p \(shellQuoted(folder))
        \(folderCheck(checkedFolders, owner: owner))
        tmp=$(/usr/bin/mktemp \(shellQuoted(folder + "/.pixelsmatters.XXXXXX")))
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/printf '%s' '\(data.base64EncodedString())' | /usr/bin/base64 --decode > "$tmp"
        /bin/chmod 644 "$tmp"
        /bin/mv -f "$tmp" \(shellQuoted(file))
        trap - EXIT
        """
    }

    /// Takes the file away, and the display's folder when nothing else is in it. `rm` removes a link, not what it
    /// points to.
    static func removeScript(folder: String, file: String, checkedFolders: [String], owner: uid_t = 0) -> String {
        """
        set -e
        \(folderCheck(checkedFolders, owner: owner))
        /bin/rm -f \(shellQuoted(file))
        /bin/rmdir \(shellQuoted(folder)) 2>/dev/null || true
        """
    }

    /// Refuses a folder that is a link, does not belong to `owner` or is writable by others. The reason goes to the
    /// error output, which AppleScript reports.
    private static func folderCheck(_ folders: [String], owner: uid_t) -> String {
        """
        for d in \(folders.map(shellQuoted).joined(separator: " ")); do
          if [ -L "$d" ] || [ "$(/usr/bin/stat -f %u "$d")" != \(owner) ] || [ $(( 0$(/usr/bin/stat -f %Lp "$d") & 022 )) -ne 0 ]; then
            echo "unsafe folder: $d" >&2; exit 3
          fi
        done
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

    private static var backupsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PixelsMatters/Backups", isDirectory: true)
    }

    private static func backupPrefix(of target: ResolutionOverride.Target) -> String {
        "DisplayVendorID-\(String(target.vendor, radix: 16))_DisplayProductID-\(String(target.product, radix: 16))_"
    }

    private static func backups(of target: ResolutionOverride.Target, in folder: URL) throws -> [String] {
        // Time stamps sort as they read.
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(backupPrefix(of: target)) }.sorted()
    }

    /// The last file of another app PixelsMatters replaced, nil when there was none.
    static func previousOverride(of target: ResolutionOverride.Target, in folder: URL) -> Data? {
        let paths = ((try? backups(of: target, in: folder)) ?? []).map { folder.appendingPathComponent($0).path }
        let previous = paths.last { path in
            ResolutionOverride.readPlist(at: path).map { !ResolutionOverride.isOurs($0, native: target.native) } ?? false
        }
        return previous.flatMap { FileManager.default.contents(atPath: $0) }
    }

    private static func backUp(_ target: ResolutionOverride.Target) throws {
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        let manager = FileManager.default
        let folder = backupsFolder
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        try manager.copyItem(atPath: target.path, toPath: folder.appendingPathComponent(backupPrefix(of: target) + stamp + ".plist").path)
        for name in prunedBackups(try backups(of: target, in: folder)) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The backups to delete, oldest first: all but the first and the most recent.
    static func prunedBackups(_ sortedNames: [String]) -> [String] {
        guard sortedNames.count > keptBackups else { return [] }
        return Array(sortedNames.dropFirst().dropLast(keptBackups - 1))
    }

    // MARK: Privileged run

    /// AppleScript's `with administrator privileges`, the supported way to run one command as root from an app
    /// without a helper of its own. AuthorizationExecuteWithPrivileges would also take Touch ID, but Apple has
    /// deprecated it since 10.7, and it does not tell how the command ended.
    private static func runPrivileged(_ script: String, prompt: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // The command and the prompt are arguments of the AppleScript, never part of its source.
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            script, prompt,
        ]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        // Before waiting: a full pipe would block the tool.
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
        throw failure(from: String(decoding: output, as: UTF8.self), status: process.terminationStatus)
    }

    /// osascript ends its errors with their number, -128 when the user dismissed the dialog:
    /// "43:140: execution error: unsafe folder: /Library/Displays (3)".
    static func failure(from output: String, status: Int32) -> OverrideInstallError {
        let output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.hasSuffix("(-128)") { return .cancelled }
        guard !output.isEmpty else { return .failed(String(localized: "the installer stopped (\(String(status)))")) }
        return .failed(output.range(of: "execution error: ").map { String(output[$0.upperBound...]) } ?? output)
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
