import Foundation
import simd

extension DeskDriver {
    /// Scripted frames, no events posted. For the self-test JSON. The first half is the button alone (scrolling
    /// off: what the driver did before scrolling existed, unchanged); the second half is the touch grammar.
    static func selfCheck() -> [String: Any] {
        func hand(_ pinching: Bool, committed: Bool = false, ended: Bool = false, cancelled: Bool = false, fist: Bool = false,
                  x: Double = 0.5, y: Double = 0.5, dragged: SIMD2<Double>? = nil, height: Double = 0.25) -> Hand {
            Hand(isPinching: pinching, committed: committed, ended: ended, cancelled: cancelled, isFist: fist, cursor: SIMD2(x, y),
                 press: SIMD2(x - 0.01, y), drag: dragged ?? SIMD2(x, y), height: height)
        }
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") {
            out[name] = pass ? "ok" : "FAILED: \(seen)"
            ok = ok && pass
        }
        let click = Does(clicks: true)
        var d = DeskDriver()
        // a pinch that may still be a fist closing moves the pointer and presses nothing
        check("provisionalNoPress", d.step(hand(true), does: click, now: 0) == [.move(SIMD2(0.5, 0.5))])
        // taken back as a fist: it never pressed, and nothing comes up
        check("fistNeverClicked", d.step(hand(false, ended: true), does: click, now: 0.01) == [.move(SIMD2(0.5, 0.5))])
        // committed while held: down at the press point, then drag, then up when the fingers open
        _ = d.step(hand(true), does: click, now: 0.02)
        check("pressAtPressPoint", d.step(hand(true, committed: true), does: click, now: 0.17) == [.down(SIMD2(0.49, 0.5))])
        check("drags", d.step(hand(true, x: 0.6), does: click, now: 0.18) == [.drag(SIMD2(0.6, 0.5))])
        check("releases", d.step(hand(false, ended: true, x: 0.6), does: click, now: 0.19) == [.up])
        check("thenMoves", d.step(hand(false, x: 0.6), does: click, now: 0.2) == [.move(SIMD2(0.6, 0.5))])
        // a quick click commits on the frame it ends: down now, up on the next frame, never together
        check("quickClickDown", d.step(hand(false, committed: true, ended: true), does: click, now: 0.21) == [.down(SIMD2(0.49, 0.5))])
        check("quickClickUp", d.step(hand(false), does: click, now: 0.22) == [.up])
        // a pinch already held when control begins (its commit is in the past) never presses
        var late = DeskDriver()
        check("heldBeforeControlNoPress", late.step(hand(true), does: click, now: 0) == [.move(SIMD2(0.5, 0.5))])
        // the hand disappears while the button is down: held for a moment, then let go
        _ = d.step(hand(true, committed: true), does: click, now: 0.3)
        check("lostKeepsHolding", d.step(nil, does: click, now: 0.4).isEmpty)
        check("lostLetsGo", d.step(nil, does: click, now: 0.6) == [.up, .lost])
        check("lostOnce", d.step(nil, does: click, now: 0.7).isEmpty)
        // the palm-up menu opens during a drag: the button comes up and the pointer stays put
        _ = d.step(hand(true, committed: true), does: click, now: 0.8)
        check("menuLetsGo", d.step(hand(true), does: click, suspended: true, now: 0.81) == [.up])
        check("menuHoldsStill", d.step(hand(true, committed: true), does: click, suspended: true, now: 0.82).isEmpty)
        // clicks switched off: a pinch only moves the pointer
        var m = DeskDriver()
        check("clicksOffMovesOnly", m.step(hand(true, committed: true), does: Does(), now: 0.01) == [.move(SIMD2(0.5, 0.5))])
        // a quick click, and the hand is gone before the next frame: the button still comes up on that frame
        var q = DeskDriver()
        _ = q.step(hand(false, committed: true, ended: true), does: click, now: 1.0)
        check("quickClickUpWithoutHand", q.step(nil, does: click, now: 1.01) == [.up])
        // two quick clicks on consecutive frames: the first one's up, then the second one's down, in that order
        _ = q.step(hand(false, committed: true, ended: true), does: click, now: 1.1)
        check("secondClickAfterFirstUp", q.step(hand(false, committed: true, ended: true), does: click, now: 1.11) == [.up, .down(SIMD2(0.49, 0.5))])
        check("secondClickUp", q.step(hand(false), does: click, now: 1.12) == [.up])
        // the button is down, the hand is not seen, and clicks are switched off (or the menu opens): up at once
        _ = q.step(hand(true, committed: true), does: click, now: 1.2)
        check("clicksOffWithoutHandLetsGo", q.step(nil, does: Does(), now: 1.21) == [.up])
        _ = q.step(hand(true, committed: true), does: click, now: 1.3)
        check("menuWithoutHandLetsGo", q.step(nil, does: click, suspended: true, now: 1.31) == [.up])
        // a press that could not be posted leaves nothing to release
        _ = q.step(hand(true, committed: true), does: click, now: 1.4)
        q.pressFailed()
        check("failedPressNoUp", q.step(hand(false, ended: true), does: click, now: 1.41) == [.move(SIMD2(0.5, 0.5))])
        // a quick pinch that ended with the hand lost is not a click
        var c = DeskDriver()
        check("cancelledNeverClicks", c.step(hand(false, committed: true, ended: true, cancelled: true), does: click, now: 0).allSatisfy { if case .down = $0 { false } else { true } })

        // --- the touch grammar: click, scroll, drag, told apart by what the hand does after the fingers close
        let all = Does(clicks: true, scrolls: true, pulls: true)
        let frame = 1.0 / 120
        /// One pinch: closed at `t0` at the middle of the screen, 25 cm above the phone, committed 150 ms later;
        /// then `path` gives where the hand is over the desk (as travel from there, in points) at each later
        /// frame until it opens, and `lift` how much higher it is (the logarithm of the ratio of heights:
        /// 0.1 is 10 % higher). Returns every action.
        func play(_ g: inout DeskDriver, does: Does = all, from t0: Double = 0, lift: (Double) -> Double = { _ in 0 },
                  path: (Double) -> SIMD2<Double>?, opens: Bool = true) -> (actions: [Action], end: Double) {
            var seen: [Action] = []
            var t = t0
            func at(_ travel: SIMD2<Double>) -> SIMD2<Double> { SIMD2(0.5, 0.5) + travel / g.screen }
            while t < t0 + 0.15 - 1e-9 { seen += g.step(hand(true), does: does, now: t); t += frame }
            seen += g.step(hand(true, committed: true), does: does, now: t); t += frame
            while let travel = path(t - t0) {
                seen += g.step(hand(true, dragged: at(travel) - SIMD2(0.01, 0), height: 0.25 * exp(lift(t - t0))), does: does, now: t); t += frame
            }
            if opens { seen += g.step(hand(false, ended: true, height: 0.25 * exp(lift(t - t0))), does: does, now: t); t += frame }
            return (seen, t)
        }
        func kinds(_ a: [Action]) -> String {
            var s: [String] = []
            for x in a {
                let k: String = switch x {
                case .move: "m"
                case .down: "D"
                case .drag: "g"
                case .up: "U"
                case .lost: "L"
                case .scroll(let p, _): ["b", "s", "e", "cb", "c", "ce"][[.began, .changed, .ended, .coastBegan, .coast, .coastEnded].firstIndex(of: p) ?? 0]
                case .pull(let w): "P\(w.rawValue)"
                }
                if s.last != k || k == "D" || k == "U" { s.append(k) }
            }
            return s.joined(separator: " ")
        }
        func scrolled(_ a: [Action], _ phases: Set<ScrollPhase>) -> SIMD2<Double> {
            a.reduce(SIMD2<Double>(0, 0)) { if case .scroll(let p, let d) = $1, phases.contains(p) { $0 + d } else { $0 } }
        }
        func settle(_ g: inout DeskDriver, from t: Double, does: Does = all, seconds: Double = 4) -> [Action] {
            var seen: [Action] = [], now = t
            while now < t + seconds { seen += g.step(hand(false), does: does, now: now); now += frame }
            return seen
        }

        // a pinch let go where it closed, before the wait is over: a click at the press point, nothing scrolled
        var g = DeskDriver()
        var r = play(&g) { $0 < 0.3 ? SIMD2(3, -2) : nil }
        var after = settle(&g, from: r.end, seconds: 0.1)
        check("stillPinchClicks", kinds(r.actions + after) == "m D U m" && r.actions.contains(.down(SIMD2(0.49, 0.5))), kinds(r.actions + after))
        // a pinch that rises scrolls: began, changed by the rise times the gain, up and down only, ended; the
        // page goes up with the hand; the pointer waits at the press point meanwhile and no button is pressed
        /// The hand rises `rate` (in the logarithm of its height) a second from the commit until `until`.
        func rising(_ rate: Double, until: Double = .infinity) -> (Double) -> Double { { rate * (min($0, until) - 0.15) } }
        g = DeskDriver()
        r = play(&g, lift: rising(0.5)) { $0 < 0.75 ? SIMD2(8 * sin($0 * 40), 6) : nil }
        var total = scrolled(r.actions, [.began, .changed])
        // from the first frame past the slop to the last: the hand rose 0.3 in all
        check("risingPinchScrolls", kinds(r.actions).hasPrefix("m b s e") && !kinds(r.actions).contains("D") && total.x == 0
                  && total.y < -(0.3 - g.liftSlop - g.liftBand - 0.01) * g.liftGain && total.y > -(0.3 - g.liftSlop) * g.liftGain,
              "\(kinds(r.actions)) | scrolled \(total)")
        check("pointerWaitsAtPress", r.actions.contains(.move(SIMD2(0.49, 0.5))), kinds(r.actions))
        // let go while moving: it coasts on, slower and slower, and stops by itself where the formula says
        after = settle(&g, from: r.end)
        let coasted = scrolled(after, [.coastBegan, .coast])
        let expected = g.coastLength(0.5 * g.liftGain)
        check("coastsAndStops", kinds(after).hasPrefix("cb c ce") && coasted.y < 0 && abs(-coasted.y - expected) < expected * 0.15 && coasted.x == 0,
              "\(kinds(after)) | coasted \(coasted.y) expected \(-expected)")
        // a hand that sinks takes the page down
        g = DeskDriver()
        r = play(&g, lift: rising(-0.5)) { $0 < 0.75 ? SIMD2(0, 0) : nil }
        total = scrolled(r.actions, [.began, .changed])
        check("sinkingPinchScrollsTheOtherWay", total.x == 0 && total.y > (0.3 - g.liftSlop - g.liftBand - 0.01) * g.liftGain, total)
        // a hand that trembles while it holds the page scrolls nothing (1 % up and down, inside the slack)
        g = DeskDriver()
        r = play(&g, lift: { $0 < 0.5 ? 0.5 * ($0 - 0.15) : 0.175 + 0.005 * sin($0 * 60) }) { $0 < 1.5 ? SIMD2(0, 0) : nil }
        let afterTheRise = r.actions.enumerated().filter { if case .scroll(.changed, _) = $0.element { true } else { false } }.count
        check("aTremblingHandScrollsNothing", afterTheRise < 30, "\(afterTheRise) scroll steps in 1.35 s (the rise alone takes about 18; trembling would add 120)")
        // stopped before letting go: no coasting
        g = DeskDriver()
        r = play(&g, lift: rising(0.5, until: 0.5)) { $0 < 0.8 ? SIMD2(0, 0) : nil }
        after = settle(&g, from: r.end, seconds: 0.5)
        check("stoppedThenReleasedDoesNotCoast", kinds(r.actions + after) == "m b s e m", kinds(r.actions + after))
        // sliding the pinched hand over the desk, up the screen or sideways, scrolls nothing; and having gone
        // somewhere it is not a click either, nor a drag when the wait is over
        for (name, way) in [("slidingUpScrollsNothing", SIMD2(0.0, -400.0)), ("slidingSidewaysScrollsNothing", SIMD2(500.0, 0.0))] {
            g = DeskDriver()
            r = play(&g) { $0 < 1.0 ? way * ($0 - 0.15) : nil }
            after = settle(&g, from: r.end, seconds: 0.1)
            check(name, kinds(r.actions + after) == "m", kinds(r.actions + after))
        }
        // a hand that drifts a little over the desk as it rises still scrolls; one that has gone far does not
        g = DeskDriver()
        r = play(&g, lift: rising(0.5)) { $0 < 0.75 ? SIMD2(170 * ($0 - 0.15), 0) : nil }
        check("driftingAsItRisesStillScrolls", kinds(r.actions).hasPrefix("m b s e"), kinds(r.actions))
        g = DeskDriver()
        r = play(&g, lift: { $0 < 0.6 ? 0 : 0.5 * ($0 - 0.6) }) { $0 < 1.0 ? SIMD2(min(600 * ($0 - 0.15), 200), 0) : nil }
        after = settle(&g, from: r.end, seconds: 0.1)
        check("goneFarThenRisingScrollsNothing", kinds(r.actions + after) == "m", kinds(r.actions + after))
        // fingers that touch while it coasts stop it, and a new scroll can begin
        g = DeskDriver()
        r = play(&g, lift: rising(0.5)) { $0 < 0.6 ? SIMD2(0, 0) : nil }
        _ = settle(&g, from: r.end, seconds: 0.2)
        let touch = g.step(hand(true), does: all, now: r.end + 0.21)
        check("touchStopsCoasting", touch == [.scroll(.coastEnded, .zero)] || touch == [.scroll(.coastEnded, .zero), .move(SIMD2(0.5, 0.5))], touch)
        // held still for the wait: the button goes down at the press point, moving then drags, opening lets go
        g = DeskDriver()
        r = play(&g) { $0 < 1.2 ? ($0 < 0.9 ? SIMD2(4, 3) : SIMD2(300 * ($0 - 0.9), 0)) : nil }
        check("heldPinchDrags", kinds(r.actions) == "m D g U" && r.actions.contains(.down(SIMD2(0.49, 0.5))), kinds(r.actions))
        // (the wait is counted from the fingers closing, not from the commit 150 ms later)
        var w = DeskDriver(), downAt = -1.0, tw = 0.0
        while tw < 1, downAt < 0 {
            let a = w.step(hand(true, committed: abs(tw - 0.15) < frame / 2), does: all, now: tw)
            if a.contains(where: { if case .down = $0 { true } else { false } }) { downAt = tw }
            tw += frame
        }
        check("dragBeginsAfterTheWait", abs(downAt - w.holdTime) <= 2 * frame, downAt)
        // the menu opens during a scroll: the scroll ends there and does not coast
        g = DeskDriver()
        r = play(&g, lift: rising(0.5), path: { $0 < 0.4 ? SIMD2(0, 0) : nil }, opens: false)
        let menu = g.step(hand(true), does: all, suspended: true, now: r.end)
        after = settle(&g, from: r.end + frame, seconds: 0.3)
        check("menuEndsScroll", menu == [.scroll(.ended, .zero)] && !kinds(after).contains("c"), "\(menu) then \(kinds(after))")
        // the hand is lost during a scroll: ended, not coasting
        g = DeskDriver()
        r = play(&g, lift: rising(0.5), path: { $0 < 0.4 ? SIMD2(0, 0) : nil }, opens: false)
        var gone: [Action] = []
        for k in 0..<60 { gone += g.step(nil, does: all, now: r.end + Double(k) * frame) }
        check("lostEndsScroll", kinds(gone) == "e L", kinds(gone))
        // the mouse keeps the pointer: the hand posts no move, a pinch still scrolls and clicks, and never drags
        let gestures = Does(clicks: true, scrolls: true, pulls: false, points: false)
        g = DeskDriver()
        r = play(&g, does: gestures, lift: rising(0.5)) { $0 < 0.5 ? SIMD2(0, 0) : nil }
        check("mousePointsHandScrolls", kinds(r.actions) == "b s e", kinds(r.actions))
        g = DeskDriver()
        r = play(&g, does: gestures) { $0 < 1.5 ? SIMD2(2, 2) : nil }
        after = settle(&g, from: r.end, does: gestures, seconds: 0.1)
        check("mousePointsNoDrag", kinds(r.actions + after) == "D U", kinds(r.actions + after))
        // typing: a pinch that commits while keys are being pressed does nothing
        g = DeskDriver()
        _ = g.step(hand(true), does: all, quiet: true, now: 0)
        let typed = g.step(hand(true, committed: true), does: all, quiet: true, now: 0.15) + g.step(hand(false, ended: true), does: all, quiet: true, now: 0.2)
        check("typingBeginsNothing", typed.isEmpty, typed)

        // --- the fist: hold, pull one way, open
        func fistRun(_ g: inout DeskDriver, to travel: SIMD2<Double>, back: Bool = false, lost: Bool = false) -> [Action] {
            var seen: [Action] = [], t = 0.0
            func at(_ k: Double) -> Hand { let p = SIMD2(0.5, 0.5) + travel * k / g.screen; return hand(false, fist: true, x: p.x, y: p.y) }
            while t < 0.3 { seen += g.step(at(0), does: all, now: t); t += frame }
            while t < 0.6 { seen += g.step(at((t - 0.3) / 0.3), does: all, now: t); t += frame }
            if back { while t < 0.9 { seen += g.step(at(1 - (t - 0.6) / 0.3), does: all, now: t); t += frame } }
            if lost { for _ in 0..<60 { seen += g.step(nil, does: all, now: t); t += frame }; return seen }
            let end = back ? SIMD2(0.5, 0.5) : SIMD2(0.5, 0.5) + travel / g.screen
            for _ in 0..<30 { seen += g.step(hand(false, x: end.x, y: end.y), does: all, now: t); t += frame }
            return seen
        }
        func pulls(_ a: [Action]) -> [DeskActivity.Direction] { a.compactMap { if case .pull(let w) = $0 { w } else { nil } } }
        g = DeskDriver()
        check("fistPullsLeft", pulls(fistRun(&g, to: SIMD2(-260, 30))) == [.left])
        g = DeskDriver()
        check("fistPullsUp", pulls(fistRun(&g, to: SIMD2(20, -260))) == [.up])
        var offering = DeskDriver(), since = 0.0
        while since < 0.3 { _ = offering.step(hand(false, fist: true), does: all, now: since); since += frame }
        check("fistOffersFourWays", offering.activity == .grab(chosen: nil), offering.activity)
        g = DeskDriver()
        check("fistOpenedWhereItClosedDoesNothing", pulls(fistRun(&g, to: SIMD2(40, 30))).isEmpty)
        g = DeskDriver()
        check("fistBroughtBackDoesNothing", pulls(fistRun(&g, to: SIMD2(-260, 0), back: true)).isEmpty)
        g = DeskDriver()
        let lostRun = fistRun(&g, to: SIMD2(-260, 0), lost: true)
        check("fistLostDoesNothing", pulls(lostRun).isEmpty && lostRun.last == .lost, kinds(lostRun))
        // the pointer does not move while the fist holds the desktop
        g = DeskDriver()
        var movesWhileHeld = 0, th = 0.0
        while th < 0.6 {
            let a = g.step(hand(false, fist: true, x: 0.5 - max(th - 0.3, 0) * 0.5), does: all, now: th)
            if th > g.fistHold + frame { movesWhileHeld += a.filter { if case .move = $0 { true } else { false } }.count }
            th += frame
        }
        check("pointerStillWhileHeld", movesWhileHeld == 0 && g.activity == .grab(chosen: .left), "\(movesWhileHeld) moves, \(g.activity)")
        // the fist switched off: a fist is just a hand, the pointer follows it
        g = DeskDriver()
        var off: [Action] = []
        for k in 0..<60 { off += g.step(hand(false, fist: true, x: 0.5 - Double(k) * 0.004), does: click, now: Double(k) * frame) }
        check("fistOffMovesPointer", off.count == 60 && pulls(off).isEmpty, off.count)
        out["pass"] = ok
        return out
    }
}
