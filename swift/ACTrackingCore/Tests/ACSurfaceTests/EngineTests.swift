// The surface engine against scripted frames: a desk that does exactly what the test says, sixty times a
// second. These prove what the engine makes of fingers, things and sounds; they say nothing about whether a
// camera can report them (nothing of Surface Mode has been tried on hardware).
import XCTest
import simd
@testable import ACSurface

/// A desk, a workspace, and everything that came out.
private struct Desk {
    var workspace: Workspace
    var context = Context()
    var t = 0.0
    var interactor = SurfaceInteractor()
    var engine = MappingEngine()
    var events: [InteractionEvent] = []
    var pad: [TrackpadEvent] = []
    var commands: [MappingEngine.Command] = []
    var regionsNow: [String: Shape] = [:]
    var objects: [SurfaceObject] = []
    var hands: [SurfaceHand] = []

    init(_ workspace: Workspace) { self.workspace = workspace }

    mutating func frame(_ touches: [SurfaceTouch] = [], onsets: [SoundOnset] = []) {
        t += 1.0 / 60
        let out = interactor.step(SurfaceFrame(time: t, touches: touches, hands: hands, objects: objects, onsets: onsets), workspace: workspace)
        events += out.events
        pad += out.trackpad.map(\.event)
        regionsNow = out.regionsNow
        commands += engine.step(time: t, events: out.events, workspace: workspace, context: context)
    }

    mutating func rest(_ seconds: Double) { for _ in 0..<Int((seconds * 60).rounded()) { frame() } }

    /// Fingers that go from `from` to `to` together (each with its own offset) in `seconds`, and lift.
    mutating func stroke(from: SIMD2<Double>, to: SIMD2<Double>, seconds: Double, offsets: [SIMD2<Double>] = [.zero], lift: Bool = true, firstID: Int = 1) {
        let n = max(Int((seconds * 60).rounded()), 1)
        for i in 0...n {
            let p = from + (to - from) * (Double(i) / Double(n))
            frame(offsets.enumerated().map { SurfaceTouch(id: firstID + $0.offset, at: p + $0.element) })
        }
        if lift { frame() }
    }

    mutating func tap(_ p: SIMD2<Double>, fingers: Int = 1, seconds: Double = 0.08) {
        stroke(from: p, to: p, seconds: seconds, offsets: (0..<fingers).map { SIMD2(Double($0) * 0.02, 0) })
    }

    mutating func clear() { events = []; pad = []; commands = [] }

    var moved: SIMD2<Double> { pad.reduce(.zero) { if case .move(let d) = $1 { return $0 + d } else { return $0 } } }
    var scrolledBy: SIMD2<Double> { pad.reduce(.zero) { if case .scroll(let d, let p) = $1, p == .changed { return $0 + d } else { return $0 } } }
    var clicks: [String] {
        pad.compactMap { if case .button(let b, let down, let n) = $0, down { return "\(b.rawValue)\(n)" } else { return nil } }
    }
    var performed: [Action] { commands.compactMap { if case .perform(let a, _, _) = $0 { return a } else { return nil } } }
    func triggers(on target: String) -> [Trigger] { events.filter { $0.target == target }.map(\.trigger) }
}

private let padCentre = SIMD2(0.0, 0.25)
private func padded(_ extra: [Region] = [], mappings: [Mapping] = [], angle: Double = 0) -> Desk {
    Desk(Workspace(name: "t", regions: [Region(id: "pad", name: "Trackpad", kind: .trackpad, shape: .rect(centre: padCentre, size: SIMD2(0.16, 0.10), angle: angle))] + extra,
                   mappings: mappings))
}

final class TrackpadTests: XCTestCase {
    func testOneFingerMovesThePointerAndFasterGoesFurther() {
        var slow = padded(), fast = padded()
        slow.stroke(from: padCentre + SIMD2(-0.03, 0), to: padCentre + SIMD2(0.03, 0), seconds: 1.0)
        fast.stroke(from: padCentre + SIMD2(-0.03, 0), to: padCentre + SIMD2(0.03, 0), seconds: 0.15)
        XCTAssertGreaterThan(slow.moved.x, 150)
        XCTAssertEqual(slow.moved.y, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(fast.moved.x, slow.moved.x * 1.8)
        XCTAssertTrue(slow.clicks.isEmpty, "a stroke is not a tap")
        // away from the person is up the screen
        var up = padded()
        up.stroke(from: padCentre, to: padCentre + SIMD2(0, 0.03), seconds: 0.4)
        XCTAssertLessThan(up.moved.y, -50)
    }

    func testAStillFingerThatTremblesMovesNothing() {
        var d = padded()
        var seed: UInt64 = 7
        func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (Double(seed >> 40) / Double(1 << 24) - 0.5) * 0.001 }
        for _ in 0..<90 { d.frame([SurfaceTouch(id: 1, at: padCentre + SIMD2(noise(), noise()))]) }
        // half a millimetre of tremor each way: the pointer settles within the play and then does not stir
        // (without the play it would wander some 150 points back and forth in this second and a half)
        let wandered = d.pad.reduce(0.0) { if case .move(let m) = $1 { return $0 + simd_length(m) } else { return $0 } }
        XCTAssertLessThan(wandered, 3)
        XCTAssertTrue(d.clicks.isEmpty)
    }

    func testTapsClickAndTwoSoonAreADoubleClick() {
        var d = padded()
        d.tap(padCentre)
        XCTAssertEqual(d.clicks, ["left1"])
        d.rest(0.15)
        d.tap(padCentre)
        XCTAssertEqual(d.clicks, ["left1", "left2"])
        d.rest(0.8)
        d.tap(padCentre)
        XCTAssertEqual(d.clicks.last, "left1", "a tap long after is a click of its own")
        d.clear()
        d.tap(padCentre, fingers: 2)
        XCTAssertEqual(d.clicks, ["right1"])
    }

    func testATapThenATouchThatMovesIsADrag() {
        var d = padded()
        d.tap(padCentre)
        d.rest(0.1)
        d.clear()
        d.stroke(from: padCentre, to: padCentre + SIMD2(0.04, 0), seconds: 0.4)
        let buttons = d.pad.compactMap { e -> Bool? in if case .button(.left, let down, _) = e { return down } else { return nil } }
        XCTAssertEqual(buttons, [true, false], "held from where it landed until it lifted")
        XCTAssertGreaterThan(d.moved.x, 100)
        if case .button = d.pad.first {} else { XCTFail("the button goes down before the pointer moves: \(d.pad.prefix(3))") }
    }

    func testRejectedStationaryReturnDoesNotDrag() {
        var d = padded()
        let up = SurfaceTouch(id: 1, at: padCentre, height: 0.04, isDown: false)
        d.frame([SurfaceTouch(id: 1, at: padCentre, height: -0.002)])
        d.frame([up])
        d.frame([up])
        XCTAssertEqual(d.clicks, ["left1"])
        d.clear()
        let returned = SurfaceTouch(id: 1, at: padCentre + SIMD2(0.012, 0), height: -0.002)
        for _ in 0..<20 { d.frame([returned]) }
        d.frame([up])
        XCTAssertTrue(d.pad.isEmpty, "\(d.pad)")
    }

    func testReplacementFingerCannotInheritAClickOrDrag() {
        for travel in [0.0, 0.004] {
            var d = padded()
            let index = SurfaceTouch(id: 1, at: padCentre, height: -0.002)
            let up = SurfaceTouch(id: 1, at: padCentre, height: 0.04, isDown: false)
            d.frame([index])
            d.frame([up])
            d.frame([up])
            XCTAssertEqual(d.clicks, ["left1"])
            d.clear()
            for _ in 0..<5 { d.frame([index]) }
            var middle = SurfaceTouch(id: 2, finger: .middle, at: padCentre + SIMD2(0.01, 0), height: -0.002)
            d.frame([up, middle])
            middle.at.x += travel
            for _ in 0..<3 { d.frame([middle]) }
            middle.isDown = false
            middle.height = 0.04
            d.frame([middle])
            XCTAssertTrue(d.clicks.isEmpty, "\(d.pad)")
        }
    }

    func testTwoFingersScrollOnOneAxisAndThePageCarriesOn() {
        var d = padded()
        d.stroke(from: padCentre, to: padCentre + SIMD2(0.002, 0.04), seconds: 0.2, offsets: [SIMD2(-0.012, 0), SIMD2(0.012, 0)])
        XCTAssertLessThan(d.scrolledBy.y, -100, "fingers going away push the page up")
        XCTAssertEqual(d.scrolledBy.x, 0, "a scroll that starts along the pad stays along it")
        XCTAssertTrue(d.moved == .zero && d.clicks.isEmpty)
        d.rest(2.0)
        let phases = d.pad.compactMap { e -> TrackpadEvent.ScrollPhase? in if case .scroll(_, let p) = e { return p } else { return nil } }
        XCTAssertEqual(phases.first, .began)
        XCTAssertEqual(phases.filter { $0 == .ended }.count, 1)
        XCTAssertEqual(phases.filter { $0 == .momentumBegan }.count, 1)
        XCTAssertEqual(phases.last, .momentumEnded)
        XCTAssertLessThan(phases.firstIndex(of: .ended)!, phases.firstIndex(of: .momentumBegan)!)
        // fingers that stop before they lift leave the page where it is
        var still = padded()
        still.stroke(from: padCentre, to: padCentre + SIMD2(0, 0.04), seconds: 0.3, offsets: [SIMD2(-0.012, 0), SIMD2(0.012, 0)], lift: false)
        still.stroke(from: padCentre + SIMD2(0, 0.04), to: padCentre + SIMD2(0, 0.04), seconds: 0.3, offsets: [SIMD2(-0.012, 0), SIMD2(0.012, 0)])
        still.rest(0.5)
        XCTAssertFalse(still.pad.contains { if case .scroll(_, .momentumBegan) = $0 { return true } else { return false } })
    }

    func testTwoFingersThatLeaveOneAfterTheOtherStillLetThePageCarryOn() {
        var d = padded()
        let pair = [SIMD2(-0.012, 0.0), SIMD2(0.012, 0)]
        d.stroke(from: padCentre, to: padCentre + SIMD2(0, 0.04), seconds: 0.2, offsets: pair, lift: false)
        // one finger stays two frames longer than the other
        d.frame([SurfaceTouch(id: 2, at: padCentre + SIMD2(0.012, 0.041))])
        d.frame([SurfaceTouch(id: 2, at: padCentre + SIMD2(0.012, 0.042))])
        d.frame()
        d.rest(1.5)
        XCTAssertTrue(d.pad.contains { if case .scroll(_, .momentumBegan) = $0 { return true } else { return false } })
        XCTAssertEqual(d.moved, .zero, "the finger that stayed a moment did not move the pointer")
        XCTAssertTrue(d.clicks.isEmpty)
        // but one that stays holds the page
        var held = padded()
        held.stroke(from: padCentre, to: padCentre + SIMD2(0, 0.04), seconds: 0.2, offsets: pair, lift: false)
        for _ in 0..<20 { held.frame([SurfaceTouch(id: 2, at: padCentre + SIMD2(0.012, 0.04))]) }
        held.frame()
        held.rest(0.5)
        XCTAssertFalse(held.pad.contains { if case .scroll(_, .momentumBegan) = $0 { return true } else { return false } })
    }

    func testTwoFingersSpreadingZoomAndTurningRotate() {
        var d = padded()
        for i in 0...30 {
            let half = 0.02 + 0.02 * Double(i) / 30
            d.frame([SurfaceTouch(id: 1, at: padCentre - SIMD2(half, 0)), SurfaceTouch(id: 2, at: padCentre + SIMD2(half, 0))])
        }
        d.frame()
        let zoom = d.pad.reduce(0.0) { if case .magnify(let m, _) = $1 { return $0 + m } else { return $0 } }
        XCTAssertEqual(zoom, 1.0, accuracy: 0.25, "from 4 cm apart to 8: about twice the size, less what chose the gesture")
        XCTAssertFalse(d.pad.contains { if case .scroll = $0 { return true } else { return false } })
        XCTAssertTrue(d.pad.contains { $0 == .magnify(0, .ended) })

        var r = padded()
        for i in 0...30 {
            let a = Double(i) / 30 * 0.6
            let arm = SIMD2(cos(a), sin(a)) * 0.03
            r.frame([SurfaceTouch(id: 1, at: padCentre - arm), SurfaceTouch(id: 2, at: padCentre + arm)])
        }
        r.frame()
        let turn = r.pad.reduce(0.0) { if case .rotate(let m, _) = $1 { return $0 + m } else { return $0 } }
        XCTAssertEqual(turn, 0.6, accuracy: 0.3)
        XCTAssertGreaterThan(turn, 0.2, "counter-clockwise from above is positive")
        XCTAssertFalse(r.pad.contains { if case .magnify = $0 { return true } else { return false } })
    }

    func testThreeFingersSwipeOnceAndItCanBeMapped() {
        var d = padded(mappings: [Mapping(target: "pad", trigger: .swipe(.up, fingers: 3), action: .system(.missionControl)),
                                  Mapping(target: "pad", trigger: .swipe(.left, fingers: 4), action: .system(.nextSpace))])
        let three = [SIMD2(-0.02, 0), SIMD2(0, 0.005), SIMD2(0.02, 0)]
        d.stroke(from: padCentre - SIMD2(0, 0.03), to: padCentre + SIMD2(0, 0.03), seconds: 0.25, offsets: three)
        XCTAssertEqual(d.pad.filter { if case .swipe = $0 { return true } else { return false } }, [.swipe(.up, fingers: 3)])
        XCTAssertEqual(d.performed, [.system(.missionControl)])
        XCTAssertTrue(d.moved == .zero && d.clicks.isEmpty && d.scrolledBy == .zero)
        d.clear()
        d.rest(0.3)
        d.stroke(from: padCentre + SIMD2(0.04, 0), to: padCentre - SIMD2(0.04, 0), seconds: 0.25, offsets: three + [SIMD2(0.04, 0)])
        XCTAssertEqual(d.performed, [.system(.nextSpace)])
    }

    func testATurnedPadTurnsItsDirections() {
        // a quarter turn: what is "away" on the desk is "to the right" on the pad
        var d = padded(angle: .pi / 2)
        d.stroke(from: padCentre - SIMD2(0, 0.02), to: padCentre + SIMD2(0, 0.02), seconds: 0.5)
        XCTAssertGreaterThan(d.moved.x, 100)
        XCTAssertEqual(d.moved.y, 0, accuracy: 1e-6)
    }

    func testAFingerThatSlidesOffThePadStillBelongsToIt() {
        var d = padded([Region(id: "b", name: "Button", kind: .button, shape: .rect(centre: SIMD2(0.2, 0.25), size: SIMD2(0.06, 0.06), angle: 0))])
        d.stroke(from: padCentre, to: SIMD2(0.2, 0.25), seconds: 0.5)
        XCTAssertGreaterThan(d.moved.x, 300)
        XCTAssertTrue(d.triggers(on: "b").isEmpty)
    }
}

final class InteractorTests: XCTestCase {
    private func buttons(_ mappings: [Mapping]) -> Desk {
        Desk(Workspace(name: "t", regions: [
            Region(id: "a", name: "A", kind: .button, shape: .rect(centre: SIMD2(-0.2, 0.2), size: SIMD2(0.12, 0.12), angle: 0)),
            Region(id: "b", name: "B", kind: .button, shape: .rect(centre: SIMD2(0.2, 0.2), size: SIMD2(0.12, 0.12), angle: 0)),
        ], mappings: mappings))
    }

    func testASingleTapWaitsOnlyWhereADoubleMeansSomething() {
        var d = buttons([Mapping(target: "a", trigger: .tap(count: 1, fingers: 1), action: .media(.playPause)),
                         Mapping(target: "a", trigger: .tap(count: 2, fingers: 1), action: .media(.next)),
                         Mapping(target: "b", trigger: .tap(count: 1, fingers: 1), action: .media(.previous))])
        // B has nothing for a double: at once
        d.tap(SIMD2(0.2, 0.2))
        XCTAssertEqual(d.performed, [.media(.previous)])
        // A has: the single waits, then fires once
        d.clear()
        d.tap(SIMD2(-0.2, 0.2))
        XCTAssertEqual(d.performed, [], "not yet: a second tap may come")
        d.rest(0.6)
        XCTAssertEqual(d.performed, [.media(.playPause)])
        // a double fires the double alone
        d.clear()
        d.tap(SIMD2(-0.2, 0.2)); d.rest(0.12); d.tap(SIMD2(-0.2, 0.2))
        d.rest(0.8)
        XCTAssertEqual(d.performed, [.media(.next)])
        XCTAssertEqual(d.triggers(on: "a").filter { if case .tap = $0 { return true } else { return false } }, [.tap(count: 1, fingers: 1), .tap(count: 2, fingers: 1)])
    }

    func testAHoldIsNotATapAndASwipeIsNeither() {
        var d = buttons([])
        d.stroke(from: SIMD2(-0.2, 0.2), to: SIMD2(-0.2, 0.2), seconds: 0.9)
        XCTAssertEqual(d.triggers(on: "a"), [.touchDown, .hold(fingers: 1), .touchUp])
        d.clear()
        d.stroke(from: SIMD2(-0.24, 0.2), to: SIMD2(-0.17, 0.2), seconds: 0.2)
        XCTAssertEqual(d.triggers(on: "a"), [.touchDown, .swipe(.right, fingers: 1), .touchUp])
    }

    func testTheSameKnockMeansWhatItsPlaceSays() {
        var d = buttons([Mapping(target: "a", trigger: .knock(count: 2), action: .media(.playPause)),
                         Mapping(target: "b", trigger: .knock(count: 2), action: .launch(bundleID: "com.apple.Notes")),
                         Mapping(target: Workspace.everywhere, trigger: .knock(count: 3), action: .system(.missionControl))])
        func knockTwice(at p: SIMD2<Double>, _ d: inout Desk) {
            d.hands = [SurfaceHand(id: 0, knuckle: p, palm: p)]
            d.rest(0.2)
            d.frame(onsets: [SoundOnset(time: d.t, kind: .knock)])
            d.rest(0.2)
            d.frame(onsets: [SoundOnset(time: d.t, kind: .knock)])
            d.rest(0.7)
        }
        knockTwice(at: SIMD2(-0.2, 0.2), &d)
        XCTAssertEqual(d.performed, [.media(.playPause)])
        d.clear()
        knockTwice(at: SIMD2(0.2, 0.2), &d)
        XCTAssertEqual(d.performed, [.launch(bundleID: "com.apple.Notes")])
        // a tap heard is not a knock, and neither is a sound the detector does not believe
        d.clear()
        d.frame(onsets: [SoundOnset(time: d.t, kind: .tap)]); d.rest(0.1)
        d.frame(onsets: [SoundOnset(time: d.t, kind: .knock, confidence: 0.2)]); d.rest(0.7)
        XCTAssertTrue(d.performed.isEmpty && d.events.isEmpty)
        // on bare desk: the mapping for everywhere
        d.hands = [SurfaceHand(id: 0, knuckle: SIMD2(0, 0.4), palm: SIMD2(0, 0.4))]
        d.rest(0.6)
        for _ in 0..<3 { d.frame(onsets: [SoundOnset(time: d.t, kind: .knock)]); d.rest(0.2) }
        XCTAssertEqual(d.performed, [.system(.missionControl)])
    }

    func testAKnockIsPlacedWhereTheHandWasWhenItWasMade() {
        var d = buttons([Mapping(target: "a", trigger: .knock(count: 1), action: .media(.playPause)),
                         Mapping(target: "b", trigger: .knock(count: 1), action: .media(.next))])
        // the hand knocks on A, and is already over B when the detector reports it, a tenth of a second later
        d.hands = [SurfaceHand(id: 0, knuckle: SIMD2(-0.2, 0.2), palm: SIMD2(-0.2, 0.2))]
        d.rest(0.3)
        let made = d.t
        for i in 1...6 { d.hands = [SurfaceHand(id: 0, knuckle: SIMD2(-0.2 + 0.4 * Double(i) / 6, 0.2), palm: .zero)]; d.frame() }
        d.frame(onsets: [SoundOnset(time: made, kind: .knock)])
        d.rest(0.6)
        XCTAssertEqual(d.performed, [.media(.playPause)])
    }

    func testAPaperButtonLaidOnThePadIsStillAButton() {
        let note = Thing(id: "note", name: "Note", homeCentre: padCentre, homeAngle: 0)
        var d = padded([Region(id: "onNote", name: "Go", kind: .button, shape: .rect(centre: padCentre, size: SIMD2(0.05, 0.03), angle: 0), attachedTo: "note")],
                       mappings: [Mapping(target: "onNote", trigger: .tap(count: 1, fingers: 1), action: .media(.playPause))])
        d.workspace.things = [note]
        d.objects = [SurfaceObject(id: 1, identity: "note", outline: [], centre: padCentre, angle: 0)]
        d.rest(0.5)
        d.tap(padCentre)
        XCTAssertEqual(d.performed, [.media(.playPause)])
        XCTAssertTrue(d.clicks.isEmpty, "and the pad under it did not click")
        d.clear()
        d.tap(padCentre + SIMD2(0.06, 0))
        XCTAssertEqual(d.clicks, ["left1"])
    }

    func testASmallButtonOnAPadTakesItsOwnTaps() {
        var d = padded([Region(id: "b", name: "Button", kind: .button, shape: .circle(centre: padCentre, radius: 0.015), priority: 1)],
                       mappings: [Mapping(target: "b", trigger: .tap(count: 1, fingers: 1), action: .media(.playPause))])
        d.tap(padCentre)
        XCTAssertEqual(d.performed, [.media(.playPause)])
        XCTAssertTrue(d.pad.isEmpty)
        d.clear()
        d.tap(padCentre + SIMD2(0.05, 0))
        XCTAssertEqual(d.clicks, ["left1"])
        XCTAssertTrue(d.performed.isEmpty)
    }

    func testASliderPutsASettingWhereTheFingerIs() {
        var d = Desk(Workspace(name: "t", regions: [Region(id: "s", name: "Slider", kind: .slider, shape: .rect(centre: SIMD2(0, 0.3), size: SIMD2(0.20, 0.04), angle: 0))],
                               mappings: [Mapping(target: "s", trigger: .slide, drives: .volume)]))
        d.stroke(from: SIMD2(-0.05, 0.3), to: SIMD2(0.05, 0.3), seconds: 0.3)
        let places = d.commands.compactMap { c -> Double? in if case .drive(.volume, _, let place, _, _) = c { return place } else { return nil } }
        XCTAssertEqual(places.first!, 0.25, accuracy: 1e-9)
        XCTAssertEqual(places.last!, 0.75, accuracy: 1e-9)
        XCTAssertTrue(d.commands.contains { if case .drive(_, _, _, .ended, _) = $0 { return true } else { return false } })
    }

    func testTwoFingersOnACanvasAreTwoStrokes() {
        var d = Desk(Workspace(name: "t", regions: [Region(id: "c", name: "Canvas", kind: .canvas, shape: .rect(centre: SIMD2(0, 0.3), size: SIMD2(0.30, 0.20), angle: 0))]))
        d.stroke(from: SIMD2(-0.05, 0.3), to: SIMD2(0.05, 0.3), seconds: 0.2, offsets: [SIMD2(0, -0.03), SIMD2(0, 0.03)])
        d.frame()  // Two missing pictures end both strokes even without a visible lift.
        let slides = d.events.filter { $0.trigger == .slide }
        XCTAssertEqual(Set(slides.map(\.source)), [1, 2])
        for id in [1, 2] {
            let mine = slides.filter { $0.source == id }
            XCTAssertEqual(mine.first?.phase, .began)
            XCTAssertEqual(mine.last?.phase, .ended)
            XCTAssertEqual(mine.first!.value.y, id == 1 ? 0.35 : 0.65, accuracy: 1e-9)
        }
    }

    func testCanvasBridgesOneMissingTipButEndsAtTheLastContactOnLift() {
        let paper = Region(id: "c", name: "Canvas", kind: .canvas, shape: .rect(centre: .zero, size: SIMD2(0.30, 0.13), angle: 0))
        var d = Desk(Workspace(name: "t", regions: [paper]))
        func tip(_ x: Double, down: Bool = true) -> SurfaceTouch {
            SurfaceTouch(id: 7, at: SIMD2(x, 0.0325), height: down ? 0.007 : 0.05, isDown: down)
        }
        d.frame([tip(-0.02, down: false)])
        XCTAssertTrue(d.events.isEmpty)
        d.frame([tip(0)])
        d.frame([tip(0.005)])
        d.frame()
        XCTAssertEqual(d.events.map(\.phase), [.began, .changed])
        d.frame([tip(0.015)])  // 30 cm/s, with one picture lost at 60 Hz.
        d.frame([tip(0.06, down: false)])
        XCTAssertEqual(d.events.map(\.phase), [.began, .changed, .changed, .ended])
        XCTAssertEqual(d.events.last?.at, tip(0.015).at)
        XCTAssertEqual(d.events.last?.value.x ?? 0, 0.55, accuracy: 1e-9)
        XCTAssertEqual(d.events.last?.value.y ?? 0, 0.75, accuracy: 1e-9)
        d.frame([tip(0.016)])
        XCTAssertEqual(d.events.last?.phase, .began)
    }

    func testCanvasBreaksAtAJumpEvenOnConsecutiveFrames() {
        let paper = Region(id: "c", name: "Canvas", kind: .canvas, shape: .circle(centre: .zero, radius: 0.15))
        var d = Desk(Workspace(name: "t", regions: [paper]))
        d.frame([SurfaceTouch(id: 3, at: .zero)])
        d.frame([SurfaceTouch(id: 3, at: SIMD2(0.10, 0))])
        XCTAssertEqual(d.events.map(\.phase), [.began, .ended, .began])
    }

    func testCanvasDoesNotJoinDistantOrStaleContacts() {
        let paper = Region(id: "c", name: "Canvas", kind: .canvas, shape: .circle(centre: .zero, radius: 0.15))
        var d = Desk(Workspace(name: "t", regions: [paper]))
        let a = SurfaceTouch(id: 3, at: SIMD2(-0.075, 0.075))
        let b = SurfaceTouch(id: 3, at: .zero)
        d.frame([a])
        d.frame()
        d.frame([b])
        XCTAssertEqual(d.events.map(\.phase), [.began, .ended, .began])
        XCTAssertEqual(d.events.first?.value, SIMD2(0.25, 0.75))
        d.t += 0.2
        d.frame([b])
        d.frame()
        d.frame()
        XCTAssertEqual(d.events.map(\.phase), [.began, .ended, .began, .ended, .began, .ended])
    }

    func testIndexPreviewFollowsHitPriorityAndKeepsTheLandingUntilLift() {
        var interactor = SurfaceInteractor()
        let large = Region(id: "pad", name: "Pad", kind: .trackpad, shape: .circle(centre: .zero, radius: 0.2))
        let small = Region(id: "slide", name: "Slider", kind: .slider, shape: .circle(centre: .zero, radius: 0.05))
        var workspace = Workspace(name: "Overlap", regions: [large, small])
        func target(_ t: Double, _ x: Double, _ down: Bool) -> String? {
            let tip = SurfaceTouch(id: 8, at: SIMD2(x, 0), isDown: down)
            let other = SurfaceTouch(id: 9, finger: .little, at: .zero, isDown: false)
            let result = interactor.step(SurfaceFrame(time: t, touches: [tip, other]), workspace: workspace)
            XCTAssertNil(result.indexTargets[9])
            return result.indexTargets[8]
        }
        XCTAssertEqual(target(0, 0, false), small.id)
        XCTAssertEqual(target(0.02, 0, true), small.id)
        XCTAssertEqual(target(0.04, 0.10, true), small.id)
        XCTAssertEqual(target(0.06, 0.10, false), large.id)
        workspace.regions[0].priority = 2
        XCTAssertEqual(target(0.08, 0, false), large.id)
        workspace.regions[0].isEnabled = false
        XCTAssertEqual(target(0.10, 0, false), small.id)
        XCTAssertEqual(target(0.12, 0.3, false), Workspace.everywhere)
    }

    func testLosingTheCameraDoesNotRemoveAThingOrLeaveItsButtonActive() {
        let card = Thing(id: "card", name: "Card")
        let button = Region(id: "control", name: "Play", kind: .button,
                            shape: .circle(centre: .zero, radius: 0.04), attachedTo: card.id)
        var d = Desk(Workspace(name: "Test", regions: [button], things: [card]))
        d.objects = [SurfaceObject(id: 1, identity: card.id, outline: [], centre: .zero)]
        d.rest(1.5)
        XCTAssertNotNil(d.regionsNow[button.id])
        d.clear()
        d.interactor.forgetObjects()
        d.objects = []
        d.frame()
        XCTAssertNil(d.regionsNow[button.id])
        d.rest(2)
        XCTAssertTrue(d.events.isEmpty)
    }

    func testAThingIsADialAndItsButtonGoesWhereItGoes() {
        let cap = Thing(id: "cap", name: "Cap", homeCentre: SIMD2(0.1, 0.2), homeAngle: 0)
        let note = Thing(id: "note", name: "Note", homeCentre: SIMD2(-0.1, 0.2), homeAngle: 0)
        var d = Desk(Workspace(name: "t",
                               regions: [Region(id: "onNote", name: "Play", kind: .button, shape: .rect(centre: SIMD2(-0.1, 0.2), size: SIMD2(0.06, 0.04), angle: 0), attachedTo: "note")],
                               things: [cap, note],
                               mappings: [Mapping(target: "cap", trigger: .turn, drives: .volume, curve: Drive.Curve(gain: 1 / (2 * .pi), step: 1.0 / 16)),
                                          Mapping(target: "cap", trigger: .placed, action: .sound("placed")),
                                          Mapping(target: "cap", trigger: .removed, action: .sound("removed")),
                                          Mapping(target: "onNote", trigger: .tap(count: 1, fingers: 1), action: .media(.playPause)),
                                          Mapping(target: "cap", trigger: .tap(count: 1, fingers: 1), action: .volume(.toggleMute))]))
        func capAt(_ angle: Double, covered: Bool = false) -> SurfaceObject {
            SurfaceObject(id: 1, identity: "cap", outline: [SIMD2(0.08, 0.18), SIMD2(0.12, 0.18), SIMD2(0.12, 0.22), SIMD2(0.08, 0.22)], centre: SIMD2(0.1, 0.2), angle: angle, isCovered: covered)
        }
        func noteAt(_ c: SIMD2<Double>, _ angle: Double) -> SurfaceObject {
            SurfaceObject(id: 2, identity: "note", outline: [], centre: c, angle: angle)
        }
        // what is on the desk when the session starts is simply there
        d.objects = [noteAt(SIMD2(-0.1, 0.2), 0)]
        d.rest(1.5)
        XCTAssertTrue(d.events.isEmpty)
        // the cap is put down
        d.objects.append(capAt(0))
        d.rest(0.5)
        XCTAssertEqual(d.performed, [.sound("placed")])
        d.clear()
        // turned a quarter turn: a quarter of the volume, in sixteenths, a tick for each
        for i in 1...45 { d.objects[1] = capAt(Double(i) / 45 * .pi / 2); d.frame() }
        d.rest(0.6)
        let changes = d.commands.compactMap { c -> Double? in if case .drive(.volume, let ch, _, _, _) = c { return ch.x } else { return nil } }
        XCTAssertEqual(changes.reduce(0, +), 0.25, accuracy: 1.0 / 16)
        XCTAssertTrue(changes.allSatisfy { ($0 * 16).rounded() == $0 * 16 })
        XCTAssertEqual(d.commands.filter { if case .tick = $0 { return true } else { return false } }.count, 4, accuracy: 1)
        XCTAssertEqual(d.triggers(on: "cap").last, .turn)
        XCTAssertEqual(d.events.last?.phase, .ended)
        // a hand over it: it is not taken away, and nothing turns
        d.clear()
        d.objects[1] = capAt(1.0, covered: true)
        d.rest(0.5)
        d.objects.remove(at: 1)          // the tracker loses it for a moment under the hand
        d.rest(0.4)
        d.objects.append(capAt(.pi / 2))
        d.rest(0.5)
        XCTAssertTrue(d.events.isEmpty, "\(d.events)")
        // a tap on the cap itself
        d.tap(SIMD2(0.1, 0.2))
        XCTAssertEqual(d.performed, [.volume(.toggleMute)])
        // the note's button: where the note is, turned as it is turned
        d.clear()
        d.tap(SIMD2(-0.1, 0.2))
        XCTAssertEqual(d.performed, [.media(.playPause)])
        d.objects[0] = noteAt(SIMD2(0.25, 0.35), .pi / 2)
        d.rest(0.6)
        d.clear()
        d.tap(SIMD2(-0.1, 0.2))
        XCTAssertTrue(d.performed.isEmpty, "the button left with the note")
        d.tap(SIMD2(0.25, 0.35 + 0.025))
        XCTAssertEqual(d.performed, [.media(.playPause)], "and works where the note is now (its long side now runs away from the person)")
        // taken away for good
        d.clear()
        d.objects.removeAll { $0.identity == "cap" }
        d.rest(1.2)
        XCTAssertEqual(d.performed, [.sound("removed")])
        d.tap(SIMD2(0.1, 0.2))
        XCTAssertEqual(d.performed, [.sound("removed")], "a tap where the cap was is a tap on bare desk")
    }
}

final class MappingTests: XCTestCase {
    private func one(_ m: [Mapping], context: Context = Context()) -> [MappingEngine.Command] {
        var e = MappingEngine()
        return e.step(time: 1, events: [InteractionEvent(target: "r", trigger: .touchDown, time: 1)], workspace: Workspace(name: "t", mappings: m), context: context)
    }

    func testCodeRunsOnlyWithThePersonsYes() {
        for a in [Action.shell("say hi"), .appleScript("beep"), .shortcut("Morning"), .openURL("file:///Applications/Calculator.app"),
                  .openURL("shortcuts://run-shortcut?name=x"), .type("rm -rf ~\n")] {
            XCTAssertTrue(a.needsAuthorization, "\(a)")
            let no = one([Mapping(id: "m", target: "r", trigger: .touchDown, action: a)])
            XCTAssertEqual(no, [.refused(mapping: "m", reason: "not authorised")])
            let yes = one([Mapping(id: "m", target: "r", trigger: .touchDown, action: a, isAuthorized: true)])
            XCTAssertEqual(yes, [.perform(a, mapping: "m", authorized: true)])
        }
        for a in [Action.openURL("https://example.com/a?b=c"), .type("hello"), .key(KeyStroke(key: 36)), .media(.next), .launch(bundleID: "com.apple.Notes")] {
            XCTAssertFalse(a.needsAuthorization, "\(a)")
        }
    }

    func testTheMappingForTheAppInFrontWinsAndEverywhereIsTheFallback() {
        let general = Mapping(id: "g", target: "r", trigger: .touchDown, action: .media(.playPause))
        let keynote = Mapping(id: "k", target: "r", trigger: .touchDown, conditions: Condition(app: "com.apple.iWork.Keynote"), action: .key(KeyStroke(key: 124)))
        let token = Mapping(id: "t", target: "r", trigger: .touchDown, conditions: Condition(present: "token"), action: .media(.next))
        XCTAssertEqual(one([general, keynote]), [.perform(.media(.playPause), mapping: "g", authorized: false)])
        XCTAssertEqual(one([general, keynote], context: Context(frontApp: "com.apple.iWork.Keynote")), [.perform(.key(KeyStroke(key: 124)), mapping: "k", authorized: false)])
        XCTAssertEqual(one([general, token], context: Context(thingsPresent: ["token"])), [.perform(.media(.next), mapping: "t", authorized: false)])
        XCTAssertEqual(one([keynote]), [], "a mapping whose condition does not hold does nothing")
        let anywhere = Mapping(id: "e", target: Workspace.everywhere, trigger: .touchDown, action: .media(.previous))
        XCTAssertEqual(one([anywhere]), [.perform(.media(.previous), mapping: "e", authorized: false)])
        XCTAssertEqual(one([anywhere, general]), [.perform(.media(.playPause), mapping: "g", authorized: false)], "the target's own first")
    }

    func testADialSendsKeysAndADeadZoneMustBeCrossedFirst() {
        var e = MappingEngine()
        let w = Workspace(name: "t", mappings: [Mapping(id: "m", target: "cap", trigger: .turn, drives: .keys(forward: KeyStroke(key: 124), back: KeyStroke(key: 123), per: 0.2),
                                                        curve: Drive.Curve(gain: 1, deadZone: 0.1))])
        var presses = 0.0
        func turn(_ by: Double, _ phase: InteractionEvent.Phase, _ t: Double) {
            for c in e.step(time: t, events: [InteractionEvent(target: "cap", trigger: .turn, value: SIMD2(by, 0), phase: phase, time: t)], workspace: w, context: Context()) {
                if case .drive(_, let change, _, _, _) = c { presses += change.x }
            }
        }
        turn(0, .began, 0)
        turn(0.09, .changed, 0.1)
        XCTAssertEqual(presses, 0, "inside the dead zone")
        turn(0.25, .changed, 0.2)          // 0.34 in all: 0.24 past the dead zone: one press, 0.04 kept
        XCTAssertEqual(presses, 1)
        turn(0.17, .changed, 0.3)          // 0.41 past: two
        XCTAssertEqual(presses, 2)
        turn(-0.5, .changed, 0.4)          // back to 0.01: nothing past the dead zone: two presses back
        XCTAssertEqual(presses, 0)
        turn(0, .ended, 0.5)
    }
}
