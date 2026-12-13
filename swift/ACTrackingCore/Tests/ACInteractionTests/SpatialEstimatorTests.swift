import ACInteraction
import ACWire
import XCTest

final class SpatialEstimatorTests: XCTestCase {
    let w = 1920, h = 1080
    var f: Double { SpatialEstimator.Parameters().focalPerWidth * Double(w) }

    /// What the camera would report for a palm of 10 cm at `p` (camera frame, metres).
    func observe(_ p: SIMD3<Double>) -> (centre: SIMD2<Double>, size: Double) {
        (SIMD2(Double(w) / 2 + p.x / p.z * f, Double(h) / 2 + p.y / p.z * f), f * 0.10 / p.z)
    }

    func testAStillHandIsWhereItIs() {
        var s = SpatialEstimator()
        let p = SIMD3(0.05, -0.03, 0.30)
        let o = observe(p)
        for i in 0..<60 { s.add(centre: o.centre, size: o.size, imageWidth: w, at: Double(i) / 240) }
        let at = s.position(of: o.centre, imageWidth: w, imageHeight: h)!
        XCTAssertEqual(at.x, p.x, accuracy: 1e-6); XCTAssertEqual(at.y, p.y, accuracy: 1e-6); XCTAssertEqual(at.z, p.z, accuracy: 1e-6)
        XCTAssertEqual(s.depthRate, 0, accuracy: 1e-9)
        let v = s.velocity(endingAt: 59.0 / 240, imageWidth: w, imageHeight: h)!
        XCTAssertLessThan((v * v).sum().squareRoot(), 1e-6)
    }

    func testAThrowIsReadInItsOwnDirectionWhateverItIs() {
        // the six directions of take demo3d-a's script and one oblique, at 1 m/s, from 25 cm above the camera
        let directions: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -0.5),
                                           SIMD3(0.6, -0.5, 0.62)]
        for d in directions {
            var s = SpatialEstimator()
            for i in 0..<48 {                                   // 0.2 s
                let t = Double(i) / 240
                let o = observe(SIMD3(0.02, 0.01, 0.25) + d * t)
                s.add(centre: o.centre, size: o.size, imageWidth: w, at: t)
            }
            let v = s.velocity(endingAt: 47.0 / 240, imageWidth: w, imageHeight: h)!
            // exact for a straight path seen without noise: the line is fitted to positions in space
            XCTAssertEqual(v.x, d.x, accuracy: 1e-6, "\(d)"); XCTAssertEqual(v.y, d.y, accuracy: 1e-6, "\(d)"); XCTAssertEqual(v.z, d.z, accuracy: 1e-6, "\(d)")
        }
    }

    func testTheReleaseVelocityIsTheOneBeforeTheHandStopped() {
        // 1 m/s to the right for 0.2 s, then the hand stops (as it does after letting go); asked 60 ms later
        // for the velocity at the moment it stopped
        var s = SpatialEstimator()
        for i in 0..<72 {
            let t = Double(i) / 240
            let o = observe(SIMD3(-0.05 + min(t, 0.2), 0, 0.25))
            s.add(centre: o.centre, size: o.size, imageWidth: w, at: t)
        }
        let atStop = s.velocity(endingAt: 0.2, imageWidth: w, imageHeight: h)!
        XCTAssertEqual(atStop.x, 1, accuracy: 1e-6)
        let now = s.velocity(endingAt: 71.0 / 240, imageWidth: w, imageHeight: h)!
        XCTAssertLessThan(now.x, 0.6)
    }

    func testAReleaseReportedLateStillHasItsWindow() {
        // a pinch held through a doubt can be reported up to a second after the fingers opened
        var s = SpatialEstimator()
        for i in 0..<288 {                                      // 1.2 s: moving for the first 0.2 s, then still
            let t = Double(i) / 240
            let o = observe(SIMD3(-0.05 + min(t, 0.2), 0, 0.25))
            s.add(centre: o.centre, size: o.size, imageWidth: w, at: t)
        }
        XCTAssertEqual(s.velocity(endingAt: 0.2, imageWidth: w, imageHeight: h)!.x, 1, accuracy: 1e-6)
    }

    func testNoVelocityFromAWindowThatIsMostlyEmptyNorFromAnImageWithoutSize() {
        var s = SpatialEstimator()
        // a hand seen for 29 ms: eight samples, but they cover a fifth of the window
        for i in 0..<8 {
            let t = Double(i) / 240
            let o = observe(SIMD3(t, 0, 0.25))
            s.add(centre: o.centre, size: o.size, imageWidth: w, at: t)
        }
        XCTAssertNil(s.velocity(endingAt: 7.0 / 240, imageWidth: w, imageHeight: h))
        XCTAssertNil(s.velocity(endingAt: 7.0 / 240, imageWidth: 0, imageHeight: 0))
        XCTAssertNil(s.position(of: SIMD2(10, 10), imageWidth: 0, imageHeight: 0))
        let before = s.position(of: SIMD2(10, 10), imageWidth: w, imageHeight: h)!
        s.add(centre: SIMD2(1, 1), size: 100, imageWidth: 0, at: 1)       // not a sample
        XCTAssertEqual(s.position(of: SIMD2(10, 10), imageWidth: w, imageHeight: h)!, before)
    }

    func testNoiseInThePalmSizeBarelyMovesAThrow() {
        // 0.5% of noise in the size (the tracker's, on a 290 px palm, is about that) on a sideways throw
        var rng = SystemRandomNumberGenerator()
        var worst = 0.0
        for _ in 0..<50 {
            var s = SpatialEstimator()
            for i in 0..<48 {
                let t = Double(i) / 240
                let o = observe(SIMD3(-0.1 + t, 0, 0.25))
                s.add(centre: o.centre, size: o.size * (1 + Double.random(in: -0.005...0.005, using: &rng)), imageWidth: w, at: t)
            }
            let v = s.velocity(endingAt: 47.0 / 240, imageWidth: w, imageHeight: h)!
            worst = max(worst, abs(v.z))
        }
        XCTAssertLessThan(worst, 0.15, "spurious speed along the camera axis, m/s")
    }

    func testTheEngineCarriesSpaceAndAReleaseVelocity() {
        // the schematic hand is not shaped like a real palm: the size is taken from its knuckle triangle here
        var cfg = InteractionEngine.Config(); cfg.spatial.tiltFreeSize = false
        let engine = InteractionEngine(config: cfg)
        var ended: HandState?
        for i in 0..<200 {
            // a hand that pinches at frame 40, moves right (in the image) and lets go at frame 120
            let x = Float(0.3 + 0.3 * min(max(Double(i) - 60, 0), 60) / 60)
            let a: Float = i < 40 ? 1.0 : (i < 120 ? 0.1 : 1.0)
            for s in engine.update(packet(i, [makeHand(aperture: a, centre: SIMD2(x, 0.5))]), time: Double(i) / 240).hands where s.pinch == .ended { ended = s }
        }
        let e = try! XCTUnwrap(ended)
        // palm 0.966 * 300 px, so the hand reads about 25 cm away; 0.3 of the width in 0.25 s is 2304 px/s
        XCTAssertEqual(e.space.z, f * 0.10 / (0.966 * 300), accuracy: 0.01)
        let v = try! XCTUnwrap(e.releaseVelocity)
        XCTAssertEqual(v.x, 2304 / f * e.space.z, accuracy: 0.08)
        XCTAssertEqual(v.y, 0, accuracy: 0.05)
        XCTAssertEqual(v.z, 0, accuracy: 0.05)
    }

    func testThirtySamplesPerSecondGiveAVelocityAndTwoBunchesDoNot() {
        // 30 per second: four or five samples in the 150 ms window (six were asked for, which it can never give)
        var s = SpatialEstimator()
        for i in 0..<12 {
            let t = Double(i) / 30
            let o = observe(SIMD3(-0.1 + 0.5 * t, 0, 0.25))
            s.add(centre: o.centre, size: o.size, imageWidth: w, at: t)
        }
        XCTAssertEqual(s.velocity(endingAt: 11.0 / 30, imageWidth: w, imageHeight: h)!.x, 0.5, accuracy: 1e-6)
        // 240 per second, but only two bunches of four samples 100 ms apart: not a path
        var g = SpatialEstimator()
        for i in [0, 1, 2, 3, 27, 28, 29, 30] {
            let t = Double(i) / 240
            let o = observe(SIMD3(-0.1 + 0.5 * t, 0, 0.25))
            g.add(centre: o.centre, size: o.size, imageWidth: w, at: t)
        }
        XCTAssertNil(g.velocity(endingAt: 30.0 / 240, imageWidth: w, imageHeight: h))
    }

    // --- PalmScale (ledger T-3) ---

    /// The template scaled, tilted about an axis in the image plane, turned in the plane and moved.
    private func palm(scale: Double, tilt: Double, axis: Double, turn: Double, mirrored: Bool = false) -> [SIMD2<Double>] {
        PalmScale.template.map { t in
            var p = mirrored ? SIMD2(-t.x, t.y) : t
            // foreshorten along the direction perpendicular to the tilt axis
            let c = cos(axis), s = sin(axis)
            let along = p.x * c + p.y * s, across = (-p.x * s + p.y * c) * cos(tilt)
            p = SIMD2(along * c - across * s, along * s + across * c)
            let ct = cos(turn), st = sin(turn)
            return SIMD2(p.x * ct - p.y * st, p.x * st + p.y * ct) * scale + SIMD2(700, 400)
        }
    }

    func testTheTiltFreeSizeIsTheSameHoweverThePalmIsTiltedTurnedOrMirrored() {
        for tilt in [0.0, 0.3, 0.8, 1.2] {
            for axis in [0.0, 0.7, 1.5, 2.6] {
                for mirrored in [false, true] {
                    let f = PalmScale.fit(palm(scale: 280, tilt: tilt, axis: axis, turn: 0.9, mirrored: mirrored))!
                    XCTAssertEqual(f.scale, 280, accuracy: 1e-6)
                    XCTAssertEqual(f.flatness, cos(tilt), accuracy: 1e-9)
                }
            }
        }
        // while the size the engine used before shrinks: tilted 50 degrees about the axis across the palm
        // (fingers towards or away from the camera) the longest side of the knuckle triangle is a third shorter
        let flat = palm(scale: 280, tilt: 0, axis: 0, turn: 0), tilted = palm(scale: 280, tilt: 0.87, axis: 0, turn: 0)
        func longest(_ p: [SIMD2<Double>]) -> Double {
            func d(_ a: Int, _ b: Int) -> Double { let v = p[a] - p[b]; return (v * v).sum().squareRoot() }
            return max(d(0, 1), d(1, 4), d(4, 0))
        }
        XCTAssertEqual(longest(flat), 280, accuracy: 3)            // the template's unit is that side
        XCTAssertLessThan(longest(tilted), 0.9 * longest(flat))
    }

    func testTheTiltFreeSizeRefusesPointsItCannotUse() {
        XCTAssertNil(PalmScale.fit([SIMD2(0, 0), SIMD2(1, 1)]))
        XCTAssertNil(PalmScale.fit([SIMD2<Double>](repeating: SIMD2(5, 5), count: 5)))        // all in one place: no size
        XCTAssertNil(PalmScale.fit([SIMD2(.nan, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1), SIMD2(2, 2)]))
    }
}
