import AppKit
import CoreGraphics

/// Where the switcher's windows come from — the system here, synthetic windows in the lab.
@MainActor
protocol WindowSourceProviding: AnyObject {
    func snapshot() -> WindowSnapshot
}

/// What the focus tracker reads of the windows — the system here, made-up windows in tests.
@MainActor
protocol FocusSourceProviding: AnyObject {
    var filter: EnumerationFilter { get }
    /// On-screen windows of regular apps, front to back.
    func onScreenEntries(into entries: inout [CGWindowInfo])
    /// Every window of the regular apps, on screen or not: what still exists.
    func existingWindowIDs() -> Set<WindowID>
    /// The windows shown on any Space, the current one included.
    func windowsOnAllSpaces() -> Set<WindowID>
}

/// Windows from `CGWindowList` alone: two queries, about a millisecond, so the switcher
/// enumerates synchronously inside the hotkey handler. Titles need the Screen Recording
/// permission. Only windows of regular (Dock) apps, other than this one, are read.
///
/// The window server's reply is read in place rather than bridged to Swift dictionaries, and
/// every buffer is kept from one call to the next: past the system's own work, enumerating
/// allocates next to nothing.
@MainActor
final class SystemWindowSource: WindowSourceProviding, FocusSourceProviding {
    let filter = EnumerationFilter()
    private var regular = Set<ProcessID>()
    private var hidden = Set<ProcessID>()
    private var zOrder: [WindowID] = []
    private var onAllSpaces = Set<WindowID>()
    private var entries: [CGWindowInfo] = []
    private var ordered: [CGWindowInfo] = []
    private var latest = WindowSnapshot(windows: [], allIDs: [], front: nil)
    private static let ownPID = ProcessInfo.processInfo.processIdentifier

    func snapshot() -> WindowSnapshot {
        readOrdered()
        WindowList.fill(
            &latest, entries: ordered, hiddenPIDs: hidden,
            frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, filter: filter)
        return latest
    }

    /// On-screen windows of regular apps, front to back (one cheap query), written into
    /// `entries`' storage.
    func onScreenEntries(into entries: inout [CGWindowInfo]) {
        readRegularApps()
        Self.read([.optionOnScreenOnly, .excludeDesktopElements], pids: regular, into: &entries)
    }

    /// On-screen user windows, front to back — the focus history's seed at launch.
    func onScreenFrontToBack() -> [WindowID] {
        var entries: [CGWindowInfo] = []
        onScreenEntries(into: &entries)
        return entries.filter { filter.rejection(for: $0, ignoringTitle: true) == nil }
            .map(\.windowID)
    }

    /// Every window of the regular apps, on screen or not: what still exists.
    func existingWindowIDs() -> Set<WindowID> {
        readRegularApps()
        Self.read([.optionAll, .excludeDesktopElements], pids: regular, into: &entries)
        return Set(entries.lazy.map(\.windowID))
    }

    /// Every window of regular apps, z-ordered, with the hidden apps — for diagnostics.
    func diagnosticEntries() -> (entries: [CGWindowInfo], hiddenPIDs: Set<ProcessID>) {
        readOrdered()
        return (ordered, hidden)
    }

    /// The windows shown on any Space, the current one included. Unlike `CGWindowList`, it
    /// leaves out windows their app ordered out, which `CGWindowList` reports exactly like
    /// windows on another Space.
    func windowsOnAllSpaces() -> Set<WindowID> {
        readAllSpaces()
        return onAllSpaces
    }

    /// Every window of the regular apps into `ordered`, on-screen ones first, front to back.
    private func readOrdered() {
        readRegularApps()
        readZOrder()
        readAllSpaces()
        Self.read(
            [.optionAll, .excludeDesktopElements], pids: regular, spaces: onAllSpaces,
            into: &entries)
        WindowList.onScreenFirst(zOrder: zOrder, entries: entries, into: &ordered)
    }

    private func readAllSpaces() {
        onAllSpaces.removeAll(keepingCapacity: true)
        for number in NSWindow.windowNumbers(options: [.allApplications, .allSpaces]) ?? [] {
            onAllSpaces.insert(WindowID(truncatingIfNeeded: number.intValue))
        }
    }

    private func readRegularApps() {
        regular.removeAll(keepingCapacity: true)
        hidden.removeAll(keepingCapacity: true)
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != Self.ownPID {
            regular.insert(app.processIdentifier)
            if app.isHidden { hidden.insert(app.processIdentifier) }
        }
    }

    /// The on-screen windows' ids, front to back. `CGWindowListCreate` lists ids without
    /// describing each window, about four times cheaper than a second
    /// `CGWindowListCopyWindowInfo`.
    private func readZOrder() {
        zOrder.removeAll(keepingCapacity: true)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = WindowIDList.create?(options.rawValue, kCGNullWindowID) else {
            Self.read(options, pids: nil, into: &entries)
            for entry in entries { zOrder.append(entry.windowID) }
            return
        }
        let ids = list.takeRetainedValue()
        for index in 0..<CFArrayGetCount(ids) {
            // The array holds the ids themselves, not objects.
            let raw = UInt(bitPattern: CFArrayGetValueAtIndex(ids, index))
            zOrder.append(WindowID(truncatingIfNeeded: raw))
        }
    }

    /// The rows of one `CGWindowList` query owned by `pids` (every row for `nil`), written
    /// into `entries`' storage; off-screen windows in `spaces` are on another Space.
    private static func read(
        _ options: CGWindowListOption, pids: Set<ProcessID>?, spaces: Set<WindowID> = [],
        into entries: inout [CGWindowInfo]
    ) {
        entries.removeAll(keepingCapacity: true)
        guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) else { return }
        for index in 0..<CFArrayGetCount(rows) {
            let row = WindowRow(
                unsafeBitCast(CFArrayGetValueAtIndex(rows, index), to: CFDictionary.self))
            guard let pid = row.integer(kCGWindowOwnerPID).map(ProcessID.init(truncatingIfNeeded:)),
                pids?.contains(pid) ?? true,
                let number = row.integer(kCGWindowNumber),
                let layer = row.integer(kCGWindowLayer),
                let bounds = row.rect(kCGWindowBounds)
            else { continue }
            let id = WindowID(truncatingIfNeeded: number)
            let isOnScreen = row.bool(kCGWindowIsOnscreen) ?? false
            entries.append(
                CGWindowInfo(
                    windowID: id, pid: pid, layer: Int(layer),
                    bounds: Rect(
                        x: Float(bounds.minX), y: Float(bounds.minY),
                        width: Float(bounds.width), height: Float(bounds.height)),
                    isOnScreen: isOnScreen,
                    ownerName: row.string(kCGWindowOwnerName), title: row.string(kCGWindowName),
                    alpha: row.double(kCGWindowAlpha) ?? 1,
                    isOnOtherSpace: !isOnScreen && spaces.contains(id)))
        }
    }
}

/// Typed reads of one `CGWindowList` row, straight from the `CFDictionary`.
private struct WindowRow {
    let dictionary: CFDictionary

    init(_ dictionary: CFDictionary) {
        self.dictionary = dictionary
    }

    func integer(_ key: CFString) -> Int64? {
        guard let number = value(key, as: CFNumberGetTypeID(), CFNumber.self) else { return nil }
        var result: Int64 = 0
        return CFNumberGetValue(number, .sInt64Type, &result) ? result : nil
    }

    func double(_ key: CFString) -> Double? {
        guard let number = value(key, as: CFNumberGetTypeID(), CFNumber.self) else { return nil }
        var result: Double = 0
        return CFNumberGetValue(number, .float64Type, &result) ? result : nil
    }

    func bool(_ key: CFString) -> Bool? {
        value(key, as: CFBooleanGetTypeID(), CFBoolean.self).map(CFBooleanGetValue)
    }

    func string(_ key: CFString) -> String? {
        value(key, as: CFStringGetTypeID(), CFString.self).map { $0 as String }
    }

    func rect(_ key: CFString) -> CGRect? {
        value(key, as: CFDictionaryGetTypeID(), CFDictionary.self)
            .flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    private func value<T: AnyObject>(_ key: CFString, as type: CFTypeID, _: T.Type) -> T? {
        guard let raw = CFDictionaryGetValue(dictionary, Unmanaged.passUnretained(key).toOpaque())
        else { return nil }
        let object = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
        return CFGetTypeID(object) == type ? unsafeDowncast(object, to: T.self) : nil
    }
}

/// `CGWindowListCreate`, which Swift marks unavailable because its array holds raw window ids
/// rather than objects; it is looked up by name instead. `nil` if it ever disappears, and the
/// z-order is then read with `CGWindowListCopyWindowInfo`.
private enum WindowIDList {
    typealias Create = @convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?

    static let create: Create? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreate"
    )
    .map { unsafeBitCast($0, to: Create.self) }  // RTLD_DEFAULT
}
