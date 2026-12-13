import ACTrackingCore
import XCTest

/// Ports of perception/tests/test_mp_pipeline_parity.py (the tests that do not need models).
final class PortedUnitTests: XCTestCase {
    /// test_detector_policy_limits_detector_runs
    func testDetectorPolicyLimitsDetectorRuns() {
        let boxes = [Float](repeating: 0, count: 2016 * 18)
        let scores = [Float](repeating: -50, count: 2016)  // nothing found

        func detectorCalls(_ policy: DetectorPolicy) -> Int {
            let core = HandTrackingCore(imageWidth: 160, imageHeight: 120, maxHands: 2, policy: policy)
            var calls = 0
            for _ in 0..<20 {
                if core.beginFrame().detectorDue {
                    calls += 1
                    boxes.withUnsafeBufferPointer { b in
                        scores.withUnsafeBufferPointer { s in core.submitDetectorOutput(rawBoxes: b, rawScores: s) }
                    }
                }
                XCTAssertEqual(core.roiCount, 0, "landmark model must not run when nothing is detected")
                core.endFrame()
            }
            return calls
        }
        XCTAssertEqual(detectorCalls(DetectorPolicy(searchInterval: 5)!), 4)  // frames 0, 5, 10, 15
        XCTAssertEqual(detectorCalls(.mediaPipe), 20)  // MediaPipe default: every frame
    }

    func testDetectorPolicyRejectsIntervalsBelowOne() {
        XCTAssertNil(DetectorPolicy(fillInterval: 0))
        XCTAssertNil(DetectorPolicy(searchInterval: 0))
    }

    /// test_weighted_nms_terminates_on_a_degenerate_box_and_keeps_the_valid_one
    func testWeightedNMSTerminatesOnDegenerateBox() {
        var kp = SIMD16<Float>(repeating: 0)
        for k in 0..<14 { kp[k] = 0.5 }
        let degenerate = Detection(xmin: 0.2, ymin: 0.2, width: 0, height: 0, keypoints: kp, score: 0.99)
        let valid = Detection(xmin: 0.5, ymin: 0.5, width: 0.2, height: 0.2, keypoints: kp, score: 0.9)
        for order in [[valid, degenerate], [degenerate, valid]] {  // the degenerate box scores highest
            let out = weightedNMS(order)  // must return, not spin
            XCTAssertEqual(out.count, 1)
            XCTAssertEqual(out.first?.width ?? 0, 0.2, accuracy: 1e-6)
            XCTAssertEqual(out.first?.xmin ?? 0, 0.5, accuracy: 1e-6)
        }
        XCTAssertTrue(weightedNMS([degenerate]).isEmpty)
        var lower = valid
        lower.score = 0.8
        let out2 = weightedNMS([valid, lower])
        XCTAssertEqual(out2.count, 1)
        XCTAssertEqual(out2[0].width, 0.2, accuracy: 1e-6)
    }

    /// test_decode_drops_negative_and_non_finite_boxes
    func testDecodeDropsNegativeAndNonFiniteBoxes() {
        let anchors = generateAnchors()
        var boxes = [Float](repeating: 0, count: 2016 * 18)
        var scores = [Float](repeating: -50, count: 2016)
        for i in 0..<3 { scores[i] = 50 }
        boxes[0 * 18 + 2] = 40; boxes[0 * 18 + 3] = 40  // valid
        boxes[1 * 18 + 2] = -40; boxes[1 * 18 + 3] = 40  // negative width
        boxes[2 * 18 + 0] = .nan  // non-finite
        var dets: [Detection] = []
        boxes.withUnsafeBufferPointer { b in
            scores.withUnsafeBufferPointer { s in decodeDetections(rawBoxes: b, rawScores: s, anchors: anchors, into: &dets) }
        }
        XCTAssertEqual(dets.count, 1)
        XCTAssertGreaterThan(dets[0].width, 0)
        // zero width or height: dropped at decode even when it scores highest
        for i in 0..<2016 { scores[i] = -50 }
        scores[10] = 60; scores[11] = 50
        boxes[10 * 18 + 2] = 0; boxes[10 * 18 + 3] = 40
        boxes[11 * 18 + 2] = 40; boxes[11 * 18 + 3] = 40
        boxes.withUnsafeBufferPointer { b in
            scores.withUnsafeBufferPointer { s in decodeDetections(rawBoxes: b, rawScores: s, anchors: anchors, into: &dets) }
        }
        XCTAssertEqual(dets.count, 1)
        XCTAssertGreaterThan(dets[0].width, 0)
    }

    /// Score clipping: logits beyond +-100 are clipped, NaN scores are dropped.
    func testDecodeScoreClippingAndNaNScore() {
        let anchors = generateAnchors()
        var boxes = [Float](repeating: 0, count: 2016 * 18)
        var scores = [Float](repeating: -1e30, count: 2016)
        scores[0] = 1e30
        scores[1] = .nan
        boxes[2] = 10; boxes[3] = 10
        var dets: [Detection] = []
        boxes.withUnsafeBufferPointer { b in
            scores.withUnsafeBufferPointer { s in decodeDetections(rawBoxes: b, rawScores: s, anchors: anchors, into: &dets) }
        }
        XCTAssertEqual(dets.count, 1)
        XCTAssertEqual(dets[0].score, 1.0)
    }

    /// Asynchronous use: a detector result merged on a later frame goes through the same IoU rule.
    /// A model call can throw part-way through a frame. The frame must then be abandoned cleanly: before
    /// this existed, the next `beginFrame()` stopped the process on its precondition.
    func testAbortFrameLeavesTheTrackerReadyForTheNextFrame() {
        let core = HandTrackingCore(imageWidth: 1920, imageHeight: 1080)
        // the detector found two hands, the first landmark call returned, the second threw
        XCTAssertTrue(core.beginFrame().detectorDue)
        core.markDetectorRun()
        core.mergeDetectorROIs([ROI(cx: 400, cy: 500, width: 300, height: 300, rotation: 0),
                                ROI(cx: 1400, cy: 500, width: 300, height: 300, rotation: 0)])
        XCTAssertEqual(core.roiCount, 2)
        let zeros = [Float](repeating: 0, count: 63)
        zeros.withUnsafeBufferPointer { z in
            core.submitLandmarks(roiIndex: 0, landmarks: z, presence: 0, handedness: 0, world: z)
        }
        core.abortFrame()
        XCTAssertEqual(core.handCount, 0)
        XCTAssertEqual(core.trackedROICount, 0)
        // the next frame opens (it would trap otherwise), starts from nothing and asks for the detector
        let plan = core.beginFrame()
        XCTAssertTrue(plan.detectorDue)
        XCTAssertEqual(plan.trackedCount, 0)
        XCTAssertEqual(core.roiCount, 0)
        XCTAssertEqual(core.endFrame().handCount, 0)
        core.abortFrame()                                   // no frame open: a no-op
        _ = core.beginFrame(); core.endFrame()
    }

    func testAsyncMergeUsesTheSameRule() {
        let core = HandTrackingCore(imageWidth: 640, imageHeight: 480)
        XCTAssertTrue(core.beginFrame().detectorDue)
        core.markDetectorRun()
        XCTAssertEqual(core.framesSinceDetectorRun, 0)
        core.endFrame()
        let plan = core.beginFrame()
        XCTAssertTrue(plan.detectorDue)  // nothing tracked, search interval 1
        let a = ROI(cx: 0.3, cy: 0.5, width: 0.2, height: 0.2, rotation: 0)
        let b = ROI(cx: 0.31, cy: 0.5, width: 0.2, height: 0.2, rotation: 0)  // IoU > 0.5 with a
        let c = ROI(cx: 0.7, cy: 0.5, width: 0.2, height: 0.2, rotation: 0)
        let d = ROI(cx: 0.1, cy: 0.1, width: 0.1, height: 0.1, rotation: 0)
        core.mergeDetectorROIs([a, b, c, d])
        XCTAssertEqual(core.roiCount, 2)
        XCTAssertEqual(core.roi(at: 0), a)
        XCTAssertEqual(core.roi(at: 1), c)
    }
}
