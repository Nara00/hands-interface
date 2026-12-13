import ACInteraction
import ACWire
import XCTest

/// The pointer filter: what it must do that a first-order low-pass cannot, and what it must not do.
final class PointerFilterTests: XCTestCase {
    // The engine's units: image heights. 1500 px/s^2 and 0.6 px of a 1080-line image.
    private func make() -> PointerFilter { PointerFilter(acceleration: 1500.0 / 1080, noise: 0.6 / 1080) }

    /// Deterministic noise in -1...1 (no dependence on the platform's generator).
    private struct LCG {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    func testAHandMovingSteadilyIsNotLeftBehind() {
        var f = make()
        let v = SIMD2(0.3, -0.1)            // image heights per second: a slow drag
        var out = SIMD2(0.0, 0.0)
        for i in 0..<480 {
            let t = Double(i) / 240
            out = f.update(v * t, at: t)
        }
        let truth = v * (479.0 / 240)
        // a 1 Hz low-pass would trail this motion by 0.3 / (2 pi) = 0.048 heights (52 px of 1080)
        XCTAssertLessThan(abs(out.x - truth.x), 1e-4)
        XCTAssertLessThan(abs(out.y - truth.y), 1e-4)
        XCTAssertEqual(f.velocity.x, v.x, accuracy: 1e-3)
        XCTAssertEqual(f.velocity.y, v.y, accuracy: 1e-3)
    }

    func testAStillHandIsSmoothed() {
        var f = make()
        var rng = LCG()
        let sigma = 0.6 / 1080
        var raw = 0.0, filtered = 0.0, steps = 0.0, rawSteps = 0.0
        var last = SIMD2(0.5, 0.5), lastRaw = SIMD2(0.5, 0.5)
        for i in 0..<2400 {
            let z = SIMD2(0.5 + sigma * rng.next() * 1.7, 0.5 + sigma * rng.next() * 1.7)
            let o = f.update(z, at: Double(i) / 240)
            if i >= 240 {
                raw += ((z - SIMD2(0.5, 0.5)) * (z - SIMD2(0.5, 0.5))).sum()
                filtered += ((o - SIMD2(0.5, 0.5)) * (o - SIMD2(0.5, 0.5))).sum()
                steps += ((o - last) * (o - last)).sum()
                rawSteps += ((z - lastRaw) * (z - lastRaw)).sum()
            }
            last = o; lastRaw = z
        }
        XCTAssertLessThan(filtered.squareRoot(), 0.5 * raw.squareRoot(), "distance from the true position is at least halved")
        XCTAssertLessThan(steps.squareRoot(), 0.25 * rawSteps.squareRoot(), "frame-to-frame tremor is cut harder (measured: to 19%)")
    }

    func testReadingAheadFollowsAMovingHandAndLeavesAStillOneAlone() {
        var moving = make(), still = make()
        var rng = LCG()
        for i in 0..<480 {
            let t = Double(i) / 240
            moving.update(SIMD2(0.4 * t, 0.5), at: t)
            still.update(SIMD2(0.5 + 0.0005 * rng.next(), 0.5 + 0.0005 * rng.next()), at: t)
        }
        let fade = 80.0 / 1080
        let lead = moving.lead(0.03, fadeSpeed: fade)
        XCTAssertEqual(lead.x, 0.4 * 0.03, accuracy: 0.4 * 0.03 * 0.05, "30 ms ahead at 0.4 heights per second")
        XCTAssertEqual(lead.y, 0, accuracy: 1e-5)
        let rest = still.lead(0.03, fadeSpeed: fade)
        XCTAssertLessThan((rest * rest).sum().squareRoot(), 0.2 / 1080, "a still hand is moved by less than a fifth of a pixel")
        XCTAssertEqual(moving.lead(-1, fadeSpeed: fade), SIMD2(0, 0), "never read into the past")
    }

    func testALongGapStartsAgainAndAnOldSampleIsIgnored() {
        var f = make()
        for i in 0..<240 { f.update(SIMD2(Double(i) / 240, 0.5), at: Double(i) / 240) }
        XCTAssertGreaterThan(f.velocity.x, 0.9)
        let stale = f.update(SIMD2(9, 9), at: 0.5)          // earlier than the newest sample
        XCTAssertLessThan(stale.x, 1.1, "a sample from the past changes nothing")
        let after = f.update(SIMD2(0.2, 0.8), at: 2.0)       // a second later
        XCTAssertEqual(after, SIMD2(0.2, 0.8))
        XCTAssertEqual(f.velocity, SIMD2(0, 0), "the old velocity is not carried across the gap")
    }

    func testTheEngineReportsVelocityAndAdvancesThePointer() {
        let engine = InteractionEngine()
        var last: HandState?
        // an open hand moving right at 0.2 image widths per second
        for i in 0..<240 {
            let x = Float(0.3 + 0.2 * Double(i) / 240)
            last = engine.update(packet(i, [makeHand(aperture: 1.2, centre: SIMD2(x, 0.6))]), time: Double(i) / 240).hands.first
        }
        let h = try! XCTUnwrap(last)
        XCTAssertEqual(h.cursorVelocity.x, 0.2, accuracy: 0.01)
        XCTAssertEqual(h.cursorVelocity.y, 0, accuracy: 0.01)
        XCTAssertGreaterThan(h.leadConfidence, 0.9)
        let ahead = h.advanced(by: 0.025)
        XCTAssertEqual(ahead.cursor.x - h.cursor.x, 0.2 * 0.025 * h.leadConfidence, accuracy: 1e-4)
        XCTAssertEqual(ahead.pinchPoint.x - h.pinchPoint.x, ahead.cursor.x - h.cursor.x, accuracy: 1e-9)
        XCTAssertEqual(h.advanced(by: 0).cursor, h.cursor)
        // the One Euro pointer has no velocity, so it is never moved
        var config = InteractionEngine.Config()
        config.cursorFilter = .oneEuro
        let old = InteractionEngine(config: config)
        var o: HandState?
        for i in 0..<60 { o = old.update(packet(i, [makeHand(aperture: 1.2, centre: SIMD2(0.3 + Float(i) * 0.001, 0.6))]), time: Double(i) / 240).hands.first }
        XCTAssertEqual(o?.advanced(by: 0.03).cursor, o?.cursor)
    }
}

/// The precision gain: a resting hand's pointer does not move, a moving hand's pointer follows in full.
final class PrecisionGainTests: XCTestCase {
    private func make() -> PrecisionGain { PrecisionGain(stillSpeed: 60.0 / 1080, movingSpeed: 250.0 / 1080) }

    func testSwayBelowTheStillSpeedDoesNotMoveThePointer() {
        var g = make()
        var out = SIMD2(0.5, 0.5)
        // a 2 Hz sway of one pixel: peak speed 12.6 px/s, a fifth of the still speed
        for i in 0..<960 {
            let t = Double(i) / 240
            let a = 1.0 / 1080, w = 2 * Double.pi * 2
            out = g.update(position: SIMD2(0.5 + a * sin(w * t), 0.5), velocity: SIMD2(a * w * cos(w * t), 0), dt: 1.0 / 240)
        }
        XCTAssertEqual(out.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(g.gain, 0, accuracy: 1e-9)
    }

    func testAMovingHandIsFollowedInFullAndTheOffsetIsTakenUp() {
        var g = make()
        // rest half a pixel away from where the pointer froze, then move at 600 px/s for half a second
        _ = g.update(position: SIMD2(0.5, 0.5), velocity: SIMD2(0, 0), dt: 1.0 / 240)
        _ = g.update(position: SIMD2(0.5, 0.5), velocity: SIMD2(0, 0), dt: 1.0 / 240)
        var out = SIMD2(0.0, 0.0)
        let v = 600.0 / 1080
        for i in 1...120 {
            out = g.update(position: SIMD2(0.5 + 0.0005 + v * Double(i) / 240, 0.5), velocity: SIMD2(v, 0), dt: 1.0 / 240)
        }
        XCTAssertEqual(g.gain, 1, accuracy: 1e-3)
        XCTAssertEqual(out.x, 0.5 + 0.0005 + v * 0.5, accuracy: 0.002, "within two thousandths of the hand after half a second of motion")
    }

    func testSwitchedOffItPassesThePointerThrough() {
        var g = PrecisionGain(stillSpeed: 0, movingSpeed: 0)
        XCTAssertEqual(g.update(position: SIMD2(0.3, 0.7), velocity: SIMD2(0, 0), dt: 1.0 / 240), SIMD2(0.3, 0.7))
        XCTAssertEqual(g.update(position: SIMD2(0.31, 0.7), velocity: SIMD2(0, 0), dt: 1.0 / 240), SIMD2(0.31, 0.7))
        XCTAssertEqual(g.gain, 1)
    }
}
