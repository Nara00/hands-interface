// trigger + physical target + conditions = action.
//
// Events in (what happened on the desk), commands out (what the Mac should do about it). The engine chooses;
// it never acts: the application carries the commands out, and a check can read them instead.
//
// Choosing a mapping for an event:
//   - its target's own mappings for that trigger whose conditions hold; if the target has none, the ones for
//     `Workspace.everywhere` ("a double knock anywhere");
//   - among several, the one with the most conditions (the mapping for "in Keynote" beats the general one),
//     then the first in the workspace's list.
//
// Taps and knocks are counted, and a count must not fire on the way to a higher one: where a target has
// something for a double tap, its single tap waits until no second can still come (`multiWindow`), and then
// fires; where it has nothing for more, a single tap fires at once. The price of a double is paid only by the
// targets that have one.
//
// Continuous triggers (a thing turned, a finger along a slider, two fingers spreading) drive a setting
// through the mapping's curve: a dead zone to get through first, a gain, and steps with a tick for each.
//
// What runs code somebody wrote (a shortcut, a script, a shell command) is refused unless the person has
// authorised that mapping. That holds whoever wrote the workspace file and whatever is written on a piece of
// paper on the desk: text read from the desk never chooses or changes an action anywhere in this engine.
import Foundation
import simd

public struct MappingEngine: Sendable {
    public enum Command: Equatable, Sendable {
        /// Carry this action out. `authorized` is the mapping's own flag, passed on for the carrier's own gate.
        case perform(Action, mapping: String, authorized: Bool)
        /// A setting moved: `change` in the setting's own unit (after the curve), `place` where a slider puts it.
        case drive(Drive, change: SIMD2<Double>, place: Double?, phase: InteractionEvent.Phase, mapping: String)
        /// A stepped setting passed a step: one tick of feedback.
        case tick(mapping: String)
        /// The mapping was chosen and not carried out, and why.
        case refused(mapping: String, reason: String)
    }

    /// How long a tap or a knock waits for the next one, where the next one would mean something else. A
    /// little longer than the interactor's own gap between taps that count together.
    public var multiWindow = 0.45

    private struct Pending: Sendable { var due: Double; var mapping: Mapping }
    private struct Gesture: Sendable { var travel = SIMD2<Double>.zero; var carry = SIMD2<Double>.zero; var place: Double? }

    /// Counted triggers waiting to know they are not the beginning of a higher count, by target and kind.
    private var pending: [String: Pending] = [:]
    private var counters: [String: StepCounter] = [:]
    private var gestures: [String: Gesture] = [:]

    public init() {}

    public mutating func step(time t: Double, events: [InteractionEvent], workspace: Workspace, context: Context) -> [Command] {
        var out: [Command] = []
        if !counters.isEmpty {
            for (id, counter) in counters {
                guard let mapping = workspace.mappings.first(where: { $0.id == id }),
                      mapping.drives == .objectSteps(counter.control), context.satisfies(mapping.conditions),
                      !events.contains(where: { $0.trigger == .removed && $0.target == mapping.target }) else {
                    counters[id] = nil
                    continue
                }
            }
        }
        for e in events {
            switch e.trigger {
            case .tap(let count, let fingers):
                counted(e, count: count, key: "\(e.target)/tap/\(fingers)", workspace: workspace, context: context, into: &out) { n in .tap(count: n, fingers: fingers) }
            case .knock(let count):
                counted(e, count: count, key: "\(e.target)/knock", workspace: workspace, context: context, into: &out) { n in .knock(count: n) }
            case .pinch, .rotate, .slide, .turn, .move:
                if let m = mapping(for: e.trigger, on: e.target, workspace: workspace, context: context) {
                    if m.drives != nil { drive(m, e, into: &out) } else if e.phase == .began { fire(m, into: &out) }
                }
            default:
                if let m = mapping(for: e.trigger, on: e.target, workspace: workspace, context: context) { fire(m, into: &out) }
            }
        }
        // singles (and doubles) whose wait is over
        for (key, p) in pending.sorted(by: { $0.value.due < $1.value.due }) where t >= p.due {
            pending[key] = nil
            fire(p.mapping, into: &out)
        }
        return out
    }

    /// Nothing is waiting to fire.
    public var isIdle: Bool { pending.isEmpty }

    // MARK: choosing

    private func candidates(_ target: String, workspace: Workspace, context: Context, where matches: (Trigger) -> Bool) -> [Mapping] {
        let own = workspace.mappings.filter { $0.target == target && matches($0.trigger) && context.satisfies($0.conditions) }
        if !own.isEmpty || target == Workspace.everywhere { return own }
        return workspace.mappings.filter { $0.target == Workspace.everywhere && matches($0.trigger) && context.satisfies($0.conditions) }
    }

    private static func weight(_ c: Condition) -> Int { (c.app == nil ? 0 : 1) + (c.present == nil ? 0 : 1) + (c.absent == nil ? 0 : 1) }

    private func mapping(for trigger: Trigger, on target: String, workspace: Workspace, context: Context) -> Mapping? {
        let all = candidates(target, workspace: workspace, context: context) { $0 == trigger }
        // the first of the most specific (`max` would give the last of equals)
        return all.first { a in !all.contains { Self.weight($0.conditions) > Self.weight(a.conditions) } }
    }

    private mutating func counted(_ e: InteractionEvent, count: Int, key: String, workspace: Workspace, context: Context, into out: inout [Command],
                                  _ trigger: (Int) -> Trigger) {
        // every count this target answers to, for this kind of tap
        func family(_ t: Trigger) -> Int? {
            switch (t, trigger(1)) {
            case (.tap(let n, let f), .tap(_, let g)) where f == g: return n
            case (.knock(let n), .knock): return n
            default: return nil
            }
        }
        let all = candidates(e.target, workspace: workspace, context: context) { family($0) != nil }
        guard let most = all.compactMap({ family($0.trigger) }).max() else { return }
        // this tap overtakes the lower count that was waiting for it
        pending[key] = nil
        guard count <= most else { return }
        let chosen = all.filter { family($0.trigger) == count }
        guard let m = chosen.first(where: { a in !chosen.contains { Self.weight($0.conditions) > Self.weight(a.conditions) } }) else {
            return
        }
        if count == most { fire(m, into: &out) } else { pending[key] = Pending(due: e.time + multiWindow, mapping: m) }
    }

    // MARK: carrying out

    private func fire(_ m: Mapping, into out: inout [Command]) {
        if case .none = m.action { return }
        if m.action.needsAuthorization, !m.isAuthorized {
            out.append(.refused(mapping: m.id, reason: "not authorised"))
        } else {
            out.append(.perform(m.action, mapping: m.id, authorized: m.isAuthorized))
        }
    }

    private mutating func drive(_ m: Mapping, _ e: InteractionEvent, into out: inout [Command]) {
        guard let d = m.drives else { return }
        if case .objectSteps(let control) = d {
            var counter = counters[m.id] ?? StepCounter(control: control)
            if let step = counter.advance(e) {
                out.append(.drive(d, change: SIMD2(step.direction, 0), place: step.number, phase: .changed, mapping: m.id))
            }
            counters[m.id] = counter
            return
        }
        let key = "\(m.id)/\(e.source)"
        if e.phase == .began { gestures[key] = Gesture() }
        var g = gestures[key] ?? Gesture()
        defer {
            if e.phase == .ended || e.phase == .cancelled { gestures[key] = nil } else { gestures[key] = g }
        }
        let curve = m.curve

        // a place (a finger along a slider): the setting goes where the finger is
        if e.trigger == .slide {
            var place = curve.gain < 0 ? 1 - e.value.x : e.value.x
            if curve.step > 0 { place = (place / curve.step).rounded() * curve.step }
            let was = g.place
            g.place = place
            if curve.step > 0, let was, was != place { out.append(.tick(mapping: m.id)) }
            out.append(.drive(d, change: SIMD2((place - (was ?? place)), curve.gain < 0 ? -e.value.y : e.value.y), place: place, phase: e.phase, mapping: m.id))
            return
        }

        // a change (a turn, a slide of a thing, a spread): through the dead zone, the gain and the steps
        let before = g.travel
        g.travel += e.value
        func past(_ v: SIMD2<Double>) -> SIMD2<Double> {
            let l = simd_length(v)
            return l > curve.deadZone ? v * ((l - curve.deadZone) / l) : .zero
        }
        var change = (past(g.travel) - past(before)) * curve.gain
        if case .keys(_, _, let per) = d {
            // whole presses of a key: one for every `per` of travel
            g.carry += change
            let presses = per > 0 ? (g.carry.x / per).rounded(.towardZero) : 0
            g.carry.x -= presses * per
            change = SIMD2(presses, 0)
            if presses != 0 { out.append(.tick(mapping: m.id)) }
        } else if curve.step > 0 {
            g.carry += change
            let steps = SIMD2((g.carry.x / curve.step).rounded(.towardZero), (g.carry.y / curve.step).rounded(.towardZero))
            g.carry -= steps * curve.step
            change = steps * curve.step
            if steps != .zero { out.append(.tick(mapping: m.id)) }
        }
        if change != .zero || e.phase != .changed {
            out.append(.drive(d, change: change, place: nil, phase: e.phase, mapping: m.id))
        }
    }
}
