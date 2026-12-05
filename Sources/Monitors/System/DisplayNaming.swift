import Foundation

/// The manufacturer of a display, from its EDID.
///
/// The EDID's manufacturer field, which CoreGraphics returns as the vendor number, packs a three-letter PNP ID
/// ("GSM" for LG, "APP" for Apple), five bits a letter. The UEFI Forum keeps the public registry of these IDs.
/// Product codes have no such registry: each manufacturer numbers its own models.
enum Manufacturers {
    /// The three letters, or nil when the number does not encode letters.
    static func code(vendorID: UInt32) -> String? {
        guard vendorID > 0, vendorID <= 0x7FFF else { return nil }
        let letters = [(vendorID >> 10) & 31, (vendorID >> 5) & 31, vendorID & 31]
        guard letters.allSatisfy({ (1...26).contains($0) }) else { return nil }
        return String(letters.map { Character(UnicodeScalar(UInt8(64 + $0))) })
    }

    static func name(vendorID: UInt32) -> String? {
        code(vendorID: vendorID).flatMap { names[$0] }
    }

    /// Display makers, by PNP ID, under the names they sell under. Checked against the UEFI registry, except the
    /// three marked: BenQ, AOC and ASUS use these IDs without having registered them.
    static let names: [String: String] = [
        "ACI": "ASUS", // unregistered use
        "ACR": "Acer",
        "AOC": "AOC", // unregistered use
        "APP": "Apple",
        "AUO": "AU Optronics",
        "AUS": "ASUS",
        "BNQ": "BenQ", // unregistered use
        "BOE": "BOE",
        "CHD": "Changhong",
        "CMN": "Innolux",
        "DEL": "Dell",
        "ENC": "EIZO",
        "FUJ": "Fujitsu",
        "FUS": "Fujitsu",
        "GBT": "Gigabyte",
        "GGL": "Google",
        "GSM": "LG Electronics",
        "HEC": "Hisense",
        "HKC": "HKC",
        "HPN": "HP",
        "HSD": "HannStar",
        "HWP": "HP",
        "HWV": "Huawei",
        "INL": "Innolux",
        "IVM": "iiyama",
        "LEN": "Lenovo",
        "LGD": "LG Display",
        "MEI": "Panasonic",
        "MEL": "Mitsubishi",
        "MSH": "Microsoft",
        "NEC": "NEC",
        "NVD": "NVIDIA",
        "PHL": "Philips",
        "PIO": "Pioneer",
        "RHT": "Red Hat",
        "RZR": "Razer",
        "SAM": "Samsung",
        "SDC": "Samsung Display",
        "SHP": "Sharp",
        "SKW": "Skyworth",
        "SNY": "Sony",
        "SPT": "Sceptre",
        "TOL": "TCL",
        "VIZ": "VIZIO",
        "VSC": "ViewSonic",
        "XMI": "Xiaomi",
    ]
}

/// The usual name of a panel's definition: "4K", "QHD", "6K"…
enum ResolutionClass {
    static func name(width: Int, height: Int) -> String? {
        names[Size(width: width, height: height)]
    }

    private struct Size: Hashable {
        var width: Int
        var height: Int
    }

    private static let names: [Size: String] = [
        Size(width: 1280, height: 720): "HD",
        Size(width: 1366, height: 768): "HD",
        Size(width: 1600, height: 900): "HD+",
        Size(width: 1920, height: 1080): "FHD",
        Size(width: 1920, height: 1200): "WUXGA",
        Size(width: 2560, height: 1080): "UW-FHD",
        Size(width: 2560, height: 1440): "QHD",
        Size(width: 2560, height: 1600): "WQXGA",
        Size(width: 3440, height: 1440): "UWQHD",
        Size(width: 3840, height: 1600): "UWQHD+",
        Size(width: 3840, height: 2160): "4K",
        Size(width: 4096, height: 2160): "DCI 4K",
        Size(width: 4480, height: 2520): "4.5K",
        Size(width: 5120, height: 1440): "DQHD",
        Size(width: 5120, height: 2160): "5K2K",
        Size(width: 5120, height: 2880): "5K",
        Size(width: 6016, height: 3384): "6K",
        Size(width: 6144, height: 3456): "6K",
        Size(width: 7680, height: 2160): "Dual 4K",
        Size(width: 7680, height: 4320): "8K",
    ]
}
