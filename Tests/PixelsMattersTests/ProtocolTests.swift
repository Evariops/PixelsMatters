import Testing
@testable import PixelsMatters

struct ColorModeTests {
    /// Link descriptions read from an LG UltraFine 6K (SLSGetDisplayOutputModeLinkDescriptions).
    @Test(arguments: [
        ([0x0A, 1, 2, 0] as [UInt32], "10-bit · RGB · HDR10", true),
        ([0x0A, 1, 0, 0], "10-bit · RGB", false),
        ([0x08, 1, 0, 0], "8-bit · RGB", false),
        ([0x08, 0, 0, 1], "8-bit · YCbCr 4:4:4 · limited", false),
        ([0x08, 0, 0, 2], "8-bit · YCbCr 4:2:2 · limited", false),
    ])
    func decodesLinkDescription(words: [UInt32], label: String, isHDR: Bool) {
        let bytes = words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
        let mode = bytes.withUnsafeBytes { ColorMode(bytes: $0) }
        #expect(mode.label == label)
        #expect(mode.isHDR == isHDR)
    }

    @Test func unknownEncodingsAreShownByNumber() {
        #expect(ColorMode(bitDepth: 10, range: 1, eotf: 0, encoding: 5).label == "10-bit · Encoding 5")
    }

    @Test func registersMatchTheStructLayout() {
        let mode = ColorMode(bitDepth: 10, range: 1, eotf: 2, encoding: 3)
        #expect(mode.registers.0 == 0x0000_0001_0000_000A)
        #expect(mode.registers.1 == 0x0000_0003_0000_0002)
    }
}

struct DDCPacketTests {
    @Test func getVCPRequest() {
        #expect(DDCPacket.getVCP(0x10) == [0x82, 0x01, 0x10, 0xFD])
    }

    @Test func setVCPRequest() {
        // 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32
        #expect(DDCPacket.setVCP(0x10, value: 50) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
    }

    /// Reply captured from an LG UltraFine 6K: brightness 49 of 100.
    @Test func parsesReply() {
        let reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x31, 0xF1]
        #expect(DDCPacket.parseReply(reply, code: 0x10) == .value(current: 49, maximum: 100))
    }

    /// Also captured from the LG: a null message, then leftover bytes.
    @Test func nullMessageMeansTheMonitorIsThere() {
        let reply: [UInt8] = [0x6E, 0x80, 0xBE, 0x00, 0xE6, 0xD2, 0xD0, 0xA4, 0x0A, 0xF9, 0xAB]
        #expect(DDCPacket.parseReply(reply, code: 0x10) == .noData)
    }

    /// A well-formed reply with result code 1: the monitor has no such feature, which is not silence.
    @Test func unsupportedFeatureIsAnAnswer() {
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        reply[10] = reply[0..<10].reduce(0x50, ^)
        #expect(DDCPacket.parseReply(reply, code: 0x10) == .unsupported)
    }

    @Test func rejectsCorruptedOrUnexpectedReplies() {
        var corrupted: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x31, 0xF1]
        corrupted[9] = 0x32
        #expect(DDCPacket.parseReply(corrupted, code: 0x10) == .noResponse)

        let otherFeature: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x31, 0xF1]
        #expect(DDCPacket.parseReply(otherFeature, code: 0x12) == .noResponse)

        #expect(DDCPacket.parseReply([0x6E, 0x88, 0x02], code: 0x10) == .noResponse)
        #expect(DDCPacket.parseReply([UInt8](repeating: 0, count: 11), code: 0x10) == .noResponse)
    }
}
