import XCTest
import CoreGraphics
import Vision
import simd
import ACSurface
import ACSurfaceVision

private let blue = SIMD3(0.15, 0.30, 0.75), red = SIMD3(0.80, 0.15, 0.15), green = SIMD3(0.20, 0.65, 0.25)

private func report(_ s: String) { print("[ACSurfaceVision] " + s) }

final class ACSurfaceVisionTests: XCTestCase {

    // MARK: Rectification

    func testRectificationPutsGridPointsWithinOnePixel() throws {
        let cam = TestCamera()
        let rect = try XCTUnwrap(DeskRectifier(homography: cam.imageToDesk, lo: Painter.lo, hi: Painter.hi))
        // Point conversions both ways.
        for q in [SIMD2(-0.25, 0.12), SIMD2(0.0, 0.3), SIMD2(0.28, 0.48)] {
            let p = try XCTUnwrap(rect.imagePoint(ofDeskPoint: q))
            XCTAssertLessThan(simd_length(try XCTUnwrap(rect.deskPoint(ofImagePoint: p)) - q), 1e-9)
        }
        // The homography from four correspondences is the camera's.
        let corners = [SIMD2(-0.3, 0.1), SIMD2(0.3, 0.1), SIMD2(0.3, 0.5), SIMD2(-0.3, 0.5)]
        let imagePts = corners.map { rect.imagePoint(ofDeskPoint: $0)! }
        let h = try XCTUnwrap(DeskRectifier.homography(from: imagePts, to: corners))
        let check = DeskRectifier(homography: h, lo: Painter.lo, hi: Painter.hi)!
        XCTAssertLessThan(simd_length(check.deskPoint(ofImagePoint: SIMD2(480, 400))! - rect.deskPoint(ofImagePoint: SIMD2(480, 400))!), 1e-6)

        // Black dots drawn in the camera picture at known desk points, on a plain desk.
        var grid: [SIMD2<Double>] = []
        for x in stride(from: -0.24, through: 0.24, by: 0.08) { for y in stride(from: 0.14, through: 0.46, by: 0.08) { grid.append(SIMD2(x, y)) } }
        var rng = SplitMix(3)
        let picture = cam.picture(Scene(plainDesk: SIMD3(0.85, 0.85, 0.82)), noise: 0.005, rng: &rng, dots: grid)
        let desk = try XCTUnwrap(rect.rectify(picture))
        XCTAssertEqual(desk.width, 300); XCTAssertEqual(desk.height, 200)
        var worst = 0.0
        for q in grid {
            let e = desk.pixel(of: q)
            var sw = 0.0, s = SIMD2<Double>(0, 0)
            for j in (Int(e.y) - 6)...(Int(e.y) + 6) {
                for i in (Int(e.x) - 6)...(Int(e.x) + 6) where i >= 0 && j >= 0 && i < desk.width && j < desk.height {
                    let k = j * desk.width + i
                    let wgt = max(0, 0.8 - Double(desk.red[k] + desk.green[k] + desk.blue[k]) / 3)
                    sw += wgt; s += wgt * SIMD2(Double(i) + 0.5, Double(j) + 0.5)
                }
            }
            XCTAssertGreaterThan(sw, 0)
            worst = max(worst, simd_length(s / sw - e))
        }
        report(String(format: "rectification: %d grid points, worst error %.2f desk px (%.2f mm)", grid.count, worst, worst * 2))
        XCTAssertLessThan(worst, 1.0)
    }

    // MARK: Finding

    private func checkFound(_ found: [Found], _ things: [Placed], label: String, centreTol: Double = 0.003, areaTol: Double = 0.10) {
        XCTAssertEqual(found.count, things.count, label)
        for t in things {
            let truthArea: Double
            switch t.item {
            case .card(_, let s), .note(let s, _): truthArea = s.x * s.y
            case .disc(_, let r), .cap(let r): truthArea = .pi * r * r
            }
            guard let f = found.min(by: { simd_length($0.centre - t.centre) < simd_length($1.centre - t.centre) }) else { XCTFail(label); continue }
            let ce = simd_length(f.centre - t.centre), ae = f.area / truthArea - 1
            report(String(format: "%@: thing at (%.3f, %.3f): centre error %.2f mm, area error %+.1f %%, %d-point outline",
                          label, t.centre.x, t.centre.y, ce * 1000, ae * 100, f.outline.count))
            XCTAssertLessThan(ce, centreTol, label)
            XCTAssertLessThan(abs(ae), areaTol, label)
            XCTAssertGreaterThan(f.outline.count, 3)
        }
    }

    private var fourThings: [Placed] {
        [Placed(item: .card(colour: blue, size: SIMD2(0.08, 0.05)), centre: SIMD2(-0.17, 0.38), angle: 0.4),
         Placed(item: .disc(colour: green, radius: 0.025), centre: SIMD2(0.12, 0.40)),
         Placed(item: .note(size: SIMD2(0.076, 0.076), lines: ["PLAY", "MUSICA"]), centre: SIMD2(-0.05, 0.22), angle: -0.2),
         Placed(item: .cap(radius: 0.016), centre: SIMD2(0.18, 0.20), angle: 1.0)]
    }

    func testThingsAreFoundWhereTheyAreAndAsLargeAsTheyAre() {
        let rig = Rig()
        rig.learn()
        XCTAssertFalse(rig.finder.isLearning)
        rig.scene.things = fourThings
        rig.step(3)
        checkFound(rig.found, fourThings, label: "top-down")
        for f in rig.found { XCTAssertGreaterThan(Geometry2.signedArea(f.outline), 0, "outline counter-clockwise") }
        // The smallest thing reported is about 1.5 cm across; a 1 cm one is not.
        rig.scene.things = [Placed(item: .disc(colour: red, radius: 0.005), centre: SIMD2(0, 0.3)),
                            Placed(item: .disc(colour: red, radius: 0.0085), centre: SIMD2(0.1, 0.3))]
        rig.step(3)
        XCTAssertEqual(rig.found.count, 1)
        XCTAssertEqual(rig.found.first?.centre.x ?? 0, 0.1, accuracy: 0.003)
    }

    func testThingsAreFoundThroughTheCamera() throws {
        let cam = TestCamera()
        let rect = try XCTUnwrap(DeskRectifier(homography: cam.imageToDesk, lo: Painter.lo, hi: Painter.hi))
        var s = ObjectFinder.Settings(); s.learnTime = 0.2
        let finder = ObjectFinder(settings: s)
        var rng = SplitMix(5)
        let empties = (0..<2).map { _ in cam.picture(Scene(), rng: &rng) }
        for n in 0..<8 { _ = finder.update(desk: rect.rectify(empties[n % 2])!, hands: [], time: Double(n) / 30) }
        let full = cam.picture(Scene(things: fourThings), rng: &rng)
        var found: [Found] = []
        for n in 8..<11 { found = finder.update(desk: rect.rectify(full)!, hands: [], time: Double(n) / 30) }
        checkFound(found, fourThings, label: "through the camera")
    }

    func testAnEmptyDeskStaysEmptyForFiveSeconds() {
        let rig = Rig()
        rig.noise = 0.015
        rig.learn()
        var most = 0, tracked = 0
        rig.run(5) { o in most = max(most, rig.found.count); tracked = max(tracked, o.count) }
        report("empty desk, 5 s, noise σ=0.015: most blobs in a frame \(most), most things \(tracked)")
        XCTAssertEqual(most, 0)
        XCTAssertEqual(tracked, 0)
    }

    func testAChangeOfLightCreatesNothing() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .card(colour: blue, size: SIMD2(0.08, 0.05)), centre: SIMD2(0, 0.3))]
        rig.run(1)
        let id = rig.objects.first?.id
        XCTAssertEqual(rig.objects.count, 1)
        var most = 0
        // Sudden steps of ±20 %, then a slow fall with a gradient across the desk (a lamp at the side).
        for g in [1.2, 0.8, 1.0] { rig.scene.gain = g; rig.run(1) { _ in most = max(most, rig.found.count) } }
        for n in 0..<60 { rig.scene.gain = 1 - 0.2 * Double(n) / 60; rig.scene.slope = SIMD2(0.4 * Double(n) / 60, 0.3 * Double(n) / 60); rig.step(); most = max(most, rig.found.count) }
        rig.run(1) { _ in most = max(most, rig.found.count) }
        report("light ±20 % and a gradient: most blobs in a frame \(most) (one card on the desk)")
        XCTAssertEqual(most, 1)
        XCTAssertEqual(rig.objects.map(\.id), [id].compactMap { $0 })
    }

    // MARK: Hands

    func testAHandPassingCreatesNothingAndCoversWhatItPassesOver() {
        let rig = Rig()
        rig.learn()
        let card = Placed(item: .card(colour: red, size: SIMD2(0.07, 0.05)), centre: SIMD2(0.0, 0.33))
        rig.scene.things = [card]
        rig.run(1)
        XCTAssertEqual(rig.objects.count, 1)
        let id = rig.objects[0].id
        var ids = Set<Int>(), wasCovered = false, extra = 0
        // The hand, its arm and its shadow sweep across the desk and over the card, and back.
        for n in 0...120 {
            let t = Double(n) / 120
            let x = -0.35 + 0.7 * (t < 0.5 ? 2 * t : 2 - 2 * t)
            rig.scene.hands = [Hand(wrist: SIMD2(x, 0.20), angle: .pi / 2 - 0.2)]
            let o = rig.step()
            ids.formUnion(o.map(\.id))
            extra = max(extra, o.count - 1)
            if let c = o.first(where: { $0.id == id }) {
                if c.isCovered { wasCovered = true; XCTAssertEqual(c.centre.x, card.centre.x, accuracy: 0.003) }
            } else { XCTFail("the card went missing at frame \(n)") }
        }
        rig.scene.hands = []
        rig.run(0.5)
        report("hand sweep: ids seen \(ids.sorted()), most extra things \(extra), covered on the way: \(wasCovered)")
        XCTAssertTrue(wasCovered)
        XCTAssertEqual(ids, [id])
        XCTAssertEqual(rig.objects.map(\.id), [id])
        XCTAssertEqual(rig.objects[0].centre.y, card.centre.y, accuracy: 0.003)
        XCTAssertFalse(rig.objects[0].isCovered)
    }

    // MARK: Following

    func testAThingSlidKeepsItsIdAndItsCentreFollows() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .disc(colour: blue, radius: 0.02), centre: SIMD2(-0.1, 0.3))]
        rig.run(1)
        let id = rig.objects.first?.id
        // Slid 10 cm in 1.5 s.
        for n in 1...45 { rig.scene.things[0].centre.x = -0.1 + 0.1 * Double(n) / 45; rig.step() }
        rig.run(0.3)
        XCTAssertEqual(rig.objects.map(\.id), [id].compactMap { $0 })
        XCTAssertEqual(rig.objects.first?.centre.x ?? 0, 0.0, accuracy: 0.003)
        // Moved 10 cm under a hand: it comes back under the same number at its new place.
        rig.scene.hands = [Hand(wrist: SIMD2(0.0, 0.17))]
        rig.run(0.5)
        XCTAssertTrue(rig.objects.first?.isCovered ?? false)
        rig.scene.things[0].centre = SIMD2(0.08, 0.36)
        rig.scene.hands = [Hand(wrist: SIMD2(0.07, 0.22))]
        rig.run(0.5)
        rig.scene.hands = []
        rig.run(0.5)
        report("slid: ids \(rig.objects.map(\.id)), centre \(rig.objects.first.map { "(\($0.centre.x), \($0.centre.y))" } ?? "-")")
        XCTAssertEqual(rig.objects.map(\.id), [id].compactMap { $0 })
        XCTAssertLessThan(simd_length((rig.objects.first?.centre ?? .zero) - SIMD2(0.08, 0.36)), 0.003)
    }

    func testAThingTakenAwayIsRemovedAfterTheSetTime() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .card(colour: green, size: SIMD2(0.06, 0.06)), centre: SIMD2(0.05, 0.3))]
        rig.run(1)
        XCTAssertEqual(rig.objects.count, 1)
        rig.scene.things = []
        let t0 = rig.time
        var goneAt: Double?
        rig.run(2) { o in if o.isEmpty && goneAt == nil { goneAt = rig.time - t0 } }
        report(String(format: "taken away: removed after %.2f s (removalDelay %.1f s)", goneAt ?? -1, rig.tracker.settings.removalDelay))
        XCTAssertNotNil(goneAt)
        XCTAssertGreaterThanOrEqual(goneAt ?? 0, rig.tracker.settings.removalDelay - 0.04)
        XCTAssertLessThan(goneAt ?? 9, rig.tracker.settings.removalDelay + 0.2)
    }

    func testAThingThatWasThereWhileLearningLeavesNoGhost() {
        let rig = Rig()
        rig.scene.things = [Placed(item: .card(colour: blue, size: SIMD2(0.06, 0.04)), centre: SIMD2(0.1, 0.3))]
        rig.learn()
        rig.scene.things = []
        var most = 0
        rig.run(2) { o in most = max(most, o.count) }
        XCTAssertEqual(most, 0)
        XCTAssertEqual(rig.found.count, 0)
    }

    // MARK: Knowing things again

    private func appearanceOf(_ p: Placed) throws -> Appearance {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [p]
        rig.run(1)
        return try XCTUnwrap(rig.tracker.appearance(of: try XCTUnwrap(rig.objects.first).id))
    }

    func testAlikeThingsAreNotNamedAndDifferentOnesAreAfterASwap() throws {
        let cardA = Placed(item: .card(colour: blue, size: SIMD2(0.08, 0.05)), centre: SIMD2(-0.1, 0.3), angle: 0.1)
        let cardB = Placed(item: .card(colour: blue, size: SIMD2(0.08, 0.05)), centre: SIMD2(0.12, 0.35), angle: -0.3)
        let a1 = try appearanceOf(cardA), a2 = try appearanceOf(cardB)
        let c = a1.compare(with: a2)
        report(String(format: "alike cards: feature print distance %.3f (tolerance %.2f)", c.printDistance ?? -1, Appearance.Tolerances().print))
        let alike = [Thing(id: "left", name: "Blue card", appearance: a1.encoded()), Thing(id: "right", name: "Blue card too", appearance: a2.encoded())]
        let rig = Rig()
        rig.tracker.things = alike
        rig.learn()
        rig.scene.things = [cardA]
        rig.run(1)
        XCTAssertEqual(rig.objects.count, 1)
        XCTAssertNil(rig.objects.first?.identity, "two alike known things: nobody is named")

        let disc = Placed(item: .disc(colour: green, radius: 0.03), centre: SIMD2(0.12, 0.35))
        let redCard = Placed(item: .card(colour: red, size: SIMD2(0.08, 0.05)), centre: SIMD2(-0.1, 0.3), angle: 0.1)
        let ad = try appearanceOf(disc), ar = try appearanceOf(redCard)
        let x = ad.compare(with: ar)
        report(String(format: "disc vs red card: feature print distance %.3f, size %@, colour %@", x.printDistance ?? -1,
                      x.sizeMatches ? "alike" : "differs", x.colourMatches ? "alike" : "differs"))
        let known = [Thing(id: "dial", name: "Green disc", appearance: ad.encoded()), Thing(id: "button", name: "Red card", appearance: ar.encoded())]
        let rig2 = Rig()
        rig2.tracker.things = known
        rig2.learn()
        rig2.scene.things = [disc, redCard]
        rig2.run(1)
        func who(_ r: Rig, near p: SIMD2<Double>) -> (Int, String?)? {
            r.objects.min { simd_length($0.centre - p) < simd_length($1.centre - p) }.map { ($0.id, $0.identity) }
        }
        XCTAssertEqual(who(rig2, near: disc.centre)?.1, "dial")
        XCTAssertEqual(who(rig2, near: redCard.centre)?.1, "button")
        let discID = who(rig2, near: disc.centre)?.0
        // Swapped in place, from one frame to the next.
        rig2.scene.things = [Placed(item: disc.item, centre: redCard.centre), Placed(item: redCard.item, centre: disc.centre, angle: 0.4)]
        rig2.run(1.5)
        XCTAssertEqual(who(rig2, near: redCard.centre)?.1, "dial")
        XCTAssertEqual(who(rig2, near: disc.centre)?.1, "button")
        XCTAssertEqual(who(rig2, near: redCard.centre)?.0, discID, "the disc kept its number")
        // And a fresh tracker that sees them already swapped names them right.
        let rig3 = Rig()
        rig3.tracker.things = known
        rig3.learn()
        rig3.scene.things = rig2.scene.things
        rig3.run(1)
        XCTAssertEqual(who(rig3, near: redCard.centre)?.1, "dial")
        XCTAssertEqual(who(rig3, near: disc.centre)?.1, "button")
        // Two of the same known thing on the desk: neither is named.
        let rig4 = Rig()
        rig4.tracker.things = known
        rig4.learn()
        rig4.scene.things = [disc, Placed(item: disc.item, centre: SIMD2(-0.15, 0.25))]
        rig4.run(1)
        XCTAssertEqual(rig4.objects.count, 2)
        XCTAssertTrue(rig4.objects.allSatisfy { $0.identity == nil })
    }

    // MARK: Turning

    func testATexturedCapTurnedThroughMoreThanAFullTurn() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .cap(radius: 0.017), centre: SIMD2(0.02, 0.31), angle: 0.3)]
        rig.run(1)
        guard let a0 = rig.objects.first?.angle else { return XCTFail("a textured cap has an angle") }
        var worst = 0.0, sum2 = 0.0, n = 0.0
        var truth = 0.0
        // 15° steps, three frames each, to 420°, then back to -60°.
        let steps = Array(repeating: 15.0, count: 28) + Array(repeating: -15.0, count: 32)
        for s in steps {
            truth += s * .pi / 180
            rig.scene.things[0].angle = 0.3 + truth
            for _ in 0..<3 {
                rig.step()
                guard let a = rig.objects.first?.angle else { return XCTFail("angle lost") }
                let e = (a - a0) - truth
                worst = max(worst, abs(e)); sum2 += e * e; n += 1
            }
        }
        report(String(format: "textured cap (r 17 mm, 0.5 mm/px view), 15° steps through 420° and back: worst %.2f°, rms %.2f°",
                      worst * 180 / .pi, (sum2 / n).squareRoot() * 180 / .pi))
        XCTAssertLessThan(worst, 2 * .pi / 180)
    }

    func testAPlainDiscHasNoAngle() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .disc(colour: SIMD3(0.9, 0.9, 0.88), radius: 0.02), centre: SIMD2(0, 0.3))]
        rig.run(1)
        XCTAssertEqual(rig.objects.count, 1)
        XCTAssertNil(rig.objects.first?.angle)
        rig.scene.things[0].angle = 1
        rig.run(0.5)
        XCTAssertNil(rig.objects.first?.angle)
    }

    func testAnElongatedCardTurnsContinuouslyByItsAxis() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .card(colour: blue, size: SIMD2(0.09, 0.04)), centre: SIMD2(0, 0.3), angle: 0.2)]
        rig.run(1)
        guard let a0 = rig.objects.first?.angle else { return XCTFail("an elongated card has an angle") }
        XCTAssertEqual(a0, 0.2, accuracy: 0.02)
        var worst = 0.0, truth = 0.0
        for _ in 0..<40 {
            truth += 10 * .pi / 180
            rig.scene.things[0].angle = 0.2 + truth
            rig.step(2)
            worst = max(worst, abs((rig.objects.first?.angle ?? .nan) - a0 - truth))
        }
        report(String(format: "elongated card turned 400° in 10° steps: worst %.2f°", worst * 180 / .pi))
        XCTAssertLessThan(worst, 1.5 * .pi / 180)
    }

    func testRegistrationMethodsCompared() throws {
        // The same cap, turned in 7.3° steps (not a whole number of 2° polar bins); each method estimates the
        // step between consecutive views.
        let step = 7.3
        let view = SceneView()
        let centre = SIMD2(0.0, 0.3), r = 0.017, res = 0.0005
        var errPolar: [Double] = [], errHomog: [Double] = [], errTrans: [Double] = []
        var prev: (PolarSignature, CGImage)?
        for k in 0...12 {
            view.scene = Scene(things: [Placed(item: .cap(radius: r), centre: centre, angle: Double(k) * step * .pi / 180)])
            let crop = try XCTUnwrap(view.crop(lo: centre - r * 1.3, hi: centre + r * 1.3, metresPerPixel: res))
            let sig = RotationRegistration.signature(in: crop, centre: centre, radius: 0.85 * r)
            let img = try XCTUnwrap(crop.cgImage())
            if let (ps, pimg) = prev {
                if let e = RotationRegistration.rotation(from: ps, to: sig) { errPolar.append(abs(e.angle * 180 / .pi - step)) }
                // Vision homographic registration of the two crops.
                let req = VNHomographicImageRegistrationRequest(targetedCGImage: img)
                try VNImageRequestHandler(cgImage: pimg).perform([req])
                if let m = (req.results?.first as? VNImageHomographicAlignmentObservation)?.warpTransform {
                    let a = atan2(Double(m.columns.0.y), Double(m.columns.0.x)) * 180 / .pi
                    errHomog.append(abs(abs(a) - step))   // sign convention not assumed: best case for Vision
                } else { errHomog.append(.nan) }
                // Vision translational registration of the polar unwrappings (angle along x).
                func polarImage(_ s: PolarSignature) -> CGImage {
                    let w = s.angles, h = s.rings
                    var px = DeskImage(width: w, height: h, lo: .zero, metresPerPixel: 1)
                    for a in 0..<w { for q in 0..<h { let v = 0.5 + 2 * s.values[a * h + q]; px.red[q * w + a] = v; px.green[q * w + a] = v; px.blue[q * w + a] = v } }
                    return px.cgImage()!
                }
                let treq = VNTranslationalImageRegistrationRequest(targetedCGImage: polarImage(sig))
                try VNImageRequestHandler(cgImage: polarImage(ps)).perform([treq])
                if let t = (treq.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform {
                    let a = Double(t.tx) * 360 / Double(sig.angles)
                    errTrans.append(abs(abs(a) - step))   // likewise
                } else { errTrans.append(.nan) }
            }
            prev = (sig, img)
        }
        func stats(_ e: [Double]) -> String {
            let ok = e.filter { !$0.isNaN }
            guard !ok.isEmpty else { return "no result" }
            return String(format: "mean %.2f°, worst %.2f° (%d/%d answered)", ok.reduce(0, +) / Double(ok.count), ok.max()!, ok.count, e.count)
        }
        report("registration, 7.3° steps: polar NCC (vDSP) \(stats(errPolar)); Vision homographic \(stats(errHomog)); Vision translational on polar \(stats(errTrans))")
        XCTAssertLessThan(errPolar.max() ?? 99, 1.0)
    }

    func testCapTurnSeenThroughTheCamera() throws {
        // The cap's view taken from the 960×720 camera picture (about 0.8 mm per camera pixel there), not drawn at
        // 0.5 mm: what the angle is worth with a real camera's resolution and resampling (noise σ = 0.01).
        let cam = TestCamera()
        let rect = try XCTUnwrap(DeskRectifier(homography: cam.imageToDesk, lo: Painter.lo, hi: Painter.hi))
        let centre = SIMD2(0.05, 0.25), r = 0.017, res = 0.0005
        var rng = SplitMix(11)
        var key: PolarSignature?
        var worst = 0.0
        for k in 0...19 {
            let truth = Double(k) * 18.7
            _ = rect.rectify(cam.picture(Scene(things: [Placed(item: .cap(radius: r), centre: centre, angle: truth * .pi / 180)]), rng: &rng))
            let crop = try XCTUnwrap(rect.crop(lo: centre - r * 1.3, hi: centre + r * 1.3, metresPerPixel: res))
            let sig = RotationRegistration.signature(in: crop, centre: centre, radius: 0.85 * r)
            guard let ref = key else { key = sig; continue }
            let e = try XCTUnwrap(RotationRegistration.rotation(from: ref, to: sig))
            worst = max(worst, abs(remainder(e.angle * 180 / .pi - truth, 360)))
        }
        report(String(format: "cap through the camera, 19 turns of 18.7° to 355°, each against the first view: worst %.2f°", worst))
        XCTAssertLessThan(worst, 3)
    }

    // MARK: Text and colour

    func testTheNoteIsRead() {
        let rig = Rig()
        rig.learn()
        rig.scene.things = [Placed(item: .note(size: SIMD2(0.076, 0.076), lines: ["PLAY", "MUSICA"]), centre: SIMD2(0.0, 0.3), angle: 0.25)]
        rig.run(1)
        let text = rig.objects.first?.text
        report("note read as: \(text.map { "\"\($0.replacingOccurrences(of: "\n", with: " / "))\"" } ?? "nothing")")
        XCTAssertTrue(text?.uppercased().contains("PLAY") ?? false)
    }

    func testColourAtAPointIsTheLastClearView() throws {
        let rig = Rig()
        rig.learn()
        let card = Placed(item: .card(colour: SIMD3(0.20, 0.55, 0.80), size: SIMD2(0.06, 0.04)), centre: SIMD2(0.15, 0.40))
        rig.scene.things = [card]
        rig.run(0.5)
        let c = try XCTUnwrap(rig.finder.colour(at: card.centre))
        report(String(format: "colour at the card: (%.3f, %.3f, %.3f), painted (0.20, 0.55, 0.80)", c.x, c.y, c.z))
        XCTAssertLessThan(simd_length(c - SIMD3(0.20, 0.55, 0.80)), 0.03)
        // A hand over the card: the colour there is still the card's (as last seen), not the hand's.
        rig.scene.hands = [Hand(wrist: SIMD2(0.15, 0.32))]
        rig.run(0.3)
        let under = try XCTUnwrap(rig.finder.colour(at: card.centre))
        XCTAssertLessThan(simd_length(under - SIMD3(0.20, 0.55, 0.80)), 0.03)
        XCTAssertNil(rig.finder.colour(at: SIMD2(2, 2)))
    }

    // MARK: Time

    func testTimePerUpdate() throws {
        let rig = Rig(tracker: ObjectTracker.Settings())   // descriptions in the background, as in the app
        rig.learn()
        rig.scene.things = fourThings
        rig.scene.hands = [Hand(wrist: SIMD2(0.1, 0.15))]
        rig.run(1)
        rig.tracker.waitForDescriptions()
        var desks: [DeskImage] = []
        for _ in 0..<30 { desks.append(Painter.shared.desk(rig.scene, rng: &rig.rng)) }
        let hands = rig.scene.handOutlines
        var tf = 0.0, tt = 0.0
        for d in desks {
            let a = CFAbsoluteTimeGetCurrent()
            let f = rig.finder.update(desk: d, hands: hands, time: rig.time)
            let b = CFAbsoluteTimeGetCurrent()
            _ = rig.tracker.update(found: f, hands: hands, time: rig.time, view: rig.view)
            let c = CFAbsoluteTimeGetCurrent()
            tf += b - a; tt += c - b; rig.time += 1.0 / 30
        }
        let cam = TestCamera()
        let rect = try XCTUnwrap(DeskRectifier(homography: cam.imageToDesk, lo: Painter.lo, hi: Painter.hi))
        var rng = SplitMix(8)
        let pic = cam.picture(rig.scene, rng: &rng)
        let a = CFAbsoluteTimeGetCurrent()
        for _ in 0..<10 { _ = rect.rectify(pic) }
        let tr = (CFAbsoluteTimeGetCurrent() - a) / 10
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        report(String(format: "time (%@ build), 300×200 desk at 2 mm, 4 things + a hand: finder %.2f ms, tracker %.2f ms (one textured cap turning), rectify from 960×720 %.2f ms",
                      build, tf / 30 * 1000, tt / 30 * 1000, tr * 1000))
    }
}

/// The signed area of an outline (positive: counter-clockwise).
enum Geometry2 {
    static func signedArea(_ p: [SIMD2<Double>]) -> Double {
        var s = 0.0
        for i in p.indices { let a = p[i], b = p[(i + 1) % p.count]; s += a.x * b.y - b.x * a.y }
        return s / 2
    }
}
