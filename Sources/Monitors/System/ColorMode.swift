import CoreGraphics
import Foundation

/// A link configuration between the Mac and the display, as listed by SkyLight's "output modes".
/// Layout of the 16-byte link description: BitDepth, Range, EOTF, PixelEncoding (4 × UInt32, little endian).
struct ColorMode: Hashable, Sendable {
    /// Quantization range.
    enum SignalRange: Hashable, Sendable {
        case limited, full, other(UInt32)

        init(raw: UInt32) {
            self = switch raw {
            case 0: .limited
            case 1: .full
            default: .other(raw)
            }
        }

        var raw: UInt32 {
            switch self {
            case .limited: 0
            case .full: 1
            case let .other(raw): raw
            }
        }
    }

    /// Transfer function (EOTF).
    enum Transfer: Hashable, Sendable {
        case sdr
        /// HDR on a gamma curve.
        case hdr
        /// ST 2084 (PQ), as HDR10 uses.
        case pq
        case hlg
        case other(UInt32)

        init(raw: UInt32) {
            self = switch raw {
            case 0: .sdr
            case 1: .hdr
            case 2: .pq
            case 3: .hlg
            default: .other(raw)
            }
        }

        var raw: UInt32 {
            switch self {
            case .sdr: 0
            case .hdr: 1
            case .pq: 2
            case .hlg: 3
            case let .other(raw): raw
            }
        }

        var label: String? {
            switch self {
            case .sdr: nil
            case .pq: "HDR10"
            case .hlg: "HLG"
            case .hdr, .other: "HDR"
            }
        }
    }

    enum Encoding: Hashable, Sendable {
        case rgb, ycbcr444, ycbcr422, ycbcr420
        /// A value no display seen so far has listed: shown by number rather than guessed.
        case other(UInt32)

        init(raw: UInt32) {
            self = switch raw {
            case 0: .rgb
            case 1: .ycbcr444
            case 2: .ycbcr422
            case 3: .ycbcr420
            default: .other(raw)
            }
        }

        var raw: UInt32 {
            switch self {
            case .rgb: 0
            case .ycbcr444: 1
            case .ycbcr422: 2
            case .ycbcr420: 3
            case let .other(raw): raw
            }
        }

        var label: String {
            switch self {
            case .rgb: "RGB"
            case .ycbcr444: "YCbCr 4:4:4"
            case .ycbcr422: "YCbCr 4:2:2"
            case .ycbcr420: "YCbCr 4:2:0"
            case let .other(raw): String(localized: "Encoding \(String(raw))")
            }
        }
    }

    var bitDepth: UInt32
    var range: SignalRange
    var transfer: Transfer
    var encoding: Encoding

    /// From the raw words of a link description.
    init(bitDepth: UInt32, range: UInt32, eotf: UInt32, encoding: UInt32) {
        self.bitDepth = bitDepth
        self.range = SignalRange(raw: range)
        self.transfer = Transfer(raw: eotf)
        self.encoding = Encoding(raw: encoding)
    }

    init(bytes: UnsafeRawBufferPointer) {
        func word(_ index: Int) -> UInt32 {
            UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
        }
        self.init(bitDepth: word(0), range: word(1), eotf: word(2), encoding: word(3))
    }

    /// The description split in two 64-bit halves, as the arm64 ABI passes a 16-byte struct.
    var registers: (UInt64, UInt64) {
        (UInt64(bitDepth) | UInt64(range.raw) << 32, UInt64(transfer.raw) | UInt64(encoding.raw) << 32)
    }

    var isHDR: Bool { transfer != .sdr }

    /// For UserDefaults.
    var storage: [Int] { [Int(bitDepth), Int(range.raw), Int(transfer.raw), Int(encoding.raw)] }

    init?(storage: [Int]) {
        guard storage.count == 4, storage.allSatisfy({ $0 >= 0 && $0 <= Int(UInt32.max) }) else { return nil }
        self.init(bitDepth: UInt32(storage[0]), range: UInt32(storage[1]), eotf: UInt32(storage[2]), encoding: UInt32(storage[3]))
    }

    /// Chroma subsampling blurs colored text. A limited range washes out blacks on a monitor that expects full range;
    /// a TV usually expects it, hence the cautious wording.
    var warning: String? {
        switch (encoding, range) {
        case (.ycbcr422, _): String(localized: "YCbCr 4:2:2: colored text is less sharp")
        case (.ycbcr420, _): String(localized: "YCbCr 4:2:0: colored text is less sharp")
        case (_, .limited): String(localized: "Limited range: blacks may look washed out")
        default: nil
        }
    }

    /// The mode to prefer: no warning, RGB before YCbCr, then the deepest color.
    static func recommended(among modes: [ColorMode]) -> ColorMode? {
        modes.filter { $0.warning == nil }.max {
            ($0.encoding == .rgb ? 1 : 0, $0.bitDepth) < ($1.encoding == .rgb ? 1 : 0, $1.bitDepth)
        }
    }

    var label: String {
        var parts = [String(localized: "\(bitDepth)-bit"), encoding.label]
        if range == .limited { parts.append(String(localized: "limited")) }
        if let transfer = transfer.label { parts.append(transfer) }
        return parts.joined(separator: " · ")
    }
}

/// A link mode the user kept, with the modes the display offered then. It is only restored on the same offer
/// (same cable, port and resolution), where it is known to work.
struct ColorPreference: Equatable {
    var mode: ColorMode
    var offered: [ColorMode]

    /// The mode to switch to, or nil when it is already active or was kept on another link. The offer is compared
    /// as a set: the order SkyLight lists the modes in says nothing about the link.
    func restorable(current: ColorMode, offered: [ColorMode]) -> ColorMode? {
        guard Set(offered) == Set(self.offered), mode != current, mode.isHDR == current.isHDR else { return nil }
        return mode
    }

    init(mode: ColorMode, offered: [ColorMode]) {
        self.mode = mode
        self.offered = offered
    }

    /// For UserDefaults.
    var storage: [String: Any] { ["mode": mode.storage, "offered": offered.map(\.storage)] }

    init?(storage: Any?) {
        guard let dictionary = storage as? [String: Any],
              let mode = (dictionary["mode"] as? [Int]).flatMap(ColorMode.init(storage:)),
              let offered = dictionary["offered"] as? [[Int]] else { return nil }
        let modes = offered.compactMap(ColorMode.init(storage:))
        guard modes.count == offered.count else { return nil }
        self.init(mode: mode, offered: modes)
    }
}

enum ColorModes {
    /// Output modes available for the display's current resolution, and the index of the active one.
    static func list(for display: CGDirectDisplayID) -> (modes: [ColorMode], current: Int?) {
        guard let getCurrentMode = PrivateAPI.getCurrentDisplayMode,
              let getLinks = PrivateAPI.getLinkDescriptions else { return ([], nil) }

        var modeNumber: Int32 = 0
        guard getCurrentMode(display, &modeNumber) == 0 else { return ([], nil) }

        // Displays list a dozen modes; the room keeps the current one in the list.
        let capacity = 128
        var buffer = [UInt8](repeating: 0, count: capacity * 16)
        var count = Int32(capacity)
        var current: Int32 = -1
        let error = buffer.withUnsafeMutableBytes { getLinks(display, modeNumber, $0.baseAddress!, &count, &current) }
        guard error == 0, count > 0, count <= Int32(capacity) else { return ([], nil) }

        let modes = buffer.withUnsafeBytes { raw in
            (0..<Int(count)).map { ColorMode(bytes: UnsafeRawBufferPointer(rebasing: raw[($0 * 16)..<($0 * 16 + 16)])) }
        }
        return (modes, modes.indices.contains(Int(current)) ? Int(current) : nil)
    }

    @discardableResult
    static func apply(_ mode: ColorMode, to display: CGDirectDisplayID) -> Bool {
        guard let setOutputMode = PrivateAPI.setOutputMode else { return false }
        let (low, high) = mode.registers
        return setOutputMode(display, low, high) == 0
    }

    static func supportsHDR(_ display: CGDirectDisplayID) -> Bool {
        PrivateAPI.supportsHDR?(display) ?? false
    }

    static func isHDREnabled(_ display: CGDirectDisplayID) -> Bool {
        PrivateAPI.isHDREnabled?(display) ?? false
    }

    @discardableResult
    static func setHDR(_ enabled: Bool, for display: CGDirectDisplayID) -> Bool {
        PrivateAPI.setHDREnabled?(display, enabled) == 0
    }
}
