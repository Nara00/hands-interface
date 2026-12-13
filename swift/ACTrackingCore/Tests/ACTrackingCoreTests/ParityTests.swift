import ACTrackingCore
import XCTest

/// Stage-by-stage agreement with the Python reference (fixtures from export_swift_fixtures.py).
/// Each stage is fed the PYTHON output of the previous stage, so a difference is attributable.
final class ParityTests: XCTestCase {
    let fx = Fixtures.shared

    func testAnchorsAreBitIdentical() {
        let ref = fx.floats(fx.index["anchors"])
        let ours = generateAnchors()
        XCTAssertEqual(ours.count, 2016)
        let st = Stage("anchors")
        for (i, a) in ours.enumerated() {
            for c in 0..<4 { st.add(a[c], ref[4 * i + c]) }
        }
        st.check(0)
    }

    func testDetectorStages() {
        let anchors = generateAnchors()
        let decode = Stage("detector decode_detections"), nms = Stage("detector weighted_nms")
        let proj = Stage("detector project_detection"), rect = Stage("detector rect (_detect_rects)")
        let chained = Stage("detector chained DetectionDecoder -> ROIs")
        let affine = Stage("detector crop affine", unit: "px")
        var frames = 0
        for d in fx.details where int(d["ran_detector"]) == 1 {
            frames += 1
            let w = int(d["width"]), h = int(d["height"])
            let boxes = fx.floats(d["det_raw_boxes"]), scores = fx.floats(d["det_raw_scores"])
            XCTAssertEqual(boxes.count, 2016 * 18)
            XCTAssertEqual(scores.count, 2016)

            var decoded: [Detection] = []
            boxes.withUnsafeBufferPointer { b in
                scores.withUnsafeBufferPointer { s in decodeDetections(rawBoxes: b, rawScores: s, anchors: anchors, into: &decoded) }
            }
            let refDecoded = detectionsFrom(fx.floats(d["decoded_dets"]))
            XCTAssertEqual(decoded.count, int(d["decoded_count"]))
            XCTAssertEqual(decoded.count, refDecoded.count)
            for (a, b) in zip(decoded, refDecoded) { decode.add(a, b) }

            let refNMS = detectionsFrom(fx.floats(d["nms_dets"]))
            let ourNMS = weightedNMS(refDecoded)
            XCTAssertEqual(ourNMS.count, int(d["nms_count"]))
            XCTAssertEqual(ourNMS.count, refNMS.count)
            for (a, b) in zip(ourNMS, refNMS) { nms.add(a, b) }

            let projection = LetterboxProjection(imageWidth: w, imageHeight: h)
            let refProj = detectionsFrom(fx.floats(d["projected_dets"]))
            for (a, b) in zip(refNMS, refProj) { proj.add(projectDetection(a, projection), b) }

            let refRects = rois(d["det_rects"])
            XCTAssertEqual(refRects.count, refProj.count)
            for (p, r) in zip(refProj, refRects) { rect.add(rectFromDetection(p, imageWidth: w, imageHeight: h), r) }

            let decoder = DetectionDecoder()
            let ours = boxes.withUnsafeBufferPointer { b in
                scores.withUnsafeBufferPointer { s in decoder.decode(rawBoxes: b, rawScores: s, imageWidth: w, imageHeight: h) }
            }
            XCTAssertEqual(ours.count, refRects.count)
            for (a, b) in zip(ours, refRects) { chained.add(a, b) }

            let ref = (d["det_crop_affine"] as! [NSNumber]).map(\.doubleValue)
            affine.add(detectorCropTransform(imageWidth: w, imageHeight: h), ref, size: 192)
        }
        XCTAssertGreaterThanOrEqual(frames, 5)
        for s in [decode, nms, proj, rect, chained] { s.check(Double(Tol.normalised)) }
        affine.check(Tol.pixels)
    }

    func testLandmarkStages() {
        let affine = Stage("landmark crop affine", unit: "px")
        let lmNorm = Stage("_decode landmarks x,y"), lmPx = Stage("_decode landmarks x,y", unit: "px")
        let z = Stage("_decode landmarks z"), world = Stage("_decode world landmarks", unit: "m")
        let scores = Stage("_decode presence/handedness")
        let next = Stage("rect_from_landmarks (next ROIs)")
        var nROIs = 0, nHands = 0
        for d in fx.details {
            let w = int(d["width"]), h = int(d["height"])
            let rs = rois(d["rois"])
            let affines = (d["roi_affines"] as! [[NSNumber]]).map { $0.map(\.doubleValue) }
            let raws = (d["lm_raw"] as! [Any]).map { fx.floats($0) }
            let decoded = d["decoded"] as! [[String: Any]]
            XCTAssertEqual(rs.count, raws.count)
            XCTAssertEqual(rs.count, decoded.count)
            for (i, roi) in rs.enumerated() {
                nROIs += 1
                affine.add(landmarkCropTransform(roi, imageWidth: w, imageHeight: h), affines[i], size: 224)
                let raw = raws[i]
                XCTAssertEqual(raw.count, 128)
                let hand = raw.withUnsafeBufferPointer { p in
                    decodeLandmarks(roi: roi, landmarks: UnsafeBufferPointer(rebasing: p[0..<63]), presence: p[63],
                                    handedness: p[64], world: UnsafeBufferPointer(rebasing: p[65..<128]))
                }
                let ref = decoded[i]
                XCTAssertEqual(hand != nil, int(ref["valid"]) == 1)
                guard let hand, int(ref["valid"]) == 1 else { continue }
                XCTAssertEqual(hand.isRight, int(ref["handedness_right"]) == 1)
                XCTAssertEqual(hand.handednessRaw, raw[64])
                scores.add(hand.presence, flt(ref["presence"]))
                scores.add(hand.handednessScore, flt(ref["handedness_score"]))
                let lm = fx.floats(ref["landmarks"]), wl = fx.floats(ref["world"])
                for j in 0..<21 {
                    lmNorm.add(hand.landmarks[3 * j], lm[3 * j]); lmNorm.add(hand.landmarks[3 * j + 1], lm[3 * j + 1])
                    lmPx.add(Double(hand.landmarks[3 * j]) * Double(w), Double(lm[3 * j]) * Double(w))
                    lmPx.add(Double(hand.landmarks[3 * j + 1]) * Double(h), Double(lm[3 * j + 1]) * Double(h))
                    z.add(hand.landmarks[3 * j + 2], lm[3 * j + 2])
                    for c in 0..<3 { world.add(hand.worldLandmarks[3 * j + c], wl[3 * j + c]) }
                }
            }
            // Hands after de-duplication -> next ROIs.
            let hands = d["hands"] as! [[String: Any]]
            let nextRef = rois(d["next_rois"])
            XCTAssertEqual(hands.count, nextRef.count)
            for (hd, r) in zip(hands, nextRef) {
                nHands += 1
                next.add(rectFromLandmarks(simd64(fx.floats(hd["landmarks"])), imageWidth: w, imageHeight: h), r)
            }
        }
        XCTAssertGreaterThan(nROIs, 8)
        XCTAssertGreaterThan(nHands, 6)
        affine.check(Tol.pixels)
        lmPx.check(Tol.pixels)
        for s in [lmNorm, z, world, scores, next] { s.check(Double(Tol.normalised)) }
    }

    func testDeduplicationSynthetic() {
        let cases = fx.index["dedup_synthetic"] as! [[String: Any]]
        XCTAssertGreaterThanOrEqual(cases.count, 3)
        for c in cases {
            let sets = (c["landmarks"] as! [Any]).map { simd64(fx.floats($0)) }
            let kept = deduplicateLandmarkSets(sets, imageWidth: int(c["width"]), imageHeight: int(c["height"]))
            XCTAssertEqual(kept, ints(c["kept"]))
        }
        print("PARITY | deduplicate_hands synthetic | cases \(cases.count) | kept indices identical")
    }

    /// The whole state machine over each continuous run: detector decisions, ROI lists, decoded and
    /// de-duplicated hand counts and next-frame ROIs, frame by frame, from Python's raw model outputs.
    func testStateMachineReplay() {
        for run in fx.runs {
            let video = run["video"] as! String
            let w = int(run["width"]), h = int(run["height"]), n = int(run["n_frames"])
            let ranDetector = ints(run["ran_detector"]), nTracked = ints(run["n_tracked_before"])
            let nROIs = ints(run["n_rois"]), nDecoded = ints(run["n_decoded"]), nHands = ints(run["n_hands"])
            let rowCounts = ints(run["det_rows_count"]), rowIndex = ints(run["det_rows_index"])
            let refROIs = fx.floats(run["rois"]), refNext = fx.floats(run["next_rois"])
            let lmRaw = fx.floats(run["lm_raw"]), detRows = fx.floats(run["det_rows"])
            XCTAssertGreaterThanOrEqual(n, 300)

            let core = HandTrackingCore(imageWidth: w, imageHeight: h)
            let roiStage = Stage("replay \(video): ROIs"), nextStage = Stage("replay \(video): next ROIs")
            let roiPx = Stage("replay \(video): ROI centre/size", unit: "px")
            var boxes = [Float](repeating: 0, count: 2016 * 18), scores = [Float](repeating: -100, count: 2016)
            var roiCursor = 0, nextCursor = 0, rowCursor = 0
            var mismatches = 0
            var detectorRuns = 0
            for f in 0..<n {
                let plan = core.beginFrame()
                if plan.detectorDue != (ranDetector[f] == 1) || plan.trackedCount != nTracked[f] { mismatches += 1 }
                if plan.detectorDue {
                    detectorRuns += 1
                    for i in 0..<boxes.count { boxes[i] = 0 }
                    for i in 0..<scores.count { scores[i] = -100 }
                    for r in 0..<rowCounts[f] {
                        let a = rowIndex[rowCursor + r], o = (rowCursor + r) * 19
                        for c in 0..<18 { boxes[a * 18 + c] = detRows[o + c] }
                        scores[a] = detRows[o + 18]
                    }
                    rowCursor += rowCounts[f]
                    boxes.withUnsafeBufferPointer { b in
                        scores.withUnsafeBufferPointer { s in core.submitDetectorOutput(rawBoxes: b, rawScores: s) }
                    }
                }
                if core.roiCount != nROIs[f] {
                    XCTFail("\(video) frame \(f): \(core.roiCount) ROIs, Python \(nROIs[f])")
                    return
                }
                for i in 0..<core.roiCount {
                    let r = core.roi(at: i), ref = roiFrom(Array(refROIs[(roiCursor + i) * 5..<(roiCursor + i) * 5 + 5]))
                    roiStage.add(r, ref)
                    roiPx.add(Double(r.cx) * Double(w), Double(ref.cx) * Double(w))
                    roiPx.add(Double(r.cy) * Double(h), Double(ref.cy) * Double(h))
                    roiPx.add(Double(r.width) * Double(w), Double(ref.width) * Double(w))
                    roiPx.add(Double(r.height) * Double(h), Double(ref.height) * Double(h))
                    lmRaw.withUnsafeBufferPointer { p in
                        let o = (roiCursor + i) * 128
                        core.submitLandmarks(roiIndex: i, landmarks: UnsafeBufferPointer(rebasing: p[o..<o + 63]),
                                             presence: p[o + 63], handedness: p[o + 64],
                                             world: UnsafeBufferPointer(rebasing: p[o + 65..<o + 128]))
                    }
                }
                roiCursor += core.roiCount
                let s = core.endFrame()
                if s.ranDetector != (ranDetector[f] == 1) || s.decodedCount != nDecoded[f] || s.handCount != nHands[f] {
                    mismatches += 1
                }
                XCTAssertEqual(core.trackedROICount, nHands[f])
                for i in 0..<min(core.trackedROICount, nHands[f]) {
                    nextStage.add(core.trackedROI(at: i), roiFrom(Array(refNext[(nextCursor + i) * 5..<(nextCursor + i) * 5 + 5])))
                }
                nextCursor += nHands[f]
            }
            XCTAssertEqual(mismatches, 0, "\(video): integer decisions differ")
            XCTAssertEqual(roiCursor * 5, refROIs.count)
            XCTAssertEqual(nextCursor * 5, refNext.count)
            print("PARITY | replay \(video): frames \(n), detector runs \(detectorRuns), landmark passes \(roiCursor) | integer decision mismatches \(mismatches)")
            roiStage.check(Double(Tol.normalised))
            nextStage.check(Double(Tol.normalised))
            roiPx.check(Tol.pixels)
        }
    }
}
