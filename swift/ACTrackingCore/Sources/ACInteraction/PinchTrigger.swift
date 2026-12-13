import Foundation

/// What the pinch rule reads from one hand on one frame. Lengths are in hand sizes (`HandGeometry.palmSize`)
/// unless stated, so they mean the same at any distance from the camera.
public struct PinchFeatures: Sendable {
    /// Thumb tip to index tip.
    public var aperture: Float
    /// Index tip to wrist over index knuckle to wrist: about 1.4 to 1.7 for an index finger that reaches
    /// out to the thumb, 0.8 to 1.2 when it is folded into a fist.
    public var indexExtension: Float
    /// How many of the middle, ring and little fingers are extended.
    public var extendedOuterFingers: Int
    /// Index tip to middle tip.
    public var indexToMiddle: Float
    /// Thumb tip in the palm's own frame (origin at the index knuckle, first axis toward the little
    /// finger's knuckle): where the thumb is relative to the hand, whatever the hand is doing.
    public var thumb: SIMD2<Float>
    /// Hand size in pixels.
    public var palmSize: Float
    /// The palm centre and both pinching fingertips are inside the image.
    public var inView: Bool

    public init(aperture: Float, indexExtension: Float = 1.5, extendedOuterFingers: Int = 3, indexToMiddle: Float = 0.6,
                thumb: SIMD2<Float> = SIMD2(0, 0), palmSize: Float = 300, inView: Bool = true) {
        self.aperture = aperture; self.indexExtension = indexExtension; self.extendedOuterFingers = extendedOuterFingers
        self.indexToMiddle = indexToMiddle; self.thumb = thumb; self.palmSize = palmSize; self.inView = inView
    }
}

extension HandGeometry {
    public var indexExtension: Float {
        d(Landmark.indexTip, Landmark.wrist) / max(d(Landmark.indexMCP, Landmark.wrist), 1e-6)
    }

    public var indexToMiddle: Float { d(Landmark.indexTip, Landmark.middleTip) / max(palmSize, 1e-6) }

    public var thumbInPalmFrame: SIMD2<Float> {
        let origin = points[Landmark.indexMCP]
        var ex = points[Landmark.pinkyMCP] - origin
        ex /= max((ex * ex).sum().squareRoot(), 1e-6)
        let ey = SIMD2(-ex.y, ex.x)
        let r = points[Landmark.thumbTip] - origin
        return SIMD2((r * ex).sum(), (r * ey).sum()) / max(palmSize, 1e-6)
    }

    public func pinchFeatures(imageWidth: Int, imageHeight: Int) -> PinchFeatures {
        PinchFeatures(aperture: pinchAperture, indexExtension: indexExtension, extendedOuterFingers: extendedOuterFingers,
                      indexToMiddle: indexToMiddle, thumb: thumbInPalmFrame, palmSize: palmSize,
                      inView: pinchIsInView(imageWidth: imageWidth, imageHeight: imageHeight))
    }
}

/// Pinch rule 2. Rule 1 (`PinchDetector`) left a pinch only above an aperture of 0.70, so opening the fingers a
/// little did not let go: on take `demo3d-a` it counted 1 of 6 small releases, and on take `air-v1-a` (recorded
/// after rule 1 was frozen) one "pinch" 4.3 s long swallowed ten fast ones. This rule leaves at 0.32. Everything
/// else in it exists because thresholds that tight would otherwise cut a held pinch in pieces, or click on a fist.
/// Measured on the four scripted takes with both trackers (ledger K-1); all values PROVISIONAL, one person's
/// hands in two kinds of light.
///
/// * **Enter**: below `deep` at once; below `enter` only after `dwell` seconds there. A hand opening out of a fist
///   passes through 0.24 for 17 ms; a fast pinch goes on to 0.15 to 0.20.
/// * **Leave**: above `leave` for `hold` seconds. The end is dated back to the first sample above `leave`.
/// * **Not again at once**: after a release, no new pinch for `refractory` seconds.
/// * **Fist**: no pinch begins while no outer finger is extended AND the index finger is folded (extension below
///   `fistIndex`). Outer fingers folded with the index reaching out is a pinch with curled fingers, and counts
///   (rule 1 refused all six on `air-v1-a`). A pinch followed within `cancelWindow` by a folded index and no
///   outer finger was a fist closing through the thresholds: it ends as cancelled, so nothing is clicked.
/// * **Unsteady hand**: no pinch begins until the hand has been followed for `sizeRateSpan` seconds, nor while
///   its apparent size has varied in that time by more than `maxSizeRate` allows (relative, per second). A
///   skeleton shrinks as the hand leaves through the edge of the image, and the short-lived false hands the
///   tracker reports beside a fast-moving one change size from frame to frame (85 to 159 px in 60 ms on take
///   `demo3d-a`, where two of them pinched).
/// * **Hidden index finger**: when the thumb covers the index fingertip the tracker sometimes draws the index
///   finger straight, on top of the middle finger, for 25 ms to 0.8 s, and the aperture jumps to 0.4 to 1.0 in
///   one or two frames. That is not a release. It looks like one in every number but the thumb's: in the glitch
///   the thumb stays where it was (moved at most 0.16 hand sizes in the palm's frame, 26 episodes), while in
///   the real fast releases seen the thumb passed `thumbStill` (0.25) 29 to 96 ms after the jump, and one was
///   settled by the index tip showing up apart after 113 ms (8 episodes, most of them throws). So a pinch is
///   held through a jump (`gateJump`, aperture per second) that puts the index tip next to the middle tip
///   (`gateMerged`) with the thumb still (`thumbStill`), until the aperture comes back, the thumb moves, the
///   index tip is clearly apart from the middle tip (`gateClear` for `hold` seconds), or `gateTimeout`.
///   All of this is what four takes of one person showed, judged by the author on video without a record of
///   the gate's reasons per episode (ledger R-4, R-5); "the thumb covers the fingertip" is how it looks, not
///   something measured. A release in which only the index finger moves is held until the finger is seen
///   apart; a doubt that keeps coming back under `leave` for a sample starts again each time.
///
/// * **Fingertips not seen** (review 06, finding 3; review 07, findings 1, 2 and 8): a pinch is watched only on
///   samples whose fingertips can be used (in the image, finite). Time counts as watched between two such
///   samples no farther apart than `maxGap` with no unusable sample between them, so a pinch is not past
///   being taken back (`isProvisional`) because time went by while nobody saw it. A pinch last watched more
///   than `maxBlind` ago is over, whatever the sample that finds it so shows (`Event.unseen`: nothing is
///   clicked), however fresh the palm is: nothing is held by fingers nobody can see. Watched, for this
///   deadline, is a usable sample with another no more than `maxGap` before it: one closed-looking sample
///   now and then does not keep a pinch alive, while fingertips flickering at the edge of the image do. And a pinch
///   not yet past being taken back, last seen closed and found open after more than `maxGap` unseen, never
///   commits (it stays provisional from that sample on) and ends the same way unless the fingers are seen
///   closed again for `hold` seconds: neither its holding nor its release was seen, so it is not a click.
///   After any ending of this kind the hand must be seen open past `arm` before it pinches again.
/// * **Slow streams and missing packets**: all of the above needs usable samples less than `maxGap` apart,
///   and a hand must be seen steady on `minSizeSamples` samples spanning `sizeRateSpan` before it can pinch.
///   At 20 samples per second nothing begins; 25 per second is the slowest rate tested (with 30 and 240). A
///   stream that slows down under a held pinch stops earning time watched, and the pinch is over `maxBlind`
///   after it was last watched: such a stream grabs and lets go, and never clicks. That is the intended
///   failure, not a supported way of working. The caller passes nil for every packet that came WITHOUT the
///   hand (`InteractionEngine` does): such a packet between two usable samples is an interruption like an
///   unusable sample, however close the two are, and the deadline is tested on it.
/// * **The release grace**: an opening seen on both sides of a gap of at most `releaseGap` is an opening (the
///   fingers were seen apart before it and after it), also on a pinch not yet past being taken back; that is
///   a release, and so a click. Only a pinch last seen CLOSED and found open after more than `maxGap` is not.
///
/// Known limits: fingertips brought close together without touching (how close was not measured) read as a pinch (4 of 5 on
/// `air-v1-a`; the landmarks at a real fast pinch are just as far apart). Pinches with the palm turned up are
/// mostly missed (1 or 2 of 4), because the fingertips are behind the hand.
public struct PinchTrigger: Sendable {
    public struct Parameters: Sendable {
        public var enter: Float = 0.25
        public var deep: Float = 0.20
        public var dwell = 0.02
        public var leave: Float = 0.32
        public var hold = 0.02
        /// A hand must have been seen at least this open before its first pinch (and after a cancelled one).
        public var arm: Float = 0.5
        public var requireArming = true
        public var refractory = 0.10
        /// The index finger must reach out at least this far for a pinch to begin at all.
        public var indexCurl: Float = 1.08
        public var fistIndex: Float = 1.30
        public var cancelIndex: Float = 1.15
        public var cancelWindow = 0.15
        public var maxSizeRate: Float = 3.0
        /// The size change is measured over this long.
        public var sizeRateSpan = 0.05
        public var gate = true
        public var gateJump: Float = 25
        public var gateMerged: Float = 0.30
        public var gateClear: Float = 0.38
        public var gateTimeout = 1.0
        public var thumbStill: Float = 0.25
        /// Time constant with which the thumb's resting place is followed while the fingers are together.
        public var thumbRestTau = 0.03
        public var requireInView = true
        /// A held pinch ends, as not seen, when no sample with usable fingertips has come for this long
        /// (0: never). PROVISIONAL, not measured: long enough for a hand to brush the edge of the image
        /// during a drag, short enough that a button is not held by a hand nobody is watching.
        public var maxBlind = 0.3
        /// Observations farther apart than this do not add up toward starting a pinch or clearing a doubt: a
        /// dwell or a clearance must be seen, not assumed across a gap in the stream.
        public var maxGap = 0.05
        /// Letting go is the exception: fingers seen open before a gap up to this long and open again after
        /// it have let go, dated at the first of those samples. A hand thrown fast goes unseen for a moment
        /// just as the fingers open (take demo3d-a, 319.6 s: open on two frames, unseen for 79 ms); making it
        /// wait for 20 ms of unbroken sight reported that release 133 ms late and 28 degrees off.
        public var releaseGap = 0.1
        /// The jump is read between two consecutive samples, so it means something only when they are close
        /// together. Farther apart than this (under about 100 samples per second) no jump is ever seen and
        /// the gate stays out of the way: at 30 frames per second a fault and a fast opening look the same.
        public var gateMaxSampleGap = 0.0105
        /// A doubt that lasted longer than this is not dated back to the jump when it ends: the fingers may
        /// have opened later, during the doubt. The eight real releases seen through a doubt on the recorded
        /// takes (one person) were resolved within 29 to 134 ms, and dating the slowest of them at its end
        /// instead of at the jump turned a backward throw from 39 to 67 degrees off; one that ended after
        /// 125 ms was a fault during a drag. No value separates the two: this is the length of the window
        /// the release velocity is read from.
        public var gateBackdateLimit = 0.15
        /// The steadiness test needs at least this many samples, no two of them farther apart than `maxGap`,
        /// covering its span (three is what a 30 per second stream gives).
        public var minSizeSamples = 3
        public init() {}
    }

    public struct Event: Sendable, Equatable {
        public var phase: PinchPhase
        /// On `.ended`: the pinch turned out to be a fist closing. Nothing should be clicked or dropped.
        public var cancelled = false
        /// On `.ended`: the fingertips were not seen (see the type's note on fingertips not seen). Not a fist,
        /// and not a release anybody saw: nothing should be clicked; what was held is let go where it is.
        public var unseen = false
        /// On `.began` and `.ended`: when it happened on the caller's clock. A pinch that had to wait `dwell`
        /// began when the aperture first went under `enter`; a release happened when it first went over `leave`.
        public var time: Double?
        public init(_ phase: PinchPhase, cancelled: Bool = false, unseen: Bool = false, time: Double? = nil) {
            self.phase = phase; self.cancelled = cancelled; self.unseen = unseen; self.time = time
        }
    }

    public var parameters: Parameters
    public private(set) var isPinching = false
    public private(set) var isArmed = false
    /// The pinch is being held through what looks like the hidden-index glitch.
    public var isSuspect: Bool { suspectSince != nil }
    /// The pinch has been watched for less than `cancelWindow` and can still be taken back as a fist. Anything
    /// that cannot be undone (a click on the desktop, a command) should wait until this is false or the pinch
    /// has ended without being cancelled.
    public var isProvisional: Bool { isPinching && (watched <= parameters.cancelWindow || openedUnseen) }
    /// While a pinch is held: the time past which it ends as not seen if its fingers are not watched again
    /// (`maxBlind` after they last were). Nil while nothing is held, or when there is no such deadline.
    public var blindDeadline: Double? {
        guard isPinching, parameters.maxBlind > 0, let last = lastWatched else { return nil }
        return last + parameters.maxBlind
    }

    private var lastObserved: Double?
    private var hasReopened = false
    private var releasedAt: Double?
    private var belowSince: Double?
    private var beganAt = 0.0
    /// How long this pinch has been watched: the time between samples that could be used, where they were no
    /// farther apart than `maxGap`.
    private var watched = 0.0
    /// The fingers were found open after a stretch unseen, on a pinch not yet past being taken back. While
    /// this is set the pinch cannot commit.
    private var openedUnseen = false
    /// Since when the fingers have been seen closed again, without a break, after that.
    private var closedAgainSince: Double?
    /// A sample that could not be used has come since the last one that could.
    private var sawUnusable = false
    /// The last usable sample of this pinch that had another no more than `maxGap` before it (or its beginning).
    private var lastWatched: Double?
    private var aboveSince: Double?
    private var suspectSince: Double?
    private var clearSince: Double?
    private var maxRate: Float = 0
    private var minMerge = Float.greatestFiniteMagnitude
    private var previous: (t: Double, a: Float)?
    private var thumbRest = SIMD2<Float>(0, 0)
    private var sizes: [(t: Double, logSize: Float)] = []

    public init(parameters: Parameters = Parameters()) { self.parameters = parameters }

    public mutating func reset() { self = PinchTrigger(parameters: parameters) }

    /// How much the hand's apparent size varied over the last `sizeRateSpan` seconds, as a relative rate per
    /// second (spread of the logarithm over the span); nil until that much history exists.
    private mutating func sizeRate(_ size: Float, at t: Double) -> Float? {
        guard size.isFinite, size > 0 else { return nil }
        // the history must be unbroken: sizes from before a gap say nothing about the hand that came back
        if let last = sizes.last, t - last.t > parameters.maxGap { sizes.removeAll(keepingCapacity: true) }
        sizes.append((t, log(size)))
        // keep from the newest sample that is at least one span old (1 ms of tolerance for uneven frame times)
        guard let k = sizes.lastIndex(where: { $0.t <= t - parameters.sizeRateSpan + 0.001 }) else { return nil }
        if k > 0 { sizes.removeFirst(k) }
        guard sizes.count >= parameters.minSizeSamples else { return nil }
        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        for s in sizes { lo = min(lo, s.logSize); hi = max(hi, s.logSize) }
        return (hi - lo) / Float(max(parameters.sizeRateSpan, 1e-4))
    }

    /// `features` nil (hand missing on this frame) holds the state: the caller decides when a hand that is no
    /// longer seen has gone (`InteractionEngine` forgets it after `maxMissedSeconds`). `time` in seconds, on a
    /// clock that only moves forward; a sample that is not later than the previous one is ignored.
    public mutating func update(_ features: PinchFeatures?, time t: Double) -> Event {
        guard t.isFinite else { return Event(isPinching ? .held : .idle) }
        if let last = lastObserved, t <= last { return Event(isPinching ? .held : .idle) }
        let p = parameters
        // While a pinch is held, a hand whose fingertips are outside the image is like a hand not seen: where
        // the tracker draws fingers it cannot see says nothing about them, so such a sample neither lets go,
        // nor takes the pinch back as a fist, nor counts as time the pinch was watched (`isProvisional`).
        // But nothing is held for long by fingers nobody can see.
        let usable = features.map { $0.aperture.isFinite && !(isPinching && p.requireInView && !$0.inView) } ?? false
        // The deadline comes before anything this sample shows: a pinch nobody has watched for `maxBlind` is
        // over, whether the sample that finds it so can be used or not (a usable one arriving just after the
        // deadline used to keep the pinch alive, so that one closed-looking sample every 0.29 s held it for ever).
        if isPinching, p.maxBlind > 0, let last = lastWatched, t - last > p.maxBlind {
            end(at: t)
            isArmed = false; hasReopened = false
            if usable { lastObserved = t }
            sawUnusable = !usable
            return Event(.ended, unseen: true, time: t)
        }
        guard usable, let f = features else {
            sawUnusable = true
            return Event(isPinching ? .held : .idle)
        }
        let a = f.aperture
        let unseen = lastObserved.map { t - $0 } ?? 0
        let gap = unseen > p.maxGap
        // nothing counts as watched across a sample that could not be used, however close its neighbours
        let interrupted = sawUnusable
        sawUnusable = false
        lastObserved = t
        let growth = sizeRate(f.palmSize, at: t)
        let inView = f.inView || !p.requireInView
        let steady = inView && (p.maxSizeRate <= 0 || (growth.map { $0 <= p.maxSizeRate } ?? false))

        if !isPinching {
            // only a hand that is seen whole can arm: the skeleton of a hand at the edge can look open
            if a > p.arm, inView { isArmed = true }
            if a > p.leave, inView { hasReopened = true }
            // closed on both sides of a hole is not closed through it: the dwell starts again after a gap, and
            // after any packet that came without the hand or with fingers that could not be used, however
            // short (review 09, finding 2: two samples 25 ms apart with empty packets between them began a
            // pinch and dated it, and the time it was watched, from the first)
            if gap || interrupted { belowSince = nil }
            let again = (isArmed || !p.requireArming) && (releasedAt.map { t - $0 >= p.refractory && hasReopened } ?? true)
            let fist = f.extendedOuterFingers == 0 && f.indexExtension < p.fistIndex
            guard a < p.enter, again, f.indexExtension > p.indexCurl, !fist, steady else { belowSince = nil; return Event(.idle) }
            let since = belowSince ?? t
            belowSince = since
            guard a < p.deep || p.dwell <= 0 || t - since >= p.dwell else { return Event(.idle) }
            isPinching = true; beganAt = since; belowSince = nil; watched = t - since; openedUnseen = false; closedAgainSince = nil
            lastWatched = t
            aboveSince = nil; suspectSince = nil; clearSince = nil; maxRate = 0; minMerge = .greatestFiniteMagnitude
            previous = (t, a); thumbRest = f.thumb
            return Event(.began, time: since)
        }

        let wasProvisional = watched <= p.cancelWindow
        if !gap { lastWatched = t }
        if !gap, !interrupted { watched += unseen }
        // (the window is time watched: a fist that closed while the hand was not seen is still taken back)
        if watched <= p.cancelWindow, f.extendedOuterFingers == 0, f.indexExtension < p.cancelIndex {
            end(at: t)
            isArmed = false; hasReopened = false
            return Event(.ended, cancelled: true, time: t)
        }
        let dt = previous.map { t - $0.t } ?? 0
        let rate: Float = previous.map { t - $0.t <= p.gateMaxSampleGap ? (a - $0.a) / Float(max(t - $0.t, 1e-4)) : 0 } ?? 0
        previous = (t, a)
        // what was seen before a gap does not count toward the clearance, nor, past `releaseGap`, toward the hold
        // (the same for a packet that could not be used: two clear samples around a hole are not a clear stretch)
        if gap || interrupted { clearSince = nil }
        // last seen together, found apart after a stretch unseen, and never watched long enough to count: see
        // the type's note. From here on this pinch does not commit.
        if unseen > p.maxGap, a > p.leave, wasProvisional, aboveSince == nil { openedUnseen = true; closedAgainSince = nil }
        if unseen > p.releaseGap { aboveSince = nil; maxRate = 0; minMerge = .greatestFiniteMagnitude }

        if a <= p.leave {
            // ...unless the fingers are seen together again, and for longer than one sample
            if openedUnseen {
                if gap || interrupted { closedAgainSince = nil }
                let since = closedAgainSince ?? t
                closedAgainSince = since
                if t - since >= p.hold { openedUnseen = false; closedAgainSince = nil }
            }
            aboveSince = nil; suspectSince = nil; clearSince = nil; maxRate = 0; minMerge = .greatestFiniteMagnitude
            thumbRest += (f.thumb - thumbRest) * Float(min(1, max(dt, 0) / max(p.thumbRestTau, 1e-6)))
            return Event(.held)
        }
        closedAgainSince = nil
        let v = f.thumb - thumbRest
        let moved = (v * v).sum().squareRoot()
        let since: Double
        if let s = aboveSince {
            since = s; maxRate = max(maxRate, rate); minMerge = min(minMerge, f.indexToMiddle)
        } else {
            since = t; aboveSince = t; maxRate = rate; minMerge = f.indexToMiddle
        }
        if let suspect = suspectSince {
            // A doubt ends as a release. Which moment was the release? A short doubt: the jump itself (the
            // thumb of a real fast release follows within 50 ms). A long one: when the evidence appeared,
            // because the fingers may have opened at any time while the index finger was drawn wrong.
            var released = false
            var dated = t
            if f.indexToMiddle > p.gateClear {
                let c = clearSince ?? t
                clearSince = c
                if t - c >= p.hold { released = true; dated = c }
            } else {
                clearSince = nil
            }
            if moved > p.thumbStill || t - suspect >= p.gateTimeout { released = true; dated = t }
            guard released else { return Event(.held) }
            if t - suspect <= p.gateBackdateLimit { dated = suspect }
            let blind = openedUnseen
            end(at: t)
            hasReopened = !blind
            if blind { isArmed = false }       // like every ending nobody saw: open past `arm` first
            return blind ? Event(.ended, unseen: true, time: t) : Event(.ended, time: dated)
        } else {
            guard t - since >= p.hold else { return Event(.held) }
            if p.gate, maxRate > p.gateJump, minMerge < p.gateMerged, moved <= p.thumbStill {
                suspectSince = since; clearSince = nil
                return Event(.held)
            }
        }
        let blind = openedUnseen
        end(at: t)
        hasReopened = !blind
        if blind { isArmed = false }
        return blind ? Event(.ended, unseen: true, time: t) : Event(.ended, time: since)
    }

    private mutating func end(at t: Double) {
        isPinching = false; releasedAt = t; watched = 0; openedUnseen = false; closedAgainSince = nil; lastWatched = nil
        aboveSince = nil; suspectSince = nil; clearSince = nil; maxRate = 0; minMerge = .greatestFiniteMagnitude
        previous = nil
    }
}
