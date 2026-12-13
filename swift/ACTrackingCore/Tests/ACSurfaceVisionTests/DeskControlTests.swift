import ACSurface
import ACSurfaceVision
import XCTest

final class DeskControlTests: XCTestCase {
    let blue = Placed(item: .card(colour: SIMD3(0.13, 0.28, 0.92), size: SIMD2(0.095, 0.045)), centre: SIMD2(-0.06, 0.29))

    func rig() -> Rig {
        var settings = ObjectTracker.Settings()
        settings.synchronous = true
        settings.readsText = false
        let rig = Rig(tracker: settings)
        rig.finder.findInitialControls = true
        return rig
    }

    func testFromFirstPictureThroughOccludedStepsToCommands() throws {
        let rig = rig()
        rig.scene.things = [blue]
        rig.run(2.2)
        let track = try XCTUnwrap(rig.objects.first)
        let appearance = try XCTUnwrap(rig.tracker.setupAppearance(of: track.id))
        let card = Thing(id: "card", name: "Card", appearance: appearance.encoded())
        let dial = ObjectSteps(.windows, trigger: .turn)
        let slide = ObjectSteps(.numbers(count: 5), trigger: .move)
        let layout = Workspace(name: "Demo", things: [card], mappings: [
            Mapping(target: card.id, trigger: .turn, drives: .objectSteps(dial)),
            Mapping(target: card.id, trigger: .move, drives: .objectSteps(slide))
        ])
        rig.tracker.things = layout.things
        var input = SurfaceInteractor(), engine = MappingEngine()
        var actions = [KeyStroke]()
        func feed(_ seconds: Double) {
            rig.run(seconds) { objects in
                let frame = SurfaceFrame(time: rig.time, objects: objects)
                let out = input.step(frame, workspace: layout)
                let changes = engine.step(time: rig.time, events: out.events, workspace: layout,
                                          context: Context(thingsPresent: out.present))
                for change in changes {
                    guard case .drive(.objectSteps(let control), let delta, let slot, _, _) = change else { continue }
                    if let key = control.stroke(forward: delta.x > 0, number: slot.flatMap(Int.init(exactly:))) { actions.append(key) }
                }
            }
        }

        feed(1.1)
        XCTAssertTrue(actions.isEmpty)
        rig.scene.hands = [Hand(wrist: SIMD2(-0.06, 0.22))]
        feed(0.4)
        rig.scene.things[0].angle = -0.55
        feed(0.5)
        XCTAssertTrue(actions.isEmpty)
        rig.scene.hands = []
        feed(0.6)
        XCTAssertEqual(actions, [KeyStroke(key: 50, modifiers: [.command])])
        rig.scene.hands = [Hand(wrist: SIMD2(-0.04, 0.22))]
        feed(0.4)
        rig.scene.things[0].centre.x += 0.048
        feed(0.5)
        rig.scene.hands = []
        feed(0.7)
        XCTAssertEqual(actions, [KeyStroke(key: 50, modifiers: [.command]), KeyStroke(key: 19, modifiers: [.command])])
    }

    func testDoNotBindTwoIndistinguishableCards() throws {
        let rig = rig()
        var copy = blue
        copy.centre.x += 0.17
        rig.scene.things = [blue, copy]
        rig.run(2.2)
        XCTAssertEqual(rig.objects.count, 2)
        for object in rig.objects { XCTAssertNil(rig.tracker.setupAppearance(of: object.id)) }
    }
}
