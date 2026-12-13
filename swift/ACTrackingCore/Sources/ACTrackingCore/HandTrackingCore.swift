import Foundation

/// Mirrors `DetectorPolicy`: when the palm detector is allowed to run.
///
/// `fillInterval`: frames between detector runs while 0 < tracked < maxHands (looking for an
/// additional hand). 1 = every frame = MediaPipe behaviour.
/// `searchInterval`: frames between detector runs while nothing is tracked (looking for the first
/// hand). 1 = every frame = MediaPipe behaviour.
public struct DetectorPolicy: Equatable, Sendable {
    public let fillInterval: Int
    public let searchInterval: Int

    /// Python raises ValueError for intervals < 1; this initialiser returns nil instead.
    public init?(fillInterval: Int = 1, searchInterval: Int = 1) {
        guard fillInterval >= 1, searchInterval >= 1 else { return nil }
        self.fillInterval = fillInterval
        self.searchInterval = searchInterval
    }

    /// MediaPipe VIDEO-mode behaviour (both intervals 1).
    public static let mediaPipe = DetectorPolicy()!
}

/// What the caller must do for the frame just begun.
public struct FramePlan: Equatable, Sendable {
    /// Mirrors `_detector_due`: a palm-detector inference is due on this frame.
    public var detectorDue: Bool
    /// ROIs carried over from the previous frame's landmarks (they need landmark inference whatever
    /// the detector does).
    public var trackedCount: Int
}

/// Summary of a finished frame (mirrors the `stats` of `MPHandPipeline.process`).
public struct FrameSummary: Equatable, Sendable {
    public var ranDetector: Bool
    /// `n_landmark_passes`: ROIs that went through the landmark model.
    public var landmarkPasses: Int
    /// Hands decoded with presence > 0.5, before de-duplication.
    public var decodedCount: Int
    /// Hands reported after de-duplication (= next frame's tracked ROI count).
    public var handCount: Int
}

/// The per-frame state machine of `MPHandPipeline.process` / `_detector_due` / `DetectorPolicy`,
/// without any inference or images. It owns the tracking state (tracked ROIs, frames since the last
/// detector run) and tells the caller which ROIs need a landmark inference and whether a detector
/// inference is due; the caller runs the models and hands the raw outputs back.
///
/// Synchronous sequence (reproduces `process()` exactly):
///
///     let plan = core.beginFrame()
///     if plan.detectorDue {
///         // crop with core.detectorCropTransform, run the detector on THIS frame
///         core.submitDetectorOutput(rawBoxes: boxes, rawScores: scores)
///     }
///     for i in 0..<core.roiCount {
///         // crop with core.landmarkCropTransform(at: i), run the landmark model
///         core.submitLandmarks(roiIndex: i, landmarks: lm, presence: p, handedness: s, world: w)
///     }
///     let summary = core.endFrame()   // hands: core.handCount / core.hand(at:)
///
/// Asynchronous detector (later): when `plan.detectorDue` and no detector is in flight, call
/// `markDetectorRun()` and dispatch the detector with this frame's image; decode on the detector
/// thread with its own `DetectionDecoder`; when the ROIs arrive, pass a copy to `mergeDetectorROIs(_:)`
/// between a later `beginFrame()` and its first `submitLandmarks`. `submitDetectorOutput` is exactly
/// `markDetectorRun()` + decode + `mergeDetectorROIs` on the same frame.
///
/// Not thread-safe; confine an instance to one thread. A final class so the preallocated storage is
/// never copied.
public final class HandTrackingCore {
    public let maxHands: Int
    public let policy: DetectorPolicy
    public private(set) var imageWidth: Int
    public private(set) var imageHeight: Int
    /// Decoder used by `submitDetectorOutput` (its per-stage results are inspectable).
    public let detectionDecoder: DetectionDecoder

    private enum Phase { case idle, collecting }
    private enum Slot: UInt8 { case pending, noHand, hand }

    private static let neverDetected = 1_000_000_000  // Python: 10**9
    private var framesSinceDetect = HandTrackingCore.neverDetected
    private var tracked: [ROI]
    private var rois: [ROI]
    private var slots: [Slot]
    private var slotHands: [TrackedHand]
    private var hands: [TrackedHand]
    private var phase = Phase.idle
    private var ranDetector = false

    private static let emptyHand = TrackedHand(
        presence: 0, handednessRaw: 0, isRight: false, handednessScore: 0,
        landmarks: SIMD64(repeating: 0), worldLandmarks: SIMD64(repeating: 0),
        roi: ROI(cx: 0, cy: 0, width: 0, height: 0, rotation: 0))

    public init(imageWidth: Int, imageHeight: Int, maxHands: Int = 2, policy: DetectorPolicy = .mediaPipe) {
        precondition(maxHands >= 1 && imageWidth > 0 && imageHeight > 0)
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.maxHands = maxHands
        self.policy = policy
        detectionDecoder = DetectionDecoder()
        tracked = []
        tracked.reserveCapacity(maxHands)
        rois = []
        rois.reserveCapacity(maxHands)
        slots = Array(repeating: .pending, count: maxHands)
        slotHands = Array(repeating: Self.emptyHand, count: maxHands)
        hands = []
        hands.reserveCapacity(maxHands)
    }

    /// Mirrors `MPHandPipeline.reset`.
    public func reset() {
        tracked.removeAll(keepingCapacity: true)
        rois.removeAll(keepingCapacity: true)
        hands.removeAll(keepingCapacity: true)
        framesSinceDetect = Self.neverDetected
        phase = .idle
    }

    /// Change the input size between frames (Python reads it from every image; tracked ROIs are
    /// normalised, so they carry over).
    public func setImageSize(width: Int, height: Int) {
        precondition(phase == .idle && width > 0 && height > 0)
        imageWidth = width
        imageHeight = height
    }

    // MARK: scheduling

    /// Mirrors `MPHandPipeline._detector_due`.
    public func detectorDue(trackedCount: Int) -> Bool {
        if trackedCount >= maxHands { return false }
        let interval = trackedCount == 0 ? policy.searchInterval : policy.fillInterval
        return framesSinceDetect >= interval
    }

    /// Frames since the detector last ran (`_frames_since_detect`).
    public var framesSinceDetectorRun: Int { framesSinceDetect }

    // MARK: frame

    /// Start of `process()`: this frame's ROIs are the tracked ROIs; advances the detector clock and
    /// says whether a detector inference is due.
    public func beginFrame() -> FramePlan {
        precondition(phase == .idle, "endFrame() was not called for the previous frame")
        rois.removeAll(keepingCapacity: true)
        rois.append(contentsOf: tracked)
        framesSinceDetect += 1
        ranDetector = false
        phase = .collecting
        for i in 0..<maxHands { slots[i] = .pending }
        return FramePlan(detectorDue: detectorDue(trackedCount: rois.count), trackedCount: rois.count)
    }

    /// The detector has been launched for the current frame (Python: `_frames_since_detect = 0`).
    public func markDetectorRun() {
        precondition(phase == .collecting)
        framesSinceDetect = 0
        ranDetector = true
    }

    /// Mirrors the merge in `process()`: each detector ROI is appended unless its IoU with an ROI
    /// already in the list (tracked or appended before it) exceeds 0.5; the list is cut to maxHands.
    /// Call before the first `submitLandmarks` of the frame.
    public func mergeDetectorROIs(_ detected: [ROI]) {
        precondition(phase == .collecting && slots.allSatisfy { $0 == .pending })
        for r in detected {
            // Once the list is full every later candidate would be cut by rects[:num_hands] anyway.
            if rois.count >= maxHands { break }
            var keep = true
            for tr in rois where !(rectIoU(r, tr) <= MPConstants.roiMergeIoU) {
                keep = false
                break
            }
            if keep { rois.append(r) }
        }
    }

    /// Synchronous detector path: `markDetectorRun()`, decode the raw outputs with
    /// `detectionDecoder`, `mergeDetectorROIs`. Mirrors the `if self._detector_due(...)` block of `process()`.
    public func submitDetectorOutput(rawBoxes: UnsafeBufferPointer<Float>, rawScores: UnsafeBufferPointer<Float>) {
        markDetectorRun()
        detectionDecoder.decode(rawBoxes: rawBoxes, rawScores: rawScores, imageWidth: imageWidth, imageHeight: imageHeight)
        mergeDetectorROIs(detectionDecoder.rois)
    }

    /// The detector input crop for the current image size (192x192, border constant 0).
    public var detectorCropTransform: AffineTransform2x3 {
        ACTrackingCore.detectorCropTransform(imageWidth: imageWidth, imageHeight: imageHeight)
    }

    /// ROIs needing a landmark inference this frame (tracked first, then merged detector ROIs).
    public var roiCount: Int { rois.count }

    public func roi(at i: Int) -> ROI { rois[i] }

    /// The 224x224 landmark-model crop of ROI `i` (border replicate).
    public func landmarkCropTransform(at i: Int) -> AffineTransform2x3 {
        ACTrackingCore.landmarkCropTransform(rois[i], imageWidth: imageWidth, imageHeight: imageHeight)
    }

    /// Raw landmark-model outputs for ROI `roiIndex` (widened to Float). Mirrors `_decode`.
    public func submitLandmarks(roiIndex: Int, landmarks: UnsafeBufferPointer<Float>, presence: Float,
                                handedness: Float, world: UnsafeBufferPointer<Float>) {
        precondition(phase == .collecting && roiIndex < rois.count && slots[roiIndex] == .pending)
        if let h = decodeLandmarks(roi: rois[roiIndex], landmarks: landmarks, presence: presence,
                                   handedness: handedness, world: world) {
            slotHands[roiIndex] = h
            slots[roiIndex] = .hand
        } else {
            slots[roiIndex] = .noHand
        }
    }

    /// End of `process()`: collects decoded hands in ROI order, de-duplicates them, and turns their
    /// landmarks into the next frame's tracked ROIs (`rect_from_landmarks`).
    @discardableResult
    public func endFrame() -> FrameSummary {
        precondition(phase == .collecting)
        hands.removeAll(keepingCapacity: true)
        for i in 0..<rois.count {
            precondition(slots[i] != .pending, "submitLandmarks missing for an ROI")
            if slots[i] == .hand { hands.append(slotHands[i]) }
        }
        let decodedCount = hands.count
        deduplicateHands(&hands, imageWidth: imageWidth, imageHeight: imageHeight)
        tracked.removeAll(keepingCapacity: true)
        for h in hands {
            tracked.append(rectFromLandmarks(h.landmarks, imageWidth: imageWidth, imageHeight: imageHeight))
        }
        phase = .idle
        return FrameSummary(ranDetector: ranDetector, landmarkPasses: rois.count, decodedCount: decodedCount,
                            handCount: hands.count)
    }

    /// A model call failed part-way through a frame: discard everything collected for it. The frame ends
    /// with no hands, nothing is carried into the next frame and the detector is due again: the tracker
    /// starts over instead of continuing from the state of a frame it could not finish. Safe to call
    /// when no frame is open.
    public func abortFrame() {
        guard phase == .collecting else { return }
        rois.removeAll(keepingCapacity: true)
        hands.removeAll(keepingCapacity: true)
        tracked.removeAll(keepingCapacity: true)
        framesSinceDetect = HandTrackingCore.neverDetected
        ranDetector = false
        phase = .idle
    }

    // MARK: results

    /// Hands of the last finished frame.
    public var handCount: Int { hands.count }
    public func hand(at i: Int) -> TrackedHand { hands[i] }

    /// ROIs that the next frame will track (`_tracked_rects`).
    public var trackedROICount: Int { tracked.count }
    public func trackedROI(at i: Int) -> ROI { tracked[i] }
}
