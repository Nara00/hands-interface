import ACInteraction
import ACWire
import CoreGraphics
import Foundation
import simd

/// THE one place where image coordinates become screen coordinates. The phone looks up from the desk, so the
/// image is seen from below: the default flips x so that moving the hand to your right moves things right
/// (chosen by looking at take `air-flash`: the arm enters from the bottom edge, palm towards the lens).
/// The margins crop the active area: the hand reaches the image edges rarely, so a little zoom makes the
/// whole screen reachable.
struct ImageMapping: Codable, Equatable {
    var flipX = true
    var flipY = false
    var swapXY = false
    /// Active area in oriented image coordinates (0...1): this rectangle fills the demo canvas. Default from the
    /// 2nd...98th percentile of the palm cursor on takes air-flash and air-room, padded a little.
    var areaX0 = 0.15, areaX1 = 0.85
    var areaY0 = 0.42, areaY1 = 0.90

    /// Orientation only (no margins): for drawing the camera picture and skeleton as the user sees them.
    func orient(_ p: SIMD2<Double>) -> CGPoint {
        var x = p.x, y = p.y
        if swapXY { swap(&x, &y) }
        if flipX { x = 1 - x }
        if flipY { y = 1 - y }
        return CGPoint(x: x, y: y)
    }

    /// Image (normalised) -> screen (normalised 0...1 of the demo canvas; may fall slightly outside).
    func map(_ p: SIMD2<Double>) -> CGPoint {
        let o = orient(p)
        return CGPoint(x: (o.x - areaX0) / max(areaX1 - areaX0, 0.05), y: (o.y - areaY0) / max(areaY1 - areaY0, 0.05))
    }

    var area: CGRect { CGRect(x: areaX0, y: areaY0, width: areaX1 - areaX0, height: areaY1 - areaY0) }

    static let storageKey = "imageMapping.v2"
    static func load() -> ImageMapping {
        guard let d = UserDefaults.standard.data(forKey: storageKey), let m = try? JSONDecoder().decode(ImageMapping.self, from: d) else { return .init() }
        return m
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.storageKey) } }
}

/// One pointer as the demos see it: a hand (or the mouse), in canvas-normalised coordinates.
struct Pointer: Identifiable {
    var id: Int
    /// Filtered palm-centre cursor: steady while the fingers pinch. Use it for hover, grab and aim.
    var pos: CGPoint
    /// Where the pointer was just before the fingers started closing (engine `pressPoint`): hit-test grabs
    /// and clicks here. Equals `pos` when not pinching or unknown.
    var pressPos: CGPoint? = nil
    /// `pressPoint` + movement since the pinch began (engine `dragCursor`): what a dragged object follows.
    var dragPos: CGPoint? = nil
    /// Filtered thumb/index midpoint: where the pinch "is". Use it for drawing.
    var pinchPos: CGPoint
    var isPinching: Bool
    /// A pinch started / ended since the previous display frame (both may be true for a very quick click).
    var began: Bool
    var ended: Bool
    var isRight: Bool
    var isFist: Bool
    var aperture: Float
    var size: Double
    var isMouse: Bool
    var hand: WireHand?

    // --- Contract v2: three axes, palm orientation, throws. The meanings below are what demos may rely on;
    // --- the estimates behind them are provisional (`SpatialEstimator`) and will be replaced by the engine's.
    /// Hand position over the desk in metres, approximate (the absolute scale assumes an average adult hand):
    /// x to the user's right, y up from the phone, z towards the user (so towards the screen is -z).
    /// Origin at the phone's camera. Depth comes from the apparent size of the palm: coarser than x and z.
    var space = SIMD3<Double>(0, 0.25, 0)
    /// Velocity of `space` in m/s, smoothed.
    var spaceVelocity = SIMD3<Double>(repeating: 0)
    /// On the frame `ended` is true: the velocity a thrown object should leave with (m/s, same axes), taken
    /// from the motion just before the fingers opened. Nil on every other frame.
    var releaseVelocity: SIMD3<Double>? = nil
    /// On the `ended` frame: the pinch did not end by the fingers opening. Either it turned out to be a fist
    /// closing (`cancelledAsFist`: nothing should happen, as if it had never begun; `releaseVelocity` is zero) or the hand was lost while
    /// pinching (it may have left the view mid-throw: `releaseVelocity` is how it was moving when last seen).
    /// Never click on a cancelled pinch.
    var cancelled = false
    var cancelledAsFist = false
    /// The pinch is in its first moments (150 ms with pinch rule 2) and may still turn out to be a fist closing,
    /// in which case it ends with `cancelledAsFist`. Grabbing and dragging can start at once (they are undone
    /// by the cancelled end); anything that cannot be undone waits for `committed`.
    var pinchIsProvisional = false
    /// Which pinch `isPinching`, `began`, `committed` and `ended` speak of on this frame: a number no other
    /// pinch has (the engine's for a hand, negative for the mouse stand-in); 0 when none of them is set.
    /// Whoever takes a pinch for itself (the palm-up menu, a grab, a press waiting for its commit) keeps this
    /// number, not the hand's id: a hand can end one pinch and begin another between two frames.
    var pinchSerial = 0
    /// True on exactly one frame of every pinch that got past being taken back as a fist: the frame it no
    /// longer can be (the engine watched it for 150 ms), or the frame it ends by the fingers opening if that
    /// comes first. The engine decides it on the packets, so it does not depend on when the display reads.
    /// Never true for a pinch cancelled before that. (A committed pinch can still end `cancelled` later, when
    /// the hand is lost; after a stall both can arrive on one frame.) Click, confirm and count on this, at
    /// `pressPos`.
    var committed = false
    /// On the frame `committed` is true: how long ago the hand did what the engine decided it on, seconds: the
    /// time the event waited to be delivered (the display may have been away) plus, where the source knows it,
    /// how old its packet already was on arrival (review 08, finding 6). What a commit asks for is done where
    /// the pointer is NOW, so whoever cannot undo it (a button pressed on the desktop) does not carry out an
    /// old one (review 07, finding 5). 0 on other frames.
    var commitAge = 0.0
    /// On the frame `began` is true: how long ago the pinch began, counted the same way. For whoever must know
    /// what was on screen when the fingers closed (Targets), not when the frame heard of it. 0 on other frames.
    var beganAge = 0.0
    /// On the frame `ended` is true: how long ago the fingers opened, counted the same way and from the sample
    /// the engine dates the release to (it can be several packets before the one that decided it); for a hand
    /// that was lost, how long ago it was last seen. The release happened at `InputFrame.time - endedAge`.
    /// A commit that comes with the release (a quick click) has this age too (review 10, finding 11). 0 on
    /// other frames, and for an end the reader makes up (a change of screen).
    var endedAge = 0.0
    /// The packets' own time (seconds) of the observation THIS pointer's pose is from, or nil for a pointer
    /// that comes from no packet (a scripted one). It advances only when the hand itself was seen again: a
    /// hand the engine still holds but did not see on the newest packet keeps its old value while the frame's
    /// `sampleTime` goes on with the other hand's packets (review 08, finding 8); and it is never later than
    /// the pose shown (review 10, finding 8: a hand drawn where it was six packets ago does not carry the
    /// time of its last observation; on the frame a release is reported it is the release's own observation).
    /// The mouse stand-in carries the frame's own time: it is observed on every frame. For whoever counts how
    /// long a hand has been observed (the menu's settling, the instrument's leases).
    var sampleTime: Double? = nil
    /// The hand has not been seen doing nothing since the pinches changed owner (`InputTracker.dropGestures`):
    /// what its fingers and its palm are doing was begun for somebody else. The reader already shows it with
    /// the fingers open, no fist and the palm down; a consumer that carries out commands (the palm-up menu)
    /// refuses such a hand outright. Where it is, and its landmarks, are true: it can hover.
    var fenced = false
    /// The pinch the engine holds for this hand on its newest packet (0: none), whatever is still waiting to be
    /// delivered: `isPinching` and `pinchSerial` follow the events one frame at a time, in order with the other
    /// hand's, and can be behind. For whoever must let go at once.
    var enginePinchSerial = 0
    /// -1 palm towards the phone (the normal pose) ... +1 palm up. Continuous.
    var palmFacing = -1.0
    /// Debounced palm-up state, with one-frame edges.
    var isPalmUp = false
    var palmUpBegan = false
    var palmUpEnded = false
    /// Where the hand points in the horizontal plane (wrist to middle knuckle), radians: 0 towards the screen,
    /// positive to the user's right. Continuous per hand (unwrapped), so differences are safe to use as a dial.
    var heading = 0.0
    /// 0 thumb and index apart ... 1 touching. Continuous: for feedback before and during a pinch.
    var pinchAmount = 0.0

    func px(_ size: CGSize) -> CGPoint { CGPoint(x: pos.x * size.width, y: pos.y * size.height) }
    /// What to keep a pinch under (a grab, a press waiting for its commit, a stroke): `pinchSerial`, or, for a
    /// pointer that carries none (scripted checks written before pinches were numbered), a number made from
    /// the hand's id that no real pinch has. One rule for every consumer, so that they agree.
    var pinchKey: Int { pinchSerial != 0 ? pinchSerial : Int.min / 2 + id }

    /// This hand as if its fingers were open and had been: no pinch, no event of one, and nothing else a
    /// consumer could act on that the pinch brought with it: the fist flag (it used to be "no outer finger
    /// extended", which a pinch made with curled outer fingers is too, and Paint clears its canvas on a fist:
    /// review 07, finding 4; it is the engine's real fist now, and still cleared here), the aperture and the
    /// pinch point, which say the fingers are together. The landmarks (`hand`) stay: they are for drawing the
    /// hand and for the water and the particles to flow around it.
    mutating func removePinch() {
        isPinching = false; began = false; ended = false; committed = false
        cancelled = false; cancelledAsFist = false; pinchIsProvisional = false; pinchSerial = 0
        pressPos = nil; dragPos = nil; releaseVelocity = nil; pinchAmount = 0
        isFist = false; aperture = max(aperture, 1); pinchPos = pos
    }

    func pressPx(_ size: CGSize) -> CGPoint { let p = pressPos ?? pos; return CGPoint(x: p.x * size.width, y: p.y * size.height) }
    func dragPx(_ size: CGSize) -> CGPoint { let p = dragPos ?? pos; return CGPoint(x: p.x * size.width, y: p.y * size.height) }
    func pinchPx(_ size: CGSize) -> CGPoint { CGPoint(x: pinchPos.x * size.width, y: pinchPos.y * size.height) }
}

struct InputFrame {
    /// When this frame was made (the display's clock): it advances on every frame, new hands or not.
    var time: Double
    var pointers: [Pointer]
    var imageSize: CGSize
    var engineTwoHand: TwoHandGesture?
    /// The time of the newest packet the hands were read from (the packets' own clock, seconds), or nil when
    /// there is none (no source, the mouse stand-in alone, a scripted frame). It advances only when something
    /// new was seen: two frames with the same value show the same observation twice. For whoever counts how
    /// long something has been observed (the palm-up menu's settling) rather than how long it has been drawn.
    var sampleTime: Double? = nil

    static let empty = InputFrame(time: 0, pointers: [], imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil)

    var pinching: [Pointer] { pointers.filter(\.isPinching) }

    /// The same hands with every pinch taken out, for a consumer the pinches are not meant for (they are
    /// somebody else's on this frame: see `AppModel.route`). Nothing begins, commits or ends for it.
    func withoutPinches() -> InputFrame {
        var out = self
        for i in out.pointers.indices { out.pointers[i].removePinch() }
        out.engineTwoHand = nil
        return out
    }

    /// The same moment with nobody in it, for a consumer the hands are not meant for at all: while a hand
    /// clicks on the Mac's desktop, nothing it does is a gesture in the demo behind it, hovering included (a
    /// hand over the instrument plays it, a hand over the water pushes it, a fist clears the canvas).
    func withoutHands() -> InputFrame {
        var out = self
        out.pointers = []
        out.engineTwoHand = nil
        return out
    }
}

/// Mouse fallback: the mouse is a cursor, the button is a pinch. Holding Option adds a second pointer mirrored
/// through the canvas centre, also pinching: two-hand scale/rotate without hands.
struct MouseState {
    var pos: CGPoint?        // canvas-normalised
    var down = false
    var option = false
    var downCount = 0        // presses since last read (clicks shorter than a frame)
    var upCount = 0
}

/// Turns what the pipeline hands over once per display frame into pointers with began / committed / ended.
///
/// The events are the engine's own, read in the order they happened, each paired to its pinch by the pinch's
/// number; the tracker never infers one by comparing two frames, and the only thing it ever makes up is a
/// cancellation. What a display frame can say about one hand is limited (one pinch: began, committed, ended,
/// or all three for a quick click), and a consumer reads the pointers of a frame in the order of their ids,
/// so when more happened since the last frame than a frame can say in the order it happened (a stall), the
/// rest waits for the next frame. `isPinching` is always what the events delivered so far add up to, while
/// the position is always the newest. A hand the engine still holds but did not see on the newest packet
/// stays where it was. Whatever is held ends, cancelled, when the stream starts again (seek, loop, another
/// source, other settings), when the source stops (the pipeline reports it), or when the app asks
/// (`dropGestures`).
///
/// How late can something be delivered? A pinch that began and ended more than `maxEventAge` ago without
/// either having been delivered (the display was not reading) is dropped whole: nobody was shown it, and a
/// click carried out a third of a second late lands on something else. What a consumer already holds is
/// always ended by its own end, however old, with its velocity. What is left can only be a few pinches per
/// hand, one per frame.
final class InputTracker {
    /// A pinch a consumer has been told began: its number, whether its commit was delivered, and the state
    /// it began with (its press point belongs to it for as long as it lasts).
    private struct Hold { var serial: Int; var committed = false; var began: HandState }
    /// By hand: the pinch the consumers have been told began and not yet that it ended.
    private var held: [Int: Hold] = [:]
    /// Events not delivered yet, in the order they happened.
    private var pending: [HandEvent] = []
    private var lastPointers: [Int: Pointer] = [:]
    private var generation = -1
    private var resetRequested = false
    private var dropRequested = false
    private var spatial: [Int: SpatialEstimator] = [:]
    private var mouseSpatial = SpatialEstimator()
    /// The fence. Hands that were doing something when the consumers changed (`dropGestures`): holding a pinch
    /// (with that pinch's number), a fist, or fingers nobody could see after a pinch made before the change.
    /// What they were doing is nobody's any more, and until such a hand has been SEEN doing nothing it carries
    /// nothing a consumer could take for a gesture of its own: not the closed fingers (the instrument plays
    /// on them), not a fist (review 08, finding 3: a pinch that had been dragging on the desktop cleared the
    /// Paint canvas half a second after clicks were switched off, still held; review 09, finding 3: so did
    /// the fist a provisional pinch was taken back as), not a palm turned up (review 10, finding 7: shown
    /// "open", it could open the menu and choose).
    ///
    /// It ends when the hand was seen in a neutral pose after the change, on any packet, read by the display
    /// or not (`PipelineSnapshot.neutralAt`); when the hand makes a pinch of its own after the change (the
    /// engine lets one begin only after seeing the fingers open); when the pinch it was put up for turns out
    /// to have ended, by the fingers opening, before the change (a click that was complete, only not yet
    /// delivered); or when the engine no longer follows that identity. Not because the reader showed no
    /// pointer for it on some frame (review 10, finding 4: one packet without the hand used to remove it).
    /// A hand that was doing nothing at the change is never fenced, whatever it does afterwards, and neither
    /// is a click that was whole before it.
    private struct Fence { var serial: Int }
    private var fenced: [Int: Fence] = [:]
    /// When the consumers last changed (`dropGestures`), host clock: what the hand did after it is the new
    /// consumer's, on whichever read it arrives.
    private var dropAt = -Double.infinity
    private var mouseWasDown = false, mirrorWasDown = false
    /// The stand-in was read on the last frame (switched on, and the mouse over the canvas).
    private var mouseWasEnabled = false
    /// The mouse fallback was switched off with its button down: the button must come up before it counts again.
    private var mouseNeedsRelease = false
    static let mouseID = 1000, mirrorID = 1001       // the engine's identities stay below `Config.idLimit` (1000)
    static let pendingLimit = 64
    /// See the class comment.
    static let maxEventAge = 0.3
    /// The mouse stand-in's pinch numbers: negative, counting down, one per press.
    private var mouseSerial = 0, mouseHeldSerial = 0, mirrorHeldSerial = 0
    /// Whole pinches dropped because they were too old when the display read again.
    private(set) var droppedStale = 0

    /// The engine was reset or reconfigured: on the next update whatever is held ends, cancelled.
    func reset() { resetRequested = true }

    /// Whatever is held ends, cancelled, on the next update, and what is waiting to be delivered is dropped;
    /// the hands stay. A pinch still physically held is over for the consumers: the fingers must open and
    /// close again. For a change of screen: a pinch made for one screen must not act on the next.
    ///
    /// The boundary is `now`, the moment the consumers changed, not the next read and not the moment somebody
    /// noticed. A pinch belongs to whoever had the pinches when the fingers CLOSED (`HandEvent.happenedAt`
    /// of its begin; review 10, finding 3: it used to be when the packet that decided it arrived, a dwell
    /// and a packet's age later, so a pinch begun 12 ms before clicks were switched on clicked). That is
    /// asked of every begin on every read from here on, not only on the next one: a packet from before the
    /// change can be handed over after the read that follows it.
    func dropGestures(at now: Double = hostNow()) { dropRequested = true; dropAt = max(dropAt, now) }

    /// Events waiting for a later frame (0 unless the display stalled).
    var backlog: Int { pending.count }

    /// Forgets every hold and everything waiting (each waiting event is shown to `note` first). Returns the
    /// hands that were holding, with their pinch's number.
    private func cancelHeld(noting note: (HandEvent) -> Void = { _ in }) -> [Int: Int] {
        let ids = held.mapValues(\.serial)
        pending.forEach(note)
        held.removeAll(); pending.removeAll()
        return ids
    }

    /// `now`: the host clock, for the age of what is delivered.
    func update(snapshot s: PipelineSnapshot?, mouse: inout MouseState, mouseEnabled: Bool, mapping: ImageMapping, time: Double,
                now: Double = hostNow()) -> InputFrame {
        var out: [Pointer] = []
        var imageSize = CGSize(width: 1920, height: 1080)
        var two: TwoHandGesture?
        let dropping = dropRequested
        dropRequested = false
        if let s {
            if let p = s.packet, p.imageWidth > 0, p.imageHeight > 0 { imageSize = CGSize(width: Int(p.imageWidth), height: Int(p.imageHeight)) }
            // hands whose pinch ends on this frame without an event of the engine (with the pinch's number):
            // cancelled, never a click
            var cancelNow: [Int: Int] = [:]
            if s.generation != generation || resetRequested {
                cancelNow.merge(cancelHeld()) { a, _ in a }
                spatial.removeAll(); fenced.removeAll()
                generation = s.generation; resetRequested = false
            }
            // Hands to fence on this read, with the pinch they must not carry (see `fenced`).
            var stale: [Int: Int] = [:]
            // Old pinches that ended, by the fingers opening, before the change: complete, nothing to fence.
            var whole = Set<Int>()
            // The old consumer's pinches met on this read.
            var foreign = Set<Int>()
            func old(_ e: HandEvent) {
                foreign.insert(e.serial)
                stale[e.id] = e.serial
                if e.kind == .ended, !e.state.cancelled, e.happenedAt <= dropAt { whole.insert(e.serial) }
            }
            if dropping {
                // A change of consumer: what is held ends, and nothing that was waiting is delivered to the new
                // one. All of it happened before the change (it was read before it).
                let dropped = cancelHeld(noting: old)
                for (id, serial) in dropped where stale[id] == nil { stale[id] = serial }
                foreign.formUnion(dropped.values)
                cancelNow.merge(dropped) { a, _ in a }
            }
            // What the pipeline hands over now. A pinch whose fingers closed before the last change is the old
            // consumer's whenever it arrives: nothing of it is delivered, and its hand is fenced.
            for e in s.events {
                if e.kind == .began, e.happenedAt <= dropAt { foreign.insert(e.serial) }
                if foreign.contains(e.serial) { old(e); continue }
                // (an end that arrives on a later read than its begin did: it may say the pinch was whole)
                if e.kind == .ended, !e.state.cancelled, e.happenedAt <= dropAt, fenced[e.id]?.serial == e.serial { fenced[e.id] = nil }
                pending.append(e)
            }
            stale = stale.filter { !whole.contains($0.value) }
            // Too old to be carried out: pinches that began and ended before anyone could be shown them.
            if let oldest = pending.first, now - oldest.at > Self.maxEventAge {
                let begins = Set(pending.filter { $0.kind == .began }.map(\.serial))
                let stale = Set(pending.filter { $0.kind == .ended && now - $0.at > Self.maxEventAge && begins.contains($0.serial) }.map(\.serial))
                if !stale.isEmpty { pending.removeAll { stale.contains($0.serial) }; droppedStale += stale.count }
            }
            if pending.count > Self.pendingLimit { cancelNow.merge(cancelHeld()) { a, _ in a } }

            // Deliver what a frame can say, in order. `highest`: the highest hand that has been given an event
            // on this frame (a forced cancellation is one); an event of a lower hand would be read before it,
            // so it waits (and all after it).
            struct Edge {
                var began: HandState?; var beganAge = 0.0; var committed = false; var committedAge = 0.0
                var ended: HandState?; var endedAge = 0.0
            }
            // how long ago the hand did it: see `HandEvent.happenedAt`
            func age(_ e: HandEvent) -> Double { max(now - e.at, 0) + e.captureAge + e.edgeAge }
            var edges: [Int: Edge] = [:]
            var highest = cancelNow.keys.max() ?? Int.min
            var taken = 0
            deliver: while taken < pending.count {
                let e = pending[taken]
                let hold = held[e.id]
                switch e.kind {
                case .began:
                    // one pinch per hand per frame; and a begin while another pinch of this hand is held means
                    // its end never came: that one ends here, cancelled, and the new one begins on the next frame
                    if let hold { held[e.id] = nil; cancelNow[e.id] = hold.serial; break deliver }
                    if edges[e.id] != nil || cancelNow[e.id] != nil || e.id < highest { break deliver }
                    edges[e.id] = Edge(began: e.state, beganAge: age(e))
                    held[e.id] = Hold(serial: e.serial, began: e.state)
                case .committed:
                    guard let hold, hold.serial == e.serial, !hold.committed else { taken += 1; continue deliver }
                    if e.id < highest { break deliver }
                    edges[e.id, default: Edge()].committed = true
                    edges[e.id]?.committedAge = age(e)
                    held[e.id]?.committed = true
                case .ended:
                    guard let hold, hold.serial == e.serial else { taken += 1; continue deliver }
                    if e.id < highest { break deliver }
                    edges[e.id, default: Edge()].ended = e.state
                    edges[e.id]?.endedAge = age(e)
                    held[e.id] = nil
                }
                highest = max(highest, e.id)
                taken += 1
            }
            pending.removeFirst(taken)
            // A pinch that began and was cancelled before it committed, all since the last frame: for the
            // consumers it never happened (there is nothing to undo).
            for (id, e) in edges where e.began != nil && !e.committed && e.ended?.cancelled == true { edges[id] = nil }
            // which pinch each edge belongs to
            var serials: [Int: Int] = cancelNow
            for (id, e) in edges { serials[id] = e.began?.pinchSerial ?? e.ended?.pinchSerial ?? held[id]?.serial ?? serials[id] }
            for (id, hold) in held { serials[id] = hold.serial }

            let frame = s.frame
            // The hands on the newest packet. A hand that has just let go is still there (its state says
            // `.ended` until the next packet), also one whose pinch ended because its fingertips were out of
            // sight for too long while the palm is still followed (it used to vanish for a frame). An ending
            // the engine reports for a hand that is NOT on the packet is an event only.
            var hands: [Int: HandState] = [:]
            for h in frame?.hands ?? [] where hands[h.id] == nil {
                let reportedOnly = h.pinch == .ended && h.cancelled && !h.cancelledAsFist && !(h.observedAt != nil && h.observedAt == frame?.time)
                if !reportedOnly { hands[h.id] = h }
            }
            var unseen: [Int: HandState] = [:]
            for h in frame?.unseen ?? [] { unseen[h.id] = h }
            if dropping {
                // the pinches the engine holds now that were not begun after the change, and the fists
                let begunSince = Set(pending.filter { $0.kind == .began }.map(\.serial))
                for h in Array(hands.values) + Array(unseen.values) {
                    if h.isPinching, h.pinch != .ended, h.pinchSerial != 0, !begunSince.contains(h.pinchSerial) { stale[h.id] = h.pinchSerial }
                    else if h.isFist, stale[h.id] == nil { stale[h.id] = 0 }
                }
            }
            for (id, serial) in stale { fenced[id] = Fence(serial: serial) }
            // What the consumers hold must be a pinch the engine holds or one whose end is waiting. It always
            // is; if it ever is not, that hold ends here, cancelled.
            let waiting = Set(pending.map(\.serial))
            for (id, hold) in held where !waiting.contains(hold.serial) {
                let engine = hands[id] ?? unseen[id]
                if engine?.isPinching != true || engine?.pinchSerial != hold.serial { held[id] = nil; cancelNow[id] = hold.serial; serials[id] = hold.serial }
            }
            // the engine's two-hand gesture describes its newest state, which the pointers match only when
            // nothing is waiting
            two = pending.isEmpty ? frame?.twoHand : nil

            var live = Set<Int>()
            for id in Set(hands.keys).union(unseen.keys).union(edges.keys).union(cancelNow.keys).union(held.keys).sorted() {
                let h = hands[id], u = unseen[id], edge = edges[id], hold = held[id]
                let dropped = cancelNow[id] != nil
                let flagged = hold != nil || edge != nil || dropped
                // The state the pose is taken from: the hand on the newest packet; or the release being
                // reported; or, for a hand that is not on the newest packet, what the engine last saw of it.
                var seen: HandState? = h ?? edge?.ended
                if seen == nil {
                    // Not on the newest packet. If the reader has drawn the engine's last observation of it, the
                    // hand stays exactly as drawn (and keeps that observation's time). If the engine saw it
                    // again after that, between two reads, or the reader never drew it, it is built from what
                    // the engine keeps (review 10, finding 8: the old copy used to be shown under the newer
                    // observation's time, and a hand never drawn was left out).
                    if edge?.began == nil, var last = lastPointers[id], u.map({ $0.observedAt == last.sampleTime }) ?? true {
                        last.began = false; last.palmUpBegan = false; last.palmUpEnded = false
                        last.ended = false; last.cancelled = false; last.cancelledAsFist = false; last.releaseVelocity = nil
                        last.committed = edge?.committed ?? false
                        last.commitAge = edge?.committedAge ?? 0
                        last.beganAge = 0; last.endedAge = 0
                        last.enginePinchSerial = u.map { $0.isPinching ? $0.pinchSerial : 0 } ?? 0
                        last.isPinching = hold != nil
                        last.pinchIsProvisional = hold.map { !$0.committed } ?? false
                        last.pinchSerial = flagged ? (serials[id] ?? 0) : 0
                        if dropped {
                            last.ended = true; last.cancelled = true; last.releaseVelocity = .zero
                        } else if u == nil && hold == nil {
                            continue
                        }
                        live.insert(id)
                        out.append(last)
                        continue
                    }
                    seen = u ?? edge?.began
                }
                guard let base = seen else { continue }
                live.insert(id)
                var p = Pointer(id: id, pos: mapping.map(base.cursor), pressPos: base.pressPoint.map(mapping.map),
                                dragPos: base.dragCursor.map(mapping.map), pinchPos: mapping.map(base.pinchPoint), isPinching: hold != nil,
                                began: edge?.began != nil, ended: edge?.ended != nil || dropped, isRight: base.isRight,
                                isFist: base.isFist, aperture: base.aperture, size: base.size, isMouse: false, hand: base.hand)
                spatial[id, default: SpatialEstimator()].fill(&p, hand: base, mapping: mapping, imageSize: imageSize, time: time)
                p.pinchSerial = flagged ? (serials[id] ?? 0) : 0
                // The press point and the drag position are the pinch's own. While events wait, the newest
                // sample can already belong to a later pinch of this hand (or to none): then they come from
                // the state this pinch began with, not from the sample.
                if let hold, h?.pinchSerial != hold.serial {
                    p.pressPos = hold.began.pressPoint.map(mapping.map)
                    p.dragPos = hold.began.dragCursor.map(mapping.map)
                }
                if let b = edge?.began, h == nil || edge?.ended != nil || h?.pinchSerial != b.pinchSerial {
                    p.pressPos = b.pressPoint.map(mapping.map)
                    if edge?.ended == nil { p.dragPos = b.dragCursor.map(mapping.map) }
                }
                if let e = edge?.ended {
                    // the release as the engine saw it: where, how, and with what velocity
                    p.pos = mapping.map(e.cursor); p.pinchPos = mapping.map(e.pinchPoint)
                    if let press = e.pressPoint { p.pressPos = mapping.map(press) }
                    p.dragPos = e.dragCursor.map(mapping.map)
                    p.space = SpatialEstimator.user(e.space, mapping)
                    p.cancelled = e.cancelled; p.cancelledAsFist = e.cancelledAsFist
                    // no velocity known (the hand had only just appeared): it is let go, not thrown
                    p.releaseVelocity = e.cancelledAsFist ? .zero : (e.releaseVelocity.map { SpatialEstimator.user($0, mapping) } ?? .zero)
                } else if dropped {
                    p.cancelled = true; p.releaseVelocity = .zero
                }
                p.committed = edge?.committed ?? false
                p.commitAge = edge?.committedAge ?? 0
                p.beganAge = edge?.beganAge ?? 0
                p.endedAge = edge?.endedAge ?? 0
                // the time of the observation the pose is from (see `Pointer.sampleTime`)
                p.sampleTime = (edge?.ended ?? base).observedAt ?? (h != nil ? frame?.time : lastPointers[id]?.sampleTime)
                p.enginePinchSerial = (h ?? unseen[id]).map { $0.isPinching ? $0.pinchSerial : 0 } ?? 0
                p.pinchIsProvisional = hold.map { !$0.committed } ?? false
                out.append(p)
            }
            // The fence (see `fenced`). It is ended by what was seen, for every fenced hand, shown or not;
            // and it is applied to everything that goes out.
            for (id, fence) in fenced {
                let followed = hands[id] != nil || unseen[id] != nil
                let neutral = s.neutralAt[id].map { $0 > dropAt } ?? false
                let own = out.first { $0.id == id }.map { ($0.began || $0.isPinching) && $0.pinchSerial != fence.serial } ?? false
                if !followed || neutral || own { fenced[id] = nil }
            }
            for k in out.indices {
                let id = out[k].id
                guard fenced[id] != nil else {
                    // the frame it ends on, with the palm already up: that is when the palm turns up for the consumers
                    if lastPointers[id]?.fenced == true, out[k].isPalmUp, !out[k].isMouse { out[k].palmUpBegan = true; out[k].palmUpEnded = false }
                    continue
                }
                out[k].fenced = true
                out[k].isFist = false; out[k].aperture = max(out[k].aperture, 1); out[k].pinchAmount = 0; out[k].pinchPos = out[k].pos
                out[k].isPalmUp = false; out[k].palmUpBegan = false; out[k].palmUpEnded = false
            }
            // (the engine's two-hand gesture is made of the pinches themselves: not with a fenced hand's)
            if fenced.keys.contains(where: { (hands[$0] ?? unseen[$0])?.isPinching == true }) { two = nil }
            spatial = spatial.filter { live.contains($0.key) }
        } else {
            fenced.removeAll()
        }
        if mouseEnabled, let p = mouse.pos {
            // The stand-in comes back (it is off while a hand drives the Mac's pointer, and while the mouse is
            // outside the canvas) with the button down: that press was not made here.
            if !mouseWasEnabled {
                if mouse.down { mouseNeedsRelease = true }
                mouse.downCount = 0; mouse.upCount = 0
            }
            mouseWasEnabled = true
            // A change of screen: what the button held ends cancelled, for the mouse and for its mirror, and the
            // button has to come up before it presses again. That goes for a press nobody has read yet too
            // (made since the last frame, held or already let go): it was made on the old screen (review 07,
            // finding 13).
            var mouseDropped = false, mirrorDropped = false
            if dropping {
                mouseDropped = mouseWasDown; mirrorDropped = mirrorWasDown
                mouseWasDown = false; mirrorWasDown = false
                if mouse.down || mouseDropped { mouseNeedsRelease = true }
                mouse.downCount = 0; mouse.upCount = 0
            }
            if mouseNeedsRelease, !mouse.down { mouseNeedsRelease = false }
            let prev = mouseWasDown
            let cur = mouse.down && !mouseNeedsRelease
            // a press since the last frame, already let go or not; a button held throughout is one press
            let began = !prev && (cur || (mouse.downCount > 0 && !mouseNeedsRelease))
            let ended = (prev || began) && !cur
            mouseWasDown = cur
            var m = Pointer(id: Self.mouseID, pos: p, pinchPos: p, isPinching: cur, began: began, ended: ended, isRight: true,
                            isFist: false, aperture: cur ? 0.1 : 1.0, size: 0.25, isMouse: true, hand: nil)
            m.committed = began          // a button is never taken back
            if began { mouseSerial -= 1; mouseHeldSerial = mouseSerial }
            if mouseDropped { m.ended = true; m.cancelled = true; m.releaseVelocity = .zero }
            m.pinchSerial = (began || ended || cur || mouseDropped) ? mouseHeldSerial : 0
            m.enginePinchSerial = cur ? mouseHeldSerial : 0
            m.sampleTime = time
            mouseSpatial.fillMouse(&m, time: time)
            if mouseDropped { m.releaseVelocity = .zero }
            out.append(m)
            let mirrorOn = mouse.option && cur
            if mirrorOn || mirrorWasDown || mirrorDropped {
                let q = CGPoint(x: 1 - p.x, y: 1 - p.y)
                var mirror = Pointer(id: Self.mirrorID, pos: q, pinchPos: q, isPinching: mirrorOn, began: mirrorOn && !mirrorWasDown,
                                     ended: (!mirrorOn && mirrorWasDown) || mirrorDropped, isRight: false, isFist: false,
                                     aperture: mirrorOn ? 0.1 : 1.0, size: 0.25, isMouse: true, hand: nil)
                mirror.committed = mirror.began
                if mirror.began { mouseSerial -= 1; mirrorHeldSerial = mouseSerial }
                mirror.pinchSerial = mirrorHeldSerial
                mirror.enginePinchSerial = mirrorOn ? mirrorHeldSerial : 0
                mirror.sampleTime = time
                if mirrorDropped { mirror.cancelled = true }
                if mirror.ended { mirror.releaseVelocity = .zero }
                mirrorWasDown = mirrorOn
                out.append(mirror)
            }
        } else {
            // the mouse fallback went away with its button down: what it held ends, cancelled, and the button
            // has to come up before it presses again
            for (id, down) in [(Self.mouseID, mouseWasDown), (Self.mirrorID, mirrorWasDown)] where down {
                guard var last = lastPointers[id] else { continue }
                last.isPinching = false; last.began = false; last.committed = false; last.ended = true; last.cancelled = true
                last.releaseVelocity = .zero
                last.pinchSerial = id == Self.mouseID ? mouseHeldSerial : mirrorHeldSerial
                out.append(last)
            }
            if mouseWasDown { mouseNeedsRelease = true }
            mouseWasDown = false; mirrorWasDown = false
            mouseWasEnabled = false
            mouseSpatial = SpatialEstimator()
        }
        mouse.downCount = 0; mouse.upCount = 0
        lastPointers = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return InputFrame(time: time, pointers: out, imageSize: imageSize, engineTwoHand: two, sampleTime: s?.frame?.time)
    }
}

/// PROVISIONAL estimates behind `Pointer`'s contract-v2 fields, one instance per hand. Kept here so the demos
/// have real values to build against; the engine will take this over with measured constants and tests.
struct SpatialEstimator {
    /// Focal length over image width for the phone's Ultra Wide mode (horizontal field of view 106.2 degrees).
    static let focalPerWidth = 0.5 / tan(106.2 * .pi / 360)
    /// Real size of what the engine calls the palm size (wrist to index knuckle, roughly), metres.
    static let palmMetres = 0.10

    private var lastTime = 0.0
    private var position: SIMD3<Double>?
    private var velocity = SIMD3<Double>(repeating: 0)
    private var history: [(t: Double, v: SIMD3<Double>)] = []

    /// The engine's camera frame (x to the image's right, y down the image, z away from the camera) as the user
    /// sits: x to their right, y up from the phone, z towards them. For positions and for velocities.
    static func user(_ v: SIMD3<Double>, _ mapping: ImageMapping) -> SIMD3<Double> {
        var x = v.x, y = v.y
        if mapping.swapXY { swap(&x, &y) }
        if mapping.flipX { x = -x }
        if mapping.flipY { y = -y }
        return SIMD3(x, v.z, y)
    }
    private var palmUp = false
    private var palmSeen = false
    private var palmSince = 0.0
    private var lastHeading: Double?
    private var heading = 0.0

    mutating func fill(_ p: inout Pointer, hand h: HandState, mapping: ImageMapping, imageSize: CGSize, time: Double) {
        let dt = lastTime == 0 ? 1.0 / 120 : min(max(time - lastTime, 1e-4), 0.1)
        lastTime = time
        let g = HandGeometry(h.hand, imageWidth: Int(imageSize.width), imageHeight: Int(imageSize.height))
        // Position and velocity in space come from the engine (ACInteraction.SpatialEstimator), which sees
        // every packet; the release velocity is filled in by the caller from the engine's `.ended` state.
        _ = dt
        p.space = Self.user(h.space, mapping)
        p.spaceVelocity = Self.user(h.spaceVelocity, mapping)
        position = p.space; velocity = p.spaceVelocity
        // Palm side: knuckle triangle winding in the raw image, by hand. Measured on takes air-flash and
        // air-room: about -0.6 with the palm towards the phone, +0.6 with the palm up.
        let w = g.points[Landmark.wrist], i = g.points[Landmark.indexMCP], k = g.points[Landmark.pinkyMCP]
        let u = i - w, v2 = k - w
        let cross = Double(u.x * v2.y - u.y * v2.x) / max(Double(simd_length(u) * simd_length(v2)), 1e-6)
        p.palmFacing = min(max(cross * (h.isRight ? 1 : -1) / 0.6, -1), 1)
        let wantUp = palmUp ? p.palmFacing > 0.1 : p.palmFacing > 0.5
        // the 120 ms of a changed palm are counted from the first sample of this hand, not from time zero
        if !palmSeen { palmSeen = true; palmSince = time }
        if wantUp == palmUp { palmSince = time } else if time - palmSince > 0.12 {
            palmUp = wantUp; palmSince = time
            p.palmUpBegan = wantUp; p.palmUpEnded = !wantUp
        }
        p.isPalmUp = palmUp
        // Heading in the horizontal plane, unwrapped.
        let m = mapping.orient(SIMD2(Double(g.points[Landmark.middleMCP].x) / Double(imageSize.width), Double(g.points[Landmark.middleMCP].y) / Double(imageSize.height)))
        let r = mapping.orient(SIMD2(Double(w.x) / Double(imageSize.width), Double(w.y) / Double(imageSize.height)))
        let raw = atan2(Double(m.x - r.x) * Double(imageSize.width), -Double(m.y - r.y) * Double(imageSize.height))
        heading += lastHeading.map { angleDelta(raw, $0) } ?? raw
        lastHeading = raw
        p.heading = heading
        p.pinchAmount = min(max((0.9 - Double(h.aperture)) / 0.75, 0), 1)
    }

    /// The mouse fallback lives on a plane 25 cm above the phone.
    mutating func fillMouse(_ p: inout Pointer, time: Double) {
        let dt = lastTime == 0 ? 1.0 / 120 : min(max(time - lastTime, 1e-4), 0.1)
        lastTime = time
        let here = SIMD3<Double>((Double(p.pos.x) - 0.5) * 0.5, 0.25, (Double(p.pos.y) - 0.5) * 0.3)
        if let last = position { velocity += ((here - last) / dt - velocity) * (1 - exp(-dt / 0.04)) }
        position = here
        history.append((time, velocity))
        history.removeAll { time - $0.t > 0.15 }
        p.space = here
        p.spaceVelocity = velocity
        if p.ended { p.releaseVelocity = history.max { simd_length_squared($0.v) < simd_length_squared($1.v) }?.v ?? velocity }
        p.pinchAmount = p.isPinching ? 1 : 0
    }
}

/// Two pinching pointers, measured in canvas pixels (aspect-correct), for scale / rotate / pan.
struct TwoPointerGesture {
    var a: Int, b: Int
    var midpoint: CGPoint
    var distance: Double
    var angle: Double

    init?(_ p: Pointer, _ q: Pointer, size: CGSize) {
        let (first, second) = p.id < q.id ? (p, q) : (q, p)
        let pa = first.px(size), pb = second.px(size)
        a = first.id; b = second.id
        midpoint = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
        let dx = Double(pb.x - pa.x), dy = Double(pb.y - pa.y)
        distance = (dx * dx + dy * dy).squareRoot()
        angle = atan2(dy, dx)
        if distance < 1 { return nil }
    }
}

/// Smallest signed difference between two angles.
@inline(__always) func angleDelta(_ a: Double, _ b: Double) -> Double {
    var d = a - b
    while d > .pi { d -= 2 * .pi }
    while d < -.pi { d += 2 * .pi }
    return d
}

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    var length: CGFloat { (x * x + y * y).squareRoot() }
    func rotated(_ a: CGFloat) -> CGPoint { CGPoint(x: x * cos(a) - y * sin(a), y: x * sin(a) + y * cos(a)) }
}
