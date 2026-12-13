import XCTest
import simd
import ACWire


final class SurfaceWireTests: XCTestCase {
    func testASurfacePacketSurvivesTheWireAndRubbishDoesNot() {
        var lm = SIMD64<Float>(repeating: 0)
        for i in 0..<63 { lm[i] = Float(i) / 100 }
        let hand = SurfacePacket.Hand(hand: WireHand(presence: 0.9, handednessRaw: 0.2, landmarks: lm), depths: (0..<21).map { UInt16(400 + $0) })
        let p = SurfacePacket(seq: 7, captureTimeNs: 123_456_789, sendTimeNs: 123_460_000, flags: [.hasDepth, .planeTracked, .tracking],
                              imageWidth: 1920, imageHeight: 1440, focal: SIMD2(1400, 1401), centre: SIMD2(960, 720),
                              camera: [SIMD3(1, 0, 0), SIMD3(0, 0.7, -0.7), SIMD3(0, 0.7, 0.7), SIMD3(0.1, 0.5, 0.2)], plane: SIMD4(0, 1, 0, -0.01), hands: [hand, hand])
        let bytes = p.encoded()
        XCTAssertEqual(bytes.count, SurfacePacket.maxBytes)
        XCTAssertEqual(SurfacePacket(bytes), p)
        XCTAssertNil(SurfacePacket(bytes.dropLast()))
        XCTAssertNil(SurfacePacket(bytes + Data([0])))
        var wrong = bytes; wrong[0] = 0x42
        XCTAssertNil(SurfacePacket(wrong))
        var flags = bytes; flags[7] = 0x80
        XCTAssertNil(SurfacePacket(flags), "a flag this version does not know")
        var nan = bytes
        nan.replaceSubrange(36..<40, with: withUnsafeBytes(of: Float.nan.bitPattern.littleEndian) { Data($0) })
        XCTAssertNil(SurfacePacket(nan))
        XCTAssertNil(HandPacket(bytes), "and it is not mistaken for a hand in the air")
        let none = SurfacePacket(seq: 1, captureTimeNs: 1, sendTimeNs: 2, flags: [], imageWidth: 10, imageHeight: 10, focal: SIMD2(1, 1), centre: SIMD2(5, 5),
                                 camera: p.camera, plane: p.plane, hands: [])
        XCTAssertEqual(none.encoded().count, SurfacePacket.headerBytes)
        XCTAssertEqual(SurfacePacket(none.encoded()), none)
    }

    func testARecordingReadsBackAndACutOffEndIsLeftOut() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("acsr-\(UUID().uuidString).acsrec")
        defer { try? FileManager.default.removeItem(at: url) }
        var d = SurfaceRecording.header()
        d.append(SurfaceRecording.entry(Data([1, 2, 3]), arrivedNs: 10))
        d.append(SurfaceRecording.entry(Data([4, 5]), arrivedNs: 20))
        d.append(SurfaceRecording.entry(Data([6, 7, 8, 9]), arrivedNs: 30).dropLast(2))
        try d.write(to: url)
        let back = try SurfaceRecording.read(url)
        XCTAssertEqual(back.map(\.arrivedNs), [10, 20])
        XCTAssertEqual(back.map(\.datagram), [Data([1, 2, 3]), Data([4, 5])])
    }
}
