// Does this fingertip touch the desk? The decision everything else stands on, and the hardest one to make
// from a camera: a finger resting on the desk and one a centimetre above it look almost the same from most
// angles.
//
// What decides, in the order it is believed:
//
//   1. A HEIGHT, when the sensor has one (the phone's depth sensor, or a second phone looking along the
//      desk). A finger is down when its height falls to where that finger rests, and up when it rises
//      clearly above: two thresholds, so that it neither flickers nor sticks. Where it rests is learnt per
//      finger while it is down. The depth sampled near a tip can put it just below the desk plane.
//   2. A SOUND. The microphones hear an impact to a few milliseconds, where a 60 Hz camera sees it a frame
//      or two late and a smoothed height later still. A sound puts down the finger that was coming down
//      near the desk at that moment, at once, without waiting for the height to cross its threshold.
//   3. The sensor's own belief (`SurfaceTouch.contact`), when there is no height: a stand-in surface that
//      knows (the Mac's trackpad) says 1, and a camera with no depth says what little it can.
//
// With neither a height nor a belief, a sound alone can say that a finger LANDED (which one: the one that
// stopped most abruptly), but nothing says when it lifts: such a touch lasts `soundOnlyLength` and no
// longer. Taps and knocks work that way; a trackpad does not, and should not pretend to.
import Foundation
import simd

public struct ContactEstimator: Sendable {
    public struct Tuning: Sendable {
        /// Metres. In the guided session rest was near −2 mm. Most slides stayed below
        /// +6 mm, but even a hover dipped below zero. Land near +2 mm and lift at +7 mm.
        public var restHeight = -0.002
        public var downMargin = 0.004
        public var upMargin = 0.009
        /// Fraction of the error learnt per confirmed resting sample.
        public var restLearn = 0.025
        /// A frame with no height for a finger that had one lately (a hole in the depth map, the desk seen past
        /// the finger) says nothing: the finger stays as it was for this long.
        public var unknownHold = 0.20
        /// A sound belongs to a finger that landed within this long before it...
        public var soundClaim = 0.15
        /// ...or else puts down one that is coming down at least this fast (metres a second). A sound with no
        /// such finger creates no touch.
        public var soundFall = 0.05
        public var restRange = -0.006...0.030
        /// The height is low-passed at this rate before the thresholds see it (a depth map is noisy), Hz.
        public var heightCutoff = 5.0
        /// A sound puts a finger down if it is within this of its resting height...
        public var soundReach = 0.030
        /// ...and then holds it down this long whatever the height says (the smoothed height arrives late).
        public var soundHold = 0.09
        /// A sound counts when the detector is at least this sure it was an impact.
        public var soundConfidence = 0.5
        /// With no height at all: the sensor's belief puts a finger down above this, and up below `beliefUp`.
        public var beliefDown = 0.6
        public var beliefUp = 0.4
        /// With no height and no belief: how long a touch a sound made lasts.
        public var soundOnlyLength = 0.10
        /// The place's filter (one-euro): the cut-off at rest, Hz, and how fast it opens with speed (Hz per m/s).
        public var placeCutoff = 5.0
        public var placeBeta = 80.0
        /// A finger not seen for this long is gone (and up).
        public var lost = 0.12
        public init() {}
    }

    private struct State {
        var at: OneEuro2
        var height: Double?
        var fall = 0.0                    // metres a second, negative coming down
        var rest: Double
        var down = false
        var crossing = 0
        var settled = 0
        var lastLow = -Double.infinity
        var unsteadyUntil = -Double.infinity
        var downSince = -Double.infinity
        var heightSeen = -Double.infinity
        var heldUntil = -Double.infinity
        var speed = 0.0
        var peakSpeed = 0.0               // the fastest it has moved lately (decays)
        var seen: Double
    }

    public var tuning: Tuning
    private var states: [Int: State] = [:]
    // A hand can leave the picture between strokes. Forget its motion but keep its
    // calibration until the hub starts a new desk session.
    private var rests: [Int: Double] = [:]
    private var lastTime: Double?

    public init(tuning: Tuning = Tuning()) { self.tuning = tuning }

    /// The same touches with their place steadied, and `contact` and `isDown` decided.
    public mutating func step(time t: Double, touches: [SurfaceTouch], onsets: [SoundOnset] = []) -> [SurfaceTouch] {
        let dt = lastTime.map { min(max(t - $0, 1e-4), 0.1) } ?? 1.0 / 60
        lastTime = t
        states = states.filter { t - $0.value.seen <= tuning.lost }
        var out = touches

        // 1. each finger's own evidence
        for i in out.indices {
            let touch = out[i]
            var s = states[touch.id] ?? State(at: OneEuro2(cutoff: tuning.placeCutoff, beta: tuning.placeBeta), rest: rests[touch.id] ?? tuning.restHeight, seen: t)
            let wasDown = s.down
            let hadDepth = s.height != nil
            s.seen = t
            if let h = touch.height {
                let a = 1 - exp(-2 * .pi * tuning.heightCutoff * dt)
                // While hovering, one deep underestimate must not pull several filtered
                // samples below the landing threshold. Keep raw signed heights for learning.
                let sample = s.down ? h : max(h, s.rest)
                let smooth = s.height.map { $0 + (sample - $0) * a } ?? sample
                s.fall = s.height.map { ($0 == smooth ? s.fall * 0.8 : (smooth - $0) / dt) } ?? 0
                s.height = smooth
                s.heightSeen = t
                let down = s.rest + tuning.downMargin, up = s.rest + tuning.upMargin
                if s.down {
                    // A slide can crest just above the lift threshold for several frames.
                    // Give it 6 readings there, but let a clear rise of another 3 mm
                    // release quickly enough to separate two deliberate lifts.
                    s.crossing = h >= up ? s.crossing + 1 : 0
                    if s.crossing >= 2, smooth >= up, smooth >= up + 0.003 || s.crossing >= 6, t >= s.heldUntil {
                        s.down = false
                        s.crossing = 0
                        s.settled = 0
                        s.lastLow = -.infinity
                        s.unsteadyUntil = -.infinity
                    }
                } else {
                    // Hover repeatedly dips through the plane and bounces back up before
                    // contact. A shallow dip can last over 300 ms. After a bounce, wait
                    // for six readings at or below rest or 400 ms without another bounce.
                    // A clean approach can land in five readings even on a noisy slide.
                    if h <= down { s.lastLow = t }
                    if h >= up {
                        // A sustained lift ends the oscillation. Do not carry the hover
                        // penalty into a new approach after 300 ms clear of the desk.
                        s.unsteadyUntil = t - s.lastLow < 0.30 ? t + 0.40 : -.infinity
                    }
                    let unsteady = t < s.unsteadyUntil
                    let near = unsteady ? s.rest : s.rest + 0.001
                    s.settled = h <= min(down, near) ? s.settled + 1 : 0
                    s.crossing = smooth <= down && h < up ? s.crossing + 1 : 0
                    let ready = unsteady ? s.settled >= 6 : max(s.settled, s.crossing) >= 5
                    if ready, h <= down, smooth <= down {
                        s.down = true
                        s.downSince = t
                        s.crossing = 0
                    }
                }
                // Learn slowly in both directions, only in the original contact band.
                // A rising finger cannot walk the threshold up. Limit the influence of
                // a single noisy depth to 2 mm before applying the learning rate.
                if s.down, t >= s.heldUntil, h <= tuning.restHeight + tuning.downMargin, h <= down {
                    let error = min(0.002, max(-0.002, h - s.rest))
                    s.rest = min(max(s.rest + tuning.restLearn * error, tuning.restRange.lowerBound), tuning.restRange.upperBound)
                    rests[touch.id] = s.rest
                }
            } else if t - s.heightSeen <= tuning.unknownHold {
                // A hole cannot confirm rest or contradict a lift already in progress.
                s.settled = 0
            } else {
                s.height = nil
                s.crossing = 0
                s.settled = 0
                if s.down {
                    if t >= s.heldUntil, touch.contact <= tuning.beliefUp { s.down = false }
                } else if touch.contact >= tuning.beliefDown {
                    s.down = true
                    s.downSince = t
                }
            }
            // A landing starts here. The filtered approach from above can be several millimetres
            // behind it, enough to move a tap or put it in the neighbouring region.
            if s.down && !wasDown {
                s.at = OneEuro2(cutoff: tuning.placeCutoff, beta: tuning.placeBeta)
            }
            let was = s.at.value
            // Hysteresis keeps the button down on the way up. Neither the rising tip nor a ray
            // projected through a depth hole gives a reliable position on the desk during that time.
            let hold = s.down && hadDepth && (touch.height ?? .infinity) > s.rest + tuning.downMargin
            let at = hold ? (was ?? touch.at) : s.at.step(touch.at, dt: dt)
            let speed = was.map { simd_length(at - $0) / dt } ?? 0
            s.peakSpeed = max(speed, s.peakSpeed * exp(-dt / 0.08))
            s.speed = speed
            states[touch.id] = s
            out[i].at = at
        }

        // 2. what was heard. A knock is not a fingertip: it is placed by the hand that made it, elsewhere.
        for onset in onsets where onset.kind == .tap && onset.confidence >= tuning.soundConfidence {
            // The sound of a finger that has just been seen to land is that finger's: it confirms, and puts
            // nobody else down.
            if out.contains(where: { states[$0.id].map { $0.down && t - $0.downSince <= tuning.soundClaim } ?? false }) {
                continue
            }
            // Otherwise the picture is late: the finger that is coming down near the desk (with heights), or
            // the one that has just stopped hardest (without). A finger at rest is never put down by a sound.
            var best: (id: Int, score: Double)?
            for touch in out {
                guard let s = states[touch.id], !s.down else { continue }
                let score: Double
                if let h = s.height {
                    guard h <= s.rest + tuning.soundReach, s.fall <= -tuning.soundFall else { continue }
                    score = -s.fall + (s.rest + tuning.soundReach - h)
                } else {
                    guard s.peakSpeed - s.speed > 0.05 else { continue }
                    score = s.peakSpeed - s.speed
                }
                if best == nil || score > best!.score { best = (touch.id, score) }
            }
            guard let hit = best else { continue }
            states[hit.id]!.down = true
            states[hit.id]!.downSince = t
            states[hit.id]!.crossing = 0
            states[hit.id]!.heldUntil = t + (states[hit.id]!.height == nil ? tuning.soundOnlyLength : tuning.soundHold)
        }

        // 3. the decision, written into the touches
        for i in out.indices {
            guard let s = states[out[i].id] else { continue }
            out[i].isDown = s.down
            if let h = s.height {
                let middle = s.rest + (tuning.downMargin + tuning.upMargin) / 2
                let seen = 1 / (1 + exp((h - middle) / 0.003))
                out[i].contact = s.down ? max(seen, 0.6) : min(seen, 0.4)
            } else if touches[i].contact < tuning.beliefDown {
                out[i].contact = s.down ? max(touches[i].contact, 0.6) : touches[i].contact
            }
        }
        return out
    }

    /// Where finger `id` is taken to rest: what it has learnt.
    public func restHeight(of id: Int) -> Double? { states[id]?.rest ?? rests[id] }

    /// "Lay your hand flat on the desk": these fingers are resting now, and their heights are where they rest.
    public mutating func learnRest(from touches: [SurfaceTouch], time t: Double) {
        for touch in touches {
            guard let h = touch.height else { continue }
            var s = states[touch.id] ?? State(at: OneEuro2(cutoff: tuning.placeCutoff, beta: tuning.placeBeta), rest: tuning.restHeight, seen: t)
            s.rest = min(max(h, tuning.restRange.lowerBound), tuning.restRange.upperBound)
            rests[touch.id] = s.rest
            s.seen = t
            states[touch.id] = s
        }
    }
}

/// The one-euro filter on a place: steady at rest, quick when it moves.
struct OneEuro2: Sendable {
    var cutoff: Double
    var beta: Double
    private(set) var value: SIMD2<Double>?
    private var rate = SIMD2<Double>.zero

    init(cutoff: Double, beta: Double) { self.cutoff = cutoff; self.beta = beta }

    mutating func step(_ x: SIMD2<Double>, dt: Double) -> SIMD2<Double> {
        guard let was = value else { value = x; return x }
        func alpha(_ hz: Double) -> Double { 1 - exp(-2 * .pi * hz * dt) }
        rate += ((x - was) / dt - rate) * alpha(1.0)
        let now = was + (x - was) * alpha(cutoff + beta * simd_length(rate))
        value = now
        return now
    }
}
