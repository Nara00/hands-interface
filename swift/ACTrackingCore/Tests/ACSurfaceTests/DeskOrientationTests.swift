import XCTest
import simd
import ACSurface

final class DeskHeadingTests: XCTestCase {
    func testAllSeatsAndObliqueTripodsProjectBackToSameFingertip() throws {
        let a = 0.8
        let view = SurfaceView(focal: SIMD2(1100,1100), centre: SIMD2(960,720), size: SIMD2(1920,1440),
            worldFromCamera: simd_double4x4(columns: (SIMD4(1,0,0,0), SIMD4(0,cos(a),-sin(a),0),
                SIMD4(0,sin(a),cos(a),0), SIMD4(0,0.5,0,1))), plane: SIMD4(0,1,0,0))
        let base = try XCTUnwrap(DeskFrame.under(view))
        for degrees in stride(from: -180.0, to: 180.0, by: 13.0) {
            let yaw = degrees * .pi / 180
            let hand = yaw + 0.20
            let angle = try XCTUnwrap(DeskFrame.heading(away: SIMD2(-sin(hand), cos(hand)), edge: yaw.remainder(dividingBy: .pi/2)))
            let frame = base.aligned(by: angle)
            let p = base.world(SIMD2(0,0.4))
            let right = base.x * cos(yaw) + base.y * sin(yaw)
            let away = base.y * cos(yaw) - base.x * sin(yaw)
            let point = frame.place(p).at
            let finger = p + right * 0.04 + away * 0.02
            let pixel = try XCTUnwrap(view.picture(of: finger))
            let seen = frame.place(try XCTUnwrap(view.onDesk(pixel))).at
            let expected = point + SIMD2(0.04,0.02)
            XCTAssertEqual(simd_distance(seen, expected), 0, accuracy: 1e-8)
            let rect = Shape.rect(centre: expected, size: SIMD2(0.03,0.01), angle: 0)
            XCTAssertTrue(rect.contains(seen))
            let q = frame.pictureFromDesk(view) * SIMD3(expected, 1)
            XCTAssertEqual(simd_distance(SIMD2(q.x,q.y)/q.z, pixel * view.size), 0, accuracy: 1e-7)
        }
    }

    func testRequireStableEdgesAndUnambiguousDirection() throws {
        var estimator = DeskEdgeConsensus()
        XCTAssertNil(estimator.observe(0.4))
        XCTAssertNil(estimator.observe(nil))
        XCTAssertNil(estimator.observe(44 * .pi/180))
        XCTAssertNil(estimator.observe(-44 * .pi/180))
        XCTAssertEqual(abs(try XCTUnwrap(estimator.observe(.pi/4))), .pi/4, accuracy: 1e-6)
        XCTAssertNil(DeskFrame.heading(away: .zero, edge: .pi/6))
        XCTAssertEqual(try XCTUnwrap(DeskFrame.heading(away: SIMD2(1,1), edge: nil)), -.pi/4, accuracy: 1e-8)
    }
}
