import ACSurface
import simd
import XCTest

final class TripodMotionTests: XCTestCase {
    func camera(_ x: Double, roll: Double = 0) -> SurfaceView {
        var pose = simd_double4x4(simd_quatd(angle: -.pi / 2, axis: SIMD3(1, 0, 0))) *
            simd_double4x4(simd_quatd(angle: roll, axis: SIMD3(0, 0, 1)))
        pose.columns.3 = SIMD4(x, 0.5, 0, 1)
        return SurfaceView(focal: SIMD2(400, 400), centre: SIMD2(320, 240), size: SIMD2(640, 480),
                           worldFromCamera: pose, plane: SIMD4(0, 1, 0, 0))
    }

    func testDriftStillnessAndRoll() {
        var motion = TripodMotion()
        for i in 0...4 { XCTAssertEqual(motion.observe(camera(Double(i) * 0.004), time: Double(i) / 10), .steady) }
        for i in 5...14 { XCTAssertEqual(motion.observe(camera(Double(i) * 0.004), time: Double(i) / 10), .moving) }
        // A gap is not evidence of a steady camera.
        for i in 20...26 { XCTAssertEqual(motion.observe(camera(0.056), time: Double(i) / 10), .moving) }
        XCTAssertEqual(motion.observe(camera(0.057), time: 2.7), .settled)
        XCTAssertEqual(motion.observe(camera(0.056), time: 2.8), .steady)
        XCTAssertEqual(motion.observe(camera(0.056, roll: 0.2), time: 2.9), .moving)
    }

    func testFootprintFollowsCameraInOriginalCoordinates() throws {
        let desk = try XCTUnwrap(DeskFrame.under(camera(0)))
        let view = camera(1.2)
        let bounds = try XCTUnwrap(desk.extent(seenBy: view))
        XCTAssertLessThan(bounds.lo.x, 1.2)
        XCTAssertGreaterThan(bounds.hi.x, 1.5)
        XCTAssertEqual(desk.place(view.position).at.x, 1.2, accuracy: 0.001)
    }
}
