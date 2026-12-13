import XCTest
import ACSurface

/// Synthetic 60 Hz steps. The five knots are the guided session's 5/25/50/75/95 percentiles
/// in millimetres. They tell us nothing about timing, so taps and lifts have explicit cycles.
final class GuidedDeskTests: XCTestCase {
    private struct Samples {
        var seed: UInt64 = 42

        mutating func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 40) / Double(1 << 24)
        }

        mutating func heights(_ mm: [Double], frames: Int = 480, cycle: Int? = nil) -> [Double?] {
            let knots = [0.05, 0.25, 0.50, 0.75, 0.95]
            return (0..<frames).map { i in
                let u = random()
                // Start and end each tap high. Sample the low part around the middle.
                let q = cycle.map { abs(2 * (Double(i % $0) + u) / Double($0) - 1) } ?? u
                let k = (1...4).first { q <= knots[$0] } ?? 4
                let f = (q - knots[k - 1]) / (knots[k] - knots[k - 1])
                if random() < 0.04 || (210..<214).contains(i) { return nil }
                return (mm[k - 1] + (mm[k] - mm[k - 1]) * f) / 1000
            }
        }
    }

    private struct Step {
        var down = 0, landings = 0, thumbDown = 0
        var events: [TrackpadEvent] = []
    }

    private struct Index {
        let desk = Workspace(name: "Desk", regions: [
            Region(id: "pad", name: "Pad", kind: .trackpad, shape: .circle(centre: .zero, radius: 1))
        ])
        var estimator = ContactEstimator(), interactor = SurfaceInteractor()
        var samples = Samples(seed: 73)
        var frame = 0, wasDown = false
        var x = 0.0

        // Heights and total horizontal travel in millimetres. Give every plateau depth noise.
        mutating func run(_ frames: Int, mm: Double?, travel: Double = 0) -> Step {
            var result = Step()
            for _ in 0..<frames {
                let t = Double(frame) / 60
                frame += 1
                x += travel / Double(frames)
                let height = mm.map { ($0 + 1.2 * (samples.random() - 0.5)) / 1000 }
                let tip = SurfaceTouch(id: 1, at: SIMD2(x / 1000, 0), height: height, contact: 0, isDown: false)
                let touches = estimator.step(time: t, touches: [tip])
                if touches[0].isDown {
                    result.down += 1
                    if !wasDown { result.landings += 1 }
                }
                wasDown = touches[0].isDown
                result.events += interactor.step(SurfaceFrame(time: t, touches: touches), workspace: desk).trackpad.map(\.event)
            }
            return result
        }
    }

    private func click(_ count: Int) -> [TrackpadEvent] {
        [.button(.left, isDown: true, clicks: count), .button(.left, isDown: false, clicks: count)]
    }

    func testClearLiftsClickOnReturnEvenWhenTheFingerStaysDown() {
        var tip = Index()
        // A raised rest also checks that an absolute height cannot arm the click.
        tip.estimator.learnRest(from: [SurfaceTouch(id: 1, at: .zero, height: 0.012)], time: 0)
        XCTAssertTrue(tip.run(240, mm: 12).events.isEmpty)
        XCTAssertTrue(tip.run(6, mm: 29).events.isEmpty)
        XCTAssertEqual(tip.run(15, mm: 12).events, click(1))
        XCTAssertTrue(tip.run(6, mm: 32).events.isEmpty)
        XCTAssertEqual(tip.run(35, mm: 12).events, click(2))
        XCTAssertTrue(tip.run(8, mm: 28).events.isEmpty, "lifting cannot repeat the last click")
        XCTAssertEqual(tip.run(35, mm: 12).events, click(1))
    }

    func testASecondLandingThatMovesDragsButTheFirstOnlyPoints() {
        var tip = Index()
        _ = tip.run(30, mm: -2)
        _ = tip.run(6, mm: 23)
        let slide = tip.run(30, mm: -2, travel: 40)
        XCTAssertFalse(slide.events.isEmpty)
        XCTAssertTrue(slide.events.allSatisfy { if case .move = $0 { return true }; return false })
        _ = tip.run(6, mm: 19)
        XCTAssertEqual(tip.run(14, mm: -2).events, click(1))
        XCTAssertTrue(tip.run(5, mm: 19).events.isEmpty)
        let drag = tip.run(20, mm: -2, travel: 10)
        XCTAssertEqual(drag.events.first, .button(.left, isDown: true, clicks: 1))
        XCTAssertTrue(drag.events.contains { if case .move = $0 { return true }; return false })
        XCTAssertEqual(tip.run(6, mm: 20).events, [.button(.left, isDown: false, clicks: 1)])
    }

    func testAlternatingHighAndMissingDepthReleasesADrag() {
        var tip = Index()
        _ = tip.run(10, mm: -2)
        XCTAssertEqual(tip.run(5, mm: 40).events, click(1))
        let drag = tip.run(18, mm: -2, travel: 10)
        XCTAssertEqual(drag.events.first, .button(.left, isDown: true, clicks: 1))
        var events: [TrackpadEvent] = []
        for _ in 0..<12 {
            events += tip.run(1, mm: 40).events
            events += tip.run(1, mm: nil).events
        }
        XCTAssertFalse(tip.wasDown)
        XCTAssertEqual(events, [.button(.left, isDown: false, clicks: 1)])
    }

    func testTrackingDropoutAtEndOfStrokeDoesNotClick() {
        var tip = Index()
        XCTAssertFalse(tip.run(20, mm: -2, travel: 30).events.isEmpty)
        let t = Double(tip.frame) / 60
        tip.frame += 1
        let missing = tip.estimator.step(time: t, touches: [])
        XCTAssertTrue(tip.interactor.step(SurfaceFrame(time: t, touches: missing), workspace: tip.desk).trackpad.isEmpty)
        let lift = tip.run(4, mm: 40)
        XCTAssertEqual(lift.down, 1)
        XCTAssertTrue(lift.events.isEmpty, "\(lift.events)")
        XCTAssertEqual(tip.run(12, mm: -2).landings, 1)
        XCTAssertEqual(tip.run(4, mm: 40).events, click(1))
    }

    func testRepositioningDepthLossAndBriefSpikesDoNotClick() {
        var tip = Index()
        _ = tip.run(35, mm: -2)
        for (frames, mm, travel) in [(8, 19.0, 28.0), (60, 22, 0), (2, 30, 0)] {
            XCTAssertTrue(tip.run(frames, mm: mm, travel: travel).events.isEmpty)
            XCTAssertTrue(tip.run(32, mm: -2).events.isEmpty)
        }
        _ = tip.run(8, mm: 18)
        _ = tip.run(10, mm: nil)
        XCTAssertTrue(tip.run(32, mm: -2).events.isEmpty)
    }

    func testRepeatedShallowDipsDuringHoverCannotMoveThePointer() {
        var tip = Index()
        _ = tip.run(12, mm: 16)
        _ = tip.run(2, mm: -4)
        var landings = 0, down = 0, events: [TrackpadEvent] = []
        for _ in 0..<12 {
            for part in [tip.run(5, mm: 14, travel: 4), tip.run(10, mm: 0.6, travel: 9)] {
                landings += part.landings
                down += part.down
                events += part.events
            }
        }
        XCTAssertEqual(landings, 0)
        XCTAssertEqual(down, 0)
        XCTAssertEqual(events.count, 0)
        XCTAssertEqual(tip.run(20, mm: -2).landings, 1)
    }

    func testASlideSurvivesABriefRiseOverTheLiftThreshold() {
        var tip = Index()
        let parts = [tip.run(120, mm: -3.5, travel: 40), tip.run(14, mm: 5, travel: 8),
                     tip.run(4, mm: 7.5, travel: 2), tip.run(120, mm: -2, travel: 40)]
        XCTAssertEqual(parts.reduce(0) { $0 + $1.landings }, 1)
        XCTAssertGreaterThan(parts.reduce(0) { $0 + $1.down }, 258 * 9 / 10)
    }

    func testGuidedDesk() {
        let desk = Workspace(name: "Desk", regions: [
            Region(id: "desk", name: "Desk", kind: .trackpad, shape: .rect(centre: .zero, size: SIMD2(8, 8), angle: 0))
        ])
        var samples = Samples(), estimator = ContactEstimator(), interactor = SurfaceInteractor()
        var frame = 0, wasDown = false
        let flat = [-3.2, -2.6, -2.4, -2.2, -2.0]
        let lifted = [Double?](repeating: 0.035, count: 20)

        func run(_ heights: [Double?], travel: Double = 0, middle: [Double?]? = nil, otherHand: Bool = false) -> Step {
            var result = Step()
            let thumb = samples.heights(flat, frames: heights.count)
            for i in heights.indices {
                let t = Double(frame) / 60
                frame += 1
                let y = travel * Double(i) / Double(heights.count)
                func tip(_ finger: Finger, _ height: Double?, _ x: Double, _ y: Double, hand: Int = 0) -> SurfaceTouch {
                    SurfaceTouch(id: SurfaceGeometry.touchID(hand: hand, finger: finger), hand: hand, finger: finger,
                                 at: SIMD2(x, y), height: height, contact: 0, isDown: false)
                }
                var raw = [tip(.thumb, thumb[i], -0.045, 0), tip(.index, heights[i], 0, y)]
                if let middle { raw.append(tip(.middle, middle[i], 0.022, y)) }
                if otherHand {
                    for finger in Finger.allCases {
                        raw.append(tip(finger, -0.0024, 0.15 + Double(finger.rawValue) * 0.02, 0, hand: 1))
                    }
                }
                let touches = estimator.step(time: t, touches: raw)
                if touches[0].isDown { result.thumbDown += 1 }
                if touches[1].isDown {
                    result.down += 1
                    if !wasDown { result.landings += 1 }
                }
                wasDown = touches[1].isDown
                result.events += interactor.step(SurfaceFrame(time: t, touches: touches), workspace: desk).trackpad.map(\.event)
            }
            return result
        }

        XCTAssertGreaterThan(run(samples.heights(flat)).down, 456)
        let slides = [
            [-7.7, -4.7, -2.4, 1.3, 4.5], [-3.8, -2.4, -0.6, 1.7, 4.2],
            [-7.1, -3.6, -0.9, 1.9, 5.6], [-7.9, -3.8, 1.5, 2.6, 4.5]
        ]
        for (i, mm) in slides.enumerated() {
            _ = run(lifted)
            let stroke = run(samples.heights(mm), travel: 0.14, otherHand: i == 3)
            XCTAssertEqual(stroke.landings, 1, "slide \(i + 1)")
            XCTAssertGreaterThan(stroke.down, 456, "slide \(i + 1)")
            XCTAssertGreaterThan(stroke.thumbDown, 456)
            XCTAssertFalse(stroke.events.isEmpty)
            XCTAssertTrue(stroke.events.allSatisfy { if case .move = $0 { return true }; return false },
                          "a resting thumb joined slide \(i + 1)")
        }
        // Start hovering directly from contact so a stuck finger cannot pass by never landing.
        let hover = run(samples.heights([-5.7, -0.4, 4.2, 13.7, 25.3]), travel: 0.015)
        XCTAssertLessThanOrEqual(hover.landings, 1)
        XCTAssertLessThan(hover.down, 48)

        _ = run(lifted)
        let taps = run(samples.heights([-2.8, -1.5, -0.5, 4.7, 15.0], frames: 5 * 26, cycle: 26))
        XCTAssertEqual(taps.landings, 5)
        let doubles = [-4.3, -2.6, -0.9, 10.6, 28.4]
        for _ in 0..<3 {
            _ = run(lifted)
            XCTAssertEqual(run(samples.heights(doubles, frames: 48, cycle: 24)).landings, 2)
        }
        let relocate = run(samples.heights([-7.3, 2.2, 8.1, 16.1, 36.5], cycle: 120), travel: 0.2)
        XCTAssertEqual(relocate.landings, 4)
        let scroll = [-4.8, -1.7, 2.2, 6.0, 14.6]
        let pair = run(samples.heights(scroll, cycle: 120), travel: 0.16, middle: samples.heights(scroll, cycle: 120))
        XCTAssertTrue(pair.events.contains { if case .scroll(_, .changed) = $0 { return true }; return false })
    }

    func testThumbCannotClaimThePointerBeforeTheOtherHandLands() {
        let desk = Workspace(name: "Desk", regions: [
            Region(id: "pad", name: "Pad", kind: .trackpad, shape: .circle(centre: .zero, radius: 1))
        ])
        var interactor = SurfaceInteractor()
        let thumb = SurfaceTouch(id: 0, finger: .thumb, at: .zero)
        for i in 0...2 {
            var touches = [thumb]
            if i > 0 { touches.append(SurfaceTouch(id: 9, hand: 1, at: SIMD2(Double(i) * 0.01, 0))) }
            let output = interactor.step(SurfaceFrame(time: Double(i) / 60, touches: touches), workspace: desk)
            if i == 2 {
                guard case .move = output.trackpad.first?.event else { return XCTFail("thumb took the pointer") }
            }
        }
    }
}
