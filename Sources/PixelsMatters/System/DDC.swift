import CoreGraphics
import Foundation
import IOKit
import os

/// DDC/CI framing (VESA MCCS), kept free of I/O so it can be tested.
enum DDCPacket {
    static let brightness: UInt8 = 0x10

    /// "Set VCP feature" message, sent to I2C address 0x37 with sub-address 0x51.
    static func setVCP(_ code: UInt8, value: UInt16) -> [UInt8] {
        var packet: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        packet[5] = packet[0..<5].reduce(0x6E ^ 0x51, ^)
        return packet
    }

    /// "Get VCP feature" request (same framing as MonitorControl and m1ddc, which monitors accept).
    static func getVCP(_ code: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, code, 0]
        packet[3] = packet[0..<3].reduce(0x6E, ^)
        return packet
    }

    /// Parses an 11-byte "Get VCP feature reply": 6E 88 02 result code type maxHi maxLo curHi curLo checksum.
    static func parseReply(_ reply: [UInt8], code: UInt8) -> DDCReading {
        guard reply.count == 11 else { return .noResponse }
        if isNullMessage(reply) { return .noData }
        guard reply[0..<10].reduce(0x50, ^) == reply[10], reply[2] == 0x02, reply[4] == code else { return .noResponse }
        switch reply[3] {
        case 0x00: break
        // A well-formed answer: the monitor does not have this feature.
        case 0x01: return .unsupported
        default: return .noResponse
        }
        let maximum = UInt16(reply[6]) << 8 | UInt16(reply[7])
        let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
        guard maximum > 0 else { return .noData }
        return .value(current: current, maximum: maximum)
    }

    /// "6E 80 BE": a valid DDC/CI frame with no payload. The monitor speaks DDC/CI
    /// but does not report this feature (or not right now); it usually still accepts writes.
    static func isNullMessage(_ reply: [UInt8]) -> Bool {
        reply.count >= 3 && reply[0] == 0x6E && reply[1] == 0x80 && reply[2] == 0xBE
    }

    /// A reading as 0...1: some monitors report a current value above their maximum.
    static func level(_ current: UInt16, of maximum: UInt16) -> Double {
        min(1, Double(current) / Double(max(1, maximum)))
    }
}

enum DDCReading: Equatable, Sendable {
    case value(current: UInt16, maximum: UInt16)
    /// The monitor answered, without the value.
    case noData
    /// The monitor answered that it does not have the feature.
    case unsupported
    case noResponse
}

/// What the brightness logic needs from a DDC channel, so that tests can stand in for a monitor.
protocol DDCLink: AnyObject, Sendable {
    /// Registry entry of the service: a new one appears each time the display is plugged in.
    var entryID: UInt64 { get }
    func read(_ code: UInt8) async -> DDCReading
    /// `failed` runs on the main actor when the display refused the write: the service may be gone.
    func write(_ code: UInt8, value: UInt16, failed: @escaping @MainActor @Sendable () -> Void)
}

/// A DDC/CI channel to one external display. I2C traffic is slow (tens of ms) and blocking,
/// so it runs on a private serial queue; consecutive writes of the same feature are coalesced.
final class DDCChannel: DDCLink, @unchecked Sendable {
    /// Registry entry of the DCPAVServiceProxy.
    let entryID: UInt64
    private let service: CFTypeRef
    private let queue = DispatchQueue(label: "PixelsMatters.ddc", qos: .userInitiated)
    private let lock = NSLock()
    private var pendingWrites: [UInt8: UInt16] = [:]

    init(service: CFTypeRef, entryID: UInt64) {
        self.service = service
        self.entryID = entryID
    }

    func read(_ code: UInt8) async -> DDCReading {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readNow(code)) }
        }
    }

    func readBlocking(_ code: UInt8) -> DDCReading {
        queue.sync { readNow(code) }
    }

    /// Queues a write; when the user drags a slider, only the latest value reaches the display.
    func write(_ code: UInt8, value: UInt16, failed: @escaping @MainActor @Sendable () -> Void = {}) {
        lock.withLock { pendingWrites[code] = value }
        queue.async {
            guard let value = self.lock.withLock({ self.pendingWrites.removeValue(forKey: code) }) else { return }
            if !self.writeNow(code, value: value) {
                Task { @MainActor in failed() }
            }
        }
    }

    private func readNow(_ code: UInt8) -> DDCReading {
        guard let write = PrivateAPI.avServiceWriteI2C, let read = PrivateAPI.avServiceReadI2C else { return .noResponse }
        var request = DDCPacket.getVCP(code)
        var best = DDCReading.noResponse
        for _ in 0..<3 {
            usleep(10_000)
            if write(service, 0x37, 0x51, &request, UInt32(request.count)) == kIOReturnSuccess {
                usleep(50_000)
                var reply = [UInt8](repeating: 0, count: 11)
                if read(service, 0x37, 0x51, &reply, UInt32(reply.count)) == kIOReturnSuccess {
                    switch DDCPacket.parseReply(reply, code: code) {
                    case let .value(current, maximum): return .value(current: current, maximum: maximum)
                    case .unsupported: return .unsupported
                    case .noData: best = .noData
                    case .noResponse: break
                    }
                }
            }
            usleep(20_000)
        }
        return best
    }

    /// Returns false when neither attempt reached the display.
    private func writeNow(_ code: UInt8, value: UInt16) -> Bool {
        guard let write = PrivateAPI.avServiceWriteI2C else { return false }
        var packet = DDCPacket.setVCP(code, value: value)
        var delivered = false
        // Sent twice: some monitors drop the first message after a pause.
        for _ in 0..<2 {
            usleep(10_000)
            if write(service, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess { delivered = true }
        }
        if !delivered {
            Log.ddc.error("Write of feature \(code) refused by service \(self.entryID)")
        }
        return delivered
    }
}

enum DDCDiscovery {
    static let serviceClass = "DCPAVServiceProxy"
    private static let framebufferClasses: Set<String> = ["IOMobileFramebufferShim", "AppleCLCD2", "IOMobileFramebuffer"]

    /// External AV services keyed by the registry path of their framebuffer. In registry order,
    /// each DCPAVServiceProxy follows the framebuffer it drives. Channels whose service is still
    /// registered are reused rather than opened again.
    static func servicesByFramebuffer(reusing existing: [DDCChannel] = []) -> [String: DDCChannel] {
        guard let create = PrivateAPI.avServiceCreate else { return [:] }
        var iterator: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }

        // The walk runs while displays come and go: when the registry changes under it, start over.
        var channels: [String: DDCChannel] = [:]
        for _ in 0..<3 {
            channels = [:]
            var lastFramebuffer: String?
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                let className = Self.className(of: entry)
                if framebufferClasses.contains(className) {
                    lastFramebuffer = path(of: entry)
                } else if className == serviceClass, let framebuffer = lastFramebuffer, channels[framebuffer] == nil,
                          IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                              .takeRetainedValue() as? String == "External" {
                    var entryID: UInt64 = 0
                    IORegistryEntryGetRegistryEntryID(entry, &entryID)
                    if let reused = existing.first(where: { $0.entryID == entryID }) {
                        channels[framebuffer] = reused
                    } else if let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                        channels[framebuffer] = DDCChannel(service: service, entryID: entryID)
                    }
                }
            }
            if IOIteratorIsValid(iterator) != 0 { break }
            IOIteratorReset(iterator)
        }
        return channels
    }

    /// Registry path of the framebuffer behind a display (CoreDisplay's IODisplayLocation).
    static func framebufferPath(of display: CGDirectDisplayID) -> String? {
        guard let info = PrivateAPI.createInfoDictionary?(display)?.takeRetainedValue() as? [String: Any] else { return nil }
        return info["IODisplayLocation"] as? String
    }

    private static func className(of entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        IOObjectGetClass(entry, &buffer)
        return string(from: buffer)
    }

    private static func path(of entry: io_registry_entry_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        guard IORegistryEntryGetPath(entry, kIOServicePlane, &buffer) == KERN_SUCCESS else { return nil }
        return string(from: buffer)
    }

    private static func string(from buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// Tells when an AV service appears or goes away. macOS registers a display's DDC service a moment after the
/// display itself, and may replace it after a sleep without reconfiguring the displays.
@MainActor
final class AVServiceWatcher {
    private let onChange: () -> Void
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    /// The watcher lives as long as the app: its notifications are never removed.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, type, IOServiceMatching(DDCDiscovery.serviceClass), Self.callback, context, &iterator)
                == KERN_SUCCESS else { continue }
            // The services already there; draining the iterator arms the notification.
            Self.drain(iterator)
            iterators.append(iterator)
        }
    }

    private static let callback: IOServiceMatchingCallback = { context, iterator in
        drain(iterator)
        guard let context else { return }
        let watcher = Unmanaged<AVServiceWatcher>.fromOpaque(context).takeUnretainedValue()
        // Delivered on the main run loop.
        MainActor.assumeIsolated { watcher.onChange() }
    }

    private nonisolated static func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            IOObjectRelease(entry)
        }
    }
}
