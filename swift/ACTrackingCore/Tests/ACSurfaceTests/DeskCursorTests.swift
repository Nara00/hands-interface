import XCTest
import simd
@testable import ACSurface

final class DeskCursorTests: XCTestCase {
    private typealias Contact = TrackpadRecognizer.Contact
    private func point(_ x: Double) -> Contact { Contact(id: 1, at: SIMD2(x, 0)) }
    private func pair(_ y: Double) -> [Contact] {
        [Contact(id: 1, at: SIMD2(-0.012, y)), Contact(id: 2, at: SIMD2(0.012, y))]
    }

    func testTapDriftNeverMovesTheClickAndShortCorrectionNeverClicks() {
        var pad = TrackpadRecognizer()
        _ = pad.step(time: 0, contacts: [point(0)])
        XCTAssertEqual(pad.step(time: 0.02, contacts: [point(0.0018)]), [])
        XCTAssertEqual(pad.step(time: 0.04, contacts: []),
                       [.button(.left, isDown: true, clicks: 1), .button(.left, isDown: false, clicks: 1)])

        var correction = TrackpadRecognizer()
        _ = correction.step(time: 0, contacts: [point(0)])
        let moved = correction.step(time: 0.02, contacts: [point(0.003)])
        guard case .move(let d) = moved.first else { return XCTFail("lost the short stroke") }
        XCTAssertGreaterThan(d.x, 0)
        XCTAssertEqual(correction.step(time: 0.04, contacts: []), [])
    }

    func testSmallDragPressesBeforeMovingAndReleasesWithItsOwnFinger() {
        var pad = TrackpadRecognizer()
        _ = pad.step(time: 0, contacts: [point(0)])
        _ = pad.step(time: 0.02, contacts: [])
        _ = pad.step(time: 0.08, contacts: [point(0)])
        let drag = pad.step(time: 0.10, contacts: [point(0.004)])
        XCTAssertEqual(drag.first, .button(.left, isDown: true, clicks: 1))
        XCTAssertEqual(drag.count, 2)
        let extra = Contact(id: 2, at: SIMD2(0.02, 0))
        _ = pad.step(time: 0.12, contacts: [point(0.008), extra])
        XCTAssertEqual(pad.step(time: 0.14, contacts: [extra]), [.button(.left, isDown: false, clicks: 1)])
        XCTAssertEqual(pad.step(time: 0.16, contacts: []), [])
    }

    func testLandingStartsAtContactAndLiftAndDepthHolesCannotPullItSideways() {
        var estimator = ContactEstimator()
        func sample(_ frame: Int, _ x: Double, _ height: Double?) -> SurfaceTouch {
            let tip = SurfaceTouch(id: 1, at: SIMD2(x, 0), height: height, contact: 0, isDown: false)
            return estimator.step(time: Double(frame) / 60, touches: [tip])[0]
        }
        _ = sample(0, -0.03, 0.022)
        for i in 1...10 { _ = sample(i, 0, -0.002) }
        let landed = sample(11, 0, -0.002)
        XCTAssertTrue(landed.isDown)
        XCTAssertEqual(landed.at, .zero)
        XCTAssertEqual(sample(12, 0.018, nil).at, .zero)
        XCTAssertEqual(sample(13, 0, -0.002).at, .zero)
        let rising = sample(14, 0.012, 0.005)
        XCTAssertTrue(rising.isDown)
        XCTAssertEqual(rising.at, .zero)
        XCTAssertTrue(sample(15, 0.02, 0.05).isDown)
        XCTAssertFalse(sample(16, 0.02, 0.05).isDown)
    }

    func testStaleSampleGapAndSlotJumpDoNotDriveOrClick() {
        var pad = TrackpadRecognizer()
        _ = pad.step(time: 0, contacts: [point(0)])
        XCTAssertEqual(pad.step(time: 0, contacts: [point(0.012)]), [])
        XCTAssertEqual(pad.step(time: -0.01, contacts: []), [])
        XCTAssertEqual(pad.step(time: 0.02, contacts: [point(0.18)]), [])
        XCTAssertEqual(pad.step(time: 0.04, contacts: []), [])
        _ = pad.step(time: 0.1, contacts: [point(0)])
        XCTAssertEqual(pad.step(time: 0.26, contacts: []), [])
        _ = pad.step(time: 0.3, contacts: [point(0)])
        XCTAssertEqual(pad.step(time: 0.5, contacts: [point(0.02)]), [])
        XCTAssertEqual(pad.step(time: 0.52, contacts: []), [])
    }

    func testGapEndsDragAndMomentumOnce() {
        var pad = TrackpadRecognizer()
        _ = pad.step(time: 0, contacts: [point(0)])
        _ = pad.step(time: 0.02, contacts: [])
        _ = pad.step(time: 0.06, contacts: [point(0)])
        _ = pad.step(time: 0.08, contacts: [point(0.01)])
        XCTAssertEqual(pad.step(time: 0.28, contacts: [point(0.03)]), [.button(.left, isDown: false, clicks: 1)])
        XCTAssertEqual(pad.step(time: 0.30, contacts: []), [])
        for i in 0...5 { _ = pad.step(time: 0.4 + Double(i) / 60, contacts: pair(Double(i) * 0.005)) }
        _ = pad.step(time: 0.5, contacts: [])
        XCTAssertEqual(pad.step(time: 0.7, contacts: []), [.scroll(.zero, .momentumEnded)])
        XCTAssertTrue(pad.isIdle)
    }

    func testSameStrokeHasSameGainAcrossPacketRates() {
        func stroke(_ hz: Int) -> Double {
            var pad = TrackpadRecognizer()
            pad.tuning.slack = 0
            var distance = 0.0
            for i in 0...hz / 5 {
                let t = Double(i) / Double(hz)
                for case .move(let d) in pad.step(time: t, contacts: [point(0.2 * t)]) { distance += d.x }
            }
            return distance
        }
        XCTAssertEqual(stroke(30), stroke(60), accuracy: 0.01)
        XCTAssertEqual(stroke(120), stroke(60), accuracy: 0.01)
    }

    func testFastScrollKeepsTravelBeyondThresholdAndCoastsByElapsedTime() {
        var pad = TrackpadRecognizer()
        pad.tuning.scrollAccelMax = 0
        _ = pad.step(time: 0, contacts: pair(0))
        let start = pad.step(time: 0.02, contacts: pair(0.01))
        XCTAssertEqual(start, [.scroll(.zero, .began), .scroll(SIMD2(0, -36), .changed)])
        for i in 2...4 { _ = pad.step(time: 0.02 * Double(i), contacts: pair(0.01 * Double(i))) }
        _ = pad.step(time: 0.10, contacts: [])
        func coast(_ steps: Int) -> Double {
            var copy = pad
            var distance = 0.0
            for i in 1...steps {
                for case .scroll(let d, .momentum) in copy.step(time: 0.10 + 0.20 * Double(i) / Double(steps), contacts: []) {
                    distance += d.y
                }
            }
            return distance
        }
        XCTAssertLessThan(coast(12), 0)
        XCTAssertEqual(coast(6), coast(12), accuracy: 0.01)
    }

    private let workspace = Workspace(name: "Desk", regions: [
        Region(id: "pad", name: "Pad", kind: .trackpad, shape: .circle(centre: .zero, radius: 0.3))
    ])

    func testOtherHandNeverJoinsOrInheritsTheStroke() {
        var desk = SurfaceInteractor()
        let rest = SurfaceTouch(id: 9, hand: 1, at: SIMD2(0.1, 0))
        func frame(_ i: Int, _ touches: [SurfaceTouch]) -> [TrackpadEvent] {
            desk.step(SurfaceFrame(time: Double(i) / 60, touches: touches), workspace: workspace).trackpad.map(\.event)
        }
        _ = frame(0, [SurfaceTouch(id: 1, at: .zero)])
        _ = frame(1, [rest, SurfaceTouch(id: 1, at: .zero)])
        let motion = frame(2, [rest, SurfaceTouch(id: 1, at: SIMD2(0.015, 0))])
        guard case .move(let d) = motion.first, d.x > 0 else { return XCTFail("second hand stole the pointer: \(motion)") }
        XCTAssertEqual(frame(3, [rest]), [])
        XCTAssertEqual(frame(10, [SurfaceTouch(id: 9, hand: 1, at: SIMD2(0.11, 0))]), [])
        XCTAssertEqual(frame(11, []), [])
    }

    func testRestingFiveTipsAndTheirStaggeredLiftDoNothing() {
        var desk = SurfaceInteractor()
        let flat = Finger.allCases.map { SurfaceTouch(id: $0.rawValue, finger: $0, at: SIMD2(Double($0.rawValue) * 0.02, 0)) }
        for i in 0...5 {
            let frame = SurfaceFrame(time: Double(i) / 60, touches: Array(flat.dropFirst(i)))
            XCTAssertTrue(desk.step(frame, workspace: workspace).trackpad.isEmpty)
        }
    }

    func testVanishedDepthTipIsNotATapAndDisabledPadReleasesDrag() {
        var desk = SurfaceInteractor()
        let tip = SurfaceTouch(id: 1, at: .zero, height: 0.007)
        _ = desk.step(SurfaceFrame(time: 0, touches: [tip]), workspace: workspace)
        XCTAssertTrue(desk.step(SurfaceFrame(time: 0.02), workspace: workspace).trackpad.isEmpty)
        _ = desk.step(SurfaceFrame(time: 1, touches: [tip]), workspace: workspace)
        let up = SurfaceTouch(id: 1, at: .zero, height: 0.04, isDown: false)
        XCTAssertEqual(desk.step(SurfaceFrame(time: 1.02, touches: [up]), workspace: workspace).trackpad.count, 2)
        _ = desk.step(SurfaceFrame(time: 1.04, touches: [tip]), workspace: workspace)
        var moved = tip
        moved.at.x = 0.01
        _ = desk.step(SurfaceFrame(time: 1.06, touches: [moved]), workspace: workspace)
        let end = desk.step(SurfaceFrame(time: 1.08, touches: [moved]), workspace: Workspace(name: "Empty"))
        XCTAssertEqual(end.trackpad.map(\.event), [.button(.left, isDown: false, clicks: 1)])
    }
}
