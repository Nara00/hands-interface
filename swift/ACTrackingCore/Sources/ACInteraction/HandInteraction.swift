import ACWire
import Foundation

public enum Landmark {
    public static let wrist = 0, thumbTip = 4, indexMCP = 5, indexTip = 8, middleMCP = 9, middleTip = 12
    public static let ringMCP = 13, ringTip = 16, pinkyMCP = 17, pinkyTip = 20
}

/// Geometry of one hand in IMAGE PIXELS (aspect-correct), derived from normalised wire landmarks.
public struct HandGeometry: Sendable {
    public var points: [SIMD2<Float>]       // 21, pixels
    public init(_ hand: WireHand, imageWidth: Int, imageHeight: Int) {
        let s = SIMD2(Float(imageWidth), Float(imageHeight))
        points = (0..<21).map { SIMD2(hand.landmarks[3 * $0], hand.landmarks[3 * $0 + 1]) * s }
    }

    @inline(__always) func d(_ a: Int, _ b: Int) -> Float {
        let v = points[a] - points[b]
        return (v * v).sum().squareRoot()
    }

    /// Longest side of the wrist / index-MCP / pinky-MCP triangle: the same hand-size definition as the
    /// Python metrics (`palm_size`), so thresholds measured there apply here unchanged.
    public var palmSize: Float { max(d(Landmark.wrist, Landmark.indexMCP), d(Landmark.indexMCP, Landmark.pinkyMCP), d(Landmark.pinkyMCP, Landmark.wrist)) }

    /// Thumb-tip to index-tip distance over hand size (2D).
    public var pinchAperture: Float { d(Landmark.thumbTip, Landmark.indexTip) / max(palmSize, 1e-6) }

    /// Mean of wrist and the four finger MCPs: a point that does not move when the fingers pinch.
    public var palmCentre: SIMD2<Float> {
        let ids = [Landmark.wrist, Landmark.indexMCP, Landmark.middleMCP, Landmark.ringMCP, Landmark.pinkyMCP]
        return ids.reduce(SIMD2<Float>(0, 0)) { $0 + points[$1] } / Float(ids.count)
    }

    public var pinchPoint: SIMD2<Float> { (points[Landmark.thumbTip] + points[Landmark.indexTip]) * 0.5 }

    /// The palm centre and both pinching fingertips are inside the image.
    public func pinchIsInView(imageWidth: Int, imageHeight: Int) -> Bool {
        let w = Float(imageWidth), h = Float(imageHeight)
        for q in [palmCentre, points[Landmark.thumbTip], points[Landmark.indexTip]]
        where !(q.x >= 0 && q.x <= w && q.y >= 0 && q.y <= h) { return false }
        return true
    }

    /// How many of the middle, ring and little fingers are extended: fingertip farther from the wrist
    /// than its own knuckle by a margin. A closed fist has none; a pinch normally keeps them extended.
    public var extendedOuterFingers: Int {
        var n = 0
        for (tip, mcp) in [(Landmark.middleTip, Landmark.middleMCP), (Landmark.ringTip, Landmark.ringMCP), (Landmark.pinkyTip, Landmark.pinkyMCP)]
        where d(tip, Landmark.wrist) > 1.25 * d(mcp, Landmark.wrist) { n += 1 }
        return n
    }
}

public enum PinchPhase: Sendable, Equatable { case idle, began, held, ended }

/// Two-threshold trigger on the 2D pinch aperture. The thresholds are the ones frozen on the first
/// scripted take and confirmed on the second (ledger G0-2, G0-3): enter below 0.30, leave above 0.70.
///
/// Four rules on top of the thresholds, each added for a failure seen on the recorded takes:
/// * **Fist**: a pinch that would begin while no outer finger is extended is not started. Closing a fist
///   crossed the thresholds in two of three repetitions on take `air-flash`.
/// * **Arming**: a hand must have been seen open (aperture above `leave`) before its first pinch can
///   begin. The tracker sometimes reports a short-lived duplicate of a hand that is already pinching;
///   without this rule each duplicate was a second click (2 extra in `pinch_slow` of take `air-room`).
///   A hand that enters the view already closed does not click either.
/// * **In view**: a pinch does not begin while the palm centre or either pinching fingertip lies outside
///   the image. A hand leaving through the edge collapses as the model extrapolates what it cannot
///   see (palm estimate 292 to 175 px in 90 ms on take `air-flash`), and read as a 112 ms pinch.
/// * **Release**: the pinch ends at once when the hand is clearly open (above `releaseFast`), otherwise
///   only after the aperture has stayed above `leave` for `releaseHold` seconds, so a few bad frames in
///   the middle of a hold do not drop what is being dragged. The cost is `releaseHold` of delay on a
///   slow, marginal release. PROVISIONAL values, chosen on the two takes they are reported on.
public struct PinchDetector: Sendable {
    public var enter: Float
    public var leave: Float
    public var requireOpenHand: Bool
    public var requireArming = true
    public var releaseFast: Float = 0.95
    public var releaseHold: Double = 0.035
    public private(set) var isPinching = false
    public private(set) var isArmed = false
    private var aboveLeaveSince: Double?

    public init(enter: Float = 0.30, leave: Float = 0.70, requireOpenHand: Bool = true) {
        self.enter = enter; self.leave = leave; self.requireOpenHand = requireOpenHand
    }

    public mutating func reset() { isPinching = false; isArmed = false; aboveLeaveSince = nil }

    /// `aperture` nil (hand missing this frame) holds the state. `time` in seconds, monotonic; when it
    /// is nil the release is immediate (the plain two-threshold trigger).
    /// `canBegin` false forbids starting a pinch on this frame (it can still end): used while the hand
    /// is partly outside the image and the model is guessing joints it cannot see.
    public mutating func update(aperture: Float?, extendedOuterFingers: Int = 3, time: Double? = nil,
                                canBegin: Bool = true) -> PinchPhase {
        guard let a = aperture, a.isFinite else { return isPinching ? .held : .idle }
        if !isPinching {
            if a > leave { isArmed = true }
            if a < enter, canBegin, isArmed || !requireArming, !requireOpenHand || extendedOuterFingers >= 1 {
                isPinching = true; aboveLeaveSince = nil
                return .began
            }
            return .idle
        }
        if a > leave {
            guard let t = time, a <= releaseFast, releaseHold > 0 else { return end() }
            if let since = aboveLeaveSince {
                if t - since >= releaseHold { return end() }
            } else {
                aboveLeaveSince = t
            }
        } else {
            aboveLeaveSince = nil
        }
        return .held
    }

    private mutating func end() -> PinchPhase {
        isPinching = false; aboveLeaveSince = nil; isArmed = true
        return .ended
    }
}

/// Left/right decided per track from accumulated evidence, because the per-frame label is wrong in runs
/// while the hand moves. On the two scripted takes the wrong label lasted 2 frames at the median, 0.2 to
/// 0.3 s in the longest ordinary runs and 1 s once (take `air-room`), so the estimate is deliberately
/// sticky: from saturation it needs about a second of steady contradiction to turn over. A track is one
/// physical hand, so turning over should only ever follow an identity swap.
/// Evidence is integrated over time, not per frame, so the behaviour does not depend on the frame rate.
/// PROVISIONAL: the raw score during the wrong runs was not stored, so the gain is not calibrated.
public struct HandednessEstimator: Sendable {
    /// Log-odds accumulated per second of evidence at full weight.
    public var evidenceRate: Float = 60
    public var maxLogOdds: Float = 120
    private var logOdds: Float = 0
    public init() {}
    public mutating func reset() { logOdds = 0 }
    @discardableResult
    public mutating func update(raw: Float, dt: Double = 1.0 / 240.0) -> Bool {
        let p = min(max(raw, 0.02), 0.98)
        let step = log(p / (1 - p)) * evidenceRate * Float(min(max(dt, 0), 0.1))
        logOdds = min(max(logOdds + step, -maxLogOdds), maxLogOdds)
        return logOdds >= 0
    }
    public var isRight: Bool { logOdds >= 0 }
}

/// What the application layer consumes for one hand.
public struct HandState: Sendable, Identifiable {
    public var id: Int
    /// Filtered pointer position, normalised to the image (0...1). The palm centre drives it: it does not
    /// jump when the fingers close to click.
    public var cursor: SIMD2<Double>
    /// Unfiltered palm centre, normalised.
    public var rawCursor: SIMD2<Double>
    /// Midpoint between thumb tip and index tip, filtered, normalised: where a pinch "holds" something.
    public var pinchPoint: SIMD2<Double>
    public var pinch: PinchPhase
    public var isPinching: Bool
    /// While pinching: where the pointer was when the fingers started to close (the latest frame, at
    /// most `Config.pressLookback` back, on which the hand was still as open as it had been — within
    /// 5% of the widest aperture in that window). Closing the fingers drags the palm
    /// centre 8-16 px of a 1080-line image in the quarter second before the click (measured on the
    /// in-place pinches of both takes), so THIS is the point a click should be delivered to.
    public var pressPoint: SIMD2<Double>?
    /// While pinching: `pressPoint` plus the pointer's movement since the pinch began. A dragged object
    /// should follow this, so it neither jumps at the grab nor inherits the closing motion.
    public var dragCursor: SIMD2<Double>?
    public var aperture: Float
    /// Hand size as a fraction of the image height: a proxy for distance to the camera.
    public var size: Double
    public var isRight: Bool
    public var extendedOuterFingers: Int
    /// A fist: no outer finger extended AND the index finger curled in (`PinchTrigger.Parameters.fistIndex`),
    /// the pose the pinch rule refuses to begin on. A pinch made with the outer fingers curled is not one:
    /// its index finger reaches out to the thumb. For consumers that act on a fist (review 08, finding 3:
    /// "no outer finger extended" alone called such a pinch a fist).
    public var isFist = false
    public var hand: WireHand
    /// Only on a `.ended` state: the pinch was not seen to open. The hand was lost for longer than
    /// `Config.maxMissedSeconds`, the stream jumped in time, the engine was told to cancel, two hands could
    /// not be told apart, or (pinch rule 2) the fingertips were out of sight for too long or when the fingers
    /// opened (`PinchTrigger.Event.unseen`; the hand itself is still followed). Position fields are the last
    /// ones observed. A consumer may want to undo rather than commit (a drag dropped
    /// where it was last seen is not a drop the user made).
    public var cancelled = false
    /// Only with `cancelled`, under pinch rule 2: the pinch turned out to be a fist closing (it lasted at most
    /// `PinchTrigger.Parameters.cancelWindow`). The hand is still in view.
    public var cancelledAsFist = false
    /// Only with `cancelled`, under pinch rule 2: the fingertips were out of sight for too long, or when the
    /// fingers opened on a pinch too short to count (`PinchTrigger.Event.unseen`). The hand is still in view;
    /// nobody saw a release, so there is no release velocity.
    public var cancelledUnseen = false
    /// Velocity of `cursor` in the same normalised units per second (zero with the One Euro filter).
    public var cursorVelocity = SIMD2<Double>(0, 0)
    /// How much of `cursorVelocity` to use for reading the pointer ahead of this sample, 0...1: none for
    /// a hand at rest (see `PointerFilter.confidence`).
    public var leadConfidence = 0.0
    /// On a `.began` or `.ended` state under pinch rule 2: when the fingers closed or opened, on the packets'
    /// clock. It can be earlier than this state's own time (see `PinchTrigger.Event.time`); a throw should
    /// take the hand's velocity at this moment.
    public var pinchTime: Double?
    /// The pinch is being held through what looks like a tracker glitch (see `PinchTrigger`): it may still
    /// turn out to have ended at `pinchTime` of the coming `.ended` state.
    public var pinchIsSuspect = false
    /// The pinch has been watched for less than `PinchTrigger.Parameters.cancelWindow` and can still be taken
    /// back as a fist (`cancelledAsFist`). Anything that cannot be undone should wait for this to be false, or for a release
    /// that is not cancelled.
    public var pinchIsProvisional = false
    /// Which pinch this is: a number given to every pinch when it begins, never used twice by one engine (not
    /// even after `reset`). The same on the `.began` state, on every state while it is held and on its `.ended`
    /// state; 0 while not pinching. A consumer pairs a begin with its end by this, not by the hand's `id`.
    public var pinchSerial = 0
    /// The time (the caller's clock, as given to `update`) of the packet this hand was last observed on. For a
    /// hand on the packet's `hands` that is the packet's own time; for one in `unseen`, and for an end the
    /// engine reports for a hand it no longer sees, it is earlier: when it was last really seen.
    /// Nil on a state no engine filled in.
    public var observedAt: Double?
    /// On that observation the palm centre and both pinching fingertips were inside the image
    /// (`HandGeometry.pinchIsInView`): what the fingers look like can be believed. True on a state no engine
    /// filled in.
    public var pinchInView = true
    /// True on exactly one state of a pinch that got past being taken back as a fist: the first state on which
    /// it is no longer provisional, or its `.ended` state when it ends by the fingers opening before that. It
    /// is an event, like `.began`: decided on the packets, whenever the display reads. A committed pinch can
    /// still end `cancelled` later (the hand was lost); one cancelled before it committed never commits.
    public var pinchCommitted = false
    /// The pointer in space, metres, camera frame (x to the image's right, y down the image, z away from the
    /// camera), and its velocity. Coarse along z: see `SpatialEstimator`.
    public var space = SIMD3<Double>(0, 0, 0)
    public var spaceVelocity = SIMD3<Double>(0, 0, 0)
    /// On a `.ended` state: the palm's velocity over the 150 ms before the fingers opened (before `pinchTime`),
    /// same frame. What a thrown object should leave with. Nil if too little was seen, and for a fist taken
    /// back. For a hand lost while pinching (`cancelled`) it is the velocity when it was last seen.
    public var releaseVelocity: SIMD3<Double>?

    /// This hand as it is expected to be `horizon` seconds after the sample it was computed from: the
    /// pointer, the drag pointer and the pinch point moved along the filtered velocity. Pinch state,
    /// the press point and everything else are unchanged. For drawing at the time a frame is seen.
    public func advanced(by horizon: Double) -> HandState {
        // an ended state is an event: it stays where the release was seen
        guard horizon > 0, leadConfidence > 0, pinch != .ended else { return self }
        let lead = cursorVelocity * (horizon * leadConfidence)
        var s = self
        s.cursor += lead
        s.pinchPoint += lead
        if let d = s.dragCursor { s.dragCursor = d + lead }
        s.space += spaceVelocity * (horizon * leadConfidence)
        return s
    }
}

/// Two hands pinching at once: the basis for scale / rotate / pan gestures.
public struct TwoHandGesture: Sendable {
    public var midpoint: SIMD2<Double>
    /// Distance between the two pinch points, in image heights.
    public var distance: Double
    /// Angle of the line between them, radians.
    public var angle: Double
}

public struct InteractionFrame: Sendable {
    public var time: Double
    public var hands: [HandState]
    public var twoHand: TwoHandGesture?
    /// Identities the engine still holds that were not seen on this packet (a hand can be missing for a few
    /// packets and come back as itself), as they were when last seen, without their events. They end, with
    /// a cancelled `.ended` in `hands`, only after `Config.maxMissedSeconds`.
    public var unseen: [HandState] = []

    public init(time: Double, hands: [HandState], twoHand: TwoHandGesture?, unseen: [HandState] = []) {
        self.time = time; self.hands = hands; self.twoHand = twoHand; self.unseen = unseen
    }
}

/// Turns the packet stream into pointer and pinch state. Keeps identity across frames by nearest palm
/// centre (a hand may change slot between packets), one filter and one pinch trigger per identity.
public final class InteractionEngine {
    public struct Config: Sendable {
        /// One Euro parameters of the pointer, in units of IMAGE HEIGHTS (so beta means the same on
        /// both axes and for any frame size). Measured on the two scripted takes with
        /// `perception/scripts/tune_cursor_filter.py`: at 1.0 Hz / beta 20 a free-hovering hand's
        /// pointer trembles 0.21 px RMS (unfiltered 0.47) with the LED and 1.1 px (1.6) in room light,
        /// and the filtered pointer stays within 4.5 px RMS of the unfiltered one in a slow move and
        /// 13 px in a fast one. Those are distances, not a delay: the pointer's latency has not been
        /// measured. PROVISIONAL: chosen on those takes; the pointing game is the real test.
        public var cursorMinCutoff = 1.0
        public var cursorBeta = 20.0
        /// Which filter the pointer and the pinch point go through. The One Euro parameters above apply
        /// to `.oneEuro` only.
        public enum CursorFilter: Sendable { case oneEuro, kalman }
        public var cursorFilter = CursorFilter.kalman
        /// Constant-velocity Kalman pointer (`PointerFilter`), in IMAGE HEIGHTS: the acceleration the
        /// model expects (per second squared) and the tracker's fast noise. Chosen with
        /// `perception/scripts/pointer_bench.py` (ledger P-1); 1500 and 0.6 are pixels of a 1080-line image.
        public var cursorAcceleration = 1500.0 / 1080
        public var cursorNoise = 0.6 / 1080
        /// Speed (image heights per second) around which reading the pointer ahead fades in: below it
        /// the hand is treated as at rest and is not extrapolated. 80 pixels per second of a 1080-line image.
        public var leadFadeSpeed = 80.0 / 1080
        /// The read-ahead is scaled down when the hand has been slower, over this long, than the filter's
        /// velocity says: the filter's velocity lags a hand that is stopping, and reading ahead with it draws
        /// the pointer past where the hand comes to rest. 0: off. (Ledger P-2: four frames at 240 per second.)
        public var leadSlowdownSpan = 4.0 / 240
        /// Precision gain of the Kalman pointer (`PrecisionGain`), speeds in image heights per second:
        /// not followed below the first, followed one to one above the second. 30 and 120 pixels per second
        /// of a 1080-line image (about 1 and 4 cm/s for a hand 25 cm above the camera). The first choice,
        /// 60 and 250, kept a still hand steadier (0.17 against 0.34 px per frame) but drew a slow drag at a
        /// sixth of the hand's speed (ledger P-1, addendum). Set `precisionMovingSpeed` to 0 to switch it off.
        public var precisionStillSpeed = 30.0 / 1080
        public var precisionMovingSpeed = 120.0 / 1080
        public var precisionRecover = 0.2
        /// Which pinch rule runs. Rule 1 (`PinchDetector`) is kept so that results scored with it can be
        /// reproduced; `pinchEnter`, `pinchLeave`, `rejectFist`, `pinchReleaseHold` and `requireArming` apply
        /// to it alone. Rule 2 (`PinchTrigger`) takes its values from `pinch`. `requireInView` applies to both.
        public enum PinchRule: Sendable { case v1, v2 }
        public var pinchRule = PinchRule.v2
        /// Identities are small integers below this, given out in turn and reused only once the hand that had
        /// one is gone, so a consumer can keep its own identifiers above it.
        public var idLimit = 1000
        /// A packet whose time is earlier than the newest one by less than this arrived late (packets can
        /// overtake each other on a network) and is ignored. Farther back, the stream has started again.
        public var lateWindow = 1.0
        /// When a hand could continue either of two identities and the two ways of saying so differ by less than
        /// this (hand sizes), it is not guessed: two hands in sight that could be each other end what they held
        /// and start again; a hand that could be one of two identities of which one is out of sight is given to
        /// neither for up to `maxMissedSeconds` if either holds a pinch (see `update`).
        public var ownershipMargin = 0.2
        /// What it costs an identity (hand sizes) to be found where it was last seen instead of where it was
        /// heading. A hand that stopped while it was not seen is still that hand, but a neighbour that was
        /// heading there has the better claim (review 06, finding 17). PROVISIONAL: not measured.
        public var stoppedPenalty = 0.5
        public var spatial = SpatialEstimator.Parameters()
        public var pinch = PinchTrigger.Parameters()
        public var pinchEnter: Float = 0.30
        public var pinchLeave: Float = 0.70
        public var rejectFist = true
        /// How long a hand may go unseen before its identity is forgotten and any pinch it held ends
        /// (as cancelled). Measured on the packets' own clock, so it means the same at any frame rate
        /// and across a stall of the stream. 0.1 s is 24 frames at 240 per second, the value the two
        /// takes were scored with when this was a frame count.
        public var maxMissedSeconds = 0.1
        /// A candidate farther than this many hand sizes from a known hand starts a new identity.
        public var matchRadius = 1.5
        /// Two reported hands whose palm centres are closer than this many hand sizes are one hand seen
        /// twice; the one that does not continue a known identity is dropped.
        public var duplicateRadius = 0.5
        public var pinchReleaseHold = 0.035
        public var requireArming = true
        public var requireInView = true
        /// How far back the click location may be taken from (seconds).
        public var pressLookback = 0.35
        public init() {}
    }

    private struct Track {
        var id: Int
        var centre: SIMD2<Float>
        var palm: Float
        var lastSeen: Double
        var velocity = SIMD2<Float>(0, 0)
        var cursorFilter: OneEuroFilter2D
        var pinchFilter: OneEuroFilter2D
        var cursorKalman: PointerFilter
        var pinchKalman: PointerFilter
        var cursorGain: PrecisionGain
        var pinchGain: PrecisionGain
        var pinch: PinchDetector
        var trigger: PinchTrigger
        var spatial: SpatialEstimator
        var isPinching: Bool { pinch.isPinching || trigger.isPinching }
        /// Tilt-free size over `palm`, from the last sample it could be worked out on (see `PalmScale`).
        var sizeRatio = 1.0
        var handedness = HandednessEstimator()
        var lastTime: Double?
        var history: [(time: Double, cursor: SIMD2<Double>, aperture: Float)] = []
        /// The unfiltered pointer of the last few packets (image heights), for `leadSlowdownSpan`.
        var recent: [(time: Double, point: SIMD2<Double>)] = []
        var press: (point: SIMD2<Double>, cursorAtBegan: SIMD2<Double>)?
        var last: HandState?
        /// The pinch being held (`HandState.pinchSerial`), and whether its commit has been reported.
        var serial = 0
        var committed = false
        /// A hand was seen that could have been this identity or another, and was given to neither. Cleared
        /// when the identity is next seen. An identity that ends in this state was not seen leaving.
        var doubted = false
        /// While `doubted` because a hand was given to nobody: the other identities that hand could have been.
        var rivals = Set<Int>()
    }

    public var config: Config
    private var tracks: [Track] = []
    private var nextID = 0
    private var nextSerial = 1

    /// What `update` did with the packet it was last given.
    public enum Disposition: Sendable, Equatable {
        /// A new observation: the frame returned describes it.
        case accepted
        /// The same time as the newest packet, or a time that is not a number: nothing new.
        case repeated
        /// Earlier than the newest packet by less than `Config.lateWindow`: it arrived late and was not used.
        case late
    }
    public private(set) var lastDisposition = Disposition.accepted

    public init(config: Config = Config()) { self.config = config }

    private var lastUpdate: Double?
    private var lastFrame: InteractionFrame?
    private var lastRule: Config.PinchRule?
    private var imageSize = (w: 1920, h: 1080)

    /// Forgets everything without a word: for a seek or a change of source, where the consumer resets too.
    /// Identities and pinch numbers go on counting, so a hand that appears right after a reset is not taken
    /// for the one that had the same number before it.
    public func reset() { tracks.removeAll(); lastUpdate = nil; lastFrame = nil }

    /// The two-hand gesture of a set of hands (exactly two of them pinching), or nil.
    public static func twoHand(of hands: [HandState], imageWidth: Int, imageHeight: Int) -> TwoHandGesture? {
        let pinching = hands.filter { $0.isPinching && $0.pinch != .ended }
        guard pinching.count == 2 else { return nil }
        let a = pinching[0].pinchPoint, b = pinching[1].pinchPoint
        let aspect = Double(imageWidth) / Double(max(imageHeight, 1))
        let dx = (b.x - a.x) * aspect, dy = b.y - a.y
        return TwoHandGesture(midpoint: (a + b) * 0.5, distance: (dx * dx + dy * dy).squareRoot(), angle: atan2(dy, dx))
    }

    private func newID() -> Int {
        let limit = max(config.idLimit, 4)
        var id = nextID % limit
        for _ in 0..<limit {
            if !tracks.contains(where: { $0.id == id }) { nextID = (id + 1) % limit; return id }
            id = (id + 1) % limit
        }
        // every identity under the limit belongs to a hand still followed (a limit set very low): one above it
        return (tracks.map(\.id).max() ?? limit) + 1
    }

    /// Ends every held pinch as cancelled and forgets all identities. For a change of sender or shutdown, and
    /// for the consumer's own timeout (no packet for too long on the host clock): then `silence` is how long
    /// nothing has come since the newest packet, and each hold ends the way it would have on a packet arriving
    /// that much later (review 10, finding 10: the timeout used to end every hold as a hand lost in flight,
    /// also one whose fingers nobody had seen for longer than `maxBlind`). Returns the ended states.
    @discardableResult
    public func cancelAll(after silence: Double? = nil) -> [HandState] {
        var ended: [HandState] = []
        if let silence, let last = lastUpdate, silence.isFinite, silence > 0 {
            for i in tracks.indices { if let s = expiredEnd(i, at: last + silence) { ended.append(s) } }
        } else {
            ended = tracks.compactMap { endedState($0) }
        }
        tracks.removeAll()
        return ended
    }

    /// How what identity `i` holds ends when the identity is given up at `time`, or nil if it holds nothing.
    /// A held pinch has two deadlines: the identity's (`maxMissedSeconds` after the hand was last seen) and
    /// its fingers' (`maxBlind` after they were last watched: the palm can go on being seen with the
    /// fingertips outside the image). The one that passed FIRST says how it ends (review 10, finding 10):
    /// fingers nobody watched are an ending nobody saw, with nothing to throw; a hand lost with its fingers
    /// watched to the last is a hand that left, with the velocity it left with. Which of the two a packet
    /// happens to find passed, and how late that packet comes, does not change it.
    private func expiredEnd(_ i: Int, at time: Double) -> HandState? {
        let identity = tracks[i].lastSeen + config.maxMissedSeconds
        if config.pinchRule == .v2, let blind = tracks[i].trigger.blindDeadline, blind <= identity, blind < time {
            return blindEnd(i, at: time)
        }
        return endedState(tracks[i])
    }

    /// Tells identity `i`'s pinch rule that this packet came without the hand. If that ends what it held (the
    /// deadline for fingers nobody sees), returns the end to report, not seen and with nothing to throw, and
    /// leaves the identity reading as a hand that holds nothing.
    private func blindEnd(_ i: Int, at time: Double) -> HandState? {
        let e = tracks[i].trigger.update(nil, time: time)
        guard e.phase == .ended, var s = tracks[i].last else { return nil }
        s.pinch = .ended; s.isPinching = false; s.cancelled = true; s.cancelledAsFist = false; s.cancelledUnseen = true
        s.pinchTime = e.time; s.pinchIsSuspect = false; s.pinchIsProvisional = false
        s.pinchSerial = tracks[i].serial; s.pinchCommitted = false; s.releaseVelocity = nil
        let ended = s
        tracks[i].serial = 0; tracks[i].committed = false; tracks[i].press = nil
        // what the identity reads as from the next packet on, for as long as it stays unseen
        s.pinch = .idle; s.cancelled = false; s.cancelledUnseen = false; s.pinchTime = nil; s.pinchSerial = 0
        s.pressPoint = nil; s.dragCursor = nil
        tracks[i].last = s
        return ended
    }

    private func endedState(_ t: Track, guessed: Bool = false) -> HandState? {
        guard t.isPinching, var s = t.last else { return nil }
        s.pinch = .ended; s.isPinching = false; s.cancelled = true
        s.cancelledAsFist = false; s.cancelledUnseen = false; s.pinchTime = nil; s.pinchIsSuspect = false
        s.pinchSerial = t.serial; s.pinchCommitted = false; s.pinchIsProvisional = false
        // how the hand was moving when it was last seen: a consumer may still want to throw what it held. Not
        // when it ends because nobody could say which hand was which: that is not a hand seen flying off, and
        // what it held is put down, not thrown (review 07, finding 9)
        s.releaseVelocity = guessed || t.doubted ? nil
            : t.spatial.velocity(endingAt: t.lastSeen, imageWidth: imageSize.w, imageHeight: imageSize.h)
        return s
    }

    /// A hand whose numbers cannot be used: not finite, or a palm of no size. Such a hand is treated as
    /// not seen on this packet, so it can neither hold a pinch open nor poison a filter.
    private static func usable(_ g: HandGeometry) -> Bool {
        let c = g.palmCentre, p = g.pinchPoint
        return c.x.isFinite && c.y.isFinite && p.x.isFinite && p.y.isFinite && g.pinchAperture.isFinite
            && g.palmSize.isFinite && g.palmSize > 0
    }

    /// Index of the hand to drop when the packet holds the same hand twice, or nil. Of the two, the one
    /// farther from every known identity goes (a duplicate appears next to a hand already tracked).
    private func duplicateIndex(_ g: [HandGeometry], usable: [Bool]) -> Int? {
        guard g.count == 2, usable[0], usable[1], config.duplicateRadius > 0 else { return nil }
        let a = g[0].palmCentre, b = g[1].palmCentre
        let v = a - b
        guard (v * v).sum().squareRoot() < Float(config.duplicateRadius) * max(g[0].palmSize, g[1].palmSize) else { return nil }
        func nearest(_ c: SIMD2<Float>) -> Float {
            tracks.map { let d = $0.centre - c; return (d * d).sum().squareRoot() }.min() ?? .greatestFiniteMagnitude
        }
        return nearest(a) <= nearest(b) ? 1 : 0
    }

    /// `time` in seconds on a monotonic clock (the packet's capture time is the right one).
    public func update(_ packet: HandPacket, time: Double) -> InteractionFrame {
        let w = Int(packet.imageWidth), h = Int(packet.imageHeight)
        if w > 0, h > 0 { imageSize = (w, h) }
        let norm = SIMD2(Float(max(w, 1)), Float(max(h, 1)))
        var states: [HandState] = []
        var ended: [HandState] = []
        // A time that is not a number, the same time again (a repeated packet) or a slightly earlier one (a
        // packet that arrived late): nothing new was seen. The previous frame is returned without its
        // events, so no edge is ever delivered twice and a late packet cannot end what is being held.
        if !time.isFinite || lastUpdate.map({ time <= $0 && $0 - time < config.lateWindow }) ?? false {
            var f = lastFrame ?? InteractionFrame(time: lastUpdate ?? 0, hands: [], twoHand: nil)
            // (the hands seen on that packet; an end reported for a hand that was not on it was an event only)
            f.hands = f.hands.filter { $0.observedAt == f.time }.map(Self.withoutEvents)
            lastDisposition = time.isFinite && lastUpdate.map({ time < $0 }) ?? false ? .late : .repeated
            return f
        }
        lastDisposition = .accepted
        // Time went far back (a new sender, a restarted stream): nothing known can be continued.
        if let last = lastUpdate, time < last { ended += cancelAll() }
        // The pinch rule was changed: the two rules keep separate state, so what was held ends here.
        if let rule = lastRule, rule != config.pinchRule { ended += cancelAll() }
        lastRule = config.pinchRule
        lastUpdate = time
        // Identities unseen for too long end BEFORE this packet's hands are matched, so a hand that
        // appears after a stall or a long absence cannot inherit an old press, arming or filter.
        // Of the two deadlines a held pinch can have passed by this packet, the earlier one says how it ends
        // (`expiredEnd`; review 09, finding 5, and review 10, finding 10).
        let expiring = Set(tracks.indices.filter { time - tracks[$0].lastSeen > config.maxMissedSeconds })
        for i in expiring.sorted() { if let s = expiredEnd(i, at: time) { ended.append(s) } }
        // An identity given up while a hand in sight could have been it or another one: nothing settled which,
        // and its going does not settle it either. What the other one holds ends here too, by a guess, and
        // the hand in sight starts as a new identity. (Two identities last seen on different packets are given
        // up on different packets: the one left used to be the only one that fitted, and took the hand, and
        // went on holding.)
        var unsettled = Set<Int>()
        for i in expiring where tracks[i].doubted { unsettled.formUnion(tracks[i].rivals) }
        var given = expiring
        for i in tracks.indices where !expiring.contains(i) && tracks[i].doubted && tracks[i].isPinching && unsettled.contains(tracks[i].id) {
            if let s = endedState(tracks[i], guessed: true) { ended.append(s) }
            given.insert(i)
        }
        if !given.isEmpty { tracks = tracks.indices.filter { !given.contains($0) }.map { tracks[$0] } }
        let geometries = packet.hands.map { HandGeometry($0, imageWidth: w, imageHeight: h) }
        let usable = geometries.map(Self.usable)
        let dropped = duplicateIndex(geometries, usable: usable)
        // Which known identity each hand continues. The cost of saying that hand k is identity i, in hand
        // sizes: how far it is from where that identity was heading, plus how much its size differs (a false
        // hand drawn on part of a real one is much smaller than it). A new identity costs as much as the
        // farthest match allowed. Two hands are decided together, by the smallest total, so the order they
        // came in means nothing and a hand is not handed to a worse match to save the other one.
        let candidates = packet.hands.indices.filter { $0 != dropped && usable[$0] }
        let alone = config.matchRadius
        // What it costs to say that hand k is identity i, two ways, or nil when it cannot be:
        // `plain`, from the nearer of where the identity was and where it was heading, decides WHETHER the
        // hand is a known one (it must cost less than a new identity, `alone`); `ranked` decides WHICH, and
        // charges `stoppedPenalty` for being found where the identity was last seen instead of where it was
        // heading (a hand that stopped or turned back while it was not seen is not a new hand, but a neighbour
        // that was heading there has the better claim). The penalty never makes a known hand a new one
        // (review 07, finding 9), and it is not clipped either: clipped, it made near-ties out of matches that
        // were clear (review 08, finding 7).
        func costs(_ k: Int, _ i: Int) -> (plain: Double, ranked: Double)? {
            let t = tracks[i], g = geometries[k]
            let scale = max(g.palmSize, t.palm)
            let ahead = Float(min(max(time - t.lastSeen, 0), config.maxMissedSeconds))
            let a = t.centre - g.palmCentre, b = t.centre + t.velocity * ahead - g.palmCentre
            let da = (a * a).sum().squareRoot(), db = (b * b).sum().squareRoot()
            let near = min(da, db)
            guard near <= Float(config.matchRadius) * scale else { return nil }
            let size = Double(abs(log(g.palmSize / t.palm)))
            let plain = Double(near / scale) + size
            guard plain < alone else { return nil }
            return (plain, Double(min(db, da + Float(config.stoppedPenalty) * scale) / scale) + size)
        }
        // Every way of saying which identity each hand continues (-1: none, a new one), two hands decided
        // together so that the order they came in means nothing. A new identity costs `alone`; continuing one
        // costs its ranked cost, held just under `alone` so that the brake penalty never makes a known hand a
        // new one. The cheapest complete assignment wins; on a tie the first in this order, which is fixed.
        // (Review 09, finding 4: choosing the assignment that continued the MOST identities, as the version
        // before this did, gave a held pinch to a hand that had just appeared: with A at 0 holding, B at 1.4
        // not seen, and hands seen at 0 and at -1.3, "both continue somebody" beat "A is A and the other is
        // new".) `open` is the same total without that ceiling: how close an alternative really was is judged
        // on it, because under the ceiling two different costs can look alike (review 08, finding 7).
        struct Option { var tracks: [Int]; var total: Double; var open: Double }
        let ceiling = alone * (1 - 1e-6)
        func option(_ ids: [Int]) -> Option? {
            var total = 0.0, open = 0.0
            for (n, i) in ids.enumerated() {
                if i < 0 { total += alone; open += alone; continue }
                guard let c = costs(candidates[n], i) else { return nil }
                total += min(c.ranked, ceiling); open += c.ranked
            }
            return Option(tracks: ids, total: total, open: open)
        }
        var options: [Option] = []
        if candidates.count == 1 {
            for i in -1..<tracks.count { if let o = option([i]) { options.append(o) } }
        } else if candidates.count == 2 {
            for i in -1..<tracks.count {
                for j in -1..<tracks.count where i < 0 || j != i { if let o = option([i, j]) { options.append(o) } }
            }
        }
        var continues: [Int: Int] = [:]
        var withheld = Set<Int>()
        if var best = options.first {
            // The cheapest. Of several that cost the same under the ceiling, the one that really costs least
            // (review 10, finding 6: two identities both past the ceiling tied, the first listed won, and
            // whether the other then counted as "almost as good" depended on which that was).
            for o in options.dropFirst() where o.total < best.total || (o.total == best.total && o.open < best.open) { best = o }
            // Every way of saying it that really costs almost the same as the one chosen (the chosen one too).
            // What follows is decided from these, for every hold, BEFORE any identity is touched (review 10,
            // finding 5: ending one doubtful hold used to skip the question for the other hand).
            let near = options.filter { $0.open - best.open < config.ownershipMargin }
            func holds(_ i: Int) -> Bool { i >= 0 && tracks[i].isPinching }
            var gone = Set<Int>()       // identities given up here: what they hold ends, by a guess
            var fresh = Set<Int>()      // positions (among the candidates) whose hand starts as a new identity
            var paused = Set<Int>()     // positions whose hand is given to nobody on this packet
            var doubt = Set<Int>()      // identities a hand seen could have been, and was not given to
            if candidates.count == 2 {
                let i = best.tracks[0], j = best.tracks[1]
                if i >= 0, j >= 0, near.contains(where: { $0.tracks[0] == j && $0.tracks[1] == i }) {
                    // Two hands seen, two identities, and the other way round fits almost as well: THAT
                    // assignment, both of them exchanged, not each one in some other assignment (review 10,
                    // finding 6). Both are in sight and nothing more will tell them apart: what either held
                    // ends here, cancelled and without a release velocity, rather than pass to the other hand;
                    // both start again as new identities.
                    gone = [i, j]; fresh = [0, 1]
                } else {
                    // Two hands seen, and one is said to continue an identity that holds a pinch. If the OTHER
                    // hand could as well be that identity, or THIS hand could as well be the identity the other
                    // one was given, then two hands are in sight and either could be the one holding. Nothing
                    // more will tell them apart (from the next packet on each is followed by where it is): the
                    // hold ends here, cancelled and without a release velocity, and the hand that was given
                    // that identity starts again as a new one. (Giving the hand to nobody for a packet, as is
                    // done below when the other identity is out of sight, would settle nothing here: the other
                    // hand takes its identity on this packet, and the next packet then finds only one left.)
                    for n in 0..<2 where holds(best.tracks[n]) {
                        let mine = best.tracks[n], other = best.tracks[1 - n]
                        if near.contains(where: { $0.tracks[1 - n] == mine || (other >= 0 && $0.tracks[n] == other) }) {
                            gone.insert(mine); fresh.insert(n)
                        }
                    }
                }
            }
            // A hand that could as well be another identity, one that is not in sight to settle it (one hand
            // seen and two known; or two seen and three known: review 08, finding 7). If neither holds
            // anything, the better fit is taken. If one does, what it holds must not pass to the other hand by
            // a guess, and it must not end on one packet either (two hands held close for a two-hand gesture,
            // one of them missing from a packet, both back on the next): the hand seen is given to neither.
            // Both identities stay as they were, unseen; if nothing settles it within `maxMissedSeconds` they
            // end the way unseen hands do, cancelled and without a release velocity, and the hand seen then
            // starts as a new identity. This is asked for each hand whatever was decided for the other one.
            for n in best.tracks.indices {
                let mine = best.tracks[n]
                let others = Set(near.map { $0.tracks[n] }).filter { $0 >= 0 && $0 != mine && !gone.contains($0) }
                guard !others.isEmpty else { continue }
                if mine >= 0, !fresh.contains(n) {
                    guard holds(mine) || others.contains(where: holds) else { continue }
                    paused.insert(n); doubt.insert(mine)
                    let all = others.union([mine])
                    for i in all { tracks[i].rivals.formUnion(all.filter { $0 != i }.map { tracks[$0].id }) }
                }
                // (a hand that starts as a new identity could have been these too: if they are not seen again,
                // what they hold was not seen flying off)
                doubt.formUnion(others)
            }
            for (n, k) in candidates.enumerated() { continues[k] = best.tracks[n] }
            for i in doubt { tracks[i].doubted = true }
            for n in paused { withheld.insert(candidates[n]); continues[candidates[n]] = nil }
            for n in fresh { continues[candidates[n]] = -1 }
            for i in gone.sorted() { if let s = endedState(tracks[i], guessed: true) { ended.append(s) } }
            for i in gone.sorted(by: >) {
                tracks.remove(at: i)
                for (k, j) in continues where j > i { continues[k] = j - 1 }
            }
        }
        for (k, hand) in packet.hands.enumerated() where k != dropped && usable[k] && !withheld.contains(k) {
            let g = geometries[k]
            let c = g.palmCentre, palm = g.palmSize
            var best = continues[k] ?? -1
            if best < 0 {
                var spatial = config.spatial
                spatial.historySpan = max(spatial.historySpan, config.pinch.gateTimeout + spatial.releaseWindow + 0.2)
                tracks.append(Track(id: newID(), centre: c, palm: palm, lastSeen: time,
                                    cursorFilter: OneEuroFilter2D(minCutoff: config.cursorMinCutoff, beta: config.cursorBeta),
                                    pinchFilter: OneEuroFilter2D(minCutoff: config.cursorMinCutoff, beta: config.cursorBeta),
                                    cursorKalman: PointerFilter(acceleration: config.cursorAcceleration, noise: config.cursorNoise),
                                    pinchKalman: PointerFilter(acceleration: config.cursorAcceleration, noise: config.cursorNoise),
                                    cursorGain: PrecisionGain(stillSpeed: config.precisionStillSpeed, movingSpeed: config.precisionMovingSpeed,
                                                              recover: config.precisionRecover),
                                    pinchGain: PrecisionGain(stillSpeed: config.precisionStillSpeed, movingSpeed: config.precisionMovingSpeed,
                                                             recover: config.precisionRecover),
                                    pinch: PinchDetector(enter: config.pinchEnter, leave: config.pinchLeave, requireOpenHand: config.rejectFist),
                                    trigger: PinchTrigger(parameters: config.pinch),
                                    spatial: SpatialEstimator(parameters: spatial)))
                tracks[tracks.count - 1].trigger.parameters.requireInView = config.requireInView
                tracks[tracks.count - 1].pinch.releaseHold = config.pinchReleaseHold
                tracks[tracks.count - 1].pinch.requireArming = config.requireArming
                best = tracks.count - 1
            }
            // where the identity is heading, pixels per second: what a hand is matched against after a few
            // packets without it
            let unseenFor = time - tracks[best].lastSeen
            if unseenFor > 0, unseenFor <= config.maxMissedSeconds {
                let v = (c - tracks[best].centre) / Float(unseenFor)
                tracks[best].velocity += (v - tracks[best].velocity) * Float(1 - exp(-unseenFor / 0.03))
            } else {
                tracks[best].velocity = SIMD2(0, 0)
            }
            tracks[best].centre = c; tracks[best].palm = palm; tracks[best].lastSeen = time
            tracks[best].doubted = false; tracks[best].rivals = []
            let dt = tracks[best].lastTime.map { time - $0 } ?? 1.0 / 240.0
            tracks[best].lastTime = time
            let raw = SIMD2<Double>(Double(c.x / norm.x), Double(c.y / norm.y))
            // filters work in image heights on both axes; results go back to 0...1 per axis
            let aspect = Double(norm.x / norm.y)
            let toHeights = SIMD2<Double>(aspect, 1), fromHeights = SIMD2<Double>(1 / aspect, 1)
            let pp = g.pinchPoint
            let outer = g.extendedOuterFingers
            let aperture = g.pinchAperture
            let phase: PinchPhase
            var fistCancelled = false, unseenCancelled = false, pinchTime: Double?
            let features = g.pinchFeatures(imageWidth: w, imageHeight: h)
            switch config.pinchRule {
            case .v1:
                phase = tracks[best].pinch.update(aperture: aperture, extendedOuterFingers: outer, time: time,
                                                  canBegin: !config.requireInView || g.pinchIsInView(imageWidth: w, imageHeight: h))
            case .v2:
                let e = tracks[best].trigger.update(features, time: time)
                phase = e.phase; fistCancelled = e.cancelled; unseenCancelled = e.unseen; pinchTime = e.time
            }
            let cursor: SIMD2<Double>
            var velocity = SIMD2<Double>(0, 0), confidence = 0.0
            let pinchRaw = SIMD2(Double(pp.x / norm.x), Double(pp.y / norm.y)) * toHeights
            let pinchPoint: SIMD2<Double>
            switch config.cursorFilter {
            case .oneEuro:
                cursor = tracks[best].cursorFilter.filter(raw * toHeights, at: time) * fromHeights
                pinchPoint = tracks[best].pinchFilter.filter(pinchRaw, at: time) * fromHeights
            case .kalman:
                // filter, then the precision gain; both pointers are gained by the palm's speed, so a
                // still hand's pinch point does not wander while the fingers close
                let filtered = tracks[best].cursorKalman.update(raw * toHeights, at: time)
                let v = tracks[best].cursorKalman.velocity
                cursor = tracks[best].cursorGain.update(position: filtered, velocity: v, dt: dt) * fromHeights
                let pinchFiltered = tracks[best].pinchKalman.update(pinchRaw, at: time)
                pinchPoint = tracks[best].pinchGain.update(position: pinchFiltered, velocity: v, dt: dt) * fromHeights
                let gain = tracks[best].cursorGain.gain
                velocity = v * fromHeights * gain
                confidence = PointerFilter.confidence(speed: (v * v).sum().squareRoot(), fadeSpeed: config.leadFadeSpeed)
                // how much of the velocity the pointer is read ahead with the hand has really kept, lately
                let span = config.leadSlowdownSpan
                let here = raw * toHeights
                if span > 0 {
                    let shown = v * gain, speed = (shown * shown).sum().squareRoot()
                    if let base = tracks[best].recent.last(where: { time - $0.time >= span - 0.001 }), speed > 1e-9 {
                        let moved = (here - base.point) / (time - base.time)
                        confidence *= min(max((moved * shown).sum() / (speed * speed), 0), 1)
                    }
                    tracks[best].recent.append((time, here))
                    if let first = tracks[best].recent.firstIndex(where: { time - $0.time <= 2 * span + 0.004 }), first > 0 {
                        tracks[best].recent.removeFirst(first)
                    }
                }
            }
            let held = tracks[best].press
            if phase == .began {
                // the pointer just before the closing motion: latest sample still within 5% of the widest
                // aperture, among samples no older than the lookback (the history is trimmed only when a
                // sample is added, so after a gap it can hold older ones)
                let h = tracks[best].history.filter { $0.time >= time - config.pressLookback }
                let widest = h.map(\.aperture).max() ?? 0
                let point = h.last(where: { $0.aperture >= 0.95 * widest })?.cursor ?? cursor
                tracks[best].press = (point, cursor)
                tracks[best].history.removeAll(keepingCapacity: true)
            } else if !tracks[best].isPinching {
                tracks[best].press = nil
                tracks[best].history.append((time, cursor, aperture))
                let cut = time - config.pressLookback
                if let first = tracks[best].history.firstIndex(where: { $0.time >= cut }), first > 0 {
                    tracks[best].history.removeFirst(first)
                }
            }
            // the release frame still carries the anchor, so a consumer gets the final drag position
            let press = phase == .ended ? held : tracks[best].press
            var state = HandState(
                id: tracks[best].id, cursor: cursor, rawCursor: raw,
                pinchPoint: pinchPoint,
                pinch: phase, isPinching: tracks[best].isPinching,
                pressPoint: press?.point, dragCursor: press.map { $0.point + (cursor - $0.cursorAtBegan) },
                aperture: aperture, size: Double(palm / norm.y),
                isRight: tracks[best].handedness.update(raw: hand.handednessRaw, dt: dt), extendedOuterFingers: outer, hand: hand,
                cursorVelocity: velocity, leadConfidence: confidence)
            // space: the filtered pointer at the smoothed distance; the release velocity from unfiltered samples
            // (a sample whose tilt-free size cannot be worked out keeps the proportion of the last one that
            // could, so that the height does not step between two ways of measuring the hand)
            if config.spatial.tiltFreeSize, let fit = g.palmScale?.scale, palm > 0 { tracks[best].sizeRatio = fit / Double(palm) }
            let size = config.spatial.tiltFreeSize ? Double(palm) * tracks[best].sizeRatio : Double(palm)
            tracks[best].spatial.add(centre: SIMD2(Double(c.x), Double(c.y)), size: size, imageWidth: w, at: time)
            let pixels = SIMD2<Double>(Double(norm.x), Double(norm.y))
            if let at = tracks[best].spatial.position(of: cursor * pixels, imageWidth: w, imageHeight: h) {
                state.space = at
                state.spaceVelocity = tracks[best].spatial.velocity(of: cursor * pixels, pixelsPerSecond: velocity * pixels, imageWidth: w, imageHeight: h)
            }
            if phase == .ended, !fistCancelled, !unseenCancelled {
                state.releaseVelocity = tracks[best].spatial.velocity(endingAt: pinchTime ?? time, imageWidth: w, imageHeight: h)
            }
            // ended with the fingertips not seen: cancelled like a hand that was lost, though the palm is still
            // followed; nobody saw a release, so there is no release velocity and nothing to click
            state.isFist = outer == 0 && features.indexExtension < config.pinch.fistIndex
            state.cancelled = fistCancelled || unseenCancelled
            state.cancelledAsFist = fistCancelled
            state.cancelledUnseen = unseenCancelled
            state.pinchTime = pinchTime
            state.pinchIsSuspect = tracks[best].trigger.isSuspect
            state.pinchIsProvisional = config.pinchRule == .v2 && tracks[best].trigger.isProvisional
            // the pinch's number, and its commit: reported once, on the packet that decides it
            if phase == .began { tracks[best].serial = nextSerial; nextSerial += 1; tracks[best].committed = false }
            state.pinchSerial = tracks[best].serial
            if tracks[best].serial != 0, !tracks[best].committed {
                let commit = phase == .ended ? !(fistCancelled || unseenCancelled) : (state.isPinching && !state.pinchIsProvisional)
                if commit { tracks[best].committed = true; state.pinchCommitted = true }
            }
            if phase == .ended { tracks[best].serial = 0; tracks[best].committed = false }
            state.observedAt = time
            state.pinchInView = g.pinchIsInView(imageWidth: w, imageHeight: h)
            tracks[best].last = state
            states.append(state)
        }
        // Identities not seen on this packet keep their state until `maxMissedSeconds` (handled above). Their
        // pinch rule is told that this packet came without them (review 08, findings 2 and 4): a packet without
        // the hand between two with it is not time the pinch was watched, however close the two are, and the
        // deadline for fingers nobody sees is tested on these packets too. A pinch that ends by it here ends as
        // not seen, with nothing to throw, while the identity goes on being followed.
        if config.pinchRule == .v2 {
            for i in tracks.indices where tracks[i].lastSeen < time {
                if let s = blindEnd(i, at: time) { ended.append(s) }
            }
        }
        states.sort { $0.id < $1.id }
        // (an identity whose hold ended on this packet without being seen is in both lists: the ending among
        // the hands, as the event it is, and the identity here, holding nothing: it is still followed)
        let unseen = tracks.filter { $0.lastSeen < time }.compactMap { $0.last.map(Self.withoutEvents) }
        let frame = InteractionFrame(time: time, hands: states + ended, twoHand: Self.twoHand(of: states, imageWidth: w, imageHeight: h),
                                     unseen: unseen)
        lastFrame = frame
        return frame
    }

    /// A state as it reads on a later look: an edge is reported once. A hand whose pinch ended on the packet it
    /// was last seen on is still a hand the engine follows, holding nothing (review 10, finding 4: it used to
    /// be left out, so an identity that was alive disappeared for a packet from what a reader could see).
    private static func withoutEvents(_ h: HandState) -> HandState {
        var s = h
        if s.pinch == .began { s.pinch = .held }
        if s.pinch == .ended {
            s.pinch = .idle; s.isPinching = false; s.cancelled = false; s.cancelledAsFist = false; s.cancelledUnseen = false
            s.pinchSerial = 0; s.pinchIsSuspect = false; s.pinchIsProvisional = false
            s.pressPoint = nil; s.dragCursor = nil; s.releaseVelocity = nil
        }
        s.pinchTime = nil
        s.pinchCommitted = false
        return s
    }
}
