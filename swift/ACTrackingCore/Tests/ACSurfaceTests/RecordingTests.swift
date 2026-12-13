import XCTest
import CoreGraphics
import ImageIO
import simd
import ACWire
@testable import ACSurface

final class SurfaceRecordingTests: XCTestCase {
    /// A session as a phone would have sent it, from a synthetic camera: one finger that comes down, rests
    /// and lifts, twice. With `AC_WRITE_RECORDING=<path>` the recording is also left there (for trying
    /// `acsurface-dump` and `acwire-send` by hand); with `AC_RECORDING_SECONDS=<n>` as well, that file is n
    /// seconds long and has the phone's pictures in it (four a second: a bare desk for three seconds, then a
    /// blue card on it), which the test itself does not look at.
    func testARecordedSessionIsWorkedThroughAgainFromItsFile() throws {
        let down = Double.pi / 4
        let forward = SIMD3(0, -sin(down), -cos(down)), right = SIMD3(1.0, 0, 0), up = simd_cross(right, forward)
        let view = SurfaceView(focal: SIMD2(1400, 1400), centre: SIMD2(960, 720), size: SIMD2(1920, 1440),
                               worldFromCamera: simd_double4x4(columns: (SIMD4(right, 0), SIMD4(up, 0), SIMD4(-forward, 0), SIMD4(0, 0.5, 0, 1))),
                               plane: SIMD4(0, 1, 0, 0))
        let desk = DeskFrame.under(view)!
        func packet(_ i: Int, height: Double) -> SurfacePacket {
            var lm = SIMD64<Float>(repeating: 0)
            var depths = [UInt16](repeating: 0, count: 21)
            for k in 0..<21 {
                let X = k == 8 ? desk.world(SIMD2(0.02, 0.36), height: height) : desk.world(SIMD2(Double(k % 5) * 0.004, 0.28), height: 0.07)
                let p = view.picture(of: X)!
                lm[3 * k] = Float(p.x); lm[3 * k + 1] = Float(p.y)
                depths[k] = UInt16((simd_dot(X - view.position, forward) * 1000).rounded())
            }
            func f(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }
            return SurfacePacket(seq: UInt32(i), captureTimeNs: UInt64(i) * 16_666_667, sendTimeNs: 0, flags: [.hasDepth, .planeTracked, .tracking],
                                 imageWidth: 1920, imageHeight: 1440, focal: SIMD2(1400, 1400), centre: SIMD2(960, 720),
                                 camera: [f(right), f(up), f(-forward), SIMD3(0, 0.5, 0)], plane: SIMD4(0, 1, 0, 0),
                                 hands: [SurfacePacket.Hand(hand: WireHand(presence: 1, handednessRaw: 1, landmarks: lm), depths: depths)])
        }
        /// What the camera would see, a quarter of its size: the desk, and a card lying on it.
        func picture(card: Bool) -> Data? {
            let w = 480, h = 360
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(CGColor(srgbRed: 0.55, green: 0.42, blue: 0.30, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if card {
                let corners = [SIMD2(-1.0, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)].compactMap { c -> CGPoint? in
                    view.picture(of: desk.world(SIMD2(-0.15, 0.42) + c * SIMD2(0.04, 0.03))).map { CGPoint(x: $0.x * Double(w), y: Double(h) - $0.y * Double(h)) }
                }
                ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.45, blue: 0.85, alpha: 1))
                ctx.addLines(between: corners); ctx.closePath(); ctx.fillPath()
            }
            let out = NSMutableData()
            guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? out as Data : nil
        }
        let env = ProcessInfo.processInfo.environment
        let long = env["AC_WRITE_RECORDING"] != nil ? env["AC_RECORDING_SECONDS"].flatMap(Double.init) : nil
        var file = SurfaceRecording.header()
        var i = 0
        for _ in 0..<(long.map { Int($0 * 60 / 40) } ?? 2) {
            for h in Array(repeating: 0.05, count: 10) + Array(repeating: -0.002, count: 20) + Array(repeating: 0.05, count: 10) {
                file.append(SurfaceRecording.entry(packet(i, height: h).encoded(), arrivedNs: UInt64(i) * 16_666_667 + 3_000_000))
                if long != nil, i % 15 == 0, let jpeg = picture(card: i >= 180) {
                    file.append(SurfaceRecording.entry(PreviewPacket(seq: UInt32(i / 15), captureTimeNs: UInt64(i) * 16_666_667, width: 480, height: 360, jpeg: jpeg).encoded(),
                                                       arrivedNs: UInt64(i) * 16_666_667 + 9_000_000))
                }
                i += 1
            }
        }
        let url = ProcessInfo.processInfo.environment["AC_WRITE_RECORDING"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("acsr-\(UUID().uuidString).acsrec")
        try file.write(to: url)
        defer { if ProcessInfo.processInfo.environment["AC_WRITE_RECORDING"] == nil { try? FileManager.default.removeItem(at: url) } }

        // read back and worked through as the host does
        var estimator = ContactEstimator()
        var landings = 0, was = false, heights: [Double] = []
        for e in try SurfaceRecording.read(url) {
            guard PreviewPacket(e.datagram) == nil else { continue }
            let p = try XCTUnwrap(SurfacePacket(e.datagram))
            let v = try XCTUnwrap(p.view)
            XCTAssertEqual(v.height, 0.5, accuracy: 1e-6)
            let placed = SurfaceGeometry.place(p.observations, view: v, frame: DeskFrame.under(v)!)
            let index = try XCTUnwrap(estimator.step(time: Double(p.captureTimeNs) * 1e-9, touches: placed.touches).first { $0.finger == .index })
            XCTAssertEqual(simd_distance(index.at, SIMD2(0.02, 0.36)), 0, accuracy: 0.002, "through 32-bit floats and millimetre depths")
            heights.append(placed.touches.first { $0.finger == .index }!.height ?? -1)
            if index.isDown, !was { landings += 1 }
            was = index.isDown
        }
        XCTAssertEqual(landings, long.map { Int($0 * 60 / 40) } ?? 2)
        XCTAssertEqual(heights.min()!, -0.002, accuracy: 0.001)
        XCTAssertEqual(heights.max()!, 0.05, accuracy: 0.001)
    }
}
