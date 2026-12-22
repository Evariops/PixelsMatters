import CoreGraphics
import Testing
@testable import Monitors

struct SharpnessTests {
    @Test func classifiesHowEachStepRendersOnTheLG() throws {
        let modes = Fixtures.lgUltraFine6K
        let plan = ResolutionPlanner.plan(modes: modes, current: modes.first { $0.id == Fixtures.lgCurrentModeID })
        func sharpness(_ width: Int) throws -> Sharpness {
            plan.sharpness(of: try #require(plan.steps.first { $0.width == width }))
        }
        #expect(try sharpness(3072) == .sharp)     // 100 %: 6144 backing pixels on a 6144 panel
        #expect(try sharpness(3312) == .softened)  // rendered at 6624, scaled down
        #expect(try sharpness(3888) == .blurry)    // 1x, scaled up
        #expect(try sharpness(6144) == .sharp)     // native 1x
        #expect(plan.sharpPositions == [0, 1])
    }
}

struct RefreshRateTests {
    private func mode(_ width: Int, _ refresh: Double, id: Int32) -> ModeInfo {
        ModeInfo(id: id, width: width, height: width * 2234 / 3456, pixelWidth: width * 2, pixelHeight: width * 2234 / 3456 * 2,
                 refreshRate: refresh, ioFlags: 3, isUsable: true)
    }

    @Test func listsTheRatesOfTheCurrentSize() {
        let modes = [mode(2350, 120, id: 1), mode(2350, 60, id: 2), mode(2350, 50, id: 3), mode(2350, 47.952, id: 4), mode(1728, 60, id: 5)]
        #expect(RefreshRates.available(in: modes, for: modes[0]) == [120, 60, 50, 47.95])
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 60) == 1)
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 30) == nil)
    }

    @Test func keepsNTSCRatesApart() {
        let modes = [mode(2350, 59.94, id: 1), mode(2350, 60, id: 2), mode(2350, 119.88, id: 3), mode(2350, 120, id: 4)]
        #expect(RefreshRates.available(in: modes, for: modes[0]) == [120, 119.88, 60, 59.94])
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 60) == 1)
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 59.94) == 0)
        #expect(RefreshRates.modeIndex(in: modes, for: modes[0], rate: 120) == 3)
    }

    @Test func labels() {
        #expect(RefreshRates.label(60) == "60 Hz")
        #expect(RefreshRates.label(59.94) == "59.94 Hz")
    }
}

struct LinkQualityTests {
    /// The LG's SDR link modes.
    private let rgb10 = ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 0)
    private let rgb8 = ColorMode(bitDepth: 8, range: 1, eotf: 0, encoding: 0)
    private let ycc444Limited = ColorMode(bitDepth: 8, range: 0, eotf: 0, encoding: 1)
    private let ycc422Limited = ColorMode(bitDepth: 8, range: 0, eotf: 0, encoding: 2)

    @Test func flagsSubsamplingAndLimitedRange() {
        #expect(rgb10.warning == nil)
        #expect(rgb8.warning == nil)
        #expect(ycc444Limited.warning == "Limited range: blacks may look washed out")
        #expect(ycc422Limited.warning == "YCbCr 4:2:2: colored text is less sharp")
    }

    @Test func recommendsFullRangeRGBWithTheDeepestColor() {
        #expect(ColorMode.recommended(among: [ycc422Limited, rgb8, ycc444Limited, rgb10]) == rgb10)
        #expect(ColorMode.recommended(among: [ycc422Limited, ycc444Limited]) == nil)
    }
}

struct PresetTests {
    @Test(arguments: [
        ("Apple XDR Display (P3-1600 nits)", "P3-1600 nits"),
        ("Apple Display (P3-600 nits)", "P3-600 nits"),
        ("HDR Video (P3-ST 2084)", "HDR Video"),
        ("Photography (P3-D65)", "Photography"),
        ("Internet & Web (sRGB)", "Internet & Web"),
        ("Custom", "Custom"),
    ])
    func shortNames(name: String, short: String) {
        #expect(DisplayPreset(index: 0, name: name).shortName == short)
    }
}

struct BrightnessKeyTests {
    @Test func decodesBrightnessKeysOnly() {
        #expect(BrightnessKeys.decode(data1: 2 << 16 | 0xA << 8)! == (up: true, isDown: true))
        #expect(BrightnessKeys.decode(data1: 3 << 16 | 0xA << 8 | 1)! == (up: false, isDown: true)) // auto-repeat
        #expect(BrightnessKeys.decode(data1: 3 << 16 | 0xB << 8)! == (up: false, isDown: false))
        #expect(BrightnessKeys.decode(data1: 0 << 16 | 0xA << 8) == nil) // volume up
    }

    @Test func stepsLikeMacOS() {
        #expect(BrightnessKeys.nextLevel(from: 0.5, up: true, fine: false, minimum: 0.3) == 0.5625)
        #expect(BrightnessKeys.nextLevel(from: 0.5, up: true, fine: true, minimum: 0.3) == 0.515625)
        #expect(BrightnessKeys.nextLevel(from: 0.32, up: false, fine: false, minimum: 0.3) == 0.3)
        #expect(BrightnessKeys.nextLevel(from: 0.98, up: true, fine: false, minimum: 0.3) == 1)
    }

    /// Below the minimum (set with the monitor's own buttons), a press down never brightens.
    @Test func neverBrightensOnAPressDown() {
        #expect(BrightnessKeys.nextLevel(from: 0.2, up: false, fine: false, minimum: 0.3) == 0.2)
        #expect(BrightnessKeys.nextLevel(from: 0.2, up: true, fine: false, minimum: 0.3) == 0.3)
        #expect(BrightnessKeys.nextLevel(from: 0.05, up: false, fine: false, minimum: 0) == 0)
    }
}

struct ColorChangeTests {
    private let rgb10 = ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 0)
    private let rgb8 = ColorMode(bitDepth: 8, range: 1, eotf: 0, encoding: 0)
    private let ycc444Limited = ColorMode(bitDepth: 8, range: 0, eotf: 0, encoding: 1)

    @Test func theWayBackIsTheLastConfirmedMode() {
        #expect(PendingColorChange.select(rgb8, current: rgb10, pending: nil) == .tryMode(revertingTo: rgb10))

        let pending = PendingColorChange(previous: rgb10, target: rgb8, secondsLeft: 10)
        // A third mode during the countdown still goes back to the confirmed one, never to the mode on trial.
        #expect(PendingColorChange.select(ycc444Limited, current: rgb8, pending: pending) == .tryMode(revertingTo: rgb10))
        // Picking the confirmed mode again is a revert.
        #expect(PendingColorChange.select(rgb10, current: rgb8, pending: pending) == .revert)
        #expect(PendingColorChange.select(rgb8, current: rgb8, pending: pending) == .nothing)
        #expect(PendingColorChange.select(rgb8, current: nil, pending: nil) == .nothing)
    }
}

struct ColorPreferenceTests {
    private let rgb10 = ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 0)
    private let rgb8 = ColorMode(bitDepth: 8, range: 1, eotf: 0, encoding: 0)
    private let ycc444Limited = ColorMode(bitDepth: 8, range: 0, eotf: 0, encoding: 1)
    private let hdr10 = ColorMode(bitDepth: 10, range: 1, eotf: 2, encoding: 0)

    @Test func roundTripsThroughStorage() {
        #expect(ColorMode(storage: rgb8.storage) == rgb8)
        #expect(ColorMode(storage: [8, 1, 0]) == nil)
        #expect(ColorMode(storage: [8, 1, 0, -1]) == nil)

        // Values the app does not know survive the trip, and stay apart from the known ones.
        let unknown = ColorMode(bitDepth: 12, range: 7, eotf: 9, encoding: 5)
        #expect(ColorMode(storage: unknown.storage) == unknown)
        #expect(unknown.registers.0 == 0x0000_0007_0000_000C)
        #expect(unknown.isHDR)

        let preference = ColorPreference(mode: rgb10, offered: [rgb10, rgb8])
        #expect(ColorPreference(storage: preference.storage) == preference)
        #expect(ColorPreference(storage: [10, 1, 0, 0]) == nil) // the former format is ignored
    }

    @Test func restoresOnlyOnTheSameOffer() {
        let offer = [rgb10, rgb8, ycc444Limited, hdr10]
        let preference = ColorPreference(mode: rgb10, offered: offer)
        #expect(preference.restorable(current: ycc444Limited, offered: offer) == rgb10)
        #expect(preference.restorable(current: rgb10, offered: offer) == nil) // already there
        // Another cable, port or resolution: not known to work there.
        #expect(preference.restorable(current: ycc444Limited, offered: [rgb8, ycc444Limited]) == nil)
        // Never across dynamic ranges.
        #expect(preference.restorable(current: hdr10, offered: offer) == nil)
        // The same modes in another order are the same offer.
        #expect(preference.restorable(current: ycc444Limited, offered: offer.reversed()) == rgb10)
    }
}

struct DisplayDetailsTests {
    @Test func describesThePanel() {
        #expect(DisplayDetails.panel(width: 6144, height: 3456, isReported: true) == "6144 × 3456 px · 6K")
        #expect(DisplayDetails.panel(width: 3024, height: 1964, isReported: false) == "3024 × 1964 px · guessed")
        // A 27" 4K: 24 × 13.5 inches.
        #expect(DisplayDetails.size(pixelWidth: 3840, millimeters: CGSize(width: 609.6, height: 342.9)) == "27.5″ · 160 ppi")
        #expect(DisplayDetails.size(pixelWidth: 3840, millimeters: .zero) == nil)
    }

    @Test func namesTheManufacturerAndTheDate() {
        #expect(DisplayDetails.manufacturer(vendorID: 0x1E6D) == "LG Electronics · GSM")
        // An ID the app does not name: the letters alone.
        #expect(DisplayDetails.manufacturer(vendorID: 0x0E0E) == "CPN")
        #expect(DisplayDetails.manufactured(week: 12, year: 2025) == "Week 12, 2025")
        #expect(DisplayDetails.manufactured(week: 255, year: 2024) == "Model year 2024")
        #expect(DisplayDetails.manufactured(week: 0, year: 1990) == nil)
    }

    @Test func listsTheOtherRefreshRates() {
        #expect(DisplayDetails.otherRates(current: 60, available: [60]) == nil)
        #expect(DisplayDetails.otherRates(current: 120, available: [120, 60, 50, 47.95]) == "60, 50, 47.95 Hz")
    }
}

struct DDCLevelTests {
    @Test func staysWithinRange() {
        #expect(DDCPacket.level(49, of: 100) == 0.49)
        #expect(DDCPacket.level(120, of: 100) == 1)
        #expect(DDCPacket.level(0, of: 0) == 0)
    }
}

struct DisplayNamingTests {
    @Test func decodesThePNPIDOfTheVendorNumber() {
        #expect(Manufacturers.code(vendorID: 0x1E6D) == "GSM") // LG
        #expect(Manufacturers.code(vendorID: 0x0610) == "APP") // Apple
        #expect(Manufacturers.code(vendorID: 0x10AC) == "DEL") // Dell
        #expect(Manufacturers.code(vendorID: 0) == nil)
        #expect(Manufacturers.code(vendorID: 0x8000) == nil)
        #expect(Manufacturers.name(vendorID: 0x0610) == "Apple")
    }

    @Test(arguments: [
        (1920, 1080, "FHD"), (2560, 1440, "QHD"), (3840, 2160, "4K"), (5120, 2880, "5K"),
        (6144, 3456, "6K"), (6016, 3384, "6K"), (3440, 1440, "UWQHD"), (7680, 4320, "8K"),
    ])
    func namesCommonDefinitions(width: Int, height: Int, name: String) {
        #expect(ResolutionClass.name(width: width, height: height) == name)
    }

    @Test func leavesOtherPanelsUnnamed() {
        #expect(ResolutionClass.name(width: 3456, height: 2234) == nil) // MacBook Pro 16"
    }
}

struct ConnectionTests {
    /// The LG UltraFine 6K's hints, from the I/O Registry: EDID 1.4, DisplayPort input, 10 bits per color.
    @Test func readsTheEDIDHeaderOfTheHints() throws {
        let edid = try #require(EDIDHeader(uuid: "1E6DE177-0000-0000-0C23-0104B5462778"))
        #expect(edid.manufacturer == "GSM")
        #expect(edid.productCode == 0x77E1)
        #expect(edid.week == 12)
        #expect(edid.year == 2025)
        #expect(edid.version == "1.4")
        #expect(edid.isDigital)
        #expect(edid.bitsPerColor == 10)
        #expect(edid.interface == "DisplayPort")
        #expect(EDIDHeader(uuid: "not a uuid") == nil)
    }

    /// A TV with an EDID 1.3 declares no input: the port says HDMI, and "DisplayPort" would be a guess.
    @Test func theWiredKindNeedsEvidence() throws {
        let tv = try #require(EDIDHeader(uuid: "1E6D0100-0101-0101-0118-010380A05A78"))
        #expect(tv.version == "1.3")
        #expect(tv.interface == nil)
        #expect(Connection.wiredKind(interface: tv.interface, transport: ["Upstream": "DP", "Downstream": "HDMI"]) == .hdmi)
        #expect(Connection.wiredKind(interface: tv.interface, transport: ["Upstream": "DP", "Downstream": "DP"]) == .displayPort)
        #expect(Connection.wiredKind(interface: tv.interface, transport: nil) == nil)
        // The display's own word comes first.
        #expect(Connection.wiredKind(interface: "HDMI", transport: nil) == .hdmi)
        #expect(Connection.wiredKind(interface: "DisplayPort", transport: ["Downstream": "HDMI"]) == .displayPort)
        #expect(Connection.wiredKind(interface: "DVI", transport: nil) == nil)
    }

    /// What its Thunderbolt DP adapter reports: rate 3, lanes 2, bandwidth 260 (in 100 Mb/s).
    @Test func describesTheDisplayPortLink() {
        let link = DisplayPortLink(rateCode: 3, laneCode: 2, reportedBandwidth: 26)
        #expect(link.label == "HBR3 × 4 lanes · 25.9 Gb/s")
        #expect(link.label(namingLanes: false) == "HBR3 × 4 · 25.9 Gb/s")
        // A rate the USB4 codes do not cover: the reported bandwidth, and the raw codes.
        #expect(DisplayPortLink(rateCode: 9, laneCode: 2, reportedBandwidth: 77.6).label == "Rate 9, lanes 2 · 77.6 Gb/s")
    }

    @Test func namesThunderboltByLaneSpeed() {
        #expect(Connection.thunderboltName(speedCode: 2) == "Thunderbolt 5")
        #expect(Connection.thunderboltName(speedCode: 4) == "Thunderbolt 3 or 4, USB4")
        #expect(Connection.thunderboltName(speedCode: nil) == "Thunderbolt")
        #expect(Connection.gigabits(80) == "80 Gb/s")
    }

    /// 6K at 60 Hz in 10-bit RGB needs 38.2 Gb/s: on a 25.9 Gb/s link, it is compressed.
    @Test func tellsCompressionOnlyWhenItIsCertain() {
        let pixels = 6144.0 * 3456 * 60
        #expect(Connection.usesCompression(pixelsPerSecond: pixels, bitsPerPixel: 30, link: 25.92) == true)
        #expect(Connection.usesCompression(pixelsPerSecond: pixels, bitsPerPixel: 30, link: 77.37) == nil)
    }
}
