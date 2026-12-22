import CoreGraphics
import Foundation
import IOKit

/// The start of a display's EDID, as the I/O Registry gives it in a display's hints: "EDID UUID", the 16 bytes from
/// the manufacturer ID to the gamma (EDID bytes 8 to 23) written as a UUID.
struct EDIDHeader: Equatable, Sendable {
    var manufacturer: String?
    var productCode: UInt16
    var week: Int
    var year: Int
    /// "1.4"
    var version: String
    var isDigital: Bool
    /// The display's color depth per channel, from EDID 1.4 on.
    var bitsPerColor: Int?
    /// The input the display says it has: "DisplayPort", "HDMI"…
    var interface: String?

    init?(uuid: String) {
        let hex = uuid.filter { $0 != "-" }
        guard hex.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        manufacturer = Manufacturers.code(vendorID: UInt32(bytes[0]) << 8 | UInt32(bytes[1]))
        productCode = UInt16(bytes[2]) | UInt16(bytes[3]) << 8
        week = Int(bytes[8])
        year = 1990 + Int(bytes[9])
        version = "\(bytes[10]).\(bytes[11])"
        let input = bytes[12]
        isDigital = input & 0x80 != 0
        let isVersion14 = bytes[10] > 1 || bytes[11] >= 4
        guard isDigital, isVersion14 else { return }
        bitsPerColor = switch (input >> 4) & 0x7 {
        case 1: 6
        case 2: 8
        case 3: 10
        case 4: 12
        case 5: 14
        case 6: 16
        default: nil
        }
        interface = switch input & 0xF {
        case 1: "DVI"
        case 2, 3: "HDMI"
        case 4: "MDDI"
        case 5: "DisplayPort"
        default: nil
        }
    }
}

/// A DisplayPort link as a USB4 DP adapter reports it, with the codes of the USB4 specification.
struct DisplayPortLink: Equatable, Sendable {
    /// 0 RBR, 1 HBR, 2 HBR2, 3 HBR3.
    var rateCode: Int
    /// 0 one lane, 1 two, 2 four.
    var laneCode: Int
    /// The bandwidth the adapter reports, in Gb/s.
    var reportedBandwidth: Double?

    var rateName: String? {
        ["RBR", "HBR", "HBR2", "HBR3"].indices.contains(rateCode) ? ["RBR", "HBR", "HBR2", "HBR3"][rateCode] : nil
    }

    var laneCount: Int? {
        [1, 2, 4].indices.contains(laneCode) ? [1, 2, 4][laneCode] : nil
    }

    /// What the link carries once 8b/10b coding is taken off, in Gb/s.
    var gigabitsPerSecond: Double? {
        let perLane = [1.62, 2.7, 5.4, 8.1]
        guard perLane.indices.contains(rateCode), let laneCount else { return reportedBandwidth }
        return perLane[rateCode] * Double(laneCount) * 0.8
    }

    /// "HBR3 × 4 lanes · 25.9 Gb/s"
    var label: String { label(namingLanes: true) }

    /// "HBR3 × 4 · 25.9 Gb/s", where room is short.
    func label(namingLanes: Bool) -> String {
        var parts: [String] = []
        if let rateName, let laneCount {
            if !namingLanes {
                parts.append("\(rateName) × \(laneCount)")
            } else if laneCount == 1 {
                parts.append(String(localized: "\(rateName) × 1 lane"))
            } else {
                parts.append(String(localized: "\(rateName) × \(laneCount) lanes"))
            }
        } else {
            parts.append(String(localized: "Rate \(rateCode), lanes \(laneCode)"))
        }
        if let gigabitsPerSecond { parts.append(Connection.gigabits(gigabitsPerSecond)) }
        return parts.joined(separator: " · ")
    }
}

/// How a display is connected to the Mac.
struct Connection: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case builtIn
        /// Tunneled over Thunderbolt or USB4.
        case thunderbolt
        /// USB-C in DisplayPort alternate mode.
        case usbC
        case hdmi
        case displayPort
        case airPlay
        case virtual
    }

    var kind: Kind?
    /// Lane speed of the Thunderbolt link, as USB4 codes it: 8 Gen 2, 4 Gen 3, 2 Gen 4.
    var thunderboltSpeedCode: Int?
    /// In Gb/s.
    var thunderboltBandwidth: Double?
    /// The Thunderbolt device the display hangs on: the display itself, or a dock.
    var thunderboltDevice: String?
    var displayPort: DisplayPortLink?
    var edid: EDIDHeader?

    var transportName: String? {
        switch kind {
        case .builtIn?: String(localized: "Built-in")
        case .thunderbolt?: Self.thunderboltName(speedCode: thunderboltSpeedCode)
        case .usbC?: String(localized: "USB-C, DisplayPort Alt Mode")
        case .hdmi?: "HDMI"
        case .displayPort?: "DisplayPort"
        case .airPlay?: "AirPlay"
        case .virtual?: String(localized: "Virtual display")
        case nil: nil
        }
    }

    /// USB4 lane speeds: Gen 4 lanes are Thunderbolt 5's; Gen 3 serve Thunderbolt 3, 4 and USB4 alike.
    static func thunderboltName(speedCode: Int?) -> String {
        switch speedCode {
        case 2?: "Thunderbolt 5"
        case 4?: String(localized: "Thunderbolt 3 or 4, USB4")
        case 8?: "USB4, 20 Gb/s"
        default: "Thunderbolt"
        }
    }

    static func gigabits(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) Gb/s" : String(format: "%.1f Gb/s", value)
    }

    /// The kind of a display on a wired port, from the input its EDID declares. An EDID older than 1.4 declares none:
    /// the port tells then, from what the Mac's display engine sends on it. Nil when neither does.
    static func wiredKind(interface: String?, transport: [String: Any]?) -> Kind? {
        switch interface {
        case "HDMI"?: return .hdmi
        case "DisplayPort"?: return .displayPort
        default: break
        }
        // The engine always sends DisplayPort ("Upstream"), which a chip on the way turns into HDMI ("Downstream").
        switch transport?["Downstream"] as? String {
        case "HDMI"?: return .hdmi
        case "DP"?, "DisplayPort"?: return .displayPort
        default: return nil
        }
    }

    /// True when the picture cannot fit the DisplayPort link uncompressed: Display Stream Compression is on.
    /// Nil when it could fit, which says nothing either way.
    static func usesCompression(pixelsPerSecond: Double, bitsPerPixel: Double, link: Double) -> Bool? {
        pixelsPerSecond * bitsPerPixel / 1e9 > link ? true : nil
    }
}

/// Reads a display's connection from the I/O Registry: its EDID and DisplayPort hints, the Type-C PHY that carries
/// it, and the Thunderbolt link. Read-only, public IOKit calls; on a registry laid out otherwise, fields stay empty.
enum Connections {
    static func read(display: CGDirectDisplayID) -> Connection {
        let info = PrivateAPI.createInfoDictionary?(display)?.takeRetainedValue() as? [String: Any] ?? [:]
        if (info["kCGDisplayIsAirPlay"] as? Bool) == true { return Connection(kind: .airPlay) }
        if (info["kCGDisplayIsVirtualDevice"] as? Bool) == true { return Connection(kind: .virtual) }
        if CGDisplayIsBuiltin(display) != 0 { return Connection(kind: .builtIn) }

        var connection = Connection()
        let hinted = RegistryEntry.matching(property: "DisplayHints").compactMap { entry -> (entry: RegistryEntry, uuid: String)? in
            guard let hints = entry.property("DisplayHints") as? [String: Any], let uuid = hints["EDID UUID"] as? String else { return nil }
            return (entry, uuid)
        }
        // The display's coprocessor (dispext0 is driven by dcpext0) names the hints of its own link.
        let location = info["IODisplayLocation"] as? String ?? ""
        let coprocessor = location.split(separator: "/").first { $0.hasPrefix("dispext") }
            .map { "dcpext" + $0.dropFirst("dispext".count).prefix { $0.isNumber } }
        let prefix = String(format: "%04X%02X%02X", CGDisplayVendorNumber(display) & 0xFFFF,
                            CGDisplayModelNumber(display) & 0xFF, (CGDisplayModelNumber(display) >> 8) & 0xFF)
        let own = hinted.first { candidate in coprocessor.map { candidate.entry.name.contains("(iop-\($0)-nub)") } ?? false }
            ?? hinted.first { $0.uuid.filter { $0 != "-" }.uppercased().hasPrefix(prefix) }
        guard let own else { return connection }
        connection.edid = EDIDHeader(uuid: own.uuid)

        // The Type-C port's DisplayPort input adapter that carries the same display.
        guard let adapter = hinted.first(where: { $0.uuid == own.uuid && $0.entry.name.contains("-dpin") })?.entry,
              let port = adapter.name.range(of: #"atc\d+"#, options: .regularExpression).map({ String(adapter.name[$0]) }) else {
            connection.kind = Connection.wiredKind(
                interface: connection.edid?.interface,
                transport: RegistryEntry.at(path: location)?.property("Transport") as? [String: Any]
            )
            return connection
        }
        let phys = RegistryEntry.matching(property: "AppleTypeCPhyDisplayPortTunnel")
        let isTunneled = phys.contains { phy in
            (phy.property("AppleTypeCPhyDisplayPortTunnel") as? [String: Any])?.values.contains { tunnel in
                ((tunnel as? [String: Any])?["Client"] as? String) == adapter.name
            } ?? false
        }
        guard isTunneled else {
            connection.kind = .usbC
            return connection
        }
        connection.kind = .thunderbolt
        readThunderbolt(controller: "acio" + port.dropFirst("atc".count), into: &connection)
        return connection
    }

    /// The active DisplayPort output adapter behind the port's Thunderbolt controller, when there is only one:
    /// several displays on the same port could not be told apart.
    private static func readThunderbolt(controller: String, into connection: inout Connection) {
        let outputs = RegistryEntry.matching(property: "Established DP Link Rate").filter { adapter in
            (adapter.property("DP State") as? Int) == 2 && adapter.ancestors.contains { $0.name == controller }
        }
        guard outputs.count == 1, let output = outputs.first else { return }
        if let rate = output.property("Established DP Link Rate") as? Int, let lanes = output.property("Established DP Lane Count") as? Int {
            let bandwidth = (output.property("Established DP Bandwidth") as? Int).map { Double($0) / 10 }
            connection.displayPort = DisplayPortLink(rateCode: rate, laneCode: lanes, reportedBandwidth: bandwidth)
        }
        let ancestors = output.ancestors
        guard let device = ancestors.firstIndex(where: { $0.property("Device Model Name") != nil }) else { return }
        let vendor = ancestors[device].property("Device Vendor Name") as? String
        let model = ancestors[device].property("Device Model Name") as? String
        connection.thunderboltDevice = [vendor, model].compactMap { $0 }.joined(separator: " ")
        // The link into the device: the first Thunderbolt port above it that is up.
        if let link = ancestors[(device + 1)...].first(where: {
            ($0.property("Link Bandwidth") as? Int ?? 0) > 0 && ($0.property("Current Link Speed") as? Int ?? 0) > 0
        }) {
            connection.thunderboltSpeedCode = link.property("Current Link Speed") as? Int
            connection.thunderboltBandwidth = (link.property("Link Bandwidth") as? Int).map { Double($0) / 10 }
        }
    }
}

/// An I/O Registry entry, released with the object.
private final class RegistryEntry {
    let object: io_registry_entry_t

    init(_ object: io_registry_entry_t) {
        self.object = object
    }

    deinit {
        IOObjectRelease(object)
    }

    /// Services that have the property, whatever their class: class names change from one chip to the next.
    static func matching(property: String) -> [RegistryEntry] {
        var iterator: io_iterator_t = 0
        let matching = ["IOPropertyExistsMatch": property] as CFDictionary
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var entries: [RegistryEntry] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            entries.append(RegistryEntry(entry))
        }
        return entries
    }

    static func at(path: String) -> RegistryEntry? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        return entry == 0 ? nil : RegistryEntry(entry)
    }

    var name: String {
        var buffer = [CChar](repeating: 0, count: 128)
        IORegistryEntryGetName(object, &buffer)
        return Self.string(buffer)
    }

    var location: String {
        var buffer = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetLocationInPlane(object, kIOServicePlane, &buffer) == KERN_SUCCESS else { return "" }
        return Self.string(buffer)
    }

    func property(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(object, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    var parent: RegistryEntry? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(object, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        return RegistryEntry(parent)
    }

    /// From the parent up to the root.
    var ancestors: [RegistryEntry] {
        var chain: [RegistryEntry] = []
        var next = parent
        while let entry = next, chain.count < 64 {
            chain.append(entry)
            next = entry.parent
        }
        return chain
    }

    private static func string(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
