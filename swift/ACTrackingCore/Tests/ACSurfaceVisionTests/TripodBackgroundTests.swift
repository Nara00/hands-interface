import ACSurfaceVision
import XCTest

final class TripodBackgroundTests: XCTestCase {
    func testCardAlreadyPresentInSetupThenMoved() throws {
        let finder = ObjectFinder()
        finder.findInitialControls = true
        var rng = SplitMix(42)
        var card = Placed(item: .card(colour: SIMD3(0.12, 0.32, 0.89), size: SIMD2(0.085, 0.05)), centre: SIMD2(-0.07, 0.3), angle: 0.25)
        let first = Painter.shared.desk(Scene(things: [card]), rng: &rng)
        for i in 0...4 { _ = finder.update(desk: first, hands: [], time: Double(i) / 4) }
        let initial = finder.update(desk: first, hands: [], time: 1.25)
        XCTAssertEqual(initial.count, 1)
        XCTAssertEqual(try XCTUnwrap(initial.first).centre.x, card.centre.x, accuracy: 0.004)
        card.centre.x += 0.16
        let next = Painter.shared.desk(Scene(things: [card]), rng: &rng)
        let moved = finder.update(desk: next, hands: [], time: 1.5)
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(try XCTUnwrap(moved.first).centre.x, card.centre.x, accuracy: 0.004)
    }

    func testMovingCameraKeepsCardOffBackground() throws {
        let finder = ObjectFinder()
        let painter = Painter.shared
        var rng = SplitMix(8)
        let empty = painter.desk(Scene(), noise: 0, rng: &rng)
        let card = Placed(item: .card(colour: SIMD3(0.15, 0.45, 0.85), size: SIMD2(0.09, 0.045)), centre: SIMD2(0.07, 0.29))
        let newView = painter.desk(Scene(things: [card]), lo: SIMD2(-0.15, 0.05), hi: SIMD2(0.43, 0.46), noise: 0, rng: &rng)
        for i in 0...5 { _ = finder.update(desk: empty, hands: [], time: Double(i) / 4) }
        let found = finder.update(desk: newView, hands: [], time: 3)
        let seen = try XCTUnwrap(found.first)
        XCTAssertEqual(seen.centre.x, card.centre.x, accuracy: 0.005)
        XCTAssertEqual(seen.centre.y, card.centre.y, accuracy: 0.005)
        finder.relearn()
        XCTAssertTrue(finder.update(desk: empty, hands: [], time: 4).isEmpty)
        XCTAssertTrue(finder.isLearning)
    }
}
