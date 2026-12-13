// What happened on the desk, said in the workspace's own terms: "two taps on Lamp", "the cap was turned by
// four degrees", "a knock on the left corner". Frames in, events out; what the events DO is the mapping
// engine's business.
//
// A touch belongs to the region it lands on (the one with the highest priority where several overlap, then
// the smallest) until it lifts, wherever it slides meanwhile, as on a trackpad. A known thing on the desk is
// itself a target: its outline is a region nobody had to draw, which moves with it, and regions attached to
// it move and turn with it too. What lands on nothing belongs to `Workspace.everywhere`.
//
// Each kind of region reads its touches its own way:
//   trackpad             `TrackpadRecognizer` (its output is returned apart: it drives the pointer directly),
//                        and its swipes and many-finger taps also come out as events, to be mapped
//   button, a thing,     taps (counted: a second tap soon after the first, near it, is `tap(count: 2)`),
//   everywhere           holds, swipes, and touch down / up
//   slider, pad, canvas  `slide`, one per finger, with where the finger is across the region (0...1)
//
// A knock is a sound; where it fell is where the hand that made it was. And things themselves: put down,
// taken away, turned, slid.
import Foundation
import simd

public struct SurfaceInteractor: Sendable {
    public struct Tuning: Sendable {
        /// A tap: every finger down and up again within this long, none having gone further than `tapTravel`.
        public var tapTime = 0.30
        public var tapTravel = 0.010
        /// Fingers resting this long without sliding: a hold (and then no tap when they lift).
        public var holdTime = 0.60
        /// A tap or a knock this soon after the one before, on the same target (and, for taps, this near and
        /// with as many fingers), counts one more.
        public var multiGap = 0.40
        public var multiReach = 0.05
        public var swipeTravel = 0.04
        public var swipeDominance = 2.0
        /// A thing must be seen this long before it is "placed", and unseen this long before it is "removed"
        /// (a hand passing over it hides it for a moment).
        public var placeDwell = 0.30
        public var removeAfter = 0.80
        /// Things on the desk when the session starts are simply there: nothing is "placed" for this long.
        public var warmUp = 1.0
        /// A thing is being turned once it has turned this far (radians), slid once it has gone this far
        /// (metres), and has stopped when it has not changed for `rest`.
        public var turnStart = 0.05
        public var moveStart = 0.006
        public var rest = 0.35
        /// A finger this near a thing's outline is on it (outlines are a little tight, and a finger is wide).
        public var thingMargin = 0.008
        public var knockConfidence = 0.5
        public var trackpad = TrackpadRecognizer.Tuning()
        public init() {}
    }

    public struct TrackpadOutput: Equatable, Sendable {
        public var region: String
        public var event: TrackpadEvent
    }

    public struct Output: Sendable {
        public var events: [InteractionEvent] = []
        public var trackpad: [TrackpadOutput] = []
        /// Where each enabled region is on this frame (one attached to a thing that is away is absent), and
        /// each known thing on the desk under its own id.
        public var regionsNow: [String: Shape] = [:]
        /// The editor can show the actual winner of overlapping areas. A
        /// sliding finger stays with the control where it first landed.
        public var indexTargets: [Int: String] = [:]
        /// The known things on the desk.
        public var present: Set<String> = []
    }

    public var tuning: Tuning

    private struct Session: Sendable {
        var start: Double
        var peak = 0
        var travel = 0.0
        var landed: [Int: SIMD2<Double>] = [:]
        var from: SIMD2<Double>           // the middle of the fingers when the last one landed
        var last: SIMD2<Double>
        var held = false
        var swiped = false
    }
    private struct Count: Sendable { var time: Double; var at: SIMD2<Double>; var count: Int; var fingers: Int }
    private struct Seen: Sendable {
        var track: Int
        var first: Double
        var last: Double
        var present = false
        var centre: SIMD2<Double>
        var angle: Double?
        var outline: [SIMD2<Double>]
        // being turned, being slid
        var turnFrom: Double?
        var turning = false
        var turnChanged = 0.0
        var moveFrom: SIMD2<Double>
        var moving = false
        var moveChanged = 0.0
        var hidden = false                // under a hand, or out of sight, on the frame before
    }

    private var owner: [Int: String] = [:]
    private var sliding: [Int: SIMD2<Double>] = [:]           // a finger on a slider or pad: its last value
    private var drawing: [Int: InteractionEvent] = [:]        // last contact on the canvas, including its time
    private var sessions: [String: Session] = [:]
    private var taps: [String: Count] = [:]
    private var knocks: [String: Count] = [:]
    private var pads: [String: TrackpadRecognizer] = [:]
    private var padOwner: (region: String, hand: Int)?
    private var depthTips: Set<Int> = []
    private var interruptedTips: [Int: Double] = [:]  // last seen, in seconds
    private var things: [String: Seen] = [:]
    /// Where each hand's knuckle has been lately: a knock is heard a little after it was made, and is placed
    /// where the hand was THEN.
    private var trails: [Int: [(time: Double, at: SIMD2<Double>)]] = [:]
    private var started: Double?
    private var lastTime: Double?

    public init(tuning: Tuning = Tuning()) { self.tuning = tuning }

    /// Losing the camera or changing its coordinate frame is not a removal.
    /// Forget the object poses without disturbing touch-only controls.
    public mutating func forgetObjects() {
        things.removeAll()
        started = nil
    }

    /// A tuning edit invalidates relative anchors. Resting fingers keep their region until they lift.
    public mutating func cancelTrackpads() -> [TrackpadOutput] {
        var ended: [TrackpadOutput] = []
        for (id, var pad) in pads {
            ended += pad.cancel().map { TrackpadOutput(region: id, event: $0) }
        }
        pads = [:]
        padOwner = nil
        depthTips = []
        return ended
    }

    /// When the desk frame changes, discard button sessions without a release. Finish each
    /// canvas stroke at its last contact in the old frame.
    public mutating func cancelRegionContacts() -> [InteractionEvent] {
        sessions.removeAll()
        taps.removeAll()
        owner.removeAll()
        sliding.removeAll()
        interruptedTips.removeAll()
        defer { drawing.removeAll() }
        return drawing.values.map { last in
            var end = last
            end.phase = .ended
            return end
        }
    }

    public mutating func step(_ frame: SurfaceFrame, workspace: Workspace) -> Output {
        var out = Output()
        let t = frame.time
        defer { lastTime = t }
        if started == nil { started = t }
        let kinds = Dictionary(workspace.regions.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })

        seeThings(frame, workspace: workspace, into: &out)

        // where everything is now
        for r in workspace.regions where r.isEnabled {
            if let thingID = r.attachedTo {
                guard let thing = workspace.things.first(where: { $0.id == thingID }), let s = things[thingID], s.present else { continue }
                out.regionsNow[r.id] = r.shape.moved(by: s.centre - thing.homeCentre, turnedBy: (s.angle ?? thing.homeAngle) - thing.homeAngle, about: thing.homeCentre)
            } else {
                out.regionsNow[r.id] = r.shape
            }
        }
        var thingShapes: [String: Shape] = [:]
        for (id, s) in things where s.present {
            thingShapes[id] = s.outline.count >= 3 ? .polygon(s.outline) : .circle(centre: s.centre, radius: 0.02)
        }
        // Where several things could take a touch: the higher priority; then what travels with a thing, then the
        // thing itself, then a place on the desk (a paper button laid on the trackpad is still a button); then
        // the smaller.
        var layers: [(id: String, shape: Shape, priority: Int, layer: Int)] = []
        for r in workspace.regions { if let shape = out.regionsNow[r.id] { layers.append((r.id, shape, r.priority, r.attachedTo == nil ? 0 : 2)) } }
        for (id, shape) in thingShapes { layers.append((id, shape, 0, 1)) }
        let margin = tuning.thingMargin
        func target(at p: SIMD2<Double>) -> String {
            var best: (id: String, priority: Int, layer: Int, area: Double)?
            for l in layers {
                var inside = l.shape.contains(p)
                if !inside, l.layer == 1 {
                    if case .polygon(let pts) = l.shape { inside = Self.distance(p, toOutline: pts) <= margin } else { inside = simd_distance(l.shape.centre, p) <= 0.02 + margin }
                }
                guard inside else { continue }
                let c = (l.id, l.priority, l.layer, l.shape.area)
                if let b = best, (b.priority, b.layer, -b.area, c.0) >= (c.1, c.2, -c.3, b.id) { continue }
                best = c
            }
            return best?.id ?? Workspace.everywhere
        }

        // the hands' knuckles, kept a little while
        for h in frame.hands {
            trails[h.id, default: []].append((t, h.knuckle))
            trails[h.id]!.removeAll { t - $0.time > 0.8 }
        }
        trails = trails.filter { !$0.value.isEmpty && t - $0.value.last!.time <= 0.8 }

        // A missing depth tip cancels its pad, but the estimator can still remember it as
        // down. Wait for a lift or for that memory to expire before accepting a new landing.
        if !interruptedTips.isEmpty {
            let lost = ContactEstimator.Tuning().lost
            interruptedTips = interruptedTips.filter { t - $0.value <= lost }
            for tip in frame.touches where interruptedTips[tip.id] != nil {
                interruptedTips[tip.id] = tip.isDown ? t : nil
            }
        }
        let down = frame.touches.filter { $0.isDown && interruptedTips[$0.id] == nil }
        // There is one system pointer. Only a new landing can claim it, so the other hand
        // cannot join a scroll or take over simply by staying on the desk.
        for touch in down.sorted(by: { $0.id < $1.id }) where owner[touch.id] == nil {
            let id = target(at: touch.at)
            owner[touch.id] = id
            // A resting thumb cannot claim the pointer or join a gesture. Still count it
            // for flat-hand rejection and let it operate other kinds of regions.
            if padOwner == nil, touch.finger != .thumb, kinds[id] == .trackpad, down.filter({ $0.hand == touch.hand }).count < 5 {
                padOwner = (id, touch.hand)
            }
        }
        for tip in frame.touches where tip.finger == .index && interruptedTips[tip.id] == nil {
            out.indexTargets[tip.id] = tip.isDown ? owner[tip.id] : target(at: tip.at)
        }
        let lifted = owner.keys.filter { id in !down.contains { $0.id == id } }

        // each target's fingers
        var byTarget: [String: [SurfaceTouch]] = [:]
        for touch in down { byTarget[owner[touch.id]!, default: []].append(touch) }

        // A depth camera normally shows the lifted finger. Losing it completely, or timing
        // out with no height, is no evidence for a click. A stand-in can still lift by omission.
        if let active = padOwner {
            var lost = false
            for id in depthTips {
                if let tip = frame.touches.first(where: { $0.id == id }) {
                    if !tip.isDown && tip.height == nil { lost = true }
                } else {
                    interruptedTips[id] = lastTime
                    lost = true
                }
            }
            if lost || down.filter({ $0.hand == active.hand }).count >= 5 ||
                kinds[active.region] != .trackpad || out.regionsNow[active.region] == nil {
                out.trackpad += cancelTrackpads()
            }
        }
        for id in pads.keys where kinds[id] != .trackpad || out.regionsNow[id] == nil || (padOwner != nil && padOwner?.region != id) {
            if var pad = pads.removeValue(forKey: id) {
                out.trackpad += pad.cancel().map { TrackpadOutput(region: id, event: $0) }
            }
        }

        // Keep stepping a pad after lift for momentum.
        for (id, kind) in kinds where kind == .trackpad {
            guard let shape = out.regionsNow[id] else { continue }
            let tips = (byTarget[id] ?? []).filter { $0.finger != .thumb && padOwner?.region == id && padOwner?.hand == $0.hand }
            if padOwner?.region == id {
                depthTips = Set(tips.filter { $0.height != nil || depthTips.contains($0.id) }.map(\.id))
                if tips.isEmpty { padOwner = nil }
            }
            let contacts = tips.map { TrackpadRecognizer.Contact(id: $0.id, at: shape.local($0.at)) }
            if pads[id] == nil {
                guard !contacts.isEmpty else { continue }
                pads[id] = TrackpadRecognizer(tuning: tuning.trackpad)
            }
            for e in pads[id]!.step(time: t, contacts: contacts, touches: frame.touches) {
                out.trackpad.append(TrackpadOutput(region: id, event: e))
                switch e {
                case .swipe(let way, let fingers):
                    out.events.append(InteractionEvent(target: id, trigger: .swipe(way, fingers: fingers), time: t, at: shape.centre))
                case .tap(let fingers):
                    out.events.append(counted(&taps, target: id, fingers: fingers, at: shape.centre, time: t, near: .infinity) { .tap(count: $0, fingers: fingers) })
                default:
                    break
                }
            }
        }

        // A missing fingertip can return two samples after its last contact at 60 Hz. Wait one
        // picture for it, but never draw to a lifted tip or join across a jump of over 4 cm.
        for (id, last) in drawing {
            let gap = t - last.time
            let tip = frame.touches.first { $0.id == id }
            if kinds[last.target] == .canvas, out.regionsNow[last.target] != nil {
                if tip == nil, gap < 0.025 { continue }
                if let tip, tip.isDown, owner[id] == last.target, gap <= 0.045,
                   simd_distance(last.at, tip.at) <= 0.04 { continue }
            }
            var end = last
            end.time = t
            end.phase = .ended
            out.events.append(end)
            drawing[id] = nil
        }

        // sliders, pads and canvases: each finger its own
        for touch in down {
            let id = owner[touch.id]!
            guard let kind = kinds[id], kind == .slider || kind == .pad || kind == .canvas, let shape = out.regionsNow[id] else { continue }
            if kind == .canvas {
                guard var unit = shape.unitClamped(touch.at) else { continue }
                // A circle reports -1...1 from its centre. The paper always runs from 0 to 1.
                if case .circle = shape { unit = unit * 0.5 + 0.5 }
                let last = drawing[touch.id]
                let event = InteractionEvent(target: id, trigger: .slide, value: unit, phase: last == nil ? .began : .changed,
                                             time: t, at: touch.at, source: touch.id)
                if last?.value != unit { out.events.append(event) }
                drawing[touch.id] = event
                continue
            }
            let value = Self.value(of: touch.at, in: shape, kind: kind)
            if let was = sliding[touch.id] {
                if was != value { out.events.append(InteractionEvent(target: id, trigger: .slide, value: value, phase: .changed, time: t, at: touch.at, source: touch.id)) }
            } else {
                out.events.append(InteractionEvent(target: id, trigger: .slide, value: value, phase: .began, time: t, at: touch.at, source: touch.id))
            }
            sliding[touch.id] = value
        }
        for id in lifted {
            guard let value = sliding.removeValue(forKey: id), let region = owner[id] else { continue }
            out.events.append(InteractionEvent(target: region, trigger: .slide, value: value, phase: .ended, time: t, at: out.regionsNow[region]?.centre ?? .zero, source: id))
        }

        // buttons, things and the bare desk: taps, holds, swipes
        var pressed = Set(sessions.keys)
        for (id, touches) in byTarget {
            let kind = kinds[id]
            guard kind == nil || kind == .button else { continue }
            pressed.insert(id)
            let middle = touches.reduce(SIMD2<Double>.zero) { $0 + $1.at } / Double(touches.count)
            var s = sessions[id] ?? {
                out.events.append(InteractionEvent(target: id, trigger: .touchDown, time: t, at: middle))
                return Session(start: t, from: middle, last: middle)
            }()
            for touch in touches where s.landed[touch.id] == nil {
                s.landed[touch.id] = touch.at
                s.from = middle
            }
            s.peak = max(s.peak, touches.count)
            for touch in touches { s.travel = max(s.travel, simd_distance(touch.at, s.landed[touch.id]!)) }
            s.last = middle
            if !s.held, !s.swiped, t - s.start >= tuning.holdTime, s.travel <= tuning.tapTravel {
                s.held = true
                out.events.append(InteractionEvent(target: id, trigger: .hold(fingers: s.peak), time: t, at: middle))
            }
            let d = middle - s.from
            if !s.held, !s.swiped, simd_length(d) >= tuning.swipeTravel {
                var way: Direction?
                if abs(d.x) >= abs(d.y) * tuning.swipeDominance { way = d.x > 0 ? .right : .left }
                else if abs(d.y) >= abs(d.x) * tuning.swipeDominance { way = d.y > 0 ? .up : .down }
                if let way {
                    s.swiped = true
                    out.events.append(InteractionEvent(target: id, trigger: .swipe(way, fingers: s.peak), time: t, at: middle))
                }
            }
            sessions[id] = s
        }
        for id in pressed where byTarget[id] == nil {
            guard let s = sessions.removeValue(forKey: id) else { continue }
            out.events.append(InteractionEvent(target: id, trigger: .touchUp, time: t, at: s.last))
            if !s.held, !s.swiped, t - s.start <= tuning.tapTime, s.travel <= tuning.tapTravel {
                let fingers = s.peak
                out.events.append(counted(&taps, target: id, fingers: fingers, at: s.last, time: t, near: tuning.multiReach) { .tap(count: $0, fingers: fingers) })
            }
        }
        for id in lifted { owner[id] = nil }

        // knocks: heard; where they fell is where the hand that made them was when they were made
        for onset in frame.onsets where onset.kind == .knock && onset.confidence >= tuning.knockConfidence {
            let place = knocker(at: onset.time) ?? (down.isEmpty ? nil : down.reduce(SIMD2<Double>.zero) { $0 + $1.at } / Double(down.count))
            let id = place.map(target(at:)) ?? Workspace.everywhere
            out.events.append(counted(&knocks, target: id, fingers: 0, at: place ?? .zero, time: onset.time, near: .infinity) { .knock(count: $0) })
        }
        return out
    }

    /// The event of a tap or a knock with its count: one more than the one before on this target if that was
    /// soon enough, near enough and made with as many fingers.
    private func counted(_ counts: inout [String: Count], target: String, fingers: Int, at: SIMD2<Double>, time t: Double, near: Double,
                         _ trigger: (Int) -> Trigger) -> InteractionEvent {
        var n = 1
        if let c = counts[target], t - c.time <= tuning.multiGap, c.fingers == fingers, simd_distance(c.at, at) <= near { n = c.count + 1 }
        counts[target] = Count(time: t, at: at, count: n, fingers: fingers)
        return InteractionEvent(target: target, trigger: trigger(n), time: t, at: at)
    }

    /// Where the hand that knocked at `time` was then: of the hands seen around that moment, the one that
    /// stopped hardest (the others were only passing); nil when no hand was seen.
    private func knocker(at time: Double) -> SIMD2<Double>? {
        var best: (at: SIMD2<Double>, stop: Double)?
        for (_, trail) in trails {
            guard let nearest = trail.min(by: { abs($0.time - time) < abs($1.time - time) }), abs(nearest.time - time) <= 0.15 else { continue }
            func speed(_ from: Double, _ to: Double) -> Double {
                let part = trail.filter { $0.time >= from && $0.time <= to }
                guard let a = part.first, let b = part.last, b.time > a.time else { return 0 }
                return zip(part, part.dropFirst()).reduce(0) { $0 + simd_distance($1.0.at, $1.1.at) } / (b.time - a.time)
            }
            let stop = speed(time - 0.12, time) - speed(time, time + 0.06)
            if best == nil || stop > best!.stop { best = (nearest.at, stop) }
        }
        return best?.at
    }

    private static func value(of p: SIMD2<Double>, in shape: Shape, kind: Region.Kind) -> SIMD2<Double> {
        guard let u = shape.unitClamped(p) else { return .zero }
        guard kind == .slider else { return u }
        // a slider runs along its longer side
        if case .rect(_, let size, _) = shape, size.y > size.x { return SIMD2(u.y, 0) }
        return SIMD2(u.x, 0)
    }

    static func distance(_ p: SIMD2<Double>, toOutline pts: [SIMD2<Double>]) -> Double {
        var best = Double.infinity
        for i in pts.indices {
            let a = pts[i], b = pts[(i + 1) % pts.count], ab = b - a
            let l = simd_length_squared(ab)
            let u = l > 0 ? max(0, min(1, simd_dot(p - a, ab) / l)) : 0
            best = min(best, simd_distance(p, a + ab * u))
        }
        return best
    }

    // MARK: things

    private mutating func seeThings(_ frame: SurfaceFrame, workspace: Workspace, into out: inout Output) {
        let t = frame.time
        let known = Set(workspace.things.map(\.id))
        for o in frame.objects {
            guard let id = o.identity, known.contains(id) else { continue }
            // Matching the same saved appearance on a new track gives no
            // information about how it moved or turned while it was lost.
            guard var s = things[id], s.track == o.id else {
                things[id] = Seen(track: o.id, first: t, last: t, centre: o.centre, angle: o.angle, outline: o.outline, turnFrom: o.angle, moveFrom: o.centre)
                continue
            }
            let unseen = s.hidden || t - s.last > 0.1
            s.last = t
            s.hidden = o.isCovered
            // under a hand, where it is and how it is turned are what was last seen: nothing to read
            if !o.isCovered {
                // Seen again after a hand was over it: a small turn is the turn it was given; more than a quarter
                // turn could be either way round, and is nobody's (a volume must not jump because a hand left).
                if unseen, let a = o.angle, let was = s.angle, abs(a - was) > .pi / 2 {
                    s.angle = a
                    if !s.turning { s.turnFrom = a }
                }
                if s.present {
                    if let a = o.angle, let from = s.turnFrom {
                        if s.turning {
                            let d = a - (s.angle ?? a)
                            if d != 0 {
                                out.events.append(InteractionEvent(target: id, trigger: .turn, value: SIMD2(d, 0), phase: .changed, time: t, at: o.centre))
                                s.turnChanged = t
                            }
                        } else if abs(a - from) >= tuning.turnStart {
                            s.turning = true
                            s.turnChanged = t
                            out.events.append(InteractionEvent(target: id, trigger: .turn, phase: .began, time: t, at: o.centre))
                            out.events.append(InteractionEvent(target: id, trigger: .turn, value: SIMD2(a - from, 0), phase: .changed, time: t, at: o.centre))
                        }
                    } else {
                        s.turnFrom = o.angle
                    }
                    if s.moving {
                        let d = o.centre - s.centre
                        if d != .zero {
                            out.events.append(InteractionEvent(target: id, trigger: .move, value: d, phase: .changed, time: t, at: o.centre))
                            s.moveChanged = t
                        }
                    } else if simd_distance(o.centre, s.moveFrom) >= tuning.moveStart {
                        s.moving = true
                        s.moveChanged = t
                        out.events.append(InteractionEvent(target: id, trigger: .move, phase: .began, time: t, at: o.centre))
                        out.events.append(InteractionEvent(target: id, trigger: .move, value: o.centre - s.moveFrom, phase: .changed, time: t, at: o.centre))
                    }
                }
                s.centre = o.centre
                s.angle = o.angle
                s.outline = o.outline
            }
            things[id] = s
        }
        for (id, var s) in things {
            if !known.contains(id) { things[id] = nil; continue }
            if s.turning, t - s.turnChanged >= tuning.rest {
                s.turning = false
                s.turnFrom = s.angle
                out.events.append(InteractionEvent(target: id, trigger: .turn, phase: .ended, time: t, at: s.centre))
            }
            if s.moving, t - s.moveChanged >= tuning.rest {
                s.moving = false
                s.moveFrom = s.centre
                out.events.append(InteractionEvent(target: id, trigger: .move, phase: .ended, time: t, at: s.centre))
            }
            if !s.present, t - s.last < 1e-9, t - s.first >= tuning.placeDwell {
                s.present = true
                s.turnFrom = s.angle
                s.moveFrom = s.centre
                if t - (started ?? t) >= tuning.warmUp {
                    out.events.append(InteractionEvent(target: id, trigger: .placed, time: t, at: s.centre))
                }
            }
            if t - s.last >= tuning.removeAfter {
                if s.turning { out.events.append(InteractionEvent(target: id, trigger: .turn, phase: .ended, time: t, at: s.centre)) }
                if s.moving { out.events.append(InteractionEvent(target: id, trigger: .move, phase: .ended, time: t, at: s.centre)) }
                if s.present { out.events.append(InteractionEvent(target: id, trigger: .removed, time: t, at: s.centre)) }
                things[id] = nil
                continue
            }
            things[id] = s
            if s.present { out.present.insert(id) }
        }
    }
}
