import ACInteraction
import ACWire
import XCTest

/// Pinch rule 2 (`PinchTrigger`). Each case is a failure seen on a recorded take, reduced to its numbers.
final class PinchTriggerTests: XCTestCase {
    static let dt = 1.0 / 240

    /// Feeds one feature set per frame at 240 per second, starting at `start`; returns the events that are not
    /// `.idle` or `.held`, with the frame they were reported on.
    @discardableResult
    func run(_ trigger: inout PinchTrigger, _ frames: [PinchFeatures], start: Int = 0) -> [(frame: Int, event: PinchTrigger.Event)] {
        var out: [(Int, PinchTrigger.Event)] = []
        for (k, f) in frames.enumerated() {
            let e = trigger.update(f, time: Double(start + k) * Self.dt)
            if e.phase == .began || e.phase == .ended { out.append((start + k, e)) }
        }
        return out
    }

    func open(_ n: Int, aperture: Float = 1.0) -> [PinchFeatures] { Array(repeating: PinchFeatures(aperture: aperture), count: n) }
    func closed(_ n: Int, aperture: Float = 0.10) -> [PinchFeatures] { Array(repeating: PinchFeatures(aperture: aperture), count: n) }

    func testOpeningTheFingersALittleLetsGo() {
        // take demo3d-a, release_small: the fingers opened to 0.38-0.60; rule 1 (leave at 0.70) counted 1 of 6
        var t = PinchTrigger()
        let ev = run(&t, open(30) + closed(60) + open(30, aperture: 0.40))
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(ev[0].frame, 30)
        // reported after `hold` (20 ms: the fifth frame above), dated at the first frame above
        XCTAssertEqual(ev[1].frame, 95)
        XCTAssertEqual(ev[1].event.time!, 90 * Self.dt, accuracy: 1e-9)
        XCTAssertFalse(ev[1].event.cancelled)
    }

    func testAFewFramesAboveTheThresholdDoNotDropWhatIsHeld() {
        var t = PinchTrigger()
        let ev = run(&t, open(30) + closed(40) + open(3, aperture: 0.45) + closed(40) + open(30))
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
    }

    func testADeepPinchBeginsAtOnceAndAShallowOneAfterItHasLasted() {
        var deep = PinchTrigger()
        XCTAssertEqual(run(&deep, open(30) + closed(10, aperture: 0.18)).first?.frame, 30)
        var shallow = PinchTrigger()
        let ev = run(&shallow, open(30) + closed(20, aperture: 0.23))
        XCTAssertEqual(ev.first?.frame, 35)                                 // after 20 ms under 0.25
        XCTAssertEqual(ev.first!.event.time!, 30 * Self.dt, accuracy: 1e-9)  // dated when it went under
        // take demo3d-a, fist_open_pinch: a hand opening out of a fist passed through 0.24 for 17 ms
        var blip = PinchTrigger()
        XCTAssertTrue(run(&blip, open(30) + closed(4, aperture: 0.24) + open(30)).isEmpty)
    }

    func testNoSecondPinchRightAfterARelease() {
        var t = PinchTrigger()
        // released, then under the threshold again 50 ms later: too soon
        var ev = run(&t, open(30) + closed(30) + open(12, aperture: 0.6) + closed(6))
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        // still closed once 100 ms have passed since the release was reported: a new pinch
        ev = run(&t, closed(30), start: 78)
        XCTAssertEqual(ev.map(\.event.phase), [.began])
    }

    func testTenFastPinchesAreTen() {
        // take air-v1-a, pinch_fast: about 120 ms closed (0.15-0.20), reopening to about 0.55; rule 1 saw one 4.3 s pinch
        var t = PinchTrigger()
        var frames = open(30)
        for _ in 0..<10 { frames += closed(29, aperture: 0.17) + open(67, aperture: 0.55) }
        let ev = run(&t, frames)
        XCTAssertEqual(ev.filter { $0.event.phase == .began }.count, 10)
        XCTAssertEqual(ev.filter { $0.event.phase == .ended }.count, 10)
    }

    func testAFistIsNotAPinchButCurledFingersWithTheIndexOutAre() {
        // take air-v1-a: fist closing reached 0.22-0.31 with the index folded (0.79-1.20);
        // pinches with the other fingers curled reached 0.17-0.23 with the index out (1.42-1.45)
        var fist = PinchTrigger()
        let folded = PinchFeatures(aperture: 0.15, indexExtension: 1.20, extendedOuterFingers: 0)
        XCTAssertTrue(run(&fist, open(30) + Array(repeating: folded, count: 60)).isEmpty)
        var curled = PinchTrigger()
        let reaching = PinchFeatures(aperture: 0.19, indexExtension: 1.43, extendedOuterFingers: 0)
        XCTAssertEqual(run(&curled, open(30) + Array(repeating: reaching, count: 60)).map(\.event.phase), [.began])
        // an index finger folded right down never pinches, whatever the other fingers do
        var hook = PinchTrigger()
        XCTAssertTrue(run(&hook, open(30) + Array(repeating: PinchFeatures(aperture: 0.10, indexExtension: 1.0), count: 60)).isEmpty)
    }

    func testAFistThatClosesThroughAPinchIsTakenBack() {
        var t = PinchTrigger()
        let closing = PinchFeatures(aperture: 0.15, indexExtension: 1.40, extendedOuterFingers: 1)
        let fist = PinchFeatures(aperture: 0.20, indexExtension: 1.00, extendedOuterFingers: 0)
        var ev = run(&t, open(30) + Array(repeating: closing, count: 12) + Array(repeating: fist, count: 40))
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertTrue(ev[1].event.cancelled)
        XCTAssertEqual(ev[1].frame, 42)
        // the fist opens into a pinch pose without the hand having been open: nothing until it has been
        ev = run(&t, closed(30), start: 82)
        XCTAssertTrue(ev.isEmpty)
        ev = run(&t, open(30) + closed(30), start: 112)
        XCTAssertEqual(ev.map(\.event.phase), [.began])
        // the same fist later than the window is a pinch that goes on (the fingers are together)
        var late = PinchTrigger()
        ev = run(&late, open(30) + Array(repeating: closing, count: 40) + Array(repeating: fist, count: 40))
        XCTAssertEqual(ev.map(\.event.phase), [.began])
    }

    /// The tracker draws the hidden index finger on top of the middle finger: the aperture jumps, the index tip
    /// sits by the middle tip, and the thumb has not moved.
    func glitch(_ n: Int, aperture: Float = 0.65) -> [PinchFeatures] {
        Array(repeating: PinchFeatures(aperture: aperture, indexToMiddle: 0.10, thumb: SIMD2(0.02, 0.01)), count: n)
    }

    func testAHiddenIndexFingerDoesNotDropWhatIsHeld() {
        // take air-v1-a, pinch_drag: 0.10 to 0.62 in one frame, held there for 0.63 s; 26 such episodes on four takes
        var t = PinchTrigger()
        var ev = run(&t, open(30) + closed(60) + glitch(40))
        XCTAssertEqual(ev.map(\.event.phase), [.began])
        XCTAssertTrue(t.isSuspect)
        ev = run(&t, closed(60), start: 130)
        XCTAssertTrue(ev.isEmpty)
        XCTAssertTrue(t.isPinching)
        XCTAssertFalse(t.isSuspect)
        ev = run(&t, open(30), start: 190)
        XCTAssertEqual(ev.map(\.event.phase), [.ended])
    }

    func testAFastReleaseWithTheFingersTogetherIsARelease() {
        // take demo3d-a, throw_left: the same jump and the index tip by the middle tip, but the thumb opened
        // (0.2 to 1.3 hand sizes within 25 ms). Without the thumb test these throws let go 0.3 to 0.8 s late.
        var t = PinchTrigger()
        let thrown = Array(repeating: PinchFeatures(aperture: 0.8, indexToMiddle: 0.15, thumb: SIMD2(0.5, 0.3)), count: 30)
        let ev = run(&t, open(30) + closed(60) + thrown)
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(ev[1].frame, 95)
        XCTAssertEqual(ev[1].event.time!, 90 * Self.dt, accuracy: 1e-9)
    }

    func testAThumbThatOpensLaterEndsTheDoubt() {
        // two of the seven real releases seen on video opened the thumb only after 25-50 ms
        var t = PinchTrigger()
        let later = Array(repeating: PinchFeatures(aperture: 0.8, indexToMiddle: 0.15, thumb: SIMD2(0.4, 0.2)), count: 10)
        let ev = run(&t, open(30) + closed(60) + glitch(10, aperture: 0.8) + later)
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(ev[1].frame, 100)                                     // the first frame on which the thumb is away
        XCTAssertEqual(ev[1].event.time!, 90 * Self.dt, accuracy: 1e-9)      // dated at the jump
    }

    func testTheDoubtEndsWhenTheIndexFingerShowsUpElsewhereOrAfterTheTimeout() {
        var apart = PinchTrigger()
        let away = Array(repeating: PinchFeatures(aperture: 0.7, indexToMiddle: 0.6, thumb: SIMD2(0.02, 0.01)), count: 10)
        var ev = run(&apart, open(30) + closed(60) + glitch(20) + away)
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(ev[1].frame, 115)                                     // 20 ms after the index tip left the middle tip
        XCTAssertEqual(ev[1].event.time!, 90 * Self.dt, accuracy: 1e-9)      // a short doubt (104 ms): dated at the jump
        // a doubt longer than 150 ms is dated when the finger was seen apart: the fingers may have opened since
        var long = PinchTrigger()
        ev = run(&long, open(30) + closed(60) + glitch(60) + away)
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(ev[1].frame, 155)
        XCTAssertEqual(ev[1].event.time!, 150 * Self.dt, accuracy: 1e-9)
        var stuck = PinchTrigger()
        ev = run(&stuck, open(30) + closed(60) + glitch(300))
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(Double(ev[1].frame - 90) * Self.dt, 1.0, accuracy: 0.01)
        XCTAssertEqual(ev[1].event.time!, Double(ev[1].frame) * Self.dt, accuracy: 1e-9)
    }

    func testALongDoubtIsNotDatedBackToItsStart() {
        // the index finger was drawn wrong for 0.4 s and then the thumb opened: the fingers let go then, not at
        // the jump (what is thrown takes its velocity from the 150 ms before this time)
        var t = PinchTrigger()
        let later = Array(repeating: PinchFeatures(aperture: 0.8, indexToMiddle: 0.15, thumb: SIMD2(0.4, 0.2)), count: 10)
        let ev = run(&t, open(30) + closed(60) + glitch(96, aperture: 0.8) + later)
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertEqual(ev[1].frame, 186)
        XCTAssertEqual(ev[1].event.time!, 186 * Self.dt, accuracy: 1e-9)
    }

    // MARK: a stream with gaps, repeats and other rates (review 04)

    func testWhatWasSeenBeforeAGapDoesNotCountTowardADwellOrAHold() {
        var p = PinchTrigger.Parameters(); p.maxSizeRate = 0      // the steadiness test would hide the dwell behind its own wait
        var t = PinchTrigger(parameters: p)
        run(&t, open(30))
        let shallow = PinchFeatures(aperture: 0.23)               // under `enter`, over `deep`: it needs the dwell
        XCTAssertEqual(t.update(shallow, time: 30 * Self.dt).phase, .idle)
        // nothing for 83 ms; the next sample is the first of a new dwell, not the end of the old one
        XCTAssertEqual(t.update(shallow, time: 50 * Self.dt).phase, .idle)
        var ev = run(&t, Array(repeating: shallow, count: 10), start: 51)
        XCTAssertEqual(ev.map(\.event.phase), [.began])
        XCTAssertEqual(ev[0].frame, 55)
        XCTAssertEqual(ev[0].event.time!, 50 * Self.dt, accuracy: 1e-9)
        // letting go: one open sample, 125 ms of nothing and one more are not 20 ms of open fingers
        run(&t, closed(20), start: 61)
        let apart = PinchFeatures(aperture: 0.45)
        XCTAssertEqual(t.update(apart, time: 81 * Self.dt).phase, .held)
        XCTAssertEqual(t.update(apart, time: 111 * Self.dt).phase, .held)
        ev = run(&t, Array(repeating: apart, count: 10), start: 112)
        XCTAssertEqual(ev.map(\.event.phase), [.ended])
        XCTAssertEqual(ev[0].frame, 116)
        XCTAssertEqual(ev[0].event.time!, 111 * Self.dt, accuracy: 1e-9)
    }

    // MARK: fingers nobody saw (review 07, findings 1, 2 and 8)

    /// One sample at frame `k` (240 per second); returns the event and whether the pinch could still be taken back.
    private func at(_ t: inout PinchTrigger, _ k: Int, _ f: PinchFeatures?) -> (PinchTrigger.Event, provisional: Bool) {
        let e = t.update(f, time: Double(k) * Self.dt)
        return (e, t.isProvisional)
    }

    func testAPinchFoundOpenAfterAStretchUnseenNeverCommits() {
        // watched closed for 137 ms, unseen for 54 ms, found open. The opening is debounced for 20 ms, and the
        // samples of that debounce used to carry the time watched past 150 ms: the pinch committed on frame 80
        // (a button down on the desktop) and ended as not seen on frame 81 (nothing to click).
        var t = PinchTrigger()
        run(&t, open(30) + closed(34))                       // began at 30, last seen closed at 63
        XCTAssertTrue(t.isPinching && t.isProvisional)
        var ended: (Int, PinchTrigger.Event)?
        for k in 76..<100 {
            let (e, provisional) = at(&t, k, PinchFeatures(aperture: 0.9))
            if e.phase == .ended { ended = (k, e); break }
            XCTAssertTrue(provisional, "past being taken back on frame \(k)")
        }
        XCTAssertEqual(ended?.0, 81)
        XCTAssertEqual(ended?.1.unseen, true)
        // and like every ending nobody saw, the hand must be seen open before it pinches again
        XCTAssertFalse(t.isArmed)
        XCTAssertTrue(run(&t, open(30, aperture: 0.4), start: 82).isEmpty)      // apart, but not open
        XCTAssertTrue(run(&t, closed(30), start: 112).isEmpty)
        XCTAssertEqual(run(&t, open(5) + closed(10), start: 142).map(\.event.phase), [.began])
    }

    func testOneClosedSampleDoesNotMakeTheUnseenOpeningSeen() {
        // as above, but one sample of the debounce looks closed: one sample is not fingers seen together
        var t = PinchTrigger()
        run(&t, open(30) + closed(34))
        _ = at(&t, 76, PinchFeatures(aperture: 0.9))
        let (e, provisional) = at(&t, 77, PinchFeatures(aperture: 0.1))
        XCTAssertEqual(e.phase, .held); XCTAssertTrue(provisional)
        var ended: (Int, PinchTrigger.Event)?
        for k in 78..<120 {
            let (e, provisional) = at(&t, k, PinchFeatures(aperture: 0.9))
            if e.phase == .ended { ended = (k, e); break }
            XCTAssertTrue(provisional, "past being taken back on frame \(k)")
        }
        XCTAssertEqual(ended?.0, 83)
        XCTAssertEqual(ended?.1.unseen, true)
    }

    func testFingersSeenTogetherAgainForAWhileAreAPinchAgain() {
        // found open after the stretch unseen, then seen closed for longer than `hold`: it is watched from there,
        // commits 150 ms of watching after it began, and its release is an ordinary one
        var t = PinchTrigger()
        run(&t, open(30) + closed(34))
        _ = at(&t, 76, PinchFeatures(aperture: 0.9))
        var firstFree: Int?
        for k in 77..<140 {
            let (e, provisional) = at(&t, k, PinchFeatures(aperture: 0.1))
            XCTAssertEqual(e.phase, .held)
            if !provisional, firstFree == nil { firstFree = k }
        }
        // 137 ms watched before the gap, so 13 ms more (frame 81 on); but not before 20 ms seen closed again (frame 82)
        XCTAssertEqual(firstFree, 82)
        let ev = run(&t, open(10, aperture: 0.9), start: 140)
        XCTAssertEqual(ev.map(\.event.phase), [.ended])
        XCTAssertFalse(ev[0].event.unseen)
    }

    func testTheBlindDeadlineDoesNotDependOnWhichSampleFindsIt() {
        // held and committed, then the fingertips are outside the image until 296 ms after the last usable
        // sample, nothing for two frames, and a usable closed sample at 312 ms: the deadline passed, so the pinch
        // is over (it used to be tested only on samples that could not be used, and this one revived the pinch)
        var t = PinchTrigger()
        run(&t, open(30) + closed(60))                       // last usable sample: frame 89
        XCTAssertFalse(t.isProvisional)
        let outside = PinchFeatures(aperture: 0.1, inView: false)
        for k in 90...160 { XCTAssertEqual(at(&t, k, outside).0.phase, .held, "frame \(k)") }
        let (e, _) = at(&t, 164, PinchFeatures(aperture: 0.1))
        XCTAssertEqual(e.phase, .ended); XCTAssertTrue(e.unseen)
        XCTAssertFalse(t.isPinching || t.isArmed)
        // still closed: nothing begins until the hand has been seen open
        XCTAssertTrue(run(&t, closed(40), start: 165).isEmpty)
        XCTAssertEqual(run(&t, open(5) + closed(10), start: 205).map(\.event.phase), [.began])
    }

    func testAClosedLookingSampleNowAndThenDoesNotHoldAPinch() {
        // one usable closed sample every 292 ms, nothing usable between: each came before the old deadline and
        // renewed it, so the pinch was held for as long as that went on
        var t = PinchTrigger()
        run(&t, open(30) + closed(60))
        let outside = PinchFeatures(aperture: 0.1, inView: false)
        var ended: Int?
        for k in 90..<600 where ended == nil {
            let f = (k - 89) % 70 == 0 ? PinchFeatures(aperture: 0.1) : outside
            if at(&t, k, f).0.phase == .ended { ended = k }
        }
        XCTAssertEqual(ended, 162)                           // 0.3 s after frame 89, the last one watched
    }

    func testFingertipsFlickeringAtTheEdgeKeepADragButAreNotTimeWatched() {
        // every other sample has the fingertips outside the image (a real drag along the edge): the pinch is
        // held, because usable samples keep coming 8 ms apart; but it is not being watched without a break, so
        // none of that time counts toward being past taken back
        var t = PinchTrigger()
        run(&t, open(30) + closed(12))                       // began at 30, watched 46 ms
        let outside = PinchFeatures(aperture: 0.1, inView: false)
        for k in 42..<400 {
            let (e, provisional) = at(&t, k, k % 2 == 0 ? outside : PinchFeatures(aperture: 0.1))
            XCTAssertEqual(e.phase, .held, "frame \(k)")
            XCTAssertTrue(provisional, "frame \(k)")
        }
        // seen without a break from here: past being taken back after the remaining 104 ms
        var firstFree: Int?
        for k in 400..<440 { if !at(&t, k, PinchFeatures(aperture: 0.1)).provisional, firstFree == nil { firstFree = k } }
        XCTAssertNotNil(firstFree)
        XCTAssertTrue((424...427).contains(firstFree ?? 0), "\(String(describing: firstFree))")
    }

    func testAStreamSlowerThanTwentyPerSecondNeverClicks() {
        // 60 ms between samples: no two of them are close enough to count as watching, so nothing is steady
        // enough to begin; and with the steadiness test out of the way, what begins is never past being taken
        // back and is over 0.3 s later. The slowest stream the rule works on is 1 / maxGap, 20 per second.
        func feed(_ t: inout PinchTrigger) -> (events: [PinchTrigger.Event], everFree: Bool) {
            var events: [PinchTrigger.Event] = [], free = false
            for k in 0..<60 {
                let f = PinchFeatures(aperture: k < 10 || k >= 40 ? 1.0 : 0.1)
                let e = t.update(f, time: Double(k) * 0.060)
                if e.phase == .began || e.phase == .ended { events.append(e) }
                if t.isPinching, !t.isProvisional { free = true }
            }
            return (events, free)
        }
        var plain = PinchTrigger()
        XCTAssertTrue(feed(&plain).events.isEmpty)
        var p = PinchTrigger.Parameters(); p.maxSizeRate = 0
        var loose = PinchTrigger(parameters: p)
        let r = feed(&loose)
        XCTAssertFalse(r.everFree)
        XCTAssertFalse(r.events.isEmpty)
        for e in r.events where e.phase == .ended { XCTAssertTrue(e.unseen) }
    }

    func testAPinchDoesNotBeginAcrossPacketsWithoutTheHand() {
        // Review 09, finding 2. Fingers at 0.23 (under `enter`, not under `deep`: the pinch needs 20 ms of
        // dwell), packets without the hand, 0.23 again 25 ms after the first: two samples, and nothing between
        // them that anybody saw. No pinch begins there. It used to: the hole is shorter than `maxGap`, so the
        // dwell ran through it, the pinch was dated from the first sample and the 25 ms counted as watched.
        // Watched without a hole, the same fingers do begin, and a pinch that begins after a hole is dated,
        // and watched, from this side of it.
        var holed = PinchTrigger()
        var k = 0
        func step(_ t: inout PinchTrigger, _ f: PinchFeatures?) -> PinchTrigger.Event { defer { k += 1 }; return t.update(f, time: Double(k) / 240) }
        for f in open(40) { _ = step(&holed, f) }
        let shallow = closed(1, aperture: 0.23)[0]
        let first = k
        XCTAssertEqual(step(&holed, shallow).phase, .idle)
        for _ in 0..<5 { XCTAssertEqual(step(&holed, nil).phase, .idle) }
        XCTAssertEqual(step(&holed, shallow).phase, .idle, "25 ms after the first sample, across five packets without the hand")
        XCTAssertFalse(holed.isPinching)
        var began: PinchTrigger.Event?
        for _ in 0..<8 where began == nil { let e = step(&holed, shallow); if e.phase == .began { began = e } }
        XCTAssertNotNil(began)
        XCTAssertGreaterThanOrEqual(began?.time ?? 0, Double(first + 6) / 240 - 1e-9, "dated from this side of the hole")
        var whole = PinchTrigger()
        k = 0
        for f in open(40) { _ = step(&whole, f) }
        var beganWhole = false
        for _ in 0..<7 { if step(&whole, shallow).phase == .began { beganWhole = true } }
        XCTAssertTrue(beganWhole, "the same fingers, watched for 25 ms without a hole, do pinch")
    }

    func testTheSlowestStreamThatPinches() {
        // Review 08, finding 19: "20 per second" was wrong at the boundary itself. A hand must be seen steady
        // on three samples spanning 50 ms before it can pinch, and 50 ms apart only two fit: at 20 per second
        // nothing begins. At 25 (40 ms apart) a pinch begins, is past being taken back after 150 ms of watching
        // and its release is an ordinary one. That is the slowest rate tested; 30 and 240 are the others.
        func feed(_ step: Double) -> (events: [PinchTrigger.Event], everFree: Bool) {
            var t = PinchTrigger()
            var events: [PinchTrigger.Event] = [], free = false
            for (k, f) in (open(12) + closed(10) + open(4, aperture: 0.9)).enumerated() {
                let e = t.update(f, time: Double(k) * step)
                if e.phase == .began || e.phase == .ended { events.append(e) }
                if t.isPinching, !t.isProvisional { free = true }
            }
            return (events, free)
        }
        XCTAssertTrue(feed(0.050).events.isEmpty)
        let r = feed(0.040)
        XCTAssertEqual(r.events.map(\.phase), [.began, .ended])
        XCTAssertTrue(r.everFree)
        XCTAssertEqual(r.events.last?.unseen, false)
    }

    func testAnOpeningSeenOnBothSidesOfAShortGapIsAReleaseAlsoBeforeTheCommit() {
        // The release grace, stated apart from the cadence (review 08, finding 19): a pinch watched closed for
        // 83 ms, seen open, nothing for 60 ms, seen open again. Its closing was watched and its opening was
        // seen twice: it let go, and a pinch that ends by letting go is a click, however short. What is NOT a
        // click is a pinch last seen CLOSED and found open after the gap
        // (`testAPinchFoundOpenAfterAStretchUnseenNeverCommits`). The grace ends at `releaseGap`, 100 ms.
        var t = PinchTrigger()
        run(&t, open(30) + closed(20))
        XCTAssertTrue(t.isProvisional)
        XCTAssertEqual(t.update(PinchFeatures(aperture: 0.9), time: 50 * Self.dt).phase, .held)
        let e = t.update(PinchFeatures(aperture: 0.9), time: (50 + 14.4) * Self.dt)
        XCTAssertEqual(e.phase, .ended)
        XCTAssertFalse(e.unseen)
        XCTAssertEqual(e.time!, 50 * Self.dt, accuracy: 1e-9)
    }

    func testAtThirtyPerSecondAPinchCommitsAndClicks() {
        // 33 ms between samples is watching: past being taken back after 150 ms of it, and the release is seen
        var t = PinchTrigger()
        let step = 1.0 / 30
        var events: [PinchTrigger.Event] = [], firstFree: Int?
        for (k, f) in (open(8) + closed(10) + open(4, aperture: 0.9)).enumerated() {
            let e = t.update(f, time: Double(k) * step)
            if e.phase == .began || e.phase == .ended { events.append(e) }
            if t.isPinching, !t.isProvisional, firstFree == nil { firstFree = k }
        }
        XCTAssertEqual(events.map(\.phase), [.began, .ended])
        XCTAssertEqual(firstFree, 13)                        // began on sample 8; 167 ms watched on sample 13
        XCTAssertFalse(events[1].unseen)
    }

    func testFingersSeenOpenBeforeAndAfterAShortGapHaveLetGo() {
        // take demo3d-a, throw_back at 319.6 s: the fingers open on two frames, the hand is unseen for 79 ms
        // (thrown fast), then it is back, open. It lets go on that frame, dated at the first open one.
        var t = PinchTrigger()
        run(&t, open(30) + closed(60))
        let wide = PinchFeatures(aperture: 0.9)
        XCTAssertEqual(t.update(wide, time: 90 * Self.dt).phase, .held)
        XCTAssertEqual(t.update(wide, time: 91 * Self.dt).phase, .held)
        let e = t.update(wide, time: 110 * Self.dt)
        XCTAssertEqual(e.phase, .ended)
        XCTAssertEqual(e.time!, 90 * Self.dt, accuracy: 1e-9)
    }

    func testASampleThatIsNotLaterThanThePreviousOneIsIgnored() {
        var t = PinchTrigger()
        run(&t, open(30) + closed(10))
        // the same instant again and earlier ones, with the fingers open: none of them is evidence of anything
        for k in [39, 39, 20, 38] { XCTAssertEqual(t.update(PinchFeatures(aperture: 0.9), time: Double(k) * Self.dt).phase, .held) }
        XCTAssertTrue(t.isPinching)
        let ev = run(&t, open(10, aperture: 0.5), start: 40)
        XCTAssertEqual(ev.map(\.event.phase), [.ended])
        XCTAssertEqual(ev[0].frame, 45)
    }

    func testAtThirtySamplesPerSecondNoJumpIsSeenSoNothingIsDoubted() {
        // the jump is a rate between consecutive samples; 33 ms apart a fault and a fast opening read the same,
        // so the gate stays out of the way and the pinch lets go on the second open sample
        var t = PinchTrigger()
        let step = 1.0 / 30
        var events: [PinchTrigger.Event] = []
        for (k, f) in (open(8) + closed(8) + glitch(6)).enumerated() {
            let e = t.update(f, time: Double(k) * step)
            if e.phase == .began || e.phase == .ended { events.append(e) }
            XCTAssertFalse(t.isSuspect)
        }
        XCTAssertEqual(events.map(\.phase), [.began, .ended])
        XCTAssertEqual(events[0].time!, 8 * step, accuracy: 1e-9)
        XCTAssertEqual(events[1].time!, 16 * step, accuracy: 1e-9)
    }

    func testAHandSeenOnlyAtTheEdgeIsNotArmed() {
        // open fingers read from a skeleton partly outside the image do not count as having been seen open
        var t = PinchTrigger()
        let edge = Array(repeating: PinchFeatures(aperture: 1.0, inView: false), count: 30)
        XCTAssertTrue(run(&t, edge + closed(30)).isEmpty)
        XCTAssertFalse(t.isArmed)
        XCTAssertEqual(run(&t, open(5) + closed(10), start: 60).map(\.event.phase), [.began])
    }

    func testSteadinessIsNotReadAcrossAGap() {
        // seen open, unseen for 96 ms, back closed and the same size: two samples that far apart are not 50 ms
        // of a steady hand. It pinches once it has been watched for that long again.
        var t = PinchTrigger()
        run(&t, open(30))
        let ev = run(&t, closed(30), start: 52)
        XCTAssertEqual(ev.map(\.event.phase), [.began])
        XCTAssertEqual(ev[0].frame, 64)
    }

    func testAPinchIsProvisionalWhileItCanStillBeTakenBackAsAFist() {
        var t = PinchTrigger()
        run(&t, open(30) + closed(1))
        XCTAssertTrue(t.isPinching); XCTAssertTrue(t.isProvisional)
        run(&t, closed(35), start: 31)                             // to frame 65: 146 ms after it began
        XCTAssertTrue(t.isProvisional)
        run(&t, closed(2), start: 66)                              // frame 67: 154 ms, past the 150 ms window
        XCTAssertFalse(t.isProvisional)
        run(&t, open(10), start: 68)
        XCTAssertFalse(t.isPinching); XCTAssertFalse(t.isProvisional)
    }

    func testASlowOpeningIsNeverDoubted() {
        // a real release rises at 5 to 22 per second; with the index tip by the middle tip and the thumb still
        // it must still let go (lowering the jump to 8 per second merged two fast pinches on take air-v1-a)
        var t = PinchTrigger()
        var frames = open(30) + closed(60)
        for k in 1...30 { frames.append(PinchFeatures(aperture: 0.10 + 0.02 * Float(k), indexToMiddle: 0.15, thumb: SIMD2(0.02, 0.01))) }
        let ev = run(&t, frames)
        XCTAssertEqual(ev.map(\.event.phase), [.began, .ended])
        XCTAssertLessThan(ev[1].frame, 90 + 12 + 6)
    }

    func testAHandThatHasJustAppearedOrIsChangingSizeDoesNotPinch() {
        // take demo3d-a: a false hand next to a fast one lived two frames and pinched on the second
        var young = PinchTrigger()
        XCTAssertTrue(run(&young, open(2) + closed(8)).isEmpty)
        // take air-v1-a, exit_reenter: the skeleton of a hand leaving the image shrinks (332 to 173 px)
        var leaving = PinchTrigger()
        var frames = open(30)
        for k in 0..<20 { frames.append(PinchFeatures(aperture: k < 10 ? 0.8 : 0.15, palmSize: 300 - 8 * Float(k))) }
        XCTAssertTrue(run(&leaving, frames).isEmpty)
        // a hand whose size is steady again pinches
        var back = PinchTrigger()
        frames = open(30)
        for k in 0..<12 { frames.append(PinchFeatures(aperture: 0.8, palmSize: 300 - 10 * Float(k))) }
        frames += Array(repeating: PinchFeatures(aperture: 0.15, palmSize: 190), count: 30)
        let ev = run(&back, frames)
        XCTAssertEqual(ev.map(\.event.phase), [.began])
        // the size settled on frame 42; the pinch waits until the last 50 ms hold less than 15% of change
        XCTAssertGreaterThan(ev[0].frame, 46)
        XCTAssertLessThan(ev[0].frame, 55)
    }

    func testAHandMissingForAFrameHoldsItsState() {
        var t = PinchTrigger()
        run(&t, open(30) + closed(10))
        XCTAssertEqual(t.update(nil, time: 40 * Self.dt).phase, .held)
        XCTAssertTrue(t.isPinching)
    }

    // MARK: geometry and engine

    func testFeaturesReadFromLandmarksDoNotDependOnWhereOrHowBigTheHandIs() {
        let a = HandGeometry(makeHand(aperture: 0.4), imageWidth: 1920, imageHeight: 1080)
        let b = HandGeometry(makeHand(aperture: 0.4, centre: SIMD2(0.3, 0.6), palmPx: 150), imageWidth: 1920, imageHeight: 1080)
        let fa = a.pinchFeatures(imageWidth: 1920, imageHeight: 1080), fb = b.pinchFeatures(imageWidth: 1920, imageHeight: 1080)
        XCTAssertEqual(fa.aperture, 0.4, accuracy: 1e-3)
        XCTAssertEqual(fa.indexExtension, fb.indexExtension, accuracy: 1e-3)
        XCTAssertEqual(fa.indexToMiddle, fb.indexToMiddle, accuracy: 1e-3)
        XCTAssertEqual(fa.thumb.x, fb.thumb.x, accuracy: 1e-3)
        XCTAssertEqual(fa.thumb.y, fb.thumb.y, accuracy: 1e-3)
        XCTAssertEqual(fa.palmSize / fb.palmSize, 2, accuracy: 1e-3)
        // the schematic hand: index tip (0.3, -1.6), knuckle (0.35, -0.9), middle tip (0, -1.9), palm 0.966
        XCTAssertEqual(fa.indexExtension, 1.686, accuracy: 0.01)
        XCTAssertEqual(fa.indexToMiddle, 0.439, accuracy: 0.01)
        // moving only the thumb moves it in the palm's frame by the same amount, in hand sizes
        let c = HandGeometry(makeHand(aperture: 0.9), imageWidth: 1920, imageHeight: 1080).thumbInPalmFrame
        let v = c - fa.thumb
        XCTAssertEqual((v * v).sum().squareRoot(), 0.5, accuracy: 1e-3)
    }

    func testTheEngineReportsWhenTheFingersClosedAndOpenedAndTakesAFistBack() {
        let engine = InteractionEngine()
        XCTAssertEqual(engine.config.pinchRule, .v2)
        var states: [(Int, HandState)] = []
        for i in 0..<200 {
            let a: Float = i < 40 ? 1.0 : (i < 100 ? 0.1 : 0.45)
            for h in engine.update(packet(i, [makeHand(aperture: a)]), time: Double(i) / 240).hands where h.pinch == .began || h.pinch == .ended {
                states.append((i, h))
            }
        }
        XCTAssertEqual(states.map(\.1.pinch), [.began, .ended])
        XCTAssertEqual(states[0].1.pinchTime!, 40.0 / 240, accuracy: 1e-9)
        XCTAssertEqual(states[1].0, 105)
        XCTAssertEqual(states[1].1.pinchTime!, 100.0 / 240, accuracy: 1e-9)
        XCTAssertFalse(states[1].1.cancelled)
        XCTAssertNotNil(states[1].1.dragCursor)
    }
}
