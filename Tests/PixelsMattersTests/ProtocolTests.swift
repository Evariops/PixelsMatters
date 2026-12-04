import Testing
@testable import PixelsMatters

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
