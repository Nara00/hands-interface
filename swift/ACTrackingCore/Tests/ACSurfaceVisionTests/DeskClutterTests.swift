import ACSurface
@testable import ACSurfaceVision
import XCTest
import simd

final class DeskClutterTests: XCTestCase {
    private func masks(_ hand: Hand) -> [[SIMD2<Double>]] {
        let forward = SIMD2(cos(hand.angle), sin(hand.angle))
        var seen = SurfaceHand(id: 1, knuckle: hand.wrist + 0.10 * forward,
                               palm: hand.wrist + 0.05 * forward, outline: hand.outline)
        seen.wrist = hand.wrist
        return ObjectFinder.exclusions(for: [seen], lo: Painter.lo, hi: Painter.hi)
    }

    func testForearmReachesEachEdgeWithoutHidingTheDeskBesideIt() {
        let centre = SIMD2(0.0, 0.3)
        for end in [SIMD2(0, 0.101), SIMD2(0, 0.499), SIMD2(0.299, 0.3), SIMD2(-0.299, 0.3), SIMD2(0.299, 0.499)] {
            let axis = simd_normalize(centre - end)
            let polygons = masks(Hand(wrist: centre, angle: atan2(axis.y, axis.x)))
            func hidden(_ p: SIMD2<Double>) -> Bool { polygons.contains { Geometry.contains($0, p) } }
            XCTAssertTrue(hidden(end))
            XCTAssertTrue(hidden(centre + 0.06 * axis))
            XCTAssertFalse(hidden(centre - 0.12 * axis + 0.10 * SIMD2(-axis.y, axis.x)))
        }
        var collapsed = SurfaceHand(id: 2, knuckle: centre, palm: centre, outline: Hand(wrist: centre).outline)
        collapsed.wrist = centre
        XCTAssertEqual(ObjectFinder.exclusions(for: [collapsed], lo: Painter.lo, hi: Painter.hi), [collapsed.outline])
    }

    func testWatchIsMaskedAndForearmCoversAnExistingCard() throws {
        let rig = Rig()
        rig.learn()
        let card = Placed(item: .disc(colour: SIMD3(0.2, 0.3, 0.9), radius: 0.02), centre: SIMD2(0, 0.15))
        rig.scene.things = [card]
        rig.run(1)
        let id = try XCTUnwrap(rig.objects.first?.id)
        let hand = Hand(wrist: SIMD2(0, 0.31))
        let hands = masks(hand)
        // A watch separated from both the hand and the picture edge by desk-coloured pixels.
        let watch = Placed(item: .disc(colour: SIMD3(0.8, 0.1, 0.2), radius: 0.02), centre: SIMD2(0, 0.23))
        let other = Placed(item: card.item, centre: SIMD2(0.14, 0.23))
        let desk = Painter.shared.desk(Scene(things: [watch, other]), rng: &rig.rng)
        for n in 0...5 {
            let t = rig.time + Double(n) / 4
            let found = rig.finder.update(desk: desk, hands: hands, time: t)
            rig.objects = rig.tracker.update(found: found, hands: hands, time: t, view: nil)
        }
        XCTAssertTrue(rig.objects.contains { $0.id == id && $0.isCovered && !$0.isSettled })
        XCTAssertEqual(rig.objects.filter { !$0.isCovered }.map { $0.centre.x }.first ?? 0, 0.14, accuracy: 0.003)
        XCTAssertEqual(rig.objects.count, 2)
    }

    func testLearningAndRelearningNeedAnUninterruptedClearDesk() {
        let rig = Rig()
        let empty = Painter.shared.desk(Scene(), rng: &rig.rng)
        let sleeve = Placed(item: .card(colour: SIMD3(0.1, 0.2, 0.7), size: SIMD2(0.1, 0.08)), centre: SIMD2(-0.15, 0.23))
        let occupied = Painter.shared.desk(Scene(things: [sleeve]), rng: &rig.rng)
        let hand = Hand(wrist: SIMD2(0, 0.26))
        for start in [0.0, 5.0] {
            if start > 0 { rig.finder.relearn() }
            _ = rig.finder.update(desk: occupied, hands: [], time: start)
            for i in 1...6 {
                _ = rig.finder.update(desk: occupied, hands: [hand.outline], time: start + Double(i) / 4)
            }
            XCTAssertTrue(rig.finder.isLearning)
            for i in 7...11 {
                XCTAssertTrue(rig.finder.update(desk: empty, hands: [], time: start + Double(i) / 4).isEmpty)
                XCTAssertEqual(rig.finder.isLearning, i < 11)
            }
            XCTAssertEqual(rig.finder.update(desk: occupied, hands: [], time: start + 3).count, 1)
        }
    }

    func testCameraEdgeInsideTheMapCannotStartAThing() throws {
        // At 17 degrees down the bottom of the picture cuts through the first card, inside the map.
        var camera = TestCamera()
        camera.position.z = 0.30
        camera.target.y = 0.88
        let rect = try XCTUnwrap(DeskRectifier(homography: camera.imageToDesk, lo: Painter.lo, hi: Painter.hi))
        var rng = SplitMix(4)
        let card = Item.card(colour: SIMD3(0.1, 0.2, 0.8), size: SIMD2(0.08, 0.10))
        let scene = Scene(things: [Placed(item: card, centre: SIMD2(0, 0.18)), Placed(item: card, centre: SIMD2(0, 0.38))])
        let empty = try XCTUnwrap(rect.rectify(camera.picture(Scene(), rng: &rng)))
        let full = try XCTUnwrap(rect.rectify(camera.picture(scene, rng: &rng)))
        let finder = ObjectFinder(), tracker = ObjectTracker()
        for i in 0..<5 { _ = finder.update(desk: empty, hands: [], time: Double(i) / 4) }
        var found: [Found] = []
        for i in 5...10 {
            let t = Double(i) / 4
            found = finder.update(desk: full, hands: [], time: t)
            _ = tracker.update(found: found, hands: [], time: t, view: nil)
        }
        XCTAssertTrue(found.contains { $0.centre.y < 0.25 && $0.touchesEdge })
        XCTAssertEqual(tracker.objects().count, 1)
        XCTAssertEqual(tracker.objects().first?.centre.y ?? 0, 0.38, accuracy: 0.004)
        XCTAssertNil(finder.colour(at: SIMD2(0, 0.12)))
    }

    private func blob(x: Double = 0, angle: Double = 0, hand: Bool = false, edge: Bool = false) -> Found {
        let c = SIMD2(x, 0.25)
        let outline = [SIMD2(-0.04, -0.02), SIMD2(0.04, -0.02), SIMD2(0.04, 0.02), SIMD2(-0.04, 0.02)].map { c + $0 }
        return Found(outline: outline, centre: c, box: OrientedBox(centre: c, size: SIMD2(0.08, 0.04), angle: angle),
                     colour: SIMD3(0.1, 0.3, 0.8), area: 0.0032, touchesHand: hand, touchesEdge: edge, shadowFraction: 0)
    }

    func testPartialBlobsAndCoveredTimeCannotConfirmAThing() {
        for (found, hands) in [([blob(hand: true)], []), ([blob(edge: true)], []), ([], [blob().outline])] {
            let tracker = ObjectTracker()
            _ = tracker.update(found: [blob()], hands: [], time: 0, view: nil)
            for n in 1...4 { _ = tracker.update(found: found, hands: hands, time: Double(n) / 4, view: nil) }
            XCTAssertTrue(tracker.update(found: [blob()], hands: [], time: 1.25, view: nil).isEmpty)
            for n in 6...8 { _ = tracker.update(found: [blob()], hands: [], time: Double(n) / 4, view: nil) }
            XCTAssertEqual(tracker.objects().count, 1)
        }
    }

    func testUnrecognisedThingsNeedFreshStillViewsAfterMotionCoverLossOrAGap() throws {
        let tracker = ObjectTracker()
        func step(_ n: Int, _ found: [Found], hands: [[SIMD2<Double>]] = []) -> [SurfaceObject] {
            tracker.update(found: found, hands: hands, time: Double(n) / 4, view: nil)
        }
        for n in 0...2 { XCTAssertTrue(step(n, [blob()]).isEmpty) }
        let first = try XCTUnwrap(step(3, [blob()]).first)
        XCTAssertTrue(first.isSettled)
        XCTAssertEqual(step(4, [blob(x: 0.01)]).first?.isSettled, false)
        XCTAssertEqual(step(5, [blob(x: 0.01, angle: 0.3)]).first?.isSettled, false)
        for n in 6...7 { XCTAssertEqual(step(n, [blob(x: 0.01, angle: 0.3)]).first?.isSettled, false) }
        XCTAssertEqual(step(8, [blob(x: 0.01, angle: 0.3)]).first?.isSettled, true)
        XCTAssertEqual(step(9, [], hands: [blob().outline]).first?.isSettled, false)
        XCTAssertEqual(step(10, [blob()]).first?.isSettled, false)
        XCTAssertEqual(step(11, []).first?.isSettled, false)
        XCTAssertEqual(step(12, [blob()]).first?.isSettled, false)
        XCTAssertEqual(step(17, [blob()]).first?.isSettled, false)
        for n in 18...20 { _ = step(n, [blob()]) }
        XCTAssertEqual(tracker.objects().first?.id, first.id)
        XCTAssertEqual(tracker.objects().first?.isSettled, true)
    }

    func testNamingAStillCardDoesNotRequireMovingIt() throws {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .card(colour: SIMD3(0.1, 0.2, 0.8), size: SIMD2(0.08, 0.05)), centre: SIMD2(0, 0.3))]
        rig.run(1)
        let id = try XCTUnwrap(rig.objects.first?.id)
        let appearance = try XCTUnwrap(rig.tracker.appearance(of: id))
        rig.tracker.things = [Thing(id: "card", name: "Card", appearance: appearance.encoded())]
        XCTAssertEqual(rig.step().first?.identity, "card")
        rig.scene.hands = [Hand(wrist: SIMD2(0, 0.22))]
        XCTAssertEqual(rig.step().first?.identity, "card")
        XCTAssertTrue(rig.objects.first?.isCovered == true)
    }
}
