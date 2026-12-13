import ACWire
import XCTest

final class PreviewWireTests: XCTestCase {
    private func picture(_ seq: UInt32 = 7, bytes: Int = 71_001) -> PreviewPacket {
        let jpeg = Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 / 257) })
        return PreviewPacket(seq: seq, captureTimeNs: UInt64(seq) * 1_000_000, width: 960, height: 720, jpeg: jpeg)
    }

    func testLargePreviewInReverseOrderWithDuplicates() throws {
        let frame = picture()
        let parts = try XCTUnwrap(frame.datagrams())
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 16 * 1024 && PreviewPacket($0) == nil })
        var receiver = PreviewReassembler()
        for part in parts.dropFirst().reversed() {
            XCTAssertNil(receiver.receive(part, at: 1))
            XCTAssertNil(receiver.receive(part, at: 2))
        }
        let result = try XCTUnwrap(receiver.receive(parts[0], at: 3))
        XCTAssertEqual(result.encoded(), frame.encoded())
        for part in parts { XCTAssertNil(receiver.receive(part, at: 4)) }
    }

    func testLossAndLateChunksDoNotSpoilTheNextPicture() throws {
        let old = try XCTUnwrap(picture().datagrams())
        let next = picture(8)
        let parts = try XCTUnwrap(next.datagrams())
        var receiver = PreviewReassembler()
        for part in old.dropLast() { XCTAssertNil(receiver.receive(part, at: 1)) }
        XCTAssertNil(receiver.receive(parts[0], at: 2))
        XCTAssertNil(receiver.receive(try XCTUnwrap(old.last), at: 3))
        let results = parts.dropFirst().compactMap { receiver.receive($0, at: 4) }
        XCTAssertEqual(results.map { $0.encoded() }, [next.encoded()])
    }

    func testTimeoutRunsFromFirstChunkAndLateCopiesCannotRestartIt() throws {
        let parts = try XCTUnwrap(picture().datagrams())
        var receiver = PreviewReassembler()
        XCTAssertNil(receiver.receive(parts[0], at: 0))
        XCTAssertNil(receiver.receive(parts[0], at: 100_000_000))
        for part in parts.dropFirst() { XCTAssertNil(receiver.receive(part, at: 250_000_000)) }
        XCTAssertNil(receiver.receive(parts[0], at: 250_000_001))
        let next = try XCTUnwrap(picture(8).datagrams())
        XCTAssertEqual(next.compactMap { receiver.receive($0, at: 260_000_000) }.count, 1)
    }

    func testLegacySingleDatagram() throws {
        let bytes = Data([65, 67, 80, 49, 7, 0, 0, 0, 42, 0, 0, 0, 0, 0, 0, 0,
                          224, 1, 104, 1, 4, 0, 0, 0, 255, 216, 255, 217])
        var receiver = PreviewReassembler()
        let frame = try XCTUnwrap(receiver.receive(bytes, at: 1))
        XCTAssertEqual(frame.width, 480)
        XCTAssertEqual(frame.height, 360)
        XCTAssertEqual(frame.jpeg, Data([255, 216, 255, 217]))
        XCTAssertEqual(frame.datagrams(), [bytes])
        var fresh = PreviewReassembler()
        XCTAssertNil(fresh.receive(bytes.dropLast(), at: 2))
    }

    func testBoundsAndMalformedChunks() throws {
        var frame = picture(bytes: 1)
        frame.jpeg = Data(repeating: 7, count: PreviewPacket.maxJPEGBytes)
        let parts = try XCTUnwrap(frame.datagrams())
        frame.jpeg.append(0)
        XCTAssertNil(frame.datagrams())
        var receiver = PreviewReassembler()
        for index in [3, 20, 24, 26] {
            var bad = parts[0]
            bad[index] = 255
            XCTAssertNil(receiver.receive(bad, at: 1))
        }
        XCTAssertNil(receiver.receive(parts[0].dropLast(), at: 1))
        for part in parts.dropFirst() { XCTAssertNil(receiver.receive(part, at: 2)) }
        XCTAssertEqual(receiver.receive(parts[0], at: 3)?.jpeg.count, PreviewPacket.maxJPEGBytes)
    }
}
