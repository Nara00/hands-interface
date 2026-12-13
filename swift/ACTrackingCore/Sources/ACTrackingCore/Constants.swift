// Swift port of perception/src/aircontrol/trackers/mp_pipeline.py (the executable specification).
//
// Numerical convention: wherever the Python code computes in np.float32 (`F = np.float32`) this port
// uses `Float`, in the same order of operations; wherever Python goes through a Python float
// (math.atan2 / math.sin / math.cos / normalize_radians, the sigmoid in float64) this port uses
// `Double`. Python's built-in max/min are mirrored by `pyMax`/`pyMin` (first argument wins ties).

import Foundation

/// Constants from mediapipe/tasks/cc/vision/hand_detector/hand_detector_graph.cc and
/// hand_landmarker/hand_landmarks_detector_graph.cc (mirrors the module-level constants of mp_pipeline.py).
public enum MPConstants {
    public static let detectSize = 192
    public static let landmarkSize = 224
    public static let numKeypoints = 7
    public static let numAnchors = 2016
    /// Values per anchor row of the detector's raw box tensor: 4 box + 7 keypoints * 2.
    public static let boxValuesPerAnchor = 18
    public static let numLandmarks = 21
    public static let minDetectionConfidence: Float = 0.5
    public static let minHandPresenceConfidence: Float = 0.5
    public static let nmsThreshold: Float = 0.3
    public static let scoreClippingThresh: Float = 100.0
    public static let rectScale: Float = 2.6
    public static let rectShiftY: Float = -0.5
    /// Python `LANDMARKS_NORMALIZE_Z = 0.4`, always used as `F(0.4)`.
    public static let landmarksNormalizeZ: Float = 0.4
    // The tasks graph sets rotation_vector_target_angle(90) on a field that is in RADIANS,
    // so the effective target really is 90 rad. Reproduced for parity with MediaPipe.
    public static let rotationTargetAngle: Double = 90.0

    public static let partialLandmarkIDs: [Int] = [0, 1, 2, 3, 5, 6, 9, 10, 13, 14, 17, 18]
    public static let trackRectScale: Float = 2.0
    public static let trackRectShiftY: Float = -0.1

    /// `_rect_iou(r, tr) <= 0.5` in MPHandPipeline.process.
    public static let roiMergeIoU: Float = 0.5
    /// deduplicate_hands thresholds.
    public static let dedupBaselineFraction: Double = 0.2
    public static let dedupMinCloseLandmarks = 10
    public static let dedupMinBoxIoU: Float = 0.2
}

/// Python's built-in `max(a, b)`: returns `a` unless `b > a`.
@inline(__always) func pyMax<T: Comparable>(_ a: T, _ b: T) -> T { b > a ? b : a }
/// Python's built-in `min(a, b)`: returns `a` unless `b < a`.
@inline(__always) func pyMin<T: Comparable>(_ a: T, _ b: T) -> T { b < a ? b : a }
