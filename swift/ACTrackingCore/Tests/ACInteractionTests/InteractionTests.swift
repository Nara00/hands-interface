import ACInteraction
import ACWire
import XCTest

/// A schematic hand in normalised image coordinates with a given pinch aperture (in hand sizes).
func makeHand(aperture: Float, centre: SIMD2<Float> = SIMD2(0.5, 0.5), fist: Bool = false, w: Float = 1920, h: Float = 1080,
              palmPx: Float = 300, handednessRaw: Float = 0.9, foldIndex: Bool = false) -> WireHand {
    var px = [SIMD2<Float>](repeating: SIMD2(0, 0), count: 21)
    px[0] = SIMD2(0, 0)
    px[5] = SIMD2(0.35, -0.9) * palmPx; px[9] = SIMD2(0, -1.0) * palmPx
    px[13] = SIMD2(-0.2, -0.9) * palmPx; px[17] = SIMD2(-0.35, -0.7) * palmPx
    let ext: Float = fist ? 0.9 : 1.9
    px[12] = SIMD2(0, -ext) * palmPx; px[16] = SIMD2(-0.2, -ext * 0.95) * palmPx; px[20] = SIMD2(-0.4, -ext * 0.8) * palmPx
    px[8] = (foldIndex ? SIMD2<Float>(0.3, -1.0) : SIMD2<Float>(0.3, -1.6)) * palmPx      // folded: a real fist
    let wristToIndex = (px[5] * px[5]).sum().squareRoot(), indexToPinky = ((px[5] - px[17]) * (px[5] - px[17])).sum().squareRoot()
    let pinkyToWrist = (px[17] * px[17]).sum().squareRoot()
    px[4] = px[8] + SIMD2(aperture * max(wristToIndex, indexToPinky, pinkyToWrist), 0)
    var lm = SIMD64<Float>(repeating: 0)
    for i in 0..<21 {
        lm[3 * i] = centre.x + px[i].x / w
        lm[3 * i + 1] = centre.y + px[i].y / h
    }
    return WireHand(presence: 0.99, handednessRaw: handednessRaw, landmarks: lm)
}

func packet(_ seq: Int, _ hands: [WireHand]) -> HandPacket {
    HandPacket(seq: UInt32(seq), captureTimeNs: UInt64(seq) * 4_166_667, sendTimeNs: 0, imageWidth: 1920, imageHeight: 1080, hands: hands)
}

final class WireTests: XCTestCase {
    func testHandPacketRoundTrip() {
        let p = HandPacket(seq: 7, captureTimeNs: 123_456_789_012, sendTimeNs: 123_456_999_999, imageWidth: 1920, imageHeight: 1080,
                           ranDetector: true, deliveryMicros: 8800, cropMicros: 210, inferenceMicros: 1090, processMicros: 1500,
                           hands: [makeHand(aperture: 0.2), makeHand(aperture: 1.0, centre: SIMD2(0.2, 0.7))])
        let d = p.encoded()
        XCTAssertEqual(d.count, HandPacket.maxBytes)
        XCTAssertEqual(HandPacket(d), p)
        XCTAssertNil(HandPacket(d.prefix(40)))
        var bad = d; bad[0] = 0
        XCTAssertNil(HandPacket(bad))
        // exactly one packet: nothing after it, no undefined flag or reserved bits, an image with a size, finite numbers
        XCTAssertNil(HandPacket(d + Data([0])))
        var flags = d; flags[7] |= 0x02
        XCTAssertNil(HandPacket(flags))
        var reserved = d; reserved[40] = 1
        XCTAssertNil(HandPacket(reserved))
        var noSize = d; noSize[28] = 0; noSize[29] = 0
        XCTAssertNil(HandPacket(noSize))
        var nan = d
        withUnsafeBytes(of: Float.nan.bitPattern.littleEndian) { nan.replaceSubrange(HandPacket.headerBytes + 8 ..< HandPacket.headerBytes + 12, with: $0) }
        XCTAssertNil(HandPacket(nan))
        XCTAssertNotNil(HandPacket(d))
        XCTAssertEqual(HandPacket(packet(1, []).encoded())?.handCount, 0)
    }

    func testTimeProbeOffset() {
        // sensor clock = host clock - 1000 ns; 300 ns each way, 50 ns inside the sensor
        let ping = TimeProbe(ping: 10_000)
        let pong = ping.pong(receivedAt: 9_300, sentAt: 9_350)
        let back = TimeProbe(pong.encoded())!
        let r = back.offsetAndRoundTrip(receivedAt: 10_650)
        XCTAssertEqual(r.offsetNs, 1000)
        XCTAssertEqual(r.roundTripNs, 600)
    }

    func testRecordingRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("actest-\(UUID().uuidString).acrec")
        defer { try? FileManager.default.removeItem(at: url) }
        let ps = (0..<5).map { packet($0, $0 % 2 == 0 ? [makeHand(aperture: 0.5)] : []) }
        try TrackRecording.write(ps, to: url)
        XCTAssertEqual(try TrackRecording.read(url), ps)
    }
}

final class InteractionTests: XCTestCase {
    /// Rule 1 (the thresholds frozen on the first takes), kept reproducible.
    func testPinchTriggerCountsEventsAndHoldsThroughMotionNoise() {
        var cfg = InteractionEngine.Config(); cfg.pinchRule = .v1
        let engine = InteractionEngine(config: cfg)
        var began = 0, ended = 0
        // 3 pinches; while "closed" the aperture wobbles up to 0.65, as measured in real drags
        var apertures: [Float] = []
        for _ in 0..<3 {
            apertures += [Float](repeating: 1.1, count: 60)
            apertures += (0..<120).map { 0.15 + 0.5 * abs(sin(Float($0) * 0.3)) }
        }
        apertures += [Float](repeating: 1.1, count: 60)
        for (i, a) in apertures.enumerated() {
            let f = engine.update(packet(i, [makeHand(aperture: a)]), time: Double(i) / 240)
            for h in f.hands { if h.pinch == .began { began += 1 }; if h.pinch == .ended { ended += 1 } }
        }
        XCTAssertEqual(began, 3)
        XCTAssertEqual(ended, 3)
    }

    /// Rule 1's fist test (no outer finger extended). Rule 2's is in PinchTriggerTests.
    func testFistDoesNotStartAPinch() {
        var cfg = InteractionEngine.Config(); cfg.pinchRule = .v1
        let engine = InteractionEngine(config: cfg)
        var began = 0
        for i in 0..<240 {
            let f = engine.update(packet(i, [makeHand(aperture: i < 60 ? 1.0 : 0.1, fist: i >= 60)]), time: Double(i) / 240)
            began += f.hands.filter { $0.pinch == .began }.count
        }
        XCTAssertEqual(began, 0)
    }

    func testIdentityFollowsHandsAcrossSlotSwapsAndTwoHandGestureAppears() {
        let engine = InteractionEngine()
        var idsLeft = Set<Int>(), idsRight = Set<Int>()
        var sawGesture = false
        for i in 0..<120 {
            let ap: Float = i < 10 ? 1.0 : 0.1      // seen open first: a hand born closed is not armed
            let a = makeHand(aperture: ap, centre: SIMD2(0.3, 0.5)), b = makeHand(aperture: ap, centre: SIMD2(0.7, 0.5))
            let f = engine.update(packet(i, i % 2 == 0 ? [a, b] : [b, a]), time: Double(i) / 240)
            for h in f.hands { if h.rawCursor.x < 0.5 { idsLeft.insert(h.id) } else { idsRight.insert(h.id) } }
            if let g = f.twoHand { sawGesture = true; XCTAssertEqual(g.distance, 0.4 * 1920 / 1080, accuracy: 0.02) }
        }
        XCTAssertEqual(idsLeft.count, 1)
        XCTAssertEqual(idsRight.count, 1)
        XCTAssertTrue(idsLeft.isDisjoint(with: idsRight))
        XCTAssertTrue(sawGesture)
    }

    func testPinchEndsWhenTheHandDisappears() {
        var cfg = InteractionEngine.Config(); cfg.maxMissedSeconds = 5.0 / 240
        let engine = InteractionEngine(config: cfg)
        var ended = 0
        for i in 0..<60 {
            let f = engine.update(packet(i, i < 20 ? [makeHand(aperture: i < 5 ? 1.0 : 0.1)] : []), time: Double(i) / 240)
            ended += f.hands.filter { $0.pinch == .ended }.count
        }
        XCTAssertEqual(ended, 1)
    }

    func testAHandBornPinchingDoesNotClickUntilItHasBeenSeenOpen() {
        let engine = InteractionEngine()
        var began = 0
        for i in 0..<240 {
            // closed from the first frame, opens at 120, pinches again at 180
            let a: Float = i < 120 ? 0.1 : (i < 180 ? 1.0 : 0.1)
            began += engine.update(packet(i, [makeHand(aperture: a)]), time: Double(i) / 240).hands.filter { $0.pinch == .began }.count
        }
        XCTAssertEqual(began, 1)
    }

    func testADuplicateOfAPinchingHandIsNotASecondHand() {
        let engine = InteractionEngine()
        var began = 0, maxHands = 0
        for i in 0..<360 {
            let a: Float = i < 60 ? 1.0 : 0.1
            var hands = [makeHand(aperture: a)]
            // the tracker reports the same hand twice for 40 frames in the middle of the pinch
            if (150..<190).contains(i) { hands.append(makeHand(aperture: 0.1, centre: SIMD2(0.505, 0.5))) }
            let f = engine.update(packet(i, hands), time: Double(i) / 240)
            began += f.hands.filter { $0.pinch == .began }.count
            maxHands = max(maxHands, f.hands.count)
        }
        XCTAssertEqual(began, 1)
        XCTAssertEqual(maxHands, 1)
    }

    func testReleaseIsImmediateWhenClearlyOpenAndDebouncedWhenMarginal() {
        var d = PinchDetector()
        _ = d.update(aperture: 1.0, time: 0)
        XCTAssertEqual(d.update(aperture: 0.1, time: 0.01), .began)
        // a 20 ms excursion just above the leave level does not end the pinch
        for k in 0..<5 { XCTAssertEqual(d.update(aperture: 0.75, time: 0.02 + Double(k) / 240), .held) }
        XCTAssertEqual(d.update(aperture: 0.1, time: 0.05), .held)
        // a marginal release ends it after the hold time
        var endedAt = -1.0
        for k in 0..<24 where endedAt < 0 { if d.update(aperture: 0.75, time: 0.06 + Double(k) / 240) == .ended { endedAt = Double(k) / 240 } }
        XCTAssertEqual(endedAt, 0.035, accuracy: 0.005)
        // a clear opening ends it on the same frame
        XCTAssertEqual(d.update(aperture: 0.1, time: 0.3), .began)
        XCTAssertEqual(d.update(aperture: 1.0, time: 0.31), .ended)
    }

    /// The hand stays one identity (it moves 3.6 px per frame) while its fingertips slide out through the top
    /// edge; the pinch then closes with the tips outside. The in-view rule decides: no click with it, one
    /// without it. (An earlier version of this test moved the hand so far in one step that it became a new,
    /// unarmed identity, and passed whether the rule was on or off.)
    func testAPinchWhoseFingertipsAreOutsideTheImageDoesNotClick() {
        func run(requireInView: Bool) -> (began: Int, ids: Set<Int>, tipY: Float, palmY: Double) {
            var cfg = InteractionEngine.Config(); cfg.requireInView = requireInView
            let engine = InteractionEngine(config: cfg)
            var began = 0, ids = Set<Int>(), tipY: Float = 0, palmY = 0.0
            for i in 0..<180 {
                let y: Float = 0.60 - 0.20 * min(Float(i) / 60, 1)          // wrist 0.60 -> 0.40 over 60 frames
                let hand = makeHand(aperture: i < 100 ? 1.0 : 0.1, centre: SIMD2(0.5, y))
                let f = engine.update(packet(i, [hand]), time: Double(i) / 240)
                began += f.hands.filter { $0.pinch == .began }.count
                for h in f.hands { ids.insert(h.id); palmY = h.rawCursor.y }
                tipY = hand.landmarks[3 * Landmark.indexTip + 1]
            }
            return (began, ids, tipY, palmY)
        }
        let on = run(requireInView: true), off = run(requireInView: false)
        XCTAssertLessThan(on.tipY, 0)                    // the index tip really is above the top edge
        XCTAssertGreaterThan(on.palmY, 0)                // while the palm centre is still inside
        XCTAssertEqual(on.ids.count, 1)                  // and it was one hand throughout
        XCTAssertEqual(off.ids.count, 1)
        XCTAssertEqual(on.began, 0)
        XCTAssertEqual(off.began, 1)
    }

    func testAStalledStreamCancelsAHeldPinchAndTheNextHandDoesNotInheritIt() {
        let engine = InteractionEngine()
        var heldID = -1
        for i in 0..<60 {
            let f = engine.update(packet(i, [makeHand(aperture: i < 20 ? 1.0 : 0.1)]), time: Double(i) / 240)
            if let h = f.hands.first, h.isPinching { heldID = h.id }
        }
        XCTAssertGreaterThanOrEqual(heldID, 0)
        // nothing arrives for a second; then a closed hand is seen at the very same place
        let f = engine.update(packet(60, [makeHand(aperture: 0.1)]), time: 60.0 / 240 + 1.0)
        let ended = f.hands.filter { $0.pinch == .ended }
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.id, heldID)
        XCTAssertEqual(ended.first?.cancelled, true)
        XCTAssertNotNil(ended.first?.dragCursor)                         // last anchored position is still reported
        let live = f.hands.filter { $0.pinch != .ended }
        XCTAssertEqual(live.count, 1)
        XCTAssertNotEqual(live.first?.id, heldID)                        // a new identity,
        XCTAssertEqual(live.first?.isPinching, false)                    // not armed, so not pinching although closed
    }

    func testTimeGoingBackwardsCancelsWhatWasHeld() {
        let engine = InteractionEngine()
        for i in 0..<60 { _ = engine.update(packet(i, [makeHand(aperture: i < 20 ? 1.0 : 0.1)]), time: 100 + Double(i) / 240) }
        let f = engine.update(packet(0, [makeHand(aperture: 0.1)]), time: 3.0)      // a restarted sender
        XCTAssertEqual(f.hands.filter { $0.pinch == .ended && $0.cancelled }.count, 1)
        XCTAssertEqual(f.hands.filter { $0.isPinching }.count, 0)
        XCTAssertEqual(engine.cancelAll().count, 0)                                // nothing is held any more
    }

    func testAnObservedReleaseIsNotCancelledAndCarriesTheDragPosition() {
        let engine = InteractionEngine()
        var ended: HandState?
        for i in 0..<120 {
            let a: Float = i < 20 ? 1.0 : (i < 80 ? 0.1 : 1.0)
            let f = engine.update(packet(i, [makeHand(aperture: a)]), time: Double(i) / 240)
            if let e = f.hands.first(where: { $0.pinch == .ended }) { ended = e }
        }
        XCTAssertEqual(ended?.cancelled, false)
        XCTAssertNotNil(ended?.pressPoint)
        XCTAssertNotNil(ended?.dragCursor)
    }

    func testAHandWithUnusableNumbersCannotHoldAPinchOrPoisonThePointer() {
        let engine = InteractionEngine()
        var id = -1
        for i in 0..<60 {
            let f = engine.update(packet(i, [makeHand(aperture: i < 20 ? 1.0 : 0.1)]), time: Double(i) / 240)
            if let h = f.hands.first { id = h.id }
        }
        // the fingertips turn into NaN while the rest of the hand stays put: without a check the aperture is
        // NaN, every comparison is false, and the pinch is held for as long as the palm keeps matching
        var ended = 0, cancelled = 0
        for i in 60..<120 {
            var hand = makeHand(aperture: 0.1)
            hand.landmarks[3 * Landmark.indexTip] = .nan
            hand.landmarks[3 * Landmark.thumbTip + 1] = .nan
            let f = engine.update(packet(i, [hand]), time: Double(i) / 240)
            XCTAssertTrue(f.hands.allSatisfy { $0.pinch == .ended })      // the unusable hand is not reported as a hand
            ended += f.hands.count
            cancelled += f.hands.filter(\.cancelled).count
        }
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(cancelled, 1)
        // good numbers again: a hand with a finite pointer (a new identity, since the old one was let go)
        let f = engine.update(packet(120, [makeHand(aperture: 1.0)]), time: 120.0 / 240)
        XCTAssertEqual(f.hands.count, 1)
        XCTAssertNotEqual(f.hands[0].id, id)
        XCTAssertTrue(f.hands[0].cursor.x.isFinite && f.hands[0].cursor.y.isFinite && f.hands[0].pinchPoint.x.isFinite)
    }

    /// The press history is trimmed only when an open sample is added. A hand that goes unseen and comes
    /// back already closed (same identity: the hold is set long here) presses on its first packet, with
    /// only pre-gap samples in the history. The click must land where the hand is, not where it was.
    func testThePressPointIsNotTakenFromBeforeAGap() {
        var cfg = InteractionEngine.Config(); cfg.cursorFilter = .oneEuro; cfg.cursorMinCutoff = 1000; cfg.maxMissedSeconds = 5
        let engine = InteractionEngine(config: cfg)
        var id = -1
        for i in 0..<60 {
            let f = engine.update(packet(i, [makeHand(aperture: 1.0, centre: SIMD2(0.40, 0.5))]), time: Double(i) / 240)
            id = f.hands[0].id
        }
        // the hand has to be seen steady again (50 ms) before it can press: its first packets back do not
        var began: HandState?
        for i in 60..<90 where began == nil {
            let f = engine.update(packet(i, [makeHand(aperture: 0.1, centre: SIMD2(0.55, 0.5))]), time: Double(i) / 240 + 2.0)
            XCTAssertEqual(f.hands.count, 1)
            XCTAssertEqual(f.hands[0].id, id)                               // the same hand as before the gap
            if i == 60 { XCTAssertEqual(f.hands[0].pinch, .idle) }
            if f.hands[0].pinch == .began { began = f.hands[0] }
        }
        XCTAssertNotNil(began)
        XCTAssertEqual(began!.pressPoint!.x, began!.cursor.x, accuracy: 1e-6)   // here; before the fix, 0.15 to the left
    }

    func testClickLandsWhereThePointerWasBeforeTheFingersClosed() {
        var cfg = InteractionEngine.Config(); cfg.cursorFilter = .oneEuro; cfg.cursorMinCutoff = 1000      // no smoothing: positions are exact
        let engine = InteractionEngine(config: cfg)
        var press: SIMD2<Double>?, drag: SIMD2<Double>?
        for i in 0..<200 {
            // open and still at x = 0.40; closing over 30 frames while the palm slides to 0.42; then a drag to 0.52
            let closing = min(max(Float(i - 60) / 30, 0), 1)
            let x: Float = 0.40 + 0.02 * closing + (i > 100 ? Float(i - 100) * 0.001 : 0)
            let f = engine.update(packet(i, [makeHand(aperture: 1.0 - 0.9 * closing, centre: SIMD2(x, 0.5))]), time: Double(i) / 240)
            if let h = f.hands.first, h.isPinching { press = h.pressPoint; drag = h.dragCursor }
        }
        // the wrist of the schematic hand is at the centre; the pointer (palm centre) sits a fixed offset from it
        let offset = engine.update(packet(200, [makeHand(aperture: 1.0, centre: SIMD2(0.40, 0.5))]), time: 200.0 / 240).hands[0].rawCursor.x - 0.40
        XCTAssertEqual(press!.x - offset, 0.40, accuracy: 0.004)          // not 0.42: the closing motion is taken out
        XCTAssertEqual(drag!.x - offset, 0.40 + 0.099, accuracy: 0.006)   // the drag itself is kept in full
    }

    func testHandednessIsStableAgainstBriefFlips() {
        // 8% isolated wrong frames plus a 0.3 s wrong run: the longest ordinary run measured on the takes
        var est = HandednessEstimator()
        var flips = 0, last = true
        for i in 0..<2000 {
            let raw: Float = (i % 13 == 0 || (700..<772).contains(i)) ? 0.1 : 0.9
            let r = est.update(raw: raw, dt: 1.0 / 240.0)
            if i > 10, r != last { flips += 1 }
            last = r
        }
        XCTAssertEqual(flips, 0)
        // a real change of hand (identity swap) is followed, within two seconds
        var turned = -1
        for i in 0..<480 where turned < 0 { if !est.update(raw: 0.1, dt: 1.0 / 240.0) { turned = i } }
        XCTAssertGreaterThan(turned, 120)
        XCTAssertLessThan(turned, 480)
        // the same evidence at half the frame rate gives the same answer at the same time
        var a = HandednessEstimator(), b = HandednessEstimator()
        for i in 0..<240 { a.update(raw: i < 200 ? 0.9 : 0.1, dt: 1.0 / 240.0) }
        for i in 0..<120 { b.update(raw: i < 100 ? 0.9 : 0.1, dt: 1.0 / 120.0) }
        XCTAssertEqual(a.isRight, b.isRight)
    }

    func testOneEuroFilterSmoothsNoiseAndFollowsMotion() {
        var f = OneEuroFilter(minCutoff: 1.2, beta: 0.015)
        var rng = SystemRandomNumberGenerator()
        var outVar = 0.0, inVar = 0.0
        for i in 0..<2000 {
            let noise = (Double(rng.next() % 2001) / 1000.0 - 1.0) * 0.002
            let y = f.filter(0.5 + noise, at: Double(i) / 240)
            if i > 200 { outVar += (y - 0.5) * (y - 0.5); inVar += noise * noise }
        }
        XCTAssertLessThan(outVar, inVar * 0.15)
        var g = OneEuroFilter(minCutoff: 1.2, beta: 0.015)
        var y = 0.0
        for i in 0..<240 { y = g.filter(Double(i) / 240, at: Double(i) / 240) }     // a ramp of one unit per second
        XCTAssertEqual(y, 239.0 / 240.0, accuracy: 0.12)
    }
}

/// Cases from review 04: what the engine does with a stream that repeats, arrives late or loses a hand for a packet.
final class StreamOrderTests: XCTestCase {
    func testARepeatedOrLatePacketChangesNothingAndDeliversNoEdgeTwice() {
        let engine = InteractionEngine()
        var began = 0, ended = 0
        func feed(_ i: Int, _ aperture: Float) -> InteractionFrame {
            let f = engine.update(packet(i, [makeHand(aperture: aperture)]), time: Double(i) / 240)
            began += f.hands.filter { $0.pinch == .began }.count
            ended += f.hands.filter { $0.pinch == .ended }.count
            return f
        }
        for i in 0..<40 { _ = feed(i, 1.0) }
        var i = 40
        while began == 0, i < 80 { _ = feed(i, 0.1); i += 1 }
        XCTAssertEqual(began, 1)
        // the packet that carried the press, again: the hand is there, held, and the press is not reported twice
        XCTAssertEqual(feed(i - 1, 0.1).hands.map(\.pinch), [.held])
        XCTAssertEqual(began, 1)
        // a packet from 50 ms ago arriving now, with the fingers open: late, not a restart; nothing ends
        XCTAssertEqual(feed(i - 12, 1.0).hands.map(\.pinch), [.held])
        XCTAssertEqual(ended, 0)
        // the stream goes on as if neither had come
        XCTAssertEqual(feed(i, 0.1).hands.map(\.pinch), [.held])
        // a clock that starts again far back is a new stream: what was held ends, cancelled
        let restart = engine.update(packet(0, [makeHand(aperture: 1.0)]), time: Double(i) / 240 - 5)
        XCTAssertEqual(restart.hands.filter { $0.pinch == .ended && $0.cancelled }.count, 1)
    }

    func testTwoHandsMovingTogetherKeepTheirIdentitiesAcrossMissingPackets() {
        // two hands 1.2 hand sizes apart move right at 2300 px/s; eight packets are lost. When they are seen
        // again the left one is nearer to where the right one was last seen than to where it was itself:
        // matched to the nearest old place it would take the other's identity. Matched to where each was
        // heading, and both together, it does not, in whichever order they come.
        for swapped in [false, true] {
            let engine = InteractionEngine()
            func hands(_ i: Int) -> [HandState] {
                let x = 0.30 + 0.005 * Float(i)
                let pair = [makeHand(aperture: 1.0, centre: SIMD2(x, 0.5), palmPx: 100), makeHand(aperture: 1.0, centre: SIMD2(x + 0.06, 0.5), palmPx: 100)]
                return engine.update(packet(i, swapped ? pair.reversed() : pair), time: Double(i) / 240).hands.sorted { $0.rawCursor.x < $1.rawCursor.x }
            }
            var before: [HandState] = []
            for i in 0...20 { before = hands(i) }
            XCTAssertEqual(before.count, 2)
            let after = hands(29)
            XCTAssertEqual(after.map(\.id), before.map(\.id), "swapped \(swapped)")
        }
    }

    func testAFalseHandBesideAPinchingOneDoesNotTakeItsIdentity() {
        // take demo3d-a, 237.7 s: during a throw a small false hand (palm 127 px beside one of 330) appeared for
        // one packet, and again 37 ms later. Costing a new identity more than any pair of matches gave the
        // real hand's identity to the false one, and the throw was cut in two.
        let engine = InteractionEngine()
        var real = makeHand(aperture: 1.0, centre: SIMD2(0.40, 0.5), palmPx: 330)
        var ids = Set<Int>(), ended = 0
        func feed(_ i: Int, _ hands: [WireHand]) {
            let f = engine.update(packet(i, hands), time: Double(i) / 240)
            ended += f.hands.filter { $0.pinch == .ended }.count
            for h in f.hands where h.isPinching { ids.insert(h.id) }
        }
        for i in 0..<40 { feed(i, [real]) }
        real = makeHand(aperture: 0.1, centre: SIMD2(0.40, 0.5), palmPx: 330)
        // the second time it is drawn elsewhere: out of reach of its own first identity, in reach of the real one
        let ghost = makeHand(aperture: 2.0, centre: SIMD2(0.50, 0.42), palmPx: 127), again = makeHand(aperture: 2.0, centre: SIMD2(0.30, 0.58), palmPx: 127)
        for i in 40..<120 { feed(i, i == 70 ? [ghost, real] : (i == 79 ? [real, again] : [real])) }
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(ended, 0)
    }

    func testWhenNobodyCanSayWhichHandIsWhichWhatTheyHeldIsCancelled() {
        // two pinching hands, lost for five packets, seen again exactly between where they were: either could
        // be either. The pinches end cancelled instead of one hand taking what the other held.
        let engine = InteractionEngine()
        var f = engine.update(packet(0, []), time: 0)
        for i in 1...60 {
            let ap: Float = i < 30 ? 1.0 : 0.1
            f = engine.update(packet(i, [makeHand(aperture: ap, centre: SIMD2(0.40, 0.5), palmPx: 100), makeHand(aperture: ap, centre: SIMD2(0.50, 0.5), palmPx: 100)]),
                              time: Double(i) / 240)
        }
        XCTAssertEqual(f.hands.filter(\.isPinching).count, 2)
        let old = Set(f.hands.map(\.id))
        f = engine.update(packet(66, [makeHand(aperture: 0.1, centre: SIMD2(0.45, 0.45), palmPx: 100), makeHand(aperture: 0.1, centre: SIMD2(0.45, 0.55), palmPx: 100)]),
                          time: 66.0 / 240)
        XCTAssertEqual(f.hands.filter { $0.pinch == .ended && $0.cancelled }.count, 2)
        let now = f.hands.filter { $0.pinch != .ended }
        XCTAssertEqual(now.count, 2)
        XCTAssertTrue(old.isDisjoint(with: now.map(\.id)))
        XCTAssertFalse(now.contains { $0.isPinching })
    }

    func testOfTwoHandsTheNearerOneContinuesTheOnlyKnownIdentity() {
        // one hand known; a second appears beside it. Whichever slot it comes in, the known hand keeps its identity.
        for knownFirst in [true, false] {
            let engine = InteractionEngine()
            let id = engine.update(packet(0, [makeHand(aperture: 1.0, centre: SIMD2(0.40, 0.5), palmPx: 100)]), time: 0).hands[0].id
            let known = makeHand(aperture: 1.0, centre: SIMD2(0.41, 0.5), palmPx: 100), other = makeHand(aperture: 1.0, centre: SIMD2(0.45, 0.5), palmPx: 100)
            let f = engine.update(packet(1, knownFirst ? [known, other] : [other, known]), time: 1.0 / 240)
            let hands = f.hands.sorted { $0.rawCursor.x < $1.rawCursor.x }
            XCTAssertEqual(hands.count, 2)
            XCTAssertEqual(hands[0].id, id, "known hand in slot \(knownFirst ? 0 : 1)")
            XCTAssertNotEqual(hands[1].id, id)
        }
    }

    func testIdentitiesStayUnderTheLimitAndAreNeverSharedByTwoHands() {
        var cfg = InteractionEngine.Config(); cfg.idLimit = 4; cfg.maxMissedSeconds = 2.0 / 240
        let engine = InteractionEngine(config: cfg)
        var t = 0
        var seen = Set<Int>()
        for _ in 0..<10 {
            // one hand stays for the whole test; another comes and goes
            for k in 0..<6 {
                var hands = [makeHand(aperture: 1.0, centre: SIMD2(0.25, 0.5), palmPx: 100)]
                if k < 3 { hands.append(makeHand(aperture: 1.0, centre: SIMD2(0.75, 0.5), palmPx: 100)) }
                let f = engine.update(packet(t, hands), time: Double(t) / 240); t += 1
                XCTAssertEqual(Set(f.hands.map(\.id)).count, f.hands.count)
                for h in f.hands { XCTAssertLessThan(h.id, 4); seen.insert(h.id) }
            }
        }
        XCTAssertEqual(seen.count, 4)       // given out in turn, and they come round again without colliding
    }

    func testChangingThePinchRuleEndsWhatWasHeld() {
        let engine = InteractionEngine()
        var f = engine.update(packet(0, [makeHand(aperture: 1.0)]), time: 0)
        for i in 1...80 { f = engine.update(packet(i, [makeHand(aperture: i < 40 ? 1.0 : 0.1)]), time: Double(i) / 240) }
        XCTAssertTrue(f.hands[0].isPinching)
        engine.config.pinchRule = .v1
        f = engine.update(packet(81, [makeHand(aperture: 0.1)]), time: 81.0 / 240)
        XCTAssertEqual(f.hands.filter { $0.pinch == .ended && $0.cancelled }.count, 1)
        // under the new rule it is a new hand, not yet seen open: it does not pinch
        XCTAssertFalse(f.hands.contains { $0.isPinching })
    }

    func testAPinchIsProvisionalAtFirstAndAnEndedHandIsNotReadAhead() {
        let engine = InteractionEngine()
        var provisional: [Int] = []
        var release: HandState?
        for i in 0..<200 {
            let a: Float = i < 40 ? 1.0 : (i < 120 ? 0.1 : 0.6)
            let centre = SIMD2<Float>(0.3 + 0.002 * Float(i), 0.5)      // moving, so reading ahead would move it
            for h in engine.update(packet(i, [makeHand(aperture: a, centre: centre)]), time: Double(i) / 240).hands {
                if h.pinchIsProvisional { provisional.append(i) }
                if h.pinch == .ended { release = h }
            }
        }
        XCTAssertEqual(provisional.first, 40)
        XCTAssertTrue((75...77).contains(provisional.last ?? 0), "\(provisional.last ?? 0)")      // 150 ms
        let e = release!
        XCTAssertFalse(e.pinchIsProvisional)
        XCTAssertEqual(e.advanced(by: 0.05).cursor, e.cursor)              // an event stays where it happened
        var held = e; held.pinch = .held
        XCTAssertGreaterThan(held.advanced(by: 0.05).cursor.x, held.cursor.x)
    }

    func testAHandMissingFromAPacketIsStillHeldAndReportedAsUnseen() {
        let engine = InteractionEngine()
        for i in 0..<60 { _ = engine.update(packet(i, [makeHand(aperture: i < 40 ? 1.0 : 0.1)]), time: Double(i) / 240) }
        let gone = engine.update(packet(60, []), time: 60.0 / 240)
        XCTAssertTrue(gone.hands.isEmpty)
        XCTAssertEqual(gone.unseen.count, 1)
        XCTAssertTrue(gone.unseen[0].isPinching)
        XCTAssertEqual(gone.unseen[0].pinch, .held)
        let back = engine.update(packet(61, [makeHand(aperture: 0.1)]), time: 61.0 / 240)
        XCTAssertEqual(back.hands.map(\.pinch), [.held])                   // the same pinch: no release, no new press
        XCTAssertEqual(back.hands[0].id, gone.unseen[0].id)
        XCTAssertTrue(back.unseen.isEmpty)
    }

    func testTheReadAheadShrinksAsSoonAsTheHandSlowsDown() {
        // A hand moving right at 0.6 image widths per second brakes to a stop in 100 ms. The filter's velocity
        // follows a few frames late; read ahead with it, the pointer is drawn past the place the hand comes to
        // rest at. Scaled by what the last four frames really moved, it is drawn past it by less.
        func position(_ i: Int) -> Float {
            let k = Float(min(max(i - 120, 0), 24))
            return 0.2 + 0.0025 * (Float(min(i, 120)) + k - k * k / 48)
        }
        func overshoot(span: Double) -> Double {
            var cfg = InteractionEngine.Config(); cfg.leadSlowdownSpan = span
            let engine = InteractionEngine(config: cfg)
            var worst = 0.0, rest = 0.0
            for i in 0..<240 {
                let h = engine.update(packet(i, [makeHand(aperture: 1.0, centre: SIMD2(position(i), 0.5))]), time: Double(i) / 240).hands[0]
                if i == 239 { rest = h.cursor.x }
                if i >= 120 { worst = max(worst, h.advanced(by: 0.025).cursor.x) }
            }
            return worst - rest
        }
        let plain = overshoot(span: 0), scaled = overshoot(span: 4.0 / 240)
        XCTAssertGreaterThan(plain, 0.004)                 // 15 px of a 1920 px image
        XCTAssertLessThan(scaled, 0.8 * plain)             // 10 px
        // and while the hand keeps its speed, the read-ahead is whole
        let engine = InteractionEngine()
        var h = engine.update(packet(0, [makeHand(aperture: 1.0, centre: SIMD2(0.2, 0.5))]), time: 0).hands[0]
        for i in 1..<120 { h = engine.update(packet(i, [makeHand(aperture: 1.0, centre: SIMD2(position(i), 0.5))]), time: Double(i) / 240).hands[0] }
        XCTAssertGreaterThan(h.leadConfidence, 0.95)
        XCTAssertEqual(h.advanced(by: 0.025).cursor.x - h.cursor.x, 0.6 * 0.025, accuracy: 0.002)
    }

    func testARepeatedSampleKeepsThePrecisionOffsetAndZeroNoiseIsNotNaN() {
        var g = PrecisionGain(stillSpeed: 0.03, movingSpeed: 0.12, recover: 0.2)
        let zero = SIMD2<Double>(0, 0)
        _ = g.update(position: SIMD2(0.5, 0.5), velocity: zero, dt: 1.0 / 240)
        var held = zero
        for k in 1...10 { held = g.update(position: SIMD2(0.5 + 0.001 * Double(k), 0.5), velocity: zero, dt: 1.0 / 240) }
        XCTAssertEqual(held.x, 0.5, accuracy: 1e-9)                        // a still hand: the pointer is held back
        XCTAssertEqual(g.update(position: SIMD2(0.51, 0.5), velocity: zero, dt: 0), held)      // before: jumped to 0.51
        var k = PointerFilter(acceleration: 1.4, noise: 0)
        for i in 0..<20 {
            let p = k.update(SIMD2(0.5, 0.5), at: Double(i) / 240)
            XCTAssertTrue(p.x.isFinite && p.y.isFinite)
        }
        _ = k.update(SIMD2(.nan, 0.5), at: 1)
        XCTAssertTrue(k.position.x.isFinite)
    }

    // --- Review 05 ---

    func testEveryPinchHasItsOwnNumberAndCommitsExactlyOnce() {
        let engine = InteractionEngine()
        var log: [String] = []
        var serials: [Int] = []
        func run(_ from: Int, _ count: Int, _ aperture: Float, fist: Bool = false) {
            for i in from..<(from + count) {
                for h in engine.update(packet(i, [makeHand(aperture: aperture, fist: fist, foldIndex: fist)]), time: Double(i) / 240).hands {
                    if h.pinch == .began { log.append("b\(h.pinchSerial)"); serials.append(h.pinchSerial) }
                    if h.pinchCommitted { log.append("k\(h.pinchSerial)@\(i)") }
                    if h.pinch == .ended { log.append("e\(h.pinchSerial)\(h.cancelledAsFist ? "f" : (h.cancelled ? "x" : ""))") }
                    if h.pinch == .held { XCTAssertEqual(h.pinchSerial, serials.last) }
                    if !h.isPinching, h.pinch != .ended { XCTAssertEqual(h.pinchSerial, 0) }
                }
            }
        }
        run(0, 40, 1.0)
        run(40, 80, 0.1)            // held 333 ms: commits when it has been watched for 150 ms
        run(120, 40, 1.0)
        run(160, 12, 0.1)           // a quick click (50 ms): commits on the state that ends it
        run(172, 40, 1.0)
        run(212, 8, 0.1)            // a fist closing through the thresholds: never commits
        run(220, 24, 0.1, fist: true)
        run(244, 40, 1.0)
        XCTAssertEqual(serials.count, 3)
        XCTAssertEqual(Set(serials).count, 3)
        let a = serials[0], b = serials[1], c = serials[2]
        XCTAssertEqual(log.count, 8, "\(log)")
        XCTAssertEqual(log[0], "b\(a)")
        XCTAssertTrue(log[1].hasPrefix("k\(a)@"))
        let at = Int(log[1].split(separator: "@")[1])!
        XCTAssertTrue((76...78).contains(at), "\(at)")             // 150 ms after frame 40
        XCTAssertEqual(Array(log[2...]), ["e\(a)", "b\(b)", "k\(b)@\(Int(log[4].split(separator: "@")[1])!)", "e\(b)", "b\(c)", "e\(c)f"])
        // the stream starts again: identities and pinch numbers go on counting
        let oldID = engine.update(packet(300, [makeHand(aperture: 1.0)]), time: 300.0 / 240).hands[0].id
        engine.reset()
        var next: HandState?
        for i in 0..<60 {
            for h in engine.update(packet(i, [makeHand(aperture: i < 40 ? 1.0 : 0.1)]), time: Double(i) / 240).hands where h.pinch == .began { next = h }
        }
        XCTAssertNotEqual(next?.id, oldID)
        XCTAssertGreaterThan(next?.pinchSerial ?? 0, c)
    }

    func testACommittedPinchCanStillEndCancelledAndAnUncommittedOneNeverCommits() {
        // watched for 200 ms, then the hand is lost: committed, then a cancelled end without a commit
        var engine = InteractionEngine()
        var commits = 0, ends: [HandState] = []
        for i in 0..<140 {
            let hands = i < 88 ? [makeHand(aperture: i < 40 ? 1.0 : 0.1)] : []
            for h in engine.update(packet(i, hands), time: Double(i) / 240).hands {
                if h.pinchCommitted { commits += 1 }
                if h.pinch == .ended { ends.append(h) }
            }
        }
        XCTAssertEqual(commits, 1)
        XCTAssertEqual(ends.count, 1)
        XCTAssertTrue(ends[0].cancelled); XCTAssertFalse(ends[0].pinchCommitted); XCTAssertNotEqual(ends[0].pinchSerial, 0)
        // watched for 100 ms, then lost: it never commits
        engine = InteractionEngine()
        commits = 0; ends = []
        for i in 0..<140 {
            let hands = i < 64 ? [makeHand(aperture: i < 40 ? 1.0 : 0.1)] : []
            for h in engine.update(packet(i, hands), time: Double(i) / 240).hands {
                if h.pinchCommitted { commits += 1 }
                if h.pinch == .ended { ends.append(h) }
            }
        }
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(ends.map(\.cancelled), [true])
    }

    func testTheEngineSaysWhatItDidWithAPacket() {
        let engine = InteractionEngine()
        _ = engine.update(packet(0, [makeHand(aperture: 1.0)]), time: 1.0)
        XCTAssertEqual(engine.lastDisposition, .accepted)
        _ = engine.update(packet(1, [makeHand(aperture: 1.0)]), time: 1.01)
        XCTAssertEqual(engine.lastDisposition, .accepted)
        _ = engine.update(packet(1, [makeHand(aperture: 1.0)]), time: 1.01)
        XCTAssertEqual(engine.lastDisposition, .repeated)
        _ = engine.update(packet(0, [makeHand(aperture: 1.0)]), time: 1.0)
        XCTAssertEqual(engine.lastDisposition, .late)
        _ = engine.update(packet(2, [makeHand(aperture: 1.0)]), time: .nan)
        XCTAssertEqual(engine.lastDisposition, .repeated)
        _ = engine.update(packet(3, [makeHand(aperture: 1.0)]), time: 1.02)
        XCTAssertEqual(engine.lastDisposition, .accepted)
    }

    func testMoreHandsThanIdentitiesUnderTheLimitStillGetDistinctOnes() {
        // four hands still inside their grace period and a fifth one appears: with the limit at four the
        // search for a free identity used not to end
        var cfg = InteractionEngine.Config(); cfg.idLimit = 4; cfg.maxMissedSeconds = 1
        let engine = InteractionEngine(config: cfg)
        var ids = Set<Int>()
        for k in 0..<5 {
            let centre = SIMD2<Float>(0.1 + 0.2 * Float(k), k % 2 == 0 ? 0.3 : 0.8)
            for h in engine.update(packet(k, [makeHand(aperture: 1.0, centre: centre, palmPx: 60)]), time: Double(k) / 240).hands { ids.insert(h.id) }
        }
        XCTAssertEqual(ids.count, 5)
    }

    /// One hand at 240 per second. `y`: the wrist (0.40 puts the fingertips above the top edge of the image),
    /// `aperture`, `fist`. Returns what was reported as "b@i" (began), "k@i" (committed), "e@i" (ended by
    /// opening), "x@i" (ended cancelled, not a fist), "f@i" (taken back as a fist).
    private func watch(_ count: Int, y: (Int) -> Float, aperture: (Int) -> Float, fist: (Int) -> Bool = { _ in false },
                       each: (Int, HandState) -> Void = { _, _ in }) -> [String] {
        let engine = InteractionEngine()
        var log: [String] = []
        for i in 0..<count {
            let hand = makeHand(aperture: aperture(i), centre: SIMD2(0.5, y(i)), fist: fist(i), foldIndex: fist(i))
            for h in engine.update(packet(i, [hand]), time: Double(i) / 240).hands {
                if h.pinch == .began { log.append("b@\(i)") }
                if h.pinchCommitted { log.append("k@\(i)") }
                if h.pinch == .ended { log.append("\(h.cancelledAsFist ? "f" : (h.cancelled ? "x" : "e"))@\(i)") }
                each(i, h)
            }
        }
        return log
    }

    func testAHeldPinchIsNotDecidedByFingersOutsideTheImage() {
        // pinch in view for 83 ms, then the hand goes up until the fingertips are above the top edge and
        // "opens" there (whatever the tracker draws): nothing ends on those samples, and the watch on the
        // pinch does not advance
        XCTAssertLessThan(makeHand(aperture: 1, centre: SIMD2(0.5, 0.40)).landmarks[3 * Landmark.indexTip + 1], 0)
        var provisionalOutside = true
        // ...back in view after 167 ms, and open: nobody saw it held for 150 ms and nobody saw it open, so it
        // is not a click (review 06, finding 3: it used to commit on the first sample back)
        let open = watch(200, y: { $0 < 60 ? 0.60 : ($0 < 100 ? 0.40 : 0.60) }, aperture: { $0 < 40 ? 1.0 : ($0 < 60 ? 0.1 : 1.0) }) { i, h in
            if (60..<100).contains(i), !h.pinchIsProvisional || !h.isPinching { provisionalOutside = false }
        }
        XCTAssertTrue(provisionalOutside)
        XCTAssertEqual(open.count, 2, "\(open)")
        XCTAssertEqual(open.first, "b@40")
        XCTAssertTrue(open[1].hasPrefix("x@"), "\(open)")
        XCTAssertTrue((100...106).contains(Int(open[1].dropFirst(2))!), "\(open)")
        // ...back in view still pinching: the same pinch goes on, and commits when it has been WATCHED for
        // 150 ms (83 ms before, 67 ms after), then ends by opening like any other
        let held = watch(260, y: { $0 < 60 ? 0.60 : ($0 < 100 ? 0.40 : 0.60) }, aperture: { $0 < 40 ? 1.0 : ($0 < 200 ? 0.1 : 1.0) })
        XCTAssertEqual(held.count, 3, "\(held)")
        XCTAssertTrue(held[1].hasPrefix("k@"), "\(held)")
        XCTAssertTrue((114...120).contains(Int(held[1].dropFirst(2))!), "\(held)")      // 100 + 67 ms
        XCTAssertTrue(held[2].hasPrefix("e@"), "\(held)")
        // ...back in view as a fist: it closed while it was not seen, and is still taken back
        let fist = watch(200, y: { $0 < 60 ? 0.60 : ($0 < 100 ? 0.40 : 0.60) }, aperture: { $0 < 40 ? 1.0 : 0.1 }, fist: { $0 >= 100 })
        XCTAssertEqual(fist, ["b@40", "f@100"])
    }

    func testAPinchNobodySawOpenNeverCommitsAndEndsCancelled() {
        // Review 07, finding 1, on the whole engine: closed and watched for about 140 ms, twelve packets missing
        // (54 ms; the palm is not lost, that takes 100 ms), found open. One pinch number, never committed,
        // ended cancelled and not as a fist: nothing a consumer may click or throw.
        let engine = InteractionEngine()
        var log: [String] = [], serials = Set<Int>()
        var began: Int?
        for i in 0..<140 {
            if let b = began, (b + 34..<b + 46).contains(i) { continue }
            let open = began.map { i >= $0 + 46 } ?? (i < 40)
            let hand = makeHand(aperture: open ? 0.9 : 0.1, centre: SIMD2(0.5, 0.6))
            for h in engine.update(packet(i, [hand]), time: Double(i) / 240).hands {
                if h.pinch == .began { log.append("began"); began = i }
                if h.pinchCommitted { log.append("committed @\(i - (began ?? 0))") }
                if h.pinch == .ended {
                    log.append("\(h.cancelledAsFist ? "fist" : (h.cancelledUnseen ? "unseen" : (h.cancelled ? "lost" : "released")))\(h.releaseVelocity == nil ? "" : " thrown")")
                }
                if h.pinchSerial != 0 { serials.insert(h.pinchSerial) }
            }
        }
        XCTAssertEqual(log, ["began", "unseen"], "\(log)")
        XCTAssertEqual(serials.count, 1)
    }

    func testPacketsWithoutTheHandAreNotTimeThePinchWasWatched() {
        // Review 08, finding 2. From the frame the pinch begins on, every other packet comes without the hand
        // (120 hands a second out of 240 packets): each sighting is 8 ms from the last, well inside the 50 ms
        // that count as watching, but a packet that did not show the hand lies between them. The pinch is held
        // (the fingers keep being seen closed) and is not past being taken back for as long as that goes on:
        // nothing to click. Seen on every packet from frame 300, it commits 150 ms of watching later.
        let engine = InteractionEngine()
        var log: [String] = []
        var began: Int?
        for i in 0..<400 {
            let missing = began != nil && i < 300 && (i - began!) % 2 == 1
            let hands = missing ? [] : [makeHand(aperture: i >= 40 ? 0.1 : 1.0, centre: SIMD2(0.5, 0.6))]
            let frame = engine.update(packet(i, hands), time: Double(i) / 240)
            for h in frame.hands {
                if h.pinch == .began { began = i; log.append("began") }
                if h.pinchCommitted { log.append("committed") ; XCTAssertTrue((330...340).contains(i), "committed on frame \(i)") }
                if h.pinch == .ended { log.append("ended") }
            }
            if let b = began, i > b, i < 300 {
                let all = frame.hands + frame.unseen
                XCTAssertEqual(all.count, 1, "frame \(i)")
                XCTAssertTrue(all.allSatisfy { $0.isPinching && $0.pinchIsProvisional || missing }, "frame \(i)")
            }
        }
        XCTAssertEqual(log, ["began", "committed"], "\(log)")
    }

    func testEmptyPacketsDoNotMakeTwoClosedSamplesFingersSeenTogether() {
        // The other half of the same finding: a pinch not yet committed is found open after a stretch unseen
        // (it will not commit unless the fingers are SEEN together again for 20 ms). One closed sample, five
        // packets without the hand, one more closed sample 25 ms after the first: two sightings with nothing
        // seen between them are not that. The fingers then open: ended as not seen, never committed.
        let engine = InteractionEngine()
        var log: [String] = []
        var began: Int?
        for i in 0..<160 {
            var hands = [makeHand(aperture: i >= 40 ? 0.1 : 1.0, centre: SIMD2(0.5, 0.6))]
            if let b = began {
                let k = i - b
                if (34..<46).contains(k) { continue }                     // no packets at all: 54 ms
                if k == 46 { hands = [makeHand(aperture: 0.9, centre: SIMD2(0.5, 0.6))] }
                if (48...52).contains(k) { hands = [] }
                if k >= 54 { hands = [makeHand(aperture: 0.9, centre: SIMD2(0.5, 0.6))] }
            }
            for h in engine.update(packet(i, hands), time: Double(i) / 240).hands {
                if h.pinch == .began { began = i; log.append("began") }
                if h.pinchCommitted { log.append("committed") }
                if h.pinch == .ended { log.append(h.cancelledUnseen ? "unseen" : (h.cancelled ? "cancelled" : "released")) }
            }
        }
        XCTAssertEqual(log, ["began", "unseen"], "\(log)")
    }

    func testTheBlindDeadlineIsKeptOnPacketsWithoutTheHand() {
        // Review 08, finding 4. A committed pinch; the fingertips leave the image for 290 ms with the palm still
        // followed; then the hand is in no packet at all. The deadline (0.3 s after the pinch was last watched)
        // falls on a packet without the hand: the pinch ends there, as not seen and with nothing to throw. It
        // used to be held until the hand itself was given up 0.1 s later, and to end then as a hand that flew
        // out of view, with a velocity.
        let engine = InteractionEngine()
        var ends: [(frame: Int, unseen: Bool, thrown: Bool)] = []
        var heldUnseenAfter = 0
        for i in 0..<300 {
            let hands: [WireHand] = i >= 190 ? [] : [makeHand(aperture: i >= 40 ? 0.1 : 1.0, centre: SIMD2(0.5, i < 120 ? 0.60 : 0.40))]
            let frame = engine.update(packet(i, hands), time: Double(i) / 240)
            for h in frame.hands where h.pinch == .ended { ends.append((i, h.cancelledUnseen, h.releaseVelocity != nil)) }
            if i > 195, (frame.hands + frame.unseen).contains(where: \.isPinching) { heldUnseenAfter += 1 }
        }
        XCTAssertEqual(ends.count, 1, "\(ends)")
        XCTAssertTrue((191...193).contains(ends.first?.frame ?? 0), "\(ends)")        // 0.3 s after frame 119
        XCTAssertEqual(ends.first?.unseen, true)
        XCTAssertEqual(ends.first?.thrown, false)
        XCTAssertEqual(heldUnseenAfter, 0)
    }

    func testAFistIsAllFingersCurledNotAPinchWithCurledOuterFingers() {
        // Review 08, finding 3: "no outer finger extended" called a pinch made with curled outer fingers a
        // fist, and a consumer that clears on a fist cleared on it.
        let engine = InteractionEngine()
        func state(_ hand: WireHand) -> HandState { engine.update(packet(0, [hand]), time: 0).hands[0] }
        func fresh(_ hand: WireHand) -> HandState { engine.reset(); return state(hand) }
        XCTAssertFalse(fresh(makeHand(aperture: 1.0)).isFist)
        XCTAssertFalse(fresh(makeHand(aperture: 0.1, fist: true)).isFist, "outer fingers curled, index reaching to the thumb: a pinch")
        XCTAssertEqual(fresh(makeHand(aperture: 0.1, fist: true)).extendedOuterFingers, 0)
        XCTAssertTrue(fresh(makeHand(aperture: 0.6, fist: true, foldIndex: true)).isFist)
    }

    func testNothingIsHeldForLongByFingersNobodyCanSee() {
        // a pinch held for 333 ms (committed: a drag on the desktop), then the fingertips leave the image and
        // stay out while the palm goes on being followed: after 0.3 s the pinch ends, cancelled, not a fist
        var after: [Int: Bool] = [:]
        let log = watch(500, y: { $0 < 120 ? 0.60 : ($0 < 300 ? 0.40 : 0.60) }, aperture: { $0 < 40 ? 1.0 : ($0 < 400 ? 0.1 : ($0 < 440 ? 1.0 : 0.1)) }) { i, h in
            after[i] = h.isPinching
        }
        XCTAssertEqual(Array(log.prefix(2)), ["b@40", "k@77"], "\(log)")
        XCTAssertTrue(log.count >= 3 && log[2].hasPrefix("x@"), "\(log)")
        let end = Int(log[2].dropFirst(2))!
        XCTAssertTrue((191...194).contains(end), "\(log)")              // 0.3 s after sample 119, the last one seen
        // back in view and still closed, it does not pinch again by itself: the hand must be seen open first
        XCTAssertFalse((300..<400).contains { after[$0] == true }, "\(log)")
        // seen open (samples 400 to 439), then closed: an ordinary new pinch
        XCTAssertEqual(log.count, 5, "\(log)")
        XCTAssertEqual(log[3], "b@440")
        XCTAssertTrue(log[4].hasPrefix("k@47"), "\(log)")
    }

    func testAHandSeenWhereItsNeighbourWasHeadingIsTheNeighbour() {
        // Review 06, finding 17, in hand sizes (300 px): A was last seen at 0 and heading right at 10 hand
        // sizes per second; B was last seen at -1 and heading right at 8. Both go unseen for 87 ms, and then
        // ONE hand is seen, at 0: where A was last seen, and 0.3 from where B was heading (A would be at
        // +0.9 by now). It is B, and what A held does not pass to it. (The two are at different heights so
        // that they are two hands; the one seen is halfway between, as far up or down from either.)
        func play(_ config: InteractionEngine.Config) -> (a: Int?, b: Int?, seen: [HandState], aWasPinching: Bool) {
            let engine = InteractionEngine(config: config)
            let unit: Float = 300.0 / 1920
            func x(_ handSizes: Float) -> Float { 0.5 + handSizes * unit }
            var a: Int?, b: Int?, aWasPinching = false
            for i in 0..<48 {
                let t = Float(i - 47) / 240
                let ha = makeHand(aperture: i < 8 ? 1.0 : 0.1, centre: SIMD2(x(0 + 10 * t), 0.55))
                let hb = makeHand(aperture: 1.0, centre: SIMD2(x(-1 + 8 * t), 0.95))
                for h in engine.update(packet(i, [ha, hb]), time: Double(i) / 240).hands {
                    if h.rawCursor.y < 0.6 { a = h.id; aWasPinching = h.isPinching } else { b = h.id }
                }
            }
            var seen: [HandState] = []
            for i in 48...68 {
                let hands = i < 68 ? [] : [makeHand(aperture: 0.1, centre: SIMD2(x(0), 0.75))]
                seen = engine.update(packet(i, hands), time: Double(i) / 240).hands
            }
            return (a, b, seen.filter { $0.pinch != .ended }, aWasPinching)
        }
        let now = play(InteractionEngine.Config())
        XCTAssertNotNil(now.a); XCTAssertNotNil(now.b); XCTAssertNotEqual(now.a, now.b)
        XCTAssertTrue(now.aWasPinching)
        XCTAssertEqual(now.seen.map(\.id), [now.b!], "the hand seen is B")
        XCTAssertFalse(now.seen.first?.isPinching ?? true, "A's pinch must not pass to another hand")
        // the rule this replaced (the nearer of the two places at no cost, and no doubt when only one hand
        // is seen) gave it to A, pinch and all
        var before = InteractionEngine.Config(); before.stoppedPenalty = 0; before.ownershipMargin = 0
        let was = play(before)
        XCTAssertEqual(was.seen.map(\.id), [was.a!])
        XCTAssertTrue(was.seen.first?.isPinching ?? false)
    }

    func testOneHandThatCouldBeEitherOfTwoEndsWhatTheyHeld() {
        // A holds a pinch and stands still; B, open, 0.9 hand sizes away, was heading for the same place at 9
        // per second. Both go unseen for 87 ms and one hand is seen, at A's place: A if it stayed, B if it
        // went on (it would be 0.11 away). It is given to neither: A and B stay unseen, and when nothing has
        // settled it by 0.1 s what A held ends cancelled, with no release velocity (nobody saw it fly off),
        // instead of passing on by a guess. The hand seen is then a new identity, neither A nor B, which has
        // to open before it can pinch.
        let engine = InteractionEngine()
        let unit: Float = 300.0 / 1920
        var a: Int?, b: Int?
        var log: [String] = []
        for i in 0..<48 {
            let t = Float(i - 47) / 240
            let ha = makeHand(aperture: i < 8 ? 1.0 : 0.1, centre: SIMD2(0.5, 0.6))
            let hb = makeHand(aperture: 1.0, centre: SIMD2(0.5 + (0.9 - 9 * t) * unit, 0.6))
            for h in engine.update(packet(i, [ha, hb]), time: Double(i) / 240).hands { if h.isPinching { a = h.id } else { b = h.id } }
        }
        XCTAssertNotNil(a); XCTAssertNotNil(b); XCTAssertNotEqual(a, b)
        func name(_ id: Int) -> String { id == a ? "A" : (id == b ? "B" : "new") }
        for i in 48...100 {
            let hands = i < 68 ? [] : [makeHand(aperture: 0.1, centre: SIMD2(0.5, 0.6))]
            let frame = engine.update(packet(i, hands), time: Double(i) / 240)
            for h in frame.hands {
                if h.pinch == .ended {
                    log.append("\(name(h.id)) ended \(h.cancelled ? "cancelled" : "by opening")\(h.releaseVelocity == nil ? "" : " thrown") @\(i)")
                } else if !log.contains("seen as \(name(h.id))") { log.append("seen as \(name(h.id))") }
                if h.pinch != .ended, h.isPinching { log.append("pinching again @\(i)") }
            }
            // while nobody can say, A's pinch is still A's and still held
            if (68..<72).contains(i) { XCTAssertEqual(frame.unseen.filter { $0.isPinching }.map(\.id), [a!], "frame \(i)") }
        }
        XCTAssertEqual(log, ["seen as new", "A ended cancelled @72"], "\(log)")      // on one frame: the new hand, then what ended
    }

    func testOneDoubtfulPacketDoesNotEndWhatTwoHandsHold() {
        // Review 07, finding 9. Two hands 0.8 hand sizes apart, both holding a pinch (a two-hand gesture). On
        // one packet a single hand is reported, halfway between them: either of the two, equally. On the next
        // both are back. Nothing ended, both identities and both pinches are as they were. (This used to end
        // both on the doubtful packet, the hand that was not even reported included, and both then had to be
        // opened before they could pinch again.)
        let engine = InteractionEngine()
        let unit: Float = 300.0 / 1920
        var ids: [Int] = [], serials: [Int] = []
        var ended = 0
        for i in 0..<200 {
            let closed: Float = i < 8 ? 1.0 : 0.1
            let both = [makeHand(aperture: closed, centre: SIMD2(0.5 - 0.4 * unit, 0.6)), makeHand(aperture: closed, centre: SIMD2(0.5 + 0.4 * unit, 0.6))]
            let hands = i == 120 ? [makeHand(aperture: 0.1, centre: SIMD2(0.5, 0.6))] : both
            let frame = engine.update(packet(i, hands), time: Double(i) / 240)
            ended += frame.hands.filter { $0.pinch == .ended }.count
            if i == 119 {
                ids = frame.hands.map(\.id); serials = frame.hands.map(\.pinchSerial)
                XCTAssertEqual(frame.hands.filter(\.isPinching).count, 2)
                XCTAssertNotNil(frame.twoHand)
            }
            if i == 120 {
                XCTAssertTrue(frame.hands.isEmpty, "the doubtful hand is nobody's")
                XCTAssertEqual(frame.unseen.map(\.id).sorted(), ids.sorted())
            }
            if i > 120 {
                XCTAssertEqual(frame.hands.map(\.id), ids, "frame \(i)")
                XCTAssertEqual(frame.hands.map(\.pinchSerial), serials, "frame \(i)")
                XCTAssertTrue(frame.hands.allSatisfy(\.isPinching), "frame \(i)")
            }
        }
        XCTAssertEqual(ended, 0)
    }

    func testWithThreeIdentitiesAHandBetweenTwoOfThemIsNobodys() {
        // Review 08, finding 7, in hand sizes: A at 0 holding a pinch, B at 0.8, C at 3, all three followed
        // (B and C on alternate packets). Then one packet shows a hand at 0.4 and a hand at 3. The second is
        // C. The first is A or B, equally, and only the other way round WITHIN the chosen pair used to be
        // compared (C for it is out of the question), so it took A or B by the order they were listed in,
        // pinch and all. It is given to neither; on the next packet A and B are both there and nothing ended.
        let engine = InteractionEngine()
        let unit: Float = 300.0 / 1920
        func at(_ handSizes: Float, closed: Bool = false) -> WireHand { makeHand(aperture: closed ? 0.1 : 1.0, centre: SIMD2(0.30 + handSizes * unit, 0.6)) }
        var ids: [String: Int] = [:]
        var ended = 0
        func feed(_ i: Int, _ hands: [WireHand]) -> InteractionFrame {
            let f = engine.update(packet(i, hands), time: Double(i) / 240)
            ended += f.hands.filter { $0.pinch == .ended }.count
            return f
        }
        for i in 0..<80 {
            let a = at(0, closed: i >= 20)
            let f = feed(i, i % 2 == 0 ? [a, at(0.8)] : [a, at(3)])
            for h in f.hands {
                let x = (Float(h.rawCursor.x) - 0.30) / unit
                ids[x < 0.4 ? "A" : (x < 2 ? "B" : "C")] = h.id
            }
        }
        XCTAssertEqual(Set(ids.values).count, 3, "\(ids)")
        let doubtful = feed(80, [at(0.4, closed: true), at(3)])
        XCTAssertEqual(doubtful.hands.map(\.id), [ids["C"]!], "only C is said to have been seen")
        XCTAssertEqual(Set(doubtful.unseen.map(\.id)), [ids["A"]!, ids["B"]!])
        XCTAssertEqual(doubtful.unseen.filter(\.isPinching).map(\.id), [ids["A"]!])
        let after = feed(81, [at(0, closed: true), at(0.8)])
        XCTAssertEqual(Set(after.hands.map(\.id)), [ids["A"]!, ids["B"]!])
        XCTAssertEqual(after.hands.filter(\.isPinching).map(\.id), [ids["A"]!])
        XCTAssertEqual(ended, 0)
    }

    func testAHandThatAppearsNextToAHeldOneDoesNotTakeItsPinch() {
        // Review 09, finding 4, in hand sizes: A at 0 holding a pinch, B at 1.4, both followed. Then B is not
        // in the packet and a hand nobody has seen before is, at -1.3, with A where it was. "A is A and the
        // other is new" costs 1.5; "the new hand is A and A is B" costs 2.7 but continues two identities, and
        // the version before this one preferred that: the newcomer took A's pinch and the real A became B.
        // Whichever order the two hands come in.
        for swapped in [false, true] {
            let engine = InteractionEngine()
            let unit: Float = 300.0 / 1920
            func at(_ handSizes: Float, closed: Bool = false) -> WireHand { makeHand(aperture: closed ? 0.1 : 1.0, centre: SIMD2(0.40 + handSizes * unit, 0.6)) }
            func place(_ h: HandState) -> Float { (Float(h.rawCursor.x) - 0.40) / unit }
            var a = -1, b = -1, serial = 0, ended = 0
            for i in 0..<80 {
                let f = engine.update(packet(i, [at(0, closed: i >= 20), at(1.4)]), time: Double(i) / 240)
                for h in f.hands { if place(h) < 0.7 { a = h.id; serial = h.pinchSerial } else { b = h.id } }
            }
            XCTAssertNotEqual(serial, 0)
            for i in 80..<90 {
                let hands = [at(0, closed: true), at(-1.3)]
                let f = engine.update(packet(i, swapped ? hands.reversed() : hands), time: Double(i) / 240)
                ended += f.hands.filter { $0.pinch == .ended }.count
                let holder = f.hands.first { $0.isPinching }
                XCTAssertEqual(holder?.id, a, "swapped \(swapped), packet \(i)")
                XCTAssertEqual(holder?.pinchSerial, serial)
                XCTAssertEqual(holder.map { abs(place($0)) < 0.3 }, true, "the hand holding it is the one at 0")
                let newcomer = f.hands.first { place($0) < -0.7 }
                XCTAssertNotNil(newcomer)
                XCTAssertNotEqual(newcomer?.id, a)
                XCTAssertNotEqual(newcomer?.id, b)
                XCTAssertEqual(newcomer?.isPinching, false)
            }
            XCTAssertEqual(ended, 0)
        }
    }

    func testAHoldPastItsBlindDeadlineEndsUnseenAlsoWhenItsIdentityIsGivenUpOnTheSamePacket() {
        // Review 09, finding 5. As in the test of the deadline on packets without the hand, but the next packet
        // after the palm was last followed (frame 189) comes 0.11 s later, at frame 216: by then the fingers
        // have not been watched for 0.4 s (the deadline is 0.3) AND the identity itself is past the 0.1 s it
        // is kept for. The identity used to be given up first, as a hand that flew out of view, with a
        // velocity a consumer may throw by. The earlier deadline decides: not seen, nothing to throw, once.
        let engine = InteractionEngine()
        var ends: [(frame: Int, unseen: Bool, thrown: Bool)] = []
        for i in Array(0..<190) + Array(216..<240) {
            let hands: [WireHand] = i >= 190 ? [] : [makeHand(aperture: i >= 40 ? 0.1 : 1.0, centre: SIMD2(0.3 + 0.001 * Float(min(i, 119)), i < 120 ? 0.60 : 0.40))]
            let frame = engine.update(packet(i, hands), time: Double(i) / 240)
            for h in frame.hands where h.pinch == .ended { ends.append((i, h.cancelledUnseen, h.releaseVelocity != nil)) }
            if i >= 216 { XCTAssertFalse((frame.hands + frame.unseen).contains(where: \.isPinching)) }
        }
        XCTAssertEqual(ends.count, 1, "\(ends)")
        XCTAssertEqual(ends.first?.frame, 216)
        XCTAssertEqual(ends.first?.unseen, true)
        XCTAssertEqual(ends.first?.thrown, false)
    }

    func testTwoHandsThatCouldEachBeTheOneHoldingEndTheHold() {
        // Review 09, section B: one identity, holding a pinch at 0; then two hands are seen, at -0.4 and at
        // +0.4 (too far apart to be one hand seen twice). Each fits it equally, and "the other one is it" is
        // not a swap of two identities, so nothing compared them: the order of the packet decided who went on
        // holding. Both are in sight and nothing more will tell them apart: the hold ends, cancelled, with
        // nothing to throw, and nobody holds anything. Whichever order they come in.
        for swapped in [false, true] {
            let engine = InteractionEngine()
            let unit: Float = 300.0 / 1920
            func at(_ handSizes: Float, closed: Bool = false) -> WireHand { makeHand(aperture: closed ? 0.1 : 1.0, centre: SIMD2(0.50 + handSizes * unit, 0.6)) }
            var serial = 0
            for i in 0..<80 {
                let f = engine.update(packet(i, [at(0, closed: i >= 20)]), time: Double(i) / 240)
                serial = f.hands.first?.pinchSerial ?? serial
            }
            XCTAssertNotEqual(serial, 0)
            let hands = [at(-0.4, closed: true), at(0.4, closed: true)]
            let f = engine.update(packet(80, swapped ? hands.reversed() : hands), time: 80.0 / 240)
            let ends = f.hands.filter { $0.pinch == .ended }
            XCTAssertEqual(ends.map(\.pinchSerial), [serial], "swapped \(swapped)")
            XCTAssertEqual(ends.first?.cancelled, true)
            XCTAssertNil(ends.first?.releaseVelocity)
            XCTAssertFalse(f.hands.contains { $0.isPinching }, "nobody goes on holding it")
            let after = engine.update(packet(81, swapped ? hands.reversed() : hands), time: 81.0 / 240)
            XCTAssertFalse(after.hands.contains { $0.isPinching || $0.pinchSerial == serial })
        }
    }

    func testAHandThatBrakedIsStillReachedFromWhereItWas() {
        // Review 07, finding 9: moving at 14 hand sizes per second, unseen for 50 ms, found 1.05 hand sizes
        // back from where it was last seen (it turned round). That is over 1.5 from where it was heading and
        // within 1.5 of where it was: the same hand, as before the stopping penalty, which chooses between
        // identities and does not decide whether a hand is known.
        let engine = InteractionEngine()
        let unit: Float = 300.0 / 1920
        var id: Int?
        for i in 0..<48 {
            let t = Float(i - 47) / 240
            id = engine.update(packet(i, [makeHand(aperture: 1.0, centre: SIMD2(0.5 + 14 * t * unit, 0.6))]), time: Double(i) / 240).hands.first?.id
        }
        var seen: [HandState] = []
        for i in 48...60 {
            let hands = i < 60 ? [] : [makeHand(aperture: 1.0, centre: SIMD2(0.5 - 1.05 * unit, 0.6))]
            seen = engine.update(packet(i, hands), time: Double(i) / 240).hands
        }
        XCTAssertEqual(seen.map(\.id), [id!])
    }

    func testAHandThatStoppedWhileItWasNotSeenIsStillTheSameHand() {
        // moving fast to the right, unseen for 80 ms, and found again where it was last seen (it stopped):
        // it used to be farther than the limit from where it was heading, and so a new hand
        let engine = InteractionEngine()
        var id: Int?
        for i in 0..<40 {
            let f = engine.update(packet(i, [makeHand(aperture: 1.0, centre: SIMD2(0.2 + 0.012 * Float(i), 0.5))]), time: Double(i) / 240)
            id = f.hands.first?.id
        }
        for i in 40..<59 { _ = engine.update(packet(i, []), time: Double(i) / 240) }
        let back = engine.update(packet(59, [makeHand(aperture: 1.0, centre: SIMD2(0.2 + 0.012 * 39, 0.5))]), time: 59.0 / 240)
        XCTAssertEqual(back.hands.map(\.id), [id!])
    }

    // MARK: review 10

    /// Hands placed in hand sizes (the schematic hand's own palm size, which is what the engine measures in),
    /// from a place in the image where the fingertips of all of them are in view. `p.x` is along the image's
    /// width, `p.y` down it.
    private static let palmPx = HandGeometry(makeHand(aperture: 1.0), imageWidth: 1920, imageHeight: 1080).palmSize
    private func placed(_ p: SIMD2<Float>, closed: Bool = false) -> WireHand {
        makeHand(aperture: closed ? 0.1 : 1.0, centre: SIMD2(0.5 + p.x * Self.palmPx / 1920, 0.55 + p.y * Self.palmPx / 1080))
    }
    private func place(_ h: HandState) -> SIMD2<Float> {
        let zero = HandGeometry(placed(SIMD2(0, 0)), imageWidth: 1920, imageHeight: 1080).palmCentre
        return (SIMD2(Float(h.rawCursor.x) * 1920, Float(h.rawCursor.y) * 1080) - zero) / Self.palmPx
    }
    private func isAt(_ h: HandState, _ p: SIMD2<Float>) -> Bool { let d = place(h) - p; return (d * d).sum().squareRoot() < 0.05 }

    /// Three identities that stand still, kept alive two at a time (a packet holds two hands); `holding` are
    /// the two that pinch. Returns the engine after packet 89, the identities and the pinch numbers.
    private func threeStanding(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, holding: Set<String>)
        -> (engine: InteractionEngine, ids: [String: Int], serials: [String: Int]) {
        let engine = InteractionEngine()
        let at = ["A": a, "B": b, "C": c]
        let first = holding.sorted()                       // the two that pinch are seen together first, so that they can
        let third = ["A", "B", "C"].first { !holding.contains($0) }!
        var ids: [String: Int] = [:], serials: [String: Int] = [:]
        for i in 0..<90 {
            // the third one first appears next to C or A, whichever is nearer to it, so that it is nobody else
            let names: [String] = i < 60 ? first : [[first[1], third], [third, first[0]], first][i % 3]
            let f = engine.update(packet(i, names.map { placed(at[$0]!, closed: holding.contains($0) && i >= 20) }), time: Double(i) / 240)
            XCTAssertFalse(f.hands.contains { $0.pinch == .ended }, "packet \(i)")
            for h in f.hands {
                let name = names.first { isAt(h, at[$0]!) }!
                if let known = ids[name] { XCTAssertEqual(h.id, known, "packet \(i)") }
                ids[name] = h.id
                if h.isPinching { serials[name] = h.pinchSerial }
            }
        }
        XCTAssertEqual(Set(ids.values).count, 3, "\(ids)")
        XCTAssertEqual(Set(serials.keys), holding)
        return (engine, ids, serials)
    }

    func testEndingOneDoubtfulHoldDoesNotLetTheOtherHandKeepAnother() {
        // Review 10, finding 5, in hand sizes, turned a quarter so that it fits the image: A at (1.3, 1.1),
        // B at (-1.2, 1.2), C at (1.1, 0.5), all three standing still and followed; B and C each hold a pinch.
        // Then two hands are seen, X at (0, 0) and Y at (0, 0.8). "X is C and Y is B" costs 2.473; "X is C and
        // Y is A" 2.542; "X is new and Y is C" 2.640: all within the margin of 0.2. Y could be C, so C's hold
        // ended, and that used to be all: Y went on holding B's pinch though Y could as well be C or A. Both
        // hands are in sight and either could be the one holding either pinch: both end, cancelled, with
        // nothing to throw, and nobody goes on holding. Whichever order the two hands come in.
        for swapped in [false, true] {
            let (engine, ids, serials) = threeStanding(SIMD2(1.3, 1.1), SIMD2(-1.2, 1.2), SIMD2(1.1, 0.5), holding: ["B", "C"])
            let hands = [placed(SIMD2(0, 0), closed: true), placed(SIMD2(0, 0.8), closed: true)]
            for i in 90..<130 {
                let f = engine.update(packet(i, swapped ? hands.reversed() : hands), time: Double(i) / 240)
                let ends = f.hands.filter { $0.pinch == .ended }
                if i == 90 {
                    XCTAssertEqual(Set(ends.map(\.pinchSerial)), [serials["B"]!, serials["C"]!], "swapped \(swapped)")
                    XCTAssertTrue(ends.allSatisfy { $0.cancelled && $0.releaseVelocity == nil })
                    XCTAssertEqual(f.unseen.map(\.id), [ids["A"]!])
                } else {
                    XCTAssertTrue(ends.isEmpty, "swapped \(swapped), packet \(i)")
                }
                let seen = f.hands.filter { $0.pinch != .ended }
                XCTAssertEqual(seen.count, 2, "swapped \(swapped), packet \(i)")
                XCTAssertFalse(seen.contains { $0.isPinching || $0.pinchSerial != 0 }, "swapped \(swapped), packet \(i)")
                XCTAssertTrue(Set(seen.map(\.id)).isDisjoint(with: [ids["B"]!, ids["C"]!]), "swapped \(swapped), packet \(i)")
            }
        }
    }

    func testAHandThatCouldBeAnIdentityOutOfSightIsNobodysAlsoWhenTheOtherHandsHoldEnds() {
        // The same places, but A and C hold and B does not. Y is said to be B, which holds nothing; it could
        // as well be A (2.542 against 2.473), which is out of sight and holds a pinch. C's hold ends as
        // before (Y could be C). And Y is given to nobody, as it would be had C not been there: A stays
        // unseen and holding, and when nothing has settled it within 0.1 s A's pinch ends cancelled, with
        // nothing to throw, without ever having been on Y. (Ending C's hold used to skip this: Y became B at
        // once, and A, never doubted, ended as a hand that flew out of view.)
        for swapped in [false, true] {
            let (engine, ids, serials) = threeStanding(SIMD2(1.3, 1.1), SIMD2(-1.2, 1.2), SIMD2(1.1, 0.5), holding: ["A", "C"])
            let hands = [placed(SIMD2(0, 0), closed: true), placed(SIMD2(0, 0.8), closed: true)]
            var aEnds: [HandState] = []
            for i in 90..<130 {
                let f = engine.update(packet(i, swapped ? hands.reversed() : hands), time: Double(i) / 240)
                let ends = f.hands.filter { $0.pinch == .ended }
                let seen = f.hands.filter { $0.pinch != .ended }
                aEnds += ends.filter { $0.pinchSerial == serials["A"]! }
                XCTAssertFalse(seen.contains { $0.isPinching || $0.pinchSerial != 0 }, "swapped \(swapped), packet \(i)")
                if i == 90 {
                    XCTAssertEqual(ends.map(\.pinchSerial), [serials["C"]!], "swapped \(swapped)")
                    XCTAssertEqual(seen.count, 1, "Y is given to nobody")
                    XCTAssertTrue(seen.allSatisfy { isAt($0, SIMD2(0, 0)) && !ids.values.contains($0.id) })
                    XCTAssertEqual(f.unseen.filter(\.isPinching).map(\.pinchSerial), [serials["A"]!])
                    XCTAssertEqual(Set(f.unseen.map(\.id)), [ids["A"]!, ids["B"]!])
                }
                if i == 129 { XCTAssertEqual(seen.count, 2); XCTAssertTrue(Set(seen.map(\.id)).isDisjoint(with: Set(ids.values))) }
            }
            XCTAssertEqual(aEnds.count, 1, "swapped \(swapped)")
            XCTAssertEqual(aEnds.first?.cancelled, true)
            XCTAssertNil(aEnds.first?.releaseVelocity)
        }
    }

    /// Two hands that stand for 30 packets, move for 30 (from `from` to `to`, hand sizes), are in no packet
    /// for 19, and then `seen` are. `closed`: which of the two holds a pinch from packet 10 on. `flipped`: the
    /// order the two come in while they are followed (which of them the engine lists first).
    private func twoThatLeft(from: [SIMD2<Float>], to: [SIMD2<Float>], closed: [Bool], flipped: Bool, seen: [WireHand])
        -> (frame: InteractionFrame, ids: [Int], serials: [Int]) {
        let engine = InteractionEngine()
        var ids = [-1, -1], serials = [0, 0]
        for i in 0...60 {
            let u = Float(max(i - 30, 0)) / 30
            let at = [from[0] + (to[0] - from[0]) * u, from[1] + (to[1] - from[1]) * u]
            let hands = [placed(at[0], closed: closed[0] && i >= 10), placed(at[1], closed: closed[1] && i >= 10)]
            for h in engine.update(packet(i, flipped ? hands.reversed() : hands), time: Double(i) / 240).hands {
                XCTAssertNotEqual(h.pinch, .ended)
                let k = isAt(h, at[0]) ? 0 : 1
                ids[k] = h.id; serials[k] = h.pinchSerial
            }
        }
        for i in 61..<80 { XCTAssertFalse(engine.update(packet(i, []), time: Double(i) / 240).hands.contains { $0.pinch == .ended }) }
        return (engine.update(packet(80, seen), time: 80.0 / 240), ids, serials)
    }

    func testOfTwoIdentitiesPastTheCeilingTheNearerOneIsTakenWhicheverIsListedFirst() {
        // Review 10, finding 6, in hand sizes. One hand is seen at 0. T1 was last seen 1.41 away, going away
        // (it would be 2.0 away by now), and holds a pinch; T2 was last seen 1.05 away on the other side, going
        // away too (1.6 by now). Either could have turned back; they cost 1.91 and 1.55, and under the ceiling
        // of 1.5 that was the same number: the one listed first won. When that was T1, T2 was then "almost as
        // good" by a NEGATIVE difference and the hand was given to nobody; when it was T2, T1 was 0.36 worse
        // and the hand was T2. It is T2, the nearer by 0.36, in either order; T1 stays unseen with its pinch.
        for flipped in [false, true] {
            let r = twoThatLeft(from: [SIMD2(0.525, 0), SIMD2(-0.225, 0)], to: [SIMD2(1.41, 0), SIMD2(-1.05, 0)],
                                closed: [true, false], flipped: flipped, seen: [placed(SIMD2(0, 0))])
            XCTAssertNotEqual(r.serials[0], 0)
            XCTAssertEqual(r.frame.hands.map(\.id), [r.ids[1]], "flipped \(flipped): the hand seen is T2")
            XCTAssertEqual(r.frame.hands.map(\.pinch), [.idle])
            XCTAssertEqual(r.frame.unseen.filter(\.isPinching).map(\.pinchSerial), [r.serials[0]])
        }
    }

    func testTwoHandsAreNotExchangedUnlessTheExchangeItselfFits() {
        // Review 10, finding 6, in hand sizes: A at (1.36, 0) and B at (1.36, 0.6), both going away along x
        // (they would be at 1.61 by now); then hands are seen at (0, 0) and (0, 0.6). "A and B, each straight
        // back" costs 3.22. The exchange, A's hand being B and B's being A, costs 3.44: outside the margin.
        // But "the first hand is B and the second is new" costs 3.218, and so does "the first is new and the
        // second is A": each opposite identity fitted in some OTHER assignment, and that was taken for the
        // exchange, which ended both identities. Nobody holds anything here and the exchange does not fit:
        // both hands go on as themselves, whichever order they are listed and seen in.
        for flipped in [false, true] {
            for swapped in [false, true] {
                let seen = [placed(SIMD2(0, 0)), placed(SIMD2(0, 0.6))]
                let r = twoThatLeft(from: [SIMD2(0.985, 0), SIMD2(0.985, 0.6)], to: [SIMD2(1.36, 0), SIMD2(1.36, 0.6)],
                                    closed: [false, false], flipped: flipped, seen: swapped ? seen.reversed() : seen)
                let hands = r.frame.hands
                XCTAssertEqual(hands.count, 2)
                XCTAssertEqual(hands.first { isAt($0, SIMD2(0, 0)) }?.id, r.ids[0], "flipped \(flipped), swapped \(swapped)")
                XCTAssertEqual(hands.first { isAt($0, SIMD2(0, 0.6)) }?.id, r.ids[1], "flipped \(flipped), swapped \(swapped)")
            }
        }
    }

    func testTheDeadlineThatPassedFirstSaysHowAHoldEndsHoweverLateThePacketThatFindsIt() {
        // Review 10, finding 10. A moving hand, pinching, fingers in view to the last packet it is on (119).
        // Its identity is given up 0.1 s later; its fingers would count as unwatched 0.3 s later. A packet
        // 0.11 s later finds the first deadline passed: a hand that left, with the velocity it left with. A
        // packet 0.31 s later finds both passed, and used to call it an ending nobody saw, with nothing to
        // throw. The same history ends the same way: the identity's deadline came first.
        for late in [27, 75] {
            let engine = InteractionEngine()
            var ends: [HandState] = []
            for i in Array(0..<120) + [119 + late, 120 + late] {
                let hands: [WireHand] = i >= 120 ? [] : [makeHand(aperture: i >= 40 ? 0.1 : 1.0, centre: SIMD2(0.3 + 0.001 * Float(i), 0.60))]
                ends += engine.update(packet(i, hands), time: Double(i) / 240).hands.filter { $0.pinch == .ended }
            }
            XCTAssertEqual(ends.count, 1, "late \(late)")
            XCTAssertEqual(ends.first?.cancelled, true)
            XCTAssertEqual(ends.first?.cancelledUnseen, false, "late \(late)")
            XCTAssertNotNil(ends.first?.releaseVelocity, "late \(late)")
        }
    }

    func testASilentSourceEndsAHoldTheWayAPacketThatLateWouldHave() {
        // Review 10, finding 10: the consumer's own timeout (no packet at all for 0.5 s) ended every hold as a
        // hand that left, with a velocity. The two histories of the tests above, ended by silence instead of
        // by a packet: fingers in view to the last, a hand that left; fingers out of view for 0.29 s with the
        // palm followed, an ending nobody saw.
        for tipsLeft in [false, true] {
            let engine = InteractionEngine()
            for i in 0..<190 {
                let hand = makeHand(aperture: i >= 40 ? 0.1 : 1.0, centre: SIMD2(0.3 + 0.001 * Float(min(i, 119)), i < 120 || !tipsLeft ? 0.60 : 0.40))
                _ = engine.update(packet(i, i >= 120 && !tipsLeft ? [] : [hand]), time: Double(i) / 240)
                if !tipsLeft, i == 119 { break }
            }
            let ends = engine.cancelAll(after: 0.5)
            XCTAssertEqual(ends.count, 1, "tipsLeft \(tipsLeft)")
            XCTAssertEqual(ends.first?.cancelled, true)
            XCTAssertEqual(ends.first?.cancelledUnseen, tipsLeft, "tipsLeft \(tipsLeft)")
            XCTAssertEqual(ends.first?.releaseVelocity != nil, !tipsLeft, "tipsLeft \(tipsLeft)")
            XCTAssertEqual(engine.cancelAll().count, 0)
        }
    }

    func testAHandWhosePinchEndedOnItsLastPacketIsStillAHandTheEngineFollows() {
        // Review 10, finding 4. A hand lets go on packet k and is missing from packet k+1. The engine still
        // follows it (it comes back as itself), but it was left out of `unseen` for as long as it stayed away,
        // because the last thing known of it was an ending: a reader saw the identity vanish and return.
        let engine = InteractionEngine()
        var id = -1, k = 0
        for i in 0..<200 where k == 0 {
            let f = engine.update(packet(i, [makeHand(aperture: (40..<100).contains(i) ? 0.1 : 1.0)]), time: Double(i) / 240)
            id = f.hands.first?.id ?? id
            if f.hands.contains(where: { $0.pinch == .ended }) { k = i }
        }
        XCTAssertGreaterThan(k, 100)
        // the same packet again: the hand is there, holding nothing, and the ending is not reported twice
        let again = engine.update(packet(k, [makeHand(aperture: 1.0)]), time: Double(k) / 240)
        XCTAssertEqual(again.hands.map(\.id), [id])
        XCTAssertEqual(again.hands.map(\.pinch), [.idle])
        XCTAssertEqual(again.hands.first?.pinchSerial, 0)
        for i in (k + 1)...(k + 5) {
            let f = engine.update(packet(i, []), time: Double(i) / 240)
            XCTAssertTrue(f.hands.isEmpty)
            XCTAssertEqual(f.unseen.map(\.id), [id], "packet \(i)")
            XCTAssertEqual(f.unseen.map(\.pinch), [.idle])
            XCTAssertEqual(f.unseen.first?.isPinching, false)
            XCTAssertEqual(f.unseen.first?.pinchSerial, 0)
            XCTAssertNil(f.unseen.first?.releaseVelocity)
            XCTAssertEqual(f.unseen.first?.observedAt, Double(k) / 240)
        }
        XCTAssertEqual(engine.update(packet(k + 6, [makeHand(aperture: 1.0)]), time: Double(k + 6) / 240).hands.map(\.id), [id])
    }
}
