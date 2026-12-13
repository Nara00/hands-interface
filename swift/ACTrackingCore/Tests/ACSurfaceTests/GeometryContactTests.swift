// The geometry against synthetic cameras, and the contact decision against scripted heights and sounds. No
// phone has produced any of these numbers.
import XCTest
import simd
@testable import ACSurface

/// A camera `height` above the desk (the world's y = 0 plane), at x = 0, z = 0, looking along -z and
/// `down` radians below the horizon.
private func camera(height: Double = 0.5, down: Double = .pi / 4, focal: Double = 1400) -> SurfaceView {
    let forward = SIMD3(0, -sin(down), -cos(down))
    let right = SIMD3(1.0, 0, 0)
    let up = simd_cross(right, forward)
    let m = simd_double4x4(columns: (SIMD4(right, 0), SIMD4(up, 0), SIMD4(-forward, 0), SIMD4(0, height, 0, 1)))
    return SurfaceView(focal: SIMD2(focal, focal), centre: SIMD2(960, 720), size: SIMD2(1920, 1440), worldFromCamera: m, plane: SIMD4(0, 1, 0, 0))
}

final class GeometryTests: XCTestCase {
    func testScreenDirectionsFromEachSeat() throws {
        let v = camera()
        let forward = SIMD3(0.0, 0, -1), right = SIMD3(1.0, 0, 0)
        // Behind the phone, to its left, facing it, to its right, in the menu's order.
        for (seat, away) in [forward, right, -forward, -right].enumerated() {
            let frame = try XCTUnwrap(DeskFrame.under(v, quarterTurns: seat))
            let step = (away + simd_cross(away, v.normal)) * 0.01
            var pad = TrackpadRecognizer()
            _ = pad.step(time: 0, contacts: [.init(id: 1, at: .zero)])
            let moves = pad.step(time: 1.0 / 60, contacts: [.init(id: 1, at: frame.place(step).at)])
            guard case .move(let d) = moves.first else { return XCTFail("missing move") }
            XCTAssertGreaterThan(d.x, 0, "seat \(seat)")
            XCTAssertLessThan(d.y, 0, "seat \(seat)")
        }
    }

    func testAPointOfTheDeskIsFoundAgainFromItsPixel() {
        for down in [0.6, .pi / 4, 1.05, .pi / 2 - 0.01] {
            let v = camera(down: down)
            let f = DeskFrame.under(v)!
            XCTAssertEqual(simd_length(f.origin), 0, accuracy: 1e-12, "the frame hangs from the phone: straight below it")
            XCTAssertEqual(v.elevation, down, accuracy: 1e-9)
            for p in [SIMD2(0.0, 0.3), SIMD2(0.15, 0.45), SIMD2(-0.2, 0.6)] {
                let X = f.world(p)
                guard let px = v.picture(of: X) else { XCTFail("behind the camera"); continue }
                let back = f.place(v.onDesk(px)!)
                XCTAssertEqual(simd_distance(back.at, p), 0, accuracy: 1e-9)
                XCTAssertEqual(back.height, 0, accuracy: 1e-9)
                // the homography says the same as the ray
                let h = f.pictureFromDesk(v) * SIMD3(p.x, p.y, 1)
                XCTAssertEqual(simd_distance(SIMD2(h.x, h.y) / h.z, px * v.size), 0, accuracy: 1e-6)
            }
        }
        // x is to the right of the way the camera looks, y is that way
        let f = DeskFrame.under(camera())!
        XCTAssertEqual(simd_distance(f.world(SIMD2(1, 0)), SIMD3(1, 0, 0)), 0, accuracy: 1e-12)
        XCTAssertEqual(simd_distance(f.world(SIMD2(0, 1)), SIMD3(0, 0, -1)), 0, accuracy: 1e-12)
        // the person facing the phone across the desk: everything the other way round
        let facing = DeskFrame.under(camera(), quarterTurns: 2)!
        XCTAssertEqual(simd_distance(facing.place(f.world(SIMD2(0.1, 0.3))).at, SIMD2(-0.1, -0.3)), 0, accuracy: 1e-12)
        // nothing above the horizon is on the desk
        XCTAssertNil(camera(down: 0.3).onDesk(SIMD2(0.5, 0.0)))
        XCTAssertNil(DeskFrame.under(camera(height: -0.2)))
    }

    func testTwoMarksPutTheRegionsBackAfterThePhoneWasMoved() {
        // the regions were drawn with the phone in one place; the marks were at (0.10, 0.30) and (0.30, 0.35)
        let first = DeskFrame.under(camera())!
        let kept = (a: SIMD2(0.10, 0.30), b: SIMD2(0.30, 0.35))
        let markA = first.world(kept.a), markB = first.world(kept.b), lamp = first.world(SIMD2(-0.2, 0.5))
        // the phone is moved 12 cm sideways, 7 cm back, and turned 25 degrees: a new frame hangs from it
        let turn = 25.0 * .pi / 180
        var moved = camera()
        let spin = simd_double4x4(simd_quatd(angle: turn, axis: SIMD3(0, 1, 0)))
        moved.worldFromCamera = simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0.12, 0, 0.07, 1))) * spin * moved.worldFromCamera
        let second = DeskFrame.under(moved)!
        XCTAssertGreaterThan(simd_distance(second.place(lamp).at, SIMD2(-0.2, 0.5)), 0.1, "everything has moved with the phone")
        // the person touches the two marks again
        let back = second.registered(seen: (second.place(markA).at, second.place(markB).at), kept: kept)!
        XCTAssertEqual(simd_distance(back.place(lamp).at, SIMD2(-0.2, 0.5)), 0, accuracy: 1e-9)
        XCTAssertEqual(simd_distance(back.place(markA).at, kept.a), 0, accuracy: 1e-9)
        XCTAssertEqual(back.place(first.world(SIMD2(0, 0.2), height: 0.03)).height, 0.03, accuracy: 1e-9)
        // two touches that are not those two marks (4 cm too far apart) are refused
        XCTAssertNil(second.registered(seen: (second.place(markA).at, second.place(markB).at + SIMD2(0.04, 0)), kept: kept))
    }

    func testAHoveringFingerIsPlacedRightWithADepthAndTooFarWithout() {
        let v = camera(height: 0.5, down: .pi / 4)
        let f = DeskFrame.under(v)!
        let finger = f.world(SIMD2(0.05, 0.40), height: 0.03)
        let px = v.picture(of: finger)!
        // with the depth: straight below the finger, and its height
        let depth = simd_dot(finger - v.position, simd_normalize(v.forward))
        let seen = f.place(v.point(px, depth: depth))
        XCTAssertEqual(simd_distance(seen.at, SIMD2(0.05, 0.40)), 0, accuracy: 1e-9)
        XCTAssertEqual(seen.height, 0.03, accuracy: 1e-9)
        // without: where the ray lands, beyond the finger by its height over the slope of the ray
        let landed = f.place(v.onDesk(px)!).at
        let slope = (0.5 - 0.03) / simd_length(SIMD2(0.05, 0.40))
        XCTAssertEqual(simd_length(landed) - simd_length(SIMD2(0.05, 0.40)), 0.03 / slope, accuracy: 1e-9)
        XCTAssertEqual(simd_length(landed) - simd_length(SIMD2(0.05, 0.40)), 0.026, accuracy: 0.001, "2.6 cm too far for 3 cm of hover, from this angle")
    }

    func testAHandIsPutOnTheDesk() {
        let v = camera()
        let f = DeskFrame.under(v)!
        // a flat hand: 21 points in a patch of desk, fingertips furthest away
        var points: [SIMD2<Double>] = [], depths: [Double?] = []
        for i in 0..<21 {
            let finger = i == 0 ? 2 : (i - 1) / 4, joint = i == 0 ? 0 : (i - 1) % 4 + 1
            let at = SIMD2(-0.04 + 0.02 * Double(finger), 0.30 + 0.025 * Double(joint))
            let X = f.world(at, height: 0.01)
            points.append(v.picture(of: X)!)
            depths.append(simd_dot(X - v.position, simd_normalize(v.forward)))
        }
        let placed = SurfaceGeometry.place([HandObservation(id: 1, points: points, depths: depths)], view: v, frame: f)
        XCTAssertEqual(placed.touches.count, 5)
        XCTAssertEqual(Set(placed.touches.map(\.id)).count, 5)
        let index = placed.touches.first { $0.finger == .index }!
        XCTAssertEqual(simd_distance(index.at, SIMD2(-0.02, 0.40)), 0, accuracy: 1e-9)
        XCTAssertEqual(index.height!, 0.01, accuracy: 1e-9)
        XCTAssertFalse(index.isDown, "placing decides nothing about contact")
        let hand = placed.hands[0]
        XCTAssertEqual(simd_distance(hand.wrist ?? .zero, SIMD2(0, 0.30)), 0, accuracy: 1e-9)
        XCTAssertEqual(simd_distance(hand.knuckle, SIMD2(0, 0.35)), 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(hand.outline.count, 4)
        XCTAssertTrue(Shape.polygon(hand.outline).contains(hand.palm + SIMD2(0, 0.02)))
        // a hole in the depth map: the ray is used, and no height is claimed
        depths[8] = nil
        let holed = SurfaceGeometry.place([HandObservation(id: 1, points: points, depths: depths)], view: v, frame: f)
        XCTAssertNil(holed.touches.first { $0.finger == .index }!.height)
        // the part of the desk in the picture is in front of the phone
        let extent = f.extent(seenBy: v)!
        XCTAssertTrue(extent.lo.y > 0 && extent.hi.y <= 0.9 + 1e-9 && extent.lo.x < -0.1 && extent.hi.x > 0.1, "\(extent)")
    }
}

final class ContactTests: XCTestCase {
    private func run(_ c: inout ContactEstimator, _ heights: [Double?], from t0: Double = 0, belief: Double = 0, sounds: [Int: SoundOnset.Kind] = [:], at: (Int) -> SIMD2<Double> = { _ in SIMD2(0, 0.3) }) -> [Bool] {
        heights.enumerated().map { i, h in
            let t = t0 + Double(i) / 60
            let onsets = sounds[i].map { [SoundOnset(time: t, kind: $0)] } ?? []
            return c.step(time: t, touches: [SurfaceTouch(id: 1, at: at(i), height: h, contact: belief, isDown: false)], onsets: onsets)[0].isDown
        }
    }

    func testAFingerIsDownWhileItRestsAndNotWhileItHovers() {
        var c = ContactEstimator()
        var seed: UInt64 = 3
        func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (Double(seed >> 40) / Double(1 << 24) - 0.5) * 0.003 }
        var heights: [Double?] = []
        for i in 0..<12 { heights.append(0.05 - 0.052 * Double(i) / 12 + noise()) }       // coming down
        for _ in 0..<30 { heights.append(-0.002 + noise()) }                                 // resting, with a depth map's noise
        for i in 0..<12 { heights.append(-0.002 + 0.052 * Double(i) / 12 + noise()) }        // lifting
        for _ in 0..<30 { heights.append(0.03 + noise()) }                                  // hovering clearly above the desk
        let down = run(&c, heights)
        XCTAssertFalse(down[0])
        XCTAssertTrue(down[20..<40].allSatisfy { $0 }, "down throughout the rest, with no flicker")
        XCTAssertTrue(down[56...].allSatisfy { !$0 }, "a hover is not a touch")
        XCTAssertEqual(zip(down, down.dropFirst()).filter { $0 != $1 }.count, 2, "one landing, one lift")
    }

    func testASoundPutsTheFingerDownBeforeTheHeightDoes() throws {
        var plain = ContactEstimator(), heard = ContactEstimator()
        var heights: [Double?] = []
        for i in 0..<10 { heights.append(0.06 - 0.062 * Double(i) / 9) }
        for _ in 0..<20 { heights.append(-0.002) }
        // The microphone's news of the impact is here before the camera's picture of the same moment (a picture
        // takes tens of milliseconds to arrive and be read): when the sound comes, the newest picture still
        // shows the finger a centimetre up. Here: two frames early.
        let impact = 7
        let a = run(&plain, heights), b = run(&heard, heights, sounds: [impact: .tap])
        XCTAssertTrue(b[impact], "down when the sound comes")
        XCTAssertGreaterThan(try XCTUnwrap(a.firstIndex(of: true)), impact, "the height alone is later")
        XCTAssertTrue(b[impact...].allSatisfy { $0 }, "and it stays down while the height catches up")
        // a sound with the finger far above the desk puts nothing down
        var far = ContactEstimator()
        XCTAssertFalse(run(&far, Array(repeating: 0.08, count: 20), sounds: [10: .knock]).contains(true))
    }

    func testWhereAFingerRestsIsLearntFromTheDeskAndNotFromAHover() {
        // a thick finger, or a depth sensor that reads high: its top rests at 21 mm, above the first threshold
        var c = ContactEstimator()
        XCTAssertFalse(run(&c, Array(repeating: 0.021, count: 30)).contains(true), "not known to be resting yet")
        // "lay your hand flat": now it is
        c.learnRest(from: [SurfaceTouch(id: 1, at: SIMD2(0, 0.3), height: 0.021)], time: 0.5)
        XCTAssertEqual(c.restHeight(of: 1)!, 0.021, accuracy: 0.001)
        XCTAssertTrue(run(&c, Array(repeating: 0.021, count: 10), from: 0.55).last!)
        // hovering still, just above the band, for two seconds teaches it nothing
        _ = run(&c, Array(repeating: 0.045, count: 20), from: 0.8)
        XCTAssertFalse(run(&c, Array(repeating: 0.036, count: 120), from: 1.2).contains(true))
        XCTAssertEqual(c.restHeight(of: 1)!, 0.021, accuracy: 0.001)
    }

    func testRestIsLearntPerFingerAcrossStrokesAndNotFromAHover() throws {
        var estimator = ContactEstimator()
        for i in 0..<120 {
            _ = estimator.step(time: Double(i) / 60, touches: [
                SurfaceTouch(id: 1, at: .zero, height: -0.003),
                SurfaceTouch(id: 2, finger: .middle, at: .zero, height: 0),
                SurfaceTouch(id: 3, finger: .ring, at: .zero, height: 0.010)
            ])
        }
        XCTAssertEqual(try XCTUnwrap(estimator.restHeight(of: 3)), -0.002, accuracy: 1e-6)
        _ = estimator.step(time: 2.5, touches: [])
        XCTAssertEqual(try XCTUnwrap(estimator.restHeight(of: 1)), -0.003, accuracy: 0.0002)
        XCTAssertEqual(try XCTUnwrap(estimator.restHeight(of: 2)), 0, accuracy: 0.0002)
    }

    func testIsolatedDepthSpikesCannotLandOrLiftAndHolesExpire() {
        var c = ContactEstimator()
        let low = [Double?](repeating: -0.002, count: 15)
        let high = [Double?](repeating: 0.012, count: 10)
        XCTAssertFalse(run(&c, high + [-0.014] + high).contains(true))
        let stroke = run(&c, low + [0.10] + low + [nil, nil, nil, nil], from: 0.4)
        XCTAssertTrue(stroke[14...].allSatisfy { $0 })
        XCTAssertFalse(run(&c, Array(repeating: nil, count: 12), from: 1.0).last!)
    }

    func testAHoleInTheDepthSaysNothingAndASoundBelongsToOneFinger() {
        // down, then four frames with no height (the depth map shows the desk past the finger): still down
        var c = ContactEstimator()
        let down = run(&c, Array(repeating: -0.002, count: 10) + Array(repeating: nil, count: 4) + Array(repeating: -0.002, count: 5))
        XCTAssertTrue(down[4...].allSatisfy { $0 }, "\(down)")
        // Signed heights around the plane are useful, while the background is a hole.
        let v = SurfaceView(focal: SIMD2(1400, 1400), centre: SIMD2(960, 720), size: SIMD2(1920, 1440),
                            worldFromCamera: simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0.5, 0, 1))), plane: SIMD4(0, 1, 0, 0))
        let f = DeskFrame.under(v)!
        let points = Array(repeating: SIMD2(0.5, 0.5), count: 21)
        var depths = [Double?](repeating: 0.49, count: 21)
        depths[4] = 0.5
        depths[8] = 0.514
        depths[16] = 0.53
        depths[20] = 0.09
        let placed = SurfaceGeometry.place([HandObservation(id: 0, points: points, depths: depths)], view: v, frame: f)
        XCTAssertEqual(placed.touches[0].height, 0)
        XCTAssertEqual(placed.touches[1].height ?? 1, -0.014, accuracy: 1e-9)
        XCTAssertEqual(placed.touches[2].height ?? 1, 0.01, accuracy: 1e-9)
        XCTAssertNil(placed.touches[3].height)
        XCTAssertNil(placed.touches[4].height)

        // two fingers: one lands (seen), its sound comes a frame later; the neighbour resting just above the
        // band is not put down by it
        var two = ContactEstimator()
        var neighbourDown = false
        for i in 0..<30 {
            let t = Double(i) / 60
            let landing = max(-0.002, 0.05 - 0.052 * Double(i) / 8)
            let onsets = i == 9 ? [SoundOnset(time: t, kind: .tap)] : []
            let out = two.step(time: t, touches: [SurfaceTouch(id: 1, at: SIMD2(0, 0.3), height: landing, contact: 0, isDown: false),
                                                  SurfaceTouch(id: 2, at: SIMD2(0.02, 0.3), height: 0.022, contact: 0, isDown: false)], onsets: onsets)
            neighbourDown = neighbourDown || out[1].isDown
            if i >= 9 { XCTAssertTrue(out[0].isDown) }
        }
        XCTAssertFalse(neighbourDown)
        // a sound with nothing coming down creates no touch
        var none = ContactEstimator()
        XCTAssertFalse(run(&none, Array(repeating: 0.022, count: 20), sounds: [10: .tap]).contains(true))
    }

    func testWithoutAHeightTheSensorsBeliefDecidesAndASoundAloneIsOnlyATap() {
        // a stand-in that knows (the Mac's own trackpad)
        var c = ContactEstimator()
        XCTAssertTrue(run(&c, Array(repeating: nil, count: 5), belief: 1).allSatisfy { $0 })
        XCTAssertFalse(run(&c, Array(repeating: nil, count: 5), from: 0.2, belief: 0).contains(true))
        // a camera with no depth: a finger that was moving and stopped when the sound came is down, briefly
        var s = ContactEstimator()
        let down = run(&s, Array(repeating: nil, count: 40), sounds: [10: .tap]) { i in SIMD2(0, 0.3 - 0.004 * Double(min(i, 9))) }
        XCTAssertFalse(down[..<10].contains(true))
        XCTAssertTrue(down[10])
        XCTAssertFalse(down[25...].contains(true), "nothing says when it lifted: it is not held down")
    }
}
