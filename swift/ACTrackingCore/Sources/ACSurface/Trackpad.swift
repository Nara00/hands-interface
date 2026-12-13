// A rectangle of bare desk as a trackpad: what fingers on it mean, the way a Mac's own trackpad means it.
//
//   one finger moving        the pointer, faster the faster the finger goes
//   one finger lifting and landing nearby   a click, twice for a double click
//   tap, then touch and move a drag (the button is held until the finger lifts)
//   two fingers tapping      the secondary click
//   two fingers moving       a scroll that follows them, and carries on when they leave at speed
//   two fingers spreading    zoom
//   two fingers turning      rotate
//   three or four moving     a swipe: left, right, up or down, once per gesture
//   three or four tapping    a tap of that many fingers (for a mapping)
//
// The recogniser only says WHAT the fingers did, in the units a trackpad reports (points, ratios, radians).
// Turning that into events for the system is the application's business, and a recogniser fed by a script
// behaves exactly as one fed by a camera.
//
// It is given contacts: fingers the contact estimator has decided are down, in the trackpad's own
// coordinates (metres from its middle, x to the right, y away from the person). A finger that lifts simply
// stops being a contact. The desk also passes the visible tips so a lift can be followed through the air.
// The phone's 256 × 192 depth map can stay flat through several quick taps. Only a deliberate lift
// that the depth actually sees can click again while the finger otherwise rests on the desk.
//
// The numbers are first values: the pointer's and the scroll's speed were chosen against the size of a
// MacBook's trackpad and screen, the thresholds against a finger, and none against a hand on a desk seen by
// a camera. They are all in `Tuning` so that the first session can change them.
import Foundation
import simd

public enum TrackpadEvent: Equatable, Sendable {
    public enum ScrollPhase: String, Sendable { case began, changed, ended, momentumBegan, momentum, momentumEnded }
    public enum Phase: String, Sendable { case began, changed, ended }

    /// The pointer moved by this much: screen points, x to the right, y DOWN.
    case move(SIMD2<Double>)
    /// `clicks`: 1 for a click, 2 for the second of a double click.
    case button(Action.MouseButton, isDown: Bool, clicks: Int)
    /// What is under the pointer moves by this much: points, x to the right, y down (fingers going away from
    /// the person push the page up: a negative y).
    case scroll(SIMD2<Double>, ScrollPhase)
    /// The change of scale since the last event: 0.05 is five per cent bigger.
    case magnify(Double, Phase)
    /// The turn since the last event, radians, counter-clockwise as seen from above.
    case rotate(Double, Phase)
    case swipe(Direction, fingers: Int)
    case tap(fingers: Int)
}

public struct TrackpadRecognizer: Sendable {
    public struct Tuning: Sendable {
        // one finger
        /// Points of pointer per metre of finger, at a crawl. 3.5 points a millimetre: a slow stroke across
        /// 10 cm crosses 350 points.
        public var pointerGain = 3500.0
        /// The gain grows by one for every `accelSpeed` metres a second, up to `accelMax` more.
        public var accelSpeed = 0.115
        public var accelMax = 4.0
        /// The speed the gain goes by is averaged over about this long, so that one frame's jump (a camera's
        /// noise) is not multiplied by itself.
        public var accelTime = 0.05
        /// Play between the finger and the pointer, metres: a still finger's tremor (and a camera's noise)
        /// moves nothing.
        public var slack = 0.0008
        /// Metres before a short one-finger touch is clearly pointing. Keep the motion until then
        /// so a tap cannot walk the pointer off its target.
        public var pointerStart = 0.002
        /// Seconds without a sample before the next position needs a fresh anchor.
        public var maxGap = 0.12
        // taps
        public var tapTime = 0.25
        public var tapTravel = 0.006
        /// Seconds from a visible lift to a nearby landing, then time to let a stroke start.
        public var liftTime = 0.55
        public var landingDwell = 0.10
        /// A second tap this soon after the first, this near it, is a double click.
        public var doubleTapGap = 0.40
        public var doubleTapReach = 0.02
        /// A finger that lands this soon after a tap and then moves is a drag.
        public var dragGap = 0.25
        // two fingers
        /// What the two fingers must do before it is known which gesture it is: their middle sliding this
        /// far (scroll), their distance changing by this much (zoom), each going this far around their middle
        /// (rotate). The first to get there wins and holds until they lift.
        public var scrollStart = 0.004
        public var pinchStart = 0.008
        public var rotateStart = 0.008
        /// A scroll that starts this much more along one side than the other stays on that side.
        public var axisLock = 2.5
        public var scrollGain = 6000.0
        public var scrollAccelSpeed = 0.20
        public var scrollAccelMax = 2.0
        public var pinchGain = 1.0
        /// Momentum: it begins if the fingers left at this speed or more (points a second), dies away with
        /// this time constant, and ends below `coastStop`.
        public var coastMin = 250.0
        public var coastTime = 0.35
        public var coastStop = 25.0
        /// The release speed is the average over this long before the fingers left.
        public var coastWindow = 0.08
        /// Two fingers rarely leave on the same frame: the second may follow the first by this long and the
        /// page still carries on.
        public var liftGrace = 0.10
        // three and four fingers
        public var swipeTravel = 0.025
        public var swipeDominance = 1.5
        /// After a finger leaves a gesture of several, what the others do is ignored for this long.
        public var settle = 0.08
        public init() {}
    }

    public struct Contact: Equatable, Sendable {
        public var id: Int
        public var at: SIMD2<Double>
        public init(id: Int, at: SIMD2<Double>) { self.id = id; self.at = at }
    }

    public var tuning: Tuning

    private enum Two: Sendable { case undecided, scroll(lockX: Bool, lockY: Bool), magnify, rotate }
    private struct Pair: Sendable {
        var c0: SIMD2<Double>, s0: Double, a0: Double
        var c: SIMD2<Double>, s: Double, a: Double
        var mode = Two.undecided
    }

    private var last: [Int: SIMD2<Double>] = [:]
    private var landed: [Int: SIMD2<Double>] = [:]
    private var lastTime: Double?
    // the session: from the first finger down to the last one up
    private var sessionStart = 0.0
    private var peak = 0
    private var travel = 0.0
    private var acted = false
    private var swiped = false
    private var settleUntil = -Double.infinity
    // one finger
    private var followed: SIMD2<Double>?
    private var lastTap: (time: Double, at: SIMD2<Double>, clicks: Int)?
    private struct Lift: Sendable {
        var id: Int
        var at: SIMD2<Double>
        var time: Double
        var height: Double
        var confirmed = false
    }
    private var lift: Lift?
    private enum Landing { case ordinary, returned, clicked }
    private var landing = Landing.ordinary
    /// Hold the first movement of a possible tap. A drag must press before that movement is posted.
    private var undecided: SIMD2<Double>?
    private var mayDrag = false
    private var dragging = false
    // two fingers
    private var pair: Pair?
    private var scrolled: [(time: Double, by: SIMD2<Double>)] = []
    private var coast: (speed: SIMD2<Double>, fresh: Bool)?
    /// A scroll one finger has left, at the speed it had: if the other follows at once, the page carries on.
    private var leaving: (speed: SIMD2<Double>, time: Double)?
    private var pace = 0.0
    // three and more
    private var manyFrom: SIMD2<Double>?

    public init(tuning: Tuning = Tuning()) { self.tuning = tuning }

    /// Nothing is in progress: no finger down, no momentum running, no tap waiting for its second.
    public var isIdle: Bool { last.isEmpty && coast == nil }

    /// A discontinuity ends outstanding presses and phases without inventing a tap or a fling.
    mutating func cancel() -> [TrackpadEvent] {
        var out: [TrackpadEvent] = []
        if dragging { out.append(.button(.left, isDown: false, clicks: 1)) }
        if coast != nil { out.append(.scroll(.zero, .momentumEnded)) }
        scrolled = []
        endPair(time: lastTime ?? 0, lifted: false, into: &out)
        self = TrackpadRecognizer(tuning: tuning)
        return out
    }

    public mutating func step(time t: Double, contacts: [Contact]) -> [TrackpadEvent] {
        step(time: t, contacts: contacts, touches: [])
    }

    mutating func step(time t: Double, contacts given: [Contact], touches: [SurfaceTouch]) -> [TrackpadEvent] {
        if let lastTime, t <= lastTime { return [] }
        var out: [TrackpadEvent] = []
        // Another finger cannot take over a held button or begin a scroll during the drag.
        let contacts = dragging ? given.filter { last[$0.id] != nil } : given.sorted { $0.id < $1.id }
        let dt = lastTime.map { max(t - $0, 1e-4) } ?? 1.0 / 60
        // A packet slot can change hands. A jump of over 35 mm at more than 2 m/s is a
        // discontinuity, far beyond the speed at which pointer acceleration saturates.
        let jumped = contacts.contains { c in
            guard let p = last[c.id] else { return false }
            return simd_distance(c.at, p) > max(0.035, 2 * dt)
        }
        // A replacement finger cannot finish the previous finger's click or start its drag.
        let replaced = last.count == 1 && contacts.count == 1 && last[contacts[0].id] == nil
        let interrupted = jumped || replaced || (dt > tuning.maxGap && !isIdle)
        if interrupted { out = cancel() }
        lastTime = t
        let ids = Set(contacts.map(\.id)), before = Set(last.keys)
        let n = contacts.count
        let middle = n > 0 ? contacts.reduce(SIMD2<Double>.zero) { $0 + $1.at } / Double(n) : .zero

        // ContactEstimator has already seen at least two readings over this finger's
        // learned lift threshold. Confirm one more in air. Losing the tip, even while
        // the pad is empty, breaks the link between lifting and returning.
        if let rise = lift {
            if dt <= tuning.maxGap, t - rise.time <= tuning.liftTime,
               let tip = touches.first(where: { $0.id == rise.id }), let h = tip.height, !tip.isDown || n > 0 {
                if !rise.confirmed, n == 0 {
                    lift?.height = min(rise.height, h)
                    lift?.confirmed = true
                }
            } else {
                lift = nil
                lastTap = nil
            }
        }
        if n == 0, peak == 1, !dragging, let (id, at) = last.first,
           let h = touches.first(where: { $0.id == id && !$0.isDown })?.height {
            lift = Lift(id: id, at: at, time: t, height: h)
        }

        // a finger landing stops a page that was coasting
        if coast != nil, n > 0 {
            out.append(.scroll(.zero, .momentumEnded))
            coast = nil
        }

        if before.isEmpty, n > 0 {
            sessionStart = t; peak = 0; travel = 0; acted = interrupted; swiped = false; settleUntil = -.infinity
            leaving = nil; pace = 0
            undecided = n == 1 && !interrupted ? .zero : nil
            landing = .ordinary
            if n == 1, let rise = lift {
                // Require a 6 mm fall. Compare places only on the desk. In air the tip
                // can be several millimetres off even when lifted straight up.
                if rise.confirmed, rise.id == contacts[0].id, simd_distance(middle, rise.at) <= tuning.tapTravel,
                   let h = touches.first(where: { $0.id == rise.id })?.height, rise.height - h >= 0.006 {
                    landing = .returned
                } else {
                    // This cannot click, but a previous tap can still start a drag
                    // when the same finger comes back and immediately moves.
                    acted = true
                    if rise.id != contacts[0].id { lastTap = nil }
                }
            }
            mayDrag = n == 1 && lastTap.map { tap in
                let gap = t - (lift?.time ?? tap.time)
                return gap <= tuning.dragGap && (lift == nil || t - tap.time <= tuning.doubleTapGap)
                    && simd_distance(contacts[0].at, tap.at) <= tuning.doubleTapReach
            } == true
            lift = nil
        }
        for c in contacts where landed[c.id] == nil { landed[c.id] = c.at }
        peak = max(peak, n)
        for c in contacts { travel = max(travel, simd_distance(c.at, landed[c.id] ?? c.at)) }

        if ids != before {
            // whatever the fingers that were there were doing is over; the ones here now start afresh
            endPair(time: t, lifted: n == 0, into: &out)
            manyFrom = nil
            followed = n == 1 ? contacts[0].at : nil
            if n > 0, n < before.count { settleUntil = t + tuning.settle }
            if n >= 2 { undecided = nil; landing = .ordinary }
            if n == 2 { pair = pairOf(contacts) }
            if n >= 3 { manyFrom = middle }
            if n == 0 { endSession(time: t, into: &out) }
        } else if n == 1 {
            if landing == .returned, !touches.contains(where: { $0.id == contacts[0].id && $0.height != nil }) {
                landing = .ordinary
                acted = true
                mayDrag = false
            }
            one(contacts[0].at, time: t, dt: dt, into: &out)
        } else if n == 2 {
            two(contacts, time: t, dt: dt, into: &out)
        } else if n >= 3, let from = manyFrom, !swiped, t >= settleUntil {
            let d = middle - from
            if simd_length(d) >= tuning.swipeTravel {
                var way: Direction?
                if abs(d.x) >= abs(d.y) * tuning.swipeDominance { way = d.x > 0 ? .right : .left }
                else if abs(d.y) >= abs(d.x) * tuning.swipeDominance { way = d.y > 0 ? .up : .down }
                if let way {
                    out.append(.swipe(way, fingers: n))
                    swiped = true; acted = true
                }
            }
        }

        // the page carrying on by itself
        if n == 0, var c = coast {
            let decay = exp(-dt / tuning.coastTime)
            let by = c.speed * (tuning.coastTime * (1 - decay))
            c.speed *= decay
            if simd_length(c.speed) < tuning.coastStop {
                out.append(.scroll(.zero, .momentumEnded))
                coast = nil
            } else {
                out.append(.scroll(by, c.fresh ? .momentumBegan : .momentum))
                c.fresh = false
                coast = c
            }
        }

        last = Dictionary(uniqueKeysWithValues: contacts.map { ($0.id, $0.at) })
        landed = landed.filter { ids.contains($0.key) }
        return out
    }

    // MARK: one finger

    private mutating func one(_ p: SIMD2<Double>, time t: Double, dt: Double, into out: inout [TrackpadEvent]) {
        let was = followed ?? p
        var f = was
        let off = p - f, far = simd_length(off)
        if far > tuning.slack { f += off * ((far - tuning.slack) / far) }
        followed = f
        let d = f - was
        // Use the average filtered speed during this interval. Using its final value for the
        // whole distance gave a larger acceleration boost to the same stroke at lower rates.
        let tau = max(tuning.accelTime, 1e-3)
        let speed = simd_length(d) / dt
        let change = (speed - pace) * (1 - exp(-dt / tau))
        let average = speed - change * tau / dt
        pace += change
        if t >= settleUntil, d != .zero {
            let by = SIMD2(d.x, -d.y) * tuning.pointerGain * (1 + min(average / tuning.accelSpeed, tuning.accelMax))
            if undecided != nil { undecided! += by } else { out.append(.move(by)); acted = true }
        }
        // A quiet return clicks without waiting for another lift. Keep the opening
        // motion buffered until it is clear whether this is pointing or a drag.
        let pointing = travel > min(tuning.pointerStart, tuning.tapTravel)
        if landing == .returned, undecided != nil, !pointing, t - sessionStart >= tuning.landingDwell,
           travel <= tuning.slack || t - sessionStart >= tuning.tapTime {
            click(at: p, time: sessionStart, into: &out)
            landing = .clicked
            mayDrag = false
            undecided = .zero
        }
        if let kept = undecided, pointing || t - sessionStart > tuning.tapTime {
            if mayDrag && pointing {
                out.append(.button(.left, isDown: true, clicks: 1))
                dragging = true
            }
            if kept != .zero { out.append(.move(kept)) }
            undecided = nil
            acted = true
        }
    }

    // MARK: two fingers

    private func pairOf(_ c: [Contact]) -> Pair {
        let d = c[1].at - c[0].at
        let m = (c[0].at + c[1].at) / 2, s = simd_length(d), a = atan2(d.y, d.x)
        return Pair(c0: m, s0: s, a0: a, c: m, s: s, a: a)
    }

    private static func turn(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
        return d
    }

    private mutating func two(_ contacts: [Contact], time t: Double, dt: Double, into out: inout [TrackpadEvent]) {
        let now = pairOf(contacts)
        guard var g = pair else { pair = now; return }
        switch g.mode {
        case .undecided:
            let moved = now.c - g.c0
            let slide = simd_length(moved) / tuning.scrollStart
            let spread = abs(now.s - g.s0) / tuning.pinchStart
            let around = abs(Self.turn(from: g.a0, to: now.a)) * (g.s0 / 2) / tuning.rotateStart
            let most = max(slide, spread, around)
            if most >= 1, t >= settleUntil {
                acted = true
                if most == slide {
                    g.mode = .scroll(lockX: abs(moved.y) >= abs(moved.x) * tuning.axisLock, lockY: abs(moved.x) >= abs(moved.y) * tuning.axisLock)
                    scrolled = []
                    out.append(.scroll(.zero, .began))
                    // Only the first scrollStart metres chose the gesture. A fast packet can
                    // already be well past that point, even when this is the entire stroke.
                    scroll(moved * (1 - 1 / slide), velocity: (now.c - g.c) / dt, mode: g.mode, time: t, into: &out)
                } else if most == spread {
                    g.mode = .magnify
                    out.append(.magnify(0, .began))
                } else {
                    g.mode = .rotate
                    out.append(.rotate(0, .began))
                }
                g.s = now.s; g.a = now.a
            }
            g.c = now.c
        case .scroll:
            let d = now.c - g.c
            scroll(d, velocity: d / dt, mode: g.mode, time: t, into: &out)
            g.c = now.c
        case .magnify:
            let m = (now.s - g.s) / max(g.s0, 0.01) * tuning.pinchGain
            g.s = now.s
            if m != 0 { out.append(.magnify(m, .changed)) }
        case .rotate:
            let r = Self.turn(from: g.a, to: now.a)
            g.a = now.a
            if r != 0 { out.append(.rotate(r, .changed)) }
        }
        pair = g
    }

    private mutating func scroll(_ d: SIMD2<Double>, velocity: SIMD2<Double>, mode: Two, time t: Double, into out: inout [TrackpadEvent]) {
        guard case .scroll(let lockX, let lockY) = mode else { return }
        let axis = SIMD2<Double>(lockX ? 0 : 1, lockY ? 0 : -1)
        let speed = simd_length(velocity * axis)
        let by = d * axis * tuning.scrollGain * (1 + min(speed / tuning.scrollAccelSpeed, tuning.scrollAccelMax))
        if by != .zero { out.append(.scroll(by, .changed)) }
        scrolled.append((t, by))
        scrolled.removeAll { t - $0.time > tuning.coastWindow }
    }

    private mutating func endPair(time t: Double, lifted: Bool, into out: inout [TrackpadEvent]) {
        guard let g = pair else { return }
        pair = nil
        switch g.mode {
        case .undecided:
            break
        case .scroll:
            out.append(.scroll(.zero, .ended))
            // both fingers gone at speed: the page carries on. One staying behind holds it.
            let recent = scrolled.filter { t - $0.time <= tuning.coastWindow }
            if let first = recent.first, recent.count >= 2 {
                let speed = recent.reduce(SIMD2<Double>.zero) { $0 + $1.by } / max(t - first.time, 1.0 / 240)
                if simd_length(speed) >= tuning.coastMin {
                    if lifted { coast = (speed, true) } else { leaving = (speed, t) }
                }
            }
            scrolled = []
        case .magnify:
            out.append(.magnify(0, .ended))
        case .rotate:
            out.append(.rotate(0, .ended))
        }
    }

    // MARK: the last finger up

    private mutating func click(at: SIMD2<Double>, time t: Double, into out: inout [TrackpadEvent]) {
        var clicks = 1
        if let tap = lastTap, t - tap.time <= tuning.doubleTapGap, simd_distance(at, tap.at) <= tuning.doubleTapReach { clicks = tap.clicks + 1 }
        out.append(.button(.left, isDown: true, clicks: clicks))
        out.append(.button(.left, isDown: false, clicks: clicks))
        lastTap = (t, at, clicks)
    }

    private mutating func endSession(time t: Double, into out: inout [TrackpadEvent]) {
        defer { undecided = nil; followed = nil; leaving = nil }
        if let l = leaving, t - l.time <= tuning.liftGrace { coast = (l.speed, true) }
        if dragging {
            out.append(.button(.left, isDown: false, clicks: 1))
            dragging = false
            lastTap = nil
            return
        }
        if landing == .clicked {
            if travel > min(tuning.pointerStart, tuning.tapTravel) { lastTap = nil }
            return
        }
        guard !acted, t - sessionStart <= tuning.tapTime, travel <= tuning.tapTravel else {
            lastTap = nil
            return
        }
        // where the tap was: where its finger had been on the frame before it lifted
        let at = last.count == 1 ? last.first!.value : .zero
        switch peak {
        case 1:
            click(at: at, time: landing == .returned ? sessionStart : t, into: &out)
        case 2:
            out.append(.button(.right, isDown: true, clicks: 1))
            out.append(.button(.right, isDown: false, clicks: 1))
            lastTap = nil
        default:
            out.append(.tap(fingers: peak))
            lastTap = nil
        }
    }
}
