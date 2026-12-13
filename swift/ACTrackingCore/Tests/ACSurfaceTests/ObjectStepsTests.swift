import ACSurface
import XCTest

final class ObjectStepsTests: XCTestCase {
    let id = "card"
    func sequence(_ steps: ObjectSteps, trigger: Trigger, inputs: [Double]) -> [(Double, Double?)] {
        var engine = MappingEngine()
        let w = Workspace(name: "Demo", mappings: [Mapping(target: id, trigger: trigger, drives: .objectSteps(steps))])
        var result = [(Double, Double?)]()
        for (i, x) in inputs.enumerated() {
            let t = Double(i) / 4
            let e = InteractionEvent(target: id, trigger: trigger, value: SIMD2(x, 0.35), phase: x == 0 ? .ended : .changed, time: t)
            for command in engine.step(time: t, events: [e], workspace: w, context: Context()) {
                if case .drive(_, let delta, let n, _, _) = command { result.append((delta.x, n)) }
            }
        }
        return result
    }

    func testJitterClockwiseAndReverse() {
        let dial = ObjectSteps(.apps, trigger: .turn)
        let values = [-0.15, 0.16, -0.25, -0.25, 0, 0.5, 0, -1.4]
        XCTAssertEqual(sequence(dial, trigger: .turn, inputs: values).map(\.0), [1, -1, 1])
        var reversed = dial
        reversed.reversed = true
        XCTAssertEqual(sequence(reversed, trigger: .turn, inputs: values).map(\.0), [-1, 1, -1])
        reversed.interval = 0
        XCTAssertTrue(sequence(reversed, trigger: .turn, inputs: values).isEmpty)
    }

    func testNumberSelectorKeepsPositionAndSkipsIntermediateKeys() {
        let control = ObjectSteps(.numbers(count: 5), trigger: .move)
        let values = [0.01, 0.031, 0, 0.125, 0, 0.042, 0, -0.05, 0, 3]
        XCTAssertEqual(sequence(control, trigger: .move, inputs: values).compactMap(\.1), [2, 5, 1, 5])
        let keys = (1...5).compactMap { control.stroke(forward: true, number: $0) }
        XCTAssertEqual(keys.map(\.key), [18, 19, 20, 21, 23])
        XCTAssertTrue(keys.allSatisfy { $0.modifiers == [.command] })
        XCTAssertNil(control.stroke(forward: true, number: 6))
        XCTAssertTrue(sequence(control, trigger: .slide, inputs: values).isEmpty)
    }

    func testObjectReacquisitionNeverSendsAJump() {
        var input = SurfaceInteractor()
        let w = Workspace(name: "Card", things: [Thing(id: id, name: "Card")])
        func see(_ track: Int, _ t: Double, _ x: Double, _ a: Double) -> [InteractionEvent] {
            let card = SurfaceObject(id: track, identity: id, outline: [], centre: SIMD2(x, 0.2), angle: a)
            return input.step(SurfaceFrame(time: t, objects: [card]), workspace: w).events
        }
        _ = see(1, 0, 0, 0)
        _ = see(1, 0.5, 0, 0)
        XCTAssertTrue(see(2, 0.6, 0.15, 0.9).isEmpty)
        XCTAssertTrue(see(2, 1.05, 0.15, 0.9).allSatisfy { $0.trigger != .move && $0.trigger != .turn })
    }

    func testLayoutRoundTrip() throws {
        let a = KeyStroke(key: 50, modifiers: [.shift, .command])
        let b = KeyStroke(key: 50, modifiers: [.command])
        let pair = ObjectSteps(.shortcuts(forward: a, back: b), trigger: .move)
        let w = Workspace(name: "Card", mappings: [Mapping(target: id, trigger: .move, drives: .objectSteps(pair))])
        XCTAssertEqual(try Workspace.decode(w.encoded()), w)
        XCTAssertEqual(pair.stroke(forward: false, number: nil), b)
    }
}
