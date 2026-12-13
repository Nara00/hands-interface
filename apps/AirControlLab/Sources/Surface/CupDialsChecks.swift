// The cup dials on drawn spoons: three long outlines in a column, hands that come and go, turns between them.
// Nothing here has seen a real cup; it says the arithmetic and the order of things are right.
import ACSurface
import Foundation
import simd

extension CupDials {
    @MainActor static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any) { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }

        /// A spoon as the desk picture has it: 14 cm by 4.5 cm, at `angle`.
        func spoon(_ id: Int, at c: SIMD2<Double>, angle: Double, covered: Bool = false, size: SIMD2<Double> = SIMD2(0.14, 0.045),
                   colour: SIMD3<Double> = SIMD3(0.90, 0.87, 0.78)) -> SurfaceObject {
            let u = SIMD2(cos(angle), sin(angle)) * size.x / 2, v = SIMD2(-sin(angle), cos(angle)) * size.y / 2
            var o = SurfaceObject(id: id, outline: [c - u - v, c + u - v, c + u + v, c - u + v], centre: c, colour: colour, isCovered: covered)
            o.isSettled = true
            return o
        }
        func hand(at p: SIMD2<Double>) -> SurfaceHand { SurfaceHand(id: 0, knuckle: p, palm: p, outline: [p + SIMD2(-0.04, -0.04), p + SIMD2(0.04, -0.04), p + SIMD2(0, 0.05)]) }
        let places = [SIMD2(0.05, 0.50), SIMD2(0.05, 0.34), SIMD2(0.05, 0.18)]       // far, middle, near
        let degree = Double.pi / 180

        // the outline's own direction
        let a = CupDialReader.axis(of: spoon(0, at: .zero, angle: 35 * degree).outline)
        check("aSpoonsDirectionIsReadFromItsOutline", a.map { abs($0.angle - 35 * degree) < 1e-6 && abs($0.length - 0.14) < 1e-3 } ?? false, a as Any)

        /// Runs `seconds` of frames at 60 a second with the cups at `angles` and returns the turns.
        var reader = CupDialReader()
        var t = 0.0
        var newsSeen: [String] = []
        func run(_ seconds: Double, _ angles: [Double], hands: [SurfaceHand] = [], covered: Int? = nil, extra: [SurfaceObject] = []) -> [CupDialReader.Turn] {
            var turns: [CupDialReader.Turn] = []
            for _ in 0..<Int(seconds * 60) {
                t += 1.0 / 60
                // (given out of order: the row is found by place, not by the order things come in)
                let objects = [2, 0, 1].map { spoon(10 + $0, at: places[$0], angle: angles[$0], covered: covered == $0) } + extra
                turns += reader.step(time: t, objects: objects, hands: hands)
                if let n = reader.news { newsSeen.append(n) }
            }
            return turns
        }
        typealias Turn = CupDialReader.Turn

        // a mouse beside the cups is not a spoon, and neither is a sliver of wood grain the size of one (the
        // real desk showed many, with the wood's colour as measured): with them there, three are still three
        let mouse = spoon(99, at: SIMD2(-0.20, 0.30), angle: 0.3, size: SIMD2(0.11, 0.065), colour: SIMD3(0.07, 0.11, 0.14))
        let sliver = spoon(98, at: SIMD2(0.25, 0.40), angle: -0.5, size: SIMD2(0.09, 0.015), colour: SIMD3(0.98, 0.84, 0.70))
        var angles = [20 * degree, -10 * degree, 60 * degree]
        let learning = run(1.5, angles, extra: [mouse, sliver])
        check("threeSpoonsBecomeTheCupsFarthestFirst", learning.isEmpty && reader.cups.count == 3 && reader.cups.map(\.centre) == places, reader.cups.map(\.centre))

        // the middle cup turned 35° to the right under a hand: nothing while the hand is there, one step after
        angles[1] -= 35 * degree
        let during = run(1.0, angles, hands: [hand(at: places[1] * 0.7)], covered: 1)
        let after = run(1.0, angles)
        check("aTurnIsReadOnceTheHandHasLeft", during.isEmpty && after == [Turn(cup: 1, steps: 1)], "during \(during) after \(after)")
        check("aCupLeftAloneDoesNothing", run(2.0, angles).isEmpty, "")

        // the far cup 55° to the left: two steps back; the near one by 10°: none
        angles[0] += 55 * degree
        angles[2] += 10 * degree
        let two = run(1.0, angles)
        check("aLargerTurnIsMoreStepsAndASmallOneNone", two == [Turn(cup: 0, steps: -2)], two)

        // nearly a quarter turn could be either way round: nobody's, and not made up for later
        angles[1] += 85 * degree
        let quarter = run(1.0, angles)
        angles[1] -= 30 * degree
        let next = run(1.0, angles)
        check("aTurnThatCouldBeEitherWayIsNobodys", quarter.isEmpty && next == [Turn(cup: 1, steps: 1)], "quarter \(quarter) next \(next)")

        // a hand resting near a cup that was turned: no reading until it goes
        angles[2] -= 40 * degree
        let resting = run(2.0, angles, hands: [hand(at: places[2] + SIMD2(0.05, 0))])
        check("nothingIsReadWithAHandNear", resting.isEmpty && run(1.0, angles) == [Turn(cup: 2, steps: 1)], resting)

        // what a turn does: the app comes forward first; in front already, its next window, or the one before
        let dials = CupDials(defaults: nil)
        dials.isOn = true
        dials.nextWindow = KeyStroke(key: 39, modifiers: [.command])
        var done: [Action] = [], front: String? = "com.apple.finder", armed = true
        dials.perform = { done.append($0); return armed }
        dials.frontApp = { front }
        var time = 0.0
        func show(_ seconds: Double, _ angles: [Double]) {
            for _ in 0..<Int(seconds * 60) {
                time += 1.0 / 60
                var f = SurfaceFrame(time: time)
                f.objects = (0..<3).map { spoon(10 + $0, at: places[$0], angle: angles[$0]) }
                dials.see(f)
            }
        }
        var b = [0.0, 0.0, 0.0]
        show(1.5, b)
        b[1] -= 30 * degree; show(1.0, b)
        check("theFirstTurnBringsTheAppForward", done == [.launch(bundleID: "com.googlecode.iterm2")], done)
        front = "com.googlecode.iterm2"; done = []
        b[1] -= 30 * degree; show(1.0, b)
        b[1] += 30 * degree; show(1.0, b)
        check("inFrontAlreadyItsNextWindowThenTheOneBefore",
              done == [.key(KeyStroke(key: 39, modifiers: [.command])), .key(KeyStroke(key: 39, modifiers: [.command, .shift]))], done)
        dials.isOn = false; done = []
        b[0] -= 30 * degree; show(1.0, b)
        check("switchedOffItDoesNothing", done.isEmpty, done)
        _ = armed; armed = false

        // this Mac's own key for the next window, and the standard one without the setting
        let set: [String: Any] = ["27": ["enabled": true, "value": ["parameters": [65535, 39, 1048576], "type": "standard"]]]
        check("theNextWindowKeyIsTheSystemsOwn", nextWindowKey(settings: set) == KeyStroke(key: 39, modifiers: [.command])
              && nextWindowKey(settings: nil) == KeyStroke(key: 50, modifiers: [.command]), nextWindowKey(settings: set))

        // The cups without vision (Workspaces/Tazas.json): a button area in front of each cup. A tap brings the
        // cup's app forward; with the app in front already, the same tap is its next window.
        let file = RepoLocator.root()?.appendingPathComponent("apps/AirControlLab/Workspaces/Tazas.json")
        let tazas = file.flatMap { try? Workspace.decode(Data(contentsOf: $0)) }
        func tapped(_ target: String, front: String?) -> [Action] {
            guard let w = tazas else { return [] }
            var engine = MappingEngine()
            let tap = InteractionEvent(target: target, trigger: .tap(count: 1, fingers: 1), time: 1)
            return engine.step(time: 1, events: [tap], workspace: w, context: Context(frontApp: front)).compactMap {
                if case .perform(let a, _, _) = $0 { return a } else { return nil }
            }
        }
        let cupApps = ["cup-chrome": standardApps[0], "cup-iterm": standardApps[1], "cup-cursor": standardApps[2]]
        check("tazasWorkspaceBringsTheAppForwardThenItsNextWindow", tazas.map { w in
            w.name == "Tazas" && w.regions.filter { $0.kind == .button }.count == 3 && w.regions.contains { $0.kind == .trackpad }
                && w.mappings.allSatisfy { !$0.action.needsAuthorization }
                && cupApps.allSatisfy { cup, app in
                    tapped(cup, front: "com.apple.finder") == [.launch(bundleID: app)]
                        && tapped(cup, front: app) == [.key(KeyStroke(key: 39, modifiers: [.command]))]
                }
        } ?? false, tazas?.regions.map(\.name) ?? ["Tazas.json did not decode"])

        out["pass"] = ok
        return out
    }
}
